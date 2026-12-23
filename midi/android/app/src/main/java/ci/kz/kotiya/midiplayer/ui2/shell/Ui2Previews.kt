package ci.kz.kotiya.midiplayer.ui2.shell

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.tooling.preview.Preview
import androidx.compose.ui.unit.dp

/**
 * 布局验证 Preview（android preview 渲染成 PNG，不用模拟器）：
 * 改壳层/开始菜单/Dock 布局先渲染图验，再打包。
 */
@Preview(name = "平板横屏 开始菜单+Dock", widthDp = 1280, heightDp = 800)
@Composable
private fun PreviewTabletLandscapeStartMenu() {
    val context = LocalContext.current
    val manager = remember { Win2Manager(context) }
    val ambient = remember { AmbientLayer() }
    Box(Modifier.fillMaxSize().background(ShellTokens.OledBase)) {
        StartMenu(
            visible = true,
            manager = manager,
            registered = Win2Kind.entries.toSet(),
            importActions = ShellImportActions({}, {}, {}),
            landscape = true,
            ambient = ambient,
            onDismiss = {},
            modifier = Modifier.align(Alignment.BottomCenter).padding(bottom = 92.dp),
            desktopWidthDp = 1280f,
            desktopHeightDp = 800f,
        )
        ShellDock(
            manager = manager,
            cover = ShellCoverState("预览曲目", Color(0xFF8A8A8A), false, 0.35f),
            startMenuOpen = true,
            onToggleStartMenu = {},
            onCoverClick = {},
            modifier = Modifier.align(Alignment.BottomCenter).padding(bottom = 14.dp),
            desktopWidthDp = 1280f,
        )
    }
}

@Preview(name = "平板竖屏 Dock", widthDp = 800, heightDp = 1280)
@Composable
private fun PreviewTabletPortraitDock() {
    val context = LocalContext.current
    val manager = remember { Win2Manager(context) }
    Box(Modifier.fillMaxSize().background(ShellTokens.OledBase)) {
        ShellDock(
            manager = manager,
            cover = ShellCoverState("预览曲目", Color(0xFF8A8A8A), true, 0.6f),
            startMenuOpen = false,
            onToggleStartMenu = {},
            onCoverClick = {},
            modifier = Modifier.align(Alignment.BottomCenter).padding(bottom = 14.dp),
            desktopWidthDp = 800f,
        )
    }
}
