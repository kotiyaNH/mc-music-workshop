@file:OptIn(ExperimentalMaterial3Api::class)

package ci.kz.kotiya.mcmusic

import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.OpenableColumns
import androidx.activity.ComponentActivity
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.compose.setContent
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.ExposedDropdownMenuBox
import androidx.compose.material3.ExposedDropdownMenuDefaults
import androidx.compose.material3.FilterChip
import androidx.compose.material3.FilterChipDefaults
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
import androidx.compose.material3.Slider
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.VerticalDivider
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.dynamicDarkColorScheme
import androidx.compose.material3.dynamicLightColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.material3.LocalMinimumInteractiveComponentEnforcement
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.drawText
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.view.WindowCompat
import ci.kz.kotiya.mcmusic.engine.ChannelInfo
import ci.kz.kotiya.mcmusic.engine.CommandSyntax
import ci.kz.kotiya.mcmusic.engine.PcmSample
import ci.kz.kotiya.mcmusic.engine.SampleBank
import ci.kz.kotiya.mcmusic.engine.Estimate
import ci.kz.kotiya.mcmusic.engine.ExportOptions
import ci.kz.kotiya.mcmusic.engine.LayoutKind
import ci.kz.kotiya.mcmusic.engine.MidiEngine
import ci.kz.kotiya.mcmusic.engine.MidiSong
import ci.kz.kotiya.mcmusic.engine.MusicExporter
import ci.kz.kotiya.mcmusic.engine.NoteEvent
import ci.kz.kotiya.mcmusic.engine.NotePlayer
import ci.kz.kotiya.mcmusic.engine.Sound
import java.util.Locale
import kotlin.math.floor
import kotlin.math.max
import kotlin.math.roundToInt
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/** 每行轨道高度：左侧轨道头与中间 lane 共用，保证纵向严格对齐。 */
private val TRACK_ROW_HEIGHT = 96.dp

/** 游戏刻：20 tick = 1 秒（引擎 NoteEvent.gameTick 的约定）。 */
private const val TICKS_PER_SECOND = 20

/** 小节标尺间隔：每 2 秒一格。 */
private const val RULER_TICKS = 2 * TICKS_PER_SECOND

private const val DEFAULT_STRUCTURE_NAME = "mystructure:音乐"

/** 自动占地边长候选（偶数），选使塔高 <= 20 的最小者。 */
private val AUTO_SIDE_CANDIDATES = listOf(8, 12, 16, 20, 24, 32)

private enum class ExportKind(val label: String) {
    MCWORLD("国际版 .mcworld（塔预生成）"),
    FLAT_WORLD("网易版平坦地图 zip"),
    STRUCTURE(".mcstructure 结构文件"),
    INJECT_SAVE("注入解密存档副本"),
}

/**
 * 播放位置状态单独成对象：只有真正读取它的组件（lane 绘制、标尺、时间文本、
 * 播放按钮、状态栏小标签）才会随 tick 变化失效，不带整屏重组。
 * lane/标尺在 Canvas draw 阶段读它，只触发重绘、不触发重组。
 */
private class PlaybackState {
    var tick by mutableIntStateOf(0)
    var playing by mutableStateOf(false)
}

/** 时间轴横向滚动/缩放状态，同样隔离：拖动时只重绘 lane 与标尺。 */
private class TimelineState {
    var offsetPx by mutableFloatStateOf(0f)
    var pxPerTick by mutableFloatStateOf(2f)

    /** lane 当前像素宽度（普通字段，不参与重组），用于滚动钳制。 */
    var laneWidthPx: Float = 0f
}

class MainActivity : ComponentActivity() {

    /** 外部打开（VIEW/SEND）带进来的文件 Uri，交给 Compose 层消费。 */
    private val externalUriState = mutableStateOf<Uri?>(null)

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        handleIncomingIntent(intent)
        // 普通 setContent + Scaffold padding，不开 edge-to-edge，避免状态栏/导航栏遮挡问题。
        setContent {
            McMusicTheme {
                McMusicApp(
                    externalUri = externalUriState.value,
                    onExternalConsumed = { externalUriState.value = null }
                )
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleIncomingIntent(intent)
    }

    private fun handleIncomingIntent(incoming: Intent?) {
        if (incoming == null) return
        val uri: Uri? = when (incoming.action) {
            Intent.ACTION_VIEW -> incoming.data
            Intent.ACTION_SEND -> streamExtra(incoming) ?: clipDataUri(incoming)
            Intent.ACTION_SEND_MULTIPLE -> clipDataUri(incoming)
            else -> null
        }
        if (uri != null) {
            // 尽量拿持久读权限（文件管理器分享时通常带授权标记）；拿不到也不报错，
            // 本次会话内靠临时授权仍可读。
            if (incoming.flags and Intent.FLAG_GRANT_READ_URI_PERMISSION != 0) {
                try {
                    contentResolver.takePersistableUriPermission(
                        uri, Intent.FLAG_GRANT_READ_URI_PERMISSION
                    )
                } catch (_: SecurityException) {
                    // 临时授权不可持久化，忽略。
                }
            }
            externalUriState.value = uri
        }
    }

    @Suppress("DEPRECATION")
    private fun streamExtra(incoming: Intent): Uri? =
        incoming.getParcelableExtra(Intent.EXTRA_STREAM) as? Uri

    private fun clipDataUri(incoming: Intent): Uri? {
        val clip = incoming.clipData ?: return null
        if (clip.itemCount == 0) return null
        return clip.getItemAt(0).uri
    }
}

@Composable
private fun McMusicTheme(content: @Composable () -> Unit) {
    val dark = isSystemInDarkTheme()
    val context = LocalContext.current
    val colorScheme = when {
        Build.VERSION.SDK_INT >= Build.VERSION_CODES.S ->
            if (dark) dynamicDarkColorScheme(context) else dynamicLightColorScheme(context)
        dark -> darkColorScheme()
        else -> lightColorScheme()
    }
    val activity = context as? ComponentActivity
    val statusBarColor = colorScheme.surface
    SideEffect {
        val window = activity?.window ?: return@SideEffect
        // 不开 edge-to-edge：状态栏独立着色，图标明暗与主题对齐，
        // 避免浅色底 + 白色图标看不见。
        @Suppress("DEPRECATION")
        window.statusBarColor = statusBarColor.toArgb()
        @Suppress("DEPRECATION")
        window.navigationBarColor = statusBarColor.toArgb()
        val controller = WindowCompat.getInsetsController(window, window.decorView)
        controller.isAppearanceLightStatusBars = !dark
        controller.isAppearanceLightNavigationBars = !dark
    }
    MaterialTheme(colorScheme = colorScheme, content = content)
}

@Composable
private fun McMusicApp(
    externalUri: Uri?,
    onExternalConsumed: () -> Unit
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val configuration = LocalConfiguration.current
    // 平板横屏（宽度 >= 840dp）显示右侧导出栏；手机竖屏收起为底部按钮 + 抽屉。
    val isWide = configuration.screenWidthDp >= 840
    // 平板横屏（>=1100dp）左曲库 + 中音轨 + 右导出三栏；窄些先保右栏。
    val isVeryWide = configuration.screenWidthDp >= 1100
    val isCompact = configuration.screenWidthDp < 600

    // ---- 歌曲与解析状态 ----
    var song by remember { mutableStateOf<MidiSong?>(null) }
    var status by remember { mutableStateOf("尚未导入 MIDI 文件") }
    var isParsing by remember { mutableStateOf(false) }

    // ---- 轨道编辑状态 ----
    var mutedChannels by remember { mutableStateOf<Set<Int>>(emptySet()) }
    var soloChannels by remember { mutableStateOf<Set<Int>>(emptySet()) }
    var soundOverrides by remember { mutableStateOf<Map<Int, Sound>>(emptyMap()) }
    var channelVolumes by remember { mutableStateOf<Map<Int, Double>>(emptyMap()) }
    var transpose by remember { mutableIntStateOf(0) }
    var speed by remember { mutableFloatStateOf(1f) }

    // ---- 曲库 / 最近导出 / 音色包 ----
    var libraryEntries by remember { mutableStateOf<List<LibraryEntry>>(emptyList()) }
    var recentExports by remember { mutableStateOf<List<ExportRecord>>(emptyList()) }
    var soundPackLabel by remember { mutableStateOf("内置 CC0 音色") }
    var sampleBank by remember { mutableStateOf<Map<String, PcmSample>>(emptyMap()) }
    var showLibrarySheet by remember { mutableStateOf(false) }
    var exportFormat by remember { mutableStateOf(ExportKind.MCWORLD) }
    var pendingExportFileName by remember { mutableStateOf("") }

    // ---- 导出设置 ----
    var title by remember { mutableStateOf("") }
    var structureName by remember { mutableStateOf(DEFAULT_STRUCTURE_NAME) }
    var layoutKind by remember { mutableStateOf(LayoutKind.DENSE) }
    var side by remember { mutableIntStateOf(16) }
    var sideManual by remember { mutableStateOf(false) }

    // ---- 导出执行状态 ----
    var exportingLabel by remember { mutableStateOf<String?>(null) }
    var exportProgress by remember { mutableFloatStateOf(0f) }
    var exportStage by remember { mutableStateOf("") }
    var exportJob by remember { mutableStateOf<Job?>(null) }
    var pendingExportKind by remember { mutableStateOf<ExportKind?>(null) }
    var injectSourceUri by remember { mutableStateOf<Uri?>(null) }

    // ---- 对话框/抽屉 ----
    var menuExpanded by remember { mutableStateOf(false) }
    var showHelp by remember { mutableStateOf(false) }
    var showAbout by remember { mutableStateOf(false) }
    var showExportSheet by remember { mutableStateOf(false) }

    val playback = remember { PlaybackState() }
    val timeline = remember { TimelineState() }
    val trackScrollState = rememberScrollState()
    val exportSheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)
    val player = remember { NotePlayer() }
    DisposableEffect(player) {
        onDispose { player.stop() }
    }

    // ---- 派生数据 ----
    val channels = remember(song) { song?.channels?.sortedBy { it.channel } ?: emptyList() }
    val totalTicks = remember(song, speed) {
        val current = song ?: return@remember 1
        val byDuration = (current.durationSec * TICKS_PER_SECOND).roundToInt()
        val byNotes = current.notes.maxOfOrNull { it.gameTick } ?: 0
        val raw = max(1, max(byDuration, byNotes))
        max(1, (raw / speed.coerceAtLeast(0.1f)).roundToInt())
    }
    // 有效静音：手动静音，或（存在独奏时）未被独奏的通道。
    val effectiveMuted = remember(channels, mutedChannels, soloChannels) {
        channels
            .filter { info ->
                info.channel in mutedChannels ||
                    (soloChannels.isNotEmpty() && info.channel !in soloChannels)
            }
            .map { it.channel }
            .toSet()
    }
    val audibleChannels = remember(channels, effectiveMuted) {
        channels.map { it.channel }.filter { it !in effectiveMuted }.toSet()
    }
    val estimate = remember(song, layoutKind, side, effectiveMuted, soundOverrides, transpose, speed, channelVolumes) {
        val current = song ?: return@remember null
        try {
            MusicExporter.estimate(
                current,
                ExportOptions(
                    title = "preview",
                    structureName = DEFAULT_STRUCTURE_NAME,
                    layout = layoutKind,
                    side = side,
                    mutedChannels = effectiveMuted,
                    soundOverrides = soundOverrides,
                    transpose = transpose,
                    speed = speed.toDouble(),
                    channelVolumes = channelVolumes
                )
            )
        } catch (_: Exception) {
            null
        }
    }

    // 自动占地：未手动改过边长时，选使塔高 <= 20 的最小候选边长。
    LaunchedEffect(song, layoutKind, effectiveMuted, sideManual) {
        val current = song ?: return@LaunchedEffect
        if (sideManual) return@LaunchedEffect
        val chosen = withContext(Dispatchers.Default) {
            try {
                AUTO_SIDE_CANDIDATES.firstOrNull { candidate ->
                    MusicExporter.estimate(
                        current,
                        ExportOptions(
                            title = "preview",
                            structureName = DEFAULT_STRUCTURE_NAME,
                            layout = layoutKind,
                            side = candidate,
                            mutedChannels = effectiveMuted,
                            soundOverrides = soundOverrides
                        )
                    ).sizeY <= 20
                } ?: AUTO_SIDE_CANDIDATES.last()
            } catch (_: Exception) {
                null
            }
        }
        if (chosen != null && !sideManual) side = chosen
    }

    // ---- 播放控制 ----
    fun startPlaybackWith(events: List<NoteEvent>, fromTick: Int) {
        if (events.isEmpty()) {
            status = when {
                song == null -> "请先导入 MIDI 文件再试听"
                song!!.notes.isEmpty() -> "这首 MIDI 里没有音符"
                else -> "没有可试听的音符（可能全部通道被静音）"
            }
            playback.playing = false
            return
        }
        status = "试听中（${events.size} 个音符）"
        val startTick = if (fromTick >= totalTicks) 0 else fromTick.coerceAtLeast(0)
        playback.tick = startTick
        playback.playing = true
        player.play(
            events,
            startTick,
            sampleBank,
            { tickNow -> playback.tick = tickNow },
            { playback.playing = false }
        )
    }

    fun startPlayback(fromTick: Int = playback.tick) {
        // 现算一遍：导入后立刻点播放时派生状态可能还没跟上，
        // 用旧的空列表会误报「全部通道被静音」。
        val fresh = buildPreviewEvents(
            song, effectiveMuted, soundOverrides, channelVolumes,
            transpose, speed.toDouble(),
        )
        startPlaybackWith(fresh, fromTick)
    }

    fun stopPlayback() {
        player.stop()
        playback.playing = false
    }

    /** 播放中改静音/独奏/音色时，用新过滤结果从当前 tick 无缝重启试听。 */
    fun restartIfPlaying(
        newMuted: Set<Int> = mutedChannels,
        newSolo: Set<Int> = soloChannels,
        newOverrides: Map<Int, Sound> = soundOverrides,
        newVolumes: Map<Int, Double> = channelVolumes,
        newTranspose: Int = transpose,
        newSpeed: Float = speed,
    ) {
        if (!playback.playing) return
        val newEffectiveMuted = channels
            .filter { info ->
                info.channel in newMuted ||
                    (newSolo.isNotEmpty() && info.channel !in newSolo)
            }
            .map { it.channel }
            .toSet()
        startPlaybackWith(
            buildPreviewEvents(
                song, newEffectiveMuted, newOverrides, newVolumes,
                newTranspose, newSpeed.toDouble(),
            ),
            playback.tick
        )
    }

    fun toggleMute(channel: Int) {
        val newMuted = if (channel in mutedChannels) mutedChannels - channel
        else mutedChannels + channel
        mutedChannels = newMuted
        restartIfPlaying(newMuted, soloChannels, soundOverrides)
    }

    fun toggleSolo(channel: Int) {
        val newSolo = if (channel in soloChannels) soloChannels - channel
        else soloChannels + channel
        soloChannels = newSolo
        restartIfPlaying(mutedChannels, newSolo, soundOverrides)
    }

    fun changeSound(info: ChannelInfo, newSound: Sound) {
        val newOverrides = if (newSound == info.defaultSound) {
            soundOverrides - info.channel
        } else {
            soundOverrides + (info.channel to newSound)
        }
        soundOverrides = newOverrides
        restartIfPlaying(mutedChannels, soloChannels, newOverrides)
    }

    // ---- 导入 ----
    suspend fun loadFromBytes(displayName: String, bytes: ByteArray) {
        if (isParsing) return
        isParsing = true
        stopPlayback()
        try {
            status = "正在解析 $displayName …"
            // 解析放后台线程，2.4 万音也不卡界面。
            val parsed = withContext(Dispatchers.Default) {
                MidiEngine.parse(bytes, displayName)
            }
            // 入曲库持久化，下次直接从左栏打开。
            withContext(Dispatchers.IO) {
                LibraryStore.add(
                    context, displayName, bytes,
                    parsed.notes.size, parsed.channels.size, parsed.durationSec,
                )
            }
            libraryEntries = LibraryStore.entries(context)
            song = parsed
            mutedChannels = emptySet()
            soloChannels = emptySet()
            soundOverrides = emptyMap()
            channelVolumes = emptyMap()
            transpose = 0
            speed = 1f
            title = parsed.fileName.substringBeforeLast('.', parsed.fileName)
            structureName = DEFAULT_STRUCTURE_NAME
            layoutKind = LayoutKind.DENSE
            sideManual = false
            side = 16
            playback.tick = 0
            playback.playing = false
            timeline.offsetPx = 0f
            val parsedTotalTicks = max(
                1,
                max(
                    (parsed.durationSec * TICKS_PER_SECOND).roundToInt(),
                    parsed.notes.maxOfOrNull { it.gameTick } ?: 0
                )
            )
            // 初始缩放：整首歌大约铺满一屏多一点，长歌则钳到下限后横向滚动。
            timeline.pxPerTick = (900f / parsedTotalTicks).coerceIn(0.25f, 3f)
            status = "解析完成：${parsed.fileName}，${parsed.channels.size} 通道，" +
                "${parsed.notes.size} 音符，时长 ${formatSeconds(parsed.durationSec)}"
        } catch (error: Exception) {
            status = "解析失败：${error.message ?: error.javaClass.simpleName}（请确认是 .mid/.midi 文件）"
        } finally {
            isParsing = false
        }
    }

    LaunchedEffect(Unit) {
        libraryEntries = LibraryStore.entries(context)
        recentExports = LibraryStore.recentExports(context)
        soundPackLabel = if (SampleBank.selectedPack(context) == "custom") {
            "我的音色包"
        } else {
            "内置 CC0 音色"
        }
        sampleBank = withContext(Dispatchers.IO) { SampleBank.load(context) }
    }

    // ---- 导出 ----
    suspend fun loadFromUri(uri: Uri) {
        if (isParsing) return
        val displayName = queryDisplayName(context, uri)
        val bytes = try {
            withContext(Dispatchers.IO) {
                context.contentResolver.openInputStream(uri)?.use { stream -> stream.readBytes() }
                    ?: throw IllegalStateException("无法打开所选文件")
            }
        } catch (error: Exception) {
            status = "打开失败：${error.message ?: error.javaClass.simpleName}"
            return
        }
        loadFromBytes(displayName, bytes)
    }

    // 外部打开的文件：解析完再消费，避免 effect 取消把解析协程带走。
    LaunchedEffect(externalUri) {
        val uri = externalUri ?: return@LaunchedEffect
        loadFromUri(uri)
        onExternalConsumed()
    }

    fun buildExportOptions(kind: ExportKind): ExportOptions = ExportOptions(
        title = title.ifBlank {
            song?.fileName?.substringBeforeLast('.', song?.fileName ?: "音乐") ?: "音乐"
        },
        structureName = structureName.ifBlank { DEFAULT_STRUCTURE_NAME },
        layout = layoutKind,
        side = side,
        mutedChannels = effectiveMuted,
        soundOverrides = soundOverrides,
        transpose = transpose,
        speed = speed.toDouble(),
        channelVolumes = channelVolumes,
        syntax = if (kind == ExportKind.MCWORLD) {
            CommandSyntax.INTERNATIONAL
        } else {
            CommandSyntax.NETEASE
        }
    )

    fun executeExport(kind: ExportKind, destinationUri: Uri) {
        val currentSong = song
        if (currentSong == null) {
            status = "请先导入 MIDI 文件"
            return
        }
        if (exportingLabel != null) return
        val options = buildExportOptions(kind)
        val sourceUri = injectSourceUri
        exportingLabel = when (kind) {
            ExportKind.MCWORLD -> "正在生成国际版存档…"
            ExportKind.FLAT_WORLD -> "正在生成平坦地图…"
            ExportKind.STRUCTURE -> "正在生成结构文件…"
            ExportKind.INJECT_SAVE -> "正在注入存档副本…"
        }
        exportProgress = 0f
        exportStage = "准备导出…"
        exportJob = scope.launch {
            try {
                val outputBytes = withContext(Dispatchers.Default) {
                    val job = currentCoroutineContext()[Job]
                    val checkCancelled: () -> Unit = {
                        if (job?.isCancelled == true) throw CancellationException("导出已取消")
                    }
                    var lastFraction = -1f
                    var lastStage = ""
                    val progress: (Float, String) -> Unit = { fraction, stage ->
                        val clamped = fraction.coerceIn(0f, 1f)
                        // 节流：阶段变化或进度涨 0.5% 才刷界面
                        if (stage != lastStage || clamped - lastFraction >= 0.005f ||
                            clamped >= 1f
                        ) {
                            lastFraction = clamped
                            lastStage = stage
                            exportProgress = clamped
                            exportStage = stage
                        }
                    }
                    when (kind) {
                        ExportKind.MCWORLD -> {
                            val template = context.assets.open("level.dat")
                                .use { stream -> stream.readBytes() }
                            MusicExporter.buildMcWorld(
                                currentSong, options, template, progress, checkCancelled
                            )
                        }
                        ExportKind.FLAT_WORLD -> {
                            val template = context.assets.open("level.dat")
                                .use { stream -> stream.readBytes() }
                            MusicExporter.buildFlatWorldZip(
                                currentSong, options, template, progress, checkCancelled
                            )
                        }
                        ExportKind.STRUCTURE ->
                            MusicExporter.buildStructure(currentSong, options, progress, checkCancelled)
                        ExportKind.INJECT_SAVE -> {
                            val source = sourceUri
                                ?: throw IllegalStateException("尚未选择要注入的存档 zip")
                            val saveBytes = context.contentResolver.openInputStream(source)
                                ?.use { stream -> stream.readBytes() }
                                ?: throw IllegalStateException("无法打开所选存档 zip")
                            MusicExporter.injectIntoSaveZip(
                                saveBytes, currentSong, options, progress, checkCancelled
                            )
                        }
                    }
                }
                withContext(Dispatchers.IO) {
                    context.contentResolver.openOutputStream(destinationUri, "wt")
                        ?.use { stream -> stream.write(outputBytes) }
                        ?: throw IllegalStateException("无法写入所选保存位置")
                }
                exportProgress = 1f
                LibraryStore.recordExport(
                    context,
                    pendingExportFileName.ifBlank { kind.label },
                    kind.label,
                )
                recentExports = LibraryStore.recentExports(context)
                status = when (kind) {
                    ExportKind.MCWORLD -> "国际版 .mcworld 已导出，进游戏按塔边按钮播放"
                    ExportKind.FLAT_WORLD -> "平坦地图 zip 已导出"
                    ExportKind.STRUCTURE -> ".mcstructure 已导出"
                    ExportKind.INJECT_SAVE -> "注入后的存档副本已导出（原存档未改动）"
                }
            } catch (error: CancellationException) {
                status = "导出已取消"
            } catch (error: Exception) {
                status = "导出失败：${error.message ?: error.javaClass.simpleName}"
            } finally {
                exportingLabel = null
                exportJob = null
            }
        }
    }

    // ---- 文件选择器（全部原生 ActivityResult 契约）----
    val importLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.OpenDocument()
    ) { uri ->
        if (uri != null) scope.launch { loadFromUri(uri) }
    }
    val batchImportLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.OpenMultipleDocuments()
    ) { uris ->
        if (uris.isNotEmpty()) {
            scope.launch {
                var opened = false
                var added = 0
                for (uri in uris) {
                    try {
                        val name = queryDisplayName(context, uri)
                        val bytes = withContext(Dispatchers.IO) {
                            context.contentResolver.openInputStream(uri)
                                ?.use { stream -> stream.readBytes() }
                                ?: throw IllegalStateException("无法打开")
                        }
                        val parsed = withContext(Dispatchers.Default) {
                            MidiEngine.parse(bytes, name)
                        }
                        withContext(Dispatchers.IO) {
                            LibraryStore.add(
                                context, name, bytes, parsed.notes.size,
                                parsed.channels.size, parsed.durationSec,
                            )
                        }
                        added++
                        if (!opened) {
                            loadFromBytes(name, bytes)
                            opened = true
                        }
                    } catch (_: Exception) {
                        // 单个坏文件跳过，不中断批量
                    }
                }
                libraryEntries = LibraryStore.entries(context)
                status = "批量导入完成：$added 首已入曲库"
            }
        }
    }
    val soundPackLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.OpenMultipleDocuments()
    ) { uris ->
        if (uris.isNotEmpty()) {
            scope.launch {
                try {
                    val files = withContext(Dispatchers.IO) {
                        uris.map { uri ->
                            val name = queryDisplayName(context, uri)
                            val bytes = context.contentResolver.openInputStream(uri)
                                ?.use { stream -> stream.readBytes() }
                                ?: throw IllegalStateException("无法打开 $name")
                            name to bytes
                        }
                    }
                    val mapped = withContext(Dispatchers.IO) {
                        SampleBank.importPack(context, files)
                    }
                    if (mapped.isEmpty()) {
                        status = "音色包里没找到 harp/bass/guitar/bell/flute/bd/snare/hat 的 ogg/wav"
                    } else {
                        sampleBank = withContext(Dispatchers.IO) { SampleBank.load(context) }
                        soundPackLabel = "我的音色包"
                        status = "音色包已导入：${mapped.joinToString("、")}，试听已切换"
                    }
                } catch (error: Exception) {
                    status = "音色包导入失败：${error.message ?: error.javaClass.simpleName}"
                }
            }
        }
    }
    val zipCreateLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.CreateDocument("application/zip")
    ) { uri ->
        if (uri != null) executeExport(pendingExportKind ?: ExportKind.FLAT_WORLD, uri)
    }
    val structureCreateLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.CreateDocument("application/octet-stream")
    ) { uri ->
        if (uri != null) executeExport(ExportKind.STRUCTURE, uri)
    }
    val pickSaveLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.OpenDocument()
    ) { uri ->
        if (uri != null) {
            injectSourceUri = uri
            pendingExportKind = ExportKind.INJECT_SAVE
            zipCreateLauncher.launch(pendingExportFileName.ifBlank { "音乐-注入副本.zip" })
        }
    }

    fun zoomBy(factor: Float) {
        val oldZoom = timeline.pxPerTick
        val newZoom = (oldZoom * factor).coerceIn(0.1f, 24f)
        timeline.offsetPx = clampTimelineOffset(
            timeline.offsetPx * newZoom / oldZoom, newZoom, totalTicks, timeline.laneWidthPx
        )
        timeline.pxPerTick = newZoom
    }

    fun zoomToFit() {
        val availableWidth = if (timeline.laneWidthPx > 0f) timeline.laneWidthPx else 900f
        timeline.pxPerTick = (availableWidth / totalTicks).coerceIn(0.05f, 24f)
        timeline.offsetPx = 0f
    }

    fun launchExport(kind: ExportKind) {
        showExportSheet = false
        pendingExportKind = kind
        val baseName = sanitizeFileName(title, "音乐")
        when (kind) {
            ExportKind.MCWORLD -> {
                pendingExportFileName = "$baseName.mcworld"
                zipCreateLauncher.launch(pendingExportFileName)
            }
            ExportKind.FLAT_WORLD -> {
                pendingExportFileName = "$baseName-平坦地图.zip"
                zipCreateLauncher.launch(pendingExportFileName)
            }
            ExportKind.STRUCTURE -> {
                pendingExportFileName = "$baseName.mcstructure"
                structureCreateLauncher.launch(pendingExportFileName)
            }
            ExportKind.INJECT_SAVE -> {
                pendingExportFileName = "$baseName-注入副本.zip"
                pickSaveLauncher.launch(arrayOf("*/*"))
            }
        }
    }

    val exportPanel: @Composable (Modifier) -> Unit = { panelModifier ->
        ExportPanel(
            modifier = panelModifier,
            songPresent = song != null,
            estimate = estimate,
            title = title,
            onTitleChange = { newTitle -> title = newTitle },
            structureName = structureName,
            onStructureNameChange = { newName -> structureName = newName },
            layoutKind = layoutKind,
            onLayoutChange = { newLayout -> layoutKind = newLayout },
            side = side,
            sideManual = sideManual,
            onSideChange = { newSide ->
                side = newSide
                sideManual = true
            },
            onSideAuto = { sideManual = false },
            exportFormat = exportFormat,
            onFormatChange = { newFormat -> exportFormat = newFormat },
            transpose = transpose,
            onTransposeChange = { newTranspose ->
                transpose = newTranspose
                restartIfPlaying(newTranspose = newTranspose)
            },
            speed = speed,
            onSpeedChange = { newSpeed ->
                speed = newSpeed
                restartIfPlaying(newSpeed = newSpeed)
            },
            soundPackLabel = soundPackLabel,
            onImportSoundPack = { soundPackLauncher.launch(arrayOf("*/*")) },
            onUseBuiltinPack = {
                SampleBank.selectPack(context, "builtin")
                soundPackLabel = "内置 CC0 音色"
                scope.launch {
                    sampleBank = withContext(Dispatchers.IO) { SampleBank.load(context) }
                }
                status = "试听音色已切回内置 CC0"
            },
            exporting = exportingLabel != null,
            onExportSelected = { launchExport(exportFormat) }
        )
    }

    val libraryColumn: @Composable (Modifier) -> Unit = { libraryModifier ->
        LibraryColumn(
            modifier = libraryModifier,
            entries = libraryEntries,
            recentExports = recentExports,
            currentName = song?.fileName,
            onOpen = { entry ->
                showLibrarySheet = false
                scope.launch {
                    val bytes = withContext(Dispatchers.IO) {
                        LibraryStore.fileFor(context, entry.id).readBytes()
                    }
                    loadFromBytes(entry.displayName, bytes)
                }
            },
            onRemove = { entry ->
                LibraryStore.remove(context, entry.id)
                libraryEntries = LibraryStore.entries(context)
            },
            onImport = { importLauncher.launch(arrayOf("*/*")) },
            onBatchImport = { batchImportLauncher.launch(arrayOf("*/*")) }
        )
    }

    Scaffold(
        topBar = {
            TopAppBar(
                title = {
                    Text(
                        text = "MC音乐工坊",
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis
                    )
                },
                actions = {
                    TextButton(
                        onClick = { importLauncher.launch(arrayOf("*/*")) },
                        contentPadding = PaddingValues(horizontal = 8.dp)
                    ) { Text("导入") }
                    if (!isCompact) {
                        TextButton(
                            onClick = { batchImportLauncher.launch(arrayOf("*/*")) },
                            contentPadding = PaddingValues(horizontal = 8.dp)
                        ) { Text("批量导入") }
                    }
                    PlayStopTopButton(
                        playback = playback,
                        enabled = song != null,
                        onPlay = { startPlayback() },
                        onStop = { stopPlayback() }
                    )
                    TextButton(
                        onClick = { zoomBy(1f / 1.3f) },
                        contentPadding = PaddingValues(horizontal = 6.dp)
                    ) { Text("−") }
                    ZoomLabel(timeline = timeline)
                    TextButton(
                        onClick = { zoomBy(1.3f) },
                        contentPadding = PaddingValues(horizontal = 6.dp)
                    ) { Text("＋") }
                    Box {
                        TextButton(
                            onClick = { menuExpanded = true },
                            contentPadding = PaddingValues(horizontal = 8.dp)
                        ) { Text("菜单▾") }
                        DropdownMenu(
                            expanded = menuExpanded,
                            onDismissRequest = { menuExpanded = false }
                        ) {
                            DropdownMenuItem(
                                text = { Text("批量导入 MIDI") },
                                onClick = {
                                    menuExpanded = false
                                    batchImportLauncher.launch(arrayOf("*/*"))
                                }
                            )
                            DropdownMenuItem(
                                text = { Text("导入音色包") },
                                onClick = {
                                    menuExpanded = false
                                    soundPackLauncher.launch(arrayOf("*/*"))
                                }
                            )
                            DropdownMenuItem(
                                text = { Text("使用说明") },
                                onClick = {
                                    menuExpanded = false
                                    showHelp = true
                                }
                            )
                            DropdownMenuItem(
                                text = { Text("关于") },
                                onClick = {
                                    menuExpanded = false
                                    showAbout = true
                                }
                            )
                        }
                    }
                }
            )
        },
        bottomBar = {
            StatusBar(
                status = status,
                estimate = estimate,
                playback = playback,
                compact = isCompact
            )
        }
    ) { scaffoldPadding ->
        Column(
            modifier = Modifier
                .padding(scaffoldPadding)
                .fillMaxSize()
        ) {
            if (isParsing) {
                LinearProgressIndicator(modifier = Modifier.fillMaxWidth())
            }

            TransportBar(
                playback = playback,
                totalTicks = totalTicks,
                enabled = song != null,
                onPlay = { startPlayback() },
                onStop = { stopPlayback() },
                onSeekFinished = { seekTick ->
                    playback.tick = seekTick
                    if (playback.playing) startPlayback(seekTick)
                },
                onZoomFit = { zoomToFit() }
            )

            SongInfoBar(song = song)

            HorizontalDivider()

            Row(modifier = Modifier.weight(1f).fillMaxWidth()) {
                if (isVeryWide) {
                    libraryColumn(Modifier.width(252.dp).fillMaxHeight())
                    VerticalDivider()
                }
                Column(modifier = Modifier.weight(1f).fillMaxHeight()) {
                    val currentSong = song
                    if (currentSong == null) {
                        EmptyState(
                            isParsing = isParsing,
                            onImport = { importLauncher.launch(arrayOf("*/*")) }
                        )
                    } else if (channels.isEmpty()) {
                        Box(
                            modifier = Modifier.fillMaxSize(),
                            contentAlignment = Alignment.Center
                        ) {
                            Text(
                                text = "这个文件里没有可用的音符通道",
                                color = MaterialTheme.colorScheme.onSurfaceVariant
                            )
                        }
                    } else {
                        val trackHeadWidth = if (isCompact) 196.dp else 292.dp

                        // 小节标尺行：左侧与轨道头同宽，右侧标尺与 lane 共用滚动/缩放。
                        Row(
                            modifier = Modifier.fillMaxWidth().height(30.dp),
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            Box(
                                modifier = Modifier.width(trackHeadWidth).fillMaxHeight()
                                    .background(MaterialTheme.colorScheme.surfaceVariant),
                                contentAlignment = Alignment.CenterStart
                            ) {
                                Text(
                                    text = "  轨道（M 静音 / S 独奏）",
                                    style = MaterialTheme.typography.labelSmall,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                    maxLines = 1
                                )
                            }
                            RulerCanvas(
                                modifier = Modifier.weight(1f).fillMaxHeight(),
                                timeline = timeline,
                                playback = playback
                            )
                        }
                        HorizontalDivider()

                        // 轨道头与 lane 放在同一个纵向滚动容器里，行高一致、天然对齐。
                        Row(
                            modifier = Modifier
                                .weight(1f)
                                .fillMaxWidth()
                                .verticalScroll(trackScrollState)
                        ) {
                            Column(
                                modifier = Modifier
                                    .width(trackHeadWidth)
                                    .background(MaterialTheme.colorScheme.surfaceVariant)
                            ) {
                                channels.forEach { info ->
                                    TrackHeadRow(
                                        info = info,
                                        sound = soundOverrides[info.channel]
                                            ?: info.defaultSound,
                                        muted = info.channel in mutedChannels,
                                        solo = info.channel in soloChannels,
                                        dimmed = info.channel in effectiveMuted,
                                        compact = isCompact,
                                        onSoundChange = { newSound ->
                                            changeSound(info, newSound)
                                        },
                                        volume = (channelVolumes[info.channel] ?: 1.0).toFloat(),
                                        onVolumeChange = { newVolume ->
                                            val newVolumes = channelVolumes +
                                                (info.channel to newVolume.toDouble())
                                            channelVolumes = newVolumes
                                            restartIfPlaying(newVolumes = newVolumes)
                                        },
                                        onToggleMute = { toggleMute(info.channel) },
                                        onToggleSolo = { toggleSolo(info.channel) }
                                    )
                                    HorizontalDivider()
                                }
                            }
                            VerticalDivider()
                            LaneCanvas(
                                modifier = Modifier
                                    .weight(1f)
                                    .height(TRACK_ROW_HEIGHT * channels.size),
                                song = currentSong,
                                channels = channels,
                                audibleChannels = audibleChannels,
                                soundOverrides = soundOverrides,
                                timeline = timeline,
                                playback = playback,
                                totalTicks = totalTicks,
                                onSeek = { seekTick ->
                                    playback.tick = seekTick
                                    if (playback.playing) startPlayback(seekTick)
                                }
                            )
                        }
                    }
                }

                if (isWide) {
                    VerticalDivider()
                    exportPanel(Modifier.width(332.dp).fillMaxHeight())
                }
            }

            // 手机竖屏：左右栏收起，底部按钮打开曲库/导出抽屉，不与 lane 重叠。
            if (!isWide) {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 12.dp, vertical = 8.dp),
                    horizontalArrangement = Arrangement.spacedBy(10.dp)
                ) {
                    OutlinedButton(
                        onClick = { showLibrarySheet = true },
                        modifier = Modifier.weight(1f)
                    ) { Text("曲库") }
                    Button(
                        onClick = { showExportSheet = true },
                        modifier = Modifier.weight(1f)
                    ) { Text("导出设置") }
                }
            }
        }
    }

    if (!isVeryWide && showLibrarySheet) {
        ModalBottomSheet(
            onDismissRequest = { showLibrarySheet = false },
            sheetState = exportSheetState
        ) {
            libraryColumn(
                Modifier
                    .fillMaxWidth()
                    .heightIn(max = 640.dp)
            )
        }
    }

    if (!isWide && showExportSheet) {
        ModalBottomSheet(
            onDismissRequest = { showExportSheet = false },
            sheetState = exportSheetState
        ) {
            exportPanel(
                Modifier
                    .fillMaxWidth()
                    .heightIn(max = 640.dp)
            )
        }
    }

    val currentExportingLabel = exportingLabel
    if (currentExportingLabel != null) {
        AlertDialog(
            onDismissRequest = { /* 导出中不可关闭 */ },
            title = { Text(currentExportingLabel) },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    LinearProgressIndicator(
                        progress = { exportProgress },
                        modifier = Modifier.fillMaxWidth()
                    )
                    Text(
                        text = "${(exportProgress * 100).roundToInt()}% · $exportStage",
                        style = MaterialTheme.typography.bodyMedium
                    )
                }
            },
            confirmButton = {
                TextButton(onClick = { exportJob?.cancel() }) { Text("取消导出") }
            }
        )
    }

    if (showHelp) {
        AlertDialog(
            onDismissRequest = { showHelp = false },
            title = { Text("使用说明") },
            text = {
                Text(
                    "1. 点「导入」选择 .mid/.midi（可批量导入），导入过的在曲库里，" +
                        "点一下重新打开。\n" +
                        "2. 每行是一个 MIDI 通道：换音色、M 静音、S 独奏、拖音量；" +
                        "试听和导出都按当前设置。\n" +
                        "3. 中间是音轨图：横向拖动滚动，点按或拖进度条定位，顶部 −/＋ 缩放。\n" +
                        "4. 导出格式可选：国际版 .mcworld 塔已生成在出生点旁、按按钮即播；" +
                        "网易版平坦地图 zip 导入后用结构方块加载 mystructure:音乐；" +
                        ".mcstructure 是结构文件；注入存档导出新副本、原存档不动。\n" +
                        "5. 移调/变速在导出面板，试听同步生效。音色默认内置 CC0 采样，" +
                        "也可导入自己的音色包（zip 或 harp.ogg/bass.ogg 等文件）。"
                )
            },
            confirmButton = {
                TextButton(onClick = { showHelp = false }) { Text("知道了") }
            }
        )
    }

    if (showAbout) {
        AlertDialog(
            onDismissRequest = { showAbout = false },
            title = { Text("关于 MC音乐工坊") },
            text = {
                Text(
                    "把 MIDI 转成《我的世界》命令方块音乐 v0.2.0：网易版旧语法 / " +
                        "国际版基岩语法双导出，连锁命令方块链，音色映射到音符盒" +
                        "（竖琴/贝斯/吉他/长笛/铃铛/鼓组）。试听内置 CC0 采样" +
                        "（VCSL/VSCO2 CE），可导入自己的音色包。全部在本机离线完成。"
                )
            },
            confirmButton = {
                TextButton(onClick = { showAbout = false }) { Text("关闭") }
            }
        )
    }
}

/** 顶部播放/停止切换按钮：单独组件，只它随 playing 状态重组。 */
@Composable
private fun PlayStopTopButton(
    playback: PlaybackState,
    enabled: Boolean,
    onPlay: () -> Unit,
    onStop: () -> Unit
) {
    TextButton(
        onClick = { if (playback.playing) onStop() else onPlay() },
        enabled = enabled,
        contentPadding = PaddingValues(horizontal = 8.dp)
    ) {
        Text(if (playback.playing) "■ 停止" else "▶ 播放")
    }
}

/** 顶部缩放百分比：单独组件，只它随缩放重组。 */
@Composable
private fun ZoomLabel(timeline: TimelineState) {
    Text(
        text = "${(timeline.pxPerTick / 2f * 100f).roundToInt()}%",
        style = MaterialTheme.typography.labelMedium,
        color = MaterialTheme.colorScheme.onSurfaceVariant
    )
}

/**
 * 走带栏：播放/停止、当前时间、进度 Slider、总时长、适应宽度。
 * 读 playback.tick 的只有这个组件，tick 刷新不带整屏重组。
 */
@Composable
private fun TransportBar(
    playback: PlaybackState,
    totalTicks: Int,
    enabled: Boolean,
    onPlay: () -> Unit,
    onStop: () -> Unit,
    onSeekFinished: (Int) -> Unit,
    onZoomFit: () -> Unit
) {
    var draggingValue by remember { mutableStateOf<Float?>(null) }
    val shownTick = draggingValue?.roundToInt() ?: playback.tick

    Row(
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 12.dp, vertical = 4.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp)
    ) {
        Button(
            onClick = onPlay,
            enabled = enabled && !playback.playing,
            contentPadding = PaddingValues(horizontal = 14.dp, vertical = 8.dp)
        ) { Text("▶ 播放") }
        OutlinedButton(
            onClick = onStop,
            enabled = enabled && playback.playing,
            contentPadding = PaddingValues(horizontal = 14.dp, vertical = 8.dp)
        ) { Text("■ 停止") }
        Text(
            text = formatTickTime(shownTick),
            style = MaterialTheme.typography.bodyMedium,
            fontWeight = FontWeight.Medium
        )
        Slider(
            value = (draggingValue ?: playback.tick.toFloat())
                .coerceIn(0f, totalTicks.toFloat()),
            onValueChange = { newValue ->
                draggingValue = newValue
                playback.tick = newValue.roundToInt()
            },
            onValueChangeFinished = {
                val seekTick = (draggingValue ?: playback.tick.toFloat()).roundToInt()
                draggingValue = null
                onSeekFinished(seekTick.coerceIn(0, totalTicks))
            },
            valueRange = 0f..totalTicks.toFloat(),
            enabled = enabled,
            modifier = Modifier.weight(1f)
        )
        Text(
            text = formatTickTime(totalTicks),
            style = MaterialTheme.typography.bodyMedium,
            color = MaterialTheme.colorScheme.onSurfaceVariant
        )
        TextButton(
            onClick = onZoomFit,
            enabled = enabled,
            contentPadding = PaddingValues(horizontal = 8.dp)
        ) { Text("适应") }
    }
}

/** 解析报告信息条：文件名、通道数、音符数、时长、轨道名。 */
@Composable
private fun SongInfoBar(song: MidiSong?) {
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 12.dp, vertical = 2.dp)
    ) {
        if (song == null) {
            Text(
                text = "导入 MIDI 后，这里显示文件信息；左侧调音色与静音/独奏，右侧导出。",
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis
            )
        } else {
            Text(
                text = "${song.fileName} · ${song.channels.size} 通道 · ${song.notes.size} 音符 · " +
                    "时长 ${formatSeconds(song.durationSec)} · ${song.trackCount} 轨",
                style = MaterialTheme.typography.bodyMedium,
                fontWeight = FontWeight.Medium,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis
            )
            val namedTracks = song.trackNames.filter { trackName -> trackName.isNotBlank() }
            if (namedTracks.isNotEmpty()) {
                Text(
                    text = "轨道名：" + namedTracks.joinToString(" / "),
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis
                )
            }
        }
    }
}

@Composable
private fun EmptyState(isParsing: Boolean, onImport: () -> Unit) {
    Box(modifier = Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
        Column(
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(12.dp),
            modifier = Modifier.padding(24.dp)
        ) {
            Text(
                text = "把 MIDI 变成命令方块音乐",
                style = MaterialTheme.typography.headlineSmall,
                fontWeight = FontWeight.Bold
            )
            Text(
                text = "导入 .mid/.midi 后按通道调音色、试听，再导出平坦地图、" +
                    "结构文件，或注入解密存档副本。",
                style = MaterialTheme.typography.bodyMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant
            )
            Button(onClick = onImport, enabled = !isParsing) {
                Text(if (isParsing) "正在解析…" else "导入 .mid 文件")
            }
        }
    }
}

/** 底部状态栏：状态文本 + 估算摘要 + 播放状态。 */
@Composable
private fun StatusBar(
    status: String,
    estimate: Estimate?,
    playback: PlaybackState,
    compact: Boolean
) {
    Surface(tonalElevation = 3.dp) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 12.dp, vertical = 7.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            Text(
                text = status,
                style = MaterialTheme.typography.bodySmall,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.weight(1f)
            )
            if (!compact && estimate != null) {
                Text(
                    text = "约 ${estimate.blocks} 方块 · " +
                        "${estimate.sizeX}×${estimate.sizeY}×${estimate.sizeZ}",
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    maxLines = 1
                )
            }
            PlayingLabel(playback = playback)
        }
    }
}

/** 播放状态小标签：单独组件，只它随 playing 重组。 */
@Composable
private fun PlayingLabel(playback: PlaybackState) {
    Text(
        text = if (playback.playing) "● 播放中" else "○ 已停止",
        style = MaterialTheme.typography.bodySmall,
        color = if (playback.playing) {
            MaterialTheme.colorScheme.primary
        } else {
            MaterialTheme.colorScheme.onSurfaceVariant
        },
        maxLines = 1
    )
}

/**
 * 左侧轨道头一行：通道号、GM 乐器、音符数、音色下拉、M/S 切换。
 * 控件全部原生组件；M/S 用 FilterChip（material3 1.3.1 无文本 ToggleButton，
 * FilterChip 是该版本原生的可切换控件）。
 */
@Composable
private fun TrackHeadRow(
    info: ChannelInfo,
    sound: Sound,
    muted: Boolean,
    solo: Boolean,
    dimmed: Boolean,
    compact: Boolean,
    volume: Float,
    onVolumeChange: (Float) -> Unit,
    onSoundChange: (Sound) -> Unit,
    onToggleMute: () -> Unit,
    onToggleSolo: () -> Unit
) {
    val contentAlpha = if (dimmed) 0.45f else 1f
    // 关闭 48dp 最小触控尺寸强制，否则 M/S chip 与音色按钮会把固定行高撑爆、
    // 与 lane 行错位裁切；轨道头是密集 DAW 控件，按设计高度排布。
    CompositionLocalProvider(LocalMinimumInteractiveComponentEnforcement provides false) {
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .height(TRACK_ROW_HEIGHT)
            .padding(horizontal = 8.dp, vertical = 6.dp),
        verticalArrangement = Arrangement.spacedBy(4.dp)
    ) {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp)
        ) {
            Text(
                text = "Ch${info.channel + 1}",
                style = MaterialTheme.typography.titleSmall,
                fontWeight = FontWeight.Bold,
                color = MaterialTheme.colorScheme.onSurface.copy(alpha = contentAlpha)
            )
            Text(
                text = if (compact) {
                    "${info.noteCount}音"
                } else if (info.isDrums) {
                    "鼓组 · ${info.noteCount} 音"
                } else {
                    "GM ${info.program + 1} ${gmFamilyName(info.program)} · ${info.noteCount} 音"
                },
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = contentAlpha),
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.weight(1f)
            )
            FilterChip(
                selected = muted,
                onClick = onToggleMute,
                label = { Text("M") },
                colors = FilterChipDefaults.filterChipColors(
                    selectedContainerColor = MaterialTheme.colorScheme.error,
                    selectedLabelColor = MaterialTheme.colorScheme.onError
                ),
                modifier = Modifier.height(30.dp)
            )
            FilterChip(
                selected = solo,
                onClick = onToggleSolo,
                label = { Text("S") },
                colors = FilterChipDefaults.filterChipColors(
                    selectedContainerColor = MaterialTheme.colorScheme.tertiary,
                    selectedLabelColor = MaterialTheme.colorScheme.onTertiary
                ),
                modifier = Modifier.height(30.dp)
            )
        }

        var dropdownExpanded by remember(info.channel) { mutableStateOf(false) }
        ExposedDropdownMenuBox(
            expanded = dropdownExpanded,
            onExpandedChange = { newExpanded -> dropdownExpanded = newExpanded }
        ) {
            OutlinedButton(
                onClick = { dropdownExpanded = true },
                modifier = Modifier
                    .menuAnchor()
                    .fillMaxWidth()
                    .height(30.dp),
                contentPadding = PaddingValues(horizontal = 10.dp, vertical = 0.dp)
            ) {
                Text(
                    text = "音色：${sound.label}（${sound.id}）",
                    style = MaterialTheme.typography.bodySmall,
                    maxLines = 1,
                    modifier = Modifier.weight(1f)
                )
                ExposedDropdownMenuDefaults.TrailingIcon(expanded = dropdownExpanded)
            }
            ExposedDropdownMenu(
                expanded = dropdownExpanded,
                onDismissRequest = { dropdownExpanded = false }
            ) {
                Sound.values().forEach { candidate ->
                    DropdownMenuItem(
                        text = {
                            Text(
                                if (candidate == Sound.DRUMS) {
                                    "${candidate.label}（${candidate.id}）"
                                } else {
                                    "${candidate.label}（${candidate.id}，基准 ${candidate.base}）"
                                }
                            )
                        },
                        onClick = {
                            dropdownExpanded = false
                            onSoundChange(candidate)
                        }
                    )
                }
            }
        }

        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp)
        ) {
            Text(
                text = "音量",
                style = MaterialTheme.typography.labelSmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant
                    .copy(alpha = contentAlpha)
            )
            Slider(
                value = volume,
                onValueChange = onVolumeChange,
                valueRange = 0f..1f,
                modifier = Modifier.weight(1f).height(24.dp)
            )
            Text(
                text = "${(volume * 100).roundToInt()}%",
                style = MaterialTheme.typography.labelSmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant
                    .copy(alpha = contentAlpha)
            )
        }
    }
    }
}

/**
 * 小节标尺：每 2 秒一格刻度 + 时间标签，播放头位置同步画小标记。
 * 状态在 draw 阶段读取，只重绘不重组。
 */
@Composable
private fun RulerCanvas(
    modifier: Modifier,
    timeline: TimelineState,
    playback: PlaybackState
) {
    val textMeasurer = rememberTextMeasurer()
    val labelColor = MaterialTheme.colorScheme.onSurfaceVariant
    val lineColor = MaterialTheme.colorScheme.outlineVariant
    val playheadColor = MaterialTheme.colorScheme.error
    val backgroundColor = MaterialTheme.colorScheme.surfaceVariant

    Canvas(modifier = modifier.background(backgroundColor)) {
        val canvasWidth = this.size.width
        val canvasHeight = this.size.height
        val zoom = timeline.pxPerTick
        val startTick = timeline.offsetPx / zoom
        val endTick = startTick + canvasWidth / zoom

        // 次刻度：每 0.5 秒，够宽才画。
        if (zoom * (TICKS_PER_SECOND / 2) >= 18f) {
            var minorTick = floor(startTick / (TICKS_PER_SECOND / 2)).toInt() *
                (TICKS_PER_SECOND / 2)
            while (minorTick <= endTick) {
                val xPos = (minorTick - startTick) * zoom
                if (xPos >= 0f) {
                    drawLine(
                        color = lineColor,
                        start = Offset(xPos, canvasHeight - 6f),
                        end = Offset(xPos, canvasHeight),
                        strokeWidth = 1f
                    )
                }
                minorTick += TICKS_PER_SECOND / 2
            }
        }

        // 主刻度：每 2 秒 + 时间标签。
        var majorTick = floor(startTick / RULER_TICKS).toInt() * RULER_TICKS
        if (majorTick < 0) majorTick = 0
        while (majorTick <= endTick) {
            val xPos = (majorTick - startTick) * zoom
            if (xPos >= -40f) {
                drawLine(
                    color = lineColor,
                    start = Offset(xPos, canvasHeight - 12f),
                    end = Offset(xPos, canvasHeight),
                    strokeWidth = 1.5f
                )
                val labelLayout = textMeasurer.measure(
                    text = formatTickTime(majorTick),
                    style = TextStyle(color = labelColor, fontSize = 10.sp)
                )
                drawText(
                    textLayoutResult = labelLayout,
                    topLeft = Offset(xPos + 3f, 2f)
                )
            }
            majorTick += RULER_TICKS
        }

        // 播放头标记。
        val playheadX = (playback.tick - startTick) * zoom
        if (playheadX in 0f..canvasWidth) {
            drawLine(
                color = playheadColor,
                start = Offset(playheadX, 0f),
                end = Offset(playheadX, canvasHeight),
                strokeWidth = 2.5f
            )
            drawCircle(
                color = playheadColor,
                radius = 4f,
                center = Offset(playheadX, 5f)
            )
        }
    }
}

/**
 * 中间音轨 lane：Canvas 只画可见窗口。
 * 按当前缩放/滚动算出可见 tick 范围，二分查找音符子集再逐个画，
 * 2.4 万音也只画屏幕上那几百个。横向拖动滚动，点按定位播放头；
 * 纵向滚动交给外层容器，与左侧轨道头共用同一滚动状态。
 */
@Composable
private fun LaneCanvas(
    modifier: Modifier,
    song: MidiSong,
    channels: List<ChannelInfo>,
    audibleChannels: Set<Int>,
    soundOverrides: Map<Int, Sound>,
    timeline: TimelineState,
    playback: PlaybackState,
    totalTicks: Int,
    onSeek: (Int) -> Unit
) {
    val sortedNotes = remember(song) { song.notes.sortedBy { note -> note.gameTick } }
    val channelRowIndex = remember(channels) {
        channels.mapIndexed { rowIndex, info -> info.channel to rowIndex }.toMap()
    }
    val channelInfoByChannel = remember(channels) {
        channels.associateBy { info -> info.channel }
    }

    val colorScheme = MaterialTheme.colorScheme
    val stripeColor = colorScheme.surfaceVariant.copy(alpha = 0.45f)
    val separatorColor = colorScheme.outlineVariant
    val gridMinorColor = colorScheme.outlineVariant.copy(alpha = 0.35f)
    val gridMajorColor = colorScheme.outlineVariant.copy(alpha = 0.8f)
    val playheadColor = colorScheme.error
    val soundColors = remember(colorScheme) {
        mapOf(
            Sound.HARP to colorScheme.primary,
            Sound.BASS to colorScheme.secondary,
            Sound.GUITAR to colorScheme.tertiary,
            Sound.FLUTE to colorScheme.error,
            Sound.BELL to colorScheme.inversePrimary,
            Sound.DRUMS to colorScheme.onSurfaceVariant
        )
    }

    Canvas(
        modifier = modifier
            .onSizeChanged { newSize -> timeline.laneWidthPx = newSize.width.toFloat() }
            .pointerInput(totalTicks) {
                detectHorizontalDragGestures { change, dragAmount ->
                    change.consume()
                    timeline.offsetPx = clampTimelineOffset(
                        timeline.offsetPx - dragAmount,
                        timeline.pxPerTick,
                        totalTicks,
                        timeline.laneWidthPx
                    )
                }
            }
            .pointerInput(totalTicks) {
                detectTapGestures { tapOffset ->
                    val seekTick = ((timeline.offsetPx + tapOffset.x) / timeline.pxPerTick)
                        .roundToInt()
                        .coerceIn(0, totalTicks)
                    onSeek(seekTick)
                }
            }
    ) {
        val canvasWidth = this.size.width
        val canvasHeight = this.size.height
        if (channels.isEmpty() || canvasWidth <= 0f || canvasHeight <= 0f) return@Canvas
        val rowHeightPx = canvasHeight / channels.size
        val zoom = timeline.pxPerTick
        val startTick = timeline.offsetPx / zoom
        val endTick = startTick + canvasWidth / zoom

        // 行条纹 + 分隔线。
        for (rowIndex in channels.indices) {
            val rowTop = rowIndex * rowHeightPx
            if (rowIndex % 2 == 1) {
                drawRect(
                    color = stripeColor,
                    topLeft = Offset(0f, rowTop),
                    size = Size(canvasWidth, rowHeightPx)
                )
            }
            drawLine(
                color = separatorColor,
                start = Offset(0f, rowTop + rowHeightPx),
                end = Offset(canvasWidth, rowTop + rowHeightPx),
                strokeWidth = 1f
            )
        }

        // 纵向网格：0.5 秒次格（够宽才画）、2 秒主格。
        if (zoom * (TICKS_PER_SECOND / 2) >= 18f) {
            var minorTick = floor(startTick / (TICKS_PER_SECOND / 2)).toInt() *
                (TICKS_PER_SECOND / 2)
            while (minorTick <= endTick) {
                val xPos = (minorTick - startTick) * zoom
                if (xPos >= 0f) {
                    drawLine(
                        color = gridMinorColor,
                        start = Offset(xPos, 0f),
                        end = Offset(xPos, canvasHeight),
                        strokeWidth = 1f
                    )
                }
                minorTick += TICKS_PER_SECOND / 2
            }
        }
        var majorTick = floor(startTick / RULER_TICKS).toInt() * RULER_TICKS
        if (majorTick < 0) majorTick = 0
        while (majorTick <= endTick) {
            val xPos = (majorTick - startTick) * zoom
            if (xPos >= 0f) {
                drawLine(
                    color = gridMajorColor,
                    start = Offset(xPos, 0f),
                    end = Offset(xPos, canvasHeight),
                    strokeWidth = 1.5f
                )
            }
            majorTick += RULER_TICKS
        }

        // 可见音符：二分定位起始下标，只遍历窗口内音符。
        val noteWidthPx = max(4f, zoom * 2f)
        val noteHeightPx = max(4f, rowHeightPx * 0.10f)
        var noteIndex = lowerBoundTick(sortedNotes, floor(startTick).toInt())
        while (noteIndex < sortedNotes.size) {
            val note = sortedNotes[noteIndex]
            if (note.gameTick > endTick) break
            noteIndex++
            val rowIndex = channelRowIndex[note.channel] ?: continue
            val info = channelInfoByChannel[note.channel]
            // 音高在行内映射：通道音域内高音在上、低音在下。
            val pitchFraction = if (info != null && info.maxMidi > info.minMidi) {
                ((note.midi - info.minMidi).toFloat() / (info.maxMidi - info.minMidi))
                    .coerceIn(0f, 1f)
            } else {
                0.5f
            }
            val rowTop = rowIndex * rowHeightPx
            val noteCenterY = rowTop + rowHeightPx * (0.82f - 0.64f * pitchFraction)
            val noteX = (note.gameTick - startTick) * zoom
            val effectiveSound = soundOverrides[note.channel] ?: note.sound
            val baseColor = soundColors[effectiveSound] ?: colorScheme.primary
            val noteAlpha = if (note.channel in audibleChannels) 0.95f else 0.16f
            drawRoundRect(
                color = baseColor.copy(alpha = noteAlpha),
                topLeft = Offset(noteX, noteCenterY - noteHeightPx / 2f),
                size = Size(noteWidthPx, noteHeightPx),
                cornerRadius = CornerRadius(2f, 2f)
            )
        }

        // 播放头竖线。
        val playheadX = (playback.tick - startTick) * zoom
        if (playheadX in 0f..canvasWidth) {
            drawLine(
                color = playheadColor,
                start = Offset(playheadX, 0f),
                end = Offset(playheadX, canvasHeight),
                strokeWidth = 2.5f
            )
        }
    }
}

/**
 * 左侧曲库栏（平板横屏常驻；手机放进 ModalBottomSheet 复用）：
 * 导入过的 MIDI 列表 + 最近导出记录，本地持久化。
 */
@Composable
private fun LibraryColumn(
    modifier: Modifier,
    entries: List<LibraryEntry>,
    recentExports: List<ExportRecord>,
    currentName: String?,
    onOpen: (LibraryEntry) -> Unit,
    onRemove: (LibraryEntry) -> Unit,
    onImport: () -> Unit,
    onBatchImport: () -> Unit
) {
    Column(
        modifier = modifier
            .verticalScroll(rememberScrollState())
            .padding(14.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp)
    ) {
        Text(
            text = "曲库",
            style = MaterialTheme.typography.titleMedium,
            fontWeight = FontWeight.Bold
        )
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Button(onClick = onImport, modifier = Modifier.weight(1f)) {
                Text("导入 MIDI")
            }
            OutlinedButton(onClick = onBatchImport, modifier = Modifier.weight(1f)) {
                Text("批量导入")
            }
        }
        if (entries.isEmpty()) {
            Text(
                text = "导入过的 MIDI 会存在这里，下次点开就能继续。",
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant
            )
        }
        entries.forEach { entry ->
            Card(
                colors = CardDefaults.cardColors(
                    containerColor = if (entry.displayName == currentName) {
                        MaterialTheme.colorScheme.primaryContainer
                    } else {
                        MaterialTheme.colorScheme.surfaceVariant
                    }
                ),
                modifier = Modifier.fillMaxWidth()
            ) {
                Column(
                    modifier = Modifier.padding(horizontal = 12.dp, vertical = 8.dp),
                    verticalArrangement = Arrangement.spacedBy(2.dp)
                ) {
                    Text(
                        text = entry.displayName,
                        style = MaterialTheme.typography.bodyMedium,
                        fontWeight = FontWeight.Medium,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis
                    )
                    Text(
                        text = "${entry.channelCount} 通道 · ${entry.noteCount} 音 · " +
                            formatSeconds(entry.durationSec),
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        TextButton(
                            onClick = { onOpen(entry) },
                            contentPadding = PaddingValues(horizontal = 8.dp)
                        ) { Text("打开") }
                        TextButton(
                            onClick = { onRemove(entry) },
                            contentPadding = PaddingValues(horizontal = 8.dp)
                        ) { Text("删除") }
                    }
                }
            }
        }

        HorizontalDivider()
        Text(
            text = "最近导出",
            style = MaterialTheme.typography.titleSmall,
            fontWeight = FontWeight.Bold
        )
        if (recentExports.isEmpty()) {
            Text(
                text = "还没有导出记录。",
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant
            )
        }
        recentExports.take(8).forEach { record ->
            Column {
                Text(
                    text = record.fileName,
                    style = MaterialTheme.typography.bodySmall,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis
                )
                Text(
                    text = record.kindLabel,
                    style = MaterialTheme.typography.labelSmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
            }
        }
    }
}

/**
 * 右侧导出设置面板（平板常驻右栏；手机放进 ModalBottomSheet 复用同一组件）。
 * 分组：导出格式 / 歌曲 / 摆放 / 音色 / 估算 / 生成。
 */
/**
 * 结构等距预览：命令方块塔三面明暗 + 按钮标记 + 尺寸标注。
 * 只画外壳并抽样（每轴最多约 14 格），大塔也不卡；随占地/布局/估算实时变。
 */
@Composable
private fun StructurePreview(estimate: Estimate?, layoutKind: LayoutKind, side: Int) {
    val labelColor = MaterialTheme.colorScheme.onSurfaceVariant
    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Canvas(
            modifier = Modifier
                .fillMaxWidth()
                .height(190.dp)
                .background(
                    MaterialTheme.colorScheme.surfaceVariant,
                    androidx.compose.foundation.shape.RoundedCornerShape(12.dp)
                )
        ) {
            val sizeX = estimate?.sizeX ?: side
            val sizeY = estimate?.sizeY ?: 8
            val sizeZ = estimate?.sizeZ ?: side
            // 抽样步长：每轴绘制格数封顶，避免大塔逐块绘制
            fun stepFor(n: Int): Int = maxOf(1, (n + 13) / 14)
            val stepX = stepFor(sizeX)
            val stepY = stepFor(sizeY)
            val stepZ = stepFor(sizeZ)
            val drawX = (sizeX + stepX - 1) / stepX
            val drawY = (sizeY + stepY - 1) / stepY
            val drawZ = (sizeZ + stepZ - 1) / stepZ
            // 等距投影：格宽按画布与塔尺寸自适应
            val unitW = size.width / ((drawX + drawZ) * 0.87f + 2f)
            val unitH = size.height / (drawY * 1.35f + (drawX + drawZ) * 0.5f + 2f)
            val u = minOf(unitW, unitH).coerceAtLeast(2f)
            val originX = size.width / 2f
            val groundY = size.height - u * 1.6f
            fun project(gx: Int, gy: Int, gz: Int): Offset = Offset(
                originX + (gx - gz) * u * 0.87f,
                groundY - (gx + gz) * u * 0.5f - gy * u * 1.35f
            )
            fun cube(gx: Int, gy: Int, gz: Int, top: Color, left: Color, right: Color) {
                val c = project(gx, gy, gz)
                val hw = u * 0.87f
                val hh = u * 0.5f
                val vh = u * 1.35f
                val topPath = Path().apply {
                    moveTo(c.x, c.y - vh)
                    lineTo(c.x + hw, c.y - vh + hh)
                    lineTo(c.x, c.y - vh + 2 * hh)
                    lineTo(c.x - hw, c.y - vh + hh)
                    close()
                }
                val leftPath = Path().apply {
                    moveTo(c.x - hw, c.y - vh + hh)
                    lineTo(c.x, c.y - vh + 2 * hh)
                    lineTo(c.x, c.y + 2 * hh - u * 0.35f)
                    lineTo(c.x - hw, c.y + hh - u * 0.35f)
                    close()
                }
                val rightPath = Path().apply {
                    moveTo(c.x + hw, c.y - vh + hh)
                    lineTo(c.x, c.y - vh + 2 * hh)
                    lineTo(c.x, c.y + 2 * hh - u * 0.35f)
                    lineTo(c.x + hw, c.y + hh - u * 0.35f)
                    close()
                }
                drawPath(leftPath, left)
                drawPath(rightPath, right)
                drawPath(topPath, top)
            }
            val topColor = Color(0xFFE08A3C)
            val leftColor = Color(0xFFB96A28)
            val rightColor = Color(0xFF8F4F1B)
            val topAlt = Color(0xFFC9762F)
            // 从后往前、从下往上画外壳
            for (gy in 0 until drawY) {
                for (gz in drawZ - 1 downTo 0) {
                    for (gx in 0 until drawX) {
                        val onShell = gx == 0 || gz == 0 || gx == drawX - 1 ||
                            gz == drawZ - 1 || gy == drawY - 1
                        val filled = if (layoutKind == LayoutKind.DENSE) {
                            onShell
                        } else {
                            // 螺旋只绕外圈
                            gx == 0 || gz == 0 || gx == drawX - 1 || gz == drawZ - 1
                        }
                        if (!filled) continue
                        val alt = (gx + gz + gy) % 3 == 0
                        cube(
                            gx, gy, gz,
                            if (alt) topAlt else topColor, leftColor, rightColor
                        )
                    }
                }
            }
            // 按钮标记：紧凑布局在塔底北面，螺旋在塔底上方
            val buttonPos = if (layoutKind == LayoutKind.DENSE) {
                project(0, 0, -1)
            } else {
                project(0, 1, drawZ - 1)
            }
            drawCircle(
                color = Color(0xFFF5F5F5),
                radius = (u * 0.42f).coerceAtLeast(4f),
                center = Offset(buttonPos.x, buttonPos.y - u * 0.4f)
            )
            drawCircle(
                color = Color(0xFF424242),
                radius = (u * 0.42f).coerceAtLeast(4f),
                center = Offset(buttonPos.x, buttonPos.y - u * 0.4f),
                style = Stroke(width = 2f)
            )
        }
        Text(
            text = if (estimate == null) {
                "导入 MIDI 后显示塔形预览（占地 $side×$side）"
            } else {
                val layoutName = if (layoutKind == LayoutKind.DENSE) "紧凑满铺" else "螺旋"
                "$layoutName · 尺寸 ${estimate.sizeX}×${estimate.sizeY}×${estimate.sizeZ}" +
                    " · ${estimate.blocks} 个命令方块 · 白点为按钮位置"
            },
            style = MaterialTheme.typography.bodySmall,
            color = labelColor
        )
    }
}

@Composable
private fun ExportPanel(
    modifier: Modifier,
    songPresent: Boolean,
    estimate: Estimate?,
    title: String,
    onTitleChange: (String) -> Unit,
    structureName: String,
    onStructureNameChange: (String) -> Unit,
    layoutKind: LayoutKind,
    onLayoutChange: (LayoutKind) -> Unit,
    side: Int,
    sideManual: Boolean,
    onSideChange: (Int) -> Unit,
    onSideAuto: () -> Unit,
    exportFormat: ExportKind,
    onFormatChange: (ExportKind) -> Unit,
    transpose: Int,
    onTransposeChange: (Int) -> Unit,
    speed: Float,
    onSpeedChange: (Float) -> Unit,
    soundPackLabel: String,
    onImportSoundPack: () -> Unit,
    onUseBuiltinPack: () -> Unit,
    exporting: Boolean,
    onExportSelected: () -> Unit
) {
    Column(
        modifier = modifier
            .verticalScroll(rememberScrollState())
            .padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(14.dp)
    ) {
        Text(
            text = "导出设置",
            style = MaterialTheme.typography.titleMedium,
            fontWeight = FontWeight.Bold
        )

        // ---- 导出格式 ----
        PanelSectionLabel("导出格式")
        var formatExpanded by remember { mutableStateOf(false) }
        ExposedDropdownMenuBox(
            expanded = formatExpanded,
            onExpandedChange = { newExpanded -> formatExpanded = newExpanded }
        ) {
            OutlinedButton(
                onClick = { formatExpanded = true },
                modifier = Modifier.menuAnchor().fillMaxWidth()
            ) {
                Text(
                    text = exportFormat.label,
                    modifier = Modifier.weight(1f),
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis
                )
                ExposedDropdownMenuDefaults.TrailingIcon(expanded = formatExpanded)
            }
            ExposedDropdownMenu(
                expanded = formatExpanded,
                onDismissRequest = { formatExpanded = false }
            ) {
                ExportKind.values().forEach { candidate ->
                    DropdownMenuItem(
                        text = { Text(candidate.label) },
                        onClick = {
                            formatExpanded = false
                            onFormatChange(candidate)
                        }
                    )
                }
            }
        }
        Text(
            text = when (exportFormat) {
                ExportKind.MCWORLD ->
                    "国际版基岩存档：塔预生成在出生点旁，进游戏按按钮即播。"
                ExportKind.FLAT_WORLD ->
                    "网易版平坦地图：导入后用结构方块加载结构名。"
                ExportKind.STRUCTURE ->
                    "结构文件：放进存档后用结构方块按结构名加载。"
                ExportKind.INJECT_SAVE ->
                    "选一个解密存档 zip，导出注入结构后的新副本，原存档不动。"
            },
            style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant
        )

        // ---- 歌曲 ----
        PanelSectionLabel("歌曲")
        OutlinedTextField(
            value = title,
            onValueChange = onTitleChange,
            label = { Text("歌名") },
            singleLine = true,
            modifier = Modifier.fillMaxWidth()
        )
        OutlinedTextField(
            value = structureName,
            onValueChange = onStructureNameChange,
            label = { Text("结构名") },
            singleLine = true,
            modifier = Modifier.fillMaxWidth()
        )
        Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(
                text = "移调 ${if (transpose > 0) "+" else ""}$transpose 半音",
                style = MaterialTheme.typography.labelLarge,
                color = MaterialTheme.colorScheme.onSurfaceVariant
            )
            Slider(
                value = transpose.toFloat(),
                onValueChange = { newValue ->
                    onTransposeChange(newValue.roundToInt().coerceIn(-12, 12))
                },
                valueRange = -12f..12f,
                steps = 23,
                modifier = Modifier.fillMaxWidth()
            )
        }
        Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(
                text = "变速 ${String.format(Locale.US, "%.2f", speed)}×",
                style = MaterialTheme.typography.labelLarge,
                color = MaterialTheme.colorScheme.onSurfaceVariant
            )
            Slider(
                value = speed,
                onValueChange = { newValue ->
                    onSpeedChange((newValue * 20).roundToInt() / 20f)
                },
                valueRange = 0.5f..2f,
                modifier = Modifier.fillMaxWidth()
            )
        }

        // ---- 摆放 ----
        PanelSectionLabel("摆放")
        SingleChoiceSegmentedButtonRow(modifier = Modifier.fillMaxWidth()) {
            SegmentedButton(
                selected = layoutKind == LayoutKind.DENSE,
                onClick = { onLayoutChange(LayoutKind.DENSE) },
                shape = SegmentedButtonDefaults.itemShape(index = 0, count = 2)
            ) { Text("紧凑满铺") }
            SegmentedButton(
                selected = layoutKind == LayoutKind.SPIRAL,
                onClick = { onLayoutChange(LayoutKind.SPIRAL) },
                shape = SegmentedButtonDefaults.itemShape(index = 1, count = 2)
            ) { Text("螺旋") }
        }
        Text(
            text = if (layoutKind == LayoutKind.DENSE) {
                "每层填满、层末升格反向，占地小、塔更矮。"
            } else {
                "螺旋上升塔，占地更大、外观好看，适合短歌。"
            },
            style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant
        )
        Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                Text(
                    text = "占地边长 $side×$side" + if (sideManual) "（手动）" else "（自动）",
                    style = MaterialTheme.typography.labelLarge,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.weight(1f)
                )
                if (sideManual) {
                    TextButton(
                        onClick = onSideAuto,
                        contentPadding = PaddingValues(horizontal = 8.dp)
                    ) { Text("恢复自动") }
                }
            }
            Slider(
                value = side.toFloat(),
                onValueChange = { newValue ->
                    val evenSide = ((newValue / 2f).roundToInt() * 2).coerceIn(8, 32)
                    onSideChange(evenSide)
                },
                valueRange = 8f..32f,
                steps = 11,
                modifier = Modifier.fillMaxWidth()
            )
        }

        // ---- 结构预览 ----
        PanelSectionLabel("结构预览")
        StructurePreview(estimate = estimate, layoutKind = layoutKind, side = side)

        // ---- 音色 ----
        PanelSectionLabel("试听音色")
        Text(
            text = "当前：$soundPackLabel",
            style = MaterialTheme.typography.bodyMedium
        )
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            OutlinedButton(onClick = onImportSoundPack, modifier = Modifier.weight(1f)) {
                Text("导入音色包")
            }
            OutlinedButton(onClick = onUseBuiltinPack, modifier = Modifier.weight(1f)) {
                Text("切回内置")
            }
        }
        Text(
            text = "音色包：zip 或多个 ogg/wav，文件名 harp/bass/guitar/bell/" +
                "flute/bd/snare/hat 自动对应乐器。内置为 CC0 采样。",
            style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant
        )

        // ---- 估算 + 生成 ----
        Card(
            colors = CardDefaults.cardColors(
                containerColor = MaterialTheme.colorScheme.surfaceVariant
            ),
            modifier = Modifier.fillMaxWidth()
        ) {
            Column(
                modifier = Modifier.padding(12.dp),
                verticalArrangement = Arrangement.spacedBy(4.dp)
            ) {
                Text(
                    text = "实时估算",
                    style = MaterialTheme.typography.labelLarge,
                    fontWeight = FontWeight.Bold
                )
                if (estimate == null) {
                    Text(
                        text = if (songPresent) "估算不可用" else "导入 MIDI 后显示方块数与尺寸",
                        style = MaterialTheme.typography.bodyMedium,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                } else {
                    Text(
                        text = "命令方块约 ${estimate.blocks} 个 · 事件 ${estimate.events} 个",
                        style = MaterialTheme.typography.bodyMedium
                    )
                    Text(
                        text = "尺寸 ${estimate.sizeX}×${estimate.sizeY}×${estimate.sizeZ}" +
                            "（塔高 ${estimate.sizeY} 格）",
                        style = MaterialTheme.typography.bodyMedium
                    )
                }
            }
        }

        Button(
            onClick = onExportSelected,
            enabled = songPresent && !exporting,
            modifier = Modifier.fillMaxWidth()
        ) { Text("生成并导出") }
        Text(
            text = "静音/独奏、音色覆盖、轨道音量、移调、变速对试听和导出都生效；" +
                "重复叠音自动合并。",
            style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant
        )
    }
}

@Composable
private fun PanelSectionLabel(text: String) {
    Text(
        text = text,
        style = MaterialTheme.typography.labelLarge,
        fontWeight = FontWeight.Bold,
        color = MaterialTheme.colorScheme.primary
    )
}

// ---------------------------------------------------------------------------
// 纯函数工具
// ---------------------------------------------------------------------------

/**
 * 按静音/独奏/音色覆盖生成试听事件：过滤有效静音通道，换音色并按新基准重算
 * pitch = 2^((midi - base) / 12)；鼓组保持原 pitch。
 */
private fun buildPreviewEvents(
    song: MidiSong?,
    effectiveMuted: Set<Int>,
    soundOverrides: Map<Int, Sound>,
    channelVolumes: Map<Int, Double> = emptyMap(),
    transpose: Int = 0,
    speed: Double = 1.0
): List<NoteEvent> {
    val current = song ?: return emptyList()
    return MusicExporter.effectiveNotes(
        current,
        ExportOptions(
            title = "preview",
            structureName = DEFAULT_STRUCTURE_NAME,
            layout = LayoutKind.DENSE,
            side = 16,
            mutedChannels = effectiveMuted,
            soundOverrides = soundOverrides,
            transpose = transpose,
            speed = speed,
            channelVolumes = channelVolumes
        )
    )
}

/** 二分查找：第一个 gameTick >= targetTick 的下标（notes 已按 gameTick 排序）。 */
private fun lowerBoundTick(notes: List<NoteEvent>, targetTick: Int): Int {
    var low = 0
    var high = notes.size
    while (low < high) {
        val mid = (low + high) ushr 1
        if (notes[mid].gameTick < targetTick) {
            low = mid + 1
        } else {
            high = mid
        }
    }
    return low
}

private fun clampTimelineOffset(
    offsetPx: Float,
    pxPerTick: Float,
    totalTicks: Int,
    laneWidthPx: Float
): Float {
    val maxOffset = max(0f, totalTicks * pxPerTick - laneWidthPx + 120f)
    return offsetPx.coerceIn(0f, maxOffset)
}

private fun formatSeconds(seconds: Double): String {
    val totalSeconds = seconds.roundToInt().coerceAtLeast(0)
    return String.format(Locale.US, "%d:%02d", totalSeconds / 60, totalSeconds % 60)
}

private fun formatTickTime(tick: Int): String =
    formatSeconds(tick.coerceAtLeast(0).toDouble() / TICKS_PER_SECOND)

private fun sanitizeFileName(rawName: String, fallback: String): String {
    val cleaned = rawName.trim().replace(Regex("[\\\\/:*?\"<>|]"), "_")
    return cleaned.ifBlank { fallback }
}

/** GM program（0 基）所属乐器家族名，仅用于轨道头展示。 */
private fun gmFamilyName(program: Int): String {
    val families = listOf(
        "钢琴", "半音打击", "风琴", "吉他", "贝斯", "弦乐", "合奏", "铜管",
        "簧管", "木管", "合成主音", "合成垫", "合成效果", "民族乐器", "打击乐", "音效"
    )
    return families.getOrElse(program / 8) { "乐器" }
}

private fun queryDisplayName(context: android.content.Context, uri: Uri): String {
    var displayName: String? = null
    try {
        context.contentResolver.query(
            uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null
        )?.use { cursor ->
            if (cursor.moveToFirst()) {
                val nameIndex = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                if (nameIndex >= 0) displayName = cursor.getString(nameIndex)
            }
        }
    } catch (_: Exception) {
        // 查询失败时退回 Uri 末段。
    }
    return displayName?.takeIf { name -> name.isNotBlank() }
        ?: uri.lastPathSegment?.substringAfterLast('/')
        ?: "未命名.mid"
}
