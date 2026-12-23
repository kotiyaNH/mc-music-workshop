package ci.kz.kotiya.midiplayer.ui2

import android.content.Context
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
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
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import ci.kz.kotiya.midiplayer.AppLog
import ci.kz.kotiya.midiplayer.DesktopStore
import ci.kz.kotiya.midiplayer.ExportHistoryStore
import ci.kz.kotiya.midiplayer.MidiEditorScreen
import ci.kz.kotiya.midiplayer.ParsedMidi
import ci.kz.kotiya.midiplayer.RepeatMode
import ci.kz.kotiya.midiplayer.SoundFontEntry
import ci.kz.kotiya.midiplayer.SoundMode
import ci.kz.kotiya.midiplayer.ThemeMode
import ci.kz.kotiya.midiplayer.Win
import ci.kz.kotiya.midiplayer.WorkshopPrefs
import ci.kz.kotiya.midiplayer.core2.CoreLibrary
import ci.kz.kotiya.midiplayer.core2.CorePlayer
import ci.kz.kotiya.midiplayer.core2.CorePlayerState
import ci.kz.kotiya.midiplayer.core2.CoreTrack
import ci.kz.kotiya.midiplayer.ui2.shell.Win2Kind
import ci.kz.kotiya.midiplayer.workshop.CommandStyle
import java.io.File
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * UI2 编辑器 + 设置（安卓全重建路3）。
 * 编辑器挂现有 MidiEditorState 逻辑：dirty 黄标、草稿
 * 自动保存/恢复、导出真回执（onResult true 才清草稿）。
 * 设置分组卡：外观/播放/音色/窗口模块/文件存储/工坊/
 * 关于诊断；一屏一层玻璃，卡片实色。
 */

// ---------------- 编辑器 ----------------

@Composable
internal fun Ui2EditorPanel(
    parsed: ParsedMidi?,
    title: String,
    onExportWithResult: (
        ByteArray, String, (Boolean) -> Unit,
    ) -> Unit,
    onClose: (() -> Unit)? = null,
    onGoLibrary: () -> Unit,
) {
    if (parsed == null) {
        Ui2EmptyPanel("未打开曲目", onGoLibrary)
        return
    }
    var dirty by remember(parsed) { mutableStateOf(false) }
    Column(Modifier.fillMaxSize().padding(14.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Ui2SectionHeader("01", "MIDI 编辑器", title)
            Spacer(Modifier.weight(1f))
            if (dirty) {
                Box(
                    Modifier.clip(Ui2.Capsule)
                        .background(Color(0xFF8A6D1F).copy(alpha = 0.95f))
                        .padding(horizontal = 12.dp, vertical = 6.dp),
                ) {
                    Text("● 未保存修改（草稿自动保存）",
                        color = Color.White, fontSize = 12.sp,
                        fontWeight = FontWeight.Bold)
                }
            } else {
                Text("已保存", color = Win.TextDim, fontSize = 12.sp)
            }
        }
        Spacer(Modifier.height(10.dp))
        Box(
            Modifier.weight(1f).fillMaxWidth()
                .clip(Ui2.CardRadius)
                .background(Ui2.CardFill)
                .border(0.5.dp, Ui2.Highlight, Ui2.CardRadius)
                .padding(8.dp),
        ) {
            MidiEditorScreen(
                parsed = parsed,
                title = title,
                onExportWithResult = onExportWithResult,
                onClose = onClose,
                onDirtyChanged = { dirty = it },
                enableDraft = true,
            )
        }
    }
}

// ---------------- 设置 ----------------

private enum class Ui2SettingsCat(val title: String) {
    APPEARANCE("外观"),
    PLAYBACK("播放"),
    SOUND("音色"),
    MODULES("窗口与模块"),
    FILES("文件与存储"),
    WORKSHOP("工坊"),
    ABOUT("关于与诊断"),
}

/**
 * 窗口隐藏集：DesktopStore 的隐藏 API 仍是旧窗口枚举类型，
 * Win2Kind 无法调用，故 ui2 侧自存 SharedPreferences
 * `ui2_shell/hidden_kinds_v1`（Win2Kind.name 集合，设置永不
 * 隐藏）。首次无此键时并入 DesktopStore 旧隐藏集（同名窗口
 * 迁移过来）；shell/Dock 消费同一键决定桌面/Dock 是否展示。
 */
private const val Ui2HiddenPrefs = "ui2_shell"
private const val Ui2HiddenKey = "hidden_kinds_v1"

private fun loadUi2HiddenKinds(context: Context): Set<String> {
    val prefs = context.applicationContext
        .getSharedPreferences(Ui2HiddenPrefs, Context.MODE_PRIVATE)
    val valid = Win2Kind.entries.map { it.name }.toSet()
    if (prefs.contains(Ui2HiddenKey)) {
        return (prefs.getStringSet(Ui2HiddenKey, emptySet())
            ?: emptySet()).intersect(valid) - Win2Kind.SETTINGS.name
    }
    return DesktopStore.config.hiddenKinds.intersect(valid) -
        Win2Kind.SETTINGS.name
}

private fun saveUi2HiddenKinds(context: Context, kinds: Set<String>) {
    context.applicationContext
        .getSharedPreferences(Ui2HiddenPrefs, Context.MODE_PRIVATE)
        .edit()
        .putStringSet(Ui2HiddenKey, kinds - Win2Kind.SETTINGS.name)
        .apply()
}

@Composable
internal fun Ui2SettingsPanel(
    state: CorePlayerState,
    themeMode: ThemeMode,
    onThemeModeChange: (ThemeMode) -> Unit,
    followPlayhead: Boolean,
    fullscreen: Boolean,
    onToggleFollow: () -> Unit,
    onToggleFullscreen: () -> Unit,
    onResetLayout: () -> Unit,
    songs: List<CoreTrack>,
    library: CoreLibrary,
    soundFonts: List<SoundFontEntry>,
    onOpenWindow: (Win2Kind) -> Unit,
    onCloseWindow: (Win2Kind) -> Unit,
    syncStatus: String = "",
    onExportSync: () -> Unit = {},
    onImportSync: () -> Unit = {},
    onShareFile: (File, String) -> Unit = { _, _ -> },
) {
    val context = LocalContext.current
    LaunchedEffect(Unit) { AppLog.install(context) }
    var selectedName by rememberSaveable {
        mutableStateOf<String?>(Ui2SettingsCat.APPEARANCE.name)
    }
    val selected = Ui2SettingsCat.entries
        .firstOrNull { it.name == selectedName }
    BoxWithConstraints(Modifier.fillMaxSize()) {
        val wide = maxWidth >= 560.dp
        if (wide) {
            Row(Modifier.fillMaxSize()) {
                Ui2SettingsCats(
                    selected, Modifier.width(190.dp),
                ) { selectedName = it.name }
                Box(
                    Modifier.width(1.dp).fillMaxHeight()
                        .background(Win.Border),
                )
                Box(Modifier.weight(1f)) {
                    Ui2SettingsDetail(
                        selected ?: Ui2SettingsCat.APPEARANCE,
                        state, themeMode, onThemeModeChange,
                        followPlayhead, fullscreen, onToggleFollow,
                        onToggleFullscreen, onResetLayout, songs,
                        library, soundFonts, onOpenWindow,
                        onCloseWindow, syncStatus, onExportSync,
                        onImportSync, onShareFile,
                    )
                }
            }
        } else if (selected != null) {
            Column(Modifier.fillMaxSize()) {
                Row(
                    Modifier.fillMaxWidth()
                        .padding(horizontal = 14.dp, vertical = 10.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Box(
                        Modifier.size(36.dp).clip(CircleShape)
                            .background(Ui2.CardFillSoft)
                            .border(0.5.dp, Ui2.Highlight, CircleShape)
                            .clickable { selectedName = null },
                        contentAlignment = Alignment.Center,
                    ) {
                        Text("‹", color = Win.TextMain, fontSize = 20.sp,
                            fontWeight = FontWeight.Bold)
                    }
                    Spacer(Modifier.width(10.dp))
                    Text(selected.title, color = Win.TextMain,
                        fontSize = 18.sp, fontWeight = FontWeight.ExtraBold)
                }
                Box(Modifier.weight(1f)) {
                    Ui2SettingsDetail(
                        selected, state, themeMode, onThemeModeChange,
                        followPlayhead, fullscreen, onToggleFollow,
                        onToggleFullscreen, onResetLayout, songs,
                        library, soundFonts, onOpenWindow,
                        onCloseWindow, syncStatus, onExportSync,
                        onImportSync, onShareFile,
                    )
                }
            }
        } else {
            Ui2SettingsCats(selected, Modifier.fillMaxWidth()) {
                selectedName = it.name
            }
        }
    }
}

@Composable
private fun Ui2SettingsCats(
    selected: Ui2SettingsCat?,
    modifier: Modifier,
    onSelect: (Ui2SettingsCat) -> Unit,
) {
    Column(
        modifier.fillMaxHeight()
            .verticalScroll(rememberScrollState())
            .padding(horizontal = 12.dp, vertical = 14.dp),
        verticalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        Text("设置", color = Win.TextMain, fontSize = 24.sp,
            fontWeight = FontWeight.ExtraBold,
            modifier = Modifier.padding(horizontal = 8.dp, vertical = 6.dp))
        for ((index, cat) in Ui2SettingsCat.entries.withIndex()) {
            val isSel = selected == cat
            Row(
                Modifier.fillMaxWidth().ui2Enter(index)
                    .clip(Ui2.InnerRadius)
                    .background(
                        if (isSel) {
                            if (Win.isDark) Color.White
                            else Color(0xFF101418)
                        } else {
                            Ui2.CardFillSoft
                        },
                    )
                    .border(
                        0.5.dp,
                        if (isSel) Color.Transparent else Ui2.Highlight,
                        Ui2.InnerRadius,
                    )
                    .clickable { onSelect(cat) }
                    .padding(horizontal = 16.dp, vertical = 13.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text(
                    cat.title,
                    color = if (isSel) Win.OnAccent else Win.TextMain,
                    fontSize = 14.sp,
                    fontWeight = if (isSel) {
                        FontWeight.Bold
                    } else {
                        FontWeight.Medium
                    },
                    modifier = Modifier.weight(1f),
                )
                Text(
                    "›",
                    color = if (isSel) Win.OnAccent else Win.TextDim,
                    fontSize = 16.sp, fontWeight = FontWeight.Bold,
                )
            }
        }
    }
}

@Composable
private fun Ui2SettingsDetail(
    category: Ui2SettingsCat,
    state: CorePlayerState,
    themeMode: ThemeMode,
    onThemeModeChange: (ThemeMode) -> Unit,
    followPlayhead: Boolean,
    fullscreen: Boolean,
    onToggleFollow: () -> Unit,
    onToggleFullscreen: () -> Unit,
    onResetLayout: () -> Unit,
    songs: List<CoreTrack>,
    library: CoreLibrary,
    soundFonts: List<SoundFontEntry>,
    onOpenWindow: (Win2Kind) -> Unit,
    onCloseWindow: (Win2Kind) -> Unit,
    syncStatus: String,
    onExportSync: () -> Unit,
    onImportSync: () -> Unit,
    onShareFile: (File, String) -> Unit,
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val config = DesktopStore.config
    Column(
        Modifier.fillMaxSize().verticalScroll(rememberScrollState())
            .padding(14.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        when (category) {
            Ui2SettingsCat.APPEARANCE -> {
                Ui2Card(Modifier.fillMaxWidth().ui2Enter(0)) {
                    Ui2SectionHeader("01", "深浅模式")
                    Spacer(Modifier.height(10.dp))
                    Row(
                        Modifier.horizontalScroll(rememberScrollState()),
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        Ui2Chip("跟随系统", themeMode == ThemeMode.SYSTEM) {
                            onThemeModeChange(ThemeMode.SYSTEM)
                        }
                        Ui2Chip("浅色", themeMode == ThemeMode.LIGHT) {
                            onThemeModeChange(ThemeMode.LIGHT)
                        }
                        Ui2Chip("深色", themeMode == ThemeMode.DARK) {
                            onThemeModeChange(ThemeMode.DARK)
                        }
                    }
                }
                Ui2Card(Modifier.fillMaxWidth().ui2Enter(1)) {
                    Ui2SectionHeader(
                        "02", "窗口模糊",
                        "当前 ${config.blurPercent.toInt()}%",
                    )
                    Spacer(Modifier.height(6.dp))
                    var blurLocal by remember(config.blurPercent) {
                        mutableFloatStateOf(config.blurPercent)
                    }
                    Ui2SliderRow(
                        "模糊强度", "${blurLocal.toInt()}%",
                        blurLocal, 0f..30f,
                        onValueChange = { blurLocal = it },
                        onValueChangeFinished = {
                            DesktopStore.setBlurPercent(blurLocal)
                        },
                    )
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        Ui2Chip("关", config.blurPercent == 0f) {
                            DesktopStore.setBlurPercent(0f)
                        }
                        Ui2Chip(
                            "定版 25",
                            config.blurPercent == Ui2BlurPercent,
                        ) { ui2EnsureBlur25() }
                    }
                    Spacer(Modifier.height(8.dp))
                    Ui2SwitchRow(
                        "优雅动画", "极光流动与窗口转场",
                        config.elegantMotion,
                    ) { DesktopStore.setElegantMotion(it) }
                    Ui2SwitchRow(
                        "桌面图标", "多窗口桌面快捷方式",
                        config.showIcons,
                    ) { DesktopStore.setShowIcons(it) }
                    Ui2SwitchRow(
                        "桌面小部件", "正在播放小部件",
                        config.showWidget,
                    ) { DesktopStore.setShowWidget(it) }
                }
                Ui2Card(Modifier.fillMaxWidth().ui2Enter(2)) {
                    Ui2SectionHeader("03", "窗口")
                    Spacer(Modifier.height(6.dp))
                    Ui2SwitchRow("全屏", null, fullscreen) {
                        onToggleFullscreen()
                    }
                    Spacer(Modifier.height(8.dp))
                    Ui2GhostButton("重置窗口布局") { onResetLayout() }
                }
            }
            Ui2SettingsCat.PLAYBACK -> {
                Ui2Card(Modifier.fillMaxWidth().ui2Enter(0)) {
                    Ui2SectionHeader("01", "播放")
                    Spacer(Modifier.height(10.dp))
                    Row(
                        Modifier.horizontalScroll(rememberScrollState()),
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        Ui2Chip(
                            "列表循环",
                            state.repeatMode == RepeatMode.LIST,
                        ) { CorePlayer.setRepeatMode(RepeatMode.LIST) }
                        Ui2Chip(
                            "单曲循环",
                            state.repeatMode == RepeatMode.ONE,
                        ) { CorePlayer.setRepeatMode(RepeatMode.ONE) }
                        Ui2Chip(
                            "随机",
                            state.repeatMode == RepeatMode.SHUFFLE,
                        ) { CorePlayer.setRepeatMode(RepeatMode.SHUFFLE) }
                    }
                    Spacer(Modifier.height(10.dp))
                    Row(
                        Modifier.horizontalScroll(rememberScrollState()),
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        for (speed in CorePlayer.speeds) {
                            Ui2Chip("${speed}×", state.rate == speed) {
                                CorePlayer.setSpeed(speed)
                            }
                        }
                    }
                    Ui2SliderRow(
                        "主音量", "${(state.masterVolume * 100).toInt()}%",
                        state.masterVolume, 0f..1f,
                    ) { CorePlayer.setMasterVolume(it) }
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Text("移调 ${state.transpose} 半音",
                            color = Win.TextMain, fontSize = 14.sp,
                            fontWeight = FontWeight.SemiBold,
                            modifier = Modifier.weight(1f))
                        Ui2GhostButton("−") {
                            CorePlayer.setTranspose(state.transpose - 1)
                        }
                        Spacer(Modifier.width(6.dp))
                        Ui2GhostButton("+") {
                            CorePlayer.setTranspose(state.transpose + 1)
                        }
                        Spacer(Modifier.width(6.dp))
                        Ui2GhostButton("归零") {
                            CorePlayer.setTranspose(0)
                        }
                    }
                    Ui2SwitchRow(
                        "卷帘跟随播放头", null, followPlayhead,
                    ) { onToggleFollow() }
                    Ui2SwitchRow(
                        "练习提速", "AB 循环每圈 +0.05，上限 1.5×",
                        state.practiceSpeedUp,
                    ) { CorePlayer.setPracticeSpeedUp(it) }
                }
                Ui2Card(Modifier.fillMaxWidth().ui2Enter(1)) {
                    Ui2SectionHeader(
                        "02", "睡眠定时",
                        state.sleepMinutes?.let { "剩 $it 分钟" } ?: "未开",
                    )
                    Spacer(Modifier.height(10.dp))
                    Row(
                        Modifier.horizontalScroll(rememberScrollState()),
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        Ui2Chip("关", state.sleepMinutes == null) {
                            CorePlayer.setSleepTimer(null)
                        }
                        for (m in listOf(15, 30, 45, 60)) {
                            Ui2Chip("$m 分钟", state.sleepMinutes == m) {
                                CorePlayer.setSleepTimer(m)
                            }
                        }
                    }
                }
            }
            Ui2SettingsCat.SOUND -> {
                Ui2Card(Modifier.fillMaxWidth().ui2Enter(0)) {
                    Ui2SectionHeader("01", "音色模式")
                    Spacer(Modifier.height(10.dp))
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        Ui2Chip(
                            "音符盒",
                            state.soundMode == SoundMode.NOTEBLOCK,
                        ) { CorePlayer.setSoundMode(SoundMode.NOTEBLOCK) }
                        Ui2Chip(
                            "真实乐器",
                            state.soundMode == SoundMode.REAL,
                        ) { CorePlayer.setSoundMode(SoundMode.REAL) }
                    }
                    if (state.soundFontLoading) {
                        Spacer(Modifier.height(8.dp))
                        Text("音色库加载中…", color = Win.TextDim,
                            fontSize = 12.sp)
                    }
                }
                Ui2Card(Modifier.fillMaxWidth().ui2Enter(1)) {
                    Ui2SectionHeader(
                        "02", "音色库", "当前 ${state.soundFontName}",
                    )
                    Spacer(Modifier.height(10.dp))
                    if (soundFonts.isEmpty()) {
                        Text("暂无音色库条目（内置 TimGM6mb 随包）。",
                            color = Win.TextDim, fontSize = 13.sp)
                    }
                    for (entry in soundFonts) {
                        Row(
                            Modifier.fillMaxWidth().padding(vertical = 6.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Column(Modifier.weight(1f)) {
                                Text(entry.name, color = Win.TextMain,
                                    fontSize = 14.sp,
                                    fontWeight = FontWeight.SemiBold,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis)
                                Text(entry.sizeLabel, color = Win.TextDim,
                                    fontSize = 12.sp)
                            }
                            val isCurrent = entry.id == state.soundFontId &&
                                state.soundMode == SoundMode.REAL
                            Ui2Chip(
                                if (isCurrent) "使用中" else "使用",
                                isCurrent,
                            ) { CorePlayer.selectSoundFont(entry) }
                        }
                    }
                    Spacer(Modifier.height(8.dp))
                    Ui2GhostButton("打开音色窗口") {
                        onOpenWindow(Win2Kind.SOUND)
                    }
                }
            }
            Ui2SettingsCat.MODULES -> {
                var hiddenKinds by remember {
                    mutableStateOf(loadUi2HiddenKinds(context))
                }
                Ui2Card(Modifier.fillMaxWidth().ui2Enter(0)) {
                    Ui2SectionHeader("01", "窗口与模块", "隐藏可恢复")
                    Spacer(Modifier.height(8.dp))
                    for (kind in Win2Kind.entries) {
                        if (kind == Win2Kind.SETTINGS) continue
                        val hidden = kind.name in hiddenKinds
                        Row(
                            Modifier.fillMaxWidth().padding(vertical = 5.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Text(kind.title, color = Win.TextMain,
                                fontSize = 14.sp,
                                fontWeight = FontWeight.SemiBold,
                                modifier = Modifier.weight(1f))
                            Ui2GhostButton("打开") {
                                if (hidden) {
                                    hiddenKinds = hiddenKinds - kind.name
                                    saveUi2HiddenKinds(context, hiddenKinds)
                                }
                                onOpenWindow(kind)
                            }
                            Spacer(Modifier.width(6.dp))
                            Ui2GhostButton("关闭") { onCloseWindow(kind) }
                            Spacer(Modifier.width(6.dp))
                            Ui2Chip(
                                if (hidden) "已隐藏" else "显示",
                                !hidden,
                            ) {
                                hiddenKinds = if (hidden) {
                                    hiddenKinds - kind.name
                                } else {
                                    hiddenKinds + kind.name
                                }
                                saveUi2HiddenKinds(context, hiddenKinds)
                            }
                        }
                    }
                    Spacer(Modifier.height(10.dp))
                    Ui2GhostButton("恢复默认桌面") {
                        DesktopStore.resetDesktop()
                        hiddenKinds = emptySet()
                        saveUi2HiddenKinds(context, hiddenKinds)
                    }
                }
            }
            Ui2SettingsCat.FILES -> {
                var fileStatus by remember { mutableStateOf<String?>(null) }
                var fileStatusError by remember { mutableStateOf(false) }
                val trash by library.trash.collectAsState()
                val displayNames by library.displayTitles.collectAsState()
                LaunchedEffect(library) {
                    withContext(Dispatchers.IO) { library.trashFiles() }
                }
                fileStatus?.let { Ui2StatusLine(it, fileStatusError) }
                Ui2Card(Modifier.fillMaxWidth().ui2Enter(0)) {
                    Ui2SectionHeader(
                        "01", "曲库文件", "${songs.size} 首",
                    )
                    Spacer(Modifier.height(8.dp))
                    Column(
                        Modifier.fillMaxWidth().heightIn(max = 260.dp)
                            .verticalScroll(rememberScrollState()),
                        verticalArrangement = Arrangement.spacedBy(6.dp),
                    ) {
                        for (track in songs) {
                            Row(
                                Modifier.fillMaxWidth()
                                    .padding(vertical = 4.dp),
                                verticalAlignment =
                                    Alignment.CenterVertically,
                            ) {
                                Column(Modifier.weight(1f)) {
                                    Text(
                                        displayNames[track.id]
                                            ?: CoreLibrary
                                                .stripHashPrefix(track.title)
                                            ?: "未命名曲目",
                                        color = Win.TextMain,
                                        fontSize = 14.sp,
                                        fontWeight = FontWeight.SemiBold,
                                        maxLines = 1,
                                        overflow = TextOverflow.Ellipsis,
                                    )
                                    Text(track.subtitle,
                                        color = Win.TextDim, fontSize = 12.sp)
                                }
                                Ui2GhostButton("移回收站", danger = true) {
                                    scope.launch(Dispatchers.IO) {
                                        val ok = library.delete(track)
                                        withContext(Dispatchers.Main) {
                                            fileStatus = if (ok) {
                                                "已移入回收站"
                                            } else {
                                                "移入回收站失败，文件仍在曲库"
                                            }
                                            fileStatusError = !ok
                                        }
                                    }
                                }
                            }
                        }
                        if (songs.isEmpty()) {
                            Text("曲库为空。", color = Win.TextDim,
                                fontSize = 13.sp)
                        }
                    }
                }
                Ui2Card(Modifier.fillMaxWidth().ui2Enter(1)) {
                    Ui2SectionHeader(
                        "02", "回收站", "${trash.size} 个文件",
                    )
                    Spacer(Modifier.height(8.dp))
                    for (file in trash) {
                        Row(
                            Modifier.fillMaxWidth().padding(vertical = 4.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Text(
                                library.trashTitle(file),
                                color = Win.TextMain, fontSize = 14.sp,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                                modifier = Modifier.weight(1f),
                            )
                            Ui2GhostButton("恢复") {
                                scope.launch(Dispatchers.IO) {
                                    val ok = library.restoreTrash(file)
                                    withContext(Dispatchers.Main) {
                                        fileStatus = if (ok) {
                                            "已恢复到曲库"
                                        } else {
                                            "恢复失败，文件仍在回收站"
                                        }
                                        fileStatusError = !ok
                                    }
                                }
                            }
                        }
                    }
                    if (trash.isNotEmpty()) {
                        Spacer(Modifier.height(8.dp))
                        Ui2GhostButton("清空回收站", danger = true) {
                            scope.launch(Dispatchers.IO) {
                                val removed = library.emptyTrash()
                                withContext(Dispatchers.Main) {
                                    fileStatus =
                                        "已清空回收站（$removed 个文件）"
                                    fileStatusError = false
                                }
                            }
                        }
                    }
                }
                Ui2Card(Modifier.fillMaxWidth().ui2Enter(2)) {
                    Ui2SectionHeader("03", "同步包", "v2 内容指纹键")
                    Spacer(Modifier.height(10.dp))
                    Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                        Ui2PrimaryButton("导出同步包") { onExportSync() }
                        Ui2GhostButton("导入合并") { onImportSync() }
                    }
                    if (syncStatus.isNotBlank()) {
                        Spacer(Modifier.height(10.dp))
                        Ui2StatusLine(syncStatus)
                    }
                }
            }
            Ui2SettingsCat.WORKSHOP -> {
                var syntaxTick by remember { mutableIntStateOf(0) }
                val style = remember(syntaxTick) {
                    CommandStyle.entries.firstOrNull {
                        it.name == WorkshopPrefs.styleName(context)
                    } ?: CommandStyle.NETEASE
                }
                Ui2Card(Modifier.fillMaxWidth().ui2Enter(0)) {
                    Ui2SectionHeader("01", "工坊默认语法", "三档不强制")
                    Spacer(Modifier.height(10.dp))
                    Row(
                        Modifier.horizontalScroll(rememberScrollState()),
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        Ui2Chip("跟随格式", style == CommandStyle.FOLLOW) {
                            WorkshopPrefs.setSyntax(
                                context, CommandStyle.FOLLOW.name,
                            )
                            syntaxTick++
                        }
                        Ui2Chip("网易旧语法", style == CommandStyle.NETEASE) {
                            WorkshopPrefs.setSyntax(
                                context, CommandStyle.NETEASE.name,
                            )
                            syntaxTick++
                        }
                        Ui2Chip(
                            "国际新语法",
                            style == CommandStyle.INTERNATIONAL,
                        ) {
                            WorkshopPrefs.setSyntax(
                                context, CommandStyle.INTERNATIONAL.name,
                            )
                            syntaxTick++
                        }
                    }
                    Spacer(Modifier.height(12.dp))
                    Ui2PrimaryButton("打开 MC 工坊") {
                        onOpenWindow(Win2Kind.WORKSHOP)
                    }
                }
                var recordTick by remember { mutableIntStateOf(0) }
                val records = remember(recordTick) {
                    ExportHistoryStore.load(context)
                }
                Ui2Card(Modifier.fillMaxWidth().ui2Enter(1)) {
                    Ui2SectionHeader(
                        "02", "导出记录", "${records.size} 条",
                    )
                    Spacer(Modifier.height(8.dp))
                    for (record in records.take(8)) {
                        Text(
                            "${record.fileName} · ${record.kind}",
                            color = Win.TextMain, fontSize = 13.sp,
                            maxLines = 1, overflow = TextOverflow.Ellipsis,
                            modifier = Modifier.padding(vertical = 3.dp),
                        )
                    }
                    if (records.isNotEmpty()) {
                        Spacer(Modifier.height(8.dp))
                        Ui2GhostButton("清空记录", danger = true) {
                            ExportHistoryStore.clear(context)
                            recordTick++
                        }
                    }
                }
            }
            Ui2SettingsCat.ABOUT -> {
                Ui2Card(Modifier.fillMaxWidth().ui2Enter(0)) {
                    Ui2SectionHeader("01", "关于 MC音乐工坊")
                    Spacer(Modifier.height(8.dp))
                    Text(
                        "MIDI 播放 · 音符盒/SoundFont · MC 命令方块工坊。" +
                            "曲库 ${songs.size} 首。",
                        color = Win.TextDim, fontSize = 13.sp,
                    )
                    Spacer(Modifier.height(12.dp))
                    Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                        Ui2GhostButton("关于窗口") {
                            onOpenWindow(Win2Kind.ABOUT)
                        }
                        Ui2GhostButton("许可证") {
                            onOpenWindow(Win2Kind.LICENSE)
                        }
                    }
                }
                var logTick by remember { mutableIntStateOf(0) }
                val entries = remember(logTick) {
                    AppLog.entries().takeLast(60)
                }
                Ui2Card(Modifier.fillMaxWidth().ui2Enter(1)) {
                    Ui2SectionHeader(
                        "02", "诊断日志",
                        "${AppLog.entryCount} 条 · " +
                            "${AppLog.fileSizeBytes / 1024} KB",
                    )
                    Spacer(Modifier.height(10.dp))
                    Row(
                        Modifier.horizontalScroll(rememberScrollState()),
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        Ui2GhostButton("刷新") { logTick++ }
                        Ui2GhostButton("导出日志") {
                            scope.launch(Dispatchers.IO) {
                                val file = AppLog.exportFile(context)
                                withContext(Dispatchers.Main) {
                                    onShareFile(file, file.name)
                                }
                            }
                        }
                        Ui2GhostButton("清空", danger = true) {
                            AppLog.clear()
                            logTick++
                        }
                    }
                    Spacer(Modifier.height(10.dp))
                    Column(
                        Modifier.fillMaxWidth().heightIn(max = 300.dp)
                            .verticalScroll(rememberScrollState()),
                    ) {
                        for (line in entries) {
                            Text(line, color = Win.TextDim,
                                fontSize = 11.sp,
                                modifier = Modifier.padding(vertical = 2.dp))
                        }
                        if (entries.isEmpty()) {
                            Text("日志为空。", color = Win.TextDim,
                                fontSize = 12.sp)
                        }
                    }
                }
            }
        }
        Spacer(Modifier.height(8.dp))
    }
}
