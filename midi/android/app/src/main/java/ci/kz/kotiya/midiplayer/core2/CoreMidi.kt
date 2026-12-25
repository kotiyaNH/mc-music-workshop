package ci.kz.kotiya.midiplayer.core2

import java.io.File
import java.nio.ByteBuffer
import java.nio.charset.Charset
import java.nio.charset.CodingErrorAction
import java.security.MessageDigest

/**
 * core2 全新 MIDI 解析（Standard MIDI File format 0/1/2）。
 *
 * 与旧 `ParsedMidi` 的关系：输出口径对齐（通道只统计有音符的通道、
 * program 取首次出现、歌词 0x05 优先于文本 0x01、未闭合音符延到曲尾），
 * 但不保留原始轨道字节（无 filteredData），类型一律 Core 前缀防撞。
 *
 * 资源预算（超限抛 [CoreMidiParseException]，不吃爆内存/CPU）：
 * 输入 64MB、音符 100 万、事件 200 万、轨道 1024、单条 meta/SysEx 1MB。
 * VLQ 超 4 字节时钳制到 0x0FFFFFFF 并继续消费 continuation 字节对齐，
 * tick 累计钳制到 10 亿，不因溢出回绕成负数。
 */

class CoreMidiParseException(message: String) : Exception(message)

/** 一个音符，时间单位秒。[id] 为按 start 升序后的下标。 */
data class CoreNote(
    val id: Int,
    val start: Double,
    val end: Double,
    val pitch: Int,
    val channel: Int,
    val velocity: Int,
) {
    val duration: Double get() = end - start
}

/** 有音符的通道汇总。[program] 为该通道首次 program change（无则 0）。 */
data class CoreChannelInfo(
    val channel: Int,
    val program: Int,
    val noteCount: Int,
) {
    val isDrums: Boolean get() = channel == 9
}

/**
 * 通道事件（时间已换算成秒），按 tick 稳定排序（同时刻保持文件顺序，
 * 保证 program/CC 先于同刻 note 的原始次序不被打乱）。
 *
 * [kind] 为状态字节高半字节：0x80 noteOff / 0x90 noteOn（data2=0 即
 * noteOff）/ 0xA0 复音触后（data1=音高，data2=压力）/ 0xB0 CC /
 * 0xC0 program（data1=音色号，data2=0）/ 0xD0 通道触后（data1=压力，
 * data2=0）/ 0xE0 弯音（data1=LSB，data2=MSB，见 [pitchBendValue]）。
 */
data class CoreEvent(
    val time: Double,
    val tick: Int,
    val kind: Int,
    val channel: Int,
    val data1: Int,
    val data2: Int,
) {
    val isNoteOn: Boolean get() = kind == NOTE_ON && data2 > 0
    val isNoteOff: Boolean get() = kind == NOTE_OFF || (kind == NOTE_ON && data2 == 0)

    /** 弯音 14 位值 0..16383，中位 8192（仅 kind==[PITCH_BEND] 有意义）。 */
    val pitchBendValue: Int get() = (data2 shl 7) or data1

    companion object {
        const val NOTE_OFF = 0x80
        const val NOTE_ON = 0x90
        const val POLY_AFTERTOUCH = 0xA0
        const val CONTROL_CHANGE = 0xB0
        const val PROGRAM_CHANGE = 0xC0
        const val CHANNEL_AFTERTOUCH = 0xD0
        const val PITCH_BEND = 0xE0
    }
}

/** 歌词/文本行（meta lyric 0x05 优先，无歌词时用 text 0x01）。 */
data class CoreLyricLine(val time: Double, val text: String)

/** 速度段：[time] 秒起 BPM 变为 [bpm]。同 tick 多条 tempo 只留最后一条。 */
data class CoreTempoSegment(val time: Double, val tick: Int, val bpm: Double)

/**
 * [CoreParsed.chaseState] 的单通道快照：seek 后把合成器恢复到该时刻
 * 应有的状态。回放顺序建议：先发 [controls] 中的 bank select
 * （CC0/CC32），再发 [program]，再发其余 CC，最后发弯音/触后。
 *
 * [program] 为 null 表示该时刻前从未设过音色（调用方按默认 0 处理，
 * 见 [programOrDefault]）。[controls] 为 CC 号 -> 最后值，按最后更新
 * 顺序迭代；CC120/121/123 是瞬时命令不入快照，CC121 会清掉此前
 * 全部 CC/弯音/触后并把弯音范围复位 ±2（program 不受影响）。
 * [pitchBend] 为 14 位值，中位 8192。[bendRangeSemitones] 由
 * RPN 0（CC101/100 选 0 后 CC6 半音 + CC38 音分）跟踪，默认 2。
 */
data class CoreChannelState(
    val channel: Int,
    val program: Int?,
    val controls: Map<Int, Int>,
    val pitchBend: Int,
    val channelAftertouch: Int?,
    val polyAftertouch: Map<Int, Int>,
    val bendRangeSemitones: Double,
) {
    val programOrDefault: Int get() = program ?: 0
}

/**
 * 像素列聚合后的绘制段：同通道、同音高带、同一像素列内的多个音符
 * 合并为一段（start 取最早、end 取最晚、velocity 取最大）。
 * [pitch] 为音高带代表值（带宽 >1 时取带内实际出现的最高音高，
 * 保证段落在真实音高附近，不画到空行）。仅供绘制，不回写数据。
 */
data class CoreDrawSegment(
    val channel: Int,
    val pitch: Int,
    val start: Double,
    val end: Double,
    val velocity: Int,
)

/**
 * 解析结果。[notes] 按 start 升序、[events] 按 time 升序（二分定位
 * 方法依赖此序，[CoreMidi.parse] 保证；手工构造时须自行保证）。
 * [minPitch]/[maxPitch] 为实际音高范围（旧版带 ±2 padding，新版不带；
 * 无音符时 60/72）。[beatTimes] 为每拍（四分音符）时间点，SMPTE
 * 曲或拍数超 20 万时为空。[beatsPerBar]/[beatUnit] 取首个合法
 * 拍号的分子/分母（beatUnit 4 = 四分音符一拍，6/8 时为 8；
 * 无拍号或分母非法时回退 4）。
 * [keyFifths] 调号升降数 -7..7，[keyMinor] 是否小调（无 meta 时
 * 0/false）。[maxNoteDuration] 供窗口二分回退定位。
 */
class CoreParsed(
    val title: String?,
    val duration: Double,
    val notes: List<CoreNote>,
    val channels: List<CoreChannelInfo>,
    val events: List<CoreEvent>,
    val lyrics: List<CoreLyricLine>,
    val tempoSegments: List<CoreTempoSegment>,
    val beatTimes: List<Double>,
    val beatsPerBar: Int,
    val keyFifths: Int,
    val keyMinor: Boolean,
    val minPitch: Int,
    val maxPitch: Int,
    val maxNoteDuration: Double,
    /** SMF format（0/1/2）。 */
    val format: Int = 1,
    /** 原始 division 字段（PPQ 或 SMPTE 编码）。 */
    val division: Int = 480,
    /** division 是否 SMPTE 时间码（此时 tempo 不参与计时）。 */
    val isSmpte: Boolean = false,
    /** 拍号分母（4 = 四分音符一拍）；置于末尾带默认值保构造兼容。 */
    val beatUnit: Int = 4,
) {
    /** 每通道音符（按 start 升序），lane 绘制用。 */
    val notesByChannel: Map<Int, List<CoreNote>> by lazy {
        notes.groupBy { it.channel }
    }

    /** 每通道音高范围（带 padding，至少一个八度高），lane 纵轴压缩用。 */
    val pitchRangeByChannel: Map<Int, IntRange> by lazy {
        notesByChannel.mapValues { (_, list) ->
            val lo = list.minOf { it.pitch }
            val hi = list.maxOf { it.pitch }
            val pad = maxOf(2, (12 - (hi - lo)) / 2)
            maxOf(0, lo - pad)..minOf(127, hi + pad)
        }
    }

    // notes 已按 start 升序。二分找第一个 start > time 的下标。
    private fun firstNoteStartingAfter(time: Double): Int {
        var lo = 0
        var hi = notes.size
        while (lo < hi) {
            val mid = (lo + hi) ushr 1
            if (notes[mid].start <= time) lo = mid + 1 else hi = mid
        }
        return lo
    }

    /**
     * 与 [from, to] 时间窗相交的音符下标区间（卷帘绘制零分配用）。
     * 只回退扫描一个最长音符时长，不全表扫。空时 first > last。
     */
    fun noteRangeIn(from: Double, to: Double): IntRange {
        if (notes.isEmpty() || to < from) return IntRange.EMPTY
        val endExclusive = firstNoteStartingAfter(to)
        var start = firstNoteStartingAfter(from - maxNoteDuration)
        if (start > 0) start -= 1
        return start until endExclusive
    }

    /** 与 [from, to] 时间窗相交的音符（start <= to 且 end >= from）。 */
    fun notesIn(from: Double, to: Double): List<CoreNote> {
        val range = noteRangeIn(from, to)
        if (range.isEmpty()) return emptyList()
        val result = ArrayList<CoreNote>()
        for (i in range) {
            val note = notes[i]
            if (note.start <= to && note.end >= from) result.add(note)
        }
        return result
    }

    /**
     * [atSeconds] 处正在响的音符（start <= t < end；seek/取消静音
     * 恢复长音用）。注意恰在 t 开始的音符也包含在内：若调用方同时
     * 从 t 起调度 [events]，须避免重复触发（或调度起点取 t 之后）。
     */
    fun activeAt(atSeconds: Double): List<CoreNote> {
        if (!atSeconds.isFinite()) return emptyList()
        // 长音回看有界：只回扫最近 MAX_LOOKBACK_NOTES 个起音，
        // 更早起音的超长音（>LONG_NOTE_SECONDS）走长音侧表补齐，
        // 不再因一支 10 分钟长音让每次查询扫回曲首。
        // 残余盲区：时长 <=LONG_NOTE_SECONDS、且其后 16 秒内起音
        // 超过 MAX_LOOKBACK_NOTES（>4096 音/秒持续）时可能漏掉，
        // 仅影响 seek 长音恢复/活跃通道高亮，不影响事件调度发声。
        val endExclusive = firstNoteStartingAfter(atSeconds)
        var exactFirst = firstNoteStartingAfter(atSeconds - maxNoteDuration)
        if (exactFirst > 0) exactFirst -= 1
        val scanFirst = maxOf(exactFirst, endExclusive - MAX_LOOKBACK_NOTES, 0)
        val result = ArrayList<CoreNote>()
        for (i in scanFirst until endExclusive) {
            val note = notes[i]
            if (note.start <= atSeconds && atSeconds < note.end) {
                result.add(note)
            }
        }
        for (note in longNotes) {
            if (note.id >= scanFirst) break // 侧表按 id（=下标）升序
            if (note.start <= atSeconds && atSeconds < note.end) {
                result.add(note)
            }
        }
        return result
    }

    /** 时长超过 [LONG_NOTE_SECONDS] 的音符侧表（按下标升序）。 */
    private val longNotes: List<CoreNote> by lazy {
        if (maxNoteDuration <= LONG_NOTE_SECONDS) {
            emptyList()
        } else {
            notes.filter { it.end - it.start > LONG_NOTE_SECONDS }
        }
    }

    /**
     * 可见窗像素列聚合：把 [from, to] 内音符按（通道， 音高带，
     * 像素列）合并，返回段数恒 <= [maxSegments]（默认 4000/帧预算）。
     * [pixelColumns] 为视口像素宽（列数上限）；段数仍超预算时逐级
     * 加宽像素列、再合并音高带（1->2->4...->128），最粗一档至多
     * 16 段，必然收敛。扫描有界：窗内起音超过 [MAX_DRAW_SCAN] 时
     * 按下标等距抽样（覆盖全窗、不截尾），超长音走侧表全量补入，
     * 长音回看不随 maxNoteDuration 膨胀。抽样/聚合只影响绘制密度，
     * 不影响发声与数据。
     */
    fun aggregatedDrawSegments(
        from: Double,
        to: Double,
        pixelColumns: Int,
        maxSegments: Int = MAX_DRAW_SEGMENTS,
    ): List<CoreDrawSegment> {
        if (notes.isEmpty() || to < from || maxSegments <= 0) {
            return emptyList()
        }
        val endExclusive = firstNoteStartingAfter(to)
        val windowFirst = firstNoteStartingAfter(from)
        // 回看有界：窗前只扫最近 MAX_LOOKBACK_NOTES 个起音，
        // 更早的超长音由侧表补（见 activeAt 同口径）。
        var exactFirst = firstNoteStartingAfter(from - maxNoteDuration)
        if (exactFirst > 0) exactFirst -= 1
        val scanFirst = maxOf(exactFirst, windowFirst - MAX_LOOKBACK_NOTES, 0)
        val scanCount = endExclusive - scanFirst
        if (scanCount <= 0 && longNotes.isEmpty()) return emptyList()
        val stride = if (scanCount > MAX_DRAW_SCAN) {
            (scanCount + MAX_DRAW_SCAN - 1) / MAX_DRAW_SCAN
        } else {
            1
        }
        // 先收集候选（抽样后 <=MAX_DRAW_SCAN + 长音侧表），
        // 再逐级粗化聚合，避免每档重扫原表。
        val candidates = ArrayList<CoreNote>(
            minOf(scanCount, MAX_DRAW_SCAN) + minOf(longNotes.size, 4096),
        )
        var i = scanFirst
        while (i < endExclusive) {
            val note = notes[i]
            if (note.start <= to && note.end >= from) candidates.add(note)
            i += stride
        }
        // 长音侧表同样封顶抽样，病态曲目不让候选集无界膨胀
        val longStride = if (longNotes.size > 4096) {
            (longNotes.size + 4095) / 4096
        } else {
            1
        }
        var longIdx = 0
        while (longIdx < longNotes.size) {
            val note = longNotes[longIdx]
            longIdx += longStride
            if (note.id >= scanFirst) break
            if (note.start <= to && note.end >= from) candidates.add(note)
        }
        if (candidates.isEmpty()) return emptyList()

        val span = (to - from).takeIf { it > 0.0 } ?: 1.0
        // 起始粒度直接瞄准预算，避免从全像素列逐级减半多趟重扫：
        // 128 列 x 音高带通常一趟落入 4000 内，超了再粗化。
        var columns = minOf(pixelColumns.coerceIn(1, 8192), 128)
        var pitchBand = if (candidates.size > 60_000) 2 else 1
        while (true) {
            // key = channel(4bit) | pitchBandIndex(7bit) | column(13bit)
            // 桶内容存平行数组，合并时不逐音分配段对象。
            val bucketIndex = HashMap<Int, Int>()
            var cap = minOf(candidates.size, maxSegments * 2).coerceAtLeast(16)
            var segChannel = IntArray(cap)
            var segPitch = IntArray(cap)
            var segStart = DoubleArray(cap)
            var segEnd = DoubleArray(cap)
            var segVel = IntArray(cap)
            var segCount = 0
            for (note in candidates) {
                val col = (((note.start - from) / span) * columns)
                    .toInt().coerceIn(0, columns - 1)
                val band = note.pitch.coerceIn(0, 127) / pitchBand
                val key = (note.channel.coerceIn(0, 15) shl 20) or
                    (band shl 13) or col
                val existing = bucketIndex[key]
                if (existing == null) {
                    if (segCount == cap) {
                        cap *= 2
                        segChannel = segChannel.copyOf(cap)
                        segPitch = segPitch.copyOf(cap)
                        segStart = segStart.copyOf(cap)
                        segEnd = segEnd.copyOf(cap)
                        segVel = segVel.copyOf(cap)
                    }
                    bucketIndex[key] = segCount
                    segChannel[segCount] = note.channel
                    segPitch[segCount] = note.pitch
                    segStart[segCount] = note.start
                    segEnd[segCount] = note.end
                    segVel[segCount] = note.velocity
                    segCount++
                } else {
                    if (note.pitch > segPitch[existing]) {
                        segPitch[existing] = note.pitch
                    }
                    if (note.start < segStart[existing]) {
                        segStart[existing] = note.start
                    }
                    if (note.end > segEnd[existing]) {
                        segEnd[existing] = note.end
                    }
                    if (note.velocity > segVel[existing]) {
                        segVel[existing] = note.velocity
                    }
                }
            }
            if (segCount <= maxSegments) {
                val result = ArrayList<CoreDrawSegment>(segCount)
                for (idx in 0 until segCount) {
                    result.add(
                        CoreDrawSegment(
                            segChannel[idx], segPitch[idx],
                            segStart[idx], segEnd[idx], segVel[idx],
                        ),
                    )
                }
                result.sortWith(
                    compareBy({ it.start }, { it.channel }, { it.pitch }),
                )
                return result
            }
            // 粗化：先减半像素列，列数见底后合并音高带
            if (columns > 1) {
                columns = maxOf(1, columns / 2)
            } else if (pitchBand < 128) {
                pitchBand *= 2
            } else {
                // 理论下限 16 段（16 通道 x 1 带 x 1 列），
                // maxSegments < 16 时硬截断保预算
                val result = ArrayList<CoreDrawSegment>(segCount)
                for (idx in 0 until segCount) {
                    result.add(
                        CoreDrawSegment(
                            segChannel[idx], segPitch[idx],
                            segStart[idx], segEnd[idx], segVel[idx],
                        ),
                    )
                }
                result.sortWith(
                    compareBy({ it.start }, { it.channel }, { it.pitch }),
                )
                return result.take(maxSegments)
            }
        }
    }

    /** 第一个 time >= [time] 的事件下标（seek 后调度起点）。 */
    fun eventIndexAtOrAfter(time: Double): Int {
        var lo = 0
        var hi = events.size
        while (lo < hi) {
            val mid = (lo + hi) ushr 1
            if (events[mid].time < time) lo = mid + 1 else hi = mid
        }
        return lo
    }

    /** [time] 处的 BPM（无速度段时 120；SMPTE 曲为名义值）。 */
    fun bpmAt(time: Double): Double {
        var lo = 0
        var hi = tempoSegments.size
        while (lo < hi) {
            val mid = (lo + hi) ushr 1
            if (tempoSegments[mid].time <= time) lo = mid + 1 else hi = mid
        }
        return if (lo == 0) 120.0 else tempoSegments[lo - 1].bpm
    }

    // ---- chase 检查点：seek 不再从曲首全扫 ----
    // 首次 chase 时按区间建快照（至多 MAX_CHASE_CHECKPOINTS 份），
    // 之后每次只复制最近检查点并重放一个区间内的事件。
    // 检查点为深拷贝，chase 返回的 map 与检查点互不共享。

    private class ChaseAccum {
        val programs = arrayOfNulls<Int>(16)
        val controls = Array(16) { LinkedHashMap<Int, Int>() }
        val bends = IntArray(16) { 8192 }
        val channelAt = arrayOfNulls<Int>(16)
        // 复音触后罕见：按需建 map，seek 热路径少 16 个空 map。
        val polyAt = arrayOfNulls<LinkedHashMap<Int, Int>>(16)
        val bendRanges = DoubleArray(16) { 2.0 }
        // RPN 选择状态（仅扫描期）：-1 未选；NRPN 选择后置 -2 失效
        val rpnMsb = IntArray(16) { -1 }
        val rpnLsb = IntArray(16) { -1 }

        fun copyFrom(other: ChaseAccum) {
            other.programs.copyInto(programs)
            for (ch in 0 until 16) {
                controls[ch].clear()
                controls[ch].putAll(other.controls[ch])
                polyAt[ch] = other.polyAt[ch]?.let { LinkedHashMap(it) }
            }
            other.bends.copyInto(bends)
            other.channelAt.copyInto(channelAt)
            other.bendRanges.copyInto(bendRanges)
            other.rpnMsb.copyInto(rpnMsb)
            other.rpnLsb.copyInto(rpnLsb)
        }

        fun snapshot(): ChaseAccum = ChaseAccum().also { it.copyFrom(this) }

        fun apply(event: CoreEvent) {
            val ch = event.channel
            if (ch !in 0..15) return
            when (event.kind) {
                CoreEvent.PROGRAM_CHANGE -> programs[ch] = event.data1
                CoreEvent.PITCH_BEND -> bends[ch] = event.pitchBendValue
                CoreEvent.CHANNEL_AFTERTOUCH -> channelAt[ch] = event.data1
                CoreEvent.POLY_AFTERTOUCH -> {
                    // 压力 0 视为释放，不留在快照里
                    if (event.data2 == 0) {
                        polyAt[ch]?.remove(event.data1)
                    } else {
                        val map = polyAt[ch]
                            ?: LinkedHashMap<Int, Int>().also {
                                polyAt[ch] = it
                            }
                        map[event.data1] = event.data2
                    }
                }
                CoreEvent.CONTROL_CHANGE -> {
                    val cc = event.data1
                    val value = event.data2
                    when (cc) {
                        121 -> {
                            // Reset All Controllers：清 CC/弯音/触后，
                            // 弯音范围复位；program 保留
                            controls[ch].clear()
                            bends[ch] = 8192
                            channelAt[ch] = null
                            polyAt[ch]?.clear()
                            bendRanges[ch] = 2.0
                            rpnMsb[ch] = -1
                            rpnLsb[ch] = -1
                        }
                        120, 123 -> Unit // 瞬时命令，不入快照
                        else -> {
                            // 更新已有键时移到末尾，保持最后更新序
                            controls[ch].remove(cc)
                            controls[ch][cc] = value
                            when (cc) {
                                101 -> rpnMsb[ch] = value
                                100 -> rpnLsb[ch] = value
                                99, 98 -> {
                                    // NRPN 选择：数据入口不再是 RPN
                                    rpnMsb[ch] = -2
                                    rpnLsb[ch] = -2
                                }
                                6 -> if (rpnMsb[ch] == 0 && rpnLsb[ch] == 0) {
                                    val cents = (bendRanges[ch] % 1.0) * 100.0
                                    bendRanges[ch] =
                                        value.coerceIn(0, 24) + cents / 100.0
                                }
                                38 -> if (rpnMsb[ch] == 0 && rpnLsb[ch] == 0) {
                                    bendRanges[ch] =
                                        bendRanges[ch].toInt() +
                                        value.coerceIn(0, 99) / 100.0
                                }
                            }
                        }
                    }
                }
            }
        }

        fun toResult(): Map<Int, CoreChannelState> {
            val result = LinkedHashMap<Int, CoreChannelState>(16)
            for (ch in 0 until 16) {
                result[ch] = CoreChannelState(
                    channel = ch,
                    program = programs[ch],
                    // 本累加器为本次 chase 私有，map 直接移交免拷贝。
                    controls = controls[ch],
                    pitchBend = bends[ch],
                    channelAftertouch = channelAt[ch],
                    polyAftertouch = polyAt[ch] ?: emptyMap(),
                    bendRangeSemitones = bendRanges[ch],
                )
            }
            return result
        }
    }

    /** 检查点表：下标 k 对应已应用前 k*interval 个事件的状态。 */
    private class ChaseCheckpoints(
        val interval: Int,
        val states: List<ChaseAccum>,
    )

    @Volatile
    private var chaseCheckpoints: ChaseCheckpoints? = null

    private fun chaseCheckpoints(): ChaseCheckpoints {
        chaseCheckpoints?.let { return it }
        synchronized(this) {
            chaseCheckpoints?.let { return it }
            // 区间自适应：小曲一份起步快照即可（等价旧全扫），
            // 大曲至多 128 份检查点、单次重放至多一个区间。
            val interval = maxOf(
                MIN_CHASE_INTERVAL,
                (events.size + MAX_CHASE_CHECKPOINTS - 1) /
                    MAX_CHASE_CHECKPOINTS,
            )
            val states = ArrayList<ChaseAccum>()
            val accum = ChaseAccum()
            states.add(accum.snapshot())
            var i = 0
            while (i < events.size) {
                accum.apply(events[i])
                i++
                if (i % interval == 0) states.add(accum.snapshot())
            }
            return ChaseCheckpoints(interval, states).also {
                chaseCheckpoints = it
            }
        }
    }

    /**
     * [atSeconds] 处（含该时刻事件）每通道 program/CC/弯音/触后快照，
     * 恒返回 0..15 全部 16 通道。检查点 + 区间重放：首次调用建
     * 检查点 O(事件数)，之后每次 O(区间 + 通道状态拷贝)，
     * 不再随 seek 位置线性变慢；AB 循环同点 seek 仍建议调用方缓存。
     */
    fun chaseState(atSeconds: Double): Map<Int, CoreChannelState> {
        val at = when {
            atSeconds.isNaN() || atSeconds < 0.0 -> 0.0
            else -> atSeconds
        }
        // time <= at 的事件上界（二分），+Inf 时为全部
        var lo = 0
        var hi = events.size
        while (lo < hi) {
            val mid = (lo + hi) ushr 1
            if (events[mid].time <= at) lo = mid + 1 else hi = mid
        }
        val endExclusive = lo
        if (endExclusive <= MIN_CHASE_INTERVAL) {
            // 曲首附近直扫即可，不为一次小 seek 建整表检查点
            val accum = ChaseAccum()
            for (i in 0 until endExclusive) accum.apply(events[i])
            return accum.toResult()
        }
        val checkpoints = chaseCheckpoints()
        val slot = minOf(
            endExclusive / checkpoints.interval,
            checkpoints.states.lastIndex,
        )
        val accum = checkpoints.states[slot].snapshot()
        for (i in slot * checkpoints.interval until endExclusive) {
            accum.apply(events[i])
        }
        return accum.toResult()
    }

    companion object {
        /** 每帧绘制段预算（像素列聚合封顶）。 */
        const val MAX_DRAW_SEGMENTS = 4000

        /** 聚合单帧最多扫描的候选音符（超出等距抽样）。 */
        const val MAX_DRAW_SCAN = 48_000

        /** 窗口回看最多回扫的起音数（更早超长音走侧表）。 */
        const val MAX_LOOKBACK_NOTES = 65_536

        /** 超过此时长的音符进长音侧表（秒）。 */
        const val LONG_NOTE_SECONDS = 16.0

        private const val MIN_CHASE_INTERVAL = 8192
        private const val MAX_CHASE_CHECKPOINTS = 128
    }

}

object CoreMidi {
    const val MAX_INPUT_BYTES = 64 * 1024 * 1024
    const val MAX_TRACKS = 1024
    const val MAX_EVENTS = 2_000_000
    const val MAX_NOTES = 1_000_000
    const val MAX_META_BYTES = 1 * 1024 * 1024

    private const val MAX_TEMPO_EVENTS = 100_000
    private const val MAX_BEATS = 200_000
    private const val MAX_TICK = 1_000_000_000
    private const val MAX_VLQ = 0x0FFFFFFF

    private class RawNote(
        val startTick: Int,
        val endTick: Int,
        val pitch: Int,
        val channel: Int,
        val velocity: Int,
    )

    private class RawEvent(
        val tick: Int,
        val kind: Int,
        val channel: Int,
        val data1: Int,
        val data2: Int,
    )

    // MARK: - 解析结果缓存
    //
    // 曲库扫描为拿时长/通道数全量解析后丢弃、点播再读盘重解析，
    // 导入解析完 reload 又解析一遍，是切歌/导入卡顿的主因之一。
    // 缓存键：文件路径|大小|mtime（命中免读盘），或内容 SHA-256
    // （导入字节与落盘文件互认）。LRU 上限按估算字节封顶，超大
    // 单曲（估算超上限）不入缓存。解析在锁外做，锁只护 map，
    // 并发同文件最多各解析一次、后到覆盖，不串行阻塞。
    // [CoreParsed] 按不可变使用（列表只读、lazy 线程安全），
    // 命中返回同一实例，调用方不得改其列表。
    private const val MAX_CACHE_BYTES = 48L * 1024 * 1024
    private const val MAX_CACHE_ENTRIES = 12

    private class CachedParsed(
        val parsed: CoreParsed,
        val estBytes: Long,
    )

    private val cacheLock = Any()
    // 主键 -> 条目（access-order LRU）；别名键 -> 主键。
    private val parseCache =
        LinkedHashMap<String, CachedParsed>(16, 0.75f, true)
    private val parseCacheAliases = HashMap<String, String>()
    private var parseCacheBytes = 0L

    private fun fileKey(file: File): String =
        "f:" + file.absolutePath + "|" + file.length() + "|" +
            file.lastModified()

    private fun hashKey(sha256Hex: String): String = "h:$sha256Hex"

    /** 锁内调用：别名解析 + LRU 触摸，失效别名顺手清。 */
    private fun lookupLocked(key: String): CachedParsed? {
        val primary = parseCacheAliases[key] ?: key
        val entry = parseCache[primary]
        if (entry == null && primary != key) {
            parseCacheAliases.remove(key)
        }
        return entry
    }

    private fun estimateBytes(parsed: CoreParsed): Long {
        var total = 4096L +
            parsed.notes.size * 64L +
            parsed.events.size * 64L +
            parsed.beatTimes.size * 32L +
            parsed.tempoSegments.size * 48L +
            parsed.channels.size * 48L
        for (line in parsed.lyrics) {
            total += 48L + line.text.length * 2L
        }
        return total
    }

    /** 锁内调用：入缓存并按估算字节/条数淘汰最旧。返回是否入。 */
    private fun storeLocked(key: String, parsed: CoreParsed): Boolean {
        val estBytes = estimateBytes(parsed)
        if (estBytes > MAX_CACHE_BYTES) return false
        val primary = parseCacheAliases[key] ?: key
        parseCache.remove(primary)?.let {
            parseCacheBytes -= it.estBytes
        }
        parseCache[primary] = CachedParsed(parsed, estBytes)
        parseCacheBytes += estBytes
        val iterator = parseCache.entries.iterator()
        while ((parseCacheBytes > MAX_CACHE_BYTES ||
                parseCache.size > MAX_CACHE_ENTRIES) &&
            iterator.hasNext()
        ) {
            val eldest = iterator.next()
            // 刚入的条目估算不超上限，淘汰到它之前必已达标。
            if (eldest.key == primary) break
            iterator.remove()
            parseCacheBytes -= eldest.value.estBytes
            parseCacheAliases.values.removeAll { it == eldest.key }
        }
        return true
    }

    /**
     * 带缓存解析文件：路径|大小|mtime 命中免读盘免解析。
     * 文件在读盘期间被换（大小/mtime 变）则不入缓存。
     */
    fun parseCached(file: File): CoreParsed {
        val length = file.length()
        if (length > MAX_INPUT_BYTES) {
            throw CoreMidiParseException(
                "文件太大了（超过 64MB），不是正常的 MIDI",
            )
        }
        val key = fileKey(file)
        synchronized(cacheLock) {
            lookupLocked(key)?.let { return it.parsed }
        }
        val data = file.readBytes()
        val parsed = parse(data)
        if (data.size.toLong() == length &&
            file.length() == length && fileKey(file) == key
        ) {
            synchronized(cacheLock) { storeLocked(key, parsed) }
        }
        return parsed
    }

    /**
     * 带缓存解析字节：内容 SHA-256 命中免解析（哈希远便宜于
     * 全量解析+百万对象分配）。[knownSha256Hex] 为调用方已算
     * 好的同一 [data] 的 SHA-256（小写 hex），免重复哈希；
     * 传错会毒化缓存，只许传真值。
     */
    fun parseCached(
        data: ByteArray,
        knownSha256Hex: String? = null,
    ): CoreParsed {
        if (data.size > MAX_INPUT_BYTES) return parse(data)
        val hex = knownSha256Hex ?: MessageDigest
            .getInstance("SHA-256").digest(data)
            .joinToString("") { "%02x".format(it.toInt() and 0xFF) }
        val key = hashKey(hex)
        synchronized(cacheLock) {
            lookupLocked(key)?.let { return it.parsed }
        }
        val parsed = parse(data)
        synchronized(cacheLock) { storeLocked(key, parsed) }
        return parsed
    }

    /**
     * 把已解析结果登记到落盘文件键（导入落盘后调用，紧随的
     * reload 扫描与点播直接命中）。[data] 非空时同时登记内容
     * 哈希别名，文件键与哈希键互认同一条目。
     */
    fun cacheParsed(
        file: File,
        parsed: CoreParsed,
        data: ByteArray?,
        knownSha256Hex: String? = null,
    ) {
        val key = fileKey(file)
        // 哈希在锁外算：大文件哈希不堵其他线程的缓存查询。
        val alias = when {
            knownSha256Hex != null -> hashKey(knownSha256Hex)
            data != null -> hashKey(
                MessageDigest.getInstance("SHA-256").digest(data)
                    .joinToString("") { byte ->
                        "%02x".format(byte.toInt() and 0xFF)
                    },
            )
            else -> null
        }
        synchronized(cacheLock) {
            // 同一 parsed 已按哈希键入缓存（parseCached 字节版）：
            // 文件键只登记别名，不重复存一份双倍计账。
            val existing = alias?.let { lookupLocked(it) }
            if (alias != null && existing != null &&
                existing.parsed === parsed
            ) {
                parseCacheAliases[key] =
                    parseCacheAliases[alias] ?: alias
            } else if (storeLocked(key, parsed) &&
                alias != null && alias != key
            ) {
                parseCacheAliases[alias] = key
            }
        }
    }

    /**
     * 文件改名/移入移出回收站后把缓存条目迁到新路径键，
     * 内容未变不重解析。旧路径无条目时无操作。
     */
    fun retargetCached(from: File, to: File) {
        val prefix = "f:" + from.absolutePath + "|"
        synchronized(cacheLock) {
            val primary = parseCache.keys.firstOrNull {
                it.startsWith(prefix)
            } ?: parseCacheAliases.entries.firstOrNull {
                it.key.startsWith(prefix)
            }?.value ?: return
            val entry = parseCache.remove(primary) ?: return
            parseCacheBytes -= entry.estBytes
            val newKey = fileKey(to)
            // 别名改指新主键；旧文件键别名清掉。
            val aliasKeys = parseCacheAliases.entries
                .filter { it.value == primary }
                .map { it.key }
            for (alias in aliasKeys) {
                if (alias.startsWith(prefix)) {
                    parseCacheAliases.remove(alias)
                } else {
                    parseCacheAliases[alias] = newKey
                }
            }
            parseCacheAliases.remove(newKey)
            storeLocked(newKey, entry.parsed)
        }
    }

    /**
     * 失效某路径的缓存条目（含别名指向的条目）。按路径前缀
     * 扫（条目上限 12，极便宜），文件已删/已改名后调用也
     * 有效，不依赖当前大小/mtime。
     */
    fun invalidateCached(file: File) {
        val prefix = "f:" + file.absolutePath + "|"
        synchronized(cacheLock) {
            val primaries = parseCache.keys.filter {
                it.startsWith(prefix)
            } + parseCacheAliases.entries
                .filter { it.key.startsWith(prefix) }
                .map { it.value }
            for (primary in primaries) {
                parseCache.remove(primary)?.let {
                    parseCacheBytes -= it.estBytes
                }
                parseCacheAliases.values.removeAll { it == primary }
            }
            parseCacheAliases.keys.removeAll {
                it.startsWith(prefix)
            }
        }
    }

    /**
     * 解析 SMF 字节。损坏/超预算抛 [CoreMidiParseException]；
     * 单轨内部损坏（数据字节失步、meta 越界等）只截断该轨，
     * 其余轨道照常解析（与旧版容错口径一致）。
     */
    fun parse(data: ByteArray): CoreParsed {
        if (data.size > MAX_INPUT_BYTES) {
            throw CoreMidiParseException("文件太大了（超过 64MB），不是正常的 MIDI")
        }
        val b = data
        fun byteAt(i: Int): Int = b[i].toInt() and 0xFF
        if (b.size < 14 || String(b, 0, 4, Charsets.US_ASCII) != "MThd") {
            throw CoreMidiParseException("这不是有效的 MIDI 文件")
        }
        fun u16(i: Int): Int = (byteAt(i) shl 8) or byteAt(i + 1)
        // u32 按无符号 Long 读，防 >=0x80000000 时 Int 变负绕过校验
        fun u32(i: Int): Long =
            (byteAt(i).toLong() shl 24) or
                (byteAt(i + 1).toLong() shl 16) or
                (byteAt(i + 2).toLong() shl 8) or byteAt(i + 3).toLong()

        val headerLen = u32(4)
        if (headerLen < 6 || headerLen > b.size - 8L) {
            throw CoreMidiParseException("MIDI 文件不完整或已损坏")
        }
        val format = u16(8)
        val trackCount = u16(10)
        val division = u16(12)
        if (format > 2 || division == 0 || trackCount > MAX_TRACKS) {
            throw CoreMidiParseException("这不是有效的 MIDI 文件")
        }
        val isSmpte = division and 0x8000 != 0
        if (isSmpte) {
            // 高字节为负的帧率（-24/-25/-29/-30），低字节每帧 tick 数
            val fpsCode = -(division shr 8).toByte().toInt()
            val ticksPerFrame = division and 0xFF
            if (fpsCode !in intArrayOf(24, 25, 29, 30) ||
                ticksPerFrame == 0
            ) {
                throw CoreMidiParseException("这不是有效的 MIDI 文件")
            }
        }

        var pos = 8 + headerLen.toInt()
        val tempoEvents = mutableListOf<Pair<Int, Int>>() // tick -> 微秒/拍
        var title: String? = null
        val rawLyrics = mutableListOf<Pair<Int, String>>()
        val rawTexts = mutableListOf<Pair<Int, String>>()
        var beatsPerBar = 4
        var beatUnit = 4
        var beatsPerBarSeen = false
        var keyFifths = 0
        var keyMinor = false
        var keySeen = false
        val firstProgramByChannel = IntArray(16) { -1 }
        val noteCountByChannel = IntArray(16)
        // 活跃音符 FIFO：(channel*128+pitch) 头尾下标 + 节点池
        // 三个 IntArray，音符密集曲免每音 Pair/Deque/Map 装箱。
        val activeHead = IntArray(16 * 128) { -1 }
        val activeTail = IntArray(16 * 128) { -1 }
        var poolStart = IntArray(1024)
        var poolVelocity = IntArray(1024)
        var poolNext = IntArray(1024)
        var poolSize = 0
        fun pushActive(key: Int, startTick: Int, velocity: Int) {
            if (poolSize == poolStart.size) {
                val grown = poolStart.size * 2
                poolStart = poolStart.copyOf(grown)
                poolVelocity = poolVelocity.copyOf(grown)
                poolNext = poolNext.copyOf(grown)
            }
            val node = poolSize
            poolSize += 1
            poolStart[node] = startTick
            poolVelocity[node] = velocity
            poolNext[node] = -1
            val tail = activeTail[key]
            if (tail == -1) {
                activeHead[key] = node
            } else {
                poolNext[tail] = node
            }
            activeTail[key] = node
        }
        // 弹出队首节点下标，无活跃音符返回 -1。
        fun popActive(key: Int): Int {
            val head = activeHead[key]
            if (head == -1) return -1
            val next = poolNext[head]
            activeHead[key] = next
            if (next == -1) activeTail[key] = -1
            return head
        }
        // 按文件大小预估容量，免列表反复扩容拷贝（封顶防虚胖）。
        val rawNotes = ArrayList<RawNote>(
            (b.size / 8).coerceIn(16, 524_288),
        )
        val rawEvents = ArrayList<RawEvent>(
            (b.size / 4).coerceIn(16, 1_048_576),
        )
        var maxTick = 0

        var eventBudget = MAX_EVENTS
        var notesSeen = 0
        var tracksRead = 0
        // 未知 chunk 不消耗 trackCount 名额，只数真正读到的 MTrk
        while (tracksRead < trackCount) {
            if (pos + 8 > b.size) break
            val chunkId = String(b, pos, 4, Charsets.US_ASCII)
            val chunkLen = u32(pos + 4)
            pos += 8
            if (chunkLen > b.size - pos) {
                throw CoreMidiParseException("MIDI 文件不完整或已损坏")
            }
            val trackEnd = pos + chunkLen.toInt()
            if (chunkId != "MTrk") {
                pos = trackEnd
                continue
            }
            tracksRead += 1
            var tick = 0
            var runningStatus = 0
            var p = pos

            // VLQ：标准上限 4 字节/28 位。超长时钳制到 MAX_VLQ 并
            // 继续消费 continuation 字节保持对齐；连吃 8 字节仍不
            // 结束视为损坏返回 null。越过轨道尾返回 null。
            fun readVlq(): Int? {
                var value = 0L
                var saturated = false
                for (i in 0 until 8) {
                    if (p >= trackEnd) return null
                    val byte = byteAt(p)
                    p += 1
                    if (!saturated) {
                        value = (value shl 7) or (byte and 0x7F).toLong()
                        if (value > MAX_VLQ) {
                            value = MAX_VLQ.toLong()
                            saturated = true
                        }
                    }
                    if (byte and 0x80 == 0) return value.toInt()
                }
                return null
            }

            var trackBroken = false
            while (p < trackEnd && !trackBroken) {
                if (--eventBudget < 0) {
                    throw CoreMidiParseException("MIDI 事件太多，文件可能已损坏")
                }
                val delta = readVlq() ?: break
                // tick 钳制不回绕：恶意大 delta 只把时间轴顶到上限
                tick = minOf(MAX_TICK.toLong(), tick.toLong() + delta).toInt()
                if (p >= trackEnd) break
                var status = byteAt(p)
                if (status and 0x80 == 0) {
                    if (runningStatus == 0) break
                    status = runningStatus
                } else {
                    p += 1
                    // meta/SysEx 不清 running status（兼容现存曲库
                    // 文件，与旧版一致；严格 SMF 本应清除）
                    if (status < 0xF0) runningStatus = status
                }
                when {
                    status == 0xFF -> {
                        if (p >= trackEnd) break
                        val type = byteAt(p)
                        p += 1
                        val len = readVlq()
                        if (len == null || len > MAX_META_BYTES ||
                            len > trackEnd - p
                        ) {
                            trackBroken = true
                        } else {
                            // 直接读原字节不拷贝 payload（meta 密集
                            // 的歌词曲每行省一次数组拷贝）。
                            when (type) {
                                0x51 -> if (len == 3) {
                                    val mpq =
                                        (byteAt(p) shl 16) or
                                            (byteAt(p + 1) shl 8) or
                                            byteAt(p + 2)
                                    if (mpq > 0 &&
                                        tempoEvents.size < MAX_TEMPO_EVENTS
                                    ) {
                                        tempoEvents.add(Pair(tick, mpq))
                                    }
                                }
                                0x59 -> if (len >= 2 && !keySeen) {
                                    keyFifths =
                                        b[p].toInt().coerceIn(-7, 7)
                                    keyMinor = b[p + 1].toInt() != 0
                                    keySeen = true
                                }
                                0x58 -> if (len >= 1 && !beatsPerBarSeen) {
                                    val numerator = byteAt(p)
                                    if (numerator in 1..32) {
                                        beatsPerBar = numerator
                                        // 第二字节是分母的 2 的幂次
                                        // （6/8 为 3）；分母须在 1..64，
                                        // 缺字节/越界回退 4
                                        val denPow =
                                            if (len >= 2) byteAt(p + 1) else -1
                                        beatUnit = if (denPow in 0..6) {
                                            1 shl denPow
                                        } else {
                                            4
                                        }
                                        beatsPerBarSeen = true
                                    }
                                }
                                0x05, 0x01 -> {
                                    val text = decodeMetaText(b, p, len)
                                    if (text.isNotEmpty()) {
                                        if (type == 0x05) {
                                            rawLyrics.add(Pair(tick, text))
                                        } else {
                                            rawTexts.add(Pair(tick, text))
                                        }
                                    }
                                }
                                0x03 -> if (title == null) {
                                    val text = decodeMetaText(b, p, len)
                                    if (text.isNotEmpty()) title = text
                                }
                            }
                            p += len
                        }
                    }
                    status == 0xF0 || status == 0xF7 -> {
                        val len = readVlq()
                        if (len == null || len > MAX_META_BYTES ||
                            len > trackEnd - p
                        ) {
                            trackBroken = true
                        } else {
                            p += len // SysEx 内容不入事件表
                        }
                    }
                    status in 0x80..0xEF -> {
                        val kind = status and 0xF0
                        val channel = status and 0x0F
                        val dataLen =
                            if (kind == 0xC0 || kind == 0xD0) 1 else 2
                        if (p + dataLen > trackEnd) {
                            trackBroken = true
                        } else {
                            val d1 = byteAt(p)
                            val d2 = if (dataLen == 2) byteAt(p + 1) else 0
                            if (d1 >= 0x80 || d2 >= 0x80) {
                                // 数据字节最高位必须为 0，否则已失步
                                trackBroken = true
                                break
                            }
                            p += dataLen
                            rawEvents.add(
                                RawEvent(tick, kind, channel, d1, d2)
                            )
                            when {
                                kind == 0x90 && d2 > 0 -> {
                                    if (++notesSeen > MAX_NOTES) {
                                        throw CoreMidiParseException(
                                            "MIDI 音符太多，文件可能已损坏"
                                        )
                                    }
                                    pushActive(
                                        channel * 128 + d1, tick, d2,
                                    )
                                    noteCountByChannel[channel] += 1
                                }
                                kind == 0x80 || kind == 0x90 -> {
                                    val node = popActive(
                                        channel * 128 + d1,
                                    )
                                    if (node != -1) {
                                        val startTick = poolStart[node]
                                        rawNotes.add(
                                            RawNote(
                                                startTick = startTick,
                                                endTick = maxOf(
                                                    tick, startTick + 1
                                                ),
                                                pitch = d1,
                                                channel = channel,
                                                velocity =
                                                    poolVelocity[node],
                                            )
                                        )
                                    }
                                }
                                kind == 0xC0 -> {
                                    if (firstProgramByChannel[channel] <
                                        0
                                    ) {
                                        firstProgramByChannel[channel] = d1
                                    }
                                }
                            }
                        }
                    }
                    else -> trackBroken = true
                }
                if (tick > maxTick) maxTick = tick
            }
            pos = trackEnd
        }
        if (tracksRead == 0) {
            throw CoreMidiParseException("这不是有效的 MIDI 文件")
        }

        // 未闭合音符延到曲尾
        for (key in activeHead.indices) {
            var node = activeHead[key]
            while (node != -1) {
                val startTick = poolStart[node]
                rawNotes.add(
                    RawNote(
                        startTick = startTick,
                        endTick = maxOf(maxTick, startTick + 1),
                        pitch = key % 128,
                        channel = key / 128,
                        velocity = poolVelocity[node],
                    )
                )
                node = poolNext[node]
            }
        }

        // 同 tick 多条 tempo 只留最后一条（文件序）
        tempoEvents.sortBy { it.first }
        val tempos = tempoEvents
            .fold(mutableListOf<Pair<Int, Int>>()) { acc, tempo ->
                if (acc.lastOrNull()?.first == tempo.first) {
                    acc[acc.lastIndex] = tempo
                } else {
                    acc.add(tempo)
                }
                acc
            }
        val tickToSeconds = makeTickConverter(division, tempos)

        rawNotes.sortBy { it.startTick }
        val notes = rawNotes
            .mapIndexed { index, note ->
                val startSec = tickToSeconds(note.startTick)
                CoreNote(
                    id = index,
                    start = startSec,
                    end = maxOf(tickToSeconds(note.endTick), startSec + 0.05),
                    pitch = note.pitch,
                    channel = note.channel,
                    velocity = note.velocity,
                )
            }
        val channels = (0 until 16)
            .filter { noteCountByChannel[it] > 0 }
            .map { channel ->
                CoreChannelInfo(
                    channel = channel,
                    program = maxOf(0, firstProgramByChannel[channel]),
                    noteCount = noteCountByChannel[channel],
                )
            }
        // 同 tick 优先级：noteOff/CC/program/bend 先于 noteOn，
        // 否则跨轨时换音色排在音符后、同音 noteOff 关掉新音
        rawEvents.sortWith(
            compareBy<RawEvent> { it.tick }.thenBy {
                when {
                    it.kind == 0x80 || (it.kind == 0x90 && it.data2 == 0) -> 0
                    it.kind == 0x90 -> 2
                    else -> 1
                }
            },
        )
        val events = rawEvents
            .map { event ->
                CoreEvent(
                    time = tickToSeconds(event.tick),
                    tick = event.tick,
                    kind = event.kind,
                    channel = event.channel,
                    data1 = event.data1,
                    data2 = event.data2,
                )
            }

        return CoreParsed(
            title = title,
            duration = tickToSeconds(maxTick),
            notes = notes,
            channels = channels,
            events = events,
            lyrics = (if (rawLyrics.isNotEmpty()) rawLyrics else rawTexts)
                .apply { sortBy { it.first } }
                .map { CoreLyricLine(tickToSeconds(it.first), it.second) }
                .fold(mutableListOf<CoreLyricLine>()) { acc, line ->
                    if (acc.lastOrNull()?.text != line.text) acc.add(line)
                    acc
                },
            tempoSegments = tempos
                .map {
                    CoreTempoSegment(
                        time = tickToSeconds(it.first),
                        tick = it.first,
                        bpm = 60_000_000.0 / it.second,
                    )
                }
                .ifEmpty { listOf(CoreTempoSegment(0.0, 0, 120.0)) },
            beatTimes = if (isSmpte || maxTick / division > MAX_BEATS) {
                emptyList()
            } else {
                val beats = ArrayList<Double>(maxTick / division + 1)
                var beatTick = 0
                while (beatTick <= maxTick) {
                    beats.add(tickToSeconds(beatTick))
                    beatTick += division
                }
                beats
            },
            beatsPerBar = beatsPerBar,
            beatUnit = beatUnit,
            keyFifths = keyFifths,
            keyMinor = keyMinor,
            minPitch = notes.minOfOrNull { it.pitch } ?: 60,
            maxPitch = notes.maxOfOrNull { it.pitch } ?: 72,
            maxNoteDuration = notes.maxOfOrNull { it.end - it.start } ?: 0.0,
            format = format,
            division = division,
            isSmpte = isSmpte,
        )
    }

    /** meta 文本解码：严格 UTF-8，失败回退 GBK，再回退 Latin-1。 */
    private fun decodeMetaText(
        data: ByteArray,
        offset: Int,
        length: Int,
    ): String {
        // 去尾随 NUL（不拷贝、不装箱逐字节）。
        var end = offset + length
        while (end > offset && data[end - 1] == 0.toByte()) end -= 1
        val len = end - offset
        if (len <= 0) return ""
        return try {
            Charsets.UTF_8.newDecoder()
                .onMalformedInput(CodingErrorAction.REPORT)
                .onUnmappableCharacter(CodingErrorAction.REPORT)
                .decode(ByteBuffer.wrap(data, offset, len))
                .toString().trim()
        } catch (_: Exception) {
            try {
                String(data, offset, len, Charset.forName("GBK")).trim()
            } catch (_: Exception) {
                String(data, offset, len, Charsets.ISO_8859_1).trim()
            }
        }
    }

    private fun makeTickConverter(
        division: Int,
        tempos: List<Pair<Int, Int>>,
    ): (Int) -> Double {
        if (division and 0x8000 != 0) {
            // SMPTE：帧率 29 按 drop-frame 29.97 计
            val fpsCode = -(division shr 8).toByte().toInt()
            val fps = if (fpsCode == 29) 29.97 else fpsCode.toDouble()
            val ticksPerFrame = (division and 0xFF).toDouble()
            val rate = maxOf(1.0, fps * ticksPerFrame)
            return { tick -> tick.toDouble() / rate }
        }
        val ppq = maxOf(1, division).toDouble()
        val sorted = tempos.toMutableList()
        if (sorted.isEmpty() || sorted.first().first != 0) {
            sorted.add(0, Pair(0, 500_000)) // 默认 120 BPM
        }
        data class Segment(
            val tick: Int,
            val secondsAtStart: Double,
            val secondsPerTick: Double,
        )
        val segments = mutableListOf<Segment>()
        var acc = 0.0
        for (i in sorted.indices) {
            val tempo = sorted[i]
            if (i > 0) {
                val prev = sorted[i - 1]
                acc += (tempo.first - prev.first).toDouble() *
                    (prev.second.toDouble() / 1_000_000.0 / ppq)
            }
            segments.add(
                Segment(
                    tick = tempo.first,
                    secondsAtStart = acc,
                    secondsPerTick =
                        tempo.second.toDouble() / 1_000_000.0 / ppq,
                )
            )
        }
        return { tick ->
            // 二分定位 tempo 段，防 O(音符×tempo) 被多 tempo 曲拖死
            var lo = 0
            var hi = segments.size
            while (lo < hi) {
                val mid = (lo + hi) ushr 1
                if (segments[mid].tick <= tick) lo = mid + 1 else hi = mid
            }
            val segment = segments[maxOf(0, lo - 1)]
            segment.secondsAtStart +
                (tick - segment.tick).toDouble() * segment.secondsPerTick
        }
    }
}
