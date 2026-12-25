package ci.kz.kotiya.midiplayer.ui2.shell

import androidx.compose.animation.core.FastOutSlowInEasing
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.snap
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.hoverable
import androidx.compose.foundation.gestures.detectDragGestures
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsHoveredAsState
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.TransformOrigin
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import ci.kz.kotiya.midiplayer.DesktopStore
import kotlin.math.pow
import kotlin.math.roundToInt

/**
 * 玻璃窗口框：标题栏拖动、四边+四角自由缩放（可见细边 +
 * 大抓取区、最小尺寸、边缘吸附）、左上 Mac 红绿灯、双击最大化。
 * 最小化走 Mac Genie 式吸入 Dock 动画，还原反向飞出；
 * 关闭只做短促缩放淡出。全屏关闭冻结最后一帧几何，避免
 * close() 同步清 maximized 后窗口先跳回小尺寸再消失而抽搐。
 * 非聚焦压暗且底色加深保对比度。
 * 内容由调用方注入，本框不含任何摆设按钮。
 */
@Composable
fun Win2Frame(
    kind: Win2Kind,
    state: Win2State,
    focused: Boolean,
    desktopWidthDp: Float,
    desktopHeightDp: Float,
    ambient: AmbientLayer,
    manager: Win2Manager,
    content: @Composable () -> Unit,
) {
    val density = LocalDensity.current
    // 缩放抓取环在玻璃外 14dp：八向手柄是外层 Box 的子级、
    // 主要落在窗口外，不压内容。最大化视觉边距 14dp、底边贴
    // Dock 安全线，矮屏/竖屏不再按固定 0.86 高浪费或被 Dock 遮。
    val ringDp = 14f
    val bottomLimit = Win2Manager.bottomLimit(desktopHeightDp)
    val minWFrac = if (desktopWidthDp > 0f) {
        (kind.minWidthDp / desktopWidthDp).coerceAtMost(1f)
    } else {
        0.3f
    }
    val minHFrac = if (desktopHeightDp > 0f) {
        (kind.minHeightDp / desktopHeightDp).coerceAtMost(bottomLimit)
    } else {
        0.3f
    }
    val rect = if (state.maximized) {
        if (desktopWidthDp > 0f && desktopHeightDp > 0f) {
            // 最大化边距与页面边距同口径 20（抓取环仍 14，
            // 在玻璃外不占内容）；底边贴 Dock 安全线。
            val marginDp = ShellTokens.PageMargin.value
            Win2Rect(
                marginDp / desktopWidthDp,
                marginDp / desktopHeightDp,
                (desktopWidthDp - marginDp * 2f) / desktopWidthDp,
                bottomLimit - marginDp / desktopHeightDp,
            )
        } else {
            Win2Rect(0.01f, 0.01f, 0.98f, 0.86f)
        }
    } else {
        // 显示层归一：恢复的旧布局/旋转后的相对坐标即使小于最小
        // 尺寸或压进 Dock 区，画面也守最小尺寸与安全线（不改存档，
        // 用户一拖动 move() 才把归一结果写回）。
        state.rect.clamped(minWFrac, minHFrac, bottomLimit)
    }
    var dragging by remember(kind) { mutableStateOf(false) }
    var resizing by remember(kind) { mutableStateOf(false) }
    var resizeStartRect by remember(kind) { mutableStateOf(rect) }
    var resizeTotalX by remember(kind) { mutableStateOf(0f) }
    var resizeTotalY by remember(kind) { mutableStateOf(0f) }
    val visible = state.open && !state.minimized
    var lastHideMode by remember(kind) {
        mutableStateOf(WindowHideMode.CLOSE)
    }
    // 同步判定退场类型，首帧就用对曲线，不等副作用更新后再换 spec。
    val hideMode = when {
        state.minimized -> WindowHideMode.MINIMIZE
        !state.open -> WindowHideMode.CLOSE
        else -> lastHideMode
    }
    var lastVisibleRect by remember(kind) { mutableStateOf(rect) }
    var lastVisibleMaximized by remember(kind) {
        mutableStateOf(state.maximized)
    }
    LaunchedEffect(hideMode, visible) {
        if (!visible) lastHideMode = hideMode
    }
    LaunchedEffect(visible, rect, state.maximized) {
        if (visible) {
            lastVisibleRect = rect
            lastVisibleMaximized = state.maximized
        }
    }
    // 关闭/最小化期间冻结最后一帧几何。尤其全屏关闭时 manager
    // 会同步清 maximized，若直接用新 rect，窗口会先缩回普通尺寸
    // 再淡出；冻结后只做 transform，整段动画连贯不抽搐。
    val targetRect = if (visible) rect else lastVisibleRect
    val effectiveMaximized =
        if (visible) state.maximized else lastVisibleMaximized
    // 非拖拽几何四边共用同一条无回弹曲线：最大化/还原/吸附
    // 同步到位，不再各边弹簧相位不同导致内容抖动。拖拽直跟手，
    // 优雅动画关则直接到位。
    val geometrySpec = if (
        DesktopStore.config.elegantMotion && !dragging && !resizing
    ) {
        tween<Float>(durationMillis = 320, easing = FastOutSlowInEasing)
    } else {
        snap<Float>()
    }
    val animX by animateFloatAsState(
        targetRect.x, animationSpec = geometrySpec, label = "winX",
    )
    val animY by animateFloatAsState(
        targetRect.y, animationSpec = geometrySpec, label = "winY",
    )
    val animW by animateFloatAsState(
        targetRect.w, animationSpec = geometrySpec, label = "winW",
    )
    val animH by animateFloatAsState(
        targetRect.h, animationSpec = geometrySpec, label = "winH",
    )
    val visibilityProgress by animateFloatAsState(
        targetValue = if (visible) 1f else 0f,
        animationSpec = if (DesktopStore.config.elegantMotion) {
            tween(
                // 打开/还原都从 Dock 飞出（380），最小化吸回
                // Dock（430），关闭原地收起（240）：从哪进
                // 从哪出，进出时长同量级不抽搐。
                durationMillis = when {
                    visible -> 380
                    hideMode == WindowHideMode.MINIMIZE -> 430
                    else -> 240
                },
                easing = FastOutSlowInEasing,
            )
        } else {
            snap()
        },
        label = "winVisibility",
    )
    val displayRect = Win2Rect(animX, animY, animW, animH)
    val widthDp = (displayRect.w * desktopWidthDp).dp
    val heightDp = (displayRect.h * desktopHeightDp).dp
    val elevation by animateFloatAsState(
        targetValue = if (focused) 24f else 8f,
        animationSpec = tween(200, easing = FastOutSlowInEasing),
        label = "winElevation",
    )
    if (!visible && visibilityProgress <= 0.001f) return
    val hideT = (1f - visibilityProgress).coerceIn(0f, 1f)
    val genie = visible || hideMode == WindowHideMode.MINIMIZE
    val windowCenterXDp =
        (displayRect.x + displayRect.w / 2f) * desktopWidthDp
    val windowBottomDp =
        (displayRect.y + displayRect.h) * desktopHeightDp
    val dockCenterYDp = desktopHeightDp -
        ShellTokens.DockBottomMargin.value -
        ShellTokens.DockHeight.value / 2f
    Box(
        Modifier
            .offset {
                IntOffset(
                    ((displayRect.x * desktopWidthDp - ringDp) *
                        density.density).roundToInt(),
                    ((displayRect.y * desktopHeightDp - ringDp) *
                        density.density).roundToInt(),
                )
            }
            .size(
                widthDp + (ringDp * 2f).dp,
                heightDp + (ringDp * 2f).dp,
            )
            .graphicsLayer {
                // Mac Genie：以底边中心为锚，横向收窄、纵向压扁、
                // 轻微后仰，同时飞向 Dock 中心；还原时同一曲线反放。
                // 关闭则只在原地轻缩淡出，全屏也不会跳尺寸。
                transformOrigin = if (genie) {
                    TransformOrigin(0.5f, 1f)
                } else {
                    TransformOrigin.Center
                }
                if (genie) {
                    val bend = hideT.pow(1.25f)
                    scaleX = lerp(1f, 0.16f, bend)
                    scaleY = lerp(1f, 0.035f, bend)
                    translationX = (desktopWidthDp / 2f -
                        windowCenterXDp) * bend * density.density
                    translationY = (dockCenterYDp - windowBottomDp) *
                        bend * density.density
                    rotationX = -14f * bend
                    cameraDistance = 18f * density.density
                    alpha = ((visibilityProgress - 0.06f) / 0.94f)
                        .coerceIn(0f, 1f)
                } else {
                    val scale = lerp(1f, 0.96f, hideT)
                    scaleX = scale
                    scaleY = scale
                    translationY = 8f * hideT * density.density
                    alpha = visibilityProgress
                }
            },
    ) {
        Box(
            Modifier
                .padding(ringDp.dp)
                .fillMaxSize()
                .shadow(elevation.dp, RoundedCornerShape(ShellTokens.WindowCorner))
                .clip(RoundedCornerShape(ShellTokens.WindowCorner))
                .windowGlassBlur(ambient, ShellTokens.WindowCorner.value) { dragging }
                .background(
                    ShellTokens.GlassTint.copy(
                        alpha = if (focused) {
                            ShellTokens.GlassTintAlphaFocused
                        } else {
                            ShellTokens.GlassTintAlphaUnfocused
                        },
                    ),
                )
                .border(
                    0.5.dp,
                    if (focused) ShellTokens.GlassBorder else ShellTokens.GlassBorder.copy(alpha = 0.08f),
                    RoundedCornerShape(ShellTokens.WindowCorner),
                )
                .pointerInput(kind) {
                    detectTapGestures(onPress = {
                        manager.focus(kind)
                        tryAwaitRelease()
                    })
                },
        ) {
            Column(Modifier.fillMaxSize()) {
                // 标题栏：拖动移动、双击最大化
                Row(
                    Modifier
                        .fillMaxWidth()
                        .height(ShellTokens.TitleBarHeight)
                        .pointerInput(kind, effectiveMaximized) {
                            if (effectiveMaximized) return@pointerInput
                            detectDragGestures(
                                onDragStart = {
                                    dragging = true
                                    manager.focus(kind)
                                },
                                onDragEnd = {
                                    dragging = false
                                    manager.snapWindow(kind)
                                    manager.commitLayout()
                                },
                                onDragCancel = {
                                    dragging = false
                                    manager.commitLayout()
                                },
                            ) { change, drag ->
                                change.consume()
                                val cur = manager.state(kind).rect
                                val dx = drag.x / density.density / desktopWidthDp
                                val dy = drag.y / density.density / desktopHeightDp
                                manager.move(
                                    kind,
                                    cur.copy(x = cur.x + dx, y = cur.y + dy)
                                        .clamped(minWFrac, minHFrac, bottomLimit),
                                )
                            }
                        }
                        .pointerInput(kind) {
                            detectTapGestures(onDoubleTap = { manager.toggleMaximize(kind) })
                        }
                        .padding(start = 4.dp, end = ShellTokens.PageMargin),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    TrafficLights(
                        kind = kind,
                        maximized = effectiveMaximized,
                        onClose = { manager.close(kind) },
                        onMinimize = { manager.minimize(kind) },
                        onMaximize = { manager.toggleMaximize(kind) },
                    )
                    Spacer(Modifier.width(10.dp))
                    Text(
                        kind.title,
                        color = if (focused) ShellTokens.TextPrimary else ShellTokens.TextSecondary,
                        fontSize = 16.sp,
                        fontWeight = FontWeight.Bold,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.weight(1f),
                    )
                }
                Box(
                    Modifier
                        .fillMaxWidth()
                        .height(0.5.dp)
                        .background(ShellTokens.TextPrimary.copy(alpha = 0.10f)),
                )
                // 矮窗兜底：设计高面板（编辑器固定堆叠）窗高
                // 不足时定高滚动，底部可达不被裁；结构恒定
                // 只切 enabled，拖动缩放跨阈值不重建内容、
                // 不丢编辑状态。正常高时内层=视口高零滚动。
                val designHeightDp =
                    ShellTokens.designContentHeightDp(kind)
                if (designHeightDp > 0f) {
                    val contentHeightDp = heightDp.value -
                        ShellTokens.TitleBarHeight.value - 0.5f
                    Box(
                        Modifier.fillMaxSize().verticalScroll(
                            rememberScrollState(),
                            enabled = contentHeightDp < designHeightDp,
                        ),
                    ) {
                        Box(
                            Modifier.fillMaxWidth().height(
                                maxOf(contentHeightDp, designHeightDp).dp,
                            ),
                        ) { content() }
                    }
                } else {
                    Box(Modifier.fillMaxSize()) { content() }
                }
            }
        }
            // 四边+四角缩放：细边指示 + 玻璃外抓取环，吸附与最小尺寸。
            if (visible && !effectiveMaximized) {
                val onResize: (ResizeEdge, Float, Float, Boolean) -> Unit =
                    { edge, totalXPx, totalYPx, finished ->
                        if (finished) {
                            resizing = false
                            dragging = false
                            manager.commitLayout()
                        } else {
                            val dx = totalXPx / density.density / desktopWidthDp
                            val dy = totalYPx / density.density / desktopHeightDp
                            manager.move(
                                kind,
                                resizedRect(
                                    start = resizeStartRect,
                                    edge = edge,
                                    dx = dx,
                                    dy = dy,
                                    minW = minWFrac,
                                    minH = minHFrac,
                                    desktopWidthDp = desktopWidthDp,
                                    desktopHeightDp = desktopHeightDp,
                                    bottomLimit = bottomLimit,
                                ),
                            )
                        }
                    }
                for (edge in ResizeEdge.entries) {
                    ResizeHandle(
                        edge = edge,
                        active = resizing,
                        onStart = {
                            resizing = true
                            dragging = true
                            resizeStartRect = rect
                            resizeTotalX = 0f
                            resizeTotalY = 0f
                            manager.focus(kind)
                        },
                        onDrag = { dragX, dragY ->
                            resizeTotalX += dragX
                            resizeTotalY += dragY
                            onResize(edge, resizeTotalX, resizeTotalY, false)
                        },
                        onEnd = { onResize(edge, resizeTotalX, resizeTotalY, true) },
                    )
                }
            }
        if (!visible) {
            // 退场动画期间吞掉点按，防关闭/最小化途中误触内容。
            Box(
                Modifier
                    .fillMaxSize()
                    .clickable(
                        interactionSource = remember {
                            MutableInteractionSource()
                        },
                        indication = null,
                    ) {},
            )
        }
    }
}

private enum class WindowHideMode { CLOSE, MINIMIZE }

private fun lerp(start: Float, end: Float, fraction: Float): Float =
    start + (end - start) * fraction.coerceIn(0f, 1f)

@Composable
private fun TrafficLights(
    kind: Win2Kind,
    maximized: Boolean,
    onClose: () -> Unit,
    onMinimize: () -> Unit,
    onMaximize: () -> Unit,
) {
    val groupInteraction = remember(kind) { MutableInteractionSource() }
    val hovered by groupInteraction.collectIsHoveredAsState()
    Row(
        Modifier.hoverable(groupInteraction),
        horizontalArrangement = androidx.compose.foundation.layout.Arrangement.spacedBy(2.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        TrafficLight(
            description = "关闭 ${kind.title}",
            color = Color(0xFFFF5F57),
            symbol = "×",
            showSymbol = hovered,
            onClick = onClose,
        )
        TrafficLight(
            description = "最小化 ${kind.title}",
            color = Color(0xFFFEBC2E),
            symbol = "−",
            showSymbol = hovered,
            onClick = onMinimize,
        )
        TrafficLight(
            description = if (maximized) "还原 ${kind.title}" else "最大化 ${kind.title}",
            color = Color(0xFF28C840),
            symbol = if (maximized) "−" else "+",
            showSymbol = hovered,
            onClick = onMaximize,
        )
    }
}

@Composable
private fun TrafficLight(
    description: String,
    color: Color,
    symbol: String,
    showSymbol: Boolean,
    onClick: () -> Unit,
) {
    val interaction = remember(description) { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val hovered by interaction.collectIsHoveredAsState()
    val scale by animateFloatAsState(
        targetValue = if (pressed) 0.82f else 1f,
        animationSpec = spring(dampingRatio = 0.6f, stiffness = 600f),
        label = "trafficScale",
    )
    // 触控区 20x48（标题栏高 48 满高），可见圆点 13dp、
    // 中心距 22dp、点间隙 9dp，Mac 式成簇。严禁为凑
    // 48dp 触控宽把布局宽拉大：夜间批曾拉到 36，三颗
    // 中心距变 38dp 直接散开（用户真机指出），已回退定版。
    Box(
        Modifier
            .size(width = 20.dp, height = 48.dp)
            .hoverable(interaction)
            .semantics(mergeDescendants = true) {
                contentDescription = description
            }
            .clickable(
                interactionSource = interaction,
                indication = null,
                role = Role.Button,
            ) { onClick() },
        contentAlignment = Alignment.Center,
    ) {
        Box(
            Modifier
                .size(13.dp)
                .graphicsLayer { scaleX = scale; scaleY = scale }
                .clip(CircleShape)
                .background(if (pressed) color.copy(alpha = 0.72f) else color)
                .border(0.5.dp, Color.Black.copy(alpha = 0.22f), CircleShape),
            contentAlignment = Alignment.Center,
        ) {
            if (showSymbol || hovered || pressed) {
                Text(
                    symbol,
                    color = Color.Black.copy(alpha = 0.62f),
                    fontSize = 10.sp,
                    fontWeight = FontWeight.Bold,
                )
            }
        }
    }
}

private enum class ResizeEdge {
    LEFT, RIGHT, TOP, BOTTOM, TOP_LEFT, TOP_RIGHT, BOTTOM_LEFT, BOTTOM_RIGHT
}

@Composable
private fun androidx.compose.foundation.layout.BoxScope.ResizeHandle(
    edge: ResizeEdge,
    active: Boolean,
    onStart: () -> Unit,
    onDrag: (Float, Float) -> Unit,
    onEnd: () -> Unit,
) {
    val modifier = when (edge) {
        // 手柄宽 22dp，其中 14dp 在玻璃外的抓取环、仅 8dp 压窗边；
        // 角手柄同为 22dp（旧 30dp 压进玻璃 16dp，左上角正盖
        // 红绿灯关闭钮左半、底角盖内容边缘钮），只压玻璃角 8dp，
        // 可见圆点与边缘控件都不再被缩放手势抢命中。
        ResizeEdge.LEFT -> Modifier
            .align(Alignment.CenterStart)
            .fillMaxHeight()
            .width(22.dp)
            .padding(vertical = 24.dp)
        ResizeEdge.RIGHT -> Modifier
            .align(Alignment.CenterEnd)
            .fillMaxHeight()
            .width(22.dp)
            .padding(vertical = 24.dp)
        ResizeEdge.TOP -> Modifier
            .align(Alignment.TopCenter)
            .fillMaxWidth()
            .height(22.dp)
            .padding(horizontal = 24.dp)
        ResizeEdge.BOTTOM -> Modifier
            .align(Alignment.BottomCenter)
            .fillMaxWidth()
            .height(22.dp)
            .padding(horizontal = 24.dp)
        ResizeEdge.TOP_LEFT -> Modifier.align(Alignment.TopStart).size(22.dp)
        ResizeEdge.TOP_RIGHT -> Modifier.align(Alignment.TopEnd).size(22.dp)
        ResizeEdge.BOTTOM_LEFT -> Modifier.align(Alignment.BottomStart).size(22.dp)
        ResizeEdge.BOTTOM_RIGHT -> Modifier.align(Alignment.BottomEnd).size(22.dp)
    }
    val edgeName = when (edge) {
        ResizeEdge.LEFT -> "左边缘"
        ResizeEdge.RIGHT -> "右边缘"
        ResizeEdge.TOP -> "上边缘"
        ResizeEdge.BOTTOM -> "下边缘"
        ResizeEdge.TOP_LEFT -> "左上角"
        ResizeEdge.TOP_RIGHT -> "右上角"
        ResizeEdge.BOTTOM_LEFT -> "左下角"
        ResizeEdge.BOTTOM_RIGHT -> "右下角"
    }
    Box(
        modifier
            .semantics {
                contentDescription = "缩放窗口，$edgeName"
                stateDescription = "拖动缩放"
            }
            .pointerInput(edge) {
                detectDragGestures(
                    onDragStart = { onStart() },
                    onDragEnd = { onEnd() },
                    onDragCancel = { onEnd() },
                ) { change, drag ->
                    change.consume()
                    onDrag(drag.x, drag.y)
                }
            },
        contentAlignment = Alignment.Center,
    ) {
        // 可见细边/角标：平时低调，缩放中提亮。
        val lineColor = ShellTokens.TextPrimary.copy(alpha = if (active) 0.55f else 0.20f)
        when (edge) {
            ResizeEdge.LEFT, ResizeEdge.RIGHT -> Box(
                Modifier.size(width = 2.dp, height = 44.dp)
                    .background(lineColor, RoundedCornerShape(1.dp)),
            )
            ResizeEdge.TOP, ResizeEdge.BOTTOM -> Box(
                Modifier.size(width = 44.dp, height = 2.dp)
                    .background(lineColor, RoundedCornerShape(1.dp)),
            )
            // 四角不画方块角标：只留不可见抓取区，八向缩放照常
            else -> Unit
        }
    }
}

private fun resizedRect(
    start: Win2Rect,
    edge: ResizeEdge,
    dx: Float,
    dy: Float,
    minW: Float,
    minH: Float,
    desktopWidthDp: Float,
    desktopHeightDp: Float,
    bottomLimit: Float = 1f,
): Win2Rect {
    var left = start.x
    var top = start.y
    var right = start.x + start.w
    var bottom = start.y + start.h
    val movesLeft = edge in setOf(
        ResizeEdge.LEFT, ResizeEdge.TOP_LEFT, ResizeEdge.BOTTOM_LEFT,
    )
    val movesRight = edge in setOf(
        ResizeEdge.RIGHT, ResizeEdge.TOP_RIGHT, ResizeEdge.BOTTOM_RIGHT,
    )
    val movesTop = edge in setOf(
        ResizeEdge.TOP, ResizeEdge.TOP_LEFT, ResizeEdge.TOP_RIGHT,
    )
    val movesBottom = edge in setOf(
        ResizeEdge.BOTTOM, ResizeEdge.BOTTOM_LEFT, ResizeEdge.BOTTOM_RIGHT,
    )
    // 窄屏最小宽可超过屏宽：先把 min 夹到桌面内，coerce 区间永不为空
    val mw = minW.coerceIn(0.05f, 1f)
    val mh = minH.coerceIn(0.05f, bottomLimit.coerceIn(0.2f, 1f))
    if (movesLeft) left = (start.x + dx).coerceIn(0f, (right - mw).coerceAtLeast(0f))
    if (movesRight) right = (start.x + start.w + dx)
        .coerceIn((left + mw).coerceAtMost(1f), 1f)
    if (movesTop) top = (start.y + dy).coerceIn(0f, (bottom - mh).coerceAtLeast(0f))
    if (movesBottom) bottom = (start.y + start.h + dy)
        .coerceIn((top + mh).coerceAtMost(bottomLimit), bottomLimit)

    // 吸附：屏幕边距（与默认平铺同口径）、1/3·1/2·2/3 分栏线、
    // Dock 安全线，14dp 内吸住，缩放后能与邻窗严丝合缝平铺。
    val snapX = if (desktopWidthDp > 0f) 14f / desktopWidthDp else 0.01f
    val snapY = if (desktopHeightDp > 0f) 14f / desktopHeightDp else 0.01f
    val marginX = if (desktopWidthDp > 0f) {
        ShellTokens.PageMargin.value / desktopWidthDp
    } else {
        0.018f
    }
    val marginY = if (desktopHeightDp > 0f) {
        ShellTokens.PageMargin.value / desktopHeightDp
    } else {
        0.03f
    }
    fun snap(value: Float, targets: List<Float>, threshold: Float): Float =
        targets.minByOrNull { kotlin.math.abs(value - it) }
            ?.takeIf { kotlin.math.abs(value - it) <= threshold } ?: value
    if (movesLeft) left = snap(left, listOf(marginX, 1f / 3f, 0.5f, 2f / 3f), snapX)
        .coerceIn(0f, (right - mw).coerceAtLeast(0f))
    if (movesRight) right = snap(
        right, listOf(1f / 3f, 0.5f, 2f / 3f, 1f - marginX), snapX,
    ).coerceIn((left + mw).coerceAtMost(1f), 1f)
    if (movesTop) top = snap(top, listOf(marginY, 0.5f), snapY)
        .coerceIn(0f, (bottom - mh).coerceAtLeast(0f))
    if (movesBottom) bottom = snap(bottom, listOf(0.5f, bottomLimit), snapY)
        .coerceIn((top + mh).coerceAtMost(bottomLimit), bottomLimit)
    return Win2Rect(left, top, right - left, bottom - top)
        .clamped(mw, mh, bottomLimit)
}

/** 通用按压缩放（Dock/开始菜单/胶囊共用动画口径）。 */
@Composable
fun Modifier.pressScale(interaction: MutableInteractionSource): Modifier {
    val pressed by interaction.collectIsPressedAsState()
    val scale by animateFloatAsState(
        targetValue = if (pressed) 0.94f else 1f,
        animationSpec = if (DesktopStore.config.elegantMotion) {
            spring(dampingRatio = 0.6f, stiffness = 600f)
        } else {
            snap()
        },
        label = "pressScale",
    )
    return this.graphicsLayer { scaleX = scale; scaleY = scale }
}

val Dp.asFloat: Float get() = value
