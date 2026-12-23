package ci.kz.kotiya.midiplayer

import android.util.Base64
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.spring
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import ci.kz.kotiya.midiplayer.workshop.CommandStyle
import ci.kz.kotiya.midiplayer.workshop.CommandSyntax
import ci.kz.kotiya.midiplayer.workshop.Estimate
import ci.kz.kotiya.midiplayer.workshop.ExportOptions
import ci.kz.kotiya.midiplayer.workshop.HIDDEN_BLOCK_PRESETS
import ci.kz.kotiya.midiplayer.workshop.InventoryPreset
import ci.kz.kotiya.midiplayer.workshop.LayoutKind
import ci.kz.kotiya.midiplayer.workshop.MidiEngine
import ci.kz.kotiya.midiplayer.workshop.MidiSong
import ci.kz.kotiya.midiplayer.workshop.MusicExporter
import ci.kz.kotiya.midiplayer.workshop.Sound
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlin.math.roundToInt

// MC 工坊面板：配色对齐播放器壳黑白灰调色板（深浅跟随主题）。
// 工坊底用 CardFill（60%）：Win.Panel 深色仅白 6%，
// 叠在窗口玻璃上几乎全透、下层文字透进工坊叠字
internal val WsBg: Color get() = Win.CardFill
internal val WsPanelHigh: Color get() = Win.ButtonBg
internal val WsBorder: Color get() = Win.Border
internal val WsText: Color get() = Win.TextMain
internal val WsDim: Color get() = Win.TextDim
internal val WsGreen: Color get() = Win.Green
internal val WsGreenSoft: Color get() = Win.GreenSoft
internal val WsDanger: Color get() = Win.Danger

/** 与旧 MC 工坊一致的结构名默认值。 */
private const val WS_STRUCTURE_NAME = "mystructure:音乐"

private enum class WsExportKind(
    val label: String,
    val ext: String,
    val desc: String,
) {
    FLAT_ZIP(
        "网易版世界 zip（推荐）", "zip",
        "网易版导入存档，塔已预生成按按钮即播；语法跟随上方选择，不匹配会警告",
    ),
    STRUCTURE(
        "结构文件 .mcstructure", "mcstructure",
        "放进已有存档用结构方块加载；语法跟随上方选择",
    ),
    INJECT_SAVE(
        "注入存档副本…", "zip",
        "点此选解密存档 zip（只读，原存档不动）→ 生成注入副本" +
            "→ 在保存框另存副本；语法跟随上方选择",
    ),
    MCWORLD(
        "国际版世界 .mcworld", "mcworld",
        "国际基岩世界；语法跟随上方选择，不匹配会警告",
    ),
}

/**
 * MC 工坊：把曲库 MIDI 转成命令方块音乐（.mcworld / 平坦地图 zip / .mcstructure）。
 * 生成在后台线程跑，完成后经 [onExport] 交主界面文件选择器落盘。
 */
@Composable
internal fun WorkshopPanel(
    currentSong: Song?,
    songs: List<Song>,
    // 混音台状态（属于正在播放的曲目；工坊选了别的曲时不带入）
    mutedChannels: Set<Int> = emptySet(),
    soloChannels: Set<Int> = emptySet(),
    channelUserVolumes: Map<Int, Float> = emptyMap(),
    transpose: Int = 0,
    // 注入存档：选择器选中的解密存档 zip + 时间戳
    savePick: Pair<java.io.File, Long>? = null,
    onPickSave: () -> Unit = {},
    onExport: (java.io.File, String) -> Unit,
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()

    // 工坊曲目：默认跟随正在播放的曲目，点选列表后固定为所选（id 持久化，
    // 曲目被删时自动回落到当前播放曲）。
    val wsOptions = remember { WorkshopPrefs.loadOptions(context) }
    var pickedId by rememberSaveable {
        mutableStateOf(wsOptions.pickedSongId)
    }
    val picked = songs.firstOrNull { it.id == pickedId }
    val song = picked ?: currentSong
    // 工坊显示名与曲库同口径：别名 > 哈希名「未命名曲目 N」
    // > 原名；当前播放曲不在曲库列表时哈希名也兜底未命名，
    // 工坊里永不直出哈希长名（导出默认歌名同走此名）。
    val displayNames = remember(songs) {
        libraryDisplayNames(songs, loadLibraryAliases(context))
    }
    fun displayTitle(s: Song?): String = s?.let {
        displayNames[it.id]
            ?: if (isHashLikeTitle(it.title)) "未命名曲目" else it.title
    } ?: "音乐"

    // 语法切换：独立模块二选一，与设置页共用同一数据源
    val wsPrefs = remember {
        context.getSharedPreferences(
            "midi_player", android.content.Context.MODE_PRIVATE,
        )
    }
    // 语法单一数据源 command_style（WorkshopPrefs）：设置页
    // 改了这里下次打开/重组即生效。三档：FOLLOW 自动档按
    // 格式/存档探测建议；显式网易/国际不被格式改写，
    // 不匹配只警告确认，决定权在用户。
    var syntaxTick by remember { mutableStateOf(0) }
    val syntaxName = remember(syntaxTick) {
        WorkshopPrefs.styleName(context)
    }
    val commandStyle = CommandStyle.entries
        .firstOrNull { it.name == syntaxName } ?: CommandStyle.NETEASE
    // 预览/估算口径：显式选择即该语法；自动档预览用网易
    // （.mcworld 导出时按自动档建议国际，样例区明示）
    val syntax = when (commandStyle) {
        CommandStyle.INTERNATIONAL -> CommandSyntax.INTERNATIONAL
        else -> CommandSyntax.NETEASE
    }
    // 语法与目标不匹配的警告确认键（kind+语法）：第一次点
    // 只警告，再点才导；换语法/换曲重置
    var mismatchConfirmedKey by remember { mutableStateOf("") }
    fun setStyle(next: CommandStyle) {
        mismatchConfirmedKey = ""
        WorkshopPrefs.setSyntax(context, next.name)
        syntaxTick++
    }
    fun effectiveSyntaxFor(kind: WsExportKind): CommandSyntax =
        when (commandStyle) {
            CommandStyle.FOLLOW -> commandStyle.resolve(
                kind == WsExportKind.MCWORLD,
            )
            CommandStyle.NETEASE -> CommandSyntax.NETEASE
            CommandStyle.INTERNATIONAL -> CommandSyntax.INTERNATIONAL
        }
    fun syntaxMismatch(kind: WsExportKind): String? {
        if (commandStyle == CommandStyle.FOLLOW) return null
        val eff = effectiveSyntaxFor(kind)
        return when {
            kind == WsExportKind.MCWORLD &&
                eff == CommandSyntax.NETEASE ->
                ".mcworld 是国际版世界格式，你选的是网易旧语法，" +
                    "国际版里可能无声"
            kind == WsExportKind.FLAT_ZIP &&
                eff == CommandSyntax.INTERNATIONAL ->
                "网易版世界 zip 你选的是国际新语法，" +
                    "网易版导入会无声"
            (kind == WsExportKind.STRUCTURE ||
                kind == WsExportKind.INJECT_SAVE) &&
                eff == CommandSyntax.INTERNATIONAL ->
                "当前是国际新语法，导出的" +
                    if (kind == WsExportKind.STRUCTURE) {
                        "结构文件"
                    } else {
                        "注入副本"
                    } + "在网易版里会无声（语法不兼容）"
            else -> null
        }
    }
    var layoutName by rememberSaveable {
        mutableStateOf(wsOptions.layoutName)
    }
    val layout = LayoutKind.entries.firstOrNull { it.name == layoutName }
        ?: LayoutKind.SPIRAL
    // 音色覆盖（通道 -> 音色），换曲清空；背包预置设置持久化。
    var soundOverrides by remember {
        mutableStateOf<Map<Int, Sound>>(emptyMap())
    }
    // 多音色叠加（开关 + 叠加音色，持久化；默认关/铃铛）
    var layerEnabled by rememberSaveable {
        mutableStateOf(wsOptions.layerEnabled)
    }
    var layerSoundName by rememberSaveable {
        mutableStateOf(wsOptions.layerSoundName)
    }
    val layerSound = Sound.entries.firstOrNull { it.name == layerSoundName }
        ?: Sound.BELL
    var presetEnabled by rememberSaveable {
        mutableStateOf(wsOptions.presetEnabled)
    }
    var presetBlockId by rememberSaveable {
        // 持久化值不在白名单（损坏/旧版）回落默认，显示与导出一致
        mutableStateOf(
            wsOptions.presetBlockId.takeIf { id ->
                HIDDEN_BLOCK_PRESETS.any { it.first == id }
            } ?: "minecraft:structure_block",
        )
    }
    var presetSlot by rememberSaveable {
        mutableStateOf(wsOptions.presetSlot)
    }
    var presetCount by rememberSaveable {
        mutableStateOf(wsOptions.presetCount)
    }

    var parsed by remember { mutableStateOf<MidiSong?>(null) }
    var parseError by remember { mutableStateOf<String?>(null) }
    var estimate by remember { mutableStateOf<Estimate?>(null) }
    var commandSamples by remember { mutableStateOf<List<String>>(emptyList()) }
    var density by remember { mutableStateOf<List<Float>>(emptyList()) }
    var estimateError by remember { mutableStateOf<String?>(null) }
    // 估算进行中：设置变化后旧 estimate 立即失效，期间禁止导出，
    // 防拿旧设置的 events>0 放行新设置（可能已无命令）
    var estimating by remember { mutableStateOf(false) }
    var side by remember { mutableStateOf(16) }

    var exporting by remember { mutableStateOf(false) }
    var progress by remember { mutableStateOf(0f) }
    var stage by remember { mutableStateOf("") }
    var exportJob by remember { mutableStateOf<Job?>(null) }
    var status by remember { mutableStateOf<String?>(null) }
    // 是否把混音台静音/独奏/音量/移调带入导出。默认关：
    // 静音/通道音量 0 静默带入是导出无声的 P1 根因之一，
    // 要带入须用户在 05 模块显式打开并看清带入清单。
    var applyMixer by rememberSaveable {
        mutableStateOf(wsPrefs.getBoolean("workshop_apply_mixer", false))
    }
    var mixerConfirmed by remember { mutableStateOf(false) }
    // 风险快照变化即失效确认（确认后又静音/拉零须重新警告）
    LaunchedEffect(
        mutedChannels, soloChannels, channelUserVolumes, applyMixer,
    ) { mixerConfirmed = false }
    var showAllExports by rememberSaveable {
        mutableStateOf(wsOptions.showAllExports)
    }
    // 工坊选项真持久化：任一选项变化即落盘（重启仍在，
    // 不只靠 rememberSaveable 的进程内保存）
    LaunchedEffect(
        layoutName, layerEnabled, layerSoundName, presetEnabled,
        presetBlockId, presetSlot, presetCount, pickedId,
        showAllExports,
    ) {
        WorkshopPrefs.saveOptions(
            context,
            WorkshopPrefs.Options(
                layoutName = layoutName,
                layerEnabled = layerEnabled,
                layerSoundName = layerSoundName,
                presetEnabled = presetEnabled,
                presetBlockId = presetBlockId,
                presetSlot = presetSlot,
                presetCount = presetCount,
                pickedSongId = pickedId,
                showAllExports = showAllExports,
            ),
        )
    }
    // 只存缓存文件路径，不常驻大 ByteArray（26.4.0）
    var lastExport by remember {
        mutableStateOf<Pair<java.io.File, String>?>(null)
    }

    val mixerApplies = applyMixer && song != null &&
        currentSong != null && song.id == currentSong.id

    // 选曲后后台解析（引擎口径：按通道/乐器配音色、量化到游戏刻）。
    LaunchedEffect(song?.id) {
        mixerConfirmed = false
        mismatchConfirmedKey = ""
        lastExport = null
        parsed = null
        estimate = null
        parseError = null
        soundOverrides = emptyMap()
        val target = song ?: return@LaunchedEffect
        val file = target.file
        if (file == null) {
            parseError = "该曲目没有本地文件，无法导出"
            return@LaunchedEffect
        }
        try {
            parsed = withContext(Dispatchers.Default) {
                MidiEngine.parse(file.readBytes(), file.name)
            }
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            parseError = "解析失败：${e.message ?: "未知错误"}"
        }
    }

    fun optionsFor(sideValue: Int): ExportOptions = ExportOptions(
        title = displayTitle(song)
            .filter { it.code >= 0x20 && it.code != 0x7F }
            .trim().take(512).ifBlank { "音乐" },
        structureName = WS_STRUCTURE_NAME,
        layout = layout,
        side = sideValue,
        // 混音台带入：静音 + 独奏补集（有独奏时非独奏轨全静音）
        mutedChannels = if (mixerApplies) {
            val soloMuted = if (soloChannels.isEmpty()) {
                emptySet()
            } else {
                (parsed?.channels?.map { it.channel } ?: emptyList())
                    .filter { it !in soloChannels }.toSet()
            }
            (mutedChannels + soloMuted).filter { it in 0..15 }.toSet()
        } else {
            emptySet()
        },
        transpose = if (mixerApplies) transpose.coerceIn(-48, 48) else 0,
        channelVolumes = if (mixerApplies) {
            channelUserVolumes
                .filterKeys { it in 0..15 }
                .filterValues { it.isFinite() && it != 1f }
                .mapValues { it.value.toDouble().coerceIn(0.0, 1.0) }
        } else {
            emptyMap()
        },
        soundOverrides = soundOverrides.filterKeys { it in 0..15 },
        layerEnabled = layerEnabled,
        layerSound = layerSound,
        syntax = syntax,
        inventoryPreset = InventoryPreset(
            enabled = presetEnabled,
            blockId = presetBlockId.takeIf { id ->
                HIDDEN_BLOCK_PRESETS.any { it.first == id }
            } ?: "minecraft:structure_block",
            slot = presetSlot.coerceIn(0, 35),
            count = presetCount.coerceIn(1, 64),
        ),
    )

    // 估算 + 自动占地：先粗估命令块数定边长（塔高 <= 20 的最小候选，
    // 与旧 MC 工坊 autoSide 口径一致），再按该边长估尺寸。
    LaunchedEffect(
        parsed, layout, syntax, soundOverrides, presetEnabled,
        // 预置方块/格/数量变化也要失效 lastExport（同 iOS
        // estimateKey），否则分享到旧预置的导出文件
        presetBlockId, presetSlot, presetCount,
        layerEnabled, layerSound,
        applyMixer, mutedChannels, soloChannels, channelUserVolumes,
        transpose, song?.id, currentSong?.id,
    ) {
        val current = parsed
        if (current == null) {
            estimating = false
            estimate = null
            return@LaunchedEffect
        }
        // 设置已变化：清旧估算并标记估算中，导出按钮随之禁用，
        // 直到新估算完成（旧版旧 estimate 留着，竞态下可误放行）
        estimating = true
        estimate = null
        estimateError = null
        // 导出相关设置已变化：上次导出文件与当前设置不再对应，
        // 分享入口失效，避免分享到旧设置的文件
        lastExport = null
        try {
            val (est, chosenSide, samples, dens) =
                withContext(Dispatchers.Default) {
                    val rough = MusicExporter.estimate(current, optionsFor(16))
                    val s = MusicExporter.autoSide(rough.blocks, layout)
                    val opts = optionsFor(s)
                    listOf<Any>(
                        MusicExporter.estimate(current, opts), s,
                        MusicExporter.commandPreview(current, opts),
                        MusicExporter.noteDensity(current, opts),
                    )
                }
            @Suppress("UNCHECKED_CAST")
            estimateError = null
            estimate = est as Estimate
            estimating = false
            side = chosenSide as Int
            @Suppress("UNCHECKED_CAST")
            commandSamples = samples as List<String>
            @Suppress("UNCHECKED_CAST")
            density = dens as List<Float>
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            estimateError = e.message ?: "估算失败"
            estimate = null
            estimating = false
            commandSamples = emptyList()
            density = emptyList()
        }
    }

    fun startExport(kind: WsExportKind, saveFile: java.io.File? = null): Boolean {
        val current = parsed ?: return false
        if (exporting) return false
        // 入口复检（按钮禁用之外的兜底，含选存档后直达路径）：
        // 估算中或当前设置无可导出命令都不导出
        if (estimating || (estimate?.events ?: 0) <= 0) {
            status = if (estimating) {
                "正在按当前设置重新估算，稍等估算完成再导出。"
            } else {
                "当前设置没有可导出的命令：检查混音台静音/独奏是否把声部全关了。"
            }
            return false
        }
        // 语法不匹配只警告不拦截：第一次点只警告，再点确认
        // 按用户所选语法导出（注入在选文件前已警告，这里兜底）。
        val mismatch = syntaxMismatch(kind)
        val mismatchKey = kind.name + ":" +
            effectiveSyntaxFor(kind).name
        if (mismatch != null &&
            mismatchConfirmedKey != mismatchKey
        ) {
            mismatchConfirmedKey = mismatchKey
            status = "警告：$mismatch。不会强制改你的语法选择；" +
                "再点一次该导出按钮按所选语法继续，或回 02 模块换语法。"
            return false
        }
        // 混音台异常拦截：带入且有静音/独奏/通道音量归零时，
        // 第一次点导出只警告不导出，再点一次才确认
        val zeroVol = channelUserVolumes.count { it.value <= 0.01f }
        if (mixerApplies && !mixerConfirmed &&
            (mutedChannels.isNotEmpty() || soloChannels.isNotEmpty() ||
                zeroVol > 0)
        ) {
            mixerConfirmed = true
            status = "警告：混音台带入中（静音 ${mutedChannels.size} 轨、" +
                "独奏 ${soloChannels.size} 轨、音量归零 $zeroVol 轨），" +
                "导出的音乐会缺声部甚至无声。再点一次导出确认，" +
                "或到 05 模块关掉带入。"
            return false
        }
        // 曲名/存档名净化：非法字符、控制字符、".." 穿越、超长
        val title = MusicExporter.sanitizeFileBase(
            displayTitle(song).ifBlank { "音乐" }, "音乐",
        )
        val effSyntax = effectiveSyntaxFor(kind)
        val syntaxTag = if (effSyntax == CommandSyntax.INTERNATIONAL) {
            "国际新语法"
        } else {
            "网易旧语法"
        }
        val fileName = when (kind) {
            WsExportKind.MCWORLD -> "$title-$syntaxTag.mcworld"
            WsExportKind.FLAT_ZIP -> "$title-$syntaxTag-平坦地图.zip"
            WsExportKind.STRUCTURE -> "$title-$syntaxTag.mcstructure"
            WsExportKind.INJECT_SAVE ->
                MusicExporter.sanitizeFileBase(
                    saveFile?.nameWithoutExtension ?: title, "存档",
                ) + "-注入音乐-$syntaxTag.zip"
        }
        // 尊重用户语法选择：显式选择原样导出；自动档按格式
        // 建议（注入按存档探测）。不按格式强制改写。
        val options = optionsFor(side).copy(
            syntax = effSyntax,
            syntaxAutoDetect = commandStyle == CommandStyle.FOLLOW &&
                kind == WsExportKind.INJECT_SAVE,
        )
        if (commandStyle == CommandStyle.FOLLOW) {
            status = "自动档：本次按$syntaxTag" +
                if (kind == WsExportKind.INJECT_SAVE) {
                    "（注入时按存档探测）导出"
                } else {
                    "导出"
                }
        }
        exporting = true
        var injectNote: String? = null
        lastExport = null
        progress = 0f
        stage = "准备导出…"
        exportJob = scope.launch {
            try {
                // 分享缓存文件（注入直接流式写到这里，不再整读存档；
                // 文件名已净化，再校验落点确在缓存目录内防穿越）
                val cacheDir = java.io.File(context.cacheDir, "exports")
                    .apply { mkdirs() }
                // 每次唯一缓存文件：同名/重复导出不覆盖上一份，
                // 保存框/分享异步读旧文件不串新内容；展示名走 fileName
                val cacheFile = java.io.File.createTempFile(
                    "ws-export-", "-" + fileName, cacheDir,
                )
                require(
                    cacheFile.canonicalFile.parentFile ==
                        cacheDir.canonicalFile,
                ) { "导出文件名不合法" }
                val (bytes, prewritten) =
                    withContext(Dispatchers.Default) {
                    val job = currentCoroutineContext()[Job]
                    val checkCancelled: () -> Unit = {
                        if (job?.isCancelled == true) {
                            throw CancellationException("导出已取消")
                        }
                    }
                    var lastFraction = -1f
                    var lastStage = ""
                    val onProgress: (Float, String) -> Unit = { fraction, text ->
                        val clamped = fraction.coerceIn(0f, 1f)
                        if (text != lastStage || clamped - lastFraction >= 0.005f ||
                            clamped >= 1f
                        ) {
                            lastFraction = clamped
                            lastStage = text
                            progress = clamped
                            stage = text
                        }
                    }
                    // level.dat 模板以 Base64 文本随包（assets/level.dat.b64），运行时解码。
                    fun levelDatTemplate(): ByteArray {
                        val b64 = context.assets.open("level.dat.b64")
                            .use { it.readBytes() }
                            .toString(Charsets.UTF_8)
                        return Base64.decode(b64, Base64.DEFAULT)
                    }
                    when (kind) {
                        WsExportKind.MCWORLD -> MusicExporter.buildMcWorld(
                            current, options, levelDatTemplate(),
                            onProgress, checkCancelled,
                        ) to false
                        WsExportKind.FLAT_ZIP -> MusicExporter.buildFlatWorldZip(
                            current, options, levelDatTemplate(),
                            onProgress, checkCancelled,
                        ) to false
                        WsExportKind.STRUCTURE -> MusicExporter.buildStructure(
                            current, options, onProgress, checkCancelled,
                        ) to false
                        WsExportKind.INJECT_SAVE -> {
                            val save = saveFile
                                ?: throw IllegalArgumentException(
                                    "没有选存档文件",
                                )
                            require(save.isFile && save.canRead()) {
                                "存档文件不存在或不可读"
                            }
                            require(save.length() in 1..1024L * 1024 * 1024) {
                                "存档大小异常（超过 1GB 或为空），无法注入"
                            }
                            require(
                                save.canonicalPath != cacheFile.canonicalPath,
                            ) { "注入输出不能覆盖原存档" }
                            val magic = save.inputStream().use { input ->
                                ByteArray(2).also {
                                    require(input.read(it) == 2) {
                                        "存档文件损坏"
                                    }
                                }
                            }
                            require(
                                magic[0] == 'P'.code.toByte() &&
                                    magic[1] == 'K'.code.toByte(),
                            ) { "选的不是存档 zip 文件" }
                            onProgress(0.02f, "读取存档…")
                            // 流式注入：原存档只读、逐条分块拷贝，
                            // 副本直接落分享缓存文件，不整读进内存；
                            // onExport 传文件，主界面流式拷贝落盘
                            val injectResult =
                                MusicExporter.injectIntoSaveZipToFile(
                                    save, cacheFile, current, options,
                                    onProgress, checkCancelled,
                                )
                            injectNote =
                                "注入完成：模板 ${injectResult.templateName}，" +
                                    "语法 " + if (
                                        injectResult.syntax ==
                                        CommandSyntax.NETEASE
                                    ) {
                                        "网易旧语法"
                                    } else {
                                        "国际新语法"
                                    } + if (injectResult.syntaxDetected) {
                                        "（已探测存档平台，未强制改写选择）"
                                    } else {
                                        "（未能探测，按所选）"
                                    } + "；预置" +
                                    if (injectResult.presetApplied) {
                                        injectResult.presetNote
                                    } else {
                                        injectResult.presetNote
                                    } + if (injectResult.commandsPatched) {
                                        "；副本已打开命令开关（原存档不动）"
                                    } else {
                                        ""
                                    } + (injectResult.warning?.let {
                                        "；$it"
                                    } ?: "")
                            null to true
                        }
                    }
                }
                progress = 1f
                stage = "生成完成，选择保存位置…"
                // 导出记录不在这里写：此时还没落盘，用户在保存框
                // 取消就不该有记录。主界面保存成功后统一落盘
                // （ExportHistoryStore 唯一写入方），避免重复+假记录。
                // 分享缓存后台写盘（导出协程内），分享点击不再主线程
                // 写大文件；注入已流式写好缓存，不重复写。
                // 缓存写失败/截断绝不交保存框（旧版把截断文件
                // 当成功导出）；校验长度后才 onExport
                if (!prewritten) {
                    val data = bytes
                        ?: throw IllegalStateException("导出内容为空")
                    withContext(Dispatchers.IO) {
                        cacheFile.outputStream().use { out ->
                            out.write(data)
                            out.flush()
                        }
                        require(cacheFile.length() == data.size.toLong()) {
                            "导出缓存写入不完整，请重试"
                        }
                    }
                } else {
                    require(cacheFile.length() > 0) {
                        "注入副本为空，请重试"
                    }
                }
                // 最后阶段取消不弹保存框
                currentCoroutineContext().ensureActive()
                lastExport = cacheFile to fileName
                injectNote?.let { status = it }
                onExport(cacheFile, fileName)
            } catch (e: CancellationException) {
                status = "导出已取消"
            } catch (e: Exception) {
                status = "导出失败：${e.message ?: "未知错误"}"
            } finally {
                exporting = false
                exportJob = null
            }
        }
        return true
    }

    // 注入存档：选择器选完文件回来自动开导（时间戳防重复触发；
    // 原存档只读，生成的是注入副本，落盘走 SAVE 选择器另存）
    var consumedSavePick by rememberSaveable { mutableStateOf(0L) }
    LaunchedEffect(savePick?.second) {
        val pick = savePick ?: return@LaunchedEffect
        if (pick.second == consumedSavePick) return@LaunchedEffect
        if (parsed == null) {
            status = "导出失败：先选一首曲目并等解析完成，再注入存档"
        } else if (exporting) {
            status = "正在导出，等当前导出完成后再注入存档"
        } else if (startExport(WsExportKind.INJECT_SAVE, pick.first)) {
            // 真正开始才消费；被确认/估算拦截时保留选择，
            // 用户再点注入按钮确认后重选同一文件即可继续
            consumedSavePick = pick.second
        }
    }

    // 模块化编号按视觉序对齐 iOS（26.4.5）：01 曲目 02 语法
    // 03 布局与预置 04 声部 05 混音台 06 多音色 07 预览
    // 08 模拟器 09 3D 10 导出；宽屏（≥640dp）左列 01-03、
    // 右列 04-10，窄屏单列同序。旧版布局/预览/模拟器排在
    // 声部前，编号视觉上跳来跳去。各 section 抽成本地
    // @Composable lambda 再分列，功能逻辑不变。
    val section01: @Composable () -> Unit = {
        WsSection("01", "工坊曲目", 0) {
            if (song == null) {
                Text(
                    "尚未选曲：先在曲库打开一首，或在下方列表点选。",
                    color = WsDim, fontSize = 13.sp,
                )
            } else {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Box(
                        Modifier.size(8.dp)
                            .background(WsGreen, CircleShape),
                    )
                    Spacer(Modifier.width(8.dp))
                    Column(Modifier.weight(1f)) {
                        Text(
                            displayTitle(song), color = WsText, fontSize = 15.sp,
                            fontWeight = FontWeight.Bold, maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                        Text(
                            song.subtitle, color = WsDim, fontSize = 12.sp,
                            maxLines = 1, overflow = TextOverflow.Ellipsis,
                        )
                    }
                    if (picked != null && currentSong != null &&
                        picked.id != currentSong.id
                    ) {
                        WsChip("跟随播放", selected = false) {
                            pickedId = null
                        }
                    }
                }
            }
            parseError?.let {
                Spacer(Modifier.height(6.dp))
                Text(it, color = WsDanger, fontSize = 12.sp)
            }
            if (songs.isNotEmpty()) {
                Spacer(Modifier.height(10.dp))
                Column(
                    Modifier.fillMaxWidth().heightIn(max = 176.dp)
                        .verticalScroll(rememberScrollState()),
                    verticalArrangement = Arrangement.spacedBy(4.dp),
                ) {
                    for (item in songs) {
                        val isSel = item.id == song?.id
                        Row(
                            Modifier.fillMaxWidth()
                                .clip(RoundedCornerShape(10.dp))
                                .background(
                                    if (isSel) WsGreenSoft else WsPanelHigh,
                                )
                                .clickable(enabled = !exporting) {
                                    pickedId = item.id
                                }
                                .padding(horizontal = 10.dp, vertical = 8.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Text(
                                displayTitle(item),
                                color = WsText,
                                fontWeight = if (isSel) {
                                    FontWeight.Bold
                                } else {
                                    FontWeight.Normal
                                },
                                fontSize = 13.sp, maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                                modifier = Modifier.weight(1f),
                            )
                            Text(
                                item.subtitle, color = WsDim, fontSize = 11.sp,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                        }
                    }
                }
            }
        }
    }
    val sectionSyntax: @Composable () -> Unit = {
        WsSection("02", "命令语法", 1) {
            Row(
                Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                WsSyntaxCard(
                    title = "跟随格式",
                    desc = "自动档：按格式/存档探测建议",
                    selected = commandStyle == CommandStyle.FOLLOW,
                    enabled = !exporting,
                    modifier = Modifier.weight(1f),
                ) { setStyle(CommandStyle.FOLLOW) }
                WsSyntaxCard(
                    title = "网易旧语法",
                    desc = "网易版/同内核，真机已验证能响",
                    selected = commandStyle == CommandStyle.NETEASE,
                    enabled = !exporting,
                    modifier = Modifier.weight(1f),
                ) { setStyle(CommandStyle.NETEASE) }
                WsSyntaxCard(
                    title = "国际新语法",
                    desc = "新版国际基岩 1.19.50+",
                    selected = commandStyle ==
                        CommandStyle.INTERNATIONAL,
                    enabled = !exporting,
                    modifier = Modifier.weight(1f),
                ) { setStyle(CommandStyle.INTERNATIONAL) }
            }
            Spacer(Modifier.height(6.dp))
            Text(
                "切换立即生效：下方命令样例、估算与导出全部跟随；" +
                    "选择会记住。显式选择不被导出格式改写，" +
                    "不匹配只警告、由你决定。",
                color = WsDim, fontSize = 11.sp,
            )
        }
    }
    val section02: @Composable () -> Unit = {
        WsSection("04", "声部", 3) {
            val current = parsed
            if (current == null) {
                Text(
                    if (song == null) "选曲后显示声部。" else "解析中…",
                    color = WsDim, fontSize = 13.sp,
                )
            } else {
                Text(
                    "共 ${current.channels.size} 个声部 · " +
                        "${current.notes.size} 个音符 · " +
                        "时长 ${formatTime(current.durationSec)}",
                    color = WsText, fontSize = 13.sp,
                )
                Spacer(Modifier.height(6.dp))
                Column(
                    Modifier.fillMaxWidth().heightIn(max = 168.dp)
                        .verticalScroll(rememberScrollState()),
                ) {
                for (ch in current.channels) {
                    Row(
                        Modifier.fillMaxWidth().padding(vertical = 2.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Text(
                            "通道 ${ch.channel + 1}",
                            color = WsDim, fontSize = 12.sp,
                            modifier = Modifier.width(64.dp),
                        )
                        val effectiveSound =
                            soundOverrides[ch.channel] ?: ch.defaultSound
                        Text(
                            effectiveSound.label +
                                if (soundOverrides.containsKey(ch.channel)) {
                                    " ●已覆盖"
                                } else {
                                    ""
                                },
                            color = if (
                                soundOverrides.containsKey(ch.channel)
                            ) {
                                WsText
                            } else {
                                WsText
                            },
                            fontSize = 12.sp,
                            modifier = Modifier.width(104.dp)
                                .clip(RoundedCornerShape(8.dp))
                                .clickable(enabled = !exporting) {
                                    val all = Sound.entries
                                    val next = all[
                                        (all.indexOf(effectiveSound) + 1) %
                                            all.size
                                    ]
                                    soundOverrides = if (
                                        next == ch.defaultSound
                                    ) {
                                        soundOverrides - ch.channel
                                    } else {
                                        soundOverrides + (ch.channel to next)
                                    }
                                }
                                .padding(vertical = 4.dp),
                        )
                        Text(
                            "${ch.noteCount} 音符",
                            color = WsDim, fontSize = 12.sp,
                        )
                    }
                }
                }
                Spacer(Modifier.height(6.dp))
                Text(
                    "点音色名可循环切换该声部音色（绿色 ●已覆盖 为已覆盖）。" +
                        "防爆音为引擎内建：同刻同音色音符按能量合并、" +
                        "音量封顶 1.0，多声部叠加不会爆音。",
                    color = WsDim, fontSize = 12.sp,
                )
            }
        }
    }
    val section03: @Composable () -> Unit = {
        WsSection("05", "混音台带入", 4) {
            Row(
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                WsChip(
                    if (applyMixer) "带入：开（点此关）" else "带入：关",
                    applyMixer, !exporting,
                ) {
                    applyMixer = !applyMixer
                    mixerConfirmed = false
                    wsPrefs.edit()
                        .putBoolean("workshop_apply_mixer", applyMixer)
                        .apply()
                }
                Text(
                    when {
                        song == null -> "选曲后可带入混音台设置。"
                        currentSong == null || song.id != currentSong.id ->
                            "混音台设置属于正在播放的曲目，" +
                                "工坊曲目与播放曲目一致时才带入。"
                        !applyMixer -> "导出不带混音台设置（原曲全声部）。"
                        else -> {
                            val parts = mutableListOf<String>()
                            if (mutedChannels.isNotEmpty()) {
                                parts += "静音 ${mutedChannels.size} 轨"
                            }
                            if (soloChannels.isNotEmpty()) {
                                parts += "独奏 ${soloChannels.size} 轨"
                            }
                            val volCount = channelUserVolumes
                                .count { it.value != 1f }
                            if (volCount > 0) {
                                parts += "音量调整 $volCount 轨"
                            }
                            if (transpose != 0) {
                                parts += "移调 " +
                                    if (transpose > 0) {
                                        "+$transpose"
                                    } else {
                                        "$transpose"
                                    }
                            }
                            if (parts.isEmpty()) {
                                "混音台无调整，导出与原曲一致。"
                            } else {
                                "将带入：" + parts.joinToString(" · ")
                            }
                        }
                    },
                    color = WsDim, fontSize = 12.sp,
                    modifier = Modifier.weight(1f),
                )
            }
            val zeroVolCount = channelUserVolumes.count { it.value <= 0.01f }
            if (mixerApplies && (mutedChannels.isNotEmpty() ||
                    soloChannels.isNotEmpty() || zeroVolCount > 0)
            ) {
                Spacer(Modifier.height(6.dp))
                Text(
                    "⚠ 带入会让导出缺声部：静音 ${mutedChannels.size} 轨 · " +
                        "独奏 ${soloChannels.size} 轨 · " +
                        "音量归零 $zeroVolCount 轨。不要就点上方关掉。",
                    color = WsDanger, fontSize = 12.sp,
                    fontWeight = FontWeight.Bold,
                )
            }
        }
    }
    val section04: @Composable () -> Unit = {
        WsSection("06", "多音色叠加", 5) {
            Row(
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                WsChip(
                    if (layerEnabled) "叠加：开" else "叠加：关",
                    layerEnabled, !exporting,
                ) { layerEnabled = !layerEnabled }
                Text(
                    if (layerEnabled) {
                        "每个非鼓音符再叠一条${layerSound.label}，" +
                            "两条音量各除以 √2 不爆音；鼓轨不叠、" +
                            "原音色相同不重复。命令数会增加，见估算。"
                    } else {
                        "给每个音符再叠一层音色（如铃铛），" +
                            "听感更厚；命令块随之增加。"
                    },
                    color = WsDim, fontSize = 12.sp,
                    modifier = Modifier.weight(1f),
                )
            }
            Spacer(Modifier.height(10.dp))
            Text("叠加音色", color = WsDim, fontSize = 12.sp)
            Spacer(Modifier.height(6.dp))
            Row(
                Modifier.horizontalScroll(rememberScrollState()),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                for (sound in listOf(
                    Sound.HARP, Sound.BELL, Sound.GUITAR,
                    Sound.BASS, Sound.FLUTE,
                )) {
                    WsChip(
                        sound.label,
                        selected = layerSound == sound,
                        enabled = !exporting,
                    ) { layerSoundName = sound.name }
                }
            }
        }
    }
    val section05: @Composable () -> Unit = {
        WsSection("03", "布局与预置", 2) {
            Text("命令块布局", color = WsDim, fontSize = 12.sp)
            Spacer(Modifier.height(6.dp))
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                WsChip("螺旋（推荐）", layout == LayoutKind.SPIRAL, !exporting) {
                    layoutName = LayoutKind.SPIRAL.name
                }
                WsChip("紧凑满铺", layout == LayoutKind.DENSE, !exporting) {
                    layoutName = LayoutKind.DENSE.name
                }
            }
            Spacer(Modifier.height(4.dp))
            Text(
                if (layout == LayoutKind.SPIRAL) {
                    "螺旋：默认 8×8 占地沿边盘旋上升，结构清晰好找" +
                        "按钮；长曲自动放大边长，塔高不超过 " +
                        "${MusicExporter.MAX_TOWER_HEIGHT} 格，不会超高失败。"
                } else {
                    "紧凑满铺：整层实心铺满，矮但占地大、结构糊。"
                },
                color = WsDim, fontSize = 11.sp,
            )
            Spacer(Modifier.height(10.dp))
            Text("背包预置方块", color = WsDim, fontSize = 12.sp)
            Spacer(Modifier.height(6.dp))
            Row(
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                WsChip(
                    if (presetEnabled) "开" else "关", presetEnabled,
                    !exporting,
                ) { presetEnabled = !presetEnabled }
                if (presetEnabled) {
                    val blocks = HIDDEN_BLOCK_PRESETS
                    val current = blocks.firstOrNull {
                        it.first == presetBlockId
                    } ?: blocks.first()
                    WsChip(current.second, selected = false, !exporting) {
                        val idx = blocks.indexOf(current)
                        presetBlockId =
                            blocks[(idx + 1) % blocks.size].first
                    }
                }
            }
            if (presetEnabled) {
                Spacer(Modifier.height(6.dp))
                Row(
                    Modifier.horizontalScroll(rememberScrollState()),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text("格 $presetSlot", color = WsDim, fontSize = 12.sp)
                    WsChip("-", selected = false, !exporting) {
                        presetSlot = (presetSlot - 1).coerceIn(0, 35)
                    }
                    WsChip("+", selected = false, !exporting) {
                        presetSlot = (presetSlot + 1).coerceIn(0, 35)
                    }
                    Text(
                        "数量 $presetCount", color = WsDim, fontSize = 12.sp,
                    )
                    WsChip("-", selected = false, !exporting) {
                        presetCount = (presetCount - 1).coerceIn(1, 64)
                    }
                    WsChip("+", selected = false, !exporting) {
                        presetCount = (presetCount + 1).coerceIn(1, 64)
                    }
                }
                Text(
                    "导出世界时把该隐藏方块放进玩家背包指定格" +
                        "（0-8 快捷栏，9-35 背包）。",
                    color = WsDim, fontSize = 11.sp,
                )
            }
            Spacer(Modifier.height(10.dp))
            val est = estimate
            Text(
                if (est == null) {
                    "估算：选曲解析后显示命令块数与占地尺寸。"
                } else {
                    val layerDelta = est.events - est.baseEvents
                    "估算：命令 ${est.events} 条" +
                        if (layerEnabled && layerDelta > 0) {
                            "（叠加 +$layerDelta）"
                        } else {
                            ""
                        } +
                        " · 命令块 ${est.blocks} 个 · " +
                        "占地 ${est.sizeX}×${est.sizeY}×${est.sizeZ}" +
                        "（边长 ${est.sizeX}）" +
                        if (est.sizeY >= MusicExporter.TOWER_HEIGHT_WARN) {
                            "\n⚠ 塔高 ${est.sizeY}/" +
                                "${MusicExporter.MAX_TOWER_HEIGHT} 格" +
                                "接近上限：长曲已自动放大边长到 " +
                                "${est.sizeX}，导出不会超高失败；" +
                                "进游戏放置时塔顶别超过世界高度。"
                        } else {
                            ""
                        }
                },
                color = if (est == null) {
                    WsDim
                } else if (
                    est.sizeY >= MusicExporter.TOWER_HEIGHT_WARN
                ) {
                    WsDanger
                } else {
                    WsText
                },
                fontSize = 13.sp,
            )
        }
    }

    val sectionPreview: @Composable () -> Unit = {
        WsSection("07", "结构与命令预览", 6) {
            WsTowerPreview(
                estimate = estimate,
                side = estimate?.sizeX ?: side,
                layout = layout,
                layerEnabled = layerEnabled,
                density = density,
            )
            Spacer(Modifier.height(10.dp))
            Text(
                "命令样例（" +
                    if (syntax == CommandSyntax.INTERNATIONAL) {
                        "国际新语法"
                    } else {
                        "网易旧语法"
                    } + "，导出同款；显式选择不被格式改写，" +
                    "自动档按格式/存档探测建议）",
                color = WsDim, fontSize = 12.sp,
            )
            Spacer(Modifier.height(6.dp))
            if (commandSamples.isEmpty()) {
                Text(
                    "选曲解析后显示真实命令样例，切换语法立即变化。",
                    color = WsDim, fontSize = 12.sp,
                )
            } else {
                Column(
                    Modifier.fillMaxWidth()
                        .clip(RoundedCornerShape(12.dp))
                        .background(WsPanelHigh)
                        .padding(10.dp),
                    verticalArrangement = Arrangement.spacedBy(4.dp),
                ) {
                    for (cmd in commandSamples) {
                        Text(
                            cmd, color = WsText, fontSize = 11.sp,
                            maxLines = 2, overflow = TextOverflow.Ellipsis,
                        )
                    }
                }
            }
        }
    }

    val sectionSim: @Composable () -> Unit = {
        McSimulatorModule(
            parsed = parsed,
            options = if (parsed == null) null else optionsFor(side),
            optionsKey = listOf(
                song?.id, syntaxName, layoutName, side, layerEnabled,
                layerSoundName, applyMixer, mutedChannels, soloChannels,
                channelUserVolumes, transpose, soundOverrides,
            ).joinToString("|"),
            enterIndex = 7,
        )
    }
    val section3D: @Composable () -> Unit = {
        McSimulator3DModule(
            parsed = parsed,
            options = if (parsed == null) null else optionsFor(side),
            optionsKey = listOf(
                song?.id, syntaxName, layoutName, side, layerEnabled,
                layerSoundName, applyMixer, mutedChannels, soloChannels,
                channelUserVolumes, transpose, soundOverrides,
            ).joinToString("|"),
            enterIndex = 8,
        )
    }
    val section06: @Composable () -> Unit = {
        WsSection("10", "导出", 9) {
            val primaryKind = if (syntax == CommandSyntax.NETEASE) {
                WsExportKind.FLAT_ZIP
            } else {
                WsExportKind.MCWORLD
            }
            Text(
                when (commandStyle) {
                    CommandStyle.FOLLOW ->
                        "当前自动档：按导出格式/存档探测建议语法，" +
                            "不强制；主推网易版世界 zip。"
                    CommandStyle.NETEASE ->
                        "当前网易旧语法：主推网易版世界 zip，" +
                            "导入网易版按按钮即播。"
                    CommandStyle.INTERNATIONAL ->
                        "当前国际新语法：主推国际版 .mcworld；" +
                            "网易版导入国际语法会无声，别导错。"
                },
                color = WsText, fontSize = 12.sp,
                fontWeight = FontWeight.Bold,
            )
            if (commandStyle == CommandStyle.INTERNATIONAL) {
                Spacer(Modifier.height(6.dp))
                Text(
                    "⚠ 当前国际新语法：结构文件/注入副本/网易 zip " +
                        "导到网易版会无声，点它们会先警告确认；" +
                        "不会强制改你的选择。",
                    color = WsDanger, fontSize = 12.sp,
                    fontWeight = FontWeight.Bold,
                )
            }
            if (!showAllExports) {
                Spacer(Modifier.height(6.dp))
                Text(
                    "其他格式（结构文件/注入存档副本等）在下方" +
                        "「其他导出格式…」里展开。注入副本：选解密" +
                        "存档 zip（只读、原存档不动）→ 生成副本 → " +
                        "保存框另存。",
                    color = WsDim, fontSize = 11.sp,
                )
            }
            Spacer(Modifier.height(8.dp))
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                val visibleKinds = if (showAllExports) {
                    listOf(primaryKind) +
                        WsExportKind.entries.filter { it != primaryKind }
                } else {
                    listOf(primaryKind)
                }
                for (kind in visibleKinds) {
                    WsExportButton(
                        label = kind.label,
                        desc = kind.desc,
                        enabled = parsed != null && !exporting &&
                            !estimating && (estimate?.events ?: 0) > 0,
                        modifier = Modifier.fillMaxWidth(),
                    ) {
                        val btnMismatch = syntaxMismatch(kind)
                        val btnKey = kind.name + ":" +
                            effectiveSyntaxFor(kind).name
                        if (btnMismatch != null &&
                            mismatchConfirmedKey != btnKey
                        ) {
                            // 先警告再选文件/导出，不拦截不强改；
                            // 再点一次按所选语法继续
                            mismatchConfirmedKey = btnKey
                            status = "警告：$btnMismatch。" +
                                "不会强制改你的语法选择；再点一次" +
                                "该按钮按所选语法继续，或回 02 模块换语法。"
                        } else if (kind == WsExportKind.INJECT_SAVE) {
                            onPickSave()
                        } else {
                            startExport(kind)
                        }
                    }
                }
            }
            Spacer(Modifier.height(8.dp))
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                WsChip(
                    if (showAllExports) "收起其他格式" else "其他导出格式…",
                    showAllExports, !exporting,
                ) { showAllExports = !showAllExports }
                val last = lastExport
                if (last != null) {
                    WsChip("分享刚导出的文件", false, !exporting) {
                        runCatching {
                            val file = last.first
                            require(file.exists()) { "缓存文件已清理，请重新导出" }
                            val uri =
                                androidx.core.content.FileProvider
                                    .getUriForFile(
                                        context,
                                        "ci.kz.kotiya.midiplayer.fileprovider",
                                        file,
                                    )
                            val intent = android.content.Intent(
                                android.content.Intent.ACTION_SEND,
                            ).apply {
                                type = "application/octet-stream"
                                putExtra(
                                    android.content.Intent.EXTRA_STREAM,
                                    uri,
                                )
                                addFlags(
                                    android.content.Intent
                                        .FLAG_GRANT_READ_URI_PERMISSION,
                                )
                            }
                            context.startActivity(
                                android.content.Intent.createChooser(
                                    intent, "分享导出文件",
                                ),
                            )
                        }.onFailure {
                            // 缓存已被清理等：入口立即失效，不留死按钮
                            lastExport = null
                            status = "分享失败：${it.message ?: "未知错误"}"
                        }
                    }
                }
            }
            Spacer(Modifier.height(6.dp))
            if (parsed != null && estimateError != null) {
                Text(
                    "估算失败：$estimateError（不是无命令，换布局/边长重试）",
                    color = WsDanger, fontSize = 12.sp,
                )
                Spacer(Modifier.height(6.dp))
            } else if (parsed != null && estimate != null &&
                estimate!!.events == 0
            ) {
                Text(
                    "当前没有可导出的命令：检查混音台静音/独奏是否把声部全关了。",
                    color = WsDanger, fontSize = 12.sp,
                )
                Spacer(Modifier.height(6.dp))
            }
            Text(
                "导出后在系统保存框选位置，保存成功才记导出记录" +
                    "（设置「文件与存储」可查）；取消保存不记。",
                color = WsDim, fontSize = 11.sp,
            )
            if (exporting) {
                Spacer(Modifier.height(10.dp))
                WinGradientProgress(
                    fraction = progress,
                    modifier = Modifier.fillMaxWidth(),
                )
                Spacer(Modifier.height(6.dp))
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text(
                        stage, color = WsDim, fontSize = 12.sp,
                        modifier = Modifier.weight(1f),
                    )
                    Text(
                        "${(progress * 100).roundToInt()}%",
                        color = WsText,
                        fontSize = 12.sp,
                        fontWeight = FontWeight.Bold,
                    )
                    Spacer(Modifier.width(8.dp))
                    WsChip("取消", selected = false) { exportJob?.cancel() }
                }
            }
            status?.let {
                Spacer(Modifier.height(8.dp))
                Text(
                    it,
                    color = when {
                        it.startsWith("导出失败") -> WsDanger
                        it.startsWith("导出已取消") -> WsDim
                        else -> WsText
                    },
                    fontSize = 12.sp,
                )
            }
        }
    }
    BoxWithConstraints(
        Modifier.fillMaxSize().background(WsBg)
            .verticalScroll(rememberScrollState())
            .padding(12.dp),
    ) {
        if (maxWidth >= 640.dp) {
            Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                Column(
                    Modifier.weight(1f),
                    verticalArrangement = Arrangement.spacedBy(12.dp),
                ) {
                    section01()
                    sectionSyntax()
                    section05()
                }
                Column(
                    Modifier.weight(1f),
                    verticalArrangement = Arrangement.spacedBy(12.dp),
                ) {
                    section02()
                    section03()
                    section04()
                    sectionPreview()
                    sectionSim()
                    section3D()
                    section06()
                }
            }
        } else {
            Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                section01()
                sectionSyntax()
                section05()
                section02()
                section03()
                section04()
                sectionPreview()
                sectionSim()
                section3D()
                section06()
            }
        }
    }
}
