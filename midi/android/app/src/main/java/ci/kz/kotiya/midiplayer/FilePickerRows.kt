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
// 模块化拆分：自 FilePicker.kt 纯搬移，入口与逻辑不变。

@Composable
internal fun ColumnHeader(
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
internal fun FileRow(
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

internal fun typeLabel(file: File): String = when {
    file.isDirectory -> "文件夹"
    file.extension.lowercase() in listOf("mid", "midi") -> "MIDI 文件"
    file.extension.lowercase() == "sf2" -> "音色库文件"
    file.extension.isBlank() -> "文件"
    else -> file.extension.uppercase(Locale.US) + " 文件"
}

internal fun formatFileDate(millis: Long): String {
    if (millis <= 0) return ""
    return SimpleDateFormat("yyyy/MM/dd HH:mm", Locale.CHINA)
        .format(Date(millis))
}

/** 上一级目录；到内部存储根/应用数据根再上一级回「此电脑」。 */
internal fun parentOf(dir: File, filesDir: File): File? {
    val path = dir.absolutePath
    if (path == storageRoot().absolutePath || path == filesDir.absolutePath) {
        return null
    }
    return dir.parentFile
}

/** 地址栏面包屑：此电脑 > 内部存储 > Download > …（段可点跳转）。 */
internal fun breadcrumbs(dir: File?, filesDir: File): List<Pair<String, File?>> {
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
internal fun loadEntries(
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

internal fun searchRecursive(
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
