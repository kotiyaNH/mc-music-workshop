package ci.kz.kotiya.midiplayer.ui2.shell

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.Article
import androidx.compose.material.icons.filled.ViewInAr
import androidx.compose.material.icons.filled.Description
import androidx.compose.material.icons.filled.Edit
import androidx.compose.material.icons.filled.GraphicEq
import androidx.compose.material.icons.filled.HelpOutline
import androidx.compose.material.icons.filled.Info
import androidx.compose.material.icons.filled.LibraryMusic
import androidx.compose.material.icons.filled.MusicNote
import androidx.compose.material.icons.filled.Piano
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material.icons.filled.Search
import androidx.compose.material.icons.filled.Settings
import androidx.compose.material.icons.filled.SwapHoriz
import androidx.compose.material.icons.filled.Tune
import androidx.compose.material.icons.filled.UploadFile
import androidx.compose.material.icons.filled.ViewModule
import androidx.compose.material.icons.filled.Waves
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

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
    Win2Kind.EDITOR -> Icons.Filled.Edit
    Win2Kind.SOUND -> Icons.Filled.Waves
    Win2Kind.SETTINGS -> Icons.Filled.Settings
    Win2Kind.ABOUT -> Icons.Filled.Info
    Win2Kind.LICENSE -> Icons.Filled.Description
    Win2Kind.HELP -> Icons.Filled.HelpOutline
}

/**
 * 底部悬浮 Dock：左下 + 开始菜单圆钮 / 中胶囊任务栏（已开窗口
 * 图标+运行指示点，点按聚焦/最小化）/ 右圆形封面+进度环。
 * 纯图标无文字标签（与 iOS 同口径），开始菜单里才有文字。
 */
@Composable
fun ShellDock(
    manager: Win2Manager,
    cover: ShellCoverState,
    startMenuOpen: Boolean,
    onToggleStartMenu: () -> Unit,
    onCoverClick: () -> Unit,
    modifier: Modifier = Modifier,
) {
    Row(
        modifier
            .fillMaxWidth()
            .padding(horizontal = 16.dp)
            .padding(bottom = ShellTokens.DockBottomMargin),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.Center,
    ) {
        // 左：开始菜单 + 圆钮
        val startInteraction = remember { MutableInteractionSource() }
        Box(
            Modifier
                .size(48.dp)
                .pressScale(startInteraction)
                .clip(CircleShape)
                .background(
                    if (startMenuOpen) Color.White else ShellTokens.GlassTint.copy(alpha = 0.72f),
                )
                .border(0.5.dp, ShellTokens.GlassBorder, CircleShape)
                .semantics { contentDescription = "开始菜单" }
                .clickable(interactionSource = startInteraction, indication = null) {
                    onToggleStartMenu()
                },
            contentAlignment = Alignment.Center,
        ) {
            Icon(
                Icons.Filled.Add,
                contentDescription = null,
                tint = if (startMenuOpen) Color.Black else Color.White,
                modifier = Modifier.size(24.dp),
            )
        }
        Spacer(Modifier.width(12.dp))
        // 中：任务栏胶囊（只显示已注册且已开/最小化的窗口 + 四主入口常驻）
        val pinned = listOf(
            Win2Kind.LIBRARY, Win2Kind.WORKSHOP, Win2Kind.SEARCH, Win2Kind.CONTROL,
        )
        val running = Win2Kind.entries.filter {
            it !in pinned && manager.state(it).open
        }
        Row(
            Modifier
                .height(ShellTokens.DockHeight)
                .clip(RoundedCornerShape(ShellTokens.DockCorner))
                .background(ShellTokens.GlassTint.copy(alpha = 0.72f))
                .border(0.5.dp, ShellTokens.GlassBorder, RoundedCornerShape(ShellTokens.DockCorner))
                .padding(horizontal = 10.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(4.dp),
        ) {
            for (kind in pinned + running) {
                DockIcon(
                    kind = kind,
                    running = manager.state(kind).open,
                    focused = manager.focused == kind && !manager.state(kind).minimized,
                    onClick = { manager.dockTap(kind) },
                )
            }
        }
        Spacer(Modifier.width(12.dp))
        // 右：圆形封面 + 2pt 进度环
        val coverInteraction = remember { MutableInteractionSource() }
        val progress by animateFloatAsState(
            targetValue = cover.progress.coerceIn(0f, 1f),
            label = "coverProgress",
        )
        Box(
            Modifier
                .size(48.dp)
                .pressScale(coverInteraction)
                .semantics { contentDescription = "当前曲目 ${cover.title}" }
                .clickable(interactionSource = coverInteraction, indication = null) {
                    onCoverClick()
                },
            contentAlignment = Alignment.Center,
        ) {
            Box(
                Modifier
                    .size(42.dp)
                    .clip(CircleShape)
                    .background(cover.accent.copy(alpha = 0.85f)),
                contentAlignment = Alignment.Center,
            ) {
                Icon(
                    Icons.Filled.MusicNote,
                    contentDescription = null,
                    tint = Color.White,
                    modifier = Modifier.size(20.dp),
                )
            }
            Canvas(Modifier.size(48.dp)) {
                drawArc(
                    color = Color.White.copy(alpha = 0.25f),
                    startAngle = -90f,
                    sweepAngle = 360f,
                    useCenter = false,
                    topLeft = Offset(1f, 1f),
                    size = Size(size.width - 2f, size.height - 2f),
                    style = Stroke(width = 2.dp.toPx()),
                )
                drawArc(
                    color = Color.White,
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
private fun DockIcon(
    kind: Win2Kind,
    running: Boolean,
    focused: Boolean,
    onClick: () -> Unit,
) {
    val interaction = remember(kind) { MutableInteractionSource() }
    Column(
        horizontalAlignment = Alignment.CenterHorizontally,
        modifier = Modifier
            .size(width = 46.dp, height = 50.dp)
            .pressScale(interaction)
            .clip(RoundedCornerShape(16.dp))
            .background(
                if (focused) Color.White.copy(alpha = 0.20f) else Color.Transparent,
            )
            .semantics { contentDescription = kind.title }
            .clickable(interactionSource = interaction, indication = null) { onClick() }
            .padding(top = 7.dp),
    ) {
        Icon(
            kind.icon(),
            contentDescription = null,
            tint = if (focused || running) Color.White else Color.White.copy(alpha = 0.62f),
            modifier = Modifier.size(23.dp),
        )
        Spacer(Modifier.height(4.dp))
        Box(
            Modifier
                .size(5.dp)
                .background(
                    if (running) Color.White else Color.Transparent,
                    CircleShape,
                ),
        )
    }
}

/**
 * 开始菜单：全部窗口入口 + 导入三项 + 重置布局。每项真接线：
 * 窗口项打开/聚焦对应窗口，导入项调 parent 回调。
 * 只列已注册内容的窗口（registered），未注册不露死入口。
 */
@Composable
fun StartMenu(
    visible: Boolean,
    manager: Win2Manager,
    registered: Set<Win2Kind>,
    importActions: ShellImportActions,
    landscape: Boolean,
    onDismiss: () -> Unit,
    modifier: Modifier = Modifier,
) {
    AnimatedVisibility(
        visible = visible,
        enter = fadeIn() + slideInVertically(initialOffsetY = { it / 3 }),
        exit = fadeOut() + slideOutVertically(targetOffsetY = { it / 3 }),
        modifier = modifier,
    ) {
        Column(
            Modifier
                .width(300.dp)
                .heightIn(max = 520.dp)
                .clip(RoundedCornerShape(24.dp))
                .background(ShellTokens.GlassTint.copy(alpha = 0.92f))
                .border(0.5.dp, ShellTokens.GlassBorder, RoundedCornerShape(24.dp))
                .verticalScroll(rememberScrollState())
                .padding(14.dp),
        ) {
            Text(
                "MC音乐工坊",
                color = ShellTokens.TextPrimary,
                fontSize = 17.sp,
                fontWeight = FontWeight.Bold,
            )
            Spacer(Modifier.height(10.dp))
            for (kind in Win2Kind.entries.filter { it in registered }) {
                StartMenuRow(
                    icon = kind.icon(),
                    title = kind.title,
                    subtitle = when {
                        manager.state(kind).minimized -> "已最小化"
                        manager.state(kind).open -> "运行中"
                        else -> null
                    },
                ) {
                    manager.open(kind)
                    onDismiss()
                }
            }
            Spacer(Modifier.height(8.dp))
            Box(
                Modifier
                    .fillMaxWidth()
                    .height(0.5.dp)
                    .background(Color.White.copy(alpha = 0.12f)),
            )
            Spacer(Modifier.height(8.dp))
            StartMenuRow(Icons.Filled.UploadFile, "导入 MIDI", null) {
                importActions.onImportMidi()
                onDismiss()
            }
            StartMenuRow(Icons.Filled.Waves, "导入音色 .sf2", null) {
                importActions.onImportSoundFont()
                onDismiss()
            }
            StartMenuRow(Icons.Filled.SwapHoriz, "导入同步包", null) {
                importActions.onImportSyncPackage()
                onDismiss()
            }
            StartMenuRow(Icons.Filled.Article, "重置窗口布局", null) {
                manager.resetLayout(landscape)
                onDismiss()
            }
        }
    }
}

@Composable
private fun StartMenuRow(
    icon: ImageVector,
    title: String,
    subtitle: String?,
    onClick: () -> Unit,
) {
    val interaction = remember(title) { MutableInteractionSource() }
    Row(
        Modifier
            .fillMaxWidth()
            .pressScale(interaction)
            .clip(RoundedCornerShape(14.dp))
            .clickable(interactionSource = interaction, indication = null) { onClick() }
            .padding(horizontal = 10.dp, vertical = 9.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Icon(icon, contentDescription = null, tint = Color.White, modifier = Modifier.size(21.dp))
        Spacer(Modifier.width(12.dp))
        Column(Modifier.weight(1f)) {
            Text(
                title,
                color = ShellTokens.TextPrimary,
                fontSize = 15.sp,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
            if (subtitle != null) {
                Text(subtitle, color = ShellTokens.TextSecondary, fontSize = 12.sp)
            }
        }
    }
}
