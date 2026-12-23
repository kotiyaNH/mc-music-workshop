package ci.kz.kotiya.midiplayer.ui2.shell

import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.compose.ui.zIndex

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
 * - 开始菜单左下 + 圆钮；底部悬浮 Dock 任务栏；右圆形封面。
 * - content 未注册的窗口不出现在开始菜单，Dock 常驻四入口
 *   若未注册则点按无内容——parent 必须注册全部 Win2Kind，
 *   集成时按此清单核对，禁摆设。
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
    // 模块隐藏（设置页写 ui2_shell/hidden_kinds_v1）：开始菜单
    // 不列、窗口不渲染，设置永不隐藏；开始菜单开合时重读。
    val hiddenKinds = remember(startMenuOpen) {
        val prefs = context.getSharedPreferences("ui2_shell", android.content.Context.MODE_PRIVATE)
        val names = prefs.getStringSet("hidden_kinds_v1", emptySet()).orEmpty()
        Win2Kind.entries.filter { it.name in names && it != Win2Kind.SETTINGS }.toSet()
    }

    BoxWithConstraints(modifier.fillMaxSize()) {
        val desktopW = maxWidth.value
        val desktopH = maxHeight.value
        val landscape = desktopW >= desktopH

        AmbientBackdrop(glowColor = glowColor, ambient = ambient)

        // 桌面空白处点按关开始菜单（真接线，非摆设层）
        if (startMenuOpen) {
            Box(
                Modifier
                    .fillMaxSize()
                    .clickable(
                        interactionSource = remember { MutableInteractionSource() },
                        indication = null,
                    ) { startMenuOpen = false },
            )
        }

        // 窗口层：按 z 升序绘制，聚焦窗在最上
        val ordered = Win2Kind.entries
            .filter { it in content && it !in hiddenKinds }
            .sortedBy { manager.state(it).z }
        for (kind in ordered) {
            key(kind) {
                Box(Modifier.zIndex(manager.state(kind).z.toFloat())) {
                    Win2Frame(
                        kind = kind,
                        state = manager.state(kind),
                        focused = manager.focused == kind,
                        desktopWidthDp = desktopW,
                        desktopHeightDp = desktopH,
                        ambient = ambient,
                        manager = manager,
                    ) {
                        content.getValue(kind).invoke()
                    }
                }
            }
        }

        // 开始菜单（左下，Dock 上方）
        Box(
            Modifier
                .align(Alignment.BottomStart)
                .padding(
                    start = 16.dp,
                    bottom = ShellTokens.BottomSafeInset + 8.dp,
                )
                .zIndex(10_000f),
        ) {
            StartMenu(
                visible = startMenuOpen,
                manager = manager,
                registered = content.keys - hiddenKinds,
                importActions = importActions,
                landscape = landscape,
                onDismiss = { startMenuOpen = false },
            )
        }

        // 底部悬浮 Dock
        Box(
            Modifier
                .align(Alignment.BottomCenter)
                .zIndex(10_001f),
        ) {
            ShellDock(
                manager = manager,
                cover = cover,
                startMenuOpen = startMenuOpen,
                onToggleStartMenu = { startMenuOpen = !startMenuOpen },
                onCoverClick = onCoverClick,
            )
        }
    }
}
