package ci.kz.kotiya.midiplayer.workshop

import java.io.ByteArrayOutputStream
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
    // 软件 CRC32C（Castagnoli 查表）：java.util.zip.CRC32C 是
    // Android API 34 才有的类，minSdk=26 设备一碰即
    // NoClassDefFoundError（注入/世界导出全灭）。查表实现全版本
    // 可用，结果与硬件版逐位一致。
    private val crcTable = IntArray(256) { i ->
        var c = i
        repeat(8) { c = if (c and 1 != 0) (c ushr 1) xor 0x82F63B78.toInt() else c ushr 1 }
        c
    }

    private fun crcUpdate(crc: Int, data: ByteArray): Int {
        var c = crc
        for (b in data) {
            c = crcTable[(c xor b.toInt()) and 0xFF] xor (c ushr 8)
        }
        return c
    }

    private fun crcUpdateByte(crc: Int, b: Int): Int =
        crcTable[(crc xor b) and 0xFF] xor (crc ushr 8)

    /** log 记录 CRC：type 字节在前、payload 在后（LevelDB log 格式）。 */
    fun crc32c(data: ByteArray, typeByte: Int = -1): Int {
        var crc = -1
        if (typeByte >= 0) crc = crcUpdateByte(crc, typeByte)
        crc = crcUpdate(crc, data)
        return crc xor -1
    }

    /** SSTable 块尾 CRC：块内容在前、type 字节在后（与 log 相反，旧版写反了）。 */
    fun crc32cBlock(data: ByteArray, typeByte: Int): Int {
        var crc = crcUpdate(-1, data)
        crc = crcUpdateByte(crc, typeByte)
        return crc xor -1
    }

    fun maskCrc(crc: Int): Int = ((crc ushr 15) or (crc shl 17)) + 0xa282ead8.toInt()

    fun writeVarint(out: ByteArrayOutputStream, value: Long) {
        require(value >= 0) { "varint 不能为负：$value" }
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
            // 至多 10 字节；第 10 字节只许 0/1（64 位上限），
            // 超长/溢出即损坏输入，不静默截断成负数喂给 skip
            for (i in 0 until 10) {
                require(pos < data.size) { "记录截断，存档残缺" }
                val b = data[pos++].toInt() and 0xFF
                if (i == 9) {
                    require(b <= 1) { "varint 溢出，存档残缺" }
                    result = result or (b.toLong() shl 63)
                    return result
                }
                result = result or ((b and 0x7F).toLong() shl (i * 7))
                if (b and 0x80 == 0) return result
            }
            throw IllegalArgumentException("varint 过长，存档残缺")
        }

        /** 长度先以 Long 界检再转 Int，防 .toInt() 截断成负数。 */
        fun length(max: Long, what: String): Int {
            val v = varint()
            require(v in 0..max) { "$what 长度异常（$v），存档残缺" }
            return v.toInt()
        }

        fun skip(n: Int) {
            require(n >= 0 && n <= data.size - pos) {
                "记录截断，存档残缺"
            }
            pos += n
        }

        fun skipLength(max: Long, what: String) {
            skip(length(max, what))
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
        private var finished = false
        var entries = 0
            private set

        fun add(key: ByteArray, value: ByteArray) {
            require(!finished) { "BlockBuilder 已封口" }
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
            lastKey = key.copyOf()
            counter++
            entries++
        }

        fun finish(): ByteArray {
            require(!finished) { "BlockBuilder 重复 finish" }
            finished = true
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
        require(records.size <= 4_000_000) { "记录数过多，无法打包数据库" }
        require(seqStart in 0 until (1L shl 56) - records.size) {
            "sequence 起始值异常（$seqStart），存档残缺"
        }
        // 同 userKey 只留最后一条：内部键 seq 递增时同键多记录
        // 排序与 LevelDB 要求（seq 降序）相反，游戏会读到旧值
        val deduped = LinkedHashMap<ByteArrayWrapper, Pair<ByteArray, ByteArray>>()
        for (record in records) {
            require(record.first.isNotEmpty()) { "数据库键为空" }
            deduped[ByteArrayWrapper(record.first)] = record
        }
        val sorted = deduped.values.sortedWith { a, b ->
            compareBytes(a.first, b.first)
        }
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
            val compBuf = ByteArray(raw.size + 64)
            val compLen = try {
                deflater.setInput(raw)
                deflater.finish()
                val n = deflater.deflate(compBuf)
                require(deflater.finished()) { "数据库块压缩未完成" }
                n
            } finally {
                deflater.end()
            }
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

    private class ByteArrayWrapper(val bytes: ByteArray) {
        override fun equals(other: Any?): Boolean =
            other is ByteArrayWrapper && bytes.contentEquals(other.bytes)

        override fun hashCode(): Int = bytes.contentHashCode()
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
    private fun parseBlock(
        data: ByteArray,
        keysOnly: Boolean = false,
    ): List<Pair<ByteArray, ByteArray>> {
        require(data.size >= 8) { "SSTable 块太小，存档残缺" }
        val restartCount = readIntLE(data, data.size - 4)
        require(restartCount >= 1 && restartCount <= (data.size - 4) / 4) {
            "SSTable 块 restart 数异常，存档残缺"
        }
        val end = data.size - 4 - 4 * restartCount
        // restart 偏移必须单调且落在条目区内，首个为 0
        var prevRestart = -1
        for (i in 0 until restartCount) {
            val r = readIntLE(data, end + 4 * i)
            require(r in 0..end && (if (i == 0) r == 0 else r > prevRestart)) {
                "SSTable 块 restart 偏移异常，存档残缺"
            }
            prevRestart = r
        }
        val result = ArrayList<Pair<ByteArray, ByteArray>>()
        val cursor = Cursor(data)
        var lastKey = ByteArray(0)
        while (cursor.pos < end) {
            require(result.size < 4_000_000) { "SSTable 条目过多" }
            val shared = cursor.length(1_048_576, "键共享前缀")
            val nonShared = cursor.length(1_048_576, "键")
            val valueLen = cursor.length(268_435_456, "值")
            require(shared <= lastKey.size) {
                "SSTable 键共享前缀越界，存档残缺"
            }
            require(nonShared <= end - cursor.pos) {
                "SSTable 键越界，存档残缺"
            }
            val key = lastKey.copyOf(shared) +
                data.copyOfRange(cursor.pos, cursor.pos + nonShared)
            cursor.skip(nonShared)
            require(valueLen <= end - cursor.pos) {
                "SSTable 值越界，存档残缺"
            }
            val value = if (keysOnly) {
                ByteArray(0)
            } else {
                data.copyOfRange(cursor.pos, cursor.pos + valueLen)
            }
            cursor.skip(valueLen)
            lastKey = key
            result.add(key to value)
        }
        require(cursor.pos == end) { "SSTable 块尾部异常，存档残缺" }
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

    private fun readBlock(table: ByteArray, offset: Long, size: Long): ByteArray {
        require(offset >= 0 && size >= 0 && size <= 268_435_456L) {
            "SSTable 块偏移/大小异常，存档残缺"
        }
        require(offset <= table.size - 5L && size <= table.size - 5L - offset) {
            "SSTable 块越界（截断），存档残缺"
        }
        val off = offset.toInt()
        val sz = size.toInt()
        val raw = table.copyOfRange(off, off + sz)
        val type = table[off + sz].toInt() and 0xFF
        val stored = readIntLE(table, off + sz + 1)
        require(stored == maskCrc(crc32cBlock(raw, type))) { "SSTable 块 CRC 不一致" }
        return when (type) {
            0 -> raw
            4, 1 -> {
                val inflater = Inflater(type == 4)
                try {
                    inflater.setInput(raw)
                    val out = ByteArrayOutputStream()
                    val buf = ByteArray(65536)
                    var total = 0L
                    while (!inflater.finished()) {
                        val n = try {
                            inflater.inflate(buf)
                        } catch (e: java.util.zip.DataFormatException) {
                            throw IllegalArgumentException(
                                "SSTable 块解压损坏，存档残缺", e,
                            )
                        }
                        if (n == 0) {
                            // 截断/需字典流不能冒充完整结果
                            throw IllegalArgumentException(
                                "SSTable 块解压截断，存档残缺",
                            )
                        }
                        total += n
                        require(total <= 268_435_456L) {
                            "SSTable 块解压后过大，存档异常"
                        }
                        out.write(buf, 0, n)
                    }
                    out.toByteArray()
                } finally {
                    inflater.end()
                }
            }
            else -> throw IllegalArgumentException("未知 SSTable 压缩类型 $type")
        }
    }

    fun readTable(table: ByteArray): List<Pair<ByteArray, ByteArray>> =
        readTableInternal(table, keysOnly = false)

    private fun readTableInternal(
        table: ByteArray,
        keysOnly: Boolean,
    ): List<Pair<ByteArray, ByteArray>> {
        require(table.size >= 48) { "SSTable 太小" }
        require(table.size <= 536_870_912) { "SSTable 过大，存档异常" }
        val footer = table.copyOfRange(table.size - 48, table.size)
        require(readLongLE(footer, 40) == 0xdb4775248b80fb57uL.toLong()) { "SSTable magic 不对" }
        val cursor = Cursor(footer)
        val metaOffset = cursor.varint()
        val metaSize = cursor.varint()
        // metaindex 也做界检（不读内容，但偏移必须合法）
        require(metaOffset >= 0 && metaSize >= 0 &&
            metaOffset <= table.size - 5L &&
            metaSize <= table.size - 5L - metaOffset) {
            "SSTable metaindex 越界，存档残缺"
        }
        val indexOffset = cursor.varint()
        val indexSize = cursor.varint()
        val index = parseBlock(readBlock(table, indexOffset, indexSize))
        require(index.size <= 1_000_000) { "SSTable 索引条目过多" }
        val result = ArrayList<Pair<ByteArray, ByteArray>>()
        for ((_, handle) in index) {
            val hc = Cursor(handle)
            val off = hc.varint()
            val sz = hc.varint()
            result.addAll(parseBlock(readBlock(table, off, sz), keysOnly))
            require(result.size <= 4_000_000) { "SSTable 条目过多" }
        }
        return result
    }

    fun maxSequenceInTable(table: ByteArray): Long {
        var maxSeq = 0L
        // 只解析键、不拷贝 value，扫大表不整份驻留
        for ((ikey, _) in readTableInternal(table, keysOnly = true)) {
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
        require(nextFile in 1..1_000_000_000L) { "next_file 异常" }
        require(lastSequence in 0 until (1L shl 56)) { "last_sequence 异常" }
        require(fileNum in 1..1_000_000_000L) { "表文件号异常" }
        require(fileSize in 1..536_870_912L) { "表文件大小异常" }
        require(smallest.size >= 8 && largest.size >= 8) {
            "表内部键异常"
        }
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
        require(lastSequence in 0 until (1L shl 56)) { "last_sequence 异常" }
        require(table.smallest.size >= 8 && table.largest.size >= 8) {
            "表内部键异常"
        }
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
        require(manifest.size <= 67_108_864) { "存档 MANIFEST 过大，已拒绝注入" }
        var nextFile = 0L
        var lastSequence = 0L
        var records = 0
        val live = HashSet<Long>()
        readLogRecords(manifest) { payload ->
            records++
            require(records <= 1_000_000) { "MANIFEST 记录过多" }
            val cursor = Cursor(payload)
            while (cursor.pos < payload.size) {
                when (cursor.varint().toInt()) {
                    1 -> {
                        val len = cursor.length(4096, "comparator")
                        val name = String(
                            payload, cursor.pos, len, Charsets.UTF_8,
                        )
                        require(name == "leveldb.BytewiseComparator") {
                            "存档 MANIFEST comparator 不认识（$name），已拒绝注入"
                        }
                        cursor.skip(len)
                    }
                    2 -> cursor.varint()
                    3 -> {
                        val v = cursor.varint()
                        require(v in 1..1_000_000_000L) {
                            "MANIFEST next_file 异常，存档残缺"
                        }
                        // 后写小值不许覆盖大值（单调）
                        if (v > nextFile) nextFile = v
                    }
                    4 -> {
                        val v = cursor.varint()
                        require(v in 0 until (1L shl 56)) {
                            "MANIFEST last_sequence 异常，存档残缺"
                        }
                        if (v > lastSequence) lastSequence = v
                    }
                    5 -> {
                        val level = cursor.varint()
                        require(level in 0..6) { "MANIFEST level 异常" }
                        cursor.skipLength(1_048_576, "MANIFEST 键")
                    }
                    6 -> {
                        val level = cursor.varint()
                        require(level in 0..6) { "MANIFEST level 异常" }
                        val num = cursor.varint()
                        require(num in 1..1_000_000_000L) {
                            "MANIFEST 表号异常"
                        }
                        live.remove(num)
                    }
                    7 -> {
                        val level = cursor.varint()
                        require(level in 0..6) { "MANIFEST level 异常" }
                        val num = cursor.varint()
                        require(num in 1..1_000_000_000L) {
                            "MANIFEST 表号异常"
                        }
                        val fileSize = cursor.varint()
                        require(fileSize in 1..536_870_912L) {
                            "MANIFEST 表大小异常"
                        }
                        cursor.skipLength(1_048_576, "MANIFEST 键")
                        cursor.skipLength(1_048_576, "MANIFEST 键")
                        live.add(num)
                        require(live.size <= 100_000) {
                            "MANIFEST 存活表过多"
                        }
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
        require(live.all { it < nextFile }) {
            "存档 MANIFEST 表号不小于 next_file，存档残缺，已拒绝注入"
        }
        return ManifestInfo(nextFile, lastSequence, live)
    }

    private fun readLogRecords(data: ByteArray, handler: (ByteArray) -> Unit) {
        var fragment: ByteArrayOutputStream? = null
        var pos = 0
        while (pos < data.size) {
            val blockRemaining = 32768 - (pos % 32768)
            if (blockRemaining < 7) {
                require(
                    (pos until minOf(data.size, pos + blockRemaining))
                        .all { data[it] == 0.toByte() },
                ) { "MANIFEST 块尾 padding 非零，存档残缺" }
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
                    require(fragment!!.size() <= 67_108_864) {
                        "MANIFEST 分片过大"
                    }
                }
                3 -> {
                    val f = fragment
                        ?: throw IllegalArgumentException(
                            "MANIFEST 分片缺少起始片，存档残缺",
                        )
                    f.write(payload)
                    require(f.size() <= 67_108_864) { "MANIFEST 分片过大" }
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
        require(payload.size <= 67_108_864) { "MANIFEST 记录过大" }
        // 往残缺 MANIFEST 追加只会更坏：先完整解析校验再追加
        if (existing.isNotEmpty()) parseManifest(existing)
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
