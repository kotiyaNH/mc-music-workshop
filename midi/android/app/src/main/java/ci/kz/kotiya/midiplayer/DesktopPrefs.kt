package ci.kz.kotiya.midiplayer

import android.content.Context
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import java.util.UUID
import org.json.JSONArray
import org.json.JSONObject

// 从 Desktop.kt 原样抽出（安卓集成 C）：DesktopShortcut/DesktopConfig/
// DesktopStore 整对象（含 add/update/remove/moveShortcut，SettingsWin11
// 仍在用）。SharedPreferences 文件名与键、JSON 字段名全部不变，旧数据
// 直接兼容。依赖：WinId（Ui2Theme.kt）、CorruptDataBackup（DataStores.kt）。
// Desktop.kt 其余桌面 UI（DesktopLayer 等）未搬，随旧文件删除。

// MARK: - 桌面模块系统（26.3.7，与 iOS 同规则）
//
// App 内 Windows 桌面：桌面图标快捷方式 + 正在播放小部件 +
// 模块管理（内置模块可删除/恢复、用户模块增删改）。
// 状态一份 JSON 存 SharedPreferences，损坏/旧版本自动回默认；
// 设置窗永不允许隐藏（恢复入口防锁死）。

internal data class DesktopShortcut(
    val id: String = UUID.randomUUID().toString(),
    val kindName: String,
    val title: String,
    val relX: Float,
    val relY: Float,
    val isUserModule: Boolean = false,
    val note: String = "",
) {
    val kind: WinId? get() = WinId.entries.firstOrNull { it.name == kindName }
}

internal data class DesktopConfig(
    val shortcuts: List<DesktopShortcut> = defaultShortcuts(),
    val hiddenKinds: Set<String> = emptySet(),
    val showIcons: Boolean = true,
    val showWidget: Boolean = true,
    /** 窗口模糊强度（%）0~100，默认 25（用户定版） */
    val blurPercent: Float = 25f,
    val elegantMotion: Boolean = true,
) {
    companion object {
        fun defaultShortcuts(): List<DesktopShortcut> = listOf(
            DesktopShortcut(kindName = WinId.LIBRARY.name, title = "曲库",
                relX = 0.055f, relY = 0.10f),
            DesktopShortcut(kindName = WinId.WORKSHOP.name, title = "MC 工坊",
                relX = 0.055f, relY = 0.30f),
            DesktopShortcut(kindName = WinId.SOUND.name, title = "音色",
                relX = 0.055f, relY = 0.50f),
            DesktopShortcut(kindName = WinId.SETTINGS.name, title = "设置",
                relX = 0.055f, relY = 0.70f),
        )
    }
}

internal object DesktopStore {
    private const val PREFS = "midi_player"
    private const val KEY = "desktop_config_v1"
    private var appContext: Context? = null

    var config by mutableStateOf(DesktopConfig())
        private set

    fun init(context: Context) {
        if (appContext != null) return
        appContext = context.applicationContext
        config = load()
        if (corruptedOnLoad) {
            corruptedOnLoad = false
            // 原文已备份 .bak，这里把默认配置写回落盘
            update(DesktopConfig())
        }
    }

    private var corruptedOnLoad = false

    private fun load(): DesktopConfig {
        val raw = appContext?.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            ?.getString(KEY, null) ?: return DesktopConfig()
        return try {
            val root = JSONObject(raw)
            val arr = root.optJSONArray("shortcuts") ?: JSONArray()
            val shortcuts = mutableListOf<DesktopShortcut>()
            for (i in 0 until arr.length()) {
                val o = arr.optJSONObject(i) ?: continue
                val kindName = o.optString("kind")
                if (WinId.entries.none { it.name == kindName }) continue
                shortcuts.add(
                    DesktopShortcut(
                        id = o.optString("id").ifBlank {
                            UUID.randomUUID().toString()
                        },
                        kindName = kindName,
                        title = o.optString("title").take(24),
                        relX = o.optDouble("x", 0.055).toFloat()
                            .takeIf { it.isFinite() }?.coerceIn(0.03f, 0.97f)
                            ?: 0.055f,
                        relY = o.optDouble("y", 0.10).toFloat()
                            .takeIf { it.isFinite() }?.coerceIn(0.05f, 0.95f)
                            ?: 0.10f,
                        isUserModule = o.optBoolean("user", false),
                        note = o.optString("note").take(80),
                    ),
                )
            }
            val hiddenArr = root.optJSONArray("hidden") ?: JSONArray()
            val hidden = mutableSetOf<String>()
            for (i in 0 until hiddenArr.length()) {
                val name = hiddenArr.optString(i)
                if (name != WinId.SETTINGS.name &&
                    WinId.entries.any { it.name == name }
                ) {
                    hidden.add(name)
                }
            }
            DesktopConfig(
                shortcuts = shortcuts,
                hiddenKinds = hidden,
                showIcons = root.optBoolean("icons", true),
                showWidget = root.optBoolean("widget", true),
                blurPercent = root.optDouble("blur", 25.0).toFloat()
                    .takeIf { it.isFinite() }?.coerceIn(0f, 100f) ?: 25f,
                elegantMotion = root.optBoolean("motion", true),
            )
        } catch (_: Exception) {
            // 损坏先备份 .bak（不覆盖旧备份）再回默认，
            // init 随即把默认写回，不无声冲掉原文
            appContext?.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
                ?.let { CorruptDataBackup.backup(it, KEY, raw) }
            corruptedOnLoad = true
            DesktopConfig()
        }
    }

    private fun update(newConfig: DesktopConfig) {
        config = newConfig
        try {
            val root = JSONObject().apply {
                put("shortcuts", JSONArray().apply {
                    for (s in newConfig.shortcuts) {
                        put(JSONObject().apply {
                            put("id", s.id); put("kind", s.kindName)
                            put("title", s.title)
                            put("x", s.relX.toDouble())
                            put("y", s.relY.toDouble())
                            put("user", s.isUserModule); put("note", s.note)
                        })
                    }
                })
                put("hidden", JSONArray(newConfig.hiddenKinds.toList()))
                put("icons", newConfig.showIcons)
                put("widget", newConfig.showWidget)
                put("blur", newConfig.blurPercent.toDouble())
                put("motion", newConfig.elegantMotion)
            }
            appContext?.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
                ?.edit()?.putString(KEY, root.toString())?.apply()
        } catch (e: Exception) {
            // 落盘失败不静默吞：内存已更新，重启会回旧配置，
            // 至少留日志可查（apply 本身异步，失败无回调）
            android.util.Log.w("DesktopStore", "桌面配置落盘失败", e)
        }
    }

    fun isHidden(kind: WinId): Boolean = kind.name in config.hiddenKinds

    /** 删除内置模块 = 隐藏（可恢复）；设置拒绝隐藏防锁死。 */
    fun setHidden(kind: WinId, hidden: Boolean) {
        if (kind == WinId.SETTINGS) return
        val kinds = config.hiddenKinds.toMutableSet()
        if (hidden) kinds.add(kind.name) else kinds.remove(kind.name)
        update(config.copy(hiddenKinds = kinds))
    }

    fun addShortcut(kind: WinId, title: String, userModule: Boolean,
                    note: String = "") {
        val n = config.shortcuts.size
        update(config.copy(shortcuts = config.shortcuts + DesktopShortcut(
            kindName = kind.name,
            title = title.ifBlank { kind.title }.take(24),
            relX = 0.055f + (n % 3) * 0.09f,
            relY = 0.10f + ((n / 3) % 4) * 0.20f,
            isUserModule = userModule,
            note = note.take(80),
        )))
    }

    fun updateShortcut(shortcut: DesktopShortcut) {
        update(config.copy(shortcuts = config.shortcuts.map {
            if (it.id == shortcut.id) {
                shortcut.copy(
                    title = shortcut.title.take(24),
                    note = shortcut.note.take(80),
                    relX = shortcut.relX.coerceIn(0.03f, 0.97f),
                    relY = shortcut.relY.coerceIn(0.05f, 0.95f),
                )
            } else {
                it
            }
        }))
    }

    fun removeShortcut(id: String) {
        update(config.copy(
            shortcuts = config.shortcuts.filter { it.id != id }))
    }

    fun moveShortcut(id: String, relX: Float, relY: Float) {
        update(config.copy(shortcuts = config.shortcuts.map {
            if (it.id == id) {
                it.copy(relX = relX.coerceIn(0.03f, 0.97f),
                    relY = relY.coerceIn(0.05f, 0.95f))
            } else {
                it
            }
        }))
    }

    // 恢复默认桌面只重置图标/小部件/隐藏，保留模糊与动画偏好
    fun resetDesktop() = update(DesktopConfig(
        blurPercent = config.blurPercent,
        elegantMotion = config.elegantMotion,
    ))
    fun setShowIcons(v: Boolean) = update(config.copy(showIcons = v))
    fun setShowWidget(v: Boolean) = update(config.copy(showWidget = v))
    /** 窗口模糊语义：percent 0~100（默认 25），半径
     *  dp = percent*1.2 线性（25% = 定版 30dp，见
     *  AmbientBackdrop windowGlassBlur / Ui2Theme
     *  winBackdropBlur），与设置滑杆同一口径；
     *  NaN/Infinity 回退默认 25。 */
    fun setBlurPercent(v: Float, persist: Boolean = true) {
        val clamped = v.takeIf { it.isFinite() }
            ?.coerceIn(0f, 100f) ?: 25f
        if (persist) {
            update(config.copy(blurPercent = clamped))
        } else {
            // 滑杆拖动中只更新内存状态让窗口实时跟随，
            // 松手再落盘，避免每帧写 SharedPreferences。
            config = config.copy(blurPercent = clamped)
        }
    }
    fun setElegantMotion(v: Boolean) =
        update(config.copy(elegantMotion = v))
}
