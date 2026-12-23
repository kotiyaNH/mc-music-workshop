package ci.kz.kotiya.midiplayer.ui2.shell

import androidx.compose.ui.graphics.Color
import android.os.Build
import ci.kz.kotiya.midiplayer.DesktopStore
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
    /** Win11 开始菜单比例：桌面端固定 640×720 上限，不随大屏铺满。 */
    val StartMenuMaxWidth = 640.dp
    val StartMenuMaxHeight = 720.dp
    val StartMenuCorner = 12.dp
    val StartMenuFooter: Color
        get() = if (Win.isDark) Color.Black.copy(alpha = 0.22f) else Color.Black.copy(alpha = 0.05f)

    /**
     * 玻璃底色不透明度随模糊强度变化：旧版固定 0.62/0.78，
     * 底布又是平滑渐变，滑杆从 25 拉到 100 几乎看不出差别。
     * 现在模糊越大底色越透、采样色块越明显；0% 或 API<31
     * 无真模糊时保持高不透明保可读。25% 约 0.73/0.82。
     */
    val GlassTintAlphaFocused: Float
        get() = glassAlpha(focused = true)
    val GlassTintAlphaUnfocused: Float
        get() = glassAlpha(focused = false)
    val StartMenuTintAlpha: Float
        get() = if (Build.VERSION.SDK_INT < 31) {
            0.92f
        } else {
            0.88f - 0.34f * blurFraction()
        }

    private fun blurFraction(): Float =
        (DesktopStore.config.blurPercent / 100f).coerceIn(0f, 1f)

    private fun glassAlpha(focused: Boolean): Float {
        if (Build.VERSION.SDK_INT < 31) return 0.92f
        val t = blurFraction()
        return if (focused) 0.82f - 0.38f * t else 0.90f - 0.34f * t
    }
}
