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

    fun pitchFor(sound: Sound, midi: Int): Double =
        2.0.pow((midi - sound.base) / 12.0)

    fun volumeFor(velocity: Int): Double =
        round((0.35 + 0.65 * velocity / 127.0) * 100.0) / 100.0

    fun parse(bytes: ByteArray, fileName: String): MidiSong {
        require(bytes.size >= 14 && bytes.copyOfRange(0, 4).contentEquals("MThd".toByteArray())) {
            "不是 MIDI 文件（缺少 MThd 头）"
        }
        fun u16(off: Int): Int = ((bytes[off].toInt() and 0xFF) shl 8) or (bytes[off + 1].toInt() and 0xFF)
        fun u32(off: Int): Long =
            ((bytes[off].toLong() and 0xFF) shl 24) or ((bytes[off + 1].toLong() and 0xFF) shl 16) or
                ((bytes[off + 2].toLong() and 0xFF) shl 8) or (bytes[off + 3].toLong() and 0xFF)

        val format = u16(8)
        val trackCount = u16(10)
        val division = u16(12).coerceAtLeast(1)
        var pos = 14

        val rawNotes = ArrayList<RawNote>()
        val tempos = ArrayList<Pair<Long, Long>>() // tick -> 微秒/四分音符
        tempos.add(0L to 500_000L)
        val programs = HashMap<Int, Int>()
        val trackNames = ArrayList<String>()

        repeat(trackCount) {
            require(pos + 8 <= bytes.size && bytes.copyOfRange(pos, pos + 4).contentEquals("MTrk".toByteArray())) {
                "MIDI 轨道头损坏"
            }
            val length = u32(pos + 4).toInt()
            val start = pos + 8
            val end = minOf(start + length, bytes.size)
            pos = start + length

            var i = start
            var tick = 0L
            var running = -1

            fun readVlq(): Long {
                var v = 0L
                while (i < end) {
                    val b = bytes[i].toInt() and 0xFF
                    i++
                    v = (v shl 7) or (b and 0x7F).toLong()
                    if (b and 0x80 == 0) break
                }
                return v
            }

            while (i < end) {
                tick += readVlq()
                if (i >= end) break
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
                        val meta = bytes[i].toInt() and 0xFF; i++
                        val len = readVlq().toInt()
                        val payloadStart = i
                        i += len
                        when (meta) {
                            0x51 -> {
                                var tempo = 0L
                                for (k in 0 until len) {
                                    tempo = (tempo shl 8) or (bytes[payloadStart + k].toLong() and 0xFF)
                                }
                                tempos.add(tick to tempo)
                            }
                            0x03, 0x04 -> {
                                val name = String(bytes, payloadStart, len, Charsets.UTF_8).trim()
                                if (name.isNotEmpty()) trackNames.add(name)
                            }
                        }
                        running = -1
                    }
                    status == 0xF0 || status == 0xF7 -> {
                        val len = readVlq().toInt()
                        i += len
                        running = -1
                    }
                    else -> {
                        val hi = status and 0xF0
                        val ch = status and 0x0F
                        val nBytes = if (hi == 0xC0 || hi == 0xD0) 1 else 2
                        val d1 = bytes[i].toInt() and 0xFF
                        val d2 = if (nBytes == 2) bytes[i + 1].toInt() and 0xFF else 0
                        i += nBytes
                        if (hi == 0x90 && d2 > 0) {
                            rawNotes.add(RawNote(tick, ch, d1, d2))
                        } else if (hi == 0xC0 && ch !in programs) {
                            programs[ch] = d1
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
                sec += (tt - prevTick).toDouble() * tempo / 1e6 / division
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
            return segStartSec[ans] + (t - segTick).toDouble() * segTempo / 1e6 / division
        }

        rawNotes.sortWith(
            compareBy<RawNote> { it.tick }.thenBy { it.channel }
                .thenBy { it.midi }.thenBy { it.velocity },
        )
        val durationSec = if (rawNotes.isEmpty()) 0.0 else tickToSec(rawNotes.last().tick)

        val notes = rawNotes.map { raw ->
            val isDrums = raw.channel == 9
            val sound = if (isDrums) Sound.DRUMS else soundForProgram(programs[raw.channel] ?: 0)
            NoteEvent(
                gameTick = 5 + (tickToSec(raw.tick) * 20.0).roundToInt(),
                channel = raw.channel,
                midi = raw.midi,
                velocity = raw.velocity,
                sound = sound,
                volume = volumeFor(raw.velocity),
                pitch = if (isDrums) drumPitch(raw.midi) else pitchFor(sound, raw.midi),
            )
        }.sortedBy { it.gameTick } // 稳定排序，与 Python 参考版同刻顺序一致

        val channels = notes.groupBy { it.channel }.entries.sortedBy { it.key }.map { (ch, list) ->
            ChannelInfo(
                channel = ch,
                program = programs[ch] ?: 0,
                noteCount = list.size,
                minMidi = list.minOf { it.midi },
                maxMidi = list.maxOf { it.midi },
                defaultSound = if (ch == 9) Sound.DRUMS else soundForProgram(programs[ch] ?: 0),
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
