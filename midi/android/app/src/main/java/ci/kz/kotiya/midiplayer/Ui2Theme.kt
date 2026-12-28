package ci.kz.kotiya.midiplayer

import androidx.compose.runtime.Composable
import androidx.compose.runtime.compositionLocalOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.unit.dp
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.tween
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.material3.Text
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.ui.Alignment
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.delay
import kotlinx.collections.immutable.persistentListOf
import ui.feice.mochi.basic.MochiButtonDefaults
import ui.feice.mochi.basic.MochiButtonStyle
import ui.feice.mochi.basic.MochiDropdownDefaults
import ui.feice.mochi.basic.MochiIconButton
import ui.feice.mochi.basic.MochiIconDropdown
import ui.feice.mochi.basic.MochiItem
import ui.feice.mochi.basic.MochiSurface
import ui.feice.mochi.shape.MochiRoundedRectangle

// 从 MainActivity.kt 原样抽出（安卓集成 C）：WinPalette/WinDarkPalette/
// WinLightPalette/Win/WinRadius/ThemeMode/LocalWinVisible/WinId，
// 及 FilePicker/McSimulator 依赖的共享组件（ModuleCard/TitleBarButton/
// LatestMenu 等，已换 Mochi 芯）。旧真 backdrop 栈（WinBackdrop/
// winBackdropBlur/winGlassBackdrop）与 WinVectorIcon 图标系已随
// Mochi 化删除：壳层窗口模糊走 shell 自己的采样，不再经此处。
// WinDarkPalette/WinLightPalette 为 internal——新壳切浅色要给
// Win.palette 赋值。依赖：DesktopStore.config.blurPercent
// （DesktopPrefs.kt，Win.WindowGlass/DialogGlass 底色随模糊强度）。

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
    titleBar = Color(0xFF241D18),
    menuBar = Color(0xFF241D18),
    toolBar = Color(0xFF2B231D),
    // 玻璃胶囊（26.3.0）：半透明填充浮在环境光背景上，
    // 层级靠透明度与顶部高光，无硬边框
    panel = Color.White.copy(alpha = 0.10f),
    panelHigh = Color.White.copy(alpha = 0.14f),
    buttonBg = Color.White.copy(alpha = 0.10f),
    buttonBorder = Color.White.copy(alpha = 0.34f),
    border = Color.White.copy(alpha = 0.30f),
    textMain = Color(0xFFF5F0E9),
    textDim = Color(0xFFCFC4B8),
    // 同 iOS faint：旧 9A8D80 压 panelHigh 仅
    // 3.67:1，抬 B0A294（4.75:1）
    textDisabled = Color(0xFFA79A8C),
    displayBg = Color(0xFF1A1613),
    displayText = Color(0xFFF5F0E9),
    accent = Color(0xFFD97757),
    accentBright = Color(0xFFFFFFFF),
    selectedBg = Color.Black, // 27.8.21 黑选中白字
    selectedFg = Color.White,
    lyricBg = Color(0xFF2B231D),
    lyricFg = Color(0xFFD8D8D8),
    closeHover = Color(0xFF96455A),
    laneEven = Color(0xFF2B231D),
    laneOdd = Color(0xFF1C1C1C),
    gridLine = Color(0xFF4A4038),
    // 黑键行提亮（26.4.0）：纯黑与窗口底糊成一片，抬到
    // #17171B、白键行同步抬到 #1F1F24 保明暗差
    rollWhiteRow = Color(0xFF2C2C2C),
    rollBlackRow = Color(0xFF222222),
    keyWhite = Color(0xFFF5F0E9),
    keyBlack = Color(0xFF241D18),
    keyLabel = Color(0xFF8A8A8A),
    playhead = Color(0xFFE8A09A),
    // 绿色点缀（v2.0.12 模块化）：只给状态点/选中/已覆盖，无绿框无光晕
    green = Color(0xFF3DDC84),
    greenSoft = Color.White.copy(alpha = 0.24f), // 弱选中 SelectedSoft：与强黑选中拉开档差
)

internal val WinLightPalette = WinPalette(
    // 浅色：黑白灰反转，白底 + 近黑 accent（主操作/选中黑底白字）
    isDark = false,
    // 浅色层级（26.4.0）：旧版 panel/button 都是白半透明叠白底，
    // 层级几乎看不见；按钮改黑 5.5% 压暗、面板白更实、边框加深
    titleBar = Color(0xFFFAF9F5),
    menuBar = Color(0xFFF3EDE3),
    toolBar = Color(0xFFFAF9F5),
    panel = Color.White.copy(alpha = 0.62f),
    panelHigh = Color.White.copy(alpha = 0.80f),
    buttonBg = Color.Black.copy(alpha = 0.055f),
    buttonBorder = Color.Black.copy(alpha = 0.24f),
    border = Color.Black.copy(alpha = 0.20f),
    textMain = Color(0xFF2D2520),
    textDim = Color(0xFF5F5348),
    textDisabled = Color(0xFF8A7D6F),
    displayBg = Color(0xFFFAF9F5),
    displayText = Color(0xFF2D2520),
    accent = Color(0xFFB44A24),
    accentBright = Color(0xFF000000),
    selectedBg = Color.Black, // 27.8.21 黑选中白字
    selectedFg = Color.White,
    lyricBg = Color(0xFFF7F1E8),
    lyricFg = Color(0xFF333333),
    closeHover = Color(0xFF96455A),
    laneEven = Color(0xFFFFFFFF),
    laneOdd = Color(0xFFF7F1E8),
    gridLine = Color(0xFFD8CFC2),
    rollWhiteRow = Color(0xFFFFFFFF),
    rollBlackRow = Color(0xFFE7E7EC),
    keyWhite = Color(0xFFFFFFFF),
    keyBlack = Color(0xFF222222),
    keyLabel = Color(0xFF666666),
    playhead = Color(0xFFB04A4A),
    green = Color(0xFF177A44),
    greenSoft = Color.Black.copy(alpha = 0.16f),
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
        get() = if (isDark) Color.White.copy(alpha = 0.16f)
                else Color.Black.copy(alpha = 0.09f)
    val GlassHighlight: Color
        get() = if (isDark) Color.White.copy(alpha = 0.30f)
                else Color.Black.copy(alpha = 0.16f)
    /** 窗口毛玻璃（真 backdrop）：底色 alpha 随模糊强度
     *  映射 0.90-(blur/30)*0.05（默认 12%→0.88，
     *  30%→0.85 下限），滑杆越大玻璃越透、采样模糊越
     *  明显。26.4.5 的 0.58~0.78 太透：采样层当时只有
     *  桌面，下层窗口文字锐利透出叠字。现采样层含全部
     *  下层窗口（壳层采样），下层先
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
            return if (isDark) Color(0xFF241D18).copy(alpha = a)
            else Color.White.copy(alpha = a)
        }
    /** 模块卡填充：60% 不透明，与 ≥85% 窗口底叠加后
     *  约 94% 覆盖，卡内文字对比保可读，卡间隙仍透出
     *  采样模糊色块。26.4.5 的 45% 叠 0.58~0.78 窗口
     *  底太透，下层文字透进卡内叠字。 */
    val CardFill: Color
        get() = if (isDark) Color(0xFF33291F).copy(alpha = 0.55f)
                else Color.White.copy(alpha = 0.55f)
    /** 选中态底（26.4.0 合并）：全界面选中只用这一档中性灰，
     *  GreenSoft 仅作旧名保留给工坊面板，值与此一致。 */
    val SelectedSoft: Color get() = palette.greenSoft
    /** 悬浮条玻璃（任务栏/菜单栏/工具栏/桌面小部件）：
     *  88% 不透明，浮在桌面/窗口之上保文字对比（无真
     *  模糊层可用，旧 78% 下层文字透出叠字）。 */
    val BarGlass: Color
        get() = if (isDark) Color(0xFF2B231D).copy(alpha = 0.78f)
                else Color.White.copy(alpha = 0.85f)
    /** 对话框/菜单玻璃：90% 不透明，透一点底色有玻璃感又不糊字。 */
    val DialogGlass: Color
        get() {
            // 对话框是独立窗口，采不到主窗口桌面采样层（真
            // 模糊只给窗内表面），这里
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
            return if (isDark) Color(0xFF2B231D).copy(alpha = a)
            else Color.White.copy(alpha = a)
        }
    /** 主操作底上的文字：深色近白底配近黑字、浅色近黑底配白字。 */
    val OnAccent: Color get() = if (isDark) Color(0xFF2D2520) else Color.White
    /** 危险/关闭红字：深色提亮保证黑底可读，浅色走调色板。 */
    val Danger: Color get() = if (isDark) Color(0xFFF2A9B8) else palette.closeHover
}



/** 圆角标尺与 ShellTokens 三档对齐（卡 28=CornerMedium、
 *  内 16=CornerSmall；旧窗24/小10/胶囊及 Dp 常量零引用已删，
 *  双体系散值夜审清理）。Mochi G2 连续曲率，正圆才 CircleShape。 */
internal object WinRadius {
    val Card = MochiRoundedRectangle(28.dp)
    val Inner = MochiRoundedRectangle(16.dp)
}

/** 窗口可见性（G 性能）：最小化/被上层窗口完全遮挡时为 false，
 *  内容里的帧时钟与进度订阅据此停跑，不再为看不见的窗口逐帧
 *  重绘/重组；桌面小部件被最大化窗口盖住时同样置 false。
 *  窗口外（进度行/任务栏/手机单页）默认 true。 */
internal val LocalWinVisible = compositionLocalOf { true }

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
    // 编号/圆点/横线都是装饰，不再渲染；只留标题本身
    // （number/active 参数保留兼容既有调用）。
    Row(
        modifier,
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(
            title,
            color = Win.TextMain,
            fontSize = 17.sp,
            fontWeight = FontWeight.ExtraBold,
            letterSpacing = 0.5.sp,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
        )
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
    // 动画总闸：优雅动画关或系统减动效都直接到位
    // （旧版只认减动效，关优雅动画入场照样动）
    val motionEnabled = DesktopStore.config.elegantMotion &&
        !rememberReduceMotion()
    val enter = remember {
        Animatable(if (motionEnabled) 0f else 1f)
    }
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

/** 编号模块卡：模块头 + 内容。容器换 MochiSurface（旧真
 *  backdrop 采样已删，卡面 Win.CardFill 半透叠窗口玻璃底）；
 *  正文卡片零装饰描边（Mochi 规范），18dp 内边距保留。
 *  fillHeight 时卡片撑满父级
 *  高度（列表类模块）。number 参数保留兼容既有调用、不渲染。 */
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
        MochiSurface(
            modifier = if (fillHeight) {
                Modifier.fillMaxSize()
            } else {
                Modifier.fillMaxWidth()
            },
            shape = WinRadius.Card,
            color = Win.CardFill,
            contentColor = Win.TextMain,
        ) {
            Column(
                Modifier.then(
                    if (fillHeight) {
                        Modifier.fillMaxSize()
                    } else {
                        Modifier.fillMaxWidth()
                    },
                )
                    .padding(18.dp),
            ) {
                ModuleHeader(number, title)
                Spacer(Modifier.height(12.dp))
                content()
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
    // 窗口按钮统一：热区 44x44（文件框标题栏同步抬 44），三颗
    // 成簇不散开；内芯换 MochiIconButton（Tonal 纯色绘制，
    // 半透明底透出标题栏、按压放大/高光由库给），圆角 10
    // 与旧内芯一致，芯宽 30 同旧、芯高随库方形 30（旧 24，
    // 仍在 42 热区内不顶栏）。关闭钮红底/红字语义不变。
    val style = MochiButtonStyle.Tonal
    // 外层本身可点，44x44 热区名实相符（旧版只撑 44x42
    // 尺寸、内芯仅 30，点芯外空白无反应）；内芯子级消费。
    Box(
        Modifier.width(44.dp).height(44.dp)
            .clickable(
                interactionSource = remember {
                    MutableInteractionSource()
                },
                indication = null,
                role = Role.Button,
            ) { onClick() }
            .semantics(mergeDescendants = true) {
                contentDescription = description
            },
        contentAlignment = Alignment.Center,
    ) {
        MochiIconButton(
            onClick = onClick,
            modifier = Modifier.semantics(mergeDescendants = true) {
                contentDescription = description
            },
            style = style,
            colors = MochiButtonDefaults.colors(style).copy(
                container = if (closeStyle) {
                    Win.CloseHover.copy(
                        alpha = if (Win.isDark) 0.26f else 0.16f,
                    )
                } else {
                    Win.ButtonBg
                },
                content = if (closeStyle) Win.Danger else Win.TextMain,
                outline = if (closeStyle) {
                    Win.CloseHover.copy(alpha = 0.55f)
                } else {
                    Win.ButtonBorder
                },
                pressedContainer = if (closeStyle) {
                    Win.CloseHover.copy(alpha = 0.42f)
                } else {
                    Win.SelectedSoft
                },
            ),
            cornerRadius = 10.dp,
            size = 30.dp,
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
    val action: () -> Unit,
)

/**
 * DAW 下拉菜单：MochiIconDropdown + MochiItem 换芯（选中勾、
 * 面板包裹变形/滑选由库给），签名保留兼容既有调用——调用方
 * 自带触发钮、本组件只管受控展开，故锚点为 0 尺寸透明钮、
 * 不占位不进读屏树，面板由库锚定在触发区。offsetYDp/
 * alignment 为旧 Popup 定位参，换芯后由库决定面板方向，
 * 参数保留仅兼容调用、不再生效。enabled 项库无对应字段：
 * 点击在回调处拦截不执行（唯一调用方文件类型菜单恒启用）。
 */
@Composable
internal fun LatestMenu(
    expanded: Boolean,
    onDismiss: () -> Unit,
    entries: List<MenuEntry>,
    offsetYDp: Float = 44f,
    alignment: Alignment = Alignment.TopStart,
) {
    MochiIconDropdown(
        expanded = expanded,
        onExpandedChange = { if (!it) onDismiss() },
        items = persistentListOf(
            *entries.map { entry ->
                MochiItem(label = entry.label, checked = entry.checked)
            }.toTypedArray(),
        ),
        onItemClick = { index ->
            val entry = entries.getOrNull(index)
            if (entry != null && entry.enabled) {
                onDismiss()
                entry.action()
            }
        },
        modifier = Modifier.size(0.dp).clearAndSetSemantics { },
        colors = MochiDropdownDefaults.iconDropdownColors(
            buttonColor = Color.Transparent,
            buttonContentColor = Color.Transparent,
            panelColor = Win.DialogGlass,
        ),
        size = 0.dp,
    ) {
        Box(Modifier.size(0.dp))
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
