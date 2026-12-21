@file:OptIn(ExperimentalMaterial3Api::class, ExperimentalFoundationApi::class)

package ci.kz.kotiya.mcmusic

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.Settings
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.Checkbox
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.ExposedDropdownMenuBox
import androidx.compose.material3.ExposedDropdownMenuDefaults
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.MenuDefaults
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import java.io.File
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext

/**
 * 自研 Windows 11 风格文件对话框（打开/保存），替代系统官方选择器。
 * 骨架照 Windows：标题栏、地址栏面包屑、搜索、左侧导航、详细信息列表
 * （名称/修改日期/类型/大小可排序）、底部文件名 + 类型下拉 + 打开/保存/取消。
 * 控件本身全部 Material 3 原生样式（大圆角、涟漪、选中胶囊+对勾）。
 * 直接读写真实文件路径，扩展名由本对话框精确控制，不会被系统改后缀。
 */

enum class WinDialogMode { OPEN, SAVE }

/** 文件类型过滤项：extensions 为小写扩展名（不带点），空列表表示所有文件。 */
data class WinFileType(val label: String, val extensions: List<String>)

data class WinDialogRequest(
    val title: String,
    val mode: WinDialogMode,
    val multiSelect: Boolean = false,
    val types: List<WinFileType> = listOf(WinFileType("所有文件 (*.*)", emptyList())),
    val initialFileName: String = "",
    val confirmLabel: String = if (mode == WinDialogMode.SAVE) "保存" else "打开",
)

private enum class WinSortKey { NAME, DATE, TYPE, SIZE }

private data class WinNavEntry(val label: String, val dir: File)

/**
 * 列表行数据：isDirectory/大小/修改时间在 IO 线程预读，
 * 主线程组合时不再逐行 stat 文件（大目录滚动不卡）。
 */
private data class WinFileEntry(
    val file: File,
    val isDirectory: Boolean,
    val sizeBytes: Long,
    val modifiedAt: Long,
)

/** 目录读取结果：区分「空目录」与「读不了」（已删除/无权限）。 */
private data class WinListing(
    val entries: List<WinFileEntry>,
    val rawCount: Int,
    val unreadable: Boolean,
)

/** 是否已拿到「所有文件访问」权限（Android 11 以下靠旧存储权限模型，视为可用）。 */
fun hasAllFilesAccess(): Boolean =
    Build.VERSION.SDK_INT < Build.VERSION_CODES.R ||
        Environment.isExternalStorageManager()

/** 跳到本应用的「所有文件访问」开关页。 */
fun openAllFilesAccessSettings(context: Context) {
    if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) return
    val appIntent = Intent(
        Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION,
        Uri.parse("package:" + context.packageName),
    )
    try {
        context.startActivity(appIntent)
    } catch (_: Exception) {
        try {
            context.startActivity(Intent(Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION))
        } catch (_: Exception) {
            // 个别 ROM 没有该设置页，忽略，用户可在系统设置里手动开。
        }
    }
}

@Composable
fun WinFileDialog(
    request: WinDialogRequest,
    onDismiss: () -> Unit,
    onConfirm: (List<File>) -> Unit,
) {
    val context = LocalContext.current
    val configuration = LocalConfiguration.current
    // 分屏/窄窗/矮窗（横屏分屏）时对话框进入紧凑排布：
    // 藏次要标签、缩短按钮文案，把高度留给文件列表。
    val compactDialog = configuration.screenWidthDp < 560 ||
        configuration.screenHeightDp < 520
    // 授权状态要能刷新：用户去系统设置开了开关再回来，对话框还开着，
    // 只在组合时读一次的话横幅与导航永远停在未授权状态。轮询检测变化。
    var granted by remember { mutableStateOf(hasAllFilesAccess()) }
    LaunchedEffect(Unit) {
        while (true) {
            delay(800)
            val now = hasAllFilesAccess()
            if (now != granted) granted = now
        }
    }

    // 首次打开且未授权：自动跳一次授权开关页（只跳一次，之后靠横幅按钮）。
    LaunchedEffect(Unit) {
        if (!granted) {
            val prefs = context.getSharedPreferences("mc_music_workshop", Context.MODE_PRIVATE)
            if (!prefs.getBoolean("win_dialog_perm_prompted", false)) {
                prefs.edit().putBoolean("win_dialog_perm_prompted", true).apply()
                openAllFilesAccessSettings(context)
            }
        }
    }

    val navEntries = remember(granted) { buildNavEntries(context, granted) }
    var selectedPaths by remember { mutableStateOf<Set<String>>(emptySet()) }
    var fileNameText by remember { mutableStateOf(request.initialFileName) }
    var searchQuery by remember { mutableStateOf("") }
    var currentDir by remember {
        mutableStateOf(
            lastDialogDir(context, granted) ?: defaultStartDir(context, granted, request.mode),
        )
    }
    // 刚拿到授权且还停在应用目录时，自动切到下载目录（用户授权就是为了看公共文件夹）。
    var wasGranted by remember { mutableStateOf(granted) }
    LaunchedEffect(granted) {
        if (granted && !wasGranted &&
            currentDir.absolutePath.startsWith(context.filesDir.absolutePath)
        ) {
            currentDir = defaultStartDir(context, granted = true, request.mode)
            selectedPaths = emptySet()
        }
        wasGranted = granted
    }
    var backStack by remember { mutableStateOf<List<File>>(emptyList()) }
    var forwardStack by remember { mutableStateOf<List<File>>(emptyList()) }
    // 排序方式跨次打开记住（进程被杀后重开对话框也不重置）。
    var sortKey by remember {
        mutableStateOf(
            WinSortKey.values().firstOrNull {
                it.name == context.getSharedPreferences(
                    "mc_music_workshop", Context.MODE_PRIVATE,
                ).getString("win_dialog_sort_key", WinSortKey.NAME.name)
            } ?: WinSortKey.NAME,
        )
    }
    var sortAscending by remember {
        mutableStateOf(
            context.getSharedPreferences("mc_music_workshop", Context.MODE_PRIVATE)
                .getBoolean("win_dialog_sort_asc", true),
        )
    }
    LaunchedEffect(sortKey, sortAscending) {
        context.getSharedPreferences("mc_music_workshop", Context.MODE_PRIVATE)
            .edit()
            .putString("win_dialog_sort_key", sortKey.name)
            .putBoolean("win_dialog_sort_asc", sortAscending)
            .apply()
    }
    var typeIndex by remember { mutableIntStateOf(0) }
    var errorText by remember { mutableStateOf<String?>(null) }
    var refreshTick by remember { mutableIntStateOf(0) }
    var pendingOverwrite by remember { mutableStateOf<File?>(null) }
    var showNewFolder by remember { mutableStateOf(false) }

    fun navigateTo(dir: File) {
        if (dir.absolutePath == currentDir.absolutePath) return
        backStack = backStack + currentDir
        forwardStack = emptyList()
        currentDir = dir
        selectedPaths = emptySet()
        // 搜索只针对当前文件夹：换目录不清掉的话新目录会莫名显示为空。
        searchQuery = ""
        errorText = null
        saveLastDialogDir(context, dir)
    }

    /** 后退/前进/上一级共用的目录切换（同样清搜索与选择）。 */
    fun jumpTo(dir: File) {
        currentDir = dir
        selectedPaths = emptySet()
        searchQuery = ""
        errorText = null
        saveLastDialogDir(context, dir)
    }

    val selectedType = request.types.getOrElse(typeIndex) { request.types.first() }

    // 目录读取+过滤+排序+元数据全部在 IO 线程：大目录不在主线程逐个 stat。
    val listingState = produceState<WinListing?>(
        null, currentDir, refreshTick, selectedType, searchQuery, sortKey, sortAscending,
    ) {
        value = null
        value = withContext(Dispatchers.IO) {
            val children = try {
                if (currentDir.isDirectory) currentDir.listFiles() else null
            } catch (_: Exception) {
                null
            }
            if (children == null) {
                // 目录已删除/无权限/不是目录：与「空目录」明确区分。
                WinListing(emptyList(), rawCount = 0, unreadable = true)
            } else {
                val query = searchQuery.trim()
                val entries = children.asSequence()
                    .filter { file -> !file.isHidden }
                    .filter { file ->
                        query.isBlank() || file.name.contains(query, ignoreCase = true)
                    }
                    .filter { file ->
                        file.isDirectory || selectedType.extensions.isEmpty() ||
                            file.extension.lowercase(Locale.US) in selectedType.extensions
                    }
                    .map { file ->
                        val isDir = file.isDirectory
                        WinFileEntry(
                            file = file,
                            isDirectory = isDir,
                            sizeBytes = if (isDir) 0L else file.length(),
                            modifiedAt = file.lastModified(),
                        )
                    }
                    .toList()
                val comparator = when (sortKey) {
                    WinSortKey.NAME ->
                        compareBy<WinFileEntry> { it.file.name.lowercase(Locale.US) }
                    WinSortKey.DATE -> compareBy { it.modifiedAt }
                    WinSortKey.TYPE -> compareBy {
                        if (it.isDirectory) "" else it.file.extension.lowercase(Locale.US)
                    }
                    WinSortKey.SIZE -> compareBy { if (it.isDirectory) -1L else it.sizeBytes }
                }
                val sorted = if (sortAscending) entries.sortedWith(comparator)
                else entries.sortedWith(comparator.reversed())
                // 文件夹始终排在文件前面（同 Windows 资源管理器默认观感）。
                WinListing(
                    entries = sorted.filter { it.isDirectory } +
                        sorted.filter { !it.isDirectory },
                    rawCount = children.size,
                    unreadable = false,
                )
            }
        }
    }
    val listing = listingState.value
    val visibleFiles = listing?.entries ?: emptyList()

    fun selectedFiles(): List<File> =
        selectedPaths.map { path -> File(path) }.filter { it.isFile }

    fun confirmOpen() {
        val chosen = selectedFiles()
        if (chosen.isNotEmpty()) {
            saveLastDialogDir(context, currentDir)
            onConfirm(if (request.multiSelect) chosen else listOf(chosen.first()))
            return
        }
        // 没点选时，尝试按文件名输入框在当前目录找。
        // 只接受纯文件名：带 / 或 .. 的输入不能跳出当前目录，
        // 扩展名也必须符合当前类型过滤（不能绕过过滤打开别的文件）。
        val typed = fileNameText.trim()
        if (typed.isNotEmpty()) {
            if (typed.contains('/') || typed.contains('\\') ||
                typed == "." || typed == ".."
            ) {
                errorText = "请输入文件名，不要带路径"
                return
            }
            val candidate = File(currentDir, typed)
            val extOk = selectedType.extensions.isEmpty() ||
                candidate.extension.lowercase(Locale.US) in selectedType.extensions
            if (candidate.isFile && extOk) {
                saveLastDialogDir(context, currentDir)
                onConfirm(listOf(candidate))
                return
            }
            if (candidate.isFile && !extOk) {
                errorText = "「$typed」不符合当前文件类型"
                return
            }
        }
        errorText = "请先选择文件"
    }

    fun confirmSave() {
        val typed = fileNameText.trim()
        if (typed.isEmpty()) {
            errorText = "请输入文件名"
            return
        }
        val problem = fileNameProblem(typed)
        if (problem != null) {
            errorText = problem
            return
        }
        val finalName = ensureExtension(typed, selectedType)
        if (finalName.toByteArray(Charsets.UTF_8).size > 255) {
            errorText = "文件名太长，请缩短（中文每字占 3 字节，上限 255 字节）"
            return
        }
        if (!currentDir.isDirectory) {
            errorText = "当前文件夹不存在或已被删除，请换一个位置"
            return
        }
        if (!currentDir.canWrite()) {
            errorText = "当前文件夹不可写，请换一个位置" +
                if (!granted) "，或先授予「所有文件访问」" else ""
            return
        }
        val destination = File(currentDir, finalName)
        when {
            destination.isDirectory ->
                errorText = "已存在同名文件夹「$finalName」，请换个文件名"
            destination.exists() -> pendingOverwrite = destination
            else -> {
                saveLastDialogDir(context, currentDir)
                onConfirm(listOf(destination))
            }
        }
    }

    fun onRowActivate(file: File) {
        if (file.isDirectory) {
            navigateTo(file)
        } else if (request.mode == WinDialogMode.OPEN) {
            selectedPaths = setOf(file.absolutePath)
            fileNameText = file.name
            saveLastDialogDir(context, currentDir)
            onConfirm(listOf(file))
        } else {
            // 保存模式双击已有文件：只有扩展名与目标类型一致时才走覆盖确认，
            // 且覆盖的就是双击的这个文件本身；不一致时只填入文件名，
            // 避免 ensureExtension 悄悄改名成另一个文件。
            fileNameText = file.name
            selectedPaths = setOf(file.absolutePath)
            val wanted = selectedType.extensions.firstOrNull()
            if (wanted == null ||
                file.extension.lowercase(Locale.US) == wanted
            ) {
                if (!currentDir.canWrite()) {
                    errorText = "当前文件夹不可写，请换一个位置"
                } else {
                    pendingOverwrite = file
                }
            } else {
                errorText = "该文件扩展名不是 .$wanted，点「保存」将另存为新文件"
            }
        }
    }

    Dialog(
        onDismissRequest = onDismiss,
        properties = DialogProperties(usePlatformDefaultWidth = false),
    ) {
        Surface(
            shape = RoundedCornerShape(24.dp),
            tonalElevation = 6.dp,
            modifier = Modifier
                .fillMaxWidth(0.96f)
                .widthIn(max = 1120.dp)
                .fillMaxHeight(0.92f)
                .heightIn(max = 860.dp)
                .imePadding(),
        ) {
            Column(modifier = Modifier.fillMaxSize()) {
                // ---- 标题栏（Windows 骨架，控件原生）----
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .background(MaterialTheme.colorScheme.background)
                        .padding(start = 16.dp, end = 6.dp, top = 6.dp, bottom = 6.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    FolderGlyph(modifier = Modifier.size(22.dp))
                    Spacer(Modifier.width(10.dp))
                    Text(
                        text = request.title,
                        style = MaterialTheme.typography.titleMedium,
                        fontWeight = FontWeight.SemiBold,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.weight(1f),
                    )
                    TextButton(
                        onClick = onDismiss,
                        shape = CircleShape,
                        colors = ButtonDefaults.textButtonColors(
                            containerColor =
                                MaterialTheme.colorScheme.surfaceContainerLow,
                            contentColor = MaterialTheme.colorScheme.error,
                        ),
                        contentPadding = PaddingValues(0.dp),
                        modifier = Modifier.size(40.dp),
                    ) { Text("✕") }
                }
                HorizontalDivider()

                if (!granted) {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .background(MaterialTheme.colorScheme.errorContainer)
                            .padding(horizontal = 14.dp, vertical = 8.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                    ) {
                        Text(
                            text = "未授予「所有文件访问」：只能浏览应用自己的目录，" +
                                "下载/音乐等公共文件夹看不到。",
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onErrorContainer,
                            modifier = Modifier.weight(1f),
                        )
                        Button(onClick = { openAllFilesAccessSettings(context) }) {
                            Text("去授权")
                        }
                    }
                }

                // ---- 导航行：后退/前进/上一级/刷新 + 地址栏面包屑 + 搜索 ----
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 10.dp, vertical = 8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(4.dp),
                ) {
                    TextButton(
                        onClick = {
                            val target = backStack.lastOrNull()
                            if (target != null) {
                                backStack = backStack.dropLast(1)
                                forwardStack = forwardStack + currentDir
                                jumpTo(target)
                            }
                        },
                        enabled = backStack.isNotEmpty(),
                        contentPadding = PaddingValues(horizontal = 8.dp),
                    ) { Text("←") }
                    TextButton(
                        onClick = {
                            val target = forwardStack.lastOrNull()
                            if (target != null) {
                                forwardStack = forwardStack.dropLast(1)
                                backStack = backStack + currentDir
                                jumpTo(target)
                            }
                        },
                        enabled = forwardStack.isNotEmpty(),
                        contentPadding = PaddingValues(horizontal = 8.dp),
                    ) { Text("→") }
                    TextButton(
                        onClick = {
                            currentDir.parentFile?.let { parent -> navigateTo(parent) }
                        },
                        enabled = currentDir.parentFile != null,
                        contentPadding = PaddingValues(horizontal = 8.dp),
                    ) { Text("↑") }
                    TextButton(
                        onClick = { refreshTick++ },
                        contentPadding = PaddingValues(horizontal = 8.dp),
                    ) { Text("↻") }
                    Card(
                        colors = CardDefaults.cardColors(
                            containerColor = MaterialTheme.colorScheme.surfaceContainerLow,
                        ),
                        shape = RoundedCornerShape(12.dp),
                        modifier = Modifier.weight(1f),
                    ) {
                        Row(
                            modifier = Modifier
                                .horizontalScroll(rememberScrollState())
                                .padding(horizontal = 6.dp, vertical = 2.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            val crumbs = breadcrumbDirs(currentDir)
                            crumbs.forEachIndexed { index, dir ->
                                if (index > 0) {
                                    Text(
                                        text = "›",
                                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                                    )
                                }
                                TextButton(
                                    onClick = { navigateTo(dir) },
                                    contentPadding = PaddingValues(horizontal = 6.dp),
                                ) {
                                    Text(
                                        text = breadcrumbLabel(dir),
                                        maxLines = 1,
                                        fontWeight = if (index == crumbs.lastIndex) {
                                            FontWeight.Bold
                                        } else {
                                            FontWeight.Normal
                                        },
                                    )
                                }
                            }
                        }
                    }
                }
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 12.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    OutlinedTextField(
                        value = searchQuery,
                        onValueChange = { newQuery -> searchQuery = newQuery },
                        placeholder = { Text("搜索当前文件夹") },
                        singleLine = true,
                        shape = RoundedCornerShape(14.dp),
                        modifier = Modifier.weight(1f),
                    )
                    OutlinedButton(onClick = { showNewFolder = true }) {
                        Text(if (compactDialog) "新建" else "新建文件夹")
                    }
                }
                Spacer(Modifier.height(8.dp))

                // ---- 左侧导航 + 详细信息列表 ----
                BoxWithConstraints(modifier = Modifier.weight(1f).fillMaxWidth()) {
                    val narrow = maxWidth < 620.dp
                    // 窄屏/分屏时逐级藏列，保证名称列不被挤到只剩几个字。
                    val showTypeColumn = maxWidth >= 520.dp
                    val showSizeColumn = maxWidth >= 440.dp
                    val navColumnWidth = if (maxWidth >= 1000.dp) 196.dp else 160.dp
                    Row(modifier = Modifier.fillMaxSize()) {
                        if (!narrow) {
                            Column(
                                modifier = Modifier
                                    .width(navColumnWidth)
                                    .fillMaxHeight()
                                    .background(
                                        MaterialTheme.colorScheme.surfaceContainerLow,
                                    )
                                    .padding(8.dp),
                                verticalArrangement = Arrangement.spacedBy(2.dp),
                            ) {
                                navEntries.forEach { entry ->
                                    val isCurrent =
                                        entry.dir.absolutePath == currentDir.absolutePath
                                    Surface(
                                        shape = RoundedCornerShape(12.dp),
                                        color = if (isCurrent) {
                                            MaterialTheme.colorScheme.secondaryContainer
                                        } else {
                                            Color.Transparent
                                        },
                                        modifier = Modifier.fillMaxWidth(),
                                    ) {
                                        TextButton(
                                            onClick = { navigateTo(entry.dir) },
                                            modifier = Modifier.fillMaxWidth(),
                                        ) {
                                            FolderGlyph(modifier = Modifier.size(18.dp))
                                            Spacer(Modifier.width(8.dp))
                                            Text(
                                                text = entry.label,
                                                color = if (isCurrent) {
                                                    MaterialTheme.colorScheme
                                                        .onSecondaryContainer
                                                } else {
                                                    MaterialTheme.colorScheme.onSurface
                                                },
                                                maxLines = 1,
                                                overflow = TextOverflow.Ellipsis,
                                                modifier = Modifier.weight(1f),
                                            )
                                        }
                                    }
                                }
                            }
                        }
                        Column(modifier = Modifier.weight(1f).fillMaxHeight()) {
                            if (narrow) {
                                Row(
                                    modifier = Modifier
                                        .horizontalScroll(rememberScrollState())
                                        .padding(horizontal = 10.dp, vertical = 4.dp),
                                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                                ) {
                                    navEntries.forEach { entry ->
                                        val isCurrent =
                                            entry.dir.absolutePath == currentDir.absolutePath
                                        Surface(
                                            shape = RoundedCornerShape(50),
                                            color = if (isCurrent) {
                                                MaterialTheme.colorScheme.secondaryContainer
                                            } else {
                                                MaterialTheme.colorScheme.surfaceContainerLow
                                            },
                                        ) {
                                            TextButton(
                                                onClick = { navigateTo(entry.dir) },
                                                contentPadding =
                                                    PaddingValues(horizontal = 12.dp),
                                            ) {
                                                Text(
                                                    text = entry.label,
                                                    color = if (isCurrent) {
                                                        MaterialTheme.colorScheme
                                                            .onSecondaryContainer
                                                    } else {
                                                        MaterialTheme.colorScheme
                                                            .onSurface
                                                    },
                                                )
                                            }
                                        }
                                    }
                                }
                            }
                            // 表头（可排序）
                            Row(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .background(MaterialTheme.colorScheme.surfaceContainer)
                                    .padding(horizontal = 10.dp, vertical = 2.dp),
                                verticalAlignment = Alignment.CenterVertically,
                            ) {
                                if (request.multiSelect &&
                                    request.mode == WinDialogMode.OPEN
                                ) {
                                    Spacer(Modifier.width(40.dp))
                                }
                                SortHeader(
                                    label = "名称",
                                    active = sortKey == WinSortKey.NAME,
                                    ascending = sortAscending,
                                    modifier = Modifier.weight(1f),
                                ) {
                                    if (sortKey == WinSortKey.NAME) {
                                        sortAscending = !sortAscending
                                    } else {
                                        sortKey = WinSortKey.NAME
                                        sortAscending = true
                                    }
                                }
                                if (!narrow) {
                                    SortHeader(
                                        label = "修改日期",
                                        active = sortKey == WinSortKey.DATE,
                                        ascending = sortAscending,
                                        modifier = Modifier.width(128.dp),
                                    ) {
                                        if (sortKey == WinSortKey.DATE) {
                                            sortAscending = !sortAscending
                                        } else {
                                            sortKey = WinSortKey.DATE
                                            sortAscending = false
                                        }
                                    }
                                }
                                if (showTypeColumn) SortHeader(
                                    label = "类型",
                                    active = sortKey == WinSortKey.TYPE,
                                    ascending = sortAscending,
                                    modifier = Modifier.width(96.dp),
                                ) {
                                    if (sortKey == WinSortKey.TYPE) {
                                        sortAscending = !sortAscending
                                    } else {
                                        sortKey = WinSortKey.TYPE
                                        sortAscending = true
                                    }
                                }
                                if (showSizeColumn) SortHeader(
                                    label = "大小",
                                    active = sortKey == WinSortKey.SIZE,
                                    ascending = sortAscending,
                                    modifier = Modifier.width(84.dp),
                                ) {
                                    if (sortKey == WinSortKey.SIZE) {
                                        sortAscending = !sortAscending
                                    } else {
                                        sortKey = WinSortKey.SIZE
                                        sortAscending = false
                                    }
                                }
                            }
                            HorizontalDivider()
                            if (listing == null) {
                                LinearProgressIndicator(modifier = Modifier.fillMaxWidth())
                                Box(
                                    modifier = Modifier.fillMaxSize(),
                                    contentAlignment = Alignment.Center,
                                ) { Text("正在读取文件夹…") }
                            } else if (listing.unreadable) {
                                Column(
                                    modifier = Modifier.fillMaxSize().padding(20.dp),
                                    horizontalAlignment = Alignment.CenterHorizontally,
                                    verticalArrangement = Arrangement.Center,
                                ) {
                                    Text(
                                        text = "无法读取此文件夹（可能已被删除，或没有权限）",
                                        color = MaterialTheme.colorScheme.error,
                                    )
                                    Spacer(Modifier.height(10.dp))
                                    Row(
                                        horizontalArrangement =
                                            Arrangement.spacedBy(8.dp),
                                    ) {
                                        OutlinedButton(
                                            onClick = { refreshTick++ },
                                        ) { Text("重试") }
                                        val parent = currentDir.parentFile
                                        if (parent != null) {
                                            Button(
                                                onClick = { navigateTo(parent) },
                                            ) { Text("回到上一级") }
                                        }
                                    }
                                }
                            } else if (visibleFiles.isEmpty()) {
                                Box(
                                    modifier = Modifier.fillMaxSize().padding(20.dp),
                                    contentAlignment = Alignment.Center,
                                ) {
                                    Text(
                                        text = when {
                                            searchQuery.isNotBlank() ->
                                                "没有匹配「$searchQuery」的文件"
                                            listing.rawCount == 0 -> "此文件夹为空"
                                            else ->
                                                "此文件夹里没有符合当前类型的文件" +
                                                    "（可切换下方文件类型为所有文件）"
                                        },
                                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                                    )
                                }
                            } else {
                                LazyColumn(modifier = Modifier.fillMaxSize()) {
                                    items(
                                        visibleFiles,
                                        key = { it.file.absolutePath },
                                    ) { entry ->
                                        val file = entry.file
                                        val isSelected =
                                            file.absolutePath in selectedPaths
                                        Row(
                                            modifier = Modifier
                                                .fillMaxWidth()
                                                .background(
                                                    if (isSelected) {
                                                        MaterialTheme.colorScheme
                                                            .secondaryContainer
                                                    } else {
                                                        Color.Transparent
                                                    },
                                                )
                                                .combinedClickable(
                                                    onClick = {
                                                        if (entry.isDirectory) {
                                                            // 多选打开时点文件夹不能清空
                                                            // 已勾选的文件；单选/保存才
                                                            // 把文件夹设为当前选择。
                                                            if (!(request.multiSelect &&
                                                                    request.mode ==
                                                                    WinDialogMode.OPEN)
                                                            ) {
                                                                selectedPaths =
                                                                    setOf(file.absolutePath)
                                                                fileNameText = file.name
                                                            }
                                                        } else if (
                                                            request.multiSelect &&
                                                            request.mode == WinDialogMode.OPEN
                                                        ) {
                                                            selectedPaths = if (isSelected) {
                                                                selectedPaths - file.absolutePath
                                                            } else {
                                                                selectedPaths + file.absolutePath
                                                            }
                                                            // 全部取消勾选后文件名框必须清空，
                                                            // 否则点「打开」会按框里残留的
                                                            // 名字把刚取消的文件又打开。
                                                            fileNameText =
                                                                (selectedPaths
                                                                    .map { File(it).name })
                                                                    .joinToString("; ")
                                                        } else {
                                                            selectedPaths =
                                                                setOf(file.absolutePath)
                                                            fileNameText = file.name
                                                        }
                                                        errorText = null
                                                    },
                                                    onDoubleClick = { onRowActivate(file) },
                                                )
                                                .padding(horizontal = 10.dp, vertical = 7.dp),
                                            verticalAlignment = Alignment.CenterVertically,
                                        ) {
                                            if (request.multiSelect &&
                                                request.mode == WinDialogMode.OPEN
                                            ) {
                                                Checkbox(
                                                    checked = isSelected &&
                                                        !entry.isDirectory,
                                                    enabled = !entry.isDirectory,
                                                    onCheckedChange = { checked ->
                                                        selectedPaths = if (checked) {
                                                            selectedPaths + file.absolutePath
                                                        } else {
                                                            selectedPaths - file.absolutePath
                                                        }
                                                        fileNameText =
                                                            (selectedPaths
                                                                .map { File(it).name })
                                                                .joinToString("; ")
                                                        errorText = null
                                                    },
                                                )
                                            }
                                            if (entry.isDirectory) {
                                                FolderGlyph(modifier = Modifier.size(24.dp))
                                            } else {
                                                FileGlyph(
                                                    extension = file.extension
                                                        .lowercase(Locale.US),
                                                    modifier = Modifier.size(24.dp),
                                                )
                                            }
                                            Spacer(Modifier.width(10.dp))
                                            // 选中行底色是 secondaryContainer，
                                            // 文字必须配 onSecondaryContainer，
                                            // 不能沿用 onSurfaceVariant（深浅色都会糊）。
                                            val rowMainColor = if (isSelected) {
                                                MaterialTheme.colorScheme
                                                    .onSecondaryContainer
                                            } else {
                                                MaterialTheme.colorScheme.onSurface
                                            }
                                            val rowSubColor = if (isSelected) {
                                                MaterialTheme.colorScheme
                                                    .onSecondaryContainer
                                            } else {
                                                MaterialTheme.colorScheme.onSurfaceVariant
                                            }
                                            Text(
                                                text = file.name,
                                                color = rowMainColor,
                                                maxLines = 1,
                                                overflow = TextOverflow.Ellipsis,
                                                modifier = Modifier.weight(1f),
                                            )
                                            if (!narrow) {
                                                Text(
                                                    text = formatFileDate(entry.modifiedAt),
                                                    style = MaterialTheme.typography.bodySmall,
                                                    color = rowSubColor,
                                                    modifier = Modifier.width(128.dp),
                                                )
                                            }
                                            if (showTypeColumn) {
                                                Text(
                                                    text = fileTypeLabel(file),
                                                    style = MaterialTheme.typography.bodySmall,
                                                    color = rowSubColor,
                                                    maxLines = 1,
                                                    overflow = TextOverflow.Ellipsis,
                                                    modifier = Modifier.width(96.dp),
                                                )
                                            }
                                            if (showSizeColumn) {
                                                Text(
                                                    text = if (entry.isDirectory) {
                                                        ""
                                                    } else {
                                                        formatFileSize(entry.sizeBytes)
                                                    },
                                                    style = MaterialTheme.typography.bodySmall,
                                                    color = rowSubColor,
                                                    modifier = Modifier.width(84.dp),
                                                )
                                            }
                                        }
                                        HorizontalDivider(
                                            color = MaterialTheme.colorScheme
                                                .outlineVariant.copy(alpha = 0.4f),
                                        )
                                    }
                                }
                            }
                        }
                    }
                }
                HorizontalDivider()

                // ---- 底部：文件名 + 类型下拉 + 按钮 ----
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .background(MaterialTheme.colorScheme.surfaceContainerLow)
                        .padding(horizontal = 14.dp, vertical = 10.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    val currentError = errorText
                    if (currentError != null) {
                        Text(
                            text = currentError,
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.error,
                        )
                    }
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                    ) {
                        Text(
                            text = "文件名:",
                            style = MaterialTheme.typography.bodyMedium,
                        )
                        OutlinedTextField(
                            value = fileNameText,
                            onValueChange = { newName ->
                                fileNameText = newName
                                errorText = null
                            },
                            singleLine = true,
                            shape = RoundedCornerShape(14.dp),
                            modifier = Modifier.weight(1f),
                        )
                    }
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                    ) {
                        if (!compactDialog) {
                            Text(
                                text = "文件类型:",
                                style = MaterialTheme.typography.bodyMedium,
                            )
                        }
                        var typeExpanded by remember { mutableStateOf(false) }
                        ExposedDropdownMenuBox(
                            expanded = typeExpanded,
                            onExpandedChange = { newExpanded -> typeExpanded = newExpanded },
                            modifier = Modifier.weight(1f),
                        ) {
                            OutlinedButton(
                                onClick = { typeExpanded = true },
                                shape = RoundedCornerShape(14.dp),
                                modifier = Modifier.menuAnchor().fillMaxWidth(),
                            ) {
                                Text(
                                    text = selectedType.label,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                    modifier = Modifier.weight(1f),
                                )
                                ExposedDropdownMenuDefaults.TrailingIcon(
                                    expanded = typeExpanded,
                                )
                            }
                            ExposedDropdownMenu(
                                expanded = typeExpanded,
                                onDismissRequest = { typeExpanded = false },
                                shape = RoundedCornerShape(16.dp),
                            ) {
                                request.types.forEachIndexed { index, candidate ->
                                    val isChosen = index == typeIndex
                                    DropdownMenuItem(
                                        text = {
                                            Text(
                                                text = (if (isChosen) "✓ " else "　 ") +
                                                    candidate.label,
                                                fontWeight = if (isChosen) {
                                                    FontWeight.Bold
                                                } else {
                                                    FontWeight.Normal
                                                },
                                            )
                                        },
                                        onClick = {
                                            typeIndex = index
                                            typeExpanded = false
                                            selectedPaths = emptySet()
                                            // 打开模式下清掉旧类型的文件名残留，
                                            // 防止确认时按旧名字绕过新过滤。
                                            if (request.mode == WinDialogMode.OPEN) {
                                                fileNameText = ""
                                            }
                                            errorText = null
                                        },
                                        colors = MenuDefaults.itemColors(
                                            textColor = if (isChosen) {
                                                MaterialTheme.colorScheme
                                                    .onSecondaryContainer
                                            } else {
                                                MaterialTheme.colorScheme.onSurface
                                            },
                                        ),
                                        modifier = Modifier.background(
                                            if (isChosen) {
                                                MaterialTheme.colorScheme.secondaryContainer
                                            } else {
                                                Color.Transparent
                                            },
                                            RoundedCornerShape(12.dp),
                                        ),
                                    )
                                }
                            }
                        }
                        OutlinedButton(onClick = onDismiss) { Text("取消") }
                        Button(
                            onClick = {
                                // 选中了文件夹时，确认键先进入该文件夹（Windows 行为）。
                                val singleSelected = selectedPaths.singleOrNull()
                                    ?.let { path -> File(path) }
                                if (singleSelected != null && singleSelected.isDirectory &&
                                    fileNameText == singleSelected.name
                                ) {
                                    navigateTo(singleSelected)
                                } else if (request.mode == WinDialogMode.SAVE) {
                                    confirmSave()
                                } else {
                                    confirmOpen()
                                }
                            },
                        ) { Text(request.confirmLabel) }
                    }
                    if (configuration.screenHeightDp >= 520) {
                        Text(
                            text = "位置：" + currentDir.absolutePath,
                            style = MaterialTheme.typography.labelSmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                    }
                }
            }
        }
    }

    val overwriteTarget = pendingOverwrite
    if (overwriteTarget != null) {
        AlertDialog(
            onDismissRequest = { pendingOverwrite = null },
            title = { Text("确认另存为") },
            text = { Text("「${overwriteTarget.name}」已存在，要替换它吗？") },
            confirmButton = {
                Button(
                    onClick = {
                        pendingOverwrite = null
                        saveLastDialogDir(context, currentDir)
                        onConfirm(listOf(overwriteTarget))
                    },
                ) { Text("替换") }
            },
            dismissButton = {
                TextButton(onClick = { pendingOverwrite = null }) { Text("取消") }
            },
        )
    }

    if (showNewFolder) {
        var folderName by remember { mutableStateOf("新建文件夹") }
        var folderError by remember { mutableStateOf<String?>(null) }
        AlertDialog(
            onDismissRequest = { showNewFolder = false },
            title = { Text("新建文件夹") },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    OutlinedTextField(
                        value = folderName,
                        onValueChange = { newName ->
                            folderName = newName
                            folderError = null
                        },
                        label = { Text("文件夹名称") },
                        singleLine = true,
                        isError = folderError != null,
                        shape = RoundedCornerShape(14.dp),
                    )
                    val currentFolderError = folderError
                    if (currentFolderError != null) {
                        Text(
                            text = currentFolderError,
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.error,
                        )
                    }
                }
            },
            confirmButton = {
                Button(
                    onClick = {
                        val cleanName = folderName.trim()
                        val problem = fileNameProblem(cleanName)
                        when {
                            cleanName.isBlank() ->
                                folderError = "请输入文件夹名称"
                            problem != null -> folderError = problem
                            cleanName.toByteArray(Charsets.UTF_8).size > 255 ->
                                folderError = "名称太长，请缩短"
                            else -> {
                                val target = File(currentDir, cleanName)
                                when {
                                    target.isDirectory ->
                                        folderError = "已存在同名文件夹「$cleanName」"
                                    target.exists() ->
                                        folderError = "已存在同名文件「$cleanName」"
                                    target.mkdir() -> {
                                        showNewFolder = false
                                        refreshTick++
                                        // 建好直接进入，方便接着保存/导入。
                                        navigateTo(target)
                                    }
                                    else ->
                                        folderError = "新建文件夹失败（当前目录不可写）"
                                }
                            }
                        }
                    },
                ) { Text("创建") }
            },
            dismissButton = {
                TextButton(onClick = { showNewFolder = false }) { Text("取消") }
            },
        )
    }
}
@Composable
private fun SortHeader(
    label: String,
    active: Boolean,
    ascending: Boolean,
    modifier: Modifier,
    onClick: () -> Unit,
) {
    TextButton(
        onClick = onClick,
        contentPadding = PaddingValues(horizontal = 4.dp, vertical = 2.dp),
        modifier = modifier,
    ) {
        Text(
            text = label + if (active) (if (ascending) " ▲" else " ▼") else "",
            style = MaterialTheme.typography.labelMedium,
            fontWeight = if (active) FontWeight.Bold else FontWeight.Normal,
            maxLines = 1,
        )
    }
}

/** 文件夹小图标：Canvas 画的黄色文件夹，不依赖图标库。 */
@Composable
private fun FolderGlyph(modifier: Modifier) {
    val folderColor = Color(0xFFF2C14E)
    val folderDark = Color(0xFFD9A62E)
    Canvas(modifier = modifier) {
        val w = size.width
        val h = size.height
        val tabPath = Path().apply {
            moveTo(0f, h * 0.28f)
            lineTo(w * 0.42f, h * 0.28f)
            lineTo(w * 0.52f, h * 0.42f)
            lineTo(w, h * 0.42f)
            lineTo(w, h * 0.92f)
            lineTo(0f, h * 0.92f)
            close()
        }
        drawPath(tabPath, folderDark)
        drawRoundRect(
            color = folderColor,
            topLeft = Offset(0f, h * 0.40f),
            size = Size(w, h * 0.52f),
            cornerRadius = CornerRadius(w * 0.08f, w * 0.08f),
        )
    }
}

/** 文件小图标：白色文档 + 按扩展名着色的角标条。 */
@Composable
private fun FileGlyph(extension: String, modifier: Modifier) {
    val accent = when (extension) {
        "mid", "midi" -> Color(0xFF7E57C2)
        "mcworld", "mcstructure" -> Color(0xFF43A047)
        "zip" -> Color(0xFFFB8C00)
        "ogg", "wav", "mp3" -> Color(0xFF1E88E5)
        else -> Color(0xFF90A4AE)
    }
    val paper = MaterialTheme.colorScheme.surface
    val outline = MaterialTheme.colorScheme.outline
    Canvas(modifier = modifier) {
        val w = size.width
        val h = size.height
        drawRoundRect(
            color = paper,
            topLeft = Offset(w * 0.16f, h * 0.04f),
            size = Size(w * 0.68f, h * 0.92f),
            cornerRadius = CornerRadius(w * 0.08f, w * 0.08f),
        )
        drawRoundRect(
            color = outline,
            topLeft = Offset(w * 0.16f, h * 0.04f),
            size = Size(w * 0.68f, h * 0.92f),
            cornerRadius = CornerRadius(w * 0.08f, w * 0.08f),
            style = androidx.compose.ui.graphics.drawscope.Stroke(width = 1.2f),
        )
        drawRoundRect(
            color = accent,
            topLeft = Offset(w * 0.16f, h * 0.62f),
            size = Size(w * 0.68f, h * 0.20f),
            cornerRadius = CornerRadius(w * 0.05f, w * 0.05f),
        )
    }
}

private fun buildNavEntries(context: Context, granted: Boolean): List<WinNavEntry> {
    val entries = ArrayList<WinNavEntry>()
    if (granted) {
        @Suppress("DEPRECATION")
        val root = Environment.getExternalStorageDirectory()
        entries.add(WinNavEntry("内部存储", root))
        val publicDirs = listOf(
            "桌面" to File(root, "Desktop"),
            "下载" to Environment.getExternalStoragePublicDirectory(
                Environment.DIRECTORY_DOWNLOADS,
            ),
            "音乐" to Environment.getExternalStoragePublicDirectory(
                Environment.DIRECTORY_MUSIC,
            ),
            "文档" to Environment.getExternalStoragePublicDirectory(
                Environment.DIRECTORY_DOCUMENTS,
            ),
            "图片" to Environment.getExternalStoragePublicDirectory(
                Environment.DIRECTORY_PICTURES,
            ),
        )
        for ((label, dir) in publicDirs) {
            if (dir != null && dir.isDirectory) entries.add(WinNavEntry(label, dir))
        }
    }
    entries.add(
        WinNavEntry("曲库", File(context.filesDir, "library").apply { mkdirs() }),
    )
    entries.add(WinNavEntry("应用文件", context.filesDir))
    context.getExternalFilesDir(null)?.let { externalDir ->
        entries.add(WinNavEntry("应用外部目录", externalDir))
    }
    return entries
}

private fun defaultStartDir(context: Context, granted: Boolean, mode: WinDialogMode): File {
    if (granted) {
        val downloads = Environment.getExternalStoragePublicDirectory(
            Environment.DIRECTORY_DOWNLOADS,
        )
        if (downloads != null && downloads.isDirectory) return downloads
        @Suppress("DEPRECATION")
        return Environment.getExternalStorageDirectory()
    }
    if (mode == WinDialogMode.SAVE) {
        context.getExternalFilesDir(Environment.DIRECTORY_DOWNLOADS)?.let { dir ->
            return dir
        }
    }
    return context.filesDir
}

private fun breadcrumbDirs(dir: File): List<File> {
    // 面包屑只到内部存储根为止：再往上是 /storage、/ 等不可读系统目录，
    // 点进去只会看到读不了的空列表。应用目录同理停在 filesDir 上两级内。
    @Suppress("DEPRECATION")
    val rootPath = Environment.getExternalStorageDirectory().absolutePath
    val chain = ArrayList<File>()
    var cursor: File? = dir
    while (cursor != null) {
        chain.add(cursor)
        if (cursor.absolutePath == rootPath) break
        cursor = cursor.parentFile
        // 非内部存储路径（应用目录）最多显示 4 级，避免一长串包名路径。
        if (!dir.absolutePath.startsWith(rootPath) && chain.size >= 4) break
    }
    return chain.reversed()
}

private fun breadcrumbLabel(dir: File): String {
    @Suppress("DEPRECATION")
    val rootPath = Environment.getExternalStorageDirectory().absolutePath
    return when {
        dir.absolutePath == rootPath -> "内部存储"
        dir.name.isBlank() -> dir.absolutePath
        else -> dir.name
    }
}

/**
 * 保存时精确控制扩展名：已带正确后缀不重复加；被系统或手误加上的 .zip
 * （如 歌名.mcworld.zip）在目标类型不是 zip 时先剥掉，再补正确后缀。
 */
private fun ensureExtension(typedName: String, type: WinFileType): String {
    val wanted = type.extensions.firstOrNull() ?: return typedName
    var name = typedName.trim().trimEnd('.', ' ')
    // 系统/手误可能叠加多次 .zip（歌名.mcworld.zip.zip），全部剥掉。
    while (wanted != "zip" && name.lowercase(Locale.US).endsWith(".zip")) {
        name = name.dropLast(4).trimEnd('.', ' ')
    }
    if (name.isBlank()) name = "音乐"
    return if (name.lowercase(Locale.US).endsWith(".$wanted")) name else "$name.$wanted"
}

/**
 * 保存文件名的合法性检查：返回问题描述，合法返回 null。
 * 拒绝路径分隔符与 ..（不能跳出所选目录）、Windows 非法字符、
 * 纯扩展名（.mcworld 这类隐藏文件）、结尾点/空格。
 */
private fun fileNameProblem(typed: String): String? {
    if (typed.contains('/') || typed.contains('\\')) {
        return "文件名不能包含路径，请先进入目标文件夹再保存"
    }
    if (typed == "." || typed == "..") return "文件名不合法"
    val illegal = typed.firstOrNull { ch ->
        ch in ":*?\"<>|" || ch.code < 0x20
    }
    if (illegal != null) return "文件名不能包含字符「$illegal」"
    if (typed.startsWith(".")) return "文件名不能以点开头"
    if (typed.endsWith(".") || typed.endsWith(" ")) {
        return "文件名不能以点或空格结尾"
    }
    return null
}

/** 上次对话框停留目录（仍存在且可读才恢复；未授权时只恢复应用目录内）。 */
private fun lastDialogDir(context: Context, granted: Boolean): File? {
    val path = context.getSharedPreferences("mc_music_workshop", Context.MODE_PRIVATE)
        .getString("win_dialog_last_dir", null) ?: return null
    val dir = File(path)
    if (!dir.isDirectory) return null
    if (!granted &&
        !dir.absolutePath.startsWith(context.filesDir.absolutePath) &&
        context.getExternalFilesDir(null)?.let {
            !dir.absolutePath.startsWith(it.absolutePath)
        } != false
    ) {
        return null
    }
    return dir
}

private fun saveLastDialogDir(context: Context, dir: File) {
    context.getSharedPreferences("mc_music_workshop", Context.MODE_PRIVATE)
        .edit().putString("win_dialog_last_dir", dir.absolutePath).apply()
}

private fun fileTypeLabel(file: File): String {
    if (file.isDirectory) return "文件夹"
    return when (file.extension.lowercase(Locale.US)) {
        "mid", "midi" -> "MIDI 文件"
        "mcworld" -> "MC 世界"
        "mcstructure" -> "MC 结构"
        "zip" -> "ZIP 压缩文件"
        "ogg", "wav", "mp3" -> "音频文件"
        "" -> "文件"
        else -> file.extension.uppercase(Locale.US) + " 文件"
    }
}

private fun formatFileSize(bytes: Long): String = when {
    bytes < 1024 -> "$bytes B"
    bytes < 1024 * 1024 -> String.format(Locale.US, "%.1f KB", bytes / 1024.0)
    bytes < 1024L * 1024 * 1024 ->
        String.format(Locale.US, "%.1f MB", bytes / (1024.0 * 1024))
    else -> String.format(Locale.US, "%.2f GB", bytes / (1024.0 * 1024 * 1024))
}

private fun formatFileDate(millis: Long): String {
    if (millis <= 0L) return ""
    return SimpleDateFormat("yyyy/MM/dd HH:mm", Locale.US).format(Date(millis))
}
