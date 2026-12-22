package ci.kz.kotiya.midiplayer.workshop

import java.io.BufferedOutputStream
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileOutputStream
import java.util.Locale
import java.util.zip.ZipEntry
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

/**
 * 背包预置方块：导出存档时把一个隐藏方块放进玩家背包指定格。
 * 默认关闭，关闭时导出字节与旧版完全一致。
 * structureName 为空表示跟随 ExportOptions.structureName（仅结构方块用）。
 */
data class InventoryPreset(
    val enabled: Boolean = false,
    val blockId: String = "minecraft:structure_block",
    val slot: Int = 0,
    val count: Int = 1,
    val structureName: String = "",
)

/** 可预置的隐藏方块清单：方块 id 到中文名，界面下拉直接用。 */
val HIDDEN_BLOCK_PRESETS: List<Pair<String, String>> = listOf(
    "minecraft:structure_block" to "结构方块",
    "minecraft:command_block" to "命令方块",
    "minecraft:chain_command_block" to "连锁命令方块",
    "minecraft:repeating_command_block" to "循环命令方块",
    "minecraft:barrier" to "屏障",
    "minecraft:light_block" to "光源方块",
    "minecraft:structure_void" to "结构空位",
    "minecraft:deny" to "拒绝方块",
    "minecraft:allow" to "允许方块",
    "minecraft:border_block" to "边界方块",
)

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
    /** 背包预置方块，默认关闭（关闭时不写玩家记录）。 */
    val inventoryPreset: InventoryPreset = InventoryPreset(),
    /** 多音色叠加：非鼓音符额外叠一条 layerSound（默认关）。 */
    val layerEnabled: Boolean = false,
    /** 叠加音色（默认铃铛）；原音色与它相同的不重复叠。 */
    val layerSound: Sound = Sound.BELL,
)

data class Estimate(
    val blocks: Int,
    val sizeX: Int,
    val sizeY: Int,
    val sizeZ: Int,
    val events: Int,
    /** 未叠加（layerEnabled=false 口径）的命令数，界面显示叠加涨幅。 */
    val baseEvents: Int = events,
)


/** 模拟器方块（26.4.0）：与导出同一 buildBlocks+layoutPositions 口径。 */
data class SimBlock(
    val index: Int,
    val x: Int, val y: Int, val z: Int,
    val blockName: String,
    val command: String,
    /** 本块触发的绝对游戏刻（累计 TickDelay）。 */
    val tick: Int,
    /** 本块发声的音符（去重合并后口径，gamerule/title 块为空）。 */
    val notes: List<NoteEvent>,
)

/** 模拟器整塔：方块链 + 按钮 + 尺寸 + 总刻数。 */
data class Simulation(
    val blocks: List<SimBlock>,
    val buttonX: Int, val buttonY: Int, val buttonZ: Int,
    val sizeX: Int, val sizeY: Int, val sizeZ: Int,
    val totalTicks: Int,
    val syntax: CommandSyntax,
    val layout: LayoutKind,
)

/**
 * 命令方块音乐导出：去重 -> 命令链 -> 布局 -> .mcstructure NBT；
 * 平坦地图 zip 与注入解密存档副本（LevelDB 新表 + MANIFEST 追加）。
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
    fun effectiveNotes(song: MidiSong, opt: ExportOptions): List<NoteEvent> {
        val speedFactor = if (opt.speed > 0.0) opt.speed else 1.0
        // 音量归零（原曲力度 0 / 通道音量拉到 0）不生成命令：
        // volume<=0 的 playsound 本就无声，只白占命令方块。
        val base = song.notes.filter {
            it.channel !in opt.mutedChannels && it.volume > 0.0
        }.map { ev ->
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
        }
        if (!opt.layerEnabled) {
            // 通道音量倍率乘完可能归零（小音量取整到 0.00），同样滤掉
            return base.filter { it.volume > 0.0 }
                .sortedBy { it.gameTick } // 稳定排序，变速后仍保持时间序
        }
        val layered = ArrayList<NoteEvent>(base.size * 2)
        for (ev in base) {
            if (ev.sound == Sound.DRUMS || ev.sound == opt.layerSound) {
                layered.add(ev)
                continue
            }
            val splitVolume = round(ev.volume / sqrt(2.0) * 100.0) / 100.0
            layered.add(ev.copy(volume = splitVolume))
            layered.add(
                ev.copy(
                    sound = opt.layerSound,
                    volume = splitVolume,
                    pitch = MidiEngine.pitchFor(opt.layerSound, ev.midi),
                )
            )
        }
        // 叠加分摊取整后归零的同样不导出
        return layered.filter { it.volume > 0.0 }.sortedBy { it.gameTick }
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
        return out.ifBlank { fallback }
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

    /** 命令内曲名净化：换行/控制字符会截断 title 命令，换空格；超长截断防命令/NBT 膨胀。 */
    private fun sanitizeCommandTitle(raw: String): String {
        val cleaned = raw.map { ch ->
            if (ch.code < 0x20 || ch.code == 0x7F) ' ' else ch
        }.joinToString("").trim()
        return truncateUtf8(cleaned, 192).trim().ifBlank { "音乐" }
    }

    private fun soundIdOf(ev: NoteEvent): String =
        if (ev.sound == Sound.DRUMS) MidiEngine.drumSoundId(ev.midi) else ev.sound.id

    private fun fmtVol(v: Double): String {
        // 2 位小数去尾零缩短命令：0.85 / 0.5 / 1
        val s = String.format(Locale.US, "%.2f", round(v * 100.0) / 100.0)
        return s.trimEnd('0').trimEnd('.')
    }

    private fun fmtPitch(ev: NoteEvent): String {
        if (ev.sound == Sound.DRUMS) {
            return if (ev.pitch == ev.pitch.toLong().toDouble()) {
                ev.pitch.toLong().toString()
            } else ev.pitch.toString()
        }
        // 3 位小数足够（误差 <2 音分，听不出），去尾零：0.472 / 2.37 / 1
        return pitchFormatCache.getOrPut(ev.pitch) {
            String.format(Locale.US, "%.3f", ev.pitch).trimEnd('0').trimEnd('.')
        }
    }

    private val pitchFormatCache = java.util.concurrent.ConcurrentHashMap<Double, String>()

    private fun commandOf(ev: NoteEvent, volume: Double, syntax: CommandSyntax): String {
        // 声源抬到眼睛高度（脚底 +1.62）：与双耳同高同点，转向时声像不漂移、
        // 音量不忽大忽小（旧版在脚底，头部转动时相对方位变化明显）。
        return if (syntax == CommandSyntax.INTERNATIONAL) {
            // 国际版基岩当前语法（1.19.50+ execute 重写后）
            "execute as @a at @s positioned ~ ~1.62 ~ run playsound " +
                "note.${soundIdOf(ev)} @s ~ ~ ~ ${fmtVol(volume)} ${fmtPitch(ev)}"
        } else {
            // 网易版旧语法（真机实测，新 execute as/at/run 静默失败）
            "execute @a ~ ~1.62 ~ playsound note.${soundIdOf(ev)} @a ~~~ " +
                "${fmtVol(volume)} ${fmtPitch(ev)}"
        }
    }

    /**
     * 去重：同一刻同音色同音高只留一条（不同力度也合并，少一个命令方块
     * 就少一次 execute，减卡顿），音量按能量叠加 sqrt(Σv²) 封顶 1，
     * 与多条叠响听感一致。返回 (gameTick, command) 列表，保持时间序。
     */
    private fun dedupCommands(notes: List<NoteEvent>, syntax: CommandSyntax): List<Pair<Int, String>> {
        val groups = LinkedHashMap<Triple<Int, String, String>, Pair<NoteEvent, Double>>()
        for (ev in notes) {
            val key = Triple(ev.gameTick, soundIdOf(ev), fmtPitch(ev))
            val existing = groups[key]
            groups[key] = if (existing == null) ev to ev.volume * ev.volume
            else existing.first to existing.second + ev.volume * ev.volume
        }
        return groups.values.mapNotNull { (ev, energy) ->
            val vol = min(1.0, round(sqrt(energy) * 100.0) / 100.0)
            // 合并取整后音量归零的命令不导出（无声白占块）
            if (vol <= 0.0) null else ev.gameTick to commandOf(ev, vol, syntax)
        }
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


    /**
     * 构建模拟数据（26.4.0 MC 模拟器）：复用 buildBlocks 的命令链与
     * layoutPositions 的真实坐标，模拟看到的塔 = 导出的塔。
     * 音符按 dedupCommands 同一去重键合并（同刻同音色同音高留一条，
     * 音量能量叠加封顶 1），逐块挂到对应命令块上供发声。
     */
    fun buildSimulation(song: MidiSong, opt: ExportOptions): Simulation {
        val blocks = buildBlocks(song, opt)
        val (positions, button, size) = layoutPositions(blocks.size, opt)
        // 去重音符与命令一一对应：buildBlocks 中间段即 dedupCommands 顺序
        val notes = effectiveNotes(song, opt)
        val groups = LinkedHashMap<Triple<Int, String, String>, Pair<NoteEvent, Double>>()
        for (ev in notes) {
            val key = Triple(ev.gameTick, soundIdOf(ev), fmtPitch(ev))
            val existing = groups[key]
            groups[key] = if (existing == null) ev to ev.volume * ev.volume
            else existing.first to existing.second + ev.volume * ev.volume
        }
        // 与 dedupCommands 同口径：合并音量归零的不占命令块，
        // 否则模拟音符与命令块错位
        val dedupedNotes = groups.values.mapNotNull { (ev, energy) ->
            val vol = min(1.0, round(sqrt(energy) * 100.0) / 100.0)
            if (vol <= 0.0) null else ev.copy(volume = vol)
        }
        var tick = 0
        val simBlocks = blocks.mapIndexed { i, block ->
            tick += block.delay
            val pos = positions[i]
            // 0=gamerule 1=title 中间=音符命令 末=结束 title
            val blockNotes = if (i in 2 until blocks.size - 1) {
                listOfNotNull(dedupedNotes.getOrNull(i - 2))
            } else {
                emptyList()
            }
            SimBlock(
                index = i, x = pos.x, y = pos.y, z = pos.z,
                blockName = block.blockName, command = block.command,
                tick = tick, notes = blockNotes,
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
            // 按钮在首块上方一格（y=1）：小曲全在 y=0 时 sizeY 必须
            // 至少 2，否则按钮索引越出结构体积、折回覆盖第 2 个命令方块。
            size = intArrayOf(
                s,
                maxOf(2, (positions.maxOfOrNull { it.y } ?: 0) + 1),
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
        // 未叠加命令数（界面显示「叠加 +X」）；未开叠加时与 events 相同，
        // 不重复算一遍去重
        val baseEvents = if (opt.layerEnabled) {
            dedupCommands(
                effectiveNotes(song, opt.copy(layerEnabled = false)),
                opt.syntax,
            ).size
        } else {
            events
        }
        val blocks = events + 3
        // 与布局同一上限+实际边长：超限估算阶段就报错，不留到导出 OOM
        val s = checkLayoutLimits(blocks, opt)
        val size = if (opt.layout == LayoutKind.DENSE) {
            intArrayOf(s, (blocks + s * s - 1) / (s * s), s + 1)
        } else {
            intArrayOf(s, spiralHeight(blocks, s), s)
        }
        return Estimate(blocks, size[0], size[1], size[2], events, baseEvents)
    }

    /** 导出前真实命令样例（与正式导出同一去重/语法口径）。 */
    fun commandPreview(song: MidiSong, opt: ExportOptions, limit: Int = 5): List<String> {
        val head = if (opt.syntax == CommandSyntax.INTERNATIONAL) {
            "gamerule commandblockoutput false"
        } else {
            "gamerule commandBlockOutput false"
        }
        val cmds = dedupCommands(effectiveNotes(song, opt), opt.syntax)
            .take(limit.coerceAtLeast(1)).map { it.second }
        return listOf(head) + cmds
    }

    /** 音符密度分桶（0..1，预览条用）：按游戏刻等分 bucketCount 段。 */
    fun noteDensity(song: MidiSong, opt: ExportOptions, bucketCount: Int = 48): List<Float> {
        val notes = effectiveNotes(song, opt)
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
                preset.structureName.ifBlank { opt.structureName },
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
        fun parseInventoryItems(
            payloadStart: Int,
            expectedEnd: Int,
        ): List<Pair<IntRange, Int?>> {
            pos = payloadStart
            if (u8() != 10) fail() // 元素必须是 compound
            val count = intLE()
            if (count < 0 || count > 1000) fail()
            val items = ArrayList<Pair<IntRange, Int?>>(count)
            repeat(count) {
                val itemStart = pos
                var slotValue: Int? = null
                while (true) {
                    val fieldType = u8()
                    if (fieldType == 0) break
                    val name = readName()
                    if (name == "Slot" && fieldType == 1) {
                        need(1)
                        slotValue = data[pos].toInt() // byte 有符号，格号 0..35
                        pos += 1
                    } else {
                        skipPayload(fieldType, name, 1)
                    }
                }
                items.add((itemStart until pos) to slotValue)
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

    // ---------- 平坦地图 zip（网易版） ----------
    /**
     * 网易版平坦世界：塔直接预生成在区块里（与 .mcworld 同一
     * 区块生成），level.dat 用网易模板、命令用网易旧语法
     * （buildWorldZip 按 international 内部覆盖，不靠调用方），进游戏按按钮即播。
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
     * 命令用国际版语法（buildWorldZip 按 international 内部覆盖，不靠调用方）。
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
        // 语法由导出格式决定，内部按 international 覆盖：调用方传错
        // syntax 也不再生成无声世界（.mcworld=国际、网易 zip=旧语法）
        val effectiveOpt = opt.copy(
            syntax = if (international) {
                CommandSyntax.INTERNATIONAL
            } else {
                CommandSyntax.NETEASE
            },
        )
        onProgress(0.02f, "生成命令链…")
        val blocks = buildBlocks(song, effectiveOpt)
        checkCancelled()
        onProgress(0.08f, "布局命令方块塔…")
        val (positions, button, size) = layoutPositions(blocks.size, effectiveOpt)
        val originX = -size[0] / 2
        val originY = 10
        val originZ = 4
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
                blocks, effectiveOpt, onProgress, checkCancelled, 0.55f, 0.72f,
            )
            val templateKey = "structuretemplate_${effectiveOpt.structureName}"
                .toByteArray(Charsets.UTF_8)
            records.add(templateKey to template)
        } else {
            onProgress(0.6f, "大曲跳过兜底模板（塔已预生成）…")
        }
        if (effectiveOpt.inventoryPreset.enabled) {
            records.add(LOCAL_PLAYER_KEY to buildDefaultPlayer(song, effectiveOpt))
        }
        checkCancelled()
        val worldName = "音乐演示-${effectiveOpt.title}".take(32)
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
            if (!international) {
                entry("db/presets.json", "{}".toByteArray(Charsets.UTF_8))
            }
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

    // ---------- 注入解密存档副本（流式） ----------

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
    ) {
        require(saveFile.canonicalPath != outFile.canonicalPath) {
            "注入输出不能覆盖原存档"
        }
        outFile.parentFile?.mkdirs()
        try {
            injectStreaming(
                saveFile, outFile, song, opt, onProgress, checkCancelled,
            )
        } catch (e: Exception) {
            outFile.delete()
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
    ) {
        val buffer = ByteArray(64 * 1024)
        // 单条目整读上限：CURRENT/MANIFEST 本应很小，单张
        // .ldb 也远小于整存档；超限直接报错防 zip 虚报大小
        // /单表接近 1GB 把内存爆掉（实际读字节数同样校验，
        // 不只信 entry.size 元数据）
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
        java.util.zip.ZipFile(saveFile).use { zip ->
            // 条目索引：同名只留最后一条（与旧版 Map 口径一致），
            // 只存条目元数据，不读内容
            val lastIndex = HashMap<String, Int>()
            val all = ArrayList<ZipEntry>()
            val enumeration = zip.entries()
            while (enumeration.hasMoreElements()) {
                val entry = enumeration.nextElement()
                if (entry.isDirectory) continue
                lastIndex[entry.name] = all.size
                all.add(entry)
            }
            val entries = all.filterIndexed { index, entry ->
                lastIndex[entry.name] == index
            }
            val byName = entries.associateBy { it.name }
            val dbPrefix = when {
                byName.containsKey("db/CURRENT") -> "db/"
                else -> entries.firstOrNull {
                    it.name.endsWith("db/CURRENT")
                }?.name?.removeSuffix("CURRENT")
                    ?: throw IllegalArgumentException(
                        "存档里找不到 db/CURRENT，不是解密存档",
                    )
            }
            // WAL 检查：db/*.log 非空说明还有未落盘到 SSTable 的记录，
            // 本注入只扫 .ldb/.sst、不回放 WAL，直接注入会丢这部分
            // 数据甚至损坏存档。拒绝注入，让用户先正常退出游戏。
            val walName = entries.firstOrNull { entry ->
                entry.size > 0 && entry.name.startsWith(dbPrefix) &&
                    !entry.name.removePrefix(dbPrefix).contains('/') &&
                    entry.name.lowercase(Locale.US).endsWith(".log")
            }?.name?.removePrefix(dbPrefix)
            require(walName == null) {
                "存档数据库还有未落盘的日志（db/$walName 非空），" +
                    "直接注入可能丢数据或损坏存档，已拒绝注入。" +
                    "请先在游戏里打开这个存档，正常保存退出后，" +
                    "再重新导出/解密存档，然后重试注入。"
            }
            val template = buildStructure(song, opt, { p, stage ->
                onProgress(p * 0.45f, stage)
            }, checkCancelled)
            val manifestName = String(
                readEntryBytes(
                    zip, byName.getValue(dbPrefix + "CURRENT"),
                    64L * 1024,
                ),
                Charsets.UTF_8,
            ).trim()
            require(
                manifestName.isNotEmpty() &&
                    !manifestName.contains('/') &&
                    !manifestName.contains('\\') &&
                    manifestName != "..",
            ) { "存档 CURRENT 指向的 MANIFEST 名不合法" }
            val manifestEntry = byName[dbPrefix + manifestName]
                ?: throw IllegalArgumentException("存档缺少 MANIFEST 文件")
            val manifestBytes = readEntryBytes(
                zip, manifestEntry, 16L * 1024 * 1024,
            )
            val info = LevelDb.parseManifest(manifestBytes)
            val maxExisting = entries
                .filter { it.name.startsWith(dbPrefix) }
                .mapNotNull {
                    LevelDb.fileNumberOf(it.name.removePrefix(dbPrefix))
                }
                .maxOrNull() ?: 0L
            val newFileNum = maxOf(info.nextFile, maxExisting + 1)
            // 扫描存活表最大 sequence（逐表读、读完即弃），避免与
            // 已有记录冲突；开预置时顺带找最新 seq 的本地玩家记录。
            var maxSeq = info.lastSequence
            var latestPlayer: ByteArray? = null
            var latestPlayerSeq = -1L
            for (num in info.liveTables) {
                checkCancelled()
                // MANIFEST 引用的表缺失 = 残缺存档：旧版 continue 跳过会
                // 在残缺库上继续注入（seq/玩家扫描不全），改为拒绝注入
                val tableEntry = byName[
                    dbPrefix + String.format(Locale.US, "%06d.ldb", num)
                ] ?: byName[
                    dbPrefix + String.format(Locale.US, "%06d.sst", num)
                ] ?: throw IllegalArgumentException(
                    "存档残缺：MANIFEST 引用的表文件 " +
                        String.format(Locale.US, "%06d.ldb", num) +
                        " 缺失，已拒绝注入。请重新导出/解密完整存档后重试。",
                )
                val tableBytes = readEntryBytes(
                    zip, tableEntry, 256L * 1024 * 1024,
                )
                if (opt.inventoryPreset.enabled) {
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
                        val isPlayer =
                            ikey.size == LOCAL_PLAYER_KEY.size + 8 &&
                                LOCAL_PLAYER_KEY.indices.all {
                                    ikey[it] == LOCAL_PLAYER_KEY[it]
                                }
                        // 删除墓碑（type=0）同样参与 seq 竞争：墓碑最新时
                        // 玩家已删除，不能让更旧的值记录复活被预置
                        if (isPlayer && recordSeq > latestPlayerSeq &&
                            (tag and 0xFF) in 0L..1L
                        ) {
                            latestPlayerSeq = recordSeq
                            latestPlayer = if ((tag and 0xFF) == 1L) {
                                value
                            } else {
                                null
                            }
                        }
                    }
                } else {
                    maxSeq = maxOf(
                        maxSeq, LevelDb.maxSequenceInTable(tableBytes),
                    )
                }
            }
            onProgress(0.62f, "扫描原存档数据库…")
            checkCancelled()
            val key = "structuretemplate_${opt.structureName}"
                .toByteArray(Charsets.UTF_8)
            val records = ArrayList<Pair<ByteArray, ByteArray>>()
            records.add(key to template)
            if (opt.inventoryPreset.enabled) {
                // 只在已有本地玩家记录上字节级换背包格；无记录（或最新
                // 是删除墓碑）不合成默认玩家——合成会覆盖游戏本应生成/
                // 恢复的玩家状态。无玩家/解析失败都放弃预置，继续原注入。
                val playerRecord = try {
                    latestPlayer?.let { patchPlayerInventory(it, song, opt) }
                } catch (_: Exception) {
                    null
                }
                if (playerRecord != null) {
                    records.add(LOCAL_PLAYER_KEY to playerRecord)
                }
            }
            val seq = maxSeq + 1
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
            ZipOutputStream(
                BufferedOutputStream(FileOutputStream(outFile)),
            ).apply { setLevel(1) }.use { outZip ->
                for (entry in entries) {
                    checkCancelled()
                    outZip.putNextEntry(ZipEntry(entry.name))
                    if (entry.name == dbPrefix + manifestName) {
                        outZip.write(newManifest)
                    } else {
                        zip.getInputStream(entry).use { input ->
                            while (true) {
                                checkCancelled()
                                val n = input.read(buffer)
                                if (n < 0) break
                                outZip.write(buffer, 0, n)
                                copiedBytes += n
                                onProgress(
                                    0.85f + 0.14f *
                                        (copiedBytes.toFloat() / totalBytes),
                                    "压缩存档 zip…",
                                )
                            }
                        }
                    }
                    outZip.closeEntry()
                }
                outZip.putNextEntry(ZipEntry(newTableName))
                outZip.write(table.bytes)
                outZip.closeEntry()
            }
        }
        onProgress(1f, "导出完成")
    }

    /** 旧 ByteArray 入口（兼容保留）：经临时文件走流式实现。 */
    fun injectIntoSaveZip(
        saveZip: ByteArray,
        song: MidiSong,
        opt: ExportOptions,
        onProgress: ExportProgress,
        checkCancelled: () -> Unit = {},
    ): ByteArray {
        val input = File.createTempFile("ws-inject-in", ".zip")
        val output = File.createTempFile("ws-inject-out", ".zip")
        try {
            input.writeBytes(saveZip)
            injectIntoSaveZipToFile(
                input, output, song, opt, onProgress, checkCancelled,
            )
            return output.readBytes()
        } finally {
            input.delete()
            output.delete()
        }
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
