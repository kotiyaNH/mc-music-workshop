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

        val (events, sequenceCount, seqWarnings) = buildSequences(blocks)
        warnings.addAll(seqWarnings)
        return ScanResult(
            saveName = saveName,
            encryptionState = incomingState,
            commandBlockCount = blocks.size,
            playsoundCount = events.size,
            sequenceCount = sequenceCount,
            durationTicks = events.maxOfOrNull { it.tick } ?: 0,
            events = events,
            warnings = warnings,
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

    private fun buildSequences(
        blocks: List<RawBlock>,
    ): Triple<List<Event>, Int, List<String>> {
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
        val events = mutableListOf<Event>()
        for ((seqIndex, order) in sequences.withIndex()) {
            var tick = 0
            var first = true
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
                tick = minOf(tick + step, Int.MAX_VALUE / 2)
                if (!block.isPlaysound) continue
                val parsed = parsePlaysound(block.command)
                events.add(
                    Event(
                        sequence = seqIndex + 1,
                        tick = tick,
                        command = normalizeCommand(block.command),
                        sound = parsed.first,
                        volume = parsed.second,
                        pitch = parsed.third,
                        x = block.x, y = block.y, z = block.z,
                        mode = block.mode,
                        tickDelay = block.delay,
                    ),
                )
            }
        }
        events.sortWith(
            compareBy({ it.sequence }, { it.tick },
                { it.x }, { it.y }, { it.z }),
        )
        return Triple(events, sequences.size, warnings)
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

    /** 解析 playsound 声音/音量/音调（尽力而为，口径同 iOS）。 */
    private fun parsePlaysound(
        command: String,
    ): Triple<String, Double?, Double?> {
        val tokens = normalizeCommand(command)
            .split(' ').filter { it.isNotEmpty() }
        val at = tokens.indexOfFirst {
            it.lowercase(Locale.US) == "playsound"
        }
        if (at < 0 || at + 1 >= tokens.size) {
            return Triple("", null, null)
        }
        val sound = tokens[at + 1]
        var rest = tokens.drop(at + 3)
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
        return when {
            numbers.size >= 2 -> Triple(sound, numbers[0], numbers[1])
            numbers.size == 1 -> Triple(sound, numbers[0], null)
            else -> Triple(sound, null, null)
        }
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
            return fallback + "_" + shortHash(raw)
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

    /**
     * 生成行为包 .mcpack + 节拍表 + 启动函数副本
     * （与 iOS 同口径）：包内 manifest +
     * functions/<base>.mcfunction 启动 +
     * <base>_tick 每 tick 调度 + <base>_stop +
     * tick.json。旧版裸 .mcfunction 游戏不加载、
     * 全部命令同 tick 执行，必播放失败。
     */
    fun makeExportFiles(
        result: ScanResult,
        outputName: String,
    ): List<ExportFile> {
        val base = sanitizeOutputName(outputName, "playsound")
        val json = beatTableJson(result, base)
        fun commentSafe(text: String) =
            text.replace("\n", " ").replace("\r", " ")
        val objective = "mcw_" + shortHash(base)
        val startText = listOf(
            "# ${commentSafe(base)} 启动：/function $base",
            "# 来源存档：${commentSafe(result.saveName)}" +
                "（只读识别，未改存档）",
            "# playsound ${result.playsoundCount} 音 · " +
                "时长 ${result.durationTicks} tick · " +
                "停止：/function ${base}_stop",
            "scoreboard objectives add $objective dummy",
            "scoreboard players set #t $objective -1",
            "scoreboard players set #play $objective 1",
        ).joinToString("\n") + "\n"
        val stopText = listOf(
            "# ${commentSafe(base)} 停止",
            "scoreboard players set #play $objective 0",
        ).joinToString("\n") + "\n"
        val tickLines = mutableListOf(
            "# ${commentSafe(base)} 每 tick 调度" +
                "（tick.json 注册，勿手动运行）",
            "execute if score #play $objective " +
                "matches 1 run scoreboard players " +
                "add #t $objective 1",
        )
        for (event in result.events) {
            var command = commentSafe(event.command).trim()
            if (command.startsWith("/")) {
                command = command.drop(1)
            }
            if (command.isEmpty()) continue
            tickLines.add(
                "execute if score #t $objective " +
                    "matches ${event.tick} run $command",
            )
        }
        tickLines.add(
            "execute if score #t $objective matches " +
                "${result.durationTicks + 1} run " +
                "scoreboard players set #play " +
                "$objective 0",
        )
        val tickText = tickLines.joinToString("\n") + "\n"
        val manifest = """
            {
              "format_version": 2,
              "header": {
                "name": "MC音乐工坊 · $base",
                "description": "函数播放：/function $base（${result.playsoundCount} 音）",
                "uuid": "${stableUUID("header:$base")}",
                "version": [1, 0, 0],
                "min_engine_version": [1, 16, 0]
              },
              "modules": [{
                "type": "data",
                "uuid": "${stableUUID("module:$base")}",
                "version": [1, 0, 0]
              }]
            }
        """.trimIndent() + "\n"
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
                entry(
                    "functions/tick.json",
                    "{\"values\":[\"${base}_tick\"]}\n",
                )
            }
            baos.toByteArray()
        }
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
            Event(i, tick, cmd, "", null, null, 0, 0, 0, 0, 0)
        },
        warnings = emptyList(),
    )

    /**
     * 选存档注入函数：拷贝存档 zip，行为包写进
     * behavior_packs/mcw_<base>/ 并注册
     * world_behavior_packs.json，原存档不动。
     * 空条目原样拷贝（Zip 流处理 0 字节条目）。
     */
    fun injectFunctionIntoSaveZip(
        save: File,
        out: File,
        result: ScanResult,
        outputName: String,
    ) {
        val base = sanitizeOutputName(outputName, "playsound")
        val packDir = "behavior_packs/mcw_$base/"
        val packFiles = makeExportFiles(result, outputName)
        // 从 mcpack 解出包内文件
        val inner = mutableMapOf<String, ByteArray>()
        java.util.zip.ZipInputStream(
            packFiles[0].bytes.inputStream(),
        ).use { zip ->
            var e = zip.nextEntry
            while (e != null) {
                inner[e.name] = zip.readBytes()
                e = zip.nextEntry
            }
        }
        var registration: String? = null
        var neteaseRegistration: String? = null
        var worldRoot = ""
        java.util.zip.ZipInputStream(save.inputStream()).use { zip ->
            var e = zip.nextEntry
            while (e != null) {
                if (e.name.endsWith("level.dat")) {
                    worldRoot = e.name.removeSuffix("level.dat")
                }
                if (e.name.endsWith(
                        "netease_world_behavior_packs.json",
                    )
                ) {
                    neteaseRegistration = zip.readBytes()
                        .toString(Charsets.UTF_8)
                } else if (e.name.endsWith(
                        "world_behavior_packs.json",
                    )
                ) {
                    registration = zip.readBytes()
                        .toString(Charsets.UTF_8)
                }
                e = zip.nextEntry
            }
        }
        val uuid = stableUUID("header:$base")
        val regEntry =
            "{\"pack_id\":\"$uuid\",\"version\":[1,0,0]}"
        fun buildReg(existing: String?): String = when {
            existing == null -> "[$regEntry]\n"
            existing.contains(uuid) -> existing
            existing.trim().endsWith("]") ->
                existing.trim().dropLast(1)
                    .let { if (it.endsWith("[")) it + regEntry
                           else "$it,$regEntry" } + "]\n"
            else -> throw IllegalStateException(
                "存档行为包注册文件损坏，已拒绝注入",
            )
        }
        val regText = when {
            registration == null -> "[$regEntry]\n"
            registration!!.contains(uuid) -> registration!!
            registration!!.trim().endsWith("]") ->
                registration!!.trim().dropLast(1)
                    .let { if (it.endsWith("[")) it + regEntry
                           else "$it,$regEntry" } + "]\n"
            else -> throw IllegalStateException(
                "存档行为包注册文件损坏，已拒绝注入",
            )
        }
        java.util.zip.ZipOutputStream(out.outputStream()).use { zip ->
            fun put(name: String, bytes: ByteArray) {
                zip.putNextEntry(ZipEntry(name))
                zip.write(bytes)
                zip.closeEntry()
            }
            java.util.zip.ZipInputStream(save.inputStream()).use { zin ->
                var e = zin.nextEntry
                while (e != null) {
                    val skip = e.name.startsWith(worldRoot + packDir) ||
                        e.name == worldRoot + "world_behavior_packs.json" ||
                        e.name == worldRoot +
                            "netease_world_behavior_packs.json"
                    if (!skip) put(e.name, zin.readBytes())
                    e = zin.nextEntry
                }
            }
            for ((name, bytes) in inner) {
                put(worldRoot + packDir + name, bytes)
            }
            put(worldRoot + "world_behavior_packs.json",
                regText.toByteArray(Charsets.UTF_8))
            if (neteaseRegistration != null) {
                put(worldRoot +
                    "netease_world_behavior_packs.json",
                    buildReg(neteaseRegistration)
                        .toByteArray(Charsets.UTF_8))
            }
        }
    }

    /** 节拍表 JSON：字段与 iOS BeatTable 一致，键按字母序。 */
    private fun beatTableJson(result: ScanResult, base: String): String {
        val sb = StringBuilder()
        sb.append("{\n")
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
            expect(result.playsoundCount == 4) {
                "playsound 应 4 音，实际 ${result.playsoundCount}"
            }
            expect(result.sequenceCount == 2) {
                "序列应 2 条，实际 ${result.sequenceCount}"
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
            expect(fnText.contains("scoreboard players set #play") &&
                String(files[0].bytes, Charsets.UTF_8)
                    .contains("functions/tick.json")) {
                "函数文件内容不对"
            }
            val json = String(files[1].bytes, Charsets.UTF_8)
            expect(json.contains("\"playsoundCount\" : 4") &&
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
            expect(encResult.playsoundCount == 4 &&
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
            expect(walResult.playsoundCount == 4) {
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
