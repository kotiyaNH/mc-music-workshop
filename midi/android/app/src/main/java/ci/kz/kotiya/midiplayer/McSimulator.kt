package ci.kz.kotiya.midiplayer

import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioTrack
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectTransformGestures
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
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Slider
import androidx.compose.material3.SliderDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.State
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.withFrameMillis
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import ci.kz.kotiya.midiplayer.workshop.CommandSyntax
import ci.kz.kotiya.midiplayer.workshop.ExportOptions
import ci.kz.kotiya.midiplayer.workshop.MidiSong
import ci.kz.kotiya.midiplayer.workshop.MusicExporter
import ci.kz.kotiya.midiplayer.workshop.NoteEvent
import ci.kz.kotiya.midiplayer.workshop.Simulation
import ci.kz.kotiya.midiplayer.workshop.Sound
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.cos
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sin

/**
 * MC 模拟器（26.4.0，独立文件不堆 MainActivity）：
 * 08 编号模块——命令方块塔模拟播放（逐 tick 点亮 + 音符盒发声 +
 * 按钮触发 + 播放/暂停/进度/倍速 + 当前命令高亮，语法跟随工坊选择）
 * 与 3D 结构漫游（拖动旋转、双指缩放，方块类型区分、占地层高标注，
 * 坐标与导出 layoutPositions 完全一致，见 MusicExporter.buildSimulation）。
 */

/** 模拟发声：独立 NoteBlockSynth 句柄 + AudioTrack 渲染线程，
 *  不碰播放器引擎状态；模块销毁即停线程释放句柄。 */
private class SimAudio {
    private val lock = Any()
    @Volatile private var running = false
    private var thread: Thread? = null
    private var handle = 0L
    private val pendingOffs = ArrayDeque<Pair<Long, Pair<Int, Int>>>()

    fun start() {
        synchronized(lock) {
            if (running) return
            running = true
            thread = Thread({ renderLoop() }, "mc-sim-audio").apply {
                isDaemon = true
                start()
            }
        }
    }

    fun stop() {
        val t: Thread?
        synchronized(lock) {
            running = false
            t = thread
            thread = null
        }
        t?.interrupt()
    }

    fun playNotes(notes: List<NoteEvent>) {
        val h = handle
        if (h == 0L || !running) return
        val now = System.currentTimeMillis()
        synchronized(lock) {
            for (ev in notes) {
                val instrument = when (ev.sound) {
                    Sound.HARP -> NoteBlockMapping.HARP
                    Sound.BASS -> NoteBlockMapping.BASS
                    Sound.GUITAR -> NoteBlockMapping.GUITAR
                    Sound.FLUTE -> NoteBlockMapping.FLUTE
                    Sound.BELL -> NoteBlockMapping.BELL
                    Sound.DRUMS -> NoteBlockMapping.drumInstrumentForPitch(ev.midi)
                }
                val velocity = (ev.volume * 127).toInt().coerceIn(1, 127)
                runCatching {
                    NoteBlockSynth.noteOn(
                        h, ev.channel.coerceIn(0, 15), instrument,
                        ev.midi.coerceIn(0, 127), velocity, 1f, 0f, 0f,
                    )
                }
                pendingOffs.addLast(
                    (now + 700) to (ev.channel.coerceIn(0, 15) to
                        ev.midi.coerceIn(0, 127)),
                )
            }
            // 防队列无界增长（快进/倍速时旧 noteOff 直接丢弃）
            while (pendingOffs.size > 512) pendingOffs.removeFirst()
        }
    }

    fun allOff() {
        val h = handle
        if (h == 0L) return
        synchronized(lock) {
            pendingOffs.clear()
            for (ch in 0..15) runCatching { NoteBlockSynth.soundsOff(h, ch) }
        }
    }

    private fun renderLoop() {
        val sampleRate = 44100
        var track: AudioTrack? = null
        try {
            handle = NoteBlockSynth.create(sampleRate)
            if (handle == 0L) return
            val minBuffer = AudioTrack.getMinBufferSize(
                sampleRate, AudioFormat.CHANNEL_OUT_STEREO,
                AudioFormat.ENCODING_PCM_16BIT,
            )
            track = AudioTrack.Builder()
                .setAudioAttributes(
                    AudioAttributes.Builder()
                        .setUsage(AudioAttributes.USAGE_MEDIA)
                        .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC)
                        .build(),
                )
                .setAudioFormat(
                    AudioFormat.Builder()
                        .setSampleRate(sampleRate)
                        .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                        .setChannelMask(AudioFormat.CHANNEL_OUT_STEREO)
                        .build(),
                )
                .setBufferSizeInBytes(max(minBuffer * 2, 24_576))
                .setTransferMode(AudioTrack.MODE_STREAM)
                .build()
            track.play()
            val frames = 1024
            val buffer = ByteBuffer.allocateDirect(frames * 4)
                .order(ByteOrder.nativeOrder())
            while (running) {
                val now = System.currentTimeMillis()
                synchronized(lock) {
                    while (pendingOffs.isNotEmpty() &&
                        pendingOffs.first().first <= now
                    ) {
                        val (_, chPitch) = pendingOffs.removeFirst()
                        if (handle != 0L) {
                            runCatching {
                                NoteBlockSynth.noteOff(
                                    handle, chPitch.first, chPitch.second,
                                )
                            }
                        }
                    }
                }
                buffer.clear()
                NoteBlockSynth.render(handle, buffer, 0, frames)
                buffer.rewind()
                var written = 0
                while (written < frames * 4 && running) {
                    val result = track.write(
                        buffer, frames * 4 - written,
                        AudioTrack.WRITE_BLOCKING,
                    )
                    if (result < 0) break
                    written += result
                }
            }
        } catch (_: Exception) {
            // 发声失败不拖垮模拟画面
        } finally {
            synchronized(lock) {
                if (handle != 0L) {
                    runCatching { NoteBlockSynth.destroy(handle) }
                    handle = 0L
                }
                pendingOffs.clear()
            }
            runCatching { track?.pause(); track?.flush() }
            runCatching { track?.release() }
        }
    }
}

@Composable
internal fun McSimulatorModule(
    parsed: MidiSong?,
    options: ExportOptions?,
    optionsKey: String,
    enterIndex: Int = 8,
) {
    var simulation by remember { mutableStateOf<Simulation?>(null) }
    var simError by remember { mutableStateOf<String?>(null) }
    var playing by remember { mutableStateOf(false) }
    // tick/当前块用 State 对象下传（G 性能）：Canvas 在 draw
    // 阶段读、进度行/命令区叶子读，逐帧推进不再重组整个模块
    val tickState = remember { mutableFloatStateOf(0f) }
    var tickFloat by tickState
    var speed by remember { mutableFloatStateOf(1f) }
    val activeState = remember { mutableIntStateOf(-1) }
    var activeIndex by activeState
    val audio = remember { SimAudio() }
    var showFull by remember { mutableStateOf(false) }

    // 曲目/语法/布局/叠加变化即重建模拟（后台算，不卡 UI）；
    // 重建时停播归零，避免旧塔状态串到新塔
    LaunchedEffect(parsed, optionsKey) {
        playing = false
        tickFloat = 0f
        activeIndex = -1
        audio.allOff()
        simulation = null
        simError = null
        val song = parsed ?: return@LaunchedEffect
        val opts = options ?: return@LaunchedEffect
        try {
            simulation = withContext(Dispatchers.Default) {
                MusicExporter.buildSimulation(song, opts)
            }
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            simError = e.message ?: "模拟构建失败"
        }
    }
    DisposableEffect(Unit) {
        onDispose { audio.stop() }
    }

    val sim = simulation
    // 播放时钟：帧驱动推进游戏刻，跨过的方块逐个点亮+发声
    LaunchedEffect(playing, sim, speed) {
        if (!playing || sim == null) return@LaunchedEffect
        audio.start()
        var lastMs = -1L
        var nextBlock = sim.blocks.indexOfFirst { it.tick > tickFloat }
            .let { if (it < 0) sim.blocks.size else it }
        while (playing) {
            withFrameMillis { frameMs ->
                if (lastMs >= 0) {
                    val dtSec = (frameMs - lastMs) / 1000f
                    tickFloat = min(
                        sim.totalTicks.toFloat(),
                        tickFloat + dtSec * 20f * speed,
                    )
                    while (nextBlock < sim.blocks.size &&
                        sim.blocks[nextBlock].tick <= tickFloat
                    ) {
                        val block = sim.blocks[nextBlock]
                        activeIndex = block.index
                        if (block.notes.isNotEmpty()) {
                            audio.playNotes(block.notes)
                        }
                        nextBlock++
                    }
                    if (tickFloat >= sim.totalTicks.toFloat()) {
                        playing = false
                    }
                }
                lastMs = frameMs
            }
        }
    }

    ModuleCard("08", "MC 模拟器", enterIndex = enterIndex) {
        when {
            parsed == null -> Text(
                "选曲解析后，这里模拟命令方块塔逐 tick 播放与 3D 结构，" +
                    "导出前先验有没有声、结构对不对。",
                color = Win.TextDim, fontSize = 12.sp,
            )
            simError != null -> Text(
                "模拟不可用：$simError",
                color = Win.Danger, fontSize = 12.sp,
            )
            sim == null -> Text(
                "模拟构建中…", color = Win.TextDim, fontSize = 12.sp,
            )
            else -> {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    Box(
                        Modifier.size(6.dp)
                            .background(Win.TextDim, CircleShape),
                    )
                    Text(
                        if (sim.syntax == CommandSyntax.NETEASE) {
                            "网易旧语法"
                        } else {
                            "国际新语法"
                        } + " · 占地 ${sim.sizeX}×${sim.sizeZ} · " +
                            "高 ${sim.sizeY} 层 · ${sim.blocks.size} 块 · " +
                            "${sim.totalTicks / 20} 秒",
                        color = Win.TextDim, fontSize = 11.sp,
                        letterSpacing = 1.sp, maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
                Spacer(Modifier.height(8.dp))
                SimTower3D(
                    sim = sim,
                    activeState = activeState,
                    tickState = tickState,
                )
                Spacer(Modifier.height(4.dp))
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Text(
                        "拖动旋转 · 双指缩放 · 红块=按钮 · 亮块=当前触发",
                        color = Win.TextDim, fontSize = 11.sp,
                        modifier = Modifier.weight(1f),
                    )
                    SimPill(label = "全屏") { showFull = true }
                }
                Spacer(Modifier.height(10.dp))
                // 按钮触发 + 播放控制（胶囊主操作）
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    SimPill(
                        label = "按按钮",
                        primary = true,
                    ) {
                        tickFloat = 0f
                        activeIndex = -1
                        audio.allOff()
                        audio.start()
                        playing = true
                    }
                    SimPill(label = if (playing) "暂停" else "播放") {
                        if (!playing &&
                            tickFloat >= sim.totalTicks.toFloat()
                        ) {
                            tickFloat = 0f
                            activeIndex = -1
                        }
                        playing = !playing
                        if (!playing) audio.allOff()
                    }
                    SimPill(label = "停止") {
                        playing = false
                        tickFloat = 0f
                        activeIndex = -1
                        audio.allOff()
                    }
                }
                // 倍速单独一行：旧版 7 胶囊一行窄屏溢出裁切
                Spacer(Modifier.height(8.dp))
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Text("倍速", color = Win.TextDim, fontSize = 11.sp)
                    for (s in listOf(0.5f, 1f, 1.5f, 2f)) {
                        SimPill(
                            label = "${s}×",
                            selected = speed == s,
                        ) { speed = s }
                    }
                }
                Spacer(Modifier.height(6.dp))
                SimProgressRow(
                    sim = sim,
                    tickState = tickState,
                    onSeekFraction = { fraction ->
                        playing = false
                        audio.allOff()
                        tickFloat = fraction * sim.totalTicks
                        activeIndex = sim.blocks
                            .lastOrNull { it.tick <= tickFloat }
                            ?.index ?: -1
                    },
                )
                // 当前命令高亮（叶子读 activeState，逐块切换
                // 只重组这一小块）
                SimActiveCommand(sim = sim, activeState = activeState)
            }
        }
    }
    if (showFull && sim != null) {
        androidx.compose.ui.window.Dialog(
            onDismissRequest = { showFull = false },
            properties = androidx.compose.ui.window.DialogProperties(
                usePlatformDefaultWidth = false,
            ),
        ) {
            Column(
                Modifier.fillMaxSize()
                    .background(Win.TitleBar)
                    .padding(14.dp),
                verticalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text(
                        "MC 模拟器 · 全屏", color = Win.TextMain,
                        fontSize = 15.sp, fontWeight = FontWeight.Bold,
                        modifier = Modifier.weight(1f),
                    )
                    SimPill(label = "退出全屏") { showFull = false }
                }
                Box(Modifier.weight(1f)) {
                    SimTower3D(
                        sim = sim,
                        activeState = activeState,
                        tickState = tickState,
                        heightDp = 720,
                    )
                }
                Row(
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    SimPill(label = "按按钮", primary = true) {
                        tickFloat = 0f
                        activeIndex = -1
                        audio.allOff()
                        audio.start()
                        playing = true
                    }
                    SimPill(label = if (playing) "暂停" else "播放") {
                        if (!playing &&
                            tickFloat >= sim.totalTicks.toFloat()
                        ) {
                            tickFloat = 0f
                            activeIndex = -1
                        }
                        playing = !playing
                        if (!playing) audio.allOff()
                    }
                    SimPill(label = "停止") {
                        playing = false
                        tickFloat = 0f
                        activeIndex = -1
                        audio.allOff()
                    }
                }
                SimActiveCommand(sim = sim, activeState = activeState)
            }
        }
    }
}

@Composable
private fun SimPill(
    label: String,
    primary: Boolean = false,
    selected: Boolean = false,
    onClick: () -> Unit,
) {
    Box(
        Modifier.clip(RoundedCornerShape(50.dp))
            .background(
                when {
                    primary -> Win.TextMain
                    selected -> Win.SelectedBg
                    else -> Win.ButtonBg
                },
            )
            .border(
                1.dp,
                if (primary) Color.Transparent else Win.GlassHighlight,
                RoundedCornerShape(50.dp),
            )
            .clickable { onClick() }
            .padding(horizontal = 12.dp, vertical = 7.dp),
    ) {
        Text(
            label,
            color = if (primary) Win.OnAccent else Win.TextMain,
            fontSize = 12.sp,
            fontWeight = if (primary || selected) {
                FontWeight.Bold
            } else {
                FontWeight.Normal
            },
            maxLines = 1,
        )
    }
}

/** 进度行叶子：tick 文字 + 滑杆，逐帧只重组本行。 */
@Composable
private fun SimProgressRow(
    sim: Simulation,
    tickState: State<Float>,
    onSeekFraction: (Float) -> Unit,
) {
    // 窗口最小化/遮挡时不读 tick，逐帧推进不重组本行
    val tickFloat = if (LocalWinVisible.current) tickState.value else 0f
    Row(verticalAlignment = Alignment.CenterVertically) {
        Text(
            "tick ${tickFloat.toInt()} / ${sim.totalTicks}",
            color = Win.TextDim, fontSize = 11.sp,
            fontFamily = FontFamily.Monospace,
        )
        Slider(
            value = if (sim.totalTicks > 0) {
                tickFloat / sim.totalTicks
            } else {
                0f
            },
            onValueChange = onSeekFraction,
            modifier = Modifier.weight(1f),
            colors = SliderDefaults.colors(
                thumbColor = Win.TextMain,
                activeTrackColor = Win.TextMain,
                inactiveTrackColor = Win.Border,
            ),
        )
    }
}

/** 当前命令叶子：语法跟随，真实导出命令。 */
@Composable
private fun SimActiveCommand(
    sim: Simulation,
    activeState: State<Int>,
) {
    val active = if (LocalWinVisible.current) {
        sim.blocks.getOrNull(activeState.value)
    } else {
        null
    }
    Column(
        Modifier.fillMaxWidth()
            .clip(RoundedCornerShape(14.dp))
            .background(Win.ButtonBg)
            .border(
                1.dp, Win.GlassHighlight,
                RoundedCornerShape(14.dp),
            )
            .padding(10.dp),
    ) {
        Text(
            if (active == null) {
                "当前命令：按按钮开始模拟"
            } else {
                "当前命令 #${active.index + 1} · " +
                    "tick ${active.tick} · " +
                    "(${active.x}, ${active.y}, ${active.z})"
            },
            color = Win.TextDim, fontSize = 11.sp,
            letterSpacing = 1.sp,
        )
        Spacer(Modifier.height(4.dp))
        Text(
            active?.command ?: "—",
            color = Win.TextMain, fontSize = 12.sp,
            fontFamily = FontFamily.Monospace,
            maxLines = 3, overflow = TextOverflow.Ellipsis,
        )
    }
}
