package ci.kz.kotiya.midiplayer.ui2

import android.content.Context
import androidx.compose.animation.ExitTransition
import androidx.compose.animation.EnterTransition
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInHorizontally
import androidx.compose.animation.slideOutHorizontally
import androidx.compose.animation.togetherWith
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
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
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items as lazyItems
import androidx.compose.foundation.lazy.staggeredgrid.LazyVerticalStaggeredGrid
import androidx.compose.foundation.lazy.staggeredgrid.StaggeredGridCells
import androidx.compose.foundation.lazy.staggeredgrid.StaggeredGridItemSpan
import androidx.compose.foundation.rememberScrollState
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
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import ci.kz.kotiya.midiplayer.AppLog
import ci.kz.kotiya.midiplayer.DesktopStore
import ci.kz.kotiya.midiplayer.ExportHistoryStore
import ci.kz.kotiya.midiplayer.LibrarySyncStore
import ci.kz.kotiya.midiplayer.MidiEditorScreen
import ci.kz.kotiya.midiplayer.ParsedMidi
import ci.kz.kotiya.midiplayer.RepeatMode
import ci.kz.kotiya.midiplayer.SoundFontEntry
import ci.kz.kotiya.midiplayer.SoundMode
import ci.kz.kotiya.midiplayer.StorageCategory
import ci.kz.kotiya.midiplayer.StorageItem
import ci.kz.kotiya.midiplayer.StorageManager
import ci.kz.kotiya.midiplayer.MonetSuite
import ci.kz.kotiya.midiplayer.ThemeMode
import ci.kz.kotiya.midiplayer.Ui2AccentStore
import ci.kz.kotiya.midiplayer.hexColor
import ci.kz.kotiya.midiplayer.Win
import ci.kz.kotiya.midiplayer.WorkshopPrefs
import ci.kz.kotiya.midiplayer.core2.CoreLibrary
import ci.kz.kotiya.midiplayer.core2.CorePlayer
import ci.kz.kotiya.midiplayer.core2.CorePlayerState
import ci.kz.kotiya.midiplayer.core2.CoreTrack
import ci.kz.kotiya.midiplayer.ui2.shell.LocalPhoneForm
import ci.kz.kotiya.midiplayer.ui2.shell.ShellTokens
import ci.kz.kotiya.midiplayer.ui2.shell.Win2Kind
import ci.kz.kotiya.midiplayer.workshop.CommandStyle
import java.io.File
import kotlinx.collections.immutable.persistentListOf
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import ui.feice.mochi.basic.MochiBadge
import ui.feice.mochi.theme.MochiDefaults
import ui.feice.mochi.basic.MochiButton
import ui.feice.mochi.basic.MochiButtonStyle
import ui.feice.mochi.basic.MochiCheckbox
import ui.feice.mochi.basic.MochiCheckboxDefaults
import ui.feice.mochi.basic.MochiConfirmationDialog
import ui.feice.mochi.basic.MochiDialogAction
import ui.feice.mochi.basic.MochiDialogActionRole
import ui.feice.mochi.basic.MochiIconButton
import ui.feice.mochi.basic.MochiSurface
import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.sin
import kotlin.math.sqrt
import ui.feice.mochi.basic.MochiVerticalDivider
import ui.feice.mochi.shape.MochiRoundedRectangle

/**
 * UI2 编辑器 + 设置（安卓全重建路3）。
 * 编辑器挂现有 MidiEditorState 逻辑：dirty 黄标、草稿
 * 自动保存/恢复、导出真回执（onResult true 才清草稿）。
 * 设置分组卡：外观/播放/音色/窗口模块/文件存储/工坊/
 * 关于诊断；一屏一层玻璃，卡片实色。外围控件（分类卡/
 * 选择卡/迷你按钮/状态胶囊/返回钮/确认对话框）走 Mochi
 * 组件，开关/滑杆/按钮/chip 调用不变（Ui2Glass 内已换芯）；
 * 编辑器画布与卷帘保留 MidiEditorScreen 原实现。
 */

// ---------------- 编辑器 ----------------

@Composable
internal fun Ui2EditorPanel(
    parsed: ParsedMidi?,
    title: String,
    // 双解析降级/解析失败文案：parsed 为 null 且本项非空
    // 时明示原因，不装「未打开曲目」
    degradeReason: String? = null,
    onExportWithResult: (
        ByteArray, String, (Boolean) -> Unit,
    ) -> Unit,
    onClose: (() -> Unit)? = null,
    onGoLibrary: () -> Unit,
) {
    if (parsed == null) {
        Ui2EmptyPanel(degradeReason ?: "未打开曲目", onGoLibrary)
        return
    }
    var dirty by remember(parsed) { mutableStateOf(false) }
    // 编辑器本体（工具在 MidiEditorScreen 内），宽窄同一接线
    val editorBox: @Composable (Modifier) -> Unit = { mod ->
        // 编辑器外框：MochiSurface 换芯（原自绘 clip+
        // background+border）；画布与内边距原样。
        MochiSurface(
            modifier = mod,
            shape = Ui2CardShape,
            color = Ui2.CardFill,
            contentColor = Win.TextMain,
        ) {
        Box(Modifier.fillMaxSize().padding(8.dp)) {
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
    // 检查器栏：保存状态/草稿说明/真实操作，宽窗右侧分区
    val inspector: @Composable () -> Unit = {
        Ui2Card(Modifier.fillMaxWidth()) {
                Text(title, color = Win.TextMain, fontSize = 15.sp,
                    fontWeight = FontWeight.SemiBold, maxLines = 2,
                    overflow = TextOverflow.Ellipsis)
                Spacer(Modifier.height(8.dp))
                Text(
                    if (dirty) "未保存，草稿已自动保存" else "已保存",
                    color = if (dirty) {
                        if (Win.isDark) {
                            Color(0xFFE3B341)
                        } else {
                            Color(0xFF8A6D1F)
                        }
                    } else {
                        Win.TextDim
                    },
                    fontSize = 13.sp, fontWeight = FontWeight.Bold,
                )
                Spacer(Modifier.height(16.dp))
                if (onClose != null) {
                    Ui2PrimaryButton(
                        "关闭编辑器", Modifier.fillMaxWidth(),
                    ) { onClose() }
                    Spacer(Modifier.height(8.dp))
                }
                Ui2GhostButton("去曲库选一首", Modifier.fillMaxWidth()) {
                    onGoLibrary()
                }
        }
    }
    BoxWithConstraints(Modifier.fillMaxSize()) {
        val wide = maxWidth >= 760.dp
        Column(Modifier.fillMaxSize().padding(if (wide) 24.dp else 16.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                if (!wide) {
                    Text(
                        title, color = Win.TextMain, fontSize = 16.sp,
                        fontWeight = FontWeight.Bold, maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.weight(1f, fill = false),
                    )
                }
                Spacer(Modifier.weight(1f))
                if (dirty) {
                    // 未保存状态胶囊：MochiBadge 弹出/收回，
                    // 琥珀底白字保对比（原自绘胶囊同色）
                    MochiBadge(
                        text = "未保存",
                        color = Color(0xFF8A6D1F),
                        contentColor = Color.White,
                    )
                } else {
                    Text("已保存", color = Win.TextDim, fontSize = 12.sp)
                }
            }
            Spacer(Modifier.height(if (wide) 16.dp else 8.dp))
            if (wide) {
                // 宽窗：编辑区 + 右侧检查器分区
                Row(Modifier.weight(1f).fillMaxWidth()) {
                    editorBox(Modifier.weight(1f).fillMaxHeight())
                    Spacer(Modifier.width(16.dp))
                    Column(
                        Modifier.width(264.dp).fillMaxHeight()
                            .verticalScroll(rememberScrollState()),
                    ) { inspector() }
                }
            } else {
                editorBox(Modifier.weight(1f).fillMaxWidth())
            }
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
    onReplayOnboarding: () -> Unit = {},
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
        // 平板三栏：>=1024 分类轨 + 详情双列卡；560-1023 双栏
        val detailCols = if (maxWidth >= 1024.dp) 2 else 1
        val large = maxWidth >= 900.dp
        if (wide) {
            Row(Modifier.fillMaxSize()) {
                Ui2SettingsCats(
                    selected,
                    Modifier.width(if (large) 236.dp else 190.dp),
                    large = large,
                ) { selectedName = it.name }
                MochiVerticalDivider(
                    Modifier.fillMaxHeight(), color = Win.Border,
                )
                Box(Modifier.weight(1f)) {
                    Ui2SettingsDetail(
                        selected ?: Ui2SettingsCat.APPEARANCE,
                        columns = detailCols,
                        state, themeMode, onThemeModeChange,
                        followPlayhead, fullscreen, onToggleFollow,
                        onToggleFullscreen, onResetLayout, songs,
                        library, soundFonts, onOpenWindow,
                        onCloseWindow, syncStatus, onExportSync,
                        onImportSync, onShareFile,
                        onReplayOnboarding,
                    )
                }
            }
        } else if (selected != null) {
            Column(Modifier.fillMaxSize()) {
                Row(
                    Modifier.fillMaxWidth()
                        .padding(
                            horizontal = ShellTokens.PageMargin,
                            vertical = ShellTokens.TitleGap,
                        ),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    // 返回钮：Mochi 实色圆钮（正文不玻璃），触控区 48
                    MochiIconButton(
                        onClick = { selectedName = null },
                        modifier = Modifier.semantics {
                            contentDescription = "返回设置分类"
                        },
                        style = MochiButtonStyle.Tonal,
                        size = 48.dp,
                    ) {
                        Text("‹", color = Win.TextMain, fontSize = 20.sp,
                            fontWeight = FontWeight.Bold)
                    }
                    Spacer(Modifier.width(8.dp))
                    Text(selected.title, color = Win.TextMain,
                        fontSize = 18.sp, fontWeight = FontWeight.ExtraBold)
                }
                Box(Modifier.weight(1f)) {
                    Ui2SettingsDetail(
                        selected, columns = 1,
                        state, themeMode, onThemeModeChange,
                        followPlayhead, fullscreen, onToggleFollow,
                        onToggleFullscreen, onResetLayout, songs,
                        library, soundFonts, onOpenWindow,
                        onCloseWindow, syncStatus, onExportSync,
                        onImportSync, onShareFile,
                        onReplayOnboarding,
                    )
                }
            }
        } else {
            Ui2SettingsCats(
                selected, Modifier.fillMaxWidth(), navigates = true,
            ) {
                selectedName = it.name
            }
        }
    }
}

@Composable
private fun Ui2SettingsCats(
    selected: Ui2SettingsCat?,
    modifier: Modifier,
    large: Boolean = false,
    navigates: Boolean = false,
    onSelect: (Ui2SettingsCat) -> Unit,
) {
    Column(
        modifier.fillMaxHeight()
            .verticalScroll(rememberScrollState())
            // 手机分类模块组：页边 24 / 卡间 16；
            // 平板分类轨保持 16/8
            .padding(
                if (navigates) ShellTokens.PageMargin
                else 16.dp,
            ),
        verticalArrangement = Arrangement.spacedBy(
            if (navigates) ShellTokens.Gap else 8.dp,
        ),
    ) {
        for (cat in Ui2SettingsCat.entries) {
            val isSel = selected == cat
            // 分类选择卡：MochiSurface 按压高光+焦点环，
            // 选中底/字走 MochiDefaults 同源（不再自绘反色）
            MochiSurface(
                modifier = Modifier.fillMaxWidth().semantics {
                    stateDescription = if (isSel) "已选中" else "未选中"
                },
                shape = Ui2InnerShape,
                color = if (isSel) {
                    MochiDefaults.selectedIndicator()
                } else {
                    Ui2.CardFillSoft
                },
                contentColor = if (isSel) {
                    MochiDefaults.selectedContent(false)
                } else {
                    Win.TextMain
                },
                onClick = { onSelect(cat) },
            ) {
                Row(
                    Modifier.align(Alignment.Center).fillMaxWidth()
                        .padding(
                            horizontal = 16.dp,
                            vertical = if (large || navigates) {
                                16.dp
                            } else {
                                8.dp
                            },
                        ),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(
                        cat.title,
                        color = if (isSel) {
                            MochiDefaults.selectedContent(false)
                        } else {
                            Win.TextMain
                        },
                        fontSize = if (large) 15.sp else 14.sp,
                        fontWeight = if (isSel) {
                            FontWeight.Bold
                        } else {
                            FontWeight.Medium
                        },
                        modifier = Modifier.weight(1f),
                    )
                    if (navigates) {
                        Text(
                            "›",
                            color = if (isSel) {
                                MochiDefaults.selectedContent(false)
                            } else {
                                Win.TextDim
                            },
                            fontSize = 16.sp, fontWeight = FontWeight.Bold,
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun Ui2SettingsDetail(
    category: Ui2SettingsCat,
    columns: Int = 1,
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
    onReplayOnboarding: () -> Unit = {},
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val config = DesktopStore.config
    // 各分类状态提到网格外：瀑布流内容区不是 composable
    // 上下文，remember/collectAsState 必须在这里。
    var hiddenKinds by remember {
        mutableStateOf(loadUi2HiddenKinds(context))
    }
    var fileStatus by remember { mutableStateOf<String?>(null) }
    var fileStatusError by remember { mutableStateOf(false) }
    // 同步状态损坏闸门：进文件页时查，恢复/重置后复查；
    // 闸门下导出/导入暂停并给恢复入口，不让用户撞报错
    var corruptGate by remember {
        mutableStateOf(
            LibrarySyncStore.isCorruptGateActive(context),
        )
    }
    var gateStatus by remember { mutableStateOf<String?>(null) }
    var gateStatusError by remember { mutableStateOf(false) }
    var gateBusy by remember { mutableStateOf(false) }
    var confirmGateReset by remember { mutableStateOf(false) }
    val trash by library.trash.collectAsState()
    val displayNames by library.displayTitles.collectAsState()
    LaunchedEffect(library, category) {
        if (category == Ui2SettingsCat.FILES) {
            corruptGate =
                LibrarySyncStore.isCorruptGateActive(context)
            withContext(Dispatchers.IO) { library.trashFiles() }
        }
    }
    var syntaxTick by remember { mutableIntStateOf(0) }
    val style = remember(syntaxTick) {
        CommandStyle.entries.firstOrNull {
            it.name == WorkshopPrefs.styleName(context)
        } ?: CommandStyle.NETEASE
    }
    var recordTick by remember { mutableIntStateOf(0) }
    val records = remember(recordTick) {
        ExportHistoryStore.load(context)
    }
    var logTick by remember { mutableIntStateOf(0) }
    val entries = remember(logTick) {
        AppLog.entries().takeLast(60)
    }
    var storageItems by remember {
        mutableStateOf<List<StorageItem>>(emptyList())
    }
    var storageSelected by remember {
        mutableStateOf(
            StorageCategory.entries
                .filter { it.defaultSelected }.toSet())
    }
    var storageBusy by remember { mutableStateOf(false) }
    var confirmClearStorage by remember { mutableStateOf(false) }
    var confirmEmptyTrash by remember { mutableStateOf(false) }
    LaunchedEffect(category) {
        if (category == Ui2SettingsCat.FILES) {
            storageItems = withContext(Dispatchers.IO) {
                StorageManager.scan(context)
            }
        }
    }
    val storageSelectedBytes = storageItems
        .filter { it.category in storageSelected }
        .sumOf { it.bytes }
    // 清空回收站是真删文件不可恢复，先确认再删
    MochiConfirmationDialog(
        visible = confirmEmptyTrash,
        onDismissRequest = { confirmEmptyTrash = false },
        title = "清空回收站？",
        message = "将永久删除回收站里的 ${trash.size} 个文件，" +
            "删除后不能恢复。",
        actions = persistentListOf(
            MochiDialogAction(
                label = "清空回收站",
                role = MochiDialogActionRole.Destructive,
                enabled = trash.isNotEmpty(),
                onClick = {
                    scope.launch(Dispatchers.IO) {
                        val removed = library.emptyTrash()
                        withContext(Dispatchers.Main) {
                            fileStatus =
                                "已清空回收站（$removed 个文件）"
                            fileStatusError = false
                        }
                    }
                },
            ),
            MochiDialogAction(
                label = "取消",
                role = MochiDialogActionRole.Cancel,
            ),
        ),
    )
    MochiConfirmationDialog(
        visible = confirmClearStorage,
        onDismissRequest = { confirmClearStorage = false },
        title = "清理所选缓存？",
        message = "将清理：" + storageItems
            .filter { it.category in storageSelected }
            .joinToString("、") { it.category.title } +
            "，可释放约 " +
            StorageManager.formatBytes(storageSelectedBytes) +
            "。曲库歌曲、用户存档、自定义封面、" +
            "导入的音色不会删除。",
        actions = persistentListOf(
            MochiDialogAction(
                label = "清理",
                role = MochiDialogActionRole.Destructive,
                enabled = !storageBusy &&
                    storageSelectedBytes > 0,
                onClick = {
                    val selected = storageSelected
                    storageBusy = true
                    scope.launch {
                        val freed = withContext(Dispatchers.IO) {
                            StorageManager.clear(context, selected)
                        }
                        if (StorageCategory.EXPORT_RECORDS
                            in selected) recordTick++
                        if (StorageCategory.LOGS in selected) {
                            logTick++
                        }
                        storageItems =
                            withContext(Dispatchers.IO) {
                                StorageManager.scan(context)
                            }
                        storageBusy = false
                        fileStatus = "已清理，释放 " +
                            StorageManager.formatBytes(freed)
                        fileStatusError = false
                    }
                },
            ),
            MochiDialogAction(
                label = "取消",
                role = MochiDialogActionRole.Cancel,
            ),
        ),
    )
    // 同步重置确认：Mochi 玻璃确认框（危险红字/点外取消/
    // 预见式返回），确认逻辑与原 AlertDialog 逐字一致；
    // 点了先执行 onClick 再回调 onDismissRequest 关框。
    MochiConfirmationDialog(
        visible = confirmGateReset,
        onDismissRequest = { confirmGateReset = false },
        title = "确认重置同步状态？",
        message = "将清掉本机同步歌单条目与删除记录" +
            "（收藏/音色/播放记忆/别名不受影响，" +
            "导出时会自动重新生成）。已删条目可能" +
            "被旧同步包带回，重置后首次导入请核对。" +
            "损坏原文会先备份。",
        actions = persistentListOf(
            MochiDialogAction(
                label = "确认重置",
                role = MochiDialogActionRole.Destructive,
                enabled = !gateBusy,
                onClick = {
                    gateBusy = true
                    gateStatus = null
                    scope.launch {
                        try {
                            withContext(Dispatchers.IO) {
                                LibrarySyncStore
                                    .confirmResetCorruptState(context)
                            }
                            corruptGate = LibrarySyncStore
                                .isCorruptGateActive(context)
                            gateStatus =
                                "同步状态已重置，闸门已解除，" +
                                    "可以重新导出/导入；" +
                                    "首次导入请核对已删条目" +
                                    "是否被带回。"
                            gateStatusError = false
                        } catch (e: Exception) {
                            corruptGate = LibrarySyncStore
                                .isCorruptGateActive(context)
                            gateStatus =
                                "确认重置失败：" +
                                    (e.message ?: "未知错误") +
                                    "。闸门仍在，请重试。"
                            gateStatusError = true
                        } finally {
                            gateBusy = false
                        }
                    }
                },
            ),
            MochiDialogAction(
                label = "取消",
                role = MochiDialogActionRole.Cancel,
            ),
        ),
    )
    // 瀑布流自适应网格：列数按详情实际宽算（格 >=320dp），
    // 卡高各算各的紧贴排布。旧 FlowRow 按行取最高卡，
    // 短卡下方整块留空、宽窗也只有固定两列，浪费空间。
    // 分类切换按侧栏顺序横滑：选下面的分类内容从右进、
    // 选上面的从左进，不再瞬间互换。
    val motion = ui2MotionEnabled()
    AnimatedContent(
        targetState = category,
        modifier = Modifier.fillMaxSize(),
        transitionSpec = {
            if (!motion) {
                EnterTransition.None togetherWith
                    ExitTransition.None
            } else {
            val dir = if (targetState.ordinal > initialState.ordinal) {
                1
            } else {
                -1
            }
            (fadeIn(tween(200)) + slideInHorizontally(
                spring(dampingRatio = 0.9f, stiffness = 380f),
            ) { dir * it / 16 }) togetherWith
                (fadeOut(tween(150)) + slideOutHorizontally(
                    spring(dampingRatio = 0.95f, stiffness = 520f),
                ) { -dir * it / 16 })
            }
        },
        label = "settingsCategory",
    ) { cat ->
    val phoneForm = LocalPhoneForm.current
    LazyVerticalStaggeredGrid(
        columns = StaggeredGridCells.Adaptive(320.dp),
        modifier = Modifier.fillMaxSize()
            // 手机模块组页边 24；平板窄窗单列保持 16
            .padding(
                if (columns >= 2 || phoneForm) {
                    ShellTokens.PageMargin
                } else {
                    16.dp
                },
            ),
        horizontalArrangement = Arrangement.spacedBy(16.dp),
        verticalItemSpacing = 16.dp,
    ) {
        when (cat) {
            Ui2SettingsCat.APPEARANCE -> {
                item { Ui2Card(Modifier.fillMaxWidth()) {
                    Ui2SectionHeader("01", "深浅模式")
                    Spacer(Modifier.height(8.dp))
                    Ui2SetThemeGrid(themeMode) { onThemeModeChange(it) }
                    Spacer(Modifier.height(16.dp))
                    Ui2SetAccentSection()
                } }
                item { Ui2Card(Modifier.fillMaxWidth()) {
                    Ui2SectionHeader("02", "窗口模糊")
                    Spacer(Modifier.height(8.dp))
                    var blurLocal by remember(config.blurPercent) {
                        mutableFloatStateOf(config.blurPercent)
                    }
                    Ui2SliderRow(
                        "模糊强度", "${blurLocal.toInt()}%",
                        blurLocal, 0f..100f,
                        onValueChange = {
                            blurLocal = it
                            DesktopStore.setBlurPercent(
                                it, persist = false,
                            )
                        },
                        onValueChangeFinished = {
                            DesktopStore.setBlurPercent(blurLocal)
                        },
                    )
                    Ui2SetBlurPreview(blurLocal)
                    Spacer(Modifier.height(8.dp))
                    Row(
                        Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        Ui2SetBlurPreset(
                            "0%", 0f, config.blurPercent == 0f,
                            Modifier.weight(1f),
                        ) { DesktopStore.setBlurPercent(0f) }
                        Ui2SetBlurPreset(
                            "25%", Ui2BlurPercent,
                            config.blurPercent == Ui2BlurPercent,
                            Modifier.weight(1f),
                        ) { ui2EnsureBlur25() }
                    }
                    Spacer(Modifier.height(8.dp))
                    Ui2SwitchRow(
                        "优雅动画", null, config.elegantMotion,
                    ) { DesktopStore.setElegantMotion(it) }
                    Ui2SwitchRow(
                        "桌面图标", null, config.showIcons,
                    ) { DesktopStore.setShowIcons(it) }
                    Ui2SwitchRow(
                        "桌面小部件", null, config.showWidget,
                    ) { DesktopStore.setShowWidget(it) }
                } }
                item { Ui2Card(Modifier.fillMaxWidth()) {
                    Ui2SectionHeader("03", "窗口")
                    Spacer(Modifier.height(8.dp))
                    Ui2SwitchRow("全屏", null, fullscreen) {
                        onToggleFullscreen()
                    }
                    Spacer(Modifier.height(8.dp))
                    Ui2GhostButton("重置窗口布局") { onResetLayout() }
                } }
                // 桌面壁纸（相册选图/模糊/压暗/恢复默认，
                // 实现见 Ui2Wallpaper.kt）
                item { Ui2WallpaperSettingsCard(Modifier.fillMaxWidth()) }
            }
            Ui2SettingsCat.PLAYBACK -> {
                item { Ui2Card(Modifier.fillMaxWidth()) {
                    Ui2SectionHeader("01", "播放")
                    Spacer(Modifier.height(8.dp))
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
                    Spacer(Modifier.height(8.dp))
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
                            color = Win.TextMain, fontSize = 15.sp,
                            fontWeight = FontWeight.SemiBold,
                            modifier = Modifier.weight(1f))
                        Ui2GhostButton("−", repeatable = true) {
                            CorePlayer.setTranspose(state.transpose - 1)
                        }
                        Spacer(Modifier.width(8.dp))
                        Ui2GhostButton("+", repeatable = true) {
                            CorePlayer.setTranspose(state.transpose + 1)
                        }
                        Spacer(Modifier.width(8.dp))
                        Ui2GhostButton("归零") {
                            CorePlayer.setTranspose(0)
                        }
                    }
                    Ui2SwitchRow(
                        "练习提速", "AB 循环每圈 +0.05，上限 1.5×",
                        state.practiceSpeedUp,
                    ) { CorePlayer.setPracticeSpeedUp(it) }
                } }
                item { Ui2Card(Modifier.fillMaxWidth()) {
                    Ui2SectionHeader(
                        "02", "睡眠定时",
                        state.sleepMinutes?.let { "剩 $it 分钟" } ?: "未开",
                    )
                    Spacer(Modifier.height(8.dp))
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
                } }
            }
            Ui2SettingsCat.SOUND -> {
                item { Ui2Card(Modifier.fillMaxWidth()) {
                    Ui2SectionHeader("01", "音色模式")
                    Spacer(Modifier.height(8.dp))
                    Ui2SetSoundModeGrid(state.soundMode) {
                        CorePlayer.setSoundMode(it)
                    }
                    if (state.soundFontLoading) {
                        Spacer(Modifier.height(8.dp))
                        Text("音色库加载中…", color = Win.TextDim,
                            fontSize = 12.sp)
                    }
                } }
                item { Ui2Card(Modifier.fillMaxWidth()) {
                    Ui2SectionHeader(
                        "02", "音色库", "当前 ${state.soundFontName}",
                    )
                    Spacer(Modifier.height(8.dp))
                    if (soundFonts.isEmpty()) {
                        Text("暂无条目，内置音色可用。",
                            color = Win.TextDim, fontSize = 13.sp)
                    }
                    for (entry in soundFonts) {
                        Row(
                            Modifier.fillMaxWidth().padding(vertical = 8.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Ui2SetWaveBadge(
                                entry.name.hashCode(),
                                entry.id == state.soundFontId &&
                                    state.soundMode == SoundMode.REAL,
                            )
                            Spacer(Modifier.width(8.dp))
                            Column(Modifier.weight(1f)) {
                                Text(entry.name, color = Win.TextMain,
                                    fontSize = 15.sp,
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
                } }
            }
            Ui2SettingsCat.MODULES -> {
                // 模块网格整行跨列，防窄列挤压
                item(span = StaggeredGridItemSpan.FullLine) {
                    Ui2Card(Modifier.fillMaxWidth()) {
                    Ui2SectionHeader("01", "窗口与模块")
                    Spacer(Modifier.height(8.dp))
                    Ui2SetModuleGrid(
                        hiddenKinds = hiddenKinds,
                        onToggleHidden = { kind ->
                            hiddenKinds = if (kind.name in hiddenKinds) {
                                hiddenKinds - kind.name
                            } else {
                                hiddenKinds + kind.name
                            }
                            saveUi2HiddenKinds(context, hiddenKinds)
                        },
                        onOpen = { kind ->
                            if (kind.name in hiddenKinds) {
                                hiddenKinds = hiddenKinds - kind.name
                                saveUi2HiddenKinds(context, hiddenKinds)
                            }
                            onOpenWindow(kind)
                        },
                        onClose = { kind -> onCloseWindow(kind) },
                    )
                    Spacer(Modifier.height(8.dp))
                    Ui2GhostButton("恢复默认桌面") {
                        DesktopStore.resetDesktop()
                        hiddenKinds = emptySet()
                        saveUi2HiddenKinds(context, hiddenKinds)
                    }
                    }
                }
            }
            Ui2SettingsCat.FILES -> {
                fileStatus?.let {
                    item(span = StaggeredGridItemSpan.FullLine) {
                        Ui2StatusLine(it, fileStatusError)
                    }
                }
                item { Ui2Card(Modifier.fillMaxWidth()) {
                    Ui2SectionHeader(
                        "01", "曲库文件", "${songs.size} 首",
                    )
                    Spacer(Modifier.height(8.dp))
                    // 懒加载：曲库无上限，旧版限高
                    // verticalScroll 全量组合每首。改
                    // LazyColumn 只组合可见行，高按行数
                    // 估（行约 52+间距 8）封顶原 260。
                    LazyColumn(
                        Modifier.fillMaxWidth().height(
                            minOf(
                                260.dp,
                                (songs.size * 60 - 8)
                                    .coerceAtLeast(24).dp,
                            ),
                        ),
                        verticalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        lazyItems(songs, key = { it.id }) { track ->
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
                                        fontSize = 15.sp,
                                        fontWeight = FontWeight.SemiBold,
                                        maxLines = 1,
                                        overflow = TextOverflow.Ellipsis,
                                    )
                                    Text(
                                        track.subtitleFor(
                                            displayNames[track.id]
                                                ?: CoreLibrary
                                                    .stripHashPrefix(
                                                        track.title)
                                                ?: "未命名曲目"),
                                        color = Win.TextDim, fontSize = 12.sp,
                                        maxLines = 1,
                                        overflow = androidx.compose.ui
                                            .text.style.TextOverflow
                                            .Ellipsis)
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
                            item {
                            Text("曲库为空。", color = Win.TextDim,
                                fontSize = 13.sp)
                            }
                        }
                    }
                } }
                item { Ui2Card(Modifier.fillMaxWidth()) {
                    Ui2SectionHeader(
                        "02", "回收站", "${trash.size} 个文件",
                    )
                    Spacer(Modifier.height(8.dp))
                    // 懒加载：回收站无上限，旧版整卡全量
                    // 组合。改限高 LazyColumn 只组合可见行。
                    LazyColumn(
                        Modifier.fillMaxWidth().height(
                            minOf(
                                260.dp,
                                (trash.size * 52)
                                    .coerceAtLeast(0).dp,
                            ),
                        ),
                    ) {
                    lazyItems(trash, key = { it.path }) { file ->
                        Row(
                            Modifier.fillMaxWidth().padding(vertical = 4.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Text(
                                library.trashTitle(file),
                                color = Win.TextMain, fontSize = 15.sp,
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
                    }
                    if (trash.isNotEmpty()) {
                        Spacer(Modifier.height(8.dp))
                        Ui2GhostButton("清空回收站", danger = true) {
                            confirmEmptyTrash = true
                        }
                    }
                } }
                item { Ui2Card(Modifier.fillMaxWidth()) {
                    Ui2SectionHeader("03", "同步包")
                    Spacer(Modifier.height(8.dp))
                    if (corruptGate) {
                        Text(
                            "本机同步状态已损坏（原文已备份），" +
                                "为防删除记录丢失导致已删内容复活、" +
                                "空状态覆盖另一台设备，导出/导入" +
                                "已暂停。先从备份恢复，或确认重置" +
                                "后再同步。",
                            color = Win.TextDim, fontSize = 13.sp,
                        )
                        Spacer(Modifier.height(8.dp))
                        Row(
                            horizontalArrangement =
                                Arrangement.spacedBy(8.dp),
                        ) {
                            Ui2PrimaryButton(
                                "从备份恢复",
                                enabled = !gateBusy,
                            ) {
                                gateBusy = true
                                gateStatus = null
                                scope.launch {
                                    try {
                                        withContext(Dispatchers.IO) {
                                            LibrarySyncStore
                                                .recoverFromBackup(
                                                    context,
                                                )
                                        }
                                        corruptGate = LibrarySyncStore
                                            .isCorruptGateActive(
                                                context,
                                            )
                                        gateStatus =
                                            "已从备份恢复同步状态，" +
                                                "闸门已解除，可以" +
                                                "重新导出/导入。"
                                        gateStatusError = false
                                    } catch (e: Exception) {
                                        corruptGate = LibrarySyncStore
                                            .isCorruptGateActive(
                                                context,
                                            )
                                        gateStatus =
                                            "从备份恢复失败：" +
                                                (e.message
                                                    ?: "未知错误") +
                                                "。闸门仍在，" +
                                                "可确认重置。"
                                        gateStatusError = true
                                    } finally {
                                        gateBusy = false
                                    }
                                }
                            }
                            Ui2GhostButton(
                                "确认重置",
                                enabled = !gateBusy,
                                danger = true,
                            ) { confirmGateReset = true }
                        }
                        Spacer(Modifier.height(8.dp))
                    }
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        Ui2PrimaryButton(
                            "导出同步包",
                            enabled = !corruptGate && !gateBusy,
                        ) { onExportSync() }
                        Ui2GhostButton(
                            "导入合并",
                            enabled = !corruptGate && !gateBusy,
                        ) { onImportSync() }
                    }
                    gateStatus?.let {
                        Spacer(Modifier.height(8.dp))
                        Ui2StatusLine(it, gateStatusError)
                    }
                    if (syncStatus.isNotBlank()) {
                        Spacer(Modifier.height(8.dp))
                        Ui2StatusLine(syncStatus)
                    }
                } }
                item(span = StaggeredGridItemSpan.FullLine) {
                    Ui2Card(Modifier.fillMaxWidth()) {
                    Ui2SectionHeader(
                        "04", "管理空间",
                        StorageManager.formatBytes(
                            storageItems.sumOf { it.bytes }),
                    )
                    Spacer(Modifier.height(8.dp))
                    Text(
                        "勾选要清理的缓存。曲库歌曲、" +
                            "用户存档、自定义封面、" +
                            "导入的音色不会删除。",
                        color = Win.TextDim, fontSize = 12.sp,
                    )
                    Spacer(Modifier.height(8.dp))
                    if (storageItems.isEmpty()) {
                        Text("正在计算占用…",
                            color = Win.TextDim, fontSize = 13.sp)
                    }
                    for (item in storageItems) {
                        Row(
                            Modifier.fillMaxWidth()
                                .padding(vertical = 4.dp),
                            verticalAlignment =
                                Alignment.CenterVertically,
                        ) {
                            MochiCheckbox(
                                checked = item.category
                                    in storageSelected,
                                onCheckedChange = { checked ->
                                    storageSelected = if (checked) {
                                        storageSelected +
                                            item.category
                                    } else {
                                        storageSelected -
                                            item.category
                                    }
                                },
                                enabled = item.bytes > 0 &&
                                    !storageBusy,
                                colors =
                                    MochiCheckboxDefaults.colors(
                                        checked = Win.AccentBright,
                                        ring = Win.TextDim,
                                    ),
                            )
                            Spacer(Modifier.width(8.dp))
                            Column(Modifier.weight(1f)) {
                                Text(item.category.title,
                                    color = Win.TextMain,
                                    fontSize = 15.sp,
                                    fontWeight =
                                        FontWeight.SemiBold)
                                Text(item.category.detail,
                                    color = Win.TextDim,
                                    fontSize = 12.sp)
                            }
                            Text(
                                StorageManager.formatBytes(
                                    item.bytes),
                                color = Win.TextDim,
                                fontSize = 13.sp,
                            )
                        }
                    }
                    Spacer(Modifier.height(8.dp))
                    Row(
                        verticalAlignment =
                            Alignment.CenterVertically,
                    ) {
                        Text(
                            "已选可释放 " +
                                StorageManager.formatBytes(
                                    storageSelectedBytes),
                            color = Win.TextMain, fontSize = 13.sp,
                            fontWeight = FontWeight.SemiBold,
                            modifier = Modifier.weight(1f),
                        )
                        Ui2GhostButton(
                            if (storageBusy) "清理中…"
                            else "一键清理",
                            enabled = storageSelectedBytes > 0 &&
                                !storageBusy,
                            danger = true,
                        ) { confirmClearStorage = true }
                    }
                    }
                }
            }
            Ui2SettingsCat.WORKSHOP -> {
                item { Ui2Card(Modifier.fillMaxWidth()) {
                    Ui2SectionHeader("01", "工坊默认语法")
                    Spacer(Modifier.height(8.dp))
                    Ui2SetSyntaxGrid(style) { next ->
                        WorkshopPrefs.setSyntax(context, next.name)
                        syntaxTick++
                    }
                    Spacer(Modifier.height(16.dp))
                    Ui2PrimaryButton("打开 MC 工坊") {
                        onOpenWindow(Win2Kind.WORKSHOP)
                    }
                } }
                item { Ui2Card(Modifier.fillMaxWidth()) {
                    Ui2SectionHeader(
                        "02", "导出记录", "${records.size} 条",
                    )
                    Spacer(Modifier.height(8.dp))
                    for (record in records.take(8)) {
                        Text(
                            "${record.fileName} · ${record.kind}",
                            color = Win.TextMain, fontSize = 13.sp,
                            maxLines = 1, overflow = TextOverflow.Ellipsis,
                            modifier = Modifier.padding(vertical = 4.dp),
                        )
                    }
                    if (records.size > 8) {
                        Text(
                            "只显示最近 8 条，另有 ${records.size - 8} 条",
                            color = Win.TextDim, fontSize = 12.sp,
                            modifier = Modifier.padding(vertical = 4.dp),
                        )
                    }
                    if (records.isNotEmpty()) {
                        Spacer(Modifier.height(8.dp))
                        Ui2GhostButton("清空记录", danger = true) {
                            ExportHistoryStore.clear(context)
                            recordTick++
                        }
                    }
                } }
            }
            Ui2SettingsCat.ABOUT -> {
                item { Ui2Card(Modifier.fillMaxWidth()) {
                    Ui2SectionHeader("01", "关于 MC音乐工坊")
                    Spacer(Modifier.height(8.dp))
                    Text(
                        "曲库 ${songs.size} 首",
                        color = Win.TextDim, fontSize = 13.sp,
                    )
                    Spacer(Modifier.height(16.dp))
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        Ui2GhostButton("关于窗口") {
                            onOpenWindow(Win2Kind.ABOUT)
                        }
                        Ui2GhostButton("许可证") {
                            onOpenWindow(Win2Kind.LICENSE)
                        }
                        Ui2GhostButton("重新观看开屏引导") {
                            onReplayOnboarding()
                        }
                    }
                } }
                item { Ui2Card(Modifier.fillMaxWidth()) {
                    Ui2SectionHeader(
                        "02", "诊断日志",
                        "${AppLog.entryCount} 条 · " +
                            "${AppLog.fileSizeBytes / 1024} KB",
                    )
                    Spacer(Modifier.height(8.dp))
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
                    Spacer(Modifier.height(8.dp))
                    // 懒加载：日志环形缓冲上限 500 条，旧版
                    // 限高 verticalScroll 全量组合。改
                    // LazyColumn 只组合可见行，封顶原 300。
                    LazyColumn(
                        Modifier.fillMaxWidth().height(
                            minOf(
                                300.dp,
                                (entries.size * 24)
                                    .coerceAtLeast(24).dp,
                            ),
                        ),
                    ) {
                        lazyItems(
                            entries.withIndex().toList(),
                            key = { it.index },
                        ) { (_, line) ->
                            Text(line, color = Win.TextDim,
                                fontSize = 11.sp,
                                modifier = Modifier.padding(vertical = 4.dp))
                        }
                        if (entries.isEmpty()) {
                            item {
                            Text("日志为空。", color = Win.TextDim,
                                fontSize = 12.sp)
                            }
                        }
                    }
                } }
            }
        }
    }
    }
}

// ---------------- 可视化选择组件（程序化 Canvas，无外部素材） ----------------

/** 设置选择卡：MochiSurface 按压高光，选中强调描边 2dp +
 *  右上 MochiBadge 勾，未选柔和卡底。描边走内层叠层，
 *  不被 Surface 底色盖住；叠层无指针输入，不挡内层按钮。 */
@Composable
private fun Ui2SetPickCard(
    selected: Boolean,
    modifier: Modifier = Modifier,
    onClick: () -> Unit,
    content: @Composable () -> Unit,
) {
    MochiSurface(
        modifier = modifier.semantics {
            stateDescription = if (selected) "已选中" else "未选中"
        },
        shape = Ui2InnerShape,
        color = if (selected) {
            MochiDefaults.selectedIndicator()
        } else {
            Ui2.CardFillSoft
        },
        contentColor = if (selected) {
            MochiDefaults.selectedContent(false)
        } else {
            Win.TextMain
        },
        onClick = onClick,
    ) {
        Column(
            Modifier.fillMaxWidth().padding(8.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
        ) { content() }
        Box(
            // 选中指示环保留（未选零描边，非装饰边）
            Modifier.matchParentSize().border(
                if (selected) 2.dp else 0.dp,
                if (selected) Ui2.Accent else Color.Transparent,
                Ui2InnerShape,
            ),
        )
        if (selected) {
            MochiBadge(
                text = "✓",
                modifier = Modifier.align(Alignment.TopEnd)
                    .padding(4.dp),
                // 强调底配勾：非 mono 白勾同旧，mono
                // 深强调 E8E8E8 上白勾会糊、换配字色
                color = Win.Accent,
                contentColor = Ui2AccentStore.monoOr(
                    Color.White, Win.OnAccent,
                ),
            )
        }
    }
}

/**
 * 莫奈套装 + 自定义色（外观区，与 iOS 设置同套同名）：
 * 七套点选整套生效（强调/次强调/底色倾向，写
 * Ui2AccentStore 即时生效并持久化）；自定义在套装
 * 之外，色相/饱和/明度三滑杆选种子色，生效值经
 * AccentContrast 钳制保双模式 AA、底色不动。
 * 色块一律圆角方形（禁圆点装饰），热区 ≥48。
 */
@Composable
private fun Ui2SetAccentSection() {
    val accentID = Ui2AccentStore.accentID
    Row(
        Modifier.fillMaxWidth(),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(
            "外观套装", color = Win.TextMain, fontSize = 15.sp,
            fontWeight = FontWeight.SemiBold,
            modifier = Modifier.weight(1f),
        )
        if (accentID != MonetSuite.fallback.id) {
            Ui2Chip("恢复默认", selected = false) {
                Ui2AccentStore.reset()
            }
        }
    }
    Spacer(Modifier.height(8.dp))
    for (rowSuites in MonetSuite.all.chunked(2)) {
        Row(
            Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.spacedBy(16.dp),
        ) {
            for (suite in rowSuites) {
                Ui2SetSuiteCard(
                    suite,
                    selected = accentID == suite.id,
                    modifier = Modifier.weight(1f),
                ) { Ui2AccentStore.select(suite.id) }
            }
            if (rowSuites.size == 1) {
                Spacer(Modifier.weight(1f))
            }
        }
        Spacer(Modifier.height(16.dp))
    }
    Ui2SetCustomColor()
}

@Composable
private fun Ui2SetSuiteCard(
    suite: MonetSuite,
    selected: Boolean,
    modifier: Modifier = Modifier,
    onClick: () -> Unit,
) {
    val swatches = listOf(
        hexColor(
            if (Win.isDark) {
                suite.accentDarkHex
            } else {
                suite.accentLightHex
            },
        ),
        hexColor(
            if (Win.isDark) {
                suite.secondaryDarkHex
            } else {
                suite.secondaryLightHex
            },
        ),
        hexColor(
            if (Win.isDark) {
                suite.canvasDarkHex
            } else {
                suite.canvasLightHex
            },
        ),
    )
    // 选中环走背景内衬（.border 只许既有选中环，
    // preflight 上限 8 处，本卡不新增描边）
    Box(
        modifier
            .clip(Ui2InnerShape)
            .background(
                if (selected) Win.Accent else Color.Transparent,
            )
            .padding(if (selected) 2.dp else 0.dp),
    ) {
    MochiSurface(
        modifier = Modifier
            .fillMaxWidth()
            .heightIn(min = 56.dp)
            .semantics {
                contentDescription = "外观套装 ${suite.name}"
                stateDescription = if (selected) {
                    "已选中"
                } else {
                    "未选中"
                }
            },
        shape = Ui2InnerShape,
        color = Ui2.CardFillSoft,
        contentColor = Win.TextMain,
        onClick = onClick,
    ) {
        Column(
            Modifier.fillMaxWidth().padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Row(
                horizontalArrangement =
                    Arrangement.spacedBy(8.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                for (color in swatches) {
                    // 色块轮廓靠内衬色阶（不新增 .border）
                    Box(
                        Modifier.size(24.dp)
                            .clip(MochiRoundedRectangle(8.dp))
                            .background(Win.Border),
                        contentAlignment = Alignment.Center,
                    ) {
                        Box(
                            Modifier.size(22.dp)
                                .clip(
                                    MochiRoundedRectangle(7.dp),
                                )
                                .background(color),
                        )
                    }
                }
                Spacer(Modifier.weight(1f))
                if (selected) {
                    Box(
                        Modifier.size(24.dp)
                            .clip(MochiRoundedRectangle(7.dp))
                            .background(Win.Accent),
                        contentAlignment = Alignment.Center,
                    ) {
                        Text(
                            "✓", color = Win.OnAccent,
                            fontSize = 11.sp,
                            fontWeight = FontWeight.Bold,
                        )
                    }
                }
            }
            Text(
                suite.name, color = Win.TextMain,
                fontSize = 15.sp,
                fontWeight = if (selected) {
                    FontWeight.Bold
                } else {
                    FontWeight.Medium
                },
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
    }
    }
}

/** 自定义颜色：HSV 三滑杆（现有 Ui2SliderRow 口径，
 * 不引新依赖）；拖动即切到自定义并持久化，种子色
 * 过浅/过深由 AccentContrast 钳制生效值。 */
@Composable
private fun Ui2SetCustomColor() {
    val selected = Ui2AccentStore.isCustom
    val hsv = remember {
        FloatArray(3).also {
            android.graphics.Color.colorToHSV(
                0xFF000000.toInt() or Ui2AccentStore.customHex,
                it,
            )
        }
    }
    var hue by remember { mutableFloatStateOf(hsv[0]) }
    var saturation by remember { mutableFloatStateOf(hsv[1]) }
    var value by remember { mutableFloatStateOf(hsv[2]) }
    fun applyCustom() {
        val argb = android.graphics.Color.HSVToColor(
            floatArrayOf(hue, saturation, value),
        )
        Ui2AccentStore.setCustom(argb and 0xFFFFFF)
    }
    Box(
        Modifier.fillMaxWidth()
            .clip(Ui2InnerShape)
            .background(
                if (selected) Win.Accent else Color.Transparent,
            )
            .padding(if (selected) 2.dp else 0.dp),
    ) {
    Row(
        Modifier.fillMaxWidth()
            .heightIn(min = 56.dp)
            .clip(Ui2InnerShape)
            .background(Ui2.CardFillSoft)
            .padding(16.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Box(
            Modifier.size(24.dp)
                .clip(MochiRoundedRectangle(8.dp))
                .background(Win.Border),
            contentAlignment = Alignment.Center,
        ) {
            Box(
                Modifier.size(22.dp)
                    .clip(MochiRoundedRectangle(7.dp))
                    .background(
                        hexColor(Ui2AccentStore.customHex),
                    ),
            )
        }
        Spacer(Modifier.width(12.dp))
        Column(Modifier.weight(1f)) {
            Text(
                "自定义颜色", color = Win.TextMain,
                fontSize = 15.sp,
                fontWeight = if (selected) {
                    FontWeight.Bold
                } else {
                    FontWeight.Medium
                },
            )
            Text(
                if (selected) "使用中" else "只换强调色",
                color = Win.TextDim, fontSize = 12.sp,
            )
        }
        if (!selected) {
            Ui2Chip("使用", selected = false) {
                Ui2AccentStore.setCustom(
                    Ui2AccentStore.customHex,
                )
            }
        }
    }
    }
    Ui2SliderRow(
        "色相", "${hue.toInt()}°", hue, 0f..360f,
    ) { hue = it; applyCustom() }
    Ui2SliderRow(
        "饱和", "${(saturation * 100).toInt()}%",
        saturation, 0f..1f,
    ) { saturation = it; applyCustom() }
    Ui2SliderRow(
        "明度", "${(value * 100).toInt()}%", value, 0f..1f,
    ) { value = it; applyCustom() }
}

/** 主题小窗预览：浅/深实窗，跟随系统左右拼窗。 */
@Composable
private fun Ui2SetThemePreview(mode: ThemeMode, modifier: Modifier) {
    Canvas(modifier) {
        val w = size.width
        val h = size.height
        val radius = CornerRadius(14f, 14f)
        fun window(x0: Float, x1: Float, dark: Boolean) {
            // 预览跟随当前套装：mono 深 121212/浅
            // F7F7F7 中性窗，红绿灯保留彩色
            val bg = Ui2AccentStore.monoOr(
                if (dark) {
                    Color(0xFF241D18)
                } else {
                    Color(0xFFFAF9F5)
                },
                Ui2AccentStore.canvas(dark),
            )
            val bar = Ui2AccentStore.monoOr(
                if (dark) {
                    Color(0xFFF5F0E9)
                } else {
                    Color(0xFF2D2520)
                },
                if (dark) {
                    Color(0xFFF2F2F2)
                } else {
                    Color(0xFF1C1C1E)
                },
            )
            drawRect(bg, Offset(x0, 0f), Size(x1 - x0, h))
            // 标题栏圆点
            listOf(
                Color(0xFFE5989B), Color(0xFFF2C94C), Color(0xFF95D5B2),
            ).forEachIndexed { i, c ->
                val cx = x0 + 14f + i * 16f
                if (cx < x1 - 8f) drawCircle(c, 5f, Offset(cx, 16f))
            }
            // 内容线 + 强调胶囊（陶土橙）
            val lineW = (x1 - x0 - 28f).coerceAtLeast(10f)
            drawRoundRect(bar.copy(alpha = 0.75f),
                Offset(x0 + 14f, h * 0.42f), Size(lineW * 0.8f, 8f),
                CornerRadius(4f, 4f))
            drawRoundRect(bar.copy(alpha = 0.4f),
                Offset(x0 + 14f, h * 0.60f), Size(lineW * 0.55f, 8f),
                CornerRadius(4f, 4f))
            drawRoundRect(
                // 强调胶囊：mono 深 E8E8E8/浅 2B2B2B
                Ui2AccentStore.monoOr(
                    Color(0xFFD97757),
                    Ui2AccentStore.accent(dark),
                ),
                Offset(x0 + 14f, h * 0.78f),
                Size((lineW * 0.42f).coerceAtLeast(16f), 12f),
                CornerRadius(6f, 6f))
        }
        when (mode) {
            ThemeMode.LIGHT -> window(0f, w, dark = false)
            ThemeMode.DARK -> window(0f, w, dark = true)
            ThemeMode.SYSTEM -> {
                window(0f, w / 2, dark = false)
                window(w / 2, w, dark = true)
                drawLine(
                    Ui2AccentStore.monoOr(
                        Color(0xFF8A7A6A), Color(0xFF8A8A8A),
                    ).copy(alpha = 0.7f),
                    Offset(w / 2, 0f), Offset(w / 2, h), 2f)
            }
        }
        drawRoundRect(Color.Black.copy(alpha = 0.18f), Offset.Zero, size,
            radius, style = Stroke(2f))
    }
}

@Composable
private fun Ui2SetThemeGrid(
    selected: ThemeMode,
    onSelect: (ThemeMode) -> Unit,
) {
    val items = listOf(
        ThemeMode.SYSTEM to "跟随系统",
        ThemeMode.LIGHT to "浅色",
        ThemeMode.DARK to "深色",
    )
    Row(
        Modifier.fillMaxWidth(),
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        for ((mode, label) in items) {
            Ui2SetPickCard(
                selected = selected == mode,
                modifier = Modifier.weight(1f),
                onClick = { onSelect(mode) },
            ) {
                Ui2SetThemePreview(
                    mode,
                    Modifier.fillMaxWidth().height(62.dp)
                        .clip(Ui2InnerShape),
                )
                Spacer(Modifier.height(8.dp))
                Text(label, color = Win.TextMain, fontSize = 13.sp,
                    fontWeight = FontWeight.Bold, maxLines = 1)
            }
        }
    }
}

/** 极光底 + 磨砂罩：模糊越大罩越厚、下层线条越淡。 */
@Composable
private fun Ui2SetFrostCanvas(percent: Float, modifier: Modifier) {
    // sqrt 映射加强低段（同壁纸模糊口径）：10% 时
    // t≈0.32、25% 时 t=0.5，磨砂罩与线条衰减在
    // 低段就明显，不再拉到高段才看得出差别
    val t = sqrt((percent / 100f).coerceIn(0f, 1f))
    Canvas(modifier) {
        val w = size.width
        val h = size.height
        // 纯色实底模拟下层内容（彩色渐变已撤）：
        // 磨砂罩厚薄仍靠下方 frost alpha 表达
        drawRect(
            Ui2AccentStore.monoGrayscale(Color(0xFF5B8DB8)),
        )
        // 下层锐利线条（模拟桌面文字）
        val lineAlpha = 0.85f * (1f - t * 0.85f)
        for (i in 0 until 3) {
            drawRoundRect(
                Color.White.copy(alpha = lineAlpha),
                Offset(w * 0.08f, h * (0.24f + i * 0.26f)),
                Size(w * (0.55f - i * 0.1f), 7f),
                CornerRadius(3.5f, 3.5f),
            )
        }
        // 磨砂罩
        val frost = Ui2AccentStore.monoOr(
            if (Win.isDark) {
                Color(0xFF1A1613)
            } else {
                Color(0xFFFAF9F5)
            },
            Ui2AccentStore.canvas(Win.isDark),
        )
        drawRect(frost.copy(alpha = 0.06f + t * 0.62f))
        drawRoundRect(Color.Black.copy(alpha = 0.15f), Offset.Zero, size,
            CornerRadius(14f, 14f), style = Stroke(2f))
    }
}

/** 模糊强度预览条：实时磨砂预览 + 0–100 渐变刻度条带标记。 */
@Composable
private fun Ui2SetBlurPreview(percent: Float) {
    Column {
        Ui2SetFrostCanvas(
            percent,
            Modifier.fillMaxWidth().height(56.dp).clip(Ui2InnerShape),
        )
        Spacer(Modifier.height(8.dp))
        Canvas(Modifier.fillMaxWidth().height(14.dp)) {
            val w = size.width
            val barH = 8f
            val top = (size.height - barH) / 2
            drawRoundRect(
                Ui2AccentStore
                    .monoGrayscale(Color(0xFF5B8DB8))
                    .copy(alpha = 0.45f),
                Offset(0f, top), Size(w, barH), CornerRadius(4f, 4f),
            )
            val t = (percent / 100f).coerceIn(0f, 1f)
            val cx = (t * w).coerceIn(9f, w - 9f)
            drawCircle(Color.White, 9f, Offset(cx, size.height / 2))
            drawCircle(Ui2.Accent, 9f, Offset(cx, size.height / 2),
                style = Stroke(3f))
        }
        Row(Modifier.fillMaxWidth()) {
            Text("0%", color = Win.TextDim, fontSize = 11.sp,
                modifier = Modifier.weight(1f))
            Text("50%", color = Win.TextDim, fontSize = 11.sp,
                modifier = Modifier.weight(1f))
            Text("100%", color = Win.TextDim, fontSize = 11.sp)
        }
    }
}

@Composable
private fun Ui2SetBlurPreset(
    label: String,
    percent: Float,
    selected: Boolean,
    modifier: Modifier,
    onClick: () -> Unit,
) {
    Ui2SetPickCard(selected = selected, modifier = modifier,
        onClick = onClick) {
        Ui2SetFrostCanvas(
            percent,
            Modifier.fillMaxWidth().height(38.dp).clip(Ui2InnerShape),
        )
        Spacer(Modifier.height(8.dp))
        Text(label, color = Win.TextMain, fontSize = 12.sp,
            fontWeight = FontWeight.Bold, maxLines = 1)
    }
}

/** 音色模式卡：音符盒方块 / 真实乐器波形。 */
@Composable
private fun Ui2SetSoundModeGrid(
    selected: SoundMode,
    onSelect: (SoundMode) -> Unit,
) {
    Row(
        Modifier.fillMaxWidth(),
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        val items = listOf(
            Triple(SoundMode.NOTEBLOCK, "音符盒", ""),
            Triple(SoundMode.REAL, "真实乐器", ""),
        )
        for ((mode, label, desc) in items) {
            Ui2SetPickCard(
                selected = selected == mode,
                modifier = Modifier.weight(1f),
                onClick = { onSelect(mode) },
            ) {
                Canvas(Modifier.fillMaxWidth().height(46.dp)) {
                    val w = size.width
                    val h = size.height
                    val ink = Ui2.Accent
                    if (mode == SoundMode.NOTEBLOCK) {
                        val s = h * 0.82f
                        val x0 = w / 2 - s / 2
                        val y0 = h * 0.09f
                        drawRoundRect(Color(0xFFB7791F),
                            Offset(x0, y0), Size(s, s),
                            CornerRadius(8f, 8f))
                        drawRoundRect(Color(0xFF8A5A14),
                            Offset(x0, y0), Size(s, s),
                            CornerRadius(8f, 8f), style = Stroke(3f))
                        // 音符
                        drawCircle(Color.White, s * 0.13f,
                            Offset(x0 + s * 0.38f, y0 + s * 0.72f))
                        drawLine(Color.White,
                            Offset(x0 + s * 0.51f, y0 + s * 0.72f),
                            Offset(x0 + s * 0.51f, y0 + s * 0.28f), 4f,
                            StrokeCap.Round)
                        drawLine(Color.White,
                            Offset(x0 + s * 0.51f, y0 + s * 0.28f),
                            Offset(x0 + s * 0.72f, y0 + s * 0.40f), 4f,
                            StrokeCap.Round)
                    } else {
                        val path = Path()
                        val n = 48
                        for (i in 0..n) {
                            val t = i.toFloat() / n
                            val y = sin(t * 5 * 2 * PI).toFloat() *
                                (0.55f + 0.45f * sin(t * PI).toFloat()) +
                                0.3f * sin(t * 11 * 2 * PI).toFloat()
                            val px = w * 0.06f + t * w * 0.88f
                            val py = h / 2 - y.coerceIn(-1f, 1f) * h * 0.4f
                            if (i == 0) path.moveTo(px, py)
                            else path.lineTo(px, py)
                        }
                        drawPath(path, ink, style = Stroke(3.5f,
                            cap = StrokeCap.Round))
                    }
                }
                Spacer(Modifier.height(8.dp))
                Text(label, color = Win.TextMain, fontSize = 15.sp,
                    fontWeight = FontWeight.Bold, maxLines = 1)
                if (desc.isNotBlank()) {
                    Text(desc, color = Win.TextDim, fontSize = 11.sp,
                        maxLines = 1)
                }
            }
        }
    }
}

/** 音色库条目波形徽：条高由名称种子决定，恒定可辨。 */
@Composable
private fun Ui2SetWaveBadge(seed: Int, active: Boolean) {
    MochiSurface(
        modifier = Modifier.size(48.dp),
        shape = Ui2InnerShape,
        color = if (active) {
            Ui2.Accent.copy(alpha = 0.22f)
        } else {
            Ui2.CardFillSoft
        },
        contentColor = Win.TextMain,
    ) {
        Box(
            // 选中指示环保留（未选零描边，非装饰边）
            Modifier.matchParentSize().border(
                if (active) 1.5.dp else 0.dp,
                if (active) Ui2.Accent else Color.Transparent,
                Ui2InnerShape,
            ),
        )
        Canvas(
            Modifier.align(Alignment.Center)
                .size(width = 30.dp, height = 24.dp),
        ) {
            var s = seed
            val bars = 7
            val bw = size.width / bars
            for (i in 0 until bars) {
                s = s * 1103515245 + 12345
                val v = ((s ushr 16) and 0x7FFF) / 32767f
                val bh = size.height * (0.25f + 0.75f * v)
                drawRoundRect(
                    if (active) Ui2.Accent else Win.TextDim,
                    Offset(i * bw + 1.5f, (size.height - bh) / 2),
                    Size(bw - 3f, bh), CornerRadius(2f, 2f),
                )
            }
        }
    }
}

/** 设置内语法三档：徽记圆 + 名称 + 命令样例小字。 */
@Composable
private fun Ui2SetSyntaxGrid(
    selected: CommandStyle,
    onSelect: (CommandStyle) -> Unit,
) {
    val items = listOf(
        Triple(CommandStyle.FOLLOW, "跟随格式" to "⇄",
            "zip→网易旧 · .mcworld→国际新，注入探测存档"),
        Triple(CommandStyle.NETEASE, "网易旧语法" to ">_",
            "execute @a ~ ~1.62 ~ playsound note.harp @s ~~~"),
        Triple(CommandStyle.INTERNATIONAL, "国际新语法" to "◎",
            "execute as @a at @s … run playsound note.harp @s"),
    )
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        for ((style, labelGlyph, sample) in items) {
            Ui2SetPickCard(
                selected = selected == style,
                modifier = Modifier.fillMaxWidth(),
                onClick = { onSelect(style) },
            ) {
                Row(
                    Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    MochiSurface(
                        modifier = Modifier.size(48.dp),
                        shape = Ui2CapsuleShape,
                        color = Ui2.Accent.copy(alpha = 0.18f),
                        contentColor = Ui2.Accent,
                    ) {
                        Text(
                            labelGlyph.second, color = Ui2.Accent,
                            fontSize = 15.sp,
                            fontWeight = FontWeight.ExtraBold,
                            modifier = Modifier.align(Alignment.Center),
                        )
                    }
                    Spacer(Modifier.width(8.dp))
                    Column(Modifier.weight(1f)) {
                        Text(labelGlyph.first, color = Win.TextMain,
                            fontSize = 15.sp, fontWeight = FontWeight.Bold,
                            maxLines = 1)
                        Text(sample, color = Win.TextDim, fontSize = 11.sp,
                            maxLines = 2, overflow = TextOverflow.Ellipsis)
                    }
                }
            }
        }
    }
}

/** 窗口模块图标：每种窗口一枚程序化线描徽记。 */
@Composable
private fun Ui2SetModuleIcon(kind: Win2Kind, hidden: Boolean) {
    val ink = if (hidden) Win.TextDisabled else Win.TextMain
    val accent = if (hidden) Win.TextDisabled else Ui2.Accent
    Canvas(Modifier.size(48.dp)) {
        val w = size.width
        val h = size.height
        val lw = 3.2f
        fun line(a: Offset, b: Offset, c: Color = ink) =
            drawLine(c, a, b, lw, StrokeCap.Round)
        fun rect(x: Float, y: Float, rw: Float, rh: Float,
            c: Color = ink, fill: Boolean = false) {
            if (fill) {
                drawRoundRect(c, Offset(w * x, h * y),
                    Size(w * rw, h * rh), CornerRadius(5f, 5f))
            } else {
                drawRoundRect(c, Offset(w * x, h * y),
                    Size(w * rw, h * rh), CornerRadius(5f, 5f),
                    style = Stroke(lw))
            }
        }
        when (kind) {
            Win2Kind.LIBRARY -> {
                rect(0.18f, 0.16f, 0.18f, 0.68f, accent, fill = true)
                rect(0.42f, 0.16f, 0.18f, 0.68f)
                rect(0.66f, 0.24f, 0.16f, 0.60f)
            }
            Win2Kind.WORKSHOP -> {
                val c = Offset(w / 2, h / 2)
                val r = w * 0.34f
                val cube = Path().apply {
                    moveTo(c.x, c.y - r)
                    lineTo(c.x + r, c.y - r * 0.5f)
                    lineTo(c.x + r, c.y + r * 0.5f)
                    lineTo(c.x, c.y + r)
                    lineTo(c.x - r, c.y + r * 0.5f)
                    lineTo(c.x - r, c.y - r * 0.5f)
                    close()
                }
                // 方块橙底白缝双态可读（accent 深色白底白缝会糊）
                drawPath(cube, if (hidden) accent else Win.Accent)
                line(c, Offset(c.x, c.y + r), Color.White)
                line(c, Offset(c.x - r, c.y - r * 0.5f), Color.White)
                line(c, Offset(c.x + r, c.y - r * 0.5f), Color.White)
            }
            Win2Kind.SEARCH -> {
                drawCircle(ink, w * 0.26f, Offset(w * 0.42f, h * 0.42f),
                    style = Stroke(lw + 0.6f))
                line(Offset(w * 0.62f, h * 0.62f),
                    Offset(w * 0.84f, h * 0.84f), accent)
            }
            Win2Kind.CONTROL, Win2Kind.MIXER -> {
                for (i in 0 until 3) {
                    val x = w * (0.28f + i * 0.22f)
                    line(Offset(x, h * 0.16f), Offset(x, h * 0.84f))
                    val ky = h * listOf(0.36f, 0.62f, 0.28f)[i]
                    drawCircle(accent, 6.5f, Offset(x, ky))
                }
            }
            Win2Kind.TRANSPORT -> {
                val tri = Path().apply {
                    moveTo(w * 0.34f, h * 0.22f)
                    lineTo(w * 0.76f, h * 0.50f)
                    lineTo(w * 0.34f, h * 0.78f)
                    close()
                }
                drawPath(tri, accent)
                line(Offset(w * 0.18f, h * 0.22f),
                    Offset(w * 0.18f, h * 0.78f))
            }
            Win2Kind.PROJECT -> {
                for (i in 0 until 3) {
                    val y = 0.22f + i * 0.26f
                    rect(0.14f, y, 0.72f, 0.16f,
                        if (i == 1) accent else ink, fill = i == 1)
                }
            }
            Win2Kind.ROLL -> {
                rect(0.12f, 0.24f, 0.76f, 0.52f)
                for (i in 1 until 5) {
                    val x = w * (0.12f + i * 0.152f)
                    line(Offset(x, h * 0.24f), Offset(x, h * 0.76f))
                }
                for (i in 0 until 4) {
                    if (i == 2) continue
                    drawRect(accent,
                        Offset(w * (0.20f + i * 0.152f), h * 0.24f),
                        Size(w * 0.08f, h * 0.30f))
                }
            }
            Win2Kind.SCORE -> {
                for (i in 0 until 5) {
                    val y = h * (0.28f + i * 0.11f)
                    line(Offset(w * 0.14f, y), Offset(w * 0.86f, y))
                }
                drawCircle(accent, 7f, Offset(w * 0.40f, h * 0.62f))
                line(Offset(w * 0.47f, h * 0.62f),
                    Offset(w * 0.47f, h * 0.30f), accent)
                drawCircle(ink, 7f, Offset(w * 0.68f, h * 0.50f))
                line(Offset(w * 0.75f, h * 0.50f),
                    Offset(w * 0.75f, h * 0.20f))
            }
            Win2Kind.EDITOR -> {
                rect(0.18f, 0.14f, 0.52f, 0.72f)
                line(Offset(w * 0.30f, h * 0.34f),
                    Offset(w * 0.58f, h * 0.34f), accent)
                line(Offset(w * 0.30f, h * 0.52f),
                    Offset(w * 0.58f, h * 0.52f))
                line(Offset(w * 0.58f, h * 0.84f),
                    Offset(w * 0.86f, h * 0.56f), accent)
            }
            Win2Kind.SOUND -> {
                val path = Path()
                val n = 40
                for (i in 0..n) {
                    val t = i.toFloat() / n
                    val y = sin(t * 4 * 2 * PI).toFloat() *
                        (0.4f + 0.6f * sin(t * PI).toFloat())
                    val px = w * 0.10f + t * w * 0.80f
                    val py = h / 2 - y * h * 0.36f
                    if (i == 0) path.moveTo(px, py) else path.lineTo(px, py)
                }
                drawPath(path, accent, style = Stroke(lw + 0.4f,
                    cap = StrokeCap.Round))
            }
            Win2Kind.SETTINGS -> {
                val c = Offset(w / 2, h / 2)
                for (i in 0 until 8) {
                    val a = i * PI / 4
                    line(
                        Offset(c.x + cos(a).toFloat() * w * 0.26f,
                            c.y + sin(a).toFloat() * h * 0.26f),
                        Offset(c.x + cos(a).toFloat() * w * 0.40f,
                            c.y + sin(a).toFloat() * h * 0.40f),
                        accent,
                    )
                }
                drawCircle(ink, w * 0.20f, c, style = Stroke(lw))
            }
            Win2Kind.ABOUT -> {
                drawCircle(ink, w * 0.36f, Offset(w / 2, h / 2),
                    style = Stroke(lw))
                drawCircle(accent, 4.5f, Offset(w / 2, h * 0.34f))
                line(Offset(w / 2, h * 0.48f), Offset(w / 2, h * 0.68f),
                    accent)
            }
            Win2Kind.LICENSE -> {
                rect(0.26f, 0.12f, 0.48f, 0.76f)
                line(Offset(w * 0.38f, h * 0.36f),
                    Offset(w * 0.62f, h * 0.36f), accent)
                line(Offset(w * 0.38f, h * 0.54f),
                    Offset(w * 0.62f, h * 0.54f))
                drawCircle(accent, 8f, Offset(w * 0.62f, h * 0.74f))
            }
            Win2Kind.LYRICS -> {
                // 歌词行 + 和弦点：三行长短不一的歌词线，
                // 首行前一枚 accent 音符点
                drawCircle(accent, 4.5f, Offset(w * 0.22f, h * 0.30f))
                line(Offset(w * 0.34f, h * 0.30f),
                    Offset(w * 0.82f, h * 0.30f))
                line(Offset(w * 0.22f, h * 0.52f),
                    Offset(w * 0.70f, h * 0.52f))
                line(Offset(w * 0.22f, h * 0.74f),
                    Offset(w * 0.78f, h * 0.74f), accent)
            }
            Win2Kind.HELP -> {
                drawArc(ink, -210f, 240f, false,
                    topLeft = Offset(w * 0.30f, h * 0.16f),
                    size = Size(w * 0.40f, h * 0.40f),
                    style = Stroke(lw + 0.6f, cap = StrokeCap.Round))
                line(Offset(w / 2, h * 0.56f), Offset(w / 2, h * 0.66f),
                    accent)
                drawCircle(accent, 4.5f, Offset(w / 2, h * 0.80f))
            }
        }
        if (hidden) {
            // 隐藏斜杠
            drawLine(Win.TextDisabled, Offset(w * 0.10f, h * 0.90f),
                Offset(w * 0.90f, h * 0.10f), lw, StrokeCap.Round)
        }
    }
}

/** 窗口模块图标网格开关：点卡切显示/隐藏，卡内打开/关闭。 */
@Composable
private fun Ui2SetModuleGrid(
    hiddenKinds: Set<String>,
    onToggleHidden: (Win2Kind) -> Unit,
    onOpen: (Win2Kind) -> Unit,
    onClose: (Win2Kind) -> Unit,
) {
    BoxWithConstraints(Modifier.fillMaxWidth()) {
        val cols = when {
            maxWidth >= 720.dp -> 4
            maxWidth >= 480.dp -> 3
            else -> 2
        }
        val kinds = Win2Kind.entries.filter { it != Win2Kind.SETTINGS }
        Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
            for (row in kinds.chunked(cols)) {
                Row(
                    Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    for (kind in row) {
                        val hidden = kind.name in hiddenKinds
                        Ui2SetPickCard(
                            selected = !hidden,
                            modifier = Modifier.weight(1f),
                            onClick = { onToggleHidden(kind) },
                        ) {
                            Ui2SetModuleIcon(kind, hidden)
                            Spacer(Modifier.height(4.dp))
                            Text(kind.title,
                                color = if (hidden) {
                                    Win.TextDisabled
                                } else {
                                    Win.TextMain
                                },
                                fontSize = 13.sp,
                                fontWeight = FontWeight.Bold, maxLines = 1,
                                overflow = TextOverflow.Ellipsis)
                            Spacer(Modifier.height(4.dp))
                            MochiBadge(
                                text = if (hidden) "已隐藏" else "显示中",
                                color = if (hidden) {
                                    Ui2.CardFillSoft
                                } else {
                                    Ui2.Accent.copy(alpha = 0.20f)
                                },
                                contentColor = if (hidden) {
                                    Win.TextDim
                                } else {
                                    Ui2.Accent
                                },
                            )
                            Spacer(Modifier.height(8.dp))
                            Row(
                                horizontalArrangement =
                                    Arrangement.spacedBy(8.dp),
                            ) {
                                Ui2SetMiniButton("打开") { onOpen(kind) }
                                Ui2SetMiniButton("关闭") { onClose(kind) }
                            }
                        }
                    }
                    repeat(cols - row.size) { Spacer(Modifier.weight(1f)) }
                }
            }
        }
    }
}

/** 模块卡迷你按钮：Mochi 实色胶囊，高 44 满足最小热区，
 *  350ms 防连点守卫与次按钮一致。 */
@Composable
private fun Ui2SetMiniButton(text: String, onClick: () -> Unit) {
    val guard = remember { Ui2ClickGuard(350L) }
    MochiButton(
        onClick = { if (guard.tryAcquire()) onClick() },
        modifier = Modifier.semantics {
            contentDescription = text
        },
        style = MochiButtonStyle.Tonal,
        minHeight = 44.dp,
        contentPadding = PaddingValues(
            horizontal = 8.dp, vertical = 0.dp,
        ),
    ) {
        Text(text, color = Win.TextMain, fontSize = 12.sp,
            fontWeight = FontWeight.SemiBold, maxLines = 1)
    }
}
