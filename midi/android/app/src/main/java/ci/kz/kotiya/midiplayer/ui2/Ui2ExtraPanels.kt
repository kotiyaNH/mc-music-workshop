package ci.kz.kotiya.midiplayer.ui2

import androidx.core.content.pm.PackageInfoCompat
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.core.FastOutSlowInEasing
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.animation.expandVertically
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInHorizontally
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutHorizontally
import androidx.compose.animation.slideOutVertically
import androidx.compose.animation.togetherWith
import androidx.compose.animation.shrinkVertically
import androidx.compose.foundation.background
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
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
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.GridItemSpan
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items as gridItems
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Slider
import androidx.compose.material3.SliderDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.TextUnit
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import ci.kz.kotiya.midiplayer.RepeatMode
import ci.kz.kotiya.midiplayer.SoundFontEntry
import ci.kz.kotiya.midiplayer.SoundMode
import ci.kz.kotiya.midiplayer.Win
import ci.kz.kotiya.midiplayer.core2.CoreCoverArt
import ci.kz.kotiya.midiplayer.core2.CoreCoverEngine
import ci.kz.kotiya.midiplayer.core2.CoreCoverStore
import ci.kz.kotiya.midiplayer.core2.CoreCoverSignature
import ci.kz.kotiya.midiplayer.core2.CoreLibrary
import ci.kz.kotiya.midiplayer.core2.CoreNote
import ci.kz.kotiya.midiplayer.core2.CorePlayer
import ci.kz.kotiya.midiplayer.core2.CoreTrack
import ci.kz.kotiya.midiplayer.core2.coreFormatTime
import ci.kz.kotiya.midiplayer.ui2.shell.Win2Kind
import java.util.Locale
import kotlin.math.abs
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * UI2 补齐面板（安卓集成 B）：曲库 / 搜索与音色 / 中控台 /
 * 走带 / 音色 / 关于 / 许可证 / 使用说明。
 *
 * 全部真接线：曲库与收藏走 [CoreLibrary]，播放与音色走
 * [CorePlayer]（音色库列表走其 soundFonts() 的 StateFlow），
 * 窗口跳转走 onOpenWindow 回调；无空闭包、无摆设按钮。
 * 玻璃一屏一层：窗内卡片实色（[Ui2Card]），封面图上压字
 * 一律加 ≥54% 黑罩保白字对比。
 */

// ---------------------------------------------------------------------
// 共用小件
// ---------------------------------------------------------------------

// ---------------------------------------------------------------------
// 平板断点：以窗口（面板）实际宽度为准，不看设备型号。
// <720dp 单列（竖屏/窄窗不挤）；720–1039dp 双栏；>=1040dp 三栏。
// 密度随档放大：内边距/间距/封面/标题与正文字号同步上调。
// ---------------------------------------------------------------------

private data class PanelMetrics(
    val columns: Int,
    val pad: Dp,
    val gap: Dp,
    val cover: Dp,
    val titleSp: TextUnit,
    val bodySp: TextUnit,
    val subSp: TextUnit,
    val headerSp: TextUnit,
    val statSp: TextUnit,
    val featuredW: Dp,
    val featuredH: Dp,
    val strip: Dp,
) {
    val isTablet: Boolean get() = columns > 1
    val isWide: Boolean get() = columns >= 3
}

/**
 * 手机自适应：宽高双档。横屏手机宽≥720 但高很矮，
 * 只看宽会吃平板档把内容挤没；矮高时按容器实高
 * 反推降封面/大卡/条带高，字号不降（字体缩放另算）。
 */
private fun panelMetrics(
    width: Dp,
    height: Dp = Dp.Infinity,
): PanelMetrics {
    val base = panelMetricsByWidth(width)
    if (height >= 560.dp) return base
    val ratio = when {
        height >= 460.dp -> 0.78f
        height >= 380.dp -> 0.62f
        else -> 0.5f
    }
    return base.copy(
        cover = base.cover * ratio.coerceAtLeast(0.72f),
        featuredW = base.featuredW * ratio,
        featuredH = base.featuredH * ratio,
        strip = base.strip * ratio,
        // 间距不随高缩放（系数缩放落不回 4 倍数，
        // 横竖同档：pad 24 / gap 16 恒定）
    )
}

private fun panelMetricsByWidth(width: Dp): PanelMetrics = when {
    width >= 1040.dp -> PanelMetrics(
        columns = 3, pad = 24.dp, gap = 16.dp, cover = 72.dp,
        titleSp = 17.sp, bodySp = 14.sp, subSp = 13.sp,
        headerSp = 20.sp, statSp = 38.sp,
        featuredW = 190.dp, featuredH = 214.dp, strip = 148.dp,
    )
    width >= 720.dp -> PanelMetrics(
        columns = 2, pad = 24.dp, gap = 16.dp, cover = 64.dp,
        titleSp = 16.sp, bodySp = 14.sp, subSp = 13.sp,
        headerSp = 18.sp, statSp = 34.sp,
        featuredW = 168.dp, featuredH = 192.dp, strip = 132.dp,
    )
    else -> PanelMetrics(
        columns = 1, pad = 24.dp, gap = 16.dp, cover = 56.dp,
        titleSp = 15.sp, bodySp = 13.sp, subSp = 12.sp,
        headerSp = 16.sp, statSp = 30.sp,
        featuredW = 150.dp, featuredH = 172.dp, strip = 116.dp,
    )
}

private val NarrowMetrics: PanelMetrics get() = panelMetrics(0.dp)

/** 分区标题平板版：同 Ui2SectionHeader 样式，字号随宽档放大。 */
@Composable
private fun PanelHeader(
    number: String,
    title: String,
    summary: String? = null,
    metrics: PanelMetrics = NarrowMetrics,
    modifier: Modifier = Modifier,
) {
    // modifier 必须由调用方在 Row 里给 weight：内部 summary
    // 的 weight 只在 PanelHeader 自己的 Row 内生效，若外部
    // 按无 weight 子项先测它，会占满整行把后面按钮挤出
    // 编号/绿点是装饰小字，不再渲染（参数保留兼容调用）
    Row(modifier, verticalAlignment = Alignment.CenterVertically) {
        Text(
            title, color = Win.TextMain, fontSize = metrics.headerSp,
            fontWeight = FontWeight.Bold, maxLines = 1,
            overflow = TextOverflow.Ellipsis,
            modifier = Modifier.weight(1f, fill = false),
        )
        if (summary != null) {
            Spacer(Modifier.width(8.dp))
            Text(
                summary, color = Win.TextDim, fontSize = metrics.subSp,
                maxLines = 1, overflow = TextOverflow.Ellipsis,
                textAlign = androidx.compose.ui.text.style.TextAlign.End,
                modifier = Modifier.weight(1f),
            )
        }
    }
}

/**
 * 曲库列表只有元数据、没有 parsed：封面签名由曲目真实
 * 元数据（时长/音符数/通道数）+ id 哈希确定性生成，
 * 同一首曲封面永远一致；走带里有 parsed 时用真签名。
 */
private fun syntheticSignature(track: CoreTrack): CoreCoverSignature {
    val hash = CoreCoverEngine.hashOf(track.id)
    var seed = hash
    fun next(bound: Int): Int {
        seed = seed * 6364136223846793005L + 1442695040888963407L
        return ((seed ushr 33) % bound).toInt()
    }
    val duration = track.duration.coerceAtLeast(1.0)
    val density = track.noteCount / duration
    val histogram = List(12) { 0.2 + next(100) / 100.0 }
    val histSum = histogram.sum().coerceAtLeast(0.001)
    val energy = List(40) { 0.15 + next(100) / 100.0 * 0.85 }
    val energyMax = energy.max().coerceAtLeast(0.001)
    val melody = List(56) { i ->
        val start = duration * i / 56.0
        CoreNote(
            id = i,
            start = start,
            end = start + duration / 56.0 * (0.6 + next(80) / 100.0),
            pitch = 48 + next(36),
            channel = if (track.channelCount > 0) {
                next(track.channelCount)
            } else {
                0
            },
            velocity = 55 + next(65),
        )
    }
    return CoreCoverSignature(
        fingerprint = track.id,
        bpm = (88.0 + density * 5.0).coerceIn(72.0, 168.0),
        noteDensity = density,
        avgPitch = 56.0 + (abs(hash) % 13).toDouble(),
        trackCount = track.channelCount,
        pitchClassHistogram = histogram.map { it / histSum },
        energyTimeline = energy.map { it / energyMax },
        melody = melody,
    )
}

@Composable
private fun TrackCover(
    track: CoreTrack,
    modifier: Modifier = Modifier,
) {
    // 自定义/预制覆盖优先，图不可读回退程序化封面
    if (Ui2OverrideCover(
            CoreCoverStore.trackKey(track.id),
            modifier.clip(Ui2.InnerRadius),
        )
    ) {
        return
    }
    val signature = remember(track.id, track.noteCount) {
        syntheticSignature(track)
    }
    CoreCoverArt(signature, modifier.clip(Ui2.InnerRadius))
}

/** 点播统一入口：当前曲 toggle、别的曲单 load 带 resume。 */
private fun playOrToggle(
    library: CoreLibrary,
    track: CoreTrack,
    queue: List<CoreTrack>,
) {
    // 不预记最近播放（失败曲不进最近，核心
    // 解析成功时统一记）；当前曲由核心接管
    // 目标队列+toggle，不重载。
    CorePlayer.playFromLibrary(
        track, queue,
        resumePosition = library.resumePosition(
            track.id, track.duration,
        ),
    )
}

@Composable
private fun SearchField(
    query: String,
    placeholder: String,
    metrics: PanelMetrics = NarrowMetrics,
    onQueryChange: (String) -> Unit,
) {
    val fieldSp = (metrics.bodySp.value + 1f).sp
    Row(
        Modifier.fillMaxWidth()
            .heightIn(min = 48.dp)
            .clip(Ui2.Capsule)
            .background(Ui2.CardFillSoft)
            .border(0.5.dp, Ui2.Highlight, Ui2.Capsule)
            .padding(horizontal = 16.dp, vertical = 0.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        BasicTextField(
            value = query,
            onValueChange = onQueryChange,
            singleLine = true,
            textStyle = TextStyle(color = Win.TextMain, fontSize = fieldSp),
            cursorBrush = SolidColor(Win.AccentBright),
            keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search),
            modifier = Modifier.weight(1f)
                .semantics { contentDescription = placeholder }
                .padding(
                    vertical = if (metrics.isTablet) 12.dp else 8.dp,
                ),
            decorationBox = { inner ->
                if (query.isEmpty()) {
                    Text(
                        placeholder, color = Win.TextDim, fontSize = fieldSp,
                        maxLines = 1, overflow = TextOverflow.Ellipsis,
                    )
                }
                inner()
            },
        )
        if (query.isNotEmpty()) {
            Spacer(Modifier.width(8.dp))
            Ui2Chip("清除", selected = false) { onQueryChange("") }
        }
    }
}

/** 曲目行图标钮：触控区 40x48，内层视觉圆 36dp。
 *  宽不拉满 48：两颗并排会多吃 16dp 把标题挤截断。 */
@Composable
private fun TrackRowIconButton(
    glyph: String,
    description: String,
    selected: Boolean,
    onClick: () -> Unit,
) {
    val interaction = remember(description) { MutableInteractionSource() }
    val scale = rememberPressScale(interaction)
    Box(
        Modifier.size(width = 40.dp, height = 48.dp)
            .semantics(mergeDescendants = true) {
                contentDescription = description
                stateDescription = if (selected) "已选中" else "未选中"
            }
            .clickable(
                interactionSource = interaction,
                indication = null,
                role = Role.Button,
            ) { onClick() },
        contentAlignment = Alignment.Center,
    ) {
        Box(
            Modifier.size(36.dp)
                .graphicsLayer { scaleX = scale; scaleY = scale }
                .clip(CircleShape)
                .background(
                    if (selected) {
                        if (Win.isDark) Color.White else Color(0xFF101418)
                    } else {
                        Ui2.CardFillSoft
                    },
                )
                .border(
                    0.5.dp,
                    if (selected) Color.Transparent else Ui2.Highlight,
                    CircleShape,
                ),
            contentAlignment = Alignment.Center,
        ) {
            Text(
                glyph,
                color = if (selected) Win.OnAccent else Win.TextMain,
                fontSize = 15.sp,
                fontWeight = FontWeight.Bold,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
    }
}

/**
 * 曲目行：封面 + 显示名（displayTitles 防哈希）+ 副标题，
 * 当前曲高亮并标播放状态。操作收成图标：收藏星 + 「···」
 * 菜单（改名/删除进回收站），不再用文字胶囊挤标题——
 * 三列网格里标题此前只剩约 60dp 被截成「未…」。
 * 标题/副标题允许两行完整显示。
 * [onDelete] 为 null 时菜单不显示删除（搜索干净列表）。
 */
@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun TrackRow(
    track: CoreTrack,
    displayTitle: String,
    isCurrent: Boolean,
    isPlaying: Boolean,
    isFavorite: Boolean,
    isLoading: Boolean = false,
    isFailed: Boolean = false,
    onPlay: () -> Unit,
    onToggleFavorite: () -> Unit,
    onDelete: (() -> Unit)?,
    onRename: (() -> Unit)? = null,
    modifier: Modifier = Modifier,
    metrics: PanelMetrics = NarrowMetrics,
) {
    var coverPickerOpen by remember { mutableStateOf(false) }
    if (coverPickerOpen) {
        Ui2CoverPickerDialog(
            title = displayTitle,
            scopeKey = CoreCoverStore.trackKey(track.id),
            onDismiss = { coverPickerOpen = false },
        )
    }
    val fill = when {
        isCurrent && Win.isDark -> Color(0xFF2A2A2A).copy(alpha = 0.96f)
        isCurrent -> Color(0xFFD8EEF5).copy(alpha = 0.96f)
        else -> Ui2.CardFill
    }
    Ui2Card(
        modifier.fillMaxWidth().clip(Ui2.CardRadius).clickable { onPlay() },
        fill = fill,
    ) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            // 长按封面直接换封面（菜单里也有入口）
            Box(
                Modifier.combinedClickable(
                    onClick = { onPlay() },
                    onLongClick = { coverPickerOpen = true },
                ),
            ) {
                TrackCover(track, Modifier.size(metrics.cover))
            }
            Spacer(Modifier.width(16.dp))
            Column(Modifier.weight(1f)) {
                Text(
                    displayTitle,
                    color = Win.TextMain,
                    fontSize = metrics.titleSp,
                    fontWeight = if (isCurrent) {
                        FontWeight.Bold
                    } else {
                        FontWeight.SemiBold
                    },
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                )
                Spacer(Modifier.height(8.dp))
                Text(
                    when {
                        isFailed ->
                            "打开失败，点按重试 · " +
                                track.subtitleFor(displayTitle)
                        isCurrent && isLoading ->
                            "音色加载中… · " +
                                track.subtitleFor(displayTitle)
                        isCurrent && isPlaying ->
                            "正在播放 · " +
                                track.subtitleFor(displayTitle)
                        isCurrent ->
                            "已暂停 · " +
                                track.subtitleFor(displayTitle)
                        else -> track.subtitleFor(displayTitle)
                    },
                    color = if (isCurrent) Win.AccentBright else Win.TextDim,
                    fontSize = metrics.subSp,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                )
            }
            // 钮触控内缩各 2：Spacer 4+2+2=真实 8
            Spacer(Modifier.width(4.dp))
            TrackRowIconButton(
                glyph = if (isFavorite) "★" else "☆",
                description = if (isFavorite) "取消收藏" else "收藏",
                selected = isFavorite,
            ) { onToggleFavorite() }
            // 更多操作菜单恒显（更换封面入口）
            run {
                Spacer(Modifier.width(4.dp))
                Box {
                    var menuOpen by remember { mutableStateOf(false) }
                    TrackRowIconButton(
                        glyph = "···",
                        description = "更多操作",
                        selected = false,
                    ) { menuOpen = true }
                    DropdownMenu(
                        expanded = menuOpen,
                        onDismissRequest = { menuOpen = false },
                    ) {
                        DropdownMenuItem(
                            text = { Text("更换封面") },
                            onClick = {
                                menuOpen = false
                                coverPickerOpen = true
                            },
                        )
                        if (onRename != null) {
                            DropdownMenuItem(
                                text = { Text("改名") },
                                onClick = {
                                    menuOpen = false
                                    onRename()
                                },
                            )
                        }
                        if (onDelete != null) {
                            DropdownMenuItem(
                                text = {
                                    Text("删除", color = Win.Danger)
                                },
                                onClick = {
                                    menuOpen = false
                                    onDelete()
                                },
                            )
                        }
                    }
                }
            }
        }
    }
}

private fun formatCount(value: Long): String =
    String.format(Locale.US, "%,d", value)

private fun formatRate(rate: Float): String =
    String.format(Locale.US, "%.2f", rate)
        .trimEnd('0').trimEnd('.') + "×"

// ---------------------------------------------------------------------
// 曲库
// ---------------------------------------------------------------------

@Composable
internal fun Ui2LibraryPanel(
    library: CoreLibrary,
    onImportMidi: () -> Unit,
    onOpenWindow: (Win2Kind) -> Unit,
    headerActions: @Composable () -> Unit = {},
) {
    val tracks by library.tracks.collectAsState()
    val displayTitles by library.displayTitles.collectAsState()
    val favorites by library.favorites.collectAsState()
    val lastPlayed by library.lastPlayed.collectAsState()
    val trash by library.trash.collectAsState()
    val aliases by library.aliases.collectAsState()
    val isLoading by library.isLoading.collectAsState()
    val playerState by CorePlayer.state.collectAsState()
    val scope = rememberCoroutineScope()
    val context = LocalContext.current
    var renameTarget by remember { mutableStateOf<CoreTrack?>(null) }
    var renameText by remember { mutableStateOf("") }

    var query by rememberSaveable { mutableStateOf("") }
    // 全部 / 收藏 / 最近
    var filter by rememberSaveable { mutableStateOf("all") }
    var status by remember { mutableStateOf("") }

    val filtered = remember(tracks, displayTitles, favorites, lastPlayed, query, filter) {
        val base = when (filter) {
            "fav" -> tracks.filter { it.id in favorites }
            "recent" -> tracks.filter { it.id in lastPlayed }
                .sortedByDescending { lastPlayed[it.id] ?: 0.0 }
            else -> tracks
        }
        val q = query.trim()
        if (q.isEmpty()) {
            base
        } else {
            base.filter { track ->
                (displayTitles[track.id] ?: track.title)
                    .contains(q, ignoreCase = true) ||
                    track.title.contains(q, ignoreCase = true)
            }
        }
    }
    val featured = remember(tracks, favorites, lastPlayed) {
        val recent = tracks.filter { it.id in lastPlayed }
            .sortedByDescending { lastPlayed[it.id] ?: 0.0 }
        (recent + tracks.filter { it.id in favorites } + tracks)
            .distinctBy { it.id }
            .take(8)
    }

    fun deleteTrack(track: CoreTrack) {
        if (playerState.currentTrack?.id == track.id) {
            CorePlayer.stopAndClear()
        }
        scope.launch {
            val moved = withContext(Dispatchers.IO) { library.delete(track) }
            status = if (moved) {
                "「${displayTitles[track.id] ?: track.title}」已移入回收站，可在设置中恢复"
            } else {
                "删除失败：文件可能已被移动，刷新曲库后再试"
            }
        }
    }

    BoxWithConstraints(Modifier.fillMaxSize()) {
    val panelWidth = maxWidth
    val m = panelMetrics(panelWidth, maxHeight)
    Column(
        Modifier.fillMaxSize().padding(m.pad),
        verticalArrangement = Arrangement.spacedBy(m.gap),
    ) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text(
                if (isLoading) "正在扫描…" else "${tracks.size} 首",
                color = Win.TextDim, fontSize = m.subSp,
                modifier = Modifier.weight(1f),
            )
            if (panelWidth >= 560.dp) {
                headerActions()
                Spacer(Modifier.width(8.dp))
            }
            MochiGhostButton("走带") { onOpenWindow(Win2Kind.TRANSPORT) }
            Spacer(Modifier.width(8.dp))
            MochiPrimaryButton("导入 MIDI") { onImportMidi() }
        }
        val filterChips: @Composable () -> Unit = {
            // 窄窗横滑不裁：入口+三 chip+回收站超宽时可滑到
            Row(
                Modifier.horizontalScroll(rememberScrollState()),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                if (panelWidth < 560.dp) headerActions()
                // 27.8.8 Mochi 分段：高 48 与旧 large chip 同档，
                // 果冻滑块/拖尾/滑选触感；回收站是动作钮不进分段
                MochiFilterSegmented(
                    labels = listOf(
                        "全部 ${tracks.size}",
                        "收藏 ${favorites.size}",
                        "最近",
                    ),
                    selectedIndex = when (filter) {
                        "fav" -> 1
                        "recent" -> 2
                        else -> 0
                    },
                    onSelect = { index ->
                        filter = when (index) {
                            1 -> "fav"
                            2 -> "recent"
                            else -> "all"
                        }
                    },
                )
                if (trash.isNotEmpty()) {
                    MochiActionChip("回收站 ${trash.size}") {
                        onOpenWindow(Win2Kind.SETTINGS)
                    }
                }
            }
        }
        if (m.isTablet) {
            Row(
                horizontalArrangement = Arrangement.spacedBy(m.gap),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Box(Modifier.weight(1f)) {
                    SearchField(query, "搜索曲名…", metrics = m) { query = it }
                }
                filterChips()
            }
        } else {
            SearchField(query, "搜索曲名…", metrics = m) { query = it }
            filterChips()
        }
        playerState.errorMessage?.let { error ->
            Row(verticalAlignment = Alignment.CenterVertically) {
                Box(Modifier.weight(1f)) {
                    Ui2StatusLine(error, isError = true)
                }
                Spacer(Modifier.width(8.dp))
                Ui2GhostButton("知道了") { CorePlayer.clearError() }
            }
        }
        // 空状态不组合：spacedBy 两侧各垫一份 gap，
        // 零高状态行会让真实距变 2×gap 双叠
        if (status.isNotBlank()) Ui2StatusLine(status)

        when {
            isLoading && tracks.isEmpty() -> {
                Ui2Card(Modifier.fillMaxWidth()) {
                    Text(
                        "正在扫描曲库…",
                        color = Win.TextMain, fontSize = m.titleSp,
                        fontWeight = FontWeight.SemiBold,
                    )
                }
            }
            tracks.isEmpty() -> {
                Ui2Card(Modifier.fillMaxWidth()) {
                    Text(
                        "曲库还是空的",
                        color = Win.TextMain,
                        fontSize = (m.titleSp.value + 2f).sp,
                        fontWeight = FontWeight.Bold,
                    )
                    Spacer(Modifier.height(8.dp))
                    Text(
                        "导入 .mid / .midi 后，点一首就能播放。",
                        color = Win.TextDim, fontSize = 13.sp,
                    )
                    Spacer(Modifier.height(16.dp))
                    Row {
                        Ui2PrimaryButton("导入第一首 MIDI") { onImportMidi() }
                        Spacer(Modifier.width(8.dp))
                        Ui2GhostButton("搜索与音色") {
                            onOpenWindow(Win2Kind.SEARCH)
                        }
                    }
                }
            }
            filtered.isEmpty() -> {
                Ui2Card(Modifier.fillMaxWidth()) {
                    Text(
                        if (query.isNotBlank()) {
                            "没有找到「${query.trim()}」"
                        } else if (filter == "fav") {
                            "还没有收藏"
                        } else {
                            "还没有最近播放"
                        },
                        color = Win.TextMain, fontSize = 15.sp,
                        fontWeight = FontWeight.SemiBold,
                    )
                    Spacer(Modifier.height(8.dp))
                    Text(
                        when {
                            query.isNotBlank() -> "换个关键词试试。"
                            filter == "fav" -> "点曲目右侧的 ☆ 收藏。"
                            else -> "播一首就会出现在这里。"
                        },
                        color = Win.TextDim, fontSize = 13.sp,
                    )
                    Spacer(Modifier.height(16.dp))
                    Row {
                        if (query.isNotBlank()) {
                            Ui2PrimaryButton("清除搜索") { query = "" }
                            Spacer(Modifier.width(8.dp))
                        }
                        Ui2GhostButton("看全部曲目") {
                            filter = "all"
                            query = ""
                        }
                    }
                }
            }
            else -> {
                LazyVerticalGrid(
                    // 列数按最小格宽自适应：格太窄自动减列，
                    // 不再固定三列把标题挤没
                    columns = GridCells.Adaptive(300.dp),
                    modifier = Modifier.weight(1f).fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(m.gap),
                    verticalArrangement = Arrangement.spacedBy(m.gap),
                ) {
                    if (query.isBlank() && filter == "all" && featured.size > 1) {
                        item(
                            key = "featured",
                            span = { GridItemSpan(maxLineSpan) },
                        ) {
                            LazyRow(
                                horizontalArrangement =
                                    Arrangement.spacedBy(m.gap),
                            ) {
                                items(featured, key = { "feat-${it.id}" }) { track ->
                                    val title = displayTitles[track.id] ?: track.title
                                    val coverInteraction = remember(track.id) {
                                        MutableInteractionSource()
                                    }
                                    val coverScale =
                                        rememberPressScale(coverInteraction)
                                    Box(
                                        Modifier.size(width = m.featuredW, height = m.featuredH)
                                            .graphicsLayer {
                                                scaleX = coverScale
                                                scaleY = coverScale
                                            }
                                            .clip(Ui2.CardRadius)
                                            .clickable(
                                                interactionSource =
                                                    coverInteraction,
                                                indication = null,
                                            ) {
                                                playOrToggle(library, track, tracks)
                                            },
                                    ) {
                                        TrackCover(track, Modifier.fillMaxSize())
                                        Column(
                                            Modifier.align(Alignment.BottomStart)
                                                .fillMaxWidth()
                                                .background(
                                                    Brush.verticalGradient(
                                                        listOf(
                                                            Color.Transparent,
                                                            Ui2.Scrim,
                                                        ),
                                                    ),
                                                )
                                                .padding(16.dp),
                                        ) {
                                            Text(
                                                title,
                                                color = Color.White,
                                                fontSize =
                                                    (m.titleSp.value - 1f).sp,
                                                fontWeight = FontWeight.Bold,
                                                maxLines = 1,
                                                overflow = TextOverflow.Ellipsis,
                                            )
                                            Spacer(Modifier.height(8.dp))
                                            Text(
                                                track.subtitleFor(title),
                                                color = Color.White.copy(alpha = 0.85f),
                                                fontSize =
                                                    (m.subSp.value - 1f).sp,
                                                maxLines = 1,
                                                overflow = TextOverflow.Ellipsis,
                                            )
                                        }
                                        if (playerState.currentTrack?.id == track.id) {
                                            Box(
                                                Modifier.align(Alignment.TopEnd)
                                                    .padding(8.dp)
                                                    .clip(Ui2.Capsule)
                                                    .background(Ui2.Scrim)
                                                    .padding(
                                                        horizontal = 8.dp,
                                                        vertical = 4.dp,
                                                    ),
                                            ) {
                                                Text(
                                                    when {
                                                        playerState.failedTrackId ==
                                                            track.id ->
                                                            "打开失败，点按重试"
                                                        playerState.soundFontLoading ||
                                                            playerState.isPreparing ->
                                                            "音色加载中…"
                                                        playerState.isPlaying ->
                                                            "播放中"
                                                        else -> "已暂停"
                                                    },
                                                    color = Color.White,
                                                    fontSize = 11.sp,
                                                    fontWeight = FontWeight.Bold,
                                                )
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                    gridItems(filtered, key = { it.id }) { track ->
                        TrackRow(
                            track = track,
                            displayTitle = displayTitles[track.id] ?: track.title,
                            isCurrent = playerState.currentTrack?.id == track.id,
                            isPlaying = playerState.isPlaying,
                            isFavorite = track.id in favorites,
                            isLoading = playerState.soundFontLoading ||
                                playerState.isPreparing,
                            isFailed = playerState.failedTrackId ==
                                track.id,
                            onPlay = { playOrToggle(library, track, filtered) },
                            onToggleFavorite = { library.toggleFavorite(track.id) },
                            onDelete = { deleteTrack(track) },
                            onRename = {
                                renameTarget = track
                                renameText =
                                    displayTitles[track.id] ?: track.title
                            },
                            modifier = Modifier.animateItem(),
                            metrics = m,
                        )
                    }
                }
            }
        }
    }
    }

    // 改名/显示别名：别名只改显示（setDisplayAlias），
    // 重命名真改文件名（renameFile，收藏/记忆/别名随迁）
    renameTarget?.let { target ->
        Dialog(onDismissRequest = { renameTarget = null }) {
            Column(
                Modifier.fillMaxWidth()
                    .clip(Ui2.CardRadius)
                    .background(Ui2.CardFill)
                    .border(0.5.dp, Ui2.Highlight, Ui2.CardRadius)
                    .padding(24.dp),
            ) {
                Text(
                    "改名", color = Win.TextMain, fontSize = 18.sp,
                    fontWeight = FontWeight.ExtraBold,
                )
                Spacer(Modifier.height(8.dp))
                Text(
                    "原文件：${target.file.name}" +
                        if (playerState.currentTrack?.id == target.id) {
                            "（正在播放，改名不中断播放）"
                        } else {
                            ""
                        },
                    color = Win.TextDim, fontSize = 12.sp,
                    maxLines = 2, overflow = TextOverflow.Ellipsis,
                )
                Spacer(Modifier.height(16.dp))
                Box(
                    Modifier.fillMaxWidth()
                        .clip(Ui2.InnerRadius)
                        .background(Ui2.CardFillSoft)
                        .border(0.5.dp, Ui2.Highlight, Ui2.InnerRadius)
                        .padding(horizontal = 16.dp, vertical = 12.dp),
                ) {
                    if (renameText.isEmpty()) {
                        Text("输入新名称", color = Win.TextDim,
                            fontSize = 14.sp)
                    }
                    BasicTextField(
                        value = renameText,
                        onValueChange = { renameText = it.take(120) },
                        singleLine = true,
                        textStyle = TextStyle(
                            color = Win.TextMain, fontSize = 14.sp,
                        ),
                        cursorBrush = SolidColor(Win.AccentBright),
                        modifier = Modifier.fillMaxWidth(),
                    )
                }
                Spacer(Modifier.height(16.dp))
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Ui2PrimaryButton(
                        "保存显示名", Modifier.weight(1f),
                    ) {
                        val name = renameText.trim()
                        library.setDisplayAlias(
                            target.id, name.ifBlank { null },
                        )
                        status = if (name.isBlank()) {
                            "已清除显示名，恢复默认名"
                        } else {
                            "显示名已改为「$name」（文件未改动）"
                        }
                        renameTarget = null
                    }
                    Ui2GhostButton("重命名文件", Modifier.weight(1f)) {
                        val name = renameText.trim()
                        if (name.isBlank()) {
                            status = "名称不能为空"
                        } else {
                            scope.launch {
                                val renamed = withContext(Dispatchers.IO) {
                                    library.renameFile(target, name)
                                }
                                if (renamed != null) {
                                    CoreCoverStore.renameTrack(
                                        context, target.id, renamed.id,
                                    )
                                }
                                status = if (renamed != null) {
                                    "文件已重命名为「${renamed.title}」"
                                } else {
                                    "重命名失败：名称不合法或文件已被移动"
                                }
                                renameTarget = null
                            }
                        }
                    }
                }
                Spacer(Modifier.height(8.dp))
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    if (target.id in aliases) {
                        Ui2GhostButton("清除别名", Modifier.weight(1f)) {
                            library.setDisplayAlias(target.id, null)
                            status = "已清除显示名别名，恢复默认名"
                            renameTarget = null
                        }
                    }
                    Ui2GhostButton("取消", Modifier.weight(1f)) {
                        renameTarget = null
                    }
                }
            }
        }
    }
}

// ---------------------------------------------------------------------
// 音色库列表（搜索窗音色段与音色窗共用）
// ---------------------------------------------------------------------

/**
 * 音色库真接线列表：entries / downloadStates / importState
 * 三条 StateFlow 实时驱动；选用走 CorePlayer.selectSoundFont
 * （自动切真实乐器），下载走 store.download（断点续传），
 * 删除先把路由切回随包 TimGM6mb 再删文件，两步确认防误删
 * 大库。导入 .sf2 走父级文件选择回调。
 */
@Composable
private fun SoundFontList(
    onImportSoundFont: () -> Unit,
    modifier: Modifier = Modifier,
    columns: Int = 1,
) {
    // 调用方按面板宽档传列数；密度档与列数对齐（1/2/3 列）。
    val m = panelMetrics(
        when {
            columns >= 3 -> 1040.dp
            columns == 2 -> 720.dp
            else -> 0.dp
        },
    )
    val playerState by CorePlayer.state.collectAsState()
    val scope = rememberCoroutineScope()
    var status by remember { mutableStateOf("") }
    var confirmDeleteId by remember { mutableStateOf<String?>(null) }

    if (!CorePlayer.isInitialized) {
        Column(modifier, verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Ui2StatusLine("音色库还没准备好，稍后再看。", isError = true)
            Ui2PrimaryButton("导入 .sf2 音色库") { onImportSoundFont() }
        }
        return
    }

    val store = remember { CorePlayer.soundFonts() }
    val entries by store.entries.collectAsState()
    val downloadStates by store.downloadStates.collectAsState()
    val importState by store.importState.collectAsState()

    fun deleteEntry(entry: SoundFontEntry) {
        // 正用着的库先切回随包 TimGM6mb，免得删完路由悬空无声
        if (playerState.soundFontId == entry.id) {
            CorePlayer.selectSoundFont(store.fallbackEntry())
        }
        if (entry.isDownloadable) {
            scope.launch {
                val removed = withContext(Dispatchers.IO) {
                    store.deleteDownloaded(entry)
                }
                status = if (removed) {
                    "「${entry.shortName}」下载文件已删除，需要时可重新下载"
                } else {
                    "删除失败：该库可能正在下载，等下载结束再删"
                }
            }
        } else {
            store.delete(entry)
            status = "「${entry.shortName}」已删除"
        }
        confirmDeleteId = null
    }

    Column(modifier, verticalArrangement = Arrangement.spacedBy(m.gap)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f)) {
                Text(
                    "当前音色库",
                    color = Win.TextDim, fontSize = 12.sp,
                )
                Text(
                    playerState.soundFontName +
                        if (playerState.soundFontLoading) "（加载中…）" else "",
                    color = Win.TextMain, fontSize = m.titleSp,
                    fontWeight = FontWeight.SemiBold,
                    maxLines = 1, overflow = TextOverflow.Ellipsis,
                )
            }
            Ui2PrimaryButton("导入 .sf2") { onImportSoundFont() }
        }
        importState.importingName?.let { name ->
            val progress = importState.progress
            Ui2StatusLine(
                if (progress >= 0f) {
                    "正在导入「$name」 ${(progress * 100).toInt()}%"
                } else {
                    "正在导入「$name」…"
                },
            )
            if (progress >= 0f) {
                ProgressBar(progress)
            }
        }
        Ui2StatusLine(status)

        if (entries.isEmpty()) {
            Ui2Card(Modifier.fillMaxWidth()) {
                Text(
                    "音色库列表加载中…",
                    color = Win.TextMain, fontSize = 14.sp,
                    fontWeight = FontWeight.SemiBold,
                )
            }
        }
        for (chunk in entries.chunked(columns.coerceAtLeast(1))) {
          Row(
            horizontalArrangement = Arrangement.spacedBy(m.gap),
            verticalAlignment = Alignment.Top,
          ) {
           for (entry in chunk) {
            Box(Modifier.weight(1f)) {
            val download = downloadStates[entry.id]
            val downloading = download?.downloading == true
            val selected = playerState.soundFontId == entry.id
            val inUse = selected && playerState.soundMode == SoundMode.REAL
            val canDelete = entry.isDownloaded ||
                (!entry.isBuiltin && entry.file != null)
            Ui2Card(
                Modifier.fillMaxWidth(),
                fill = if (inUse) {
                    if (Win.isDark) {
                        Color(0xFF2A2A2A).copy(alpha = 0.96f)
                    } else {
                        Color(0xFFD8EEF5).copy(alpha = 0.96f)
                    }
                } else {
                    Ui2.CardFill
                },
            ) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Column(Modifier.weight(1f)) {
                        Text(
                            entry.name,
                            color = Win.TextMain, fontSize = m.titleSp,
                            fontWeight = FontWeight.SemiBold,
                            maxLines = 1, overflow = TextOverflow.Ellipsis,
                        )
                        Spacer(Modifier.height(8.dp))
                        Text(
                            buildString {
                                append(entry.sizeLabel)
                                append(" · ")
                                append(
                                    when {
                                        entry.assetName != null -> "随包内置"
                                        entry.isDownloaded -> "已下载"
                                        entry.isDownloadable -> "未下载"
                                        else -> "已导入"
                                    },
                                )
                                if (inUse) append(" · 使用中")
                                else if (selected) append(" · 已选（当前为音符盒）")
                            },
                            color = if (inUse) Win.AccentBright else Win.TextDim,
                            fontSize = m.subSp,
                            maxLines = 1, overflow = TextOverflow.Ellipsis,
                        )
                    }
                    Spacer(Modifier.width(8.dp))
                    when {
                        downloading -> Ui2Chip("下载中", selected = true) {
                            status = "「${entry.shortName}」正在下载，进度见下方"
                        }
                        entry.isDownloadable && !entry.isDownloaded ->
                            Ui2PrimaryButton(
                                if (download?.error != null) "重试下载" else "下载",
                            ) {
                                status = ""
                                store.download(entry)
                            }
                        inUse -> Ui2Chip("使用中", selected = true) {
                            status = "「${entry.shortName}」正在使用"
                        }
                        else -> Ui2PrimaryButton("选用") {
                            status = ""
                            confirmDeleteId = null
                            CorePlayer.selectSoundFont(entry)
                        }
                    }
                    if (canDelete && !downloading) {
                        Spacer(Modifier.width(8.dp))
                        if (confirmDeleteId == entry.id) {
                            Ui2GhostButton("确认删除", danger = true) {
                                deleteEntry(entry)
                            }
                        } else {
                            Ui2GhostButton("删除", danger = true) {
                                confirmDeleteId = entry.id
                                status = if (entry.isDownloadable) {
                                    "再点一次「确认删除」删掉「${entry.shortName}」" +
                                        "的下载文件（${entry.sizeLabel}）"
                                } else {
                                    "再点一次「确认删除」删掉导入的「${entry.shortName}」"
                                }
                            }
                        }
                    }
                }
                if (downloading) {
                    Spacer(Modifier.height(10.dp))
                    val progress = download?.progress ?: -1f
                    if (progress >= 0f) {
                        ProgressBar(progress)
                        Spacer(Modifier.height(4.dp))
                        Text(
                            "下载中 ${(progress * 100).toInt()}%",
                            color = Win.TextDim, fontSize = 12.sp,
                        )
                    } else {
                        Text(
                            "下载中…",
                            color = Win.TextDim, fontSize = 12.sp,
                        )
                    }
                }
                download?.error?.let { error ->
                    Spacer(Modifier.height(8.dp))
                    Ui2StatusLine(error, isError = true)
                }
            }
            }
           }
           repeat(columns.coerceAtLeast(1) - chunk.size) {
               Spacer(Modifier.weight(1f))
           }
          }
        }
        Text(
            "只支持 .sf2，SF3 / DLS 不支持。",
            color = Win.TextDim, fontSize = 12.sp,
        )
    }
}

@Composable
private fun ProgressBar(fraction: Float) {
    val animated by animateFloatAsState(
        fraction.coerceIn(0f, 1f), tween(200), label = "progressBar",
    )
    Box(
        Modifier.fillMaxWidth().height(6.dp)
            .clip(Ui2.Capsule)
            .background(Win.ButtonBg),
    ) {
        Box(
            Modifier.fillMaxWidth(animated).height(6.dp)
                .clip(Ui2.Capsule)
                .background(Color(0xFF22A8C7)),
        )
    }
}

// ---------------------------------------------------------------------
// 搜索与音色
// ---------------------------------------------------------------------

@Composable
internal fun Ui2SearchPanel(
    library: CoreLibrary,
    onImportMidi: () -> Unit,
    onImportSoundFont: () -> Unit,
    onOpenWindow: (Win2Kind) -> Unit,
) {
    val tracks by library.tracks.collectAsState()
    val displayTitles by library.displayTitles.collectAsState()
    val favorites by library.favorites.collectAsState()
    val isLoading by library.isLoading.collectAsState()
    val playerState by CorePlayer.state.collectAsState()

    // 0 = 搜索曲目，1 = 音色库
    var segment by rememberSaveable { mutableStateOf(0) }
    var query by rememberSaveable { mutableStateOf("") }

    val results = remember(tracks, displayTitles, query) {
        val q = query.trim()
        if (q.isEmpty()) {
            tracks
        } else {
            tracks.filter { track ->
                (displayTitles[track.id] ?: track.title)
                    .contains(q, ignoreCase = true) ||
                    track.title.contains(q, ignoreCase = true)
            }
        }
    }

    BoxWithConstraints(Modifier.fillMaxSize()) {
    // 先捕获：进 Row 后 maxWidth 隐式接收者被遮蔽
    val panelMaxWidth = maxWidth
    val m = panelMetrics(panelMaxWidth, maxHeight)
    Column(
        Modifier.fillMaxSize().padding(m.pad),
        verticalArrangement = Arrangement.spacedBy(m.gap),
    ) {
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Ui2Chip("搜索曲目", segment == 0) { segment = 0 }
            Ui2Chip("音色库", segment == 1) { segment = 1 }
            Spacer(Modifier.weight(1f))
            if (segment == 0) {
                // 窄窗（320dp 最小窗宽）先让位：计数隐藏，
                // 按钮文字不被挤成省略号
                if (panelMaxWidth >= 430.dp) {
                    Text(
                        "${results.size} 首", color = Win.TextDim,
                        fontSize = m.subSp,
                        modifier = Modifier.align(
                            Alignment.CenterVertically,
                        ),
                    )
                }
                Ui2GhostButton("导入 MIDI") { onImportMidi() }
            } else {
                Ui2GhostButton("打开音色窗") { onOpenWindow(Win2Kind.SOUND) }
            }
        }

        // 分段切换按 chip 左右位置横滑：去音色库向左进、
        // 回搜索向右进，内容不再瞬间互换。
        AnimatedContent(
            targetState = segment,
            modifier = Modifier.weight(1f).fillMaxWidth(),
            transitionSpec = {
                val dir = if (targetState > initialState) 1 else -1
                (fadeIn(tween(200)) + slideInHorizontally(
                    tween(260, easing = FastOutSlowInEasing),
                ) { dir * it / 16 }) togetherWith
                    (fadeOut(tween(150)) + slideOutHorizontally(
                        tween(200, easing = FastOutSlowInEasing),
                    ) { -dir * it / 16 })
            },
            label = "searchSegment",
        ) { seg ->
        Column(
            Modifier.fillMaxSize(),
            verticalArrangement = Arrangement.spacedBy(m.gap),
        ) {
        if (seg == 1) {
            Column(
                Modifier.weight(1f).fillMaxWidth()
                    .verticalScroll(rememberScrollState()),
            ) {
                SoundFontList(
                    onImportSoundFont, Modifier.fillMaxWidth(),
                    columns = m.columns,
                )
            }
        } else {
            SearchField(query, "输入曲名搜索…", metrics = m) { query = it }
            when {
                isLoading && tracks.isEmpty() -> {
                    Ui2StatusLine("正在扫描曲库…")
                }
                tracks.isEmpty() -> {
                    Ui2Card(Modifier.fillMaxWidth()) {
                        Text(
                            "还没有可搜索的曲目",
                            color = Win.TextMain, fontSize = 15.sp,
                            fontWeight = FontWeight.SemiBold,
                        )
                        Spacer(Modifier.height(4.dp))
                        Text(
                            "先导入 .mid / .midi 文件。",
                            color = Win.TextDim, fontSize = 13.sp,
                        )
                        Spacer(Modifier.height(12.dp))
                        Row {
                            Ui2PrimaryButton("导入 MIDI") { onImportMidi() }
                            Spacer(Modifier.width(8.dp))
                            Ui2GhostButton("去曲库") {
                                onOpenWindow(Win2Kind.LIBRARY)
                            }
                        }
                    }
                }
                results.isEmpty() -> {
                    Ui2Card(Modifier.fillMaxWidth()) {
                        Text(
                            "没有找到「${query.trim()}」",
                            color = Win.TextMain, fontSize = 15.sp,
                            fontWeight = FontWeight.SemiBold,
                        )
                        Spacer(Modifier.height(4.dp))
                        Text(
                            "换个关键词，或清除搜索。",
                            color = Win.TextDim, fontSize = 13.sp,
                        )
                        Spacer(Modifier.height(12.dp))
                        Ui2PrimaryButton("清除搜索") { query = "" }
                    }
                }
                else -> {
                    LazyVerticalGrid(
                        // 列数按最小格宽自适应：格太窄自动减列，
                    // 不再固定三列把标题挤没
                    columns = GridCells.Adaptive(300.dp),
                        modifier = Modifier.weight(1f).fillMaxWidth(),
                        horizontalArrangement =
                            Arrangement.spacedBy(m.gap),
                        verticalArrangement = Arrangement.spacedBy(m.gap),
                    ) {
                        gridItems(results, key = { it.id }) { track ->
                            TrackRow(
                                track = track,
                                displayTitle = displayTitles[track.id] ?: track.title,
                                isCurrent = playerState.currentTrack?.id == track.id,
                                isPlaying = playerState.isPlaying,
                                isFavorite = track.id in favorites,
                                isLoading = playerState.soundFontLoading ||
                                    playerState.isPreparing,
                                isFailed = playerState.failedTrackId ==
                                    track.id,
                                onPlay = { playOrToggle(library, track, results) },
                                onToggleFavorite = {
                                    library.toggleFavorite(track.id)
                                },
                                onDelete = null,
                                modifier = Modifier.animateItem(),
                                metrics = m,
                            )
                        }
                    }
                }
            }
        }
        }
        }
    }
    }
}

// ---------------------------------------------------------------------
// 音色
// ---------------------------------------------------------------------

@Composable
internal fun Ui2SoundPanel(onImportSoundFont: () -> Unit) {
    val playerState by CorePlayer.state.collectAsState()

    BoxWithConstraints(Modifier.fillMaxSize()) {
        val m = panelMetrics(maxWidth, maxHeight)
        // 发声模式卡：窄窗整列、平板左栏，共用同一份真接线。
        val modeCard: @Composable (Modifier) -> Unit = { cardModifier ->
            Ui2Card(cardModifier) {
                Text(
                    "发声模式",
                    color = Win.TextMain, fontSize = m.titleSp,
                    fontWeight = FontWeight.SemiBold,
                )
                Spacer(Modifier.height(10.dp))
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Ui2Chip(
                        "音符盒",
                        playerState.soundMode == SoundMode.NOTEBLOCK,
                    ) { CorePlayer.setSoundMode(SoundMode.NOTEBLOCK) }
                    Ui2Chip(
                        "真实乐器",
                        playerState.soundMode == SoundMode.REAL,
                    ) { CorePlayer.setSoundMode(SoundMode.REAL) }
                }
                if (playerState.soundFontLoading) {
                    Spacer(Modifier.height(10.dp))
                    Ui2StatusLine("正在加载音色库…")
                }
            }
        }
        val errorRow: @Composable () -> Unit = {
            playerState.errorMessage?.let { error ->
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Box(Modifier.weight(1f)) {
                        Ui2StatusLine(error, isError = true)
                    }
                    Spacer(Modifier.width(8.dp))
                    Ui2GhostButton("知道了") { CorePlayer.clearError() }
                }
            }
        }
        if (!m.isTablet) {
            Column(
                Modifier.fillMaxSize()
                    .verticalScroll(rememberScrollState())
                    .padding(m.pad),
                verticalArrangement = Arrangement.spacedBy(m.gap),
            ) {
                modeCard(Modifier.fillMaxWidth())
                errorRow()
                PanelHeader("02", "音色库", metrics = m)
                SoundFontList(onImportSoundFont, Modifier.fillMaxWidth())
            }
        } else {
            // 平板双栏：左发声模式，右音色库（>=1040 右栏内再分两列）。
            Row(
                Modifier.fillMaxSize().padding(m.pad),
                horizontalArrangement = Arrangement.spacedBy(m.gap),
            ) {
                Column(
                    Modifier.weight(1f).fillMaxHeight()
                        .verticalScroll(rememberScrollState()),
                    verticalArrangement = Arrangement.spacedBy(m.gap),
                ) {
                    modeCard(Modifier.fillMaxWidth())
                    errorRow()
                }
                Column(
                    Modifier.weight(if (m.isWide) 2f else 1.15f)
                        .fillMaxHeight()
                        .verticalScroll(rememberScrollState()),
                    verticalArrangement = Arrangement.spacedBy(m.gap),
                ) {
                    PanelHeader("02", "音色库", metrics = m)
                    SoundFontList(
                        onImportSoundFont, Modifier.fillMaxWidth(),
                        columns = if (m.isWide) 2 else 1,
                    )
                }
            }
        }
    }
}

// ---------------------------------------------------------------------
// 中控台
// ---------------------------------------------------------------------

@Composable
private fun BigStat(
    value: String,
    label: String,
    modifier: Modifier = Modifier,
    metrics: PanelMetrics = NarrowMetrics,
) {
    Ui2Card(modifier) {
        Text(
            value,
            color = Win.TextMain, fontSize = metrics.statSp,
            fontWeight = FontWeight.Bold,
            maxLines = 1, overflow = TextOverflow.Ellipsis,
        )
        Spacer(Modifier.height(8.dp))
        Text(label, color = Win.TextDim, fontSize = metrics.subSp)
    }
}

@Composable
private fun BentoTile(
    title: String,
    subtitle: String,
    modifier: Modifier = Modifier,
    metrics: PanelMetrics = NarrowMetrics,
    onClick: () -> Unit,
) {
    val interaction = remember(title) { MutableInteractionSource() }
    val scale = rememberPressScale(interaction)
    Ui2Card(
        modifier.graphicsLayer { scaleX = scale; scaleY = scale }
            .clip(Ui2.CardRadius)
            .clickable(
                interactionSource = interaction, indication = null,
            ) { onClick() },
    ) {
        Text(
            title,
            color = Win.TextMain,
            fontSize = (metrics.titleSp.value + 1f).sp,
            fontWeight = FontWeight.Bold,
            maxLines = 1, overflow = TextOverflow.Ellipsis,
        )
        if (subtitle.isNotBlank()) {
            Spacer(Modifier.height(4.dp))
            Text(
                subtitle,
                color = Win.TextDim, fontSize = metrics.subSp,
                maxLines = 2, overflow = TextOverflow.Ellipsis,
            )
        }
    }
}

@Composable
internal fun Ui2ControlPanel(
    library: CoreLibrary,
    onOpenWindow: (Win2Kind) -> Unit,
) {
    val tracks by library.tracks.collectAsState()
    val displayTitles by library.displayTitles.collectAsState()
    val favorites by library.favorites.collectAsState()
    val trash by library.trash.collectAsState()
    val lastPlayed by library.lastPlayed.collectAsState()
    val isLoading by library.isLoading.collectAsState()
    val playerState by CorePlayer.state.collectAsState()

    val totalNotes = remember(tracks) {
        tracks.sumOf { it.noteCount.toLong() }
    }
    val totalDuration = remember(tracks) { tracks.sumOf { it.duration } }
    val recent = remember(tracks, lastPlayed) { library.recentTracks(10) }
    val strip = recent.ifEmpty { tracks.take(10) }
    val current = playerState.currentTrack

    BoxWithConstraints(Modifier.fillMaxSize()) {
    val m = panelMetrics(maxWidth, maxHeight)
    // 正在播放卡：窄/双栏整行，>=1040 与工坊卡并排。
    val nowPlayingCard: @Composable (Modifier) -> Unit = { cardModifier ->
        Ui2Card(cardModifier) {
            if (current != null) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    TrackCover(current, Modifier.size(m.cover))
                    Spacer(Modifier.width(12.dp))
                    Column(Modifier.weight(1f)) {
                        Text(
                            displayTitles[current.id]
                                ?: CoreLibrary.stripHashPrefix(current.title)
                                ?: "未命名曲目",
                            color = Win.TextMain, fontSize = m.titleSp,
                            fontWeight = FontWeight.SemiBold,
                            maxLines = 1, overflow = TextOverflow.Ellipsis,
                        )
                        Text(
                            (if (playerState.isPlaying) "正在播放" else "已暂停") +
                                " · " + when (playerState.soundMode) {
                                    SoundMode.NOTEBLOCK -> "音符盒"
                                    SoundMode.REAL -> playerState.soundFontName
                                },
                            color = Win.TextDim, fontSize = m.subSp,
                            maxLines = 1, overflow = TextOverflow.Ellipsis,
                        )
                    }
                    Ui2PrimaryButton(
                        if (playerState.isPlaying) "暂停" else "播放",
                    ) { CorePlayer.togglePlay() }
                }
                Spacer(Modifier.height(10.dp))
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Ui2GhostButton("打开走带") {
                        onOpenWindow(Win2Kind.TRANSPORT)
                    }
                    Ui2GhostButton("打开曲库") {
                        onOpenWindow(Win2Kind.LIBRARY)
                    }
                }
            } else {
                Text(
                    "还没有在播的曲目",
                    color = Win.TextMain, fontSize = m.titleSp,
                    fontWeight = FontWeight.SemiBold,
                )
                Spacer(Modifier.height(4.dp))
                Text(
                    if (tracks.isEmpty()) {
                        "先去曲库导入一首 MIDI。"
                    } else {
                        "点下方近期曲目开始播放。"
                    },
                    color = Win.TextDim, fontSize = m.bodySp,
                )
                Spacer(Modifier.height(12.dp))
                Ui2PrimaryButton("打开曲库") { onOpenWindow(Win2Kind.LIBRARY) }
            }
        }
    }
    // 通栏进工坊卡（>=1040 与正在播放并排）
    val workshopCard: @Composable (Modifier) -> Unit = { cardModifier ->
        Ui2Card(
            cardModifier.clip(Ui2.CardRadius).clickable {
                onOpenWindow(Win2Kind.WORKSHOP)
            },
            fill = if (Win.isDark) {
                Color(0xFF123B33).copy(alpha = 0.96f)
            } else {
                Color(0xFFD9F0E7).copy(alpha = 0.96f)
            },
        ) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f)) {
                    Text(
                        "MC 工坊",
                        color = Win.TextMain,
                        fontSize = (m.titleSp.value + 3f).sp,
                        fontWeight = FontWeight.Bold,
                    )
                    Spacer(Modifier.height(4.dp))
                    Text(
                        "转成命令方块塔，导出到游戏。",
                        color = Win.TextDim, fontSize = m.bodySp,
                    )
                }
                Spacer(Modifier.width(12.dp))
                Ui2PrimaryButton("进入工坊") {
                    onOpenWindow(Win2Kind.WORKSHOP)
                }
            }
        }
    }
    Column(
        Modifier.fillMaxSize()
            .verticalScroll(rememberScrollState())
            .padding(m.pad),
        verticalArrangement = Arrangement.spacedBy(m.gap),
    ) {
        if (isLoading) {
            Ui2StatusLine("正在扫描曲库…")
        }

        // 统计区：窄窗 2x2，平板四项一行吃满宽度。
        val stats = listOf(
            formatCount(tracks.size.toLong()) to "曲目总数",
            formatCount(totalNotes) to "音符总数",
            (if (totalDuration >= 3600) {
                String.format(Locale.US, "%.1f 小时", totalDuration / 3600.0)
            } else {
                coreFormatTime(totalDuration)
            }) to "总时长",
            formatCount(favorites.size.toLong()) to
                "收藏 · 回收站 ${trash.size} 首",
        )
        for (chunk in stats.chunked(if (m.isTablet) 4 else 2)) {
            Row(horizontalArrangement = Arrangement.spacedBy(m.gap)) {
                for ((value, label) in chunk) {
                    BigStat(value, label, Modifier.weight(1f), metrics = m)
                }
            }
        }

        if (m.isWide) {
            Row(
                horizontalArrangement = Arrangement.spacedBy(m.gap),
                verticalAlignment = Alignment.Top,
            ) {
                nowPlayingCard(Modifier.weight(1.2f))
                workshopCard(Modifier.weight(1f))
            }
        } else {
            nowPlayingCard(Modifier.fillMaxWidth())
        }

        // 近期曲目横滑封面条（封面随宽档放大）
        if (strip.isNotEmpty()) {
            PanelHeader(
                "02",
                if (recent.isNotEmpty()) "近期曲目" else "曲库精选",
                metrics = m,
            )
            LazyRow(horizontalArrangement = Arrangement.spacedBy(m.gap)) {
                itemsIndexed(strip, key = { _, track -> track.id }) { _, track ->
                    val title = displayTitles[track.id] ?: track.title
                    val stripInteraction = remember(track.id) {
                        MutableInteractionSource()
                    }
                    val stripScale = rememberPressScale(stripInteraction)
                    Column(
                        Modifier.width(m.strip)
                            .graphicsLayer {
                                scaleX = stripScale; scaleY = stripScale
                            }
                            .clickable(
                                interactionSource = stripInteraction,
                                indication = null,
                            ) {
                                playOrToggle(library, track, tracks)
                                onOpenWindow(Win2Kind.TRANSPORT)
                            },
                    ) {
                        Box(
                            Modifier.size(m.strip).clip(Ui2.CardRadius),
                        ) {
                            TrackCover(track, Modifier.fillMaxSize())
                            if (current?.id == track.id) {
                                Box(
                                    Modifier.align(Alignment.BottomStart)
                                        .fillMaxWidth()
                                        .background(Ui2.Scrim)
                                        .padding(
                                            horizontal = 10.dp, vertical = 5.dp,
                                        ),
                                ) {
                                    Text(
                                        if (playerState.isPlaying) {
                                            "播放中"
                                        } else {
                                            "已暂停"
                                        },
                                        color = Color.White,
                                        fontSize = (m.subSp.value - 1f).sp,
                                        fontWeight = FontWeight.Bold,
                                    )
                                }
                            }
                        }
                        Spacer(Modifier.height(8.dp))
                        Text(
                            title,
                            color = Win.TextMain,
                            fontSize = (m.titleSp.value - 2f).sp,
                            fontWeight = FontWeight.SemiBold,
                            maxLines = 1, overflow = TextOverflow.Ellipsis,
                        )
                        Text(
                            track.subtitleFor(title),
                            color = Win.TextDim,
                            fontSize = (m.subSp.value - 1f).sp,
                            maxLines = 1, overflow = TextOverflow.Ellipsis,
                        )
                    }
                }
            }
        }

        if (!m.isWide) {
            workshopCard(Modifier.fillMaxWidth())
        }

        // 快捷入口：窄窗 2x2，平板四项一行；全部真跳转。
        PanelHeader("03", "快捷入口", metrics = m)
        val tiles = listOf(
            Triple("MIDI 编辑器", "", Win2Kind.EDITOR),
            Triple("回收站与同步", "", Win2Kind.SETTINGS),
            Triple("设置", "", Win2Kind.SETTINGS),
            Triple("诊断与关于", "", Win2Kind.ABOUT),
        )
        for (chunk in tiles.chunked(if (m.isTablet) 4 else 2)) {
            Row(horizontalArrangement = Arrangement.spacedBy(m.gap)) {
                for ((title, subtitle, kind) in chunk) {
                    BentoTile(
                        title, subtitle, Modifier.weight(1f), metrics = m,
                    ) { onOpenWindow(kind) }
                }
            }
        }
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            val ghostModifier =
                if (m.isTablet) Modifier.weight(1f) else Modifier
            Ui2GhostButton("搜索与音色", modifier = ghostModifier) {
                onOpenWindow(Win2Kind.SEARCH)
            }
            Ui2GhostButton("音色", modifier = ghostModifier) {
                onOpenWindow(Win2Kind.SOUND)
            }
            Ui2GhostButton("使用说明", modifier = ghostModifier) {
                onOpenWindow(Win2Kind.HELP)
            }
        }
    }
    }
}

// ---------------------------------------------------------------------
// 走带
// ---------------------------------------------------------------------

@Composable
@OptIn(ExperimentalLayoutApi::class)
internal fun Ui2TransportPanel(onGoLibrary: () -> Unit) {
    val playerState by CorePlayer.state.collectAsState()
    val flowPosition by CorePlayer.positionFlow.collectAsState()
    val track = playerState.currentTrack
    if (track == null) {
        Ui2EmptyPanel("未打开曲目", onGoLibrary)
        return
    }

    var dragPosition by remember(track.id) {
        mutableStateOf<Float?>(null)
    }
    var status by remember(track.id) { mutableStateOf("") }
    val duration = playerState.duration.coerceAtLeast(0.0)
    val position = (dragPosition?.toDouble() ?: flowPosition)
        .coerceIn(0.0, maxOf(duration, 0.0))
    val parsed = playerState.parsed
    val title = playerState.currentDisplayTitle
        ?: CoreLibrary.stripHashPrefix(track.title)
        ?: parsed?.title?.let { CoreLibrary.stripHashPrefix(it) }
        ?: "未命名曲目"
    val coverSignature = remember(track.id, parsed) {
        if (parsed != null) {
            CoreCoverEngine.signature(track.id, parsed)
        } else {
            syntheticSignature(track)
        }
    }
    val lyrics = parsed?.lyrics ?: emptyList()
    val currentLyricIndex = remember(lyrics, position) {
        lyrics.indexOfLast { it.time <= position }
    }
    val currentLyric = lyrics.getOrNull(currentLyricIndex)
    val nextLyric = lyrics.getOrNull(currentLyricIndex + 1)

    BoxWithConstraints(Modifier.fillMaxSize()) {
    val m = panelMetrics(maxWidth, maxHeight)
    // 大封面 + 压字（黑罩保白字对比），高度随宽档放大。
    val coverCard: @Composable () -> Unit = {
        Box(
            Modifier.fillMaxWidth()
                .height(
                    when {
                        m.isWide -> 320.dp
                        m.isTablet -> 260.dp
                        else -> 190.dp
                    },
                )
                .clip(Ui2.CardRadius),
        ) {
            if (!Ui2OverrideCover(
                    CoreCoverStore.trackKey(track.id),
                    Modifier.fillMaxSize(),
                )
            ) {
                CoreCoverArt(coverSignature, Modifier.fillMaxSize())
            }
            Column(
                Modifier.align(Alignment.BottomStart)
                    .fillMaxWidth()
                    .background(
                        Brush.verticalGradient(
                            listOf(Color.Transparent, Ui2.Scrim),
                        ),
                    )
                    .padding(if (m.isTablet) 20.dp else 16.dp),
            ) {
                Text(
                    title,
                    color = Color.White,
                    fontSize = (m.titleSp.value + 5f).sp,
                    fontWeight = FontWeight.Bold,
                    maxLines = 1, overflow = TextOverflow.Ellipsis,
                )
                Spacer(Modifier.height(8.dp))
                Text(
                    buildString {
                        append(track.subtitleFor(title))
                        append(" · ")
                        append(
                            when (playerState.soundMode) {
                                SoundMode.NOTEBLOCK -> "音符盒"
                                SoundMode.REAL -> playerState.soundFontName
                            },
                        )
                        if (playerState.queue.isNotEmpty() &&
                            playerState.queueIndex >= 0
                        ) {
                            append(
                                " · 队列 ${playerState.queueIndex + 1}" +
                                    "/${playerState.queue.size}",
                            )
                        }
                    },
                    color = Color.White.copy(alpha = 0.88f),
                    fontSize = m.subSp,
                    maxLines = 1, overflow = TextOverflow.Ellipsis,
                )
            }
            if (playerState.isPreparing ||
                playerState.soundFontLoading
            ) {
                Box(
                    Modifier.align(Alignment.TopEnd)
                        .padding(12.dp)
                        .clip(Ui2.Capsule)
                        .background(Ui2.Scrim)
                        .padding(horizontal = 12.dp, vertical = 6.dp),
                ) {
                    Text(
                        if (playerState.soundFontLoading) {
                            "音色加载中…"
                        } else {
                            "准备中…"
                        },
                        color = Color.White, fontSize = m.subSp,
                        fontWeight = FontWeight.Bold,
                    )
                }
            }
        }
    }
    // 歌词行（当前行 + 下一行）
    val lyricCard: @Composable () -> Unit = {
        AnimatedVisibility(
            visible = currentLyric != null,
            enter = expandVertically(
                Ui2Motion.Expand, expandFrom = Alignment.Top,
            ) + fadeIn(Ui2Motion.FadeIn),
            exit = shrinkVertically(
                Ui2Motion.Shrink, shrinkTowards = Alignment.Top,
            ) + fadeOut(Ui2Motion.FadeOut),
        ) {
            Ui2Card(Modifier.fillMaxWidth()) {
                AnimatedContent(
                    targetState = currentLyric?.text ?: "",
                    transitionSpec = {
                        (fadeIn(tween(200)) + slideInVertically(
                            tween(260, easing = FastOutSlowInEasing),
                        ) { it / 3 }) togetherWith
                            (fadeOut(tween(150)) + slideOutVertically(
                                tween(200, easing = FastOutSlowInEasing),
                            ) { -it / 3 })
                    },
                    label = "lyricLine",
                ) { line ->
                    Text(
                        line,
                        color = Win.TextMain,
                        fontSize = (m.titleSp.value + 1f).sp,
                        fontWeight = FontWeight.SemiBold,
                        maxLines = 2,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
                if (nextLyric != null) {
                    Spacer(Modifier.height(4.dp))
                    Text(
                        nextLyric.text,
                        color = Win.TextDim, fontSize = m.bodySp,
                        maxLines = 1, overflow = TextOverflow.Ellipsis,
                    )
                }
            }
        }
    }
    // 进度拖拽 seek + AB 循环
    val progressCard: @Composable () -> Unit = {
        Ui2Card(Modifier.fillMaxWidth()) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(
                    coreFormatTime(position),
                    color = Win.TextMain, fontSize = m.bodySp,
                    fontWeight = FontWeight.SemiBold,
                )
                Spacer(Modifier.weight(1f))
                Text(
                    coreFormatTime(duration),
                    color = Win.TextDim, fontSize = m.bodySp,
                )
            }
            Slider(
                value = position.toFloat(),
                onValueChange = { dragPosition = it },
                onValueChangeFinished = {
                    dragPosition?.let { CorePlayer.seekTo(it.toDouble()) }
                    dragPosition = null
                },
                valueRange = 0f..duration.toFloat().coerceAtLeast(0.01f),
                enabled = duration > 0,
                colors = SliderDefaults.colors(
                    thumbColor = Color.White,
                    activeTrackColor = Color(0xFF22A8C7),
                    inactiveTrackColor = Win.ButtonBg,
                ),
            )
            val abStart = playerState.abStart
            val abEnd = playerState.abEnd
            if (abStart != null || abEnd != null) {
                Text(
                    buildString {
                        append("AB 循环：")
                        append(abStart?.let { "A ${coreFormatTime(it)}" } ?: "A 未设")
                        append(" → ")
                        append(abEnd?.let { "B ${coreFormatTime(it)}" } ?: "B 未设")
                    },
                    color = Win.AccentBright, fontSize = m.subSp,
                    fontWeight = FontWeight.SemiBold,
                )
                Spacer(Modifier.height(8.dp))
            }
            FlowRow(
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Ui2Chip("设 A 点", selected = abStart != null) {
                    CorePlayer.setAbStart()
                    status = "A 点 ${coreFormatTime(CorePlayer.positionNow())}，再设 B 点"
                }
                Ui2Chip("设 B 点", selected = abEnd != null) {
                    CorePlayer.setAbEnd()
                    status = if (CorePlayer.state.value.abEnd != null) {
                        "AB 循环已生效"
                    } else {
                        "先设 A 点，进度越过 A 点再设 B"
                    }
                }
                Ui2GhostButton(
                    "清除 AB",
                    enabled = abStart != null || abEnd != null,
                ) {
                    CorePlayer.clearAb()
                    status = "AB 循环已清除"
                }
            }
        }
        Ui2StatusLine(status)
    }
    // 播放控制
    val controls: @Composable () -> Unit = {
        Row(
            Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Ui2GhostButton(
                "上一首",
                enabled = playerState.queue.isNotEmpty(),
                modifier = Modifier.weight(1f),
            ) { CorePlayer.previous() }
            Ui2PrimaryButton(
                if (playerState.isPlaying) "暂停" else "播放",
                modifier = Modifier.weight(1.4f),
            ) { CorePlayer.togglePlay() }
            Ui2GhostButton(
                "下一首",
                enabled = playerState.queue.isNotEmpty(),
                modifier = Modifier.weight(1f),
            ) { CorePlayer.next() }
        }
        if (playerState.queue.isEmpty()) {
            Text(
                "不在队列里，从曲库点播。",
                color = Win.TextDim, fontSize = m.subSp,
            )
        }
    }
    // 变速 / 移调 / 循环
    val tweakCard: @Composable () -> Unit = {
        Ui2Card(Modifier.fillMaxWidth()) {
            Text(
                "变速",
                color = Win.TextMain, fontSize = (m.titleSp.value - 1f).sp,
                fontWeight = FontWeight.SemiBold,
            )
            Spacer(Modifier.height(8.dp))
            FlowRow(
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                for (speed in CorePlayer.speeds) {
                    Ui2Chip(
                        formatRate(speed),
                        selected = abs(playerState.rate - speed) < 0.001f,
                    ) { CorePlayer.setRate(speed) }
                }
            }
            Spacer(Modifier.height(16.dp))
            Row(verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f)) {
                    Text(
                        "移调",
                        color = Win.TextMain,
                        fontSize = (m.titleSp.value - 1f).sp,
                        fontWeight = FontWeight.SemiBold,
                    )
                }
                Ui2GhostButton(
                    "−",
                    enabled = playerState.transpose > -12,
                ) { CorePlayer.setTranspose(playerState.transpose - 1) }
                Spacer(Modifier.width(8.dp))
                Ui2Chip(
                    "${playerState.transpose}",
                    selected = playerState.transpose != 0,
                ) { CorePlayer.setTranspose(0) }
                Spacer(Modifier.width(8.dp))
                Ui2GhostButton(
                    "+",
                    enabled = playerState.transpose < 12,
                ) { CorePlayer.setTranspose(playerState.transpose + 1) }
            }
            Spacer(Modifier.height(16.dp))
            Row(verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f)) {
                    Text(
                        "循环模式",
                        color = Win.TextMain,
                        fontSize = (m.titleSp.value - 1f).sp,
                        fontWeight = FontWeight.SemiBold,
                    )
                }
                Ui2Chip(
                    when (playerState.repeatMode) {
                        RepeatMode.LIST -> "列表循环"
                        RepeatMode.ONE -> "单曲循环"
                        RepeatMode.SHUFFLE -> "随机播放"
                    },
                    selected = true,
                ) { CorePlayer.cycleRepeatMode() }
            }
        }
    }
    val footer: @Composable () -> Unit = {
        playerState.errorMessage?.let { error ->
            Row(verticalAlignment = Alignment.CenterVertically) {
                Box(Modifier.weight(1f)) {
                    Ui2StatusLine(error, isError = true)
                }
                Spacer(Modifier.width(8.dp))
                Ui2GhostButton("知道了") { CorePlayer.clearError() }
            }
        }
        Ui2GhostButton("去曲库选一首") { onGoLibrary() }
    }
    when {
        // >=1040 三栏：封面歌词 | 进度控制 | 变速移调循环
        m.isWide -> Row(
            Modifier.fillMaxSize().padding(m.pad),
            horizontalArrangement = Arrangement.spacedBy(m.gap),
        ) {
            Column(
                Modifier.weight(1f).fillMaxHeight()
                    .verticalScroll(rememberScrollState()),
                verticalArrangement = Arrangement.spacedBy(m.gap),
            ) {
                coverCard()
                lyricCard()
            }
            Column(
                Modifier.weight(1.1f).fillMaxHeight()
                    .verticalScroll(rememberScrollState()),
                verticalArrangement = Arrangement.spacedBy(m.gap),
            ) {
                progressCard()
                controls()
            }
            Column(
                Modifier.weight(1f).fillMaxHeight()
                    .verticalScroll(rememberScrollState()),
                verticalArrangement = Arrangement.spacedBy(m.gap),
            ) {
                tweakCard()
                footer()
            }
        }
        // 720–1039 双栏：左封面歌词，右进度/控制/练习
        m.isTablet -> Row(
            Modifier.fillMaxSize().padding(m.pad),
            horizontalArrangement = Arrangement.spacedBy(m.gap),
        ) {
            Column(
                Modifier.weight(1f).fillMaxHeight()
                    .verticalScroll(rememberScrollState()),
                verticalArrangement = Arrangement.spacedBy(m.gap),
            ) {
                coverCard()
                lyricCard()
            }
            Column(
                Modifier.weight(1.15f).fillMaxHeight()
                    .verticalScroll(rememberScrollState()),
                verticalArrangement = Arrangement.spacedBy(m.gap),
            ) {
                progressCard()
                controls()
                tweakCard()
                footer()
            }
        }
        // 窄窗单列：原顺序不挤
        else -> Column(
            Modifier.fillMaxSize()
                .verticalScroll(rememberScrollState())
                .padding(m.pad),
            verticalArrangement = Arrangement.spacedBy(m.gap),
        ) {
            coverCard()
            lyricCard()
            progressCard()
            controls()
            tweakCard()
            footer()
        }
    }
    }
}

// ---------------------------------------------------------------------
// 关于 / 许可证 / 使用说明
// ---------------------------------------------------------------------

@Composable
private fun DocSection(
    number: String,
    title: String,
    body: String,
    modifier: Modifier = Modifier.fillMaxWidth(),
    metrics: PanelMetrics = NarrowMetrics,
) {
    Ui2Card(modifier) {
        PanelHeader(number, title, metrics = metrics)
        Spacer(Modifier.height(8.dp))
        Text(
            body, color = Win.TextDim, fontSize = metrics.bodySp,
            lineHeight = (metrics.bodySp.value + 7f).sp,
        )
    }
}

/** 文档卡片按宽档分栏：窄窗单列、720 双栏、1040 三栏。 */
@Composable
private fun DocCardGrid(
    metrics: PanelMetrics,
    cards: List<@Composable (Modifier) -> Unit>,
) {
    for (chunk in cards.chunked(metrics.columns)) {
        Row(
            horizontalArrangement = Arrangement.spacedBy(metrics.gap),
            verticalAlignment = Alignment.Top,
        ) {
            for (card in chunk) {
                card(Modifier.weight(1f))
            }
            repeat(metrics.columns - chunk.size) {
                Spacer(Modifier.weight(1f))
            }
        }
    }
}

@Composable
internal fun Ui2AboutPanel() {
    val context = LocalContext.current
    // app/build.gradle.kts 未开启 buildConfig，版本走 PackageManager
    val versionText = remember(context) {
        runCatching {
            val info = context.packageManager.getPackageInfo(
                context.packageName, 0,
            )
            val code = PackageInfoCompat.getLongVersionCode(info)
            "版本 ${info.versionName ?: "未知"}（构建 $code）"
        }.getOrElse { "版本信息读取失败" }
    }

    BoxWithConstraints(Modifier.fillMaxSize()) {
    val m = panelMetrics(maxWidth, maxHeight)
    Column(
        Modifier.fillMaxSize()
            .verticalScroll(rememberScrollState())
            .padding(m.pad),
        verticalArrangement = Arrangement.spacedBy(m.gap),
    ) {
        Ui2Card(Modifier.fillMaxWidth()) {
            Text(
                "MC音乐工坊",
                color = Win.TextMain,
                fontSize = (m.titleSp.value + 7f).sp,
                fontWeight = FontWeight.Bold,
            )
            Spacer(Modifier.height(4.dp))
            Text(
                versionText,
                color = Win.TextDim, fontSize = 13.sp,
            )
            Spacer(Modifier.height(10.dp))
            Text(
                "把 MIDI 变成基岩版命令方块音乐，也能直接播放。",
                color = Win.TextDim, fontSize = 13.sp, lineHeight = 20.sp,
            )
        }
        DocCardGrid(m, listOf(
            { mod -> DocSection(
            "02", "主要功能",
            "· 播放：移调、变速、AB 循环、每轨静音/独奏/音量、歌词、后台播放\n" +
                "· 音色：音符盒自研合成；真实乐器随包 TimGM6mb，" +
                "GeneralUser GS / FluidR3 Mono 大库按需下载，可导入自定义 .sf2\n" +
                "· 编辑：钢琴卷帘改音高/时值/位置，导出新 MIDI 入库\n" +
                "· 工坊：命令方块塔模拟、3D 漫游，导出 .mcworld、" +
                "平坦地图、.mcstructure 与存档副本\n" +
                "· 同步：曲库同步包 JSON 双端互导，收藏/播放记忆按时间合并",
            modifier = mod, metrics = m,
        ) },
            { mod -> DocSection(
            "03", "数据与隐私",
            "曲库、收藏、播放记忆与下载的音色库都保存在本机应用目录，" +
                "删除的曲目先进回收站可恢复。大音色库从 GitHub Release " +
                "附件按需下载并校验 SHA-256，下载后离线可用。" +
                "你导入的 MIDI 版权归原作者。",
            modifier = mod, metrics = m,
        ) },
            { mod -> DocSection(
            "04", "声明",
            "本项目为非官方同人工具，未使用 Mojang / Microsoft / 网易的" +
                "原版采样、贴图或代码，与 Mojang、Microsoft、网易无隶属" +
                "或背书关系。Minecraft 为 Mojang / Microsoft 的商标。" +
                "导出的存档与结构文件供你在自己拥有的游戏副本中使用。" +
                "第三方组件与许可证见「许可证」窗口。",
            modifier = mod, metrics = m,
        ) },
        ))
    }
    }
}

@Composable
internal fun Ui2LicensePanel() {
    BoxWithConstraints(Modifier.fillMaxSize()) {
    val m = panelMetrics(maxWidth, maxHeight)
    Column(
        Modifier.fillMaxSize()
            .verticalScroll(rememberScrollState())
            .padding(m.pad),
        verticalArrangement = Arrangement.spacedBy(m.gap),
    ) {
        DocCardGrid(m, listOf(
            { mod -> DocSection(
            "02", "GeneralUser GS 音色库",
            "作者：S. Christian Collins，版本 v2.0.3" +
                "（GeneralUser-GS.sf2，32,319,396 字节）。不随包附带，" +
                "App 内按需下载并校验 SHA-256。\n" +
                "许可证：GeneralUser GS License v2.0，可不受限制地用于" +
                "个人或商业音乐创作及软件项目，也可修改音色库或其打包" +
                "方式。作者同时说明：部分采样来自互联网自由音色库，" +
                "无法百分之百确认每个采样的最初来源，但据其所知不来自" +
                "商业音色库或采样 CD。完整文本见 GeneralUser-GS-LICENSE.txt。",
            modifier = mod, metrics = m,
        ) },
            { mod -> DocSection(
            "03", "FluidR3 Mono GM 音色库",
            "作者：Frank Wen（Fluid R3），单声道转换 Michael Cowgill。" +
                "源自 MuseScore 2.1 的 FluidR3Mono_GM.sf3，解码为未压缩 " +
                "SF2 后按需下载（79,518,842 字节），采样率上限 " +
                "22050 Hz，除格式转换外不作其他修改。\n" +
                "许可证：MIT；复制或再分发须保留版权与许可声明，" +
                "完整文本见 FluidR3Mono-LICENSE.txt。",
            modifier = mod, metrics = m,
        ) },
            { mod -> DocSection(
            "04", "TimGM6mb 音色库",
            "作者：Tim Brechbill（2004）、David Bolton（2010），" +
                "版本 1.3（TimGM6mb.sf2，5,969,788 字节），随包附带，" +
                "是真实乐器模式的默认与回退音色库。\n" +
                "许可证：GPL-2（未修改的数据文件，源码即 Debian 源码包 " +
                "timgm6mb-soundfont_1.3.orig.tar.gz）。",
            modifier = mod, metrics = m,
        ) },
            { mod -> DocSection(
            "05", "TinySoundFont 合成引擎",
            "作者：Bernhard Schelling（基于 Steve Folta 的 SFZero），" +
                "版本 v0.9，单头文件 tsf.h，负责 SF2 音色库的合成发声。\n\n" +
                "LICENSE (MIT)\n" +
                "Copyright (C) 2017-2025 Bernhard Schelling\n" +
                "Based on SFZero, Copyright (C) 2012 Steve Folta\n\n" +
                "Permission is hereby granted, free of charge, to any person " +
                "obtaining a copy of this software and associated documentation " +
                "files (the \"Software\"), to deal in the Software without " +
                "restriction, including without limitation the rights to use, " +
                "copy, modify, merge, publish, distribute, sublicense, and/or " +
                "sell copies of the Software, and to permit persons to whom the " +
                "Software is furnished to do so, subject to the following " +
                "conditions: The above copyright notice and this permission " +
                "notice shall be included in all copies or substantial portions " +
                "of the Software.\n\n" +
                "THE SOFTWARE IS PROVIDED \"AS IS\", WITHOUT WARRANTY OF ANY " +
                "KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE " +
                "WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR " +
                "PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR " +
                "COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER " +
                "LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR " +
                "OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE " +
                "SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.",
            modifier = mod, metrics = m,
        ) },
            { mod -> DocSection(
            "06", "音符盒合成与原创内容",
            "音符盒音色由本项目程序合成，不含 Mojang、Microsoft 或" +
                "网易的原版采样、贴图、模型或代码。本项目原创代码、" +
                "界面、文档、图标与合成配方版权归作者及贡献者所有；" +
                "仓库未另行声明的内容，不因公开可见而自动授予复制、" +
                "修改、再分发或商业使用许可，文件内单独声明优先。",
            modifier = mod, metrics = m,
        ) },
            { mod -> DocSection(
            "07", "AndroidX / Compose / Material",
            "AndroidX Core 1.13.0、Activity Compose 1.9.3、" +
                "Jetpack Compose BOM 2024.12.01（含 UI、Material 3、" +
                "Material Icons Extended），权利归 The Android Open " +
                "Source Project 及相应贡献者。\n许可证：Apache " +
                "License 2.0；再分发须保留版权、专利、商标与归属声明，" +
                "并按要求标明修改。全文：apache.org/licenses/LICENSE-2.0",
            modifier = mod, metrics = m,
        ) },
            { mod -> DocSection(
            "08", "Kotlin 与协程库",
            "Kotlin / Compose 编译插件 2.1.0、" +
                "kotlinx-coroutines-android 1.9.0，权利归 JetBrains " +
                "及相应贡献者。\n许可证：Apache License 2.0。" +
                "全文：apache.org/licenses/LICENSE-2.0",
            modifier = mod, metrics = m,
        ) },
            { mod -> DocSection(
            "09", "商标与非官方声明",
            "Minecraft 为 Mojang / Microsoft 的商标，网易名称与标识" +
                "归网易及相应权利人所有。本项目为非官方同人工具，与 " +
                "Mojang、Microsoft、网易无隶属、合作、赞助或背书关系；" +
                "提及游戏名称仅说明兼容用途。导出的存档与结构供你在" +
                "自己合法拥有的游戏副本中使用，并应遵守游戏协议与服务器规则。",
            modifier = mod, metrics = m,
        ) },
            { mod -> DocSection(
            "10", "你的文件与免责声明",
            "你导入的 MIDI、SoundFont、图片与存档版权归各自原作者，" +
                "导入、转换或导出不转移版权；请只处理你有权使用的文件。" +
                "由受保护乐曲转换出的命令、结构或存档仍可能受原作品" +
                "权利约束。本项目与第三方组件按各自许可证以「现状」" +
                "提供，不作适销性、特定用途或不侵权保证；重要存档" +
                "注入或覆盖前请另行备份。",
            modifier = mod, metrics = m,
        ) },
        ))
    }
    }
}

@Composable
internal fun Ui2HelpPanel() {
    BoxWithConstraints(Modifier.fillMaxSize()) {
    val m = panelMetrics(maxWidth, maxHeight)
    Column(
        Modifier.fillMaxSize()
            .verticalScroll(rememberScrollState())
            .padding(m.pad),
        verticalArrangement = Arrangement.spacedBy(m.gap),
    ) {
        DocCardGrid(m, listOf(
            { mod -> DocSection(
            "02", "导入与播放",
            "在曲库或搜索窗点「导入 MIDI」选择 .mid / .midi 文件，" +
                "导入后点任意曲目即可播放，再点当前曲暂停/继续。" +
                "曲名按显示名呈现，哈希式文件名不会直接显示；" +
                "右侧 ☆ 收藏，删除先进回收站，可在设置中恢复。" +
                "播放进度会自动记断点，下次点播从断点续上。",
            modifier = mod, metrics = m,
        ) },
            { mod -> DocSection(
            "03", "走带：进度与练习",
            "拖动进度条跳转；「设 A 点 / 设 B 点」圈定一段 AB 循环" +
                "反复练（B 至少比 A 晚 0.2 秒），「清除 AB」取消。" +
                "变速 0.5×–1.5× 播放中立即生效；移调 ±12 半音" +
                "（鼓通道不移），点中间数字回原调；循环模式在" +
                "列表循环 / 单曲循环 / 随机播放之间切换。" +
                "曲目带歌词时，当前歌词行会实时显示。",
            modifier = mod, metrics = m,
        ) },
            { mod -> DocSection(
            "04", "音色：音符盒与真实乐器",
            "音色窗切换发声模式：音符盒是 MC 风格自研合成；" +
                "真实乐器用 SF2 音色库，随包 TimGM6mb 开箱可用，" +
                "GeneralUser GS（约 32 MB）与 FluidR3 Mono（约 80 MB）" +
                "在列表里按需下载，支持断点续传与校验，下载后离线可用，" +
                "也可删除下载释放空间。点「导入 .sf2」可加入自己的音色库；" +
                "只支持 .sf2，SF3 / DLS 不支持。选用音色库会自动切到" +
                "真实乐器模式。",
            modifier = mod, metrics = m,
        ) },
            { mod -> DocSection(
            "05", "搜索、中控台与窗口",
            "搜索窗按曲名过滤曲库，音色段可直接选用/下载音色库。" +
                "中控台汇总曲数、音符总数与近期曲目，点封面播放并" +
                "打开走带，通栏与 2×2 入口直达工坊、编辑器、" +
                "回收站与同步、设置与诊断。每个功能都是独立窗口，" +
                "可拖动、缩放、最小化，从 Dock 再次打开。",
            modifier = mod, metrics = m,
        ) },
            { mod -> DocSection(
            "06", "MC 工坊导出",
            "先在曲库打开要转换的曲目，再进 MC 工坊：选择语法" +
                "（网易版旧语法 / 国际版新语法）与导出形式" +
                "（.mcworld、平坦地图、.mcstructure、存档副本），" +
                "导出前可用命令方块塔模拟与 3D 漫游先验有没有声，" +
                "确认无误再导出到游戏。",
            modifier = mod, metrics = m,
        ) },
            { mod -> DocSection(
            "07", "常见问题",
            "· 没声音：先确认走带在播放，再看音色窗模式；真实乐器" +
                "选中的大库若未下载会回退随包 TimGM6mb 并给出提示。\n" +
                "· 大库下载失败：进度已保留，联网后点「重试下载」断点续传；" +
                "空间不足时先删不用的下载库。\n" +
                "· 上一首/下一首灰色：当前曲不在队列里，从曲库或搜索" +
                "列表点播即可带上队列。\n" +
                "· 误删曲目：删除只是移入回收站，在设置的回收站里恢复。",
            modifier = mod, metrics = m,
        ) },
        ))
    }
    }
}
