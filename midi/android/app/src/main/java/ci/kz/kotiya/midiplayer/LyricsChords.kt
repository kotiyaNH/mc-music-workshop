@file:OptIn(androidx.compose.foundation.layout.ExperimentalLayoutApi::class)

package ci.kz.kotiya.midiplayer

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import ci.kz.kotiya.midiplayer.core2.CoreLyricLine
import ci.kz.kotiya.midiplayer.core2.CoreNote
import ci.kz.kotiya.midiplayer.core2.CoreParsed
import ci.kz.kotiya.midiplayer.core2.CorePlayer
import ci.kz.kotiya.midiplayer.ui2.Ui2
import ci.kz.kotiya.midiplayer.ui2.Ui2Card
import ci.kz.kotiya.midiplayer.ui2.Ui2Chip
import ci.kz.kotiya.midiplayer.ui2.Ui2SectionHeader
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import ui.feice.mochi.basic.MochiBadge
import ui.feice.mochi.basic.MochiButton
import ui.feice.mochi.basic.MochiButtonStyle
import ui.feice.mochi.basic.MochiEmptyState
import ui.feice.mochi.basic.MochiProgressBar
import ui.feice.mochi.basic.MochiSurface

/**
 * 歌词 + 和弦（同步 iOS LyricsChordsView.swift，安卓多窗口形态）：
 *
 * - 纯逻辑 [LyricsChordsAnalysis.analyze]：逐拍扫音符（sweep line），
 *   按「与本拍重叠时长 × 力度因子 + 起音小额加成」累积 12 音级
 *   直方图，再与大三/小三/属七/大七/小七/六/减/增/挂留/九等模板
 *   逐根音匹配打分（覆盖率 + 完整度 + 低音根音加成 - 缺根/缺三音
 *   惩罚），与 iOS 同一套模板与打分。小节和弦为整小节直方图再
 *   识别一次。鼓通道 9 排除。
 * - 拍网格走 [CoreParsed.beatTimes]（四分音符拍点，含变速换算），
 *   小节 = [CoreParsed.beatsPerBar] 拍，拍长按分母
 *   [CoreParsed.beatUnit] 折算（6/8 一拍=八分音符，
 *   四分网格重采样到拍号拍）。beatTimes 为空
 *   （SMPTE/超长曲）时按首个速度段 BPM 合成等距拍格兜底，不假装
 *   是真实拍点——界面不标注来源，但识别仍按拍聚合。
 * - 歌词 [CoreParsed.lyrics] 只有 time+text，粒度可能是整行/单词/
 *   音节，本文件负责分组拼行（间隙/长度/时长/句末标点断行，
 *   Karaoke 的 / 与 \ 断行标记、@ 元数据行丢弃、同刻同文去重）。
 * - UI [LyricsChordsPanel]：当前和弦大字+置信度、和弦进行横条
 *   （当前高亮、点按 seek）、同步歌词列表（当前行高亮、音节级
 *   已唱变亮、自动滚动、点行 seek）。无歌词/无和弦明说空状态。
 */

// ---------------------------------------------------------------------
// 纯逻辑模型
// ---------------------------------------------------------------------

/** 识别出的和弦。symbol 如 "Cmaj7"、"Am7"、"G7/B"；单音时 qualityLabel="单音"。 */
data class LyricsChordInfo(
    val rootPc: Int,
    val rootName: String,
    val suffix: String,
    val qualityLabel: String,
    val bassPc: Int?,
    val bassName: String?,
    val symbol: String,
    /** 模板音级（0..11，含根音），构成音显示用。 */
    val pitchClasses: List<Int>,
    /** 0..1，模板匹配得分，<0.55 视为不确定。 */
    val confidence: Double,
    val isSingleNote: Boolean = false,
)

/** 一拍（或聚合步长）一段；chord=null 表示本拍无足够音高信息。 */
data class LyricsChordSegment(
    val id: Int,
    val start: Double,
    val end: Double,
    /** 1 起小节号 / 拍号。 */
    val bar: Int,
    val beat: Int,
    val chord: LyricsChordInfo?,
)

/** 歌词音节/词片段；text 为显示文本（已含与前片段的连接空格）。 */
data class LyricsSyllable(val time: Double, val text: String)

/** 拼好的显示行：start 起唱，end 为下一行开始（末行为估算收尾）。 */
data class LyricsDisplayLine(
    val id: Int,
    val start: Double,
    val end: Double,
    val text: String,
    val syllables: List<LyricsSyllable>,
)

/**
 * 预计算结果：歌词行、逐拍和弦段、合并后的和弦进行、逐小节和弦。
 * position 查询均为二分，不要在每帧 position 更新时重算 analyze。
 */
class LyricsChordsAnalysis(
    val lines: List<LyricsDisplayLine>,
    val beatSegments: List<LyricsChordSegment>,
    /** 相邻同根音+同后缀合并（转位差异不拆段），和弦进行条用。 */
    val mergedSegments: List<LyricsChordSegment>,
    /** 下标 = 小节号-1；无信息为 null。 */
    val barChords: List<LyricsChordInfo?>,
    val beatsPerBar: Int,
) {
    /** 当前歌词行下标；未到首行返回 -1。 */
    fun lineIndex(at: Double): Int =
        lastIndexAtOrBefore(lines.size, at) { lines[it].start }

    /** 当前拍段下标；无段返回 -1，越过末段返回末段。 */
    fun segmentIndex(at: Double): Int =
        if (beatSegments.isEmpty()) {
            -1
        } else {
            max(0, lastIndexAtOrBefore(beatSegments.size, at) {
                beatSegments[it].start
            })
        }

    fun mergedIndex(at: Double): Int =
        if (mergedSegments.isEmpty()) {
            -1
        } else {
            max(0, lastIndexAtOrBefore(mergedSegments.size, at) {
                mergedSegments[it].start
            })
        }

    fun chordAt(at: Double): LyricsChordInfo? {
        val i = segmentIndex(at)
        return if (i >= 0) beatSegments[i].chord else null
    }

    private fun lastIndexAtOrBefore(
        count: Int,
        position: Double,
        startAt: (Int) -> Double,
    ): Int {
        var lo = 0
        var hi = count
        while (lo < hi) {
            val mid = (lo + hi) ushr 1
            if (startAt(mid) <= position) lo = mid + 1 else hi = mid
        }
        return lo - 1
    }

    companion object {
        val EMPTY = LyricsChordsAnalysis(
            lines = emptyList(), beatSegments = emptyList(),
            mergedSegments = emptyList(), barChords = emptyList(),
            beatsPerBar = 4,
        )

        /**
         * 全曲分析（O(音符 + 拍数×模板数)）。
         * [pitchShift] 为播放移调半音数：识别结果跟随实际听到的音高，
         * 鼓通道已排除不受影响；根音拼写仍按原调号升/降近似。
         */
        fun analyze(
            parsed: CoreParsed?,
            excludedChannels: Set<Int> = setOf(9),
            pitchShift: Int = 0,
        ): LyricsChordsAnalysis {
            if (parsed == null) return EMPTY
            val beatsPerBar = parsed.beatsPerBar.coerceIn(1, 32)
            val lines = groupLyrics(parsed.lyrics, parsed.duration)
            val boundaries = beatBoundaries(parsed)
            val notes = parsed.notes
                .filter {
                    it.channel !in excludedChannels &&
                        it.end > it.start &&
                        it.start.isFinite() && it.end.isFinite()
                }
                .sortedBy { it.start }
            if (boundaries.isEmpty() || notes.isEmpty()) {
                return LyricsChordsAnalysis(
                    lines = lines, beatSegments = emptyList(),
                    mergedSegments = emptyList(), barChords = emptyList(),
                    beatsPerBar = beatsPerBar,
                )
            }
            // 超长曲封顶段数：按多拍聚合（小节/拍号仍按真实拍序换算）
            val maxSegments = 20_000
            val step = max(1, (boundaries.size + maxSegments - 1) / maxSegments)

            val segments = ArrayList<LyricsChordSegment>()
            val barWeights = ArrayList<DoubleArray>()
            val barBass = ArrayList<Int?>()
            val active = ArrayList<CoreNote>()
            var pointer = 0
            var i = 0
            while (i < boundaries.size) {
                val t0 = boundaries[i]
                if (parsed.duration > 0 && t0 > parsed.duration + 0.001 &&
                    segments.isNotEmpty()
                ) {
                    break
                }
                val nextIdx = min(i + step, boundaries.size)
                val t1 = if (nextIdx < boundaries.size) {
                    boundaries[nextIdx]
                } else {
                    max(parsed.duration, t0 + beatLength(boundaries, i))
                }
                if (t1 <= t0) {
                    i += step
                    continue
                }
                while (pointer < notes.size && notes[pointer].start < t1) {
                    active.add(notes[pointer])
                    pointer++
                }
                active.removeAll { it.end <= t0 }
                val weights = DoubleArray(12)
                var bassPc: Int? = null
                var bassScore = 0.0
                val span = t1 - t0
                for (note in active) {
                    val overlap = min(note.end, t1) - max(note.start, t0)
                    if (overlap <= 0) continue
                    val velFactor =
                        0.5 + note.velocity.coerceIn(0, 127) / 127.0
                    var w = overlap * velFactor
                    // 起音加成：本拍新起的音比上一和弦延留音更能代表本拍和声
                    if (note.start >= t0) w += span * 0.10 * velFactor
                    val pc = pitchClass(note.pitch + pitchShift)
                    weights[pc] += w
                    // 低音候选：越低、持续越久越像贝斯根音
                    val score = overlap *
                        (1.0 + max(0, 60 - note.pitch) / 24.0)
                    if (score > bassScore) {
                        bassScore = score
                        bassPc = pc
                    }
                }
                val bar = i / beatsPerBar + 1
                val beat = i % beatsPerBar + 1
                while (barWeights.size < bar) {
                    barWeights.add(DoubleArray(12))
                    barBass.add(null)
                }
                for (pc in 0 until 12) {
                    barWeights[bar - 1][pc] += weights[pc]
                }
                if (barBass[bar - 1] == null) barBass[bar - 1] = bassPc
                segments.add(
                    LyricsChordSegment(
                        id = segments.size, start = t0, end = t1,
                        bar = bar, beat = beat,
                        chord = LyricsChordRecognizer.recognize(
                            weights = weights, bassPc = bassPc,
                            keyFifths = parsed.keyFifths,
                        ),
                    ),
                )
                i += step
            }
            val barChords = barWeights.indices.map { b ->
                LyricsChordRecognizer.recognize(
                    weights = barWeights[b], bassPc = barBass[b],
                    keyFifths = parsed.keyFifths,
                )
            }
            return LyricsChordsAnalysis(
                lines = lines, beatSegments = segments,
                mergedSegments = mergeSegments(segments),
                barChords = barChords, beatsPerBar = beatsPerBar,
            )
        }

        private fun pitchClass(pitch: Int): Int = ((pitch % 12) + 12) % 12

        /**
         * 拍点秒表：优先 [CoreParsed.beatTimes]（已含速度图换算）；
         * 为空（SMPTE/拍数超限）时按首个速度段 BPM 合成等距拍格。
         */
        /**
         * 拍边界（拍号拍）：beatTimes 是四分网格，按分母
         * beatUnit 重采样——6/8 每四分间隔插一中点成八分
         * 拍，2/2 每两格取一拍；总量封顶 40 万防膨胀。
         */
        private fun beatBoundaries(parsed: CoreParsed): List<Double> {
            val beatUnit = parsed.beatUnit
                .takeIf { it in setOf(1, 2, 4, 8, 16, 32, 64) } ?: 4
            val beats = parsed.beatTimes
                .filter { it.isFinite() && it >= 0.0 }
            if (beats.isNotEmpty()) {
                if (beatUnit == 4) return beats
                val subdiv = beatUnit / 4
                if (subdiv > 1) {
                    if (beats.size.toLong() * subdiv > 400_000L) {
                        return beats
                    }
                    val result = ArrayList<Double>(
                        beats.size * subdiv,
                    )
                    for (i in beats.indices) {
                        val start = beats[i]
                        val end = beats.getOrNull(i + 1)
                        result.add(start)
                        if (end != null) {
                            for (k in 1 until subdiv) {
                                result.add(
                                    start + (end - start) * k / subdiv,
                                )
                            }
                        }
                    }
                    return result
                }
                val stride = 4 / beatUnit
                return beats.filterIndexed { i, _ -> i % stride == 0 }
            }
            val duration = parsed.duration
            if (!duration.isFinite() || duration <= 0.0) return emptyList()
            val bpm = parsed.tempoSegments.firstOrNull()?.bpm
                ?.takeIf { it.isFinite() && it > 0.0 } ?: 120.0
            val beatLen = (60.0 / bpm * 4.0 / beatUnit)
                .coerceIn(0.05, 4.0)
            val result = ArrayList<Double>()
            var t = 0.0
            while (t <= duration && result.size < 400_000) {
                result.add(t)
                t += beatLen
            }
            return result
        }

        private fun beatLength(boundaries: List<Double>, at: Int): Double {
            if (at + 1 < boundaries.size) {
                return max(0.05, boundaries[at + 1] - boundaries[at])
            }
            if (at > 0) return max(0.05, boundaries[at] - boundaries[at - 1])
            return 0.5
        }

        private fun mergeSegments(
            segments: List<LyricsChordSegment>,
        ): List<LyricsChordSegment> {
            val merged = ArrayList<LyricsChordSegment>()
            for (seg in segments) {
                val last = merged.lastOrNull()
                val sameChord = last != null &&
                    ((last.chord == null && seg.chord == null) ||
                        (last.chord != null && seg.chord != null &&
                            last.chord.rootPc == seg.chord.rootPc &&
                            last.chord.suffix == seg.chord.suffix))
                if (last != null && sameChord) {
                    val kept = if (last.chord != null && seg.chord != null &&
                        seg.chord.confidence > last.chord.confidence
                    ) {
                        seg.chord
                    } else {
                        last.chord
                    }
                    merged[merged.lastIndex] =
                        last.copy(end = seg.end, chord = kept)
                } else {
                    merged.add(seg.copy(id = merged.size))
                }
            }
            return merged
        }

        private data class Piece(
            val time: Double,
            val text: String,
            val breakAfter: Boolean,
        )

        /**
         * 歌词事件拼行：整行事件独立成行；单词/音节按间隙、长度、
         * 时长、句末标点断行；Karaoke 约定的行首/行尾 / 与 \
         * 视为断行标记，@ 开头的元数据行丢弃。
         */
        private fun groupLyrics(
            lyrics: List<CoreLyricLine>,
            duration: Double,
        ): List<LyricsDisplayLine> {
            val pieces = ArrayList<Piece>()
            for (event in lyrics.sortedBy { it.time }) {
                if (!event.time.isFinite()) continue
                var text = event.text.trim()
                if (text.isEmpty() || text.startsWith("@")) continue
                var breakAfter = false
                if (text.startsWith("/") || text.startsWith("\\")) {
                    text = text.drop(1).trim()
                }
                if (text.endsWith("/") || text.endsWith("\\")) {
                    breakAfter = true
                    text = text.dropLast(1).trim()
                }
                val parts = text.split('\n', '\r')
                    .map { it.trim() }
                    .filter { it.isNotEmpty() }
                for ((idx, part) in parts.withIndex()) {
                    pieces.add(
                        Piece(
                            time = event.time, text = part,
                            breakAfter = breakAfter && idx == parts.lastIndex,
                        ),
                    )
                }
            }
            // 去重：同一时刻同文本（0x01+0x05 双收集时常见）
            val deduped = ArrayList<Piece>()
            for (piece in pieces) {
                val prev = deduped.lastOrNull()
                if (prev != null && prev.text == piece.text &&
                    piece.time - prev.time <= 0.01
                ) {
                    continue
                }
                deduped.add(piece)
            }
            if (deduped.isEmpty()) return emptyList()

            val rawLines = ArrayList<List<Piece>>()
            var current = ArrayList<Piece>()
            fun flush() {
                if (current.isNotEmpty()) {
                    rawLines.add(current)
                    current = ArrayList()
                }
            }
            for ((idx, piece) in deduped.withIndex()) {
                val standalone = piece.text.length >= 16 ||
                    (piece.text.length >= 10 && piece.text.contains(' '))
                if (current.isNotEmpty() && idx > 0 &&
                    (piece.time - deduped[idx - 1].time > 1.4 || standalone)
                ) {
                    flush()
                }
                current.add(piece)
                val lineTextLen = current.sumOf { it.text.length }
                val lineSpan = piece.time - (current.firstOrNull()?.time
                    ?: piece.time)
                val sentenceEnd = piece.text.lastOrNull()
                    ?.let { it in "。！？.!?…" } ?: false
                if (piece.breakAfter || standalone || lineTextLen >= 30 ||
                    lineSpan >= 7 || sentenceEnd
                ) {
                    flush()
                }
            }
            flush()

            return rawLines.mapIndexed { idx, linePieces ->
                val syllables = ArrayList<LyricsSyllable>()
                val builder = StringBuilder()
                for ((pIdx, piece) in linePieces.withIndex()) {
                    var display = piece.text
                    if (pIdx > 0) {
                        val prevText = linePieces[pIdx - 1].text
                        if (prevText.endsWith("-")) {
                            // 英文音节连字符：去掉连字符直接拼
                            if (builder.endsWith("-")) {
                                builder.deleteCharAt(builder.lastIndex)
                            }
                            val lastSyl = syllables.lastOrNull()
                            if (lastSyl != null &&
                                lastSyl.text.endsWith("-")
                            ) {
                                syllables[syllables.lastIndex] =
                                    lastSyl.copy(
                                        text = lastSyl.text.dropLast(1),
                                    )
                            }
                        } else if (needsSpace(prevText, piece.text)) {
                            display = " $display"
                        }
                    }
                    syllables.add(LyricsSyllable(piece.time, display))
                    builder.append(display)
                }
                val start = linePieces.firstOrNull()?.time ?: 0.0
                val end = if (idx + 1 < rawLines.size) {
                    rawLines[idx + 1].firstOrNull()?.time ?: start + 0.1
                } else {
                    val guess = (linePieces.lastOrNull()?.time ?: start) + 3
                    if (duration > start) {
                        min(
                            max(guess, start + 0.5),
                            max(duration, start + 0.5),
                        )
                    } else {
                        guess
                    }
                }
                LyricsDisplayLine(
                    id = idx, start = start, end = max(end, start + 0.1),
                    text = builder.toString(), syllables = syllables,
                )
            }
        }

        /** 两片段间是否补空格：仅 ASCII 字母/数字相邻时补（CJK 直接拼）。 */
        private fun needsSpace(prev: String, next: String): Boolean {
            val a = prev.lastOrNull() ?: return false
            val b = next.firstOrNull() ?: return false
            fun asciiAlnum(c: Char) =
                c.code < 128 && (c.isLetter() || c.isDigit())
            return asciiAlnum(a) && asciiAlnum(b)
        }
    }
}

/** 和弦模板匹配器（双端同一套模板与打分）。 */
object LyricsChordRecognizer {
    private data class Template(
        val suffix: String,
        val label: String,
        val intervals: List<Int>,
        val prior: Double,
    )

    private val templates = listOf(
        Template("", "大三和弦", listOf(0, 4, 7), 0.0),
        Template("m", "小三和弦", listOf(0, 3, 7), 0.0),
        Template("7", "属七和弦", listOf(0, 4, 7, 10), 0.0),
        Template("maj7", "大七和弦", listOf(0, 4, 7, 11), 0.005),
        Template("m7", "小七和弦", listOf(0, 3, 7, 10), 0.0),
        Template("mMaj7", "小大七和弦", listOf(0, 3, 7, 11), 0.01),
        Template("6", "大六和弦", listOf(0, 4, 7, 9), 0.01),
        Template("m6", "小六和弦", listOf(0, 3, 7, 9), 0.01),
        Template("dim", "减三和弦", listOf(0, 3, 6), 0.0),
        Template("dim7", "减七和弦", listOf(0, 3, 6, 9), 0.005),
        Template("m7b5", "半减七和弦", listOf(0, 3, 6, 10), 0.005),
        Template("aug", "增三和弦", listOf(0, 4, 8), 0.005),
        Template("sus4", "挂留四和弦", listOf(0, 5, 7), 0.01),
        Template("sus2", "挂留二和弦", listOf(0, 2, 7), 0.01),
        Template("add9", "加九和弦", listOf(0, 4, 7, 2), 0.015),
        Template("9", "属九和弦", listOf(0, 4, 7, 10, 2), 0.01),
        Template("m9", "小九和弦", listOf(0, 3, 7, 10, 2), 0.01),
        Template("maj9", "大九和弦", listOf(0, 4, 7, 11, 2), 0.015),
        Template("5", "五和弦", listOf(0, 7), 0.02),
    )

    private val sharpNames = listOf(
        "C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B",
    )
    private val flatNames = listOf(
        "C", "Db", "D", "Eb", "E", "F", "Gb", "G", "Ab", "A", "Bb", "B",
    )

    /** 音级名：降号调（fifths<0）用降号拼写，其余升号。 */
    fun pitchClassName(pc: Int, keyFifths: Int): String {
        val normalized = ((pc % 12) + 12) % 12
        return if (keyFifths < 0) flatNames[normalized]
        else sharpNames[normalized]
    }

    /**
     * [weights] 为 12 音级权重，[bassPc] 为低音音级（可空）。
     * 无足够信息（全空/覆盖率太低）返回 null；只有一个音级返回单音。
     */
    fun recognize(
        weights: DoubleArray,
        bassPc: Int?,
        keyFifths: Int,
    ): LyricsChordInfo? {
        if (weights.size != 12 ||
            weights.any { !it.isFinite() || it < 0.0 }
        ) {
            return null
        }
        val bass = bassPc?.takeIf { it in 0..11 }
        val total = weights.sum()
        if (total <= 1e-9) return null
        val presentThreshold = total * 0.04
        val present = (0 until 12).filter { weights[it] > presentThreshold }
        if (present.size == 1) {
            val pc = present[0]
            val name = pitchClassName(pc, keyFifths)
            return LyricsChordInfo(
                rootPc = pc, rootName = name, suffix = "",
                qualityLabel = "单音", bassPc = bass,
                bassName = bass?.let { pitchClassName(it, keyFifths) },
                symbol = name, pitchClasses = listOf(pc),
                confidence = 0.4, isSingleNote = true,
            )
        }
        var bestScore = Double.NEGATIVE_INFINITY
        var bestRoot = -1
        var bestTemplate: Template? = null
        var bestRatio = 0.0
        for (root in 0 until 12) {
            for (template in templates) {
                val pcs = template.intervals.map { (root + it) % 12 }
                val ratio = pcs.sumOf { weights[it] } / total
                val presentInTemplate = pcs.count {
                    weights[it] > presentThreshold
                }
                if (presentInTemplate < 2) continue
                val hasRoot = weights[root] > presentThreshold
                val thirdInterval = template.intervals
                    .firstOrNull { it == 3 || it == 4 }
                val hasThird = thirdInterval?.let {
                    weights[(root + it) % 12] > presentThreshold
                }
                if (!hasRoot && hasThird == false) continue
                var score = ratio * 0.72 +
                    presentInTemplate.toDouble() / pcs.size * 0.28
                if (!hasRoot) score -= 0.12
                if (hasThird == false) score -= 0.08
                val fifth = template.intervals
                    .firstOrNull { it == 6 || it == 7 || it == 8 }
                if (fifth != null &&
                    weights[(root + fifth) % 12] <= presentThreshold
                ) {
                    score -= 0.03
                }
                score -= max(0, pcs.size - 3) * 0.015
                score -= template.prior
                score += weights[root] / total * 0.05
                if (bass != null) {
                    when {
                        bass == root -> score += 0.05
                        bass in pcs -> score += 0.015
                        else -> score -= 0.04
                    }
                }
                if (score > bestScore) {
                    bestScore = score
                    bestRoot = root
                    bestTemplate = template
                    bestRatio = ratio
                }
            }
        }
        val template = bestTemplate ?: return null
        if (bestRatio < 0.42) return null
        val rootName = pitchClassName(bestRoot, keyFifths)
        val bassName = bass?.let { pitchClassName(it, keyFifths) }
        val slash = bass != null && bass != bestRoot &&
            weights[bass] > total * 0.08
        return LyricsChordInfo(
            rootPc = bestRoot, rootName = rootName,
            suffix = template.suffix, qualityLabel = template.label,
            bassPc = bass, bassName = bassName,
            symbol = rootName + template.suffix +
                if (slash) "/${bassName.orEmpty()}" else "",
            pitchClasses = template.intervals.map { (bestRoot + it) % 12 },
            confidence = bestScore.coerceIn(0.0, 0.98),
        )
    }
}

// ---------------------------------------------------------------------
// UI：歌词与和弦窗（安卓多窗口，不抄 iOS 单页）
// ---------------------------------------------------------------------

/**
 * 窗口入口（自接线 CorePlayer 单例，同走带窗口径）：
 * 当前曲 parsed + positionFlow + seekTo，移调跟随实际听感。
 * [onGoLibrary] 非空且未打开曲目时空状态给真动作按钮。
 */
@Composable
fun LyricsChordsPanel(onGoLibrary: (() -> Unit)? = null) {
    val playerState by CorePlayer.state.collectAsState()
    val position by CorePlayer.positionFlow.collectAsState()
    LyricsChordsPanel(
        parsed = playerState.parsed,
        position = position,
        isPlaying = playerState.isPlaying,
        transpose = playerState.transpose,
        onSeek = { CorePlayer.seekTo(it) },
        onGoLibrary = onGoLibrary,
    )
}

/**
 * 可注入数据的面板本体：分析在后台线程按 parsed 身份+移调缓存，
 * position 变化只做二分查找。窄窗纵向堆叠整窗可滚，宽窗左右
 * 双栏（左当前和弦+进行、右歌词），长歌词换行不截断。
 */
@Composable
fun LyricsChordsPanel(
    parsed: CoreParsed?,
    position: Double,
    isPlaying: Boolean,
    transpose: Int = 0,
    onSeek: (Double) -> Unit,
    onGoLibrary: (() -> Unit)? = null,
) {
    if (parsed == null) {
        Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
            Column(horizontalAlignment = Alignment.CenterHorizontally) {
                MochiEmptyState(
                    title = "未打开曲目",
                    message = "先在曲库打开一首 MIDI，这里同步" +
                        "显示歌词与逐拍和弦",
                    modifier = Modifier.semantics {
                        liveRegion = LiveRegionMode.Polite
                        contentDescription = "未打开曲目。先在曲库" +
                            "打开一首 MIDI，这里同步显示歌词与逐拍和弦"
                    },
                )
                if (onGoLibrary != null) {
                    Spacer(Modifier.height(16.dp))
                    MochiButton(
                        onClick = { onGoLibrary.invoke() },
                        modifier = Modifier.semantics(
                            mergeDescendants = true,
                        ) {
                            contentDescription = "去曲库"
                        },
                        style = MochiButtonStyle.Glass,
                        minHeight = 44.dp,
                        contentPadding = PaddingValues(
                            horizontal = 16.dp, vertical = 0.dp,
                        ),
                    ) {
                        Text(
                            "去曲库", color = Win.TextMain,
                            fontSize = 13.sp,
                            fontWeight = FontWeight.SemiBold,
                            maxLines = 1,
                        )
                    }
                }
            }
        }
        return
    }
    val analysis by produceState<LyricsChordsAnalysis?>(
        initialValue = null, parsed, transpose,
    ) {
        value = null
        value = withContext(Dispatchers.Default) {
            LyricsChordsAnalysis.analyze(parsed, pitchShift = transpose)
        }
    }
    val ready = analysis
    if (ready == null) {
        Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
            Text(
                "正在分析歌词与和弦…",
                color = Win.TextDim, fontSize = 14.sp,
            )
        }
        return
    }
    var follow by remember(parsed) { mutableStateOf(true) }
    val safePosition = if (position.isFinite()) max(0.0, position) else 0.0
    val currentLine = ready.lineIndex(safePosition)
    val currentSegment = ready.segmentIndex(safePosition)
    val currentMerged = ready.mergedIndex(safePosition)

    BoxWithConstraints(Modifier.fillMaxSize()) {
        // 先捕获约束值：进入 Row/Column 后隐式接收者被
        // RowScope/ColumnScope 遮蔽，maxWidth/maxHeight
        // 无法再以隐式接收者解析（编译错误根源）。
        val panelMaxWidth = maxWidth
        val panelMaxHeight = maxHeight
        val wide = panelMaxWidth >= 720.dp
        val lyricsHeight = (panelMaxHeight.value * 0.42f)
            .coerceIn(200f, 440f).dp
        if (wide) {
            Row(
                Modifier.fillMaxSize().padding(16.dp),
                horizontalArrangement = Arrangement.spacedBy(14.dp),
            ) {
                Column(
                    Modifier.weight(1f).fillMaxHeight()
                        .verticalScroll(rememberScrollState()),
                    verticalArrangement = Arrangement.spacedBy(14.dp),
                ) {
                    CurrentChordCard(
                        ready, currentSegment, currentMerged,
                        parsed.keyFifths, narrow = false,
                    )
                    ProgressionCard(
                        ready, currentMerged, follow, onSeek,
                    )
                }
                LyricsCard(
                    ready, currentLine, safePosition, isPlaying,
                    follow = follow,
                    onToggleFollow = { follow = !follow },
                    onSeek = onSeek,
                    modifier = Modifier.weight(1.15f).fillMaxHeight(),
                    // 卡内 Column 非 RowScope，weight 父数据无效：
                    // 按窗高扣外边距/卡头给列表定高；横屏矮窗
                    // 下限降到 96，避免列表+卡头超出窗高被截
                    listModifier = Modifier.fillMaxWidth()
                        .height(
                            (panelMaxHeight.value - 150f)
                                .coerceIn(96f, 440f).dp,
                        ),
                )
            }
        } else {
            Column(
                Modifier.fillMaxSize()
                    .verticalScroll(rememberScrollState())
                    .padding(14.dp),
                verticalArrangement = Arrangement.spacedBy(14.dp),
            ) {
                CurrentChordCard(
                    ready, currentSegment, currentMerged,
                    parsed.keyFifths, narrow = panelMaxWidth < 420.dp,
                )
                ProgressionCard(ready, currentMerged, follow, onSeek)
                LyricsCard(
                    ready, currentLine, safePosition, isPlaying,
                    follow = follow,
                    onToggleFollow = { follow = !follow },
                    onSeek = onSeek,
                    modifier = Modifier.fillMaxWidth(),
                    listModifier = Modifier.fillMaxWidth()
                        .height(lyricsHeight),
                )
            }
        }
    }
}

@Composable
private fun CurrentChordCard(
    analysis: LyricsChordsAnalysis,
    currentSegment: Int,
    currentMerged: Int,
    keyFifths: Int,
    narrow: Boolean,
) {
    val segment = analysis.beatSegments.getOrNull(currentSegment)
    val chord = segment?.chord
    val previous = if (chord == null && currentSegment > 0) {
        (currentSegment - 1 downTo 0)
            .firstNotNullOfOrNull { analysis.beatSegments[it].chord }
    } else {
        null
    }
    val next = analysis.mergedSegments
        .drop(max(0, currentMerged + 1))
        .firstOrNull {
            it.chord != null && it.chord.symbol != chord?.symbol
        }?.chord
    val barChord = segment?.let {
        analysis.barChords.getOrNull(it.bar - 1)
    }
    Ui2Card(Modifier.fillMaxWidth()) {
        Ui2SectionHeader(
            number = "01", title = "当前和弦",
            summary = segment?.let { "第 ${it.bar} 小节 · ${it.beat} 拍" },
        )
        Spacer(Modifier.height(10.dp))
        Row(verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f)) {
                Text(
                    chord?.symbol ?: "—",
                    color = Win.TextMain,
                    fontSize = if (narrow) 38.sp else 48.sp,
                    fontWeight = FontWeight.ExtraBold,
                    maxLines = 1, overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.semantics {
                        contentDescription =
                            "当前和弦 ${chord?.symbol ?: "无"}"
                    },
                )
                Spacer(Modifier.height(4.dp))
                Text(
                    chordDetail(chord, previous, keyFifths),
                    color = Win.TextDim, fontSize = 13.sp,
                    maxLines = 2, overflow = TextOverflow.Ellipsis,
                )
                if (barChord != null || next != null) {
                    Spacer(Modifier.height(8.dp))
                    FlowRow(
                        horizontalArrangement =
                            Arrangement.spacedBy(6.dp),
                        verticalArrangement =
                            Arrangement.spacedBy(6.dp),
                    ) {
                        if (barChord != null) {
                            InfoChip("本小节 ${barChord.symbol}", false)
                        }
                        if (next != null) {
                            InfoChip("下一 ${next.symbol}", true)
                        }
                    }
                }
            }
            Spacer(Modifier.width(12.dp))
            Column(horizontalAlignment = Alignment.End) {
                Text(
                    segment?.let { "${it.bar}.${it.beat}" } ?: "-.-",
                    color = Win.TextMain, fontSize = 20.sp,
                    fontWeight = FontWeight.Bold,
                    fontFamily = FontFamily.Monospace,
                )
                Text(
                    "小节.拍", color = Win.TextDisabled, fontSize = 10.sp,
                )
                Spacer(Modifier.height(6.dp))
                // 拍点多时缩小并每 8 个换行，不反挤左列
                val dotCount = max(1, analysis.beatsPerBar)
                val dotSize = if (dotCount > 8) 5.dp else 6.dp
                for (rowStart in 1..dotCount step 8) {
                Row(horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                    for (beat in rowStart..
                        min(dotCount, rowStart + 7)) {
                        val isCurrent = beat == segment?.beat
                        Box(
                            Modifier.size(
                                if (isCurrent) dotSize + 2.dp
                                else dotSize,
                            )
                                .clip(CircleShape)
                                .background(
                                    if (isCurrent) {
                                        Win.Green
                                    } else {
                                        Win.TextDisabled
                                            .copy(alpha = 0.45f)
                                    },
                                ),
                        )
                    }
                }
                }
                Spacer(Modifier.height(6.dp))
                Text(
                    chord?.let {
                        "置信度 ${(it.confidence * 100).roundToInt()}%"
                    } ?: "置信度 —",
                    color = Win.TextDim, fontSize = 12.sp,
                    fontFamily = FontFamily.Monospace,
                )
            }
        }
    }
}

private fun chordDetail(
    chord: LyricsChordInfo?,
    previous: LyricsChordInfo?,
    keyFifths: Int,
): String {
    if (chord != null) {
        var text = chord.qualityLabel + " · " + chord.pitchClasses
            .joinToString(" ") {
                LyricsChordRecognizer.pitchClassName(it, keyFifths)
            }
        if (chord.confidence < 0.55) text += " · 不确定"
        return text
    }
    if (previous != null) {
        return "本拍无新和声 · 上一和弦 ${previous.symbol}"
    }
    return "本拍无足够音高信息"
}

/** 信息胶囊：MochiBadge 换芯，高亮/柔和两档色不变。 */
@Composable
private fun InfoChip(text: String, highlighted: Boolean) {
    MochiBadge(
        text = text,
        color = if (highlighted) Win.Accent else Ui2.CardFillSoft,
        contentColor = if (highlighted) {
            Win.OnAccent
        } else {
            Win.TextDim
        },
    )
}

@Composable
private fun ProgressionCard(
    analysis: LyricsChordsAnalysis,
    currentMerged: Int,
    follow: Boolean,
    onSeek: (Double) -> Unit,
) {
    val segments = remember(analysis) {
        analysis.mergedSegments.filter { it.chord != null }
    }
    Ui2Card(Modifier.fillMaxWidth()) {
        Ui2SectionHeader(
            number = "02", title = "和弦进行",
            summary = if (segments.isEmpty()) {
                null
            } else {
                "共 ${segments.size} 段 · 点按跳转"
            },
        )
        Spacer(Modifier.height(10.dp))
        if (segments.isEmpty()) {
            MochiEmptyState(
                title = "无可识别和弦",
                message = "纯打击乐或音符过少",
                modifier = Modifier.semantics {
                    liveRegion = LiveRegionMode.Polite
                    contentDescription =
                        "无可识别和弦。纯打击乐或音符过少"
                },
            )
            return@Ui2Card
        }
        val currentId = analysis.mergedSegments
            .getOrNull(currentMerged)?.id ?: -1
        val currentListIndex = segments.indexOfFirst { it.id == currentId }
        val listState = rememberLazyListState()
        LaunchedEffect(currentListIndex, follow) {
            if (follow && currentListIndex >= 0) {
                listState.animateScrollToItem(currentListIndex)
            }
        }
        LazyRow(
            state = listState,
            horizontalArrangement = Arrangement.spacedBy(6.dp),
            modifier = Modifier.fillMaxWidth(),
        ) {
            itemsIndexed(segments, key = { _, seg -> seg.id }) { _, seg ->
                val isCurrent = seg.id == currentId
                // 和弦块：MochiSurface 按压高光+焦点环，
                // 当前反色、点按 seek 与语义不变；描边走
                // 内层叠层不被 Surface 底色盖住
                MochiSurface(
                    modifier = Modifier.heightIn(min = 48.dp)
                        .semantics(mergeDescendants = true) {
                            contentDescription = "和弦 ${seg.chord?.symbol}" +
                                "，第 ${seg.bar} 小节 ${seg.beat} 拍，点按跳转"
                            stateDescription =
                                if (isCurrent) "当前" else "未选中"
                        },
                    shape = Ui2.InnerRadius,
                    color = if (isCurrent) {
                        Win.Accent
                    } else {
                        Ui2.CardFillSoft
                    },
                    contentColor = if (isCurrent) {
                        Win.OnAccent
                    } else {
                        Win.TextMain
                    },
                    onClick = { onSeek(seg.start) },
                ) {
                Column(
                    Modifier.padding(
                        horizontal = 12.dp, vertical = 8.dp,
                    ),
                    horizontalAlignment = Alignment.CenterHorizontally,
                ) {
                    Text(
                        seg.chord?.symbol ?: "—",
                        color = if (isCurrent) {
                            Win.OnAccent
                        } else {
                            Win.TextMain
                        },
                        fontSize = 17.sp, fontWeight = FontWeight.ExtraBold,
                        maxLines = 1, overflow = TextOverflow.Ellipsis,
                    )
                    Text(
                        "第${seg.bar}小节·${seg.beat}拍",
                        color = if (isCurrent) {
                            Win.OnAccent.copy(alpha = 0.75f)
                        } else {
                            Win.TextDisabled
                        },
                        fontSize = 10.sp,
                        maxLines = 1, overflow = TextOverflow.Ellipsis,
                    )
                }
                if (!isCurrent) {
                    Box(
                        Modifier.matchParentSize().border(
                            0.5.dp, Ui2.Highlight, Ui2.InnerRadius,
                        ),
                    )
                }
                }
            }
        }
    }
}

@Composable
private fun LyricsCard(
    analysis: LyricsChordsAnalysis,
    currentLine: Int,
    position: Double,
    isPlaying: Boolean,
    follow: Boolean,
    onToggleFollow: () -> Unit,
    onSeek: (Double) -> Unit,
    modifier: Modifier = Modifier,
    listModifier: Modifier = Modifier,
) {
    Ui2Card(modifier) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Box(Modifier.weight(1f)) {
                Ui2SectionHeader(
                    number = "03", title = "同步歌词",
                    summary = when {
                        analysis.lines.isEmpty() -> "此曲无歌词事件"
                        currentLine >= 0 ->
                            "共 ${analysis.lines.size} 行 · " +
                                "第 ${currentLine + 1} 行"
                        else -> "共 ${analysis.lines.size} 行 · 前奏"
                    },
                )
            }
            if (analysis.lines.isNotEmpty()) {
                Ui2Chip(
                    text = if (follow) "跟随中" else "跟随",
                    selected = follow,
                ) { onToggleFollow() }
            }
        }
        Spacer(Modifier.height(8.dp))
        if (analysis.lines.isEmpty()) {
            MochiEmptyState(
                title = "此曲无歌词",
                message = "导入带歌词（meta lyric）的 MIDI " +
                    "后这里同步滚动",
                modifier = Modifier.semantics {
                    liveRegion = LiveRegionMode.Polite
                    contentDescription = "此曲无歌词。导入带歌词" +
                        "的 MIDI 后这里同步滚动"
                },
            )
            return@Ui2Card
        }
        val listState = rememberLazyListState()
        LaunchedEffect(currentLine, follow) {
            if (follow && currentLine >= 0) {
                listState.animateScrollToItem(
                    currentLine,
                    scrollOffset = -160,
                )
            }
        }
        LazyColumn(
            state = listState,
            modifier = listModifier,
            verticalArrangement = Arrangement.spacedBy(2.dp),
        ) {
            itemsIndexed(
                analysis.lines, key = { _, line -> line.id },
            ) { _, line ->
                LyricRow(
                    line = line,
                    isCurrent = line.id == currentLine,
                    isPast = line.id < currentLine,
                    position = position,
                    isPlaying = isPlaying,
                    onSeek = onSeek,
                )
            }
        }
    }
}

@Composable
private fun LyricRow(
    line: LyricsDisplayLine,
    isCurrent: Boolean,
    isPast: Boolean,
    position: Double,
    isPlaying: Boolean,
    onSeek: (Double) -> Unit,
) {
    // 歌词行：MochiSurface 整行按压高光+焦点环，
    // 当前行底色、点行 seek 与语义不变
    MochiSurface(
        modifier = Modifier.fillMaxWidth()
            .heightIn(min = 48.dp)
            .semantics(mergeDescendants = true) {
                contentDescription = "歌词 ${line.text}，点按跳转"
                stateDescription = when {
                    isCurrent -> "当前行"
                    isPast -> "已唱"
                    else -> "未唱"
                }
            },
        shape = Ui2.SmallRadius,
        color = if (isCurrent) {
            Win.SelectedSoft
        } else {
            Color.Transparent
        },
        contentColor = Win.TextMain,
        onClick = { onSeek(line.start) },
    ) {
    Row(
        Modifier.fillMaxWidth()
            .padding(
                horizontal = 10.dp,
                vertical = if (isCurrent) 10.dp else 7.dp,
            ),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Box(
            Modifier.size(6.dp).clip(CircleShape)
                .background(
                    if (isCurrent) {
                        Win.Green
                    } else {
                        Win.TextDisabled.copy(
                            alpha = if (isPast) 0.5f else 0.25f,
                        )
                    },
                ),
        )
        Spacer(Modifier.width(10.dp))
        Column(Modifier.weight(1f)) {
            Text(
                lyricAnnotated(line, isCurrent, isPast, position),
                fontSize = if (isCurrent) 18.sp else 15.sp,
                lineHeight = if (isCurrent) 24.sp else 20.sp,
            )
            if (isCurrent && isPlaying) {
                Spacer(Modifier.height(6.dp))
                val fraction = ((position - line.start) /
                    max(0.1, line.end - line.start))
                    .coerceIn(0.0, 1.0).toFloat()
                // 当前行进度：MochiProgressBar 弹簧过渡，
                // 高 3 与原自绘条一致
                MochiProgressBar(
                    progress = fraction,
                    color = Win.Accent,
                    trackColor = Win.TextDisabled
                        .copy(alpha = 0.25f),
                    height = 3.dp,
                )
            }
        }
        Spacer(Modifier.width(8.dp))
        Text(
            formatTime(line.start),
            color = if (isCurrent) Win.TextDim else Win.TextDisabled,
            fontSize = 11.sp, fontFamily = FontFamily.Monospace,
            maxLines = 1,
        )
    }
    }
}

/** 当前行内已唱音节亮、未唱暗；非当前行整行统一灰阶。 */
private fun lyricAnnotated(
    line: LyricsDisplayLine,
    isCurrent: Boolean,
    isPast: Boolean,
    position: Double,
): AnnotatedString {
    if (!isCurrent) {
        return buildAnnotatedString {
            withStyle(
                SpanStyle(
                    color = if (isPast) Win.TextDisabled else Win.TextDim,
                ),
            ) { append(line.text) }
        }
    }
    return buildAnnotatedString {
        for (syllable in line.syllables) {
            val sung = position >= syllable.time
            withStyle(
                SpanStyle(
                    color = if (sung) Win.TextMain else Win.TextDisabled,
                    fontWeight = if (sung) {
                        FontWeight.ExtraBold
                    } else {
                        FontWeight.Bold
                    },
                ),
            ) { append(syllable.text) }
        }
    }
}

// formatTime 用 LibraryNames.kt 的共享实现（同包同签名
// 本地再定义一份会 conflicting overloads）。
