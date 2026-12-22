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
 * 09 编号模块——命令方块塔模拟播放（逐 tick 点亮 + 音符盒发声 +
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

    ModuleCard("09", "MC 模拟器", enterIndex = enterIndex) {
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
                Text(
                    "拖动旋转 · 双指缩放 · 红块=按钮 · 白块=当前触发",
                    color = Win.TextDim, fontSize = 11.sp,
                )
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
                    Spacer(Modifier.width(2.dp))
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

// MARK: - 3D 预分配（G 性能）：常量表/面池/Path 全部复用，
// Canvas 每帧零集合分配（旧版每方块建 corners/faceIdx/shades
// 数组、每面建 Face+List<Offset>+Path、投影建 Pair）

/** 单位立方体 8 角（只读常量）。 */
private val SIM_CORNERS = arrayOf(
    floatArrayOf(0f, 0f, 0f), floatArrayOf(1f, 0f, 0f),
    floatArrayOf(1f, 1f, 0f), floatArrayOf(0f, 1f, 0f),
    floatArrayOf(0f, 0f, 1f), floatArrayOf(1f, 0f, 1f),
    floatArrayOf(1f, 1f, 1f), floatArrayOf(0f, 1f, 1f),
)

/** 6 面顶点索引：顶/底/北/南/西/东（只读常量）。 */
private val SIM_FACE_IDX = arrayOf(
    intArrayOf(3, 2, 6, 7),
    intArrayOf(0, 1, 5, 4),
    intArrayOf(0, 1, 2, 3),
    intArrayOf(4, 5, 6, 7),
    intArrayOf(0, 4, 7, 3),
    intArrayOf(1, 5, 6, 2),
)

private val SIM_SHADES = floatArrayOf(1f, 0.45f, 0.72f, 0.85f, 0.6f, 0.78f)
private val SIM_BUTTON_COLOR = Color(0xFFC65B5B)
private val SIM_STROKE = Stroke(width = 2f)
private val SIM_GRID_DARK = Color.White.copy(alpha = 0.10f)
private val SIM_GRID_LIGHT = Color.Black.copy(alpha = 0.10f)
private val SIM_DONE_DARK = Color(0xFF3A3A40)
private val SIM_DONE_LIGHT = Color(0xFFC9C9CE)
private val SIM_CHAIN_DARK = Color(0xFF7A7A82)
private val SIM_CHAIN_LIGHT = Color(0xFF8E8E96)
private val SIM_BLOCK_DARK = Color(0xFFD8D8DC)
private val SIM_BLOCK_LIGHT = Color(0xFF5A5A60)
private val SIM_BG_DARK = Color(0xFF101014)
private val SIM_BG_LIGHT = Color(0xFFF2F2F4)

/** 可复用面片：字段原地改写，池化跨帧复用不新建。 */
private class SimFace {
    var depth = 0f
    /** 4 顶点 x/y 交错。 */
    val pts = FloatArray(8)
    var color: Color = Color.Black
    var stroke = false
}

private val SIM_FACE_COMPARATOR = Comparator<SimFace> { a, b ->
    b.depth.compareTo(a.depth)
}

/** 3D 漫游：透视投影 + 画家算法，方块数超上限抽稀绘制保帧率，
 *  当前触发块永远绘制。颜色黑白灰：命令块浅、连锁深、按钮红、
 *  已触发变暗、当前白亮。tick/active 在 draw 阶段读 State，
 *  逐帧只重绘 Canvas；faces/Path/投影缓冲全部预分配复用。 */
@Composable
private fun SimTower3D(
    sim: Simulation,
    activeState: State<Int>,
    tickState: State<Float>,
) {
    var yaw by remember { mutableFloatStateOf(0.7f) }
    var pitch by remember { mutableFloatStateOf(0.55f) }
    var zoom by remember { mutableFloatStateOf(1f) }
    val dark = Win.isDark
    // 预分配复用：面池（按需扩容后跨帧复用）、单条 Path、
    // 8 角投影缓冲（x/y/depth×8）、网格端点缓冲
    val facePool = remember { ArrayList<SimFace>(256) }
    val facePath = remember { Path() }
    val proj = remember { FloatArray(24) }
    val gridPts = remember { FloatArray(6) }
    // chain 判定预计算：不在每帧对每块做字符串 contains
    val winVisible = LocalWinVisible.current
    val isChain = remember(sim) {
        BooleanArray(sim.blocks.size) {
            sim.blocks[it].blockName.contains("chain")
        }
    }
    Canvas(
        Modifier.fillMaxWidth().height(240.dp)
            .clip(RoundedCornerShape(14.dp))
            .background(if (dark) SIM_BG_DARK else SIM_BG_LIGHT)
            .pointerInput(Unit) {
                detectTransformGestures { _, pan, gestureZoom, _ ->
                    yaw += pan.x * 0.008f
                    pitch = (pitch + pan.y * 0.008f).coerceIn(0.08f, 1.35f)
                    zoom = (zoom * gestureZoom).coerceIn(0.35f, 4f)
                }
            },
    ) {
        // draw 阶段读：tick 推进只失效绘制，不重组；
        // 窗口最小化/遮挡时不读，播放时钟照常走但不重绘
        val tickFloat = if (winVisible) tickState.value else 0f
        val activeIndex = if (winVisible) activeState.value else -1
        val cx = sim.sizeX / 2f
        val cz = sim.sizeZ / 2f
        val cy = sim.sizeY / 2f
        val extent = max(sim.sizeX, max(sim.sizeY, sim.sizeZ)).toFloat()
            .coerceAtLeast(4f)
        val scale = min(size.width, size.height) / extent * 0.92f * zoom
        val cosY = cos(yaw); val sinY = sin(yaw)
        val cosP = cos(pitch); val sinP = sin(pitch)
        val halfW = size.width / 2f
        val halfH = size.height / 2f

        // 投影结果写进预分配缓冲，不建 Pair/Offset 列表
        fun projectInto(
            out: FloatArray, o: Int,
            x: Float, y: Float, z: Float,
        ) {
            val dx = x - cx; val dy = y - cy; val dz = z - cz
            val rx = dx * cosY - dz * sinY
            val rz = dx * sinY + dz * cosY
            val ry = dy * cosP - rz * sinP
            val depth = dy * sinP + rz * cosP
            // 轻透视：越远越小
            val persp = 1f / (1f + depth * 0.012f)
            out[o] = halfW + rx * scale * persp
            out[o + 1] = halfH - ry * scale * persp
            out[o + 2] = depth
        }

        // 地面网格
        val gridColor = if (dark) SIM_GRID_DARK else SIM_GRID_LIGHT
        for (i in 0..sim.sizeX) {
            projectInto(gridPts, 0, i.toFloat(), 0f, 0f)
            projectInto(gridPts, 3, i.toFloat(), 0f, sim.sizeZ.toFloat())
            drawLine(
                gridColor,
                Offset(gridPts[0], gridPts[1]),
                Offset(gridPts[3], gridPts[4]),
                strokeWidth = 1f,
            )
        }
        for (i in 0..sim.sizeZ) {
            projectInto(gridPts, 0, 0f, 0f, i.toFloat())
            projectInto(gridPts, 3, sim.sizeX.toFloat(), 0f, i.toFloat())
            drawLine(
                gridColor,
                Offset(gridPts[0], gridPts[1]),
                Offset(gridPts[3], gridPts[4]),
                strokeWidth = 1f,
            )
        }

        var faceCount = 0
        fun addCube(
            x: Int, y: Int, z: Int, base: Color, stroke: Boolean,
        ) {
            for (c in 0 until 8) {
                val corner = SIM_CORNERS[c]
                projectInto(
                    proj, c * 3,
                    x + corner[0], y + corner[1], z + corner[2],
                )
            }
            for (fi in 0 until 6) {
                val idx = SIM_FACE_IDX[fi]
                val p0 = idx[0] * 3
                val p1 = idx[1] * 3
                val p2 = idx[2] * 3
                val p3 = idx[3] * 3
                // 背面剔除：屏幕空间叉积符号（顶面恒画保可读）
                val cross = (proj[p1] - proj[p0]) *
                    (proj[p2 + 1] - proj[p0 + 1]) -
                    (proj[p1 + 1] - proj[p0 + 1]) *
                    (proj[p2] - proj[p0])
                if (fi != 0 && cross <= 0f) continue
                val face = if (faceCount < facePool.size) {
                    facePool[faceCount]
                } else {
                    SimFace().also { facePool.add(it) }
                }
                faceCount++
                face.depth = (proj[p0 + 2] + proj[p1 + 2] +
                    proj[p2 + 2] + proj[p3 + 2]) * 0.25f
                face.pts[0] = proj[p0]; face.pts[1] = proj[p0 + 1]
                face.pts[2] = proj[p1]; face.pts[3] = proj[p1 + 1]
                face.pts[4] = proj[p2]; face.pts[5] = proj[p2 + 1]
                face.pts[6] = proj[p3]; face.pts[7] = proj[p3 + 1]
                val sh = SIM_SHADES[fi]
                face.color = Color(
                    base.red * sh, base.green * sh,
                    base.blue * sh, base.alpha,
                )
                face.stroke = stroke
            }
        }
        val stride = max(1, sim.blocks.size / 2200)
        for ((bi, block) in sim.blocks.withIndex()) {
            if (block.index % stride != 0 &&
                block.index != activeIndex
            ) {
                continue
            }
            val base = when {
                block.index == activeIndex -> Color.White
                block.tick <= tickFloat && activeIndex >= 0 ->
                    if (dark) SIM_DONE_DARK else SIM_DONE_LIGHT
                isChain[bi] ->
                    if (dark) SIM_CHAIN_DARK else SIM_CHAIN_LIGHT
                else -> if (dark) SIM_BLOCK_DARK else SIM_BLOCK_LIGHT
            }
            addCube(
                block.x, block.y, block.z, base,
                block.index == activeIndex,
            )
        }
        // 按钮（红，克制）
        addCube(
            sim.buttonX, sim.buttonY, sim.buttonZ,
            SIM_BUTTON_COLOR, false,
        )
        // 画家算法：只排本帧用到的池内面片，原地排序不分配
        java.util.Collections.sort(
            facePool.subList(0, faceCount), SIM_FACE_COMPARATOR,
        )
        for (i in 0 until faceCount) {
            val face = facePool[i]
            facePath.reset()
            facePath.moveTo(face.pts[0], face.pts[1])
            facePath.lineTo(face.pts[2], face.pts[3])
            facePath.lineTo(face.pts[4], face.pts[5])
            facePath.lineTo(face.pts[6], face.pts[7])
            facePath.close()
            drawPath(facePath, face.color)
            if (face.stroke) {
                drawPath(facePath, SIM_BUTTON_COLOR, style = SIM_STROKE)
            }
        }
    }
}
