package ci.kz.kotiya.midiplayer.ui2.shell

import androidx.compose.ui.graphics.Color
import android.os.Build
import ci.kz.kotiya.midiplayer.DesktopStore
import ci.kz.kotiya.midiplayer.Win
import ci.kz.kotiya.midiplayer.ui2.Ui2WallpaperStore
import androidx.compose.ui.unit.dp
import androidx.compose.foundation.ScrollState
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.grid.LazyGridState
import androidx.compose.foundation.lazy.staggeredgrid.LazyStaggeredGridState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.compositionLocalOf
import androidx.compose.runtime.saveable.rememberSaveable

/**
 * ui2 壳设计 token（与 iOS 27 同口径）：OLED 黑底、封面环境光、
 * 一屏一层玻璃、白键黑字。窗口背景模糊固定 25（用户定版），
 * 半径语义与旧版一致：dp = percent * 1.2，25 -> 30dp。
 */
/** 手机形态（短边 <600，单栏无窗口）：ShellRoot
 *  按 isPhone 提供；各页只在此为 true 时走手机
 *  模块化排布，平板多窗口恒 false 不受影响。
 *  窄平板窗口不误判手机（看设备短边不看窗宽）。 */
val LocalPhoneForm = compositionLocalOf { false }

/**
 * 形态滞回：短边进平板 >=620、退回手机 <580，580..619
 * 保持上一形态。分屏拖动/折叠展开时短边在 600 附近
 * 抖动不再反复切换整棵窗口树（状态清零、滚动丢失）。
 * 判定源唯一：ShellRoot 算一次经 LocalPhoneForm 下发，
 * WindowFrame 最大化与各面板列数都读同一值。
 */
const val TabletEnterShortSideDp = 620
const val TabletExitShortSideDp = 580

fun resolvePhoneForm(shortSideDp: Int, previousPhone: Boolean): Boolean =
    if (previousPhone) {
        shortSideDp < TabletEnterShortSideDp
    } else {
        shortSideDp < TabletExitShortSideDp
    }

/**
 * 按窗 key 保存的滚动状态：显式 key 的 rememberSaveable，
 * 形态切换（手机单页与平板窗口树位置不同、自动 key
 * 对不上）与窗口开关后滚动位置不丢。各面板传本窗
 * 唯一 key（如 "win-library-grid"）。
 */
@Composable
fun rememberWindowScrollState(key: String): ScrollState =
    rememberSaveable(key = key, saver = ScrollState.Saver) {
        ScrollState(0)
    }

@Composable
fun rememberWindowLazyListState(key: String): LazyListState =
    rememberSaveable(key = key, saver = LazyListState.Saver) {
        LazyListState()
    }

@Composable
fun rememberWindowLazyGridState(key: String): LazyGridState =
    rememberSaveable(key = key, saver = LazyGridState.Saver) {
        LazyGridState()
    }

@Composable
fun rememberWindowStaggeredGridState(
    key: String,
): LazyStaggeredGridState = rememberSaveable(
    key = key, saver = LazyStaggeredGridState.Saver,
) { LazyStaggeredGridState() }

object ShellTokens {
    // 深浅双态（Win.palette 为唯一主题源，设置页 themeModeV2 驱动）：
    // 深色 OLED 黑底白字；浅色近白桌面黑字，玻璃改白 tint 靠色阶区分，
    // 否则浅色下黑桌面+深玻璃窗+浅卡片割裂、状态栏黑图标压黑底不可见。
    /** 桌面底随莫奈套装底色倾向（默认暖黑/奶油纸，
     * 自定义恒默认；Win.DisplayBg 同源）。 */
    val OledBase: Color
        get() = Win.DisplayBg
    val GlassTint: Color
        get() = if (Win.isDark) Win.TitleBar else Win.DisplayBg
    // 零装饰描边（Mochi 规范）：玻璃边 token 已删，
    // Dock/开始菜单/窗口/桌面件一律靠 tint 色阶区分。
    // 次级字统一绑 Win.TextDim（单源）：旧 alpha 0.62 压
    // 玻璃/壁纸对比度随底漂移且与正文次级字两套值
    val TextPrimary: Color
        get() = Win.TextMain
    val TextSecondary: Color
        get() = Win.TextDim
    // TextDisabled 死 token 已删（零引用、alpha 0.38 对比度
    // 不达标，与 Win.TextDisabled 同名双源易误用重蹈黑配黑）。

    /** 窗口背景模糊强度（%），用户定版 25。 */
    const val WindowBlurPercent = 25f
    val WindowBlurRadiusDp = (WindowBlurPercent * 1.2f).dp

    // ---- 间距体系（2026-12-26 kotiya 提示词）----
    // 全部 4 的倍数，由外到内递减、同层级同档：
    // 页边距 24 / 卡片间·不同组 16 / 标题与说明·
    // 同组 8 / 文字与图标 4；真实视觉间距合并计算，
    // 同一间隙只垫一份不双叠。胶囊主 56/次 44、
    // 圆钮 48、圆角 32/28/16 三档。底距以物理底
    // 推导：Dock 底距 16 + 胶囊 56，内容末行避让
    // 再留 16 呼吸（与 iOS DesignTokens 同档）。
    val PageMargin = 24.dp
    /** 卡片间 / 不同组间距。 */
    val Gap = 16.dp
    /** 标题与说明 / 同组间距。 */
    val TitleGap = 8.dp
    /** 文字与图标间距。 */
    val IconGap = 4.dp
    /** 顶栏距安全区顶（窗内顶栏同口径，同组档）。 */
    val TopBarGap = 8.dp
    val CapsulePrimaryHeight = 56.dp
    val CapsuleSecondaryHeight = 44.dp
    val RoundButtonSize = 48.dp
    /** 最小触控区（胶囊视觉可小于此，命中区不小于此）。 */
    val TouchTarget = 48.dp
    val CornerLarge = 32.dp
    val CornerMedium = 28.dp
    val CornerSmall = 16.dp
    /** 卡片内边距（内部间距口径，非页面边距）。 */
    val CardPadding = 16.dp

    val WindowCorner = CornerLarge
    val DockCorner = CornerMedium
    /** Dock 内选中块圆角：同心内缩 = 外圆角 − 横向内边距
     *  （TitleGap 8），28 − 8 = 20，与胶囊外框同心。 */
    val DockInnerCorner = DockCorner - TitleGap
    val TitleBarHeight = 48.dp
    val DockHeight = CapsulePrimaryHeight
    val DockBottomMargin = 16.dp
    /** 内容区底部安全间距：Dock 高 56 + 下边距 16 +
     *  8 呼吸 = 80（旧 88 多留 8，末行与 Dock 间隙
     *  仍有 8 不遮任务栏，收紧一档还给内容）。 */
    val BottomSafeInset = DockHeight + DockBottomMargin + 8.dp
    /** 窗口底边可贴线：Dock 顶边上方只留 4dp，拖动可贴底栏不进 Dock 后。 */
    val WindowBottomInset = DockHeight + DockBottomMargin + 4.dp

    /**
     * 内容设计高（dp）：内部是固定堆叠、无自有滚动的面板，
     * 窗高小于此值时容器侧定高滚动兜底，底部才可达。
     * 编辑器固定堆叠约 634（卷帘正常高 240 + 三模块卡 +
     * 列表下限）+ 面板头/边距约 66，取 700。卷帘已改
     * 弹性高（容器不足收缩至 120 下限，见 MidiEditor），
     * 本兜底保留无害：窗高低于约 580 或大字体下固定
     * 模块仍可能超高，定高滚动保证底部可达；正常高时
     * 内层=视口高零滚动，不清零。
     * 其余面板自有滚动，返回 0 不兜底。
     */
    fun designContentHeightDp(kind: Win2Kind): Float = when (kind) {
        Win2Kind.EDITOR -> 700f
        else -> 0f
    }

    /** 平板断点：600 双栏起步，840 横屏三栏/大面板，1200 大平板。 */
    const val TabletMinWidthDp = 600f
    const val TabletLandscapeWidthDp = 840f
    const val LargeTabletWidthDp = 1200f
    /** Win11 开始菜单比例：桌面端固定 640×720 上限，不随大屏铺满。 */
    val StartMenuMaxWidth = 640.dp
    val StartMenuMaxHeight = 720.dp
    val StartMenuCorner = CornerLarge
    val StartMenuFooter: Color
        get() = if (Win.isDark) Color.Black.copy(alpha = 0.35f) else Color.Black.copy(alpha = 0.10f)

    /**
     * 玻璃底色不透明度：无壁纸实底 1（零模糊层，
     * 见 windowGlassBlur）；有壁纸才随模糊强度变透、
     * 透出已模糊的壁纸色块。地板按 veil 兜底后
     * 实算（深色底布值 ≤0.42、浅色 ≥0.61）：聚焦
     * 0.62 时白字 ≥9.9:1、次级字 ≥6.7:1（深），
     * 主字 ≥10:1（浅），远超 AA；旧地板 0.78/0.82
     * 把模糊壁纸压得看不见。0% 或 API<31 无真模糊
     * 时 0.92 保可读（锐利壁纸不透字）。
     */
    val GlassTintAlphaFocused: Float
        get() = glassAlpha(focused = true)
    val GlassTintAlphaUnfocused: Float
        get() = glassAlpha(focused = false)
    val StartMenuTintAlpha: Float
        get() = when {
            !Ui2WallpaperStore.hasWallpaper -> 1f
            Build.VERSION.SDK_INT < 31 ||
                DesktopStore.config.blurPercent <= 0f -> 0.92f
            else -> (0.84f - 0.34f * blurFraction())
                .coerceAtLeast(0.62f)
        }

    private fun blurFraction(): Float =
        (DesktopStore.config.blurPercent / 100f).coerceIn(0f, 1f)

    private fun glassAlpha(focused: Boolean): Float {
        if (!Ui2WallpaperStore.hasWallpaper) return 1f
        if (Build.VERSION.SDK_INT < 31 ||
            DesktopStore.config.blurPercent <= 0f
        ) {
            return 0.92f
        }
        val t = blurFraction()
        return if (focused) {
            (0.80f - 0.38f * t).coerceAtLeast(0.62f)
        } else {
            (0.86f - 0.34f * t).coerceAtLeast(0.68f)
        }
    }
}
