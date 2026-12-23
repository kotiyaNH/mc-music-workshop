package ci.kz.kotiya.midiplayer

import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.State
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.Composable
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.lerp
import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.sin

/**
 * 动态极光环境背景（2ONE 式，用户定版）：全屏环境渐变
 * 缓慢流动变色——蓝→青→绿→紫→粉循环，几团大半径径向
 * 晕染沿椭圆轨迹漂移交叠，底部压暗托住任务栏/文字。
 * 动画相位只在 Canvas 绘制阶段读取（State 下沉），每帧
 * 只重绘这一层、不重组整棵树；单 Canvas 便宜绘制。
 * 背景模糊 0% 或关优雅动画/被遮盖：静态深底（相位固定
 * 在蓝青档），不建 InfiniteTransition，时钟真停。
 */
private val AuroraStops = listOf(
    Color(0xFF1D4ED8), // 蓝
    Color(0xFF0891B2), // 青
    Color(0xFF059669), // 绿
    Color(0xFF7C3AED), // 紫
    Color(0xFFDB2777), // 粉
)

private fun auroraColor(phase: Float, offset: Float): Color {
    val n = AuroraStops.size
    val t = ((phase + offset) % 1f + 1f) % 1f * n
    val i = t.toInt() % n
    val f = t - t.toInt()
    // 平滑插值，避免色段交界折线感
    val s = f * f * (3f - 2f * f)
    return lerp(AuroraStops[i], AuroraStops[(i + 1) % n], s)
}

@Composable
internal fun GridBackground(
    modifier: Modifier = Modifier,
    // 被最大化窗口完全盖住时 false：停动画时钟不白烧
    active: Boolean = true,
) {
    val blurOn = DesktopStore.config.blurPercent > 0f
    val animated = active && blurOn && DesktopStore.config.elegantMotion
    val phaseState: State<Float> = if (animated) {
        val transition = rememberInfiniteTransition(label = "auroraBg")
        transition.animateFloat(
            initialValue = 0f,
            targetValue = 1f,
            animationSpec = infiniteRepeatable(
                // 一整圈变色 36s，慢到不抢内容
                animation = tween(36_000, easing = LinearEasing),
                repeatMode = RepeatMode.Restart,
            ),
            label = "auroraPhase",
        )
    } else {
        remember { mutableFloatStateOf(0.12f) }
    }
    val dark = Win.isDark
    Canvas(modifier.fillMaxSize()) {
        // 相位只在绘制阶段读：动画帧只失效本 Canvas
        val phase = phaseState.value
        val w = size.width
        val h = size.height
        // 底：深海军蓝（浅色模式抬亮一档保文字对比）
        drawRect(
            brush = Brush.verticalGradient(
                colors = if (dark) {
                    listOf(Color(0xFF0B1626), Color(0xFF05070D))
                } else {
                    listOf(Color(0xFFDCE9F5), Color(0xFFB9CBE4))
                },
            ),
        )
        // 四团极光晕染：位置沿椭圆慢漂，颜色错峰循环
        val blobs = listOf(
            Triple(0.18f, 0.16f, 0.00f),
            Triple(0.85f, 0.28f, 0.25f),
            Triple(0.30f, 0.78f, 0.50f),
            Triple(0.78f, 0.88f, 0.75f),
        )
        val baseAlpha = if (dark) 0.55f else 0.42f
        for ((index, blob) in blobs.withIndex()) {
            val (fx, fy, colorOff) = blob
            val ang = (phase * 2f * PI.toFloat()) +
                index * (PI.toFloat() / 2f)
            val cx = w * (fx + 0.10f * cos(ang))
            val cy = h * (fy + 0.08f * sin(ang))
            val radius = maxOf(w, h) * (0.62f + 0.08f * sin(ang * 2f))
            val color = auroraColor(phase, colorOff)
            drawCircle(
                brush = Brush.radialGradient(
                    colors = listOf(
                        color.copy(alpha = baseAlpha),
                        color.copy(alpha = baseAlpha * 0.35f),
                        Color.Transparent,
                    ),
                    center = Offset(cx, cy),
                    radius = radius,
                ),
                radius = radius,
                center = Offset(cx, cy),
            )
        }
        // 底部压暗：托住悬浮任务栏与桌面文字
        drawRect(
            brush = Brush.verticalGradient(
                colors = listOf(
                    Color.Transparent,
                    Color.Black.copy(alpha = if (dark) 0.45f else 0.18f),
                ),
                startY = h * 0.55f,
                endY = h,
            ),
        )
    }
}
