package ci.kz.kotiya.midiplayer.ui2

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableDoubleStateOf
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import ci.kz.kotiya.midiplayer.GmNames
import ci.kz.kotiya.midiplayer.ParsedMidi
import ci.kz.kotiya.midiplayer.ScoreRenderer
import ci.kz.kotiya.midiplayer.Win
import ci.kz.kotiya.midiplayer.core2.CoreChannelInfo
import ci.kz.kotiya.midiplayer.core2.CoreLibrary
import ci.kz.kotiya.midiplayer.core2.CorePlayer
import ci.kz.kotiya.midiplayer.core2.CorePlayerState
import ci.kz.kotiya.midiplayer.core2.coreFormatTime
import java.io.File
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * UI2 面板（安卓全重建路3）：音轨 / 卷帘 / 混音 / 五线谱。
 * 数据源与当前播放曲同步：无播放曲时单行提示+去曲库按钮，
 * 禁 6 宫格死按钮。每个控件直连 CorePlayer 真接线。
 * 窗内一层玻璃：面板卡实色，模糊只在窗口层（25%）。
 */

private val Ui2TrackColors = listOf(
    Color(0xFF38BDF8), Color(0xFFF472B6), Color(0xFF34D399),
    Color(0xFFFBBF24), Color(0xFFA78BFA), Color(0xFFFB7185),
    Color(0xFF22D3EE), Color(0xFFA3E635), Color(0xFFF97316),
    Color(0xFF94A3B8), Color(0xFF60A5FA), Color(0xFFE879F9),
    Color(0xFF2DD4BF), Color(0xFFFACC15), Color(0xFF818CF8),
    Color(0xFFF87171),
)

private fun ui2InstrumentName(ch: CoreChannelInfo): String =
    if (ch.isDrums) "鼓组" else GmNames.nameForProgram(ch.program)

/** 无 library 参数时的显示名：去哈希前缀，纯哈希名不裸露。 */
private fun ui2TrackDisplayTitle(title: String): String =
    CoreLibrary.stripHashPrefix(title) ?: "未命名曲目"

@Composable
internal fun Ui2EmptyPanel(
    title: String,
    onGoLibrary: () -> Unit,
) {
    Column(
        Modifier.fillMaxSize().padding(20.dp),
        verticalArrangement = Arrangement.Center,
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Text(title, color = Win.TextMain, fontSize = 18.sp,
            fontWeight = FontWeight.Bold)
        Spacer(Modifier.height(8.dp))
        Text("先在曲库打开一首曲目，这里实时跟随播放。",
            color = Win.TextDim, fontSize = 13.sp)
        Spacer(Modifier.height(16.dp))
        Ui2PrimaryButton("去曲库选一首") { onGoLibrary() }
    }
}

@Composable
private fun rememberUi2State(): CorePlayerState {
    val state by CorePlayer.state.collectAsState()
    return state
}

/** 帧时钟进度（播放中逐帧，暂停静止不烧帧）。 */
@Composable
private fun rememberUi2Position(playing: Boolean): Double {
    var pos by remember { mutableDoubleStateOf(CorePlayer.positionNow()) }
    LaunchedEffect(playing) {
        pos = CorePlayer.positionNow()
        while (playing) {
            withFrameNanos { }
            pos = CorePlayer.positionNow()
        }
    }
    return pos
}

// ---------------- 音轨 ----------------

@Composable
internal fun Ui2TracksPanel(onGoLibrary: () -> Unit) {
    val state = rememberUi2State()
    val parsed = state.parsed
    if (parsed == null || state.currentTrack == null) {
        Ui2EmptyPanel("未打开曲目", onGoLibrary)
        return
    }
    val position = rememberUi2Position(state.isPlaying)
    // 活跃通道整表算一次（activeAt 二分定位），不在循环里 remember
    val activeChannels = remember(parsed, position.toInt()) {
        parsed.activeAt(position).map { it.channel }.toSet()
    }
    // 每轨密度桶按曲缓存，循环内只读
    val densityBuckets = remember(parsed) {
        val dur = parsed.duration.coerceAtLeast(0.001)
        parsed.channels.associate { ch ->
            val b = FloatArray(48)
            for (n in parsed.notesByChannel[ch.channel].orEmpty()) {
                val i = ((n.start / dur) * 48).toInt().coerceIn(0, 47)
                b[i] += 1f
            }
            val maxV = b.max().coerceAtLeast(1f)
            ch.channel to b.map { it / maxV }
        }
    }
    Column(
        Modifier.fillMaxSize().verticalScroll(rememberScrollState())
            .padding(14.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Ui2SectionHeader(
            "01", "音轨",
            "${parsed.channels.size} 通道 · ${coreFormatTime(position)} / " +
                coreFormatTime(state.duration),
        )
        for ((index, ch) in parsed.channels.withIndex()) {
            val muted = ch.channel in state.mutedChannels
            val solo = ch.channel in state.soloChannels
            val active = ch.channel in activeChannels
            Ui2Card(Modifier.fillMaxWidth().ui2Enter(index)) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Box(
                        Modifier.size(12.dp).clip(CircleShape)
                            .background(
                                Ui2TrackColors[ch.channel % 16]
                                    .copy(alpha = if (active) 1f else 0.4f),
                            ),
                    )
                    Spacer(Modifier.width(10.dp))
                    Column(Modifier.weight(1f)) {
                        Text(
                            "通道 ${ch.channel + 1} · ${ui2InstrumentName(ch)}",
                            color = Win.TextMain, fontSize = 14.sp,
                            fontWeight = FontWeight.SemiBold,
                            maxLines = 1, overflow = TextOverflow.Ellipsis,
                        )
                        Text("${ch.noteCount} 音符",
                            color = Win.TextDim, fontSize = 12.sp)
                    }
                    Ui2Chip("M", muted) {
                        CorePlayer.setChannel(ch.channel, muted)
                    }
                    Spacer(Modifier.width(6.dp))
                    Ui2Chip("S", solo) {
                        CorePlayer.setSolo(ch.channel, !solo)
                    }
                    Spacer(Modifier.width(6.dp))
                    Ui2GhostButton("试听") {
                        val note = parsed.notesByChannel[ch.channel]
                            ?.firstOrNull()
                        CorePlayer.previewNote(
                            ch.channel, ch.program, note?.pitch ?: 60,
                        )
                    }
                }
                Spacer(Modifier.height(8.dp))
                // 本轨音符密度条（表面预览，不全表逐帧扫）
                val buckets = densityBuckets[ch.channel]
                    ?: List(48) { 0f }
                Canvas(Modifier.fillMaxWidth().height(30.dp)) {
                    val bw = size.width / buckets.size
                    buckets.forEachIndexed { i, v ->
                        val h = (0.15f + 0.85f * v) * size.height
                        drawRoundRect(
                            color = Ui2TrackColors[ch.channel % 16]
                                .copy(alpha = if (muted) 0.25f else 0.9f),
                            topLeft = Offset(i * bw + 1f, size.height - h),
                            size = Size((bw - 2f).coerceAtLeast(1f), h),
                            cornerRadius = CornerRadius(3f, 3f),
                        )
                    }
                    val px = (position / parsed.duration.coerceAtLeast(0.001))
                        .toFloat() * size.width
                    drawLine(
                        Color.White, Offset(px, 0f),
                        Offset(px, size.height), strokeWidth = 2f,
                    )
                }
            }
        }
    }
}

// ---------------- 混音 ----------------

@Composable
internal fun Ui2MixerPanel(onGoLibrary: () -> Unit) {
    val state = rememberUi2State()
    val parsed = state.parsed
    if (parsed == null || state.currentTrack == null) {
        Ui2EmptyPanel("未打开曲目", onGoLibrary)
        return
    }
    Column(
        Modifier.fillMaxSize().verticalScroll(rememberScrollState())
            .padding(14.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Ui2SectionHeader("01", "混音台", "音量 / 声像 / 静音独奏")
        Ui2Card(Modifier.fillMaxWidth()) {
            Ui2SliderRow(
                "主音量", "${(state.masterVolume * 100).toInt()}%",
                state.masterVolume, 0f..1f,
            ) { CorePlayer.setMasterVolume(it) }
            Row(
                Modifier.horizontalScroll(rememberScrollState()),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                for (speed in CorePlayer.speeds) {
                    Ui2Chip("${speed}×", state.rate == speed) {
                        CorePlayer.setSpeed(speed)
                    }
                }
            }
            Spacer(Modifier.height(8.dp))
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text("移调 ${state.transpose} 半音",
                    color = Win.TextMain, fontSize = 14.sp,
                    fontWeight = FontWeight.SemiBold,
                    modifier = Modifier.weight(1f))
                Ui2GhostButton("−") {
                    CorePlayer.setTranspose(state.transpose - 1)
                }
                Spacer(Modifier.width(6.dp))
                Ui2GhostButton("+") {
                    CorePlayer.setTranspose(state.transpose + 1)
                }
                Spacer(Modifier.width(6.dp))
                Ui2GhostButton("归零") { CorePlayer.setTranspose(0) }
            }
        }
        for ((index, ch) in parsed.channels.withIndex()) {
            val muted = ch.channel in state.mutedChannels
            val solo = ch.channel in state.soloChannels
            val volume = state.channelUserVolumes[ch.channel] ?: 1f
            val pan = state.channelUserPans[ch.channel] ?: 0f
            Ui2Card(Modifier.fillMaxWidth().ui2Enter(index)) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Box(
                        Modifier.size(12.dp).clip(CircleShape)
                            .background(Ui2TrackColors[ch.channel % 16]),
                    )
                    Spacer(Modifier.width(10.dp))
                    Text(
                        "通道 ${ch.channel + 1} · ${ui2InstrumentName(ch)}",
                        color = Win.TextMain, fontSize = 14.sp,
                        fontWeight = FontWeight.SemiBold,
                        maxLines = 1, overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.weight(1f),
                    )
                    Ui2Chip("M", muted) {
                        CorePlayer.setChannel(ch.channel, muted)
                    }
                    Spacer(Modifier.width(6.dp))
                    Ui2Chip("S", solo) {
                        CorePlayer.setSolo(ch.channel, !solo)
                    }
                }
                Ui2SliderRow(
                    "音量", "${(volume * 100).toInt()}%",
                    volume, 0f..1f,
                ) { CorePlayer.setChannelVolume(ch.channel, it) }
                Ui2SliderRow(
                    "声像",
                    when {
                        pan < -0.05f -> "左 ${(-pan * 100).toInt()}"
                        pan > 0.05f -> "右 ${(pan * 100).toInt()}"
                        else -> "居中"
                    },
                    pan, -1f..1f,
                ) { CorePlayer.setChannelPan(ch.channel, it) }
            }
        }
    }
}

// ---------------- 卷帘 ----------------

@Composable
internal fun Ui2RollPanel(onGoLibrary: () -> Unit) {
    val state = rememberUi2State()
    val parsed = state.parsed
    if (parsed == null || state.currentTrack == null) {
        Ui2EmptyPanel("未打开曲目", onGoLibrary)
        return
    }
    val position = rememberUi2Position(state.isPlaying)
    var windowSec by remember { mutableFloatStateOf(12f) }
    var follow by remember { mutableStateOf(true) }
    var manualStart by remember { mutableDoubleStateOf(0.0) }
    val viewStart = if (follow) {
        (position - windowSec * 0.3).coerceAtLeast(0.0)
    } else {
        manualStart
    }
    Column(Modifier.fillMaxSize().padding(14.dp)) {
        Ui2SectionHeader(
            "01", "钢琴卷帘",
            "${coreFormatTime(position)} / ${coreFormatTime(state.duration)}",
        )
        Spacer(Modifier.height(10.dp))
        Row(
            Modifier.horizontalScroll(rememberScrollState()),
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Ui2Chip("跟随播放", follow) { follow = !follow }
            for (w in listOf(6f, 12f, 24f, 48f)) {
                Ui2Chip("${w.toInt()}s", windowSec == w) { windowSec = w }
            }
            Ui2GhostButton("回开头") {
                follow = false
                manualStart = 0.0
                CorePlayer.seekTo(0.0)
            }
        }
        Spacer(Modifier.height(10.dp))
        val density = LocalDensity.current
        Box(
            Modifier.weight(1f).fillMaxWidth()
                .clip(Ui2.CardRadius)
                .background(Ui2.CardFill)
                .border(0.5.dp, Ui2.Highlight, Ui2.CardRadius)
                .pointerInput(parsed, viewStart, windowSec) {
                    detectTapGestures { offset ->
                        val ratio = offset.x / size.width
                        val target = viewStart + ratio * windowSec
                        CorePlayer.seekTo(
                            target.coerceIn(0.0, parsed.duration),
                        )
                    }
                },
        ) {
            Canvas(Modifier.fillMaxSize().padding(10.dp)) {
                val minP = parsed.minPitch.coerceAtLeast(0)
                val maxP = parsed.maxPitch.coerceAtMost(127)
                val span = (maxP - minP + 1).coerceAtLeast(12)
                val rowH = size.height / span
                // 黑键行底纹
                for (p in minP..maxP) {
                    if (p % 12 in setOf(1, 3, 6, 8, 10)) {
                        val y = size.height - (p - minP + 1) * rowH
                        drawRect(
                            Color.White.copy(alpha = 0.045f),
                            topLeft = Offset(0f, y),
                            size = Size(size.width, rowH),
                        )
                    }
                }
                // 拍线
                for (beat in parsed.beatTimes) {
                    if (beat < viewStart) continue
                    if (beat > viewStart + windowSec) break
                    val x = ((beat - viewStart) / windowSec).toFloat() *
                        size.width
                    drawLine(
                        Color.White.copy(alpha = 0.10f),
                        Offset(x, 0f), Offset(x, size.height),
                        strokeWidth = 1f,
                    )
                }
                // 可见窗音符（二分定位，不全表扫）
                val range = parsed.noteRangeIn(
                    viewStart, viewStart + windowSec,
                )
                if (!range.isEmpty()) {
                    for (i in range) {
                        val n = parsed.notes[i]
                        if (n.end < viewStart ||
                            n.start > viewStart + windowSec
                        ) {
                            continue
                        }
                        val x = ((n.start - viewStart) / windowSec)
                            .toFloat() * size.width
                        val w = (((n.end - n.start) / windowSec)
                            .toFloat() * size.width).coerceAtLeast(3f)
                        val y = size.height -
                            (n.pitch - minP + 1) * rowH
                        val sounding = position >= n.start &&
                            position < n.end
                        drawRoundRect(
                            color = Ui2TrackColors[n.channel % 16]
                                .copy(alpha = if (sounding) 1f else 0.75f),
                            topLeft = Offset(x, y + rowH * 0.15f),
                            size = Size(w, (rowH * 0.7f).coerceAtLeast(2f)),
                            cornerRadius = CornerRadius(3f, 3f),
                        )
                    }
                }
                val px = ((position - viewStart) / windowSec).toFloat() *
                    size.width
                if (px in 0f..size.width) {
                    drawLine(
                        Color.White, Offset(px, 0f),
                        Offset(px, size.height), strokeWidth = 2.5f,
                    )
                }
            }
        }
        Spacer(Modifier.height(8.dp))
        Text("点按卷帘任意位置跳转播放",
            color = Win.TextDim, fontSize = 12.sp)
        val densityUnused = density
        check(densityUnused.density > 0f)
    }
}

// ---------------- 五线谱 ----------------

@Composable
internal fun Ui2ScorePanel(
    onGoLibrary: () -> Unit,
    onExportPng: (File, String) -> Unit,
) {
    val state = rememberUi2State()
    val parsed = state.parsed
    val track = state.currentTrack
    if (parsed == null || track == null) {
        Ui2EmptyPanel("未打开曲目", onGoLibrary)
        return
    }
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val position = rememberUi2Position(state.isPlaying)
    var channel by remember(parsed) {
        mutableIntStateOf(parsed.channels.firstOrNull()?.channel ?: 0)
    }
    var scale by remember { mutableFloatStateOf(1f) }
    var exporting by remember { mutableStateOf(false) }
    var status by remember { mutableStateOf<String?>(null) }
    var statusError by remember { mutableStateOf(false) }
    val windowSec = 16.0
    val viewStart = (position - windowSec * 0.25).coerceAtLeast(0.0)
    // 无 library 参数：原名去哈希前缀，纯哈希名显示「未命名曲目」
    val displayTitle = remember(track.id, track.title) {
        ui2TrackDisplayTitle(track.title)
    }
    // ScoreRenderer 仍吃旧 ParsedMidi：从曲目文件后台解析，
    // 按 track.id 缓存，切歌自动重解析；失败显式报错不装空谱。
    var scoreParsed by remember(track.id) {
        mutableStateOf<ParsedMidi?>(null)
    }
    var scoreError by remember(track.id) {
        mutableStateOf<String?>(null)
    }
    LaunchedEffect(track.id) {
        scoreParsed = null
        scoreError = null
        try {
            scoreParsed = withContext(Dispatchers.IO) {
                ParsedMidi.parse(track.file.readBytes())
            }
        } catch (e: Exception) {
            scoreError = "谱面解析失败：${e.message ?: "未知错误"}"
        }
    }
    Column(Modifier.fillMaxSize().padding(14.dp)) {
        Ui2SectionHeader("01", "五线谱", displayTitle)
        Spacer(Modifier.height(10.dp))
        Row(
            Modifier.horizontalScroll(rememberScrollState()),
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            for (ch in parsed.channels) {
                Ui2Chip(
                    "通道 ${ch.channel + 1} · ${ui2InstrumentName(ch)}",
                    channel == ch.channel,
                ) { channel = ch.channel }
            }
        }
        Spacer(Modifier.height(10.dp))
        val score = scoreParsed
        Box(
            Modifier.weight(1f).fillMaxWidth()
                .clip(Ui2.CardRadius)
                .background(
                    if (Win.isDark) {
                        Color(0xFF101820).copy(alpha = 0.96f)
                    } else {
                        Color.White.copy(alpha = 0.96f)
                    },
                )
                .border(0.5.dp, Ui2.Highlight, Ui2.CardRadius)
                .pointerInput(score, channel, viewStart, scale) {
                    if (score == null) return@pointerInput
                    detectTapGestures { offset ->
                        val hit = ScoreRenderer.noteTimeAt(
                            score, channel, viewStart, windowSec,
                            size.width.toFloat(), size.height.toFloat(),
                            scale, offset.x, offset.y,
                        )
                        if (hit != null) CorePlayer.seekTo(hit)
                    }
                },
            contentAlignment = Alignment.Center,
        ) {
            if (score != null) {
                Canvas(Modifier.fillMaxSize()) {
                    with(drawContext.canvas.nativeCanvas) {
                        ScoreRenderer.draw(
                            this, score, channel, viewStart, windowSec,
                            position, size.width, size.height,
                            Win.isDark, scale,
                        )
                    }
                }
            } else {
                Text(
                    scoreError ?: "谱面解析中…",
                    color = if (scoreError != null) {
                        Color(0xFFF87171)
                    } else {
                        Win.TextDim
                    },
                    fontSize = 14.sp,
                    modifier = Modifier.padding(20.dp),
                )
            }
        }
        Spacer(Modifier.height(10.dp))
        Ui2SliderRow("谱面缩放", "${(scale * 100).toInt()}%",
            scale, 0.6f..2f) { scale = it }
        Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            Ui2PrimaryButton(
                if (exporting) "导出中…" else "导出 PNG 长图",
                enabled = !exporting && score != null,
            ) {
                val exportScore = scoreParsed
                if (exportScore == null) {
                    status = scoreError ?: "谱面尚未解析完成"
                    statusError = true
                } else {
                    exporting = true
                    status = null
                    scope.launch {
                        try {
                            val dir = File(context.cacheDir, "exports")
                                .apply { mkdirs() }
                            val name = displayTitle
                                .replace(Regex("[\\\\/:*?\"<>|]"), "_")
                                .take(60).ifBlank { "乐谱" } + "-五线谱.png"
                            val file = File.createTempFile(
                                "score-", "-$name", dir,
                            )
                            withContext(Dispatchers.Default) {
                                ScoreRenderer.exportPng(
                                    exportScore, channel,
                                    displayTitle, file,
                                )
                            }
                            require(file.length() > 0) { "PNG 为空" }
                            status = "已生成 $name，选择保存位置"
                            statusError = false
                            onExportPng(file, name)
                        } catch (e: Exception) {
                            status = "导出失败：${e.message ?: "未知错误"}"
                            statusError = true
                        } finally {
                            exporting = false
                        }
                    }
                }
            }
            Ui2GhostButton("回开头") { CorePlayer.seekTo(0.0) }
        }
        status?.let {
            Spacer(Modifier.height(10.dp))
            Ui2StatusLine(it, statusError)
        }
    }
}
