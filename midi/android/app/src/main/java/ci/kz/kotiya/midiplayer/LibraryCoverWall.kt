package ci.kz.kotiya.midiplayer

import android.content.Context
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.snap
import androidx.compose.animation.core.spring
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.Edit
import androidx.compose.material.icons.filled.GraphicEq
import androidx.compose.material.icons.filled.Pause
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material.icons.filled.Search
import androidx.compose.material.icons.filled.Sort
import androidx.compose.material.icons.filled.Star
import androidx.compose.material.icons.filled.StarBorder
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.OutlinedTextFieldDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import java.util.Locale
import kotlin.math.roundToInt
import org.json.JSONObject

/**
 * 曲库封面墙（26.4.2，与 iOS 同需求）：去掉统计格与重复导入入口，
 * 右上白色圆形 + 导入；继续播放波形卡；全部/收藏/最近筛选 + 排序；
 * LazyVerticalGrid 封面墙，封面由 Canvas 按曲目 id 哈希生成钢琴卷帘
 * 色块（黑白灰为主、莫奈淡彩点缀）；哈希文件名显示「未命名曲目 N」，
 * 长按菜单可重命名（SharedPreferences 别名，只改显示名不改文件）、
 * 收藏、删除；封面左滑收藏；搜索沉底且容器透明与窗口同底色。
 * 回调签名与旧 LibraryPanel 一致，调用处零改动。
 */

internal enum class LibraryFilter { ALL, FAVORITES, RECENT }

internal enum class LibrarySort(val label: String) {
    IMPORTED("导入时间"),
    NAME("名称"),
    DURATION("时长"),
    NOTES("音符数"),
}

// MARK: - 显示名（哈希名编号 + 别名）

private const val ALIAS_PREFS = "library_aliases"
private const val ALIAS_KEY = "aliases"

private val UUID_REGEX = Regex(
    "^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-" +
        "[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$",
)

/**
 * 文件名是否像机器哈希（导入时源文件无名/被改成哈希的曲目）：
 * 长十六进制、UUID、纯数字时间戳、长 base64 式令牌。含中文或
 * 空格的一律视为真名，不误伤正常曲名。
 */
internal fun isHashLikeTitle(title: String): Boolean {
    val t = title.trim()
    if (t.isEmpty()) return true
    if (t.any { it.code > 127 }) return false
    if (t.contains(' ')) return false
    if (UUID_REGEX.matches(t)) return true
    val hex = t.all {
        it in '0'..'9' || it in 'a'..'f' || it in 'A'..'F'
    }
    if (hex && t.length >= 16 &&
        t.any { it.isDigit() } && t.any { it.isLetter() }
    ) {
        return true
    }
    if (t.all { it.isDigit() } && t.length >= 10) return true
    return t.length >= 24 &&
        t.all { it.isLetterOrDigit() || it == '-' || it == '_' } &&
        t.any { it.isDigit() } &&
        t.any { it.isUpperCase() } &&
        t.any { it.isLowerCase() }
}

/**
 * 每首曲的显示名：别名优先；哈希名按 id 排序编号「未命名曲目 N」
 * （编号基于全库而非筛选结果，筛选/搜索时不跳号）；其余用原名。
 */
internal fun libraryDisplayNames(
    songs: List<Song>,
    aliases: Map<String, String>,
): Map<String, String> {
    val numbers = songs
        .filter { isHashLikeTitle(it.title) }
        .map { it.id }
        .sorted()
        .withIndex()
        .associate { (index, id) -> id to index + 1 }
    return songs.associate { song ->
        song.id to (
            aliases[song.id]?.takeIf { it.isNotBlank() }
                ?: numbers[song.id]?.let { "未命名曲目 $it" }
                ?: song.title
            )
    }
}

// 别名读写锁：整表 JSON 单键存储，读-改-写必须串行，
// 否则封面墙与工坊等两处并发改名会互相冲掉对方的新别名。
private val aliasLock = Any()

internal fun loadLibraryAliases(context: Context): Map<String, String> =
    synchronized(aliasLock) { loadLibraryAliasesLocked(context) }

private fun loadLibraryAliasesLocked(
    context: Context,
): Map<String, String> {
    val prefs = context.getSharedPreferences(ALIAS_PREFS, Context.MODE_PRIVATE)
    val raw = prefs.getString(ALIAS_KEY, null)
    if (raw.isNullOrBlank()) return emptyMap()
    return try {
        val obj = JSONObject(raw)
        val result = mutableMapOf<String, String>()
        for (key in obj.keys()) {
            val value = obj.optString(key, "")
            if (value.isNotBlank()) result[key] = value
        }
        result
    } catch (_: Exception) {
        // 损坏先备份再清空，与 PlaybackMemory 同口径，不无声冲掉原文
        CorruptDataBackup.backup(prefs, ALIAS_KEY, raw)
        prefs.edit().putString(ALIAS_KEY, "{}").commit()
        emptyMap()
    }
}


/**
 * 单曲别名更新：锁内重读最新整表、只改这一键、同步落盘，
 * 返回合并后的最新表供 UI 刷新。[alias] 为 null/空白 = 恢复默认名。
 * 别名仍以本机路径 id 为键：文件被移动/改名后别名失效
 * （需 LibraryStore.migrate 钩子同步迁移，属其他文件任务）；
 * 已删曲目的别名不清理——回收站恢复后同路径别名应保留。
 */
internal fun updateLibraryAlias(
    context: Context,
    songId: String,
    alias: String?,
): Map<String, String> = synchronized(aliasLock) {
    val current = loadLibraryAliasesLocked(context).toMutableMap()
    val value = alias?.trim().orEmpty()
    if (value.isEmpty()) {
        current.remove(songId)
    } else {
        current[songId] = value
    }
    context.getSharedPreferences(ALIAS_PREFS, Context.MODE_PRIVATE)
        .edit()
        .putString(ALIAS_KEY, JSONObject(current).toString())
        .commit()
    current
}

// MARK: - 封面生成（id 哈希 -> 卷帘色块）

/** 确定性 PRNG（xorshift64）：同一 id 永远同一张封面/波形。 */
private class CoverRandom(seedSource: String) {
    private var seed: Long =
        (seedSource.hashCode().toLong() shl 32) or 0x2545F491L

    fun nextFloat(): Float {
        seed = seed xor (seed shl 13)
        seed = seed xor (seed ushr 7)
        seed = seed xor (seed shl 17)
        return ((seed ushr 40) and 0xFFFFFFL).toFloat() /
            0x1000000.toFloat()
    }

    fun nextInt(bound: Int): Int =
        (nextFloat() * bound).toInt().coerceIn(0, bound - 1)
}

/** 卷帘音符块：归一化坐标，colorIndex 0..3 灰阶、4.. 莫奈淡彩。 */
private data class CoverBlock(
    val x: Float,
    val y: Float,
    val w: Float,
    val h: Float,
    val colorIndex: Int,
    val alpha: Float,
)

private fun coverBlocks(seedSource: String): List<CoverBlock> {
    val random = CoverRandom(seedSource)
    val rows = 9
    val blocks = mutableListOf<CoverBlock>()
    for (row in 0 until rows) {
        var x = random.nextFloat() * 0.12f
        val count = 2 + random.nextInt(3)
        repeat(count) {
            val w = 0.08f + random.nextFloat() * 0.26f
            if (x + w > 0.97f) return@repeat
            // 约四分之一淡彩，其余黑白灰
            val colorIndex = if (random.nextFloat() < 0.26f) {
                4 + random.nextInt(MONET_PASTELS.size)
            } else {
                random.nextInt(4)
            }
            blocks += CoverBlock(
                x = x,
                y = (row + 0.19f) / rows,
                w = w,
                h = 0.62f / rows,
                colorIndex = colorIndex,
                alpha = 0.55f + random.nextFloat() * 0.45f,
            )
            x += w + 0.04f + random.nextFloat() * 0.14f
        }
    }
    return blocks
}

/** 莫奈淡彩：低饱和粉/蓝/紫/绿/黄，只作封面点缀。 */
private val MONET_PASTELS = listOf(
    Color(0xFFE3C6C6),
    Color(0xFFB9CBD8),
    Color(0xFFC9C3E0),
    Color(0xFFC2D4C0),
    Color(0xFFE6DCBE),
)

@Composable
private fun LibraryCoverArt(songId: String, modifier: Modifier = Modifier) {
    val blocks = remember(songId) { coverBlocks(songId) }
    val dark = Win.isDark
    // 灰阶表只随明暗变化，remember 后 Canvas 每绘不再新建 List
    val greys = remember(dark) {
        if (dark) {
            listOf(
                Color(0xFFF2F2F2), Color(0xFFC9C9CF),
                Color(0xFF8A8A92), Color(0xFF55555E),
            )
        } else {
            listOf(
                Color(0xFF1A1A1E), Color(0xFF3D3D44),
                Color(0xFF7A7A84), Color(0xFFB4B4BC),
            )
        }
    }
    Canvas(modifier) {
        // 底：中性灰渐变（深色近黑、浅色近白），明暗随 id 微变
        val shade = (songId.hashCode() and 0xFF) / 255f
        val top = if (dark) {
            Color(0xFF232329).copy(alpha = 0.85f + shade * 0.15f)
        } else {
            Color(0xFFF4F4F7)
        }
        val bottom = if (dark) Color(0xFF121216) else Color(0xFFDEDEE4)
        drawRect(Brush.verticalGradient(listOf(top, bottom)))
        // 卷帘横格线
        val lane = if (dark) {
            Color.White.copy(alpha = 0.06f)
        } else {
            Color.Black.copy(alpha = 0.06f)
        }
        for (row in 1 until 9) {
            val y = size.height * row / 9f
            drawLine(lane, Offset(0f, y), Offset(size.width, y), 1f)
        }
        // 音符块
        val radius = CornerRadius(size.minDimension * 0.018f)
        for (block in blocks) {
            val base = if (block.colorIndex < 4) {
                greys[block.colorIndex]
            } else {
                MONET_PASTELS[block.colorIndex - 4]
            }
            drawRoundRect(
                color = base.copy(
                    alpha = block.alpha * if (dark) 0.9f else 1f,
                ),
                topLeft = Offset(
                    block.x * size.width, block.y * size.height,
                ),
                size = Size(
                    block.w * size.width, block.h * size.height,
                ),
                cornerRadius = radius,
            )
        }
        // 底部压暗，徽标/文字压在封面上也读得清
        drawRect(
            Brush.verticalGradient(
                listOf(
                    Color.Transparent,
                    Color.Black.copy(alpha = if (dark) 0.22f else 0.10f),
                ),
                startY = size.height * 0.55f,
                endY = size.height,
            ),
        )
    }
}

/** 继续播放波形：id 哈希定高，已播部分主色、未播部分淡灰。 */
@Composable
private fun LibraryWaveform(
    songId: String,
    fraction: Float,
    modifier: Modifier = Modifier,
) {
    val heights = remember(songId) {
        val random = CoverRandom(songId)
        val raw = List(36) { 0.25f + random.nextFloat() * 0.75f }
        // 相邻平均一次，波形不毛糙
        raw.mapIndexed { index, value ->
            val prev = raw.getOrElse(index - 1) { value }
            val next = raw.getOrElse(index + 1) { value }
            (prev + value * 2f + next) / 4f
        }
    }
    val played = Win.TextMain
    val pending = Win.TextDim.copy(alpha = 0.35f)
    Canvas(modifier) {
        val step = size.width / heights.size
        val barWidth = step * 0.52f
        heights.forEachIndexed { index, height ->
            val barHeight = (height * size.height).coerceAtLeast(3f)
            val x = step * index + step / 2f
            drawLine(
                color = if (index.toFloat() / heights.size < fraction) {
                    played
                } else {
                    pending
                },
                start = Offset(x, (size.height - barHeight) / 2f),
                end = Offset(x, (size.height + barHeight) / 2f),
                strokeWidth = barWidth,
                cap = StrokeCap.Round,
            )
        }
    }
}

// MARK: - 曲库面板

@Composable
internal fun LibraryCoverWallPanel(
    songs: List<Song>,
    state: PlayerState,
    query: String,
    onQueryChange: (String) -> Unit,
    onPlaySong: (Song) -> Unit,
    onDeleteSong: (Song) -> Unit,
    onImportMidi: () -> Unit,
    favoritesOnly: Boolean,
    onFavoritesOnlyChange: (Boolean) -> Unit,
) {
    val context = LocalContext.current
    val favorites by PlaybackMemory.favorites.collectAsState()
    val lastPlayed by PlaybackMemory.lastPlayed.collectAsState()
    val resumeMap by PlaybackMemory.resume.collectAsState()

    var aliases by remember { mutableStateOf(loadLibraryAliases(context)) }
    // 曲库变化时重读别名：别处（如工坊）改的别名不再被本面板旧表冲掉
    LaunchedEffect(songs) {
        aliases = loadLibraryAliases(context)
    }
    val displayNames = remember(songs, aliases) {
        libraryDisplayNames(songs, aliases)
    }

    // 筛选单一真源：savedFilterName 只记面板选择（可恢复），
    // 外部收藏直达开关 favoritesOnly 派生覆盖，不再双向 effect
    // 互相同步互相吞状态。规则：
    //  - favoritesOnly=true -> 显示收藏（saved 的全部/最近保留，
    //    外部关掉后自动回到原筛选）；
    //  - favoritesOnly=false 且 saved=收藏 -> 显示全部
    //    （收藏只能由开关进入，关掉即退出，不残留）；
    //  - 其余显示 saved。进程恢复后两者组合也自洽。
    var savedFilterName by rememberSaveable {
        mutableStateOf(LibraryFilter.ALL.name)
    }
    val savedFilter = LibraryFilter.entries
        .firstOrNull { it.name == savedFilterName } ?: LibraryFilter.ALL
    val filter = when {
        favoritesOnly -> LibraryFilter.FAVORITES
        savedFilter == LibraryFilter.FAVORITES -> LibraryFilter.ALL
        else -> savedFilter
    }
    var sortName by rememberSaveable {
        mutableStateOf(LibrarySort.IMPORTED.name)
    }
    val sort = LibrarySort.entries
        .firstOrNull { it.name == sortName } ?: LibrarySort.IMPORTED

    fun selectFilter(next: LibraryFilter) {
        savedFilterName = next.name
        // 与工具栏/开始菜单「收藏」直达共用同一开关，保持同步
        onFavoritesOnlyChange(next == LibraryFilter.FAVORITES)
    }

    // 继续播放：当前曲优先，否则最近播放第一首（须仍在曲库）
    val continueSong = remember(songs, state.currentSong, lastPlayed) {
        val byId = songs.associateBy { it.id }
        // 最近一首已删/进回收站（记忆按原路径保留）时回落到
        // 下一首仍在曲库的最近播放，不整卡消失（同 iOS）。
        state.currentSong?.id?.let { byId[it] }
            ?: lastPlayed.entries
                .sortedByDescending { it.value }
                .firstNotNullOfOrNull { byId[it.key] }
    }

    // 过滤/搜索/排序只在输入变化时重算（断点落盘会触发重组）
    val visible = remember(
        songs, query, filter, favorites, lastPlayed, sort, displayNames,
    ) {
        val q = query.trim()
        var result = songs.filter { song ->
            val inFilter = when (filter) {
                LibraryFilter.ALL -> true
                LibraryFilter.FAVORITES -> song.id in favorites
                LibraryFilter.RECENT -> song.id in lastPlayed
            }
            inFilter && (
                q.isEmpty() ||
                    (displayNames[song.id] ?: song.title)
                        .contains(q, ignoreCase = true) ||
                    song.title.contains(q, ignoreCase = true)
                )
        }
        result = when {
            // 「最近」本身就是时间序，不再叠加排序
            filter == LibraryFilter.RECENT ->
                result.sortedByDescending { lastPlayed[it.id] ?: 0.0 }
            sort == LibrarySort.NAME -> result.sortedBy {
                (displayNames[it.id] ?: it.title)
                    .lowercase(Locale.ROOT)
            }
            sort == LibrarySort.DURATION ->
                result.sortedByDescending { it.duration }
            sort == LibrarySort.NOTES ->
                result.sortedByDescending { it.noteCount }
            // 导入时间：曲库扫描已按文件修改时间倒序，保持原序
            else -> result
        }
        result
    }

    // 断点读已订阅快照（与 PlaybackMemory.resumePosition 同规则：
    // <3s 或距结尾 <3s 视为无断点），变化时面板自动重组
    fun resumeAtOf(song: Song): Double {
        val pos = resumeMap[song.id] ?: return 0.0
        return if (pos >= 3 &&
            (song.duration <= 0 || pos < song.duration - 3)
        ) {
            pos
        } else {
            0.0
        }
    }

    // 重命名状态可恢复：只存曲目 id + 草稿文本，旋转/进程重建不丢输入
    var renameTargetId by rememberSaveable { mutableStateOf<String?>(null) }
    var renameText by rememberSaveable { mutableStateOf("") }
    val renameTarget = songs.firstOrNull { it.id == renameTargetId }

    // 格子回调稳定化：以 Song 为参的单例 lambda，网格重组时
    // 不再每格新建闭包，格子可跳过无谓重组
    val currentAliases by rememberUpdatedState(aliases)
    val onToggleFavoriteSong = remember {
        { song: Song -> PlaybackMemory.toggleFavorite(song.id) }
    }
    val onRenameSong = remember {
        { song: Song ->
            renameText = currentAliases[song.id]
                ?: if (isHashLikeTitle(song.title)) {
                    ""
                } else {
                    song.title
                }
            renameTargetId = song.id
        }
    }

    Column(
        Modifier.fillMaxSize().padding(horizontal = 12.dp, vertical = 10.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        // 头部：标题 + 右上白色圆形导入（唯一导入入口）
        ModuleEnter(0) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f)) {
                    Text(
                        "曲库",
                        color = Win.TextMain,
                        fontSize = 21.sp,
                        fontWeight = FontWeight.ExtraBold,
                        maxLines = 1,
                    )
                    Text(
                        "LIBRARY · ${songs.size} 首",
                        color = Win.TextDim,
                        fontSize = 10.sp,
                        letterSpacing = 2.sp,
                        maxLines = 1,
                    )
                }
                val importInteraction = remember { MutableInteractionSource() }
                val importPressed by importInteraction
                    .collectIsPressedAsState()
                val importScale by animateFloatAsState(
                    if (importPressed) WIN_PRESS_SCALE else 1f,
                    spring(dampingRatio = 0.6f, stiffness = 600f),
                    label = "importScale",
                )
                Box(
                    Modifier.size(44.dp)
                        .graphicsLayer {
                            scaleX = importScale
                            scaleY = importScale
                        }
                        .clip(CircleShape)
                        .background(Color.White)
                        .border(1.dp, Win.Border, CircleShape)
                        .semantics { contentDescription = "导入 MIDI" }
                        .clickable(
                            interactionSource = importInteraction,
                            indication = null,
                            role = Role.Button,
                            onClick = onImportMidi,
                        ),
                    contentAlignment = Alignment.Center,
                ) {
                    Icon(
                        Icons.Filled.Add,
                        contentDescription = null,
                        tint = Color.Black,
                        modifier = Modifier.size(24.dp),
                    )
                }
            }
        }

        // 继续播放波形卡（搜索时让位给结果）
        if (continueSong != null && query.isBlank()) {
            ModuleEnter(1) {
                LibraryContinueCard(
                    song = continueSong,
                    displayName = displayNames[continueSong.id]
                        ?: continueSong.title,
                    isCurrent = state.currentSong?.id == continueSong.id,
                    isPlaying = state.isPlaying &&
                        state.currentSong?.id == continueSong.id,
                    resumeAt = resumeAtOf(continueSong),
                    onPlay = { onPlaySong(continueSong) },
                )
            }
        }

        // 筛选 + 排序
        ModuleEnter(2) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                WinCapsuleTabs(
                    labels = listOf("全部", "收藏", "最近"),
                    selectedIndex = filter.ordinal,
                    modifier = Modifier.weight(1f),
                ) { index -> selectFilter(LibraryFilter.entries[index]) }
                var sortExpanded by remember { mutableStateOf(false) }
                // 「最近」固定时间序：排序器禁用置灰，不假装可点生效
                val sortEnabled = filter != LibraryFilter.RECENT
                Box {
                    Row(
                        Modifier.height(40.dp)
                            .clip(WinRadius.Capsule)
                            .background(Win.PanelHigh)
                            .border(1.dp, Win.Border, WinRadius.Capsule)
                            .clickable(enabled = sortEnabled) {
                                sortExpanded = true
                            }
                            .padding(horizontal = 12.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(5.dp),
                    ) {
                        Icon(
                            Icons.Filled.Sort,
                            contentDescription = "排序",
                            tint = Win.TextDim,
                            modifier = Modifier.size(17.dp),
                        )
                        Text(
                            if (sortEnabled) sort.label else "最近播放",
                            color = if (sortEnabled) {
                                Win.TextMain
                            } else {
                                Win.TextDisabled
                            },
                            fontSize = 13.sp,
                            maxLines = 1,
                        )
                    }
                    DropdownMenu(
                        expanded = sortExpanded,
                        onDismissRequest = { sortExpanded = false },
                        containerColor = Win.DialogGlass,
                    ) {
                        LibrarySort.entries.forEach { option ->
                            DropdownMenuItem(
                                text = {
                                    Text(
                                        option.label,
                                        color = if (option == sort) {
                                            Win.TextMain
                                        } else {
                                            Win.TextDim
                                        },
                                        fontWeight = if (option == sort) {
                                            FontWeight.Bold
                                        } else {
                                            FontWeight.Normal
                                        },
                                    )
                                },
                                onClick = {
                                    sortName = option.name
                                    sortExpanded = false
                                },
                            )
                        }
                    }
                }
            }
        }

        // 封面墙 / 空状态
        if (visible.isEmpty()) {
            Box(
                Modifier.weight(1f).fillMaxWidth(),
                contentAlignment = Alignment.Center,
            ) {
                Column(
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    Text(
                        when {
                            songs.isEmpty() ->
                                "曲库是空的，点右上角 + 导入 MIDI"
                            query.isNotBlank() ->
                                "没有匹配「${query.trim()}」的曲目"
                            filter == LibraryFilter.FAVORITES ->
                                "还没有收藏，左滑封面或长按曲目收藏"
                            filter == LibraryFilter.RECENT ->
                                "还没有播放记录，点一首封面开始听"
                            else -> "没有曲目"
                        },
                        color = Win.TextDim,
                        fontSize = 13.sp,
                    )
                    // 空状态出口（同 iOS）：清除搜索 / 看全部
                    if (query.isNotBlank()) {
                        Box(
                            Modifier.clip(WinRadius.Capsule)
                                .background(Win.PanelHigh)
                                .border(1.dp, Win.Border, WinRadius.Capsule)
                                .clickable { onQueryChange("") }
                                .padding(horizontal = 14.dp, vertical = 8.dp),
                        ) {
                            Text(
                                "清除搜索", color = Win.TextMain,
                                fontSize = 12.sp,
                            )
                        }
                    } else if (filter != LibraryFilter.ALL &&
                        songs.isNotEmpty()
                    ) {
                        Box(
                            Modifier.clip(WinRadius.Capsule)
                                .background(Win.PanelHigh)
                                .border(1.dp, Win.Border, WinRadius.Capsule)
                                .clickable {
                                    selectFilter(LibraryFilter.ALL)
                                }
                                .padding(horizontal = 14.dp, vertical = 8.dp),
                        ) {
                            Text(
                                "看全部曲目", color = Win.TextMain,
                                fontSize = 12.sp,
                            )
                        }
                    }
                }
            }
        } else {
            LazyVerticalGrid(
                columns = GridCells.Adaptive(minSize = 118.dp),
                modifier = Modifier.weight(1f).fillMaxWidth(),
                contentPadding = PaddingValues(bottom = 4.dp),
                horizontalArrangement = Arrangement.spacedBy(10.dp),
                verticalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                items(visible, key = { it.id }) { song ->
                    LibraryCoverCell(
                        song = song,
                        displayName = displayNames[song.id] ?: song.title,
                        isCurrent = state.currentSong?.id == song.id,
                        isPlaying = state.isPlaying &&
                            state.currentSong?.id == song.id,
                        isFavorite = song.id in favorites,
                        resumeAt = if (state.currentSong?.id == song.id) {
                            0.0
                        } else {
                            resumeAtOf(song)
                        },
                        onPlay = onPlaySong,
                        onToggleFavorite = onToggleFavoriteSong,
                        onRename = onRenameSong,
                        onDelete = onDeleteSong,
                    )
                }
            }
        }

        // 搜索沉底：容器透明，与窗口同底色，只留描边
        OutlinedTextField(
            value = query,
            onValueChange = onQueryChange,
            placeholder = { Text("搜索曲目", color = Win.TextDim) },
            leadingIcon = {
                Icon(Icons.Filled.Search, null, tint = Win.TextDim)
            },
            trailingIcon = if (query.isNotEmpty()) {
                {
                    IconButton(onClick = { onQueryChange("") }) {
                        Icon(
                            Icons.Filled.Close, "清除搜索",
                            tint = Win.TextDim,
                        )
                    }
                }
            } else {
                null
            },
            singleLine = true,
            shape = WinRadius.Capsule,
            colors = OutlinedTextFieldDefaults.colors(
                focusedContainerColor = Color.Transparent,
                unfocusedContainerColor = Color.Transparent,
                focusedBorderColor = Win.TextMain,
                unfocusedBorderColor = Win.Border,
                focusedTextColor = Win.TextMain,
                unfocusedTextColor = Win.TextMain,
                cursorColor = Win.TextMain,
            ),
            modifier = Modifier.fillMaxWidth().height(50.dp),
        )
    }

    // 重命名：只写别名（SharedPreferences），不改文件/路径，
    // 收藏/最近/断点按 id 挂载不受影响
    renameTarget?.let { song ->
        AlertDialog(
            onDismissRequest = { renameTargetId = null },
            containerColor = Win.DialogGlass,
            titleContentColor = Win.TextMain,
            textContentColor = Win.TextDim,
            title = { Text("重命名曲目") },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    OutlinedTextField(
                        value = renameText,
                        onValueChange = { renameText = it },
                        placeholder = {
                            Text(
                                displayNames[song.id] ?: song.title,
                                color = Win.TextDim,
                            )
                        },
                        singleLine = true,
                        shape = WinRadius.Inner,
                        colors = OutlinedTextFieldDefaults.colors(
                            focusedContainerColor = Win.PanelHigh,
                            unfocusedContainerColor = Win.PanelHigh,
                            focusedBorderColor = Win.TextMain,
                            unfocusedBorderColor = Win.ButtonBorder,
                            focusedTextColor = Win.TextMain,
                            unfocusedTextColor = Win.TextMain,
                            cursorColor = Win.TextMain,
                        ),
                        modifier = Modifier.fillMaxWidth(),
                    )
                    Text(
                        "只改曲库显示名，不改文件；清空保存恢复默认名。",
                        fontSize = 12.sp,
                        color = Win.TextDim,
                    )
                    if (song.id in aliases) {
                        TextButton(
                            onClick = {
                                aliases = updateLibraryAlias(
                                    context, song.id, null,
                                )
                                renameTargetId = null
                            },
                        ) {
                            Text("恢复默认名", color = Win.TextDim)
                        }
                    }
                }
            },
            confirmButton = {
                TextButton(
                    onClick = {
                        aliases = updateLibraryAlias(
                            context, song.id, renameText,
                        )
                        renameTargetId = null
                    },
                ) {
                    Text(
                        "保存",
                        color = Win.TextMain,
                        fontWeight = FontWeight.Bold,
                    )
                }
            },
            dismissButton = {
                TextButton(onClick = { renameTargetId = null }) {
                    Text("取消", color = Win.TextDim)
                }
            },
        )
    }
}

/** 继续播放卡：封面缩略 + 波形进度 + 白色圆形播放键，整卡可点。 */
@Composable
private fun LibraryContinueCard(
    song: Song,
    displayName: String,
    isCurrent: Boolean,
    isPlaying: Boolean,
    resumeAt: Double,
    onPlay: () -> Unit,
) {
    // 进度只在叶子卡订阅（窗口不可见时为静态快照，见 rememberPositionState）
    val position by rememberPositionState()
    val shownPosition = if (isCurrent) position else resumeAt
    val fraction = if (song.duration > 0) {
        (shownPosition / song.duration).toFloat().coerceIn(0f, 1f)
    } else {
        0f
    }
    // 2ONE 大卡：整幅封面 + 底部压暗渐变 + 左下小标签/
    // 超大粗标题/小胶囊 + 右下白色大圆播放键
    Box(
        Modifier.fillMaxWidth().height(230.dp)
            .clip(WinRadius.Card)
            .border(1.dp, Color.White.copy(alpha = 0.22f), WinRadius.Card)
            .clickable(onClick = onPlay),
    ) {
        LibraryCoverArt(song.id, Modifier.fillMaxSize())
        Box(
            Modifier.fillMaxSize().background(
                Brush.verticalGradient(
                    listOf(
                        Color.Transparent,
                        Color.Black.copy(alpha = 0.72f),
                    ),
                ),
            ),
        )
        Column(
            Modifier.align(Alignment.BottomStart)
                .padding(start = 18.dp, end = 84.dp, bottom = 16.dp),
            verticalArrangement = Arrangement.spacedBy(4.dp),
        ) {
            Text(
                if (isPlaying) "继续播放 · 播放中" else "继续播放",
                color = Color.White.copy(alpha = 0.85f),
                fontSize = 12.sp,
                fontWeight = FontWeight.SemiBold,
                maxLines = 1,
            )
            Text(
                displayName,
                color = Color.White,
                fontSize = 26.sp,
                lineHeight = 30.sp,
                fontWeight = FontWeight.Black,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis,
            )
            Row(
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text(
                    "MIDI",
                    color = Color.White,
                    fontSize = 10.sp,
                    fontWeight = FontWeight.Bold,
                    modifier = Modifier
                        .clip(WinRadius.Small)
                        .background(Color.White.copy(alpha = 0.22f))
                        .padding(horizontal = 7.dp, vertical = 2.dp),
                )
                Text(
                    formatTime(shownPosition) + " / " +
                        formatTime(song.duration) +
                        if (!isCurrent && resumeAt > 0) {
                            " · 断点续播"
                        } else {
                            ""
                        },
                    color = Color.White.copy(alpha = 0.85f),
                    fontSize = 12.sp,
                    maxLines = 1,
                )
            }
            LibraryWaveform(
                songId = song.id,
                fraction = fraction,
                modifier = Modifier.fillMaxWidth().height(22.dp),
            )
        }
        Box(
            Modifier.align(Alignment.BottomEnd)
                .padding(end = 16.dp, bottom = 16.dp)
                .size(54.dp)
                .clip(CircleShape)
                .background(Color.White)
                .semantics {
                    contentDescription = if (isPlaying) "暂停" else "播放"
                }
                .clickable(role = Role.Button, onClick = onPlay),
            contentAlignment = Alignment.Center,
        ) {
            Icon(
                if (isPlaying) Icons.Filled.Pause else Icons.Filled.PlayArrow,
                contentDescription = null,
                tint = Color.Black,
                modifier = Modifier.size(26.dp),
            )
        }
    }
    // 圆点指示（2ONE）：当前卡实心、其余空心弱化
    Row(
        Modifier.fillMaxWidth().padding(top = 10.dp),
        horizontalArrangement = Arrangement.Center,
    ) {
        repeat(7) { i ->
            Box(
                Modifier.padding(horizontal = 3.dp).size(6.dp)
                    .clip(CircleShape)
                    .background(
                        if (i == 0) {
                            Win.TextMain
                        } else {
                            Win.TextMain.copy(alpha = 0.30f)
                        },
                    ),
            )
        }
    }
}

/**
 * 封面墙单格：点按播放、长按菜单（播放/收藏/重命名/删除）、
 * 左滑封面收藏（手势实现，松手回弹；不真 dismiss，网格里最稳）。
 */
@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun LibraryCoverCell(
    song: Song,
    displayName: String,
    isCurrent: Boolean,
    isPlaying: Boolean,
    isFavorite: Boolean,
    resumeAt: Double,
    onPlay: (Song) -> Unit,
    onToggleFavorite: (Song) -> Unit,
    onRename: (Song) -> Unit,
    onDelete: (Song) -> Unit,
) {
    var menuExpanded by remember { mutableStateOf(false) }
    var dragging by remember { mutableStateOf(false) }
    var dragX by remember { mutableStateOf(0f) }
    val density = LocalDensity.current
    val maxDragPx = with(density) { 76.dp.toPx() }
    val thresholdPx = with(density) { 52.dp.toPx() }
    // 拖动中 snap 跟手，松手 spring 回弹
    val offsetX by animateFloatAsState(
        targetValue = if (dragging) dragX else 0f,
        animationSpec = if (dragging) {
            snap()
        } else {
            spring(dampingRatio = 0.8f, stiffness = 420f)
        },
        label = "coverSwipe",
    )

    Box(Modifier.fillMaxWidth()) {
        // 左滑露出层：只占封面方块区，标题区不透底
        Box(
            Modifier.fillMaxWidth()
                .aspectRatio(1f)
                .clip(WinRadius.Inner)
                .background(Win.SelectedSoft),
            contentAlignment = Alignment.CenterEnd,
        ) {
            Column(
                Modifier.padding(end = 9.dp),
                horizontalAlignment = Alignment.CenterHorizontally,
            ) {
                Icon(
                    if (isFavorite) {
                        Icons.Filled.Star
                    } else {
                        Icons.Filled.StarBorder
                    },
                    contentDescription = null,
                    tint = Win.TextMain,
                    modifier = Modifier.size(20.dp),
                )
                Text(
                    if (isFavorite) "取消" else "收藏",
                    color = Win.TextMain,
                    fontSize = 11.sp,
                    maxLines = 1,
                )
            }
        }
        Column(
            Modifier.offset { IntOffset(offsetX.roundToInt(), 0) }
                .pointerInput(song.id) {
                    detectHorizontalDragGestures(
                        onDragStart = {
                            dragging = true
                            dragX = 0f
                        },
                        onDragEnd = {
                            val shouldToggle = dragX <= -thresholdPx
                            dragging = false
                            dragX = 0f
                            if (shouldToggle) onToggleFavorite(song)
                        },
                        onDragCancel = {
                            dragging = false
                            dragX = 0f
                        },
                        onHorizontalDrag = { change, dragAmount ->
                            val target = (dragX + dragAmount)
                                .coerceIn(-maxDragPx, 0f)
                            if (target != dragX) {
                                change.consume()
                                dragX = target
                            }
                        },
                    )
                }
                .combinedClickable(
                    onClick = { onPlay(song) },
                    onLongClick = { menuExpanded = true },
                ),
            verticalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Box(
                Modifier.fillMaxWidth()
                    .aspectRatio(1f)
                    .clip(WinRadius.Inner)
                    .then(
                        if (isCurrent) {
                            Modifier.border(
                                2.dp, Win.TextMain, WinRadius.Inner,
                            )
                        } else {
                            Modifier.border(
                                1.dp, Win.Border, WinRadius.Inner,
                            )
                        },
                    ),
            ) {
                LibraryCoverArt(song.id, Modifier.fillMaxSize())
                if (isFavorite) {
                    Box(
                        Modifier.align(Alignment.TopEnd)
                            .padding(6.dp)
                            .size(22.dp)
                            .clip(CircleShape)
                            .background(Color.Black.copy(alpha = 0.45f)),
                        contentAlignment = Alignment.Center,
                    ) {
                        Icon(
                            Icons.Filled.Star,
                            contentDescription = "已收藏",
                            tint = Color.White,
                            modifier = Modifier.size(13.dp),
                        )
                    }
                }
                if (isCurrent) {
                    Row(
                        Modifier.align(Alignment.BottomStart)
                            .padding(6.dp)
                            .clip(WinRadius.Capsule)
                            .background(Color.Black.copy(alpha = 0.55f))
                            .padding(horizontal = 7.dp, vertical = 3.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(3.dp),
                    ) {
                        Icon(
                            if (isPlaying) {
                                Icons.Filled.GraphicEq
                            } else {
                                Icons.Filled.PlayArrow
                            },
                            contentDescription = null,
                            tint = Color.White,
                            modifier = Modifier.size(12.dp),
                        )
                        Text(
                            if (isPlaying) "播放中" else "已打开",
                            color = Color.White,
                            fontSize = 10.sp,
                            maxLines = 1,
                        )
                    }
                }
            }
            Column {
                Text(
                    displayName,
                    color = Win.TextMain,
                    fontSize = 13.sp,
                    fontWeight = if (isCurrent) {
                        FontWeight.Bold
                    } else {
                        FontWeight.Medium
                    },
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
                Text(
                    if (resumeAt > 0) {
                        "续播 " + formatTime(resumeAt) + " · " +
                            formatTime(song.duration)
                    } else {
                        song.subtitle
                    },
                    color = Win.TextDim,
                    fontSize = 11.sp,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
        }
        DropdownMenu(
            expanded = menuExpanded,
            onDismissRequest = { menuExpanded = false },
            containerColor = Win.DialogGlass,
        ) {
            DropdownMenuItem(
                text = { Text("播放", color = Win.TextMain) },
                leadingIcon = {
                    Icon(
                        Icons.Filled.PlayArrow, null, tint = Win.TextDim,
                    )
                },
                onClick = {
                    menuExpanded = false
                    onPlay(song)
                },
            )
            DropdownMenuItem(
                text = {
                    Text(
                        if (isFavorite) "取消收藏" else "收藏",
                        color = Win.TextMain,
                    )
                },
                leadingIcon = {
                    Icon(
                        if (isFavorite) {
                            Icons.Filled.Star
                        } else {
                            Icons.Filled.StarBorder
                        },
                        null,
                        tint = Win.TextDim,
                    )
                },
                onClick = {
                    menuExpanded = false
                    onToggleFavorite(song)
                },
            )
            DropdownMenuItem(
                text = { Text("重命名", color = Win.TextMain) },
                leadingIcon = {
                    Icon(Icons.Filled.Edit, null, tint = Win.TextDim)
                },
                onClick = {
                    menuExpanded = false
                    onRename(song)
                },
            )
            DropdownMenuItem(
                text = { Text("删除", color = Win.Danger) },
                leadingIcon = {
                    Icon(Icons.Filled.Delete, null, tint = Win.Danger)
                },
                onClick = {
                    menuExpanded = false
                    onDelete(song)
                },
            )
        }
    }
}
