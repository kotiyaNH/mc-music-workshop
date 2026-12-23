package ci.kz.kotiya.midiplayer.ui2.shell

import androidx.compose.ui.graphics.Color
import ci.kz.kotiya.midiplayer.Win
import androidx.compose.ui.unit.dp

/**
 * ui2 壳设计 token（与 iOS 27 同口径）：OLED 黑底、封面环境光、
 * 一屏一层玻璃、白键黑字。窗口背景模糊固定 25（用户定版），
 * 半径语义与旧版一致：dp = percent * 1.2，25 -> 30dp。
 */
object ShellTokens {
    // 深浅双态（Win.palette 为唯一主题源，设置页 themeModeV2 驱动）：
    // 深色 OLED 黑底白字；浅色近白桌面黑字，玻璃改白 tint+黑描边，
    // 否则浅色下黑桌面+深玻璃窗+浅卡片割裂、状态栏黑图标压黑底不可见。
    val OledBase: Color
        get() = if (Win.isDark) Color(0xFF0A0A0A) else Color(0xFFEEF1F6)
    val GlassTint: Color
        get() = if (Win.isDark) Color(0xFF1A1A1A) else Color.White
    val GlassBorder: Color
        get() = if (Win.isDark) {
            Color.White.copy(alpha = 0.18f)
        } else {
            Color.Black.copy(alpha = 0.12f)
        }
    val TextPrimary: Color
        get() = if (Win.isDark) Color.White else Color(0xFF111418)
    val TextSecondary: Color
        get() = if (Win.isDark) {
            Color.White.copy(alpha = 0.62f)
        } else {
            Color.Black.copy(alpha = 0.62f)
        }
    val TextDisabled: Color
        get() = if (Win.isDark) {
            Color.White.copy(alpha = 0.38f)
        } else {
            Color.Black.copy(alpha = 0.38f)
        }

    /** 窗口背景模糊强度（%），用户定版 25。 */
    const val WindowBlurPercent = 25f
    val WindowBlurRadiusDp = (WindowBlurPercent * 1.2f).dp

    val WindowCorner = 24.dp
    val DockCorner = 28.dp
    val TitleBarHeight = 48.dp
    val DockHeight = 60.dp
    val DockBottomMargin = 14.dp
    /** 内容区底部安全间距：Dock 高 + 下边距 + 呼吸。 */
    val BottomSafeInset = 84.dp
    /** 窗口底边可贴线：Dock 顶边上方只留 4dp，拖动可贴底栏不进 Dock 后。 */
    val WindowBottomInset = DockHeight + DockBottomMargin + 4.dp

    /** 平板断点：600 双栏起步，840 横屏三栏/大面板，1200 大平板。 */
    const val TabletMinWidthDp = 600f
    const val TabletLandscapeWidthDp = 840f
    const val LargeTabletWidthDp = 1200f
    /** 开始菜单最大宽：原 760 几乎铺满大屏，收到 620。 */
    val StartMenuMaxWidth = 620.dp
    val StartMenuCorner = 28.dp

    /** 玻璃底色不透明度：白字压最亮环境光时保 4.5:1（黑底 >=54%）。 */
    const val GlassTintAlphaFocused = 0.62f
    const val GlassTintAlphaUnfocused = 0.78f
}
