package ci.kz.kotiya.midiplayer

import java.nio.ByteBuffer
// 模块化拆分：自 PlayerEngine.kt 纯搬移，入口与逻辑不变。

/** TinySoundFont 的 JNI 桥，见 app/src/main/cpp/native_synth.cpp。 */
object NativeSynth {
    init {
        System.loadLibrary("midisynth")
    }

    external fun create(path: String, sampleRate: Int): Long
    external fun destroy(handle: Long)
    external fun presetCount(handle: Long): Int
    // 后台触页预热当前曲用到的 preset 采样（encoded = bank<<8 | program）
    external fun prewarm(handle: Long, encodedPresets: IntArray)
    external fun reset(handle: Long)
    external fun setPreset(handle: Long, channel: Int, program: Int, drums: Boolean)
    external fun noteOn(handle: Long, channel: Int, pitch: Int, velocity: Int)
    external fun noteOff(handle: Long, channel: Int, pitch: Int)
    external fun control(handle: Long, channel: Int, controller: Int, value: Int)
    external fun pitchWheel(handle: Long, channel: Int, value: Int)
    external fun soundsOff(handle: Long, channel: Int)
    // buffer 必须是 direct ByteBuffer（native 直接写，零拷贝）
    external fun render(handle: Long, buffer: ByteBuffer, offsetFrames: Int, frames: Int)

    // 多音色混音：多个 TSF 句柄 + 音符盒句柄浮点求和后统一软削波
    external fun renderMix(
        handles: LongArray,
        noteBlockHandle: Long,
        buffer: ByteBuffer,
        offsetFrames: Int,
        frames: Int,
    )
}
