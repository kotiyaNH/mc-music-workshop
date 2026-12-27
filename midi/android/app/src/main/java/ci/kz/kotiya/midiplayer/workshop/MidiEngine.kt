package ci.kz.kotiya.midiplayer.workshop

import kotlin.math.pow
import kotlin.math.round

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
 * 工坊音色/音量/音调口径（解析走 Ui2Workshop
 * parseWorkshopSong，不在此重复一份 SMF 解析）：
 * - 音量 vol = round(0.35 + 0.65 * vel / 127, 2)
 * - 第 10 通道（零基 9）为鼓轨
 */
object MidiEngine {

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

}
