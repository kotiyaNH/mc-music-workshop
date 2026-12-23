package ci.kz.kotiya.midiplayer

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.collectIsDraggedAsState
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
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import java.util.Collections
import java.util.WeakHashMap
import kotlin.math.max
import kotlin.math.min
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

// ============================================================
// 歌词 + 和弦显示（与 iOS LyricsChordsView.swift 同规格移植）
//
// 数据来源（只读现有模型，不改解析器）：
// - ParsedMidi.lyrics：LyricLine(time, text)，meta 0x05 优先、
//   无歌词时回退文本 0x01（解析器已处理）；事件粒度可能是整行、
//   单词或音节，本文件负责分组拼行。
// - ParsedMidi.notes：MidiNote(start, end, pitch, channel, velocity)，
//   按 start 升序；channel 9 为鼓组，识别时排除。
// - ParsedMidi.beatTimes：每四分音符拍的时间点（SMPTE/超长曲为空，
//   此时按 bpmAt 推算）；beatsPerBar 为拍号分子（解析器不区分分母，
//   与 Score.kt 同一约定）；keyFifths 决定根音升/降拼写。
//
// 和弦识别：逐拍扫一遍音符（sweep line，不逐拍全表扫描），
// 按「与本拍重叠时长 × 力度因子 + 起音小额加成」累积 12 音级
// 直方图，再与大三/小三/属七/大七/小七/六/减/增/挂留/九等
// 模板逐根音匹配打分（覆盖率 + 完整度 + 低音根音加成 -
// 缺根/缺三音惩罚）。小节和弦为整小节直方图再识别一次。
// 结果在后台线程（Dispatchers.Default）预计算并按 parsed 实例
// 缓存，组合期不跑分析；position 变化只做二分查找与 O(1) 派生
// 查表（上一/下一和弦、过滤下标均预计算缓存，不每帧全表复制）。
// ============================================================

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
 * 线程安全只读；position 查询均为二分。
 */
class LyricsChordsAnalysis(
    val lines: List<LyricsDisplayLine>,
    val beatSegments: List<LyricsChordSegment>,
    /** 相邻同根音+同后缀合并（转位差异不拆段），和弦进行条用。 */
    val mergedSegments: List<LyricsChordSegment>,
    /**
     * 小节和弦表。正常下标 = 小节号-1；超长曲（小节数 > 上限）
     * 时按桶聚合（[barChordTotalBars] > barChords.size），
     * 取值统一走 [barChordFor]，不要直接下标。
     */
    val barChords: List<LyricsChordInfo?>,
    val beatsPerBar: Int,
    /** 全曲小节总数（聚合判定用；<= barChords.size 时未聚合）。 */
    val barChordTotalBars: Int = barChords.size,
) {
    /** 第 [bar] 小节（1 起）的和弦；超长曲返回所在桶的聚合和弦。 */
    fun barChordFor(bar: Int): LyricsChordInfo? {
        if (barChords.isEmpty() || bar < 1) return null
        val index = if (barChordTotalBars <= barChords.size) {
            bar - 1
        } else {
            ((bar - 1).toLong() * barChords.size / barChordTotalBars)
                .toInt()
        }
        return barChords.getOrNull(index)
    }
    /** 当前歌词行下标；未到首行返回 -1。 */
    fun lineIndexAt(position: Double): Int = lastIndexAtOrBefore(lines.size, position) { lines[it].start }

    /** 当前拍段下标；无段返回 -1，越过末段返回末段。 */
    fun segmentIndexAt(position: Double): Int =
        if (beatSegments.isEmpty()) -1
        else max(0, lastIndexAtOrBefore(beatSegments.size, position) { beatSegments[it].start })

    fun mergedIndexAt(position: Double): Int =
        if (mergedSegments.isEmpty()) -1
        else max(0, lastIndexAtOrBefore(mergedSegments.size, position) { mergedSegments[it].start })

    fun chordAt(position: Double): LyricsChordInfo? {
        val i = segmentIndexAt(position)
        return if (i >= 0) beatSegments[i].chord else null
    }

    private inline fun lastIndexAtOrBefore(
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
        val EMPTY = LyricsChordsAnalysis(emptyList(), emptyList(), emptyList(), emptyList(), 4)

        /**
         * 按 parsed 实例缓存分析结果（弱引用键，曲目释放后自动
         * 失效；上限 4 首，超了整表清）。切模式/重组不重算。
         */
        private val cache: MutableMap<ParsedMidi, LyricsChordsAnalysis> =
            Collections.synchronizedMap(WeakHashMap())

        /** 缓存命中直接返回，未命中 null（组合期只查不算）。 */
        fun cachedOrNull(parsed: ParsedMidi?): LyricsChordsAnalysis? =
            if (parsed == null) EMPTY else cache[parsed]

        /**
         * 全曲分析（O(音符 + 段数×活跃音 + 小节桶×模板数)，段数
         * 与小节桶均封顶 20000）。耗时，须在后台线程调用，
         * 不要在组合期/每帧 position 更新时重算。默认排除鼓组
         * 通道的结果会进缓存。
         */
        fun analyze(
            parsed: ParsedMidi?,
            excludedChannels: Set<Int> = setOf(9),
        ): LyricsChordsAnalysis {
            if (parsed == null) return EMPTY
            if (excludedChannels == setOf(9)) {
                cache[parsed]?.let { return it }
            }
            val result = analyzeUncached(parsed, excludedChannels)
            if (excludedChannels == setOf(9)) {
                synchronized(cache) {
                    if (cache.size >= 4) cache.clear()
                    cache[parsed] = result
                }
            }
            return result
        }

        private fun analyzeUncached(
            parsed: ParsedMidi,
            excludedChannels: Set<Int>,
        ): LyricsChordsAnalysis {
            val beatsPerBar = parsed.beatsPerBar.coerceIn(1, 64)
            val lines = groupLyrics(parsed.lyrics, parsed.duration)
            val boundaries = beatBoundaries(parsed)
            if (boundaries.isEmpty() || parsed.notes.isEmpty()) {
                return LyricsChordsAnalysis(lines, emptyList(), emptyList(), emptyList(), beatsPerBar)
            }
            // 超长曲封顶段数：按多拍聚合（小节/拍号仍按真实拍序换算）
            val maxSegments = 20_000
            val step = max(1, (boundaries.size + maxSegments - 1) / maxSegments)
            val notes = parsed.notes
                .filter {
                    it.channel !in excludedChannels &&
                        it.start.isFinite() && it.end.isFinite() &&
                        it.end > it.start
                }
                .sortedBy { it.start }
            // 小节桶封顶：超长曲按桶聚合小节和弦，内存/识别次数有界
            val totalBars = boundaries.size / beatsPerBar + 1
            val barBucketCount = min(totalBars, 20_000)
            fun barBucket(bar: Int): Int =
                ((bar - 1).toLong() * barBucketCount / totalBars).toInt()

            val segments = ArrayList<LyricsChordSegment>()
            val barWeights = ArrayList<DoubleArray>()
            val barBass = ArrayList<Int?>()
            val active = ArrayList<MidiNote>()
            var pointer = 0
            var segId = 0
            var i = 0
            while (i < boundaries.size) {
                val t0 = boundaries[i]
                if (parsed.duration > 0 && t0 > parsed.duration + 0.001 && segments.isNotEmpty()) break
                val nextIdx = min(i + step, boundaries.size)
                val t1 = if (nextIdx < boundaries.size) {
                    boundaries[nextIdx]
                } else {
                    max(parsed.duration, t0 + beatLengthAt(parsed, boundaries, i))
                }
                if (t1 <= t0) {
                    i += step
                    continue
                }
                while (pointer < notes.size && notes[pointer].start < t1) {
                    active.add(notes[pointer])
                    pointer++
                }
                val weights = DoubleArray(12)
                var bassPc: Int? = null
                var bassScore = 0.0
                val span = t1 - t0
                // 淘汰过期音与累积权重同一次遍历，不再 removeAll 全表扫
                val iterator = active.iterator()
                while (iterator.hasNext()) {
                    val note = iterator.next()
                    if (note.end <= t0) {
                        iterator.remove()
                        continue
                    }
                    val overlap = min(note.end, t1) - max(note.start, t0)
                    if (overlap <= 0) continue
                    val velFactor = 0.5 + note.velocity.coerceIn(0, 127) / 127.0
                    var w = overlap * velFactor
                    // 起音加成：本拍新起的音比上一和弦延留音更能代表本拍和声
                    if (note.start >= t0) w += span * 0.10 * velFactor
                    weights[((note.pitch % 12) + 12) % 12] += w
                    // 低音候选：越低、持续越久越像贝斯根音
                    val lowBonus = 1.0 + max(0, 60 - note.pitch) / 24.0
                    val score = overlap * lowBonus
                    if (score > bassScore) {
                        bassScore = score
                        bassPc = ((note.pitch % 12) + 12) % 12
                    }
                }
                val bar = i / beatsPerBar + 1
                val beat = i % beatsPerBar + 1
                val bucket = barBucket(bar)
                while (barWeights.size <= bucket) {
                    barWeights.add(DoubleArray(12))
                    barBass.add(null)
                }
                for (pc in 0 until 12) barWeights[bucket][pc] += weights[pc]
                if (barBass[bucket] == null) barBass[bucket] = bassPc
                segments.add(
                    LyricsChordSegment(
                        id = segId++,
                        start = t0,
                        end = t1,
                        bar = bar,
                        beat = beat,
                        chord = LyricsChordRecognizer.recognize(weights, bassPc, parsed.keyFifths),
                    )
                )
                i += step
            }
            val barChords = barWeights.indices.map { b ->
                LyricsChordRecognizer.recognize(barWeights[b], barBass[b], parsed.keyFifths)
            }
            return LyricsChordsAnalysis(
                lines = lines,
                beatSegments = segments,
                mergedSegments = mergeSegments(segments),
                barChords = barChords,
                beatsPerBar = beatsPerBar,
                // 未聚合时以实际表长为准（段提前结束不误映射）
                barChordTotalBars = if (barBucketCount < totalBars) {
                    totalBars
                } else {
                    barChords.size
                },
            )
        }

        private fun beatBoundaries(parsed: ParsedMidi): List<Double> {
            val beats = parsed.beatTimes
                .filter { it.isFinite() && it >= 0 }
                .sorted()
                .distinct()
            if (beats.size >= 2) {
                return if (beats.first() > 0.01) listOf(0.0) + beats else beats
            }
            // SMPTE / 拍表超限为空：按速度图推算四分音符拍点
            val result = ArrayList<Double>()
            var t = 0.0
            val limit = if (parsed.duration.isFinite()) {
                max(parsed.duration, 0.0)
            } else {
                0.0
            }
            while (t <= limit && result.size < 400_000) {
                result.add(t)
                val bpm = parsed.bpmAt(t)
                t += if (bpm.isFinite() && bpm > 1.0) 60.0 / bpm else 0.5
            }
            return result
        }

        private fun beatLengthAt(parsed: ParsedMidi, boundaries: List<Double>, i: Int): Double {
            if (i + 1 < boundaries.size) return max(0.05, boundaries[i + 1] - boundaries[i])
            if (i > 0) return max(0.05, boundaries[i] - boundaries[i - 1])
            val bpm = parsed.bpmAt(0.0)
            return if (bpm.isFinite() && bpm > 1.0) 60.0 / bpm else 0.5
        }

        private fun mergeSegments(segments: List<LyricsChordSegment>): List<LyricsChordSegment> {
            val merged = ArrayList<LyricsChordSegment>()
            for (seg in segments) {
                val last = merged.lastOrNull()
                val sameChord = last != null &&
                    ((last.chord == null && seg.chord == null) ||
                        (last.chord != null && seg.chord != null &&
                            last.chord.rootPc == seg.chord.rootPc &&
                            last.chord.suffix == seg.chord.suffix))
                if (last != null && sameChord) {
                    val chord = last.chord?.copy(
                        confidence = max(last.chord.confidence, seg.chord?.confidence ?: 0.0)
                    )
                    merged[merged.lastIndex] = last.copy(end = seg.end, chord = chord)
                } else {
                    merged.add(seg.copy(id = merged.size))
                }
            }
            return merged
        }

        /**
         * 歌词事件拼行：整行事件独立成行；单词/音节按间隙、长度、
         * 时长、句末标点断行；Karaoke 约定的行首/行尾 / 与 \
         * 视为断行标记，@ 开头的元数据行丢弃。
         */
        private fun groupLyrics(lyrics: List<LyricLine>, duration: Double): List<LyricsDisplayLine> {
            data class Piece(val time: Double, val text: String, val breakAfter: Boolean)

            val safeDuration = if (duration.isFinite()) max(0.0, duration) else 0.0
            val pieces = ArrayList<Piece>()
            for (event in lyrics
                .filter { it.time.isFinite() }
                .sortedBy { it.time }
            ) {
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
                // 事件内换行拆成多段，同刻先后成行
                val parts = text.split('\n', '\r').map { it.trim() }.filter { it.isNotEmpty() }
                parts.forEachIndexed { idx, part ->
                    pieces.add(
                        Piece(
                            max(0.0, event.time),
                            part,
                            breakAfter && idx == parts.lastIndex,
                        ),
                    )
                }
            }
            // 去重：与保留下来的上一片段比（同 iOS）。与原始
            // 上一片比会把 0/0.01/0.02s 的重复音节全删光。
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
                val prev = deduped.getOrNull(idx - 1)
                val standalone = piece.text.length >= 16 ||
                    (piece.text.length >= 10 && piece.text.contains(' '))
                if (current.isNotEmpty() && prev != null &&
                    (piece.time - prev.time > 1.4 || standalone)
                ) {
                    flush()
                }
                current.add(piece)
                val lineTextLen = current.sumOf { it.text.length }
                val lineSpan = piece.time - current.first().time
                val sentenceEnd = piece.text.lastOrNull()
                    ?.let { it in setOf('。', '！', '？', '.', '!', '?', '…') } == true
                if (piece.breakAfter || standalone || lineTextLen >= 30 ||
                    lineSpan >= 7.0 || sentenceEnd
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
                        display = when {
                            prevText.endsWith("-") -> {
                                // 英文音节连字符：去掉连字符直接拼
                                if (builder.isNotEmpty() && builder.last() == '-') {
                                    builder.deleteCharAt(builder.lastIndex)
                                    val lastSyl = syllables.last()
                                    syllables[syllables.lastIndex] =
                                        lastSyl.copy(text = lastSyl.text.removeSuffix("-"))
                                }
                                display
                            }
                            needsSpace(prevText, piece.text) -> " $display"
                            else -> display
                        }
                    }
                    syllables.add(LyricsSyllable(piece.time, display))
                    builder.append(display)
                }
                val start = linePieces.first().time
                val nextStart = rawLines.getOrNull(idx + 1)?.first()?.time
                val end = nextStart ?: run {
                    val guess = linePieces.last().time + 3.0
                    if (safeDuration > start) min(max(guess, start + 0.5), max(safeDuration, start + 0.5)) else guess
                }
                LyricsDisplayLine(
                    id = idx,
                    start = start,
                    end = max(end, start + 0.1),
                    text = builder.toString(),
                    syllables = syllables,
                )
            }
        }

        /** 两片段间是否补空格：仅 ASCII 字母/数字相邻时补（CJK 直接拼）。 */
        private fun needsSpace(prev: String, next: String): Boolean {
            val a = prev.lastOrNull() ?: return false
            val b = next.firstOrNull() ?: return false
            return (a.isLetterOrDigit() && a.code < 128) && (b.isLetterOrDigit() && b.code < 128)
        }
    }
}

/** 和弦模板匹配器（双端同一套模板与打分）。 */
object LyricsChordRecognizer {
    private data class Template(
        val suffix: String,
        val label: String,
        val intervals: IntArray,
        val prior: Double,
    )

    private val templates = listOf(
        Template("", "大三和弦", intArrayOf(0, 4, 7), 0.0),
        Template("m", "小三和弦", intArrayOf(0, 3, 7), 0.0),
        Template("7", "属七和弦", intArrayOf(0, 4, 7, 10), 0.0),
        Template("maj7", "大七和弦", intArrayOf(0, 4, 7, 11), 0.005),
        Template("m7", "小七和弦", intArrayOf(0, 3, 7, 10), 0.0),
        Template("mMaj7", "小大七和弦", intArrayOf(0, 3, 7, 11), 0.01),
        Template("6", "大六和弦", intArrayOf(0, 4, 7, 9), 0.01),
        Template("m6", "小六和弦", intArrayOf(0, 3, 7, 9), 0.01),
        Template("dim", "减三和弦", intArrayOf(0, 3, 6), 0.0),
        Template("dim7", "减七和弦", intArrayOf(0, 3, 6, 9), 0.005),
        Template("m7b5", "半减七和弦", intArrayOf(0, 3, 6, 10), 0.005),
        Template("aug", "增三和弦", intArrayOf(0, 4, 8), 0.005),
        Template("sus4", "挂留四和弦", intArrayOf(0, 5, 7), 0.01),
        Template("sus2", "挂留二和弦", intArrayOf(0, 2, 7), 0.01),
        Template("add9", "加九和弦", intArrayOf(0, 4, 7, 2), 0.015),
        Template("9", "属九和弦", intArrayOf(0, 4, 7, 10, 2), 0.01),
        Template("m9", "小九和弦", intArrayOf(0, 3, 7, 10, 2), 0.01),
        Template("maj9", "大九和弦", intArrayOf(0, 4, 7, 11, 2), 0.015),
        Template("5", "五和弦", intArrayOf(0, 7), 0.02),
    )

    private val sharpNames = arrayOf(
        "C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B",
    )
    private val flatNames = arrayOf(
        "C", "Db", "D", "Eb", "E", "F", "Gb", "G", "Ab", "A", "Bb", "B",
    )

    /** 音级名：降号调（fifths<0）用降号拼写，其余升号。 */
    fun pitchClassName(pc: Int, keyFifths: Int): String {
        val normalized = ((pc % 12) + 12) % 12
        return if (keyFifths < 0) flatNames[normalized] else sharpNames[normalized]
    }

    /**
     * [weights] 为 12 音级权重，[bassPc] 为低音音级（可空）。
     * 无足够信息（全空/覆盖率太低）返回 null；只有一个音级返回单音。
     */
    fun recognize(weights: DoubleArray, bassPc: Int?, keyFifths: Int): LyricsChordInfo? {
        if (weights.size != 12 || weights.any { !it.isFinite() || it < 0 }) {
            return null
        }
        val safeBassPc = bassPc?.takeIf { it in 0..11 }
        val total = weights.sum()
        if (total <= 1e-9) return null
        val presentThreshold = total * 0.04
        val present = (0 until 12).filter { weights[it] > presentThreshold }
        if (present.size == 1) {
            val pc = present[0]
            val name = pitchClassName(pc, keyFifths)
            return LyricsChordInfo(
                rootPc = pc, rootName = name, suffix = "", qualityLabel = "单音",
                bassPc = safeBassPc, bassName = safeBassPc?.let { pitchClassName(it, keyFifths) },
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
                val matched = pcs.sumOf { weights[it] }
                val ratio = matched / total
                val presentInTemplate = pcs.count { weights[it] > presentThreshold }
                if (presentInTemplate < 2) continue
                val hasRoot = weights[root] > presentThreshold
                val thirdInterval = template.intervals.firstOrNull { it == 3 || it == 4 }
                val hasThird = thirdInterval?.let { weights[(root + it) % 12] > presentThreshold }
                if (!hasRoot && hasThird == false) continue
                var score = ratio * 0.72 + (presentInTemplate.toDouble() / pcs.size) * 0.28
                if (!hasRoot) score -= 0.12
                if (hasThird == false) score -= 0.08
                val fifthInterval = template.intervals.firstOrNull { it == 6 || it == 7 || it == 8 }
                if (fifthInterval != null &&
                    weights[(root + fifthInterval) % 12] <= presentThreshold
                ) {
                    score -= 0.03
                }
                score -= max(0, pcs.size - 3) * 0.015
                score -= template.prior
                score += (weights[root] / total) * 0.05
                if (safeBassPc != null) {
                    score += when {
                        safeBassPc == root -> 0.05
                        safeBassPc in pcs -> 0.015
                        else -> -0.04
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
        val bassName = safeBassPc?.let { pitchClassName(it, keyFifths) }
        val slash = safeBassPc != null && safeBassPc != bestRoot &&
            weights[safeBassPc] > total * 0.08
        return LyricsChordInfo(
            rootPc = bestRoot,
            rootName = rootName,
            suffix = template.suffix,
            qualityLabel = template.label,
            bassPc = safeBassPc,
            bassName = bassName,
            symbol = rootName + template.suffix + if (slash) "/$bassName" else "",
            pitchClasses = template.intervals.map { (bestRoot + it) % 12 },
            confidence = bestScore.coerceIn(0.0, 0.98),
        )
    }
}

// ============================================================
// UI：编号模块卡（.1 当前和弦 / .2 同步歌词 / .3 和弦进行），
// 玻璃黑白灰，复用 Win / ModuleCard / WinRadius。
// ============================================================

/**
 * 歌词 + 和弦面板。调用方只需传 [parsed] 与播放 [position]（秒）；
 * 分析在后台线程跑并按 parsed 实例缓存，组合期只查缓存，
 * 未就绪时显示分析中占位。传 [onSeek] 后点歌词行/和弦段可跳转。
 * 跟随开关与滚动位置以曲目为 key 隔离，换曲不串上一首状态；
 * 用户手动拖动列表会关跟随，不再被播放拽回。
 */
@Composable
fun LyricsChordsPanel(
    parsed: ParsedMidi?,
    position: Double,
    modifier: Modifier = Modifier,
    moduleNumber: String = "01",
    isPlaying: Boolean = true,
    onSeek: ((Double) -> Unit)? = null,
) {
    // 曲目 key：内容指纹（标题/时长/音符与歌词规模/首尾音），
    // 换曲重置跟随与滚动，同一曲目重组/旋转保持
    val trackKey = remember(parsed) {
        if (parsed == null) {
            "none"
        } else {
            val first = parsed.notes.firstOrNull()
            val last = parsed.notes.lastOrNull()
            listOf(
                parsed.title ?: "",
                parsed.duration.toBits().toString(),
                parsed.notes.size.toString(),
                parsed.lyrics.size.toString(),
                "${first?.start}/${first?.pitch}",
                "${last?.start}/${last?.pitch}",
            ).joinToString("|")
        }
    }
    var analysis by remember(parsed) {
        mutableStateOf(LyricsChordsAnalysis.cachedOrNull(parsed))
    }
    LaunchedEffect(parsed) {
        if (analysis == null) {
            analysis = withContext(Dispatchers.Default) {
                LyricsChordsAnalysis.analyze(parsed)
            }
        }
    }
    var follow by rememberSaveable(trackKey) { mutableStateOf(true) }
    val ready = analysis
    Column(modifier, verticalArrangement = Arrangement.spacedBy(12.dp)) {
        if (ready == null) {
            ModuleCard("$moduleNumber.1", "当前和弦", enterIndex = 0) {
                Text(
                    "正在分析歌词与和弦…",
                    color = Win.TextDim,
                    fontSize = 12.sp,
                )
            }
            return@Column
        }
        val currentLine = ready.lineIndexAt(position)
        val currentSegment = ready.segmentIndexAt(position)
        val currentMerged = ready.mergedIndexAt(position)
        ModuleCard("$moduleNumber.1", "当前和弦", enterIndex = 0) {
            CurrentChordBlock(
                ready, currentSegment, currentMerged,
                parsed?.keyFifths ?: 0,
            )
        }
        ModuleCard("$moduleNumber.2", "同步歌词", enterIndex = 1) {
            key(trackKey) {
                LyricsBlock(
                    analysis = ready,
                    position = position,
                    currentLine = currentLine,
                    follow = follow,
                    isPlaying = isPlaying,
                    onToggleFollow = { follow = !follow },
                    onUserScroll = { follow = false },
                    onSeek = onSeek,
                )
            }
        }
        ModuleCard("$moduleNumber.3", "和弦进行", enterIndex = 2) {
            key(trackKey) {
                ChordProgressionBlock(
                    ready, currentMerged, follow,
                    onUserScroll = { follow = false },
                    onSeek = onSeek,
                )
            }
        }
    }
}

@Composable
private fun CurrentChordBlock(
    analysis: LyricsChordsAnalysis,
    currentSegment: Int,
    currentMerged: Int,
    keyFifths: Int,
) {
    val segment = analysis.beatSegments.getOrNull(currentSegment)
    val chord = segment?.chord
    // 上一/下一和弦预计算查表：position 每帧只 O(1) 取，
    // 不再 drop/filter 全表复制扫描
    val previousBySegment = remember(analysis) {
        val result = ArrayList<LyricsChordInfo?>(analysis.beatSegments.size)
        var last: LyricsChordInfo? = null
        for (seg in analysis.beatSegments) {
            result.add(last)
            if (seg.chord != null) last = seg.chord
        }
        result
    }
    // 每段存「其后第一个和弦 + 再下一个不同符号和弦」，
    // 当前拍和弦与下一和弦同符号时取第二个，与原全表扫描等价
    val nextByMerged = remember(analysis) {
        val first = arrayOfNulls<LyricsChordInfo>(analysis.mergedSegments.size)
        val second = arrayOfNulls<LyricsChordInfo>(analysis.mergedSegments.size)
        var nextChord: LyricsChordInfo? = null
        var afterNext: LyricsChordInfo? = null
        for (i in analysis.mergedSegments.indices.reversed()) {
            first[i] = nextChord
            second[i] = afterNext
            val segChord = analysis.mergedSegments[i].chord
            if (segChord != null && segChord.symbol != nextChord?.symbol) {
                afterNext = nextChord
                nextChord = segChord
            }
        }
        first to second
    }
    val previous = if (chord == null) {
        previousBySegment.getOrNull(currentSegment)
    } else {
        null
    }
    val next = listOf(
        nextByMerged.first.getOrNull(currentMerged),
        nextByMerged.second.getOrNull(currentMerged),
    ).firstOrNull { it != null && it.symbol != chord?.symbol }
    val barChord = segment?.let { analysis.barChordFor(it.bar) }

    Row(
        Modifier.fillMaxWidth()
            .clip(WinRadius.Inner)
            .background(Win.GlassFill)
            .border(
                1.dp,
                Brush.verticalGradient(listOf(Win.GlassHighlight, Color.Transparent)),
                WinRadius.Inner,
            )
            .padding(horizontal = 14.dp, vertical = 12.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Column(Modifier.weight(1f)) {
            Text(
                chord?.symbol ?: "—",
                color = Win.TextMain,
                fontSize = 52.sp,
                fontWeight = FontWeight.ExtraBold,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.semantics {
                    contentDescription = "当前和弦 ${chord?.symbol ?: "无"}"
                },
            )
            Text(
                when {
                    chord != null -> buildString {
                        append(chord.qualityLabel)
                        append(" · ")
                        append(
                            chord.pitchClasses.joinToString(" ") {
                                LyricsChordRecognizer.pitchClassName(it, keyFifths)
                            }
                        )
                        if (chord.confidence < 0.55) append(" · 不确定")
                    }
                    previous != null -> "本拍无新和声 · 上一和弦 ${previous.symbol}"
                    else -> "本拍无足够音高信息"
                },
                color = Win.TextDim,
                fontSize = 12.sp,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
            Spacer(Modifier.height(6.dp))
            Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                if (barChord != null) {
                    ChordChip("本小节 ${barChord.symbol}", highlighted = false)
                }
                if (next != null) {
                    ChordChip("下一 ${next.symbol}", highlighted = true)
                }
            }
        }
        Spacer(Modifier.width(10.dp))
        Column(horizontalAlignment = Alignment.End) {
            Text(
                if (segment != null) "${segment.bar}.${segment.beat}" else "-.-",
                color = Win.TextMain,
                fontSize = 20.sp,
                fontWeight = FontWeight.Bold,
                fontFamily = FontFamily.Monospace,
                maxLines = 1,
            )
            Text("小节.拍", color = Win.TextDisabled, fontSize = 10.sp, letterSpacing = 1.5.sp)
            Spacer(Modifier.height(6.dp))
            Row(horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                // 拍数异常大时封顶圆点数，防行溢出
                for (beat in 1..min(analysis.beatsPerBar, 16)) {
                    Box(
                        Modifier.size(if (beat == segment?.beat) 8.dp else 6.dp)
                            .background(
                                if (beat == segment?.beat) Win.Green
                                else Win.TextDisabled.copy(alpha = 0.45f),
                                CircleShape,
                            )
                    )
                }
            }
            Spacer(Modifier.height(6.dp))
            Text(
                if (chord != null) "置信度 ${(chord.confidence * 100).toInt()}%" else "置信度 —",
                color = Win.TextDim,
                fontSize = 11.sp,
                fontFamily = FontFamily.Monospace,
                maxLines = 1,
            )
        }
    }
}

@Composable
private fun ChordChip(text: String, highlighted: Boolean) {
    Text(
        text,
        color = if (highlighted) Win.OnAccent else Win.TextDim,
        fontSize = 11.sp,
        fontWeight = if (highlighted) FontWeight.Bold else FontWeight.Normal,
        maxLines = 1,
        modifier = Modifier.clip(RoundedCornerShape(50))
            .background(if (highlighted) Win.Accent else Win.GlassFill)
            .padding(horizontal = 8.dp, vertical = 3.dp),
    )
}

@Composable
private fun LyricsBlock(
    analysis: LyricsChordsAnalysis,
    position: Double,
    currentLine: Int,
    follow: Boolean,
    isPlaying: Boolean,
    onToggleFollow: () -> Unit,
    onUserScroll: () -> Unit,
    onSeek: ((Double) -> Unit)?,
) {
    Row(
        Modifier.fillMaxWidth(),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(
            if (analysis.lines.isEmpty()) "此曲无歌词事件"
            else "共 ${analysis.lines.size} 行" +
                if (currentLine >= 0) " · 第 ${currentLine + 1} 行" else " · 前奏",
            color = Win.TextDim,
            fontSize = 11.sp,
            maxLines = 1,
            modifier = Modifier.weight(1f),
        )
        Text(
            if (follow) "跟随中" else "跟随",
            color = if (follow) Win.OnAccent else Win.TextDim,
            fontSize = 11.sp,
            fontWeight = FontWeight.Bold,
            maxLines = 1,
            modifier = Modifier.clip(RoundedCornerShape(50))
                .background(if (follow) Win.Accent else Win.GlassFill)
                .clickable { onToggleFollow() }
                .padding(horizontal = 10.dp, vertical = 4.dp)
                .semantics { contentDescription = "歌词自动滚动跟随开关" },
        )
    }
    Spacer(Modifier.height(8.dp))
    if (analysis.lines.isEmpty()) {
        Box(
            Modifier.fillMaxWidth().height(72.dp)
                .clip(WinRadius.Inner)
                .background(Win.GlassFill),
            contentAlignment = Alignment.Center,
        ) {
            Text(
                "导入带歌词（meta lyric）的 MIDI 后这里同步滚动",
                color = Win.TextDisabled,
                fontSize = 12.sp,
            )
        }
        return
    }
    val listState = rememberLazyListState()
    // 用户手动拖动即关跟随（animateScroll 不算拖动，不误关）
    val isDragged by listState.interactionSource.collectIsDraggedAsState()
    LaunchedEffect(isDragged) {
        if (isDragged) onUserScroll()
    }
    LaunchedEffect(currentLine, follow) {
        if (follow && currentLine >= 0) {
            val viewport = listState.layoutInfo.viewportSize.height
            listState.animateScrollToItem(currentLine, -max(0, viewport / 3))
        }
    }
    LazyColumn(
        state = listState,
        modifier = Modifier.fillMaxWidth().height(220.dp)
            .clip(WinRadius.Inner)
            .background(Win.GlassFill)
            .border(
                1.dp,
                Brush.verticalGradient(listOf(Win.GlassHighlight, Color.Transparent)),
                WinRadius.Inner,
            )
            .padding(horizontal = 6.dp, vertical = 6.dp),
        verticalArrangement = Arrangement.spacedBy(2.dp),
    ) {
        itemsIndexed(analysis.lines, key = { _, line -> line.id }) { index, line ->
            val isCurrent = index == currentLine
            val isPast = index < currentLine
            Row(
                Modifier.fillMaxWidth()
                    .clip(WinRadius.Small)
                    .background(if (isCurrent) Win.SelectedSoft else Color.Transparent)
                    .then(
                        if (onSeek != null) Modifier.clickable { onSeek(line.start) }
                        else Modifier
                    )
                    .padding(horizontal = 8.dp, vertical = if (isCurrent) 9.dp else 6.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Box(
                    Modifier.size(6.dp).background(
                        when {
                            isCurrent -> Win.Green
                            isPast -> Win.TextDisabled.copy(alpha = 0.5f)
                            else -> Win.TextDisabled.copy(alpha = 0.25f)
                        },
                        CircleShape,
                    )
                )
                Spacer(Modifier.width(8.dp))
                Column(Modifier.weight(1f)) {
                    // 非当前行 AnnotatedString 缓存，position 每帧不重建
                    val plainText = remember(analysis, line.id, isPast, Win.isDark) {
                        buildAnnotatedString {
                            withStyle(
                                SpanStyle(
                                    color = if (isPast) {
                                        Win.TextDisabled
                                    } else {
                                        Win.TextDim
                                    },
                                ),
                            ) {
                                append(line.text)
                            }
                        }
                    }
                    Text(
                        text = if (isCurrent) {
                            lyricAnnotated(line, position)
                        } else {
                            plainText
                        },
                        fontSize = if (isCurrent) 18.sp else 14.sp,
                        fontWeight = if (isCurrent) FontWeight.Bold else FontWeight.Normal,
                        lineHeight = if (isCurrent) 24.sp else 19.sp,
                    )
                    if (isCurrent && isPlaying) {
                        Spacer(Modifier.height(4.dp))
                        val fraction = ((position - line.start) /
                            max(0.1, line.end - line.start)).coerceIn(0.0, 1.0)
                        Box(
                            Modifier.fillMaxWidth().height(3.dp)
                                .clip(RoundedCornerShape(50))
                                .background(Win.TextDisabled.copy(alpha = 0.25f))
                        ) {
                            Box(
                                Modifier.fillMaxWidth(fraction.toFloat()).height(3.dp)
                                    .clip(RoundedCornerShape(50))
                                    .background(Win.Accent)
                            )
                        }
                    }
                }
                Spacer(Modifier.width(8.dp))
                Text(
                    formatLyricsTime(line.start),
                    color = if (isCurrent) Win.TextDim else Win.TextDisabled,
                    fontSize = 10.sp,
                    fontFamily = FontFamily.Monospace,
                    maxLines = 1,
                )
            }
        }
    }
}

/** 当前行内已唱音节亮、未唱暗；按已唱音节数缓存，帧内不重建。 */
@Composable
private fun lyricAnnotated(
    line: LyricsDisplayLine,
    position: Double,
): androidx.compose.ui.text.AnnotatedString {
    val sungCount = line.syllables.count { position >= it.time }
    return remember(line, sungCount, Win.isDark) {
        buildAnnotatedString {
            line.syllables.forEachIndexed { index, syllable ->
                val sung = index < sungCount
                withStyle(
                    SpanStyle(
                        color = if (sung) Win.TextMain else Win.TextDisabled,
                        fontWeight = if (sung) {
                            FontWeight.ExtraBold
                        } else {
                            FontWeight.Bold
                        },
                    ),
                ) {
                    append(syllable.text)
                }
            }
        }
    }
}

@Composable
private fun ChordProgressionBlock(
    analysis: LyricsChordsAnalysis,
    currentMerged: Int,
    follow: Boolean,
    onUserScroll: () -> Unit,
    onSeek: ((Double) -> Unit)?,
) {
    // 过滤表与下标映射按 analysis 缓存，position 每帧 O(1) 查
    val derived = remember(analysis) {
        val filtered = analysis.mergedSegments.filter { it.chord != null }
        val indexById = HashMap<Int, Int>(filtered.size)
        filtered.forEachIndexed { index, seg -> indexById[seg.id] = index }
        // 每段合并下标 -> 过滤下标；当前段无和弦（休止）时指向
        // 上一个有和弦段，高亮不消失
        val filteredForMerged = IntArray(analysis.mergedSegments.size) { -1 }
        var lastFiltered = -1
        analysis.mergedSegments.forEachIndexed { index, seg ->
            val own = indexById[seg.id]
            if (own != null) lastFiltered = own
            filteredForMerged[index] = lastFiltered
        }
        filtered to filteredForMerged
    }
    val segments = derived.first
    if (segments.isEmpty()) {
        Text(
            "无可识别和弦（纯打击乐或音符过少）",
            color = Win.TextDisabled,
            fontSize = 12.sp,
        )
        return
    }
    val currentFiltered = derived.second.getOrElse(currentMerged) { -1 }
    val rowState = rememberLazyListState()
    val isDragged by rowState.interactionSource.collectIsDraggedAsState()
    LaunchedEffect(isDragged) {
        if (isDragged) onUserScroll()
    }
    LaunchedEffect(currentFiltered, follow) {
        if (follow && currentFiltered >= 0) {
            rowState.animateScrollToItem(currentFiltered, -96)
        }
    }
    LazyRow(
        state = rowState,
        modifier = Modifier.fillMaxWidth(),
        horizontalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        itemsIndexed(segments, key = { _, seg -> seg.id }) { index, seg ->
            val isCurrent = index == currentFiltered
            Column(
                Modifier.clip(WinRadius.Inner)
                    .background(if (isCurrent) Win.Accent else Win.GlassFill)
                    .border(
                        1.dp,
                        Brush.verticalGradient(
                            listOf(
                                if (isCurrent) Color.Transparent else Win.GlassHighlight,
                                Color.Transparent,
                            )
                        ),
                        WinRadius.Inner,
                    )
                    .then(
                        if (onSeek != null) Modifier.clickable { onSeek(seg.start) }
                        else Modifier
                    )
                    .padding(horizontal = 12.dp, vertical = 8.dp),
                horizontalAlignment = Alignment.CenterHorizontally,
            ) {
                Text(
                    seg.chord?.symbol ?: "—",
                    color = if (isCurrent) Win.OnAccent else Win.TextMain,
                    fontSize = 17.sp,
                    fontWeight = FontWeight.ExtraBold,
                    maxLines = 1,
                )
                Text(
                    "第${seg.bar}小节·${seg.beat}拍",
                    color = if (isCurrent) Win.OnAccent.copy(alpha = 0.75f) else Win.TextDisabled,
                    fontSize = 10.sp,
                    maxLines = 1,
                )
            }
        }
    }
}

private fun formatLyricsTime(seconds: Double): String {
    val total = if (seconds.isFinite()) {
        max(0.0, seconds).toInt()
    } else {
        0
    }
    return "%d:%02d".format(java.util.Locale.US, total / 60, total % 60)
}
