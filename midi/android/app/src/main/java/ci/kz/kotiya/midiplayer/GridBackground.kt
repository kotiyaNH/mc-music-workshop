package ci.kz.kotiya.midiplayer

import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.unit.dp

/**
 * 网格动态背景（26.4.2，用户预览定版）：36dp 网格白 3.5%
 * 缓慢漂移循环 14s + 右上光晕呼吸 7s + 三颗光点上浮 9s。
 * 线/光晕/光点整体压暗一档：桌面和窗口模糊采样里都不抢
 * 内容（平板曲库窗透出网格+下层走带的问题一并收）。
 * 单 Canvas 一层绘制，性能克制；优雅动画关时静止（相位 0）。
 * 黑白灰：深色白线、浅色黑线，不抢内容。
 */
@Composable
internal fun GridBackground(
    modifier: Modifier = Modifier,
    // 被最大化窗口完全盖住时 false：停动画时钟不白烧
    active: Boolean = true,
) {
    val animated = active && DesktopStore.config.elegantMotion
    // 关优雅动画/被遮盖时不建 InfiniteTransition，时钟真停
    // （旧版无条件运行，只是绘制时不用相位值）
    var drift = 0f
    var breath = 0.5f
    var rise = 0f
    if (animated) {
        val transition = rememberInfiniteTransition(label = "gridBg")
        drift = transition.animateFloat(
            initialValue = 0f,
            targetValue = 1f,
            animationSpec = infiniteRepeatable(
                animation = tween(14_000, easing = LinearEasing),
                repeatMode = RepeatMode.Restart,
            ),
            label = "gridDrift",
        ).value
        breath = transition.animateFloat(
            initialValue = 0f,
            targetValue = 1f,
            animationSpec = infiniteRepeatable(
                animation = tween(3_500, easing = LinearEasing),
                repeatMode = RepeatMode.Reverse,
            ),
            label = "gridBreath",
        ).value
        rise = transition.animateFloat(
            initialValue = 0f,
            targetValue = 1f,
            animationSpec = infiniteRepeatable(
                animation = tween(9_000, easing = LinearEasing),
                repeatMode = RepeatMode.Restart,
            ),
            label = "gridRise",
        ).value
    }
    val dark = Win.isDark
    Canvas(modifier.fillMaxSize()) {
        val cell = 36.dp.toPx()
        val phase = if (animated) drift else 0f
        val off = phase * cell
        val line = if (dark) {
            Color.White.copy(alpha = 0.035f)
        } else {
            Color.Black.copy(alpha = 0.03f)
        }
        var x = -cell + off
        while (x < size.width) {
            drawLine(line, Offset(x, 0f), Offset(x, size.height), 1f)
            x += cell
        }
        var y = -cell + off
        while (y < size.height) {
            drawLine(line, Offset(0f, y), Offset(size.width, y), 1f)
            y += cell
        }
        // 右上光晕呼吸
        val b = if (animated) breath else 0.5f
        val glowR = size.width * (0.55f + 0.10f * b)
        drawCircle(
            brush = Brush.radialGradient(
                colors = listOf(
                    (if (dark) Color.White else Color.Black)
                        .copy(alpha = 0.03f + 0.015f * b),
                    Color.Transparent,
                ),
                center = Offset(size.width * 0.92f, -size.height * 0.05f),
                radius = glowR,
            ),
            radius = glowR,
            center = Offset(size.width * 0.92f, -size.height * 0.05f),
        )
        // 光点上浮（三颗错峰）
        if (animated) {
            val spots = listOf(0.18f to 0f, 0.72f to 0.33f, 0.48f to 0.66f)
            for ((fx, delay) in spots) {
                val p = (rise + delay) % 1f
                val alpha = when {
                    p < 0.25f -> p / 0.25f * 0.22f
                    else -> (1f - p) / 0.75f * 0.22f
                }
                drawCircle(
                    color = (if (dark) Color.White else Color.Black)
                        .copy(alpha = alpha),
                    radius = 2.dp.toPx(),
                    center = Offset(
                        size.width * fx,
                        size.height * (1.02f - p * 0.85f),
                    ),
                )
            }
        }
    }
}
