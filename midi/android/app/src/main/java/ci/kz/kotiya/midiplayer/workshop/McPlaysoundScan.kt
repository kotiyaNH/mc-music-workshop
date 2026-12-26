package ci.kz.kotiya.midiplayer.workshop

import java.io.ByteArrayOutputStream
import java.io.File
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream
import java.util.Locale
import kotlin.math.abs

/**
 * playsound 扫描转换 + .mcfunction 生成（安卓同步 iOS
 * WCMcFolder.scan / makeExportFiles，口径逐条对齐）：
 *
 * - 只读扫描导入存档：db/CURRENT -> MANIFEST -> 存活
 *   SSTable，取方块实体（tag 0x31）里的命令方块，
 *   识别 playsound 并按连锁邻接/TickDelay 排节拍；
 *   网易加密存档在内存里解密读取，磁盘字节一字不改；
 *   WAL 非空只警告（kotiya 拍板，与 iOS 同口径）。
 * - 生成节拍表 JSON + .mcfunction：函数文件放进行为包
 *   functions 文件夹后进游戏输入 /function <函数名>
 *   即可导入播放（kotiya 重点强调的「支持函数导入」）。
 *
 * 内存封顶：跨表条目、驻内存方块实体总量、单区块值、
 * 命令方块数都有上限，超了人话报错不崩；序列分叉跳点
 * 用 KD 树找最近未访块，不走 O(n²) 全表扫描。
 */
object McPlaysoundScan {

    private const val MAX_COMMAND_BLOCKS = 500_000
    private const val MAX_ENTRIES = 2_000_000
    private const val MAX_CHUNK_VALUE_BYTES = 64 * 1024 * 1024
    private const val MAX_RETAINED_BYTES = 256 * 1024 * 1024
    private const val MAX_TABLE_BYTES = 256L * 1024 * 1024
    private const val MAX_MANIFEST_BYTES = 16L * 1024 * 1024
    private const val MAX_CURRENT_BYTES = 64L * 1024

    /** 一个 playsound 事件（节拍表一行），字段与 iOS 一致。 */
    data class Event(
        val sequence: Int,
        val tick: Int,
        val command: String,
        val sound: String,
        val volume: Double?,
        val pitch: Double?,
        val x: Int,
        val y: Int,
        val z: Int,
        val mode: Int,
        val tickDelay: Int,
    )

    /** 只读扫描结果，字段与 iOS WCMcScanResult 一致。 */
    data class ScanResult(
        val saveName: String,
        val encryptionState: McSaveEncryptionState,
        val commandBlockCount: Int,
        val playsoundCount: Int,
        val sequenceCount: Int,
        val durationTicks: Int,
        val events: List<Event>,
        val warnings: List<String>,
        /** 活动栏原曲名（选曲=所选/改名后曲名，扫描=存档名）。 */
        val title: String = saveName,
        /** 去重/聚类丢弃的序列数与音数（明示，不静默）。 */
        val discardedSequences: Int = 0,
        val discardedNotes: Int = 0,
        /** 选曲路径 24 音/tick 摊开不删音（扫描路径保持原节拍）。 */
        val spreadNotes: Boolean = false,
    )

    /** 生成的一个导出文件（文件名 + 内容字节）。 */
    data class ExportFile(val fileName: String, val bytes: ByteArray) {
        override fun equals(other: Any?): Boolean =
            other is ExportFile && fileName == other.fileName &&
                bytes.contentEquals(other.bytes)

        override fun hashCode(): Int =
            31 * fileName.hashCode() + bytes.contentHashCode()
    }

    private data class RawBlock(
        val command: String,
        val mode: Int,
        val delay: Int,
        val auto: Int,
        val x: Int,
        val y: Int,
        val z: Int,
    ) {
        val isPlaysound: Boolean
            get() = command.contains("playsound", ignoreCase = true)
    }

    /** 进来状态提醒（warnings 第一条，与 iOS 逐字一致）。 */
    fun incomingNote(state: McSaveEncryptionState): String =
        when (state) {
            McSaveEncryptionState.ENCRYPTED ->
                "进来时是网易加密：已自动解密只读识别，" +
                    "磁盘上仍保持加密、未改动。"
            McSaveEncryptionState.PLAIN ->
                "进来时是解密明文：直接只读识别，" +
                    "磁盘未改动；需要时可一键加密回去。"
            McSaveEncryptionState.MIXED ->
                "进来时是加密/明文混合：能读的部分已识别，" +
                    "建议一键统一加密或解密，操作前会自动备份。"
            McSaveEncryptionState.OLD_ENCRYPTED ->
                "进来时是旧版加密（AES），目前无法解密识别。"
            McSaveEncryptionState.NO_DATABASE ->
                "这个存档没有数据库，无法识别命令方块。"
            McSaveEncryptionState.UNREADABLE ->
                "存档加密状态读不出来，请重新导入压缩包。"
        }

    /**
     * 只读扫描一个存档目录。结构性损坏（CURRENT/MANIFEST/
     * SSTable 框架、CRC、魔数、超限、旧加密、密钥问题）
     * 抛 [McArchiveException] 人话报错；局部损坏（单区块
     * 实体坏、存活表缺失、WAL 非空等）跳过并进 warnings。
     */
    fun scan(saveDir: File, saveName: String): ScanResult {
        val dbDir = File(saveDir, "db")
        val currentFile = File(dbDir, "CURRENT")
        if (!currentFile.isFile) {
            throw McArchiveException(
                "这个存档没有 db/CURRENT，无法只读识别命令方块。",
            )
        }
        if (java.nio.file.Files.isSymbolicLink(dbDir.toPath())) {
            throw McArchiveException("存档 db 是符号链接，已拒绝识别。")
        }
        val currentRaw = readBounded(currentFile, MAX_CURRENT_BYTES)
        if (SaveCrypto.hasOldMagic(currentRaw)) {
            throw McArchiveException(SaveCrypto.OLD_ENCRYPTION_MESSAGE)
        }
        val incomingState = McArchiveImport.detectEncryptionState(saveDir)
        val warnings = mutableListOf(incomingNote(incomingState))
        val key: ByteArray?
        val currentPlain: ByteArray
        if (SaveCrypto.hasMagic(currentRaw)) {
            val resolved = try {
                SaveCrypto.detectKey(currentRaw)
            } catch (e: Exception) {
                throw McArchiveException(
                    "无法识别这个存档的加密密钥，" +
                        "可能不是网易版存档，或格式已更新。",
                    e,
                )
            }
            key = resolved.first
            currentPlain = SaveCrypto.decrypt(currentRaw, resolved.first)
        } else {
            key = null
            currentPlain = currentRaw
        }
        val manifestName = String(currentPlain, Charsets.UTF_8).trim()
        if (manifestName.isEmpty() || manifestName.contains('/') ||
            manifestName.contains('\\') || manifestName == ".."
        ) {
            throw McArchiveException(
                "存档 CURRENT 指向的 MANIFEST 名不合法。",
            )
        }
        val manifestPlain = plainData(
            readBounded(File(dbDir, manifestName), MAX_MANIFEST_BYTES),
            entryLabel = "db/$manifestName",
            key = key,
        ) { bytes ->
            try {
                LevelDb.parseManifest(bytes)
                true
            } catch (e: Exception) {
                false
            }
        }
        val info = try {
            LevelDb.parseManifest(manifestPlain)
        } catch (e: Exception) {
            throw McArchiveException(
                "存档 MANIFEST 损坏，无法识别：${e.message ?: "未知错误"}",
                e,
            )
        }

        // db 目录清单：存活表定位 + WAL 字节统计（只警告）
        val tableByNumber = HashMap<Long, File>()
        var walBytes = 0L
        for (file in dbDir.listFiles() ?: emptyArray()) {
            if (!file.isFile) continue
            val lower = file.name.lowercase(Locale.US)
            if (lower.endsWith(".log")) {
                walBytes = minOf(
                    walBytes + minOf(file.length(), 1L shl 40),
                    1L shl 40,
                )
            }
            if (lower.endsWith(".ldb") || lower.endsWith(".sst")) {
                LevelDb.fileNumberOf(file.name)?.let { number ->
                    tableByNumber[number] = file
                }
            }
        }
        if (walBytes > 0) {
            warnings.add(
                "数据库日志非空（$walBytes 字节），" +
                    "最近改动可能还没落盘，识别结果可能漏掉" +
                    "刚放的命令方块。建议进游戏正常保存退出后再扫。",
            )
        }

        // 读存活表，只留方块实体键（tag 0x31）最新版本，
        // 其余记录不驻内存，大存档扫描内存可控。
        class Latest(val seq: Long, val type: Int, val value: ByteArray)
        val latest = HashMap<String, Latest>()
        var entryCount = 0
        var retainedBytes = 0L
        for (number in info.liveTables.sorted()) {
            val tableFile = tableByNumber[number]
            if (tableFile == null) {
                warnings.add("存活表 $number 文件缺失，已跳过。")
                continue
            }
            val plain = plainData(
                readBounded(tableFile, MAX_TABLE_BYTES),
                entryLabel = tableFile.name,
                key = key,
            ) { bytes -> isLevelDbTablePlain(bytes) }
            val records = try {
                LevelDb.readTable(plain)
            } catch (e: Exception) {
                throw McArchiveException(
                    "存档数据库表 ${tableFile.name} 损坏，" +
                        "无法识别：${e.message ?: "未知错误"}",
                    e,
                )
            }
            for ((internalKey, value) in records) {
                entryCount++
                if (entryCount > MAX_ENTRIES) {
                    throw McArchiveException(
                        "存档数据库条目过多，已停止扫描以免内存溢出。",
                    )
                }
                if (internalKey.size <= 8) continue
                val userKey = internalKey.copyOfRange(
                    0, internalKey.size - 8,
                )
                val tagOffset = when (userKey.size) {
                    9 -> 8
                    13 -> 12
                    else -> continue
                }
                if (userKey[tagOffset] != 0x31.toByte()) continue
                var packed = 0L
                for (i in 0..7) {
                    packed = packed or
                        ((internalKey[internalKey.size - 8 + i]
                            .toLong() and 0xFF) shl (8 * i))
                }
                val seq = packed ushr 8
                val type = (packed and 0xFF).toInt()
                val mapKey = String(userKey, Charsets.ISO_8859_1)
                val old = latest[mapKey]
                if (old != null) {
                    if (old.seq >= seq) continue
                    retainedBytes -= old.value.size
                }
                retainedBytes += value.size
                if (retainedBytes > MAX_RETAINED_BYTES) {
                    throw McArchiveException(
                        "存档方块实体数据量过大，" +
                            "已停止扫描以免内存溢出。",
                    )
                }
                latest[mapKey] = Latest(seq, type, value)
            }
        }

        // 多根 NBT 逐个读命令方块；单区块损坏跳过计数，
        // 确定性顺序（按 key 排序）避免结果逐次漂移。
        val blocks = ArrayList<RawBlock>()
        var brokenEntities = 0
        for ((_, record) in latest.entries.sortedBy { it.key }) {
            if (record.type != 1) continue
            if (record.value.size > MAX_CHUNK_VALUE_BYTES) {
                brokenEntities++
                continue
            }
            try {
                NbtEntityReader(record.value).forEachCommandBlock { block ->
                    if (blocks.size >= MAX_COMMAND_BLOCKS) {
                        throw McArchiveException(
                            "命令方块数量超过上限，已停止扫描。",
                        )
                    }
                    blocks.add(block)
                }
            } catch (e: McArchiveException) {
                throw e
            } catch (e: Exception) {
                brokenEntities++
            }
        }
        if (brokenEntities > 0) {
            warnings.add(
                "$brokenEntities 处方块实体数据损坏或过大，已跳过。",
            )
        }

        val seq = buildSequences(blocks)
        warnings.addAll(seq.warnings)
        return ScanResult(
            saveName = saveName,
            encryptionState = incomingState,
            commandBlockCount = blocks.size,
            playsoundCount = seq.events.size,
            sequenceCount = seq.sequenceCount,
            durationTicks = seq.events.maxOfOrNull { it.tick } ?: 0,
            events = seq.events,
            warnings = warnings,
            title = saveName,
            discardedSequences = seq.discardedSequences,
            discardedNotes = seq.discardedNotes,
        )
    }

    private fun readBounded(file: File, maxBytes: Long): ByteArray {
        if (!file.isFile) {
            throw McArchiveException(
                "读不到 ${file.name}，存档可能不完整，请重新导入压缩包。",
            )
        }
        if (file.length() > maxBytes) {
            throw McArchiveException(
                "${file.name} 过大（超过 " +
                    "${maxBytes / 1024 / 1024}MB），已拒绝读取。",
            )
        }
        return try {
            file.readBytes()
        } catch (e: Exception) {
            throw McArchiveException(
                "读不了 ${file.name}，请重新导入压缩包。",
                e,
            )
        }
    }

    /**
     * db 文件明文获取（与 iOS plainData 同口径）：旧魔数
     * 报错；明文原样；加密且有密钥直接解密；加密但无
     * 密钥（混合状态）用默认密钥试解并校验，验不过报错。
     */
    private fun plainData(
        raw: ByteArray,
        entryLabel: String,
        key: ByteArray?,
        validate: (ByteArray) -> Boolean,
    ): ByteArray {
        if (SaveCrypto.hasOldMagic(raw)) {
            throw McArchiveException(SaveCrypto.OLD_ENCRYPTION_MESSAGE)
        }
        if (!SaveCrypto.hasMagic(raw)) return raw
        if (key != null) return SaveCrypto.decrypt(raw, key)
        val trial = SaveCrypto.decrypt(raw, SaveCrypto.DEFAULT_KEY)
        if (!validate(trial)) {
            throw McArchiveException(
                "存档加密状态不一致：$entryLabel 已加密但 " +
                    "db/CURRENT 是明文，且默认密钥试解未通过" +
                    "校验，无法可靠处理，请先用解密工具统一后再试。",
            )
        }
        return trial
    }

    /** LevelDB 表尾魔数校验（默认密钥试解采信条件）。 */
    private fun isLevelDbTablePlain(bytes: ByteArray): Boolean {
        if (bytes.size < 48) return false
        val expected = byteArrayOf(
            0x57, 0xFB.toByte(), 0x80.toByte(), 0x8B.toByte(),
            0x24, 0x75, 0x47, 0xDB.toByte(),
        )
        return expected.indices.all {
            bytes[bytes.size - 8 + it] == expected[it]
        }
    }

    // ---------------------------------------------------------------
    // 序列重建与节拍（与 iOS buildSequences 同口径）
    // ---------------------------------------------------------------

    private data class Pos(val x: Int, val y: Int, val z: Int)

    private data class SeqResult(
        val events: List<Event>,
        val sequenceCount: Int,
        val warnings: List<String>,
        val discardedSequences: Int,
        val discardedNotes: Int,
    )

    private fun buildSequences(
        blocks: List<RawBlock>,
    ): SeqResult {
        val warnings = mutableListOf<String>()
        val indexByPos = HashMap<Pos, Int>()
        var duplicatePos = 0
        for ((i, block) in blocks.withIndex()) {
            val pos = Pos(block.x, block.y, block.z)
            if (indexByPos.putIfAbsent(pos, i) != null) {
                duplicatePos++
            }
        }
        if (duplicatePos > 0) {
            warnings.add(
                "$duplicatePos 个命令方块坐标重复，排序时只认第一个。",
            )
        }
        val dirs = listOf(
            Triple(1, 0, 0), Triple(-1, 0, 0),
            Triple(0, 1, 0), Triple(0, -1, 0),
            Triple(0, 0, 1), Triple(0, 0, -1),
        )
        fun neighbors(i: Int): List<Int> {
            val b = blocks[i]
            return dirs.mapNotNull { d ->
                indexByPos[Pos(b.x + d.first, b.y + d.second, b.z + d.third)]
            }
        }
        fun coordCompare(a: Int, b: Int): Int {
            val ba = blocks[a]
            val bb = blocks[b]
            if (ba.x != bb.x) return ba.x.compareTo(bb.x)
            if (ba.y != bb.y) return ba.y.compareTo(bb.y)
            return ba.z.compareTo(bb.z)
        }

        // 邻接组件（无向六邻接，不看朝向）
        val visited = HashSet<Int>()
        val components = mutableListOf<List<Int>>()
        for (i in blocks.indices) {
            if (i in visited) continue
            val stack = mutableListOf(i)
            visited.add(i)
            val component = mutableListOf<Int>()
            while (stack.isNotEmpty()) {
                val current = stack.removeAt(stack.lastIndex)
                component.add(current)
                for (next in neighbors(current)) {
                    if (visited.add(next)) stack.add(next)
                }
            }
            if (component.any { blocks[it].isPlaysound }) {
                components.add(component)
            }
        }

        val sequences = mutableListOf<List<Int>>()
        val singletonImpulse = mutableListOf<Int>()
        var branchJumps = 0
        for (component in components) {
            if (component.size == 1 &&
                blocks[component.single()].mode == 0
            ) {
                singletonImpulse.add(component.single())
                continue
            }
            val start = component.minWithOrNull { a, b ->
                val aHead = blocks[a].mode != 2
                val bHead = blocks[b].mode != 2
                when {
                    aHead != bHead -> if (aHead) -1 else 1
                    neighbors(a).size != neighbors(b).size ->
                        neighbors(a).size.compareTo(neighbors(b).size)
                    else -> coordCompare(a, b)
                }
            } ?: component[0]
            val kd = KdTree(component, blocks)
            val order = ArrayList<Int>(component.size)
            val seen = HashSet<Int>()
            var current = start
            while (order.size < component.size) {
                order.add(current)
                seen.add(current)
                val next = neighbors(current)
                    .filter { it !in seen }
                    .minWithOrNull { a, b ->
                        val aChain = blocks[a].mode == 2
                        val bChain = blocks[b].mode == 2
                        when {
                            aChain != bChain -> if (aChain) -1 else 1
                            else -> coordCompare(a, b)
                        }
                    }
                current = if (next != null) {
                    next
                } else {
                    // 分叉死胡同：KD 树找最近未访块续上，
                    // 不全表扫描（避免 O(n²)）
                    branchJumps++
                    kd.nearestUnvisited(blocks[current], seen)
                        ?: break
                }
            }
            sequences.add(order)
        }
        if (branchJumps > 0) {
            warnings.add(
                "序列有 $branchJumps 处分叉/断点，" +
                    "排序按最近邻接续，可能与原触发顺序不完全一致。",
            )
        }

        // 孤立脉冲：同 y 同 z 一排按 x 合并，间距 >24 断开
        var impulsePlaceholder = 0
        val byRow = singletonImpulse.groupBy {
            blocks[it].y to blocks[it].z
        }
        for (row in byRow.values.sortedWith(
            compareBy({ it.first().let { i -> blocks[i].y } },
                { it.first().let { i -> blocks[i].z } }),
        )) {
            val sorted = row.sortedBy { blocks[it].x }
            var group = mutableListOf<Int>()
            fun flush() {
                if (group.size > 1) {
                    sequences.add(group)
                    impulsePlaceholder += group.size
                } else if (group.isNotEmpty()) {
                    sequences.add(group)
                }
                group = mutableListOf()
            }
            for (i in sorted) {
                if (group.isNotEmpty() &&
                    blocks[i].x - blocks[group.last()].x > 24
                ) {
                    flush()
                }
                group.add(i)
            }
            flush()
        }
        if (impulsePlaceholder > 0) {
            warnings.add(
                "$impulsePlaceholder 个脉冲 playsound 靠红石触发，" +
                    "节拍无法从方块本身恢复，已按空间顺序每步 " +
                    "1 tick 占位，导入后请校准。",
            )
        }

        sequences.sortWith { a, b ->
            when {
                a.size != b.size -> b.size.compareTo(a.size)
                else -> blocks[b[0]].x.compareTo(blocks[a[0]].x)
            }
        }
        // 每条序列先独立算真节拍（TickDelay 累计）并归一化
        // playsound（多目标 execute/@a 一律收成单份 @s，
        // 声音/音量/音调钳制校验），再做序列级去重/聚类，
        // 不再把全部序列无条件叠在一起重复发声。
        class SeqData(
            val order: Int,
            val events: List<Event>,
            val minX: Int, val maxX: Int,
            val minY: Int, val maxY: Int,
            val minZ: Int, val maxZ: Int,
        )
        var invalidNotes = 0
        val seqData = mutableListOf<SeqData>()
        for ((seqIndex, order) in sequences.withIndex()) {
            var tick = 0
            var first = true
            val evs = mutableListOf<Event>()
            for (i in order) {
                val block = blocks[i]
                val step = if (first || block.mode == 2 ||
                    block.delay > 0
                ) {
                    block.delay
                } else {
                    1
                }
                first = false
                tick = minOf(
                    tick.toLong() + step.coerceIn(0, 1_000_000),
                    (Int.MAX_VALUE / 2).toLong(),
                ).toInt()
                if (!block.isPlaysound) continue
                val parsed = parsePlaysound(block.command)
                val vol = parsed.second ?: 1.0
                if (parsed.first.isEmpty() || vol <= 0.0) {
                    invalidNotes++
                    continue
                }
                evs.add(
                    Event(
                        sequence = seqIndex + 1,
                        tick = tick,
                        command = canonicalPlaysound(
                            parsed.first, vol, parsed.third ?: 1.0,
                        ),
                        sound = parsed.first,
                        volume = vol,
                        pitch = parsed.third ?: 1.0,
                        x = block.x, y = block.y, z = block.z,
                        mode = block.mode,
                        tickDelay = block.delay,
                    ),
                )
            }
            if (evs.isEmpty()) continue
            seqData.add(
                SeqData(
                    order = seqIndex,
                    events = evs,
                    minX = evs.minOf { it.x }, maxX = evs.maxOf { it.x },
                    minY = evs.minOf { it.y }, maxY = evs.maxOf { it.y },
                    minZ = evs.minOf { it.z }, maxZ = evs.maxOf { it.z },
                ),
            )
        }
        if (invalidNotes > 0) {
            warnings.add(
                "$invalidNotes 条 playsound 声音名不合法或音量为 0，已丢弃。",
            )
        }
        var discardedSequences = 0
        var discardedNotes = 0
        fun noteKey(e: Event, baseTick: Int): String =
            "${e.tick - baseTick}|${e.sound}|" +
                "${fmtNum(e.volume ?: 1.0)}|${fmtNum(e.pitch ?: 1.0)}"
        // 精确去重：相对节拍+声音+音量+音调全同只留一条
        val exactSeen = HashSet<List<String>>()
        val deduped = mutableListOf<SeqData>()
        for (seq in seqData) {
            val baseTick = seq.events.minOf { it.tick }
            val sig = seq.events.map { noteKey(it, baseTick) }
            if (exactSeen.add(sig)) {
                deduped.add(seq)
            } else {
                discardedSequences++
                discardedNotes += seq.events.size
            }
        }
        // 近重复：Jaccard >= 0.9 只留音多的一条（同音数留先到）
        val bySize = deduped.sortedWith(
            compareByDescending<SeqData> { it.events.size }
                .thenBy { it.order },
        )
        val keptNear = mutableListOf<SeqData>()
        val keptSets = mutableListOf<Set<String>>()
        for (seq in bySize) {
            val baseTick = seq.events.minOf { it.tick }
            val set = seq.events.map { noteKey(it, baseTick) }.toSet()
            val isNearDup = keptSets.any { other ->
                val minSize = minOf(set.size, other.size)
                val maxSize = maxOf(set.size, other.size)
                if (maxSize == 0 ||
                    minSize.toDouble() / maxSize < 0.9
                ) {
                    false
                } else {
                    val inter = set.count { it in other }
                    val union = set.size + other.size - inter
                    union > 0 && inter.toDouble() / union >= 0.9
                }
            }
            if (isNearDup) {
                discardedSequences++
                discardedNotes += seq.events.size
            } else {
                keptNear.add(seq)
                keptSets.add(set)
            }
        }
        if (discardedSequences > 0) {
            warnings.add(
                "序列去重：丢弃 $discardedSequences 条重复/近重复序列" +
                    "（$discardedNotes 音），避免同一首歌多份叠音。",
            )
        }
        // 空间聚类：bbox 各向扩 32 格相交即同簇；只播主簇
        // （音最多），簇内并行轨合并，簇外排除并明示丢弃数。
        val kept = if (keptNear.isEmpty()) {
            emptyList()
        } else {
            val parent = IntArray(keptNear.size) { it }
            fun find(a: Int): Int {
                var r = a
                while (parent[r] != r) r = parent[r]
                var c = a
                while (parent[c] != r) {
                    val n = parent[c]; parent[c] = r; c = n
                }
                return r
            }
            for (i in keptNear.indices) {
                for (j in i + 1 until keptNear.size) {
                    val a = keptNear[i]
                    val b = keptNear[j]
                    val overlap =
                        a.minX - 32 <= b.maxX + 32 &&
                            b.minX - 32 <= a.maxX + 32 &&
                            a.minY - 32 <= b.maxY + 32 &&
                            b.minY - 32 <= a.maxY + 32 &&
                            a.minZ - 32 <= b.maxZ + 32 &&
                            b.minZ - 32 <= a.maxZ + 32
                    if (overlap) {
                        val ra = find(i)
                        val rb = find(j)
                        if (ra != rb) parent[rb] = ra
                    }
                }
            }
            val clusters = keptNear.indices.groupBy { find(it) }
            val mainRoot = clusters.entries.maxWithOrNull(
                compareBy<Map.Entry<Int, List<Int>>> { entry ->
                    entry.value.sumOf { keptNear[it].events.size }
                }.thenBy { it.value.size }
                    .thenBy { -it.value.minOf { i -> keptNear[i].order } },
            )?.key
            val main = mutableListOf<SeqData>()
            var clusterDroppedSeq = 0
            var clusterDroppedNotes = 0
            for ((idx, seq) in keptNear.withIndex()) {
                if (find(idx) == mainRoot) {
                    main.add(seq)
                } else {
                    clusterDroppedSeq++
                    clusterDroppedNotes += seq.events.size
                }
            }
            if (clusterDroppedSeq > 0) {
                discardedSequences += clusterDroppedSeq
                discardedNotes += clusterDroppedNotes
                warnings.add(
                    "空间聚类：主簇外 $clusterDroppedSeq 条序列" +
                        "（$clusterDroppedNotes 音）已排除，" +
                        "只播音最多的主簇（含并行轨）。",
                )
            }
            main.sortedBy { it.order }
        }
        val events = mutableListOf<Event>()
        for ((newIndex, seq) in kept.withIndex()) {
            for (e in seq.events) {
                events.add(e.copy(sequence = newIndex + 1))
            }
        }
        events.sortWith(
            compareBy({ it.tick }, { it.sequence },
                { it.x }, { it.y }, { it.z }),
        )
        return SeqResult(
            events = events,
            sequenceCount = kept.size,
            warnings = warnings,
            discardedSequences = discardedSequences,
            discardedNotes = discardedNotes,
        )
    }

    /**
     * 组件内最近未访块的 KD 树（曼哈顿距离，与 iOS
     * 分叉跳点口径一致）：建树 O(n log n)，查询平均
     * O(log n)，替代每次全表 filter+min 的 O(n²)。
     */
    private class KdTree(
        indices: List<Int>,
        private val blocks: List<RawBlock>,
    ) {
        private class Node(
            val index: Int,
            val axis: Int,
            val left: Node?,
            val right: Node?,
        )

        private val root: Node? = build(indices, 0)

        private fun coord(index: Int, axis: Int): Int =
            when (axis) {
                0 -> blocks[index].x
                1 -> blocks[index].y
                else -> blocks[index].z
            }

        private fun build(indices: List<Int>, depth: Int): Node? {
            if (indices.isEmpty()) return null
            val axis = depth % 3
            val sorted = indices.sortedBy { coord(it, axis) }
            val mid = sorted.size / 2
            return Node(
                index = sorted[mid],
                axis = axis,
                left = build(sorted.subList(0, mid), depth + 1),
                right = build(
                    sorted.subList(mid + 1, sorted.size), depth + 1,
                ),
            )
        }

        fun nearestUnvisited(from: RawBlock, seen: Set<Int>): Int? {
            var best: Int? = null
            var bestDist = Long.MAX_VALUE
            fun dist(index: Int): Long {
                val b = blocks[index]
                return abs(b.x.toLong() - from.x) +
                    abs(b.y.toLong() - from.y) +
                    abs(b.z.toLong() - from.z)
            }
            fun search(node: Node?) {
                if (node == null) return
                if (node.index !in seen) {
                    val d = dist(node.index)
                    if (d < bestDist) {
                        bestDist = d
                        best = node.index
                    }
                }
                val axisValue = when (node.axis) {
                    0 -> from.x
                    1 -> from.y
                    else -> from.z
                }
                val diff = axisValue.toLong() -
                    coord(node.index, node.axis)
                val near = if (diff <= 0) node.left else node.right
                val far = if (diff <= 0) node.right else node.left
                search(near)
                // 曼哈顿距离下远侧平面距离是下界，没可能
                // 更近就剪枝
                if (abs(diff) < bestDist) search(far)
            }
            search(root)
            return best
        }
    }

    private fun normalizeCommand(raw: String): String {
        var command = raw.replace('\n', ' ').replace('\r', ' ')
            .trim()
        if (command.startsWith("/")) command = command.drop(1)
        return command
    }

    /** 数字格式化：去尾零，防科学计数法进命令。 */
    internal fun fmtNum(v: Double): String {
        val safe = if (v.isFinite()) v else 0.0
        return String.format(Locale.US, "%.6f", safe)
            .trimEnd('0').trimEnd('.').ifBlank { "0" }
    }

    /** 单份发声规范命令：只对 @s，带 minvol=vol 不衰减。 */
    internal fun canonicalPlaysound(
        sound: String,
        volume: Double,
        pitch: Double,
    ): String {
        val vol = volume.coerceIn(0.0, 1.0)
        val pit = pitch.coerceIn(0.01, 256.0)
        return "playsound $sound @s ~ ~ ~ " +
            "${fmtNum(vol)} ${fmtNum(pit)} ${fmtNum(vol)}"
    }

    /** 分词：尊重 [] 选择器参数与引号内的空格（多目标/区间）。 */
    private fun tokenize(command: String): List<String> {
        val tokens = mutableListOf<String>()
        val sb = StringBuilder()
        var depth = 0
        var inQuote = false
        var escaped = false
        for (c in command) {
            when {
                escaped -> { sb.append(c); escaped = false }
                c == '\\' && inQuote -> { sb.append(c); escaped = true }
                c == '"' -> { sb.append(c); inQuote = !inQuote }
                !inQuote && c == '[' -> { depth++; sb.append(c) }
                !inQuote && c == ']' -> {
                    if (depth > 0) depth--; sb.append(c)
                }
                !inQuote && depth == 0 && c.isWhitespace() -> {
                    if (sb.isNotEmpty()) {
                        tokens.add(sb.toString()); sb.clear()
                    }
                }
                else -> sb.append(c)
            }
        }
        if (sb.isNotEmpty()) tokens.add(sb.toString())
        return tokens
    }

    /**
     * 解析 playsound 声音/音量/音调（真节拍归一化加固）：
     * 认 execute 嵌套、多目标选择器（@a/@s/@e[scores={..}]）、
     * 相对/绝对坐标三种写法；声音名只认 [a-z0-9_.:-]，
     * 音量钳 0..1、音调钳 0.01..256，非有限数丢弃该字段。
     */
    private fun parsePlaysound(
        command: String,
    ): Triple<String, Double?, Double?> {
        val tokens = tokenize(normalizeCommand(command))
        val at = tokens.indexOfFirst {
            it.lowercase(Locale.US) == "playsound"
        }
        if (at < 0 || at + 1 >= tokens.size) {
            return Triple("", null, null)
        }
        val sound = tokens[at + 1].lowercase(Locale.US)
        if (!sound.matches(Regex("[a-z0-9][a-z0-9_.:-]*"))) {
            return Triple("", null, null)
        }
        var rest = tokens.drop(at + 3) // 跳过目标选择器（多目标只取一份）
        val first = rest.firstOrNull()
        if (first != null && (first.contains('~') ||
                first.contains('^'))
        ) {
            rest = rest.drop(1)
            while (rest.firstOrNull()?.let {
                    it.contains('~') || it.contains('^')
                } == true
            ) {
                rest = rest.drop(1)
            }
        } else if (rest.size >= 3 &&
            rest.take(3).all { it.toDoubleOrNull() != null }
        ) {
            rest = rest.drop(3)
        }
        val numbers = rest.mapNotNull { it.toDoubleOrNull() }
            .filter { it.isFinite() }
        val vol = numbers.getOrNull(0)?.coerceIn(0.0, 1.0)
        val pitch = numbers.getOrNull(1)?.coerceIn(0.01, 256.0)
        return Triple(sound, vol, pitch)
    }

    // ---------------------------------------------------------------
    // 转换文件（节拍表 JSON + .mcfunction）
    // ---------------------------------------------------------------

    /**
     * 输出名净化 = 游戏函数名净化（与 iOS 同口径）：
     * 只认小写字母/数字/下划线/连字符，中文/大写
     * 游戏报「没有找到函数」；纯中文名退 fallback
     * 加原名短哈希防撞名。
     */
    fun sanitizeOutputName(raw: String, fallback: String): String {
        var cleaned = raw.lowercase(Locale.ROOT).map { c ->
            if (c in 'a'..'z' || c in '0'..'9' ||
                c == '_' || c == '-') c else '_'
        }.joinToString("")
        while (cleaned.contains("__")) {
            cleaned = cleaned.replace("__", "_")
        }
        cleaned = cleaned.trim('_', '-')
        if (cleaned.length > 48) {
            cleaned = cleaned.take(48).trim('_', '-')
        }
        if (cleaned.none { it in 'a'..'z' }) {
            // 中文/空名统一 playsound_<hash>（UI/回执/包内一致），
            // 不再随调用方 fallback 漂移
            return "playsound_" +
                shortHash(raw.ifBlank { "playsound" })
        }
        if (cleaned.first() in '0'..'9') cleaned = "m_$cleaned"
        return cleaned
    }

    fun shortHash(text: String): String {
        var hash = 0x811c9dc5.toInt()
        for (byte in text.toByteArray(Charsets.UTF_8)) {
            hash = hash xor (byte.toInt() and 0xFF)
            hash *= 0x01000193
        }
        return "%06x".format(hash and 0xFFFFFF)
    }

    fun stableUUID(seed: String): String {
        val bytes = ByteArray(16)
        var state = 0x811c9dc5.toInt()
        for (i in 0 until 16) {
            for (byte in seed.toByteArray(Charsets.UTF_8)) {
                state = state xor
                    ((byte.toInt() and 0xFF) + i)
                state *= 0x01000193
                state = state xor (state ushr 13)
            }
            bytes[i] = (state ushr 8).toByte()
        }
        bytes[6] = ((bytes[6].toInt() and 0x0F) or 0x40).toByte()
        bytes[8] = ((bytes[8].toInt() and 0x3F) or 0x80).toByte()
        val hex = bytes.joinToString("") {
            "%02x".format(it.toInt() and 0xFF)
        }
        return hex.substring(0, 8) + "-" +
            hex.substring(8, 12) + "-" +
            hex.substring(12, 16) + "-" +
            hex.substring(16, 20) + "-" +
            hex.substring(20, 32)
    }

    /** 播放指令：行为包启用后进游戏输入。 */
    fun playCommand(outputName: String): String =
        "/function ${sanitizeOutputName(outputName, "playsound")}"

    /** 一步注入函数回执（UI 明示，不假成功）。 */
    data class InjectFunctionResult(
        val base: String,
        val playCommand: String,
        val noteCount: Int,
        val bucketCount: Int,
        val commandsPatched: Boolean,
        val encryptionNote: String,
        val discardedSequences: Int,
        val discardedNotes: Int,
    )

    /** 调度后的一音（合并/摊开后口径）。 */
    private data class ScheduledNote(
        val tick: Int,
        val sound: String,
        val volume: Double,
        val pitch: Double,
    )

    /**
     * 音符调度：同 tick 同声同调能量合并（单份不叠音）；
     * 选曲路径每 tick 最多 24 音，超出的顺延到后续 tick
     * 摊开、不删音（总时长随之延长）；扫描路径保原节拍。
     */
    private fun scheduleNotes(result: ScanResult): List<ScheduledNote> {
        val groups = LinkedHashMap<Triple<Int, String, String>, Pair<ScheduledNote, Double>>()
        for (event in result.events) {
            val parsed = if (event.sound.isNotEmpty()) {
                Triple(event.sound, event.volume, event.pitch)
            } else {
                parsePlaysound(event.command)
            }
            val vol = (parsed.second ?: 1.0).coerceIn(0.0, 1.0)
            if (parsed.first.isEmpty() || vol <= 0.0) continue
            val pitch = (parsed.third ?: 1.0).coerceIn(0.01, 256.0)
            val tick = event.tick.coerceAtLeast(0)
            val key = Triple(tick, parsed.first, fmtNum(pitch))
            val old = groups[key]
            groups[key] = if (old == null) {
                ScheduledNote(tick, parsed.first, vol, pitch) to vol * vol
            } else {
                old.first to old.second + vol * vol
            }
        }
        val merged = groups.values.mapNotNull { (note, energy) ->
            val vol = minOf(
                1.0,
                kotlin.math.round(kotlin.math.sqrt(energy) * 100.0) / 100.0,
            )
            if (vol <= 0.0) null else note.copy(volume = vol)
        }.sortedWith(compareBy({ it.tick }, { it.sound }, { it.pitch }))
        if (!result.spreadNotes) return merged
        val perTick = HashMap<Int, Int>()
        val out = ArrayList<ScheduledNote>(merged.size)
        for (note in merged) {
            var t = note.tick
            while ((perTick[t] ?: 0) >= 24) t++
            perTick[t] = (perTick[t] ?: 0) + 1
            out.add(if (t == note.tick) note else note.copy(tick = t))
        }
        return out.sortedWith(
            compareBy({ it.tick }, { it.sound }, { it.pitch }),
        )
    }

    private fun actionbarLine(
        clock: String,
        atTick: Int,
        title: String,
        pct: Int,
        remainTicks: Int,
        totalTicks: Int,
        ended: Boolean,
    ): String {
        fun mmss(ticks: Int): String {
            val sec = (ticks.coerceAtLeast(0) + 19) / 20
            return "${sec / 60}:${"%02d".format(sec % 60)}"
        }
        val filled = (pct.coerceIn(0, 100) * 20 + 50) / 100
        val bar = "█".repeat(filled) + "░".repeat(20 - filled)
        val line2 = if (ended) {
            "$bar 100% · 播放结束 · 总 ${mmss(totalTicks)}"
        } else {
            "$bar $pct% · 剩余 ${mmss(remainTicks)} / 总 ${mmss(totalTicks)}"
        }
        val text = "♪ $title\n$line2"
        return "execute @s[scores={$clock=$atTick,p=1}] ~~~ " +
            "titleraw @s actionbar {\"rawtext\":[{\"text\":" +
            jsonString(text) + "}]}"
    }

    /**
     * 生成行为包 .mcpack + 节拍表 + 启动函数副本。
     * 单份发声：每玩家时钟 mcw_<hash>、开关 mcw_<hash>p、镜像
     * #mcw<hash>；tick 初始化中途加入者（无分/开关为 0
     * 者同步镜像）、推进时钟、按 20 tick 分桶 dispatch；
     * 桶内每音 execute @s[scores={时钟=t,p=1}] 眼高发声
     * playsound <声> @s ~ ~ ~ vol pitch minvol，
     * 禁 playsound @a 嵌套（一人一份不叠音）。
     * 活动栏每桶（20 tick）更新两行原曲名+进度/剩余/总，
     * 结尾 100%+结束提示，曲名 JSON 完整转义。
     * 生成后回读自检（音数/桶/tick.json/函数名），
     * 不过抛错，调用方不得分享坏包。
     */
    fun makeExportFiles(
        result: ScanResult,
        outputName: String,
    ): List<ExportFile> {
        val base = sanitizeOutputName(outputName, "playsound")
        val title = result.title.ifBlank { base }
            .replace("\n", " ").replace("\r", " ").trim()
            .ifBlank { "音乐" }
        val notes = scheduleNotes(result)
        require(notes.isNotEmpty()) { "没有可生成的 playsound 音符" }
        val totalTicks = maxOf(1, notes.maxOf { it.tick })
        val endTick = totalTicks + 1
        val bucketCount = endTick / 20 + 1
        val hash = shortHash(base)
        val clock = "mcw_$hash"
        val playing = "${clock}p"
        val mirror = "#mcw$hash"
        val tag = "mcw${hash}i"
        fun commentSafe(text: String) =
            text.replace("\n", " ").replace("\r", " ")
        val startText = listOf(
            "# ${commentSafe(base)} 启动：/function $base",
            "# 曲名：${commentSafe(title)} · ${notes.size} 音 · " +
                "时长 $totalTicks tick · 停止：/function ${base}_stop",
            "gamerule commandblockoutput false",
            "gamerule sendcommandfeedback false",
            "scoreboard objectives add $clock dummy",
            "scoreboard objectives add $playing dummy",
            "tag @a remove $tag",
            "scoreboard players set $mirror $clock -1",
            "scoreboard players set $mirror $playing 1",
            "scoreboard players set @a $clock -1",
            "scoreboard players set @a $playing 1",
            "tag @a add $tag",
            "titleraw @a actionbar {\"rawtext\":[{\"text\":" +
                jsonString("♪ $title\n开始播放 · 停止 /function ${base}_stop") +
                "}]}",
        ).joinToString("\n") + "\n"
        val stopText = listOf(
            "# ${commentSafe(base)} 停止",
            "scoreboard players set @a $playing 0",
            "scoreboard players set $mirror $playing 0",
            "titleraw @a actionbar {\"rawtext\":[{\"text\":" +
                jsonString("♪ $title\n已停止") + "}]}",
        ).joinToString("\n") + "\n"
        val tickLines = mutableListOf(
            "# ${commentSafe(base)} 每 tick 调度" +
                "（tick.json 注册，勿手动运行）",
            "scoreboard objectives add $clock dummy",
            "scoreboard objectives add $playing dummy",
            // 中途加入者初始化：无时钟分者先标记已初始化者，
            // 未标记的从镜像同步时钟与开关，再统一打标记
            "execute @a[scores={$clock=-2147483648..2147483647}] " +
                "~~~ tag @s add $tag",
            "execute @a[tag=!$tag] ~~~ scoreboard players " +
                "operation @s $clock = $mirror $clock",
            "execute @a[tag=!$tag] ~~~ scoreboard players " +
                "operation @s $playing = $mirror $playing",
            "tag @a add $tag",
            // 离线错过启动、重进时开关为 0 者同步镜像（停播时
            // 镜像开关同为 0，同步无副作用）
            "execute @a[scores={$playing=0}] ~~~ scoreboard players " +
                "operation @s $clock = $mirror $clock",
            "execute @a[scores={$playing=0}] ~~~ scoreboard players " +
                "operation @s $playing = $mirror $playing",
            // 推进镜像（只由一名播放中玩家触发一次）与每玩家时钟
            "execute @a[scores={$playing=1},c=1] ~~~ scoreboard " +
                "players add $mirror $clock 1",
            "execute @a[scores={$playing=1}] ~~~ scoreboard " +
                "players add @s $clock 1",
        )
        for (b in 0 until bucketCount) {
            val lo = b * 20
            val hi = lo + 19
            tickLines.add(
                "execute @a[scores={$clock=$lo..$hi,$playing=1}] " +
                    "~~~ function ${base}_b$b",
            )
        }
        val tickText = tickLines.joinToString("\n") + "\n"
        val notesByBucket = notes.groupBy { it.tick / 20 }
        val bucketTexts = (0 until bucketCount).map { b ->
            val lo = b * 20
            val lines = mutableListOf(
                "# ${commentSafe(base)} 桶 $b（tick $lo..${lo + 19}）",
            )
            if (lo <= totalTicks) {
                val pct = (lo.toLong() * 100 / totalTicks).toInt()
                    .coerceIn(0, 100)
                lines.add(
                    actionbarLine(
                        clock, lo, title, pct,
                        totalTicks - lo, totalTicks, ended = false,
                    ),
                )
            }
            for (note in notesByBucket[b].orEmpty()) {
                lines.add(
                    "execute @s[scores={$clock=${note.tick},$playing=1}] " +
                        "~ ~1.62 ~ playsound ${note.sound} @s ~ ~ ~ " +
                        "${fmtNum(note.volume)} ${fmtNum(note.pitch)} " +
                        fmtNum(note.volume),
                )
            }
            if (endTick / 20 == b) {
                lines.add(
                    actionbarLine(
                        clock, endTick, title, 100,
                        0, totalTicks, ended = true,
                    ),
                )
                lines.add(
                    "execute @s[scores={$clock=$endTick,$playing=1}] ~~~ " +
                        "scoreboard players set @s $playing 0",
                )
                lines.add(
                    "execute @s[scores={$clock=$endTick,$playing=1}] ~~~ " +
                        "scoreboard players set $mirror $playing 0",
                )
            }
            lines.joinToString("\n") + "\n"
        }
        val manifest = "{\n" +
            "  \"format_version\": 2,\n" +
            "  \"header\": {\n" +
            "    \"name\": " +
                jsonString("MC音乐工坊 · $title") + ",\n" +
            "    \"description\": " +
                jsonString("函数播放：/function $base（${notes.size} 音）") +
                ",\n" +
            "    \"uuid\": \"${stableUUID("header:$base")}\",\n" +
            "    \"version\": [1, 0, 0],\n" +
            "    \"min_engine_version\": [1, 16, 0]\n" +
            "  },\n" +
            "  \"modules\": [{\n" +
            "    \"type\": \"data\",\n" +
            "    \"uuid\": \"${stableUUID("module:$base")}\",\n" +
            "    \"version\": [1, 0, 0]\n" +
            "  }]\n" +
            "}\n"
        val packBytes = ByteArrayOutputStream().use { baos ->
            ZipOutputStream(baos).use { zip ->
                fun entry(name: String, text: String) {
                    zip.putNextEntry(ZipEntry(name))
                    zip.write(text.toByteArray(Charsets.UTF_8))
                    zip.closeEntry()
                }
                entry("manifest.json", manifest)
                entry("functions/$base.mcfunction", startText)
                entry("functions/${base}_tick.mcfunction", tickText)
                entry("functions/${base}_stop.mcfunction", stopText)
                for ((b, text) in bucketTexts.withIndex()) {
                    entry("functions/${base}_b$b.mcfunction", text)
                }
                entry(
                    "functions/tick.json",
                    "{\"values\":[\"${base}_tick\"]}\n",
                )
            }
            baos.toByteArray()
        }
        // 生成自检回读：不过不交坏包
        verifyFunctionPack(packBytes, base, notes.size, bucketCount)
        val scheduledResult = result.copy(
            events = notes.mapIndexed { i, note ->
                Event(
                    sequence = 1, tick = note.tick,
                    command = canonicalPlaysound(
                        note.sound, note.volume, note.pitch,
                    ),
                    sound = note.sound, volume = note.volume,
                    pitch = note.pitch,
                    x = 0, y = 0, z = 0, mode = 2, tickDelay = 0,
                ).copy(sequence = i + 1)
            },
            playsoundCount = notes.size,
            durationTicks = totalTicks,
            title = title,
        )
        val json = beatTableJson(scheduledResult, base)
        return listOf(
            ExportFile("$base.mcpack", packBytes),
            ExportFile(
                "$base-节拍表.json",
                json.toByteArray(Charsets.UTF_8),
            ),
            ExportFile(
                "$base.mcfunction",
                startText.toByteArray(Charsets.UTF_8),
            ),
        )
    }

    /**
     * 行为包回读自检：函数名合法、manifest/tick.json/
     * 启动/停止/每桶齐全、桶内音数与调度一致、
     * 无 playsound @a 嵌套、tick dispatch 桶数一致。
     */
    fun verifyFunctionPack(
        packBytes: ByteArray,
        base: String,
        expectedNotes: Int,
        expectedBuckets: Int,
    ) {
        require(base.matches(Regex("[a-z][a-z0-9_-]*"))) {
            "函数名不合法：$base"
        }
        val inner = readZipEntries(packBytes)
        fun text(name: String): String =
            inner[name]?.toString(Charsets.UTF_8)
                ?: throw IllegalStateException("行为包自检失败：缺 $name")
        require(text("manifest.json").contains(stableUUID("header:$base"))) {
            "行为包自检失败：manifest UUID 不一致"
        }
        require(
            text("functions/tick.json").contains("\"${base}_tick\""),
        ) { "行为包自检失败：tick.json 未注册 ${base}_tick" }
        text("functions/$base.mcfunction")
        text("functions/${base}_stop.mcfunction")
        val tickText = text("functions/${base}_tick.mcfunction")
        val dispatch = tickText.lines().count {
            it.contains("function ${base}_b")
        }
        require(dispatch == expectedBuckets) {
            "行为包自检失败：桶 dispatch $dispatch != $expectedBuckets"
        }
        var noteLines = 0
        for (b in 0 until expectedBuckets) {
            val bucket = text("functions/${base}_b$b.mcfunction")
            for (line in bucket.lines()) {
                if (!line.contains(" playsound ")) continue
                noteLines++
                require(!line.contains(" playsound ") ||
                    !Regex("playsound\\s+\\S+\\s+@a\\b").containsMatchIn(line)) {
                    "行为包自检失败：桶内 playsound @a 嵌套"
                }
                require(line.contains("@s[scores={mcw_")) {
                    "行为包自检失败：桶内音符未按每玩家时钟门控"
                }
            }
        }
        require(noteLines == expectedNotes) {
            "行为包自检失败：音数 $noteLines != $expectedNotes"
        }
    }

    private fun readZipEntries(bytes: ByteArray): Map<String, ByteArray> {
        val inner = LinkedHashMap<String, ByteArray>()
        java.util.zip.ZipInputStream(bytes.inputStream()).use { zip ->
            var e = zip.nextEntry
            while (e != null) {
                if (!e.isDirectory) inner[e.name] = zip.readBytes()
                e = zip.nextEntry
            }
        }
        return inner
    }

    /** 当前曲目直导：命令列表组装成扫描结果走同一行为包生成。 */
    fun songResult(
        title: String,
        events: List<Pair<Int, String>>,
    ): ScanResult = ScanResult(
        saveName = title,
        encryptionState = McSaveEncryptionState.PLAIN,
        commandBlockCount = 0,
        playsoundCount = events.size,
        sequenceCount = 1,
        durationTicks = events.maxOfOrNull { it.first } ?: 0,
        events = events.mapIndexed { i, (tick, cmd) ->
            val parsed = parsePlaysound(cmd)
            Event(
                i, tick, cmd, parsed.first,
                parsed.second, parsed.third, 0, 0, 0, 0, 0,
            )
        },
        warnings = emptyList(),
        title = title,
        spreadNotes = true,
    )

    /** 注册文件合并：损坏拒绝，不静默清空原有行为包注册。 */
    private fun mergeRegistration(
        existing: String?,
        uuid: String,
        label: String,
    ): String {
        val regEntry = "{\"pack_id\":\"$uuid\",\"version\":[1,0,0]}"
        if (existing == null) return "[$regEntry]\n"
        val trimmed = existing.trim()
        require(trimmed.startsWith("[") && trimmed.endsWith("]")) {
            "存档 $label 注册文件损坏，已拒绝注入（未清空原注册）"
        }
        if (trimmed.contains(uuid)) return existing
        val inner = trimmed.drop(1).dropLast(1).trim()
        return if (inner.isEmpty()) {
            "[$regEntry]\n"
        } else {
            "[$inner,$regEntry]\n"
        }
    }

    /** level.dat 命令开关打开（副本）：解析失败拒绝不明示假成功。 */
    private fun patchLevelDatCommands(raw: ByteArray): ByteArray {
        require(raw.size > 8) { "存档 level.dat 太小，已拒绝注入函数" }
        val fields = try {
            NbtReader(raw.copyOfRange(8, raw.size)).readRootTyped()
        } catch (e: Exception) {
            throw IllegalStateException(
                "存档 level.dat 解析失败，已拒绝注入函数：${e.message}",
                e,
            )
        }
        val patched = LinkedHashMap(fields)
        for (name in listOf(
            "cheatsEnabled", "commandsEnabled", "commandblocksenabled",
        )) {
            patched[name] = NbtValue.ByteVal(1)
        }
        val nbt = writeTypedCompound("", patched)
        val out = ByteArrayOutputStream()
        for (i in 0..3) out.write(raw[i].toInt() and 0xFF)
        for (i in 0..3) out.write((nbt.size shr (8 * i)) and 0xFF)
        out.write(nbt)
        return out.toByteArray()
    }

    /**
     * 一步注入函数：拷贝存档 zip，行为包写进
     * behavior_packs/mcw_<base>/，双写注册
     * world_behavior_packs.json 与
     * netease_world_behavior_packs.json（无条件两文件，
     * 损坏拒绝不静默清空），level.dat 打开命令开关，
     * db 字节原样拷贝即加密跟随原存档。原存档不动。
     * 写完回读自检（音数/桶/tick.json/双注册/函数名），
     * 不过删坏件抛错，不分享。
     */
    fun injectFunctionIntoSaveZip(
        save: File,
        out: File,
        result: ScanResult,
        outputName: String,
    ): InjectFunctionResult {
        val base = sanitizeOutputName(outputName, "playsound")
        val packDir = "behavior_packs/mcw_$base/"
        val packFiles = makeExportFiles(result, outputName)
        val inner = readZipEntries(packFiles[0].bytes)
        val notes = scheduleNotes(result)
        val bucketCount = (maxOf(1, notes.maxOf { it.tick }) + 1) / 20 + 1
        var registration: String? = null
        var neteaseRegistration: String? = null
        var levelDatName: String? = null
        var levelDatRaw: ByteArray? = null
        var dbEncrypted: Boolean? = null
        java.util.zip.ZipInputStream(save.inputStream()).use { zip ->
            var e = zip.nextEntry
            while (e != null) {
                val name = e.name
                when {
                    name == "level.dat" ||
                        name.endsWith("/level.dat") -> {
                        val data = zip.readBytes()
                        if (levelDatName == null ||
                            name.length < levelDatName!!.length
                        ) {
                            levelDatName = name
                            levelDatRaw = data
                        }
                    }
                    name.endsWith("netease_world_behavior_packs.json") ->
                        neteaseRegistration =
                            zip.readBytes().toString(Charsets.UTF_8)
                    name.endsWith("world_behavior_packs.json") ->
                        registration =
                            zip.readBytes().toString(Charsets.UTF_8)
                    name.endsWith("db/CURRENT") -> {
                        val data = zip.readBytes()
                        dbEncrypted = SaveCrypto.hasMagic(data)
                    }
                    else -> zip.readBytes()
                }
                e = zip.nextEntry
            }
        }
        val worldRoot = levelDatName?.removeSuffix("level.dat")
            ?: throw IllegalStateException(
                "存档里找不到 level.dat，已拒绝注入函数",
            )
        val patchedLevelDat = patchLevelDatCommands(levelDatRaw!!)
        val uuid = stableUUID("header:$base")
        val regText = mergeRegistration(
            registration, uuid, "world_behavior_packs.json",
        )
        val neteaseRegText = mergeRegistration(
            neteaseRegistration, uuid,
            "netease_world_behavior_packs.json",
        )
        try {
            java.util.zip.ZipOutputStream(out.outputStream()).use { zip ->
                val written = HashSet<String>()
                fun put(name: String, bytes: ByteArray) {
                    if (!written.add(name)) return
                    zip.putNextEntry(ZipEntry(name))
                    zip.write(bytes)
                    zip.closeEntry()
                }
                java.util.zip.ZipInputStream(save.inputStream()).use { zin ->
                    var e = zin.nextEntry
                    while (e != null) {
                        val data = zin.readBytes()
                        val skip = e.name.startsWith(worldRoot + packDir) ||
                            e.name == worldRoot +
                                "world_behavior_packs.json" ||
                            e.name == worldRoot +
                                "netease_world_behavior_packs.json" ||
                            e.name == levelDatName
                        if (!skip && !e.isDirectory) put(e.name, data)
                        e = zin.nextEntry
                    }
                }
                for ((name, bytes) in inner) {
                    put(worldRoot + packDir + name, bytes)
                }
                put(worldRoot + "level.dat", patchedLevelDat)
                put(
                    worldRoot + "world_behavior_packs.json",
                    regText.toByteArray(Charsets.UTF_8),
                )
                put(
                    worldRoot + "netease_world_behavior_packs.json",
                    neteaseRegText.toByteArray(Charsets.UTF_8),
                )
            }
            // 回读自检：双注册含 UUID、包内 tick.json/桶/音数齐
            val check = LinkedHashMap<String, ByteArray>()
            java.util.zip.ZipInputStream(out.inputStream()).use { zip ->
                var e = zip.nextEntry
                while (e != null) {
                    if (e.name.startsWith(worldRoot + packDir) ||
                        e.name == worldRoot +
                            "world_behavior_packs.json" ||
                        e.name == worldRoot +
                            "netease_world_behavior_packs.json"
                    ) {
                        check[e.name] = zip.readBytes()
                    } else {
                        zip.readBytes()
                    }
                    e = zip.nextEntry
                }
            }
            for (regName in listOf(
                "world_behavior_packs.json",
                "netease_world_behavior_packs.json",
            )) {
                val text = check[worldRoot + regName]
                    ?.toString(Charsets.UTF_8)
                require(text != null && text.contains(uuid)) {
                    "注入自检失败：$regName 未注册"
                }
            }
            val packCheck = check.entries
                .filter { it.key.startsWith(worldRoot + packDir) }
                .associate {
                    it.key.removePrefix(worldRoot + packDir) to it.value
                }
            val repacked = ByteArrayOutputStream().use { baos ->
                ZipOutputStream(baos).use { zip ->
                    for ((name, bytes) in packCheck) {
                        zip.putNextEntry(ZipEntry(name))
                        zip.write(bytes)
                        zip.closeEntry()
                    }
                }
                baos.toByteArray()
            }
            verifyFunctionPack(repacked, base, notes.size, bucketCount)
        } catch (e: Throwable) {
            out.delete()
            throw e
        }
        return InjectFunctionResult(
            base = base,
            playCommand = "/function $base",
            noteCount = notes.size,
            bucketCount = bucketCount,
            commandsPatched = true,
            encryptionNote = when (dbEncrypted) {
                true -> "加密跟随原存档（网易加密 db 字节未改）"
                false -> "加密跟随原存档（明文 db 未改）"
                null -> "未见 db/CURRENT，db 条目原样拷贝"
            },
            discardedSequences = result.discardedSequences,
            discardedNotes = result.discardedNotes,
        )
    }

    /** 节拍表 JSON：字段与 iOS BeatTable 一致，键按字母序。 */
    private fun beatTableJson(result: ScanResult, base: String): String {
        val sb = StringBuilder()
        sb.append("{\n")
        sb.append("  \"title\" : ")
            .append(jsonString(result.title)).append(",\n")
        sb.append("  \"discardedNotes\" : ")
            .append(result.discardedNotes).append(",\n")
        sb.append("  \"discardedSequences\" : ")
            .append(result.discardedSequences).append(",\n")
        sb.append("  \"commandBlockCount\" : ")
            .append(result.commandBlockCount).append(",\n")
        sb.append("  \"durationTicks\" : ")
            .append(result.durationTicks).append(",\n")
        sb.append("  \"events\" : [")
        if (result.events.isNotEmpty()) sb.append("\n")
        result.events.forEachIndexed { index, event ->
            sb.append("    {\n")
            sb.append("      \"command\" : ")
                .append(jsonString(event.command)).append(",\n")
            sb.append("      \"mode\" : ").append(event.mode)
                .append(",\n")
            event.pitch?.let {
                sb.append("      \"pitch\" : ").append(jsonNumber(it))
                    .append(",\n")
            }
            sb.append("      \"sequence\" : ").append(event.sequence)
                .append(",\n")
            sb.append("      \"sound\" : ")
                .append(jsonString(event.sound)).append(",\n")
            sb.append("      \"tick\" : ").append(event.tick)
                .append(",\n")
            sb.append("      \"tickDelay\" : ").append(event.tickDelay)
                .append(",\n")
            event.volume?.let {
                sb.append("      \"volume\" : ").append(jsonNumber(it))
                    .append(",\n")
            }
            sb.append("      \"x\" : ").append(event.x).append(",\n")
            sb.append("      \"y\" : ").append(event.y).append(",\n")
            sb.append("      \"z\" : ").append(event.z).append("\n")
            sb.append("    }")
            if (index < result.events.lastIndex) sb.append(",")
            sb.append("\n")
        }
        if (result.events.isNotEmpty()) sb.append("  ")
        sb.append("],\n")
        sb.append("  \"incomingEncryptionState\" : ")
            .append(jsonString(result.encryptionState.label))
            .append(",\n")
        sb.append("  \"name\" : ").append(jsonString(base))
            .append(",\n")
        sb.append("  \"playsoundCount\" : ")
            .append(result.playsoundCount).append(",\n")
        sb.append("  \"sequenceCount\" : ")
            .append(result.sequenceCount).append(",\n")
        sb.append("  \"sourceSave\" : ")
            .append(jsonString(result.saveName)).append(",\n")
        sb.append("  \"warnings\" : [")
        if (result.warnings.isNotEmpty()) sb.append("\n")
        result.warnings.forEachIndexed { index, warning ->
            sb.append("    ").append(jsonString(warning))
            if (index < result.warnings.lastIndex) sb.append(",")
            sb.append("\n")
        }
        if (result.warnings.isNotEmpty()) sb.append("  ")
        sb.append("]\n")
        sb.append("}")
        return sb.toString()
    }

    private fun jsonString(raw: String): String {
        val sb = StringBuilder("\"")
        for (c in raw) {
            when (c) {
                '"' -> sb.append("\\\"")
                '\\' -> sb.append("\\\\")
                '\n' -> sb.append("\\n")
                '\r' -> sb.append("\\r")
                '\t' -> sb.append("\\t")
                '\b' -> sb.append("\\b")
                '\u000C' -> sb.append("\\f")
                else -> if (c.code < 0x20) {
                    sb.append(
                        String.format(Locale.US, "\\u%04x", c.code),
                    )
                } else {
                    sb.append(c)
                }
            }
        }
        return sb.append('"').toString()
    }

    private fun jsonNumber(value: Double): String =
        if (value == value.toLong().toDouble()) {
            value.toLong().toString()
        } else {
            value.toString()
        }

    // ---------------------------------------------------------------
    // 多根 NBT 有界解析（只取命令方块字段，其余跳读）
    // ---------------------------------------------------------------

    /**
     * 方块实体 value 是连续小端 NBT compound 根流，
     * 一根一个实体，尾部全零 padding 视为结束。逐根
     * 只捕获 id/Command/LPCommandMode/TickDelay/auto/
     * x/y/z，其余字段有界跳读；深度/长度全封顶，
     * 损坏抛 IllegalArgumentException 由调用方计数跳过。
     */
    private class NbtEntityReader(private val data: ByteArray) {
        private var pos = 0

        fun forEachCommandBlock(emit: (RawBlock) -> Unit) {
            while (pos < data.size) {
                // 尾部全零 padding 视为结束
                if (data[pos] == 0.toByte()) {
                    require(
                        (pos until data.size).all {
                            data[it] == 0.toByte()
                        },
                    ) { "NBT 根之间出现异常零字节" }
                    return
                }
                readRoot()?.let(emit)
            }
        }

        private fun readRoot(): RawBlock? {
            val type = readByte()
            require(type == 10) { "NBT 根不是 compound" }
            readName() // 根名忽略
            var id: String? = null
            var command: String? = null
            var mode: Int? = null
            var delay: Int? = null
            var auto: Int? = null
            var x: Int? = null
            var y: Int? = null
            var z: Int? = null
            while (true) {
                val fieldType = readByte()
                if (fieldType == 0) break
                val name = readName()
                when (name) {
                    "id" -> if (id == null && fieldType == 8) {
                        id = readString()
                    } else {
                        skipPayload(fieldType, 0)
                    }
                    "Command" -> if (command == null &&
                        fieldType == 8
                    ) {
                        command = readString()
                    } else {
                        skipPayload(fieldType, 0)
                    }
                    "LPCommandMode" -> mode =
                        readIntField(fieldType, mode)
                    "TickDelay" -> delay =
                        readIntField(fieldType, delay)
                    "auto" -> auto = readIntField(fieldType, auto)
                    "x" -> x = readIntField(fieldType, x)
                    "y" -> y = readIntField(fieldType, y)
                    "z" -> z = readIntField(fieldType, z)
                    else -> skipPayload(fieldType, 0)
                }
            }
            if (id != "CommandBlock" || command == null) return null
            return RawBlock(
                command = command,
                mode = mode ?: 0,
                delay = (delay ?: 0).coerceIn(0, 1_000_000),
                auto = auto ?: 0,
                x = x ?: 0,
                y = y ?: 0,
                z = z ?: 0,
            )
        }

        /** 整数类字段：byte/short/int/long 认，其余跳读留空。 */
        private fun readIntField(type: Int, existing: Int?): Int? {
            val value: Long? = when (type) {
                1 -> readByte().toLong()
                2 -> readShort().toLong()
                3 -> readInt().toLong()
                4 -> readLong()
                else -> {
                    skipPayload(type, 0)
                    null
                }
            }
            if (existing != null || value == null) return existing
            return if (value in Int.MIN_VALUE..Int.MAX_VALUE) {
                value.toInt()
            } else {
                null
            }
        }

        private fun requireAvailable(count: Int) {
            require(count >= 0 && pos <= data.size - count) {
                "NBT 数据截断"
            }
        }

        private fun readByte(): Int {
            requireAvailable(1)
            return data[pos++].toInt()
        }

        private fun readShort(): Int {
            requireAvailable(2)
            val v = (data[pos].toInt() and 0xFF) or
                ((data[pos + 1].toInt() and 0xFF) shl 8)
            pos += 2
            // 有符号 short
            return if (v >= 0x8000) v - 0x10000 else v
        }

        private fun readInt(): Int {
            requireAvailable(4)
            var v = 0
            for (i in 0..3) {
                v = v or ((data[pos + i].toInt() and 0xFF) shl (8 * i))
            }
            pos += 4
            return v
        }

        private fun readLong(): Long {
            requireAvailable(8)
            var v = 0L
            for (i in 0..7) {
                v = v or
                    ((data[pos + i].toLong() and 0xFF) shl (8 * i))
            }
            pos += 8
            return v
        }

        private fun readName(): String {
            requireAvailable(2)
            val len = (data[pos].toInt() and 0xFF) or
                ((data[pos + 1].toInt() and 0xFF) shl 8)
            pos += 2
            requireAvailable(len)
            val s = String(data, pos, len, Charsets.UTF_8)
            pos += len
            return s
        }

        private fun readString(): String = readName()

        private fun skipBytes(count: Long) {
            require(count >= 0 && count <= data.size - pos) {
                "NBT 数据截断或长度异常"
            }
            pos += count.toInt()
        }

        private fun skipPayload(type: Int, depth: Int) {
            require(depth <= 64) { "NBT 嵌套过深" }
            when (type) {
                1 -> skipBytes(1)
                2 -> skipBytes(2)
                3, 5 -> skipBytes(4)
                4, 6 -> skipBytes(8)
                7 -> skipBytes(readInt().toLong())
                8 -> readName()
                9 -> {
                    val elemType = readByte()
                    val len = readInt()
                    require(len in 0..4_000_000) {
                        "NBT 列表长度异常"
                    }
                    if (elemType == 0) {
                        require(len == 0) { "NBT 空类型列表非空" }
                    } else {
                        repeat(len) { skipPayload(elemType, depth + 1) }
                    }
                }
                10 -> {
                    var fields = 0
                    while (true) {
                        val fieldType = readByte()
                        if (fieldType == 0) break
                        require(++fields <= 1_000_000) {
                            "NBT 字段过多"
                        }
                        readName()
                        skipPayload(fieldType, depth + 1)
                    }
                }
                11 -> skipBytes(4L * readInt())
                12 -> skipBytes(8L * readInt())
                else -> throw IllegalArgumentException(
                    "未知 NBT 类型 $type",
                )
            }
        }
    }
}

/**
 * 纯逻辑自检（不用 JUnit）：临时目录构造明文/加密存档
 * （LevelDB 表 + MANIFEST + CURRENT），断言扫描、序列、
 * 节拍、函数文件与节拍表生成、损坏存档报错。
 * 有 JDK 时跑 McPlaysoundScanSelfCheck.main（需同包
 * SaveCrypto/LevelDb/McArchiveImport 一起编译）。
 */
object McPlaysoundScanSelfCheck {

    @JvmStatic
    fun main(args: Array<String>) {
        println(check())
    }

    fun check(): String {
        val root = java.nio.file.Files.createTempDirectory(
            "mc-scan-selfcheck",
        ).toFile()
        try {
            val passed = mutableListOf<String>()

            // 命令方块链：脉冲 playsound(delay0) -> 连锁
            // playsound(delay4) -> 连锁非 playsound(delay2)
            // -> 连锁 playsound(delay0)，加一个孤立脉冲。
            val entities = listOf(
                entity(0, 64, 0, 0, 0,
                    "playsound note.harp @a ~ ~ ~ 1 1.5"),
                entity(1, 64, 0, 2, 4,
                    "execute @a ~ ~ ~ playsound note.bell @a ~~~ 0.8 2"),
                entity(2, 64, 0, 2, 2, "say hi"),
                entity(3, 64, 0, 2, 0,
                    "/playsound note.bass @s 0 64 0 1 0.5"),
                entity(100, 64, 100, 0, 0,
                    "playsound note.pling @a ~ ~ ~ 1 1"),
                entity(200, 64, 200, 0, 0, "say not music"),
            )
            val chunkValue = entities.fold(ByteArray(0)) { acc, e ->
                acc + e
            }
            val saveDir = makeSave(
                File(root, "plain"), chunkValue, encrypted = false,
            )
            val result = McPlaysoundScan.scan(saveDir, "测试世界")
            expect(result.commandBlockCount == 6) {
                "命令方块应 6 个，实际 ${result.commandBlockCount}"
            }
            // 孤立脉冲在主簇外（bbox 扩 32 不相交）被排除明示
            expect(result.playsoundCount == 3) {
                "playsound 应 3 音，实际 ${result.playsoundCount}"
            }
            expect(result.sequenceCount == 1) {
                "序列应 1 条，实际 ${result.sequenceCount}"
            }
            expect(result.discardedSequences == 1 &&
                result.discardedNotes == 1) {
                "簇外丢弃应 1 序列 1 音，实际 " +
                    "${result.discardedSequences}/${result.discardedNotes}"
            }
            val chain = result.events.filter { it.sequence == 1 }
            expect(chain.map { it.tick } == listOf(0, 4, 6)) {
                "连锁节拍应 0/4/6，实际 ${chain.map { it.tick }}"
            }
            expect(chain[0].sound == "note.harp" &&
                chain[0].volume == 1.0 && chain[0].pitch == 1.5) {
                "声音/音量/音调解析不对"
            }
            expect(chain[2].command.startsWith("playsound")) {
                "前导 / 应去掉"
            }
            expect(result.durationTicks == 6) { "时长应 6 tick" }
            passed.add("明文扫描+序列节拍")

            // 函数文件 + 节拍表
            val files = McPlaysoundScan.makeExportFiles(
                result, "测试/曲:目",
            )
            expect(files.size == 3) { "应生成三个文件" }
            expect(files[0].fileName.endsWith(".mcpack") &&
                files[0].fileName.startsWith("playsound_")) {
                "函数文件名净化不对：${files[0].fileName}"
            }
            val fnText = String(files[2].bytes, Charsets.UTF_8)
            expect(fnText.contains("gamerule commandblockoutput") &&
                fnText.contains("scoreboard players set @a $playing 1") &&
                String(files[0].bytes, Charsets.UTF_8)
                    .contains("functions/tick.json")) {
                "函数文件内容不对"
            }
            val json = String(files[1].bytes, Charsets.UTF_8)
            expect(json.contains("\"playsoundCount\" : 3") &&
                json.contains("\"sound\" : \"note.harp\"")) {
                "节拍表 JSON 不对"
            }
            expect(
                McPlaysoundScan.playCommand("测试/曲:目")
                    .startsWith("/function playsound_"),
            ) { "播放指令不对" }
            passed.add("函数文件+节拍表生成")

            // 加密存档同结果（内存解密，磁盘不动）
            val encDir = makeSave(
                File(root, "enc"), chunkValue, encrypted = true,
            )
            val encResult = McPlaysoundScan.scan(encDir, "加密世界")
            expect(encResult.playsoundCount == 3 &&
                encResult.encryptionState ==
                McSaveEncryptionState.ENCRYPTED) {
                "加密存档应自动解密只读识别"
            }
            expect(
                SaveCrypto.hasMagic(
                    File(encDir, "db/CURRENT").readBytes(),
                ),
            ) { "扫描不应改磁盘加密状态" }
            passed.add("加密存档只读识别")

            // WAL 非空只警告不拒绝
            File(saveDir, "db/000003.log").writeBytes(
                byteArrayOf(1, 2, 3),
            )
            val walResult = McPlaysoundScan.scan(saveDir, "测试世界")
            expect(walResult.warnings.any {
                it.contains("数据库日志非空")
            }) { "WAL 非空应警告" }
            expect(walResult.playsoundCount == 3) {
                "WAL 警告后应继续识别"
            }
            passed.add("WAL 只警告")

            // 损坏存档人话报错不崩
            val brokenDir = File(root, "broken").apply { mkdirs() }
            var brokenMessage: String? = null
            try {
                McPlaysoundScan.scan(brokenDir, "坏存档")
            } catch (e: McArchiveException) {
                brokenMessage = e.message
            }
            expect(brokenMessage?.contains("db/CURRENT") == true) {
                "无 CURRENT 应人话报错"
            }
            passed.add("损坏存档报错")

            return "McPlaysoundScanSelfCheck 通过：" +
                passed.joinToString("、")
        } finally {
            root.deleteRecursively()
        }
    }

    private fun expect(condition: Boolean, message: () -> String) {
        if (!condition) throw IllegalStateException(message())
    }

    /** 一个命令方块实体 NBT 根（小端）。 */
    private fun entity(
        x: Int, y: Int, z: Int,
        mode: Int, delay: Int, command: String,
    ): ByteArray {
        val out = java.io.ByteArrayOutputStream()
        fun name(s: String) {
            val bytes = s.toByteArray(Charsets.UTF_8)
            out.write(bytes.size and 0xFF)
            out.write((bytes.size shr 8) and 0xFF)
            out.write(bytes)
        }
        fun intField(field: String, value: Int) {
            out.write(3)
            name(field)
            for (i in 0..3) out.write((value shr (8 * i)) and 0xFF)
        }
        fun strField(field: String, value: String) {
            out.write(8)
            name(field)
            name(value)
        }
        out.write(10)
        name("")
        strField("id", "CommandBlock")
        strField("Command", command)
        intField("LPCommandMode", mode)
        intField("TickDelay", delay)
        out.write(1)
        name("auto")
        out.write(0)
        intField("x", x)
        intField("y", y)
        intField("z", z)
        out.write(0)
        return out.toByteArray()
    }

    /** 构造最小存档：level.dat + db（表/MANIFEST/CURRENT）。 */
    private fun makeSave(
        saveDir: File,
        chunkValue: ByteArray,
        encrypted: Boolean,
    ): File {
        val dbDir = File(saveDir, "db").apply { mkdirs() }
        File(saveDir, "level.dat").writeBytes(byteArrayOf(1, 2, 3))
        // 区块键：chunkX/chunkZ 小端 + tag 0x31
        val chunkKey = ByteArray(9)
        chunkKey[8] = 0x31
        val table = LevelDb.buildTable(
            listOf(chunkKey to chunkValue), seqStart = 1,
        )
        val manifest = LevelDb.buildFreshManifest(table)
        val current = "MANIFEST-000001\n"
            .toByteArray(Charsets.US_ASCII)
        fun writeDb(name: String, plain: ByteArray) {
            File(dbDir, name).writeBytes(
                if (encrypted) SaveCrypto.encrypt(plain) else plain,
            )
        }
        // buildFreshManifest 指向 000003.ldb
        writeDb("000003.ldb", table.bytes)
        writeDb("MANIFEST-000001", manifest)
        writeDb("CURRENT", current)
        return saveDir
    }
}
