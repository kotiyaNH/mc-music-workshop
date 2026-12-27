package ci.kz.kotiya.midiplayer.ui2.shell

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.FastOutSlowInEasing
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.animation.expandVertically
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.scaleIn
import androidx.compose.animation.scaleOut
import androidx.compose.animation.shrinkVertically
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Article
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Description
import androidx.compose.material.icons.filled.Edit
import androidx.compose.material.icons.filled.Fullscreen
import androidx.compose.material.icons.filled.FullscreenExit
import androidx.compose.material.icons.filled.FileDownload
import androidx.compose.material.icons.filled.GraphicEq
import androidx.compose.material.icons.filled.HelpOutline
import androidx.compose.material.icons.filled.History
import androidx.compose.material.icons.filled.Info
import androidx.compose.material.icons.filled.LibraryMusic
import androidx.compose.material.icons.filled.Lyrics
import androidx.compose.material.icons.filled.MusicNote
import androidx.compose.material.icons.filled.OpenInNew
import androidx.compose.material.icons.filled.Piano
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material.icons.filled.Remove
import androidx.compose.material.icons.filled.PowerSettingsNew
import androidx.compose.material.icons.filled.Search
import androidx.compose.material.icons.filled.Settings
import androidx.compose.material.icons.filled.SwapHoriz
import androidx.compose.material.icons.filled.Tune
import androidx.compose.material.icons.filled.UploadFile
import androidx.compose.material.icons.filled.VerticalAlignTop
import androidx.compose.material.icons.filled.ViewInAr
import androidx.compose.material.icons.filled.ViewModule
import androidx.compose.material.icons.filled.Waves
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MenuDefaults
import androidx.compose.material3.ripple
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.TransformOrigin
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import ci.kz.kotiya.midiplayer.ExportHistoryStore
import ci.kz.kotiya.midiplayer.core2.CoreLibrary
import ci.kz.kotiya.midiplayer.core2.CorePlayer
import ci.kz.kotiya.midiplayer.core2.CoreTrack
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import ui.feice.mochi.basic.MochiAvatar
import ui.feice.mochi.basic.MochiButton
import ui.feice.mochi.basic.MochiButtonColors
import ui.feice.mochi.basic.MochiButtonStyle
import ui.feice.mochi.basic.MochiEmptyState
import ui.feice.mochi.basic.MochiIconButton
import ui.feice.mochi.basic.MochiItem
import ui.feice.mochi.basic.MochiSearchBar
import ui.feice.mochi.basic.MochiSurface
import ui.feice.mochi.shape.MochiCapsule
import ui.feice.mochi.shape.MochiRoundedRectangle
import ui.feice.mochi.theme.MochiDefaults

/** 导入动作：必填非空，杜绝死按钮（parent 接文件选择器）。 */
data class ShellImportActions(
    val onImportMidi: () -> Unit,
    val onImportSoundFont: () -> Unit,
    val onImportSyncPackage: () -> Unit,
)

/** Dock 右圆钮封面状态：无播放曲时 parent 传曲库首曲。 */
data class ShellCoverState(
    val title: String,
    val accent: Color,
    val isPlaying: Boolean,
    val progress: Float,
    /** 解析/SF2 加载中（同 Studio 准备态口径）。 */
    val isPreparing: Boolean = false,
)

fun Win2Kind.icon(): ImageVector = when (this) {
    Win2Kind.LIBRARY -> Icons.Filled.LibraryMusic
    Win2Kind.WORKSHOP -> Icons.Filled.ViewInAr
    Win2Kind.SEARCH -> Icons.Filled.Search
    Win2Kind.CONTROL -> Icons.Filled.ViewModule
    Win2Kind.TRANSPORT -> Icons.Filled.PlayArrow
    Win2Kind.PROJECT -> Icons.Filled.GraphicEq
    Win2Kind.ROLL -> Icons.Filled.Piano
    Win2Kind.MIXER -> Icons.Filled.Tune
    Win2Kind.SCORE -> Icons.Filled.MusicNote
    Win2Kind.LYRICS -> Icons.Filled.Lyrics
    Win2Kind.EDITOR -> Icons.Filled.Edit
    Win2Kind.SOUND -> Icons.Filled.Waves
    Win2Kind.SETTINGS -> Icons.Filled.Settings
    Win2Kind.ABOUT -> Icons.Filled.Info
    Win2Kind.LICENSE -> Icons.Filled.Description
    Win2Kind.HELP -> Icons.Filled.HelpOutline
}

private fun Win2Kind.tileColor(): Color = when (this) {
    Win2Kind.LIBRARY -> Color(0xFF315C9E)
    Win2Kind.WORKSHOP -> Color(0xFF8A4B2A)
    Win2Kind.SEARCH -> Color(0xFF2F6F73)
    Win2Kind.CONTROL -> Color(0xFF5B4B9E)
    Win2Kind.TRANSPORT -> Color(0xFF2E7D5B)
    Win2Kind.PROJECT -> Color(0xFF35618E)
    Win2Kind.ROLL -> Color(0xFF6D4C8F)
    Win2Kind.MIXER -> Color(0xFF7A5A2E)
    Win2Kind.SCORE -> Color(0xFF4E6E46)
    Win2Kind.LYRICS -> Color(0xFF7A4A6E)
    Win2Kind.EDITOR -> Color(0xFF8E3F5C)
    Win2Kind.SOUND -> Color(0xFF2E6E8E)
    Win2Kind.SETTINGS -> Color(0xFF4A5568)
    Win2Kind.ABOUT -> Color(0xFF3E6B8F)
    Win2Kind.LICENSE -> Color(0xFF5E5A4E)
    Win2Kind.HELP -> Color(0xFF2F7A6B)
}

/**
 * 壳层 Mochi 按钮配色：按钮都坐在已模糊的玻璃胶囊/面板里，
 * 底色保持半透明透出下层玻璃，故用 Tonal 纯色绘制而非
 * Glass 样式（玻璃样式会把半透明底色垫成不透明色块，
 * 与胶囊玻璃叠成两层实色）；按压放大/跟手/高光/触感
 * 仍由 Mochi 给。莫奈取色由 MainActivity 的 MochiTheme
 * （MonetSystem/Light/Dark）统一供给，此处只定明暗语义色。
 */
internal fun shellMochiColors(
    container: Color,
    content: Color,
): MochiButtonColors = MochiButtonColors(
    container = container,
    content = content,
    // 零装饰描边：outline 恒透明，靠底色色阶区分
    outline = Color.Transparent,
    pressedContainer = ShellTokens.TextPrimary.copy(alpha = 0.08f),
    glow = Color.White.copy(alpha = 0.12f),
    disabledContainer = container,
    disabledContent = content.copy(alpha = 0.38f),
)

/**
 * 窗口长按菜单项（Dock 图标/桌面图标共用，Win11 任务栏
 * 右键同口径）：只列当前状态真能执行的动作，关闭为
 * 破坏性项并以分隔线隔开；动作直达 Win2Manager，
 * 窗口拖动/缩放/位置恢复逻辑一概不碰。
 */
internal fun windowContextMenuItems(
    kind: Win2Kind,
    running: Boolean,
    minimized: Boolean,
    maximized: Boolean,
    focused: Boolean,
    onOpen: () -> Unit,
    onToggleMaximize: () -> Unit,
    onMinimize: () -> Unit,
    onClose: () -> Unit,
): List<MochiItem> {
    val items = mutableListOf<MochiItem>()
    when {
        !running -> items += MochiItem(
            label = "打开窗口",
            icon = { tint ->
                Icon(kind.icon(), contentDescription = null, tint = tint, modifier = Modifier.size(20.dp))
            },
            onClick = onOpen,
        )
        minimized -> items += MochiItem(
            label = "还原窗口",
            icon = { tint ->
                Icon(Icons.Filled.OpenInNew, contentDescription = null, tint = tint, modifier = Modifier.size(20.dp))
            },
            onClick = onOpen,
        )
        !focused -> items += MochiItem(
            label = "置顶窗口",
            icon = { tint ->
                Icon(Icons.Filled.VerticalAlignTop, contentDescription = null, tint = tint, modifier = Modifier.size(20.dp))
            },
            onClick = onOpen,
        )
    }
    if (running) {
        items += MochiItem(
            label = if (maximized) "还原大小" else "最大化",
            icon = { tint ->
                Icon(
                    if (maximized) Icons.Filled.FullscreenExit else Icons.Filled.Fullscreen,
                    contentDescription = null, tint = tint, modifier = Modifier.size(20.dp),
                )
            },
            checked = maximized,
            onClick = onToggleMaximize,
        )
        if (!minimized) {
            items += MochiItem(
                label = "最小化",
                icon = { tint ->
                    Icon(Icons.Filled.Remove, contentDescription = null, tint = tint, modifier = Modifier.size(20.dp))
                },
                onClick = onMinimize,
            )
        }
        items += MochiItem(
            label = "关闭窗口",
            destructive = true,
            divider = true,
            icon = { tint ->
                Icon(Icons.Filled.Close, contentDescription = null, tint = tint, modifier = Modifier.size(20.dp))
            },
            onClick = onClose,
        )
    }
    return items
}

/**
 * Windows 11 式底部居中任务栏：一整条悬浮玻璃胶囊居中，
 * 内含四格开始按钮、固定/运行窗口、分隔线与圆形封面进度钮。
 * 平板横屏不贴边、不靠左，空间利用与 Win11 一致。
 * 原生口径（27.8.11 kotiya 真机反馈「全都没有反馈、点开
 * 也没功能」，要求底下也用原生的）：胶囊补真背景模糊
 * （与窗口/开始菜单同采样环境光底布）；开始钮/Dock 图标/
 * 封面钮全换原生 combinedClickable（按压加深+缩放+波纹+
 * 形变，触感只在状态改变时），封面进度换原生
 * CircularProgressIndicator，Dock
 * 图标长按出原生 DropdownMenu 窗口菜单。整条不换
 * MochiTabBar：它强制单选、无横滚、格宽固定，装不下
 * 固定+运行最多 16 窗、也表达不了无焦点/最小化态，
 * 硬套必丢横滚与点按最小化语义，故胶囊结构保留。
 */
@Composable
fun ShellDock(
    manager: Win2Manager,
    hiddenKinds: Set<Win2Kind> = emptySet(),
    cover: ShellCoverState,
    startMenuOpen: Boolean,
    onToggleStartMenu: () -> Unit,
    onCoverClick: () -> Unit,
    onDismissStartMenu: () -> Unit = {},
    modifier: Modifier = Modifier,
    desktopWidthDp: Float = 1280f,
    ambient: AmbientLayer = AmbientLayer(),
) {
    // 图标槽随屏宽分档（手机 48 / 竖屏平板 48 / 横屏 50 / 大平板 52），
    // 触控区始终 >=48dp；窗口开多了图标行横向滚动，开始钮与封面钮
    // 固定两端不被挤出屏外（原固定 48 槽开满 15 窗需约 900dp 必溢出）。
    val slotDp = when {
        desktopWidthDp >= ShellTokens.LargeTabletWidthDp -> 52.dp
        desktopWidthDp >= ShellTokens.TabletLandscapeWidthDp -> 50.dp
        desktopWidthDp >= ShellTokens.TabletMinWidthDp -> 48.dp
        else -> 48.dp
    }
    // 隐藏模块即时从 Dock 消失（固定位与运行位都不列）
    val pinned = listOf(
        Win2Kind.LIBRARY, Win2Kind.WORKSHOP, Win2Kind.SEARCH, Win2Kind.CONTROL,
    ).filter { it !in hiddenKinds }
    val running = Win2Kind.entries.filter {
        it !in pinned && it !in hiddenKinds && manager.state(it).open
    }
    // 选中同源（Mochi 规范）：选中底块/前景全走库默认，
    // 不再自配实色底+玻璃色字；莫奈取色仍由主题供给
    val selectedBg = Color.Black // 27.8.21 同iOS黑滑块白字
    val selectedFg = Color.White
    Row(
        modifier
            .padding(bottom = ShellTokens.DockBottomMargin)
            .widthIn(
                max = (desktopWidthDp - ShellTokens.PageMargin.value * 2f)
                    .coerceAtLeast(240f).dp,
            )
            // 阴影白名单：浮动栏外框可有、不重于 raised；
            // 0.7.0 无公开 drawMochiShadow，保留 shadow 降柔 18→8
            .shadow(8.dp, MochiRoundedRectangle(ShellTokens.DockCorner))
            .height(ShellTokens.DockHeight)
            .clip(MochiRoundedRectangle(ShellTokens.DockCorner))
            // 真玻璃：采样环境光底布模糊（旧版 Dock 只有半透明
            // tint 无模糊，与窗口/开始菜单不一致）；有模糊垫底
            // tint 略降透出环境光，API<31 自动降级纯 tint。
            .windowGlassBlur(ambient, ShellTokens.DockCorner.value) { false }
            .background(ShellTokens.GlassTint.copy(alpha = 0.18f)) // 27.8.20 同iOS胶囊透玻璃
            .padding(horizontal = ShellTokens.TitleGap),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(ShellTokens.IconGap),
    ) {
        DockNativeButton(
            onClick = onToggleStartMenu,
            // 开/关菜单是状态改变，轻点震一次
            clickHaptic = true,
            size = slotDp,
            // 同心内缩：外圆角 28 − 横向内边距 8 = 20
            shape = MochiRoundedRectangle(ShellTokens.DockInnerCorner),
            container = if (startMenuOpen) {
                selectedBg
            } else {
                ShellTokens.TextPrimary.copy(alpha = 0.10f)
            },
            // 已打开是选中态，按压再压暗一档仍看得见
            pressedContainer = if (startMenuOpen) {
                selectedBg.copy(alpha = 0.72f)
            } else {
                ShellTokens.TextPrimary.copy(alpha = 0.32f)
            },
            contentDescription = "开始菜单",
            stateDescription = if (startMenuOpen) "已打开" else "已关闭",
        ) {
            WindowsMark(
                color = if (startMenuOpen) selectedFg else ShellTokens.TextPrimary,
            )
        }
        DockDivider()
        Row(
            Modifier
                .weight(1f, fill = false)
                .horizontalScroll(rememberScrollState()),
            horizontalArrangement = Arrangement.spacedBy(ShellTokens.IconGap),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            for (kind in pinned + running) {
                DockIcon(
                    kind = kind,
                    slotDp = slotDp,
                    running = manager.state(kind).open,
                    minimized = manager.state(kind).minimized,
                    maximized = manager.state(kind).maximized,
                    focused = manager.focused == kind &&
                        !manager.state(kind).minimized,
                    onClick = {
                        // 菜单开着点 Dock 先关菜单，不盖新窗
                        onDismissStartMenu()
                        manager.dockTap(kind)
                    },
                    onMenuAction = { action ->
                        onDismissStartMenu()
                        action()
                    },
                    manager = manager,
                )
            }
        }
        DockDivider()
        DockNativeButton(
            onClick = {
                onDismissStartMenu()
                onCoverClick()
            },
            size = slotDp,
            shape = MochiCapsule,
            container = Color.Transparent,
            pressedContainer = ShellTokens.TextPrimary.copy(alpha = 0.32f),
            contentDescription = "当前曲目 ${cover.title}",
            stateDescription = when {
                cover.isPreparing -> "准备中"
                cover.isPlaying -> "正在播放"
                else -> "已暂停"
            },
        ) {
            // 原生环形进度：轨道/进度色沿用旧口径；准备中
            // 中心转圈（同 Studio/曲库列表），不与暂停混淆。
            Box(
                Modifier.size(slotDp - 2.dp),
                contentAlignment = Alignment.Center,
            ) {
                CircularProgressIndicator(
                    progress = { cover.progress.coerceIn(0f, 1f) },
                    modifier = Modifier.fillMaxSize(),
                    color = ShellTokens.TextPrimary,
                    strokeWidth = 2.dp,
                    trackColor = ShellTokens.TextPrimary.copy(alpha = 0.25f),
                )
                Box(
                    Modifier
                        .size(slotDp - 8.dp)
                        .clip(MochiCapsule)
                        .background(cover.accent.copy(alpha = 0.88f)),
                    contentAlignment = Alignment.Center,
                ) {
                    if (cover.isPreparing) {
                        CircularProgressIndicator(
                            color = Color.White,
                            strokeWidth = 2.dp,
                            modifier = Modifier.size(19.dp),
                        )
                    } else {
                        Icon(
                            Icons.Filled.MusicNote,
                            contentDescription = null,
                            tint = Color.White,
                            modifier = Modifier.size(19.dp),
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun WindowsMark(color: Color) {
    Canvas(Modifier.size(22.dp)) {
        val gap = 2.dp.toPx()
        val cell = (size.width - gap) / 2f
        for (row in 0..1) {
            for (col in 0..1) {
                drawRect(
                    color = color,
                    topLeft = Offset(col * (cell + gap), row * (cell + gap)),
                    size = Size(cell, cell),
                )
            }
        }
    }
}

@Composable
private fun DockDivider() {
    Box(
        Modifier
            .width(0.5.dp)
            .height(32.dp)
            .background(ShellTokens.TextPrimary.copy(alpha = 0.16f)),
    )
}

/**
 * Dock 原生按钮（27.8.11）：combinedClickable 真点按/长按，
 * 按下即加深底色（pressedContainer）+ 缩到 0.92 + 原生
 * 波纹；触感只在
 * 状态改变时（[clickHaptic] 由调用方按切换与否给，点
 * 已选中/普通轻点不震），长按到阈值震并出菜单。旧
 * MochiIconButton 按压底色只有 8% 透明（shellMochiColors
 * pressedContainer alpha 0.08，库里再乘 pressAmount），
 * 玻璃胶囊上几乎看不见、且库内 playTapHaptic 未接线无
 * 震动，真机反馈「全都没有反馈」。选中/运行态由调用方
 * container 表达（选中走 MochiDefaults 同源色、运行小点）。
 */
@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun DockNativeButton(
    onClick: () -> Unit,
    size: androidx.compose.ui.unit.Dp,
    clickHaptic: Boolean = false,
    shape: androidx.compose.ui.graphics.Shape,
    container: Color,
    pressedContainer: Color,
    contentDescription: String,
    stateDescription: String,
    onLongClick: (() -> Unit)? = null,
    content: @Composable () -> Unit,
) {
    val haptic = LocalHapticFeedback.current
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    // 27.8.21 液态形变：压到 0.88 弹簧过冲弹回，
    // 旧 tween110 缩 0.92 真机看不出动效
    val scale by animateFloatAsState(
        targetValue = if (pressed) 0.88f else 1f,
        animationSpec = spring(
            dampingRatio = 0.55f, stiffness = 400f),
        label = "dockPressScale",
    )
    val bg by animateColorAsState(
        targetValue = if (pressed) pressedContainer else container,
        animationSpec = spring(
            dampingRatio = 0.7f, stiffness = 400f),
        label = "dockPressBg",
    )
    Box(
        Modifier
            .size(size)
            // 指尖形变在最外层：整钮（含底色）一起弹性
            // 形变，现有缩放/波纹/加深原样保留叠加
            .graphicsLayer {
                scaleX = scale
                scaleY = scale
            }
            .clip(shape)
            .background(bg)
            .combinedClickable(
                interactionSource = interaction,
                indication = ripple(
                    bounded = true,
                    color = ShellTokens.TextPrimary,
                ),
                onClick = {
                    // 触感只在状态改变时：切换/开合才震，
                    // 已选中再点与普通轻点不震
                    if (clickHaptic) {
                        haptic.performHapticFeedback(
                            HapticFeedbackType.LongPress,
                        )
                    }
                    onClick()
                },
                onLongClick = onLongClick?.let { longClick ->
                    {
                        haptic.performHapticFeedback(
                            HapticFeedbackType.LongPress,
                        )
                        longClick()
                    }
                },
            )
            .semantics(mergeDescendants = true) {
                this.contentDescription = contentDescription
                this.stateDescription = stateDescription
            },
        contentAlignment = Alignment.Center,
    ) {
        content()
    }
}

@Composable
private fun DockIcon(
    kind: Win2Kind,
    slotDp: androidx.compose.ui.unit.Dp,
    running: Boolean,
    minimized: Boolean,
    maximized: Boolean,
    focused: Boolean,
    onClick: () -> Unit,
    onMenuAction: (() -> Unit) -> Unit,
    manager: Win2Manager,
) {
    // 长按窗口菜单（原生 DropdownMenu，点按语义不变）：
    // 打开/还原/置顶/最大化/最小化/关闭直达 manager，与
    // windowContextMenuItems（桌面图标长按）同一套动作与
    // 可见条件；横滚中移动过阈值 combinedClickable 自动
    // 放弃、滚动照常接管，不误触。
    var menuOpen by remember { mutableStateOf(false) }
    val haptic = LocalHapticFeedback.current
    // 选中同源：聚焦底块/前景走库默认（同开始钮）
    val selectedBg = Color.Black // 27.8.21 同iOS黑滑块白字
    val selectedFg = Color.White
    fun menuAction(action: () -> Unit) {
        menuOpen = false
        // 菜单项都是窗口状态改变（开/关/最小化等），震一次
        haptic.performHapticFeedback(HapticFeedbackType.LongPress)
        onMenuAction(action)
    }
    Box {
        DockNativeButton(
            onClick = onClick,
            onLongClick = { menuOpen = true },
            // 切换/打开/还原才震；点已聚焦（当前选中）不震，
            // 其最小化语义不变（dockTap 原样）
            clickHaptic = !focused,
            size = slotDp,
            // 同心内缩：外圆角 28 − 横向内边距 8 = 20
            shape = MochiRoundedRectangle(ShellTokens.DockInnerCorner),
            container = if (focused) selectedBg else Color.Transparent,
            pressedContainer = if (focused) {
                selectedBg.copy(alpha = 0.72f)
            } else {
                ShellTokens.TextPrimary.copy(alpha = 0.32f)
            },
            contentDescription = kind.title,
            stateDescription = when {
                focused -> "当前窗口"
                minimized -> "已最小化"
                running -> "已打开"
                else -> "未打开"
            },
        ) {
            Column(horizontalAlignment = Alignment.CenterHorizontally) {
                Icon(
                    kind.icon(),
                    contentDescription = null,
                    tint = when {
                        focused -> selectedFg
                        running -> ShellTokens.TextPrimary
                        else -> ShellTokens.TextPrimary.copy(alpha = 0.62f)
                    },
                    modifier = Modifier.size(23.dp),
                )
                Spacer(Modifier.height(ShellTokens.IconGap))
                Box(
                    Modifier
                        .size(5.dp)
                        .background(
                            when {
                                !running -> Color.Transparent
                                focused -> selectedFg
                                else -> ShellTokens.TextPrimary
                            },
                            MochiCapsule,
                        ),
                )
            }
        }
        DropdownMenu(
            expanded = menuOpen,
            onDismissRequest = { menuOpen = false },
            containerColor = ShellTokens.GlassTint,
            shape = MochiRoundedRectangle(ShellTokens.CornerSmall),
        ) {
            val itemColors = MenuDefaults.itemColors(
                textColor = ShellTokens.TextPrimary,
                leadingIconColor = ShellTokens.TextPrimary,
            )
            when {
                !running -> DropdownMenuItem(
                    text = { Text("打开窗口") },
                    leadingIcon = {
                        Icon(
                            kind.icon(), contentDescription = null,
                            modifier = Modifier.size(20.dp),
                        )
                    },
                    colors = itemColors,
                    onClick = { menuAction { manager.open(kind) } },
                )
                minimized -> DropdownMenuItem(
                    text = { Text("还原窗口") },
                    leadingIcon = {
                        Icon(
                            Icons.Filled.OpenInNew,
                            contentDescription = null,
                            modifier = Modifier.size(20.dp),
                        )
                    },
                    colors = itemColors,
                    onClick = { menuAction { manager.open(kind) } },
                )
                !focused -> DropdownMenuItem(
                    text = { Text("置顶窗口") },
                    leadingIcon = {
                        Icon(
                            Icons.Filled.VerticalAlignTop,
                            contentDescription = null,
                            modifier = Modifier.size(20.dp),
                        )
                    },
                    colors = itemColors,
                    onClick = { menuAction { manager.open(kind) } },
                )
            }
            if (running) {
                DropdownMenuItem(
                    text = {
                        Text(if (maximized) "还原大小" else "最大化")
                    },
                    leadingIcon = {
                        Icon(
                            if (maximized) {
                                Icons.Filled.FullscreenExit
                            } else {
                                Icons.Filled.Fullscreen
                            },
                            contentDescription = null,
                            modifier = Modifier.size(20.dp),
                        )
                    },
                    trailingIcon = if (maximized) {
                        {
                            Icon(
                                Icons.Filled.Check,
                                contentDescription = "已最大化",
                                modifier = Modifier.size(18.dp),
                            )
                        }
                    } else {
                        null
                    },
                    colors = itemColors,
                    onClick = {
                        menuAction { manager.toggleMaximize(kind) }
                    },
                )
                if (!minimized) {
                    DropdownMenuItem(
                        text = { Text("最小化") },
                        leadingIcon = {
                            Icon(
                                Icons.Filled.Remove,
                                contentDescription = null,
                                modifier = Modifier.size(20.dp),
                            )
                        },
                        colors = itemColors,
                        onClick = {
                            menuAction { manager.minimize(kind) }
                        },
                    )
                }
                HorizontalDivider(
                    color = ShellTokens.TextPrimary.copy(alpha = 0.16f),
                )
                DropdownMenuItem(
                    text = { Text("关闭窗口") },
                    leadingIcon = {
                        Icon(
                            Icons.Filled.Close,
                            contentDescription = null,
                            modifier = Modifier.size(20.dp),
                        )
                    },
                    colors = MenuDefaults.itemColors(
                        textColor = Color(0xFFE5484D),
                        leadingIconColor = Color(0xFFE5484D),
                    ),
                    onClick = { menuAction { manager.close(kind) } },
                )
            }
        }
    }
}

/**
 * Windows 11 开始菜单：底部居中 640×720 上限的亚克力面板，
 * 顶部搜索、6 列固定应用、双列推荐区，底部独立用户/电源栏。
 * 窄屏按可用宽收缩并减列，标签始终预留两行高度完整显示。
 * Mochi 化：搜索换 MochiSearchBar（清除钮+聚焦取消钮），
 * 磁贴/推荐行换 MochiSurface（按压指示+焦点环），导入/
 * 电源展开项换 MochiButton，用户头像换 MochiAvatar，
 * 无结果换 MochiEmptyState；面板玻璃模糊与布局口径不变，
 * 间距统一 24/16/8/4。
 */
@Composable
fun StartMenu(
    visible: Boolean,
    manager: Win2Manager,
    registered: Set<Win2Kind>,
    importActions: ShellImportActions,
    landscape: Boolean,
    ambient: AmbientLayer,
    onDismiss: () -> Unit,
    modifier: Modifier = Modifier,
    desktopWidthDp: Float = 1280f,
    desktopHeightDp: Float = 800f,
) {
    val context = LocalContext.current
    val library = remember { CoreLibrary(context.applicationContext) }
    val tracks by library.tracks.collectAsState()
    val displayTitles by library.displayTitles.collectAsState()
    val lastPlayed by library.lastPlayed.collectAsState()
    val exports = remember(visible) {
        if (visible) ExportHistoryStore.load(context) else emptyList()
    }
    var query by remember { mutableStateOf("") }
    var powerOpen by remember { mutableStateOf(false) }
    val q = query.trim().lowercase(Locale.ROOT)
    val kinds = Win2Kind.entries.filter { it in registered }
    val filteredKinds = if (q.isEmpty()) kinds else kinds.filter {
        it.title.lowercase(Locale.ROOT).contains(q) || it.name.lowercase(Locale.ROOT).contains(q)
    }
    val filteredTracks = if (q.isEmpty()) emptyList() else tracks.filter { track ->
        val title = displayTitles[track.id] ?: track.title
        title.lowercase(Locale.ROOT).contains(q) ||
            track.id.lowercase(Locale.ROOT).contains(q)
    }.take(8)
    // 关菜单后清搜索/电源展开：等退场播完再清，退场中
    // 不跳变；下次打开是干净的已固定页，不停在旧搜索。
    LaunchedEffect(visible) {
        if (!visible) {
            kotlinx.coroutines.delay(280)
            query = ""
            powerOpen = false
        }
    }
    val recentTracks = remember(tracks, lastPlayed) { library.recentTracks(3) }
    // 选中同源：电源展开态与 Dock 选中同一套库默认色
    val selectedBg = Color.Black // 27.8.21 同iOS黑滑块白字
    val selectedFg = Color.White
    val recentExports = exports.take(3)

    fun play(track: CoreTrack) {
        // 不预记最近播放（失败曲不进最近，核心
        // 解析成功时统一记）
        CorePlayer.playFromLibrary(
            track, tracks,
            resumePosition = library.resumePosition(
                track.id, track.duration,
            ),
        )
        onDismiss()
    }

    AnimatedVisibility(
        visible = visible,
        // 从 Dock 开始钮一侧长出：底边中心为锚上滑+微缩放，
        // 关闭沿同一路径收回 Dock，不再中心缩放。
        enter = fadeIn(tween(200)) + slideInVertically(
            animationSpec = tween(260, easing = FastOutSlowInEasing),
            initialOffsetY = { it / 4 },
        ) + scaleIn(
            tween(260, easing = FastOutSlowInEasing),
            initialScale = 0.97f,
            transformOrigin = TransformOrigin(0.5f, 1f),
        ),
        exit = fadeOut(tween(150)) + slideOutVertically(
            tween(200, easing = FastOutSlowInEasing),
            targetOffsetY = { it / 4 },
        ) + scaleOut(
            tween(200, easing = FastOutSlowInEasing),
            targetScale = 0.97f,
            transformOrigin = TransformOrigin(0.5f, 1f),
        ),
        modifier = modifier,
    ) {
        BoxWithConstraints(
            Modifier
                // 面板自身也封顶，任何调用方都不会把 Win11 菜单拉满屏。
                .widthIn(
                    max = if (desktopWidthDp >= 688f) {
                        ShellTokens.StartMenuMaxWidth
                    } else {
                        (desktopWidthDp - ShellTokens.PageMargin.value * 2f)
                            .coerceAtLeast(240f).dp
                    },
                )
                .fillMaxWidth()
                // 高度随屏高封顶：矮屏（横屏手机）搜索框不被顶出屏外
                .heightIn(
                    max = minOf(
                        ShellTokens.StartMenuMaxHeight.value,
                        desktopHeightDp * 0.88f,
                        desktopHeightDp - ShellTokens.BottomSafeInset.value - 24f,
                    ).coerceAtLeast(180f).dp,
                )
                // 阴影白名单：菜单浮层可有、不重于 raised；
                // 0.7.0 无公开 drawMochiShadow，保留 shadow 降柔 24→12
                .shadow(8.dp, MochiRoundedRectangle(ShellTokens.StartMenuCorner))
                .clip(MochiRoundedRectangle(ShellTokens.StartMenuCorner))
                .windowGlassBlur(ambient, ShellTokens.StartMenuCorner.value) { false }
                .background(ShellTokens.GlassTint.copy(alpha = ShellTokens.StartMenuTintAlpha)),
        ) {
            val panelWidth = maxWidth
            // Win11 固定区为 6 列；只有面板本身变窄时才减列，
            // 避免大屏已封顶 640 却仍按桌面宽误判、或窄窗硬挤 6 列。
            val columns = when {
                panelWidth >= 500.dp -> 6
                panelWidth >= 420.dp -> 5
                panelWidth >= 340.dp -> 4
                else -> 3
            }
            val panelPaddingH = ShellTokens.PageMargin
            val twoColumnRecommend = panelWidth >= 560.dp
            Column(Modifier.fillMaxWidth()) {
              Column(
                Modifier
                    .weight(1f, fill = false)
                    .verticalScroll(rememberScrollState())
                    .padding(
                        start = panelPaddingH,
                        end = panelPaddingH,
                        top = ShellTokens.PageMargin,
                        bottom = ShellTokens.PageMargin,
                    ),
              ) {
                // Mochi 搜索栏：高保 48 触控档（库默认 36 太矮），
                // 内置清除钮只清字、聚焦后滑出取消钮清字收键盘；
                // 回车搜索语义与旧版一致（首个窗口优先，其次曲目）。
                MochiSearchBar(
                    query = query,
                    onQueryChange = { query = it },
                    placeholder = "搜索窗口、曲目",
                    cancelText = "清除搜索",
                    onSearch = {
                        filteredKinds.firstOrNull()?.let {
                            manager.open(it)
                            onDismiss()
                        } ?: filteredTracks.firstOrNull()?.let { play(it) }
                    },
                    onCancel = { query = "" },
                    height = ShellTokens.TouchTarget,
                )
                Spacer(Modifier.height(ShellTokens.Gap))

                if (q.isNotEmpty()) {
                    SectionHeader("搜索结果", "${filteredKinds.size + filteredTracks.size} 项")
                    Spacer(Modifier.height(ShellTokens.TitleGap))
                    if (filteredKinds.isEmpty() && filteredTracks.isEmpty()) {
                        EmptyLine("没有找到窗口或曲目，换个关键词试试")
                    }
                    PinnedGrid(
                        kinds = filteredKinds,
                        columns = columns,
                        manager = manager,
                        onOpen = {
                            manager.open(it)
                            onDismiss()
                        },
                    )
                    for (track in filteredTracks) {
                        RecommendRow(
                            icon = Icons.Filled.MusicNote,
                            title = displayTitles[track.id] ?: track.title,
                            subtitle = track.subtitleFor(
                                displayTitles[track.id] ?: track.title),
                            accent = Color(0xFF315C9E),
                        ) { play(track) }
                    }
                } else {
                    SectionHeader("已固定")
                    Spacer(Modifier.height(ShellTokens.TitleGap))
                    PinnedGrid(
                        kinds = filteredKinds,
                        columns = columns,
                        manager = manager,
                        onOpen = {
                            manager.open(it)
                            onDismiss()
                        },
                    )
                    Spacer(Modifier.height(ShellTokens.Gap))
                    SectionHeader("推荐")
                    Spacer(Modifier.height(ShellTokens.TitleGap))
                    if (twoColumnRecommend) {
                        Row(
                            Modifier.fillMaxWidth(),
                            horizontalArrangement = Arrangement.spacedBy(ShellTokens.Gap),
                        ) {
                            Column(Modifier.weight(1f)) {
                                RecommendGroupTitle("最近曲目")
                                if (recentTracks.isEmpty()) {
                                    RecommendRow(
                                        Icons.Filled.UploadFile,
                                        "导入 MIDI",
                                        "暂无最近曲目",
                                        Color(0xFF2E7D5B),
                                    ) {
                                        importActions.onImportMidi()
                                        onDismiss()
                                    }
                                } else {
                                    for (track in recentTracks) {
                                        RecommendRow(
                                            Icons.Filled.MusicNote,
                                            displayTitles[track.id] ?: track.title,
                                            track.subtitleFor(
                                                displayTitles[track.id]
                                                    ?: track.title),
                                            Color(0xFF315C9E),
                                        ) { play(track) }
                                    }
                                }
                            }
                            Column(Modifier.weight(1f)) {
                                RecommendGroupTitle("最近导出")
                                if (recentExports.isEmpty()) {
                                    RecommendRow(
                                        Icons.Filled.ViewInAr,
                                        "打开 MC 工坊",
                                        "暂无导出记录",
                                        Color(0xFF8A4B2A),
                                    ) {
                                        manager.open(Win2Kind.WORKSHOP)
                                        onDismiss()
                                    }
                                } else {
                                    for (record in recentExports) {
                                        RecommendRow(
                                            Icons.Filled.FileDownload,
                                            record.fileName,
                                            "${record.kind} · ${formatExportTime(record.timeMs)}",
                                            Color(0xFF8A4B2A),
                                        ) {
                                            manager.open(Win2Kind.WORKSHOP)
                                            onDismiss()
                                        }
                                    }
                                }
                            }
                        }
                    } else {
                        RecommendGroupTitle("最近曲目")
                        if (recentTracks.isEmpty()) {
                            RecommendRow(
                                Icons.Filled.UploadFile,
                                "导入 MIDI",
                                "暂无最近曲目",
                                Color(0xFF2E7D5B),
                            ) {
                                importActions.onImportMidi()
                                onDismiss()
                            }
                        } else {
                            for (track in recentTracks) {
                                RecommendRow(
                                    Icons.Filled.MusicNote,
                                    displayTitles[track.id] ?: track.title,
                                    track.subtitleFor(
                                        displayTitles[track.id]
                                            ?: track.title),
                                    Color(0xFF315C9E),
                                ) { play(track) }
                            }
                        }
                        Spacer(Modifier.height(ShellTokens.TitleGap))
                        RecommendGroupTitle("最近导出")
                        if (recentExports.isEmpty()) {
                            RecommendRow(
                                Icons.Filled.ViewInAr,
                                "打开 MC 工坊",
                                "暂无导出记录",
                                Color(0xFF8A4B2A),
                            ) {
                                manager.open(Win2Kind.WORKSHOP)
                                onDismiss()
                            }
                        } else {
                            for (record in recentExports) {
                                RecommendRow(
                                    Icons.Filled.FileDownload,
                                    record.fileName,
                                    "${record.kind} · ${formatExportTime(record.timeMs)}",
                                    Color(0xFF8A4B2A),
                                ) {
                                    manager.open(Win2Kind.WORKSHOP)
                                    onDismiss()
                                }
                            }
                        }
                    }
                    Spacer(Modifier.height(ShellTokens.Gap))
                    Row(
                        Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.spacedBy(ShellTokens.TitleGap),
                    ) {
                        ImportChip(
                            Icons.Filled.UploadFile,
                            "导入 MIDI",
                            Modifier.weight(1f),
                        ) {
                            importActions.onImportMidi()
                            onDismiss()
                        }
                        ImportChip(
                            Icons.Filled.Waves,
                            "导入 .sf2",
                            Modifier.weight(1f),
                        ) {
                            importActions.onImportSoundFont()
                            onDismiss()
                        }
                        ImportChip(
                            Icons.Filled.SwapHoriz,
                            "同步包",
                            Modifier.weight(1f),
                        ) {
                            importActions.onImportSyncPackage()
                            onDismiss()
                        }
                    }
                }

              }
                AnimatedVisibility(
                    visible = powerOpen,
                    // 电源钮在底部栏：面板贴着底栏向上长出、
                    // 向下收回，不再从顶部往下揭。
                    enter = fadeIn(tween(200)) + expandVertically(
                        tween(260, easing = FastOutSlowInEasing),
                        expandFrom = Alignment.Bottom,
                    ),
                    exit = fadeOut(tween(150)) + shrinkVertically(
                        tween(200, easing = FastOutSlowInEasing),
                        shrinkTowards = Alignment.Bottom,
                    ),
                ) {
                    Row(
                        Modifier
                            .fillMaxWidth()
                            .padding(
                                start = panelPaddingH,
                                end = panelPaddingH,
                                top = ShellTokens.TitleGap,
                                bottom = ShellTokens.TitleGap,
                            ),
                        horizontalArrangement = Arrangement.spacedBy(ShellTokens.TitleGap),
                    ) {
                        ImportChip(Icons.Filled.Article, "重置布局", Modifier.weight(1f)) {
                            manager.resetLayout(landscape)
                            powerOpen = false
                            onDismiss()
                        }
                        ImportChip(Icons.Filled.Settings, "设置", Modifier.weight(1f)) {
                            manager.open(Win2Kind.SETTINGS)
                            powerOpen = false
                            onDismiss()
                        }
                        ImportChip(Icons.Filled.Info, "关于", Modifier.weight(1f)) {
                            manager.open(Win2Kind.ABOUT)
                            powerOpen = false
                            onDismiss()
                        }
                    }
                }
                // Win11 底部独立栏：不随上方内容滚动，底色与主区分离。
                Row(
                    Modifier
                        .fillMaxWidth()
                        .background(ShellTokens.StartMenuFooter)
                        .padding(horizontal = panelPaddingH, vertical = ShellTokens.TitleGap),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    MochiButton(
                        onClick = {
                            manager.open(Win2Kind.ABOUT)
                            onDismiss()
                        },
                        modifier = Modifier.semantics(mergeDescendants = true) {
                            contentDescription = "kotiya，打开关于"
                        },
                        style = MochiButtonStyle.Tonal,
                        colors = shellMochiColors(
                            container = Color.Transparent,
                            content = ShellTokens.TextPrimary,
                        ),
                        cornerRadius = ShellTokens.CornerSmall,
                        contentPadding = PaddingValues(
                            horizontal = ShellTokens.TitleGap,
                            vertical = 0.dp,
                        ),
                        minHeight = ShellTokens.TouchTarget,
                    ) {
                        MochiAvatar(
                            initials = "K",
                            size = 36.dp,
                            background = Brush.verticalGradient(
                                listOf(Color(0xFF315C9E), Color(0xFF2F6F73)),
                            ),
                        )
                        Text(
                            "kotiya",
                            color = ShellTokens.TextPrimary,
                            fontSize = 14.sp,
                            fontWeight = FontWeight.SemiBold,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                    }
                    Spacer(Modifier.weight(1f))
                    MochiIconButton(
                        onClick = { powerOpen = !powerOpen },
                        modifier = Modifier.semantics(mergeDescendants = true) {
                            contentDescription = "电源与布局"
                            stateDescription = if (powerOpen) "已展开" else "已收起"
                        },
                        style = MochiButtonStyle.Tonal,
                        colors = shellMochiColors(
                            container = if (powerOpen) {
                                selectedBg
                            } else {
                                ShellTokens.TextPrimary.copy(alpha = 0.10f)
                            },
                            content = if (powerOpen) {
                                selectedFg
                            } else {
                                ShellTokens.TextPrimary
                            },
                        ),
                        cornerRadius = ShellTokens.CornerSmall,
                        size = ShellTokens.TouchTarget,
                    ) {
                        Icon(
                            Icons.Filled.PowerSettingsNew,
                            contentDescription = null,
                            tint = if (powerOpen) {
                                selectedFg
                            } else {
                                ShellTokens.TextPrimary
                            },
                            modifier = Modifier.size(21.dp),
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun SectionHeader(title: String, trailing: String? = null) {
    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
        Text(
            title,
            color = ShellTokens.TextPrimary,
            fontSize = 14.sp,
            fontWeight = FontWeight.SemiBold,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
            modifier = Modifier.weight(1f),
        )
        if (trailing != null) {
            Spacer(Modifier.width(ShellTokens.TitleGap))
            Text(
                trailing, color = ShellTokens.TextSecondary,
                fontSize = 12.sp, maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
    }
}

@Composable
private fun PinnedGrid(
    kinds: List<Win2Kind>,
    columns: Int,
    manager: Win2Manager,
    onOpen: (Win2Kind) -> Unit,
) {
    if (kinds.isEmpty()) return
    Column(verticalArrangement = Arrangement.spacedBy(ShellTokens.TitleGap)) {
        for (rowKinds in kinds.chunked(columns)) {
            Row(
                Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(ShellTokens.TitleGap),
            ) {
                for (kind in rowKinds) {
                    PinnedTile(
                        kind = kind,
                        running = manager.state(kind).open,
                        modifier = Modifier.weight(1f),
                    ) { onOpen(kind) }
                }
                repeat(columns - rowKinds.size) {
                    Spacer(Modifier.weight(1f))
                }
            }
        }
    }
}

@Composable
private fun PinnedTile(
    kind: Win2Kind,
    running: Boolean,
    modifier: Modifier = Modifier,
    onClick: () -> Unit,
) {
    // MochiSurface 整块可点：按压指示+焦点环由库给，
    // 底色透明透出开始菜单玻璃，不叠第二层实色。
    MochiSurface(
        modifier = modifier
            // Win11 固定磁贴约 88 高：40 图标 + 4 间距 + 两行 30 标签
            // + 上下各 8 内边距 = 90，标签不再被固定高度裁掉。
            .heightIn(min = 88.dp)
            .semantics(mergeDescendants = true) {
                contentDescription = kind.title
                stateDescription = if (running) "已打开" else "未打开"
            },
        shape = MochiRoundedRectangle(ShellTokens.CornerSmall),
        color = Color.Transparent,
        contentColor = ShellTokens.TextPrimary,
        onClick = onClick,
    ) {
        Column(
            Modifier
                .fillMaxWidth()
                .padding(horizontal = ShellTokens.IconGap, vertical = ShellTokens.TitleGap),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.Top,
        ) {
            Box(contentAlignment = Alignment.BottomCenter) {
                // 图标砖：MochiSurface 换芯（原自绘 clip+background）
                MochiSurface(
                    modifier = Modifier.size(40.dp),
                    shape = MochiRoundedRectangle(ShellTokens.CornerSmall),
                    color = kind.tileColor(),
                    contentColor = Color.White,
                ) {
                    Box(
                        Modifier.fillMaxSize(),
                        contentAlignment = Alignment.Center,
                    ) {
                        Icon(
                            kind.icon(),
                            contentDescription = null,
                            tint = Color.White,
                            modifier = Modifier.size(21.dp),
                        )
                    }
                }
                if (running) {
                    Box(
                        Modifier
                            .padding(bottom = 3.dp)
                            .size(5.dp)
                            .background(ShellTokens.TextPrimary, MochiCapsule),
                    )
                }
            }
            Spacer(Modifier.height(ShellTokens.IconGap))
            Box(
                Modifier
                    .fillMaxWidth()
                    .heightIn(min = 30.dp),
                contentAlignment = Alignment.TopCenter,
            ) {
                Text(
                    kind.title,
                    color = ShellTokens.TextPrimary,
                    fontSize = 12.sp,
                    lineHeight = 15.sp,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                    textAlign = TextAlign.Center,
                    modifier = Modifier.fillMaxWidth(),
                )
            }
        }
    }
}

@Composable
private fun RecommendGroupTitle(title: String) {
    Row(verticalAlignment = Alignment.CenterVertically) {
        Icon(
            Icons.Filled.History,
            contentDescription = null,
            tint = ShellTokens.TextSecondary,
            modifier = Modifier.size(16.dp),
        )
        Spacer(Modifier.width(ShellTokens.IconGap))
        Text(
            title,
            color = ShellTokens.TextSecondary,
            fontSize = 13.sp,
            fontWeight = FontWeight.SemiBold,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
        )
    }
    Spacer(Modifier.height(ShellTokens.TitleGap))
}

@Composable
private fun RecommendRow(
    icon: ImageVector,
    title: String,
    subtitle: String,
    accent: Color,
    onClick: () -> Unit,
) {
    MochiSurface(
        modifier = Modifier
            .fillMaxWidth()
            .heightIn(min = 52.dp)
            .semantics(mergeDescendants = true) {
                contentDescription = "$title，$subtitle"
            },
        shape = MochiRoundedRectangle(ShellTokens.CornerSmall),
        color = Color.Transparent,
        contentColor = ShellTokens.TextPrimary,
        onClick = onClick,
    ) {
        Row(
            Modifier
                .fillMaxWidth()
                .padding(
                    horizontal = ShellTokens.TitleGap,
                    vertical = ShellTokens.TitleGap,
                ),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            // 图标砖：MochiSurface 换芯（原自绘 clip+background）
            MochiSurface(
                modifier = Modifier.size(32.dp),
                shape = MochiRoundedRectangle(ShellTokens.CornerSmall),
                color = accent,
                contentColor = Color.White,
            ) {
                Box(
                    Modifier.fillMaxSize(),
                    contentAlignment = Alignment.Center,
                ) {
                    Icon(
                        icon, contentDescription = null,
                        tint = Color.White,
                        modifier = Modifier.size(20.dp),
                    )
                }
            }
            Spacer(Modifier.width(ShellTokens.TitleGap))
            Column(Modifier.weight(1f)) {
                Text(
                    title,
                    color = ShellTokens.TextPrimary,
                    fontSize = 14.sp,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
                Text(
                    subtitle,
                    color = ShellTokens.TextSecondary,
                    fontSize = 12.sp,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
        }
    }
}

@Composable
private fun ImportChip(
    icon: ImageVector,
    title: String,
    modifier: Modifier = Modifier,
    onClick: () -> Unit,
) {
    // MochiButton：高保 48、圆角 16、半透明底透出面板
    // 玻璃；窄屏三等分时内边距收至 8 防文案被挤没。
    MochiButton(
        onClick = onClick,
        modifier = modifier.semantics(mergeDescendants = true) {
            contentDescription = title
        },
        style = MochiButtonStyle.Tonal,
        colors = shellMochiColors(
            container = ShellTokens.TextPrimary.copy(alpha = 0.09f),
            content = ShellTokens.TextPrimary,
        ),
        cornerRadius = ShellTokens.CornerSmall,
        contentPadding = PaddingValues(
            horizontal = ShellTokens.TitleGap,
            vertical = 0.dp,
        ),
        minHeight = ShellTokens.TouchTarget,
    ) {
        Icon(
            icon, contentDescription = null,
            tint = ShellTokens.TextPrimary, modifier = Modifier.size(18.dp),
        )
        Text(
            title, color = ShellTokens.TextPrimary, fontSize = 13.sp,
            maxLines = 1, overflow = TextOverflow.Ellipsis,
        )
    }
}

@Composable
private fun EmptyLine(text: String) {
    // Mochi 空状态：图标+标题+说明居中、模糊淡入；
    // liveRegion 保留，读屏仍播报无结果。
    MochiEmptyState(
        title = "没有找到窗口或曲目",
        modifier = Modifier.semantics {
            liveRegion = LiveRegionMode.Polite
            contentDescription = text
        },
        message = "换个关键词试试",
        icon = {
            Icon(
                Icons.Filled.Search,
                contentDescription = null,
                tint = ShellTokens.TextSecondary,
                modifier = Modifier.size(28.dp),
            )
        },
    )
}

private fun formatExportTime(timeMs: Long): String {
    if (timeMs <= 0L) return "未知时间"
    return SimpleDateFormat("MM-dd HH:mm", Locale.getDefault()).format(Date(timeMs))
}
