package ci.kz.kotiya.midiplayer.ui2

import ci.kz.kotiya.midiplayer.rememberReduceMotion
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.withFrameMillis
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import ci.kz.kotiya.midiplayer.Win
import kotlin.math.cos
import kotlin.math.sin

/**
 * Duet 多线条（只开屏 Ui2Onboarding 用，内容页已删）：
 * 陶土橙主线 + 细金线 + 暖墨/暖白细线共 4 线交织游荡。
 * 每线一条连续实线 Path、每帧恰好 4 次 drawPath：恒定
 * alpha 与粗细（不沿线渐变/呼吸），无分段间隙、无圆点；
 * 每线采样点 <=64（64/56/48/52）。time 与 progress 状态
 * 只在 Canvas draw 阶段读（不 by 委托进组合），逐帧只
 * 失效绘制、不重组整页。生命周期非 RESUMED 立停帧循环
 * （回前台从停处续，不跳变）；减少动态效果时静态线。
 * 纯 Canvas 无指针输入不挡触摸。
 */
@Composable
internal fun DuetMultiLines(
    modifier: Modifier = Modifier,
    seed: Double = 0.0,
    progress: Float = 0f,
    intensity: Float = 1f,
) {
    // 动画总闸：优雅动画关同减动效静态（同 iOS）
    val reduceMotion = rememberReduceMotion() ||
        !ui2MotionEnabled()
    // 不 by 委托：State 本体传进 draw 阶段才读 .value
    val progressState = animateFloatAsState(
        targetValue = progress,
        animationSpec = if (reduceMotion) {
            tween(0)
        } else {
            spring(dampingRatio = 0.82f, stiffness = 90f)
        },
        label = "duetProgress",
    )
    val timeState = remember { mutableFloatStateOf(7f) }
    val context = LocalContext.current
    var resumed by remember { mutableStateOf(false) }
    DisposableEffect(context) {
        val lifecycle =
            (context as? androidx.activity.ComponentActivity)?.lifecycle
        if (lifecycle == null) {
            // 无 Activity 宿主（预览等）：按可见处理
            resumed = true
            onDispose { }
        } else {
            resumed = lifecycle.currentState
                .isAtLeast(Lifecycle.State.RESUMED)
            val observer = LifecycleEventObserver { _, event ->
                // 按事件判，不依赖回调时 currentState 是否已更新
                resumed = when (event) {
                    Lifecycle.Event.ON_RESUME -> true
                    Lifecycle.Event.ON_PAUSE,
                    Lifecycle.Event.ON_STOP,
                    Lifecycle.Event.ON_DESTROY -> false
                    else -> lifecycle.currentState
                        .isAtLeast(Lifecycle.State.RESUMED)
                }
            }
            lifecycle.addObserver(observer)
            onDispose { lifecycle.removeObserver(observer) }
        }
    }
    LaunchedEffect(resumed, reduceMotion) {
        if (!resumed || reduceMotion) return@LaunchedEffect
        // 原口径 360 单位 / 180s = 2 单位每秒；累加实际
        // 帧间隔，非 RESUMED 时循环整体取消、time 冻结。
        // 封顶约 30fps 与 iOS 同口径：120Hz 屏不逐帧重绘
        // 四条路径，开屏线条慢游荡 30fps 足够顺。
        var lastMs = withFrameMillis { it }
        while (true) {
            val frameMs = withFrameMillis { it }
            if (frameMs - lastMs < 33L) continue
            val dtSec = (frameMs - lastMs).coerceIn(0L, 100L) / 1000f
            lastMs = frameMs
            timeState.floatValue += dtSec * 2f
        }
    }
    val dark = Win.isDark
    val paths = remember { List(4) { Path() } }
    Canvas(modifier.clearAndSetSemantics { }) {
        // draw 阶段读状态：只失效绘制，不触发重组
        val time = timeState.floatValue.toDouble()
        val animatedProgress = progressState.value.toDouble()
        val specs = listOf(
            DuetLineSpec(
                DuetTokens.Orange, 0.0, 0.71, 0.53, 0.64, 6.4f, 64, 4.2, 0.95f,
            ),
            DuetLineSpec(
                DuetTokens.Gold, 2.4, 0.97, 0.67, 0.56, 3.2f, 56, 3.2, 0.75f,
            ),
            DuetLineSpec(
                if (dark) DuetTokens.InkDark else DuetTokens.InkLight,
                4.9, 0.59, 0.83, 0.52, 2.6f, 48, 2.6, 0.50f,
            ),
            DuetLineSpec(
                DuetTokens.Orange, 7.3, 1.13, 0.91, 0.58, 3.6f, 52, 2.9, 0.34f,
            ),
        )
        fun point(spec: DuetLineSpec, at: Double): Offset {
            val tt = at * 0.84 + 0.9 * sin(at * 0.31 + spec.phase) +
                seed + spec.phase + animatedProgress * 1.9
            val x = 0.5 + spec.amp * sin(tt * spec.freqX) +
                0.09 * sin(tt * 1.93 + spec.phase) +
                0.04 * cos(tt * 3.11 + spec.phase * 2.0)
            val y = 0.48 + spec.amp * sin(tt * spec.freqY + 2.1) +
                0.08 * cos(tt * 1.57 + spec.phase) +
                0.035 * sin(tt * 2.71)
            return Offset(
                (size.width * x.coerceIn(-0.18, 1.18)).toFloat(),
                (size.height * y.coerceIn(-0.18, 1.18)).toFloat(),
            )
        }
        val alphaScale = intensity.coerceIn(0f, 1f)
        // 线宽按 dp 口径（同 iOS pt 数值）：旧版直接
        // 把 6.4 当 px，高密度屏只剩约 2.5dp 细线；
        // 平板短边 >=600dp 再随短边放大封顶 1.25 倍，
        // 大屏上线条不显细。只改粗细，轨迹/静态帧不变。
        val shortDp = size.minDimension / density
        val widthFactor = (shortDp / 600f).coerceIn(1f, 1.25f)
        specs.forEachIndexed { index, spec ->
            // 轨迹时间跨度与旧版同口径（点数减少、步距加大
            // 补齐），整线拼一条 Path 一次画完：连续实线。
            val span = spec.span
            val path = paths[index]
            path.reset()
            for (i in 0 until spec.points) {
                val p = point(
                    spec,
                    time - span + span * i / (spec.points - 1),
                )
                if (i == 0) path.moveTo(p.x, p.y)
                else path.lineTo(p.x, p.y)
            }
            drawPath(
                path = path,
                color = spec.color.copy(alpha = spec.alpha * alphaScale),
                style = Stroke(
                    width = spec.width * density * widthFactor,
                    cap = StrokeCap.Round,
                    join = StrokeJoin.Round,
                ),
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
    /** 恒定粗细（dp 口径，绘制时乘 density），不沿线变化。 */
    val width: Float,
    /** 采样点数，<=64。 */
    val points: Int,
    /** 轨迹时间跨度（旧版 trail*0.05，线长不变）。 */
    val span: Double,
    /** 恒定 alpha，不沿线变化。 */
    val alpha: Float,
)
