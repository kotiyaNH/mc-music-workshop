package ci.kz.kotiya.midiplayer.core2

import android.content.Context
import android.content.SharedPreferences
import android.net.Uri
import android.provider.OpenableColumns
import android.system.ErrnoException
import android.system.Os
import android.system.OsConstants
import java.io.File
import java.io.FileOutputStream
import java.io.InputStream
import java.security.MessageDigest
import java.util.Locale
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import kotlin.math.roundToInt
import kotlin.math.roundToLong
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import ci.kz.kotiya.midiplayer.ChannelTimbreStore
import ci.kz.kotiya.midiplayer.PlaybackMemory
import org.json.JSONObject

/**
 * core2 曲库：文件存 filesDir/MIDIPlayer，回收站 MIDIPlayer/trash/，
 * 与旧 LibraryStore/PlaybackMemory/LibraryCoverWall 兼容旧数据：
 *
 * - 收藏/最近/断点仍存 SharedPreferences "playback_memory" 的
 *   favSongs（StringSet）/ lastPlayedSongs / resumeSongs（JSON）三键；
 * - 显示名别名仍存 "library_aliases" 的 "aliases" 键（JSON）；
 * - 落盘的键仍是旧版的本机绝对路径，内存里统一用文件名 id
 *   （[CoreTrack.id]），读入时两种键都认并归一化，新旧版本可互读。
 *
 * 所有文件操作（reload/import/delete/restore/rename）都是阻塞 IO，
 * 调用方须在 IO 线程；init 与 [reloadAsync] 已自带后台扫描。
 */

/** 曲库一首曲。[id] 为文件名（含扩展名），[title] 为去扩展名原名。 */
data class CoreTrack(
    val id: String,
    val title: String,
    val file: File,
    val duration: Double,
    val channelCount: Int,
    val noteCount: Int,
    /** 文件大小（字节），扫描/导入时填充；0 = 未知，
     *  未命名小字格式化时回退读文件。 */
    val fileSizeBytes: Long = 0L,
    /** 添加日期（文件创建时刻，缺失退修改时刻，epoch ms），
     *  扫描/导入时填充；0 = 未知，同上回退。 */
    val addedAtMillis: Long = 0L,
) {
    val subtitle: String
        get() = "${coreFormatTime(duration)} · $channelCount 通道 · $noteCount 音符"

    /**
     * 未命名曲目小字：原始文件名 + 大小 + 添加日期，
     * 如「3d38…c4.mid · 128 KB · 2026-12-23 添加」。
     * 仅显示名为「未命名曲目（N）」时返回（用户明确要
     * 看原始文件名，此处是唯一露哈希名的地方）；
     * 已改名/有原名的曲目返回 null，走普通 [subtitle]。
     * 双端同格式（iOS CoreTrack.unnamedDetailSubtitle）。
     */
    fun unnamedDetailSubtitle(displayTitle: String): String? {
        if (displayTitle != "未命名曲目" &&
            !displayTitle.startsWith("未命名曲目 ")
        ) {
            return null
        }
        var size = fileSizeBytes
        var added = addedAtMillis
        if (size <= 0L || added <= 0L) {
            if (size <= 0L) size = runCatching { file.length() }
                .getOrDefault(0L)
            if (added <= 0L) added = runCatching {
                file.lastModified()
            }.getOrDefault(0L)
        }
        val parts = mutableListOf(id)
        if (size > 0L) parts += coreFileSizeText(size)
        if (added > 0L) parts += "${coreAddedDateText(added)} 添加"
        return parts.joinToString(" · ")
    }

    /** 标题下方小字统一口径：未命名显原始文件名+大小+
     *  添加日期，其余显时长·通道·音符。 */
    fun subtitleFor(displayTitle: String): String =
        unnamedDetailSubtitle(displayTitle) ?: subtitle
}

/** 文件大小文本：B/KB/MB/GB，1 位小数去尾零（双端同口径）。 */
fun coreFileSizeText(bytes: Long): String {
    val units = listOf("B", "KB", "MB", "GB")
    var value = bytes.toDouble()
    var unit = 0
    while (value >= 1024.0 && unit < units.lastIndex) {
        value /= 1024.0
        unit += 1
    }
    if (unit == 0) return "$bytes B"
    val rounded = kotlin.math.round(value * 10) / 10
    return if (rounded == kotlin.math.floor(rounded)) {
        "${rounded.toInt()} ${units[unit]}"
    } else {
        String.format(Locale.US, "%.1f %s", rounded, units[unit])
    }
}

/** 添加日期文本 yyyy-MM-dd（本地时区，双端同口径）。 */
fun coreAddedDateText(epochMillis: Long): String {
    val date = java.time.Instant.ofEpochMilli(epochMillis)
        .atZone(java.time.ZoneId.systemDefault()).toLocalDate()
    return String.format(
        Locale.US, "%04d-%02d-%02d",
        date.year, date.monthValue, date.dayOfMonth,
    )
}

/** 文件添加时刻：创建时间优先，取不到退修改时间。 */
fun coreFileAddedAtMillis(file: File): Long {
    val created = runCatching {
        java.nio.file.Files.readAttributes(
            file.toPath(),
            java.nio.file.attribute.BasicFileAttributes::class.java,
        ).creationTime().toMillis()
    }.getOrDefault(0L)
    return if (created > 0L) created else file.lastModified()
}

/** 秒 -> "m:ss"（畸形时长钳制，不抛异常）。 */
fun coreFormatTime(seconds: Double): String {
    if (!seconds.isFinite() || seconds < 0) return "0:00"
    val total = minOf(seconds, 359_999_999.0).roundToInt()
    return String.format(Locale.US, "%d:%02d", total / 60, total % 60)
}

/** 导入回执：[duplicate]=true 表示内容指纹已在曲库，未重复落盘。 */
data class CoreImportResult(
    val track: CoreTrack,
    val duplicate: Boolean,
)

/** [CoreSyncKeys.parseKey] 的解析结果。 */
data class CoreSyncKeyParts(
    /** 内容 SHA-256（metaOnly 时为元数据哈希）。 */
    val fingerprint: String,
    val sizeBytes: Long,
    val durationMs: Long,
    val noteCount: Int,
    val channelCount: Int,
    val fileName: String,
    /** true = 文件不可读时的元数据指纹（v2m），非内容哈希。 */
    val metaOnly: Boolean,
)

/**
 * 跨端同步键，与旧 LibrarySyncKeys 逐字一致：
 * "v2:<文件内容 SHA-256>:<字节数>:<时长ms>:<音符数>:<通道数>:<文件名>"，
 * 文件不可读/过大时退化 "v2m:<元数据哈希>:<同结构>"。
 * 文件名口径：file.name（空则 id 末段，再空则 title+".mid"），
 * '/' 与 '\' 换 '_'，截断 180 字符且不切断代理对。
 * 时长口径：duration 有限且 >0 时 (duration*1000) 四舍五入，否则 0。
 */
object CoreSyncKeys {
    const val MAX_NAME_PART_CHARS = 180

    /** 超过此大小不做内容哈希，退元数据指纹（与旧版一致）。 */
    private const val MAX_HASH_BYTES = 128L * 1024 * 1024

    /** 合法键总长上限（与旧 LibrarySyncProtocol.MAX_NAME_CHARS 一致）。 */
    private const val MAX_KEY_CHARS = 512

    // 内容哈希缓存：路径|大小|mtime -> SHA-256，重复导出不重读
    private val hashCache = ConcurrentHashMap<String, String>()

    fun fileNameOf(track: CoreTrack): String {
        val raw = track.file.name.takeIf { it.isNotBlank() }
            ?: track.id.substringAfterLast('/').substringAfterLast('\\')
                .takeIf { it.isNotBlank() }
            ?: (track.title.ifBlank { "unnamed" } + ".mid")
        return raw.replace('/', '_').replace('\\', '_')
    }

    /** 指纹键中的文件名段（截断口径与旧版一致）。 */
    fun namePartOf(track: CoreTrack): String {
        val truncated = fileNameOf(track).take(MAX_NAME_PART_CHARS)
        return if (truncated.isNotEmpty() &&
            truncated.last().isHighSurrogate()
        ) {
            truncated.dropLast(1)
        } else {
            truncated
        }
    }

    private fun durationMsOf(track: CoreTrack): Long =
        if (track.duration.isFinite() && track.duration > 0) {
            (track.duration * 1000.0).roundToLong().coerceAtLeast(0L)
        } else {
            0L
        }

    private fun sha256Hex(bytes: ByteArray): String =
        MessageDigest.getInstance("SHA-256").digest(bytes)
            .joinToString("") { "%02x".format(it.toInt() and 0xFF) }

    /** 流式内容哈希；文件缺失/过大/读失败返回 null（退元数据指纹）。 */
    private fun contentHash(file: File): String? {
        val length = try {
            file.length()
        } catch (_: Exception) {
            return null
        }
        if (!file.isFile || length <= 0L || length > MAX_HASH_BYTES) {
            return null
        }
        val cacheKey =
            file.absolutePath + "|" + length + "|" + file.lastModified()
        hashCache[cacheKey]?.let { return it }
        val hash = try {
            val digest = MessageDigest.getInstance("SHA-256")
            file.inputStream().buffered().use { input ->
                val buffer = ByteArray(64 * 1024)
                while (true) {
                    val read = input.read(buffer)
                    if (read < 0) break
                    digest.update(buffer, 0, read)
                }
            }
            digest.digest()
                .joinToString("") { "%02x".format(it.toInt() and 0xFF) }
        } catch (_: Exception) {
            return null
        }
        if (hashCache.size > 4096) hashCache.clear()
        hashCache[cacheKey] = hash
        return hash
    }

    /**
     * 曲目的稳定同步键（内容指纹优先，元数据指纹兜底）。
     * 会读文件算哈希：调用方须在 IO 线程。
     */
    fun fingerprintKey(track: CoreTrack): String {
        val name = namePartOf(track)
        val size = try {
            track.file.length().coerceAtLeast(0L)
        } catch (_: Exception) {
            0L
        }
        val durationMs = durationMsOf(track)
        val notes = track.noteCount.coerceAtLeast(0)
        val channels = track.channelCount.coerceAtLeast(0)
        val meta = "$size:$durationMs:$notes:$channels:$name"
        val hash = contentHash(track.file)
        return if (hash != null) {
            "v2:$hash:$meta"
        } else {
            val metaHash = sha256Hex(
                "meta|$name|$size|$durationMs|$notes|$channels"
                    .toByteArray(Charsets.UTF_8)
            )
            "v2m:$metaHash:$meta"
        }
    }

    /** 解析指纹键；旧纯文件名键或非法键返回 null（校验与旧版一致）。 */
    fun parseKey(key: String): CoreSyncKeyParts? {
        val metaOnly = when {
            key.startsWith("v2:") -> false
            key.startsWith("v2m:") -> true
            else -> return null
        }
        val parts = key.split(":", limit = 7)
        if (parts.size != 7) return null
        val fingerprint = parts[1]
        if (fingerprint.length != 64 ||
            !fingerprint.all { it in '0'..'9' || it in 'a'..'f' }
        ) {
            return null
        }
        val size = parts[2].toLongOrNull() ?: return null
        val durationMs = parts[3].toLongOrNull() ?: return null
        val notes = parts[4].toIntOrNull() ?: return null
        val channels = parts[5].toIntOrNull() ?: return null
        val name = parts[6]
        if (size < 0L || durationMs < 0L || notes < 0 ||
            channels !in 0..1024 || !isValidLegacyName(name)
        ) {
            return null
        }
        return CoreSyncKeyParts(
            fingerprint = fingerprint,
            sizeBytes = size,
            durationMs = durationMs,
            noteCount = notes,
            channelCount = channels,
            fileName = name,
            metaOnly = metaOnly,
        )
    }

    fun isFingerprintKey(key: String): Boolean = parseKey(key) != null

    /**
     * 合法同步键：指纹键，或旧纯文件名键。以 "v2:"/"v2m:" 开头但
     * 解析失败的一律拒绝，不降级当文件名（与旧版一致）。
     */
    fun isValidKey(key: String): Boolean {
        if (key.length > MAX_KEY_CHARS) return false
        if (key.startsWith("v2:") || key.startsWith("v2m:")) {
            return parseKey(key) != null
        }
        return isValidLegacyName(key)
    }

    /** 报告展示标签：文件名（指纹键附短码，同名异曲可区分）。 */
    fun displayLabel(key: String): String {
        val parts = parseKey(key) ?: return key
        return parts.fileName + "（指纹 " + parts.fingerprint.take(8) + "）"
    }

    private fun isValidLegacyName(name: String): Boolean =
        name.isNotBlank() &&
            name.length <= MAX_KEY_CHARS &&
            '/' !in name && '\\' !in name && name != "." && name != ".."
}

class CoreLibrary(context: Context) {
    private val appContext: Context = context.applicationContext

    // 全 App 单一状态：即使旧调用点仍直接构造 CoreLibrary(...)，
    // 所有实例也共用同一份 SharedState（曲库/收藏/别名/锁/缓存），
    // 不会出现 MainActivity 与 Dock 各持一份、互不刷新的双实例。
    // 新代码请用 [getInstance] 拿注册的单例本身。
    private val shared = sharedState()

    private val _tracks = shared.tracks
    /** 曲库列表（按文件修改时间倒序）。 */
    val tracks: StateFlow<List<CoreTrack>> = _tracks.asStateFlow()

    private val _isLoading = shared.isLoading
    val isLoading: StateFlow<Boolean> = _isLoading.asStateFlow()

    private val _favorites = shared.favorites
    /** 收藏的曲目 id（文件名）集合。 */
    val favorites: StateFlow<Set<String>> = _favorites.asStateFlow()

    private val _lastPlayed = shared.lastPlayed
    /** 最近播放：id -> 时刻（秒，epoch）。 */
    val lastPlayed: StateFlow<Map<String, Double>> = _lastPlayed.asStateFlow()

    private val _resume = shared.resume
    /** 断点续播：id -> 位置（秒）。 */
    val resume: StateFlow<Map<String, Double>> = _resume.asStateFlow()

    private val _aliases = shared.aliases
    /** 显示名别名：id -> 别名（只改显示，不改文件）。 */
    val aliases: StateFlow<Map<String, String>> = _aliases.asStateFlow()

    private val _displayTitles = shared.displayTitles
    /** 每首曲的显示名（别名 > 去哈希前缀原名 > 未命名曲目 N）。 */
    val displayTitles: StateFlow<Map<String, String>> =
        _displayTitles.asStateFlow()

    private val _trash = shared.trash
    /** 回收站文件（按修改时间倒序），随 reload/删除/恢复/清空刷新。 */
    val trash: StateFlow<List<File>> = _trash.asStateFlow()

    /** 曲库目录 filesDir/MIDIPlayer（不存在则创建）。 */
    val directory: File
        get() {
            val dir = File(appContext.filesDir, "MIDIPlayer")
            if (!dir.exists()) dir.mkdirs()
            return dir
        }

    /** 回收站目录 MIDIPlayer/trash（不存在则创建）。 */
    val trashDirectory: File
        get() {
            val dir = File(directory, "trash")
            if (!dir.exists()) dir.mkdirs()
            return dir
        }

    private val ioScope = shared.ioScope
    private val reloadLock = shared.reloadLock
    private val fileOpLock = shared.fileOpLock
    private val memoryLock = shared.memoryLock
    private val aliasLock = shared.aliasLock

    // 元数据缓存（路径 -> 长度/mtime/曲目）：文件未变不重解析
    private data class CachedTrack(
        val length: Long,
        val modified: Long,
        val track: CoreTrack,
    )
    private val trackCache = shared.trackCache

    private val memoryPrefs: SharedPreferences by lazy {
        appContext.getSharedPreferences(PREFS_MEMORY, Context.MODE_PRIVATE)
    }
    private val aliasPrefs: SharedPreferences by lazy {
        appContext.getSharedPreferences(PREFS_ALIASES, Context.MODE_PRIVATE)
    }

    init {
        registerInstance(this)
        // 只首个实例做初始加载+扫描，后续构造只是同一状态的门面。
        if (shared.initialized.compareAndSet(false, true)) {
            loadMemory()
            loadAliases()
            ioScope.launch { reload() }
        }
    }

    /**
     * 同步合并/导入等外部写盘后调用：收藏/最近/断点/别名内存态
     * 从落盘重读，不被旧缓存覆盖写回（reload() 扫描时也会做）。
     */
    fun reloadMemoryAndAliases() {
        loadMemory()
        loadAliases()
        refreshDisplayTitles()
        CorePlayer.refreshCurrentDisplayTitle()
    }

    // -----------------------------------------------------------------
    // 扫描
    // -----------------------------------------------------------------

    fun reloadAsync() {
        ioScope.launch { reload() }
    }

    /**
     * 同步扫描曲库根目录 .mid/.midi（阻塞，须 IO 线程）。
     * 目录不可读时保留旧列表与记忆，不清空。解析失败/超 64MB 的
     * 文件跳过，其余照常。扫描成功后清理已不存在曲目的
     * 收藏/最近/断点残留（回收站中的按原名保留，恢复后不丢）。
     */
    fun reload() {
        synchronized(reloadLock) {
            _isLoading.value = true
            try {
                val dir = directory
                val listed = if (dir.isDirectory) dir.listFiles() else null
                if (listed == null) return
                val files = listed
                    .filter {
                        it.isFile &&
                            it.extension.lowercase() in listOf("mid", "midi")
                    }
                    .sortedWith(
                        compareByDescending<File> { it.lastModified() }
                            .thenBy { it.name }
                    )
                // 持久元数据索引：冷启动先查索引（名+大小+mtime），
                // 命中免全量解析；未命中才解析，扫完原子写回。
                // 索引损坏/版本不符直接忽略走全解析，不拖垮扫描
                val metaIndex = loadMetaIndex()
                val result = files.mapNotNull {
                    makeTrack(it, metaIndex[it.name])
                }
                saveMetaIndex(result)
                val alivePaths = files.mapTo(mutableSetOf()) {
                    it.absolutePath
                }
                trackCache.keys.retainAll(alivePaths)
                // 外部写盘（同步导入/PlaybackMemory）先并入内存，
                // 再 prune/落盘，旧缓存绝不覆盖新合并结果。
                loadMemory()
                loadAliases()
                // 显示名先于曲目列表发布，避免 UI 拿到新曲目时
                // displayTitles 还没跟上、回退裸露哈希原名。
                _displayTitles.value =
                    Companion.displayTitles(result, _aliases.value)
                _tracks.value = result
                refreshTrash()
                val known = files.mapTo(mutableSetOf()) { it.name }
                trashDirectory.listFiles()?.forEach { trashed ->
                    known.add(trashOriginalName(trashed))
                }
                pruneMemory(known)
            } finally {
                _isLoading.value = false
            }
        }
    }

    private data class MetaEntry(
        val length: Long, val modified: Long,
        val duration: Double, val channels: Int, val notes: Int,
    )

    private fun metaIndexFile(): File =
        File(appContext.filesDir, "core-library-meta-v1.tsv")

    private fun loadMetaIndex(): Map<String, MetaEntry> {
        return try {
            val file = metaIndexFile()
            if (!file.isFile || file.length() > 4L * 1024 * 1024) {
                return emptyMap()
            }
            val lines = file.readLines(Charsets.UTF_8)
            if (lines.firstOrNull() != "v1") return emptyMap()
            val out = HashMap<String, MetaEntry>()
            for (line in lines.drop(1)) {
                val parts = line.split('\t')
                if (parts.size != 6) continue
                val name = java.net.URLDecoder.decode(
                    parts[0], Charsets.UTF_8.name(),
                )
                val length = parts[1].toLongOrNull() ?: continue
                val modified = parts[2].toLongOrNull() ?: continue
                val duration = parts[3].toDoubleOrNull() ?: continue
                val channels = parts[4].toIntOrNull() ?: continue
                val notes = parts[5].toIntOrNull() ?: continue
                if (!duration.isFinite() || duration < 0 ||
                    channels !in 0..1024 || notes < 0
                ) {
                    continue
                }
                out[name] = MetaEntry(
                    length, modified, duration, channels, notes,
                )
            }
            out
        } catch (_: Exception) {
            emptyMap()
        }
    }

    private fun saveMetaIndex(tracks: List<CoreTrack>) {
        try {
            val file = metaIndexFile()
            val text = buildString {
                append("v1\n")
                for (track in tracks) {
                    append(
                        java.net.URLEncoder.encode(
                            track.id, Charsets.UTF_8.name(),
                        ),
                    )
                    append('\t').append(track.fileSizeBytes)
                    append('\t').append(track.file.lastModified())
                    append('\t').append(track.duration)
                    append('\t').append(track.channelCount)
                    append('\t').append(track.noteCount)
                    append('\n')
                }
            }
            // 内容没变不写盘：每次 reload 都写是纯 IO 浪费
            if (file.isFile &&
                file.readText(Charsets.UTF_8) == text
            ) {
                return
            }
            val tmp = File(file.parentFile, file.name + ".tmp")
            tmp.writeText(text, Charsets.UTF_8)
            if (!tmp.renameTo(file)) {
                tmp.copyTo(file, overwrite = true)
                tmp.delete()
            }
        } catch (_: Exception) {
            // 索引只是加速缓存，写失败下次全解析，不报错
        }
    }

    private fun makeTrack(
        file: File,
        meta: MetaEntry? = null,
    ): CoreTrack? {
        return try {
            val length = file.length()
            if (length > CoreMidi.MAX_INPUT_BYTES) return null
            val modified = file.lastModified()
            trackCache[file.absolutePath]?.let { cached ->
                if (cached.length == length &&
                    cached.modified == modified
                ) {
                    return cached.track
                }
            }
            // 索引命中：元数据未变免解析（冷启动不再全库
            // 全量解析成 notes/events 对象图）
            if (meta != null && meta.length == length &&
                meta.modified == modified
            ) {
                val track = CoreTrack(
                    id = file.name,
                    title = file.nameWithoutExtension,
                    file = file,
                    duration = meta.duration,
                    channelCount = meta.channels,
                    noteCount = meta.notes,
                    fileSizeBytes = length,
                    addedAtMillis = coreFileAddedAtMillis(file),
                )
                trackCache[file.absolutePath] =
                    CachedTrack(length, modified, track)
                return track
            }
            // 解析缓存：扫描的全量解析结果留给点播命中，
            // 不再扫一遍丢弃、点播再读盘重解析。
            val parsed = CoreMidi.parseCached(file)
            val track = CoreTrack(
                id = file.name,
                title = file.nameWithoutExtension,
                file = file,
                duration = parsed.duration,
                channelCount = parsed.channels.size,
                noteCount = parsed.notes.size,
                fileSizeBytes = length,
                addedAtMillis = coreFileAddedAtMillis(file),
            )
            trackCache[file.absolutePath] =
                CachedTrack(length, modified, track)
            track
        } catch (_: Exception) {
            null
        } catch (_: OutOfMemoryError) {
            // 单个畸形文件爆内存只跳过它，不拖垮整库扫描
            null
        }
    }

    fun trackById(id: String): CoreTrack? {
        val normalized = normalizeId(id)
        return _tracks.value.firstOrNull { it.id == normalized }
    }

    // -----------------------------------------------------------------
    // 导入（去重 + 原子落盘）
    // -----------------------------------------------------------------

    /** 导入外部 App 打开的 MIDI（阻塞，须 IO 线程）。 */
    fun importFromUri(uri: Uri): CoreTrack =
        importFromUriWithResult(uri).track

    /** 同 [importFromUri]，另回执是否内容重复（未重复落盘）。 */
    fun importFromUriWithResult(uri: Uri): CoreImportResult {
        val data = appContext.contentResolver.openInputStream(uri)?.use {
            readLimited(it)
        } ?: throw CoreMidiParseException("读不到这个文件，重新选一次试试")
        val name = queryDisplayName(uri) ?: uri.lastPathSegment ?: "未命名.mid"
        return importBytesWithResult(data, name)
    }

    /** 导入本地文件（阻塞，须 IO 线程）。 */
    fun importFromFile(file: File): CoreTrack =
        importFromFileWithResult(file).track

    /** 同 [importFromFile]，另回执是否内容重复（未重复落盘）。 */
    /** 批量导入前清一次残留临时文件（逐首清是重复扫目录）。 */
    fun prepareBatchImport() {
        synchronized(fileOpLock) { cleanupStaleImportTemps(directory) }
    }

    fun importFromFileWithResult(
        file: File,
        deferReload: Boolean = false,
    ): CoreImportResult {
        if (!file.isFile) {
            throw CoreMidiParseException("文件不存在：${file.name}")
        }
        if (file.length() > CoreMidi.MAX_INPUT_BYTES) {
            throw CoreMidiParseException("文件太大了（超过 64MB），不是正常的 MIDI")
        }
        val data = file.inputStream().use { readLimited(it) }
        return importBytesWithResult(data, file.name, deferReload)
    }

    /**
     * 导入 MIDI 字节（阻塞，须 IO 线程）：哈希+带缓存解析验证，
     * 再按内容 SHA-256 去重（已有同内容直接返回已有曲目），
     * 文件名净化限长，
     * 临时文件 + fsync + rename 原子落盘，同名自动加序号。
     */
    fun importBytes(data: ByteArray, rawName: String): CoreTrack =
        importBytesWithResult(data, rawName).track

    /** 同 [importBytes]，另回执是否内容重复（未重复落盘）。 */
    fun importBytesWithResult(
        data: ByteArray,
        rawName: String,
        deferReload: Boolean = false,
    ): CoreImportResult = synchronized(fileOpLock) {
        importBytesLocked(data, rawName, deferReload)
    }

    private fun importBytesLocked(
        data: ByteArray,
        rawName: String,
        deferReload: Boolean = false,
    ): CoreImportResult {
        if (data.size > CoreMidi.MAX_INPUT_BYTES) {
            throw CoreMidiParseException("文件太大了（超过 64MB），不是正常的 MIDI")
        }
        // 哈希先算：解析缓存与内容去重共用同一份 SHA-256，
        // 重复导入同内容直接命中缓存免解析。
        val hash = sha256Hex(data)
        val parsed = CoreMidi.parseCached(data, hash)
        val dir = directory
        // 持 fileOpLock 时不可能有本进程导入正在写临时文件，
        // 此刻残留的 .importing-* 必是上次被杀进程留下的，清掉。
        // 批量模式由 prepareBatchImport 只清一次
        if (!deferReload) cleanupStaleImportTemps(dir)
        // 内容去重：先比大小再算哈希，避免每次导入读遍全库；
        // 直接扫目录而非 tracks，启动扫描未完成时也不漏
        val existing = dir.listFiles()
            ?.filter {
                it.isFile &&
                    it.extension.lowercase() in listOf("mid", "midi") &&
                    it.length() == data.size.toLong()
            }
            .orEmpty()
        for (file in existing) {
            if (runCatching { sha256Hex(file) }.getOrNull() == hash) {
                // 登记文件键：reload 扫描与点播命中免重解析。
                CoreMidi.cacheParsed(file, parsed, data, hash)
                if (!deferReload) reload()
                val existingTrack = trackById(file.name) ?: CoreTrack(
                    id = file.name,
                    title = file.nameWithoutExtension,
                    file = file,
                    duration = parsed.duration,
                    channelCount = parsed.channels.size,
                    noteCount = parsed.notes.size,
                    fileSizeBytes = file.length(),
                    addedAtMillis = coreFileAddedAtMillis(file),
                )
                return CoreImportResult(existingTrack, duplicate = true)
            }
        }
        // 落盘绝不覆盖：目标名在选名后被外部写入占用时，
        // atomicWrite 返回 false，换下一个序号名重试。
        val cleanName = sanitizeFileName(rawName)
        var dest = uniqueFile(dir, cleanName)
        var attempts = 0
        while (!atomicWrite(dest, data)) {
            attempts += 1
            if (attempts > 100) {
                throw CoreMidiParseException("导入失败：同名文件太多，请改名后重试")
            }
            dest = uniqueFile(dir, cleanName)
        }
        // staleClear：新曲占了旧 id（旧曲在回收站/已真删，
        // 否则 uniqueFile 会加序号）时，旧曲的收藏/别名/
        // 最近/断点/歌单/音色引用一律不清会串认到新曲
        // （与 iOS staleClearIDs 同口径）。与回收站同名同
        // 内容（删后重导入同一首）身份未变，保留其记忆。
        val sameAsTrashed = trashDirectory.listFiles()?.any {
            it.isFile && trashOriginalName(it) == dest.name &&
                it.length() == data.size.toLong() &&
                runCatching { sha256Hex(it) }.getOrNull() == hash
        } == true
        if (!sameAsTrashed) clearStaleReferences(dest.name)
        // 登记文件键：紧随的 reload 扫描与点播命中免重解析
        // （此前导入解析完 reload 必再全量解析一遍）。
        CoreMidi.cacheParsed(dest, parsed, data, hash)
        // 批量导入跳过逐首全量 reload（O(m·n)），批末统一刷
        if (!deferReload) reload()
        val importedTrack = trackById(dest.name) ?: CoreTrack(
            id = dest.name,
            title = dest.nameWithoutExtension,
            file = dest,
            duration = parsed.duration,
            channelCount = parsed.channels.size,
            noteCount = parsed.notes.size,
            fileSizeBytes = data.size.toLong(),
            addedAtMillis = System.currentTimeMillis(),
        )
        return CoreImportResult(importedTrack, duplicate = false)
    }

    /** 清上次被杀进程留下的导入临时文件（须持 fileOpLock）。 */
    private fun cleanupStaleImportTemps(dir: File) {
        dir.listFiles()?.forEach { file ->
            if (file.isFile && file.name.startsWith(".") &&
                ".importing-" in file.name
            ) {
                file.delete()
            }
        }
    }

    /**
     * 临时文件写满 + fsync + 同目录落盘，失败不留半成品。
     * 返回 false = 目标名已被占用（选名后被外部写入），
     * 调用方换名重试，绝不覆盖已有文件：rename 在 Linux 上
     * 会静默覆盖，故优先硬链接落盘（目标存在即 EEXIST 失败，
     * 天然原子不覆盖）；文件系统不支持硬链接时才退 rename，
     * 且 rename 前复查目标不存在。
     */
    private fun atomicWrite(dest: File, data: ByteArray): Boolean {
        val tmp = File(
            dest.parentFile,
            "." + dest.name + ".importing-" + UUID.randomUUID()
        )
        try {
            FileOutputStream(tmp).use { out ->
                out.write(data)
                out.flush()
                out.fd.sync()
            }
            val linked = try {
                Os.link(tmp.absolutePath, dest.absolutePath)
                true
            } catch (e: ErrnoException) {
                if (e.errno == OsConstants.EEXIST) {
                    tmp.delete()
                    return false
                }
                false
            }
            if (linked) {
                tmp.delete()
            } else {
                if (dest.exists()) {
                    tmp.delete()
                    return false
                }
                if (!tmp.renameTo(dest)) {
                    // rename 失败可能正是目标刚被占用：换名重试，
                    // 而非报错或覆盖。
                    tmp.delete()
                    if (dest.exists()) return false
                    throw CoreMidiParseException("导入失败：无法落盘，请重试")
                }
            }
            fsyncDirectory(dest.parentFile)
            return true
        } catch (e: CoreMidiParseException) {
            tmp.delete()
            throw e
        } catch (e: Exception) {
            tmp.delete()
            throw CoreMidiParseException(
                "导入失败：${e.message ?: "存储空间不足或写入出错"}"
            )
        }
    }

    private fun fsyncDirectory(dir: File?) {
        if (dir == null) return
        runCatching {
            val fd = Os.open(dir.absolutePath, OsConstants.O_RDONLY, 0)
            try {
                Os.fsync(fd)
            } finally {
                Os.close(fd)
            }
        }
    }

    /** 限读 64MB，超限抛错（防伪装大文件整份读入 OOM）。 */
    private fun readLimited(input: InputStream): ByteArray {
        val out = java.io.ByteArrayOutputStream()
        val buffer = ByteArray(64 * 1024)
        while (true) {
            val read = input.read(buffer)
            if (read < 0) break
            out.write(buffer, 0, read)
            if (out.size() > CoreMidi.MAX_INPUT_BYTES) {
                throw CoreMidiParseException(
                    "文件太大了（超过 64MB），不是正常的 MIDI"
                )
            }
        }
        return out.toByteArray()
    }

    private fun queryDisplayName(uri: Uri): String? {
        return try {
            appContext.contentResolver
                .query(
                    uri,
                    arrayOf(OpenableColumns.DISPLAY_NAME),
                    null, null, null,
                )
                ?.use { cursor ->
                    if (cursor.moveToFirst()) {
                        val index = cursor.getColumnIndex(
                            OpenableColumns.DISPLAY_NAME
                        )
                        if (index >= 0) cursor.getString(index) else null
                    } else {
                        null
                    }
                }
        } catch (_: Exception) {
            null
        }
    }

    private fun sha256Hex(data: ByteArray): String =
        MessageDigest.getInstance("SHA-256").digest(data)
            .joinToString("") { "%02x".format(it.toInt() and 0xFF) }

    /** 流式哈希，不把整文件读进内存。 */
    private fun sha256Hex(file: File): String {
        val digest = MessageDigest.getInstance("SHA-256")
        file.inputStream().buffered().use { input ->
            val buffer = ByteArray(64 * 1024)
            while (true) {
                val read = input.read(buffer)
                if (read < 0) break
                digest.update(buffer, 0, read)
            }
        }
        return digest.digest()
            .joinToString("") { "%02x".format(it.toInt() and 0xFF) }
    }

    /** 同名自动加 " 2"、" 3"… 序号（保留扩展名）。 */
    private fun uniqueFile(dir: File, name: String): File {
        var dest = File(dir, name)
        if (!dest.exists()) return dest
        val base = name.substringBeforeLast('.')
        val ext = name.substringAfterLast('.', "mid")
        var counter = 2
        while (dest.exists()) {
            dest = File(dir, "$base $counter.$ext")
            counter += 1
        }
        return dest
    }

    // -----------------------------------------------------------------
    // 删除 / 回收站 / 重命名
    // -----------------------------------------------------------------

    /**
     * 删曲：移入 trash/（时间戳前缀防重名），不真删。
     * 阻塞 IO，成功返回 true；移入失败宁可留在曲库。
     */
    fun delete(track: CoreTrack): Boolean = synchronized(fileOpLock) {
        val file = track.file
        if (!file.isFile) return@synchronized false
        val dest = uniqueFile(
            trashDirectory,
            "${System.currentTimeMillis()}_${file.name}",
        )
        val moved = moveFile(file, dest)
        if (moved) {
            CoreMidi.retargetCached(file, dest)
            // 删的正是当前曲：停播清状态/通知并移出队列，
            // 不依赖每个 UI 入口自己记得 stopAndClear。
            CorePlayer.onTrackDeleted(track.id)
            reload()
        }
        moved
    }

    /** 回收站文件（按修改时间倒序），并同步刷新 [trash]。 */
    fun trashFiles(): List<File> {
        refreshTrash()
        return _trash.value
    }

    private fun refreshTrash() {
        _trash.value = trashDirectory.listFiles()
            ?.filter {
                it.isFile &&
                    it.extension.lowercase() in listOf("mid", "midi")
            }
            ?.sortedByDescending { it.lastModified() }
            ?: emptyList()
    }

    /**
     * 回收站曲目显示名：别名 > 去时间戳/哈希前缀原名 >
     * 「未命名曲目 N」（编号池为回收站内纯哈希名，按原名
     * 排序，含已设别名的，与曲库 displayTitles 同口径）。
     */
    fun trashTitle(trashed: File): String {
        val original = trashOriginalName(trashed)
        loadAliases()
        _aliases.value[normalizeId(original)]
            ?.takeIf { it.isNotBlank() }
            ?.let { return it }
        val base = File(original).nameWithoutExtension
        stripHashPrefix(base)?.let { return it }
        val pool = (trashDirectory.listFiles()
            ?.filter {
                it.isFile &&
                    it.extension.lowercase() in listOf("mid", "midi")
            }
            ?.map { trashOriginalName(it) }
            .orEmpty() + original)
            .distinct()
            .filter {
                stripHashPrefix(
                    File(it).nameWithoutExtension,
                ) == null
            }
            .sorted()
        val number = pool.indexOf(original) + 1
        return "未命名曲目 ${if (number > 0) number else 1}"
    }

    /**
     * 文件改名后全部引用随迁：收藏/最近/断点、显示名别名、
     * 歌单 trackIds、每轨音色指定，缺一处改名后就丢一处。
     */
    private fun migrateReferences(fromId: String, toId: String) {
        migrateMemory(fromId, toId)
        migrateAlias(fromId, toId)
        CorePlaylistStore.getInstance(appContext)
            .migrateTrackId(fromId, toId)
        // 每轨音色落盘键是绝对路径（同步导入口径），文件名
        // 键是旧口径：两份都迁，只迁文件名恒 no-op，改名后
        // 同步对账找不到音色会写墓碑扩散删除
        ChannelTimbreStore.migrate(appContext, fromId, toId)
        ChannelTimbreStore.migrate(
            appContext,
            File(directory, fromId).absolutePath,
            File(directory, toId).absolutePath,
        )
    }

    /**
     * 清同名旧曲残留引用（staleClear）：收藏/最近/断点、
     * 显示名别名、歌单 trackIds、每轨音色（文件名键与
     * 绝对路径键两份）。PlaybackMemory 与本类共写同一
     * prefs，清完重读其内存态，防旧缓存下次 save 写回
     * 复活串认。
     */
    private fun clearStaleReferences(id: String) {
        clearMemory(id)
        removeAlias(id)
        CorePlaylistStore.getInstance(appContext)
            .removeTrackIdAll(id)
        ChannelTimbreStore.removeSong(appContext, id)
        ChannelTimbreStore.removeSong(
            appContext,
            File(directory, id).absolutePath,
        )
        PlaybackMemory.reload(appContext)
    }

    /**
     * 从回收站恢复一首（同名自动加序号）。阻塞 IO。
     * 原名仍在曲库时（现曲占着原名）绝不迁移记忆/别名/
     * 歌单/音色——那些引用现在属于现曲，迁走等于偷现曲的
     * 收藏与歌单位置；恢复曲以序号名作为新曲入，引用留原地。
     * 原名不在库却因竞态改了名时才随迁。
     */
    fun restoreTrash(trashed: File): Boolean = synchronized(fileOpLock) {
        if (!trashed.isFile) return@synchronized false
        val original = trashOriginalName(trashed)
        val originalInLibrary = File(directory, original).exists()
        val dest = uniqueFile(directory, original)
        val moved = moveFile(trashed, dest)
        if (moved) {
            CoreMidi.retargetCached(trashed, dest)
            if (dest.name != original && !originalInLibrary) {
                migrateReferences(original, dest.name)
            }
            reload()
        }
        moved
    }

    /**
     * 清空回收站（真删文件），返回删除个数。阻塞 IO。
     * 真删且曲库无同名、回收站也不再有同名残留时，别名/
     * 每轨音色/歌单引用一并清（记忆由 reload prune 清）；
     * 曲库有同名现曲时引用属于现曲，不动。
     */
    fun emptyTrash(): Int = synchronized(fileOpLock) {
        val files = trashDirectory.listFiles()
            ?.filter { it.isFile }
            .orEmpty()
        val deletedOriginals = mutableSetOf<String>()
        var removed = 0
        files.forEach { file ->
            if (file.delete()) {
                CoreMidi.invalidateCached(file)
                removed += 1
                deletedOriginals += trashOriginalName(file)
            }
        }
        if (removed > 0) {
            val remainingOriginals = trashDirectory.listFiles()
                ?.filter { it.isFile }
                ?.mapTo(mutableSetOf()) { trashOriginalName(it) }
                .orEmpty()
            for (original in deletedOriginals) {
                if (original in remainingOriginals) continue
                if (File(directory, original).exists()) continue
                removeAlias(original)
                ChannelTimbreStore.removeSong(appContext, original)
                ChannelTimbreStore.removeSong(
                    appContext,
                    File(directory, original).absolutePath,
                )
                CorePlaylistStore.getInstance(appContext)
                    .removeTrackIdAll(original)
            }
            reload()
        }
        removed
    }

    /**
     * 重命名曲目文件（清洗非法字符、限长、同名加序号，
     * 记忆/别名/歌单/音色引用随迁）。阻塞 IO，失败返回 null。
     * 只改显示名请用 [setDisplayAlias]。
     * 先 replaceTrack 再 reload：reload 发布新列表时播放队列/
     * 当前曲已是新 id，不出现一帧旧 id 指向已不存在文件、
     * 队列与曲库对不上；reload 后再以扫描结果为准回读。
     */
    fun renameFile(track: CoreTrack, newTitle: String): CoreTrack? =
        synchronized(fileOpLock) {
            val base = sanitizeTitle(newTitle)
            if (base.isEmpty()) return@synchronized null
            if (base == track.title) return@synchronized track
            val ext = track.file.extension.ifBlank { "mid" }.lowercase()
            val dest = uniqueFile(directory, "$base.$ext")
            if (!track.file.renameTo(dest)) return@synchronized null
            CoreMidi.retargetCached(track.file, dest)
            migrateReferences(track.id, dest.name)
            val renamed = CoreTrack(
                id = dest.name,
                title = dest.nameWithoutExtension,
                file = dest,
                duration = track.duration,
                channelCount = track.channelCount,
                noteCount = track.noteCount,
                fileSizeBytes = track.fileSizeBytes,
                addedAtMillis = track.addedAtMillis,
            )
            CorePlayer.replaceTrack(track.id, renamed)
            reload()
            trackById(dest.name) ?: renamed
        }

    private fun moveFile(from: File, dest: File): Boolean {
        if (from.renameTo(dest)) return true
        return runCatching {
            from.copyTo(dest, overwrite = false)
            from.delete()
            true
        }.getOrElse {
            dest.delete()
            false
        }
    }

    private fun trashOriginalName(trashed: File): String =
        trashed.name.replaceFirst(Regex("^\\d+_"), "")

    // -----------------------------------------------------------------
    // 显示名（别名 > 去哈希前缀原名 > 未命名曲目 N）
    // -----------------------------------------------------------------

    /** 单曲显示名（库内曲目带编号，库外退化为无编号）。 */
    fun displayTitle(track: CoreTrack): String =
        _displayTitles.value[track.id]
            ?: _aliases.value[track.id]?.takeIf { it.isNotBlank() }
            ?: stripHashPrefix(track.title)
            ?: "未命名曲目"

    /** 设置/清除显示名别名（null/空白 = 恢复默认名），同步落盘。 */
    fun setDisplayAlias(id: String, alias: String?) {
        val normalized = normalizeId(id)
        synchronized(aliasLock) {
            loadAliasesLocked()
            val value = alias?.trim().orEmpty().take(MAX_ALIAS_CHARS)
            _aliases.value = if (value.isEmpty()) {
                _aliases.value - normalized
            } else {
                _aliases.value + (normalized to value)
            }
            saveAliasesLocked()
        }
        refreshDisplayTitles()
        CorePlayer.refreshCurrentDisplayTitle()
    }

    private fun refreshDisplayTitles() {
        _displayTitles.value =
            Companion.displayTitles(_tracks.value, _aliases.value)
    }

    private fun loadAliases() {
        synchronized(aliasLock) { loadAliasesLocked() }
    }

    /** 调用方须持 aliasLock（或经 [loadAliases]）。 */
    private fun loadAliasesLocked() {
        val raw = aliasPrefs.getString(KEY_ALIASES, null)
        if (raw.isNullOrBlank()) {
            _aliases.value = emptyMap()
            return
        }
        _aliases.value = try {
            val obj = JSONObject(raw)
            val result = mutableMapOf<String, String>()
            for (key in obj.keys()) {
                val value = obj.optString(key, "")
                if (value.isNotBlank()) result[normalizeId(key)] = value
            }
            result
        } catch (_: Exception) {
            // 备份成功才覆盖损坏原文；备份失败保留原文，
            // 下次读再试，不无声冲掉。
            if (backupCorrupt(aliasPrefs, KEY_ALIASES, raw)) {
                aliasPrefs.edit().putString(KEY_ALIASES, "{}").commit()
            }
            emptyMap()
        }
    }

    /** 别名落盘键用旧版绝对路径，与旧封面墙互读。调用方持 aliasLock。 */
    /** 同步落盘；false = 写失败，调用方不得报成功。持 aliasLock。 */
    private fun saveAliasesLocked(): Boolean {
        val dir = directory
        val persisted = _aliases.value.entries.associate {
            File(dir, it.key).absolutePath to it.value
        }
        return aliasPrefs.edit()
            .putString(KEY_ALIASES, JSONObject(persisted).toString())
            .commit()
    }

    private fun migrateAlias(fromId: String, toId: String) {
        val from = normalizeId(fromId)
        val to = normalizeId(toId)
        if (from == to) return
        synchronized(aliasLock) {
            loadAliasesLocked()
            val alias = _aliases.value[from] ?: return
            _aliases.value = _aliases.value - from +
                if (to in _aliases.value) {
                    emptyMap()
                } else {
                    mapOf(to to alias)
                }
            saveAliasesLocked()
        }
    }

    /** 真删曲目清别名（回收站清空且曲库无同名时）。 */
    private fun removeAlias(id: String) {
        val normalized = normalizeId(id)
        synchronized(aliasLock) {
            loadAliasesLocked()
            if (normalized !in _aliases.value) return
            _aliases.value = _aliases.value - normalized
            saveAliasesLocked()
        }
    }

    // -----------------------------------------------------------------
    // 收藏 / 最近 / 断点
    // -----------------------------------------------------------------

    fun isFavorite(id: String): Boolean {
        loadMemory()
        return normalizeId(id) in _favorites.value
    }

    fun toggleFavorite(id: String) {
        val normalized = normalizeId(id)
        synchronized(memoryLock) {
            loadMemoryLocked()
            _favorites.value = if (normalized in _favorites.value) {
                _favorites.value - normalized
            } else {
                _favorites.value + normalized
            }
            saveMemoryLocked()
        }
    }

    fun setFavorite(id: String, favorite: Boolean) {
        val normalized = normalizeId(id)
        synchronized(memoryLock) {
            loadMemoryLocked()
            val next = if (favorite) {
                _favorites.value + normalized
            } else {
                _favorites.value - normalized
            }
            if (next == _favorites.value) return
            _favorites.value = next
            saveMemoryLocked()
        }
    }

    /** 记录播放时刻（只保留最近 50 首，防无限增长）。 */
    fun recordPlayed(id: String) {
        val normalized = normalizeId(id)
        synchronized(memoryLock) {
            loadMemoryLocked()
            val updated = _lastPlayed.value +
                (normalized to System.currentTimeMillis() / 1000.0)
            _lastPlayed.value = if (updated.size > 50) {
                updated.entries.sortedByDescending { it.value }
                    .take(50).associate { it.key to it.value }
            } else {
                updated
            }
            saveMemoryLocked()
        }
    }

    /** 进度太靠前（<3s）或接近结尾视为没听/听完，清掉断点。 */
    fun saveResume(id: String, position: Double, duration: Double) {
        val normalized = normalizeId(id)
        synchronized(memoryLock) {
            loadMemoryLocked()
            val next = if (!position.isFinite() || position < 3 ||
                (duration > 0 && position > duration - 3)
            ) {
                _resume.value - normalized
            } else {
                _resume.value + (normalized to position)
            }
            if (next == _resume.value) return
            _resume.value = next
            saveMemoryLocked()
        }
    }

    fun resumePosition(id: String, duration: Double): Double {
        loadMemory()
        val pos = _resume.value[normalizeId(id)] ?: return 0.0
        return if (pos >= 3 && (duration <= 0 || pos < duration - 3)) {
            pos
        } else {
            0.0
        }
    }

    /** 最近播放 id（新到旧）。 */
    fun recentIds(limit: Int = 5): List<String> =
        _lastPlayed.value.entries.sortedByDescending { it.value }
            .take(maxOf(0, limit)).map { it.key }

    fun favoriteTracks(): List<CoreTrack> =
        _tracks.value.filter { it.id in _favorites.value }

    fun recentTracks(limit: Int = 5): List<CoreTrack> =
        recentIds(limit).mapNotNull { trackById(it) }

    /** 清除一首的收藏/最近/断点。 */
    fun clearMemory(id: String) {
        val normalized = normalizeId(id)
        synchronized(memoryLock) {
            loadMemoryLocked()
            _favorites.value = _favorites.value - normalized
            _lastPlayed.value = _lastPlayed.value - normalized
            _resume.value = _resume.value - normalized
            saveMemoryLocked()
        }
    }

    /** 文件改名/恢复加序号后记忆随迁（目标已有记忆不覆盖）。 */
    fun migrateMemory(fromId: String, toId: String) {
        val from = normalizeId(fromId)
        val to = normalizeId(toId)
        if (from == to) return
        synchronized(memoryLock) {
            loadMemoryLocked()
            if (from in _favorites.value) {
                _favorites.value = _favorites.value - from + to
            }
            _lastPlayed.value[from]?.let { value ->
                _lastPlayed.value = _lastPlayed.value - from +
                    if (to in _lastPlayed.value) {
                        emptyMap()
                    } else {
                        mapOf(to to value)
                    }
            }
            _resume.value[from]?.let { value ->
                _resume.value = _resume.value - from +
                    if (to in _resume.value) {
                        emptyMap()
                    } else {
                        mapOf(to to value)
                    }
            }
            saveMemoryLocked()
        }
    }

    private fun pruneMemory(validIds: Set<String>) {
        synchronized(memoryLock) {
            val fav = _favorites.value.filter { it in validIds }.toSet()
            val played = _lastPlayed.value.filterKeys { it in validIds }
            val resume = _resume.value.filterKeys { it in validIds }
            if (fav == _favorites.value && played == _lastPlayed.value &&
                resume == _resume.value
            ) {
                return
            }
            _favorites.value = fav
            _lastPlayed.value = played
            _resume.value = resume
            saveMemoryLocked()
        }
    }

    private fun loadMemory() {
        synchronized(memoryLock) { loadMemoryLocked() }
    }

    /** 调用方须持 memoryLock（或经 [loadMemory]）。 */
    private fun loadMemoryLocked() {
        _favorites.value = memoryPrefs
            .getStringSet(KEY_FAVORITES, emptySet())
            ?.mapTo(mutableSetOf()) { normalizeId(it) }
            ?: emptySet()
        _lastPlayed.value = decodeMemoryMap(KEY_LAST_PLAYED)
        _resume.value = decodeMemoryMap(KEY_RESUME)
    }

    private fun decodeMemoryMap(key: String): Map<String, Double> {
        val raw = memoryPrefs.getString(key, null)
        if (raw.isNullOrBlank()) return emptyMap()
        return try {
            val obj = JSONObject(raw)
            val result = mutableMapOf<String, Double>()
            for (k in obj.keys()) {
                // NaN/Inf/负值不入内存，一条坏值不拖垮后续落盘；
                // 绝对路径键与文件名键归一化后冲突取较大值
                val value = obj.optDouble(k, 0.0)
                if (value.isFinite() && value >= 0) {
                    val id = normalizeId(k)
                    result[id] = maxOf(result[id] ?: 0.0, value)
                }
            }
            result
        } catch (_: Exception) {
            if (backupCorrupt(memoryPrefs, key, raw)) {
                memoryPrefs.edit().putString(key, "{}").commit()
            }
            emptyMap()
        }
    }

    /**
     * 落盘键用旧版绝对路径，与旧 PlaybackMemory 互读。持
     * memoryLock。同步 commit（旧 apply 异步窗口杀进程丢
     * 写，收藏/断点与同步墓碑分叉）；false = 写失败。
     */
    private fun saveMemoryLocked(): Boolean {
        val dir = directory
        fun persisted(map: Map<String, Double>): Map<String, Double> =
            map.entries.associate {
                File(dir, it.key).absolutePath to it.value
            }
        return memoryPrefs.edit()
            .putStringSet(
                KEY_FAVORITES,
                _favorites.value.mapTo(mutableSetOf()) {
                    File(dir, it).absolutePath
                },
            )
            .putString(
                KEY_LAST_PLAYED,
                JSONObject(persisted(_lastPlayed.value)).toString(),
            )
            .putString(
                KEY_RESUME,
                JSONObject(persisted(_resume.value)).toString(),
            )
            .commit()
    }

    /**
     * 损坏 JSON 先备份 .bak（不覆盖旧备份）再重置，不无声
     * 冲掉原文。同步 commit；true = 原文已安全备份（或已
     * 有相同备份），调用方才可覆盖原键。
     */
    private fun backupCorrupt(
        prefs: SharedPreferences,
        key: String,
        raw: String,
    ): Boolean {
        if (raw.isBlank()) return true
        val first = "$key.bak"
        val existing = prefs.getString(first, null)
        if (existing == raw) return true
        val target = if (existing == null) {
            first
        } else {
            var candidate = "$key.bak.${System.currentTimeMillis()}"
            var counter = 2
            while (prefs.contains(candidate) &&
                prefs.getString(candidate, null) != raw
            ) {
                candidate =
                    "$key.bak.${System.currentTimeMillis()}-$counter"
                counter += 1
            }
            if (prefs.getString(candidate, null) == raw) {
                return true
            }
            candidate
        }
        return prefs.edit().putString(target, raw).commit()
    }

    companion object {
        /** 全 App 共用的一份曲库状态（见类头单例说明）。 */
        private class SharedState {
            val tracks = MutableStateFlow<List<CoreTrack>>(emptyList())
            val isLoading = MutableStateFlow(true)
            val favorites = MutableStateFlow<Set<String>>(emptySet())
            val lastPlayed =
                MutableStateFlow<Map<String, Double>>(emptyMap())
            val resume = MutableStateFlow<Map<String, Double>>(emptyMap())
            val aliases = MutableStateFlow<Map<String, String>>(emptyMap())
            val displayTitles =
                MutableStateFlow<Map<String, String>>(emptyMap())
            val trash = MutableStateFlow<List<File>>(emptyList())
            val ioScope =
                CoroutineScope(SupervisorJob() + Dispatchers.IO)
            val reloadLock = Any()
            val fileOpLock = Any()
            val memoryLock = Any()
            val aliasLock = Any()
            val trackCache = ConcurrentHashMap<String, CachedTrack>()
            val initialized =
                java.util.concurrent.atomic.AtomicBoolean(false)
        }

        @Volatile
        private var sharedInstance: SharedState? = null

        private fun sharedState(): SharedState =
            sharedInstance ?: synchronized(this) {
                sharedInstance ?: SharedState().also { sharedInstance = it }
            }

        @Volatile
        private var instance: CoreLibrary? = null

        private fun registerInstance(library: CoreLibrary) {
            if (instance == null) {
                synchronized(this) {
                    if (instance == null) instance = library
                }
            }
        }

        /** 全 App 唯一 CoreLibrary（面板/服务/MainActivity 共用）。 */
        fun getInstance(context: Context): CoreLibrary =
            instance ?: synchronized(this) {
                instance ?: CoreLibrary(context.applicationContext)
            }

        /** 已创建的单例，未创建返回 null（不为读标题强行建库）。 */
        fun peekInstance(): CoreLibrary? = instance

        // 旧数据键名（PlaybackMemory / LibraryCoverWall 实际键，勿改）
        private const val PREFS_MEMORY = "playback_memory"
        private const val KEY_FAVORITES = "favSongs"
        private const val KEY_LAST_PLAYED = "lastPlayedSongs"
        private const val KEY_RESUME = "resumeSongs"
        private const val PREFS_ALIASES = "library_aliases"
        private const val KEY_ALIASES = "aliases"

        /** 文件名 UTF-8 字节上限（给序号后缀与临时名留余量）。 */
        private const val MAX_NAME_BYTES = 200
        private const val MAX_ALIAS_CHARS = 200

        private val UUID_REGEX = Regex(
            "^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-" +
                "[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$"
        )

        // 哈希前缀：UUID / 16~64 位十六进制 / 10 位以上纯数字时间戳，
        // 分隔符可有可无，如 "<sha256>_夜曲"、"1699999999999-夜曲"、
        // "<sha256>夜曲"（无分隔符旧版整串漏出哈希）。整名即哈希
        // 由 stripHashPrefix 先判 isHashLikeTitle 拦截，不会被
        // 无分隔符正则回溯剥出尾巴碎片当曲名。
        private val HASH_PREFIX_REGEX = Regex(
            "^(?:[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-" +
                "[0-9a-fA-F]{4}-[0-9a-fA-F]{12}" +
                "|[0-9a-fA-F]{16,64}|[0-9]{10,})[-_.\\s]*(.+)$"
        )

        /** id 归一化：绝对路径/相对路径都只取文件名段。 */
        fun normalizeId(id: String): String =
            id.trim().substringAfterLast('/').substringAfterLast('\\')

        /**
         * 文件名是否像机器哈希（与旧封面墙同口径）：长十六进制、
         * UUID、纯数字时间戳、长 base64 式令牌。含中文或空格的
         * 一律视为真名，不误伤正常曲名。
         */
        fun isHashLikeTitle(title: String): Boolean {
            val t = title.trim()
            if (t.isEmpty()) return true
            if (t.any { it.code > 127 }) return false
            if (t.contains(' ')) return false
            if (UUID_REGEX.matches(t)) return true
            val hex = t.all {
                it in '0'..'9' || it in 'a'..'f' || it in 'A'..'F'
            }
            // 纯字母 hex（全 a-f、无数字）也是哈希：旧版要求
            // 数字+字母双有，"abcdefabcdefabcdef" 整串漏出。
            // 16 位以上只由 a-f 组成的真曲名极罕见，按哈希处理。
            if (hex && t.length >= 16) return true
            if (t.all { it.isDigit() } && t.length >= 10) return true
            return t.length >= 24 &&
                t.all { it.isLetterOrDigit() || it == '-' || it == '_' } &&
                t.any { it.isDigit() } &&
                t.any { it.isUpperCase() } &&
                t.any { it.isLowerCase() }
        }

        /**
         * 去掉哈希前缀还原原名；整名即哈希（或为空）返回 null，
         * 交给调用方编号「未命名曲目 N」。多层前缀循环剥离。
         */
        fun stripHashPrefix(title: String): String? {
            var t = title.trim()
            repeat(4) {
                // 整名即哈希先拦：无分隔符正则对纯哈希会回溯
                // 剥出 1 位尾巴当曲名，必须先判后剥。
                if (isHashLikeTitle(t)) return null
                val match = HASH_PREFIX_REGEX.matchEntire(t)
                    ?: return t
                t = match.groupValues[1].trim().trim('-', '_', '.', ' ')
                if (t.isEmpty()) return null
            }
            return if (isHashLikeTitle(t)) null else t
        }

        /**
         * 全库显示名：别名优先，其次去哈希前缀原名，纯哈希名按
         * id 排序编号「未命名曲目 N」（编号基于全库，筛选不跳号）。
         * [aliases] 键可为文件名 id 或旧绝对路径，内部归一化。
         */
        fun displayTitles(
            tracks: List<CoreTrack>,
            aliases: Map<String, String>,
        ): Map<String, String> {
            val normalizedAliases = aliases.entries
                .filter { it.value.isNotBlank() }
                .associate { normalizeId(it.key) to it.value }
            val stripped = tracks.associate {
                it.id to stripHashPrefix(it.title)
            }
            // 编号池含已设别名的哈希名曲（与旧版一致）：给一首
            // 改名不让其余「未命名曲目 N」集体跳号。编号按归一化
            // 文件名排序，id 是绝对路径的旧 Song 模型也同序。
            val numbers = tracks
                .filter { stripped[it.id] == null }
                .map { normalizeId(it.id) }
                .distinct()
                .sorted()
                .withIndex()
                .associate { (index, id) -> id to index + 1 }
            return tracks.associate { track ->
                track.id to (
                    normalizedAliases[normalizeId(track.id)]
                        ?: stripped[track.id]
                        ?: "未命名曲目 ${numbers[normalizeId(track.id)] ?: 1}"
                    )
            }
        }

        /**
         * 导入文件名净化：去路径段、非法字符换空格、扩展名只认
         * mid/midi（其余补 .mid）、总长限 [MAX_NAME_BYTES] 字节
         * 且不切断代理对/多字节字符。
         */
        fun sanitizeFileName(rawName: String): String {
            val name = rawName.substringAfterLast('/')
                .substringAfterLast('\\').trim()
            val rawExt = name.substringAfterLast('.', "").lowercase()
            // kar/rmi 同为 SMF：落盘统一 .mid 且剥掉原扩展，
            // 不再生成「曲名.kar.mid」这种双扩展标题
            val ext = if (rawExt in listOf("mid", "midi")) rawExt else "mid"
            val baseRaw = if (
                rawExt in listOf("mid", "midi", "kar", "rmi")
            ) {
                name.dropLast(rawExt.length + 1)
            } else {
                name
            }
            val base = sanitizeTitle(baseRaw).ifEmpty { "未命名" }
            val budget = MAX_NAME_BYTES - ext.length - 1
            // 截断可能正好切出尾随点/空格（"名 .mid"），一并去掉
            val truncated = truncateUtf8(base, budget)
                .trimEnd('.', ' ')
            return truncated.ifEmpty { "未命名" } + "." + ext
        }

        /**
         * 标题净化：非法/控制字符换空格、折叠空白、去首尾点与
         * 空格、限长。双向控制符（U+202A–202E、U+2066–2069）、
         * 零宽字符与 BOM 一并换空格，防文件名视觉伪装
         * （如带 U+202E 的名字显示成倒置扩展名）。
         */
        fun sanitizeTitle(rawTitle: String): String {
            val cleaned = rawTitle
                .replace(
                    Regex(
                        "[\\\\/:*?\"<>|\\p{Cntrl}" +
                            "\\u200B-\\u200F\\u202A-\\u202E" +
                            "\\u2066-\\u2069\\uFEFF]"
                    ),
                    " ",
                )
                .replace(Regex("\\s+"), " ")
                .trim()
                .trim('.', ' ')
            return truncateUtf8(cleaned, MAX_NAME_BYTES - 16)
                .trim('.', ' ')
        }

        /** 按 UTF-8 字节数截断，不切断代理对与多字节字符。 */
        private fun truncateUtf8(text: String, maxBytes: Int): String {
            if (text.toByteArray(Charsets.UTF_8).size <= maxBytes) {
                return text
            }
            var bytes = 0
            var index = 0
            while (index < text.length) {
                val codePoint = text.codePointAt(index)
                val charCount = Character.charCount(codePoint)
                val charBytes = when {
                    codePoint < 0x80 -> 1
                    codePoint < 0x800 -> 2
                    codePoint < 0x10000 -> 3
                    else -> 4
                }
                if (bytes + charBytes > maxBytes) break
                bytes += charBytes
                index += charCount
            }
            return text.substring(0, index)
        }
    }
}

/**
 * zip 探包：外部打开/分享进来的压缩包先探内容再路由，
 * 不再一律当 MC 存档丢工坊。只读条目表 + 同步包 JSON
 * 头部识别，绝不解压落盘（解压/导入由各路由自己的
 * 安全路径负责）。条目数封顶，超限/读不了回 [Kind.UNKNOWN]
 * 并带原因，调用方明示而不是猜。
 *
 * 路由建议（接线点 MainActivity.importExternalUri 的
 * zip/mcworld/mcpack 分支，探包后按 kind 分发）：
 *  - MC_WORLD -> 工坊存档导入（现行路径）
 *  - MIDI -> 逐条解出走 CoreLibrary.importBytes 批量导入
 *  - SOUNDFONT -> 音色库 importFromUri 同口径落盘启用
 *  - SYNC_PACKAGE -> LibrarySyncStore.importJson 合并
 *  - MIXED -> 让用户选（或按 MIDI+音色+同步包依次导入
 *    并逐项汇报），绝不静默只导一类
 *  - UNKNOWN -> 明示无法识别，不进工坊假装存档
 */
object ZipImportProbe {
    enum class Kind {
        MC_WORLD, MIDI, SOUNDFONT, SYNC_PACKAGE, MIXED, UNKNOWN,
    }

    data class Result(
        val kind: Kind,
        /** zip 内 MIDI 条目名（原样，含子目录）。 */
        val midiEntries: List<String> = emptyList(),
        /** zip 内音色库条目名（sf2/sf3/dls）。 */
        val soundFontEntries: List<String> = emptyList(),
        /** 识别为曲库同步包的 JSON 条目名。 */
        val syncPackageEntries: List<String> = emptyList(),
        /** 是否含 MC 世界标志（level.dat + db/CURRENT）。 */
        val isMcWorld: Boolean = false,
        /** UNKNOWN/截断时的原因说明，UI 明示。 */
        val note: String? = null,
    )

    private const val MAX_ENTRIES = 10_000

    /** 同步包 schema 标记（与 LibrarySyncProtocol.SCHEMA 一致）。 */
    private const val SYNC_SCHEMA = "mc-music-workshop/library-sync"

    /** 同步包 JSON 识别只读头部（schema 在包头附近）。 */
    private const val SYNC_HEAD_BYTES = 64 * 1024

    fun probe(file: File): Result {
        if (!file.isFile) {
            return Result(Kind.UNKNOWN, note = "文件不存在")
        }
        return try {
            java.util.zip.ZipFile(file).use { zip ->
                val midi = mutableListOf<String>()
                val fonts = mutableListOf<String>()
                val sync = mutableListOf<String>()
                var hasLevelDat = false
                var hasDbCurrent = false
                var count = 0
                var truncated = false
                val enumeration = zip.entries()
                while (enumeration.hasMoreElements()) {
                    val entry = enumeration.nextElement()
                    if (entry.isDirectory) continue
                    count++
                    if (count > MAX_ENTRIES) {
                        truncated = true
                        break
                    }
                    val name = entry.name.replace('\\', '/')
                    val base = name.substringAfterLast('/')
                    val ext = base.substringAfterLast('.', "")
                        .lowercase(Locale.US)
                    when {
                        base == "level.dat" -> hasLevelDat = true
                        name == "db/CURRENT" ||
                            name.endsWith("/db/CURRENT") ->
                            hasDbCurrent = true
                        ext == "mid" || ext == "midi" ||
                            ext == "kar" || ext == "rmi" ->
                            midi += entry.name
                        ext == "sf2" || ext == "sf3" ||
                            ext == "dls" -> fonts += entry.name
                        ext == "json" -> {
                            if (isSyncPackageEntry(zip, entry)) {
                                sync += entry.name
                            }
                        }
                    }
                }
                val isWorld = hasLevelDat && hasDbCurrent
                val kinds = listOf(
                    isWorld, midi.isNotEmpty(),
                    fonts.isNotEmpty(), sync.isNotEmpty(),
                ).count { it }
                val kind = when {
                    kinds > 1 -> Kind.MIXED
                    isWorld -> Kind.MC_WORLD
                    midi.isNotEmpty() -> Kind.MIDI
                    fonts.isNotEmpty() -> Kind.SOUNDFONT
                    sync.isNotEmpty() -> Kind.SYNC_PACKAGE
                    else -> Kind.UNKNOWN
                }
                Result(
                    kind = kind,
                    midiEntries = midi,
                    soundFontEntries = fonts,
                    syncPackageEntries = sync,
                    isMcWorld = isWorld,
                    note = when {
                        truncated ->
                            "压缩包条目超过 $MAX_ENTRIES 个，" +
                                "只探了前一部分"
                        kind == Kind.UNKNOWN ->
                            "压缩包里没有可识别的 MIDI/音色/" +
                                "同步包/MC 存档"
                        else -> null
                    },
                )
            }
        } catch (e: Exception) {
            Result(
                Kind.UNKNOWN,
                note = "压缩包读不了：${e.message ?: "格式异常"}",
            )
        }
    }

    /** JSON 条目头部含同步包 schema 标记才认，防误认普通 json。 */
    private fun isSyncPackageEntry(
        zip: java.util.zip.ZipFile,
        entry: java.util.zip.ZipEntry,
    ): Boolean = try {
        zip.getInputStream(entry).use { input ->
            val buffer = ByteArray(SYNC_HEAD_BYTES)
            var got = 0
            while (got < buffer.size) {
                val n = input.read(buffer, got, buffer.size - got)
                if (n < 0) break
                got += n
            }
            String(buffer, 0, got, Charsets.UTF_8)
                .contains(SYNC_SCHEMA)
        }
    } catch (_: Exception) {
        false
    }
}
