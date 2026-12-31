package ci.kz.kotiya.midiplayer.workshop

import java.io.BufferedOutputStream
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileOutputStream
import java.security.MessageDigest
import java.util.Locale
import java.util.zip.ZipEntry
import java.util.zip.ZipInputStream
import java.util.zip.ZipOutputStream
import kotlin.math.min
import kotlin.math.round
import kotlin.math.sqrt

/**
 * 命令方块音乐导出：去重 -> 命令链 -> 布局 -> .mcstructure NBT；
 * 平坦地图 zip 与注入存档副本（加密/解密自动识别）（LevelDB 新表 + MANIFEST 追加）。
 * 移植自已验证的 convert_midi.py / build_spiral.py / make_flat_world_*.py。
 */
object MusicExporter {

    /** mcworld 兜底结构模板的方块数上限，超过则跳过（塔已预生成）。 */
    private const val TEMPLATE_FALLBACK_MAX_BLOCKS = 8000

    /**
     * 塔高（sizeY）上限。保守按旧基岩/网易版世界顶 y=255 算（国际版
     * 现为 y=319，更宽松）：mcworld 塔底预生成在 y=10，塔高 246 时
     * 顶层正好 y=255。超过则游戏会静默截断塔顶（命令链断裂），
     * 必须在导出时明确报错，不能导出坏塔。
     */
    const val MAX_TOWER_HEIGHT = 246

    /** 塔高接近上限的预警线（估算界面提示长曲已自动放大边长）。 */
    const val TOWER_HEIGHT_WARN = 220

    /** 命令块数上限：超限在分配布局/结构数组前明确报错，避免 OOM。 */
    private const val MAX_EXPORT_BLOCKS = 150_000

    /**
     * 结构体积（sizeX*sizeY*sizeZ）上限。螺旋边长随块数放大，
     * 体积近似按块数平方增长（边长约 blocks/246、高约 246），
     * 不设限时 indices IntArray 与两层 block_indices NBT 会先爆内存。
     */
    private const val MAX_STRUCTURE_VOLUME = 8_000_000L

    private data class CmdBlock(
        val blockName: String,
        val command: String,
        val auto: Int,
        val lpMode: Int,
        val delay: Int,
        /** 去重合并后的代表音符（模拟试听用）；gamerule/title 块为 null。 */
        val note: NoteEvent? = null,
    )

    private data class Pos(val x: Int, val y: Int, val z: Int)

    private data class WorldBlock(
        val name: String,
        val facing: Int,
        val cmd: CmdBlock?,
    )

    /**
     * 按静音/音色覆盖/移调/变速/通道音量/多音色叠加变换后的事件
     * （试听与导出共用）。全部默认参数（移调 0、变速 1、无音量倍率、
     * 不叠加）时与 v0.1.0 逐字节一致。
     *
     * 叠加口径：非鼓音符若原音色 != layerSound，额外生成一条
     * layerSound 音符（pitch 按 layerSound 基准重算），两条音量各除以
     * sqrt(2) 并保留 2 位小数（与现有 volume 口径一致，能量守恒）；
     * 鼓轨不叠加，原音色 == layerSound 不重复。去重/估算自动跟随。
     */
    fun effectiveNotes(song: MidiSong, opt: ExportOptions): List<NoteEvent> =
        effectiveNotesWithStats(song, opt).first

    /** 同 effectiveNotes，另报音量归零丢弃数（函数回执）。 */
    fun effectiveNotesWithStats(
        song: MidiSong,
        opt: ExportOptions,
    ): Pair<List<NoteEvent>, Int> {
        var droppedZeroVolume = 0
        val speedFactor = if (opt.speed > 0.0) opt.speed else 1.0
        // 通道设置预展开定长数组，单遍变换：旧版 filter+map+filter+
        // sortedBy 四遍分配、恒 O(n log n)；解析产物本就按 tick 有序，
        // 变换单调保序，只在真乱序时才稳定排序（口径不变）。
        val muted = BooleanArray(16)
        for (ch in opt.mutedChannels) if (ch in 0..15) muted[ch] = true
        val overrides = arrayOfNulls<Sound>(16)
        for ((ch, snd) in opt.soundOverrides) {
            if (ch in 0..15) overrides[ch] = snd
        }
        val volMuls = DoubleArray(16) { 1.0 }
        for ((ch, v) in opt.channelVolumes) {
            if (ch in 0..15) {
                volMuls[ch] = (if (v.isFinite()) v else 1.0)
                    .coerceIn(0.0, 1.0)
            }
        }
        // 叠加音色为鼓组时不叠加（与 iOS 同口径，防 pitchFor(DRUMS) 怪命令）
        val layer = opt.layerEnabled && opt.layerSound != Sound.DRUMS
        val result = ArrayList<NoteEvent>(
            if (layer) song.notes.size * 2 else song.notes.size,
        )
        for (ev in song.notes) {
            // 音量归零不生成命令：volume<=0 的 playsound 本就无声，
            // 只白占命令方块。通道/音高/刻越界同样不导出。
            if (ev.channel !in 0..15 || muted[ev.channel] ||
                ev.midi !in 0..127 || ev.gameTick < 0
            ) {
                continue
            }
            if (!ev.volume.isFinite() || ev.volume <= 0.0) {
                droppedZeroVolume++
                continue
            }
            val sound = overrides[ev.channel] ?: ev.sound
            val isDrums = sound == Sound.DRUMS
            val shiftedMidi = if (isDrums) {
                ev.midi
            } else {
                (ev.midi + opt.transpose).coerceIn(0, 127)
            }
            val tick = if (speedFactor == 1.0) {
                ev.gameTick
            } else {
                // gameTick<5 且慢速时 scaled 可为负，钳位
                // 不抛异常中断整份导出（与 iOS 同口径）
                val scaled = (5.0 + (ev.gameTick - 5) / speedFactor)
                    .coerceIn(0.0, 100_000_000.0)
                round(scaled).toInt()
            }
            val volMul = volMuls[ev.channel]
            val volume = if (volMul == 1.0) {
                ev.volume
            } else {
                round(ev.volume * volMul * 100.0) / 100.0
            }
            // 通道音量乘完取整归零同样滤掉并计数
            if (volume <= 0.0) {
                droppedZeroVolume++
                continue
            }
            val pitch = if (isDrums) {
                MidiEngine.drumPitch(ev.midi)
            } else {
                MidiEngine.pitchFor(sound, shiftedMidi)
            }
            val note = if (sound == ev.sound &&
                shiftedMidi == ev.midi && tick == ev.gameTick &&
                volume == ev.volume && pitch == ev.pitch
            ) {
                ev
            } else {
                ev.copy(
                    gameTick = tick,
                    midi = shiftedMidi,
                    sound = sound,
                    volume = volume,
                    pitch = pitch,
                )
            }
            if (!layer || note.sound == Sound.DRUMS ||
                note.sound == opt.layerSound
            ) {
                result.add(note)
                continue
            }
            // 叠加：两条各除 sqrt(2)（能量守恒）；取整归零整对不导出
            val splitVolume = round(volume / sqrt(2.0) * 100.0) / 100.0
            if (splitVolume <= 0.0) {
                droppedZeroVolume++
                continue
            }
            result.add(note.copy(volume = splitVolume))
            result.add(
                note.copy(
                    sound = opt.layerSound,
                    volume = splitVolume,
                    pitch = MidiEngine.pitchFor(opt.layerSound, note.midi),
                ),
            )
        }
        return sortedByTick(result) to droppedZeroVolume
    }

    /** 已按 tick 有序时免排序（O(n) 检查换 O(n log n)），乱序才真排。 */
    private fun sortedByTick(notes: ArrayList<NoteEvent>): List<NoteEvent> {
        for (i in 1 until notes.size) {
            if (notes[i].gameTick < notes[i - 1].gameTick) {
                return notes.sortedBy { it.gameTick }
            }
        }
        return notes
    }

    /**
     * 文件名净化（曲名/存档名 -> 文件名基底）：非法字符与控制字符
     * 换下划线，首尾空格/点去掉（防 ".." 路径穿越与隐藏文件），
     * 按 UTF-8 字节截断防超长文件名，空则回落 fallback。
     */
    fun sanitizeFileBase(raw: String, fallback: String): String {
        val cleaned = raw.map { ch ->
            if (ch in "\\/:*?\"<>|" || ch.code < 0x20 || ch.code == 0x7F) {
                '_'
            } else {
                ch
            }
        }.joinToString("").trim().trim('.', ' ')
        val reserved = setOf(
            "CON", "PRN", "AUX", "NUL",
            "COM1", "COM2", "COM3", "COM4", "COM5",
            "COM6", "COM7", "COM8", "COM9",
            "LPT1", "LPT2", "LPT3", "LPT4", "LPT5",
            "LPT6", "LPT7", "LPT8", "LPT9",
        )
        var out = if (cleaned.uppercase(Locale.US) in reserved) {
            cleaned + "_"
        } else {
            cleaned
        }
        // 基底最多 120 字节，给后缀与扩展名留余量（文件名上限 255）；
        // 一次按字节截取（旧版逐字 dropLast+整串编码，超长名是 O(n^2)）
        out = truncateUtf8(out, 120).trim('.', ' ')
        if (out.isNotBlank()) return out
        val safeFallback = fallback.filter {
            it !in "\\/:*?\"<>|" && it.code >= 0x20 && it.code != 0x7F
        }.trim().trim('.', ' ')
        return safeFallback.ifBlank { "音乐" }
    }

    /** 按 UTF-8 字节上限截断，不拆代理对（不产生半个字符）。 */
    private fun truncateUtf8(s: String, maxBytes: Int): String {
        if (s.toByteArray(Charsets.UTF_8).size <= maxBytes) return s
        val sb = StringBuilder()
        var bytes = 0
        var i = 0
        while (i < s.length) {
            val cp = s.codePointAt(i)
            val n = when {
                cp < 0x80 -> 1
                cp < 0x800 -> 2
                cp < 0x10000 -> 3
                else -> 4
            }
            if (bytes + n > maxBytes) break
            sb.appendCodePoint(cp)
            bytes += n
            i += Character.charCount(cp)
        }
        return sb.toString()
    }

    /** 智能结构名：没手填（空/旧默认「音乐」）按曲名派生
     *  mystructure:<曲名>，逐首模板键不覆盖；手填尊重。 */
    fun effectiveStructureName(opt: ExportOptions): String {
        val raw = opt.structureName.trim()
        if (raw.isNotEmpty() && raw != "mystructure:音乐" &&
            raw != "mystructure:music" && raw != "音乐"
        ) {
            return raw.map { ch ->
                if (ch.isWhitespace() || ch in "/\\" ||
                    ch.code < 0x20 || ch.code == 0x7F
                ) '_' else ch
            }.joinToString("").take(64)
                .trim('.', '_').ifBlank { "mystructure:music" }
        }
        val segment = opt.title.map { ch ->
            if (ch.isWhitespace() || ch in "/\\:" ||
                ch.code < 0x20 || ch.code == 0x7F
            ) '_' else ch
        }.joinToString("").take(48).trim('.', '_')
        return "mystructure:" + segment.ifBlank { "music" }
    }

    /** 名字唯一性规范键：NFKC + lowercase（全角/大小写同名算重名）。 */
    fun normalizedNameKey(raw: String): String =
        java.text.Normalizer.normalize(
            raw, java.text.Normalizer.Form.NFKC,
        ).lowercase(Locale.ROOT)

    /**
     * 结构名手填校验（与 iOS 对齐）：空=智能名；
     * 非空须小写命名空间:名称，名称可中文不含
     * 空格与 /，且命名空间禁用 minecraft（防冒充
     * 原版结构/覆盖原版模板）。
     */
    fun structureNameError(raw: String): String? {
        if (raw.isBlank()) return null
        if (raw != raw.trim()) return "结构名首尾不能有空格"
        val name = raw.trim()
        if (name.length > 64) return "结构名最长 64 个字符"
        val parts = name.split(":")
        if (parts.size != 2 || parts[0].isEmpty() ||
            parts[1].isEmpty()
        ) {
            return "结构名须为 小写命名空间:名称，" +
                "如 mystructure:音乐"
        }
        if (normalizedNameKey(parts[0]) == "minecraft") {
            return "结构名不能用 minecraft 命名空间，" +
                "换成自己的命名空间，如 mystructure:音乐"
        }
        if (!parts[0].all {
                it in 'a'..'z' || it in '0'..'9' ||
                    it == '.' || it == '_' || it == '-'
            }
        ) {
            return "结构名命名空间只能小写字母、数字、._-"
        }
        if (parts[1].any {
                it.isWhitespace() || it == '/' ||
                    it == '\\' || it.code < 0x20 ||
                    it.code == 0x7F
            }
        ) {
            return "结构名名称不能含空格、/ 或控制字符"
        }
        return null
    }

    private fun requireStructureNameValid(opt: ExportOptions) {
        structureNameError(opt.structureName)?.let {
            throw IllegalArgumentException(it)
        }
        structureNameError(
            opt.inventoryPreset.structureName,
        )?.let { throw IllegalArgumentException(it) }
    }

    /**
     * 塔批量背包格位：从基格起按序取空位（跳过
     * 已占用/已分配，36 格内回绕），全批不同格；
     * 超 36 首或空位不足明确报错，不静默同格覆盖。
     */
    fun batchPresetSlots(
        baseSlot: Int, count: Int,
        occupied: Set<Int> = emptySet(),
    ): List<Int> {
        require(count >= 0) { "批量格位数量不合法" }
        if (count > 36) {
            throw IllegalArgumentException(
                "塔批量预置格位超限：$count 首超过背包 " +
                    "36 格，每首一个预置方块放不下；" +
                    "减少勾选或关背包预置再注入。",
            )
        }
        val assigned = mutableListOf<Int>()
        val used = occupied.filter { it in 0..35 }.toMutableSet()
        var step = 0
        while (assigned.size < count && step < 36) {
            val slot = (baseSlot.coerceIn(0, 35) + step) % 36
            step++
            if (used.add(slot)) assigned += slot
        }
        if (assigned.size < count) {
            throw IllegalArgumentException(
                "塔批量预置格位不足：需要 $count 格，" +
                    "背包空位只有 ${assigned.size} 格；" +
                    "清理背包或减少勾选再注入。",
            )
        }
        return assigned
    }

    /** 命令内曲名净化：换行/控制字符会截断 title 命令，换空格；超长截断防命令/NBT 膨胀。 */
    private fun sanitizeCommandTitle(raw: String): String {
        val cleaned = raw.map { ch ->
            if (ch.code < 0x20 || ch.code == 0x7F) ' ' else ch
        }.joinToString("").trim()
        return truncateUtf8(cleaned, 192).trim().ifBlank { "音乐" }
    }


    /** 落盘回执：回读文件实测大小 + SHA-256，界面只报这个，不报内存字节数。 */
    data class FileReceipt(val sizeBytes: Long, val sha256: String) {
        val shortSha: String get() = sha256.take(12)
    }

    private fun sha256Hex(bytes: ByteArray): String =
        MessageDigest.getInstance("SHA-256").digest(bytes)
            .joinToString("") { "%02x".format(it) }

    /** 流式回读文件算回执（大注入包不整读进内存）。 */
    fun receiptOf(file: File): FileReceipt {
        require(file.isFile) { "导出文件不存在，无法回读校验" }
        val digest = MessageDigest.getInstance("SHA-256")
        var total = 0L
        file.inputStream().buffered().use { input ->
            val buffer = ByteArray(64 * 1024)
            while (true) {
                val n = input.read(buffer)
                if (n < 0) break
                digest.update(buffer, 0, n)
                total += n
            }
        }
        require(total > 0) { "导出文件为空，无法回读校验" }
        return FileReceipt(
            total,
            digest.digest().joinToString("") { "%02x".format(it) },
        )
    }

    /**
     * 原子发布已写好的临时文件到目标：发布前回读临时件，
     * 同目录原子改名，发布后回读目标与临时件回执逐项一致
     * 才算成功。失败只删自有临时件；发布后回读不一致时
     * 删刚发布的坏件（不交坏文件）。目标是符号链接直接拒绝，
     * 防改名/写入穿透到链接指向的别的文件。
     */
    fun publishAtomically(
        temp: File,
        target: File,
        checkCancelled: () -> Unit = {},
    ): FileReceipt {
        require(!java.nio.file.Files.isSymbolicLink(target.toPath())) {
            "导出目标是符号链接，已拒绝"
        }
        val parent = target.absoluteFile.parentFile
            ?: throw IllegalArgumentException("导出路径不合法")
        require(temp.absoluteFile.parentFile?.canonicalFile ==
            parent.canonicalFile) { "临时文件与导出目标不在同一目录" }
        val before = receiptOf(temp)
        checkCancelled()
        java.io.RandomAccessFile(temp, "rw").use { it.channel.force(true) }
        try {
            java.nio.file.Files.move(
                temp.toPath(), target.toPath(),
                java.nio.file.StandardCopyOption.ATOMIC_MOVE,
                java.nio.file.StandardCopyOption.REPLACE_EXISTING,
            )
        } catch (_: java.nio.file.AtomicMoveNotSupportedException) {
            java.nio.file.Files.move(
                temp.toPath(), target.toPath(),
                java.nio.file.StandardCopyOption.REPLACE_EXISTING,
            )
        }
        val after = receiptOf(target)
        if (after != before) {
            target.delete()
            throw IllegalStateException("导出回读校验不一致，已删除坏件请重试")
        }
        return after
    }

    /** 字节原子落盘：同目录临时件写满+fsync+回读哈希一致才发布。 */
    fun writeAtomically(
        target: File,
        bytes: ByteArray,
        checkCancelled: () -> Unit = {},
    ): FileReceipt {
        require(bytes.isNotEmpty()) { "导出字节为空" }
        require(!java.nio.file.Files.isSymbolicLink(target.toPath())) {
            "导出目标是符号链接，已拒绝"
        }
        val parent = target.absoluteFile.parentFile
            ?: throw IllegalArgumentException("导出路径不合法")
        parent.mkdirs()
        val temp = File.createTempFile(".ws-export-", ".tmp", parent)
        try {
            checkCancelled()
            FileOutputStream(temp).use { out ->
                out.write(bytes)
                out.channel.force(true)
            }
            require(receiptOf(temp).sha256 == sha256Hex(bytes)) {
                "导出临时件回读哈希不一致，请重试"
            }
            return publishAtomically(temp, target, checkCancelled)
        } catch (e: Throwable) {
            temp.delete()
            throw e
        }
    }

    /** 文件原子拷贝（交保存框的副本）：流式拷贝+双回读哈希一致才发布。 */
    fun copyAtomically(
        source: File,
        target: File,
        checkCancelled: () -> Unit = {},
    ): FileReceipt {
        require(source.isFile && source.length() > 0) {
            "导出缓存已不存在，请重新导出"
        }
        require(!java.nio.file.Files.isSymbolicLink(target.toPath())) {
            "导出目标是符号链接，已拒绝"
        }
        if (target.exists()) {
            require(!java.nio.file.Files.isSameFile(
                source.toPath(), target.toPath(),
            )) { "导出副本与原文件是同一文件，已拒绝" }
        }
        val parent = target.absoluteFile.parentFile
            ?: throw IllegalArgumentException("导出路径不合法")
        parent.mkdirs()
        val temp = File.createTempFile(".ws-copy-", ".tmp", parent)
        try {
            val digest = MessageDigest.getInstance("SHA-256")
            source.inputStream().buffered().use { input ->
                FileOutputStream(temp).use { out ->
                    val buffer = ByteArray(64 * 1024)
                    while (true) {
                        checkCancelled()
                        val n = input.read(buffer)
                        if (n < 0) break
                        digest.update(buffer, 0, n)
                        out.write(buffer, 0, n)
                    }
                    out.channel.force(true)
                }
            }
            val copiedSha = digest.digest()
                .joinToString("") { "%02x".format(it) }
            require(receiptOf(temp).sha256 == copiedSha) {
                "导出副本回读哈希不一致，请重试"
            }
            return publishAtomically(temp, target, checkCancelled)
        } catch (e: Throwable) {
            temp.delete()
            throw e
        }
    }

    private fun soundIdOf(ev: NoteEvent): String =
        if (ev.sound == Sound.DRUMS) MidiEngine.drumSoundId(ev.midi) else ev.sound.id

    private fun fmtVol(v: Double): String {
        val safe = if (v.isFinite()) v.coerceIn(0.0, 1.0) else 0.0
        // 量化后只有 101 个取值，缓存免逐音 String.format
        val quantized = round(safe * 100.0) / 100.0
        return volumeFormatCache.getOrPut(quantized) {
            // 2 位小数去尾零缩短命令：0.85 / 0.5 / 1
            String.format(Locale.US, "%.2f", quantized)
                .trimEnd('0').trimEnd('.')
        }
    }

    private val volumeFormatCache =
        java.util.concurrent.ConcurrentHashMap<Double, String>()

    private fun fmtPitch(ev: NoteEvent): String {
        // 全路径统一基岩域（塔/函数/预览/去重键都经
        // 这里）：直算不折叠，仅超 256 钳顶，非有限/
        // 非正回落 1，鼓同口径，不再抛错或写域外命令。
        val pitch = McPlaysoundScan.sanitizedPitch(ev.pitch)
        if (ev.sound == Sound.DRUMS) {
            return if (pitch == pitch.toLong().toDouble()) {
                pitch.toLong().toString()
            } else pitch.toString()
        }
        // 0.5..2.0 内沿用 3 位小数（存量命令字节不变）；
        // 域外低音 pitch 很小，3 位小数会把相邻半音压成
        // 同值，必须 6 位有效数字保真，高音同理。
        return pitchFormatCache.getOrPut(pitch) {
            if (pitch in 0.5..2.0) {
                String.format(Locale.US, "%.3f", pitch)
                    .trimEnd('0').trimEnd('.')
            } else {
                String.format(Locale.US, "%.6g", pitch)
                    .trimEnd('0').trimEnd('.')
            }
        }
    }

    private val pitchFormatCache = java.util.concurrent.ConcurrentHashMap<Double, String>()

    private fun commandOf(ev: NoteEvent, volume: Double, syntax: CommandSyntax): String {
        // 声源抬到头顶上方（眼高+3*vol）：贴耳发声
        // 移动时声像左右摆，抬高稀释方位角变化，
        // 高度随 vol 缩放保动态（与 iOS 同式）。
        val height = McPlaysoundScan.sourceHeightText(volume)
        return if (syntax == CommandSyntax.INTERNATIONAL) {
            // 国际版基岩当前语法（1.19.50+ execute 重写后）
            "execute as @a at @s positioned ~ ~$height ~ " +
                "run playsound " +
                "note.${soundIdOf(ev)} @s ~ ~ ~ ${fmtVol(volume)} " +
                "${fmtPitch(ev)} ${fmtVol(volume)}"
        } else {
            // 网易版旧语法（真机实测，新 execute as/at/run 静默失败）；
            // 单份发声：每玩家在自己眼高只对 @s 播，禁 playsound @a
            // 嵌套（旧版 N 人在线每人听 N 份叠音）；minvol=vol 不衰减
            "execute @a ~ ~$height ~ playsound " +
                "note.${soundIdOf(ev)} @s ~ ~ ~ " +
                "${fmtVol(volume)} ${fmtPitch(ev)} ${fmtVol(volume)}"
        }
    }

    /**
     * 去重：同一刻同音色同音高只留一条（不同力度也合并，少一个命令方块
     * 就少一次 execute，减卡顿），音量按 Σv 线性叠加封顶 1，
     * 与多条叠响听感一致。返回 (gameTick, command) 列表，保持时间序。
     */
    /** 去重后的一条命令及其代表音符（音量已能量合并）。 */
    private data class DedupedCommand(
        val tick: Int,
        val command: String,
        val note: NoteEvent,
    )

    private fun dedupCommands(
        notes: List<NoteEvent>,
        syntax: CommandSyntax,
        droppedZeroVolume: IntArray? = null,
    ): List<DedupedCommand> {
        val groups = LinkedHashMap<
            Triple<Int, String, String>, Pair<NoteEvent, Double>>(
            min(notes.size, MAX_EXPORT_BLOCKS),
        )
        for (ev in notes) {
            val key = Triple(ev.gameTick, soundIdOf(ev), fmtPitch(ev))
            val existing = groups[key]
            groups[key] = if (existing == null) {
                ev to ev.volume
            } else {
                existing.first to existing.second + ev.volume
            }
        }
        return groups.values.mapNotNull { (ev, energy) ->
            val vol = min(1.0, round(energy * 100.0) / 100.0)
            // 合并取整后音量归零的命令不导出并计数
            if (vol <= 0.0) {
                if (droppedZeroVolume != null) {
                    droppedZeroVolume[0]++
                }
                null
            } else {
                DedupedCommand(
                    ev.gameTick,
                    commandOf(ev, vol, syntax),
                    ev.copy(volume = vol),
                )
            }
        }
    }

    /** 当前曲目直导函数：去重后 (tick, playsound命令) 列表。 */
    fun functionEvents(
        song: MidiSong,
        opt: ExportOptions,
    ): List<Pair<Int, String>> =
        functionEventsWithStats(song, opt).first

    /** 同 functionEvents，另报 vol=0 丢弃总数。 */
    fun functionEventsWithStats(
        song: MidiSong,
        opt: ExportOptions,
    ): Pair<List<Pair<Int, String>>, Int> {
        val (notes, dropped) =
            effectiveNotesWithStats(song, opt)
        val dedupDropped = IntArray(1)
        val events = dedupCommands(
            notes, opt.syntax, dedupDropped,
        ).map { it.tick to it.command }
        return events to (dropped + dedupDropped[0])
    }

    private fun buildBlocks(song: MidiSong, opt: ExportOptions): List<CmdBlock> {
        val notes = effectiveNotes(song, opt)
        val commands = dedupCommands(notes, opt.syntax)
        val blocks = ArrayList<CmdBlock>(commands.size + 3)
        // 先关命令输出再播，减少每条命令的输出记录开销（减卡顿）
        blocks.add(
            CmdBlock(
                "minecraft:command_block",
                if (opt.syntax == CommandSyntax.INTERNATIONAL) {
                    "gamerule commandblockoutput false"
                } else {
                    "gamerule commandBlockOutput false"
                },
                0, 0, 0,
            ),
        )
        blocks.add(
            CmdBlock(
                "minecraft:chain_command_block",
                "title @a title ♪ ${sanitizeCommandTitle(opt.title)} ♪",
                1, 2, 0,
            ),
        )
        var prev = 0
        for (cmd in commands) {
            require(cmd.tick >= prev && cmd.tick <= Int.MAX_VALUE - 60) {
                "游戏刻异常（${cmd.tick}），无法导出"
            }
            blocks.add(
                CmdBlock(
                    "minecraft:chain_command_block", cmd.command,
                    1, 2, cmd.tick - prev, note = cmd.note,
                ),
            )
            prev = cmd.tick
        }
        val end = (commands.lastOrNull()?.tick ?: 0) + 30
        blocks.add(
            CmdBlock(
                "minecraft:chain_command_block",
                "title @a actionbar ♪ 播放结束 ♪", 1, 2, end - prev,
            ),
        )
        return blocks
    }


    /**
     * 构建模拟数据（26.4.0 MC 模拟器）：复用 buildBlocks 的命令链与
     * layoutPositions 的真实坐标，模拟看到的塔 = 导出的塔。
     * 音符按 dedupCommands 同一去重键合并（同刻同音色同音高留一条，
     * 音量能量叠加封顶 1），逐块挂到对应命令块上供发声。
     */
    fun buildSimulation(song: MidiSong, opt: ExportOptions): Simulation {
        // 单遍同源：命令块自带去重代表音符，不再第二遍
        // effectiveNotes+分组重算（旧版双遍且靠下标对齐，
        // 口径一漂移模拟音符就与命令块错位）。
        val blocks = buildBlocks(song, opt)
        val (positions, button, size) = layoutPositions(blocks.size, opt)
        var tick = 0
        val simBlocks = blocks.mapIndexed { i, block ->
            tick += block.delay
            val pos = positions[i]
            SimBlock(
                index = i, x = pos.x, y = pos.y, z = pos.z,
                blockName = block.blockName, command = block.command,
                tick = tick,
                notes = block.note?.let { listOf(it) } ?: emptyList(),
            )
        }
        return Simulation(
            blocks = simBlocks,
            buttonX = button.x, buttonY = button.y, buttonZ = button.z,
            sizeX = size[0], sizeY = size[1], sizeZ = size[2],
            totalTicks = tick,
            syntax = opt.syntax, layout = opt.layout,
        )
    }

    /**
     * 螺旋塔高：每升 1 格正好放 s 个块（s-1 步横移 + 1 步上升），
     * 高 = ceil(blocks / s)，小曲因按钮占 y=1 至少 2。
     */
    private fun spiralHeight(blocks: Int, side: Int): Int =
        maxOf(2, (blocks + side - 1) / side)

    /** 塔高不超过上限所需的最小边长（螺旋取偶数与界面口径一致）。 */
    private fun minSideForTower(blocks: Int, layout: LayoutKind): Int =
        if (layout == LayoutKind.SPIRAL) {
            // ceil(blocks / 246) 再向上取偶数，至少 8
            val need = (blocks + MAX_TOWER_HEIGHT - 1) / MAX_TOWER_HEIGHT
            maxOf(8, if (need % 2 == 0) need else need + 1)
        } else {
            var s = 2
            while ((blocks + s * s - 1) / (s * s) > MAX_TOWER_HEIGHT) s += 2
            s
        }

    /**
     * 实际布局边长：用户/自动边长太小会让长曲塔高超限必失败时，
     * 自动放大到塔高 <= 上限（估算与布局共用，界面显示的尺寸
     * 即实际导出尺寸，不再出现估算能过、导出报错）。
     */
    fun effectiveSide(blocks: Int, opt: ExportOptions): Int {
        val chosen = opt.side.coerceAtLeast(2)
        val adjusted = if (opt.layout == LayoutKind.DENSE &&
            chosen % 2 != 0
        ) {
            chosen + 1
        } else {
            chosen
        }
        return maxOf(adjusted, minSideForTower(blocks, opt.layout))
    }

    /**
     * 自动边长：紧凑目标高度不超过约 20 层（与 Python 版一致）；
     * 螺旋默认 8，长曲按块数放大到塔高 <= 上限（旧版固定 8，
     * 超约 1968 块必超高失败）。
     */
    fun autoSide(blocks: Int, layout: LayoutKind): Int {
        if (layout == LayoutKind.SPIRAL) {
            return minSideForTower(blocks, layout)
        }
        for (s in intArrayOf(8, 12, 16, 20, 24, 32)) {
            if ((blocks + s * s - 1) / (s * s) <= 20) return s
        }
        return maxOf(32, minSideForTower(blocks, layout))
    }

    /**
     * 分配前上限校验（估算与布局共用，口径一致）：块数与预测结构
     * 体积超限直接报错，不等 ArrayList/IntArray 分配时 OOM。
     * 返回实际边长。螺旋长曲请改紧凑满铺（体积约等于块数）。
     */
    private fun checkLayoutLimits(count: Int, opt: ExportOptions): Int {
        require(count in 1..MAX_EXPORT_BLOCKS) {
            "命令块 $count 个，超过上限 $MAX_EXPORT_BLOCKS 个，" +
                "继续导出会内存不足。请删减音符/关叠加，或拆分曲目后重试。"
        }
        val s = effectiveSide(count, opt)
        require(s in 2..2048) { "布局边长 $s 不合理，无法导出" }
        val sizeY = if (opt.layout == LayoutKind.DENSE) {
            (count + s * s - 1) / (s * s)
        } else {
            spiralHeight(count, s)
        }
        val sizeZ = if (opt.layout == LayoutKind.DENSE) s + 1 else s
        val volume = s.toLong() * sizeY * sizeZ
        require(volume <= MAX_STRUCTURE_VOLUME) {
            "结构体积 ${s}×$sizeY×$sizeZ=$volume 格，超过上限 " +
                "$MAX_STRUCTURE_VOLUME 格，继续导出会内存不足。" +
                if (opt.layout == LayoutKind.SPIRAL) {
                    "螺旋布局长曲占地随块数平方膨胀，请换紧凑满铺布局后重试。"
                } else {
                    "请删减音符或拆分曲目后重试。"
                }
        }
        return s
    }

    private fun layoutPositions(count: Int, opt: ExportOptions): Triple<List<Pos>, Pos, IntArray> {
        // 长曲自动放大边长，塔高必 <= 上限，不再导出时才失败；
        // 分配 positions 前先过块数/体积上限（防螺旋长曲 OOM）
        val s = checkLayoutLimits(count, opt)
        val positions = ArrayList<Pos>(count)
        val button: Pos
        val size: IntArray
        if (opt.layout == LayoutKind.DENSE) {
            require(s % 2 == 0) { "紧凑布局边长必须是偶数" }
            // 蛇形满铺纯下标推导，不逐层/逐行分配顺序数组
            val perLayer = s * s
            for (index in 0 until count) {
                val y = index / perLayer
                val inLayer = index % perLayer
                val rowIdx = inLayer / s
                val colIdx = inLayer % s
                val z = if (y % 2 == 0) rowIdx else s - 1 - rowIdx
                val x = if (rowIdx % 2 == 0) colIdx else s - 1 - colIdx
                positions.add(Pos(x, y, z + 1))
            }
            button = Pos(0, 0, 0) // 北面侧挂按钮
            size = intArrayOf(s, (count - 1) / perLayer + 1, s + 1)
        } else {
            var x = 0
            var y = 0
            var z = s - 1
            positions.add(Pos(x, y, z))
            val dirs = arrayOf(1 to 0, 0 to -1, -1 to 0, 0 to 1)
            var run = 0
            while (positions.size < count) {
                val (dx, dz) = dirs[run % 4]
                var step = 0
                while (step < s - 1 && positions.size < count) {
                    x += dx; z += dz
                    positions.add(Pos(x, y, z))
                    step++
                }
                if (positions.size >= count) break
                y++
                positions.add(Pos(x, y, z))
                run++
            }
            button = Pos(positions[0].x, positions[0].y + 1, positions[0].z)
            // 按钮在首块上方一格（y=1）：小曲全在 y=0 时 sizeY 必须
            // 至少 2，否则按钮索引越出结构体积、折回覆盖第 2 个命令方块。
            // 螺旋 y 单调上升，末块即最高，免全量 maxOf 扫描
            size = intArrayOf(
                s,
                maxOf(2, positions.last().y + 1),
                s,
            )
        }
        // 塔高上限：超世界高度会被游戏静默截断，明确报错并给改法。
        require(size[1] <= MAX_TOWER_HEIGHT) {
            "塔高 ${size[1]} 格，超过上限 $MAX_TOWER_HEIGHT 格" +
                "（世界高度限制，塔底 y=10 时顶层不能超过 y=255），" +
                "继续导出塔顶会被游戏截断、命令链断裂。" +
                "请加大占地边长，或换紧凑满铺布局后重试。"
        }
        // 自检：不重叠、相邻、按钮不占位且在结构体积内
        require(
            button.x in 0 until size[0] &&
                button.y in 0 until size[1] &&
                button.z in 0 until size[2],
        ) { "按钮位置超出结构范围" }
        val occupied = positions.toHashSet()
        require(occupied.size == count) { "布局位置重叠" }
        for (i in 0 until count - 1) {
            val a = positions[i]; val b = positions[i + 1]
            val dist = kotlin.math.abs(b.x - a.x) + kotlin.math.abs(b.y - a.y) + kotlin.math.abs(b.z - a.z)
            require(dist == 1) { "布局路径不相邻" }
        }
        require(button !in occupied) { "按钮位置冲突" }
        return Triple(positions, button, size)
    }

    /**
     * 计数型去重（估算专用）：与 [dedupCommands] 同一去重键
     * （gameTick/音色/音高）+ 能量合并口径计数，不拼命令串、
     * 不存音符——长曲估算不再为数个数生成十几万条命令。
     * 有效组超过 [MAX_EXPORT_BLOCKS] 立即早停返回封顶计数
     * （>上限已足够界面拦截，不必数完整首）。
     */
    private fun countDeduped(notes: List<NoteEvent>): Int {
        // 与 dedupCommands 同键同能量口径（合并音量取整归零的不计，
        // 有效判定逐字同式不用近似，浮点边缘不差组），但不拼命令串；
        // 有效组超上限立即早停封顶，超限曲不再全曲扫描。
        val energy = HashMap<Triple<Int, String, String>, Double>(
            min(notes.size, MAX_EXPORT_BLOCKS),
        )
        var live = 0
        fun isLive(e: Double): Boolean =
            min(1.0, round(e * 100.0) / 100.0) > 0.0
        for (ev in notes) {
            val key = Triple(ev.gameTick, soundIdOf(ev), fmtPitch(ev))
            val before = energy[key] ?: 0.0
            val after = before + ev.volume
            energy[key] = after
            if (!isLive(before) && isLive(after)) {
                live += 1
                if (live > MAX_EXPORT_BLOCKS) return live
            }
        }
        return live
    }

    /**
     * 廉价估算：计数型去重 + 尺寸公式，不生成结构/命令串
     * （界面 remember 同步调用）。块数 >150k 或结构体积
     * >8M 都不抛错：返回数字 + [Estimate.overLimit] 标记与
     * 原因，界面据此拦截/提示换布局（旧版体积超限抛错，
     * 界面只剩「估算失败」误报）；真导出仍由
     * layoutPositions 的 checkLayoutLimits 硬拦。
     */
    fun estimate(song: MidiSong, opt: ExportOptions): Estimate {
        val events = countDeduped(effectiveNotes(song, opt))
        // 未叠加命令数（界面显示「叠加 +X」）；未开叠加时与 events 相同，
        // 不重复算一遍去重
        val baseEvents = if (opt.layerEnabled &&
            opt.layerSound != Sound.DRUMS) {
            countDeduped(
                effectiveNotes(song, opt.copy(layerEnabled = false)),
            )
        } else {
            events
        }
        return estimateFromCounts(events, baseEvents, opt)
    }

    /** 已有去重计数时只算尺寸/超限（换边长不重数全曲）。 */
    fun estimateFromCounts(
        events: Int,
        baseEvents: Int,
        opt: ExportOptions,
    ): Estimate {
        val blocks = events + 3
        val s = effectiveSide(blocks, opt)
        val size = if (opt.layout == LayoutKind.DENSE) {
            intArrayOf(s, (blocks + s * s - 1) / (s * s), s + 1)
        } else {
            intArrayOf(s, spiralHeight(blocks, s), s)
        }
        val volume = size[0].toLong() * size[1] * size[2]
        val reasons = mutableListOf<String>()
        if (blocks > MAX_EXPORT_BLOCKS) {
            reasons += "命令块超过 $MAX_EXPORT_BLOCKS 上限"
        }
        if (volume > MAX_STRUCTURE_VOLUME) {
            reasons += "结构体积 ${size[0]}×${size[1]}×${size[2]}" +
                "=$volume 格，超过上限 $MAX_STRUCTURE_VOLUME 格" +
                if (opt.layout == LayoutKind.SPIRAL) {
                    "，螺旋布局长曲请换紧凑满铺"
                } else {
                    "，请删减音符或拆分曲目"
                }
        }
        // 塔高超限同样进 overLimit（与 iOS limitError 同口径）：
        // effectiveSide 已自动放大边长，仍超高只剩边长封顶等极端，
        // 界面提前拦截，不等真导出才报错。
        if (size[1] > MAX_TOWER_HEIGHT) {
            reasons += "塔高 ${size[1]} 格，超过上限 $MAX_TOWER_HEIGHT 格" +
                "，请加大占地边长或换紧凑满铺"
        }
        return Estimate(
            blocks, size[0], size[1], size[2], events, baseEvents,
            overLimit = reasons.isNotEmpty(),
            overLimitReason = reasons.joinToString("；")
                .ifBlank { null },
        )
    }

    /** 工坊预览一包：估算+命令样例+密度+实际边长，同源一遍算完。 */
    data class WorkshopPreviewData(
        val estimate: Estimate,
        val side: Int,
        val samples: List<String>,
        val density: List<Float>,
    )

    /**
     * 预览数据单遍：effectiveNotes 只算一次（叠加时另算未叠加计数），
     * 估算/样例/密度共用同一批音符；自动边长由块数推导后只重算
     * 尺寸公式。旧界面流程估算×2+样例+密度最多六遍全曲变换，
     * 滑杆拖动时叠排队烧 CPU。超限保留真块数走界面拦截，
     * 不 autoSide 到非法边长把估算打成失败误报。
     */
    fun workshopPreview(
        song: MidiSong,
        opt: ExportOptions,
        autoSideEnabled: Boolean,
    ): WorkshopPreviewData {
        val notes = effectiveNotes(song, opt)
        val events = countDeduped(notes)
        val baseEvents = if (opt.layerEnabled &&
            opt.layerSound != Sound.DRUMS) {
            countDeduped(
                effectiveNotes(song, opt.copy(layerEnabled = false)),
            )
        } else {
            events
        }
        val blocks = events + 3
        val side = if (autoSideEnabled && blocks <= MAX_EXPORT_BLOCKS) {
            autoSide(blocks, opt.layout)
        } else {
            opt.side
        }
        val effectiveOpt = if (side == opt.side) opt else opt.copy(side = side)
        return WorkshopPreviewData(
            estimate = estimateFromCounts(events, baseEvents, effectiveOpt),
            side = side,
            samples = commandPreviewFromNotes(notes, opt),
            density = noteDensityFromNotes(notes),
        )
    }

    /** 导出前真实命令样例（与正式导出同一去重/语法口径）。 */
    fun commandPreview(song: MidiSong, opt: ExportOptions, limit: Int = 5): List<String> =
        commandPreviewFromNotes(effectiveNotes(song, opt), opt, limit)

    /**
     * 样例只需前 limit 条：音符已按 tick 有序，攒够 limit 个已定稿
     * （后续音符 tick 更大、不再并入）的有效组即停，长曲样例
     * 不再全曲去重拼串（与 iOS commandPreview 同口径）。
     */
    private fun commandPreviewFromNotes(
        notes: List<NoteEvent>,
        opt: ExportOptions,
        limit: Int = 5,
    ): List<String> {
        val head = if (opt.syntax == CommandSyntax.INTERNATIONAL) {
            "gamerule commandblockoutput false"
        } else {
            "gamerule commandBlockOutput false"
        }
        if (limit <= 0) return emptyList()
        val order = ArrayList<Triple<Int, String, String>>()
        val groups = HashMap<
            Triple<Int, String, String>, Pair<NoteEvent, Double>>()
        var finalizedLive = 0
        var finalizeIndex = 0
        for (ev in notes) {
            while (finalizeIndex < order.size &&
                order[finalizeIndex].first < ev.gameTick
            ) {
                val group = groups[order[finalizeIndex]]
                if (group != null) {
                    val vol = min(
                        1.0,
                        round(group.second * 100.0) / 100.0,
                    )
                    if (vol > 0.0) finalizedLive += 1
                }
                finalizeIndex += 1
            }
            if (finalizedLive >= limit) break
            val key = Triple(ev.gameTick, soundIdOf(ev), fmtPitch(ev))
            val existing = groups[key]
            if (existing == null) {
                groups[key] = ev to ev.volume
                order.add(key)
            } else {
                groups[key] =
                    existing.first to existing.second + ev.volume
            }
        }
        val commands = order.mapNotNull { key ->
            val (ev, energy) = groups[key] ?: return@mapNotNull null
            val vol = min(1.0, round(energy * 100.0) / 100.0)
            if (vol <= 0.0) null else commandOf(ev, vol, opt.syntax)
        }
        return listOf(head) + commands.take(limit)
    }

    /** 音符密度分桶（0..1，预览条用）：按游戏刻等分 bucketCount 段。 */
    fun noteDensity(song: MidiSong, opt: ExportOptions, bucketCount: Int = 48): List<Float> =
        noteDensityFromNotes(effectiveNotes(song, opt), bucketCount)

    private fun noteDensityFromNotes(
        notes: List<NoteEvent>,
        bucketCount: Int = 48,
    ): List<Float> {
        if (notes.isEmpty() || bucketCount <= 0) return List(maxOf(1, bucketCount)) { 0f }
        val maxTick = maxOf(1, notes.maxOf { it.gameTick })
        val buckets = FloatArray(bucketCount)
        for (ev in notes) {
            val idx = ((ev.gameTick.toLong() * bucketCount) / (maxTick + 1L))
                .toInt().coerceIn(0, bucketCount - 1)
            buckets[idx] += 1f
        }
        val peak = maxOf(1f, buckets.max())
        return buckets.map { it / peak }
    }

    // ---------- 小端 NBT 写入（自有扩容缓冲，避免逐字节同步写） ----------
    private class NbtWriter(initialCapacity: Int = 8192) {
        private var buf = ByteArray(initialCapacity)
        private var len = 0

        private fun ensure(extra: Int) {
            if (len + extra > buf.size) {
                var cap = buf.size * 2
                while (cap < len + extra) cap *= 2
                buf = buf.copyOf(cap)
            }
        }

        fun raw(b: ByteArray) {
            ensure(b.size)
            b.copyInto(buf, len)
            len += b.size
        }

        fun byte(v: Int) {
            ensure(1)
            buf[len++] = v.toByte()
        }

        fun shortLE(v: Int) {
            ensure(2)
            buf[len++] = v.toByte()
            buf[len++] = (v shr 8).toByte()
        }

        fun intLE(v: Int) {
            ensure(4)
            buf[len++] = v.toByte()
            buf[len++] = (v shr 8).toByte()
            buf[len++] = (v shr 16).toByte()
            buf[len++] = (v shr 24).toByte()
        }

        fun longLE(v: Long) {
            ensure(8)
            for (i in 0..7) buf[len++] = (v shr (8 * i)).toByte()
        }

        fun name(s: String) {
            val b = s.toByteArray(Charsets.UTF_8)
            // NBT 字符串长度是 2 字节：超限旧版静默回绕写坏存档，改为抛错
            require(b.size <= 0xFFFF) {
                "NBT 字符串过长（${b.size} 字节，上限 65535），无法导出"
            }
            shortLE(b.size)
            raw(b)
        }

        /** 字段名（长度+UTF-8）缓存：命令方块实体字段名每块重复，缓存后只拷贝。 */
        private fun fieldName(n: String) {
            raw(nameCache.getOrPut(n) {
                val b = n.toByteArray(Charsets.UTF_8)
                require(b.size <= 0xFFFF) {
                    "NBT 字段名过长（${b.size} 字节，上限 65535），无法导出"
                }
                val out = ByteArray(2 + b.size)
                out[0] = b.size.toByte()
                out[1] = (b.size shr 8).toByte()
                b.copyInto(out, 2)
                out
            })
        }

        fun floatRaw(v: Float) { intLE(v.toRawBits()) }
        fun tByte(n: String, v: Int) { byte(1); fieldName(n); byte(v) }
        fun tShort(n: String, v: Int) { byte(2); fieldName(n); shortLE(v) }
        fun tInt(n: String, v: Int) { byte(3); fieldName(n); intLE(v) }
        fun tFloat(n: String, v: Float) { byte(5); fieldName(n); floatRaw(v) }
        /** list 字段头：类型 9 + 字段名 + 元素类型 + 元素个数，元素随后逐个写。 */
        fun listStart(n: String, elemType: Int, count: Int) {
            byte(9); fieldName(n); byte(elemType); intLE(count)
        }
        fun tLong(n: String, v: Long) { byte(4); fieldName(n); longLE(v) }
        fun tStr(n: String, v: String) { byte(8); fieldName(n); name(v) }
        fun tListStr(n: String, vals: List<String>) {
            byte(9); fieldName(n); byte(8); intLE(vals.size)
            for (v in vals) name(v)
        }
        fun tListInt(n: String, vals: IntArray) {
            byte(9); fieldName(n); byte(3); intLE(vals.size)
            for (v in vals) intLE(v)
        }
        fun compoundStart(n: String) { byte(10); if (n.isEmpty()) shortLE(0) else fieldName(n) }
        fun compoundEnd() { byte(0) }
        fun bytes(): ByteArray = buf.copyOf(len)

        companion object {
            private val nameCache = java.util.concurrent.ConcurrentHashMap<String, ByteArray>()
        }
    }

    fun buildStructure(
        song: MidiSong,
        opt: ExportOptions,
        onProgress: ExportProgress,
        checkCancelled: () -> Unit = {},
    ): ByteArray {
        requireStructureNameValid(opt)
        onProgress(0.02f, "生成命令链…")
        val blocks = buildBlocks(song, opt)
        checkCancelled()
        return buildStructureFromBlocks(blocks, opt, onProgress, checkCancelled, 0.05f, 1f)
    }

    /** 已有命令块时直接生成结构，避免重复 buildBlocks（mcworld 兜底模板复用）。 */
    private fun buildStructureFromBlocks(
        blocks: List<CmdBlock>,
        opt: ExportOptions,
        onProgress: ExportProgress,
        checkCancelled: () -> Unit,
        from: Float,
        to: Float,
    ): ByteArray {
        fun prog(f: Float, stage: String) = onProgress(from + (to - from) * f, stage)
        prog(0.05f, "布局命令方块塔…")
        val (positions, button, size) = layoutPositions(blocks.size, opt)
        val (sx, sy, sz) = Triple(size[0], size[1], size[2])
        val buttonFacing = if (opt.layout == LayoutKind.DENSE) 2 else 1

        // 朝向 when 直算、调色板键打包 Int（种类*8+朝向）：
        // 旧版逐块分配 Triple 查表 + Pair 键，十万块纯开销。
        val facings = IntArray(blocks.size) { i ->
            if (i + 1 >= blocks.size) {
                5
            } else {
                val a = positions[i]; val b = positions[i + 1]
                when {
                    b.y - a.y == 1 -> 1
                    b.z - a.z == -1 -> 2
                    b.z - a.z == 1 -> 3
                    b.x - a.x == -1 -> 4
                    else -> 5
                }
            }
        }

        val palette = ArrayList<Pair<String, Int>>()
        val paletteIndex = HashMap<Int, Int>()
        fun paletteId(blockName: String, facing: Int): Int {
            val kind = when (blockName) {
                "minecraft:command_block" -> 0
                "minecraft:chain_command_block" -> 1
                "minecraft:stone_button" -> 2
                else -> -1
            }
            if (kind < 0) {
                val existing = palette.indexOfFirst {
                    it.first == blockName && it.second == facing
                }
                if (existing >= 0) return existing
                palette.add(blockName to facing)
                return palette.size - 1
            }
            return paletteIndex.getOrPut(kind * 8 + facing) {
                palette.add(blockName to facing)
                palette.size - 1
            }
        }

        fun idxOf(p: Pos): Int = p.x * sy * sz + p.y * sz + p.z
        val indices = IntArray(sx * sy * sz) { -1 }
        val bpd = NbtWriter(blocks.size * 320)
        blocks.forEachIndexed { i, block ->
            val p = positions[i]
            indices[idxOf(p)] = paletteId(block.blockName, facings[i])
            // block_entity_data（字段照幻想市现有命令方块抄写）
            bpd.compoundStart(idxOf(p).toString())
            bpd.compoundStart("block_entity_data")
            bpd.tStr("Command", block.command)
            bpd.tStr("CustomName", "")
            bpd.tByte("ExecuteOnFirstTick", 0)
            bpd.tInt("LPCommandMode", block.lpMode)
            bpd.tByte("LPCondionalMode", 0)
            bpd.tByte("LPRedstoneMode", if (block.auto != 0) 0 else 1)
            bpd.tLong("LastExecution", 0)
            bpd.tStr("LastOutput", "")
            bpd.tListStr("LastOutputParams", emptyList())
            bpd.tInt("SuccessCount", 0)
            bpd.tInt("TickDelay", block.delay)
            bpd.tByte("TrackOutput", 0) // 不记录输出，减卡顿
            bpd.tInt("Version", 19)
            bpd.tByte("auto", block.auto)
            bpd.tByte("conditionMet", 1)
            bpd.tByte("conditionalMode", 0)
            bpd.tStr("id", "CommandBlock")
            bpd.tByte("isMovable", 1)
            bpd.tByte("powered", 0)
            bpd.tInt("x", p.x); bpd.tInt("y", p.y); bpd.tInt("z", p.z)
            bpd.compoundEnd()
            bpd.compoundEnd()
            if (i % 2000 == 1999) {
                checkCancelled()
                prog(0.1f + 0.6f * (i + 1) / blocks.size, "写入方块实体 ${i + 1}/${blocks.size}…")
            }
        }
        indices[idxOf(button)] = paletteId("minecraft:stone_button", buttonFacing)
        prog(0.72f, "组装结构 NBT…")

        val w = NbtWriter()
        w.compoundStart("")
        w.tInt("format_version", 1)
        w.tListInt("size", size)
        w.compoundStart("structure")
        // block_indices: 两层 int list
        w.byte(9); w.name("block_indices"); w.byte(9); w.intLE(2)
        w.byte(3); w.intLE(indices.size)
        for (v in indices) w.intLE(v)
        w.byte(3); w.intLE(indices.size)
        for (i in indices.indices) w.intLE(-1)
        // entities: 空 compound list
        w.byte(9); w.name("entities"); w.byte(10); w.intLE(0)
        w.compoundStart("palette")
        w.compoundStart("default")
        w.byte(9); w.name("block_palette"); w.byte(10); w.intLE(palette.size)
        for ((blockName, facing) in palette) {
            w.tStr("name", blockName)
            w.compoundStart("states")
            if (blockName == "minecraft:stone_button") {
                w.tByte("button_pressed_bit", 0)
            } else {
                w.tByte("conditional_bit", 0)
            }
            w.tInt("facing_direction", facing)
            w.compoundEnd()
            w.tInt("val", 1)
            w.tInt("version", 17959425)
            w.compoundEnd()
        }
        w.compoundStart("block_position_data")
        w.raw(bpd.bytes())
        w.compoundEnd() // block_position_data
        w.compoundEnd() // default
        w.compoundEnd() // palette
        w.compoundEnd() // structure
        w.tListInt(
            "structure_world_origin",
            if (opt.towerOriginCustom) {
                intArrayOf(opt.towerX, opt.towerY, opt.towerZ)
            } else {
                intArrayOf(0, 0, 0)
            },
        )
        w.compoundEnd() // root
        prog(0.9f, "回读校验结构…")
        val bytes = w.bytes()
        verifyStructure(bytes, blocks.size, size)
        prog(1f, "结构生成完成")
        return bytes
    }

    /** 回读校验（流式跳读，不建 Map）：核对 size 与方块实体数，大曲也不慢。 */
    private fun verifyStructure(bytes: ByteArray, expectedBlocks: Int, expectedSize: IntArray) {
        val (sizeList, entityCount) = NbtReader(bytes).scanStructure()
        require(sizeList == expectedSize.toList()) { "结构 size 回读不一致" }
        require(entityCount == expectedBlocks) {
            "方块实体数回读不一致: $entityCount != $expectedBlocks"
        }
    }

    // ---------- 背包预置方块 ----------
    // 玩家记录键。level.dat 模板没有 Player，基岩版本地玩家在 LevelDB 里。
    private val LOCAL_PLAYER_KEY = "~local_player".toByteArray(Charsets.UTF_8)

    // 物品 Block.version 样本值（真实存档背包物品抄录）。
    private const val ITEM_BLOCK_VERSION = 18168865

    /**
     * 写一个背包物品 compound 的字段与结束标记（不写类型和字段名，
     * 供 list 元素直接使用）。字段顺序照真实存档样本：
     * Block、Count、Damage、Name、Slot、WasPickedUp，结构方块的 tag 在最后。
     */
    private fun writePresetItem(w: NbtWriter, opt: ExportOptions, est: Estimate?) {
        val preset = opt.inventoryPreset
        val slot = preset.slot.coerceIn(0, 35)
        val count = preset.count.coerceIn(1, 64)
        w.compoundStart("Block")
        w.tStr("name", preset.blockId)
        w.compoundStart("states")
        when (preset.blockId) {
            "minecraft:structure_block" ->
                w.tStr("structure_block_type", "load")
            "minecraft:command_block",
            "minecraft:chain_command_block",
            "minecraft:repeating_command_block" -> {
                w.tByte("conditional_bit", 0)
                w.tInt("facing_direction", 0)
            }
            "minecraft:light_block" -> w.tInt("block_light_level", 15)
            else -> Unit // 屏障等其余方块 states 为空
        }
        w.compoundEnd() // states
        w.tShort("val", 0)
        w.tInt("version", ITEM_BLOCK_VERSION)
        w.compoundEnd() // Block
        w.tByte("Count", count)
        w.tShort("Damage", 0)
        w.tStr("Name", preset.blockId)
        w.tByte("Slot", slot)
        w.tByte("WasPickedUp", 0)
        if (preset.blockId == "minecraft:structure_block") {
            // 预设成加载模式：结构名与尺寸填好，进游戏放下即可加载塔。
            w.compoundStart("tag")
            w.tByte("animationMode", 0)
            w.tFloat("animationSeconds", 0f)
            w.tInt("data", 2)
            w.tStr("dataField", "")
            w.tByte("ignoreEntities", 0)
            w.tFloat("integrity", 100f)
            w.tByte("isPowered", 0)
            w.tByte("mirror", 0)
            w.tInt("redstoneSaveMode", 0)
            w.tByte("removeBlocks", 0)
            w.tByte("rotation", 0)
            w.tLong("seed", 0)
            w.tByte("showBoundingBox", 1)
            w.tStr(
                "structureName",
                preset.structureName.ifBlank { effectiveStructureName(opt) },
            )
            w.tInt("xStructureOffset", 0)
            w.tInt("yStructureOffset", 0)
            w.tInt("zStructureOffset", 0)
            w.tInt("xStructureSize", est?.sizeX ?: 0)
            w.tInt("yStructureSize", est?.sizeY ?: 0)
            w.tInt("zStructureSize", est?.sizeZ ?: 0)
            w.compoundEnd() // tag
        }
        w.compoundEnd() // item
    }

    /** 空物品 compound 字段与结束标记；slot 为 null 时不写 Slot（盔甲/主副手）。 */
    private fun writeEmptyItem(w: NbtWriter, slot: Int?) {
        w.tByte("Count", 0)
        w.tShort("Damage", 0)
        w.tStr("Name", "")
        if (slot != null) w.tByte("Slot", slot)
        w.tByte("WasPickedUp", 0)
        w.compoundEnd()
    }

    /** 36 格背包 list 字段：空位加指定格替换为预置方块。 */
    private fun writeInventoryList(w: NbtWriter, song: MidiSong, opt: ExportOptions) {
        val slot = opt.inventoryPreset.slot.coerceIn(0, 35)
        val est = if (opt.inventoryPreset.blockId == "minecraft:structure_block") {
            estimate(song, opt)
        } else null
        w.listStart("Inventory", 10, 36)
        for (i in 0 until 36) {
            if (i == slot) writePresetItem(w, opt, est) else writeEmptyItem(w, i)
        }
    }

    /**
     * 合成默认玩家 NBT（新鲜存档没有玩家记录、注入存档找不到玩家时用）：
     * 创造模式、出生点上方、背包带预置方块，其余给游戏能接受的最小字段集。
     */
    private fun buildDefaultPlayer(song: MidiSong, opt: ExportOptions): ByteArray {
        val slot = opt.inventoryPreset.slot.coerceIn(0, 35)
        val w = NbtWriter(4096)
        w.compoundStart("")
        w.tShort("Air", 300)
        w.listStart("Armor", 10, 5)
        repeat(5) { writeEmptyItem(w, null) }
        w.listStart("Attributes", 10, 1)
        w.tFloat("Base", 20f)
        w.tFloat("Current", 20f)
        w.tFloat("DefaultMax", 20f)
        w.tFloat("DefaultMin", 0f)
        w.tFloat("Max", 20f)
        w.tFloat("Min", 0f)
        w.tStr("Name", "minecraft:health")
        w.compoundEnd() // Attributes[0]
        w.tInt("DimensionId", 0)
        w.listStart("EnderChestInventory", 10, 27)
        for (i in 0 until 27) writeEmptyItem(w, i)
        w.tFloat("FallDistance", 0f)
        writeInventoryList(w, song, opt)
        w.listStart("Mainhand", 10, 1)
        writeEmptyItem(w, null)
        w.tByte("OnGround", 1)
        w.listStart("Offhand", 10, 1)
        writeEmptyItem(w, null)
        w.tInt("PlayerGameMode", 1)
        w.listStart("Pos", 5, 3)
        w.floatRaw(0.5f); w.floatRaw(10f); w.floatRaw(0.5f)
        w.listStart("Rotation", 5, 2)
        w.floatRaw(0f); w.floatRaw(0f)
        w.tInt("SelectedInventorySlot", if (slot < 9) slot else 0)
        w.tInt("SpawnX", 0)
        w.tInt("SpawnY", 10)
        w.tInt("SpawnZ", 0)
        w.tLong("UniqueID", -1)
        w.compoundStart("abilities")
        w.tByte("attackmobs", 1)
        w.tByte("attackplayers", 1)
        w.tByte("build", 1)
        w.tByte("doorsandswitches", 1)
        w.tByte("instabuild", 1)
        w.tByte("invulnerable", 1)
        w.tByte("mayfly", 1)
        w.tByte("mine", 1)
        w.tByte("op", 1)
        w.tByte("opencontainers", 1)
        w.tByte("teleport", 1)
        w.tFloat("flySpeed", 0.05f)
        w.tByte("flying", 0)
        w.tByte("lightning", 0)
        w.tFloat("verticalFlySpeed", 1f)
        w.tFloat("walkSpeed", 0.1f)
        w.compoundEnd() // abilities
        w.listStart("definitions", 8, 1)
        w.name("+minecraft:player")
        w.tStr("format_version", "1.12.0")
        w.tStr("identifier", "minecraft:player")
        w.tInt("permissionsLevel", 2)
        w.tInt("playerPermissionsLevel", 2)
        w.compoundEnd() // root
        return w.bytes()
    }

    /** root 字段的原始字节区间：start 为类型字节处，end 为 payload 之后。 */
    private class RawField(
        val name: String,
        val type: Int,
        val start: Int,
        val payloadStart: Int,
        val end: Int,
    )

    /**
     * 玩家 NBT 原始区间解析器：只记录每个 root 字段的起止偏移并跳读
     * payload，不建值对象，未知字段重组时逐字节原样保留。
     * 真实存档的 scriptData 是长字符串：类型 8 但长度为 int32 而非
     * short，所以解析分两种模式各试一遍（先 int32 后 short），
     * 哪种能完整走到 root 结束且正好消费全部字节就用哪种；
     * 两种都失败则抛异常，由调用方放弃预置、继续原注入。
     */
    private class RawPlayerParser(
        private val data: ByteArray,
        private val scriptDataInt32: Boolean,
    ) {
        private var pos = 0

        private fun fail(): Nothing =
            throw IllegalArgumentException("玩家 NBT 解析失败 @ $pos")

        private fun need(count: Int) {
            if (count < 0 || pos > data.size - count) fail()
        }

        private fun u8(): Int {
            need(1)
            return data[pos++].toInt() and 0xFF
        }

        private fun shortLE(): Int {
            need(2)
            val v = (data[pos].toInt() and 0xFF) or
                ((data[pos + 1].toInt() and 0xFF) shl 8)
            pos += 2
            return v
        }

        private fun intLE(): Int {
            need(4)
            var v = 0
            for (i in 0..3) v = v or ((data[pos + i].toInt() and 0xFF) shl (8 * i))
            pos += 4
            return v
        }

        private fun skipBytes(count: Long) {
            if (count < 0 || count > (data.size - pos).toLong()) fail()
            pos += count.toInt()
        }

        private fun readName(): String {
            val len = shortLE()
            need(len)
            val s = String(data, pos, len, Charsets.UTF_8)
            pos += len
            return s
        }

        private fun skipString(fieldName: String?) {
            if (fieldName == "scriptData" && scriptDataInt32) {
                skipBytes(intLE().toLong())
            } else {
                skipBytes(shortLE().toLong())
            }
        }

        private fun skipPayload(type: Int, fieldName: String?, depth: Int) {
            if (depth > 64) fail()
            when (type) {
                1 -> skipBytes(1)
                2 -> skipBytes(2)
                3, 5 -> skipBytes(4)
                4, 6 -> skipBytes(8)
                7 -> skipBytes(intLE().toLong())
                8 -> skipString(fieldName)
                9 -> {
                    val elemType = u8()
                    val count = intLE()
                    if (count < 0 || count > 1_000_000) fail()
                    if (elemType == 0) {
                        if (count != 0) fail()
                    } else {
                        repeat(count) { skipPayload(elemType, null, depth + 1) }
                    }
                }
                10 -> {
                    while (true) {
                        val fieldType = u8()
                        if (fieldType == 0) break
                        val name = readName()
                        skipPayload(fieldType, name, depth + 1)
                    }
                }
                11 -> skipBytes(intLE().toLong() * 4)
                12 -> skipBytes(intLE().toLong() * 8)
                else -> fail()
            }
        }

        /** 解析 root 字段区间；成功时 pos 恰在数据末尾。 */
        fun parseRootFields(): List<RawField> {
            if (u8() != 10) fail()
            readName() // root 名（通常为空）
            val fields = ArrayList<RawField>()
            while (true) {
                val start = pos
                val type = u8()
                if (type == 0) break
                val name = readName()
                val payloadStart = pos
                skipPayload(type, name, 0)
                fields.add(RawField(name, type, start, payloadStart, pos))
            }
            if (pos != data.size) fail()
            return fields
        }

        /**
         * 解析 Inventory list payload（payloadStart 处起）：
         * 返回每项 compound 的原始区间与它的 Slot 值（无 Slot 字段为 null）。
         * 结构不对时抛异常，调用方放弃预置。
         */
        data class InventoryItem(
            val range: IntRange,
            val slot: Int?,
            val name: String,
            val count: Int,
        )

        fun parseInventoryItems(
            payloadStart: Int,
            expectedEnd: Int,
        ): List<Pair<IntRange, Int?>> =
            parseInventoryDetails(payloadStart, expectedEnd)
                .map { it.range to it.slot }

        fun parseInventoryDetails(
            payloadStart: Int,
            expectedEnd: Int,
        ): List<InventoryItem> {
            pos = payloadStart
            if (u8() != 10) fail() // 元素必须是 compound
            val count = intLE()
            if (count < 0 || count > 1000) fail()
            val items = ArrayList<InventoryItem>(count)
            repeat(count) {
                val itemStart = pos
                var slotValue: Int? = null
                var itemName = ""
                var itemCount = 0
                while (true) {
                    val fieldType = u8()
                    if (fieldType == 0) break
                    val name = readName()
                    when {
                        name == "Slot" && fieldType == 1 -> {
                            need(1)
                            slotValue = data[pos].toInt()
                            pos += 1
                        }
                        name == "Name" && fieldType == 8 ->
                            itemName = readName()
                        name == "Count" && fieldType == 1 -> {
                            need(1)
                            itemCount = data[pos].toInt()
                            pos += 1
                        }
                        else -> skipPayload(fieldType, name, 1)
                    }
                }
                items.add(
                    InventoryItem(
                        itemStart until pos, slotValue,
                        itemName, itemCount,
                    ),
                )
            }
            if (pos != expectedEnd) fail()
            return items
        }
    }

    /**
     * 把预置方块写进已有玩家 NBT：其余 root 字段逐字节原样拼接，
     * 只替换 Inventory 字段（没有该字段则在 root 结束前插入）。
     * 背包项按 Slot 字段匹配替换，无匹配按下标，列表不足 36 补空位。
     * 解析任何一步失败返回 null，调用方放弃预置但继续原注入。
     */
    private fun patchPlayerInventory(
        playerBytes: ByteArray,
        song: MidiSong,
        opt: ExportOptions,
    ): ByteArray? {
        val slot = opt.inventoryPreset.slot.coerceIn(0, 35)
        for (scriptDataInt32 in booleanArrayOf(true, false)) {
            try {
                val parser = RawPlayerParser(playerBytes, scriptDataInt32)
                val fields = parser.parseRootFields()
                val inventories = fields.filter { it.name == "Inventory" }
                // 重复字段或类型不对：抛异常换下一种解析模式，
                // 两种模式都这样才放弃预置。
                if (inventories.size > 1) {
                    throw IllegalArgumentException("Inventory 字段重复")
                }
                val inventoryField = inventories.firstOrNull()
                if (inventoryField != null && inventoryField.type != 9) {
                    throw IllegalArgumentException("Inventory 不是 list")
                }
                val items = if (inventoryField == null) {
                    emptyList()
                } else {
                    parser.parseInventoryItems(
                        inventoryField.payloadStart,
                        inventoryField.end,
                    )
                }
                // 与 iOS 一致的规范化校验：格数超限、缺 Slot、越界或重复格
                // 都放弃预置，避免写出重复 Slot 让游戏处理结果不确定。
                if (items.size > 36) {
                    throw IllegalArgumentException("Inventory 格数超限")
                }
                val existingBySlot = HashMap<Int, IntRange>()
                for ((range, itemSlot) in items) {
                    if (itemSlot == null || itemSlot !in 0..35 ||
                        existingBySlot.put(itemSlot, range) != null
                    ) {
                        throw IllegalArgumentException("Inventory Slot 异常")
                    }
                }
                val est = if (opt.inventoryPreset.blockId == "minecraft:structure_block") {
                    estimate(song, opt)
                } else null
                val w = NbtWriter(4096)
                w.listStart("Inventory", 10, 36)
                for (i in 0 until 36) {
                    val range = existingBySlot[i]
                    when {
                        i == slot -> writePresetItem(w, opt, est)
                        range != null -> w.raw(
                            playerBytes.copyOfRange(range.first, range.last + 1),
                        )
                        else -> writeEmptyItem(w, i)
                    }
                }
                val newField = w.bytes()
                val out = ByteArrayOutputStream(playerBytes.size + newField.size)
                if (inventoryField == null) {
                    // 插在 root 结束标记（最后一字节）之前。
                    out.write(playerBytes, 0, playerBytes.size - 1)
                    out.write(newField)
                    out.write(0)
                } else {
                    out.write(playerBytes, 0, inventoryField.start)
                    out.write(newField)
                    out.write(
                        playerBytes,
                        inventoryField.end,
                        playerBytes.size - inventoryField.end,
                    )
                }
                return out.toByteArray()
            } catch (_: Exception) {
                // 换一种 scriptData 长度模式再试；都失败则放弃预置。
            }
        }
        return null
    }

    /**
     * 扫存档本地玩家背包已占用格（Name 非空且
     * Count>0），供塔批量从基格起取空位错格。
     * 无玩家记录返回空集；读不了返回 null，
     * 调用方明示按顺序分配不冒充已查空位。
     */
    fun saveInventoryOccupiedSlots(saveFile: File): Set<Int>? {
        return try {
            java.util.zip.ZipFile(saveFile).use { zip ->
                val entries = zip.entries().toList()
                    .filter { !it.isDirectory }
                val byName = entries.associateBy { it.name }
                val dbPrefix = when {
                    byName.containsKey("db/CURRENT") -> "db/"
                    else -> entries.firstOrNull {
                        it.name.endsWith("/db/CURRENT")
                    }?.name?.removeSuffix("CURRENT")
                        ?: return null
                }
                fun entryBytes(
                    entry: ZipEntry, maxBytes: Long,
                ): ByteArray {
                    require(
                        entry.size < 0 ||
                            entry.size <= maxBytes,
                    ) { "存档条目过大" }
                    return zip.getInputStream(entry)
                        .use { it.readBytes() }
                        .also {
                            require(it.size <= maxBytes) {
                                "存档条目过大"
                            }
                        }
                }
                val currentRaw = entryBytes(
                    byName.getValue(dbPrefix + "CURRENT"),
                    64L * 1024,
                )
                val (inputKey, manifestName) =
                    if (SaveCrypto.hasMagic(currentRaw)) {
                        SaveCrypto.detectKey(currentRaw)
                    } else {
                        null to String(
                            currentRaw, Charsets.UTF_8,
                        ).trim()
                    }
                require(
                    manifestName.isNotEmpty() &&
                        !manifestName.contains('/') &&
                        !manifestName.contains('\\'),
                ) { "MANIFEST 名不合法" }
                fun plain(name: String, raw: ByteArray) =
                    if (SaveCrypto.hasMagic(raw)) {
                        SaveCrypto.decrypt(raw, inputKey!!)
                    } else {
                        raw
                    }
                val manifestEntry =
                    byName[dbPrefix + manifestName]
                        ?: return null
                val info = LevelDb.parseManifest(
                    plain(
                        manifestEntry.name,
                        entryBytes(
                            manifestEntry,
                            16L * 1024 * 1024,
                        ),
                    ),
                )
                var latestPlayer: ByteArray? = null
                var latestSeq = -1L
                for (num in info.liveTables) {
                    val tableEntry = byName[
                        dbPrefix + String.format(
                            Locale.US, "%06d.ldb", num,
                        )
                    ] ?: byName[
                        dbPrefix + String.format(
                            Locale.US, "%06d.sst", num,
                        )
                    ] ?: return null
                    val tableBytes = plain(
                        tableEntry.name,
                        entryBytes(
                            tableEntry,
                            256L * 1024 * 1024,
                        ),
                    )
                    for ((ikey, value) in
                        LevelDb.readTable(tableBytes)) {
                        if (ikey.size !=
                            LOCAL_PLAYER_KEY.size + 8
                        ) {
                            continue
                        }
                        if (!LOCAL_PLAYER_KEY.indices.all {
                                ikey[it] ==
                                    LOCAL_PLAYER_KEY[it]
                            }
                        ) {
                            continue
                        }
                        var tag = 0L
                        for (i in 0..7) {
                            tag = tag or
                                ((ikey[ikey.size - 8 + i]
                                    .toLong() and 0xFF)
                                    shl (8 * i))
                        }
                        val seq = tag ushr 8
                        if (seq > latestSeq &&
                            (tag and 0xFF) in 0L..1L
                        ) {
                            latestSeq = seq
                            latestPlayer =
                                if ((tag and 0xFF) == 1L) {
                                    value
                                } else {
                                    null
                                }
                        }
                    }
                }
                val player = latestPlayer ?: return emptySet()
                for (scriptDataInt32 in
                    booleanArrayOf(true, false)) {
                    try {
                        val parser = RawPlayerParser(
                            player, scriptDataInt32,
                        )
                        val fields = parser.parseRootFields()
                        val inventory = fields.firstOrNull {
                            it.name == "Inventory"
                        } ?: return emptySet()
                        if (inventory.type != 9) return null
                        val items = parser
                            .parseInventoryDetails(
                                inventory.payloadStart,
                                inventory.end,
                            )
                        return items.filter {
                            it.slot in 0..35 &&
                                it.name.isNotBlank() &&
                                it.count > 0
                        }.map { it.slot!! }.toSet()
                    } catch (_: Exception) {
                        // 换 scriptData 长度模式再试
                    }
                }
                null
            }
        } catch (_: Exception) {
            null
        }
    }

    // ---------- 平坦地图 zip（网易版） ----------
    /**
     * 网易版平坦世界：塔直接预生成在区块里（与 .mcworld 同一
     * 区块生成），level.dat 用网易模板；命令语法尊重调用方
     * 选择（opt.syntax），不按格式强制改写。进游戏按按钮即播。
     * 旧版只放结构模板记录、世界里没塔没按钮，导入像没导出。
     */
    fun buildFlatWorldZip(
        song: MidiSong,
        opt: ExportOptions,
        levelDatTemplate: ByteArray,
        onProgress: ExportProgress,
        checkCancelled: () -> Unit = {},
    ): ByteArray = buildWorldZip(
        song, opt, levelDatTemplate, international = false,
        onProgress, checkCancelled,
    )

    /** 改 level.dat 的 LevelName（模板其余字段已是平坦/创造/出生点配置）。 */
    private fun patchLevelDat(template: ByteArray, worldName: String): ByteArray {
        val data = template.copyOf()
        require(data.size > 8) { "level.dat 模板损坏" }
        val marker = byteArrayOf(8, 9, 0) + "LevelName".toByteArray(Charsets.UTF_8)
        val at = indexOf(data, marker)
        require(at >= 0) { "level.dat 模板缺少 LevelName" }
        val lenAt = at + marker.size
        require(lenAt + 2 <= data.size) { "level.dat 模板损坏" }
        val oldLen = (data[lenAt].toInt() and 0xFF) or ((data[lenAt + 1].toInt() and 0xFF) shl 8)
        require(oldLen <= data.size - (lenAt + 2)) { "level.dat 模板损坏" }
        val newName = truncateUtf8(
            sanitizeCommandTitle(worldName), 96,
        ).toByteArray(Charsets.UTF_8)
        val out = ByteArrayOutputStream()
        out.write(data, 0, lenAt)
        out.write(newName.size and 0xFF); out.write((newName.size shr 8) and 0xFF)
        out.write(newName)
        out.write(data, lenAt + 2 + oldLen, data.size - (lenAt + 2 + oldLen))
        val result = out.toByteArray()
        // 头部 8 字节：版本 + NBT 长度
        val nbtLen = result.size - 8
        for (i in 0..3) result[4 + i] = ((nbtLen shr (8 * i)) and 0xFF).toByte()
        return result
    }

    private fun indexOf(haystack: ByteArray, needle: ByteArray): Int {
        outer@ for (i in 0..haystack.size - needle.size) {
            for (j in needle.indices) if (haystack[i + j] != needle[j]) continue@outer
            return i
        }
        return -1
    }


    // ---------- 国际版 .mcworld（塔预生成在出生点旁） ----------
    /**
     * 国际版基岩存档：平坦地面区块 + 命令方块塔直接写进区块
     * （subchunk + 方块实体），进游戏按按钮即播；同时附结构模板记录兜底。
     * 命令语法尊重调用方选择（opt.syntax），不按格式强制改写。
     * 塔底 y=10（草方块 y=9 之上），出生点 (0,10,0)，塔在出生点北侧 z>=4。
     */
    fun buildMcWorld(
        song: MidiSong,
        opt: ExportOptions,
        levelDatTemplate: ByteArray,
        onProgress: ExportProgress,
        checkCancelled: () -> Unit = {},
    ): ByteArray = buildWorldZip(
        song, opt, levelDatTemplate, international = true,
        onProgress, checkCancelled,
    )

    private fun buildWorldZip(
        song: MidiSong,
        opt: ExportOptions,
        levelDatTemplate: ByteArray,
        international: Boolean,
        onProgress: ExportProgress,
        checkCancelled: () -> Unit = {},
    ): ByteArray {
        requireStructureNameValid(opt)
        // 语法尊重用户选择，不按导出格式强制改写；不匹配的
        // 警告确认在 UI 层完成，这里只按 opt.syntax 生成。
        val effectiveOpt = opt
        onProgress(0.02f, "生成命令链…")
        val blocks = buildBlocks(song, effectiveOpt)
        checkCancelled()
        onProgress(0.08f, "布局命令方块塔…")
        val (positions, button, size) = layoutPositions(blocks.size, effectiveOpt)
        val origin = opt.towerOrigin(size[0])
        val originX = origin.first
        val originY = origin.second
        val originZ = origin.third
        val buttonFacing = if (effectiveOpt.layout == LayoutKind.DENSE) 2 else 1
        val facingOf = mapOf(
            Triple(0, 1, 0) to 1, Triple(0, 0, -1) to 2, Triple(0, 0, 1) to 3,
            Triple(-1, 0, 0) to 4, Triple(1, 0, 0) to 5,
        )
        // 一次按区块分组：键 (chunkX, chunkZ)，值 本地索引 -> 方块。
        // 本地索引打包 (subY<<12)|(lx<<8)|(lz<<4)|ly，避免每区块全扫塔方块。
        val byChunk = HashMap<Long, HashMap<Int, WorldBlock>>()
        val entitiesByChunk = HashMap<Long, ArrayList<Triple<Int, Int, Int>>>()
        fun chunkId(cx: Int, cz: Int): Long =
            (cx.toLong() shl 32) or (cz.toLong() and 0xFFFFFFFFL)
        fun putWorld(wx: Int, wy: Int, wz: Int, wb: WorldBlock) {
            val cx = Math.floorDiv(wx, 16)
            val cz = Math.floorDiv(wz, 16)
            val lx = wx - cx * 16
            val lz = wz - cz * 16
            val subY = Math.floorDiv(wy, 16)
            val ly = wy - subY * 16
            val localIdx = (subY shl 12) or (lx shl 8) or (lz shl 4) or ly
            byChunk.getOrPut(chunkId(cx, cz)) { HashMap() }[localIdx] = wb
            if (wb.cmd != null) {
                entitiesByChunk.getOrPut(chunkId(cx, cz)) { ArrayList() }
                    .add(Triple(wx, wy, wz))
            }
        }
        blocks.forEachIndexed { i, block ->
            val p = positions[i]
            val facing = if (i + 1 < blocks.size) {
                val q = positions[i + 1]
                facingOf[Triple(q.x - p.x, q.y - p.y, q.z - p.z)] ?: 5
            } else 5
            putWorld(
                originX + p.x, originY + p.y, originZ + p.z,
                WorldBlock(block.blockName, facing, block),
            )
            if (i % 4000 == 3999) {
                checkCancelled()
                onProgress(0.08f + 0.12f * (i + 1) / blocks.size, "按区块分组 ${i + 1}/${blocks.size}…")
            }
        }
        putWorld(
            originX + button.x, originY + button.y, originZ + button.z,
            WorldBlock("minecraft:stone_button", buttonFacing, null),
        )
        onProgress(0.22f, "生成区块…")

        // 区块范围：覆盖出生点与塔，并留一圈平坦地面
        val minChunkX = Math.floorDiv(originX, 16) - 1
        val maxChunkX = Math.floorDiv(originX + size[0] - 1, 16) + 1
        val minChunkZ = Math.floorDiv(originZ, 16) - 1
        val maxChunkZ = Math.floorDiv(originZ + size[2] - 1, 16) + 1
        val chunkTotal = (maxChunkX - minChunkX + 1) * (maxChunkZ - minChunkZ + 1)
        var chunkDone = 0
        val records = ArrayList<Pair<ByteArray, ByteArray>>()
        for (chunkX in minChunkX..maxChunkX) {
            for (chunkZ in minChunkZ..maxChunkZ) {
                checkCancelled()
                val id = chunkId(chunkX, chunkZ)
                val towerHere = byChunk[id] ?: emptyMap()
                val subIndices = sortedSetOf(0)
                for (localIdx in towerHere.keys) subIndices.add(localIdx shr 12)
                for (subY in subIndices) {
                    val value = buildSubChunk(towerHere, subY)
                    records.add(chunkKey(chunkX, chunkZ, 0x2F, subY) to value)
                }
                // 方块实体（命令方块），按 y/z/x 排序与旧版一致
                val entityPositions = entitiesByChunk[id]
                if (!entityPositions.isNullOrEmpty()) {
                    entityPositions.sortWith(
                        compareBy({ it.second }, { it.third }, { it.first }),
                    )
                    val out = NbtWriter(entityPositions.size * 320)
                    for ((wx, wy, wz) in entityPositions) {
                        val cx = Math.floorDiv(wx, 16)
                        val cz = Math.floorDiv(wz, 16)
                        val subY = Math.floorDiv(wy, 16)
                        val localIdx = (subY shl 12) or ((wx - cx * 16) shl 8) or
                            ((wz - cz * 16) shl 4) or (wy - subY * 16)
                        val wb = towerHere.getValue(localIdx)
                        out.raw(commandBlockEntityNbt(wx, wy, wz, wb.cmd!!))
                    }
                    records.add(chunkKey(chunkX, chunkZ, 0x31, null) to out.bytes())
                }
                // Data2D：高度图（草方块 y=9，高度 10）+ 生物群系（1=平原）
                val data2d = ByteArray(512 + 256)
                for (i in 0 until 256) {
                    data2d[i * 2] = 10
                    data2d[512 + i] = 1
                }
                records.add(chunkKey(chunkX, chunkZ, 0x2D, null) to data2d)
                // 区块版本 + 完成状态，防止游戏重新生成覆盖
                records.add(chunkKey(chunkX, chunkZ, 0x2C, null) to byteArrayOf(40))
                val finalized = ByteArray(4)
                finalized[0] = 2 // FinalizedState: Done
                records.add(chunkKey(chunkX, chunkZ, 0x36, null) to finalized)
                chunkDone++
                onProgress(
                    0.22f + 0.33f * chunkDone / chunkTotal,
                    "生成区块 $chunkDone/$chunkTotal…",
                )
            }
        }
        // 结构模板兜底：小曲附带（结构方块也能加载）；大曲跳过——塔已预生成在
        // 区块里，模板只是冗余，且是旧版卡在 55% 的主因之一。
        if (blocks.size <= TEMPLATE_FALLBACK_MAX_BLOCKS) {
            val template = buildStructureFromBlocks(
                blocks, effectiveOpt, onProgress, checkCancelled, 0.55f, 0.72f,
            )
            val templateKey = "structuretemplate_${effectiveStructureName(effectiveOpt)}"
                .toByteArray(Charsets.UTF_8)
            records.add(templateKey to template)
        } else {
            onProgress(0.6f, "大曲跳过兜底模板（塔已预生成）…")
        }
        if (effectiveOpt.inventoryPreset.enabled) {
            records.add(LOCAL_PLAYER_KEY to buildDefaultPlayer(song, effectiveOpt))
        }
        checkCancelled()
        val worldName = truncateUtf8(
            "音乐演示-${sanitizeCommandTitle(effectiveOpt.title)}", 96,
        )
        val levelDat = if (international) {
            patchLevelDatIntl(levelDatTemplate, worldName)
        } else {
            patchLevelDat(levelDatTemplate, worldName)
        }
        onProgress(0.74f, "打包数据库…")
        val table = LevelDb.buildTable(records, seqStart = 1) { f ->
            onProgress(0.74f + 0.14f * f, "打包数据库…")
        }
        checkCancelled()
        val manifest = LevelDb.buildFreshManifest(table, lastSequence = records.size.toLong())
        onProgress(0.9f, "压缩存档 zip…")
        val out = ByteArrayOutputStream()
        ZipOutputStream(out).apply { setLevel(1) }.use { zip ->
            fun entry(name: String, data: ByteArray) {
                zip.putNextEntry(ZipEntry(name))
                // 加密档：db 直接子文件 CURRENT/MANIFEST-*/.ldb
                // 加魔数头 XOR（默认密钥）；.log/LOCK/presets 与
                // db 外文件保持明文，与 save-decrypt 口径一致。
                // 解密档原样写，导出字节与现行完全一致。
                zip.write(
                    if (effectiveOpt.saveEncryption ==
                        SaveEncryption.ENCRYPTED &&
                        SaveCrypto.isCryptoEntry(name, "db/")
                    ) {
                        SaveCrypto.encrypt(data)
                    } else {
                        data
                    },
                )
                zip.closeEntry()
            }
            entry("level.dat", levelDat)
            entry("level.dat_old", levelDat)
            entry("levelname.txt", worldName.toByteArray(Charsets.UTF_8))
            zip.putNextEntry(ZipEntry("db/")); zip.closeEntry()
            entry("db/000003.ldb", table.bytes)
            entry("db/MANIFEST-000001", manifest)
            entry("db/CURRENT", "MANIFEST-000001\n".toByteArray(Charsets.UTF_8))
            entry("db/000002.log", ByteArray(0))
            entry("db/LOCK", ByteArray(0))
            if (!international) {
                entry("db/presets.json", "{}".toByteArray(Charsets.UTF_8))
            }
        }
        val bytes = out.toByteArray()
        checkCancelled()
        onProgress(0.97f, "回读校验存档包…")
        verifyWorldZip(bytes, international, effectiveOpt.saveEncryption)
        onProgress(1f, "导出完成")
        return bytes
    }

    /**
     * 世界包回读校验：逐条目读到底（ZipInputStream 在条目尾
     * 校验 CRC），核对必需条目、level.dat 头长、CURRENT 指向
     * 的 MANIFEST 确实引用包内 .ldb 且表可回读非空。任一不符
     * 抛错，坏包不交界面报成功。
     */
    private fun verifyWorldZip(
        bytes: ByteArray,
        international: Boolean,
        encryption: SaveEncryption = SaveEncryption.DECRYPTED,
    ) {
        val names = LinkedHashSet<String>()
        var levelDat: ByteArray? = null
        var current: String? = null
        var manifest: ByteArray? = null
        var table: ByteArray? = null
        ZipInputStream(ByteArrayInputStream(bytes)).use { zip ->
            while (true) {
                val entry = zip.nextEntry ?: break
                require(names.add(entry.name)) {
                    "存档包回校验失败：重复条目 ${entry.name}"
                }
                val rawData = zip.readBytes()
                // 回校验适配加密档：范围内 db 条目必须与所选
                // 状态一致（加密档带魔数、解密档无魔数/旧魔数），
                // 校验内容先解密回明文再核对。
                val data = if (SaveCrypto.isCryptoEntry(entry.name, "db/")) {
                    SaveCrypto.requireNotOldMagic(rawData, entry.name)
                    when (encryption) {
                        SaveEncryption.ENCRYPTED -> {
                            require(SaveCrypto.hasMagic(rawData)) {
                                "存档包回校验失败：${entry.name} 未加密"
                            }
                            SaveCrypto.decrypt(
                                rawData, SaveCrypto.DEFAULT_KEY,
                            )
                        }
                        SaveEncryption.DECRYPTED -> {
                            require(!SaveCrypto.hasMagic(rawData)) {
                                "存档包回校验失败：${entry.name} 仍是加密状态"
                            }
                            rawData
                        }
                    }
                } else {
                    rawData
                }
                when (entry.name) {
                    "level.dat" -> levelDat = data
                    "db/CURRENT" -> current =
                        data.toString(Charsets.UTF_8).trim()
                    "db/MANIFEST-000001" -> manifest = data
                    "db/000003.ldb" -> table = data
                }
                zip.closeEntry()
            }
        }
        val required = mutableSetOf(
            "level.dat", "level.dat_old", "levelname.txt",
            "db/CURRENT", "db/MANIFEST-000001", "db/000003.ldb",
        )
        if (!international) required.add("db/presets.json")
        require(names.containsAll(required)) {
            "存档包回校验失败：缺条目 ${required - names}"
        }
        val dat = levelDat!!
        require(dat.size > 8) { "存档包回校验失败：level.dat 太小" }
        var nbtLen = 0
        for (i in 0..3) {
            nbtLen = nbtLen or ((dat[4 + i].toInt() and 0xFF) shl (8 * i))
        }
        require(nbtLen == dat.size - 8) {
            "存档包回校验失败：level.dat 头长不一致"
        }
        require(current == "MANIFEST-000001") {
            "存档包回校验失败：CURRENT 指向异常"
        }
        val info = LevelDb.parseManifest(manifest!!)
        require(3L in info.liveTables) {
            "存档包回校验失败：MANIFEST 未引用数据表"
        }
        require(LevelDb.readTable(table!!).isNotEmpty()) {
            "存档包回校验失败：数据表为空"
        }
    }

    private fun chunkKey(chunkX: Int, chunkZ: Int, tag: Int, subY: Int?): ByteArray {
        val out = ByteArrayOutputStream()
        for (i in 0..3) out.write((chunkX shr (8 * i)) and 0xFF)
        for (i in 0..3) out.write((chunkZ shr (8 * i)) and 0xFF)
        out.write(tag)
        if (subY != null) out.write(subY and 0xFF)
        return out.toByteArray()
    }

    /**
     * subchunk value（version 8，单层 palette）。索引顺序 (x<<8)|(z<<4)|y。
     * towerHere 为本区块塔方块（本地索引打包 subY/lx/lz/ly）；地面层
     * （基岩 y=0、泥土 1..8、草 9）按世界 y 直接算，不建 HashMap。
     */
    private fun buildSubChunk(towerHere: Map<Int, WorldBlock>, subY: Int): ByteArray {
        val palette = ArrayList<Pair<String, Int>>()
        val paletteIndex = HashMap<Pair<String, Int>, Int>()
        fun paletteId(name: String, facing: Int): Int {
            val key = name to facing
            return paletteIndex.getOrPut(key) {
                palette.add(key)
                palette.size - 1
            }
        }
        paletteId("minecraft:air", 0)
        val indices = IntArray(4096)
        val baseY = subY * 16
        for (lx in 0..15) for (lz in 0..15) for (ly in 0..15) {
            val wb = towerHere[(subY shl 12) or (lx shl 8) or (lz shl 4) or ly]
            indices[(lx shl 8) or (lz shl 4) or ly] = when {
                wb != null -> paletteId(wb.name, wb.facing)
                baseY + ly == 0 -> paletteId("minecraft:bedrock", 0)
                baseY + ly in 1..8 -> paletteId("minecraft:dirt", 0)
                baseY + ly == 9 -> paletteId("minecraft:grass_block", 0)
                else -> 0
            }
        }
        var bits = 1
        while ((1 shl bits) < palette.size) bits++
        val blocksPerWord = 32 / bits
        val wordCount = (4096 + blocksPerWord - 1) / blocksPerWord
        val words = IntArray(wordCount)
        for (i in indices.indices) {
            val wordIdx = i / blocksPerWord
            val shift = (i % blocksPerWord) * bits
            words[wordIdx] = words[wordIdx] or (indices[i] shl shift)
        }
        val out = NbtWriter(4096)
        out.byte(8) // subchunk version
        out.byte(1) // layer count
        out.byte(bits shl 1) // palette header: bits<<1 | runtime(0)
        for (word in words) out.intLE(word)
        out.intLE(palette.size)
        for ((blockName, facing) in palette) {
            out.compoundStart("")
            out.tStr("name", blockName)
            out.compoundStart("states")
            when (blockName) {
                "minecraft:command_block", "minecraft:chain_command_block" -> {
                    out.tByte("conditional_bit", 0)
                    out.tInt("facing_direction", facing)
                }
                "minecraft:stone_button" -> {
                    out.tByte("button_pressed_bit", 0)
                    out.tInt("facing_direction", facing)
                }
                "minecraft:bedrock" -> out.tByte("infiniburn_bit", 0)
            }
            out.compoundEnd()
            out.tInt("version", 17959425)
            out.compoundEnd()
        }
        return out.bytes()
    }

    /** 命令方块方块实体 NBT（字段与结构模板内一致，坐标为世界坐标）。 */
    private fun commandBlockEntityNbt(x: Int, y: Int, z: Int, block: CmdBlock): ByteArray {
        val w = NbtWriter()
        w.compoundStart("")
        w.tStr("Command", block.command)
        w.tStr("CustomName", "")
        w.tByte("ExecuteOnFirstTick", 0)
        w.tInt("LPCommandMode", block.lpMode)
        w.tByte("LPCondionalMode", 0)
        w.tByte("LPRedstoneMode", if (block.auto != 0) 0 else 1)
        w.tLong("LastExecution", 0)
        w.tStr("LastOutput", "")
        w.tListStr("LastOutputParams", emptyList())
        w.tInt("SuccessCount", 0)
        w.tInt("TickDelay", block.delay)
        w.tByte("TrackOutput", 0) // 不记录输出，减卡顿
        w.tInt("Version", 19)
        w.tByte("auto", block.auto)
        w.tByte("conditionMet", 1)
        w.tByte("conditionalMode", 0)
        w.tStr("id", "CommandBlock")
        w.tByte("isMovable", 1)
        w.tByte("powered", 0)
        w.tInt("x", x); w.tInt("y", y); w.tInt("z", z)
        w.compoundEnd()
        return w.bytes()
    }

    /** 国际版 level.dat：改名、清网易字段、草方块新名、出生点/创造/命令开关。 */
    private fun patchLevelDatIntl(template: ByteArray, worldName: String): ByteArray {
        require(template.size > 8) { "level.dat 模板损坏" }
        val root = NbtReader(template.copyOfRange(8, template.size)).readRootTyped()
        val fields = LinkedHashMap(root)
        fields.keys.removeAll { it.startsWith("netease") || it == "prid" }
        fields["LevelName"] = NbtValue.Str(worldName)
        fields["SpawnX"] = NbtValue.IntVal(0)
        fields["SpawnY"] = NbtValue.IntVal(10)
        fields["SpawnZ"] = NbtValue.IntVal(0)
        fields["GameType"] = NbtValue.IntVal(1)
        fields["ForceGameType"] = NbtValue.ByteVal(1)
        fields["cheatsEnabled"] = NbtValue.ByteVal(1)
        fields["commandsEnabled"] = NbtValue.ByteVal(1)
        fields["commandblocksenabled"] = NbtValue.ByteVal(1)
        val flat = fields["FlatWorldLayers"]
        if (flat is NbtValue.Str) {
            fields["FlatWorldLayers"] = NbtValue.Str(
                flat.value.replace("minecraft:grass\"", "minecraft:grass_block\""),
            )
        }
        val nbt = writeTypedCompound("", fields)
        val out = ByteArrayOutputStream()
        // 头部：存储版本 10 + NBT 长度
        for (i in 0..3) out.write((10 shr (8 * i)) and 0xFF)
        for (i in 0..3) out.write((nbt.size shr (8 * i)) and 0xFF)
        out.write(nbt)
        return out.toByteArray()
    }

    // ---------- 注入存档副本（流式，加密自动识别） ----------

    /**
     * 流式注入：ZipFile 随机访问逐条处理，原存档只读不整读进内存
     * （旧版整包 ByteArray + 全部条目 + 输出三份常驻，大存档易 OOM）。
     * 内存里只留 CURRENT/MANIFEST、单张存活表与新模板；其余条目
     * 64KB 分块原样拷贝到输出 zip。输出先写 [outFile]，失败删半成品。
     */
    fun injectIntoSaveZipToFile(
        saveFile: File,
        outFile: File,
        song: MidiSong,
        opt: ExportOptions,
        onProgress: ExportProgress,
        checkCancelled: () -> Unit = {},
        /**
         * 注入副本加密状态默认跟随原存档：原存档加密而
         * [ExportOptions.saveEncryption] 为默认明文时，副本
         * 保持加密（沿用原密钥），不默认转明文——网易加密
         * 存档转明文副本进游戏可能读不了/被当损坏。用户在
         * 界面显式选了明文时传 false，才按选项解密。
         * （与 syntaxAutoDetect 同口径：默认跟随、显式优先。）
         */
        saveEncryptionAutoFollow: Boolean = true,
    ): InjectResult {
        requireStructureNameValid(opt)
        require(saveFile.isFile) { "存档文件不存在" }
        val parent = outFile.absoluteFile.parentFile
            ?: throw IllegalArgumentException("注入输出路径不合法")
        parent.mkdirs()
        require(saveFile.canonicalPath != outFile.canonicalPath) {
            "注入输出不能覆盖原存档"
        }
        // 输出是符号链接直接拒绝（防发布穿透/别名混淆）
        require(!java.nio.file.Files.isSymbolicLink(outFile.toPath())) {
            "注入输出是符号链接，已拒绝"
        }
        // 硬链接/符号链接别名：canonical 不同但同一 inode 也拒绝
        if (outFile.exists()) {
            require(
                !java.nio.file.Files.isSameFile(
                    saveFile.toPath(), outFile.toPath(),
                ),
            ) { "注入输出与原存档是同一文件，已拒绝" }
        }
        // 原档只读守卫：注入前快照 inode(fileKey)/大小/mtime，
        // 发布前复核未变；中途被改（游戏/同步软件在写）就放弃
        // 发布，失败只删自有临时件，绝不动原档与预存输出。
        fun originalSnapshot(): Triple<Any?, Long, Long> {
            val attrs = java.nio.file.Files.readAttributes(
                saveFile.toPath(),
                java.nio.file.attribute.BasicFileAttributes::class.java,
            )
            return Triple(
                attrs.fileKey(), attrs.size(),
                attrs.lastModifiedTime().toMillis(),
            )
        }
        val originalBefore = originalSnapshot()
        val temp = File.createTempFile(".ws-inject-", ".tmp", parent)
        try {
            val result = injectStreaming(
                saveFile, temp, song, opt, onProgress, checkCancelled,
                saveEncryptionAutoFollow,
            )
            require(originalSnapshot() == originalBefore) {
                "原存档在注入期间被修改，已放弃发布，请关闭游戏后重试"
            }
            publishAtomically(temp, outFile, checkCancelled)
            return result
        } catch (e: Throwable) {
            temp.delete()
            throw e
        }
    }

    private fun injectStreaming(
        saveFile: File,
        outFile: File,
        song: MidiSong,
        opt: ExportOptions,
        onProgress: ExportProgress,
        checkCancelled: () -> Unit,
        saveEncryptionAutoFollow: Boolean = true,
    ): InjectResult {
        val buffer = ByteArray(64 * 1024)
        fun readEntryBytes(
            zip: java.util.zip.ZipFile,
            entry: ZipEntry,
            maxBytes: Long,
        ): ByteArray {
            require(entry.size < 0 || entry.size <= maxBytes) {
                "存档条目 ${entry.name} 太大" +
                    "（${entry.size / 1024 / 1024}MB），无法注入"
            }
            val out = ByteArrayOutputStream()
            var total = 0L
            zip.getInputStream(entry).use { input ->
                while (true) {
                    checkCancelled()
                    val n = input.read(buffer)
                    if (n < 0) break
                    total += n
                    require(total <= maxBytes) {
                        "存档条目 ${entry.name} 解压后超过" +
                            " ${maxBytes / 1024 / 1024}MB 上限，无法注入"
                    }
                    out.write(buffer, 0, n)
                }
            }
            return out.toByteArray()
        }
        var result: InjectResult? = null
        java.util.zip.ZipFile(saveFile).use { zip ->
            val entries = ArrayList<ZipEntry>()
            val seenNames = HashSet<String>()
            val enumeration = zip.entries()
            while (enumeration.hasMoreElements()) {
                val entry = enumeration.nextElement()
                if (entry.isDirectory) continue
                require(entries.size < 200_000) { "存档条目过多，无法注入" }
                // 条目名穿越/绝对路径不传播到输出（Zip Slip）
                val name = entry.name.replace('\\', '/')
                require(
                    !name.startsWith("/") &&
                        name.split('/').none { it == ".." },
                ) { "存档含不合法条目名 ${entry.name}，已拒绝注入" }
                require(seenNames.add(entry.name)) {
                    "存档含重复条目 ${entry.name}，已拒绝注入"
                }
                entries.add(entry)
            }
            val byName = entries.associateBy { it.name }
            val dbPrefix = when {
                byName.containsKey("db/CURRENT") -> "db/"
                else -> entries.firstOrNull {
                    it.name.endsWith("db/CURRENT")
                }?.name?.removeSuffix("CURRENT")
                    ?: throw IllegalArgumentException(
                        "存档里找不到 db/CURRENT，不是完整世界存档",
                    )
            }
            // ---- 自动识别 db 加密状态（加密/解密输入都可注入）----
            // 只看 db 直接子文件 CURRENT/MANIFEST-*/.ldb/.sst
            // 的魔数头；旧魔数 0x901D3001 明确报错。密钥稍后
            // 从加密 CURRENT 反推（默认/自定义），内部一律按
            // 明文处理，输出按 opt.saveEncryption 统一变换。
            val encryptedNames = HashSet<String>()
            var cryptoEntryCount = 0
            for (entry in entries) {
                if (!SaveCrypto.isCryptoEntry(entry.name, dbPrefix)) {
                    continue
                }
                cryptoEntryCount++
                val head = zip.getInputStream(entry).use { input ->
                    val buf = ByteArray(SaveCrypto.MAGIC.size)
                    var got = 0
                    while (got < buf.size) {
                        checkCancelled()
                        val n = input.read(buf, got, buf.size - got)
                        if (n < 0) break
                        got += n
                    }
                    buf.copyOf(got)
                }
                SaveCrypto.requireNotOldMagic(head, entry.name)
                if (SaveCrypto.hasMagic(head)) {
                    encryptedNames.add(entry.name)
                }
            }
            val inputEncryption = if (encryptedNames.isNotEmpty()) {
                SaveEncryption.ENCRYPTED
            } else {
                SaveEncryption.DECRYPTED
            }
            val mixedCrypto = encryptedNames.isNotEmpty() &&
                encryptedNames.size < cryptoEntryCount
            // 输出加密状态：默认跟随原存档（加密进来保持加密，
            // 不默认转明文）；显式选择（autoFollow=false）或
            // 选项已选加密时按选项。只升不降：明文进来不会被
            // 跟随逻辑擅自加密。
            val encryptionFollowed = saveEncryptionAutoFollow &&
                inputEncryption == SaveEncryption.ENCRYPTED &&
                opt.saveEncryption == SaveEncryption.DECRYPTED
            val effectiveEncryption = if (encryptionFollowed) {
                SaveEncryption.ENCRYPTED
            } else {
                opt.saveEncryption
            }
            require(
                encryptedNames.isEmpty() ||
                    (dbPrefix + "CURRENT") in encryptedNames,
            ) {
                "存档 db 文件已加密但 CURRENT 是明文，无法识别密钥，" +
                    "已拒绝注入。请先用存档解密工具处理后重试。"
            }
            // WAL 检查：实际读 1 字节判空（entry.size=-1 的数据
            // 描述符条目旧版被 size>0 条件绕过）。非空只警告
            // 不拒绝：真实网易存档 .log 常非空，一票否决会让
            // 注入恒失败。注入是往副本里加新表+追加 MANIFEST，
            // 原 .log 原样保留进副本，游戏打开时自行回放；
            // 风险是日志里未落盘的改动与注入表同键时以日志
            // 为准（模板键一般不冲突），警告透传到结果让
            // 用户知情，而不是替用户把路堵死。
            var warning: String? = null
            val walNonEmpty = mutableListOf<String>()
            for (entry in entries) {
                if (!entry.name.startsWith(dbPrefix)) continue
                val rest = entry.name.removePrefix(dbPrefix)
                if (rest.contains('/') ||
                    !rest.lowercase(Locale.US).endsWith(".log")
                ) {
                    continue
                }
                val nonEmpty = zip.getInputStream(entry).use {
                    it.read() >= 0
                }
                if (nonEmpty) walNonEmpty += rest
            }
            if (walNonEmpty.isNotEmpty()) {
                warning = "警告：存档数据库还有未落盘的日志" +
                    "（${walNonEmpty.joinToString("、") { "db/$it" }} 非空），" +
                    "已原样保留进副本、游戏打开时自行回放；" +
                    "若进游戏发现最近的改动丢失或异常，" +
                    "请先在游戏里打开原存档正常保存退出，" +
                    "再重新导出后重试注入"
            }
            // ---- 探测目标存档平台语法 + 命令开关（防成功但无声）----
            var detectedSyntax: CommandSyntax? = null
            var spawn: Triple<Int, Int, Int>? = null
            var commandsPatched = false
            var patchedLevelDat: ByteArray? = null
            var levelDatEntryName: String? = null
            // warning 已在 WAL 检查处声明（可能已带 WAL 警告），
            // 后续探测警告一律追加合并，不覆盖。
            fun addWarning(text: String) {
                warning = listOfNotNull(warning, text)
                    .joinToString("；")
            }
            val levelDatEntry = byName["level.dat"] ?: entries
                .filter { it.name.endsWith("/level.dat") }
                .minByOrNull { it.name.length }
            if (levelDatEntry != null) {
                try {
                    val raw = readEntryBytes(
                        zip, levelDatEntry, 4L * 1024 * 1024,
                    )
                    require(raw.size > 8) { "level.dat 太小" }
                    val fields = NbtReader(
                        raw.copyOfRange(8, raw.size),
                    ).readRootTyped()
                    detectedSyntax = if (
                        fields.keys.any {
                            it.startsWith("netease") || it == "prid"
                        }
                    ) {
                        CommandSyntax.NETEASE
                    } else {
                        CommandSyntax.INTERNATIONAL
                    }
                    fun spawnInt(name: String): Int? =
                        (fields[name] as? NbtValue.IntVal)?.value
                    val sx = spawnInt("SpawnX")
                    val sy = spawnInt("SpawnY")
                    val sz = spawnInt("SpawnZ")
                    if (sx != null && sy != null && sz != null) {
                        spawn = Triple(sx, sy, sz)
                    }
                    fun flag(name: String): Int? = when (
                        val v = fields[name]
                    ) {
                        is NbtValue.ByteVal -> v.value
                        is NbtValue.IntVal -> v.value
                        else -> null
                    }
                    val flagNames = listOf(
                        "cheatsEnabled", "commandsEnabled",
                        "commandblocksenabled",
                    )
                    if (flagNames.any { flag(it) == 0 }) {
                        // 副本里打开命令开关（原存档不动），否则
                        // 注入成功进游戏全塔无声
                        val patched = LinkedHashMap(fields)
                        for (name in flagNames) {
                            patched[name] = NbtValue.ByteVal(1)
                        }
                        val nbt = writeTypedCompound("", patched)
                        val out = ByteArrayOutputStream()
                        for (i in 0..3) {
                            out.write((raw[i].toInt()) and 0xFF)
                        }
                        for (i in 0..3) {
                            out.write((nbt.size shr (8 * i)) and 0xFF)
                        }
                        out.write(nbt)
                        patchedLevelDat = out.toByteArray()
                        levelDatEntryName = levelDatEntry.name
                        commandsPatched = true
                    } else if (flagNames.all { flag(it) == null }) {
                        addWarning(
                            "存档 level.dat 未声明命令开关，" +
                                "若进游戏无声请在世界设置里开启作弊/命令方块",
                        )
                    }
                } catch (e: Exception) {
                    addWarning(
                        "未能探测存档平台（${e.message}），" +
                            "已按所选语法注入；若无声请换语法重试",
                    )
                }
            } else {
                addWarning(
                    "存档里找不到 level.dat，未能探测平台语法，" +
                        "已按所选语法注入；若无声请换语法重试",
                )
            }
            // 显式选择不被探测改写：仅自动档按探测选语法；
            // 显式与探测不一致时只警告，用户决定是否换语法重导。
            val effectiveSyntax = if (opt.syntaxAutoDetect) {
                detectedSyntax ?: opt.syntax
            } else {
                if (detectedSyntax != null &&
                    detectedSyntax != opt.syntax
                ) {
                    val detectedName = if (
                        detectedSyntax == CommandSyntax.NETEASE
                    ) "网易旧语法" else "国际新语法"
                    val chosenName = if (
                        opt.syntax == CommandSyntax.NETEASE
                    ) "网易旧语法" else "国际新语法"
                    val mismatch = "警告：探测到存档是" + detectedName +
                        "，已按你选的" + chosenName +
                        "注入（未强制改写）；若进游戏无声请换语法重试"
                    warning = listOfNotNull(warning, mismatch)
                        .joinToString("；")
                }
                opt.syntax
            }
            // 预置结构名强制跟随模板名，防背包结构方块指向不存在模板
            val estForOrigin = estimate(song, opt)
            val origin = opt.towerOrigin(
                estForOrigin.sizeX, spawn,
            )
            addWarning(
                "塔生成坐标（占地最小角）" +
                    " X ${origin.first} Y ${origin.second}" +
                    " Z ${origin.third}，占地" +
                    " X ${origin.first}.." +
                    "${origin.first + estForOrigin.sizeX - 1}、" +
                    "Y ${origin.second}.." +
                    "${origin.second + estForOrigin.sizeY - 1}、" +
                    "Z ${origin.third}.." +
                    "${origin.third + estForOrigin.sizeZ - 1}；" +
                    if (opt.towerOriginCustom) {
                        "自定义坐标。"
                    } else {
                        "默认出生点附近。"
                    } +
                    "用结构方块在该坐标加载前，先确认" +
                    "占地范围内没有建筑，避免覆盖",
            )
            val effectiveOpt = opt.copy(
                syntax = effectiveSyntax,
                inventoryPreset = opt.inventoryPreset.copy(
                    structureName = "",
                ),
                towerOriginCustom = true,
                towerX = origin.first,
                towerY = origin.second,
                towerZ = origin.third,
            )
            val template = buildStructure(song, effectiveOpt, { p, stage ->
                onProgress(p * 0.45f, stage)
            }, checkCancelled)
            // CURRENT 加密时先识别密钥（默认试解/自定义反推）
            // 并解密读；明文保持现行读法。内部 MANIFEST/表
            // 一律解密成明文处理，输出再按选项变换。
            val currentRaw = readEntryBytes(
                zip, byName.getValue(dbPrefix + "CURRENT"),
                64L * 1024,
            )
            val (inputKey, manifestName) = if (
                (dbPrefix + "CURRENT") in encryptedNames
            ) {
                SaveCrypto.detectKey(currentRaw)
            } else {
                null to String(currentRaw, Charsets.UTF_8).trim()
            }
            // 输出加密密钥：原存档加密则沿用其密钥（自定义
            // 不丢），明文输入加密用默认密钥。
            val outputKey = inputKey ?: SaveCrypto.DEFAULT_KEY
            val customKey = inputKey != null &&
                !inputKey.contentEquals(SaveCrypto.DEFAULT_KEY)
            fun plainDbBytes(name: String, raw: ByteArray): ByteArray =
                if (name in encryptedNames) {
                    SaveCrypto.decrypt(raw, inputKey!!)
                } else {
                    raw
                }
            fun outputDbBytes(plain: ByteArray): ByteArray =
                if (effectiveEncryption == SaveEncryption.ENCRYPTED) {
                    SaveCrypto.encrypt(plain, outputKey)
                } else {
                    plain
                }
            require(
                manifestName.isNotEmpty() &&
                    !manifestName.contains('/') &&
                    !manifestName.contains('\\') &&
                    manifestName != "..",
            ) { "存档 CURRENT 指向的 MANIFEST 名不合法" }
            val manifestEntry = byName[dbPrefix + manifestName]
                ?: throw IllegalArgumentException("存档缺少 MANIFEST 文件")
            val manifestBytes = plainDbBytes(
                manifestEntry.name,
                readEntryBytes(
                    zip, manifestEntry, 16L * 1024 * 1024,
                ),
            )
            val info = LevelDb.parseManifest(manifestBytes)
            val maxExisting = entries
                .filter { it.name.startsWith(dbPrefix) }
                .mapNotNull {
                    LevelDb.fileNumberOf(it.name.removePrefix(dbPrefix))
                }
                .maxOrNull() ?: 0L
            val newFileNum = maxOf(info.nextFile, maxExisting + 1)
            require(newFileNum in 1..1_000_000_000L) {
                "存档文件号异常，已拒绝注入"
            }
            var maxSeq = info.lastSequence
            var latestPlayer: ByteArray? = null
            var latestPlayerSeq = -1L
            // 已有结构模板同名拦截：扫存活表里
            // structuretemplate_* 键（规范键比对，
            // 大小写/全角同名也算），最新记录为准。
            val targetTemplateName =
                effectiveStructureName(effectiveOpt)
            val targetTemplateKey =
                normalizedNameKey(targetTemplateName)
            var existingTemplateName: String? = null
            var existingTemplateValue: ByteArray? = null
            var existingTemplateSeq = -1L
            for (num in info.liveTables) {
                checkCancelled()
                val tableEntry = byName[
                    dbPrefix + String.format(Locale.US, "%06d.ldb", num)
                ] ?: byName[
                    dbPrefix + String.format(Locale.US, "%06d.sst", num)
                ] ?: throw IllegalArgumentException(
                    "存档残缺：MANIFEST 引用的表文件 " +
                        String.format(Locale.US, "%06d.ldb", num) +
                        " 缺失，已拒绝注入。请重新导出/解密完整存档后重试。",
                )
                val tableBytes = plainDbBytes(
                    tableEntry.name,
                    readEntryBytes(
                        zip, tableEntry, 256L * 1024 * 1024,
                    ),
                )
                for ((ikey, value) in LevelDb.readTable(tableBytes)) {
                    if (ikey.size < 8) continue
                    var tag = 0L
                    for (i in 0..7) {
                        tag = tag or
                            ((ikey[ikey.size - 8 + i].toLong() and 0xFF)
                                shl (8 * i))
                    }
                    val recordSeq = tag ushr 8
                    if (recordSeq > maxSeq) maxSeq = recordSeq
                    val recordType = tag and 0xFF
                    if (recordType !in 0L..1L) continue
                    val isPlayer =
                        ikey.size == LOCAL_PLAYER_KEY.size + 8 &&
                            LOCAL_PLAYER_KEY.indices.all {
                                ikey[it] == LOCAL_PLAYER_KEY[it]
                            }
                    if (isPlayer &&
                        effectiveOpt.inventoryPreset.enabled &&
                        recordSeq > latestPlayerSeq
                    ) {
                        latestPlayerSeq = recordSeq
                        latestPlayer = if (recordType == 1L) {
                            value
                        } else {
                            null
                        }
                    }
                    val keyText = String(
                        ikey, 0, ikey.size - 8,
                        Charsets.UTF_8,
                    )
                    if (keyText.startsWith(
                            "structuretemplate_",
                        )
                    ) {
                        val templateName = keyText
                            .removePrefix("structuretemplate_")
                        if (normalizedNameKey(templateName) ==
                            targetTemplateKey &&
                            recordSeq > existingTemplateSeq
                        ) {
                            existingTemplateSeq = recordSeq
                            existingTemplateName =
                                if (recordType == 1L) {
                                    templateName
                                } else {
                                    null
                                }
                            existingTemplateValue =
                                if (recordType == 1L) {
                                    value
                                } else {
                                    null
                                }
                        }
                    }
                }
            }
            onProgress(0.62f, "扫描原存档数据库…")
            checkCancelled()
            if (existingTemplateName != null) {
                val sameContent = existingTemplateName ==
                    targetTemplateName &&
                    existingTemplateValue
                        ?.contentEquals(template) == true
                if (!sameContent) {
                    throw IllegalArgumentException(
                        "存档里已有同名结构模板" +
                            "「$existingTemplateName」" +
                            "（内容不同，可能是外来模板" +
                            "或旧版），已拒绝覆盖；" +
                            "改曲名或结构名再注入。",
                    )
                }
                addWarning(
                    "存档里已有同内容同名结构模板" +
                        "「$targetTemplateName」，已覆盖更新",
                )
            }
            val key = "structuretemplate_$targetTemplateName"
                .toByteArray(Charsets.UTF_8)
            val records = ArrayList<Pair<ByteArray, ByteArray>>()
            records.add(key to template)
            var presetApplied = false
            var presetNote = if (effectiveOpt.inventoryPreset.enabled) {
                "未生效"
            } else {
                "未开启"
            }
            if (effectiveOpt.inventoryPreset.enabled) {
                val playerRecord = try {
                    latestPlayer?.let {
                        patchPlayerInventory(it, song, effectiveOpt)
                    }
                } catch (e: Exception) {
                    presetNote = "玩家记录解析失败（${e.message}），已跳过预置"
                    null
                }
                if (playerRecord != null) {
                    records.add(LOCAL_PLAYER_KEY to playerRecord)
                    presetApplied = true
                    presetNote = "已预置到背包第 " +
                        "${effectiveOpt.inventoryPreset.slot + 1} 格"
                } else if (latestPlayer == null) {
                    presetNote = "存档无本地玩家记录，已跳过预置"
                } else if (presetNote == "未生效") {
                    presetNote = "玩家背包补丁失败，已跳过预置"
                }
            }
            val seq = maxSeq + 1
            require(seq in 1 until (1L shl 56) - records.size) {
                "存档 sequence 异常，已拒绝注入"
            }
            onProgress(0.66f, "打包数据库…")
            val table = LevelDb.buildTable(records, seqStart = seq) { f ->
                onProgress(0.66f + 0.16f * f, "打包数据库…")
            }
            val edit = LevelDb.buildVersionEdit(
                nextFile = newFileNum + 1,
                lastSequence = seq + records.size - 1,
                fileNum = newFileNum,
                fileSize = table.bytes.size.toLong(),
                smallest = table.smallest,
                largest = table.largest,
            )
            val newManifest = LevelDb.appendLogRecord(manifestBytes, edit)
            val newTableName = dbPrefix +
                String.format(Locale.US, "%06d.ldb", newFileNum)
            checkCancelled()
            onProgress(0.85f, "压缩存档 zip…")
            val totalBytes = entries.sumOf { maxOf(0L, it.size) }
                .coerceAtLeast(1L)
            var copiedBytes = 0L
            var lastProgressBytes = 0L
            ZipOutputStream(
                BufferedOutputStream(FileOutputStream(outFile)),
            ).apply { setLevel(1) }.use { outZip ->
                fun onCopied(n: Long) {
                    copiedBytes += n
                    require(
                        copiedBytes <= 8L * 1024 * 1024 * 1024,
                    ) { "存档解压后过大，无法注入" }
                    if (copiedBytes - lastProgressBytes >= 262_144L) {
                        lastProgressBytes = copiedBytes
                        onProgress(
                            0.85f + 0.14f *
                                (copiedBytes.toFloat() / totalBytes),
                            "压缩存档 zip…",
                        )
                    }
                }
                val outputEncrypted =
                    effectiveEncryption == SaveEncryption.ENCRYPTED
                for (entry in entries) {
                    checkCancelled()
                    outZip.putNextEntry(ZipEntry(entry.name))
                    when {
                        entry.name == dbPrefix + manifestName ->
                            outZip.write(outputDbBytes(newManifest))
                        entry.name == levelDatEntryName &&
                            patchedLevelDat != null ->
                            outZip.write(patchedLevelDat!!)
                        // db 范围内条目状态与输出选项不一致：
                        // 流式加密/解密变换；一致时走下面原样
                        // 复制（同为加密时原密钥字节不重写）。
                        SaveCrypto.isCryptoEntry(entry.name, dbPrefix) &&
                            (entry.name in encryptedNames) !=
                            outputEncrypted -> {
                            zip.getInputStream(entry).use { input ->
                                SaveCrypto.transformStream(
                                    input, outZip,
                                    encrypt = outputEncrypted,
                                    key = outputKey,
                                    buffer = buffer,
                                    checkCancelled = checkCancelled,
                                    onBytes = ::onCopied,
                                )
                            }
                        }
                        else -> {
                            zip.getInputStream(entry).use { input ->
                                while (true) {
                                    checkCancelled()
                                    val n = input.read(buffer)
                                    if (n < 0) break
                                    outZip.write(buffer, 0, n)
                                    onCopied(n.toLong())
                                }
                            }
                        }
                    }
                    outZip.closeEntry()
                }
                outZip.putNextEntry(ZipEntry(newTableName))
                outZip.write(outputDbBytes(table.bytes))
                outZip.closeEntry()
            }
            // 写后只读回校验：MANIFEST 引用新表、新表含模板键；
            // 加密输出先按输出密钥解密再核对，并逐条核对 db
            // 范围内条目状态与选项一致、CURRENT 仍指向原 MANIFEST。
            java.util.zip.ZipFile(outFile).use { verify ->
                fun verifyPlainDb(
                    entry: ZipEntry,
                    maxBytes: Long,
                ): ByteArray {
                    val raw = readEntryBytes(verify, entry, maxBytes)
                    SaveCrypto.requireNotOldMagic(raw, entry.name)
                    return if (
                        effectiveEncryption == SaveEncryption.ENCRYPTED
                    ) {
                        require(SaveCrypto.hasMagic(raw)) {
                            "注入回校验失败：${entry.name} 未加密"
                        }
                        SaveCrypto.decrypt(raw, outputKey)
                    } else {
                        require(!SaveCrypto.hasMagic(raw)) {
                            "注入回校验失败：${entry.name} 仍是加密状态"
                        }
                        raw
                    }
                }
                val verifyCurrent = verify.getEntry(dbPrefix + "CURRENT")
                    ?: throw IllegalStateException("注入回校验失败：无 CURRENT")
                require(
                    String(
                        verifyPlainDb(verifyCurrent, 64L * 1024),
                        Charsets.UTF_8,
                    ).trim() == manifestName,
                ) { "注入回校验失败：CURRENT 指向变化" }
                val verifyManifest = verify.getEntry(
                    dbPrefix + manifestName,
                ) ?: throw IllegalStateException("注入回校验失败：无 MANIFEST")
                val verifyInfo = LevelDb.parseManifest(
                    verifyPlainDb(verifyManifest, 16L * 1024 * 1024),
                )
                require(newFileNum in verifyInfo.liveTables) {
                    "注入回校验失败：MANIFEST 未引用新表"
                }
                val verifyTable = verify.getEntry(newTableName)
                    ?: throw IllegalStateException("注入回校验失败：无新表")
                val verifyRecords = LevelDb.readTable(
                    verifyPlainDb(verifyTable, 256L * 1024 * 1024),
                )
                require(
                    verifyRecords.any {
                        it.first.size == key.size + 8 &&
                            key.indices.all { i -> it.first[i] == key[i] } &&
                            it.second.contentEquals(template)
                    },
                ) { "注入回校验失败：模板记录缺失或内容不一致" }
                if (presetApplied) {
                    require(
                        verifyRecords.any {
                            it.first.size == LOCAL_PLAYER_KEY.size + 8 &&
                                LOCAL_PLAYER_KEY.indices.all { i ->
                                    it.first[i] == LOCAL_PLAYER_KEY[i]
                                }
                        },
                    ) { "注入回校验失败：背包预置记录缺失" }
                }
                var verifyCount = 0
                val verifyNames = HashSet<String>()
                val verifyEnum = verify.entries()
                while (verifyEnum.hasMoreElements()) {
                    val e = verifyEnum.nextElement()
                    if (!e.isDirectory) {
                        verifyCount++
                        require(verifyNames.add(e.name)) {
                            "注入回校验失败：重复条目 ${e.name}"
                        }
                        if (SaveCrypto.isCryptoEntry(e.name, dbPrefix)) {
                            val head = verify.getInputStream(e)
                                .use { input ->
                                    val buf =
                                        ByteArray(SaveCrypto.MAGIC.size)
                                    var got = 0
                                    while (got < buf.size) {
                                        val n = input.read(
                                            buf, got, buf.size - got,
                                        )
                                        if (n < 0) break
                                        got += n
                                    }
                                    buf.copyOf(got)
                                }
                            SaveCrypto.requireNotOldMagic(head, e.name)
                            require(
                                SaveCrypto.hasMagic(head) == (
                                    effectiveEncryption ==
                                        SaveEncryption.ENCRYPTED
                                    ),
                            ) {
                                "注入回校验失败：${e.name} 加密状态" +
                                    "与所选不一致"
                            }
                        }
                    }
                }
                require(verifyCount == entries.size + 1) {
                    "注入回校验失败：条目数不一致"
                }
            }
            val encryptionNote = buildString {
                append(
                    when {
                        inputEncryption == SaveEncryption.DECRYPTED ->
                            "原存档明文"
                        customKey -> "原存档加密（自定义密钥）"
                        else -> "原存档加密（默认密钥）"
                    },
                )
                if (mixedCrypto) {
                    append("（db 加密与明文混杂，已统一）")
                }
                append(
                    when {
                        effectiveEncryption == SaveEncryption.DECRYPTED ->
                            if (inputEncryption ==
                                SaveEncryption.ENCRYPTED
                            ) {
                                "，副本已解密"
                            } else {
                                "，副本明文"
                            }
                        encryptionFollowed ->
                            "，副本默认跟随原存档保持加密（沿用原密钥）"
                        inputEncryption == SaveEncryption.ENCRYPTED ->
                            "，副本保持加密（沿用原密钥）"
                        else -> "，副本已加密（默认密钥）"
                    },
                )
            }
            result = InjectResult(
                syntax = effectiveSyntax,
                syntaxDetected = detectedSyntax != null,
                templateName = effectiveStructureName(effectiveOpt),
                presetApplied = presetApplied,
                presetNote = presetNote,
                commandsPatched = commandsPatched,
                tableFileNum = newFileNum,
                sequence = seq,
                warning = warning,
                inputEncryption = inputEncryption,
                outputEncryption = effectiveEncryption,
                encryptionNote = encryptionNote,
            )
        }
        onProgress(1f, "导出完成")
        return result ?: throw IllegalStateException("注入未完成")
    }
}
