package ci.kz.kotiya.midiplayer.ui2.shell

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.gestures.detectTapGestures
import android.content.SharedPreferences
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.heightIn
import ui.feice.mochi.icons.MochiLucideIcon
import ui.feice.mochi.shape.MochiCapsule
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.foundation.clickable
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.unit.Density
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.zIndex
import ci.kz.kotiya.midiplayer.DesktopStore
import ci.kz.kotiya.midiplayer.LocalWinVisible
import ci.kz.kotiya.midiplayer.LyricsChordsPanel
import ci.kz.kotiya.midiplayer.Win
import ci.kz.kotiya.midiplayer.ui2.Ui2WallpaperStore
import ui.feice.mochi.basic.MochiContextMenu
import ui.feice.mochi.basic.MochiProgressBar
import ui.feice.mochi.basic.MochiSurface
import ui.feice.mochi.shape.MochiRoundedRectangle
import ci.kz.kotiya.midiplayer.ui2.scrollEdgeFadeVertical

/**
 * ui2 壳根容器（parent 集成入口）：
 *
 * ```
 * ShellRoot(
 *   glowColor = 当前封面主色,
 *   cover = ShellCoverState(...),
 *   importActions = ShellImportActions(真回调 x3),
 *   onCoverClick = { 打开走带/全屏播放 },
 *   content = mapOf(Win2Kind.LIBRARY to { 曲库页 }, ...全部窗口)
 * )
 * ```
 *
 * - 多窗口桌面：拖动/缩放/最小化/最大化/置顶/布局持久化，
 *   相对坐标自适应横竖屏与分屏。
 * - 每窗口背景模糊 25（真 backdrop 采样环境光底布）。
 * - Win11 式底部居中任务栏与开始菜单；平板横屏默认平铺窗口。
 * - 桌面层 Mochi 化：快捷方式/小部件换 MochiSurface，
 *   进度换 MochiProgressBar，桌面图标长按出窗口菜单；
 *   窗口层（拖动/缩放/红绿灯/最大化/位置恢复）不碰。
 * - content 未注册的窗口不出现在开始菜单，Dock 常驻四入口
 *   若未注册则点按无内容——parent 必须注册全部 Win2Kind，
 *   集成时按此清单核对，禁摆设。例外：LYRICS 未注册时壳内
 *   兜底注入 LyricsChordsPanel（自接线 CorePlayer），开始菜单/
 *   桌面图标/Dock 运行位照常出现；parent 注册后以注册内容为准。
 */
@Composable
fun ShellRoot(
    glowColor: Color,
    cover: ShellCoverState,
    importActions: ShellImportActions,
    onCoverClick: () -> Unit,
    content: Map<Win2Kind, @Composable () -> Unit>,
    onManagerReady: (Win2Manager) -> Unit = {},
    modifier: Modifier = Modifier,
) {
    val context = LocalContext.current
    val manager = remember { Win2Manager(context) }
    androidx.compose.runtime.LaunchedEffect(manager) { onManagerReady(manager) }
    var startMenuOpen by remember { mutableStateOf(false) }
    val ambient = remember { AmbientLayer() }
    // 模块隐藏（设置页写 ui2_shell/hidden_kinds_v1）：监听
    // prefs 变更即时生效（窗口关、Dock/开始菜单不列），不
    // 需重启或开合开始菜单；设置永不隐藏。键不存在时并入
    // DesktopStore 旧隐藏集（与设置页迁移口径一致）。
    val shellPrefs = remember {
        context.getSharedPreferences(
            "ui2_shell", android.content.Context.MODE_PRIVATE,
        )
    }
    fun readHiddenKinds(): Set<Win2Kind> {
        val names = if (shellPrefs.contains("hidden_kinds_v1")) {
            shellPrefs.getStringSet("hidden_kinds_v1", emptySet()).orEmpty()
        } else {
            DesktopStore.config.hiddenKinds
        }
        return Win2Kind.entries
            .filter { it.name in names && it != Win2Kind.SETTINGS }
            .toSet()
    }
    var hiddenKinds by remember { mutableStateOf(readHiddenKinds()) }
    DisposableEffect(shellPrefs) {
        val listener =
            SharedPreferences.OnSharedPreferenceChangeListener { _, key ->
                if (key == "hidden_kinds_v1") {
                    hiddenKinds = readHiddenKinds()
                }
            }
        shellPrefs.registerOnSharedPreferenceChangeListener(listener)
        onDispose {
            shellPrefs.unregisterOnSharedPreferenceChangeListener(listener)
        }
    }
    // 歌词与和弦窗兜底注册：parent 未传 content 时壳内注入，
    // 面板自接线 CorePlayer（parsed/position/seek），空状态
    // 「去曲库」真开曲库窗；已注册则不覆盖。
    val effectiveContent =
        if (Win2Kind.LYRICS in content) {
            content
        } else {
            content + (Win2Kind.LYRICS to {
                LyricsChordsPanel(
                    onGoLibrary = { manager.open(Win2Kind.LIBRARY) },
                )
            })
        }
    // 隐藏即关窗：焦点/Dock 运行态同步，不留隐藏的聚焦窗
    LaunchedEffect(hiddenKinds) {
        for (kind in hiddenKinds) {
            if (manager.state(kind).open) manager.close(kind)
        }
    }
    // 桌面图标/小部件/优雅动画开关（DesktopStore 快照状态，
    // 设置页切换即时重组生效）
    val desktopConfig = DesktopStore.config

    // 形态按短边判：手机横屏仍是手机，平板竖屏仍是平板。
    // 滞回 620/580：进平板短边 >=620、退手机 <580，
    // 中间带保持上一形态，分屏拖动在 600 附近抖动不
    // 反复切整棵窗口树丢状态。初值按 600 中线定。
    val configuration = LocalConfiguration.current
    val shortSideDp = minOf(
        configuration.screenWidthDp, configuration.screenHeightDp,
    )
    var phoneFormState by remember {
        mutableStateOf(shortSideDp < 600)
    }
    val isPhoneForm = resolvePhoneForm(shortSideDp, phoneFormState)
    if (isPhoneForm != phoneFormState) {
        phoneFormState = isPhoneForm
    }
    // 返回键：先关开始菜单；手机回曲库页（不最小化成空白），
    // 平板最小化聚焦窗，不直接退 App
    BackHandler(
        enabled = startMenuOpen || manager.focused != null &&
            !(isPhoneForm && manager.focused == Win2Kind.LIBRARY),
    ) {
        if (startMenuOpen) {
            startMenuOpen = false
        } else if (isPhoneForm) {
            manager.open(Win2Kind.LIBRARY)
        } else {
            // 返回键先退全屏、再最小化（不一键把全屏窗
            // 直接收进任务栏，用户找不到退路）
            manager.focused?.let { kind ->
                if (manager.state(kind).maximized) {
                    manager.toggleMaximize(kind)
                } else {
                    manager.minimize(kind)
                }
            }
        }
    }
    BoxWithConstraints(modifier.fillMaxSize()) {
        val desktopW = maxWidth.value
        val desktopH = maxHeight.value
        val landscape = desktopW >= desktopH
        // 形态认屏幕短边不认约束高：键盘弹出时 IME
        // inset 压低可用高，平板横屏会跌破600被误判
        // 手机，整棵窗口树切换重建、工坊状态清零弹回
        // 方式选择（27.8.42真机根因）。desktopH只管布局。
        val isPhone = isPhoneForm
        manager.updateDesktopSize(desktopW, desktopH)
        val baseDensity = LocalDensity.current
        // 字号分档同时看高：横屏手机宽过 840 但高不足，不放大字号挤内容
        val tabletFontScale = when {
            desktopW >= ShellTokens.TabletLandscapeWidthDp && desktopH >= 560f -> 1.06f
            desktopW >= ShellTokens.TabletMinWidthDp && desktopH >= 480f -> 1.03f
            else -> 1f
        }
        CompositionLocalProvider(
            LocalPhoneForm provides isPhone,
            LocalWin2Manager provides manager,
            LocalDensity provides Density(
                density = baseDensity.density,
                fontScale = baseDensity.fontScale * tabletFontScale,
            ),
        ) {
        Box(Modifier.fillMaxSize()) {

        AmbientBackdrop(
            glowColor = glowColor, ambient = ambient,
            motionEnabled = desktopConfig.elegantMotion,
        )
        // 内容页不铺多线条背景（只开屏保留）：底布只留
        // AmbientBackdrop 环境光，线条动画不占内容页帧预算。
        // 桌面层（窗口之下）：图标快捷方式 + 正在播放小部件，
        // 设置开关真控制显隐；隐藏模块的图标不出现
        if (!isPhone && desktopConfig.showIcons) {
            Column(
                Modifier.align(Alignment.TopStart)
                    .padding(
                        start = ShellTokens.PageMargin,
                        top = ShellTokens.PageMargin,
                    )
                    // 快捷方式再多也不溢出到 Dock 后：限高滚动
                    .heightIn(max = (desktopH - 140f).coerceAtLeast(120f).dp)
                    .scrollEdgeFadeVertical(),
                verticalArrangement = Arrangement.spacedBy(ShellTokens.TitleGap),
            ) {
                for (shortcut in desktopConfig.shortcuts) {
                    val kind = Win2Kind.entries
                        .firstOrNull { it.name == shortcut.kindName }
                        ?: continue
                    if (kind in hiddenKinds || kind !in effectiveContent) continue
                    val state = manager.state(kind)
                    // 长按窗口菜单与 Dock 同口径；点按仍直接开窗，
                    // 纵滚中移动过阈值菜单放弃、滚动照常。
                    MochiContextMenu(
                        items = windowContextMenuItems(
                            kind = kind,
                            running = state.open,
                            minimized = state.minimized,
                            maximized = state.maximized,
                            focused = manager.focused == kind &&
                                !state.minimized,
                            onOpen = { manager.open(kind) },
                            onToggleMaximize = {
                                manager.toggleMaximize(kind)
                            },
                            onMinimize = { manager.minimize(kind) },
                            onClose = { manager.close(kind) },
                        ),
                        shape = MochiRoundedRectangle(ShellTokens.CornerSmall),
                        cornerRadius = ShellTokens.CornerSmall,
                    ) {
                        MochiSurface(
                            modifier = Modifier
                                .width(72.dp)
                                .semantics(mergeDescendants = true) {
                                    contentDescription =
                                        shortcut.title.ifBlank { kind.title }
                                    stateDescription = when {
                                        manager.focused == kind &&
                                            !state.minimized -> "当前窗口"
                                        state.minimized -> "已最小化"
                                        state.open -> "已打开"
                                        else -> "未打开"
                                    }
                                },
                            shape = MochiRoundedRectangle(ShellTokens.CornerSmall),
                            color = Color.Transparent,
                            contentColor = ShellTokens.TextPrimary,
                            onClick = { manager.open(kind) },
                        ) {
                            Column(
                                Modifier
                                    .fillMaxWidth()
                                    .padding(vertical = ShellTokens.TitleGap),
                                horizontalAlignment = Alignment.CenterHorizontally,
                            ) {
                                // 桌面图标砖：MochiSurface 换芯，
                                // 靠色阶与桌面区分、无装饰描边
                                MochiSurface(
                                    // alpha=1 时不挂合成层，
                                    // 桌面图标常驻不白占 GPU
                                    modifier = Modifier
                                        .size(ShellTokens.TouchTarget)
                                        .then(
                                            if (state.minimized) {
                                                Modifier.graphicsLayer {
                                                    alpha = 0.55f
                                                }
                                            } else {
                                                Modifier
                                            },
                                        ),
                                    shape = MochiRoundedRectangle(
                                        ShellTokens.CornerSmall,
                                    ),
                                    // 无壁纸实底，有壁纸透玻璃
                                    color = ShellTokens.GlassTint
                                        .copy(
                                            alpha = Ui2WallpaperStore
                                                .glassAlpha(0.72f),
                                        ),
                                    contentColor =
                                        ShellTokens.TextPrimary,
                                ) {
                                    Box(
                                        Modifier.fillMaxSize(),
                                        contentAlignment =
                                            Alignment.Center,
                                    ) {
                                        MochiLucideIcon(kind.iconName(), tint = ShellTokens.TextPrimary, size = 24.dp)
                                    }
                                }
                                // 桌面图标状态标识：2dp 底线条
                                // （最小化橙短条/全屏橙长条/
                                // 打开主色条），不用圆点
                                if (state.open) {
                                    Spacer(
                                        Modifier.height(
                                            ShellTokens.IconGap,
                                        ),
                                    )
                                    Box(
                                        Modifier
                                            .width(
                                                when {
                                                    state.minimized ->
                                                        12.dp
                                                    state.maximized ->
                                                        32.dp
                                                    else -> 20.dp
                                                },
                                            )
                                            .height(2.dp)
                                            .background(
                                                Win.Accent,
                                                MochiRoundedRectangle(
                                                    1.dp,
                                                ),
                                            ),
                                    )
                                }
                                Spacer(Modifier.height(ShellTokens.IconGap))
                                Text(
                                    shortcut.title.ifBlank { kind.title },
                                    color = ShellTokens.TextPrimary,
                                    fontSize = 11.sp, maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                    // 亮壁纸上标签无罩白字可跌 1.4:1，加反色罩
                                    modifier = Modifier
                                        .background(
                                            ShellTokens.GlassTint.copy(alpha = 0.55f),
                                            MochiCapsule,
                                        )
                                        .padding(horizontal = 6.dp, vertical = 1.dp),
                                )
                            }
                        }
                    }
                }
            }
        }
        if (!isPhone && desktopConfig.showWidget) {
            // MochiSurface 玻璃卡 + MochiProgressBar（弹簧
            // 过渡、G2 胶囊轨道）；点按仍打开封面目标，
            // 宽度手机 184 / 平板 220 双适配口径不变。
            MochiSurface(
                modifier = Modifier.align(Alignment.TopEnd)
                    .padding(
                        end = ShellTokens.PageMargin,
                        top = ShellTokens.PageMargin,
                    )
                    .width(
                        if (desktopW < ShellTokens.TabletMinWidthDp) {
                            184.dp
                        } else {
                            220.dp
                        },
                    )
                    .semantics(mergeDescendants = true) {
                        contentDescription = "当前曲目 ${cover.title}"
                        stateDescription = when {
                            cover.isPreparing -> "准备中"
                            cover.isPlaying -> "正在播放"
                            else -> "已暂停"
                        }
                    },
                shape = MochiRoundedRectangle(ShellTokens.CornerMedium),
                // 无壁纸实底，有壁纸透玻璃
                color = ShellTokens.GlassTint.copy(
                    alpha = Ui2WallpaperStore.glassAlpha(0.78f),
                ),
                contentColor = ShellTokens.TextPrimary,
                onClick = onCoverClick,
            ) {
                Column(
                    Modifier
                        .fillMaxWidth()
                        .padding(ShellTokens.CardPadding),
                ) {
                    Text(
                        when {
                            cover.isPreparing -> "准备中"
                            cover.isPlaying -> "正在播放"
                            else -> "已暂停"
                        },
                        color = ShellTokens.TextSecondary, fontSize = 11.sp,
                        fontWeight = FontWeight.Bold,
                    )
                    Spacer(Modifier.height(ShellTokens.IconGap))
                    Text(
                        cover.title, color = ShellTokens.TextPrimary,
                        fontSize = 15.sp, fontWeight = FontWeight.Bold,
                        maxLines = 1, overflow = TextOverflow.Ellipsis,
                    )
                    Spacer(Modifier.height(ShellTokens.TitleGap))
                    MochiProgressBar(
                        progress = (cover.progressState?.value
                            ?: cover.progress).coerceIn(0f, 1f),
                        color = cover.accent,
                        trackColor = ShellTokens.TextPrimary.copy(alpha = 0.40f),
                        height = 4.dp,
                    )
                }
            }
        }

        if (isPhone) {
            // 手机单页：无窗口框/红绿灯/桌面图标，只渲染
            // 当前页，底部留 Dock 安全距不压内容
            val currentKind = sequenceOf(manager.focused)
                .filterNotNull()
                .plus(
                    Win2Kind.entries
                        .filter {
                            it in effectiveContent && it !in hiddenKinds &&
                                manager.state(it).open &&
                                !manager.state(it).minimized
                        }
                        .sortedByDescending { manager.state(it).z },
                )
                .plus(Win2Kind.LIBRARY)
                .first {
                    it in effectiveContent && it !in hiddenKinds
                }
            key(currentKind) {
                Box(
                    Modifier.fillMaxSize().padding(
                        bottom = ShellTokens.BottomSafeInset,
                    ),
                ) {
                    CompositionLocalProvider(
                        LocalWinVisible provides true,
                    ) {
                        effectiveContent.getValue(currentKind).invoke()
                    }
                }
            }
        } else {
        // 平板窗口层：按 z 升序绘制，聚焦窗在最上。
        // 遮挡判定：按 z 序矩形覆盖算每窗是否被上层
        // 开着的窗完全盖住（矩形差集为空），全遮挡/
        // 最小化经 LocalWinVisible 停内容帧钟（模拟器/
        // meter/进度），不再为看不见的窗逐帧重绘。
        val ordered = Win2Kind.entries
            .filter { it in effectiveContent && it !in hiddenKinds }
            .sortedBy { manager.state(it).z }
        val displayRects = ordered.associateWith { kind ->
            Win2Manager.effectiveRect(
                kind, manager.state(kind), isPhone,
                desktopW, desktopH,
            )
        }
        fun winVisibleOf(kind: Win2Kind): Boolean {
            val state = manager.state(kind)
            if (!state.open || state.minimized) return false
            val target = displayRects.getValue(kind)
            val occluders = ordered
                .filter {
                    manager.state(it).z > state.z &&
                        manager.state(it).open &&
                        !manager.state(it).minimized
                }
                .map { displayRects.getValue(it) }
            return !isFullyOccluded(target, occluders)
        }
        for (kind in ordered) {
            key(kind) {
                // z 封顶在全屏点按层（1_000_000）之下：z 随
                // 开窗/置顶单调涨且持久化，极端累计也不能
                // 盖过开始菜单与 Dock（1_000_002）抢触摸
                Box(
                    Modifier.zIndex(
                        manager.state(kind).z
                            .coerceAtMost(999_999).toFloat(),
                    ),
                ) {
                    Win2Frame(
                        kind = kind,
                        state = manager.state(kind),
                        focused = manager.focused == kind,
                        desktopWidthDp = desktopW,
                        desktopHeightDp = desktopH,
                        ambient = ambient,
                        manager = manager,
                        genieTargetDp =
                            manager.taskbarIconCenters[kind],
                        winVisible = winVisibleOf(kind),
                    ) {
                        effectiveContent.getValue(kind).invoke()
                    }
                }
            }
        }

        }

        // 开始菜单打开时全屏点按层在窗口之上：点任意窗外区域关闭，
        // 不再只有桌面空白能关（原层在窗口之下被窗口挡住）。
        if (startMenuOpen) {
            Box(
                Modifier
                    .fillMaxSize()
                    .zIndex(1_000_000f)
                    .pointerInput(Unit) {
                        detectTapGestures { startMenuOpen = false }
                    },
            )
        }

        // Win11 开始菜单：底部居中，桌面端固定 640 宽；
        // 窄屏只留 24dp 总边距。widthIn 必须在 fillMaxWidth 前，
        // 否则 fill 先锁死整屏宽，max 上限失效导致面板铺满。
        // 外层 Box 只包内容不 fillMaxWidth：菜单关时
        // AnimatedVisibility 尺寸为 0，整层宽 0 不占位、
        // 不拦 Dock 触摸（旧版整宽+底部 padding 在屏底
        // 留一条约 96dp 高的占位带，虽 z 低于 Dock 仍是
        // 整层失效的嫌疑面，27.8.11 拆掉）。
        Box(
            Modifier
                .align(
                    if (isPhone) {
                        Alignment.BottomCenter
                    } else {
                        Alignment.BottomStart
                    },
                )
                .padding(
                    // 菜单底边距 Dock 顶（56+16=72）留
                    // TitleGap 8 呼吸，不遮任务栏。
                    // 平板菜单贴左下任务栏上方，与「开始」对齐。
                    start = if (isPhone) {
                        0.dp
                    } else {
                        ShellTokens.PageMargin
                    },
                    bottom = ShellTokens.DockHeight +
                        ShellTokens.DockBottomMargin +
                        ShellTokens.TitleGap,
                )
                .zIndex(1_000_001f),
            contentAlignment = if (isPhone) {
                Alignment.BottomCenter
            } else {
                Alignment.BottomStart
            },
        ) {
            StartMenu(
                visible = startMenuOpen,
                manager = manager,
                registered = effectiveContent.keys - hiddenKinds,
                importActions = importActions,
                landscape = landscape,
                ambient = ambient,
                onDismiss = { startMenuOpen = false },
                modifier = Modifier
                    .widthIn(
                        max = if (desktopW >= 688f) {
                            ShellTokens.StartMenuMaxWidth
                        } else {
                            (desktopW - ShellTokens.PageMargin.value * 2f)
                                .coerceAtLeast(240f).dp
                        },
                    )
                    .fillMaxWidth(),
                desktopWidthDp = desktopW,
                desktopHeightDp = desktopH,
            )
        }

        if (isPhone) {
            // 手机液态玻璃导航栏（Dock）
            Box(
                Modifier
                    .align(Alignment.BottomCenter)
                    .padding(horizontal = ShellTokens.PageMargin)
                    .zIndex(1_000_002f),
            ) {
                ShellDock(
                    manager = manager,
                    hiddenKinds = hiddenKinds,
                    cover = cover,
                    startMenuOpen = startMenuOpen,
                    onToggleStartMenu = { startMenuOpen = !startMenuOpen },
                    onCoverClick = onCoverClick,
                    onDismissStartMenu = { startMenuOpen = false },
                    desktopWidthDp = desktopW,
                    ambient = ambient,
                    phoneMode = true,
                )
            }
        } else {
            // 平板真任务栏：底部左下「开始」+ 窗口图标条
            // （复用 ShellDock tabletMode，成员制持久化，
            // 关窗/最小化图标保留，点按 dockTap 还原）
            Box(
                Modifier
                    .align(Alignment.BottomStart)
                    .padding(start = ShellTokens.PageMargin)
                    .zIndex(1_000_002f),
            ) {
                ShellDock(
                    manager = manager,
                    hiddenKinds = hiddenKinds,
                    cover = cover,
                    startMenuOpen = startMenuOpen,
                    onToggleStartMenu = { startMenuOpen = !startMenuOpen },
                    onCoverClick = onCoverClick,
                    onDismissStartMenu = { startMenuOpen = false },
                    desktopWidthDp = desktopW,
                    ambient = ambient,
                    tabletMode = true,
                )
            }
        }

        // 最小化提示条：明示还原路径，可点还原，4 秒自消
        val hintKind = manager.lastMinimized
        if (hintKind != null && manager.state(hintKind).minimized) {
            LaunchedEffect(hintKind) {
                kotlinx.coroutines.delay(4000)
                manager.clearMinimizeHint()
            }
            Box(
                Modifier
                    .align(
                        if (isPhone) {
                            Alignment.BottomCenter
                        } else {
                            Alignment.BottomStart
                        },
                    )
                    .padding(
                        start = if (isPhone) {
                            0.dp
                        } else {
                            ShellTokens.PageMargin
                        },
                        bottom = ShellTokens.DockHeight +
                            ShellTokens.DockBottomMargin +
                            ShellTokens.TitleGap,
                    )
                    .zIndex(1_000_003f)
                    .background(
                        Win.SelectedBg,
                        MochiRoundedRectangle(ShellTokens.CornerSmall),
                    )
                    .clickable {
                        manager.open(hintKind)
                    }
                    .semantics(mergeDescendants = true) {
                        contentDescription =
                            "${hintKind.title} 已最小化，" +
                                "点任务栏图标还原，点此还原"
                    }
                    .padding(
                        horizontal = ShellTokens.CardPadding,
                        vertical = 12.dp,
                    ),
            ) {
                Text(
                    "${hintKind.title} 已最小化，点任务栏图标还原",
                    color = Win.SelectedFg,
                    fontSize = 13.sp,
                    fontWeight = FontWeight.SemiBold,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
        }
            }
        }
    }
}

/**
 * 矩形差集遮挡判定：target 逐个减去上层窗矩形，
 * 剩余为空即全遮挡。坐标为桌面占比，epsilon 防
 * 贴边浮点残片把全遮挡误判成露一条缝。
 */
private fun isFullyOccluded(
    target: Win2Rect,
    occluders: List<Win2Rect>,
): Boolean {
    val eps = 0.0005f
    var remaining = listOf(target)
    for (occ in occluders) {
        if (remaining.isEmpty()) break
        val next = mutableListOf<Win2Rect>()
        for (r in remaining) {
            val ix = maxOf(r.x, occ.x)
            val iy = maxOf(r.y, occ.y)
            val ix2 = minOf(r.x + r.w, occ.x + occ.w)
            val iy2 = minOf(r.y + r.h, occ.y + occ.h)
            if (ix2 - ix <= eps || iy2 - iy <= eps) {
                next += r
                continue
            }
            // 交集四边剩余条带
            if (ix - r.x > eps) {
                next += Win2Rect(r.x, r.y, ix - r.x, r.h)
            }
            if (r.x + r.w - ix2 > eps) {
                next += Win2Rect(ix2, r.y, r.x + r.w - ix2, r.h)
            }
            if (iy - r.y > eps) {
                next += Win2Rect(ix, r.y, ix2 - ix, iy - r.y)
            }
            if (r.y + r.h - iy2 > eps) {
                next += Win2Rect(
                    ix, iy2, ix2 - ix, r.y + r.h - iy2,
                )
            }
        }
        remaining = next
    }
    return remaining.isEmpty()
}
