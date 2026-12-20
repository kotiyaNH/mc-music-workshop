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
import ci.kz.kotiya.mcmusic.engine.ChannelInfo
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
import kotlin.math.pow
import kotlin.math.roundToInt
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/** 每行轨道高度：左侧轨道头与中间 lane 共用，保证纵向严格对齐。 */
private val TRACK_ROW_HEIGHT = 72.dp

/** 游戏刻：20 tick = 1 秒（引擎 NoteEvent.gameTick 的约定）。 */
private const val TICKS_PER_SECOND = 20

/** 小节标尺间隔：每 2 秒一格。 */
private const val RULER_TICKS = 2 * TICKS_PER_SECOND

private const val DEFAULT_STRUCTURE_NAME = "mystructure:音乐"

/** 自动占地边长候选（偶数），选使塔高 <= 20 的最小者。 */
private val AUTO_SIDE_CANDIDATES = listOf(8, 12, 16, 20, 24, 32)

private enum class ExportKind { FLAT_WORLD, STRUCTURE, INJECT_SAVE }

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
    val isCompact = configuration.screenWidthDp < 600

    // ---- 歌曲与解析状态 ----
    var song by remember { mutableStateOf<MidiSong?>(null) }
    var status by remember { mutableStateOf("尚未导入 MIDI 文件") }
    var isParsing by remember { mutableStateOf(false) }

    // ---- 轨道编辑状态 ----
    var mutedChannels by remember { mutableStateOf<Set<Int>>(emptySet()) }
    var soloChannels by remember { mutableStateOf<Set<Int>>(emptySet()) }
    var soundOverrides by remember { mutableStateOf<Map<Int, Sound>>(emptyMap()) }

    // ---- 导出设置 ----
    var title by remember { mutableStateOf("") }
    var structureName by remember { mutableStateOf(DEFAULT_STRUCTURE_NAME) }
    var layoutKind by remember { mutableStateOf(LayoutKind.DENSE) }
    var side by remember { mutableIntStateOf(16) }
    var sideManual by remember { mutableStateOf(false) }

    // ---- 导出执行状态 ----
    var exportingLabel by remember { mutableStateOf<String?>(null) }
    var exportProgress by remember { mutableFloatStateOf(0f) }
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
    val totalTicks = remember(song) {
        val current = song ?: return@remember 1
        val byDuration = (current.durationSec * TICKS_PER_SECOND).roundToInt()
        val byNotes = current.notes.maxOfOrNull { it.gameTick } ?: 0
        max(1, max(byDuration, byNotes))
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
    val previewEvents = remember(song, effectiveMuted, soundOverrides) {
        buildPreviewEvents(song, effectiveMuted, soundOverrides)
    }
    val estimate = remember(song, layoutKind, side, effectiveMuted, soundOverrides) {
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
                    soundOverrides = soundOverrides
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
            status = "没有可试听的音符（可能全部通道被静音）"
            playback.playing = false
            return
        }
        val startTick = if (fromTick >= totalTicks) 0 else fromTick.coerceAtLeast(0)
        playback.tick = startTick
        playback.playing = true
        player.play(
            events,
            startTick,
            { tickNow -> playback.tick = tickNow },
            { playback.playing = false }
        )
    }

    fun startPlayback(fromTick: Int = playback.tick) = startPlaybackWith(previewEvents, fromTick)

    fun stopPlayback() {
        player.stop()
        playback.playing = false
    }

    /** 播放中改静音/独奏/音色时，用新过滤结果从当前 tick 无缝重启试听。 */
    fun restartIfPlaying(newMuted: Set<Int>, newSolo: Set<Int>, newOverrides: Map<Int, Sound>) {
        if (!playback.playing) return
        val newEffectiveMuted = channels
            .filter { info ->
                info.channel in newMuted ||
                    (newSolo.isNotEmpty() && info.channel !in newSolo)
            }
            .map { it.channel }
            .toSet()
        startPlaybackWith(
            buildPreviewEvents(song, newEffectiveMuted, newOverrides),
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
    suspend fun loadFromUri(uri: Uri) {
        if (isParsing) return
        isParsing = true
        stopPlayback()
        try {
            val displayName = queryDisplayName(context, uri)
            status = "正在解析 $displayName …"
            val bytes = withContext(Dispatchers.IO) {
                context.contentResolver.openInputStream(uri)?.use { stream -> stream.readBytes() }
                    ?: throw IllegalStateException("无法打开所选文件")
            }
            // 解析放后台线程，2.4 万音也不卡界面。
            val parsed = withContext(Dispatchers.Default) {
                MidiEngine.parse(bytes, displayName)
            }
            song = parsed
            mutedChannels = emptySet()
            soloChannels = emptySet()
            soundOverrides = emptyMap()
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

    // 外部打开的文件：解析完再消费，避免 effect 取消把解析协程带走。
    LaunchedEffect(externalUri) {
        val uri = externalUri ?: return@LaunchedEffect
        loadFromUri(uri)
        onExternalConsumed()
    }

    // ---- 导出 ----
    fun buildExportOptions(): ExportOptions = ExportOptions(
        title = title.ifBlank {
            song?.fileName?.substringBeforeLast('.', song?.fileName ?: "音乐") ?: "音乐"
        },
        structureName = structureName.ifBlank { DEFAULT_STRUCTURE_NAME },
        layout = layoutKind,
        side = side,
        mutedChannels = effectiveMuted,
        soundOverrides = soundOverrides
    )

    fun executeExport(kind: ExportKind, destinationUri: Uri) {
        val currentSong = song
        if (currentSong == null) {
            status = "请先导入 MIDI 文件"
            return
        }
        if (exportingLabel != null) return
        val options = buildExportOptions()
        val sourceUri = injectSourceUri
        exportingLabel = when (kind) {
            ExportKind.FLAT_WORLD -> "正在生成平坦地图…"
            ExportKind.STRUCTURE -> "正在生成结构文件…"
            ExportKind.INJECT_SAVE -> "正在注入存档副本…"
        }
        exportProgress = 0f
        scope.launch {
            try {
                val outputBytes = withContext(Dispatchers.Default) {
                    val progress: (Float) -> Unit = { fraction ->
                        exportProgress = fraction.coerceIn(0f, 1f)
                    }
                    when (kind) {
                        ExportKind.FLAT_WORLD -> {
                            val template = context.assets.open("level.dat")
                                .use { stream -> stream.readBytes() }
                            MusicExporter.buildFlatWorldZip(
                                currentSong, options, template, progress
                            )
                        }
                        ExportKind.STRUCTURE ->
                            MusicExporter.buildStructure(currentSong, options, progress)
                        ExportKind.INJECT_SAVE -> {
                            val source = sourceUri
                                ?: throw IllegalStateException("尚未选择要注入的存档 zip")
                            val saveBytes = context.contentResolver.openInputStream(source)
                                ?.use { stream -> stream.readBytes() }
                                ?: throw IllegalStateException("无法打开所选存档 zip")
                            MusicExporter.injectIntoSaveZip(
                                saveBytes, currentSong, options, progress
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
                status = when (kind) {
                    ExportKind.FLAT_WORLD -> "平坦地图 zip 已导出"
                    ExportKind.STRUCTURE -> ".mcstructure 已导出"
                    ExportKind.INJECT_SAVE -> "注入后的存档副本已导出（原存档未改动）"
                }
            } catch (error: Exception) {
                status = "导出失败：${error.message ?: error.javaClass.simpleName}"
            } finally {
                exportingLabel = null
            }
        }
    }

    // ---- 文件选择器（全部原生 ActivityResult 契约）----
    val importLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.OpenDocument()
    ) { uri ->
        if (uri != null) scope.launch { loadFromUri(uri) }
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
            zipCreateLauncher.launch(sanitizeFileName(title, "音乐") + "-注入副本.zip")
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
            exporting = exportingLabel != null,
            onExportFlatWorld = {
                pendingExportKind = ExportKind.FLAT_WORLD
                showExportSheet = false
                zipCreateLauncher.launch(sanitizeFileName(title, "音乐") + "-平坦地图.zip")
            },
            onExportStructure = {
                showExportSheet = false
                structureCreateLauncher.launch(sanitizeFileName(title, "音乐") + ".mcstructure")
            },
            onExportInjectSave = {
                showExportSheet = false
                pickSaveLauncher.launch(arrayOf("*/*"))
            }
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

            // 手机竖屏：右栏收起，底部按钮打开导出抽屉，不与 lane 重叠。
            if (!isWide) {
                Button(
                    onClick = { showExportSheet = true },
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 12.dp, vertical = 8.dp)
                ) {
                    Text("导出设置")
                }
            }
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
                        text = "${(exportProgress * 100).roundToInt()}%",
                        style = MaterialTheme.typography.bodyMedium
                    )
                }
            },
            confirmButton = {}
        )
    }

    if (showHelp) {
        AlertDialog(
            onDismissRequest = { showHelp = false },
            title = { Text("使用说明") },
            text = {
                Text(
                    "1. 点「导入」选择 .mid/.midi 文件（也可以从文件管理器用本应用打开）。\n" +
                        "2. 左侧每行是一个 MIDI 通道：可换音符盒音色，M 静音、S 独奏；" +
                        "试听和导出都按当前设置。\n" +
                        "3. 中间是音轨图：横向拖动滚动，点按定位播放头，顶部 −/＋ 缩放。\n" +
                        "4. 导出三选一：平坦地图 zip 可直接导入游戏；" +
                        ".mcstructure 用结构方块加载（默认名 mystructure:音乐）；" +
                        "注入存档是选一个解密存档 zip，导出注入后的新副本，原存档不动。\n" +
                        "5. 摆放：紧凑满铺占地小、塔更矮；螺旋占地大但好看。" +
                        "边长默认自动选塔高不超过 20 的最小值，也可手动调。"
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
                    "把 MIDI 转成网易版《我的世界》命令方块音乐：旧语法 execute + playsound " +
                        "连锁命令方块链，音色映射到音符盒（竖琴/贝斯/吉他/长笛/铃铛/鼓组）。" +
                        "全部在本机离线完成。"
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
 * 右侧导出设置面板（平板常驻右栏；手机放进 ModalBottomSheet 复用同一组件）。
 */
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
    exporting: Boolean,
    onExportFlatWorld: () -> Unit,
    onExportStructure: () -> Unit,
    onExportInjectSave: () -> Unit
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

        Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
            Text(
                text = "摆放方式",
                style = MaterialTheme.typography.labelLarge,
                color = MaterialTheme.colorScheme.onSurfaceVariant
            )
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
        }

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
            Row(modifier = Modifier.fillMaxWidth()) {
                Text(
                    text = "8",
                    style = MaterialTheme.typography.labelSmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
                Spacer(modifier = Modifier.weight(1f))
                Text(
                    text = "32",
                    style = MaterialTheme.typography.labelSmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
            }
        }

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

        val exportEnabled = songPresent && !exporting
        Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Button(
                onClick = onExportFlatWorld,
                enabled = exportEnabled,
                modifier = Modifier.fillMaxWidth()
            ) { Text("导出平坦地图 zip") }
            OutlinedButton(
                onClick = onExportStructure,
                enabled = exportEnabled,
                modifier = Modifier.fillMaxWidth()
            ) { Text("导出 .mcstructure") }
            OutlinedButton(
                onClick = onExportInjectSave,
                enabled = exportEnabled,
                modifier = Modifier.fillMaxWidth()
            ) { Text("注入解密存档副本…") }
            Text(
                text = "平坦地图 zip 可直接导入游戏；.mcstructure 用结构方块按结构名加载；" +
                    "注入存档会先让你选解密存档 zip，再导出注入后的新副本，原存档不改动。" +
                    "静音/独奏与音色覆盖对三种导出都生效。",
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant
            )
        }
    }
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
    soundOverrides: Map<Int, Sound>
): List<NoteEvent> {
    val current = song ?: return emptyList()
    return current.notes
        .filter { note -> note.channel !in effectiveMuted }
        .map { note ->
            val newSound = soundOverrides[note.channel] ?: note.sound
            if (newSound == note.sound) {
                note
            } else {
                val newPitch = if (newSound == Sound.DRUMS) {
                    note.pitch
                } else {
                    2.0.pow((note.midi - newSound.base) / 12.0)
                }
                note.copy(sound = newSound, pitch = newPitch)
            }
        }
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
