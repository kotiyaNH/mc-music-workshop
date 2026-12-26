package ci.kz.kotiya.midiplayer.workshop

import kotlin.math.pow
import kotlin.math.round
import kotlin.math.roundToInt

/** 音符盒音色。base = playsound 音调为 1.0 时的基准 MIDI 音高（实测查证）。 */
enum class Sound(val id: String, val base: Int, val label: String) {
    HARP("harp", 66, "竖琴"),
    BASS("bass", 42, "贝斯"),
    GUITAR("guitar", 54, "吉他"),
    FLUTE("flute", 78, "长笛"),
    BELL("bell", 90, "铃铛"),
    DRUMS("drums", 0, "鼓组");

    companion object {
        fun fromId(id: String): Sound = entries.firstOrNull { it.id == id } ?: HARP
    }
}

/** 量化到游戏刻（20/s）后的单个音符事件。 */
data class NoteEvent(
    val gameTick: Int,
    val channel: Int,
    val midi: Int,
    val velocity: Int,
    val sound: Sound,
    val volume: Double,
    val pitch: Double,
)

data class ChannelInfo(
    val channel: Int,
    val program: Int,
    val noteCount: Int,
    val minMidi: Int,
    val maxMidi: Int,
    val defaultSound: Sound,
    val isDrums: Boolean,
)

data class MidiSong(
    val fileName: String,
    val format: Int,
    val trackCount: Int,
    val division: Int,
    val notes: List<NoteEvent>,
    val channels: List<ChannelInfo>,
    val durationSec: Double,
    val trackNames: List<String>,
)

/**
 * SMF MIDI 解析：按通道/乐器配音色、量化到游戏刻。
 * 移植自已验证的 convert_midi.py，口径一致：
 * - 音量 vol = round(0.35 + 0.65 * vel / 127, 2)
 * - gameTick = 5 + round(sec * 20)
 * - 第 10 通道（零基 9）为鼓轨
 */
object MidiEngine {

    private data class RawNote(val tick: Long, val channel: Int, val midi: Int, val velocity: Int)

    // GM program 分组 -> 音符盒音色（与 Python 版 GM_SOUND 一致）
    private val gmSound: List<Pair<Int, Sound>> = listOf(
        8 to Sound.HARP, 16 to Sound.BELL, 24 to Sound.FLUTE,
        32 to Sound.GUITAR, 40 to Sound.BASS, 48 to Sound.HARP,
        56 to Sound.FLUTE, 64 to Sound.HARP, 72 to Sound.FLUTE,
        80 to Sound.FLUTE, 88 to Sound.HARP, 96 to Sound.FLUTE,
        104 to Sound.BELL, 112 to Sound.GUITAR, 120 to Sound.BELL,
        128 to Sound.HARP,
    )

    fun soundForProgram(program: Int): Sound {
        for ((limit, sound) in gmSound) if (program < limit) return sound
        return Sound.HARP
    }

    /** 鼓轨音符编号 -> (音色 id, 音调)，与 Python 版 DRUM 一致。 */
    val drumMap: Map<Int, Pair<String, Double>> = mapOf(
        35 to ("bd" to 1.0), 36 to ("bd" to 1.0),
        38 to ("snare" to 1.0), 40 to ("snare" to 1.0),
        42 to ("hat" to 1.0), 44 to ("hat" to 0.9), 46 to ("hat" to 0.8),
        49 to ("hat" to 0.6), 51 to ("hat" to 0.85), 57 to ("hat" to 0.65),
        41 to ("bd" to 0.8), 43 to ("bd" to 0.9), 45 to ("bd" to 1.0),
        47 to ("bd" to 1.1), 48 to ("bd" to 1.2), 50 to ("bd" to 1.3),
        39 to ("snare" to 0.8), 37 to ("hat" to 0.7), 54 to ("hat" to 1.2),
    )

    fun drumSoundId(midi: Int): String = drumMap[midi]?.first ?: "hat"
    fun drumPitch(midi: Int): Double = drumMap[midi]?.second ?: 1.0

    /**
     * 命令方块 playsound 不钳 0.5..2.0：那只是音符盒方块
     * 本体的两八度。基岩版 playsound pitch 0..256 均有效，
     * 全 MIDI 音域直算——最低 BELL+midi0 约 0.0055、最高
     * BASS+midi127 约 136，都在域内（与 iOS pitch(forMidi:) 同口径）。
     */
    fun pitchFor(sound: Sound, midi: Int): Double =
        2.0.pow((midi.coerceIn(0, 127) - sound.base) / 12.0)

    fun volumeFor(velocity: Int): Double =
        round((0.35 + 0.65 * velocity.coerceIn(0, 127) / 127.0) * 100.0) / 100.0

    fun parse(bytes: ByteArray, fileName: String): MidiSong {
        require(bytes.size in 14..67_108_864) {
            "MIDI 文件大小异常（${bytes.size} 字节）"
        }
        require(bytes.copyOfRange(0, 4).contentEquals("MThd".toByteArray())) {
            "不是 MIDI 文件（缺少 MThd 头）"
        }
        fun u16(off: Int): Int = ((bytes[off].toInt() and 0xFF) shl 8) or (bytes[off + 1].toInt() and 0xFF)
        fun u32(off: Int): Long =
            ((bytes[off].toLong() and 0xFF) shl 24) or ((bytes[off + 1].toLong() and 0xFF) shl 16) or
                ((bytes[off + 2].toLong() and 0xFF) shl 8) or (bytes[off + 3].toLong() and 0xFF)

        val headerLen = u32(4)
        require(headerLen >= 6 && 8 + headerLen <= bytes.size) {
            "MIDI 头长度异常，文件损坏"
        }
        val format = u16(8)
        require(format in 0..1) { "不支持的 MIDI 格式 $format" }
        val trackCount = u16(10)
        require(trackCount in 1..4096) { "MIDI 轨道数异常（$trackCount）" }
        val division = u16(12)
        require(division != 0) { "MIDI division 为 0，文件损坏" }
        // SMPTE division：高位 1，高字节为负帧率、低字节每帧 tick
        val smpteTicksPerSec: Double? = if (division and 0x8000 != 0) {
            val fpsCode = 256 - (division ushr 8)
            val tpf = division and 0xFF
            require(fpsCode in 1..60 && tpf in 1..255) {
                "MIDI SMPTE division 异常，文件损坏"
            }
            // 29 = drop-frame 29.97，与 CoreMidi 同口径
            val fps = if (fpsCode == 29) 29.97
                else fpsCode.toDouble()
            fps * tpf
        } else {
            null
        }
        var pos = (8 + headerLen).toInt()

        val rawNotes = ArrayList<RawNote>()
        val tempos = ArrayList<Pair<Long, Long>>() // tick -> 微秒/四分音符
        tempos.add(0L to 500_000L)
        // program change 按 tick 记录，音符取当时乐器（旧版只记
        // 每通道第一个且回溯套用到之前音符，换乐器全错）
        val programChanges = ArrayList<Triple<Long, Int, Int>>()
        val trackNames = ArrayList<String>()

        var tracksRead = 0
        while (tracksRead < trackCount) {
            require(pos + 8 <= bytes.size) { "MIDI 轨道头损坏（截断）" }
            val chunkId = String(bytes, pos, 4, Charsets.US_ASCII)
            val length = u32(pos + 4)
            val start = pos + 8
            require(length <= (bytes.size - start).toLong()) {
                "MIDI 轨道长度越界，文件损坏"
            }
            val end = start + length.toInt()
            pos = end
            if (chunkId != "MTrk") continue // 未知 chunk 跳过
            tracksRead++

            var i = start
            var tick = 0L
            var running = -1

            fun readVlq(): Long {
                var v = 0L
                for (n in 0 until 4) {
                    require(i < end) { "MIDI 变长数截断，文件损坏" }
                    val b = bytes[i].toInt() and 0xFF
                    i++
                    v = (v shl 7) or (b and 0x7F).toLong()
                    if (b and 0x80 == 0) return v
                }
                throw IllegalArgumentException("MIDI 变长数过长，文件损坏")
            }

            while (i < end) {
                tick += readVlq()
                require(tick in 0..(1L shl 40)) { "MIDI tick 溢出，文件损坏" }
                require(i < end) { "MIDI 事件截断，文件损坏" }
                var status = bytes[i].toInt() and 0xFF
                if (status and 0x80 != 0) {
                    i++
                    if (status < 0xF0) running = status
                } else {
                    status = running
                    require(status >= 0) { "MIDI running status 损坏" }
                }
                when {
                    status == 0xFF -> {
                        require(i < end) { "MIDI meta 事件截断" }
                        val meta = bytes[i].toInt() and 0xFF; i++
                        val len = readVlq()
                        require(len <= (end - i).toLong()) {
                            "MIDI meta 长度越界，文件损坏"
                        }
                        val payloadStart = i
                        i += len.toInt()
                        when (meta) {
                            0x51 -> {
                                require(len == 3L) { "MIDI tempo 长度异常" }
                                var tempo = 0L
                                for (k in 0 until 3) {
                                    tempo = (tempo shl 8) or
                                        (bytes[payloadStart + k].toLong() and 0xFF)
                                }
                                require(tempo > 0) { "MIDI tempo 为 0，文件损坏" }
                                require(tempos.size < 100_000) { "MIDI tempo 过多" }
                                tempos.add(tick to tempo)
                            }
                            0x03, 0x04 -> {
                                if (len in 1..4096 && trackNames.size < 1024) {
                                    val name = String(
                                        bytes, payloadStart, len.toInt(),
                                        Charsets.UTF_8,
                                    ).trim()
                                    if (name.isNotEmpty()) trackNames.add(name)
                                }
                            }
                        }
                        running = -1
                    }
                    status == 0xF0 || status == 0xF7 -> {
                        val len = readVlq()
                        require(len <= (end - i).toLong()) {
                            "MIDI SysEx 长度越界，文件损坏"
                        }
                        i += len.toInt()
                        running = -1
                    }
                    status >= 0xF0 -> {
                        // 系统公共/实时消息按各自长度消费，不错位
                        val nBytes = when (status) {
                            0xF1, 0xF3 -> 1
                            0xF2 -> 2
                            else -> 0
                        }
                        require(nBytes <= end - i) { "MIDI 系统消息截断" }
                        i += nBytes
                        if (status < 0xF8) running = -1
                    }
                    else -> {
                        val hi = status and 0xF0
                        val ch = status and 0x0F
                        val nBytes = if (hi == 0xC0 || hi == 0xD0) 1 else 2
                        require(nBytes <= end - i) { "MIDI 声道事件截断" }
                        val d1 = bytes[i].toInt() and 0xFF
                        val d2 = if (nBytes == 2) bytes[i + 1].toInt() and 0xFF else 0
                        require(d1 < 128 && d2 < 128) {
                            "MIDI 数据字节异常，文件损坏"
                        }
                        i += nBytes
                        if (hi == 0x90 && d2 > 0) {
                            require(rawNotes.size < 2_000_000) {
                                "MIDI 音符过多，无法导出"
                            }
                            rawNotes.add(RawNote(tick, ch, d1, d2))
                        } else if (hi == 0xC0) {
                            require(programChanges.size < 1_000_000) {
                                "MIDI 乐器变更过多"
                            }
                            programChanges.add(Triple(tick, ch, d1))
                        }
                    }
                }
            }
        }

        tempos.sortBy { it.first }
        // tick -> 秒：预计算每个 tempo 段的起始秒，二分查找，避免大文件 O(n*m)
        val segStartSec = DoubleArray(tempos.size)
        run {
            var sec = 0.0
            var prevTick = 0L
            var tempo = 500_000L
            for (idx in tempos.indices) {
                val (tt, tp) = tempos[idx]
                sec += if (smpteTicksPerSec != null) {
                    (tt - prevTick).toDouble() / smpteTicksPerSec
                } else {
                    (tt - prevTick).toDouble() * tempo / 1e6 / division
                }
                segStartSec[idx] = sec
                prevTick = tt
                tempo = tp
            }
        }
        fun tickToSec(t: Long): Double {
            var lo = 0
            var hi = tempos.size - 1
            var ans = 0
            while (lo <= hi) {
                val mid = (lo + hi) ushr 1
                if (tempos[mid].first <= t) {
                    ans = mid; lo = mid + 1
                } else hi = mid - 1
            }
            val (segTick, segTempo) = tempos[ans]
            return segStartSec[ans] + if (smpteTicksPerSec != null) {
                (t - segTick).toDouble() / smpteTicksPerSec
            } else {
                (t - segTick).toDouble() * segTempo / 1e6 / division
            }
        }

        rawNotes.sortWith(
            compareBy<RawNote> { it.tick }.thenBy { it.channel }
                .thenBy { it.midi }.thenBy { it.velocity },
        )
        val durationSec = if (rawNotes.isEmpty()) 0.0 else tickToSec(rawNotes.last().tick)

        // 每通道 program 时间线：音符取其 tick 时刻的乐器。
        // 二分查找（旧版逐音线性扫整条时间线，换乐器密集
        // 的长曲是 O(音符×变更)）；firstPrograms 取时间上
        // 最早的变更（旧版按文件交错顺序，跨轨不确定）。
        val sortedProgramChanges = programChanges
            .sortedWith(compareBy({ it.first }, { it.second }))
        val programsByChannel = sortedProgramChanges
            .groupBy { it.second }
        fun programAt(channel: Int, tick: Long): Int {
            val list = programsByChannel[channel] ?: return 0
            var lo = 0
            var hi = list.size
            while (lo < hi) {
                val mid = (lo + hi) ushr 1
                if (list[mid].first <= tick) lo = mid + 1
                else hi = mid
            }
            return if (lo > 0) list[lo - 1].third else 0
        }
        val firstPrograms = HashMap<Int, Int>()
        for ((_, ch, program) in sortedProgramChanges) {
            if (ch !in firstPrograms) firstPrograms[ch] = program
        }

        val notes = rawNotes.map { raw ->
            val isDrums = raw.channel == 9
            val sound = if (isDrums) {
                Sound.DRUMS
            } else {
                soundForProgram(programAt(raw.channel, raw.tick))
            }
            val sec = tickToSec(raw.tick)
            require(sec.isFinite() && sec in 0.0..1.0e8) {
                "MIDI 时长异常，文件损坏"
            }
            NoteEvent(
                gameTick = 5 + (sec * 20.0).roundToInt(),
                channel = raw.channel,
                midi = raw.midi,
                velocity = raw.velocity,
                sound = sound,
                volume = volumeFor(raw.velocity),
                pitch = if (isDrums) drumPitch(raw.midi) else pitchFor(sound, raw.midi),
            )
        }
        // rawNotes 已按 tick 排序、tick->秒单调、取整单调，
        // gameTick 天然非降，免二次排序（同刻保文件序不变）

        // 通道摘要单遍数组统计，不 groupBy 建 16 份音符表
        val counts = IntArray(16)
        val minMidis = IntArray(16) { Int.MAX_VALUE }
        val maxMidis = IntArray(16) { Int.MIN_VALUE }
        for (note in notes) {
            val ch = note.channel
            if (ch in 0..15) {
                counts[ch]++
                if (note.midi < minMidis[ch]) minMidis[ch] = note.midi
                if (note.midi > maxMidis[ch]) maxMidis[ch] = note.midi
            }
        }
        val channels = (0..15).filter { counts[it] > 0 }.map { ch ->
            ChannelInfo(
                channel = ch,
                program = firstPrograms[ch] ?: 0,
                noteCount = counts[ch],
                minMidi = minMidis[ch],
                maxMidi = maxMidis[ch],
                defaultSound = if (ch == 9) Sound.DRUMS else soundForProgram(firstPrograms[ch] ?: 0),
                isDrums = ch == 9,
            )
        }

        return MidiSong(
            fileName = fileName,
            format = format,
            trackCount = trackCount,
            division = division,
            notes = notes,
            channels = channels,
            durationSec = durationSec,
            trackNames = trackNames,
        )
    }
}
