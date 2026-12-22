package ci.kz.kotiya.midiplayer

import android.content.Context
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.spring
import androidx.compose.foundation.background
import androidx.compose.foundation.hoverable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsHoveredAsState
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectDragGestures
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Slider
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import org.json.JSONArray
import org.json.JSONObject
import java.util.UUID
import kotlin.math.roundToInt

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
    /** 背景模糊强度（%），默认 12（用户定） */
    val blurPercent: Float = 12f,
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
    }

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
                blurPercent = root.optDouble("blur", 12.0).toFloat()
                    .takeIf { it.isFinite() }?.coerceIn(0f, 30f) ?: 12f,
                elegantMotion = root.optBoolean("motion", true),
            )
        } catch (_: Exception) {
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
        } catch (_: Exception) {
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

    fun resetDesktop() = update(DesktopConfig())
    fun setShowIcons(v: Boolean) = update(config.copy(showIcons = v))
    fun setShowWidget(v: Boolean) = update(config.copy(showWidget = v))
    fun setBlurPercent(v: Float) =
        update(config.copy(blurPercent = v.coerceIn(0f, 30f)))
    fun setElegantMotion(v: Boolean) =
        update(config.copy(elegantMotion = v))
}

// MARK: - 桌面层（图标 + 小部件，窗口之下）

@Composable
internal fun DesktopLayer(onOpenWindow: (WinId) -> Unit) {
    val config = DesktopStore.config
    BoxWithConstraints(Modifier.fillMaxSize()) {
        val deskW = maxWidth
        val deskH = maxHeight
        // 背景 12% 模糊：环境光之上叠毛玻璃感渐变层，
        // 强度由设置控制（0 = 关闭）。Compose 无系统级背景
        // 模糊（需 RenderEffect 且只模糊自身），用半透明
        // 玻璃层 + 光晕模拟，与 iOS 观感对齐。
        if (config.blurPercent > 0f) {
            val alpha = (config.blurPercent / 100f * 0.55f)
                .coerceIn(0f, 0.3f)
            Box(
                Modifier.fillMaxSize().background(
                    Brush.radialGradient(
                        colors = listOf(
                            Color.White.copy(alpha = alpha),
                            Color.Transparent,
                        ),
                    ),
                ),
            )
        }
        if (config.showIcons) {
            for (shortcut in config.shortcuts) {
                val kind = shortcut.kind ?: continue
                if (DesktopStore.isHidden(kind)) continue
                DesktopIcon(
                    shortcut = shortcut,
                    deskWidthDp = deskW.value,
                    deskHeightDp = deskH.value,
                    onOpen = { onOpenWindow(kind) },
                    modifier = Modifier.offset(
                        x = maxOf(0.dp, deskW * shortcut.relX - 38.dp),
                        y = maxOf(0.dp, deskH * shortcut.relY - 38.dp),
                    ),
                )
            }
        }
        if (config.showWidget) {
            NowPlayingWidget(
                onOpenTransport = { onOpenWindow(WinId.TRANSPORT) },
                modifier = Modifier.align(Alignment.TopEnd)
                    .padding(top = 14.dp, end = 14.dp)
                    .width(minOf(320.dp, maxOf(230.dp, deskW * 0.34f))),
            )
        }
    }
}

@Composable
private fun DesktopIcon(
    shortcut: DesktopShortcut,
    deskWidthDp: Float,
    deskHeightDp: Float,
    onOpen: () -> Unit,
    modifier: Modifier = Modifier,
) {
    var selected by remember(shortcut.id) { mutableStateOf(false) }
    var menuOpen by remember(shortcut.id) { mutableStateOf(false) }
    var dragX by remember(shortcut.id) { mutableStateOf(0f) }
    var dragY by remember(shortcut.id) { mutableStateOf(0f) }
    val density = LocalDensity.current
    // 图标悬停/按压动画（26.3.8）：hover 微放大、按压缩小回弹
    val iconInteraction = remember(shortcut.id) {
        MutableInteractionSource()
    }
    val iconHovered by iconInteraction.collectIsHoveredAsState()
    val iconPressed by iconInteraction.collectIsPressedAsState()
    val iconScale by animateFloatAsState(
        when {
            iconPressed -> 0.92f
            iconHovered -> 1.07f
            else -> 1f
        },
        spring(dampingRatio = 0.6f, stiffness = 500f),
        label = "desktopIconScale",
    )
    Box(modifier) {
        Column(
            Modifier.width(76.dp)
                .offset { IntOffset(dragX.roundToInt(), dragY.roundToInt()) }
                .pointerInput(shortcut.id) {
                    detectTapGestures(
                        onTap = { selected = !selected },
                        onDoubleTap = { onOpen() },
                        onLongPress = { menuOpen = true },
                    )
                }
                .pointerInput(shortcut.id, deskWidthDp, deskHeightDp) {
                    detectDragGestures(
                        onDragEnd = {
                            // 松手落位并记忆（占比坐标，store 钳制）
                            DesktopStore.moveShortcut(
                                shortcut.id,
                                shortcut.relX +
                                    dragX / density.density /
                                    maxOf(1f, deskWidthDp),
                                shortcut.relY +
                                    dragY / density.density /
                                    maxOf(1f, deskHeightDp),
                            )
                            dragX = 0f; dragY = 0f
                        },
                        onDragCancel = { dragX = 0f; dragY = 0f },
                    ) { change, amount ->
                        change.consume()
                        dragX += amount.x
                        dragY += amount.y
                    }
                },
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            Box(
                Modifier.size(52.dp)
                    .hoverable(iconInteraction)
                    .graphicsLayer {
                        scaleX = iconScale
                        scaleY = iconScale
                    }
                    .clip(RoundedCornerShape(15.dp))
                    .background(Win.CardFill)
                    .border(
                        1.dp,
                        if (selected) Win.ButtonBorder else Win.GlassHighlight,
                        RoundedCornerShape(15.dp),
                    ),
                contentAlignment = Alignment.Center,
            ) {
                WinVectorIcon(
                    kind = winIcon(shortcut.kind ?: WinId.LIBRARY),
                    tint = Win.TextMain,
                    modifier = Modifier.size(24.dp),
                )
            }
            Spacer(Modifier.height(5.dp))
            Text(
                shortcut.title,
                fontSize = 11.sp,
                fontWeight = FontWeight.Medium,
                color = Win.TextMain,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
        DropdownMenu(expanded = menuOpen, onDismissRequest = {
            menuOpen = false
        }) {
            DropdownMenuItem(
                text = { Text("打开") },
                onClick = { menuOpen = false; onOpen() },
            )
            DropdownMenuItem(
                text = { Text("删除快捷方式") },
                onClick = {
                    menuOpen = false
                    DesktopStore.removeShortcut(shortcut.id)
                },
            )
        }
    }
}

/** 正在播放小部件：曲名/进度/播放暂停，空状态禁用播放键。 */
@Composable
private fun NowPlayingWidget(
    onOpenTransport: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val state by PlayerEngine.state.collectAsState()
    val position by PlayerEngine.positionFlow.collectAsState()
    Column(
        modifier
            .shadow(12.dp, RoundedCornerShape(20.dp))
            .clip(RoundedCornerShape(20.dp))
            .background(Win.WindowGlass)
            .border(1.dp, Win.GlassHighlight, RoundedCornerShape(20.dp))
            .padding(13.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Box(
                Modifier.size(6.dp).background(
                    if (state.isPlaying) Win.Green else Win.TextDisabled,
                    CircleShape,
                ),
            )
            Spacer(Modifier.width(6.dp))
            Text(
                "正在播放",
                fontSize = 10.sp,
                fontWeight = FontWeight.Bold,
                color = Win.TextDisabled,
                letterSpacing = 2.sp,
            )
            Spacer(Modifier.weight(1f))
            Text(
                "${formatTime(position)} / ${formatTime(state.duration)}",
                fontSize = 10.sp,
                fontFamily = FontFamily.Monospace,
                color = Win.TextDisabled,
            )
        }
        Text(
            state.currentSong?.title ?: "未打开曲目",
            fontSize = 14.sp,
            fontWeight = FontWeight.SemiBold,
            color = Win.TextMain,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
        )
        LinearProgressIndicator(
            progress = {
                if (state.duration > 0) {
                    (position / state.duration).toFloat()
                        .coerceIn(0f, 1f)
                } else {
                    0f
                }
            },
            modifier = Modifier.fillMaxWidth().height(4.dp)
                .clip(RoundedCornerShape(50)),
            color = Win.Accent,
            trackColor = Win.GlassFill,
        )
        Row(verticalAlignment = Alignment.CenterVertically) {
            Box(
                Modifier.size(38.dp).clip(CircleShape)
                    .background(
                        if (state.currentSong == null) {
                            Win.Accent.copy(alpha = 0.4f)
                        } else {
                            Win.Accent
                        },
                    )
                    .clickable(enabled = state.currentSong != null) {
                        PlayerEngine.togglePlay()
                    },
                contentAlignment = Alignment.Center,
            ) {
                WinVectorIcon(
                    kind = if (state.isPlaying) {
                        WinIconKind.PAUSE
                    } else {
                        WinIconKind.PLAY
                    },
                    tint = Win.OnAccent,
                    modifier = Modifier.size(18.dp),
                )
            }
            Spacer(Modifier.width(10.dp))
            Text(
                "打开走带",
                fontSize = 12.sp,
                color = Win.TextDim,
                modifier = Modifier.clickable { onOpenTransport() }
                    .padding(vertical = 6.dp),
            )
        }
    }
}
