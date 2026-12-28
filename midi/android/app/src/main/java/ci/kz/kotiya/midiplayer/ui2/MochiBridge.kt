package ci.kz.kotiya.midiplayer.ui2

import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.ExitTransition
import androidx.compose.animation.EnterTransition
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.widthIn
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.TextUnit
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import ci.kz.kotiya.midiplayer.Win
import ci.kz.kotiya.midiplayer.ui2.shell.ShellTokens
import kotlinx.collections.immutable.persistentListOf
import ui.feice.mochi.basic.MochiButton
import ui.feice.mochi.basic.MochiButtonColors
import ui.feice.mochi.basic.MochiButtonStyle
import ui.feice.mochi.basic.MochiChip
import ui.feice.mochi.basic.MochiChipColors
import ui.feice.mochi.basic.MochiSegmentedControl
import ui.feice.mochi.basic.MochiSegmentedDefaults
import ui.feice.mochi.shape.MochiCapsule
import ui.feice.mochi.shape.MochiRoundedRectangle

/**
 * Mochi Compose 桥接层（27.8.8 第一批）：库组件进窗口内容区，
 * 窗口系统（拖动/缩放/红绿灯/Dock/开始菜单）保留原实现不碰。
 * 桥接只做三件事：保原高度档位、保防连点守卫、保文案语义；
 * 动效/玻璃/圆角/按压反馈由库给（果冻滑块、径向高光、G2 圆角），
 * 比旧自绘胶囊更好。库无对应组件的功能一律保留原实现，一项不少。
 *
 * 按钮只剩一个核心 [MochiBridgeButton]：Ui2Glass 的
 * Ui2PrimaryButton/Ui2GhostButton 与本文件的
 * MochiPrimaryButton/MochiGhostButton/MochiEntryButton
 * 全部委托它，各自只报档位（样式/守卫/高度/字重），
 * 不再五份 MochiButton 拷贝。调用签名全部保留兼容。
 */

/** 正文 G2 圆角单源（Mochi 规范：不用 RoundedCornerShape）。
 *  Ui2Glass 的 Ui2.CardRadius/InnerRadius/SmallRadius 仍是旧
 *  RoundedCornerShape 且不在本线范围，正文一律改用这里三档，
 *  半径与 ShellTokens 同档（卡 28 / 内层 16 / 胶囊）。 */
internal val Ui2CardShape = MochiRoundedRectangle(ShellTokens.CornerMedium)
internal val Ui2InnerShape = MochiRoundedRectangle(ShellTokens.CornerSmall)
internal val Ui2CapsuleShape = MochiCapsule

/**
 * 桥接层显式配色（断 Monet 后不吃库默认种子色）：主按钮
 * 橙底 OnAccent、次按钮 CardFillSoft+TextMain、chip 选中
 * 黑底白字、禁用与次级字拉开档差，全部绑 Win token，
 * 深浅切换随 Win.palette 自动重组。
 */
internal fun ui2PrimaryButtonColors(): MochiButtonColors =
    MochiButtonColors(
        // ProminentGlass：强调 tint 玻璃底 + 高光描边
        container = Win.Accent.copy(alpha = 0.88f),
        content = Win.OnAccent,
        outline = Win.GlassHighlight,
        pressedContainer = Win.Accent.copy(alpha = 0.72f),
        disabledContainer = Win.SelectedSoft,
        disabledContent = Win.TextDisabled,
        glow = Color.White.copy(alpha = 0.12f),
    )

internal fun ui2SecondaryButtonColors(): MochiButtonColors =
    MochiButtonColors(
        // Glass：玻璃填充层 + 高光描边（内容卡不玻璃，
        // 只按钮层玻璃）
        container = Win.GlassFill,
        content = Win.TextMain,
        outline = Win.GlassHighlight,
        pressedContainer = Win.SelectedSoft,
        disabledContainer = Ui2.CardFillSoft.copy(alpha = 0.55f),
        disabledContent = Win.TextDisabled,
        glow = Color.White.copy(alpha = 0.12f),
    )

internal fun ui2ChipColors(): MochiChipColors = MochiChipColors(
    // Chip 玻璃背景层；选中纯黑改强调 tint 玻璃
    container = Win.GlassFill,
    content = Win.TextMain,
    selectedContainer = Win.Accent.copy(alpha = 0.32f),
    selectedContent = Win.TextMain,
    disabledContainer = Ui2.CardFillSoft.copy(alpha = 0.55f),
    disabledContent = Win.TextDisabled,
)

/** 按钮核心：守卫+高度档位+语义统一，样式与文案色由调用方定。
 *  [textColor] 为 null 时不写色、走库内容色（主/入口钮原样）。 */
@Composable
internal fun MochiBridgeButton(
    text: String,
    style: MochiButtonStyle,
    guardMs: Long,
    minHeight: Dp,
    horizontalPadding: Dp,
    fontSize: TextUnit,
    fontWeight: FontWeight,
    modifier: Modifier = Modifier,
    enabled: Boolean = true,
    textColor: Color? = null,
    colors: MochiButtonColors? = null,
    onClick: () -> Unit,
) {
    val guard = remember(guardMs) { Ui2ClickGuard(guardMs) }
    MochiButton(
        onClick = { if (guard.tryAcquire()) onClick() },
        colors = colors ?: ui2SecondaryButtonColors(),
        modifier = modifier
            .heightIn(min = minHeight)
            .widthIn(min = ShellTokens.TouchTarget)
            .semantics(mergeDescendants = true) {
                contentDescription = text
                if (!enabled) stateDescription = "已禁用"
            },
        enabled = enabled,
        style = style,
        minHeight = minHeight,
        contentPadding = PaddingValues(
            horizontal = horizontalPadding, vertical = 0.dp,
        ),
    ) {
        // 状态文案（播放/暂停、导出中/完成等）交叉淡入，不硬切
        val motion = ui2MotionEnabled()
        AnimatedContent(
            targetState = text,
            transitionSpec = {
                if (motion) {
                    fadeIn(tween(140)) togetherWith
                        fadeOut(tween(100))
                } else {
                    EnterTransition.None togetherWith
                        ExitTransition.None
                }
            },
            label = "bridgeButtonText",
        ) { label ->
            if (textColor == null) {
                Text(
                    label, fontSize = fontSize, fontWeight = fontWeight,
                    maxLines = 1, overflow = TextOverflow.Ellipsis,
                )
            } else {
                Text(
                    label, color = textColor, fontSize = fontSize,
                    fontWeight = fontWeight, maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
        }
    }
}

/** 主按钮（原 Ui2PrimaryButton 档位：高 56、守卫 500ms；
 *  正文实色 Filled，玻璃只留浮层）。 */
@Composable
internal fun MochiPrimaryButton(text: String, onClick: () -> Unit) {
    MochiBridgeButton(
        text = text,
        style = MochiButtonStyle.ProminentGlass,
        guardMs = 500L,
        minHeight = 48.dp,
        horizontalPadding = 16.dp,
        fontSize = 14.sp,
        fontWeight = FontWeight.Bold,
        textColor = Win.OnAccent,
        colors = ui2PrimaryButtonColors(),
        onClick = onClick,
    )
}

/** 次按钮（原 Ui2GhostButton 档位：高 44、守卫 350ms；正文实色 Tonal）。 */
@Composable
internal fun MochiGhostButton(text: String, onClick: () -> Unit) {
    MochiBridgeButton(
        text = text,
        style = MochiButtonStyle.Glass,
        guardMs = 350L,
        minHeight = 48.dp,
        horizontalPadding = 16.dp,
        fontSize = 14.sp,
        fontWeight = FontWeight.SemiBold,
        textColor = Win.TextMain,
        colors = ui2SecondaryButtonColors(),
        onClick = onClick,
    )
}

/** 入口胶囊（原歌单·工具：高 48 与筛选行同高，补 350ms 守卫）。 */
@Composable
internal fun MochiEntryButton(text: String, onClick: () -> Unit) {
    MochiBridgeButton(
        text = text,
        style = MochiButtonStyle.Glass,
        guardMs = 350L,
        minHeight = 48.dp,
        horizontalPadding = 16.dp,
        fontSize = 13.sp,
        fontWeight = FontWeight.Bold,
        textColor = Win.TextMain,
        colors = ui2SecondaryButtonColors(),
        onClick = onClick,
    )
}

/**
 * 筛选分段（原三颗 large chip：视觉高 48、守卫 250ms）。
 * 库分段果冻滑块+拖尾+滑选触感，窄窗自适应宽、宽窗不拉满整行
 * （不传 fillMaxWidth，按最长文案收拢，平板平铺左栏不挤爆）。
 */
@Composable
internal fun MochiFilterSegmented(
    labels: List<String>,
    selectedIndex: Int,
    onSelect: (Int) -> Unit,
) {
    // 不加防连点守卫：筛选选中是幂等状态切换，守卫会
    // 吞掉快速改选、果冻滑块动画不可打断显迟钝
    MochiSegmentedControl(
        selectedIndex = selectedIndex,
        onSelect = onSelect,
        items = persistentListOf(*labels.toTypedArray()),
        colors = MochiSegmentedDefaults.colors(
            track = Win.GlassFill,
            thumb = Win.Accent.copy(alpha = 0.32f),
            selectedContent = Win.TextMain,
            content = Win.TextMain,
            shadow = Color.Transparent,
        ),
        behavior = MochiSegmentedDefaults.behavior(
            height = 48.dp,
            segmentPadding = 10.dp,
        ),
    )
}

/** 动作 chip（回收站等非筛选动作：不进分段，触控区保 48）。 */
@Composable
internal fun MochiActionChip(text: String, onClick: () -> Unit) {
    val guard = remember { Ui2ClickGuard(250L) }
    // 外层本身可点，48 热区名实相符（旧版只撑尺寸）。
    Box(
        Modifier.heightIn(min = 48.dp).widthIn(min = 48.dp)
            .clickable(
                interactionSource = remember {
                    MutableInteractionSource()
                },
                indication = null,
                role = Role.Button,
            ) { if (guard.tryAcquire()) onClick() }
            .semantics(mergeDescendants = true) {
                contentDescription = text
            },
        contentAlignment = Alignment.Center,
    ) {
        MochiChip(
            label = text,
            selected = false,
            onClick = { if (guard.tryAcquire()) onClick() },
            colors = ui2ChipColors(),
        )
    }
}

/** 裸文本钮统一换 Mochi 液态玻璃钮（热区 ≥44dp）。 */
@Composable
internal fun DuetTextButton(
    text: String,
    color: Color = Win.TextMain,
    enabled: Boolean = true,
    onClick: () -> Unit,
) {
    MochiButton(
        onClick = onClick,
        enabled = enabled,
        modifier = Modifier.heightIn(min = 44.dp)
            .widthIn(min = 44.dp)
            .semantics(mergeDescendants = true) {
                contentDescription = text
            },
        style = MochiButtonStyle.Glass,
        colors = ui2SecondaryButtonColors(),
        minHeight = 44.dp,
        contentPadding = PaddingValues(
            horizontal = 12.dp, vertical = 0.dp,
        ),
    ) {
        Text(
            text, color = color, fontSize = 13.sp,
            fontWeight = FontWeight.Bold, maxLines = 1,
        )
    }
}

/** 勾选统一 MochiCheckbox + 48dp 热区（替代 ☑/☐ 裸文本）。 */
@Composable
internal fun DuetCheckToggle(
    checked: Boolean,
    description: String,
    enabled: Boolean = true,
    onCheckedChange: (Boolean) -> Unit,
) {
    // 外层 toggleable 承接 48 热区（旧版只撑尺寸，
    // 点勾选框外空白无反应）；内芯点击子级消费不双触发。
    Box(
        Modifier.heightIn(min = 48.dp).widthIn(min = 48.dp)
            .toggleable(
                value = checked,
                enabled = enabled,
                interactionSource = remember {
                    MutableInteractionSource()
                },
                indication = null,
                role = Role.Checkbox,
            ) { onCheckedChange(it) }
            .semantics(mergeDescendants = true) {
                contentDescription = description
                stateDescription = if (checked) "已选中" else "未选中"
            },
        contentAlignment = Alignment.Center,
    ) {
        ui.feice.mochi.basic.MochiCheckbox(
            checked = checked,
            onCheckedChange = {
                if (enabled) onCheckedChange(it)
            },
            colors = ui.feice.mochi.basic.MochiCheckboxDefaults.colors(
                checked = Win.Accent,
                checkmark = Win.OnAccent,
                ring = Win.TextDim,
            ),
        )
    }
}
