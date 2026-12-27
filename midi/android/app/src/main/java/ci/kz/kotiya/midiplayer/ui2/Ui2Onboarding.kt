package ci.kz.kotiya.midiplayer.ui2

import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import ci.kz.kotiya.midiplayer.Win
import ci.kz.kotiya.midiplayer.rememberReduceMotion
import kotlin.math.cos
import kotlin.math.sin
import ui.feice.mochi.shape.MochiCapsule

/**
 * 开屏引导欢迎页（27.8.28 Duet 风格，双端同步）：
 * 全屏一根陶土橙线伪随机游荡打圈、串起五页，
 * 尾迹渐隐、线头光点；浅奶油纸+暖墨、深暖黑+暖白，
 * 大标题衬线、大留白。只首次一遍：MainActivity 以
 * duet_onboarding_seen_v1 标记控制自动显示，看完/
 * 跳过落盘永久不再自动弹（升级老用户新标记未看过
 * 也只自动看这一遍，绝不每次启动都放）；设置
 * 「重新观看开屏引导」手动重播，关闭回设置。
 * 线层 Canvas 无指针输入不挡触摸；减少动态效果
 * （动画时长缩放为 0）时静态线。
 */
internal object DuetTokens {
    val Orange = Color(0xFFD97757)
    val CanvasDark = Color(0xFF1A1613)
    val CanvasLight = Color(0xFFFAF9F5)
    val InkDark = Color(0xFFF5F0E9)
    val InkLight = Color(0xFF2D2520)
    val InkSecondaryDark = Color(0xFFBEB2A6)
    val InkSecondaryLight = Color(0xFF6E6258)
}

private data class OnboardingPage(val title: String, val body: String)

private val onboardingPages = listOf(
    OnboardingPage("MC音乐工坊", "把 MIDI 带进 Minecraft。"),
    OnboardingPage("导入 MIDI", "多选导入，重复的自动跳过。"),
    OnboardingPage("先听，再导出", "实时预览就是注入后的声音。"),
    OnboardingPage("注入或导出", "批量注入存档，或导出函数与结构。"),
    OnboardingPage("为解决问题的人打造的移动端应用", ""),
)

@Composable
internal fun Ui2Onboarding(onFinish: () -> Unit) {
    val dark = Win.isDark
    val canvas = if (dark) DuetTokens.CanvasDark else DuetTokens.CanvasLight
    val ink = if (dark) DuetTokens.InkDark else DuetTokens.InkLight
    val inkSecondary = if (dark) {
        DuetTokens.InkSecondaryDark
    } else {
        DuetTokens.InkSecondaryLight
    }
    var page by remember { mutableIntStateOf(0) }
    val last = onboardingPages.lastIndex
    Box(
        Modifier.fillMaxSize().background(canvas)
            .pointerInput(page) {
                var total = 0f
                detectHorizontalDragGestures(
                    onDragEnd = {
                        if (total < -80f && page < last) page++
                        if (total > 80f && page > 0) page--
                        total = 0f
                    },
                ) { _, dragAmount -> total += dragAmount }
            },
    ) {
        DuetWanderingLine(
            seed = page * 1.7,
            modifier = Modifier.fillMaxSize()
                .clearAndSetSemantics { },
        )
        Column(
            Modifier.fillMaxSize().widthIn(max = 680.dp)
                .align(Alignment.Center)
                .padding(horizontal = 24.dp, vertical = 24.dp),
        ) {
            Row(Modifier.fillMaxWidth()) {
                Spacer(Modifier.weight(1f))
                if (page < last) {
                    Text(
                        "跳过",
                        color = inkSecondary,
                        fontSize = 16.sp,
                        fontWeight = FontWeight.Medium,
                        modifier = Modifier
                            .clickable { onFinish() }
                            .padding(horizontal = 12.dp, vertical = 12.dp)
                            .semantics {
                                contentDescription = "跳过开屏引导"
                            },
                    )
                } else {
                    Spacer(Modifier.height(44.dp))
                }
            }
            Spacer(Modifier.weight(1f))
            AnimatedContent(
                targetState = page,
                transitionSpec = {
                    fadeIn(tween(300)) togetherWith fadeOut(tween(200))
                },
                label = "onboardingPage",
            ) { current ->
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text(
                        onboardingPages[current].title,
                        color = ink,
                        fontSize = 40.sp,
                        lineHeight = 52.sp,
                        fontWeight = FontWeight.SemiBold,
                        fontFamily = FontFamily.Serif,
                    )
                    if (onboardingPages[current].body.isNotEmpty()) {
                        Text(
                            onboardingPages[current].body,
                            color = inkSecondary,
                            fontSize = 17.sp,
                        )
                    }
                }
            }
            Spacer(Modifier.height(32.dp))
            Row(
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalAlignment = Alignment.CenterVertically,
                modifier = Modifier.semantics {
                    contentDescription =
                        "第 ${page + 1} 页，共 ${onboardingPages.size} 页"
                },
            ) {
                onboardingPages.indices.forEach { i ->
                    Box(
                        Modifier
                            .width(if (i == page) 20.dp else 8.dp)
                            .height(8.dp)
                            .background(
                                if (i == page) {
                                    DuetTokens.Orange
                                } else {
                                    inkSecondary.copy(alpha = 0.4f)
                                },
                                MochiCapsule,
                            ),
                    )
                }
            }
            Spacer(Modifier.height(16.dp))
            Box(
                Modifier.fillMaxWidth().height(56.dp)
                    .background(Win.Accent, MochiCapsule)
                    .clickable {
                        if (page < last) page++ else onFinish()
                    },
                contentAlignment = Alignment.Center,
            ) {
                Text(
                    if (page < last) "下一步" else "开始使用",
                    color = Win.OnAccent,
                    fontSize = 17.sp,
                    fontWeight = FontWeight.SemiBold,
                )
            }
        }
    }
}

/** 橙线游荡层：纯绘制无指针输入，不挡触摸。 */
@Composable
private fun DuetWanderingLine(seed: Double, modifier: Modifier = Modifier) {
    val reduceMotion = rememberReduceMotion()
    val time: Double = if (reduceMotion) {
        6.0
    } else {
        val transition = rememberInfiniteTransition(label = "duetLine")
        val t by transition.animateFloat(
            initialValue = 0f,
            targetValue = 240f,
            animationSpec = infiniteRepeatable(
                animation = tween(240_000, easing = LinearEasing),
                repeatMode = RepeatMode.Restart,
            ),
            label = "duetLineTime",
        )
        t.toDouble()
    }
    Canvas(modifier) {
        fun point(at: Double): Offset {
            val tt = at * 0.55 + seed
            val x = 0.5 + 0.40 * sin(tt * 0.71) +
                0.07 * sin(tt * 1.93 + 1.3)
            val y = 0.48 + 0.40 * sin(tt * 0.53 + 2.1) +
                0.08 * cos(tt * 1.57)
            return Offset(
                (size.width * x).toFloat(),
                (size.height * y).toFloat(),
            )
        }
        val steps = 110
        var previous = point(time - steps * 0.045)
        for (i in 1..steps) {
            val p = point(time - (steps - i) * 0.045)
            val ratio = i.toFloat() / steps
            drawLine(
                color = DuetTokens.Orange.copy(
                    alpha = 0.08f + 0.85f * ratio * ratio,
                ),
                start = previous,
                end = p,
                strokeWidth = 1f + 2.5f * ratio,
                cap = StrokeCap.Round,
            )
            previous = p
        }
        val head = point(time)
        drawCircle(
            DuetTokens.Orange.copy(alpha = 0.10f), 22f, head,
        )
        drawCircle(
            DuetTokens.Orange.copy(alpha = 0.18f), 12f, head,
        )
        drawCircle(DuetTokens.Orange, 4f, head)
    }
}
