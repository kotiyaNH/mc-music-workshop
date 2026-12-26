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
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.safeContent
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.ArrowBack
import androidx.compose.material.icons.filled.ArrowForward
import androidx.compose.material.icons.filled.ChevronRight
import androidx.compose.material.icons.filled.Description
import androidx.compose.material.icons.filled.Download
import androidx.compose.material.icons.filled.Folder
import androidx.compose.material.icons.filled.GraphicEq
import androidx.compose.material.icons.filled.LibraryMusic
import androidx.compose.material.icons.filled.MusicNote
import androidx.compose.material.icons.filled.Storage
import androidx.compose.material3.Icon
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
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.core.content.ContextCompat
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.isActive
import kotlinx.coroutines.withContext
import kotlinx.collections.immutable.persistentListOf
import ui.feice.mochi.basic.MochiButton
import ui.feice.mochi.basic.MochiButtonColors
import ui.feice.mochi.basic.MochiButtonStyle
import ui.feice.mochi.basic.MochiConfirmationDialog
import ui.feice.mochi.basic.MochiDialogAction
import ui.feice.mochi.basic.MochiDialogActionRole
import ui.feice.mochi.basic.MochiEmptyState
import ui.feice.mochi.basic.MochiIconButton
import ui.feice.mochi.basic.MochiSearchBar
import ui.feice.mochi.basic.MochiSurface
import ui.feice.mochi.basic.MochiSwitch
import ui.feice.mochi.basic.MochiTextField
import ui.feice.mochi.basic.MochiTextFieldDefaults
import ui.feice.mochi.basic.MochiVerticalDivider
import ui.feice.mochi.basic.MochiWavyProgressBar
import java.io.File
import java.util.Locale

/**
 * 自研 Windows 样式文件选择器（v0.1.6）：强制不用官方文件选择器，
 * 导入 MIDI / .sf2 全部走这里。布局仿 Windows 资源管理器「打开」对话框：
 * 标题栏、后退/前进/上一级、地址栏面包屑、搜索框、左侧导航窗格、
 * 右侧详细信息列表（列头排序）、底部文件名+文件类型+打开/取消、状态行。
 * 选择类控件（下拉/复选/开关/按钮/搜索/确认框）全走 Mochi
 * 玻璃组件，选中色统一 Win.SelectedSoft，不再吃 Material 默认色。
 *
 * 浏览任意目录需要「所有文件访问」权限（Android 11+ 只能跳系统设置页
 * 打开开关，不能用普通运行时弹窗申请）：跳转前先弹用途说明
 * （只在本机读取选中文件、不上传；不给也能从系统文件管理器
 * 分享/打开逐个导入），用户确认才跳本应用的设置页，返回后
 * 自动检测并刷新。无权限时仍可浏览应用专属目录。
 */

enum class PickerMode { MIDI, SOUNDFONT, SAVE, WORKSHOP_SAVE, SYNC_IMPORT }

internal data class TypeFilter(val label: String, val extensions: Set<String>?)

private fun filtersFor(
    mode: PickerMode,
    saveExtension: String,
): List<TypeFilter> = when (mode) {
    PickerMode.MIDI -> listOf(
        TypeFilter("MIDI 文件 (*.mid;*.midi;*.kar;*.rmi)", setOf("mid", "midi", "kar", "rmi")),
        TypeFilter("所有文件 (*.*)", null),
    )
    PickerMode.SOUNDFONT -> listOf(
        TypeFilter("音色库 (*.sf2)", setOf("sf2")),
        TypeFilter("所有文件 (*.*)", null),
    )
    PickerMode.WORKSHOP_SAVE -> listOf(
        TypeFilter("存档压缩包 (*.zip;*.mcworld;*.mcpack)", setOf("zip", "mcworld", "mcpack")),
        TypeFilter("所有文件 (*.*)", null),
    )
    PickerMode.SYNC_IMPORT -> listOf(
        TypeFilter("同步包 (*.json)", setOf("json")),
        TypeFilter("所有文件 (*.*)", null),
    )
    PickerMode.SAVE -> listOf(
        TypeFilter(
            saveExtension.trim().trimStart('.').uppercase(Locale.ROOT) +
                " 文件 (*." +
                saveExtension.trim().trimStart('.').lowercase(Locale.ROOT) + ")",
            setOf(saveExtension.trim().trimStart('.').lowercase(Locale.ROOT)),
        ),
        TypeFilter("所有文件 (*.*)", null),
    )
}

internal enum class SortKey { NAME, DATE, TYPE, SIZE }

private const val PREFS_NAME = "midi_player"
private const val PREF_PICKER_DIR = "picker_last_dir"
private const val PREF_PICKER_HIDDEN = "picker_show_hidden"
private const val PREF_PICKER_ACCESS_PROMPTED = "picker_access_prompted"

/** 手输文件名净化：只取最后一段，拒绝空名/./.. 与 NUL（与 SAVE 分支一致）。 */
private fun sanitizeTypedName(raw: String): String? {
    val name = raw.trim().trim('"')
        .substringAfterLast('/').substringAfterLast('\\')
        .trim()
    if (name.isBlank() || name == "." || name == ".." ||
        name.contains('\u0000')
    ) {
        return null
    }
    return name
}

private fun matchesExtensions(file: File, extensions: Set<String>?): Boolean =
    extensions == null ||
        file.extension.lowercase(Locale.ROOT) in extensions

/**
 * 手输打开目标复验：净化后必须是当前目录直属子文件（canonical 父目录
 * 严格等于当前目录 canonical，符号链接跳出目录一律拒绝）、存在、
 * 类型合当前过滤、隐藏文件需已开启显示。任一不合返回 null。
 */
private fun resolveTypedFile(
    dir: File,
    raw: String,
    extensions: Set<String>?,
    showHidden: Boolean,
): File? {
    val name = sanitizeTypedName(raw) ?: return null
    if (!showHidden && name.startsWith(".")) return null
    val dirCanonical = try {
        dir.canonicalFile
    } catch (_: Exception) {
        return null
    }
    val candidate = try {
        File(dirCanonical, name).canonicalFile
    } catch (_: Exception) {
        return null
    }
    if (candidate.parentFile?.path != dirCanonical.path) return null
    if (!candidate.isFile) return null
    if (!matchesExtensions(candidate, extensions)) return null
    return candidate
}

/**
 * SAVE 目标解析：净化 + canonical 直属校验；扩展名只追加不截断
 * （a.tar.gz -> a.tar.gz.png，不再截成 a.tar.png）；前导点剥掉
 * （.hidden -> hidden.png，不再变裸 .png）；同名目录/目录不可写拒绝。
 */
private fun resolveSaveDest(dir: File, raw: String, saveExtension: String): File? {
    val ext = saveExtension.trim().trimStart('.').lowercase(Locale.ROOT)
    if (ext.isBlank()) return null
    var name = sanitizeTypedName(raw) ?: return null
    name = name.trimStart('.').trimEnd('.').trim()
    if (name.isBlank()) return null
    if (!name.lowercase(Locale.ROOT).endsWith("." + ext)) {
        name += "." + ext
    }
    val dirCanonical = try {
        dir.canonicalFile
    } catch (_: Exception) {
        return null
    }
    if (!dirCanonical.isDirectory || !dirCanonical.canWrite()) return null
    val dest = File(dirCanonical, name)
    val destCanonical = try {
        dest.canonicalFile
    } catch (_: Exception) {
        return null
    }
    if (destCanonical.parentFile?.path != dirCanonical.path) return null
    if (destCanonical.isDirectory) return null
    return dest
}

/** path 是否位于 root 之内（含 root 本身），按路径段边界判断。 */
private fun isWithinDir(path: File, root: File): Boolean {
    val p = path.absolutePath.trimEnd('/')
    val r = root.absolutePath.trimEnd('/')
    return p == r || p.startsWith(r + "/")
}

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

internal fun storageRoot(): File = Environment.getExternalStorageDirectory()

internal fun publicDir(type: String): File =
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
    var filterIndex by rememberSaveable(mode) { mutableIntStateOf(0) }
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
    var searchQuery by rememberSaveable { mutableStateOf("") }
    var sortKey by rememberSaveable { mutableStateOf(SortKey.NAME) }
    var sortAsc by rememberSaveable { mutableStateOf(true) }
    var showHidden by remember {
        mutableStateOf(prefs.getBoolean(PREF_PICKER_HIDDEN, false))
    }
    var selected by remember { mutableStateOf<Set<File>>(emptySet()) }
    var fileNameText by rememberSaveable { mutableStateOf(suggestedName) }
    var maximized by rememberSaveable { mutableStateOf(true) }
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

    // 跳转前用途说明：先讲清为什么要、只在本机读、不给
    // 的替代路，用户确认才跳系统设置，不无声强跳
    var showAccessPurpose by remember { mutableStateOf(false) }

    fun requestAccess() {
        showAccessPurpose = true
    }

    fun doRequestAccess() {
        showAccessPurpose = false
        if (Build.VERSION.SDK_INT >= 30) {
            openAllFilesAccessSettings(context)
        } else {
            readPermissionLauncher.launch(Manifest.permission.READ_EXTERNAL_STORAGE)
        }
    }

    // 首次打开选择器若无权限：先弹用途说明，确认后才跳
    // 「所有文件访问」设置页，不让用户自己找也不无声强跳。
    // 只自动弹一次，返回后靠 ON_RESUME 检测刷新。
    LaunchedEffect(Unit) {
        hasAccess = hasAllFilesAccess(context)
        // 只在历史上第一次自动弹用途说明；用户拒绝后重开选择器
        // 只显示横幅+按钮，不再自动弹。SAVE 与当前目录在应用目录内时不需要
        // 全文件权限，同样不自动跳。
        val needsExternal = mode != PickerMode.SAVE &&
            (currentDir == null || !isWithinDir(currentDir!!, context.filesDir))
        if (!hasAccess && !autoJumped && needsExternal &&
            !prefs.getBoolean(PREF_PICKER_ACCESS_PROMPTED, false)
        ) {
            autoJumped = true
            prefs.edit().putBoolean(PREF_PICKER_ACCESS_PROMPTED, true).apply()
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
                    val now = hasAllFilesAccess(context)
                    if (now != hasAccess) {
                        hasAccess = now
                        accessTick += 1
                    }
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
        selected = emptySet()
        overwriteConfirm = null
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
        selected = emptySet()
        overwriteConfirm = null
    }
    fun goForward() {
        val target = forwardStack.lastOrNull() ?: return
        forwardStack = forwardStack.dropLast(1)
        backStack = backStack + currentDir
        currentDir = target
        searchQuery = ""
        selected = emptySet()
        overwriteConfirm = null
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
        // 只在有已选时同步文件名：手改文件名会清已选，若空选也同步
        // 会把用户刚输入的内容抹掉。清选场景在各清选处显式清文件名。
        if (selected.isEmpty()) return@LaunchedEffect
        if (mode == PickerMode.SAVE) {
            // 保存模式点已有文件 = 填入其名（覆盖保存）
            selected.firstOrNull()?.let { fileNameText = it.name }
        } else {
            fileNameText = selected.sortedBy { it.name.lowercase() }
                .joinToString("; ") { it.name }
        }
    }
    // 排序不在加载键内：改排序只在内存重排（sortedEntries），不重读目录。
    LaunchedEffect(
        currentDir, showHidden, filterIndex, searchQuery, accessTick,
    ) {
        loading = true
        if (searchQuery.isNotBlank()) delay(250)
        val result = withContext(Dispatchers.IO) {
            loadEntries(
                dir = currentDir,
                query = searchQuery.trim(),
                extensions = filter.extensions,
                showHidden = showHidden,
                sortKey = SortKey.NAME,
                sortAsc = true,
                libraryDir = libraryDir,
                soundFontDir = soundFontDir,
                isCancelled = { !isActive },
            )
        }
        // 已被更新的搜索/导航取消时丢弃旧结果，防旧遍历覆盖新列表
        ensureActive()
        entries = result.first
        loadError = result.second
        loading = false
    }
    val sortedEntries = remember(entries, sortKey, sortAsc) {
        sortEntries(entries, sortKey, sortAsc)
    }

    val navPlaces = remember(hasAccess) {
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
            val dest = resolveSaveDest(dir, fileNameText, saveExtension)
                ?: return
            if (dest.exists()) {
                val confirmed = overwriteConfirm
                val sameTarget = confirmed != null && try {
                    confirmed.canonicalPath == dest.canonicalPath
                } catch (_: Exception) {
                    false
                }
                if (!sameTarget) {
                    overwriteConfirm = dest
                    return
                }
            }
            overwriteConfirm = null
            onPick(listOf(dest))
            return
        }
        if (selected.isNotEmpty()) {
            // 复验：选中必须仍在当前过滤结果内、存在、类型合过滤、
            // 隐藏规则合规；任一失效先剔除并停下，绝不导入看不见的旧选
            val visiblePaths = entries.mapTo(HashSet()) { it.absolutePath }
            val valid = selected.filter { file ->
                file.absolutePath in visiblePaths && file.isFile &&
                    matchesExtensions(file, filter.extensions) &&
                    (showHidden || !file.name.startsWith("."))
            }
            if (valid.size != selected.size) {
                selected = valid.toSet()
                if (valid.isEmpty()) fileNameText = ""
                return
            }
            onPick(valid.sortedBy { it.name.lowercase(Locale.ROOT) })
            return
        }
        // 文件名框手输：净化 + canonical 直属 + 类型校验后才打开
        val dir = currentDir ?: return
        val candidate = resolveTypedFile(
            dir, fileNameText, filter.extensions, showHidden,
        ) ?: return
        onPick(listOf(candidate))
    }
    val canOpen = remember(
        mode, currentDir, fileNameText, selected, entries,
        filterIndex, showHidden, saveExtension,
    ) {
        if (mode == PickerMode.SAVE) {
            val dir = currentDir
            dir != null &&
                resolveSaveDest(dir, fileNameText, saveExtension) != null
        } else if (selected.isNotEmpty()) {
            val visiblePaths = entries.mapTo(HashSet()) { it.absolutePath }
            selected.all { file ->
                file.absolutePath in visiblePaths && file.isFile &&
                    matchesExtensions(file, filter.extensions) &&
                    (showHidden || !file.name.startsWith("."))
            }
        } else {
            val dir = currentDir
            dir != null && resolveTypedFile(
                dir, fileNameText, filter.extensions, showHidden,
            ) != null
        }
    }

    // 搜索词变更统一入口：MochiSearchBar 输入与取消钮都走这里，
    // 改词即清已选/覆盖确认，防导入看不见的旧选（与旧版一致）。
    fun onSearchChange(value: String) {
        if (value != searchQuery) {
            searchQuery = value
            selected = emptySet()
            overwriteConfirm = null
            if (mode != PickerMode.SAVE) {
                fileNameText = ""
            }
        }
    }

    // 跳转前用途说明：Mochi 玻璃确认框，文案与动作与
    // 旧确认框逐字一致；点了先执行 onClick 再回调关框。
    MochiConfirmationDialog(
        visible = showAccessPurpose,
        onDismissRequest = { showAccessPurpose = false },
        title = "需要「所有文件访问」权限",
        message = "用途：只在本机浏览目录，读取你选中的 " +
            "MIDI、音色库、存档或同步包文件" +
            "（保存时写入你选的位置），" +
            "只在本机读取处理，不上传。\n\n" +
            "不给也能用：可从系统文件管理器把文件" +
            "分享/打开到本应用逐个导入，也可浏览" +
            "应用曲库/音色库目录；只是不能在本" +
            "选择器里浏览全部目录。\n\n" +
            "点「继续」将跳到系统设置页，打开" +
            "开关后返回即可浏览。",
        actions = persistentListOf(
            MochiDialogAction(
                label = "继续去系统设置",
                role = MochiDialogActionRole.Primary,
                onClick = { doRequestAccess() },
            ),
            MochiDialogAction(
                label = "暂不",
                role = MochiDialogActionRole.Cancel,
            ),
        ),
    )
    Dialog(
        onDismissRequest = onDismiss,
        properties = DialogProperties(
            usePlatformDefaultWidth = false,
            // 边到边：窗口铺满屏幕，内边距由 safeContent 自己算（含键盘区，文件名行不被键盘盖）；
            // 此前 decor 占位 + 全屏排版叠加，底部两行被顶出屏幕
            decorFitsSystemWindows = false,
        ),
    ) {
        BoxWithConstraints(
            Modifier.fillMaxSize()
                .windowInsetsPadding(WindowInsets.safeContent),
        ) {
            // 窄屏边距 12：360dp 屏旧 28x2 只剩 304 内宽，
            // 导航行三钮+200 搜索框必然溢出裁切。
            // maxWidth 只在 BoxWithConstraints 内容作用域可用，
            // 不能写进它自己的 Modifier 参数（编译 unresolved）
            Box(
                Modifier.fillMaxSize().padding(
                    if (maximized) {
                        0.dp
                    } else if (maxWidth < 560.dp) {
                        12.dp
                    } else {
                        28.dp
                    },
                ),
            ) {
            MochiSurface(
                // 透底修复（26.4.5 P0）：Win.Panel 深色仅 6%
                // alpha，对话框几乎全透、下层窗口锐利透出；
                // 改 DialogGlass 92% 与其它对话框一致。
                // 容器换 MochiSurface（不可点档），玻璃底不变。
                color = Win.DialogGlass,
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
                            fontSize = 14.sp,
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
                        PickerNavIconButton(
                            description = "后退",
                            enabled = backStack.isNotEmpty(),
                            onClick = { goBack() },
                        ) {
                            Icon(
                                Icons.Filled.ArrowBack, null,
                                tint = if (backStack.isNotEmpty()) {
                                    Win.TextMain
                                } else {
                                    Win.TextDisabled
                                },
                                modifier = Modifier.size(20.dp),
                            )
                        }
                        PickerNavIconButton(
                            description = "前进",
                            enabled = forwardStack.isNotEmpty(),
                            onClick = { goForward() },
                        ) {
                            Icon(
                                Icons.Filled.ArrowForward, null,
                                tint = if (forwardStack.isNotEmpty()) {
                                    Win.TextMain
                                } else {
                                    Win.TextDisabled
                                },
                                modifier = Modifier.size(20.dp),
                            )
                        }
                        PickerNavIconButton(
                            description = "上一级",
                            enabled = currentDir != null,
                            onClick = { goUp() },
                        ) {
                            Text(
                                "↑",
                                color = if (currentDir != null) {
                                    Win.TextMain
                                } else {
                                    Win.TextDisabled
                                },
                                fontSize = 16.sp,
                                fontWeight = FontWeight.Bold,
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
                            val crumbs = remember(currentDir) {
                                breadcrumbs(currentDir, context.filesDir)
                            }
                            crumbs.forEachIndexed { index, crumb ->
                                if (index > 0) {
                                    Icon(
                                        Icons.Filled.ChevronRight, null,
                                        tint = Win.TextDim,
                                        modifier = Modifier.size(16.dp),
                                    )
                                }
                                // 面包屑段：MochiSurface 整段可点，
                                // 当前段（末段）SelectedSoft 底+粗体。
                                val isCurrentCrumb =
                                    index == crumbs.lastIndex
                                MochiSurface(
                                    modifier = Modifier.semantics {
                                        contentDescription =
                                            "转到 " + crumb.first
                                        if (isCurrentCrumb) {
                                            stateDescription = "当前目录"
                                        }
                                    },
                                    shape = RoundedCornerShape(10.dp),
                                    color = if (isCurrentCrumb) {
                                        Win.SelectedSoft
                                    } else {
                                        Color.Transparent
                                    },
                                    contentColor = Win.TextMain,
                                    onClick = { navigateTo(crumb.second) },
                                ) {
                                    Box(
                                        Modifier.padding(
                                            horizontal = 8.dp,
                                            vertical = 6.dp,
                                        ),
                                    ) {
                                        Text(
                                            crumb.first,
                                            color = Win.TextMain,
                                            fontSize = 14.sp,
                                            fontWeight = if (isCurrentCrumb) {
                                                FontWeight.Bold
                                            } else {
                                                FontWeight.Normal
                                            },
                                            maxLines = 1,
                                        )
                                    }
                                }
                            }
                        }
                        Spacer(Modifier.width(8.dp))
                        // 搜索：MochiSearchBar（清除钮+聚焦取消钮），
                        // 高 48 与导航钮同档；取消走 onSearchChange
                        // 同样清已选，不绕过旧逻辑。
                        MochiSearchBar(
                            query = searchQuery,
                            onQueryChange = { onSearchChange(it) },
                            modifier = Modifier
                                .widthIn(min = 72.dp, max = 200.dp)
                                .semantics {
                                    contentDescription = "搜索文件"
                                },
                            placeholder = "搜索",
                            cancelText = "清除搜索",
                            onCancel = { onSearchChange("") },
                            height = 48.dp,
                        )
                    }
                    PickerDivider()
                    // 无权限提示：文案写清只能跳系统页打开开关
                    if (!hasAccess) {
                        Row(
                            Modifier.fillMaxWidth()
                                .background(Win.SelectedSoft)
                                .padding(horizontal = 14.dp, vertical = 10.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Column(Modifier.weight(1f)) {
                                Text(
                                    "需要「所有文件访问」权限才能浏览全部目录",
                                    fontSize = 14.sp,
                                    fontWeight = FontWeight.Bold,
                                    color = Win.TextMain,
                                )
                                Text(
                                    "用途只在本机读取你选中的文件，不上传；" +
                                        "不给也能从系统文件管理器分享/打开" +
                                        "逐个导入。这个权限不能用普通弹窗" +
                                        "申请：点按钮先看说明，再跳系统页" +
                                        "打开开关后返回，即可浏览。" +
                                        "未授权时只能浏览应用曲库/音色库目录。",
                                    fontSize = 12.sp,
                                    color = Win.TextDim,
                                )
                            }
                            Spacer(Modifier.width(12.dp))
                            PickerMochiButton(
                                text = "申请全部文件访问",
                                primary = true,
                                onClick = { requestAccess() },
                            )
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
                                        fontSize = 12.sp,
                                        fontWeight = FontWeight.Medium,
                                        color = Win.TextDim,
                                        modifier = Modifier.padding(
                                            horizontal = 10.dp, vertical = 6.dp,
                                        ),
                                    )
                                    navPlaces.forEach { place ->
                                        val isCurrent =
                                            currentDir?.absolutePath ==
                                                place.dir.absolutePath
                                        // 左导航项：MochiSurface 整行可点，
                                        // 当前位置 SelectedSoft 底。
                                        MochiSurface(
                                            modifier = Modifier.fillMaxWidth()
                                                .semantics {
                                                    contentDescription =
                                                        place.label
                                                    stateDescription =
                                                        if (isCurrent) {
                                                            "当前目录"
                                                        } else {
                                                            "未选中"
                                                        }
                                                },
                                            shape = RoundedCornerShape(10.dp),
                                            color = if (isCurrent) {
                                                Win.SelectedSoft
                                            } else {
                                                Color.Transparent
                                            },
                                            contentColor = Win.TextMain,
                                            onClick = {
                                                navigateTo(place.dir)
                                            },
                                        ) {
                                            Row(
                                                Modifier.fillMaxWidth()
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
                                                        Win.TextMain
                                                    } else {
                                                        Win.TextDim
                                                    },
                                                    modifier =
                                                        Modifier.size(20.dp),
                                                )
                                                Spacer(Modifier.width(10.dp))
                                                Text(
                                                    place.label,
                                                    color = Win.TextMain,
                                                    fontSize = 14.sp,
                                                    fontWeight = if (isCurrent) {
                                                        FontWeight.Bold
                                                    } else {
                                                        FontWeight.Normal
                                                    },
                                                    maxLines = 1,
                                                    overflow =
                                                        TextOverflow.Ellipsis,
                                                )
                                            }
                                        }
                                    }
                                }
                                MochiVerticalDivider(
                                    Modifier.fillMaxHeight(),
                                    color = Win.Border,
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
                                PickerDivider()
                                when {
                                    loading -> Box(
                                        Modifier.weight(1f).fillMaxWidth()
                                            .padding(horizontal = 48.dp),
                                        contentAlignment = Alignment.Center,
                                    ) {
                                        // 加载：Mochi 波浪进度（不定值扫过），
                                        // 与下载进度同组件。
                                        MochiWavyProgressBar(
                                            progress = null,
                                            modifier = Modifier
                                                .widthIn(max = 220.dp)
                                                .fillMaxWidth()
                                                .semantics {
                                                    contentDescription =
                                                        "正在加载文件列表"
                                                },
                                            color = Win.AccentBright,
                                            trackColor = Win.ButtonBg,
                                        )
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
                                            MochiEmptyState(
                                                title = "无法读取此目录",
                                                message = loadError ?: "",
                                                modifier = Modifier.semantics {
                                                    liveRegion =
                                                        LiveRegionMode.Polite
                                                    contentDescription =
                                                        loadError ?: ""
                                                },
                                                icon = {
                                                    Icon(
                                                        Icons.Filled.Folder,
                                                        contentDescription =
                                                            null,
                                                        tint = Win.TextDim,
                                                        modifier = Modifier
                                                            .size(28.dp),
                                                    )
                                                },
                                            )
                                            if (!hasAccess) {
                                                Spacer(Modifier.height(12.dp))
                                                PickerMochiButton(
                                                    text = "申请全部文件访问",
                                                    primary = true,
                                                    onClick = {
                                                        requestAccess()
                                                    },
                                                )
                                            }
                                        }
                                    }
                                    entries.isEmpty() -> Box(
                                        Modifier.weight(1f).fillMaxWidth()
                                            .padding(20.dp),
                                        contentAlignment = Alignment.Center,
                                    ) {
                                        // 空态：MochiEmptyState 模糊淡入，
                                        // 保留读屏 polite 播报。
                                        val emptyTitle =
                                            if (searchQuery.isNotBlank()) {
                                                "没有找到匹配「" +
                                                    searchQuery + "」的文件"
                                            } else {
                                                "此文件夹为空"
                                            }
                                        MochiEmptyState(
                                            title = emptyTitle,
                                            message =
                                                if (searchQuery.isNotBlank()) {
                                                    "换个关键词，或在底部" +
                                                        "切换文件类型"
                                                } else {
                                                    "或没有符合当前类型的" +
                                                        "文件"
                                                },
                                            modifier = Modifier.semantics {
                                                liveRegion =
                                                    LiveRegionMode.Polite
                                                contentDescription = emptyTitle
                                            },
                                            icon = {
                                                Icon(
                                                    Icons.Filled.Folder,
                                                    contentDescription = null,
                                                    tint = Win.TextDim,
                                                    modifier =
                                                        Modifier.size(28.dp),
                                                )
                                            },
                                        )
                                    }
                                    else -> LazyColumn(
                                        Modifier.weight(1f).fillMaxWidth()
                                            .background(Win.LaneEven)
                                            .padding(horizontal = 6.dp, vertical = 4.dp),
                                    ) {
                                        items(
                                            sortedEntries,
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
                                                        mode != PickerMode.SAVE &&
                                                        file.isFile &&
                                                        matchesExtensions(
                                                            file,
                                                            filter.extensions,
                                                        )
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
                    PickerDivider()
                    // 底部：文件名 + 文件类型下拉 + 打开/取消。
                    // 响应式（26.4.5 P0）：窄屏（<560dp）拆两行，
                    // 文件名独占一行、类型/打开/取消第二行；
                    // 旧版单行硬挤，输入框被压到几乎不可用。
                    val fileNameField: @Composable (Modifier) -> Unit =
                        { mod ->
                            // 文件名：MochiTextField 胶囊（48 高与
                            // 按钮同档）；无清除钮（与工坊输出名同
                            // 口径），手改清已选/覆盖确认逻辑不变。
                            MochiTextField(
                                value = fileNameText,
                                onValueChange = { value ->
                                    fileNameText = value
                                    // 手改文件名后旧已选/覆盖确认一律失效：
                                    // 打开走手输校验，保存需重新确认覆盖
                                    if (mode == PickerMode.SAVE) {
                                        overwriteConfirm = null
                                    } else if (selected.isNotEmpty()) {
                                        selected = emptySet()
                                    }
                                },
                                modifier = mod.heightIn(min = 48.dp)
                                    .semantics {
                                        contentDescription = "文件名"
                                    },
                                placeholder = "文件名",
                                singleLine = true,
                                clearButton = false,
                                textStyle = TextStyle(
                                    color = Win.TextMain,
                                    fontSize = 14.sp,
                                ),
                                colors = MochiTextFieldDefaults.colors(
                                    container = Win.PanelHigh,
                                    content = Win.TextMain,
                                    placeholder = Win.TextDim,
                                    cursor = Win.AccentBright,
                                    icon = Win.TextDim,
                                    error = Win.Danger,
                                    errorContainer = Win.PanelHigh,
                                    supporting = Win.TextDim,
                                ),
                            )
                        }
                    val typeButton: @Composable (Modifier) -> Unit =
                        { mod ->
                            Box(mod) {
                                // 文件类型：Mochi 玻璃胶囊触发钮，
                                // 菜单走 LatestMenu（A 线 Mochi 换芯，
                                // 签名兼容；面板方向由库锚定触发区
                                // 决定，旧 offsetYDp 不再传）。
                                MochiButton(
                                    onClick = { typeMenuExpanded = true },
                                    modifier = Modifier.semantics(
                                        mergeDescendants = true,
                                    ) {
                                        contentDescription =
                                            "文件类型：" + filter.label
                                        stateDescription =
                                            if (typeMenuExpanded) {
                                                "已展开"
                                            } else {
                                                "已收起"
                                            }
                                    },
                                    style = MochiButtonStyle.Glass,
                                    cornerRadius = 24.dp,
                                    contentPadding = PaddingValues(
                                        horizontal = 16.dp, vertical = 0.dp,
                                    ),
                                    minHeight = 48.dp,
                                ) {
                                    Text(
                                        filter.label,
                                        color = Win.TextMain,
                                        fontSize = 13.sp,
                                        maxLines = 1,
                                        overflow = TextOverflow.Ellipsis,
                                    )
                                    Spacer(Modifier.width(6.dp))
                                    Text(
                                        "▾",
                                        color = Win.TextDim,
                                        fontSize = 13.sp,
                                    )
                                }
                                LatestMenu(
                                    expanded = typeMenuExpanded,
                                    onDismiss = { typeMenuExpanded = false },
                                    entries = filters.mapIndexed { index, item ->
                                        MenuEntry(
                                            label = item.label,
                                            checked = index == filterIndex,
                                        ) {
                                            filterIndex = index
                                            selected = emptySet()
                                            overwriteConfirm = null
                                            if (mode != PickerMode.SAVE) {
                                                fileNameText = ""
                                            }
                                        }
                                    },
                                )
                            }
                        }
                    val openButton: @Composable () -> Unit = {
                            PickerMochiButton(
                                text = if (mode == PickerMode.SAVE) {
                                    "保存(S)"
                                } else {
                                    "打开(O)"
                                },
                                primary = true,
                                enabled = canOpen,
                                onClick = { confirmPick() },
                            )
                    }
                    val cancelButton: @Composable () -> Unit = {
                            PickerMochiButton(
                                text = "取消",
                                primary = false,
                                onClick = onDismiss,
                            )
                    }
                    BoxWithConstraints(
                        Modifier.fillMaxWidth().background(Win.ToolBar)
                            .padding(horizontal = 12.dp, vertical = 10.dp),
                    ) {
                        if (maxWidth < 560.dp) {
                            Column(
                                verticalArrangement =
                                    Arrangement.spacedBy(8.dp),
                            ) {
                                Row(
                                    verticalAlignment =
                                        Alignment.CenterVertically,
                                ) {
                                    Text("文件名(N):",
                                        color = Win.TextMain,
                                        fontSize = 14.sp)
                                    Spacer(Modifier.width(8.dp))
                                    fileNameField(Modifier.weight(1f))
                                }
                                Row(
                                    Modifier.fillMaxWidth(),
                                    horizontalArrangement =
                                        Arrangement.SpaceBetween,
                                    verticalAlignment =
                                        Alignment.CenterVertically,
                                ) {
                                    typeButton(
                                        Modifier.weight(1f, fill = false),
                                    )
                                    Row(
                                        horizontalArrangement =
                                            Arrangement.spacedBy(8.dp),
                                        verticalAlignment =
                                            Alignment.CenterVertically,
                                    ) {
                                        openButton()
                                        cancelButton()
                                    }
                                }
                            }
                        } else {
                            Row(
                                verticalAlignment =
                                    Alignment.CenterVertically,
                            ) {
                                Text("文件名(N):", color = Win.TextMain, fontSize = 14.sp)
                                Spacer(Modifier.width(8.dp))
                                fileNameField(Modifier.weight(1f))
                                Spacer(Modifier.width(10.dp))
                                typeButton(
                                    Modifier.widthIn(max = 300.dp),
                                )
                                Spacer(Modifier.width(10.dp))
                                openButton()
                                Spacer(Modifier.width(8.dp))
                                cancelButton()
                            }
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
                            fontSize = 12.sp,
                            color = Win.TextDim,
                            modifier = Modifier.weight(1f),
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                        if (overwriteConfirm != null) {
                            Text(
                                "「" + overwriteConfirm!!.name +
                                    "」已存在，再点一次保存将覆盖",
                                fontSize = 12.sp,
                                color = Win.Danger,
                                modifier = Modifier.padding(end = 10.dp),
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                        }
                        // 显示隐藏：整段 toggleable + MochiSwitch
                        // 只显示（与设置开关行同惯用法），标签与
                        // 开关同热区；切换清已选/落盘逻辑不变。
                        Row(
                            Modifier.heightIn(min = 40.dp)
                                .clip(RoundedCornerShape(24.dp))
                                .toggleable(
                                    value = showHidden,
                                    interactionSource = remember {
                                        MutableInteractionSource()
                                    },
                                    indication = null,
                                    enabled = true,
                                    role = Role.Switch,
                                ) { value ->
                                    showHidden = value
                                    selected = emptySet()
                                    overwriteConfirm = null
                                    if (mode != PickerMode.SAVE) {
                                        fileNameText = ""
                                    }
                                    prefs.edit()
                                        .putBoolean(
                                            PREF_PICKER_HIDDEN, value,
                                        )
                                        .apply()
                                }
                                .padding(horizontal = 8.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Text(
                                "显示隐藏文件",
                                fontSize = 12.sp,
                                color = Win.TextDim,
                            )
                            Spacer(Modifier.width(6.dp))
                            MochiSwitch(
                                checked = showHidden,
                                onCheckedChange = null,
                                enabled = true,
                            )
                        }
                    }
                }
            }
            }
        }
    }
}

/** 选择器分隔线：1dp Win.Border（无 Mochi 横线组件实证，不编 API）。 */
@Composable
private fun PickerDivider() {
    Box(Modifier.fillMaxWidth().height(1.dp).background(Win.Border))
}

/**
 * 选择器 Mochi 按钮配色：坐在已定底的工具栏/横幅上，底色半透明
 * 透出下层（与壳层 shellMochiColors 同口径），按压/高光由库给。
 */
private fun pickerMochiColors(
    container: Color,
    content: Color,
    outline: Color = Color.Transparent,
): MochiButtonColors = MochiButtonColors(
    container = container,
    content = content,
    outline = outline,
    pressedContainer = Win.SelectedSoft,
    glow = Color.White.copy(alpha = 0.22f),
    disabledContainer = container,
    disabledContent = content.copy(alpha = 0.38f),
)

/** 导航图标钮（后退/前进/上一级）：MochiIconButton 48 触控档。 */
@Composable
private fun PickerNavIconButton(
    description: String,
    enabled: Boolean,
    onClick: () -> Unit,
    content: @Composable () -> Unit,
) {
    MochiIconButton(
        onClick = onClick,
        modifier = Modifier.semantics(mergeDescendants = true) {
            contentDescription = description
            if (!enabled) stateDescription = "已禁用"
        },
        enabled = enabled,
        style = MochiButtonStyle.Tonal,
        colors = pickerMochiColors(
            container = Win.ButtonBg,
            content = if (enabled) Win.TextMain else Win.TextDisabled,
            outline = Win.ButtonBorder,
        ),
        size = 48.dp,
    ) {
        content()
    }
}

/**
 * 选择器主/次按钮：主操作 ProminentGlass、次操作 Glass
 * （与 Ui2PrimaryButton/Ui2GhostButton 同档），高 48 胶囊。
 */
@Composable
private fun PickerMochiButton(
    text: String,
    primary: Boolean,
    modifier: Modifier = Modifier,
    enabled: Boolean = true,
    onClick: () -> Unit,
) {
    MochiButton(
        onClick = onClick,
        modifier = modifier.heightIn(min = 48.dp)
            .semantics(mergeDescendants = true) {
                contentDescription = text
                if (!enabled) stateDescription = "已禁用"
            },
        enabled = enabled,
        style = if (primary) {
            MochiButtonStyle.ProminentGlass
        } else {
            MochiButtonStyle.Glass
        },
        cornerRadius = 24.dp,
        contentPadding = PaddingValues(
            horizontal = 16.dp, vertical = 0.dp,
        ),
        minHeight = 48.dp,
    ) {
        Text(
            text,
            color = when {
                primary -> Color.Unspecified
                !enabled -> Win.TextDisabled
                else -> Win.TextMain
            },
            fontSize = 14.sp,
            fontWeight = if (primary) {
                FontWeight.Bold
            } else {
                FontWeight.SemiBold
            },
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
        )
    }
}
