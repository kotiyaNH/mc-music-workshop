package ci.kz.kotiya.midiplayer

import java.io.ByteArrayOutputStream

data class MidiNote(
    val id: Int,
    val start: Double,
    val end: Double,
    val pitch: Int,
    val channel: Int,
    val velocity: Int,
)

data class MidiChannelInfo(
    val channel: Int,
    val program: Int,
    val noteCount: Int,
) {
    val isDrums: Boolean get() = channel == 9
    val instrumentName: String
        get() = if (isDrums) "鼓组" else GmNames.nameForProgram(program)
}

/** 播放用的通道事件（时间已换算成秒），安卓版直接调度这些事件发声。 */
data class PlayEvent(
    val time: Double,
    val kind: Int,      // 状态字节高半字节：0x90/0x80/0xC0/0xB0/0xE0/0xD0/0xA0
    val channel: Int,
    val data1: Int,
    val data2: Int,
)

class MidiParseException(message: String) : Exception(message)

/** 歌词/文本行（meta lyric 0x05 优先，无歌词时用 text 0x01）。 */
data class LyricLine(val time: Double, val text: String)

/** 速度段：time 秒起 BPM 变为 bpm（时间线标尺与 BPM 显示用）。 */
data class TempoSegment(val time: Double, val bpm: Double)

/**
 * 解析 Standard MIDI File：音符、通道、速度图、播放事件。
 * 与 iOS 版 MIDIFile.swift 同一规格移植；安卓版发声靠事件调度，
 * 另保留 filteredData（按静音通道重建）与 iOS 行为对齐备用。
 */
class ParsedMidi private constructor(
    val title: String?,
    val duration: Double,
    val notes: List<MidiNote>,
    val channels: List<MidiChannelInfo>,
    val events: List<PlayEvent>,
    val minPitch: Int,
    val maxPitch: Int,
    /** 最长音符时长（秒），卷帘/状态恢复做窗口二分定位用。 */
    val maxNoteDuration: Double,
    /** 每通道音符（已按 start 升序），时间线 lane 只画本轨可见窗口。 */
    val notesByChannel: Map<Int, List<MidiNote>>,
    /** 每通道音高范围，lane 内纵轴压缩用。 */
    val pitchRangeByChannel: Map<Int, IntRange>,
    val tempoSegments: List<TempoSegment>,
    /** 每拍（四分音符）的时间点，标尺画小节/拍线用；SMPTE 曲为空。 */
    val beatTimes: List<Double>,
    val beatsPerBar: Int,
    /** 拍号分母（4 = 四分音符一拍，6/8 时为 8；无拍号/非法回退 4）。 */
    val beatUnit: Int = 4,
    /** 调号升降数 -7..7（meta 0x59，无元数据为 0=C 调）。 */
    val keyFifths: Int = 0,
    /** 调号是否为小调。 */
    val keyMinor: Boolean = false,
    /** 歌词行（按时间升序），无歌词事件为空。 */
    val lyrics: List<LyricLine>,
    private val format: Int,
    private val division: Int,
    private val tracks: List<List<RawEvent>>,
) {
    /** division 是否 SMPTE 时间码（tempo 不参与计时）。 */
    val isSmpte: Boolean
        get() = division and 0x8000 != 0
    private data class RawEvent(val tick: Int, val bytes: ByteArray, val channel: Int?)

    // notes 已按 start 升序。二分找第一个 start > time 的下标。
    private fun firstIndexStartingAfter(time: Double): Int {
        var lo = 0
        var hi = notes.size
        while (lo < hi) {
            val mid = (lo + hi) ushr 1
            if (notes[mid].start <= time) lo = mid + 1 else hi = mid
        }
        return lo
    }

    /**
     * [from, to] 时间窗内可能可见的音符下标区间（卷帘绘制用）。
     * 只扫描窗口附近（回退一个最长音符时长），不再每帧全表扫描
     * 6006/24298 个音符。返回 IntRange，空时 first > last。
     */
    fun noteIndexRangeInWindow(from: Double, to: Double): IntRange {
        if (notes.isEmpty()) return IntRange.EMPTY
        val endExclusive = firstIndexStartingAfter(to)
        var start = firstIndexStartingAfter(from - maxNoteDuration)
        // 上面是第一个 start > from-maxDur，回退一位保证不漏长音
        if (start > 0) start -= 1
        return start until endExclusive
    }

    /** time 处的 BPM（无速度事件时 120）。 */
    fun bpmAt(time: Double): Double {
        // 二分找最后一个 time<=目标 的段，避免长曲每帧线性扫
        var lo = 0
        var hi = tempoSegments.size
        while (lo < hi) {
            val mid = (lo + hi) ushr 1
            if (tempoSegments[mid].time <= time) lo = mid + 1 else hi = mid
        }
        return if (lo == 0) 120.0 else tempoSegments[lo - 1].bpm
    }

    /** [from,to] 窗口内某通道可见音符下标区间（二分，不全表扫描）。 */
    fun channelNoteRangeInWindow(channel: Int, from: Double, to: Double): IntRange {
        val list = notesByChannel[channel] ?: return IntRange.EMPTY
        if (list.isEmpty()) return IntRange.EMPTY
        fun firstAfter(time: Double): Int {
            var lo = 0
            var hi = list.size
            while (lo < hi) {
                val mid = (lo + hi) ushr 1
                if (list[mid].start <= time) lo = mid + 1 else hi = mid
            }
            return lo
        }
        val endExclusive = firstAfter(to)
        var start = firstAfter(from - maxNoteDuration)
        if (start > 0) start -= 1
        return start until endExclusive
    }

    /**
     * 同 [channelNoteRangeInWindow]，但长音回看有界：窗前最多回扫
     * [maxLookbackNotes] 个起音，不因一支超长音把区间拉回曲首。
     * 更早起音且仍跨入窗口的超长音不在区间内，绘制侧用
     * [longNotesInChannelWindow] 补齐（乐谱 collect 已接）。
     */
    fun channelNoteRangeInWindowBounded(
        channel: Int,
        from: Double,
        to: Double,
        maxLookbackNotes: Int = MAX_LOOKBACK_NOTES,
    ): IntRange {
        val list = notesByChannel[channel] ?: return IntRange.EMPTY
        if (list.isEmpty() || to < from) return IntRange.EMPTY
        fun firstAfter(time: Double): Int {
            var lo = 0
            var hi = list.size
            while (lo < hi) {
                val mid = (lo + hi) ushr 1
                if (list[mid].start <= time) lo = mid + 1 else hi = mid
            }
            return lo
        }
        val endExclusive = firstAfter(to)
        val windowFirst = firstAfter(from)
        // 精确回退（一个最长音时长）与数量封顶取交集：
        // 短音曲不白扫、长音曲不回扫到曲首。
        var exactFirst = firstAfter(from - maxNoteDuration)
        if (exactFirst > 0) exactFirst -= 1
        val start = maxOf(
            exactFirst,
            windowFirst - maxLookbackNotes.coerceAtLeast(0),
            0,
        )
        return start until endExclusive
    }

    /** 时长超过 [LONG_NOTE_SECONDS] 的音符侧表（按 id 升序）。 */
    private val longNotes: List<MidiNote> by lazy {
        if (maxNoteDuration <= LONG_NOTE_SECONDS) {
            emptyList()
        } else {
            notes.filter { it.end - it.start > LONG_NOTE_SECONDS }
        }
    }

    /**
     * 某通道内与 [from,to] 相交、且起音早于有界回看区间的超长音
     * 在该通道列表中的下标（[beforeIndex] 为有界区间起始下标，
     * 只返回 < beforeIndex 的，避免与区间扫描重复）。
     */
    fun longNoteIndicesInChannelWindow(
        channel: Int,
        from: Double,
        to: Double,
        beforeIndex: Int,
    ): List<Int> {
        if (longNotes.isEmpty() || beforeIndex <= 0) return emptyList()
        val list = notesByChannel[channel] ?: return emptyList()
        val result = ArrayList<Int>()
        // 通道内下标与全局 id 无固定对应，逐个核对通道内位置：
        // 长音侧表通常极小，线性核对可接受且有界于侧表大小。
        for (note in longNotes) {
            // 侧表本身封顶：病态曲目十万支超长音也不让绘制全扫
            if (result.size >= 4096) break
            if (note.channel != channel) continue
            if (note.start > to || note.end < from) continue
            // 二分找该音在通道列表中的位置（start 相同再按 id 对齐）
            var lo = 0
            var hi = minOf(beforeIndex, list.size)
            var foundAt = -1
            while (lo < hi) {
                val mid = (lo + hi) ushr 1
                val candidate = list[mid]
                when {
                    candidate.id == note.id -> {
                        foundAt = mid
                        break
                    }
                    candidate.start < note.start ||
                        (candidate.start == note.start &&
                            candidate.id < note.id) -> lo = mid + 1
                    else -> hi = mid
                }
            }
            if (foundAt >= 0) result.add(foundAt)
        }
        return result
    }

    /** position 处正在响的音符（seek/取消静音恢复用），回看有界。 */
    fun activeNotesAt(position: Double): List<MidiNote> {
        if (!position.isFinite()) return emptyList()
        val endExclusive = firstIndexStartingAfter(position)
        var exactFirst = firstIndexStartingAfter(position - maxNoteDuration)
        if (exactFirst > 0) exactFirst -= 1
        val scanFirst = maxOf(exactFirst, endExclusive - MAX_LOOKBACK_NOTES, 0)
        val result = ArrayList<MidiNote>()
        for (i in scanFirst until endExclusive) {
            val note = notes[i]
            if (note.start < position && position < note.end) result.add(note)
        }
        for (note in longNotes) {
            if (note.id >= scanFirst) break
            if (note.start < position && position < note.end) result.add(note)
        }
        return result
    }

    /** 重建 MIDI 数据，丢弃静音通道的全部通道消息（Meta/速度保留）。 */
    fun filteredData(mutedChannels: Set<Int>): ByteArray {
        val out = ByteArrayOutputStream()
        out.write("MThd".toByteArray(Charsets.US_ASCII))
        out.write(u32Bytes(6))
        out.write(u16Bytes(if (tracks.size > 1) 1 else format))
        out.write(u16Bytes(tracks.size))
        out.write(u16Bytes(division))
        for (eventsInTrack in tracks) {
            val body = ByteArrayOutputStream()
            var lastTick = 0
            var hasEnd = false
            for (event in eventsInTrack) {
                val ch = event.channel
                if (ch != null && mutedChannels.contains(ch)) continue
                body.write(vlq(maxOf(0, event.tick - lastTick)))
                body.write(event.bytes)
                lastTick = event.tick
                if (event.bytes.size >= 2 &&
                    event.bytes[0] == 0xFF.toByte() && event.bytes[1] == 0x2F.toByte()
                ) {
                    hasEnd = true
                }
            }
            if (!hasEnd) {
                body.write(vlq(0))
                body.write(byteArrayOf(0xFF.toByte(), 0x2F, 0x00))
            }
            val bodyBytes = body.toByteArray()
            out.write("MTrk".toByteArray(Charsets.US_ASCII))
            out.write(u32Bytes(bodyBytes.size))
            out.write(bodyBytes)
        }
        return out.toByteArray()
    }

    companion object {
        // 解析资源预算：恶意/损坏 MIDI 不许把内存/CPU 吃爆。
        // 上限远超正常曲目（64MB 文件上限下 3 字节一事件理论
        // 2000 万事件，对象放大后必 OOM），超限明确抛错。
        private const val MAX_INPUT_BYTES = 64 * 1024 * 1024
        private const val MAX_TRACKS = 1024
        private const val MAX_EVENTS = 2_000_000
        private const val MAX_NOTES = 1_000_000
        private const val MAX_TEMPO_EVENTS = 100_000
        private const val MAX_META_BYTES = 1 * 1024 * 1024
        private const val MAX_TICK = 1_000_000_000

        /** 窗口回看最多回扫的起音数（更早超长音走侧表）。 */
        const val MAX_LOOKBACK_NOTES = 65_536

        /** 超过此时长的音符进长音侧表（秒）。 */
        const val LONG_NOTE_SECONDS = 16.0

        /**
         * 双解析器降级阈值：播放已用 core2 解析时，旧解析器
         * （编辑/乐谱/工坊）再全量解析一份，30 万音符以上双份
         * 对象图约 150-300MB。已知 core 音符数超阈值时入口应
         * 明示降级（关乐谱/编辑入口并说明），不要再调 [parse]。
         */
        const val LEGACY_DUAL_PARSE_NOTE_LIMIT = 300_000

        /**
         * 入口判断：[knownNoteCount] 为 core2 已解析音符数，
         * 超阈值返回明示降级文案（调用方直接展示），未超返回 null。
         */
        fun legacyDegradeReason(knownNoteCount: Int): String? =
            if (knownNoteCount > LEGACY_DUAL_PARSE_NOTE_LIMIT) {
                "本曲 $knownNoteCount 个音符，超过 " +
                    "$LEGACY_DUAL_PARSE_NOTE_LIMIT 个的双解析上限，" +
                    "乐谱/编辑已降级关闭以避免双份解析占满内存；" +
                    "播放与钢琴卷帘不受影响"
            } else {
                null
            }

        /**
         * 解析旧格式对象图。[noteLimit] 为音符上限：双解析场景
         * 传 [LEGACY_DUAL_PARSE_NOTE_LIMIT]，超限在解析中途即抛
         * 明示降级异常，不把整份对象图建完再丢弃；默认保持旧
         * 100 万硬上限，单解析调用方行为不变。
         */
        fun parse(
            data: ByteArray,
            noteLimit: Int = MAX_NOTES,
        ): ParsedMidi {
            if (data.size > MAX_INPUT_BYTES) {
                throw MidiParseException("文件太大了（超过 64MB），不是正常的 MIDI")
            }
            val b = data
            fun byteAt(i: Int): Int = b[i].toInt() and 0xFF
            if (b.size < 14 || String(b, 0, 4, Charsets.US_ASCII) != "MThd") {
                throw MidiParseException("这不是有效的 MIDI 文件")
            }
            fun u16(i: Int): Int = (byteAt(i) shl 8) or byteAt(i + 1)
            // u32 按无符号 Long 读：headerLen/chunkLen >=0x80000000
            // 时旧版 Int 变负，8+headerLen 溢出为负绕过校验后
            // 负下标越界崩溃（非 MidiParseException）
            fun u32(i: Int): Long =
                (byteAt(i).toLong() shl 24) or
                    (byteAt(i + 1).toLong() shl 16) or
                    (byteAt(i + 2).toLong() shl 8) or byteAt(i + 3).toLong()
            val headerLen = u32(4)
            if (headerLen < 6 || headerLen > b.size - 8L) {
                throw MidiParseException("MIDI 文件不完整或已损坏")
            }
            val format = u16(8)
            val trackCount = u16(10)
            val division = u16(12)
            if (format > 2 || division == 0 || trackCount > MAX_TRACKS) {
                throw MidiParseException("这不是有效的 MIDI 文件")
            }

            var pos = 8 + headerLen.toInt()
            val tracks = mutableListOf<List<RawEvent>>()
            val tempoEvents = mutableListOf<Pair<Int, Int>>()
            var title: String? = null
            val rawLyrics = mutableListOf<Pair<Int, String>>()
            val rawTexts = mutableListOf<Pair<Int, String>>()
            var beatsPerBar = 4
            var beatUnit = 4
            var keyFifths = 0
            var keyMinor = false
            var keySeen = false
            val programByChannel = mutableMapOf<Int, Int>()
            val noteCountByChannel = mutableMapOf<Int, Int>()
            // (channel<<8|pitch) -> 队列 (tick, velocity)
            val active = mutableMapOf<Int, ArrayDeque<Pair<Int, Int>>>()
            data class RawNote(
                val startTick: Int, val endTick: Int,
                val pitch: Int, val channel: Int, val velocity: Int,
            )
            val rawNotes = mutableListOf<RawNote>()
            data class RawPlayEvent(
                val tick: Int, val kind: Int, val channel: Int,
                val data1: Int, val data2: Int,
            )
            val rawPlayEvents = mutableListOf<RawPlayEvent>()
            var maxTick = 0

            var eventBudget = MAX_EVENTS
            var notesSeen = 0
            var tracksRead = 0
            // 未知 chunk 不消耗 trackCount 名额（alien chunk 在前
            // 会让真实轨道少读缺轨无声）；只数真正读到的 MTrk
            while (tracksRead < trackCount) {
                if (pos + 8 > b.size) break
                val chunkId = String(b, pos, 4, Charsets.US_ASCII)
                val chunkLen = u32(pos + 4)
                pos += 8
                if (chunkLen > b.size - pos) {
                    throw MidiParseException("MIDI 文件不完整或已损坏")
                }
                val trackEnd = pos + chunkLen.toInt()
                if (chunkId != "MTrk") {
                    pos = trackEnd
                    continue
                }
                tracksRead += 1
                val events = mutableListOf<RawEvent>()
                var tick = 0
                var runningStatus = 0
                var p = pos
                fun readVlq(): Int? {
                    var value = 0
                    for (i in 0 until 4) {
                        if (p >= trackEnd) return null
                        val byte = byteAt(p)
                        p += 1
                        value = (value shl 7) or (byte and 0x7F)
                        if (byte and 0x80 == 0) return value
                    }
                    // 第 4 字节仍有 continuation：超长 VLQ 是损坏
                    // 数据，旧版直接返回让剩余字节被当 status 失步
                    return null
                }
                var trackBroken = false
                while (p < trackEnd && !trackBroken) {
                    if (--eventBudget < 0) {
                        throw MidiParseException("MIDI 事件太多，文件可能已损坏")
                    }
                    val delta = readVlq() ?: break
                    if (delta > MAX_TICK - tick) {
                        throw MidiParseException("MIDI 时间轴异常，文件可能已损坏")
                    }
                    tick += delta
                    if (p >= trackEnd) break
                    var status = byteAt(p)
                    if (status and 0x80 == 0) {
                        if (runningStatus == 0) break
                        status = runningStatus
                    } else {
                        p += 1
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
                                val payload = b.copyOfRange(p, p + len)
                                events.add(
                                    RawEvent(
                                        tick = tick,
                                        bytes = byteArrayOf(0xFF.toByte(), type.toByte()) +
                                            vlq(len) + payload,
                                        channel = null,
                                    )
                                )
                                if (type == 0x51 && len == 3) {
                                    val mpq = ((payload[0].toInt() and 0xFF) shl 16) or
                                        ((payload[1].toInt() and 0xFF) shl 8) or
                                        (payload[2].toInt() and 0xFF)
                                    if (mpq > 0 &&
                                        tempoEvents.size < MAX_TEMPO_EVENTS
                                    ) {
                                        tempoEvents.add(Pair(tick, mpq))
                                    }
                                }
                                if (type == 0x59 && len >= 2 && !keySeen) {
                                    // 调号：sf 有符号升降数，mi 0=大调 1=小调
                                    keyFifths = payload[0].toInt().coerceIn(-7, 7)
                                    keyMinor = payload[1].toInt() != 0
                                    keySeen = true
                                }
                                if (type == 0x58 && len >= 1) {
                                    val numerator = payload[0].toInt() and 0xFF
                                    if (numerator in 1..16) {
                                        beatsPerBar = numerator
                                        // 第二字节是分母的 2 的幂次
                                        // （6/8 为 3）；分母须在 1..64，
                                        // 缺字节/越界回退 4，分子分母同事件配对
                                        val denPow = if (len >= 2) {
                                            payload[1].toInt() and 0xFF
                                        } else {
                                            -1
                                        }
                                        beatUnit = if (denPow in 0..6) {
                                            1 shl denPow
                                        } else {
                                            4
                                        }
                                    }
                                }
                                if (type == 0x05 || type == 0x01) {
                                    val text = decodeMetaText(payload)
                                    if (text.isNotEmpty()) {
                                        if (type == 0x05) {
                                            rawLyrics.add(Pair(tick, text))
                                        } else {
                                            rawTexts.add(Pair(tick, text))
                                        }
                                    }
                                }
                                if (type == 0x03 && title == null) {
                                    val text = String(payload, Charsets.UTF_8).trim()
                                    if (text.isNotEmpty()) title = text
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
                                val payload = b.copyOfRange(p, p + len)
                                events.add(
                                    RawEvent(
                                        tick = tick,
                                        bytes = byteArrayOf(status.toByte()) +
                                            vlq(len) + payload,
                                        channel = null,
                                    )
                                )
                                p += len
                            }
                        }
                        status in 0x80..0xEF -> {
                            val kind = status and 0xF0
                            val channel = status and 0x0F
                            val dataLen = if (kind == 0xC0 || kind == 0xD0) 1 else 2
                            if (p + dataLen > trackEnd) {
                                trackBroken = true
                            } else {
                                val d1 = byteAt(p)
                                val d2 = if (dataLen == 2) byteAt(p + 1) else 0
                                if (d1 >= 0x80 || d2 >= 0x80) {
                                    // 数据字节最高位必须为 0，否则是
                                    // 损坏/失步，原样入下游会拒事件/无声
                                    trackBroken = true
                                    break
                                }
                                events.add(
                                    RawEvent(
                                        tick = tick,
                                        bytes = if (dataLen == 2) {
                                            byteArrayOf(
                                                status.toByte(), d1.toByte(), d2.toByte()
                                            )
                                        } else {
                                            byteArrayOf(status.toByte(), d1.toByte())
                                        },
                                        channel = channel,
                                    )
                                )
                                p += dataLen
                                rawPlayEvents.add(
                                    RawPlayEvent(
                                        tick = tick, kind = kind, channel = channel,
                                        data1 = d1, data2 = d2,
                                    )
                                )
                                when {
                                    kind == 0x90 && d2 > 0 -> {
                                        if (++notesSeen >
                                            minOf(noteLimit, MAX_NOTES)
                                        ) {
                                            throw MidiParseException(
                                                if (noteLimit < MAX_NOTES) {
                                                    "本曲音符超过 " +
                                                        "$noteLimit 个，" +
                                                        "乐谱/编辑已降级" +
                                                        "关闭以避免双份" +
                                                        "解析占满内存；" +
                                                        "播放与钢琴卷帘" +
                                                        "不受影响"
                                                } else {
                                                    "MIDI 音符太多，" +
                                                        "文件可能已损坏"
                                                }
                                            )
                                        }
                                        val key = (channel shl 8) or d1
                                        active.getOrPut(key) { ArrayDeque() }
                                            .addLast(Pair(tick, d2))
                                        noteCountByChannel[channel] =
                                            (noteCountByChannel[channel] ?: 0) + 1
                                    }
                                    kind == 0x80 || kind == 0x90 -> {
                                        val key = (channel shl 8) or d1
                                        val stack = active[key]
                                        if (stack != null && stack.isNotEmpty()) {
                                            val start = stack.removeFirst()
                                            rawNotes.add(
                                                RawNote(
                                                    startTick = start.first,
                                                    endTick = maxOf(tick, start.first + 1),
                                                    pitch = d1,
                                                    channel = channel,
                                                    velocity = start.second,
                                                )
                                            )
                                        }
                                    }
                                    kind == 0xC0 -> {
                                        if (!programByChannel.containsKey(channel)) {
                                            programByChannel[channel] = d1
                                        }
                                    }
                                }
                            }
                        }
                        else -> trackBroken = true
                    }
                    if (tick > maxTick) maxTick = tick
                }
                tracks.add(events)
                pos = trackEnd
            }
            if (tracks.isEmpty()) throw MidiParseException("这不是有效的 MIDI 文件")

            for ((key, stack) in active) {
                for (start in stack) {
                    rawNotes.add(
                        RawNote(
                            startTick = start.first,
                            endTick = maxOf(maxTick, start.first + 1),
                            pitch = key and 0xFF,
                            channel = key shr 8,
                            velocity = start.second,
                        )
                    )
                }
            }

            val tickToSeconds = makeTickConverter(division = division, tempos = tempoEvents)
            val notes = rawNotes
                .sortedBy { it.startTick }
                .mapIndexed { index, note ->
                    val startSec = tickToSeconds(note.startTick)
                    MidiNote(
                        id = index,
                        start = startSec,
                        end = maxOf(tickToSeconds(note.endTick), startSec + 0.05),
                        pitch = note.pitch,
                        channel = note.channel,
                        velocity = note.velocity,
                    )
                }
            val channels = noteCountByChannel.keys.sorted().map { channel ->
                MidiChannelInfo(
                    channel = channel,
                    program = programByChannel[channel] ?: 0,
                    noteCount = noteCountByChannel[channel] ?: 0,
                )
            }
            // 同一时刻事件保持文件顺序（稳定排序），保证 program 先于 note
            val playEvents = rawPlayEvents
                .sortedBy { it.tick }
                .map { event ->
                    PlayEvent(
                        time = tickToSeconds(event.tick),
                        kind = event.kind,
                        channel = event.channel,
                        data1 = event.data1,
                        data2 = event.data2,
                    )
                }
            val pitches = notes.map { it.pitch }
            return ParsedMidi(
                title = title,
                duration = tickToSeconds(maxTick),
                notes = notes,
                channels = channels,
                events = playEvents,
                minPitch = maxOf(0, (pitches.minOrNull() ?: 60) - 2),
                maxPitch = minOf(127, (pitches.maxOrNull() ?: 72) + 2),
                maxNoteDuration = notes.maxOfOrNull { it.end - it.start } ?: 0.0,
                notesByChannel = notes.groupBy { it.channel },
                pitchRangeByChannel = notes.groupBy { it.channel }.mapValues { (_, list) ->
                    val lo = list.minOf { it.pitch }
                    val hi = list.maxOf { it.pitch }
                    // 至少留一个八度高，单音轨 lane 里不至于一条线贴边
                    val pad = maxOf(2, (12 - (hi - lo)) / 2)
                    maxOf(0, lo - pad)..minOf(127, hi + pad)
                },
                tempoSegments = tempoEvents
                    .sortedBy { it.first }
                    .map { TempoSegment(tickToSeconds(it.first), 60_000_000.0 / it.second) }
                    .ifEmpty { listOf(TempoSegment(0.0, 120.0)) },
                beatTimes = if (division and 0x8000 != 0 || division <= 0 ||
                    // division 极小/曲极长时拍表可达数百万条吃内存，
                    // 超限放弃拍表（标尺/乐谱回退 BPM 推算）
                    maxTick / division > 200_000
                ) {
                    emptyList()
                } else {
                    val beats = ArrayList<Double>()
                    var tick = 0
                    while (tick <= maxTick) {
                        beats.add(tickToSeconds(tick))
                        tick += division
                    }
                    beats
                },
                beatsPerBar = beatsPerBar,
                beatUnit = beatUnit,
                keyFifths = keyFifths,
                keyMinor = keyMinor,
                lyrics = (if (rawLyrics.isNotEmpty()) rawLyrics else rawTexts)
                    .sortedBy { it.first }
                    .map { LyricLine(tickToSeconds(it.first), it.second) }
                    .fold(mutableListOf<LyricLine>()) { acc, line ->
                        if (acc.lastOrNull()?.text != line.text) acc.add(line)
                        acc
                    },
                format = format,
                division = division,
                tracks = tracks,
            )
        }

        /** meta 文本解码：先严格 UTF-8，失败回退 GBK（中文 MIDI 常见）。 */
        private fun decodeMetaText(payload: ByteArray): String {
            val trimmed = payload.dropLastWhile { it == 0.toByte() }.toByteArray()
            if (trimmed.isEmpty()) return ""
            return try {
                Charsets.UTF_8.newDecoder()
                    .onMalformedInput(java.nio.charset.CodingErrorAction.REPORT)
                    .onUnmappableCharacter(java.nio.charset.CodingErrorAction.REPORT)
                    .decode(java.nio.ByteBuffer.wrap(trimmed)).toString().trim()
            } catch (_: Exception) {
                try {
                    String(trimmed, java.nio.charset.Charset.forName("GBK")).trim()
                } catch (_: Exception) {
                    String(trimmed, Charsets.ISO_8859_1).trim()
                }
            }
        }

        private fun makeTickConverter(
            division: Int,
            tempos: List<Pair<Int, Int>>,
        ): (Int) -> Double {
            if (division and 0x8000 != 0) {
                val fpsCode = -(division shr 8).toByte().toInt()
                val tpf = (division and 0xFF).toDouble()
                // 29 = drop-frame 29.97，与 CoreMidi 同口径；
                // 非法帧率/每帧 tick 为 0 不静默按 1 tick/s
                require(fpsCode in 1..60 && tpf >= 1.0) {
                    "MIDI SMPTE division 异常，文件损坏"
                }
                val fps = if (fpsCode == 29) 29.97
                    else fpsCode.toDouble()
                val rate = fps * tpf
                return { tick -> tick.toDouble() / rate }
            }
            val ppq = maxOf(1, division).toDouble()
            val sorted = tempos.sortedBy { it.first }.toMutableList()
            if (sorted.isEmpty() || sorted.first().first != 0) {
                sorted.add(0, Pair(0, 500_000))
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
                        secondsPerTick = tempo.second.toDouble() / 1_000_000.0 / ppq,
                    )
                )
            }
            return { tick ->
                // 二分定位 tempo 段：旧版每 note/event/beat/lyric
                // 线性扫全部段，O(N×T) 可被多 tempo 曲拖死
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

        fun vlq(value: Int): ByteArray {
            var remaining = maxOf(0, value)
            val bytes = mutableListOf<Byte>((remaining and 0x7F).toByte())
            remaining = remaining shr 7
            while (remaining > 0) {
                bytes.add(0, ((remaining and 0x7F) or 0x80).toByte())
                remaining = remaining shr 7
            }
            return bytes.toByteArray()
        }

        fun u16Bytes(value: Int): ByteArray =
            byteArrayOf(((value shr 8) and 0xFF).toByte(), (value and 0xFF).toByte())

        fun u32Bytes(value: Int): ByteArray = byteArrayOf(
            ((value shr 24) and 0xFF).toByte(),
            ((value shr 16) and 0xFF).toByte(),
            ((value shr 8) and 0xFF).toByte(),
            (value and 0xFF).toByte(),
        )

        private fun MutableList<Byte>.toByteArray(): ByteArray {
            val result = ByteArray(size)
            for (i in indices) result[i] = this[i]
            return result
        }
    }
}

object GmNames {
    private val names = listOf(
        "大钢琴", "亮音钢琴", "电钢琴", "酒吧钢琴", "电钢琴 1", "电钢琴 2", "羽管键琴", "击弦古钢琴",
        "钢片琴", "钟琴", "八音盒", "颤音琴", "马林巴", "木琴", "管钟", "扬琴",
        "击杆风琴", "敲击风琴", "摇滚风琴", "教堂风琴", "簧风琴", "手风琴", "口琴", "探戈手风琴",
        "尼龙弦吉他", "钢弦吉他", "爵士吉他", "清音吉他", "闷音吉他", "过载吉他", "失真吉他", "吉他泛音",
        "原声贝斯", "指弹电贝斯", "拨片电贝斯", "无品贝斯", "击弦贝斯 1", "击弦贝斯 2", "合成贝斯 1", "合成贝斯 2",
        "小提琴", "中提琴", "大提琴", "低音提琴", "弦乐震音", "弦乐拨奏", "竖琴", "定音鼓",
        "弦乐合奏 1", "弦乐合奏 2", "合成弦乐 1", "合成弦乐 2", "人声合唱", "人声啊", "合成人声", "管弦乐重击",
        "小号", "长号", "大号", "弱音小号", "圆号", "铜管组", "合成铜管 1", "合成铜管 2",
        "高音萨克斯", "中音萨克斯", "次中音萨克斯", "上低音萨克斯", "双簧管", "英国管", "巴松管", "单簧管",
        "短笛", "长笛", "竖笛", "排箫", "吹瓶口", "尺八", "口哨", "陶笛",
        "方波主音", "锯齿波主音", "汽笛主音", "合成主音", "恰朗戈主音", "人声主音", "五度主音", "贝斯主音",
        "新世纪铺底", "温暖铺底", "复调铺底", "合唱铺底", "弓弦铺底", "金属铺底", "光环铺底", "扫频铺底",
        "雨声效果", "音轨效果", "水晶效果", "大气效果", "明亮效果", "鬼魅效果", "回声效果", "科幻效果",
        "西塔琴", "班卓琴", "三味线", "十三弦筝", "卡林巴", "风笛", "民间提琴", "唢呐",
        "叮当铃", "阿哥哥铃", "钢鼓", "木鱼", "太鼓", "旋律通通鼓", "合成鼓", "反转镲",
        "吉他品噪声", "呼吸噪声", "海浪声", "鸟鸣", "电话铃", "直升机", "掌声", "枪声",
    )

    fun nameForProgram(program: Int): String =
        if (program in names.indices) names[program] else "乐器 ${program + 1}"
}
