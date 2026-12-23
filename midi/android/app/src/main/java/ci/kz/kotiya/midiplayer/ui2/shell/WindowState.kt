package ci.kz.kotiya.midiplayer.ui2.shell

import android.content.Context
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import org.json.JSONArray
import org.json.JSONObject

/**
 * ui2 窗口种类：与 iOS 功能同步口径（曲库/工坊/搜索音色/中控台
 * 为主入口，音轨/卷帘/混音/五线谱/编辑器/走带为工作窗）。
 * 安卓形态是多窗口桌面，种类即窗口，不做单页 Tab。
 */
enum class Win2Kind(val title: String, val minWidthDp: Float, val minHeightDp: Float) {
    LIBRARY("曲库", 320f, 360f),
    WORKSHOP("MC 工坊", 360f, 400f),
    SEARCH("搜索与音色", 320f, 360f),
    CONTROL("中控台", 320f, 360f),
    TRANSPORT("走带", 340f, 180f),
    PROJECT("音轨", 340f, 300f),
    ROLL("钢琴卷帘", 360f, 300f),
    MIXER("混音台", 340f, 300f),
    SCORE("五线谱", 340f, 320f),
    EDITOR("MIDI 编辑器", 360f, 360f),
    SOUND("音色", 320f, 340f),
    SETTINGS("设置", 340f, 380f),
    ABOUT("关于 MC音乐工坊", 300f, 320f),
    LICENSE("许可证", 300f, 320f),
    HELP("使用说明", 300f, 320f),
}

/** 窗口几何：桌面占比 0..1，旋转/分屏自适应不丢位置。 */
data class Win2Rect(val x: Float, val y: Float, val w: Float, val h: Float) {
    fun clamped(minW: Float, minH: Float): Win2Rect {
        val cw = w.coerceIn(minW.coerceAtMost(1f), 1f)
        val ch = h.coerceIn(minH.coerceAtMost(1f), 1f)
        return Win2Rect(
            x.coerceIn(0f, (1f - cw).coerceAtLeast(0f)),
            y.coerceIn(0f, (1f - ch).coerceAtLeast(0f)),
            cw, ch,
        )
    }
}

data class Win2State(
    val rect: Win2Rect,
    val open: Boolean = false,
    val minimized: Boolean = false,
    val maximized: Boolean = false,
    val z: Int = 0,
)

/**
 * 窗口管理器：开/关/最小化/最大化/置顶/拖动/缩放 + 布局持久化。
 * 布局存 SharedPreferences `ui2_shell/window_layout_v2_tablet`（相对坐标
 * JSON），损坏或旧版自动回默认，不锁死。设置窗永远可从开始菜单开。
 */
class Win2Manager(context: Context) {
    private val prefs = context.applicationContext
        .getSharedPreferences("ui2_shell", Context.MODE_PRIVATE)
    private var zTop = 0
    private var desktopWidthDp = 1280f
    private var desktopHeightDp = 800f

    val windows = mutableStateMapOf<Win2Kind, Win2State>()
    var focused by mutableStateOf<Win2Kind?>(null)
        private set

    init {
        restore()
        if (windows.values.none { it.open }) {
            open(Win2Kind.LIBRARY)
        }
    }

    fun updateDesktopSize(widthDp: Float, heightDp: Float) {
        if (widthDp > 0f) desktopWidthDp = widthDp
        if (heightDp > 0f) desktopHeightDp = heightDp
    }

    fun state(kind: Win2Kind): Win2State =
        windows[kind] ?: Win2State(
            defaultRect(kind, desktopWidthDp >= desktopHeightDp, desktopWidthDp),
        )

    fun open(kind: Win2Kind) {
        val s = state(kind)
        windows[kind] = s.copy(open = true, minimized = false, z = ++zTop)
        focused = kind
        persist()
    }

    fun close(kind: Win2Kind) {
        val s = state(kind)
        windows[kind] = s.copy(open = false, minimized = false, maximized = false)
        if (focused == kind) {
            focused = windows.entries
                .filter { it.value.open && !it.value.minimized }
                .maxByOrNull { it.value.z }?.key
        }
        persist()
    }

    fun minimize(kind: Win2Kind) {
        val s = state(kind)
        if (!s.open) return
        windows[kind] = s.copy(minimized = true)
        if (focused == kind) {
            focused = windows.entries
                .filter { it.value.open && !it.value.minimized }
                .maxByOrNull { it.value.z }?.key
        }
        persist()
    }

    /** Dock 点按：未开则开，最小化则还原，聚焦中则最小化，否则置顶。 */
    fun dockTap(kind: Win2Kind) {
        val s = state(kind)
        when {
            !s.open || s.minimized -> open(kind)
            focused == kind -> minimize(kind)
            else -> focus(kind)
        }
    }

    fun focus(kind: Win2Kind) {
        val s = state(kind)
        if (!s.open) {
            open(kind)
            return
        }
        windows[kind] = s.copy(minimized = false, z = ++zTop)
        focused = kind
        persist()
    }

    fun toggleMaximize(kind: Win2Kind) {
        val s = state(kind)
        windows[kind] = s.copy(maximized = !s.maximized, minimized = false, z = ++zTop)
        focused = kind
        persist()
    }

    fun move(kind: Win2Kind, rect: Win2Rect) {
        val s = state(kind)
        windows[kind] = s.copy(rect = rect)
    }

    fun commitLayout() = persist()

    fun resetLayout(landscape: Boolean) {
        for (kind in Win2Kind.entries) {
            val s = state(kind)
            windows[kind] = s.copy(rect = defaultRect(kind, landscape, desktopWidthDp), maximized = false)
        }
        persist()
    }

    private fun persist() {
        runCatching {
            val arr = JSONArray()
            for ((kind, s) in windows) {
                arr.put(
                    JSONObject()
                        .put("kind", kind.name)
                        .put("x", s.rect.x.toDouble())
                        .put("y", s.rect.y.toDouble())
                        .put("w", s.rect.w.toDouble())
                        .put("h", s.rect.h.toDouble())
                        .put("open", s.open)
                        .put("min", s.minimized)
                        .put("max", s.maximized)
                        .put("z", s.z),
                )
            }
            prefs.edit().putString("window_layout_v2_tablet", arr.toString()).apply()
        }
    }

    private fun restore() {
        val raw = prefs.getString("window_layout_v2_tablet", null) ?: return
        runCatching {
            val arr = JSONArray(raw)
            for (i in 0 until arr.length()) {
                val o = arr.getJSONObject(i)
                val kind = Win2Kind.entries
                    .firstOrNull { it.name == o.optString("kind") } ?: continue
                val rect = Win2Rect(
                    o.optDouble("x", 0.1).toFloat(),
                    o.optDouble("y", 0.1).toFloat(),
                    o.optDouble("w", 0.6).toFloat(),
                    o.optDouble("h", 0.7).toFloat(),
                ).clamped(0.2f, 0.2f)
                val z = o.optInt("z", 0)
                zTop = maxOf(zTop, z)
                windows[kind] = Win2State(
                    rect = rect,
                    open = o.optBoolean("open", false),
                    minimized = o.optBoolean("min", false),
                    maximized = o.optBoolean("max", false),
                    z = z,
                )
            }
            focused = windows.entries
                .filter { it.value.open && !it.value.minimized }
                .maxByOrNull { it.value.z }?.key
        }.onFailure { windows.clear() }
    }

    companion object {
        /**
         * 默认布局按平板优先：横屏大平板左右/上下平铺，窗口默认
         * 就能双栏/三栏看内容；竖屏平板双列错落；窄屏才近全宽。
         * 相对坐标保证旋转后仍成比例，不把手机单列硬拉大。
         */
        fun defaultRect(
            kind: Win2Kind,
            landscape: Boolean,
            desktopWidthDp: Float = if (landscape) 1280f else 800f,
        ): Win2Rect {
            if (!landscape) {
                if (desktopWidthDp < ShellTokens.TabletMinWidthDp) {
                    val i = kind.ordinal % 4
                    return Win2Rect(0.03f + i * 0.015f, 0.03f + i * 0.025f, 0.94f, 0.84f)
                }
                // 竖屏平板：主窗占左/右约 58%，辅窗可并排露出。
                return when (kind) {
                    Win2Kind.LIBRARY -> Win2Rect(0.025f, 0.025f, 0.60f, 0.80f)
                    Win2Kind.WORKSHOP -> Win2Rect(0.36f, 0.025f, 0.615f, 0.84f)
                    Win2Kind.SEARCH, Win2Kind.CONTROL ->
                        Win2Rect(0.20f, 0.04f, 0.60f, 0.80f)
                    Win2Kind.TRANSPORT -> Win2Rect(0.08f, 0.70f, 0.84f, 0.18f)
                    Win2Kind.PROJECT, Win2Kind.MIXER ->
                        Win2Rect(0.08f, 0.06f, 0.84f, 0.76f)
                    Win2Kind.ROLL, Win2Kind.SCORE, Win2Kind.EDITOR ->
                        Win2Rect(0.035f, 0.04f, 0.93f, 0.82f)
                    Win2Kind.SOUND, Win2Kind.SETTINGS ->
                        Win2Rect(0.22f, 0.05f, 0.56f, 0.80f)
                    Win2Kind.ABOUT, Win2Kind.LICENSE, Win2Kind.HELP ->
                        Win2Rect(0.24f, 0.08f, 0.52f, 0.74f)
                }
            }
            if (desktopWidthDp < ShellTokens.TabletLandscapeWidthDp) {
                val i = kind.ordinal % 3
                return Win2Rect(0.03f + i * 0.04f, 0.04f + i * 0.03f, 0.88f, 0.82f)
            }
            // 横屏平板：曲库左栏 + 工坊/工作区右栏，播放条底部居中。
            return when (kind) {
                Win2Kind.LIBRARY -> Win2Rect(0.018f, 0.030f, 0.405f, 0.845f)
                Win2Kind.WORKSHOP -> Win2Rect(0.438f, 0.030f, 0.544f, 0.845f)
                Win2Kind.SEARCH -> Win2Rect(0.235f, 0.035f, 0.53f, 0.835f)
                Win2Kind.CONTROL -> Win2Rect(0.270f, 0.035f, 0.46f, 0.835f)
                Win2Kind.TRANSPORT -> Win2Rect(0.255f, 0.700f, 0.49f, 0.175f)
                Win2Kind.PROJECT -> Win2Rect(0.035f, 0.045f, 0.455f, 0.825f)
                Win2Kind.MIXER -> Win2Rect(0.510f, 0.045f, 0.455f, 0.825f)
                Win2Kind.ROLL, Win2Kind.SCORE, Win2Kind.EDITOR ->
                    Win2Rect(0.055f, 0.035f, 0.89f, 0.84f)
                Win2Kind.SOUND -> Win2Rect(0.285f, 0.040f, 0.43f, 0.83f)
                Win2Kind.SETTINGS -> Win2Rect(0.255f, 0.035f, 0.49f, 0.84f)
                Win2Kind.ABOUT, Win2Kind.LICENSE, Win2Kind.HELP ->
                    Win2Rect(0.315f, 0.060f, 0.37f, 0.78f)
            }
        }
    }
}
