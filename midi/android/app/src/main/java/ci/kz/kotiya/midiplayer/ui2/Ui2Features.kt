@file:OptIn(androidx.compose.foundation.layout.ExperimentalLayoutApi::class)

package ci.kz.kotiya.midiplayer.ui2

import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioTrack
import android.util.Base64
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.FlowRow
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
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Slider
import androidx.compose.material3.SliderDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import ci.kz.kotiya.midiplayer.Win
import ci.kz.kotiya.midiplayer.WorkshopPrefs
import ci.kz.kotiya.midiplayer.core2.CoreLibrary
import ci.kz.kotiya.midiplayer.core2.CorePlayer
import ci.kz.kotiya.midiplayer.core2.CorePlaylist
import ci.kz.kotiya.midiplayer.core2.CorePlaylistStore
import ci.kz.kotiya.midiplayer.core2.CoreSmartList
import ci.kz.kotiya.midiplayer.core2.CoreTrack
import ci.kz.kotiya.midiplayer.core2.coreFormatTime
import ci.kz.kotiya.midiplayer.workshop.CommandStyle
import ci.kz.kotiya.midiplayer.workshop.CommandSyntax
import ci.kz.kotiya.midiplayer.workshop.ExportOptions
import ci.kz.kotiya.midiplayer.workshop.LayoutKind
import ci.kz.kotiya.midiplayer.workshop.MidiEngine
import ci.kz.kotiya.midiplayer.workshop.MusicExporter
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream
import kotlin.math.PI
import kotlin.math.pow
import kotlin.math.sin

/**
 * 27.1 新功能面板：歌单 / 最近·收藏智能列表 / 批量导出 /
 * 节拍器·调音器。独立文件挂曲库窗入口，不动并行路文件。
 * 全部真接线：歌单落盘 CorePlaylistStore，播放走 CorePlayer
 * 队列，批量导出走 MusicExporter 真引擎逐首回执打包 zip，
 * 节拍器/参考音走 AudioTrack 真发声。
 */

private enum class FeatureTab(val label: String) {
    PLAYLISTS("歌单"),
    SMART("智能列表"),
    BATCH("批量导出"),
    TOOLS("节拍器·调音器"),
}

/** 曲库窗右上角入口胶囊 + 全屏对话框。 */
@Composable
internal fun Ui2FeaturesEntryButton(
    library: CoreLibrary,
    onExportFile: (File, String) -> Unit,
    modifier: Modifier = Modifier,
) {
    var open by remember { mutableStateOf(false) }
    Box(
        modifier
            .clip(Ui2.Capsule)
            .background(Ui2.CardFillSoft)
            .border(0.5.dp, Ui2.Highlight, Ui2.Capsule)
            .clickable { open = true }
            .padding(horizontal = 14.dp, vertical = 8.dp),
    ) {
        Text(
            "歌单 · 工具",
            color = Win.TextMain,
            fontSize = 13.sp,
            fontWeight = FontWeight.Bold,
            maxLines = 1,
        )
    }
    if (open) {
        Dialog(
            onDismissRequest = { open = false },
            properties = DialogProperties(usePlatformDefaultWidth = false),
        ) {
            Box(
                Modifier
                    .fillMaxWidth(0.94f)
                    .fillMaxHeight(0.92f)
                    .clip(Ui2.CardRadius)
                    .background(Ui2.CardFill)
                    .border(0.5.dp, Ui2.Highlight, Ui2.CardRadius)
                    .padding(18.dp),
            ) {
                Ui2FeaturesPanel(
                    library = library,
                    onExportFile = { file, name ->
                        open = false
                        onExportFile(file, name)
                    },
                    onClose = { open = false },
                )
            }
        }
    }
}

@Composable
internal fun Ui2FeaturesPanel(
    library: CoreLibrary,
    onExportFile: (File, String) -> Unit,
    onClose: () -> Unit,
) {
    val context = LocalContext.current
    val store = remember { CorePlaylistStore(context) }
    val tracks by library.tracks.collectAsState()
    val displayTitles by library.displayTitles.collectAsState()
    var tab by remember { mutableStateOf(FeatureTab.PLAYLISTS) }

    fun titleOf(track: CoreTrack): String =
        displayTitles[track.id] ?: track.title

    fun playQueue(queue: List<CoreTrack>, start: CoreTrack) {
        if (queue.isEmpty()) return
        CorePlayer.setQueue(queue)
        CorePlayer.load(start, autoplay = true)
        library.recordPlayed(start.id)
    }

    Column(Modifier.fillMaxSize()) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text(
                "歌单与工具",
                color = Win.TextMain,
                fontSize = 20.sp,
                fontWeight = FontWeight.ExtraBold,
                modifier = Modifier.weight(1f),
            )
            Ui2GhostButton("关闭") { onClose() }
        }
        Spacer(Modifier.height(10.dp))
        FlowRow(
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            FeatureTab.entries.forEach { item ->
                Ui2Chip(item.label, tab == item) { tab = item }
            }
        }
        Spacer(Modifier.height(12.dp))
        Box(Modifier.weight(1f)) {
            when (tab) {
                FeatureTab.PLAYLISTS -> PlaylistsTab(
                    store = store,
                    tracks = tracks,
                    titleOf = ::titleOf,
                    onPlay = ::playQueue,
                )
                FeatureTab.SMART -> SmartTab(
                    library = library,
                    tracks = tracks,
                    titleOf = ::titleOf,
                    onPlay = ::playQueue,
                )
                FeatureTab.BATCH -> BatchTab(
                    tracks = tracks,
                    titleOf = ::titleOf,
                    onExportFile = onExportFile,
                )
                FeatureTab.TOOLS -> ToolsTab()
            }
        }
    }
}

@Composable
private fun FeatureTextField(
    value: String,
    hint: String,
    modifier: Modifier = Modifier,
    onChange: (String) -> Unit,
) {
    Box(
        modifier
            .clip(Ui2.InnerRadius)
            .background(Ui2.CardFillSoft)
            .border(0.5.dp, Ui2.Highlight, Ui2.InnerRadius)
            .padding(horizontal = 12.dp, vertical = 10.dp),
    ) {
        if (value.isEmpty()) {
            Text(hint, color = Win.TextDim, fontSize = 13.sp)
        }
        BasicTextField(
            value = value,
            onValueChange = onChange,
            singleLine = true,
            textStyle = TextStyle(color = Win.TextMain, fontSize = 13.sp),
            cursorBrush = SolidColor(Win.AccentBright),
            modifier = Modifier.fillMaxWidth(),
        )
    }
}

@Composable
private fun TrackRow(
    track: CoreTrack,
    title: String,
    trailing: @Composable () -> Unit,
    onClick: () -> Unit,
) {
    Row(
        Modifier
            .fillMaxWidth()
            .clip(Ui2.InnerRadius)
            .background(Ui2.CardFillSoft)
            .clickable { onClick() }
            .padding(horizontal = 12.dp, vertical = 9.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Column(Modifier.weight(1f)) {
            Text(
                title,
                color = Win.TextMain,
                fontSize = 14.sp,
                fontWeight = FontWeight.SemiBold,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
            Text(
                "${coreFormatTime(track.duration)} · " +
                    "${track.channelCount} 通道 · ${track.noteCount} 音符",
                color = Win.TextDim,
                fontSize = 11.sp,
                maxLines = 1,
            )
        }
        trailing()
    }
}

// MARK: 歌单

@Composable
private fun PlaylistsTab(
    store: CorePlaylistStore,
    tracks: List<CoreTrack>,
    titleOf: (CoreTrack) -> String,
    onPlay: (List<CoreTrack>, CoreTrack) -> Unit,
) {
    val playlists by store.playlists.collectAsState()
    var newName by remember { mutableStateOf("") }
    var expandedId by remember { mutableStateOf<String?>(null) }
    var addingToId by remember { mutableStateOf<String?>(null) }
    var renamingId by remember { mutableStateOf<String?>(null) }
    var renameText by remember { mutableStateOf("") }
    var status by remember { mutableStateOf<String?>(null) }

    Column(
        Modifier.fillMaxSize().verticalScroll(rememberScrollState()),
        verticalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Row(
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            FeatureTextField(
                newName, "新歌单名称", Modifier.weight(1f),
            ) { newName = it.take(CorePlaylistStore.MAX_NAME) }
            Ui2PrimaryButton("新建歌单") {
                val created = store.create(newName)
                status = if (created != null) {
                    newName = ""
                    expandedId = created.id
                    "已创建歌单「${created.name}」"
                } else {
                    "歌单已达上限 ${CorePlaylistStore.MAX_PLAYLISTS} 个"
                }
            }
        }
        status?.let { Ui2StatusLine(it) }
        if (playlists.isEmpty()) {
            Ui2StatusLine("还没有歌单。新建一个，把曲库里的曲加进来整单播放。")
        }
        playlists.forEach { playlist ->
            val (resolved, missing) = store.resolve(playlist, tracks)
            val expanded = expandedId == playlist.id
            Ui2Card(Modifier.fillMaxWidth()) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Column(Modifier.weight(1f)) {
                        Text(
                            playlist.name,
                            color = Win.TextMain,
                            fontSize = 16.sp,
                            fontWeight = FontWeight.Bold,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                        Text(
                            "${resolved.size} 首" +
                                if (missing > 0) {
                                    " · $missing 首已不在曲库"
                                } else {
                                    ""
                                },
                            color = Win.TextDim,
                            fontSize = 12.sp,
                        )
                    }
                    Ui2PrimaryButton(
                        "播放全部",
                        enabled = resolved.isNotEmpty(),
                    ) { onPlay(resolved, resolved.first()) }
                    Spacer(Modifier.width(8.dp))
                    Ui2GhostButton(if (expanded) "收起" else "展开") {
                        expandedId = if (expanded) null else playlist.id
                    }
                }
                if (expanded) {
                    Spacer(Modifier.height(10.dp))
                    FlowRow(
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                        verticalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        Ui2GhostButton("添加曲目") {
                            addingToId =
                                if (addingToId == playlist.id) {
                                    null
                                } else {
                                    playlist.id
                                }
                        }
                        Ui2GhostButton("重命名") {
                            renamingId = playlist.id
                            renameText = playlist.name
                        }
                        Ui2GhostButton("删除歌单", danger = true) {
                            store.delete(playlist.id)
                            status = "已删除歌单「${playlist.name}」"
                        }
                    }
                    if (renamingId == playlist.id) {
                        Spacer(Modifier.height(8.dp))
                        Row(
                            horizontalArrangement =
                                Arrangement.spacedBy(8.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            FeatureTextField(
                                renameText, "歌单名称",
                                Modifier.weight(1f),
                            ) {
                                renameText =
                                    it.take(CorePlaylistStore.MAX_NAME)
                            }
                            Ui2PrimaryButton("保存") {
                                status = if (store.rename(
                                        playlist.id, renameText,
                                    )
                                ) {
                                    renamingId = null
                                    "已重命名为「${renameText.trim()}」"
                                } else {
                                    "名称不能为空"
                                }
                            }
                        }
                    }
                    if (addingToId == playlist.id) {
                        Spacer(Modifier.height(8.dp))
                        Text(
                            "点曲目加入歌单（已在单内的不再重复）",
                            color = Win.TextDim,
                            fontSize = 12.sp,
                        )
                        Spacer(Modifier.height(6.dp))
                        Column(
                            verticalArrangement =
                                Arrangement.spacedBy(6.dp),
                        ) {
                            tracks.forEach { track ->
                                val inside =
                                    track.id in playlist.trackIds
                                TrackRow(
                                    track, titleOf(track),
                                    trailing = {
                                        Text(
                                            if (inside) "已在单内" else "＋ 加入",
                                            color = if (inside) {
                                                Win.TextDim
                                            } else {
                                                Win.AccentBright
                                            },
                                            fontSize = 12.sp,
                                            fontWeight = FontWeight.Bold,
                                        )
                                    },
                                ) {
                                    status = if (store.addTrack(
                                            playlist.id, track.id,
                                        )
                                    ) {
                                        "已加入「${titleOf(track)}」"
                                    } else {
                                        "「${titleOf(track)}」已在歌单内"
                                    }
                                }
                            }
                            if (tracks.isEmpty()) {
                                Ui2StatusLine("曲库是空的，先导入 MIDI。")
                            }
                        }
                    }
                    Spacer(Modifier.height(8.dp))
                    if (resolved.isEmpty()) {
                        Ui2StatusLine("歌单是空的，点「添加曲目」选曲。")
                    }
                    Column(
                        verticalArrangement = Arrangement.spacedBy(6.dp),
                    ) {
                        resolved.forEachIndexed { index, track ->
                            TrackRow(
                                track, titleOf(track),
                                trailing = {
                                    Row(
                                        horizontalArrangement =
                                            Arrangement.spacedBy(4.dp),
                                    ) {
                                        Ui2GhostButton(
                                            "↑",
                                            enabled = index > 0,
                                        ) {
                                            store.moveTrack(
                                                playlist.id,
                                                index, index - 1,
                                            )
                                        }
                                        Ui2GhostButton(
                                            "↓",
                                            enabled =
                                                index < resolved.lastIndex,
                                        ) {
                                            store.moveTrack(
                                                playlist.id,
                                                index, index + 1,
                                            )
                                        }
                                        Ui2GhostButton(
                                            "移除", danger = true,
                                        ) {
                                            store.removeTrack(
                                                playlist.id, track.id,
                                            )
                                        }
                                    }
                                },
                            ) { onPlay(resolved, track) }
                        }
                    }
                }
            }
        }
    }
}

// MARK: 智能列表

@Composable
private fun SmartTab(
    library: CoreLibrary,
    tracks: List<CoreTrack>,
    titleOf: (CoreTrack) -> String,
    onPlay: (List<CoreTrack>, CoreTrack) -> Unit,
) {
    val favorites by library.favorites.collectAsState()
    val lastPlayed by library.lastPlayed.collectAsState()
    var kind by remember { mutableStateOf(CoreSmartList.RECENT) }
    val list = remember(kind, tracks, favorites, lastPlayed) {
        CorePlaylistStore.smartTracks(
            kind, tracks, favorites, lastPlayed,
        )
    }
    Column(Modifier.fillMaxSize()) {
        FlowRow(
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            CoreSmartList.entries.forEach { item ->
                Ui2Chip(item.label, kind == item) { kind = item }
            }
            Ui2PrimaryButton(
                "播放全部", enabled = list.isNotEmpty(),
            ) { onPlay(list, list.first()) }
        }
        Spacer(Modifier.height(10.dp))
        if (list.isEmpty()) {
            Ui2StatusLine(
                when (kind) {
                    CoreSmartList.RECENT -> "还没有播放记录，播一首就会出现在这里。"
                    CoreSmartList.FAVORITES -> "还没有收藏曲目。"
                    CoreSmartList.NEVER_PLAYED -> "曲库里的曲都播过了。"
                    else -> "曲库是空的，先导入 MIDI。"
                },
            )
        }
        Column(
            Modifier.weight(1f).verticalScroll(rememberScrollState()),
            verticalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            list.forEach { track ->
                val fav = track.id in favorites
                TrackRow(
                    track, titleOf(track),
                    trailing = {
                        Ui2GhostButton(if (fav) "♥ 已收藏" else "♡ 收藏") {
                            library.toggleFavorite(track.id)
                        }
                    },
                ) { onPlay(list, track) }
            }
        }
    }
}

// MARK: 批量导出

private enum class BatchKind(val label: String, val ext: String) {
    STRUCTURE("结构 .mcstructure", "mcstructure"),
    FLAT_ZIP("网易平坦 zip", "zip"),
    MCWORLD("国际 .mcworld", "mcworld"),
}

private data class BatchReceipt(
    val title: String,
    val ok: Boolean,
    val detail: String,
)

@Composable
private fun BatchTab(
    tracks: List<CoreTrack>,
    titleOf: (CoreTrack) -> String,
    onExportFile: (File, String) -> Unit,
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var selected by remember { mutableStateOf<Set<String>>(emptySet()) }
    var kind by remember { mutableStateOf(BatchKind.STRUCTURE) }
    var exporting by remember { mutableStateOf(false) }
    var progressText by remember { mutableStateOf<String?>(null) }
    var receipts by remember { mutableStateOf<List<BatchReceipt>>(emptyList()) }
    var confirmMismatch by remember { mutableStateOf(false) }
    var job by remember { mutableStateOf<Job?>(null) }

    val style = remember {
        CommandStyle.entries.firstOrNull {
            it.name == WorkshopPrefs.styleName(context)
        } ?: CommandStyle.NETEASE
    }
    val syntax = when (style) {
        CommandStyle.FOLLOW -> style.resolve(kind == BatchKind.MCWORLD)
        CommandStyle.NETEASE -> CommandSyntax.NETEASE
        CommandStyle.INTERNATIONAL -> CommandSyntax.INTERNATIONAL
    }
    val syntaxLabel =
        if (syntax == CommandSyntax.INTERNATIONAL) "国际新语法" else "网易旧语法"
    val mismatch = style != CommandStyle.FOLLOW && (
        (kind == BatchKind.MCWORLD &&
            syntax == CommandSyntax.NETEASE) ||
            (kind != BatchKind.MCWORLD &&
                syntax == CommandSyntax.INTERNATIONAL)
        )

    fun startExport() {
        val chosen = tracks.filter { it.id in selected }
        if (chosen.isEmpty() || exporting) return
        if (mismatch && !confirmMismatch) {
            confirmMismatch = true
            progressText = "警告：你选的是${syntaxLabel}，与该格式通常用的" +
                "语法不一致，进游戏可能无声。再点一次按${syntaxLabel}继续。"
            return
        }
        exporting = true
        receipts = emptyList()
        job = scope.launch {
            try {
                val result = withContext(Dispatchers.Default) {
                    runBatchExport(
                        context = context,
                        chosen = chosen,
                        kind = kind,
                        syntax = syntax,
                        titleOf = titleOf,
                        onProgress = { text ->
                            scope.launch { progressText = text }
                        },
                    )
                }
                receipts = result.second
                val zipFile = result.first
                progressText = if (zipFile != null) {
                    "批量导出完成：成功 " +
                        "${result.second.count { it.ok }} 首，" +
                        "失败 ${result.second.count { !it.ok }} 首，" +
                        "已打包 zip 请选择保存位置。"
                } else {
                    "批量导出全部失败，没有生成文件，原因见下方回执。"
                }
                if (zipFile != null) {
                    onExportFile(zipFile, zipFile.name)
                }
            } catch (e: CancellationException) {
                progressText = "批量导出已取消。"
                throw e
            } catch (e: Exception) {
                progressText = "批量导出失败：${e.message ?: "未知错误"}"
            } finally {
                exporting = false
                confirmMismatch = false
            }
        }
    }

    Column(Modifier.fillMaxSize()) {
        FlowRow(
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            BatchKind.entries.forEach { item ->
                Ui2Chip(item.label, kind == item) {
                    kind = item
                    confirmMismatch = false
                }
            }
        }
        Spacer(Modifier.height(8.dp))
        Text(
            "语法跟随工坊设置：$syntaxLabel · 已选 ${selected.size} 首 · " +
                "逐首真导出打包成一个 zip，超 150k 块的单首失败不拖累整批",
            color = Win.TextDim,
            fontSize = 12.sp,
        )
        Spacer(Modifier.height(8.dp))
        FlowRow(
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Ui2GhostButton("全选", enabled = !exporting) {
                selected = tracks.map { it.id }.toSet()
            }
            Ui2GhostButton("清空", enabled = !exporting) {
                selected = emptySet()
            }
            if (exporting) {
                Ui2GhostButton("取消导出", danger = true) { job?.cancel() }
            } else {
                Ui2PrimaryButton(
                    if (confirmMismatch) "确认按${syntaxLabel}导出"
                    else "批量导出 ${selected.size} 首",
                    enabled = selected.isNotEmpty(),
                ) { startExport() }
            }
        }
        progressText?.let {
            Spacer(Modifier.height(8.dp))
            Ui2StatusLine(it, isError = mismatch && confirmMismatch)
        }
        if (receipts.isNotEmpty()) {
            Spacer(Modifier.height(8.dp))
            Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                receipts.forEach { receipt ->
                    Text(
                        (if (receipt.ok) "✓ " else "✗ ") +
                            "${receipt.title}：${receipt.detail}",
                        color = if (receipt.ok) {
                            Win.TextMain
                        } else {
                            Win.Danger
                        },
                        fontSize = 12.sp,
                    )
                }
            }
        }
        Spacer(Modifier.height(10.dp))
        if (tracks.isEmpty()) {
            Ui2StatusLine("曲库是空的，先导入 MIDI。")
        }
        Column(
            Modifier.weight(1f).verticalScroll(rememberScrollState()),
            verticalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            tracks.forEach { track ->
                val checked = track.id in selected
                TrackRow(
                    track, titleOf(track),
                    trailing = {
                        Text(
                            if (checked) "☑ 已选" else "☐ 选择",
                            color = if (checked) {
                                Win.AccentBright
                            } else {
                                Win.TextDim
                            },
                            fontSize = 13.sp,
                            fontWeight = FontWeight.Bold,
                        )
                    },
                ) {
                    if (!exporting) {
                        selected = if (checked) {
                            selected - track.id
                        } else {
                            selected + track.id
                        }
                    }
                }
            }
        }
    }
}

/**
 * 批量导出真引擎：逐首 MidiEngine.parse + MusicExporter 生成，
 * 字节校验后写入 zip；单首失败记回执继续下一首。
 * 返回 zip 文件（全失败为 null）+ 逐首回执。
 */
private suspend fun runBatchExport(
    context: android.content.Context,
    chosen: List<CoreTrack>,
    kind: BatchKind,
    syntax: CommandSyntax,
    titleOf: (CoreTrack) -> String,
    onProgress: (String) -> Unit,
): Pair<File?, List<BatchReceipt>> {
    val receipts = mutableListOf<BatchReceipt>()
    val usedNames = mutableSetOf<String>()
    val cacheDir = File(context.cacheDir, "exports").apply { mkdirs() }
    val stamp = System.currentTimeMillis()
    val zipFile = File(cacheDir, "批量导出-$stamp.zip")
    var written = 0
    try {
        ZipOutputStream(zipFile.outputStream().buffered()).use { zip ->
            chosen.forEachIndexed { index, track ->
                if (!currentCoroutineContext().isActive) {
                    throw CancellationException("批量导出已取消")
                }
                val title = titleOf(track)
                onProgress("正在导出 ${index + 1}/${chosen.size}：$title")
                try {
                    val song = MidiEngine.parse(
                        track.file.readBytes(), track.file.name,
                    )
                    val baseOptions = ExportOptions(
                        title = title.filter {
                            it.code >= 0x20 && it.code != 0x7F
                        }.trim().take(512).ifBlank { "音乐" },
                        structureName = "mystructure:音乐",
                        layout = LayoutKind.SPIRAL,
                        side = 16,
                        mutedChannels = emptySet(),
                        soundOverrides = emptyMap(),
                        syntax = syntax,
                    )
                    val rough = MusicExporter.estimate(song, baseOptions)
                    require(rough.blocks <= 150_000) {
                        "命令块 ${rough.blocks} 超过 150k 上限"
                    }
                    require(rough.events > 0) { "没有可导出的命令" }
                    val side = MusicExporter.autoSide(
                        rough.blocks, LayoutKind.SPIRAL,
                    )
                    val options = baseOptions.copy(side = side)
                    fun levelDat(): ByteArray {
                        val b64 = context.assets.open("level.dat.b64")
                            .use { it.readBytes() }
                            .toString(Charsets.UTF_8)
                        return Base64.decode(b64, Base64.DEFAULT)
                    }
                    val bytes = when (kind) {
                        BatchKind.STRUCTURE ->
                            MusicExporter.buildStructure(song, options, { _, _ -> })
                        BatchKind.FLAT_ZIP ->
                            MusicExporter.buildFlatWorldZip(
                                song, options, levelDat(), { _, _ -> },
                            )
                        BatchKind.MCWORLD ->
                            MusicExporter.buildMcWorld(
                                song, options, levelDat(), { _, _ -> },
                            )
                    }
                    require(bytes.isNotEmpty()) { "导出字节为空" }
                    val tag =
                        if (syntax == CommandSyntax.INTERNATIONAL) {
                            "国际新语法"
                        } else {
                            "网易旧语法"
                        }
                    val base = MusicExporter.sanitizeFileBase(
                        title.ifBlank { "音乐" }, "音乐",
                    )
                    var entryName = when (kind) {
                        BatchKind.STRUCTURE -> "$base-$tag.mcstructure"
                        BatchKind.FLAT_ZIP -> "$base-$tag-平坦地图.zip"
                        BatchKind.MCWORLD -> "$base-$tag.mcworld"
                    }
                    var suffix = 2
                    while (!usedNames.add(entryName)) {
                        entryName = entryName.replace(
                            Regex("(\\.[^.]+)$"), "-${suffix++}$1",
                        )
                    }
                    zip.putNextEntry(ZipEntry(entryName))
                    zip.write(bytes)
                    zip.closeEntry()
                    written++
                    receipts += BatchReceipt(
                        title, true,
                        "$entryName · ${rough.blocks} 块 · " +
                            "${bytes.size / 1024} KB",
                    )
                } catch (e: CancellationException) {
                    throw e
                } catch (e: Exception) {
                    receipts += BatchReceipt(
                        title, false, e.message ?: "导出失败",
                    )
                }
            }
        }
    } catch (e: CancellationException) {
        zipFile.delete()
        throw e
    }
    if (written == 0) {
        zipFile.delete()
        return null to receipts
    }
    require(zipFile.isFile && zipFile.length() > 0) {
        "批量导出 zip 写入不完整，请重试"
    }
    return zipFile to receipts
}

// MARK: 节拍器 · 调音器（AudioTrack 真发声）

/** 参考音/节拍点击发声：正弦合成，强拍高音弱拍低音。 */
private object FeatureTone {
    private const val SAMPLE_RATE = 44100
    @Volatile private var referenceTrack: AudioTrack? = null
    @Volatile private var referenceThread: Thread? = null

    private fun newTrack(): AudioTrack =
        AudioTrack.Builder()
            .setAudioAttributes(
                AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_MEDIA)
                    .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC)
                    .build(),
            )
            .setAudioFormat(
                AudioFormat.Builder()
                    .setSampleRate(SAMPLE_RATE)
                    .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                    .setChannelMask(AudioFormat.CHANNEL_OUT_MONO)
                    .build(),
            )
            .setBufferSizeInBytes(SAMPLE_RATE / 5 * 2)
            .setTransferMode(AudioTrack.MODE_STREAM)
            .build()

    /** 节拍点击：60ms 正弦衰减，强拍 1568Hz 弱拍 1046Hz。 */
    fun click(accent: Boolean) {
        val freq = if (accent) 1568.0 else 1046.0
        Thread {
            val track = newTrack()
            try {
                val frames = SAMPLE_RATE * 60 / 1000
                val pcm = ShortArray(frames)
                for (i in 0 until frames) {
                    val t = i.toDouble() / SAMPLE_RATE
                    val env = 1.0 - i.toDouble() / frames
                    pcm[i] = (sin(2 * PI * freq * t) * env * 0.7 *
                        Short.MAX_VALUE).toInt().toShort()
                }
                track.play()
                track.write(pcm, 0, pcm.size)
                Thread.sleep(90)
            } catch (_: Exception) {
                // 发声失败不崩界面
            } finally {
                runCatching { track.stop() }
                track.release()
            }
        }.start()
    }

    /** 参考音持续发声（调音器），再次调用换音，stop 停。 */
    @Synchronized
    fun playReference(freq: Double) {
        stopReference()
        val track = newTrack()
        referenceTrack = track
        referenceThread = Thread {
            try {
                track.play()
                var phase = 0.0
                val step = 2 * PI * freq / SAMPLE_RATE
                val chunk = ShortArray(1024)
                while (!Thread.currentThread().isInterrupted &&
                    referenceTrack === track
                ) {
                    for (i in chunk.indices) {
                        // 基频+弱二次谐波，接近乐器听感不刺耳
                        val v = sin(phase) * 0.75 + sin(phase * 2) * 0.2
                        chunk[i] = (v * 0.6 * Short.MAX_VALUE)
                            .toInt().toShort()
                        phase += step
                        if (phase > 2 * PI) phase -= 2 * PI
                    }
                    if (track.write(chunk, 0, chunk.size) < 0) break
                }
            } catch (_: Exception) {
            } finally {
                runCatching { track.stop() }
                track.release()
            }
        }.apply { start() }
    }

    @Synchronized
    fun stopReference() {
        referenceThread?.interrupt()
        referenceThread = null
        referenceTrack = null
    }
}

private data class ReferenceNote(val name: String, val midi: Int) {
    val freq: Double get() = 440.0 * 2.0.pow((midi - 69) / 12.0)
}

@Composable
private fun ToolsTab() {
    val scope = rememberCoroutineScope()
    var bpm by remember { mutableIntStateOf(100) }
    var beatsPerBar by remember { mutableIntStateOf(4) }
    var running by remember { mutableStateOf(false) }
    var beat by remember { mutableIntStateOf(-1) }
    var job by remember { mutableStateOf<Job?>(null) }
    var lastTap by remember { mutableLongStateOf(0L) }
    var tapCount by remember { mutableIntStateOf(0) }
    var playingNote by remember { mutableStateOf<String?>(null) }

    DisposableEffect(Unit) {
        onDispose {
            job?.cancel()
            FeatureTone.stopReference()
        }
    }

    fun stopMetronome() {
        job?.cancel()
        job = null
        running = false
        beat = -1
    }

    fun startMetronome() {
        stopMetronome()
        running = true
        job = scope.launch {
            var current = 0
            var nextAt = System.nanoTime()
            while (isActive) {
                beat = current
                FeatureTone.click(accent = current == 0)
                val intervalNs = 60_000_000_000L / bpm.coerceIn(30, 240)
                nextAt += intervalNs
                val waitMs =
                    ((nextAt - System.nanoTime()) / 1_000_000)
                        .coerceAtLeast(1)
                delay(waitMs)
                current = (current + 1) % beatsPerBar.coerceIn(2, 6)
            }
        }
    }

    Column(
        Modifier.fillMaxSize().verticalScroll(rememberScrollState()),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Ui2Card(Modifier.fillMaxWidth()) {
            Text(
                "节拍器",
                color = Win.TextMain,
                fontSize = 16.sp,
                fontWeight = FontWeight.Bold,
            )
            Spacer(Modifier.height(6.dp))
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(
                    "$bpm BPM",
                    color = Win.TextMain,
                    fontSize = 30.sp,
                    fontWeight = FontWeight.ExtraBold,
                    modifier = Modifier.weight(1f),
                )
                Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    (0 until beatsPerBar).forEach { index ->
                        Box(
                            Modifier
                                .size(if (index == 0) 16.dp else 12.dp)
                                .clip(CircleShape)
                                .background(
                                    when {
                                        beat != index -> Ui2.CardFillSoft
                                        index == 0 -> Win.AccentBright
                                        else -> Color.White
                                    },
                                )
                                .border(
                                    0.5.dp, Ui2.Highlight, CircleShape,
                                ),
                        )
                    }
                }
            }
            Slider(
                value = bpm.toFloat(),
                onValueChange = { bpm = it.toInt().coerceIn(30, 240) },
                valueRange = 30f..240f,
                colors = SliderDefaults.colors(
                    thumbColor = Win.AccentBright,
                    activeTrackColor = Win.AccentBright,
                ),
            )
            FlowRow(
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                listOf(60, 80, 100, 120, 140, 160).forEach { preset ->
                    Ui2Chip("$preset", bpm == preset) { bpm = preset }
                }
            }
            Spacer(Modifier.height(8.dp))
            Row(
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text("每小节", color = Win.TextDim, fontSize = 13.sp)
                (2..6).forEach { count ->
                    Ui2Chip("$count 拍", beatsPerBar == count) {
                        beatsPerBar = count
                    }
                }
            }
            Spacer(Modifier.height(10.dp))
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Ui2PrimaryButton(
                    if (running) "停止" else "开始",
                    Modifier.weight(1f),
                ) {
                    if (running) stopMetronome() else startMetronome()
                }
                Ui2GhostButton("点按测速") {
                    val now = System.currentTimeMillis()
                    val gap = now - lastTap
                    if (gap in 250..2000) {
                        val measured = (60_000 / gap).toInt()
                        bpm = if (tapCount == 0) {
                            measured
                        } else {
                            ((bpm + measured) / 2).coerceIn(30, 240)
                        }
                        tapCount++
                    } else {
                        tapCount = 0
                    }
                    lastTap = now
                }
            }
            Text(
                "强拍高音、弱拍低音；改 BPM/拍数下一拍生效。",
                color = Win.TextDim,
                fontSize = 12.sp,
            )
        }

        Ui2Card(Modifier.fillMaxWidth()) {
            Text(
                "调音器 · 参考音",
                color = Win.TextMain,
                fontSize = 16.sp,
                fontWeight = FontWeight.Bold,
            )
            Spacer(Modifier.height(4.dp))
            Text(
                "点音名持续发参考音，再点一次停。A4 = 440Hz。",
                color = Win.TextDim,
                fontSize = 12.sp,
            )
            Spacer(Modifier.height(8.dp))
            Text("吉他标准调弦", color = Win.TextDim, fontSize = 12.sp)
            Spacer(Modifier.height(6.dp))
            FlowRow(
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                listOf(
                    ReferenceNote("E2 ⑥", 40),
                    ReferenceNote("A2 ⑤", 45),
                    ReferenceNote("D3 ④", 50),
                    ReferenceNote("G3 ③", 55),
                    ReferenceNote("B3 ②", 59),
                    ReferenceNote("E4 ①", 64),
                ).forEach { note ->
                    Ui2Chip(
                        "${note.name} · ${"%.1f".format(note.freq)}Hz",
                        playingNote == note.name,
                    ) {
                        if (playingNote == note.name) {
                            FeatureTone.stopReference()
                            playingNote = null
                        } else {
                            FeatureTone.playReference(note.freq)
                            playingNote = note.name
                        }
                    }
                }
            }
            Spacer(Modifier.height(10.dp))
            Text("半音阶 C4–C5", color = Win.TextDim, fontSize = 12.sp)
            Spacer(Modifier.height(6.dp))
            FlowRow(
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                listOf(
                    "C4", "C#4", "D4", "D#4", "E4", "F4", "F#4",
                    "G4", "G#4", "A4", "A#4", "B4", "C5",
                ).forEachIndexed { index, name ->
                    val note = ReferenceNote(name, 60 + index)
                    Ui2Chip(name, playingNote == name) {
                        if (playingNote == name) {
                            FeatureTone.stopReference()
                            playingNote = null
                        } else {
                            FeatureTone.playReference(note.freq)
                            playingNote = name
                        }
                    }
                }
            }
            playingNote?.let { name ->
                Spacer(Modifier.height(8.dp))
                Ui2GhostButton("停止参考音（$name）", danger = true) {
                    FeatureTone.stopReference()
                    playingNote = null
                }
            }
        }
    }
}
