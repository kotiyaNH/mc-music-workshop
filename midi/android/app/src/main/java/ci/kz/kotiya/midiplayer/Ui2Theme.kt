package ci.kz.kotiya.midiplayer

import android.content.Context
import androidx.compose.runtime.Composable
import androidx.compose.runtime.compositionLocalOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.unit.dp
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.tween
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.material3.Text
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.ui.Alignment
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.delay
import kotlinx.collections.immutable.persistentListOf
import ci.kz.kotiya.midiplayer.ui2.Ui2WallpaperStore
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import ui.feice.mochi.basic.MochiButtonDefaults
import ui.feice.mochi.basic.MochiButtonStyle
import ui.feice.mochi.basic.MochiDropdownDefaults
import ui.feice.mochi.basic.MochiIconButton
import ui.feice.mochi.basic.MochiIconDropdown
import ui.feice.mochi.basic.MochiItem
import ui.feice.mochi.basic.MochiSurface
import ui.feice.mochi.shape.MochiRoundedRectangle

// 从 MainActivity.kt 原样抽出（安卓集成 C）：WinPalette/WinDarkPalette/
// WinLightPalette/Win/WinRadius/ThemeMode/LocalWinVisible/WinId，
// 及 FilePicker/McSimulator 依赖的共享组件（ModuleCard/TitleBarButton/
// LatestMenu 等，已换 Mochi 芯）。旧真 backdrop 栈（WinBackdrop/
// winBackdropBlur/winGlassBackdrop）与 WinVectorIcon 图标系已随
// Mochi 化删除：壳层窗口模糊走 shell 自己的采样，不再经此处。
// WinDarkPalette/WinLightPalette 为 internal——新壳切浅色要给
// Win.palette 赋值。依赖：DesktopStore.config.blurPercent
// （DesktopPrefs.kt，Win.WindowGlass/DialogGlass 底色随模糊强度）。

// 黑白灰设计语言（与 iOS 对齐）：全界面中性灰阶，白色只给主操作
// （播放键/选中态），状态色（危险/静音/电平过载/播放头）克制保留。
// Win 的每个颜色都委托到当前
// palette 状态，切换深浅时读过颜色的组件自动重组；文字对比度
// 主文字 ≥7:1、次级 ≥4.5:1（深浅两套都验算过）。
internal data class WinPalette(
    val isDark: Boolean,
    val titleBar: Color,
    val menuBar: Color,
    val toolBar: Color,
    val panel: Color,
    val panelHigh: Color,
    val buttonBg: Color,
    val buttonBorder: Color,
    val border: Color,
    val textMain: Color,
    val textDim: Color,
    val textDisabled: Color,
    val displayBg: Color,
    val displayText: Color,
    val accent: Color,
    val accentBright: Color,
    val selectedBg: Color,
    val selectedFg: Color,
    val lyricBg: Color,
    val lyricFg: Color,
    val closeHover: Color,
    val laneEven: Color,
    val laneOdd: Color,
    val gridLine: Color,
    val rollWhiteRow: Color,
    val rollBlackRow: Color,
    val keyWhite: Color,
    val keyBlack: Color,
    val keyLabel: Color,
    val playhead: Color,
    val green: Color,
    val greenSoft: Color,
)

internal val WinDarkPalette = WinPalette(
    // 深色：纯深黑中性灰阶，accent 近白 #F2F2F2（主操作/选中）
    isDark = true,
    titleBar = Color(0xFF241D18),
    menuBar = Color(0xFF241D18),
    toolBar = Color(0xFF2B231D),
    // 玻璃胶囊（26.3.0）：半透明填充浮在环境光背景上，
    // 层级靠透明度与顶部高光，无硬边框
    panel = Color.White.copy(alpha = 0.10f),
    panelHigh = Color.White.copy(alpha = 0.14f),
    buttonBg = Color.White.copy(alpha = 0.10f),
    buttonBorder = Color.White.copy(alpha = 0.34f),
    border = Color.White.copy(alpha = 0.30f),
    textMain = Color(0xFFF5F0E9),
    textDim = Color(0xFFDCD4CB),
    // 同 iOS faint：旧 9A8D80 压 panelHigh 仅
    // 3.67:1，抬 B0A294（4.75:1）
    textDisabled = Color(0xFFA79A8C),
    displayBg = Color(0xFF1A1613),
    displayText = Color(0xFFF5F0E9),
    accent = Color(0xFFD97757),
    accentBright = Color(0xFFFFFFFF),
    selectedBg = Color.Black, // 27.8.21 黑选中白字
    selectedFg = Color.White,
    lyricBg = Color(0xFF2B231D),
    lyricFg = Color(0xFFD8D8D8),
    closeHover = Color(0xFF96455A),
    laneEven = Color(0xFF2B231D),
    laneOdd = Color(0xFF1C1C1C),
    gridLine = Color(0xFF4A4038),
    // 黑键行提亮（26.4.0）：纯黑与窗口底糊成一片，抬到
    // #17171B、白键行同步抬到 #1F1F24 保明暗差
    rollWhiteRow = Color(0xFF2C2C2C),
    rollBlackRow = Color(0xFF222222),
    keyWhite = Color(0xFFF5F0E9),
    keyBlack = Color(0xFF241D18),
    keyLabel = Color(0xFF6D6D6D),
    playhead = Color(0xFFE8A09A),
    // 绿色点缀（v2.0.12 模块化）：只给状态点/选中/已覆盖，无绿框无光晕
    green = Color(0xFF3DDC84),
    greenSoft = Color.White.copy(alpha = 0.22f), // 弱选中 SelectedSoft：与强黑选中拉开档差
)

internal val WinLightPalette = WinPalette(
    // 浅色：黑白灰反转，白底 + 近黑 accent（主操作/选中黑底白字）
    isDark = false,
    // 浅色层级（26.4.0）：旧版 panel/button 都是白半透明叠白底，
    // 层级几乎看不见；按钮改黑 5.5% 压暗、面板白更实、边框加深
    titleBar = Color(0xFFFAF9F5),
    menuBar = Color(0xFFF3EDE3),
    toolBar = Color(0xFFFAF9F5),
    panel = Color.White.copy(alpha = 0.62f),
    panelHigh = Color.White.copy(alpha = 0.80f),
    buttonBg = Color.Black.copy(alpha = 0.055f),
    buttonBorder = Color.Black.copy(alpha = 0.24f),
    border = Color.Black.copy(alpha = 0.20f),
    textMain = Color(0xFF2D2520),
    textDim = Color(0xFF5E5247),
    textDisabled = Color(0xFF675C50),
    displayBg = Color(0xFFFAF9F5),
    displayText = Color(0xFF2D2520),
    accent = Color(0xFFB44A24),
    accentBright = Color(0xFF000000),
    selectedBg = Color.Black, // 27.8.21 黑选中白字
    selectedFg = Color.White,
    lyricBg = Color(0xFFF7F1E8),
    lyricFg = Color(0xFF333333),
    closeHover = Color(0xFF96455A),
    laneEven = Color(0xFFFFFFFF),
    laneOdd = Color(0xFFF7F1E8),
    gridLine = Color(0xFFD8CFC2),
    rollWhiteRow = Color(0xFFFFFFFF),
    rollBlackRow = Color(0xFFE7E7EC),
    keyWhite = Color(0xFFFFFFFF),
    keyBlack = Color(0xFF222222),
    keyLabel = Color(0xFF666666),
    playhead = Color(0xFFB04A4A),
    green = Color(0xFF177A44),
    greenSoft = Color.Black.copy(alpha = 0.16f),
)


/**
 * 莫奈套装（双端同套同名同色值，iOS DesignTokens.swift
 * MonetSuite 表逐字对应；仅 duet.panelDarkHex 安卓取
 * 标题栏现值 241D18 保默认无感，iOS 取 2A221C）：
 * 每套含强调色（深/浅双值）+ 次强调（深/浅）+ 底色
 * 倾向（深画布/浅画布/浅卡/浅强卡/深面板），点选
 * 整套生效。默认陶土橙即现行暖黑/奶油纸。
 * 对比度实算：六套强调压各自画布深 6.9~10.6:1、
 * 浅 4.7~6.9:1；次强调深 6.8~10.6:1、浅
 * 4.6~5.6:1；墨字压画布深 ≥15.5:1、浅 ≥13.8:1；
 * 强调底配字 onAccent 按亮度自动黑/白（深值配黑
 * ≥8.0:1、浅值配白 ≥5.0:1）。
 */
internal data class MonetSuite(
    val id: String,
    val name: String,
    val accentDarkHex: Int,
    val accentLightHex: Int,
    val secondaryDarkHex: Int,
    val secondaryLightHex: Int,
    val canvasDarkHex: Int,
    val canvasLightHex: Int,
    val cardLightHex: Int,
    val cardStrongLightHex: Int,
    val panelDarkHex: Int,
    /** 游荡线主色（默认套装恒 D97757 不随深浅变） */
    val lineHex: Int,
) {
    companion object {
        val all: List<MonetSuite> = listOf(
            MonetSuite(
                "duet", "陶土橙",
                0xE08A6B, 0x9E4020, 0xC9A227, 0x7D560C,
                0x1A1613, 0xFAF9F5, 0xEFE6D8, 0xE7D9C4,
                0x241D18, 0xD97757,
            ),
            MonetSuite(
                "lily", "睡莲紫蓝",
                0xA9A3E3, 0x5548A0, 0x5EC8B8, 0x10685B,
                0x17171F, 0xF7F5FA, 0xE9E6F2, 0xDDD8EC,
                0x22222E, 0x8B84D6,
            ),
            MonetSuite(
                "rose", "雾粉",
                0xE8A9C9, 0x9E3A6B, 0xF0B48C, 0x8A4828,
                0x1D1618, 0xFAF5F3, 0xF2E4E2, 0xEAD3D2,
                0x2C2124, 0xD98AB0,
            ),
            MonetSuite(
                "willow", "鼠尾草绿",
                0xA8C686, 0x456D2D, 0xD8C98A, 0x6E5C26,
                0x161A15, 0xF6F8F2, 0xE6ECDC, 0xD9E2C9,
                0x21271F, 0x8FB573,
            ),
            MonetSuite(
                "cobalt", "雾蓝灰",
                0x9FB6CC, 0x3E5C76, 0xC4B5A5, 0x685A4E,
                0x15191D, 0xF4F6F8, 0xE2E8EE, 0xD2DCE5,
                0x20262C, 0x7E9DB8,
            ),
            MonetSuite(
                "wheat", "暖金",
                0xE8C46A, 0x7D560C, 0xE08A6B, 0x9A3F1F,
                0x1B1811, 0xFAF7EE, 0xF0E7D2, 0xE7D9BC,
                0x2A2519, 0xD9AE4A,
            ),
            // 黑白灰：只换背景/文字/强调，深色深灰
            // 底 #121212（iOS 同套纯黑 #000000）；
            // 红绿灯/彩虹卡/封面/状态色保留彩色
            MonetSuite(
                "mono", "黑白灰",
                0xE8E8E8, 0x2B2B2B, 0xBDBDBD, 0x5A5A5A,
                0x121212, 0xF7F7F7, 0xEDEDED, 0xE0E0E0,
                0x1E1E1E, 0x9A9A9A,
            ),
        )
        val fallback: MonetSuite = all[0]

        /** 旧单色板 id 迁移（iOS 同口径）：鸢尾紫→
         * 睡莲紫蓝、日出橘→陶土橙、中性黑白→黑白灰。 */
        fun migratedID(saved: String?): String = when (saved) {
            "iris" -> "lily"
            "sunrise" -> "duet"
            "neutral" -> "mono"
            "custom" -> "custom"
            else -> if (all.any { it.id == saved }) {
                saved ?: fallback.id
            } else {
                fallback.id
            }
        }
    }
}

/**
 * 自定义色对比兜底（双端同一算法，iOS AccentContrast
 * 逐字对应）：用户选的原色只作种子，生效色按模式
 * 钳制——浅色向黑缩放至压奶油纸 ≥4.5:1（过浅自动
 * 压深），深色向白混合至压暖黑 ≥4.5:1（过深自动
 * 提亮），色相不变。强调底配字黑/白取对比高者，
 * 数学下限 √21≈4.58:1 恒达 AA。
 */
internal object AccentContrast {
    fun luminance(hex: Int): Double {
        fun lin(v: Int): Double {
            val c = v / 255.0
            return if (c <= 0.04045) {
                c / 12.92
            } else {
                Math.pow((c + 0.055) / 1.055, 2.4)
            }
        }
        return 0.2126 * lin((hex shr 16) and 0xFF) +
            0.7152 * lin((hex shr 8) and 0xFF) +
            0.0722 * lin(hex and 0xFF)
    }

    fun ratio(a: Int, b: Int): Double {
        val x = luminance(a)
        val y = luminance(b)
        return (maxOf(x, y) + 0.05) / (minOf(x, y) + 0.05)
    }

    /** dark=true 产深色模式生效值，false 产浅色值。 */
    fun variant(seed: Int, dark: Boolean): Int {
        val canvas = if (dark) 0x1A1613 else 0xFAF9F5
        if (ratio(seed, canvas) >= 4.5) return seed
        var r = ((seed shr 16) and 0xFF).toDouble()
        var g = ((seed shr 8) and 0xFF).toDouble()
        var b = (seed and 0xFF).toDouble()
        repeat(40) {
            if (dark) {
                r += (255 - r) * 0.08
                g += (255 - g) * 0.08
                b += (255 - b) * 0.08
            } else {
                r *= 0.92; g *= 0.92; b *= 0.92
            }
            val hex = (Math.round(r).toInt() shl 16) or
                (Math.round(g).toInt() shl 8) or
                Math.round(b).toInt()
            if (ratio(hex, canvas) >= 4.5) return hex
        }
        return if (dark) 0xF5F0E9 else 0x2D2520
    }

    /** 强调底上的字：黑/白取对比高者（恒 ≥4.58:1）。 */
    fun onAccentHex(bg: Int): Int =
        if (ratio(bg, 0x000000) >= ratio(bg, 0xFFFFFF)) {
            0x000000
        } else {
            0xFFFFFF
        }
}

internal fun hexColor(hex: Int): Color =
    Color(0xFF000000.toInt() or (hex and 0xFFFFFF))

/**
 * 强调色中枢：套装/自定义色状态 + 持久化，Win 与
 * Mochi ThemeController keyColor 读此处即时生效。
 * 持久化键双端同名同义（SharedPreferences
 * `midi_player`）：ui2AccentV1 存套装 id 或
 * "custom"，ui2CustomAccentV1 存自定义种子色
 * 0xRRGGBB 整数。MainActivity 冷启动 ensureInit。
 */
internal object Ui2AccentStore {
    const val CUSTOM_ID = "custom"
    /** 自定义种子默认陶土橙 D97757（生效值经钳制） */
    const val DEFAULT_CUSTOM_HEX = 0xD97757

    var accentID by mutableStateOf(MonetSuite.fallback.id)
        private set
    var customHex by mutableStateOf(DEFAULT_CUSTOM_HEX)
        private set
    private var appContext: Context? = null

    fun ensureInit(context: Context) {
        if (appContext != null) return
        val ctx = context.applicationContext
        appContext = ctx
        val prefs = ctx.getSharedPreferences(
            "midi_player", Context.MODE_PRIVATE,
        )
        accentID = MonetSuite.migratedID(
            prefs.getString("ui2AccentV1", null),
        )
        customHex = if (prefs.contains("ui2CustomAccentV1")) {
            prefs.getInt(
                "ui2CustomAccentV1", DEFAULT_CUSTOM_HEX,
            ) and 0xFFFFFF
        } else {
            DEFAULT_CUSTOM_HEX
        }
    }

    private fun persist() {
        appContext?.getSharedPreferences(
            "midi_player", Context.MODE_PRIVATE,
        )?.edit()
            ?.putString("ui2AccentV1", accentID)
            ?.putInt("ui2CustomAccentV1", customHex)
            ?.apply()
    }

    fun select(id: String) {
        accentID = MonetSuite.migratedID(id)
        persist()
    }

    fun setCustom(hex: Int) {
        customHex = hex and 0xFFFFFF
        accentID = CUSTOM_ID
        persist()
    }

    /** 恢复默认：陶土橙套装（自定义种子保留）。 */
    fun reset() = select(MonetSuite.fallback.id)

    val isCustom: Boolean get() = accentID == CUSTOM_ID
    /** 黑白灰外观：只驱动背景/文字/强调中性化 */
    val isMono: Boolean get() = accentID == "mono"

    /** 当前套装（自定义时底色倾向回默认套装，
     * 自定义只换强调色、不动奶油纸/暖黑底）。 */
    val suite: MonetSuite
        get() = MonetSuite.all.firstOrNull { it.id == accentID }
            ?: MonetSuite.fallback

    val accentDarkHex: Int
        get() = if (isCustom) {
            AccentContrast.variant(customHex, dark = true)
        } else {
            suite.accentDarkHex
        }
    val accentLightHex: Int
        get() = if (isCustom) {
            AccentContrast.variant(customHex, dark = false)
        } else {
            suite.accentLightHex
        }

    fun accent(dark: Boolean): Color =
        hexColor(if (dark) accentDarkHex else accentLightHex)

    /** 次强调（套装配套；自定义时同强调）。 */
    fun secondary(dark: Boolean): Color = if (isCustom) {
        accent(dark)
    } else {
        hexColor(
            if (dark) {
                suite.secondaryDarkHex
            } else {
                suite.secondaryLightHex
            },
        )
    }

    fun onAccent(dark: Boolean): Color = hexColor(
        AccentContrast.onAccentHex(
            if (dark) accentDarkHex else accentLightHex,
        ),
    )

    fun onSecondary(dark: Boolean): Color = hexColor(
        AccentContrast.onAccentHex(
            if (isCustom) {
                if (dark) accentDarkHex else accentLightHex
            } else if (dark) {
                suite.secondaryDarkHex
            } else {
                suite.secondaryLightHex
            },
        ),
    )

    /** Mochi ThemeController 种子：浅色生效值
     * （默认恒 B44A24，与 27.8.30 断 Monet 种子一致；
     * Neutral 中性色阶不变，只换种子色相）。 */
    val keyColor: Color get() = accent(dark = false)

    /** 游荡线主色：套装 lineHex / 自定义钳制深值。 */
    val lineColor: Color
        get() = if (isCustom) {
            hexColor(
                AccentContrast.variant(customHex, dark = true),
            )
        } else {
            hexColor(suite.lineHex)
        }

    /** 次线色（套装次强调深值，默认恒金 C9A227）。 */
    val lineSecondaryColor: Color
        get() = if (isCustom) {
            lineColor
        } else {
            hexColor(suite.secondaryDarkHex)
        }

    fun canvas(dark: Boolean): Color = hexColor(
        if (dark) suite.canvasDarkHex else suite.canvasLightHex,
    )

    // ---- 套装派生（单源）----
    // mono 时界面色一律走 121212 系灰阶（深）/ F7F7F7
    // 系灰阶（浅）：画布 121212、玻璃/卡 1E1E1E、
    // 柔卡 2A2A2A、强卡 333333；浅色卡 FFFFFF、
    // 柔卡 EDEDED、强卡 E0E0E0。
    // 非 mono 的彩色套装（睡莲/雾粉/鼠尾草/雾蓝灰/
    // 暖金）走 suiteDerived：写死的暖中性色（33291F/
    // 2B231D/241D18/F5F0E9/2D2520/EDE2D3 等）按套装
    // 色相派生、保明度与色度，只换色相，卡片/侧栏/
    // 底栏/玻璃零暖棕残留；陶土橙品牌色精确映射到
    // 套装线色/强调/次强调。duet（默认）与 custom
    // （只换强调色、底色不动）原样返回，零变化。
    // 功能色（红绿灯/彩虹卡/封面/状态/警告）饱和且
    // 非品牌色不经派生、保留原色。
    /** 当前是否走彩色套装派生（mono/duet/custom 不派生）。 */
    val derivesSuite: Boolean
        get() = !isMono && !isCustom &&
            accentID != MonetSuite.fallback.id

    /** HSL 三元组：色相 0~360 / 饱和 0~1 / 明度 0~1。 */
    private fun hslOf(color: Color): Triple<Float, Float, Float> {
        val maxC = max(color.red, max(color.green, color.blue))
        val minC = min(color.red, min(color.green, color.blue))
        val light = (maxC + minC) / 2f
        val chroma = maxC - minC
        if (chroma <= 0f) return Triple(0f, 0f, light)
        val sat = chroma / (1f - abs(2f * light - 1f))
            .coerceAtLeast(0.0001f)
        val hue = when (maxC) {
            color.red -> 60f * (((color.green - color.blue) /
                chroma) % 6f)
            color.green -> 60f * ((color.blue - color.red) /
                chroma + 2f)
            else -> 60f * ((color.red - color.green) /
                chroma + 4f)
        }
        return Triple((hue + 360f) % 360f, sat, light)
    }

    private fun colorOfHsl(
        hue: Float,
        sat: Float,
        light: Float,
        alpha: Float,
    ): Color {
        val chroma = (1f - abs(2f * light - 1f)) * sat
        val x = chroma * (1f - abs((hue / 60f) % 2f - 1f))
        val m = light - chroma / 2f
        val (r, g, b) = when {
            hue < 60f -> Triple(chroma, x, 0f)
            hue < 120f -> Triple(x, chroma, 0f)
            hue < 180f -> Triple(0f, chroma, x)
            hue < 240f -> Triple(0f, x, chroma)
            hue < 300f -> Triple(x, 0f, chroma)
            else -> Triple(chroma, 0f, x)
        }
        return Color(r + m, g + m, b + m, alpha)
    }

    /** 饱和色派生的饱和缩放：套装强调饱和 / 陶土橙
     *  线色饱和（雾蓝灰约 0.48，磁贴/品牌色派生后
     *  落在套装雾度内，不抢成高饱和蓝）。 */
    private fun saturationScale(): Float {
        val suiteSat = hslOf(hexColor(suite.accentDarkHex)).second
        val duetSat = hslOf(hexColor(0xD97757)).second
        return (suiteSat / duetSat).coerceIn(0.35f, 1f)
    }

    /**
     * 暖色按套装色相派生（保明度）：暖中性（色度
     * ≤0.17）保饱和只转色相，色度不变；暖饱和
     * （5A3A28 类）饱和按套装雾度缩放。陶土橙品牌
     * 色精确映射语义色。非暖/无色度原样。
     * 例（雾蓝灰 h≈210）：33291F→1F2A33、
     * 2B231D→1D242B、F5F0E9→E9EFF5、
     * EDE2D3→D3E1ED、2D2520→20272D。
     */
    fun suiteDerived(color: Color): Color {
        if (!derivesSuite) return color
        val rgb = ((color.red * 255f).roundToInt() shl 16) or
            ((color.green * 255f).roundToInt() shl 8) or
            (color.blue * 255f).roundToInt()
        when (rgb) {
            // 陶土橙线色 -> 套装线色
            0xD97757 -> return lineColor.copy(alpha = color.alpha)
            // 陶土金次线 -> 套装次强调（深值）
            0xC9A227 -> return secondary(dark = true)
                .copy(alpha = color.alpha)
            // 浅色强调档 -> 套装浅色强调
            0xB44A24, 0x9E4020 -> return accent(dark = false)
                .copy(alpha = color.alpha)
            // 深色强调亮档 -> 套装深色强调
            0xF0A583 -> return accent(dark = true)
                .copy(alpha = color.alpha)
        }
        val maxC = max(color.red, max(color.green, color.blue))
        val minC = min(color.red, min(color.green, color.blue))
        val chroma = maxC - minC
        if (chroma <= 0.02f) return color
        val (hue, sat, light) = hslOf(color)
        if (hue !in 5f..65f) return color
        val suiteHue = hslOf(hexColor(suite.lineHex)).first
        val newSat = if (chroma <= 0.17f) {
            sat
        } else {
            sat * saturationScale()
        }
        return colorOfHsl(suiteHue, newSat, light, color.alpha)
    }

    /**
     * 底栏/开始菜单图标磁贴派生：mono 去色保明度；
     * 彩色套装全色相转套装色相（保明度、饱和按
     * 套装雾度缩放），磁贴靠明度差区分、不再一排
     * 暖棕；duet/custom 原色。
     */
    fun suiteTile(color: Color): Color {
        if (isMono) return monoGrayscale(color)
        if (!derivesSuite) return color
        val (_, sat, light) = hslOf(color)
        val suiteHue = hslOf(hexColor(suite.lineHex)).first
        return colorOfHsl(
            suiteHue, sat * saturationScale(), light, color.alpha,
        )
    }

    /** mono 时换中性色；彩色套装时暖色派生；
     *  duet/custom 保持 [color] 原值。 */
    fun monoOr(color: Color, mono: Color): Color =
        if (isMono) mono else suiteDerived(color)

    /** mono 时按深浅换中性色；其余同 [monoOr]。 */
    fun monoOr(
        color: Color,
        dark: Boolean,
        monoDarkHex: Int,
        monoLightHex: Int,
    ): Color = if (isMono) {
        hexColor(if (dark) monoDarkHex else monoLightHex)
    } else {
        suiteDerived(color)
    }

    /** mono 时去色保明度（磁贴/环境光等靠明度区分处），
     *  非 mono 原样。alpha 保留。 */
    fun monoGrayscale(color: Color): Color {
        if (!isMono) return color
        val gray = 0.299f * color.red +
            0.587f * color.green + 0.114f * color.blue
        return Color(gray, gray, gray, color.alpha)
    }

    /** mono 卡面（深 1E1E1E / 浅 FFFFFF）。 */
    fun monoCard(dark: Boolean): Color =
        hexColor(if (dark) 0x1E1E1E else 0xFFFFFF)

    /** mono 柔卡/内层（深 2A2A2A / 浅 EDEDED）。 */
    fun monoCardSoft(dark: Boolean): Color =
        hexColor(if (dark) 0x2A2A2A else 0xEDEDED)

    /** mono 强卡/当前项（深 333333 / 浅 E0E0E0）。 */
    fun monoCardStrong(dark: Boolean): Color =
        hexColor(if (dark) 0x333333 else 0xE0E0E0)

    /** mono 玻璃面（底栏/对话框/侧栏，深 1E1E1E /
     *  浅 FFFFFF），alpha 由调用方叠。 */
    fun monoGlass(dark: Boolean): Color = monoCard(dark)
}

internal object Win {
    var palette by mutableStateOf(WinDarkPalette)
    val isDark: Boolean get() = palette.isDark
    // 标题/菜单/工具栏底随套装底色倾向（默认与
    // palette 现值一致：深 241D18 / 浅画布与浅卡）
    val TitleBar: Color
        get() = if (isDark) {
            hexColor(Ui2AccentStore.suite.panelDarkHex)
        } else {
            Ui2AccentStore.canvas(dark = false)
        }
    val MenuBar: Color
        get() = if (isDark) {
            hexColor(Ui2AccentStore.suite.panelDarkHex)
        } else {
            hexColor(Ui2AccentStore.suite.cardLightHex)
        }
    val ToolBar: Color
        get() = if (Ui2AccentStore.isMono) {
            hexColor(
                if (isDark) {
                    Ui2AccentStore.suite.panelDarkHex
                } else {
                    Ui2AccentStore.suite.canvasLightHex
                },
            )
        } else {
            Ui2AccentStore.suiteDerived(palette.toolBar)
        }
    val Panel: Color get() = palette.panel
    val PanelHigh: Color get() = palette.panelHigh
    val ButtonBg: Color get() = palette.buttonBg
    val ButtonBorder: Color get() = palette.buttonBorder
    val Border: Color get() = palette.border
    // 黑白灰文字中性灰阶（功能彩色不跟随灰化）
    val TextMain: Color
        get() = if (Ui2AccentStore.isMono) {
            hexColor(if (isDark) 0xF2F2F2 else 0x1C1C1E)
        } else {
            Ui2AccentStore.suiteDerived(palette.textMain)
        }
    val TextDim: Color
        get() = if (Ui2AccentStore.isMono) {
            hexColor(if (isDark) 0xC7C7CC else 0x48484A)
        } else {
            Ui2AccentStore.suiteDerived(palette.textDim)
        }
    val TextDisabled: Color
        get() = if (Ui2AccentStore.isMono) {
            hexColor(if (isDark) 0xAEAEB2 else 0x636366)
        } else {
            Ui2AccentStore.suiteDerived(palette.textDisabled)
        }
    /** 画布底随套装倾向（自定义恒默认暖黑/奶油纸） */
    val DisplayBg: Color get() = Ui2AccentStore.canvas(isDark)
    val DisplayText: Color get() = TextMain
    /** 生效强调色（套装/自定义钳制值，深浅双值） */
    val Accent: Color get() = Ui2AccentStore.accent(isDark)
    /** 旧名保留：原白/黑中性强调，现与 Accent 同源
     * 跟随套装（选中/指示/光标随强调色走）；配字
     * 一律 OnAccent 自动黑/白，不再假设白底黑字。 */
    val AccentBright: Color get() = Accent
    /** 次强调色（套装配套色） */
    val AccentSecondary: Color
        get() = Ui2AccentStore.secondary(isDark)
    val OnAccentSecondary: Color
        get() = Ui2AccentStore.onSecondary(isDark)
    /** 游荡线主色（默认恒陶土橙 D97757） */
    val LineColor: Color get() = Ui2AccentStore.lineColor
    // mono 选中 = 强调底+配字（深 E8E8E8/黑字、
    // 浅 2B2B2B/白字），非 mono 保持黑底白字；
    // chip/分段/侧栏/Dock/提示条共用此对、成对取用。
    val SelectedBg: Color
        get() = Ui2AccentStore.monoOr(palette.selectedBg, Accent)
    val SelectedFg: Color
        get() = Ui2AccentStore.monoOr(palette.selectedFg, OnAccent)
    val LyricBg: Color
        get() = Ui2AccentStore.monoOr(
            palette.lyricBg, isDark, 0x1E1E1E, 0xEDEDED,
        )
    val LyricFg: Color
        get() = Ui2AccentStore.suiteDerived(palette.lyricFg)
    val CloseHover: Color get() = palette.closeHover
    val LaneEven: Color
        get() = Ui2AccentStore.monoOr(
            palette.laneEven, isDark, 0x1E1E1E, 0xFFFFFF,
        )
    val LaneOdd: Color
        get() = Ui2AccentStore.monoOr(
            palette.laneOdd, isDark, 0x161616, 0xF2F2F2,
        )
    val GridLine: Color
        get() = Ui2AccentStore.monoOr(
            palette.gridLine, isDark, 0x3A3A3A, 0xD9D9D9,
        )
    val RollWhiteRow: Color
        get() = Ui2AccentStore.suiteDerived(palette.rollWhiteRow)
    val RollBlackRow: Color
        get() = Ui2AccentStore.monoOr(
            palette.rollBlackRow, isDark, 0x222222, 0xE6E6E6,
        )
    val KeyWhite: Color
        get() = Ui2AccentStore.monoOr(
            palette.keyWhite, isDark, 0xF2F2F2, 0xFFFFFF,
        )
    val KeyBlack: Color
        get() = Ui2AccentStore.monoOr(
            palette.keyBlack, isDark, 0x1C1C1C, 0x222222,
        )
    val KeyLabel: Color
        get() = Ui2AccentStore.suiteDerived(palette.keyLabel)
    val Playhead: Color get() = palette.playhead
    val Green: Color get() = palette.green
    val GreenSoft: Color get() = palette.greenSoft
    /** 玻璃填充/顶部高光（26.3.0）：深色白玻璃、浅色白玻璃更实。 */
    val GlassFill: Color
        get() = if (isDark) Color.White.copy(alpha = 0.16f)
                else Color.Black.copy(alpha = 0.09f)
    val GlassHighlight: Color
        get() = if (isDark) Color.White.copy(alpha = 0.30f)
                else Color.Black.copy(alpha = 0.16f)
    /** 浅色玻璃基色：彩色套装走套装浅画布（雾蓝灰
     *  F4F6F8 类），duet/custom/mono 保持纯白不变。 */
    private val glassLightBase: Color
        get() = if (Ui2AccentStore.derivesSuite) {
            Ui2AccentStore.canvas(dark = false)
        } else {
            Color.White
        }
    /** 窗口毛玻璃（真 backdrop）：无壁纸时零模糊层
     *  （windowGlassBlur 直接 return）且底色实底
     *  alpha=1，不假装透玻璃；仅有壁纸才采样模糊，
     *  alpha 随模糊强度 0.80→0.66（25%→0.683，
     *  ≥30%→0.66），透出已模糊的壁纸色块。对比度
     *  实算（壁纸 veil 深 0.58/浅 0.62 兜底后）：
     *  深色最亮壁纸下底布值 ≤0.42，玻璃 0.66 叠
     *  面板色后白字 ≥11:1、次级字 ≥7.6:1；浅色最暗
     *  壁纸下底布值 ≥0.61，玻璃 0.66 后主字 ≥10:1。
     *  壁纸在但模糊 0% 真关：不画模糊层、底色 94%
     *  防锐利壁纸透字；API <31 无 RenderEffect，
     *  底色 92%。 */
    val WindowGlass: Color
        get() {
            val blur = DesktopStore.config.blurPercent
            val a = when {
                !Ui2WallpaperStore.hasWallpaper -> 1f
                blur <= 0f -> 0.94f
                android.os.Build.VERSION.SDK_INT >= 31 ->
                    0.80f - (blur.coerceIn(0f, 30f) / 30f) * 0.14f
                else -> 0.92f
            }
            return if (isDark) {
                hexColor(Ui2AccentStore.suite.panelDarkHex)
                    .copy(alpha = a)
            } else {
                glassLightBase.copy(alpha = a)
            }
        }
    /** 模块卡填充：无壁纸实底 alpha=1；有壁纸 55%
     *  不透明，与窗口玻璃底叠加后约 85%+ 覆盖，卡内
     *  文字对比保可读，卡间隙透出采样模糊色块。
     *  深色 33291F 经 monoOr 按套装派生（雾蓝灰
     *  1F2933），零暖棕残留。 */
    val CardFill: Color
        get() {
            val a = Ui2WallpaperStore.glassAlpha(0.55f)
            return Ui2AccentStore.monoOr(
                if (isDark) {
                    Color(0xFF33291F).copy(alpha = a)
                } else {
                    glassLightBase.copy(alpha = a)
                },
                Ui2AccentStore.monoCardSoft(isDark)
                    .copy(alpha = a),
            )
        }
    /** 选中态底（26.4.0 合并）：全界面选中只用这一档中性灰，
     *  GreenSoft 仅作旧名保留给工坊面板，值与此一致。 */
    val SelectedSoft: Color get() = palette.greenSoft
    /** 悬浮条玻璃（任务栏/菜单栏/工具栏/桌面小部件）：
     *  无壁纸实底 alpha=1；有壁纸深 78%/浅 85%，
     *  浮在壁纸之上保文字对比。深色 2B231D 经
     *  monoOr 按套装派生（雾蓝灰 1D242B）。 */
    val BarGlass: Color
        get() {
            val a = Ui2WallpaperStore.glassAlpha(
                if (isDark) 0.78f else 0.85f,
            )
            return Ui2AccentStore.monoOr(
                if (isDark) {
                    Color(0xFF2B231D).copy(alpha = a)
                } else {
                    glassLightBase.copy(alpha = a)
                },
                Ui2AccentStore.monoGlass(isDark).copy(alpha = a),
            )
        }
    /** 对话框/菜单玻璃：无壁纸实底 alpha=1；有壁纸
     *  90%→82% 随模糊变透，透一点底色有玻璃感
     *  又不糊字。 */
    val DialogGlass: Color
        get() {
            // 对话框是独立窗口，采不到主窗口桌面采样层（真
            // 模糊只给窗内表面），这里只让底色随模糊强度
            // 变透保持语义一致；API <31 / 模糊关时 92%
            // 半透明降级保可读；无壁纸直接实底。
            val blur = DesktopStore.config.blurPercent
            val a = when {
                !Ui2WallpaperStore.hasWallpaper -> 1f
                blur > 0f &&
                    android.os.Build.VERSION.SDK_INT >= 31 ->
                    0.90f - (blur.coerceIn(0f, 30f) / 30f) * 0.08f
                else -> 0.92f
            }
            return Ui2AccentStore.monoOr(
                if (isDark) {
                    Color(0xFF2B231D).copy(alpha = a)
                } else {
                    glassLightBase.copy(alpha = a)
                },
                Ui2AccentStore.monoGlass(isDark)
                    .copy(alpha = a),
            )
        }
    /** 强调底配字：按生效强调色相对亮度自动黑/白，
     * 深/浅各算各的，恒 ≥4.58:1（默认深值配黑
     * 8.0:1、浅值配白 5.3:1）。 */
    val OnAccent: Color get() = Ui2AccentStore.onAccent(isDark)
    /** 强调徽章字色（强调 alpha 底上）：深 F0A583 /
     *  浅 7A2E12，压强调 0.20 底双态过 AA；彩色套装
     *  经 suiteDerived 转套装色相，mono 走强调配字。 */
    val AccentBadgeText: Color
        get() = Ui2AccentStore.monoOr(
            if (isDark) Color(0xFFF0A583) else Color(0xFF7A2E12),
            TextMain,
        )
    /** 危险/关闭红字：深色提亮保证黑底可读，浅色走调色板。 */
    val Danger: Color get() = if (isDark) Color(0xFFF2A9B8) else palette.closeHover
}



/** 圆角标尺与 ShellTokens 三档对齐（卡 28=CornerMedium、
 *  内 16=CornerSmall；旧窗24/小10/胶囊及 Dp 常量零引用已删，
 *  双体系散值夜审清理）。Mochi G2 连续曲率，正圆才 CircleShape。 */
internal object WinRadius {
    val Card = MochiRoundedRectangle(28.dp)
    val Inner = MochiRoundedRectangle(16.dp)
}

/** 窗口可见性（G 性能）：最小化/被上层窗口完全遮挡时为 false，
 *  内容里的帧时钟与进度订阅据此停跑，不再为看不见的窗口逐帧
 *  重绘/重组。注入链：ShellRoot 按 z 序矩形差集算遮挡，
 *  Win2Frame 以 visible && winVisible provides 给窗内容；
 *  手机单页 provides true。窗口外默认 true。 */
internal val LocalWinVisible = compositionLocalOf { true }

/** 主题模式：跟随系统 / 浅色 / 深色（设置与视图菜单可切换，持久化）。 */
internal enum class ThemeMode { SYSTEM, LIGHT, DARK }

/** 浮动窗口种类（v0.1.9 专业 DAW：走带/音轨/卷帘/混音台/五线谱/曲库
 *  全部可拖可缩放，默认按预览 v2 平铺；五线谱默认关闭、视图菜单打开）。 */
internal enum class WinId(val title: String) {
    TRANSPORT("走带"),
    PROJECT("音轨"),
    ROLL("钢琴卷帘"),
    MIXER("混音台"),
    SCORE("五线谱"),
    LIBRARY("曲库"),
    SOUND("音色"),
    SETTINGS("设置"),
    ABOUT("关于 MC音乐工坊"),
    LICENSE("许可证"),
    WORKSHOP("MC 工坊"),
}



// ---- 集成补抽：FilePicker/McSimulator 依赖的旧共享组件 ----
@Composable
internal fun ModuleHeader(
    number: String,
    title: String,
    modifier: Modifier = Modifier,
    active: Boolean = true,
) {
    // 编号/圆点/横线都是装饰，不再渲染；只留标题本身
    // （number/active 参数保留兼容既有调用）。
    Row(
        modifier,
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(
            title,
            color = Win.TextMain,
            fontSize = 17.sp,
            fontWeight = FontWeight.ExtraBold,
            letterSpacing = 0.5.sp,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
        )
    }
}

/** 模块入场交错：淡入 + 上移 18px，index 越大越晚（上限封顶防长列表拖沓）。 */
@Composable
internal fun ModuleEnter(
    index: Int,
    modifier: Modifier = Modifier,
    baseDelayMs: Long = 140L,
    stepMs: Long = 45L,
    content: @Composable () -> Unit,
) {
    // 动画总闸：优雅动画关或系统减动效都直接到位
    // （旧版只认减动效，关优雅动画入场照样动）
    val motionEnabled = DesktopStore.config.elegantMotion &&
        !rememberReduceMotion()
    val enter = remember {
        Animatable(if (motionEnabled) 0f else 1f)
    }
    LaunchedEffect(Unit) {
        if (enter.value < 1f) {
            delay(baseDelayMs + index.coerceIn(0, 8) * stepMs)
            enter.animateTo(1f, tween(260))
        }
    }
    Box(
        modifier.graphicsLayer {
            alpha = enter.value
            translationY = (1f - enter.value) * 18f
        },
    ) {
        content()
    }
}

/** 编号模块卡：模块头 + 内容。容器换 MochiSurface（旧真
 *  backdrop 采样已删，卡面 Win.CardFill 半透叠窗口玻璃底）；
 *  正文卡片零装饰描边（Mochi 规范），18dp 内边距保留。
 *  fillHeight 时卡片撑满父级
 *  高度（列表类模块）。number 参数保留兼容既有调用、不渲染。 */
@Composable
internal fun ModuleCard(
    number: String,
    title: String,
    modifier: Modifier = Modifier,
    enterIndex: Int = 0,
    fillHeight: Boolean = false,
    content: @Composable ColumnScope.() -> Unit,
) {
    ModuleEnter(enterIndex, modifier) {
        MochiSurface(
            modifier = if (fillHeight) {
                Modifier.fillMaxSize()
            } else {
                Modifier.fillMaxWidth()
            },
            shape = WinRadius.Card,
            color = Win.CardFill,
            contentColor = Win.TextMain,
        ) {
            Column(
                Modifier.then(
                    if (fillHeight) {
                        Modifier.fillMaxSize()
                    } else {
                        Modifier.fillMaxWidth()
                    },
                )
                    .padding(18.dp),
            ) {
                ModuleHeader(number, title)
                Spacer(Modifier.height(12.dp))
                content()
            }
        }
    }
}

@Composable
internal fun TitleBarButton(
    label: String,
    description: String,
    closeStyle: Boolean = false,
    onClick: () -> Unit,
) {
    // 窗口按钮统一：热区 44x44（文件框标题栏同步抬 44），三颗
    // 成簇不散开；内芯换 MochiIconButton（Tonal 纯色绘制，
    // 半透明底透出标题栏、按压放大/高光由库给），圆角 10
    // 与旧内芯一致，芯宽 30 同旧、芯高随库方形 30（旧 24，
    // 仍在 42 热区内不顶栏）。关闭钮红底/红字语义不变。
    val style = MochiButtonStyle.Glass
    // 外层本身可点，44x44 热区名实相符（旧版只撑 44x42
    // 尺寸、内芯仅 30，点芯外空白无反应）；内芯子级消费。
    Box(
        Modifier.width(44.dp).height(44.dp)
            .clickable(
                interactionSource = remember {
                    MutableInteractionSource()
                },
                indication = null,
                role = Role.Button,
            ) { onClick() }
            .semantics(mergeDescendants = true) {
                contentDescription = description
            },
        contentAlignment = Alignment.Center,
    ) {
        MochiIconButton(
            onClick = onClick,
            modifier = Modifier.semantics(mergeDescendants = true) {
                contentDescription = description
            },
            style = style,
            colors = MochiButtonDefaults.colors(style).copy(
                container = if (closeStyle) {
                    Win.CloseHover.copy(
                        alpha = if (Win.isDark) 0.26f else 0.16f,
                    )
                } else {
                    Win.ButtonBg
                },
                content = if (closeStyle) Win.Danger else Win.TextMain,
                outline = if (closeStyle) {
                    Win.CloseHover.copy(alpha = 0.55f)
                } else {
                    Win.ButtonBorder
                },
                pressedContainer = if (closeStyle) {
                    Win.CloseHover.copy(alpha = 0.42f)
                } else {
                    Win.SelectedSoft
                },
            ),
            cornerRadius = 10.dp,
            size = 30.dp,
        ) {
            Text(
                label,
                color = if (closeStyle) Win.Danger else Win.TextMain,
                fontSize = 11.sp,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
    }
}

/** 标题栏纯色实底（渐变已撤）：聚焦略亮一档。 */
internal fun winTitleBarBrush(focused: Boolean): Brush =
    SolidColor(if (focused) Win.CardFill else Win.WindowGlass)


internal data class MenuEntry(
    val label: String,
    val enabled: Boolean = true,
    val checked: Boolean = false,
    val action: () -> Unit,
)

/**
 * DAW 下拉菜单：MochiIconDropdown + MochiItem 换芯（选中勾、
 * 面板包裹变形/滑选由库给），签名保留兼容既有调用——调用方
 * 自带触发钮、本组件只管受控展开，故锚点为 0 尺寸透明钮、
 * 不占位不进读屏树，面板由库锚定在触发区。offsetYDp/
 * alignment 为旧 Popup 定位参，换芯后由库决定面板方向，
 * 参数保留仅兼容调用、不再生效。enabled 项库无对应字段：
 * 点击在回调处拦截不执行（唯一调用方文件类型菜单恒启用）。
 */
@Composable
internal fun LatestMenu(
    expanded: Boolean,
    onDismiss: () -> Unit,
    entries: List<MenuEntry>,
    offsetYDp: Float = 44f,
    alignment: Alignment = Alignment.TopStart,
) {
    MochiIconDropdown(
        expanded = expanded,
        onExpandedChange = { if (!it) onDismiss() },
        items = persistentListOf(
            *entries.map { entry ->
                MochiItem(label = entry.label, checked = entry.checked)
            }.toTypedArray(),
        ),
        onItemClick = { index ->
            val entry = entries.getOrNull(index)
            if (entry != null && entry.enabled) {
                onDismiss()
                entry.action()
            }
        },
        modifier = Modifier.size(0.dp).clearAndSetSemantics { },
        colors = MochiDropdownDefaults.iconDropdownColors(
            buttonColor = Color.Transparent,
            buttonContentColor = Color.Transparent,
            panelColor = Win.DialogGlass,
        ),
        size = 0.dp,
    ) {
        Box(Modifier.size(0.dp))
    }
}


@Composable
internal fun rememberReduceMotion(): Boolean {
    val context = LocalContext.current
    return remember(context) {
        runCatching {
            android.provider.Settings.Global.getFloat(
                context.contentResolver,
                android.provider.Settings.Global.ANIMATOR_DURATION_SCALE,
                1f,
            ) == 0f
        }.getOrDefault(false)
    }
}
