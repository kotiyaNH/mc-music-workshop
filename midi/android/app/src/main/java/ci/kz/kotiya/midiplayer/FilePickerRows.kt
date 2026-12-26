package ci.kz.kotiya.midiplayer

import android.os.Environment
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.AudioFile
import androidx.compose.material.icons.filled.Folder
import androidx.compose.material.icons.filled.InsertDriveFile
import androidx.compose.material.icons.filled.MusicNote
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import ui.feice.mochi.basic.MochiCheckbox
import ui.feice.mochi.basic.MochiCheckboxDefaults
import ui.feice.mochi.basic.MochiSurface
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
    // 列头：MochiSurface 整块可点（按压高光+焦点环由库给），
    // 排序切换逻辑与旧 clickable 逐字一致。
    MochiSurface(
        modifier = modifier.height(40.dp).semantics {
            contentDescription = label + "列，点按排序"
            stateDescription = when {
                currentKey != key -> "未按此列排序"
                ascending -> "已按此列升序排序"
                else -> "已按此列降序排序"
            }
        },
        shape = RoundedCornerShape(10.dp),
        color = if (currentKey == key) {
            Win.SelectedSoft
        } else {
            Color.Transparent
        },
        contentColor = Win.TextMain,
        onClick = { onClick(key) },
    ) {
        Box(
            Modifier.matchParentSize().padding(horizontal = 8.dp),
            contentAlignment = Alignment.CenterStart,
        ) {
            Text(
                label + if (currentKey == key) {
                    if (ascending) " ▲" else " ▼"
                } else {
                    ""
                },
                color = Win.TextMain,
                fontSize = 14.sp,
                fontWeight = FontWeight.Medium,
                maxLines = 1,
            )
        }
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
    // stat 只按路径算一次，选中态重组不重复打文件系统
    val meta = remember(file.absolutePath) {
        Triple(file.isDirectory, file.lastModified(), file.length())
    }
    val isDir = meta.first
    Row(
        Modifier.fillMaxWidth()
            .clip(RoundedCornerShape(10.dp))
            .background(
                // 选中色统一 Win.SelectedSoft（与全界面选中档一致），
                // 不再吃 Material secondaryContainer 默认色。
                if (isSelected) Win.SelectedSoft else Color.Transparent
            )
            .combinedClickable(
                onClick = onClick,
                onLongClick = onLongClick,
                onDoubleClick = onDoubleClick,
            )
            .padding(horizontal = 8.dp, vertical = 6.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        if (mode == PickerMode.MIDI && !isDir) {
            // Mochi 勾选圈只显示、48dp 热区整块切换（与曲库批量
            // 勾选同惯用法）：热区宽与列头/文件夹占位同为 48，
            // 图标列对齐不变；点热区只切换勾选，不触发整行单选。
            Box(
                Modifier.size(48.dp)
                    .semantics(mergeDescendants = true) {
                        contentDescription = "选择 " + file.name
                        stateDescription =
                            if (isSelected) "已选中" else "未选中"
                    }
                    .clickable(
                        interactionSource = remember {
                            MutableInteractionSource()
                        },
                        indication = null,
                        role = Role.Checkbox,
                    ) { onToggleCheck(!isSelected) },
                contentAlignment = Alignment.Center,
            ) {
                MochiCheckbox(
                    checked = isSelected,
                    onCheckedChange = null,
                    colors = MochiCheckboxDefaults.colors(
                        checked = Win.AccentBright,
                        ring = Win.TextDim,
                    ),
                )
            }
        } else if (mode == PickerMode.MIDI) {
            Spacer(Modifier.width(48.dp))
        }
        val (icon, tint) = when {
            isDir -> Icons.Filled.Folder to Win.TextDim
            file.extension.lowercase(Locale.ROOT) in listOf("mid", "midi") ->
                Icons.Filled.MusicNote to Win.TextMain
            file.extension.lowercase(Locale.ROOT) == "sf2" ->
                Icons.Filled.AudioFile to Win.TextDim
            else -> Icons.Filled.InsertDriveFile to Win.TextDim
        }
        Icon(icon, null, tint = tint, modifier = Modifier.size(26.dp))
        Spacer(Modifier.width(8.dp))
        Column(Modifier.weight(1f)) {
            Text(
                file.name,
                color = Win.TextMain,
                fontSize = 14.sp,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
            if (showPath) {
                Text(
                    file.parent ?: "",
                    color = Win.TextDim,
                    fontSize = 12.sp,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
        }
        if (showDate) {
            Text(
                formatFileDate(meta.second),
                color = Win.TextDim,
                fontSize = 12.sp,
                modifier = Modifier.width(150.dp).padding(start = 8.dp),
                maxLines = 1,
            )
        }
        if (showType) {
            Text(
                typeLabel(file),
                color = Win.TextDim,
                fontSize = 12.sp,
                modifier = Modifier.width(120.dp).padding(start = 8.dp),
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
        Text(
            if (isDir) "" else formatBytes(meta.third),
            color = Win.TextDim,
            fontSize = 12.sp,
            modifier = Modifier.width(96.dp).padding(start = 8.dp),
            maxLines = 1,
        )
    }
}

internal fun typeLabel(file: File): String = when {
    file.isDirectory -> "文件夹"
    file.extension.lowercase(Locale.ROOT) in listOf("mid", "midi") -> "MIDI 文件"
    file.extension.lowercase(Locale.ROOT) == "sf2" -> "音色库文件"
    file.extension.isBlank() -> "文件"
    else -> file.extension.uppercase(Locale.US) + " 文件"
}

private val fileDateFormat = object : ThreadLocal<SimpleDateFormat>() {
    override fun initialValue(): SimpleDateFormat =
        SimpleDateFormat("yyyy/MM/dd HH:mm", Locale.CHINA)
}

internal fun formatFileDate(millis: Long): String {
    if (millis <= 0) return ""
    return fileDateFormat.get()!!.format(Date(millis))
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
    isCancelled: () -> Boolean = { false },
): Pair<List<File>, String?> {
    val normalizedExts = extensions
        ?.mapTo(HashSet()) { it.lowercase(Locale.ROOT) }
    fun visible(file: File): Boolean =
        showHidden || !file.name.startsWith(".")
    fun matchesType(file: File): Boolean =
        file.isDirectory || normalizedExts == null ||
            file.extension.lowercase(Locale.ROOT) in normalizedExts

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
            searchRecursive(storageRoot(), query, normalizedExts, showHidden, isCancelled) +
                searchRecursive(libraryDir, query, normalizedExts, showHidden, isCancelled) +
                searchRecursive(soundFontDir, query, normalizedExts, showHidden, isCancelled)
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
            searchRecursive(dir, query, normalizedExts, showHidden, isCancelled)
        }
    }
    return sortEntries(
        raw.distinctBy { it.absolutePath }, sortKey, sortAsc,
    ) to null
}

/** 内存内排序（目录恒置顶）；改排序不重读目录时直接复用。 */
internal fun sortEntries(
    entries: List<File>,
    sortKey: SortKey,
    sortAsc: Boolean,
): List<File> {
    val comparator = compareByDescending<File> { it.isDirectory }
        .thenComparator { a, b ->
            val compared = when (sortKey) {
                SortKey.NAME -> a.name.lowercase(Locale.ROOT)
                    .compareTo(b.name.lowercase(Locale.ROOT))
                SortKey.DATE -> a.lastModified().compareTo(b.lastModified())
                SortKey.TYPE -> typeLabel(a).compareTo(typeLabel(b))
                // 目录大小显示为空，排序同样按 0，不拿目录 length 参与
                SortKey.SIZE -> (if (a.isDirectory) 0L else a.length())
                    .compareTo(if (b.isDirectory) 0L else b.length())
            }.coerceIn(-1, 1)
            if (sortAsc) compared else -compared
        }
    return entries.sortedWith(comparator)
}

internal fun searchRecursive(
    root: File,
    query: String,
    extensions: Set<String>?,
    showHidden: Boolean,
    isCancelled: () -> Boolean = { false },
): List<File> {
    if (!root.isDirectory) return emptyList()
    val normalizedExts = extensions
        ?.mapTo(HashSet()) { it.lowercase(Locale.ROOT) }
    val result = mutableListOf<File>()
    try {
        for (file in root.walkTopDown()
            .maxDepth(8)
            // 显式进入的根目录即使隐藏也搜；其下隐藏目录仍按开关过滤
            .onEnter { dir ->
                dir == root || showHidden || !dir.name.startsWith(".")
            }) {
            if (result.size >= 1000 || isCancelled()) break
            if (file.isFile &&
                    file.name.contains(query, ignoreCase = true) &&
                    (normalizedExts == null ||
                        file.extension.lowercase(Locale.ROOT) in normalizedExts) &&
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
