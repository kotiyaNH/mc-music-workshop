package ci.kz.kotiya.midiplayer.workshop

import java.io.ByteArrayOutputStream
import java.util.zip.CRC32C
import java.util.zip.Deflater
import java.util.zip.Inflater

/**
 * LevelDB 写入子集：新 SSTable（level 0）+ MANIFEST VersionEdit 追加。
 * 做法与地图画导入已验证引擎一致：先写表并自校验，再追加 MANIFEST。
 */
internal object LevelDb {

    class TableResult(
        val bytes: ByteArray,
        val smallest: ByteArray,
        val largest: ByteArray,
    )

    class ManifestInfo(
        val nextFile: Long,
        val lastSequence: Long,
        val liveTables: Set<Long>,
    )

    // ---------- crc32c / varint ----------
    // 用 java.util.zip.CRC32C（硬件加速）；旧版软件逐字节查表对大表是秒级开销。
    /** log 记录 CRC：type 字节在前、payload 在后（LevelDB log 格式）。 */
    fun crc32c(data: ByteArray, typeByte: Int = -1): Int {
        val crc = CRC32C()
        if (typeByte >= 0) crc.update(typeByte)
        crc.update(data)
        return crc.value.toInt()
    }

    /** SSTable 块尾 CRC：块内容在前、type 字节在后（与 log 相反，旧版写反了）。 */
    fun crc32cBlock(data: ByteArray, typeByte: Int): Int {
        val crc = CRC32C()
        crc.update(data)
        crc.update(typeByte)
        return crc.value.toInt()
    }

    fun maskCrc(crc: Int): Int = ((crc ushr 15) or (crc shl 17)) + 0xa282ead8.toInt()

    fun writeVarint(out: ByteArrayOutputStream, value: Long) {
        var v = value
        while (v >= 0x80) {
            out.write(((v and 0x7F) or 0x80).toInt())
            v = v ushr 7
        }
        out.write(v.toInt())
    }

    fun varintBytes(value: Long): ByteArray {
        val out = ByteArrayOutputStream()
        writeVarint(out, value)
        return out.toByteArray()
    }

    private class Cursor(val data: ByteArray) {
        var pos = 0
        fun varint(): Long {
            var result = 0L
            var shift = 0
            while (pos < data.size) {
                val b = data[pos++].toInt() and 0xFF
                result = result or ((b and 0x7F).toLong() shl shift)
                if (b and 0x80 == 0) return result
                shift += 7
                require(shift < 64) { "MANIFEST varint 过长，存档残缺" }
            }
            // 截断：旧版把残缺 varint 当完整值返回，残缺存档被当正常注入
            throw IllegalArgumentException("MANIFEST 记录截断，存档残缺")
        }
        fun skip(n: Int) {
            require(n >= 0 && pos + n <= data.size) {
                "MANIFEST 记录截断，存档残缺"
            }
            pos += n
        }
    }

    fun fileNumberOf(name: String): Long? {
        val base = name.substringAfterLast('/')
        return when {
            base.startsWith("MANIFEST-") -> base.removePrefix("MANIFEST-").toLongOrNull()
            base.matches(Regex("\\d+\\.(ldb|sst|log)")) -> base.substringBefore('.').toLongOrNull()
            else -> null
        }
    }

    // ---------- SSTable 写入 ----------
    private class BlockBuilder {
        private val buf = ByteArrayOutputStream()
        private val restarts = ArrayList<Int>().apply { add(0) }
        private var counter = 0
        private var lastKey = ByteArray(0)
        var entries = 0
            private set

        fun add(key: ByteArray, value: ByteArray) {
            var shared = 0
            if (counter < 16) {
                val limit = minOf(lastKey.size, key.size)
                while (shared < limit && lastKey[shared] == key[shared]) shared++
            } else {
                restarts.add(buf.size())
                counter = 0
            }
            writeVarint(buf, shared.toLong())
            writeVarint(buf, (key.size - shared).toLong())
            writeVarint(buf, value.size.toLong())
            buf.write(key, shared, key.size - shared)
            buf.write(value)
            lastKey = key
            counter++
            entries++
        }

        fun finish(): ByteArray {
            // 直接在 buf 后追加 restarts，少一次整块拷贝
            for (r in restarts) writeIntLE(buf, r)
            writeIntLE(buf, restarts.size)
            return buf.toByteArray()
        }

        fun sizeEstimate(): Int = buf.size() + 4 * (restarts.size + 1)
    }

    private fun writeIntLE(out: ByteArrayOutputStream, v: Int) {
        for (i in 0..3) out.write((v shr (8 * i)) and 0xFF)
    }

    private fun writeLongLE(out: ByteArrayOutputStream, v: Long) {
        for (i in 0..7) out.write(((v shr (8 * i)) and 0xFF).toInt())
    }

    /**
     * 构建一张只含给定记录的 SSTable。records 为 (userKey, value)，
     * 内部键 = userKey + 小端 ((seq+i)<<8 | 1)。
     */
    fun buildTable(
        records: List<Pair<ByteArray, ByteArray>>,
        seqStart: Long,
        onProgress: ((Float) -> Unit)? = null,
    ): TableResult {
        require(records.isNotEmpty())
        val sorted = records.sortedWith { a, b -> compareBytes(a.first, b.first) }
        val out = ByteArrayOutputStream()
        var dataBlock = BlockBuilder()
        val indexBlock = BlockBuilder()
        var pendingHandle: Pair<Int, Int>? = null
        var lastKey = ByteArray(0)
        var smallest = ByteArray(0)
        var largest = ByteArray(0)

        fun writeBlock(raw: ByteArray): Pair<Int, Int> {
            // 1 级压缩：大表 9 级是分钟级开销，体积差对存档可忽略
            val deflater = Deflater(1, true)
            deflater.setInput(raw)
            deflater.finish()
            val compBuf = ByteArray(raw.size + 64)
            val compLen = deflater.deflate(compBuf)
            deflater.end()
            val useComp = compLen < raw.size * 0.875
            val data = if (useComp) compBuf.copyOf(compLen) else raw
            val type = if (useComp) 4 else 0
            val handle = out.size() to data.size
            out.write(data)
            out.write(type)
            writeIntLE(out, maskCrc(crc32cBlock(data, type)))
            return handle
        }

        sorted.forEachIndexed { i, (userKey, value) ->
            val ikey = userKey + longLEBytes(((seqStart + i) shl 8) or 1L)
            if (pendingHandle != null) {
                val handleBytes = varintBytes(pendingHandle.first.toLong()) +
                    varintBytes(pendingHandle.second.toLong())
                indexBlock.add(lastKey, handleBytes)
                pendingHandle = null
            }
            if (i == 0) smallest = ikey
            largest = ikey
            lastKey = ikey
            dataBlock.add(ikey, value)
            if (onProgress != null && i % 16 == 15) {
                onProgress(0.85f * (i + 1) / sorted.size)
            }
            if (dataBlock.sizeEstimate() >= 262144) {
                pendingHandle = writeBlock(dataBlock.finish())
                // finish 后必须换新 builder，否则后续记录会追加到已封口的块尾
                dataBlock = BlockBuilder()
            }
        }
        if (dataBlock.entries > 0) pendingHandle = writeBlock(dataBlock.finish())
        if (pendingHandle != null) {
            val handleBytes = varintBytes(pendingHandle.first.toLong()) +
                varintBytes(pendingHandle.second.toLong())
            indexBlock.add(lastKey, handleBytes)
        }
        val meta = writeBlock(BlockBuilder().finish())
        val index = writeBlock(indexBlock.finish())
        val footer = ByteArrayOutputStream()
        footer.write(varintBytes(meta.first.toLong()))
        footer.write(varintBytes(meta.second.toLong()))
        footer.write(varintBytes(index.first.toLong()))
        footer.write(varintBytes(index.second.toLong()))
        while (footer.size() < 40) footer.write(0)
        writeLongLE(footer, 0xdb4775248b80fb57uL.toLong())
        out.write(footer.toByteArray())
        val bytes = out.toByteArray()
        onProgress?.invoke(0.9f)
        // 自校验：回读全部记录
        val back = readTable(bytes)
        require(back.size == sorted.size) { "SSTable 回读条数不一致" }
        onProgress?.invoke(1f)
        return TableResult(bytes, smallest, largest)
    }

    private fun longLEBytes(v: Long): ByteArray {
        val out = ByteArrayOutputStream()
        writeLongLE(out, v)
        return out.toByteArray()
    }

    fun compareBytes(a: ByteArray, b: ByteArray): Int {
        val limit = minOf(a.size, b.size)
        for (i in 0 until limit) {
            val diff = (a[i].toInt() and 0xFF) - (b[i].toInt() and 0xFF)
            if (diff != 0) return diff
        }
        return a.size - b.size
    }

    // ---------- SSTable 读取（校验 / 扫最大 sequence） ----------
    private fun parseBlock(data: ByteArray): List<Pair<ByteArray, ByteArray>> {
        if (data.size < 4) return emptyList()
        val restartCount = readIntLE(data, data.size - 4)
        val end = data.size - 4 - 4 * restartCount
        val result = ArrayList<Pair<ByteArray, ByteArray>>()
        val cursor = Cursor(data)
        var lastKey = ByteArray(0)
        while (cursor.pos < end) {
            val shared = cursor.varint().toInt()
            val nonShared = cursor.varint().toInt()
            val valueLen = cursor.varint().toInt()
            val key = lastKey.copyOf(shared) + data.copyOfRange(cursor.pos, cursor.pos + nonShared)
            cursor.skip(nonShared)
            val value = data.copyOfRange(cursor.pos, cursor.pos + valueLen)
            cursor.skip(valueLen)
            lastKey = key
            result.add(key to value)
        }
        return result
    }

    private fun readIntLE(data: ByteArray, off: Int): Int {
        var v = 0
        for (i in 0..3) v = v or ((data[off + i].toInt() and 0xFF) shl (8 * i))
        return v
    }

    private fun readLongLE(data: ByteArray, off: Int): Long {
        var v = 0L
        for (i in 0..7) v = v or ((data[off + i].toLong() and 0xFF) shl (8 * i))
        return v
    }

    private fun readBlock(table: ByteArray, offset: Int, size: Int): ByteArray {
        val raw = table.copyOfRange(offset, offset + size)
        val type = table[offset + size].toInt() and 0xFF
        val stored = readIntLE(table, offset + size + 1)
        require(stored == maskCrc(crc32cBlock(raw, type))) { "SSTable 块 CRC 不一致" }
        return when (type) {
            0 -> raw
            4, 1 -> {
                val inflater = Inflater(type == 4)
                inflater.setInput(raw)
                val out = ByteArrayOutputStream()
                val buf = ByteArray(65536)
                while (!inflater.finished()) {
                    val n = inflater.inflate(buf)
                    if (n == 0) break
                    out.write(buf, 0, n)
                }
                inflater.end()
                out.toByteArray()
            }
            else -> throw IllegalArgumentException("未知 SSTable 压缩类型 $type")
        }
    }

    fun readTable(table: ByteArray): List<Pair<ByteArray, ByteArray>> {
        require(table.size >= 48) { "SSTable 太小" }
        val footer = table.copyOfRange(table.size - 48, table.size)
        require(readLongLE(footer, 40) == 0xdb4775248b80fb57uL.toLong()) { "SSTable magic 不对" }
        val cursor = Cursor(footer)
        cursor.varint(); cursor.varint() // metaindex handle
        val indexOffset = cursor.varint().toInt()
        val indexSize = cursor.varint().toInt()
        val result = ArrayList<Pair<ByteArray, ByteArray>>()
        for ((_, handle) in parseBlock(readBlock(table, indexOffset, indexSize))) {
            val hc = Cursor(handle)
            val off = hc.varint().toInt()
            val sz = hc.varint().toInt()
            result.addAll(parseBlock(readBlock(table, off, sz)))
        }
        return result
    }

    fun maxSequenceInTable(table: ByteArray): Long {
        var maxSeq = 0L
        for ((ikey, _) in readTable(table)) {
            if (ikey.size >= 8) {
                val tag = readLongLE(ikey, ikey.size - 8)
                val seq = tag ushr 8
                if (seq > maxSeq) maxSeq = seq
            }
        }
        return maxSeq
    }

    // ---------- MANIFEST ----------
    fun buildVersionEdit(
        nextFile: Long,
        lastSequence: Long,
        fileNum: Long,
        fileSize: Long,
        smallest: ByteArray,
        largest: ByteArray,
    ): ByteArray {
        val out = ByteArrayOutputStream()
        writeVarint(out, 3); writeVarint(out, nextFile)
        writeVarint(out, 4); writeVarint(out, lastSequence)
        writeVarint(out, 7); writeVarint(out, 0) // level 0
        writeVarint(out, fileNum)
        writeVarint(out, fileSize)
        writeVarint(out, smallest.size.toLong()); out.write(smallest)
        writeVarint(out, largest.size.toLong()); out.write(largest)
        return out.toByteArray()
    }

    /** 全新平坦世界 MANIFEST：comparator + log/next/seq + 一张表（与 Python 版一致）。 */
    fun buildFreshManifest(table: TableResult, lastSequence: Long = 1): ByteArray {
        val out = ByteArrayOutputStream()
        val comparator = "leveldb.BytewiseComparator".toByteArray(Charsets.UTF_8)
        writeVarint(out, 1); writeVarint(out, comparator.size.toLong()); out.write(comparator)
        writeVarint(out, 2); writeVarint(out, 2) // log_number
        writeVarint(out, 3); writeVarint(out, 4) // next_file
        writeVarint(out, 4); writeVarint(out, lastSequence) // last_sequence
        writeVarint(out, 7); writeVarint(out, 0)
        writeVarint(out, 3) // file number 000003.ldb
        writeVarint(out, table.bytes.size.toLong())
        writeVarint(out, table.smallest.size.toLong()); out.write(table.smallest)
        writeVarint(out, table.largest.size.toLong()); out.write(table.largest)
        return appendLogRecord(ByteArray(0), out.toByteArray())
    }

    fun parseManifest(manifest: ByteArray): ManifestInfo {
        require(manifest.isNotEmpty()) {
            "存档 MANIFEST 为空，存档残缺，已拒绝注入"
        }
        var nextFile = 0L
        var lastSequence = 0L
        var records = 0
        val live = HashSet<Long>()
        readLogRecords(manifest) { payload ->
            records++
            val cursor = Cursor(payload)
            while (cursor.pos < payload.size) {
                when (cursor.varint().toInt()) {
                    1 -> cursor.skip(cursor.varint().toInt())
                    2 -> cursor.varint()
                    3 -> nextFile = cursor.varint()
                    4 -> lastSequence = cursor.varint()
                    5 -> { cursor.varint(); cursor.skip(cursor.varint().toInt()) }
                    6 -> { cursor.varint(); live.remove(cursor.varint()) }
                    7 -> {
                        cursor.varint()
                        live.add(cursor.varint())
                        cursor.varint()
                        cursor.skip(cursor.varint().toInt())
                        cursor.skip(cursor.varint().toInt())
                    }
                    9 -> cursor.varint()
                    else -> throw IllegalArgumentException("MANIFEST 含未知 VersionEdit 标签")
                }
            }
        }
        require(records > 0) {
            "存档 MANIFEST 无有效记录，存档残缺，已拒绝注入"
        }
        require(nextFile > 0) {
            "存档 MANIFEST 缺少 next_file，存档残缺，已拒绝注入"
        }
        return ManifestInfo(nextFile, lastSequence, live)
    }

    private fun readLogRecords(data: ByteArray, handler: (ByteArray) -> Unit) {
        var fragment: ByteArrayOutputStream? = null
        var pos = 0
        while (pos < data.size) {
            val blockRemaining = 32768 - (pos % 32768)
            if (blockRemaining < 7) {
                pos += blockRemaining
                continue
            }
            if (data.size - pos < 7) {
                // 尾部不足一条记录头：全零是块尾 padding，非零即截断
                require((pos until data.size).all { data[it] == 0.toByte() }) {
                    "MANIFEST 尾部截断，存档残缺，已拒绝注入"
                }
                break
            }
            val storedCrc = readIntLE(data, pos)
            val len = (data[pos + 4].toInt() and 0xFF) or ((data[pos + 5].toInt() and 0xFF) shl 8)
            val type = data[pos + 6].toInt() and 0xFF
            if (storedCrc == 0 && len == 0 && type == 0) {
                pos += blockRemaining
                continue
            }
            require(len <= blockRemaining - 7 && pos + 7 + len <= data.size) {
                "MANIFEST 记录长度异常"
            }
            val payload = data.copyOfRange(pos + 7, pos + 7 + len)
            require(maskCrc(crc32c(payload, type)) == storedCrc) { "MANIFEST CRC 校验失败" }
            pos += 7 + len
            when (type) {
                1 -> {
                    require(fragment == null) { "MANIFEST 分片未结束，存档残缺" }
                    handler(payload)
                }
                2 -> {
                    require(fragment == null) { "MANIFEST 分片未结束，存档残缺" }
                    fragment = ByteArrayOutputStream().apply { write(payload) }
                }
                3 -> {
                    val f = fragment
                        ?: throw IllegalArgumentException(
                            "MANIFEST 分片缺少起始片，存档残缺",
                        )
                    f.write(payload)
                }
                4 -> {
                    val f = fragment
                        ?: throw IllegalArgumentException(
                            "MANIFEST 分片缺少起始片，存档残缺",
                        )
                    fragment = null
                    handler(f.apply { write(payload) }.toByteArray())
                }
                else -> throw IllegalArgumentException("MANIFEST 记录类型异常 $type")
            }
        }
        require(fragment == null) {
            "MANIFEST 末尾分片未结束（截断），存档残缺，已拒绝注入"
        }
    }

    /** 按 log 格式追加一条记录（padding / 分片处理与地图画引擎一致）。 */
    fun appendLogRecord(existing: ByteArray, payload: ByteArray): ByteArray {
        val out = ByteArrayOutputStream()
        out.write(existing)
        var blockOffset = existing.size % 32768
        var remaining = payload.size
        var offset = 0
        var first = true
        while (true) {
            var blockRemaining = 32768 - blockOffset
            if (blockRemaining < 7) {
                repeat(blockRemaining) { out.write(0) }
                blockOffset = 0
                blockRemaining = 32768
            }
            val capacity = blockRemaining - 7
            val fragmentLen = minOf(remaining, capacity)
            val last = fragmentLen == remaining
            val type = when {
                first && last -> 1
                first -> 2
                last -> 4
                else -> 3
            }
            val fragment = payload.copyOfRange(offset, offset + fragmentLen)
            writeIntLE(out, maskCrc(crc32c(fragment, type)))
            out.write(fragmentLen and 0xFF)
            out.write((fragmentLen shr 8) and 0xFF)
            out.write(type)
            out.write(fragment)
            offset += fragmentLen
            remaining -= fragmentLen
            blockOffset += 7 + fragmentLen
            first = false
            if (last) break
        }
        return out.toByteArray()
    }
}
