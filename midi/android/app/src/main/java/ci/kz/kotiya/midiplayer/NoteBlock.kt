package ci.kz.kotiya.midiplayer

import java.nio.ByteBuffer

/** 音色模式：音符盒（默认，自研合成）/ 真实乐器（GeneralUser GS sf2）。 */
enum class SoundMode {
    NOTEBLOCK,
    REAL,
}

/** 音符盒合成引擎 JNI 桥，见 app/src/main/cpp/note_block_synth.h。 */
object NoteBlockSynth {
    init {
        System.loadLibrary("midisynth")
    }

    external fun create(sampleRate: Int): Long
    external fun destroy(handle: Long)
    external fun reset(handle: Long)
    external fun soundsOff(handle: Long, channel: Int)
    external fun noteOff(handle: Long, channel: Int, pitch: Int)
    external fun setPedal(handle: Long, channel: Int, down: Boolean)

    // CC1 调制轮深度 0..1：旋律声部 5.5Hz 颤音（鼓件不颤）
    external fun setModulation(handle: Long, channel: Int, depth: Float)
    // 实时通道增益/声像/弯音：作用于正在响的长音，不只新触发音
    external fun setChannelGain(handle: Long, channel: Int, gain: Float)
    external fun setChannelPan(handle: Long, channel: Int, pan: Float)
    external fun setChannelBend(handle: Long, channel: Int, bendSemitones: Float)
    external fun noteOn(
        handle: Long,
        channel: Int,
        instrument: Int,
        pitch: Int,
        velocity: Int,
        channelGain: Float,
        pan: Float,
        bendSemitones: Float,
    )

    // Kestrel 黑 MIDI 合并专用：gainMultiplier 只乘本声部增益
    // （封顶 8 倍，native 侧钳制），channelGain 仍传未乘的
    // 通道增益，不缩放同通道已有长音。旧 noteOn 签名不变。
    external fun noteOnMerged(
        handle: Long,
        channel: Int,
        instrument: Int,
        pitch: Int,
        velocity: Int,
        channelGain: Float,
        pan: Float,
        bendSemitones: Float,
        gainMultiplier: Float,
    )

    // buffer 必须是 direct ByteBuffer（native 直接写，零拷贝）
    external fun render(handle: Long, buffer: ByteBuffer, offsetFrames: Int, frames: Int)
}

/**
 * GM program → 音符盒乐器映射。
 * 乐器编号与 native note_block_synth.h 的 Instrument 枚举严格一致。
 */
object NoteBlockMapping {
    const val HARP = 0
    const val BELL = 1
    const val PLING = 2
    const val GUITAR = 3
    const val BASS = 4
    const val BIT = 5
    const val FLUTE = 6
    const val CHIME = 7
    const val BANJO = 8
    const val XYLOPHONE = 9
    const val COW_BELL = 10
    const val BD = 11
    const val SNARE = 12
    const val HAT = 13
    const val CLICK = 14

    fun instrumentForProgram(program: Int): Int = when (program.coerceIn(0, 127) / 8) {
        0 -> HARP        // 钢琴 0-7
        1 -> BELL        // 半音打击 8-15
        2 -> PLING       // 风琴 16-23
        3 -> GUITAR      // 吉他 24-31
        4 -> BASS        // 贝斯 32-39
        5 -> HARP        // 弦乐 40-47
        6 -> HARP        // 合奏 48-55
        7 -> BIT         // 铜管 56-63
        8 -> FLUTE       // 簧片 64-71
        9 -> FLUTE       // 吹管 72-79
        10 -> BIT        // 合成主音 80-87
        11 -> PLING      // 合成衬垫 88-95
        12 -> CHIME      // 合成效果 96-103
        13 -> BANJO      // 民族 104-111
        14 -> XYLOPHONE  // 打击乐 112-119
        else -> COW_BELL // 音效 120-127
    }

    fun nameForInstrument(instrument: Int): String = when (instrument) {
        HARP -> "harp"
        BELL -> "bell"
        PLING -> "pling"
        GUITAR -> "guitar"
        BASS -> "bass"
        BIT -> "bit"
        FLUTE -> "flute"
        CHIME -> "chime"
        BANJO -> "banjo"
        XYLOPHONE -> "xylophone"
        COW_BELL -> "cow_bell"
        BD -> "bd"
        SNARE -> "snare"
        HAT -> "hat"
        else -> "click"
    }

    /** 鼓通道按 GM 鼓音高分类：底鼓 / 军鼓 / 踩镲 / 其余 click。 */
    fun drumInstrumentForPitch(pitch: Int): Int = when (pitch) {
        35, 36, 41, 43, 45, 47, 48, 50 -> BD
        38, 40, 37, 39 -> SNARE
        42, 44, 46, 49, 51, 52, 53, 55, 57, 59 -> HAT
        else -> CLICK
    }

    /** 轨道开关页展示，如「大钢琴 → harp」「鼓组 → bd/snare/hat」。 */
    fun mappingLabel(channel: MidiChannelInfo): String =
        if (channel.isDrums) {
            "鼓组 → bd/snare/hat"
        } else {
            "${channel.instrumentName} → " +
                nameForInstrument(instrumentForProgram(channel.program))
        }
}
