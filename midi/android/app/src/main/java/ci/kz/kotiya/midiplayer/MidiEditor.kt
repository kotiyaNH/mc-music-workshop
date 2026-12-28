package ci.kz.kotiya.midiplayer

import android.content.Context
import android.graphics.Paint
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.verticalScroll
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
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.draw.clip
import ui.feice.mochi.shape.MochiCapsule
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import java.io.ByteArrayOutputStream
import java.io.File
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.UUID
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.roundToLong
import kotlinx.collections.immutable.persistentListOf
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext
import ui.feice.mochi.basic.MochiBadge
import ui.feice.mochi.basic.MochiButton
import ui.feice.mochi.basic.MochiButtonDefaults
import ui.feice.mochi.basic.MochiButtonStyle
import ui.feice.mochi.basic.MochiConfirmationDialog
import ui.feice.mochi.basic.MochiDialog
import ui.feice.mochi.basic.MochiDialogAction
import ui.feice.mochi.basic.MochiDialogActionRole
import ui.feice.mochi.basic.MochiEmptyState
import ui.feice.mochi.basic.MochiSurface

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
 * 集成方式（父级负责窗口/导航与落盘，本文件不改曲库）：
 * ```
 * MidiEditorScreen(
 *     parsed = parsedMidi, title = song.title,
 *     onExport = { bytes, suggestedName -> /* 旧契约：无回执 */ },
 *     onClose = { /* 关窗 */ },
 *     onExportWithResult = { bytes, suggestedName, onResult ->
 *         /* 存为新文件并入库；落盘成功后 onResult(true)，
 *            失败 onResult(false)。只调一次，可任意线程。 */
 *     },
 *     onDirtyChanged = { dirty -> /* 父级据此拦切模式/关窗 */ },
 * )
 * ```
 * 导出回执契约（26.4.6）：只有 [onExportWithResult] 回报 true 后
 * 才清除「未保存」并删除草稿；失败/未接回执时 dirty 保留，绝不
 * 假成功。旧 [onExport] 仍可编译，但会被视为「已提交、未确认」。
 *
 * 导出的是全新 SMF（format 1：指挥轨 + 每通道一轨，含标题/拍号/
 * 调号/速度图/每通道 program），属**有损重写**：原曲的 CC、弯音、
 * 歌词、SysEx、触后、标记不保留，中途换音色只剩每通道一个
 * program，拍号按文档 beatsPerBar/beatUnit 写出（fromParsed 取
 * 原曲真分母，6/8 等导出仍为 6/8）。导出前 UI 明示清单并建议
 * 另存新文件；父级不得把字节回写原曲路径。需要保真合并时在
 * 集成层另行处理。
 *
 * 草稿：parsed 重载默认把未保存编辑自动存到应用私有目录
 * （filesDir/midi_editor_drafts，按曲目内容指纹分文件），切模式/
 * 进程回收后重开同一曲目自动恢复并提示可放弃；导出确认成功后
 * 删除。父级自持 state 的重载不写草稿，由父级负责保存。
 *
 * 安卓 [MidiNote] 只有秒、[ParsedMidi] 的 division 私有，故
 * [MidiEditorState.fromParsed] 以 PPQ=480 + 速度段把秒换算回 tick，
 * 导出时序与原曲一致到 tick 量化精度；若日后 ParsedMidi 暴露
 * startTick/division，只需改 fromParsed 一处。
 */

// ---------------------------------------------------------------------------
// 纯逻辑：模型
// ---------------------------------------------------------------------------

/**
 * tick 上限：SMF delta-time VLQ 最多 4 字节（0x0FFFFFFF）。
 * 所有 tick 入口都钳到 [0, MAX_TICK]，写出永不超 4 字节 VLQ。
 */
const val MIDI_EDITOR_MAX_TICK: Int = 0x0FFF_FFFF

/**
 * 可编辑音符（tick 域；id 在编辑会话内稳定，撤销/重做不换号）。
 * 构造即校验不变量（越界直接抛 IllegalArgumentException，
 * 不静默改长/钳通道）；外部数据入口（fromParsed/草稿）先消毒
 * 再构造。id 唯一性由 [MidiEditorState] 初始化时查重重编保证。
 */
data class EditableNote(
    val id: Int,
    val startTick: Int,
    val endTick: Int,
    val pitch: Int,
    val channel: Int,
    val velocity: Int,
) {
    init {
        require(startTick in 0 until MIDI_EDITOR_MAX_TICK) {
            "startTick 越界: $startTick"
        }
        require(endTick in (startTick + 1)..MIDI_EDITOR_MAX_TICK) {
            "endTick 必须 > startTick 且 <= $MIDI_EDITOR_MAX_TICK: $endTick"
        }
        require(pitch in 0..127) { "pitch 越界: $pitch" }
        require(channel in 0..15) { "channel 越界: $channel" }
        require(velocity in 1..127) { "velocity 越界: $velocity" }
    }

    val durationTicks: Int get() = endTick - startTick
}

/** 速度事件：tick 起每四分音符微秒数。 */
data class EditorTempo(val tick: Int, val microsPerQuarter: Int) {
    init {
        require(tick in 0..MIDI_EDITOR_MAX_TICK) { "tempo tick 越界: $tick" }
        require(microsPerQuarter in 1..0xFF_FFFF) {
            "microsPerQuarter 越界: $microsPerQuarter"
        }
    }

    val bpm: Double get() = 60_000_000.0 / microsPerQuarter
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
    /** 调号升降数 -7..7（导出写 meta 0x59；0 且非小调时省略）。 */
    val keyFifths: Int = 0,
    /** 调号是否为小调。 */
    val keyMinor: Boolean = false,
) {
    init {
        require(division in 1..0x7FFF) { "division 越界: $division" }
        require(beatsPerBar in 1..255) { "beatsPerBar 越界: $beatsPerBar" }
        require(beatUnit in setOf(1, 2, 4, 8, 16, 32, 64)) {
            "beatUnit 必须是 2 的幂: $beatUnit"
        }
        require(keyFifths in -7..7) { "keyFifths 越界: $keyFifths" }
        require(programs.all { (ch, prog) -> ch in 0..15 && prog in 0..127 }) {
            "programs 通道/program 越界: $programs"
        }
    }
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
 * 无变化时返回 false 且不入撤销栈）。
 *
 * 线程约定：变更方法只在 UI 线程调用；[notes]/[isDirty]/
 * [exportBytes] 可任意线程读——notes 整表替换且 @Volatile 发布，
 * 读到的是某一时刻的完整不可变快照，不会读到半成品。
 *
 * 初始化即查重重编音符 id（重复/负数 id 换新号，首个保留），
 * 保证选中/删除/LazyColumn key 不会一改多音或重复 key 崩溃。
 */
class MidiEditorState(initial: MidiEditorDocument) {

    /** 元信息（notes 字段为 id 规范化后的初始快照，当前音符看 [notes]）。 */
    val document: MidiEditorDocument

    @Volatile
    var notes: List<EditableNote>
        private set

    var selectedId: Int? = null
        private set

    private val initialNotes: List<EditableNote>

    /**
     * 最近一次**确认落盘**导出时的音符快照；isDirty 以它为基准。
     * 未确认（旧 onExport 无回执/落盘失败）不前移基准。
     */
    @Volatile
    private var exportedNotes: List<EditableNote>? = null

    /** dirty 缓存：只在变更时做全表相等比较，重组期 O(1) 读。 */
    @Volatile
    private var dirtyCache: Boolean = false

    private var nextId: Int
    private val undoStack = ArrayDeque<List<EditableNote>>()
    private val redoStack = ArrayDeque<List<EditableNote>>()

    /** 通道缓存：变更时重算，重组期不做 distinct+sort。 */
    @Volatile
    private var channelsCache: List<Int>

    init {
        val normalized = normalizeIds(initial.notes)
        document = initial.copy(notes = normalized)
        notes = sortNotes(normalized)
        initialNotes = notes
        nextId = (notes.maxOfOrNull { it.id } ?: -1) + 1
        channelsCache = computeChannels(notes)
    }

    val selectedNote: EditableNote?
        get() = selectedId?.let { id -> notes.firstOrNull { it.id == id } }

    val canUndo: Boolean get() = undoStack.isNotEmpty()
    val canRedo: Boolean get() = redoStack.isNotEmpty()
    val undoDepth: Int get() = undoStack.size

    /** 与打开/最近一次确认落盘导出时相比是否有未导出改动。 */
    val isDirty: Boolean get() = dirtyCache

    /**
     * 导出**确认落盘成功**后调用，dirty 基准前移到 [snapshot]
     * （导出开始时抓的音符表）。导出期间又改了音符则仍为 dirty。
     * 落盘失败/未确认绝不能调用本方法。
     */
    fun markExported(snapshot: List<EditableNote> = notes) {
        exportedNotes = snapshot
        dirtyCache = notes != snapshot
    }

    /** 打开时的初始音符（放弃草稿/重置用）。 */
    fun initialSnapshot(): List<EditableNote> = initialNotes

    /**
     * 用草稿音符替换当前表（恢复自动保存草稿）：id 查重重编、
     * 清空撤销栈、dirty 以初始表为基准重算。不入撤销栈。
     */
    fun restoreDraftNotes(draft: List<EditableNote>) {
        notes = sortNotes(normalizeIds(draft))
        nextId = (notes.maxOfOrNull { it.id } ?: -1) + 1
        undoStack.clear()
        redoStack.clear()
        selectedId = null
        channelsCache = computeChannels(notes)
        refreshDirty()
    }

    /** 放弃全部编辑，回到打开时状态（放弃草稿时用）。 */
    fun resetToInitial() {
        restoreDraftNotes(initialNotes)
    }

    /**
     * 同通道同音高重叠的音符对数（导出时前音会被截断到后音
     * 起始处，见 [MidiSmfWriter]；UI 在导出确认里明示处数）。
     */
    fun overlappingNoteCount(): Int {
        var count = 0
        val lastEndByKey = HashMap<Int, Int>()
        for (note in notes) { // notes 已按 start 升序
            val key = note.channel * 128 + note.pitch
            val lastEnd = lastEndByKey[key]
            if (lastEnd != null && note.startTick < lastEnd) count++
            if (lastEnd == null || note.endTick > lastEnd) {
                lastEndByKey[key] = note.endTick
            }
        }
        return count
    }

    /** 出现过的通道（含只有 program 无音符的通道），升序。 */
    val channels: List<Int> get() = channelsCache

    private fun computeChannels(list: List<EditableNote>): List<Int> {
        // 无分配扫描：旧版每编辑 map+distinct+sorted 全表建中间表，
        // 大曲一次编辑白分配几十万装箱整数。
        val present = BooleanArray(16)
        for (ch in document.programs.keys) {
            if (ch in 0..15) present[ch] = true
        }
        for (note in list) present[note.channel] = true
        val result = ArrayList<Int>(16)
        for (ch in 0 until 16) if (present[ch]) result.add(ch)
        return result
    }

    private fun refreshDirty() {
        val baseline = exportedNotes ?: initialNotes
        dirtyCache = when {
            notes === baseline -> false
            // 增删音后大小必不同，O(1) 判 dirty，不全表比对
            notes.size != baseline.size -> true
            else -> notes != baseline
        }
    }

    /**
     * id 查重重编：首个出现的非负 id 保留，重复/负数换新号
     * （从现有最大 id+1 起）；最大 id 贴近 Int 上限时整表重编
     * 0..n-1，避免 nextId 溢出成负数。
     */
    private fun normalizeIds(list: List<EditableNote>): List<EditableNote> {
        if (list.isEmpty()) return list
        val maxId = list.maxOf { it.id }
        if (maxId > Int.MAX_VALUE - list.size - 1) {
            return list.mapIndexed { index, note -> note.copy(id = index) }
        }
        val seen = HashSet<Int>()
        var fresh = max(maxId + 1, 0)
        return list.map { note ->
            if (note.id >= 0 && seen.add(note.id)) {
                note
            } else {
                val reassigned = note.copy(id = fresh)
                seen.add(fresh)
                fresh++
                reassigned
            }
        }
    }

    /** 分配新 id；号段耗尽时整表重编（极端情况，保不溢出）。 */
    private fun allocateId(): Int {
        if (nextId == Int.MAX_VALUE) {
            val oldSelected = selectedId
            val renumbered = notes.mapIndexed { index, note ->
                note.copy(id = index)
            }
            selectedId = oldSelected?.let { old ->
                notes.indexOfFirst { it.id == old }.takeIf { it >= 0 }
            }
            notes = renumbered
            nextId = renumbered.size
            refreshDirty()
        }
        return nextId++
    }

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
        val pitch = (note.pitch.toLong() + semitones).coerceIn(0L, 127L).toInt()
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
        val target = note.durationTicks.toLong() + deltaTicks
        return setSelectedDuration(
            target.coerceIn(1L, MIDI_EDITOR_MAX_TICK.toLong()).toInt(),
        )
    }

    /** 时值缩放（如 1/2、2/1），结果钳到最短时值。 */
    fun scaleSelectedDuration(numerator: Int, denominator: Int): Boolean {
        val note = selectedNote ?: return false
        if (numerator <= 0 || denominator <= 0) return false
        val scaled = note.durationTicks.toDouble() * numerator / denominator
        if (!scaled.isFinite()) return false
        return setSelectedDuration(
            scaled.coerceIn(1.0, MIDI_EDITOR_MAX_TICK.toDouble()).roundToInt(),
        )
    }

    fun setSelectedDuration(durationTicks: Int): Boolean {
        val note = selectedNote ?: return false
        val maxDuration = MIDI_EDITOR_MAX_TICK - note.startTick
        val duration = durationTicks.coerceIn(
            min(minDurationTicks, maxDuration), maxDuration,
        )
        if (duration == note.durationTicks) return false
        return replace(note.copy(endTick = note.startTick + duration))
    }

    /** 移动选中音符起始位置（tick 增量，不早于 0）。 */
    fun moveSelected(deltaTicks: Int): Boolean {
        val note = selectedNote ?: return false
        val maxStart = MIDI_EDITOR_MAX_TICK - note.durationTicks
        val start = (note.startTick.toLong() + deltaTicks)
            .coerceIn(0L, maxStart.toLong()).toInt()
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
        val index = notes.indexOfFirst { it.id == note.id }
        if (index < 0) return false
        val next = ArrayList(notes)
        next.removeAt(index)
        commitSorted(next)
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
        val start = startTick.coerceIn(0, MIDI_EDITOR_MAX_TICK - 1)
        val maxDuration = MIDI_EDITOR_MAX_TICK - start
        val duration = durationTicks.coerceIn(
            min(minDurationTicks, maxDuration), maxDuration,
        )
        val note = EditableNote(
            id = allocateId(),
            startTick = start,
            endTick = start + duration,
            pitch = pitch.coerceIn(0, 127),
            channel = channel.coerceIn(0, 15),
            velocity = velocity.coerceIn(1, 127),
        )
        commitSorted(insertSorted(notes, note))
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
        trimUndoStacks()
        afterNotesReplaced()
        return true
    }

    fun redo(): Boolean {
        if (redoStack.isEmpty()) return false
        undoStack.addLast(notes)
        notes = redoStack.removeLast()
        trimUndoStacks()
        afterNotesReplaced()
        return true
    }

    /** 当前撤销+重做快照估算字节（封顶校验/自检用）。 */
    val undoRedoBytes: Long
        get() = undoStack.sumOf { snapshotBytes(it) } +
            redoStack.sumOf { snapshotBytes(it) }

    /**
     * 撤销栈按字节封顶：undo+redo 合计 <= [MAX_UNDO_BYTES]（64MB），
     * 超限从最旧快照开始丢（深度上限 [MAX_UNDO] 同时生效）。
     * 至少保留最新一份快照——单份本身超限时（>140 万音，超出
     * 解析上限不会发生）宁可超一点也不让撤销直接失效。
     */
    private fun trimUndoStacks() {
        while (undoStack.size > MAX_UNDO) undoStack.removeFirst()
        while (redoStack.size > MAX_UNDO) redoStack.removeFirst()
        var total = undoRedoBytes
        while (total > MAX_UNDO_BYTES &&
            undoStack.size + redoStack.size > 1
        ) {
            // 先丢更旧一侧：undo 栈底最旧，redo 栈底次之
            val dropped = when {
                undoStack.size > 1 -> undoStack.removeFirst()
                redoStack.size > 1 -> redoStack.removeFirst()
                undoStack.isNotEmpty() -> undoStack.removeFirst()
                else -> redoStack.removeFirst()
            }
            total -= snapshotBytes(dropped)
        }
    }

    private fun afterNotesReplaced() {
        keepSelectionValid()
        channelsCache = computeChannels(notes)
        refreshDirty()
    }

    /** 导出为新 MIDI 字节（SMF format 1）。 */
    fun exportBytes(): ByteArray =
        MidiSmfWriter.write(document.copy(notes = notes))

    /** 最短时值：网格（十六分）的一半，避免缩放出零长音。 */
    val minDurationTicks: Int get() = max(1, document.gridTicks / 2)

    private fun replace(updated: EditableNote): Boolean {
        val index = notes.indexOfFirst { it.id == updated.id }
        if (index < 0) return false
        val old = notes[index]
        if (old == updated) return false
        // 排序键（start/channel/pitch）未变时原位替换，
        // 变了则摘下后二分插入；不再每编辑全量 map+排序。
        val next = ArrayList(notes)
        if (old.startTick == updated.startTick &&
            old.channel == updated.channel &&
            old.pitch == updated.pitch
        ) {
            next[index] = updated
            commitSorted(next)
        } else {
            next.removeAt(index)
            commitSorted(insertSorted(next, updated))
        }
        return true
    }

    /** 二分定位插入点（排序键 start/channel/pitch/id），O(log n) 比较。 */
    private fun insertSorted(
        sorted: List<EditableNote>,
        note: EditableNote,
    ): List<EditableNote> {
        var lo = 0
        var hi = sorted.size
        while (lo < hi) {
            val mid = (lo + hi) ushr 1
            if (compareNotes(sorted[mid], note) < 0) lo = mid + 1 else hi = mid
        }
        val next = ArrayList<EditableNote>(sorted.size + 1)
        next.addAll(sorted.subList(0, lo))
        next.add(note)
        next.addAll(sorted.subList(lo, sorted.size))
        return next
    }

    /**
     * 提交已排序的新表：入撤销栈（字节封顶）、清重做栈。
     * 调用方保证 [next] 按排序键升序，不再全量排序。
     */
    private fun commitSorted(next: List<EditableNote>) {
        undoStack.addLast(notes)
        redoStack.clear()
        trimUndoStacks()
        notes = next
        afterNotesReplaced()
    }

    private fun keepSelectionValid() {
        val id = selectedId ?: return
        if (notes.none { it.id == id }) selectedId = null
    }

    companion object {
        const val MAX_UNDO = 100

        /** 撤销+重做快照合计字节上限（64MB）。 */
        const val MAX_UNDO_BYTES: Long = 64L * 1024 * 1024

        /**
         * 单份快照估算字节：EditableNote 6 个 Int 字段 + 对象头
         * 约 40B，列表引用 8B，按 48B/音保守估算（宁可早丢
         * 旧快照，不让真实占用冲过上限太多）。
         */
        internal fun snapshotBytes(list: List<EditableNote>): Long =
            64L + list.size.toLong() * 48L

        internal fun compareNotes(a: EditableNote, b: EditableNote): Int {
            if (a.startTick != b.startTick) {
                return a.startTick.compareTo(b.startTick)
            }
            if (a.channel != b.channel) return a.channel.compareTo(b.channel)
            if (a.pitch != b.pitch) return a.pitch.compareTo(b.pitch)
            return a.id.compareTo(b.id)
        }

        /** 安卓侧重建 tick 用的固定 PPQ（见文件头说明）。 */
        const val EDITOR_PPQ = 480

        private fun sortNotes(list: List<EditableNote>): List<EditableNote> =
            list.sortedWith { a, b -> compareNotes(a, b) }

        /**
         * 从已解析曲目建编辑会话：秒 -> tick（PPQ 480，速度段分段
         * 换算，速度图原样写入导出）；program 取每通道一个。
         *
         * 容错：NaN/Infinity/负数时间与 BPM 一律消毒（不抛异常）；
         * 首个速度事件不在 0 秒时前置同 BPM 段，早期音符按比例
         * 落 tick 而非全塌到 0；tick 全程 Long 计算并钳到
         * [MIDI_EDITOR_MAX_TICK]；秒->tick 二分找速度段。
         * 调号与拍号分母从 parsed 保留（6/8 等编辑网格/小节与
         * 导出拍号都按真分母）。
         */
        fun fromParsed(parsed: ParsedMidi, title: String? = null): MidiEditorState {
            // SMPTE 曲秒数已按帧率换算，tempo 段不参与
            // 计时：退化 PPQ 480 只留起始速度，否则编辑
            // 导出按 tempo 段二次换算把时长拉歪。
            val rawSegments = (if (parsed.isSmpte) {
                parsed.tempoSegments.take(1)
            } else {
                parsed.tempoSegments
            })
                .filter { it.time.isFinite() && it.bpm.isFinite() && it.bpm > 0.0 }
                .map {
                    TempoSegment(
                        max(0.0, it.time),
                        it.bpm.coerceIn(1.0, 1_000.0),
                    )
                }
                .sortedBy { it.time }
                .ifEmpty { listOf(TempoSegment(0.0, 120.0)) }
            // 同刻多段只留最后一段（后写覆盖）；首段不在 0 秒则前置
            val deduped = ArrayList<TempoSegment>()
            for (segment in rawSegments) {
                if (deduped.lastOrNull()?.time == segment.time) {
                    deduped[deduped.lastIndex] = segment
                } else {
                    deduped.add(segment)
                }
            }
            val segments = if (deduped.first().time > 0.0) {
                listOf(TempoSegment(0.0, deduped.first().bpm)) + deduped
            } else {
                deduped
            }
            // 每段起始 tick：按上一段 BPM 累进（Long 防溢出）
            val segmentTicks = LongArray(segments.size)
            for (i in 1 until segments.size) {
                val dt = max(0.0, segments[i].time - segments[i - 1].time)
                val delta = dt * EDITOR_PPQ * segments[i - 1].bpm / 60.0
                segmentTicks[i] = (segmentTicks[i - 1] + delta)
                    .coerceIn(0.0, MIDI_EDITOR_MAX_TICK.toDouble())
                    .roundToLong()
            }
            fun secondsToTick(seconds: Double): Int {
                if (!seconds.isFinite() || seconds <= 0.0) return 0
                // 二分找最后一个 time <= seconds 的速度段
                var lo = 0
                var hi = segments.size
                while (lo < hi) {
                    val mid = (lo + hi) ushr 1
                    if (segments[mid].time <= seconds) lo = mid + 1 else hi = mid
                }
                val idx = max(0, lo - 1)
                val dt = max(0.0, seconds - segments[idx].time)
                val tick = segmentTicks[idx] +
                    dt * EDITOR_PPQ * segments[idx].bpm / 60.0
                return tick.coerceIn(0.0, MIDI_EDITOR_MAX_TICK.toDouble())
                    .roundToInt()
            }
            val notes = parsed.notes.mapNotNull { note ->
                if (!note.start.isFinite()) return@mapNotNull null
                val start = secondsToTick(note.start)
                    .coerceAtMost(MIDI_EDITOR_MAX_TICK - 1)
                val endRaw = if (note.end.isFinite()) {
                    secondsToTick(note.end)
                } else {
                    start + 1
                }
                EditableNote(
                    id = note.id,
                    startTick = start,
                    endTick = max(start + 1, endRaw)
                        .coerceAtMost(MIDI_EDITOR_MAX_TICK),
                    pitch = note.pitch.coerceIn(0, 127),
                    channel = note.channel.coerceIn(0, 15),
                    velocity = note.velocity.coerceIn(1, 127),
                )
            }
            val tempos = segments.mapIndexed { i, segment ->
                EditorTempo(
                    tick = segmentTicks[i].toInt()
                        .coerceAtMost(MIDI_EDITOR_MAX_TICK),
                    microsPerQuarter = (60_000_000.0 / segment.bpm)
                        .roundToInt().coerceIn(1, 0xFF_FFFF),
                )
            }.distinctBy { it.tick }
            return MidiEditorState(
                MidiEditorDocument(
                    title = title ?: parsed.title,
                    division = EDITOR_PPQ,
                    // 解析器只收分子 1..16；此处放宽到 64 不再静默改拍号
                    beatsPerBar = parsed.beatsPerBar.coerceIn(1, 64),
                    // 解析器已校验 1..64 的 2 的幂；此处再消毒防
                    // 手工构造的 ParsedMidi 越界触发文档 require
                    beatUnit = parsed.beatUnit.takeIf {
                        it in setOf(1, 2, 4, 8, 16, 32, 64)
                    } ?: 4,
                    notes = notes,
                    programs = parsed.channels
                        .filter { it.channel in 0..15 }
                        .associate {
                            it.channel to it.program.coerceIn(0, 127)
                        },
                    tempos = tempos.ifEmpty { listOf(EditorTempo(0, 500_000)) },
                    keyFifths = parsed.keyFifths.coerceIn(-7, 7),
                    keyMinor = parsed.keyMinor,
                ),
            )
        }

        /**
         * 导出建议文件名：消毒（路径分隔符/非法字符/控制字符换
         * 下划线、去首尾点与空格、截 60 字不切代理对、去已有
         * .mid 后缀、Windows 保留名加前缀）+ 时间戳唯一化，
         * 同名反复导出不互相覆盖。父级落盘仍应处理同名存在
         * （改名/备份），不得回写原曲路径。
         */
        fun suggestedExportName(
            title: String,
            epochMs: Long = System.currentTimeMillis(),
        ): String {
            var base = title
                .map { ch ->
                    if (ch in "/\\:*?\"<>|" || ch.code < 0x20 || ch.code == 0x7F) {
                        '_'
                    } else {
                        ch
                    }
                }
                .joinToString("")
                .trim()
                .trim('.', ' ')
            if (base.endsWith(".mid", ignoreCase = true) ||
                base.endsWith(".midi", ignoreCase = true)
            ) {
                base = base.substringBeforeLast('.').trim('.', ' ')
            }
            if (base.length > 60) {
                base = base.take(60)
                if (base.lastOrNull()?.isHighSurrogate() == true) {
                    base = base.dropLast(1)
                }
                base = base.trim('.', ' ')
            }
            if (base.isBlank()) base = "未命名"
            if (base.uppercase(Locale.US) in setOf(
                    "CON", "PRN", "AUX", "NUL",
                    "COM1", "COM2", "COM3", "COM4", "COM5",
                    "COM6", "COM7", "COM8", "COM9",
                    "LPT1", "LPT2", "LPT3", "LPT4", "LPT5",
                    "LPT6", "LPT7", "LPT8", "LPT9",
                )
            ) {
                base = "_$base"
            }
            val stamp = SimpleDateFormat("yyyyMMdd-HHmmssSSS", Locale.US)
                .format(Date(epochMs))
            return "$base-编辑-$stamp.mid"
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
                        (60_000_000.0 / sanitizeBpm(bpm)).roundToInt()
                            .coerceIn(1, 0xFF_FFFF),
                    ),
                ),
            ),
        )

        private fun sanitizeBpm(bpm: Double): Double =
            if (bpm.isFinite() && bpm > 0.0) bpm.coerceIn(1.0, 1_000.0) else 120.0
    }
}

// ---------------------------------------------------------------------------
// 纯逻辑：SMF 写出
// ---------------------------------------------------------------------------

/**
 * 写 Standard MIDI File：format 1，轨 0 = 指挥轨（标题/拍号/
 * 调号/速度），其后每通道一轨（program change + note on/off）。
 * 同 tick 事件顺序：note-off 先于 note-on（同音高紧接重触发不被
 * 旧 off 掐掉），再按音高升序，输出确定性字节（同文档必同
 * 字节，便于去重/测试）。
 *
 * 同通道同音高重叠音符在写出时截断前音（end 收到后音 start；
 * 同 start 只留最长者），避免旧 note-off 掐断新音。编辑模型
 * 本身不改，处数由 [MidiEditorState.overlappingNoteCount] 明示。
 * 无任何通道时补一轨空通道轨，format-1 单轨兼容差的问题避开。
 * 所有 tick 钳到 [MIDI_EDITOR_MAX_TICK]，VLQ 永不超 4 字节。
 */
object MidiSmfWriter {

    fun write(document: MidiEditorDocument): ByteArray {
        val division = document.division.coerceIn(1, 0x7FFF)
        val channels = (document.programs.keys +
            document.notes.map { it.channel })
            .filter { it in 0..15 }.distinct().sorted()
            .ifEmpty { listOf(0) }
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
            1 -> 0; 2 -> 1; 4 -> 2; 8 -> 3; 16 -> 4; 32 -> 5; 64 -> 6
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
        if (document.keyFifths != 0 || document.keyMinor) {
            events.add(
                Event(
                    0, 1,
                    byteArrayOf(
                        0xFF.toByte(), 0x59, 0x02,
                        document.keyFifths.coerceIn(-7, 7).toByte(),
                        if (document.keyMinor) 1 else 0,
                    ),
                ),
            )
        }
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
        val resolved = resolveOverlaps(
            document.notes.filter { it.channel == channel },
        )
        for (note in resolved) {
            val pitch = note.pitch.coerceIn(0, 127)
            val start = note.startTick.coerceIn(0, MIDI_EDITOR_MAX_TICK - 1)
            val end = max(start + 1, note.endTick)
                .coerceAtMost(MIDI_EDITOR_MAX_TICK)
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
        val endTick = resolved.maxOfOrNull { it.endTick } ?: 0
        return encodeTrack(events, endTick = endTick)
    }

    /**
     * 同音高重叠截断：按 (pitch, start, end) 排序后逐音推进，
     * 后音 start 落入前音区间时把前音 end 收到后音 start；
     * 同 start 时短音被收成零长丢弃（留最长者）。
     */
    private fun resolveOverlaps(notes: List<EditableNote>): List<EditableNote> {
        if (notes.size < 2) return notes
        val sorted = notes.sortedWith(
            compareBy({ it.pitch }, { it.startTick }, { it.endTick }),
        )
        val result = ArrayList<EditableNote>(sorted.size)
        var pending: EditableNote? = null
        for (note in sorted) {
            val prev = pending
            if (prev == null || note.pitch != prev.pitch) {
                if (prev != null) result.add(prev)
                pending = note
                continue
            }
            if (note.startTick < prev.endTick) {
                val truncatedEnd = note.startTick
                if (truncatedEnd > prev.startTick) {
                    result.add(prev.copy(endTick = truncatedEnd))
                }
                // 同 start：前音零长丢弃，只留后到（更长）者
            } else {
                result.add(prev)
            }
            pending = note
        }
        pending?.let { result.add(it) }
        return result
    }

    private fun encodeTrack(events: List<Event>, endTick: Int): ByteArray {
        val sorted = events
            .map { it.copy(tick = it.tick.coerceIn(0, MIDI_EDITOR_MAX_TICK)) }
            .sortedWith(compareBy({ it.tick }, { it.order }))
        val body = ByteArrayOutputStream()
        var lastTick = 0
        for (event in sorted) {
            body.write(vlq(event.tick - lastTick))
            body.write(event.bytes)
            lastTick = max(lastTick, event.tick)
        }
        val safeEnd = endTick.coerceIn(lastTick, MIDI_EDITOR_MAX_TICK)
        body.write(vlq(safeEnd - lastTick))
        body.write(byteArrayOf(0xFF.toByte(), 0x2F, 0x00))
        return body.toByteArray()
    }

    /** VLQ 编码，值钳到 4 字节上限 0x0FFFFFFF（SMF 规范）。 */
    private fun vlq(value: Int): ByteArray {
        var remaining = value.coerceIn(0, MIDI_EDITOR_MAX_TICK)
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
// 草稿自动保存（应用私有目录，进程回收/切模式可恢复）
// ---------------------------------------------------------------------------

/**
 * 编辑草稿落盘：filesDir/midi_editor_drafts/<指纹>.draft，
 * 原子写（唯一临时文件 + fsync + 原子改名，并发写不共用
 * 同一 tmp 互相踩），只存音符表（元信息重开时由
 * fromParsed 重建）。指纹 = 曲目内容哈希（时长/全部音符/
 * 速度段/拍号/调号，不含标题——重命名曲目不丢草稿），
 * 同名不同曲不会串草稿；同内容重导入命中同一草稿属预期。
 * 旧版含标题指纹的草稿经 legacyKey 回退读取并迁移。
 * 保存结果以 [SaveResult] 明示（超限/失败不静默），
 * 绝不因草稿 IO 崩编辑器。
 */
private object MidiEditorDraftStore {
    private const val DIR_NAME = "midi_editor_drafts"
    private const val MAX_DRAFT_BYTES = 8 * 1024 * 1024
    private const val MAX_DRAFT_NOTES = 200_000
    private const val MAX_DRAFT_FILES = 20
    private const val MAX_AGE_MS = 30L * 24 * 60 * 60 * 1000

    data class Draft(val savedAtMs: Long, val notes: List<EditableNote>)

    /** 保存结果：超限/失败必须明示，不静默当已保存。 */
    enum class SaveResult { SAVED, TOO_MANY_NOTES, FAILED }

    /** 内容指纹（不含标题：重命名不丢草稿）。 */
    fun fingerprint(parsed: ParsedMidi): String =
        fingerprintInternal(parsed, title = null)

    /** 旧版含标题指纹：仅回退读取旧草稿并迁移到新键。 */
    fun legacyFingerprint(parsed: ParsedMidi, title: String): String =
        fingerprintInternal(parsed, title = title)

    private fun fingerprintInternal(
        parsed: ParsedMidi,
        title: String?,
    ): String {
        var hash = -3750763034362895579L // FNV-1a 64 offset basis
        fun mix(value: Long) {
            var v = value
            repeat(8) {
                hash = hash xor (v and 0xFF)
                hash *= 1099511628211L
                v = v ushr 8
            }
        }
        if (title != null) mix(title.hashCode().toLong())
        mix(parsed.duration.toBits())
        mix(parsed.beatsPerBar.toLong())
        mix(parsed.keyFifths.toLong())
        mix(if (parsed.keyMinor) 1L else 0L)
        mix(parsed.notes.size.toLong())
        for (note in parsed.notes) {
            mix(note.start.toBits())
            mix(note.end.toBits())
            mix(note.pitch.toLong())
            mix(note.channel.toLong())
            mix(note.velocity.toLong())
        }
        mix(parsed.tempoSegments.size.toLong())
        for (segment in parsed.tempoSegments) {
            mix(segment.time.toBits())
            mix(segment.bpm.toBits())
        }
        return "%016x".format(hash)
    }

    private fun draftFile(context: Context, key: String): File =
        File(File(context.filesDir, DIR_NAME), "$key.draft")

    fun load(
        context: Context,
        key: String,
        legacyKey: String? = null,
    ): Draft? {
        loadOne(context, key)?.let { return it }
        if (legacyKey != null && legacyKey != key) {
            val legacy = loadOne(context, legacyKey)
            if (legacy != null) {
                // 迁移到内容指纹键（重命名后仍命中），旧键清掉
                if (save(context, key, legacy.notes) ==
                    SaveResult.SAVED
                ) {
                    delete(context, legacyKey)
                }
                return legacy
            }
        }
        return null
    }

    private fun loadOne(context: Context, key: String): Draft? {
        return try {
            val file = draftFile(context, key)
            if (!file.isFile || file.length() > MAX_DRAFT_BYTES) return null
            val lines = file.readLines(Charsets.UTF_8)
            if (lines.size < 2 || lines[0] != "v1") return null
            val savedAt = lines[1].toLongOrNull() ?: return null
            if (lines.size - 2 > MAX_DRAFT_NOTES) return null
            val notes = ArrayList<EditableNote>(lines.size - 2)
            for (i in 2 until lines.size) {
                val line = lines[i]
                if (line.isBlank()) continue
                val parts = line.split(',')
                if (parts.size != 6) return null
                val nums = parts.map { it.toIntOrNull() ?: return null }
                val start = nums[1].coerceIn(0, MIDI_EDITOR_MAX_TICK - 1)
                notes.add(
                    EditableNote(
                        id = nums[0],
                        startTick = start,
                        endTick = nums[2].coerceIn(
                            start + 1, MIDI_EDITOR_MAX_TICK,
                        ),
                        pitch = nums[3].coerceIn(0, 127),
                        channel = nums[4].coerceIn(0, 15),
                        velocity = nums[5].coerceIn(1, 127),
                    ),
                )
            }
            Draft(savedAt, notes)
        } catch (e: Exception) {
            null
        }
    }

    /**
     * 原子写草稿：唯一 tmp（防抖保存/关窗兜底/双窗口并发
     * 写同一 tmp 互相踩出半截文件）+ fsync + 原子改名
     * 替换。超音符上限回 [SaveResult.TOO_MANY_NOTES]
     * 明示，不静默丢弃。顺带清理过期/超量旧草稿。
     */
    fun save(
        context: Context,
        key: String,
        notes: List<EditableNote>,
    ): SaveResult {
        if (notes.size > MAX_DRAFT_NOTES) {
            return SaveResult.TOO_MANY_NOTES
        }
        val dir = File(context.filesDir, DIR_NAME)
        val tmp = File(dir, "$key.${UUID.randomUUID()}.tmp")
        return try {
            if (!dir.exists()) dir.mkdirs()
            val target = File(dir, "$key.draft")
            java.io.FileOutputStream(tmp).use { out ->
                val writer = out.bufferedWriter(Charsets.UTF_8)
                writer.write("v1\n")
                writer.write("${System.currentTimeMillis()}\n")
                for (note in notes) {
                    writer.write(
                        "${note.id},${note.startTick},${note.endTick}," +
                            "${note.pitch},${note.channel},${note.velocity}\n",
                    )
                }
                writer.flush()
                out.fd.sync()
            }
            try {
                java.nio.file.Files.move(
                    tmp.toPath(), target.toPath(),
                    java.nio.file.StandardCopyOption.ATOMIC_MOVE,
                    java.nio.file.StandardCopyOption.REPLACE_EXISTING,
                )
            } catch (_: java.nio.file.AtomicMoveNotSupportedException) {
                java.nio.file.Files.move(
                    tmp.toPath(), target.toPath(),
                    java.nio.file.StandardCopyOption.REPLACE_EXISTING,
                )
            }
            prune(dir, keep = target)
            SaveResult.SAVED
        } catch (e: Exception) {
            tmp.delete()
            SaveResult.FAILED
        }
    }

    fun delete(
        context: Context,
        key: String,
        legacyKey: String? = null,
    ) {
        try {
            draftFile(context, key).delete()
            if (legacyKey != null && legacyKey != key) {
                draftFile(context, legacyKey).delete()
            }
        } catch (e: Exception) {
            // 草稿清理失败不影响主流程
        }
    }

    private fun prune(dir: File, keep: File) {
        try {
            val now = System.currentTimeMillis()
            // 被杀进程留下的唯一 tmp 残留顺带清（1 小时以上，
            // 不误删并发正在写的 tmp）
            dir.listFiles { f -> f.name.endsWith(".tmp") }
                ?.filter { now - it.lastModified() > 60 * 60 * 1000L }
                ?.forEach { it.delete() }
            val files = dir.listFiles { f -> f.name.endsWith(".draft") }
                ?.sortedByDescending { it.lastModified() } ?: return
            files.forEachIndexed { index, file ->
                if (file != keep &&
                    (index >= MAX_DRAFT_FILES ||
                        now - file.lastModified() > MAX_AGE_MS)
                ) {
                    file.delete()
                }
            }
        } catch (e: Exception) {
            // 清理失败忽略
        }
    }
}

// ---------------------------------------------------------------------------
// UI：编号模块玻璃黑白灰（复用 MainActivity 的 Win / ModuleCard）
// ---------------------------------------------------------------------------

/**
 * 编辑器整屏。需要有界高度（窗口/页面内使用，音符列表占剩余高度）。
 *
 * 导出契约：优先走 [onExportWithResult]——父级落盘/入库后回调
 * onResult(true/false)，只有 true 才清除未保存并删草稿；失败
 * 保留 dirty 可重试。未接回执时退回旧 [onExport]，视为「已提交、
 * 未确认」，dirty 不清除（防假成功）。导出前弹有损重写明示
 * 确认，建议另存；建议文件名已消毒+时间戳唯一化。
 *
 * 关闭契约：点「关闭」时 dirty 会弹确认（继续编辑/先导出/
 * 放弃并关闭）。切模式/关窗由父级控制时，父级须用
 * [onDirtyChanged] 拦截，或依赖草稿自动保存恢复（本重载默认开，
 * [enableDraft] 可关）。点卷帘音符选中，点空白设加音光标，
 * 长按空白直接加音。
 */
@Composable
fun MidiEditorScreen(
    parsed: ParsedMidi,
    title: String,
    onExport: (bytes: ByteArray, suggestedName: String) -> Unit = { _, _ -> },
    modifier: Modifier = Modifier,
    onClose: (() -> Unit)? = null,
    onExportWithResult: (
        (bytes: ByteArray, suggestedName: String, onResult: (Boolean) -> Unit) -> Unit
    )? = null,
    onDirtyChanged: ((Boolean) -> Unit)? = null,
    enableDraft: Boolean = true,
) {
    val context = LocalContext.current.applicationContext
    // 内容指纹键（重命名不丢草稿）；旧含标题键仅回退迁移
    val draftKey = remember(parsed) {
        MidiEditorDraftStore.fingerprint(parsed)
    }
    val legacyDraftKey = remember(parsed, title) {
        MidiEditorDraftStore.legacyFingerprint(parsed, title)
    }
    var draftSaveWarning by remember(parsed) {
        mutableStateOf<String?>(null)
    }
    var draftTick by remember(parsed) { mutableIntStateOf(0) }
    var bannerDismissed by remember(parsed) { mutableStateOf(false) }
    // 建会话 + 恢复草稿（同步读小文件，避免恢复与用户编辑竞态）
    val (state, restoredAtMs) = remember(parsed) {
        val created = MidiEditorState.fromParsed(parsed, title)
        var restoredAt: Long? = null
        if (enableDraft) {
            val draft = MidiEditorDraftStore.load(
                context, draftKey, legacyDraftKey,
            )
            if (draft != null && draft.notes != created.initialSnapshot()) {
                created.restoreDraftNotes(draft.notes)
                restoredAt = draft.savedAtMs
            } else if (draft != null) {
                // 草稿与原曲一致（已导出/已放弃的残留），清掉
                MidiEditorDraftStore.delete(
                    context, draftKey, legacyDraftKey,
                )
            }
        }
        created to restoredAt
    }
    // 草稿防抖自动保存：每次编辑后 600ms 落盘；变回干净则删草稿
    LaunchedEffect(state, draftTick, enableDraft) {
        if (!enableDraft || draftTick == 0) return@LaunchedEffect
        delay(600)
        val snapshot = state.notes
        val dirty = state.isDirty
        val result = withContext(Dispatchers.IO) {
            if (dirty) {
                MidiEditorDraftStore.save(context, draftKey, snapshot)
            } else {
                MidiEditorDraftStore.delete(
                    context, draftKey, legacyDraftKey,
                )
                MidiEditorDraftStore.SaveResult.SAVED
            }
        }
        // 超限/失败明示：草稿没存上绝不装作已自动保存
        draftSaveWarning = when (result) {
            MidiEditorDraftStore.SaveResult.SAVED -> null
            MidiEditorDraftStore.SaveResult.TOO_MANY_NOTES ->
                "音符太多，草稿自动保存已停用" +
                    "（超过 20 万音符上限），请及时导出"
            MidiEditorDraftStore.SaveResult.FAILED ->
                "草稿自动保存失败，请及时导出以免丢失编辑"
        }
    }
    // 切模式/关窗离开组合时同步兜底写一份（大曲跳过，靠防抖那份）
    DisposableEffect(state, enableDraft) {
        onDispose {
            if (enableDraft && state.isDirty && state.notes.size <= 50_000) {
                MidiEditorDraftStore.save(context, draftKey, state.notes)
            }
        }
    }
    // 导出确认成功后删草稿（失败保留）
    val wrappedExportWithResult:
        ((ByteArray, String, (Boolean) -> Unit) -> Unit)? =
        onExportWithResult?.let { delegate ->
            { bytes, name, onResult ->
                delegate(bytes, name) { ok ->
                    if (ok && enableDraft) {
                        MidiEditorDraftStore.delete(
                            context, draftKey, legacyDraftKey,
                        )
                        // 防在途防抖保存把已删草稿写回：再触发一轮
                        // 对账（干净删草稿、又有新修改则存新草稿）
                        draftTick++
                    }
                    onResult(ok)
                }
            }
        }
    val draftNotice = if (draftSaveWarning != null) {
        draftSaveWarning
    } else if (restoredAtMs != null && !bannerDismissed) {
        val time = SimpleDateFormat("MM-dd HH:mm", Locale.getDefault())
            .format(Date(restoredAtMs))
        "已恢复未保存草稿（$time 自动保存），导出确认后自动清除"
    } else {
        null
    }
    MidiEditorScreen(
        state = state,
        title = title,
        onExport = onExport,
        modifier = modifier,
        onClose = onClose,
        onExportWithResult = wrappedExportWithResult,
        onDirtyChanged = onDirtyChanged,
        onEdited = { draftTick++ },
        draftNotice = draftNotice,
        onDiscardDraft = {
            MidiEditorDraftStore.delete(
                context, draftKey, legacyDraftKey,
            )
            bannerDismissed = true
        },
        onDismissDraftNotice = { bannerDismissed = true },
        draftEnabled = enableDraft,
    )
}

/**
 * 同上，但编辑会话由父级持有（可预置/续编/单测注入）。
 * 本重载不写草稿文件；[draftNotice] 等参数供 parsed 重载注入
 * 恢复提示，父级自持时一般不传。
 */
@Composable
fun MidiEditorScreen(
    state: MidiEditorState,
    title: String,
    onExport: (bytes: ByteArray, suggestedName: String) -> Unit = { _, _ -> },
    modifier: Modifier = Modifier,
    onClose: (() -> Unit)? = null,
    onExportWithResult: (
        (bytes: ByteArray, suggestedName: String, onResult: (Boolean) -> Unit) -> Unit
    )? = null,
    onDirtyChanged: ((Boolean) -> Unit)? = null,
    onEdited: (() -> Unit)? = null,
    draftNotice: String? = null,
    onDiscardDraft: (() -> Unit)? = null,
    onDismissDraftNotice: (() -> Unit)? = null,
    draftEnabled: Boolean = false,
) {
    // 逻辑层非 Compose 状态：每次变更后 bump 版本触发重组
    var version by remember(state) { mutableIntStateOf(0) }
    fun act(block: () -> Unit) {
        block()
        version++
        onEdited?.invoke()
    }
    val recomposeVersion = version // 读取即订阅，act 后整屏重组
    check(recomposeVersion >= 0)

    // dirty 变化通知父级（拦切模式/关窗）；初次组合也报一次，
    // 同值不重复报，父级回调里 setState 不会自激
    var lastReportedDirty by remember(state) {
        mutableStateOf<Boolean?>(null)
    }
    LaunchedEffect(state, version) {
        val dirty = state.isDirty
        if (dirty != lastReportedDirty) {
            lastReportedDirty = dirty
            onDirtyChanged?.invoke(dirty)
        }
    }

    val document = state.document
    var channelFilter by remember(state) { mutableStateOf<Int?>(null) }
    var visibleBars by remember(state) { mutableIntStateOf(4) }
    var viewStartTick by remember(state) { mutableIntStateOf(0) }
    // 加音光标（点空白设定；默认曲首中央 C）
    var cursorTick by remember(state) { mutableIntStateOf(0) }
    var cursorPitch by remember(state) { mutableIntStateOf(60) }
    // 导出状态机：确认有损 -> 导出中（防连点）-> 回执定 dirty
    var exporting by remember(state) { mutableStateOf(false) }
    var exportNotice by remember(state) { mutableStateOf<String?>(null) }
    var showExportConfirm by remember(state) { mutableStateOf(false) }
    var showCloseConfirm by remember(state) { mutableStateOf(false) }
    var exportToken by remember(state) { mutableIntStateOf(0) }
    val overlapCount = remember(state, version) {
        state.overlappingNoteCount()
    }

    fun startExport() {
        if (exporting) return
        val snapshot = state.notes
        val bytes = try {
            state.exportBytes()
        } catch (e: Exception) {
            exportNotice = "导出失败：${e.message ?: "生成 MIDI 出错"}；修改仍保留"
            return
        }
        val name = MidiEditorState.suggestedExportName(title)
        val delegate = onExportWithResult
        if (delegate == null) {
            // 旧契约无回执：只报已提交，不清 dirty、不删草稿
            try {
                onExport(bytes, name)
                exportNotice =
                    "已提交导出「$name」，等待曲库确认落盘；未确认前仍显示未保存"
            } catch (e: Exception) {
                exportNotice =
                    "导出失败：${e.message ?: "未知错误"}；修改仍保留，可重试"
            }
            return
        }
        exporting = true
        exportNotice = "正在导出「$name」…"
        exportToken += 1
        val token = exportToken
        val settled = AtomicBoolean(false)
        try {
            delegate(bytes, name) result@{ ok ->
                // 回执只认第一次、只认本次导出；可任意线程回调
                if (!settled.compareAndSet(false, true)) return@result
                if (token != exportToken) return@result
                if (ok) state.markExported(snapshot)
                exporting = false
                exportNotice = if (ok) {
                    if (state.isDirty) {
                        "已导出并确认落盘：$name（导出后又有新修改，未保存）"
                    } else {
                        "已导出并确认落盘：$name"
                    }
                } else {
                    "导出失败，未落盘；修改仍保留，可重试"
                }
                version++
                if (state.isDirty != lastReportedDirty) {
                    lastReportedDirty = state.isDirty
                    onDirtyChanged?.invoke(state.isDirty)
                }
            }
        } catch (e: Exception) {
            if (settled.compareAndSet(false, true)) {
                exporting = false
                exportNotice =
                    "导出失败：${e.message ?: "未知错误"}；修改仍保留，可重试"
            }
        }
    }

    fun requestClose() {
        if (state.isDirty) {
            showCloseConfirm = true
        } else {
            onClose?.invoke()
        }
    }

    // 筛选通道被删光时自动回退全部通道，不留不可见的筛选
    val effectiveChannelFilter =
        channelFilter?.takeIf { it in state.channels }
    val visibleNotes = remember(state, version, effectiveChannelFilter) {
        state.notesInChannel(effectiveChannelFilter)
    }
    val selected = remember(state, version) { state.selectedNote }
    val addChannel = effectiveChannelFilter ?: selected?.channel
        ?: state.channels.firstOrNull() ?: 0

    fun ensureVisible(tick: Int) {
        val span = document.ticksPerBar * visibleBars
        if (tick < viewStartTick || tick >= viewStartTick + span) {
            viewStartTick = max(0, tick - document.ticksPerBar)
        }
    }

    // 卷帘弹性高：容器够高时 240dp 正常高；容器不足时
    // 按容器高收缩（下限 120dp 保可点选），不把下方
    // 检查器/音符列表顶出窗外。460dp 为非卷帘固定堆叠
    // 预留（设计高 700 - 卷帘 240，与 ShellTokens
    // designContentHeightDp(EDITOR) 同口径）；容器再矮
    // 时卷帘停在下限，剩余靠窗口侧定高滚动兜底。
    val density = LocalDensity.current
    var containerHeightDp by remember { mutableStateOf(0.dp) }
    val rollHeightDp = if (containerHeightDp <= 0.dp) {
        240.dp
    } else {
        (containerHeightDp - 460.dp).coerceIn(120.dp, 240.dp)
    }
    // 横屏小窗（高 <700dp）：固定堆叠（工具+卷帘下限
    // 120+检查器）已超窗高，旧版根 Column 不可滚，
    // 检查器/音符列表被顶出窗外不可达。矮窗改根布局
    // 纵滚 + 音符列表定高 360dp（内层 LazyColumn 自滚），
    // 全部模块滚动可达；高窗保持 weight 撑满不滚。
    val compactHeight = containerHeightDp > 0.dp &&
        containerHeightDp < 700.dp
    val rootScroll = rememberScrollState()
    Column(
        modifier.fillMaxSize()
            .onSizeChanged { size ->
                containerHeightDp = with(density) {
                    size.height.toDp()
                }
            }
            .then(
                if (compactHeight) {
                    Modifier.verticalScroll(rootScroll)
                } else {
                    Modifier
                },
            )
            .padding(12.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        if (draftNotice != null) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                modifier = Modifier.fillMaxWidth(),
            ) {
                Text(
                    draftNotice,
                    color = Win.TextMain,
                    fontSize = 12.sp,
                    modifier = Modifier.weight(1f),
                )
                if (onDiscardDraft != null) {
                    EditorChip("放弃草稿", danger = true) {
                        act { state.resetToInitial() }
                        onDiscardDraft.invoke()
                    }
                }
                if (onDismissDraftNotice != null) {
                    EditorChip("知道了") { onDismissDraftNotice.invoke() }
                }
            }
        }
        // 01 工具
        ModuleCard("01", "MIDI 编辑", enterIndex = 0) {
            // 窄窗（320–360）标题行固定件超宽：整行横滚，
            // 撤销/重做/导出/关闭不被裁出屏外
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                modifier = Modifier.horizontalScroll(
                    rememberScrollState(),
                ),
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
                    // 未保存状态：MochiBadge（与设置页同口径，
                    // 琥珀底白字保对比，弹出/收回由库给）
                    MochiBadge(
                        text = "未保存",
                        color = Color(0xFF8A6D1F),
                        contentColor = Color.White,
                    )
                }
                // 原生工具栏分组：撤销/重做同组，
                // 导出主操作与关闭独立（27.8.38）
                Row(
                    horizontalArrangement =
                        Arrangement.spacedBy(2.dp),
                    modifier = Modifier
                        .clip(MochiCapsule)
                        .background(Win.GlassFill)
                        .padding(2.dp),
                ) {
                    EditorChip("撤销", enabled = state.canUndo) {
                        act { state.undo() }
                    }
                    EditorChip("重做", enabled = state.canRedo) {
                        act { state.redo() }
                    }
                }
                EditorChip(
                    if (exporting) "导出中…" else "导出另存",
                    filled = true,
                    enabled = !exporting,
                ) {
                    showExportConfirm = true
                }
                if (onClose != null) {
                    EditorChip("关闭") { requestClose() }
                }
            }
            Spacer(Modifier.height(8.dp))
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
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
                EditorChip(
                    "全部通道",
                    filled = effectiveChannelFilter == null,
                ) {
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
                    EditorChip(
                        label,
                        filled = effectiveChannelFilter == channel,
                    ) {
                        channelFilter =
                            if (effectiveChannelFilter == channel) {
                                null
                            } else {
                                channel
                            }
                    }
                }
            }
            if (exportNotice != null) {
                Spacer(Modifier.height(8.dp))
                Text(
                    exportNotice ?: "",
                    color = Win.TextDim,
                    fontSize = 11.sp,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                )
            }
        }

        // 02 卷帘
        ModuleCard("02", "钢琴卷帘", enterIndex = 1) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                modifier = Modifier.horizontalScroll(
                    rememberScrollState(),
                ),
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
                heightDp = rollHeightDp,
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
                horizontalArrangement = Arrangement.spacedBy(8.dp),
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
                EditorChip("力度 −10", enabled = has) {
                    act {
                        state.selectedNote?.let {
                            state.setSelectedVelocity(it.velocity - 10)
                        }
                    }
                }
                EditorChip("力度 ＋10", enabled = has) {
                    act {
                        state.selectedNote?.let {
                            state.setSelectedVelocity(it.velocity + 10)
                        }
                    }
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
            modifier = if (compactHeight) {
                Modifier.height(360.dp)
            } else {
                Modifier.weight(1f)
            },
        ) {
            if (visibleNotes.isEmpty()) {
                MochiEmptyState(
                    title = "暂无音符",
                    message = "在卷帘长按空白，或点「＋ 加音」",
                    modifier = Modifier.semantics {
                        liveRegion = LiveRegionMode.Polite
                        contentDescription =
                            "暂无音符。在卷帘长按空白，或点加音"
                    },
                )
            } else {
                LazyColumn(Modifier.weight(1f)) {
                    itemsIndexed(visibleNotes, key = { _, note -> note.id }) { index, note ->
                        val isSelected = note.id == state.selectedId
                        // 音符行：MochiSurface 整行按压高光+
                        // 焦点环，选中底色与点选/定位不变
                        MochiSurface(
                            modifier = Modifier.fillMaxWidth()
                                .semantics(mergeDescendants = true) {
                                    contentDescription =
                                        "音符 ${MidiPitchNames.name(note.pitch)}，" +
                                            "通道 ${note.channel + 1}，" +
                                            barBeatText(
                                                document,
                                                note.startTick,
                                            ) + "，点按选中"
                                    stateDescription =
                                        if (isSelected) {
                                            "已选中"
                                        } else {
                                            "未选中"
                                        }
                                },
                            shape = WinRadius.Inner,
                            color = if (isSelected) {
                                Win.SelectedSoft
                            } else {
                                Color.Transparent
                            },
                            contentColor = Win.TextMain,
                            onClick = {
                                act { state.select(note.id) }
                                ensureVisible(note.startTick)
                            },
                        ) {
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                            modifier = Modifier.fillMaxWidth()
                                .padding(horizontal = 8.dp, vertical = 8.dp),
                        ) {
                            if (isSelected) {
                                Box(
                                    Modifier.size(6.dp)
                                        .background(Win.Green, CircleShape),
                                )
                            } else {
                                Spacer(Modifier.width(8.dp))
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

    // 导出确认：MochiConfirmationDialog（玻璃卡+胶囊动作），
    // 文案逐字保留；动作 onClick 后库自动调 onDismissRequest
    // 关框（仓内先例），故动作内不重复关。点外/返回取消不变。
    MochiConfirmationDialog(
        visible = showExportConfirm,
        onDismissRequest = { showExportConfirm = false },
        title = "导出为新 MIDI（有损重写）",
        message = buildString {
            append("导出的是重新生成的 MIDI，只保留音符、速度图、")
            append("拍号、调号与每通道一个音色。\n")
            append("将丢弃：CC 控制器、弯音、歌词、SysEx、触后、")
            append("标记等非音符事件；中途换音色只留一个。\n")
            append(
                "拍号按 ${document.beatsPerBar}/" +
                    "${document.beatUnit} 写出。\n",
            )
            if (overlapCount > 0) {
                append(
                    "同通道同音高重叠 $overlapCount 处，" +
                        "导出时前音将被截断。\n",
                )
            }
            if (state.notes.isEmpty()) {
                append("当前为 0 个音符，导出的是空曲。\n")
            }
            append("建议另存为新文件，不要覆盖原曲；")
            append("文件名已消毒并带时间戳，不会与旧导出重名。")
        },
        actions = persistentListOf(
            MochiDialogAction(
                label = "另存导出",
                role = MochiDialogActionRole.Primary,
            ) {
                startExport()
            },
            MochiDialogAction(
                label = "取消",
                role = MochiDialogActionRole.Cancel,
            ),
        ),
    )

    // 未保存关闭三动作：MochiDialog（先导出/放弃并关闭/
    // 继续编辑一项不少）。先导出置 showExportConfirm 后库
    // 自动关本框，两框不叠；放弃走危险色动作。
    MochiDialog(
        visible = showCloseConfirm,
        onDismissRequest = { showCloseConfirm = false },
        title = "有未保存的修改",
        message = if (draftEnabled) {
            "修改尚未导出确认。草稿已自动保存，" +
                "放弃关闭后重开同一曲目仍可恢复。"
        } else {
            "修改尚未导出确认，放弃关闭将丢失这些修改。"
        },
        dismissOnOutsideTap = true,
        actions = persistentListOf(
            MochiDialogAction(
                label = "先导出",
                role = MochiDialogActionRole.Primary,
            ) {
                showExportConfirm = true
            },
            MochiDialogAction(
                label = "放弃并关闭",
                role = MochiDialogActionRole.Destructive,
            ) {
                onClose?.invoke()
            },
            MochiDialogAction(
                label = "继续编辑",
                role = MochiDialogActionRole.Cancel,
            ),
        ),
    ) {
    }
}

/** 卷帘画布：黑键行底纹 + 小节/拍网格 + 音符块 + 加音光标。 */
@Composable
private fun PianoRoll(
    // 弹性高由调用方按容器高算（正常 240dp，不足收缩）
    heightDp: Dp = 240.dp,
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
    // 纵轴：音符范围外扩（含加音光标，不让光标落在卷帘外），
    // 至少两个八度；无音符时 C3..C5
    // 音域按 notes 引用缓存：重组（光标移动等）不全表 min/max
    val notePitchRange = remember(notes) {
        if (notes.isEmpty()) {
            null
        } else {
            var lo = Int.MAX_VALUE
            var hi = Int.MIN_VALUE
            for (note in notes) {
                if (note.pitch < lo) lo = note.pitch
                if (note.pitch > hi) hi = note.pitch
            }
            lo to hi
        }
    }
    val pitchLo: Int
    val pitchHi: Int
    if (notePitchRange == null) {
        pitchLo = min(48, cursorPitch)
        pitchHi = max(72, cursorPitch)
    } else {
        var lo = min(notePitchRange.first, cursorPitch) - 2
        var hi = max(notePitchRange.second, cursorPitch) + 2
        while (hi - lo < 24) {
            if (lo > 0) lo--
            if (hi < 127) hi++
            if (lo == 0 && hi == 127) break
        }
        pitchLo = max(0, lo)
        pitchHi = min(127, hi)
    }
    val rows = pitchHi - pitchLo + 1
    val viewEndTick = (viewStartTick.toLong() + visibleTicks)
        .coerceAtMost(MIDI_EDITOR_MAX_TICK.toLong()).toInt()
    val gutterDp = 36.dp
    val labelPaint = remember { Paint().apply { isAntiAlias = true } }

    Box(
        Modifier.fillMaxWidth().height(heightDp)
            .clip(WinRadius.Inner)
            .background(Win.LaneEven),
    ) {
        val currentNotes by rememberUpdatedState(notes)
        val currentViewStart by rememberUpdatedState(viewStartTick)
        val currentVisibleTicks by rememberUpdatedState(visibleTicks)
        val currentPitchLo by rememberUpdatedState(pitchLo)
        val currentPitchHi by rememberUpdatedState(pitchHi)
        val currentOnTapNote by rememberUpdatedState(onTapNote)
        val currentOnTapEmpty by rememberUpdatedState(onTapEmpty)
        val currentOnLongPress by rememberUpdatedState(onLongPressEmpty)
        val currentDocument by rememberUpdatedState(document)
        Canvas(
            Modifier.fillMaxSize().pointerInput(Unit) {
                val gutterPx = gutterDp.toPx()
                fun tickAt(offsetX: Float): Int {
                    val frac = (offsetX - gutterPx) /
                        max(1f, size.width.toFloat() - gutterPx)
                    return currentViewStart +
                        (frac * currentVisibleTicks).roundToInt()
                }
                fun pitchAt(offsetY: Float): Int {
                    val rowsNow = currentPitchHi - currentPitchLo + 1
                    val row = (offsetY / max(1f, size.height.toFloat()) * rowsNow)
                        .toInt().coerceIn(0, rowsNow - 1)
                    return currentPitchHi - row
                }
                fun snapNow(tick: Int): Int {
                    val grid = currentDocument.gridTicks
                    return max(0, (tick.toDouble() / grid).roundToInt() * grid)
                }
                detectTapGestures(
                    onTap = { offset ->
                        if (offset.x < gutterPx) return@detectTapGestures
                        val tick = tickAt(offset.x)
                        val pitch = pitchAt(offset.y)
                        val hit = currentNotes.asSequence()
                            .filter {
                                it.pitch == pitch &&
                                    tick in it.startTick until it.endTick
                            }
                            .minByOrNull { it.durationTicks }
                        if (hit != null) {
                            currentOnTapNote(hit)
                        } else {
                            currentOnTapEmpty(snapNow(tick), pitch)
                        }
                    },
                    onLongPress = { offset ->
                        if (offset.x < gutterPx) return@detectTapGestures
                        val tick = tickAt(offset.x)
                        val pitch = pitchAt(offset.y)
                        val hit = currentNotes.any {
                            it.pitch == pitch &&
                                tick in it.startTick until it.endTick
                        }
                        if (!hit) {
                            currentOnLongPress(snapNow(tick), pitch)
                        }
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

            // 黑键行底纹 + C 行标签（Paint 复用，不每帧新建）
            labelPaint.textSize = 10.sp.toPx()
            labelPaint.color = Win.KeyLabel.toArgb()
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
            // 音符块：二分定位窗口（长音回看封顶 16384 个起音，
            // 不从表头扫到窗口）；窗内音数超 4000 时按
            // （音高行 x 像素列）聚合，绘制段恒 <=4000/帧，
            // 选中音单独精确绘制不被聚合吞掉。
            var winLo = 0
            var winHi = notes.size
            while (winLo < winHi) {
                val mid = (winLo + winHi) ushr 1
                if (notes[mid].startTick < viewStartTick) {
                    winLo = mid + 1
                } else {
                    winHi = mid
                }
            }
            val scanFirst = max(0, winLo - 16_384)
            var endLo = winLo
            var endHi = notes.size
            while (endLo < endHi) {
                val mid = (endLo + endHi) ushr 1
                if (notes[mid].startTick < viewEndTick) {
                    endLo = mid + 1
                } else {
                    endHi = mid
                }
            }
            val scanLast = endLo
            val windowCount = scanLast - scanFirst
            if (windowCount <= 4000) {
                for (idx in scanFirst until scanLast) {
                    val note = notes[idx]
                    if (note.endTick <= viewStartTick) continue
                    if (note.pitch !in pitchLo..pitchHi) continue
                    val x1 = max(gutterPx, xOf(note.startTick))
                    val x2 = min(size.width, xOf(note.endTick))
                    val y = yOf(note.pitch)
                    val fill = if (note.id == selectedId) {
                        Win.Accent
                    } else {
                        Win.TextDim.copy(
                            alpha = 0.45f + 0.5f * note.velocity / 127f,
                        )
                    }
                    drawRoundRect(
                        fill,
                        Offset(x1, y + 1f),
                        Size(
                            max(3f, x2 - x1 - 1f),
                            max(3f, rowHeight - 2f),
                        ),
                        CornerRadius(3f, 3f),
                    )
                }
            } else {
                val columns = max(8, 4000 / max(1, rows))
                val colWidth = rollWidth / columns
                // key = pitch * columns + col；value = [x1, x2, maxVel]
                val buckets = HashMap<Int, FloatArray>()
                var selectedNote: EditableNote? = null
                // 扫描同样封顶：超限等距抽样覆盖全窗
                val stride = (windowCount + 47_999) / 48_000
                var idx = scanFirst
                while (idx < scanLast) {
                    val note = notes[idx]
                    idx += stride
                    if (note.endTick <= viewStartTick) continue
                    if (note.pitch !in pitchLo..pitchHi) continue
                    if (note.id == selectedId) {
                        selectedNote = note
                        continue
                    }
                    val x1 = max(gutterPx, xOf(note.startTick))
                    val x2 = min(size.width, xOf(note.endTick))
                    val col = ((x1 - gutterPx) / colWidth).toInt()
                        .coerceIn(0, columns - 1)
                    val key = note.pitch * columns + col
                    val bucket = buckets[key]
                    if (bucket == null) {
                        buckets[key] = floatArrayOf(
                            x1, x2, note.velocity.toFloat(),
                        )
                    } else {
                        if (x1 < bucket[0]) bucket[0] = x1
                        if (x2 > bucket[1]) bucket[1] = x2
                        if (note.velocity > bucket[2]) {
                            bucket[2] = note.velocity.toFloat()
                        }
                    }
                }
                for ((key, bucket) in buckets) {
                    val pitch = key / columns
                    drawRoundRect(
                        Win.TextDim.copy(
                            alpha = 0.45f + 0.5f * bucket[2] / 127f,
                        ),
                        Offset(bucket[0], yOf(pitch) + 1f),
                        Size(
                            max(3f, bucket[1] - bucket[0] - 1f),
                            max(3f, rowHeight - 2f),
                        ),
                        CornerRadius(3f, 3f),
                    )
                }
                selectedNote?.let { note ->
                    val x1 = max(gutterPx, xOf(note.startTick))
                    val x2 = min(size.width, xOf(note.endTick))
                    drawRoundRect(
                        Win.Accent,
                        Offset(x1, yOf(note.pitch) + 1f),
                        Size(
                            max(3f, x2 - x1 - 1f),
                            max(3f, rowHeight - 2f),
                        ),
                        CornerRadius(3f, 3f),
                    )
                }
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

/**
 * 编辑器小胶囊：MochiButton 小档换芯（高 32 保紧凑，
 * 原自绘约 29）。不用 MochiChip：filled 兼主操作、danger
 * 须红字，Chip 无颜色口径且会误报选中语义。无防连点
 * 守卫：移调/缩放/力度/小节翻页需连点，与旧版一致；
 * 按压高光/焦点环/触感由库给，禁用态文案语义补齐。
 */
@Composable
private fun EditorChip(
    label: String,
    enabled: Boolean = true,
    filled: Boolean = false,
    danger: Boolean = false,
    onClick: () -> Unit,
) {
    val style = if (filled) {
        MochiButtonStyle.ProminentGlass
    } else {
        MochiButtonStyle.Glass
    }
    val fg = when {
        !enabled -> Win.TextDisabled
        filled -> Win.OnAccent
        danger -> Win.Danger
        else -> Win.TextMain
    }
    MochiButton(
        onClick = onClick,
        modifier = Modifier.height(44.dp)
            .widthIn(min = 44.dp)
            .semantics(mergeDescendants = true) {
                contentDescription = label
                if (!enabled) stateDescription = "已禁用"
            },
        enabled = enabled,
        style = style,
        colors = MochiButtonDefaults.colors(style).copy(
            container = if (filled) Win.Accent else Win.GlassFill,
            content = fg,
            outline = if (filled) {
                Color.Transparent
            } else {
                Win.GlassHighlight
            },
            disabledContainer = Win.GlassFill,
            disabledContent = Win.TextDisabled,
        ),
        contentPadding = PaddingValues(
            horizontal = 10.dp, vertical = 0.dp,
        ),
        minHeight = 44.dp,
    ) {
        Text(
            label,
            color = fg,
            fontSize = 12.sp,
            fontWeight = if (filled) {
                FontWeight.SemiBold
            } else {
                FontWeight.Medium
            },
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
        "%.2f 拍".format(Locale.US, beats)
    }
}
