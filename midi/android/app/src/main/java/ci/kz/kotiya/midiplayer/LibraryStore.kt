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
// 模块化拆分：自 PlayerEngine.kt 纯搬移，入口与逻辑不变。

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
    // 畸形 MIDI 时长可达天文数字，roundToInt 超 Int 范围抛异常
    val total = minOf(seconds, 359_999_999.0).roundToInt()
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
    // 元数据缓存（路径 -> 长度/修改时间/Song）：reload 旧版每次
    // 全量 readBytes+解析整个曲库，导入/删除/恢复后都要等一轮；
    // 文件未变直接复用，导入新曲只解析新文件，列表秒回。
    private data class CachedSong(
        val length: Long,
        val modified: Long,
        val song: Song,
    )
    private val songCache =
        java.util.concurrent.ConcurrentHashMap<String, CachedSong>()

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
        // 缓存只留现存文件，删曲/改名后旧条目不堆积
        val alivePaths = files.mapTo(mutableSetOf()) { it.absolutePath }
        songCache.keys.retainAll(alivePaths)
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
            // 曲库已有文件（同步/手动放入/恢复）也要限长：超大
            // 文件每次 reload 全量 readBytes+解析会启动 OOM 循环，
            // 且 OOM 不是 Exception 抓不住。超限直接跳过该文件，
            // 曲库其余曲目照常可用。
            if (file.length() > MAX_MIDI_BYTES) return null
            val length = file.length()
            val modified = file.lastModified()
            songCache[file.absolutePath]?.let { cached ->
                if (cached.length == length &&
                    cached.modified == modified
                ) {
                    return cached.song
                }
            }
            val parsed = ParsedMidi.parse(file.readBytes())
            val song = Song(
                id = file.absolutePath,
                title = file.nameWithoutExtension,
                file = file,
                duration = parsed.duration,
                channelCount = parsed.channels.size,
                noteCount = parsed.notes.size,
            )
            songCache[file.absolutePath] =
                CachedSong(length, modified, song)
            song
        } catch (_: Exception) {
            null
        } catch (_: OutOfMemoryError) {
            // 单个畸形文件解析爆内存只跳过它，不拖垮整个曲库扫描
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
        // 限读防 TOCTOU：length 检查后文件被换大时 readBytes 仍爆内存
        val data = file.inputStream().use { input ->
            val out = java.io.ByteArrayOutputStream()
            val buffer = ByteArray(64 * 1024)
            while (true) {
                val read = input.read(buffer)
                if (read < 0) break
                out.write(buffer, 0, read)
                if (out.size() > MAX_MIDI_BYTES) {
                    throw MidiParseException(
                        "文件太大了（超过 64MB），不是正常的 MIDI"
                    )
                }
            }
            out.toByteArray()
        }
        return importBytes(data, file.name)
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
