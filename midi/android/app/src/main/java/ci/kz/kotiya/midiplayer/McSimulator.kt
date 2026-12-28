package ci.kz.kotiya.midiplayer

import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioTrack
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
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
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import ci.kz.kotiya.midiplayer.ui2.Ui2Slider
import ci.kz.kotiya.midiplayer.ui2.ui2ChipColors
import ci.kz.kotiya.midiplayer.ui2.Ui2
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
import kotlin.math.max
import kotlin.math.min
import ui.feice.mochi.basic.MochiButton
import ui.feice.mochi.basic.MochiButtonDefaults
import ui.feice.mochi.basic.MochiButtonStyle
import ui.feice.mochi.basic.MochiChip
import ui.feice.mochi.basic.MochiEmptyState
import ui.feice.mochi.shape.MochiRoundedRectangle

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
    @Volatile private var generation = 0
    private var thread: Thread? = null
    // handle 只在 lock 内读写；代次校验防旧线程销毁新句柄
    private var handle = 0L
    @Volatile private var trackRef: AudioTrack? = null
    private val pendingOffs = ArrayDeque<Pair<Long, Pair<Int, Int>>>()

    fun start() {
        val old: Thread?
        synchronized(lock) {
            if (running && thread?.isAlive == true) return
            old = thread
        }
        // 旧线程未退净不启动新线程（防双渲染/句柄互毁）
        if (old != null && old.isAlive) {
            old.join(500)
            if (old.isAlive) return
        }
        synchronized(lock) {
            if (running && thread?.isAlive == true) return
            running = true
            val gen = ++generation
            thread = Thread({ renderLoop(gen) }, "mc-sim-audio").apply {
                isDaemon = true
                start()
            }
        }
    }

    fun stop() {
        val t: Thread?
        synchronized(lock) {
            running = false
            generation++
            t = thread
            thread = null
            pendingOffs.clear()
        }
        // pause+flush 解阻塞 write，interrupt 对阻塞写无效
        runCatching { trackRef?.pause(); trackRef?.flush() }
        t?.interrupt()
        if (t != null && t !== Thread.currentThread()) t.join(500)
    }

    fun playNotes(notes: List<NoteEvent>, speed: Float = 1f) {
        if (!running) return
        val now = System.currentTimeMillis()
        val offDelay = (700f / speed.coerceIn(0.25f, 4f)).toLong()
        synchronized(lock) {
            val h = handle
            if (h == 0L || !running) return
            for (ev in notes) {
                // 消费导出最终口径：音色+pitch 换算等效音高，
                // 鼓组按导出 drumMap 的 sound id 选乐器
                val instrument = when (ev.sound) {
                    Sound.HARP -> NoteBlockMapping.HARP
                    Sound.BASS -> NoteBlockMapping.BASS
                    Sound.GUITAR -> NoteBlockMapping.GUITAR
                    Sound.FLUTE -> NoteBlockMapping.FLUTE
                    Sound.BELL -> NoteBlockMapping.BELL
                    Sound.DRUMS -> when (
                        ci.kz.kotiya.midiplayer.workshop.MidiEngine
                            .drumSoundId(ev.midi)
                    ) {
                        "bd" -> NoteBlockMapping.BD
                        "snare" -> NoteBlockMapping.SNARE
                        else -> NoteBlockMapping.HAT
                    }
                }
                val midiEq = if (ev.sound == Sound.DRUMS) {
                    ev.midi
                } else {
                    // 试听=导出全音域，不钳 0.5..2.0
                    val semis = 12.0 * kotlin.math.log2(
                        if (ev.pitch.isFinite() && ev.pitch > 0.0) {
                            ev.pitch
                        } else {
                            1.0
                        },
                    )
                    // 四舍五入（旧 toInt 截断负半音偏低一格，与 iOS 不一致）
                    kotlin.math.round(ev.sound.base + semis)
                        .toInt().coerceIn(0, 127)
                }
                val velocity = kotlin.math.round(ev.volume * 127)
                    .toInt().coerceIn(1, 127)
                val channel = ev.channel.coerceIn(0, 15)
                // 同音重触发先 noteOff，防旧 off 掐断新音/挂音
                pendingOffs.removeAll {
                    it.second.first == channel && it.second.second == midiEq
                }
                runCatching {
                    NoteBlockSynth.noteOff(h, channel, midiEq)
                    NoteBlockSynth.noteOn(
                        h, channel, instrument,
                        midiEq, velocity, 1f, 0f, 0f,
                    )
                }
                pendingOffs.addLast(
                    (now + offDelay) to (channel to midiEq),
                )
            }
            while (pendingOffs.size > 512) {
                val (_, chPitch) = pendingOffs.removeFirst()
                runCatching {
                    NoteBlockSynth.noteOff(h, chPitch.first, chPitch.second)
                }
            }
        }
    }

    fun allOff() {
        synchronized(lock) {
            val h = handle
            pendingOffs.clear()
            if (h == 0L) return
            for (ch in 0..15) runCatching { NoteBlockSynth.soundsOff(h, ch) }
        }
    }

    private fun renderLoop(gen: Int) {
        // 采样率回退链（每次启动重探，路由变化后重进
        // 模块即生效，与主引擎口径一致）：原生率 48k 用
        // 48k；原生率明示其他值用原生率免恒重采样（旧版
        // 只看 getMinBufferSize>0，44.1k 设备也误判 48k）；
        // 原生率未知时 48k 缓冲合法用 48k，否则 44100。
        fun bufferOk(rate: Int) = AudioTrack.getMinBufferSize(
            rate, AudioFormat.CHANNEL_OUT_STEREO,
            AudioFormat.ENCODING_PCM_16BIT,
        ) > 0
        val nativeRate = AudioTrack.getNativeOutputSampleRate(
            android.media.AudioManager.STREAM_MUSIC,
        )
        val sampleRate = when {
            nativeRate == 48_000 && bufferOk(48_000) -> 48_000
            nativeRate in 22_050..96_000 && bufferOk(nativeRate) ->
                nativeRate
            bufferOk(48_000) -> 48_000
            else -> 44_100
        }
        var track: AudioTrack? = null
        var myHandle = 0L
        try {
            myHandle = NoteBlockSynth.create(sampleRate)
            if (myHandle == 0L) return
            synchronized(lock) {
                if (gen != generation || !running) {
                    runCatching { NoteBlockSynth.destroy(myHandle) }
                    myHandle = 0L
                    return
                }
                handle = myHandle
            }
            val minBuffer = AudioTrack.getMinBufferSize(
                sampleRate, AudioFormat.CHANNEL_OUT_STEREO,
                AudioFormat.ENCODING_PCM_16BIT,
            )
            require(minBuffer > 0) { "AudioTrack 缓冲不可用" }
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
            require(track.state == AudioTrack.STATE_INITIALIZED) {
                "AudioTrack 初始化失败"
            }
            trackRef = track
            track.play()
            val frames = 1024
            val buffer = ByteBuffer.allocateDirect(frames * 4)
                .order(ByteOrder.nativeOrder())
            while (running && gen == generation) {
                val now = System.currentTimeMillis()
                buffer.clear()
                synchronized(lock) {
                    if (gen != generation || handle != myHandle) return
                    while (pendingOffs.isNotEmpty() &&
                        pendingOffs.first().first <= now
                    ) {
                        val (_, chPitch) = pendingOffs.removeFirst()
                        runCatching {
                            NoteBlockSynth.noteOff(
                                myHandle, chPitch.first, chPitch.second,
                            )
                        }
                    }
                    // render 与 noteOn 同锁串行，native 非线程安全
                    NoteBlockSynth.render(myHandle, buffer, 0, frames)
                }
                buffer.rewind()
                var written = 0
                while (written < frames * 4 && running &&
                    gen == generation
                ) {
                    val result = track.write(
                        buffer, frames * 4 - written,
                        AudioTrack.WRITE_BLOCKING,
                    )
                    if (result <= 0) {
                        // 返 0 不忙等死循环：让出并退出本轮
                        if (result == 0) Thread.sleep(2)
                        break
                    }
                    written += result
                }
            }
        } catch (_: Exception) {
            // 发声失败不拖垮模拟画面；finally 复位可重试
        } finally {
            synchronized(lock) {
                if (gen == generation) {
                    running = false
                    thread = null
                    pendingOffs.clear()
                }
                if (handle == myHandle && myHandle != 0L) {
                    handle = 0L
                }
            }
            if (myHandle != 0L) {
                runCatching { NoteBlockSynth.destroy(myHandle) }
            }
            if (trackRef === track) trackRef = null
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
                // 封顶约 30fps（同 iOS 模拟器 1/30 定时器）：
                // 旧版全刷新率逐帧推进+整模块重组重绘；
                // dt 按墙钟算、跨过的块在同一帧内补齐，
                // 20 tick/秒点亮与发声不丢（最迟晚 33ms）。
                if (lastMs >= 0 && frameMs - lastMs < 33L) {
                    return@withFrameMillis
                }
                if (lastMs >= 0) {
                    // dt 钳制：切后台/卡顿回来不突发补播全部块
                    val dtSec = ((frameMs - lastMs) / 1000f)
                        .coerceIn(0f, 0.1f)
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
                            audio.playNotes(block.notes, speed)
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
            parsed == null -> MochiEmptyState(
                title = "尚未选曲",
                message = "选曲解析后，这里模拟命令方块塔逐 tick " +
                    "播放与 3D 结构，导出前先验有没有声、" +
                    "结构对不对。",
                modifier = Modifier.semantics {
                    liveRegion = LiveRegionMode.Polite
                    contentDescription = "尚未选曲。选曲解析后，" +
                        "这里模拟命令方块塔逐 tick 播放与 3D 结构"
                },
            )
            simError != null -> MochiEmptyState(
                title = "模拟不可用",
                message = simError,
                modifier = Modifier.semantics {
                    liveRegion = LiveRegionMode.Polite
                    contentDescription = "模拟不可用：$simError"
                },
            )
            sim == null -> MochiEmptyState(
                title = "模拟构建中…",
                modifier = Modifier.semantics {
                    liveRegion = LiveRegionMode.Polite
                    contentDescription = "模拟构建中"
                },
            )
            else -> {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                ) {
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
                            selectable = true,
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
                            .indexOfLast { it.tick <= tickFloat }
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

/**
 * 模拟器小胶囊：倍速等选中型走 MochiChip（selected 语义
 * 真实），播放/停止/全屏等动作型走 MochiButton 小档
 * （高 44 达最小热区，旧 32 难按；primary 反色保留）。
 * 无防连点守卫：播放/停止/倍速连点与旧版一致。
 */
@Composable
private fun SimPill(
    label: String,
    primary: Boolean = false,
    selected: Boolean = false,
    selectable: Boolean = false,
    onClick: () -> Unit,
) {
    if (selectable) {
        MochiChip(
            label = label,
            selected = selected,
            onClick = onClick,
            colors = ui2ChipColors(),
            modifier = Modifier.height(44.dp)
                .widthIn(min = 44.dp)
                .semantics(mergeDescendants = true) {
                    contentDescription = label
                    stateDescription =
                        if (selected) "已选中" else "未选中"
                },
        )
        return
    }
    val style = if (primary) {
        MochiButtonStyle.Filled
    } else {
        MochiButtonStyle.Tonal
    }
    MochiButton(
        onClick = onClick,
        modifier = Modifier.height(44.dp)
            .widthIn(min = 44.dp)
            .semantics(mergeDescendants = true) {
                contentDescription = label
            },
        style = style,
        colors = MochiButtonDefaults.colors(style).copy(
            container = when {
                primary -> Win.Accent
                selected -> Win.SelectedBg
                else -> Ui2.CardFillSoft
            },
            content = when { primary -> Win.OnAccent; selected -> Win.SelectedFg; else -> Win.TextMain },
            outline = if (primary || selected) {
                Color.Transparent
            } else {
                Win.ButtonBorder
            },
        ),
        contentPadding = PaddingValues(
            horizontal = 12.dp, vertical = 0.dp,
        ),
        minHeight = 44.dp,
    ) {
        Text(
            label,
            color = when { primary -> Win.OnAccent; selected -> Win.SelectedFg; else -> Win.TextMain },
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
        // 进度滑杆：Ui2Slider 绝对定位即时跟随，
        // 拖动回调即 seek/暂停，与旧 Slider 语义一致
        Ui2Slider(
            value = if (sim.totalTicks > 0) {
                (tickFloat / sim.totalTicks).coerceIn(0f, 1f)
            } else {
                0f
            },
            onValueChange = onSeekFraction,
            modifier = Modifier.weight(1f)
                .semantics {
                    contentDescription = "模拟进度，当前 tick " +
                        "${tickFloat.toInt()} / ${sim.totalTicks}"
                },
            valueRange = 0f..1f,
            enabled = sim.totalTicks > 0,
            activeTrack = Win.Accent,
            inactiveTrack = Win.TextDim.copy(alpha = 0.45f),
            trackHeight = 8.dp,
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
            .clip(MochiRoundedRectangle(16.dp))
            .background(Win.ButtonBg)
            .padding(12.dp),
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
