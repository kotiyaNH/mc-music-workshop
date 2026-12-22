package ci.kz.kotiya.midiplayer

import android.content.Context
import android.content.Intent
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioTrack
import android.net.Uri
import android.os.Build
import android.os.Process
import android.provider.OpenableColumns
import androidx.core.content.ContextCompat
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.Locale
import java.util.concurrent.Executors
import kotlin.math.roundToInt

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
}

data class Song(
    val id: String,
    val title: String,
    val file: File?,
    val duration: Double,
    val channelCount: Int,
    val noteCount: Int,
) {
    val subtitle: String
        get() = "${formatTime(duration)} · $channelCount 通道 · $noteCount 音符"
}

fun formatTime(seconds: Double): String {
    if (!seconds.isFinite() || seconds < 0) return "0:00"
    val total = seconds.roundToInt()
    return String.format(Locale.US, "%d:%02d", total / 60, total % 60)
}

/** 曲库：导入文件存 filesDir/MIDIPlayer。 */
class LibraryStore(private val appContext: Context) {
    companion object {
        private const val MAX_MIDI_BYTES = 64L * 1024 * 1024
    }

    private val _songs = MutableStateFlow<List<Song>>(emptyList())
    val songs: StateFlow<List<Song>> = _songs.asStateFlow()
    // 曲库扫描要逐个解析文件，绝不在主线程做（启动/删除时卡一下的来源之一）
    private val ioScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    private val directory: File
        get() {
            val dir = File(appContext.filesDir, "MIDIPlayer")
            if (!dir.exists()) dir.mkdirs()
            return dir
        }

    init {
        ioScope.launch { reload() }
    }

    fun reload() {
        val result = mutableListOf<Song>()
        val files = directory.listFiles()
            ?.filter { it.extension.lowercase() in listOf("mid", "midi") }
            ?.sortedByDescending { it.lastModified() }
            ?: emptyList()
        for (file in files) {
            makeSong(file = file)?.let { result.add(it) }
        }
        _songs.value = result
        // 清掉已不存在曲目的收藏/最近/断点残留（旧版本残留 id 等）
        PlaybackMemory.pruneUnknown(result.map { it.id }.toSet())
    }

    private fun makeSong(file: File): Song? {
        return try {
            val parsed = ParsedMidi.parse(file.readBytes())
            Song(
                id = file.absolutePath,
                title = file.nameWithoutExtension,
                file = file,
                duration = parsed.duration,
                channelCount = parsed.channels.size,
                noteCount = parsed.notes.size,
            )
        } catch (_: Exception) {
            null
        }
    }

    /** 导入一个 MIDI（外部 App 打开），先验证再入库。 */
    fun importFromUri(uri: Uri): Song {
        // 限读 64MB：超大/伪装文件整份 readBytes 会 OOM 崩溃
        val data = appContext.contentResolver.openInputStream(uri)?.use { input ->
            val out = java.io.ByteArrayOutputStream()
            val buffer = ByteArray(64 * 1024)
            while (true) {
                val read = input.read(buffer)
                if (read < 0) break
                out.write(buffer, 0, read)
                if (out.size() > MAX_MIDI_BYTES) {
                    throw MidiParseException("文件太大了（超过 64MB），不是正常的 MIDI")
                }
            }
            out.toByteArray()
        } ?: throw MidiParseException("读不到这个文件，重新选一次试试")
        val name = queryDisplayName(uri) ?: uri.lastPathSegment ?: "未命名.mid"
        return importBytes(data, name)
    }

    /** 导入一个 MIDI（自研 Windows 文件选择器选中的本地文件）。 */
    fun importFromFile(file: File): Song {
        if (!file.isFile) throw MidiParseException("文件不存在：${file.name}")
        if (file.length() > MAX_MIDI_BYTES) {
            throw MidiParseException("文件太大了（超过 64MB），不是正常的 MIDI")
        }
        return importBytes(file.readBytes(), file.name)
    }

    private fun importBytes(data: ByteArray, rawName: String): Song {
        ParsedMidi.parse(data)
        // 内容去重：重复导入直接返回已有曲目，不再堆「名字 2.mid」副本
        val hash = contentHash(data)
        for (song in _songs.value) {
            val file = song.file ?: continue
            // 先比大小再算哈希：大小不同内容必不同，
            // 避免每次导入把整个曲库读一遍
            if (file.isFile && file.length() == data.size.toLong() &&
                contentHash(file.readBytes()) == hash
            ) {
                return song
            }
        }
        var name = rawName
        name = name.substringAfterLast('/').ifBlank { "未命名.mid" }
        if (name.substringAfterLast('.', "").lowercase() !in listOf("mid", "midi")) {
            name += ".mid"
        }
        var dest = File(directory, name)
        var counter = 2
        while (dest.exists()) {
            val base = name.substringBeforeLast('.')
            val ext = name.substringAfterLast('.')
            dest = File(directory, "$base $counter.$ext")
            counter += 1
        }
        // 先写临时文件再改名：存储满/中断不留半成品污染曲库
        val tmp = File(directory, dest.name + ".importing")
        try {
            tmp.writeBytes(data)
            if (!tmp.renameTo(dest)) {
                tmp.copyTo(dest, overwrite = true)
                tmp.delete()
            }
        } catch (e: Exception) {
            tmp.delete()
            dest.delete()
            throw MidiParseException(
                "导入失败：${e.message ?: "存储空间不足或写入出错"}"
            )
        }
        reload()
        return _songs.value.firstOrNull { it.file == dest }
            ?: throw MidiParseException("导入失败，请重试")
    }

    private fun queryDisplayName(uri: Uri): String? {
        return try {
            appContext.contentResolver
                .query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
                ?.use { cursor ->
                    if (cursor.moveToFirst()) {
                        val index = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                        if (index >= 0) cursor.getString(index) else null
                    } else {
                        null
                    }
                }
        } catch (_: Exception) {
            null
        }
    }

    private fun contentHash(data: ByteArray): String =
        java.security.MessageDigest.getInstance("SHA-256")
            .digest(data).joinToString("") { "%02x".format(it) }

    fun delete(song: Song) {
        val file = song.file ?: return
        PlaybackMemory.clear(song.id)
        ioScope.launch {
            file.delete()
            reload()
        }
    }
}

/** 播放顺序：列表循环 / 单曲循环 / 随机播放。 */
enum class RepeatMode { LIST, ONE, SHUFFLE }

data class PlayerState(
    val currentSong: Song? = null,
    val parsed: ParsedMidi? = null,
    val isPlaying: Boolean = false,
    val isPreparing: Boolean = false,
    // 注意：播放进度不在这里。进度高频变化，塞进全局状态会让整屏
    // （曲库+播放页）每 0.1 秒重组一次，是卡顿主因之一。
    // 进度走 PlayerEngine.positionFlow / positionNow()，只有叶子组件订阅。
    val duration: Double = 0.0,
    val rate: Float = 1.0f,
    val repeatMode: RepeatMode = RepeatMode.LIST,
    /** 移调半音数 -12..12（鼓轨不移）。 */
    val transpose: Int = 0,
    /** 主音量 0..1。 */
    val masterVolume: Float = 1f,
    /** AB 循环区间（秒），null 表示未设。 */
    val abStart: Double? = null,
    val abEnd: Double? = null,
    /** 睡眠定时剩余分钟（向上取整显示），null = 未开。 */
    val sleepMinutes: Int? = null,
    /** 练习提速：AB 循环每跳一圈倍速 +0.05，上限 1.5。 */
    val practiceSpeedUp: Boolean = false,
    val mutedChannels: Set<Int> = emptySet(),
    val soloChannels: Set<Int> = emptySet(),
    // 每轨用户音量乘子 0..1（混音台滑杆），缺省 1
    val channelUserVolumes: Map<Int, Float> = emptyMap(),
    // 每轨用户声像偏移 -1..1（混音台 Pan，叠加在曲目 CC10 之上），缺省 0
    val channelUserPans: Map<Int, Float> = emptyMap(),
    val soundMode: SoundMode = SoundMode.NOTEBLOCK,
    // 当前选用的音色库（真实乐器模式生效）与加载中标记
    val soundFontId: String = SoundFontStore.BUILTIN_ID,
    val soundFontName: String = "GeneralUser GS（内置）",
    val soundFontLoading: Boolean = false,
    val errorMessage: String? = null,
)

/**
 * 播放引擎（单例，Activity 与前台服务共用）。
 *
 * 发声：GeneralUser GS sf2 + TinySoundFont 渲染 PCM，AudioTrack 流式播放；
 * 本类按解析出的事件表调度 note/program/CC/pitch bend，采样级分段渲染。
 * 所有控制操作串行化到单线程 executor，渲染在独立线程，避免竞态。
 */
object PlayerEngine {
    private const val SAMPLE_RATE = 44100
    // 2048 帧 ≈ 46ms/块：块太小则 JNI/write 调用频繁且抗抖动差
    private const val CHUNK_FRAMES = 2048
    private const val TAIL_SECONDS = 0.8
    private const val SOUNDFONT_ASSET = "GeneralUser-GS.sf2"
    private const val SOUNDFONT_BYTES = 32_319_396L
    private const val PREFS_NAME = "midi_player"
    private const val PREF_SOUND_MODE = "sound_mode"
    private const val PREF_SOUNDFONT = "soundfont_id"
    private const val PREF_TRANSPOSE = "transpose"
    private const val PREF_MASTER_VOLUME = "master_volume"
    private const val PREF_REPEAT_MODE = "repeat_mode"
    private const val PREF_PRACTICE = "practice_speed_up"
    val speeds = listOf(0.5f, 0.75f, 1.0f, 1.25f, 1.5f)

    private val _state = MutableStateFlow(PlayerState())
    val state: StateFlow<PlayerState> = _state.asStateFlow()

    // 低频进度（约 4 次/秒）：给进度条/时间文字/迷你播放器等叶子组件，
    // 不触发整屏重组。卷帘用 positionNow() + 帧时钟插值，更顺滑。
    private val _positionFlow = MutableStateFlow(0.0)
    val positionFlow: StateFlow<Double> = _positionFlow.asStateFlow()

    // 进度锚点：渲染线程每块更新，UI 侧按墙钟插值推算当前进度
    @Volatile private var anchorPosition: Double = 0.0
    @Volatile private var anchorNanos: Long = 0L
    @Volatile private var anchorPlaying: Boolean = false

    /** 当前播放进度（秒），UI 帧时钟调用，不走 StateFlow。 */
    fun positionNow(): Double {
        if (!anchorPlaying) return lastPosition
        val elapsed = (System.nanoTime() - anchorNanos) / 1_000_000_000.0
        val duration = _state.value.duration
        val pos = anchorPosition + elapsed * rate.toDouble()
        return if (duration > 0) pos.coerceIn(0.0, duration) else maxOf(0.0, pos)
    }

    private fun setAnchor(position: Double, playing: Boolean) {
        anchorPosition = position
        anchorNanos = System.nanoTime()
        anchorPlaying = playing
        lastPosition = position
        _positionFlow.value = position
    }

    private lateinit var appContext: Context
    private val controlExecutor = Executors.newSingleThreadExecutor { runnable ->
        Thread(runnable, "midi-control").apply { isDaemon = true }
    }

    @Volatile
    private var playlist: List<Song> = emptyList()

    @Volatile
    private var mutedChannels: Set<Int> = emptySet()

    @Volatile
    private var soloChannels: Set<Int> = emptySet()

    // 每轨用户音量乘子（混音台），渲染线程读、控制线程写
    private val userVolumes = FloatArray(16) { 1f }
    // 滑杆拖动高频回调合并：任务执行时读最新值，已排队就不重复排
    private val masterVolumeScheduled =
        java.util.concurrent.atomic.AtomicBoolean(false)
    private val channelVolumeScheduled =
        Array(16) { java.util.concurrent.atomic.AtomicBoolean(false) }
    // 每轨用户声像偏移 -1..1（混音台 Pan），渲染/控制线程读、UI 写
    private val userPans = FloatArray(16)
    private val channelPanScheduled =
        Array(16) { java.util.concurrent.atomic.AtomicBoolean(false) }

    /** 通道当前是否出声：未静音，且（无 solo 或在 solo 集合内）。 */
    private fun isAudible(channel: Int): Boolean =
        channel !in mutedChannels &&
            (soloChannels.isEmpty() || channel in soloChannels)

    @Volatile
    private var rate: Float = 1.0f

    @Volatile
    private var repeatMode: RepeatMode = RepeatMode.LIST

    @Volatile
    private var transpose: Int = 0

    @Volatile
    private var masterVolume: Float = 1f

    @Volatile
    private var abStart: Double? = null

    @Volatile
    private var abEnd: Double? = null

    /** 睡眠定时剩余秒（只在渲染播放时递减），null = 未开。 */
    @Volatile
    private var sleepRemaining: Double? = null

    @Volatile
    private var practiceSpeedUp: Boolean = false

    @Volatile
    private var generation: Int = 0

    @Volatile
    private var lastPosition: Double = 0.0

    private var synthHandle: Long = 0L
    // synthHandle 当前加载的是哪个音色库（与选用不一致时需重载）
    private var loadedFontId: String? = null
    private var noteBlockHandle: Long = 0L

    private lateinit var soundFontStore: SoundFontStore
    @Volatile
    private var selectedFont: SoundFontEntry? = null
    // 预热单线程池；destroy 旧合成器前必须等预热结束（native 不持锁触页）
    private val prewarmExecutor = Executors.newSingleThreadExecutor { runnable ->
        Thread(runnable, "midi-prewarm").apply { isDaemon = true }
    }
    @Volatile
    private var prewarmFuture: java.util.concurrent.Future<*>? = null

    @Volatile
    private var soundMode: SoundMode = SoundMode.NOTEBLOCK

    // 通道状态跟踪（音符盒模式发声与静音恢复共用；渲染线程写、控制线程读）
    private val channelPrograms = IntArray(16)
    private val channelVolumes = FloatArray(16) { 100f / 127f }
    private val channelExpressions = FloatArray(16) { 1f }
    private val channelPans = FloatArray(16)
    private val channelBends = FloatArray(16)
    private val channelPedals = BooleanArray(16)
    private var renderThread: Thread? = null
    // 当前渲染线程的 AudioTrack：停播时 pause+flush 清掉已排队音频，
    // 否则暂停/seek 后旧尾巴（约 140ms 缓冲）与新段叠加重复，
    // 且阻塞中的 write 不返回会让旧线程与新线程同时出声
    @Volatile private var currentTrack: AudioTrack? = null
    // native 合成器非线程安全：播放中控制线程的静音/音量/移调/试听
    // 等突变排队到渲染线程在块间执行，避免与 render 并发进 native
    // （闪退/声音错乱根因之一）；未播放时直接在控制线程执行。
    private val synthOps =
        java.util.concurrent.ConcurrentLinkedQueue<() -> Unit>()

    private fun postSynthOp(op: () -> Unit) {
        if (_state.value.isPlaying) {
            synthOps.add(op)
            // 封顶防堆积：渲染线程异常停滞时滑杆高频操作不无限涨内存，
            // 只保留最新一批（旧操作已被新值覆盖）
            while (synthOps.size > 256) synthOps.poll()
        } else {
            op()
        }
    }

    private fun drainSynthOps() {
        while (true) {
            val op = synthOps.poll() ?: break
            try {
                op()
            } catch (_: Exception) {
                // 单个控制操作失败不拖垮渲染线程
            }
        }
    }
    private var audioFocusRequest: AudioFocusRequest? = null
    private var resumeOnFocusGain = false

    fun init(context: Context) {
        if (!::appContext.isInitialized) {
            appContext = context.applicationContext
            PlaybackMemory.init(appContext)
            val prefs = appContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            val saved = prefs.getString(PREF_SOUND_MODE, SoundMode.NOTEBLOCK.name)
            soundMode = if (saved == SoundMode.REAL.name) {
                SoundMode.REAL
            } else {
                SoundMode.NOTEBLOCK
            }
            transpose = prefs.getInt(PREF_TRANSPOSE, 0).coerceIn(-12, 12)
            masterVolume = prefs.getFloat(PREF_MASTER_VOLUME, 1f).coerceIn(0f, 1f)
            repeatMode = try {
                RepeatMode.valueOf(
                    prefs.getString(PREF_REPEAT_MODE, RepeatMode.LIST.name)
                        ?: RepeatMode.LIST.name
                )
            } catch (_: Exception) {
                RepeatMode.LIST
            }
            practiceSpeedUp = prefs.getBoolean(PREF_PRACTICE, false)
            _state.update {
                it.copy(
                    soundMode = soundMode,
                    transpose = transpose,
                    masterVolume = masterVolume,
                    repeatMode = repeatMode,
                    practiceSpeedUp = practiceSpeedUp,
                )
            }
            soundFontStore = SoundFontStore(appContext)
            val savedFontId = prefs.getString(
                PREF_SOUNDFONT, SoundFontStore.BUILTIN_ID
            )
            // 列表异步扫描，先按 id 占位；文件不存在时加载阶段回退内置
            selectedFont = soundFontStore.entryForSavedId(savedFontId)
            _state.update {
                it.copy(
                    soundFontId = selectedFont!!.id,
                    soundFontName = selectedFont!!.name,
                )
            }
            // 内置音色库后台预提取，首次切真实乐器不用等 32MB 拷贝
            Thread({
                try {
                    extractBuiltinLocked()
                } catch (_: Exception) {
                }
            }, "midi-sf-extract").apply { isDaemon = true }.start()
        }
    }

    /** 音色库管理（列表/导入进度），UI 订阅用。 */
    fun soundFonts(): SoundFontStore = soundFontStore

    /** 切换音色（音符盒/真实乐器），保持播放位置与状态，选择持久化。 */
    fun setSoundMode(mode: SoundMode) {
        if (mode == soundMode) return
        soundMode = mode
        _state.update { it.copy(soundMode = mode) }
        if (::appContext.isInitialized) {
            appContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                .edit().putString(PREF_SOUND_MODE, mode.name).apply()
        }
        controlExecutor.execute {
            val wasPlaying = _state.value.isPlaying
            if (wasPlaying) {
                stopRenderThreadLocked()
                _state.update { it.copy(isPlaying = false) }
                startLocked(fromPosition = lastPosition)
            }
        }
    }

    fun setPlaylist(songs: List<Song>) {
        playlist = songs
    }

    fun clearError() {
        _state.update { it.copy(errorMessage = null) }
    }

    private fun reportError(message: String) {
        _state.update { it.copy(errorMessage = message, isPreparing = false) }
    }

    // MARK: - 对外控制（全部进串行队列）

    fun load(song: Song, autoplay: Boolean) {
        controlExecutor.execute {
            // 切歌前存上一首断点
            val prev = _state.value.currentSong
            if (prev != null && prev.id != song.id) {
                PlaybackMemory.saveResume(
                    prev.id, positionNow(), _state.value.duration,
                )
            }
            stopRenderThreadLocked()
            try {
                val data = song.file?.readBytes()
                    ?: throw MidiParseException("这不是有效的 MIDI 文件")
                val parsed = ParsedMidi.parse(data)
                mutedChannels = emptySet()
                soloChannels = emptySet()
                userVolumes.fill(1f)
                userPans.fill(0f)
                abStart = null
                abEnd = null
                // 断点续播 + 最近播放
                val startAt = PlaybackMemory.resumePosition(
                    song.id, parsed.duration,
                )
                PlaybackMemory.recordPlayed(song.id)
                lastPosition = startAt
                setAnchor(startAt, playing = false)
                _state.update {
                    it.copy(
                        currentSong = song,
                        parsed = parsed,
                        isPlaying = false,
                        duration = parsed.duration,
                        mutedChannels = emptySet(),
                        soloChannels = emptySet(),
                        channelUserVolumes = emptyMap(),
                        channelUserPans = emptyMap(),
                        abStart = null,
                        abEnd = null,
                        errorMessage = null,
                    )
                }
                if (autoplay) startLocked(fromPosition = startAt)
            } catch (e: Exception) {
                reportError("打开失败：${e.message ?: "未知错误"}")
            }
        }
    }

    fun play() {
        controlExecutor.execute {
            val current = _state.value
            if (current.currentSong == null || current.isPlaying) return@execute
            val from = if (current.duration > 0 &&
                lastPosition >= current.duration - 0.1
            ) {
                0.0
            } else {
                lastPosition
            }
            startLocked(fromPosition = from)
        }
    }

    fun pause() {
        controlExecutor.execute { pauseLocked() }
    }

    fun togglePlay() {
        // 在串行队列里判断：界面/通知/耳机快速连点时，
        // 旧版在队列外读状态会两次都判成同一方向（重复播放/暂停失效）
        controlExecutor.execute {
            if (_state.value.isPlaying) {
                pauseLocked()
            } else {
                val current = _state.value
                if (current.currentSong == null) return@execute
                val from = if (current.duration > 0 &&
                    lastPosition >= current.duration - 0.1
                ) {
                    0.0
                } else {
                    lastPosition
                }
                startLocked(fromPosition = from)
            }
        }
    }

    // seek 合并：标尺/lane/卷帘拖动每秒发几十次 seek，每次都停/启
    // 渲染线程；只保留最新目标，队列里积压的中间位置直接丢弃
    private val pendingSeek =
        java.util.concurrent.atomic.AtomicReference<Double?>(null)
    private val seekScheduled =
        java.util.concurrent.atomic.AtomicBoolean(false)

    fun seekTo(time: Double) {
        pendingSeek.set(time)
        if (!seekScheduled.compareAndSet(false, true)) return
        controlExecutor.execute {
            try {
                while (true) {
                    val next = pendingSeek.getAndSet(null) ?: break
                    val current = _state.value
                    if (current.currentSong == null) continue
                    val target = next.coerceIn(
                        0.0, maxOf(0.0, current.duration - 0.05)
                    )
                    val wasPlaying = current.isPlaying
                    current.currentSong?.let {
                        PlaybackMemory.saveResume(
                            it.id, target, current.duration,
                        )
                    }
                    stopRenderThreadLocked()
                    setAnchor(target, playing = false)
                    _state.update { it.copy(isPlaying = false) }
                    if (wasPlaying) {
                        startLocked(fromPosition = target)
                        // 播放中 seek 状态对象可能不变，锁屏进度要主动刷
                        PlaybackService.refresh(appContext)
                    } else if (::appContext.isInitialized) {
                        // 暂停中 seek 状态对象不变，服务观察者不会同步，
                        // 锁屏/通知进度会停在旧位置，主动刷新一次
                        PlaybackService.refresh(appContext)
                    }
                }
            } finally {
                seekScheduled.set(false)
                pendingSeek.get()?.let { seekTo(it) }
            }
        }
    }

    fun cycleSpeed() {
        // 非档位倍速（练习提速后）跳到下一个更高档位，最高档回最低档
        // 先按旧倍速结算当前进度再换倍速，锚点插值才不断跳
        val settled = positionNow()
        rate = speeds.firstOrNull { it > rate + 0.001f } ?: speeds[0]
        if (anchorPlaying) setAnchor(settled, playing = true)
        _state.update { it.copy(rate = rate) }
        PlaybackService.refresh(appContext)
    }

    /** 停止：暂停并回到开头（保留当前曲目）。 */
    fun stop() {
        controlExecutor.execute {
            stopRenderThreadLocked()
            _state.value.currentSong?.let {
                PlaybackMemory.saveResume(it.id, 0.0, _state.value.duration)
            }
            setAnchor(0.0, playing = false)
            _state.update { it.copy(isPlaying = false) }
            PlaybackService.refresh(appContext)
        }
    }

    fun setSpeed(newRate: Float) {
        if (newRate < 0.5f || newRate > 1.5f) return
        val settled = positionNow()
        rate = newRate
        if (anchorPlaying) setAnchor(settled, playing = true)
        _state.update { it.copy(rate = rate) }
        PlaybackService.refresh(appContext)
    }

    /** 睡眠定时：minutes 为 null 关闭；到时暂停并保留断点。 */
    fun setSleepTimer(minutes: Int?) {
        sleepRemaining = minutes?.let { it * 60.0 }
        _state.update { it.copy(sleepMinutes = minutes) }
    }

    fun setPracticeSpeedUp(enabled: Boolean) {
        practiceSpeedUp = enabled
        _state.update { it.copy(practiceSpeedUp = enabled) }
        if (::appContext.isInitialized) {
            appContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                .edit().putBoolean(PREF_PRACTICE, enabled).apply()
        }
    }

    /** 循环三态切换：列表 → 单曲 → 随机 → 列表，持久化。 */
    fun cycleRepeatMode() {
        repeatMode = when (repeatMode) {
            RepeatMode.LIST -> RepeatMode.ONE
            RepeatMode.ONE -> RepeatMode.SHUFFLE
            RepeatMode.SHUFFLE -> RepeatMode.LIST
        }
        _state.update { it.copy(repeatMode = repeatMode) }
        if (::appContext.isInitialized) {
            appContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                .edit().putString(PREF_REPEAT_MODE, repeatMode.name).apply()
        }
    }

    /** 直接指定播放顺序（菜单用），持久化。 */
    fun setRepeatMode(mode: RepeatMode) {
        repeatMode = mode
        _state.update { it.copy(repeatMode = mode) }
        if (::appContext.isInitialized) {
            appContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                .edit().putString(PREF_REPEAT_MODE, mode.name).apply()
        }
    }

    /** 全部取消静音与独奏（音轨菜单用），恢复出声的通道补触发长音。 */
    fun clearMuteSolo() {
        controlExecutor.execute {
            val before = (0 until 16).map { isAudible(it) }
            mutedChannels = emptySet()
            soloChannels = emptySet()
            _state.update {
                it.copy(mutedChannels = emptySet(), soloChannels = emptySet())
            }
            for (ch in 0 until 16) {
                refreshChannelAudibility(ch, before[ch])
            }
        }
    }

    /**
     * 钢琴卷帘琴键试听：用当前音色在指定通道触发一个音。
     * 播放中直接混进当前合成器（不改通道乐器）；未播放时临时渲染
     * 约 0.9 秒 PCM 播出。全部走 control 串行队列，与播放控制不竞态。
     */
    fun previewNote(channel: Int, program: Int, pitch: Int) {
        val ch = channel.coerceIn(0, 15)
        val notePitch = pitch.coerceIn(0, 127)
        controlExecutor.execute {
            try {
                if (soundMode == SoundMode.REAL) {
                    ensureSynthLocked()
                } else {
                    ensureNoteBlockLocked()
                    channelPrograms[ch] = program.coerceIn(0, 127)
                }
                if (_state.value.isPlaying) {
                    // 播放中试听的 native 调用排队到渲染线程，不并发
                    postSynthOp {
                    // 试听走空闲通道：旧版同通道同音高叠加双声部，
                    // 且 600ms 后的 noteOff 会掐掉正在播的原音
                    val used = _state.value.parsed?.channels
                        ?.map { it.channel }?.toSet().orEmpty()
                    val spare = (15 downTo 0).firstOrNull {
                        it != 9 && it !in used
                    } ?: ch
                    if (soundMode == SoundMode.REAL && synthHandle != 0L) {
                        if (spare != ch) {
                            NativeSynth.setPreset(
                                synthHandle, spare,
                                program.coerceIn(0, 127), false,
                            )
                            NativeSynth.control(
                                synthHandle, spare, 7,
                                scaledVolumeValue(spare, 100),
                            )
                            NativeSynth.control(synthHandle, spare, 11, 127)
                        }
                        NativeSynth.noteOn(
                            synthHandle, spare,
                            shiftedPitch(spare, notePitch), 100,
                        )
                        val handle = synthHandle
                        val offPitch = shiftedPitch(spare, notePitch)
                        Thread({
                            try {
                                Thread.sleep(600)
                            } catch (_: Exception) {
                            }
                            controlExecutor.execute {
                                postSynthOp {
                                    if (synthHandle == handle && handle != 0L) {
                                        NativeSynth.noteOff(
                                            handle, spare, offPitch,
                                        )
                                    }
                                }
                            }
                        }, "midi-preview-off").apply { isDaemon = true }.start()
                    } else if (soundMode == SoundMode.NOTEBLOCK) {
                        channelPrograms[spare] = program.coerceIn(0, 127)
                        noteBlockNoteOn(spare, notePitch, 100)
                        val handle = noteBlockHandle
                        Thread({
                            try {
                                Thread.sleep(600)
                            } catch (_: Exception) {
                            }
                            controlExecutor.execute {
                                postSynthOp {
                                    if (noteBlockHandle == handle &&
                                        handle != 0L
                                    ) {
                                        NoteBlockSynth.noteOff(
                                            handle, spare,
                                            shiftedPitch(spare, notePitch),
                                        )
                                    }
                                }
                            }
                        }, "midi-preview-off").apply { isDaemon = true }.start()
                    }
                    }
                    return@execute
                }
                if (soundMode == SoundMode.REAL && synthHandle != 0L) {
                    NativeSynth.setPreset(
                        synthHandle, ch, program.coerceIn(0, 127), ch == 9,
                    )
                    val raw = (channelVolumes[ch] * 127f).roundToInt()
                    NativeSynth.control(
                        synthHandle, ch, 7, scaledVolumeValue(ch, raw),
                    )
                }
                val minBuffer = AudioTrack.getMinBufferSize(
                    SAMPLE_RATE,
                    AudioFormat.CHANNEL_OUT_STEREO,
                    AudioFormat.ENCODING_PCM_16BIT,
                )
                val track = AudioTrack.Builder()
                    .setAudioAttributes(
                        AudioAttributes.Builder()
                            .setUsage(AudioAttributes.USAGE_MEDIA)
                            .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC)
                            .build()
                    )
                    .setAudioFormat(
                        AudioFormat.Builder()
                            .setSampleRate(SAMPLE_RATE)
                            .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                            .setChannelMask(AudioFormat.CHANNEL_OUT_STEREO)
                            .build()
                    )
                    .setBufferSizeInBytes(maxOf(minBuffer * 2, 24_576))
                    .setTransferMode(AudioTrack.MODE_STREAM)
                    .build()
                try {
                    val buffer = ByteBuffer.allocateDirect(CHUNK_FRAMES * 2 * 2)
                        .order(ByteOrder.nativeOrder())
                    if (soundMode == SoundMode.REAL && synthHandle != 0L) {
                        NativeSynth.noteOn(
                            synthHandle, ch,
                            shiftedPitch(ch, notePitch), 100,
                        )
                    } else if (soundMode == SoundMode.NOTEBLOCK) {
                        noteBlockNoteOn(ch, notePitch, 100)
                    }
                    track.play()
                    val totalChunks = 20
                    for (chunk in 0 until totalChunks) {
                        if (chunk == 12) {
                            // 两模式都要 noteOff：音符盒长音不释放会
                            // 一直保持 sustain，反复试听声部叠加越来越响
                            if (soundMode == SoundMode.REAL &&
                                synthHandle != 0L
                            ) {
                                NativeSynth.noteOff(
                                    synthHandle, ch,
                                    shiftedPitch(ch, notePitch),
                                )
                            } else if (soundMode == SoundMode.NOTEBLOCK &&
                                noteBlockHandle != 0L
                            ) {
                                NoteBlockSynth.noteOff(
                                    noteBlockHandle, ch,
                                    shiftedPitch(ch, notePitch),
                                )
                            }
                        }
                        renderChunk(soundMode, buffer, 0, CHUNK_FRAMES)
                        buffer.clear()
                        var written = 0
                        while (written < CHUNK_FRAMES * 4) {
                            val result = track.write(
                                buffer, CHUNK_FRAMES * 4 - written,
                                AudioTrack.WRITE_BLOCKING,
                            )
                            if (result < 0) break
                            written += result
                        }
                    }
                } finally {
                    try {
                        track.pause()
                        track.flush()
                    } catch (_: Exception) {
                    }
                    track.release()
                }
            } catch (e: Exception) {
                reportError("试听失败：${e.message ?: "未知错误"}")
            }
        }
    }

    /**
     * 移调 ±12 半音（鼓轨不移），播放中可调：先停掉旧音高正在响的音
     * 防粘音，再按新音高补触发当前长音。持久化。
     */
    fun setTranspose(semitones: Int) {
        val clamped = semitones.coerceIn(-12, 12)
        if (clamped == transpose) return
        transpose = clamped
        _state.update { it.copy(transpose = clamped) }
        if (::appContext.isInitialized) {
            appContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                .edit().putInt(PREF_TRANSPOSE, clamped).apply()
        }
        controlExecutor.execute {
            val position = lastPosition
            postSynthOp {
            for (channel in 0 until 16) {
                if (channel == 9) continue
                if (synthHandle != 0L) NativeSynth.soundsOff(synthHandle, channel)
                if (noteBlockHandle != 0L) {
                    NoteBlockSynth.soundsOff(noteBlockHandle, channel)
                }
            }
            val parsed = _state.value.parsed
            if (_state.value.isPlaying && parsed != null) {
                for (note in parsed.activeNotesAt(position)) {
                    if (!isAudible(note.channel)) continue
                    if (soundMode == SoundMode.REAL && synthHandle != 0L) {
                        NativeSynth.noteOn(
                            synthHandle, note.channel,
                            shiftedPitch(note.channel, note.pitch), note.velocity,
                        )
                    } else if (soundMode == SoundMode.NOTEBLOCK) {
                        noteBlockNoteOn(note.channel, note.pitch, note.velocity)
                    }
                }
            }
            }
        }
    }

    /** 主音量 0..1：真实乐器缩放 CC7 立即生效，音符盒作用于新触发的音。 */
    fun setMasterVolume(volume: Float) {
        val clamped = volume.coerceIn(0f, 1f)
        masterVolume = clamped
        _state.update { it.copy(masterVolume = clamped) }
        if (::appContext.isInitialized) {
            appContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                .edit().putFloat(PREF_MASTER_VOLUME, clamped).apply()
        }
        if (!masterVolumeScheduled.compareAndSet(false, true)) return
        controlExecutor.execute {
            masterVolumeScheduled.set(false)
            postSynthOp {
                if (soundMode == SoundMode.REAL && synthHandle != 0L) {
                    for (channel in 0 until 16) {
                        val raw = (channelVolumes[channel] * 127f).roundToInt()
                        NativeSynth.control(
                            synthHandle, channel, 7,
                            scaledVolumeValue(channel, raw),
                        )
                    }
                } else if (noteBlockHandle != 0L) {
                    // 音符盒长音也要立即跟主音量（旧版只作用于新触发音）
                    for (channel in 0 until 16) {
                        NoteBlockSynth.setChannelGain(
                            noteBlockHandle, channel,
                            effectiveNoteBlockGain(channel),
                        )
                    }
                }
            }
        }
    }

    /** AB 循环：以当前进度设 A 点（清掉已设的 B 若 B<=A）。 */
    fun setAbStart() {
        val pos = positionNow()
        abStart = pos
        if (abEnd != null && abEnd!! <= pos) abEnd = null
        _state.update { it.copy(abStart = abStart, abEnd = abEnd) }
    }

    /** AB 循环：以当前进度设 B 点（须大于 A，否则忽略）。 */
    fun setAbEnd() {
        val pos = positionNow()
        val start = abStart
        if (start == null || pos <= start + 0.2) return
        abEnd = pos
        _state.update { it.copy(abEnd = pos) }
    }

    fun clearAb() {
        abStart = null
        abEnd = null
        _state.update { it.copy(abStart = null, abEnd = null) }
    }

    /** 移调后的音高（鼓轨原样），钳到 0..127。 */
    private fun shiftedPitch(channel: Int, pitch: Int): Int =
        if (channel == 9) pitch else (pitch + transpose).coerceIn(0, 127)

    /** M 静音开关（与 solo 统一走 isAudible，不两套状态）。 */
    fun setChannel(channel: Int, enabled: Boolean) {
        controlExecutor.execute {
            val wasAudible = isAudible(channel)
            mutedChannels = if (enabled) {
                mutedChannels - channel
            } else {
                mutedChannels + channel
            }
            _state.update { it.copy(mutedChannels = mutedChannels) }
            refreshChannelAudibility(channel, wasAudible)
        }
    }

    /** S 独奏开关：有 solo 时只有 solo 轨出声。 */
    fun setSolo(channel: Int, solo: Boolean) {
        controlExecutor.execute {
            val before = (0 until 16).map { isAudible(it) }
            soloChannels = if (solo) soloChannels + channel else soloChannels - channel
            _state.update { it.copy(soloChannels = soloChannels) }
            for (ch in 0 until 16) {
                refreshChannelAudibility(ch, before[ch])
            }
        }
    }

    /** 每轨用户音量 0..1：真实乐器缩放 CC7 立即生效，音符盒作用于新触发的音。 */
    fun setChannelVolume(channel: Int, volume: Float) {
        if (channel !in 0..15) return
        val clamped = volume.coerceIn(0f, 1f)
        userVolumes[channel] = clamped
        _state.update {
            it.copy(channelUserVolumes = it.channelUserVolumes + (channel to clamped))
        }
        if (!channelVolumeScheduled[channel].compareAndSet(false, true)) {
            return
        }
        controlExecutor.execute {
            channelVolumeScheduled[channel].set(false)
            postSynthOp {
                if (soundMode == SoundMode.REAL && synthHandle != 0L) {
                    val raw = (channelVolumes[channel] * 127f).roundToInt()
                    NativeSynth.control(
                        synthHandle, channel, 7,
                        scaledVolumeValue(channel, raw),
                    )
                } else if (noteBlockHandle != 0L) {
                    NoteBlockSynth.setChannelGain(
                        noteBlockHandle, channel,
                        effectiveNoteBlockGain(channel),
                    )
                }
            }
        }
    }

    /**
     * 每轨用户声像 -1..1：叠加在曲目 CC10 之上钳到 -1..1。
     * 真实乐器立即补发 CC10，音符盒作用于新触发的音。
     */
    fun setChannelPan(channel: Int, pan: Float) {
        if (channel !in 0..15) return
        val clamped = pan.coerceIn(-1f, 1f)
        userPans[channel] = clamped
        _state.update {
            it.copy(channelUserPans = it.channelUserPans + (channel to clamped))
        }
        if (!channelPanScheduled[channel].compareAndSet(false, true)) {
            return
        }
        controlExecutor.execute {
            channelPanScheduled[channel].set(false)
            postSynthOp {
                if (soundMode == SoundMode.REAL && synthHandle != 0L) {
                    NativeSynth.control(
                        synthHandle, channel, 10, panCcValue(channel),
                    )
                } else if (noteBlockHandle != 0L) {
                    NoteBlockSynth.setChannelPan(
                        noteBlockHandle, channel, effectivePan(channel),
                    )
                }
            }
        }
    }

    /** 有效声像：曲目 CC10 跟踪值 + 用户 Pan 偏移。 */
    private fun effectivePan(channel: Int): Float =
        (channelPans[channel] + userPans[channel]).coerceIn(-1f, 1f)

    /** 有效声像 → CC10 值 0..127（64=中）。 */
    private fun panCcValue(channel: Int): Int =
        ((effectivePan(channel) + 1f) * 63.5f).roundToInt().coerceIn(0, 127)

    /** CC7 原始值按用户音量缩放后送合成器。 */
    private fun scaledVolumeValue(channel: Int, rawValue: Int): Int =
        (rawValue * userVolumes[channel] * masterVolume)
            .roundToInt().coerceIn(0, 127)

    /** 通道出声状态变化后同步合成器：变哑立即停声，变响补状态+补触发。 */
    private fun refreshChannelAudibility(channel: Int, wasAudible: Boolean) {
        val nowAudible = isAudible(channel)
        if (wasAudible == nowAudible) return
        val position = lastPosition
        postSynthOp { refreshChannelAudibilityLocked(channel, nowAudible, position) }
    }

    private fun refreshChannelAudibilityLocked(
        channel: Int,
        nowAudible: Boolean,
        position: Double,
    ) {
        if (!nowAudible) {
            if (noteBlockHandle != 0L) {
                NoteBlockSynth.soundsOff(noteBlockHandle, channel)
            }
            if (synthHandle != 0L) {
                NativeSynth.soundsOff(synthHandle, channel)
            }
            return
        }
        if (!_state.value.isPlaying) return
        val parsed = _state.value.parsed ?: return
        if (soundMode == SoundMode.NOTEBLOCK && noteBlockHandle != 0L) {
            for (note in parsed.activeNotesAt(position)) {
                if (note.channel == channel) {
                    noteBlockNoteOn(
                        channel = channel, pitch = note.pitch,
                        velocity = note.velocity,
                    )
                }
            }
        } else if (synthHandle != 0L) {
            applyChannelStateAt(
                parsed = parsed, channel = channel, position = position,
            )
            for (note in parsed.activeNotesAt(position)) {
                if (note.channel == channel) {
                    NativeSynth.noteOn(
                        synthHandle, channel,
                        shiftedPitch(channel, note.pitch), note.velocity,
                    )
                }
            }
        }
    }

    // MARK: - 音色库选择/删除

    /**
     * 选用音色库：后台先加载成功才切换（失败保持旧库与原模式并报错）。
     * 加载成功后一并切到真实乐器模式（调用方不要再单独 setSoundMode，
     * 否则两次停/启渲染、位置跳动）。播放中只短暂停一次换句柄。
     */
    fun selectSoundFont(entry: SoundFontEntry) {
        controlExecutor.execute {
            if (entry.id == selectedFont?.id && loadedFontId == entry.id) {
                if (soundMode != SoundMode.REAL) setSoundMode(SoundMode.REAL)
                return@execute
            }
            _state.update { it.copy(soundFontLoading = true) }
            val newHandle = try {
                loadFontHandle(entry)
            } catch (e: Exception) {
                _state.update { it.copy(soundFontLoading = false) }
                reportError(
                    "音色库「${entry.name}」加载失败，已保持当前音色：" +
                        (e.message ?: "文件损坏或不兼容")
                )
                return@execute
            }
            val wasPlaying = _state.value.isPlaying
            val resumePosition = lastPosition
            if (wasPlaying) {
                stopRenderThreadLocked()
                _state.update { it.copy(isPlaying = false) }
            }
            awaitPrewarm()
            if (synthHandle != 0L) NativeSynth.destroy(synthHandle)
            synthHandle = newHandle
            loadedFontId = entry.id
            selectedFont = entry
            soundMode = SoundMode.REAL
            appContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                .edit()
                .putString(PREF_SOUNDFONT, entry.id)
                .putString(PREF_SOUND_MODE, SoundMode.REAL.name)
                .apply()
            _state.update {
                it.copy(
                    soundMode = SoundMode.REAL,
                    soundFontId = entry.id,
                    soundFontName = entry.name,
                    soundFontLoading = false,
                )
            }
            prewarmAsync()
            if (wasPlaying) startLocked(fromPosition = resumePosition)
        }
    }

    /** 删除自定义音色库；若正是当前选用，先切回内置再删文件。 */
    fun deleteSoundFont(entry: SoundFontEntry) {
        if (entry.isBuiltin) return
        controlExecutor.execute {
            if (entry.id == selectedFont?.id || entry.id == loadedFontId) {
                val builtin = soundFontStore.builtinEntry()
                val wasPlayingReal = _state.value.isPlaying &&
                    soundMode == SoundMode.REAL
                val resumePosition = lastPosition
                val newHandle = try {
                    loadFontHandle(builtin)
                } catch (_: Exception) {
                    0L
                }
                if (wasPlayingReal) {
                    stopRenderThreadLocked()
                    _state.update { it.copy(isPlaying = false) }
                }
                awaitPrewarm()
                if (synthHandle != 0L) NativeSynth.destroy(synthHandle)
                synthHandle = newHandle
                loadedFontId = if (newHandle != 0L) builtin.id else null
                selectedFont = builtin
                appContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                    .edit().putString(PREF_SOUNDFONT, builtin.id).apply()
                _state.update {
                    it.copy(
                        soundFontId = builtin.id,
                        soundFontName = builtin.name,
                    )
                }
                if (wasPlayingReal && newHandle != 0L) {
                    startLocked(fromPosition = resumePosition)
                }
            }
            soundFontStore.delete(entry)
        }
    }

    fun next() {
        if (repeatMode == RepeatMode.SHUFFLE) {
            playRandom()
        } else {
            playAdjacent(offset = 1)
        }
    }

    fun previous() {
        playAdjacent(offset = -1)
    }

    private fun playAdjacent(offset: Int) {
        val songs = playlist
        if (songs.isEmpty()) return
        val currentIndex = songs.indexOfFirst {
            it.id == _state.value.currentSong?.id
        }.let { if (it < 0) 0 else it }
        val nextIndex = (currentIndex + offset + songs.size) % songs.size
        load(song = songs[nextIndex], autoplay = true)
    }

    fun stopAndClear() {
        controlExecutor.execute {
            stopRenderThreadLocked()
            setAnchor(0.0, playing = false)
            _state.update {
                it.copy(
                    currentSong = null,
                    parsed = null,
                    isPlaying = false,
                    duration = 0.0,
                )
            }
            PlaybackService.stop(appContext)
            abandonAudioFocus()
        }
    }

    // MARK: - 内部（controlExecutor 线程）

    private fun startLocked(fromPosition: Double) {
        val current = _state.value
        val parsed = current.parsed ?: return
        _state.update { it.copy(isPreparing = true) }
        try {
            if (soundMode == SoundMode.REAL) {
                ensureSynthLocked()
                // 换曲后预热新曲用到的采样页（已热的页触碰无代价）
                prewarmAsync()
            } else {
                ensureNoteBlockLocked()
            }
        } catch (e: Exception) {
            _state.update { it.copy(isPreparing = false, isPlaying = false) }
            reportError("音色加载失败：${e.message ?: "未知错误"}")
            return
        }
        requestAudioFocus()
        generation += 1
        val gen = generation
        setAnchor(fromPosition, playing = true)
        _state.update {
            it.copy(isPreparing = false, isPlaying = true)
        }
        startForegroundService()
        val thread = Thread(
            { renderLoop(gen = gen, parsed = parsed, startPosition = fromPosition) },
            "midi-render",
        ).apply { isDaemon = true }
        renderThread = thread
        thread.start()
        PlaybackService.refresh(appContext)
    }

    private fun pauseLocked() {
        if (!_state.value.isPlaying) return
        val settled = positionNow()
        _state.value.currentSong?.let {
            PlaybackMemory.saveResume(it.id, settled, _state.value.duration)
        }
        stopRenderThreadLocked()
        setAnchor(settled, playing = false)
        _state.update { it.copy(isPlaying = false) }
        PlaybackService.refresh(appContext)
    }

    /** 停渲染线程并等它退出；调用前 lastPosition 已是最新进度。 */
    private fun stopRenderThreadLocked() {
        generation += 1
        synthOps.clear()
        val thread = renderThread
        renderThread = null
        // 先停并清空已排队音频：解阻塞 write + 杜绝旧尾巴叠加
        currentTrack?.let { track ->
            try {
                track.pause()
                track.flush()
            } catch (_: Exception) {
            }
        }
        if (thread != null && thread.isAlive) {
            thread.join(2000)
            if (thread.isAlive) {
                // 旧渲染线程还没退出就 reset/起新线程会并发进 native；
                // 再等一轮，仍活着就跳过 reset（新渲染 applyStateAt
                // 会 reset），不与旧线程抢合成器
                thread.join(3000)
            }
        }
        if (thread == null || !thread.isAlive) {
            if (synthHandle != 0L) {
                NativeSynth.reset(synthHandle)
            }
            if (noteBlockHandle != 0L) {
                NoteBlockSynth.reset(noteBlockHandle)
            }
        }
    }

    private fun ensureNoteBlockLocked() {
        if (noteBlockHandle != 0L) return
        val handle = NoteBlockSynth.create(SAMPLE_RATE)
        if (handle == 0L) throw MidiParseException("音符盒合成器初始化失败")
        noteBlockHandle = handle
    }

    /** 音符盒通道有效增益：曲目 CC7×CC11×用户音量×主音量。 */
    private fun effectiveNoteBlockGain(channel: Int): Float =
        channelVolumes[channel] * channelExpressions[channel] *
            userVolumes[channel] * masterVolume

    /** 音符盒发声：按通道当前 program 映射乐器（鼓通道按音高分鼓件）。 */
    private fun noteBlockNoteOn(channel: Int, pitch: Int, velocity: Int) {
        if (noteBlockHandle == 0L) return
        // 先同步通道增益/声像/弯音：已有长音跟随最新值，新音 amp 口径一致
        NoteBlockSynth.setChannelGain(
            noteBlockHandle, channel, effectiveNoteBlockGain(channel),
        )
        NoteBlockSynth.setChannelPan(
            noteBlockHandle, channel, effectivePan(channel),
        )
        NoteBlockSynth.setChannelBend(
            noteBlockHandle, channel, channelBends[channel],
        )
        val instrument = if (channel == 9) {
            NoteBlockMapping.drumInstrumentForPitch(pitch)
        } else {
            NoteBlockMapping.instrumentForProgram(channelPrograms[channel])
        }
        NoteBlockSynth.noteOn(
            noteBlockHandle, channel, instrument,
            shiftedPitch(channel, pitch), velocity,
            effectiveNoteBlockGain(channel),
            effectivePan(channel), channelBends[channel],
        )
    }

    private fun handleFinishedLocked() {
        // 渲染线程自然播完后回调到 control 线程
        if (_state.value.currentSong == null) return
        _state.value.currentSong?.let {
            PlaybackMemory.saveResume(
                it.id, _state.value.duration, _state.value.duration,
            )
        }
        setAnchor(_state.value.duration, playing = false)
        _state.update { it.copy(isPlaying = false) }
        PlaybackService.refresh(appContext)
        if (repeatMode == RepeatMode.SHUFFLE) {
            playRandom()
        } else {
            playAdjacent(offset = 1)
        }
    }

    /** 随机下一首（尽量不与当前重复）。 */
    private fun playRandom() {
        val songs = playlist
        if (songs.isEmpty()) return
        val currentId = _state.value.currentSong?.id
        val candidates = songs.filter { it.id != currentId }
        val pick = (if (candidates.isEmpty()) songs else candidates).random()
        load(song = pick, autoplay = true)
    }

    private val extractLock = Any()

    /** 内置音色库从 assets 提取到 filesDir（mmap 需要真实文件）。 */
    private fun extractBuiltinLocked(): File = synchronized(extractLock) {
        extractBuiltinInner()
    }

    private fun extractBuiltinInner(): File {
        val file = File(appContext.filesDir, SOUNDFONT_ASSET)
        if (!file.exists() || file.length() != SOUNDFONT_BYTES) {
            val tmp = File(appContext.filesDir, "$SOUNDFONT_ASSET.tmp")
            appContext.assets.open(SOUNDFONT_ASSET).use { input ->
                tmp.outputStream().use { output -> input.copyTo(output) }
            }
            if (tmp.length() != SOUNDFONT_BYTES) {
                tmp.delete()
                throw MidiParseException("内置音色库不完整")
            }
            if (file.exists()) file.delete()
            if (!tmp.renameTo(file)) {
                tmp.copyTo(file, overwrite = true)
                tmp.delete()
            }
        }
        return file
    }

    /**
     * 加载一个音色库并返回 native 句柄（mmap 零拷贝，1GB+ 也不整份读）。
     * 自定义库先做块头校验（seek 跳转，毫秒级），失败抛错由调用方回退。
     */
    private fun loadFontHandle(entry: SoundFontEntry): Long {
        val file = if (entry.isBuiltin) {
            extractBuiltinLocked()
        } else {
            entry.file ?: throw MidiParseException("音色库文件不存在")
        }
        if (!entry.isBuiltin) {
            val problem = SoundFontValidator.validate(file)
            if (problem != null) throw MidiParseException(problem)
        }
        val handle = NativeSynth.create(file.absolutePath, SAMPLE_RATE)
        if (handle == 0L) {
            throw MidiParseException("合成器无法解析这个音色库（损坏或不兼容）")
        }
        return handle
    }

    private fun ensureSynthLocked() {
        val wanted = selectedFont ?: soundFontStore.builtinEntry()
        if (synthHandle != 0L && loadedFontId == wanted.id) return
        val newHandle = try {
            loadFontHandle(wanted)
        } catch (e: Exception) {
            if (wanted.isBuiltin) throw e
            // 自定义库加载失败：回退内置并明确提示，不崩、不哑
            val builtin = soundFontStore.builtinEntry()
            selectedFont = builtin
            appContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                .edit().putString(PREF_SOUNDFONT, builtin.id).apply()
            _state.update {
                it.copy(soundFontId = builtin.id, soundFontName = builtin.name)
            }
            reportError(
                "音色库「${wanted.name}」加载失败，已回退内置音色：" +
                    (e.message ?: "文件损坏或不兼容")
            )
            loadFontHandle(builtin)
        }
        awaitPrewarm()
        if (synthHandle != 0L) NativeSynth.destroy(synthHandle)
        synthHandle = newHandle
        loadedFontId = selectedFont?.id
        prewarmAsync()
    }

    private fun awaitPrewarm() {
        // 必须等预热真正结束才能 destroy 句柄：prewarm 不持锁触页，
        // 超时后强行销毁 = use-after-free 崩溃。触页封顶 192MB，
        // 等待有界；慢存储上宁可控制线程多等一会也不能崩
        try {
            prewarmFuture?.get()
        } catch (_: Exception) {
        }
        prewarmFuture = null
    }

    /**
     * 后台预热当前曲用到的 preset 采样页（大库缺页抖动挪出渲染线程）。
     * 只触碰相关 preset 且 native 侧封顶 192MB，不会把整库读进内存。
     */
    private fun prewarmAsync() {
        val handle = synthHandle
        val parsed = _state.value.parsed
        if (handle == 0L || parsed == null) return
        val programsByChannel = mutableMapOf<Int, MutableSet<Int>>()
        val banksByChannel = mutableMapOf<Int, MutableSet<Int>>()
        for (channel in parsed.channels) {
            programsByChannel.getOrPut(channel.channel) { mutableSetOf() }
                .add(channel.program)
        }
        for (event in parsed.events) {
            when {
                event.kind == 0xC0 ->
                    programsByChannel.getOrPut(event.channel) { mutableSetOf() }
                        .add(event.data1)
                event.kind == 0xB0 && event.data1 == 0 ->
                    banksByChannel.getOrPut(event.channel) { mutableSetOf() }
                        .add(event.data2)
            }
        }
        val encoded = mutableSetOf<Int>()
        for ((channel, programs) in programsByChannel) {
            val banks = banksByChannel[channel] ?: setOf(if (channel == 9) 128 else 0)
            for (bank in banks) {
                for (program in programs) {
                    encoded.add((bank shl 8) or program)
                }
            }
        }
        if (encoded.isEmpty()) return
        val array = encoded.toIntArray()
        prewarmFuture = prewarmExecutor.submit {
            // 句柄可能已被切换销毁：只预热仍是当前句柄的
            if (synthHandle == handle) {
                NativeSynth.prewarm(handle, array)
            }
        }
    }

    // MARK: - 渲染线程

    private fun renderLoop(gen: Int, parsed: ParsedMidi, startPosition: Double) {
        // 渲染线程提到音频优先级：默认优先级下 UI 一忙就被抢占 -> 爆音/卡顿
        try {
            Process.setThreadPriority(Process.THREAD_PRIORITY_URGENT_AUDIO)
        } catch (_: Exception) {
        }
        val minBuffer = AudioTrack.getMinBufferSize(
            SAMPLE_RATE,
            AudioFormat.CHANNEL_OUT_STEREO,
            AudioFormat.ENCODING_PCM_16BIT,
        )
        val track = AudioTrack.Builder()
            .setAudioAttributes(
                AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_MEDIA)
                    .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC)
                    .build()
            )
            .setAudioFormat(
                AudioFormat.Builder()
                    .setSampleRate(SAMPLE_RATE)
                    .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                    .setChannelMask(AudioFormat.CHANNEL_OUT_STEREO)
                    .build()
            )
            // 约 186ms 缓冲抗欠载（后段密集段渲染耗时抖动）；
            // 播放头锚点已按排队帧数补偿，延迟不影响同步
            .setBufferSizeInBytes(maxOf(minBuffer * 3, 32_768))
            .setTransferMode(AudioTrack.MODE_STREAM)
            .build()
        val mode = soundMode
        if (track.state != AudioTrack.STATE_INITIALIZED) {
            track.release()
            controlExecutor.execute {
                anchorPlaying = false
                _state.update { it.copy(isPlaying = false) }
                reportError("音频输出初始化失败，请检查系统音量/输出设备后重试")
            }
            return
        }
        currentTrack = track
        try {
            var position = startPosition
            var eventIndex = applyStateAt(parsed = parsed, position = position, mode = mode)
            // direct buffer：native 直接写、AudioTrack 直接读，全程零拷贝复用
            val buffer = ByteBuffer.allocateDirect(CHUNK_FRAMES * 2 * 2)
                .order(ByteOrder.nativeOrder())
            var lastReported = -1.0
            var lastResumeSave = startPosition
            var framesWrittenTotal = 0L
            track.play()
            while (gen == generation) {
                drainSynthOps()
                val sleepLeft = sleepRemaining
                if (sleepLeft != null) {
                    val next = sleepLeft - CHUNK_FRAMES.toDouble() / SAMPLE_RATE
                    if (next <= 0) {
                        sleepRemaining = null
                        _state.update { it.copy(sleepMinutes = null) }
                        controlExecutor.execute { pauseLocked() }
                        break
                    }
                    sleepRemaining = next
                    val mins = kotlin.math.ceil(next / 60).toInt()
                    if (_state.value.sleepMinutes != mins) {
                        _state.update { it.copy(sleepMinutes = mins) }
                    }
                }
                val currentRate = rate.toDouble()
                val chunkStart = position
                var chunkEnd = chunkStart +
                    CHUNK_FRAMES.toDouble() / SAMPLE_RATE * currentRate
                // 块尾裁到 AB 的 B 点/曲终+尾巴：旧版整块播过 B 点
                // 再跳回 A，B 后约 46ms 与 A 段重叠重复
                val abEndLimit = abEnd
                if (abEndLimit != null && abStart != null &&
                    chunkStart < abEndLimit && chunkEnd > abEndLimit
                ) {
                    chunkEnd = abEndLimit
                }
                val hardEnd = parsed.duration + TAIL_SECONDS
                if (chunkEnd > hardEnd && chunkStart < hardEnd) {
                    chunkEnd = hardEnd
                }
                val chunkFrames = ((chunkEnd - chunkStart) / currentRate *
                    SAMPLE_RATE).roundToInt().coerceIn(1, CHUNK_FRAMES)
                var frameCursor = 0
                while (eventIndex < parsed.events.size &&
                    parsed.events[eventIndex].time <= chunkEnd
                ) {
                    val event = parsed.events[eventIndex]
                    val eventFrame = ((event.time - chunkStart) / currentRate *
                        SAMPLE_RATE).roundToInt()
                        .coerceIn(frameCursor, chunkFrames)
                    // 小片段不单独渲染（<128 帧≈3ms）：攒到够大再一次渲染，
                    // 密集事件时避免几十次小 JNI 调用；事件提前 <3ms 触发听不出
                    if (eventFrame - frameCursor >= 128) {
                        renderChunk(mode, buffer, frameCursor, eventFrame - frameCursor)
                        frameCursor = eventFrame
                    }
                    dispatch(event = event, mode = mode)
                    eventIndex += 1
                }
                if (frameCursor < chunkFrames) {
                    renderChunk(mode, buffer, frameCursor, chunkFrames - frameCursor)
                }
                // write 阻塞到缓冲区有空位，天然限速
                buffer.clear()
                var written = 0
                var zeroWrites = 0
                while (written < chunkFrames * 4 && gen == generation) {
                    val result = track.write(
                        buffer, chunkFrames * 4 - written,
                        AudioTrack.WRITE_BLOCKING,
                    )
                    if (result < 0) {
                        // 写失败不许吞：旧版 break 后进度照走、声音没了
                        if (gen == generation) {
                            throw IllegalStateException(
                                "音频输出中断（错误码 $result），" +
                                    "请重新点播放",
                            )
                        }
                        break
                    }
                    if (result == 0) {
                        // 阻塞写返回 0 且代际未变：防忙等死循环
                        if (++zeroWrites > 50) {
                            throw IllegalStateException(
                                "音频输出无响应，请重新点播放",
                            )
                        }
                        Thread.sleep(2)
                    }
                    written += result
                }
                framesWrittenTotal += written / 4
                position = chunkEnd
                // 锚点对齐可听位置：已写帧数 - 已播帧数 = 缓冲里
                // 还没播的量（约 140ms），旧版锚点=块尾导致播放头
                // 恒超前声音约一个缓冲
                val headFrames = track.playbackHeadPosition.toLong() and
                    0xFFFFFFFFL
                val queuedFrames = (framesWrittenTotal - headFrames)
                    .coerceIn(0L, 65_536L)
                val audible = position -
                    queuedFrames.toDouble() / SAMPLE_RATE * currentRate
                anchorPosition = minOf(
                    maxOf(audible, startPosition.coerceAtMost(position)),
                    parsed.duration,
                )
                anchorNanos = System.nanoTime()
                lastPosition = anchorPosition
                if (position - lastReported >= 0.25) {
                    lastReported = position
                    _positionFlow.value = anchorPosition
                }
                // 断点每 5 秒落盘，杀进程/没电也不丢进度
                if (position - lastResumeSave >= 5.0) {
                    lastResumeSave = position
                    _state.value.currentSong?.let {
                        PlaybackMemory.saveResume(
                            it.id, anchorPosition, parsed.duration,
                        )
                    }
                }
                val abEndAt = abEnd
                val abStartAt = abStart
                if (abEndAt != null && abStartAt != null &&
                    position >= abEndAt && gen == generation
                ) {
                    // AB 循环：到 B 跳回 A（块粒度，超出至多一块约 46ms）
                    if (practiceSpeedUp && rate < 1.5f) {
                        rate = minOf(1.5f, (rate * 20 + 1).roundToInt() / 20f)
                        _state.update { it.copy(rate = rate) }
                    }
                    position = abStartAt
                    setAnchor(abStartAt, playing = true)
                    eventIndex = applyStateAt(
                        parsed = parsed, position = abStartAt, mode = mode,
                    )
                    lastReported = -1.0
                } else if (position >= parsed.duration + TAIL_SECONDS) {
                    if (repeatMode == RepeatMode.ONE && gen == generation) {
                        position = 0.0
                        setAnchor(0.0, playing = true)
                        eventIndex = applyStateAt(parsed = parsed, position = 0.0, mode = mode)
                        lastReported = -1.0
                    } else {
                        break
                    }
                }
            }
            val finishedNaturally = gen == generation &&
                position >= parsed.duration + TAIL_SECONDS &&
                repeatMode != RepeatMode.ONE
            track.pause()
            track.flush()
            if (finishedNaturally) {
                controlExecutor.execute { handleFinishedLocked() }
            }
        } catch (e: Exception) {
            if (gen == generation) {
                controlExecutor.execute {
                    anchorPlaying = false
                    _state.update { it.copy(isPlaying = false) }
                    reportError("播放失败：${e.message ?: "未知错误"}")
                }
            }
        } finally {
            if (currentTrack === track) currentTrack = null
            try {
                track.stop()
            } catch (_: Exception) {
            }
            track.release()
        }
    }

    private fun renderChunk(
        mode: SoundMode,
        buffer: ByteBuffer,
        offsetFrames: Int,
        frames: Int,
    ) {
        if (mode == SoundMode.REAL) {
            NativeSynth.render(synthHandle, buffer, offsetFrames, frames)
        } else {
            NoteBlockSynth.render(noteBlockHandle, buffer, offsetFrames, frames)
        }
    }

    /** 把合成器状态恢复到 position 处（乐器/CC/弯音/延音 + 正在响的音）。 */
    private fun applyStateAt(parsed: ParsedMidi, position: Double, mode: SoundMode): Int {
        if (mode == SoundMode.REAL) {
            NativeSynth.reset(synthHandle)
        } else {
            NoteBlockSynth.reset(noteBlockHandle)
        }
        val programs = IntArray(16)
        val bankSelects = mutableListOf<PlayEvent>()
        val controls = mutableMapOf<Pair<Int, Int>, PlayEvent>()
        val pitchWheels = mutableMapOf<Int, PlayEvent>()
        var index = 0
        while (index < parsed.events.size && parsed.events[index].time < position) {
            val event = parsed.events[index]
            when (event.kind) {
                0xC0 -> programs[event.channel] = event.data1
                0xB0 -> {
                    if (event.data1 == 0 || event.data1 == 32) {
                        bankSelects.add(event)
                    } else if (event.data1 !in listOf(120, 121, 123)) {
                        controls[Pair(event.channel, event.data1)] = event
                    }
                }
                0xE0 -> pitchWheels[event.channel] = event
            }
            index += 1
        }
        // 通道状态跟踪（两模式共用；音符盒靠它映射乐器/音量/声像/弯音）
        for (channel in 0 until 16) {
            channelPrograms[channel] = programs[channel]
            channelVolumes[channel] = 100f / 127f
            channelExpressions[channel] = 1f
            channelPans[channel] = 0f
            channelBends[channel] = 0f
            channelPedals[channel] = false
        }
        for (event in controls.values) {
            trackControl(event.channel, event.data1, event.data2)
        }
        for (event in pitchWheels.values) {
            trackPitchWheel(event.channel, event.data1 or (event.data2 shl 7))
        }
        if (mode == SoundMode.REAL) {
            for (event in bankSelects) {
                NativeSynth.control(synthHandle, event.channel, event.data1, event.data2)
            }
            for (channel in 0 until 16) {
                NativeSynth.setPreset(
                    synthHandle, channel, programs[channel], channel == 9
                )
                // 显式恢复通道默认：tsf_reset 不保证清 CC 状态，
                // 上一首/上一段的 CC11=0（用户曲结尾淡出）会残留，
                // 单曲循环/切歌后整首没声或越来越小
                // CC121 先发：它会把音量/表情/声像重置为合成器默认，
                // 放在缩放后的 CC7 之后会把主音量/每轨音量冲掉
                NativeSynth.control(synthHandle, channel, 121, 0)
                NativeSynth.control(
                    synthHandle, channel, 7,
                    scaledVolumeValue(channel, 100),
                )
                NativeSynth.control(synthHandle, channel, 11, 127)
                NativeSynth.control(synthHandle, channel, 10, panCcValue(channel))
                NativeSynth.control(synthHandle, channel, 64, 0)
                NativeSynth.pitchWheel(synthHandle, channel, 8192)
            }
            for (event in controls.values) {
                val value = when (event.data1) {
                    7 -> scaledVolumeValue(event.channel, event.data2)
                    // channelPans 已由 trackControl 跟踪到此处，叠加用户 Pan
                    10 -> panCcValue(event.channel)
                    else -> event.data2
                }
                NativeSynth.control(synthHandle, event.channel, event.data1, value)
            }
            for (event in pitchWheels.values) {
                NativeSynth.pitchWheel(
                    synthHandle, event.channel, event.data1 or (event.data2 shl 7)
                )
            }
        } else if (noteBlockHandle != 0L) {
            for (channel in 0 until 16) {
                NoteBlockSynth.setPedal(
                    noteBlockHandle, channel, channelPedals[channel],
                )
                NoteBlockSynth.setChannelGain(
                    noteBlockHandle, channel,
                    effectiveNoteBlockGain(channel),
                )
                NoteBlockSynth.setChannelPan(
                    noteBlockHandle, channel, effectivePan(channel),
                )
                NoteBlockSynth.setChannelBend(
                    noteBlockHandle, channel, channelBends[channel],
                )
            }
        }
        if (position > 0) {
            for (note in parsed.activeNotesAt(position)) {
                if (isAudible(note.channel)) {
                    if (mode == SoundMode.REAL) {
                        NativeSynth.noteOn(
                            synthHandle, note.channel,
                            shiftedPitch(note.channel, note.pitch), note.velocity,
                        )
                    } else {
                        noteBlockNoteOn(
                            channel = note.channel, pitch = note.pitch,
                            velocity = note.velocity,
                        )
                    }
                }
            }
        }
        return index
    }

    /** 跟踪 CC7 音量/CC11 表情/CC10 声像，供音符盒模式使用。 */
    private fun trackControl(channel: Int, controller: Int, value: Int) {
        when (controller) {
            7 -> channelVolumes[channel] =
                (value.coerceIn(0, 127) / 127f).coerceIn(0f, 1f)
            11 -> channelExpressions[channel] =
                (value.coerceIn(0, 127) / 127f).coerceIn(0f, 1f)
            10 -> channelPans[channel] =
                ((value.coerceIn(0, 127) - 64) / 64f).coerceIn(-1f, 1f)
            64 -> channelPedals[channel] = value >= 64
        }
    }

    private fun trackPitchWheel(channel: Int, value: Int) {
        channelBends[channel] = ((value - 8192) / 8192f * 2f).coerceIn(-2f, 2f)
    }

    /** 单通道版状态恢复（重新打开静音通道时用）。 */
    private fun applyChannelStateAt(parsed: ParsedMidi, channel: Int, position: Double) {
        var program = 0
        val bankSelects = mutableListOf<PlayEvent>()
        val controls = mutableMapOf<Int, PlayEvent>()
        var pitchWheel: PlayEvent? = null
        for (event in parsed.events) {
            if (event.time >= position) break
            if (event.channel != channel) continue
            when (event.kind) {
                0xC0 -> program = event.data1
                0xB0 -> {
                    if (event.data1 == 0 || event.data1 == 32) {
                        bankSelects.add(event)
                    } else if (event.data1 !in listOf(120, 121, 123)) {
                        controls[event.data1] = event
                    }
                }
                0xE0 -> pitchWheel = event
            }
        }
        for (event in bankSelects) {
            NativeSynth.control(synthHandle, channel, event.data1, event.data2)
        }
        NativeSynth.setPreset(synthHandle, channel, program, channel == 9)
        NativeSynth.control(synthHandle, channel, 121, 0)
        NativeSynth.control(synthHandle, channel, 7, scaledVolumeValue(channel, 100))
        NativeSynth.control(synthHandle, channel, 11, 127)
        // 本函数不走 trackControl：曲目 CC10 基准从 controls 里取再叠用户 Pan
        val basePan = controls[10]?.let {
            ((it.data2.coerceIn(0, 127) - 64) / 64f).coerceIn(-1f, 1f)
        } ?: 0f
        val panValue = ((basePan + userPans[channel]).coerceIn(-1f, 1f) + 1f)
            .times(63.5f).roundToInt().coerceIn(0, 127)
        NativeSynth.control(synthHandle, channel, 10, panValue)
        NativeSynth.control(synthHandle, channel, 64, 0)
        NativeSynth.pitchWheel(synthHandle, channel, 8192)
        for (event in controls.values) {
            val value = when (event.data1) {
                7 -> scaledVolumeValue(channel, event.data2)
                10 -> panValue
                else -> event.data2
            }
            NativeSynth.control(synthHandle, channel, event.data1, value)
        }
        val wheel = pitchWheel
        if (wheel != null) {
            NativeSynth.pitchWheel(
                synthHandle, channel, wheel.data1 or (wheel.data2 shl 7)
            )
        }
    }

    private fun dispatch(event: PlayEvent, mode: SoundMode) {
        // 状态跟踪无论静音与否都更新，取消静音后乐器/音量才是对的
        when (event.kind) {
            0xC0 -> channelPrograms[event.channel] = event.data1
            0xB0 -> if (event.data1 == 121) {
                // Reset All Controllers：跟踪状态回默认（音量100/表情127/
                // 声像中/踏板抬起/弯音居中），否则后续缩放基准是旧的
                channelVolumes[event.channel] = 100f / 127f
                channelExpressions[event.channel] = 1f
                channelPans[event.channel] = 0f
                channelBends[event.channel] = 0f
                channelPedals[event.channel] = false
            } else {
                trackControl(event.channel, event.data1, event.data2)
            }
            0xE0 -> trackPitchWheel(
                event.channel, event.data1 or (event.data2 shl 7)
            )
        }
        if (!isAudible(event.channel)) return
        if (mode == SoundMode.NOTEBLOCK) {
            when (event.kind) {
                0x90 -> if (event.data2 > 0) {
                    noteBlockNoteOn(
                        channel = event.channel, pitch = event.data1,
                        velocity = event.data2,
                    )
                } else {
                    NoteBlockSynth.noteOff(
                        noteBlockHandle, event.channel,
                        shiftedPitch(event.channel, event.data1),
                    )
                }
                // 0x80：长音释放（鼓件触发式不截断）；旧版完全忽略
                // noteOff，长音按触发包络衰减完就没声（越来越小）
                0x80 -> NoteBlockSynth.noteOff(
                    noteBlockHandle, event.channel,
                    shiftedPitch(event.channel, event.data1),
                )
                0xB0 -> when (event.data1) {
                    120, 123 -> NoteBlockSynth.soundsOff(
                        noteBlockHandle, event.channel,
                    )
                    64 -> NoteBlockSynth.setPedal(
                        noteBlockHandle, event.channel, event.data2 >= 64,
                    )
                    // CC7/CC11/CC10 实时作用于正在响的长音
                    7, 11 -> NoteBlockSynth.setChannelGain(
                        noteBlockHandle, event.channel,
                        effectiveNoteBlockGain(event.channel),
                    )
                    10 -> NoteBlockSynth.setChannelPan(
                        noteBlockHandle, event.channel,
                        effectivePan(event.channel),
                    )
                    121 -> {
                        NoteBlockSynth.setPedal(
                            noteBlockHandle, event.channel, false,
                        )
                        NoteBlockSynth.setChannelGain(
                            noteBlockHandle, event.channel,
                            effectiveNoteBlockGain(event.channel),
                        )
                        NoteBlockSynth.setChannelPan(
                            noteBlockHandle, event.channel,
                            effectivePan(event.channel),
                        )
                        NoteBlockSynth.setChannelBend(
                            noteBlockHandle, event.channel, 0f,
                        )
                    }
                }
                0xE0 -> NoteBlockSynth.setChannelBend(
                    noteBlockHandle, event.channel,
                    channelBends[event.channel],
                )
            }
            return
        }
        when (event.kind) {
            0x90 -> if (event.data2 > 0) {
                NativeSynth.noteOn(
                    synthHandle, event.channel,
                    shiftedPitch(event.channel, event.data1), event.data2,
                )
            } else {
                NativeSynth.noteOff(
                    synthHandle, event.channel,
                    shiftedPitch(event.channel, event.data1),
                )
            }
            0x80 -> NativeSynth.noteOff(
                synthHandle, event.channel,
                shiftedPitch(event.channel, event.data1),
            )
            0xC0 -> NativeSynth.setPreset(
                synthHandle, event.channel, event.data1, event.channel == 9
            )
            0xB0 -> {
                NativeSynth.control(
                    synthHandle, event.channel, event.data1,
                    when (event.data1) {
                        7 -> scaledVolumeValue(event.channel, event.data2)
                        // channelPans 已在 dispatch 开头跟踪，叠加用户 Pan
                        10 -> panCcValue(event.channel)
                        else -> event.data2
                    },
                )
                if (event.data1 == 121) {
                    // CC121 把合成器音量/声像重置为默认，立即补发
                    // 缩放后的 CC7 与叠加用户 Pan 的 CC10，才不被冲掉
                    NativeSynth.control(
                        synthHandle, event.channel, 7,
                        scaledVolumeValue(event.channel, 100),
                    )
                    NativeSynth.control(
                        synthHandle, event.channel, 10,
                        panCcValue(event.channel),
                    )
                }
            }
            0xE0 -> NativeSynth.pitchWheel(
                synthHandle, event.channel, event.data1 or (event.data2 shl 7)
            )
            // 0xD0 通道触后 / 0xA0 复音触后：TinySoundFont 不支持，忽略
        }
    }

    // MARK: - 音频焦点与前台服务

    private fun requestAudioFocus() {
        val audioManager =
            appContext.getSystemService(Context.AUDIO_SERVICE) as AudioManager
        val request = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN)
            .setAudioAttributes(
                AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_MEDIA)
                    .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC)
                    .build()
            )
            .setOnAudioFocusChangeListener { change ->
                when (change) {
                    AudioManager.AUDIOFOCUS_LOSS -> {
                        resumeOnFocusGain = false
                        pause()
                    }
                    AudioManager.AUDIOFOCUS_LOSS_TRANSIENT -> {
                        resumeOnFocusGain = _state.value.isPlaying
                        pause()
                    }
                    AudioManager.AUDIOFOCUS_LOSS_TRANSIENT_CAN_DUCK -> {
                        // 导航提示等短暂压低：不暂停（系统自动 duck），
                        // 旧版未处理与 LOSS 混淆时行为不一致
                        Unit
                    }
                    AudioManager.AUDIOFOCUS_GAIN -> {
                        if (resumeOnFocusGain) {
                            resumeOnFocusGain = false
                            play()
                        }
                    }
                }
            }
            .build()
        audioFocusRequest = request
        audioManager.requestAudioFocus(request)
    }

    private fun abandonAudioFocus() {
        val request = audioFocusRequest ?: return
        val audioManager =
            appContext.getSystemService(Context.AUDIO_SERVICE) as AudioManager
        audioManager.abandonAudioFocusRequest(request)
        audioFocusRequest = null
    }

    private fun startForegroundService() {
        val intent = Intent(appContext, PlaybackService::class.java)
        ContextCompat.startForegroundService(appContext, intent)
    }

    /** 耳机拔出等 becoming-noisy 时暂停，由服务广播接收器调用。 */
    fun onBecomingNoisy() {
        pause()
    }

    val isInitialized: Boolean get() = ::appContext.isInitialized

    @Suppress("unused")
    private fun sdkCheck(): Boolean = Build.VERSION.SDK_INT >= 26
}
