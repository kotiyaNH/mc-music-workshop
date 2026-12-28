package ci.kz.kotiya.midiplayer.workshop

// 模块化拆分：自 MusicExporter.kt 纯搬移，入口与逻辑不变。

enum class LayoutKind { DENSE, SPIRAL }

/** 导出进度回调：fraction 0..1，stage 为阶段文字（界面直接显示）。 */
typealias ExportProgress = (Float, String) -> Unit

/** 命令语法：网易版旧语法（真机实测）/ 国际版基岩当前语法。 */
enum class CommandSyntax { NETEASE, INTERNATIONAL }

/** 命令样式三档：跟随导出格式（自动档，按格式/存档探测建议）/ 网易旧语法 / 国际新语法。显式选择不被格式改写。 */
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
) {
    companion object {
        /** 白名单回退：恢复态/落盘的坏 blockId 不许让组合期
         * optionsFor 撞 require 闪退，回退结构方块。 */
        fun sanitizedBlockId(blockId: String?): String =
            blockId?.takeIf { id ->
                HIDDEN_BLOCK_PRESETS.any { it.first == id }
            } ?: "minecraft:structure_block"

        /** 全字段钳制构造：恢复态越界值一律钳回合法域。 */
        fun sanitized(
            enabled: Boolean,
            blockId: String?,
            slot: Int,
            count: Int,
        ): InventoryPreset = InventoryPreset(
            enabled = enabled,
            blockId = sanitizedBlockId(blockId),
            slot = slot.coerceIn(0, 35),
            count = count.coerceIn(1, 64),
        )
    }

    init {
        require(slot in 0..35) { "预置格位异常（$slot）" }
        require(count in 1..64) { "预置数量异常（$count）" }
        require(blockId in HIDDEN_BLOCK_PRESETS.map { it.first }) {
            "预置方块不在白名单内（$blockId）"
        }
        require(structureName.length <= 128 &&
            structureName.none { it.code < 0x20 || it.code == 0x7F }) {
            "预置结构名不合法"
        }
    }
}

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
    /** 自动档注入：按探测到的存档平台选语法；显式选择时为 false，探测只警告不改写。 */
    val syntaxAutoDetect: Boolean = false,
    /** 背包预置方块，默认关闭（关闭时不写玩家记录）。 */
    val inventoryPreset: InventoryPreset = InventoryPreset(),
    /** 多音色叠加：非鼓音符额外叠一条 layerSound（默认关）。 */
    val layerEnabled: Boolean = false,
    /** 叠加音色（默认铃铛）；原音色与它相同的不重复叠。 */
    val layerSound: Sound = Sound.BELL,
    /**
     * 世界包/注入副本的 db 加密状态，默认解密（明文）保持
     * 现行导出字节不变；ENCRYPTED 时 db 直接子文件
     * CURRENT、MANIFEST-数字、.ldb、.sst 加网易魔数头 XOR
     * （注入沿用原存档密钥，新世界用默认密钥）。
     * 结构 .mcstructure 无 db，不受此项影响。
     */
    val saveEncryption: SaveEncryption = SaveEncryption.DECRYPTED,
    /** 每桶行数（27.8.25）：无曲目默认 4000，有曲目自动建议，10..9000（含极限档）。 */
    val bucketLineCap: Int = McPlaysoundScan.RECOMMENDED_BUCKET_LINE_CAP,
    /** 塔生成坐标（27.8.27）：false 默认出生点附近，
     * true 用 towerX/Y/Z 作占地最小角。 */
    val towerOriginCustom: Boolean = false,
    val towerX: Int = 0,
    val towerY: Int = 10,
    val towerZ: Int = 4,
) {
    /** 塔占地最小角：自定义 XYZ 或出生点附近。 */
    fun towerOrigin(
        sizeX: Int,
        spawn: Triple<Int, Int, Int>? = null,
    ): Triple<Int, Int, Int> {
        if (towerOriginCustom) {
            return Triple(towerX, towerY, towerZ)
        }
        val s = spawn ?: Triple(0, 10, 0)
        return Triple(s.first - sizeX / 2, s.second, s.third + 4)
    }

    init {
        // 模型层全字段校验：坏值不许直达导出器（无声/坏档/命令注入）
        require(title.length <= 512 &&
            title.none { it.code < 0x20 || it.code == 0x7F }) {
            "曲目标题不合法"
        }
        require(structureName.isNotBlank() && structureName.length <= 128 &&
            structureName.none {
                it.code < 0x20 || it.code == 0x7F || it in "\"/\\"
            }) { "结构名不合法" }
        require(side in 2..2048) { "布局边长异常（$side）" }
        require(mutedChannels.all { it in 0..15 }) { "静音通道异常" }
        require(soundOverrides.keys.all { it in 0..15 }) { "音色覆盖通道异常" }
        require(transpose in -48..48) { "移调异常（$transpose）" }
        require(speed.isFinite() && speed in 0.05..20.0) {
            "变速异常（$speed）"
        }
        require(towerX in -30_000_000..30_000_000 &&
            towerZ in -30_000_000..30_000_000) {
            "塔生成坐标 XZ 超出范围"
        }
        require(towerY in -64..319) {
            "塔生成坐标 Y 超出 -64..319"
        }
        require(bucketLineCap in 10..9000) {
            "每桶行数异常（$bucketLineCap）"
        }
        require(channelVolumes.all { (ch, v) ->
            ch in 0..15 && v.isFinite() && v in 0.0..1.0
        }) { "通道音量异常" }
    }
}

data class Estimate(
    val blocks: Int,
    val sizeX: Int,
    val sizeY: Int,
    val sizeZ: Int,
    val events: Int,
    /** 未叠加（layerEnabled=false 口径）的命令数，界面显示叠加涨幅。 */
    val baseEvents: Int = events,
    /**
     * 超限标记：块数 >150k 或结构体积 >8M 时为 true。
     * estimate 超限不抛错、照常返回真数字 + 此标记，界面
     * 据此拦截/提示换布局，不再把超限误报成估算失败；
     * 真导出仍由布局上限硬拦。
     */
    val overLimit: Boolean = false,
    /** 超限原因（界面直接显示），未超限为 null。 */
    val overLimitReason: String? = null,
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

/** 注入回执：实际用的语法/预置是否生效/命令开关处理，UI 明示，不再假成功。 */
data class InjectResult(
    val syntax: CommandSyntax,
    val syntaxDetected: Boolean,
    val templateName: String,
    val presetApplied: Boolean,
    val presetNote: String,
    val commandsPatched: Boolean,
    val tableFileNum: Long,
    val sequence: Long,
    val warning: String?,
    /** 原存档 db 加密状态（自动识别）。 */
    val inputEncryption: SaveEncryption = SaveEncryption.DECRYPTED,
    /** 注入副本 db 加密状态（按导出选项）。 */
    val outputEncryption: SaveEncryption = SaveEncryption.DECRYPTED,
    /** 加密处理明示（识别/密钥来源/混杂情况），UI 直接显示。 */
    val encryptionNote: String = "存档明文，副本明文",
)
