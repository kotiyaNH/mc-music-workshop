package ci.kz.kotiya.midiplayer.ui2

import androidx.core.content.pm.PackageInfoCompat
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.EnterTransition
import androidx.compose.animation.ExitTransition
import androidx.compose.animation.fadeIn
import androidx.compose.animation.core.spring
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
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.GridItemSpan
import androidx.compose.foundation.lazy.grid.items as gridItems
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.Text
import android.content.Context
import ci.kz.kotiya.midiplayer.workshop.McPlaysoundScan
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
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
import androidx.compose.ui.layout.layout
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.TextUnit
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import ci.kz.kotiya.midiplayer.RepeatMode
import ci.kz.kotiya.midiplayer.SoundFontEntry
import ci.kz.kotiya.midiplayer.SoundMode
import ci.kz.kotiya.midiplayer.Ui2AccentStore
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
import ci.kz.kotiya.midiplayer.ui2.shell.LocalPhoneForm
import ci.kz.kotiya.midiplayer.ui2.shell.LocalWin2Manager
import ci.kz.kotiya.midiplayer.ui2.shell.rememberWindowLazyGridState
import ci.kz.kotiya.midiplayer.ui2.shell.rememberWindowScrollState
import ci.kz.kotiya.midiplayer.ui2.shell.ShellTokens
import ci.kz.kotiya.midiplayer.ui2.shell.Win2Kind
import java.util.Locale
import kotlin.math.abs
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.collections.immutable.persistentListOf
import kotlinx.coroutines.withContext
import ui.feice.mochi.basic.MochiBadge
import ui.feice.mochi.theme.MochiDefaults
import ui.feice.mochi.basic.MochiButton
import ui.feice.mochi.basic.MochiButtonDefaults
import ui.feice.mochi.basic.MochiButtonStyle
import ui.feice.mochi.basic.MochiConfirmationDialog
import ui.feice.mochi.basic.MochiDialog
import ui.feice.mochi.basic.MochiDialogAction
import ui.feice.mochi.basic.MochiDialogActionRole
import ui.feice.mochi.basic.MochiDialogTextField
import ui.feice.mochi.basic.MochiDropdownDefaults
import ui.feice.mochi.basic.MochiEmptyState
import ui.feice.mochi.basic.MochiIconButton
import ui.feice.mochi.basic.MochiIconDropdown
import ui.feice.mochi.basic.MochiItem
import ui.feice.mochi.basic.MochiSearchBar
import ui.feice.mochi.basic.MochiSurface
import ui.feice.mochi.basic.MochiWavyProgressBar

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
// <700dp 单列；700–1039dp 双栏；>=1040dp 三栏。双列
// 还需窗高 >=480 且非手机形态：手机横屏宽过线但高矮，
// 不进平板档（形态认壳层 LocalPhoneForm 同一判定源）。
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
 * 手机自适应：宽高双档。横屏手机宽≥700 但高很矮，
 * 只看宽会吃平板档把内容挤没；矮高时按容器实高
 * 反推降封面/大卡/条带高，字号不降（字体缩放另算）。
 */
private fun panelMetrics(
    width: Dp,
    height: Dp = Dp.Infinity,
    phoneForm: Boolean = false,
): PanelMetrics {
    val byWidth = panelMetricsByWidth(width)
    val base = if (
        byWidth.columns >= 2 && (phoneForm || height < 480.dp)
    ) {
        byWidth.copy(columns = 1)
    } else {
        byWidth
    }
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
        featuredW = 168.dp, featuredH = 148.dp, strip = 148.dp,
    )
    width >= 700.dp -> PanelMetrics(
        columns = 2, pad = 24.dp, gap = 16.dp, cover = 64.dp,
        titleSp = 16.sp, bodySp = 14.sp, subSp = 13.sp,
        headerSp = 18.sp, statSp = 34.sp,
        featuredW = 148.dp, featuredH = 132.dp, strip = 132.dp,
    )
    else -> PanelMetrics(
        columns = 1, pad = 24.dp, gap = 16.dp, cover = 56.dp,
        titleSp = 15.sp, bodySp = 13.sp, subSp = 12.sp,
        headerSp = 16.sp, statSp = 30.sp,
        featuredW = 132.dp, featuredH = 120.dp, strip = 116.dp,
    )
}

private val NarrowMetrics: PanelMetrics get() = panelMetrics(0.dp)

/**
 * 曲库/搜索列表避让口径（单份，不双叠）：手机单页由
 * ShellRoot 给 BottomSafeInset（Dock 56+底距 16+呼吸 8
 * =80），平板窗口底边贴 Dock 安全线（WindowBottomInset），
 * 面板内再加一整份 Dock 高就是双重避让、白占一截屏。
 * 故面板骨架只留左右页边+顶部 8（TopBarGap 档）、底部不垫，滚动内容
 * 靠 contentPadding 补顶部 4（与骨架 8 合成 12，筛选栏
 * 不压首卡）与底部 16 呼吸（末卡滚到底与 Dock/任务栏
 * 之间恒有呼吸，横竖屏/窄宽窗同口径）。
 */
private val PanelListContentPadding = PaddingValues(
    top = 4.dp, bottom = 16.dp,
)

private fun Modifier.panelScaffoldPadding(
    metrics: PanelMetrics,
): Modifier = padding(
    start = metrics.pad, end = metrics.pad,
    top = ShellTokens.TopBarGap,
)

/**
 * 横滑条全出血：抵消父级页边距铺到窗边，内容靠
 * LazyRow contentPadding 留首尾边距，滚动时卡片从
 * 窗边进出、不贴边裁切（配合边缘渐隐罩）。
 */
private fun Modifier.fullBleed(pad: Dp): Modifier = layout {
    measurable, constraints ->
    val padPx = pad.roundToPx()
    val placeable = measurable.measure(
        constraints.copy(
            maxWidth = constraints.maxWidth + padPx * 2,
        ),
    )
    layout(constraints.maxWidth, placeable.height) {
        placeable.place(-padPx, 0)
    }
}

/** 横滑边缘渐隐罩：底色随深浅（DisplayBg），无指针不挡滑。 */
@Composable
private fun EdgeFade(modifier: Modifier, fromStart: Boolean) {
    Box(
        modifier.background(
            Brush.horizontalGradient(
                if (fromStart) {
                    listOf(Win.DisplayBg, Color.Transparent)
                } else {
                    listOf(Color.Transparent, Win.DisplayBg)
                },
            ),
        ),
    )
}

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
            modifier.clip(Ui2InnerShape),
        )
    ) {
        return
    }
    val signature = remember(track.id, track.noteCount) {
        syntheticSignature(track)
    }
    CoreCoverArt(signature, modifier.clip(Ui2InnerShape))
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

/**
 * 搜索框：MochiSearchBar 换芯（高 48 与筛选分段同档）。
 * 放大镜/清除钮/聚焦取消钮由库给；清除与取消都走同一
 * onQueryChange("")，查询语义不变。metrics 保留兼容调用方。
 */
@Composable
private fun SearchField(
    query: String,
    placeholder: String,
    metrics: PanelMetrics = NarrowMetrics,
    onQueryChange: (String) -> Unit,
) {
    MochiSearchBar(
        query = query,
        onQueryChange = onQueryChange,
        modifier = Modifier.fillMaxWidth()
            .semantics { contentDescription = placeholder },
        placeholder = placeholder,
        cancelText = "取消搜索",
        height = 48.dp,
    )
}

/**
 * 曲目行图标圆钮：MochiIconButton 换芯，视觉圆 44dp
 * （最小热区），外层 44x48 占位；选中底/字走
 * MochiDefaults 同源，按压放大/高光/触感由库给。
 */
@Composable
private fun TrackRowIconButton(
    glyph: String,
    description: String,
    selected: Boolean,
    onClick: () -> Unit,
) {
    val style = MochiButtonStyle.Glass
    // 外层本身可点，44x48 热区名实相符（旧版只撑尺寸，
    // 点内芯外空白无反应）；内芯点击子级消费不双触发。
    Box(
        Modifier.size(width = 44.dp, height = 48.dp)
            .clickable(
                interactionSource = remember {
                    MutableInteractionSource()
                },
                indication = null,
                role = Role.Button,
            ) { onClick() }
            .semantics(mergeDescendants = true) {
                contentDescription = description
                stateDescription =
                    if (selected) "已选中" else "未选中"
            },
        contentAlignment = Alignment.Center,
    ) {
        MochiIconButton(
            onClick = onClick,
            modifier = Modifier.semantics(mergeDescendants = true) {
                contentDescription = description
                stateDescription = if (selected) "已选中" else "未选中"
            },
            style = style,
            colors = MochiButtonDefaults.colors(style).copy(
                container = if (selected) {
                    Win.Accent.copy(alpha = 0.32f)
                } else {
                    Win.GlassFill
                },
                content = Win.TextMain,
                outline = Win.GlassHighlight,
            ),
            size = 44.dp,
        ) {
            // 收藏星标状态切换交叉淡入，不硬切
            val motionGlyph = ui2MotionEnabled()
            AnimatedContent(
                targetState = glyph,
                transitionSpec = {
                    if (motionGlyph) {
                        fadeIn(tween(160)) togetherWith
                            fadeOut(tween(120))
                    } else {
                        EnterTransition.None togetherWith
                            ExitTransition.None
                    }
                },
                label = "trackRowGlyph",
            ) { currentGlyph ->
            Text(
                currentGlyph,
                color = if (selected) {
                    MochiDefaults.selectedContent(false)
                } else {
                    Win.TextMain
                },
                fontSize = 15.sp,
                fontWeight = FontWeight.Bold,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
            }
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
    // 每首歌折叠管理（27.8.25）
    var manageExpanded by rememberSaveable(
        key = "win-library-manage-" + track.id,
    ) {
        mutableStateOf(false)
    }
    val manageContext = LocalContext.current
    var bucketLineCap by remember {
        mutableStateOf(Ui2SplitModeStore.loadCap(manageContext))
    }
    var bucketSplitMode by remember {
        mutableStateOf(Ui2SplitModeStore.loadMode(manageContext))
    }
    // 指令名单源 = prefs「trackCommand:<id>」（与
    // 工坊同一键）：无键=未设置，输入框预填净化名
    // 只是示意，实际生成走默认名（净化名+内容
    // 哈希）；有键且非空=自定义名原样生成；有键
    // 且为空=已清空走默认名。提示必须分清三态，
    // 不能把预填净化名说成实际播放指令。
    fun storedTrackCommand(): String? = runCatching {
        manageContext.getSharedPreferences(
            "workshop", Context.MODE_PRIVATE,
        ).getString("trackCommand:" + track.id, null)
    }.getOrNull()
    val initialStoredCommand = remember(track.id) {
        storedTrackCommand()
    }
    var commandStored by remember(track.id) {
        mutableStateOf(initialStoredCommand != null)
    }
    var commandDraft by rememberSaveable(
        key = "win-library-command-" + track.id,
    ) {
        mutableStateOf(
            initialStoredCommand
                ?: McPlaysoundScan.sanitizeOutputName(
                    displayTitle, "playsound",
                ),
        )
    }
    // 展开管理时重读 prefs：工坊里改过名（或曲名
    // 改了默认净化名变了）回曲库不拿旧草稿冒充；
    // 未落盘的不合法草稿展开时丢弃，以 prefs 为准
    LaunchedEffect(manageExpanded) {
        if (manageExpanded) {
            val stored = storedTrackCommand()
            commandStored = stored != null
            commandDraft = stored
                ?: McPlaysoundScan.sanitizeOutputName(
                    displayTitle, "playsound",
                )
        }
    }
    if (coverPickerOpen) {
        Ui2CoverPickerDialog(
            title = displayTitle,
            scopeKey = CoreCoverStore.trackKey(track.id),
            onDismiss = { coverPickerOpen = false },
        )
    }
    val fill = when {
        // 当前曲：强一档实卡（非 mono 浅暖/深暖黑，
        // mono 强灰 333333/E0E0E0），不再蓝灰底
        isCurrent -> Ui2AccentStore.monoOr(
            if (Win.isDark) {
                Color(0xFF33291F).copy(alpha = Ui2WallpaperStore.glassAlpha(0.96f))
            } else {
                Color(0xFFEDE2D3).copy(alpha = Ui2WallpaperStore.glassAlpha(0.96f))
            },
            Ui2AccentStore.monoCardStrong(Win.isDark)
                .copy(alpha = Ui2WallpaperStore.glassAlpha(0.96f)),
        )
        else -> Ui2.CardFill
    }
    // 曲目行整卡：MochiSurface 按压高光+焦点环（原 Ui2Card
    // 裸 clickable 无反馈）；顶部高光渐变与卡内边距原样保留，
    // 行内收藏/菜单钮各自消费点击不触发整行。
    MochiSurface(
        modifier = modifier.fillMaxWidth(),
        shape = Ui2CardShape,
        color = fill,
        contentColor = Win.TextMain,
        onClick = onPlay,
    ) {
        Column(
            Modifier.padding(
                horizontal = ShellTokens.CardPadding,
                vertical = 12.dp,
            ),
        ) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            // 长按封面直接换封面（菜单里也有入口）
            Box(
                Modifier.combinedClickable(
                    onClick = { onPlay() },
                    onLongClick = { coverPickerOpen = true },
                ).semantics(mergeDescendants = true) {
                    contentDescription =
                        "播放，长按换封面"
                },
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
                            "打开失败，点按重试，" +
                                track.subtitleFor(displayTitle)
                        isCurrent && isLoading ->
                            "音色加载中…，" +
                                track.subtitleFor(displayTitle)
                        isCurrent && isPlaying ->
                            "正在播放，" +
                                track.subtitleFor(displayTitle)
                        isCurrent ->
                            "已暂停，" +
                                track.subtitleFor(displayTitle)
                        else -> track.subtitleFor(displayTitle)
                    },
                    color = if (isCurrent) Win.AccentBright else Win.TextDim,
                    fontSize = metrics.subSp,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                )
            }
            // 两钮各 44 热区，Spacer 4 分隔
            Spacer(Modifier.width(4.dp))
            TrackRowIconButton(
                glyph = if (isFavorite) "★" else "☆",
                description = if (isFavorite) "取消收藏" else "收藏",
                selected = isFavorite,
            ) { onToggleFavorite() }
            // 更多操作菜单恒显（更换封面入口）：MochiIconDropdown
            // 换芯，圆钮 44dp 与收藏钮同宽（最小热区）、菜单右对齐，
            // 按住滑选/松手选中；项与回调与旧 DropdownMenu 一一对应，
            // 删除为 destructive 红字。长按卡片不另加 ContextMenu：
            // 封面长按已是换封面入口，避免双手势冲突与内容双组合。
            run {
                Spacer(Modifier.width(4.dp))
                var menuOpen by remember { mutableStateOf(false) }
                val menuActions = buildList<Pair<String, () -> Unit>> {
                    // 管理展开收进菜单：删每卡常驻「管理这首歌」
                    // 整行（约 40dp/卡），功能不丢、入口只一份
                    add(
                        (if (manageExpanded) "收起管理" else "管理这首歌") to
                            { manageExpanded = !manageExpanded },
                    )
                    add("更换封面" to { coverPickerOpen = true })
                    if (onRename != null) add("改名" to onRename)
                    if (onDelete != null) add("删除" to onDelete)
                }
                Box(
                    Modifier.size(width = 44.dp, height = 48.dp),
                    contentAlignment = Alignment.Center,
                ) {
                    MochiIconDropdown(
                        expanded = menuOpen,
                        onExpandedChange = { menuOpen = it },
                        items = persistentListOf(
                            *menuActions.map { (label, _) ->
                                MochiItem(
                                    label,
                                    destructive = label == "删除",
                                )
                            }.toTypedArray(),
                        ),
                        onItemClick = { index ->
                            menuActions.getOrNull(index)?.second?.invoke()
                        },
                        modifier = Modifier.semantics(
                            mergeDescendants = true,
                        ) {
                            contentDescription = "更多操作"
                        },
                        colors = MochiDropdownDefaults.iconDropdownColors(
                            buttonColor = Ui2.CardFillSoft,
                            buttonContentColor = Win.TextMain,
                            panelColor = Ui2.CardFill,
                        ),
                        size = 44.dp,
                    ) {
                        // 纯文本不嵌套点击（下拉钮本身消费点按；
                        // 展开管理走本菜单「管理这首歌」项）。
                        // 浅色 CardFillSoft 上白点不可见，改
                        // Win.TextMain 双模式可读。
                        Text(
                            "···",
                            color = Win.TextMain,
                            fontSize = 16.sp,
                            fontWeight = FontWeight.Bold,
                            maxLines = 1,
                        )
                    }
                }
            }
        }
        if (manageExpanded) {
            // 指令校验：允许空（已清空持久化，生成用
            // 默认名）；重名只查已落盘的自定义名——
            // 未设置时预填的净化名实际生成带内容哈希，
            // 与别曲已存名相同也不重名，不误报
            val commandError = when {
                commandDraft.isBlank() -> null
                McPlaysoundScan.customCommandNameError(
                    commandDraft,
                ) != null -> McPlaysoundScan
                    .customCommandNameError(commandDraft)
                !commandStored -> null
                else -> {
                    val prefs = manageContext
                        .getSharedPreferences(
                            "workshop", Context.MODE_PRIVATE,
                        )
                    val duplicate = prefs.all.entries.any {
                        (key, value) ->
                        key.startsWith("trackCommand:") &&
                            key != "trackCommand:" + track.id &&
                            value == commandDraft
                    }
                    if (duplicate) {
                        "指令名与其它曲目重名" +
                            "（/function $commandDraft），" +
                            "先改名再生成/注入。"
                    } else {
                        null
                    }
                }
            }
            Column(
                Modifier.fillMaxWidth()
                    .padding(top = 8.dp),
            ) {
                Row {
                    if (onRename != null) {
                        DuetTextButton(text = "改曲名", color = Win.AccentBright) { onRename() }
                    }
                    DuetTextButton(text = if (isFavorite) "取消收藏" else "收藏", color = Win.AccentBright) { onToggleFavorite() }
                    if (onDelete != null) {
                        DuetTextButton(text = "删除", color = Win.Danger) { onDelete() }
                    }
                }
                MochiDialogTextField(
                    value = commandDraft,
                    onValueChange = { value ->
                        commandDraft = value
                        // 允许删空并持久化空状态（键存在
                        // 且为空=已清空，无键=未设置显
                        // 默认）；生成时空走默认函数名
                        if (value.isBlank() ||
                            McPlaysoundScan
                                .customCommandNameError(
                                    value,
                                ) == null
                        ) {
                            manageContext
                                .getSharedPreferences(
                                    "workshop",
                                    Context.MODE_PRIVATE,
                                ).edit().putString(
                                    "trackCommand:" +
                                        track.id,
                                    value,
                                ).apply()
                            commandStored = true
                        }
                    },
                    placeholder = "自定义指令名",
                )
                Text(
                    // 提示名与实际生成一致：未设置/已
                    // 清空生成默认名（净化名+内容哈希，
                    // 哈希以工坊预览/回执为准）；已存
                    // 自定义名才原样生成
                    commandError ?: when {
                        commandDraft.isBlank() ->
                            "已清空，生成时用默认函数名 " +
                                "/function " +
                                McPlaysoundScan
                                    .sanitizeOutputName(
                                        displayTitle,
                                        "playsound",
                                    ) + "_内容哈希（防同名）"
                        !commandStored ->
                            "未设置自定义名，生成时用" +
                                "默认函数名 /function " +
                                McPlaysoundScan
                                    .sanitizeOutputName(
                                        displayTitle,
                                        "playsound",
                                    ) +
                                "_内容哈希（防同名）；" +
                                "改名填入后原样生成"
                        else ->
                            "将原样生成 " +
                                "/function $commandDraft"
                    },
                    color = if (commandError == null) {
                        Win.TextDim
                    } else {
                        Win.Danger
                    },
                    fontSize = 12.sp,
                )
                Ui2SplitModePicker(
                    noteCount = track.noteCount,
                    durationTicks =
                        (track.duration * 20).toInt(),
                    mode = bucketSplitMode,
                    cap = bucketLineCap,
                    ink = Win.TextMain,
                    dim = Win.TextDim,
                    warn = Win.Danger,
                    fieldFill = Ui2.CardFillSoft,
                    onSelect = { mode, cap ->
                        bucketSplitMode = mode
                        bucketLineCap = cap
                        Ui2SplitModeStore.save(
                            manageContext, mode, cap,
                        )
                    },
                    onEffectiveCap = { cap ->
                        bucketLineCap = cap
                        Ui2SplitModeStore.saveEffectiveCap(
                            manageContext, cap,
                        )
                    },
                )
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
    var renameText by rememberSaveable(key = "win-library-rename") {
        mutableStateOf("")
    }

    var query by rememberSaveable(key = "win-library-query") {
        mutableStateOf("")
    }
    // 全部 / 收藏 / 最近
    var filter by rememberSaveable(key = "win-library-filter") {
        mutableStateOf("all")
    }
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

    val phoneForm = LocalPhoneForm.current
    BoxWithConstraints(Modifier.fillMaxSize()) {
    val panelWidth = maxWidth
    val panelHeight = maxHeight
    val m = panelMetrics(panelWidth, maxHeight, phoneForm)
    Column(
        Modifier.fillMaxSize().panelScaffoldPadding(m),
        // 手机模块化：顶栏模块与内容模块间卡间档 16；
        // 平板窗保持 8
        verticalArrangement = Arrangement.spacedBy(
            if (phoneForm) ShellTokens.Gap else 8.dp,
        ),
    ) {
        // 顶栏拆掉重做（无卡无胶囊套层）：窄窗恒两行——
        // 第一行搜索框+导入，第二行筛选分段+其余入口横滑；
        // >=1040 宽窗并一行。计数只在分段标签出现一次，
        // 行尾不再重复「N 首」。
        val filterChips: @Composable () -> Unit = {
            // 窄窗横滑不裁：筛选+回收站+入口+走带超宽时可滑到
            Row(
                Modifier.scrollEdgeFadeHorizontal(),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                // Mochi 分段：高 48，果冻滑块/拖尾/滑选触感；
                // 回收站是动作钮不进分段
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
                    val winManager = LocalWin2Manager.current
                    MochiActionChip("回收站 ${trash.size}") {
                        // 锚点落文件分类（回收站所在），
                        // 与普通开设置区分
                        if (winManager != null) {
                            winManager.openSettings("files")
                        } else {
                            onOpenWindow(Win2Kind.SETTINGS)
                        }
                    }
                }
                headerActions()
                MochiGhostButton("走带") {
                    onOpenWindow(Win2Kind.TRANSPORT)
                }
                if (isLoading) {
                    Text(
                        "正在扫描…",
                        color = Win.TextDim, fontSize = m.subSp,
                        maxLines = 1,
                    )
                }
            }
        }
        if (panelWidth >= 1040.dp) {
            Row(
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Box(Modifier.weight(1f)) {
                    SearchField(query, "搜索曲名…", metrics = m) {
                        query = it
                    }
                }
                filterChips()
                MochiPrimaryButton("导入 MIDI") { onImportMidi() }
            }
        } else {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Row(
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Box(Modifier.weight(1f)) {
                        SearchField(query, "搜索曲名…", metrics = m) {
                            query = it
                        }
                    }
                    MochiPrimaryButton("导入 MIDI") { onImportMidi() }
                }
                filterChips()
            }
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
                ExtraLoadingState("正在扫描曲库…")
            }
            tracks.isEmpty() -> {
                Column(
                    Modifier.fillMaxWidth(),
                    horizontalAlignment = Alignment.CenterHorizontally,
                ) {
                    ExtraEmptyState("曲库是空的，先导入 MIDI")
                    // 导入入口只留顶栏一份，空态不再重复
                }
            }
            filtered.isEmpty() -> {
                Column(
                    Modifier.fillMaxWidth(),
                    horizontalAlignment = Alignment.CenterHorizontally,
                ) {
                    ExtraEmptyState(
                        if (query.isNotBlank()) {
                            "没有找到「${query.trim()}」"
                        } else if (filter == "fav") {
                            "还没有收藏"
                        } else {
                            "还没有最近播放"
                        },
                        when {
                            query.isNotBlank() -> "换个关键词试试。"
                            filter == "fav" -> "点曲目右侧的 ☆ 收藏。"
                            else -> "播一首就会出现在这里。"
                        },
                    )
                    Spacer(Modifier.height(16.dp))
                    // 只给与当前状态不重叠的恢复动作：纯搜索
                    // 无结果只清搜索，纯筛选无结果只看全部，
                    // 两者叠加才两颗都给（语义不同）。
                    Row {
                        if (query.isNotBlank()) {
                            Ui2PrimaryButton("清除搜索") { query = "" }
                            if (filter != "all") {
                                Spacer(Modifier.width(8.dp))
                            }
                        }
                        if (filter != "all") {
                            Ui2GhostButton("看全部曲目") {
                                filter = "all"
                                query = ""
                            }
                        }
                    }
                }
            }
            else -> {
                ScrollFadeLazyVerticalGrid(
                    state = rememberWindowLazyGridState(
                        "win-library-grid",
                    ),
                    // 列数按最小格宽自适应：格太窄自动减列，
                    // 不再固定三列把标题挤没
                    columns = GridCells.Adaptive(300.dp),
                    modifier = Modifier.weight(1f).fillMaxWidth(),
                    contentPadding = PanelListContentPadding,
                    horizontalArrangement = Arrangement.spacedBy(m.gap),
                    verticalArrangement = Arrangement.spacedBy(m.gap),
                ) {
                    // 精选大卡只在高度够时出现：矮窗/横屏手机
                    // 直接进列表（精选曲目本就在列表里，不丢）
                    if (
                        query.isBlank() && filter == "all" &&
                        featured.size > 1 && panelHeight >= 480.dp
                    ) {
                        if (phoneForm) {
                            item(
                                key = "module-featured",
                                span = { GridItemSpan(maxLineSpan) },
                            ) {
                                PhoneModuleHeader("精选")
                            }
                        }
                        item(
                            key = "featured",
                            span = { GridItemSpan(maxLineSpan) },
                        ) {
                            // 精选横滑：首尾边距+边缘渐隐，
                            // 卡片不贴边裁切
                            Box(Modifier.fillMaxWidth()) {
                            ScrollFadeLazyRow(
                                horizontalArrangement =
                                    Arrangement.spacedBy(m.gap),
                                contentPadding = PaddingValues(
                                    horizontal = 4.dp,
                                ),
                            ) {
                                items(featured, key = { "feat-${it.id}" }) { track ->
                                    val title = displayTitles[track.id] ?: track.title
                                    // 精选卡：MochiSurface 按压高光换芯，
                                    // 删自绘 rememberPressScale 缩放。
                                    MochiSurface(
                                        modifier = Modifier.size(
                                            width = m.featuredW,
                                            height = m.featuredH,
                                        ),
                                        shape = Ui2CardShape,
                                        color = Color.Transparent,
                                        contentColor = Color.White,
                                        onClick = {
                                            playOrToggle(library, track, tracks)
                                        },
                                    ) {
                                    Box(Modifier.fillMaxSize()) {
                                        TrackCover(track, Modifier.fillMaxSize())
                                        Column(
                                            Modifier.align(Alignment.BottomStart)
                                                .fillMaxWidth()
                                                .background(
                                                    Brush.verticalGradient(
                                                        // 封面渐变压暗到 72%：
                                                        // 白字压亮封面保对比
                                                        0f to Color.Black
                                                            .copy(alpha = 0.55f),
                                                        0.45f to Color.Black
                                                            .copy(alpha = 0.62f),
                                                        1f to Color.Black
                                                            .copy(alpha = 0.72f),
                                                    ),
                                                )
                                                .padding(12.dp),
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
                                            Spacer(Modifier.height(4.dp))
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
                                            // 状态胶囊：MochiBadge（原自绘
                                            // clip+background+padding）
                                            MochiBadge(
                                                text = when {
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
                                                modifier = Modifier
                                                    .align(Alignment.TopEnd)
                                                    .padding(8.dp),
                                                color = Ui2.Scrim,
                                                contentColor = Color.White,
                                            )
                                        }
                                    }
                                    }
                                }
                            }
                            EdgeFade(
                                Modifier.align(Alignment.CenterStart)
                                    .width(24.dp).fillMaxHeight(),
                                fromStart = true,
                            )
                            EdgeFade(
                                Modifier.align(Alignment.CenterEnd)
                                    .width(24.dp).fillMaxHeight(),
                                fromStart = false,
                            )
                            }
                        }
                    }
                    if (phoneForm) {
                        item(
                            key = "module-tracks",
                            span = { GridItemSpan(maxLineSpan) },
                        ) {
                            PhoneModuleHeader(
                                when (filter) {
                                    "fav" -> "收藏曲目"
                                    "recent" -> "最近播放"
                                    else -> "全部曲目"
                                },
                            )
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
    // 重命名真改文件名（renameFile，收藏/记忆/别名随迁）。
    // MochiDialog 换芯（玻璃卡+胶囊动作钮+
    // MochiDialogTextField 自动聚焦）。动作与旧版一一对应：
    // 保存显示名（主）/ 重命名文件 / 清除别名（有别名时）/ 取消。
    // 库语义：点动作先执行 onClick 再调 onDismissRequest 关闭，
    // 故重命名文件点击后对话框即关、IO 完成后状态行报结果
    // （旧版等 IO 完才关）；名称为空时「重命名文件」禁用，
    // 不再靠状态行报错。点外面关闭与旧 Dialog 一致。
    // 条件组合：入场动画有、退场动画无（关闭即移除组合）。
    renameTarget?.let { target ->
        MochiDialog(
            visible = true,
            onDismissRequest = { renameTarget = null },
            title = "改名",
            message = "原文件：${target.file.name}" +
                if (playerState.currentTrack?.id == target.id) {
                    "（正在播放，改名不中断播放）"
                } else {
                    ""
                },
            dismissOnOutsideTap = true,
            actions = persistentListOf(
                *buildList {
                    add(
                        MochiDialogAction(
                            label = "保存显示名",
                            role = MochiDialogActionRole.Primary,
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
                        },
                    )
                    add(
                        MochiDialogAction(
                            label = "重命名文件",
                            enabled = renameText.isNotBlank(),
                        ) {
                            val name = renameText.trim()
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
                            }
                        },
                    )
                    if (target.id in aliases) {
                        add(
                            MochiDialogAction(label = "清除别名") {
                                library.setDisplayAlias(target.id, null)
                                status = "已清除显示名别名，恢复默认名"
                            },
                        )
                    }
                    add(
                        MochiDialogAction(
                            label = "取消",
                            role = MochiDialogActionRole.Cancel,
                        ),
                    )
                }.toTypedArray(),
            ),
        ) {
            MochiDialogTextField(
                value = renameText,
                onValueChange = { renameText = it.take(120) },
                placeholder = "输入新名称",
                keyboardOptions = KeyboardOptions(
                    imeAction = ImeAction.Done,
                ),
            )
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
    // 搜索窗音色段把「当前音色库+导入」并进顶栏两行内，
    // 列表不再自带第三层头；音色窗保持原头（默认 true）
    showHeader: Boolean = true,
) {
    // 调用方按面板宽档传列数；密度档与列数对齐（1/2/3 列）。
    val m = panelMetrics(
        when {
            columns >= 3 -> 1040.dp
            columns == 2 -> 700.dp
            else -> 0.dp
        },
    )
    val playerState by CorePlayer.state.collectAsState()
    val scope = rememberCoroutineScope()
    var status by remember { mutableStateOf("") }
    var confirmDeleteId by remember { mutableStateOf<String?>(null) }

    if (!CorePlayer.isInitialized) {
        Column(modifier, verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Ui2StatusLine("音色库还没准备好，稍后再看。", isError = true)
            if (showHeader) {
                Ui2PrimaryButton("导入 .sf2 音色库") {
                    onImportSoundFont()
                }
            }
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
        if (showHeader) {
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
            } else {
                // 无总量：不定波浪进度，不再只有一行文字
                MochiWavyProgressBar(
                    progress = null,
                    modifier = Modifier.fillMaxWidth().semantics {
                        contentDescription = "正在导入「$name」"
                    },
                    color = Win.Accent,
                    trackColor = Win.TextDim.copy(alpha = 0.45f),
                )
            }
        }
        // 空状态不组合：spacedBy 会给零高行两侧各垫一份 gap
        if (status.isNotBlank()) Ui2StatusLine(status)

        if (entries.isEmpty()) {
            ExtraLoadingState("音色库列表加载中…")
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
                    Ui2AccentStore.monoOr(
                        if (Win.isDark) {
                            Color(0xFF33291F)
                                .copy(alpha = Ui2WallpaperStore.glassAlpha(0.96f))
                        } else {
                            Color(0xFFEDE2D3)
                                .copy(alpha = Ui2WallpaperStore.glassAlpha(0.96f))
                        },
                        Ui2AccentStore
                            .monoCardStrong(Win.isDark)
                            .copy(alpha = Ui2WallpaperStore.glassAlpha(0.96f)),
                    )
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
                            color = if (inUse) Win.Accent else Win.TextDim,
                            fontSize = m.subSp,
                            maxLines = 1, overflow = TextOverflow.Ellipsis,
                        )
                    }
                    Spacer(Modifier.width(8.dp))
                    when {
                        // 状态 chip 转 MochiBadge：只表状态不再
                        // 冒充可点（进度在卡下方明示）
                        downloading -> MochiBadge(
                            text = "下载中",
                            color = Ui2.Accent.copy(alpha = 0.20f),
                            contentColor = Win.AccentBadgeText,
                        )
                        entry.isDownloadable && !entry.isDownloaded ->
                            Ui2PrimaryButton(
                                if (download?.error != null) "重试下载" else "下载",
                            ) {
                                status = ""
                                store.download(entry)
                            }
                        inUse -> MochiBadge(
                            text = "使用中",
                            color = Ui2.Accent.copy(alpha = 0.20f),
                            contentColor = Win.AccentBadgeText,
                        )
                        else -> Ui2PrimaryButton("选用") {
                            status = ""
                            confirmDeleteId = null
                            CorePlayer.selectSoundFont(entry)
                        }
                    }
                    if (canDelete && !downloading) {
                        Spacer(Modifier.width(8.dp))
                        // 删除确认走 MochiConfirmationDialog
                        // （原两步「再点一次」退役）
                        Ui2GhostButton("删除", danger = true) {
                            confirmDeleteId = entry.id
                        }
                    }
                }
                if (downloading) {
                    Spacer(Modifier.height(8.dp))
                    val progress = download?.progress ?: -1f
                    if (progress >= 0f) {
                        ProgressBar(progress)
                        Spacer(Modifier.height(4.dp))
                        Text(
                            "下载中 ${(progress * 100).toInt()}%",
                            color = Win.TextDim, fontSize = 12.sp,
                        )
                    } else {
                        MochiWavyProgressBar(
                            progress = null,
                            modifier = Modifier.fillMaxWidth()
                                .semantics {
                                    contentDescription = "下载中"
                                },
                            color = Win.Accent,
                            trackColor = Win.TextDim.copy(alpha = 0.45f),
                        )
                        Spacer(Modifier.height(4.dp))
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
    // 音色删除确认：危险红字/点外取消，确认逻辑与原两步
    // 一致（正用先切回随包库再删，见 deleteEntry）；库先
    // 执行 onClick 再回调 onDismissRequest 关框。
    val confirmEntry = entries.firstOrNull { it.id == confirmDeleteId }
    MochiConfirmationDialog(
        visible = confirmEntry != null,
        onDismissRequest = { confirmDeleteId = null },
        title = "确认删除音色库？",
        message = if (confirmEntry?.isDownloadable == true) {
            "将删掉「${confirmEntry.shortName}」的下载文件" +
                "（${confirmEntry.sizeLabel}），需要时可重新下载。"
        } else {
            "将删掉导入的「${confirmEntry?.shortName ?: ""}」，" +
                "删后需重新导入 .sf2。"
        },
        actions = persistentListOf(
            MochiDialogAction(
                label = "确认删除",
                role = MochiDialogActionRole.Destructive,
                onClick = { confirmEntry?.let { deleteEntry(it) } },
            ),
            MochiDialogAction(
                label = "取消",
                role = MochiDialogActionRole.Cancel,
            ),
        ),
    )
}

/** 空态：MochiEmptyState 居中，动作钮由调用方排在下方。 */
@Composable
private fun ExtraEmptyState(title: String, message: String? = null) {
    MochiEmptyState(
        title = title,
        message = message,
        modifier = Modifier.fillMaxWidth().semantics {
            contentDescription =
                if (message.isNullOrBlank()) title else "$title。$message"
        },
    )
}

/** 加载态：MochiEmptyState + 不定波浪进度（无总量时扫过）。 */
@Composable
private fun ExtraLoadingState(title: String, message: String? = null) {
    Column(
        Modifier.fillMaxWidth(),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        ExtraEmptyState(title, message)
        Spacer(Modifier.height(8.dp))
        MochiWavyProgressBar(
            progress = null,
            modifier = Modifier.fillMaxWidth(0.6f).semantics {
                contentDescription = title
            },
            color = Win.Accent,
            trackColor = Win.TextDim.copy(alpha = 0.45f),
        )
    }
}

/** 下载/导入进度：MochiWavyProgressBar 换芯，值域 0..1 不变。 */
@Composable
private fun ProgressBar(fraction: Float) {
    MochiWavyProgressBar(
        progress = fraction.coerceIn(0f, 1f),
        modifier = Modifier.fillMaxWidth()
            .semantics {
                contentDescription =
                    "进度 ${(fraction.coerceIn(0f, 1f) * 100).toInt()}%"
            },
        color = Win.Accent,
        trackColor = Win.TextDim.copy(alpha = 0.45f),
    )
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
    var segment by rememberSaveable(key = "win-search-segment") {
        mutableStateOf(0)
    }
    var query by rememberSaveable(key = "win-search-query") {
        mutableStateOf("")
    }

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

    val phoneForm = LocalPhoneForm.current
    BoxWithConstraints(Modifier.fillMaxSize()) {
    // 先捕获：进 Row 后 maxWidth 隐式接收者被遮蔽
    val panelMaxWidth = maxWidth
    val m = panelMetrics(panelMaxWidth, maxHeight, phoneForm)
    Column(
        Modifier.fillMaxSize().panelScaffoldPadding(m),
        // 手机模块化：顶栏两行与内容模块间统一
        // 卡间档 16（顶栏仍恒两行，不加第三行）
        verticalArrangement = Arrangement.spacedBy(
            if (phoneForm) ShellTokens.Gap else 8.dp,
        ),
    ) {
        // 顶栏拆掉重做（无卡、无胶囊套层）：窄窗恒两行——
        // 第一行搜索框+必要动作，第二行分段+计数/入口；
        // >=700 宽窗并一行（手机形态恒两行）。音色段的「当前音色库+导入 .sf2」
        // 并进这两行，列表不再自带第三层头。计数只出现
        // 一次，分段标签与搜索占位不再同义重复。
        val segmentControl: @Composable () -> Unit = {
            MochiFilterSegmented(
                labels = listOf("曲目", "音色库"),
                selectedIndex = segment,
                onSelect = { segment = it },
            )
        }
        val searchBox: @Composable (Modifier) -> Unit = { boxModifier ->
            Box(boxModifier) {
                SearchField(query, "搜索曲名…", metrics = m) {
                    query = it
                }
            }
        }
        val resultCount: @Composable () -> Unit = {
            Text(
                if (isLoading && tracks.isEmpty()) {
                    "正在扫描…"
                } else {
                    "${results.size} 首"
                },
                color = Win.TextDim, fontSize = m.subSp,
                maxLines = 1,
            )
        }
        val currentSoundFont: @Composable (Modifier) -> Unit =
            { textModifier ->
                Text(
                    "当前音色库 · " + playerState.soundFontName +
                        if (playerState.soundFontLoading) {
                            "（加载中…）"
                        } else {
                            ""
                        },
                    color = Win.TextMain, fontSize = m.bodySp,
                    fontWeight = FontWeight.SemiBold,
                    maxLines = 1, overflow = TextOverflow.Ellipsis,
                    modifier = textModifier,
                )
            }
        if (panelMaxWidth >= 700.dp && !phoneForm) {
            Row(
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                if (segment == 0) {
                    searchBox(Modifier.weight(1f))
                    segmentControl()
                    resultCount()
                    Ui2GhostButton("导入 MIDI") { onImportMidi() }
                } else {
                    segmentControl()
                    currentSoundFont(Modifier.weight(1f))
                    Ui2PrimaryButton("导入 .sf2") {
                        onImportSoundFont()
                    }
                    Ui2GhostButton("打开音色窗") {
                        onOpenWindow(Win2Kind.SOUND)
                    }
                }
            }
        } else {
            Row(
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                if (segment == 0) {
                    searchBox(Modifier.weight(1f))
                    Ui2GhostButton("导入 MIDI") { onImportMidi() }
                } else {
                    currentSoundFont(Modifier.weight(1f))
                    Ui2PrimaryButton("导入 .sf2") {
                        onImportSoundFont()
                    }
                }
            }
            Row(
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                segmentControl()
                Spacer(Modifier.weight(1f))
                if (segment == 0) {
                    resultCount()
                } else {
                    Ui2GhostButton("打开音色窗") {
                        onOpenWindow(Win2Kind.SOUND)
                    }
                }
            }
        }

        // 分段切换按 chip 左右位置横滑：去音色库向左进、
        // 回搜索向右进，内容不再瞬间互换。
        val motionSegment = ui2MotionEnabled()
        AnimatedContent(
            targetState = segment,
            modifier = Modifier.weight(1f).fillMaxWidth(),
            transitionSpec = {
                if (!motionSegment) {
                    EnterTransition.None togetherWith
                        ExitTransition.None
                } else {
                val dir = if (targetState > initialState) 1 else -1
                (fadeIn(tween(200)) + slideInHorizontally(
                    spring(dampingRatio = 0.9f, stiffness = 380f),
                ) { dir * it / 16 }) togetherWith
                    (fadeOut(tween(150)) + slideOutHorizontally(
                        spring(dampingRatio = 0.95f, stiffness = 520f),
                    ) { -dir * it / 16 })
                }
            },
            label = "searchSegment",
        ) { seg ->
        Column(
            Modifier.fillMaxSize(),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
        if (seg == 1) {
            Column(
                Modifier.weight(1f).fillMaxWidth()
                    .scrollEdgeFadeVertical(
                        rememberWindowScrollState(
                            "win-search-sound-scroll",
                        ),
                    )
                    // 与列表同口径：顶 4 不压筛选栏、底 16
                    // 呼吸（Dock 避让由壳层单份给，见
                    // PanelListContentPadding 注释）
                    .padding(top = 4.dp, bottom = 16.dp),
            ) {
                SoundFontList(
                    onImportSoundFont, Modifier.fillMaxWidth(),
                    columns = m.columns,
                    showHeader = false,
                )
            }
        } else {
            when {
                isLoading && tracks.isEmpty() -> {
                    ExtraLoadingState("正在扫描曲库…")
                }
                tracks.isEmpty() -> {
                    Column(
                        Modifier.fillMaxWidth(),
                        horizontalAlignment = Alignment.CenterHorizontally,
                    ) {
                        ExtraEmptyState("曲库是空的，先导入 MIDI")
                        // 导入入口只留顶栏一份，空态不再重复
                    }
                }
                results.isEmpty() -> {
                    Column(
                        Modifier.fillMaxWidth(),
                        horizontalAlignment = Alignment.CenterHorizontally,
                    ) {
                        ExtraEmptyState(
                            "没有找到「${query.trim()}」",
                            "换个关键词，或清除搜索。",
                        )
                        Spacer(Modifier.height(16.dp))
                        Ui2PrimaryButton("清除搜索") { query = "" }
                    }
                }
                else -> {
                    ScrollFadeLazyVerticalGrid(
                        state = rememberWindowLazyGridState(
                            "win-search-grid",
                        ),
                        // 列数按最小格宽自适应：格太窄自动减列，
                    // 不再固定三列把标题挤没
                    columns = GridCells.Adaptive(300.dp),
                        modifier = Modifier.weight(1f).fillMaxWidth(),
                        contentPadding = PanelListContentPadding,
                        horizontalArrangement =
                            Arrangement.spacedBy(m.gap),
                        verticalArrangement = Arrangement.spacedBy(m.gap),
                    ) {
                        if (phoneForm && query.isNotBlank()) {
                            item(
                                key = "module-results",
                                span = { GridItemSpan(maxLineSpan) },
                            ) {
                                PhoneModuleHeader("搜索结果")
                            }
                        }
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
        val m = panelMetrics(
            maxWidth, maxHeight, LocalPhoneForm.current,
        )
        // 发声模式卡：窄窗整列、平板左栏，共用同一份真接线。
        val modeCard: @Composable (Modifier) -> Unit = { cardModifier ->
            Ui2Card(cardModifier) {
                Text(
                    "发声模式",
                    color = Win.TextMain, fontSize = m.titleSp,
                    fontWeight = FontWeight.SemiBold,
                )
                Spacer(Modifier.height(8.dp))
                // 发声模式二选一：Mochi 分段，回调与旧 chip 一致
                MochiFilterSegmented(
                    labels = listOf("音符盒", "真实乐器"),
                    selectedIndex = if (
                        playerState.soundMode == SoundMode.REAL
                    ) {
                        1
                    } else {
                        0
                    },
                    onSelect = { index ->
                        CorePlayer.setSoundMode(
                            if (index == 1) {
                                SoundMode.REAL
                            } else {
                                SoundMode.NOTEBLOCK
                            },
                        )
                    },
                )
                if (playerState.soundFontLoading) {
                    Spacer(Modifier.height(8.dp))
                    Ui2StatusLine("正在加载音色库…")
                    Spacer(Modifier.height(8.dp))
                    MochiWavyProgressBar(
                        progress = null,
                        modifier = Modifier.fillMaxWidth().semantics {
                            contentDescription = "正在加载音色库"
                        },
                        color = Win.Accent,
                        trackColor = Win.TextDim.copy(alpha = 0.45f),
                    )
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
                    .scrollEdgeFadeVertical(
                        rememberWindowScrollState("win-sound-scroll"),
                    )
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
                        .scrollEdgeFadeVertical(
                            rememberWindowScrollState("win-sound-left"),
                        ),
                    verticalArrangement = Arrangement.spacedBy(m.gap),
                ) {
                    modeCard(Modifier.fillMaxWidth())
                    errorRow()
                }
                Column(
                    Modifier.weight(if (m.isWide) 2f else 1.15f)
                        .fillMaxHeight()
                        .scrollEdgeFadeVertical(
                            rememberWindowScrollState("win-sound-right"),
                        ),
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
    // 统计四卡：浅暖实卡 F3EDE3（CardFillSoft）/ 深色暖黑，
    // 不再近白卡+顶部渐变的灰褐感
    Ui2Card(modifier, fill = Ui2.CardFillSoft) {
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

/**
 * 快捷入口磁贴：Mochi 玻璃按钮换芯（圆角 28 与卡片档同、
 * 内边距 16），按压放大/高光由库给，不再自绘缩放。
 */
@Composable
private fun BentoTile(
    title: String,
    subtitle: String,
    modifier: Modifier = Modifier,
    metrics: PanelMetrics = NarrowMetrics,
    onClick: () -> Unit,
) {
    MochiButton(
        onClick = onClick,
        modifier = modifier.semantics(mergeDescendants = true) {
            contentDescription = if (subtitle.isBlank()) {
                title
            } else {
                "$title，$subtitle"
            }
        },
        style = MochiButtonStyle.Tonal,
        colors = MochiButtonDefaults.colors(MochiButtonStyle.Tonal).copy(
            // 快捷四卡同统计卡：浅暖实卡 / 深色暖黑
            container = Ui2.CardFillSoft,
            content = Win.TextMain,
            outline = Color.Transparent,
        ),
        cornerRadius = 28.dp,
        contentPadding = PaddingValues(16.dp),
        minHeight = 56.dp,
    ) {
        Column(Modifier.fillMaxWidth()) {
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

    val phoneForm = LocalPhoneForm.current
    BoxWithConstraints(Modifier.fillMaxSize()) {
    val m = panelMetrics(
            maxWidth, maxHeight, LocalPhoneForm.current,
        )
    // 正在播放卡：窄/双栏整行，>=1040 与工坊卡并排。
    val nowPlayingCard: @Composable (Modifier) -> Unit = { cardModifier ->
        Ui2Card(cardModifier) {
            if (current != null) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    TrackCover(current, Modifier.size(m.cover))
                    Spacer(Modifier.width(16.dp))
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
                                "，" + when (playerState.soundMode) {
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
                Spacer(Modifier.height(8.dp))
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
                        "点下方最近播放开始播放。"
                    },
                    color = Win.TextDim, fontSize = m.bodySp,
                )
                Spacer(Modifier.height(16.dp))
                Ui2PrimaryButton("打开曲库") { onOpenWindow(Win2Kind.LIBRARY) }
            }
        }
    }
    // 通栏进工坊卡（>=1040 与正在播放并排）
    val workshopCard: @Composable (Modifier) -> Unit = { cardModifier ->
        // 工坊卡整卡：MochiSurface 按压高光（原 Ui2Card 裸
        // clickable）；内边距与高光渐变原样，钮内点击自消费。
        MochiSurface(
            modifier = cardModifier,
            shape = Ui2CardShape,
            // 工坊卡：浅暖实卡 F3EDE3 / 深色暖黑，不再薄荷绿
            color = Ui2.CardFillSoft,
            contentColor = Win.TextMain,
            onClick = { onOpenWindow(Win2Kind.WORKSHOP) },
        ) {
            Column(Modifier.padding(ShellTokens.CardPadding)) {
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
                // 整卡可点进工坊，卡内不再叠一颗同义按钮
            }
            }
        }
    }
    Column(
        Modifier.fillMaxSize()
            .scrollEdgeFadeVertical(
                rememberWindowScrollState("win-control-scroll"),
            )
            .padding(m.pad),
        verticalArrangement = Arrangement.spacedBy(m.gap),
    ) {
        if (isLoading) {
            ExtraLoadingState("正在扫描曲库…")
        }

        // 手机模块序：正在播放 → 曲库概览 → 最近播放
        // → 工坊 → 快捷入口（平板序不变，统计在前）
        if (phoneForm) {
            nowPlayingCard(Modifier.fillMaxWidth())
        }

        // 统计区：收藏与回收站分开计，窄窗两列、平板五项一行。
        if (phoneForm) {
            PhoneModuleHeader("曲库概览")
        }
        val stats = listOf(
            formatCount(tracks.size.toLong()) to "曲目总数",
            formatCount(totalNotes) to "音符总数",
            (if (totalDuration >= 3600) {
                String.format(Locale.US, "%.1f 小时", totalDuration / 3600.0)
            } else {
                coreFormatTime(totalDuration)
            }) to "总时长",
            formatCount(favorites.size.toLong()) to "收藏",
            formatCount(trash.size.toLong()) to "回收站",
        )
        val statsCols = if (m.isTablet) 5 else 2
        for (chunk in stats.chunked(statsCols)) {
            Row(horizontalArrangement = Arrangement.spacedBy(m.gap)) {
                for ((value, label) in chunk) {
                    BigStat(value, label, Modifier.weight(1f), metrics = m)
                }
                // 末行不满列时占位，卡宽与上行一致不拉满
                repeat(statsCols - chunk.size) {
                    Spacer(Modifier.weight(1f))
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
        } else if (!phoneForm) {
            nowPlayingCard(Modifier.fillMaxWidth())
        }

        // 最近播放横滑封面条（封面随宽档放大）
        if (strip.isNotEmpty()) {
            PanelHeader(
                "02",
                "最近播放",
                metrics = m,
            )
            // 近期横滑全出血到窗边：首尾留页边距、
            // 双侧边缘渐隐，内容不贴边裁切
            Box(Modifier.fillMaxWidth().fullBleed(m.pad)) {
            ScrollFadeLazyRow(
                horizontalArrangement = Arrangement.spacedBy(m.gap),
                contentPadding = PaddingValues(horizontal = m.pad),
            ) {
                itemsIndexed(strip, key = { _, track -> track.id }) { _, track ->
                    val title = displayTitles[track.id] ?: track.title
                    // 近期条：MochiSurface 按压高光换芯，删自绘
                    // rememberPressScale 缩放与裸 clickable。
                    MochiSurface(
                        modifier = Modifier.width(m.strip),
                        shape = Ui2CardShape,
                        color = Color.Transparent,
                        contentColor = Win.TextMain,
                        onClick = {
                            playOrToggle(library, track, tracks)
                            onOpenWindow(Win2Kind.TRANSPORT)
                        },
                    ) {
                    Column(Modifier.fillMaxWidth()) {
                        Box(
                            Modifier.size(m.strip).clip(Ui2CardShape),
                        ) {
                            TrackCover(track, Modifier.fillMaxSize())
                            if (current?.id == track.id) {
                                MochiBadge(
                                    text = if (playerState.isPlaying) {
                                        "播放中"
                                    } else {
                                        "已暂停"
                                    },
                                    modifier = Modifier
                                        .align(Alignment.BottomStart)
                                        .padding(8.dp),
                                    color = Ui2.Scrim,
                                    contentColor = Color.White,
                                )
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
            EdgeFade(
                Modifier.align(Alignment.CenterStart)
                    .width(m.pad).fillMaxHeight(),
                fromStart = true,
            )
            EdgeFade(
                Modifier.align(Alignment.CenterEnd)
                    .width(m.pad).fillMaxHeight(),
                fromStart = false,
            )
            }
        }

        if (!m.isWide) {
            workshopCard(Modifier.fillMaxWidth())
        }

        // 快捷入口：窄窗 2x2，平板四项一行；全部真跳转。
        PanelHeader("03", "快捷入口", metrics = m)
        // 回收站与同步带锚点开设置文件分类，与「设置」
        // 普通开窗区分落点，不再同开一窗无区别；
        // 诊断入口直达诊断日志所在的关于分类语义，
        // 入口名与设置内「诊断日志」一致。
        val winManager = LocalWin2Manager.current
        val tiles = listOf(
            Triple("MIDI 编辑器", "", Win2Kind.EDITOR),
            Triple("回收站与同步", "", Win2Kind.SETTINGS),
            Triple("设置", "", Win2Kind.SETTINGS),
            Triple("诊断日志", "", Win2Kind.ABOUT),
        )
        for (chunk in tiles.chunked(if (m.isTablet) 4 else 2)) {
            Row(horizontalArrangement = Arrangement.spacedBy(m.gap)) {
                for ((title, subtitle, kind) in chunk) {
                    BentoTile(
                        title, subtitle, Modifier.weight(1f), metrics = m,
                    ) {
                        if (winManager != null &&
                            title == "回收站与同步"
                        ) {
                            winManager.openSettings("files")
                        } else if (winManager != null &&
                            title == "诊断日志"
                        ) {
                            // 诊断日志在设置「关于」分类，
                            // 锚点直达，不开无日志的关于窗
                            winManager.openSettings("about")
                        } else {
                            onOpenWindow(kind)
                        }
                    }
                }
            }
        }
        // 三幽灵钮（搜索与音色/音色/使用说明）已删：
        // 任务栏固定窗与开始菜单已有同入口，不重复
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
    val m = panelMetrics(
            maxWidth, maxHeight, LocalPhoneForm.current,
        )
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
                .clip(Ui2CardShape),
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
                            0f to Color.Black.copy(alpha = 0.55f),
                            0.45f to Color.Black.copy(alpha = 0.62f),
                            1f to Color.Black.copy(alpha = 0.72f),
                        ),
                    )
                    .padding(if (m.isTablet) 24.dp else 16.dp),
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
                // 加载胶囊：MochiBadge（原自绘 clip+background）
                MochiBadge(
                    text = if (playerState.soundFontLoading) {
                        "音色加载中…"
                    } else {
                        "准备中…"
                    },
                    modifier = Modifier.align(Alignment.TopEnd)
                        .padding(16.dp),
                    color = Ui2.Scrim,
                    contentColor = Color.White,
                )
            }
        }
    }
    // 歌词行（当前行 + 下一行）
    val lyricCard: @Composable () -> Unit = {
        val motion = ui2MotionEnabled()
        AnimatedVisibility(
            visible = currentLyric != null,
            enter = if (motion) {
                expandVertically(
                    Ui2Motion.Expand, expandFrom = Alignment.Top,
                ) + fadeIn(Ui2Motion.FadeIn)
            } else {
                EnterTransition.None
            },
            exit = if (motion) {
                shrinkVertically(
                    Ui2Motion.Shrink, shrinkTowards = Alignment.Top,
                ) + fadeOut(Ui2Motion.FadeOut)
            } else {
                ExitTransition.None
            },
        ) {
            Ui2Card(Modifier.fillMaxWidth()) {
                AnimatedContent(
                    targetState = currentLyric?.text ?: "",
                    transitionSpec = {
                        if (motion) {
                            (fadeIn(tween(200)) + slideInVertically(
                                spring(dampingRatio = 0.9f, stiffness = 380f),
                            ) { it / 3 }) togetherWith
                                (fadeOut(tween(150)) + slideOutVertically(
                                    spring(dampingRatio = 0.95f, stiffness = 520f),
                                ) { -it / 3 })
                        } else {
                            EnterTransition.None togetherWith
                                ExitTransition.None
                        }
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
            // 进度 scrubber：自研 Ui2Slider 绝对定位即时
            // 跟随（点哪到哪、拖哪跟哪）。拖动中只更新
            // dragPosition 显示、松手才 seek，语义不变。
            Ui2Slider(
                value = position.toFloat(),
                onValueChange = { dragPosition = it },
                onValueChangeFinished = {
                    dragPosition?.let { CorePlayer.seekTo(it.toDouble()) }
                    dragPosition = null
                },
                modifier = Modifier.fillMaxWidth().semantics {
                    contentDescription = "播放进度，当前 " +
                        "${coreFormatTime(position)} / " +
                        coreFormatTime(duration)
                },
                valueRange = 0f..duration.toFloat().coerceAtLeast(0.01f),
                enabled = duration > 0,
                activeTrack = Win.Accent,
                inactiveTrack = Win.TextDim.copy(alpha = 0.45f),
                trackHeight = 8.dp,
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
                    color = Win.Accent, fontSize = m.subSp,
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
                    .scrollEdgeFadeVertical(
                            rememberWindowScrollState("win-transport-wide-1"),
                        ),
                verticalArrangement = Arrangement.spacedBy(m.gap),
            ) {
                coverCard()
                lyricCard()
            }
            Column(
                Modifier.weight(1.1f).fillMaxHeight()
                    .scrollEdgeFadeVertical(
                            rememberWindowScrollState("win-transport-wide-2"),
                        ),
                verticalArrangement = Arrangement.spacedBy(m.gap),
            ) {
                progressCard()
                controls()
            }
            Column(
                Modifier.weight(1f).fillMaxHeight()
                    .scrollEdgeFadeVertical(
                            rememberWindowScrollState("win-transport-wide-3"),
                        ),
                verticalArrangement = Arrangement.spacedBy(m.gap),
            ) {
                tweakCard()
                footer()
            }
        }
        // 700–1039 双栏：左封面歌词，右进度/控制/练习
        m.isTablet -> Row(
            Modifier.fillMaxSize().padding(m.pad),
            horizontalArrangement = Arrangement.spacedBy(m.gap),
        ) {
            Column(
                Modifier.weight(1f).fillMaxHeight()
                    .scrollEdgeFadeVertical(
                            rememberWindowScrollState("win-transport-wide-1"),
                        ),
                verticalArrangement = Arrangement.spacedBy(m.gap),
            ) {
                coverCard()
                lyricCard()
            }
            Column(
                Modifier.weight(1.15f).fillMaxHeight()
                    .scrollEdgeFadeVertical(
                            rememberWindowScrollState("win-transport-wide-2"),
                        ),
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
                .scrollEdgeFadeVertical(
                    rememberWindowScrollState("win-transport-scroll"),
                )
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

/** 文档卡片按宽档分栏：窄窗单列、700 双栏、1040 三栏。 */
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
    val m = panelMetrics(
            maxWidth, maxHeight, LocalPhoneForm.current,
        )
    Column(
        Modifier.fillMaxSize()
            .scrollEdgeFadeVertical(
                rememberWindowScrollState("win-about-scroll"),
            )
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
            Spacer(Modifier.height(8.dp))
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
    val m = panelMetrics(
            maxWidth, maxHeight, LocalPhoneForm.current,
        )
    Column(
        Modifier.fillMaxSize()
            .scrollEdgeFadeVertical(
                rememberWindowScrollState("win-license-scroll"),
            )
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
            "07", "AndroidX / Compose / Mochi / Lucide",
            "AndroidX Core 1.13.0、Activity Compose 1.9.3、" +
                "Jetpack Compose BOM（含 UI、Material 3 文本），" +
                "Mochi Compose / mochi-icons " +
                "0.7.0（feice11，Apache-2.0；图标为 Lucide，ISC），" +
                "权利归 The Android Open " +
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
    val m = panelMetrics(
            maxWidth, maxHeight, LocalPhoneForm.current,
        )
    Column(
        Modifier.fillMaxSize()
            .scrollEdgeFadeVertical(
                rememberWindowScrollState("win-help-scroll"),
            )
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
                "中控台汇总曲数、音符总数与最近播放，点封面播放并" +
                "打开走带，通栏与 2×2 入口直达工坊、编辑器、" +
                "回收站与同步、设置与诊断日志。每个功能都是独立窗口，" +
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
