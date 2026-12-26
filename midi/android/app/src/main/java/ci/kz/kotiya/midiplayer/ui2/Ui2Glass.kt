package ci.kz.kotiya.midiplayer.ui2

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.FastOutSlowInEasing
import androidx.compose.animation.core.snap
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.animation.expandVertically
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.shrinkVertically
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Slider
import androidx.compose.material3.SliderDefaults
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import ci.kz.kotiya.midiplayer.DesktopStore
import ci.kz.kotiya.midiplayer.Win
import ci.kz.kotiya.midiplayer.ui2.shell.ShellTokens
import ci.kz.kotiya.midiplayer.winGlassBackdrop
import android.os.SystemClock

/**
 * UI2 设计层（安卓全重建路3）。
 *
 * 玻璃铁律：一屏只一层玻璃——窗口本体是唯一真模糊层
 * （winGlassBackdrop 采样桌面+下层窗口，模糊强度用户定
 * 25%，见 [Ui2BlurPercent]）；窗内卡片一律高不透明实色
 * 填充，不再叠第二层透玻璃，避免文字压文字。卡片只用
 * 细高光描边 + 顶部渐变提质感，不透下层内容。
 * 白字压亮底时底色黑覆盖 ≥54% 保 4.5:1（[Ui2Scrim]）。
 */
internal const val Ui2BlurPercent = 25f

internal object Ui2 {
    // 圆角三档与 ShellTokens 同源：卡 28 / 内层与小件 16
    val CardRadius = RoundedCornerShape(ShellTokens.CornerMedium)
    val InnerRadius = RoundedCornerShape(ShellTokens.CornerSmall)
    val SmallRadius = RoundedCornerShape(ShellTokens.CornerSmall)
    val Capsule = RoundedCornerShape(50)

    /** 卡片实色填充：深色中性深灰、浅色近白，均 ≥92% 不透明。 */
    val CardFill: Color
        get() = if (Win.isDark) {
            Color(0xFF262626).copy(alpha = 0.94f)
        } else {
            Color.White.copy(alpha = 0.94f)
        }
    val CardFillSoft: Color
        get() = if (Win.isDark) {
            Color(0xFF2E2E2E).copy(alpha = 0.92f)
        } else {
            Color(0xFFF2F6FB).copy(alpha = 0.94f)
        }
    /** 彩色步骤卡的压暗罩：保证白字对比 ≥4.5:1。 */
    val Scrim: Color get() = Color.Black.copy(alpha = 0.54f)
    val Highlight: Color
        get() = Color.White.copy(alpha = if (Win.isDark) 0.20f else 0.55f)
    val Accent: Color get() = Win.AccentBright
}

/** 窗口玻璃层：唯一真模糊（25%），挂在窗口根表面。 */
@Composable
internal fun Modifier.ui2WindowGlass(
    cornerDp: Float = ShellTokens.WindowCorner.value,
): Modifier {
    // 用户定版模糊 25：与 DesktopStore 同步一次（设置滑杆
    // 改后以用户值为准，这里只在未设置/偏离时不强写，
    // 避免每次重组写盘；集成方启动时调 ensureBlur25）。
    return this.winGlassBackdrop(cornerDp)
}

/** 启动时把窗口模糊定到用户拍板的 25（只写一次）。 */
internal fun ui2EnsureBlur25() {
    if (DesktopStore.config.blurPercent != Ui2BlurPercent) {
        DesktopStore.setBlurPercent(Ui2BlurPercent)
    }
}


/** 防重复点按守卫：窗口期内第二次点按直接吞掉（连点导出/导入/删除
 *  不再重复触发）。步进/测速等需连点的按钮走 repeatable 豁免。 */
internal class Ui2ClickGuard(private val windowMs: Long) {
    private var lastAt = 0L
    fun tryAcquire(): Boolean {
        if (windowMs <= 0L) return true
        val now = SystemClock.elapsedRealtime()
        if (now - lastAt < windowMs) return false
        lastAt = now
        return true
    }
}

/** 按压缩放 0.96 回弹（全 UI2 统一）；优雅动画关时直接到位不回弹。 */
@Composable
internal fun rememberPressScale(
    interaction: MutableInteractionSource,
): Float {
    val pressed by interaction.collectIsPressedAsState()
    val scale by animateFloatAsState(
        if (pressed) 0.96f else 1f,
        if (DesktopStore.config.elegantMotion) {
            spring(dampingRatio = 0.6f, stiffness = 600f)
        } else {
            snap()
        },
        label = "ui2Press",
    )
    return scale
}

/** 实色卡片容器（非玻璃层）：描边+顶部高光渐变。 */
@Composable
internal fun Ui2Card(
    modifier: Modifier = Modifier,
    fill: Color = Ui2.CardFill,
    content: @Composable () -> Unit,
) {
    Box(
        modifier
            .clip(Ui2.CardRadius)
            .background(fill)
            .border(0.5.dp, Ui2.Highlight, Ui2.CardRadius),
    ) {
        Box(
            Modifier.fillMaxWidth().height(46.dp)
                .background(
                    Brush.verticalGradient(
                        listOf(
                            Color.White.copy(alpha = 0.10f),
                            Color.Transparent,
                        ),
                    ),
                ),
        )
        Column(Modifier.padding(ShellTokens.CardPadding)) { content() }
    }
}

/** 主按钮：白实心胶囊黑字（深色）/ 近黑底白字（浅色）。 */
@Composable
internal fun Ui2PrimaryButton(
    text: String,
    modifier: Modifier = Modifier,
    enabled: Boolean = true,
    onClick: () -> Unit,
) {
    val interaction = remember { MutableInteractionSource() }
    val scale = rememberPressScale(interaction)
    val guard = remember { Ui2ClickGuard(500L) }
    Box(
        modifier
            .heightIn(min = ShellTokens.CapsulePrimaryHeight)
            .widthIn(min = ShellTokens.TouchTarget)
            .graphicsLayer { scaleX = scale; scaleY = scale }
            .clip(Ui2.Capsule)
            .background(
                if (enabled) {
                    if (Win.isDark) Color.White else Color(0xFF101418)
                } else {
                    Win.ButtonBg
                },
            )
            .semantics(mergeDescendants = true) {
                contentDescription = text
                if (!enabled) stateDescription = "已禁用"
            }
            .clickable(
                interactionSource = interaction,
                indication = null,
                enabled = enabled,
                role = Role.Button,
            ) { if (guard.tryAcquire()) onClick() }
            .padding(horizontal = ShellTokens.Gap, vertical = 12.dp),
        contentAlignment = Alignment.Center,
    ) {
        Text(
            text,
            color = if (enabled) Win.OnAccent else Win.TextDisabled,
            fontSize = 14.sp,
            fontWeight = FontWeight.Bold,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
        )
    }
}

/** 次按钮：实色胶囊+细描边。[repeatable] 给步进/测速/排序等
 *  需连点的按钮豁免防重复守卫，其余 350ms 内第二次点按吞掉。 */
@Composable
internal fun Ui2GhostButton(
    text: String,
    modifier: Modifier = Modifier,
    enabled: Boolean = true,
    danger: Boolean = false,
    repeatable: Boolean = false,
    onClick: () -> Unit,
) {
    val interaction = remember { MutableInteractionSource() }
    val scale = rememberPressScale(interaction)
    val guard = remember(repeatable) {
        Ui2ClickGuard(if (repeatable) 0L else 350L)
    }
    Box(
        modifier
            .heightIn(min = ShellTokens.CapsuleSecondaryHeight)
            .widthIn(min = ShellTokens.TouchTarget)
            .graphicsLayer { scaleX = scale; scaleY = scale }
            .clip(Ui2.Capsule)
            .background(Ui2.CardFillSoft)
            .border(0.5.dp, Ui2.Highlight, Ui2.Capsule)
            .semantics(mergeDescendants = true) {
                contentDescription = text
                if (!enabled) stateDescription = "已禁用"
            }
            .clickable(
                interactionSource = interaction,
                indication = null,
                enabled = enabled,
                role = Role.Button,
            ) { if (guard.tryAcquire()) onClick() }
            .padding(horizontal = ShellTokens.CardPadding, vertical = 12.dp),
        contentAlignment = Alignment.Center,
    ) {
        Text(
            text,
            color = when {
                !enabled -> Win.TextDisabled
                danger -> Win.Danger
                else -> Win.TextMain
            },
            fontSize = 13.sp,
            fontWeight = FontWeight.SemiBold,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
        )
    }
}

/** 选中胶囊（分段/筛选）：选中白底黑字，未选实色。
 *  外层触控区 48dp、内层视觉胶囊不变高，不撑大筛选行。
 *  large（27.8.7 曲库筛选分段）：视觉胶囊拉满 48dp 高、
 *  最小宽 72dp、字号 15，与 iOS 分段同量级；默认关，
 *  其余调用点视觉零变化。 */
@Composable
internal fun Ui2Chip(
    text: String,
    selected: Boolean,
    modifier: Modifier = Modifier,
    enabled: Boolean = true,
    // 窄窗收纳：内边距 14->10，触控高仍 48 不缩
    compact: Boolean = false,
    large: Boolean = false,
    onClick: () -> Unit,
) {
    val interaction = remember { MutableInteractionSource() }
    val scale = rememberPressScale(interaction)
    val guard = remember { Ui2ClickGuard(250L) }
    Box(
        modifier
            .heightIn(min = ShellTokens.TouchTarget)
            .widthIn(min = ShellTokens.TouchTarget)
            .graphicsLayer { scaleX = scale; scaleY = scale }
            .semantics(mergeDescendants = true) {
                contentDescription = text
                stateDescription = when {
                    !enabled -> "已禁用"
                    selected -> "已选中"
                    else -> "未选中"
                }
            }
            .clickable(
                interactionSource = interaction,
                indication = null,
                enabled = enabled,
                role = Role.Button,
            ) { if (guard.tryAcquire()) onClick() },
        contentAlignment = Alignment.Center,
    ) {
        Box(
            Modifier
                .then(
                    if (large) {
                        Modifier.heightIn(min = 48.dp)
                            .widthIn(min = 72.dp)
                    } else {
                        Modifier
                    },
                )
                .clip(Ui2.Capsule)
                .background(
                    when {
                        selected && Win.isDark -> Color.White
                        selected -> Color(0xFF101418)
                        else -> Ui2.CardFillSoft
                    },
                )
                .border(
                    0.5.dp,
                    if (selected) Color.Transparent else Ui2.Highlight,
                    Ui2.Capsule,
                )
                .padding(
                    horizontal = 16.dp,
                    vertical = 8.dp,
                ),
            contentAlignment = Alignment.Center,
        ) {
            Text(
                text,
                color = when {
                    !enabled -> Win.TextDisabled
                    selected -> Win.OnAccent
                    else -> Win.TextMain
                },
                fontSize = if (large) 15.sp else 13.sp,
                fontWeight = if (selected) FontWeight.Bold else FontWeight.Medium,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
    }
}

/** 开关行：标题+说明+主题色 Switch（非系统绿）。 */
@Composable
internal fun Ui2SwitchRow(
    title: String,
    subtitle: String? = null,
    checked: Boolean,
    enabled: Boolean = true,
    onCheckedChange: (Boolean) -> Unit,
) {
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    Row(
        Modifier.fillMaxWidth()
            .heightIn(min = ShellTokens.TouchTarget)
            .clip(Ui2.InnerRadius)
            .background(
                if (pressed) Ui2.CardFillSoft else Color.Transparent,
            )
            .toggleable(
                value = checked,
                interactionSource = interaction,
                indication = null,
                enabled = enabled,
                role = Role.Switch,
            ) { onCheckedChange(it) }
            .padding(vertical = 6.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Column(Modifier.weight(1f)) {
            Text(title, color = Win.TextMain, fontSize = 14.sp,
                fontWeight = FontWeight.SemiBold, maxLines = 1,
                overflow = TextOverflow.Ellipsis)
            if (subtitle != null) {
                Text(subtitle, color = Win.TextDim, fontSize = 12.sp,
                    maxLines = 2, overflow = TextOverflow.Ellipsis)
            }
        }
        Switch(
            checked = checked,
            // 整行已是开关语义，Switch 本体不再单独收点按防双触发
            onCheckedChange = null,
            enabled = enabled,
            colors = SwitchDefaults.colors(
                checkedThumbColor = Color.White,
                checkedTrackColor = Color(0xFF0E7490),
                uncheckedThumbColor = Win.TextDim,
                uncheckedTrackColor = Win.ButtonBg,
                uncheckedBorderColor = Win.Border,
            ),
        )
    }
}

/** 滑杆行：标题+数值+滑杆，拖动实时回调。 */
@Composable
internal fun Ui2SliderRow(
    title: String,
    valueText: String,
    value: Float,
    range: ClosedFloatingPointRange<Float>,
    enabled: Boolean = true,
    onValueChangeFinished: (() -> Unit)? = null,
    onValueChange: (Float) -> Unit,
) {
    Column(Modifier.fillMaxWidth().padding(vertical = 4.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text(title, color = Win.TextMain, fontSize = 14.sp,
                fontWeight = FontWeight.SemiBold, maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.weight(1f))
            Spacer(Modifier.width(8.dp))
            Text(valueText, color = Win.TextDim, fontSize = 13.sp,
                maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
        Slider(
            value = value.coerceIn(range.start, range.endInclusive),
            onValueChange = onValueChange,
            onValueChangeFinished = onValueChangeFinished,
            valueRange = range,
            enabled = enabled,
            modifier = Modifier.semantics {
                contentDescription = "$title，当前 $valueText"
            },
            colors = SliderDefaults.colors(
                thumbColor = Color.White,
                activeTrackColor = Color(0xFF22A8C7),
                inactiveTrackColor = Win.ButtonBg,
            ),
        )
    }
}

/** 全 UI2 展开/收起同一规格：从触发处长出、收回原处，
 *  不再各面板自定裸时长。进 260 / 出 200，淡入略快于高度。 */
internal object Ui2Motion {
    val Expand = tween<androidx.compose.ui.unit.IntSize>(
        260, easing = FastOutSlowInEasing,
    )
    val Shrink = tween<androidx.compose.ui.unit.IntSize>(
        200, easing = FastOutSlowInEasing,
    )
    val FadeIn = tween<Float>(200)
    val FadeOut = tween<Float>(150)
    const val EnterMs = 260
    const val ExitMs = 200
}

/** 分区标题：粗标题+右侧状态摘要。编号只是装饰小字，
 *  不再渲染（参数保留兼容既有调用）。 */
@Composable
internal fun Ui2SectionHeader(
    number: String,
    title: String,
    summary: String? = null,
) {
    Row(verticalAlignment = Alignment.CenterVertically) {
        Text(title, color = Win.TextMain, fontSize = 16.sp,
            fontWeight = FontWeight.Bold, maxLines = 1,
            overflow = TextOverflow.Ellipsis,
            modifier = Modifier.weight(1f, fill = false))
        if (summary != null) {
            Spacer(Modifier.width(8.dp))
            Text(summary, color = Win.TextDim, fontSize = 12.sp,
                maxLines = 1, overflow = TextOverflow.Ellipsis,
                modifier = Modifier.weight(1f))
        }
    }
}

/** 展开/收起动画容器（步骤卡内容）。 */
@Composable
internal fun Ui2Expand(expanded: Boolean, content: @Composable () -> Unit) {
    AnimatedVisibility(
        visible = expanded,
        enter = expandVertically(
            Ui2Motion.Expand, expandFrom = Alignment.Top,
        ) + fadeIn(Ui2Motion.FadeIn),
        exit = shrinkVertically(
            Ui2Motion.Shrink, shrinkTowards = Alignment.Top,
        ) + fadeOut(Ui2Motion.FadeOut),
    ) {
        Column { content() }
    }
}

/** 状态行：成功绿/警告琥珀/错误红，带淡入。 */
@Composable
internal fun Ui2StatusLine(text: String, isError: Boolean = false) {
    AnimatedVisibility(
        visible = text.isNotBlank(),
        // 高度展开+淡入同步，不再整行突然插入顶走下方内容
        enter = expandVertically(
            Ui2Motion.Expand, expandFrom = Alignment.Top,
        ) + fadeIn(Ui2Motion.FadeIn),
        exit = shrinkVertically(
            Ui2Motion.Shrink, shrinkTowards = Alignment.Top,
        ) + fadeOut(Ui2Motion.FadeOut),
    ) {
        Box(
            Modifier.fillMaxWidth()
                .semantics(mergeDescendants = true) {
                    liveRegion = if (isError) {
                        LiveRegionMode.Assertive
                    } else {
                        LiveRegionMode.Polite
                    }
                    contentDescription = when {
                        text.isBlank() -> ""
                        isError -> "错误：$text"
                        else -> "状态：$text"
                    }
                }
                .clip(Ui2.InnerRadius)
                .background(
                    if (isError) {
                        Color(0xFF5B1F2A).copy(alpha = 0.92f)
                    } else {
                        Ui2.CardFillSoft
                    },
                )
                .border(0.5.dp, Ui2.Highlight, Ui2.InnerRadius)
                .padding(
                    horizontal = ShellTokens.CardPadding,
                    vertical = 12.dp,
                ),
        ) {
            Text(
                text,
                color = if (isError) Color(0xFFF2A9B8) else Win.TextMain,
                fontSize = 13.sp,
            )
        }
    }
}

/** 统一空态：标题+一句指引+可选真动作，居中不堆卡片。
 *  替代拿状态行冒充空态的旧写法，读屏按 polite 播报。 */
@Composable
internal fun Ui2EmptyState(
    title: String,
    hint: String? = null,
    actionText: String? = null,
    onAction: (() -> Unit)? = null,
) {
    Column(
        Modifier.fillMaxWidth()
            .semantics {
                liveRegion = LiveRegionMode.Polite
                contentDescription =
                    if (hint.isNullOrBlank()) title else "$title。$hint"
            }
            // 父级已给页边距：横 0 防双叠，竖 16
            .padding(vertical = ShellTokens.Gap),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Text(
            title, color = Win.TextMain, fontSize = 15.sp,
            fontWeight = FontWeight.SemiBold, maxLines = 2,
            overflow = TextOverflow.Ellipsis,
        )
        if (!hint.isNullOrBlank()) {
            Spacer(Modifier.height(8.dp))
            Text(
                hint, color = Win.TextDim, fontSize = 13.sp,
                maxLines = 3, overflow = TextOverflow.Ellipsis,
            )
        }
        if (actionText != null && onAction != null) {
            Spacer(Modifier.height(16.dp))
            Ui2GhostButton(actionText) { onAction() }
        }
    }
}

/** 入场交错：alpha+上移+微缩放，index 决定延迟档；
 *  优雅动画关时直接到位，不强塞入场动画。 */
@Composable
internal fun Modifier.ui2Enter(index: Int): Modifier {
    val elegant = DesktopStore.config.elegantMotion
    var shown = remember {
        androidx.compose.runtime.mutableStateOf(!elegant)
    }
    androidx.compose.runtime.LaunchedEffect(Unit) { shown.value = true }
    val progress by animateFloatAsState(
        if (shown.value) 1f else 0f,
        if (elegant) {
            tween(
                durationMillis = 340,
                delayMillis = 60 + index.coerceIn(0, 8) * 55,
                easing = FastOutSlowInEasing,
            )
        } else {
            snap()
        },
        label = "ui2Enter",
    )
    return this.graphicsLayer {
        alpha = progress
        translationY = (1f - progress) * 26f
        val s = 0.99f + 0.01f * progress
        scaleX = s
        scaleY = s
    }
}
