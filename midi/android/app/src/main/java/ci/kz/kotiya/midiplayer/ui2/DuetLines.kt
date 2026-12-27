package ci.kz.kotiya.midiplayer.ui2

import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.semantics.clearAndSetSemantics
import ci.kz.kotiya.midiplayer.Win
import ci.kz.kotiya.midiplayer.rememberReduceMotion
import kotlin.math.cos
import kotlin.math.sin

/**
 * Duet 多线条（27.8.28）：陶土橙主线 + 细金线 + 暖墨/暖白细线
 * 三线交织不规律游荡，粗细呼吸、错峰生长、线头光点拖尾。
 * [progress] 为滚动/展开/主题切换等外部进度，弹簧跟随可中断
 * （新目标从当前值接续，不排队不跳变）；线到哪哪亮由调用方
 * 以同一 progress 点亮编号/卡片。纯 Canvas 无指针输入不挡
 * 触摸；减少动态效果时静态线；三线合计 200 段封顶守性能。
 */
@Composable
internal fun DuetMultiLines(
    modifier: Modifier = Modifier,
    seed: Double = 0.0,
    progress: Float = 0f,
    intensity: Float = 1f,
) {
    val reduceMotion = rememberReduceMotion()
    val animatedProgress by animateFloatAsState(
        targetValue = progress,
        animationSpec = if (reduceMotion) {
            tween(0)
        } else {
            spring(dampingRatio = 0.82f, stiffness = 90f)
        },
        label = "duetProgress",
    )
    val time: Double = if (reduceMotion) {
        7.0
    } else {
        val transition = rememberInfiniteTransition(label = "duetLines")
        val t by transition.animateFloat(
            initialValue = 0f,
            targetValue = 360f,
            animationSpec = infiniteRepeatable(
                animation = tween(360_000, easing = LinearEasing),
                repeatMode = RepeatMode.Restart,
            ),
            label = "duetLinesTime",
        )
        t.toDouble()
    }
    val dark = Win.isDark
    Canvas(modifier.clearAndSetSemantics { }) {
        // 三线参数：相位/频率/幅度各异，忽近忽远交织分离，
        // 不是对称波浪；生长错峰由 trail 长度与相位差实现。
        val specs = listOf(
            DuetLineSpec(
                DuetTokens.Orange, 0.0, 0.71, 0.53, 0.40, 3.2f, 84, 0.95f,
            ),
            DuetLineSpec(
                DuetTokens.Gold, 2.4, 0.97, 0.67, 0.34, 1.4f, 64, 0.70f,
            ),
            DuetLineSpec(
                if (dark) DuetTokens.InkDark else DuetTokens.InkLight,
                4.9, 0.59, 0.83, 0.30, 1.1f, 52, 0.42f,
            ),
        )
        fun point(spec: DuetLineSpec, at: Double): Offset {
            val tt = at * 0.42 + seed + spec.phase +
                animatedProgress.toDouble() * 1.9
            val x = 0.5 + spec.amp * sin(tt * spec.freqX) +
                0.09 * sin(tt * 1.93 + spec.phase) +
                0.04 * cos(tt * 3.11 + spec.phase * 2.0)
            val y = 0.48 + spec.amp * sin(tt * spec.freqY + 2.1) +
                0.08 * cos(tt * 1.57 + spec.phase) +
                0.035 * sin(tt * 2.71)
            return Offset(
                (size.width * x.coerceIn(0.02, 0.98)).toFloat(),
                (size.height * y.coerceIn(0.02, 0.98)).toFloat(),
            )
        }
        for (spec in specs) {
            val steps = spec.trail
            var previous = point(spec, time - steps * 0.05)
            for (i in 1..steps) {
                val p = point(spec, time - (steps - i) * 0.05)
                val ratio = i.toFloat() / steps
                // 粗细呼吸：沿线与时间双重正弦，不均匀粗细
                val breathe = 0.72f + 0.38f *
                    sin(time * 0.9 + ratio * 9.0 + spec.phase).toFloat()
                drawLine(
                    color = spec.color.copy(
                        alpha = (0.04f + spec.alpha * ratio * ratio) *
                            intensity.coerceIn(0f, 1f),
                    ),
                    start = previous,
                    end = p,
                    strokeWidth = (0.7f + spec.baseWidth * ratio) *
                        breathe,
                    cap = StrokeCap.Round,
                )
                previous = p
            }
            val head = point(spec, time)
            drawCircle(
                spec.color.copy(alpha = 0.10f * intensity),
                20f, head,
            )
            drawCircle(
                spec.color.copy(alpha = 0.18f * intensity),
                11f, head,
            )
            drawCircle(
                spec.color.copy(alpha = intensity.coerceIn(0f, 1f)),
                3.6f, head,
            )
        }
    }
}

private data class DuetLineSpec(
    val color: Color,
    val phase: Double,
    val freqX: Double,
    val freqY: Double,
    val amp: Double,
    val baseWidth: Float,
    val trail: Int,
    val alpha: Float,
)
