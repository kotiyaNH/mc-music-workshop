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
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlin.math.roundToInt

// MC 工坊面板：配色对齐播放器壳黑白灰调色板（深浅跟随主题）。
private val WsBg: Color get() = Win.Panel
private val WsPanelHigh: Color get() = Win.ButtonBg
private val WsBorder: Color get() = Win.Border
private val WsText: Color get() = Win.TextMain
private val WsDim: Color get() = Win.TextDim
private val WsGreen: Color get() = Win.Green
private val WsGreenSoft: Color get() = Win.GreenSoft
private val WsDanger: Color get() = Win.Danger

/** 与旧 MC 工坊一致的结构名默认值。 */
private const val WS_STRUCTURE_NAME = "mystructure:音乐"

private enum class WsExportKind(
    val label: String,
    val ext: String,
    val desc: String,
) {
    FLAT_ZIP(
        "网易版世界 zip（推荐）", "zip",
        "网易版导入存档，塔已预生成按按钮即播；固定网易旧语法",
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
        "仅国际基岩；网易版导入会无声。固定国际新语法",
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

    // 语法切换：独立模块二选一，与设置页共用同一数据源
    val wsPrefs = remember {
        context.getSharedPreferences(
            "midi_player", android.content.Context.MODE_PRIVATE,
        )
    }
    // 语法单一数据源 command_style（WorkshopPrefs）：设置页
    // 改了这里下次打开/重组即生效；FOLLOW 时有效语法为网易
    // 旧语法（默认口径），工坊显式切换才落盘覆盖
    var syntaxTick by remember { mutableStateOf(0) }
    val syntaxName = remember(syntaxTick) {
        WorkshopPrefs.syntaxName(context)
    }
    // 国际语法导结构/注入的防呆确认：第一次点只警告，再点才导；
    // 换语法/换曲重置（网易版导入国际语法会无声）
    var intlSyntaxConfirmed by remember { mutableStateOf(false) }
    fun setSyntax(next: CommandSyntax) {
        intlSyntaxConfirmed = false
        WorkshopPrefs.setSyntax(context, next.name)
        syntaxTick++
    }
    val syntax = CommandSyntax.entries.firstOrNull { it.name == syntaxName }
        ?: CommandSyntax.NETEASE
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
        mutableStateOf(wsOptions.presetBlockId)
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
    // 要带入须用户在 04 模块显式打开并看清带入清单。
    var applyMixer by rememberSaveable {
        mutableStateOf(wsPrefs.getBoolean("workshop_apply_mixer", false))
    }
    var mixerConfirmed by remember { mutableStateOf(false) }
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
        intlSyntaxConfirmed = false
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
        title = song?.title?.ifBlank { "音乐" } ?: "音乐",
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
            mutedChannels + soloMuted
        } else {
            emptySet()
        },
        transpose = if (mixerApplies) transpose else 0,
        channelVolumes = if (mixerApplies) {
            channelUserVolumes
                .filterValues { it != 1f }
                .mapValues { it.value.toDouble() }
        } else {
            emptyMap()
        },
        soundOverrides = soundOverrides,
        layerEnabled = layerEnabled,
        layerSound = layerSound,
        syntax = syntax,
        inventoryPreset = InventoryPreset(
            enabled = presetEnabled,
            blockId = presetBlockId,
            slot = presetSlot.coerceIn(0, 35),
            count = presetCount.coerceIn(1, 64),
        ),
    )

    // 估算 + 自动占地：先粗估命令块数定边长（塔高 <= 20 的最小候选，
    // 与旧 MC 工坊 autoSide 口径一致），再按该边长估尺寸。
    LaunchedEffect(
        parsed, layout, syntax, soundOverrides, presetEnabled,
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

    fun startExport(kind: WsExportKind, saveFile: java.io.File? = null) {
        val current = parsed ?: return
        if (exporting) return
        // 入口复检（按钮禁用之外的兜底，含选存档后直达路径）：
        // 估算中或当前设置无可导出命令都不导出
        if (estimating || (estimate?.events ?: 0) <= 0) {
            status = if (estimating) {
                "正在按当前设置重新估算，稍等估算完成再导出。"
            } else {
                "当前设置没有可导出的命令：检查混音台静音/独奏是否把声部全关了。"
            }
            return
        }
        // 防呆：国际新语法导结构/注入，网易版导入会无声。
        // 第一次只警告不导出，再点一次才确认（注入在选文件前
        // 已拦截，这里兜底直达路径）。
        if ((kind == WsExportKind.STRUCTURE ||
                kind == WsExportKind.INJECT_SAVE) &&
            syntax == CommandSyntax.INTERNATIONAL &&
            !intlSyntaxConfirmed
        ) {
            intlSyntaxConfirmed = true
            status = "警告：当前是国际新语法，导出的" +
                if (kind == WsExportKind.STRUCTURE) {
                    "结构文件"
                } else {
                    "注入副本"
                } +
                "在网易版里会无声（语法不兼容）。只在新版国际基岩" +
                "用才继续；再点一次该导出按钮确认，或回 02 模块" +
                "改回网易旧语法。"
            return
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
                "或到 04 模块关掉带入。"
            return
        }
        // 曲名/存档名净化：非法字符、控制字符、".." 穿越、超长
        val title = MusicExporter.sanitizeFileBase(
            song?.title?.ifBlank { "音乐" } ?: "音乐", "音乐",
        )
        val syntaxTag = if (syntax == CommandSyntax.INTERNATIONAL) {
            "国际新语法"
        } else {
            "网易旧语法"
        }
        val fileName = when (kind) {
            WsExportKind.MCWORLD -> "$title-国际版.mcworld"
            WsExportKind.FLAT_ZIP -> "$title-网易旧语法-平坦地图.zip"
            WsExportKind.STRUCTURE -> "$title-$syntaxTag.mcstructure"
            WsExportKind.INJECT_SAVE ->
                MusicExporter.sanitizeFileBase(
                    saveFile?.nameWithoutExtension ?: title, "存档",
                ) + "-注入音乐-$syntaxTag.zip"
        }
        // .mcworld 是国际版世界格式：本次导出固定国际新语法，
        // 不改用户在语法模块的选择（旧版会静默覆盖，像切不了）。
        if (kind == WsExportKind.MCWORLD &&
            syntax != CommandSyntax.INTERNATIONAL
        ) {
            status = "本次 .mcworld 用国际新语法导出，" +
                "上方语法选择保持网易旧语法不变"
        }
        val options = optionsFor(side).let {
            when (kind) {
                WsExportKind.MCWORLD ->
                    it.copy(syntax = CommandSyntax.INTERNATIONAL)
                WsExportKind.FLAT_ZIP ->
                    it.copy(syntax = CommandSyntax.NETEASE)
                else -> it
            }
        }
        if (kind == WsExportKind.FLAT_ZIP &&
            syntax != CommandSyntax.NETEASE
        ) {
            status = "本次网易版世界用网易旧语法导出，" +
                "上方语法选择保持国际新语法不变"
        }
        exporting = true
        lastExport = null
        progress = 0f
        stage = "准备导出…"
        exportJob = scope.launch {
            try {
                // 分享缓存文件（注入直接流式写到这里，不再整读存档；
                // 文件名已净化，再校验落点确在缓存目录内防穿越）
                val cacheDir = java.io.File(context.cacheDir, "exports")
                    .apply { mkdirs() }
                val cacheFile = java.io.File(cacheDir, fileName)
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
                            if (save.length() > 1024L * 1024 * 1024) {
                                throw IllegalArgumentException(
                                    "存档太大了（超过 1GB），无法注入",
                                )
                            }
                            onProgress(0.02f, "读取存档…")
                            // 流式注入：原存档只读、逐条分块拷贝，
                            // 副本直接落分享缓存文件，不整读进内存；
                            // onExport 传文件，主界面流式拷贝落盘
                            MusicExporter.injectIntoSaveZipToFile(
                                save, cacheFile, current, options,
                                onProgress, checkCancelled,
                            )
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
                lastExport = try {
                    if (!prewritten) {
                        withContext(Dispatchers.IO) {
                            cacheFile.writeBytes(
                                bytes ?: throw IllegalStateException(
                                    "导出内容为空",
                                ),
                            )
                        }
                    }
                    cacheFile to fileName
                } catch (e: CancellationException) {
                    throw e
                } catch (_: Exception) {
                    status = "文件已生成；分享缓存写入失败，" +
                        "本次不能用「分享刚导出的文件」，请在保存框保存。"
                    null
                }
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
    }

    // 注入存档：选择器选完文件回来自动开导（时间戳防重复触发；
    // 原存档只读，生成的是注入副本，落盘走 SAVE 选择器另存）
    var consumedSavePick by remember { mutableStateOf(0L) }
    LaunchedEffect(savePick?.second) {
        val pick = savePick ?: return@LaunchedEffect
        if (pick.second == consumedSavePick) return@LaunchedEffect
        consumedSavePick = pick.second
        if (parsed == null) {
            status = "导出失败：先选一首曲目并等解析完成，再注入存档"
        } else if (exporting) {
            status = "正在导出，等当前导出完成后再注入存档"
        } else {
            startExport(WsExportKind.INJECT_SAVE, pick.first)
        }
    }

    // 模块化：六编号模块卡，宽屏（≥640dp）两列、窄屏单列；
    // 各 section 抽成本地 @Composable lambda 再分列，功能逻辑不变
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
                            song.title, color = WsText, fontSize = 15.sp,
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
                                item.title,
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
                    title = "网易旧语法",
                    desc = "网易版/同内核，真机已验证能响",
                    selected = syntax == CommandSyntax.NETEASE,
                    enabled = !exporting,
                    modifier = Modifier.weight(1f),
                ) { setSyntax(CommandSyntax.NETEASE) }
                WsSyntaxCard(
                    title = "国际新语法",
                    desc = "新版国际基岩 1.19.50+",
                    selected = syntax == CommandSyntax.INTERNATIONAL,
                    enabled = !exporting,
                    modifier = Modifier.weight(1f),
                ) { setSyntax(CommandSyntax.INTERNATIONAL) }
            }
            Spacer(Modifier.height(6.dp))
            Text(
                "切换立即生效：下方命令样例、估算与导出全部跟随；" +
                    "选择会记住。仅 .mcworld 固定国际新语法（不改此选择）。",
                color = WsDim, fontSize = 11.sp,
            )
        }
    }
    val section02: @Composable () -> Unit = {
        WsSection("03", "声部", 2) {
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
        WsSection("04", "混音台带入", 3) {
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
        WsSection("05", "多音色叠加", 4) {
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
        WsSection("06", "布局与预置", 5) {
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
                    } + "，导出同款；网易 zip 固定网易旧语法、" +
                    ".mcworld 固定国际新语法，不随此选择）",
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
            enterIndex = 8,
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
            enterIndex = 9,
        )
    }
    val section06: @Composable () -> Unit = {
        WsSection("08", "导出", 7) {
            val primaryKind = if (syntax == CommandSyntax.NETEASE) {
                WsExportKind.FLAT_ZIP
            } else {
                WsExportKind.MCWORLD
            }
            Text(
                if (syntax == CommandSyntax.NETEASE) {
                    "当前网易旧语法：主推网易版世界 zip，导入网易版按按钮即播。"
                } else {
                    "当前国际新语法：主推国际版 .mcworld；" +
                        "网易版导入国际语法会无声，别导错。"
                },
                color = WsText, fontSize = 12.sp,
                fontWeight = FontWeight.Bold,
            )
            if (syntax == CommandSyntax.INTERNATIONAL) {
                Spacer(Modifier.height(6.dp))
                Text(
                    "⚠ 当前国际新语法：结构文件/注入副本导到网易版" +
                        "会无声，点它们会先警告确认；网易版请回 " +
                        "02 模块改网易旧语法。",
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
                        if ((kind == WsExportKind.STRUCTURE ||
                                kind == WsExportKind.INJECT_SAVE) &&
                            syntax == CommandSyntax.INTERNATIONAL &&
                            !intlSyntaxConfirmed
                        ) {
                            // 先警告再选文件，避免选完存档才被拦、
                            // 还得重选一遍；startExport 里再兜底
                            intlSyntaxConfirmed = true
                            status = "警告：当前是国际新语法，导出的" +
                                if (kind == WsExportKind.STRUCTURE) {
                                    "结构文件"
                                } else {
                                    "注入副本"
                                } +
                                "在网易版里会无声。只在新版国际基岩" +
                                "用才继续，再点一次该按钮确认；" +
                                "网易版请回 02 模块改网易旧语法。"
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
                    section06()
                    section03()
                }
                Column(
                    Modifier.weight(1f),
                    verticalArrangement = Arrangement.spacedBy(12.dp),
                ) {
                    sectionPreview()
                    sectionSim()
                    section3D()
                    section05()
                    section02()
                    section04()
                }
            }
        } else {
            Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                section01()
                sectionSyntax()
                section06()
                sectionPreview()
                sectionSim()
                section3D()
                section05()
                section02()
                section03()
                section04()
            }
        }
    }
}

@Composable
private fun WsSection(
    number: String,
    title: String,
    enterIndex: Int,
    content: @Composable () -> Unit,
) {
    ModuleCard(number, title, enterIndex = enterIndex) {
        content()
    }
}

@Composable
private fun WsSyntaxCard(
    title: String,
    desc: String,
    selected: Boolean,
    enabled: Boolean,
    modifier: Modifier = Modifier,
    onClick: () -> Unit,
) {
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val pressScale by animateFloatAsState(
        if (pressed && enabled) 0.97f else 1f,
        spring(dampingRatio = 0.6f, stiffness = 600f),
        label = "syntaxScale",
    )
    Column(
        modifier.graphicsLayer {
            scaleX = pressScale
            scaleY = pressScale
        }
            .clip(RoundedCornerShape(16.dp))
            .background(if (selected) WsText else WsPanelHigh)
            .border(1.dp, WsBorder, RoundedCornerShape(16.dp))
            .clickable(
                interactionSource = interaction,
                indication = null,
                enabled = enabled,
            ) { onClick() }
            .padding(horizontal = 12.dp, vertical = 10.dp),
    ) {
        Text(
            (if (selected) "● " else "○ ") + title,
            color = if (selected) WsBg else WsText,
            fontSize = 14.sp, fontWeight = FontWeight.Bold,
        )
        Spacer(Modifier.height(2.dp))
        Text(
            desc,
            color = if (selected) WsBg.copy(alpha = 0.75f) else WsDim,
            fontSize = 11.sp,
        )
    }
}

@Composable
private fun WsChip(
    label: String,
    selected: Boolean,
    enabled: Boolean = true,
    onClick: () -> Unit,
) {
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val pressScale by animateFloatAsState(
        if (pressed && enabled) 0.95f else 1f,
        spring(dampingRatio = 0.6f, stiffness = 600f),
        label = "chipScale",
    )
    Box(
        Modifier.graphicsLayer {
            scaleX = pressScale
            scaleY = pressScale
        }
            .clip(RoundedCornerShape(50))
            .background(if (selected) WsGreenSoft else WsPanelHigh)
            .border(
                1.dp,
                WsBorder,
                RoundedCornerShape(50),
            )
            .clickable(
                interactionSource = interaction,
                indication = null,
                enabled = enabled,
            ) { onClick() }
            .padding(horizontal = 14.dp, vertical = 10.dp),
    ) {
        Text(
            label,
            color = if (!enabled) WsDim else WsText,
            fontWeight = if (selected) FontWeight.Bold else FontWeight.Normal,
            fontSize = 13.sp,
        )
    }
}

@Composable
private fun WsExportButton(
    label: String,
    desc: String = "",
    enabled: Boolean,
    modifier: Modifier = Modifier,
    onClick: () -> Unit,
) {
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val pressScale by animateFloatAsState(
        if (pressed && enabled) 0.98f else 1f,
        spring(dampingRatio = 0.6f, stiffness = 600f),
        label = "exportScale",
    )
    Box(
        modifier.graphicsLayer {
            scaleX = pressScale
            scaleY = pressScale
        }
            .clip(RoundedCornerShape(14.dp))
            .background(WsPanelHigh)
            .border(1.dp, WsBorder, RoundedCornerShape(14.dp))
            .clickable(
                interactionSource = interaction,
                indication = null,
                enabled = enabled,
            ) { onClick() }
            .padding(horizontal = 12.dp, vertical = 10.dp),
    ) {
        Row(
            Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(7.dp),
        ) {
            Box(
                Modifier.size(6.dp).background(
                    if (enabled) WsText else WsDim.copy(alpha = 0.4f),
                    CircleShape,
                ),
            )
            Column(Modifier.weight(1f)) {
                Text(
                    label,
                    color = if (enabled) WsText else WsDim,
                    fontSize = 13.sp,
                    fontWeight = FontWeight.Bold,
                    maxLines = 1,
                )
                if (desc.isNotEmpty()) {
                    Text(
                        desc, color = WsDim, fontSize = 11.sp,
                        maxLines = 2, overflow = TextOverflow.Ellipsis,
                    )
                }
            }
        }
    }
}

/**
 * 结构实时预览（26.3.8）：等距命令方块塔，随估算参数
 * （塔高/占地/命令数/叠加/布局）实时刷新，数值变化平滑过渡。
 * 量身尺寸：画布固定 168dp 高，统计行一排四格。
 */
@Composable
private fun WsTowerPreview(
    estimate: Estimate?,
    side: Int,
    layout: LayoutKind,
    layerEnabled: Boolean,
    density: List<Float> = emptyList(),
) {
    val layers = estimate?.sizeY ?: 0
    val fill = if (estimate == null || estimate.sizeY <= 0) {
        0f
    } else {
        (estimate.blocks.toFloat() /
            (estimate.sizeX * estimate.sizeY * estimate.sizeZ)
                .coerceAtLeast(1))
            .coerceIn(0f, 1f)
    }
    val animLayers by animateFloatAsState(
        layers.toFloat(), spring(stiffness = 220f), label = "towerH",
    )
    val animFill by animateFloatAsState(
        fill, spring(stiffness = 220f), label = "towerFill",
    )
    val accent = Win.Accent
    val dim = Win.TextDim
    val grid = Win.Border
    Box(
        Modifier.fillMaxWidth()
            .height(if (estimate == null) 96.dp else 168.dp)
            .clip(RoundedCornerShape(18.dp))
            .background(Win.GlassFill)
            .border(1.dp, Win.Border, RoundedCornerShape(18.dp)),
    ) {
        Canvas(Modifier.fillMaxSize()) {
            val cx = size.width / 2f
            val baseY = size.height - 30f
            val foot = minOf(size.width * 0.58f, 280f)
            // 等距投影：格坐标 (x,z,y) -> 屏幕
            val cell = foot / maxOf(4, side)
            fun iso(x: Float, z: Float, y: Float): Offset {
                val gx = x - side / 2f
                val gz = z - side / 2f
                return Offset(
                    cx + (gx - gz) * cell * 0.86f,
                    baseY + (gx + gz) * cell * 0.5f -
                        y * cell * 0.92f,
                )
            }
            // 地面占地菱形（真实 sizeX×sizeZ 比例）
            val sx = (estimate?.sizeX ?: side).toFloat()
            val sz = (estimate?.sizeZ ?: side).toFloat()
            val ground = Path().apply {
                val a = iso(0f, 0f, 0f); moveTo(a.x, a.y)
                val b = iso(sx, 0f, 0f); lineTo(b.x, b.y)
                val c = iso(sx, sz, 0f); lineTo(c.x, c.y)
                val d = iso(0f, sz, 0f); lineTo(d.x, d.y)
                close()
            }
            drawPath(ground, grid.copy(alpha = 0.35f))
            drawPath(ground, dim.copy(alpha = 0.6f), style = Stroke(1f))
            if (animLayers > 0.05f && estimate != null) {
                val layersInt = estimate.sizeY
                if (layout == LayoutKind.SPIRAL) {
                    // 螺旋真形：沿 8×8 周边盘旋的命令块路径，
                    // 每边升 1 格，与导出 layoutPositions 一致
                    val pts = mutableListOf<Offset>()
                    var px = 0; var pz = side - 1; var py = 0
                    pts += iso(px + 0.5f, pz + 0.5f, py.toFloat())
                    val dirs = listOf(1 to 0, 0 to -1, -1 to 0, 0 to 1)
                    var run = 0
                    val total = estimate.blocks
                    var placed = 1
                    while (placed < total && py <= layersInt + 1) {
                        val (dx, dz) = dirs[run % 4]
                        var step = 0
                        while (step < side - 1 && placed < total) {
                            px += dx; pz += dz; placed++; step++
                            pts += iso(
                                px + 0.5f, pz + 0.5f, py.toFloat(),
                            )
                        }
                        if (placed >= total) break
                        py++; placed++
                        pts += iso(px + 0.5f, pz + 0.5f, py.toFloat())
                        run++
                    }
                    // 抽稀绘制防糊：最多画约 220 个块点
                    val stride = maxOf(1, pts.size / 220)
                    var i = 0
                    while (i < pts.size) {
                        val pt = pts[i]
                        val t = i.toFloat() / maxOf(1, pts.size)
                        drawCircle(
                            color = accent.copy(
                                alpha = 0.35f + 0.6f * t,
                            ),
                            radius = maxOf(2.2f, cell * 0.34f),
                            center = pt,
                        )
                        i += stride
                    }
                    // 按钮：首块上方一格，红点标记
                    val btn = iso(0.5f, side - 0.5f, 1f)
                    drawCircle(
                        Win.Danger, maxOf(3.5f, cell * 0.42f), btn,
                    )
                } else {
                    // 紧凑真形：整层实心板逐层堆叠（顶层按填充率收窄）
                    val layerPx = cell * 0.92f
                    val whole = animLayers.toInt()
                    for (layer in 0..whole) {
                        val frac = if (layer == whole) {
                            animLayers - whole
                        } else {
                            1f
                        }
                        if (frac <= 0.01f) continue
                        val top = layer == whole
                        val shrink = if (top) {
                            0.35f + 0.65f * animFill
                        } else {
                            1f
                        }
                        val y = (layer + frac)
                        val path = Path().apply {
                            val a = iso(0f, 1f, y); moveTo(a.x, a.y)
                            val b = iso(sx * shrink, 1f, y)
                            lineTo(b.x, b.y)
                            val c = iso(sx * shrink, sz, y)
                            lineTo(c.x, c.y)
                            val d = iso(0f, sz, y); lineTo(d.x, d.y)
                            close()
                        }
                        drawPath(
                            path,
                            accent.copy(
                                alpha = if (top && layerEnabled) {
                                    0.55f
                                } else {
                                    0.16f + 0.26f * animFill
                                },
                            ),
                        )
                        drawPath(
                            path, dim.copy(alpha = 0.5f),
                            style = Stroke(1f),
                        )
                        if (layerPx < 3f) break
                    }
                    // 按钮：北面侧挂（0,0,0）
                    val btn = iso(0.5f, 0.5f, 0f)
                    drawCircle(
                        Win.Danger, maxOf(3.5f, cell * 0.42f), btn,
                    )
                }
            }
        }
        if (estimate != null) {
            Text(
                "占地 ${estimate.sizeX}×${estimate.sizeZ}",
                color = WsDim, fontSize = 11.sp,
                modifier = Modifier.align(Alignment.BottomStart)
                    .padding(8.dp),
            )
            Text(
                "高 ${estimate.sizeY} 层 · 红点=按钮",
                color = WsDim, fontSize = 11.sp,
                modifier = Modifier.align(Alignment.TopEnd)
                    .padding(8.dp),
            )
        }
        if (estimate == null) {
            Text(
                "选曲解析后显示塔形预览",
                color = WsDim, fontSize = 12.sp,
                modifier = Modifier.align(Alignment.Center),
            )
        }
    }
    if (density.isNotEmpty()) {
        Spacer(Modifier.height(8.dp))
        Text("音符分布（全曲）", color = WsDim, fontSize = 11.sp)
        Spacer(Modifier.height(4.dp))
        Canvas(
            Modifier.fillMaxWidth().height(36.dp)
                .clip(RoundedCornerShape(10.dp))
                .background(WsPanelHigh),
        ) {
            val barW = size.width / density.size
            density.forEachIndexed { i, v ->
                val h = maxOf(2f, size.height * v)
                drawRect(
                    color = Win.Accent.copy(alpha = 0.35f + 0.65f * v),
                    topLeft = Offset(i * barW + 1f, size.height - h),
                    size = androidx.compose.ui.geometry.Size(
                        maxOf(1f, barW - 2f), h,
                    ),
                )
            }
        }
    }
    Spacer(Modifier.height(8.dp))
    Row(
        Modifier.fillMaxWidth(),
        horizontalArrangement = Arrangement.SpaceBetween,
    ) {
        Text(
            "塔高 ${estimate?.sizeY ?: 0} 层",
            color = WsText, fontSize = 12.sp,
            fontWeight = FontWeight.Bold,
        )
        Text(
            "占地 ${estimate?.sizeX ?: side}×${estimate?.sizeZ ?: side}",
            color = WsDim, fontSize = 12.sp,
        )
        Text(
            "命令 ${estimate?.events ?: 0}",
            color = WsDim, fontSize = 12.sp,
        )
        Text(
            (if (layout == LayoutKind.SPIRAL) "螺旋" else "紧凑") +
                if (layerEnabled) " · 叠加开" else " · 叠加关",
            color = if (layerEnabled) WsText else WsDim,
            fontSize = 12.sp,
        )
    }
}
