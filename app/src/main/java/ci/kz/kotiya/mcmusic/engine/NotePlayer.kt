package ci.kz.kotiya.mcmusic.engine

import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioTrack
import kotlin.concurrent.thread
import kotlin.math.abs
import kotlin.math.exp
import kotlin.math.pow
import kotlin.math.sin
import kotlin.math.sqrt
import kotlin.math.tanh
import kotlin.random.Random

/**
 * 试听：优先用采样库（内置 CC0 / 用户导入音色包）变调播放，
 * 缺失乐器回退正弦+谐波合成模拟。不含 Mojang 采样。
 * 后台线程流式写入 AudioTrack。
 */
class NotePlayer {

    @Volatile
    var isPlaying: Boolean = false
        private set

    @Volatile
    private var stopRequested = false

    /**
     * 播放代次：快速连点播放/拖滑杆重启时，旧线程可能来不及停下；
     * 旧代次的收尾不许把新播放的 isPlaying/onDone 误复位。
     */
    @Volatile
    private var generation = 0

    private var worker: Thread? = null
    private var track: AudioTrack? = null

    /**
     * 从 fromTick（游戏刻）开始播放 events（已按静音/音色过滤）。
     * onTick 每约 50ms 回调当前游戏刻（在播放线程调用，界面需切主线程更新 state）。
     */
    fun play(
        events: List<NoteEvent>,
        fromTick: Int,
        samples: Map<String, PcmSample> = emptyMap(),
        onTick: (Int) -> Unit,
        onDone: () -> Unit,
    ) {
        stop()
        if (events.isEmpty()) {
            onDone()
            return
        }
        stopRequested = false
        isPlaying = true
        val myGeneration = ++generation
        val sorted = events.sortedBy { it.gameTick }
        worker = thread(name = "note-player", isDaemon = true) {
            val sampleRate = 44100
            val minBuffer = AudioTrack.getMinBufferSize(
                sampleRate,
                AudioFormat.CHANNEL_OUT_MONO,
                AudioFormat.ENCODING_PCM_16BIT,
            )
            val audioTrack = AudioTrack.Builder()
                .setAudioAttributes(
                    AudioAttributes.Builder()
                        .setUsage(AudioAttributes.USAGE_MEDIA)
                        .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC)
                        .build(),
                )
                .setAudioFormat(
                    AudioFormat.Builder()
                        .setSampleRate(sampleRate)
                        .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                        .setChannelMask(AudioFormat.CHANNEL_OUT_MONO)
                        .build(),
                )
                .setBufferSizeInBytes(maxOf(minBuffer, sampleRate))
                .setTransferMode(AudioTrack.MODE_STREAM)
                .build()
            track = audioTrack
            try {
                audioTrack.play()
                val endTick = (sorted.lastOrNull()?.gameTick ?: fromTick) + 20
                val chunkSamples = sampleRate / 20 // 50ms = 1 游戏刻
                // 活跃音符：(起始采样, 频率, 音量, 是否鼓, 鼓类型)
                data class Voice(
                    val startSample: Long,
                    val freq: Double,
                    val volume: Double,
                    val drumId: String?,
                    val seed: Int,
                    val sample: PcmSample? = null,
                    val rate: Double = 1.0,
                )
                val voices = ArrayList<Voice>()
                var masterGain = 1.0
                var eventIndex = sorted.indexOfFirst { it.gameTick >= fromTick }
                if (eventIndex < 0) eventIndex = sorted.size
                var currentTick = fromTick
                var samplePos = 0L
                val buffer = ShortArray(chunkSamples)
                while (!stopRequested && currentTick <= endTick) {
                    // 本刻开始的音符加入声部
                    while (eventIndex < sorted.size && sorted[eventIndex].gameTick <= currentTick) {
                        val ev = sorted[eventIndex]
                        if (ev.gameTick >= fromTick) {
                            val drumId = if (ev.sound == Sound.DRUMS) {
                                MidiEngine.drumSoundId(ev.midi)
                            } else null
                            val freq = if (drumId != null) {
                                when (drumId) {
                                    "bd" -> 80.0 * ev.pitch
                                    "snare" -> 180.0 * ev.pitch
                                    else -> 6000.0 * ev.pitch
                                }
                            } else {
                                val midiNote = ev.sound.base + 12.0 * (kotlin.math.ln(ev.pitch) / kotlin.math.ln(2.0))
                                440.0 * 2.0.pow((midiNote - 69.0) / 12.0)
                            }
                            val sampleId = drumId ?: ev.sound.id
                            val pcm = samples[sampleId]
                            val rate = if (pcm == null) 1.0 else if (drumId != null) {
                                ev.pitch
                            } else {
                                val midiNote = ev.sound.base +
                                    12.0 * (kotlin.math.ln(ev.pitch) / kotlin.math.ln(2.0))
                                2.0.pow((midiNote - pcm.baseMidi) / 12.0)
                            }
                            if (voices.size >= 64) voices.removeAt(0)
                            voices.add(
                                Voice(
                                    samplePos, freq, ev.volume, drumId,
                                    ev.gameTick * 31 + ev.midi, pcm, rate,
                                ),
                            )
                        }
                        eventIndex++
                    }
                    // 合成 50ms
                    for (i in 0 until chunkSamples) {
                        val sampleIndex = samplePos + i
                        var sum = 0.0
                        val iterator = voices.iterator()
                        while (iterator.hasNext()) {
                            val voice = iterator.next()
                            val age = (sampleIndex - voice.startSample).toDouble() / sampleRate
                            val pcm = voice.sample
                            if (pcm != null) {
                                val srcPos = age * voice.rate * pcm.sampleRate
                                if (srcPos >= pcm.samples.size - 1) {
                                    iterator.remove()
                                    continue
                                }
                                val idx = srcPos.toInt()
                                val frac = (srcPos - idx).toFloat()
                                val value = pcm.samples[idx] * (1f - frac) +
                                    pcm.samples[idx + 1] * frac
                                sum += value * voice.volume * 0.5
                                continue
                            }
                            if (age > 1.2) {
                                iterator.remove()
                                continue
                            }
                            sum += if (voice.drumId == null) {
                                val decay = exp(-age * 4.0)
                                (sin(2.0 * Math.PI * voice.freq * age) * 0.7 +
                                    sin(4.0 * Math.PI * voice.freq * age) * 0.2) *
                                    decay * voice.volume * 0.22
                            } else if (voice.drumId == "bd") {
                                sin(2.0 * Math.PI * voice.freq * age) *
                                    exp(-age * 18.0) * voice.volume * 0.35
                            } else {
                                val noise = Random(voice.seed + sampleIndex.toInt()).nextDouble(-1.0, 1.0)
                                noise * exp(-age * 30.0) * voice.volume * 0.12
                            }
                        }
                        // 多轨防爆音：按活跃声部数平滑降增益，软膝限幅兜底，禁止硬削波
                        val targetGain = 1.0 / sqrt(maxOf(1.0, voices.size / 2.0))
                        val coef = if (targetGain < masterGain) 0.002 else 0.0002
                        masterGain += (targetGain - masterGain) * coef
                        val x = sum * masterGain
                        val ax = abs(x)
                        val limited = if (ax <= 0.8) x
                            else (if (x < 0) -1.0 else 1.0) * (0.8 + 0.15 * tanh((ax - 0.8) / 0.15))
                        buffer[i] = (limited * 32767).toInt().toShort()
                    }
                    audioTrack.write(buffer, 0, buffer.size)
                    samplePos += chunkSamples
                    currentTick++
                    onTick(currentTick)
                }
            } catch (e: Exception) {
                // 播放中断（设备/权限）静默收尾，界面状态由 onDone 复位
            } finally {
                try {
                    audioTrack.stop()
                } catch (e: Exception) {
                    // ignore
                }
                audioTrack.release()
                if (track === audioTrack) track = null
                if (myGeneration == generation) {
                    isPlaying = false
                    if (!stopRequested) onDone()
                }
            }
        }
    }

    fun stop() {
        stopRequested = true
        generation++
        try {
            track?.pause()
            track?.flush()
        } catch (e: Exception) {
            // ignore
        }
        worker?.join(300)
        worker = null
        isPlaying = false
    }
}
