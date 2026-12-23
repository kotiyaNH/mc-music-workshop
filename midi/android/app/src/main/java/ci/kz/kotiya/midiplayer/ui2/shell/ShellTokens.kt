package ci.kz.kotiya.midiplayer.ui2.shell

import androidx.compose.ui.graphics.Color
import androidx.compose.ui.unit.dp

/**
 * ui2 壳设计 token（与 iOS 27 同口径）：OLED 黑底、封面环境光、
 * 一屏一层玻璃、白键黑字。窗口背景模糊固定 25（用户定版），
 * 半径语义与旧版一致：dp = percent * 1.2，25 -> 30dp。
 */
object ShellTokens {
    val OledBase = Color(0xFF08090C)
    val GlassTint = Color(0xFF10141C)
    val GlassBorder = Color.White.copy(alpha = 0.18f)
    val TextPrimary = Color.White
    val TextSecondary = Color.White.copy(alpha = 0.62f)
    val TextDisabled = Color.White.copy(alpha = 0.38f)

    /** 窗口背景模糊强度（%），用户定版 25。 */
    const val WindowBlurPercent = 25f
    val WindowBlurRadiusDp = (WindowBlurPercent * 1.2f).dp

    val WindowCorner = 24.dp
    val DockCorner = 28.dp
    val TitleBarHeight = 44.dp
    val DockHeight = 56.dp
    val DockBottomMargin = 14.dp
    /** 内容区底部安全间距：Dock 高 + 下边距 + 呼吸。 */
    val BottomSafeInset = 84.dp

    /** 玻璃底色不透明度：白字压最亮环境光时保 4.5:1（黑底 >=54%）。 */
    const val GlassTintAlphaFocused = 0.62f
    const val GlassTintAlphaUnfocused = 0.78f
}
