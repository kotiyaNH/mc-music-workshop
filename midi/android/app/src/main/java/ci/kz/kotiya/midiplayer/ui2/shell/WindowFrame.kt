package ci.kz.kotiya.midiplayer.ui2.shell

import androidx.compose.animation.core.FastOutSlowInEasing
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.snap
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.hoverable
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
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.DisposableEffect
import androidx.compose.animation.core.spring
import androidx.compose.runtime.LaunchedEffect
import kotlinx.coroutines.launch
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.TransformOrigin
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.PointerEventType
import androidx.compose.ui.input.pointer.changedToDown
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.positionChange
import androidx.compose.ui.input.pointer.util.VelocityTracker
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import ui.feice.mochi.shape.MochiCapsule
import ui.feice.mochi.shape.MochiRoundedRectangle
import kotlin.math.pow
import kotlin.math.roundToInt
import ci.kz.kotiya.midiplayer.LocalWinVisible
import ci.kz.kotiya.midiplayer.ui2.scrollEdgeFadeVertical

/**
 * 玻璃窗口框：标题栏整条拖动、四边+四角自由缩放（可见细边 +
 * 大抓取区、最小尺寸、松手吸附）、左上红绿灯（纯色圆，
 * 无叉/最小化/最大化符号）、双击标题栏最大化。
 * 活动范围 = 屏幕 + 四周隐藏区（虚拟桌面）：可大部分拖出屏，
 * 屏内至少露 64dp、标题栏上出屏至少留 32dp，仍可抓回；
 * 拖动/缩放增量重基准（过冲当帧丢弃、反向即动、双轴独立），
 * 抓取先冻结当前显示几何，slop 位移补回，跟手无跳变。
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
    /** 任务栏对应图标中心（桌面 dp）：Genie 飞向此处；
     *  null 时退左下任务栏区，不飞底部中央空气。 */
    genieTargetDp: Pair<Float, Float>? = null,
    /** 壳层按 z 序矩形覆盖算出的可见性：全遮挡为
     *  false，内容帧钟停跑（LocalWinVisible 下发）。 */
    winVisible: Boolean = true,
    content: @Composable () -> Unit,
) {
    val density = LocalDensity.current
    // 缩放抓取环 48dp：玻璃外 24 + 玻璃内 24，八向手柄
    // 是外层 Box 的子级；上边/上角只占玻璃外 24 不压
    // 标题栏拖动。底边贴 Dock 安全线，矮屏/竖屏不再按
    // 固定 0.86 高浪费或被 Dock 遮。
    val ringDp = 24f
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
    // keep-visible 分数：与 Win2Manager.clampForDesktop 同源
    val keepXFrac = if (desktopWidthDp > 0f) {
        Win2KeepVisibleDp / desktopWidthDp
    } else {
        0f
    }
    val keepYFrac = if (desktopHeightDp > 0f) {
        Win2KeepVisibleDp / desktopHeightDp
    } else {
        0f
    }
    val minYFrac = if (desktopHeightDp > 0f) {
        -(ShellTokens.TitleBarHeight.value - Win2TitleKeepDp) /
            desktopHeightDp
    } else {
        0f
    }
    // 形态读壳层同一下发值（LocalPhoneForm，滞回
    // 620/580），最大化判定不再按桌面宽 599 猜；
    // 显示矩形与 ShellRoot 遮挡判定共用 effectiveRect。
    val phoneForm = LocalPhoneForm.current
    val rect = Win2Manager.effectiveRect(
        kind, state, phoneForm, desktopWidthDp, desktopHeightDp,
    )
    var dragging by remember(kind) { mutableStateOf(false) }
    // 拖动中窗被关/形态切换卸载：清拖动态，免其它窗
    // blur 永久冻结在实色
    DisposableEffect(kind) {
        onDispose { manager.setDragging(kind, false) }
    }
    // 松手初速（分数/秒）：拖动直跟手不挂弹簧，松手
    // 吸附动画带手指速度（kotiya 拖动弹簧规格）
    var releaseVel by remember(kind) { mutableStateOf(Offset.Zero) }
    var resizing by remember(kind) { mutableStateOf(false) }
    // 拖动/缩放当前基准 rect：抓取时冻结 displayRect，
    // 每帧增量加到已钳制的基准上（过冲丢弃、反向即动）
    var gestureRect by remember(kind) { mutableStateOf(rect) }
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
    val motionEnabled =
        ci.kz.kotiya.midiplayer.ui2.ui2MotionEnabled()
    val geometrySpec = if (
        motionEnabled && !dragging && !resizing
    ) {
        tween<Float>(durationMillis = 320, easing = FastOutSlowInEasing)
    } else {
        snap<Float>()
    }
    val animXState = remember(kind) { Animatable(targetRect.x) }
    val animYState = remember(kind) { Animatable(targetRect.y) }
    LaunchedEffect(targetRect.x, targetRect.y, dragging, resizing, motionEnabled) {
        if (dragging || resizing || !motionEnabled) {
            // 拖动中直接赋值跟手，绝不挂弹簧拖尾
            animXState.snapTo(targetRect.x)
            animYState.snapTo(targetRect.y)
        } else {
            // 松手/吸附/最大化：弹簧带初速。初速=手指
            // 速度（分数/秒），无拖动时为零自然起步
            val vx = releaseVel.x
            val vy = releaseVel.y
            releaseVel = Offset.Zero
            val spec = spring<Float>(dampingRatio = 0.9f, stiffness = 380f)
            kotlinx.coroutines.coroutineScope {
                launch { animXState.animateTo(targetRect.x, spec, initialVelocity = vx) }
                launch { animYState.animateTo(targetRect.y, spec, initialVelocity = vy) }
            }
        }
    }
    val animX = animXState.value
    val animY = animYState.value
    val animW by animateFloatAsState(
        targetRect.w, animationSpec = geometrySpec, label = "winW",
    )
    val animH by animateFloatAsState(
        targetRect.h, animationSpec = geometrySpec, label = "winH",
    )
    val visibilityProgress by animateFloatAsState(
        targetValue = if (visible) 1f else 0f,
        animationSpec = if (motionEnabled) {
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
    val displayRectNow by rememberUpdatedState(displayRect)
    // 尺寸与 offset 同源按 px 取整：右/底边 px =
    // offset px + 环 px + 尺寸 px，不再 dp/px 双算漂移 1px
    val widthDp = if (density.density > 0f) {
        ((displayRect.w * desktopWidthDp * density.density)
            .roundToInt() / density.density).dp
    } else {
        (displayRect.w * desktopWidthDp).dp
    }
    val heightDp = if (density.density > 0f) {
        ((displayRect.h * desktopHeightDp * density.density)
            .roundToInt() / density.density).dp
    } else {
        (displayRect.h * desktopHeightDp).dp
    }
    val elevation by animateFloatAsState(
        // 阴影白名单：窗口浮层可有、不重于 raised，elevation
        // 封顶 12（聚焦 12 / 非聚焦 8）；0.7.0 无公开
        // drawMochiShadow，保留 Modifier.shadow 但降柔
        targetValue = if (focused) 12f else 8f,
        animationSpec = if (
            ci.kz.kotiya.midiplayer.ui2.ui2MotionEnabled()
        ) {
            tween(200, easing = FastOutSlowInEasing)
        } else {
            snap()
        },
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
            // 全显时变换恒为恒等：不挂 graphicsLayer，
            // 免每窗常驻一个合成层（多窗叠加白占 GPU）；
            // 最小化/关闭/还原动画中才挂，结束自动撤。
            .then(
                if (hideT <= 0.001f) {
                    Modifier
                } else {
                    Modifier.graphicsLayer {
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
                    val targetX = genieTargetDp?.first
                        ?: (ShellTokens.PageMargin.value + 96f)
                    val targetY = genieTargetDp?.second
                        ?: dockCenterYDp
                    translationX = (targetX -
                        windowCenterXDp) * bend * density.density
                    translationY = (targetY - windowBottomDp) *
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
                    }
                },
            ),
    ) {
        // blur 只给聚焦窗录：非聚焦窗改实色 tint 不录
        // blur；拖动/缩放其它窗时本窗冻结（同样实色，
        // 松手恢复），多窗叠加只剩一层真模糊在跑。
        // 无壁纸时 windowGlassBlur 本就零模糊层、tint
        // 实底，此门控不改变无壁纸口径。
        val otherDragging = manager.draggingKind != null &&
            manager.draggingKind != kind
        val useBlur = focused && !otherDragging
        val blurModifier = if (useBlur) {
            Modifier.windowGlassBlur(
                ambient, ShellTokens.WindowCorner.value,
            ) { dragging }
        } else {
            Modifier
        }
        Box(
            Modifier
                .padding(ringDp.dp)
                .fillMaxSize()
                .shadow(elevation.dp, MochiRoundedRectangle(ShellTokens.WindowCorner))
                .clip(MochiRoundedRectangle(ShellTokens.WindowCorner))
                .then(blurModifier)
                .background(
                    ShellTokens.GlassTint.copy(
                        alpha = if (useBlur) {
                            ShellTokens.GlassTintAlphaFocused
                        } else {
                            1f
                        },
                    ),
                )
                .pointerInput(kind) {
                    // 聚焦只在 Initial pass 观察按下、绝不消费：
                    // 旧 detectTapGestures(onPress) 与标题栏拖动/
                    // 双击/红绿灯同链抢手势，是标题栏拖不动
                    // 的嫌疑之一。观察式聚焦不拦任何子手势。
                    awaitPointerEventScope {
                        while (true) {
                            val event = awaitPointerEvent(
                                PointerEventPass.Initial,
                            )
                            if (event.changes.any {
                                    it.changedToDown()
                                }
                            ) {
                                manager.focus(kind)
                            }
                        }
                    }
                },
        ) {
            Column(Modifier.fillMaxSize()) {
                // 标题栏整条可拖（红绿灯除外）：拖动与双击
                // 同一手势内判定，不再叠第二个
                // detectTapGestures 抢消费（旧版双击检测器
                // 在拖动内层先消费 down，拖动见 isConsumed
                // 直接跳过，整条拖不动）。最大化时拖动
                // 先还原再跟手，不做死区。
                Row(
                    Modifier
                        .fillMaxWidth()
                        .height(ShellTokens.TitleBarHeight)
                        .windowDragGesture(
                            // 直接拖不用长按：极小 slop 跟手，
                            // 累积位移激活时整段补给不滞后
                            slopDp = 2f,
                            onDoubleTap = {
                                manager.toggleMaximize(kind)
                            },
                            onStart = {
                                if (effectiveMaximized) {
                                    manager.toggleMaximize(kind)
                                }
                                // 抓取冻结当前显示几何：
                                // 动画中途抓也不跳到目标位；
                                // 最大化刚还原时显示几何仍是
                                // 全屏尺寸，改用存档 rect
                                gestureRect = (
                                    if (effectiveMaximized) {
                                        state.rect
                                    } else {
                                        displayRectNow
                                    }
                                    ).clamped(
                                        minWFrac, minHFrac,
                                        bottomLimit, keepXFrac,
                                        keepYFrac, minYFrac,
                                    )
                                dragging = true
                                manager.setDragging(kind, true)
                                manager.focus(kind)
                                manager.move(kind, gestureRect)
                            },
                            onDrag = { drag ->
                                if (desktopWidthDp > 0f &&
                                    desktopHeightDp > 0f
                                ) {
                                    // 增量加已钳制基准：
                                    // 过冲当帧丢弃、贴边
                                    // 反向即动、沿边可滑
                                    gestureRect =
                                        gestureRect.copy(
                                            x = gestureRect.x +
                                                drag.x /
                                                density.density /
                                                desktopWidthDp,
                                            y = gestureRect.y +
                                                drag.y /
                                                density.density /
                                                desktopHeightDp,
                                        ).clamped(
                                            minWFrac, minHFrac,
                                            bottomLimit,
                                            keepXFrac, keepYFrac,
                                            minYFrac,
                                        )
                                    manager.move(
                                        kind, gestureRect,
                                    )
                                }
                            },
                            onEnd = { released, velPx ->
                                // px/秒 -> 分数/秒作松手初速
                                releaseVel = Offset(
                                    if (desktopWidthDp > 0f) velPx.x / density.density / desktopWidthDp else 0f,
                                    if (desktopHeightDp > 0f) velPx.y / density.density / desktopHeightDp else 0f,
                                )
                                dragging = false
                                manager.setDragging(kind, false)
                                if (released) {
                                    manager.snapWindow(kind)
                                }
                                manager.commitLayout()
                            },
                        )
                        .padding(
                            start = 4.dp,
                            end = ShellTokens.PageMargin,
                        ),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    // 红绿灯恢复：纯色圆，无叉/最小化/
                    // 最大化符号（kotiya 定只去符号）。
                    TrafficLights(
                        kind = kind,
                        onClose = { manager.close(kind) },
                        onMinimize = {
                            manager.minimize(kind)
                        },
                        onMaximize = {
                            manager.toggleMaximize(kind)
                        },
                    )
                    Spacer(Modifier.width(8.dp))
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
                        .background(ShellTokens.TextPrimary.copy(alpha = 0.22f)),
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
                        Modifier.fillMaxSize()
                            .scrollEdgeFadeVertical(
                                enabled =
                                    contentHeightDp <
                                        designHeightDp,
                            ),
                    ) {
                        Box(
                            Modifier.fillMaxWidth().height(
                                maxOf(contentHeightDp, designHeightDp).dp,
                            ),
                        ) {
                            CompositionLocalProvider(
                                LocalWinVisible provides
                                    (visible && winVisible),
                            ) { content() }
                        }
                    }
                } else {
                    Box(Modifier.fillMaxSize()) {
                        CompositionLocalProvider(
                            LocalWinVisible provides
                                (visible && winVisible),
                        ) { content() }
                    }
                }
            }
        }
            // 四边+四角缩放：细边指示 + 玻璃外抓取环。
            // 增量重基准（过冲丢弃、反向即动、双轴独立、
            // 对边锚定）；吸附只在松手、阈值 8dp、边距
            // 统一 PageMargin，缩放中不粘不跳。
            if (visible && !effectiveMaximized) {
                // 底边贴近 Dock 安全线时底手柄内移避 Dock，
                // 不被 Dock 胶囊盖住抓不到
                val bottomNearDock = displayRect.y +
                    displayRect.h > bottomLimit -
                    24f / desktopHeightDp.coerceAtLeast(1f)
                for (edge in ResizeEdge.entries) {
                    ResizeHandle(
                        edge = edge,
                        active = resizing,
                        bottomInsetDp = if (
                            bottomNearDock && edge in setOf(
                                ResizeEdge.BOTTOM,
                                ResizeEdge.BOTTOM_LEFT,
                                ResizeEdge.BOTTOM_RIGHT,
                            )
                        ) {
                            24f
                        } else {
                            0f
                        },
                        onStart = {
                            gestureRect = displayRectNow.clamped(
                                minWFrac, minHFrac, bottomLimit,
                                keepXFrac, keepYFrac, minYFrac,
                            )
                            resizing = true
                            dragging = true
                            manager.setDragging(kind, true)
                            manager.focus(kind)
                            manager.move(kind, gestureRect)
                        },
                        onDrag = { dragX, dragY ->
                            if (desktopWidthDp > 0f &&
                                desktopHeightDp > 0f
                            ) {
                                gestureRect = resizedRect(
                                    start = gestureRect,
                                    edge = edge,
                                    dx = dragX / density.density /
                                        desktopWidthDp,
                                    dy = dragY / density.density /
                                        desktopHeightDp,
                                    minW = minWFrac,
                                    minH = minHFrac,
                                    keepX = keepXFrac,
                                    keepY = keepYFrac,
                                    minY = minYFrac,
                                    bottomLimit = bottomLimit,
                                )
                                manager.move(kind, gestureRect)
                            }
                        },
                        onStep = { dir ->
                            // 读屏替代：放大/缩小各 40dp，
                            // 同拖动钳制口径并落盘
                            if (desktopWidthDp > 0f &&
                                desktopHeightDp > 0f
                            ) {
                                val cur = displayRectNow
                                    .clamped(
                                        minWFrac, minHFrac,
                                        bottomLimit, keepXFrac,
                                        keepYFrac, minYFrac,
                                    )
                                gestureRect = cur.copy(
                                    w = cur.w + dir * 40f /
                                        desktopWidthDp,
                                    h = cur.h + dir * 40f /
                                        desktopHeightDp,
                                ).clamped(
                                    minWFrac, minHFrac,
                                    bottomLimit, keepXFrac,
                                    keepYFrac, minYFrac,
                                )
                                manager.focus(kind)
                                manager.move(kind, gestureRect)
                                manager.commitLayout()
                            }
                        },
                        onEnd = { released, _ ->
                            if (released) {
                                gestureRect = snappedResizeRect(
                                    rect = gestureRect,
                                    edge = edge,
                                    minW = minWFrac,
                                    minH = minHFrac,
                                    keepX = keepXFrac,
                                    keepY = keepYFrac,
                                    minY = minYFrac,
                                    desktopWidthDp = desktopWidthDp,
                                    desktopHeightDp = desktopHeightDp,
                                    bottomLimit = bottomLimit,
                                )
                                manager.move(kind, gestureRect)
                            }
                            resizing = false
                            dragging = false
                            manager.setDragging(kind, false)
                            manager.commitLayout()
                        },
                    )
                }
            }
        if (!visible) {
            // 退场动画期间吞掉点按，防关闭/最小化途中误触内容。
            Box(
                Modifier
                    .fillMaxSize()
                    .pointerInput(Unit) {
                        detectTapGestures { }
                    },
            )
        }
    }
}

private enum class WindowHideMode { CLOSE, MINIMIZE }

private fun lerp(start: Float, end: Float, fraction: Float): Float =
    start + (end - start) * fraction.coerceIn(0f, 1f)

/**
 * 红绿灯：红关/黄最小化/绿最大化，纯色圆无符号
 * （叉/−/+ 符号已按 kotiya 要求去掉，圆本身保留）。
 * 可见圆 13dp 纯色不变，命中宽 44dp（旧 22 手指
 * 抓不准）、高 48，相邻不重叠。子级 clickable
 * 消费 down，标题栏拖动见 isConsumed 不接管。
 */
@Composable
private fun TrafficLights(
    kind: Win2Kind,
    onClose: () -> Unit,
    onMinimize: () -> Unit,
    onMaximize: () -> Unit,
) {
    Row(
        horizontalArrangement =
            androidx.compose.foundation.layout.Arrangement
                .spacedBy(0.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        TrafficLight(
            description = "关闭 ${kind.title}",
            color = Color(0xFFFF5F57),
            onClick = onClose,
        )
        TrafficLight(
            description = "最小化 ${kind.title}",
            color = Color(0xFFFEBC2E),
            onClick = onMinimize,
        )
        TrafficLight(
            description = "最大化或还原 ${kind.title}",
            color = Color(0xFF28C840),
            onClick = onMaximize,
        )
    }
}

@Composable
private fun TrafficLight(
    description: String,
    color: Color,
    onClick: () -> Unit,
) {
    val interaction = remember(description) {
        MutableInteractionSource()
    }
    val pressed by interaction.collectIsPressedAsState()
    val hovered by interaction.collectIsHoveredAsState()
    val scale by animateFloatAsState(
        targetValue = if (pressed) 0.82f else 1f,
        animationSpec = if (
            ci.kz.kotiya.midiplayer.ui2.ui2MotionEnabled()
        ) {
            spring(dampingRatio = 0.6f, stiffness = 600f)
        } else {
            snap()
        },
        label = "trafficScale",
    )
    Box(
        Modifier.size(width = 44.dp, height = 48.dp),
        contentAlignment = Alignment.Center,
    ) {
        Box(
            Modifier
                .size(width = 44.dp, height = 48.dp)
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
                    .graphicsLayer {
                        scaleX = scale; scaleY = scale
                    }
                    .clip(MochiCapsule)
                    .background(
                        if (pressed) {
                            color.copy(alpha = 0.72f)
                        } else if (hovered) {
                            color.copy(alpha = 0.88f)
                        } else {
                            color
                        },
                    ),
            )
        }
    }
}

private enum class ResizeEdge {
    LEFT, RIGHT, TOP, BOTTOM, TOP_LEFT, TOP_RIGHT, BOTTOM_LEFT, BOTTOM_RIGHT
}

/**
 * 窗口拖动手势：slop 内不激活（点按/双击不受扰），
 * 过 slop 时把已累积位移整段补给 onDrag（不丢 slop 距离、
 * 不滞后手指）；之后逐帧增量。回调经 rememberUpdatedState
 * 恒为最新（桌面尺寸/几何变化不吃 stale 闭包跳变）。
 * 子级已消费的 down（如红绿灯）不接管。
 * [slopDp] null = 系统 touchSlop（缩放手柄保持原灵敏度）；
 * 标题栏传极小值直接拖、跟手，不用长按。
 * [onDoubleTap] 与拖动同手势判定：禁止再叠一层
 * detectTapGestures（内层先消费 down 会让拖动整条失效）。
 */
@Composable
private fun Modifier.windowDragGesture(
    slopDp: Float? = null,
    onDoubleTap: (() -> Unit)? = null,
    onStart: () -> Unit,
    onDrag: (Offset) -> Unit,
    onEnd: (Boolean, Offset) -> Unit,
): Modifier {
    val doubleTapNow by rememberUpdatedState(onDoubleTap)
    val startNow by rememberUpdatedState(onStart)
    val dragNow by rememberUpdatedState(onDrag)
    val endNow by rememberUpdatedState(onEnd)
    return this.pointerInput(slopDp) {
        awaitPointerEventScope {
            var lastTapTime = 0L
            var lastTapPos = Offset.Zero
            while (true) {
                val down = awaitPointerEvent().changes
                    .firstOrNull { it.changedToDown() }
                    ?: continue
                if (down.isConsumed) continue
                val downTime = down.uptimeMillis
                val downPos = down.position
                var total = Offset.Zero
                var activated = false
                val tracker = VelocityTracker()
                var accPos = Offset.Zero
                var done = false
                while (!done) {
                    val event = awaitPointerEvent()
                    val change = event.changes
                        .firstOrNull { it.id == down.id }
                    if (change == null) {
                        if (activated) endNow(false, Offset.Zero)
                        done = true
                    } else if (!change.pressed) {
                        if (activated) {
                            change.consume()
                            endNow(
                                event.type ==
                                    PointerEventType.Release,
                                tracker.calculateVelocity()
                                    .let { Offset(it.x, it.y) },
                            )
                            lastTapTime = 0L
                        } else if (
                            event.type ==
                            PointerEventType.Release &&
                            change.uptimeMillis - downTime <=
                            viewConfiguration
                                .longPressTimeoutMillis
                        ) {
                            // 未激活的短点按：双击判定
                            val doubleTap = doubleTapNow
                            if (doubleTap != null &&
                                downTime - lastTapTime in
                                1..viewConfiguration
                                    .doubleTapTimeoutMillis &&
                                (downPos - lastTapPos)
                                    .getDistance() <=
                                // Compose ViewConfiguration
                                // 无双击距离字段(安卓原生
                                // 才有),用 touchSlop 两倍
                                viewConfiguration
                                    .touchSlop * 2
                            ) {
                                change.consume()
                                lastTapTime = 0L
                                doubleTap()
                            } else {
                                lastTapTime = downTime
                                lastTapPos = downPos
                            }
                        }
                        done = true
                    } else if (change.pressed) {
                        // positionChange 以当前布局帧变换
                        // 前后位置，窗口跟随移动不抵消位移
                        val delta = change.positionChange()
                        // 窗口跟手移动，局部坐标近静止：喂累积位移才有真速度
                        accPos += delta
                        tracker.addPosition(change.uptimeMillis, accPos)
                        if (!activated) {
                            total += delta
                            val slopPx = slopDp?.dp?.toPx()
                                ?: viewConfiguration.touchSlop
                            if (total.getDistance() > slopPx) {
                                activated = true
                                startNow()
                                change.consume()
                                dragNow(total)
                            }
                        } else {
                            change.consume()
                            dragNow(delta)
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun androidx.compose.foundation.layout.BoxScope.ResizeHandle(
    edge: ResizeEdge,
    active: Boolean,
    bottomInsetDp: Float = 0f,
    onStart: () -> Unit,
    onDrag: (Float, Float) -> Unit,
    onEnd: (Boolean, Offset) -> Unit,
    onStep: (Int) -> Unit = {},
) {
    val baseModifier = when (edge) {
        // 抓取环 48dp：边手柄宽/高 48（玻璃外 24 +
        // 内 24）、角手柄 48x48，上角高只占玻璃外
        // 24 不压标题栏；边手柄两端各让 48 给角手柄
        // 不重叠抢命中。左右手柄从标题栏下沿（环 24
        // +标题 48）起，标题整条归拖动与红绿灯。
        ResizeEdge.LEFT -> Modifier
            .align(Alignment.CenterStart)
            .fillMaxHeight()
            .width(48.dp)
            .padding(top = 72.dp, bottom = 48.dp)
        ResizeEdge.RIGHT -> Modifier
            .align(Alignment.CenterEnd)
            .fillMaxHeight()
            .width(48.dp)
            .padding(top = 72.dp, bottom = 48.dp)
        ResizeEdge.TOP -> Modifier
            .align(Alignment.TopCenter)
            .fillMaxWidth()
            .height(24.dp)
            .padding(horizontal = 48.dp)
        ResizeEdge.BOTTOM -> Modifier
            .align(Alignment.BottomCenter)
            .fillMaxWidth()
            .height(48.dp)
            .padding(horizontal = 48.dp)
        ResizeEdge.TOP_LEFT -> Modifier.align(Alignment.TopStart)
            .size(width = 48.dp, height = 24.dp)
        ResizeEdge.TOP_RIGHT -> Modifier.align(Alignment.TopEnd)
            .size(width = 48.dp, height = 24.dp)
        ResizeEdge.BOTTOM_LEFT -> Modifier.align(Alignment.BottomStart).size(48.dp)
        ResizeEdge.BOTTOM_RIGHT -> Modifier.align(Alignment.BottomEnd).size(48.dp)
    }
    // 底边贴 Dock 时手柄整体内移（offset 不改命中尺寸），
    // 抓取区落在 Dock 胶囊上方仍可达
    val modifier = if (bottomInsetDp > 0f) {
        baseModifier.offset(y = (-bottomInsetDp).dp)
    } else {
        baseModifier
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
                stateDescription = "拖动缩放，或用放大/缩小动作"
                // 读屏用户拖不了手柄：给步进动作
                customActions = listOf(
                    CustomAccessibilityAction("放大窗口") {
                        onStep(1); true
                    },
                    CustomAccessibilityAction("缩小窗口") {
                        onStep(-1); true
                    },
                )
            }
            .windowDragGesture(
                onStart = onStart,
                onDrag = { drag -> onDrag(drag.x, drag.y) },
                onEnd = onEnd,
            ),
        contentAlignment = Alignment.Center,
    ) {
        // 可见细边/角标：平时低调，缩放中提亮。
        val lineColor = ShellTokens.TextPrimary.copy(alpha = if (active) 0.70f else 0.35f)
        when (edge) {
            ResizeEdge.LEFT, ResizeEdge.RIGHT -> Box(
                Modifier.size(width = 2.dp, height = 44.dp)
                    .background(lineColor, MochiRoundedRectangle(1.dp)),
            )
            ResizeEdge.TOP, ResizeEdge.BOTTOM -> Box(
                Modifier.size(width = 44.dp, height = 2.dp)
                    .background(lineColor, MochiRoundedRectangle(1.dp)),
            )
            // 四角不画方块角标：只留不可见抓取区，八向缩放照常
            else -> Unit
        }
    }
}

private fun edgeMoves(edge: ResizeEdge): BooleanArray = booleanArrayOf(
    edge in setOf(
        ResizeEdge.LEFT, ResizeEdge.TOP_LEFT, ResizeEdge.BOTTOM_LEFT,
    ),
    edge in setOf(
        ResizeEdge.RIGHT, ResizeEdge.TOP_RIGHT, ResizeEdge.BOTTOM_RIGHT,
    ),
    edge in setOf(
        ResizeEdge.TOP, ResizeEdge.TOP_LEFT, ResizeEdge.TOP_RIGHT,
    ),
    edge in setOf(
        ResizeEdge.BOTTOM, ResizeEdge.BOTTOM_LEFT, ResizeEdge.BOTTOM_RIGHT,
    ),
)

/** 边钳制：窄屏最小尺寸超虚拟界时区间可为空，
 *  以 hi（最小尺寸/keep 上界）为准不抛 coerce。 */
private fun clampEdge(value: Float, lo: Float, hi: Float): Float =
    if (lo <= hi) value.coerceIn(lo, hi) else hi

/**
 * 增量缩放一帧：只动抓取边、对边锚定；边钳制在虚拟桌面
 * （屏内至少露 keep、标题上界 minY、最小/最大尺寸），
 * 过冲在当帧丢弃——调用方以返回 rect 为下一帧基准，
 * 反向立即生效、贴边沿另一轴可滑，不累积死区。
 * 标题被拖到屏外上方（y<0）时抓底边下拖先把窗口
 * 平移回标题可见，再继续缩放，边缘热区可拖回。
 */
private fun resizedRect(
    start: Win2Rect,
    edge: ResizeEdge,
    dx: Float,
    dy: Float,
    minW: Float,
    minH: Float,
    keepX: Float,
    keepY: Float,
    minY: Float,
    bottomLimit: Float = 1f,
): Win2Rect {
    val (movesLeft, movesRight, movesTop, movesBottom) =
        edgeMoves(edge)
    val bottom = bottomLimit.coerceIn(0.2f, 1f)
    val kx = keepX.coerceIn(0f, 0.5f)
    val ky = keepY.coerceIn(0f, 0.5f)
    val maxW = 2f - 2f * kx
    val maxH = 1f + bottom - ky - minY
    val mw = minW.coerceIn(0.05f, maxW)
    val mh = minH.coerceIn(0.05f, maxH)
    var left = start.x
    var top = start.y
    var right = start.x + start.w
    var bottomEdge = start.y + start.h
    var dyLeft = dy
    if (movesBottom && !movesTop && top < 0f && dyLeft > 0f) {
        val shift = minOf(dyLeft, -top)
        top += shift
        bottomEdge += shift
        dyLeft -= shift
    }
    if (movesLeft) {
        left = clampEdge(left + dx,
            maxOf(kx - 1f, right - maxW),
            minOf(right - mw, 1f - kx),
        )
    }
    if (movesRight) {
        right = clampEdge(right + dx,
            maxOf(left + mw, kx),
            minOf(2f - kx, left + maxW),
        )
    }
    if (movesTop) {
        top = clampEdge(top + dy,
            maxOf(minY, bottomEdge - maxH),
            minOf(bottomEdge - mh, bottom - ky),
        )
    }
    if (movesBottom) {
        bottomEdge = clampEdge(bottomEdge + dyLeft,
            maxOf(top + mh, ky),
            minOf(bottom + 1f - ky, top + maxH),
        )
    }
    // 边钳制与 clamped 同界：归一不再移锚点
    return Win2Rect(left, top, right - left, bottomEdge - top)
        .clamped(mw, mh, bottom, kx, ky, minY)
}

/**
 * 松手吸附（缩放中不吸）：抓取边距目标 [Win2SnapDp] 内
 * 吸住，边距统一 PageMargin，分栏线 1/3·1/2·2/3 与
 * Dock 安全线同口径；吸附后仍守最小尺寸/keep-visible，
 * 钳制优先于吸附。出屏停放远离目标不拉回。
 */
private fun snappedResizeRect(
    rect: Win2Rect,
    edge: ResizeEdge,
    minW: Float,
    minH: Float,
    keepX: Float,
    keepY: Float,
    minY: Float,
    desktopWidthDp: Float,
    desktopHeightDp: Float,
    bottomLimit: Float = 1f,
): Win2Rect {
    val (movesLeft, movesRight, movesTop, movesBottom) =
        edgeMoves(edge)
    val bottom = bottomLimit.coerceIn(0.2f, 1f)
    val kx = keepX.coerceIn(0f, 0.5f)
    val ky = keepY.coerceIn(0f, 0.5f)
    val maxW = 2f - 2f * kx
    val maxH = 1f + bottom - ky - minY
    val mw = minW.coerceIn(0.05f, maxW)
    val mh = minH.coerceIn(0.05f, maxH)
    var left = rect.x
    var top = rect.y
    var right = rect.x + rect.w
    var bottomEdge = rect.y + rect.h
    val snapX = if (desktopWidthDp > 0f) {
        Win2SnapDp / desktopWidthDp
    } else {
        0.01f
    }
    val snapY = if (desktopHeightDp > 0f) {
        Win2SnapDp / desktopHeightDp
    } else {
        0.01f
    }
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
            ?.takeIf { kotlin.math.abs(value - it) <= threshold }
            ?: value
    if (movesLeft) {
        left = clampEdge(
            snap(
                left,
                listOf(marginX, 1f / 3f, 0.5f, 2f / 3f),
                snapX,
            ),
            maxOf(kx - 1f, right - maxW),
            minOf(right - mw, 1f - kx),
        )
    }
    if (movesRight) {
        right = clampEdge(
            snap(
                right,
                listOf(1f / 3f, 0.5f, 2f / 3f, 1f - marginX),
                snapX,
            ),
            maxOf(left + mw, kx),
            minOf(2f - kx, left + maxW),
        )
    }
    if (movesTop) {
        top = clampEdge(
            snap(top, listOf(marginY, 0.5f), snapY),
            maxOf(minY, bottomEdge - maxH),
            minOf(bottomEdge - mh, bottom - ky),
        )
    }
    if (movesBottom) {
        bottomEdge = clampEdge(
            snap(bottomEdge, listOf(0.5f, bottom), snapY),
            maxOf(top + mh, ky),
            minOf(bottom + 1f - ky, top + maxH),
        )
    }
    return Win2Rect(left, top, right - left, bottomEdge - top)
        .clamped(mw, mh, bottom, kx, ky, minY)
}
