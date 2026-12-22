@file:OptIn(ExperimentalMaterial3Api::class)

package ci.kz.kotiya.mcmusic

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.OpenableColumns
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.statusBars
import androidx.compose.foundation.layout.systemBars
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.ButtonDefaults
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
import androidx.compose.material3.MenuDefaults
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
import androidx.compose.material3.Shapes
import androidx.compose.material3.Slider
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.VerticalDivider
import androidx.compose.material3.darkColorScheme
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
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.draw.shadow
import androidx.compose.foundation.gestures.detectDragGestures
import androidx.compose.foundation.gestures.detectDragGesturesAfterLongPress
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
import androidx.core.view.ViewCompat
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import ci.kz.kotiya.mcmusic.engine.ChannelInfo
import ci.kz.kotiya.mcmusic.engine.CommandStyle
import ci.kz.kotiya.mcmusic.engine.CommandSyntax
import ci.kz.kotiya.mcmusic.engine.PcmSample
import ci.kz.kotiya.mcmusic.engine.SampleBank
import ci.kz.kotiya.mcmusic.engine.Estimate
import ci.kz.kotiya.mcmusic.engine.ExportOptions
import ci.kz.kotiya.mcmusic.engine.HIDDEN_BLOCK_PRESETS
import ci.kz.kotiya.mcmusic.engine.InventoryPreset
import ci.kz.kotiya.mcmusic.engine.LayoutKind
import ci.kz.kotiya.mcmusic.engine.MidiEngine
import ci.kz.kotiya.mcmusic.engine.MidiSong
import ci.kz.kotiya.mcmusic.engine.MusicExporter
import ci.kz.kotiya.mcmusic.engine.NoteEvent
import ci.kz.kotiya.mcmusic.engine.NotePlayer
import ci.kz.kotiya.mcmusic.engine.Sound
import java.io.File
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import java.util.Locale
import kotlin.math.floor
import kotlin.math.max
import kotlin.math.roundToInt
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/** 每行轨道高度：左侧轨道头与中间 lane 共用，保证纵向严格对齐。 */
private val TRACK_ROW_HEIGHT = 108.dp

/** 游戏刻：20 tick = 1 秒（引擎 NoteEvent.gameTick 的约定）。 */
private const val TICKS_PER_SECOND = 20

/** 小节标尺间隔：每 2 秒一格。 */
private const val RULER_TICKS = 2 * TICKS_PER_SECOND

private const val DEFAULT_STRUCTURE_NAME = "mystructure:音乐"

/** MIDI 文件大小上限：正常 MIDI 在几 MB 内，超限多半选错文件。 */
private const val MAX_MIDI_BYTES = 64L * 1024 * 1024

/** 音色包单文件上限。 */
private const val MAX_SOUND_PACK_BYTES = 64L * 1024 * 1024

/** 自动占地边长候选（偶数），选使塔高 <= 20 的最小者。 */
private val AUTO_SIDE_CANDIDATES = listOf(8, 12, 16, 20, 24, 32)

private enum class ExportKind(val label: String) {
    MCWORLD("国际版 .mcworld（塔预生成）"),
    FLAT_WORLD("网易版平坦地图 zip"),
    STRUCTURE(".mcstructure 结构文件"),
    INJECT_SAVE("注入解密存档副本"),
}

/** 主题模式：跟随系统默认，可手动切浅/深，持久化。 */
private enum class ThemeMode(val label: String) {
    SYSTEM("跟随系统"),
    LIGHT("浅色"),
    DARK("深色"),
}

/** 自研文件对话框确认后要执行的动作。 */
private enum class FileAction {
    IMPORT_MIDI,
    SOUND_PACK,
    PICK_INJECT_SAVE,
    SAVE_EXPORT,
}

private data class ActiveFileDialog(
    val request: WinDialogRequest,
    val action: FileAction,
)

/** 菜单栏模型：每项都是真功能，checked 显示对勾，enabled 控制灰显。 */
private data class WinMenuItem(
    val label: String,
    val enabled: Boolean = true,
    val checked: Boolean = false,
    val onClick: () -> Unit = {},
)

private data class WinMenu(val label: String, val items: List<WinMenuItem>)

/**
 * 播放位置状态单独成对象：只有真正读取它的组件（lane 绘制、标尺、时间文本、
 * 播放按钮、状态栏小标签）才会随 tick 变化失效，不带整屏重组。
 */
private class PlaybackState {
    var tick by mutableIntStateOf(0)
    var playing by mutableStateOf(false)
}

/** 时间轴横向滚动/缩放状态，同样隔离：拖动时只重绘 lane 与标尺。 */
private class TimelineState {
    var offsetPx by mutableFloatStateOf(0f)
    var pxPerTick by mutableFloatStateOf(2f)
    var laneWidthPx: Float = 0f
}

class MainActivity : ComponentActivity() {

    /** 外部打开（VIEW/SEND）带进来的文件 Uri，交给 Compose 层消费。 */
    private val externalUriState = mutableStateOf<Uri?>(null)

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        handleIncomingIntent(intent)
        // targetSdk 37 在 Android 15+ 强制 edge-to-edge，statusBarColor 已失效：
        // 明确关掉 decorFits，界面自己用 WindowInsets 避让状态栏/导航栏，
        // 标题栏与状态栏同色、图标明暗跟随主题（McMusicTheme 里设置）。
        WindowCompat.setDecorFitsSystemWindows(window, false)
        // 默认强制全屏：隐藏状态栏，边缘滑动临时唤出
        WindowCompat.getInsetsController(window, window.decorView).apply {
            hide(WindowInsetsCompat.Type.statusBars())
            systemBarsBehavior =
                WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
        }
        setContent {
            var themeMode by remember {
                mutableStateOf(loadThemeMode(this@MainActivity))
            }
            McMusicTheme(themeMode) {
                McMusicApp(
                    externalUri = externalUriState.value,
                    onExternalConsumed = { externalUriState.value = null },
                    themeMode = themeMode,
                    onThemeModeChange = { newMode ->
                        themeMode = newMode
                        saveThemeMode(this@MainActivity, newMode)
                    },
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

private fun loadThemeMode(context: Context): ThemeMode {
    val raw = context.getSharedPreferences("mc_music_workshop", Context.MODE_PRIVATE)
        .getString("theme_mode", ThemeMode.SYSTEM.name)
    return ThemeMode.values().firstOrNull { it.name == raw } ?: ThemeMode.SYSTEM
}

private fun saveThemeMode(context: Context, mode: ThemeMode) {
    context.getSharedPreferences("mc_music_workshop", Context.MODE_PRIVATE)
        .edit().putString("theme_mode", mode.name).apply()
}

@Composable
private fun McMusicTheme(themeMode: ThemeMode, content: @Composable () -> Unit) {
    val systemDark = isSystemInDarkTheme()
    val dark = when (themeMode) {
        ThemeMode.SYSTEM -> systemDark
        ThemeMode.LIGHT -> false
        ThemeMode.DARK -> true
    }
    val context = LocalContext.current
    // 地图画页面语言：浅色纯白 / 深色纯黑底，绿色主色 #1B7A43 系，
    // 大圆角卡片；深浅跟随系统（或手动主题），不再用动态取色。
    val colorScheme = if (dark) {
        darkColorScheme(
            primary = Color(0xFF3FA968),
            onPrimary = Color(0xFF04150B),
            primaryContainer = Color(0xFF123D24),
            onPrimaryContainer = Color(0xFFB9E6C9),
            secondary = Color(0xFF9CC5A8),
            onSecondary = Color(0xFF0B2417),
            secondaryContainer = Color(0xFF1E3327),
            onSecondaryContainer = Color(0xFFCDEBD8),
            background = Color(0xFF000000),
            onBackground = Color(0xFFF2F2F2),
            surface = Color(0xFF000000),
            onSurface = Color(0xFFF2F2F2),
            surfaceVariant = Color(0xFF222222),
            onSurfaceVariant = Color(0xFFB8BDB9),
            surfaceContainerLowest = Color(0xFF000000),
            surfaceContainerLow = Color(0xFF141614),
            surfaceContainer = Color(0xFF1A1C1A),
            surfaceContainerHigh = Color(0xFF222422),
            surfaceContainerHighest = Color(0xFF2A2C2A),
            outline = Color(0xFF4A4F4B),
            outlineVariant = Color(0xFF333633),
        )
    } else {
        lightColorScheme(
            primary = Color(0xFF1B7A43),
            onPrimary = Color(0xFFFFFFFF),
            primaryContainer = Color(0xFFD9EFE1),
            onPrimaryContainer = Color(0xFF0B3D21),
            secondary = Color(0xFF4A6B57),
            onSecondary = Color(0xFFFFFFFF),
            secondaryContainer = Color(0xFFDCE9DF),
            onSecondaryContainer = Color(0xFF173826),
            background = Color(0xFFFFFFFF),
            onBackground = Color(0xFF141714),
            surface = Color(0xFFFFFFFF),
            onSurface = Color(0xFF141714),
            surfaceVariant = Color(0xFFE9ECEA),
            onSurfaceVariant = Color(0xFF5A615C),
            surfaceContainerLowest = Color(0xFFFFFFFF),
            surfaceContainerLow = Color(0xFFF2F4F3),
            surfaceContainer = Color(0xFFECEFED),
            surfaceContainerHigh = Color(0xFFE4E8E5),
            surfaceContainerHighest = Color(0xFFDDE2DF),
            outline = Color(0xFFB9C0BB),
            outlineVariant = Color(0xFFD8DDD9),
        )
    }
    val activity = context as? ComponentActivity
    val barColor = colorScheme.surface
    SideEffect {
        val window = activity?.window ?: return@SideEffect
        @Suppress("DEPRECATION")
        window.statusBarColor = barColor.toArgb()
        @Suppress("DEPRECATION")
        window.navigationBarColor = barColor.toArgb()
        val controller = WindowCompat.getInsetsController(window, window.decorView)
        controller.isAppearanceLightStatusBars = !dark
        controller.isAppearanceLightNavigationBars = !dark
    }
    MaterialTheme(
        colorScheme = colorScheme,
        shapes = Shapes(
            extraSmall = RoundedCornerShape(10.dp),
            small = RoundedCornerShape(14.dp),
            medium = RoundedCornerShape(18.dp),
            large = RoundedCornerShape(24.dp),
            extraLarge = RoundedCornerShape(28.dp),
        ),
        content = content,
    )
}

@Composable
private fun McMusicApp(
    externalUri: Uri?,
    onExternalConsumed: () -> Unit,
    themeMode: ThemeMode,
    onThemeModeChange: (ThemeMode) -> Unit,
) {
    val context = LocalContext.current
    val activity = context as? ComponentActivity
    val scope = rememberCoroutineScope()
    val configuration = LocalConfiguration.current
    val isWide = configuration.screenWidthDp >= 840
    val isVeryWide = configuration.screenWidthDp >= 1100
    val isCompact = configuration.screenWidthDp < 600
    // 平板/分屏自适应：栏宽随窗口宽度缩放，绝不把中间音轨区挤没。
    // OPPO Pad Mini 横屏约 1280dp：旧固定 264+344+轨道头 292 只给 lane
    // 留约 340dp；840dp 刚进双栏时 lane 更是只剩约 170dp。
    val libraryPaneWidth = when {
        configuration.screenWidthDp >= 1400 -> 264.dp
        configuration.screenWidthDp >= 1200 -> 240.dp
        else -> 216.dp
    }
    val exportPaneWidth = when {
        configuration.screenWidthDp >= 1400 -> 344.dp
        configuration.screenWidthDp >= 1100 -> 308.dp
        else -> 288.dp
    }
    var showLibraryPane by rememberSaveable { mutableStateOf(true) }
    var showExportPane by rememberSaveable { mutableStateOf(true) }
    // 预览轨道 Windows 窗口状态：关闭/最小化只隐藏，播放与滚动状态不销毁
    var trackWindowVisible by rememberSaveable { mutableStateOf(true) }
    var trackWindowMaximized by rememberSaveable { mutableStateOf(false) }
    var trackWindowOffsetX by rememberSaveable { mutableFloatStateOf(0f) }
    var trackWindowOffsetY by rememberSaveable { mutableFloatStateOf(0f) }
    var trackWindowWidthFrac by rememberSaveable { mutableFloatStateOf(0.88f) }
    var trackWindowHeightFrac by rememberSaveable { mutableFloatStateOf(0.85f) }
    var trackWindowDragging by remember { mutableStateOf(false) }
    val centerPaneWidthDp = configuration.screenWidthDp - 20 -
        (if (isVeryWide && showLibraryPane && !trackWindowMaximized) {
            libraryPaneWidth.value.toInt() + 10
        } else 0) -
        (if (isWide && showExportPane && !trackWindowMaximized) {
            exportPaneWidth.value.toInt() + 10
        } else 0)
    // 轨道头占中间栏约 38%，夹在 176..292dp；窄时自动进入紧凑文案。
    val trackHeadWidth = (centerPaneWidthDp * 0.38f).dp
        .coerceIn(176.dp, 292.dp)
    val trackHeadCompact = trackHeadWidth < 240.dp
    // 矮窗（横屏/分屏）：轨道行高压缩，标题/工具栏同步收紧。
    val compactHeight = configuration.screenHeightDp < 640
    val trackRowHeight = when {
        configuration.screenHeightDp < 480 -> 92.dp
        compactHeight -> 100.dp
        else -> TRACK_ROW_HEIGHT
    }

    // ---- 歌曲与解析状态 ----
    var song by remember { mutableStateOf<MidiSong?>(null) }
    /** 当前曲目在曲库中的 id（会话恢复用）。 */
    var currentLibraryId by remember { mutableStateOf<String?>(null) }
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
    var showLibrarySheet by rememberSaveable { mutableStateOf(false) }
    var exportFormat by remember { mutableStateOf(ExportKind.MCWORLD) }
    var commandStyle by remember { mutableStateOf(CommandStyle.FOLLOW) }
    var inventoryPreset by remember { mutableStateOf(InventoryPreset()) }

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
    var injectSourceFile by remember { mutableStateOf<File?>(null) }

    // ---- 窗口/对话框状态 ----
    var showHelp by rememberSaveable { mutableStateOf(false) }
    var showAbout by rememberSaveable { mutableStateOf(false) }
    var showExportSheet by rememberSaveable { mutableStateOf(false) }
    var isFullscreen by remember { mutableStateOf(false) }
    var showExitConfirm by rememberSaveable { mutableStateOf(false) }
    var showClearLibraryConfirm by rememberSaveable { mutableStateOf(false) }
    var activeFileDialog by remember { mutableStateOf<ActiveFileDialog?>(null) }

    val playback = remember { PlaybackState() }
    val timeline = remember { TimelineState() }
    val trackScrollState = rememberScrollState()
    // 曲库/导出两个抽屉各用各的状态：共用一个 sheetState 会互相串状态。
    val librarySheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)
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
    // 估算要对全部音符去重生成命令字符串（大曲 2.4 万音），
    // 不能在主线程 remember 里同步算：拖音量/移调滑杆会逐帧卡。
    // 改后台计算 + 80ms 防抖，计算期间保留上一份估算不闪烁。
    var estimate by remember { mutableStateOf<Estimate?>(null) }
    LaunchedEffect(
        song, layoutKind, side, effectiveMuted, soundOverrides,
        transpose, speed, channelVolumes,
    ) {
        val current = song
        if (current == null) {
            estimate = null
            return@LaunchedEffect
        }
        delay(80)
        estimate = withContext(Dispatchers.Default) {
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
                        channelVolumes = channelVolumes,
                    ),
                )
            } catch (_: Exception) {
                null
            }
        }
    }

    // 自动占地：未手动改过边长时，选使塔高 <= 20 的最小候选边长。
    LaunchedEffect(song, layoutKind, effectiveMuted, sideManual) {
        val current = song ?: return@LaunchedEffect
        if (sideManual) return@LaunchedEffect
        delay(80) // 防抖：连点静音时合并计算，旧 effect 自动取消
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
                            soundOverrides = soundOverrides,
                        ),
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
                song?.notes?.isEmpty() == true -> "这首 MIDI 里没有音符"
                else -> "没有可试听的音符（可能全部通道被静音）"
            }
            playback.playing = false
            return
        }
        status = "试听中（${events.size} 个音符）"
        // 播到尾后 tick 停在最后一个音符之后，再点播放应从头来，
        // 而不是从尾巴处立刻结束。
        val lastEventTick = events.maxOfOrNull { it.gameTick } ?: 0
        val startTick = if (fromTick >= totalTicks || fromTick > lastEventTick) {
            0
        } else {
            fromTick.coerceAtLeast(0)
        }
        playback.tick = startTick
        playback.playing = true
        player.play(
            events,
            startTick,
            sampleBank,
            { tickNow -> playback.tick = tickNow },
            { playback.playing = false },
        )
    }

    fun startPlayback(fromTick: Int = playback.tick) {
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
            playback.tick,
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

    // 播放头跟随：播出可见区右边缘时整页滚动，用户拖动时间轴时不抢
    // （只在播放头越界时触发，拖动后播放头回到可见区内就不再触发）。
    LaunchedEffect(playback.tick, playback.playing) {
        if (!playback.playing || timeline.laneWidthPx <= 0f) return@LaunchedEffect
        val playheadX = playback.tick * timeline.pxPerTick - timeline.offsetPx
        if (playheadX > timeline.laneWidthPx - 24f || playheadX < 0f) {
            timeline.offsetPx = clampTimelineOffset(
                playback.tick * timeline.pxPerTick - 48f,
                timeline.pxPerTick, totalTicks, timeline.laneWidthPx,
            )
        }
    }

    // ---- 导入 ----
    suspend fun loadFromBytes(
        displayName: String,
        bytes: ByteArray,
        addToLibrary: Boolean = true,
        restored: SessionState? = null,
    ) {
        if (isParsing) return
        isParsing = true
        stopPlayback()
        try {
            if (bytes.size > MAX_MIDI_BYTES) {
                status = "文件太大（超过 64MB），不像 MIDI 文件，已跳过"
                return
            }
            status = "正在解析 $displayName …"
            val parsed = withContext(Dispatchers.Default) {
                MidiEngine.parse(bytes, displayName)
            }
            if (addToLibrary) {
                withContext(Dispatchers.IO) {
                    LibraryStore.add(
                        context, displayName, bytes,
                        parsed.notes.size, parsed.channels.size, parsed.durationSec,
                    )
                }
            }
            libraryEntries = LibraryStore.entries(context)
            currentLibraryId = restored?.libraryId
                ?: libraryEntries.firstOrNull { it.displayName == displayName }?.id
            song = parsed
            val validChannels = parsed.channels.map { it.channel }.toSet()
            mutedChannels = restored?.mutedChannels?.intersect(validChannels)
                ?: emptySet()
            soloChannels = restored?.soloChannels?.intersect(validChannels)
                ?: emptySet()
            soundOverrides = restored?.soundOverrides
                ?.filterKeys { it in validChannels } ?: emptyMap()
            channelVolumes = restored?.channelVolumes
                ?.filterKeys { it in validChannels } ?: emptyMap()
            transpose = restored?.transpose ?: 0
            speed = restored?.speed ?: 1f
            title = restored?.title?.takeIf { it.isNotBlank() }
                ?: parsed.fileName.substringBeforeLast('.', parsed.fileName)
            structureName = restored?.structureName?.takeIf { it.isNotBlank() }
                ?: DEFAULT_STRUCTURE_NAME
            layoutKind = restored?.layoutKind ?: LayoutKind.DENSE
            sideManual = restored?.sideManual ?: false
            side = restored?.side ?: 16
            if (restored != null) {
                exportFormat = ExportKind.values()
                    .firstOrNull { it.name == restored.exportFormatName }
                    ?: exportFormat
                commandStyle = CommandStyle.values()
                    .firstOrNull { it.name == restored.commandStyleName }
                    ?: CommandStyle.FOLLOW
                inventoryPreset = InventoryPreset(
                    enabled = restored.inventoryPresetEnabled,
                    blockId = restored.inventoryPresetBlockId,
                    slot = restored.inventoryPresetSlot,
                    count = restored.inventoryPresetCount,
                    structureName = restored.inventoryPresetStructureName,
                )
                showLibraryPane = restored.showLibraryPane
                showExportPane = restored.showExportPane
                injectSourceFile = restored.injectSourcePath
                    ?.let { File(it) }?.takeIf { it.isFile }
            }
            playback.tick = restored?.playbackTick ?: 0
            playback.playing = false
            timeline.offsetPx = 0f
            val parsedTotalTicks = max(
                1,
                max(
                    (parsed.durationSec * TICKS_PER_SECOND).roundToInt(),
                    parsed.notes.maxOfOrNull { it.gameTick } ?: 0,
                ),
            )
            timeline.pxPerTick = (900f / parsedTotalTicks).coerceIn(0.25f, 3f)
            status = "解析完成：${parsed.fileName}，${parsed.channels.size} 通道，" +
                "${parsed.notes.size} 音符，时长 ${formatSeconds(parsed.durationSec)}"
        } catch (error: Exception) {
            status = "解析失败：${error.message ?: error.javaClass.simpleName}" +
                "（请确认是 .mid/.midi 文件）"
        } finally {
            isParsing = false
        }
    }

    /** 自研对话框选中的 MIDI 文件（可多选）：全部入曲库，第一首打开。 */
    fun importMidiFiles(files: List<File>) {
        if (files.isEmpty()) return
        if (isParsing) {
            status = "正在解析上一首，请稍候再导入"
            return
        }
        val uniqueFiles = files.distinctBy { it.absolutePath }
        scope.launch {
            var opened = false
            var added = 0
            var failed = 0
            var skippedLarge = 0
            for (file in uniqueFiles) {
                try {
                    if (file.length() > MAX_MIDI_BYTES) {
                        skippedLarge++
                        continue
                    }
                    val bytes = withContext(Dispatchers.IO) { file.readBytes() }
                    val parsed = withContext(Dispatchers.Default) {
                        MidiEngine.parse(bytes, file.name)
                    }
                    withContext(Dispatchers.IO) {
                        LibraryStore.add(
                            context, file.name, bytes, parsed.notes.size,
                            parsed.channels.size, parsed.durationSec,
                        )
                    }
                    added++
                    if (!opened) {
                        loadFromBytes(file.name, bytes, addToLibrary = false)
                        opened = true
                    }
                } catch (_: Exception) {
                    failed++
                }
            }
            libraryEntries = LibraryStore.entries(context)
            status = when {
                uniqueFiles.size == 1 && added == 1 -> status
                uniqueFiles.size == 1 && skippedLarge == 1 ->
                    "文件太大（超过 64MB），不像 MIDI 文件，已跳过"
                uniqueFiles.size == 1 && failed == 1 ->
                    "解析失败：${uniqueFiles.first().name} 不是有效的 MIDI 文件"
                else -> buildString {
                    append("批量导入完成：$added 首已入曲库")
                    if (failed > 0) append("，$failed 个文件解析失败已跳过")
                    if (skippedLarge > 0) append("，$skippedLarge 个超大文件已跳过")
                }
            }
        }
    }

    fun importSoundPackFiles(files: List<File>) {
        if (files.isEmpty()) return
        scope.launch {
            try {
                val usable = files.filter { it.length() in 1..MAX_SOUND_PACK_BYTES }
                if (usable.isEmpty()) {
                    status = "音色包文件太大或为空（单个上限 64MB），已跳过"
                    return@launch
                }
                val payload = withContext(Dispatchers.IO) {
                    usable.map { file -> file.name to file.readBytes() }
                }
                val mapped = withContext(Dispatchers.IO) {
                    SampleBank.importPack(context, payload)
                }
                if (mapped.isEmpty()) {
                    status = "音色包里没找到 harp/bass/guitar/bell/flute/bd/snare/hat 的 ogg/wav"
                } else {
                    sampleBank = withContext(Dispatchers.IO) { SampleBank.load(context) }
                    soundPackLabel = "我的音色包"
                    status = "音色包已导入：${mapped.joinToString("、")}，试听已切换"
                    if (playback.playing) startPlayback(playback.tick)
                }
            } catch (error: Exception) {
                status = "音色包导入失败：${error.message ?: error.javaClass.simpleName}"
            }
        }
    }

    // 首帧记住是否带外部文件进来：之后 externalUri 会被消费清掉，
    // 恢复会话的判断不能看那个会被清掉的值。
    val hadExternalUri = remember { externalUri != null }
    LaunchedEffect(Unit) {
        libraryEntries = LibraryStore.entries(context)
        recentExports = LibraryStore.recentExports(context)
        soundPackLabel = if (SampleBank.selectedPack(context) == "custom") {
            "我的音色包"
        } else {
            "内置 CC0 音色"
        }
        sampleBank = withContext(Dispatchers.IO) { SampleBank.load(context) }
        // 进程被杀/划掉后台后恢复上次曲目与编辑设置；
        // 外部打开带了新文件时以新文件为准，不恢复旧会话。
        if (!hadExternalUri && song == null && !isParsing) {
            val session = SessionStore.load(context)
            val entry = session?.let { saved ->
                libraryEntries.firstOrNull { it.id == saved.libraryId }
            }
            if (session != null && entry != null) {
                try {
                    val bytes = withContext(Dispatchers.IO) {
                        LibraryStore.fileFor(context, entry.id).readBytes()
                    }
                    loadFromBytes(
                        entry.displayName, bytes,
                        addToLibrary = false, restored = session,
                    )
                    status = "已恢复上次打开的 ${entry.displayName}"
                } catch (_: Exception) {
                    // 恢复失败就停在空状态，不崩。
                }
            }
        }
    }

    // 会话自动保存：设置变化后防抖 500ms 落盘，进程被杀最多丢最后一两下操作。
    LaunchedEffect(
        currentLibraryId, song, mutedChannels, soloChannels, soundOverrides,
        channelVolumes, transpose, speed, title, structureName, layoutKind,
        side, sideManual, exportFormat, commandStyle, inventoryPreset,
        showLibraryPane, showExportPane, injectSourceFile,
    ) {
        val libraryId = currentLibraryId ?: return@LaunchedEffect
        val currentSong = song ?: return@LaunchedEffect
        delay(500)
        SessionStore.save(
            context,
            SessionState(
                libraryId = libraryId,
                displayName = currentSong.fileName,
                mutedChannels = mutedChannels,
                soloChannels = soloChannels,
                soundOverrides = soundOverrides,
                channelVolumes = channelVolumes,
                transpose = transpose,
                speed = speed,
                title = title,
                structureName = structureName,
                layoutKind = layoutKind,
                side = side,
                sideManual = sideManual,
                exportFormatName = exportFormat.name,
                commandStyleName = commandStyle.name,
                inventoryPresetEnabled = inventoryPreset.enabled,
                inventoryPresetBlockId = inventoryPreset.blockId,
                inventoryPresetSlot = inventoryPreset.slot,
                inventoryPresetCount = inventoryPreset.count,
                inventoryPresetStructureName = inventoryPreset.structureName,
                showLibraryPane = showLibraryPane,
                showExportPane = showExportPane,
                injectSourcePath = injectSourceFile?.absolutePath,
                playbackTick = playback.tick,
            ),
        )
    }

    // 外部打开（VIEW/SEND）仍走 Uri 读取，与自研对话框互不影响。
    suspend fun loadFromUri(uri: Uri) {
        if (isParsing) return
        val displayName = queryDisplayName(context, uri)
        val bytes = try {
            withContext(Dispatchers.IO) {
                context.contentResolver.openInputStream(uri)?.use { stream ->
                    stream.readBytes()
                } ?: throw IllegalStateException("无法打开所选文件")
            }
        } catch (error: Exception) {
            status = "打开失败：${error.message ?: error.javaClass.simpleName}"
            return
        }
        loadFromBytes(displayName, bytes)
    }

    LaunchedEffect(externalUri, isParsing) {
        val uri = externalUri ?: return@LaunchedEffect
        // 正在解析时先不消费，解析结束后 effect 重跑再打开，不丢文件。
        if (isParsing) return@LaunchedEffect
        loadFromUri(uri)
        onExternalConsumed()
    }

    // ---- 导出（直写真实文件，扩展名精确，不经系统选择器）----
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
        syntax = commandStyle.resolve(kind == ExportKind.MCWORLD),
        inventoryPreset = inventoryPreset,
    )

    fun executeExport(kind: ExportKind, destination: File) {
        val currentSong = song
        if (currentSong == null) {
            status = "请先导入 MIDI 文件"
            return
        }
        if (exportingLabel != null) return
        val options = buildExportOptions(kind)
        val sourceFile = injectSourceFile
        exportingLabel = when (kind) {
            ExportKind.MCWORLD -> "正在生成国际版存档…"
            ExportKind.FLAT_WORLD -> "正在生成平坦地图…"
            ExportKind.STRUCTURE -> "正在生成结构文件…"
            ExportKind.INJECT_SAVE -> "正在注入存档副本…"
        }
        exportProgress = 0f
        exportStage = "准备导出…"
        exportJob = scope.launch {
            // 原子导出：先在目标同目录写临时文件，成功后改名替换。
            // 取消/失败/进程被杀都不会留下半截文件，
            // 也不会把已有的同名好文件先截断再写坏。
            var tempFile: File? = null
            try {
                withContext(Dispatchers.IO) {
                    val parent = destination.parentFile
                        ?: throw IllegalStateException("目标路径不合法")
                    if (!parent.exists()) parent.mkdirs()
                    if (!parent.isDirectory || !parent.canWrite()) {
                        throw IllegalStateException(
                            "目标文件夹不可写：${parent.absolutePath}",
                        )
                    }
                    if (destination.isDirectory) {
                        throw IllegalStateException("已存在同名文件夹：${destination.name}")
                    }
                    if (kind == ExportKind.INJECT_SAVE && sourceFile != null &&
                        sourceFile.absolutePath == destination.absolutePath
                    ) {
                        throw IllegalStateException(
                            "注入副本不能覆盖原存档本身，请换一个文件名",
                        )
                    }
                    tempFile = File(
                        parent,
                        "." + destination.name + ".tmp-" +
                            System.currentTimeMillis(),
                    )
                }
                val outputBytes = withContext(Dispatchers.Default) {
                    val job = currentCoroutineContext()[Job]
                    val checkCancelled: () -> Unit = {
                        if (job?.isCancelled == true) {
                            throw CancellationException("导出已取消")
                        }
                    }
                    var lastFraction = -1f
                    var lastStage = ""
                    val progress: (Float, String) -> Unit = { fraction, stage ->
                        val clamped = fraction.coerceIn(0f, 1f)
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
                                currentSong, options, template, progress, checkCancelled,
                            )
                        }
                        ExportKind.FLAT_WORLD -> {
                            val template = context.assets.open("level.dat")
                                .use { stream -> stream.readBytes() }
                            MusicExporter.buildFlatWorldZip(
                                currentSong, options, template, progress, checkCancelled,
                            )
                        }
                        ExportKind.STRUCTURE -> MusicExporter.buildStructure(
                            currentSong, options, progress, checkCancelled,
                        )
                        ExportKind.INJECT_SAVE -> {
                            val source = sourceFile
                                ?: throw IllegalStateException("尚未选择要注入的存档 zip")
                            val saveBytes = source.readBytes()
                            MusicExporter.injectIntoSaveZip(
                                saveBytes, currentSong, options, progress, checkCancelled,
                            )
                        }
                    }
                }
                withContext(Dispatchers.IO) {
                    val temp = tempFile
                        ?: throw IllegalStateException("临时文件创建失败")
                    temp.writeBytes(outputBytes)
                    try {
                        Files.move(
                            temp.toPath(), destination.toPath(),
                            StandardCopyOption.REPLACE_EXISTING,
                        )
                    } catch (_: Exception) {
                        // 个别文件系统不支持原子替换时退回复制+删除。
                        temp.copyTo(destination, overwrite = true)
                        temp.delete()
                    }
                    tempFile = null
                }
                exportProgress = 1f
                LibraryStore.recordExport(
                    context, destination.name, kind.label, destination.absolutePath,
                )
                recentExports = LibraryStore.recentExports(context)
                status = when (kind) {
                    ExportKind.MCWORLD ->
                        "国际版 ${destination.name} 已导出到 ${destination.parent}，" +
                            "进游戏按塔边按钮播放"
                    ExportKind.FLAT_WORLD ->
                        "平坦地图 ${destination.name} 已导出到 ${destination.parent}"
                    ExportKind.STRUCTURE ->
                        "${destination.name} 已导出到 ${destination.parent}"
                    ExportKind.INJECT_SAVE ->
                        "注入副本 ${destination.name} 已导出到 ${destination.parent}" +
                            "（原存档未改动）"
                }
            } catch (error: CancellationException) {
                status = "导出已取消，未留下残留文件"
            } catch (error: Exception) {
                status = "导出失败：${error.message ?: error.javaClass.simpleName}"
            } finally {
                // 取消/失败清掉临时文件（成功时 tempFile 已置空）。
                try {
                    tempFile?.delete()
                } catch (_: Exception) {
                    // 删除失败不掩盖导出结果。
                }
                exportingLabel = null
                exportJob = null
            }
        }
    }

    // ---- 自研 Windows 文件对话框入口（官方选择器全部禁用）----
    fun openImportDialog(multiSelect: Boolean = true) {
        activeFileDialog = ActiveFileDialog(
            request = WinDialogRequest(
                title = if (multiSelect) "批量导入 MIDI 文件" else "打开 MIDI 文件",
                mode = WinDialogMode.OPEN,
                multiSelect = multiSelect,
                types = listOf(
                    WinFileType("MIDI 文件 (*.mid;*.midi)", listOf("mid", "midi")),
                    WinFileType("所有文件 (*.*)", emptyList()),
                ),
            ),
            action = FileAction.IMPORT_MIDI,
        )
    }

    fun openSoundPackDialog() {
        activeFileDialog = ActiveFileDialog(
            request = WinDialogRequest(
                title = "导入音色包",
                mode = WinDialogMode.OPEN,
                multiSelect = true,
                types = listOf(
                    WinFileType(
                        "音色包 (*.zip;*.ogg;*.wav;*.mp3)",
                        listOf("zip", "ogg", "wav", "mp3"),
                    ),
                    WinFileType("所有文件 (*.*)", emptyList()),
                ),
            ),
            action = FileAction.SOUND_PACK,
        )
    }

    fun openSaveDialog(kind: ExportKind) {
        val baseName = sanitizeFileName(title, "音乐")
        val (initialName, type) = when (kind) {
            ExportKind.MCWORLD -> "$baseName.mcworld" to
                WinFileType("国际版世界 (*.mcworld)", listOf("mcworld"))
            ExportKind.FLAT_WORLD -> "$baseName-平坦地图.zip" to
                WinFileType("网易版平坦地图 (*.zip)", listOf("zip"))
            ExportKind.STRUCTURE -> "$baseName.mcstructure" to
                WinFileType("MC 结构文件 (*.mcstructure)", listOf("mcstructure"))
            ExportKind.INJECT_SAVE -> "$baseName-注入副本.zip" to
                WinFileType("注入存档副本 (*.zip)", listOf("zip"))
        }
        pendingExportKind = kind
        activeFileDialog = ActiveFileDialog(
            request = WinDialogRequest(
                title = "导出" + kind.label,
                mode = WinDialogMode.SAVE,
                types = listOf(type),
                initialFileName = initialName,
            ),
            action = FileAction.SAVE_EXPORT,
        )
    }

    fun launchExport(kind: ExportKind) {
        showExportSheet = false
        exportFormat = kind
        if (song == null) {
            status = "请先导入 MIDI 文件"
            return
        }
        if (kind == ExportKind.INJECT_SAVE) {
            pendingExportKind = kind
            activeFileDialog = ActiveFileDialog(
                request = WinDialogRequest(
                    title = "选择要注入的解密存档",
                    mode = WinDialogMode.OPEN,
                    types = listOf(
                        WinFileType("解密存档 (*.zip)", listOf("zip")),
                        WinFileType("所有文件 (*.*)", emptyList()),
                    ),
                ),
                action = FileAction.PICK_INJECT_SAVE,
            )
        } else {
            openSaveDialog(kind)
        }
    }

    fun onFileDialogConfirm(files: List<File>) {
        val action = activeFileDialog?.action
        activeFileDialog = null
        when (action) {
            FileAction.IMPORT_MIDI -> importMidiFiles(files)
            FileAction.SOUND_PACK -> importSoundPackFiles(files)
            FileAction.PICK_INJECT_SAVE -> {
                val source = files.firstOrNull()
                if (source != null) {
                    injectSourceFile = source
                    status = "已选择存档 ${source.name}，请选择注入副本的保存位置"
                    openSaveDialog(ExportKind.INJECT_SAVE)
                }
            }
            FileAction.SAVE_EXPORT -> {
                val destination = files.firstOrNull()
                val kind = pendingExportKind
                if (destination != null && kind != null) {
                    executeExport(kind, destination)
                }
            }
            null -> Unit
        }
    }

    fun zoomBy(factor: Float) {
        val oldZoom = timeline.pxPerTick
        val newZoom = (oldZoom * factor).coerceIn(0.1f, 24f)
        timeline.offsetPx = clampTimelineOffset(
            timeline.offsetPx * newZoom / oldZoom, newZoom, totalTicks, timeline.laneWidthPx,
        )
        timeline.pxPerTick = newZoom
    }

    fun zoomToFit() {
        val availableWidth = if (timeline.laneWidthPx > 0f) timeline.laneWidthPx else 900f
        timeline.pxPerTick = (availableWidth / totalTicks).coerceIn(0.05f, 24f)
        timeline.offsetPx = 0f
    }

    // 用户滑动恢复系统栏后同步全屏状态，标题栏图标与菜单对勾不说谎。
    DisposableEffect(activity) {
        val decorView = activity?.window?.decorView
        if (decorView != null) {
            ViewCompat.setOnApplyWindowInsetsListener(decorView) { view, insets ->
                val barsVisible = insets.isVisible(WindowInsetsCompat.Type.statusBars())
                if (barsVisible && isFullscreen) isFullscreen = false
                ViewCompat.onApplyWindowInsets(view, insets)
            }
        }
        onDispose {
            if (decorView != null) {
                ViewCompat.setOnApplyWindowInsetsListener(decorView, null)
            }
        }
    }

    fun toggleFullscreen() {
        val window = activity?.window ?: return
        val controller = WindowCompat.getInsetsController(window, window.decorView)
        if (isFullscreen) {
            controller.show(WindowInsetsCompat.Type.systemBars())
            isFullscreen = false
        } else {
            controller.systemBarsBehavior =
                WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
            controller.hide(WindowInsetsCompat.Type.systemBars())
            isFullscreen = true
        }
    }

    fun useBuiltinPack() {
        SampleBank.selectPack(context, "builtin")
        soundPackLabel = "内置 CC0 音色"
        scope.launch {
            sampleBank = withContext(Dispatchers.IO) { SampleBank.load(context) }
            if (playback.playing) startPlayback(playback.tick)
        }
        status = "试听音色已切回内置 CC0"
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
            commandStyle = commandStyle,
            onCommandStyleChange = { newStyle -> commandStyle = newStyle },
            inventoryPreset = inventoryPreset,
            onInventoryPresetChange = { newPreset -> inventoryPreset = newPreset },
            transpose = transpose,
            onTransposeChange = { newTranspose -> transpose = newTranspose },
            onTransposeFinished = { restartIfPlaying() },
            speed = speed,
            onSpeedChange = { newSpeed -> speed = newSpeed },
            onSpeedFinished = { restartIfPlaying() },
            soundPackLabel = soundPackLabel,
            onImportSoundPack = { openSoundPackDialog() },
            onUseBuiltinPack = { useBuiltinPack() },
            exporting = exportingLabel != null,
            onExportSelected = { launchExport(exportFormat) },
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
                    try {
                        val bytes = withContext(Dispatchers.IO) {
                            LibraryStore.fileFor(context, entry.id).readBytes()
                        }
                        loadFromBytes(entry.displayName, bytes, addToLibrary = false)
                        currentLibraryId = entry.id
                    } catch (error: Exception) {
                        // 副本被删/损坏不能崩，刷新列表并明说。
                        libraryEntries = LibraryStore.entries(context)
                        status = "打开失败：${entry.displayName} 的曲库副本" +
                            "已损坏或被删除（${error.message ?: "未知错误"}）"
                    }
                }
            },
            onRemove = { entry ->
                scope.launch {
                    withContext(Dispatchers.IO) { LibraryStore.remove(context, entry.id) }
                    libraryEntries = LibraryStore.entries(context)
                }
            },
            onImport = { openImportDialog(multiSelect = false) },
            onBatchImport = { openImportDialog() },
        )
    }

    // ---- 菜单栏（每项真功能）----
    val menus = listOf(
        WinMenu(
            label = "文件",
            items = buildList {
                add(WinMenuItem("导入 MIDI…") { openImportDialog(multiSelect = false) })
                add(
                    WinMenuItem("打开曲库") {
                        // 三栏时显示常驻栏（之前栏被隐藏时此项是灰的、无路可走），
                        // 窄屏时打开抽屉。
                        if (isVeryWide) showLibraryPane = true
                        else showLibrarySheet = true
                    },
                )
                if (recentExports.isEmpty()) {
                    add(WinMenuItem("最近导出（暂无）", enabled = false))
                } else {
                    recentExports.take(5).forEach { record ->
                        add(
                            WinMenuItem("最近导出：${record.fileName}") {
                                status = if (record.path.isNotBlank()) {
                                    "最近导出：${record.path}（${record.kindLabel}）"
                                } else {
                                    "最近导出：${record.fileName}（${record.kindLabel}）"
                                }
                            },
                        )
                    }
                }
                add(WinMenuItem("退出") { showExitConfirm = true })
            },
        ),
        WinMenu(
            label = "编辑",
            items = listOf(
                WinMenuItem("全部取消静音", enabled = mutedChannels.isNotEmpty()) {
                    mutedChannels = emptySet()
                    restartIfPlaying(newMuted = emptySet())
                },
                WinMenuItem(
                    "全部静音",
                    enabled = channels.isNotEmpty() &&
                        mutedChannels.size < channels.size,
                ) {
                    val all = channels.map { it.channel }.toSet()
                    mutedChannels = all
                    restartIfPlaying(newMuted = all)
                },
                WinMenuItem("清除独奏", enabled = soloChannels.isNotEmpty()) {
                    soloChannels = emptySet()
                    restartIfPlaying(newSolo = emptySet())
                },
                WinMenuItem(
                    "恢复默认音色",
                    enabled = soundOverrides.isNotEmpty(),
                ) {
                    soundOverrides = emptyMap()
                    restartIfPlaying(newOverrides = emptyMap())
                },
                WinMenuItem(
                    "重置轨道音量",
                    enabled = channelVolumes.isNotEmpty(),
                ) {
                    channelVolumes = emptyMap()
                    restartIfPlaying(newVolumes = emptyMap())
                },
                WinMenuItem(
                    "重置移调与变速",
                    enabled = transpose != 0 || speed != 1f,
                ) {
                    transpose = 0
                    speed = 1f
                    restartIfPlaying(newTranspose = 0, newSpeed = 1f)
                },
            ),
        ),
        WinMenu(
            label = "导入",
            items = listOf(
                WinMenuItem("MIDI 文件（单选）…") { openImportDialog(multiSelect = false) },
                WinMenuItem("MIDI 文件（可多选批量）…") { openImportDialog() },
                WinMenuItem("音色包…") { openSoundPackDialog() },
                WinMenuItem("解密存档（注入导出）…", enabled = song != null) {
                    launchExport(ExportKind.INJECT_SAVE)
                },
            ),
        ),
        WinMenu(
            label = "导出",
            items = buildList {
                ExportKind.values().forEach { kind ->
                    add(
                        WinMenuItem(
                            label = kind.label + "…",
                            enabled = song != null && exportingLabel == null,
                            checked = exportFormat == kind,
                        ) { launchExport(kind) },
                    )
                }
                add(
                    WinMenuItem(
                        "生成并导出（当前格式）",
                        enabled = song != null && exportingLabel == null,
                    ) { launchExport(exportFormat) },
                )
            },
        ),
        WinMenu(
            label = "视图",
            items = buildList {
                ThemeMode.values().forEach { mode ->
                    add(
                        WinMenuItem(
                            label = "主题：" + mode.label,
                            checked = themeMode == mode,
                        ) { onThemeModeChange(mode) },
                    )
                }
                add(
                    WinMenuItem("全屏", checked = isFullscreen) {
                        toggleFullscreen()
                    },
                )
                add(
                    WinMenuItem(
                        "显示曲库栏",
                        enabled = isVeryWide,
                        checked = showLibraryPane,
                    ) { showLibraryPane = !showLibraryPane },
                )
                add(
                    WinMenuItem(
                        "显示导出栏",
                        enabled = isWide,
                        checked = showExportPane,
                    ) { showExportPane = !showExportPane },
                )
                add(WinMenuItem("适应宽度", enabled = song != null) { zoomToFit() })
                add(WinMenuItem("放大时间轴", enabled = song != null) { zoomBy(1.3f) })
                add(WinMenuItem("缩小时间轴", enabled = song != null) { zoomBy(1f / 1.3f) })
            },
        ),
        WinMenu(
            label = "工具",
            items = listOf(
                WinMenuItem(
                    if (playback.playing) "停止试听" else "播放试听",
                    enabled = song != null,
                ) {
                    if (playback.playing) stopPlayback() else startPlayback()
                },
                WinMenuItem(
                    "切回内置 CC0 音色",
                    enabled = soundPackLabel != "内置 CC0 音色",
                ) { useBuiltinPack() },
                WinMenuItem("恢复自动占地", enabled = sideManual) {
                    sideManual = false
                },
                WinMenuItem("文件访问授权设置…") {
                    if (hasAllFilesAccess()) {
                        status = "文件访问：已授予「所有文件访问」，无需再设置"
                    } else {
                        openAllFilesAccessSettings(context)
                    }
                },
                WinMenuItem("清空曲库", enabled = libraryEntries.isNotEmpty()) {
                    showClearLibraryConfirm = true
                },
            ),
        ),
        WinMenu(
            label = "帮助",
            items = listOf(
                WinMenuItem("使用说明") { showHelp = true },
                WinMenuItem("检查文件访问状态") {
                    status = if (hasAllFilesAccess()) {
                        "文件访问：已授予「所有文件访问」，可浏览全部文件夹"
                    } else {
                        "文件访问：未授权，文件对话框只能看应用目录（工具菜单可去授权）"
                    }
                },
                WinMenuItem("关于 MC音乐工坊") { showAbout = true },
            ),
        ),
    )

    // 旋转/分屏跨过断点后常驻栏出现，抽屉标记必须清掉，
    // 否则再转回去抽屉会自己弹出来。
    LaunchedEffect(isVeryWide, isWide) {
        if (isVeryWide) showLibrarySheet = false
        if (isWide) showExportSheet = false
    }

    Scaffold(
        // insets 由标题栏/状态栏自己避让，Scaffold 不再重复加。
        contentWindowInsets = WindowInsets(0, 0, 0, 0),
        topBar = {
            Column(
                modifier = Modifier
                    .background(MaterialTheme.colorScheme.surface)
                    .windowInsetsPadding(WindowInsets.statusBars)
                    .windowInsetsPadding(
                        WindowInsets.systemBars.only(WindowInsetsSides.Horizontal),
                    ),
            ) {
                WinTitleBar(
                    projectName = song?.fileName ?: "未命名工程",
                    isFullscreen = isFullscreen,
                    onMinimize = { activity?.moveTaskToBack(true) },
                    onToggleFullscreen = { toggleFullscreen() },
                    onClose = { showExitConfirm = true },
                )
                WinMenuBar(menus = menus)
                HorizontalDivider()
            }
        },
        bottomBar = {
            Box(
                modifier = Modifier
                    .background(MaterialTheme.colorScheme.surface)
                    .windowInsetsPadding(WindowInsets.navigationBars)
                    .windowInsetsPadding(
                        WindowInsets.systemBars.only(WindowInsetsSides.Horizontal),
                    ),
            ) {
            StatusBar(
                status = status,
                estimate = estimate,
                playback = playback,
                compact = isCompact,
                rightText = themeMode.label +
                    if (isFullscreen) " · 全屏" else "",
            )
            }
        },
    ) { scaffoldPadding ->
        Column(
            modifier = Modifier
                .padding(scaffoldPadding)
                .fillMaxSize()
                .background(MaterialTheme.colorScheme.background),
        ) {
            if (isParsing) {
                LinearProgressIndicator(modifier = Modifier.fillMaxWidth())
            }

            // 工具栏卡片
            Card(
                shape = RoundedCornerShape(24.dp),
                colors = CardDefaults.cardColors(
                    containerColor = MaterialTheme.colorScheme.surfaceContainerLow,
                ),
                elevation = CardDefaults.cardElevation(defaultElevation = 1.dp),
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(start = 10.dp, end = 10.dp, top = 8.dp),
            ) {
                Row(
                    modifier = Modifier
                        .horizontalScroll(rememberScrollState())
                        .padding(horizontal = 10.dp, vertical = 6.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    Button(
                        onClick = { openImportDialog(multiSelect = false) },
                        modifier = Modifier.semantics {
                            contentDescription = "导入 MIDI 文件"
                        },
                    ) {
                        Text("导入")
                    }
                    OutlinedButton(
                        onClick = { launchExport(exportFormat) },
                        enabled = song != null && exportingLabel == null,
                        modifier = Modifier.semantics {
                            contentDescription = "导出音乐"
                        },
                    ) { Text("导出") }
                    if (!isCompact) {
                        OutlinedButton(
                            onClick = { openSoundPackDialog() },
                            modifier = Modifier.semantics {
                                contentDescription = "导入音色包"
                            },
                        ) {
                            Text("音色包")
                        }
                    }
                    if (!isVeryWide) {
                        OutlinedButton(
                            onClick = { showLibrarySheet = true },
                            modifier = Modifier.semantics {
                                contentDescription = "打开曲库"
                            },
                        ) {
                            Text("曲库")
                        }
                    }
                    if (!isWide) {
                        OutlinedButton(
                            onClick = { showExportSheet = true },
                            modifier = Modifier.semantics {
                                contentDescription = "打开导出设置"
                            },
                        ) {
                            Text("导出设置")
                        }
                    }
                    Spacer(Modifier.width(6.dp))
                    PlayStopTopButton(
                        playback = playback,
                        enabled = song != null,
                        onPlay = { startPlayback() },
                        onStop = { stopPlayback() },
                    )
                    TextButton(
                        onClick = { zoomBy(1f / 1.3f) },
                        contentPadding = PaddingValues(horizontal = 6.dp),
                        modifier = Modifier.size(40.dp).semantics {
                            contentDescription = "缩小时间轴"
                        },
                    ) { Text("−") }
                    ZoomLabel(timeline = timeline)
                    TextButton(
                        onClick = { zoomBy(1.3f) },
                        contentPadding = PaddingValues(horizontal = 6.dp),
                        modifier = Modifier.size(40.dp).semantics {
                            contentDescription = "放大时间轴"
                        },
                    ) { Text("＋") }
                    TextButton(
                        onClick = { zoomToFit() },
                        enabled = song != null,
                        modifier = Modifier.semantics {
                            contentDescription = "时间轴适应宽度"
                        },
                    ) {
                        Text("适应")
                    }
                }
            }

            // 三栏圆角卡片
            Row(
                modifier = Modifier
                    .weight(1f)
                    .fillMaxWidth()
                    .padding(10.dp),
                horizontalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                if (isVeryWide && showLibraryPane && !trackWindowMaximized) {
                    Card(
                        shape = RoundedCornerShape(24.dp),
                        colors = CardDefaults.cardColors(
                            containerColor = MaterialTheme.colorScheme.surfaceContainerLow,
                        ),
                        elevation = CardDefaults.cardElevation(defaultElevation = 1.dp),
                        modifier = Modifier.width(libraryPaneWidth).fillMaxHeight(),
                    ) {
                        libraryColumn(Modifier.fillMaxSize())
                    }
                }
                BoxWithConstraints(
                    modifier = Modifier.weight(1f).fillMaxHeight()
                        .pointerInput(trackWindowMaximized) {
                            if (!trackWindowMaximized) {
                                // 长按窗口任意处拖动，不只标题栏
                                detectDragGesturesAfterLongPress(
                                    onDragStart = { trackWindowDragging = true },
                                    onDragEnd = { trackWindowDragging = false },
                                    onDragCancel = { trackWindowDragging = false },
                                ) { change, drag ->
                                    change.consume()
                                    trackWindowOffsetX =
                                        (trackWindowOffsetX + drag.x)
                                            .coerceIn(-1200f, 1200f)
                                    trackWindowOffsetY =
                                        (trackWindowOffsetY + drag.y)
                                            .coerceIn(-600f, 1200f)
                                }
                            }
                        }
                        .graphicsLayer {
                            translationX =
                                if (trackWindowMaximized) 0f else trackWindowOffsetX
                            translationY =
                                if (trackWindowMaximized) 0f else trackWindowOffsetY
                        },
                ) {
                // 手动动画避开 RowScope.AnimatedVisibility 接收者歧义
                val windowAnim by animateFloatAsState(
                    targetValue = if (trackWindowVisible) 1f else 0f,
                    animationSpec = tween(
                        if (trackWindowVisible) 220 else 180,
                    ),
                    label = "trackWindow",
                )
                if (windowAnim > 0.01f) {
                BoxWithConstraints(
                    modifier = Modifier.fillMaxSize().graphicsLayer {
                        alpha = windowAnim
                        val sc = 0.96f + 0.04f * windowAnim
                        scaleX = sc
                        scaleY = sc
                        translationY = (1f - windowAnim) * 24f
                    },
                ) {
                Card(
                    shape = RoundedCornerShape(24.dp),
                    colors = CardDefaults.cardColors(
                        containerColor = MaterialTheme.colorScheme.surface,
                    ),
                    elevation = CardDefaults.cardElevation(
                        defaultElevation = if (trackWindowDragging) 12.dp else 1.dp,
                    ),
                    modifier = Modifier
                        .width(
                            maxWidth * if (trackWindowMaximized) 1f
                            else trackWindowWidthFrac,
                        )
                        .height(
                            maxHeight * if (trackWindowMaximized) 1f
                            else trackWindowHeightFrac,
                        ),
                ) {
                    Column(modifier = Modifier.fillMaxSize()) {
                        // Windows 风格标题栏：最小化/最大化/关闭，点击立即生效
                        Row(
                            modifier = Modifier.fillMaxWidth()
                                .background(
                                    MaterialTheme.colorScheme.surfaceContainerLow,
                                )
                                .pointerInput(trackWindowMaximized) {
                                    if (!trackWindowMaximized) {
                                        detectDragGestures(
                                            onDragStart = { trackWindowDragging = true },
                                            onDragEnd = { trackWindowDragging = false },
                                            onDragCancel = { trackWindowDragging = false },
                                        ) { change, drag ->
                                            change.consume()
                                            trackWindowOffsetX =
                                                (trackWindowOffsetX + drag.x)
                                                    .coerceIn(-1200f, 1200f)
                                            trackWindowOffsetY =
                                                (trackWindowOffsetY + drag.y)
                                                    .coerceIn(-600f, 1200f)
                                        }
                                    }
                                }
                                .padding(horizontal = 12.dp, vertical = 4.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Box(
                                modifier = Modifier.size(28.dp)
                                    .background(
                                        Color(0xFFE88732),
                                        RoundedCornerShape(7.dp),
                                    ),
                                contentAlignment = Alignment.Center,
                            ) {
                                Text("▶", color = Color.White)
                            }
                            Spacer(Modifier.width(10.dp))
                            Text(
                                text = "预览轨道" +
                                    (song?.fileName?.let { " — $it" } ?: ""),
                                modifier = Modifier.weight(1f),
                                maxLines = 1,
                                softWrap = false,
                                fontWeight = FontWeight.Bold,
                            )
                            TextButton(
                                onClick = {
                                    // 恢复默认设置：窗口大小/位置/状态
                                    trackWindowWidthFrac = 0.88f
                                    trackWindowHeightFrac = 0.85f
                                    trackWindowOffsetX = 0f
                                    trackWindowOffsetY = 0f
                                    trackWindowMaximized = false
                                },
                                modifier = Modifier.size(44.dp)
                                    .semantics { contentDescription = "恢复默认设置" },
                            ) { Text("↺") }
                            TextButton(
                                onClick = { trackWindowVisible = false },
                                modifier = Modifier.size(44.dp)
                                    .semantics { contentDescription = "最小化预览轨道" },
                            ) { Text("—") }
                            TextButton(
                                onClick = {
                                    trackWindowMaximized = !trackWindowMaximized
                                },
                                modifier = Modifier.size(44.dp)
                                    .semantics { contentDescription = "最大化或还原预览轨道" },
                            ) { Text(if (trackWindowMaximized) "❐" else "□") }
                            TextButton(
                                onClick = {
                                    trackWindowVisible = false
                                    trackWindowMaximized = false
                                },
                                modifier = Modifier.size(44.dp)
                                    .semantics { contentDescription = "关闭预览轨道" },
                            ) { Text("×", color = MaterialTheme.colorScheme.error) }
                        }
                        TransportBar(
                            playback = playback,
                            totalTicks = totalTicks,
                            enabled = song != null,
                            compact = centerPaneWidthDp < 560,
                            onPlay = { startPlayback() },
                            onStop = { stopPlayback() },
                            onSeekFinished = { seekTick ->
                                playback.tick = seekTick
                                if (playback.playing) startPlayback(seekTick)
                            },
                            onZoomFit = { zoomToFit() },
                        )
                        SongInfoBar(song = song, compact = isCompact || compactHeight)
                        HorizontalDivider()
                        val currentSong = song
                        if (currentSong == null) {
                            EmptyState(
                                isParsing = isParsing,
                                onImport = { openImportDialog(multiSelect = false) },
                                onBatchImport = { openImportDialog() },
                            )
                        } else if (channels.isEmpty()) {
                            Box(
                                modifier = Modifier.fillMaxSize(),
                                contentAlignment = Alignment.Center,
                            ) {
                                Text(
                                    text = "这个文件里没有可用的音符通道",
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                )
                            }
                        } else {
                            Row(
                                modifier = Modifier.fillMaxWidth().height(32.dp),
                                verticalAlignment = Alignment.CenterVertically,
                            ) {
                                Box(
                                    modifier = Modifier
                                        .width(trackHeadWidth)
                                        .fillMaxHeight()
                                        .background(
                                            MaterialTheme.colorScheme.surfaceContainerLow,
                                        ),
                                    contentAlignment = Alignment.CenterStart,
                                ) {
                                    Text(
                                        text = "  轨道（M 静音 / S 独奏）",
                                        style = MaterialTheme.typography.labelSmall,
                                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                                        maxLines = 1,
                                    )
                                }
                                RulerCanvas(
                                    modifier = Modifier.weight(1f).fillMaxHeight(),
                                    timeline = timeline,
                                    playback = playback,
                                )
                            }
                            HorizontalDivider()
                            Row(
                                modifier = Modifier
                                    .weight(1f)
                                    .fillMaxWidth()
                                    .verticalScroll(trackScrollState),
                            ) {
                                Column(
                                    modifier = Modifier
                                        .width(trackHeadWidth)
                                        .background(
                                            MaterialTheme.colorScheme.surfaceContainerLow,
                                        ),
                                ) {
                                    channels.forEach { info ->
                                        TrackHeadRow(
                                            info = info,
                                            sound = soundOverrides[info.channel]
                                                ?: info.defaultSound,
                                            muted = info.channel in mutedChannels,
                                            solo = info.channel in soloChannels,
                                            dimmed = info.channel in effectiveMuted,
                                            compact = trackHeadCompact,
                                            rowHeight = trackRowHeight,
                                            onSoundChange = { newSound ->
                                                changeSound(info, newSound)
                                            },
                                            volume = (channelVolumes[info.channel]
                                                ?: 1.0).toFloat(),
                                            onVolumeChange = { newVolume ->
                                                // 拖动中只更新数值：逐 tick 重启
                                                // 播放会反复 stop/join 音频线程。
                                                channelVolumes = channelVolumes +
                                                    (info.channel to newVolume.toDouble())
                                            },
                                            onVolumeChangeFinished = {
                                                restartIfPlaying()
                                            },
                                            onToggleMute = { toggleMute(info.channel) },
                                            onToggleSolo = { toggleSolo(info.channel) },
                                        )
                                        HorizontalDivider()
                                    }
                                }
                                VerticalDivider()
                                LaneCanvas(
                                    modifier = Modifier
                                        .weight(1f)
                                        .height(trackRowHeight * channels.size),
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
                                    },
                                )
                            }
                        }
                    }
                }
                }
                }
                if (trackWindowVisible && !trackWindowMaximized) {
                    // Windows 式隐形边框手柄：拖边调宽/高，拖角同时调
                    Box(
                        modifier = Modifier.offset(x = maxWidth * trackWindowWidthFrac - 16.dp, y = maxHeight * 0.1f)
                            .width(32.dp).height(maxHeight * trackWindowHeightFrac * 0.8f)
                            .pointerInput(Unit) {
                                detectDragGestures { change, drag ->
                                    change.consume()
                                    trackWindowWidthFrac = (
                                        trackWindowWidthFrac + drag.x / 180f
                                        ).coerceIn(0.45f, 1f)
                                }
                            },
                    )
                    Box(
                        modifier = Modifier.offset(x = maxWidth * 0.1f, y = maxHeight * trackWindowHeightFrac - 16.dp)
                            .height(32.dp).width(maxWidth * trackWindowWidthFrac * 0.8f)
                            .pointerInput(Unit) {
                                detectDragGestures { change, drag ->
                                    change.consume()
                                    trackWindowHeightFrac = (
                                        trackWindowHeightFrac + drag.y / 180f
                                        ).coerceIn(0.4f, 1f)
                                }
                            },
                    )
                    Box(
                        modifier = Modifier.offset(x = maxWidth * trackWindowWidthFrac - 28.dp, y = maxHeight * trackWindowHeightFrac - 28.dp)
                            .size(56.dp)
                            .pointerInput(Unit) {
                                detectDragGestures { change, drag ->
                                    change.consume()
                                    trackWindowWidthFrac = (
                                        trackWindowWidthFrac + drag.x / 180f
                                        ).coerceIn(0.45f, 1f)
                                    trackWindowHeightFrac = (
                                        trackWindowHeightFrac + drag.y / 180f
                                        ).coerceIn(0.4f, 1f)
                                }
                            },
                    )
                }
                if (!trackWindowVisible) {
                    Button(
                        onClick = { trackWindowVisible = true },
                        modifier = Modifier.align(Alignment.BottomCenter)
                            .padding(16.dp)
                            .semantics { contentDescription = "恢复预览轨道窗口" },
                    ) {
                        Text(
                            if (playback.playing) {
                                "预览轨道 ● 播放中 ${if (totalTicks > 0) playback.tick * 100 / totalTicks else 0}%（点此恢复）"
                            } else {
                                "预览轨道（点此恢复）"
                            },
                        )
                    }
                }
                }
                if (isWide && showExportPane && !trackWindowMaximized) {
                    Card(
                        shape = RoundedCornerShape(24.dp),
                        colors = CardDefaults.cardColors(
                            containerColor = MaterialTheme.colorScheme.surfaceContainerLow,
                        ),
                        elevation = CardDefaults.cardElevation(defaultElevation = 1.dp),
                        modifier = Modifier.width(exportPaneWidth).fillMaxHeight(),
                    ) {
                        exportPanel(Modifier.fillMaxSize())
                    }
                }
            }
        }
    }

    if (!isVeryWide && showLibrarySheet) {
        ModalBottomSheet(
            onDismissRequest = { showLibrarySheet = false },
            sheetState = librarySheetState,
        ) {
            libraryColumn(
                Modifier
                    .fillMaxWidth()
                    // 矮窗/横屏时抽屉高度不超过屏高 92%，不顶出屏幕。
                    .heightIn(
                        max = minOf(640, (configuration.screenHeightDp * 0.92f).toInt()).dp,
                    ),
            )
        }
    }

    if (!isWide && showExportSheet) {
        ModalBottomSheet(
            onDismissRequest = { showExportSheet = false },
            sheetState = exportSheetState,
        ) {
            exportPanel(
                Modifier
                    .fillMaxWidth()
                    .heightIn(
                        max = minOf(640, (configuration.screenHeightDp * 0.92f).toInt()).dp,
                    ),
            )
        }
    }

    val currentDialog = activeFileDialog
    if (currentDialog != null) {
        WinFileDialog(
            request = currentDialog.request,
            onDismiss = { activeFileDialog = null },
            onConfirm = { files -> onFileDialogConfirm(files) },
        )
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
                        modifier = Modifier.fillMaxWidth(),
                    )
                    Text(
                        text = "${(exportProgress * 100).roundToInt()}% · $exportStage",
                        style = MaterialTheme.typography.bodyMedium,
                    )
                }
            },
            confirmButton = {
                TextButton(onClick = { exportJob?.cancel() }) { Text("取消导出") }
            },
        )
    }

    if (showExitConfirm) {
        AlertDialog(
            onDismissRequest = { showExitConfirm = false },
            title = { Text("退出 MC音乐工坊？") },
            text = {
                Text(
                    if (exportingLabel != null) {
                        "正在导出，退出会中断导出。确定要退出吗？"
                    } else {
                        "曲库和设置已保存在本机，下次打开可继续。"
                    },
                )
            },
            confirmButton = {
                Button(
                    onClick = {
                        showExitConfirm = false
                        exportJob?.cancel()
                        activity?.finish()
                    },
                ) { Text("退出") }
            },
            dismissButton = {
                TextButton(onClick = { showExitConfirm = false }) { Text("取消") }
            },
        )
    }

    if (showClearLibraryConfirm) {
        AlertDialog(
            onDismissRequest = { showClearLibraryConfirm = false },
            title = { Text("清空曲库？") },
            text = { Text("将删除曲库里 ${libraryEntries.size} 首导入副本，原文件不受影响。") },
            confirmButton = {
                Button(
                    onClick = {
                        showClearLibraryConfirm = false
                        scope.launch {
                            withContext(Dispatchers.IO) {
                                LibraryStore.clearAll(context)
                            }
                            libraryEntries = LibraryStore.entries(context)
                            status = "曲库已清空"
                        }
                    },
                ) { Text("清空") }
            },
            dismissButton = {
                TextButton(onClick = { showClearLibraryConfirm = false }) {
                    Text("取消")
                }
            },
        )
    }

    if (showHelp) {
        AlertDialog(
            onDismissRequest = { showHelp = false },
            title = { Text("使用说明") },
            text = {
                Text(
                    "1. 点「导入」用 Windows 文件对话框选择 .mid/.midi（可多选批量），" +
                        "导入过的在曲库里，点一下重新打开。首次打开对话框会跳到" +
                        "「所有文件访问」授权页，打开开关后才能浏览下载/音乐等文件夹。\n" +
                        "2. 每行是一个 MIDI 通道：换音色、M 静音、S 独奏、拖音量；" +
                        "试听和导出都按当前设置。\n" +
                        "3. 中间是音轨图：横向拖动滚动，点按或拖进度条定位，" +
                        "工具栏 −/＋ 缩放。\n" +
                        "4. 导出格式可选：国际版 .mcworld 塔已生成在出生点旁、" +
                        "按按钮即播；网易版平坦地图 zip 导入后用结构方块加载 " +
                        "mystructure:音乐；.mcstructure 是结构文件；注入存档导出新副本、" +
                        "原存档不动。保存也走 Windows 对话框，扩展名精确不被改。\n" +
                        "5. 移调/变速在导出面板，试听同步生效。音色默认内置 CC0 采样，" +
                        "也可导入自己的音色包（zip 或 harp.ogg/bass.ogg 等文件）。\n" +
                        "6. 标题栏三键：— 回桌面、▢ 全屏切换、✕ 退出确认；" +
                        "菜单栏每项都是真功能，视图菜单可切主题与显隐栏位。",
                )
            },
            confirmButton = {
                TextButton(onClick = { showHelp = false }) { Text("知道了") }
            },
        )
    }

    if (showAbout) {
        AlertDialog(
            onDismissRequest = { showAbout = false },
            title = { Text("关于 MC音乐工坊") },
            text = {
                Text(
                    "把 MIDI 转成《我的世界》命令方块音乐 v0.2.5：Windows 11 风" +
                        "窗口骨架 + 安卓 Material 3 原生控件，自研 Windows 文件对话框" +
                        "导入导出（扩展名精确 .mcworld/.zip/.mcstructure）。" +
                        "网易版旧语法 / 国际版基岩语法双导出，连锁命令方块链，" +
                        "音色映射到音符盒。试听内置 CC0 采样（VCSL/VSCO2 CE），" +
                        "可导入自己的音色包。全部在本机离线完成。非官方同人工具，与 Mojang/Microsoft/网易无隶属关系，未使用原版采样。",
                )
            },
            confirmButton = {
                TextButton(onClick = { showAbout = false }) { Text("关闭") }
            },
        )
    }
}

/** Windows 标题栏：命令方块图标 + 工程名 + 最小化/全屏/关闭三键（真功能）。 */
@Composable
private fun WinTitleBar(
    projectName: String,
    isFullscreen: Boolean,
    onMinimize: () -> Unit,
    onToggleFullscreen: () -> Unit,
    onClose: () -> Unit,
) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .height(48.dp)
            .padding(start = 12.dp, end = 4.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Box(
            modifier = Modifier
                .size(56.dp)
                .background(
                    MaterialTheme.colorScheme.primary,
                    RoundedCornerShape(10.dp),
                ),
            contentAlignment = Alignment.Center,
        ) {
            CommandBlockGlyph(modifier = Modifier.size(24.dp))
        }
        Spacer(Modifier.width(10.dp))
        Text(
            text = "MC音乐工坊",
            style = MaterialTheme.typography.titleMedium,
            fontWeight = FontWeight.Bold,
            maxLines = 1,
        )
        Text(
            text = "  —  $projectName",
            style = MaterialTheme.typography.bodyMedium,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
            modifier = Modifier.weight(1f),
        )
        // 三键命中区 48x44dp（视觉字形不变），装进标题栏 48dp 内。
        TextButton(
            onClick = onMinimize,
            shape = CircleShape,
            colors = ButtonDefaults.textButtonColors(
                containerColor = MaterialTheme.colorScheme.surfaceContainerLow,
                contentColor = MaterialTheme.colorScheme.onSurface,
            ),
            contentPadding = PaddingValues(0.dp),
            modifier = Modifier.size(44.dp)
                .semantics { contentDescription = "最小化窗口" },
        ) { Text("—") }
        TextButton(
            onClick = onToggleFullscreen,
            shape = CircleShape,
            colors = ButtonDefaults.textButtonColors(
                containerColor = MaterialTheme.colorScheme.surfaceContainerLow,
                contentColor = MaterialTheme.colorScheme.onSurface,
            ),
            contentPadding = PaddingValues(0.dp),
            modifier = Modifier.size(44.dp)
                .semantics { contentDescription = "切换全屏" },
        ) { Text(if (isFullscreen) "❐" else "▢") }
        TextButton(
            onClick = onClose,
            shape = CircleShape,
            colors = ButtonDefaults.textButtonColors(
                containerColor = MaterialTheme.colorScheme.surfaceContainerLow,
                contentColor = MaterialTheme.colorScheme.onSurface,
            ),
            contentPadding = PaddingValues(0.dp),
            modifier = Modifier.size(44.dp)
                .semantics { contentDescription = "关闭窗口" },
        ) {
            Text(text = "✕", color = MaterialTheme.colorScheme.error)
        }
    }
}

/** 命令方块小图标：Canvas 三面明暗橙方块 + 白色播放三角。 */
@Composable
private fun CommandBlockGlyph(modifier: Modifier) {
    Canvas(modifier = modifier) {
        val w = size.width
        val h = size.height
        val cx = w / 2f
        val topPath = Path().apply {
            moveTo(cx, 0f)
            lineTo(w, h * 0.28f)
            lineTo(cx, h * 0.56f)
            lineTo(0f, h * 0.28f)
            close()
        }
        val leftPath = Path().apply {
            moveTo(0f, h * 0.28f)
            lineTo(cx, h * 0.56f)
            lineTo(cx, h)
            lineTo(0f, h * 0.72f)
            close()
        }
        val rightPath = Path().apply {
            moveTo(w, h * 0.28f)
            lineTo(cx, h * 0.56f)
            lineTo(cx, h)
            lineTo(w, h * 0.72f)
            close()
        }
        drawPath(leftPath, Color(0xFFB96A28))
        drawPath(rightPath, Color(0xFF8F4F1B))
        drawPath(topPath, Color(0xFFE08A3C))
        val playPath = Path().apply {
            moveTo(cx - w * 0.10f, h * 0.58f)
            lineTo(cx + w * 0.16f, h * 0.72f)
            lineTo(cx - w * 0.10f, h * 0.86f)
            close()
        }
        drawPath(playPath, Color.White)
    }
}

/** Windows 菜单栏：文件/编辑/导入/导出/视图/工具/帮助，下拉大圆角+对勾。 */
@Composable
private fun WinMenuBar(menus: List<WinMenu>) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .horizontalScroll(rememberScrollState())
            .padding(horizontal = 8.dp, vertical = 2.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        menus.forEach { menu ->
            var expanded by remember(menu.label) { mutableStateOf(false) }
            Box(modifier = Modifier.padding(end = 6.dp)) {
                TextButton(
                    onClick = { expanded = true },
                    shape = RoundedCornerShape(50),
                    colors = ButtonDefaults.textButtonColors(
                        containerColor =
                            MaterialTheme.colorScheme.surfaceContainerLow,
                        contentColor = MaterialTheme.colorScheme.onSurface,
                    ),
                    contentPadding = PaddingValues(horizontal = 16.dp, vertical = 8.dp),
                    modifier = Modifier.heightIn(min = 40.dp)
                        .semantics { contentDescription = "菜单：${menu.label}" },
                ) {
                    Text(
                        text = menu.label,
                        style = MaterialTheme.typography.bodyMedium,
                        fontWeight = FontWeight.Bold,
                    )
                }
                DropdownMenu(
                    expanded = expanded,
                    onDismissRequest = { expanded = false },
                    shape = RoundedCornerShape(16.dp),
                ) {
                    menu.items.forEach { item ->
                        DropdownMenuItem(
                            text = {
                                Text(
                                    text = (if (item.checked) "✓ " else "　 ") +
                                        item.label,
                                    fontWeight = if (item.checked) {
                                        FontWeight.Bold
                                    } else {
                                        FontWeight.Normal
                                    },
                                )
                            },
                            enabled = item.enabled,
                            onClick = {
                                expanded = false
                                item.onClick()
                            },
                            colors = MenuDefaults.itemColors(
                                textColor = if (item.checked) {
                                    MaterialTheme.colorScheme.onSecondaryContainer
                                } else {
                                    MaterialTheme.colorScheme.onSurface
                                },
                            ),
                            modifier = Modifier.background(
                                if (item.checked) {
                                    MaterialTheme.colorScheme.secondaryContainer
                                } else {
                                    Color.Transparent
                                },
                                RoundedCornerShape(12.dp),
                            ).semantics {
                                contentDescription = item.label +
                                    if (item.checked) "（已选中）" else ""
                            },
                        )
                    }
                }
            }
        }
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
        contentPadding = PaddingValues(horizontal = 8.dp),
        modifier = Modifier.heightIn(min = 40.dp).semantics {
            contentDescription = if (playback.playing) "停止播放" else "播放试听"
        }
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
    compact: Boolean = false,
    onPlay: () -> Unit,
    onStop: () -> Unit,
    onSeekFinished: (Int) -> Unit,
    onZoomFit: () -> Unit
) {
    var draggingValue by remember { mutableStateOf<Float?>(null) }
    val shownTick = (draggingValue?.roundToInt() ?: playback.tick)
        .coerceIn(0, totalTicks)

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
            contentPadding = PaddingValues(horizontal = 14.dp, vertical = 8.dp),
            modifier = Modifier.semantics { contentDescription = "播放试听" }
        ) { Text("▶ 播放") }
        OutlinedButton(
            onClick = onStop,
            enabled = enabled && playback.playing,
            contentPadding = PaddingValues(horizontal = 14.dp, vertical = 8.dp),
            modifier = Modifier.semantics { contentDescription = "停止播放" }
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
            modifier = Modifier.weight(1f).heightIn(min = 40.dp)
                .semantics { contentDescription = "播放进度" }
        )
        if (!compact) {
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
}

/** 解析报告信息条：文件名、通道数、音符数、时长、轨道名。 */
@Composable
private fun SongInfoBar(song: MidiSong?, compact: Boolean = false) {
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
                text = if (compact) {
                    "${song.fileName} · ${song.notes.size} 音符 · " +
                        formatSeconds(song.durationSec)
                } else {
                    "${song.fileName} · ${song.channels.size} 通道 · " +
                        "${song.notes.size} 音符 · 时长 " +
                        "${formatSeconds(song.durationSec)} · ${song.trackCount} 轨"
                },
                style = MaterialTheme.typography.bodyMedium,
                fontWeight = FontWeight.Medium,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis
            )
            val namedTracks = song.trackNames.filter { trackName -> trackName.isNotBlank() }
            // compact 收一层：轨道名次要行隐藏，信息合并进单行。
            if (!compact && namedTracks.isNotEmpty()) {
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
private fun EmptyState(isParsing: Boolean, onImport: () -> Unit, onBatchImport: () -> Unit) {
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
            // 窄中间栏（分屏/竖屏）两按钮竖排，不横向溢出。
            Column(
                verticalArrangement = Arrangement.spacedBy(10.dp),
                horizontalAlignment = Alignment.CenterHorizontally,
            ) {
                Button(onClick = onImport, enabled = !isParsing) {
                    Text(if (isParsing) "正在解析…" else "导入 .mid 文件")
                }
                OutlinedButton(onClick = onBatchImport, enabled = !isParsing) {
                    Text("批量导入")
                }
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
    compact: Boolean,
    rightText: String = ""
) {
    Surface(color = MaterialTheme.colorScheme.background) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 12.dp, vertical = 7.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            Text(
                text = "●",
                color = MaterialTheme.colorScheme.primary,
                style = MaterialTheme.typography.bodySmall,
            )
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
            if (!compact && rightText.isNotBlank()) {
                Text(
                    text = rightText,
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
    rowHeight: androidx.compose.ui.unit.Dp = TRACK_ROW_HEIGHT,
    volume: Float,
    onVolumeChange: (Float) -> Unit,
    onVolumeChangeFinished: () -> Unit = {},
    onSoundChange: (Sound) -> Unit,
    onToggleMute: () -> Unit,
    onToggleSolo: () -> Unit
) {
    // 静音只淡文字不淡控件：文字 alpha 提到 0.8 保对比度，
    // M/S、音色、滑杆控件本身不降 alpha（lane 变淡在画布侧）。
    val contentAlpha = if (dimmed) 0.8f else 1f
    val dense = rowHeight < TRACK_ROW_HEIGHT
    val veryDense = rowHeight < 100.dp
    val msHitHeight = when {
        veryDense -> 34.dp
        dense -> 36.dp
        else -> 40.dp
    }
    val controlHeight = when {
        veryDense -> 24.dp
        dense -> 26.dp
        else -> 28.dp
    }
    // 关闭 48dp 最小触控尺寸强制，否则 M/S chip 与音色按钮会把固定行高撑爆、
    // 与 lane 行错位裁切；轨道头是密集 DAW 控件，按设计高度排布。
    CompositionLocalProvider(LocalMinimumInteractiveComponentEnforcement provides false) {
    // 内容总高必须装进行高（92/100/108 三档）：
    // M/S 命中盒 + 音色 + 音量滑杆 + 间距 + 内边距逐档核算。
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .height(rowHeight)
            .padding(horizontal = 8.dp, vertical = if (veryDense) 2.dp else 3.dp),
        verticalArrangement = Arrangement.spacedBy(if (veryDense) 1.dp else 2.dp)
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
            // 命中盒约 40x40dp，chip 视觉高度不变、居中。
            Box(
                modifier = Modifier.size(width = 40.dp, height = msHitHeight),
                contentAlignment = Alignment.Center,
            ) {
                FilterChip(
                    selected = muted,
                    onClick = onToggleMute,
                    label = { Text("M") },
                    colors = FilterChipDefaults.filterChipColors(
                        selectedContainerColor = MaterialTheme.colorScheme.error,
                        selectedLabelColor = MaterialTheme.colorScheme.onError
                    ),
                    modifier = Modifier.height(controlHeight + 4.dp)
                        .widthIn(min = 40.dp)
                        .semantics {
                            contentDescription =
                                "通道 ${info.channel + 1} 静音" +
                                    if (muted) "（已静音）" else ""
                        }
                )
            }
            Box(
                modifier = Modifier.size(width = 40.dp, height = msHitHeight),
                contentAlignment = Alignment.Center,
            ) {
                FilterChip(
                    selected = solo,
                    onClick = onToggleSolo,
                    label = { Text("S") },
                    colors = FilterChipDefaults.filterChipColors(
                        selectedContainerColor = MaterialTheme.colorScheme.tertiary,
                        selectedLabelColor = MaterialTheme.colorScheme.onTertiary
                    ),
                    modifier = Modifier.height(controlHeight + 4.dp)
                        .widthIn(min = 40.dp)
                        .semantics {
                            contentDescription =
                                "通道 ${info.channel + 1} 独奏" +
                                    if (solo) "（已独奏）" else ""
                        }
                )
            }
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
                    .height(controlHeight + 6.dp)
                    .semantics {
                        contentDescription =
                            "通道 ${info.channel + 1} 音色，当前 ${sound.label}"
                    },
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
                onDismissRequest = { dropdownExpanded = false },
                shape = RoundedCornerShape(16.dp)
            ) {
                Sound.values().forEach { candidate ->
                    val isChosen = candidate == sound
                    DropdownMenuItem(
                        text = {
                            Text(
                                text = (if (isChosen) "✓ " else "　 ") + if (
                                    candidate == Sound.DRUMS
                                ) {
                                    "${candidate.label}（${candidate.id}）"
                                } else {
                                    "${candidate.label}（${candidate.id}，基准 ${candidate.base}）"
                                },
                                fontWeight = if (isChosen) {
                                    FontWeight.Bold
                                } else {
                                    FontWeight.Normal
                                }
                            )
                        },
                        onClick = {
                            dropdownExpanded = false
                            onSoundChange(candidate)
                        },
                        colors = MenuDefaults.itemColors(
                            textColor = if (isChosen) {
                                MaterialTheme.colorScheme.onSecondaryContainer
                            } else {
                                MaterialTheme.colorScheme.onSurface
                            }
                        ),
                        modifier = Modifier.background(
                            if (isChosen) {
                                MaterialTheme.colorScheme.secondaryContainer
                            } else {
                                Color.Transparent
                            },
                            RoundedCornerShape(12.dp)
                        )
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
                onValueChangeFinished = onVolumeChangeFinished,
                valueRange = 0f..1f,
                modifier = Modifier.weight(1f).height(controlHeight + 4.dp)
                    .semantics {
                        contentDescription =
                            "通道 ${info.channel + 1} 音量 ${(volume * 100).roundToInt()}%"
                    }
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
            // inversePrimary 在浅色是浅紫、深色是深紫，画在 surface 上都看不清；
            // 铃铛改用 inverseSurface（浅色深、深色浅）保证两色都醒目。
            Sound.BELL to colorScheme.inverseSurface,
            Sound.DRUMS to colorScheme.onSurfaceVariant
        )
    }

    Canvas(
        modifier = modifier
            .onSizeChanged { newSize ->
                timeline.laneWidthPx = newSize.width.toFloat()
                // 旋转/分屏改变 lane 宽度后钳制偏移，避免停在空白区。
                timeline.offsetPx = clampTimelineOffset(
                    timeline.offsetPx, timeline.pxPerTick, totalTicks,
                    timeline.laneWidthPx,
                )
            }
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
                shape = RoundedCornerShape(14.dp),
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
                    // 当前曲目卡底色 primaryContainer，文字配 onPrimaryContainer；
                    // 沿用 onSurface/onSurfaceVariant 在动态取色下会糊。
                    val isCurrent = entry.displayName == currentName
                    Text(
                        text = entry.displayName,
                        style = MaterialTheme.typography.bodyMedium,
                        fontWeight = FontWeight.Medium,
                        color = if (isCurrent) {
                            MaterialTheme.colorScheme.onPrimaryContainer
                        } else {
                            MaterialTheme.colorScheme.onSurface
                        },
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis
                    )
                    Text(
                        text = "${entry.channelCount} 通道 · ${entry.noteCount} 音 · " +
                            formatSeconds(entry.durationSec),
                        style = MaterialTheme.typography.bodySmall,
                        color = if (isCurrent) {
                            MaterialTheme.colorScheme.onPrimaryContainer
                        } else {
                            MaterialTheme.colorScheme.onSurfaceVariant
                        }
                    )
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        TextButton(
                            onClick = { onOpen(entry) },
                            contentPadding = PaddingValues(horizontal = 8.dp),
                            modifier = Modifier.heightIn(min = 40.dp).semantics {
                                contentDescription = "打开曲目 ${entry.displayName}"
                            }
                        ) { Text("打开") }
                        TextButton(
                            onClick = { onRemove(entry) },
                            contentPadding = PaddingValues(horizontal = 8.dp),
                            modifier = Modifier.heightIn(min = 40.dp).semantics {
                                contentDescription = "删除曲目 ${entry.displayName}"
                            }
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
                    text = if (record.path.isNotBlank()) {
                        record.kindLabel + " · " + record.path
                    } else {
                        record.kindLabel
                    },
                    style = MaterialTheme.typography.labelSmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis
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

private fun commandStyleLabel(style: CommandStyle): String = when (style) {
    CommandStyle.FOLLOW -> "跟随导出格式（默认）"
    CommandStyle.NETEASE -> "网易旧语法"
    CommandStyle.INTERNATIONAL -> "国际版新语法"
}

/** 背包格标注：0..8 为快捷栏第 1..9 格，9..35 为背包第 1..27 格。 */
private fun presetSlotLabel(slot: Int): String {
    val safeSlot = slot.coerceIn(0, 35)
    return if (safeSlot < 9) {
        "快捷栏第 ${safeSlot + 1} 格"
    } else {
        "背包第 ${safeSlot - 8} 格（总第 ${safeSlot + 1} 格）"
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
    commandStyle: CommandStyle,
    onCommandStyleChange: (CommandStyle) -> Unit,
    inventoryPreset: InventoryPreset,
    onInventoryPresetChange: (InventoryPreset) -> Unit,
    transpose: Int,
    onTransposeChange: (Int) -> Unit,
    onTransposeFinished: () -> Unit = {},
    speed: Float,
    onSpeedChange: (Float) -> Unit,
    onSpeedFinished: () -> Unit = {},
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
                onDismissRequest = { formatExpanded = false },
                shape = RoundedCornerShape(16.dp)
            ) {
                ExportKind.values().forEach { candidate ->
                    val isChosen = candidate == exportFormat
                    DropdownMenuItem(
                        text = {
                            Text(
                                text = (if (isChosen) "✓ " else "　 ") + candidate.label,
                                fontWeight = if (isChosen) {
                                    FontWeight.Bold
                                } else {
                                    FontWeight.Normal
                                }
                            )
                        },
                        onClick = {
                            formatExpanded = false
                            onFormatChange(candidate)
                        },
                        colors = MenuDefaults.itemColors(
                            textColor = if (isChosen) {
                                MaterialTheme.colorScheme.onSecondaryContainer
                            } else {
                                MaterialTheme.colorScheme.onSurface
                            }
                        ),
                        modifier = Modifier.background(
                            if (isChosen) {
                                MaterialTheme.colorScheme.secondaryContainer
                            } else {
                                Color.Transparent
                            },
                            RoundedCornerShape(12.dp)
                        )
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

        // ---- 命令样式 ----
        PanelSectionLabel("命令样式")
        var styleExpanded by remember { mutableStateOf(false) }
        ExposedDropdownMenuBox(
            expanded = styleExpanded,
            onExpandedChange = { newExpanded -> styleExpanded = newExpanded }
        ) {
            OutlinedButton(
                onClick = { styleExpanded = true },
                modifier = Modifier.menuAnchor().fillMaxWidth()
            ) {
                Text(
                    text = commandStyleLabel(commandStyle),
                    modifier = Modifier.weight(1f),
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis
                )
                ExposedDropdownMenuDefaults.TrailingIcon(expanded = styleExpanded)
            }
            ExposedDropdownMenu(
                expanded = styleExpanded,
                onDismissRequest = { styleExpanded = false },
                shape = RoundedCornerShape(16.dp)
            ) {
                CommandStyle.values().forEach { candidate ->
                    val isChosen = candidate == commandStyle
                    DropdownMenuItem(
                        text = {
                            Text(
                                text = (if (isChosen) "✓ " else "　 ") +
                                    commandStyleLabel(candidate),
                                fontWeight = if (isChosen) {
                                    FontWeight.Bold
                                } else {
                                    FontWeight.Normal
                                }
                            )
                        },
                        onClick = {
                            styleExpanded = false
                            onCommandStyleChange(candidate)
                        },
                        colors = MenuDefaults.itemColors(
                            textColor = if (isChosen) {
                                MaterialTheme.colorScheme.onSecondaryContainer
                            } else {
                                MaterialTheme.colorScheme.onSurface
                            }
                        ),
                        modifier = Modifier.background(
                            if (isChosen) {
                                MaterialTheme.colorScheme.secondaryContainer
                            } else {
                                Color.Transparent
                            },
                            RoundedCornerShape(12.dp)
                        )
                    )
                }
            }
        }
        Text(
            text = when (commandStyle) {
                CommandStyle.FOLLOW ->
                    "国际版存档用新语法，其余格式用网易旧语法。"
                CommandStyle.NETEASE ->
                    "网易版及同内核版本选这个（execute @a ~~~ playsound），真机已验证能响。"
                CommandStyle.INTERNATIONAL ->
                    "仅真正的新版国际版选这个（execute as @a at @s run），同内核版本会语法错误没声音。"
            },
            style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant
        )

        // ---- 背包预置方块 ----
        PanelSectionLabel("背包预置方块")
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            Text(
                text = "导出时把隐藏方块放进背包",
                style = MaterialTheme.typography.bodyMedium,
                modifier = Modifier.weight(1f)
            )
            Switch(
                checked = inventoryPreset.enabled,
                onCheckedChange = { enabled ->
                    onInventoryPresetChange(
                        inventoryPreset.copy(enabled = enabled)
                    )
                }
            )
        }
        Text(
            text = "平坦地图、国际版存档与注入副本生效，进游戏背包里就有；" +
                ".mcstructure 结构文件本身没有背包，不生效。" +
                "注入副本会替换原存档该格的物品。",
            style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant
        )
        if (inventoryPreset.enabled) {
            // 方块类型下拉（同命令样式款：选中项打勾加胶囊底色）
            var blockExpanded by remember { mutableStateOf(false) }
            val currentBlockLabel = HIDDEN_BLOCK_PRESETS
                .firstOrNull { it.first == inventoryPreset.blockId }?.second
                ?: inventoryPreset.blockId
            ExposedDropdownMenuBox(
                expanded = blockExpanded,
                onExpandedChange = { newExpanded -> blockExpanded = newExpanded }
            ) {
                OutlinedButton(
                    onClick = { blockExpanded = true },
                    modifier = Modifier.menuAnchor().fillMaxWidth()
                ) {
                    Text(
                        text = currentBlockLabel,
                        modifier = Modifier.weight(1f),
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis
                    )
                    ExposedDropdownMenuDefaults.TrailingIcon(expanded = blockExpanded)
                }
                ExposedDropdownMenu(
                    expanded = blockExpanded,
                    onDismissRequest = { blockExpanded = false },
                    shape = RoundedCornerShape(16.dp)
                ) {
                    HIDDEN_BLOCK_PRESETS.forEach { (blockId, blockLabel) ->
                        val isChosen = blockId == inventoryPreset.blockId
                        DropdownMenuItem(
                            text = {
                                Text(
                                    text = (if (isChosen) "✓ " else "　 ") + blockLabel,
                                    fontWeight = if (isChosen) {
                                        FontWeight.Bold
                                    } else {
                                        FontWeight.Normal
                                    }
                                )
                            },
                            onClick = {
                                blockExpanded = false
                                onInventoryPresetChange(
                                    inventoryPreset.copy(blockId = blockId)
                                )
                            },
                            colors = MenuDefaults.itemColors(
                                textColor = if (isChosen) {
                                    MaterialTheme.colorScheme.onSecondaryContainer
                                } else {
                                    MaterialTheme.colorScheme.onSurface
                                }
                            ),
                            modifier = Modifier.background(
                                if (isChosen) {
                                    MaterialTheme.colorScheme.secondaryContainer
                                } else {
                                    Color.Transparent
                                },
                                RoundedCornerShape(12.dp)
                            )
                        )
                    }
                }
            }
            // 格子：先分快捷栏/背包，再下拉选第几格
            val inHotbar = inventoryPreset.slot.coerceIn(0, 35) < 9
            SingleChoiceSegmentedButtonRow(modifier = Modifier.fillMaxWidth()) {
                SegmentedButton(
                    selected = inHotbar,
                    onClick = {
                        if (!inHotbar) {
                            onInventoryPresetChange(
                                inventoryPreset.copy(slot = 0)
                            )
                        }
                    },
                    shape = SegmentedButtonDefaults.itemShape(index = 0, count = 2)
                ) { Text("快捷栏") }
                SegmentedButton(
                    selected = !inHotbar,
                    onClick = {
                        if (inHotbar) {
                            onInventoryPresetChange(
                                inventoryPreset.copy(slot = 9)
                            )
                        }
                    },
                    shape = SegmentedButtonDefaults.itemShape(index = 1, count = 2)
                ) { Text("背包") }
            }
            var slotExpanded by remember { mutableStateOf(false) }
            ExposedDropdownMenuBox(
                expanded = slotExpanded,
                onExpandedChange = { newExpanded -> slotExpanded = newExpanded }
            ) {
                OutlinedButton(
                    onClick = { slotExpanded = true },
                    modifier = Modifier.menuAnchor().fillMaxWidth()
                ) {
                    Text(
                        text = presetSlotLabel(inventoryPreset.slot),
                        modifier = Modifier.weight(1f),
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis
                    )
                    ExposedDropdownMenuDefaults.TrailingIcon(expanded = slotExpanded)
                }
                ExposedDropdownMenu(
                    expanded = slotExpanded,
                    onDismissRequest = { slotExpanded = false },
                    shape = RoundedCornerShape(16.dp)
                ) {
                    val slotOptions = if (inHotbar) 0..8 else 9..35
                    slotOptions.forEach { candidate ->
                        val isChosen = candidate == inventoryPreset.slot
                        DropdownMenuItem(
                            text = {
                                Text(
                                    text = (if (isChosen) "✓ " else "　 ") +
                                        presetSlotLabel(candidate),
                                    fontWeight = if (isChosen) {
                                        FontWeight.Bold
                                    } else {
                                        FontWeight.Normal
                                    }
                                )
                            },
                            onClick = {
                                slotExpanded = false
                                onInventoryPresetChange(
                                    inventoryPreset.copy(slot = candidate)
                                )
                            },
                            colors = MenuDefaults.itemColors(
                                textColor = if (isChosen) {
                                    MaterialTheme.colorScheme.onSecondaryContainer
                                } else {
                                    MaterialTheme.colorScheme.onSurface
                                }
                            ),
                            modifier = Modifier.background(
                                if (isChosen) {
                                    MaterialTheme.colorScheme.secondaryContainer
                                } else {
                                    Color.Transparent
                                },
                                RoundedCornerShape(12.dp)
                            )
                        )
                    }
                }
            }
            // 数量分段
            Text(
                text = "数量",
                style = MaterialTheme.typography.labelLarge,
                color = MaterialTheme.colorScheme.onSurfaceVariant
            )
            SingleChoiceSegmentedButtonRow(modifier = Modifier.fillMaxWidth()) {
                SegmentedButton(
                    selected = inventoryPreset.count == 1,
                    onClick = {
                        onInventoryPresetChange(
                            inventoryPreset.copy(count = 1)
                        )
                    },
                    shape = SegmentedButtonDefaults.itemShape(index = 0, count = 3)
                ) { Text("1") }
                SegmentedButton(
                    selected = inventoryPreset.count == 16,
                    onClick = {
                        onInventoryPresetChange(
                            inventoryPreset.copy(count = 16)
                        )
                    },
                    shape = SegmentedButtonDefaults.itemShape(index = 1, count = 3)
                ) { Text("16") }
                SegmentedButton(
                    selected = inventoryPreset.count == 64,
                    onClick = {
                        onInventoryPresetChange(
                            inventoryPreset.copy(count = 64)
                        )
                    },
                    shape = SegmentedButtonDefaults.itemShape(index = 2, count = 3)
                ) { Text("64") }
            }
            if (inventoryPreset.blockId == "minecraft:structure_block") {
                OutlinedTextField(
                    value = inventoryPreset.structureName,
                    onValueChange = { newName ->
                        onInventoryPresetChange(
                            inventoryPreset.copy(structureName = newName)
                        )
                    },
                    label = { Text("结构方块预设结构名") },
                    placeholder = {
                        Text(structureName.ifBlank { DEFAULT_STRUCTURE_NAME })
                    },
                    supportingText = {
                        Text("已预设为加载模式并填好塔尺寸；留空跟随当前结构名。")
                    },
                    singleLine = true,
                    modifier = Modifier.fillMaxWidth()
                )
            }
        }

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
                onValueChangeFinished = onTransposeFinished,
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
                onValueChangeFinished = onSpeedFinished,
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
                Text(
                    text = "自动",
                    style = MaterialTheme.typography.labelMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
                Switch(
                    checked = !sideManual,
                    onCheckedChange = { autoOn ->
                        if (autoOn) onSideAuto()
                    }
                )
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
            shape = RoundedCornerShape(14.dp),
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
    val cleaned = rawName.trim()
        .replace(Regex("[\\\\/:*?\"<>|]"), "_")
        .trim('.', ' ')
    // 歌名超长时截断到 60 字，避免初始文件名超过文件系统 255 字节上限。
    val truncated = if (cleaned.length > 60) cleaned.take(60).trim('.', ' ') else cleaned
    return truncated.ifBlank { fallback }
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
