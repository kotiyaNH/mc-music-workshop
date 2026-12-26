package ci.kz.kotiya.midiplayer.ui2.shell

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.FastOutSlowInEasing
import androidx.compose.animation.core.tween
import androidx.compose.animation.expandVertically
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.scaleIn
import androidx.compose.animation.scaleOut
import androidx.compose.animation.shrinkVertically
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Article
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Description
import androidx.compose.material.icons.filled.Edit
import androidx.compose.material.icons.filled.FileDownload
import androidx.compose.material.icons.filled.GraphicEq
import androidx.compose.material.icons.filled.HelpOutline
import androidx.compose.material.icons.filled.History
import androidx.compose.material.icons.filled.Info
import androidx.compose.material.icons.filled.LibraryMusic
import androidx.compose.material.icons.filled.Lyrics
import androidx.compose.material.icons.filled.MusicNote
import androidx.compose.material.icons.filled.Piano
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material.icons.filled.PowerSettingsNew
import androidx.compose.material.icons.filled.Search
import androidx.compose.material.icons.filled.Settings
import androidx.compose.material.icons.filled.SwapHoriz
import androidx.compose.material.icons.filled.Tune
import androidx.compose.material.icons.filled.UploadFile
import androidx.compose.material.icons.filled.ViewInAr
import androidx.compose.material.icons.filled.ViewModule
import androidx.compose.material.icons.filled.Waves
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.TransformOrigin
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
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
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import ci.kz.kotiya.midiplayer.ExportHistoryStore
import ci.kz.kotiya.midiplayer.core2.CoreLibrary
import ci.kz.kotiya.midiplayer.core2.CorePlayer
import ci.kz.kotiya.midiplayer.core2.CoreTrack
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/** 导入动作：必填非空，杜绝死按钮（parent 接文件选择器）。 */
data class ShellImportActions(
    val onImportMidi: () -> Unit,
    val onImportSoundFont: () -> Unit,
    val onImportSyncPackage: () -> Unit,
)

/** Dock 右圆钮封面状态：无播放曲时 parent 传曲库首曲。 */
data class ShellCoverState(
    val title: String,
    val accent: Color,
    val isPlaying: Boolean,
    val progress: Float,
    /** 解析/SF2 加载中（同 Studio 准备态口径）。 */
    val isPreparing: Boolean = false,
)

fun Win2Kind.icon(): ImageVector = when (this) {
    Win2Kind.LIBRARY -> Icons.Filled.LibraryMusic
    Win2Kind.WORKSHOP -> Icons.Filled.ViewInAr
    Win2Kind.SEARCH -> Icons.Filled.Search
    Win2Kind.CONTROL -> Icons.Filled.ViewModule
    Win2Kind.TRANSPORT -> Icons.Filled.PlayArrow
    Win2Kind.PROJECT -> Icons.Filled.GraphicEq
    Win2Kind.ROLL -> Icons.Filled.Piano
    Win2Kind.MIXER -> Icons.Filled.Tune
    Win2Kind.SCORE -> Icons.Filled.MusicNote
    Win2Kind.LYRICS -> Icons.Filled.Lyrics
    Win2Kind.EDITOR -> Icons.Filled.Edit
    Win2Kind.SOUND -> Icons.Filled.Waves
    Win2Kind.SETTINGS -> Icons.Filled.Settings
    Win2Kind.ABOUT -> Icons.Filled.Info
    Win2Kind.LICENSE -> Icons.Filled.Description
    Win2Kind.HELP -> Icons.Filled.HelpOutline
}

private fun Win2Kind.tileColor(): Color = when (this) {
    Win2Kind.LIBRARY -> Color(0xFF315C9E)
    Win2Kind.WORKSHOP -> Color(0xFF8A4B2A)
    Win2Kind.SEARCH -> Color(0xFF2F6F73)
    Win2Kind.CONTROL -> Color(0xFF5B4B9E)
    Win2Kind.TRANSPORT -> Color(0xFF2E7D5B)
    Win2Kind.PROJECT -> Color(0xFF35618E)
    Win2Kind.ROLL -> Color(0xFF6D4C8F)
    Win2Kind.MIXER -> Color(0xFF7A5A2E)
    Win2Kind.SCORE -> Color(0xFF4E6E46)
    Win2Kind.LYRICS -> Color(0xFF7A4A6E)
    Win2Kind.EDITOR -> Color(0xFF8E3F5C)
    Win2Kind.SOUND -> Color(0xFF2E6E8E)
    Win2Kind.SETTINGS -> Color(0xFF4A5568)
    Win2Kind.ABOUT -> Color(0xFF3E6B8F)
    Win2Kind.LICENSE -> Color(0xFF5E5A4E)
    Win2Kind.HELP -> Color(0xFF2F7A6B)
}

/**
 * Windows 11 式底部居中任务栏：一整条悬浮玻璃胶囊居中，
 * 内含四格开始按钮、固定/运行窗口、分隔线与圆形封面进度钮。
 * 平板横屏不贴边、不靠左，空间利用与 Win11 一致。
 */
@Composable
fun ShellDock(
    manager: Win2Manager,
    hiddenKinds: Set<Win2Kind> = emptySet(),
    cover: ShellCoverState,
    startMenuOpen: Boolean,
    onToggleStartMenu: () -> Unit,
    onCoverClick: () -> Unit,
    onDismissStartMenu: () -> Unit = {},
    modifier: Modifier = Modifier,
    desktopWidthDp: Float = 1280f,
) {
    // 图标槽随屏宽分档（手机 48 / 竖屏平板 48 / 横屏 50 / 大平板 52），
    // 触控区始终 >=48dp；窗口开多了图标行横向滚动，开始钮与封面钮
    // 固定两端不被挤出屏外（原固定 48 槽开满 15 窗需约 900dp 必溢出）。
    val slotDp = when {
        desktopWidthDp >= ShellTokens.LargeTabletWidthDp -> 52.dp
        desktopWidthDp >= ShellTokens.TabletLandscapeWidthDp -> 50.dp
        desktopWidthDp >= ShellTokens.TabletMinWidthDp -> 48.dp
        else -> 48.dp
    }
    // 隐藏模块即时从 Dock 消失（固定位与运行位都不列）
    val pinned = listOf(
        Win2Kind.LIBRARY, Win2Kind.WORKSHOP, Win2Kind.SEARCH, Win2Kind.CONTROL,
    ).filter { it !in hiddenKinds }
    val running = Win2Kind.entries.filter {
        it !in pinned && it !in hiddenKinds && manager.state(it).open
    }
    Row(
        modifier
            .padding(bottom = ShellTokens.DockBottomMargin)
            .widthIn(
                max = (desktopWidthDp - ShellTokens.PageMargin.value * 2f)
                    .coerceAtLeast(240f).dp,
            )
            .shadow(18.dp, RoundedCornerShape(ShellTokens.DockCorner))
            .height(ShellTokens.DockHeight)
            .clip(RoundedCornerShape(ShellTokens.DockCorner))
            .background(ShellTokens.GlassTint.copy(alpha = 0.78f))
            .border(0.5.dp, ShellTokens.GlassBorder, RoundedCornerShape(ShellTokens.DockCorner))
            .padding(horizontal = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(4.dp),
    ) {
        val startInteraction = remember { MutableInteractionSource() }
        Box(
            Modifier
                .size(slotDp)
                .pressScale(startInteraction)
                .clip(RoundedCornerShape(ShellTokens.CornerSmall))
                .background(if (startMenuOpen) ShellTokens.TextPrimary else ShellTokens.TextPrimary.copy(alpha = 0.10f))
                .semantics(mergeDescendants = true) {
                    contentDescription = "开始菜单"
                    stateDescription = if (startMenuOpen) "已打开" else "已关闭"
                }
                .clickable(
                    interactionSource = startInteraction,
                    indication = null,
                    role = Role.Button,
                ) {
                    onToggleStartMenu()
                },
            contentAlignment = Alignment.Center,
        ) {
            WindowsMark(color = if (startMenuOpen) ShellTokens.GlassTint else ShellTokens.TextPrimary)
        }
        DockDivider()
        Row(
            Modifier
                .weight(1f, fill = false)
                .horizontalScroll(rememberScrollState()),
            horizontalArrangement = Arrangement.spacedBy(4.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            for (kind in pinned + running) {
                DockIcon(
                    kind = kind,
                    slotDp = slotDp,
                    running = manager.state(kind).open,
                    focused = manager.focused == kind &&
                        !manager.state(kind).minimized,
                    onClick = {
                        // 菜单开着点 Dock 先关菜单，不盖新窗
                        onDismissStartMenu()
                        manager.dockTap(kind)
                    },
                )
            }
        }
        DockDivider()
        val coverInteraction = remember { MutableInteractionSource() }
        val progress by animateFloatAsState(
            targetValue = cover.progress.coerceIn(0f, 1f),
            animationSpec = tween(300, easing = LinearEasing),
            label = "coverProgress",
        )
        Box(
            Modifier
                .size(slotDp)
                .pressScale(coverInteraction)
                .semantics(mergeDescendants = true) {
                    contentDescription = "当前曲目 ${cover.title}"
                    stateDescription = when {
                        cover.isPreparing -> "准备中"
                        cover.isPlaying -> "正在播放"
                        else -> "已暂停"
                    }
                }
                .clickable(
                    interactionSource = coverInteraction,
                    indication = null,
                    role = Role.Button,
                ) {
                    onDismissStartMenu()
                    onCoverClick()
                },
            contentAlignment = Alignment.Center,
        ) {
            Box(
                Modifier
                    .size(slotDp - 8.dp)
                    .clip(CircleShape)
                    .background(cover.accent.copy(alpha = 0.88f)),
                contentAlignment = Alignment.Center,
            ) {
                if (cover.isPreparing) {
                    // 解析/SF2 加载中同步转圈（同
                    // Studio/曲库列表），旧版 Dock
                    // 与暂停无区别、还报「已暂停」
                    CircularProgressIndicator(
                        color = Color.White,
                        strokeWidth = 2.dp,
                        modifier = Modifier.size(19.dp),
                    )
                } else {
                    Icon(
                        Icons.Filled.MusicNote,
                        contentDescription = null,
                        tint = Color.White,
                        modifier = Modifier.size(19.dp),
                    )
                }
            }
            Canvas(Modifier.size(slotDp - 2.dp)) {
                drawArc(
                    color = ShellTokens.TextPrimary.copy(alpha = 0.25f),
                    startAngle = -90f,
                    sweepAngle = 360f,
                    useCenter = false,
                    topLeft = Offset(1f, 1f),
                    size = Size(size.width - 2f, size.height - 2f),
                    style = Stroke(width = 2.dp.toPx()),
                )
                drawArc(
                    color = ShellTokens.TextPrimary,
                    startAngle = -90f,
                    sweepAngle = 360f * progress,
                    useCenter = false,
                    topLeft = Offset(1f, 1f),
                    size = Size(size.width - 2f, size.height - 2f),
                    style = Stroke(width = 2.dp.toPx(), cap = StrokeCap.Round),
                )
            }
        }
    }
}

@Composable
private fun WindowsMark(color: Color) {
    Canvas(Modifier.size(22.dp)) {
        val gap = 2.dp.toPx()
        val cell = (size.width - gap) / 2f
        for (row in 0..1) {
            for (col in 0..1) {
                drawRect(
                    color = color,
                    topLeft = Offset(col * (cell + gap), row * (cell + gap)),
                    size = Size(cell, cell),
                )
            }
        }
    }
}

@Composable
private fun DockDivider() {
    Box(
        Modifier
            .padding(horizontal = 3.dp)
            .size(width = 0.5.dp, height = 30.dp)
            .background(ShellTokens.TextPrimary.copy(alpha = 0.16f)),
    )
}

@Composable
private fun DockIcon(
    kind: Win2Kind,
    slotDp: androidx.compose.ui.unit.Dp,
    running: Boolean,
    focused: Boolean,
    onClick: () -> Unit,
) {
    val interaction = remember(kind) { MutableInteractionSource() }
    Column(
        horizontalAlignment = Alignment.CenterHorizontally,
        modifier = Modifier
            .size(width = slotDp, height = slotDp + 4.dp)
            .pressScale(interaction)
            .clip(RoundedCornerShape(ShellTokens.CornerSmall))
            .background(if (focused) ShellTokens.TextPrimary.copy(alpha = 0.20f) else Color.Transparent)
            .semantics(mergeDescendants = true) {
                contentDescription = kind.title
                stateDescription = when {
                    focused -> "当前窗口"
                    running -> "已打开"
                    else -> "未打开"
                }
            }
            .clickable(
                interactionSource = interaction,
                indication = null,
                role = Role.Button,
            ) { onClick() }
            .padding(top = 6.dp),
    ) {
        Icon(
            kind.icon(),
            contentDescription = null,
            tint = if (focused || running) ShellTokens.TextPrimary else ShellTokens.TextPrimary.copy(alpha = 0.62f),
            modifier = Modifier.size(23.dp),
        )
        Spacer(Modifier.height(4.dp))
        Box(
            Modifier
                .size(5.dp)
                .background(if (running) ShellTokens.TextPrimary else Color.Transparent, CircleShape),
        )
    }
}

/**
 * Windows 11 开始菜单：底部居中 640×720 上限的亚克力面板，
 * 顶部搜索、6 列固定应用、双列推荐区，底部独立用户/电源栏。
 * 窄屏按可用宽收缩并减列，标签始终预留两行高度完整显示。
 */
@Composable
fun StartMenu(
    visible: Boolean,
    manager: Win2Manager,
    registered: Set<Win2Kind>,
    importActions: ShellImportActions,
    landscape: Boolean,
    ambient: AmbientLayer,
    onDismiss: () -> Unit,
    modifier: Modifier = Modifier,
    desktopWidthDp: Float = 1280f,
    desktopHeightDp: Float = 800f,
) {
    val context = LocalContext.current
    val library = remember { CoreLibrary(context.applicationContext) }
    val tracks by library.tracks.collectAsState()
    val displayTitles by library.displayTitles.collectAsState()
    val lastPlayed by library.lastPlayed.collectAsState()
    val exports = remember(visible) {
        if (visible) ExportHistoryStore.load(context) else emptyList()
    }
    var query by remember { mutableStateOf("") }
    var powerOpen by remember { mutableStateOf(false) }
    val q = query.trim().lowercase(Locale.ROOT)
    val kinds = Win2Kind.entries.filter { it in registered }
    val filteredKinds = if (q.isEmpty()) kinds else kinds.filter {
        it.title.lowercase(Locale.ROOT).contains(q) || it.name.lowercase(Locale.ROOT).contains(q)
    }
    val filteredTracks = if (q.isEmpty()) emptyList() else tracks.filter { track ->
        val title = displayTitles[track.id] ?: track.title
        title.lowercase(Locale.ROOT).contains(q) ||
            track.id.lowercase(Locale.ROOT).contains(q)
    }.take(8)
    // 关菜单后清搜索/电源展开：等退场播完再清，退场中
    // 不跳变；下次打开是干净的已固定页，不停在旧搜索。
    LaunchedEffect(visible) {
        if (!visible) {
            kotlinx.coroutines.delay(280)
            query = ""
            powerOpen = false
        }
    }
    val recentTracks = remember(tracks, lastPlayed) { library.recentTracks(3) }
    val recentExports = exports.take(3)

    fun play(track: CoreTrack) {
        // 不预记最近播放（失败曲不进最近，核心
        // 解析成功时统一记）
        CorePlayer.playFromLibrary(
            track, tracks,
            resumePosition = library.resumePosition(
                track.id, track.duration,
            ),
        )
        onDismiss()
    }

    AnimatedVisibility(
        visible = visible,
        // 从 Dock 开始钮一侧长出：底边中心为锚上滑+微缩放，
        // 关闭沿同一路径收回 Dock，不再中心缩放。
        enter = fadeIn(tween(200)) + slideInVertically(
            animationSpec = tween(260, easing = FastOutSlowInEasing),
            initialOffsetY = { it / 4 },
        ) + scaleIn(
            tween(260, easing = FastOutSlowInEasing),
            initialScale = 0.97f,
            transformOrigin = TransformOrigin(0.5f, 1f),
        ),
        exit = fadeOut(tween(150)) + slideOutVertically(
            tween(200, easing = FastOutSlowInEasing),
            targetOffsetY = { it / 4 },
        ) + scaleOut(
            tween(200, easing = FastOutSlowInEasing),
            targetScale = 0.97f,
            transformOrigin = TransformOrigin(0.5f, 1f),
        ),
        modifier = modifier,
    ) {
        BoxWithConstraints(
            Modifier
                // 面板自身也封顶，任何调用方都不会把 Win11 菜单拉满屏。
                .widthIn(
                    max = if (desktopWidthDp >= 688f) {
                        ShellTokens.StartMenuMaxWidth
                    } else {
                        (desktopWidthDp - ShellTokens.PageMargin.value * 2f)
                            .coerceAtLeast(240f).dp
                    },
                )
                .fillMaxWidth()
                // 高度随屏高封顶：矮屏（横屏手机）搜索框不被顶出屏外
                .heightIn(
                    max = minOf(
                        ShellTokens.StartMenuMaxHeight.value,
                        desktopHeightDp * 0.88f,
                        desktopHeightDp - ShellTokens.BottomSafeInset.value - 24f,
                    ).coerceAtLeast(180f).dp,
                )
                .shadow(24.dp, RoundedCornerShape(ShellTokens.StartMenuCorner))
                .clip(RoundedCornerShape(ShellTokens.StartMenuCorner))
                .windowGlassBlur(ambient, ShellTokens.StartMenuCorner.value) { false }
                .background(ShellTokens.GlassTint.copy(alpha = ShellTokens.StartMenuTintAlpha))
                .border(
                    0.5.dp,
                    ShellTokens.GlassBorder,
                    RoundedCornerShape(ShellTokens.StartMenuCorner),
                ),
        ) {
            val panelWidth = maxWidth
            // Win11 固定区为 6 列；只有面板本身变窄时才减列，
            // 避免大屏已封顶 640 却仍按桌面宽误判、或窄窗硬挤 6 列。
            val columns = when {
                panelWidth >= 500.dp -> 6
                panelWidth >= 420.dp -> 5
                panelWidth >= 340.dp -> 4
                else -> 3
            }
            val panelPaddingH = ShellTokens.PageMargin
            val twoColumnRecommend = panelWidth >= 560.dp
            Column(Modifier.fillMaxWidth()) {
              Column(
                Modifier
                    .weight(1f, fill = false)
                    .verticalScroll(rememberScrollState())
                    .padding(
                        start = panelPaddingH,
                        end = panelPaddingH,
                        top = ShellTokens.PageMargin,
                        bottom = ShellTokens.PageMargin,
                    ),
              ) {
                StartSearchField(
                    query = query,
                    onQueryChange = { query = it },
                    onClear = { query = "" },
                    onSearch = {
                        filteredKinds.firstOrNull()?.let {
                            manager.open(it)
                            onDismiss()
                        } ?: filteredTracks.firstOrNull()?.let { play(it) }
                    },
                )
                Spacer(Modifier.height(18.dp))

                if (q.isNotEmpty()) {
                    SectionHeader("搜索结果", "${filteredKinds.size + filteredTracks.size} 项")
                    Spacer(Modifier.height(10.dp))
                    if (filteredKinds.isEmpty() && filteredTracks.isEmpty()) {
                        EmptyLine("没有找到窗口或曲目，换个关键词试试")
                    }
                    PinnedGrid(
                        kinds = filteredKinds,
                        columns = columns,
                        manager = manager,
                        onOpen = {
                            manager.open(it)
                            onDismiss()
                        },
                    )
                    for (track in filteredTracks) {
                        RecommendRow(
                            icon = Icons.Filled.MusicNote,
                            title = displayTitles[track.id] ?: track.title,
                            subtitle = track.subtitleFor(
                                displayTitles[track.id] ?: track.title),
                            accent = Color(0xFF315C9E),
                        ) { play(track) }
                    }
                } else {
                    SectionHeader("已固定")
                    Spacer(Modifier.height(12.dp))
                    PinnedGrid(
                        kinds = filteredKinds,
                        columns = columns,
                        manager = manager,
                        onOpen = {
                            manager.open(it)
                            onDismiss()
                        },
                    )
                    Spacer(Modifier.height(16.dp))
                    SectionHeader("推荐")
                    Spacer(Modifier.height(8.dp))
                    if (twoColumnRecommend) {
                        Row(
                            Modifier.fillMaxWidth(),
                            horizontalArrangement = Arrangement.spacedBy(18.dp),
                        ) {
                            Column(Modifier.weight(1f)) {
                                RecommendGroupTitle("最近曲目")
                                if (recentTracks.isEmpty()) {
                                    RecommendRow(
                                        Icons.Filled.UploadFile,
                                        "导入 MIDI",
                                        "暂无最近曲目",
                                        Color(0xFF2E7D5B),
                                    ) {
                                        importActions.onImportMidi()
                                        onDismiss()
                                    }
                                } else {
                                    for (track in recentTracks) {
                                        RecommendRow(
                                            Icons.Filled.MusicNote,
                                            displayTitles[track.id] ?: track.title,
                                            track.subtitleFor(
                                                displayTitles[track.id]
                                                    ?: track.title),
                                            Color(0xFF315C9E),
                                        ) { play(track) }
                                    }
                                }
                            }
                            Column(Modifier.weight(1f)) {
                                RecommendGroupTitle("最近导出")
                                if (recentExports.isEmpty()) {
                                    RecommendRow(
                                        Icons.Filled.ViewInAr,
                                        "打开 MC 工坊",
                                        "暂无导出记录",
                                        Color(0xFF8A4B2A),
                                    ) {
                                        manager.open(Win2Kind.WORKSHOP)
                                        onDismiss()
                                    }
                                } else {
                                    for (record in recentExports) {
                                        RecommendRow(
                                            Icons.Filled.FileDownload,
                                            record.fileName,
                                            "${record.kind} · ${formatExportTime(record.timeMs)}",
                                            Color(0xFF8A4B2A),
                                        ) {
                                            manager.open(Win2Kind.WORKSHOP)
                                            onDismiss()
                                        }
                                    }
                                }
                            }
                        }
                    } else {
                        RecommendGroupTitle("最近曲目")
                        if (recentTracks.isEmpty()) {
                            RecommendRow(
                                Icons.Filled.UploadFile,
                                "导入 MIDI",
                                "暂无最近曲目",
                                Color(0xFF2E7D5B),
                            ) {
                                importActions.onImportMidi()
                                onDismiss()
                            }
                        } else {
                            for (track in recentTracks) {
                                RecommendRow(
                                    Icons.Filled.MusicNote,
                                    displayTitles[track.id] ?: track.title,
                                    track.subtitleFor(
                                        displayTitles[track.id]
                                            ?: track.title),
                                    Color(0xFF315C9E),
                                ) { play(track) }
                            }
                        }
                        Spacer(Modifier.height(8.dp))
                        RecommendGroupTitle("最近导出")
                        if (recentExports.isEmpty()) {
                            RecommendRow(
                                Icons.Filled.ViewInAr,
                                "打开 MC 工坊",
                                "暂无导出记录",
                                Color(0xFF8A4B2A),
                            ) {
                                manager.open(Win2Kind.WORKSHOP)
                                onDismiss()
                            }
                        } else {
                            for (record in recentExports) {
                                RecommendRow(
                                    Icons.Filled.FileDownload,
                                    record.fileName,
                                    "${record.kind} · ${formatExportTime(record.timeMs)}",
                                    Color(0xFF8A4B2A),
                                ) {
                                    manager.open(Win2Kind.WORKSHOP)
                                    onDismiss()
                                }
                            }
                        }
                    }
                    Spacer(Modifier.height(14.dp))
                    Row(
                        Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                    ) {
                        ImportChip(
                            Icons.Filled.UploadFile,
                            "导入 MIDI",
                            Modifier.weight(1f),
                        ) {
                            importActions.onImportMidi()
                            onDismiss()
                        }
                        ImportChip(
                            Icons.Filled.Waves,
                            "导入 .sf2",
                            Modifier.weight(1f),
                        ) {
                            importActions.onImportSoundFont()
                            onDismiss()
                        }
                        ImportChip(
                            Icons.Filled.SwapHoriz,
                            "同步包",
                            Modifier.weight(1f),
                        ) {
                            importActions.onImportSyncPackage()
                            onDismiss()
                        }
                    }
                }

              }
                AnimatedVisibility(
                    visible = powerOpen,
                    // 电源钮在底部栏：面板贴着底栏向上长出、
                    // 向下收回，不再从顶部往下揭。
                    enter = fadeIn(tween(200)) + expandVertically(
                        tween(260, easing = FastOutSlowInEasing),
                        expandFrom = Alignment.Bottom,
                    ),
                    exit = fadeOut(tween(150)) + shrinkVertically(
                        tween(200, easing = FastOutSlowInEasing),
                        shrinkTowards = Alignment.Bottom,
                    ),
                ) {
                    Row(
                        Modifier
                            .fillMaxWidth()
                            .padding(
                                start = panelPaddingH,
                                end = panelPaddingH,
                                top = 12.dp,
                                bottom = 12.dp,
                            ),
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                    ) {
                        ImportChip(Icons.Filled.Article, "重置布局", Modifier.weight(1f)) {
                            manager.resetLayout(landscape)
                            powerOpen = false
                            onDismiss()
                        }
                        ImportChip(Icons.Filled.Settings, "设置", Modifier.weight(1f)) {
                            manager.open(Win2Kind.SETTINGS)
                            powerOpen = false
                            onDismiss()
                        }
                        ImportChip(Icons.Filled.Info, "关于", Modifier.weight(1f)) {
                            manager.open(Win2Kind.ABOUT)
                            powerOpen = false
                            onDismiss()
                        }
                    }
                }
                // Win11 底部独立栏：不随上方内容滚动，底色与主区分离。
                Row(
                    Modifier
                        .fillMaxWidth()
                        .background(ShellTokens.StartMenuFooter)
                        .padding(horizontal = panelPaddingH, vertical = 12.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    val userInteraction = remember { MutableInteractionSource() }
                    Row(
                        Modifier
                            .heightIn(min = ShellTokens.TouchTarget)
                            .pressScale(userInteraction)
                            .clip(RoundedCornerShape(ShellTokens.CornerSmall))
                            .semantics(mergeDescendants = true) {
                                contentDescription = "kotiya，打开关于"
                            }
                            .clickable(
                                interactionSource = userInteraction,
                                indication = null,
                                role = Role.Button,
                            ) {
                                manager.open(Win2Kind.ABOUT)
                                onDismiss()
                            }
                            .padding(horizontal = 8.dp, vertical = 4.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Box(
                            Modifier
                                .size(36.dp)
                                .clip(CircleShape)
                                .background(Color(0xFF315C9E)),
                            contentAlignment = Alignment.Center,
                        ) {
                            Text(
                                "K",
                                color = Color.White,
                                fontSize = 17.sp,
                                fontWeight = FontWeight.Bold,
                            )
                        }
                        Spacer(Modifier.width(10.dp))
                        Text(
                            "kotiya",
                            color = ShellTokens.TextPrimary,
                            fontSize = 14.sp,
                            fontWeight = FontWeight.SemiBold,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                    }
                    Spacer(Modifier.weight(1f))
                    val powerInteraction = remember { MutableInteractionSource() }
                    Box(
                        Modifier
                            .size(48.dp)
                            .pressScale(powerInteraction)
                            .clip(RoundedCornerShape(ShellTokens.CornerSmall))
                            .background(
                                if (powerOpen) ShellTokens.TextPrimary else ShellTokens.TextPrimary.copy(alpha = 0.10f),
                            )
                            .semantics(mergeDescendants = true) {
                                contentDescription = "电源与布局"
                                stateDescription =
                                    if (powerOpen) "已展开" else "已收起"
                            }
                            .clickable(
                                interactionSource = powerInteraction,
                                indication = null,
                                role = Role.Button,
                            ) { powerOpen = !powerOpen },
                        contentAlignment = Alignment.Center,
                    ) {
                        Icon(
                            Icons.Filled.PowerSettingsNew,
                            contentDescription = null,
                            tint = if (powerOpen) ShellTokens.GlassTint else ShellTokens.TextPrimary,
                            modifier = Modifier.size(21.dp),
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun StartSearchField(
    query: String,
    onQueryChange: (String) -> Unit,
    onClear: () -> Unit,
    onSearch: () -> Unit,
) {
    Row(
        Modifier
            .fillMaxWidth()
            .height(ShellTokens.TouchTarget)
            .clip(RoundedCornerShape(50))
            .background(ShellTokens.TextPrimary.copy(alpha = 0.08f))
            .border(0.5.dp, ShellTokens.TextPrimary.copy(alpha = 0.16f), RoundedCornerShape(50))
            .padding(horizontal = 16.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Icon(
            Icons.Filled.Search,
            contentDescription = null,
            tint = ShellTokens.TextSecondary,
            modifier = Modifier.size(20.dp),
        )
        Spacer(Modifier.width(10.dp))
        Box(Modifier.weight(1f)) {
            if (query.isEmpty()) {
                Text(
                    "搜索窗口、曲目",
                    color = ShellTokens.TextSecondary,
                    fontSize = 15.sp,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
            BasicTextField(
                value = query,
                onValueChange = onQueryChange,
                singleLine = true,
                textStyle = TextStyle(color = ShellTokens.TextPrimary, fontSize = 15.sp),
                cursorBrush = SolidColor(ShellTokens.TextPrimary),
                keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search),
                keyboardActions = KeyboardActions(onSearch = { onSearch() }),
                modifier = Modifier.fillMaxWidth(),
            )
        }
        if (query.isNotEmpty()) {
            val interaction = remember { MutableInteractionSource() }
            Box(
                Modifier
                    .size(width = 40.dp, height = ShellTokens.TouchTarget)
                    .pressScale(interaction)
                    .clip(CircleShape)
                    .semantics(mergeDescendants = true) {
                        contentDescription = "清除搜索"
                    }
                    .clickable(
                        interactionSource = interaction,
                        indication = null,
                        role = Role.Button,
                    ) { onClear() },
                contentAlignment = Alignment.Center,
            ) {
                Icon(
                    Icons.Filled.Close,
                    contentDescription = null,
                    tint = ShellTokens.TextSecondary,
                    modifier = Modifier.size(17.dp),
                )
            }
        }
    }
}

@Composable
private fun SectionHeader(title: String, trailing: String? = null) {
    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
        Text(
            title,
            color = ShellTokens.TextPrimary,
            fontSize = 14.sp,
            fontWeight = FontWeight.SemiBold,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
            modifier = Modifier.weight(1f),
        )
        if (trailing != null) {
            Spacer(Modifier.width(8.dp))
            Text(
                trailing, color = ShellTokens.TextSecondary,
                fontSize = 12.sp, maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
    }
}

@Composable
private fun PinnedGrid(
    kinds: List<Win2Kind>,
    columns: Int,
    manager: Win2Manager,
    onOpen: (Win2Kind) -> Unit,
) {
    if (kinds.isEmpty()) return
    Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
        for (rowKinds in kinds.chunked(columns)) {
            Row(
                Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                for (kind in rowKinds) {
                    PinnedTile(
                        kind = kind,
                        running = manager.state(kind).open,
                        modifier = Modifier.weight(1f),
                    ) { onOpen(kind) }
                }
                repeat(columns - rowKinds.size) {
                    Spacer(Modifier.weight(1f))
                }
            }
        }
    }
}

@Composable
private fun PinnedTile(
    kind: Win2Kind,
    running: Boolean,
    modifier: Modifier = Modifier,
    onClick: () -> Unit,
) {
    val interaction = remember(kind) { MutableInteractionSource() }
    Column(
        modifier
            // Win11 固定磁贴约 88 高：40 图标 + 4 间距 + 两行 30 标签
            // + 上下各 6 内边距 = 86，标签不再被固定高度裁掉。
            .heightIn(min = 88.dp)
            .pressScale(interaction)
            .clip(RoundedCornerShape(ShellTokens.CornerSmall))
            .semantics(mergeDescendants = true) {
                contentDescription = kind.title
                stateDescription = if (running) "已打开" else "未打开"
            }
            .clickable(
                interactionSource = interaction,
                indication = null,
                role = Role.Button,
            ) { onClick() }
            .padding(horizontal = 4.dp, vertical = 6.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.Top,
    ) {
        Box(contentAlignment = Alignment.BottomCenter) {
            Box(
                Modifier
                    .size(40.dp)
                    .clip(RoundedCornerShape(ShellTokens.CornerSmall))
                    .background(kind.tileColor()),
                contentAlignment = Alignment.Center,
            ) {
                Icon(
                    kind.icon(),
                    contentDescription = null,
                    tint = Color.White,
                    modifier = Modifier.size(21.dp),
                )
            }
            if (running) {
                Box(
                    Modifier
                        .padding(bottom = 3.dp)
                        .size(5.dp)
                        .background(ShellTokens.TextPrimary, CircleShape),
                )
            }
        }
        Spacer(Modifier.height(4.dp))
        Box(
            Modifier
                .fillMaxWidth()
                .heightIn(min = 30.dp),
            contentAlignment = Alignment.TopCenter,
        ) {
            Text(
                kind.title,
                color = ShellTokens.TextPrimary,
                fontSize = 12.sp,
                lineHeight = 15.sp,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis,
                textAlign = TextAlign.Center,
                modifier = Modifier.fillMaxWidth(),
            )
        }
    }
}

@Composable
private fun RecommendGroupTitle(title: String) {
    Row(verticalAlignment = Alignment.CenterVertically) {
        Icon(
            Icons.Filled.History,
            contentDescription = null,
            tint = ShellTokens.TextSecondary,
            modifier = Modifier.size(16.dp),
        )
        Spacer(Modifier.width(6.dp))
        Text(
            title,
            color = ShellTokens.TextSecondary,
            fontSize = 13.sp,
            fontWeight = FontWeight.SemiBold,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
        )
    }
    Spacer(Modifier.height(6.dp))
}

@Composable
private fun RecommendRow(
    icon: ImageVector,
    title: String,
    subtitle: String,
    accent: Color,
    onClick: () -> Unit,
) {
    val interaction = remember(title, subtitle) { MutableInteractionSource() }
    Row(
        Modifier
            .fillMaxWidth()
            .heightIn(min = 52.dp)
            .pressScale(interaction)
            .clip(RoundedCornerShape(ShellTokens.CornerSmall))
            .semantics(mergeDescendants = true) {
                contentDescription = "$title，$subtitle"
            }
            .clickable(
                interactionSource = interaction,
                indication = null,
                role = Role.Button,
            ) { onClick() }
            .padding(horizontal = 8.dp, vertical = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Box(
            Modifier
                .size(32.dp)
                .clip(RoundedCornerShape(ShellTokens.CornerSmall))
                .background(accent),
            contentAlignment = Alignment.Center,
        ) {
            Icon(icon, contentDescription = null, tint = Color.White, modifier = Modifier.size(20.dp))
        }
        Spacer(Modifier.width(11.dp))
        Column(Modifier.weight(1f)) {
            Text(
                title,
                color = ShellTokens.TextPrimary,
                fontSize = 14.sp,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
            Text(
                subtitle,
                color = ShellTokens.TextSecondary,
                fontSize = 12.sp,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
    }
}

@Composable
private fun ImportChip(
    icon: ImageVector,
    title: String,
    modifier: Modifier = Modifier,
    onClick: () -> Unit,
) {
    val interaction = remember(title) { MutableInteractionSource() }
    Row(
        modifier
            .heightIn(min = ShellTokens.TouchTarget)
            .pressScale(interaction)
            .clip(RoundedCornerShape(ShellTokens.CornerSmall))
            .background(ShellTokens.TextPrimary.copy(alpha = 0.09f))
            .border(0.5.dp, ShellTokens.TextPrimary.copy(alpha = 0.12f), RoundedCornerShape(ShellTokens.CornerSmall))
            .semantics(mergeDescendants = true) {
                contentDescription = title
            }
            .clickable(
                interactionSource = interaction,
                indication = null,
                role = Role.Button,
            ) { onClick() }
            .padding(horizontal = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.Center,
    ) {
        Icon(icon, contentDescription = null, tint = ShellTokens.TextPrimary, modifier = Modifier.size(18.dp))
        Spacer(Modifier.width(7.dp))
        Text(
            title, color = ShellTokens.TextPrimary, fontSize = 13.sp,
            maxLines = 1, overflow = TextOverflow.Ellipsis,
        )
    }
}

@Composable
private fun EmptyLine(text: String) {
    Box(
        Modifier.fillMaxWidth()
            .heightIn(min = ShellTokens.TouchTarget)
            .semantics {
                liveRegion = LiveRegionMode.Polite
                contentDescription = text
            }
            .padding(vertical = 8.dp),
        contentAlignment = Alignment.CenterStart,
    ) {
        Text(
            text,
            color = ShellTokens.TextSecondary,
            fontSize = 13.sp,
            maxLines = 2,
            overflow = TextOverflow.Ellipsis,
        )
    }
}

private fun formatExportTime(timeMs: Long): String {
    if (timeMs <= 0L) return "未知时间"
    return SimpleDateFormat("MM-dd HH:mm", Locale.getDefault()).format(Date(timeMs))
}
