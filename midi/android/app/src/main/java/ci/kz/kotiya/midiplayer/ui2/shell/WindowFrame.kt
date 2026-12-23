package ci.kz.kotiya.midiplayer.ui2.shell

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.spring
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.scaleIn
import androidx.compose.animation.scaleOut
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectDragGestures
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.CropSquare
import androidx.compose.material.icons.filled.FilterNone
import androidx.compose.material.icons.filled.Remove
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlin.math.roundToInt

/**
 * 玻璃窗口框：标题栏拖动、右下角缩放（可见细手柄 + 24dp 不可见
 * 抓取区）、最小化/最大化/关闭三键、双击标题栏最大化、点按置顶。
 * 开合/最小化走 scale+fade 动画；非聚焦压暗且底色加深保对比度。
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
    val rect = if (state.maximized) {
        Win2Rect(0.01f, 0.01f, 0.98f, 0.86f)
    } else {
        state.rect
    }
    val widthDp = (rect.w * desktopWidthDp).dp
    val heightDp = (rect.h * desktopHeightDp).dp
    var dragging by remember(kind) { mutableStateOf(false) }
    val elevation by animateFloatAsState(
        targetValue = if (focused) 24f else 8f,
        animationSpec = spring(),
        label = "winElevation",
    )
    val minWFrac = if (desktopWidthDp > 0f) kind.minWidthDp / desktopWidthDp else 0.3f
    val minHFrac = if (desktopHeightDp > 0f) kind.minHeightDp / desktopHeightDp else 0.3f

    AnimatedVisibility(
        visible = state.open && !state.minimized,
        enter = fadeIn() + scaleIn(initialScale = 0.92f),
        exit = fadeOut() + scaleOut(targetScale = 0.92f),
        modifier = Modifier.offset {
            IntOffset(
                (rect.x * desktopWidthDp * density.density).roundToInt(),
                (rect.y * desktopHeightDp * density.density).roundToInt(),
            )
        },
    ) {
        Box(
            Modifier
                .size(widthDp, heightDp)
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
                        .pointerInput(kind, state.maximized) {
                            if (state.maximized) return@pointerInput
                            detectDragGestures(
                                onDragStart = {
                                    dragging = true
                                    manager.focus(kind)
                                },
                                onDragEnd = {
                                    dragging = false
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
                                        .clamped(minWFrac, minHFrac),
                                )
                            }
                        }
                        .pointerInput(kind) {
                            detectTapGestures(onDoubleTap = { manager.toggleMaximize(kind) })
                        }
                        .padding(horizontal = 14.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Box(
                        Modifier
                            .size(7.dp)
                            .background(
                                if (focused) Color.White else Color.White.copy(alpha = 0.35f),
                                CircleShape,
                            ),
                    )
                    Spacer(Modifier.width(9.dp))
                    Text(
                        kind.title,
                        color = if (focused) ShellTokens.TextPrimary else ShellTokens.TextSecondary,
                        fontSize = 15.sp,
                        fontWeight = FontWeight.Bold,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.weight(1f),
                    )
                    Win2TitleButton("最小化 ${kind.title}") { manager.minimize(kind) }
                    Win2TitleButton(
                        if (state.maximized) "还原 ${kind.title}" else "最大化 ${kind.title}",
                        maximized = state.maximized,
                    ) { manager.toggleMaximize(kind) }
                    Win2TitleButton("关闭 ${kind.title}", close = true) { manager.close(kind) }
                }
                Box(
                    Modifier
                        .fillMaxWidth()
                        .height(0.5.dp)
                        .background(Color.White.copy(alpha = 0.10f)),
                )
                Box(Modifier.fillMaxSize()) { content() }
            }
            // 缩放手柄：可见细线 + 24dp 不可见抓取区（最大化时隐藏）
            if (!state.maximized) {
                Box(
                    Modifier
                        .align(Alignment.BottomEnd)
                        .size(24.dp)
                        .semantics { contentDescription = "缩放 ${kind.title}" }
                        .pointerInput(kind) {
                            detectDragGestures(
                                onDragStart = {
                                    dragging = true
                                    manager.focus(kind)
                                },
                                onDragEnd = {
                                    dragging = false
                                    manager.commitLayout()
                                },
                                onDragCancel = {
                                    dragging = false
                                    manager.commitLayout()
                                },
                            ) { change, drag ->
                                change.consume()
                                val cur = manager.state(kind).rect
                                val dw = drag.x / density.density / desktopWidthDp
                                val dh = drag.y / density.density / desktopHeightDp
                                manager.move(
                                    kind,
                                    cur.copy(w = cur.w + dw, h = cur.h + dh)
                                        .clamped(minWFrac, minHFrac),
                                )
                            }
                        },
                ) {
                    Box(
                        Modifier
                            .align(Alignment.BottomEnd)
                            .padding(5.dp)
                            .size(width = 12.dp, height = 2.dp)
                            .background(Color.White.copy(alpha = 0.45f), RoundedCornerShape(1.dp))
                            .graphicsLayer { rotationZ = -45f },
                    )
                }
            }
        }
    }
}

@Composable
private fun Win2TitleButton(
    description: String,
    close: Boolean = false,
    maximized: Boolean = false,
    onClick: () -> Unit,
) {
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val scale by animateFloatAsState(
        targetValue = if (pressed) 0.88f else 1f,
        label = "titleBtnScale",
    )
    Box(
        Modifier
            .size(32.dp)
            .graphicsLayer { scaleX = scale; scaleY = scale }
            .clip(CircleShape)
            .background(
                when {
                    close && pressed -> Color(0xFFE5484D)
                    pressed -> Color.White.copy(alpha = 0.22f)
                    else -> Color.Transparent
                },
            )
            .semantics { contentDescription = description }
            .clickable(interactionSource = interaction, indication = null) { onClick() },
        contentAlignment = Alignment.Center,
    ) {
        Icon(
            imageVector = when {
                close -> Icons.Filled.Close
                description.startsWith("最小化") -> Icons.Filled.Remove
                maximized -> Icons.Filled.FilterNone
                else -> Icons.Filled.CropSquare
            },
            contentDescription = null,
            tint = Color.White.copy(alpha = 0.85f),
            modifier = Modifier.size(15.dp),
        )
    }
}

/** 通用按压缩放（Dock/开始菜单/胶囊共用动画口径）。 */
@Composable
fun Modifier.pressScale(interaction: MutableInteractionSource): Modifier {
    val pressed by interaction.collectIsPressedAsState()
    val scale by animateFloatAsState(
        targetValue = if (pressed) 0.94f else 1f,
        label = "pressScale",
    )
    return this.graphicsLayer { scaleX = scale; scaleY = scale }
}

val Dp.asFloat: Float get() = value
