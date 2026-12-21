package ci.kz.kotiya.mcmusic.engine

import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.util.Locale
import java.util.zip.ZipEntry
import java.util.zip.ZipInputStream
import java.util.zip.ZipOutputStream
import kotlin.math.min
import kotlin.math.round
import kotlin.math.sqrt

enum class LayoutKind { DENSE, SPIRAL }

/** 导出进度回调：fraction 0..1，stage 为阶段文字（界面直接显示）。 */
typealias ExportProgress = (Float, String) -> Unit

/** 命令语法：网易版旧语法（真机实测）/ 国际版基岩当前语法。 */
enum class CommandSyntax { NETEASE, INTERNATIONAL }

/** 命令样式三档：跟随导出格式（默认，现有行为）/ 强制网易旧语法 / 强制国际版新语法。 */
enum class CommandStyle {
    FOLLOW, NETEASE, INTERNATIONAL;

    fun resolve(isMcWorld: Boolean): CommandSyntax = when (this) {
        FOLLOW -> if (isMcWorld) CommandSyntax.INTERNATIONAL else CommandSyntax.NETEASE
        NETEASE -> CommandSyntax.NETEASE
        INTERNATIONAL -> CommandSyntax.INTERNATIONAL
    }
}

data class ExportOptions(
    val title: String,
    val structureName: String,
    val layout: LayoutKind,
    val side: Int,
    val mutedChannels: Set<Int>,
    val soundOverrides: Map<Int, Sound>,
    /** 移调半音数（鼓轨不移调），0 = 原调。 */
    val transpose: Int = 0,
    /** 变速倍率，1.0 = 原速；游戏刻按 (tick-5)/speed 重算。 */
    val speed: Double = 1.0,
    /** 每通道音量倍率 0..1，缺省 1.0。 */
    val channelVolumes: Map<Int, Double> = emptyMap(),
    val syntax: CommandSyntax = CommandSyntax.NETEASE,
)

data class Estimate(
    val blocks: Int,
    val sizeX: Int,
    val sizeY: Int,
    val sizeZ: Int,
    val events: Int,
)

/**
 * 命令方块音乐导出：去重 -> 命令链 -> 布局 -> .mcstructure NBT；
 * 平坦地图 zip 与注入解密存档副本（LevelDB 新表 + MANIFEST 追加）。
 * 移植自已验证的 convert_midi.py / build_spiral.py / make_flat_world_*.py。
 */
object MusicExporter {

    /** mcworld 兜底结构模板的方块数上限，超过则跳过（塔已预生成）。 */
    private const val TEMPLATE_FALLBACK_MAX_BLOCKS = 8000

    private data class CmdBlock(
        val blockName: String,
        val command: String,
        val auto: Int,
        val lpMode: Int,
        val delay: Int,
    )

    private data class Pos(val x: Int, val y: Int, val z: Int)

    private data class WorldBlock(
        val name: String,
        val facing: Int,
        val cmd: CmdBlock?,
    )

    /**
     * 按静音/音色覆盖/移调/变速/通道音量变换后的事件（试听与导出共用）。
     * 全部默认参数（移调 0、变速 1、无音量倍率）时与 v0.1.0 逐字节一致。
     */
    fun effectiveNotes(song: MidiSong, opt: ExportOptions): List<NoteEvent> {
        val speedFactor = if (opt.speed > 0.0) opt.speed else 1.0
        return song.notes.filter { it.channel !in opt.mutedChannels }.map { ev ->
            val override = opt.soundOverrides[ev.channel]
            val sound = override ?: ev.sound
            val isDrums = sound == Sound.DRUMS
            val shiftedMidi = if (isDrums) ev.midi else (ev.midi + opt.transpose).coerceIn(0, 127)
            val pitch = if (isDrums) MidiEngine.drumPitch(ev.midi)
            else MidiEngine.pitchFor(sound, shiftedMidi)
            val tick = if (speedFactor == 1.0) ev.gameTick
            else 5 + kotlin.math.round((ev.gameTick - 5) / speedFactor).toInt()
            val volMul = (opt.channelVolumes[ev.channel] ?: 1.0).coerceIn(0.0, 1.0)
            val volume = if (volMul == 1.0) ev.volume
            else round(ev.volume * volMul * 100.0) / 100.0
            if (sound == ev.sound && shiftedMidi == ev.midi && tick == ev.gameTick &&
                volume == ev.volume
            ) ev
            else ev.copy(
                gameTick = tick,
                midi = shiftedMidi,
                sound = sound,
                volume = volume,
                pitch = pitch,
            )
        }.sortedBy { it.gameTick } // 稳定排序，变速后仍保持时间序
    }

    private fun soundIdOf(ev: NoteEvent): String =
        if (ev.sound == Sound.DRUMS) MidiEngine.drumSoundId(ev.midi) else ev.sound.id

    private fun fmtVol(v: Double): String {
        // 与 Python round(x,2) 后 str() 口径一致：0.85 / 0.5 / 1.0
        val r = round(v * 100.0) / 100.0
        return if (r == r.toLong().toDouble()) String.format(Locale.US, "%.1f", r)
        else r.toString()
    }

    private val pitchFormatCache = java.util.concurrent.ConcurrentHashMap<Double, String>()

    private fun commandOf(ev: NoteEvent, volume: Double, syntax: CommandSyntax): String {
        val pitchStr = if (ev.sound == Sound.DRUMS) {
            // 鼓音调与 Python str(pitch) 一致：1 / 0.9 / 1.3
            if (ev.pitch == ev.pitch.toLong().toDouble()) ev.pitch.toLong().toString()
            else ev.pitch.toString()
        } else {
            pitchFormatCache.getOrPut(ev.pitch) { String.format(Locale.US, "%.4f", ev.pitch) }
        }
        return if (syntax == CommandSyntax.INTERNATIONAL) {
            // 国际版基岩当前语法（1.19.50+ execute 重写后）
            "execute as @a at @s run playsound note.${soundIdOf(ev)} @s ~ ~ ~ ${fmtVol(volume)} $pitchStr"
        } else {
            // 网易版旧语法（真机实测，新 execute as/at/run 静默失败）
            "execute @a ~~~ playsound note.${soundIdOf(ev)} @a ~~~ ${fmtVol(volume)} $pitchStr"
        }
    }

    /**
     * 去重：同一刻同命令只留一条，音量按 sqrt(条数) 补偿封顶 1。
     * 返回 (gameTick, command) 列表，保持时间序。
     */
    private fun dedupCommands(notes: List<NoteEvent>, syntax: CommandSyntax): List<Pair<Int, String>> {
        val groups = LinkedHashMap<Pair<Int, String>, Triple<Int, NoteEvent, Int>>()
        for (ev in notes) {
            val cmd = commandOf(ev, ev.volume, syntax)
            val key = ev.gameTick to cmd
            val existing = groups[key]
            groups[key] = if (existing == null) Triple(ev.gameTick, ev, 1)
            else Triple(existing.first, existing.second, existing.third + 1)
        }
        return groups.values.map { (tick, ev, count) ->
            val vol = if (count > 1) min(1.0, round(ev.volume * sqrt(count.toDouble()) * 100.0) / 100.0)
            else ev.volume
            tick to commandOf(ev, vol, syntax)
        }
    }

    private fun buildBlocks(song: MidiSong, opt: ExportOptions): List<CmdBlock> {
        val notes = effectiveNotes(song, opt)
        val commands = dedupCommands(notes, opt.syntax)
        val blocks = ArrayList<CmdBlock>(commands.size + 3)
        blocks.add(CmdBlock("minecraft:command_block", "title @a title ♪ ${opt.title} ♪", 0, 0, 0))
        blocks.add(
            CmdBlock(
                "minecraft:chain_command_block",
                if (opt.syntax == CommandSyntax.INTERNATIONAL) {
                    "gamerule commandblockoutput false"
                } else {
                    "gamerule commandBlockOutput false"
                },
                1, 2, 0,
            ),
        )
        var prev = 0
        for ((tick, cmd) in commands) {
            blocks.add(CmdBlock("minecraft:chain_command_block", cmd, 1, 2, tick - prev))
            prev = tick
        }
        val end = (commands.lastOrNull()?.first ?: 0) + 30
        blocks.add(
            CmdBlock(
                "minecraft:chain_command_block",
                "title @a actionbar ♪ 播放结束 ♪", 1, 2, end - prev,
            ),
        )
        return blocks
    }

    /** 自动边长：目标高度不超过约 20 层（与 Python 版一致）。 */
    fun autoSide(blocks: Int, layout: LayoutKind): Int {
        if (layout == LayoutKind.SPIRAL) return 8
        for (s in intArrayOf(8, 12, 16, 20, 24, 32)) {
            if ((blocks + s * s - 1) / (s * s) <= 20) return s
        }
        return 32
    }

    private fun layoutPositions(count: Int, opt: ExportOptions): Triple<List<Pos>, Pos, IntArray> {
        val s = opt.side.coerceAtLeast(2)
        val positions = ArrayList<Pos>(count)
        val button: Pos
        val size: IntArray
        if (opt.layout == LayoutKind.DENSE) {
            require(s % 2 == 0) { "紧凑布局边长必须是偶数" }
            var y = 0
            while (positions.size < count) {
                val zOrder = if (y % 2 == 0) (0 until s) else (s - 1 downTo 0)
                for ((rowIdx, z) in zOrder.withIndex()) {
                    val xOrder = if (rowIdx % 2 == 0) (0 until s) else (s - 1 downTo 0)
                    for (x in xOrder) {
                        if (positions.size < count) positions.add(Pos(x, y, z + 1))
                    }
                }
                y++
            }
            button = Pos(0, 0, 0) // 北面侧挂按钮
            size = intArrayOf(s, (positions.maxOfOrNull { it.y } ?: 0) + 1, s + 1)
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
            size = intArrayOf(s, (positions.maxOfOrNull { it.y } ?: 0) + 1, s)
        }
        // 自检：不重叠、相邻、按钮不占位
        require(positions.toSet().size == count) { "布局位置重叠" }
        for (i in 0 until count - 1) {
            val a = positions[i]; val b = positions[i + 1]
            val dist = kotlin.math.abs(b.x - a.x) + kotlin.math.abs(b.y - a.y) + kotlin.math.abs(b.z - a.z)
            require(dist == 1) { "布局路径不相邻" }
        }
        require(button !in positions) { "按钮位置冲突" }
        return Triple(positions, button, size)
    }

    /** 廉价估算：只做去重计数与尺寸公式，不生成结构（界面 remember 同步调用）。 */
    fun estimate(song: MidiSong, opt: ExportOptions): Estimate {
        val events = dedupCommands(effectiveNotes(song, opt), opt.syntax).size
        val blocks = events + 3
        val s = opt.side.coerceAtLeast(2)
        val size = if (opt.layout == LayoutKind.DENSE) {
            intArrayOf(s, (blocks + s * s - 1) / (s * s), s + 1)
        } else {
            // 螺旋：每边 s-1 步升 1 格，模拟计数求高
            var placed = 1
            var height = 1
            while (placed < blocks) {
                placed += (s - 1)
                if (placed >= blocks) break
                placed += 1
                height++
            }
            intArrayOf(s, height, s)
        }
        return Estimate(blocks, size[0], size[1], size[2], events)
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
            shortLE(b.size)
            raw(b)
        }

        /** 字段名（长度+UTF-8）缓存：命令方块实体字段名每块重复，缓存后只拷贝。 */
        private fun fieldName(n: String) {
            raw(nameCache.getOrPut(n) {
                val b = n.toByteArray(Charsets.UTF_8)
                val out = ByteArray(2 + b.size)
                out[0] = b.size.toByte()
                out[1] = (b.size shr 8).toByte()
                b.copyInto(out, 2)
                out
            })
        }

        fun tByte(n: String, v: Int) { byte(1); fieldName(n); byte(v) }
        fun tInt(n: String, v: Int) { byte(3); fieldName(n); intLE(v) }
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

        val facingOf = mapOf(
            Triple(0, 1, 0) to 1, Triple(0, 0, -1) to 2, Triple(0, 0, 1) to 3,
            Triple(-1, 0, 0) to 4, Triple(1, 0, 0) to 5,
        )
        val facings = IntArray(blocks.size) { i ->
            if (i + 1 < blocks.size) {
                val a = positions[i]; val b = positions[i + 1]
                facingOf[Triple(b.x - a.x, b.y - a.y, b.z - a.z)] ?: 5
            } else 5
        }

        val palette = ArrayList<Pair<String, Int>>()
        val paletteIndex = HashMap<Pair<String, Int>, Int>()
        fun paletteId(blockName: String, facing: Int): Int {
            val key = blockName to facing
            return paletteIndex.getOrPut(key) {
                palette.add(key)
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
            bpd.tByte("TrackOutput", 1)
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
        w.tListInt("structure_world_origin", intArrayOf(0, 0, 0))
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

    // ---------- 平坦地图 zip ----------
    fun buildFlatWorldZip(
        song: MidiSong,
        opt: ExportOptions,
        levelDatTemplate: ByteArray,
        onProgress: ExportProgress,
        checkCancelled: () -> Unit = {},
    ): ByteArray {
        val template = buildStructure(song, opt, { p, stage ->
            onProgress(p * 0.65f, stage)
        }, checkCancelled)
        val worldName = "音乐演示-${opt.title}".take(32)
        val levelDat = patchLevelDat(levelDatTemplate, worldName)
        val key = "structuretemplate_${opt.structureName}".toByteArray(Charsets.UTF_8)
        onProgress(0.68f, "打包数据库…")
        val table = LevelDb.buildTable(listOf(key to template), seqStart = 1) { f ->
            onProgress(0.68f + 0.17f * f, "打包数据库…")
        }
        checkCancelled()
        val manifest = LevelDb.buildFreshManifest(table)
        onProgress(0.87f, "压缩存档 zip…")
        val out = ByteArrayOutputStream()
        ZipOutputStream(out).apply { setLevel(1) }.use { zip ->
            fun entry(name: String, data: ByteArray) {
                zip.putNextEntry(ZipEntry(name))
                zip.write(data)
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
            entry("db/presets.json", "{}".toByteArray(Charsets.UTF_8))
        }
        onProgress(1f, "导出完成")
        return out.toByteArray()
    }

    /** 改 level.dat 的 LevelName（模板其余字段已是平坦/创造/出生点配置）。 */
    private fun patchLevelDat(template: ByteArray, worldName: String): ByteArray {
        val data = template.copyOf()
        require(data.size > 8) { "level.dat 模板损坏" }
        val marker = byteArrayOf(8, 9, 0) + "LevelName".toByteArray(Charsets.UTF_8)
        val at = indexOf(data, marker)
        require(at >= 0) { "level.dat 模板缺少 LevelName" }
        val lenAt = at + marker.size
        val oldLen = (data[lenAt].toInt() and 0xFF) or ((data[lenAt + 1].toInt() and 0xFF) shl 8)
        val newName = worldName.toByteArray(Charsets.UTF_8)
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
     * 命令用国际版语法（opt.syntax 应为 INTERNATIONAL，调用方保证）。
     * 塔底 y=10（草方块 y=9 之上），出生点 (0,10,0)，塔在出生点北侧 z>=4。
     */
    fun buildMcWorld(
        song: MidiSong,
        opt: ExportOptions,
        levelDatTemplate: ByteArray,
        onProgress: ExportProgress,
        checkCancelled: () -> Unit = {},
    ): ByteArray {
        onProgress(0.02f, "生成命令链…")
        val blocks = buildBlocks(song, opt)
        checkCancelled()
        onProgress(0.08f, "布局命令方块塔…")
        val (positions, button, size) = layoutPositions(blocks.size, opt)
        val originX = -size[0] / 2
        val originY = 10
        val originZ = 4
        val buttonFacing = if (opt.layout == LayoutKind.DENSE) 2 else 1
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
        val minChunkZ = -1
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
                blocks, opt, onProgress, checkCancelled, 0.55f, 0.72f,
            )
            val templateKey = "structuretemplate_${opt.structureName}"
                .toByteArray(Charsets.UTF_8)
            records.add(templateKey to template)
        } else {
            onProgress(0.6f, "大曲跳过兜底模板（塔已预生成）…")
        }
        checkCancelled()
        val worldName = "音乐演示-${opt.title}".take(32)
        val levelDat = patchLevelDatIntl(levelDatTemplate, worldName)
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
                zip.write(data)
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
        }
        onProgress(1f, "导出完成")
        return out.toByteArray()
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
        w.tByte("TrackOutput", 1)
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

    // ---------- 注入解密存档副本 ----------
    fun injectIntoSaveZip(
        saveZip: ByteArray,
        song: MidiSong,
        opt: ExportOptions,
        onProgress: ExportProgress,
        checkCancelled: () -> Unit = {},
    ): ByteArray {
        val template = buildStructure(song, opt, { p, stage ->
            onProgress(p * 0.45f, stage)
        }, checkCancelled)
        // 解开存档 zip（保留全部条目原样，只动 db/）
        val entries = LinkedHashMap<String, ByteArray>()
        ZipInputStream(ByteArrayInputStream(saveZip)).use { zip ->
            var entry = zip.nextEntry
            while (entry != null) {
                if (!entry.isDirectory) entries[entry.name] = zip.readBytes()
                entry = zip.nextEntry
            }
        }
        val dbPrefix = when {
            entries.containsKey("db/CURRENT") -> "db/"
            else -> entries.keys.firstOrNull { it.endsWith("db/CURRENT") }
                ?.removeSuffix("CURRENT")
                ?: throw IllegalArgumentException("存档里找不到 db/CURRENT，不是解密存档")
        }
        val manifestName = String(entries[dbPrefix + "CURRENT"]!!, Charsets.UTF_8).trim()
        val manifestBytes = entries[dbPrefix + manifestName]
            ?: throw IllegalArgumentException("存档缺少 MANIFEST 文件")
        val info = LevelDb.parseManifest(manifestBytes)
        val maxExisting = entries.keys
            .filter { it.startsWith(dbPrefix) }
            .mapNotNull { LevelDb.fileNumberOf(it.removePrefix(dbPrefix)) }
            .maxOrNull() ?: 0L
        val newFileNum = maxOf(info.nextFile, maxExisting + 1)
        // 扫描存活表最大 sequence，避免与已有记录冲突
        var maxSeq = info.lastSequence
        for (num in info.liveTables) {
            val tableBytes = entries[dbPrefix + String.format(Locale.US, "%06d.ldb", num)]
                ?: entries[dbPrefix + String.format(Locale.US, "%06d.sst", num)]
                ?: continue
            maxSeq = maxOf(maxSeq, LevelDb.maxSequenceInTable(tableBytes))
        }
        onProgress(0.62f, "扫描原存档数据库…")
        checkCancelled()
        val key = "structuretemplate_${opt.structureName}".toByteArray(Charsets.UTF_8)
        val seq = maxSeq + 1
        onProgress(0.66f, "打包数据库…")
        val table = LevelDb.buildTable(listOf(key to template), seqStart = seq) { f ->
            onProgress(0.66f + 0.16f * f, "打包数据库…")
        }
        val edit = LevelDb.buildVersionEdit(
            nextFile = newFileNum + 1,
            lastSequence = seq,
            fileNum = newFileNum,
            fileSize = table.bytes.size.toLong(),
            smallest = table.smallest,
            largest = table.largest,
        )
        entries[dbPrefix + String.format(Locale.US, "%06d.ldb", newFileNum)] = table.bytes
        entries[dbPrefix + manifestName] = LevelDb.appendLogRecord(manifestBytes, edit)
        checkCancelled()
        onProgress(0.85f, "压缩存档 zip…")
        val out = ByteArrayOutputStream()
        ZipOutputStream(out).apply { setLevel(1) }.use { zip ->
            for ((name, data) in entries) {
                zip.putNextEntry(ZipEntry(name))
                zip.write(data)
                zip.closeEntry()
            }
        }
        onProgress(1f, "导出完成")
        return out.toByteArray()
    }
}

/** 极简小端 NBT 读取（回读校验用）。 */
internal class NbtReader(private val data: ByteArray) {
    private var pos = 0

    fun readRoot(): Map<String, Any?> {
        val type = data[pos++].toInt()
        require(type == 10) { "NBT 根不是 compound" }
        readName()
        return readCompound()
    }

    /**
     * 流式扫描结构 NBT：返回 (size 列表, block_position_data 条目数)。
     * 只沿 structure/palette/default/block_position_data 路径走，其余跳读，
     * 不为每个方块实体建 Map（旧版回读 2.4 万实体建嵌套 Map 很慢）。
     */
    fun scanStructure(): Pair<List<Int>, Int> {
        val type = data[pos++].toInt()
        require(type == 10) { "NBT 根不是 compound" }
        readName()
        var sizeList = emptyList<Int>()
        var entityCount = -1
        while (true) {
            val fieldType = data[pos++].toInt()
            if (fieldType == 0) break
            when (readName()) {
                "size" -> {
                    val elemType = data[pos++].toInt()
                    val len = readIntRaw()
                    sizeList = List(len) {
                        require(elemType == 3) { "size 元素不是 int" }
                        readIntRaw()
                    }
                }
                "structure" -> entityCount = scanStructureBody()
                else -> skipPayload(fieldType)
            }
        }
        return sizeList to entityCount
    }

    private fun scanStructureBody(): Int {
        var entityCount = -1
        while (true) {
            val fieldType = data[pos++].toInt()
            if (fieldType == 0) break
            if (readName() == "palette") {
                while (true) {
                    val paletteType = data[pos++].toInt()
                    if (paletteType == 0) break
                    if (readName() == "default") {
                        while (true) {
                            val defaultType = data[pos++].toInt()
                            if (defaultType == 0) break
                            if (readName() == "block_position_data") {
                                entityCount = 0
                                while (true) {
                                    val entryType = data[pos++].toInt()
                                    if (entryType == 0) break
                                    readName()
                                    skipPayload(entryType)
                                    entityCount++
                                }
                            } else {
                                skipPayload(defaultType)
                            }
                        }
                    } else {
                        skipPayload(paletteType)
                    }
                }
            } else {
                skipPayload(fieldType)
            }
        }
        return entityCount
    }

    private fun readIntRaw(): Int {
        var v = 0
        for (i in 0..3) v = v or ((data[pos + i].toInt() and 0xFF) shl (8 * i))
        pos += 4
        return v
    }

    private fun skipName() {
        val len = (data[pos].toInt() and 0xFF) or ((data[pos + 1].toInt() and 0xFF) shl 8)
        pos += 2 + len
    }

    private fun skipPayload(type: Int) {
        when (type) {
            1 -> pos += 1
            2 -> pos += 2
            3, 5 -> pos += 4
            4, 6 -> pos += 8
            7 -> pos += 4 + readIntRawAt(pos)
            8 -> skipName()
            9 -> {
                val elemType = data[pos++].toInt()
                val len = readIntRaw()
                repeat(len) { skipPayload(elemType) }
            }
            10 -> {
                while (true) {
                    val fieldType = data[pos++].toInt()
                    if (fieldType == 0) break
                    skipName()
                    skipPayload(fieldType)
                }
            }
            11 -> pos += 4 + 4 * readIntRawAt(pos)
            12 -> pos += 4 + 8 * readIntRawAt(pos)
            else -> throw IllegalArgumentException("未知 NBT 类型 $type")
        }
    }

    private fun readIntRawAt(offset: Int): Int {
        var v = 0
        for (i in 0..3) v = v or ((data[offset + i].toInt() and 0xFF) shl (8 * i))
        return v
    }

    private fun readName(): String {
        val len = (data[pos].toInt() and 0xFF) or ((data[pos + 1].toInt() and 0xFF) shl 8)
        pos += 2
        val s = String(data, pos, len, Charsets.UTF_8)
        pos += len
        return s
    }

    private fun readCompound(): Map<String, Any?> {
        val map = LinkedHashMap<String, Any?>()
        while (true) {
            val type = data[pos++].toInt()
            if (type == 0) break
            val name = readName()
            map[name] = readPayload(type)
        }
        return map
    }

    private fun readPayload(type: Int): Any? = when (type) {
        1 -> data[pos++].toInt()
        2 -> {
            val v = (data[pos].toInt() and 0xFF) or ((data[pos + 1].toInt() and 0xFF) shl 8)
            pos += 2; v
        }
        3 -> {
            var v = 0
            for (i in 0..3) v = v or ((data[pos + i].toInt() and 0xFF) shl (8 * i))
            pos += 4; v
        }
        4 -> {
            var v = 0L
            for (i in 0..7) v = v or ((data[pos + i].toLong() and 0xFF) shl (8 * i))
            pos += 8; v
        }
        5 -> { pos += 4; 0f }
        6 -> { pos += 8; 0.0 }
        7 -> {
            val len = readPayload(3) as Int
            val b = data.copyOfRange(pos, pos + len); pos += len; b
        }
        8 -> readName()
        9 -> {
            val elemType = data[pos++].toInt()
            val len = readPayload(3) as Int
            List(len) { readPayload(elemType) }
        }
        10 -> readCompound()
        11 -> {
            val len = readPayload(3) as Int
            List(len) { readPayload(3) }
        }
        12 -> {
            val len = readPayload(3) as Int
            List(len) { readPayload(4) }
        }
        else -> throw IllegalArgumentException("未知 NBT 类型 $type")
    }

    /** 带类型读取根 compound 字段（level.dat 回写用）。 */
    fun readTypedRootFields(): LinkedHashMap<String, NbtValue> {
        val type = data[pos++].toInt()
        require(type == 10) { "NBT 根不是 compound" }
        readName()
        return readTypedCompound()
    }

    private fun readTypedCompound(): LinkedHashMap<String, NbtValue> {
        val map = LinkedHashMap<String, NbtValue>()
        while (true) {
            val type = data[pos++].toInt()
            if (type == 0) break
            val fieldName = readName()
            map[fieldName] = readTypedPayload(type)
        }
        return map
    }

    private fun readTypedPayload(type: Int): NbtValue = when (type) {
        1 -> NbtValue.ByteVal(data[pos++].toInt())
        2 -> {
            val v = (data[pos].toInt() and 0xFF) or ((data[pos + 1].toInt() and 0xFF) shl 8)
            pos += 2
            NbtValue.ShortVal(v)
        }
        3 -> NbtValue.IntVal(readPayload(3) as Int)
        4 -> NbtValue.LongVal(readPayload(4) as Long)
        5 -> {
            var bits = 0
            for (i in 0..3) bits = bits or ((data[pos + i].toInt() and 0xFF) shl (8 * i))
            pos += 4
            NbtValue.FloatVal(bits)
        }
        6 -> {
            var bits = 0L
            for (i in 0..7) bits = bits or ((data[pos + i].toLong() and 0xFF) shl (8 * i))
            pos += 8
            NbtValue.DoubleVal(bits)
        }
        7 -> {
            val len = readPayload(3) as Int
            val bytes = data.copyOfRange(pos, pos + len)
            pos += len
            NbtValue.ByteArrayVal(bytes)
        }
        8 -> NbtValue.Str(readName())
        9 -> {
            val elemType = data[pos++].toInt()
            val len = readPayload(3) as Int
            NbtValue.ListVal(elemType, List(len) { readTypedPayload(elemType) })
        }
        10 -> NbtValue.CompoundVal(readTypedCompound())
        11 -> {
            val len = readPayload(3) as Int
            NbtValue.IntArrayVal(IntArray(len) { readPayload(3) as Int })
        }
        12 -> {
            val len = readPayload(3) as Int
            NbtValue.LongArrayVal(LongArray(len) { readPayload(4) as Long })
        }
        else -> throw IllegalArgumentException("未知 NBT 类型 $type")
    }
}

/** 带类型 NBT 值（level.dat 解析后原样回写用，保类型与顺序）。 */
internal sealed class NbtValue {
    data class ByteVal(val value: Int) : NbtValue()
    data class ShortVal(val value: Int) : NbtValue()
    data class IntVal(val value: Int) : NbtValue()
    data class LongVal(val value: Long) : NbtValue()
    data class FloatVal(val bits: Int) : NbtValue()
    data class DoubleVal(val bits: Long) : NbtValue()
    data class ByteArrayVal(val value: ByteArray) : NbtValue()
    data class Str(val value: String) : NbtValue()
    data class ListVal(val elemType: Int, val items: List<NbtValue>) : NbtValue()
    data class CompoundVal(val fields: LinkedHashMap<String, NbtValue>) : NbtValue()
    data class IntArrayVal(val value: IntArray) : NbtValue()
    data class LongArrayVal(val value: LongArray) : NbtValue()
}

internal fun NbtReader.readRootTyped(): LinkedHashMap<String, NbtValue> =
    readTypedRootFields()

internal fun writeTypedCompound(name: String, fields: Map<String, NbtValue>): ByteArray {
    val out = ByteArrayOutputStream()
    out.write(10)
    writeTypedName(out, name)
    writeTypedFields(out, fields)
    out.write(0)
    return out.toByteArray()
}

private fun writeTypedName(out: ByteArrayOutputStream, name: String) {
    val bytes = name.toByteArray(Charsets.UTF_8)
    out.write(bytes.size and 0xFF)
    out.write((bytes.size shr 8) and 0xFF)
    out.write(bytes)
}

private fun writeTypedFields(out: ByteArrayOutputStream, fields: Map<String, NbtValue>) {
    for ((fieldName, value) in fields) {
        out.write(nbtTypeOf(value))
        writeTypedName(out, fieldName)
        writeTypedPayload(out, value)
    }
}

private fun nbtTypeOf(value: NbtValue): Int = when (value) {
    is NbtValue.ByteVal -> 1
    is NbtValue.ShortVal -> 2
    is NbtValue.IntVal -> 3
    is NbtValue.LongVal -> 4
    is NbtValue.FloatVal -> 5
    is NbtValue.DoubleVal -> 6
    is NbtValue.ByteArrayVal -> 7
    is NbtValue.Str -> 8
    is NbtValue.ListVal -> 9
    is NbtValue.CompoundVal -> 10
    is NbtValue.IntArrayVal -> 11
    is NbtValue.LongArrayVal -> 12
}

private fun writeTypedPayload(out: ByteArrayOutputStream, value: NbtValue) {
    fun intLE(v: Int) {
        for (i in 0..3) out.write((v shr (8 * i)) and 0xFF)
    }
    fun longLE(v: Long) {
        for (i in 0..7) out.write(((v shr (8 * i)) and 0xFF).toInt())
    }
    when (value) {
        is NbtValue.ByteVal -> out.write(value.value and 0xFF)
        is NbtValue.ShortVal -> {
            out.write(value.value and 0xFF)
            out.write((value.value shr 8) and 0xFF)
        }
        is NbtValue.IntVal -> intLE(value.value)
        is NbtValue.LongVal -> longLE(value.value)
        is NbtValue.FloatVal -> intLE(value.bits)
        is NbtValue.DoubleVal -> longLE(value.bits)
        is NbtValue.ByteArrayVal -> {
            intLE(value.value.size)
            out.write(value.value)
        }
        is NbtValue.Str -> writeTypedName(out, value.value)
        is NbtValue.ListVal -> {
            out.write(value.elemType)
            intLE(value.items.size)
            for (item in value.items) writeTypedPayload(out, item)
        }
        is NbtValue.CompoundVal -> {
            writeTypedFields(out, value.fields)
            out.write(0)
        }
        is NbtValue.IntArrayVal -> {
            intLE(value.value.size)
            for (v in value.value) intLE(v)
        }
        is NbtValue.LongArrayVal -> {
            intLE(value.value.size)
            for (v in value.value) longLE(v)
        }
    }
}
