package ci.kz.kotiya.midiplayer

import android.Manifest
import android.app.Activity
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.Settings
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.safeContent
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.ArrowBack
import androidx.compose.material.icons.filled.ArrowForward
import androidx.compose.material.icons.filled.AudioFile
import androidx.compose.material.icons.filled.ChevronRight
import androidx.compose.material.icons.filled.Description
import androidx.compose.material.icons.filled.Download
import androidx.compose.material.icons.filled.Folder
import androidx.compose.material.icons.filled.GraphicEq
import androidx.compose.material.icons.filled.InsertDriveFile
import androidx.compose.material.icons.filled.LibraryMusic
import androidx.compose.material.icons.filled.MusicNote
import androidx.compose.material.icons.filled.Search
import androidx.compose.material.icons.filled.Storage
import androidx.compose.material3.Button
import androidx.compose.material3.Checkbox
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.OutlinedTextFieldDefaults
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.core.content.ContextCompat
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext
import java.io.File
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/**
 * 自研 Windows 样式文件选择器（v0.1.6）：强制不用官方文件选择器，
 * 导入 MIDI / .sf2 全部走这里。布局仿 Windows 资源管理器「打开」对话框：
 * 标题栏、后退/前进/上一级、地址栏面包屑、搜索框、左侧导航窗格、
 * 右侧详细信息列表（列头排序）、底部文件名+文件类型+打开/取消、状态行。
 * 选择类控件（下拉/复选/开关/按钮）用安卓最新 Material 3 样式。
 *
 * 浏览任意目录需要「所有文件访问」权限（Android 11+ 只能跳系统设置页
 * 打开开关，不能用普通运行时弹窗申请）：首次打开选择器若无权限自动
 * 跳转到本应用的设置页，返回后自动检测并刷新；选择器内也有明显的
 * 「申请全部文件访问」按钮可再次跳转。无权限时仍可浏览应用专属目录。
 */

enum class PickerMode { MIDI, SOUNDFONT, SAVE, WORKSHOP_SAVE, SYNC_IMPORT }

private data class TypeFilter(val label: String, val extensions: Set<String>?)

private fun filtersFor(
    mode: PickerMode,
    saveExtension: String,
): List<TypeFilter> = when (mode) {
    PickerMode.MIDI -> listOf(
        TypeFilter("MIDI 文件 (*.mid;*.midi)", setOf("mid", "midi")),
        TypeFilter("所有文件 (*.*)", null),
    )
    PickerMode.SOUNDFONT -> listOf(
        TypeFilter("音色库 (*.sf2)", setOf("sf2")),
        TypeFilter("所有文件 (*.*)", null),
    )
    PickerMode.WORKSHOP_SAVE -> listOf(
        TypeFilter("解密存档 (*.zip)", setOf("zip")),
        TypeFilter("所有文件 (*.*)", null),
    )
    PickerMode.SYNC_IMPORT -> listOf(
        TypeFilter("同步包 (*.json)", setOf("json")),
        TypeFilter("所有文件 (*.*)", null),
    )
    PickerMode.SAVE -> listOf(
        TypeFilter(
            saveExtension.uppercase() + " 文件 (*." + saveExtension + ")",
            setOf(saveExtension),
        ),
        TypeFilter("所有文件 (*.*)", null),
    )
}

private enum class SortKey { NAME, DATE, TYPE, SIZE }

private const val PREFS_NAME = "midi_player"
private const val PREF_PICKER_DIR = "picker_last_dir"
private const val PREF_PICKER_HIDDEN = "picker_show_hidden"

/** 是否已有浏览全部文件所需的权限（API 30+ 所有文件访问；更低版本读存储）。 */
internal fun hasAllFilesAccess(context: Context): Boolean =
    if (Build.VERSION.SDK_INT >= 30) {
        Environment.isExternalStorageManager()
    } else {
        ContextCompat.checkSelfPermission(
            context, Manifest.permission.READ_EXTERNAL_STORAGE
        ) == PackageManager.PERMISSION_GRANTED
    }

/**
 * 直接跳转到本应用的「所有文件访问」系统设置页（带 package uri，
 * 不用用户自己在设置里找）。失败时退到全部应用列表页。
 */
internal fun openAllFilesAccessSettings(context: Context) {
    if (Build.VERSION.SDK_INT < 30) return
    val intent = Intent(
        Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION,
        Uri.parse("package:" + context.packageName),
    ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
    try {
        context.startActivity(intent)
    } catch (_: Exception) {
        try {
            context.startActivity(
                Intent(Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            )
        } catch (_: Exception) {
            // 系统没有这个设置页（极少见）：留在选择器内，提示文案已说明
        }
    }
}

private fun storageRoot(): File = Environment.getExternalStorageDirectory()

private fun publicDir(type: String): File =
    Environment.getExternalStoragePublicDirectory(type)

private data class NavPlace(val label: String, val icon: ImageVector, val dir: File)

@OptIn(ExperimentalFoundationApi::class)
@Composable
internal fun WinFilePickerDialog(
    mode: PickerMode,
    onDismiss: () -> Unit,
    onPick: (List<File>) -> Unit,
    // SAVE 模式：建议文件名（含扩展名）与强制扩展名（如 "png"）
    suggestedName: String = "",
    saveExtension: String = "png",
) {
    val context = LocalContext.current
    val activity = context as? Activity
    val prefs = remember {
        context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
    }
    val libraryDir = remember {
        File(context.filesDir, "MIDIPlayer").apply { mkdirs() }
    }
    val soundFontDir = remember {
        File(context.filesDir, "soundfonts").apply { mkdirs() }
    }
    val filters = remember(mode, saveExtension) { filtersFor(mode, saveExtension) }
    var filterIndex by remember(mode) { mutableIntStateOf(0) }
    val filter = filters[filterIndex]

    // 当前目录；null = 「此电脑」虚拟根
    var currentDir by remember {
        val last = prefs.getString(PREF_PICKER_DIR, null)?.let { File(it) }
        val download = publicDir(Environment.DIRECTORY_DOWNLOADS)
        mutableStateOf<File?>(
            when {
                last != null && last.isDirectory -> last
                download.isDirectory -> download
                else -> libraryDir
            }
        )
    }
    var backStack by remember { mutableStateOf<List<File?>>(emptyList()) }
    var forwardStack by remember { mutableStateOf<List<File?>>(emptyList()) }
    var entries by remember { mutableStateOf<List<File>>(emptyList()) }
    var loading by remember { mutableStateOf(true) }
    var loadError by remember { mutableStateOf<String?>(null) }
    var searchQuery by remember { mutableStateOf("") }
    var sortKey by remember { mutableStateOf(SortKey.NAME) }
    var sortAsc by remember { mutableStateOf(true) }
    var showHidden by remember {
        mutableStateOf(prefs.getBoolean(PREF_PICKER_HIDDEN, false))
    }
    var selected by remember { mutableStateOf<Set<File>>(emptySet()) }
    var fileNameText by remember { mutableStateOf(suggestedName) }
    var maximized by remember { mutableStateOf(true) }
    var typeMenuExpanded by remember { mutableStateOf(false) }
    var overwriteConfirm by remember { mutableStateOf<File?>(null) }

    var hasAccess by remember { mutableStateOf(hasAllFilesAccess(context)) }
    var accessTick by remember { mutableIntStateOf(0) }
    var autoJumped by rememberSaveable { mutableStateOf(false) }

    // API 26–29：读存储是普通运行时权限，直接申请
    val readPermissionLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.RequestPermission()
    ) { granted ->
        hasAccess = granted || hasAllFilesAccess(context)
        accessTick += 1
    }

    fun requestAccess() {
        if (Build.VERSION.SDK_INT >= 30) {
            openAllFilesAccessSettings(context)
        } else {
            readPermissionLauncher.launch(Manifest.permission.READ_EXTERNAL_STORAGE)
        }
    }

    // 首次打开选择器若无权限：自动直接跳到本应用的「所有文件访问」
    // 设置页（或申请读存储权限），不让用户自己找。只自动跳一次，
    // 返回后靠 ON_RESUME 检测刷新，不会循环跳转。
    LaunchedEffect(Unit) {
        hasAccess = hasAllFilesAccess(context)
        if (!hasAccess && !autoJumped) {
            autoJumped = true
            requestAccess()
        }
    }
    // 从系统设置页返回：自动检测权限并刷新目录
    DisposableEffect(activity) {
        val lifecycle = (activity as? androidx.activity.ComponentActivity)?.lifecycle
        if (lifecycle == null) {
            onDispose { }
        } else {
            val observer = LifecycleEventObserver { _, event ->
                if (event == Lifecycle.Event.ON_RESUME) {
                    hasAccess = hasAllFilesAccess(context)
                    accessTick += 1
                }
            }
            lifecycle.addObserver(observer)
            onDispose { lifecycle.removeObserver(observer) }
        }
    }

    fun navigateTo(dir: File?) {
        if (dir == currentDir) return
        backStack = backStack + currentDir
        forwardStack = emptyList()
        currentDir = dir
        searchQuery = ""
        if (dir != null) {
            prefs.edit().putString(PREF_PICKER_DIR, dir.absolutePath).apply()
        }
    }
    fun goBack() {
        val target = backStack.lastOrNull() ?: return
        backStack = backStack.dropLast(1)
        forwardStack = forwardStack + currentDir
        currentDir = target
        searchQuery = ""
    }
    fun goForward() {
        val target = forwardStack.lastOrNull() ?: return
        forwardStack = forwardStack.dropLast(1)
        backStack = backStack + currentDir
        currentDir = target
        searchQuery = ""
    }
    fun goUp() {
        val dir = currentDir ?: return
        navigateTo(parentOf(dir, context.filesDir))
    }

    LaunchedEffect(currentDir) {
        overwriteConfirm = null
        selected = emptySet()
        if (mode != PickerMode.SAVE) fileNameText = ""
    }
    LaunchedEffect(selected) {
        if (mode == PickerMode.SAVE) {
            // 保存模式点已有文件 = 填入其名（覆盖保存）
            selected.firstOrNull()?.let { fileNameText = it.name }
        } else {
            fileNameText = selected.sortedBy { it.name.lowercase() }
                .joinToString("; ") { it.name }
        }
    }
    LaunchedEffect(
        currentDir, showHidden, filterIndex, searchQuery,
        sortKey, sortAsc, accessTick,
    ) {
        loading = true
        if (searchQuery.isNotBlank()) delay(250)
        val result = withContext(Dispatchers.IO) {
            loadEntries(
                dir = currentDir,
                query = searchQuery.trim(),
                extensions = filter.extensions,
                showHidden = showHidden,
                sortKey = sortKey,
                sortAsc = sortAsc,
                libraryDir = libraryDir,
                soundFontDir = soundFontDir,
            )
        }
        entries = result.first
        loadError = result.second
        loading = false
    }

    val navPlaces = remember {
        listOf(
            NavPlace(
                "快速访问", Icons.Filled.Download,
                publicDir(Environment.DIRECTORY_DOWNLOADS),
            ),
            NavPlace(
                "下载", Icons.Filled.Download,
                publicDir(Environment.DIRECTORY_DOWNLOADS),
            ),
            NavPlace(
                "文档", Icons.Filled.Description,
                publicDir(Environment.DIRECTORY_DOCUMENTS),
            ),
            NavPlace(
                "音乐", Icons.Filled.LibraryMusic,
                publicDir(Environment.DIRECTORY_MUSIC),
            ),
            NavPlace("内部存储", Icons.Filled.Storage, storageRoot()),
            NavPlace("应用曲库目录", Icons.Filled.MusicNote, libraryDir),
            NavPlace("音色库目录", Icons.Filled.GraphicEq, soundFontDir),
        ).filter { it.dir.isDirectory }
            .distinctBy { it.label to it.dir.absolutePath }
    }

    fun confirmPick() {
        if (mode == PickerMode.SAVE) {
            val dir = currentDir ?: return
            var name = fileNameText.trim().trim('"')
                .substringAfterLast('/').substringAfterLast('\\')
            if (name.isBlank()) return
            if (!name.lowercase().endsWith("." + saveExtension.lowercase())) {
                name = name.substringBeforeLast('.', name) + "." + saveExtension
            }
            val dest = File(dir, name)
            if (dest.exists() && overwriteConfirm != dest) {
                overwriteConfirm = dest
                return
            }
            overwriteConfirm = null
            onPick(listOf(dest))
            return
        }
        val picked = selected.filter { it.isFile }
            .sortedBy { it.name.lowercase() }
        if (picked.isNotEmpty()) {
            onPick(picked)
            return
        }
        // 文件名框手输：当前目录下同名文件
        val typed = fileNameText.trim().trim('"')
        val dir = currentDir
        if (typed.isNotEmpty() && dir != null) {
            val candidate = File(dir, typed)
            if (candidate.isFile) {
                onPick(listOf(candidate))
                return
            }
        }
    }
    val canOpen = if (mode == PickerMode.SAVE) {
        currentDir != null && fileNameText.isNotBlank()
    } else {
        selected.any { it.isFile } ||
            (currentDir != null && fileNameText.isNotBlank() &&
                File(currentDir, fileNameText.trim().trim('"')).isFile)
    }

    Dialog(
        onDismissRequest = onDismiss,
        properties = DialogProperties(
            usePlatformDefaultWidth = false,
            // 边到边：窗口铺满屏幕，内边距由 safeContent 自己算（含键盘区，文件名行不被键盘盖）；
            // 此前 decor 占位 + 全屏排版叠加，底部两行被顶出屏幕
            decorFitsSystemWindows = false,
        ),
    ) {
        Box(
            Modifier.fillMaxSize()
                .windowInsetsPadding(WindowInsets.safeContent)
                .padding(if (maximized) 0.dp else 28.dp),
        ) {
            Surface(
                color = Win.Panel,
                contentColor = Win.TextMain,
                shape = RoundedCornerShape(if (maximized) 0.dp else 16.dp),
                modifier = Modifier.fillMaxSize()
                    .border(
                        1.dp, Win.Border,
                        RoundedCornerShape(if (maximized) 0.dp else 16.dp),
                    ),
            ) {
                Column(Modifier.fillMaxSize()) {
                    // Windows 标题栏：打开 — 选择文件 + —/▢/✕
                    Row(
                        Modifier.fillMaxWidth().height(42.dp)
                            .background(winTitleBarBrush(focused = true))
                            .padding(start = 8.dp, end = 2.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Box(
                            Modifier.size(26.dp)
                                .clip(RoundedCornerShape(8.dp))
                                .background(Win.PanelHigh)
                                .border(
                                    1.dp, Win.Border,
                                    RoundedCornerShape(8.dp),
                                ),
                            contentAlignment = Alignment.Center,
                        ) {
                            Icon(
                                Icons.Filled.Folder, null,
                                tint = Win.TextMain,
                                modifier = Modifier.size(16.dp),
                            )
                        }
                        Spacer(Modifier.width(8.dp))
                        Text(
                            when (mode) {
                                PickerMode.MIDI -> "打开 — 选择 MIDI 文件"
                                PickerMode.SOUNDFONT -> "打开 — 选择音色库文件"
                                PickerMode.SAVE -> "另存为 — 保存文件"
                                PickerMode.WORKSHOP_SAVE ->
                                    "打开 — 选择解密存档 zip"
                                PickerMode.SYNC_IMPORT ->
                                    "打开 — 选择曲库同步包"
                            },
                            style = MaterialTheme.typography.bodyMedium,
                            color = Win.TextMain,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                            modifier = Modifier.weight(1f),
                        )
                        TitleBarButton(
                            label = "—", description = "最小化",
                            onClick = { activity?.moveTaskToBack(true) },
                        )
                        TitleBarButton(
                            label = if (maximized) "❐" else "▢",
                            description = if (maximized) "还原" else "最大化",
                            onClick = { maximized = !maximized },
                        )
                        TitleBarButton(
                            label = "✕", description = "关闭",
                            closeStyle = true, onClick = onDismiss,
                        )
                    }
                    // 导航行：后退/前进/上一级 + 地址栏面包屑 + 搜索框
                    Row(
                        Modifier.fillMaxWidth().background(Win.ToolBar)
                            .padding(horizontal = 8.dp, vertical = 6.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        IconButton(
                            onClick = { goBack() },
                            enabled = backStack.isNotEmpty(),
                        ) {
                            Icon(
                                Icons.Filled.ArrowBack, "后退",
                                tint = if (backStack.isNotEmpty()) {
                                    Win.TextMain
                                } else {
                                    Win.TextDim
                                },
                            )
                        }
                        IconButton(
                            onClick = { goForward() },
                            enabled = forwardStack.isNotEmpty(),
                        ) {
                            Icon(
                                Icons.Filled.ArrowForward, "前进",
                                tint = if (forwardStack.isNotEmpty()) {
                                    Win.TextMain
                                } else {
                                    Win.TextDim
                                },
                            )
                        }
                        IconButton(
                            onClick = { goUp() },
                            enabled = currentDir != null,
                        ) {
                            Text(
                                "↑",
                                color = if (currentDir != null) {
                                    Win.TextMain
                                } else {
                                    Win.TextDim
                                },
                                style = MaterialTheme.typography.titleMedium,
                            )
                        }
                        // 地址栏面包屑（可点段跳转）
                        Row(
                            Modifier.weight(1f).height(44.dp)
                                .background(Win.DisplayBg, RoundedCornerShape(12.dp))
                                .border(1.dp, Win.Border, RoundedCornerShape(12.dp))
                                .horizontalScroll(rememberScrollState())
                                .padding(horizontal = 8.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            val crumbs = breadcrumbs(currentDir, context.filesDir)
                            crumbs.forEachIndexed { index, crumb ->
                                if (index > 0) {
                                    Icon(
                                        Icons.Filled.ChevronRight, null,
                                        tint = Win.TextDim,
                                        modifier = Modifier.size(16.dp),
                                    )
                                }
                                Box(
                                    Modifier.clip(RoundedCornerShape(10.dp))
                                        .clickable { navigateTo(crumb.second) }
                                        .padding(horizontal = 6.dp, vertical = 6.dp),
                                ) {
                                    Text(
                                        crumb.first,
                                        color = Win.TextMain,
                                        style = MaterialTheme.typography.bodyMedium,
                                        maxLines = 1,
                                    )
                                }
                            }
                        }
                        Spacer(Modifier.width(8.dp))
                        OutlinedTextField(
                            value = searchQuery,
                            onValueChange = { searchQuery = it },
                            placeholder = { Text("搜索") },
                            leadingIcon = { Icon(Icons.Filled.Search, null) },
                            singleLine = true,
                            shape = RoundedCornerShape(12.dp),
                            colors = OutlinedTextFieldDefaults.colors(
                                focusedContainerColor = Win.PanelHigh,
                                unfocusedContainerColor = Win.PanelHigh,
                                focusedBorderColor = Win.AccentBright,
                                unfocusedBorderColor = Win.ButtonBorder,
                                focusedTextColor = Win.TextMain,
                                unfocusedTextColor = Win.TextMain,
                            ),
                            modifier = Modifier.width(200.dp),
                        )
                    }
                    HorizontalDivider(color = Win.Border)
                    // 无权限提示：文案写清只能跳系统页打开开关
                    if (!hasAccess) {
                        Row(
                            Modifier.fillMaxWidth()
                                .background(MaterialTheme.colorScheme.secondaryContainer)
                                .padding(horizontal = 14.dp, vertical = 10.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Column(Modifier.weight(1f)) {
                                Text(
                                    "需要「所有文件访问」权限才能浏览全部目录",
                                    style = MaterialTheme.typography.titleSmall,
                                    fontWeight = FontWeight.Bold,
                                    color = MaterialTheme.colorScheme.onSecondaryContainer,
                                )
                                Text(
                                    "这个权限不能用普通弹窗申请：点下方按钮，" +
                                        "在系统页打开开关后返回，即可浏览。" +
                                        "未授权时只能浏览应用曲库/音色库目录。",
                                    style = MaterialTheme.typography.bodySmall,
                                    color = MaterialTheme.colorScheme.onSecondaryContainer,
                                )
                            }
                            Spacer(Modifier.width(12.dp))
                            Button(onClick = { requestAccess() }) {
                                Text("申请全部文件访问")
                            }
                        }
                    }
                    // 主体：左导航窗格 + 右详细信息列表
                    BoxWithConstraints(Modifier.weight(1f).fillMaxWidth()) {
                        val showNav = maxWidth >= 720.dp
                        val showDate = maxWidth >= 760.dp
                        val showType = maxWidth >= 920.dp
                        Row(Modifier.fillMaxSize()) {
                            if (showNav) {
                                Column(
                                    Modifier.width(196.dp).fillMaxHeight()
                                        .background(Win.MenuBar)
                                        .padding(8.dp),
                                    verticalArrangement = Arrangement.spacedBy(2.dp),
                                ) {
                                    Text(
                                        "导航窗格",
                                        style = MaterialTheme.typography.labelMedium,
                                        color = Win.TextDim,
                                        modifier = Modifier.padding(
                                            horizontal = 10.dp, vertical = 6.dp,
                                        ),
                                    )
                                    navPlaces.forEach { place ->
                                        val isCurrent =
                                            currentDir?.absolutePath ==
                                                place.dir.absolutePath
                                        Row(
                                            Modifier.fillMaxWidth()
                                                .clip(RoundedCornerShape(10.dp))
                                                .background(
                                                    if (isCurrent) {
                                                        MaterialTheme.colorScheme
                                                            .secondaryContainer
                                                    } else {
                                                        Color.Transparent
                                                    }
                                                )
                                                .clickable { navigateTo(place.dir) }
                                                .padding(
                                                    horizontal = 12.dp,
                                                    vertical = 10.dp,
                                                ),
                                            verticalAlignment =
                                                Alignment.CenterVertically,
                                        ) {
                                            Icon(
                                                place.icon, null,
                                                tint = if (isCurrent) {
                                                    MaterialTheme.colorScheme
                                                        .onSecondaryContainer
                                                } else {
                                                    Win.TextDim
                                                },
                                                modifier = Modifier.size(20.dp),
                                            )
                                            Spacer(Modifier.width(10.dp))
                                            Text(
                                                place.label,
                                                color = if (isCurrent) {
                                                    MaterialTheme.colorScheme
                                                        .onSecondaryContainer
                                                } else {
                                                    Win.TextMain
                                                },
                                                style = MaterialTheme.typography
                                                    .bodyMedium,
                                                maxLines = 1,
                                                overflow = TextOverflow.Ellipsis,
                                            )
                                        }
                                    }
                                }
                                Box(
                                    Modifier.width(1.dp).fillMaxHeight()
                                        .background(Win.Border)
                                )
                            }
                            Column(Modifier.weight(1f).fillMaxHeight()) {
                                // 列头（可点排序）
                                Row(
                                    Modifier.fillMaxWidth().height(40.dp)
                                        .background(Win.PanelHigh)
                                        .padding(horizontal = 8.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                ) {
                                    if (mode == PickerMode.MIDI) {
                                        Spacer(Modifier.width(48.dp))
                                    } else {
                                        Spacer(Modifier.width(8.dp))
                                    }
                                    Spacer(Modifier.width(34.dp))
                                    ColumnHeader(
                                        "名称", SortKey.NAME, sortKey, sortAsc,
                                        Modifier.weight(1f),
                                    ) { key ->
                                        if (sortKey == key) {
                                            sortAsc = !sortAsc
                                        } else {
                                            sortKey = key; sortAsc = true
                                        }
                                    }
                                    if (showDate) {
                                        ColumnHeader(
                                            "修改日期", SortKey.DATE,
                                            sortKey, sortAsc,
                                            Modifier.width(150.dp),
                                        ) { key ->
                                            if (sortKey == key) {
                                                sortAsc = !sortAsc
                                            } else {
                                                sortKey = key; sortAsc = false
                                            }
                                        }
                                    }
                                    if (showType) {
                                        ColumnHeader(
                                            "类型", SortKey.TYPE,
                                            sortKey, sortAsc,
                                            Modifier.width(120.dp),
                                        ) { key ->
                                            if (sortKey == key) {
                                                sortAsc = !sortAsc
                                            } else {
                                                sortKey = key; sortAsc = true
                                            }
                                        }
                                    }
                                    ColumnHeader(
                                        "大小", SortKey.SIZE, sortKey, sortAsc,
                                        Modifier.width(96.dp),
                                    ) { key ->
                                        if (sortKey == key) {
                                            sortAsc = !sortAsc
                                        } else {
                                            sortKey = key; sortAsc = false
                                        }
                                    }
                                }
                                HorizontalDivider(color = Win.Border)
                                when {
                                    loading -> Box(
                                        Modifier.weight(1f).fillMaxWidth(),
                                        contentAlignment = Alignment.Center,
                                    ) {
                                        CircularProgressIndicator()
                                    }
                                    loadError != null -> Box(
                                        Modifier.weight(1f).fillMaxWidth()
                                            .padding(20.dp),
                                        contentAlignment = Alignment.Center,
                                    ) {
                                        Column(
                                            horizontalAlignment =
                                                Alignment.CenterHorizontally,
                                        ) {
                                            Text(loadError ?: "", color = Win.TextMain)
                                            if (!hasAccess) {
                                                Spacer(Modifier.height(12.dp))
                                                Button(
                                                    onClick = { requestAccess() }
                                                ) {
                                                    Text("申请全部文件访问")
                                                }
                                            }
                                        }
                                    }
                                    entries.isEmpty() -> Box(
                                        Modifier.weight(1f).fillMaxWidth()
                                            .padding(20.dp),
                                        contentAlignment = Alignment.Center,
                                    ) {
                                        Text(
                                            if (searchQuery.isNotBlank()) {
                                                "没有找到匹配「$searchQuery」的文件"
                                            } else {
                                                "此文件夹为空（或没有符合类型的文件）"
                                            },
                                            color = Win.TextDim,
                                        )
                                    }
                                    else -> LazyColumn(
                                        Modifier.weight(1f).fillMaxWidth()
                                            .background(Win.LaneEven)
                                            .padding(horizontal = 6.dp, vertical = 4.dp),
                                    ) {
                                        items(
                                            entries,
                                            key = { it.absolutePath },
                                        ) { file ->
                                            FileRow(
                                                file = file,
                                                mode = mode,
                                                isSelected = file in selected,
                                                showDate = showDate,
                                                showType = showType,
                                                showPath = searchQuery.isNotBlank(),
                                                onClick = {
                                                    if (file.isDirectory) {
                                                        navigateTo(file)
                                                    } else if (
                                                        mode == PickerMode.MIDI
                                                    ) {
                                                        selected = setOf(file)
                                                    } else {
                                                        selected = setOf(file)
                                                    }
                                                },
                                                onLongClick = {
                                                    if (!file.isDirectory) {
                                                        selected = if (
                                                            mode == PickerMode.MIDI
                                                        ) {
                                                            if (file in selected) {
                                                                selected - file
                                                            } else {
                                                                selected + file
                                                            }
                                                        } else {
                                                            setOf(file)
                                                        }
                                                    }
                                                },
                                                onDoubleClick = {
                                                    // 双击直接打开/选定，
                                                    // 不必再点「打开」
                                                    if (file.isDirectory) {
                                                        navigateTo(file)
                                                    } else if (
                                                        mode != PickerMode.SAVE
                                                    ) {
                                                        onPick(listOf(file))
                                                    } else {
                                                        selected = setOf(file)
                                                    }
                                                },
                                                onToggleCheck = { checked ->
                                                    selected = if (checked) {
                                                        selected + file
                                                    } else {
                                                        selected - file
                                                    }
                                                },
                                            )
                                        }
                                    }
                                }
                            }
                        }
                    }
                    HorizontalDivider(color = Win.Border)
                    // 底部：文件名 + 文件类型下拉 + 打开/取消
                    Row(
                        Modifier.fillMaxWidth().background(Win.ToolBar)
                            .padding(horizontal = 12.dp, vertical = 10.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Text("文件名(N):", color = Win.TextMain)
                        Spacer(Modifier.width(8.dp))
                        OutlinedTextField(
                            value = fileNameText,
                            onValueChange = { fileNameText = it },
                            singleLine = true,
                            shape = RoundedCornerShape(12.dp),
                            colors = OutlinedTextFieldDefaults.colors(
                                focusedContainerColor = Win.PanelHigh,
                                unfocusedContainerColor = Win.PanelHigh,
                                focusedBorderColor = Win.AccentBright,
                                unfocusedBorderColor = Win.ButtonBorder,
                                focusedTextColor = Win.TextMain,
                                unfocusedTextColor = Win.TextMain,
                            ),
                            modifier = Modifier.weight(1f),
                        )
                        Spacer(Modifier.width(10.dp))
                        Box {
                            OutlinedButton(
                                onClick = { typeMenuExpanded = true },
                                shape = RoundedCornerShape(50),
                            ) {
                                Text(filter.label)
                                Spacer(Modifier.width(6.dp))
                                Text("▾")
                            }
                            LatestMenu(
                                expanded = typeMenuExpanded,
                                onDismiss = { typeMenuExpanded = false },
                                // 底部按钮的下拉必须向上展开，
                                // 默认向下会溢出对话框底部看不见
                                offsetYDp = -(filters.size * 54f + 16f),
                                entries = filters.mapIndexed { index, item ->
                                    MenuEntry(
                                        label = item.label,
                                        checked = index == filterIndex,
                                    ) {
                                        filterIndex = index
                                        selected = emptySet()
                                    }
                                },
                            )
                        }
                        Spacer(Modifier.width(10.dp))
                        Button(
                            onClick = { confirmPick() },
                            enabled = canOpen,
                            shape = RoundedCornerShape(50),
                        ) {
                            Text(if (mode == PickerMode.SAVE) "保存(S)" else "打开(O)")
                        }
                        Spacer(Modifier.width(8.dp))
                        OutlinedButton(
                            onClick = onDismiss,
                            shape = RoundedCornerShape(50),
                        ) {
                            Text("取消")
                        }
                    }
                    // 状态行
                    Row(
                        Modifier.fillMaxWidth().background(Win.MenuBar)
                            .padding(horizontal = 12.dp, vertical = 4.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Text(
                            buildString {
                                append("${entries.size} 个项目")
                                if (selected.isNotEmpty()) {
                                    append(" · 已选 ${selected.size} 个")
                                }
                                if (mode == PickerMode.MIDI) {
                                    append(" · 复选框/长按可多选")
                                }
                                if (mode != PickerMode.SAVE) {
                                    append(" · 双击文件直接打开")
                                }
                                if (!hasAccess) append(" · 未获全部文件访问权限")
                            },
                            style = MaterialTheme.typography.bodySmall,
                            color = Win.TextDim,
                            modifier = Modifier.weight(1f),
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                        Text(
                            "显示隐藏文件",
                            style = MaterialTheme.typography.bodySmall,
                            color = Win.TextDim,
                        )
                        Spacer(Modifier.width(6.dp))
                        if (overwriteConfirm != null) {
                            Text(
                                "「" + overwriteConfirm!!.name +
                                    "」已存在，再点一次保存将覆盖",
                                style = MaterialTheme.typography.bodySmall,
                                color = Win.Danger,
                                modifier = Modifier.padding(end = 10.dp),
                                maxLines = 1,
                            )
                        }
                        Switch(
                            checked = showHidden,
                            onCheckedChange = { value ->
                                showHidden = value
                                prefs.edit()
                                    .putBoolean(PREF_PICKER_HIDDEN, value)
                                    .apply()
                            },
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun ColumnHeader(
    label: String,
    key: SortKey,
    currentKey: SortKey,
    ascending: Boolean,
    modifier: Modifier = Modifier,
    onClick: (SortKey) -> Unit,
) {
    Box(
        modifier.height(40.dp)
            .clip(RoundedCornerShape(10.dp))
            .clickable { onClick(key) }
            .padding(horizontal = 8.dp),
        contentAlignment = Alignment.CenterStart,
    ) {
        Text(
            label + if (currentKey == key) {
                if (ascending) " ▲" else " ▼"
            } else {
                ""
            },
            style = MaterialTheme.typography.labelLarge,
            color = Win.TextMain,
            maxLines = 1,
        )
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun FileRow(
    file: File,
    mode: PickerMode,
    isSelected: Boolean,
    showDate: Boolean,
    showType: Boolean,
    showPath: Boolean,
    onClick: () -> Unit,
    onLongClick: () -> Unit,
    onDoubleClick: () -> Unit = {},
    onToggleCheck: (Boolean) -> Unit,
) {
    val scheme = MaterialTheme.colorScheme
    Row(
        Modifier.fillMaxWidth()
            .clip(RoundedCornerShape(10.dp))
            .background(
                if (isSelected) scheme.secondaryContainer else Color.Transparent
            )
            .combinedClickable(
                onClick = onClick,
                onLongClick = onLongClick,
                onDoubleClick = onDoubleClick,
            )
            .padding(horizontal = 8.dp, vertical = 6.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        if (mode == PickerMode.MIDI && !file.isDirectory) {
            Checkbox(
                checked = isSelected,
                onCheckedChange = onToggleCheck,
            )
        } else if (mode == PickerMode.MIDI) {
            Spacer(Modifier.width(48.dp))
        }
        val (icon, tint) = when {
            file.isDirectory -> Icons.Filled.Folder to Win.TextDim
            file.extension.lowercase() in listOf("mid", "midi") ->
                Icons.Filled.MusicNote to Win.TextMain
            file.extension.lowercase() == "sf2" ->
                Icons.Filled.AudioFile to Win.TextDim
            else -> Icons.Filled.InsertDriveFile to Win.TextDim
        }
        Icon(icon, null, tint = tint, modifier = Modifier.size(26.dp))
        Spacer(Modifier.width(8.dp))
        Column(Modifier.weight(1f)) {
            Text(
                file.name,
                color = if (isSelected) {
                    scheme.onSecondaryContainer
                } else {
                    Win.TextMain
                },
                style = MaterialTheme.typography.bodyMedium,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
            if (showPath) {
                Text(
                    file.parent ?: "",
                    color = Win.TextDim,
                    style = MaterialTheme.typography.bodySmall,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
        }
        if (showDate) {
            Text(
                formatFileDate(file.lastModified()),
                color = Win.TextDim,
                style = MaterialTheme.typography.bodySmall,
                modifier = Modifier.width(150.dp).padding(start = 8.dp),
                maxLines = 1,
            )
        }
        if (showType) {
            Text(
                typeLabel(file),
                color = Win.TextDim,
                style = MaterialTheme.typography.bodySmall,
                modifier = Modifier.width(120.dp).padding(start = 8.dp),
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
        Text(
            if (file.isDirectory) "" else formatBytes(file.length()),
            color = Win.TextDim,
            style = MaterialTheme.typography.bodySmall,
            modifier = Modifier.width(96.dp).padding(start = 8.dp),
            maxLines = 1,
        )
    }
}

private fun typeLabel(file: File): String = when {
    file.isDirectory -> "文件夹"
    file.extension.lowercase() in listOf("mid", "midi") -> "MIDI 文件"
    file.extension.lowercase() == "sf2" -> "音色库文件"
    file.extension.isBlank() -> "文件"
    else -> file.extension.uppercase(Locale.US) + " 文件"
}

private fun formatFileDate(millis: Long): String {
    if (millis <= 0) return ""
    return SimpleDateFormat("yyyy/MM/dd HH:mm", Locale.CHINA)
        .format(Date(millis))
}

/** 上一级目录；到内部存储根/应用数据根再上一级回「此电脑」。 */
private fun parentOf(dir: File, filesDir: File): File? {
    val path = dir.absolutePath
    if (path == storageRoot().absolutePath || path == filesDir.absolutePath) {
        return null
    }
    return dir.parentFile
}

/** 地址栏面包屑：此电脑 > 内部存储 > Download > …（段可点跳转）。 */
private fun breadcrumbs(dir: File?, filesDir: File): List<Pair<String, File?>> {
    if (dir == null) return listOf("此电脑" to null)
    val result = mutableListOf<Pair<String, File?>>("此电脑" to null)
    val storage = storageRoot()
    val path = dir.absolutePath
    when {
        path == storage.absolutePath ||
            path.startsWith(storage.absolutePath + "/") -> {
            result.add("内部存储" to storage)
            var current = storage
            val relative = path.removePrefix(storage.absolutePath)
                .trim('/').split('/').filter { it.isNotEmpty() }
            for (part in relative) {
                current = File(current, part)
                result.add(part to current)
            }
        }
        path == filesDir.absolutePath ||
            path.startsWith(filesDir.absolutePath + "/") -> {
            result.add("应用数据" to filesDir)
            var current = filesDir
            val relative = path.removePrefix(filesDir.absolutePath)
                .trim('/').split('/').filter { it.isNotEmpty() }
            for (part in relative) {
                current = File(current, part)
                result.add(part to current)
            }
        }
        else -> {
            var current: File? = dir
            val chain = mutableListOf<File>()
            while (current != null) {
                chain.add(current)
                current = current.parentFile
            }
            for (item in chain.asReversed()) {
                result.add((item.name.ifBlank { "/" }) to item)
            }
        }
    }
    return result
}

/**
 * 读取目录（IO 线程调用）。返回 列表 to 错误信息。
 * 搜索时递归（限深 8、限 1000 条），否则只列当前层。
 */
private fun loadEntries(
    dir: File?,
    query: String,
    extensions: Set<String>?,
    showHidden: Boolean,
    sortKey: SortKey,
    sortAsc: Boolean,
    libraryDir: File,
    soundFontDir: File,
): Pair<List<File>, String?> {
    fun visible(file: File): Boolean =
        showHidden || !file.name.startsWith(".")
    fun matchesType(file: File): Boolean =
        file.isDirectory || extensions == null ||
            file.extension.lowercase() in extensions

    val raw: List<File>
    if (dir == null) {
        // 此电脑：常用位置作为文件夹列出
        val places = listOf(
            storageRoot(),
            publicDir(Environment.DIRECTORY_DOWNLOADS),
            publicDir(Environment.DIRECTORY_DOCUMENTS),
            publicDir(Environment.DIRECTORY_MUSIC),
            libraryDir,
            soundFontDir,
        ).filter { it.isDirectory }.distinctBy { it.absolutePath }
        raw = if (query.isBlank()) {
            places
        } else {
            // 在内部存储里递归搜（无权限时自然搜不到，只剩应用目录）
            searchRecursive(storageRoot(), query, extensions, showHidden) +
                searchRecursive(libraryDir, query, extensions, showHidden) +
                searchRecursive(soundFontDir, query, extensions, showHidden)
        }
    } else {
        if (!dir.exists()) {
            return emptyList<File>() to "路径不存在：${dir.absolutePath}"
        }
        if (!dir.isDirectory) {
            return emptyList<File>() to "这不是文件夹：${dir.absolutePath}"
        }
        raw = if (query.isBlank()) {
            val listed = try {
                dir.listFiles()
            } catch (_: SecurityException) {
                null
            } ?: return emptyList<File>() to
                "无法读取此目录（没有权限）。授权「所有文件访问」后即可浏览。"
            listed.filter { visible(it) && matchesType(it) }
        } else {
            searchRecursive(dir, query, extensions, showHidden)
        }
    }
    val comparator = compareByDescending<File> { it.isDirectory }
        .thenComparator { a, b ->
            val compared = when (sortKey) {
                SortKey.NAME -> a.name.lowercase()
                    .compareTo(b.name.lowercase())
                SortKey.DATE -> a.lastModified().compareTo(b.lastModified())
                SortKey.TYPE -> typeLabel(a).compareTo(typeLabel(b))
                SortKey.SIZE -> a.length().compareTo(b.length())
            }
            if (sortAsc) compared else -compared
        }
    return raw.distinctBy { it.absolutePath }.sortedWith(comparator) to null
}

private fun searchRecursive(
    root: File,
    query: String,
    extensions: Set<String>?,
    showHidden: Boolean,
): List<File> {
    if (!root.isDirectory) return emptyList()
    val result = mutableListOf<File>()
    try {
        for (file in root.walkTopDown()
            .maxDepth(8)
            .onEnter { dir -> showHidden || !dir.name.startsWith(".") }) {
            if (result.size >= 1000) break
            if (file.isFile &&
                    file.name.contains(query, ignoreCase = true) &&
                    (extensions == null ||
                        file.extension.lowercase() in extensions) &&
                    (showHidden || !file.name.startsWith("."))
            ) {
                result.add(file)
            }
        }
    } catch (_: Exception) {
        // 无权限子目录跳过，已找到的照常返回
    }
    return result
}
