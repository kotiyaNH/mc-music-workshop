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
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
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
                blurPercent = root.optDouble("blur", 12.0).toFloat()
                    .takeIf { it.isFinite() }?.coerceIn(0f, 30f) ?: 12f,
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
    /** 模糊强度语义：percent 0-30，半径 dp = percent*1.2
     *  线性（见 MainActivity winBackdropBlur），与设置
     *  滑杆同一口径；NaN/Infinity 回退默认 12。 */
    fun setBlurPercent(v: Float) = update(
        config.copy(
            blurPercent = v.takeIf { it.isFinite() }
                ?.coerceIn(0f, 30f) ?: 12f,
        ),
    )
    fun setElegantMotion(v: Boolean) =
        update(config.copy(elegantMotion = v))
}

// MARK: - 桌面层（图标 + 小部件，窗口之下）

@Composable
internal fun DesktopLayer(
    onOpenWindow: (WinId) -> Unit,
    // 最大化窗口盖住桌面时 true：小部件停进度订阅（G 性能）
    covered: Boolean = false,
) {
    val config = DesktopStore.config
    BoxWithConstraints(Modifier.fillMaxSize()) {
        val deskW = maxWidth
        val deskH = maxHeight
        // 莫奈光晕层（26.4.5）：丁香紫/雾蓝/蔷薇粉/薄荷绿/
        // 杏桃五团柔光 + 六颗小光点，错落铺满桌面。本层在
        // 桌面采样层内（见 WinBackdrop），窗口真模糊采到的
        // 就是这层彩色光晕，玻璃越透莫奈色越明显；旧版只有
        // 一团随 blur 变淡的白光，模糊里几乎无色可糊。
        // 静态绘制零动画开销，主题/配置变化时随采样层重录。
        val haloAlpha = if (Win.isDark) 0.20f else 0.34f
        val halos = listOf(
            // 颜色 to (中心 x 占比 to 中心 y 占比) to 直径占比
            Triple(Color(0xFFB7A6D9), 0.16f to 0.18f, 0.72f),
            Triple(Color(0xFF9DB8D9), 0.84f to 0.14f, 0.66f),
            Triple(Color(0xFFD9A6B8), 0.68f to 0.72f, 0.78f),
            Triple(Color(0xFFA6D9C0), 0.22f to 0.84f, 0.62f),
            Triple(Color(0xFFE8C9A6), 0.48f to 0.42f, 0.52f),
        )
        for ((color, center, diam) in halos) {
            val d = deskW * diam
            Box(
                Modifier.offset(
                    x = deskW * center.first - d / 2,
                    y = deskH * center.second - d / 2,
                ).size(d).background(
                    Brush.radialGradient(
                        colors = listOf(
                            color.copy(alpha = haloAlpha),
                            color.copy(alpha = haloAlpha * 0.45f),
                            Color.Transparent,
                        ),
                    ),
                ),
            )
        }
        // 小光点细节：确定性位置/大小，不随机不闪烁
        val dots = listOf(
            Triple(Color(0xFFC9B8E8), 0.36f to 0.24f, 0.10f),
            Triple(Color(0xFFA8C8E8), 0.58f to 0.62f, 0.08f),
            Triple(Color(0xFFE8B8C9), 0.90f to 0.46f, 0.09f),
            Triple(Color(0xFFB8E8D0), 0.08f to 0.58f, 0.07f),
            Triple(Color(0xFFF0D9B8), 0.44f to 0.90f, 0.08f),
            Triple(Color(0xFFD9C9F0), 0.76f to 0.90f, 0.06f),
        )
        for ((color, center, diam) in dots) {
            val d = deskW * diam
            Box(
                Modifier.offset(
                    x = deskW * center.first - d / 2,
                    y = deskH * center.second - d / 2,
                ).size(d).background(
                    Brush.radialGradient(
                        colors = listOf(
                            color.copy(alpha = haloAlpha * 1.4f),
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
                // key(id)：增删/重排图标时选中/拖动态不按
                // 位置串到别的图标
                key(shortcut.id) {
                    DesktopIcon(
                        shortcut = shortcut,
                        deskWidthDp = deskW.value,
                        deskHeightDp = deskH.value,
                        onOpen = { onOpenWindow(kind) },
                        modifier = Modifier.offset(
                            x = maxOf(
                                0.dp, deskW * shortcut.relX - 38.dp,
                            ),
                            y = maxOf(
                                0.dp, deskH * shortcut.relY - 38.dp,
                            ),
                        ),
                    )
                }
            }
        }
        // 最大化窗口盖住桌面时不画小部件（旧版透过毛玻璃
        // 压在窗口上）；窄桌面收窄不压窗口标题栏
        if (config.showWidget && !covered) {
            CompositionLocalProvider(LocalWinVisible provides true) {
                NowPlayingWidget(
                    onOpenTransport = { onOpenWindow(WinId.TRANSPORT) },
                    modifier = Modifier.align(Alignment.TopEnd)
                        .padding(top = 14.dp, end = 14.dp)
                        .width(
                            minOf(320.dp, maxOf(200.dp, deskW * 0.34f)),
                        ),
                )
            }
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
    // pointerInput 以 id 为键不重启，闭包里的 shortcut 会过期：
    // 第二次拖动若用旧 relX 落位会跳回第一次拖动前的位置
    val currentShortcut by rememberUpdatedState(shortcut)
    // onOpen 同理：手势闭包不重启，改模块后双击不打开旧窗口
    val currentOnOpen by rememberUpdatedState(onOpen)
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
            iconPressed -> WIN_PRESS_SCALE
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
                        onDoubleTap = { currentOnOpen() },
                        onLongPress = { menuOpen = true },
                    )
                }
                .pointerInput(shortcut.id, deskWidthDp, deskHeightDp) {
                    detectDragGestures(
                        onDragEnd = {
                            // 松手落位并记忆（占比坐标，store 钳制）
                            DesktopStore.moveShortcut(
                                currentShortcut.id,
                                currentShortcut.relX +
                                    dragX / density.density /
                                    maxOf(1f, deskWidthDp),
                                currentShortcut.relY +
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
                    .clip(WinRadius.Inner)
                    .background(
                        if (selected) Win.SelectedSoft else Win.CardFill,
                    )
                    .border(
                        1.dp,
                        if (selected) Win.ButtonBorder else Win.GlassHighlight,
                        WinRadius.Inner,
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
            // 标签胶囊底：桌面光晕/图标上文字保对比，
            // 不再裸字压在彩色光晕上
            Text(
                shortcut.title,
                fontSize = 11.sp,
                fontWeight = FontWeight.Medium,
                color = Win.TextMain,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier
                    .clip(WinRadius.Capsule)
                    .background(Win.BarGlass)
                    .padding(horizontal = 7.dp, vertical = 1.dp),
            )
        }
        DropdownMenu(expanded = menuOpen, onDismissRequest = {
            menuOpen = false
        }) {
            DropdownMenuItem(
                text = { Text("打开") },
                onClick = { menuOpen = false; currentOnOpen() },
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
    // 状态订阅只留低频字段（曲名/播放态/时长）；进度下沉到
    // 时间文字与进度条两个叶子，不再整卡逐 tick 重组
    val state by PlayerEngine.state.collectAsState()
    Column(
        modifier
            .shadow(16.dp, WinRadius.Card)
            .clip(WinRadius.Card)
            // 小部件浮在桌面上无真模糊采样：BarGlass 88%
            // 保可读（WindowGlass 随模糊变透且此处无模糊层）
            .background(Win.BarGlass)
            .border(1.dp, Win.GlassHighlight, WinRadius.Card)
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
            WidgetTimeText(duration = state.duration)
        }
        Text(
            state.currentSong?.title ?: "未打开曲目",
            fontSize = 14.sp,
            fontWeight = FontWeight.SemiBold,
            color = Win.TextMain,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
        )
        WidgetProgressBar(duration = state.duration)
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

/** 小部件时间文字（叶子订阅进度；桌面被盖住时停订阅）。 */
@Composable
private fun WidgetTimeText(duration: Double) {
    val position by rememberPositionState()
    Text(
        "${formatTime(position)} / ${formatTime(duration)}",
        fontSize = 10.sp,
        fontFamily = FontFamily.Monospace,
        color = Win.TextDisabled,
    )
}

/** 小部件进度条（叶子订阅进度；桌面被盖住时停订阅）。 */
@Composable
private fun WidgetProgressBar(duration: Double) {
    val position by rememberPositionState()
    LinearProgressIndicator(
        progress = {
            if (duration > 0) {
                (position / duration).toFloat().coerceIn(0f, 1f)
            } else {
                0f
            }
        },
        modifier = Modifier.fillMaxWidth().height(4.dp)
            .clip(WinRadius.Capsule),
        color = Win.Accent,
        trackColor = Win.GlassFill,
    )
}
