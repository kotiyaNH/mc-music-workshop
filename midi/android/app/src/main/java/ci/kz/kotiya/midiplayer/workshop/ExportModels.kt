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
// 模块化拆分：自 MusicExporter.kt 纯搬移，入口与逻辑不变。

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
