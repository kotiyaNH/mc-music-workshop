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

    // 多音色混音：多个 TSF 句柄 + 音符盒句柄浮点求和后统一软削波
    external fun renderMix(
        handles: LongArray,
        noteBlockHandle: Long,
        buffer: ByteBuffer,
        offsetFrames: Int,
        frames: Int,
    )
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

    // 串行扫描：导入/删除/启动的 reload 并发跑会互相覆盖结果
    @Synchronized
    fun reload() {
        val dir = directory
        val listed = if (dir.isDirectory) dir.listFiles() else null
        if (listed == null) {
            // 扫描失败（目录不可读/IO 异常）绝不清空曲库与
            // 收藏/最近/断点：保留旧数据，下次扫描成功再对齐
            return
        }
        // 只扫曲库根目录文件：trash/ 回收站子目录不是文件，
        // 天然不进曲库列表（删曲=移入回收站，见 delete）
        val files = listed
            .filter { it.isFile && it.extension.lowercase() in listOf("mid", "midi") }
            .sortedByDescending { it.lastModified() }
        val result = mutableListOf<Song>()
        for (file in files) {
            makeSong(file = file)?.let { result.add(it) }
        }
        _songs.value = result
        // 只清文件已不存在曲目的收藏/最近/断点残留；文件还在但
        // 本次解析失败（写入中/暂时损坏）的曲目保留记忆，不永久清
        // 回收站里的曲目按原路径保留收藏/最近/断点，恢复后不丢；
        // 清空回收站后下一次 reload 再清残留
        val known = files.map { it.absolutePath }.toMutableSet()
        trashDirectory.listFiles()?.forEach { trashed ->
            known.add(File(dir, trashOriginalName(trashed)).absolutePath)
        }
        PlaybackMemory.pruneUnknown(known)
        ChannelTimbreStore.pruneUnknown(appContext, known)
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

    // 导入/删除/恢复/重命名共用文件锁：并发导入同名或与
    // 回收站恢复抢同一 dest 时串行执行，不互相覆盖
    private val fileOpLock = Any()

    private fun importBytes(data: ByteArray, rawName: String): Song =
        synchronized(fileOpLock) { importBytesLocked(data, rawName) }

    private fun importBytesLocked(data: ByteArray, rawName: String): Song {
        ParsedMidi.parse(data)
        // 内容去重：重复导入直接返回已有曲目，不再堆「名字 2.mid」副本
        val hash = contentHash(data)
        for (song in _songs.value) {
            val file = song.file ?: continue
            // 先比大小再算哈希：大小不同内容必不同，
            // 避免每次导入把整个曲库读一遍
            if (file.isFile && file.length() == data.size.toLong() &&
                contentHash(file) == hash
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
        hexDigest(
            java.security.MessageDigest.getInstance("SHA-256").digest(data)
        )

    /** 流式哈希：64KB 分块读，不把整文件读进内存（去重比对用）。 */
    private fun contentHash(file: File): String {
        val digest = java.security.MessageDigest.getInstance("SHA-256")
        file.inputStream().buffered().use { input ->
            val buffer = ByteArray(64 * 1024)
            while (true) {
                val read = input.read(buffer)
                if (read < 0) break
                digest.update(buffer, 0, read)
            }
        }
        return hexDigest(digest.digest())
    }

    private fun hexDigest(bytes: ByteArray): String =
        bytes.joinToString("") { "%02x".format(it.toInt() and 0xFF) }

    // 回收站：删曲只移入 directory/trash/（时间戳前缀防重名），
    // 可在设置「文件与存储」恢复或清空，不再直接删文件。
    private val trashDirectory: File
        get() {
            val dir = File(directory, "trash")
            if (!dir.exists()) dir.mkdirs()
            return dir
        }

    private fun trashOriginalName(trashed: File): String =
        trashed.name.replaceFirst(Regex("^\\d+_"), "")

    /** 回收站曲目标题（去掉时间戳前缀与扩展名）。 */
    fun trashTitle(trashed: File): String =
        File(trashOriginalName(trashed)).nameWithoutExtension

    fun trashFiles(): List<File> =
        trashDirectory.listFiles()
            ?.filter {
                it.isFile &&
                    it.extension.lowercase() in listOf("mid", "midi")
            }
            ?.sortedByDescending { it.lastModified() }
            ?: emptyList()

    fun delete(song: Song) {
        val file = song.file ?: return
        ioScope.launch {
          synchronized(fileOpLock) {
            val dest = File(
                trashDirectory,
                "${System.currentTimeMillis()}_${file.name}",
            )
            var target = dest
            var counter = 2
            while (target.exists()) {
                target = File(
                    trashDirectory,
                    "${dest.nameWithoutExtension} $counter.${dest.extension}",
                )
                counter++
            }
            // 移入失败（存储异常）宁可留在曲库，也不直接删文件
            if (!file.renameTo(target)) {
                runCatching {
                    file.copyTo(target, overwrite = false)
                    file.delete()
                }.onFailure { target.delete() }
            }
            reload()
          }
        }
    }

    /** 从回收站恢复一首（同名自动加序号），成功返回 true。 */
    fun restoreTrash(trashed: File): Boolean =
        synchronized(fileOpLock) { restoreTrashLocked(trashed) }

    private fun restoreTrashLocked(trashed: File): Boolean {
        if (!trashed.isFile) return false
        val original = trashOriginalName(trashed)
        var dest = File(directory, original)
        var counter = 2
        while (dest.exists()) {
            val base = original.substringBeforeLast('.')
            val ext = original.substringAfterLast('.', "mid")
            dest = File(directory, "$base $counter.$ext")
            counter++
        }
        val moved = trashed.renameTo(dest) || runCatching {
            trashed.copyTo(dest, overwrite = false)
            trashed.delete()
            true
        }.getOrDefault(false)
        if (moved) {
            // 恢复时同名加了序号：收藏/最近/断点/每轨音色
            // 从原路径迁移到新路径，不留在旧 id 上被 prune 清掉
            val originalPath = File(directory, original).absolutePath
            if (dest.absolutePath != originalPath) {
                PlaybackMemory.migrate(originalPath, dest.absolutePath)
                ChannelTimbreStore.migrate(
                    appContext, originalPath, dest.absolutePath,
                )
            }
            reload()
        }
        return moved
    }

    /** 清空回收站（真删文件），返回删除个数。 */
    fun emptyTrash(): Int = synchronized(fileOpLock) {
        var removed = 0
        trashDirectory.listFiles()?.forEach { file ->
            if (file.isFile && file.delete()) removed++
        }
        if (removed > 0) reload()
        removed
    }

    /** 重命名曲目文件（26.3.7 文件管理）：清洗非法字符、
     *  同名自动加序号、收藏/最近/断点记忆迁移。失败返回 null。 */
    fun rename(song: Song, newTitle: String): Song? =
        synchronized(fileOpLock) { renameLocked(song, newTitle) }

    private fun renameLocked(song: Song, newTitle: String): Song? {
        val file = song.file ?: return null
        val cleaned = newTitle.replace(Regex("[/\\\\:*?\"<>|]"), " ")
            .trim()
        if (cleaned.isEmpty() || cleaned == song.title) return song
        val ext = file.extension.ifBlank { "mid" }
        var dest = File(directory, "$cleaned.$ext")
        var counter = 2
        while (dest.exists()) {
            dest = File(directory, "$cleaned $counter.$ext")
            counter++
        }
        if (!file.renameTo(dest)) return null
        PlaybackMemory.migrate(song.id, dest.absolutePath)
        ChannelTimbreStore.migrate(appContext, song.id, dest.absolutePath)
        reload()
        return _songs.value.firstOrNull { it.id == dest.absolutePath }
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
    // 每轨音色：通道 -> "noteblock" 或音色库 id；缺省 = 跟随全局
    // （全局 = soundMode + soundFontId）。切歌 load 时清空。
    val channelTimbres: Map<Int, String> = emptyMap(),
    // 每轨用户音量乘子 0..1（混音台滑杆），缺省 1
    val channelUserVolumes: Map<Int, Float> = emptyMap(),
    // 每轨用户声像偏移 -1..1（混音台 Pan，叠加在曲目 CC10 之上），缺省 0
    val channelUserPans: Map<Int, Float> = emptyMap(),
    val soundMode: SoundMode = SoundMode.NOTEBLOCK,
    // 当前选用的音色库（真实乐器模式生效）与加载中标记
    val soundFontId: String = SoundFontStore.TIMGM6MB_ID,
    val soundFontName: String = "TimGM6mb（内置）",
    val soundFontLoading: Boolean = false,
    val errorMessage: String? = null,
)

/**
 * 播放引擎（单例，Activity 与前台服务共用）。
 *
 * 发声：SF2 音色库（随包 TimGM6mb / 下载大库 / 导入库）+
 * TinySoundFont 渲染 PCM，AudioTrack 流式播放；
 * 本类按解析出的事件表调度 note/program/CC/pitch bend，采样级分段渲染。
 * 所有控制操作串行化到单线程 executor，渲染在独立线程，避免竞态。
 */
object PlayerEngine {
    /** 音量下限统一口径（26.4.0）：横滑杆/竖推子/引擎钳制/
     *  落盘全部最低 0.05，真静音走 M 静音键，不靠推子归零。 */
    const val MIN_VOLUME = 0.05f
    private const val SAMPLE_RATE = 44100
    // 2048 帧 ≈ 46ms/块：块太小则 JNI/write 调用频繁且抗抖动差
    private const val CHUNK_FRAMES = 2048
    private const val TAIL_SECONDS = 0.8
    // 当前曲目有效音色中不同 SF2 库上限（音符盒不占名额）
    private const val MAX_SOUND_FONTS = 3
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
    // 锚点三元组整体快照发布：旧版三个 @Volatile 分开写，UI 读到
    // 新位置+旧时间戳时进度会瞬跳一截（竞态）
    private data class Anchor(
        val position: Double, val nanos: Long, val playing: Boolean,
    )
    @Volatile private var anchor = Anchor(0.0, 0L, false)
    private val anchorPlaying: Boolean get() = anchor.playing

    /** 当前播放进度（秒），UI 帧时钟调用，不走 StateFlow。 */
    fun positionNow(): Double {
        val snap = anchor
        if (!snap.playing) {
            return if (lastPosition.isFinite()) maxOf(0.0, lastPosition)
            else 0.0
        }
        val elapsed = (System.nanoTime() - snap.nanos) / 1_000_000_000.0
        val duration = _state.value.duration
        val safeRate = if (rate.isFinite()) rate.toDouble() else 1.0
        val pos = snap.position + elapsed * safeRate
        if (!pos.isFinite()) return maxOf(0.0, snap.position)
        return if (duration > 0 && duration.isFinite()) {
            pos.coerceIn(0.0, duration)
        } else {
            maxOf(0.0, pos)
        }
    }

    private fun setAnchor(position: Double, playing: Boolean) {
        // NaN/Inf 进度绝不入锚点：一旦写入，后续 positionNow/seek
        // 全部被污染且 coerceIn 对 NaN 不生效
        val safe = if (position.isFinite()) maxOf(0.0, position) else 0.0
        anchor = Anchor(safe, System.nanoTime(), playing)
        lastPosition = safe
        _positionFlow.value = safe
    }

    private lateinit var appContext: Context
    private val controlExecutor = Executors.newSingleThreadExecutor { runnable ->
        Thread(runnable, "midi-control").apply { isDaemon = true }
    }
    // 非播放试听的 PCM 渲染专用线程：旧版在 control 线程阻塞写
    // 约 0.9 秒，期间暂停/切歌/音量全部排队等它播完
    private val previewExecutor = Executors.newSingleThreadExecutor { runnable ->
        Thread(runnable, "midi-preview").apply { isDaemon = true }
    }
    // 试听代际：开播/停渲染/焦点丢失时递增，试听渲染逐块自检放弃
    private val previewGeneration =
        java.util.concurrent.atomic.AtomicInteger(0)
    // 非播放试听任务句柄：开播前必须等它清理完，否则试听线程与
    // 渲染线程并发进 native，且其 finally 的 soundsOff/状态恢复
    // 会误杀新曲同通道声部、覆盖新曲通道跟踪状态
    @Volatile private var previewFuture: java.util.concurrent.Future<*>? =
        null

    /**
     * 作废试听并等试听线程退出（control 线程调用）。
     * 返回 false = 超时未退，调用方不得启渲染与它并发进 native。
     */
    private fun cancelPreviewAndWait(): Boolean {
        previewGeneration.incrementAndGet()
        val future = previewFuture ?: return true
        if (future.isDone) return true
        return try {
            future.get(2, java.util.concurrent.TimeUnit.SECONDS)
            true
        } catch (_: java.util.concurrent.TimeoutException) {
            false
        } catch (_: InterruptedException) {
            Thread.currentThread().interrupt()
            false
        } catch (_: Exception) {
            // 试听任务自身已处理异常，finally 清理已跑完
            true
        }
    }
    // 音色库加载专用线程：大库解析在 control 线程会冻住暂停/切歌；
    // 代际作废过期加载（连选两库/加载中删库/切模式时旧结果不生效）
    private val fontLoadExecutor = Executors.newSingleThreadExecutor { runnable ->
        Thread(runnable, "midi-font-load").apply { isDaemon = true }
    }
    private val fontLoadToken =
        java.util.concurrent.atomic.AtomicInteger(0)

    @Volatile
    private var playlist: List<Song> = emptyList()

    @Volatile
    private var mutedChannels: Set<Int> = emptySet()

    @Volatile
    private var soloChannels: Set<Int> = emptySet()

    // 每轨用户音量乘子（混音台），渲染线程读、控制线程写
    // 写时拷贝快照：UI 写、渲染/控制读，裸 FloatArray 元素写无可见性保证
    @Volatile private var userVolumes = FloatArray(16) { 1f }
    // 滑杆拖动高频回调合并：任务执行时读最新值，已排队就不重复排
    private val masterVolumeScheduled =
        java.util.concurrent.atomic.AtomicBoolean(false)
    private val channelVolumeScheduled =
        Array(16) { java.util.concurrent.atomic.AtomicBoolean(false) }
    // 每轨用户声像偏移 -1..1（混音台 Pan），渲染/控制线程读、UI 写
    @Volatile private var userPans = FloatArray(16)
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

    // 多音色引擎：每套 SF2 库一个 TinySoundFont 句柄（fontId -> handle），
    // 音符盒句柄独立；事件按通道有效音色路由，渲染 renderMix 求和。
    // 渲染线程 dispatch 读、控制线程写，用 ConcurrentHashMap；
    // destroy 只在渲染线程已停时做（prune/reconcile 调用方保证）。
    private val fontHandles =
        java.util.concurrent.ConcurrentHashMap<String, Long>()
    @Volatile private var noteBlockHandle: Long = 0L
    // renderChunk 快照（句柄集合变化时控制线程刷新，渲染线程只读引用）
    @Volatile private var renderFontHandles: LongArray = LongArray(0)
    @Volatile private var renderNoteBlockHandle: Long = 0L
    // 每轨音色镜像（与 PlayerState.channelTimbres 同步，渲染线程读）
    @Volatile
    private var channelTimbres: Map<Int, String> = emptyMap()

    private lateinit var soundFontStore: SoundFontStore
    @Volatile
    private var selectedFont: SoundFontEntry? = null
    // 预热单线程池；destroy 某库句柄前必须等它自己的预热结束
    // （native 不持锁触页），按库分别记 Future
    private val prewarmExecutor = Executors.newSingleThreadExecutor { runnable ->
        Thread(runnable, "midi-prewarm").apply { isDaemon = true }
    }
    private val prewarmFutures =
        java.util.concurrent.ConcurrentHashMap<
            String, java.util.concurrent.Future<*>>()

    @Volatile
    private var soundMode: SoundMode = SoundMode.NOTEBLOCK

    // 通道状态跟踪（音符盒模式发声与静音恢复共用；渲染线程写、控制线程读）
    private val channelPrograms = IntArray(16)
    private val channelVolumes = FloatArray(16) { 100f / 127f }
    private val channelExpressions = FloatArray(16) { 1f }
    private val channelPans = FloatArray(16)
    private val channelBends = FloatArray(16)
    private val channelPedals = BooleanArray(16)
    @Volatile private var renderThread: Thread? = null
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
        // 以渲染线程存活为准而非 isPlaying：播完回调未到时 isPlaying
        // 仍为 true 但线程已死，旧版把操作排进无人 drain 的队列，
        // 下一首开播才突然执行（试听音/旧音量串到新曲）；反之停渲染
        // 超时僵尸线程还活着时 isPlaying 已 false，旧版直接在控制
        // 线程并发进 native。线程活着就排队（僵尸的队列由下一次
        // stop/start 清掉，宁可丢一次控制也不并发），死了才直执行。
        if (renderThread?.isAlive == true) {
            synthOps.add(op)
            // 封顶防堆积：渲染线程异常停滞时滑杆高频操作不无限涨内存，
            // 只保留最新一批（旧操作已被新值覆盖）
            while (synthOps.size > 256) synthOps.poll()
        } else {
            op()
        }
    }

    private fun drainSynthOps() {
        // 每块有界 drain：操作里再排操作/高频滑杆时不许饿死渲染
        var budget = 512
        while (budget-- > 0) {
            val op = synthOps.poll() ?: break
            try {
                op()
            } catch (_: Exception) {
                // 单个控制操作失败不拖垮渲染线程
            }
        }
    }
    @Volatile private var audioFocusRequest: AudioFocusRequest? = null
    // 焦点回调在系统线程、play/pause 在控制线程：原子标记防竞态
    private val resumeOnFocusGain =
        java.util.concurrent.atomic.AtomicBoolean(false)
    // duck 乘子（0..1）：只在收到 CAN_DUCK 回调时压低（系统自动
    // duck 时不回调、不会双重压低），GAIN 时恢复；不改用户主音量
    @Volatile private var duckFactor: Float = 1f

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
            // 主音量自愈（26.3.8 真机无声）：持久化被写成 0/NaN 时
            // 恢复 80% 并落盘；其余钳到下限 0.05（落盘下限
            // 与推子一致，旧版存的近零值启动即抬回 0.05）
            val savedVolume = prefs.getFloat(PREF_MASTER_VOLUME, 1f)
            masterVolume = if (!savedVolume.isFinite() ||
                savedVolume < 0.02f
            ) {
                0.8f
            } else {
                savedVolume.coerceIn(MIN_VOLUME, 1f)
            }
            if (masterVolume != savedVolume) {
                prefs.edit().putFloat(PREF_MASTER_VOLUME, masterVolume)
                    .apply()
            }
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
                PREF_SOUNDFONT, SoundFontStore.TIMGM6MB_ID
            )
            // 列表异步扫描，先按 id 占位。保存的全局库若是未下载的
            // 大库（新版改为按需下载）或已不存在的导入库：直接切到
            // 随包 TimGM6mb 并提示一次、落盘，不留「选中却播不了」
            // 的悬空状态；下载后在音色窗重新选用即可。
            val restored = soundFontStore.entryForSavedId(savedFontId)
            val restoredUsable = restored.isAvailable
            selectedFont = if (restoredUsable) {
                restored
            } else {
                soundFontStore.fallbackEntry()
            }
            if (!restoredUsable && savedFontId != null &&
                savedFontId != SoundFontStore.TIMGM6MB_ID
            ) {
                prefs.edit()
                    .putString(PREF_SOUNDFONT, SoundFontStore.TIMGM6MB_ID)
                    .apply()
            }
            _state.update {
                it.copy(
                    soundFontId = selectedFont!!.id,
                    soundFontName = selectedFont!!.name,
                    errorMessage = if (!restoredUsable &&
                        savedFontId != null &&
                        savedFontId != SoundFontStore.TIMGM6MB_ID
                    ) {
                        if (restored.isDownloadable) {
                            "「${restored.shortName}」尚未下载（新版大库" +
                                "改为按需下载），已先切到随包的 " +
                                "TimGM6mb，可在音色窗下载后选用"
                        } else {
                            "保存的音色库已不存在，已切到随包的 TimGM6mb"
                        }
                    } else {
                        it.errorMessage
                    },
                )
            }
            // 只预提取随包 asset 库（TimGM6mb），首次切真实乐器
            // 不用等拷贝；assets 缺失（开发包）只跳过，不影响其余
            Thread({
                for (entry in soundFontStore.builtinEntries()) {
                    if (entry.assetName == null) continue
                    try {
                        extractBuiltinLocked(entry)
                    } catch (_: Exception) {
                    }
                }
            }, "midi-sf-extract").apply { isDaemon = true }.start()
        }
    }

    /** 音色库管理（列表/导入进度），UI 订阅用。 */
    fun soundFonts(): SoundFontStore = soundFontStore

    /**
     * 切换全局音色（音符盒/真实乐器），保持播放位置与状态，选择持久化。
     * 单独指定过音色的轨不受影响；若跟随全局的轨换过去会超 3 套
     * 上限，拒绝并提示，保持原模式。
     */
    fun setSoundMode(mode: SoundMode) {
        // 全程走 control 串行队列：旧版在 UI 线程先改 soundMode/
        // 状态/持久化再排队复检，快速连点或与切库/切歌并发时
        // 顺序会乱（状态与实际路由不一致）。排队后按序生效。
        controlExecutor.execute {
            if (mode == soundMode) return@execute
            // 切模式作废进行中的选库加载，防加载完把模式切回去
            fontLoadToken.incrementAndGet()
            _state.update { it.copy(soundFontLoading = false) }
            val newGlobal = if (mode == SoundMode.NOTEBLOCK) {
                NOTEBLOCK_TIMBRE_ID
            } else {
                selectedFont?.id ?: SoundFontStore.TIMGM6MB_ID
            }
            if (exceedsFontLimit(channelTimbres, newGlobal)) {
                reportError(fontLimitMessage(channelTimbres, newGlobal))
                return@execute
            }
            val wasPlaying = _state.value.isPlaying
            if (wasPlaying && !stopRenderOrReport()) return@execute
            soundMode = mode
            _state.update { it.copy(soundMode = mode) }
            if (::appContext.isInitialized) {
                appContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                    .edit().putString(PREF_SOUND_MODE, mode.name).apply()
            }
            if (wasPlaying) {
                _state.update { it.copy(isPlaying = false) }
                startLocked(fromPosition = lastPosition)
            } else {
                // 切库后不再需要的句柄立即释放，不等下次播放
                pruneUnneededHandlesLocked()
            }
        }
    }

    fun setPlaylist(songs: List<Song>) {
        playlist = songs.toList()
    }

    fun clearError() {
        _state.update { it.copy(errorMessage = null) }
    }

    private fun reportError(message: String) {
        _state.update { it.copy(errorMessage = message, isPreparing = false) }
    }

    // MARK: - 多音色路由（全局 / 每轨 / 3 套上限）

    /** 全局音色 id："noteblock" 或当前选中音色库 id。 */
    private fun globalTimbreId(): String =
        if (soundMode == SoundMode.NOTEBLOCK) {
            NOTEBLOCK_TIMBRE_ID
        } else {
            selectedFont?.id ?: SoundFontStore.TIMGM6MB_ID
        }

    /** 通道有效音色：每轨指定优先，缺省跟随全局。 */
    private fun effectiveTimbreId(
        channel: Int,
        timbres: Map<Int, String> = channelTimbres,
        global: String = globalTimbreId(),
    ): String = timbres[channel] ?: global

    /** 当前曲目通道在给定（每轨, 全局）下用到的不同 SF2 库集合。 */
    private fun fontIdsInUse(
        timbres: Map<Int, String>,
        global: String,
    ): Set<String> {
        val parsed = _state.value.parsed ?: return emptySet()
        return parsed.channels
            .map { effectiveTimbreId(it.channel, timbres, global) }
            .filter { it != NOTEBLOCK_TIMBRE_ID }
            .toSet()
    }

    /** 需要句柄的库集合：无曲目时只保留全局库（试听用）。 */
    private fun neededFontIds(): Set<String> {
        if (_state.value.parsed == null) {
            val global = globalTimbreId()
            return if (global == NOTEBLOCK_TIMBRE_ID) {
                emptySet()
            } else {
                setOf(global)
            }
        }
        return fontIdsInUse(channelTimbres, globalTimbreId())
    }

    /** 拟变更是否超 3 套上限（无曲目不超：切歌会清空每轨指定）。 */
    private fun exceedsFontLimit(
        timbres: Map<Int, String>,
        global: String,
    ): Boolean = fontIdsInUse(timbres, global).size > MAX_SOUND_FONTS

    private fun fontLimitMessage(
        timbres: Map<Int, String>,
        global: String,
    ): String {
        val names = fontIdsInUse(timbres, global)
            .joinToString("、") { timbreShortName(it) }
        return "同时最多加载 $MAX_SOUND_FONTS 套音色库：" +
            "这样会用到 ${fontIdsInUse(timbres, global).size} 套（$names）。" +
            "请先把某轨改回跟随全局或音符盒，再重试。"
    }

    /** 音色 id -> 短名（标签/提示用，不依赖列表扫描完成）。 */
    private fun timbreShortName(timbreId: String): String = when {
        timbreId == NOTEBLOCK_TIMBRE_ID -> "音符盒"
        SoundFontStore.builtinShortName(timbreId) != null ->
            SoundFontStore.builtinShortName(timbreId)!!
        timbreId.startsWith("custom:") ->
            timbreId.removePrefix("custom:").removeSuffix(".sf2")
        else -> timbreId
    }

    /** 通道当前路由的 TSF 句柄；音符盒通道/未加载返回 0。 */
    private fun fontHandleForChannel(channel: Int): Long {
        val timbre = effectiveTimbreId(channel)
        if (timbre == NOTEBLOCK_TIMBRE_ID) return 0L
        return fontHandles[timbre] ?: 0L
    }

    private fun isNoteBlockChannel(channel: Int): Boolean =
        effectiveTimbreId(channel) == NOTEBLOCK_TIMBRE_ID

    /** 停掉某通道正在响的音（按其有效音色路由）。 */
    private fun soundsOffRouted(channel: Int) {
        if (isNoteBlockChannel(channel)) {
            if (noteBlockHandle != 0L) {
                NoteBlockSynth.soundsOff(noteBlockHandle, channel)
            }
        } else {
            val handle = fontHandleForChannel(channel)
            if (handle != 0L) NativeSynth.soundsOff(handle, channel)
        }
    }

    private fun updateRenderSnapshot() {
        renderFontHandles = fontHandles.values.toLongArray()
        renderNoteBlockHandle = noteBlockHandle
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
            val settledPosition = positionNow()
            if (!stopRenderOrReport()) return@execute
            try {
                val data = song.file?.readBytes()
                    ?: throw MidiParseException("这不是有效的 MIDI 文件")
                val parsed = ParsedMidi.parse(data)
                mutedChannels = emptySet()
                soloChannels = emptySet()
                // 每轨音色落盘恢复（该曲自己的指定）：通道不存在/
                // 库已删或未下载的条目丢弃并回写清洗；超 3 套
                // 上限整组回退跟随全局，不带病加载
                val savedTimbres = ChannelTimbreStore.load(appContext, song.id)
                val validTimbres = savedTimbres.filter { (channel, timbre) ->
                    parsed.channels.any { it.channel == channel } &&
                        (timbre == NOTEBLOCK_TIMBRE_ID ||
                            entryForFontId(timbre)?.isAvailable == true)
                }
                channelTimbres = if (
                    exceedsFontLimit(validTimbres, globalTimbreId())
                ) {
                    emptyMap()
                } else {
                    validTimbres
                }
                if (channelTimbres != savedTimbres) {
                    ChannelTimbreStore.save(
                        appContext, song.id, channelTimbres,
                    )
                }
                userVolumes = FloatArray(16) { 1f }
                userPans = FloatArray(16)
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
                        channelTimbres = channelTimbres,
                        channelUserVolumes = emptyMap(),
                        channelUserPans = emptyMap(),
                        abStart = null,
                        abEnd = null,
                        errorMessage = null,
                    )
                }
                // 上一首每轨音色占用的库若新曲不再需要，立即释放
                pruneUnneededHandlesLocked()
                if (autoplay) startLocked(fromPosition = startAt)
            } catch (e: Exception) {
                // 切曲失败：旧渲染已停，isPlaying/锚点必须清掉，
                // 否则界面还显示播放中、进度假走
                setAnchor(settledPosition, playing = false)
                _state.update { it.copy(isPlaying = false) }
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
        if (!time.isFinite()) return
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
                    if (!stopRenderOrReport()) {
                        pendingSeek.set(null)
                        break
                    }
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
        if (!rate.isFinite()) rate = 1.0f
        rate = speeds.firstOrNull { it > rate + 0.001f } ?: speeds[0]
        if (anchorPlaying) setAnchor(settled, playing = true)
        _state.update { it.copy(rate = rate) }
        PlaybackService.refresh(appContext)
    }

    /** 停止：暂停并回到开头（保留当前曲目）。 */
    fun stop() {
        controlExecutor.execute {
            stopRenderOrReport()
            _state.value.currentSong?.let {
                PlaybackMemory.saveResume(it.id, 0.0, _state.value.duration)
            }
            setAnchor(0.0, playing = false)
            _state.update { it.copy(isPlaying = false) }
            PlaybackService.refresh(appContext)
        }
    }

    fun setSpeed(newRate: Float) {
        if (!newRate.isFinite() || newRate < 0.5f || newRate > 1.5f) return
        val settled = positionNow()
        rate = newRate
        if (anchorPlaying) setAnchor(settled, playing = true)
        _state.update { it.copy(rate = rate) }
        PlaybackService.refresh(appContext)
    }

    /** 睡眠定时：minutes 为 null 关闭；到时暂停并保留断点。 */
    fun setSleepTimer(minutes: Int?) {
        val safe = minutes?.coerceIn(1, 24 * 60)
        sleepRemaining = safe?.let { it * 60.0 }
        _state.update { it.copy(sleepMinutes = safe) }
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
     * 钢琴卷帘琴键试听：用该通道的有效音色（每轨指定优先，否则全局）
     * 触发一个音。播放中直接混进对应合成器（不改通道乐器）；未播放时
     * 临时渲染约 0.9 秒 PCM 播出。全部走 control 串行队列。
     */
    fun previewNote(channel: Int, program: Int, pitch: Int) {
        val ch = channel.coerceIn(0, 15)
        val notePitch = pitch.coerceIn(0, 127)
        val prog = program.coerceIn(0, 127)
        controlExecutor.execute {
            try {
                val timbre = effectiveTimbreId(ch)
                val fontHandle = if (timbre == NOTEBLOCK_TIMBRE_ID) {
                    ensureNoteBlockLocked()
                    0L
                } else {
                    ensureFontHandleLocked(timbre)
                }
                if (_state.value.isPlaying) {
                    // 播放中试听的 native 调用排队到渲染线程，不并发
                    postSynthOp {
                        // 试听走空闲通道：旧版同通道同音高叠加双声部，
                        // 且 600ms 后的 noteOff 会掐掉正在播的原音。
                        // 空闲通道挂在同一引擎上（同库句柄/音符盒）。
                        val used = _state.value.parsed?.channels
                            ?.map { it.channel }?.toSet().orEmpty()
                        val spare = (15 downTo 0).firstOrNull {
                            it != 9 && it !in used
                        } ?: ch
                        // 600ms 后释放时校验代际：期间切歌/暂停/重播
                        // 已 reset 合成器，旧释放不许误杀新曲同通道
                        val previewGenAtOn = previewGeneration.get()
                        if (fontHandle != 0L) {
                            val savedProgram = channelPrograms[spare]
                            val savedVolume = channelVolumes[spare]
                            val savedExpression = channelExpressions[spare]
                            if (spare != ch) {
                                NativeSynth.setPreset(
                                    fontHandle, spare, prog, false,
                                )
                                NativeSynth.control(
                                    fontHandle, spare, 7,
                                    previewVolumeValue(ch),
                                )
                                NativeSynth.control(fontHandle, spare, 11, 127)
                            }
                            val onPitch = shiftedPitch(spare, notePitch)
                            if (onPitch != null) {
                                NativeSynth.noteOn(
                                    fontHandle, spare, onPitch, 100,
                                )
                            }
                            schedulePreviewNoteOff {
                                if (previewGenAtOn !=
                                    previewGeneration.get()
                                ) {
                                    return@schedulePreviewNoteOff
                                }
                                if (onPitch != null &&
                                    fontHandles[timbre] == fontHandle
                                ) {
                                    NativeSynth.noteOff(
                                        fontHandle, spare, onPitch,
                                    )
                                    if (spare != ch) {
                                        // 恢复借用通道 preset/CC，
                                        // 试听不污染合成器状态
                                        NativeSynth.setPreset(
                                            fontHandle, spare,
                                            savedProgram, spare == 9,
                                        )
                                        NativeSynth.control(
                                            fontHandle, spare, 7,
                                            scaledVolumeValue(
                                                spare,
                                                (savedVolume * 127f)
                                                    .roundToInt(),
                                            ),
                                        )
                                        NativeSynth.control(
                                            fontHandle, spare, 11,
                                            (savedExpression * 127f)
                                                .roundToInt()
                                                .coerceIn(0, 127),
                                        )
                                    }
                                }
                            }
                        } else {
                            val savedProgram = channelPrograms[spare]
                            val savedVolume = channelVolumes[spare]
                            val savedExpression = channelExpressions[spare]
                            val savedPan = channelPans[spare]
                            val savedBend = channelBends[spare]
                            channelPrograms[spare] = prog
                            channelVolumes[spare] = channelVolumes[ch]
                            channelExpressions[spare] =
                                channelExpressions[ch]
                            channelPans[spare] = channelPans[ch]
                            channelBends[spare] = channelBends[ch]
                            // 音高在触发时捕获：600ms 内移调的话
                            // 按新移调重算 noteOff 会关错音高、旧音粘住
                            val onPitch = shiftedPitch(spare, notePitch)
                            noteBlockNoteOn(spare, notePitch, 100)
                            val handle = noteBlockHandle
                            schedulePreviewNoteOff {
                                if (previewGenAtOn !=
                                    previewGeneration.get()
                                ) {
                                    return@schedulePreviewNoteOff
                                }
                                if (onPitch != null &&
                                    noteBlockHandle == handle && handle != 0L
                                ) {
                                    NoteBlockSynth.noteOff(
                                        handle, spare, onPitch,
                                    )
                                }
                                channelPrograms[spare] = savedProgram
                                channelVolumes[spare] = savedVolume
                                channelExpressions[spare] = savedExpression
                                channelPans[spare] = savedPan
                                channelBends[spare] = savedBend
                            }
                        }
                    }
                    return@execute
                }
                // 非播放试听同样走空闲通道并保存/恢复跟踪状态：
                // 旧版直接改原通道 preset/CC7 与 channelPrograms，
                // 试听后暂停状态被污染（恢复播放前界面/混音口径全错）
                val used = _state.value.parsed?.channels
                    ?.map { it.channel }?.toSet().orEmpty()
                val spare = (15 downTo 0).firstOrNull {
                    it != 9 && it !in used
                } ?: ch
                if (!requestAudioFocus()) {
                    reportError("音频焦点被占用（如通话中），试听已取消")
                    return@execute
                }
                val previewGen = previewGeneration.incrementAndGet()
                // 渲染移到试听线程：control 队列不被阻塞写拖住，
                // 用户中途点播放/切歌时靠代际逐块放弃并清理
                previewFuture = previewExecutor.submit(Runnable {
                    // 已被开播/新试听作废且还没开跑：不碰 native 与
                    // 通道状态直接退出（开跑后由开播方等本任务清理完）
                    if (previewGen != previewGeneration.get()) {
                        return@Runnable
                    }
                    // saved 在试听线程内捕获：单线程池保证上一试听
                    // 清理恢复完才跑本任务，控制线程提前捕获会把
                    // 上一试听改过的通道状态当原值恢复、污染跟踪
                    val savedProgram = channelPrograms[spare]
                    val savedVolume = channelVolumes[spare]
                    val savedExpression = channelExpressions[spare]
                    val savedPan = channelPans[spare]
                    val savedBend = channelBends[spare]
                    try {
                        if (fontHandle != 0L) {
                            NativeSynth.setPreset(
                                fontHandle, spare, prog, spare == 9,
                            )
                            NativeSynth.control(
                                fontHandle, spare, 7,
                                previewVolumeValue(ch),
                            )
                            NativeSynth.control(fontHandle, spare, 11, 127)
                        } else {
                            channelPrograms[spare] = prog
                            channelVolumes[spare] = channelVolumes[ch]
                            channelExpressions[spare] =
                                channelExpressions[ch]
                            channelPans[spare] = channelPans[ch]
                            channelBends[spare] = channelBends[ch]
                        }
                        val minBuffer = AudioTrack.getMinBufferSize(
                            SAMPLE_RATE,
                            AudioFormat.CHANNEL_OUT_STEREO,
                            AudioFormat.ENCODING_PCM_16BIT,
                        )
                        if (minBuffer <= 0) {
                            throw MidiParseException("音频输出不可用")
                        }
                        val track = AudioTrack.Builder()
                            .setAudioAttributes(
                                AudioAttributes.Builder()
                                    .setUsage(AudioAttributes.USAGE_MEDIA)
                                    .setContentType(
                                        AudioAttributes.CONTENT_TYPE_MUSIC
                                    )
                                    .build()
                            )
                            .setAudioFormat(
                                AudioFormat.Builder()
                                    .setSampleRate(SAMPLE_RATE)
                                    .setEncoding(
                                        AudioFormat.ENCODING_PCM_16BIT
                                    )
                                    .setChannelMask(
                                        AudioFormat.CHANNEL_OUT_STEREO
                                    )
                                    .build()
                            )
                            .setBufferSizeInBytes(
                                maxOf(minBuffer * 2, 24_576)
                            )
                            .setTransferMode(AudioTrack.MODE_STREAM)
                            .build()
                        if (track.state != AudioTrack.STATE_INITIALIZED) {
                            track.release()
                            throw MidiParseException("音频输出初始化失败")
                        }
                        try {
                            val buffer = ByteBuffer
                                .allocateDirect(CHUNK_FRAMES * 2 * 2)
                                .order(ByteOrder.nativeOrder())
                            val onPitch = shiftedPitch(spare, notePitch)
                            if (fontHandle != 0L) {
                                if (onPitch != null) {
                                    NativeSynth.noteOn(
                                        fontHandle, spare, onPitch, 100,
                                    )
                                }
                            } else {
                                noteBlockNoteOn(spare, notePitch, 100)
                            }
                            track.play()
                            val totalChunks = 20
                            for (chunk in 0 until totalChunks) {
                                if (previewGen != previewGeneration.get()) {
                                    break
                                }
                                if (chunk == 12) {
                                    // 两模式都要 noteOff：音符盒长音
                                    // 不释放会一直保持 sustain
                                    if (onPitch == null) {
                                        // 移调越界未触发，无需释放
                                    } else if (fontHandle != 0L) {
                                        NativeSynth.noteOff(
                                            fontHandle, spare, onPitch,
                                        )
                                    } else if (noteBlockHandle != 0L) {
                                        NoteBlockSynth.noteOff(
                                            noteBlockHandle, spare, onPitch,
                                        )
                                    }
                                }
                                renderChunk(buffer, 0, CHUNK_FRAMES)
                                buffer.clear()
                                var written = 0
                                while (written < CHUNK_FRAMES * 4) {
                                    val result = track.write(
                                        buffer,
                                        CHUNK_FRAMES * 4 - written,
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
                        reportError(
                            "试听失败：${e.message ?: "未知错误"}"
                        )
                    } finally {
                        // 清理试听声部并恢复借用通道状态，不污染播放；
                        // 句柄已被删除/销毁时 native 侧查不到即 no-op
                        if (fontHandle != 0L) {
                            if (fontHandles[timbre] == fontHandle) {
                                NativeSynth.soundsOff(fontHandle, spare)
                                NativeSynth.setPreset(
                                    fontHandle, spare, savedProgram,
                                    spare == 9,
                                )
                                NativeSynth.control(
                                    fontHandle, spare, 7,
                                    scaledVolumeValue(
                                        spare,
                                        (savedVolume * 127f).roundToInt(),
                                    ),
                                )
                                NativeSynth.control(
                                    fontHandle, spare, 11,
                                    (savedExpression * 127f)
                                        .roundToInt().coerceIn(0, 127),
                                )
                            }
                        } else if (noteBlockHandle != 0L) {
                            NoteBlockSynth.soundsOff(
                                noteBlockHandle, spare,
                            )
                        }
                        channelPrograms[spare] = savedProgram
                        channelVolumes[spare] = savedVolume
                        channelExpressions[spare] = savedExpression
                        channelPans[spare] = savedPan
                        channelBends[spare] = savedBend
                    }
                })
            } catch (e: Exception) {
                reportError("试听失败：${e.message ?: "未知错误"}")
            }
        }
    }

    /** 试听 CC7：按原通道用户音量×主音量×duck，与播放口径一致。 */
    private fun previewVolumeValue(channel: Int): Int {
        val scaled = 100f * userVolumes[channel] * masterVolume * duckFactor
        return if (scaled.isFinite()) {
            scaled.roundToInt().coerceIn(0, 127)
        } else {
            0
        }
    }

    /** 播放中试听 600ms 后释放（经 control 队列再排到渲染线程）。 */
    private fun schedulePreviewNoteOff(off: () -> Unit) {
        Thread({
            try {
                Thread.sleep(600)
            } catch (_: Exception) {
            }
            controlExecutor.execute { postSynthOp(off) }
        }, "midi-preview-off").apply { isDaemon = true }.start()
    }

    /**
     * 移调 ±12 半音（鼓轨不移），播放中可调：先停掉旧音高正在响的音
     * 防粘音，再按新音高补触发当前长音。持久化。
     */
    fun setTranspose(semitones: Int) {
        val clamped = semitones.coerceIn(-12, 12)
        if (clamped == _state.value.transpose) return
        _state.update { it.copy(transpose = clamped) }
        if (::appContext.isInitialized) {
            appContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                .edit().putInt(PREF_TRANSPOSE, clamped).apply()
        }
        controlExecutor.execute {
            postSynthOp {
            // 内部 transpose 与停旧音/补新音在同一 op 内原子切换：
            // 旧版 UI 线程先改值，渲染线程在 op 执行前派发的
            // noteOff 已按新音高发、旧音关不掉（移调粘音），
            // 新触发的音又被随后 soundsOff 误杀
            if (clamped == transpose) return@postSynthOp
            for (channel in 0 until 16) {
                if (channel == 9) continue
                soundsOffRouted(channel)
            }
            transpose = clamped
            val parsed = _state.value.parsed
            if (_state.value.isPlaying && parsed != null) {
                for (note in parsed.activeNotesAt(positionNow())) {
                    if (!isAudible(note.channel)) continue
                    if (isNoteBlockChannel(note.channel)) {
                        noteBlockNoteOn(note.channel, note.pitch, note.velocity)
                    } else {
                        val handle = fontHandleForChannel(note.channel)
                        if (handle != 0L) {
                            shiftedPitch(note.channel, note.pitch)
                                ?.let { shifted ->
                                    NativeSynth.noteOn(
                                        handle, note.channel, shifted,
                                        note.velocity,
                                    )
                                }
                        }
                    }
                }
            }
            }
        }
    }

    /** 主音量 MIN_VOLUME..1：真实乐器缩放 CC7 立即生效，
     *  音符盒作用于新触发的音。 */
    fun setMasterVolume(volume: Float) {
        if (!volume.isFinite()) return
        val clamped = volume.coerceIn(MIN_VOLUME, 1f)
        masterVolume = clamped
        _state.update { it.copy(masterVolume = clamped) }
        // 落盘下限与推子一致（钳后必 >= MIN_VOLUME）
        if (::appContext.isInitialized) {
            appContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                .edit().putFloat(PREF_MASTER_VOLUME, clamped).apply()
        }
        if (!masterVolumeScheduled.compareAndSet(false, true)) return
        controlExecutor.execute {
            masterVolumeScheduled.set(false)
            // 逐通道按有效音色路由刷新（长音也要立即跟主音量）
            postSynthOp { refreshAllChannelVolumes() }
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

    /**
     * 移调后的音高（鼓轨原样）；越界返回 null 表示丢弃该音，
     * 不钳到 0/127——钳制会把多个高音叠成同一极端音高且
     * noteOff 互相误关。调用方对 null 一律不触发/不释放。
     */
    private fun shiftedPitch(channel: Int, pitch: Int): Int? {
        if (channel == 9) return pitch.takeIf { it in 0..127 }
        return (pitch + transpose).takeIf { it in 0..127 }
    }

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

    /** 每轨用户音量 MIN_VOLUME..1：真实乐器缩放 CC7 立即
     *  生效，音符盒作用于新触发的音。 */
    fun setChannelVolume(channel: Int, volume: Float) {
        if (channel !in 0..15 || !volume.isFinite()) return
        val clamped = volume.coerceIn(MIN_VOLUME, 1f)
        userVolumes = userVolumes.copyOf().also { it[channel] = clamped }
        _state.update {
            it.copy(channelUserVolumes = it.channelUserVolumes + (channel to clamped))
        }
        if (!channelVolumeScheduled[channel].compareAndSet(false, true)) {
            return
        }
        controlExecutor.execute {
            channelVolumeScheduled[channel].set(false)
            postSynthOp {
                if (isNoteBlockChannel(channel)) {
                    if (noteBlockHandle != 0L) {
                        NoteBlockSynth.setChannelGain(
                            noteBlockHandle, channel,
                            effectiveNoteBlockGain(channel),
                        )
                    }
                } else {
                    val handle = fontHandleForChannel(channel)
                    if (handle != 0L) {
                        val raw = (channelVolumes[channel] * 127f).roundToInt()
                        NativeSynth.control(
                            handle, channel, 7,
                            scaledVolumeValue(channel, raw),
                        )
                    }
                }
            }
        }
    }

    /**
     * 每轨用户声像 -1..1：叠加在曲目 CC10 之上钳到 -1..1。
     * 真实乐器立即补发 CC10，音符盒作用于新触发的音。
     */
    fun setChannelPan(channel: Int, pan: Float) {
        if (channel !in 0..15 || !pan.isFinite()) return
        val clamped = pan.coerceIn(-1f, 1f)
        userPans = userPans.copyOf().also { it[channel] = clamped }
        _state.update {
            it.copy(channelUserPans = it.channelUserPans + (channel to clamped))
        }
        if (!channelPanScheduled[channel].compareAndSet(false, true)) {
            return
        }
        controlExecutor.execute {
            channelPanScheduled[channel].set(false)
            postSynthOp {
                if (isNoteBlockChannel(channel)) {
                    if (noteBlockHandle != 0L) {
                        NoteBlockSynth.setChannelPan(
                            noteBlockHandle, channel, effectivePan(channel),
                        )
                    }
                } else {
                    val handle = fontHandleForChannel(channel)
                    if (handle != 0L) {
                        NativeSynth.control(
                            handle, channel, 10, panCcValue(channel),
                        )
                    }
                }
            }
        }
    }

    /** 有效声像：曲目 CC10 跟踪值 + 用户 Pan 偏移。 */
    private fun effectivePan(channel: Int): Float {
        val pan = channelPans[channel] + userPans[channel]
        return if (pan.isFinite()) pan.coerceIn(-1f, 1f) else 0f
    }

    /** 有效声像 → CC10 值 0..127（64=中）。 */
    private fun panCcValue(channel: Int): Int =
        ((effectivePan(channel) + 1f) * 63.5f).roundToInt().coerceIn(0, 127)

    /** CC7 原始值按用户音量缩放后送合成器。 */
    private fun scaledVolumeValue(channel: Int, rawValue: Int): Int {
        val scaled = rawValue * userVolumes[channel] * masterVolume *
            duckFactor
        // NaN.roundToInt() 会抛异常拖垮渲染线程，入口已拦这里兜底
        return if (scaled.isFinite()) {
            scaled.roundToInt().coerceIn(0, 127)
        } else {
            0
        }
    }

    /** 全部通道按当前主音量/duck 乘子刷新（主音量与焦点 duck 共用）。 */
    private fun refreshAllChannelVolumes() {
        for (channel in 0 until 16) {
            if (isNoteBlockChannel(channel)) {
                if (noteBlockHandle != 0L) {
                    NoteBlockSynth.setChannelGain(
                        noteBlockHandle, channel,
                        effectiveNoteBlockGain(channel),
                    )
                }
            } else {
                val handle = fontHandleForChannel(channel)
                if (handle != 0L) {
                    val raw = (channelVolumes[channel] * 127f).roundToInt()
                    NativeSynth.control(
                        handle, channel, 7,
                        scaledVolumeValue(channel, raw),
                    )
                }
            }
        }
    }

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
            soundsOffRouted(channel)
            return
        }
        if (!_state.value.isPlaying) return
        val parsed = _state.value.parsed ?: return
        if (isNoteBlockChannel(channel)) {
            if (noteBlockHandle == 0L) return
            // 静音期间踏板事件只更新跟踪未转发合成器，补音前先
            // 同步踏板，否则补触发的长音延音状态与曲目不一致
            // （增益/声像/弯音由 noteBlockNoteOn 逐音同步）
            NoteBlockSynth.setPedal(
                noteBlockHandle, channel, channelPedals[channel],
            )
            for (note in parsed.activeNotesAt(position)) {
                if (note.channel == channel) {
                    noteBlockNoteOn(
                        channel = channel, pitch = note.pitch,
                        velocity = note.velocity,
                    )
                }
            }
        } else {
            val handle = fontHandleForChannel(channel)
            if (handle == 0L) return
            applyChannelStateAt(
                parsed = parsed, channel = channel, position = position,
            )
            for (note in parsed.activeNotesAt(position)) {
                if (note.channel == channel) {
                    shiftedPitch(channel, note.pitch)?.let { shifted ->
                        NativeSynth.noteOn(
                            handle, channel, shifted, note.velocity,
                        )
                    }
                }
            }
        }
    }

    // MARK: - 音色库选择/删除/每轨音色

    /**
     * 选用音色库作全局（一键预设的 SF2 胶囊也走这里）：先查 3 套上限、
     * 后台加载成功才切换（失败保持旧库与原模式并报错）。加载成功后
     * 一并切到真实乐器模式（调用方不要再单独 setSoundMode，否则两次
     * 停/启渲染、位置跳动）。单独指定过音色的轨不动；播放中只短暂停
     * 一次换路由，不再需要的旧库句柄释放。
     */
    fun selectSoundFont(entry: SoundFontEntry) {
        controlExecutor.execute {
            // 未下载的大库：触发下载并提示，不切换（UI 入口也会
            // 先拦截，这里兜底所有调用方）
            val fresh = if (entry.isDownloadable) {
                soundFontStore.builtinEntry(entry.id)
            } else {
                entry
            }
            if (fresh.isDownloadable && !fresh.isDownloaded) {
                soundFontStore.download(fresh)
                reportError(
                    "「${fresh.shortName}」尚未下载（${fresh.sizeLabel}），" +
                        "已开始下载，下载完成后在音色窗选用"
                )
                return@execute
            }
            if (entry.id == selectedFont?.id &&
                soundMode == SoundMode.REAL
            ) {
                return@execute
            }
            if (exceedsFontLimit(channelTimbres, entry.id)) {
                reportError(fontLimitMessage(channelTimbres, entry.id))
                return@execute
            }
            if (!fontHandles.containsKey(entry.id)) {
                // 加载移出 control 线程：大库解析期间暂停/切歌不排队；
                // 加载完回 control 线程再切换路由（代际防过期结果）
                loadFontAsync(
                    fresh,
                    onReady = { applySelectSoundFontLocked(entry, fresh) },
                    onError = { e ->
                        reportError(
                            "音色库「${entry.name}」加载失败，已保持当前音色：" +
                                (e.message ?: "文件损坏或不兼容")
                        )
                    },
                )
                return@execute
            }
            applySelectSoundFontLocked(entry, fresh)
        }
    }

    /** 全局音色切换的落点（control 线程，句柄已备齐时调用）。 */
    private fun applySelectSoundFontLocked(
        entry: SoundFontEntry,
        fresh: SoundFontEntry,
    ) {
            if (exceedsFontLimit(channelTimbres, entry.id)) {
                _state.update { it.copy(soundFontLoading = false) }
                reportError(fontLimitMessage(channelTimbres, entry.id))
                return
            }
            val wasPlaying = _state.value.isPlaying
            val resumePosition = lastPosition
            if (wasPlaying) {
                if (!stopRenderOrReport()) {
                    _state.update { it.copy(soundFontLoading = false) }
                    return
                }
                _state.update { it.copy(isPlaying = false) }
            }
            selectedFont = fresh
            soundMode = SoundMode.REAL
            appContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                .edit()
                .putString(PREF_SOUNDFONT, entry.id)
                .putString(PREF_SOUND_MODE, SoundMode.REAL.name)
                .apply()
            _state.update {
                it.copy(
                    soundMode = SoundMode.REAL,
                    soundFontId = fresh.id,
                    soundFontName = fresh.name,
                    soundFontLoading = false,
                )
            }
            pruneUnneededHandlesLocked()
            prewarmAsync()
            if (wasPlaying) startLocked(fromPosition = resumePosition)
    }

    /**
     * 后台加载音色库句柄（control 线程调用）：加载在专用线程，
     * 结果回 control 线程缓存句柄后回调；代际已变（连选/删库/
     * 切模式）时不回调，句柄仅缓存待用、库已被删则销毁不缓存。
     */
    private fun loadFontAsync(
        entry: SoundFontEntry,
        onReady: () -> Unit,
        onError: (Exception) -> Unit,
    ) {
        val token = fontLoadToken.incrementAndGet()
        _state.update { it.copy(soundFontLoading = true) }
        fontLoadExecutor.execute {
            val result = runCatching { loadFontHandle(entry) }
            controlExecutor.execute {
                val handle = result.getOrNull()
                if (handle != null) {
                    val stillThere = when {
                        entry.assetName != null -> true
                        entry.isDownloadable ->
                            entryForFontId(entry.id)?.isDownloaded == true
                        else -> entry.file?.isFile == true
                    }
                    if (!stillThere) {
                        NativeSynth.destroy(handle)
                    } else if (fontHandles.putIfAbsent(entry.id, handle)
                        != null
                    ) {
                        // 已有句柄（并发路径先加载）：新句柄无人用，销毁
                        NativeSynth.destroy(handle)
                    } else {
                        updateRenderSnapshot()
                    }
                }
                if (token != fontLoadToken.get()) return@execute
                _state.update { it.copy(soundFontLoading = false) }
                val error = result.exceptionOrNull()
                if (error != null) {
                    onError(
                        error as? Exception
                            ?: MidiParseException(error.message ?: "加载失败")
                    )
                } else if (fontHandles.containsKey(entry.id)) {
                    onReady()
                } else {
                    onError(MidiParseException("音色库文件不存在"))
                }
            }
        }
    }

    /**
     * 设置每轨音色：[timbreId] 为 null = 跟随全局，"noteblock" = 音符盒，
     * 其余为音色库 id。超 3 套上限或加载失败时拒绝并提示，保持原状态；
     * 成功后播放中短暂停一次换路由（位置不变），旧库不再需要则释放。
     */
    fun setChannelTimbre(channel: Int, timbreId: String?) {
        if (channel !in 0..15) return
        controlExecutor.execute {
            val parsed = _state.value.parsed ?: return@execute
            if (parsed.channels.none { it.channel == channel }) {
                return@execute
            }
            val newTimbres = if (timbreId == null) {
                channelTimbres - channel
            } else {
                channelTimbres + (channel to timbreId)
            }
            if (newTimbres == channelTimbres) return@execute
            // 每轨选未下载大库：触发下载并提示，不切换该轨
            if (timbreId != null && timbreId != NOTEBLOCK_TIMBRE_ID &&
                !fontHandles.containsKey(timbreId)
            ) {
                val candidate = entryForFontId(timbreId)
                if (candidate != null && candidate.isDownloadable &&
                    !candidate.isDownloaded
                ) {
                    soundFontStore.download(candidate)
                    reportError(
                        "「${candidate.shortName}」尚未下载" +
                            "（${candidate.sizeLabel}），已开始下载，" +
                            "下载完成后可给音轨选用"
                    )
                    return@execute
                }
            }
            if (exceedsFontLimit(newTimbres, globalTimbreId())) {
                reportError(
                    fontLimitMessage(newTimbres, globalTimbreId())
                )
                return@execute
            }
            if (timbreId != null && timbreId != NOTEBLOCK_TIMBRE_ID &&
                !fontHandles.containsKey(timbreId)
            ) {
                val entry = entryForFontId(timbreId)
                if (entry == null) {
                    reportError(
                        "音色库「${timbreShortName(timbreId)}」不存在，" +
                            "已保持原音色"
                    )
                    return@execute
                }
                loadFontAsync(
                    entry,
                    onReady = {
                        applyChannelTimbreLocked(channel, timbreId)
                    },
                    onError = { e ->
                        reportError(
                            "音色库「${entry.name}」加载失败，已保持原音色：" +
                                (e.message ?: "文件损坏或不兼容")
                        )
                    },
                )
                return@execute
            }
            applyChannelTimbreLocked(channel, timbreId)
        }
    }

    /** 每轨音色切换的落点（control 线程，按最新状态重算）。 */
    private fun applyChannelTimbreLocked(channel: Int, timbreId: String?) {
            val newTimbres = if (timbreId == null) {
                channelTimbres - channel
            } else {
                channelTimbres + (channel to timbreId)
            }
            if (newTimbres == channelTimbres) return
            if (exceedsFontLimit(newTimbres, globalTimbreId())) {
                reportError(
                    fontLimitMessage(newTimbres, globalTimbreId())
                )
                return
            }
            val wasPlaying = _state.value.isPlaying
            val resumePosition = lastPosition
            if (wasPlaying) {
                if (!stopRenderOrReport()) return
                _state.update { it.copy(isPlaying = false) }
            }
            channelTimbres = newTimbres
            _state.update { it.copy(channelTimbres = newTimbres) }
            // 每轨音色落盘（按曲），切歌/重启恢复
            _state.value.currentSong?.id?.let { songId ->
                ChannelTimbreStore.save(appContext, songId, newTimbres)
            }
            pruneUnneededHandlesLocked()
            prewarmAsync()
            if (wasPlaying) startLocked(fromPosition = resumePosition)
    }

    /**
     * 删除音色库（导入库 / 已下载大库；随包 TimGM6mb 不可删）：
     * 若正是全局选用，先切回随包 TimGM6mb 再删文件；每轨引用
     * 它的通道回退跟随全局。句柄释放后才删文件。
     */
    fun deleteSoundFont(entry: SoundFontEntry) {
        if (entry.isBuiltin && !entry.isDownloadable) return
        if (!::appContext.isInitialized) return
        // 全程 control 串行队列：旧版在调用线程先剥引用/删 .part，
        // 与播放/切库并发时顺序会乱，且删文件可能撞上正在用的句柄
        controlExecutor.execute {
            // 下载中明确拒绝且不动任何路由/落盘引用：旧版先剥
            // 引用再删，deleteDownloaded 因下载中静默不删，留下
            // 路由已改、文件还在、下载完又冒出来的不一致状态
            if (soundFontStore.downloadStates.value[entry.id]
                    ?.downloading == true
            ) {
                reportError(
                    "「${entry.shortName}」正在下载中，" +
                        "下载完成或失败后再删除"
                )
                return@execute
            }
            // 作废进行中的字体加载：加载完不许把已删库切回来
            fontLoadToken.incrementAndGet()
            _state.update { it.copy(soundFontLoading = false) }
            // 落盘的每轨引用全曲剥除，删后恢复该曲不再指向已删库
            ChannelTimbreStore.removeFont(appContext, entry.id)
            if (entry.isDownloadable && !entry.isDownloaded) {
                // 没下载完就删：只清 .part 残片，不动路由；
                // 但若已有句柄（文件被外部删过等）先释放句柄，
                // 否则同 id 重新下载后会误用指向已删文件的旧句柄
                if (fontHandles.containsKey(entry.id)) {
                    if (renderThread?.isAlive == true) {
                        reportError("播放引擎未响应，音色库删除请稍后再试")
                        return@execute
                    }
                    pruneUnneededHandlesLocked()
                    if (fontHandles.containsKey(entry.id)) {
                        reportError("音色库仍在使用中，删除请稍后再试")
                        return@execute
                    }
                }
                if (!soundFontStore.deleteDownloaded(entry)) {
                    reportError(
                        "「${entry.shortName}」正在下载中，" +
                            "下载完成或失败后再删除"
                    )
                }
                return@execute
            }
            val wasGlobal = entry.id == selectedFont?.id
            val referenced = channelTimbres.values.contains(entry.id)
            if (!wasGlobal && !referenced) {
                // 不在路由里也可能残留句柄（预热超时保留/试听加载）：
                // 查句柄并确认释放后才删文件，防同 id 重导入误用旧句柄
                if (fontHandles.containsKey(entry.id)) {
                    if (renderThread?.isAlive == true) {
                        reportError("播放引擎未响应，音色库删除请稍后再试")
                        return@execute
                    }
                    pruneUnneededHandlesLocked()
                    if (fontHandles.containsKey(entry.id)) {
                        reportError("音色库仍在使用中，删除请稍后再试")
                        return@execute
                    }
                }
                soundFontStore.delete(entry)
                return@execute
            }
            val fallback = soundFontStore.fallbackEntry()
            // 全局切回随包库前先预加载（失败也继续删，播放时再
            // 报错，不让删库被随包库加载问题卡住）
            var fallbackReady = fontHandles.containsKey(fallback.id)
            if (wasGlobal && !fallbackReady) {
                try {
                    fontHandles[fallback.id] = loadFontHandle(fallback)
                    updateRenderSnapshot()
                    fallbackReady = true
                } catch (_: Exception) {
                }
            }
            val routingAffected = referenced ||
                (wasGlobal && soundMode == SoundMode.REAL)
            val wasPlaying = _state.value.isPlaying && routingAffected
            val resumePosition = lastPosition
            if (wasPlaying) {
                // 停渲染超时：旧线程可能还在用被删库句柄渲染，
                // 放弃本次删除（路由不动），稍后重试
                if (!stopRenderOrReport()) return@execute
                _state.update { it.copy(isPlaying = false) }
            } else if (fontHandles.containsKey(entry.id) &&
                renderThread?.isAlive == true
            ) {
                reportError("播放引擎未响应，音色库删除请稍后再试")
                return@execute
            }
            if (referenced) {
                channelTimbres = channelTimbres
                    .filterValues { it != entry.id }
            }
            if (wasGlobal) {
                selectedFont = fallback
                appContext.getSharedPreferences(
                    PREFS_NAME, Context.MODE_PRIVATE,
                ).edit().putString(PREF_SOUNDFONT, fallback.id).apply()
            }
            _state.update {
                it.copy(
                    channelTimbres = channelTimbres,
                    soundFontId = if (wasGlobal) fallback.id else it.soundFontId,
                    soundFontName = if (wasGlobal) {
                        fallback.name
                    } else {
                        it.soundFontName
                    },
                )
            }
            // 释放被删库（及切回随包库后不再需要）的句柄，再删文件；
            // 预热超时句柄未释放时不删文件（路由已回退，稍后重试
            // 删除会走无引用路径清句柄+文件），防旧句柄指向已删文件
            pruneUnneededHandlesLocked()
            if (fontHandles.containsKey(entry.id)) {
                reportError(
                    "已切回随包音色库，但「${entry.shortName}」句柄" +
                        "仍在使用中，文件未删，请稍后再删一次"
                )
            } else {
                soundFontStore.delete(entry)
            }
            if (wasPlaying) {
                if (wasGlobal && !fallbackReady) {
                    reportError("随包音色库 TimGM6mb 加载失败，已暂停播放")
                } else {
                    startLocked(fromPosition = resumePosition)
                }
            }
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
        }
        val nextIndex = if (currentIndex < 0) {
            if (offset >= 0) 0 else songs.size - 1
        } else {
            (currentIndex + offset + songs.size) % songs.size
        }
        load(song = songs[nextIndex], autoplay = true)
    }

    fun stopAndClear() {
        controlExecutor.execute {
            if (!stopRenderOrReport()) return@execute
            channelTimbres = emptyMap()
            setAnchor(0.0, playing = false)
            _state.update {
                it.copy(
                    currentSong = null,
                    parsed = null,
                    isPlaying = false,
                    duration = 0.0,
                    channelTimbres = emptyMap(),
                )
            }
            pruneUnneededHandlesLocked()
            PlaybackService.stop(appContext)
            abandonAudioFocus()
        }
    }

    // MARK: - 内部（controlExecutor 线程）

    private fun startLocked(fromPosition: Double) {
        // 先作废并等试听线程清理完再启渲染：只递增代际时试听
        // 线程仍可能与渲染并发进 native，清理还会误杀新曲声部
        if (!cancelPreviewAndWait()) {
            setAnchor(lastPosition, playing = false)
            _state.update { it.copy(isPreparing = false, isPlaying = false) }
            reportError("试听未结束，播放引擎忙，请稍后再点播放")
            return
        }
        val current = _state.value
        val parsed = current.parsed ?: return
        // 上一渲染线程停超时还没退出（僵尸线程）：绝不启新线程
        // 与它并发进 native。等它真正退出后用户再点播放即可。
        val previous = renderThread
        if (previous != null && previous.isAlive) {
            setAnchor(lastPosition, playing = false)
            _state.update { it.copy(isPreparing = false, isPlaying = false) }
            reportError("播放引擎未响应（上一播放线程未退出），请稍后再点播放")
            return
        }
        renderThread = null
        _state.update { it.copy(isPreparing = true) }
        try {
            // 按当前曲目有效音色备齐句柄（多库 + 音符盒），
            // 释放不再需要的库，再按库预热各自负责通道的采样页
            reconcileHandlesLocked()
            prewarmAsync()
        } catch (e: Exception) {
            _state.update { it.copy(isPreparing = false, isPlaying = false) }
            reportError("音色加载失败：${e.message ?: "未知错误"}")
            return
        }
        if (!requestAudioFocus()) {
            _state.update { it.copy(isPreparing = false, isPlaying = false) }
            reportError("音频焦点被占用（如通话中），请稍后再点播放")
            return
        }
        // 上一首/僵尸期残留的控制操作绝不带进新渲染线程执行
        synthOps.clear()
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
        stopRenderOrReport()
        setAnchor(settled, playing = false)
        _state.update { it.copy(isPlaying = false) }
        PlaybackService.refresh(appContext)
    }

    /**
     * 停渲染并处理超时返回值：旧版全部调用方忽略 false，路由/曲目
     * 已切换而僵尸线程还在旧合成器上渲染（串音/并发 native）。
     * 超时统一落 isPlaying=false 并报错，返回 false 让调用方放弃
     * 本次切换；pause/stop 类调用方可忽略返回值继续落状态。
     */
    private fun stopRenderOrReport(): Boolean {
        if (stopRenderThreadLocked()) return true
        setAnchor(lastPosition, playing = false)
        _state.update { it.copy(isPlaying = false, isPreparing = false) }
        reportError("播放引擎未响应（上一播放线程未退出），请稍后再试")
        PlaybackService.refresh(appContext)
        return false
    }

    /**
     * 停渲染线程并等它退出；调用前 lastPosition 已是最新进度。
     * 返回 true = 已确认退出（可安全 destroy 句柄/启新线程）；
     * 超时仍活着返回 false 并保留 renderThread 引用作僵尸标记：
     * 此后 startLocked 拒绝启新线程、prune 拒绝 destroy，直到
     * 它真正退出，杜绝 use-after-free 并发进 native。
     */
    private fun stopRenderThreadLocked(): Boolean {
        generation += 1
        previewGeneration.incrementAndGet()
        synthOps.clear()
        val thread = renderThread
        // 先停并清空已排队音频：解阻塞 write + 杜绝旧尾巴叠加
        currentTrack?.let { track ->
            try {
                track.pause()
                track.flush()
            } catch (_: Exception) {
            }
        }
        if (thread != null && thread.isAlive &&
            thread !== Thread.currentThread()
        ) {
            thread.join(2000)
            if (thread.isAlive) {
                // 再等一轮；仍活着就认僵尸，不 reset 不销毁不新启
                thread.join(3000)
            }
        }
        if (thread != null && thread.isAlive) {
            return false
        }
        renderThread = null
        for (handle in fontHandles.values) {
            NativeSynth.reset(handle)
        }
        if (noteBlockHandle != 0L) {
            NoteBlockSynth.reset(noteBlockHandle)
        }
        return true
    }

    private fun ensureNoteBlockLocked() {
        if (noteBlockHandle != 0L) return
        val handle = NoteBlockSynth.create(SAMPLE_RATE)
        if (handle == 0L) throw MidiParseException("音符盒合成器初始化失败")
        noteBlockHandle = handle
        updateRenderSnapshot()
    }

    /** 音符盒通道有效增益：曲目 CC7×CC11×用户音量×主音量。 */
    private fun effectiveNoteBlockGain(channel: Int): Float {
        val gain = channelVolumes[channel] * channelExpressions[channel] *
            userVolumes[channel] * masterVolume * duckFactor
        return if (gain.isFinite()) gain.coerceIn(0f, 2f) else 0f
    }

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
        val shifted = shiftedPitch(channel, pitch) ?: return
        NoteBlockSynth.noteOn(
            noteBlockHandle, channel, instrument,
            shifted, velocity,
            effectiveNoteBlockGain(channel),
            effectivePan(channel), channelBends[channel],
        )
    }

    private fun handleFinishedLocked(gen: Int) {
        // 渲染线程自然播完后回调到 control 线程；代际已变说明
        // 用户已切歌/暂停/seek，旧播完回调直接丢弃防误触发下一首
        if (gen != generation) return
        if (_state.value.currentSong == null) return
        _state.value.currentSong?.let {
            PlaybackMemory.saveResume(
                it.id, _state.value.duration, _state.value.duration,
            )
        }
        setAnchor(_state.value.duration, playing = false)
        _state.update { it.copy(isPlaying = false) }
        PlaybackService.refresh(appContext)
        // 播完后排队的控制操作（试听/音量）不许残留到下一首执行
        synthOps.clear()
        when {
            // 尾巴期间用户切到单曲循环：重播本曲而非误跳下一首
            repeatMode == RepeatMode.ONE -> startLocked(fromPosition = 0.0)
            repeatMode == RepeatMode.SHUFFLE && playlist.isNotEmpty() ->
                playRandom()
            playlist.isNotEmpty() -> playAdjacent(offset = 1)
            else -> {
                // 无下一首：真正停下，放掉音频焦点让其他 App 恢复
                resumeOnFocusGain.set(false)
                abandonAudioFocus()
            }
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

    /**
     * 随包音色库（TimGM6mb）从 assets 提取到 filesDir 同名文件
     * （mmap 需要真实文件）。已提取且大小与 assets 一致则复用；
     * assets 缺失/不完整抛错，由调用方决定回退或提示，不崩。
     * 下载库不走这里（assetName 为 null）。
     */
    private fun extractBuiltinLocked(entry: SoundFontEntry): File =
        synchronized(extractLock) {
            val assetName = entry.assetName
                ?: throw MidiParseException("随包音色库缺少资源名")
            val expected = try {
                appContext.assets.openFd(assetName).use { it.length }
            } catch (_: Exception) {
                // assets 里 sf2 若被压缩 openFd 失败：只要求非空
                0L
            }
            val file = File(appContext.filesDir, assetName)
            if (file.isFile && file.length() > 0 &&
                (expected <= 0 || file.length() == expected)
            ) {
                return@synchronized file
            }
            val tmp = File(appContext.filesDir, "$assetName.tmp")
            try {
                appContext.assets.open(assetName).use { input ->
                    tmp.outputStream().use { output -> input.copyTo(output) }
                }
            } catch (e: Exception) {
                tmp.delete()
                throw MidiParseException(
                    "随包音色库「${entry.shortName}」资源缺失或读取失败"
                )
            }
            if (tmp.length() <= 0 ||
                (expected > 0 && tmp.length() != expected)
            ) {
                tmp.delete()
                throw MidiParseException(
                    "随包音色库「${entry.shortName}」不完整"
                )
            }
            if (file.exists()) file.delete()
            if (!tmp.renameTo(file)) {
                tmp.copyTo(file, overwrite = true)
                tmp.delete()
            }
            file
        }

    /**
     * 加载一个音色库并返回 native 句柄（mmap 零拷贝，1GB+ 也不整份读）。
     * 自定义库先做块头校验（seek 跳转，毫秒级），失败抛错由调用方回退。
     */
    private fun loadFontHandle(entry: SoundFontEntry): Long {
        if (entry.isDownloadable && !entry.isDownloaded) {
            throw MidiParseException(
                "「${entry.shortName}」尚未下载，请先在音色窗下载"
            )
        }
        val file = if (entry.assetName != null) {
            extractBuiltinLocked(entry)
        } else {
            entry.file ?: throw MidiParseException("音色库文件不存在")
        }
        if (entry.assetName == null) {
            val problem = SoundFontValidator.validate(file)
            if (problem != null) throw MidiParseException(problem)
        }
        val handle = NativeSynth.create(file.absolutePath, SAMPLE_RATE)
        if (handle == 0L) {
            throw MidiParseException("合成器无法解析这个音色库（损坏或不兼容）")
        }
        return handle
    }

    /** 按 id 找条目（列表未扫完时按持久化规则恢复）；不存在返回 null。 */
    private fun entryForFontId(fontId: String): SoundFontEntry? {
        soundFontStore.entries.value.firstOrNull { it.id == fontId }
            ?.let { return it }
        val restored = soundFontStore.entryForSavedId(fontId)
        return if (restored.id == fontId) restored else null
    }

    /** 确保某库句柄已加载（试听用）；失败抛错由调用方提示。 */
    private fun ensureFontHandleLocked(fontId: String): Long {
        fontHandles[fontId]?.let { return it }
        val entry = entryForFontId(fontId)
            ?: throw MidiParseException(
                "音色库「${timbreShortName(fontId)}」不存在"
            )
        val handle = loadFontHandle(entry)
        fontHandles[fontId] = handle
        updateRenderSnapshot()
        return handle
    }

    /**
     * 释放不再需要的库句柄（防残留与泄漏）。
     * 调用方保证渲染线程已停（切歌/切库/删库/停播路径均先停渲染），
     * 否则 destroy 与 render 并发进 native。
     *
     * 26.4.0 异步销毁：旧版逐库串行等预热（每库
     * 最多 3 秒、3 库 9 秒）冻控制线程。现在句柄先摘表，
     * 预热未完的把 destroy 排进同一单线程预热池——它必然
     * 排在该库预热任务之后执行，天然串行、不阻塞调用方；
     * 同库再被需要时 load 出新句柄，与待销毁旧句柄互不影响
     * （native 注册表按 id 区分）。渲染快照随摘表更新，
     * 新渲染不会再摸到待销毁句柄。
     */
    private fun pruneUnneededHandlesLocked() {
        // 渲染线程停超时未退出时绝不 destroy 句柄（它可能还在
        // renderMix 里用）；延后到下一次 prune（线程退出后）再清
        if (renderThread?.isAlive == true) return
        val needed = neededFontIds()
        for ((fontId, handle) in fontHandles.entries.toList()) {
            if (fontId !in needed &&
                fontHandles.remove(fontId, handle)
            ) {
                val future = prewarmFutures.remove(fontId)
                if (future == null || future.isDone) {
                    NativeSynth.destroy(handle)
                } else {
                    prewarmExecutor.execute {
                        NativeSynth.destroy(handle)
                    }
                }
            }
        }
        updateRenderSnapshot()
    }

    /**
     * 备齐当前曲目有效音色需要的全部句柄（音符盒 + 最多 3 套 SF2），
     * 并释放不再需要的库。导入库/下载库未下载或加载失败：全局
     * 选用回退随包 TimGM6mb、每轨引用回退跟随全局，并明确提示，
     * 不崩、不哑；只有随包 TimGM6mb 本身失败才抛错。
     */
    private fun reconcileHandlesLocked() {
        ensureNoteBlockLocked()
        while (true) {
            val missing = neededFontIds() - fontHandles.keys
            if (missing.isEmpty()) break
            var adjusted = false
            for (fontId in missing) {
                val entry = entryForFontId(fontId)
                try {
                    if (entry == null) {
                        throw MidiParseException("音色库文件不存在")
                    }
                    fontHandles[fontId] = loadFontHandle(entry)
                } catch (e: Exception) {
                    if (fontId == SoundFontStore.TIMGM6MB_ID) throw e
                    // 导入/下载库不可用：摘掉所有对它的引用后重试
                    val wasGlobal = selectedFont?.id == fontId
                    val referenced =
                        channelTimbres.values.contains(fontId)
                    if (referenced) {
                        channelTimbres = channelTimbres
                            .filterValues { it != fontId }
                    }
                    if (wasGlobal) {
                        val fallback = soundFontStore.fallbackEntry()
                        selectedFont = fallback
                        appContext.getSharedPreferences(
                            PREFS_NAME, Context.MODE_PRIVATE,
                        ).edit()
                            .putString(PREF_SOUNDFONT, fallback.id).apply()
                    }
                    _state.update {
                        it.copy(
                            channelTimbres = channelTimbres,
                            soundFontId = selectedFont?.id
                                ?: SoundFontStore.TIMGM6MB_ID,
                            soundFontName = selectedFont?.name
                                ?: "TimGM6mb（内置）",
                        )
                    }
                    reportError(
                        "音色库「${timbreShortName(fontId)}」不可用，" +
                            when {
                                wasGlobal && referenced ->
                                    "已回退随包 TimGM6mb、相关音轨改回跟随全局："
                                wasGlobal -> "已回退随包 TimGM6mb："
                                else -> "相关音轨已改回跟随全局："
                            } + (e.message ?: "文件损坏或不兼容")
                    )
                    adjusted = true
                    break
                }
            }
            if (!adjusted) break
        }
        pruneUnneededHandlesLocked()
    }

    /**
     * 后台按库预热：每套库只触碰它负责通道用到的 preset 采样页
     * （大库缺页抖动挪出渲染线程），native 侧每库封顶 192MB。
     */
    private fun prewarmAsync() {
        val parsed = _state.value.parsed ?: return
        // 每通道 program/bank 集合（与旧版口径一致）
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
        for ((fontId, handle) in fontHandles.entries.toList()) {
            val channels = parsed.channels
                .map { it.channel }
                .filter { effectiveTimbreId(it) == fontId }
            if (channels.isEmpty()) continue
            val encoded = mutableSetOf<Int>()
            for (channel in channels) {
                val programs = programsByChannel[channel] ?: continue
                val banks = banksByChannel[channel]
                    ?: setOf(if (channel == 9) 128 else 0)
                for (bank in banks) {
                    for (program in programs) {
                        encoded.add((bank shl 8) or program)
                    }
                }
            }
            if (encoded.isEmpty()) continue
            // 上一次预热还没跑完就不叠新任务（单线程池 FIFO，
            // await 新任务本也能覆盖旧的，但叠任务只会拖慢触页）
            val previous = prewarmFutures[fontId]
            if (previous != null && !previous.isDone) continue
            val array = encoded.toIntArray()
            prewarmFutures[fontId] = prewarmExecutor.submit {
                // 句柄可能已被切换销毁：只预热仍是当前句柄的
                if (fontHandles[fontId] == handle) {
                    NativeSynth.prewarm(handle, array)
                }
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
        if (track.state != AudioTrack.STATE_INITIALIZED) {
            track.release()
            controlExecutor.execute {
                if (gen != generation) return@execute
                setAnchor(lastPosition, playing = false)
                _state.update { it.copy(isPlaying = false) }
                reportError("音频输出初始化失败，请检查系统音量/输出设备后重试")
            }
            return
        }
        currentTrack = track
        try {
            var position = startPosition
            var eventIndex = applyStateAt(parsed = parsed, position = position)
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
                if (sleepLeft != null && sleepLeft.isFinite()) {
                    val next = sleepLeft - CHUNK_FRAMES.toDouble() / SAMPLE_RATE
                    if (next <= 0) {
                        sleepRemaining = null
                        _state.update { it.copy(sleepMinutes = null) }
                        // 带代际：排队期间用户切歌/seek 后旧睡眠
                        // 暂停回调不许误停新播放
                        controlExecutor.execute {
                            if (gen == generation) pauseLocked()
                        }
                        break
                    }
                    sleepRemaining = next
                    val mins = kotlin.math.ceil(next / 60).toInt()
                    if (_state.value.sleepMinutes != mins) {
                        _state.update { it.copy(sleepMinutes = mins) }
                    }
                }
                val currentRate = if (rate.isFinite()) {
                    rate.toDouble().coerceIn(0.5, 1.5)
                } else {
                    1.0
                }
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
                        renderChunk(buffer, frameCursor, eventFrame - frameCursor)
                        frameCursor = eventFrame
                    }
                    dispatch(event = event)
                    eventIndex += 1
                }
                if (frameCursor < chunkFrames) {
                    renderChunk(buffer, frameCursor, chunkFrames - frameCursor)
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
                val audiblePosition = minOf(
                    maxOf(audible, startPosition.coerceAtMost(position)),
                    parsed.duration,
                ).let { if (it.isFinite()) maxOf(0.0, it) else position }
                anchor = Anchor(
                    audiblePosition, System.nanoTime(), playing = true,
                )
                lastPosition = audiblePosition
                if (position - lastReported >= 0.25) {
                    lastReported = position
                    _positionFlow.value = audiblePosition
                }
                // 断点每 5 秒落盘，杀进程/没电也不丢进度
                if (position - lastResumeSave >= 5.0) {
                    lastResumeSave = position
                    _state.value.currentSong?.let {
                        PlaybackMemory.saveResume(
                            it.id, audiblePosition, parsed.duration,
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
                        parsed = parsed, position = abStartAt,
                    )
                    lastReported = -1.0
                } else if (position >= parsed.duration + TAIL_SECONDS) {
                    if (repeatMode == RepeatMode.ONE && gen == generation) {
                        position = 0.0
                        setAnchor(0.0, playing = true)
                        eventIndex = applyStateAt(parsed = parsed, position = 0.0)
                        lastReported = -1.0
                    } else {
                        break
                    }
                }
            }
            val finishedNaturally = gen == generation &&
                position >= parsed.duration + TAIL_SECONDS &&
                repeatMode != RepeatMode.ONE
            if (finishedNaturally) {
                // 自然播完不立即 pause+flush：缓冲里还有约一个
                // 缓冲的尾音没播出，flush 会直接截断。等播放头
                // 追上已写帧数（或用户切歌/暂停改代际）再停；
                // 上限 2 秒防播放头异常时渲染线程挂死
                val drainDeadline = System.nanoTime() + 2_000_000_000L
                while (gen == generation &&
                    System.nanoTime() < drainDeadline
                ) {
                    val headFrames = track.playbackHeadPosition
                        .toLong() and 0xFFFFFFFFL
                    val queued = framesWrittenTotal - headFrames
                    // queued 超出缓冲量级说明播放头已回绕/异常，
                    // 不再等（极长曲目），直接走停播清理
                    if (queued !in 1..(SAMPLE_RATE * 2L)) break
                    Thread.sleep(10)
                }
            }
            track.pause()
            track.flush()
            if (finishedNaturally) {
                controlExecutor.execute { handleFinishedLocked(gen) }
            }
        } catch (e: Exception) {
            if (gen == generation) {
                controlExecutor.execute {
                    if (gen != generation) return@execute
                    setAnchor(lastPosition, playing = false)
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

    /** 多音色混音渲染一小段：全部 TSF 句柄 + 音符盒求和软削波。 */
    private fun renderChunk(
        buffer: ByteBuffer,
        offsetFrames: Int,
        frames: Int,
    ) {
        NativeSynth.renderMix(
            renderFontHandles, renderNoteBlockHandle,
            buffer, offsetFrames, frames,
        )
    }

    /**
     * 把各合成器状态恢复到 position 处（乐器/CC/弯音/延音 + 正在响的音），
     * 每通道按有效音色路由到对应库句柄或音符盒。
     */
    private fun applyStateAt(parsed: ParsedMidi, position: Double): Int {
        for (handle in fontHandles.values) {
            NativeSynth.reset(handle)
        }
        if (noteBlockHandle != 0L) {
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
                    if (event.data1 == 121) {
                        // Reset All Controllers：清除该通道此前
                        // 收集的 CC/弯音/Bank，否则 seek 追赶会把
                        // CC121 之前的旧音量/踏板/弯音又补发回去
                        controls.keys.removeAll {
                            it.first == event.channel
                        }
                        pitchWheels.remove(event.channel)
                        bankSelects.removeAll {
                            it.channel == event.channel
                        }
                    } else if (event.data1 == 0 || event.data1 == 32) {
                        bankSelects.add(event)
                    } else if (event.data1 !in listOf(120, 123)) {
                        controls[Pair(event.channel, event.data1)] = event
                    }
                }
                0xE0 -> pitchWheels[event.channel] = event
            }
            index += 1
        }
        // 通道状态跟踪（各音色共用；音符盒靠它映射乐器/音量/声像/弯音）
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
        for (event in bankSelects) {
            val handle = fontHandleForChannel(event.channel)
            if (handle != 0L) {
                NativeSynth.control(
                    handle, event.channel, event.data1, event.data2,
                )
            }
        }
        for (channel in 0 until 16) {
            if (isNoteBlockChannel(channel)) {
                if (noteBlockHandle != 0L) {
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
                continue
            }
            val handle = fontHandleForChannel(channel)
            if (handle == 0L) continue
            NativeSynth.setPreset(
                handle, channel, programs[channel], channel == 9,
            )
            // 显式恢复通道默认：tsf_reset 不保证清 CC 状态，
            // 上一首/上一段的 CC11=0（用户曲结尾淡出）会残留，
            // 单曲循环/切歌后整首没声或越来越小
            // CC121 先发：它会把音量/表情/声像重置为合成器默认，
            // 放在缩放后的 CC7 之后会把主音量/每轨音量冲掉
            NativeSynth.control(handle, channel, 121, 0)
            NativeSynth.control(
                handle, channel, 7, scaledVolumeValue(channel, 100),
            )
            NativeSynth.control(handle, channel, 11, 127)
            NativeSynth.control(handle, channel, 10, panCcValue(channel))
            NativeSynth.control(handle, channel, 64, 0)
            NativeSynth.pitchWheel(handle, channel, 8192)
        }
        for (event in controls.values) {
            val handle = fontHandleForChannel(event.channel)
            if (handle == 0L) continue
            val value = when (event.data1) {
                7 -> scaledVolumeValue(event.channel, event.data2)
                // channelPans 已由 trackControl 跟踪到此处，叠加用户 Pan
                10 -> panCcValue(event.channel)
                else -> event.data2
            }
            NativeSynth.control(handle, event.channel, event.data1, value)
        }
        for (event in pitchWheels.values) {
            val handle = fontHandleForChannel(event.channel)
            if (handle != 0L) {
                NativeSynth.pitchWheel(
                    handle, event.channel,
                    event.data1 or (event.data2 shl 7),
                )
            }
        }
        if (position > 0) {
            for (note in parsed.activeNotesAt(position)) {
                if (!isAudible(note.channel)) continue
                if (isNoteBlockChannel(note.channel)) {
                    noteBlockNoteOn(
                        channel = note.channel, pitch = note.pitch,
                        velocity = note.velocity,
                    )
                } else {
                    val handle = fontHandleForChannel(note.channel)
                    if (handle != 0L) {
                        shiftedPitch(note.channel, note.pitch)
                            ?.let { shifted ->
                                NativeSynth.noteOn(
                                    handle, note.channel, shifted,
                                    note.velocity,
                                )
                            }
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

    /** 单通道版状态恢复（重新打开静音通道时用，路由到该轨的库）。 */
    private fun applyChannelStateAt(parsed: ParsedMidi, channel: Int, position: Double) {
        val handle = fontHandleForChannel(channel)
        if (handle == 0L) return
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
                    if (event.data1 == 121) {
                        // 同 applyStateAt：CC121 清掉此前收集的
                        // CC/弯音/Bank，取消静音补状态不回放旧值
                        controls.clear()
                        pitchWheel = null
                        bankSelects.clear()
                    } else if (event.data1 == 0 || event.data1 == 32) {
                        bankSelects.add(event)
                    } else if (event.data1 !in listOf(120, 123)) {
                        controls[event.data1] = event
                    }
                }
                0xE0 -> pitchWheel = event
            }
        }
        for (event in bankSelects) {
            NativeSynth.control(handle, channel, event.data1, event.data2)
        }
        NativeSynth.setPreset(handle, channel, program, channel == 9)
        NativeSynth.control(handle, channel, 121, 0)
        NativeSynth.control(handle, channel, 7, scaledVolumeValue(channel, 100))
        NativeSynth.control(handle, channel, 11, 127)
        // 本函数不走 trackControl：曲目 CC10 基准从 controls 里取再叠用户 Pan
        val basePan = controls[10]?.let {
            ((it.data2.coerceIn(0, 127) - 64) / 64f).coerceIn(-1f, 1f)
        } ?: 0f
        val panValue = ((basePan + userPans[channel]).coerceIn(-1f, 1f) + 1f)
            .times(63.5f).roundToInt().coerceIn(0, 127)
        NativeSynth.control(handle, channel, 10, panValue)
        NativeSynth.control(handle, channel, 64, 0)
        NativeSynth.pitchWheel(handle, channel, 8192)
        for (event in controls.values) {
            val value = when (event.data1) {
                7 -> scaledVolumeValue(channel, event.data2)
                10 -> panValue
                else -> event.data2
            }
            NativeSynth.control(handle, channel, event.data1, value)
        }
        val wheel = pitchWheel
        if (wheel != null) {
            NativeSynth.pitchWheel(
                handle, channel, wheel.data1 or (wheel.data2 shl 7)
            )
        }
    }

    private fun dispatch(event: PlayEvent) {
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
        if (isNoteBlockChannel(event.channel)) {
            when (event.kind) {
                0x90 -> if (event.data2 > 0) {
                    noteBlockNoteOn(
                        channel = event.channel, pitch = event.data1,
                        velocity = event.data2,
                    )
                } else {
                    shiftedPitch(event.channel, event.data1)
                        ?.let { shifted ->
                            NoteBlockSynth.noteOff(
                                noteBlockHandle, event.channel, shifted,
                            )
                        }
                }
                // 0x80：长音释放（鼓件触发式不截断）；旧版完全忽略
                // noteOff，长音按触发包络衰减完就没声（越来越小）
                0x80 -> shiftedPitch(event.channel, event.data1)
                    ?.let { shifted ->
                        NoteBlockSynth.noteOff(
                            noteBlockHandle, event.channel, shifted,
                        )
                    }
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
        val handle = fontHandleForChannel(event.channel)
        if (handle == 0L) return
        when (event.kind) {
            0x90 -> shiftedPitch(event.channel, event.data1)
                ?.let { shifted ->
                    if (event.data2 > 0) {
                        NativeSynth.noteOn(
                            handle, event.channel, shifted, event.data2,
                        )
                    } else {
                        NativeSynth.noteOff(
                            handle, event.channel, shifted,
                        )
                    }
                }
            0x80 -> shiftedPitch(event.channel, event.data1)
                ?.let { shifted ->
                    NativeSynth.noteOff(handle, event.channel, shifted)
                }
            0xC0 -> NativeSynth.setPreset(
                handle, event.channel, event.data1, event.channel == 9
            )
            0xB0 -> {
                NativeSynth.control(
                    handle, event.channel, event.data1,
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
                        handle, event.channel, 7,
                        scaledVolumeValue(event.channel, 100),
                    )
                    NativeSynth.control(
                        handle, event.channel, 10,
                        panCcValue(event.channel),
                    )
                }
            }
            0xE0 -> NativeSynth.pitchWheel(
                handle, event.channel, event.data1 or (event.data2 shl 7)
            )
            // 0xD0 通道触后 / 0xA0 复音触后：TinySoundFont 不支持，忽略
        }
    }

    // MARK: - 音频焦点与前台服务

    /**
     * 请求音频焦点，返回是否拿到。请求对象只建一份复用：旧版每次
     * 开播新建并覆盖引用，旧请求永不 abandon、监听器泄漏且重复回调。
     * duck：默认系统自动压低且不回调（setWillPauseWhenDucked=false）；
     * 若仍收到 CAN_DUCK 回调说明系统未自动 duck，手动压到 20%，
     * GAIN 时恢复，不改用户主音量。
     */
    private fun requestAudioFocus(): Boolean {
        if (!::appContext.isInitialized) return false
        val audioManager =
            appContext.getSystemService(Context.AUDIO_SERVICE) as AudioManager
        val request = audioFocusRequest ?: AudioFocusRequest.Builder(
            AudioManager.AUDIOFOCUS_GAIN
        )
            .setAudioAttributes(
                AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_MEDIA)
                    .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC)
                    .build()
            )
            .setWillPauseWhenDucked(false)
            .setOnAudioFocusChangeListener { change ->
                when (change) {
                    AudioManager.AUDIOFOCUS_LOSS -> {
                        resumeOnFocusGain.set(false)
                        duckFactor = 1f
                        previewGeneration.incrementAndGet()
                        pause()
                    }
                    AudioManager.AUDIOFOCUS_LOSS_TRANSIENT -> {
                        resumeOnFocusGain.set(_state.value.isPlaying)
                        previewGeneration.incrementAndGet()
                        pause()
                    }
                    AudioManager.AUDIOFOCUS_LOSS_TRANSIENT_CAN_DUCK -> {
                        duckFactor = 0.2f
                        controlExecutor.execute {
                            postSynthOp { refreshAllChannelVolumes() }
                        }
                    }
                    AudioManager.AUDIOFOCUS_GAIN -> {
                        if (duckFactor != 1f) {
                            duckFactor = 1f
                            controlExecutor.execute {
                                postSynthOp { refreshAllChannelVolumes() }
                            }
                        }
                        if (resumeOnFocusGain.getAndSet(false)) {
                            play()
                        }
                    }
                }
            }
            .build()
            .also { audioFocusRequest = it }
        return audioManager.requestAudioFocus(request) ==
            AudioManager.AUDIOFOCUS_REQUEST_GRANTED
    }

    private fun abandonAudioFocus() {
        resumeOnFocusGain.set(false)
        duckFactor = 1f
        val request = audioFocusRequest ?: return
        if (!::appContext.isInitialized) return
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
