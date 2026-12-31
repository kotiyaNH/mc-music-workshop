package ci.kz.kotiya.midiplayer.workshop

import java.io.ByteArrayOutputStream
import java.io.File
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream
import java.util.Locale
import org.json.JSONArray
import org.json.JSONObject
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

    // 热路径正则只编译一次：旧每块/每命令现场 Regex(...)
    // 编译，塔量级两万块全量遍历时纯浪费。
    private val WHITESPACE_RE = Regex("[ \t]+")
    private val SPACE_RE = Regex(" +")
    private val JSON_TEXT_RE =
        Regex("\"text\"\\s*:\\s*\"((?:\\\\.|[^\"\\\\])*)\"")
    private val SOUND_ID_RE = Regex("[a-z0-9][a-z0-9_.:-]*")
    private val BATCH_SUFFIX_RE = Regex("_b[0-9]+$")
    private val HASH_SUFFIX_RE = Regex("_[0-9a-f]{6}$")
    private val QUOTED_RE = Regex("\"([^\"]+)\"")
    private val FUNCTION_NAME_RE = Regex("[a-z][a-z0-9_-]*")
    private val PLAYSOUND_ALL_RE =
        Regex("playsound\\s+\\S+\\s+@a\\b")
    private val UUID_RE =
        Regex("\"uuid\"\\s*:\\s*\"([0-9a-fA-F-]{36})\"")
    private val BATCH_BASE_RE = Regex("batch_[0-9a-f]{6}")
    private val MERGED_PACK_RE = Regex("mcw_batch_[0-9a-f]{6}")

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
        /** 所在维度（邻接/聚类按维度隔离）。 */
        val dimension: Int = 0,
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
        /** 选曲路径 24 音/tick 摊开不删音（扫描路径同样摊开）。 */
        val spreadNotes: Boolean = false,
        /** 存档内 title/titleraw 识别的原曲名（活动栏优先）。 */
        val detectedTitle: String? = null,
        /** 音量归零被丢弃的音数（扫描+生成合计口径见回执）。 */
        val droppedZeroVolume: Int = 0,
        /** 近重复 Jaccard>=0.9 去重序列数（丢弃子集）。 */
        val nearDuplicateSequences: Int = 0,
        /** 并入生成的压扁序列数（>0 拒绝生成）。 */
        val flattenedIncludedCount: Int = 0,
    ) {
        /**
         * 事件内容哈希（懒算一次）：完成卡指纹用它判
         * 重扫后内容是否变化——计数/时长全同但音高/
         * 位置改了，旧计数指纹判不出来会漏标过期。
         */
        val eventsHash: Int by lazy { events.hashCode() }
    }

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
        /** 维度（实体键 13 字节 bytes 8..11）。 */
        val dimension: Int = 0,
        /** facing_direction（子区块 palette，读不到 null）。 */
        val facing: Int? = null,
    ) {
        val isPlaysound: Boolean
            get() {
                // 剥 execute 后首词必须是 playsound，
                // title/say 里出现字样不算发声。
                val inner = stripExecutePrefix(
                    normalizeCommand(command),
                )
                val head = inner.split(WHITESPACE_RE)
                    .firstOrNull()?.lowercase(Locale.US)
                return head == "playsound"
            }
    }

    /** facing_direction -> 邻接方向向量。 */
    private fun facingDelta(facing: Int?): Triple<Int, Int, Int>? =
        when (facing) {
            0 -> Triple(0, -1, 0)
            1 -> Triple(0, 1, 0)
            2 -> Triple(0, 0, -1)
            3 -> Triple(0, 0, 1)
            4 -> Triple(-1, 0, 0)
            5 -> Triple(1, 0, 0)
            else -> null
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
        class Latest(
            val seq: Long, val type: Int,
            val value: ByteArray, val userKey: ByteArray,
        )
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
                latest[mapKey] = Latest(seq, type, value, userKey)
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
                // 13 字节键 bytes 8..11 是维度，
                // 9 字节主世界 0；不带维度同坐标
                // 异维度方块会串链。
                val dimension = if (record.userKey.size == 13) {
                    var raw = 0
                    for (i in 0..3) {
                        raw = raw or
                            ((record.userKey[8 + i].toInt()
                                and 0xFF) shl (8 * i))
                    }
                    raw
                } else {
                    0
                }
                NbtEntityReader(record.value).forEachCommandBlock { block ->
                    if (blocks.size >= MAX_COMMAND_BLOCKS) {
                        throw McArchiveException(
                            "命令方块数量超过上限，已停止扫描。",
                        )
                    }
                    blocks.add(block.copy(dimension = dimension))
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

        // 朝向第二遍：facing 只在子区块 palette
        // 里，只重读含命令方块的子区块。
        var facedBlocks: List<RawBlock> = blocks
        if (blocks.isNotEmpty()) {
            val (withFacing, faced) = applyFacings(
                blocks, info.liveTables, tableByNumber, key,
            )
            facedBlocks = withFacing
            val missing = facedBlocks.count {
                it.isPlaysound && it.facing == null
            }
            if (faced == 0 && missing > 0) {
                warnings.add(
                    "没读到命令方块朝向（子区块 " +
                        "palette 缺失或格式不认），链序" +
                        "按邻接推断，转弯处可能与原" +
                        "触发顺序不一致。",
                )
            } else if (missing > 0) {
                warnings.add(
                    "$missing 个 playsound 命令方块" +
                        "没读到朝向，排序按邻接推断，" +
                        "其余按朝向走链。",
                )
            }
        }
        val seq = buildSequences(facedBlocks)
        warnings.addAll(seq.warnings)
        return ScanResult(
            saveName = saveName,
            encryptionState = incomingState,
            commandBlockCount = blocks.size,
            playsoundCount = seq.events.size,
            sequenceCount = seq.sequenceCount,
            durationTicks = seq.originalDurationTicks,
            events = seq.events,
            warnings = warnings,
            title = saveName,
            discardedSequences = seq.discardedSequences,
            discardedNotes = seq.discardedNotes,
            detectedTitle = detectTitle(facedBlocks),
            droppedZeroVolume = seq.droppedZeroVolume,
            nearDuplicateSequences = seq.nearDuplicateSequences,
            flattenedIncludedCount =
                seq.flattenedIncludedCount,
        )
    }

    private fun floorDiv(a: Int, b: Int): Int {
        val q = a / b
        return if (a % b != 0 && (a < 0) != (b < 0)) {
            q - 1
        } else {
            q
        }
    }

    /** 子区块键：chunkX/chunkZ + [维度] + 0x2F + subY。 */
    private fun subchunkKey(
        dimension: Int, chunkX: Int, chunkZ: Int, subY: Int,
        explicitDimension: Boolean = false,
    ): String {
        val bytes = ArrayList<Byte>()
        fun put32(value: Int) {
            for (i in 0..3) {
                bytes.add(((value shr (8 * i)) and 0xFF).toByte())
            }
        }
        put32(chunkX)
        put32(chunkZ)
        if (dimension != 0 || explicitDimension) {
            put32(dimension)
        }
        bytes.add(0x2F.toByte())
        bytes.add((subY and 0xFF).toByte())
        return String(
            bytes.toByteArray(), Charsets.ISO_8859_1,
        )
    }

    /**
     * 解析子区块（version 8/9、第一层 palette）里
     * 命令方块 facing_direction：局部索引
     * (lx<<8)|(lz<<4)|ly -> 朝向。格式不认返回空。
     */
    private fun subchunkCommandFacings(
        data: ByteArray,
    ): Map<Int, Int> {
        if (data.size < 3) return emptyMap()
        val version = data[0].toInt()
        if (version != 8 && version != 9) return emptyMap()
        if (data[1].toInt() < 1) return emptyMap()
        var offset = if (version == 9) 3 else 2
        if (offset >= data.size) return emptyMap()
        val bits = (data[offset].toInt() and 0xFF) shr 1
        offset++
        if (bits > 16) return emptyMap()
        val words = ArrayList<Int>()
        if (bits > 0) {
            val blocksPerWord = 32 / bits
            val wordCount = (4096 + blocksPerWord - 1) /
                blocksPerWord
            if (offset + wordCount * 4 + 4 > data.size) {
                return emptyMap()
            }
            for (w in 0 until wordCount) {
                var word = 0
                for (i in 0..3) {
                    word = word or
                        ((data[offset + w * 4 + i].toInt()
                            and 0xFF) shl (8 * i))
                }
                words.add(word)
            }
            offset += wordCount * 4
        }
        if (offset + 4 > data.size) return emptyMap()
        var paletteCount = 0
        for (i in 0..3) {
            paletteCount = paletteCount or
                ((data[offset + i].toInt() and 0xFF)
                    shl (8 * i))
        }
        offset += 4
        if (paletteCount !in 0..65536) return emptyMap()
        val reader = NbtReader(
            data.copyOfRange(offset, data.size),
        )
        val paletteFacing = ArrayList<Int?>()
        try {
            repeat(paletteCount) {
                val fields = reader.readRoot()
                val name = fields["name"] as? String ?: ""
                val states = fields["states"]
                    as? Map<*, *>
                val facing = (states?.get(
                    "facing_direction",
                ) as? Number)?.toInt()
                paletteFacing.add(
                    if (name.contains("command_block") &&
                        facing != null && facing in 0..5
                    ) {
                        facing
                    } else {
                        null
                    },
                )
            }
        } catch (e: Exception) {
            return emptyMap()
        }
        val result = HashMap<Int, Int>()
        if (bits == 0) {
            paletteFacing.firstOrNull()?.let { facing ->
                for (idx in 0 until 4096) result[idx] = facing
            }
            return result
        }
        val blocksPerWord = 32 / bits
        val mask = (1 shl bits) - 1
        for (idx in 0 until 4096) {
            val word = words[idx / blocksPerWord]
            val shift = (idx % blocksPerWord) * bits
            val paletteIndex = (word ushr shift) and mask
            if (paletteIndex < paletteFacing.size) {
                paletteFacing[paletteIndex]?.let {
                    result[idx] = it
                }
            }
        }
        return result
    }

    /**
     * 第二遍读存活表，只留含命令方块的子区块
     * 最新版本，写回朝向。失败只少朝向不抛错。
     */
    private fun applyFacings(
        blocks: List<RawBlock>,
        liveTables: Set<Long>,
        tableByNumber: Map<Long, File>,
        key: ByteArray?,
    ): Pair<List<RawBlock>, Int> {
        val needed = HashMap<String, MutableList<Int>>()
        for ((i, block) in blocks.withIndex()) {
            val k = subchunkKey(
                block.dimension,
                floorDiv(block.x, 16),
                floorDiv(block.z, 16),
                floorDiv(block.y, 16),
            )
            needed.getOrPut(k) { mutableListOf() }.add(i)
            if (block.dimension == 0) {
                // 个别存档主世界也显式写维度 0
                // （14 字节键），两种都认。
                val explicit = subchunkKey(
                    0, floorDiv(block.x, 16),
                    floorDiv(block.z, 16),
                    floorDiv(block.y, 16),
                    explicitDimension = true,
                )
                needed.getOrPut(explicit) { mutableListOf() }
                    .add(i)
            }
        }
        class LatestSub(val seq: Long, val value: ByteArray)
        val latest = HashMap<String, LatestSub>()
        var retainedBytes = 0L
        for (number in liveTables.sorted()) {
            val tableFile = tableByNumber[number] ?: continue
            val plain = try {
                plainData(
                    readBounded(tableFile, MAX_TABLE_BYTES),
                    entryLabel = tableFile.name,
                    key = key,
                ) { bytes -> isLevelDbTablePlain(bytes) }
            } catch (e: Exception) {
                continue
            }
            val records = try {
                LevelDb.readTable(plain)
            } catch (e: Exception) {
                continue
            }
            for ((internalKey, value) in records) {
                if (internalKey.size <= 8) continue
                val userKey = internalKey.copyOfRange(
                    0, internalKey.size - 8,
                )
                val mapKey = String(
                    userKey, Charsets.ISO_8859_1,
                )
                if (mapKey !in needed) continue
                var packed = 0L
                for (i in 0..7) {
                    packed = packed or
                        ((internalKey[
                            internalKey.size - 8 + i]
                            .toLong() and 0xFF) shl (8 * i))
                }
                if ((packed and 0xFF).toInt() != 1) continue
                val seq = packed ushr 8
                val old = latest[mapKey]
                if (old != null) {
                    if (old.seq >= seq) continue
                    retainedBytes -= old.value.size
                }
                retainedBytes += value.size
                if (retainedBytes > 64L * 1024 * 1024) {
                    return blocks to 0
                }
                latest[mapKey] = LatestSub(seq, value)
            }
        }
        val out = blocks.toMutableList()
        var faced = 0
        for ((subKey, indices) in needed) {
            val record = latest[subKey] ?: continue
            val facings = subchunkCommandFacings(record.value)
            if (facings.isEmpty()) continue
            for (i in indices) {
                val block = out[i]
                val lx = block.x - floorDiv(block.x, 16) * 16
                val ly = block.y - floorDiv(block.y, 16) * 16
                val lz = block.z - floorDiv(block.z, 16) * 16
                facings[(lx shl 8) or (lz shl 4) or ly]
                    ?.let { facing ->
                        out[i] = block.copy(facing = facing)
                        faced++
                    }
            }
        }
        return out to faced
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

    private data class Pos(
        val x: Int, val y: Int, val z: Int, val dim: Int,
    )

    private data class SeqResult(
        val events: List<Event>,
        val sequenceCount: Int,
        val warnings: List<String>,
        val discardedSequences: Int,
        val discardedNotes: Int,
        val droppedZeroVolume: Int = 0,
        val nearDuplicateSequences: Int = 0,
        /** 去重/排除前原曲时长（生成不截尾）。 */
        val originalDurationTicks: Int = 0,
        val flattenedIncludedCount: Int = 0,
    )

    /** 剥 execute 包装（网易/国际，可嵌套），露内层命令。 */
    private fun stripExecutePrefix(raw: String): String {
        var command = raw.trim()
        repeat(4) {
            val lower = command.lowercase(Locale.US)
            if (lower != "execute" &&
                !lower.startsWith("execute ") &&
                !lower.startsWith("execute\t")
            ) {
                return command
            }
            // 国际式才有 run 分隔（execute as … run）；
            // 网易式内层标题里出现 " run " 不误剥。
            val runAt = lower.indexOf(" run ")
            if (runAt >= 0 &&
                lower.substring(0, runAt).contains(" as ")
            ) {
                command = command.substring(runAt + 5).trim()
                return@repeat
            }
            val tokens = tokenize(command)
            // execute + 选择器 + 三坐标 + 内层命令
            if (tokens.size < 6) return command
            command = tokens.drop(5).joinToString(" ")
        }
        return command
    }

    /**
     * 从存档命令识别原曲名：title 文本、titleraw/tellraw
     * rawtext 首行（♪曲名…），频次最高者胜；进度/结束/
     * 停止提示不算。识别不到返回 null，不拿存档名冒充。
     */
    private fun detectTitle(blocks: List<RawBlock>): String? {
        fun clean(raw: String): String? {
            var text = displayTitle(raw)
                .substringBefore("\n").trim()
            val startAt = text.indexOf("开始播放")
            if (startAt >= 0) text = text.substring(0, startAt)
            text = text.trim('♪', ' ', '\t', '\r', '\n')
            if (text.isEmpty() || text.length > 128 ||
                text.contains("播放结束") || text.contains("剩余") ||
                text.contains("/function") || text.contains("%") ||
                text.none { it.isLetterOrDigit() }
            ) {
                return null
            }
            return text
        }
        val frequency = LinkedHashMap<String, Int>()
        for (block in blocks) {
            val command = stripExecutePrefix(
                normalizeCommand(block.command),
            )
            val tokens = command.split(WHITESPACE_RE)
                .filter { it.isNotEmpty() }
            val head = tokens.firstOrNull()
                ?.lowercase(Locale.US) ?: continue
            var candidate: String? = null
            if (head == "title" && tokens.size >= 4 &&
                tokens[2].lowercase(Locale.US) in
                setOf("title", "subtitle", "actionbar")
            ) {
                candidate = clean(
                    tokens.drop(3).joinToString(" "),
                )
            } else if (head == "titleraw" || head == "tellraw") {
                val brace = command.indexOf('{')
                if (brace >= 0) {
                    val texts = JSON_TEXT_RE.findAll(command.substring(brace))
                        .map {
                            it.groupValues[1]
                                .replace("\\n", "\n")
                                .replace("\\\"", "\"")
                                .replace("\\\\", "\\")
                        }.joinToString("")
                    if (head == "titleraw" ||
                        texts.contains("♪") ||
                        texts.contains("开始播放")
                    ) {
                        candidate = clean(texts)
                    }
                }
            }
            if (candidate != null) {
                frequency[candidate] =
                    (frequency[candidate] ?: 0) + 1
            }
        }
        return frequency.entries
            .maxWithOrNull(
                compareBy<Map.Entry<String, Int>> { it.value }
                    .thenBy { -frequency.keys.indexOf(it.key) },
            )?.key
    }

    /** 解析 scores={目标=值} 候选：区间取下界，超大饱和。 */
    private fun parseScoreCandidates(
        command: String,
    ): Pair<Map<String, Long>, Int> {
        val values = LinkedHashMap<String, Long>()
        var clamped = 0
        val cap = 100_000_000L
        var from = 0
        while (true) {
            val head = command.indexOf(
                "scores={", from, ignoreCase = true,
            )
            if (head < 0) break
            val close = command.indexOf('}', head + 8)
            if (close < 0) break
            val inside = command.substring(head + 8, close)
            for (entry in inside.split(',')) {
                val eq = entry.indexOf('=')
                if (eq <= 0) continue
                val objective = entry.substring(0, eq).trim()
                if (objective.isEmpty() ||
                    objective in values ||
                    objective.any {
                        !it.isLetterOrDigit() &&
                            it != '_' && it != '-' && it != '.'
                    }
                ) {
                    continue
                }
                var rawValue = entry.substring(eq + 1).trim()
                if (rawValue.startsWith("..")) continue
                val dots = rawValue.indexOf("..")
                if (dots >= 0) {
                    rawValue = rawValue.substring(0, dots)
                }
                if (rawValue.isEmpty()) continue
                val parsed = rawValue.toLongOrNull()
                if (parsed != null) {
                    if (parsed > cap || parsed < -cap) clamped++
                    values[objective] = parsed.coerceIn(-cap, cap)
                } else if (rawValue.all {
                        it.isDigit() || it == '-' || it == '+'
                    } && rawValue.any { it.isDigit() }
                ) {
                    clamped++
                    values[objective] =
                        if (rawValue.startsWith("-")) -cap else cap
                }
            }
            from = close + 1
        }
        return values to clamped
    }

    private data class ClockChoice(
        val objective: String?,
        val rejectedKeyword: Pair<String, Int>?,
    )

    /**
     * 选音乐时钟目标：关键词（tick/time/clock/music/
     * score）优先但最低覆盖率一半；无关键词只认覆盖
     * >=80% 且取值变化者。恒定值门控不当时钟。被覆盖
     * 率刷掉的关键词目标带回明示。
     */
    private fun chooseClockObjective(
        candidates: List<Map<String, Long>>,
        total: Int,
    ): ClockChoice {
        if (total <= 0) return ClockChoice(null, null)
        val frequency = HashMap<String, Int>()
        val distinct = HashMap<String, MutableSet<Long>>()
        val firstSeen = HashMap<String, Int>()
        for ((index, candidate) in candidates.withIndex()) {
            for ((objective, value) in candidate) {
                frequency[objective] =
                    (frequency[objective] ?: 0) + 1
                distinct.getOrPut(objective) { mutableSetOf() }
                    .add(value)
                if (objective !in firstSeen) {
                    firstSeen[objective] = index
                }
            }
        }
        fun isKeyword(objective: String): Boolean {
            val lower = objective.lowercase(Locale.US)
            return listOf(
                "tick", "time", "clock", "music", "score",
            ).any { lower.contains(it) }
        }
        fun span(objective: String): Long {
            val values = distinct[objective]
                ?: return 0L
            val lo = values.minOrNull() ?: return 0L
            val hi = values.maxOrNull() ?: return 0L
            return hi - lo
        }
        fun best(pool: List<String>): String? =
            pool.maxWithOrNull(
                compareBy<String> { span(it) }
                    .thenBy { frequency[it] ?: 0 }
                    .thenBy { -(firstSeen[it] ?: 0) },
            )
        val eligible = frequency.keys.filter { objective ->
            if ((distinct[objective]?.size ?: 0) <= 1 &&
                (frequency[objective] ?: 0) >= total &&
                total > 1
            ) {
                false
            } else if (isKeyword(objective)) {
                // 跨度>=200 且取值多样的真时钟豁免
                // 覆盖率（同 iOS，防主轨带分数存档压扁）
                (frequency[objective] ?: 0) * 2 >= total ||
                    (span(objective) >= 200 &&
                        (distinct[objective]?.size ?: 0) >= 20)
            } else {
                (distinct[objective]?.size ?: 0) > 1 ||
                    total == 1
            }
        }
        val rejected = frequency.keys
            .filter {
                isKeyword(it) &&
                    (frequency[it] ?: 0) * 2 < total &&
                    !(span(it) >= 200 &&
                        (distinct[it]?.size ?: 0) >= 20)
            }
            .maxByOrNull { frequency[it] ?: 0 }
            ?.let { it to (frequency[it] ?: 0) }
        val keywordBest = best(eligible.filter { isKeyword(it) })
        val overallBest = best(eligible)
        if (keywordBest != null) {
            if (overallBest != null &&
                overallBest != keywordBest &&
                !isKeyword(overallBest) &&
                (frequency[overallBest] ?: 0) * 5 >= total * 4 &&
                (frequency[overallBest] ?: 0) >=
                2 * (frequency[keywordBest] ?: 0)
            ) {
                return ClockChoice(overallBest, rejected)
            }
            return ClockChoice(keywordBest, rejected)
        }
        if (overallBest == null ||
            (frequency[overallBest] ?: 0) * 5 < total * 4
        ) {
            return ClockChoice(null, rejected)
        }
        return ClockChoice(overallBest, rejected)
    }

    /**
     * 音高全音域直算不折叠不钳 0.5..2.0（kotiya
     * 2026-12-24 定规）；仅超基岩域 256 钳顶，
     * 非有限/非正回落 1。与 iOS sanitizedPitch 同式。
     */
    internal fun sanitizedPitch(pitch: Double): Double {
        if (!pitch.isFinite() || pitch <= 0.0) return 1.0
        return minOf(pitch, 256.0)
    }

    /** 声源高度：眼高上抬 3*vol 防移动声像左右摆，
     *  距离/可听半径恒定保动态（与 iOS 同式）。 */
    internal fun sourceHeight(volume: Double): Double {
        val vol = if (volume.isFinite()) {
            volume.coerceIn(0.0, 1.0)
        } else {
            0.0
        }
        return 1.62 + 3.0 * vol
    }

    internal fun sourceHeightText(volume: Double): String =
        fmtNum(sourceHeight(volume))

    private fun buildSequences(
        blocks: List<RawBlock>,
    ): SeqResult {
        val warnings = mutableListOf<String>()
        val indexByPos = HashMap<Pos, Int>()
        var duplicatePos = 0
        for ((i, block) in blocks.withIndex()) {
            val pos = Pos(
                block.x, block.y, block.z, block.dimension,
            )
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
                indexByPos[Pos(
                    b.x + d.first, b.y + d.second,
                    b.z + d.third, b.dimension,
                )]
            }
        }
        fun facingTarget(i: Int): Int? {
            val b = blocks[i]
            val d = facingDelta(b.facing) ?: return null
            return indexByPos[Pos(
                b.x + d.first, b.y + d.second,
                b.z + d.third, b.dimension,
            )]
        }
        fun pointedTo(i: Int): Boolean =
            neighbors(i).any { facingTarget(it) == i }
        fun coordCompare(a: Int, b: Int): Int {
            val ba = blocks[a]
            val bb = blocks[b]
            if (ba.x != bb.x) return ba.x.compareTo(bb.x)
            if (ba.y != bb.y) return ba.y.compareTo(bb.y)
            return ba.z.compareTo(bb.z)
        }

        // 邻接组件（同维度六邻接，朝向定链序）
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
                val aPointed = pointedTo(a)
                val bPointed = pointedTo(b)
                val aHead = blocks[a].mode != 2
                val bHead = blocks[b].mode != 2
                when {
                    aPointed != bPointed ->
                        if (!aPointed) -1 else 1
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
                val target = facingTarget(current)
                val next = neighbors(current)
                    .filter { it !in seen }
                    .minWithOrNull { a, b ->
                        val aTarget = a == target
                        val bTarget = b == target
                        val aChain = blocks[a].mode == 2
                        val bChain = blocks[b].mode == 2
                        val aBack = facingTarget(a) == current
                        val bBack = facingTarget(b) == current
                        when {
                            aTarget != bTarget ->
                                if (aTarget) -1 else 1
                            aChain != bChain ->
                                if (aChain) -1 else 1
                            aBack != bBack ->
                                if (!aBack) -1 else 1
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
            Triple(
                blocks[it].dimension,
                blocks[it].y, blocks[it].z,
            )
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
        // 每条序列先算原始节拍：有音乐时钟分数的用绝对
        // 分数（无分数者按链序插值），没有的用 TickDelay
        // 链序。时钟序列最后统一减全曲基准，绝不各序列
        // 各自归一化到 0（晚进并行轨会被拉到曲首叠播）。
        class SeqData(
            val order: Int,
            val dimension: Int,
            val events: List<Event>,
            val minX: Int, val maxX: Int,
            val minY: Int, val maxY: Int,
            val minZ: Int, val maxZ: Int,
        )
        class PendingSeq(
            val seqIndex: Int,
            val order: List<Int>,
            val soundPositions: List<Int>,
            val rawTicks: List<Long>,
            val usedClock: Boolean,
        )
        var invalidNotes = 0
        var droppedZeroVolume = 0
        var pitchFoldedCount = 0
        var partialScoreCount = 0
        var clampedScoreCount = 0
        var noClockSequenceCount = 0
        var flattenedSequenceCount = 0
        val flattenedOrders = mutableSetOf<Int>()
        val rejectedNotes = mutableListOf<String>()
        val pending = mutableListOf<PendingSeq>()
        for ((seqIndex, order) in sequences.withIndex()) {
            val chainTicks = ArrayList<Int>(order.size)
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
                tick = minOf(
                    tick.toLong() + step.coerceIn(0, 1_000_000),
                    100_000_000L,
                ).toInt()
                chainTicks.add(tick)
            }
            val soundPositions = order.indices.filter {
                blocks[order[it]].isPlaysound
            }
            val candidates = soundPositions.map { pos ->
                val parsed = parseScoreCandidates(
                    blocks[order[pos]].command,
                )
                clampedScoreCount += parsed.second
                parsed.first
            }
            val choice = chooseClockObjective(
                candidates, soundPositions.size,
            )
            choice.rejectedKeyword?.let { (name, covered) ->
                rejectedNotes.add(
                    "序列 ${seqIndex + 1} 的计分目标「$name」" +
                        "名字像时钟，但只覆盖 $covered/" +
                        "${soundPositions.size} 个音，低于" +
                        "最低覆盖率一半，未当作时钟。",
                )
            }
            val rawTicks: List<Long>
            if (choice.objective != null) {
                val objective = choice.objective
                val raw = candidates.map { it[objective] }
                partialScoreCount += raw.count { it == null }
                val prevScored = IntArray(raw.size) { -1 }
                var last = -1
                for (i in raw.indices) {
                    prevScored[i] = last
                    if (raw[i] != null) last = i
                }
                val nextScored = IntArray(raw.size) { -1 }
                last = -1
                for (i in raw.indices.reversed()) {
                    nextScored[i] = last
                    if (raw[i] != null) last = i
                }
                rawTicks = raw.indices.map { i ->
                    val chain =
                        chainTicks[soundPositions[i]].toLong()
                    val value = when {
                        raw[i] != null -> raw[i]!!
                        prevScored[i] >= 0 &&
                            nextScored[i] >= 0 -> {
                            val prev = prevScored[i]
                            val next = nextScored[i]
                            val chainPrev = chainTicks[
                                soundPositions[prev]
                            ].toLong()
                            val chainNext = chainTicks[
                                soundPositions[next]
                            ].toLong()
                            if (chainNext == chainPrev) {
                                raw[prev]!!
                            } else {
                                raw[prev]!! +
                                    (raw[next]!! - raw[prev]!!) *
                                    (chain - chainPrev) /
                                    (chainNext - chainPrev)
                            }
                        }
                        prevScored[i] >= 0 -> {
                            val prev = prevScored[i]
                            raw[prev]!! + chain - chainTicks[
                                soundPositions[prev]
                            ]
                        }
                        nextScored[i] >= 0 -> {
                            val next = nextScored[i]
                            raw[next]!! - (chainTicks[
                                soundPositions[next]
                            ] - chain)
                        }
                        else -> chain
                    }
                    value.coerceIn(-100_000_000L, 100_000_000L)
                }
            } else {
                rawTicks = soundPositions.map {
                    chainTicks[it].toLong()
                }
                if (soundPositions.size > 1) {
                    noClockSequenceCount++
                    if (rawTicks.toSet().size <= 1) {
                        flattenedSequenceCount++
                        flattenedOrders.add(seqIndex)
                    }
                }
            }
            pending.add(
                PendingSeq(
                    seqIndex, order, soundPositions,
                    rawTicks, choice.objective != null,
                ),
            )
        }
        warnings.addAll(rejectedNotes)
        if (flattenedSequenceCount > 0) {
            warnings.add(
                "$flattenedSequenceCount 段序列没识别到音乐" +
                    "时钟、链延迟又全为 0，节拍被压扁在" +
                    "同一 tick——这不是原曲节拍，只是占位，" +
                    "生成后会同刻齐响，请校准或换带时钟" +
                    "分数的存档。",
            )
        } else if (noClockSequenceCount > 0) {
            warnings.add(
                "$noClockSequenceCount 段序列没识别到音乐" +
                    "时钟，节拍按命令链 TickDelay 推断，" +
                    "可能与原曲不一致，不冒充原曲节拍，" +
                    "请试听校准。",
            )
        }
        if (partialScoreCount > 0) {
            warnings.add(
                "$partialScoreCount 个 playsound 没有时钟" +
                    "分数，已按链序插值/顺延排节拍，请" +
                    "试听校准。",
            )
        }
        if (clampedScoreCount > 0) {
            warnings.add(
                "$clampedScoreCount 个时钟分数超出合理" +
                    "范围，已饱和钳制。",
            )
        }
        // 全曲统一基准：全部时钟序列绝对分数最小值。
        val globalBase = pending.filter { it.usedClock }
            .flatMap { it.rawTicks }.minOrNull() ?: 0L
        val seqData = mutableListOf<SeqData>()
        for (seq in pending) {
            val evs = mutableListOf<Event>()
            for ((offset, pos) in
                seq.soundPositions.withIndex()) {
                val block = blocks[seq.order[pos]]
                val parsed = parsePlaysound(block.command)
                val vol = parsed.second ?: 1.0
                if (parsed.first.isEmpty()) {
                    invalidNotes++
                    continue
                }
                if (vol <= 0.0) {
                    droppedZeroVolume++
                    continue
                }
                val rawPitch = parsed.third ?: 1.0
                if (rawPitch.isFinite() && rawPitch > 256.0) {
                    pitchFoldedCount++
                }
                val assigned = if (seq.usedClock) {
                    seq.rawTicks[offset] - globalBase
                } else {
                    seq.rawTicks[offset]
                }
                evs.add(
                    Event(
                        sequence = seq.seqIndex + 1,
                        tick = assigned.coerceIn(
                            0L, 100_000_000L,
                        ).toInt(),
                        command = canonicalPlaysound(
                            parsed.first, vol,
                            parsed.third ?: 1.0,
                        ),
                        sound = parsed.first,
                        volume = vol,
                        pitch = sanitizedPitch(
                            parsed.third ?: 1.0,
                        ),
                        x = block.x, y = block.y, z = block.z,
                        mode = block.mode,
                        tickDelay = block.delay,
                        dimension = block.dimension,
                    ),
                )
            }
            if (evs.isEmpty()) continue
            seqData.add(
                SeqData(
                    order = seq.seqIndex,
                    dimension = evs.first().dimension,
                    events = evs,
                    minX = evs.minOf { it.x },
                    maxX = evs.maxOf { it.x },
                    minY = evs.minOf { it.y },
                    maxY = evs.maxOf { it.y },
                    minZ = evs.minOf { it.z },
                    maxZ = evs.maxOf { it.z },
                ),
            )
        }
        if (invalidNotes > 0) {
            warnings.add(
                "$invalidNotes 条 playsound 声音名不合法，" +
                    "已丢弃。",
            )
        }
        if (droppedZeroVolume > 0) {
            warnings.add(
                "丢弃音量归零 $droppedZeroVolume 音（不发声）。",
            )
        }
        if (pitchFoldedCount > 0) {
            warnings.add(
                "$pitchFoldedCount 音音高超出基岩域 256，" +
                    "已钳到 256。",
            )
        }
        var discardedSequences = 0
        var discardedNotes = 0
        var nearDuplicateSequences = 0
        val originalDurationTicks = seqData
            .flatMap { it.events }
            .maxOfOrNull { it.tick } ?: 0
        fun exactKey(e: Event, baseTick: Int): String =
            "${e.tick - baseTick}|${e.sound}|" +
                "${fmtNum(e.volume ?: 1.0)}|" +
                fmtPitchNum(sanitizedPitch(e.pitch ?: 1.0))
        fun jaccardKey(e: Event, baseTick: Int): String =
            "${e.tick - baseTick}|${e.sound}|" +
                fmtPitchNum(sanitizedPitch(e.pitch ?: 1.0))
        // 精确去重：相对节拍+声音+音量+音调全同
        val exactSeen = HashSet<List<String>>()
        val deduped = mutableListOf<SeqData>()
        for (seq in seqData) {
            val baseTick = seq.events.minOf { it.tick }
            val sig = seq.events.map { exactKey(it, baseTick) }
                .sorted()
            if (exactSeen.add(sig)) {
                deduped.add(seq)
            } else {
                discardedSequences++
                discardedNotes += seq.events.size
            }
        }
        // 近重复：(tick,声音,音调) Jaccard>=0.9
        // 只留音多的一条（同音数留先到），与 iOS 同口径
        val bySize = deduped.sortedWith(
            compareByDescending<SeqData> { it.events.size }
                .thenBy { it.order },
        )
        val keptNear = mutableListOf<SeqData>()
        val keptSets = mutableListOf<Set<String>>()
        for (seq in bySize) {
            val baseTick = seq.events.minOf { it.tick }
            val set = seq.events
                .map { jaccardKey(it, baseTick) }.toSet()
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
                    union > 0 &&
                        inter.toDouble() / union >= 0.9
                }
            }
            if (isNearDup) {
                nearDuplicateSequences++
                discardedSequences++
                discardedNotes += seq.events.size
            } else {
                keptNear.add(seq)
                keptSets.add(set)
            }
        }
        if (discardedSequences > 0) {
            warnings.add(
                "序列去重：丢弃 $discardedSequences 条重复/" +
                    "近重复序列（$discardedNotes 音，其中" +
                    "近重复 Jaccard>=0.9 " +
                    "$nearDuplicateSequences 条），避免" +
                    "同一首歌多份叠音。",
            )
        }
        // 空间聚类：bbox 各向扩 32 相交同簇；主簇=
        // 音数*(时长+1) 最大者（与 iOS 同口径），
        // 簇内并行轨合并，簇外排除并明示。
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
                        a.dimension == b.dimension &&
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
            fun clusterScore(members: List<Int>): Long {
                val notes = members.sumOf {
                    keptNear[it].events.size
                }
                val duration = members.maxOfOrNull { idx ->
                    keptNear[idx].events.maxOf { it.tick }
                } ?: 0
                return notes.toLong() * (duration + 1L)
            }
            val mainRoot = clusters.entries.maxWithOrNull(
                compareBy<Map.Entry<Int, List<Int>>> {
                    clusterScore(it.value)
                }.thenBy { entry ->
                    entry.value.sumOf {
                        keptNear[it].events.size
                    }
                }.thenBy { -it.value.minOf { i ->
                    keptNear[i].order
                } },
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
                    "排除主簇外 $clusterDroppedSeq 条序列" +
                        "（$clusterDroppedNotes 音），" +
                        "不与主曲叠播，只播主簇（含并行轨）。",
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
            droppedZeroVolume = droppedZeroVolume,
            nearDuplicateSequences = nearDuplicateSequences,
            originalDurationTicks = originalDurationTicks,
            flattenedIncludedCount = kept.count {
                it.order in flattenedOrders
            },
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

    /** pitch 格式化：%.6g 保低音相邻半音可分辨
     *  （%.6f 会把极小 pitch 写成 0），与 iOS 同式。 */
    internal fun fmtPitchNum(v: Double): String {
        val safe = if (v.isFinite()) v else 0.0
        var text = String.format(Locale.US, "%.6g", safe)
        if (text.contains('.') && !text.contains('e') &&
            !text.contains('E')
        ) {
            text = text.trimEnd('0').trimEnd('.')
        }
        return text.ifBlank { "0" }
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
        val pit = sanitizedPitch(pitch)
        return "playsound $sound @s ~ ~ ~ " +
            "${fmtNum(vol)} ${fmtPitchNum(pit)} ${fmtNum(vol)}"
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
                !inQuote && (c == '[' || c == '{') -> {
                    depth++; sb.append(c)
                }
                !inQuote && (c == ']' || c == '}') -> {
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
    private fun isCoordinateToken(token: String): Boolean {
        if (token.toDoubleOrNull() != null) return true
        val first = token.firstOrNull() ?: return false
        if (first != '~' && first != '^') return false
        val rest = token.drop(1)
        return rest.isEmpty() || rest.toDoubleOrNull() != null
    }

    /**
     * 解析 playsound 声音/音量/音调（语法：
     * playsound <声音> [目标] [x y z] [音量]
     * [音调] [最小音量]）。声音剥引号小写化、
     * 只认 [a-z0-9_.:-]；目标选择器含空格靠
     * 分词保整；混合坐标（~ 64 ~ / ~~~）都认；
     * 音量/音调只取坐标后头两个数字。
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
        var sound = tokens[at + 1]
        if (sound.length >= 2 && sound.startsWith("\"") &&
            sound.endsWith("\"")
        ) {
            sound = sound.drop(1).dropLast(1)
        }
        sound = sound.lowercase(Locale.US)
        if (!sound.matches(SOUND_ID_RE)) {
            return Triple("", null, null)
        }
        var rest = tokens.drop(at + 2)
        val first = rest.firstOrNull()
        if (first != null && (first.startsWith("@") ||
                first.startsWith("\"") ||
                (!isCoordinateToken(first) &&
                    first.toDoubleOrNull() == null))
        ) {
            rest = rest.drop(1)
        }
        val head = rest.firstOrNull()
        when {
            head != null &&
                head.count { it == '~' || it == '^' } >= 2 &&
                head.all {
                    it == '~' || it == '^' || it.isDigit() ||
                        it == '.' || it == '-' || it == '+'
                } -> rest = rest.drop(1)
            rest.size >= 3 &&
                rest.take(3).all { isCoordinateToken(it) } ->
                rest = rest.drop(3)
            else -> {
                var stripped = 0
                while (stripped < 3) {
                    val t = rest.firstOrNull() ?: break
                    if (!(t.startsWith("~") ||
                            t.startsWith("^")) ||
                        !isCoordinateToken(t)
                    ) {
                        break
                    }
                    rest = rest.drop(1)
                    stripped++
                }
            }
        }
        val vol = rest.getOrNull(0)?.toDoubleOrNull()
            ?.takeIf { it.isFinite() }?.coerceIn(0.0, 1.0)
        val pitch = rest.getOrNull(1)?.toDoubleOrNull()
            ?.takeIf { it.isFinite() && it > 0.0 }
            ?.coerceAtMost(256.0)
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

    /** 自定义指令名校验（同 iOS）：合法原样用。 */
    fun customCommandNameError(raw: String): String? {
        // 首尾空格不静默 trim 掉：生成名与用户输入
        // 不一致会找不到函数，直接报错让改名。
        if (raw != raw.trim()) return "指令名首尾不能有空格"
        val name = raw.trim()
        if (name.isEmpty()) return "指令名不能为空"
        if (name.length > 41) return "指令名最长 41 个字符"
        if (name.first() !in 'a'..'z') {
            return "指令名须小写字母开头，不能空格/中文/大写/数字开头"
        }
        if (!name.all {
                it in 'a'..'z' || it in '0'..'9' ||
                    it == '_' || it == '-'
            }) {
            return "指令名只能小写字母、数字、下划线、连字符，不能空格/中文/大写"
        }
        if (name == "batch" || BATCH_BASE_RE.matches(name)) {
            return "指令名 batch / batch_6位哈希是批量合并" +
                "保留名，换个名字"
        }
        if (name.endsWith("_") || name.endsWith("-") ||
            name == "tick" || name.endsWith("_tick") ||
            name.endsWith("_stop") ||
            name.endsWith("_sched") ||
            BATCH_SUFFIX_RE.containsMatchIn(name) ||
            HASH_SUFFIX_RE.containsMatchIn(name)
        ) {
            return "指令名不能以 _、-、_tick、_stop、_sched、_b数字或6位哈希结尾"
        }
        return null
    }

    /**
     * 函数 stem 是否属于工坊自有旧包：包目录
     * mcw_<函数族>（自定义名 mcw_a6，或默认名
     * mcw_a6_<6位哈希>）里的同族函数是上次
     * 注入的自己，重复注入直接替换更新，不算
     * 重名；外来包（非 mcw_ 本族目录）同名
     * 仍拒绝，防剪掉别人的函数冒充更新。
     */
    fun isOwnWorkshopPackStem(
        packName: String, stem: String,
    ): Boolean {
        if (!packName.startsWith("mcw_")) return false
        // 合并包 mcw_batch_<hash> 里每首 start/stop/桶
        // 与共享 tick/sched 都是工坊自有，重复注入
        // 按合并包规则整包替换或只剪该首，不算外来重名。
        if (MERGED_PACK_RE.matches(packName)) return true
        val packBase = packName.removePrefix("mcw_")
        return isFunctionFamilyStem(stem, packBase) ||
            isFunctionFamilyStem(
                stem, sanitizedStem(packBase),
            )
    }

    /**
     * 自定义指令重名校验（同 iOS duplicate 判定）：
     * 与存档已有外来函数主名精确命中、或已有同族
     * （_tick/_stop/_sched/_bN/6 位哈希族）即重名；
     * 空名不查（生成时用默认函数名）。调用方先
     * 滤掉自有旧包 stem（isOwnWorkshopPackStem），
     * 重复注入自己不算重名。非自定义注入不走
     * 此校验，同族旧工坊包照常替换移除。
     */
    fun duplicateCommandError(
        name: String,
        existing: Collection<String>,
    ): String? {
        val trimmed = name.trim()
        if (trimmed.isEmpty()) return null
        if (trimmed in existing || existing.any {
                isFunctionFamilyStem(it, trimmed)
            }
        ) {
            return "指令名重名：存档里已有函数 " +
                "/function $trimmed，" +
                "改个不同的名字再生成/注入。"
        }
        return null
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
     * 活动栏曲名净化：剥 § 格式码、换行/控制
     * 字符换空格、折叠空格、限长 48 字。
     */
    fun displayTitle(raw: String): String {
        val sb = StringBuilder()
        var skipNext = false
        for (c in raw) {
            if (skipNext) {
                skipNext = false
                continue
            }
            when {
                c == '§' -> skipNext = true
                c == '\n' || c == '\r' || c == '\t' ||
                    c.code < 0x20 || c.code == 0x7F ->
                    sb.append(' ')
                else -> sb.append(c)
            }
        }
        val collapsed = sb.toString()
            .split(SPACE_RE).filter { it.isNotEmpty() }
            .joinToString(" ")
        return if (collapsed.length > 48) {
            collapsed.take(48) + "…"
        } else {
            collapsed
        }
    }

    /**
     * 实际函数名 = 净化名 + 内容短哈希：同名
     * 不同曲/改版/不同语法不跨包同名并存
     * （两份 tick.json 同名双跑时钟跳格）。
     */
    fun contentBase(sanitized: String, signature: String): String {
        val stem = if (sanitized.length > 41) {
            sanitized.take(41).trim('_', '-')
        } else {
            sanitized
        }
        return stem + "_" + shortHash(signature)
    }

    /** 从实际函数名剥内容哈希后缀得净化名。 */
    fun sanitizedStem(base: String): String {
        val parts = base.split("_")
        val last = parts.lastOrNull() ?: return base
        return if (parts.size > 1 && last.length == 6 &&
            last.all { it.isDigit() || it in 'a'..'f' }
        ) {
            base.dropLast(7)
        } else {
            base
        }
    }

    /**
     * 函数 stem 是否属于某净化名函数族：本名 /
     * 本名_<6位哈希>，可选 _tick/_stop/_sched/
     * _b<桶号> 后缀。注入扫描同名旧包靠它认亲。
     */
    fun isFunctionFamilyStem(
        stem: String, sanitized: String,
    ): Boolean {
        var core = stem
        for (suffix in listOf("_tick", "_stop", "_sched")) {
            if (core.endsWith(suffix)) {
                core = core.dropLast(suffix.length)
                break
            }
        }
        core = core.replace(BATCH_SUFFIX_RE, "")
        // batch 是合并保留名：batch_<6位哈希> 是共享
        // 调度族，不得被 sanitized=batch 误认成自己。
        if (sanitized == "batch" ||
            BATCH_BASE_RE.matches(sanitized)
        ) {
            return core == sanitized
        }
        if (core == sanitized) return true
        if (!core.startsWith(sanitized + "_")) return false
        val hash = core.drop(sanitized.length + 1)
        return hash.length == 6 &&
            hash.all { it.isDigit() || it in 'a'..'f' }
    }

    /**
     * tick.json 剪掉某净化名函数族注册值；
     * 解析不了返回 null（调用方明示不静默改）。
     */
    fun prunedTickJSON(
        text: String, sanitized: String,
    ): String? = prunedTickJSON(text, listOf(sanitized))

    /** tick.json 一次剪掉多首函数族注册值（批量/外来包）。 */
    fun prunedTickJSON(
        text: String, sanitizedNames: Collection<String>,
    ): String? {
        val values = QUOTED_RE
            .findAll(text).map { it.groupValues[1] }
            .filter { it != "values" }.toList()
        if (!text.contains("\"values\"")) return null
        // tick 叠加防线：同名注册去重保序
        val kept = values.filter { value ->
            sanitizedNames.none {
                isFunctionFamilyStem(value, it)
            }
        }.distinct()
        return "{\"values\":[" +
            kept.joinToString(",") { jsonString(it) } +
            "]}\n"
    }

    /** 单首函数注入回执（UI 明示，不假成功）。 */
    data class InjectFunctionResult(
        val base: String,
        val playCommand: String,
        val noteCount: Int,
        val bucketCount: Int,
        val commandsPatched: Boolean,
        val encryptionNote: String,
        val discardedSequences: Int,
        val discardedNotes: Int,
        /** 实际生成语法（回执明示）。 */
        val syntax: CommandSyntax = CommandSyntax.NETEASE,
        val syntaxDetected: Boolean = false,
        /** 主簇外/Jaccard/摊开/vol0/时钟等警告进回执。 */
        val warnings: List<String> = emptyList(),
        val packUuid: String = "",
        val packVersion: List<Int> = listOf(1, 0, 0),
        val droppedZeroVolume: Int = 0,
    )

    /** 函数行为包生成回执：UI 与节拍表同口径。 */
    data class GenerationReceipt(
        val base: String,
        val title: String,
        val noteCount: Int,
        val bucketCount: Int,
        val totalTicks: Int,
        val syntax: CommandSyntax,
        val warnings: List<String>,
        val droppedZeroVolume: Int,
        val pitchFolded: Int,
        val discardedSequences: Int,
        val discardedNotes: Int,
        val nearDuplicateSequences: Int,
        val packUuid: String,
        val packVersion: List<Int>,
        val contentHash: String,
    )

    /** 批量合并单包的一首输入（选曲顺序即包内顺序）。 */
    data class BatchSongInput(
        val result: ScanResult,
        val outputName: String,
        val displayName: String? = null,
        val customCommandName: String? = null,
    )

    /** 合并单包生成回执：每首回执不丢，共享调度一份。 */
    data class MergedGenerationReceipt(
        val batchBase: String,
        val songs: List<GenerationReceipt>,
        val totalNotes: Int,
        val totalBuckets: Int,
        val syntax: CommandSyntax,
        val packUuid: String,
        val packVersion: List<Int>,
        val contentHash: String,
    )

    /** 批量函数注入回执：一个合并包，每首警告保留。 */
    data class InjectBatchFunctionResult(
        val batchBase: String,
        val songs: List<InjectFunctionResult>,
        val totalNotes: Int,
        val totalBuckets: Int,
        val commandsPatched: Boolean,
        val encryptionNote: String,
        val syntax: CommandSyntax,
        val syntaxDetected: Boolean = true,
        /** 注入层警告（旧包移除/消失歌曲/语法探测）。 */
        val warnings: List<String> = emptyList(),
        val packUuid: String = "",
        val packVersion: List<Int> = listOf(1, 0, 0),
    )

    /** 调度后的一音（合并/摊开后口径）。 */
    private data class ScheduledNote(
        val tick: Int,
        val sound: String,
        val volume: Double,
        val pitch: Double,
        val rawPitch: Double = pitch,
    )

    private data class ScheduleResult(
        val notes: List<ScheduledNote>,
        val droppedZeroVolume: Int,
        val pitchFolded: Int,
        val spreadMoved: Int,
        val spreadMaxShift: Int = 0,
        val mergedNotes: Int = 0,
    )

    /**
     * 音符调度：同 tick 同声同音高能量合并（单份
     * 不叠音）；音量归零丢弃并计数；音高全音域直写、超域钳顶
     * 并计数；扫描与选曲两路都按 24 音/tick
     * 密度限幅顺延摊开、不删音（与 iOS 同口径）。
     */
    private fun scheduleNotes(
        result: ScanResult,
    ): ScheduleResult {
        var droppedZeroVolume = 0
        var mergedNotes = 0
        val groups = LinkedHashMap<
            Triple<Int, String, String>,
            Pair<ScheduledNote, Double>>()
        for (event in result.events) {
            val parsed = if (event.sound.isNotEmpty()) {
                Triple(event.sound, event.volume, event.pitch)
            } else {
                parsePlaysound(event.command)
            }
            val vol = (parsed.second ?: 1.0).coerceIn(0.0, 1.0)
            if (parsed.first.isEmpty()) continue
            if (vol <= 0.0) {
                droppedZeroVolume++
                continue
            }
            val pitch = sanitizedPitch(parsed.third ?: 1.0)
            val tick = event.tick.coerceAtLeast(0)
            val key = Triple(tick, parsed.first, fmtPitchNum(pitch))
            val old = groups[key]
            groups[key] = if (old == null) {
                ScheduledNote(
                    tick, parsed.first, vol, pitch,
                    rawPitch = parsed.third ?: 1.0,
                ) to vol
            } else {
                mergedNotes++
                old.first to old.second + vol
            }
        }
        val merged = groups.values.mapNotNull { (note, energy) ->
            val vol = minOf(
                1.0,
                kotlin.math.round(
                    energy * 100.0,
                ) / 100.0,
            )
            if (vol <= 0.0) {
                droppedZeroVolume++
                null
            } else {
                note.copy(volume = vol)
            }
        }.sortedWith(
            compareBy({ it.tick }, { it.sound }, { it.pitch }),
        )
        val pitchFolded = merged.count {
            it.rawPitch > 256.0
        }
        // 24/tick 摊开不级联：每 tick 按优先级
        // （音量大/音高高=主音）钉头 24 音，
        // 超限伴奏顺延最早空位，不挤走后面
        // tick 原本的音（旧贪心级联漂移）。
        val occupancy = HashMap<Int, Int>()
        val assigned = IntArray(merged.size)
        val overflow = mutableListOf<Int>()
        val byTick = merged.indices.groupBy { merged[it].tick }
        for ((tick, indices) in byTick) {
            val ranked = indices.sortedWith(
                compareByDescending<Int> {
                    merged[it].volume * 10 +
                        minOf(merged[it].pitch, 2.0)
                }.thenBy { it },
            )
            for ((rank, i) in ranked.withIndex()) {
                if (rank < 24) {
                    assigned[i] = tick
                    occupancy[tick] =
                        (occupancy[tick] ?: 0) + 1
                } else {
                    overflow.add(i)
                }
            }
        }
        overflow.sortWith(
            compareBy<Int> { merged[it].tick }
                .thenByDescending {
                    merged[it].volume * 10 +
                        minOf(merged[it].pitch, 2.0)
                }.thenBy { it },
        )
        var spreadMoved = 0
        var spreadMaxShift = 0
        var pointer = 0
        for (i in overflow) {
            var t = maxOf(pointer, merged[i].tick + 1)
            while ((occupancy[t] ?: 0) >= 24) {
                t++
                require(t <= 1_000_000) {
                    "曲目过长或同刻音符过多，摊开后" +
                        "超过函数行为包时长上限，已拒绝生成。"
                }
            }
            occupancy[t] = (occupancy[t] ?: 0) + 1
            assigned[i] = t
            pointer = t
            spreadMoved++
            spreadMaxShift = maxOf(
                spreadMaxShift, t - merged[i].tick,
            )
        }
        val out = merged.mapIndexed { i, note ->
            if (assigned[i] == note.tick) {
                note
            } else {
                note.copy(tick = assigned[i])
            }
        }.sortedWith(
            compareBy({ it.tick }, { it.sound }, { it.pitch }),
        )
        return ScheduleResult(
            out, droppedZeroVolume, pitchFolded, spreadMoved,
            spreadMaxShift, mergedNotes,
        )
    }

    /** 摊开量大警告（与 iOS spreadWarning 同口径）。 */
    private fun spreadWarning(
        moved: Int, maxShift: Int, noteCount: Int,
        duration: Int, originalDuration: Int,
    ): String? {
        if (moved <= 0) return null
        val extension = duration - originalDuration
        val large = maxShift >= 20 ||
            moved >= maxOf(100, noteCount / 10) ||
            extension >= 20
        return if (large) {
            "摊开量大：同 tick 超过 24 音，$moved 音" +
                "顺延（最大顺延 $maxShift tick，约 " +
                String.format(
                    Locale.US, "%.1f", maxShift / 20.0,
                ) + " 秒），主音保留原 tick、伴奏" +
                "优先顺延，时长 $duration tick，" +
                "节奏可能听感偏移，不删音。"
        } else {
            "同 tick 超过 24 音已顺延摊开不删音" +
                "（$moved 音移位，最大顺延 " +
                "$maxShift tick），时长 $duration tick。"
        }
    }

    /** execute 包装（语法分流唯一处）。 */
    internal fun executeWrap(
        syntax: CommandSyntax,
        selector: String,
        atEyeHeight: Boolean,
        command: String,
        sourceHeight: Double? = null,
    ): String {
        // 发声行声源抬到头顶上方（眼高+3*vol）
        // 防移动声像左右摆；未给高度按 vol=1。
        val height = sourceHeightText(
            sourceHeight?.let { (it - 1.62) / 3.0 } ?: 1.0,
        )
        return when (syntax) {
            CommandSyntax.NETEASE ->
                "execute $selector " +
                    (if (atEyeHeight) {
                        "~ ~$height ~ "
                    } else {
                        "~ ~ ~ "
                    }) + command
            CommandSyntax.INTERNATIONAL ->
                if (atEyeHeight) {
                    "execute as $selector at @s " +
                        "positioned ~ ~$height ~ run $command"
                } else {
                    "execute as $selector run $command"
                }
        }
    }

    internal const val OWNER_OBJECTIVE = "mcw_owner"

    internal fun ownerId(base: String): Int =
        shortHash(base).toInt(16).takeIf { it != 0 } ?: 1

    /**
     * 包内容身份：函数条目（manifest 除外）FNV-1a 64
     * 得 contentHash，UUID 随函数名派生，版本为
     * 哈希小版本（见下）；manifest header/module
     * 与双注册三处必须用同一份返回值。
     */
    internal fun packIdentity(
        base: String,
        entries: List<Pair<String, ByteArray>>,
        seedWithContentHash: Boolean = false,
    ): Triple<String, Pair<String, String>, List<Int>> {
        var hash = 0xcbf29ce484222325uL
        fun mix(bytes: ByteArray) {
            for (byte in bytes) {
                hash = hash xor (byte.toInt() and 0xFF).toULong()
                hash *= 0x100000001b3uL
            }
        }
        for ((name, data) in entries.sortedBy { it.first }) {
            if (name == "manifest.json") continue
            mix(name.toByteArray(Charsets.UTF_8))
            mix(byteArrayOf(0))
            mix(data)
            mix(byteArrayOf(0xFF.toByte()))
        }
        val contentHash = "%016x".format(hash.toLong())
        // 版本字节安全单调版（27.8.43 P0 a6 未找到）：
        // 27.8.38 起 [300,秒高,秒低] 大版本从未在
        // 网易真机验证，注入后游戏找不到函数；
        // 改分钟三字节每段≤255逐分钟单调（现约
        // [56,28,x]），UUID 换 v2 种子逃已装大版本
        // 降级忽略，旧种子在注入注销清单内。
        val minutes = maxOf(
            0L, System.currentTimeMillis() / 60_000L -
                26_297_280L,
        )
        val version = listOf(
            ((minutes shr 16) and 0xFFL).toInt(),
            ((minutes shr 8) and 0xFFL).toInt(),
            (minutes and 0xFFL).toInt(),
        )
        // 合并包 batchBase 只由 bases 派生，自定义名
        // 同名改内容时 UUID 带内容哈希后缀逃旧包缓存；
        // 单包种子形态不变。
        val seedSuffix = if (seedWithContentHash) {
            ":$contentHash"
        } else {
            ""
        }
        return Triple(
            contentHash,
            stableUUID("header:v2:$base$seedSuffix") to
                stableUUID("module:v2:$base$seedSuffix"),
            version,
        )
    }

    internal fun syntaxLabel(syntax: CommandSyntax): String =
        if (syntax == CommandSyntax.INTERNATIONAL) {
            "国际新语法"
        } else {
            "网易旧语法"
        }

    /** 四个记分板目标初始化行（start/tick/sched 共用）。 */
    internal fun objectiveLines(
        clock: String, playing: String, seen: String,
    ): List<String> = listOf(
        "scoreboard objectives add $clock dummy",
        "scoreboard objectives add $playing dummy",
        "scoreboard objectives add $seen dummy",
        "scoreboard objectives add $OWNER_OBJECTIVE dummy",
    )

    internal fun commentSafe(text: String): String =
        text.replace("\n", " ").replace("\r", " ")

    /**
     * 启动函数行（单首/合并每首同口径）：先关命令
     * 反馈与设上限、建目标、停其它歌的音，再把
     * 镜像与全员时钟/开关/seen/owner 对齐本首。
     */
    internal fun startLines(
        base: String, title: String, noteCount: Int,
        totalTicks: Int, syntax: CommandSyntax,
        clock: String, playing: String, seen: String,
        mirror: String, owner: Int,
    ): List<String> = listOf(
        "# ${commentSafe(base)} 启动：/function $base" +
            "（${syntaxLabel(syntax)}）",
        "# 曲名：${commentSafe(title)} · $noteCount 音 · " +
            "时长 $totalTicks tick · " +
            "停止：/function ${base}_stop",
        "gamerule commandblockoutput false",
        "gamerule sendcommandfeedback false",
        "gamerule maxcommandchainlength 1000000",
        "gamerule functioncommandlimit 1000000",
    ) + objectiveLines(clock, playing, seen) + listOf(
        // 清理其它歌：停正在响的音，owner 改写后
        // 其它歌调度因 owner 不匹配自动停摆。
        "stopsound @a",
        "scoreboard players set $mirror $clock -1",
        "scoreboard players set $mirror $playing 1",
        "scoreboard players set @a $clock -1",
        "scoreboard players set @a $playing 1",
        "scoreboard players set @a $seen 0",
        "scoreboard players set @a $OWNER_OBJECTIVE $owner",
        "titleraw @a actionbar {\"rawtext\":[{\"text\":" +
            jsonString(
                "♪ $title\n开始播放 · " +
                    "停止 /function ${base}_stop",
            ) + "}]}",
    )

    /**
     * 停止函数行：只停执行者。单包 seen=1；合并包
     * seen=ownerId 记住停的是哪首，共享调度靠它
     * 不把停掉的人拉回本首、又能拉进别的歌。
     */
    internal fun stopLines(
        base: String, title: String, playing: String,
        seen: String, seenValue: Int,
    ): List<String> = listOf(
        "# ${commentSafe(base)} 停止（只停执行者）",
        "scoreboard players set @s $playing 0",
        "scoreboard players set @s $seen $seenValue",
        "scoreboard players set @s $OWNER_OBJECTIVE 0",
        "stopsound @s",
        "titleraw @s actionbar {\"rawtext\":[{\"text\":" +
            jsonString("♪ $title\n已停止") + "}]}",
    )

    /** 调度公共头：目标初始化 + 无分数者初始化。 */
    internal fun schedHeadLines(
        clock: String, playing: String, seen: String,
    ): List<String> = objectiveLines(clock, playing, seen) +
        listOf(
            "scoreboard players add @a $playing 0",
            "scoreboard players add @a $seen 0",
            "scoreboard players add @a $OWNER_OBJECTIVE 0",
        )

    /**
     * 一首歌在调度文件里的段：合并包以标记行开头
     * 供单首注入时只剪该段。seenReset 为合并包
     * 专属两行：把停过别的歌的人 seen 清零待拉入，
     * 停过本首（seen=ownerId）的人保留不拉回；
     * ownerId=1 时下半区间为空只写一行。
     */
    internal fun schedSegmentLines(
        base: String, syntax: CommandSyntax,
        clock: String, playing: String, seen: String,
        mirror: String, owner: Int, totalTicks: Int,
        bucketRanges: List<Pair<Int, Int>>,
        seenReset: Boolean,
    ): List<String> {
        val gate = "@a[scores={$playing=1," +
            "$OWNER_OBJECTIVE=$owner},c=1]"
        val joiners = "@a[scores={$playing=0,$seen=0}]"
        val lines = mutableListOf<String>()
        if (seenReset) {
            lines += "# mcw-song:$base"
            if (owner > 1) {
                lines += executeWrap(
                    syntax, gate, atEyeHeight = false,
                    command = "scoreboard players set " +
                        "@a[scores={$playing=0," +
                        "$seen=1..${owner - 1}}] $seen 0",
                )
            }
            lines += executeWrap(
                syntax, gate, atEyeHeight = false,
                command = "scoreboard players set " +
                    "@a[scores={$playing=0," +
                    "$seen=${owner + 1}..}] $seen 0",
            )
        }
        // 中途加入同步：有人在播本曲时，新人
        // （playing=0 且未手动停过本首）对齐镜像。
        lines += executeWrap(
            syntax, gate, atEyeHeight = false,
            command = "scoreboard players operation " +
                "$joiners $clock = $mirror $clock",
        )
        lines += executeWrap(
            syntax, gate, atEyeHeight = false,
            command = "scoreboard players set " +
                "$joiners $OWNER_OBJECTIVE $owner",
        )
        lines += executeWrap(
            syntax, gate, atEyeHeight = false,
            command = "scoreboard players set " +
                "$joiners $playing 1",
        )
        // 镜像/持有者 +1（有人在播本曲才走，只触发一次）。
        lines += executeWrap(
            syntax, gate, atEyeHeight = false,
            command = "scoreboard players add " +
                "$mirror $clock 1",
        )
        // 重进差值同步：全员时钟每 tick 对齐镜像，
        // 断线落后的差值一次补齐。
        lines += "scoreboard players operation " +
            "@a[scores={$playing=1," +
            "$OWNER_OBJECTIVE=$owner}] $clock " +
            "= $mirror $clock"
        for ((b, range) in bucketRanges.withIndex()) {
            val selector = if (
                syntax == CommandSyntax.INTERNATIONAL
            ) {
                "@a[scores={$playing=1," +
                    "$OWNER_OBJECTIVE=$owner," +
                    "$clock=${range.first}..${range.second}},c=1]"
            } else {
                "@a[scores={$playing=1," +
                    "$OWNER_OBJECTIVE=$owner," +
                    "$clock=${range.first}..${range.second}}]"
            }
            lines += executeWrap(
                syntax, selector, atEyeHeight = false,
                command = "function ${base}_b$b",
            )
        }
        lines += "scoreboard players set " +
            "@a[scores={$OWNER_OBJECTIVE=$owner," +
            "$clock=${totalTicks + 2}..}] $playing 0"
        return lines
    }

    /** manifest 文本（单包/合并包共用，min_engine 固定）。 */
    internal fun manifestText(
        name: String, description: String,
        uuids: Pair<String, String>, version: List<Int>,
    ): String {
        val versionText = version.joinToString(", ")
        return "{\n" +
            "  \"format_version\": 2,\n" +
            "  \"header\": {\n" +
            "    \"name\": " + jsonString(name) + ",\n" +
            "    \"description\": " +
                jsonString(description) + ",\n" +
            "    \"uuid\": \"${uuids.first}\",\n" +
            "    \"version\": [$versionText],\n" +
            "    \"min_engine_version\": [1, 16, 0]\n" +
            "  },\n" +
            "  \"modules\": [{\n" +
            "    \"type\": \"data\",\n" +
            "    \"uuid\": \"${uuids.second}\",\n" +
            "    \"version\": [$versionText]\n" +
            "  }]\n" +
            "}\n"
    }

    /** 函数条目打包成 .mcpack 字节（manifest 在首）。 */
    internal fun packZipBytes(
        manifest: String,
        entries: List<Pair<String, ByteArray>>,
    ): ByteArray = ByteArrayOutputStream().use { baos ->
        ZipOutputStream(baos).use { zip ->
            zip.putNextEntry(ZipEntry("manifest.json"))
            zip.write(manifest.toByteArray(Charsets.UTF_8))
            zip.closeEntry()
            for ((name, bytes) in entries) {
                zip.putNextEntry(ZipEntry(name))
                zip.write(bytes)
                zip.closeEntry()
            }
        }
        baos.toByteArray()
    }

    /** 批量合并包基名：选曲顺序 bases+语法+每桶上限派生。 */
    fun batchBaseFor(
        bases: List<String>, syntax: CommandSyntax,
        bucketLineCap: Int,
    ): String = "batch_" + shortHash(
        bases.joinToString("|") + "|" + syntax.name +
            "|" + bucketLineCap.coerceIn(10, 9000),
    )

    /**
     * 批量 base/owner 校验（注入前）：base 两两不同、
     * ownerId 两两不同且非零、保留名拦截，撞了
     * 点名哪两首让改名。
     */
    fun batchBaseError(
        bases: List<String>, titles: List<String>,
    ): String? {
        fun label(index: Int): String =
            "《${titles.getOrNull(index) ?: bases[index]}》" +
                "/function ${bases[index]}"
        for ((index, base) in bases.withIndex()) {
            if (base == "batch" || BATCH_BASE_RE.matches(base)) {
                return "${label(index)} 是批量合并保留名，" +
                    "改曲名或自定义指令名再注入。"
            }
        }
        val seenBase = HashMap<String, Int>()
        for ((index, base) in bases.withIndex()) {
            val prev = seenBase.put(base, index)
            if (prev != null) {
                return "批量函数名重复：${label(prev)} 与 " +
                    "${label(index)} 同名，改曲名或" +
                    "自定义指令名再注入。"
            }
        }
        val seenOwner = HashMap<Int, Int>()
        for ((index, base) in bases.withIndex()) {
            val owner = ownerId(base)
            if (owner == 0) {
                return "${label(index)} 的播放编号为 0，" +
                    "改指令名再注入。"
            }
            val prev = seenOwner.put(owner, index)
            if (prev != null) {
                return "批量播放编号撞号：${label(prev)} 与 " +
                    "${label(index)} 编号相同，改其中一首" +
                    "的指令名再注入。"
            }
        }
        return null
    }

    /**
     * 从合并包共享 sched 里剪掉指定歌曲段（标记行
     * 到下一标记行前）；任一标记缺失返回 null，
     * 调用方整包移除不留半截调度。
     */
    fun prunedMergedSched(
        text: String, bases: Set<String>,
    ): String? {
        val found = mutableSetOf<String>()
        val kept = mutableListOf<String>()
        var skipping = false
        for (line in text.lines()) {
            if (line.startsWith("# mcw-song:")) {
                val base = line.removePrefix("# mcw-song:")
                    .trim()
                skipping = base in bases
                if (skipping) found += base
            }
            if (!skipping) kept += line
        }
        if (found != bases) return null
        return kept.joinToString("\n").trimEnd('\n') + "\n"
    }

    /** 合并包共享 sched 里的歌曲段标记顺序。 */
    fun mergedSchedSongBases(text: String): List<String> =
        text.lines().filter {
            it.startsWith("# mcw-song:")
        }.map { it.removePrefix("# mcw-song:").trim() }

    private fun bucketSelector(
        syntax: CommandSyntax,
        clock: String,
        playing: String,
        owner: Int,
        atTick: Int,
    ): String {
        val scores = "$playing=1,$OWNER_OBJECTIVE=$owner," +
            "$clock=$atTick"
        return if (syntax == CommandSyntax.INTERNATIONAL) {
            "@a[scores={$scores}]"
        } else {
            "@s[scores={$scores}]"
        }
    }

    private fun actionbarLine(
        syntax: CommandSyntax,
        clock: String,
        playing: String,
        owner: Int,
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
            "$bar $pct% · 剩余 ${mmss(remainTicks)} / " +
                "总 ${mmss(totalTicks)}"
        }
        val text = "♪ ${displayTitle(title)}\n$line2"
        // 目标名写全 playing 目标（旧版写死 p=1 字面量，
        // 活动栏永远不显示）；owner 门控防串歌。
        return executeWrap(
            syntax,
            bucketSelector(syntax, clock, playing, owner, atTick),
            atEyeHeight = false,
            command = "titleraw @s actionbar " +
                "{\"rawtext\":[{\"text\":" +
                jsonString(text) + "}]}",
        )
    }

    /** 每桶行数：无曲目信息时默认 4000；有曲目时
     * 按播放复杂度自动建议（recommendedSplit）。
     * 执行模型：每 tick 调度只进当前桶，但桶内每行
     * 都带 clock 精确门控逐行求值，调度文件每 tick
     * 还要扫全部桶的 dispatch 行——每 tick 求值量
     * 约 = 单桶行数 + 桶数，整曲求值量约 =
     * 时长 tick ×（单桶行数 + 桶数）。桶越小每 tick
     * 越轻但文件越多、首次加载越慢；自动建议在
     * 全部档位里按两者总成本取最优，不再固定 4000
     * （小歌 4000 一桶到底，每 tick 白扫整曲）。
     * 可调 10..9000（27.8.33 极限档）：极细
     * 10 行/桶播放每 tick 最轻、文件最多；极粗
     * 9000 行/桶文件最少，仍留 functionCommandLimit
     * 10000 调度余量，不再往上顶满。 */
    const val RECOMMENDED_BUCKET_LINE_CAP = 4000

    /** 可选档位（极限档，27.8.33）：极细
     * 10/25/50、常规档、极粗 9000，
     * 共 16 档；滑杆另可 10 步进微调。极限档
     * 是给用户自己选的，不藏不拦，只在警告里
     * 把代价说清（极细文件多加载慢、极粗每
     * tick 整桶求值重）。 */
    val BUCKET_LINE_CAP_OPTIONS = listOf(
        10, 25, 50, 100, 200, 300, 500, 750,
        1000, 1500, 2000, 3000, 4000, 6000,
        8000, 9000,
    )

    /** 档位 chip 文案：两端极限档带标记，
     * 自动建议档带「荐」，每档标该档约多少
     * 文件、播放每 tick 约翻多少行（单桶
     * 最多行 + 调度桶数），选之前账算清。 */
    fun bucketLineCapLabel(
        option: Int,
        recommendedCap: Int,
        fileCount: Int,
        evalPerTick: Int,
    ): String = buildString {
        append(option)
        if (option == 10) append(" 极细")
        if (option == 9000) append(" 极粗")
        if (option == recommendedCap) append(" 荐")
        append(" · ${fileCount}文件")
        append(" · 每刻${evalPerTick}行")
    }

    data class SplitRecommendation(
        val cap: Int,
        /** 总执行行数（音符 + 活动栏）。 */
        val totalLines: Int,
        val avgNotesPerTick: Double,
        val peakNotesPerTick: Int,
        /** 建议档下每 tick 约求值行数。 */
        val evalPerTick: Int,
        val bucketCount: Int,
        val fileCount: Int,
        val reason: String,
    )

    /**
     * 按播放复杂度自动建议每桶行数：输入总执行
     * 次数（音数+活动栏）、时长、每 tick 分布
     * （平均/峰值密度），逐档模拟拆分，成本 =
     * 时长 ×（单桶行数 + 桶数）+ 每文件加载
     * 折算 3000 次求值 × 文件数，取成本最低档；
     * 同成本取文件更少的大档。
     */
    fun recommendedSplit(
        noteCount: Int,
        durationTicks: Int,
        tickCounts: List<Int> = emptyList(),
    ): SplitRecommendation {
        // 无歌零值早返回默认档：旧版 (0,0) 全档同成本，
        // <= tie-break 一路取到 9000 极粗档并被自动
        // 应用落盘，空曲库点开工坊就污染默认拆分。
        if (noteCount <= 0 && durationTicks <= 0) {
            val empty = splitEstimate(
                0, 0,
                bucketLineCap = RECOMMENDED_BUCKET_LINE_CAP,
            )
            return SplitRecommendation(
                cap = RECOMMENDED_BUCKET_LINE_CAP,
                totalLines = empty.totalLines,
                avgNotesPerTick = 0.0,
                peakNotesPerTick = 0,
                evalPerTick = empty.maxBucketLines +
                    empty.bucketCount,
                bucketCount = empty.bucketCount,
                fileCount = empty.fileCount,
                reason = "暂无歌曲数据，自动建议先用默认" +
                    "每桶 $RECOMMENDED_BUCKET_LINE_CAP 行；" +
                    "选好歌后按播放复杂度重新建议。",
            )
        }
        val duration = maxOf(durationTicks, 1)
        val avg = maxOf(noteCount, 0).toDouble() /
            duration
        val peak = tickCounts.maxOrNull()
            ?: maxOf(1, kotlin.math.ceil(avg).toInt())
        var bestCap = RECOMMENDED_BUCKET_LINE_CAP
        var bestSplit: SplitEstimate? = null
        var bestCost = Double.MAX_VALUE
        for (cap in BUCKET_LINE_CAP_OPTIONS) {
            // 极小歌（≤100 音）自动档下限 100：一桶装得下
            // 就不荐极细档白拆文件（手动仍可选 10/25/50）
            if (noteCount in 1..100 && cap < 100) continue
            val split = splitEstimate(
                noteCount, durationTicks, tickCounts,
                bucketLineCap = cap,
            )
            val cost = duration.toDouble() *
                (split.maxBucketLines +
                    split.bucketCount) +
                3000.0 * split.fileCount
            // 同成本仅文件更少才取大档：极小歌全档同
            // 文件数时不再一路 tie 到 9000 极粗档
            if (cost < bestCost ||
                (cost == bestCost &&
                    split.fileCount <
                    (bestSplit?.fileCount ?: Int.MAX_VALUE))
            ) {
                bestCost = cost
                bestCap = cap
                bestSplit = split
            }
        }
        val chosen = bestSplit!!
        val evalPerTick = chosen.maxBucketLines +
            chosen.bucketCount
        val avgText = String.format(
            java.util.Locale.US, "%.2f", avg,
        )
        return SplitRecommendation(
            cap = bestCap,
            totalLines = chosen.totalLines,
            avgNotesPerTick = avg,
            peakNotesPerTick = peak,
            evalPerTick = evalPerTick,
            bucketCount = chosen.bucketCount,
            fileCount = chosen.fileCount,
            reason = "自动建议每桶 $bestCap 行：" +
                "共 ${chosen.totalLines} 行执行 · " +
                "平均 $avgText 音/tick · " +
                "峰值 $peak 音/tick，每 tick 约求值 " +
                "$evalPerTick 行、约 " +
                "${chosen.fileCount} 个文件。" +
                "桶越小每 tick 越轻、文件越多加载越慢，" +
                "已按总成本取最优。",
        )
    }

    data class SplitEstimate(
        val bucketCount: Int,
        val fileCount: Int,
        val totalLines: Int,
        val maxBucketLines: Int,
        val warning: String?,
    )

    /**
     * 文件数预估：与实际分桶同模拟（活动栏+同 tick 整组
     * 不切），预估=实际。
     *
     * 算术化（闪退修复）：旧版按 durationTicks 逐 tick 建
     * sortedMap，批量残留/异常时长（duration 极大）时在
     * 组合期 summaryFor 同步逐 tick 估算直接卡死/OOM。
     * 现流式贪心打包：均匀分布段是周期 20 的模式
     * （每 20 tick 一行活动栏），base=0 / base>=cap 走
     * 公式，长段走状态循环快进，复杂度与时长无关；
     * 结果与逐 tick 模拟逐项一致（自检含 20 亿 tick
     * 极端时长与普通曲目对照值）。
     */
    fun splitEstimate(
        noteCount: Int,
        durationTicks: Int,
        tickCounts: List<Int> = emptyList(),
        bucketLineCap: Int,
    ): SplitEstimate {
        val cap = bucketLineCap.coerceIn(10, 9000).toLong()
        val duration = durationTicks.coerceAtLeast(0).toLong()
        val notes = noteCount.coerceAtLeast(0).toLong()
        var buckets = 0L
        var lines = 0L
        var maxLines = 0L
        var total = 0L
        fun process(group: Long) {
            if (group <= 0L) return
            total += group
            if (lines > 0L && lines + group > cap) {
                buckets++
                if (lines > maxLines) maxLines = lines
                lines = 0L
            }
            lines += group
            if (lines >= cap) {
                buckets++
                if (lines > maxLines) maxLines = lines
                lines = 0L
            }
        }
        fun barOnes(start: Long, count: Long): Long {
            if (count <= 0L) return 0L
            val first = start + (20L - start % 20L) % 20L
            if (first >= start + count) return 0L
            return 1L + (start + count - 1L - first) / 20L
        }
        // 周期段：tick t 的组 = base + (t%20==0 时活动栏 1)
        fun processPeriodic(start: Long, count: Long, base: Long) {
            if (count <= 0L) return
            if (base == 0L) {
                // 只有活动栏单行：公式打包
                val ones = barOnes(start, count)
                total += ones
                val combined = lines + ones
                if (combined >= cap && cap > maxLines) {
                    maxLines = cap
                }
                buckets += combined / cap
                lines = combined % cap
                return
            }
            if (base >= cap) {
                // 每组自成一桶（首组先关掉残留行）
                total += count * base + barOnes(start, count)
                if (lines > 0L) {
                    buckets++
                    if (lines > maxLines) maxLines = lines
                }
                buckets += count
                val biggest = base +
                    if (barOnes(start, count) > 0L) 1L else 0L
                if (biggest > maxLines) maxLines = biggest
                lines = 0L
                return
            }
            // 一般段：短段直走，长段状态（相位,残留行）
            // 循环快进，步数与时长无关
            val seen = if (count > 200_000L) {
                HashMap<Long, LongArray>()
            } else {
                null
            }
            var done = 0L
            while (done < count) {
                val remaining = count - done
                if (seen != null && remaining > 40L) {
                    val key = (start + done) % 20L *
                        (cap + 1L) + lines
                    val prev = seen[key]
                    if (prev != null) {
                        val cycle = done - prev[0]
                        if (cycle > 0L) {
                            val cycles = remaining / cycle
                            if (cycles > 0L) {
                                buckets +=
                                    (buckets - prev[1]) * cycles
                                total +=
                                    (total - prev[2]) * cycles
                                done += cycle * cycles
                                seen.clear()
                                continue
                            }
                        }
                    } else {
                        seen[key] =
                            longArrayOf(done, buckets, total)
                    }
                }
                val tick = start + done
                process(base + if (tick % 20L == 0L) 1L else 0L)
                done++
            }
        }
        // 末 tick（t=duration）：活动栏在 %20==0 时本有
        // 一行，否则补一行，两者都恰好 +1
        fun processFinalTick(notePart: Long) {
            process(notePart + 1L)
        }
        if (tickCounts.isEmpty()) {
            // 有效时长与生成摊开口径一致：每 tick 至多
            // 24 音顺延摊开，密集曲实际跨度至少
            // ceil(notes/24) tick；只按原时长均匀摊会
            // 把单 tick 组估到上万行、文件数严重低估。
            val span = maxOf(
                duration + 1L,
                (notes + 23L) / 24L,
            )
            val effDuration = span - 1L
            val base = notes / span
            val rest = notes % span
            // [0,effDuration) 两段：前 rest 个 tick 多 1 音
            processPeriodic(
                0L, minOf(rest, effDuration), base + 1L,
            )
            if (effDuration > rest) {
                processPeriodic(
                    rest, effDuration - rest, base,
                )
            }
            processFinalTick(
                base + if (effDuration < rest) 1L else 0L,
            )
            // 结束活动栏+关开关两行（安卓实际多一行）
            process(2L)
        } else {
            val size = tickCounts.size.toLong()
            var tick = 0L
            val upto = minOf(size, duration)
            while (tick < upto) {
                process(
                    tickCounts[tick.toInt()]
                        .coerceAtLeast(0).toLong() +
                        if (tick % 20L == 0L) 1L else 0L,
                )
                tick++
            }
            if (duration > size) {
                processPeriodic(size, duration - size, 0L)
            }
            processFinalTick(
                if (duration < size) {
                    tickCounts[duration.toInt()]
                        .coerceAtLeast(0).toLong()
                } else {
                    0L
                },
            )
            process(
                2L + if (duration + 1L < size) {
                    tickCounts[(duration + 1L).toInt()]
                        .coerceAtLeast(0).toLong()
                } else {
                    0L
                },
            )
            var restTick = duration + 2L
            while (restTick < size) {
                process(
                    tickCounts[restTick.toInt()]
                        .coerceAtLeast(0).toLong(),
                )
                restTick++
            }
        }
        if (lines > 0L || buckets == 0L) {
            buckets++
            if (lines > maxLines) maxLines = lines
        }
        // 警告优先级：超硬上限（单文件超 cap）最前，
        // 其次档位偏粗/偏细、文件偏多。
        val warning = when {
            maxLines > cap ->
                "单 tick 音符过量，单文件超上限，" +
                    "已按整 tick 入桶不丢音。"
            cap >= 6000L ->
                (if (cap >= 9000L) "极粗档" else "") +
                    "每桶 $cap 行偏大：文件更少，但每 tick " +
                    "要逐行求值整桶，网易可能卡；" +
                    "可点自动建议按这首歌的复杂度取档。"
            cap <= 50L ->
                "极细档每桶 $cap 行：约 ${buckets + 6L} " +
                    "个文件，播放每 tick 最轻，但第一次" +
                    "进游戏加载明显变慢；可点自动建议" +
                    "按这首歌的复杂度取档。"
            buckets + 6L > 200L ->
                "约 ${buckets + 6L} 个文件偏多：" +
                    "第一次进游戏加载会变慢；" +
                    "可调大每桶行数减少文件。"
            else -> null
        }
        fun clampInt(value: Long): Int =
            value.coerceIn(0L, Int.MAX_VALUE.toLong()).toInt()
        return SplitEstimate(
            clampInt(buckets),
            clampInt(buckets + 6L),
            clampInt(total),
            clampInt(maxLines),
            warning,
        )
    }

    fun makeExportFiles(
        result: ScanResult,
        outputName: String,
        syntax: CommandSyntax = CommandSyntax.NETEASE,
        displayName: String? = null,
        customCommandName: String? = null,
        bucketLineCap: Int = RECOMMENDED_BUCKET_LINE_CAP,
    ): List<ExportFile> = makeExportFilesWithReceipt(
        result, outputName, syntax, displayName,
        customCommandName, bucketLineCap,
    ).first

    /** 内容签名：语法+时长+逐音，函数名哈希同源。 */
    private fun songSignature(
        syntax: CommandSyntax, totalTicks: Int,
        notes: List<ScheduledNote>,
    ): String = buildString {
        append(syntaxLabel(syntax))
        append("|").append(totalTicks).append("|")
        for (note in notes) {
            append(note.tick).append("|")
                .append(note.sound).append("|")
                .append(fmtNum(note.volume)).append("|")
                .append(
                    fmtPitchNum(sanitizedPitch(note.pitch)),
                ).append(";")
        }
    }

    private fun requireNotReservedName(
        sanitized: String, title: String,
    ) {
        require(
            sanitized != "batch" &&
                !BATCH_BASE_RE.matches(sanitized),
        ) {
            "《$title》指令名 $sanitized 是批量合并" +
                "保留名，改曲名或自定义指令名再生成。"
        }
    }

    /**
     * 预览实际函数名（净化名+内容哈希，与
     * makeExportFilesWithReceipt 同口径，只跑
     * 调度不打包）：界面播放指令以它为准，
     * 不拿净化名冒充实际名。
     */
    fun previewBase(
        result: ScanResult,
        outputName: String,
        syntax: CommandSyntax = CommandSyntax.NETEASE,
        customCommandName: String? = null,
    ): String {
        customCommandName?.let {
            require(customCommandNameError(it) == null) {
                customCommandNameError(it)!!
            }
            return it
        }
        val sanitized = sanitizeOutputName(
            outputName, "playsound",
        )
        requireNotReservedName(sanitized, outputName)
        val notes = scheduleNotes(result).notes
        if (notes.isEmpty()) return sanitized
        val totalTicks = maxOf(
            1, notes.maxOf { it.tick }, result.durationTicks,
        )
        return contentBase(
            sanitized,
            songSignature(syntax, totalTicks, notes),
        )
    }

    /** 一首歌生成核心：调度+命名+警告，单包/合并共用。 */
    private data class PreparedSongCore(
        val base: String,
        val sanitized: String,
        val title: String,
        val notes: List<ScheduledNote>,
        val totalTicks: Int,
        val warnings: List<String>,
        val droppedZeroVolume: Int,
        val pitchFolded: Int,
        val result: ScanResult,
    )

    private fun prepareSongCore(
        result: ScanResult,
        outputName: String,
        syntax: CommandSyntax,
        displayName: String?,
        customCommandName: String?,
    ): PreparedSongCore {
        customCommandName?.let {
            require(customCommandNameError(it) == null) {
                customCommandNameError(it)!!
            }
        }
        val sanitized = customCommandName
            ?: sanitizeOutputName(outputName, "playsound")
        requireNotReservedName(
            sanitized, displayName ?: outputName,
        )
        // 压扁拦截（同 iOS）：无时钟节拍生成只会
        // 把整曲压成几秒齐响，拒绝并指明正路。
        require(result.flattenedIncludedCount == 0) {
            "已拒绝生成：存档里 " +
                "${result.flattenedIncludedCount} 段序列" +
                "没识别到音乐时钟、链延迟全为 0，节拍" +
                "被压扁，生成只会把整曲压成几秒齐响。" +
                "这不是工坊选曲的音符；要注入选的歌，" +
                "请用工坊选曲注入；要转存档已有音乐，" +
                "请换带时钟分数的存档。"
        }
        val schedule = scheduleNotes(result)
        val notes = schedule.notes
        require(notes.isNotEmpty()) {
            "没有可生成的 playsound 音符"
        }
        // 时长取 max(摊开后最后音, 原曲时长) 不截尾
        val spreadEnd = notes.maxOf { it.tick }
        require(result.durationTicks <= 1_000_000) {
            "原曲时长 ${result.durationTicks} tick 超过" +
                "函数行为包上限 1000000 tick，已拒绝生成。"
        }
        val totalTicks = maxOf(
            1, spreadEnd, result.durationTicks,
        )
        // 实际函数名带内容短哈希（同名跨包不并存）
        val base = customCommandName ?: contentBase(
            sanitized,
            songSignature(syntax, totalTicks, notes),
        )
        val title = listOfNotNull(
            result.detectedTitle, displayName, result.title,
        ).firstOrNull { it.isNotBlank() }
            ?.let { displayTitle(it) }
            ?.ifBlank { null } ?: base
        val generationWarnings = mutableListOf<String>()
        if (schedule.mergedNotes > 0) {
            generationWarnings.add(
                "同 tick 同音合并 ${schedule.mergedNotes} " +
                    "音（只播一份不叠音）。",
            )
        }
        spreadWarning(
            schedule.spreadMoved, schedule.spreadMaxShift,
            notes.size, spreadEnd,
            result.events.maxOfOrNull { it.tick } ?: 0,
        )?.let { generationWarnings.add(it) }
        if (result.durationTicks > spreadEnd) {
            generationWarnings.add(
                "原曲时长 ${result.durationTicks} tick " +
                    "长于最后音 $spreadEnd tick，尾部" +
                    "静默保留不截尾。",
            )
        }
        val droppedZeroVolume = result.droppedZeroVolume +
            schedule.droppedZeroVolume
        if (schedule.droppedZeroVolume > 0) {
            generationWarnings.add(
                "生成时丢弃音量归零 " +
                    "${schedule.droppedZeroVolume} 音（不发声）。",
            )
        }
        if (schedule.pitchFolded > 0) {
            generationWarnings.add(
                "${schedule.pitchFolded} 音音高超出基岩域 " +
                    "256，已钳到 256。",
            )
        }
        return PreparedSongCore(
            base = base,
            sanitized = sanitized,
            title = title,
            notes = notes,
            totalTicks = totalTicks,
            warnings = result.warnings + generationWarnings,
            droppedZeroVolume = droppedZeroVolume,
            pitchFolded = schedule.pitchFolded,
            result = result,
        )
    }

    private data class BuiltSongFiles(
        val startText: String,
        val stopText: String,
        val bucketTexts: List<String>,
        val bucketRanges: List<Pair<Int, Int>>,
        val segmentLines: List<String>,
    )

    /**
     * 一首歌的 start/stop/桶/调度段。目标名由调用方
     * 给：单包按本首 base 派生，合并包全批共享
     * 一套 clock/playing/seen/mirror，靠 owner 区分。
     */
    private fun buildSongFiles(
        core: PreparedSongCore,
        syntax: CommandSyntax,
        clock: String, playing: String, seen: String,
        mirror: String, bucketCap: Int,
        seenReset: Boolean, stopSeenValue: Int,
    ): BuiltSongFiles {
        val base = core.base
        val title = core.title
        val notes = core.notes
        val totalTicks = core.totalTicks
        val endTick = totalTicks + 1
        val owner = ownerId(base)
        val startText = startLines(
            base, title, notes.size, totalTicks, syntax,
            clock, playing, seen, mirror, owner,
        ).joinToString("\n") + "\n"
        val stopText = stopLines(
            base, title, playing, seen, stopSeenValue,
        ).joinToString("\n") + "\n"
        // 动态分桶：每桶最多 bucketCap 行（音符+
        // 活动栏），同 tick 不切。基岩/网易
        // functionCommandLimit 上限 10000 含子函数，
        // 整曲单文件 >10000 音截断丢音且每 tick
        // 全量求值必卡；分桶远低于上限。
        data class Bucket(
            val lo: Int, val hi: Int,
            val lines: List<String>,
        )
        val timeline = mutableListOf<Triple<Int, Int, String>>()
        var barTick = 0
        while (barTick <= totalTicks) {
            val pct = (barTick.toLong() * 100 / totalTicks)
                .toInt().coerceIn(0, 100)
            timeline += Triple(barTick, -2, actionbarLine(
                syntax, clock, playing, owner, barTick,
                title, pct, totalTicks - barTick,
                totalTicks, ended = false))
            barTick += 20
        }
        if (totalTicks % 20 != 0) {
            timeline += Triple(totalTicks, -1, actionbarLine(
                syntax, clock, playing, owner, totalTicks,
                title, 100, 0, totalTicks, ended = false))
        }
        timeline += Triple(endTick, Int.MAX_VALUE,
            actionbarLine(syntax, clock, playing, owner,
                endTick, title, 100, 0, totalTicks,
                ended = true))
        timeline += Triple(endTick, Int.MAX_VALUE - 1,
            executeWrap(syntax,
                bucketSelector(syntax, clock, playing,
                    owner, endTick),
                atEyeHeight = false,
                command = "scoreboard players " +
                    "set @s $playing 0"))
        for ((order, note) in notes.withIndex()) {
            timeline += Triple(note.tick, order, executeWrap(
                syntax,
                bucketSelector(syntax, clock, playing,
                    owner, note.tick),
                atEyeHeight = true,
                sourceHeight = sourceHeight(note.volume),
                command = "playsound ${note.sound} " +
                    "@s ~ ~ ~ ${fmtNum(note.volume)} " +
                    "${fmtPitchNum(sanitizedPitch(note.pitch))} " +
                    fmtNum(note.volume)))
        }
        timeline.sortWith(compareBy({ it.first }, { it.second }))
        val buckets = mutableListOf<Bucket>()
        var index = 0
        while (index < timeline.size) {
            val lo = buckets.lastOrNull()?.let { it.hi + 1 } ?: 0
            val lines = mutableListOf<String>()
            var hi = lo
            while (index < timeline.size) {
                val tick = timeline[index].first
                var j = index
                while (j < timeline.size &&
                    timeline[j].first == tick) j++
                if (lines.isNotEmpty() &&
                    lines.size + (j - index) > bucketCap) break
                for (k in index until j) lines += timeline[k].third
                hi = tick
                index = j
                if (lines.size >= bucketCap) break
            }
            if (index >= timeline.size) hi = endTick
            buckets += Bucket(lo, hi, lines)
        }
        if (buckets.isEmpty()) {
            buckets += Bucket(0, endTick, emptyList())
        }
        val bucketTexts = buckets.mapIndexed { b, bucket ->
            (listOf(
                "# ${commentSafe(base)} 桶 $b" +
                    "（tick ${bucket.lo}..${bucket.hi}）",
            ) + bucket.lines).joinToString("\n") + "\n"
        }
        val ranges = buckets.map { it.lo to it.hi }
        return BuiltSongFiles(
            startText = startText,
            stopText = stopText,
            bucketTexts = bucketTexts,
            bucketRanges = ranges,
            segmentLines = schedSegmentLines(
                base, syntax, clock, playing, seen, mirror,
                owner, totalTicks, ranges, seenReset,
            ),
        )
    }

    private fun generationReceipt(
        core: PreparedSongCore,
        bucketCount: Int,
        syntax: CommandSyntax,
        packUuid: String,
        packVersion: List<Int>,
        contentHash: String,
    ): GenerationReceipt = GenerationReceipt(
        base = core.base,
        title = core.title,
        noteCount = core.notes.size,
        bucketCount = bucketCount,
        totalTicks = core.totalTicks,
        syntax = syntax,
        warnings = core.warnings,
        droppedZeroVolume = core.droppedZeroVolume,
        pitchFolded = core.pitchFolded,
        discardedSequences = core.result.discardedSequences,
        discardedNotes = core.result.discardedNotes,
        nearDuplicateSequences =
            core.result.nearDuplicateSequences,
        packUuid = packUuid,
        packVersion = packVersion,
        contentHash = contentHash,
    )

    /**
     * 生成行为包 .mcpack + 节拍表 + 启动函数副本。
     * 语法按所选贯通全部 execute 行：网易旧语法
     * execute @s[scores={…}] ~ ~1.62 ~ …，国际版
     * execute as @a[scores={…}] at @s positioned
     * ~ ~1.62 ~ run …。start 先清理其它歌（stopsound
     * @a + 共享 owner 改写），stop 只停执行者并记
     * seen 防 tick 拉回；tick 中途加入同步、镜像
     * 推进、全员时钟差值同步到镜像、分桶 dispatch。
     * 活动栏曲名优先级：存档识别名 > 工坊名
     * （displayName/result.title）> 函数名。
     */
    fun makeExportFilesWithReceipt(
        result: ScanResult,
        outputName: String,
        syntax: CommandSyntax = CommandSyntax.NETEASE,
        displayName: String? = null,
        customCommandName: String? = null,
        bucketLineCap: Int = RECOMMENDED_BUCKET_LINE_CAP,
    ): Pair<List<ExportFile>, GenerationReceipt> {
        val bucketCap = bucketLineCap.coerceIn(10, 9000)
        val core = prepareSongCore(
            result, outputName, syntax, displayName,
            customCommandName,
        )
        val base = core.base
        val hash = shortHash(base)
        val clock = "mcw_$hash"
        val playing = "${clock}p"
        val seen = "${clock}s"
        val mirror = "#mcw$hash"
        val built = buildSongFiles(
            core, syntax, clock, playing, seen, mirror,
            bucketCap, seenReset = false, stopSeenValue = 1,
        )
        val bucketCount = built.bucketTexts.size
        val schedText = (listOf(
            "# ${commentSafe(base)} 每 tick 调度" +
                "（${syntaxLabel(syntax)}，tick.json 注册，勿手动运行）",
        ) + schedHeadLines(clock, playing, seen) +
            built.segmentLines).joinToString("\n") + "\n"
        // 常驻 tick：四行目标初始化 + 单行门控
        // dispatch，没播时不全量求值上百行调度。
        val gate = "@a[scores={$playing=1," +
            "$OWNER_OBJECTIVE=${ownerId(base)}},c=1]"
        val tickText = (listOf(
            "# ${commentSafe(base)} 每 tick 门控" +
                "（${syntaxLabel(syntax)}，tick.json 注册，勿手动运行）",
        ) + objectiveLines(clock, playing, seen) + listOf(
            executeWrap(
                syntax, gate, atEyeHeight = false,
                command = "function ${base}_sched",
            ),
        )).joinToString("\n") + "\n"
        val functionEntries = mutableListOf(
            "functions/$base.mcfunction" to
                built.startText.toByteArray(Charsets.UTF_8),
            "functions/${base}_tick.mcfunction" to
                tickText.toByteArray(Charsets.UTF_8),
            "functions/${base}_sched.mcfunction" to
                schedText.toByteArray(Charsets.UTF_8),
            "functions/${base}_stop.mcfunction" to
                built.stopText.toByteArray(Charsets.UTF_8),
        )
        for ((b, text) in built.bucketTexts.withIndex()) {
            functionEntries.add(
                "functions/${base}_b$b.mcfunction" to
                    text.toByteArray(Charsets.UTF_8),
            )
        }
        functionEntries.add(
            "functions/tick.json" to
                "{\"values\":[\"${base}_tick\"]}\n"
                    .toByteArray(Charsets.UTF_8),
        )
        val (contentHash, uuids, packVersion) =
            packIdentity(base, functionEntries)
        val manifest = manifestText(
            name = "MC音乐工坊 · ${core.title}",
            description = "函数播放：/function $base" +
                "（${syntaxLabel(syntax)}，${core.notes.size} 音，" +
                "去重 ${result.discardedSequences} " +
                "序列，音量归零丢弃 " +
                "${core.droppedZeroVolume}）",
            uuids = uuids,
            version = packVersion,
        )
        val packBytes = packZipBytes(manifest, functionEntries)
        verifyFunctionPack(
            packBytes, base, core.notes.size, bucketCount,
            syntax, uuids.first, packVersion,
        )
        val scheduledResult = result.copy(
            events = core.notes.mapIndexed { i, note ->
                Event(
                    sequence = i + 1, tick = note.tick,
                    command = canonicalPlaysound(
                        note.sound, note.volume, note.pitch,
                    ),
                    sound = note.sound, volume = note.volume,
                    pitch = note.pitch,
                    x = 0, y = 0, z = 0, mode = 2,
                    tickDelay = 0,
                )
            },
            playsoundCount = core.notes.size,
            durationTicks = core.totalTicks,
            title = core.title,
            warnings = core.warnings,
            droppedZeroVolume = core.droppedZeroVolume,
        )
        val json = beatTableJson(
            scheduledResult, base, syntax, uuids.first,
            packVersion, contentHash,
        )
        val receipt = generationReceipt(
            core, bucketCount, syntax, uuids.first,
            packVersion, contentHash,
        )
        return listOf(
            ExportFile("$base.mcpack", packBytes),
            ExportFile(
                "$base-节拍表.json",
                json.toByteArray(Charsets.UTF_8),
            ),
            ExportFile(
                "$base.mcfunction",
                built.startText.toByteArray(Charsets.UTF_8),
            ),
        ) to receipt
    }

    /**
     * 批量合并单包：一份 manifest、一份 tick.json、
     * 共享 tick/sched 与一套记分板目标，每首只留
     * start/stop/桶，靠 mcw_owner 区分当前歌曲。
     * 选曲顺序即包内段顺序，batchBase 由顺序
     * bases+语法+每桶上限派生。
     */
    fun makeMergedExportFilesWithReceipt(
        inputs: List<BatchSongInput>,
        syntax: CommandSyntax = CommandSyntax.NETEASE,
        bucketLineCap: Int = RECOMMENDED_BUCKET_LINE_CAP,
    ): Pair<List<ExportFile>, MergedGenerationReceipt> {
        require(inputs.size >= 2) {
            "批量合并至少需要 2 首歌"
        }
        val bucketCap = bucketLineCap.coerceIn(10, 9000)
        val cores = inputs.map { input ->
            prepareSongCore(
                input.result, input.outputName, syntax,
                input.displayName, input.customCommandName,
            )
        }
        batchBaseError(
            cores.map { it.base }, cores.map { it.title },
        )?.let { throw IllegalArgumentException(it) }
        val batchBase = batchBaseFor(
            cores.map { it.base }, syntax, bucketCap,
        )
        val hash = shortHash(batchBase)
        val clock = "mcw_$hash"
        val playing = "${clock}p"
        val seen = "${clock}s"
        val mirror = "#mcw$hash"
        val builtSongs = cores.map { core ->
            buildSongFiles(
                core, syntax, clock, playing, seen, mirror,
                bucketCap, seenReset = true,
                stopSeenValue = ownerId(core.base),
            )
        }
        val totalNotes = cores.sumOf { it.notes.size }
        val totalBuckets = builtSongs.sumOf {
            it.bucketTexts.size
        }
        // 共享 tick：单门 playing=1 进共享 sched，
        // 没播时不扫全批段。
        val tickText = (listOf(
            "# ${commentSafe(batchBase)} 共享每 tick 门控" +
                "（${syntaxLabel(syntax)}，tick.json 注册，勿手动运行）",
        ) + objectiveLines(clock, playing, seen) + listOf(
            executeWrap(
                syntax, "@a[scores={$playing=1},c=1]",
                atEyeHeight = false,
                command = "function ${batchBase}_sched",
            ),
        )).joinToString("\n") + "\n"
        val schedText = (listOf(
            "# ${commentSafe(batchBase)} 共享调度" +
                "（${cores.size} 首，${syntaxLabel(syntax)}，" +
                "tick.json 注册，勿手动运行）",
        ) + schedHeadLines(clock, playing, seen) +
            builtSongs.flatMap { it.segmentLines })
            .joinToString("\n") + "\n"
        val functionEntries = mutableListOf(
            "functions/${batchBase}_tick.mcfunction" to
                tickText.toByteArray(Charsets.UTF_8),
            "functions/${batchBase}_sched.mcfunction" to
                schedText.toByteArray(Charsets.UTF_8),
        )
        for ((core, built) in cores.zip(builtSongs)) {
            functionEntries.add(
                "functions/${core.base}.mcfunction" to
                    built.startText.toByteArray(Charsets.UTF_8),
            )
            functionEntries.add(
                "functions/${core.base}_stop.mcfunction" to
                    built.stopText.toByteArray(Charsets.UTF_8),
            )
            for ((b, text) in built.bucketTexts.withIndex()) {
                functionEntries.add(
                    "functions/${core.base}_b$b.mcfunction" to
                        text.toByteArray(Charsets.UTF_8),
                )
            }
        }
        functionEntries.add(
            "functions/tick.json" to
                "{\"values\":[\"${batchBase}_tick\"]}\n"
                    .toByteArray(Charsets.UTF_8),
        )
        val (contentHash, uuids, packVersion) = packIdentity(
            batchBase, functionEntries,
            seedWithContentHash = true,
        )
        val commands = cores.joinToString("、") {
            "/function ${it.base}"
        }
        val manifest = manifestText(
            name = "MC音乐工坊 · ${cores.size}首批量函数",
            description = "批量函数播放：$commands" +
                "（${syntaxLabel(syntax)}，$totalNotes 音，" +
                "$totalBuckets 桶，共享调度 $batchBase）",
            uuids = uuids,
            version = packVersion,
        )
        val packBytes = packZipBytes(manifest, functionEntries)
        val receipts = cores.zip(builtSongs).map {
                (core, built) ->
            generationReceipt(
                core, built.bucketTexts.size, syntax,
                uuids.first, packVersion, contentHash,
            )
        }
        verifyMergedFunctionPack(
            packBytes, batchBase, receipts, syntax,
            uuids.first, packVersion,
        )
        return listOf(
            ExportFile("$batchBase.mcpack", packBytes),
        ) to MergedGenerationReceipt(
            batchBase = batchBase,
            songs = receipts,
            totalNotes = totalNotes,
            totalBuckets = totalBuckets,
            syntax = syntax,
            packUuid = uuids.first,
            packVersion = packVersion,
            contentHash = contentHash,
        )
    }

    /** manifest 通用校验：UUID/版本/min_engine。 */
    private fun verifyManifestCommon(
        manifest: String,
        expectedUuid: String?,
        expectedVersion: List<Int>?,
    ) {
        require(manifest.contains("\"format_version\": 2")) {
            "行为包自检失败：manifest format_version 不是 2"
        }
        require(
            manifest.contains(
                "\"min_engine_version\": [1, 16, 0]",
            ),
        ) {
            "行为包自检失败：manifest min_engine_version " +
                "不是 [1,16,0]"
        }
        if (expectedUuid != null) {
            require(manifest.contains(expectedUuid)) {
                "行为包自检失败：manifest UUID 不一致"
            }
        }
        if (expectedVersion != null) {
            val versionText =
                expectedVersion.joinToString(", ")
            require(
                manifest.split("\"version\": [$versionText]")
                    .size - 1 >= 2,
            ) {
                "行为包自检失败：manifest header/module " +
                    "版本不一致"
            }
        }
    }

    /**
     * 桶内逐行真解析：每音 @s 单份、声源在该玩家
     * 位置（包装抬头顶上方）、pitch 在 (0,256]
     * 基岩域、minvol=vol、开关/owner 门控。
     * 返回音数与每 tick 音数。
     */
    private fun verifyBucketText(
        bucket: String, bucketIndex: Int,
        clock: String, playing: String, owner: Int,
        syntax: CommandSyntax,
    ): Pair<Int, Map<Int, Int>> {
        require(bucket.lines().count {
            it.isNotBlank() && !it.startsWith("#")
        } <= 9000) {
            "行为包自检失败：桶 $bucketIndex 超过 9000 硬上限"
        }
        require(!bucket.contains(",p=1]")) {
            "行为包自检失败：活动栏目标名写死 p 字面量"
        }
        var noteLines = 0
        val perTick = mutableMapOf<Int, Int>()
        for (line in bucket.lines()) {
            if (!line.contains(" playsound ")) continue
            noteLines++
            require(
                !PLAYSOUND_ALL_RE.containsMatchIn(line),
            ) {
                "行为包自检失败：桶内 playsound @a 嵌套"
            }
            require(
                line.contains("$playing=1") &&
                    line.contains("$OWNER_OBJECTIVE=$owner"),
            ) {
                "行为包自检失败：桶内音符未按" +
                    "开关/owner 门控"
            }
            val tokens = line.split(" ")
            val at = tokens.indexOf("playsound")
            require(at >= 0 && tokens.size - at == 9) {
                "行为包自检失败：playsound 参数不全"
            }
            require(
                tokens[at + 2] == "@s" &&
                    tokens.subList(at + 3, at + 6) ==
                    listOf("~", "~", "~"),
            ) {
                "行为包自检失败：playsound 不是" +
                    "@s 单份玩家位置"
            }
            val vol = tokens[at + 6].toDoubleOrNull()
            val pitch = tokens[at + 7].toDoubleOrNull()
            val minvol = tokens[at + 8].toDoubleOrNull()
            require(vol != null && vol > 0.0 && vol <= 1.0) {
                "行为包自检失败：音量不在 (0,1]"
            }
            require(
                pitch != null && pitch > 0.0 &&
                    pitch <= 256.0,
            ) {
                "行为包自检失败：音高不在 (0,256]"
            }
            require(
                minvol != null &&
                    abs(vol!! - minvol) < 1e-6,
            ) { "行为包自检失败：minvol != vol" }
            val tick = Regex(
                Regex.escape(clock) + "=(\\d+)",
            ).find(line)?.groupValues?.get(1)?.toIntOrNull()
            require(tick != null) {
                "行为包自检失败：playsound 行缺 tick"
            }
            perTick[tick!!] = (perTick[tick] ?: 0) + 1
            val expectedPrefix = executeWrap(
                syntax,
                bucketSelector(
                    syntax, clock, playing, owner, tick,
                ),
                atEyeHeight = true,
                command = "playsound ",
                sourceHeight = sourceHeight(vol),
            )
            require(line.startsWith(expectedPrefix)) {
                "行为包自检失败：playsound 包装不是" +
                    "每玩家位置形态"
            }
            if (syntax == CommandSyntax.INTERNATIONAL) {
                require(
                    line.startsWith("execute as @a[scores={") &&
                        line.contains("at @s positioned ~ ~") &&
                        line.contains(" ~ run playsound"),
                ) {
                    "行为包自检失败：国际语法行不对"
                }
            } else {
                require(
                    line.startsWith("execute @s[scores={"),
                ) {
                    "行为包自检失败：网易语法行不对"
                }
            }
        }
        return noteLines to perTick
    }

    /** 全包语法扫描：execute 形态、函数引用、目标白名单。 */
    private fun verifyPackSyntax(
        inner: Map<String, ByteArray>,
        syntax: CommandSyntax,
        allowedStems: Set<String>,
        allowedObjectives: Set<String>,
    ) {
        val functionRe = Regex("(?:^| )function ([a-z0-9_-]+)")
        val objectiveRe = Regex(
            "^scoreboard objectives add (\\S+) dummy$",
        )
        for ((name, bytes) in inner) {
            if (!name.endsWith(".mcfunction")) continue
            for (line in bytes.toString(Charsets.UTF_8)
                .lines()) {
                if (line.isBlank() || line.startsWith("#")) {
                    continue
                }
                require(!line.contains(",p=1]")) {
                    "行为包自检失败：$name 活动栏目标名" +
                        "写死 p 字面量"
                }
                require(
                    !PLAYSOUND_ALL_RE.containsMatchIn(line),
                ) {
                    "行为包自检失败：$name playsound @a 嵌套"
                }
                when (syntax) {
                    CommandSyntax.NETEASE -> require(
                        !line.startsWith("execute as ") &&
                            !line.contains(" run "),
                    ) {
                        "行为包自检失败：$name 混入国际语法"
                    }
                    CommandSyntax.INTERNATIONAL -> require(
                        !Regex("^execute @").containsMatchIn(
                            line,
                        ),
                    ) {
                        "行为包自检失败：$name 混入网易语法"
                    }
                }
                val head = line.substringBefore(' ')
                require(
                    head in setOf(
                        "gamerule", "scoreboard", "stopsound",
                        "titleraw", "execute",
                    ),
                ) {
                    "行为包自检失败：$name 未知命令 $head"
                }
                for (match in functionRe.findAll(line)) {
                    require(
                        match.groupValues[1] in allowedStems,
                    ) {
                        "行为包自检失败：$name 引用包外函数 " +
                            match.groupValues[1]
                    }
                }
                objectiveRe.find(line)?.let { match ->
                    require(
                        match.groupValues[1] in
                            allowedObjectives,
                    ) {
                        "行为包自检失败：$name 建了白名单外" +
                            "目标 ${match.groupValues[1]}"
                    }
                }
            }
        }
    }

    /** start 关键行按序校验（单包/合并每首同口径）。 */
    private fun verifyStartText(
        startText: String, base: String,
        clock: String, playing: String, seen: String,
        mirror: String, owner: Int,
    ) {
        val body = startText.lines().filter {
            it.isNotBlank() && !it.startsWith("#")
        }
        val expected = listOf(
            "gamerule commandblockoutput false",
            "gamerule sendcommandfeedback false",
            "gamerule maxcommandchainlength 1000000",
            "gamerule functioncommandlimit 1000000",
        ) + objectiveLines(clock, playing, seen) + listOf(
            "stopsound @a",
            "scoreboard players set $mirror $clock -1",
            "scoreboard players set $mirror $playing 1",
            "scoreboard players set @a $clock -1",
            "scoreboard players set @a $playing 1",
            "scoreboard players set @a $seen 0",
            "scoreboard players set @a " +
                "$OWNER_OBJECTIVE $owner",
        )
        require(
            body.size == expected.size + 1 &&
                body.dropLast(1) == expected &&
                body.last().startsWith(
                    "titleraw @a actionbar ",
                ) &&
                body.last().contains(
                    "/function ${base}_stop",
                ),
        ) {
            "行为包自检失败：start 行序/清理/owner 不对"
        }
    }

    /** 从调度段 dispatch 行解析桶范围并验连续覆盖。 */
    private fun verifyDispatchRanges(
        segment: List<String>, base: String,
        clock: String, expectedBuckets: Int,
        durationTicks: Int,
    ): List<Pair<Int, Int>> {
        val rangeRe = Regex(
            Regex.escape(clock) + "=(\\d+)\\.\\.(\\d+)",
        )
        val ranges = mutableListOf<Pair<Int, Int>>()
        for (line in segment) {
            if (!line.contains(" function ${base}_b")) {
                continue
            }
            val match = rangeRe.find(line)
            require(match != null) {
                "导出自检没过：调度范围读不出来" +
                    "（内部错误，请重试或换个函数名）"
            }
            ranges += match!!.groupValues[1].toInt() to
                match.groupValues[2].toInt()
        }
        require(ranges.size == expectedBuckets) {
            "导出自检没过：调度桶数不对（内部错误）"
        }
        var expectLo = 0
        for ((lo, hi) in ranges) {
            require(lo == expectLo && hi >= lo) {
                "导出自检没过：调度范围不连续（内部错误）"
            }
            expectLo = hi + 1
        }
        require(expectLo == durationTicks + 2) {
            "导出自检没过：末桶未盖住结束 tick " +
                "${durationTicks + 1}（内部错误）"
        }
        return ranges
    }

    /**
     * 行为包回读自检：函数名合法、文件白名单、
     * manifest/tick.json 精确、启动/停止/tick/sched
     * 行序、桶内音数与每 tick 密度、全包语法扫描。
     */
    fun verifyFunctionPack(
        packBytes: ByteArray,
        base: String,
        expectedNotes: Int,
        expectedBuckets: Int,
        syntax: CommandSyntax = CommandSyntax.NETEASE,
        expectedUuid: String? = null,
        expectedVersion: List<Int>? = null,
    ) {
        require(base.matches(FUNCTION_NAME_RE)) {
            "函数名不合法：$base"
        }
        val inner = readZipEntries(packBytes)
        fun text(name: String): String =
            inner[name]?.toString(Charsets.UTF_8)
                ?: throw IllegalStateException(
                    "行为包自检失败：缺 $name",
                )
        val expectedFiles = mutableSetOf(
            "manifest.json", "functions/tick.json",
            "functions/$base.mcfunction",
            "functions/${base}_tick.mcfunction",
            "functions/${base}_sched.mcfunction",
            "functions/${base}_stop.mcfunction",
        )
        for (b in 0 until expectedBuckets) {
            expectedFiles += "functions/${base}_b$b.mcfunction"
        }
        require(inner.keys == expectedFiles) {
            "行为包自检失败：文件集与白名单不一致 " +
                "多=${inner.keys - expectedFiles} " +
                "缺=${expectedFiles - inner.keys}"
        }
        verifyManifestCommon(
            text("manifest.json"), expectedUuid,
            expectedVersion,
        )
        require(
            text("functions/tick.json") ==
                "{\"values\":[\"${base}_tick\"]}\n",
        ) {
            "行为包自检失败：tick.json 不是恰注册 ${base}_tick"
        }
        val hash = shortHash(base)
        val clock = "mcw_$hash"
        val playing = "${clock}p"
        val seen = "${clock}s"
        val mirror = "#mcw$hash"
        val owner = ownerId(base)
        verifyStartText(
            text("functions/$base.mcfunction"), base,
            clock, playing, seen, mirror, owner,
        )
        val stopBody = text(
            "functions/${base}_stop.mcfunction",
        ).lines().filter {
            it.isNotBlank() && !it.startsWith("#")
        }
        require(
            stopBody.size == 5 &&
                stopBody[0] ==
                "scoreboard players set @s $playing 0" &&
                stopBody[1] ==
                "scoreboard players set @s $seen 1" &&
                stopBody[2] ==
                "scoreboard players set @s " +
                "$OWNER_OBJECTIVE 0" &&
                stopBody[3] == "stopsound @s" &&
                stopBody[4].startsWith(
                    "titleraw @s actionbar ",
                ) && stopBody[4].contains("已停止"),
        ) { "行为包自检失败：stop 不是只停执行者五行" }
        val tickBody = text(
            "functions/${base}_tick.mcfunction",
        ).lines().filter {
            it.isNotBlank() && !it.startsWith("#")
        }
        val gate = "@a[scores={$playing=1," +
            "$OWNER_OBJECTIVE=$owner},c=1]"
        require(
            tickBody == objectiveLines(clock, playing, seen) +
                listOf(
                    executeWrap(
                        syntax, gate, atEyeHeight = false,
                        command = "function ${base}_sched",
                    ),
                ),
        ) {
            "行为包自检失败：tick 不是四目标+单行门控"
        }
        val schedBody = text(
            "functions/${base}_sched.mcfunction",
        ).lines().filter {
            it.isNotBlank() && !it.startsWith("#")
        }
        val head = schedHeadLines(clock, playing, seen)
        require(schedBody.take(head.size) == head) {
            "行为包自检失败：sched 公共头不对"
        }
        val segment = schedBody.drop(head.size)
        // 时长由末桶范围反推，段其余行逐行比对
        val lastHi = segment.mapNotNull { line ->
            if (line.contains(" function ${base}_b")) {
                Regex(
                    Regex.escape(clock) + "=(\\d+)\\.\\.(\\d+)",
                ).find(line)?.groupValues?.get(2)?.toInt()
            } else {
                null
            }
        }.maxOrNull()
        require(lastHi != null && lastHi >= 1) {
            "导出自检没过：调度缺 dispatch（内部错误）"
        }
        val duration = lastHi!! - 1
        val ranges = verifyDispatchRanges(
            segment, base, clock, expectedBuckets, duration,
        )
        require(
            segment == schedSegmentLines(
                base, syntax, clock, playing, seen, mirror,
                owner, duration, ranges, seenReset = false,
            ),
        ) {
            "行为包自检失败：sched 段行序/门控不对"
        }
        var noteLines = 0
        for (b in 0 until expectedBuckets) {
            val (count, perTick) = verifyBucketText(
                text("functions/${base}_b$b.mcfunction"),
                b, clock, playing, owner, syntax,
            )
            noteLines += count
            require(perTick.values.all { it <= 24 }) {
                "行为包自检失败：桶 $b 单 tick 超 24 音"
            }
        }
        require(noteLines == expectedNotes) {
            "行为包自检失败：音数 $noteLines != $expectedNotes"
        }
        verifyPackSyntax(
            inner, syntax,
            allowedStems = expectedFiles.mapNotNull {
                it.removePrefix("functions/")
                    .removeSuffix(".mcfunction")
                    .takeIf { stem ->
                        it.endsWith(".mcfunction")
                    }
            }.toSet(),
            allowedObjectives = setOf(
                clock, playing, seen, OWNER_OBJECTIVE,
            ),
        )
    }

    /**
     * 合并单包回读自检（不循环单包 verify）：文件
     * 白名单、tick.json 精确单值、manifest 列全部
     * 指令+总音符+语法、共享 tick 精确、每首段
     * 标记/seen-reset/joiner/镜像/dispatch 连续
     * 0..时长+1/end 行、桶逐首音数与每 tick≤24、
     * owner 两两不同、全包语法扫描、无每首
     * tick/sched。
     */
    fun verifyMergedFunctionPack(
        packBytes: ByteArray,
        batchBase: String,
        songs: List<GenerationReceipt>,
        syntax: CommandSyntax = CommandSyntax.NETEASE,
        expectedUuid: String? = null,
        expectedVersion: List<Int>? = null,
    ) {
        require(BATCH_BASE_RE.matches(batchBase)) {
            "合并包基名不合法：$batchBase"
        }
        require(songs.size >= 2) { "合并包至少 2 首" }
        batchBaseError(
            songs.map { it.base }, songs.map { it.title },
        )?.let { throw IllegalStateException(it) }
        val inner = readZipEntries(packBytes)
        fun text(name: String): String =
            inner[name]?.toString(Charsets.UTF_8)
                ?: throw IllegalStateException(
                    "合并包自检失败：缺 $name",
                )
        val expectedFiles = mutableSetOf(
            "manifest.json", "functions/tick.json",
            "functions/${batchBase}_tick.mcfunction",
            "functions/${batchBase}_sched.mcfunction",
        )
        for (song in songs) {
            expectedFiles +=
                "functions/${song.base}.mcfunction"
            expectedFiles +=
                "functions/${song.base}_stop.mcfunction"
            for (b in 0 until song.bucketCount) {
                expectedFiles +=
                    "functions/${song.base}_b$b.mcfunction"
            }
        }
        require(inner.keys == expectedFiles) {
            "合并包自检失败：文件集与白名单不一致 " +
                "多=${inner.keys - expectedFiles} " +
                "缺=${expectedFiles - inner.keys}"
        }
        val manifest = text("manifest.json")
        verifyManifestCommon(
            manifest, expectedUuid, expectedVersion,
        )
        val totalNotes = songs.sumOf { it.noteCount }
        for (song in songs) {
            require(
                manifest.contains("/function ${song.base}"),
            ) {
                "合并包自检失败：manifest 未列 " +
                    "/function ${song.base}"
            }
        }
        require(
            manifest.contains("$totalNotes 音") &&
                manifest.contains(syntaxLabel(syntax)) &&
                manifest.contains(batchBase),
        ) {
            "合并包自检失败：manifest 总音符/语法/共享" +
                "调度名不一致"
        }
        require(
            text("functions/tick.json") ==
                "{\"values\":[\"${batchBase}_tick\"]}\n",
        ) {
            "合并包自检失败：tick.json 不是恰注册 " +
                "${batchBase}_tick"
        }
        val hash = shortHash(batchBase)
        val clock = "mcw_$hash"
        val playing = "${clock}p"
        val seen = "${clock}s"
        val mirror = "#mcw$hash"
        val tickBody = text(
            "functions/${batchBase}_tick.mcfunction",
        ).lines().filter {
            it.isNotBlank() && !it.startsWith("#")
        }
        require(
            tickBody == objectiveLines(clock, playing, seen) +
                listOf(
                    executeWrap(
                        syntax, "@a[scores={$playing=1},c=1]",
                        atEyeHeight = false,
                        command =
                            "function ${batchBase}_sched",
                    ),
                ),
        ) {
            "合并包自检失败：共享 tick 不是四目标+" +
                "单门 dispatch"
        }
        val schedText = text(
            "functions/${batchBase}_sched.mcfunction",
        )
        require(
            mergedSchedSongBases(schedText) ==
                songs.map { it.base },
        ) {
            "合并包自检失败：共享 sched 段标记顺序不对"
        }
        val schedLines = schedText.lines().filter {
            it.isNotBlank()
        }
        // 公共头：注释 1 行 + 目标/初始化 7 行
        val head = schedHeadLines(clock, playing, seen)
        require(
            schedLines.size > head.size + 1 &&
                schedLines[0].startsWith("#") &&
                schedLines.subList(1, 1 + head.size) == head,
        ) {
            "合并包自检失败：共享 sched 公共头不对"
        }
        val segments = mutableListOf<MutableList<String>>()
        for (line in schedLines.drop(1 + head.size)) {
            if (line.startsWith("# mcw-song:")) {
                segments += mutableListOf(line)
            } else {
                require(segments.isNotEmpty()) {
                    "合并包自检失败：共享 sched 段外有行"
                }
                segments.last() += line
            }
        }
        require(segments.size == songs.size) {
            "合并包自检失败：共享 sched 段数不对"
        }
        for ((song, segment) in songs.zip(segments)) {
            val owner = ownerId(song.base)
            verifyStartText(
                text("functions/${song.base}.mcfunction"),
                song.base, clock, playing, seen, mirror,
                owner,
            )
            val stopBody = text(
                "functions/${song.base}_stop.mcfunction",
            ).lines().filter {
                it.isNotBlank() && !it.startsWith("#")
            }
            require(
                stopBody == stopLines(
                    song.base, song.title, playing, seen,
                    owner,
                ).drop(1),
            ) {
                "合并包自检失败：《${song.title}》stop " +
                    "不是 seen=ownerId 只停执行者"
            }
            val ranges = verifyDispatchRanges(
                segment, song.base, clock,
                song.bucketCount, song.totalTicks,
            )
            require(
                segment == schedSegmentLines(
                    song.base, syntax, clock, playing, seen,
                    mirror, owner, song.totalTicks, ranges,
                    seenReset = true,
                ),
            ) {
                "合并包自检失败：《${song.title}》调度段" +
                    "行序/门控不对"
            }
            var noteLines = 0
            for (b in 0 until song.bucketCount) {
                val (count, perTick) = verifyBucketText(
                    text(
                        "functions/${song.base}_b$b.mcfunction",
                    ),
                    b, clock, playing, owner, syntax,
                )
                noteLines += count
                require(perTick.values.all { it <= 24 }) {
                    "合并包自检失败：《${song.title}》" +
                        "桶 $b 单 tick 超 24 音"
                }
            }
            require(noteLines == song.noteCount) {
                "合并包自检失败：《${song.title}》音数 " +
                    "$noteLines != ${song.noteCount}"
            }
        }
        verifyPackSyntax(
            inner, syntax,
            allowedStems = expectedFiles.mapNotNull {
                it.removePrefix("functions/")
                    .removeSuffix(".mcfunction")
                    .takeIf { stem ->
                        it.endsWith(".mcfunction")
                    }
            }.toSet(),
            allowedObjectives = setOf(
                clock, playing, seen, OWNER_OBJECTIVE,
            ),
        )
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
        originalDurationTicks: Int = 0,
    ): ScanResult = ScanResult(
        saveName = title,
        encryptionState = McSaveEncryptionState.PLAIN,
        commandBlockCount = 0,
        playsoundCount = events.size,
        sequenceCount = 1,
        // 原曲时长与最后音取大，生成不截尾
        durationTicks = maxOf(
            originalDurationTicks,
            events.maxOfOrNull { it.first } ?: 0,
        ),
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

    /**
     * 注册文件合并（org.json 真解析）：损坏拒绝不
     * 静默清空；只删 pack_id 等于旧包 UUID 或新
     * UUID 的条目（UUID 大小写不敏感比对），其余
     * 条目连未知字段原样保留（非对象条目也不
     * 静默丢），末尾追加恰好一条新注册，版本与
     * manifest 三处同值。返回合并文本与期望条目
     * 数，供回读校验核条目数。旧字符串抠除法会
     * 误删未知字段里恰含 UUID 文本的条目、嵌套
     * 对象花括号截断，故废弃。
     */
    private fun mergeRegistration(
        existing: String?,
        uuid: String,
        version: List<Int>,
        label: String,
        removeUuids: Set<String> = emptySet(),
    ): Pair<String, Int> {
        val remove = (removeUuids + uuid)
            .map { it.lowercase(Locale.ROOT) }.toSet()
        val kept = JSONArray()
        if (existing != null) {
            val trimmed = existing.trim()
            // org.json 解析不查尾随垃圾，先卡首尾
            // 方括号（空文件同样按损坏拒绝，不清空）
            val parsed = if (
                trimmed.startsWith("[") &&
                trimmed.endsWith("]")
            ) {
                try {
                    JSONArray(trimmed)
                } catch (_: Exception) {
                    null
                }
            } else {
                null
            }
            require(parsed != null) {
                "存档 $label 注册文件损坏，已拒绝注入" +
                    "（未清空原注册）"
            }
            for (i in 0 until parsed.length()) {
                val entry = parsed.optJSONObject(i)
                val packId = entry?.opt("pack_id") as? String
                if (packId != null &&
                    packId.lowercase(Locale.ROOT) in remove
                ) {
                    continue
                }
                kept.put(parsed.get(i))
            }
        }
        kept.put(
            JSONObject()
                .put("pack_id", uuid)
                .put("version", JSONArray(version)),
        )
        return kept.toString() + "\n" to kept.length()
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
        // 与 iOS patchCommandFlags 同口径：命令开关大小写
        // 变体一并开，嵌套 gamerule/gamerules compound 内
        // 同名字段一并开（嵌套值可能覆盖根字段）。
        val flagGroups = listOf(
            listOf("cheatsEnabled"),
            listOf("commandsEnabled"),
            listOf("commandblocksenabled", "commandBlocksEnabled"),
        )
        fun patchFlags(
            map: LinkedHashMap<String, NbtValue>,
            createMissing: Boolean,
        ) {
            for (group in flagGroups) {
                var present = false
                for (name in group) {
                    if (name in map) {
                        present = true
                        map[name] = NbtValue.ByteVal(1)
                    }
                }
                if (!present && createMissing) {
                    map[group[0]] = NbtValue.ByteVal(1)
                }
            }
        }
        patchFlags(patched, createMissing = true)
        for ((name, value) in patched.entries.toList()) {
            val lower = name.lowercase()
            if ((lower == "gamerule" || lower == "gamerules") &&
                value is NbtValue.CompoundVal
            ) {
                val nested = LinkedHashMap(value.fields)
                patchFlags(nested, createMissing = false)
                patched[name] = NbtValue.CompoundVal(nested)
            }
        }
        val nbt = writeTypedCompound("", patched)
        val out = ByteArrayOutputStream()
        for (i in 0..3) out.write(raw[i].toInt() and 0xFF)
        for (i in 0..3) out.write((nbt.size shr (8 * i)) and 0xFF)
        out.write(nbt)
        return out.toByteArray()
    }

    /** 注入核心的已建包：单包/合并包统一形状。 */
    private data class BuiltFunctionPack(
        val packBytes: ByteArray,
        /** behavior_packs/mcw_<base>/ 或 mcw_batch_<hash>/ */
        val packDir: String,
        val bases: List<String>,
        val batchBase: String?,
        val sanitizedNames: List<String>,
        /** 旧 UUID 种子基名（header:/header:v2: 派生）。 */
        val staleSeedBases: List<String>,
        val uuid: String,
        val version: List<Int>,
        val noteCount: Int,
        val bucketCount: Int,
        val warnings: List<String>,
        val validate: (ByteArray) -> Unit,
    )

    private data class InjectCoreResult(
        val built: BuiltFunctionPack,
        val effectiveSyntax: CommandSyntax,
        val dbEncrypted: Boolean,
        val warnings: List<String>,
    )

    /**
     * 函数注入核心（单首/批量合并共用）：拷贝存档
     * zip，行为包写进 packDir，双写注册
     * world_behavior_packs.json 与
     * netease_world_behavior_packs.json（无条件两
     * 文件，损坏拒绝不静默清空），level.dat 打开
     * 命令开关，db 字节原样拷贝即加密跟随原存档。
     * 原存档不动。旧包处理：同族旧单包/重叠旧
     * 合并包整包移除并注销（回执点名消失的歌），
     * 单首撞合并包只剪该首段+文件保留其余，外来
     * 包只剪同名函数族并剪 tick.json 注册链。
     * 写完回读自检，不过删坏件抛错，不分享。
     */
    private fun injectFunctionPackCore(
        save: File,
        out: File,
        customNames: List<String?>,
        syntax: CommandSyntax,
        syntaxAutoDetect: Boolean,
        builder: (CommandSyntax) -> BuiltFunctionPack,
    ): InjectCoreResult {
        // 同文件校验最先：save 与 out canonical
        // 路径相同直接拒绝，绝不先截断再读。
        require(save.canonicalPath != out.canonicalPath) {
            "注入输出不能覆盖原存档：输出与原存档" +
                "是同一文件，已拒绝注入（原存档未改动）"
        }
        // 世界根判定对齐 iOS locateDbPrefix：以
        // db/CURRENT 定根（优先根目录 db/CURRENT，
        // 否则首个 /db/CURRENT），不以最短 level.dat
        // 定根。扫描期根未定，候选按全名暂存。
        val registrationByName = HashMap<String, String>()
        val levelDatByName = HashMap<String, ByteArray>()
        val dbCurrentEncryptedByName =
            LinkedHashMap<String, Boolean>()
        // 同名跨包扫描素材：包目录前缀 -> 函数 stems，
        // 包 manifest UUID、tick.json 原文、sched 原文
        // （合并包剪段要用）。
        val packStems = HashMap<String, MutableList<String>>()
        val packUuids = HashMap<String, String>()
        val packTickJSON = HashMap<String, Pair<String, String>>()
        val packSchedTexts =
            HashMap<String, MutableMap<String, Pair<String, String>>>()
        java.util.zip.ZipInputStream(save.inputStream()).use { zip ->
            var e = zip.nextEntry
            while (e != null) {
                val name = e.name
                when {
                    name == "level.dat" ||
                        name.endsWith("/level.dat") -> {
                        val data = zip.readBytes()
                        if (name !in levelDatByName) {
                            levelDatByName[name] = data
                        }
                    }
                    name.endsWith(
                        "netease_world_behavior_packs.json",
                    ) || name.endsWith(
                        "world_behavior_packs.json",
                    ) -> {
                        val text = zip.readBytes()
                            .toString(Charsets.UTF_8)
                        if (name !in registrationByName) {
                            registrationByName[name] = text
                        }
                    }
                    name == "db/CURRENT" ||
                        name.endsWith("/db/CURRENT") -> {
                        val data = zip.readBytes()
                        if (name !in
                            dbCurrentEncryptedByName
                        ) {
                            dbCurrentEncryptedByName[name] =
                                SaveCrypto.hasMagic(data)
                        }
                    }
                    else -> {
                        val data = zip.readBytes()
                        val marker = "behavior_packs/"
                        val at = name.indexOf(marker)
                        if (at >= 0) {
                            val relative = name.substring(
                                at + marker.length,
                            )
                            val parts = relative.split("/")
                            if (parts.size >= 2) {
                                val packPrefix = name.substring(
                                    0, at + marker.length,
                                ) + parts[0] + "/"
                                if (parts.size == 2 &&
                                    parts[1] == "manifest.json"
                                ) {
                                    UUID_RE.find(
                                        data.toString(
                                            Charsets.UTF_8,
                                        ),
                                    )?.groupValues?.get(1)
                                        ?.let {
                                            packUuids[packPrefix] = it
                                        }
                                }
                                if (parts.size == 3 &&
                                    parts[1] == "functions"
                                ) {
                                    if (parts[2].endsWith(
                                            ".mcfunction",
                                        )
                                    ) {
                                        val stem = parts[2]
                                            .dropLast(
                                                ".mcfunction"
                                                    .length,
                                            )
                                        packStems.getOrPut(
                                            packPrefix,
                                        ) { mutableListOf() }
                                            .add(stem)
                                        if (stem.endsWith(
                                                "_sched",
                                            )
                                        ) {
                                            packSchedTexts
                                                .getOrPut(
                                                    packPrefix,
                                                ) {
                                                    mutableMapOf()
                                                }[stem] =
                                                name to data
                                                    .toString(
                                                        Charsets
                                                            .UTF_8,
                                                    )
                                        }
                                    } else if (
                                        parts[2] == "tick.json"
                                    ) {
                                        packTickJSON[packPrefix] =
                                            name to data.toString(
                                                Charsets.UTF_8,
                                            )
                                    }
                                }
                            }
                        }
                    }
                }
                e = zip.nextEntry
            }
        }
        val dbPrefix = when {
            "db/CURRENT" in dbCurrentEncryptedByName ->
                "db/"
            else -> dbCurrentEncryptedByName.keys
                .firstOrNull()
                ?.removeSuffix("CURRENT")
                ?: throw IllegalStateException(
                    "存档里找不到 db/CURRENT，" +
                        "不是世界存档，已拒绝注入函数",
                )
        }
        val worldRoot = dbPrefix.removeSuffix("db/")
        val dbEncrypted =
            dbCurrentEncryptedByName.getValue(
                dbPrefix + "CURRENT",
            )
        // 自定义指令与存档已有外来函数重名拒绝；
        // 工坊自有旧包（单包本族/合并包全部 stems）
        // 不算重名，重复注入在下方替换/剪段。
        val customList = customNames.filterNotNull()
        if (customList.isNotEmpty()) {
            val existingStems = packStems.entries
                .filter {
                    it.key.startsWith(
                        worldRoot + "behavior_packs/",
                    )
                }
                .flatMap { (packPrefix, stems) ->
                    val packName = packPrefix
                        .trimEnd('/')
                        .substringAfterLast('/')
                    stems.filter {
                        !isOwnWorkshopPackStem(
                            packName, it,
                        )
                    }
                }
            for (custom in customList) {
                duplicateCommandError(
                    custom, existingStems,
                )?.let { throw IllegalStateException(it) }
            }
        }
        val levelDatName = worldRoot + "level.dat"
        val levelDatRaw = levelDatByName[levelDatName]
            ?: throw IllegalStateException(
                "存档世界根下找不到 level.dat，" +
                    "已拒绝注入函数",
            )
        val registration = registrationByName[
            worldRoot + "world_behavior_packs.json"
        ]
        val neteaseRegistration = registrationByName[
            worldRoot + "netease_world_behavior_packs.json"
        ]
        // 语法探测：level.dat 带网易字段=网易旧语法，
        // 否则国际新语法。自动档按探测，显式选择
        // 不改写只警告进回执。
        val levelFields = try {
            require(levelDatRaw.size > 8) {
                "level.dat 太小"
            }
            NbtReader(
                levelDatRaw.copyOfRange(
                    8, levelDatRaw.size,
                ),
            ).readRootTyped()
        } catch (e: Exception) {
            throw IllegalStateException(
                "存档 level.dat 解析失败，已拒绝注入函数：" +
                    e.message,
                e,
            )
        }
        val detectedSyntax = if (
            levelFields.keys.any {
                it.startsWith("netease") || it == "prid"
            }
        ) {
            CommandSyntax.NETEASE
        } else {
            CommandSyntax.INTERNATIONAL
        }
        val effectiveSyntax = if (syntaxAutoDetect) {
            detectedSyntax
        } else {
            syntax
        }
        val injectWarnings = mutableListOf<String>()
        if (!syntaxAutoDetect &&
            detectedSyntax != effectiveSyntax
        ) {
            injectWarnings.add(
                "警告：探测到存档是" +
                    "${syntaxLabel(detectedSyntax)}，" +
                    "已按你选的" +
                    "${syntaxLabel(effectiveSyntax)}" +
                    "注入（未强制改写）；若进游戏无声" +
                    "请换语法重试",
            )
        }
        // 建包在写出文件之前：base 重复/owner 撞号/
        // 生成自检失败都在这里拦，整批未发布。
        val built = builder(effectiveSyntax)
        val inner = readZipEntries(built.packBytes)
        val patchedLevelDat =
            patchLevelDatCommands(levelDatRaw)
        val packDir = built.packDir
        // 同名函数跨包处理（见函数头注释）。
        val removedPackPrefixes = mutableListOf<String>()
        val prunedFunctionFiles = HashSet<String>()
        val replacedFiles = HashMap<String, ByteArray>()
        val staleUuids = mutableSetOf<String>()
        // 剪段回读期望：条目名 -> (剪掉的歌, 保留的歌)
        val segmentExpectations =
            mutableListOf<Triple<String, List<String>, List<String>>>()
        for ((packPrefix, stems) in packStems) {
            if (!packPrefix.startsWith(
                    worldRoot + "behavior_packs/",
                )
            ) continue
            if (packPrefix == worldRoot + packDir) continue
            val packName = packPrefix.trimEnd('/')
                .substringAfterLast('/')
            val packSongBases = stems.filter {
                (it + "_stop") in stems
            }
            val candidateBases = packSongBases.filter {
                candidate ->
                candidate in built.bases ||
                    built.sanitizedNames.any {
                        isFunctionFamilyStem(candidate, it)
                    }
            }
            val family = stems.filter { stem ->
                built.sanitizedNames.any {
                    isFunctionFamilyStem(stem, it)
                } || (built.batchBase?.let {
                    isFunctionFamilyStem(stem, it)
                } == true)
            }
            if (candidateBases.isEmpty() && family.isEmpty()) {
                continue
            }
            val isMergedPack = MERGED_PACK_RE.matches(packName)
            when {
                isMergedPack && built.batchBase == null &&
                    candidateBases.isNotEmpty() -> {
                    // 单首撞合并包：只剪该首段+文件，
                    // 其余歌与共享调度保留。
                    val schedStem = packName
                        .removePrefix("mcw_") + "_sched"
                    val schedEntry = packSchedTexts[packPrefix]
                        ?.get(schedStem)
                    val prunedText = schedEntry?.let {
                        prunedMergedSched(
                            it.second,
                            candidateBases.toSet(),
                        )
                    }
                    val remaining =
                        packSongBases - candidateBases.toSet()
                    if (prunedText == null ||
                        remaining.isEmpty()
                    ) {
                        removedPackPrefixes.add(packPrefix)
                        packUuids[packPrefix]?.let {
                            staleUuids.add(it)
                        }
                        injectWarnings.add(
                            if (remaining.isEmpty()) {
                                "已移除合并包 $packName" +
                                    "（剪掉 " +
                                    candidateBases
                                        .joinToString("、") {
                                            "/function $it"
                                        } +
                                    " 后无剩余歌曲，整包移除）"
                            } else {
                                "合并包 $packName 调度段" +
                                    "标记缺失，已整包移除，" +
                                    "消失的歌：" +
                                    remaining.joinToString(
                                        "、",
                                    ) { "/function $it" }
                            },
                        )
                    } else {
                        for (candidate in candidateBases) {
                            val bucketRe = Regex(
                                Regex.escape(candidate) +
                                    "_b[0-9]+",
                            )
                            for (stem in stems) {
                                if (stem == candidate ||
                                    stem == candidate + "_stop" ||
                                    bucketRe.matches(stem)
                                ) {
                                    prunedFunctionFiles.add(
                                        packPrefix +
                                            "functions/" + stem +
                                            ".mcfunction",
                                    )
                                }
                            }
                        }
                        replacedFiles[schedEntry!!.first] =
                            prunedText.toByteArray(
                                Charsets.UTF_8,
                            )
                        segmentExpectations += Triple(
                            schedEntry.first,
                            candidateBases,
                            remaining,
                        )
                        injectWarnings.add(
                            "已从合并包 $packName 只移除 " +
                                candidateBases
                                    .joinToString("、") {
                                        "/function $it"
                                    } +
                                "，其余 ${remaining.size} " +
                                "首保留",
                        )
                    }
                }
                packName.startsWith("mcw_") -> {
                    // 旧单包同族 / 旧合并包与本批重叠：
                    // 整包移除并注销。
                    removedPackPrefixes.add(packPrefix)
                    packUuids[packPrefix]?.let {
                        staleUuids.add(it)
                    }
                    if (isMergedPack) {
                        val disappeared =
                            packSongBases - built.bases.toSet()
                        injectWarnings.add(
                            "已移除存档里旧合并包 $packName" +
                                "（与本批歌曲重叠，防同名 " +
                                "tick 双跑）" +
                                if (disappeared.isNotEmpty()) {
                                    "，其中消失的歌：" +
                                        disappeared
                                            .joinToString("、") {
                                                "/function $it"
                                            }
                                } else {
                                    ""
                                },
                        )
                    } else {
                        injectWarnings.add(
                            "已移除存档里同名旧函数行为包 " +
                                "$packName（防同名 tick 双跑）",
                        )
                    }
                }
                else -> {
                    // 外来包：剪全部同名函数族 +
                    // tick.json 注册链，其余保留。
                    for (stem in family) {
                        prunedFunctionFiles.add(
                            packPrefix + "functions/" + stem +
                                ".mcfunction",
                        )
                    }
                    packTickJSON[packPrefix]?.let {
                        (tickName, tickText) ->
                        val pruned = prunedTickJSON(
                            tickText,
                            built.sanitizedNames +
                                listOfNotNull(built.batchBase),
                        )
                        if (pruned != null) {
                            replacedFiles[tickName] =
                                pruned.toByteArray(
                                    Charsets.UTF_8,
                                )
                        } else {
                            injectWarnings.add(
                                "存档行为包 $packName 的 " +
                                    "tick.json 解析不了，未剪" +
                                    "同名注册，进游戏若双跑" +
                                    "请手动停用该包",
                            )
                        }
                    }
                    injectWarnings.add(
                        "已从存档行为包 $packName 移除同名" +
                            "函数 ${family.size} 个（其余" +
                            "内容保留，防同名双跑）",
                    )
                }
            }
        }
        val removeUuids = staleUuids + setOfNotNull(
            packUuids[worldRoot + packDir],
        ) + built.staleSeedBases.flatMap { seed ->
            listOf(
                stableUUID("header:$seed"),
                stableUUID("header:v2:$seed"),
            )
        }
        val (regText, regCount) = mergeRegistration(
            registration, built.uuid, built.version,
            "world_behavior_packs.json", removeUuids,
        )
        val (neteaseRegText, neteaseRegCount) =
            mergeRegistration(
                neteaseRegistration, built.uuid,
                built.version,
                "netease_world_behavior_packs.json",
                removeUuids,
            )
        try {
            java.util.zip.ZipOutputStream(
                out.outputStream(),
            ).use { zip ->
                val written = HashSet<String>()
                fun put(name: String, bytes: ByteArray) {
                    if (!written.add(name)) return
                    zip.putNextEntry(ZipEntry(name))
                    zip.write(bytes)
                    zip.closeEntry()
                }
                java.util.zip.ZipInputStream(
                    save.inputStream(),
                ).use { zin ->
                    var e = zin.nextEntry
                    while (e != null) {
                        val data = zin.readBytes()
                        val skip =
                            e.name.startsWith(
                                worldRoot + packDir,
                            ) ||
                                removedPackPrefixes.any {
                                    e.name.startsWith(it)
                                } ||
                                e.name in prunedFunctionFiles ||
                                e.name == worldRoot +
                                "world_behavior_packs.json" ||
                                e.name == worldRoot +
                                "netease_world_behavior_" +
                                "packs.json" ||
                                e.name == levelDatName
                        if (!skip && !e.isDirectory) {
                            put(
                                e.name,
                                replacedFiles[e.name] ?: data,
                            )
                        }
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
                    worldRoot +
                        "netease_world_behavior_packs.json",
                    neteaseRegText.toByteArray(Charsets.UTF_8),
                )
            }
            // 回读自检：双注册、level.dat 命令开关、
            // 包内容（builder 的 validate）、剪段结果。
            val check = LinkedHashMap<String, ByteArray>()
            java.util.zip.ZipInputStream(
                out.inputStream(),
            ).use { zip ->
                var e = zip.nextEntry
                while (e != null) {
                    if (e.name.startsWith(worldRoot + packDir) ||
                        e.name == worldRoot +
                        "world_behavior_packs.json" ||
                        e.name == worldRoot +
                        "netease_world_behavior_packs.json" ||
                        e.name == worldRoot + "level.dat" ||
                        e.name in replacedFiles
                    ) {
                        check[e.name] = zip.readBytes()
                    } else {
                        zip.readBytes()
                    }
                    e = zip.nextEntry
                }
            }
            for ((regName, expectedCount) in listOf(
                "world_behavior_packs.json" to regCount,
                "netease_world_behavior_packs.json" to
                    neteaseRegCount,
            )) {
                val text = check[worldRoot + regName]
                    ?.toString(Charsets.UTF_8)
                val parsed = text?.let {
                    try {
                        JSONArray(it)
                    } catch (_: Exception) {
                        null
                    }
                }
                val mine = mutableListOf<JSONObject>()
                if (parsed != null) {
                    for (i in 0 until parsed.length()) {
                        val entry = parsed.optJSONObject(i)
                            ?: continue
                        val packId =
                            entry.opt("pack_id") as? String
                        if (packId != null &&
                            packId.equals(
                                built.uuid, ignoreCase = true,
                            )
                        ) {
                            mine.add(entry)
                        }
                    }
                }
                val versionArray =
                    mine.singleOrNull()?.optJSONArray("version")
                val versionOk = versionArray != null &&
                    versionArray.length() ==
                    built.version.size &&
                    built.version.indices.all { i ->
                        val value = versionArray.opt(i)
                        value is Number &&
                            value.toInt() == built.version[i]
                    }
                require(
                    parsed != null &&
                        parsed.length() == expectedCount &&
                        mine.size == 1 &&
                        mine[0].opt("pack_id") == built.uuid &&
                        versionOk,
                ) {
                    "注入自检失败：$regName 注册条目数/" +
                        "UUID/版本与 manifest 不一致"
                }
            }
            val patchedRaw = check[worldRoot + "level.dat"]
                ?: throw IllegalStateException(
                    "注入自检失败：副本缺 level.dat",
                )
            val patchedFields = NbtReader(
                patchedRaw.copyOfRange(8, patchedRaw.size),
            ).readRootTyped()
            for (flag in listOf(
                "cheatsEnabled", "commandsEnabled",
                "commandblocksenabled",
            )) {
                val value = when (val v = patchedFields[flag]) {
                    is NbtValue.ByteVal -> v.value
                    is NbtValue.IntVal -> v.value
                    else -> null
                }
                require(value == 1) {
                    "注入自检失败：level.dat 命令开关" +
                        " $flag 未打开"
                }
            }
            for ((entryName, pruned, remaining) in
                segmentExpectations) {
                val text = check[entryName]
                    ?.toString(Charsets.UTF_8)
                    ?: throw IllegalStateException(
                        "注入自检失败：剪段后的调度文件缺失",
                    )
                val markers = mergedSchedSongBases(text)
                require(
                    markers.containsAll(remaining) &&
                        pruned.none { it in markers },
                ) {
                    "注入自检失败：合并包剪段结果不对"
                }
            }
            val packCheck = check.entries
                .filter {
                    it.key.startsWith(worldRoot + packDir)
                }
                .associate {
                    it.key.removePrefix(
                        worldRoot + packDir,
                    ) to it.value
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
            built.validate(repacked)
        } catch (e: Throwable) {
            out.delete()
            throw e
        }
        return InjectCoreResult(
            built = built,
            effectiveSyntax = effectiveSyntax,
            dbEncrypted = dbEncrypted,
            warnings = injectWarnings,
        )
    }

    private fun encryptionNote(dbEncrypted: Boolean): String =
        if (dbEncrypted) {
            "加密跟随原存档（网易加密 db 字节未改）"
        } else {
            "加密跟随原存档（明文 db 未改）"
        }

    /**
     * 单首函数注入：函数行为包写进
     * behavior_packs/mcw_<base>/ 并双写注册，
     * 原存档不动，副本另存。
     */
    fun injectFunctionIntoSaveZip(
        save: File,
        out: File,
        result: ScanResult,
        outputName: String,
        syntax: CommandSyntax = CommandSyntax.NETEASE,
        syntaxAutoDetect: Boolean = false,
        displayName: String? = null,
        customCommandName: String? = null,
        bucketLineCap: Int = RECOMMENDED_BUCKET_LINE_CAP,
    ): InjectFunctionResult {
        var receipt: GenerationReceipt? = null
        val core = injectFunctionPackCore(
            save, out, listOf(customCommandName),
            syntax, syntaxAutoDetect,
        ) { effectiveSyntax ->
            val (packFiles, genReceipt) =
                makeExportFilesWithReceipt(
                    result, outputName, effectiveSyntax,
                    displayName, customCommandName,
                    bucketLineCap,
                )
            receipt = genReceipt
            BuiltFunctionPack(
                packBytes = packFiles[0].bytes,
                packDir =
                    "behavior_packs/mcw_${genReceipt.base}/",
                bases = listOf(genReceipt.base),
                batchBase = null,
                sanitizedNames = listOf(
                    sanitizedStem(genReceipt.base),
                ),
                staleSeedBases = listOf(
                    genReceipt.base,
                    sanitizedStem(genReceipt.base),
                ),
                uuid = genReceipt.packUuid,
                version = genReceipt.packVersion,
                noteCount = genReceipt.noteCount,
                bucketCount = genReceipt.bucketCount,
                warnings = genReceipt.warnings,
                validate = { repacked ->
                    verifyFunctionPack(
                        repacked, genReceipt.base,
                        genReceipt.noteCount,
                        genReceipt.bucketCount,
                        effectiveSyntax, genReceipt.packUuid,
                        genReceipt.packVersion,
                    )
                },
            )
        }
        val genReceipt = receipt!!
        return InjectFunctionResult(
            base = genReceipt.base,
            playCommand = "/function ${genReceipt.base}",
            noteCount = genReceipt.noteCount,
            bucketCount = genReceipt.bucketCount,
            commandsPatched = true,
            encryptionNote = encryptionNote(core.dbEncrypted),
            discardedSequences = result.discardedSequences,
            discardedNotes = result.discardedNotes,
            syntax = core.effectiveSyntax,
            syntaxDetected = true,
            warnings = core.warnings + genReceipt.warnings,
            packUuid = genReceipt.packUuid,
            packVersion = genReceipt.packVersion,
            droppedZeroVolume = genReceipt.droppedZeroVolume,
        )
    }

    /**
     * 批量函数注入：多首合并为一个函数行为包
     * behavior_packs/mcw_batch_<hash>/ 一次注入
     * 同一存档副本，共享调度；任一首失败整批
     * 未发布（输出文件删除），原存档不动。
     */
    fun injectBatchFunctionIntoSaveZip(
        save: File,
        out: File,
        inputs: List<BatchSongInput>,
        syntax: CommandSyntax = CommandSyntax.NETEASE,
        syntaxAutoDetect: Boolean = false,
        bucketLineCap: Int = RECOMMENDED_BUCKET_LINE_CAP,
    ): InjectBatchFunctionResult {
        var merged: MergedGenerationReceipt? = null
        val core = injectFunctionPackCore(
            save, out,
            inputs.map { it.customCommandName },
            syntax, syntaxAutoDetect,
        ) { effectiveSyntax ->
            val (packFiles, genReceipt) =
                makeMergedExportFilesWithReceipt(
                    inputs, effectiveSyntax, bucketLineCap,
                )
            merged = genReceipt
            val sanitizedNames = genReceipt.songs.map {
                sanitizedStem(it.base)
            }
            BuiltFunctionPack(
                packBytes = packFiles[0].bytes,
                packDir = "behavior_packs/" +
                    "mcw_${genReceipt.batchBase}/",
                bases = genReceipt.songs.map { it.base },
                batchBase = genReceipt.batchBase,
                sanitizedNames = sanitizedNames,
                staleSeedBases = listOf(genReceipt.batchBase) +
                    genReceipt.songs.map { it.base } +
                    sanitizedNames,
                uuid = genReceipt.packUuid,
                version = genReceipt.packVersion,
                noteCount = genReceipt.totalNotes,
                bucketCount = genReceipt.totalBuckets,
                warnings = genReceipt.songs.flatMap {
                    it.warnings
                },
                validate = { repacked ->
                    verifyMergedFunctionPack(
                        repacked, genReceipt.batchBase,
                        genReceipt.songs, effectiveSyntax,
                        genReceipt.packUuid,
                        genReceipt.packVersion,
                    )
                },
            )
        }
        val genReceipt = merged!!
        val note = encryptionNote(core.dbEncrypted)
        return InjectBatchFunctionResult(
            batchBase = genReceipt.batchBase,
            songs = genReceipt.songs.map { song ->
                InjectFunctionResult(
                    base = song.base,
                    playCommand = "/function ${song.base}",
                    noteCount = song.noteCount,
                    bucketCount = song.bucketCount,
                    commandsPatched = true,
                    encryptionNote = note,
                    discardedSequences =
                        song.discardedSequences,
                    discardedNotes = song.discardedNotes,
                    syntax = core.effectiveSyntax,
                    syntaxDetected = true,
                    warnings = song.warnings,
                    packUuid = genReceipt.packUuid,
                    packVersion = genReceipt.packVersion,
                    droppedZeroVolume =
                        song.droppedZeroVolume,
                )
            },
            totalNotes = genReceipt.totalNotes,
            totalBuckets = genReceipt.totalBuckets,
            commandsPatched = true,
            encryptionNote = note,
            syntax = core.effectiveSyntax,
            syntaxDetected = true,
            warnings = core.warnings,
            packUuid = genReceipt.packUuid,
            packVersion = genReceipt.packVersion,
        )
    }

    /** 节拍表 JSON：字段与 iOS BeatTable 一致，键按字母序。 */
    private fun beatTableJson(
        result: ScanResult,
        base: String,
        syntax: CommandSyntax = CommandSyntax.NETEASE,
        packUuid: String = "",
        packVersion: List<Int> = listOf(1, 0, 0),
        contentHash: String = "",
    ): String {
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
        sb.append("  \"contentHash\" : ")
            .append(jsonString(contentHash)).append(",\n")
        sb.append("  \"droppedZeroVolume\" : ")
            .append(result.droppedZeroVolume).append(",\n")
        sb.append("  \"nearDuplicateSequences\" : ")
            .append(result.nearDuplicateSequences)
            .append(",\n")
        sb.append("  \"packUuid\" : ")
            .append(jsonString(packUuid)).append(",\n")
        sb.append("  \"packVersion\" : [")
            .append(packVersion.joinToString(", "))
            .append("],\n")
        sb.append("  \"syntax\" : ")
            .append(
                jsonString(
                    if (syntax ==
                        CommandSyntax.INTERNATIONAL
                    ) {
                        "国际新语法"
                    } else {
                        "网易旧语法"
                    },
                ),
            ).append(",\n")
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
                fnText.contains("scoreboard players set @a mcw_") &&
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

            // 重复注入：自有旧包同族不算重名，
            // 外来包同名仍拒绝
            expect(
                McPlaysoundScan.isOwnWorkshopPackStem(
                    "mcw_a6", "a6",
                ) && McPlaysoundScan.isOwnWorkshopPackStem(
                    "mcw_a6", "a6_tick",
                ) && McPlaysoundScan.isOwnWorkshopPackStem(
                    "mcw_a6", "a6_b3",
                ) && McPlaysoundScan.isOwnWorkshopPackStem(
                    "mcw_a6_abc123", "a6_abc123_sched",
                ) && McPlaysoundScan.isOwnWorkshopPackStem(
                    "mcw_a6", "a6_abc123",
                ),
            ) { "自有旧包同族应认亲（重复注入替换）" }
            expect(
                !McPlaysoundScan.isOwnWorkshopPackStem(
                    "someone_pack", "a6",
                ) && !McPlaysoundScan.isOwnWorkshopPackStem(
                    "mcw_other", "a6",
                ) && !McPlaysoundScan.isOwnWorkshopPackStem(
                    "mcw_a6", "doraemon_6384fb",
                ),
            ) { "外来/异族函数不得冒充自有旧包" }
            passed.add("重复注入自有包认亲")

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

            // 国际语法贯通 + owner/stop/活动栏目标名
            val intlSong = McPlaysoundScan.songResult(
                "工坊名",
                listOf(
                    0 to "playsound note.harp @s ~ ~ ~ 1 4",
                    20 to "playsound note.bell @s ~ ~ ~ 0 1",
                    40 to "playsound note.bass @s ~ ~ ~ 1 0.25",
                ),
            ).copy(detectedTitle = "存档原曲名")
            val (intlFiles, intlReceipt) = McPlaysoundScan
                .makeExportFilesWithReceipt(
                    intlSong, "song", CommandSyntax.INTERNATIONAL,
                    displayName = "工坊名",
                )
            // mcpack 内容 deflate，必须解压再断言
            val intlPack = buildString {
                java.util.zip.ZipInputStream(
                    intlFiles[0].bytes.inputStream(),
                ).use { zip ->
                    var entry = zip.nextEntry
                    while (entry != null) {
                        append(
                            zip.readBytes()
                                .toString(Charsets.UTF_8),
                        )
                        entry = zip.nextEntry
                    }
                }
            }
            expect(
                intlPack.contains(
                    "execute as @a[scores={mcw_",
                ) && intlPack.contains(
                    "at @s positioned ~ ~4.62 ~ run playsound",
                ),
            ) { "国际语法未贯通桶内行" }
            expect(!intlPack.contains(",p=1]")) {
                "活动栏目标名仍写死 p"
            }
            expect(
                intlReceipt.title == "存档原曲名",
            ) { "活动栏曲名应识别名优先" }
            expect(
                intlReceipt.droppedZeroVolume == 1 &&
                    intlReceipt.noteCount == 2,
            ) { "vol=0 应丢弃并计数" }
            expect(intlReceipt.pitchFolded == 0) {
                "音高 4/0.25 应全音域直写不折叠，实际计数 " +
                    intlReceipt.pitchFolded
            }
            expect(
                intlPack.contains("playsound note.harp " +
                    "@s ~ ~ ~ 1 4 1") &&
                    intlPack.contains("playsound note.harp " +
                        "@s ~ ~ ~ 1 0.25 1"),
            ) { "全音域直写命令缺失（4/0.25 应原样）" }
            expect(
                intlPack.contains("mcw_owner") &&
                    intlPack.contains("stopsound @a") &&
                    intlPack.contains("set @s mcw_"),
            ) { "start 清理/stop 只停执行者不对" }
            passed.add("国际语法/曲名优先级/vol0/全音域")
            // pitch 基岩域钳顶 + 每音玩家位置：
            // 外来 1000/0/负数不得原样进包。
            expect(
                McPlaysoundScan.sanitizedPitch(1000.0) == 256.0 &&
                    McPlaysoundScan.sanitizedPitch(0.0) == 1.0 &&
                    McPlaysoundScan.sanitizedPitch(-2.0) == 1.0 &&
                    McPlaysoundScan.canonicalPlaysound("note.harp", 1.0, 1000.0) ==
                    "playsound note.harp @s ~ ~ ~ 1 256 1",
            ) { "pitch 未钳基岩域 0..256" }
            passed.add("pitch钳256/玩家位置")

            // 内容哈希 UUID/版本随内容变
            val (_, receiptA) = McPlaysoundScan
                .makeExportFilesWithReceipt(
                    intlSong, "song",
                    CommandSyntax.INTERNATIONAL,
                )
            val changedSong = intlSong.copy(
                events = intlSong.events.map {
                    if (it.tick == 0) {
                        it.copy(tick = 5)
                    } else {
                        it
                    }
                },
            )
            val (_, receiptB) = McPlaysoundScan
                .makeExportFilesWithReceipt(
                    changedSong, "song",
                    CommandSyntax.INTERNATIONAL,
                )
            expect(
                receiptA.packUuid == receiptB.packUuid &&
                    receiptB.packVersion.all { it in 0..255 },
            ) { "UUID稳定v2/版本字节安全：${receiptB.packVersion}" }
            passed.add("内容哈希包身份")

            // worldRoot 以 db/CURRENT 定根（同 iOS）：
            // 顶层混有假 level.dat/坏注册/adb/CURRENT
            // 与根外同名包时，注入仍落 world/ 根下，
            // 根外条目原样保留不删不剪
            fun levelDatBytes(): ByteArray {
                val nbt = writeTypedCompound(
                    "",
                    linkedMapOf<String, NbtValue>(
                        "LevelName" to NbtValue.Str("w"),
                    ),
                )
                val out = ByteArrayOutputStream()
                for (i in 0..3) out.write(0)
                for (i in 0..3) {
                    out.write((nbt.size shr (8 * i)) and 0xFF)
                }
                out.write(nbt)
                return out.toByteArray()
            }
            val nestedSave = File(root, "nested-save.zip")
            ZipOutputStream(
                nestedSave.outputStream(),
            ).use { zip ->
                fun entry(name: String, bytes: ByteArray) {
                    zip.putNextEntry(ZipEntry(name))
                    zip.write(bytes)
                    zip.closeEntry()
                }
                entry("level.dat", levelDatBytes())
                entry(
                    "adb/CURRENT",
                    "MANIFEST-000001\n"
                        .toByteArray(Charsets.UTF_8),
                )
                entry(
                    "behavior_packs/mcw_song/functions/" +
                        "song.mcfunction",
                    "say stray\n".toByteArray(Charsets.UTF_8),
                )
                entry("world/level.dat", levelDatBytes())
                entry(
                    "world/db/CURRENT",
                    "MANIFEST-000001\n"
                        .toByteArray(Charsets.UTF_8),
                )
                entry(
                    "world/world_behavior_packs.json",
                    "[]\n".toByteArray(Charsets.UTF_8),
                )
                // 坏注册放最后：旧判定按后缀覆盖会
                // 误读它定根/合并，新判定只认根下
                entry(
                    "world_behavior_packs.json",
                    "not json".toByteArray(Charsets.UTF_8),
                )
                entry(
                    "netease_world_behavior_packs.json",
                    "not json".toByteArray(Charsets.UTF_8),
                )
            }
            val nestedOut = File(root, "nested-out.zip")
            val nestedInjected = McPlaysoundScan
                .injectFunctionIntoSaveZip(
                    nestedSave, nestedOut, intlSong, "song",
                    syntax = CommandSyntax.INTERNATIONAL,
                )
            val nestedNames = mutableSetOf<String>()
            java.util.zip.ZipInputStream(
                nestedOut.inputStream(),
            ).use { zip ->
                var e = zip.nextEntry
                while (e != null) {
                    nestedNames.add(e.name)
                    zip.readBytes()
                    e = zip.nextEntry
                }
            }
            expect(
                "world/behavior_packs/" +
                    "mcw_${nestedInjected.base}/" +
                    "manifest.json" in nestedNames &&
                    "world/world_behavior_packs.json" in
                    nestedNames &&
                    "world/netease_world_behavior_" +
                    "packs.json" in nestedNames &&
                    "behavior_packs/mcw_song/functions/" +
                    "song.mcfunction" in nestedNames &&
                    nestedNames.none {
                        it.startsWith(
                            "behavior_packs/mcw_" +
                                nestedInjected.base,
                        )
                    },
            ) {
                "worldRoot 应以 db/CURRENT 定根：" +
                    "$nestedNames"
            }
            // 无 db/CURRENT 不是世界存档：拒绝注入
            val noDbSave = File(root, "nodb-save.zip")
            ZipOutputStream(noDbSave.outputStream()).use { zip ->
                zip.putNextEntry(ZipEntry("level.dat"))
                zip.write(levelDatBytes())
                zip.closeEntry()
            }
            val noDbMessage = runCatching {
                McPlaysoundScan.injectFunctionIntoSaveZip(
                    noDbSave, File(root, "nodb-out.zip"),
                    intlSong, "song",
                    syntax = CommandSyntax.INTERNATIONAL,
                )
            }.exceptionOrNull()?.message
            expect(
                noDbMessage?.contains("db/CURRENT") == true,
            ) { "无 db/CURRENT 应拒绝注入：$noDbMessage" }
            passed.add("db/CURRENT定世界根")

            // 扫描路摊开：同 tick 30 音顺延不删
            val dense = McPlaysoundScan.songResult(
                "dense",
                (0 until 30).map {
                    0 to "playsound note.harp @s ~ ~ ~ " +
                        "1 ${0.5 + it * 0.01}"
                },
            ).copy(spreadNotes = false)
            val (_, denseReceipt) = McPlaysoundScan
                .makeExportFilesWithReceipt(dense, "dense")
            expect(
                denseReceipt.noteCount == 30 &&
                    denseReceipt.totalTicks >= 1 &&
                    denseReceipt.warnings.any {
                        it.contains("摊开")
                    },
            ) { "扫描路应摊开去重口径一致" }
            passed.add("密度摊开")

            // 时钟统一基准 + 最低覆盖率 + 识别曲名
            val clockEntities = listOf(
                entity(0, 64, 0, 0, 0,
                    "execute @a[scores={tick=100}] ~ ~ ~ " +
                        "playsound note.harp @a ~ ~ ~ 1 1"),
                entity(1, 64, 0, 2, 0,
                    "execute @a[scores={tick=120}] ~ ~ ~ " +
                        "playsound note.bell @a ~ ~ ~ 1 1"),
                entity(0, 64, 5, 0, 0,
                    "execute @a[scores={tick=140}] ~ ~ ~ " +
                        "playsound note.bass @a ~ ~ ~ 1 1"),
                entity(1, 64, 5, 2, 0,
                    "execute @a[scores={tick=160}] ~ ~ ~ " +
                        "playsound note.pling @a ~ ~ ~ 1 1"),
                entity(2, 64, 5, 2, 0,
                    "titleraw @a actionbar {\"rawtext\":" +
                        "[{\"text\":\"♪ 时钟曲\"}]}"),
            )
            val clockDir = makeSave(
                File(root, "clock"),
                clockEntities.fold(ByteArray(0)) { a, e ->
                    a + e
                },
                encrypted = false,
            )
            val clockResult = McPlaysoundScan.scan(
                clockDir, "时钟存档",
            )
            expect(
                clockResult.events.map { it.tick }
                    .containsAll(listOf(0, 20, 40, 60)),
            ) {
                "时钟应统一基准保留并行偏移，实际 " +
                    clockResult.events.map { it.tick }
            }
            expect(clockResult.detectedTitle == "时钟曲") {
                "应识别存档原曲名，实际 " +
                    clockResult.detectedTitle
            }
            passed.add("时钟统一基准+识别曲名")

            // 解析脆弱面：选择器含空格、混合坐标、
            // 带引号大写声音名、§ 曲名、时长不截尾
            val fragile = McPlaysoundScan.songResult(
                "§c长§k曲名\n第二行",
                listOf(
                    0 to "execute @a[scores={tick=0}, " +
                        "name=\"a b\"] ~ ~ ~ playsound " +
                        "\"NOTE.Harp\" @a[scores={tick=0}, " +
                        "name=\"a b\"] ~ 64 ~ 0.8 1.5",
                    20 to "playsound note.bell @s " +
                        "100 ~ 200 1 0.5",
                ),
                originalDurationTicks = 100,
            )
            val (fragileFiles, fragileReceipt) =
                McPlaysoundScan.makeExportFilesWithReceipt(
                    fragile, "fragile",
                )
            expect(fragileReceipt.noteCount == 2) {
                "脆弱解析应生成 2 音，实际 " +
                    fragileReceipt.noteCount
            }
            expect(fragileReceipt.totalTicks == 100) {
                "原曲时长不截尾应 100，实际 " +
                    fragileReceipt.totalTicks
            }
            expect(
                McPlaysoundScan.previewBase(
                    fragile, "fragile",
                ) == fragileReceipt.base,
            ) { "预览函数名应与回执一致" }
            expect(
                fragileReceipt.base.startsWith("fragile_") &&
                    fragileReceipt.base.length == 14,
            ) { "函数名应带内容哈希：${fragileReceipt.base}" }
            val fragilePack = buildString {
                java.util.zip.ZipInputStream(
                    fragileFiles[0].bytes.inputStream(),
                ).use { zip ->
                    var entry = zip.nextEntry
                    while (entry != null) {
                        append(
                            zip.readBytes()
                                .toString(Charsets.UTF_8),
                        )
                        entry = zip.nextEntry
                    }
                }
            }
            expect(
                fragilePack.contains("note.harp @s") &&
                    !fragilePack.contains("§") &&
                    fragilePack.contains(
                        "function ${fragileReceipt.base}_sched",
                    ),
            ) { "声音小写/曲名剥§/tick门控不对" }
            expect(
                McPlaysoundScan.isFunctionFamilyStem(
                    "song_abc123_tick", "song",
                ) && !McPlaysoundScan.isFunctionFamilyStem(
                    "song2_tick", "song",
                ),
            ) { "函数族判定不对" }
            passed.add("解析脆弱面/时长/门控/函数族")

            // splitEstimate 算术化：普通值与逐 tick 模拟
            // 对照一致，20 亿 tick 异常时长不逐 tick 建表
            val splitNormal = McPlaysoundScan.splitEstimate(
                47567, 4920, bucketLineCap = 4000,
            )
            expect(
                splitNormal.bucketCount == 12 &&
                    splitNormal.fileCount == 18 &&
                    splitNormal.totalLines == 47816 &&
                    splitNormal.maxBucketLines == 4000,
            ) { "splitEstimate 普通值不对：$splitNormal" }
            val splitHuge = McPlaysoundScan.splitEstimate(
                47567, 2_000_000_000, bucketLineCap = 4000,
            )
            expect(
                splitHuge.bucketCount == 25012 &&
                    splitHuge.totalLines == 100047570 &&
                    splitHuge.maxBucketLines == 4000,
            ) { "splitEstimate 极端时长不对：$splitHuge" }
            val splitDense = McPlaysoundScan.splitEstimate(
                1_000_000, 100, bucketLineCap = 500,
            )
            // 密集曲按 24 音/tick 摊开后有效跨度
            // ceil(1000000/24)=41667 tick，单桶不再
            // 冲到 9902 行，文件数按摊开后口径。
            expect(
                splitDense.bucketCount == 2084 &&
                    splitDense.totalLines == 1002087 &&
                    splitDense.maxBucketLines == 481,
            ) { "splitEstimate 密集值不对：$splitDense" }
            passed.add("splitEstimate算术化")
            // 自动建议按复杂度取档：小歌细拆（不再
            // 固定 4000 一桶白扫整曲），大曲取中档，
            // 档位全在选项表内
            val recSmall = McPlaysoundScan
                .recommendedSplit(1061, 3600)
            expect(
                recSmall.cap == 50 &&
                    recSmall.evalPerTick < 200,
            ) { "小歌自动建议不对：$recSmall" }
            val recBig = McPlaysoundScan
                .recommendedSplit(47567, 2940)
            expect(
                recBig.cap in 100..500 &&
                    recBig.evalPerTick < 600,
            ) { "大曲自动建议不对：$recBig" }
            val recDense = McPlaysoundScan
                .recommendedSplit(24000, 1000)
            expect(
                recDense.cap in
                    McPlaysoundScan
                        .BUCKET_LINE_CAP_OPTIONS,
            ) { "密集曲自动建议不在档位表：$recDense" }
            // 无歌零值回默认 4000，不误荐 9000 落盘
            val recEmpty = McPlaysoundScan
                .recommendedSplit(0, 0)
            expect(
                recEmpty.cap ==
                    McPlaysoundScan
                        .RECOMMENDED_BUCKET_LINE_CAP,
            ) { "无歌自动建议不对：$recEmpty" }
            passed.add("拆分自动建议")
            // 极限档（27.8.33）：极细 10 文件多带
            // 极细警告，极粗 9000 文件最少带极粗
            // 警告，两端都真可选不被钳制吃掉
            val extremeFine = McPlaysoundScan
                .splitEstimate(
                    1061, 3600, bucketLineCap = 10,
                )
            expect(
                extremeFine.bucketCount > 100 &&
                    extremeFine.warning
                        ?.contains("极细") == true,
            ) { "极细档不对：$extremeFine" }
            val extremeCoarse = McPlaysoundScan
                .splitEstimate(
                    47567, 2940, bucketLineCap = 9000,
                )
            expect(
                extremeCoarse.bucketCount <= 6 &&
                    extremeCoarse.warning
                        ?.contains("极粗") == true,
            ) { "极粗档不对：$extremeCoarse" }
            passed.add("拆分极限档")

            // 批量合并单包：两首共享 tick/sched/目标，
            // 每首 start/stop/桶，owner 区分，stop
            // seen=ownerId；单首再注入只剪该首段。
            val mergedSongA = McPlaysoundScan.songResult(
                "甲歌",
                listOf(
                    0 to "playsound note.harp @s ~ ~ ~ 1 1",
                    20 to "playsound note.bell @s ~ ~ ~ 1 1.5",
                ),
            )
            val mergedSongB = McPlaysoundScan.songResult(
                "乙歌",
                listOf(
                    0 to "playsound note.bass @s ~ ~ ~ 1 0.5",
                    40 to "playsound note.pling @s ~ ~ ~ 1 2",
                ),
            )
            val (mergedFiles, mergedReceipt) =
                McPlaysoundScan.makeMergedExportFilesWithReceipt(
                    listOf(
                        McPlaysoundScan.BatchSongInput(
                            mergedSongA, "甲歌",
                            displayName = "甲歌",
                            customCommandName = "alpha",
                        ),
                        McPlaysoundScan.BatchSongInput(
                            mergedSongB, "乙歌",
                            displayName = "乙歌",
                            customCommandName = "beta",
                        ),
                    ),
                    CommandSyntax.NETEASE,
                    bucketLineCap = 4000,
                )
            val mergedEntries = LinkedHashMap<String, String>()
            java.util.zip.ZipInputStream(
                mergedFiles[0].bytes.inputStream(),
            ).use { zip ->
                var entry = zip.nextEntry
                while (entry != null) {
                    mergedEntries[entry.name] = zip.readBytes()
                        .toString(Charsets.UTF_8)
                    entry = zip.nextEntry
                }
            }
            val batchBase = mergedReceipt.batchBase
            expect(
                batchBase.startsWith("batch_") &&
                    mergedFiles[0].fileName ==
                    "$batchBase.mcpack",
            ) { "合并包基名不对：$batchBase" }
            expect(
                mergedEntries.keys == setOf(
                    "manifest.json",
                    "functions/tick.json",
                    "functions/${batchBase}_tick.mcfunction",
                    "functions/${batchBase}_sched.mcfunction",
                    "functions/alpha.mcfunction",
                    "functions/alpha_stop.mcfunction",
                    "functions/alpha_b0.mcfunction",
                    "functions/beta.mcfunction",
                    "functions/beta_stop.mcfunction",
                    "functions/beta_b0.mcfunction",
                ),
            ) { "合并包文件集不对：${mergedEntries.keys}" }
            expect(
                mergedEntries["functions/tick.json"] ==
                    "{\"values\":[\"${batchBase}_tick\"]}\n",
            ) { "合并包 tick.json 不是恰共享 tick" }
            val mergedSched = mergedEntries[
                "functions/${batchBase}_sched.mcfunction"
            ]!!
            expect(
                McPlaysoundScan.mergedSchedSongBases(
                    mergedSched,
                ) == listOf("alpha", "beta"),
            ) { "合并包段标记顺序不对" }
            val ownerA = McPlaysoundScan.ownerId("alpha")
            val ownerB = McPlaysoundScan.ownerId("beta")
            expect(ownerA != 0 && ownerB != 0 && ownerA != ownerB) {
                "合并包 owner 应两两不同非零"
            }
            expect(
                mergedEntries["functions/alpha_stop.mcfunction"]!!
                    .contains(" mcw_owner 0") &&
                    mergedEntries[
                        "functions/alpha_stop.mcfunction"
                    ]!!.lines().any {
                        it.endsWith(" $ownerA")
                    } &&
                    mergedEntries[
                        "functions/beta_stop.mcfunction"
                    ]!!.lines().any {
                        it.endsWith(" $ownerB")
                    },
            ) { "合并包 stop seen 应为各自 ownerId" }
            expect(
                mergedReceipt.totalNotes == 4 &&
                    mergedReceipt.songs.map { it.base } ==
                    listOf("alpha", "beta"),
            ) { "合并包回执不对：$mergedReceipt" }
            // 批量注入同一存档，再单首注入 alpha：
            // 合并包只剪 alpha 段，beta 保留。
            val batchInjected = McPlaysoundScan
                .injectBatchFunctionIntoSaveZip(
                    nestedSave,
                    File(root, "batch-out.zip"),
                    listOf(
                        McPlaysoundScan.BatchSongInput(
                            mergedSongA, "甲歌",
                            displayName = "甲歌",
                            customCommandName = "alpha",
                        ),
                        McPlaysoundScan.BatchSongInput(
                            mergedSongB, "乙歌",
                            displayName = "乙歌",
                            customCommandName = "beta",
                        ),
                    ),
                    syntax = CommandSyntax.NETEASE,
                    bucketLineCap = 4000,
                )
            expect(
                batchInjected.batchBase == batchBase &&
                    batchInjected.songs.size == 2,
            ) { "批量注入回执不对：$batchInjected" }
            val singleAfterBatch = McPlaysoundScan
                .injectFunctionIntoSaveZip(
                    File(root, "batch-out.zip"),
                    File(root, "batch-single-out.zip"),
                    mergedSongA, "甲歌",
                    syntax = CommandSyntax.NETEASE,
                    displayName = "甲歌",
                    customCommandName = "alpha",
                    bucketLineCap = 4000,
                )
            val afterNames = mutableSetOf<String>()
            var afterSched = ""
            java.util.zip.ZipInputStream(
                File(root, "batch-single-out.zip")
                    .inputStream(),
            ).use { zip ->
                var entry = zip.nextEntry
                while (entry != null) {
                    afterNames.add(entry.name)
                    val data = zip.readBytes()
                    if (entry.name.endsWith(
                            "${batchBase}_sched.mcfunction",
                        )
                    ) {
                        afterSched = data.toString(
                            Charsets.UTF_8,
                        )
                    }
                    entry = zip.nextEntry
                }
            }
            expect(
                singleAfterBatch.base == "alpha" &&
                    afterNames.any {
                        it.contains("mcw_$batchBase/" +
                            "functions/beta.mcfunction")
                    } &&
                    afterNames.none {
                        it.contains("mcw_$batchBase/" +
                            "functions/alpha.mcfunction")
                    } &&
                    McPlaysoundScan.mergedSchedSongBases(
                        afterSched,
                    ) == listOf("beta"),
            ) {
                "单首撞合并包应只剪该首保留其余：" +
                    "$afterNames"
            }
            passed.add("批量合并单包+单首剪段")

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
