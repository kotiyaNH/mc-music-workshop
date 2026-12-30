package ci.kz.kotiya.midiplayer.ui2

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.EnterTransition
import androidx.compose.animation.ExitTransition
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.FastOutSlowInEasing
import androidx.compose.animation.core.snap
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.animation.expandVertically
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.shrinkVertically
import androidx.compose.foundation.ScrollState
import androidx.compose.foundation.background
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.LazyGridScope
import androidx.compose.foundation.lazy.grid.LazyGridState
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.rememberLazyGridState
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.clickable
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.changedToDown
import androidx.compose.ui.input.pointer.changedToUp
import androidx.compose.ui.input.pointer.changedToUpIgnoreConsumed
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.semantics.ProgressBarRangeInfo
import androidx.compose.ui.semantics.progressBarRangeInfo
import androidx.compose.ui.semantics.setProgress
import androidx.compose.ui.unit.Dp
import kotlin.math.abs
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import ci.kz.kotiya.midiplayer.DesktopStore
import ci.kz.kotiya.midiplayer.Ui2AccentStore
import ci.kz.kotiya.midiplayer.Win
import ci.kz.kotiya.midiplayer.ui2.shell.ShellTokens
import ui.feice.mochi.basic.MochiButtonStyle
import ui.feice.mochi.basic.MochiChip
import ui.feice.mochi.basic.MochiEmptyState
import ui.feice.mochi.basic.MochiSurface
import ui.feice.mochi.basic.MochiSwitch
import ui.feice.mochi.basic.MochiSwitchDefaults
import ui.feice.mochi.shape.MochiCapsule
import ui.feice.mochi.shape.MochiRoundedRectangle
import android.os.SystemClock

/**
 * UI2 设计层（安卓全重建路3）。
 *
 * 玻璃铁律：一屏只一层玻璃——窗口本体是唯一真模糊层
 * （壳层采样环境光底布，模糊强度用户定 25%，见
 * [Ui2BlurPercent]）；窗内卡片一律高不透明实色
 * 填充，不再叠第二层透玻璃，避免文字压文字。卡片靠
 * 色阶 + 顶部渐变提质感、零装饰描边，不透下层内容。
 * 白字压亮底时底色黑覆盖 ≥54% 保 4.5:1（[Ui2Scrim]）。
 */
internal const val Ui2BlurPercent = 25f

/**
 * 深色卡（工坊深色暖黑步骤卡）内强制浅字标记：步骤卡
 * 浅色模式是浅暖卡（F3EDE3 系）+ 深字、深色模式才是
 * 深棕卡 + 白字，故只在深色时提供 true，浅色走
 * Win.TextMain/TextDim 深字。开关/滑杆/分区标题据此切换。
 */
internal val LocalUi2OnDarkCard =
    androidx.compose.runtime.compositionLocalOf { false }

@Composable
internal fun Ui2OnDarkCard(content: @Composable () -> Unit) {
    androidx.compose.runtime.CompositionLocalProvider(
        LocalUi2OnDarkCard provides Win.isDark,
    ) { content() }
}

internal object Ui2 {
    // 圆角三档与 ShellTokens 同源：卡 28 / 内层与小件 16；
    // G2 连续曲率（Mochi 规范，不用系统圆角）
    val CardRadius = MochiRoundedRectangle(ShellTokens.CornerMedium)
    val InnerRadius = MochiRoundedRectangle(ShellTokens.CornerSmall)
    val SmallRadius = MochiRoundedRectangle(ShellTokens.CornerSmall)
    val Capsule = MochiCapsule

    /** 卡片实色填充：无壁纸实底 alpha=1，有壁纸
     *  ≥92% 不透明。深 2B231D/33291F、浅 FFFCF7/
     *  F3EDE3 经 monoOr 按套装派生（雾蓝灰
     *  1D242B/1F2A33/E3EBF3），零暖棕残留；mono
     *  深 1E1E1E/浅白、柔卡深 2A2A2A/浅 EDEDED。 */
    val CardFill: Color
        get() {
            val a = Ui2WallpaperStore.glassAlpha(0.94f)
            return Ui2AccentStore.monoOr(
                if (Win.isDark) {
                    Color(0xFF2B231D).copy(alpha = a)
                } else {
                    Color(0xFFFFFCF7).copy(alpha = a)
                },
                Ui2AccentStore.monoCard(Win.isDark)
                    .copy(alpha = a),
            )
        }
    val CardFillSoft: Color
        get() {
            val a = Ui2WallpaperStore.glassAlpha(
                if (Win.isDark) 0.92f else 0.94f,
            )
            return Ui2AccentStore.monoOr(
                if (Win.isDark) {
                    Color(0xFF33291F).copy(alpha = a)
                } else {
                    Color(0xFFF3EDE3).copy(alpha = a)
                },
                Ui2AccentStore.monoCardSoft(Win.isDark)
                    .copy(alpha = a),
            )
        }
    /** 彩色步骤卡的压暗罩：保证白字对比 ≥4.5:1。 */
    val Scrim: Color get() = Color.Black.copy(alpha = 0.62f) // 0.28 时亮封面白字 2.7-3.5:1，0.62 保 AA
    val Highlight: Color
        get() = Color.White.copy(alpha = if (Win.isDark) 0.20f else 0.55f)
    val Accent: Color get() = Win.AccentBright
}


/**
 * 滚动边缘渐变模糊：drawWithContent 在内容之上画画布色
 * 渐变罩，峰值 alpha ≤0.55，只在可滚方向显（到顶不画
 * 顶罩、到底不画底罩，横滑同理左右）。替代 ShellRoot
 * 根层贴屏两条——渐变跟着每个滚动容器自己的边缘走，
 * 不再罩住不滚动的页面。套法：原 .verticalScroll(state)
 * 换 .scrollEdgeFadeVertical(state)，无状态版自带
 * rememberScrollState；Lazy 用 ScrollFadeLazy* 包装。
 */
private fun Modifier.scrollEdgeFadeDraw(
    vertical: Boolean,
    canBackward: () -> Boolean,
    canForward: () -> Boolean,
    edge: Dp = 36.dp,
    peak: Float = 0.55f,
): Modifier = drawWithContent {
    drawContent()
    val a = peak.coerceIn(0f, 0.55f)
    val canvas = Win.DisplayBg
    val edgePx = edge.toPx()
    if (vertical) {
        if (canBackward()) {
            drawRect(
                brush = Brush.verticalGradient(
                    colors = listOf(
                        canvas.copy(alpha = a),
                        Color.Transparent,
                    ),
                    startY = 0f, endY = edgePx,
                ),
                topLeft = Offset.Zero,
                size = Size(size.width, edgePx),
            )
        }
        if (canForward()) {
            drawRect(
                brush = Brush.verticalGradient(
                    colors = listOf(
                        Color.Transparent,
                        canvas.copy(alpha = a),
                    ),
                    startY = size.height - edgePx,
                    endY = size.height,
                ),
                topLeft = Offset(0f, size.height - edgePx),
                size = Size(size.width, edgePx),
            )
        }
    } else {
        if (canBackward()) {
            drawRect(
                brush = Brush.horizontalGradient(
                    colors = listOf(
                        canvas.copy(alpha = a),
                        Color.Transparent,
                    ),
                    startX = 0f, endX = edgePx,
                ),
                topLeft = Offset.Zero,
                size = Size(edgePx, size.height),
            )
        }
        if (canForward()) {
            drawRect(
                brush = Brush.horizontalGradient(
                    colors = listOf(
                        Color.Transparent,
                        canvas.copy(alpha = a),
                    ),
                    startX = size.width - edgePx,
                    endX = size.width,
                ),
                topLeft = Offset(size.width - edgePx, 0f),
                size = Size(edgePx, size.height),
            )
        }
    }
}

internal fun Modifier.scrollEdgeFadeVertical(
    state: ScrollState,
    enabled: Boolean = true,
): Modifier = scrollEdgeFadeDraw(
    vertical = true,
    canBackward = { enabled && state.canScrollBackward },
    canForward = { enabled && state.canScrollForward },
).verticalScroll(state, enabled = enabled)

@Composable
internal fun Modifier.scrollEdgeFadeVertical(
    enabled: Boolean = true,
): Modifier =
    scrollEdgeFadeVertical(rememberScrollState(), enabled)

internal fun Modifier.scrollEdgeFadeHorizontal(
    state: ScrollState,
    enabled: Boolean = true,
): Modifier = scrollEdgeFadeDraw(
    vertical = false,
    canBackward = { enabled && state.canScrollBackward },
    canForward = { enabled && state.canScrollForward },
).horizontalScroll(state, enabled = enabled)

@Composable
internal fun Modifier.scrollEdgeFadeHorizontal(): Modifier =
    scrollEdgeFadeHorizontal(rememberScrollState())

internal fun Modifier.scrollEdgeFadeLazyVertical(
    state: LazyListState,
): Modifier = scrollEdgeFadeDraw(
    vertical = true,
    canBackward = { state.canScrollBackward },
    canForward = { state.canScrollForward },
)

internal fun Modifier.scrollEdgeFadeLazyHorizontal(
    state: LazyListState,
): Modifier = scrollEdgeFadeDraw(
    vertical = false,
    canBackward = { state.canScrollBackward },
    canForward = { state.canScrollForward },
)

internal fun Modifier.scrollEdgeFadeLazyGrid(
    state: LazyGridState,
): Modifier = scrollEdgeFadeDraw(
    vertical = true,
    canBackward = { state.canScrollBackward },
    canForward = { state.canScrollForward },
)

/** LazyColumn + 边缘渐变（state 外部给了就用外部的）。 */
@Composable
internal fun ScrollFadeLazyColumn(
    modifier: Modifier = Modifier,
    state: LazyListState? = null,
    contentPadding: PaddingValues = PaddingValues(0.dp),
    verticalArrangement: Arrangement.Vertical = Arrangement.Top,
    horizontalAlignment: Alignment.Horizontal = Alignment.Start,
    content: LazyListScope.() -> Unit,
) {
    val remembered = rememberLazyListState()
    val listState = state ?: remembered
    LazyColumn(
        state = listState,
        modifier = modifier.scrollEdgeFadeLazyVertical(listState),
        contentPadding = contentPadding,
        verticalArrangement = verticalArrangement,
        horizontalAlignment = horizontalAlignment,
        content = content,
    )
}

/** LazyRow + 左右边缘渐变。 */
@Composable
internal fun ScrollFadeLazyRow(
    modifier: Modifier = Modifier,
    state: LazyListState? = null,
    contentPadding: PaddingValues = PaddingValues(0.dp),
    horizontalArrangement: Arrangement.Horizontal = Arrangement.Start,
    verticalAlignment: Alignment.Vertical = Alignment.Top,
    content: LazyListScope.() -> Unit,
) {
    val remembered = rememberLazyListState()
    val listState = state ?: remembered
    LazyRow(
        state = listState,
        modifier = modifier.scrollEdgeFadeLazyHorizontal(listState),
        contentPadding = contentPadding,
        horizontalArrangement = horizontalArrangement,
        verticalAlignment = verticalAlignment,
        content = content,
    )
}

/** LazyVerticalGrid + 上下边缘渐变。 */
@Composable
internal fun ScrollFadeLazyVerticalGrid(
    columns: GridCells,
    modifier: Modifier = Modifier,
    state: LazyGridState? = null,
    contentPadding: PaddingValues = PaddingValues(0.dp),
    horizontalArrangement: Arrangement.Horizontal = Arrangement.Start,
    verticalArrangement: Arrangement.Vertical = Arrangement.Top,
    content: LazyGridScope.() -> Unit,
) {
    val remembered = rememberLazyGridState()
    val gridState = state ?: remembered
    LazyVerticalGrid(
        columns = columns,
        state = gridState,
        modifier = modifier.scrollEdgeFadeLazyGrid(gridState),
        contentPadding = contentPadding,
        horizontalArrangement = horizontalArrangement,
        verticalArrangement = verticalArrangement,
        content = content,
    )
}

/** 启动时把窗口模糊定到用户拍板的 25（只写一次）。 */
internal fun ui2EnsureBlur25() {
    if (DesktopStore.config.blurPercent != Ui2BlurPercent) {
        DesktopStore.setBlurPercent(Ui2BlurPercent)
    }
}


/** 防重复点按守卫：窗口期内第二次点按直接吞掉（连点导出/导入/删除
 *  不再重复触发）。步进/测速等需连点的按钮走 repeatable 豁免。 */
internal class Ui2ClickGuard(private val windowMs: Long) {
    private var lastAt = 0L
    fun tryAcquire(): Boolean {
        if (windowMs <= 0L) return true
        val now = SystemClock.elapsedRealtime()
        if (now - lastAt < windowMs) return false
        lastAt = now
        return true
    }
}

/** 按压缩放 0.96 回弹（全 UI2 统一）；优雅动画关时直接到位不回弹。 */
@Composable
internal fun rememberPressScale(
    interaction: MutableInteractionSource,
): Float {
    val pressed by interaction.collectIsPressedAsState()
    val scale by animateFloatAsState(
        if (pressed) 0.96f else 1f,
        if (ui2MotionEnabled()) {
            spring(dampingRatio = 0.82f, stiffness = 700f)
        } else {
            snap()
        },
        label = "ui2Press",
    )
    return scale
}

/** 实色卡片容器（非玻璃层）：MochiSurface 换芯，纯色
 *  实底无白色渐变、零装饰描边；[onClick] 非空时整卡可点（按压指示+焦点环
 *  由库给），为空时纯容器与旧版一致。签名兼容既有调用，
 *  onClick 为新增可选参。 */
@Composable
internal fun Ui2Card(
    modifier: Modifier = Modifier,
    fill: Color = Ui2.CardFill,
    onClick: (() -> Unit)? = null,
    content: @Composable () -> Unit,
) {
    MochiSurface(
        modifier = modifier,
        shape = Ui2.CardRadius,
        color = fill,
        contentColor = Win.TextMain,
        onClick = onClick,
    ) {
        // 卡片纯色实底：白色渐变清零（kotiya 定），
        // 深浅都不叠白渐变高光层。
        Box(Modifier.fillMaxWidth()) {
            Column(
                Modifier.fillMaxWidth()
                    .padding(ShellTokens.CardPadding),
            ) { content() }
        }
    }
}

/** 主按钮：委托 MochiBridge 按钮核心（ProminentGlass，
 *  高度档位/守卫 500ms/语义不变，玻璃动效由库给）。 */
@Composable
internal fun Ui2PrimaryButton(
    text: String,
    modifier: Modifier = Modifier,
    enabled: Boolean = true,
    onClick: () -> Unit,
) {
    MochiBridgeButton(
        text = text,
        style = MochiButtonStyle.ProminentGlass,
        guardMs = 500L,
        minHeight = 48.dp,
        horizontalPadding = ShellTokens.Gap,
        fontSize = 14.sp,
        fontWeight = FontWeight.Bold,
        modifier = modifier,
        enabled = enabled,
        textColor = if (enabled) Win.OnAccent else Win.TextDisabled,
        colors = ui2PrimaryButtonColors(),
        onClick = onClick,
    )
}

/** 次按钮：委托 MochiBridge 按钮核心（Glass）。
 *  [repeatable] 豁免守卫（步进/测速连点）。 */
@Composable
internal fun Ui2GhostButton(
    text: String,
    modifier: Modifier = Modifier,
    enabled: Boolean = true,
    danger: Boolean = false,
    repeatable: Boolean = false,
    onClick: () -> Unit,
) {
    MochiBridgeButton(
        text = text,
        style = MochiButtonStyle.Glass,
        guardMs = if (repeatable) 0L else 350L,
        minHeight = 48.dp,
        horizontalPadding = ShellTokens.CardPadding,
        fontSize = 14.sp,
        fontWeight = FontWeight.SemiBold,
        modifier = modifier,
        enabled = enabled,
        textColor = when {
            !enabled -> Win.TextDisabled
            danger -> Win.Danger
            else -> Win.TextMain
        },
        colors = ui2SecondaryButtonColors(),
        onClick = onClick,
    )
}

/** 选中胶囊：MochiChip（换芯，触控区 48、large 档 48 高）。 */
@Composable
internal fun Ui2Chip(
    text: String,
    selected: Boolean,
    modifier: Modifier = Modifier,
    enabled: Boolean = true,
    large: Boolean = false,
    onClick: () -> Unit,
) {
    val guard = remember { Ui2ClickGuard(250L) }
    // 热区真 48：外层 Box 本身可点（旧版只撑尺寸不可点，
    // 点 chip 上下空白无反应=点不动同类）；内芯点击被子级
    // 消费、守卫防双触发。
    Box(
        modifier
            .heightIn(min = ShellTokens.TouchTarget)
            .widthIn(min = ShellTokens.TouchTarget)
            .clickable(
                interactionSource = remember {
                    MutableInteractionSource()
                },
                indication = null,
                enabled = enabled,
                role = Role.Button,
            ) { if (guard.tryAcquire()) onClick() }
            .semantics(mergeDescendants = true) {
                contentDescription = text
                stateDescription = when {
                    !enabled -> "已禁用"
                    selected -> "已选中"
                    else -> "未选中"
                }
            },
        contentAlignment = Alignment.Center,
    ) {
        MochiChip(
            label = text,
            selected = selected,
            onClick = { if (guard.tryAcquire()) onClick() },
            modifier = if (large) {
                Modifier.heightIn(min = 48.dp).widthIn(min = 72.dp)
            } else {
                Modifier
            },
            enabled = enabled,
            colors = ui2ChipColors(),
        )
    }
}

/** 开关行：标题+说明+主题色 Switch（非系统绿）。行容器换
 *  MochiSurface（透明底、不自带点击，免与开关语义打架）；
 *  整行 toggleable + Role.Switch 语义与按压底色原样保留，
 *  读屏仍按开关播报、点任意处切换。 */
@Composable
internal fun Ui2SwitchRow(
    title: String,
    subtitle: String? = null,
    checked: Boolean,
    enabled: Boolean = true,
    onCheckedChange: (Boolean) -> Unit,
) {
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val onDark = LocalUi2OnDarkCard.current
    val titleColor = if (onDark) Color.White else Win.TextMain
    val subtitleColor = if (onDark) {
        Color.White.copy(alpha = 0.75f)
    } else {
        Win.TextDim
    }
    MochiSurface(
        modifier = Modifier.fillMaxWidth(),
        shape = Ui2.InnerRadius,
        color = Color.Transparent,
        contentColor = titleColor,
    ) {
        Row(
            Modifier.fillMaxWidth()
                .heightIn(min = ShellTokens.TouchTarget)
                .clip(Ui2.InnerRadius)
                .background(
                    when {
                        !pressed -> Color.Transparent
                        onDark -> Color.White.copy(alpha = 0.12f)
                        else -> Ui2.CardFillSoft
                    },
                )
                .toggleable(
                    value = checked,
                    interactionSource = interaction,
                    indication = null,
                    enabled = enabled,
                    role = Role.Switch,
                ) { onCheckedChange(it) }
                .padding(vertical = 6.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Column(Modifier.weight(1f)) {
                Text(title, color = titleColor, fontSize = 14.sp,
                    fontWeight = FontWeight.SemiBold, maxLines = 1,
                    overflow = TextOverflow.Ellipsis)
                if (subtitle != null) {
                    Text(subtitle, color = subtitleColor, fontSize = 12.sp,
                        maxLines = 2, overflow = TextOverflow.Ellipsis)
                }
            }
            MochiSwitch(
                checked = checked,
                onCheckedChange = null,
                enabled = enabled,
                colors = MochiSwitchDefaults.colors(
                    checkedTrack = Win.Accent,
                    uncheckedTrack = if (onDark) {
                        Color.White.copy(alpha = 0.45f)
                    } else {
                        Win.TextDim.copy(alpha = 0.55f)
                    },
                    // mono 深强调 E8E8E8 上白拇指糊，
                    // 换配字色（深黑/浅白）；非 mono 白
                    thumb = Ui2AccentStore.monoOr(
                        Color.White, Win.OnAccent,
                    ),
                    thumbShadow = Color.Black.copy(alpha = 0.25f),
                ),
            )
        }
    }
}


/**
 * 自研绝对定位滑杆（替代 MochiSlider 相对拖动：按在哪
 * 拇指就跟到哪，进度/音量即时跟随不滞后）。手势轴锁：
 * 横移过 4dp 小 slop 即接管并按手指绝对位置定值（slop
 * 距离包含在绝对坐标里，不丢）；竖移占优则放行父级
 * 滚动不改值；原地轻点松手按点位定值（点按 seek）。
 * 拖动中本地态显示，父级节流/落盘不拖慢拇指。
 * [origin] 双极填充从原点起；[detents] 吸附点（声像
 * 正中）2.5% 内吸附+轻震。轨道/拇指色显式传入，
 * 不吃 Monet 种子色。
 */
@Composable
internal fun Ui2Slider(
    value: Float,
    onValueChange: (Float) -> Unit,
    modifier: Modifier = Modifier,
    enabled: Boolean = true,
    valueRange: ClosedFloatingPointRange<Float> = 0f..1f,
    origin: Float? = null,
    detents: List<Float> = emptyList(),
    onValueChangeFinished: (() -> Unit)? = null,
    activeTrack: Color = Win.Accent,
    inactiveTrack: Color = Win.TextDim.copy(alpha = 0.45f),
    // mono 拇指同开关：强调底上用配字色保可辨
    thumbColor: Color = Ui2AccentStore.monoOr(
        Color.White, Win.OnAccent,
    ),
    trackHeight: Dp = 6.dp,
    height: Dp = 44.dp,
) {
    val span = (valueRange.endInclusive - valueRange.start)
        .takeIf { it > 0f && it.isFinite() } ?: 1f
    var dragValue by remember { mutableStateOf<Float?>(null) }
    val display = (dragValue ?: value)
        .coerceIn(valueRange.start, valueRange.endInclusive)
    val fraction = ((display - valueRange.start) / span)
        .coerceIn(0f, 1f)
    val originFraction = origin?.let {
        ((it - valueRange.start) / span).coerceIn(0f, 1f)
    }
    val density = LocalDensity.current
    val haptic = LocalHapticFeedback.current
    val changeNow by rememberUpdatedState(onValueChange)
    val finishedNow by rememberUpdatedState(onValueChangeFinished)
    val rangeNow by rememberUpdatedState(valueRange)
    val detentsNow by rememberUpdatedState(detents)
    BoxWithConstraints(
        modifier
            .height(height)
            .semantics {
                progressBarRangeInfo = ProgressBarRangeInfo(
                    display, valueRange,
                )
                if (enabled) {
                    setProgress { target ->
                        changeNow(
                            target.coerceIn(
                                valueRange.start,
                                valueRange.endInclusive,
                            ),
                        )
                        finishedNow?.invoke()
                        true
                    }
                }
            }
            .pointerInput(enabled) {
                if (!enabled) return@pointerInput
                val thumbHalfPx = with(density) { 19.dp.toPx() }
                val axisSlopPx = with(density) { 4.dp.toPx() }
                fun valueAt(x: Float): Float {
                    val usable = (size.width - thumbHalfPx * 2f)
                        .coerceAtLeast(1f)
                    val f = ((x - thumbHalfPx) / usable)
                        .coerceIn(0f, 1f)
                    val range = rangeNow
                    var v = range.start +
                        f * (range.endInclusive - range.start)
                    val detentSpan =
                        (range.endInclusive - range.start) * 0.025f
                    for (d in detentsNow) {
                        if (abs(v - d) <= detentSpan) {
                            v = d
                            break
                        }
                    }
                    return v.coerceIn(
                        range.start, range.endInclusive,
                    )
                }
                awaitPointerEventScope {
                    while (true) {
                        val down = awaitPointerEvent().changes
                            .firstOrNull { it.changedToDown() }
                            ?: continue
                        var locked = false
                        var yielded = false
                        var lastDetent: Float? = null
                        var done = false
                        while (!done) {
                            val event = awaitPointerEvent()
                            val change = event.changes
                                .firstOrNull { it.id == down.id }
                            if (change == null) {
                                if (locked) finishedNow?.invoke()
                                dragValue = null
                                done = true
                            // 库无 OrCanceled 版扩展:
                            // IgnoreConsumed 版 previousPressed
                            // && !pressed,抬起/取消(哪怕已被
                            // 父级消费)都收尾;轻点定值仍只认
                            // 未消费的真抬起 changedToUp
                            } else if (
                                change.changedToUpIgnoreConsumed()
                            ) {
                                if (locked) {
                                    val v = valueAt(change.position.x)
                                    dragValue = v
                                    changeNow(v)
                                    change.consume()
                                    finishedNow?.invoke()
                                } else if (!yielded &&
                                    change.changedToUp()
                                ) {
                                    // 原地轻点：按点位定值
                                    val v = valueAt(change.position.x)
                                    dragValue = v
                                    changeNow(v)
                                    change.consume()
                                    finishedNow?.invoke()
                                }
                                dragValue = null
                                done = true
                            } else if (change.pressed && !yielded) {
                                val dx = change.position.x -
                                    down.position.x
                                val dy = change.position.y -
                                    down.position.y
                                if (!locked) {
                                    when {
                                        abs(dx) > axisSlopPx &&
                                            abs(dx) >= abs(dy) ->
                                            locked = true
                                        abs(dy) > axisSlopPx &&
                                            abs(dy) > abs(dx) ->
                                            yielded = true
                                    }
                                }
                                if (locked) {
                                    val v = valueAt(change.position.x)
                                    dragValue = v
                                    changeNow(v)
                                    change.consume()
                                    val hit = detentsNow
                                        .firstOrNull { it == v }
                                    if (hit != null &&
                                        hit != lastDetent
                                    ) {
                                        haptic.performHapticFeedback(
                                            HapticFeedbackType.LongPress,
                                        )
                                    }
                                    lastDetent = hit
                                }
                            }
                        }
                    }
                }
            },
        contentAlignment = Alignment.CenterStart,
    ) {
        val trackWidth = maxWidth
        val thumbTravel = (trackWidth - 38.dp)
            .coerceAtLeast(0.dp)
        // 未激活轨（抬高对比，不再近透明 ButtonBg）
        Box(
            Modifier.fillMaxWidth().height(trackHeight)
                .clip(MochiCapsule)
                .background(
                    if (enabled) {
                        inactiveTrack
                    } else {
                        inactiveTrack.copy(alpha = 0.4f)
                    },
                ),
        )
        // 激活填充：单极从左起，双极从原点起
        val fillStartFrac = originFraction
            ?.let { minOf(it, fraction) } ?: 0f
        val fillEndFrac = originFraction
            ?.let { maxOf(it, fraction) } ?: fraction
        if (fillEndFrac > fillStartFrac) {
            Box(
                Modifier
                    .offset(
                        x = 19.dp + thumbTravel * fillStartFrac,
                    )
                    .width(
                        (thumbTravel *
                            (fillEndFrac - fillStartFrac))
                            .coerceAtLeast(trackHeight),
                    )
                    .height(trackHeight)
                    .clip(MochiCapsule)
                    .background(
                        if (enabled) {
                            activeTrack
                        } else {
                            Win.TextDisabled
                        },
                    ),
            )
        }
        // 原点刻度（双极中心线，2dp 竖条非圆点）
        if (originFraction != null) {
            Box(
                Modifier
                    .offset(
                        x = 19.dp + thumbTravel * originFraction -
                            1.dp,
                    )
                    .width(2.dp)
                    .height(trackHeight + 6.dp)
                    .background(Win.TextDim),
            )
        }
        // 拇指 38x24 白胶囊，绝对跟随手指
        Box(
            Modifier
                .offset(x = thumbTravel * fraction)
                .width(38.dp)
                .height(24.dp)
                .clip(MochiCapsule)
                .background(
                    if (enabled) {
                        thumbColor
                    } else {
                        thumbColor.copy(alpha = 0.55f)
                    },
                )
                .background(
                    // 拇指描边靠内衬色阶：浅底上白拇指可辨
                    Win.TextDim.copy(alpha = 0.18f),
                    MochiCapsule,
                ),
        )
    }
}

/** 滑杆行：标题+数值+滑杆，拖动实时回调。 */
@Composable
internal fun Ui2SliderRow(
    title: String,
    valueText: String,
    value: Float,
    range: ClosedFloatingPointRange<Float>,
    enabled: Boolean = true,
    onValueChangeFinished: (() -> Unit)? = null,
    onValueChange: (Float) -> Unit,
) {
    val onDark = LocalUi2OnDarkCard.current
    Column(Modifier.fillMaxWidth().padding(vertical = 4.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text(
                title,
                color = if (onDark) Color.White else Win.TextMain,
                fontSize = 15.sp,
                fontWeight = FontWeight.SemiBold, maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.weight(1f))
            Spacer(Modifier.width(8.dp))
            Text(
                valueText,
                color = if (onDark) {
                    Color.White.copy(alpha = 0.85f)
                } else {
                    Win.TextDim
                },
                fontSize = 13.sp,
                maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
        Ui2Slider(
            value = value.coerceIn(range.start, range.endInclusive),
            onValueChange = onValueChange,
            modifier = Modifier.fillMaxWidth().semantics {
                contentDescription = "$title，当前 $valueText"
            },
            enabled = enabled,
            valueRange = range,
            onValueChangeFinished = onValueChangeFinished,
            activeTrack = Win.Accent,
            inactiveTrack = if (onDark) {
                Color.White.copy(alpha = 0.50f)
            } else {
                Win.TextDim.copy(alpha = 0.45f)
            },
        )
    }
}

/** 全 UI2 展开/收起同一规格：从触发处长出、收回原处，
 *  不再各面板自定裸时长。进 260 / 出 200，淡入略快于高度。 */
/**
 * 动画总闸（同 iOS UI2Motion.resolve）：优雅动画关
 * 或系统减动效（动画时长缩放=0）→ 瞬时到位。
 * 旧版只有按压/入场/窗口走闸，展开/状态行/歌词/
 * 开始菜单无视开关照样动，与设置文案不符。
 */
@Composable
internal fun ui2MotionEnabled(): Boolean =
    DesktopStore.config.elegantMotion &&
        !ci.kz.kotiya.midiplayer.rememberReduceMotion()

internal object Ui2Motion {
    // 弹簧曲线（可打断且速度连续）：展开 stiffness 380
    // damping 0.9 约 280ms 到位微过冲；收起 520/0.95
    // 约 200ms。旧 tween 中途反向速度突变、显僵。
    val Expand = spring<androidx.compose.ui.unit.IntSize>(
        dampingRatio = 0.9f, stiffness = 380f,
    )
    val Shrink = spring<androidx.compose.ui.unit.IntSize>(
        dampingRatio = 0.95f, stiffness = 520f,
    )
    val FadeIn = spring<Float>(
        dampingRatio = 1f, stiffness = 380f,
    )
    val FadeOut = spring<Float>(
        dampingRatio = 1f, stiffness = 520f,
    )
    const val EnterMs = 280
    const val ExitMs = 200
}

/** 分区标题：粗标题+右侧状态摘要。编号只是装饰小字，
 *  不再渲染（参数保留兼容既有调用）。 */
@Composable
internal fun Ui2SectionHeader(
    number: String,
    title: String,
    summary: String? = null,
) {
    val onDark = LocalUi2OnDarkCard.current
    Row(verticalAlignment = Alignment.CenterVertically) {
        Text(
            title,
            color = if (onDark) Color.White else Win.TextMain,
            fontSize = 17.sp,
            fontWeight = FontWeight.Bold, maxLines = 1,
            overflow = TextOverflow.Ellipsis,
            modifier = Modifier.weight(1f, fill = false))
        if (summary != null) {
            Spacer(Modifier.width(8.dp))
            Text(
                summary,
                color = if (onDark) {
                    Color.White.copy(alpha = 0.75f)
                } else {
                    Win.TextDim
                },
                fontSize = 12.sp,
                maxLines = 1, overflow = TextOverflow.Ellipsis,
                modifier = Modifier.weight(1f))
        }
    }
}

/** 手机模块头一行：标题 + 右侧动作/摘要（同组
 *  间距 TitleGap 8）。列表页模块分组用，不套卡
 *  避免容器套容器；卡组页用 [PhoneModule]。 */
@Composable
internal fun PhoneModuleHeader(
    title: String,
    modifier: Modifier = Modifier,
    summary: String? = null,
    action: (@Composable () -> Unit)? = null,
) {
    Row(
        modifier.fillMaxWidth(),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(
            title, color = Win.TextMain, fontSize = 17.sp,
            fontWeight = FontWeight.Bold, maxLines = 1,
            overflow = TextOverflow.Ellipsis,
            modifier = Modifier.weight(1f, fill = false),
        )
        if (summary != null) {
            Spacer(Modifier.width(ShellTokens.TitleGap))
            Text(
                summary, color = Win.TextDim, fontSize = 12.sp,
                maxLines = 1, overflow = TextOverflow.Ellipsis,
            )
        }
        if (action != null) {
            Spacer(Modifier.width(ShellTokens.TitleGap))
            action()
        }
    }
}

/** 手机模块卡：模块头一行（标题+动作）+ 内容区，
 *  内距 CardPadding 16、头与内容 TitleGap 8；
 *  页边 24 / 卡间 16 由页面骨架给。纯色实底
 *  （Ui2Card，深色顶部高光保留）。只包裸内容，
 *  已是卡片组的内容用 [PhoneModuleHeader] 分组。 */
@Composable
internal fun PhoneModule(
    title: String,
    modifier: Modifier = Modifier,
    summary: String? = null,
    action: (@Composable () -> Unit)? = null,
    content: @Composable () -> Unit,
) {
    Ui2Card(modifier.fillMaxWidth()) {
        PhoneModuleHeader(title, summary = summary, action = action)
        Spacer(Modifier.height(ShellTokens.TitleGap))
        content()
    }
}

/** 展开/收起动画容器（步骤卡内容）。 */
@Composable
internal fun Ui2Expand(expanded: Boolean, content: @Composable () -> Unit) {
    val motion = ui2MotionEnabled()
    AnimatedVisibility(
        visible = expanded,
        enter = if (motion) {
            expandVertically(
                Ui2Motion.Expand, expandFrom = Alignment.Top,
            ) + fadeIn(Ui2Motion.FadeIn)
        } else {
            EnterTransition.None
        },
        exit = if (motion) {
            shrinkVertically(
                Ui2Motion.Shrink, shrinkTowards = Alignment.Top,
            ) + fadeOut(Ui2Motion.FadeOut)
        } else {
            ExitTransition.None
        },
    ) {
        Column { content() }
    }
}

/** 状态行：MochiSurface 换芯，成功/错误配色与淡入展开不变，
 *  读屏 liveRegion（错误 assertive、状态 polite）原样保留。 */
@Composable
internal fun Ui2StatusLine(text: String, isError: Boolean = false) {
    val motion = ui2MotionEnabled()
    AnimatedVisibility(
        visible = text.isNotBlank(),
        // 高度展开+淡入同步，不再整行突然插入顶走下方内容；
        // 动画总闸关时瞬时出现/消失
        enter = if (motion) {
            expandVertically(
                Ui2Motion.Expand, expandFrom = Alignment.Top,
            ) + fadeIn(Ui2Motion.FadeIn)
        } else {
            EnterTransition.None
        },
        exit = if (motion) {
            shrinkVertically(
                Ui2Motion.Shrink, shrinkTowards = Alignment.Top,
            ) + fadeOut(Ui2Motion.FadeOut)
        } else {
            ExitTransition.None
        },
    ) {
        MochiSurface(
            modifier = Modifier.fillMaxWidth()
                .semantics(mergeDescendants = true) {
                    liveRegion = if (isError) {
                        LiveRegionMode.Assertive
                    } else {
                        LiveRegionMode.Polite
                    }
                    contentDescription = when {
                        text.isBlank() -> ""
                        isError -> "错误：$text"
                        else -> "状态：$text"
                    }
                },
            shape = Ui2.InnerRadius,
            color = if (isError) {
                if (Win.isDark) {
                    Color(0xFF5B1F2A).copy(alpha = 0.92f)
                } else {
                    Color(0xFFF6E3DE).copy(alpha = 0.96f)
                }
            } else {
                Ui2.CardFillSoft
            },
            contentColor = if (isError) {
                Win.Danger
            } else {
                Win.TextMain
            },
        ) {
            Text(
                text,
                color = if (isError) Win.Danger else Win.TextMain,
                fontSize = 13.sp,
                modifier = Modifier.fillMaxWidth()
                    .padding(
                        horizontal = ShellTokens.CardPadding,
                        vertical = 12.dp,
                    ),
            )
        }
    }
}

/** 统一空态：MochiEmptyState 换芯（标题+一句指引居中、
 *  模糊淡入由库给），可选真动作保留在空态下方居中；
 *  读屏按 polite 播报。签名与旧版一致。 */
@Composable
internal fun Ui2EmptyState(
    title: String,
    hint: String? = null,
    actionText: String? = null,
    onAction: (() -> Unit)? = null,
) {
    Column(
        Modifier.fillMaxWidth()
            // 父级已给页边距：横 0 防双叠，竖 16
            .padding(vertical = ShellTokens.Gap)
            // 空态暖色底（与卡片同暖调，不吃 Monet 灰）
            .background(Ui2.CardFillSoft, Ui2.InnerRadius)
            .padding(vertical = ShellTokens.TitleGap),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        MochiEmptyState(
            title = title,
            message = hint,
            modifier = Modifier.semantics {
                liveRegion = LiveRegionMode.Polite
                contentDescription =
                    if (hint.isNullOrBlank()) title else "$title。$hint"
            },
        )
        if (actionText != null && onAction != null) {
            Spacer(Modifier.height(16.dp))
            Ui2GhostButton(actionText) { onAction() }
        }
    }
}

/** 入场交错：alpha+上移+微缩放，index 决定延迟档；
 *  优雅动画关时直接到位，不强塞入场动画。 */
@Composable
internal fun Modifier.ui2Enter(index: Int): Modifier {
    val elegant = ui2MotionEnabled()
    var shown = remember {
        androidx.compose.runtime.mutableStateOf(!elegant)
    }
    androidx.compose.runtime.LaunchedEffect(Unit) { shown.value = true }
    val progress by animateFloatAsState(
        if (shown.value) 1f else 0f,
        if (elegant) {
            tween(
                durationMillis = 340,
                delayMillis = 60 + index.coerceIn(0, 8) * 55,
                easing = FastOutSlowInEasing,
            )
        } else {
            snap()
        },
        label = "ui2Enter",
    )
    return this.graphicsLayer {
        alpha = progress
        translationY = (1f - progress) * 26f
        val s = 0.99f + 0.01f * progress
        scaleX = s
        scaleY = s
    }
}
