package ci.kz.kotiya.midiplayer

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
import androidx.compose.foundation.shape.RoundedCornerShape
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
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.State
import androidx.compose.runtime.compositionLocalOf
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableDoubleStateOf
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.runtime.withFrameMillis
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.drawscope.drawIntoCanvas
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.PointerInputChange
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.TransformOrigin
import androidx.compose.ui.graphics.BlurEffect
import androidx.compose.ui.graphics.layer.GraphicsLayer
import androidx.compose.ui.graphics.TileMode
import androidx.compose.ui.graphics.drawscope.clipPath
import androidx.compose.ui.graphics.layer.drawLayer
import androidx.compose.ui.graphics.drawscope.withTransform
import androidx.compose.ui.graphics.rememberGraphicsLayer
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.geometry.RoundRect
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.layout
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.layout.positionInParent
import androidx.compose.ui.layout.positionInRoot
import androidx.compose.ui.zIndex
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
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
import kotlin.math.roundToInt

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

private val WinDarkPalette = WinPalette(
    // 深色：纯深黑中性灰阶，accent 近白 #F2F2F2（主操作/选中）
    isDark = true,
    titleBar = Color(0xFF0A0A0A),
    menuBar = Color(0xFF0A0A0A),
    toolBar = Color(0xFF141414),
    // 玻璃胶囊（26.3.0）：半透明填充浮在环境光背景上，
    // 层级靠透明度与顶部高光，无硬边框
    panel = Color.White.copy(alpha = 0.06f),
    panelHigh = Color.White.copy(alpha = 0.08f),
    buttonBg = Color.White.copy(alpha = 0.10f),
    buttonBorder = Color.White.copy(alpha = 0.18f),
    border = Color.White.copy(alpha = 0.14f),
    textMain = Color(0xFFF2F2F2),
    textDim = Color(0xFFB8B8B8),
    textDisabled = Color(0xFF8A8A8A),
    displayBg = Color(0xFF000000),
    displayText = Color(0xFFF2F2F2),
    accent = Color(0xFFF2F2F2),
    accentBright = Color(0xFFFFFFFF),
    selectedBg = Color(0xFF2E2E2E),
    selectedFg = Color(0xFFF2F2F2),
    lyricBg = Color(0xFF141414),
    lyricFg = Color(0xFFD8D8D8),
    closeHover = Color(0xFFA94F63),
    laneEven = Color(0xFF101013),
    laneOdd = Color(0xFF0B0B0E),
    gridLine = Color(0xFF262626),
    // 黑键行提亮（26.4.0）：纯黑与窗口底糊成一片，抬到
    // #17171B、白键行同步抬到 #1F1F24 保明暗差
    rollWhiteRow = Color(0xFF1F1F24),
    rollBlackRow = Color(0xFF17171B),
    keyWhite = Color(0xFFF2F2F2),
    keyBlack = Color(0xFF1E1E1E),
    keyLabel = Color(0xFF8A8A8A),
    playhead = Color(0xFFE8A09A),
    // 绿色点缀（v2.0.12 模块化）：只给状态点/选中/已覆盖，无绿框无光晕
    green = Color(0xFF3DDC84),
    greenSoft = Color.White.copy(alpha = 0.16f), // 选中浅灰（26.3.8 黑白灰，绿只作状态点）
)

private val WinLightPalette = WinPalette(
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
        get() = if (isDark) Color.White.copy(alpha = 0.07f)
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
                    0.90f - (blur.coerceIn(0f, 30f) / 30f) * 0.05f
                else -> 0.92f
            }
            return if (isDark) Color(0xFF0B0B0D).copy(alpha = a)
            else Color.White.copy(alpha = a)
        }
    /** 模块卡填充：60% 不透明，与 ≥85% 窗口底叠加后
     *  约 94% 覆盖，卡内文字对比保可读，卡间隙仍透出
     *  采样模糊色块。26.4.5 的 45% 叠 0.58~0.78 窗口
     *  底太透，下层文字透进卡内叠字。 */
    val CardFill: Color
        get() = if (isDark) Color(0xFF17171B).copy(alpha = 0.60f)
                else Color.White.copy(alpha = 0.60f)
    /** 选中态底（26.4.0 合并）：全界面选中只用这一档中性灰，
     *  GreenSoft 仅作旧名保留给工坊面板，值与此一致。 */
    val SelectedSoft: Color get() = palette.greenSoft
    /** 悬浮条玻璃（任务栏/菜单栏/工具栏/桌面小部件）：
     *  88% 不透明，浮在桌面/窗口之上保文字对比（无真
     *  模糊层可用，旧 78% 下层文字透出叠字）。 */
    val BarGlass: Color
        get() = if (isDark) Color(0xFF17171B).copy(alpha = 0.88f)
                else Color.White.copy(alpha = 0.88f)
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
            return if (isDark) Color(0xFF16161A).copy(alpha = a)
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
    const val WindowDp = 20f
    const val CardDp = 26f
    const val InnerDp = 14f
    const val SmallDp = 10f
    val Window = RoundedCornerShape(20.dp)
    val Card = RoundedCornerShape(26.dp)
    val Inner = RoundedCornerShape(14.dp)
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
        PlayerEngine.positionFlow.collectAsState()
    } else {
        remember { mutableStateOf(PlayerEngine.positionFlow.value) }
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

/**
 * 模块化设计语言（v2.0.12）：每页/窗口由编号模块卡组成——
 * 编号小标签（字距 + 绿点）+ 标题 + 内容，统一间距 12 / 圆角 14 /
 * 边框层级（卡 PanelHigh + Border，内层控件 ButtonBg + ButtonBorder）。
 * 黑白灰为底，绿色只点缀状态点/选中/已覆盖标记，无绿框无光晕。
 * 入场交错动画只动 graphicsLayer alpha/translationY；基础延迟
 * 140ms 与窗口开合动画（250ms）衔接，窗口先落位、模块再依次浮现；
 * 系统动画缩放为 0（rememberReduceMotion）时直接显示、无位移。
 */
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
            fontSize = 15.sp,
            fontWeight = FontWeight.Bold,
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
                        listOf(Win.GlassHighlight, Color.Transparent),
                    ),
                    WinRadius.Card,
                )
                .padding(12.dp),
        ) {
            ModuleHeader(number, title)
            Spacer(Modifier.height(8.dp))
            content()
        }
    }
}

/** 统计格（26.3.1 模块拆细）：大数字 + 字距微标签，一格一指标。 */
@Composable
internal fun StatTiles(tiles: List<Pair<String, String>>, enterIndex: Int = 0) {
    ModuleEnter(enterIndex, Modifier.fillMaxWidth()) {
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            tiles.forEach { (value, label) ->
                Column(
                    Modifier.weight(1f).clip(WinRadius.Inner)
                        .background(Win.CardFill)
                        .border(1.dp, Brush.verticalGradient(
                            listOf(Win.GlassHighlight, Color.Transparent)),
                            WinRadius.Inner)
                        .padding(vertical = 6.dp),
                    horizontalAlignment = Alignment.CenterHorizontally,
                ) {
                    Text(value, color = Win.TextMain, fontSize = 16.sp,
                        fontWeight = FontWeight.ExtraBold, maxLines = 1)
                    Text(label, color = Win.TextDim, fontSize = 11.sp,
                        letterSpacing = 1.5.sp, maxLines = 1)
                }
            }
        }
    }
}

/** 窗口大标题（26.3.1，2ONE 式）：大字 + 字距微标签副题。 */
@Composable
internal fun WindowBigTitle(title: String, subtitle: String) {
    Column {
        Text(title, color = Win.TextMain, fontSize = 21.sp,
            fontWeight = FontWeight.ExtraBold, maxLines = 1)
        Text(subtitle, color = Win.TextDim, fontSize = 11.sp,
            letterSpacing = 3.sp, maxLines = 1)
    }
}

/** 简洁矢量图标种类（Canvas 线条自绘，不用 emoji/字符充当图标）。 */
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

/** 主题模式：跟随系统 / 浅色 / 深色（设置与视图菜单可切换，持久化）。 */
internal enum class ThemeMode { SYSTEM, LIGHT, DARK }

// 音轨灰阶：16 通道以明度区分（波形/lane/色条统一灰阶，不再彩色）。
private val TrackColorsDark = listOf(
    Color(0xFFF2F2F2), Color(0xFFB8B8B8), Color(0xFFD8D8D8), Color(0xFF8A8A8A),
    Color(0xFFE4E4E4), Color(0xFFA6A6A6), Color(0xFFC9C9C9), Color(0xFF757575),
    Color(0xFFDEDEDE), Color(0xFF9E9E9E), Color(0xFFECECEC), Color(0xFFB0B0B0),
    Color(0xFFD0D0D0), Color(0xFF828282), Color(0xFFF7F7F7), Color(0xFF666666),
)

// 浅色下轨道灰加深，保证在白/浅灰 lane 上看得清
private val TrackColorsLight = listOf(
    Color(0xFF111111), Color(0xFF555555), Color(0xFF333333), Color(0xFF777777),
    Color(0xFF1E1E1E), Color(0xFF666666), Color(0xFF444444), Color(0xFF8A8A8A),
    Color(0xFF2A2A2A), Color(0xFF5E5E5E), Color(0xFF181818), Color(0xFF4D4D4D),
    Color(0xFF3A3A3A), Color(0xFF707070), Color(0xFF262626), Color(0xFF949494),
)

private fun trackColor(channel: Int): Color {
    val colors = if (Win.isDark) TrackColorsDark else TrackColorsLight
    val n = colors.size
    return colors[((channel % n) + n) % n]
}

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

/** 窗口状态：位置/大小为桌面占比（0..1），旋转/分屏自适应。 */
private data class WinState(
    val x: Float,
    val y: Float,
    val w: Float,
    val h: Float,
    val open: Boolean = true,
    val minimized: Boolean = false,
    val maximized: Boolean = false,
    val z: Int = 0,
)

/** 窗口退出动画种类：先播动画，播完才真正关闭/最小化（Win11）。 */
private enum class WinExitKind { CLOSE, MINIMIZE }

/** 窗口进入动画种类：新打开 / 从任务栏还原（最小化反向）。 */
private enum class WinEnterKind { OPEN, RESTORE }

// Microsoft Motion（Win11 窗口动画一一对齐）：
// 打开/关闭用加速曲线 CubicBezier(0,0,0,1)，打开 250ms、关闭 167ms；
// 最小化/还原/最大化用 CubicBezier(0.55,0.55,0,1) 250ms。
private val WinOpenCloseEasing = CubicBezierEasing(0f, 0f, 0f, 1f)
private val WinMinMaxEasing = CubicBezierEasing(0.55f, 0.55f, 0f, 1f)
private val WinOpenSpec = tween<Float>(250, easing = WinOpenCloseEasing)
/** 系统动画时长缩放为 0（开发者选项/无障碍关动画）时视为减弱动态 */
@Composable
private fun rememberReduceMotion(): Boolean {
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
private val WinCloseSpec = tween<Float>(167, easing = WinOpenCloseEasing)
private val WinMinimizeSpec = tween<Float>(250, easing = WinMinMaxEasing)
private val WinMaximizeSpec = tween<Float>(250, easing = WinMinMaxEasing)

private fun defaultLayout(wide: Boolean): Map<WinId, WinState> =
    if (wide) {
        // 平板横屏完整平铺（预览 v2）：走带 / 音轨 / 卷帘+力度 / 混音台
        mapOf(
            WinId.TRANSPORT to WinState(0f, 0f, 1f, 0.125f, z = 1),
            WinId.PROJECT to WinState(0f, 0.13f, 1f, 0.25f, z = 2),
            WinId.ROLL to WinState(0f, 0.385f, 1f, 0.295f, z = 3),
            WinId.MIXER to WinState(0f, 0.685f, 1f, 0.315f, z = 4),
            WinId.SCORE to WinState(0.08f, 0.10f, 0.84f, 0.78f, open = false, z = 5),
            // 曲库窗贴合内容高度（原 0.38x0.58 大片空白）：0.36x0.46 居中偏上
            WinId.LIBRARY to WinState(0.32f, 0.20f, 0.36f, 0.46f, open = false, z = 6),
            WinId.SOUND to WinState(0.30f, 0.13f, 0.40f, 0.60f, open = false, z = 7),
            WinId.SETTINGS to WinState(0.24f, 0.12f, 0.52f, 0.70f, open = false, z = 8),
            WinId.ABOUT to WinState(0.32f, 0.18f, 0.36f, 0.50f, open = false, z = 9),
            WinId.LICENSE to WinState(0.30f, 0.18f, 0.40f, 0.56f, open = false, z = 10),
            WinId.WORKSHOP to WinState(0.14f, 0.08f, 0.72f, 0.84f, open = false, z = 11),
        )
    } else {
        // 手机竖屏自适应收起：四区纵向平铺，混音台通道条横滑+紧凑模式
        mapOf(
            WinId.TRANSPORT to WinState(0f, 0f, 1f, 0.13f, z = 1),
            WinId.PROJECT to WinState(0f, 0.135f, 1f, 0.24f, z = 2),
            WinId.ROLL to WinState(0f, 0.38f, 1f, 0.29f, z = 3),
            WinId.MIXER to WinState(0f, 0.675f, 1f, 0.325f, z = 4),
            WinId.SCORE to WinState(0.01f, 0.06f, 0.98f, 0.86f, open = false, z = 5),
            WinId.LIBRARY to WinState(0.02f, 0.06f, 0.96f, 0.84f, open = false, z = 6),
            WinId.SOUND to WinState(0.02f, 0.06f, 0.96f, 0.84f, open = false, z = 7),
            WinId.SETTINGS to WinState(0.02f, 0.06f, 0.96f, 0.84f, open = false, z = 8),
            WinId.ABOUT to WinState(0.04f, 0.12f, 0.92f, 0.70f, open = false, z = 9),
            WinId.LICENSE to WinState(0.04f, 0.12f, 0.92f, 0.70f, open = false, z = 10),
            WinId.WORKSHOP to WinState(0.02f, 0.05f, 0.96f, 0.88f, open = false, z = 11),
        )
    }

private fun saveLayout(context: android.content.Context, windows: Map<WinId, WinState>) {
    try {
        val root = org.json.JSONObject()
        for ((id, st) in windows) {
            root.put(id.name, org.json.JSONObject().apply {
                put("x", st.x.toDouble()); put("y", st.y.toDouble())
                put("w", st.w.toDouble()); put("h", st.h.toDouble())
                put("open", st.open); put("min", st.minimized)
                put("max", st.maximized); put("z", st.z)
            })
        }
        context.getSharedPreferences("midi_player", android.content.Context.MODE_PRIVATE)
            .edit().putString("window_layout", root.toString()).apply()
    } catch (_: Exception) {
    }
}

private fun loadLayout(context: android.content.Context): Map<WinId, WinState>? {
    val prefs = context.getSharedPreferences(
        "midi_player", android.content.Context.MODE_PRIVATE,
    )
    val raw = prefs.getString("window_layout", null) ?: return null
    return try {
        val root = org.json.JSONObject(raw)
        val result = mutableMapOf<WinId, WinState>()
        for (id in WinId.entries) {
            val obj = root.optJSONObject(id.name) ?: continue
            fun finite(key: String, fallback: Double): Float =
                obj.optDouble(key, fallback)
                    .takeIf { it.isFinite() }?.toFloat() ?: fallback.toFloat()
            // 出屏钳制（26.4.0）：旧版 x+w / y+h 可达 2.0，
            // 换小屏/旋转后窗口大半在屏外找不回；y 钳到
            // 底边不超桌面，x 至少留 8% 标题栏可抓
            val lw = finite("w", 0.5).coerceIn(0.1f, 1f)
            val lh = finite("h", 0.5).coerceIn(0.1f, 1f)
            result[id] = WinState(
                x = finite("x", 0.05).coerceIn(-lw + 0.08f, 0.92f),
                y = finite("y", 0.05)
                    .coerceIn(0f, (1f - lh).coerceAtLeast(0f)),
                w = lw,
                h = lh,
                open = obj.optBoolean("open", true),
                minimized = obj.optBoolean("min", false),
                maximized = obj.optBoolean("max", false),
                z = obj.optInt("z", 0),
            )
        }
        // 新增窗口种类后旧布局缺条目 → 只补缺失窗口的默认位置，
        // 保留用户已有布局，不整体重置。
        if (result.isEmpty()) {
            null
        } else {
            val defaults = defaultLayout(true)
            for (id in WinId.entries) {
                if (id !in result) defaults[id]?.let { result[id] = it }
            }
            result
        }
    } catch (_: Exception) {
        // 损坏布局先备份 .bak（不覆盖旧备份），再回默认布局；
        // 默认布局随后由 saveLayout 防抖写回，不冲掉备份
        CorruptDataBackup.backup(prefs, "window_layout", raw)
        null
    }
}

class MainActivity : ComponentActivity() {
    private var externalUriHandler: ((Uri) -> Unit)? = null
    private var pendingExternalUri: Uri? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // 边到边 + 系统栏图标强制浅色；Windows 标题栏画在 insets 之内，
        // 不与状态栏重叠（根布局 windowInsetsPadding）。
        enableEdgeToEdge(
            statusBarStyle = SystemBarStyle.dark(android.graphics.Color.TRANSPARENT),
            navigationBarStyle = SystemBarStyle.dark(android.graphics.Color.TRANSPARENT),
        )
        PlayerEngine.init(this)
        pendingExternalUri = extractMidiUri(intent)
        setContent {
            val prefs = remember {
                getSharedPreferences("midi_player", MODE_PRIVATE)
            }
            // 默认跟随系统：换新偏好 key，旧 theme_mode 里存的 DARK
            // （旧版默认值落盘）不再锁死；只有用户在新版里手动选过
            // （写入 theme_mode_v2）才固定，SYSTEM 时 isSystemInDarkTheme
            // 实时跟随系统深浅切换。
            var themeMode by remember {
                mutableStateOf(
                    runCatching {
                        ThemeMode.valueOf(
                            prefs.getString("theme_mode_v2", null) ?: "SYSTEM"
                        )
                    }.getOrDefault(ThemeMode.SYSTEM)
                )
            }
            AppTheme(themeMode = themeMode) {
                MidiPlayerApp(
                    initialExternalUri = pendingExternalUri,
                    registerExternalUriHandler = { handler ->
                        externalUriHandler = handler
                    },
                    themeMode = themeMode,
                    onThemeModeChange = { mode ->
                        themeMode = mode
                        prefs.edit().putString("theme_mode_v2", mode.name).apply()
                    },
                )
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        val uri = extractMidiUri(intent) ?: return
        val handler = externalUriHandler
        if (handler != null) {
            handler(uri)
        } else {
            pendingExternalUri = uri
        }
    }

    private fun extractMidiUri(intent: Intent?): Uri? {
        if (intent == null) return null
        return when (intent.action) {
            Intent.ACTION_VIEW -> intent.data
            Intent.ACTION_SEND -> {
                if (Build.VERSION.SDK_INT >= 33) {
                    intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
                } else {
                    @Suppress("DEPRECATION")
                    intent.getParcelableExtra(Intent.EXTRA_STREAM) as? Uri
                }
            }
            else -> null
        }
    }
}

@Composable
private fun AppTheme(
    themeMode: ThemeMode,
    content: @Composable () -> Unit,
) {
    val context = LocalContext.current
    val dark = when (themeMode) {
        ThemeMode.SYSTEM -> isSystemInDarkTheme()
        ThemeMode.LIGHT -> false
        ThemeMode.DARK -> true
    }
    // Win 调色板先切换，子组件读 Win.* 时拿到当前深浅
    Win.palette = if (dark) WinDarkPalette else WinLightPalette
    // 系统栏图标深浅随主题（手动切换与系统相反时也正确）
    SideEffect {
        val activity = context as? Activity ?: return@SideEffect
        val controller = WindowCompat.getInsetsController(
            activity.window, activity.window.decorView,
        )
        controller.isAppearanceLightStatusBars = !dark
        controller.isAppearanceLightNavigationBars = !dark
    }
    // 黑白灰 Material 配色（不用动态取色，保证对比度可控）
    val scheme = if (dark) {
        darkColorScheme(
            primary = Color(0xFFF2F2F2),
            onPrimary = Color(0xFF0A0A0A),
            primaryContainer = Color(0xFF262626),
            onPrimaryContainer = Color(0xFFF2F2F2),
            secondary = Color(0xFFB8B8B8),
            onSecondary = Color(0xFF141414),
            secondaryContainer = Color(0xFF262626),
            onSecondaryContainer = Color(0xFFF2F2F2),
            tertiary = Color(0xFFD8D8D8),
            onTertiary = Color(0xFF0A0A0A),
            tertiaryContainer = Color(0xFF1E1E1E),
            onTertiaryContainer = Color(0xFFD8D8D8),
            error = Color(0xFFF2B8B5),
            onError = Color(0xFF601410),
            errorContainer = Color(0xFF8C1D18),
            onErrorContainer = Color(0xFFF9DEDC),
            background = Color(0xFF000000),
            onBackground = Color(0xFFF2F2F2),
            // 对话框/菜单玻璃（26.4.0）：surface 系 92% 不透明
            surface = Color(0xFF16161A).copy(alpha = 0.92f),
            onSurface = Color(0xFFF2F2F2),
            surfaceVariant = Color(0xFF1E1E1E),
            onSurfaceVariant = Color(0xFFB8B8B8),
            surfaceTint = Color(0xFF1E1E1E),
            inverseSurface = Color(0xFFF2F2F2),
            inverseOnSurface = Color(0xFF0A0A0A),
            inversePrimary = Color(0xFF555555),
            outline = Color(0xFF8A8A8A),
            outlineVariant = Color(0xFF262626),
            scrim = Color(0xFF000000),
            surfaceBright = Color(0xFF262626),
            surfaceDim = Color(0xFF000000),
            surfaceContainerLowest = Color(0xFF000000),
            surfaceContainerLow = Color(0xFF0A0A0A),
            surfaceContainer = Color(0xFF17171B).copy(alpha = 0.92f),
            surfaceContainerHigh = Color(0xFF1C1C21).copy(alpha = 0.94f),
            surfaceContainerHighest = Color(0xFF222228).copy(alpha = 0.96f),
        )
    } else {
        lightColorScheme(
            primary = Color(0xFF111111),
            onPrimary = Color(0xFFFFFFFF),
            primaryContainer = Color(0xFFE4E4E4),
            onPrimaryContainer = Color(0xFF111111),
            secondary = Color(0xFF555555),
            onSecondary = Color(0xFFFFFFFF),
            secondaryContainer = Color(0xFFE8E8E8),
            onSecondaryContainer = Color(0xFF111111),
            tertiary = Color(0xFF333333),
            onTertiary = Color(0xFFFFFFFF),
            tertiaryContainer = Color(0xFFF0F0F0),
            onTertiaryContainer = Color(0xFF333333),
            error = Color(0xFFBA1A1A),
            onError = Color(0xFFFFFFFF),
            errorContainer = Color(0xFFF9DEDC),
            onErrorContainer = Color(0xFF410E0B),
            background = Color(0xFFF0F0F0),
            onBackground = Color(0xFF111111),
            surface = Color.White.copy(alpha = 0.92f),
            onSurface = Color(0xFF111111),
            surfaceVariant = Color(0xFFF0F0F0),
            onSurfaceVariant = Color(0xFF555555),
            surfaceTint = Color(0xFFF0F0F0),
            inverseSurface = Color(0xFF111111),
            inverseOnSurface = Color(0xFFFFFFFF),
            inversePrimary = Color(0xFFB8B8B8),
            outline = Color(0xFF8A8A8A),
            outlineVariant = Color(0xFFE0E0E0),
            scrim = Color(0xFF000000),
            surfaceBright = Color(0xFFFFFFFF),
            surfaceDim = Color(0xFFE8E8E8),
            surfaceContainerLowest = Color(0xFFFFFFFF),
            surfaceContainerLow = Color(0xFFF7F7F7),
            surfaceContainer = Color.White.copy(alpha = 0.92f),
            surfaceContainerHigh = Color(0xFFF4F4F7).copy(alpha = 0.94f),
            surfaceContainerHighest = Color(0xFFECECF0).copy(alpha = 0.96f),
        )
    }
    // 统一页面语言：胶囊按钮/菜单 + 大圆角卡片（预览定版）。
    // 圆角五档标尺（26.4.0）：小10/内14/窗20/卡26/卡26，
    // 对话框（extraLarge）与卡片同档 26，菜单（medium）走窗档
    val shapes = Shapes(
        extraSmall = WinRadius.Small,
        small = WinRadius.Inner,
        medium = WinRadius.Window,
        large = WinRadius.Card,
        extraLarge = WinRadius.Card,
    )
    // 整体紧凑约 90%：密度缩放，控件/行高/字号一起缩小一点点；
    // 原 40dp 触控目标缩后 36dp，不小于 36dp 热区。
    val baseDensity = LocalDensity.current
    val compactDensity = remember(baseDensity) {
        Density(baseDensity.density * 0.9f, baseDensity.fontScale)
    }
    // 主题交叉淡入（v2.0.5）：深浅切换瞬间盖一层旧背景色遮罩
    // 淡出，不重组整棵 UI（Crossfade 会重置窗口/播放状态）。
    var prevDark by remember { mutableStateOf(dark) }
    val fadeAlpha = remember { Animatable(0f) }
    var fadeColor by remember { mutableStateOf(Color.Transparent) }
    val reduceMotion = rememberReduceMotion()
    LaunchedEffect(dark) {
        if (dark != prevDark) {
            fadeColor = if (prevDark) Color(0xFF000000) else Color(0xFFF0F0F0)
            prevDark = dark
            if (!reduceMotion) {
                fadeAlpha.snapTo(1f)
                fadeAlpha.animateTo(0f, tween(320))
            }
        }
    }
    CompositionLocalProvider(LocalDensity provides compactDensity) {
        MaterialTheme(colorScheme = scheme, shapes = shapes) {
            Box(Modifier.fillMaxSize()) {
                content()
                if (fadeAlpha.value > 0f) {
                    Box(
                        Modifier.fillMaxSize()
                            .graphicsLayer { alpha = fadeAlpha.value }
                            .background(fadeColor),
                    )
                }
            }
        }
    }
}

/** 时间线视图参数（缩放/跟随/手动起点），只影响绘制与手势换算。 */
private class TimelineView(
    val pxPerSecond: Float,
    val follow: Boolean,
    val manualStart: Double,
) {
    fun windowSeconds(laneWidthPx: Int): Double =
        if (pxPerSecond > 0) laneWidthPx / pxPerSecond.toDouble() else 8.0

    /** 当前窗口起点：跟随时翻页式（播放头到页尾整页翻），否则手动起点。 */
    fun viewStart(laneWidthPx: Int, duration: Double): Double {
        if (!follow) return manualStart.coerceAtLeast(0.0)
        val window = windowSeconds(laneWidthPx)
        if (window <= 0) return 0.0
        val pos = PlayerEngine.positionNow()
        val page = floor(pos / window)
        return (page * window).coerceIn(0.0, max(0.0, duration))
    }

    fun timeAtX(xPx: Float, laneWidthPx: Int, duration: Double): Double =
        (viewStart(laneWidthPx, duration) + xPx / pxPerSecond)
            .coerceIn(0.0, max(0.0, duration))
}

/**
 * 保存选择器判别式（26.4.6）：工坊/同步/乐谱共用一个
 * SAVE 选择器，落盘只认这份显式请求，不再靠 pending
 * 残留猜类型（旧版乐谱入口不清 pending 会串写内容）。
 * source 为已生成的缓存源文件（乐谱为 null，落盘时生成）；
 * suggestedName 已净化。
 */
private enum class SaveKind { WORKSHOP, SYNC, SCORE }

private data class SaveRequest(
    val kind: SaveKind,
    val source: java.io.File?,
    val suggestedName: String,
)

/**
 * 导出文件名净化：只取 basename，路径分隔符/控制字符/
 * Windows 非法字符全换下划线，防曲目标题含 ../ 写出
 * cacheDir 或截断已有文件；空名/纯点回退 fallback，
 * 超长截断保扩展名。
 */
private fun sanitizeExportFileName(
    raw: String,
    fallback: String,
): String {
    val base = raw.substringAfterLast('/')
        .substringAfterLast('\\')
    val cleaned = base.map { c ->
        if (c.code < 0x20 || c in "\\/:*?\"<>|") '_' else c
    }.joinToString("").trim().trim('.').trim()
    if (cleaned.isBlank()) return fallback
    if (cleaned.length <= 120) return cleaned
    val ext = cleaned.substringAfterLast('.', "")
    return if (ext.isNotEmpty() && ext.length <= 10) {
        cleaned.dropLast(ext.length + 1).take(110) + "." + ext
    } else {
        cleaned.take(120)
    }
}

/**
 * 原子落盘：先写目标同目录临时文件，成功才 rename 覆盖
 * 目标；失败删临时文件、目标原内容原样保留（旧版直接
 * outputStream 截断目标，拷贝失败毁原文件）。
 */
private fun moveFileAtomically(
    temp: java.io.File,
    target: java.io.File,
) {
    if (target.isDirectory) {
        throw java.io.IOException("目标是文件夹：${target.name}")
    }
    try {
        java.nio.file.Files.move(
            temp.toPath(), target.toPath(),
            java.nio.file.StandardCopyOption.REPLACE_EXISTING,
            java.nio.file.StandardCopyOption.ATOMIC_MOVE,
        )
    } catch (_: java.nio.file.AtomicMoveNotSupportedException) {
        java.nio.file.Files.move(
            temp.toPath(), target.toPath(),
            java.nio.file.StandardCopyOption.REPLACE_EXISTING,
        )
    }
}

/**
 * 流式原子拷贝（64KB 缓冲）：源缺失/目标是目录/源与目标
 * 同文件都抛错，绝不静默假成功；失败不删源、不动目标。
 */
private fun copyFileAtomically(
    source: java.io.File,
    target: java.io.File,
) {
    if (!source.isFile) {
        throw java.io.IOException("导出源文件已失效，请重新导出")
    }
    if (target.isDirectory) {
        throw java.io.IOException("目标是文件夹：${target.name}")
    }
    val parent = target.absoluteFile.parentFile
        ?: throw java.io.IOException("目标路径无效")
    if (source.canonicalFile == target.canonicalFile) {
        throw java.io.IOException("目标与源文件相同，已取消")
    }
    val temp = java.io.File.createTempFile(
        ".mc-export-", ".tmp", parent,
    )
    try {
        source.inputStream().use { input ->
            java.io.FileOutputStream(temp).use { output ->
                input.copyTo(output, 64 * 1024)
                output.fd.sync()
            }
        }
        moveFileAtomically(temp, target)
    } finally {
        if (temp.exists()) temp.delete()
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun MidiPlayerApp(
    initialExternalUri: Uri?,
    registerExternalUriHandler: ((Uri) -> Unit) -> Unit,
    themeMode: ThemeMode,
    onThemeModeChange: (ThemeMode) -> Unit,
) {
    val context = LocalContext.current
    val activity = context as? Activity
    remember { DesktopStore.init(context.applicationContext) }
    val library = remember { LibraryStore(context.applicationContext) }
    val songs by library.songs.collectAsState()
    val state by PlayerEngine.state.collectAsState()
    val soundFontStore = remember { PlayerEngine.soundFonts() }
    val soundFonts by soundFontStore.entries.collectAsState()
    val importState by soundFontStore.importState.collectAsState()
    val downloadStates by soundFontStore.downloadStates.collectAsState()
    val scope = rememberCoroutineScope()
    val snackbar = remember { SnackbarHostState() }

    // 浮动窗口桌面状态（位置/大小为占比，持久化恢复）
    var windows by remember {
        mutableStateOf<Map<WinId, WinState>?>(loadLayout(context))
    }
    var focusedWin by remember { mutableStateOf(WinId.PROJECT) }
    // 手机竖屏单窗口模式：当前页（与桌面窗口状态独立，旋转切换不丢）
    var phonePortrait by remember { mutableStateOf(false) }
    var phoneWinName by rememberSaveable { mutableStateOf(WinId.TRANSPORT.name) }
    val phoneWin = WinId.entries.firstOrNull { it.name == phoneWinName }
        ?: WinId.TRANSPORT
    var desktopWide by remember { mutableStateOf(true) }
    var scoreScale by remember {
        mutableFloatStateOf(
            context.getSharedPreferences("midi_player", android.content.Context.MODE_PRIVATE)
                .getFloat("score_scale", 1f).coerceIn(0.6f, 2f)
        )
    }
    // Win11 窗口动画状态：closing/minimizing 先播退出动画、播完回调
    // finishExit 才真正改 open/minimized；opening/restoring 标记本次
    // 进入要播打开/还原动画（启动恢复布局的窗口不在集合里，不播）。
    var closingWindows by remember { mutableStateOf<Set<WinId>>(emptySet()) }
    var minimizingWindows by remember { mutableStateOf<Set<WinId>>(emptySet()) }
    var openingWindows by remember { mutableStateOf<Set<WinId>>(emptySet()) }
    var restoringWindows by remember { mutableStateOf<Set<WinId>>(emptySet()) }
    fun updateWindow(id: WinId, transform: (WinState) -> WinState) {
        val current = windows ?: return
        val old = current[id] ?: return
        windows = current + (id to transform(old))
    }
    fun bringToFront(id: WinId) {
        focusedWin = id
        val current = windows ?: return
        val maxZ = current.values.maxOfOrNull { it.z } ?: 0
        if ((current[id]?.z ?: 0) < maxZ) {
            windows = current + (id to current.getValue(id).copy(z = maxZ + 1))
        }
    }
    fun openWindow(id: WinId) {
        if (phonePortrait) {
            // 手机单窗口：打开窗口 = 切到对应页（入口去重、逻辑共用）
            phoneWinName = id.name
            return
        }
        val st = windows?.get(id)
        when {
            // 退出动画中途重新打开：取消退出，反向播回（不真正关闭/隐藏）
            id in closingWindows -> {
                closingWindows = closingWindows - id
                openingWindows = openingWindows + id
            }
            id in minimizingWindows -> {
                minimizingWindows = minimizingWindows - id
                restoringWindows = restoringWindows + id
            }
            st == null -> Unit
            st.minimized -> {
                restoringWindows = restoringWindows + id
                updateWindow(id) { it.copy(open = true, minimized = false) }
            }
            !st.open -> {
                openingWindows = openingWindows + id
                updateWindow(id) { it.copy(open = true, minimized = false) }
            }
            else -> Unit // 已打开：只置顶，不重播打开动画
        }
        bringToFront(id)
    }
    // 焦点恢复（26.4.0）：关/最小化一发起就把焦点落到剩余
    // 最上层可见窗口，不等退出动画播完（旧版动画期间任务栏
    // 还选中正在消失的窗口）；中途取消退出时 openWindow
    // 的 bringToFront 会把焦点拿回来。
    fun focusFallback(excluding: WinId) {
        if (focusedWin != excluding) return
        windows?.entries
            ?.filter {
                it.key != excluding && it.value.open &&
                    !it.value.minimized &&
                    it.key !in closingWindows &&
                    it.key !in minimizingWindows
            }
            ?.maxByOrNull { it.value.z }
            ?.let { focusedWin = it.key }
    }
    fun requestCloseWindow(id: WinId) {
        if (id in closingWindows || id in minimizingWindows) return
        val st = windows?.get(id) ?: return
        if (!st.open) return
        if (st.minimized) {
            // 最小化窗口直接关（隐藏模块时走这里）：旧版直接
            // return，隐藏了还留在任务栏，入口不统一
            updateWindow(id) {
                it.copy(open = false, minimized = false,
                    maximized = false)
            }
            focusFallback(id)
            return
        }
        openingWindows = openingWindows - id
        restoringWindows = restoringWindows - id
        closingWindows = closingWindows + id
        focusFallback(id)
    }
    fun requestMinimizeWindow(id: WinId) {
        if (id in closingWindows || id in minimizingWindows) return
        val st = windows?.get(id) ?: return
        if (!st.open || st.minimized) return
        openingWindows = openingWindows - id
        restoringWindows = restoringWindows - id
        minimizingWindows = minimizingWindows + id
        focusFallback(id)
    }
    // 退出动画播完才提交：关闭清 maximized，最小化只隐藏保几何；
    // 焦点落到剩余最上层可见窗口，避免任务栏还选中已消失的窗口。
    fun finishExitWindow(id: WinId, kind: WinExitKind) {
        when (kind) {
            WinExitKind.CLOSE -> {
                closingWindows = closingWindows - id
                updateWindow(id) {
                    it.copy(open = false, minimized = false, maximized = false)
                }
            }
            WinExitKind.MINIMIZE -> {
                minimizingWindows = minimizingWindows - id
                updateWindow(id) { it.copy(minimized = true) }
            }
        }
        focusFallback(id)
    }
    fun toggleWindow(id: WinId) {
        if (phonePortrait) {
            phoneWinName = id.name
            return
        }
        val st = windows?.get(id) ?: return
        if (id in closingWindows || id in minimizingWindows) {
            openWindow(id)
        } else if (st.open && !st.minimized) {
            requestCloseWindow(id)
        } else {
            openWindow(id)
        }
    }
    fun resetLayout() {
        closingWindows = emptySet()
        minimizingWindows = emptySet()
        openingWindows = emptySet()
        restoringWindows = emptySet()
        windows = defaultLayout(desktopWide)
        focusedWin = WinId.PROJECT
    }
    var searchQuery by remember { mutableStateOf("") }
    var errorMessage by remember { mutableStateOf<String?>(null) }
    var deleteSongCandidate by remember { mutableStateOf<Song?>(null) }
    var deleteFontCandidate by remember { mutableStateOf<SoundFontEntry?>(null) }
    var exitConfirm by remember { mutableStateOf(false) }
    // 导入中状态：选择器关闭后到落库/报错之间不许静默无反馈
    var importingMidi by remember { mutableStateOf(false) }
    // 默认强制全屏（v2.0.4 用户指定）：状态栏隐藏，边缘滑动临时唤出
    var fullscreen by remember { mutableStateOf(true) }

    // 时间线 / 卷帘视图状态
    var pxPerSecond by remember { mutableFloatStateOf(28f) }
    var followPlayhead by remember { mutableStateOf(true) }
    var manualStart by remember { mutableDoubleStateOf(0.0) }
    var laneWidthPx by remember { mutableIntStateOf(0) }
    var selectedChannel by remember { mutableIntStateOf(-1) }
    val timelineView = TimelineView(pxPerSecond, followPlayhead, manualStart)

    val notificationPermissionLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.RequestPermission()
    ) { /* 拒绝也照常播放，只是通知不显示 */ }

    fun ensureNotificationPermission() {
        if (Build.VERSION.SDK_INT >= 33 &&
            ContextCompat.checkSelfPermission(
                context, Manifest.permission.POST_NOTIFICATIONS
            ) != PackageManager.PERMISSION_GRANTED
        ) {
            notificationPermissionLauncher.launch(Manifest.permission.POST_NOTIFICATIONS)
        }
    }

    fun playSong(song: Song) {
        ensureNotificationPermission()
        if (state.currentSong?.id != song.id) {
            PlayerEngine.load(song = song, autoplay = true)
            followPlayhead = true
            manualStart = 0.0
        } else {
            PlayerEngine.togglePlay()
        }
    }

    fun importMidi(uri: Uri) {
        scope.launch {
            importingMidi = true
            try {
                val song = withContext(Dispatchers.IO) { library.importFromUri(uri) }
                playSong(song)
                snackbar.showSnackbar("已导入「${song.title}」")
            } catch (e: Exception) {
                errorMessage = "导入失败：${e.message ?: "未知错误"}"
            } finally {
                importingMidi = false
            }
        }
    }

    // 大库下载入口：未下载点选/预设/每轨菜单都走这里，只触发
    // 下载+提示不切换；完成/失败由下方状态观察统一弹提示
    fun downloadSoundFont(entry: SoundFontEntry) {
        val downloading = downloadStates[entry.id]?.downloading == true
        soundFontStore.download(entry)
        scope.launch {
            snackbar.showSnackbar(
                if (downloading) {
                    "「${entry.shortName}」下载中…"
                } else {
                    "开始下载「${entry.shortName}」（${entry.sizeLabel}），" +
                        "下载完成后可选用"
                }
            )
        }
    }

    fun importSoundFontFile(file: java.io.File) {
        scope.launch {
            try {
                val entry = withContext(Dispatchers.IO) {
                    soundFontStore.importFromFile(file)
                }
                // selectSoundFont 加载成功后才切真实乐器模式（失败保持原模式）
                PlayerEngine.selectSoundFont(entry)
                snackbar.showSnackbar("音色库「${entry.name}」已导入，正在启用")
            } catch (e: Exception) {
                errorMessage = "音色库导入失败：${e.message ?: "未知错误"}"
            }
        }
    }

    fun importMidiFiles(files: List<java.io.File>) {
        if (files.isEmpty()) {
            errorMessage = "导入失败：没有选中文件，重新选一次试试"
            return
        }
        scope.launch {
            importingMidi = true
            var firstSong: Song? = null
            var imported = 0
            val failures = mutableListOf<String>()
            for (file in files) {
                try {
                    val song = withContext(Dispatchers.IO) {
                        library.importFromFile(file)
                    }
                    if (firstSong == null) firstSong = song
                    imported += 1
                } catch (e: Exception) {
                    failures.add("${file.name}：${e.message ?: "未知错误"}")
                }
            }
            importingMidi = false
            if (firstSong != null) playSong(firstSong)
            when {
                failures.isEmpty() && imported == 1 ->
                    snackbar.showSnackbar(
                        "已导入「${firstSong?.title ?: "MIDI"}」",
                    )
                failures.isEmpty() && imported > 1 ->
                    snackbar.showSnackbar("已导入 $imported 首 MIDI")
                failures.isNotEmpty() && imported > 0 ->
                    errorMessage = "已导入 $imported 首，部分失败：\n" +
                        failures.joinToString("\n")
                failures.isNotEmpty() ->
                    errorMessage = "导入失败：\n" +
                        failures.joinToString("\n")
                else ->
                    errorMessage = "导入失败：没有文件被导入，请重试"
            }
        }
    }

    // 自研 Windows 文件选择器（强制不用官方选择器）
    var pickerMode by remember { mutableStateOf<PickerMode?>(null) }
    // 保存请求判别式：同一时刻至多一份，落盘按 kind 分发，
    // 打开其它选择器/取消保存都清掉，绝不留残留串写。
    var saveRequest by remember {
        mutableStateOf<SaveRequest?>(null)
    }
    fun discardSaveRequest() {
        saveRequest?.source?.delete()
        saveRequest = null
    }
    fun importMidiPicker() {
        discardSaveRequest()
        pickerMode = PickerMode.MIDI
    }
    fun importFontPicker() {
        discardSaveRequest()
        pickerMode = PickerMode.SOUNDFONT
    }
    fun exportScorePicker() {
        discardSaveRequest()
        saveRequest = SaveRequest(
            SaveKind.SCORE, null,
            sanitizeExportFileName(
                (state.currentSong?.title ?: "乐谱") + "-乐谱.png",
                "乐谱.png",
            ),
        )
        pickerMode = PickerMode.SAVE
    }

    // 曲库同步（26.4.2）：导出生成 JSON 缓存文件后走保存
    // 选择器落盘（可再分享给另一台设备）；导入走文件选择器
    // 合并，报告（含未匹配）回显设置页同步卡
    var syncStatus by remember { mutableStateOf("") }
    var syncExportJob by remember { mutableStateOf<Job?>(null) }
    fun exportSync() {
        if (syncExportJob?.isActive == true) {
            syncStatus = "同步包正在生成，请稍候"
            return
        }
        syncExportJob = scope.launch {
            var tmp: java.io.File? = null
            try {
                val name = sanitizeExportFileName(
                    librarySyncFileName(), "library-sync.json",
                )
                val file = withContext(Dispatchers.IO) {
                    val json = LibrarySyncStore.exportJson(
                        context.applicationContext, songs,
                    )
                    // 唯一临时名：秒级文件名同秒重名不再互删
                    val f = java.io.File.createTempFile(
                        "library-sync-", ".json", context.cacheDir,
                    )
                    try {
                        f.writeText(json, Charsets.UTF_8)
                    } catch (e: Exception) {
                        f.delete()
                        throw e
                    }
                    f
                }
                tmp = file
                if (pickerMode != null) {
                    // 生成期间用户已打开别的选择器：不劫持，
                    // 本次导出作废（可重新点导出再生）
                    tmp.delete()
                    tmp = null
                    syncStatus = "同步包导出已取消：" +
                        "文件选择器正在使用，请重试"
                    return@launch
                }
                discardSaveRequest()
                saveRequest = SaveRequest(SaveKind.SYNC, file, name)
                tmp = null
                pickerMode = PickerMode.SAVE
            } catch (e: CancellationException) {
                tmp?.delete()
                throw e
            } catch (e: Exception) {
                tmp?.delete()
                syncStatus = "同步包导出失败：" +
                    (e.message ?: "未知错误")
            }
        }
    }
    fun importSyncFile(file: java.io.File) {
        scope.launch {
            try {
                val report = withContext(Dispatchers.IO) {
                    LibrarySyncStore.importJson(
                        context.applicationContext,
                        readLibrarySyncFile(file),
                        songs,
                        soundFonts.map { it.id }.toSet(),
                    )
                }
                syncStatus = "导入合并完成：收藏 " +
                    "${report.favoritesApplied}、播放列表 " +
                    "${report.playlistsAlive}、每轨音色 " +
                    "${report.timbresApplied}、播放记忆 " +
                    "${report.playbackApplied}" +
                    if (report.unmatchedSongKeys.isNotEmpty()) {
                        "；本机缺同名曲目 " +
                            "${report.unmatchedSongKeys.size} 首" +
                            "（条目已保留，导入同名文件后生效）"
                    } else {
                        ""
                    } +
                    if (report.warnings.isNotEmpty()) {
                        "；" + report.warnings.joinToString("；")
                    } else {
                        ""
                    }
                snackbar.showSnackbar("曲库同步包已导入合并")
            } catch (e: Exception) {
                syncStatus = "同步包导入失败：" +
                    (e.message ?: "未知错误")
                errorMessage = syncStatus
            }
        }
    }
    // 卷帘窗三模式（26.4.2）：0 卷帘 / 1 MIDI 编辑 / 2 歌词和弦
    var rollMode by remember { mutableIntStateOf(0) }

    // MC 工坊导出（G 性能流式不常驻）：面板生成的导出文件
    // 拷贝一份唯一名缓存临时文件进 saveRequest（判别式
    // WORKSHOP），选择器落盘时原子拷贝，取消/成功即删源，
    // 失败保留源。生成 Job 防重入，见 WindowContent 工坊窗。
    var workshopExportJob by remember {
        mutableStateOf<Job?>(null)
    }
    // 注入存档副本：选择器选中的解密存档 zip + 时间戳（防重复触发）
    var workshopSavePick by remember {
        mutableStateOf<Pair<java.io.File, Long>?>(null)
    }
    // 导出记录（开始菜单磁贴）：文件名 + 类型 + 时间，存偏好，留最近 20 条
    var exportHistory by remember {
        mutableStateOf(loadExportHistory(context))
    }
    var exportHistoryOpen by remember { mutableStateOf(false) }
    fun recordExport(kind: String, fileName: String) {
        // 唯一写入方 ExportHistoryStore：读最新落盘再追加，
        // 不用内存旧列表覆盖工坊刚写的记录
        exportHistory = ExportHistoryStore.record(context, kind, fileName)
            .map { ExportRecord(it.kind, it.fileName, it.timeMs) }
    }
    fun exportWorkshopTo(
        file: java.io.File,
        request: SaveRequest,
    ) {
        val source = request.source
        if (source == null || !source.isFile) {
            errorMessage = "工坊导出失败：导出源文件已失效，" +
                "请重新导出"
            return
        }
        scope.launch {
            try {
                withContext(Dispatchers.IO) {
                    // 原子拷贝：失败不动目标、不删源，可重试
                    copyFileAtomically(source, file)
                }
                source.delete()
                recordExport("MC 工坊", file.name)
                snackbar.showSnackbar("已导出：${file.name}")
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                // 源保留并恢复请求，下次导出前统一清理
                saveRequest = request
                errorMessage = "工坊导出失败：" +
                    (e.message ?: "未知错误")
            }
        }
    }
    fun exportScoreTo(file: java.io.File) {
        val parsed = state.parsed
        if (parsed == null) {
            errorMessage = "乐谱导出失败：没有打开的曲目"
            return
        }
        val channel = selectedChannel
        val title = state.currentSong?.title ?: "乐谱"
        scope.launch {
            try {
                withContext(Dispatchers.IO) {
                    if (file.isDirectory) {
                        throw java.io.IOException(
                            "目标是文件夹：${file.name}",
                        )
                    }
                    val parent = file.absoluteFile.parentFile
                        ?: throw java.io.IOException("目标路径无效")
                    // 先写同目录临时文件，成功才原子覆盖：
                    // 生成失败不毁已有旧导出
                    val temp = java.io.File.createTempFile(
                        ".mc-score-", ".tmp", parent,
                    )
                    try {
                        ScoreRenderer.exportPng(
                            parsed, channel, title, temp,
                        )
                        moveFileAtomically(temp, file)
                    } finally {
                        if (temp.exists()) temp.delete()
                    }
                }
                recordExport("乐谱 PNG", file.name)
                snackbar.showSnackbar("乐谱已导出：${file.name}")
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                errorMessage = "乐谱导出失败：" +
                    (e.message ?: "未知错误")
            }
        }
    }

    fun applyFullscreen() {
        val act = activity ?: return
        val controller = WindowCompat.getInsetsController(act.window, act.window.decorView)
        if (fullscreen) {
            controller.systemBarsBehavior =
                WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
            controller.hide(WindowInsetsCompat.Type.systemBars())
        } else {
            controller.show(WindowInsetsCompat.Type.systemBars())
        }
    }

    fun toggleFullscreen() {
        fullscreen = !fullscreen
        applyFullscreen()
    }

    // 启动即强制全屏；从后台回来系统栏可能被恢复，fullscreen 变化时重申
    LaunchedEffect(fullscreen) { applyFullscreen() }

    fun seekTo(time: Double) {
        PlayerEngine.seekTo(time)
        if (!followPlayhead) {
            val window = timelineView.windowSeconds(laneWidthPx)
            if (time < manualStart || time > manualStart + window) {
                manualStart = max(0.0, time - window * 0.25)
            }
        }
    }

    LaunchedEffect(songs) { PlayerEngine.setPlaylist(songs) }
    // 布局持久化防抖：置顶/拖动提交都会改 windows，逐次同步序列化
    // JSON 写盘是拖动起手卡顿来源之一；合并到静默 400ms 后写一次。
    LaunchedEffect(windows) {
        val snapshot = windows ?: return@LaunchedEffect
        delay(400)
        saveLayout(context, snapshot)
    }
    LaunchedEffect(Unit) {
        registerExternalUriHandler { uri -> importMidi(uri) }
        if (initialExternalUri != null) importMidi(initialExternalUri)
    }
    // 下载完成/失败提示（状态从 downloading 翻到结束时弹一次）
    var prevDownloadStates by remember {
        mutableStateOf<Map<String, SoundFontDownloadState>>(emptyMap())
    }
    LaunchedEffect(downloadStates) {
        for ((id, st) in downloadStates) {
            val prev = prevDownloadStates[id]
            if (prev?.downloading == true && !st.downloading) {
                val name = timbreShortLabel(id)
                if (st.error != null) {
                    snackbar.showSnackbar("「$name」${st.error}")
                } else if (st.progress >= 1f) {
                    snackbar.showSnackbar(
                        "「$name」下载完成，可在音色窗选用"
                    )
                }
            }
        }
        prevDownloadStates = downloadStates
    }
    LaunchedEffect(state.errorMessage) {
        val message = state.errorMessage
        if (message != null) {
            errorMessage = message
            PlayerEngine.clearError()
        }
    }
    // 卷帘选中轨：换曲后默认第一轨，选中轨不存在时回落第一轨
    LaunchedEffect(state.parsed) {
        val channels = state.parsed?.channels.orEmpty()
        if (channels.none { it.channel == selectedChannel }) {
            selectedChannel = channels.firstOrNull()?.channel ?: -1
        }
    }


    // 窗口内容共用：桌面浮动窗口与手机单窗口页同一份逻辑，不双写
    @Composable
    fun WindowContent(id: WinId, isWide: Boolean) {
        val parsed = state.parsed
        when (id) {
            WinId.TRANSPORT -> TransportPanel(
                state = state,
                onTogglePlay = {
                    ensureNotificationPermission()
                    PlayerEngine.togglePlay()
                },
                onImportMidi = {
                    importMidiPicker()
                },
                onOpenSound = {
                    openWindow(WinId.SOUND)
                },
                onOpenWindow = { openWindow(it) },
            )
            WinId.MIXER -> {
                if (parsed == null) {
                    EmptyWindowHint(
                        "打开曲目后显示混音台",
                    )
                } else {
                    MixerPanel(
                        parsed = parsed,
                        state = state,
                        selectedChannel =
                            selectedChannel,
                        onSelectChannel = {
                            selectedChannel = it
                        },
                    )
                }
            }
            WinId.PROJECT -> {
                Column(Modifier.fillMaxSize()) {
                    Box(
                        Modifier.weight(1f)
                            .fillMaxWidth(),
                    ) {
                        if (parsed == null) {
                            EmptyProject(
                                onImportMidi = {
                                    importMidiPicker()
                                },
                                onOpenLibrary = {
                                    openWindow(
                                        WinId.LIBRARY,
                                    )
                                },
                            )
                        } else {
                            TracksArea(
                                parsed = parsed,
                                state = state,
                                view = timelineView,
                                wide = isWide,
                                selectedChannel =
                                    selectedChannel,
                                onSelectChannel = {
                                    selectedChannel = it
                                },
                                onLaneWidth = {
                                    laneWidthPx = it
                                },
                                onSeek = { seekTo(it) },
                                onScrollTimeline = { delta ->
                                    val dur = state.parsed?.duration ?: 0.0
                                    val window = if (laneWidthPx > 0) {
                                        laneWidthPx / pxPerSecond.toDouble()
                                    } else {
                                        8.0
                                    }
                                    val current = if (followPlayhead) {
                                        val page = floor(
                                            PlayerEngine.positionNow() / window,
                                        )
                                        (page * window).coerceIn(
                                            0.0, max(0.0, dur),
                                        )
                                    } else {
                                        manualStart
                                    }
                                    followPlayhead = false
                                    manualStart = (current + delta)
                                        .coerceIn(0.0, max(0.0, dur))
                                },
                                onPinchZoom = { factor, anchorTime, anchorX ->
                                    val newPps = (pxPerSecond * factor)
                                        .coerceIn(2f, 200f)
                                    pxPerSecond = newPps
                                    followPlayhead = false
                                    val dur = state.parsed?.duration ?: 0.0
                                    manualStart = (anchorTime -
                                        anchorX / newPps)
                                        .coerceIn(0.0, max(0.0, dur))
                                },
                                onOpenSound = {
                                    openWindow(WinId.SOUND)
                                },
                            )
                        }
                    }
                    Row(
                        Modifier.fillMaxWidth()
                            .background(Win.MenuBar)
                            .padding(
                                horizontal = 8.dp,
                                vertical = 2.dp,
                            ),
                        verticalAlignment =
                            Alignment.CenterVertically,
                    ) {
                        WinToggleButton(
                            label = "跟随",
                            selected = followPlayhead,
                            onClick = {
                                followPlayhead =
                                    !followPlayhead
                            },
                        )
                        Spacer(Modifier.width(10.dp))
                        Text(
                            "缩放",
                            style = MaterialTheme
                                .typography.bodySmall,
                            color = Win.TextDim,
                        )
                        Slider(
                            value = pxPerSecond,
                            onValueChange = {
                                pxPerSecond = it
                            },
                            valueRange = 2f..200f,
                            modifier = Modifier
                                .width(140.dp),
                        )
                        TimelineScrollbar(
                            state = state,
                            view = timelineView,
                            laneWidthPx = laneWidthPx,
                            onManualScroll = { start ->
                                followPlayhead = false
                                manualStart = start
                            },
                            modifier = Modifier
                                .weight(1f),
                        )
                    }
                }
            }
            WinId.ROLL -> {
                if (parsed == null) {
                    EmptyWindowHint(
                        "打开曲目后显示钢琴卷帘 / MIDI 编辑 / 歌词和弦",
                    )
                } else {
                    Column(Modifier.fillMaxSize()) {
                        Row(
                            Modifier.fillMaxWidth()
                                .background(Win.MenuBar)
                                .padding(
                                    horizontal = 8.dp,
                                    vertical = 4.dp,
                                ),
                        ) {
                            WinCapsuleTabs(
                                labels = listOf(
                                    "钢琴卷帘", "MIDI 编辑", "歌词和弦",
                                ),
                                selectedIndex = rollMode,
                            ) { rollMode = it }
                        }
                        Box(
                            Modifier.weight(1f).fillMaxWidth(),
                        ) {
                            when (rollMode) {
                                1 -> {
                                    // 导出回执契约（26.4.6）：落盘/入库
                                    // 成功才回报 true，编辑器据此清
                                    // dirty 删草稿；失败/取消回报
                                    // false 保留 dirty 可重试。旧
                                    // onExport 与新契约共用同一落盘
                                    // 逻辑，避免两份实现漂移。
                                    val exportEdited:
                                        (ByteArray, String, (Boolean) -> Unit) -> Unit =
                                        { bytes, name, onResult ->
                                            scope.launch {
                                                var reported = false
                                                fun report(ok: Boolean) {
                                                    if (!reported) {
                                                        reported = true
                                                        onResult(ok)
                                                    }
                                                }
                                                try {
                                                    val song =
                                                        withContext(
                                                            Dispatchers.IO,
                                                        ) {
                                                            // 净化文件名 +
                                                            // 唯一临时目录：
                                                            // 标题含 ../ 不
                                                            // 写出 cacheDir，
                                                            // 同名并发不互删，
                                                            // 导入曲名保原名
                                                            val safeName =
                                                                sanitizeExportFileName(
                                                                    name,
                                                                    "未命名-编辑.mid",
                                                                )
                                                            val dir =
                                                                java.nio.file.Files
                                                                    .createTempDirectory(
                                                                        context
                                                                            .cacheDir
                                                                            .toPath(),
                                                                        "midi-edit-",
                                                                    ).toFile()
                                                            val tmp =
                                                                java.io.File(
                                                                    dir, safeName,
                                                                )
                                                            try {
                                                                tmp.writeBytes(
                                                                    bytes,
                                                                )
                                                                library
                                                                    .importFromFile(
                                                                        tmp,
                                                                    )
                                                            } finally {
                                                                tmp.delete()
                                                                dir.delete()
                                                            }
                                                        }
                                                    report(true)
                                                    snackbar.showSnackbar(
                                                        "已保存到曲库：" +
                                                            song.title,
                                                    )
                                                } catch (
                                                    e: CancellationException
                                                ) {
                                                    report(false)
                                                    throw e
                                                } catch (e: Exception) {
                                                    report(false)
                                                    errorMessage =
                                                        "编辑导出失败：" +
                                                            (e.message
                                                                ?: "未知错误")
                                                }
                                            }
                                        }
                                    MidiEditorScreen(
                                        parsed = parsed,
                                        title = state.currentSong
                                            ?.title ?: "未命名",
                                        onExport = { bytes, name ->
                                            exportEdited(bytes, name) {}
                                        },
                                        onExportWithResult = exportEdited,
                                        onClose = { rollMode = 0 },
                                    )
                                }
                                2 -> {
                                    val position by PlayerEngine
                                        .positionFlow
                                        .collectAsState()
                                    Column(
                                        Modifier.fillMaxSize()
                                            .verticalScroll(
                                                rememberScrollState(),
                                            )
                                            .padding(12.dp),
                                    ) {
                                        LyricsChordsPanel(
                                            parsed = parsed,
                                            position = position,
                                            moduleNumber = "01",
                                            isPlaying =
                                                state.isPlaying,
                                            onSeek = { seekTo(it) },
                                        )
                                    }
                                }
                                else -> PianoRollEditor(
                                    parsed = parsed,
                                    state = state,
                                    view = timelineView,
                                    wide = isWide,
                                    selectedChannel =
                                        selectedChannel,
                                    onSeek = { seekTo(it) },
                                    onClose = {
                                        requestCloseWindow(
                                            WinId.ROLL,
                                        )
                                    },
                                )
                            }
                        }
                    }
                }
            }
            WinId.SCORE -> {
                if (parsed == null) {
                    EmptyWindowHint("打开曲目后显示五线谱")
                } else {
                    ScoreWindowContent(
                        parsed = parsed,
                        state = state,
                        selectedChannel =
                            selectedChannel,
                        scale = scoreScale,
                        onScaleChange = { value ->
                            scoreScale = value
                            context
                                .getSharedPreferences(
                                    "midi_player",
                                    android.content
                                        .Context
                                        .MODE_PRIVATE,
                                ).edit()
                                .putFloat(
                                    "score_scale",
                                    value,
                                ).apply()
                        },
                        onSeek = { seekTo(it) },
                        onExport = {
                            exportScorePicker()
                        },
                    )
                }
            }
            WinId.LIBRARY -> LibraryPanel(
                songs = songs,
                state = state,
                query = searchQuery,
                onQueryChange = {
                    searchQuery = it
                },
                onPlaySong = { playSong(it) },
                onDeleteSong = {
                    deleteSongCandidate = it
                },
                onImportMidi = {
                    importMidiPicker()
                },
            )
            WinId.SOUND -> SoundPanel(
                state = state,
                soundFonts = soundFonts,
                importState = importState,
                downloadStates = downloadStates,
                onDownloadFont = { downloadSoundFont(it) },
                onImportFont = {
                    importFontPicker()
                },
                onDeleteFont = {
                    deleteFontCandidate = it
                },
            )
            WinId.SETTINGS -> Win11SettingsPanel(
                state = state,
                themeMode = themeMode,
                onThemeModeChange = onThemeModeChange,
                followPlayhead = followPlayhead,
                fullscreen = fullscreen,
                onToggleFollow = { followPlayhead = !followPlayhead },
                onToggleFullscreen = { toggleFullscreen() },
                // 重置后重开设置窗，免得点完窗口消失找不到
                onResetLayout = {
                    resetLayout()
                    openWindow(WinId.SETTINGS)
                },
                songs = songs,
                library = library,
                soundFonts = soundFonts,
                onOpenWindow = { openWindow(it) },
                onCloseWindow = { requestCloseWindow(it) },
                syncStatus = syncStatus,
                onExportSync = { exportSync() },
                onImportSync = {
                    discardSaveRequest()
                    pickerMode = PickerMode.SYNC_IMPORT
                },
            )
            WinId.ABOUT -> AboutPanel()
            WinId.LICENSE -> LicensePanel()
            WinId.WORKSHOP -> WorkshopPanel(
                currentSong = state.currentSong,
                songs = songs,
                mutedChannels =
                    state.mutedChannels,
                soloChannels = state.soloChannels,
                channelUserVolumes =
                    state.channelUserVolumes,
                transpose = state.transpose,
                savePick = workshopSavePick,
                onPickSave = {
                    discardSaveRequest()
                    pickerMode =
                        PickerMode.WORKSHOP_SAVE
                },
                onExport = { exportFile, fileName ->
                    // 防重入：上一次拷贝未完成时拒绝新导出，
                    // 后完成者不再删先完成者已交选择器的源文件
                    if (workshopExportJob?.isActive == true) {
                        errorMessage = "工坊导出正在准备，请稍候"
                    } else {
                        // 导出已是缓存文件（注入流式生成，不整
                        // 读内存）；流式拷贝一份唯一名临时文件
                        // 给保存选择器，分享缓存原件保留
                        workshopExportJob = scope.launch {
                            var tmp: java.io.File? = null
                            try {
                                val copied =
                                    withContext(Dispatchers.IO) {
                                        if (!exportFile.isFile) {
                                            throw java.io.IOException(
                                                "导出源文件已失效，" +
                                                    "请重新导出",
                                            )
                                        }
                                        val f = java.io.File
                                            .createTempFile(
                                                "workshop-export-",
                                                ".tmp",
                                                context.cacheDir,
                                            )
                                        try {
                                            exportFile.inputStream()
                                                .use { input ->
                                                    f.outputStream()
                                                        .use { out ->
                                                            input.copyTo(
                                                                out,
                                                                64 * 1024,
                                                            )
                                                        }
                                                }
                                        } catch (e: Exception) {
                                            f.delete()
                                            throw e
                                        }
                                        f
                                    }
                                tmp = copied
                                if (pickerMode != null) {
                                    // 拷贝期间别的选择器已打开：
                                    // 不劫持，本次导出作废
                                    tmp.delete()
                                    tmp = null
                                    errorMessage = "工坊导出已取消：" +
                                        "文件选择器正在使用，请重试"
                                    return@launch
                                }
                                discardSaveRequest()
                                saveRequest = SaveRequest(
                                    SaveKind.WORKSHOP, copied,
                                    sanitizeExportFileName(
                                        fileName, "mc-workshop-export",
                                    ),
                                )
                                tmp = null
                                pickerMode = PickerMode.SAVE
                            } catch (e: CancellationException) {
                                tmp?.delete()
                                throw e
                            } catch (e: Exception) {
                                tmp?.delete()
                                errorMessage = "工坊导出失败：" +
                                    (e.message ?: "未知错误")
                            }
                        }
                    }
                },
            )
        }
    }

    val scheme = MaterialTheme.colorScheme
    // 根布局：Surface 提供 contentColor=onBackground（v0.1.4 黑字黑底修复）。
    // safeDrawingPadding = 系统栏 + 刘海/挖孔 + 键盘(IME) 并集避让：
    // 全屏沉浸时系统栏 inset 为 0 只避挖孔；键盘弹起时整体上移不遮
    // 搜索框；横屏挖孔在侧边同样避让，不与状态/导航/底栏重叠。
    Surface(
        color = scheme.background,
        contentColor = scheme.onBackground,
        modifier = Modifier.fillMaxSize(),
    ) {
        Box(
            Modifier.fillMaxSize().safeDrawingPadding(),
        ) {
            BoxWithConstraints(Modifier.fillMaxSize()) {
                val wide = maxWidth >= 840.dp
                // 手机竖屏：单窗口全屏 + 底部导航；平板/横屏保留多窗口桌面
                val phone = maxWidth < 720.dp && maxHeight >= maxWidth
                LaunchedEffect(phone) { phonePortrait = phone }
                if (phone) {
                    val trackGroup = listOf(
                        WinId.PROJECT, WinId.MIXER, WinId.ROLL, WinId.SCORE,
                    )
                    val settingsGroup = listOf(
                        WinId.SETTINGS, WinId.SOUND,
                        WinId.ABOUT, WinId.LICENSE,
                    )
                    Column(Modifier.fillMaxSize()) {
                        // 手机顶栏：一排（标题+当前曲+导入），无窗口按钮/日期
                        Row(
                            Modifier.fillMaxWidth().height(56.dp)
                                .background(winTitleBarBrush(focused = true))
                                .padding(horizontal = 12.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(10.dp),
                        ) {
                            Box(
                                Modifier.size(32.dp)
                                    .clip(WinRadius.Small)
                                    .background(Win.PanelHigh)
                                    .border(
                                        1.dp,
                                        Win.Border,
                                        WinRadius.Small,
                                    ),
                                contentAlignment = Alignment.Center,
                            ) {
                                WinVectorIcon(
                                    WinIconKind.WORKSHOP,
                                    tint = Win.TextMain,
                                    modifier = Modifier.size(18.dp),
                                )
                            }
                            Column(Modifier.weight(1f)) {
                                Text(
                                    "MC音乐工坊",
                                    fontSize = 16.sp,
                                    fontWeight = FontWeight.Bold,
                                    color = Win.TextMain,
                                    maxLines = 1,
                                )
                                Text(
                                    state.currentSong?.title ?: "未打开曲目",
                                    fontSize = 11.sp,
                                    color = Win.TextDim,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                )
                            }
                            WinToolButton(
                                label = "导入 MIDI",
                                icon = WinIconKind.IMPORT,
                                primary = true,
                                onClick = { importMidiPicker() },
                            )
                        }
                        val phoneParsed = state.parsed
                        if (phoneParsed != null &&
                            phoneParsed.lyrics.isNotEmpty()
                        ) {
                            LyricLineView(parsed = phoneParsed)
                        }
                        // 子页签：音轨组 / 设置组内部切换（胶囊）
                        when (phoneWin) {
                            in trackGroup -> WinCapsuleTabs(
                                labels = trackGroup.map { it.title },
                                selectedIndex = trackGroup.indexOf(phoneWin),
                                modifier = Modifier.fillMaxWidth()
                                    .padding(horizontal = 12.dp, vertical = 8.dp),
                            ) { index ->
                                phoneWinName = trackGroup[index].name
                            }
                            in settingsGroup -> WinCapsuleTabs(
                                labels = listOf("设置", "音色", "关于", "许可证"),
                                selectedIndex = settingsGroup.indexOf(phoneWin),
                                modifier = Modifier.fillMaxWidth()
                                    .padding(horizontal = 12.dp, vertical = 8.dp),
                            ) { index ->
                                phoneWinName = settingsGroup[index].name
                            }
                            else -> Unit
                        }
                        Box(
                            Modifier.weight(1f).fillMaxWidth()
                                .background(Win.LaneOdd),
                        ) {
                            GridBackground()
                            // 页切换与底部导航选中态同步：同一 phoneWin
                            // 驱动，页面淡入上移、导航绿点/字色同帧过渡
                            key(phoneWin) {
                            ModuleEnter(
                                0,
                                Modifier.fillMaxSize(),
                                baseDelayMs = 0L,
                                stepMs = 0L,
                            ) {
                            when (phoneWin) {
                                WinId.TRANSPORT -> Column(
                                    Modifier.fillMaxSize()
                                        .verticalScroll(rememberScrollState())
                                        .padding(horizontal = 20.dp, vertical = 20.dp),
                                    verticalArrangement =
                                        Arrangement.spacedBy(12.dp),
                                ) {
                                    // 播放页大标题：字距小标签 + 曲名大字 + 元信息灰字
                                    Text(
                                        "MC 音乐工坊",
                                        color = Win.TextDim,
                                        fontSize = 11.sp,
                                        fontWeight = FontWeight.Bold,
                                        letterSpacing = 3.sp,
                                        maxLines = 1,
                                    )
                                    Text(
                                        state.currentSong?.title ?: "未打开曲目",
                                        fontSize = 30.sp,
                                        lineHeight = 36.sp,
                                        fontWeight = FontWeight.Bold,
                                        color = Win.TextMain,
                                        maxLines = 2,
                                        overflow = TextOverflow.Ellipsis,
                                    )
                                    Text(
                                        state.currentSong?.subtitle
                                            ?: "点右上角「导入 MIDI」，或去曲库选一首。",
                                        color = Win.TextDim,
                                        fontSize = 13.sp,
                                        maxLines = 2,
                                        overflow = TextOverflow.Ellipsis,
                                    )
                                    Box(
                                        Modifier.fillMaxWidth().height(148.dp)
                                            .clip(WinRadius.Inner)
                                            .border(
                                                1.dp, Win.Border,
                                                WinRadius.Inner,
                                            ),
                                    ) {
                                        WindowContent(
                                            WinId.TRANSPORT, isWide = false,
                                        )
                                    }
                                    if (state.currentSong == null) {
                                        Row(
                                            horizontalArrangement =
                                                Arrangement.spacedBy(8.dp),
                                        ) {
                                            WinToolButton(
                                                label = "导入 MIDI",
                                                icon = WinIconKind.IMPORT,
                                                primary = true,
                                                onClick = {
                                                    importMidiPicker()
                                                },
                                            )
                                            WinToolButton(
                                                label = "曲库",
                                                icon = WinIconKind.LIBRARY,
                                                onClick = {
                                                    phoneWinName =
                                                        WinId.LIBRARY.name
                                                },
                                            )
                                        }
                                    } else {
                                        Row(
                                            horizontalArrangement =
                                                Arrangement.spacedBy(8.dp),
                                        ) {
                                            WinToolButton(
                                                label = "混音台",
                                                icon = WinIconKind.MIXER,
                                                onClick = {
                                                    phoneWinName =
                                                        WinId.MIXER.name
                                                },
                                            )
                                            WinToolButton(
                                                label = "MC 工坊",
                                                icon = WinIconKind.WORKSHOP,
                                                onClick = {
                                                    phoneWinName =
                                                        WinId.WORKSHOP.name
                                                },
                                            )
                                            WinToolButton(
                                                label = "导出记录",
                                                icon = WinIconKind.CLOCK,
                                                onClick = {
                                                    exportHistoryOpen = true
                                                },
                                            )
                                        }
                                    }
                                }
                                WinId.LIBRARY, WinId.SOUND,
                                WinId.SETTINGS, WinId.ABOUT,
                                WinId.LICENSE -> Box(
                                    Modifier.fillMaxSize(),
                                ) {
                                    WindowContent(phoneWin, isWide = false)
                                }
                                else -> WindowContent(phoneWin, isWide = false)
                            }
                            }
                            }
                        }
                        ProgressRow(state = state)
                        // 底部导航：纯文字 + 选中绿点，与页切换动画同步
                        Row(
                            Modifier.fillMaxWidth()
                                .padding(
                                    start = 12.dp, end = 12.dp,
                                    top = 4.dp, bottom = 10.dp,
                                )
                                .height(54.dp)
                                .shadow(16.dp, WinRadius.Capsule)
                                .clip(WinRadius.Capsule)
                                .background(Win.BarGlass)
                                .border(
                                    1.dp, Win.GlassHighlight,
                                    WinRadius.Capsule,
                                )
                                .padding(horizontal = 6.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            val navItems = listOf(
                                "走带" to WinId.TRANSPORT,
                                "音轨" to WinId.PROJECT,
                                "工坊" to WinId.WORKSHOP,
                                "曲库" to WinId.LIBRARY,
                                "设置" to WinId.SETTINGS,
                            ).filter { !DesktopStore.isHidden(it.second) }
                            for ((label, target) in navItems) {
                                val selected = when (target) {
                                    WinId.PROJECT -> phoneWin in trackGroup
                                    WinId.SETTINGS ->
                                        phoneWin in settingsGroup
                                    else -> phoneWin == target
                                }
                                Box(
                                    Modifier.weight(1f).fillMaxHeight()
                                        .clickable(role = Role.Tab) {
                                            // 已在组内时保留子页，不跳回组首
                                            if (!selected ||
                                                (target != WinId.PROJECT &&
                                                    target != WinId.SETTINGS)
                                            ) {
                                                phoneWinName = target.name
                                            }
                                        },
                                    contentAlignment = Alignment.Center,
                                ) {
                                    val navColor by animateColorAsState(
                                        if (selected) {
                                            Win.TextMain
                                        } else {
                                            Win.TextDim
                                        },
                                        tween(180),
                                        label = "navColor",
                                    )
                                    val navDot by animateFloatAsState(
                                        if (selected) 1f else 0f,
                                        tween(180),
                                        label = "navDot",
                                    )
                                    Column(
                                        horizontalAlignment =
                                            Alignment.CenterHorizontally,
                                    ) {
                                        Text(
                                            label,
                                            fontSize = 14.sp,
                                            fontWeight = if (selected) {
                                                FontWeight.Bold
                                            } else {
                                                FontWeight.Normal
                                            },
                                            color = navColor,
                                            maxLines = 1,
                                        )
                                        Box(
                                            Modifier.padding(top = 3.dp)
                                                .size(5.dp)
                                                .graphicsLayer {
                                                    alpha = navDot
                                                    scaleX = navDot
                                                    scaleY = navDot
                                                }
                                                .background(
                                                    Win.TextMain, CircleShape,
                                                ),
                                        )
                                    }
                                }
                            }
                        }
                    }
                } else {
                Column(Modifier.fillMaxSize()) {
                    // 标题行已隐藏（v2.0.4）：菜单行顶到最上，
                    // 最小化/关闭挪到菜单行右端，空间让给工具栏与桌面
                    WinMenuBar(
                        state = state,
                        followPlayhead = followPlayhead,
                        fullscreen = fullscreen,
                        windows = windows ?: emptyMap(),
                        onImportMidi = { importMidiPicker() },
                        onImportFont = { importFontPicker() },
                        onExportScore = { exportScorePicker() },
                        onOpenWindow = { openWindow(it) },
                        onToggleWindow = { toggleWindow(it) },
                        onResetLayout = { resetLayout() },
                        onDeleteCurrent = {
                            state.currentSong?.let { deleteSongCandidate = it }
                        },
                        onExit = { exitConfirm = true },
                        onToggleFollow = { followPlayhead = !followPlayhead },
                        onToggleFullscreen = { toggleFullscreen() },
                        onZoom = { factor ->
                            pxPerSecond = (pxPerSecond * factor).coerceIn(2f, 200f)
                        },
                        ensureNotificationPermission = {
                            ensureNotificationPermission()
                        },
                        themeMode = themeMode,
                        onThemeModeChange = onThemeModeChange,
                        onMinimize = { activity?.moveTaskToBack(true) },
                        onClose = { exitConfirm = true },
                    )
                    WinToolbar(
                        state = state,
                        songs = songs,
                        onImportMidi = { importMidiPicker() },
                        onOpenWindow = { openWindow(it) },
                    )
                    // 走带已窗口化（WinId.TRANSPORT，默认顶部平铺，可拖可缩放/关闭后任务栏重开）
                    val parsed = state.parsed
                    if (parsed != null && parsed.lyrics.isNotEmpty()) {
                        LyricLineView(parsed = parsed)
                    }
                    // 桌面区：全部面板为可拖动/缩放的浮动窗口
                    Box(Modifier.weight(1f).fillMaxWidth()) {
                        BoxWithConstraints(Modifier.fillMaxSize()) {
                            val deskW = maxWidth
                            val deskH = maxHeight
                            val isWide = deskW >= 840.dp
                            LaunchedEffect(isWide) {
                                desktopWide = isWide
                                if (windows == null) {
                                    windows = defaultLayout(isWide)
                                }
                            }
                            val wins = windows ?: defaultLayout(isWide)
                            // 桌面图标 + 小部件层（26.3.7，窗口之下）；
                            // 26.3.9 录入 GraphicsLayer 供窗口真模糊
                            val backdropLayer = rememberGraphicsLayer()
                            SideEffect { WinBackdrop.layer = backdropLayer }
                            // 离开组合清引用（26.4.0）：旧版不清，
                            // 窗口模糊会去画已释放的 GraphicsLayer
                            // 有崩溃风险；只清自己那份防误清新层
                            DisposableEffect(backdropLayer) {
                                onDispose {
                                    if (WinBackdrop.layer ===
                                        backdropLayer
                                    ) {
                                        WinBackdrop.layer = null
                                        WinBackdrop.recordedW = 0
                                        WinBackdrop.recordedH = 0
                                        WinBackdrop.dirty.value = true
                                    }
                                }
                            }
                            // 桌面内容真变化才重录（26.4.0 修每帧
                            // 重录）：旧版组合里无条件置 dirty，
                            // 小部件进度每帧重组 -> 整层桌面 +
                            // 全部窗口模糊每帧重录，性能反噬。
                            // 进度条在模糊里看不清，不跟进度；
                            // 配置/主题/曲名/播放态变化才重录，
                            // 图标拖动落位走 config 变化覆盖。
                            LaunchedEffect(
                                DesktopStore.config,
                                Win.isDark,
                                state.currentSong?.id,
                                state.isPlaying,
                            ) {
                                WinBackdrop.dirty.value = true
                            }
                            val desktopCovered = wins.values.any {
                                it.open && !it.minimized && it.maximized
                            }
                            val backdropDensity = LocalDensity.current
                            Box(
                                Modifier.fillMaxSize()
                                    .onGloballyPositioned { coords ->
                                        val pos = coords.positionInRoot()
                                        WinBackdrop.desktopTopDp =
                                            pos.y / backdropDensity.density
                                        WinBackdrop.desktopLeftDp =
                                            pos.x / backdropDensity.density
                                    }
                                    .drawWithContent {
                                    val needRecord = WinBackdrop.dirty.value ||
                                        WinBackdrop.recordedW != size.width.toInt() ||
                                        WinBackdrop.recordedH != size.height.toInt()
                                    if (needRecord) {
                                        // 显式传 size/density（同
                                        // winBackdropBlur）：默认
                                        // IntSize.Zero + density=1
                                        // 会让采样层无缓冲、网格/
                                        // 图标 dp 换算错位，窗口
                                        // 模糊采到的是空层。
                                        backdropLayer.record(
                                            density = this,
                                            layoutDirection =
                                                layoutDirection,
                                            size = IntSize(
                                                size.width.roundToInt()
                                                    .coerceAtLeast(1),
                                                size.height.roundToInt()
                                                    .coerceAtLeast(1),
                                            ),
                                        ) {
                                            this@drawWithContent.drawContent()
                                        }
                                        WinBackdrop.recordedW =
                                            size.width.toInt()
                                        WinBackdrop.recordedH =
                                            size.height.toInt()
                                        WinBackdrop.dirty.value = false
                                        WinBackdrop.version.value++
                                    }
                                    // 活层直绘（26.4.0）：旧版画缓存层，
                                    // dirty 不置位时拖图标/小部件进度
                                    // 视觉冻结；现在录制只供窗口模糊
                                    // 采样，桌面本身永远画活内容，
                                    // 重录仅发生在 dirty 的那一帧。
                                    drawContent()
                                },
                            ) {
                                // 桌面渐变进采样层（26.4.5）：旧版
                                // 渐变挂在 modifier background 上，
                                // drawWithContent 录制只录 content，
                                // 窗口模糊采不到渐变、只剩网格/图标
                                // 浮在透明底上，模糊几乎看不出来。
                                // 现作采样层首个子层，活绘与录制
                                // 同一份，模糊里透出完整桌面光感。
                                Box(
                                    Modifier.fillMaxSize().background(
                                        Brush.radialGradient(
                                            colors = if (Win.isDark) {
                                                listOf(
                                                    Color(0xFF2B2B30),
                                                    Color(0xFF0A0A0B),
                                                )
                                            } else {
                                                listOf(
                                                    Color(0xFFFFFFFF),
                                                    Color(0xFFE8E8EC),
                                                )
                                            },
                                            center = Offset(0f, 0f),
                                            radius = 1400f,
                                        ),
                                    ),
                                )
                                GridBackground(
                                    active = !desktopCovered,
                                )
                                DesktopLayer(
                                    onOpenWindow = { openWindow(it) },
                                    // 有最大化窗口盖住桌面时小部件
                                    // 停进度订阅（G 性能）
                                    covered = desktopCovered,
                                )
                            }
                            // 桌面壁纸式提示（无窗口且图标关时）
                            if (!DesktopStore.config.showIcons &&
                                wins.values.none { it.open && !it.minimized }
                            ) {
                                Box(
                                    Modifier.fillMaxSize(),
                                    contentAlignment = Alignment.Center,
                                ) {
                                    Column(
                                        horizontalAlignment =
                                            Alignment.CenterHorizontally,
                                    ) {
                                        Text(
                                            "桌面是空的",
                                            style = MaterialTheme.typography
                                                .titleMedium,
                                            color = Win.TextDim,
                                        )
                                        Spacer(Modifier.height(8.dp))
                                        Text(
                                            "点底部「开始」或视图菜单打开窗口",
                                            color = Win.TextDim,
                                        )
                                    }
                                }
                            }
                            for ((id, winState) in wins.entries
                                .sortedBy { it.value.z }) {
                                // 最小化保状态（26.4.0）：只跳过
                                // 已关闭；最小化保持组合（滚动/
                                // 输入/局部状态不丢），由
                                // FloatingWindow alpha=0+吞触摸隐藏
                                if (!winState.open) {
                                    continue
                                }
                                // key(id) 必需：bringToFront 改 z 后排序
                                // 变化，没有 key 时 remember 状态
                                // （拖动几何/滚动/动画）按位置串到别的
                                // 窗口，是拖动抖动/跳位的根因之一。
                                // 完全遮挡判定（G 性能）：上层可见
                                // 窗口矩形完整盖住本窗（最大化=
                                // 全屏）即停 tick/进度订阅
                                val occluded = wins.entries.any {
                                    (otherId, other) ->
                                    otherId != id && other.open &&
                                        !other.minimized &&
                                        other.z > winState.z &&
                                        run {
                                            val ox = if (other.maximized) {
                                                0f
                                            } else {
                                                other.x
                                            }
                                            val oy = if (other.maximized) {
                                                0f
                                            } else {
                                                other.y
                                            }
                                            val ow = if (other.maximized) {
                                                1f
                                            } else {
                                                other.w
                                            }
                                            val oh = if (other.maximized) {
                                                1f
                                            } else {
                                                other.h
                                            }
                                            val wx = if (winState.maximized) {
                                                0f
                                            } else {
                                                winState.x
                                            }
                                            val wy = if (winState.maximized) {
                                                0f
                                            } else {
                                                winState.y
                                            }
                                            val ww = if (winState.maximized) {
                                                1f
                                            } else {
                                                winState.w
                                            }
                                            val wh = if (winState.maximized) {
                                                1f
                                            } else {
                                                winState.h
                                            }
                                            ox <= wx + 0.001f &&
                                                oy <= wy + 0.001f &&
                                                ox + ow >= wx + ww - 0.001f &&
                                                oy + oh >= wy + wh - 0.001f
                                        }
                                }
                                // 真 backdrop：本窗被任一上层可见
                                // 窗口压住（矩形相交）时才自录采样
                                // 层供上层模糊；没被压住不录，省
                                // GPU。最大化按全屏矩形算。
                                fun rectOf(s: WinState): FloatArray =
                                    if (s.maximized) {
                                        floatArrayOf(0f, 0f, 1f, 1f)
                                    } else {
                                        floatArrayOf(s.x, s.y, s.w, s.h)
                                    }
                                val selfRect = rectOf(winState)
                                val sampledByUpper =
                                    !winState.minimized &&
                                        wins.entries.any {
                                            (otherId, other) ->
                                            otherId != id && other.open &&
                                                !other.minimized &&
                                                other.z > winState.z &&
                                                run {
                                                    val r = rectOf(other)
                                                    r[0] < selfRect[0] +
                                                        selfRect[2] &&
                                                        r[0] + r[2] >
                                                        selfRect[0] &&
                                                        r[1] < selfRect[1] +
                                                        selfRect[3] &&
                                                        r[1] + r[3] >
                                                        selfRect[1]
                                                }
                                        }
                                key(id) {
                                FloatingWindow(
                                    kind = id,
                                    title = id.title,
                                    icon = winIcon(id),
                                    subtitle = if (id == WinId.TRANSPORT) {
                                        state.currentSong?.title
                                            ?: "未打开曲目"
                                    } else {
                                        null
                                    },
                                    winState = winState,
                                    deskWidthDp = deskW.value,
                                    deskHeightDp = deskH.value,
                                    focused = focusedWin == id &&
                                        !winState.minimized,
                                    minimized = winState.minimized,
                                    visible = !occluded,
                                    sampledByUpper = sampledByUpper,
                                    enterKind = when (id) {
                                        in restoringWindows ->
                                            WinEnterKind.RESTORE
                                        in openingWindows ->
                                            WinEnterKind.OPEN
                                        else -> null
                                    },
                                    exitKind = when (id) {
                                        in closingWindows ->
                                            WinExitKind.CLOSE
                                        in minimizingWindows ->
                                            WinExitKind.MINIMIZE
                                        else -> null
                                    },
                                    onEnterFinished = {
                                        openingWindows = openingWindows - id
                                        restoringWindows =
                                            restoringWindows - id
                                    },
                                    onExitFinished = { kind ->
                                        finishExitWindow(id, kind)
                                    },
                                    onFocus = { bringToFront(id) },
                                    onChange = { newState ->
                                        // 保留当前 z/open/minimized：拖动中置顶
                                        // 改过 z，用旧快照覆盖会把焦点层级打回去
                                        updateWindow(id) { old ->
                                            newState.copy(
                                                z = old.z,
                                                open = old.open,
                                                minimized = old.minimized,
                                            )
                                        }
                                    },
                                    onMinimize = {
                                        requestMinimizeWindow(id)
                                    },
                                    onToggleMaximize = {
                                        if (id !in closingWindows &&
                                            id !in minimizingWindows
                                        ) {
                                            updateWindow(id) {
                                                it.copy(
                                                    maximized = !it.maximized,
                                                )
                                            }
                                            bringToFront(id)
                                        }
                                    },
                                    onClose = { requestCloseWindow(id) },
                                ) {
                                    WindowContent(id, isWide)
                                }
                                } // key(id)
                            }
                        }
                    }
                    ProgressRow(state = state)
                    WinTaskBar(
                        state = state,
                        windows = windows ?: emptyMap(),
                        focusedWin = focusedWin,
                        pxPerSecond = pxPerSecond,
                        onOpenWindow = { openWindow(it) },
                        onTaskButton = { id ->
                            val st = windows?.get(id)
                            when {
                                st == null -> openWindow(id)
                                id in closingWindows ||
                                    id in minimizingWindows ->
                                    openWindow(id)
                                st.minimized || !st.open -> openWindow(id)
                                focusedWin == id ->
                                    requestMinimizeWindow(id)
                                else -> bringToFront(id)
                            }
                        },
                        onImportMidi = { importMidiPicker() },
                        onResetLayout = { resetLayout() },
                        onExportHistory = { exportHistoryOpen = true },
                    )
                }
                }
            }
            SnackbarHost(
                hostState = snackbar,
                modifier = Modifier.align(Alignment.BottomCenter).padding(16.dp),
            )
            if (importingMidi) {
                Row(
                    Modifier.align(Alignment.BottomCenter)
                        .padding(bottom = 72.dp)
                        .clip(WinRadius.Capsule)
                        // 导入浮条浮在窗口之上：DialogGlass
                        // 92% 保可读（PanelHigh 深色仅白 8%）
                        .background(Win.DialogGlass)
                        .border(1.dp, Win.ButtonBorder, WinRadius.Capsule)
                        .padding(horizontal = 16.dp, vertical = 10.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    CircularProgressIndicator(
                        Modifier.size(18.dp), strokeWidth = 2.dp,
                        color = Win.AccentBright,
                    )
                    Text("导入中…", color = Win.TextMain, fontSize = 13.sp)
                }
            }
        }
    }

    pickerMode?.let { mode ->
        WinFilePickerDialog(
            mode = mode,
            onDismiss = {
                pickerMode = null
                discardSaveRequest()
            },
            suggestedName = saveRequest?.suggestedName
                ?: sanitizeExportFileName(
                    (state.currentSong?.title ?: "乐谱") + "-乐谱.png",
                    "乐谱.png",
                ),
            saveExtension = saveRequest?.suggestedName
                ?.substringAfterLast('.', "")
                ?.takeIf { ext ->
                    ext.isNotEmpty() && ext.all { it.isLetterOrDigit() }
                } ?: "png",
            onPick = { files ->
                pickerMode = null
                when (mode) {
                    PickerMode.MIDI -> importMidiFiles(files)
                    PickerMode.SOUNDFONT ->
                        files.firstOrNull()?.let { importSoundFontFile(it) }
                    PickerMode.WORKSHOP_SAVE ->
                        files.firstOrNull()?.let { file ->
                            workshopSavePick =
                                file to System.currentTimeMillis()
                            openWindow(WinId.WORKSHOP)
                        }
                    PickerMode.SYNC_IMPORT ->
                        files.firstOrNull()?.let { importSyncFile(it) }
                    PickerMode.SAVE -> files.firstOrNull()?.let { file ->
                        // 只认显式判别式请求，无请求绝不猜类型
                        val request = saveRequest
                        saveRequest = null
                        when (request?.kind) {
                            null -> errorMessage =
                                "导出失败：导出内容已失效，请重新导出"
                            SaveKind.WORKSHOP ->
                                exportWorkshopTo(file, request)
                            SaveKind.SCORE -> exportScoreTo(file)
                            SaveKind.SYNC -> {
                                val source = request.source
                                if (source == null || !source.isFile) {
                                    // 源缺失明确报错，不记记录、
                                    // 不弹成功（旧版静默假成功）
                                    syncStatus = "同步包导出失败：" +
                                        "导出源文件已失效，请重新导出"
                                    errorMessage = syncStatus
                                } else {
                                    scope.launch {
                                        try {
                                            withContext(Dispatchers.IO) {
                                                copyFileAtomically(
                                                    source, file,
                                                )
                                            }
                                            source.delete()
                                            recordExport(
                                                "曲库同步", file.name,
                                            )
                                            syncStatus =
                                                "同步包已导出：" +
                                                    file.name +
                                                    "，传到另一台设备在" +
                                                    "设置「文件与存储」导入"
                                            snackbar.showSnackbar(
                                                "同步包已导出：" +
                                                    file.name,
                                            )
                                        } catch (
                                            e: CancellationException
                                        ) {
                                            throw e
                                        } catch (e: Exception) {
                                            // 失败保留源并恢复请求
                                            saveRequest = request
                                            syncStatus =
                                                "同步包导出失败：" +
                                                    (e.message
                                                        ?: "未知错误")
                                            errorMessage = syncStatus
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            },
        )
    }

    BackHandler(enabled = !exitConfirm) {
        val st = windows?.get(focusedWin)
        if (st?.open == true && !st.minimized &&
            focusedWin != WinId.PROJECT
        ) {
            requestCloseWindow(focusedWin)
        } else {
            exitConfirm = true
        }
    }
    if (exitConfirm) {
        AlertDialog(
            onDismissRequest = { exitConfirm = false },
            title = { Text("退出 MC音乐工坊？") },
            text = { Text("会停止播放并关闭窗口。") },
            confirmButton = {
                TextButton(onClick = {
                    exitConfirm = false
                    PlayerEngine.stopAndClear()
                    activity?.finish()
                }) { Text("退出") }
            },
            dismissButton = {
                TextButton(onClick = { exitConfirm = false }) { Text("取消") }
            },
        )
    }
    deleteSongCandidate?.let { song ->
        AlertDialog(
            onDismissRequest = { deleteSongCandidate = null },
            title = { Text("移入回收站？") },
            text = {
                Text("「${song.title}」将移入回收站，可在设置「文件与存储」恢复或清空。")
            },
            confirmButton = {
                TextButton(onClick = {
                    if (state.currentSong?.id == song.id) PlayerEngine.stopAndClear()
                    library.delete(song)
                    deleteSongCandidate = null
                }) { Text("移入回收站") }
            },
            dismissButton = {
                TextButton(onClick = { deleteSongCandidate = null }) {
                    Text("取消")
                }
            },
        )
    }
    deleteFontCandidate?.let { entry ->
        AlertDialog(
            onDismissRequest = { deleteFontCandidate = null },
            title = {
                Text(
                    if (entry.isDownloadable) {
                        "删除下载的音色库？"
                    } else {
                        "删除音色库？"
                    }
                )
            },
            text = {
                Text(
                    "「${entry.name}」会被删除。" +
                        if (entry.isDownloadable) {
                            "只是删本地下载文件，可随时重新下载。"
                        } else {
                            ""
                        } +
                        if (state.soundFontId == entry.id) {
                            "它正是当前音色库，会先切回随包 TimGM6mb。"
                        } else {
                            ""
                        } +
                        if (state.channelTimbres.values.contains(entry.id)) {
                            "有音轨单独指定了它，删除后那些音轨" +
                                "改回跟随全局。"
                        } else {
                            ""
                        }
                )
            },
            confirmButton = {
                TextButton(onClick = {
                    PlayerEngine.deleteSoundFont(entry)
                    deleteFontCandidate = null
                }) { Text("删除") }
            },
            dismissButton = {
                TextButton(onClick = { deleteFontCandidate = null }) {
                    Text("取消")
                }
            },
        )
    }
    errorMessage?.let { message ->
        AlertDialog(
            onDismissRequest = { errorMessage = null },
            title = { Text("提示") },
            text = { Text(message) },
            confirmButton = {
                TextButton(onClick = { errorMessage = null }) { Text("好") }
            },
        )
    }
    if (exportHistoryOpen) {
        AlertDialog(
            onDismissRequest = { exportHistoryOpen = false },
            title = { Text("导出记录") },
            text = {
                if (exportHistory.isEmpty()) {
                    Text(
                        "还没有导出记录。在 MC 工坊导出地图/结构，" +
                            "或在五线谱导出 PNG 后会记在这里。",
                    )
                } else {
                    Column(
                        Modifier.heightIn(max = 360.dp)
                            .verticalScroll(rememberScrollState()),
                        verticalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        for (record in exportHistory) {
                            Column {
                                Text(
                                    record.fileName,
                                    fontWeight = FontWeight.Bold,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                )
                                Text(
                                    record.kind + " · " +
                                        java.text.SimpleDateFormat(
                                            "M月d日 HH:mm", Locale.CHINA,
                                        ).format(java.util.Date(record.timeMs)),
                                    color = Win.TextDim,
                                    fontSize = 12.sp,
                                )
                            }
                        }
                    }
                }
            },
            confirmButton = {
                TextButton(onClick = { exportHistoryOpen = false }) {
                    Text("关闭")
                }
            },
            dismissButton = {
                if (exportHistory.isNotEmpty()) {
                    TextButton(onClick = {
                        ExportHistoryStore.clear(context)
                        exportHistory = emptyList()
                    }) { Text("清空记录") }
                }
            },
        )
    }
}

/** 一条导出记录（开始菜单「导出记录」磁贴）。 */
private data class ExportRecord(
    val kind: String,
    val fileName: String,
    val timeMs: Long,
)

private fun loadExportHistory(
    context: android.content.Context,
): List<ExportRecord> = ExportHistoryStore.load(context)
    .map { ExportRecord(it.kind, it.fileName, it.timeMs) }

// MARK: - Windows 标题栏 / 菜单栏 / 工具栏 / 状态栏

@Composable
internal fun TitleBarButton(
    label: String,
    description: String,
    closeStyle: Boolean = false,
    onClick: () -> Unit,
) {
    // 窗口按钮统一：热区 44x36 不缩小，内芯圆角矩形 30x24；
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
        Modifier.width(44.dp).height(36.dp)
            .semantics { contentDescription = description }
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

/** 胶囊页签：整条胶囊底 + 选中胶囊主色，替代分段按钮。 */
@Composable
internal fun WinCapsuleTabs(
    labels: List<String>,
    selectedIndex: Int,
    modifier: Modifier = Modifier,
    onSelect: (Int) -> Unit,
) {
    Row(
        modifier.clip(WinRadius.Capsule)
            .background(Win.PanelHigh)
            .border(1.dp, Win.Border, WinRadius.Capsule)
            .padding(3.dp),
        horizontalArrangement = Arrangement.spacedBy(3.dp),
    ) {
        labels.forEachIndexed { index, label ->
            val selected = index == selectedIndex
            val bg by animateColorAsState(
                if (selected) Win.Accent else Color.Transparent,
                tween(180), label = "tabBg",
            )
            val tabInteraction = remember { MutableInteractionSource() }
            val tabPressed by tabInteraction.collectIsPressedAsState()
            val tabScale by animateFloatAsState(
                if (tabPressed) WIN_PRESS_SCALE else 1f,
                spring(dampingRatio = 0.6f, stiffness = 600f),
                label = "tabScale",
            )
            Box(
                Modifier.weight(1f).heightIn(min = 34.dp)
                    .graphicsLayer {
                        scaleX = tabScale
                        scaleY = tabScale
                    }
                    .clip(WinRadius.Capsule)
                    .background(bg)
                    .clickable(
                        interactionSource = tabInteraction,
                        indication = null,
                        role = Role.Tab,
                    ) { onSelect(index) }
                    .padding(horizontal = 6.dp),
                contentAlignment = Alignment.Center,
            ) {
                Text(
                    label,
                    color = if (selected) Win.OnAccent else Win.TextDim,
                    fontSize = 13.sp,
                    fontWeight = if (selected) {
                        FontWeight.Bold
                    } else {
                        FontWeight.Normal
                    },
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
        }
    }
}

/** 细进度线（确定进度）：3dp 绿填充 + 灰轨道，分数变化平滑过渡不跳格。 */
@Composable
internal fun WinGradientProgress(
    fraction: Float,
    modifier: Modifier = Modifier,
) {
    val animated by animateFloatAsState(
        fraction.coerceIn(0f, 1f),
        tween(200),
        label = "progressFraction",
    )
    Box(
        modifier.height(3.dp)
            .clip(WinRadius.Capsule)
            .background(Win.ButtonBg),
    ) {
        Box(
            Modifier.fillMaxWidth(animated)
                .fillMaxHeight()
                .clip(WinRadius.Capsule)
                .background(Win.Accent),
        )
    }
}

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
                        Modifier.fillMaxWidth().heightIn(min = 40.dp)
                            .clip(WinRadius.Inner)
                            .background(
                                if (entry.checked) {
                                    Win.SelectedSoft
                                } else {
                                    Color.Transparent
                                }
                            )
                            .clickable(enabled = entry.enabled) {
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
private fun WinMenu(
    title: String,
    entries: List<MenuEntry>,
) {
    var expanded by remember { mutableStateOf(false) }
    Box {
        // 胶囊菜单：中性灰底，主文字色（不抢主操作白）。
        Box(
            Modifier.height(34.dp)
                .padding(horizontal = 3.dp)
                .clip(WinRadius.Capsule)
                .background(
                    animateColorAsState(
                        if (expanded) Win.SelectedBg else Win.ButtonBg,
                        tween(180), label = "menuBg",
                    ).value,
                )
                .border(1.dp, Win.ButtonBorder, WinRadius.Capsule)
                .clickable { expanded = true }
                .padding(horizontal = 15.dp),
            contentAlignment = Alignment.Center,
        ) {
            Text(
                title,
                style = MaterialTheme.typography.bodyLarge,
                fontWeight = FontWeight.Medium,
                color = Win.TextMain,
            )
        }
        LatestMenu(
            expanded = expanded,
            onDismiss = { expanded = false },
            entries = entries,
        )
    }
}


/** 工具条：导入/曲库/音色库/收藏/最近 + 倍速，右侧状态信息。 */
@Composable
private fun WinToolbar(
    state: PlayerState,
    songs: List<Song>,
    onImportMidi: () -> Unit,
    onOpenWindow: (WinId) -> Unit,
) {
    // 宽屏（平板横屏）不滚动、右侧填状态信息；窄屏保留横向滚动防挤出
    BoxWithConstraints(Modifier.fillMaxWidth()) {
    val wideToolbar = maxWidth >= 640.dp
    Row(
        Modifier.fillMaxWidth()
            .padding(horizontal = 12.dp, vertical = 6.dp)
            .shadow(8.dp, WinRadius.Capsule)
            .clip(WinRadius.Capsule)
            .background(Win.BarGlass)
            .border(1.dp, Win.GlassHighlight, WinRadius.Capsule)
            .then(
                if (wideToolbar) Modifier
                else Modifier.horizontalScroll(rememberScrollState())
            )
            .padding(horizontal = 10.dp, vertical = 6.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(7.dp),
    ) {
        WinToolButton(label = "导入 MIDI", icon = WinIconKind.IMPORT, primary = true, onClick = onImportMidi)
        // 隐藏模块入口统一（26.4.0）：工具栏与桌面/开始菜单/
        // 视图菜单同一口径，隐藏后入口全消失（设置永不隐藏）
        if (!DesktopStore.isHidden(WinId.LIBRARY)) {
            WinToolButton(label = "曲库", icon = WinIconKind.LIBRARY, onClick = { onOpenWindow(WinId.LIBRARY) })
        }
        if (!DesktopStore.isHidden(WinId.SOUND)) {
            WinToolButton(label = "音色库", icon = WinIconKind.SOUND, onClick = { onOpenWindow(WinId.SOUND) })
        }
        if (!DesktopStore.isHidden(WinId.LIBRARY)) {
            WinToolButton(label = "收藏", icon = WinIconKind.STAR, onClick = { libraryFavoritesOnlyState.value = true; onOpenWindow(WinId.LIBRARY) })
            WinToolButton(label = "最近", icon = WinIconKind.CLOCK, onClick = { libraryFavoritesOnlyState.value = false; onOpenWindow(WinId.LIBRARY) })
        }
        if (!DesktopStore.isHidden(WinId.WORKSHOP)) {
            WinToolButton(label = "MC 工坊", icon = WinIconKind.WORKSHOP, onClick = { onOpenWindow(WinId.WORKSHOP) })
        }
        WinToolButton(label = "设置", icon = WinIconKind.SETTINGS, onClick = { onOpenWindow(WinId.SETTINGS) })
        // 右侧状态信息填空（此前工具条右半边全空）；窄屏不显示
        if (wideToolbar) Text(
            text = state.currentSong?.let {
                (if (state.isPlaying) "播放中 · " else "已打开 · ") + it.title
            } ?: "曲库 ${songs.size} 首 · 点「导入 MIDI」添加",
            color = Win.TextDim,
            fontSize = 13.sp,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
            modifier = Modifier.weight(1f).padding(horizontal = 8.dp),
        )
        WinToolButton(
            label = String.format(Locale.US, "%.2g×", state.rate),
            selected = state.rate != 1.0f,
            onClick = { PlayerEngine.cycleSpeed() },
        )
    }
    }
}

@Composable
private fun WinMenuBar(
    state: PlayerState,
    followPlayhead: Boolean,
    fullscreen: Boolean,
    windows: Map<WinId, WinState>,
    onImportMidi: () -> Unit,
    onImportFont: () -> Unit,
    onExportScore: () -> Unit,
    onOpenWindow: (WinId) -> Unit,
    onToggleWindow: (WinId) -> Unit,
    onResetLayout: () -> Unit,
    onDeleteCurrent: () -> Unit,
    onExit: () -> Unit,
    onToggleFollow: () -> Unit,
    onToggleFullscreen: () -> Unit,
    onZoom: (Float) -> Unit,
    ensureNotificationPermission: () -> Unit,
    themeMode: ThemeMode,
    onThemeModeChange: (ThemeMode) -> Unit,
    onMinimize: () -> Unit,
    onClose: () -> Unit,
) {
    val hasSong = state.currentSong != null
    fun winOpen(id: WinId): Boolean =
        windows[id]?.let { it.open && !it.minimized } == true
    // 隐藏模块入口统一：菜单里的窗口项隐藏后整项消失
    fun winEntry(id: WinId, label: String, icon: WinIconKind): MenuEntry? =
        if (DesktopStore.isHidden(id)) {
            null
        } else {
            MenuEntry(label, checked = winOpen(id), icon = icon) {
                onToggleWindow(id)
            }
        }
    BoxWithConstraints(Modifier.fillMaxWidth()) {
    val showClock = maxWidth >= 780.dp
    Row(
        // 菜单栏悬浮玻璃（26.4.0）：与任务栏同语言
        Modifier.fillMaxWidth()
            .padding(start = 12.dp, end = 12.dp, top = 8.dp)
            .height(50.dp)
            .shadow(10.dp, WinRadius.Window)
            .clip(WinRadius.Window)
            .background(Win.BarGlass)
            .border(1.dp, Win.GlassHighlight, WinRadius.Window)
            .padding(start = 8.dp, end = 6.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
      Row(
        Modifier.weight(1f).horizontalScroll(rememberScrollState()),
        verticalAlignment = Alignment.CenterVertically,
      ) {
        WinMenu(
            "文件(F)",
            listOf(
                MenuEntry("导入 MIDI…", icon = WinIconKind.IMPORT) { onImportMidi() },
                MenuEntry("打开曲库…", icon = WinIconKind.LIBRARY) { onOpenWindow(WinId.LIBRARY) },
                MenuEntry("导出乐谱 PNG…", hasSong, icon = WinIconKind.SCORE) { onExportScore() },
                MenuEntry(
                    "删除当前曲目",
                    hasSong, icon = WinIconKind.STOP) { onDeleteCurrent() },
                MenuEntry("退出") { onExit() },
            ),
        )
        WinMenu(
            "编辑(E)",
            listOf(
                MenuEntry("曲库搜索…", icon = WinIconKind.SEARCH) { onOpenWindow(WinId.LIBRARY) },
                MenuEntry("全部取消静音/独奏", hasSong, icon = WinIconKind.VOLUME) {
                    PlayerEngine.clearMuteSolo()
                },
                MenuEntry(
                    "清除 AB 循环",
                    state.abStart != null || state.abEnd != null, icon = WinIconKind.RESET) { PlayerEngine.clearAb() },
                MenuEntry("恢复原调", state.transpose != 0, icon = WinIconKind.RESET) {
                    PlayerEngine.setTranspose(0)
                },
                MenuEntry("主音量…", icon = WinIconKind.VOLUME) { onOpenWindow(WinId.SOUND) },
            ),
        )
        WinMenu(
            "播放(P)",
            listOf(
                MenuEntry(
                    if (state.isPlaying) "暂停" else "播放",
                    hasSong && !state.isPreparing,
                ) {
                    ensureNotificationPermission()
                    PlayerEngine.togglePlay()
                },
                MenuEntry("停止", hasSong, icon = WinIconKind.STOP) { PlayerEngine.stop() },
                MenuEntry("上一首", hasSong, icon = WinIconKind.PREV) { PlayerEngine.previous() },
                MenuEntry("下一首", hasSong, icon = WinIconKind.NEXT) { PlayerEngine.next() },
                MenuEntry("设 A 点", hasSong) { PlayerEngine.setAbStart() },
                MenuEntry("设 B 点", hasSong && state.abStart != null) {
                    PlayerEngine.setAbEnd()
                },
                MenuEntry(
                    "列表循环",
                    checked = state.repeatMode == RepeatMode.LIST, icon = WinIconKind.RESET) { PlayerEngine.setRepeatMode(RepeatMode.LIST) },
                MenuEntry(
                    "单曲循环",
                    checked = state.repeatMode == RepeatMode.ONE, icon = WinIconKind.RESET) { PlayerEngine.setRepeatMode(RepeatMode.ONE) },
                MenuEntry(
                    "随机播放",
                    checked = state.repeatMode == RepeatMode.SHUFFLE,
                ) { PlayerEngine.setRepeatMode(RepeatMode.SHUFFLE) },
            ) + PlayerEngine.speeds.map { speed ->
                MenuEntry(
                    "倍速 " + String.format(Locale.US, "%.2g×", speed),
                    checked = state.rate == speed, icon = WinIconKind.CLOCK) { PlayerEngine.setSpeed(speed) }
            },
        )
        WinMenu(
            "音轨(T)",
            listOf(
                MenuEntry("全部取消静音/独奏", hasSong, icon = WinIconKind.VOLUME) {
                    PlayerEngine.clearMuteSolo()
                },
                MenuEntry("跟随播放头", checked = followPlayhead, icon = WinIconKind.PLAY) {
                    onToggleFollow()
                },
                MenuEntry("放大时间线", icon = WinIconKind.SEARCH) { onZoom(1.4f) },
                MenuEntry("缩小时间线", icon = WinIconKind.SEARCH) { onZoom(1f / 1.4f) },
                winEntry(WinId.ROLL, "钢琴卷帘窗口", WinIconKind.PIANO),
                winEntry(WinId.MIXER, "混音台窗口", WinIconKind.MIXER),
                winEntry(WinId.SCORE, "五线谱窗口", WinIconKind.SCORE),
            ).filterNotNull(),
        )
        WinMenu(
            "音色(S)",
            listOf(
                MenuEntry(
                    "音符盒",
                    checked = state.soundMode == SoundMode.NOTEBLOCK, icon = WinIconKind.SOUND) { PlayerEngine.setSoundMode(SoundMode.NOTEBLOCK) },
                MenuEntry(
                    "真实乐器",
                    checked = state.soundMode == SoundMode.REAL, icon = WinIconKind.SOUND) { PlayerEngine.setSoundMode(SoundMode.REAL) },
                if (DesktopStore.isHidden(WinId.SOUND)) {
                    null
                } else {
                    MenuEntry("音色库管理…", icon = WinIconKind.SOUND) {
                        onOpenWindow(WinId.SOUND)
                    }
                },
                MenuEntry("导入 .sf2 音色库…", icon = WinIconKind.IMPORT) { onImportFont() },
                MenuEntry("移调 +1", state.transpose < 12) {
                    PlayerEngine.setTranspose(state.transpose + 1)
                },
                MenuEntry("移调 −1", state.transpose > -12) {
                    PlayerEngine.setTranspose(state.transpose - 1)
                },
                MenuEntry("恢复原调", state.transpose != 0, icon = WinIconKind.RESET) {
                    PlayerEngine.setTranspose(0)
                },
            ).filterNotNull(),
        )
        WinMenu(
            "视图(V)",
            listOfNotNull(
                winEntry(WinId.TRANSPORT, "走带窗口", WinIconKind.PLAY),
                winEntry(WinId.PROJECT, "音轨窗口", WinIconKind.TRACKS),
                winEntry(WinId.MIXER, "混音台窗口", WinIconKind.MIXER),
                winEntry(WinId.ROLL, "钢琴卷帘窗口", WinIconKind.PIANO),
                winEntry(WinId.SCORE, "五线谱窗口", WinIconKind.SCORE),
                winEntry(WinId.LIBRARY, "曲库窗口", WinIconKind.LIBRARY),
                winEntry(WinId.SOUND, "音色窗口", WinIconKind.SOUND),
                winEntry(WinId.SETTINGS, "设置窗口", WinIconKind.SETTINGS),
                winEntry(WinId.WORKSHOP, "MC 工坊窗口", WinIconKind.WORKSHOP),
                MenuEntry("重置窗口布局", icon = WinIconKind.RESET) { onResetLayout() },
                MenuEntry(
                    "跟随播放头", checked = followPlayhead, icon = WinIconKind.PLAY) {
                    onToggleFollow()
                },
                MenuEntry(
                    "全屏", checked = fullscreen) {
                    onToggleFullscreen()
                },
                MenuEntry(
                    "主题：跟随系统",
                    checked = themeMode == ThemeMode.SYSTEM, icon = WinIconKind.PLAY) { onThemeModeChange(ThemeMode.SYSTEM) },
                MenuEntry(
                    "主题：浅色",
                    checked = themeMode == ThemeMode.LIGHT, icon = WinIconKind.SETTINGS) { onThemeModeChange(ThemeMode.LIGHT) },
                MenuEntry(
                    "主题：深色",
                    checked = themeMode == ThemeMode.DARK, icon = WinIconKind.SETTINGS) { onThemeModeChange(ThemeMode.DARK) },
                MenuEntry("放大时间线", icon = WinIconKind.SEARCH) { onZoom(1.4f) },
                MenuEntry("缩小时间线", icon = WinIconKind.SEARCH) { onZoom(1f / 1.4f) },
            ),
        )
        WinMenu(
            "帮助(H)",
            listOf(
                MenuEntry("关于 MC音乐工坊…", icon = WinIconKind.INFO) { onOpenWindow(WinId.ABOUT) },
                MenuEntry("许可证…", icon = WinIconKind.LIBRARY) { onOpenWindow(WinId.LICENSE) },
            ),
        )
      }
        // 窄屏隐藏日期：菜单行可横滚、窗口按钮不被挤压重叠
        if (showClock) DateClock()
        TitleBarButton(label = "—", description = "最小化", onClick = onMinimize)
        TitleBarButton(
            label = "✕",
            description = "关闭",
            closeStyle = true,
            onClick = onClose,
        )
    }
    }
}

/** 菜单行右侧日期时钟：M月d日 周X HH:mm。 */
@Composable
private fun DateClock() {
    var text by remember { mutableStateOf("") }
    LaunchedEffect(Unit) {
        while (true) {
            text = java.text.SimpleDateFormat(
                "M月d日 EEE HH:mm", Locale.CHINA,
            ).format(java.util.Date())
            delay(20_000)
        }
    }
    if (text.isNotEmpty()) {
        Text(
            text,
            color = Win.TextDim,
            fontSize = 14.sp,
            fontWeight = FontWeight.Medium,
            maxLines = 1,
            modifier = Modifier.padding(horizontal = 10.dp),
        )
    }
}

/**
 * 走带窗口（可拖可缩放）：播放控制 + LCD + 循环/AB + 音色切换
 * （音符块默认 / 真实乐器 / 自定义 SF2）+ 移调/倍速/主音量 + 导入/曲库入口。
 * 窄宽横向滚动，不挤压 LCD。
 */

/**
 * 走带模块组：横向窄条里用左侧编号小栏（绿点+编号+组名）代替顶部
 * 模块头，高度与播放键齐平不挤压；卡面 Panel + Border + 圆角 14。
 */
@Composable
private fun TransportGroup(
    number: String,
    title: String,
    enterIndex: Int,
    content: @Composable androidx.compose.foundation.layout.RowScope.() -> Unit,
) {
    ModuleEnter(enterIndex) {
        Row(
            Modifier.clip(WinRadius.Inner)
                .background(Win.Panel)
                .border(1.dp, Win.Border, WinRadius.Inner)
                .padding(horizontal = 8.dp, vertical = 4.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Column(
                Modifier.width(24.dp),
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(2.dp),
            ) {
                Box(
                    Modifier.size(5.dp)
                        .background(Win.TextDim, CircleShape),
                )
                Text(
                    number,
                    color = Win.TextMain,
                    fontSize = 9.sp,
                    fontWeight = FontWeight.Bold,
                    fontFamily = FontFamily.Monospace,
                    letterSpacing = 1.sp,
                    maxLines = 1,
                )
                Text(
                    title,
                    color = Win.TextDim,
                    fontSize = 9.sp,
                    letterSpacing = 1.sp,
                    maxLines = 1,
                )
            }
            content()
        }
    }
}

@Composable
private fun TransportPanel(
    state: PlayerState,
    onTogglePlay: () -> Unit,
    onImportMidi: () -> Unit,
    onOpenSound: () -> Unit,
    onOpenWindow: (WinId) -> Unit,
) {
    val hasSong = state.currentSong != null
    // 26.3.7：模块组自适应换行（FlowRow），窗口再窄也不横向
    // 截断右侧模块（真机截图 06 组被切）；高度不够时竖滚。
    @OptIn(androidx.compose.foundation.layout.ExperimentalLayoutApi::class)
    androidx.compose.foundation.layout.FlowRow(
        Modifier.fillMaxSize().background(Win.ToolBar)
            .verticalScroll(rememberScrollState())
            .padding(horizontal = 12.dp, vertical = 6.dp),
        horizontalArrangement = Arrangement.spacedBy(12.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        TransportGroup("01", "播放", 0) {
        WinToolButton(
            label = "",
            icon = WinIconKind.PREV,
            enabled = hasSong,
            onClick = { PlayerEngine.previous() },
        )
        WinToolButton(
            label = "",
            icon = if (state.isPlaying) WinIconKind.PAUSE else WinIconKind.PLAY,
            enabled = hasSong && !state.isPreparing,
            primary = true,
            circular = true,
            // 呼吸只在播放时跑（G 性能按需建动画）
            breathe = state.isPlaying,
            onClick = onTogglePlay,
        )
        WinToolButton(
            label = "",
            icon = WinIconKind.STOP,
            enabled = hasSong,
            onClick = { PlayerEngine.stop() },
        )
        WinToolButton(
            label = "",
            icon = WinIconKind.NEXT,
            enabled = hasSong,
            onClick = { PlayerEngine.next() },
        )
        }
        TransportGroup("02", "显示", 1) {
        TransportDisplay(state = state)
        }
        TransportGroup("03", "循环", 2) {
        WinToolButton(
            label = "循环·" + when (state.repeatMode) {
                RepeatMode.LIST -> "列表"
                RepeatMode.ONE -> "单曲"
                RepeatMode.SHUFFLE -> "随机"
            },
            selected = state.repeatMode != RepeatMode.LIST,
            onClick = { PlayerEngine.cycleRepeatMode() },
        )
        WinToolButton(
            label = "A" + (state.abStart?.let { " ${formatTime(it)}" } ?: ""),
            enabled = hasSong,
            selected = state.abStart != null,
            onClick = { PlayerEngine.setAbStart() },
        )
        WinToolButton(
            label = "B" + (state.abEnd?.let { " ${formatTime(it)}" } ?: ""),
            enabled = hasSong && state.abStart != null,
            selected = state.abEnd != null,
            onClick = { PlayerEngine.setAbEnd() },
        )
        if (state.abStart != null || state.abEnd != null) {
            WinToolButton(
                label = "清 AB",
                onClick = { PlayerEngine.clearAb() },
            )
        }
        }
        TransportGroup("04", "音色", 3) {
        // 音色切换：音符块（默认）/ 真实乐器（内置 SF2）/ 自定义 SF2（开音色窗选/导入）
        WinToolButton(
            label = "音符块",
            selected = state.soundMode == SoundMode.NOTEBLOCK,
            onClick = { PlayerEngine.setSoundMode(SoundMode.NOTEBLOCK) },
        )
        WinToolButton(
            label = "真实乐器",
            selected = state.soundMode == SoundMode.REAL &&
                SoundFontStore.isBuiltinId(state.soundFontId),
            onClick = { PlayerEngine.setSoundMode(SoundMode.REAL) },
        )
        WinToolButton(
            label = "SF2",
            selected = state.soundMode == SoundMode.REAL &&
                !SoundFontStore.isBuiltinId(state.soundFontId),
            onClick = onOpenSound,
        )
        }
        TransportGroup("05", "演奏", 4) {
        WinToolButton(
            label = "移调 −",
            enabled = state.transpose > -12,
            onClick = { PlayerEngine.setTranspose(state.transpose - 1) },
        )
        Text(
            if (state.transpose > 0) "+${state.transpose}" else "${state.transpose}",
            color = if (state.transpose != 0) Win.TextMain else Win.TextDim,
            fontFamily = FontFamily.Monospace,
            fontSize = 13.sp,
            fontWeight = FontWeight.Bold,
        )
        WinToolButton(
            label = "+",
            enabled = state.transpose < 12,
            onClick = { PlayerEngine.setTranspose(state.transpose + 1) },
        )
        WinToolButton(
            label = String.format(Locale.US, "%.2g×", state.rate),
            selected = state.rate != 1.0f,
            onClick = { PlayerEngine.cycleSpeed() },
        )
        WinVectorIcon(
            WinIconKind.VOLUME, tint = Win.TextDim,
            modifier = Modifier.size(16.dp),
        )
        Text("主音量", color = Win.TextDim, fontSize = 11.sp, maxLines = 1)
        Slider(
            value = state.masterVolume,
            onValueChange = { PlayerEngine.setMasterVolume(it) },
            valueRange = PlayerEngine.MIN_VOLUME..1f,
            modifier = Modifier.width(96.dp).height(28.dp),
        )
        Text(
            dbLabel(state.masterVolume),
            color = Win.TextDim,
            fontFamily = FontFamily.Monospace,
            fontSize = 11.sp,
            maxLines = 1,
        )
        }
        TransportGroup("06", "打开", 5) {
        WinToolButton(label = "导入 MIDI", icon = WinIconKind.IMPORT, onClick = onImportMidi)
        if (!DesktopStore.isHidden(WinId.LIBRARY)) {
            WinToolButton(label = "曲库", icon = WinIconKind.LIBRARY, onClick = { onOpenWindow(WinId.LIBRARY) })
            WinToolButton(label = "搜索", icon = WinIconKind.SEARCH, onClick = { onOpenWindow(WinId.LIBRARY) })
        }
        if (!DesktopStore.isHidden(WinId.SCORE)) {
            WinToolButton(label = "五线谱", icon = WinIconKind.SCORE, onClick = { onOpenWindow(WinId.SCORE) })
        }
        if (!DesktopStore.isHidden(WinId.MIXER)) {
            WinToolButton(label = "混音台", icon = WinIconKind.MIXER, onClick = { onOpenWindow(WinId.MIXER) })
        }
        if (!DesktopStore.isHidden(WinId.PROJECT)) {
            WinToolButton(label = "音轨", icon = WinIconKind.TRACKS, onClick = { onOpenWindow(WinId.PROJECT) })
        }
        if (!DesktopStore.isHidden(WinId.ROLL)) {
            WinToolButton(label = "卷帘", icon = WinIconKind.PIANO, onClick = { onOpenWindow(WinId.ROLL) })
        }
        }
    }
}

/** LCD 走带显示：中性等宽字 小节.拍.分拍 / BPM / 拍号 / 调号 / 时间。
 *  叶子订阅低频进度（约 4 次/秒），不触发整屏重组。 */
@Composable
private fun TransportDisplay(state: PlayerState) {
    val position by rememberPositionState()
    val parsed = state.parsed
    var barBeat = "1.1.1"
    if (parsed != null && parsed.beatTimes.isNotEmpty()) {
        val beats = parsed.beatTimes
        var index = beats.binarySearch(position)
        if (index < 0) index = -index - 2
        val beatIndex = max(0, index)
        val beatStart = beats.getOrNull(beatIndex) ?: 0.0
        val beatEnd = beats.getOrNull(beatIndex + 1)
            ?: (beatStart + 60.0 / max(1.0, parsed.bpmAt(position)))
        val fraction = if (beatEnd > beatStart) {
            ((position - beatStart) / (beatEnd - beatStart)).coerceIn(0.0, 0.999)
        } else {
            0.0
        }
        val subBeat = (fraction * 4).toInt() + 1
        barBeat = "${beatIndex / parsed.beatsPerBar + 1}." +
            "${beatIndex % parsed.beatsPerBar + 1}.$subBeat"
    }
    val bpm = parsed?.bpmAt(position) ?: 120.0
    val beatsPerBar = parsed?.beatsPerBar ?: 4
    val keyLabel = if (parsed != null) {
        keyName(parsed.keyFifths, parsed.keyMinor)
    } else {
        "C"
    }
    Row(
        Modifier.heightIn(min = 44.dp)
            .background(Win.DisplayBg, WinRadius.Inner)
            .border(1.dp, Win.Border, WinRadius.Inner)
            .padding(horizontal = 10.dp, vertical = 3.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(14.dp),
    ) {
        LcdGroup(value = barBeat, label = "小节.拍", valueSize = 19)
        LcdGroup(
            value = String.format(Locale.US, "%.2f", bpm),
            label = "BPM",
            valueSize = 17,
        )
        LcdGroup(value = "$beatsPerBar/4", label = "拍号", valueSize = 17)
        LcdGroup(value = keyLabel, label = "调号", valueSize = 17)
        LcdGroup(
            value = formatTimeTenths(position),
            label = "时间",
            valueSize = 14,
        )
    }
}

@Composable
private fun LcdGroup(value: String, label: String, valueSize: Int) {
    Column(horizontalAlignment = Alignment.CenterHorizontally) {
        Text(
            value,
            color = Win.DisplayText,
            fontFamily = FontFamily.Monospace,
            fontSize = valueSize.sp,
            fontWeight = FontWeight.Bold,
            maxLines = 1,
        )
        Text(
            label,
            color = Win.DisplayText.copy(alpha = 0.55f),
            fontSize = 8.sp,
            maxLines = 1,
        )
    }
}

/** 调号名：keyFifths -7..7 + 大小调。 */
private fun keyName(fifths: Int, minor: Boolean): String {
    val major = listOf(
        "Cb", "Gb", "Db", "Ab", "Eb", "Bb", "F", "C",
        "G", "D", "A", "E", "B", "F#", "C#",
    )
    val minorNames = listOf(
        "Abm", "Ebm", "Bbm", "Fm", "Cm", "Gm", "Dm", "Am",
        "Em", "Bm", "F#m", "C#m", "G#m", "D#m", "A#m",
    )
    val index = (fifths + 7).coerceIn(0, 14)
    return if (minor) minorNames[index] else major[index]
}

/** 线性音量 0..1 → dB 文案（1.0 = 0.0 dB，0 = −∞）。 */
private fun dbLabel(volume: Float): String =
    if (volume <= 0.001f) {
        "−∞ dB"
    } else {
        String.format(Locale.US, "%.1f dB", 20.0 * log10(volume.toDouble()))
    }

/** 力度灰阶：低力度深灰 → 高力度近白（卷帘/力度条共用）。 */
private fun velocityColor(velocity: Int): Color {
    val t = (velocity.coerceIn(1, 127) / 127f)
    val low = if (Win.isDark) Color(0xFF5E5E5E) else Color(0xFFB8B8B8)
    val high = Win.TextMain
    return Color(
        red = low.red + (high.red - low.red) * t,
        green = low.green + (high.green - low.green) * t,
        blue = low.blue + (high.blue - low.blue) * t,
        alpha = 0.55f + 0.45f * t,
    )
}

private fun formatTimeTenths(seconds: Double): String {
    val totalTenths = (seconds * 10).roundToInt()
    val minutes = totalTenths / 600
    val secs = (totalTenths % 600) / 10
    val tenth = totalTenths % 10
    return String.format(Locale.US, "%02d:%02d.%d", minutes, secs, tenth)
}

@Composable
private fun WinToolButton(
    label: String,
    icon: WinIconKind? = null,
    enabled: Boolean = true,
    selected: Boolean = false,
    primary: Boolean = false,
    accentBg: Color? = null,
    // 任务栏选中底色由滑动胶囊绘制，按钮本身透明只留文字/边框
    transparentBg: Boolean = false,
    // 圆形主按钮（走带播放键）：44dp 圆，白底黑字（浅色反转）
    circular: Boolean = false,
    // 呼吸开关（G 性能）：仅播放键在播放时传 true，其余按钮
    // 与暂停态一律不建动画、不注册帧回调
    breathe: Boolean = false,
    onClick: () -> Unit,
) {
    val bgTarget = when {
        transparentBg -> Color.Transparent
        !enabled -> Win.Panel
        primary -> accentBg ?: Win.Accent
        selected -> Win.SelectedSoft
        else -> Win.ButtonBg
    }
    // v2.0.4 动画：底色渐变 + 按压缩放回弹
    val bg by animateColorAsState(bgTarget, tween(180), label = "btnBg")
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    // 状态对象本身传到 graphicsLayer 在 draw 阶段读，
    // 动画逐帧只失效图层、不重组按钮内容
    val pressScale = animateFloatAsState(
        if (pressed && enabled) WIN_PRESS_SCALE else 1f,
        spring(dampingRatio = 0.6f, stiffness = 600f),
        label = "btnScale",
    )
    val fg = when {
        !enabled -> Win.TextDisabled
        // 主操作：深色近白底配近黑字、浅色近黑底配白字
        primary -> Win.OnAccent
        selected -> Win.TextMain
        else -> Win.TextMain
    }
    // 播放键呼吸（26.3.1，G 性能按需建）：旧版每个按钮都建
    // rememberInfiniteTransition 且逐帧重组；现仅圆形主按钮
    // 在播放（breathe=true）且未减弱动态时才启动往返动画，
    // 暂停/禁用/普通按钮零帧回调。值在 graphicsLayer 读。
    val breatheReduce = rememberReduceMotion()
    val breatheActive = circular && primary && enabled &&
        breathe && !breatheReduce
    val breatheAnim = remember { Animatable(1f) }
    LaunchedEffect(breatheActive) {
        if (!breatheActive) {
            // 平滑回落到 1 后停帧，不瞬跳
            if (breatheAnim.value != 1f) {
                breatheAnim.animateTo(1f, tween(180))
            }
            return@LaunchedEffect
        }
        while (isActive) {
            breatheAnim.animateTo(1.06f, tween(900))
            breatheAnim.animateTo(1f, tween(900))
        }
    }
    val shape = if (circular) CircleShape else WinRadius.Capsule
    Box(
        Modifier.then(
            if (circular) {
                Modifier.size(44.dp)
            } else {
                Modifier.heightIn(min = 36.dp)
            },
        )
            .graphicsLayer {
                val s = pressScale.value * breatheAnim.value
                scaleX = s
                scaleY = s
            }
            .background(bg, shape)
            .border(
                1.dp,
                when {
                    circular && enabled -> Color.Transparent
                    transparentBg -> Color.Transparent
                    selected -> Win.ButtonBorder
                    else -> Win.ButtonBorder
                },
                shape,
            )
            .clickable(
                interactionSource = interaction,
                indication = null,
                enabled = enabled,
                onClick = onClick,
            )
            .then(
                if (circular) Modifier else Modifier.padding(horizontal = 13.dp),
            ),
        contentAlignment = Alignment.Center,
    ) {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            if (icon != null) {
                WinVectorIcon(
                    icon, tint = fg,
                    modifier = Modifier.size(if (circular) 20.dp else 16.dp),
                )
            }
            if (label.isNotEmpty()) {
                Text(
                    label,
                    color = fg,
                    fontSize = 13.sp,
                    fontWeight = if (primary || selected) {
                        FontWeight.Bold
                    } else {
                        FontWeight.Normal
                    },
                    maxLines = 1,
                )
            }
        }
    }
}

@Composable
private fun WinToggleButton(
    label: String,
    selected: Boolean,
    onClick: () -> Unit,
) {
    WinToolButton(label = label, selected = selected, onClick = onClick)
}

// 曲库收藏筛选（工具栏/开始菜单磁贴直达用，双端对齐）
private val libraryFavoritesOnlyState = mutableStateOf(false)

// MARK: - 对话框内容（曲库 / 音色 / 设置 / 关于）

/**
 * 曲库面板（26.4.2 封面墙）：实现见 LibraryCoverWall.kt，
 * 签名与旧版一致，调用处零改动；收藏直达开关在此透传。
 */
@Composable
private fun LibraryPanel(
    songs: List<Song>,
    state: PlayerState,
    query: String,
    onQueryChange: (String) -> Unit,
    onPlaySong: (Song) -> Unit,
    onDeleteSong: (Song) -> Unit,
    onImportMidi: () -> Unit,
) {
    var favoritesOnly by libraryFavoritesOnlyState
    LibraryCoverWallPanel(
        songs = songs,
        state = state,
        query = query,
        onQueryChange = onQueryChange,
        onPlaySong = onPlaySong,
        onDeleteSong = onDeleteSong,
        onImportMidi = onImportMidi,
        favoritesOnly = favoritesOnly,
        onFavoritesOnlyChange = { favoritesOnly = it },
    )
}

/** 音色 id -> 短名（内置三套/导入库/音符盒），标签与菜单共用。 */
private fun timbreShortLabel(timbreId: String): String = when {
    timbreId == NOTEBLOCK_TIMBRE_ID -> "音符盒"
    SoundFontStore.builtinShortName(timbreId) != null ->
        SoundFontStore.builtinShortName(timbreId)!!
    timbreId.startsWith("custom:") ->
        timbreId.removePrefix("custom:").removeSuffix(".sf2")
    else -> timbreId
}

/** 全局音色短名（音符盒或当前选中库）。 */
private fun globalTimbreLabel(state: PlayerState): String =
    if (state.soundMode == SoundMode.NOTEBLOCK) {
        "音符盒"
    } else {
        state.soundFontName.removeSuffix("（内置）")
            .removeSuffix("（下载）")
    }

/** 通道音色小标签：单独指定高亮绿，跟随全局中性灰。 */
@Composable
private fun TimbreTag(text: String, highlighted: Boolean) {
    Box(
        Modifier.clip(WinRadius.Capsule)
            .background(if (highlighted) Win.SelectedSoft else Win.ButtonBg)
            .border(
                1.dp,
                if (highlighted) Win.ButtonBorder
                else Win.ButtonBorder,
                WinRadius.Capsule,
            )
            .padding(horizontal = 7.dp, vertical = 2.dp),
    ) {
        Text(
            text,
            color = if (highlighted) Win.TextMain else Win.TextDim,
            fontSize = 10.sp,
            fontWeight = if (highlighted) {
                FontWeight.Bold
            } else {
                FontWeight.Normal
            },
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
            modifier = Modifier.widthIn(max = 168.dp),
        )
    }
}

/** 一键预设胶囊：选中态白底深字（深浅主题都成立），未选灰底。 */
@Composable
private fun PresetCapsule(
    label: String,
    selected: Boolean,
    onClick: () -> Unit,
) {
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val pressScale by animateFloatAsState(
        if (pressed) WIN_PRESS_SCALE else 1f,
        spring(dampingRatio = 0.6f, stiffness = 600f),
        label = "presetScale",
    )
    Box(
        Modifier.graphicsLayer {
            scaleX = pressScale
            scaleY = pressScale
        }
            .clip(WinRadius.Capsule)
            .background(if (selected) Color.White else Win.ButtonBg)
            .border(
                1.dp,
                if (selected) Win.Border else Win.ButtonBorder,
                WinRadius.Capsule,
            )
            .clickable(
                interactionSource = interaction,
                indication = null,
            ) { onClick() }
            .padding(horizontal = 14.dp, vertical = 9.dp),
    ) {
        Text(
            label,
            color = if (selected) Color(0xFF141414) else Win.TextMain,
            fontWeight = if (selected) {
                FontWeight.Bold
            } else {
                FontWeight.Normal
            },
            fontSize = 13.sp,
            maxLines = 1,
        )
    }
}

/** 每轨音色一行：通道号 + 乐器名 + 当前音色标签 + 选择菜单。 */
@Composable
private fun ChannelTimbreRow(
    channelInfo: MidiChannelInfo,
    state: PlayerState,
    soundFonts: List<SoundFontEntry>,
    onDownloadFont: (SoundFontEntry) -> Unit,
) {
    val channel = channelInfo.channel
    val override = state.channelTimbres[channel]
    var menuExpanded by remember(channel) { mutableStateOf(false) }
    Row(
        Modifier.fillMaxWidth().padding(vertical = 5.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Text(
            "%02d".format(channel + 1),
            fontSize = 12.sp,
            fontWeight = FontWeight.Bold,
            fontFamily = FontFamily.Monospace,
            letterSpacing = 1.sp,
            color = Win.TextDisabled,
            maxLines = 1,
        )
        Column(Modifier.weight(1f)) {
            Text(
                channelInfo.instrumentName,
                color = Win.TextMain,
                fontSize = 13.sp,
                fontWeight = FontWeight.Bold,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
            Spacer(Modifier.height(3.dp))
            TimbreTag(
                text = if (override != null) {
                    timbreShortLabel(override)
                } else {
                    "跟随 · ${globalTimbreLabel(state)}"
                },
                highlighted = override != null,
            )
        }
        Box {
            Box(
                Modifier.clip(WinRadius.Capsule)
                    .background(Win.ButtonBg)
                    .border(1.dp, Win.ButtonBorder, WinRadius.Capsule)
                    .clickable { menuExpanded = true }
                    .padding(horizontal = 12.dp, vertical = 8.dp),
            ) {
                Text(
                    (override?.let { timbreShortLabel(it) } ?: "跟随全局") +
                        " ▾",
                    color = Win.TextMain,
                    fontSize = 12.sp,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.widthIn(max = 150.dp),
                )
            }
            LatestMenu(
                expanded = menuExpanded,
                onDismiss = { menuExpanded = false },
                alignment = Alignment.TopEnd,
                offsetYDp = 40f,
                entries = buildList {
                    add(
                        MenuEntry(
                            "跟随全局（${globalTimbreLabel(state)}）",
                            checked = override == null,
                        ) { PlayerEngine.setChannelTimbre(channel, null) }
                    )
                    add(
                        MenuEntry(
                            "音符盒",
                            checked = override == NOTEBLOCK_TIMBRE_ID,
                        ) {
                            PlayerEngine.setChannelTimbre(
                                channel, NOTEBLOCK_TIMBRE_ID,
                            )
                        }
                    )
                    for (entry in soundFonts) {
                        val needsDownload = entry.isDownloadable &&
                            !entry.isDownloaded
                        add(
                            MenuEntry(
                                if (needsDownload) {
                                    "${entry.shortName}（未下载，点按下载）"
                                } else {
                                    entry.shortName
                                },
                                checked = override == entry.id,
                            ) {
                                // 未下载：触发下载提示，不切换该轨
                                if (needsDownload) {
                                    onDownloadFont(entry)
                                } else {
                                    PlayerEngine.setChannelTimbre(
                                        channel, entry.id,
                                    )
                                }
                            }
                        )
                    }
                },
            )
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun SoundPanel(
    state: PlayerState,
    soundFonts: List<SoundFontEntry>,
    importState: SoundFontImportState,
    downloadStates: Map<String, SoundFontDownloadState>,
    onDownloadFont: (SoundFontEntry) -> Unit,
    onImportFont: () -> Unit,
    onDeleteFont: (SoundFontEntry) -> Unit,
) {
    Column(
        Modifier.fillMaxSize().verticalScroll(rememberScrollState())
            .padding(12.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        ModuleCard("01", "音色模式", enterIndex = 0) {
        WinCapsuleTabs(
            labels = listOf("音符盒", "真实乐器"),
            selectedIndex = if (state.soundMode == SoundMode.REAL) 1 else 0,
            modifier = Modifier.fillMaxWidth(),
        ) { index ->
            PlayerEngine.setSoundMode(
                if (index == 1) SoundMode.REAL else SoundMode.NOTEBLOCK,
            )
        }
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text("主音量", Modifier.weight(1f), color = Win.TextMain)
            Text(
                "${(state.masterVolume * 100).roundToInt()}%",
                color = Win.TextDim,
            )
        }
        Slider(
            value = state.masterVolume,
            onValueChange = { PlayerEngine.setMasterVolume(it) },
            valueRange = PlayerEngine.MIN_VOLUME..1f,
        )
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text("移调（鼓轨不移）", Modifier.weight(1f), color = Win.TextMain)
            WinToolButton(
                label = "−",
                enabled = state.transpose > -12,
                onClick = { PlayerEngine.setTranspose(state.transpose - 1) },
            )
            Text(
                if (state.transpose > 0) {
                    "+${state.transpose}"
                } else {
                    "${state.transpose}"
                },
                modifier = Modifier.width(52.dp),
                textAlign = TextAlign.Center,
                fontWeight = FontWeight.Bold,
                color = Win.TextMain,
            )
            WinToolButton(
                label = "+",
                enabled = state.transpose < 12,
                onClick = { PlayerEngine.setTranspose(state.transpose + 1) },
            )
        }
        if (state.transpose != 0) {
            TextButton(onClick = { PlayerEngine.setTranspose(0) }) {
                Text("恢复原调", color = Win.TextMain)
            }
        }
        }
        ModuleCard("02", "音色库", enterIndex = 1) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text(
                "全局音色库：随包 TimGM6mb，GeneralUser GS / " +
                    "FluidR3 Mono 大库按需下载，也可导入 .sf2。" +
                    "大库走内存映射，SF3/DLS 不支持。",
                style = MaterialTheme.typography.bodySmall,
                color = Win.TextDim,
                modifier = Modifier.weight(1f),
            )
            Spacer(Modifier.width(8.dp))
            WinToolButton(label = "导入 .sf2…", onClick = onImportFont)
        }
        Spacer(Modifier.height(10.dp))
        if (importState.importingName != null) {
            Text(
                "导入「${importState.importingName}」" +
                    if (importState.progress >= 0) {
                        " ${(importState.progress * 100).roundToInt()}%"
                    } else {
                        "…"
                    },
                style = MaterialTheme.typography.bodyMedium,
                color = Win.TextMain,
            )
            if (importState.progress >= 0) {
                WinGradientProgress(
                    fraction = importState.progress,
                    modifier = Modifier.fillMaxWidth(),
                )
            } else {
                LinearProgressIndicator(
                    Modifier.fillMaxWidth().height(8.dp)
                        .clip(WinRadius.Capsule),
                    color = Win.TextMain,
                    trackColor = Win.ButtonBg,
                )
            }
        }
        if (state.soundFontLoading) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp)
                Spacer(Modifier.width(10.dp))
                Text("加载音色库中…", color = Win.TextMain)
            }
        }
        Column(
            Modifier.fillMaxWidth()
                .clip(WinRadius.Inner)
                .border(1.dp, Win.Border, WinRadius.Inner)
                .background(Win.LaneEven)
        ) {
            soundFonts.forEach { entry ->
                val downloadState = downloadStates[entry.id]
                val downloading = downloadState?.downloading == true
                val needsDownload = entry.isDownloadable &&
                    !entry.isDownloaded
                // 未下载点选只触发下载+提示，不切换；已下载/随包/
                // 导入库点选直接选用
                val onRowClick: () -> Unit = {
                    if (needsDownload) {
                        onDownloadFont(entry)
                    } else {
                        PlayerEngine.selectSoundFont(entry)
                    }
                }
                ListItem(
                    headlineContent = {
                        Text(
                            entry.name,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                            fontWeight = if (state.soundFontId == entry.id) {
                                FontWeight.Bold
                            } else {
                                FontWeight.Normal
                            },
                            color = if (state.soundFontId == entry.id) {
                                Win.TextMain
                            } else {
                                Win.TextMain
                            },
                        )
                    },
                    supportingContent = {
                        Column {
                            Text(
                                when {
                                    downloading -> {
                                        val progress =
                                            downloadState?.progress ?: -1f
                                        if (progress >= 0f) {
                                            "下载中 " +
                                                "${(progress * 100).roundToInt()}%" +
                                                " · ${entry.sizeLabel}"
                                        } else {
                                            "下载中… · ${entry.sizeLabel}"
                                        }
                                    }
                                    needsDownload &&
                                        downloadState?.error != null ->
                                        downloadState.error!!
                                    needsDownload ->
                                        "${entry.sizeLabel} · 未下载，点按下载"
                                    entry.isDownloadable ->
                                        "${entry.sizeLabel} · 已下载"
                                    entry.assetName != null ->
                                        if (entry.sizeBytes > 0) {
                                            "${entry.sizeLabel} · 随包内置"
                                        } else {
                                            "随包内置"
                                        }
                                    else -> entry.sizeLabel
                                },
                                color = if (needsDownload &&
                                    downloadState?.error != null &&
                                    !downloading
                                ) {
                                    Win.CloseHover
                                } else {
                                    Win.TextDim
                                },
                            )
                            if (downloading) {
                                Spacer(Modifier.height(6.dp))
                                val progress =
                                    downloadState?.progress ?: -1f
                                if (progress >= 0f) {
                                    WinGradientProgress(
                                        fraction = progress,
                                        modifier = Modifier.fillMaxWidth(),
                                    )
                                } else {
                                    LinearProgressIndicator(
                                        Modifier.fillMaxWidth().height(8.dp)
                                            .clip(WinRadius.Capsule),
                                        color = Win.TextMain,
                                        trackColor = Win.ButtonBg,
                                    )
                                }
                            }
                        }
                    },
                    leadingContent = {
                        RadioButton(
                            selected = state.soundFontId == entry.id,
                            onClick = onRowClick,
                        )
                    },
                    trailingContent = {
                        when {
                            needsDownload && !downloading -> {
                                IconButton(
                                    onClick = { onDownloadFont(entry) },
                                ) {
                                    Icon(
                                        Icons.Filled.Download,
                                        "下载音色库",
                                        tint = Win.TextDim,
                                    )
                                }
                            }
                            entry.isDownloadable && entry.isDownloaded -> {
                                IconButton(
                                    onClick = { onDeleteFont(entry) },
                                ) {
                                    Icon(
                                        Icons.Filled.Delete,
                                        "删除下载的音色库",
                                        tint = Win.TextDim,
                                    )
                                }
                            }
                            !entry.isBuiltin -> {
                                IconButton(
                                    onClick = { onDeleteFont(entry) },
                                ) {
                                    Icon(
                                        Icons.Filled.Delete,
                                        "删除音色库",
                                        tint = Win.TextDim,
                                    )
                                }
                            }
                        }
                    },
                    colors = ListItemDefaults.colors(
                        containerColor = if (state.soundFontId == entry.id) {
                            Win.SelectedSoft
                        } else {
                            Color.Transparent
                        },
                    ),
                    modifier = Modifier.padding(horizontal = 8.dp, vertical = 2.dp)
                        .clip(WinRadius.Small)
                        .clickable { onRowClick() },
                )
                HorizontalDivider(color = Win.Border)
            }
        }
        }
        ModuleCard("03", "一键预设", enterIndex = 2) {
        Text(
            "整曲换全局音色；单独指定过音色的音轨不动。" +
                "同时最多加载 3 套音色库，超限会拒绝并提示。" +
                "未下载的大库点按先下载，不切换。",
            style = MaterialTheme.typography.bodySmall,
            color = Win.TextDim,
        )
        Spacer(Modifier.height(10.dp))
        Row(
            Modifier.horizontalScroll(rememberScrollState()),
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            PresetCapsule(
                label = "音符盒",
                selected = state.soundMode == SoundMode.NOTEBLOCK,
            ) { PlayerEngine.setSoundMode(SoundMode.NOTEBLOCK) }
            for (entry in soundFonts) {
                val needsDownload = entry.isDownloadable &&
                    !entry.isDownloaded
                PresetCapsule(
                    label = if (needsDownload) {
                        "${entry.shortName} ·下载"
                    } else {
                        entry.shortName
                    },
                    selected = state.soundMode == SoundMode.REAL &&
                        state.soundFontId == entry.id,
                ) {
                    if (needsDownload) {
                        onDownloadFont(entry)
                    } else {
                        PlayerEngine.selectSoundFont(entry)
                    }
                }
            }
        }
        }
        ModuleCard("04", "每轨音色", enterIndex = 3) {
        val parsed = state.parsed
        if (parsed == null || parsed.channels.isEmpty()) {
            Text(
                "还没有曲目：打开一首 MIDI 后，这里可以给每一轨" +
                    "单独选音色（跟随全局 / 音符盒 / 音色库），" +
                    "切歌时自动清空。",
                color = Win.TextDim,
                fontSize = 13.sp,
            )
        } else {
            Text(
                "每轨可单独指定音色，缺省跟随全局；" +
                    "不同音色库同时最多加载 3 套。",
                style = MaterialTheme.typography.bodySmall,
                color = Win.TextDim,
            )
            Spacer(Modifier.height(6.dp))
            parsed.channels.forEachIndexed { index, channelInfo ->
                ChannelTimbreRow(
                    channelInfo = channelInfo,
                    state = state,
                    soundFonts = soundFonts,
                    onDownloadFont = onDownloadFont,
                )
                if (index != parsed.channels.lastIndex) {
                    HorizontalDivider(color = Win.Border)
                }
            }
        }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun AboutPanel() {
    val context = LocalContext.current
    val versionName = remember(context) {
        runCatching {
            context.packageManager
                .getPackageInfo(context.packageName, 0).versionName
        }.getOrNull() ?: ""
    }
    Column(
        Modifier.fillMaxSize().verticalScroll(rememberScrollState())
            .padding(12.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        ModuleCard("01", "关于应用", enterIndex = 0) {
            Text(
                "MC音乐工坊 v$versionName",
                style = MaterialTheme.typography.titleMedium,
                fontWeight = FontWeight.Bold,
                color = Win.TextMain,
            )
            Spacer(Modifier.height(8.dp))
            Text(
                "Windows 11 电脑端全面模拟：标题栏、菜单栏、工具栏、浮动窗口桌面、" +
                    "底部任务栏。工程/钢琴卷帘/五线谱/曲库/音色/设置都是" +
                    "可拖动、八方向缩放、最小化/最大化的窗口，布局自动保存，" +
                    "视图菜单可重置。双击标题栏最大化/还原，拖动松手吸附桌面边缘。",
                style = MaterialTheme.typography.bodyMedium,
                color = Win.TextDim,
            )
        }
        ModuleCard("02", "功能", enterIndex = 1) {
            Text(
                "五线谱窗口：选中轨实时乐谱（调号/拍号/升降号/附点），" +
                    "播放高亮跟随、点击音符跳转、谱面可缩放、可导出 PNG。\n\n" +
                    "每轨 M 静音 / S 独奏 / 音量，点轨道头切换卷帘轨；" +
                    "点拖标尺或卷帘跳转，AB 循环、移调、主音量、歌词显示齐全。",
                style = MaterialTheme.typography.bodyMedium,
                color = Win.TextDim,
            )
        }
        ModuleCard("03", "音色与导入", enterIndex = 2) {
            Text(
                "音色：音符盒（自研合成，默认）/ 真实乐器（SoundFont，" +
                    "随包 TimGM6mb，GeneralUser GS、FluidR3 Mono " +
                    "大库按需下载）。" +
                    "可一键预设整曲换音色，也可给每轨单独指定" +
                    "（同时最多加载 3 套音色库）。可导入自定义 .sf2 " +
                    "音色库，大库走内存映射按需读采样，" +
                    "1GB 以上也不会整份读进内存。SF3/DLS 不支持。\n\n" +
                    "导入走自研 Windows 样式文件选择器（不用官方选择器），" +
                    "浏览全部目录需授权「所有文件访问」：首次打开选择器会自动" +
                    "跳到系统设置页，打开开关后返回即可。\n\n" +
                    "主题跟随系统深浅，设置/视图菜单可手动切换并记住。",
                style = MaterialTheme.typography.bodyMedium,
                color = Win.TextDim,
            )
        }
    }
}

@Composable
private fun LicensePanel() {
    Column(
        Modifier.fillMaxSize().verticalScroll(rememberScrollState())
            .padding(12.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        ModuleCard("01", "音色库", enterIndex = 0) {
            Text(
                "音色库 GeneralUser GS v2.0.3（S. Christian Collins），" +
                    "按其许可证分发（按需下载），许可证文本随包附带。\n\n" +
                    "音色库 FluidR3 Mono（按需下载）、TimGM6mb（随包）" +
                    "按各自许可证分发。\n\n" +
                    "SF2 引擎 TinySoundFont（MIT 许可证）。",
                style = MaterialTheme.typography.bodyMedium,
                color = Win.TextDim,
            )
        }
        ModuleCard("02", "声明", enterIndex = 1) {
            Text(
                "音符盒音色为程序合成，不含任何游戏原版采样或贴图；" +
                    "界面为 Windows 桌面风格模拟，不含微软素材。",
                style = MaterialTheme.typography.bodyMedium,
                color = Win.TextDim,
            )
        }
    }
}

@Composable
private fun EmptyProject(
    onImportMidi: () -> Unit,
    onOpenLibrary: () -> Unit,
) {
    Box(
        Modifier.fillMaxSize().background(Win.LaneOdd).padding(20.dp),
        contentAlignment = Alignment.Center,
    ) {
        Column(
            Modifier.widthIn(max = 420.dp)
                .clip(WinRadius.Inner)
                .background(Win.PanelHigh)
                .border(1.dp, Win.Border, WinRadius.Inner)
                .padding(12.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            ModuleHeader("01", "开始使用", Modifier.fillMaxWidth())
            Spacer(Modifier.height(14.dp))
            Icon(
                Icons.Filled.Piano, null,
                tint = Win.TextDim,
                modifier = Modifier.size(44.dp),
            )
            Spacer(Modifier.height(14.dp))
            Text(
                "还没有打开曲目",
                style = MaterialTheme.typography.titleMedium,
                color = Win.TextMain,
            )
            Spacer(Modifier.height(6.dp))
            Text(
                "点「导入 MIDI」添加，或从曲库选一首",
                color = Win.TextDim,
            )
            Spacer(Modifier.height(16.dp))
            Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                WinToolButton(
                    label = "导入 MIDI…",
                    primary = true,
                    onClick = onImportMidi,
                )
                WinToolButton(label = "打开曲库…", onClick = onOpenLibrary)
            }
        }
    }
}

/** 当前歌词行（叶子组件订阅低频进度，不重组整页）。 */
@Composable
private fun LyricLineView(parsed: ParsedMidi) {
    val position by rememberPositionState()
    val lyrics = parsed.lyrics
    var index = lyrics.binarySearchBy(position) { it.time }
    index = if (index >= 0) index else -index - 2
    val current = lyrics.getOrNull(index)?.text
    Box(
        Modifier.fillMaxWidth().background(Win.LyricBg)
            .padding(horizontal = 16.dp, vertical = 7.dp),
        contentAlignment = Alignment.Center,
    ) {
        Text(
            current ?: "♪",
            textAlign = TextAlign.Center,
            style = MaterialTheme.typography.titleSmall,
            color = Win.LyricFg,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
        )
    }
}

/** 进度行：当前时间 + 进度条 + 总时长（叶子订阅）。 */
@Composable
private fun ProgressRow(state: PlayerState) {
    Row(
        Modifier.fillMaxWidth().background(Win.ToolBar)
            .padding(horizontal = 16.dp, vertical = 6.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        ProgressTimes(state = state)
        ProgressSlider(
            state = state,
            modifier = Modifier.weight(1f).height(28.dp)
                .padding(horizontal = 10.dp),
        )
        Text(
            formatTime(state.duration),
            style = MaterialTheme.typography.bodySmall,
            color = Win.TextDim,
            fontFamily = FontFamily.Monospace,
        )
    }
}

@Composable
private fun ProgressTimes(state: PlayerState) {
    val position by PlayerEngine.positionFlow.collectAsState()
    Text(
        formatTime(position),
        style = MaterialTheme.typography.bodySmall,
        color = Win.TextDim,
        fontFamily = FontFamily.Monospace,
    )
    @Suppress("UNUSED_EXPRESSION") state
}

/** 进度条（叶子订阅；拖动时本地值优先，松手 seek）：3dp 细线 + 小圆钮。 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun ProgressSlider(
    state: PlayerState,
    modifier: Modifier = Modifier,
) {
    val position by PlayerEngine.positionFlow.collectAsState()
    var dragging by remember { mutableStateOf<Float?>(null) }
    val duration = max(state.duration, 0.001)
    val enabled = state.currentSong != null
    Slider(
        value = (dragging ?: position.toFloat()).coerceIn(0f, duration.toFloat()),
        onValueChange = { dragging = it },
        onValueChangeFinished = {
            dragging?.let { PlayerEngine.seekTo(it.toDouble()) }
            dragging = null
        },
        valueRange = 0f..duration.toFloat(),
        enabled = enabled,
        colors = SliderDefaults.colors(
            thumbColor = Win.Accent,
            activeTrackColor = Win.Accent,
            inactiveTrackColor = Win.ButtonBorder,
            disabledThumbColor = Win.TextDisabled,
            disabledActiveTrackColor = Win.ButtonBorder,
            disabledInactiveTrackColor = Win.Border,
        ),
        thumb = {
            Box(
                Modifier.size(12.dp).background(
                    if (enabled) Win.Accent else Win.TextDisabled,
                    CircleShape,
                ),
            )
        },
        track = { sliderState ->
            val fraction = if (sliderState.valueRange.endInclusive > 0f) {
                (sliderState.value / sliderState.valueRange.endInclusive)
                    .coerceIn(0f, 1f)
            } else {
                0f
            }
            Box(
                Modifier.fillMaxWidth().height(3.dp)
                    .clip(WinRadius.Capsule)
                    .background(
                        if (enabled) Win.ButtonBorder else Win.Border,
                    ),
            ) {
                Box(
                    Modifier.fillMaxWidth(fraction).fillMaxHeight()
                        .background(
                            if (enabled) Win.Accent else Win.ButtonBorder,
                        ),
                )
            }
        },
        modifier = modifier,
    )
}

@Composable
private fun TimelineScrollbar(
    state: PlayerState,
    view: TimelineView,
    laneWidthPx: Int,
    onManualScroll: (Double) -> Unit,
    modifier: Modifier = Modifier,
) {
    val position by rememberPositionState()
    var barWidthPx by remember { mutableIntStateOf(0) }
    // 窗口秒数必须按 lane 宽度算（与标尺/lane 一致），
    // 按滚动条自身宽度算会让翻页位置与画面错位
    val window = view.windowSeconds(
        if (laneWidthPx > 0) laneWidthPx else barWidthPx
    )
    val maxStart = max(0.0, state.duration - window)
    val current = if (view.follow) {
        if (window > 0) floor(position / window) * window else 0.0
    } else {
        view.manualStart
    }
    Slider(
        value = current.coerceIn(0.0, max(maxStart, 0.001)).toFloat(),
        onValueChange = { onManualScroll(it.toDouble()) },
        valueRange = 0f..max(maxStart, 0.001).toFloat(),
        enabled = maxStart > 0.01,
        modifier = modifier.onSizeChanged { barWidthPx = it.width },
    )
}

// MARK: - 工程区（轨道头 + 标尺 + 片段 lane）

/** AB 循环区：中性半透明底 + 顶部条 + 两侧边（标尺/lane/卷帘共用）。 */
private fun androidx.compose.ui.graphics.drawscope.DrawScope.drawLoopRegion(
    state: PlayerState,
    viewStart: Double,
    pxPerSecond: Float,
) {
    val abS = state.abStart ?: return
    val abE = state.abEnd ?: return
    val x1 = ((abS - viewStart) * pxPerSecond).toFloat()
    val x2 = ((abE - viewStart) * pxPerSecond).toFloat()
    if (x2 <= 0f || x1 >= size.width) return
    val left = max(0f, x1)
    val right = min(size.width, x2)
    val loopMark = Win.TextMain
    drawRect(
        color = loopMark.copy(alpha = 0.10f),
        topLeft = Offset(left, 0f),
        size = Size(right - left, size.height),
    )
    drawRect(
        color = loopMark,
        topLeft = Offset(left, 0f),
        size = Size(right - left, 4f),
    )
    if (x1 in 0f..size.width) {
        drawLine(loopMark, Offset(x1, 0f), Offset(x1, size.height), 1.5f)
    }
    if (x2 in 0f..size.width) {
        drawLine(loopMark, Offset(x2, 0f), Offset(x2, size.height), 1.5f)
    }
}

/**
 * 三级细网格：小节线（强）/ 拍线（中）/ 十六分细分（弱，间距 <7px 时
 * 自动跳过防糊成一片）。只遍历可见窗口内的拍（二分定位起点）。
 */
private fun androidx.compose.ui.graphics.drawscope.DrawScope.drawBeatGrid(
    parsed: ParsedMidi,
    viewStart: Double,
    viewEnd: Double,
    pxPerSecond: Float,
) {
    val beats = parsed.beatTimes
    if (beats.isEmpty()) return
    var index = beats.binarySearch(viewStart)
    if (index < 0) index = -index - 1
    var i = max(0, index - 1)
    while (i < beats.size && beats[i] <= viewEnd) {
        val x = ((beats[i] - viewStart) * pxPerSecond).toFloat()
        val isBar = i % parsed.beatsPerBar == 0
        // 十六分细分（本拍到下一拍之间 3 条）
        val next = beats.getOrNull(i + 1)
        if (next != null) {
            val beatPx = ((next - beats[i]) * pxPerSecond).toFloat()
            if (beatPx / 4f >= 7f) {
                for (sub in 1..3) {
                    val sx = x + beatPx * sub / 4f
                    if (sx in 0f..size.width) {
                        drawLine(
                            color = Win.GridLine.copy(alpha = 0.35f),
                            start = Offset(sx, 0f),
                            end = Offset(sx, size.height),
                            strokeWidth = 1f,
                        )
                    }
                }
            }
        }
        val beatPxNext = if (next != null) {
            ((next - beats[i]) * pxPerSecond).toFloat()
        } else {
            Float.MAX_VALUE
        }
        if (x in 0f..size.width && (isBar || beatPxNext >= 7f)) {
            drawLine(
                color = if (isBar) {
                    Win.ButtonBorder.copy(alpha = 0.9f)
                } else {
                    Win.GridLine.copy(alpha = 0.8f)
                },
                start = Offset(x, 0f),
                end = Offset(x, size.height),
                strokeWidth = if (isBar) 1.5f else 1f,
            )
        }
        i += 1
    }
}



@Composable
private fun TracksArea(
    parsed: ParsedMidi,
    state: PlayerState,
    view: TimelineView,
    wide: Boolean,
    selectedChannel: Int,
    onSelectChannel: (Int) -> Unit,
    onLaneWidth: (Int) -> Unit,
    onSeek: (Double) -> Unit,
    onScrollTimeline: (Double) -> Unit,
    onPinchZoom: (Float, Double, Float) -> Unit,
    onOpenSound: () -> Unit,
) {
    val headWidth = if (wide) 248.dp else 168.dp
    // 音轨顺序（长按拖动移轨，只改显示顺序不改通道号/声音）
    var order by remember(parsed) {
        mutableStateOf(parsed.channels.map { it.channel })
    }
    var draggingChannel by remember { mutableStateOf<Int?>(null) }
    var dragDy by remember { mutableFloatStateOf(0f) }
    var menuChannel by remember { mutableStateOf<Int?>(null) }
    val density = LocalDensity.current
    val rowHeightPx = with(density) { 64.dp.toPx() }
    val orderedChannels = order.mapNotNull { ch ->
        parsed.channels.firstOrNull { it.channel == ch }
    } + parsed.channels.filter { it.channel !in order }
    Box(Modifier.fillMaxSize().background(Win.LaneOdd)) {
    // 音轨收进一张圆角卡：编号灰字、波形灰阶、静音/独奏胶囊
    Column(
        Modifier.fillMaxSize().padding(12.dp)
            .clip(WinRadius.Inner)
            .background(Win.Panel)
            .border(1.dp, Win.Border, WinRadius.Inner),
    ) {
        Row(Modifier.fillMaxWidth().height(32.dp)) {
            Box(
                Modifier.width(headWidth).fillMaxHeight()
                    .background(Win.PanelHigh)
                    .border(1.dp, Win.Border)
                    .padding(start = 14.dp),
                contentAlignment = Alignment.CenterStart,
            ) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(7.dp),
                ) {
                    Box(
                        Modifier.size(6.dp)
                            .background(Win.TextDim, CircleShape),
                    )
                    Text(
                        "01",
                        color = Win.TextMain,
                        fontSize = 11.sp,
                        fontWeight = FontWeight.Bold,
                        fontFamily = FontFamily.Monospace,
                        letterSpacing = 1.5.sp,
                        maxLines = 1,
                    )
                    Text(
                        "音轨 · ${parsed.channels.size} 轨 · ${parsed.notes.size} 音符",
                        fontSize = 11.sp,
                        fontWeight = FontWeight.Bold,
                        color = Win.TextMain,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
            }
            RulerCanvas(
                parsed = parsed,
                state = state,
                view = view,
                onSeek = onSeek,
                modifier = Modifier.weight(1f).fillMaxHeight()
                    .background(Win.PanelHigh)
                    .border(1.dp, Win.Border)
                    .onSizeChanged { onLaneWidth(it.width) },
            )
        }
        LazyColumn(Modifier.weight(1f)) {
            items(orderedChannels, key = { it.channel }) { channelInfo ->
                val ch = channelInfo.channel
                Box(Modifier.animateItem()) {
                TrackRow(
                    parsed = parsed,
                    channelInfo = channelInfo,
                    state = state,
                    view = view,
                    headWidth = headWidth,
                    selected = ch == selectedChannel,
                    dragging = ch == draggingChannel,
                    dragOffsetY = if (ch == draggingChannel) dragDy else 0f,
                    onSelect = { onSelectChannel(ch) },
                    onSeek = onSeek,
                    onScrollTimeline = onScrollTimeline,
                    onPinchZoom = onPinchZoom,
                    onOpenMenu = {
                        onSelectChannel(ch)
                        menuChannel = ch
                    },
                    onReorderStart = {
                        draggingChannel = ch
                        dragDy = 0f
                    },
                    onReorderMove = { dy ->
                        dragDy += dy
                        // 越过半行与相邻轨交换，偏移同步扣减保持跟手
                        var idx = order.indexOf(ch)
                        while (dragDy > rowHeightPx / 2 && idx in 0 until order.lastIndex) {
                            order = order.toMutableList().also {
                                val tmp = it[idx]; it[idx] = it[idx + 1]; it[idx + 1] = tmp
                            }
                            dragDy -= rowHeightPx
                            idx += 1
                        }
                        while (dragDy < -rowHeightPx / 2 && idx > 0) {
                            order = order.toMutableList().also {
                                val tmp = it[idx]; it[idx] = it[idx - 1]; it[idx - 1] = tmp
                            }
                            dragDy += rowHeightPx
                            idx -= 1
                        }
                    },
                    onReorderEnd = {
                        draggingChannel = null
                        dragDy = 0f
                    },
                )
                }
            }
        }
    }
    menuChannel?.let { ch ->
        parsed.channels.firstOrNull { it.channel == ch }?.let { info ->
            TrackContextMenu(
                channelInfo = info,
                state = state,
                onDismiss = { menuChannel = null },
                onOpenSound = {
                    menuChannel = null
                    onOpenSound()
                },
            )
        }
    }
    }
}

/**
 * 音轨右键菜单（长按松手未拖动弹出）：单轨音量/声像滑杆实时生效，
 * 静音/独奏/移调（全局）/音色/恢复默认音量接已有引擎功能。
 */
@Composable
private fun TrackContextMenu(
    channelInfo: MidiChannelInfo,
    state: PlayerState,
    onDismiss: () -> Unit,
    onOpenSound: () -> Unit,
) {
    val channel = channelInfo.channel
    val muted = channel in state.mutedChannels
    val solo = channel in state.soloChannels
    val volume = state.channelUserVolumes[channel] ?: 1f
    val pan = state.channelUserPans[channel] ?: 0f
    Popup(
        alignment = Alignment.Center,
        onDismissRequest = onDismiss,
        properties = PopupProperties(focusable = true),
    ) {
        Surface(
            // 显示审计（26.4.5）：本菜单是 Popup、无桌面模糊
            // 采样层，旧版却按 blurPercent 把底色降到 70%，
            // 滑杆越大菜单字越糊在走带上；改 DialogGlass
            // 92% 与其它对话框一致，模糊只管真玻璃窗口。
            color = Win.DialogGlass,
            contentColor = Win.TextMain,
            shape = WinRadius.Window,
            shadowElevation = 12.dp,
            modifier = Modifier.widthIn(min = 300.dp, max = 360.dp)
                .border(1.dp, Win.Border, WinRadius.Window),
        ) {
            Column(
                Modifier.padding(16.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Text(
                    "音轨 ${channel + 1} · ${channelInfo.instrumentName}",
                    fontSize = 16.sp,
                    fontWeight = FontWeight.Bold,
                    color = Win.TextMain,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
                Text(
                    "点按跳转进度 · 滑动预览 · 长按拖动移轨 · 双指捏合缩放",
                    fontSize = 11.sp,
                    color = Win.TextDim,
                )
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    WinVectorIcon(
                        WinIconKind.VOLUME,
                        tint = Win.TextMain,
                        modifier = Modifier.size(20.dp),
                    )
                    Text("音量", color = Win.TextMain, fontSize = 14.sp)
                    Slider(
                        value = volume,
                        onValueChange = {
                            PlayerEngine.setChannelVolume(channel, it)
                        },
                        valueRange = PlayerEngine.MIN_VOLUME..1f,
                        modifier = Modifier.weight(1f),
                    )
                    Text(
                        "${(volume * 100).roundToInt()}%",
                        color = Win.AccentBright,
                        fontSize = 13.sp,
                        fontWeight = FontWeight.Bold,
                    )
                }
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    WinVectorIcon(
                        WinIconKind.MIXER,
                        tint = Win.TextMain,
                        modifier = Modifier.size(20.dp),
                    )
                    Text("声像", color = Win.TextMain, fontSize = 14.sp)
                    Slider(
                        value = pan,
                        onValueChange = {
                            PlayerEngine.setChannelPan(channel, it)
                        },
                        valueRange = -1f..1f,
                        modifier = Modifier.weight(1f),
                    )
                    Text(
                        when {
                            pan < -0.02f -> "L${(-pan * 100).roundToInt()}"
                            pan > 0.02f -> "R${(pan * 100).roundToInt()}"
                            else -> "C"
                        },
                        color = Win.AccentBright,
                        fontSize = 13.sp,
                        fontWeight = FontWeight.Bold,
                    )
                }
                TrackMenuRow(
                    label = if (muted) "取消静音" else "静音",
                    checked = muted,
                ) { PlayerEngine.setChannel(channel, muted) }
                TrackMenuRow(
                    label = if (solo) "取消独奏" else "独奏",
                    checked = solo,
                ) { PlayerEngine.setSolo(channel, !solo) }
                Row(
                    Modifier.fillMaxWidth().height(44.dp)
                        .clip(WinRadius.Inner)
                        .background(Win.PanelHigh)
                        .padding(horizontal = 12.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Text(
                        "移调（全局）",
                        color = Win.TextMain,
                        fontSize = 14.sp,
                        modifier = Modifier.weight(1f),
                    )
                    WinToolButton(
                        label = "−",
                        enabled = state.transpose > -12,
                        onClick = {
                            PlayerEngine.setTranspose(state.transpose - 1)
                        },
                    )
                    Text(
                        if (state.transpose > 0) {
                            "+${state.transpose}"
                        } else {
                            "${state.transpose}"
                        },
                        color = if (state.transpose != 0) {
                            Win.AccentBright
                        } else {
                            Win.TextDim
                        },
                        fontWeight = FontWeight.Bold,
                    )
                    WinToolButton(
                        label = "+",
                        enabled = state.transpose < 12,
                        onClick = {
                            PlayerEngine.setTranspose(state.transpose + 1)
                        },
                    )
                }
                if (state.transpose != 0) {
                    TrackMenuRow(label = "恢复原调") {
                        PlayerEngine.setTranspose(0)
                    }
                }
                TrackMenuRow(label = "音色…") { onOpenSound() }
                TrackMenuRow(
                    label = "恢复默认音量",
                    enabled = volume != 1f,
                ) { PlayerEngine.setChannelVolume(channel, 1f) }
                TrackMenuRow(label = "关闭") { onDismiss() }
            }
        }
    }
}

@Composable
private fun TrackMenuRow(
    label: String,
    checked: Boolean = false,
    enabled: Boolean = true,
    onClick: () -> Unit,
) {
    Row(
        Modifier.fillMaxWidth().height(44.dp)
            .clip(WinRadius.Inner)
            .background(if (checked) Win.SelectedBg else Win.PanelHigh)
            .clickable(enabled = enabled, onClick = onClick)
            .padding(horizontal = 12.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(
            label,
            color = if (enabled) Win.TextMain else Win.TextDisabled,
            fontSize = 14.sp,
            modifier = Modifier.weight(1f),
        )
        if (checked) {
            Icon(
                Icons.Filled.Check, "已选",
                tint = Win.AccentBright,
                modifier = Modifier.size(18.dp),
            )
        }
    }
}

@Composable
private fun TrackRow(
    parsed: ParsedMidi,
    channelInfo: MidiChannelInfo,
    state: PlayerState,
    view: TimelineView,
    headWidth: androidx.compose.ui.unit.Dp,
    selected: Boolean,
    dragging: Boolean,
    dragOffsetY: Float,
    onSelect: () -> Unit,
    onSeek: (Double) -> Unit,
    onScrollTimeline: (Double) -> Unit,
    onPinchZoom: (Float, Double, Float) -> Unit,
    onOpenMenu: () -> Unit,
    onReorderStart: () -> Unit,
    onReorderMove: (Float) -> Unit,
    onReorderEnd: () -> Unit,
) {
    val channel = channelInfo.channel
    val muted = channel in state.mutedChannels
    val solo = channel in state.soloChannels
    val audible = !muted && (state.soloChannels.isEmpty() || solo)
    Row(
        Modifier.fillMaxWidth().height(64.dp)
            .offset { IntOffset(0, dragOffsetY.roundToInt()) }
            .zIndex(if (dragging) 1f else 0f)
            .shadow(if (dragging) 8.dp else 0.dp)
            .background(if (dragging) Win.PanelHigh else Color.Transparent),
    ) {
        // 轨道头：颜色条 + 乐器名/映射 + M/S 方按钮 + 音量 + 电平
        // 点按选中、长按弹音轨菜单（M/S/滑杆子控件优先响应）
        Row(
            Modifier.width(headWidth).fillMaxHeight()
                .background(if (selected) Win.SelectedSoft else Win.Panel)
                .border(
                    1.dp,
                    if (selected) Win.ButtonBorder else Win.Border,
                )
                .pointerInput(channel) {
                    detectTapGestures(
                        onTap = { onSelect() },
                        onLongPress = { onOpenMenu() },
                    )
                },
        ) {
            Box(
                Modifier.width(3.dp).fillMaxHeight()
                    .background(
                        trackColor(channel).copy(alpha = if (audible) 1f else 0.35f)
                    )
            )
            Column(
                Modifier.weight(1f).fillMaxHeight()
                    .padding(horizontal = 7.dp, vertical = 3.dp),
            ) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Column(Modifier.weight(1f)) {
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            Text(
                                "%02d".format(channel + 1),
                                fontSize = 12.sp,
                                fontWeight = FontWeight.Bold,
                                fontFamily = FontFamily.Monospace,
                                letterSpacing = 1.sp,
                                color = if (selected) {
                                    Win.TextMain
                                } else {
                                    Win.TextDisabled
                                },
                                maxLines = 1,
                            )
                            Spacer(Modifier.width(6.dp))
                            Text(
                                channelInfo.instrumentName,
                                fontSize = 13.sp,
                                fontWeight = FontWeight.Bold,
                                color = if (audible) {
                                    Win.TextMain
                                } else {
                                    Win.TextDim
                                },
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                                modifier = Modifier.weight(1f),
                            )
                        }
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement =
                                Arrangement.spacedBy(5.dp),
                        ) {
                            val override = state.channelTimbres[channel]
                            TimbreTag(
                                text = if (override != null) {
                                    timbreShortLabel(override)
                                } else {
                                    "跟随"
                                },
                                highlighted = override != null,
                            )
                            Text(
                                "→ ${NoteBlockMapping.mappingLabel(channelInfo).substringAfter("→ ")}" +
                                    " · ${channelInfo.noteCount} 音 · " +
                                    dbLabel(
                                        state.channelUserVolumes[channel]
                                            ?: 1f
                                    ),
                                fontSize = 10.sp,
                                color = Win.TextDim,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                                modifier = Modifier.weight(1f),
                            )
                        }
                    }
                    MsButton(
                        label = "M",
                        selected = muted,
                        selectedBg = Color(0xFFB85C70),
                        selectedFg = Color.White,
                        onClick = { PlayerEngine.setChannel(channel, muted) },
                    )
                    Spacer(Modifier.width(4.dp))
                    MsButton(
                        label = "S",
                        selected = solo,
                        selectedBg = Win.SelectedSoft,
                        selectedFg = Win.TextMain,
                        onClick = { PlayerEngine.setSolo(channel, !solo) },
                    )
                }
                Row(
                    Modifier.weight(1f),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    MeterCanvas(
                        parsed = parsed,
                        channel = channel,
                        audible = audible,
                        isPlaying = state.isPlaying,
                        modifier = Modifier.width(52.dp).height(8.dp),
                    )
                    Slider(
                        value = state.channelUserVolumes[channel] ?: 1f,
                        onValueChange = {
                            PlayerEngine.setChannelVolume(channel, it)
                        },
                        valueRange = PlayerEngine.MIN_VOLUME..1f,
                        modifier = Modifier.weight(1f).height(24.dp),
                    )
                }
            }
        }
        LaneCanvas(
            parsed = parsed,
            channelInfo = channelInfo,
            state = state,
            view = view,
            onSeek = onSeek,
            onSelect = onSelect,
            onScrollTimeline = onScrollTimeline,
            onPinchZoom = onPinchZoom,
            onOpenMenu = onOpenMenu,
            onReorderStart = onReorderStart,
            onReorderMove = onReorderMove,
            onReorderEnd = onReorderEnd,
            modifier = Modifier.weight(1f).fillMaxHeight()
                .border(1.dp, Win.Border),
        )
    }
}

@Composable
private fun MsButton(
    label: String,
    selected: Boolean,
    selectedBg: Color,
    selectedFg: Color,
    onClick: () -> Unit,
) {
    // 静音/独奏胶囊：独奏选中绿底绿字，静音选中保留克制红（状态色）
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val pressScale by animateFloatAsState(
        if (pressed) WIN_PRESS_SCALE else 1f,
        spring(dampingRatio = 0.6f, stiffness = 600f),
        label = "msScale",
    )
    Box(
        Modifier.size(width = 30.dp, height = 24.dp)
            .graphicsLayer {
                scaleX = pressScale
                scaleY = pressScale
            }
            .background(
                if (selected) selectedBg else Win.ButtonBg,
                WinRadius.Capsule,
            )
            .border(
                1.dp,
                if (selected) Color.Transparent else Win.ButtonBorder,
                WinRadius.Capsule,
            )
            .clickable(
                interactionSource = interaction,
                indication = null,
                onClick = onClick,
            ),
        contentAlignment = Alignment.Center,
    ) {
        Text(
            label,
            color = if (selected) selectedFg else Win.TextMain,
            fontWeight = FontWeight.Bold,
            fontSize = 11.sp,
        )
    }
}

// MARK: - 钢琴卷帘编辑器（Windows 竖排琴键）

private fun isBlackKey(pitch: Int): Boolean =
    (pitch % 12) in intArrayOf(1, 3, 6, 8, 10)

private fun pitchName(pitch: Int): String {
    val names = arrayOf(
        "C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B",
    )
    return names[pitch % 12] + (pitch / 12 - 1)
}

@Composable
private fun PianoRollEditor(
    parsed: ParsedMidi,
    state: PlayerState,
    view: TimelineView,
    wide: Boolean,
    selectedChannel: Int,
    onSeek: (Double) -> Unit,
    onClose: () -> Unit,
) {
    val channelInfo = parsed.channels.firstOrNull {
        it.channel == selectedChannel
    } ?: parsed.channels.firstOrNull()
    Column(Modifier.fillMaxSize().background(Win.LaneOdd)) {
        Row(
            Modifier.fillMaxWidth().height(26.dp)
                .background(Win.PanelHigh)
                .border(1.dp, Win.Border)
                .padding(start = 8.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(7.dp),
        ) {
            Box(
                Modifier.size(6.dp).background(Win.TextDim, CircleShape),
            )
            Text(
                "01",
                color = Win.TextMain,
                fontSize = 11.sp,
                fontWeight = FontWeight.Bold,
                fontFamily = FontFamily.Monospace,
                letterSpacing = 1.5.sp,
                maxLines = 1,
            )
            Text(
                "钢琴卷帘 — " + if (channelInfo != null) {
                    "%02d %s（点琴键试听 · 点网格跳转）".format(
                        channelInfo.channel + 1, channelInfo.instrumentName,
                    )
                } else {
                    "无音轨"
                },
                fontSize = 12.sp,
                fontWeight = FontWeight.Bold,
                color = Win.TextMain,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.weight(1f),
            )
            if (channelInfo != null) {
                Text(
                    "力度灰阶",
                    fontSize = 10.sp,
                    color = Win.TextDim,
                    maxLines = 1,
                )
            }
            Box(
                Modifier.size(32.dp).clickable(onClick = onClose),
                contentAlignment = Alignment.Center,
            ) {
                Text("✕", color = Win.TextMain, fontSize = 12.sp)
            }
        }
        if (channelInfo == null) {
            Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                Text("这首曲子没有音符轨", color = Win.TextDim)
            }
            return@Column
        }
        // 音高范围：该轨范围外扩到整八度，至少 24 行、至多 37 行
        val rawRange = parsed.pitchRangeByChannel[channelInfo.channel]
            ?: (48..72)
        var lo = (rawRange.first / 12) * 12
        var hi = min(127, ((rawRange.last + 11) / 12) * 12 + 11)
        while (hi - lo + 1 < 25) {
            if (lo >= 12) lo -= 12
            if (hi - lo + 1 < 25 && hi <= 115) hi += 12
            if (lo < 12 && hi > 115) break
        }
        if (hi - lo + 1 > 37) {
            // 超宽音域（可达 0..127）钳到 37 行窗口居中于实际音域，
            // 否则行高被压到几像素、琴键点不准（窗外音符不画）
            val center = (rawRange.first + rawRange.last) / 2
            lo = (center - 18).coerceIn(0, 127 - 36)
            hi = lo + 36
        }
        val keysWidth = if (wide) 64.dp else 48.dp
        Row(Modifier.weight(1f).fillMaxWidth()) {
            PianoKeysCanvas(
                parsed = parsed,
                state = state,
                channelInfo = channelInfo,
                loPitch = lo,
                hiPitch = hi,
                modifier = Modifier.width(keysWidth)
                    .fillMaxHeight()
                    .border(1.dp, Win.Border),
            )
            PianoRollCanvas(
                parsed = parsed,
                state = state,
                view = view,
                channelInfo = channelInfo,
                loPitch = lo,
                hiPitch = hi,
                onSeek = onSeek,
                modifier = Modifier.weight(1f).fillMaxHeight()
                    .border(1.dp, Win.Border),
            )
        }
        // 底部力度条（与卷帘同窗口对齐，只画可见区，可点击 seek）
        Row(
            Modifier.fillMaxWidth().height(if (wide) 52.dp else 40.dp),
        ) {
            Box(
                Modifier.width(keysWidth).fillMaxHeight()
                    .background(Win.Panel)
                    .border(1.dp, Win.Border)
                    .padding(start = 6.dp),
                contentAlignment = Alignment.CenterStart,
            ) {
                Text(
                    "02 力度\nVelocity",
                    fontSize = 9.sp,
                    color = Win.TextDim,
                    lineHeight = 11.sp,
                )
            }
            VelocityCanvas(
                parsed = parsed,
                state = state,
                view = view,
                channelInfo = channelInfo,
                onSeek = onSeek,
                modifier = Modifier.weight(1f).fillMaxHeight()
                    .background(Win.LaneOdd)
                    .border(1.dp, Win.Border),
            )
        }
    }
}

/**
 * 力度条：可见窗口内每音一根力度杆（灰阶），二分定位、30fps 局部重绘，
 * 红色播放头 + 黄色循环区与卷帘一致；点击/拖动 seek。
 */
@Composable
private fun VelocityCanvas(
    parsed: ParsedMidi,
    state: PlayerState,
    view: TimelineView,
    channelInfo: MidiChannelInfo,
    onSeek: (Double) -> Unit,
    modifier: Modifier = Modifier,
) {
    val channel = channelInfo.channel
    val tickState = rememberFrameTick(active = state.isPlaying, frameMillis = 33)
    val posState = rememberPositionState()
    Canvas(
        modifier
            .pointerInput(view, parsed.duration) {
                detectTapGestures { offset ->
                    onSeek(view.timeAtX(offset.x, size.width, parsed.duration))
                }
            }
            .pointerInput(view, parsed.duration) {
                detectHorizontalDragGestures { change, _ ->
                    change.consume()
                    onSeek(
                        view.timeAtX(change.position.x, size.width, parsed.duration)
                    )
                }
            }
    ) {
        @Suppress("UNUSED_EXPRESSION") tickState.value
        @Suppress("UNUSED_EXPRESSION") posState.value
        val laneWidth = size.width.toInt()
        val start = view.viewStart(laneWidth, parsed.duration)
        val end = start + view.windowSeconds(laneWidth)
        val pxPerSecond = view.pxPerSecond
        drawLoopRegion(state, start, pxPerSecond)
        drawBeatGrid(parsed, start, end, pxPerSecond)
        val notes = parsed.notesByChannel[channel].orEmpty()
        val range = parsed.channelNoteRangeInWindow(channel, start, end)
        if (!range.isEmpty()) {
            val pos = PlayerEngine.positionNow()
            for (i in range) {
                val note = notes[i]
                if (note.end < start || note.start > end) continue
                val x = ((note.start - start) * pxPerSecond).toFloat()
                val stemH = size.height * (note.velocity / 127f) * 0.92f
                val active = pos >= note.start && pos < note.end
                val color = if (active) Win.Playhead else velocityColor(note.velocity)
                drawLine(
                    color = color,
                    start = Offset(x, size.height),
                    end = Offset(x, size.height - stemH),
                    strokeWidth = 2f,
                )
                drawCircle(
                    color = color,
                    radius = 2.5f,
                    center = Offset(x, size.height - stemH),
                )
            }
        }
        val pos = PlayerEngine.positionNow()
        val headX = ((pos - start) * pxPerSecond).toFloat()
        if (headX in 0f..size.width) {
            drawLine(
                color = Win.Playhead,
                start = Offset(headX, 0f),
                end = Offset(headX, size.height),
                strokeWidth = 2f,
            )
        }
    }
}

/** 左侧竖排 Windows 式琴键：白键横条、黑键深条、C 音标注，点键试听。 */
@Composable
private fun PianoKeysCanvas(
    parsed: ParsedMidi,
    state: PlayerState,
    channelInfo: MidiChannelInfo,
    loPitch: Int,
    hiPitch: Int,
    modifier: Modifier = Modifier,
) {
    val tickState = rememberFrameTick(active = state.isPlaying, frameMillis = 33)
    // 暂停 seek 时帧时钟停、StateFlow 等值不发射，靠低频进度叶子订阅刷新
    val posState = rememberPositionState()
    val accent = Win.Accent
    val keyLabelColor = Win.KeyLabel
    val labelPaint = remember(keyLabelColor) {
        Paint().apply {
            color = keyLabelColor.toArgb()
            textSize = 24f
            isAntiAlias = true
            textAlign = Paint.Align.RIGHT
        }
    }
    // 激活键 accent 底（深色近白/浅色近黑）键标必须
    // OnAccent 字，旧版灰字压近白/近黑都看不清（同 iOS）
    val onAccent = Win.OnAccent
    val activeLabelPaint = remember(onAccent) {
        Paint().apply {
            color = onAccent.toArgb()
            textSize = 24f
            isAntiAlias = true
            textAlign = Paint.Align.RIGHT
        }
    }
    Canvas(
        modifier.pointerInput(loPitch, hiPitch, channelInfo.channel, channelInfo.program) {
            detectTapGestures { offset ->
                val rows = hiPitch - loPitch + 1
                val rowHeight = size.height / rows
                val row = (offset.y / rowHeight).toInt().coerceIn(0, rows - 1)
                val pitch = hiPitch - row
                PlayerEngine.previewNote(
                    channel = channelInfo.channel,
                    program = channelInfo.program,
                    pitch = pitch,
                )
            }
        }
    ) {
        @Suppress("UNUSED_EXPRESSION") tickState.value
        @Suppress("UNUSED_EXPRESSION") posState.value
        val rows = hiPitch - loPitch + 1
        val rowHeight = size.height / rows
        val pos = PlayerEngine.positionNow()
        val activePitches = HashSet<Int>()
        if (state.isPlaying || pos > 0) {
            for (note in parsed.activeNotesAt(pos)) {
                if (note.channel == channelInfo.channel) {
                    activePitches.add(note.pitch)
                }
            }
        }
        for (row in 0 until rows) {
            val pitch = hiPitch - row
            val y = row * rowHeight
            val black = isBlackKey(pitch)
            val active = pitch in activePitches
            // 白键底（整行）
            drawRect(
                color = if (active && !black) accent else Win.KeyWhite,
                topLeft = Offset(0f, y),
                size = Size(size.width, rowHeight),
            )
            if (black) {
                // 黑键深条（左侧约 62% 宽，Windows 宿主样式）
                drawRect(
                    color = if (active) accent else Win.KeyBlack,
                    topLeft = Offset(0f, y),
                    size = Size(size.width * 0.62f, rowHeight),
                )
            }
            drawLine(
                color = Win.Border,
                start = Offset(0f, y + rowHeight),
                end = Offset(size.width, y + rowHeight),
                strokeWidth = 1f,
            )
            if (pitch % 12 == 0) {
                drawContext.canvas.nativeCanvas.drawText(
                    pitchName(pitch),
                    size.width - 6f,
                    y + rowHeight * 0.72f,
                    if (active) activeLabelPaint else labelPaint,
                )
            }
        }
    }
}

/** 卷帘网格：黑键行深底、该轨真实音符块、播放头；只画可见窗口。 */
@Composable
private fun PianoRollCanvas(
    parsed: ParsedMidi,
    state: PlayerState,
    view: TimelineView,
    channelInfo: MidiChannelInfo,
    loPitch: Int,
    hiPitch: Int,
    onSeek: (Double) -> Unit,
    modifier: Modifier = Modifier,
) {
    val channel = channelInfo.channel
    val muted = channel in state.mutedChannels
    val audible = !muted &&
        (state.soloChannels.isEmpty() || channel in state.soloChannels)
    val tickState = rememberFrameTick(active = state.isPlaying, frameMillis = 33)
    val posState = rememberPositionState()
    val corner = remember { CornerRadius(2f, 2f) }
    Canvas(
        modifier
            .pointerInput(view, parsed.duration) {
                detectTapGestures { offset ->
                    onSeek(view.timeAtX(offset.x, size.width, parsed.duration))
                }
            }
            .pointerInput(view, parsed.duration) {
                detectHorizontalDragGestures { change, _ ->
                    change.consume()
                    onSeek(view.timeAtX(change.position.x, size.width, parsed.duration))
                }
            }
    ) {
        @Suppress("UNUSED_EXPRESSION") tickState.value
        @Suppress("UNUSED_EXPRESSION") posState.value
        val rows = hiPitch - loPitch + 1
        val rowHeight = size.height / rows
        val laneWidth = size.width.toInt()
        val start = view.viewStart(laneWidth, parsed.duration)
        val end = start + view.windowSeconds(laneWidth)
        val pxPerSecond = view.pxPerSecond
        // 行底色（黑键行深、C 行分隔线亮）
        for (row in 0 until rows) {
            val pitch = hiPitch - row
            val y = row * rowHeight
            drawRect(
                color = if (isBlackKey(pitch)) {
                    Win.RollBlackRow
                } else {
                    Win.RollWhiteRow
                },
                topLeft = Offset(0f, y),
                size = Size(size.width, rowHeight),
            )
            if (pitch % 12 == 0) {
                drawLine(
                    color = Win.ButtonBorder,
                    start = Offset(0f, y + rowHeight),
                    end = Offset(size.width, y + rowHeight),
                    strokeWidth = 1.5f,
                )
            }
        }
        // 黄色循环区 + 三级网格（小节/拍/十六分）
        drawLoopRegion(state, start, pxPerSecond)
        drawBeatGrid(parsed, start, end, pxPerSecond)
        // 音符块（只画可见窗口）
        val notes = parsed.notesByChannel[channel].orEmpty()
        val range = parsed.channelNoteRangeInWindow(channel, start, end)
        if (!range.isEmpty()) {
            val pos = PlayerEngine.positionNow()
            for (i in range) {
                val note = notes[i]
                if (note.end < start || note.start > end) continue
                if (note.pitch < loPitch || note.pitch > hiPitch) continue
                val x = ((note.start - start) * pxPerSecond).toFloat()
                val w = max(3f, ((note.end - note.start) * pxPerSecond).toFloat())
                val y = (hiPitch - note.pitch) * rowHeight
                val active = pos >= note.start && pos < note.end
                // 力度灰阶；静音降透明；正在响描白边
                val velColor = velocityColor(note.velocity)
                val color = if (!audible) {
                    velColor.copy(alpha = 0.22f)
                } else {
                    velColor
                }
                drawRoundRect(
                    color = color,
                    topLeft = Offset(x, y + 1f),
                    size = Size(w, max(2f, rowHeight - 2f)),
                    cornerRadius = corner,
                )
                if (active && audible) {
                    drawRoundRect(
                        color = Win.Accent.copy(alpha = 0.85f),
                        topLeft = Offset(x, y + 1f),
                        size = Size(w, max(2f, rowHeight - 2f)),
                        cornerRadius = corner,
                        style = androidx.compose.ui.graphics.drawscope.Stroke(1.5f),
                    )
                }
            }
        }
        val pos = PlayerEngine.positionNow()
        val headX = ((pos - start) * pxPerSecond).toFloat()
        if (headX in 0f..size.width) {
            drawLine(
                color = Win.Playhead,
                start = Offset(headX, 0f),
                end = Offset(headX, size.height),
                strokeWidth = 2f,
            )
        }
    }
}

// MARK: - Canvas 内容（标尺 / lane / 电平，只画可见窗口）

/**
 * 帧时钟（G 性能）：返回 State 对象，调用方在 Canvas draw
 * 阶段读 .value，只失效绘制不重组（旧版返回 Long 值，逐帧
 * 重组整个 Canvas 组件）。窗口最小化/被遮挡时停帧回调，
 * 还原/露出自动恢复。
 */
@Composable
private fun rememberFrameTick(
    active: Boolean,
    frameMillis: Long,
): State<Long> {
    val tick = remember { mutableLongStateOf(0L) }
    val visible = LocalWinVisible.current
    LaunchedEffect(active, visible) {
        if (!active || !visible) return@LaunchedEffect
        var last = 0L
        while (isActive) {
            withFrameMillis { frameTime ->
                if (frameTime - last >= frameMillis) {
                    last = frameTime
                    tick.longValue = frameTime
                }
            }
        }
    }
    return tick
}

@Composable
private fun RulerCanvas(
    parsed: ParsedMidi,
    state: PlayerState,
    view: TimelineView,
    onSeek: (Double) -> Unit,
    modifier: Modifier = Modifier,
) {
    val tickState = rememberFrameTick(active = state.isPlaying, frameMillis = 33)
    val posState = rememberPositionState()
    val labelColor = Win.TextDim
    val textPaint = remember(labelColor) {
        Paint().apply {
            color = labelColor.toArgb()
            textSize = 24f
            isAntiAlias = true
        }
    }
    Canvas(
        modifier
            .pointerInput(view, parsed.duration) {
                detectTapGestures { offset ->
                    onSeek(view.timeAtX(offset.x, size.width, parsed.duration))
                }
            }
            .pointerInput(view, parsed.duration) {
                detectHorizontalDragGestures { change, _ ->
                    change.consume()
                    onSeek(view.timeAtX(change.position.x, size.width, parsed.duration))
                }
            }
    ) {
        @Suppress("UNUSED_EXPRESSION") tickState.value
        @Suppress("UNUSED_EXPRESSION") posState.value
        val laneWidth = size.width.toInt()
        val start = view.viewStart(laneWidth, parsed.duration)
        val end = start + view.windowSeconds(laneWidth)
        val pxPerSecond = view.pxPerSecond
        drawLoopRegion(state, start, pxPerSecond)
        val beats = parsed.beatTimes
        if (beats.isNotEmpty()) {
            var index = beats.binarySearch(start)
            if (index < 0) index = -index - 1
            var i = max(0, index - 1)
            while (i < beats.size && beats[i] <= end) {
                val x = ((beats[i] - start) * pxPerSecond).toFloat()
                val isBar = i % parsed.beatsPerBar == 0
                drawLine(
                    color = labelColor.copy(alpha = if (isBar) 0.95f else 0.6f),
                    start = Offset(x, if (isBar) size.height * 0.4f else size.height * 0.68f),
                    end = Offset(x, size.height),
                    strokeWidth = 1f,
                )
                if (isBar && x >= 0) {
                    drawContext.canvas.nativeCanvas.drawText(
                        "${i / parsed.beatsPerBar + 1}",
                        x + 4f,
                        size.height * 0.4f,
                        textPaint,
                    )
                }
                i += 1
            }
        }
        val step = when {
            pxPerSecond >= 80 -> 1.0
            pxPerSecond >= 30 -> 5.0
            pxPerSecond >= 10 -> 10.0
            pxPerSecond >= 4 -> 30.0
            else -> 60.0
        }
        var t = floor(start / step) * step
        while (t <= end) {
            val x = ((t - start) * pxPerSecond).toFloat()
            if (x >= 0) {
                drawContext.canvas.nativeCanvas.drawText(
                    formatTime(t),
                    x + 4f,
                    size.height - 4f,
                    textPaint,
                )
            }
            t += step
        }
        val pos = PlayerEngine.positionNow()
        val headX = ((pos - start) * pxPerSecond).toFloat()
        if (headX in 0f..size.width) {
            drawLine(
                color = Win.Playhead,
                start = Offset(headX, 0f),
                end = Offset(headX, size.height),
                strokeWidth = 2f,
            )
            drawPath(
                path = Path().apply {
                    moveTo(headX - 7f, 0f)
                    lineTo(headX + 7f, 0f)
                    lineTo(headX, 12f)
                    close()
                },
                color = Win.Playhead,
            )
        }
    }
}

@Composable
private fun LaneCanvas(
    parsed: ParsedMidi,
    channelInfo: MidiChannelInfo,
    state: PlayerState,
    view: TimelineView,
    onSeek: (Double) -> Unit,
    onSelect: () -> Unit,
    onScrollTimeline: (Double) -> Unit,
    onPinchZoom: (Float, Double, Float) -> Unit,
    onOpenMenu: () -> Unit,
    onReorderStart: () -> Unit,
    onReorderMove: (Float) -> Unit,
    onReorderEnd: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val channel = channelInfo.channel
    val muted = channel in state.mutedChannels
    val audible = !muted &&
        (state.soloChannels.isEmpty() || channel in state.soloChannels)
    val tickState = rememberFrameTick(active = state.isPlaying, frameMillis = 33)
    val posState = rememberPositionState()
    val corner = remember { CornerRadius(2f, 2f) }
    val laneBg = if (channel % 2 == 0) Win.LaneEven else Win.LaneOdd
    // 片段块起止预计算（每帧只读，不全扫音符）
    val clipRange = remember(parsed, channel) {
        val list = parsed.notesByChannel[channel].orEmpty()
        if (list.isEmpty()) {
            null
        } else {
            var endMax = list.first().end
            for (note in list) {
                if (note.end > endMax) endMax = note.end
            }
            list.first().start to endMax
        }
    }
    // 统一手势状态机（互不误触）：
    // 点按=seek 到该处；横向滑动=滚动时间轴预览（不 seek）；
    // 长按后拖动=移动音轨顺序；长按松手未拖动=音轨菜单；
    // 双指捏合=水平缩放（捏合中心锚定）；竖向滑动不消费，
    // 交给 LazyColumn 滚音轨列表。回调/view 用 updatedState，
    // 滚动/缩放引起重组时不重启手势。
    val currentView by rememberUpdatedState(view)
    val currentSeek by rememberUpdatedState(onSeek)
    val currentSelect by rememberUpdatedState(onSelect)
    val currentScroll by rememberUpdatedState(onScrollTimeline)
    val currentPinch by rememberUpdatedState(onPinchZoom)
    val currentMenu by rememberUpdatedState(onOpenMenu)
    val currentReorderStart by rememberUpdatedState(onReorderStart)
    val currentReorderMove by rememberUpdatedState(onReorderMove)
    val currentReorderEnd by rememberUpdatedState(onReorderEnd)
    Canvas(
        modifier
            .background(laneBg)
            .pointerInput(channel, parsed.duration) {
                val longPressMs = viewConfiguration.longPressTimeoutMillis
                val slop = viewConfiguration.touchSlop
                awaitPointerEventScope {
                    while (true) {
                        var down: PointerInputChange? = null
                        while (down == null) {
                            val e = awaitPointerEvent()
                            down = e.changes.firstOrNull {
                                it.pressed && !it.previousPressed
                            }
                        }
                        val downChange = down!!
                        val downPos = downChange.position
                        val downId = downChange.id
                        val downTime = downChange.uptimeMillis
                        var lastTime = downTime
                        var lastPos = downPos
                        // 0 未定 1 滚动预览 2 移轨 3 捏合 4 竖滑放行 5 捏合后忽略
                        var mode = 0
                        var longPressed = false
                        var pinchDist = 0f
                        var pinchAnchorTime = 0.0
                        var finished = false
                        while (!finished) {
                            val event = if (!longPressed && mode == 0) {
                                val remain = downTime + longPressMs - lastTime
                                if (remain <= 0) {
                                    null
                                } else {
                                    withTimeoutOrNull(remain) {
                                        awaitPointerEvent()
                                    }
                                }
                            } else {
                                awaitPointerEvent()
                            }
                            if (event == null) {
                                // 静止长按到时（无移动事件也要触发）
                                longPressed = true
                                currentSelect()
                                continue
                            }
                            lastTime = event.changes
                                .maxOfOrNull { it.uptimeMillis } ?: lastTime
                            val pressed = event.changes.filter { it.pressed }
                            if (pressed.size >= 2) {
                                val a = pressed[0].position
                                val b = pressed[1].position
                                val centroid = Offset(
                                    (a.x + b.x) / 2f, (a.y + b.y) / 2f,
                                )
                                val dist = (a - b).getDistance()
                                if (mode != 3) {
                                    if (mode == 2) currentReorderEnd()
                                    mode = 3
                                    pinchDist = dist
                                    pinchAnchorTime = currentView.timeAtX(
                                        centroid.x, size.width, parsed.duration,
                                    )
                                } else if (pinchDist > 0f && dist > 0f) {
                                    currentPinch(
                                        dist / pinchDist,
                                        pinchAnchorTime,
                                        centroid.x,
                                    )
                                    pinchDist = dist
                                }
                                pressed.forEach { it.consume() }
                                continue
                            }
                            if (pressed.isEmpty()) {
                                val up = event.changes
                                    .firstOrNull { it.id == downId }
                                    ?: event.changes.firstOrNull()
                                when {
                                    mode == 2 -> currentReorderEnd()
                                    mode != 0 -> Unit
                                    longPressed -> {
                                        up?.consume()
                                        currentSelect()
                                        currentMenu()
                                    }
                                    else -> {
                                        val upPos = up?.position ?: lastPos
                                        if ((upPos - downPos)
                                                .getDistance() <= slop * 1.5f
                                        ) {
                                            up?.consume()
                                            currentSelect()
                                            currentSeek(
                                                currentView.timeAtX(
                                                    upPos.x, size.width,
                                                    parsed.duration,
                                                ),
                                            )
                                        }
                                    }
                                }
                                finished = true
                                continue
                            }
                            val change = pressed
                                .firstOrNull { it.id == downId }
                                ?: pressed.first()
                            val pos = change.position
                            val dxTotal = pos.x - downPos.x
                            val dyTotal = pos.y - downPos.y
                            when (mode) {
                                0 -> {
                                    if (longPressed) {
                                        if (max(abs(dxTotal), abs(dyTotal)) > slop) {
                                            mode = 2
                                            currentReorderStart()
                                            currentReorderMove(dyTotal)
                                            change.consume()
                                        }
                                    } else if (
                                        max(abs(dxTotal), abs(dyTotal)) > slop
                                    ) {
                                        if (abs(dxTotal) >= abs(dyTotal)) {
                                            mode = 1
                                            currentScroll(
                                                -dxTotal /
                                                    currentView.pxPerSecond
                                                        .toDouble(),
                                            )
                                            change.consume()
                                        } else {
                                            // 竖滑：不消费，列表自己滚
                                            mode = 4
                                        }
                                    }
                                }
                                1 -> {
                                    currentScroll(
                                        -(pos.x - lastPos.x) /
                                            currentView.pxPerSecond.toDouble(),
                                    )
                                    change.consume()
                                }
                                2 -> {
                                    currentReorderMove(pos.y - lastPos.y)
                                    change.consume()
                                }
                                3 -> {
                                    // 捏合松开一指：剩余手指不再触发
                                    mode = 5
                                    change.consume()
                                }
                                5 -> change.consume()
                                else -> Unit
                            }
                            lastPos = pos
                        }
                    }
                }
            }
    ) {
        @Suppress("UNUSED_EXPRESSION") tickState.value
        @Suppress("UNUSED_EXPRESSION") posState.value
        val laneWidth = size.width.toInt()
        val start = view.viewStart(laneWidth, parsed.duration)
        val end = start + view.windowSeconds(laneWidth)
        val pxPerSecond = view.pxPerSecond
        val notes = parsed.notesByChannel[channel].orEmpty()
        val baseColor = trackColor(channel)
        // 彩色片段块：该轨首音到末音的整段（Windows 宿主 clip 样式）
        if (clipRange != null) {
            val clipStart = clipRange.first
            val clipEnd = clipRange.second
            val x1 = ((clipStart - start) * pxPerSecond).toFloat()
            val x2 = ((clipEnd - start) * pxPerSecond).toFloat()
            if (x2 > 0 && x1 < size.width) {
                val left = max(0f, x1)
                val right = min(size.width, x2)
                drawRect(
                    color = baseColor.copy(alpha = if (audible) 0.16f else 0.07f),
                    topLeft = Offset(left, 4f),
                    size = Size(right - left, size.height - 8f),
                )
                drawRect(
                    color = baseColor.copy(alpha = if (audible) 0.85f else 0.35f),
                    topLeft = Offset(left, 4f),
                    size = Size(right - left, 2f),
                )
                drawRect(
                    color = baseColor.copy(alpha = if (audible) 0.85f else 0.35f),
                    topLeft = Offset(left, size.height - 6f),
                    size = Size(right - left, 2f),
                )
            }
        }
        drawLoopRegion(state, start, pxPerSecond)
        drawBeatGrid(parsed, start, end, pxPerSecond)
        val range = parsed.channelNoteRangeInWindow(channel, start, end)
        if (!range.isEmpty()) {
            val pitchRange = parsed.pitchRangeByChannel[channel] ?: (48..84)
            val pitchSpan = max(1, pitchRange.last - pitchRange.first)
            val pos = PlayerEngine.positionNow()
            val noteHeight = max(3f, size.height / (pitchSpan + 1) * 0.9f)
            for (i in range) {
                val note = notes[i]
                if (note.end < start || note.start > end) continue
                val x = ((note.start - start) * pxPerSecond).toFloat()
                val w = max(3f, ((note.end - note.start) * pxPerSecond).toFloat())
                val yFraction = (pitchRange.last - note.pitch).toFloat() / pitchSpan
                val y = yFraction * (size.height - noteHeight)
                val active = pos >= note.start && pos < note.end
                val color = when {
                    !audible -> baseColor.copy(alpha = 0.22f)
                    active -> Win.Accent
                    // 轨色 + 力度透明度（弱音淡、强音实）
                    else -> baseColor.copy(
                        alpha = 0.45f + 0.55f * (note.velocity / 127f),
                    )
                }
                drawRoundRect(
                    color = color,
                    topLeft = Offset(x, y),
                    size = Size(w, noteHeight),
                    cornerRadius = corner,
                )
            }
        }
        val pos = PlayerEngine.positionNow()
        val headX = ((pos - start) * pxPerSecond).toFloat()
        if (headX in 0f..size.width) {
            drawLine(
                color = Win.Playhead,
                start = Offset(headX, 0f),
                end = Offset(headX, size.height),
                strokeWidth = 2f,
            )
        }
    }
}

/**
 * 通道电平表（分段绿/黄/红）：按最近触发音符力度估算，15fps 只重绘
 * 这一小块。channel = -1 为 Master（全部可听通道取最大）。
 */
@Composable
private fun MeterCanvas(
    parsed: ParsedMidi?,
    channel: Int,
    audible: Boolean,
    isPlaying: Boolean,
    modifier: Modifier = Modifier,
    vertical: Boolean = false,
    audibleChannels: Set<Int>? = null,
) {
    val tickState = rememberFrameTick(active = isPlaying, frameMillis = 66)
    Canvas(modifier.background(Win.DisplayBg)) {
        @Suppress("UNUSED_EXPRESSION") tickState.value
        var level = 0f
        if (parsed != null && isPlaying) {
            val pos = PlayerEngine.positionNow()
            if (channel >= 0) {
                val range = parsed.channelNoteRangeInWindow(
                    channel, pos - 0.25, pos,
                )
                val notes = parsed.notesByChannel[channel].orEmpty()
                if (!range.isEmpty()) {
                    for (i in range) {
                        val note = notes[i]
                        if (note.start <= pos && pos < note.end + 0.15) {
                            val decay =
                                (1.0 - max(0.0, pos - note.end) / 0.15).toFloat()
                            level = max(level, note.velocity / 127f * decay)
                        }
                    }
                }
            } else {
                val range = parsed.noteIndexRangeInWindow(pos - 0.25, pos)
                if (!range.isEmpty()) {
                    for (i in range) {
                        val note = parsed.notes[i]
                        if (audibleChannels != null &&
                            note.channel !in audibleChannels
                        ) {
                            continue
                        }
                        if (note.start <= pos && pos < note.end + 0.15) {
                            val decay =
                                (1.0 - max(0.0, pos - note.end) / 0.15).toFloat()
                            level = max(level, note.velocity / 127f * decay)
                        }
                    }
                }
            }
        }
        // 分段绘制：横 14 段 / 竖 18 段，灰阶填充，仅 >0.85 过载保留红
        val segments = if (vertical) 18 else 14
        val lit = (level.coerceIn(0f, 1f) * segments).roundToInt()
        for (seg in 0 until segments) {
            val fraction = (seg + 1).toFloat() / segments
            val segColor = when {
                seg >= lit -> Win.GridLine.copy(alpha = 0.35f)
                !audible -> Win.TextDim
                fraction > 0.85f -> Color(0xFFE08A8A)
                fraction > 0.65f -> Win.Accent
                else -> Win.Accent.copy(alpha = 0.55f)
            }
            if (vertical) {
                val segH = size.height / segments
                drawRect(
                    color = segColor,
                    topLeft = Offset(
                        1f,
                        size.height - (seg + 1) * segH + 1f,
                    ),
                    size = Size(size.width - 2f, max(1f, segH - 2f)),
                )
            } else {
                val segW = size.width / segments
                drawRect(
                    color = segColor,
                    topLeft = Offset(seg * segW + 1f, 1f),
                    size = Size(max(1f, segW - 2f), size.height - 2f),
                )
            }
        }
    }
}

// MARK: - 混音台（通道条：Pan / 推子 / 电平 / M·S + Master）

/**
 * 混音台窗口：每轨一条通道（色条、乐器名、Pan、dB、M/S、竖推子、
 * 分段电平），末尾 Master 主音量。窄/矮窗口自动紧凑（隐藏 Pan/dB 行），
 * 通道多时横向滚动。Pan 叠加在曲目 CC10 之上（引擎 setChannelPan）。
 */
@Composable
private fun MixerPanel(
    parsed: ParsedMidi,
    state: PlayerState,
    selectedChannel: Int,
    onSelectChannel: (Int) -> Unit,
) {
    BoxWithConstraints(Modifier.fillMaxSize().background(Win.LaneOdd)) {
        val compact = maxHeight < 150.dp
        val stripWidth = if (maxWidth < 560.dp) 78.dp else 94.dp
        Column(Modifier.fillMaxSize()) {
        if (!compact) {
            ModuleHeader(
                "01",
                "通道条 · ${parsed.channels.size} 轨 + Master",
                Modifier.fillMaxWidth()
                    .padding(horizontal = 12.dp, vertical = 6.dp),
            )
        }
        Row(
            Modifier.weight(1f).fillMaxWidth()
                .horizontalScroll(rememberScrollState())
                .padding(horizontal = 12.dp, vertical = 6.dp),
            horizontalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            for ((stripIndex, channelInfo) in parsed.channels.withIndex()) {
                val channel = channelInfo.channel
                val muted = channel in state.mutedChannels
                val solo = channel in state.soloChannels
                val audible = !muted &&
                    (state.soloChannels.isEmpty() || solo)
                val volume = state.channelUserVolumes[channel] ?: 1f
                val pan = state.channelUserPans[channel] ?: 0f
                ModuleEnter(
                    stripIndex,
                    Modifier.width(stripWidth).fillMaxHeight(),
                ) {
                Column(
                    Modifier.fillMaxSize()
                        .background(
                            if (channel == selectedChannel) {
                                Win.PanelHigh
                            } else {
                                Win.Panel
                            },
                            WinRadius.Inner,
                        )
                        .border(
                            1.dp,
                            if (channel == selectedChannel) {
                                Win.ButtonBorder
                            } else {
                                Win.Border
                            },
                            WinRadius.Inner,
                        )
                        .clickable { onSelectChannel(channel) }
                        .padding(horizontal = 6.dp, vertical = 4.dp),
                    horizontalAlignment = Alignment.CenterHorizontally,
                ) {
                    Box(
                        Modifier.fillMaxWidth().height(3.dp)
                            .background(trackColor(channel))
                    )
                    Spacer(Modifier.height(3.dp))
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(4.dp),
                    ) {
                        Box(
                            Modifier.size(5.dp).background(
                                if (channel == selectedChannel) {
                                    Win.TextMain
                                } else {
                                    Color.Transparent
                                },
                                CircleShape,
                            ),
                        )
                        Text(
                            "%02d %s".format(
                                channel + 1, channelInfo.instrumentName,
                            ),
                            fontSize = 11.sp,
                            fontWeight = FontWeight.Bold,
                            color = when {
                                channel == selectedChannel -> Win.TextMain
                                audible -> Win.TextMain
                                else -> Win.TextDim
                            },
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                    }
                    if (!compact) {
                        Text(
                            "Pan " + when {
                                pan < -0.02f ->
                                    "L${(-pan * 100).roundToInt()}"
                                pan > 0.02f ->
                                    "R${(pan * 100).roundToInt()}"
                                else -> "C"
                            },
                            fontSize = 10.sp,
                            color = Win.TextDim,
                            fontFamily = FontFamily.Monospace,
                            maxLines = 1,
                            modifier = Modifier.clickable {
                                PlayerEngine.setChannelPan(channel, 0f)
                            },
                        )
                        Slider(
                            value = pan,
                            onValueChange = {
                                PlayerEngine.setChannelPan(channel, it)
                            },
                            valueRange = -1f..1f,
                            modifier = Modifier.fillMaxWidth().height(22.dp),
                        )
                        Text(
                            dbLabel(volume),
                            fontSize = 10.sp,
                            color = Win.TextDim,
                            fontFamily = FontFamily.Monospace,
                            maxLines = 1,
                        )
                    }
                    Row(
                        horizontalArrangement = Arrangement.spacedBy(4.dp),
                    ) {
                        MsButton(
                            label = "M",
                            selected = muted,
                            selectedBg = Color(0xFFB85C70),
                            selectedFg = Color.White,
                            onClick = {
                                PlayerEngine.setChannel(channel, muted)
                            },
                        )
                        MsButton(
                            label = "S",
                            selected = solo,
                            selectedBg = Win.SelectedSoft,
                            selectedFg = Win.TextMain,
                            onClick = {
                                PlayerEngine.setSolo(channel, !solo)
                            },
                        )
                    }
                    Spacer(Modifier.height(4.dp))
                    Row(
                        Modifier.weight(1f).fillMaxWidth(),
                        horizontalArrangement = Arrangement.Center,
                    ) {
                        VerticalFader(
                            value = volume,
                            onValueChange = {
                                PlayerEngine.setChannelVolume(channel, it)
                            },
                            color = trackColor(channel),
                            modifier = Modifier.width(30.dp).fillMaxHeight(),
                        )
                        Spacer(Modifier.width(5.dp))
                        MeterCanvas(
                            parsed = parsed,
                            channel = channel,
                            audible = audible,
                            isPlaying = state.isPlaying,
                            vertical = true,
                            modifier = Modifier.width(12.dp).fillMaxHeight(),
                        )
                    }
                    Text(
                        "Stereo Out",
                        fontSize = 8.sp,
                        color = Win.TextDisabled,
                        maxLines = 1,
                    )
                }
                }
            }
            // Master 通道条
            val audibleChannels = parsed.channels
                .map { it.channel }
                .filter { ch ->
                    ch !in state.mutedChannels &&
                        (state.soloChannels.isEmpty() ||
                            ch in state.soloChannels)
                }
                .toSet()
            ModuleEnter(
                parsed.channels.size,
                Modifier.width(stripWidth).fillMaxHeight(),
            ) {
            Column(
                Modifier.fillMaxSize()
                    .background(Win.PanelHigh, WinRadius.Inner)
                    .border(1.dp, Win.ButtonBorder, WinRadius.Inner)
                    .padding(horizontal = 6.dp, vertical = 4.dp),
                horizontalAlignment = Alignment.CenterHorizontally,
            ) {
                Box(
                    Modifier.fillMaxWidth().height(3.dp)
                        .background(Win.TextMain)
                )
                Spacer(Modifier.height(3.dp))
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(4.dp),
                ) {
                    Box(
                        Modifier.size(5.dp)
                            .background(Win.TextDim, CircleShape),
                    )
                    Text(
                        "Master",
                        fontSize = 11.sp,
                        fontWeight = FontWeight.Bold,
                        color = Win.TextMain,
                        maxLines = 1,
                    )
                }
                if (!compact) {
                    Text(
                        "Pan C",
                        fontSize = 10.sp,
                        color = Win.TextDim,
                        fontFamily = FontFamily.Monospace,
                        maxLines = 1,
                    )
                    Spacer(Modifier.height(22.dp))
                    Text(
                        dbLabel(state.masterVolume),
                        fontSize = 10.sp,
                        color = Win.TextDim,
                        fontFamily = FontFamily.Monospace,
                        maxLines = 1,
                    )
                }
                Spacer(Modifier.height(26.dp))
                Row(
                    Modifier.weight(1f).fillMaxWidth(),
                    horizontalArrangement = Arrangement.Center,
                ) {
                    VerticalFader(
                        value = state.masterVolume,
                        onValueChange = { PlayerEngine.setMasterVolume(it) },
                        color = Win.TextMain,
                        modifier = Modifier.width(30.dp).fillMaxHeight(),
                    )
                    Spacer(Modifier.width(5.dp))
                    MeterCanvas(
                        parsed = parsed,
                        channel = -1,
                        audible = true,
                        isPlaying = state.isPlaying,
                        vertical = true,
                        audibleChannels = audibleChannels,
                        modifier = Modifier.width(12.dp).fillMaxHeight(),
                    )
                }
                Text(
                    "Stereo Out",
                    fontSize = 8.sp,
                    color = Win.TextDisabled,
                    maxLines = 1,
                )
            }
            }
        }
        }
    }
}

/**
 * 竖推子：点击定位 + 竖拖（拖动只回调音量，引擎侧已合并高频回调）。
 * value/onValueChange 用 rememberUpdatedState，避免手势闭包读旧值。
 */
@Composable
private fun VerticalFader(
    value: Float,
    onValueChange: (Float) -> Unit,
    color: Color,
    modifier: Modifier = Modifier,
) {
    val currentValue = rememberUpdatedState(value)
    val currentCallback = rememberUpdatedState(onValueChange)
    var trackHeightPx by remember { mutableIntStateOf(0) }
    Canvas(
        modifier
            .onSizeChanged { trackHeightPx = it.height }
            .pointerInput(Unit) {
                detectTapGestures { offset ->
                    if (size.height > 0) {
                        // 推子下限统一 0.05（26.4.0）：点按/拖动/
                        // 横滑杆/落盘同一口径，真静音用 M 静音键
                        currentCallback.value(
                            (1f - offset.y / size.height)
                                .coerceIn(PlayerEngine.MIN_VOLUME, 1f)
                        )
                    }
                }
            }
            .pointerInput(Unit) {
                detectVerticalDragGestures { change, dragAmount ->
                    change.consume()
                    if (size.height > 0) {
                        currentCallback.value(
                            (currentValue.value - dragAmount / size.height)
                                .coerceIn(PlayerEngine.MIN_VOLUME, 1f)
                        )
                    }
                }
            }
    ) {
        @Suppress("UNUSED_EXPRESSION") trackHeightPx
        val centerX = size.width / 2f
        val topPad = 8f
        val bottomPad = 8f
        val trackH = max(1f, size.height - topPad - bottomPad)
        // 刻度
        for (step in 0..10) {
            val y = topPad + trackH * step / 10f
            val tickW = if (step % 5 == 0) 9f else 5f
            drawLine(
                color = Win.TextDisabled.copy(alpha = 0.6f),
                start = Offset(centerX - tickW - 4f, y),
                end = Offset(centerX - 4f, y),
                strokeWidth = 1f,
            )
            drawLine(
                color = Win.TextDisabled.copy(alpha = 0.6f),
                start = Offset(centerX + 4f, y),
                end = Offset(centerX + tickW + 4f, y),
                strokeWidth = 1f,
            )
        }
        // 轨道槽 + 已填充段
        drawRect(
            color = Win.LaneOdd,
            topLeft = Offset(centerX - 2f, topPad),
            size = Size(4f, trackH),
        )
        val fillH = trackH * value.coerceIn(0f, 1f)
        drawRect(
            color = color,
            topLeft = Offset(centerX - 2f, topPad + trackH - fillH),
            size = Size(4f, fillH),
        )
        // 推子帽
        val capY = topPad + trackH * (1f - value.coerceIn(0f, 1f))
        drawRoundRect(
            color = Win.TextMain,
            topLeft = Offset(centerX - 13f, capY - 6f),
            size = Size(26f, 12f),
            cornerRadius = CornerRadius(2f, 2f),
        )
        // 显示审计：推子帽刻线旧用 Panel（深色 6% alpha）几乎
        // 看不见，改 LaneOdd 与帽面反差
        drawLine(
            color = Win.LaneOdd,
            start = Offset(centerX - 13f, capY),
            end = Offset(centerX + 13f, capY),
            strokeWidth = 2f,
        )
    }
}

// MARK: - 浮动窗口（拖动/八向缩放/最小化/最大化/吸附）与任务栏

@Composable
private fun EmptyWindowHint(text: String) {
    Box(
        Modifier.fillMaxSize().background(Win.LaneOdd).padding(20.dp),
        contentAlignment = Alignment.Center,
    ) {
        Column(horizontalAlignment = Alignment.CenterHorizontally) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(7.dp),
            ) {
                Box(
                    Modifier.size(6.dp)
                        .background(Win.TextDim, CircleShape),
                )
                Text(
                    "暂无内容",
                    color = Win.TextDim,
                    fontSize = 11.sp,
                    fontWeight = FontWeight.Bold,
                    letterSpacing = 2.sp,
                    maxLines = 1,
                )
            }
            Spacer(Modifier.height(10.dp))
            Box(
                Modifier.size(44.dp)
                    .clip(WinRadius.Inner)
                    .background(Win.PanelHigh)
                    .border(1.dp, Win.Border, WinRadius.Inner),
                contentAlignment = Alignment.Center,
            ) {
                WinVectorIcon(
                    WinIconKind.SOUND, tint = Win.TextDim,
                    modifier = Modifier.size(22.dp),
                )
            }
            Spacer(Modifier.height(10.dp))
            Text(text, color = Win.TextDim, fontSize = 13.sp)
        }
    }
}

/**
 * 拖动/缩放状态持有器。几何快照状态（active/gx/gy/gw/gh）只在
 * layout 阶段读取：拖动写入只让本窗口 relayout，不重组窗口内容。
 * 手势数学用普通字段（起始几何 + 累计像素位移），不每帧分配数组。
 */
private class WindowDragState {
    var active by mutableStateOf(false)
    var gx by mutableFloatStateOf(0f)
    var gy by mutableFloatStateOf(0f)
    var gw by mutableFloatStateOf(0f)
    var gh by mutableFloatStateOf(0f)
    var pendingCommit by mutableStateOf(false)
    val startGeom = FloatArray(4)
    val latestGeom = FloatArray(4)
    val preCommitEff = FloatArray(4)
    var cumXPx = 0f
    var cumYPx = 0f
    var snapJob: Job? = null
    var geomJobs: List<Job> = emptyList()
    var prevMaximized: Boolean? = null
}

/**
 * DAW 浮动窗口：标题栏拖动、—/▢/✕、八方向边缘缩放、点击置顶、
 * 焦点标题栏高亮。位置/大小为桌面占比。
 *
 * Win11 动画（Microsoft Motion）：打开缩放 0.92→1 + 淡入 250ms、
 * 关闭 1→0.94 + 淡出 167ms（同 CubicBezier(0,0,0,1)，先播后真正
 * 关闭）；最小化向底部任务栏收缩（下移 + 缩放 0.8 + 淡出）250ms、
 * 任务栏还原反向（CubicBezier(0.55,0.55,0,1)）；最大化/还原几何
 * 过渡 250ms 同曲线。scale/alpha/translation 只在 graphicsLayer
 * （draw 阶段）读取，不重组内容；几何动画值只在 layout 阶段读取，
 * 与拖动几何互斥（拖动时 drag 几何优先，起手取消几何动画）。
 *
 * 拖动防抖：绝对位置计算（起始几何 + 累计位移，钳位不丢位移、
 * dp 舍入不累积）；松手先提交占比、等 winState 生效（eff 几何
 * 更新）后才清拖动几何，不回弹一帧。
 */
@Composable
private fun FloatingWindow(
    kind: WinId,
    title: String,
    icon: WinIconKind,
    subtitle: String? = null,
    winState: WinState,
    deskWidthDp: Float,
    deskHeightDp: Float,
    focused: Boolean,
    minimized: Boolean = false,
    // 被上层窗口完全遮挡时 false：内容停 tick/进度订阅
    visible: Boolean = true,
    // 被上层窗口压住（矩形相交）时 true：自录采样层
    // 供上层真 backdrop 模糊；没被压住不录省 GPU
    sampledByUpper: Boolean = false,
    enterKind: WinEnterKind?,
    exitKind: WinExitKind?,
    onEnterFinished: () -> Unit,
    onExitFinished: (WinExitKind) -> Unit,
    onFocus: () -> Unit,
    onChange: (WinState) -> Unit,
    onMinimize: () -> Unit,
    onToggleMaximize: () -> Unit,
    onClose: () -> Unit,
    content: @Composable () -> Unit,
) {
    val density = LocalDensity.current
    // 真 backdrop 自录层登记：z/可见性变化递增堆叠版本，
    // 上层窗口据此重采样；几何与录制状态在绘制阶段更新
    // （见下方 drawWithContent），不在组合阶段读动画几何。
    val selfLayer = rememberGraphicsLayer()
    SideEffect {
        val entry = WinBackdrop.windowLayers.getOrPut(kind) {
            WinBackdrop.WinLayerEntry(selfLayer)
        }
        var changed = false
        if (entry.layer !== selfLayer) {
            entry.layer = selfLayer
            entry.recorded = false
            changed = true
        }
        if (entry.z != winState.z) {
            entry.z = winState.z
            changed = true
        }
        if (entry.visible != !minimized) {
            entry.visible = !minimized
            changed = true
        }
        if (changed) WinBackdrop.stackVersion.value++
    }
    DisposableEffect(kind) {
        onDispose {
            // 只注销自己那份：同 kind 新窗口已登记时不误删
            if (WinBackdrop.windowLayers[kind]?.layer ===
                selfLayer
            ) {
                WinBackdrop.windowLayers.remove(kind)
                WinBackdrop.stackVersion.value++
            }
        }
    }
    val focusedState = rememberUpdatedState(focused)
    val minimizedState = rememberUpdatedState(minimized)
    val onEnterFinishedRef = rememberUpdatedState(onEnterFinished)
    val onToggleMaximizeRef = rememberUpdatedState(onToggleMaximize)
    val onExitFinishedRef = rememberUpdatedState(onExitFinished)
    val scope = rememberCoroutineScope()
    // 分屏窄宽时桌面可能小于最小窗口：coerceIn(min>max) 会直接抛
    // IllegalArgumentException 崩溃，最小尺寸先钳到桌面尺寸
    // per-kind 最小尺寸对齐 iOS WindowKind.minSize（关于/许可证
    // iOS 无对应窗，保留通用下限），再钳到桌面防 coerceIn 崩溃
    val (kindMinW, kindMinH) = when (kind) {
        WinId.TRANSPORT -> 320f to 104f
        WinId.PROJECT -> 300f to 160f
        WinId.ROLL -> 300f to 170f
        WinId.SCORE, WinId.MIXER -> 280f to 190f
        WinId.LIBRARY, WinId.SOUND -> 270f to 220f
        WinId.SETTINGS -> 340f to 300f
        WinId.WORKSHOP -> 300f to 360f
        WinId.ABOUT, WinId.LICENSE -> 220f to 96f
    }
    val minWDp = min(kindMinW, deskWidthDp)
    val minHDp = min(kindMinH, deskHeightDp)
    // 出屏钳制：整窗留在桌面内（旧版允许大半拖出屏外）
    fun clampX(x: Float, w: Float): Float =
        x.coerceIn(0f, max(0f, deskWidthDp - w))
    // 出屏钳制（26.4.0）：底边不许超桌面（旧版只钳标题栏
    // 位置，窗口下半截可拖出屏外）；高度超桌面时顶边贴 0
    fun clampY(y: Float, h: Float): Float {
        val hi = max(0f, deskHeightDp - h)
        return y.coerceIn(0f, hi)
    }
    val effW = if (winState.maximized) {
        deskWidthDp
    } else {
        (winState.w * deskWidthDp).coerceIn(minWDp, deskWidthDp)
    }
    val effH = if (winState.maximized) {
        deskHeightDp
    } else {
        (winState.h * deskHeightDp).coerceIn(minHDp, deskHeightDp)
    }
    val effX = if (winState.maximized) {
        0f
    } else {
        clampX(winState.x * deskWidthDp, effW)
    }
    val effY = if (winState.maximized) {
        0f
    } else {
        clampY(winState.y * deskHeightDp, effH)
    }
    // 显示几何（最大化/还原动画插值；非动画时与 eff 同步）。
    // 只在 layout 阶段读 .value，动画不触发重组。
    val dispX = remember { Animatable(effX) }
    val dispY = remember { Animatable(effY) }
    val dispW = remember { Animatable(effW) }
    val dispH = remember { Animatable(effH) }
    // 进入/退出动画值，只在 graphicsLayer（draw 阶段）读取。
    // 首次组合即按 enterKind 给初值，第一帧就是缩小/透明状态。
    val minimizeOffsetDp = (deskHeightDp * 0.22f).coerceIn(48f, 180f)
    // 减弱动态效果（v2.0.5）：窗口不缩放/不位移，只短淡入淡出
    // 设置关优雅动画（26.3.7）与减弱动态同效：只短淡入淡出
    val reduceMotion = rememberReduceMotion() ||
        !DesktopStore.config.elegantMotion
    val openSpec = if (reduceMotion) tween<Float>(120) else WinOpenSpec
    val closeSpec = if (reduceMotion) tween<Float>(120) else WinCloseSpec
    val minSpec = if (reduceMotion) tween<Float>(120) else WinMinimizeSpec
    val winScale = remember {
        Animatable(
            when {
                reduceMotion -> 1f
                enterKind == WinEnterKind.OPEN -> 0.82f
                enterKind == WinEnterKind.RESTORE -> 0.8f
                else -> 1f
            },
        )
    }
    val winAlpha = remember {
        Animatable(if (enterKind == null) 1f else 0f)
    }
    val winOffsetY = remember {
        Animatable(
            when {
                reduceMotion -> 0f
                enterKind == WinEnterKind.RESTORE -> minimizeOffsetDp
                enterKind == WinEnterKind.OPEN -> 26f
                else -> 0f
            },
        )
    }
    // 不以 winState 为 remember key：拖动开始置顶改 z 会换 winState，
    // key 变化清空拖动状态会让窗口跳回原位（key(id) 已保证身份）
    val drag = remember { WindowDragState() }
    // pointerInput 闭包可能捕获旧 eff/winState（重置布局后拖动跳回旧位），
    // 用 rememberUpdatedState 读最新值
    val effGeomRef = rememberUpdatedState(floatArrayOf(effX, effY, effW, effH))
    val winStateRef = rememberUpdatedState(winState)
    fun displayedGeom(): FloatArray =
        if (drag.active) {
            drag.latestGeom.copyOf()
        } else {
            floatArrayOf(dispX.value, dispY.value, dispW.value, dispH.value)
        }
    fun applyDragGeom(nx: Float, ny: Float, nw: Float, nh: Float) {
        drag.latestGeom[0] = nx
        drag.latestGeom[1] = ny
        drag.latestGeom[2] = nw
        drag.latestGeom[3] = nh
        drag.gx = nx
        drag.gy = ny
        drag.gw = nw
        drag.gh = nh
        if (!drag.active) drag.active = true
    }
    fun beginDrag() {
        // 起手取消最大化几何动画与未完成的吸附动画，
        // 从当前显示几何绝对拖动
        drag.snapJob?.cancel()
        drag.snapJob = null
        drag.geomJobs.forEach { it.cancel() }
        drag.geomJobs = emptyList()
        val start = displayedGeom()
        start.copyInto(drag.startGeom)
        start.copyInto(drag.latestGeom)
        drag.cumXPx = 0f
        drag.cumYPx = 0f
        drag.pendingCommit = false
        onFocus()
    }
    fun commitDrag(snapMove: Boolean = false) {
        if (!drag.active) return
        fun doCommit() {
            val g = drag.latestGeom
            effGeomRef.value.copyInto(drag.preCommitEff)
            // 先提交占比、保留拖动几何，等 eff 生效后在几何 effect 里清，
            // 避免先清后提交的一帧回弹到旧位置
            drag.pendingCommit = true
            onChange(
                winStateRef.value.copy(
                    x = g[0] / deskWidthDp,
                    y = g[1] / deskHeightDp,
                    w = g[2] / deskWidthDp,
                    h = g[3] / deskHeightDp,
                ),
            )
        }
        if (!snapMove) {
            doCommit()
            return
        }
        // 边缘吸附：松手时贴近桌面边缘 ≤16dp 对齐（只对齐不最大化，
        // 防误触）；吸附动画走拖动几何逐帧插值（layout 阶段读取），
        // 尺寸不变、内容不拉伸，动画结束才提交占比与显示位置同步。
        val g = drag.latestGeom
        var tx = g[0]
        var ty = g[1]
        if (abs(tx) <= 16f) tx = 0f
        if (abs(tx + g[2] - deskWidthDp) <= 16f) tx = deskWidthDp - g[2]
        if (abs(ty) <= 16f) ty = 0f
        if (abs(ty + g[3] - deskHeightDp) <= 16f) ty = deskHeightDp - g[3]
        tx = clampX(tx, g[2])
        ty = clampY(ty, g[3])
        if (tx == g[0] && ty == g[1]) {
            doCommit()
            return
        }
        if (reduceMotion) {
            applyDragGeom(tx, ty, g[2], g[3])
            doCommit()
            return
        }
        val fromX = g[0]
        val fromY = g[1]
        val snapW = g[2]
        val snapH = g[3]
        drag.snapJob = scope.launch {
            Animatable(0f).animateTo(1f, tween(160)) {
                applyDragGeom(
                    fromX + (tx - fromX) * value,
                    fromY + (ty - fromY) * value,
                    snapW,
                    snapH,
                )
            }
            doCommit()
        }
    }
    fun cancelDrag() {
        drag.pendingCommit = false
        drag.active = false
        // 起手取消过几何动画时 disp 可能停在中间值，取消拖动后
        // 立即同步回 eff，不留半截尺寸
        scope.launch {
            val eff = effGeomRef.value
            dispX.snapTo(eff[0])
            dispY.snapTo(eff[1])
            dispW.snapTo(eff[2])
            dispH.snapTo(eff[3])
        }
    }
    // 几何同步/最大化动画：只在 maximized 翻转时动画过渡，其余
    // eff 变化（拖动提交/旋转/重置布局）直接 snap，不被拖动误触发。
    // 不用 animateFloatAsState：spec 随状态切换会让动画中途 snap，
    // 且拖动提交改 target 会在拖动几何下偷偷动画。
    LaunchedEffect(effX, effY, effW, effH, winState.maximized) {
        var wasPendingCommit = false
        if (drag.pendingCommit) {
            val g = drag.latestGeom
            val pre = drag.preCommitEff
            val effChanged = effX != pre[0] || effY != pre[1] ||
                effW != pre[2] || effH != pre[3]
            val effMatches = kotlin.math.abs(effX - g[0]) <= 1f &&
                kotlin.math.abs(effY - g[1]) <= 1f &&
                kotlin.math.abs(effW - g[2]) <= 1f &&
                kotlin.math.abs(effH - g[3]) <= 1f
            if (effChanged || effMatches) {
                wasPendingCommit = true
                drag.pendingCommit = false
                drag.active = false
            }
        }
        val prevMaximized = drag.prevMaximized
        drag.prevMaximized = winState.maximized
        if (prevMaximized != null &&
            prevMaximized != winState.maximized &&
            !drag.active
        ) {
            if (wasPendingCommit) {
                // 刚提交的拖动位置是动画起点，不从旧 eff 跳
                dispX.snapTo(drag.latestGeom[0])
                dispY.snapTo(drag.latestGeom[1])
                dispW.snapTo(drag.latestGeom[2])
                dispH.snapTo(drag.latestGeom[3])
            }
            drag.geomJobs = listOf(
                launch { dispX.animateTo(effX, WinMaximizeSpec) },
                launch { dispY.animateTo(effY, WinMaximizeSpec) },
                launch { dispW.animateTo(effW, WinMaximizeSpec) },
                launch { dispH.animateTo(effH, WinMaximizeSpec) },
            )
            drag.geomJobs.forEach { it.join() }
        } else if (!drag.active) {
            dispX.snapTo(effX)
            dispY.snapTo(effY)
            dispW.snapTo(effW)
            dispH.snapTo(effH)
        }
    }
    // 提交后 eff 若始终不变（占比钳位后与旧值相同等），兜底清拖动
    // 几何到 eff，避免拖动几何永久覆盖外部布局变化
    LaunchedEffect(drag.pendingCommit) {
        if (drag.pendingCommit) {
            delay(150)
            if (drag.pendingCommit) {
                drag.pendingCommit = false
                drag.active = false
                val eff = effGeomRef.value
                dispX.snapTo(eff[0])
                dispY.snapTo(eff[1])
                dispW.snapTo(eff[2])
                dispH.snapTo(eff[3])
            }
        }
    }
    // 进入/退出动画：exit 优先；中途取消退出（exitKind 变 null 且
    // enterKind 出现）时 animateTo 被取消、finish 不回调，反向播回。
    LaunchedEffect(enterKind, exitKind, minimized) {
        when (exitKind) {
            WinExitKind.CLOSE -> {
                val jobs = listOf(
                    launch { winScale.animateTo(if (reduceMotion) 1f else 0.9f, closeSpec) },
                    launch { winOffsetY.animateTo(if (reduceMotion) 0f else 18f, closeSpec) },
                )
                winAlpha.animateTo(0f, closeSpec)
                jobs.forEach { it.join() }
                onExitFinishedRef.value(WinExitKind.CLOSE)
            }
            WinExitKind.MINIMIZE -> {
                val jobs = listOf(
                    launch { winScale.animateTo(if (reduceMotion) 1f else 0.8f, minSpec) },
                    launch {
                        winOffsetY.animateTo(
                            if (reduceMotion) 0f else minimizeOffsetDp,
                            minSpec,
                        )
                    },
                )
                winAlpha.animateTo(0f, minSpec)
                jobs.forEach { it.join() }
                onExitFinishedRef.value(WinExitKind.MINIMIZE)
            }
            null -> when (enterKind) {
                WinEnterKind.OPEN -> {
                    // 26.3.1 打开：缩放+上浮+弹性过冲（spring 低阻尼）
                    val springSpec = if (reduceMotion) openSpec else
                        spring<Float>(dampingRatio = 0.62f, stiffness = 320f)
                    val jobs = listOf(
                        launch { winScale.animateTo(1f, springSpec) },
                        launch { winOffsetY.animateTo(0f, springSpec) },
                    )
                    winAlpha.animateTo(1f, openSpec)
                    jobs.forEach { it.join() }
                    onEnterFinishedRef.value()
                }
                WinEnterKind.RESTORE -> {
                    val jobs = listOf(
                        launch { winScale.animateTo(1f, minSpec) },
                        launch {
                            winOffsetY.animateTo(0f, minSpec)
                        },
                    )
                    winAlpha.animateTo(1f, minSpec)
                    jobs.forEach { it.join() }
                    onEnterFinishedRef.value()
                }
                null -> {
                    // 无进入/退出动画：可见窗口回满格防卡中间态；
                    // 最小化窗口停在最小化姿态（alpha0/缩放0.8/
                    // 下移），还原时 RESTORE 从这里反向播回，
                    // 而不是先 snap 满格再瞬间出现
                    if (minimized) {
                        winAlpha.snapTo(0f)
                        winScale.snapTo(if (reduceMotion) 1f else 0.8f)
                        winOffsetY.snapTo(
                            if (reduceMotion) 0f else minimizeOffsetDp,
                        )
                    } else {
                        winAlpha.snapTo(1f)
                        winScale.snapTo(1f)
                        winOffsetY.snapTo(0f)
                    }
                }
            }
        }
    }
    val shape = if (winState.maximized) {
        RoundedCornerShape(0.dp)
    } else {
        WinRadius.Window
    }
    // 拖动/缩放高亮只读 active 布尔：起手/松手各重组一次，不逐帧
    val dragActive = drag.active
    // 阴影过渡（26.4.0）：聚焦/拖动切换时阴影平滑涨落，
    // 不再 4/16/22dp 瞬时跳变
    val shadowDp by animateDpAsState(
        when {
            minimized -> 0.dp
            dragActive -> 22.dp
            focused -> 16.dp
            else -> 4.dp
        },
        tween(220),
        label = "winShadow",
    )
    // 最小化/还原绕底边中心收缩（向任务栏），打开/关闭绕中心
    val originY = if (
        exitKind == WinExitKind.MINIMIZE ||
        enterKind == WinEnterKind.RESTORE
    ) {
        1f
    } else {
        0.5f
    }
    val densityPx = density.density
    Box(
        Modifier
            // 几何在 layout 阶段读取：拖动/几何动画只 relayout 本
            // 窗口，不重组内容；移动时尺寸不变，内容不重新测量，
            // graphicsLayer 缓存绘制、只改图层位置
            .layout { measurable, _ ->
                val useDrag = drag.active
                val gx = if (useDrag) drag.gx else dispX.value
                val gy = if (useDrag) drag.gy else dispY.value
                val gw = if (useDrag) drag.gw else dispW.value
                val gh = if (useDrag) drag.gh else dispH.value
                val wPx = gw.dp.roundToPx().coerceAtLeast(1)
                val hPx = gh.dp.roundToPx().coerceAtLeast(1)
                val placeable = measurable.measure(
                    Constraints.fixed(wPx, hPx)
                )
                layout(wPx, hPx) {
                    placeable.place(gx.dp.roundToPx(), gy.dp.roundToPx())
                }
            }
            .graphicsLayer {
                scaleX = winScale.value
                scaleY = winScale.value
                // 非聚焦靠下方压暗层变暗，不再整体降 alpha：
                // 0.93 透明会让更下层文字锐利透出叠字
                alpha = if (minimized) 0f else winAlpha.value
                // 最小化整窗移出屏外：保组合状态（滚动/输入
                // 不丢），但命中测试随图层变换走，下层窗口
                // 不再被 alpha=0 的死区吞触摸（旧版整块吞）
                translationX = if (minimized) -100000f else 0f
                translationY = winOffsetY.value * densityPx
                transformOrigin = TransformOrigin(0.5f, originY)
            }
            .shadow(
                elevation = shadowDp,
                shape = shape,
                clip = false,
                ambientColor = Color.Black.copy(alpha = 0.35f),
                spotColor = Color.Black.copy(alpha = 0.35f),
            )
            .then(
                // 最小化不录模糊（看不见还费 GPU）
                if (minimized) {
                    Modifier
                } else {
                    Modifier.winBackdropBlur(
                        offsetXDp = { displayedGeom()[0] },
                        offsetYDp = { displayedGeom()[1] },
                        cornerDp = if (winState.maximized) {
                            0f
                        } else {
                            WinRadius.WindowDp
                        },
                        focused = focused,
                        dragging = { drag.active },
                        belowZ = winState.z,
                        selfId = kind,
                    )
                },
            )
            // 真 backdrop 自录：录玻璃底+边框+内容+压暗+
            // 液态玻璃边缘（不含自身模糊层/阴影，上层采样
            // 时与桌面及更下层合成后整体模糊）。仅被上层
            // 压住时录，至多约 150ms 一次，几何/焦点变化
            // 立即录；未到录制时机直接画活内容，视觉一致。
            .drawWithContent {
                if (!sampledByUpper || minimized) {
                    drawContent()
                    return@drawWithContent
                }
                val entry = WinBackdrop.windowLayers[kind]
                val geom = displayedGeom()
                val nowMs = System.currentTimeMillis()
                val geomChanged = entry == null || !entry.recorded ||
                    abs(entry.xDp - geom[0]) > 0.5f ||
                    abs(entry.yDp - geom[1]) > 0.5f ||
                    abs(entry.wDp - geom[2]) > 0.5f ||
                    abs(entry.hDp - geom[3]) > 0.5f
                val due = entry != null &&
                    android.os.Build.VERSION.SDK_INT >= 31 &&
                    DesktopStore.config.blurPercent > 0f &&
                    (geomChanged || entry.focused != focused ||
                        nowMs - entry.lastRecordMs >= 150L)
                if (due && entry != null) {
                    entry.layer.record(
                        density = this,
                        layoutDirection = layoutDirection,
                        size = IntSize(
                            size.width.roundToInt().coerceAtLeast(1),
                            size.height.roundToInt().coerceAtLeast(1),
                        ),
                    ) {
                        this@drawWithContent.drawContent()
                    }
                    entry.xDp = geom[0]
                    entry.yDp = geom[1]
                    entry.wDp = geom[2]
                    entry.hDp = geom[3]
                    entry.focused = focused
                    entry.recorded = true
                    entry.lastRecordMs = nowMs
                    WinBackdrop.stackVersion.value++
                    drawLayer(entry.layer)
                } else {
                    drawContent()
                }
            }
            .background(Win.WindowGlass, shape)
            .border(
                width = when {
                    dragActive -> 2.dp
                    focused -> 1.5.dp
                    else -> 1.dp
                },
                color = if (dragActive || focused) Win.ButtonBorder else Win.Border,
                shape = shape,
            )
            .clip(shape)
            .drawWithContent {
                drawContent()
                if (!focused) {
                    // 非焦点压暗（深色压黑/浅色洗白）：只压
                    // 内容不降 alpha，下层文字不透出
                    drawRect(
                        if (Win.isDark) {
                            Color.Black.copy(alpha = 0.30f)
                        } else {
                            Color.White.copy(alpha = 0.34f)
                        },
                    )
                }
                // 液态玻璃边缘（静态绘制零动画开销）：内侧
                // 一圈宽描边渐变模拟边缘折射——左上受光亮、
                // 右下沉暗，中间透空不压内容可读性；再叠
                // 顶部高光发丝，渐变向下迅速衰减。聚焦强、
                // 非聚焦弱，与压暗层同序（边缘在压暗之上
                // 仍保留轮廓）。最大化时圆角为 0 同样适用。
                val cornerPx = if (winState.maximized) {
                    0f
                } else {
                    WinRadius.WindowDp * densityPx
                }
                val edgeAlpha = if (focused) 1f else 0.55f
                val refractW = 7f * densityPx
                drawRoundRect(
                    brush = Brush.linearGradient(
                        colors = listOf(
                            Color.White.copy(
                                alpha = (if (Win.isDark) {
                                    0.20f
                                } else {
                                    0.55f
                                }) * edgeAlpha,
                            ),
                            Color.White.copy(alpha = 0.02f),
                            Color.Transparent,
                            (if (Win.isDark) {
                                Color.Black
                            } else {
                                Color(0xFF8A93A6)
                            }).copy(alpha = 0.14f * edgeAlpha),
                        ),
                        start = Offset.Zero,
                        end = Offset(size.width, size.height),
                    ),
                    topLeft = Offset(refractW / 2f, refractW / 2f),
                    size = Size(
                        (size.width - refractW).coerceAtLeast(0f),
                        (size.height - refractW).coerceAtLeast(0f),
                    ),
                    cornerRadius = CornerRadius(
                        (cornerPx - refractW / 2f).coerceAtLeast(0f),
                        (cornerPx - refractW / 2f).coerceAtLeast(0f),
                    ),
                    style = Stroke(width = refractW),
                )
                val hairW = 1.2f * densityPx
                drawRoundRect(
                    brush = Brush.verticalGradient(
                        colors = listOf(
                            Color.White.copy(
                                alpha = (if (Win.isDark) {
                                    0.55f
                                } else {
                                    0.95f
                                }) * edgeAlpha,
                            ),
                            Color.White.copy(alpha = 0.10f * edgeAlpha),
                            Color.Transparent,
                        ),
                        startY = 0f,
                        endY = size.height * 0.22f,
                    ),
                    topLeft = Offset(hairW / 2f, hairW / 2f),
                    size = Size(
                        (size.width - hairW).coerceAtLeast(0f),
                        (size.height - hairW).coerceAtLeast(0f),
                    ),
                    cornerRadius = CornerRadius(
                        (cornerPx - hairW / 2f).coerceAtLeast(0f),
                        (cornerPx - hairW / 2f).coerceAtLeast(0f),
                    ),
                    style = Stroke(width = hairW),
                )
            }
            .then(
                // 最小化窗口退出无障碍语义树，读屏不再读到
                if (minimized) {
                    Modifier.clearAndSetSemantics { }
                } else {
                    Modifier
                },
            )
            .pointerInput(Unit) {
                // 观察按下置顶，不消费事件，内部滚动/seek 不受影响
                awaitPointerEventScope {
                    while (true) {
                        val event = awaitPointerEvent(PointerEventPass.Initial)
                        if (event.changes.any { it.pressed } &&
                            !focusedState.value &&
                            !minimizedState.value
                        ) {
                            onFocus()
                        }
                    }
                }
            },
    ) {
        Column(Modifier.fillMaxSize()) {
            // 标题栏：微渐变 + 图标徽章 + 标题/副标题，拖动移动
            // （最大化时不可拖）
            Row(
                Modifier.fillMaxWidth().heightIn(min = 42.dp)
                    .background(winTitleBarBrush(focused))
                    .pointerInput(
                        winState.maximized,
                        deskWidthDp,
                        deskHeightDp,
                        density.density,
                    ) {
                        if (winState.maximized) return@pointerInput
                        detectDragGestures(
                            onDragStart = { beginDrag() },
                            onDragEnd = { commitDrag(snapMove = true) },
                            onDragCancel = { cancelDrag() },
                        ) { change, dragAmount ->
                            change.consume()
                            // 绝对位置：起始几何 + 累计位移。增量累加
                            // 钳位值会丢掉越界位移（贴边后回拖先粘住
                            // 再跳），逐帧 dp 舍入也会累积漂移。
                            drag.cumXPx += dragAmount.x
                            drag.cumYPx += dragAmount.y
                            val start = drag.startGeom
                            applyDragGeom(
                                clampX(
                                    start[0] +
                                        drag.cumXPx / density.density,
                                    start[2],
                                ),
                                clampY(
                                    start[1] +
                                        drag.cumYPx / density.density,
                                    start[3],
                                ),
                                start[2],
                                start[3],
                            )
                        }
                    }
                    .pointerInput(Unit) {
                        // 双击标题栏最大化/还原：与拖动共存（独立手势
                        // 检测器并行），三键子控件消费事件不误触
                        detectTapGestures(
                            onDoubleTap = { onToggleMaximizeRef.value() },
                        )
                    }
                    .padding(start = 12.dp, end = 12.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                // Mac 样式（26.3.1）：红黄绿圆点 19dp 在左上
                // （红关/黄最小化/绿最大化），标题居中，右侧等宽
                // 占位平衡；非聚焦圆点变灰（Mac 行为）。
                TrafficDot(Color(0xFFFF5F57), "关闭", focused, onClose)
                TrafficDot(Color(0xFFFEBB2E), "最小化", focused, onMinimize)
                TrafficDot(
                    Color(0xFF28C840),
                    if (winState.maximized) "还原" else "最大化",
                    focused, onToggleMaximize,
                )
                Column(
                    Modifier.weight(1f),
                    horizontalAlignment = Alignment.CenterHorizontally,
                ) {
                    Text(
                        title,
                        fontSize = 13.sp,
                        fontWeight = FontWeight.Bold,
                        color = if (focused) Win.TextMain else Win.TextDim,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                    if (!subtitle.isNullOrBlank()) {
                        Text(
                            subtitle,
                            fontSize = 10.sp,
                            color = Win.TextDim,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                    }
                }
                // 与左侧三圆点等宽占位标题居中；窄窗占位可收缩
                // 让标题优先（旧版固定占位把长标题挤成省略号）
                Spacer(
                    Modifier.widthIn(max = 19.dp * 3 + 8.dp * 2)
                        .weight(0.35f, fill = false),
                )
            }
            Box(Modifier.weight(1f).fillMaxWidth()) {
                // 最小化保组合但停订阅；遮挡同理（G 性能）
                CompositionLocalProvider(
                    LocalWinVisible provides (visible && !minimized),
                ) {
                    content()
                }
            }
        }
        // 八方向缩放手柄（边缘 24dp、角 32dp），最大化时禁用；
        // 上边避开标题三键区、右上角下移至标题栏下方、
        // 左右边内缩避开角与标题栏，热区够大又不盖按钮
        if (!winState.maximized) {
            val edges = remember {
                listOf(
                    // left, top, right, bottom 权重
                    floatArrayOf(1f, 0f, 0f, 0f),
                    floatArrayOf(0f, 0f, 1f, 0f),
                    floatArrayOf(0f, 1f, 0f, 0f),
                    floatArrayOf(0f, 0f, 0f, 1f),
                    floatArrayOf(1f, 1f, 0f, 0f),
                    floatArrayOf(0f, 1f, 1f, 0f),
                    floatArrayOf(1f, 0f, 0f, 1f),
                    floatArrayOf(0f, 0f, 1f, 1f),
                )
            }
            for ((edgeIndex, edge) in edges.withIndex()) {
                val isCorner = (edge[0] + edge[2] > 0) &&
                    (edge[1] + edge[3] > 0)
                Box(
                    Modifier
                        .align(
                            when {
                                edge[0] > 0 && edge[1] > 0 ->
                                    Alignment.TopStart
                                edge[2] > 0 && edge[1] > 0 ->
                                    Alignment.TopEnd
                                edge[0] > 0 && edge[3] > 0 ->
                                    Alignment.BottomStart
                                edge[2] > 0 && edge[3] > 0 ->
                                    Alignment.BottomEnd
                                edge[0] > 0 -> Alignment.CenterStart
                                edge[2] > 0 -> Alignment.CenterEnd
                                edge[1] > 0 -> Alignment.TopStart
                                else -> Alignment.BottomStart
                            },
                        )
                        .then(
                            when {
                                // 26.3.7：上角都下移标题栏下方，
                                // 标题栏只拖动不 resize（真机误触发）
                                // 热区收窄（26.4.0）：角 36->28、
                                // 边 24->14、底 24->14，减少盖
                                // 内容（滚动条/边缘按钮）；点按
                                // 本就穿透到内容，只有拖动才抢
                                edge[1] > 0 && isCorner ->
                                    Modifier.padding(top = 42.dp)
                                        .size(28.dp)
                                isCorner -> Modifier.size(28.dp)
                                edge[0] > 0 || edge[2] > 0 ->
                                    Modifier.padding(
                                        top = 42.dp, bottom = 28.dp,
                                    ).width(14.dp).fillMaxHeight()
                                edge[1] > 0 ->
                                    // 上边只留顶部 8dp 窄条，标题栏
                                    // 主体只拖动不 resize（26.3.7）
                                    Modifier.padding(
                                        start = 112.dp, end = 28.dp,
                                    ).fillMaxWidth().height(8.dp)
                                else ->
                                    Modifier.padding(horizontal = 28.dp)
                                        .fillMaxWidth().height(14.dp)
                            },
                        )
                        .pointerInput(
                            edgeIndex,
                            deskWidthDp,
                            deskHeightDp,
                            density.density,
                        ) {
                            detectDragGestures(
                                onDragStart = { beginDrag() },
                                onDragEnd = { commitDrag() },
                                onDragCancel = { cancelDrag() },
                            ) { change, dragAmount ->
                                change.consume()
                                // 绝对缩放：起始几何 + 累计位移，左/上
                                // 边以起始右/下边为锚，撞最小尺寸或
                                // 桌面边界不漂移、回拖 1:1 跟手。
                                // 内容随尺寸 live relayout（Win11 同），
                                // 但只 relayout 本窗口、不重组内容。
                                drag.cumXPx += dragAmount.x
                                drag.cumYPx += dragAmount.y
                                val dxDp = drag.cumXPx / density.density
                                val dyDp = drag.cumYPx / density.density
                                val start = drag.startGeom
                                var nx = start[0]
                                var ny = start[1]
                                var nw = start[2]
                                var nh = start[3]
                                if (edge[2] > 0) {
                                    // 右边不许拖出桌面（旧版宽可达
                                    // 整个桌面宽、x>0 时大半出屏）
                                    nw = (start[2] + dxDp).coerceIn(
                                        minWDp,
                                        max(minWDp, deskWidthDp - start[0]),
                                    )
                                }
                                if (edge[3] > 0) {
                                    nh = (start[3] + dyDp).coerceIn(
                                        minHDp,
                                        max(minHDp, deskHeightDp - start[1]),
                                    )
                                }
                                if (edge[0] > 0) {
                                    val right = start[0] + start[2]
                                    // 左缩宽度不许超过右锚边，
                                    // 否则 nx<0 出屏
                                    nw = (start[2] - dxDp)
                                        .coerceIn(minWDp,
                                            max(minWDp, right))
                                    nx = right - nw
                                    val clampedX = clampX(nx, nw)
                                    if (clampedX != nx) {
                                        nx = clampedX
                                        nw = (right - nx)
                                            .coerceIn(minWDp, deskWidthDp)
                                        nx = right - nw
                                    }
                                }
                                if (edge[1] > 0) {
                                    val bottom = start[1] + start[3]
                                    // 上缩高度不许超过下锚边，
                                    // 否则 ny<0 出屏
                                    nh = (start[3] - dyDp)
                                        .coerceIn(minHDp,
                                            max(minHDp, bottom))
                                    ny = bottom - nh
                                    if (ny < 0f) {
                                        ny = 0f
                                        nh = bottom
                                            .coerceIn(minHDp, deskHeightDp)
                                        ny = bottom - nh
                                    }
                                }
                                nx = clampX(nx, nw)
                                ny = clampY(ny, nh)
                                applyDragGeom(nx, ny, nw, nh)
                            }
                        },
                )
            }
        }
        // 右下角斜纹 resize 把手（26.3.1，Mac 式提示可拖）
        if (!winState.maximized) {
            Canvas(
                Modifier.align(Alignment.BottomEnd)
                    .padding(end = 5.dp, bottom = 5.dp).size(18.dp),
            ) {
                val c = Win.TextDim.copy(alpha = 0.55f)
                for (i in 0..2) {
                    val o = i * size.width / 3f
                    drawLine(
                        c,
                        androidx.compose.ui.geometry.Offset(o, size.height),
                        androidx.compose.ui.geometry.Offset(size.width, o),
                        strokeWidth = 1.6f,
                        cap = androidx.compose.ui.graphics.StrokeCap.Round,
                    )
                }
            }
        }
        // 拖动/缩放/吸附时尺寸徽标（宽×高 dp），与几何同步
        if (dragActive) {
            WindowSizeBadge(drag)
        }
        // 退出动画期间吞掉全部触摸（Win11 关闭/最小化中窗口不响应），
        // 防止动画中点到内容或重复点标题栏按钮。最小化完成
        // 后整窗已移出屏外，不再需要吞触摸层挡下层窗口。
        if (exitKind != null) {
            Box(
                Modifier.fillMaxSize()
                    .pointerInput(exitKind) {
                        awaitPointerEventScope {
                            while (true) {
                                val event = awaitPointerEvent(
                                    PointerEventPass.Initial,
                                )
                                event.changes.forEach { it.consume() }
                            }
                        }
                    },
            )
        }
    }
}

/** 尺寸徽标：独立叶子读拖动几何，只重组徽标本身不牵连窗口内容。 */
@Composable
private fun WindowSizeBadge(drag: WindowDragState) {
    Box(
        Modifier.fillMaxSize().padding(top = 48.dp),
        contentAlignment = Alignment.TopCenter,
    ) {
        Row(
            Modifier.clip(WinRadius.Capsule)
                .background(Win.PanelHigh)
                .border(1.dp, Win.Border, WinRadius.Capsule)
                .padding(horizontal = 10.dp, vertical = 4.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Box(
                Modifier.size(6.dp).background(Win.TextDim, CircleShape),
            )
            Text(
                "${drag.gw.roundToInt()} × ${drag.gh.roundToInt()} dp",
                color = Win.TextMain,
                fontSize = 11.sp,
                fontWeight = FontWeight.Bold,
                fontFamily = FontFamily.Monospace,
                maxLines = 1,
            )
        }
    }
}

/** Mac 红黄绿圆点（26.3.1）：直径 19dp、热区 27x36、按压缩放；
 *  非聚焦变灰。符号只在按压/悬停感知的无障碍描述里，不画字形。 */
@Composable
private fun TrafficDot(
    color: Color,
    description: String,
    focused: Boolean,
    onClick: () -> Unit,
) {
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val scale by animateFloatAsState(
        if (pressed) 0.85f else 1f,
        spring(dampingRatio = 0.55f, stiffness = 500f),
        label = "trafficDot",
    )
    Box(
        Modifier.size(width = 27.dp, height = 36.dp)
            .clickable(
                interactionSource = interaction,
                indication = null,
                onClick = onClick,
            )
            .semantics { contentDescription = description },
        contentAlignment = Alignment.Center,
    ) {
        Box(
            Modifier.size(19.dp)
                .graphicsLayer { scaleX = scale; scaleY = scale }
                .background(
                    if (focused) color else Win.TextDisabled.copy(alpha = 0.45f),
                    CircleShape,
                )
                .border(
                    1.dp,
                    Color.Black.copy(alpha = 0.18f),
                    CircleShape,
                ),
        )
    }
}

@Composable
private fun CaptionButton(
    label: String,
    description: String,
    onClick: () -> Unit,
    closeStyle: Boolean = false,
) {
    // 与顶栏/文件选择器共用同一套窗口按钮（30x24 圆角矩形、热区 44x36）
    TitleBarButton(
        label = label,
        description = description,
        closeStyle = closeStyle,
        onClick = onClick,
    )
}

/**
 * Win10 样式开始菜单：底部弹出，左侧窄图标栏 + 中间窗口列表
 * （矢量图标+名称）+ 右侧磁贴（导入 MIDI 大磁贴、收藏/最近/
 * 重置布局/关于）。黑白灰面板，白色只给主操作。
 */
@Composable
private fun WinStartMenu(
    expanded: Boolean,
    windows: Map<WinId, WinState>,
    focusedWin: WinId,
    onDismiss: () -> Unit,
    onOpenWindow: (WinId) -> Unit,
    onImportMidi: () -> Unit,
    onResetLayout: () -> Unit,
    onExportHistory: () -> Unit,
) {
    if (!expanded) return
    // 展开动画：自左下（开始按钮方向）缩放淡入，行/磁贴随后交错
    val menuReduceMotion = rememberReduceMotion()
    val menuEnter = remember {
        Animatable(if (menuReduceMotion) 1f else 0f)
    }
    LaunchedEffect(Unit) {
        if (menuEnter.value < 1f) menuEnter.animateTo(1f, tween(220))
    }
    val density = LocalDensity.current
    val config = LocalConfiguration.current
    // 自由窗/分屏极小尺寸下钳下限 0，负宽高测量期会崩
    val menuWidth = (config.screenWidthDp - 12)
        .coerceIn(0, 580).dp
    val menuHeight = (config.screenHeightDp - 96)
        .coerceIn(0, 540).dp
    fun act(action: () -> Unit) {
        onDismiss()
        action()
    }
    Popup(
        alignment = Alignment.BottomStart,
        offset = IntOffset(0, with(density) { (-54).dp.roundToPx() }),
        onDismissRequest = onDismiss,
        properties = PopupProperties(focusable = true),
    ) {
        Surface(
            color = Win.WindowGlass,
            contentColor = Win.TextMain,
            // 四角圆角 26（26.4.0 悬浮式，不再贴底直角）
            shape = WinRadius.Card,
            shadowElevation = 18.dp,
            modifier = Modifier.width(menuWidth).height(menuHeight)
                // graphicsLayer 必须在模糊之前（26.4.0 修错位）：
                // 旧版模糊在外层不跟动画变换，面板动、模糊影
                // 子停在终点，展开动画全程错位
                .graphicsLayer {
                    alpha = menuEnter.value
                    translationY = (1f - menuEnter.value) * 36f
                    scaleX = 0.98f + 0.02f * menuEnter.value
                    scaleY = 0.98f + 0.02f * menuEnter.value
                    transformOrigin = TransformOrigin(0f, 1f)
                }
                .winBackdropBlur(
                    // 采样偏移 = 菜单在桌面层坐标系的位置：
                    // 菜单左缘≈悬浮任务栏内边距 20dp，顶缘=
                    // 屏高-任务栏占用72-菜单高，再扣桌面区
                    // 顶部偏移（旧版没扣，采样整体下移约
                    // 菜单栏+工具栏高度）
                    offsetXDp = {
                        (20f - WinBackdrop.desktopLeftDp)
                            .coerceAtLeast(0f)
                    },
                    offsetYDp = {
                        (config.screenHeightDp - 72 -
                            menuHeight.value -
                            WinBackdrop.desktopTopDp)
                            .coerceAtLeast(0f)
                    },
                    cornerDp = WinRadius.CardDp,
                )
                .border(1.dp, Win.GlassHighlight, WinRadius.Card),
        ) {
            Row(Modifier.fillMaxSize()) {
                // 左侧窄图标栏
                Column(
                    Modifier.width(52.dp).fillMaxHeight()
                        .background(Win.CardFill)
                        .padding(vertical = 10.dp),
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    StartRailButton(WinIconKind.START, "开始", selected = true) {
                        onDismiss()
                    }
                    // 左栏只留开始/关于：曲库/设置在中间窗口
                    // 列表已有，旧版两处重复入口（同 iOS）
                    Spacer(Modifier.weight(1f))
                    if (!DesktopStore.isHidden(WinId.ABOUT)) {
                        StartRailButton(WinIconKind.INFO, "关于") {
                            act { onOpenWindow(WinId.ABOUT) }
                        }
                    }
                }
                // 中间窗口列表
                Column(
                    Modifier.weight(1.05f).fillMaxHeight()
                        .padding(start = 14.dp, end = 8.dp, top = 14.dp, bottom = 10.dp),
                ) {
                    ModuleHeader("01", "窗口", Modifier.fillMaxWidth())
                    Spacer(Modifier.height(8.dp))
                    Column(
                        Modifier.weight(1f).verticalScroll(rememberScrollState()),
                        verticalArrangement = Arrangement.spacedBy(4.dp),
                    ) {
                        for ((rowIndex, id) in listOf(
                            WinId.TRANSPORT, WinId.PROJECT, WinId.ROLL,
                            WinId.MIXER, WinId.SCORE, WinId.LIBRARY,
                            WinId.SOUND, WinId.SETTINGS, WinId.WORKSHOP,
                        ).filter { !DesktopStore.isHidden(it) }
                            .withIndex()) {
                            val st = windows[id]
                            val isOpen = st?.open == true && !st.minimized
                            ModuleEnter(
                                rowIndex,
                                Modifier.fillMaxWidth(),
                                baseDelayMs = 60L,
                                stepMs = 30L,
                            ) {
                            Row(
                                Modifier.fillMaxWidth().height(44.dp)
                                    .clip(WinRadius.Inner)
                                    .background(
                                        if (focusedWin == id && isOpen) {
                                            Win.SelectedSoft
                                        } else {
                                            Win.CardFill
                                        },
                                    )
                                    .clickable { act { onOpenWindow(id) } }
                                    .padding(horizontal = 12.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(10.dp),
                            ) {
                                WinVectorIcon(
                                    winIcon(id),
                                    tint = if (isOpen) Win.TextMain else Win.TextDim,
                                    modifier = Modifier.size(20.dp),
                                )
                                Text(
                                    id.title,
                                    color = Win.TextMain,
                                    fontSize = 14.sp,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                    modifier = Modifier.weight(1f),
                                )
                                if (isOpen) {
                                    // 真状态点：已打开保留绿
                                    Box(
                                        Modifier.size(6.dp)
                                            .background(Win.Green, CircleShape),
                                    )
                                }
                            }
                            }
                        }
                    }
                }
                // 右侧磁贴
                Column(
                    Modifier.weight(1f).fillMaxHeight()
                        .padding(start = 8.dp, end = 14.dp, top = 14.dp, bottom = 10.dp),
                ) {
                    ModuleHeader("02", "常用", Modifier.fillMaxWidth())
                    Spacer(Modifier.height(8.dp))
                    // 导入 MIDI 大磁贴
                    ModuleEnter(
                        0,
                        Modifier.fillMaxWidth(),
                        baseDelayMs = 60L,
                        stepMs = 30L,
                    ) {
                    Box(
                        Modifier.fillMaxWidth().height(92.dp)
                            .clip(WinRadius.Inner)
                            .background(Win.Accent)
                            .clickable { act { onImportMidi() } },
                        contentAlignment = Alignment.Center,
                    ) {
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(10.dp),
                        ) {
                            WinVectorIcon(
                                WinIconKind.IMPORT,
                                tint = Win.OnAccent,
                                modifier = Modifier.size(26.dp),
                            )
                            Text(
                                "导入 MIDI",
                                color = Win.OnAccent,
                                fontSize = 18.sp,
                                fontWeight = FontWeight.Bold,
                            )
                        }
                    }
                    }
                    Spacer(Modifier.height(8.dp))
                    val tiles = listOf(
                        Triple(WinIconKind.STAR, "收藏") { libraryFavoritesOnlyState.value = true; onOpenWindow(WinId.LIBRARY) },
                        Triple(WinIconKind.CLOCK, "最近") { libraryFavoritesOnlyState.value = false; onOpenWindow(WinId.LIBRARY) },
                        Triple(WinIconKind.RESET, "重置布局") { onResetLayout() },
                        Triple(WinIconKind.CLOCK, "导出记录") { onExportHistory() },
                    )
                    Column(
                        Modifier.weight(1f),
                        verticalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        for ((tileRow, rowTiles) in
                            tiles.chunked(2).withIndex()) {
                            Row(
                                Modifier.weight(1f),
                                horizontalArrangement = Arrangement.spacedBy(8.dp),
                            ) {
                                for ((tileCol, tile) in
                                    rowTiles.withIndex()) {
                                    val (icon, label, action) = tile
                                    ModuleEnter(
                                        1 + tileRow * 2 + tileCol,
                                        Modifier.weight(1f).fillMaxHeight(),
                                        baseDelayMs = 60L,
                                        stepMs = 30L,
                                    ) {
                                    Box(
                                        Modifier.fillMaxSize()
                                            .clip(WinRadius.Inner)
                                            .background(Win.CardFill)
                                            .clickable { act(action) },
                                        contentAlignment = Alignment.Center,
                                    ) {
                                        Column(
                                            horizontalAlignment = Alignment.CenterHorizontally,
                                            verticalArrangement = Arrangement.spacedBy(6.dp),
                                        ) {
                                            WinVectorIcon(
                                                icon,
                                                tint = Win.TextDim,
                                                modifier = Modifier.size(22.dp),
                                            )
                                            Text(
                                                label,
                                                color = Win.TextMain,
                                                fontSize = 14.sp,
                                                maxLines = 1,
                                            )
                                        }
                                    }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun StartRailButton(
    icon: WinIconKind,
    description: String,
    selected: Boolean = false,
    onClick: () -> Unit,
) {
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val pressScale by animateFloatAsState(
        if (pressed) WIN_PRESS_SCALE else 1f,
        spring(dampingRatio = 0.6f, stiffness = 600f),
        label = "railScale",
    )
    Box(
        Modifier.size(44.dp)
            .graphicsLayer {
                scaleX = pressScale
                scaleY = pressScale
            }
            .clip(WinRadius.Inner)
            .background(if (selected) Win.SelectedSoft else Color.Transparent)
            .clickable(
                interactionSource = interaction,
                indication = null,
                onClick = onClick,
            ),
        contentAlignment = Alignment.Center,
    ) {
        WinVectorIcon(
            icon,
            tint = if (selected) Win.TextMain else Win.TextDim,
            modifier = Modifier.size(22.dp),
        )
    }
    @Suppress("UNUSED_EXPRESSION") description
}

/** 底部任务栏：开始菜单 + 已打开窗口按钮 + 状态/时钟。 */
@Composable
private fun WinTaskBar(
    state: PlayerState,
    windows: Map<WinId, WinState>,
    focusedWin: WinId,
    pxPerSecond: Float,
    onOpenWindow: (WinId) -> Unit,
    onTaskButton: (WinId) -> Unit,
    onImportMidi: () -> Unit,
    onResetLayout: () -> Unit,
    onExportHistory: () -> Unit,
) {
    var startOpen by remember { mutableStateOf(false) }
    BackHandler(enabled = startOpen) { startOpen = false }
    // 任务栏悬浮玻璃胶囊（26.4.0）：四边留白浮在桌面上，
    // 与菜单栏/工具栏同 BarGlass 语言
    Box(
        Modifier.fillMaxWidth()
            .padding(start = 12.dp, end = 12.dp, top = 4.dp, bottom = 10.dp),
    ) {
    Row(
        Modifier.fillMaxWidth().height(52.dp)
            .shadow(16.dp, WinRadius.Capsule)
            .clip(WinRadius.Capsule)
            .background(Win.BarGlass)
            .border(1.dp, Win.GlassHighlight, WinRadius.Capsule)
            .padding(horizontal = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        Box {
            WinToolButton(
                label = "开始",
                icon = WinIconKind.START,
                primary = true,
                onClick = { startOpen = !startOpen },
            )
            WinStartMenu(
                expanded = startOpen,
                windows = windows,
                focusedWin = focusedWin,
                onDismiss = { startOpen = false },
                onOpenWindow = onOpenWindow,
                onImportMidi = onImportMidi,
                onResetLayout = onResetLayout,
                onExportHistory = onExportHistory,
            )
        }
        // 选中底色滑动（v2.0.5）：中性灰胶囊在任务栏按钮间滑移，
        // 位置/宽度按选中按钮实测值动画，不再逐个瞬时换色
        val taskBounds = remember {
            mutableStateMapOf<WinId, Pair<IntOffset, androidx.compose.ui.unit.IntSize>>()
        }
        val selectedId = WinId.entries.firstOrNull { id ->
            val st = windows[id]
            st != null && st.open && !st.minimized && focusedWin == id
        }
        val density = LocalDensity.current
        val indicatorOffset by animateIntOffsetAsState(
            selectedId?.let { taskBounds[it]?.first } ?: IntOffset.Zero,
            spring(dampingRatio = 0.85f, stiffness = 500f),
            label = "taskIndicatorOffset",
        )
        val indicatorWidth by animateDpAsState(
            with(density) {
                (selectedId?.let { taskBounds[it]?.second?.width } ?: 0).toDp()
            },
            spring(dampingRatio = 0.85f, stiffness = 500f),
            label = "taskIndicatorWidth",
        )
        Box(
            Modifier.weight(1f).horizontalScroll(rememberScrollState()),
            contentAlignment = Alignment.CenterStart,
        ) {
            if (selectedId != null && indicatorWidth > 0.dp) {
                Box(
                    Modifier.offset { indicatorOffset }
                        .width(indicatorWidth).height(36.dp)
                        .background(Win.SelectedBg, WinRadius.Capsule)
                        .border(1.dp, Win.ButtonBorder, WinRadius.Capsule),
                )
            }
            Row(
                horizontalArrangement = Arrangement.spacedBy(6.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                for (id in WinId.entries) {
                    val st = windows[id] ?: continue
                    if (!st.open) continue
                    Box(
                        Modifier.onGloballyPositioned { coords ->
                            taskBounds[id] =
                                coords.positionInParent().let {
                                    IntOffset(it.x.toInt(), it.y.toInt())
                                } to coords.size
                        },
                    ) {
                        WinToolButton(
                            icon = winIcon(id),
                            label = id.title.substringBefore(" —") +
                                if (st.minimized) "（最小化）" else "",
                            selected = focusedWin == id && !st.minimized,
                            transparentBg =
                                focusedWin == id && !st.minimized,
                            onClick = { onTaskButton(id) },
                        )
                    }
                }
            }
        }
        Text(
            buildString {
                val parsed = state.parsed
                if (parsed != null) {
                    append("就绪 · ${parsed.channels.size} 音轨 · ")
                    append("${parsed.notes.size} 音符 · ")
                }
                append(
                    if (state.soundMode == SoundMode.NOTEBLOCK) {
                        "音符块"
                    } else {
                        state.soundFontName
                    },
                )
                if (state.channelTimbres.isNotEmpty()) {
                    append(" · 每轨音色 ${state.channelTimbres.size} 轨")
                }
                append(" · 缩放 ${(pxPerSecond / 28f * 100).roundToInt()}%")
            },
            fontSize = 11.sp,
            color = Win.TextDim,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
            modifier = Modifier.widthIn(max = 280.dp),
        )
    }
    }
}

/** 五线谱窗口内容：缩放/跟随/导出 + Canvas 自绘乐谱，点击音符跳转。 */
@Composable
private fun ScoreWindowContent(
    parsed: ParsedMidi,
    state: PlayerState,
    selectedChannel: Int,
    scale: Float,
    onScaleChange: (Float) -> Unit,
    onSeek: (Double) -> Unit,
    onExport: () -> Unit,
) {
    val channelInfo = parsed.channels.firstOrNull {
        it.channel == selectedChannel
    } ?: parsed.channels.firstOrNull()
    var followScore by remember { mutableStateOf(true) }
    var manualStart by remember { mutableDoubleStateOf(0.0) }
    var areaWidthPx by remember { mutableIntStateOf(0) }
    var areaHeightPx by remember { mutableIntStateOf(0) }
    val density = LocalDensity.current
    val tickState = rememberFrameTick(active = state.isPlaying, frameMillis = 50)
    Column(Modifier.fillMaxSize().background(Win.LaneOdd)) {
        Row(
            Modifier.fillMaxWidth().height(40.dp)
                .background(Win.PanelHigh)
                .border(1.dp, Win.Border)
                .horizontalScroll(rememberScrollState())
                .padding(horizontal = 8.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Box(
                Modifier.size(6.dp).background(Win.TextDim, CircleShape),
            )
            Text(
                "01",
                color = Win.TextMain,
                fontSize = 11.sp,
                fontWeight = FontWeight.Bold,
                fontFamily = FontFamily.Monospace,
                letterSpacing = 1.5.sp,
                maxLines = 1,
            )
            Text(
                if (channelInfo != null) {
                    "五线谱 · ${channelInfo.channel + 1} ${channelInfo.instrumentName}"
                } else {
                    "五线谱 · 无音轨"
                },
                style = MaterialTheme.typography.titleSmall,
                fontWeight = FontWeight.Bold,
                color = Win.TextMain,
                maxLines = 1,
            )
            WinToggleButton(
                label = "跟随",
                selected = followScore,
                onClick = { followScore = !followScore },
            )
            WinToolButton(
                label = "谱面 −",
                enabled = scale > 0.61f,
                onClick = { onScaleChange((scale - 0.15f).coerceIn(0.6f, 2f)) },
            )
            Text(
                "${(scale * 100).roundToInt()}%",
                color = Win.TextDim,
                style = MaterialTheme.typography.bodySmall,
            )
            WinToolButton(
                label = "谱面 +",
                enabled = scale < 1.99f,
                onClick = { onScaleChange((scale + 0.15f).coerceIn(0.6f, 2f)) },
            )
            WinToolButton(label = "导出 PNG…", onClick = onExport)
        }
        if (channelInfo == null) {
            EmptyWindowHint("这首曲子没有音符轨")
            return@Column
        }
        val channel = channelInfo.channel
        Canvas(
            Modifier.weight(1f).fillMaxWidth()
                .onSizeChanged {
                    areaWidthPx = it.width
                    areaHeightPx = it.height
                }
                .pointerInput(channel, scale, followScore, parsed) {
                    detectTapGestures { offset ->
                        val widthDp = with(density) { size.width.toDp().value }
                        val windowSeconds =
                            (widthDp / (64f * scale)).toDouble()
                                .coerceIn(4.0, 60.0)
                        val pos = PlayerEngine.positionNow()
                        val viewStart = if (followScore) {
                            floor(pos / windowSeconds) * windowSeconds
                        } else {
                            manualStart
                        }
                        val hit = ScoreRenderer.noteTimeAt(
                            parsed = parsed,
                            channel = channel,
                            viewStart = viewStart,
                            windowSeconds = windowSeconds,
                            areaWidth = size.width.toFloat(),
                            areaHeight = size.height.toFloat(),
                            scale = scale,
                            tapX = offset.x,
                            tapY = offset.y,
                        )
                        if (hit != null) onSeek(hit)
                    }
                }
                .pointerInput(channel, scale, parsed) {
                    detectHorizontalDragGestures { change, dragAmount ->
                        change.consume()
                        val widthDp = with(density) { size.width.toDp().value }
                        val windowSeconds =
                            (widthDp / (64f * scale)).toDouble()
                                .coerceIn(4.0, 60.0)
                        followScore = false
                        manualStart = (manualStart -
                            dragAmount / size.width * windowSeconds)
                            .coerceIn(0.0, max(0.0, parsed.duration))
                    }
                },
        ) {
            @Suppress("UNUSED_EXPRESSION") tickState.value
            val widthDp = with(density) { size.width.toDp().value }
            val windowSeconds = (widthDp / (64f * scale)).toDouble()
                .coerceIn(4.0, 60.0)
            val pos = PlayerEngine.positionNow()
            val viewStart = if (followScore) {
                floor(pos / windowSeconds) * windowSeconds
            } else {
                manualStart
            }
            drawIntoCanvas { canvas ->
                ScoreRenderer.draw(
                    canvas = canvas.nativeCanvas,
                    parsed = parsed,
                    channel = channel,
                    viewStart = viewStart,
                    windowSeconds = windowSeconds,
                    position = pos,
                    areaWidth = size.width,
                    areaHeight = size.height,
                    dark = Win.isDark,
                    scale = scale,
                )
            }
        }
        @Suppress("UNUSED_EXPRESSION") areaWidthPx
        @Suppress("UNUSED_EXPRESSION") areaHeightPx
    }
}
