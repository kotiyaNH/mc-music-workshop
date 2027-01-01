@file:OptIn(androidx.compose.foundation.layout.ExperimentalLayoutApi::class)

package ci.kz.kotiya.midiplayer.ui2

import android.media.AudioAttributes
import androidx.compose.animation.ExitTransition
import androidx.compose.animation.EnterTransition
import android.media.AudioFormat
import android.media.AudioTrack
import android.util.Base64
import androidx.compose.foundation.background
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInHorizontally
import androidx.compose.animation.slideOutHorizontally
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.items as lazyItems
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items as gridItems
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import ci.kz.kotiya.midiplayer.Win
import ci.kz.kotiya.midiplayer.WorkshopPrefs
import ci.kz.kotiya.midiplayer.core2.CoreLibrary
import ci.kz.kotiya.midiplayer.core2.CorePlayer
import ci.kz.kotiya.midiplayer.core2.CorePlaylist
import ci.kz.kotiya.midiplayer.core2.CoreCoverStore
import ci.kz.kotiya.midiplayer.core2.CorePlaylistStore
import ci.kz.kotiya.midiplayer.core2.CoreMidi
import ci.kz.kotiya.midiplayer.core2.CoreMidiParseException
import ci.kz.kotiya.midiplayer.core2.CoreSmartList
import ci.kz.kotiya.midiplayer.core2.CoreTrack
import ci.kz.kotiya.midiplayer.ui2.shell.LocalPhoneForm
import ci.kz.kotiya.midiplayer.ui2.shell.rememberWindowLazyGridState
import ci.kz.kotiya.midiplayer.ui2.shell.rememberWindowLazyListState
import ci.kz.kotiya.midiplayer.ui2.shell.rememberWindowScrollState
import ci.kz.kotiya.midiplayer.workshop.CommandStyle
import ci.kz.kotiya.midiplayer.workshop.CommandSyntax
import ci.kz.kotiya.midiplayer.workshop.ExportOptions
import ci.kz.kotiya.midiplayer.workshop.LayoutKind
import ci.kz.kotiya.midiplayer.workshop.MusicExporter
import ci.kz.kotiya.midiplayer.workshop.SaveEncryption
import kotlinx.collections.immutable.persistentListOf
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import ui.feice.mochi.basic.MochiCheckbox
import ui.feice.mochi.basic.MochiCheckboxDefaults
import ui.feice.mochi.basic.MochiConfirmationDialog
import ui.feice.mochi.basic.MochiDialogAction
import ui.feice.mochi.basic.MochiDialogActionRole
import ui.feice.mochi.basic.MochiEmptyState
import ui.feice.mochi.basic.MochiSurface
import ui.feice.mochi.basic.MochiTabRow
import ui.feice.mochi.basic.MochiTextField
import ui.feice.mochi.basic.MochiTextFieldDefaults
import ui.feice.mochi.basic.MochiWavyProgressBar
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.IOException
import java.net.ConnectException
import java.net.HttpURLConnection
import java.net.SocketTimeoutException
import java.net.URL
import java.net.UnknownHostException
import java.util.zip.GZIPInputStream
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream
import javax.net.ssl.SSLException
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.pow
import kotlin.math.sin

/**
 * 新功能面板：歌单 / 智能推荐 / 最近·收藏智能列表 /
 * 链接导入（粘贴直链下载）/ 批量导出 / 节拍器·调音器。
 * 独立文件挂曲库窗入口，不动并行路文件。
 * 全部真接线：歌单落盘 CorePlaylistStore，播放走 CorePlayer
 * 队列，推荐只读本地信号打分，在线下载流式限读 64MB 后
 * 走 CoreLibrary.importBytesWithResult 真回执，批量导出走
 * MusicExporter 真引擎逐首回执打包 zip，节拍器/参考音走
 * AudioTrack 真发声。
 *
 * 27.8.8 Mochi 全面重构（本文件）：页签/智能列表种类/批量
 * 格式换 MochiTabRow（横滑+选中下划线动画+自动滚到选中），
 * 文本输入换 MochiTextField（胶囊 48 高、聚焦清除钮、莫奈
 * 光标），曲目行换 MochiSurface 按压高光，下载进度换
 * MochiWavyProgressBar，节拍器滑杆换 MochiSlider（预设
 * detents 吸附），批量勾选换 MochiCheckbox，空态换
 * MochiEmptyState。主/次按钮与 chip 走 Ui2Glass 共享控件
 * （内部已换 MochiButton/MochiChip），调用点保留。全屏
 * 面板对话框保留 Dialog 容器：MochiDialog 是 320dp 警告框、
 * 装不下 94%×92% 面板，强换会丢平板双栏与关闭手势。
 */

private enum class FeatureTab(val label: String) {
    PLAYLISTS("歌单"),
    RECOMMEND("推荐"),
    SMART("智能列表"),
    LINK_IMPORT("链接导入"),
    BATCH("批量导出文件"),
    TOOLS("节拍器和调音器"),
}

/** 曲库窗右上角入口胶囊 + 全屏对话框。 */
@Composable
internal fun Ui2FeaturesEntryButton(
    library: CoreLibrary,
    onExportFile: (File, String) -> Unit,
    modifier: Modifier = Modifier,
) {
    var open by remember { mutableStateOf(false) }
    // 27.8.8 Mochi 入口胶囊：高 48 与筛选行同高，补防连点守卫
    Box(modifier) {
        MochiEntryButton("工具") { open = true }
    }
    if (open) {
        Dialog(
            onDismissRequest = { open = false },
            properties = DialogProperties(usePlatformDefaultWidth = false),
        ) {
            // 超宽屏限宽 1240dp 居中，曲目行不再拉成一条；
            // 平板/手机仍占 94% 宽
            BoxWithConstraints(
                Modifier.fillMaxSize(),
                contentAlignment = Alignment.Center,
            ) {
                // 全屏面板内层：MochiSurface 换芯（原自绘
                // clip+background+border）；Dialog 容器与
                // 94%×92% 尺寸口径不变。
                MochiSurface(
                    // 面板入场：淡入+上浮微缩放（旧版
                    // Dialog 内容整块硬弹）；总闸关瞬时。
                    modifier = Modifier
                        .ui2Enter(0)
                        .width(minOf(maxWidth * 0.94f, 1240.dp))
                        .height(maxHeight * 0.92f),
                    shape = Ui2CardShape,
                    color = Ui2.CardFill,
                    contentColor = Win.TextMain,
                ) {
                Box(
                    Modifier.fillMaxSize().padding(24.dp),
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
    }
}

@Composable
internal fun Ui2FeaturesPanel(
    library: CoreLibrary,
    onExportFile: (File, String) -> Unit,
    onClose: () -> Unit,
) {
    val context = LocalContext.current
    val store = remember { CorePlaylistStore.getInstance(context) }
    val tracks by library.tracks.collectAsState()
    val displayTitles by library.displayTitles.collectAsState()
    var tabName by rememberSaveable(key = "win-features-tab") {
        mutableStateOf(FeatureTab.PLAYLISTS.name)
    }
    val tab = FeatureTab.entries.firstOrNull { it.name == tabName }
        ?: FeatureTab.PLAYLISTS

    fun titleOf(track: CoreTrack): String =
        displayTitles[track.id] ?: track.title

    fun playQueue(queue: List<CoreTrack>, start: CoreTrack) {
        if (queue.isEmpty()) return
        // 统一入口：当前曲接管队列+toggle、别的曲
        // 单 load 带断点 resume。不预记最近播放：
        // 解析失败的曲不该进最近（核心解析成功
        // 时统一记，见 CorePlayer.loadInternal）。
        CorePlayer.playFromLibrary(start, queue)
    }

    // 多栏密度与 PanelMetrics 同源：双列需宽 >=700
    // 且高 >=480 且非手机形态（手机横屏不进平板档），
    // >=1024 三列；工具页双栏同门控
    BoxWithConstraints(Modifier.fillMaxSize()) {
        val tabletCols = maxWidth >= 700.dp &&
            maxHeight >= 480.dp && !LocalPhoneForm.current
        val cols = when {
            tabletCols && maxWidth >= 1024.dp -> 3
            tabletCols -> 2
            else -> 1
        }
        val toolsWide = tabletCols && maxWidth >= 860.dp
        Column(Modifier.fillMaxSize()) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text(
                "曲库与工具",
                color = Win.TextMain,
                fontSize = 20.sp,
                fontWeight = FontWeight.ExtraBold,
                modifier = Modifier.weight(1f),
            )
            Ui2GhostButton("关闭") { onClose() }
        }
        Spacer(Modifier.height(16.dp))
        // 六页签 MochiTabRow 横滑：窄窗（320dp）不挤压截断、
        // 选中自动滚入可视区，宽窗一排全显；外层保 48 触控高
        Box(
            Modifier.fillMaxWidth().heightIn(min = 48.dp),
            contentAlignment = Alignment.CenterStart,
        ) {
            MochiTabRow(
                tabs = persistentListOf(
                    *FeatureTab.entries.map { it.label }
                        .toTypedArray(),
                ),
                selectedIndex = tab.ordinal,
                onSelect = { tabName = FeatureTab.entries[it].name },
                scrollable = true,
            )
        }
        Spacer(Modifier.height(16.dp))
        val motion = ui2MotionEnabled()
        AnimatedContent(
            targetState = tab,
            modifier = Modifier.weight(1f).fillMaxWidth(),
            transitionSpec = {
                if (!motion) {
                    EnterTransition.None togetherWith
                        ExitTransition.None
                } else {
                val dir = if (
                    targetState.ordinal > initialState.ordinal
                ) {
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
            label = "featureTab",
        ) { currentTab ->
            when (currentTab) {
                FeatureTab.PLAYLISTS -> PlaylistsTab(
                    cols = cols,
                    store = store,
                    tracks = tracks,
                    titleOf = ::titleOf,
                    onPlay = ::playQueue,
                )
                FeatureTab.RECOMMEND -> RecommendTab(
                    cols = cols,
                    library = library,
                    tracks = tracks,
                    titleOf = ::titleOf,
                    onPlay = ::playQueue,
                )
                FeatureTab.SMART -> SmartTab(
                    cols = cols,
                    library = library,
                    tracks = tracks,
                    titleOf = ::titleOf,
                    onPlay = ::playQueue,
                )
                FeatureTab.LINK_IMPORT -> LinkImportTab(library = library)
                FeatureTab.BATCH -> BatchTab(
                    cols = cols,
                    tracks = tracks,
                    titleOf = ::titleOf,
                    onExportFile = onExportFile,
                )
                FeatureTab.TOOLS -> ToolsTab(wide = toolsWide)
            }
        }
        }
    }
}

/**
 * 文本输入：MochiTextField 胶囊（48 高与按钮同档、聚焦且
 * 有内容时出清除钮、IME 组合态不打断）。配色绑 Win/Ui2
 * 莫奈语义色，玻璃卡面不透下层。调用点签名不变。
 */
@Composable
private fun FeatureTextField(
    value: String,
    hint: String,
    modifier: Modifier = Modifier,
    enabled: Boolean = true,
    onChange: (String) -> Unit,
) {
    MochiTextField(
        value = value,
        onValueChange = onChange,
        modifier = modifier.heightIn(min = 48.dp),
        placeholder = hint,
        enabled = enabled,
        singleLine = true,
        textStyle = TextStyle(
            color = if (enabled) Win.TextMain else Win.TextDim,
            fontSize = 14.sp,
        ),
        colors = MochiTextFieldDefaults.colors(
            container = Ui2.CardFillSoft,
            content = Win.TextMain,
            placeholder = Win.TextDim,
            cursor = Win.AccentBright,
            icon = Win.TextDim,
            error = Win.Danger,
            errorContainer = Ui2.CardFillSoft,
            supporting = Win.TextDim,
        ),
    )
}

/** 空态：MochiEmptyState 模糊淡入，保留读屏 polite 播报。 */
@Composable
private fun FeatureEmptyState(
    title: String,
    hint: String? = null,
    loading: Boolean = false,
) {
    Column(
        Modifier.fillMaxWidth()
            .background(Ui2.CardFillSoft, Ui2.InnerRadius)
            .padding(vertical = 8.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        MochiEmptyState(
            title = title,
            message = hint,
            modifier = Modifier.semantics {
                liveRegion = LiveRegionMode.Polite
                contentDescription =
                    if (hint.isNullOrBlank()) title else "$title。$hint"
            },
        )
        if (loading) {
            Spacer(Modifier.height(8.dp))
            // 加载中：不定波浪进度（无总量扫过）
            MochiWavyProgressBar(
                progress = null,
                modifier = Modifier.fillMaxWidth(0.6f),
                color = Win.Accent,
                trackColor = Win.TextDim.copy(alpha = 0.45f),
            )
        }
    }
}

/**
 * 曲目行：MochiSurface 整行按压高光（原 clickable 无反馈），
 * 实色软填充保玻璃层级，内边距 16/8、最小高 48 不变。
 * trailing 内的按钮各自消费点击，不触发整行。
 */
@Composable
private fun TrackRow(
    track: CoreTrack,
    title: String,
    trailing: @Composable () -> Unit,
    onClick: () -> Unit,
) {
    MochiSurface(
        modifier = Modifier.fillMaxWidth(),
        shape = Ui2InnerShape,
        color = Ui2.CardFillSoft,
        contentColor = Win.TextMain,
        onClick = onClick,
    ) {
        Row(
            Modifier
                .fillMaxWidth()
                .heightIn(min = 48.dp)
                .padding(horizontal = 16.dp, vertical = 8.dp),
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
                Spacer(Modifier.height(8.dp))
                Text(
                    track.subtitleFor(title),
                    color = Win.TextDim,
                    fontSize = 11.sp,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
            Spacer(Modifier.width(8.dp))
            trailing()
        }
    }
}

/**
 * 等宽多列懒加载网格：旧版 chunked+Column 全量组合，
 * 歌单内曲目/批量回执无上限时打开就卡。改
 * LazyVerticalGrid 只组合可见行；高度按行数估算封顶
 * [maxHeight]（内层滚动），少量条目不留空高。调用方
 * 必须给稳定 key（曲目 id / 下标）。
 */
@Composable
private fun <T> FeatureGrid(
    items: List<T>,
    cols: Int,
    spacing: Dp = 8.dp,
    rowHeight: Dp = 64.dp,
    maxHeight: Dp = 360.dp,
    key: (T) -> Any,
    content: @Composable (T) -> Unit,
) {
    val safeCols = cols.coerceAtLeast(1)
    val rows = (items.size + safeCols - 1) / safeCols
    ScrollFadeLazyVerticalGrid(
        columns = GridCells.Fixed(safeCols),
        modifier = Modifier.fillMaxWidth().height(
            minOf(
                maxHeight,
                (rowHeight + spacing) * rows - spacing,
            ).coerceAtLeast(0.dp),
        ),
        horizontalArrangement = Arrangement.spacedBy(spacing),
        verticalArrangement = Arrangement.spacedBy(spacing),
    ) {
        gridItems(items, key = key) { item -> content(item) }
    }
}

// MARK: 歌单

@Composable
private fun PlaylistsTab(
    cols: Int,
    store: CorePlaylistStore,
    tracks: List<CoreTrack>,
    titleOf: (CoreTrack) -> String,
    onPlay: (List<CoreTrack>, CoreTrack) -> Unit,
) {
    val playlists by store.playlists.collectAsState()
    var newName by rememberSaveable(key = "win-features-new-playlist") {
        mutableStateOf("")
    }
    var expandedId by rememberSaveable(key = "win-features-expanded") {
        mutableStateOf<String?>(null)
    }
    var addingToId by rememberSaveable(key = "win-features-adding") {
        mutableStateOf<String?>(null)
    }
    var renamingId by rememberSaveable(key = "win-features-renaming") {
        mutableStateOf<String?>(null)
    }
    var renameText by rememberSaveable(key = "win-features-rename") {
        mutableStateOf("")
    }
    var status by remember { mutableStateOf<String?>(null) }
    var deleteTarget by remember { mutableStateOf<CorePlaylist?>(null) }
    var coverPlaylist by remember { mutableStateOf<CorePlaylist?>(null) }
    val coverContext = androidx.compose.ui.platform.LocalContext.current
    coverPlaylist?.let { target ->
        Ui2CoverPickerDialog(
            title = target.name,
            scopeKey = CoreCoverStore.playlistKey(target.id),
            onDismiss = { coverPlaylist = null },
            onStatus = { status = it },
        )
    }
    // 删歌单确认：危险红字/点外取消；确认才清封面+删歌单，
    // 库先执行 onClick 再回调 onDismissRequest 关框。
    MochiConfirmationDialog(
        visible = deleteTarget != null,
        onDismissRequest = { deleteTarget = null },
        title = "确认删除歌单？",
        message = "将删除歌单「${deleteTarget?.name ?: ""}」" +
            "（含其自定义封面），歌单里的曲目文件不受影响。",
        actions = persistentListOf(
            MochiDialogAction(
                label = "删除歌单",
                role = MochiDialogActionRole.Destructive,
                onClick = {
                    deleteTarget?.let { target ->
                        CoreCoverStore.clear(
                            coverContext,
                            CoreCoverStore.playlistKey(target.id),
                        )
                        store.delete(target.id)
                        status = "已删除歌单「${target.name}」"
                    }
                },
            ),
            MochiDialogAction(
                label = "取消",
                role = MochiDialogActionRole.Cancel,
            ),
        ),
    )

    val trackIndex = remember(tracks) {
        store.trackIndex(tracks)
    }
    // 懒加载：歌单上限 100 张卡，旧版 verticalScroll
    // 全量组合（每卡还 resolve 一遍曲目）。改 LazyColumn
    // 只组合可见卡；展开卡内的曲目网格同样懒加载封顶。
    ScrollFadeLazyColumn(
        Modifier.fillMaxSize(),
        state = rememberWindowLazyListState("win-features-playlists"),
        verticalArrangement = Arrangement.spacedBy(16.dp),
    ) {
        item {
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
        }
        status?.let { item { Ui2StatusLine(it) } }
        if (playlists.isEmpty()) {
            item {
            FeatureEmptyState(
                "还没有歌单",
                "在上方输入名称新建。",
            )
            }
        }
        val playlistCard: @Composable (CorePlaylist) -> Unit = { playlist ->
            val (resolved, missing) = store.resolve(playlist, trackIndex)
            val expanded = expandedId == playlist.id
            Ui2Card(Modifier.fillMaxWidth()) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    if (Ui2OverrideCover(
                            CoreCoverStore.playlistKey(playlist.id),
                            Modifier.size(48.dp)
                                .clip(Ui2InnerShape),
                        )
                    ) {
                        Spacer(Modifier.width(16.dp))
                    }
                    Column(Modifier.weight(1f)) {
                        Text(
                            playlist.name,
                            color = Win.TextMain,
                            fontSize = 16.sp,
                            fontWeight = FontWeight.Bold,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                        Spacer(Modifier.height(8.dp))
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
                    Spacer(Modifier.width(8.dp))
                    Ui2PrimaryButton(
                        "播放全部",
                        enabled = resolved.isNotEmpty(),
                    ) { onPlay(resolved, resolved.first()) }
                    Spacer(Modifier.width(8.dp))
                    Ui2GhostButton(if (expanded) "收起" else "展开") {
                        expandedId = if (expanded) null else playlist.id
                    }
                }
                Ui2Expand(expanded) {
                    Spacer(Modifier.height(16.dp))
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
                        Ui2GhostButton("更换封面") {
                            coverPlaylist = playlist
                        }
                        // 删歌单先确认（MochiConfirmationDialog
                        // 在下方组合），不再点按即删
                        Ui2GhostButton("删除歌单", danger = true) {
                            deleteTarget = playlist
                        }
                    }
                    Ui2Expand(renamingId == playlist.id) {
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
                    Ui2Expand(addingToId == playlist.id) {
                        Spacer(Modifier.height(8.dp))
                        FeatureGrid(tracks, cols, key = { it.id }) { track ->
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
                            FeatureEmptyState("曲库是空的，先导入 MIDI")
                        }
                    }
                    Spacer(Modifier.height(8.dp))
                    if (resolved.isEmpty()) {
                        FeatureEmptyState("歌单是空的", "点「添加曲目」选曲。")
                    }
                    // 已入单行带 ↑↓移除三钮，最多双列保标题可读
                    FeatureGrid(
                        resolved.withIndex().toList(),
                        minOf(cols, 2),
                        key = { it.value.id },
                    ) { (index, track) ->
                            TrackRow(
                                track, titleOf(track),
                                trailing = {
                                    Row(
                                        horizontalArrangement =
                                            Arrangement.spacedBy(8.dp),
                                    ) {
                                        Ui2GhostButton(
                                            "↑",
                                            enabled = index > 0,
                                            repeatable = true,
                                        ) {
                                            store.moveTrack(
                                                playlist.id, track.id,
                                                resolved.map { it.id }, -1,
                                            )
                                        }
                                        Ui2GhostButton(
                                            "↓",
                                            enabled =
                                                index < resolved.lastIndex,
                                            repeatable = true,
                                        ) {
                                            store.moveTrack(
                                                playlist.id, track.id,
                                                resolved.map { it.id }, 1,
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
        // 未展开时歌单卡多列铺开（按行懒加载）；展开一张
        // 则整宽详情（内含曲目网格）
        if (expandedId == null && cols > 1) {
            lazyItems(
                playlists.chunked(cols),
                key = { it.first().id },
            ) { row ->
                Row(
                    Modifier.fillMaxWidth(),
                    horizontalArrangement =
                        Arrangement.spacedBy(16.dp),
                ) {
                    for (playlist in row) {
                        Box(Modifier.weight(1f)) {
                            playlistCard(playlist)
                        }
                    }
                    repeat(cols - row.size) {
                        Spacer(Modifier.weight(1f))
                    }
                }
            }
        } else {
            lazyItems(playlists, key = { it.id }) { playlist ->
                playlistCard(playlist)
            }
        }
    }
}

// MARK: 智能推荐（本地信号打分，点按整队播放）

/**
 * 一条推荐：曲目 + 分数 + 理由。只读本地信号（与 iOS
 * UI2Recommender 同口径）：收藏作相似度种子（无收藏用
 * 最近播放前 10 作种子）、最近播放时刻（刚听过降权、
 * 久未听加分）、从未播放、14 天内新加入，以及与种子
 * 画像（时长/通道数/音符数中位数）的相似度。安卓
 * CoreLibrary 无播放次数计数，不编造该信号。不联网、
 * 不编造热度。候选默认排除收藏曲（种子不是推荐对象），
 * 全库皆收藏时才把收藏曲本身按久未听排。
 */
private data class FeatureRecommendation(
    val track: CoreTrack,
    val score: Double,
    val reason: String,
)

private const val RECOMMEND_LIMIT = 12

private fun recommendTracks(
    tracks: List<CoreTrack>,
    favorites: Set<String>,
    lastPlayed: Map<String, Double>,
    excludingId: String?,
    nowSeconds: Double,
): List<FeatureRecommendation> {
    if (tracks.isEmpty()) return emptyList()
    val byId = tracks.associateBy { it.id }
    val favoriteTracks = tracks.filter { it.id in favorites }
    val seedIsFavorite = favoriteTracks.isNotEmpty()
    val seed = if (seedIsFavorite) {
        favoriteTracks
    } else {
        lastPlayed.entries.sortedByDescending { it.value }
            .take(10).mapNotNull { byId[it.key] }
    }
    val seedIds = seed.map { it.id }.toSet()
    val baseProfile = recommendProfile(seed)

    var candidates = tracks.filter { it.id !in favorites }
    if (candidates.isEmpty()) candidates = tracks
    if (candidates.size > 1 && excludingId != null) {
        candidates = candidates.filter { it.id != excludingId }
    }
    return candidates.map { track ->
        scoreRecommendation(
            track, seed, seedIds, baseProfile, seedIsFavorite,
            lastPlayed, nowSeconds,
        )
    }.sortedWith(
        compareByDescending<FeatureRecommendation> { it.score }
            // 同分定序防抖：从未播放优先，再按 id
            .thenBy { if (lastPlayed[it.track.id] == null) 0 else 1 }
            .thenBy { it.track.id },
    ).take(RECOMMEND_LIMIT)
}

/** 种子画像：三维中位数，缺失维度为 null 不计权重。 */
private data class RecommendProfile(
    val duration: Double?,
    val channels: Double?,
    val notes: Double?,
)

private fun recommendProfile(seed: List<CoreTrack>): RecommendProfile =
    RecommendProfile(
        duration = medianOf(
            seed.map { it.duration }.filter { it > 0 && it.isFinite() },
        ),
        channels = medianOf(
            seed.map { it.channelCount.toDouble() }.filter { it > 0 },
        ),
        notes = medianOf(
            seed.map { it.noteCount.toDouble() }.filter { it > 0 },
        ),
    )

private fun medianOf(values: List<Double>): Double? {
    if (values.isEmpty()) return null
    val sorted = values.sorted()
    val mid = sorted.size / 2
    return if (sorted.size % 2 == 0) {
        (sorted[mid - 1] + sorted[mid]) / 2
    } else {
        sorted[mid]
    }
}

/**
 * 相似度 0..1：时长/音符数按倍率接近度（min/max），
 * 通道数按差值衰减；缺失维度不计入权重。
 */
private fun recommendSimilarity(
    track: CoreTrack,
    profile: RecommendProfile,
): Double? {
    var weighted = 0.0
    var weights = 0.0
    fun add(weight: Double, closeness: Double) {
        weighted += weight * closeness
        weights += weight
    }
    val targetDuration = profile.duration
    if (targetDuration != null && track.duration > 0 &&
        track.duration.isFinite()
    ) {
        add(
            0.35,
            minOf(track.duration, targetDuration) /
                maxOf(track.duration, targetDuration),
        )
    }
    val targetChannels = profile.channels
    if (targetChannels != null && track.channelCount > 0) {
        val diff = abs(track.channelCount - targetChannels)
        add(0.30, 1 / (1 + diff / 3))
    }
    val targetNotes = profile.notes
    if (targetNotes != null && track.noteCount > 0) {
        val notes = track.noteCount.toDouble()
        add(0.35, minOf(notes, targetNotes) / maxOf(notes, targetNotes))
    }
    return if (weights > 0) weighted / weights else null
}

private fun scoreRecommendation(
    track: CoreTrack,
    seed: List<CoreTrack>,
    seedIds: Set<String>,
    baseProfile: RecommendProfile,
    seedIsFavorite: Boolean,
    lastPlayed: Map<String, Double>,
    nowSeconds: Double,
): FeatureRecommendation {
    // 种子含候选本身（无收藏用最近播放作种子、全库
    // 皆收藏）时剔除自己再算画像，免自相似灌分
    val profile = if (track.id in seedIds) {
        recommendProfile(seed.filter { it.id != track.id })
    } else {
        baseProfile
    }
    val similarity = recommendSimilarity(track, profile)
    // 无种子时相似度取中性值，只让其它信号定序，
    // 理由文案不声称相似
    var score = (similarity ?: 0.35) * 55
    val last = lastPlayed[track.id]
    val days = last?.let { maxOf(0.0, (nowSeconds - it) / 86_400) }
    val isNewArrival = track.addedAtMillis > 0 &&
        nowSeconds * 1000 - track.addedAtMillis <= 14 * 86_400_000L
    if (last == null) {
        score += 18
        if (isNewArrival) score += 6
    } else if (days != null) {
        score += minOf(days, 60.0) / 60 * 18
        when {
            days < 1 -> score -= 25
            days < 3 -> score -= 12
            days < 7 -> score -= 5
        }
    }
    val similar = (similarity ?: 0.0) >= 0.72
    val similarReason = if (seedIsFavorite) {
        "与你的收藏相近"
    } else {
        "与最近听的相近"
    }
    val reason = when {
        last == null && isNewArrival -> "新加入，还没听过"
        last == null && similar -> "还没听过，$similarReason"
        last == null -> "还没听过"
        days != null && similar && days >= 30 ->
            "$similarReason，久未听"
        similar -> similarReason
        days != null && days >= 365 -> "一年多没听了"
        days != null && days >= 60 -> "${(days / 30).toInt()} 个月没听了"
        days != null && days >= 30 -> "久未听，上次是 ${days.toInt()} 天前"
        days != null && days >= 7 -> "有些日子没听了"
        days != null && days >= 1 -> "最近播放过"
        else -> "刚听过不久"
    }
    return FeatureRecommendation(track, score, reason)
}

@Composable
private fun RecommendTab(
    cols: Int,
    library: CoreLibrary,
    tracks: List<CoreTrack>,
    titleOf: (CoreTrack) -> String,
    onPlay: (List<CoreTrack>, CoreTrack) -> Unit,
) {
    val favorites by library.favorites.collectAsState()
    val isLoading by library.isLoading.collectAsState()
    // 快照列表：进页/点刷新/曲库增删时重算。点播写
    // lastPlayed、点收藏改 favorites 都不触发重算，
    // 列表不跳行、收藏可原地撤销（同 iOS 口径）
    // 首帧同步算好不闪空态；之后靠下方 effect/刷新更新
    var items by remember {
        mutableStateOf(
            recommendTracks(
                tracks = tracks,
                favorites = library.favorites.value,
                lastPlayed = library.lastPlayed.value,
                excludingId = CorePlayer.state.value.currentTrack?.id,
                nowSeconds = System.currentTimeMillis() / 1000.0,
            ),
        )
    }
    var hasSignal by remember {
        mutableStateOf(
            library.favorites.value.isNotEmpty() ||
                library.lastPlayed.value.isNotEmpty(),
        )
    }
    fun refresh() {
        val favs = library.favorites.value
        val played = library.lastPlayed.value
        hasSignal = favs.isNotEmpty() || played.isNotEmpty()
        items = recommendTracks(
            tracks = tracks,
            favorites = favs,
            lastPlayed = played,
            excludingId = CorePlayer.state.value.currentTrack?.id,
            nowSeconds = System.currentTimeMillis() / 1000.0,
        )
    }
    // 曲库增删（id 集合变化）才重算；播放/收藏不进 key
    LaunchedEffect(tracks.map { it.id }) { refresh() }

    Column(Modifier.fillMaxSize()) {
        // 窄窗按钮不挤压：FlowRow 排不下自动换行
        FlowRow(
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Ui2PrimaryButton(
                "播放全部", enabled = items.isNotEmpty(),
            ) {
                val queue = items.map { it.track }
                onPlay(queue, queue.first())
            }
            Ui2GhostButton("刷新") { refresh() }
        }
        Spacer(Modifier.height(16.dp))
        when {
            tracks.isEmpty() -> FeatureEmptyState(
                if (isLoading) {
                    "正在读取曲库…"
                } else {
                    "曲库是空的，先导入 MIDI"
                },
                loading = isLoading,
            )
            items.isEmpty() -> FeatureEmptyState(
                "暂时没有可推荐的曲目",
                "曲库里只有正在播放的这一首，播完或导入新曲后再看。",
            )
            else -> {
                if (!hasSignal) {
                    // 无收藏/播放记录时明说依据，不假装懂你
                    Ui2StatusLine(
                        "还没有收藏或播放记录，先按新加入、" +
                            "还没听过推荐；听几首、收藏几首后会更准。",
                    )
                    Spacer(Modifier.height(8.dp))
                }
                ScrollFadeLazyVerticalGrid(
                    state = rememberWindowLazyGridState(
                        "win-features-recommend",
                    ),
                    columns = GridCells.Fixed(cols.coerceAtLeast(1)),
                    modifier = Modifier.weight(1f),
                    horizontalArrangement = Arrangement.spacedBy(16.dp),
                    verticalArrangement = Arrangement.spacedBy(16.dp),
                ) {
                    gridItems(items, key = { it.track.id }) { item ->
                        val track = item.track
                        val title = titleOf(track)
                        val fav = track.id in favorites
                        MochiSurface(
                            modifier = Modifier.fillMaxWidth(),
                            shape = Ui2InnerShape,
                            color = Ui2.CardFillSoft,
                            contentColor = Win.TextMain,
                            onClick = {
                                onPlay(items.map { it.track }, track)
                            },
                        ) {
                        Row(
                            Modifier
                                .fillMaxWidth()
                                .heightIn(min = 48.dp)
                                .padding(horizontal = 16.dp, vertical = 8.dp),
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
                                Spacer(Modifier.height(8.dp))
                                Text(
                                    item.reason,
                                    color = Win.Accent,
                                    fontSize = 12.sp,
                                    fontWeight = FontWeight.SemiBold,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                )
                                Spacer(Modifier.height(8.dp))
                                Text(
                                    track.subtitleFor(title),
                                    color = Win.TextDim,
                                    fontSize = 11.sp,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                )
                            }
                            Spacer(Modifier.width(4.dp))
                            Text(
                                "▶",
                                color = Win.TextDim,
                                fontSize = 12.sp,
                                fontWeight = FontWeight.Bold,
                            )
                            Spacer(Modifier.width(8.dp))
                            Ui2GhostButton(
                                if (fav) "♥ 已收藏" else "♡ 收藏",
                            ) { library.toggleFavorite(track.id) }
                        }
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
    cols: Int,
    library: CoreLibrary,
    tracks: List<CoreTrack>,
    titleOf: (CoreTrack) -> String,
    onPlay: (List<CoreTrack>, CoreTrack) -> Unit,
) {
    val favorites by library.favorites.collectAsState()
    val lastPlayed by library.lastPlayed.collectAsState()
    var kindName by rememberSaveable(key = "win-features-smart") {
        mutableStateOf(CoreSmartList.RECENT.name)
    }
    val kind = CoreSmartList.entries.firstOrNull { it.name == kindName }
        ?: CoreSmartList.RECENT
    val list = remember(kind, tracks, favorites, lastPlayed) {
        CorePlaylistStore.smartTracks(
            kind, tracks, favorites, lastPlayed,
        )
    }
    Column(Modifier.fillMaxSize()) {
        // 五种智能列表 MochiTabRow 横滑（窄窗不挤），
        // 播放全部独立一行不与页签抢宽
        Box(
            Modifier.fillMaxWidth().heightIn(min = 48.dp),
            contentAlignment = Alignment.CenterStart,
        ) {
            MochiTabRow(
                tabs = persistentListOf(
                    *CoreSmartList.entries.map { it.label }
                        .toTypedArray(),
                ),
                selectedIndex = kind.ordinal,
                onSelect = { kindName = CoreSmartList.entries[it].name },
                scrollable = true,
            )
        }
        Spacer(Modifier.height(8.dp))
        FlowRow(
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Ui2PrimaryButton(
                "播放全部", enabled = list.isNotEmpty(),
            ) { onPlay(list, list.first()) }
        }
        Spacer(Modifier.height(16.dp))
        if (list.isEmpty()) {
            Ui2StatusLine(
                when (kind) {
                    CoreSmartList.RECENT -> "播一首就会出现在这里。"
                    CoreSmartList.FAVORITES -> "还没有收藏曲目。"
                    CoreSmartList.NEVER_PLAYED -> "曲库里的曲都播过了。"
                    else -> "曲库是空的，先导入 MIDI"
                },
            )
        }
        // 懒加载：大曲库只组合可见行，旧版 verticalScroll+
        // chunked 全量组合，几百首打开智能列表就卡/吃内存
        ScrollFadeLazyVerticalGrid(
            state = rememberWindowLazyGridState("win-features-smart-grid"),
            columns = GridCells.Fixed(cols.coerceAtLeast(1)),
            modifier = Modifier.weight(1f),
            horizontalArrangement = Arrangement.spacedBy(16.dp),
            verticalArrangement = Arrangement.spacedBy(16.dp),
        ) {
            gridItems(list, key = { it.id }) { track ->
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

// MARK: 链接导入（粘贴 MIDI 直链下载导入）
//
// 只下载用户粘贴的直链，不内置目录、不预置曲目（同 iOS
// iOS 链接导入口径）。校验链：只收 https + 主机名、
// 手动跟随重定向并逐跳复验 scheme、HTTP 状态、流式落
// 临时文件限读 64MB（超限中止删半成品，不整包进内存）、
// MThd 文件头；入库走 CoreLibrary.importBytesWithResult，
// 以其真回执（duplicate 标记）报成功/已存在，绝不假成功。
// 文件名只取 URL 路径最后一段并 sanitize（剥路径分隔符
// 防穿越），不信响应头建议名。

private enum class OnlinePhase { IDLE, DOWNLOADING, IMPORTING }

/** 下载/校验失败的人话原因，直接展示。 */
private class OnlineDownloadFailure(message: String) : Exception(message)

/**
 * 当前连接句柄：取消时 disconnect 真中断阻塞中的
 * connect/read（只 cancel 协程打不断阻塞 IO）。
 */
private class OnlineConnectionHolder {
    @Volatile var connection: HttpURLConnection? = null
    @Volatile var cancelled: Boolean = false
}

@Composable
private fun LinkImportTab(library: CoreLibrary) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var urlText by rememberSaveable(key = "win-features-link-url") {
        mutableStateOf("")
    }
    var phase by remember { mutableStateOf(OnlinePhase.IDLE) }
    var downloadedBytes by remember { mutableLongStateOf(0L) }
    var totalBytes by remember { mutableLongStateOf(-1L) }
    var status by remember { mutableStateOf<String?>(null) }
    var statusIsError by remember { mutableStateOf(false) }
    var job by remember { mutableStateOf<Job?>(null) }
    val holder = remember { OnlineConnectionHolder() }

    // 切页签/关对话框取消下载：断连接打断阻塞读，
    // 不留后台任务完成后往已销毁视图塞状态
    DisposableEffect(Unit) {
        onDispose {
            holder.cancelled = true
            holder.connection?.disconnect()
            job?.cancel()
        }
    }

    fun fail(message: String) {
        status = message
        statusIsError = true
    }

    fun start() {
        if (phase != OnlinePhase.IDLE) return
        val text = urlText.trim()
        if (text.isEmpty()) {
            fail("先粘贴 MIDI 直链。")
            return
        }
        val url = try {
            parseOnlineUrl(text)
        } catch (e: OnlineDownloadFailure) {
            fail(e.message ?: "链接格式不对，确认复制完整。")
            return
        }
        phase = OnlinePhase.DOWNLOADING
        downloadedBytes = 0L
        totalBytes = -1L
        status = "正在下载…"
        statusIsError = false
        holder.cancelled = false
        job = scope.launch {
            try {
                // NonCancellable：导入段是同步落盘，协程取消
                // 打不断它，若此时报「已取消未导入」而曲子
                // 其实已入库就是假回执。下载段的取消靠
                // holder.cancelled + disconnect 真中断，
                // 导入开始后只以 importBytesWithResult
                // 的真回执为准。
                val receipt = withContext(
                    NonCancellable + Dispatchers.IO,
                ) {
                    downloadAndImportOnline(
                        cacheDir = context.cacheDir,
                        library = library,
                        url = url,
                        holder = holder,
                        onProgress = { done, total ->
                            if (!holder.cancelled) {
                                downloadedBytes = done
                                totalBytes = total
                            }
                        },
                        onImporting = {
                            phase = OnlinePhase.IMPORTING
                            status = "下载完成，正在导入…"
                            statusIsError = false
                        },
                    )
                }
                status = receipt
                statusIsError = false
            } catch (e: CancellationException) {
                status = "已取消下载，未导入。"
                statusIsError = false
                throw e
            } catch (e: OnlineDownloadFailure) {
                fail(e.message ?: "下载失败，请重试。")
            } catch (e: CoreMidiParseException) {
                // 入库解析校验的人话原因原样展示
                fail(e.message ?: "导入失败，文件可能已损坏。")
            } catch (e: Exception) {
                fail(humanOnlineError(e))
            } finally {
                phase = OnlinePhase.IDLE
                holder.connection = null
            }
        }
    }

    fun cancel() {
        if (phase != OnlinePhase.DOWNLOADING) return
        holder.cancelled = true
        // 先断连接打断阻塞读，再取消协程
        holder.connection?.disconnect()
        job?.cancel()
    }

    Column(
        Modifier.fillMaxSize().scrollEdgeFadeVertical(
            rememberWindowScrollState("win-features-link"),
        ),
        verticalArrangement = Arrangement.spacedBy(16.dp),
    ) {
        Ui2Card(Modifier.fillMaxWidth()) {
            Text(
                "粘贴 MIDI 直链",
                color = Win.TextMain,
                fontSize = 16.sp,
                fontWeight = FontWeight.Bold,
            )
            Spacer(Modifier.height(8.dp))
            Text(
                "下载后存入曲库，单文件上限 64MB。" +
                    "要 .mid 文件直链，网页链接不行。",
                color = Win.TextDim,
                fontSize = 12.sp,
            )
            Spacer(Modifier.height(16.dp))
            // 输入与按钮上下排：320dp 窄窗按钮不挤压输入框，
            // 横屏/宽窗同样整宽可读
            FeatureTextField(
                urlText,
                "https://…/song.mid",
                Modifier.fillMaxWidth(),
                enabled = phase == OnlinePhase.IDLE,
            ) { urlText = it }
            Spacer(Modifier.height(8.dp))
            FlowRow(
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                when (phase) {
                    OnlinePhase.DOWNLOADING -> Ui2GhostButton(
                        "取消下载", danger = true,
                    ) { cancel() }
                    OnlinePhase.IMPORTING -> Ui2PrimaryButton(
                        "导入中…", enabled = false,
                    ) {}
                    OnlinePhase.IDLE -> Ui2PrimaryButton("下载导入") {
                        start()
                    }
                }
            }
            if (phase == OnlinePhase.DOWNLOADING) {
                Spacer(Modifier.height(16.dp))
                val total = totalBytes
                // Mochi 波浪进度：有总量定值推进、无总量扫过，
                // 完成/减弱动态时波幅平滑收拢
                MochiWavyProgressBar(
                    progress = if (total > 0) {
                        (downloadedBytes.toFloat() / total)
                            .coerceIn(0f, 1f)
                    } else {
                        null
                    },
                    modifier = Modifier.fillMaxWidth(),
                    color = Win.Accent,
                    trackColor = Win.TextDim.copy(alpha = 0.45f),
                )
                Spacer(Modifier.height(8.dp))
                Text(
                    onlineProgressText(downloadedBytes, totalBytes),
                    color = Win.TextDim,
                    fontSize = 12.sp,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
        }
        status?.let { Ui2StatusLine(it, isError = statusIsError) }
        Text(
            "只下载你粘贴的直链，不内置曲目目录。下载中超过 " +
                "64MB 会自动停止并删除半成品；内容不是 MIDI" +
                "（没有 MThd 文件头）不会入库；与曲库已有曲目" +
                "内容相同则不重复导入。",
            color = Win.TextDim,
            fontSize = 12.sp,
        )
    }
}

private fun onlineProgressText(done: Long, total: Long): String {
    val doneMb = String.format(
        java.util.Locale.US, "%.1f", done / 1_048_576.0,
    )
    if (total <= 0) return "已下载 $doneMb MB"
    val totalMb = String.format(
        java.util.Locale.US, "%.1f", total / 1_048_576.0,
    )
    val pct = (done * 100 / total).coerceIn(0, 100)
    return "已下载 $doneMb MB / $totalMb MB（$pct%）"
}

/**
 * 解析并校验直链：只收 https 且带主机名（与界面文案一致，
 * http 明文在入口即拒，不等系统 cleartext 拦截报错；
 * 重定向逐跳复用本函数，跳到 http 同样拒绝）。
 * 中文/空格路径先百分号编码（已编码的 % 不双重编码）。
 */
private fun parseOnlineUrl(text: String): URL {
    val encoded = buildString(text.length) {
        for (ch in text) {
            if (ch.code > 127 || ch == ' ' || ch in "\"<>^`{|}\\") {
                for (byte in ch.toString().toByteArray(Charsets.UTF_8)) {
                    append('%')
                    append(
                        String.format(
                            java.util.Locale.US, "%02X",
                            byte.toInt() and 0xFF,
                        ),
                    )
                }
            } else {
                append(ch)
            }
        }
    }
    val url = try {
        URL(encoded)
    } catch (_: Exception) {
        throw OnlineDownloadFailure("链接格式不对，确认复制完整。")
    }
    val scheme = url.protocol.lowercase()
    if (scheme != "https") {
        throw OnlineDownloadFailure(
            "链接要以 https:// 开头，只收 https 直链。",
        )
    }
    if (url.host.isNullOrEmpty()) {
        throw OnlineDownloadFailure("链接不完整，确认复制完整。")
    }
    return url
}

/**
 * 下载到临时文件 → MThd 校验 → importBytesWithResult
 * 入库，返回真回执文案。临时目录整包清掉（成功/失败/
 * 取消都不留半成品）。阻塞调用，须 IO 线程。
 */
private fun downloadAndImportOnline(
    cacheDir: File,
    library: CoreLibrary,
    url: URL,
    holder: OnlineConnectionHolder,
    onProgress: (Long, Long) -> Unit,
    onImporting: () -> Unit,
): String {
    val parent = File(cacheDir, "online-import").apply { mkdirs() }
    val dir = File(parent, "dl-${System.nanoTime()}")
    if (!dir.mkdirs() && !dir.isDirectory) {
        throw OnlineDownloadFailure("下载文件保存失败，请重试。")
    }
    try {
        val fileName = onlineFileName(url)
        val dest = File(dir, fileName)
        // 防穿越第二层：落盘目标必须仍在临时目录内
        if (dest.canonicalFile.parentFile != dir.canonicalFile) {
            throw OnlineDownloadFailure("链接文件名不合法，换一条直链试试。")
        }
        downloadOnlineToFile(url, dest, holder, onProgress)
        if (!hasMidiHeader(dest)) {
            throw OnlineDownloadFailure(
                "下载到的不是 MIDI 文件，确认是 .mid 直链而不是网页。",
            )
        }
        if (holder.cancelled) {
            throw CancellationException("已取消下载")
        }
        onImporting()
        // 下载段已限读 64MB，读入字节与其它导入路径同口径
        val result = library.importBytesWithResult(
            dest.readBytes(), fileName,
        )
        val title = library.displayTitles.value[result.track.id]
            ?: result.track.title
        return if (result.duplicate) {
            "已在曲库中，未重复导入：$title"
        } else {
            "已导入曲库：$title"
        }
    } finally {
        dir.listFiles()?.forEach { it.delete() }
        dir.delete()
    }
}

/**
 * 流式下载落盘：手动跟随至多 5 跳重定向（逐跳复验
 * http/https + 主机名，防跳到 file:// 等协议），
 * 逐块计数限读 64MB，超限立即中止（半成品由调用方
 * finally 删除）。gzip 响应流式解压同样按解压后
 * 字节计数限读，不整包进内存。
 */
private fun downloadOnlineToFile(
    startUrl: URL,
    dest: File,
    holder: OnlineConnectionHolder,
    onProgress: (Long, Long) -> Unit,
) {
    var current = startUrl
    var redirects = 0
    while (true) {
        val connection = try {
            current.openConnection() as HttpURLConnection
        } catch (_: ClassCastException) {
            throw OnlineDownloadFailure(
                "链接要以 https:// 开头，只收 https 直链。",
            )
        }
        holder.connection = connection
        try {
            connection.instanceFollowRedirects = false
            connection.connectTimeout = 15_000
            connection.readTimeout = 30_000
            connection.requestMethod = "GET"
            connection.setRequestProperty(
                "User-Agent", "MC-Music-Workshop Android",
            )
            connection.setRequestProperty(
                "Accept",
                "audio/midi, audio/x-midi, " +
                    "application/octet-stream, */*",
            )
            connection.setRequestProperty("Accept-Encoding", "identity")
            val code = connection.responseCode
            if (code in intArrayOf(301, 302, 303, 307, 308)) {
                val location = connection.getHeaderField("Location")
                    ?: throw OnlineDownloadFailure(
                        "服务器跳转但没给新地址，下载失败。",
                    )
                if (++redirects > 5) {
                    throw OnlineDownloadFailure(
                        "链接跳转次数太多，确认直链无误。",
                    )
                }
                // 相对跳转按当前 URL 解析，逐跳复验协议/主机
                val resolved = try {
                    URL(current, location)
                } catch (_: Exception) {
                    throw OnlineDownloadFailure(
                        "服务器跳转地址不合法，下载失败。",
                    )
                }
                current = parseOnlineUrl(resolved.toString())
                continue
            }
            if (code !in 200..299) {
                throw OnlineDownloadFailure(onlineHttpMessage(code))
            }
            val gzipped = connection.contentEncoding
                ?.contains("gzip", ignoreCase = true) == true
            // gzip 时 contentLength 是压缩长，进度按未知总长走
            val total = if (gzipped) -1L else connection.contentLengthLong
            if (total > CoreMidi.MAX_INPUT_BYTES) {
                throw OnlineDownloadFailure(
                    "文件超过 64MB 上限，已停止下载。",
                )
            }
            onProgress(0L, total)
            var written = 0L
            var lastReported = 0L
            val rawInput = connection.inputStream
            val input = if (gzipped) {
                GZIPInputStream(rawInput)
            } else {
                rawInput
            }
            input.use { stream ->
                dest.outputStream().buffered().use { output ->
                    val buffer = ByteArray(64 * 1024)
                    while (true) {
                        if (holder.cancelled) {
                            throw CancellationException("已取消下载")
                        }
                        val read = stream.read(buffer)
                        if (read < 0) break
                        written += read
                        if (written > CoreMidi.MAX_INPUT_BYTES) {
                            throw OnlineDownloadFailure(
                                "文件超过 64MB 上限，已停止下载。",
                            )
                        }
                        output.write(buffer, 0, read)
                        if (written - lastReported >= 256 * 1024 ||
                            written == total
                        ) {
                            lastReported = written
                            onProgress(written, total)
                        }
                    }
                    output.flush()
                }
            }
            if (written == 0L) {
                throw OnlineDownloadFailure(
                    "下载到的文件是空的，确认直链有效。",
                )
            }
            onProgress(written, total)
            return
        } catch (e: Exception) {
            // 取消触发的 disconnect 会让阻塞读抛 IOException，
            // 统一转成取消，不误报网络错误
            if (holder.cancelled && e !is CancellationException) {
                throw CancellationException("已取消下载")
            }
            throw e
        } finally {
            runCatching { connection.disconnect() }
            if (holder.connection === connection) {
                holder.connection = null
            }
        }
    }
}

/** MThd 文件头 + 最小头长 14 字节（与入库校验同口径）。 */
private fun hasMidiHeader(file: File): Boolean {
    if (!file.isFile || file.length() < 14) return false
    val head = ByteArray(14)
    var read = 0
    file.inputStream().use { stream ->
        while (read < head.size) {
            val n = stream.read(head, read, head.size - read)
            if (n < 0) break
            read += n
        }
    }
    return read >= 14 &&
        head[0] == 'M'.code.toByte() &&
        head[1] == 'T'.code.toByte() &&
        head[2] == 'h'.code.toByte() &&
        head[3] == 'd'.code.toByte()
}

/**
 * 入库文件名：只取 URL 路径最后一段，百分号解码后
 * 剥路径分隔符/控制字符/非法字符（%2F、%5C 解码后
 * 同样被剥，防目录穿越），扩展名归一 .mid/.midi，
 * 主名限长 100 字，空名回退「下载曲目」。
 */
private fun onlineFileName(url: URL): String {
    val segment = url.path?.substringAfterLast('/') ?: ""
    val decoded = percentDecode(segment)
    val cleaned = buildString(decoded.length) {
        for (ch in decoded) {
            append(
                if (ch in "/\\<>:\"|?*" || ch.code < 0x20 ||
                    ch.code == 0x7F
                ) {
                    '_'
                } else {
                    ch
                },
            )
        }
    }.trim().trimStart('.', ' ')
    val dot = cleaned.lastIndexOf('.')
    val ext = if (dot > 0) {
        cleaned.substring(dot + 1).lowercase()
    } else {
        ""
    }
    val stemRaw = if (dot > 0) cleaned.substring(0, dot) else cleaned
    val stem = stemRaw.trim().trim('.', ' ')
        .take(100).trimEnd('.', ' ')
        .ifBlank { "下载曲目" }
    return "$stem.${if (ext == "midi") "midi" else "mid"}"
}

/** 路径段百分号解码（+ 不转空格，与 query 语义区分）。 */
private fun percentDecode(text: String): String {
    if ('%' !in text) return text
    val bytes = ByteArrayOutputStream(text.length)
    var i = 0
    while (i < text.length) {
        val ch = text[i]
        if (ch == '%' && i + 2 < text.length) {
            val hex = text.substring(i + 1, i + 3).toIntOrNull(16)
            if (hex != null) {
                bytes.write(hex)
                i += 3
                continue
            }
        }
        bytes.write(ch.toString().toByteArray(Charsets.UTF_8))
        i++
    }
    return String(bytes.toByteArray(), Charsets.UTF_8)
}

private fun onlineHttpMessage(code: Int): String = when (code) {
    403 -> "服务器拒绝下载（403），可能需要登录或链接已过期。"
    404 -> "链接不存在（404），确认直链无误。"
    else -> "服务器返回错误（$code），下载失败。"
}

/** 网络异常人话化，不把英文堆栈甩给用户。 */
private fun humanOnlineError(e: Exception): String = when (e) {
    is UnknownHostException ->
        "连不上这个地址，确认链接无误或检查网络。"
    is SocketTimeoutException ->
        "下载超时，检查网络后重试。"
    is SSLException ->
        "安全连接失败，服务器证书可能有问题。"
    is ConnectException ->
        "连不上服务器，确认链接无误或检查网络。"
    is IOException -> {
        val message = e.message ?: ""
        if (message.contains("Cleartext", ignoreCase = true)) {
            "该链接是 http 明文，系统不允许下载，请换 https 直链。"
        } else if (message.isBlank()) {
            "下载失败，检查网络后重试。"
        } else {
            "下载失败：$message，检查网络后重试。"
        }
    }
    else -> "下载失败：${e.message ?: "未知错误"}"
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
    cols: Int,
    tracks: List<CoreTrack>,
    titleOf: (CoreTrack) -> String,
    onExportFile: (File, String) -> Unit,
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var selectedList by rememberSaveable(
        key = "win-features-batch-selected",
    ) { mutableStateOf<List<String>>(emptyList()) }
    val selected: Set<String> = selectedList.toSet()
    var kind by remember { mutableStateOf(BatchKind.STRUCTURE) }
    var exporting by remember { mutableStateOf(false) }
    var progressText by remember { mutableStateOf<String?>(null) }
    var receipts by remember { mutableStateOf<List<BatchReceipt>>(emptyList()) }
    var showMismatchDialog by remember { mutableStateOf(false) }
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
    // 存档加密跟随工坊选择器（同一 prefs 键）：旧版批量
    // 平坦/mcworld 恒明文，用户在工坊选了加密批量却悄悄
    // 出明文。结构包无 db 不受影响，文案明说。批量是
    // 新建世界、没有原存档可跟随，不走注入的
    // saveEncryptionAutoFollow；未在工坊显式点选时默认
    // 明文，显式选了加密才出加密（显式标记与工坊同键，
    // 旧版存加密按显式算、存明文按未显式算）。
    val saveEncryption = remember {
        val name = context.applicationContext
            .getSharedPreferences(
                "midi_player", android.content.Context.MODE_PRIVATE,
            )
            .getString("workshop_save_encryption", null)
        SaveEncryption.entries.firstOrNull { it.name == name }
            ?: SaveEncryption.DECRYPTED
    }
    val saveEncryptionExplicit = remember {
        val prefs = context.applicationContext
            .getSharedPreferences(
                "midi_player", android.content.Context.MODE_PRIVATE,
            )
        if (prefs.contains("workshop_save_encryption_explicit")) {
            prefs.getBoolean(
                "workshop_save_encryption_explicit", false,
            )
        } else {
            saveEncryption == SaveEncryption.ENCRYPTED
        }
    }
    val encryptionLabel = when {
        !saveEncryptionExplicit -> "存档明文（默认，未显式选择）"
        saveEncryption == SaveEncryption.ENCRYPTED -> "存档加密"
        else -> "存档明文"
    }
    val mismatch = style != CommandStyle.FOLLOW && (
        (kind == BatchKind.MCWORLD &&
            syntax == CommandSyntax.NETEASE) ||
            (kind != BatchKind.MCWORLD &&
                syntax == CommandSyntax.INTERNATIONAL)
        )

    // 选择集与曲库取交集：删曲/改名后 selected 里的旧 id
    // 不再虚报已选数、导出按钮不指向不存在的曲。任何选择
    // 变化都重置语法警告确认——确认只对当时那批选择有效，
    // 换了选择必须重新警告再确认。
    val trackIds = remember(tracks) { tracks.map { it.id }.toSet() }
    val effectiveSelected = selected intersect trackIds
    fun updateSelected(next: Set<String>) {
        val pruned = next intersect trackIds
        if (pruned != selected) {
            selectedList = pruned.toList()
            showMismatchDialog = false
        }
    }
    LaunchedEffect(trackIds) {
        if (selected != effectiveSelected) {
            selectedList = effectiveSelected.toList()
            showMismatchDialog = false
        }
    }

    fun startExport(force: Boolean = false) {
        // 导出当刻重读工坊语法/加密：批量页已组合时在工坊
        // 窗改了选择，remember 的旧值不许悄悄沿用
        val freshStyle = CommandStyle.entries.firstOrNull {
            it.name == WorkshopPrefs.styleName(context)
        } ?: CommandStyle.NETEASE
        val freshSyntax = when (freshStyle) {
            CommandStyle.FOLLOW ->
                freshStyle.resolve(kind == BatchKind.MCWORLD)
            CommandStyle.NETEASE -> CommandSyntax.NETEASE
            CommandStyle.INTERNATIONAL -> CommandSyntax.INTERNATIONAL
        }
        val freshPrefs = context.applicationContext
            .getSharedPreferences(
                "midi_player",
                android.content.Context.MODE_PRIVATE,
            )
        val freshExplicit = if (
            freshPrefs.contains("workshop_save_encryption_explicit")
        ) {
            freshPrefs.getBoolean(
                "workshop_save_encryption_explicit", false,
            )
        } else {
            freshPrefs.getString(
                "workshop_save_encryption", null,
            ) == SaveEncryption.ENCRYPTED.name
        }
        // 未显式选择：批量新建世界默认明文，不拿残留值出加密
        val freshEncryption = if (!freshExplicit) {
            SaveEncryption.DECRYPTED
        } else {
            SaveEncryption.entries.firstOrNull {
                it.name == freshPrefs.getString(
                    "workshop_save_encryption", null,
                )
            } ?: SaveEncryption.DECRYPTED
        }
        val chosen = tracks.filter { it.id in effectiveSelected }
        if (chosen.isEmpty() || exporting) return
        if (mismatch && !force) {
            // 语法不一致确认走 MochiConfirmationDialog
            // （原两步「再点一次」退役），确认才 force 导出
            showMismatchDialog = true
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
                        syntax = freshSyntax,
                        saveEncryption = freshEncryption,
                        titleOf = titleOf,
                        // 直接写状态：旧版逐条 launch 排队，取消后
                        // 积压的进度还会覆盖「已取消」
                        onProgress = { text -> progressText = text },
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
                progressText = "批量导出已取消，未打包文件已删除。"
                throw e
            } catch (e: Exception) {
                progressText = "批量导出失败：${e.message ?: "未知错误"}"
            } finally {
                exporting = false
                showMismatchDialog = false
            }
        }
    }

    Column(Modifier.fillMaxSize()) {
        // 三种导出格式 MochiTabRow 横滑：长标签窄窗不截断，
        // 换格式仍重置语法警告确认（原 chip 语义不变）
        Box(
            Modifier.fillMaxWidth().heightIn(min = 48.dp),
            contentAlignment = Alignment.CenterStart,
        ) {
            MochiTabRow(
                tabs = persistentListOf(
                    *BatchKind.entries.map { it.label }
                        .toTypedArray(),
                ),
                selectedIndex = kind.ordinal,
                onSelect = {
                    kind = BatchKind.entries[it]
                    showMismatchDialog = false
                },
                scrollable = true,
            )
        }
        Spacer(Modifier.height(8.dp))
        Text(
            "$syntaxLabel · $encryptionLabel · 已选 ${effectiveSelected.size} 首",
            color = Win.TextDim,
            fontSize = 12.sp,
        )
        Spacer(Modifier.height(8.dp))
        FlowRow(
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Ui2GhostButton("全选", enabled = !exporting) {
                updateSelected(trackIds)
            }
            Ui2GhostButton("清空", enabled = !exporting) {
                updateSelected(emptySet())
            }
            if (exporting) {
                Ui2GhostButton("取消导出", danger = true) { job?.cancel() }
            } else {
                Ui2PrimaryButton(
                    "批量导出 ${effectiveSelected.size} 首",
                    enabled = effectiveSelected.isNotEmpty(),
                ) { startExport() }
            }
        }
        progressText?.let {
            Spacer(Modifier.height(8.dp))
            Ui2StatusLine(it)
        }
        if (receipts.isNotEmpty()) {
            Spacer(Modifier.height(8.dp))
            FeatureGrid(
                receipts.withIndex().toList(),
                if (cols > 1) 2 else 1,
                spacing = 4.dp,
                rowHeight = 20.dp,
                maxHeight = 160.dp,
                key = { it.index },
            ) { (_, receipt) ->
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
        Spacer(Modifier.height(16.dp))
        if (tracks.isEmpty()) {
            FeatureEmptyState("曲库是空的，先导入 MIDI")
        }
        ScrollFadeLazyVerticalGrid(
            state = rememberWindowLazyGridState("win-features-batch"),
            columns = GridCells.Fixed(cols.coerceAtLeast(1)),
            modifier = Modifier.weight(1f),
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            gridItems(tracks, key = { it.id }) { track ->
                val checked = track.id in effectiveSelected
                TrackRow(
                    track, titleOf(track),
                    trailing = {
                        // Mochi 勾选圈只显示、整行点击切换
                        // （onCheckedChange=null 不抢行手势）
                        Row(
                            horizontalArrangement =
                                Arrangement.spacedBy(8.dp),
                            verticalAlignment =
                                Alignment.CenterVertically,
                        ) {
                            MochiCheckbox(
                                checked = checked,
                                onCheckedChange = null,
                                enabled = !exporting,
                                colors = MochiCheckboxDefaults.colors(
                                    checked = Win.Accent,
                                    ring = Win.TextDim,
                                ),
                            )
                            Text(
                                if (checked) "已选" else "选择",
                                color = if (checked) {
                                    Win.AccentBright
                                } else {
                                    Win.TextDim
                                },
                                fontSize = 13.sp,
                                fontWeight = FontWeight.Bold,
                            )
                        }
                    },
                ) {
                    if (!exporting) {
                        updateSelected(
                            if (checked) {
                                effectiveSelected - track.id
                            } else {
                                effectiveSelected + track.id
                            },
                        )
                    }
                }
            }
        }
    }
    // 批量导出语法警告确认：确认按所选语法继续，取消不导出；
    // 选择/格式变化时 showMismatchDialog 已重置（见上）。
    MochiConfirmationDialog(
        visible = showMismatchDialog,
        onDismissRequest = { showMismatchDialog = false },
        title = "语法不一致，继续导出？",
        message = "你选的是${syntaxLabel}，与该格式通常用的" +
            "语法不一致，进游戏可能无声。确认按${syntaxLabel}继续？",
        actions = persistentListOf(
            MochiDialogAction(
                label = "按${syntaxLabel}导出",
                role = MochiDialogActionRole.Destructive,
                onClick = { startExport(force = true) },
            ),
            MochiDialogAction(
                label = "取消",
                role = MochiDialogActionRole.Cancel,
            ),
        ),
    )
}

/**
 * 批量导出真引擎：逐首 core2 解析（与工坊 parseWorkshopSong
 * 同口径，能播的 format 2/截断挽救文件批量不再误报损坏；
 * 部分解析 warning 进回执明示）+ MusicExporter 生成，
 * 字节校验后写入 zip；单首失败记回执继续下一首。
 * 返回 zip 文件（全失败为 null）+ 逐首回执。
 */
private suspend fun runBatchExport(
    context: android.content.Context,
    chosen: List<CoreTrack>,
    kind: BatchKind,
    syntax: CommandSyntax,
    saveEncryption: SaveEncryption,
    titleOf: (CoreTrack) -> String,
    onProgress: (String) -> Unit,
): Pair<File?, List<BatchReceipt>> {
    val receipts = mutableListOf<BatchReceipt>()
    val usedNames = mutableSetOf<String>()
    val expectedEntries = mutableListOf<Pair<String, Int>>()
    val cacheDir = File(context.cacheDir, "exports").apply { mkdirs() }
    val stamp = System.currentTimeMillis()
    var zipFile = File(cacheDir, "批量导出-$stamp.zip")
    var collision = 2
    while (zipFile.exists()) {
        zipFile = File(cacheDir, "批量导出-$stamp-${collision++}.zip")
    }
    // 先写同目录临时件，整包回读校验通过才原子发布；
    // 取消/失败只删临时件，不留半成品 zip 冒充成功
    val tempZip = File.createTempFile(".batch-", ".tmp", cacheDir)
    var written = 0
    // level.dat 模板整批只读+解码一次（旧版逐首重读
    // assets 并 Base64 解码，平坦/mcworld 批量纯浪费）
    val levelDatBytes: ByteArray? =
        if (kind == BatchKind.STRUCTURE) {
            null
        } else {
            val b64 = context.assets.open("level.dat.b64")
                .use { it.readBytes() }
                .toString(Charsets.UTF_8)
            Base64.decode(b64, Base64.DEFAULT)
        }
    try {
        ZipOutputStream(tempZip.outputStream().buffered()).use { zip ->
            chosen.forEachIndexed { index, track ->
                if (!currentCoroutineContext().isActive) {
                    throw CancellationException("批量导出已取消")
                }
                val title = titleOf(track)
                onProgress("正在导出 ${index + 1}/${chosen.size}：$title")
                try {
                    require(
                        track.file.isFile &&
                            track.file.length() in
                            1..CoreMidi.MAX_INPUT_BYTES.toLong(),
                    ) { "MIDI 文件不存在或超过大小上限" }
                    val parsed = parseWorkshopSong(
                        track.file.readBytes(), track.file.name,
                    )
                    val song = parsed.song
                    if (!currentCoroutineContext().isActive) {
                        throw CancellationException("批量导出已取消")
                    }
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
                        saveEncryption = saveEncryption,
                    )
                    // 螺旋长曲结构体积平方膨胀（约 44k 块起超限），
                    // 批量无布局选择器：estimate 超限标记触发
                    // 自动切紧凑满铺，别整首必失败（不再靠抛错
                    // 文案匹配「结构体积」）
                    var layoutKind = LayoutKind.SPIRAL
                    var rough = MusicExporter.estimate(song, baseOptions)
                    if (rough.overLimit && rough.blocks <= 150_000) {
                        layoutKind = LayoutKind.DENSE
                        // 布局不影响去重计数，只重算尺寸公式
                        rough = MusicExporter.estimateFromCounts(
                            rough.events, rough.baseEvents,
                            baseOptions.copy(layout = layoutKind),
                        )
                    }
                    require(!rough.overLimit) {
                        "导出超限：${rough.overLimitReason}"
                    }
                    require(rough.events > 0) { "没有可导出的命令" }
                    val side = MusicExporter.autoSide(
                        rough.blocks, layoutKind,
                    )
                    val options = baseOptions.copy(
                        side = side, layout = layoutKind,
                    )
                    // 逐首进度+取消透传进引擎（旧版传空回调，
                    // 长曲导出中取消要等整首做完、进度也不动）
                    val job = currentCoroutineContext()[Job]
                    val checkCancelled: () -> Unit = {
                        if (job?.isCancelled == true) {
                            throw CancellationException("批量导出已取消")
                        }
                    }
                    var lastPct = -1
                    val songProgress: (Float, String) -> Unit =
                        { fraction, stage ->
                            val pct = (fraction * 100).toInt()
                            if (pct != lastPct) {
                                lastPct = pct
                                onProgress(
                                    "正在导出 ${index + 1}/${chosen.size}" +
                                        "：$title · $stage $pct%",
                                )
                            }
                        }
                    val bytes = when (kind) {
                        BatchKind.STRUCTURE ->
                            MusicExporter.buildStructure(
                                song, options, songProgress, checkCancelled,
                            )
                        BatchKind.FLAT_ZIP ->
                            MusicExporter.buildFlatWorldZip(
                                song, options, levelDatBytes!!,
                                songProgress, checkCancelled,
                            )
                        BatchKind.MCWORLD ->
                            MusicExporter.buildMcWorld(
                                song, options, levelDatBytes!!,
                                songProgress, checkCancelled,
                            )
                    }
                    checkCancelled()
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
                    val rawEntryName = when (kind) {
                        BatchKind.STRUCTURE -> "$base-$tag.mcstructure"
                        BatchKind.FLAT_ZIP -> "$base-$tag-平坦地图.zip"
                        BatchKind.MCWORLD -> "$base-$tag.mcworld"
                    }
                    val dot = rawEntryName.lastIndexOf('.')
                    val stem = rawEntryName.substring(0, dot)
                    val ext = rawEntryName.substring(dot)
                    var entryName = rawEntryName
                    var suffix = 2
                    // 大小写不敏感去重；后缀拼原 stem，
                    // 不叠成 -2-3（旧版逐次 replace 已改名）
                    while (!usedNames.add(entryName.lowercase())) {
                        entryName = "$stem-${suffix++}$ext"
                    }
                    val zipEntry = ZipEntry(entryName)
                    if (kind != BatchKind.STRUCTURE) {
                        // 内层已是 zip 容器（条目已 deflate），
                        // 外层 stored 不重压，省 CPU 不涨体积
                        val crc = java.util.zip.CRC32()
                        crc.update(bytes)
                        zipEntry.method = ZipEntry.STORED
                        zipEntry.size = bytes.size.toLong()
                        zipEntry.compressedSize = bytes.size.toLong()
                        zipEntry.crc = crc.value
                    }
                    zip.putNextEntry(zipEntry)
                    zip.write(bytes)
                    zip.closeEntry()
                    written++
                    expectedEntries += entryName to bytes.size
                    receipts += BatchReceipt(
                        title, true,
                        "$entryName · ${rough.blocks} 块 · " +
                            "${String.format(java.util.Locale.US, "%.1f", bytes.size / 1024.0)} KB" +
                            (if (layoutKind == LayoutKind.DENSE) {
                                " · 紧凑布局"
                            } else {
                                ""
                            }) +
                            (parsed.warning?.let {
                                " · ⚠ 部分解析：$it"
                            } ?: ""),
                    )
                    onProgress(
                        "已完成 ${index + 1}/${chosen.size}：$title" +
                            "（成功 $written 首）",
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
    } catch (e: Throwable) {
        tempZip.delete()
        throw e
    }
    if (written == 0) {
        tempZip.delete()
        return null to receipts
    }
    try {
        // 打包回读校验：条目名/大小与逐首回执逐项一致，
        // 逐条目读到底触发 CRC 校验，坏包不发布
        onProgress("回读校验批量 zip（$written 首）…")
        java.util.zip.ZipFile(tempZip).use { verify ->
            val actual = mutableListOf<Pair<String, Int>>()
            val enumeration = verify.entries()
            while (enumeration.hasMoreElements()) {
                val entry = enumeration.nextElement()
                if (entry.isDirectory) continue
                var total = 0L
                verify.getInputStream(entry).use { input ->
                    val buffer = ByteArray(64 * 1024)
                    while (true) {
                        if (!currentCoroutineContext().isActive) {
                            throw CancellationException("批量导出已取消")
                        }
                        val n = input.read(buffer)
                        if (n < 0) break
                        total += n
                    }
                }
                actual += entry.name to total.toInt()
            }
            require(actual == expectedEntries) {
                "批量 zip 回校验不一致，请重试"
            }
        }
        val publishJob = currentCoroutineContext()[Job]
        val receipt = MusicExporter.publishAtomically(tempZip, zipFile) {
            if (publishJob?.isCancelled == true) {
                throw CancellationException("批量导出已取消")
            }
        }
        onProgress(
            "批量 zip 已回读校验：${receipt.sizeBytes / 1024} KB" +
                " · SHA ${receipt.shortSha}",
        )
    } catch (e: Throwable) {
        tempZip.delete()
        throw e
    }
    return zipFile to receipts
}

// MARK: 节拍器 · 调音器（AudioTrack 真发声）

/** 参考音/节拍点击发声：正弦合成，强拍高音弱拍低音。 */
private object FeatureTone {
    private const val SAMPLE_RATE = 44100
    @Volatile private var referenceTrack: AudioTrack? = null
    @Volatile private var referenceThread: Thread? = null

    /**
     * 建轨失败返回 null 不抛：AudioTrack.Builder.build 在
     * 音频服务异常/资源耗尽时会抛，旧版在 try 外调用，
     * 点击线程直接死、参考音在 UI 线程崩界面。
     */
    private fun newTrack(): AudioTrack? = try {
        val track = AudioTrack.Builder()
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
        if (track.state != AudioTrack.STATE_INITIALIZED) {
            track.release()
            null
        } else {
            track
        }
    } catch (_: Exception) {
        null
    }

    /** 节拍点击：60ms 正弦衰减，强拍 1568Hz 弱拍 1046Hz。 */
    fun click(accent: Boolean) {
        val freq = if (accent) 1568.0 else 1046.0
        Thread {
            val track = newTrack() ?: return@Thread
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
                runCatching { track.release() }
            }
        }.start()
    }

    /** 参考音持续发声（调音器），再次调用换音，stop 停。 */
    @Synchronized
    fun playReference(freq: Double) {
        stopReference()
        val track = newTrack() ?: return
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
                // 引用由发声线程自己清：仍指向本轨才清，
                // 已换新音时不清新轨的引用
                synchronized(this@FeatureTone) {
                    if (referenceTrack === track) {
                        referenceTrack = null
                        referenceThread = null
                    }
                }
                runCatching { track.stop() }
                runCatching { track.release() }
            }
        }.apply { start() }
    }

    /**
     * 停参考音：中断线程 + stop 解阻塞中的 write，但保留
     * 引用不清——旧版立即置 null，write 阻塞的线程再也
     * 没人能停它，声音拖尾且轨泄漏。引用由线程 finally 清。
     */
    @Synchronized
    fun stopReference() {
        referenceThread?.interrupt()
        runCatching { referenceTrack?.stop() }
    }
}

private data class ReferenceNote(val name: String, val midi: Int) {
    val freq: Double get() = 440.0 * 2.0.pow((midi - 69) / 12.0)
}

@Composable
private fun ToolsTab(wide: Boolean) {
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
                current = (current + 1) % beatsPerBar.coerceIn(2, 6)
                // 跳过欠拍：delay 超时/GC/切后台回来时 nextAt
                // 已落后多拍，旧版 wait 钳到 1ms 连珠炮补打。
                // 落后的拍直接跳过（拍号照常推进），只等下一
                // 个未来拍点。
                val now = System.nanoTime()
                while (nextAt <= now) {
                    nextAt += intervalNs
                    current =
                        (current + 1) % beatsPerBar.coerceIn(2, 6)
                }
                delay((nextAt - now) / 1_000_000)
            }
        }
    }

    val metronomeCard: @Composable () -> Unit = {
        Ui2Card(Modifier.fillMaxWidth()) {
            Text(
                "节拍器",
                color = Win.TextMain,
                fontSize = 16.sp,
                fontWeight = FontWeight.Bold,
            )
            Spacer(Modifier.height(8.dp))
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(
                    "$bpm BPM",
                    color = Win.TextMain,
                    fontSize = 30.sp,
                    fontWeight = FontWeight.ExtraBold,
                    modifier = Modifier.weight(1f),
                )
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    (0 until beatsPerBar).forEach { index ->
                        Box(
                            Modifier
                                .size(if (index == 0) 16.dp else 12.dp)
                                .clip(Ui2CapsuleShape)
                                .background(
                                    when {
                                        beat != index -> Ui2.CardFillSoft
                                        // 重拍橙、普通拍墨色（浅色白点不可见）
                                        index == 0 -> Win.Accent
                                        else -> Win.TextMain
                                    },
                                )
                        )
                    }
                }
            }
            // Ui2Slider 绝对定位即时跟随、预设 BPM detents
            // 吸附轻震，整数语义与原 Slider 一致
            Ui2Slider(
                value = bpm.toFloat(),
                onValueChange = { bpm = it.toInt().coerceIn(30, 240) },
                modifier = Modifier.fillMaxWidth()
                    .semantics {
                        contentDescription = "节拍速度，当前 $bpm BPM"
                    },
                valueRange = 30f..240f,
                detents = listOf(60f, 80f, 100f, 120f, 140f, 160f),
                activeTrack = Win.Accent,
                inactiveTrack = Win.TextDim.copy(alpha = 0.45f),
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
            FlowRow(
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Text("每小节", color = Win.TextDim, fontSize = 13.sp)
                (2..6).forEach { count ->
                    Ui2Chip("$count 拍", beatsPerBar == count) {
                        beatsPerBar = count
                    }
                }
            }
            Spacer(Modifier.height(16.dp))
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Ui2PrimaryButton(
                    if (running) "停止" else "开始",
                    Modifier.weight(1f),
                ) {
                    if (running) stopMetronome() else startMetronome()
                }
                Ui2GhostButton("点按测速", repeatable = true) {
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
        }
    }
    val tunerCard: @Composable () -> Unit = {
        Ui2Card(Modifier.fillMaxWidth()) {
            Text(
                "调音器 · 参考音",
                color = Win.TextMain,
                fontSize = 16.sp,
                fontWeight = FontWeight.Bold,
            )
            Spacer(Modifier.height(8.dp))
            Text("吉他标准调弦", color = Win.TextDim, fontSize = 12.sp)
            Spacer(Modifier.height(8.dp))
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
            Spacer(Modifier.height(16.dp))
            Text("半音阶 C4–C5", color = Win.TextDim, fontSize = 12.sp)
            Spacer(Modifier.height(8.dp))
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
    Column(
        Modifier.fillMaxSize().scrollEdgeFadeVertical(
            rememberWindowScrollState("win-features-tools"),
        ),
    ) {
        if (wide) {
            Row(
                Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(16.dp),
            ) {
                Box(Modifier.weight(1f)) { metronomeCard() }
                Box(Modifier.weight(1f)) { tunerCard() }
            }
        } else {
            metronomeCard()
            Spacer(Modifier.height(16.dp))
            tunerCard()
        }
    }
}
