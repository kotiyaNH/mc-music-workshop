package ci.kz.kotiya.midiplayer

import android.graphics.Paint
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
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
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import java.io.ByteArrayOutputStream
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/**
 * MIDI 编辑器（安卓版，与 iOS MidiEditorView.swift 同规格）。
 *
 * 分层：
 * - 纯逻辑：[EditableNote] / [MidiEditorDocument] / [MidiEditorState]
 *   （选中、改音高/时值/位置、删/加/复制、撤销/重做栈）与
 *   [MidiSmfWriter]（写 Standard MIDI File 字节），不依赖 Compose，
 *   可单测、可被任何窗口复用；
 * - UI：[MidiEditorScreen] 编号模块玻璃黑白灰（01 工具 / 02 卷帘 /
 *   03 检查器 / 04 音符列表），只调用逻辑层 API。
 *
 * 集成方式（父级负责窗口/导航与落盘，本文件不写文件、不改曲库）：
 * ```
 * MidiEditorScreen(
 *     parsed = parsedMidi, title = song.title,
 *     onExport = { bytes, suggestedName -> /* 存为新文件并入库 */ },
 *     onClose = { /* 关窗 */ },
 * )
 * ```
 * 导出的是全新 SMF（format 1：指挥轨 + 每通道一轨，含标题/拍号/
 * 速度图/每通道 program）。原曲的 CC、弯音、歌词、SysEx 不保留
 * （编辑器只编辑音符层）；需要保真合并时在集成层另行处理。
 *
 * 安卓 [MidiNote] 只有秒、[ParsedMidi] 的 division 私有，故
 * [MidiEditorState.fromParsed] 以 PPQ=480 + 速度段把秒换算回 tick，
 * 导出时序与原曲一致到 tick 量化精度；若日后 ParsedMidi 暴露
 * startTick/division，只需改 fromParsed 一处。
 */

// ---------------------------------------------------------------------------
// 纯逻辑：模型
// ---------------------------------------------------------------------------

/** 可编辑音符（tick 域；id 在编辑会话内稳定，撤销/重做不换号）。 */
data class EditableNote(
    val id: Int,
    val startTick: Int,
    val endTick: Int,
    val pitch: Int,
    val channel: Int,
    val velocity: Int,
) {
    val durationTicks: Int get() = max(1, endTick - startTick)
}

/** 速度事件：tick 起每四分音符微秒数。 */
data class EditorTempo(val tick: Int, val microsPerQuarter: Int) {
    val bpm: Double get() = 60_000_000.0 / max(1, microsPerQuarter)
}

/**
 * 编辑文档：元信息（标题/分辨率/拍号/速度图/每通道 program）
 * 编辑期间不变，只有 notes 被增删改。
 */
data class MidiEditorDocument(
    val title: String?,
    /** PPQ（每四分音符 tick 数），写 SMF 时作 division。 */
    val division: Int,
    val beatsPerBar: Int,
    /** 拍号分母（4 = 四分音符一拍）。 */
    val beatUnit: Int = 4,
    val notes: List<EditableNote>,
    /** 通道 -> GM program（导出时写 program change；缺省 0）。 */
    val programs: Map<Int, Int> = emptyMap(),
    val tempos: List<EditorTempo> = listOf(EditorTempo(0, 500_000)),
) {
    val ticksPerBeat: Int
        get() = max(1, division * 4 / max(1, beatUnit))
    val ticksPerBar: Int
        get() = max(1, ticksPerBeat * max(1, beatsPerBar))
    /** 编辑网格：十六分音符。 */
    val gridTicks: Int get() = max(1, ticksPerBeat / 4)
    val endTick: Int get() = notes.maxOfOrNull { it.endTick } ?: 0
}

/** 音高名（C4 = 60）与黑键判断，卷帘/列表共用。 */
object MidiPitchNames {
    private val names = listOf(
        "C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B",
    )

    fun name(pitch: Int): String {
        val p = pitch.coerceIn(0, 127)
        return names[p % 12] + (p / 12 - 1)
    }

    fun isBlackKey(pitch: Int): Boolean =
        ((pitch % 12) + 12) % 12 in setOf(1, 3, 6, 8, 10)
}

// ---------------------------------------------------------------------------
// 纯逻辑：编辑状态（选中 + 变更 + 撤销栈）
// ---------------------------------------------------------------------------

/**
 * 编辑会话状态。所有变更方法返回是否真的改动（无选中/越界钳制后
 * 无变化时返回 false 且不入撤销栈）。非线程安全：只在 UI 线程用；
 * exportBytes 可在任意线程读当前快照（内部先拷贝 notes 引用，
 * notes 本身不可变、变更整表替换）。
 */
class MidiEditorState(initial: MidiEditorDocument) {

    /** 元信息（notes 字段为初始快照，当前音符看 [notes]）。 */
    val document: MidiEditorDocument = initial

    var notes: List<EditableNote> = sortNotes(initial.notes)
        private set

    var selectedId: Int? = null
        private set

    private val initialNotes: List<EditableNote> = notes

    /**
     * 最近一次导出时的音符快照；导出后 isDirty 以它为基准，
     * 不再同时显示「未保存」与「已生成新 MIDI」。
     */
    private var exportedNotes: List<EditableNote>? = null
    private var nextId: Int = (notes.maxOfOrNull { it.id } ?: -1) + 1
    private val undoStack = ArrayDeque<List<EditableNote>>()
    private val redoStack = ArrayDeque<List<EditableNote>>()

    val selectedNote: EditableNote?
        get() = selectedId?.let { id -> notes.firstOrNull { it.id == id } }

    val canUndo: Boolean get() = undoStack.isNotEmpty()
    val canRedo: Boolean get() = redoStack.isNotEmpty()
    val undoDepth: Int get() = undoStack.size

    /** 与打开/最近导出时相比是否有未导出改动。 */
    val isDirty: Boolean get() = notes != (exportedNotes ?: initialNotes)

    /** 导出成功后调用（UI 在 onExport 后调），dirty 基准前移。 */
    fun markExported() {
        exportedNotes = notes
    }

    /** 出现过的通道（含只有 program 无音符的通道），升序。 */
    val channels: List<Int>
        get() = (document.programs.keys + notes.map { it.channel })
            .distinct().sorted()

    fun notesInChannel(channel: Int?): List<EditableNote> =
        if (channel == null) notes else notes.filter { it.channel == channel }

    fun select(id: Int?) {
        selectedId = if (id != null && notes.any { it.id == id }) id else null
    }

    /**
     * 卷帘点选命中：tick/pitch 处的音符（channel 非 null 时只查该
     * 通道）；同位置多音取最短者（小音符优先被点中）。无命中 null。
     */
    fun noteAt(tick: Int, pitch: Int, channel: Int? = null): EditableNote? =
        notes.asSequence()
            .filter {
                it.pitch == pitch && tick in it.startTick until it.endTick &&
                    (channel == null || it.channel == channel)
            }
            .minByOrNull { it.durationTicks }

    // ---- 变更（全部经 commit 入撤销栈）----

    /** 改选中音高（半音增量，钳 0..127）。 */
    fun transposeSelected(semitones: Int): Boolean {
        val note = selectedNote ?: return false
        val pitch = (note.pitch + semitones).coerceIn(0, 127)
        if (pitch == note.pitch) return false
        return replace(note.copy(pitch = pitch))
    }

    fun setSelectedPitch(pitch: Int): Boolean {
        val note = selectedNote ?: return false
        val clamped = pitch.coerceIn(0, 127)
        if (clamped == note.pitch) return false
        return replace(note.copy(pitch = clamped))
    }

    /** 改选中时值（tick 增量，最短一个网格的 1/2，下限见 [minDurationTicks]）。 */
    fun resizeSelected(deltaTicks: Int): Boolean {
        val note = selectedNote ?: return false
        return setSelectedDuration(note.durationTicks + deltaTicks)
    }

    /** 时值缩放（如 1/2、2/1），结果钳到最短时值。 */
    fun scaleSelectedDuration(numerator: Int, denominator: Int): Boolean {
        val note = selectedNote ?: return false
        if (numerator <= 0 || denominator <= 0) return false
        val scaled = (note.durationTicks.toDouble() * numerator / denominator)
            .roundToInt()
        return setSelectedDuration(scaled)
    }

    fun setSelectedDuration(durationTicks: Int): Boolean {
        val note = selectedNote ?: return false
        val duration = max(minDurationTicks, durationTicks)
        if (duration == note.durationTicks) return false
        return replace(note.copy(endTick = note.startTick + duration))
    }

    /** 移动选中音符起始位置（tick 增量，不早于 0）。 */
    fun moveSelected(deltaTicks: Int): Boolean {
        val note = selectedNote ?: return false
        val start = max(0, note.startTick + deltaTicks)
        if (start == note.startTick) return false
        return replace(
            note.copy(
                startTick = start,
                endTick = start + note.durationTicks,
            ),
        )
    }

    fun setSelectedVelocity(velocity: Int): Boolean {
        val note = selectedNote ?: return false
        val clamped = velocity.coerceIn(1, 127)
        if (clamped == note.velocity) return false
        return replace(note.copy(velocity = clamped))
    }

    fun deleteSelected(): Boolean {
        val note = selectedNote ?: return false
        commit(notes.filter { it.id != note.id })
        selectedId = null
        return true
    }

    /**
     * 新增音符并选中，返回新 id。入参全部钳制到合法域；
     * startTick 建议调用方先按 [MidiEditorDocument.gridTicks] 对齐。
     */
    fun addNote(
        startTick: Int,
        pitch: Int,
        channel: Int,
        velocity: Int = 96,
        durationTicks: Int = document.ticksPerBeat,
    ): Int {
        val start = max(0, startTick)
        val note = EditableNote(
            id = nextId++,
            startTick = start,
            endTick = start + max(minDurationTicks, durationTicks),
            pitch = pitch.coerceIn(0, 127),
            channel = channel.coerceIn(0, 15),
            velocity = velocity.coerceIn(1, 127),
        )
        commit(notes + note)
        selectedId = note.id
        return note.id
    }

    /** 复制选中音符到其结束处（紧接一格同音），新音被选中。 */
    fun duplicateSelected(): Boolean {
        val note = selectedNote ?: return false
        addNote(
            startTick = note.endTick,
            pitch = note.pitch,
            channel = note.channel,
            velocity = note.velocity,
            durationTicks = note.durationTicks,
        )
        return true
    }

    // ---- 撤销 / 重做 ----

    fun undo(): Boolean {
        if (undoStack.isEmpty()) return false
        redoStack.addLast(notes)
        notes = undoStack.removeLast()
        keepSelectionValid()
        return true
    }

    fun redo(): Boolean {
        if (redoStack.isEmpty()) return false
        undoStack.addLast(notes)
        notes = redoStack.removeLast()
        keepSelectionValid()
        return true
    }

    /** 导出为新 MIDI 字节（SMF format 1）。 */
    fun exportBytes(): ByteArray =
        MidiSmfWriter.write(document.copy(notes = notes))

    /** 最短时值：网格（十六分）的一半，避免缩放出零长音。 */
    val minDurationTicks: Int get() = max(1, document.gridTicks / 2)

    private fun replace(updated: EditableNote): Boolean {
        commit(notes.map { if (it.id == updated.id) updated else it })
        return true
    }

    private fun commit(next: List<EditableNote>) {
        undoStack.addLast(notes)
        while (undoStack.size > MAX_UNDO) undoStack.removeFirst()
        redoStack.clear()
        notes = sortNotes(next)
        keepSelectionValid()
    }

    private fun keepSelectionValid() {
        val id = selectedId ?: return
        if (notes.none { it.id == id }) selectedId = null
    }

    companion object {
        const val MAX_UNDO = 100

        /** 安卓侧重建 tick 用的固定 PPQ（见文件头说明）。 */
        const val EDITOR_PPQ = 480

        private fun sortNotes(list: List<EditableNote>): List<EditableNote> =
            list.sortedWith(
                compareBy({ it.startTick }, { it.channel }, { it.pitch }, { it.id }),
            )

        /**
         * 从已解析曲目建编辑会话：秒 -> tick（PPQ 480，速度段分段
         * 换算，速度图原样写入导出）；program 取每通道首个。
         */
        fun fromParsed(parsed: ParsedMidi, title: String? = null): MidiEditorState {
            val segments = parsed.tempoSegments.ifEmpty {
                listOf(TempoSegment(0.0, 120.0))
            }.sortedBy { it.time }
            // 每段起始 tick：按上一段 BPM 累进
            val segmentTicks = IntArray(segments.size)
            for (i in 1 until segments.size) {
                val dt = max(0.0, segments[i].time - segments[i - 1].time)
                segmentTicks[i] = segmentTicks[i - 1] +
                    (dt * EDITOR_PPQ * segments[i - 1].bpm / 60.0).roundToInt()
            }
            fun secondsToTick(seconds: Double): Int {
                var idx = 0
                for (i in segments.indices) {
                    if (segments[i].time <= seconds) idx = i else break
                }
                val dt = max(0.0, seconds - segments[idx].time)
                return segmentTicks[idx] +
                    (dt * EDITOR_PPQ * segments[idx].bpm / 60.0).roundToInt()
            }
            val notes = parsed.notes.map { note ->
                val start = secondsToTick(note.start)
                EditableNote(
                    id = note.id,
                    startTick = start,
                    endTick = max(start + 1, secondsToTick(note.end)),
                    pitch = note.pitch.coerceIn(0, 127),
                    channel = note.channel.coerceIn(0, 15),
                    velocity = note.velocity.coerceIn(1, 127),
                )
            }
            val tempos = segments.mapIndexed { i, segment ->
                EditorTempo(
                    tick = segmentTicks[i],
                    microsPerQuarter = (60_000_000.0 / max(1.0, segment.bpm))
                        .roundToInt().coerceIn(1, 0xFF_FFFF),
                )
            }.distinctBy { it.tick }
            return MidiEditorState(
                MidiEditorDocument(
                    title = title ?: parsed.title,
                    division = EDITOR_PPQ,
                    beatsPerBar = parsed.beatsPerBar.coerceIn(1, 16),
                    beatUnit = 4,
                    notes = notes,
                    programs = parsed.channels.associate {
                        it.channel to it.program.coerceIn(0, 127)
                    },
                    tempos = tempos.ifEmpty { listOf(EditorTempo(0, 500_000)) },
                ),
            )
        }

        /** 空白新曲（单通道起步，集成层「新建 MIDI」可用）。 */
        fun blank(
            title: String = "未命名",
            channel: Int = 0,
            program: Int = 0,
            bpm: Double = 120.0,
        ): MidiEditorState = MidiEditorState(
            MidiEditorDocument(
                title = title,
                division = EDITOR_PPQ,
                beatsPerBar = 4,
                beatUnit = 4,
                notes = emptyList(),
                programs = mapOf(channel.coerceIn(0, 15) to program.coerceIn(0, 127)),
                tempos = listOf(
                    EditorTempo(
                        0,
                        (60_000_000.0 / max(1.0, bpm)).roundToInt()
                            .coerceIn(1, 0xFF_FFFF),
                    ),
                ),
            ),
        )
    }
}

// ---------------------------------------------------------------------------
// 纯逻辑：SMF 写出
// ---------------------------------------------------------------------------

/**
 * 写 Standard MIDI File：format 1，轨 0 = 指挥轨（标题/拍号/速度），
 * 其后每通道一轨（program change + note on/off）。同 tick 事件顺序：
 * note-off 先于 note-on（同音高紧接重触发不被旧 off 掐掉），
 * 再按音高升序，输出确定性字节（同文档必同字节，便于去重/测试）。
 */
object MidiSmfWriter {

    fun write(document: MidiEditorDocument): ByteArray {
        val division = document.division.coerceIn(1, 0x7FFF)
        val channels = (document.programs.keys +
            document.notes.map { it.channel }).distinct().sorted()
        val tracks = mutableListOf<ByteArray>()
        tracks.add(conductorTrack(document))
        for (channel in channels) {
            tracks.add(channelTrack(document, channel))
        }
        val out = ByteArrayOutputStream()
        out.write("MThd".toByteArray(Charsets.US_ASCII))
        out.write(u32(6))
        out.write(u16(1))
        out.write(u16(tracks.size))
        out.write(u16(division))
        for (track in tracks) {
            out.write("MTrk".toByteArray(Charsets.US_ASCII))
            out.write(u32(track.size))
            out.write(track)
        }
        return out.toByteArray()
    }

    private data class Event(val tick: Int, val order: Int, val bytes: ByteArray)

    private fun conductorTrack(document: MidiEditorDocument): ByteArray {
        val events = mutableListOf<Event>()
        document.title?.takeIf { it.isNotBlank() }?.let { title ->
            val payload = title.toByteArray(Charsets.UTF_8)
            events.add(
                Event(
                    0, 0,
                    byteArrayOf(0xFF.toByte(), 0x03) + vlq(payload.size) + payload,
                ),
            )
        }
        val denPow = when (document.beatUnit) {
            1 -> 0; 2 -> 1; 4 -> 2; 8 -> 3; 16 -> 4; 32 -> 5
            else -> 2
        }
        events.add(
            Event(
                0, 1,
                byteArrayOf(
                    0xFF.toByte(), 0x58, 0x04,
                    document.beatsPerBar.coerceIn(1, 255).toByte(),
                    denPow.toByte(), 24, 8,
                ),
            ),
        )
        val tempos = document.tempos
            .sortedBy { it.tick }
            .distinctBy { it.tick }
            .ifEmpty { listOf(EditorTempo(0, 500_000)) }
        for (tempo in tempos) {
            val mpq = tempo.microsPerQuarter.coerceIn(1, 0xFF_FFFF)
            events.add(
                Event(
                    max(0, tempo.tick), 2,
                    byteArrayOf(
                        0xFF.toByte(), 0x51, 0x03,
                        ((mpq shr 16) and 0xFF).toByte(),
                        ((mpq shr 8) and 0xFF).toByte(),
                        (mpq and 0xFF).toByte(),
                    ),
                ),
            )
        }
        return encodeTrack(events, endTick = document.endTick)
    }

    private fun channelTrack(document: MidiEditorDocument, channel: Int): ByteArray {
        val ch = channel.coerceIn(0, 15)
        val events = mutableListOf<Event>()
        document.programs[channel]?.let { program ->
            events.add(
                Event(
                    0, 0,
                    byteArrayOf(
                        (0xC0 or ch).toByte(),
                        program.coerceIn(0, 127).toByte(),
                    ),
                ),
            )
        }
        for (note in document.notes) {
            if (note.channel != channel) continue
            val pitch = note.pitch.coerceIn(0, 127)
            val start = max(0, note.startTick)
            val end = max(start + 1, note.endTick)
            events.add(
                Event(
                    start, 10 + pitch,
                    byteArrayOf(
                        (0x90 or ch).toByte(), pitch.toByte(),
                        note.velocity.coerceIn(1, 127).toByte(),
                    ),
                ),
            )
            events.add(
                Event(
                    end, pitch,
                    byteArrayOf(
                        (0x80 or ch).toByte(), pitch.toByte(), 0,
                    ),
                ),
            )
        }
        val endTick = document.notes
            .filter { it.channel == channel }
            .maxOfOrNull { it.endTick } ?: 0
        return encodeTrack(events, endTick = endTick)
    }

    private fun encodeTrack(events: List<Event>, endTick: Int): ByteArray {
        val sorted = events.sortedWith(compareBy({ it.tick }, { it.order }))
        val body = ByteArrayOutputStream()
        var lastTick = 0
        for (event in sorted) {
            body.write(vlq(max(0, event.tick - lastTick)))
            body.write(event.bytes)
            lastTick = max(lastTick, event.tick)
        }
        body.write(vlq(max(0, endTick - lastTick)))
        body.write(byteArrayOf(0xFF.toByte(), 0x2F, 0x00))
        return body.toByteArray()
    }

    private fun vlq(value: Int): ByteArray {
        var remaining = max(0, value)
        val bytes = mutableListOf<Byte>((remaining and 0x7F).toByte())
        remaining = remaining shr 7
        while (remaining > 0) {
            bytes.add(0, ((remaining and 0x7F) or 0x80).toByte())
            remaining = remaining shr 7
        }
        val result = ByteArray(bytes.size)
        for (i in bytes.indices) result[i] = bytes[i]
        return result
    }

    private fun u16(value: Int): ByteArray = byteArrayOf(
        ((value shr 8) and 0xFF).toByte(), (value and 0xFF).toByte(),
    )

    private fun u32(value: Int): ByteArray = byteArrayOf(
        ((value shr 24) and 0xFF).toByte(),
        ((value shr 16) and 0xFF).toByte(),
        ((value shr 8) and 0xFF).toByte(),
        (value and 0xFF).toByte(),
    )
}

// ---------------------------------------------------------------------------
// UI：编号模块玻璃黑白灰（复用 MainActivity 的 Win / ModuleCard）
// ---------------------------------------------------------------------------

/**
 * 编辑器整屏。需要有界高度（窗口/页面内使用，音符列表占剩余高度）。
 * [onExport] 收到新 MIDI 字节与建议文件名，落盘/入库由父级负责；
 * 本屏不写文件。点卷帘音符选中，点空白设加音光标，长按空白直接加音。
 */
@Composable
fun MidiEditorScreen(
    parsed: ParsedMidi,
    title: String,
    onExport: (bytes: ByteArray, suggestedName: String) -> Unit,
    modifier: Modifier = Modifier,
    onClose: (() -> Unit)? = null,
) {
    val state = remember(parsed) { MidiEditorState.fromParsed(parsed, title) }
    MidiEditorScreen(state, title, onExport, modifier, onClose)
}

/** 同上，但编辑会话由父级持有（可预置/续编/单测注入）。 */
@Composable
fun MidiEditorScreen(
    state: MidiEditorState,
    title: String,
    onExport: (bytes: ByteArray, suggestedName: String) -> Unit,
    modifier: Modifier = Modifier,
    onClose: (() -> Unit)? = null,
) {
    // 逻辑层非 Compose 状态：每次变更后 bump 版本触发重组
    var version by remember(state) { mutableIntStateOf(0) }
    fun act(block: () -> Unit) {
        block()
        version++
    }
    val recomposeVersion = version // 读取即订阅，act 后整屏重组
    check(recomposeVersion >= 0)

    val document = state.document
    var channelFilter by remember(state) { mutableStateOf<Int?>(null) }
    var visibleBars by remember(state) { mutableIntStateOf(4) }
    var viewStartTick by remember(state) { mutableIntStateOf(0) }
    // 加音光标（点空白设定；默认曲首中央 C）
    var cursorTick by remember(state) { mutableIntStateOf(0) }
    var cursorPitch by remember(state) { mutableIntStateOf(60) }
    var exportedOnce by remember(state) { mutableStateOf(false) }

    val visibleNotes = state.notesInChannel(channelFilter)
    val selected = state.selectedNote
    val addChannel = channelFilter ?: selected?.channel
        ?: state.channels.firstOrNull() ?: 0

    fun ensureVisible(tick: Int) {
        val span = document.ticksPerBar * visibleBars
        if (tick < viewStartTick || tick >= viewStartTick + span) {
            viewStartTick = max(0, tick - document.ticksPerBar)
        }
    }

    Column(
        modifier.fillMaxSize().padding(12.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        // 01 工具
        ModuleCard("01", "MIDI 编辑", enterIndex = 0) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                Text(
                    title,
                    color = Win.TextMain,
                    fontSize = 14.sp,
                    fontWeight = FontWeight.Bold,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f),
                )
                if (state.isDirty) {
                    Box(
                        Modifier.size(6.dp)
                            .background(Win.Green, CircleShape),
                    )
                    Text("未保存", color = Win.TextDim, fontSize = 11.sp)
                }
                EditorChip("撤销", enabled = state.canUndo) {
                    act { state.undo() }
                }
                EditorChip("重做", enabled = state.canRedo) {
                    act { state.redo() }
                }
                EditorChip("导出保存", filled = true) {
                    onExport(state.exportBytes(), "$title-编辑.mid")
                    act { state.markExported() }
                    exportedOnce = true
                }
                if (onClose != null) {
                    EditorChip("关闭") { onClose() }
                }
            }
            Spacer(Modifier.height(6.dp))
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp),
                modifier = Modifier.horizontalScroll(rememberScrollState()),
            ) {
                Text(
                    "${state.notes.size} 音符 · ${state.channels.size} 通道",
                    color = Win.TextDim,
                    fontSize = 11.sp,
                    fontFamily = FontFamily.Monospace,
                    maxLines = 1,
                )
                Spacer(Modifier.width(4.dp))
                EditorChip("全部通道", filled = channelFilter == null) {
                    channelFilter = null
                }
                for (channel in state.channels) {
                    val program = document.programs[channel]
                    val label = if (channel == 9) {
                        "10 鼓组"
                    } else {
                        "${channel + 1} " +
                            GmNames.nameForProgram(program ?: 0)
                    }
                    EditorChip(label, filled = channelFilter == channel) {
                        channelFilter =
                            if (channelFilter == channel) null else channel
                    }
                }
                if (exportedOnce && !state.isDirty) {
                    Text(
                        "已生成新 MIDI",
                        color = Win.TextDim,
                        fontSize = 11.sp,
                        maxLines = 1,
                    )
                }
            }
        }

        // 02 卷帘
        ModuleCard("02", "钢琴卷帘", enterIndex = 1) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                Text(
                    "点选音符 · 点空白设光标 · 长按空白加音",
                    color = Win.TextDim,
                    fontSize = 11.sp,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f),
                )
                EditorChip("◀ 小节") {
                    viewStartTick =
                        max(0, viewStartTick - document.ticksPerBar)
                }
                EditorChip("小节 ▶") {
                    // 不许无限往后翻到空白：最多到末音所在小节
                    val maxStart = max(
                        0,
                        (state.notes.maxOfOrNull { it.endTick } ?: 0) /
                            document.ticksPerBar * document.ticksPerBar,
                    )
                    viewStartTick = min(
                        maxStart,
                        viewStartTick + document.ticksPerBar,
                    )
                }
                EditorChip("−") {
                    visibleBars = min(16, visibleBars * 2)
                }
                Text(
                    "$visibleBars 小节",
                    color = Win.TextDim,
                    fontSize = 11.sp,
                    fontFamily = FontFamily.Monospace,
                )
                EditorChip("＋") {
                    visibleBars = max(1, visibleBars / 2)
                }
            }
            Spacer(Modifier.height(8.dp))
            PianoRoll(
                notes = visibleNotes,
                selectedId = state.selectedId,
                document = document,
                viewStartTick = viewStartTick,
                visibleTicks = document.ticksPerBar * visibleBars,
                cursorTick = cursorTick,
                cursorPitch = cursorPitch,
                onTapNote = { note ->
                    act { state.select(note.id) }
                },
                onTapEmpty = { tick, pitch ->
                    cursorTick = tick
                    cursorPitch = pitch
                    act { state.select(null) }
                },
                onLongPressEmpty = { tick, pitch ->
                    cursorTick = tick
                    cursorPitch = pitch
                    act {
                        state.addNote(tick, pitch, addChannel)
                    }
                },
            )
        }

        // 03 检查器
        ModuleCard("03", "音符检查器", enterIndex = 2) {
            if (selected != null) {
                Text(
                    "${MidiPitchNames.name(selected.pitch)}" +
                        "（${selected.pitch}）· 通道 ${selected.channel + 1}" +
                        " · ${barBeatText(document, selected.startTick)}" +
                        " · 时值 ${durationText(document, selected.durationTicks)}" +
                        " · 力度 ${selected.velocity}",
                    color = Win.TextMain,
                    fontSize = 12.sp,
                    fontFamily = FontFamily.Monospace,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            } else {
                Text(
                    "未选中 · 光标 ${MidiPitchNames.name(cursorPitch)}" +
                        " @ ${barBeatText(document, cursorTick)}" +
                        " · 通道 ${addChannel + 1}",
                    color = Win.TextDim,
                    fontSize = 12.sp,
                    fontFamily = FontFamily.Monospace,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
            Spacer(Modifier.height(8.dp))
            Row(
                horizontalArrangement = Arrangement.spacedBy(6.dp),
                modifier = Modifier.horizontalScroll(rememberScrollState()),
            ) {
                val has = selected != null
                EditorChip("音高 −12", enabled = has) {
                    act { state.transposeSelected(-12) }
                }
                EditorChip("−1", enabled = has) {
                    act { state.transposeSelected(-1) }
                }
                EditorChip("＋1", enabled = has) {
                    act { state.transposeSelected(1) }
                }
                EditorChip("＋12", enabled = has) {
                    act { state.transposeSelected(12) }
                }
                EditorChip("时值 ½", enabled = has) {
                    act { state.scaleSelectedDuration(1, 2) }
                }
                EditorChip("×2", enabled = has) {
                    act { state.scaleSelectedDuration(2, 1) }
                }
                EditorChip("−格", enabled = has) {
                    act { state.resizeSelected(-document.gridTicks) }
                }
                EditorChip("＋格", enabled = has) {
                    act { state.resizeSelected(document.gridTicks) }
                }
                EditorChip("◀ 移", enabled = has) {
                    act { state.moveSelected(-document.gridTicks) }
                }
                EditorChip("移 ▶", enabled = has) {
                    act { state.moveSelected(document.gridTicks) }
                }
                EditorChip("复制", enabled = has) {
                    act {
                        if (state.duplicateSelected()) {
                            state.selectedNote?.let { ensureVisible(it.startTick) }
                        }
                    }
                }
                EditorChip("删除", enabled = has, danger = true) {
                    act { state.deleteSelected() }
                }
                EditorChip("＋ 加音", filled = true) {
                    act {
                        state.addNote(cursorTick, cursorPitch, addChannel)
                        ensureVisible(cursorTick)
                    }
                }
            }
        }

        // 04 音符列表
        ModuleCard(
            "04",
            "音符列表（${visibleNotes.size}）",
            enterIndex = 3,
            fillHeight = true,
            modifier = Modifier.weight(1f),
        ) {
            if (visibleNotes.isEmpty()) {
                Text(
                    "暂无音符：在卷帘长按空白，或点「＋ 加音」",
                    color = Win.TextDim,
                    fontSize = 12.sp,
                )
            } else {
                LazyColumn(Modifier.weight(1f)) {
                    itemsIndexed(visibleNotes, key = { _, note -> note.id }) { index, note ->
                        val isSelected = note.id == state.selectedId
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                            modifier = Modifier.fillMaxWidth()
                                .clip(WinRadius.Inner)
                                .background(
                                    if (isSelected) Win.SelectedSoft
                                    else Color.Transparent,
                                )
                                .clickable {
                                    act { state.select(note.id) }
                                    ensureVisible(note.startTick)
                                }
                                .padding(horizontal = 8.dp, vertical = 6.dp),
                        ) {
                            if (isSelected) {
                                Box(
                                    Modifier.size(6.dp)
                                        .background(Win.Green, CircleShape),
                                )
                            } else {
                                Spacer(Modifier.width(6.dp))
                            }
                            Text(
                                "%04d".format(index + 1),
                                color = Win.TextDisabled,
                                fontSize = 11.sp,
                                fontFamily = FontFamily.Monospace,
                            )
                            Text(
                                MidiPitchNames.name(note.pitch),
                                color = Win.TextMain,
                                fontSize = 13.sp,
                                fontWeight = if (isSelected) {
                                    FontWeight.Bold
                                } else {
                                    FontWeight.Medium
                                },
                                modifier = Modifier.width(44.dp),
                            )
                            Text(
                                "通道 ${note.channel + 1}",
                                color = Win.TextDim,
                                fontSize = 11.sp,
                            )
                            Text(
                                barBeatText(document, note.startTick),
                                color = Win.TextDim,
                                fontSize = 11.sp,
                                fontFamily = FontFamily.Monospace,
                            )
                            Spacer(Modifier.weight(1f))
                            Text(
                                durationText(document, note.durationTicks),
                                color = Win.TextDim,
                                fontSize = 11.sp,
                                fontFamily = FontFamily.Monospace,
                            )
                            Text(
                                "力度 ${note.velocity}",
                                color = Win.TextDisabled,
                                fontSize = 11.sp,
                                fontFamily = FontFamily.Monospace,
                            )
                        }
                    }
                }
            }
        }
    }
}

/** 卷帘画布：黑键行底纹 + 小节/拍网格 + 音符块 + 加音光标。 */
@Composable
private fun PianoRoll(
    notes: List<EditableNote>,
    selectedId: Int?,
    document: MidiEditorDocument,
    viewStartTick: Int,
    visibleTicks: Int,
    cursorTick: Int,
    cursorPitch: Int,
    onTapNote: (EditableNote) -> Unit,
    onTapEmpty: (tick: Int, pitch: Int) -> Unit,
    onLongPressEmpty: (tick: Int, pitch: Int) -> Unit,
) {
    // 纵轴：音符范围外扩，至少两个八度；无音符时 C3..C5
    val pitchLo: Int
    val pitchHi: Int
    if (notes.isEmpty()) {
        pitchLo = 48
        pitchHi = 72
    } else {
        var lo = notes.minOf { it.pitch } - 2
        var hi = notes.maxOf { it.pitch } + 2
        while (hi - lo < 24) {
            if (lo > 0) lo--
            if (hi < 127) hi++
            if (lo == 0 && hi == 127) break
        }
        pitchLo = max(0, lo)
        pitchHi = min(127, hi)
    }
    val rows = pitchHi - pitchLo + 1
    val viewEndTick = viewStartTick + visibleTicks
    val gutterDp = 36.dp

    fun tickAtX(x: Float, widthPx: Float, gutterPx: Float): Int {
        val frac = (x - gutterPx) / max(1f, widthPx - gutterPx)
        return viewStartTick + (frac * visibleTicks).roundToInt()
    }

    fun pitchAtY(y: Float, heightPx: Float): Int {
        val row = (y / max(1f, heightPx) * rows).toInt()
            .coerceIn(0, rows - 1)
        return pitchHi - row
    }

    fun snap(tick: Int): Int {
        val grid = document.gridTicks
        return max(0, (tick.toDouble() / grid).roundToInt() * grid)
    }

    Box(
        Modifier.fillMaxWidth().height(240.dp)
            .clip(WinRadius.Inner)
            .background(Win.LaneEven)
            .border(
                1.dp,
                Brush.verticalGradient(
                    listOf(Win.GlassHighlight, Color.Transparent),
                ),
                WinRadius.Inner,
            ),
    ) {
        Canvas(
            Modifier.fillMaxSize().pointerInput(
                notes, selectedId, viewStartTick, visibleTicks,
                pitchLo, pitchHi,
            ) {
                val gutterPx = gutterDp.toPx()
                detectTapGestures(
                    onTap = { offset ->
                        if (offset.x < gutterPx) return@detectTapGestures
                        val tick = tickAtX(offset.x, size.width.toFloat(), gutterPx)
                        val pitch = pitchAtY(offset.y, size.height.toFloat())
                        val hit = notes.asSequence()
                            .filter {
                                it.pitch == pitch &&
                                    tick in it.startTick until it.endTick
                            }
                            .minByOrNull { it.durationTicks }
                        if (hit != null) {
                            onTapNote(hit)
                        } else {
                            onTapEmpty(snap(tick), pitch)
                        }
                    },
                    onLongPress = { offset ->
                        if (offset.x < gutterPx) return@detectTapGestures
                        val tick = tickAtX(offset.x, size.width.toFloat(), gutterPx)
                        val pitch = pitchAtY(offset.y, size.height.toFloat())
                        val hit = notes.any {
                            it.pitch == pitch &&
                                tick in it.startTick until it.endTick
                        }
                        if (!hit) onLongPressEmpty(snap(tick), pitch)
                    },
                )
            },
        ) {
            val gutterPx = gutterDp.toPx()
            val rollWidth = max(1f, size.width - gutterPx)
            val rowHeight = size.height / rows
            fun xOf(tick: Int): Float =
                gutterPx + (tick - viewStartTick).toFloat() /
                    visibleTicks * rollWidth
            fun yOf(pitch: Int): Float = (pitchHi - pitch) * rowHeight

            // 黑键行底纹 + C 行标签
            val labelPaint = Paint().apply {
                isAntiAlias = true
                textSize = 10.sp.toPx()
                color = Win.KeyLabel.toArgb()
            }
            for (pitch in pitchLo..pitchHi) {
                val y = yOf(pitch)
                if (MidiPitchNames.isBlackKey(pitch)) {
                    drawRect(
                        Win.RollBlackRow,
                        Offset(gutterPx, y),
                        Size(rollWidth, rowHeight),
                    )
                }
                if (pitch % 12 == 0) {
                    drawContext.canvas.nativeCanvas.drawText(
                        MidiPitchNames.name(pitch),
                        4.dp.toPx(),
                        y + rowHeight / 2 + labelPaint.textSize / 3,
                        labelPaint,
                    )
                    drawLine(
                        Win.GridLine,
                        Offset(gutterPx, y + rowHeight),
                        Offset(size.width, y + rowHeight),
                        1f,
                    )
                }
            }
            // 纵网格：拍线浅、小节线深
            var tick = (viewStartTick / document.ticksPerBeat) *
                document.ticksPerBeat
            while (tick <= viewEndTick) {
                if (tick >= viewStartTick) {
                    val isBar = tick % document.ticksPerBar == 0
                    drawLine(
                        if (isBar) Win.Border else Win.GridLine,
                        Offset(xOf(tick), 0f),
                        Offset(xOf(tick), size.height),
                        if (isBar) 1.5f else 1f,
                    )
                }
                tick += document.ticksPerBeat
            }
            // 音符块（只画窗口内；灰度随力度，选中 accent 填充）
            for (note in notes) {
                if (note.endTick <= viewStartTick ||
                    note.startTick >= viewEndTick
                ) {
                    continue
                }
                if (note.pitch !in pitchLo..pitchHi) continue
                val x1 = max(gutterPx, xOf(note.startTick))
                val x2 = min(size.width, xOf(note.endTick))
                val y = yOf(note.pitch)
                val isSelected = note.id == selectedId
                val fill = if (isSelected) {
                    Win.Accent
                } else {
                    Win.TextDim.copy(
                        alpha = 0.45f + 0.5f * note.velocity / 127f,
                    )
                }
                drawRoundRect(
                    fill,
                    Offset(x1, y + 1f),
                    Size(max(3f, x2 - x1 - 1f), max(3f, rowHeight - 2f)),
                    CornerRadius(3f, 3f),
                )
            }
            // 加音光标：一格宽描边框
            if (cursorTick in viewStartTick until viewEndTick &&
                cursorPitch in pitchLo..pitchHi
            ) {
                val x1 = xOf(cursorTick)
                val x2 = xOf(cursorTick + document.gridTicks)
                drawRoundRect(
                    Win.Green,
                    Offset(x1, yOf(cursorPitch) + 1f),
                    Size(max(3f, x2 - x1 - 1f), max(3f, rowHeight - 2f)),
                    CornerRadius(3f, 3f),
                    style = androidx.compose.ui.graphics.drawscope.Stroke(1.5f),
                )
            }
        }
    }
}

/** 玻璃胶囊小按钮（同 iOS ChipButtonStyle 规格）。 */
@Composable
private fun EditorChip(
    label: String,
    enabled: Boolean = true,
    filled: Boolean = false,
    danger: Boolean = false,
    onClick: () -> Unit,
) {
    val bg = if (filled) Win.Accent else Win.GlassFill
    val fg = when {
        !enabled -> Win.TextDisabled
        filled -> Win.OnAccent
        danger -> Win.Danger
        else -> Win.TextMain
    }
    Box(
        Modifier.clip(WinRadius.Capsule)
            .background(bg)
            .border(
                1.dp,
                Brush.verticalGradient(
                    listOf(Win.GlassHighlight, Color.Transparent),
                ),
                WinRadius.Capsule,
            )
            .clickable(enabled = enabled) { onClick() }
            .padding(horizontal = 10.dp, vertical = 6.dp),
        contentAlignment = Alignment.Center,
    ) {
        Text(
            label,
            color = fg,
            fontSize = 12.sp,
            fontWeight = if (filled) FontWeight.SemiBold else FontWeight.Medium,
            maxLines = 1,
        )
    }
}

/** 小节.拍（均从 1 起）显示。 */
private fun barBeatText(document: MidiEditorDocument, tick: Int): String {
    val safe = max(0, tick)
    val bar = safe / document.ticksPerBar + 1
    val beat = (safe % document.ticksPerBar) / document.ticksPerBeat + 1
    return "$bar.$beat"
}

/** 时值以拍为单位显示（整数拍不带小数）。 */
private fun durationText(document: MidiEditorDocument, ticks: Int): String {
    val beats = ticks.toDouble() / document.ticksPerBeat
    return if (abs(beats - beats.roundToInt()) < 0.01) {
        "${beats.roundToInt()} 拍"
    } else {
        "%.2f 拍".format(beats)
    }
}
