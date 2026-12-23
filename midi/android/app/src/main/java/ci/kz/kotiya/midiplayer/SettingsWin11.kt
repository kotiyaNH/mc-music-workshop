package ci.kz.kotiya.midiplayer

import android.content.Context
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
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
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Slider
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import ci.kz.kotiya.midiplayer.workshop.CommandStyle
import java.io.File

// MARK: - 设置（26.3.7 Windows 11 样式，与 iOS 同分类）
//
// 左分类导航 + 右详情卡片；宽屏双栏、窄屏单栏下钻。
// 分类细化：外观/播放/音色/窗口与模块/文件与存储/工坊/关于。

internal enum class SettingsCategory(val title: String, val icon: WinIconKind) {
    APPEARANCE("外观", WinIconKind.START),
    PLAYBACK("播放", WinIconKind.PLAY),
    SOUND("音色", WinIconKind.SOUND),
    MODULES("窗口与模块", WinIconKind.TRACKS),
    FILES("文件与存储", WinIconKind.LIBRARY),
    WORKSHOP("工坊", WinIconKind.WORKSHOP),
    ABOUT("关于", WinIconKind.INFO),
}

@Composable
internal fun Win11SettingsPanel(
    state: PlayerState,
    themeMode: ThemeMode,
    onThemeModeChange: (ThemeMode) -> Unit,
    followPlayhead: Boolean,
    fullscreen: Boolean,
    onToggleFollow: () -> Unit,
    onToggleFullscreen: () -> Unit,
    onResetLayout: () -> Unit,
    songs: List<Song>,
    library: LibraryStore,
    soundFonts: List<SoundFontEntry>,
    onOpenWindow: (WinId) -> Unit,
    onCloseWindow: (WinId) -> Unit,
    syncStatus: String = "",
    onExportSync: () -> Unit = {},
    onImportSync: () -> Unit = {},
) {
    var selected by remember {
        mutableStateOf<SettingsCategory?>(SettingsCategory.APPEARANCE)
    }
    val context = LocalContext.current
    LaunchedEffect(Unit) { AppLog.install(context) }
    BoxWithConstraints(Modifier.fillMaxSize()) {
        val wide = maxWidth >= 560.dp
        if (wide) {
            Row(Modifier.fillMaxSize()) {
                CategoryList(selected) { selected = it }
                Box(
                    Modifier.width(1.dp).fillMaxHeight()
                        .background(Win.Border),
                )
                SettingsDetail(
                    selected ?: SettingsCategory.APPEARANCE,
                    state, themeMode, onThemeModeChange, followPlayhead,
                    fullscreen, onToggleFollow, onToggleFullscreen,
                    onResetLayout, songs, library, soundFonts,
                    onOpenWindow, onCloseWindow,
                    Modifier.weight(1f),
                    syncStatus, onExportSync, onImportSync,
                )
            }
        } else if (selected != null) {
            Column(Modifier.fillMaxSize()) {
                Row(
                    Modifier.fillMaxWidth()
                        .padding(horizontal = 12.dp, vertical = 10.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(
                        "‹",
                        fontSize = 20.sp,
                        fontWeight = FontWeight.Bold,
                        color = Win.TextMain,
                        modifier = Modifier.size(34.dp)
                            .clip(CircleShape).background(Win.GlassFill)
                            .clickable { selected = null }
                            .padding(start = 12.dp, top = 2.dp),
                    )
                    Spacer(Modifier.width(8.dp))
                    Text(
                        selected!!.title,
                        fontSize = 17.sp,
                        fontWeight = FontWeight.Bold,
                        color = Win.TextMain,
                    )
                }
                SettingsDetail(
                    selected!!,
                    state, themeMode, onThemeModeChange, followPlayhead,
                    fullscreen, onToggleFollow, onToggleFullscreen,
                    onResetLayout, songs, library, soundFonts,
                    onOpenWindow, onCloseWindow,
                    Modifier.weight(1f),
                    syncStatus, onExportSync, onImportSync,
                )
            }
        } else {
            CategoryList(selected, fillWidth = true) { selected = it }
        }
    }
}

@Composable
private fun CategoryList(
    selected: SettingsCategory?,
    fillWidth: Boolean = false,
    onSelect: (SettingsCategory) -> Unit,
) {
    Column(
        (if (fillWidth) Modifier.fillMaxWidth() else Modifier.width(188.dp))
            .fillMaxHeight()
            .verticalScroll(rememberScrollState())
            .padding(horizontal = 8.dp, vertical = 14.dp),
        verticalArrangement = Arrangement.spacedBy(3.dp),
    ) {
        Text(
            "设置",
            fontSize = 22.sp,
            fontWeight = FontWeight.Bold,
            color = Win.TextMain,
            modifier = Modifier.padding(horizontal = 10.dp, vertical = 6.dp),
        )
        for (cat in SettingsCategory.entries) {
            val isSelected = selected == cat
            val catInteraction = remember(cat) {
                MutableInteractionSource()
            }
            val catPressed by catInteraction.collectIsPressedAsState()
            val catScale by animateFloatAsState(
                if (catPressed) WIN_PRESS_SCALE else 1f,
                spring(dampingRatio = 0.6f, stiffness = 600f),
                label = "catScale",
            )
            Row(
                Modifier.fillMaxWidth().height(42.dp)
                    .graphicsLayer {
                        scaleX = catScale
                        scaleY = catScale
                    }
                    .clip(WinRadius.Inner)
                    .background(
                        if (isSelected) {
                            Win.SelectedSoft
                        } else {
                            Color.Transparent
                        },
                    )
                    .clickable(
                        interactionSource = catInteraction,
                        indication = null,
                    ) { onSelect(cat) }
                    .padding(horizontal = 10.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                WinVectorIcon(cat.icon, Win.TextDim, Modifier.size(17.dp))
                Spacer(Modifier.width(9.dp))
                Text(
                    cat.title,
                    fontSize = 13.sp,
                    fontWeight = if (isSelected) {
                        FontWeight.SemiBold
                    } else {
                        FontWeight.Normal
                    },
                    color = Win.TextMain,
                    maxLines = 1,
                )
                Spacer(Modifier.weight(1f))
                if (isSelected) {
                    // 选中点改灰阶（绿只留状态点）
                    Box(
                        Modifier.size(6.dp)
                            .background(Win.TextMain, CircleShape),
                    )
                }
            }
        }
    }
}

@Composable
private fun SettingsDetail(
    category: SettingsCategory,
    state: PlayerState,
    themeMode: ThemeMode,
    onThemeModeChange: (ThemeMode) -> Unit,
    followPlayhead: Boolean,
    fullscreen: Boolean,
    onToggleFollow: () -> Unit,
    onToggleFullscreen: () -> Unit,
    onResetLayout: () -> Unit,
    songs: List<Song>,
    library: LibraryStore,
    soundFonts: List<SoundFontEntry>,
    onOpenWindow: (WinId) -> Unit,
    onCloseWindow: (WinId) -> Unit,
    modifier: Modifier = Modifier,
    syncStatus: String = "",
    onExportSync: () -> Unit = {},
    onImportSync: () -> Unit = {},
) {
    // 分类切换淡入（26.4.0）：key(category) 同时重置滚动位，
    // 内容淡入+微上移，不再硬切；关优雅动画时直接显示
    key(category) {
    val fade = remember {
        Animatable(
            if (DesktopStore.config.elegantMotion) 0f else 1f,
        )
    }
    LaunchedEffect(Unit) {
        if (fade.value < 1f) fade.animateTo(1f, tween(220))
    }
    Column(
        modifier.fillMaxHeight()
            .graphicsLayer {
                alpha = fade.value
                translationY = (1f - fade.value) * 14f
            }
            .verticalScroll(rememberScrollState())
            .padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(14.dp),
    ) {
        when (category) {
            SettingsCategory.APPEARANCE -> AppearanceSettings(
                themeMode, onThemeModeChange, followPlayhead, fullscreen,
                onToggleFollow, onToggleFullscreen, onResetLayout,
            )
            SettingsCategory.PLAYBACK -> PlaybackSettings(state)
            SettingsCategory.SOUND -> SoundSettings(
                state, soundFonts, onOpenWindow,
            )
            SettingsCategory.MODULES -> ModuleSettings(onCloseWindow)
            SettingsCategory.FILES -> FileSettings(
                state, songs, library, soundFonts,
                syncStatus, onExportSync, onImportSync,
            )
            SettingsCategory.WORKSHOP -> WorkshopSettings(onOpenWindow)
            SettingsCategory.ABOUT -> AboutSettings(songs)
        }
    }
    }
}

@Composable
private fun SettingsCard(
    number: String,
    title: String,
    content: @Composable () -> Unit,
) {
    Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
        ModuleHeader(number, title)
        Column(
            Modifier.fillMaxWidth()
                .clip(WinRadius.Card)
                .background(Win.CardFill)
                .border(
                    1.dp,
                    Brush.verticalGradient(
                        listOf(Win.GlassHighlight, Color.Transparent),
                    ),
                    WinRadius.Card,
                )
                .padding(14.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            content()
        }
    }
}

@Composable
private fun ToggleRow(
    title: String,
    subtitle: String,
    checked: Boolean,
    onToggle: (Boolean) -> Unit,
) {
    Row(verticalAlignment = Alignment.CenterVertically) {
        Column(Modifier.weight(1f)) {
            Text(title, fontSize = 13.sp, fontWeight = FontWeight.Medium,
                color = Win.TextMain)
            Text(subtitle, fontSize = 11.sp, color = Win.TextDisabled)
        }
        Switch(checked = checked, onCheckedChange = onToggle)
    }
}

@Composable
private fun AppearanceSettings(
    themeMode: ThemeMode,
    onThemeModeChange: (ThemeMode) -> Unit,
    followPlayhead: Boolean,
    fullscreen: Boolean,
    onToggleFollow: () -> Unit,
    onToggleFullscreen: () -> Unit,
    onResetLayout: () -> Unit,
) {
    val config = DesktopStore.config
    var resetConfirm by remember { mutableStateOf<String?>(null) }
    SettingsCard("01", "主题") {
        val modes = listOf(
            ThemeMode.SYSTEM to "跟随系统",
            ThemeMode.LIGHT to "浅色",
            ThemeMode.DARK to "深色",
        )
        WinCapsuleTabs(
            labels = modes.map { it.second },
            selectedIndex = modes.indexOfFirst { it.first == themeMode }
                .coerceAtLeast(0),
            modifier = Modifier.fillMaxWidth(),
        ) { onThemeModeChange(modes[it].first) }
        ToggleRow("全屏", "隐藏系统栏", fullscreen) { onToggleFullscreen() }
        ToggleRow("跟随播放头", "工程区自动翻页跟上播放位置",
            followPlayhead) { onToggleFollow() }
    }
    SettingsCard("02", "桌面") {
        ToggleRow("桌面图标快捷方式", "双击打开窗口，长按删除，拖动记忆位置",
            config.showIcons) { DesktopStore.setShowIcons(it) }
        ToggleRow("正在播放小部件", "桌面右上显示曲名、进度与播放控制",
            config.showWidget) { DesktopStore.setShowWidget(it) }
        Column {
            // 本地滑杆值须在 Row 显示百分比之前声明
            var blurLocal by remember(config.blurPercent) {
                mutableFloatStateOf(config.blurPercent)
            }
            LaunchedEffect(blurLocal) {
                kotlinx.coroutines.delay(180)
                if (blurLocal != DesktopStore.config.blurPercent) {
                    DesktopStore.setBlurPercent(blurLocal)
                }
            }
            Row {
                Text("背景模糊", fontSize = 13.sp,
                    fontWeight = FontWeight.Medium, color = Win.TextMain)
                Spacer(Modifier.weight(1f))
                Text(
                    "${blurLocal.toInt()}%",
                    fontSize = 12.sp,
                    fontFamily = FontFamily.Monospace,
                    color = Win.TextDim,
                )
            }
            // 滑杆防抖（26.4.0）：拖动只改本地值，停 180ms
            // 才落 config/偏好；旧版每步写盘+触发桌面重录+
            // 全部窗口模糊重录，拖滑杆本身就卡
            Slider(
                value = blurLocal,
                onValueChange = { blurLocal = it },
                valueRange = 0f..30f,
                steps = 29,
            )
            Text("桌面与开始菜单玻璃模糊强度，默认 12%，越大玻璃越透",
                fontSize = 11.sp, color = Win.TextDisabled)
        }
        ToggleRow("优雅动画", "窗口开/关/最小化/最大化平滑过渡",
            config.elegantMotion) { DesktopStore.setElegantMotion(it) }
    }
    SettingsCard("03", "布局") {
        TextButton(onClick = { resetConfirm = "layout" }) {
            Text("重置窗口布局")
        }
        TextButton(onClick = { resetConfirm = "desktop" }) {
            Text("恢复默认桌面（图标/小部件/模块）")
        }
        TextButton(onClick = { resetConfirm = "defaults" }) {
            Text("恢复默认设置（布局+主题+倍速）")
        }
    }
    resetConfirm?.let { which ->
        AlertDialog(
            onDismissRequest = { resetConfirm = null },
            title = { Text("确认重置？") },
            text = {
                Text(
                    when (which) {
                        "layout" -> "窗口位置/大小恢复默认平铺，" +
                            "曲库与播放设置不受影响。"
                        "desktop" -> "桌面图标、小部件与模块隐藏状态" +
                            "恢复默认，用户模块快捷方式会被清掉。"
                        else -> "布局、主题与倍速恢复默认，" +
                            "曲库/音色/收藏不受影响。"
                    },
                )
            },
            confirmButton = {
                TextButton(onClick = {
                    when (which) {
                        "layout" -> onResetLayout()
                        "desktop" -> DesktopStore.resetDesktop()
                        else -> {
                            onResetLayout()
                            onThemeModeChange(ThemeMode.SYSTEM)
                            PlayerEngine.setSpeed(1.0f)
                        }
                    }
                    resetConfirm = null
                }) { Text("重置", color = Win.Danger) }
            },
            dismissButton = {
                TextButton(onClick = { resetConfirm = null }) {
                    Text("取消")
                }
            },
        )
    }
}

@Composable
private fun PlaybackSettings(state: PlayerState) {
    SettingsCard("01", "播放顺序与倍速") {
        val modes = listOf(
            RepeatMode.LIST to "列表循环",
            RepeatMode.ONE to "单曲循环",
            RepeatMode.SHUFFLE to "随机播放",
        )
        WinCapsuleTabs(
            labels = modes.map { it.second },
            selectedIndex = modes.indexOfFirst { it.first == state.repeatMode }
                .coerceAtLeast(0),
            modifier = Modifier.fillMaxWidth(),
        ) { PlayerEngine.setRepeatMode(modes[it].first) }
        WinCapsuleTabs(
            labels = PlayerEngine.speeds.map {
                String.format(java.util.Locale.US, "%.2g×", it)
            },
            selectedIndex = PlayerEngine.speeds.indexOf(state.rate)
                .coerceAtLeast(0),
            modifier = Modifier.fillMaxWidth(),
        ) { PlayerEngine.setSpeed(PlayerEngine.speeds[it]) }
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text("移调 ${if (state.transpose > 0) "+" else ""}" +
                "${state.transpose} 半音（鼓不移）",
                fontSize = 13.sp, color = Win.TextMain,
                modifier = Modifier.weight(1f))
            TextButton(
                onClick = {
                    PlayerEngine.setTranspose(state.transpose - 1)
                },
                enabled = state.transpose > -12,
            ) { Text("−") }
            TextButton(
                onClick = {
                    PlayerEngine.setTranspose(state.transpose + 1)
                },
                enabled = state.transpose < 12,
            ) { Text("+") }
        }
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text("主音量", fontSize = 13.sp, color = Win.TextMain)
            Slider(
                value = state.masterVolume,
                onValueChange = { PlayerEngine.setMasterVolume(it) },
                valueRange = PlayerEngine.MIN_VOLUME..1f,
                modifier = Modifier.weight(1f).padding(horizontal = 10.dp),
            )
            Text("${(state.masterVolume * 100).toInt()}%",
                fontSize = 11.sp, fontFamily = FontFamily.Monospace,
                color = Win.TextDim)
        }
    }
    SettingsCard("02", "后台与定时") {
        ToggleRow("练习提速", "AB 循环每跳一圈倍速 +0.05×，上限 1.5×",
            state.practiceSpeedUp) {
            PlayerEngine.setPracticeSpeedUp(it)
        }
        val options = listOf<Int?>(null, 15, 30, 45, 60)
        WinCapsuleTabs(
            labels = options.map { if (it == null) "关闭" else "${it}分" },
            selectedIndex = options.indexOf(state.sleepMinutes)
                .coerceAtLeast(0),
            modifier = Modifier.fillMaxWidth(),
        ) { PlayerEngine.setSleepTimer(options[it]) }
        Text("睡眠定时（分钟）；后台播放与通知栏控制可用，切到后台不中断。",
            fontSize = 11.sp, color = Win.TextDisabled)
    }
}

@Composable
private fun SoundSettings(
    state: PlayerState,
    soundFonts: List<SoundFontEntry>,
    onOpenWindow: (WinId) -> Unit,
) {
    var deleteFontTarget by remember {
        mutableStateOf<SoundFontEntry?>(null)
    }
    SettingsCard("01", "默认音色库") {
        if (soundFonts.isEmpty()) {
            Text("音色库加载中…", fontSize = 12.sp, color = Win.TextDisabled)
        }
        for (entry in soundFonts) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f)) {
                    Text(entry.shortName, fontSize = 13.sp,
                        fontWeight = FontWeight.Medium, color = Win.TextMain,
                        maxLines = 1, overflow = TextOverflow.Ellipsis)
                    Text(
                        if (entry.isDownloadable && !entry.isDownloaded) {
                            "未下载 · ${entry.sizeLabel}"
                        } else {
                            entry.sizeLabel
                        },
                        fontSize = 11.sp, color = Win.TextDisabled,
                    )
                }
                if (state.soundFontId == entry.id) {
                    Text(
                        "默认",
                        fontSize = 11.sp,
                        fontWeight = FontWeight.Bold,
                        color = Win.OnAccent,
                        modifier = Modifier.clip(WinRadius.Capsule)
                            .background(Win.Accent)
                            .padding(horizontal = 9.dp, vertical = 3.dp),
                    )
                }
                if (entry.isDownloaded) {
                    TextButton(onClick = { deleteFontTarget = entry }) {
                        Text("删下载", color = Win.Danger)
                    }
                }
            }
        }
        TextButton(onClick = { onOpenWindow(WinId.SOUND) }) {
            Text("打开音色窗口（下载/导入/每轨音色）")
        }
        Text("基础包只带 TimGM6mb；大库按需下载、SHA-256 校验、本地缓存离线可用。",
            fontSize = 11.sp, color = Win.TextDisabled)
    }
    deleteFontTarget?.let { entry ->
        AlertDialog(
            onDismissRequest = { deleteFontTarget = null },
            title = { Text("删除已下载音色库？") },
            text = {
                Text(
                    "将删除「${entry.shortName}」的下载文件，之后要用" +
                        "需重新下载。" +
                        if (state.soundFontId == entry.id) {
                            "它正是当前音色库，会先切回随包 TimGM6mb，" +
                                "指定过它的音轨改回跟随全局。"
                        } else {
                            "指定过它的音轨会改回跟随全局。"
                        },
                )
            },
            confirmButton = {
                TextButton(onClick = {
                    // 走 PlayerEngine 统一删除：全局回退 TimGM6mb、
                    // 每轨引用剥除、句柄释放后再删文件
                    PlayerEngine.deleteSoundFont(entry)
                    deleteFontTarget = null
                }) { Text("删除", color = Win.Danger) }
            },
            dismissButton = {
                TextButton(onClick = { deleteFontTarget = null }) {
                    Text("取消")
                }
            },
        )
    }
}

@Composable
private fun ModuleSettings(onCloseWindow: (WinId) -> Unit) {
    val config = DesktopStore.config
    var newTitle by remember { mutableStateOf("") }
    var newNote by remember { mutableStateOf("") }
    var newKind by remember { mutableStateOf(WinId.LIBRARY) }
    var kindMenu by remember { mutableStateOf(false) }
    var editing by remember { mutableStateOf<DesktopShortcut?>(null) }

    SettingsCard("01", "内置模块") {
        Text("删除 = 从桌面、开始菜单与视图菜单隐藏，可随时恢复；设置不可删除，防锁死。",
            fontSize = 11.sp, color = Win.TextDisabled)
        for (kind in WinId.entries) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                WinVectorIcon(winIcon(kind), Win.TextDim,
                    Modifier.size(18.dp))
                Spacer(Modifier.width(9.dp))
                Text(kind.title, fontSize = 13.sp,
                    fontWeight = FontWeight.Medium, color = Win.TextMain)
                if (DesktopStore.isHidden(kind)) {
                    Spacer(Modifier.width(6.dp))
                    Text("已删除", fontSize = 11.sp,
                        color = Win.TextDisabled)
                }
                Spacer(Modifier.weight(1f))
                if (kind != WinId.SETTINGS) {
                    TextButton(onClick = {
                        val hide = !DesktopStore.isHidden(kind)
                        DesktopStore.setHidden(kind, hide)
                        if (hide) onCloseWindow(kind)
                    }) {
                        Text(
                            if (DesktopStore.isHidden(kind)) "恢复" else "删除",
                            color = if (DesktopStore.isHidden(kind)) {
                                Win.TextMain
                            } else {
                                Win.Danger
                            },
                        )
                    }
                }
            }
        }
    }
    SettingsCard("02", "桌面快捷方式与用户模块") {
        if (config.shortcuts.isEmpty()) {
            Text("桌面没有快捷方式，在下方添加。",
                fontSize = 12.sp, color = Win.TextDisabled)
        }
        for (shortcut in config.shortcuts) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                WinVectorIcon(
                    winIcon(shortcut.kind ?: WinId.LIBRARY), Win.TextDim,
                    Modifier.size(18.dp),
                )
                Spacer(Modifier.width(9.dp))
                Column(Modifier.weight(1f)) {
                    Text(shortcut.title, fontSize = 13.sp,
                        fontWeight = FontWeight.Medium, color = Win.TextMain,
                        maxLines = 1, overflow = TextOverflow.Ellipsis)
                    Text(
                        (if (shortcut.isUserModule) "用户模块 · " else "") +
                            (shortcut.kind?.title ?: "") +
                            if (shortcut.note.isEmpty()) {
                                ""
                            } else {
                                " · ${shortcut.note}"
                            },
                        fontSize = 11.sp, color = Win.TextDisabled,
                        maxLines = 1, overflow = TextOverflow.Ellipsis,
                    )
                }
                TextButton(onClick = { editing = shortcut }) {
                    Text("编辑")
                }
                TextButton(onClick = {
                    DesktopStore.removeShortcut(shortcut.id)
                }) { Text("删除", color = Win.Danger) }
            }
        }
        OutlinedTextField(
            value = newTitle,
            onValueChange = { newTitle = it },
            label = { Text("新模块名称（留空用窗口名）") },
            singleLine = true,
            modifier = Modifier.fillMaxWidth(),
        )
        OutlinedTextField(
            value = newNote,
            onValueChange = { newNote = it },
            label = { Text("备注（可选）") },
            singleLine = true,
            modifier = Modifier.fillMaxWidth(),
        )
        Row(verticalAlignment = Alignment.CenterVertically) {
            Box {
                TextButton(onClick = { kindMenu = true }) {
                    Text("打开窗口：${newKind.title}")
                }
                DropdownMenu(expanded = kindMenu,
                    onDismissRequest = { kindMenu = false }) {
                    for (kind in WinId.entries.filter {
                        !DesktopStore.isHidden(it)
                    }) {
                        DropdownMenuItem(
                            text = { Text(kind.title) },
                            onClick = { newKind = kind; kindMenu = false },
                        )
                    }
                }
            }
            Spacer(Modifier.weight(1f))
            Button(onClick = {
                DesktopStore.addShortcut(newKind, newTitle, true, newNote)
                newTitle = ""; newNote = ""
            }) { Text("添加模块") }
        }
    }

    editing?.let { shortcut ->
        var title by remember(shortcut.id) { mutableStateOf(shortcut.title) }
        var note by remember(shortcut.id) { mutableStateOf(shortcut.note) }
        var kind by remember(shortcut.id) {
            mutableStateOf(shortcut.kind ?: WinId.LIBRARY)
        }
        var menu by remember(shortcut.id) { mutableStateOf(false) }
        AlertDialog(
            onDismissRequest = { editing = null },
            title = { Text("编辑模块") },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    OutlinedTextField(title, { title = it },
                        label = { Text("名称") }, singleLine = true)
                    OutlinedTextField(note, { note = it },
                        label = { Text("备注") }, singleLine = true)
                    Box {
                        TextButton(onClick = { menu = true }) {
                            Text("打开窗口：${kind.title}")
                        }
                        DropdownMenu(expanded = menu,
                            onDismissRequest = { menu = false }) {
                            for (k in WinId.entries) {
                                DropdownMenuItem(
                                    text = { Text(k.title) },
                                    onClick = { kind = k; menu = false },
                                )
                            }
                        }
                    }
                }
            },
            confirmButton = {
                TextButton(onClick = {
                    DesktopStore.updateShortcut(
                        shortcut.copy(
                            kindName = kind.name, title = title, note = note,
                        ),
                    )
                    editing = null
                }) { Text("保存") }
            },
            dismissButton = {
                TextButton(onClick = { editing = null }) { Text("取消") }
            },
        )
    }
}

@Composable
private fun FileSettings(
    state: PlayerState,
    songs: List<Song>,
    library: LibraryStore,
    soundFonts: List<SoundFontEntry>,
    syncStatus: String = "",
    onExportSync: () -> Unit = {},
    onImportSync: () -> Unit = {},
) {
    val context = LocalContext.current
    var renameTarget by remember { mutableStateOf<Song?>(null) }
    var renameText by remember { mutableStateOf("") }
    var deleteTarget by remember { mutableStateOf<Song?>(null) }
    var emptyTrashConfirm by remember { mutableStateOf(false) }
    var deleteFontsConfirm by remember { mutableStateOf(false) }
    var clearRecordsConfirm by remember { mutableStateOf(false) }
    var trashTick by remember { mutableStateOf(0) }
    var status by remember { mutableStateOf<String?>(null) }
    // songs 变化（删曲移入回收站后 reload）时刷新回收站列表
    val trashFiles = remember(trashTick, songs) { library.trashFiles() }
    val downloadedCount = soundFonts.count { it.isDownloaded }
    var recordsTick by remember { mutableStateOf(0) }
    val exportRecords = remember(recordsTick) {
        WorkshopRecords.load(context)
    }

    // 曲库同步（26.4.2）：导出走保存选择器落盘分享，
    // 导入走文件选择器合并；云端未配置置灰不假装可用
    LibrarySyncCard(
        statusText = syncStatus,
        cloudEnabled = false,
        onExport = onExportSync,
        onImport = onImportSync,
        onCloudSync = {},
    )
    SettingsCard("01", "曲库文件") {
        if (songs.isEmpty()) {
            Text("曲库是空的，导入 MIDI 后在这里管理。",
                fontSize = 12.sp, color = Win.TextDisabled)
        }
        for (song in songs) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f)) {
                    Text(song.title, fontSize = 13.sp,
                        fontWeight = FontWeight.Medium, color = Win.TextMain,
                        maxLines = 1, overflow = TextOverflow.Ellipsis)
                    Text(song.subtitle, fontSize = 11.sp,
                        color = Win.TextDisabled)
                }
                TextButton(onClick = {
                    renameTarget = song; renameText = song.title
                }) { Text("重命名") }
                TextButton(onClick = { deleteTarget = song }) {
                    Text("移入回收站", color = Win.Danger)
                }
            }
        }
    }
    SettingsCard("02", "回收站") {
        if (trashFiles.isEmpty()) {
            Text("回收站是空的。删除的曲目先移入这里，可恢复。",
                fontSize = 12.sp, color = Win.TextDisabled)
        }
        for (trashed in trashFiles) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(library.trashTitle(trashed), fontSize = 13.sp,
                    fontWeight = FontWeight.Medium, color = Win.TextMain,
                    maxLines = 1, overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f))
                TextButton(onClick = {
                    val title = library.trashTitle(trashed)
                    status = if (library.restoreTrash(trashed)) {
                        "已恢复「$title」到曲库"
                    } else {
                        "恢复失败，文件还在回收站"
                    }
                    trashTick++
                }) { Text("恢复") }
            }
        }
        if (trashFiles.isNotEmpty()) {
            TextButton(onClick = { emptyTrashConfirm = true }) {
                Text("清空回收站（${trashFiles.size} 首）",
                    color = Win.Danger)
            }
            Text("清空后文件真删，不可恢复。",
                fontSize = 11.sp, color = Win.TextDisabled)
        }
    }
    SettingsCard("03", "导出记录") {
        if (exportRecords.isEmpty()) {
            Text("还没有导出记录。", fontSize = 12.sp,
                color = Win.TextDisabled)
        } else {
            for (record in exportRecords) {
                Column {
                    Text(record.first, fontSize = 13.sp,
                        fontWeight = FontWeight.Medium, color = Win.TextMain,
                        maxLines = 1, overflow = TextOverflow.Ellipsis)
                    Text(record.second, fontSize = 11.sp,
                        color = Win.TextDisabled)
                }
            }
            TextButton(onClick = { clearRecordsConfirm = true }) {
                Text("清空导出记录", color = Win.Danger)
            }
        }
    }
    SettingsCard("04", "缓存与音色库") {
        // 临时文件与已下载大库分开清：清缓存不该连带删掉
        // 好不容易下载的大音色库
        TextButton(onClick = {
            context.cacheDir.listFiles()?.forEach {
                it.deleteRecursively()
            }
            status = "临时文件已清理（音色库与曲库不受影响）"
        }) { Text("只清临时文件") }
        Text("只删系统缓存目录的临时文件，不动音色库与曲库。",
            fontSize = 11.sp, color = Win.TextDisabled)
        TextButton(
            onClick = { deleteFontsConfirm = true },
            enabled = downloadedCount > 0,
        ) {
            Text(
                "删除已下载音色库（$downloadedCount 个）",
                color = if (downloadedCount > 0) {
                    Win.Danger
                } else {
                    Win.TextDisabled
                },
            )
        }
        Text("删除后大音色库需重新下载；内置 TimGM6mb 与曲库不受影响。",
            fontSize = 11.sp, color = Win.TextDisabled)
        status?.let {
            Text(it, fontSize = 12.sp, fontWeight = FontWeight.Medium,
                color = Win.TextMain)
        }
    }

    renameTarget?.let { song ->
        AlertDialog(
            onDismissRequest = { renameTarget = null },
            title = { Text("重命名曲目") },
            text = {
                OutlinedTextField(renameText, { renameText = it },
                    label = { Text("新名称") }, singleLine = true)
            },
            confirmButton = {
                TextButton(onClick = {
                    val wasCurrent = state.currentSong?.id == song.id
                    val renamed = library.rename(song, renameText)
                    if (renamed != null && wasCurrent) {
                        PlayerEngine.load(renamed, state.isPlaying)
                    }
                    renameTarget = null
                }) { Text("保存") }
            },
            dismissButton = {
                TextButton(onClick = { renameTarget = null }) {
                    Text("取消")
                }
            },
        )
    }
    deleteTarget?.let { song ->
        AlertDialog(
            onDismissRequest = { deleteTarget = null },
            title = { Text("移入回收站？") },
            text = {
                Text("「${song.title}」将移入回收站，可在上方回收站恢复或清空。")
            },
            confirmButton = {
                TextButton(onClick = {
                    library.delete(song)
                    deleteTarget = null
                }) { Text("移入回收站", color = Win.Danger) }
            },
            dismissButton = {
                TextButton(onClick = { deleteTarget = null }) {
                    Text("取消")
                }
            },
        )
    }
    if (emptyTrashConfirm) {
        AlertDialog(
            onDismissRequest = { emptyTrashConfirm = false },
            title = { Text("清空回收站？") },
            text = {
                Text("回收站里 ${trashFiles.size} 首曲目将被真删，不可恢复。")
            },
            confirmButton = {
                TextButton(onClick = {
                    val removed = library.emptyTrash()
                    emptyTrashConfirm = false
                    trashTick++
                    status = "回收站已清空（$removed 首）"
                }) { Text("清空", color = Win.Danger) }
            },
            dismissButton = {
                TextButton(onClick = { emptyTrashConfirm = false }) {
                    Text("取消")
                }
            },
        )
    }
    if (clearRecordsConfirm) {
        AlertDialog(
            onDismissRequest = { clearRecordsConfirm = false },
            title = { Text("清空导出记录？") },
            text = { Text("只清记录列表，已导出的文件不受影响。") },
            confirmButton = {
                TextButton(onClick = {
                    WorkshopRecords.clear(context)
                    recordsTick++
                    clearRecordsConfirm = false
                    status = "导出记录已清空"
                }) { Text("清空", color = Win.Danger) }
            },
            dismissButton = {
                TextButton(onClick = { clearRecordsConfirm = false }) {
                    Text("取消")
                }
            },
        )
    }
    if (deleteFontsConfirm) {
        AlertDialog(
            onDismissRequest = { deleteFontsConfirm = false },
            title = { Text("删除已下载音色库？") },
            text = {
                Text(
                    "将删除 $downloadedCount 个已下载音色库，" +
                        "之后要用需重新下载。正在用的会先切回随包 " +
                        "TimGM6mb，指定过它们的音轨改回跟随全局。" +
                        "临时文件、曲库与收藏不受影响。"
                )
            },
            confirmButton = {
                TextButton(onClick = {
                    var removed = 0
                    for (entry in soundFonts) {
                        if (entry.isDownloaded) {
                            // 统一走 PlayerEngine：正在用的先回退
                            // TimGM6mb、每轨引用剥除后再删文件
                            PlayerEngine.deleteSoundFont(entry)
                            removed++
                        }
                    }
                    deleteFontsConfirm = false
                    status = "已删除 $removed 个已下载音色库" +
                        "（正在用的已回退 TimGM6mb）"
                }) { Text("删除", color = Win.Danger) }
            },
            dismissButton = {
                TextButton(onClick = { deleteFontsConfirm = false }) {
                    Text("取消")
                }
            },
        )
    }
}

@Composable
private fun WorkshopSettings(onOpenWindow: (WinId) -> Unit) {
    val context = LocalContext.current
    var styleName by remember {
        mutableStateOf(
            // 未设置时与 DataStores 有效语法/iOS 默认一致：网易。
            // 只改显示默认值，不落盘，已存 FOLLOW 等值原样保留
            context.getSharedPreferences("midi_player", Context.MODE_PRIVATE)
                .getString("command_style", CommandStyle.NETEASE.name)
                ?: CommandStyle.NETEASE.name,
        )
    }
    SettingsCard("01", "默认命令语法") {
        val styles = listOf(
            CommandStyle.FOLLOW to "跟随导出格式",
            CommandStyle.NETEASE to "网易旧语法",
            CommandStyle.INTERNATIONAL to "国际新语法",
        )
        WinCapsuleTabs(
            labels = styles.map { it.second },
            selectedIndex = styles.indexOfFirst { it.first.name == styleName }
                .coerceAtLeast(0),
            modifier = Modifier.fillMaxWidth(),
        ) { index ->
            styleName = styles[index].first.name
            context.getSharedPreferences("midi_player", Context.MODE_PRIVATE)
                .edit().putString("command_style", styleName).apply()
        }
        Text(
            when (styleName) {
                CommandStyle.NETEASE.name ->
                    "网易版及同内核版本选这个，真机已验证能响。"
                CommandStyle.INTERNATIONAL.name ->
                    "仅真正的新版国际版选这个，同内核版本会语法错误没声音。"
                else -> "国际版存档用新语法，其余格式用网易旧语法。"
            },
            fontSize = 11.sp, color = Win.TextDisabled,
        )
        TextButton(onClick = { onOpenWindow(WinId.WORKSHOP) }) {
            Text("打开 MC 工坊")
        }
        Text("导出格式、塔布局与叠加音色在工坊窗口内逐曲调整；这里定的是默认语法。",
            fontSize = 11.sp, color = Win.TextDisabled)
    }
}

@Composable
private fun AboutSettings(songs: List<Song>) {
    val context = LocalContext.current
    var logTick by remember { mutableStateOf(0) }
    var showLogs by remember { mutableStateOf(false) }
    var clearLogsConfirm by remember { mutableStateOf(false) }
    var logStatus by remember { mutableStateOf<String?>(null) }
    val versionName = remember(context) {
        runCatching {
            context.packageManager
                .getPackageInfo(context.packageName, 0).versionName
        }.getOrNull() ?: ""
    }
    SettingsCard("01", "MC音乐工坊") {
        Row {
            Text("版本", fontSize = 13.sp, color = Win.TextMain,
                modifier = Modifier.weight(1f))
            Text("v$versionName", fontSize = 13.sp, color = Win.TextDim)
        }
        Row {
            Text("曲库", fontSize = 13.sp, color = Win.TextMain,
                modifier = Modifier.weight(1f))
            Text("${songs.size} 首", fontSize = 13.sp, color = Win.TextDim)
        }
    }
    SettingsCard("02", "许可证") {
        Text("音色库 TimGM6mb 随包附带；GeneralUser GS（S. Christian Collins）、FluidR3 Mono 按需下载并校验 SHA-256，许可证随包附带。音符块音色为自研合成，不含任何游戏采样。",
            fontSize = 11.sp, color = Win.TextDim)
    }
    SettingsCard("03", "诊断日志") {
        // logTick 变化时重读条数/大小/内容
        val logBytes = remember(logTick) { AppLog.fileSizeBytes }
        val logCount = remember(logTick) { AppLog.entryCount }
        Text(
            "内存最近 $logCount 条 · 落盘 " + when {
                logBytes >= 1024 * 1024 ->
                    "%.1f MB".format(logBytes / 1048576.0)
                logBytes >= 1024 -> "%.1f KB".format(logBytes / 1024.0)
                else -> "$logBytes B"
            },
            fontSize = 12.sp, color = Win.TextDim,
        )
        Text("记录崩溃、错误与关键操作，排查问题时导出发给开发者。只存在本机，不自动上传。",
            fontSize = 11.sp, color = Win.TextDisabled)
        Row(horizontalArrangement = Arrangement.spacedBy(4.dp)) {
            TextButton(onClick = {
                showLogs = !showLogs
                if (showLogs) {
                    AppLog.action("查看诊断日志")
                    logTick++
                }
            }) { Text(if (showLogs) "收起日志" else "查看日志") }
            TextButton(onClick = {
                AppLog.action("导出诊断日志")
                runCatching {
                    val file = AppLog.exportFile(context)
                    val uri = androidx.core.content.FileProvider
                        .getUriForFile(
                            context,
                            "ci.kz.kotiya.midiplayer.fileprovider",
                            file,
                        )
                    val intent = android.content.Intent(
                        android.content.Intent.ACTION_SEND,
                    ).apply {
                        type = "text/plain"
                        putExtra(
                            android.content.Intent.EXTRA_STREAM, uri,
                        )
                        addFlags(
                            android.content.Intent
                                .FLAG_GRANT_READ_URI_PERMISSION,
                        )
                    }
                    context.startActivity(
                        android.content.Intent.createChooser(
                            intent, "分享诊断日志",
                        ),
                    )
                    logStatus = null
                }.onFailure {
                    AppLog.error("Settings", "导出日志失败", it)
                    logStatus = "导出失败：${it.message ?: "未知错误"}"
                }
                logTick++
            }) { Text("导出日志") }
            TextButton(onClick = { clearLogsConfirm = true }) {
                Text("清空", color = Win.Danger)
            }
        }
        if (showLogs) {
            Row {
                Spacer(Modifier.weight(1f))
                TextButton(onClick = { logTick++ }) { Text("刷新") }
            }
            val logText = remember(logTick) {
                AppLog.entries().joinToString("\n")
                    .ifEmpty { "（暂无日志）" }
            }
            Box(
                Modifier.fillMaxWidth().height(240.dp)
                    .clip(WinRadius.Inner)
                    .background(Win.GlassFill)
                    .verticalScroll(rememberScrollState())
                    .padding(10.dp),
            ) {
                SelectionContainer {
                    Text(
                        logText,
                        fontSize = 10.sp,
                        fontFamily = FontFamily.Monospace,
                        color = Win.TextDim,
                    )
                }
            }
        }
        logStatus?.let {
            Text(it, fontSize = 12.sp, fontWeight = FontWeight.Medium,
                color = Win.TextMain)
        }
    }
    if (clearLogsConfirm) {
        AlertDialog(
            onDismissRequest = { clearLogsConfirm = false },
            title = { Text("清空诊断日志？") },
            text = {
                Text("内存与落盘日志（含轮转备份）都会删除，不可恢复。")
            },
            confirmButton = {
                TextButton(onClick = {
                    AppLog.clear()
                    AppLog.action("日志已清空")
                    clearLogsConfirm = false
                    logTick++
                    logStatus = "日志已清空"
                }) { Text("清空", color = Win.Danger) }
            },
            dismissButton = {
                TextButton(onClick = { clearLogsConfirm = false }) {
                    Text("取消")
                }
            },
        )
    }
}

/** 工坊导出记录：读写统一走 ExportHistoryStore（唯一写入方）。 */
internal object WorkshopRecords {
    fun load(context: Context): List<Pair<String, String>> =
        ExportHistoryStore.load(context).map { it.fileName to it.kind }

    fun clear(context: Context) = ExportHistoryStore.clear(context)
}
