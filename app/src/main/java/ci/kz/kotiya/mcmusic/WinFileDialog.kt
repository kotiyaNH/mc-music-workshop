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
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.AlertDialog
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
    val granted = hasAllFilesAccess()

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
    var currentDir by remember {
        mutableStateOf(defaultStartDir(context, granted, request.mode))
    }
    var backStack by remember { mutableStateOf<List<File>>(emptyList()) }
    var forwardStack by remember { mutableStateOf<List<File>>(emptyList()) }
    var searchQuery by remember { mutableStateOf("") }
    var sortKey by remember { mutableStateOf(WinSortKey.NAME) }
    var sortAscending by remember { mutableStateOf(true) }
    var typeIndex by remember { mutableIntStateOf(0) }
    var selectedPaths by remember { mutableStateOf<Set<String>>(emptySet()) }
    var fileNameText by remember { mutableStateOf(request.initialFileName) }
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
        errorText = null
    }

    val selectedType = request.types.getOrElse(typeIndex) { request.types.first() }

    // 目录列表在 IO 线程读，大目录不卡界面。
    val listingState = produceState<List<File>?>(null, currentDir, refreshTick) {
        value = null
        value = withContext(Dispatchers.IO) {
            try {
                currentDir.listFiles()?.toList() ?: emptyList()
            } catch (_: Exception) {
                emptyList()
            }
        }
    }
    val rawListing = listingState.value
    val visibleFiles = remember(rawListing, selectedType, searchQuery, sortKey, sortAscending) {
        val all = rawListing ?: emptyList()
        val filtered = all.filter { file ->
            if (file.isHidden) return@filter false
            if (searchQuery.isNotBlank() &&
                !file.name.contains(searchQuery.trim(), ignoreCase = true)
            ) {
                return@filter false
            }
            if (file.isDirectory) return@filter true
            selectedType.extensions.isEmpty() ||
                file.extension.lowercase(Locale.US) in selectedType.extensions
        }
        val comparator = when (sortKey) {
            WinSortKey.NAME -> compareBy<File> { it.name.lowercase(Locale.US) }
            WinSortKey.DATE -> compareBy { it.lastModified() }
            WinSortKey.TYPE -> compareBy {
                if (it.isDirectory) "" else it.extension.lowercase(Locale.US)
            }
            WinSortKey.SIZE -> compareBy { if (it.isDirectory) -1L else it.length() }
        }
        val sorted = if (sortAscending) filtered.sortedWith(comparator)
        else filtered.sortedWith(comparator.reversed())
        // 文件夹始终排在文件前面（同 Windows 资源管理器默认观感）。
        sorted.filter { it.isDirectory } + sorted.filter { !it.isDirectory }
    }

    fun selectedFiles(): List<File> =
        selectedPaths.map { path -> File(path) }.filter { it.isFile }

    fun confirmOpen() {
        val chosen = selectedFiles()
        if (chosen.isNotEmpty()) {
            onConfirm(if (request.multiSelect) chosen else listOf(chosen.first()))
            return
        }
        // 没点选时，尝试按文件名输入框在当前目录找。
        val typed = fileNameText.trim()
        if (typed.isNotEmpty()) {
            val candidate = File(currentDir, typed)
            if (candidate.isFile) {
                onConfirm(listOf(candidate))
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
        val finalName = ensureExtension(typed, selectedType)
        val destination = File(currentDir, finalName)
        if (destination.exists()) {
            pendingOverwrite = destination
        } else {
            onConfirm(listOf(destination))
        }
    }

    fun onRowActivate(file: File) {
        if (file.isDirectory) {
            navigateTo(file)
        } else if (request.mode == WinDialogMode.OPEN) {
            selectedPaths = setOf(file.absolutePath)
            fileNameText = file.name
            onConfirm(listOf(file))
        } else {
            fileNameText = file.name
            selectedPaths = setOf(file.absolutePath)
            confirmSave()
        }
    }

    Dialog(
        onDismissRequest = onDismiss,
        properties = DialogProperties(usePlatformDefaultWidth = false),
    ) {
        Surface(
            shape = RoundedCornerShape(18.dp),
            tonalElevation = 6.dp,
            modifier = Modifier
                .fillMaxWidth(0.96f)
                .fillMaxHeight(0.92f)
                .heightIn(max = 860.dp),
        ) {
            Column(modifier = Modifier.fillMaxSize()) {
                // ---- 标题栏（Windows 骨架，控件原生）----
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .background(MaterialTheme.colorScheme.surfaceContainerHigh)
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
                    TextButton(onClick = onDismiss) { Text("✕") }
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
                                currentDir = target
                                selectedPaths = emptySet()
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
                                currentDir = target
                                selectedPaths = emptySet()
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
                        Text("新建文件夹")
                    }
                }
                Spacer(Modifier.height(8.dp))

                // ---- 左侧导航 + 详细信息列表 ----
                BoxWithConstraints(modifier = Modifier.weight(1f).fillMaxWidth()) {
                    val narrow = maxWidth < 620.dp
                    Row(modifier = Modifier.fillMaxSize()) {
                        if (!narrow) {
                            Column(
                                modifier = Modifier
                                    .width(176.dp)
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
                                            ) { Text(entry.label) }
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
                                SortHeader(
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
                                SortHeader(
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
                            if (rawListing == null) {
                                LinearProgressIndicator(modifier = Modifier.fillMaxWidth())
                                Box(
                                    modifier = Modifier.fillMaxSize(),
                                    contentAlignment = Alignment.Center,
                                ) { Text("正在读取文件夹…") }
                            } else if (visibleFiles.isEmpty()) {
                                Box(
                                    modifier = Modifier.fillMaxSize(),
                                    contentAlignment = Alignment.Center,
                                ) {
                                    Text(
                                        text = if (searchQuery.isNotBlank()) {
                                            "没有匹配「$searchQuery」的文件"
                                        } else {
                                            "此文件夹为空（或没有符合类型的文件）"
                                        },
                                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                                    )
                                }
                            } else {
                                LazyColumn(modifier = Modifier.fillMaxSize()) {
                                    items(visibleFiles, key = { it.absolutePath }) { file ->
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
                                                        if (file.isDirectory) {
                                                            selectedPaths =
                                                                setOf(file.absolutePath)
                                                        } else if (
                                                            request.multiSelect &&
                                                            request.mode == WinDialogMode.OPEN
                                                        ) {
                                                            selectedPaths = if (isSelected) {
                                                                selectedPaths - file.absolutePath
                                                            } else {
                                                                selectedPaths + file.absolutePath
                                                            }
                                                            fileNameText = selectedFiles()
                                                                .joinToString("; ") { it.name }
                                                                .ifBlank { file.name }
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
                                                    checked = isSelected && file.isFile,
                                                    enabled = file.isFile,
                                                    onCheckedChange = { checked ->
                                                        selectedPaths = if (checked) {
                                                            selectedPaths + file.absolutePath
                                                        } else {
                                                            selectedPaths - file.absolutePath
                                                        }
                                                    },
                                                )
                                            }
                                            if (file.isDirectory) {
                                                FolderGlyph(modifier = Modifier.size(24.dp))
                                            } else {
                                                FileGlyph(
                                                    extension = file.extension
                                                        .lowercase(Locale.US),
                                                    modifier = Modifier.size(24.dp),
                                                )
                                            }
                                            Spacer(Modifier.width(10.dp))
                                            Text(
                                                text = file.name,
                                                maxLines = 1,
                                                overflow = TextOverflow.Ellipsis,
                                                modifier = Modifier.weight(1f),
                                            )
                                            if (!narrow) {
                                                Text(
                                                    text = formatFileDate(file.lastModified()),
                                                    style = MaterialTheme.typography.bodySmall,
                                                    color = MaterialTheme.colorScheme
                                                        .onSurfaceVariant,
                                                    modifier = Modifier.width(128.dp),
                                                )
                                            }
                                            Text(
                                                text = fileTypeLabel(file),
                                                style = MaterialTheme.typography.bodySmall,
                                                color = MaterialTheme.colorScheme
                                                    .onSurfaceVariant,
                                                maxLines = 1,
                                                overflow = TextOverflow.Ellipsis,
                                                modifier = Modifier.width(96.dp),
                                            )
                                            Text(
                                                text = if (file.isDirectory) {
                                                    ""
                                                } else {
                                                    formatFileSize(file.length())
                                                },
                                                style = MaterialTheme.typography.bodySmall,
                                                color = MaterialTheme.colorScheme
                                                    .onSurfaceVariant,
                                                modifier = Modifier.width(84.dp),
                                            )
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
                        Text(
                            text = "文件类型:",
                            style = MaterialTheme.typography.bodyMedium,
                        )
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
        AlertDialog(
            onDismissRequest = { showNewFolder = false },
            title = { Text("新建文件夹") },
            text = {
                OutlinedTextField(
                    value = folderName,
                    onValueChange = { newName -> folderName = newName },
                    label = { Text("文件夹名称") },
                    singleLine = true,
                    shape = RoundedCornerShape(14.dp),
                )
            },
            confirmButton = {
                Button(
                    onClick = {
                        val cleanName = folderName.trim()
                            .replace(Regex("[\\\\/:*?\"<>|]"), "_")
                        if (cleanName.isNotBlank()) {
                            val target = File(currentDir, cleanName)
                            if (target.exists() || target.mkdirs()) {
                                refreshTick++
                                showNewFolder = false
                            } else {
                                errorText = "新建文件夹失败（目录不可写）"
                                showNewFolder = false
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
        entries.add(WinNavEntry("快速访问", root))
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
        entries.add(WinNavEntry("内部存储", root))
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
    val chain = ArrayList<File>()
    var cursor: File? = dir
    while (cursor != null) {
        chain.add(cursor)
        cursor = cursor.parentFile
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
    var name = typedName
    if (wanted != "zip" && name.lowercase(Locale.US).endsWith(".zip")) {
        name = name.dropLast(4)
    }
    return if (name.lowercase(Locale.US).endsWith(".$wanted")) name else "$name.$wanted"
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
