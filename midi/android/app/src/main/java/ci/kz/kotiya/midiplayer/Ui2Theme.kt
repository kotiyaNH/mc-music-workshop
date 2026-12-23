package ci.kz.kotiya.midiplayer

import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.State
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.compositionLocalOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.RoundRect
import androidx.compose.ui.graphics.BlurEffect
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.TileMode
import androidx.compose.ui.graphics.drawscope.clipPath
import androidx.compose.ui.graphics.drawscope.withTransform
import androidx.compose.ui.graphics.layer.GraphicsLayer
import androidx.compose.ui.graphics.layer.drawLayer
import androidx.compose.ui.graphics.rememberGraphicsLayer
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.layout.positionInRoot
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import kotlin.math.roundToInt
import android.Manifest
import android.app.Activity
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Paint
import android.net.Uri
import android.os.Build
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.SystemBarStyle
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.core.animateIntOffsetAsState
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.CubicBezierEasing
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.gestures.detectDragGestures
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.gestures.detectVerticalDragGestures
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.Download
import androidx.compose.material.icons.filled.Piano
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.ListItem
import androidx.compose.material3.ListItemDefaults
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.RadioButton
import androidx.compose.material3.Shapes
import androidx.compose.material3.Slider
import androidx.compose.material3.SliderDefaults
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableDoubleStateOf
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.withFrameMillis
import androidx.compose.ui.Alignment
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.drawscope.drawIntoCanvas
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.PointerInputChange
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.TransformOrigin
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.layout
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.layout.positionInParent
import androidx.compose.ui.zIndex
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Popup
import androidx.compose.ui.window.PopupProperties
import androidx.core.content.ContextCompat
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.coroutines.withContext
import java.util.Locale
import kotlin.math.cos
import kotlin.math.abs
import kotlin.math.floor
import kotlin.math.sin
import kotlin.math.log10
import kotlin.math.max
import kotlin.math.min

// 从 MainActivity.kt 原样抽出（安卓集成 C）：WinPalette/WinDarkPalette/
// WinLightPalette/Win/WinRadius/ThemeMode/winGlassBackdrop 及其直接依赖
// （WIN_PRESS_SCALE/LocalWinVisible/rememberPositionState/WinBackdrop/
// winBackdropBlur/WinId）。唯一改动：WinDarkPalette/WinLightPalette 由
// private 改 internal——旧 AppTheme（随 MainActivity 删除）是唯一给
// Win.palette 赋值处，private 会让新壳无法切浅色。逻辑与签名未改。
// 依赖：DesktopStore.config.blurPercent（DesktopPrefs.kt）、
// ci.kz.kotiya.midiplayer.core2.CorePlayer.positionFlow（rememberPositionState）。不依赖 GridBackground：
// 桌面采样层由 WinBackdrop.layer 持有、录制方在旧 Desktop/MainActivity，
// 新壳须把桌面层录入 WinBackdrop.layer 并维护 dirty/version，
// 否则 winGlassBackdrop 采不到源、只剩底色（见 WinBackdrop 注释）。

// 黑白灰设计语言（与 iOS 对齐）：全界面中性灰阶，白色只给主操作
// （播放键/选中态），状态色（危险/静音/电平过载/播放头）克制保留。
// Win 的每个颜色都委托到当前
// palette 状态，切换深浅时读过颜色的组件自动重组；文字对比度
// 主文字 ≥7:1、次级 ≥4.5:1（深浅两套都验算过）。
internal data class WinPalette(
    val isDark: Boolean,
    val titleBar: Color,
    val menuBar: Color,
    val toolBar: Color,
    val panel: Color,
    val panelHigh: Color,
    val buttonBg: Color,
    val buttonBorder: Color,
    val border: Color,
    val textMain: Color,
    val textDim: Color,
    val textDisabled: Color,
    val displayBg: Color,
    val displayText: Color,
    val accent: Color,
    val accentBright: Color,
    val selectedBg: Color,
    val selectedFg: Color,
    val lyricBg: Color,
    val lyricFg: Color,
    val closeHover: Color,
    val laneEven: Color,
    val laneOdd: Color,
    val gridLine: Color,
    val rollWhiteRow: Color,
    val rollBlackRow: Color,
    val keyWhite: Color,
    val keyBlack: Color,
    val keyLabel: Color,
    val playhead: Color,
    val green: Color,
    val greenSoft: Color,
)

internal val WinDarkPalette = WinPalette(
    // 深色：纯深黑中性灰阶，accent 近白 #F2F2F2（主操作/选中）
    isDark = true,
    titleBar = Color(0xFF1E1E1E),
    menuBar = Color(0xFF1E1E1E),
    toolBar = Color(0xFF262626),
    // 玻璃胶囊（26.3.0）：半透明填充浮在环境光背景上，
    // 层级靠透明度与顶部高光，无硬边框
    panel = Color.White.copy(alpha = 0.10f),
    panelHigh = Color.White.copy(alpha = 0.14f),
    buttonBg = Color.White.copy(alpha = 0.10f),
    buttonBorder = Color.White.copy(alpha = 0.22f),
    border = Color.White.copy(alpha = 0.20f),
    textMain = Color(0xFFF2F2F2),
    textDim = Color(0xFFB8B8B8),
    textDisabled = Color(0xFF8A8A8A),
    displayBg = Color(0xFF141414),
    displayText = Color(0xFFF2F2F2),
    accent = Color(0xFFF2F2F2),
    accentBright = Color(0xFFFFFFFF),
    selectedBg = Color(0xFF333333),
    selectedFg = Color(0xFFF2F2F2),
    lyricBg = Color(0xFF262626),
    lyricFg = Color(0xFFD8D8D8),
    closeHover = Color(0xFFA94F63),
    laneEven = Color(0xFF242424),
    laneOdd = Color(0xFF1C1C1C),
    gridLine = Color(0xFF3A3A3A),
    // 黑键行提亮（26.4.0）：纯黑与窗口底糊成一片，抬到
    // #17171B、白键行同步抬到 #1F1F24 保明暗差
    rollWhiteRow = Color(0xFF2C2C2C),
    rollBlackRow = Color(0xFF222222),
    keyWhite = Color(0xFFF2F2F2),
    keyBlack = Color(0xFF1E1E1E),
    keyLabel = Color(0xFF8A8A8A),
    playhead = Color(0xFFE8A09A),
    // 绿色点缀（v2.0.12 模块化）：只给状态点/选中/已覆盖，无绿框无光晕
    green = Color(0xFF3DDC84),
    greenSoft = Color.White.copy(alpha = 0.16f), // 选中浅灰（26.3.8 黑白灰，绿只作状态点）
)

internal val WinLightPalette = WinPalette(
    // 浅色：黑白灰反转，白底 + 近黑 accent（主操作/选中黑底白字）
    isDark = false,
    // 浅色层级（26.4.0）：旧版 panel/button 都是白半透明叠白底，
    // 层级几乎看不见；按钮改黑 5.5% 压暗、面板白更实、边框加深
    titleBar = Color(0xFFF2F2F5),
    menuBar = Color(0xFFECECF0),
    toolBar = Color(0xFFF2F2F5),
    panel = Color.White.copy(alpha = 0.62f),
    panelHigh = Color.White.copy(alpha = 0.80f),
    buttonBg = Color.Black.copy(alpha = 0.055f),
    buttonBorder = Color.Black.copy(alpha = 0.13f),
    border = Color.Black.copy(alpha = 0.11f),
    textMain = Color(0xFF111111),
    textDim = Color(0xFF555555),
    textDisabled = Color(0xFF8A8A8A),
    displayBg = Color(0xFFF0F0F0),
    displayText = Color(0xFF111111),
    accent = Color(0xFF111111),
    accentBright = Color(0xFF000000),
    selectedBg = Color(0xFFDEDEE4),
    selectedFg = Color(0xFF111111),
    lyricBg = Color(0xFFF7F7F7),
    lyricFg = Color(0xFF333333),
    closeHover = Color(0xFFA94F63),
    laneEven = Color(0xFFFFFFFF),
    laneOdd = Color(0xFFF7F7F7),
    gridLine = Color(0xFFE6E6E6),
    rollWhiteRow = Color(0xFFFFFFFF),
    rollBlackRow = Color(0xFFE7E7EC),
    keyWhite = Color(0xFFFFFFFF),
    keyBlack = Color(0xFF222222),
    keyLabel = Color(0xFF777777),
    playhead = Color(0xFFC65B5B),
    green = Color(0xFF1E9E57),
    greenSoft = Color.Black.copy(alpha = 0.10f),
)

internal object Win {
    var palette by mutableStateOf(WinDarkPalette)
    val isDark: Boolean get() = palette.isDark
    val TitleBar: Color get() = palette.titleBar
    val MenuBar: Color get() = palette.menuBar
    val ToolBar: Color get() = palette.toolBar
    val Panel: Color get() = palette.panel
    val PanelHigh: Color get() = palette.panelHigh
    val ButtonBg: Color get() = palette.buttonBg
    val ButtonBorder: Color get() = palette.buttonBorder
    val Border: Color get() = palette.border
    val TextMain: Color get() = palette.textMain
    val TextDim: Color get() = palette.textDim
    val TextDisabled: Color get() = palette.textDisabled
    val DisplayBg: Color get() = palette.displayBg
    val DisplayText: Color get() = palette.displayText
    val Accent: Color get() = palette.accent
    val AccentBright: Color get() = palette.accentBright
    val SelectedBg: Color get() = palette.selectedBg
    val SelectedFg: Color get() = palette.selectedFg
    val LyricBg: Color get() = palette.lyricBg
    val LyricFg: Color get() = palette.lyricFg
    val CloseHover: Color get() = palette.closeHover
    val LaneEven: Color get() = palette.laneEven
    val LaneOdd: Color get() = palette.laneOdd
    val GridLine: Color get() = palette.gridLine
    val RollWhiteRow: Color get() = palette.rollWhiteRow
    val RollBlackRow: Color get() = palette.rollBlackRow
    val KeyWhite: Color get() = palette.keyWhite
    val KeyBlack: Color get() = palette.keyBlack
    val KeyLabel: Color get() = palette.keyLabel
    val Playhead: Color get() = palette.playhead
    val Green: Color get() = palette.green
    val GreenSoft: Color get() = palette.greenSoft
    /** 玻璃填充/顶部高光（26.3.0）：深色白玻璃、浅色白玻璃更实。 */
    val GlassFill: Color
        get() = if (isDark) Color.White.copy(alpha = 0.12f)
                else Color.Black.copy(alpha = 0.06f)
    val GlassHighlight: Color
        get() = if (isDark) Color.White.copy(alpha = 0.22f)
                else Color.Black.copy(alpha = 0.10f)
    /** 窗口毛玻璃（真 backdrop）：底色 alpha 随模糊强度
     *  映射 0.90-(blur/30)*0.05（默认 12%→0.88，
     *  30%→0.85 下限），滑杆越大玻璃越透、采样模糊越
     *  明显。26.4.5 的 0.58~0.78 太透：采样层当时只有
     *  桌面，下层窗口文字锐利透出叠字。现采样层含全部
     *  下层窗口（见 WinBackdrop.windowLayers），下层先
     *  被真模糊成色块；底色再兜底 ≥85%，即使某机型
     *  RenderEffect 没画出来，下层文字也只剩 ≤15%
     *  对比、不可读，模糊色块仍透得出。模糊 0% 真关：
     *  不画模糊层且底色 94%；API <31 无 RenderEffect，
     *  底色 92%。 */
    val WindowGlass: Color
        get() {
            val blur = DesktopStore.config.blurPercent
            val a = when {
                blur <= 0f -> 0.94f
                android.os.Build.VERSION.SDK_INT >= 31 ->
                    0.88f - (blur.coerceIn(0f, 30f) / 30f) * 0.08f
                else -> 0.92f
            }
            return if (isDark) Color(0xFF1A1A1A).copy(alpha = a)
            else Color.White.copy(alpha = a)
        }
    /** 模块卡填充：60% 不透明，与 ≥85% 窗口底叠加后
     *  约 94% 覆盖，卡内文字对比保可读，卡间隙仍透出
     *  采样模糊色块。26.4.5 的 45% 叠 0.58~0.78 窗口
     *  底太透，下层文字透进卡内叠字。 */
    val CardFill: Color
        get() = if (isDark) Color(0xFF2E2E2E).copy(alpha = 0.42f)
                else Color.White.copy(alpha = 0.55f)
    /** 选中态底（26.4.0 合并）：全界面选中只用这一档中性灰，
     *  GreenSoft 仅作旧名保留给工坊面板，值与此一致。 */
    val SelectedSoft: Color get() = palette.greenSoft
    /** 悬浮条玻璃（任务栏/菜单栏/工具栏/桌面小部件）：
     *  88% 不透明，浮在桌面/窗口之上保文字对比（无真
     *  模糊层可用，旧 78% 下层文字透出叠字）。 */
    val BarGlass: Color
        get() = if (isDark) Color(0xFF242424).copy(alpha = 0.62f)
                else Color.White.copy(alpha = 0.72f)
    /** 对话框/菜单玻璃：90% 不透明，透一点底色有玻璃感又不糊字。 */
    val DialogGlass: Color
        get() {
            // 对话框是独立窗口，采不到主窗口桌面采样层（真
            // 模糊只给窗内表面，见 winGlassBackdrop），这里
            // 只让底色随模糊强度变透 0.90→0.82 保持语义
            // 一致；API <31 / 模糊关时 92% 半透明降级保可读。
            val blur = DesktopStore.config.blurPercent
            val a = if (blur > 0f &&
                android.os.Build.VERSION.SDK_INT >= 31
            ) {
                0.90f - (blur.coerceIn(0f, 30f) / 30f) * 0.08f
            } else {
                0.92f
            }
            return if (isDark) Color(0xFF242424).copy(alpha = a)
            else Color.White.copy(alpha = a)
        }
    /** 主操作底上的文字：深色近白底配近黑字、浅色近黑底配白字。 */
    val OnAccent: Color get() = if (isDark) Color(0xFF0A0A0A) else Color.White
    /** 危险/关闭红字：深色提亮保证黑底可读，浅色走调色板。 */
    val Danger: Color get() = if (isDark) Color(0xFFF2A9B8) else palette.closeHover
}



/** 圆角五档标尺（26.4.0）：窗 20 / 卡 26 / 内 14 / 小 10 / 胶囊 50%。
 *  新代码一律引用这里，旧散值逐步归档（12/15/16/18 已并入内/窗）。 */
internal object WinRadius {
    const val WindowDp = 24f
    const val CardDp = 28f
    const val InnerDp = 20f
    const val SmallDp = 10f
    val Window = RoundedCornerShape(24.dp)
    val Card = RoundedCornerShape(28.dp)
    val Inner = RoundedCornerShape(20.dp)
    val Small = RoundedCornerShape(10.dp)
    val Capsule = RoundedCornerShape(50)
}

/** 按压反馈统一（26.4.0）：所有可按控件缩到 0.96 回弹，
 *  不再 0.90/0.92/0.95/0.96 各写各的。 */
internal const val WIN_PRESS_SCALE = 0.96f

/**
 * 真背景模糊（真 backdrop）：桌面层（环境光背景 + 图标 +
 * 小部件）按需录入 GraphicsLayer；每个被上层窗口压住的
 * 窗口也把自身（玻璃底+边框+内容+非焦点压暗，不含自身
 * 模糊层与阴影）节流录入各自的 GraphicsLayer 并登记到
 * WinBackdrop.windowLayers。窗口背景录制时按 z 升序把
 * 桌面层 + 全部下层窗口层按各自几何叠好，再以
 * BlurEffect（RenderEffect，API 31+）整体模糊绘制，最后
 * 叠 ≥85% 的 WindowGlass 底色（见 Win.WindowGlass）：
 * 下层窗口文字先被模糊成不可读色块，底色再兜底遮挡。
 * 性能克制：没被压住的窗口不自录；自录至多约 150ms
 * 一次（几何/焦点变化立即录）；模糊层降采样录制、
 * 缓存命中不重录、拖动降半径+降采样（见 winBackdropBlur）。
 * API <31（minSdk 26）无 RenderEffect：不画模糊层，底色
 * 自动加深到 92%（见 Win.WindowGlass）。
 */
/** 窗口可见性（G 性能）：最小化/被上层窗口完全遮挡时为 false，
 *  内容里的帧时钟与进度订阅据此停跑，不再为看不见的窗口逐帧
 *  重绘/重组；桌面小部件被最大化窗口盖住时同样置 false。
 *  窗口外（进度行/任务栏/手机单页）默认 true。 */
internal val LocalWinVisible = compositionLocalOf { true }

/** 进度订阅下沉（G 性能）：只有真正需要进度的叶子组件调用；
 *  窗口不可见时不订阅 positionFlow，返回静态快照，还原/露出
 *  时重新订阅并立即拿到当前进度。 */
@Composable
internal fun rememberPositionState(): State<Double> =
    if (LocalWinVisible.current) {
        ci.kz.kotiya.midiplayer.core2.CorePlayer.positionFlow.collectAsState()
    } else {
        remember { mutableStateOf(ci.kz.kotiya.midiplayer.core2.CorePlayer.positionFlow.value) }
    }

internal object WinBackdrop {
    var layer: GraphicsLayer? = null
    /** 桌面层内容变化标记（图标/小部件/主题）：按需重录，
     *  静态桌面不每帧重录。snapshot state，draw 阶段读它
     *  即可在变化时自动失效重绘。 */
    val dirty = androidx.compose.runtime.mutableStateOf(true)
    /** 桌面层录制版本：窗口模糊缓存按版本失效（桌面先画
     *  清 dirty，窗口靠版本号感知内容已换）。26.4.0 改
     *  snapshot state：旧版普通 var，窗口 draw 阶段读不到
     *  变化通知，桌面换内容后模糊层留旧影子不刷新。 */
    val version = androidx.compose.runtime.mutableStateOf(0)
    var recordedW = 0
    var recordedH = 0
    /** 桌面区在屏幕中的顶部偏移（dp，layout 阶段写入）：
     *  开始菜单等桌面外浮层算模糊采样偏移时要扣掉它，
     *  否则采样位置整体下移一个菜单栏+工具栏的高度。 */
    var desktopTopDp = 0f
    var desktopLeftDp = 0f

    /** 单个窗口的自录采样层登记：layer 为窗口自身渲染
     *  （玻璃底+边框+内容+非焦点压暗），几何为录制时
     *  显示几何（dp，桌面坐标系），与 layer 尺寸成对，
     *  上层窗口采样时按此几何平移绘制。仅主线程
     *  组合/绘制阶段读写。 */
    internal class WinLayerEntry(var layer: GraphicsLayer) {
        var z: Int = 0
        var visible: Boolean = false
        var recorded: Boolean = false
        var focused: Boolean = false
        var xDp: Float = 0f
        var yDp: Float = 0f
        var wDp: Float = 0f
        var hDp: Float = 0f
        var lastRecordMs: Long = 0L
    }

    /** 全部已打开窗口的自录层（key=窗口种类）：上层
     *  窗口模糊采样时取 z 更低且可见、已录制的条目
     *  按 z 升序叠在桌面层之上。 */
    val windowLayers = mutableMapOf<WinId, WinLayerEntry>()

    /** 窗口堆叠版本：任一窗口自录完成、z/可见性变化
     *  或注销时递增；上层窗口在 draw 阶段读它，变化即
     *  失效重绘并按缓存比对决定是否重录模糊层。只在
     *  draw 阶段读、组合/绘制阶段写，不触发重组。 */
    val stackVersion = androidx.compose.runtime.mutableStateOf(0)
}

@Composable
internal fun Modifier.winBackdropBlur(
    offsetXDp: () -> Float,
    offsetYDp: () -> Float,
    cornerDp: Float,
    // G 性能：非聚焦窗口不重录（只重绘已录图层，聚焦时按
    // 缓存比对自动补录一次）；拖动中降半径+降采样+偏移量化
    focused: Boolean = true,
    dragging: () -> Boolean = { false },
    // 真 backdrop：只采样 z 低于 belowZ 的下层窗口层
    // （selfId 再排除自身防 z 重复时自采样递归）；
    // 开始菜单等桌面外浮层不传，维持只采桌面+高不透明底
    belowZ: Int = Int.MIN_VALUE,
    selfId: WinId? = null,
): Modifier {
    // remember 槽位必须无条件建：旧版 API/模糊开关早退在
    // remember 之前，开关模糊时槽位结构变化会串位后续状态。
    val blurLayer = rememberGraphicsLayer()
    // blurLayer 缓存：几何/半径/采样没变且桌面与下层堆叠
    // 没变就不重录，只重绘已录图层。
    // cache: ox/oy/w/h/radius/桌面版本/scale/堆叠版本/belowZ
    val cache = remember { FloatArray(9) { Float.NaN } }
    // 裁剪 Path 预分配复用：尺寸/圆角没变不重建、不分配
    val clip = remember { Path() }
    val clipGeom = remember { FloatArray(3) { Float.NaN } }
    // API <31 无 RenderEffect：降级半透明（WindowGlass/
    // DialogGlass 底色自动加深到 92%），不画模糊层。
    if (android.os.Build.VERSION.SDK_INT < 31) return this
    // 模糊 0% 真关：不录制、不绘制
    val blurPercent = DesktopStore.config.blurPercent
        .takeIf { it.isFinite() }?.coerceIn(0f, 30f) ?: 0f
    if (blurPercent <= 0f) return this
    return this.drawBehind {
        val source = WinBackdrop.layer ?: return@drawBehind
        val isDragging = dragging()
        // 半径语义（26.4.6 与设置滑杆统一）：percent 0-30
        // 线性映射半径 dp = percent * 1.2（12%→14.4dp 与旧
        // 默认观感一致，30%→36dp），全程连续可感。旧版
        // min(40px, percent*2.2*density) 在 density≥2 时
        // percent≥7 就封顶，滑杆大半程只变透不变糊。
        // 拖动中半径降到 40%（下限 8px、不超全半径）：
        // 移动中糊一点无感，采样面积随半径平方降。
        val fullRadius = blurPercent * 1.2f * density
        val radius = if (isDragging) {
            minOf(fullRadius, maxOf(8f, fullRadius * 0.4f))
        } else {
            fullRadius
        }
        // 录制降采样：静止 0.5（像素减 3/4），拖动 0.25 再减 3/4
        val recordScale = if (isDragging) 0.25f else 0.5f
        val cornerPx = cornerDp * density
        if (clipGeom[0] != size.width || clipGeom[1] != size.height ||
            clipGeom[2] != cornerPx
        ) {
            clipGeom[0] = size.width
            clipGeom[1] = size.height
            clipGeom[2] = cornerPx
            clip.reset()
            clip.addRoundRect(
                RoundRect(
                    0f, 0f, size.width, size.height,
                    CornerRadius(cornerPx, cornerPx),
                ),
            )
        }
        clipPath(clip) {
            // 拖动中采样偏移量化到 16px 网格：模糊背景错位
            // ≤8px 无感，慢拖时多帧命中缓存免重录
            val rawOx = offsetXDp() * density
            val rawOy = offsetYDp() * density
            val ox = if (isDragging) {
                kotlin.math.round(rawOx / 16f) * 16f
            } else {
                rawOx
            }
            val oy = if (isDragging) {
                kotlin.math.round(rawOy / 16f) * 16f
            } else {
                rawOy
            }
            // draw 阶段读堆叠版本：下层窗口自录/z/可见性
            // 变化时本窗自动失效重绘，再按缓存决定重录
            val stackVer = WinBackdrop.stackVersion.value
            val sizeChanged = cache[2] != size.width ||
                cache[3] != size.height
            val stale = sizeChanged ||
                cache[5] != WinBackdrop.version.value.toFloat() ||
                cache[7] != stackVer.toFloat() ||
                cache[8] != belowZ.toFloat() ||
                kotlin.math.abs(cache[0] - ox) > 1f ||
                kotlin.math.abs(cache[1] - oy) > 1f ||
                cache[4] != radius || cache[6] != recordScale
            // 非聚焦不重录（尺寸变了除外：旧图层尺寸对不上会
            // 拉伸/裁切，必须补录）；桌面/下层堆叠换内容等
            // 聚焦后再按 stale 比对补录一次，不留永久旧影。
            // 非聚焦窗本身有压暗+≥85% 底，旧色块不叠字。
            if (stale && (focused || sizeChanged)) {
                cache[0] = ox; cache[1] = oy
                cache[2] = size.width; cache[3] = size.height
                cache[4] = radius
                cache[5] = WinBackdrop.version.value.toFloat()
                cache[6] = recordScale
                cache[7] = stackVer.toFloat()
                cache[8] = belowZ.toFloat()
                // BlurEffect 只在半径真变时新建，不逐帧分配
                // 图层按 recordScale 降采样录制、绘制时放大
                // 1/recordScale，半径须先乘 recordScale，
                // 否则实际模糊被放大 2~4 倍
                val scaledRadius = radius * recordScale
                blurLayer.renderEffect = BlurEffect(
                    scaledRadius, scaledRadius, TileMode.Clamp,
                )
                // 必须显式传 size（修模糊不生效）：record() 默认
                // size = layer.size = IntSize.Zero，带 RenderEffect
                // 的图层要离屏光栅化、按 size 开缓冲，0 尺寸 =
                // 整层模糊画不出来，只剩底色透出下层窗口。
                // size 按降采样后的窗口像素，绘制时再放大回去；
                // density/layoutDirection 同理传当前 DrawScope，
                // 默认 density=1 会让采样内容 dp 换算错位。
                // 本窗矩形（dp）须在录制前捕获：record lambda
                // 内的 size 是降采样尺寸，不能拿来算相交。
                val winXDp = ox / density
                val winYDp = oy / density
                val winWDp = size.width / density
                val winHDp = size.height / density
                val densityPx = density
                blurLayer.record(
                    density = this,
                    layoutDirection = layoutDirection,
                    size = IntSize(
                        (size.width * recordScale).roundToInt()
                            .coerceAtLeast(1),
                        (size.height * recordScale).roundToInt()
                            .coerceAtLeast(1),
                    ),
                ) {
                    withTransform({
                        scale(recordScale, recordScale, Offset.Zero)
                        translate(-ox, -oy)
                    }) {
                        drawLayer(source)
                        // 真 backdrop：下层窗口按 z 升序叠在
                        // 桌面之上一起模糊，下层文字糊成色块
                        // 而不是锐利透出。只叠与本窗相交的
                        // 可见已录层；下层自录不含其自身模糊
                        // 层，半透玻璃在此与桌面/更下层正确
                        // 合成后再整体模糊，无嵌套 RenderEffect。
                        if (belowZ != Int.MIN_VALUE) {
                            val lowers = WinBackdrop.windowLayers
                                .entries
                                .filter { (id, e) ->
                                    id != selfId && e.visible &&
                                        e.recorded && e.z < belowZ &&
                                        e.xDp < winXDp + winWDp &&
                                        e.xDp + e.wDp > winXDp &&
                                        e.yDp < winYDp + winHDp &&
                                        e.yDp + e.hDp > winYDp
                                }
                                .sortedBy { it.value.z }
                            for ((_, e) in lowers) {
                                withTransform({
                                    translate(
                                        e.xDp * densityPx,
                                        e.yDp * densityPx,
                                    )
                                }) {
                                    drawLayer(e.layer)
                                }
                            }
                        }
                    }
                }
            }
            // 按已录图层的实际采样倍率放大回窗口尺寸
            // （非聚焦跳过重录时倍率可能是旧值，必须用缓存的）
            val drawScale = 1f /
                (cache[6].takeIf { it > 0f } ?: recordScale)
            withTransform({ scale(drawScale, drawScale, Offset.Zero) }) {
                drawLayer(blurLayer)
            }
        }
    }
}

/**
 * 统一毛玻璃 backdrop（26.4.6）：窗内表面（模块卡等）用它
 * 接桌面采样层真模糊，不再只靠半透明 CardFill。自动量自己
 * 在根坐标系的位置换算采样偏移；偏移量化到 8dp 网格，
 * 拖窗时不逐帧重录每张卡（模糊背景错位 ≤4dp 无感）。
 * API <31 / 模糊 0% 时原样返回，靠调用方底色半透明降级。
 * 对话框是独立窗口采不到采样层，不用此组件（见 DialogGlass）。
 */
@Composable
internal fun Modifier.winGlassBackdrop(
    cornerDp: Float,
    focused: Boolean = true,
): Modifier {
    // remember 无条件建，开关模糊不串位后续状态
    var posPx by remember { mutableStateOf(Offset.Zero) }
    val density = LocalDensity.current.density
    if (android.os.Build.VERSION.SDK_INT < 31) return this
    val blurPercent = DesktopStore.config.blurPercent
        .takeIf { it.isFinite() }?.coerceIn(0f, 30f) ?: 0f
    if (blurPercent <= 0f) return this
    fun quantize(dp: Float): Float =
        kotlin.math.round(dp / 8f) * 8f
    return this
        .onGloballyPositioned { posPx = it.positionInRoot() }
        .winBackdropBlur(
            offsetXDp = {
                quantize(posPx.x / density -
                    WinBackdrop.desktopLeftDp)
            },
            offsetYDp = {
                quantize(posPx.y / density -
                    WinBackdrop.desktopTopDp)
            },
            cornerDp = cornerDp,
            focused = focused,
        )
}

/** 主题模式：跟随系统 / 浅色 / 深色（设置与视图菜单可切换，持久化）。 */
internal enum class ThemeMode { SYSTEM, LIGHT, DARK }

/** 浮动窗口种类（v0.1.9 专业 DAW：走带/音轨/卷帘/混音台/五线谱/曲库
 *  全部可拖可缩放，默认按预览 v2 平铺；五线谱默认关闭、视图菜单打开）。 */
internal enum class WinId(val title: String) {
    TRANSPORT("走带"),
    PROJECT("音轨"),
    ROLL("钢琴卷帘"),
    MIXER("混音台"),
    SCORE("五线谱"),
    LIBRARY("曲库"),
    SOUND("音色"),
    SETTINGS("设置"),
    ABOUT("关于 MC音乐工坊"),
    LICENSE("许可证"),
    WORKSHOP("MC 工坊"),
}



// ---- 集成补抽：FilePicker/McSimulator 依赖的旧共享组件 ----
@Composable
internal fun ModuleHeader(
    number: String,
    title: String,
    modifier: Modifier = Modifier,
    active: Boolean = true,
) {
    Row(
        modifier,
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(7.dp),
    ) {
        Box(
            Modifier.size(6.dp).background(
                // 模块头点改灰（26.4.0）：绿只留真状态点
                if (active) Win.TextDim else Win.TextDisabled.copy(alpha = 0.5f),
                CircleShape,
            ),
        )
        Text(
            number,
            color = Win.TextDisabled,
            fontSize = 11.sp,
            fontWeight = FontWeight.Bold,
            fontFamily = FontFamily.Monospace,
            letterSpacing = 1.5.sp,
            maxLines = 1,
        )
        Text(
            title,
            color = Win.TextMain,
            fontSize = 17.sp,
            fontWeight = FontWeight.ExtraBold,
            letterSpacing = 0.5.sp,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
        )
        Box(Modifier.weight(1f).height(1.dp).background(Win.Border))
    }
}

/** 模块入场交错：淡入 + 上移 18px，index 越大越晚（上限封顶防长列表拖沓）。 */
@Composable
internal fun ModuleEnter(
    index: Int,
    modifier: Modifier = Modifier,
    baseDelayMs: Long = 140L,
    stepMs: Long = 45L,
    content: @Composable () -> Unit,
) {
    val reduceMotion = rememberReduceMotion()
    val enter = remember { Animatable(if (reduceMotion) 1f else 0f) }
    LaunchedEffect(Unit) {
        if (enter.value < 1f) {
            delay(baseDelayMs + index.coerceIn(0, 8) * stepMs)
            enter.animateTo(1f, tween(260))
        }
    }
    Box(
        modifier.graphicsLayer {
            alpha = enter.value
            translationY = (1f - enter.value) * 18f
        },
    ) {
        content()
    }
}

/** 编号模块卡：模块头 + 内容。fillHeight 时卡片撑满父级高度（列表类模块）。 */
@Composable
internal fun ModuleCard(
    number: String,
    title: String,
    modifier: Modifier = Modifier,
    enterIndex: Int = 0,
    fillHeight: Boolean = false,
    content: @Composable ColumnScope.() -> Unit,
) {
    ModuleEnter(enterIndex, modifier) {
        Column(
            Modifier.then(
                if (fillHeight) Modifier.fillMaxSize() else Modifier.fillMaxWidth(),
            )
                .clip(WinRadius.Card)
                .winGlassBackdrop(WinRadius.CardDp)
                .background(Win.CardFill)
                .border(
                    1.dp,
                    Brush.verticalGradient(
                        listOf(
                            Color.White.copy(alpha = 0.25f),
                            Color.White.copy(alpha = 0.10f),
                        ),
                    ),
                    WinRadius.Card,
                )
                .padding(18.dp),
        ) {
            ModuleHeader(number, title)
            Spacer(Modifier.height(12.dp))
            content()
        }
    }
}

internal enum class WinIconKind {
    START, PLAY, PAUSE, STOP, PREV, NEXT, TRACKS, PIANO, MIXER, SCORE,
    LIBRARY, SOUND, SETTINGS, IMPORT, STAR, CLOCK, RESET, INFO, VOLUME,
    SEARCH, WORKSHOP,
}

internal fun winIcon(id: WinId): WinIconKind = when (id) {
    WinId.TRANSPORT -> WinIconKind.PLAY
    WinId.PROJECT -> WinIconKind.TRACKS
    WinId.ROLL -> WinIconKind.PIANO
    WinId.MIXER -> WinIconKind.MIXER
    WinId.SCORE -> WinIconKind.SCORE
    WinId.LIBRARY -> WinIconKind.LIBRARY
    WinId.SOUND -> WinIconKind.SOUND
    WinId.SETTINGS -> WinIconKind.SETTINGS
    WinId.ABOUT -> WinIconKind.INFO
    WinId.LICENSE -> WinIconKind.LIBRARY
    WinId.WORKSHOP -> WinIconKind.WORKSHOP
}

/** 线条风矢量图标：统一描边粗细与圆头，尺寸由调用方定。 */
@Composable
internal fun WinVectorIcon(
    kind: WinIconKind,
    tint: Color,
    modifier: Modifier = Modifier.size(18.dp),
) {
    Canvas(modifier) {
        val w = size.width
        val h = size.height
        val sw = max(1.4f, min(w, h) * 0.09f)
        val stroke = Stroke(width = sw, cap = StrokeCap.Round)
        fun line(x1: Float, y1: Float, x2: Float, y2: Float) =
            drawLine(tint, Offset(w * x1, h * y1), Offset(w * x2, h * y2), sw, StrokeCap.Round)
        fun rect(x: Float, y: Float, rw: Float, rh: Float, fill: Boolean = false) =
            drawRect(
                tint, Offset(w * x, h * y), Size(w * rw, h * rh),
                style = if (fill) androidx.compose.ui.graphics.drawscope.Fill else stroke,
            )
        fun circle(cx: Float, cy: Float, r: Float, fill: Boolean = false) =
            drawCircle(
                tint, min(w, h) * r, Offset(w * cx, h * cy),
                style = if (fill) androidx.compose.ui.graphics.drawscope.Fill else stroke,
            )
        fun tri(x1: Float, y1: Float, x2: Float, y2: Float, x3: Float, y3: Float) =
            drawPath(
                Path().apply {
                    moveTo(w * x1, h * y1); lineTo(w * x2, h * y2)
                    lineTo(w * x3, h * y3); close()
                },
                tint,
            )
        when (kind) {
            WinIconKind.START -> {
                rect(0.08f, 0.08f, 0.36f, 0.36f); rect(0.56f, 0.08f, 0.36f, 0.36f)
                rect(0.08f, 0.56f, 0.36f, 0.36f); rect(0.56f, 0.56f, 0.36f, 0.36f)
            }
            WinIconKind.PLAY -> tri(0.28f, 0.18f, 0.28f, 0.82f, 0.82f, 0.5f)
            WinIconKind.PAUSE -> {
                rect(0.24f, 0.2f, 0.18f, 0.6f, fill = true)
                rect(0.58f, 0.2f, 0.18f, 0.6f, fill = true)
            }
            WinIconKind.STOP -> rect(0.24f, 0.24f, 0.52f, 0.52f, fill = true)
            WinIconKind.PREV -> {
                rect(0.14f, 0.2f, 0.1f, 0.6f, fill = true)
                tri(0.86f, 0.2f, 0.86f, 0.8f, 0.34f, 0.5f)
            }
            WinIconKind.NEXT -> {
                rect(0.76f, 0.2f, 0.1f, 0.6f, fill = true)
                tri(0.14f, 0.2f, 0.14f, 0.8f, 0.66f, 0.5f)
            }
            WinIconKind.TRACKS -> {
                line(0.08f, 0.26f, 0.92f, 0.26f); line(0.08f, 0.5f, 0.92f, 0.5f)
                line(0.08f, 0.74f, 0.92f, 0.74f)
                rect(0.16f, 0.16f, 0.3f, 0.2f, fill = true)
                rect(0.44f, 0.4f, 0.38f, 0.2f, fill = true)
                rect(0.24f, 0.64f, 0.26f, 0.2f, fill = true)
            }
            WinIconKind.PIANO -> {
                rect(0.08f, 0.16f, 0.84f, 0.68f)
                line(0.29f, 0.16f, 0.29f, 0.84f); line(0.5f, 0.16f, 0.5f, 0.84f)
                line(0.71f, 0.16f, 0.71f, 0.84f)
                rect(0.22f, 0.16f, 0.13f, 0.38f, fill = true)
                rect(0.43f, 0.16f, 0.13f, 0.38f, fill = true)
                rect(0.64f, 0.16f, 0.13f, 0.38f, fill = true)
            }
            WinIconKind.MIXER -> {
                line(0.24f, 0.12f, 0.24f, 0.88f); line(0.5f, 0.12f, 0.5f, 0.88f)
                line(0.76f, 0.12f, 0.76f, 0.88f)
                circle(0.24f, 0.36f, 0.11f, fill = true)
                circle(0.5f, 0.66f, 0.11f, fill = true)
                circle(0.76f, 0.28f, 0.11f, fill = true)
            }
            WinIconKind.SCORE -> {
                for (i in 0..4) line(0.08f, 0.2f + i * 0.15f, 0.92f, 0.2f + i * 0.15f)
                circle(0.36f, 0.72f, 0.13f, fill = true)
                line(0.48f, 0.72f, 0.48f, 0.28f)
            }
            WinIconKind.LIBRARY -> {
                line(0.3f, 0.24f, 0.9f, 0.24f); line(0.3f, 0.5f, 0.9f, 0.5f)
                line(0.3f, 0.76f, 0.9f, 0.76f)
                circle(0.16f, 0.24f, 0.05f, fill = true)
                circle(0.16f, 0.5f, 0.05f, fill = true)
                circle(0.16f, 0.76f, 0.05f, fill = true)
            }
            WinIconKind.SOUND -> {
                line(0.62f, 0.14f, 0.62f, 0.68f); line(0.62f, 0.14f, 0.86f, 0.24f)
                line(0.86f, 0.24f, 0.86f, 0.6f)
                circle(0.48f, 0.72f, 0.15f, fill = true)
                circle(0.72f, 0.64f, 0.15f, fill = true)
            }
            WinIconKind.SETTINGS -> {
                circle(0.5f, 0.5f, 0.2f)
                for (i in 0 until 6) {
                    val a = i * Math.PI / 3.0
                    line(
                        0.5f + 0.3f * cos(a).toFloat(), 0.5f + 0.3f * sin(a).toFloat(),
                        0.5f + 0.44f * cos(a).toFloat(), 0.5f + 0.44f * sin(a).toFloat(),
                    )
                }
            }
            WinIconKind.IMPORT -> {
                line(0.5f, 0.1f, 0.5f, 0.58f)
                line(0.32f, 0.42f, 0.5f, 0.62f); line(0.68f, 0.42f, 0.5f, 0.62f)
                line(0.14f, 0.68f, 0.14f, 0.88f); line(0.14f, 0.88f, 0.86f, 0.88f)
                line(0.86f, 0.88f, 0.86f, 0.68f)
            }
            WinIconKind.STAR -> {
                val path = Path()
                for (i in 0 until 10) {
                    val r = if (i % 2 == 0) 0.44f else 0.19f
                    val a = -Math.PI / 2 + i * Math.PI / 5
                    val x = w * (0.5f + r * cos(a).toFloat())
                    val y = h * (0.5f + r * sin(a).toFloat())
                    if (i == 0) path.moveTo(x, y) else path.lineTo(x, y)
                }
                path.close()
                drawPath(path, tint, style = stroke)
            }
            WinIconKind.CLOCK -> {
                circle(0.5f, 0.5f, 0.4f)
                line(0.5f, 0.5f, 0.5f, 0.28f); line(0.5f, 0.5f, 0.68f, 0.6f)
            }
            WinIconKind.RESET -> {
                drawArc(
                    tint, -60f, 300f, false,
                    Offset(w * 0.14f, h * 0.14f), Size(w * 0.72f, h * 0.72f),
                    style = stroke,
                )
                line(0.86f, 0.1f, 0.86f, 0.34f); line(0.86f, 0.1f, 0.62f, 0.1f)
            }
            WinIconKind.INFO -> {
                circle(0.5f, 0.5f, 0.4f)
                circle(0.5f, 0.32f, 0.05f, fill = true)
                line(0.5f, 0.46f, 0.5f, 0.7f)
            }
            WinIconKind.VOLUME -> {
                tri(0.14f, 0.38f, 0.14f, 0.62f, 0.34f, 0.62f)
                rect(0.34f, 0.28f, 0.08f, 0.44f, fill = true)
                drawArc(
                    tint, -50f, 100f, false,
                    Offset(w * 0.42f, h * 0.26f), Size(w * 0.36f, h * 0.48f),
                    style = stroke,
                )
                drawArc(
                    tint, -50f, 100f, false,
                    Offset(w * 0.5f, h * 0.14f), Size(w * 0.44f, h * 0.72f),
                    style = stroke,
                )
            }
            WinIconKind.SEARCH -> {
                circle(0.42f, 0.42f, 0.3f)
                line(0.64f, 0.64f, 0.88f, 0.88f)
            }
            WinIconKind.WORKSHOP -> {
                rect(0.14f, 0.3f, 0.72f, 0.56f)
                line(0.14f, 0.3f, 0.5f, 0.12f)
                line(0.86f, 0.3f, 0.5f, 0.12f)
                line(0.5f, 0.12f, 0.5f, 0.86f)
                line(0.14f, 0.58f, 0.86f, 0.58f)
            }
        }
    }
}


@Composable
internal fun TitleBarButton(
    label: String,
    description: String,
    closeStyle: Boolean = false,
    onClick: () -> Unit,
) {
    // 窗口按钮统一：热区 48x48，内芯圆角矩形 30x24 不变；
    // 最小化/最大化灰底，关闭红底红字（深浅走 Win 调色板）。
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val shape = WinRadius.Small
    val bg = when {
        closeStyle && pressed -> Win.CloseHover.copy(alpha = 0.42f)
        closeStyle -> Win.CloseHover.copy(alpha = if (Win.isDark) 0.26f else 0.16f)
        pressed -> Win.SelectedBg
        else -> Win.ButtonBg
    }
    val pressScale by animateFloatAsState(
        if (pressed) 0.92f else 1f,
        spring(dampingRatio = 0.6f, stiffness = 600f),
        label = "captionScale",
    )
    Box(
        Modifier.width(48.dp).height(48.dp)
            .semantics(mergeDescendants = true) {
                contentDescription = description
            }
            .clickable(
                interactionSource = interaction,
                indication = null,
                role = Role.Button,
                onClick = onClick,
            ),
        contentAlignment = Alignment.Center,
    ) {
        Box(
            Modifier.width(30.dp).height(24.dp)
                .graphicsLayer {
                    scaleX = pressScale
                    scaleY = pressScale
                }
                .background(bg, shape)
                .border(
                    1.dp,
                    if (closeStyle) {
                        Win.CloseHover.copy(alpha = 0.55f)
                    } else {
                        Win.ButtonBorder
                    },
                    shape,
                ),
            contentAlignment = Alignment.Center,
        ) {
            Text(
                label,
                color = if (closeStyle) Win.Danger else Win.TextMain,
                fontSize = 11.sp,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
    }
}

/** 标题栏中性微渐变：聚焦略亮一档，无彩色光晕。 */
internal fun winTitleBarBrush(focused: Boolean): Brush =
    Brush.horizontalGradient(
        if (focused) {
            listOf(Win.CardFill, Win.WindowGlass)
        } else {
            listOf(Win.WindowGlass, Win.WindowGlass)
        },
    )


internal data class MenuEntry(
    val label: String,
    val enabled: Boolean = true,
    val checked: Boolean = false,
    val icon: WinIconKind? = null,
    val action: () -> Unit,
)

/**
 * DAW 下拉菜单：16dp 大圆角表面、选中项底色 + 对勾、40dp 行高。
 * 菜单栏/文件类型下拉共用。
 */
@Composable
internal fun LatestMenu(
    expanded: Boolean,
    onDismiss: () -> Unit,
    entries: List<MenuEntry>,
    offsetYDp: Float = 44f,
    alignment: Alignment = Alignment.TopStart,
) {
    if (!expanded) return
    val density = LocalDensity.current
    val scheme = MaterialTheme.colorScheme
    val reduceMotion = rememberReduceMotion()
    val enter = remember { Animatable(if (reduceMotion) 1f else 0f) }
    LaunchedEffect(Unit) {
        if (!reduceMotion) enter.animateTo(1f, tween(200))
    }
    Popup(
        alignment = alignment,
        offset = IntOffset(0, with(density) { offsetYDp.dp.roundToPx() }),
        onDismissRequest = onDismiss,
        properties = PopupProperties(focusable = true),
    ) {
        Surface(
            color = scheme.surfaceContainerHigh,
            contentColor = scheme.onSurface,
            shape = WinRadius.Window,
            tonalElevation = 0.dp,
            shadowElevation = 16.dp,
            modifier = Modifier.widthIn(min = 252.dp, max = 368.dp)
                .graphicsLayer {
                    alpha = enter.value
                    translationY = (1f - enter.value) * -8f * density.density
                    val s = 0.98f + 0.02f * enter.value
                    scaleX = s
                    scaleY = s
                }
                .border(1.dp, Win.GlassHighlight, WinRadius.Window),
        ) {
            Column(
                Modifier.heightIn(max = 520.dp)
                    .verticalScroll(rememberScrollState())
                    .padding(8.dp),
                verticalArrangement = Arrangement.spacedBy(2.dp),
            ) {
                entries.forEach { entry ->
                    Row(
                        Modifier.fillMaxWidth().heightIn(min = 48.dp)
                            .clip(WinRadius.Inner)
                            .background(
                                if (entry.checked) {
                                    Win.SelectedSoft
                                } else {
                                    Color.Transparent
                                }
                            )
                            .semantics(mergeDescendants = true) {
                                contentDescription = entry.label
                                stateDescription = when {
                                    !entry.enabled -> "已禁用"
                                    entry.checked -> "已选中"
                                    else -> "未选中"
                                }
                            }
                            .clickable(
                                enabled = entry.enabled,
                                role = Role.Button,
                            ) {
                                onDismiss()
                                entry.action()
                            }
                            .padding(horizontal = 12.dp, vertical = 6.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        if (entry.icon != null) {
                            WinVectorIcon(
                                entry.icon,
                                tint = if (entry.enabled) {
                                    scheme.onSurface
                                } else {
                                    scheme.onSurface.copy(alpha = 0.38f)
                                },
                                modifier = Modifier.size(20.dp),
                            )
                            Spacer(Modifier.width(10.dp))
                        }
                        Text(
                            entry.label,
                            style = MaterialTheme.typography.bodyLarge,
                            color = when {
                                !entry.enabled ->
                                    scheme.onSurface.copy(alpha = 0.38f)
                                entry.checked -> Win.TextMain
                                else -> scheme.onSurface
                            },
                            modifier = Modifier.weight(1f),
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                        if (entry.checked) {
                            Spacer(Modifier.width(12.dp))
                            Icon(
                                Icons.Filled.Check, "已选",
                                tint = Win.TextMain,
                                modifier = Modifier.size(20.dp),
                            )
                        }
                    }
                }
            }
        }
    }
}


@Composable
internal fun rememberReduceMotion(): Boolean {
    val context = LocalContext.current
    return remember(context) {
        runCatching {
            android.provider.Settings.Global.getFloat(
                context.contentResolver,
                android.provider.Settings.Global.ANIMATOR_DURATION_SCALE,
                1f,
            ) == 0f
        }.getOrDefault(false)
    }
}
