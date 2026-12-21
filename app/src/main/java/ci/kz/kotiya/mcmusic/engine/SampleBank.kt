package ci.kz.kotiya.mcmusic.engine

import android.content.Context
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import java.io.ByteArrayInputStream
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.zip.ZipInputStream

/** 单个乐器采样：单声道 PCM（-1..1），baseMidi = 采样原始音高。 */
class PcmSample(
    val samples: FloatArray,
    val sampleRate: Int,
    val baseMidi: Int,
)

/**
 * 试听音色库：内置 CC0 采样（assets/samples/ 下 wav，VCSL/VSCO2 CE，
 * 出处见 assets/samples/SAMPLES.md），或用户导入的音色包
 * （zip 或多个 ogg/wav，文件名 harp.ogg/bass.ogg/... 自动映射乐器，
 * 存 filesDir/soundpack/，选择持久化在 SharedPreferences）。
 * 不含任何 Mojang 原版采样。
 */
object SampleBank {

    /**
     * 内置采样实测基频对应 MIDI（与 SAMPLES.md 一致）。
     * 注意 bass/guitar/bell/flute 源文件名八度与实际音高差一个八度，
     * 这里用实测值，否则试听整体低八度。
     */
    private val builtinBaseMidi = mapOf(
        "harp" to 65, "bass" to 42, "guitar" to 66, "bell" to 79,
        "flute" to 69, "bd" to 0, "snare" to 0, "hat" to 0,
    )

    val instrumentIds = listOf("harp", "bass", "guitar", "bell", "flute", "bd", "snare", "hat")

    /** 单个采样文件大小上限（内置采样均在 100KB 量级）。 */
    private const val MAX_SAMPLE_BYTES = 32 * 1024 * 1024

    /** 最多读 cap+1 字节：超限返回超限数组由 accept 拒绝，不整段吞入。 */
    private fun readCapped(input: java.io.InputStream, cap: Int): ByteArray {
        val buffer = ByteArray(cap + 1)
        var total = 0
        while (total <= cap) {
            val read = input.read(buffer, total, buffer.size - total)
            if (read < 0) break
            total += read
        }
        return buffer.copyOf(total)
    }

    private const val PREFS = "mc_music_workshop"
    private const val KEY_PACK = "sound_pack" // "builtin" 或 "custom"

    fun selectedPack(context: Context): String =
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            .getString(KEY_PACK, "builtin") ?: "builtin"

    fun selectPack(context: Context, pack: String) {
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            .edit().putString(KEY_PACK, pack).apply()
    }

    private fun customDir(context: Context): File =
        File(context.filesDir, "soundpack").apply { mkdirs() }

    fun hasCustomPack(context: Context): Boolean =
        customDir(context).listFiles()?.any { it.isFile } == true

    /**
     * 导入音色包：单个 zip（内含 harp.ogg 等）或多个 ogg/wav 文件。
     * 返回成功映射的乐器 id 列表。文件原样存入 filesDir/soundpack/<id>.<ext>。
     */
    fun importPack(context: Context, files: List<Pair<String, ByteArray>>): List<String> {
        val dir = customDir(context)
        val mapped = ArrayList<String>()
        fun accept(rawName: String, bytes: ByteArray) {
            val base = rawName.substringAfterLast('/').substringBeforeLast('.').lowercase()
            val ext = rawName.substringAfterLast('.', "").lowercase()
            if (base !in instrumentIds || ext !in listOf("ogg", "wav", "mp3")) return
            // 单个采样上限 32MB：超大文件多半选错了，直接跳过防 OOM。
            if (bytes.isEmpty() || bytes.size > MAX_SAMPLE_BYTES) return
            // 同乐器旧文件先删，避免 ogg/wav 并存歧义
            dir.listFiles()?.filter { it.nameWithoutExtension == base }?.forEach { it.delete() }
            File(dir, "$base.$ext").writeBytes(bytes)
            if (base !in mapped) mapped.add(base)
        }
        for ((name, bytes) in files) {
            if (name.lowercase().endsWith(".zip")) {
                ZipInputStream(ByteArrayInputStream(bytes)).use { zip ->
                    var entry = zip.nextEntry
                    while (entry != null) {
                        if (!entry.isDirectory) {
                            // 先按文件名判断要不要，再读内容：无关的超大条目
                            // （zip 炸弹/选错的整包）不能先整段读进内存。
                            val base = entry.name.substringAfterLast('/')
                                .substringBeforeLast('.').lowercase()
                            val ext = entry.name.substringAfterLast('.', "")
                                .lowercase()
                            if (base in instrumentIds &&
                                ext in listOf("ogg", "wav", "mp3")
                            ) {
                                accept(entry.name, readCapped(zip, MAX_SAMPLE_BYTES))
                            }
                        }
                        entry = zip.nextEntry
                    }
                }
            } else {
                accept(name, bytes)
            }
        }
        if (mapped.isNotEmpty()) selectPack(context, "custom")
        return mapped
    }

    /** 加载当前选择的音色库（后台线程调用）；缺失的乐器回退内置，再缺失走合成。 */
    fun load(context: Context): Map<String, PcmSample> {
        val result = HashMap<String, PcmSample>()
        // 内置 CC0 先垫底
        for (id in instrumentIds) {
            try {
                val bytes = context.assets.open("samples/$id.wav").use { it.readBytes() }
                decodeWav(bytes, builtinBaseMidi[id] ?: 0)?.let { sample -> result[id] = sample }
            } catch (_: Exception) {
                // 内置采样缺失时该乐器走合成，不崩
            }
        }
        if (selectedPack(context) == "custom") {
            val dir = customDir(context)
            for (id in instrumentIds) {
                val file = dir.listFiles()?.firstOrNull { it.nameWithoutExtension == id }
                    ?: continue
                try {
                    val sample = when (file.extension.lowercase()) {
                        "wav" -> decodeWav(file.readBytes(), defaultBaseMidi(id))
                        else -> decodeCompressed(context, file, defaultBaseMidi(id))
                    }
                    if (sample != null) result[id] = sample
                } catch (_: Exception) {
                    // 坏文件跳过，保留内置
                }
            }
        }
        return result
    }

    /** 导入包采样默认基准：与音符盒 playsound pitch=1 的基准一致。 */
    private fun defaultBaseMidi(id: String): Int = when (id) {
        "harp" -> Sound.HARP.base
        "bass" -> Sound.BASS.base
        "guitar" -> Sound.GUITAR.base
        "flute" -> Sound.FLUTE.base
        "bell" -> Sound.BELL.base
        else -> 0
    }

    /** 解析 WAV（PCM 16/8bit、float32，任意声道取均值单声道）。 */
    fun decodeWav(bytes: ByteArray, baseMidi: Int): PcmSample? {
        if (bytes.size < 44) return null
        val buffer = ByteBuffer.wrap(bytes).order(ByteOrder.LITTLE_ENDIAN)
        if (String(bytes, 0, 4, Charsets.US_ASCII) != "RIFF") return null
        var audioFormat = 1
        var channels = 1
        var sampleRate = 44100
        var bitsPerSample = 16
        var dataOffset = -1
        var dataLength = 0
        var pos = 12
        while (pos + 8 <= bytes.size) {
            val chunkId = String(bytes, pos, 4, Charsets.US_ASCII)
            val chunkSize = buffer.getInt(pos + 4)
            when (chunkId) {
                "fmt " -> {
                    if (chunkSize < 16 || pos + 8 + 16 > bytes.size) return null
                    audioFormat = buffer.getShort(pos + 8).toInt()
                    channels = buffer.getShort(pos + 10).toInt().coerceIn(1, 8)
                    sampleRate = buffer.getInt(pos + 12)
                    bitsPerSample = buffer.getShort(pos + 22).toInt()
                }
                "data" -> {
                    dataOffset = pos + 8
                    dataLength = minOf(chunkSize, bytes.size - dataOffset)
                }
            }
            if (chunkSize < 0) break
            pos += 8 + chunkSize + (chunkSize % 2)
        }
        if (dataOffset < 0 || sampleRate !in 4000..192000) return null
        if (bitsPerSample !in listOf(8, 16, 24, 32)) return null
        val bytesPerSample = (bitsPerSample / 8).coerceAtLeast(1)
        val frameSize = bytesPerSample * channels
        // 截断到 5 秒（内置采样最长 1.8 秒）：长 wav 不整段展开成 FloatArray。
        val frames = minOf(dataLength / frameSize, sampleRate * 5)
        if (frames <= 0) return null
        val out = FloatArray(frames)
        for (frame in 0 until frames) {
            var sum = 0f
            for (ch in 0 until channels) {
                val at = dataOffset + frame * frameSize + ch * bytesPerSample
                sum += when {
                    audioFormat == 3 && bitsPerSample == 32 -> buffer.getFloat(at)
                    bitsPerSample == 16 -> buffer.getShort(at) / 32768f
                    bitsPerSample == 8 -> ((bytes[at].toInt() and 0xFF) - 128) / 128f
                    bitsPerSample == 24 -> {
                        val v = (bytes[at].toInt() and 0xFF) or
                            ((bytes[at + 1].toInt() and 0xFF) shl 8) or
                            (bytes[at + 2].toInt() shl 16)
                        v / 8388608f
                    }
                    bitsPerSample == 32 -> buffer.getInt(at) / 2147483648f
                    else -> 0f
                }
            }
            out[frame] = sum / channels
        }
        return PcmSample(out, sampleRate, baseMidi)
    }

    /** ogg/mp3 解码为 PCM（MediaExtractor + MediaCodec，后台线程调用）。 */
    private fun decodeCompressed(context: Context, file: File, baseMidi: Int): PcmSample? {
        val extractor = MediaExtractor()
        extractor.setDataSource(file.absolutePath)
        var trackIndex = -1
        var format: MediaFormat? = null
        for (i in 0 until extractor.trackCount) {
            val candidate = extractor.getTrackFormat(i)
            val mime = candidate.getString(MediaFormat.KEY_MIME) ?: ""
            if (mime.startsWith("audio/")) {
                trackIndex = i
                format = candidate
                break
            }
        }
        if (trackIndex < 0 || format == null) {
            extractor.release()
            return null
        }
        extractor.selectTrack(trackIndex)
        val mime = format.getString(MediaFormat.KEY_MIME) ?: return null
        val codec = MediaCodec.createDecoderByType(mime)
        codec.configure(format, null, null, 0)
        codec.start()
        val pcmChunks = ArrayList<ShortArray>()
        var sampleRate = try {
            format.getInteger(MediaFormat.KEY_SAMPLE_RATE)
        } catch (_: Exception) {
            44100
        }
        var channels = try {
            format.getInteger(MediaFormat.KEY_CHANNEL_COUNT).coerceIn(1, 8)
        } catch (_: Exception) {
            1
        }
        val info = MediaCodec.BufferInfo()
        var inputDone = false
        var outputDone = false
        var guard = 0
        while (!outputDone && guard++ < 10000) {
            if (!inputDone) {
                val inputIndex = codec.dequeueInputBuffer(10000)
                if (inputIndex >= 0) {
                    val inputBuffer = codec.getInputBuffer(inputIndex)
                    val read = if (inputBuffer != null) {
                        extractor.readSampleData(inputBuffer, 0)
                    } else -1
                    if (read < 0) {
                        codec.queueInputBuffer(
                            inputIndex, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM,
                        )
                        inputDone = true
                    } else {
                        codec.queueInputBuffer(
                            inputIndex, 0, read, extractor.sampleTime, 0,
                        )
                        extractor.advance()
                    }
                }
            }
            val outputIndex = codec.dequeueOutputBuffer(info, 10000)
            when {
                outputIndex >= 0 -> {
                    val outputBuffer = codec.getOutputBuffer(outputIndex)
                    if (outputBuffer != null && info.size > 0) {
                        outputBuffer.position(info.offset)
                        outputBuffer.limit(info.offset + info.size)
                        val shorts = ShortArray(info.size / 2)
                        outputBuffer.order(ByteOrder.LITTLE_ENDIAN)
                            .asShortBuffer().get(shorts)
                        pcmChunks.add(shorts)
                    }
                    codec.releaseOutputBuffer(outputIndex, false)
                    if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) {
                        outputDone = true
                    }
                }
                outputIndex == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                    val newFormat = codec.outputFormat
                    sampleRate = newFormat.getInteger(MediaFormat.KEY_SAMPLE_RATE)
                    channels = newFormat.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
                        .coerceAtLeast(1)
                }
            }
        }
        codec.stop()
        codec.release()
        extractor.release()
        val totalShorts = pcmChunks.sumOf { it.size }
        val frames = totalShorts / channels
        if (frames <= 0) return null
        val out = FloatArray(frames)
        var frame = 0
        var channelPos = 0
        var accum = 0f
        for (chunk in pcmChunks) {
            for (value in chunk) {
                accum += value / 32768f
                channelPos++
                if (channelPos == channels) {
                    if (frame < frames) out[frame++] = accum / channels
                    accum = 0f
                    channelPos = 0
                }
            }
        }
        // 截断到 3 秒，避免长采样拖慢试听
        val maxFrames = sampleRate * 3
        val trimmed = if (out.size > maxFrames) out.copyOf(maxFrames) else out
        return PcmSample(trimmed, sampleRate, baseMidi)
    }
}
