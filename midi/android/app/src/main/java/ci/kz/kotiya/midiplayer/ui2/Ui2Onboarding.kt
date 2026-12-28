package ci.kz.kotiya.midiplayer.ui2

import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.ExitTransition
import androidx.compose.animation.EnterTransition
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.displayCutout
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.systemBarsIgnoringVisibility
import androidx.compose.foundation.layout.union
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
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
import ci.kz.kotiya.midiplayer.Ui2AccentStore
import ci.kz.kotiya.midiplayer.Win
import ui.feice.mochi.basic.MochiButton
import ui.feice.mochi.basic.MochiButtonStyle
import ui.feice.mochi.shape.MochiCapsule

/**
 * 开屏引导欢迎页（27.8.28 Duet 风格，双端同步）：
 * 全屏四线交织不规律游荡、串起四页，
 * 无光点粗线速度×2（对齐网站 .347）；口号放第一页，
 * 标题不规则排字（字号错落基线微扰衬线混排）；浅奶油纸+暖墨、深暖黑+暖白，
 * 大标题衬线、大留白。只首次一遍：MainActivity 以
 * duet_onboarding_seen_v1 标记控制自动显示，看完/
 * 跳过落盘永久不再自动弹（升级老用户新标记未看过
 * 也只自动看这一遍，绝不每次启动都放）；设置
 * 「重新观看开屏引导」手动重播，关闭回设置。
 * 线层 Canvas 无指针输入不挡触摸；减少动态效果
 * （动画时长缩放为 0）时静态线。
 *
 * 平板适配（双端口径一致）：以窗口短边判形态，
 * 短边 >=600dp 为平板（iPad / OPPO Pad Mini 横竖屏
 * 均是，手机横屏短边 <600dp 仍按手机紧凑档）；
 * 平板内容限宽 640dp 居中（外加 32dp 页边），
 * 横竖屏同一栏、整组垂直居中留白均衡，不拉伸
 * 不贴底；口号字号随可用宽放大到 46sp 且按
 * 13.45em 字宽反推不溢出不断尾字。线条恒全屏
 * 铺满含系统栏下，内容层避让系统栏/挖孔安全区。
 */
internal object DuetTokens {
    // mono 时整套换灰阶（线走套装线色 9A9A9A、
    // 次线/画布/墨走中性派生），非 mono 原值不变；
    // getter 读 accentID 状态，切换套装即时重组。
    val Orange: Color
        get() = Ui2AccentStore.monoOr(
            Color(0xFFD97757), Win.LineColor,
        )
    /** 橙作选中/页码指示：浅色用深一档保非文本
     * 3:1（D97757 压浅暖卡仅约 2.68:1）；装饰线
     * 仍用 Orange。mono 指示走强调色。 */
    val OrangeIndicator: Color
        get() = Ui2AccentStore.monoOr(
            if (Win.isDark) {
                Color(0xFFD97757)
            } else {
                Color(0xFFB44A24)
            },
            Win.Accent,
        )
    val Gold: Color
        get() = Ui2AccentStore.monoOr(
            Color(0xFFC9A227), Win.AccentSecondary,
        )
    val CanvasDark: Color
        get() = Ui2AccentStore.monoOr(
            Color(0xFF1A1613),
            Ui2AccentStore.canvas(dark = true),
        )
    val CanvasLight: Color
        get() = Ui2AccentStore.monoOr(
            Color(0xFFFAF9F5),
            Ui2AccentStore.canvas(dark = false),
        )
    val InkDark: Color
        get() = Ui2AccentStore.monoOr(
            Color(0xFFF5F0E9), Color(0xFFF2F2F2),
        )
    val InkLight: Color
        get() = Ui2AccentStore.monoOr(
            Color(0xFF2D2520), Color(0xFF1C1C1E),
        )
    val InkSecondaryDark: Color
        get() = Ui2AccentStore.monoOr(
            Color(0xFFBEB2A6), Color(0xFFC7C7CC),
        )
    val InkSecondaryLight: Color
        get() = Ui2AccentStore.monoOr(
            Color(0xFF6E6258), Color(0xFF48484A),
        )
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
private fun irregularTitle(title: String, baseSp: Float) =
    androidx.compose.ui.text.buildAnnotatedString {
        val scales = listOf(1f, 0.82f, 1.12f, 0.9f, 1.05f,
            0.86f, 1.08f, 0.94f, 1f, 0.84f)
        val shifts = listOf(0f, 0.08f, -0.05f, 0.05f, -0.08f,
            0.03f, -0.03f, 0.08f, 0f, -0.05f)
        title.forEachIndexed { i, ch ->
            withStyle(
                androidx.compose.ui.text.SpanStyle(
                    fontSize = (baseSp * scales[i % scales.size]).sp,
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

@OptIn(ExperimentalLayoutApi::class)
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
    val motion = ui2MotionEnabled()
    BoxWithConstraints(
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
        // 三档形态：平板（短边>=600dp，横竖同栏居中）/
        // 手机横屏紧凑（宽>高且短边<600dp，降字号间距
        // 防矮高裁按钮）/ 手机竖屏（原样）。
        val isTabletForm = minOf(maxWidth, maxHeight) >= 600.dp
        val compactLandscape = !isTabletForm && maxWidth > maxHeight
        // 平板口号字号：14 字不规则字宽合计约 13.45em，
        // 按可用内宽/13.72 反推封顶 46sp，窄平板自动
        // 收小保一行不断尾字；大字体缩放下仍可换行，
        // 内容组可纵滚不裁切。
        val titleBaseSp = when {
            isTabletForm -> (minOf(640.dp, maxWidth - 64.dp).value /
                13.72f).coerceIn(38f, 46f)
            compactLandscape -> 30f
            else -> 40f
        }
        val bodySp = when {
            isTabletForm -> 19f
            compactLandscape -> 16f
            else -> 17f
        }
        val padH = if (isTabletForm) 32.dp else 24.dp
        val padV = when {
            isTabletForm -> 32.dp
            compactLandscape -> 16.dp
            else -> 24.dp
        }
        // 内容栏总宽（含页边）：平板内文 640dp 封顶，
        // 手机 680dp 封顶（横屏不拉满整宽）。
        val columnMax = if (isTabletForm) 704.dp else 680.dp
        val buttonH = when {
            isTabletForm -> 60.dp
            compactLandscape -> 52.dp
            else -> 56.dp
        }
        val dragLayer = Modifier.graphicsLayer {
            translationX = dragOffsetPx
            alpha = 1f - (kotlin.math.abs(dragOffsetPx) /
                with(density) { 320.dp.toPx() })
                .coerceIn(0f, 0.35f)
        }

        // 线条全屏铺满（含系统栏/挖孔之下），不避让。
        DuetMultiLines(
            seed = page * 1.7, progress = page.toFloat(),
            modifier = Modifier.fillMaxSize()
                .clearAndSetSemantics { },
        )
        // 内容层避让安全区：系统栏（忽略显隐，瞬时
        // 露出不顶内容，同 MainActivity 口径）+ 挖孔；
        // 横屏挖孔/手势条不压跳过与下一步。
        Box(
            Modifier.fillMaxSize().windowInsetsPadding(
                WindowInsets.systemBarsIgnoringVisibility
                    .union(WindowInsets.displayCutout),
            ),
        ) {
            @Composable
            fun skipButton() {
                if (page < last) {
                    MochiButton(
                        onClick = onFinish,
                        modifier = Modifier.widthIn(min = 64.dp)
                            .semantics {
                                contentDescription = "跳过开屏引导"
                            },
                        style = MochiButtonStyle.Tonal,
                        colors = ui2SecondaryButtonColors(),
                        minHeight = 48.dp,
                    ) {
                        Text(
                            "跳过", color = inkSecondary,
                            fontSize = 16.sp,
                            fontWeight = FontWeight.Medium,
                        )
                    }
                } else {
                    Spacer(Modifier.height(48.dp))
                }
            }

            @Composable
            fun pageContent() {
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
                    Column(
                        verticalArrangement =
                            Arrangement.spacedBy(
                                if (isTabletForm) 12.dp else 8.dp,
                            ),
                    ) {
                        Text(
                            irregularTitle(
                                onboardingPages[current].title,
                                titleBaseSp,
                            ),
                            color = ink,
                            lineHeight = (titleBaseSp * 1.4f).sp,
                        )
                        if (onboardingPages[current].body.isNotEmpty()) {
                            Text(
                                onboardingPages[current].body,
                                color = inkSecondary,
                                fontSize = bodySp.sp,
                                lineHeight = (bodySp * 1.45f).sp,
                            )
                        }
                    }
                }
            }

            @Composable
            fun indicatorAndNext() {
                // 页指示行高 48dp（点本身 8dp 居中），
                // 无障碍整行一元素；下一步 >=52dp。
                Row(
                    horizontalArrangement =
                        Arrangement.spacedBy(8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    modifier = Modifier.height(48.dp).semantics {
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
                MochiButton(
                    onClick = {
                        if (page < last) page++ else onFinish()
                    },
                    modifier = Modifier.fillMaxWidth(),
                    style = MochiButtonStyle.Filled,
                    colors = ui2PrimaryButtonColors(),
                    minHeight = buttonH,
                ) {
                    Text(
                        if (page < last) "下一步" else "开始使用",
                        color = Win.OnAccent,
                        fontSize = 17.sp,
                        fontWeight = FontWeight.SemiBold,
                    )
                }
            }

            if (isTabletForm) {
                // 平板：整组（标题/正文/指示/按钮）限宽
                // 居中、垂直居中，横竖屏留白均衡；大字
                // 体下超高可纵滚，按钮必可达。widthIn
                // 须在 fillMaxWidth 之前才真正封顶
                // （旧 fillMaxSize().widthIn 封顶失效，
                // 平板上整栏拉满整宽）。
                Column(
                    Modifier.align(Alignment.Center)
                        .widthIn(max = columnMax)
                        .fillMaxWidth()
                        .then(dragLayer)
                        .verticalScroll(rememberScrollState())
                        .padding(horizontal = padH, vertical = padV),
                ) {
                    pageContent()
                    Spacer(Modifier.height(24.dp))
                    indicatorAndNext()
                }
                // 跳过钉内容栏右上（与栏同宽对齐），
                // 不贴屏角、不随内容组居中漂移。
                Row(
                    Modifier.align(Alignment.TopCenter)
                        .widthIn(max = columnMax)
                        .fillMaxWidth()
                        .padding(horizontal = padH, vertical = padV),
                ) {
                    Spacer(Modifier.weight(1f))
                    skipButton()
                }
            } else {
                // 手机：原底锚排布，横屏紧凑档降字号/
                // 间距保矮高内按钮不被裁。
                Column(
                    Modifier.align(Alignment.Center)
                        .widthIn(max = columnMax)
                        .fillMaxWidth()
                        .fillMaxHeight()
                        .then(dragLayer)
                        .padding(horizontal = padH, vertical = padV),
                ) {
                    Row(Modifier.fillMaxWidth()) {
                        Spacer(Modifier.weight(1f))
                        skipButton()
                    }
                    Spacer(Modifier.weight(1f))
                    pageContent()
                    Spacer(
                        Modifier.height(
                            if (compactLandscape) 8.dp else 16.dp,
                        ),
                    )
                    indicatorAndNext()
                }
            }
        }
    }
}
