package ci.kz.kotiya.midiplayer.ui2

import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.ExitTransition
import androidx.compose.animation.EnterTransition
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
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
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import ci.kz.kotiya.midiplayer.Win
import ui.feice.mochi.basic.MochiButton
import ui.feice.mochi.basic.MochiButtonStyle
import ui.feice.mochi.shape.MochiCapsule

/**
 * 开屏引导欢迎页（27.8.28 Duet 风格，双端同步）：
 * 全屏三线交织不规律游荡、串起五页，
 * 无光点粗线速度×2（对齐网站 .347）；口号放第一页，
 * 标题不规则排字（字号错落基线微扰衬线混排）；浅奶油纸+暖墨、深暖黑+暖白，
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
    /** 橙作选中/页码指示：浅色用深一档保非文本
     * 3:1（D97757 压浅暖卡仅约 2.68:1）；装饰线
     * 仍用 Orange。 */
    val OrangeIndicator: Color
        get() = if (ci.kz.kotiya.midiplayer.Win.isDark) {
            Orange
        } else {
            Color(0xFFB44A24)
        }
    val Gold = Color(0xFFC9A227)
    val CanvasDark = Color(0xFF1A1613)
    val CanvasLight = Color(0xFFFAF9F5)
    val InkDark = Color(0xFFF5F0E9)
    val InkLight = Color(0xFF2D2520)
    val InkSecondaryDark = Color(0xFFBEB2A6)
    val InkSecondaryLight = Color(0xFF6E6258)
}

private data class OnboardingPage(val title: String, val body: String)

private val onboardingPages = listOf(
    OnboardingPage(
        "为解决问题的人打造的移动端应用",
        "MC音乐工坊，把 MIDI 带进 Minecraft。",
    ),
    OnboardingPage("导入 MIDI", "多选导入，重复的自动跳过。"),
    OnboardingPage("先听，再导出", "实时预览就是注入后的声音。"),
    OnboardingPage("注入或导出", "批量注入存档，或导出函数与结构。"),
)

/** 不规则排字：字号错落、基线微扰、衬线混排，有骨架的混乱不乱码。 */
private fun irregularTitle(title: String) =
    androidx.compose.ui.text.buildAnnotatedString {
        val scales = listOf(1f, 0.82f, 1.12f, 0.9f, 1.05f,
            0.86f, 1.08f, 0.94f, 1f, 0.84f)
        val shifts = listOf(0f, 0.08f, -0.05f, 0.05f, -0.08f,
            0.03f, -0.03f, 0.08f, 0f, -0.05f)
        title.forEachIndexed { i, ch ->
            withStyle(
                androidx.compose.ui.text.SpanStyle(
                    fontSize = (40f * scales[i % scales.size]).sp,
                    fontWeight = if (i % 3 == 0) {
                        FontWeight.Bold
                    } else {
                        FontWeight.SemiBold
                    },
                    fontFamily = FontFamily.Serif,
                    baselineShift =
                        androidx.compose.ui.text.style.BaselineShift(
                            shifts[i % shifts.size],
                        ),
                ),
            ) { append(ch.toString()) }
        }
    }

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
    // 拖动跟随：内容随手指横移（边界橡皮筋衰减），
    // 松手过 64dp 阈值翻页、未过回弹；cancel 必重置
    // 位移不残留半页。阈值按 dp 不按 px（高密度屏
    // 旧 80px 只有约 27dp，轻碰就翻页）。
    var dragOffsetPx by remember { mutableFloatStateOf(0f) }
    val density = LocalDensity.current
    Box(
        Modifier.fillMaxSize().background(canvas)
            .pointerInput(page, density) {
                var total = 0f
                val thresholdPx = with(density) { 64.dp.toPx() }
                detectHorizontalDragGestures(
                    onDragStart = { total = 0f },
                    onDragEnd = {
                        if (total < -thresholdPx && page < last) page++
                        if (total > thresholdPx && page > 0) page--
                        total = 0f
                        dragOffsetPx = 0f
                    },
                    onDragCancel = {
                        total = 0f
                        dragOffsetPx = 0f
                    },
                ) { _, dragAmount ->
                    total += dragAmount
                    val atEdge = (page == 0 && total > 0f) ||
                        (page == last && total < 0f)
                    dragOffsetPx = if (atEdge) {
                        total * 0.35f
                    } else {
                        total
                    }
                }
            },
    ) {
        DuetMultiLines(
            seed = page * 1.7, progress = page.toFloat(),
            modifier = Modifier.fillMaxSize()
                .clearAndSetSemantics { },
        )
        Column(
            Modifier.fillMaxSize().widthIn(max = 680.dp)
                .align(Alignment.Center)
                .graphicsLayer {
                    translationX = dragOffsetPx
                    alpha = 1f - (kotlin.math.abs(dragOffsetPx) /
                        with(density) { 320.dp.toPx() })
                        .coerceIn(0f, 0.35f)
                }
                .padding(horizontal = 24.dp, vertical = 24.dp),
        ) {
            Row(Modifier.fillMaxWidth()) {
                Spacer(Modifier.weight(1f))
                if (page < last) {
                    MochiButton(
                        onClick = onFinish,
                        modifier = Modifier.semantics {
                            contentDescription = "跳过开屏引导"
                        },
                        style = MochiButtonStyle.Tonal,
                        colors = ui2SecondaryButtonColors(),
                        minHeight = 44.dp,
                    ) {
                        Text(
                            "跳过", color = inkSecondary,
                            fontSize = 16.sp,
                            fontWeight = FontWeight.Medium,
                        )
                    }
                } else {
                    Spacer(Modifier.height(44.dp))
                }
            }
            Spacer(Modifier.weight(1f))
            val motion = ui2MotionEnabled()
            AnimatedContent(
                targetState = page,
                transitionSpec = {
                    if (motion) {
                        fadeIn(tween(300)) togetherWith
                            fadeOut(tween(200))
                    } else {
                        EnterTransition.None togetherWith
                            ExitTransition.None
                    }
                },
                label = "onboardingPage",
            ) { current ->
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text(
                        irregularTitle(onboardingPages[current].title),
                        color = ink,
                        lineHeight = 56.sp,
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
                                    DuetTokens.OrangeIndicator
                                } else {
                                    inkSecondary.copy(alpha = 0.4f)
                                },
                                MochiCapsule,
                            ),
                    )
                }
            }
            Spacer(Modifier.height(16.dp))
            MochiButton(
                onClick = { if (page < last) page++ else onFinish() },
                modifier = Modifier.fillMaxWidth(),
                style = MochiButtonStyle.Filled,
                colors = ui2PrimaryButtonColors(),
                minHeight = 56.dp,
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
