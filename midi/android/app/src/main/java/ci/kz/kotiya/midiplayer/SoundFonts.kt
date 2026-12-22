package ci.kz.kotiya.midiplayer

import android.content.Context
import android.net.Uri
import android.provider.OpenableColumns
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import java.io.File
import java.io.IOException
import java.io.RandomAccessFile
import java.net.ConnectException
import java.net.HttpURLConnection
import java.net.SocketTimeoutException
import java.net.URL
import java.net.UnknownHostException
import java.security.MessageDigest
import java.util.Locale

/** 每轨音色里「音符盒」的特殊 id（其余为音色库 id，缺省=跟随全局）。 */
const val NOTEBLOCK_TIMBRE_ID = "noteblock"

/**
 * 一个音色库条目：随包库 / 按需下载库 / 用户导入的 .sf2。
 * 随包库（TimGM6mb）[file] 为 null、[assetName] 为 assets 文件名
 * （提取到 filesDir 同名后 mmap）；下载库（GeneralUser GS /
 * FluidR3 Mono）[assetName] 为 null，[file] 为已下载文件
 * （filesDir/soundfonts-downloaded 下），未下载时为 null；
 * 导入库 [file] 为 filesDir/soundfonts 下文件。
 */
data class SoundFontEntry(
    val id: String,
    val name: String,
    val file: File?,
    val sizeBytes: Long,
    val isBuiltin: Boolean,
    val assetName: String? = null,
    /** 按需下载库的下载地址（写死 GitHub Release），非下载库为 null。 */
    val downloadUrl: String? = null,
    /** 下载文件期望 SHA-256（小写十六进制），校验不过不落库。 */
    val downloadSha256: String? = null,
    /** 下载文件期望字节数，未下载时 [sizeBytes] 即此值。 */
    val expectedBytes: Long = 0L,
) {
    val sizeLabel: String get() = formatBytes(sizeBytes)

    /** 短名（去掉「（内置）/（下载）」后缀），胶囊/每轨标签用。 */
    val shortName: String
        get() = name.removeSuffix("（内置）").removeSuffix("（下载）")

    val isDownloadable: Boolean get() = downloadUrl != null

    /** 下载库是否已完整下载（文件存在且大小与期望一致）。 */
    val isDownloaded: Boolean
        get() = isDownloadable && file != null && file.isFile &&
            (expectedBytes <= 0 || file.length() == expectedBytes)

    /** 现在能否直接加载：随包 asset，或本地文件已就绪。 */
    val isAvailable: Boolean
        get() = assetName != null || (file != null && file.isFile)
}

fun formatBytes(bytes: Long): String = when {
    bytes >= 1_000_000_000L -> String.format(Locale.US, "%.2f GB", bytes / 1e9)
    bytes >= 1_000_000L -> String.format(Locale.US, "%.1f MB", bytes / 1e6)
    bytes >= 1_000L -> String.format(Locale.US, "%.0f KB", bytes / 1e3)
    else -> "$bytes B"
}

data class SoundFontImportState(
    val importingName: String? = null,
    // 0..1；文件大小未知时为 -1（不确定进度）
    val progress: Float = -1f,
)

class SoundFontException(message: String) : Exception(message)

/**
 * 一套下载库的下载状态（按库 id 索引）。
 * [progress] 0..1，未知/未开始为 -1；[error] 为给用户看的失败
 * 文案（.part 已保留时文案会说明可断点重试）。
 */
data class SoundFontDownloadState(
    val progress: Float = -1f,
    val downloading: Boolean = false,
    val error: String? = null,
)

/**
 * 音色库文件校验：只读 RIFF 块头做 seek 跳转，不读采样数据，
 * 1GB+ 文件校验也是毫秒级。
 * 返回 null 表示可用 sf2；否则返回给用户看的不支持/损坏原因。
 */
object SoundFontValidator {
    fun validate(file: File): String? {
        if (!file.exists() || file.length() < 44) return "文件太小或不存在，不是有效的音色库"
        RandomAccessFile(file, "r").use { raf ->
            val head = ByteArray(12)
            raf.readFully(head)
            val riff = String(head, 0, 4, Charsets.US_ASCII)
            val form = String(head, 8, 4, Charsets.US_ASCII)
            if (riff != "RIFF") return "这不是音色库文件（缺少 RIFF 头）"
            if (form == "DLS ") return "不支持 DLS 音色库，请导入 .sf2 文件"
            if (form != "sfbk") return "这不是 SoundFont 音色库（格式 $form）"
            var hasPdta = false
            var hasSmpl = false
            var smplIsOgg = false
            val total = raf.length()
            var pos = 12L
            val chunkHead = ByteArray(8)
            while (pos + 8 <= total) {
                raf.seek(pos)
                raf.readFully(chunkHead)
                val id = String(chunkHead, 0, 4, Charsets.US_ASCII)
                val size = u32le(chunkHead, 4)
                if (size < 0 || pos + 8 + size > total + 1) {
                    return "音色库文件不完整或已损坏"
                }
                if (id == "LIST" && size >= 4) {
                    val typeBytes = ByteArray(4)
                    raf.readFully(typeBytes)
                    val type = String(typeBytes, Charsets.US_ASCII)
                    if (type == "pdta") hasPdta = true
                    if (type == "sdta") {
                        // 扫描 sdta 子块头找 smpl，只 seek 不读采样
                        var sub = pos + 12
                        val subEnd = pos + 8 + size
                        while (sub + 8 <= subEnd && sub + 8 <= total) {
                            raf.seek(sub)
                            raf.readFully(chunkHead)
                            val subId = String(chunkHead, 0, 4, Charsets.US_ASCII)
                            val subSize = u32le(chunkHead, 4)
                            if (subId == "smpl" && subSize >= 4) {
                                hasSmpl = true
                                val magic = ByteArray(4)
                                raf.readFully(magic)
                                smplIsOgg = String(magic, Charsets.US_ASCII) == "OggS"
                            }
                            if (subSize < 0) break
                            sub += 8 + subSize + (subSize and 1)
                        }
                    }
                }
                pos += 8 + size + (size and 1)
            }
            if (smplIsOgg) {
                return "这是 SF3 音色库（Ogg 压缩采样），暂不支持，请导入未压缩的 .sf2"
            }
            if (!hasPdta || !hasSmpl) return "音色库缺少乐器或采样数据，已损坏或不完整"
            return null
        }
    }

    private fun u32le(bytes: ByteArray, offset: Int): Long =
        (bytes[offset].toLong() and 0xFF) or
            ((bytes[offset + 1].toLong() and 0xFF) shl 8) or
            ((bytes[offset + 2].toLong() and 0xFF) shl 16) or
            ((bytes[offset + 3].toLong() and 0xFF) shl 24)
}

/**
 * 音色库管理：随包 TimGM6mb + 大库按需下载（filesDir/
 * soundfonts-downloaded，独立目录不与导入库混列）+ 导入复制到
 * filesDir/soundfonts。列表/删除/下载进度走 StateFlow；大文件
 * 复制/下载走 IO 线程分块，绝不整份读进内存。选择的实际
 * 加载/切换由 PlayerEngine 负责（加载成功才切换）。
 */
class SoundFontStore(private val appContext: Context) {
    private val _entries = MutableStateFlow<List<SoundFontEntry>>(emptyList())
    val entries: StateFlow<List<SoundFontEntry>> = _entries.asStateFlow()

    private val _importState = MutableStateFlow(SoundFontImportState())
    val importState: StateFlow<SoundFontImportState> = _importState.asStateFlow()

    private val _downloadStates =
        MutableStateFlow<Map<String, SoundFontDownloadState>>(emptyMap())
    val downloadStates: StateFlow<Map<String, SoundFontDownloadState>> =
        _downloadStates.asStateFlow()

    private val ioScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    // 导入并发锁：并发导入同名文件会抢同一 dest/.importing
    // 临时名互相覆盖；删除也走同一把锁，防删掉刚导入的同名库
    private val importLock = Any()

    private val directory: File
        get() {
            val dir = File(appContext.filesDir, "soundfonts")
            if (!dir.exists()) dir.mkdirs()
            return dir
        }

    /** 下载库目录：与导入库分开，reload 扫描导入目录不会重复列入。 */
    private val downloadedDirectory: File
        get() {
            val dir = File(appContext.filesDir, "soundfonts-downloaded")
            if (!dir.exists()) dir.mkdirs()
            return dir
        }

    init {
        migrateLegacyExtracted()
        ioScope.launch { reload() }
    }

    /**
     * 旧版随包提取的 GU/Fluid 在 filesDir 根目录：大小与期望一致
     * 就搬进下载目录，老用户升级不用重新下载。只 rename 不读内容。
     */
    private fun migrateLegacyExtracted() {
        for ((assetName, expected) in listOf(
            BUILTIN_ASSET to BUILTIN_BYTES,
            FLUIDR3MONO_ASSET to FLUIDR3MONO_BYTES,
        )) {
            try {
                val legacy = File(appContext.filesDir, assetName)
                val dest = File(downloadedDirectory, assetName)
                if (!dest.exists() && legacy.isFile &&
                    legacy.length() == expected
                ) {
                    if (!legacy.renameTo(dest)) {
                        legacy.copyTo(dest, overwrite = false)
                        legacy.delete()
                    }
                }
            } catch (_: Exception) {
                // 迁移失败就当未下载，用户可在音色窗重新下载
            }
        }
    }

    /** 下载库的目标文件（已下载时条目 file 指向它）。 */
    private fun downloadedFile(fileName: String): File =
        File(downloadedDirectory, fileName)

    fun reload() {
        val custom = directory.listFiles()
            ?.filter { it.isFile && it.extension.lowercase() == "sf2" }
            ?.sortedByDescending { it.lastModified() }
            ?.map { file ->
                SoundFontEntry(
                    id = "custom:${file.name}",
                    name = file.nameWithoutExtension,
                    file = file,
                    sizeBytes = file.length(),
                    isBuiltin = false,
                )
            }
            ?: emptyList()
        _entries.value = builtinEntries() + custom
    }

    /**
     * 三套官方库（顺序与一键预设胶囊一致）：TimGM6mb 随包，
     * GeneralUser GS / FluidR3 Mono 按需下载。
     */
    fun builtinEntries(): List<SoundFontEntry> = listOf(
        builtinEntry(BUILTIN_ID),
        builtinEntry(FLUIDR3MONO_ID),
        builtinEntry(TIMGM6MB_ID),
    )

    /**
     * 按 id 取官方库条目。无参/未知 id 一律回退随包 TimGM6mb
     * （基础包唯一保证存在的库），不再默认 GeneralUser GS。
     */
    fun builtinEntry(id: String = TIMGM6MB_ID): SoundFontEntry = when (id) {
        BUILTIN_ID -> downloadableEntry(
            id = BUILTIN_ID,
            name = "GeneralUser GS（下载）",
            fileName = BUILTIN_ASSET,
            expectedBytes = BUILTIN_BYTES,
            downloadUrl = BUILTIN_DOWNLOAD_URL,
            sha256 = BUILTIN_SHA256,
        )
        FLUIDR3MONO_ID -> downloadableEntry(
            id = FLUIDR3MONO_ID,
            name = "FluidR3 Mono（下载）",
            fileName = FLUIDR3MONO_ASSET,
            expectedBytes = FLUIDR3MONO_BYTES,
            downloadUrl = FLUIDR3MONO_DOWNLOAD_URL,
            sha256 = FLUIDR3MONO_SHA256,
        )
        else -> SoundFontEntry(
            id = TIMGM6MB_ID,
            name = "TimGM6mb（内置）",
            file = null,
            sizeBytes = builtinBytes(TIMGM6MB_ASSET),
            isBuiltin = true,
            assetName = TIMGM6MB_ASSET,
        )
    }

    /** 全局回退库：随包 TimGM6mb，任何情况下都可用。 */
    fun fallbackEntry(): SoundFontEntry = builtinEntry(TIMGM6MB_ID)

    private fun downloadableEntry(
        id: String,
        name: String,
        fileName: String,
        expectedBytes: Long,
        downloadUrl: String,
        sha256: String,
    ): SoundFontEntry {
        val file = downloadedFile(fileName)
        val downloaded = file.isFile && file.length() == expectedBytes
        return SoundFontEntry(
            id = id,
            name = name,
            file = if (downloaded) file else null,
            sizeBytes = expectedBytes,
            isBuiltin = true,
            assetName = null,
            downloadUrl = downloadUrl,
            downloadSha256 = sha256,
            expectedBytes = expectedBytes,
        )
    }

    /** 随包库大小：已提取文件优先，其次 assets 未压缩长度，未知为 0。 */
    private fun builtinBytes(assetName: String): Long {
        val extracted = File(appContext.filesDir, assetName)
        if (extracted.isFile && extracted.length() > 0) {
            return extracted.length()
        }
        return try {
            appContext.assets.openFd(assetName).use { it.length }
        } catch (_: Exception) {
            0L
        }
    }

    fun entryById(id: String?): SoundFontEntry =
        _entries.value.firstOrNull { it.id == id }
            ?: if (id != null && isBuiltinId(id)) {
                builtinEntry(id)
            } else {
                fallbackEntry()
            }

    /** 按持久化 id 恢复条目（列表扫描是异步的，不能等它）。 */
    fun entryForSavedId(id: String?): SoundFontEntry {
        // 旧持久化 id "builtin" = GeneralUser GS，兼容不变（可能
        // 尚未下载，调用方决定回退）；无保存值默认随包 TimGM6mb
        if (id == null) return fallbackEntry()
        if (isBuiltinId(id) || !id.startsWith("custom:")) {
            return builtinEntry(id)
        }
        val file = File(directory, id.removePrefix("custom:"))
        if (!file.exists()) return fallbackEntry()
        return SoundFontEntry(
            id = id,
            name = file.nameWithoutExtension,
            file = file,
            sizeBytes = file.length(),
            isBuiltin = false,
        )
    }

    /**
     * 导入一个音色库文件（阻塞调用，须在 IO 线程）。
     * 分块复制 + 进度回调；校验失败删除半成品并抛错说明原因。
     */
    fun importFromUri(uri: Uri): SoundFontEntry {
        val rawName = queryDisplayName(uri) ?: uri.lastPathSegment ?: "音色库.sf2"
        return importFromStream(rawName, querySize(uri)) {
            appContext.contentResolver.openInputStream(uri)
        }
    }

    /** 导入自研 Windows 文件选择器选中的本地 .sf2（分块复制+进度+校验同上）。 */
    fun importFromFile(file: File): SoundFontEntry {
        if (!file.isFile) throw SoundFontException("文件不存在：${file.name}")
        return importFromStream(file.name, file.length()) { file.inputStream() }
    }

    private fun importFromStream(
        rawName: String,
        totalSize: Long,
        openStream: () -> java.io.InputStream?,
    ): SoundFontEntry = synchronized(importLock) {
        importFromStreamLocked(rawName, totalSize, openStream)
    }

    private fun importFromStreamLocked(
        rawName: String,
        totalSize: Long,
        openStream: () -> java.io.InputStream?,
    ): SoundFontEntry {
        var name = rawName.substringAfterLast('/').ifBlank { "音色库.sf2" }
        if (!name.lowercase().endsWith(".sf2")) name += ".sf2"
        val dir = directory
        if (totalSize > 0 && dir.usableSpace in 1 until totalSize + 16L * 1024 * 1024) {
            throw SoundFontException(
                "存储空间不足：文件 ${formatBytes(totalSize)}，" +
                    "可用 ${formatBytes(dir.usableSpace)}"
            )
        }
        var dest = File(dir, name)
        var counter = 2
        while (dest.exists()) {
            dest = File(dir, "${name.removeSuffix(".sf2")} $counter.sf2")
            counter += 1
        }
        val tmp = File(dir, dest.name + ".importing")
        _importState.value = SoundFontImportState(
            importingName = dest.nameWithoutExtension,
            progress = if (totalSize > 0) 0f else -1f,
        )
        try {
            val input = openStream()
                ?: throw SoundFontException("读不到这个文件，重新选一次试试")
            input.use { stream ->
                tmp.outputStream().use { output ->
                    val buffer = ByteArray(256 * 1024)
                    var copied = 0L
                    var lastReported = 0f
                    while (true) {
                        val read = stream.read(buffer)
                        if (read < 0) break
                        output.write(buffer, 0, read)
                        copied += read
                        if (totalSize > 0) {
                            val fraction = (copied.toFloat() / totalSize)
                                .coerceIn(0f, 1f)
                            // 进度变化超过 1% 才更新状态，避免高频重组
                            if (fraction - lastReported >= 0.01f || fraction >= 1f) {
                                lastReported = fraction
                                _importState.update { it.copy(progress = fraction) }
                            }
                        }
                    }
                }
            }
            val problem = SoundFontValidator.validate(tmp)
            if (problem != null) throw SoundFontException(problem)
            if (!tmp.renameTo(dest)) {
                tmp.copyTo(dest, overwrite = true)
                tmp.delete()
            }
        } catch (e: SoundFontException) {
            tmp.delete()
            throw e
        } catch (e: IOException) {
            tmp.delete()
            val message = e.message ?: ""
            throw SoundFontException(
                if (message.contains("No space", ignoreCase = true)) {
                    "存储空间不足，导入已取消"
                } else {
                    "导入失败：${message.ifBlank { "读取文件出错" }}"
                }
            )
        } finally {
            _importState.value = SoundFontImportState()
        }
        reload()
        return _entries.value.firstOrNull { it.file == dest }
            ?: throw SoundFontException("导入失败，请重试")
    }

    /**
     * 删除音色库文件：导入库删导入文件，已下载的大库删下载文件；
     * 随包 TimGM6mb 不可删。路由回退由 PlayerEngine 先做完，
     * 这里只删文件 + 刷新列表。
     */
    fun delete(entry: SoundFontEntry) {
        if (entry.isDownloadable) {
            deleteDownloaded(entry)
            return
        }
        if (entry.isBuiltin) return
        val file = entry.file ?: return
        ioScope.launch {
            synchronized(importLock) {
                file.delete()
                reload()
            }
        }
    }

    /**
     * 删除已下载的大库（含 .part 残片）；下载中拒绝删除并返回
     * false（防写一半被抽走），调用方须据此提示且不改路由，
     * 不许静默当已删。检查+删文件与 download() 启动共用同一
     * 把锁，防删到一半下载刚启动又写 .part。
     */
    fun deleteDownloaded(entry: SoundFontEntry): Boolean {
        if (!entry.isDownloadable) return false
        synchronized(_downloadStates) {
            if (_downloadStates.value[entry.id]?.downloading == true) {
                return false
            }
            val fileName = downloadFileName(entry) ?: return false
            File(downloadedDirectory, fileName).delete()
            File(downloadedDirectory, "$fileName.part").delete()
            _downloadStates.update { it - entry.id }
        }
        reload()
        return true
    }

    private fun downloadFileName(entry: SoundFontEntry): String? =
        when (entry.id) {
            BUILTIN_ID -> BUILTIN_ASSET
            FLUIDR3MONO_ID -> FLUIDR3MONO_ASSET
            else -> entry.downloadUrl?.substringAfterLast('/')
                ?.takeIf { it.isNotBlank() }
        }

    /**
     * 下载一套大库（异步，IO 线程）：.part 断点续传 + SHA-256
     * 校验，校验过才 rename 落库并 reload。重复调用同一库
     * （下载中/已下载）直接忽略。失败保留 .part 可重试，
     * 错误文案进 [downloadStates]。
     */
    fun download(entry: SoundFontEntry) {
        if (!entry.isDownloadable) return
        val fresh = builtinEntry(entry.id)
        if (!fresh.isDownloadable) return
        if (fresh.isDownloaded) {
            reload()
            return
        }
        synchronized(_downloadStates) {
            if (_downloadStates.value[entry.id]?.downloading == true) return
            _downloadStates.update {
                it + (entry.id to SoundFontDownloadState(
                    progress = partProgress(fresh),
                    downloading = true,
                ))
            }
        }
        ioScope.launch { downloadBlocking(fresh) }
    }

    private fun partProgress(entry: SoundFontEntry): Float {
        val fileName = downloadFileName(entry) ?: return -1f
        val part = File(downloadedDirectory, "$fileName.part")
        if (!part.isFile || entry.expectedBytes <= 0) return -1f
        return (part.length().toFloat() / entry.expectedBytes)
            .coerceIn(0f, 1f)
    }

    private fun setDownloadState(id: String, state: SoundFontDownloadState) {
        _downloadStates.update { it + (id to state) }
    }

    private fun downloadBlocking(entry: SoundFontEntry) {
        val url = entry.downloadUrl ?: return
        val fileName = downloadFileName(entry) ?: return
        val dest = File(downloadedDirectory, fileName)
        val part = File(downloadedDirectory, "$fileName.part")
        val expected = entry.expectedBytes
        try {
            if (part.isFile && expected > 0 && part.length() > expected) {
                part.delete() // 比期望还大必是坏数据，从头下
            }
            if (expected > 0) {
                val remaining = expected - if (part.isFile) part.length() else 0L
                val usable = downloadedDirectory.usableSpace
                if (remaining > 0 && usable in 1 until remaining + 16L * 1024 * 1024) {
                    throw SoundFontException(
                        "存储空间不足：还需下载 ${formatBytes(remaining)}，" +
                            "可用 ${formatBytes(usable)}"
                    )
                }
            }
            // 最多两轮：第二轮只用于服务端不支持 Range/416 时清残片重下
            var attempt = 0
            while (true) {
                attempt += 1
                val resumeFrom = if (part.isFile) part.length() else 0L
                if (expected > 0 && resumeFrom == expected) break
                val restart = fetchToPart(entry, url, part, resumeFrom)
                if (!restart) break
                if (attempt >= 2) {
                    throw SoundFontException("下载失败：服务器响应异常，请稍后重试")
                }
                part.delete()
            }
            if (expected > 0 && part.length() != expected) {
                // 提前断流：保留 .part，文案说明可续传
                throw SoundFontException(
                    "下载中断（已下 ${formatBytes(part.length())} / " +
                        "${formatBytes(expected)}），进度已保留，联网后点重试续传"
                )
            }
            val sha = entry.downloadSha256
            if (sha != null && sha256Of(part) != sha.lowercase()) {
                // 校验不过说明数据已坏，续传只会一直坏，清掉重下
                part.delete()
                throw SoundFontException("下载文件校验失败，已清除坏数据，请重新下载")
            }
            val problem = SoundFontValidator.validate(part)
            if (problem != null) {
                part.delete()
                throw SoundFontException("下载的音色库不可用：$problem")
            }
            if (dest.exists()) dest.delete()
            if (!part.renameTo(dest)) {
                part.copyTo(dest, overwrite = true)
                part.delete()
            }
            setDownloadState(
                entry.id,
                SoundFontDownloadState(progress = 1f, downloading = false),
            )
            reload()
        } catch (e: SoundFontException) {
            setDownloadState(
                entry.id,
                SoundFontDownloadState(
                    progress = partProgress(entry),
                    downloading = false,
                    error = e.message,
                ),
            )
        } catch (e: Exception) {
            setDownloadState(
                entry.id,
                SoundFontDownloadState(
                    progress = partProgress(entry),
                    downloading = false,
                    error = downloadErrorMessage(e, part),
                ),
            )
        }
    }

    /**
     * 一轮 HTTP 拉取写入 .part。返回 true 表示需要清残片从头重下
     * （服务端忽略 Range 返回整包时本函数直接截断重写，不走这里；
     * 只有 416 且残片不完整时返回 true）。
     */
    private fun fetchToPart(
        entry: SoundFontEntry,
        url: String,
        part: File,
        resumeFrom: Long,
    ): Boolean {
        val connection = (URL(url).openConnection() as HttpURLConnection).apply {
            connectTimeout = 15_000
            readTimeout = 30_000
            instanceFollowRedirects = true
            setRequestProperty("User-Agent", "MC-Music-Workshop-Android")
            if (resumeFrom > 0) {
                setRequestProperty("Range", "bytes=$resumeFrom-")
            }
        }
        try {
            val code = connection.responseCode
            if (code == 416) {
                // 残片已达/超过完整大小：完整则上层直接校验，否则重下
                return !(entry.expectedBytes > 0 &&
                    resumeFrom == entry.expectedBytes)
            }
            if (code !in 200..299) {
                throw SoundFontException(
                    "下载失败：服务器返回 $code，进度已保留，稍后点重试"
                )
            }
            // 206 = 续传成功追加；200 = 服务端忽略 Range，截断重写
            val append = code == 206 && resumeFrom > 0
            if (append) {
                val range = connection.getHeaderField("Content-Range")
                val start = range?.substringAfter("bytes ")
                    ?.substringBefore('-')?.toLongOrNull()
                if (start != null && start != resumeFrom) return true
            }
            val base = if (append) resumeFrom else 0L
            connection.inputStream.use { input ->
                java.io.FileOutputStream(part, append).use { output ->
                    val buffer = ByteArray(256 * 1024)
                    var downloaded = base
                    var lastProgress = -1f
                    var lastReportMs = 0L
                    while (true) {
                        val read = input.read(buffer)
                        if (read < 0) break
                        output.write(buffer, 0, read)
                        downloaded += read
                        if (entry.expectedBytes > 0) {
                            val fraction = (downloaded.toFloat() /
                                entry.expectedBytes).coerceIn(0f, 1f)
                            val now = System.currentTimeMillis()
                            // 进度变化 ≥0.5% 或间隔 ≥250ms 才更新，防高频重组
                            if (fraction - lastProgress >= 0.005f ||
                                now - lastReportMs >= 250
                            ) {
                                lastProgress = fraction
                                lastReportMs = now
                                setDownloadState(
                                    entry.id,
                                    SoundFontDownloadState(
                                        progress = fraction,
                                        downloading = true,
                                    ),
                                )
                            }
                        }
                    }
                }
            }
            return false
        } finally {
            connection.disconnect()
        }
    }

    private fun downloadErrorMessage(e: Exception, part: File): String {
        val kept = if (part.isFile && part.length() > 0) {
            "进度已保留，联网后点重试续传"
        } else {
            "联网后点重试"
        }
        return when (e) {
            is UnknownHostException, is ConnectException ->
                "下载失败：连不上下载服务器（检查网络），$kept"
            is SocketTimeoutException ->
                "下载失败：网络超时，$kept"
            is IOException -> {
                val message = e.message ?: ""
                if (message.contains("No space", ignoreCase = true)) {
                    "存储空间不足，下载已暂停，清理空间后点重试"
                } else {
                    "下载失败：${message.ifBlank { "网络中断" }}，$kept"
                }
            }
            else -> "下载失败：${e.message ?: "未知错误"}，$kept"
        }
    }

    private fun sha256Of(file: File): String {
        val digest = MessageDigest.getInstance("SHA-256")
        file.inputStream().use { input ->
            val buffer = ByteArray(256 * 1024)
            while (true) {
                val read = input.read(buffer)
                if (read < 0) break
                digest.update(buffer, 0, read)
            }
        }
        return digest.digest().joinToString("") { "%02x".format(it) }
    }

    private fun queryDisplayName(uri: Uri): String? = queryColumn(uri, OpenableColumns.DISPLAY_NAME)

    private fun querySize(uri: Uri): Long =
        queryColumn(uri, OpenableColumns.SIZE)?.toLongOrNull() ?: -1L

    private fun queryColumn(uri: Uri, column: String): String? {
        return try {
            appContext.contentResolver.query(uri, arrayOf(column), null, null, null)
                ?.use { cursor ->
                    if (cursor.moveToFirst()) {
                        val index = cursor.getColumnIndex(column)
                        if (index >= 0 && !cursor.isNull(index)) {
                            cursor.getString(index)
                        } else {
                            null
                        }
                    } else {
                        null
                    }
                }
        } catch (_: Exception) {
            null
        }
    }

    companion object {
        const val BUILTIN_ID = "builtin"
        const val FLUIDR3MONO_ID = "builtin-fluidr3mono"
        const val TIMGM6MB_ID = "builtin-timgm6mb"
        const val BUILTIN_ASSET = "GeneralUser-GS.sf2"
        const val FLUIDR3MONO_ASSET = "FluidR3Mono_GM.sf2"
        const val TIMGM6MB_ASSET = "TimGM6mb.sf2"
        const val BUILTIN_BYTES = 32_319_396L
        const val FLUIDR3MONO_BYTES = 79_518_842L

        // 大库下载源写死：GitHub Release soundfonts-v1，SHA-256 校验
        private const val SOUNDFONTS_RELEASE =
            "https://github.com/kotiyaNH/mc-music-workshop/releases/" +
                "download/soundfonts-v1"
        const val BUILTIN_DOWNLOAD_URL = "$SOUNDFONTS_RELEASE/GeneralUser-GS.sf2"
        const val FLUIDR3MONO_DOWNLOAD_URL =
            "$SOUNDFONTS_RELEASE/FluidR3Mono_GM.sf2"
        const val BUILTIN_SHA256 =
            "9575028c7a1f589f5770fccc8cff2734566af40cd26ed836944e9a5152688cfe"
        const val FLUIDR3MONO_SHA256 =
            "0fc912917105c6ade23a33688e7025e64bea0b3303083c181672a1f7ece2fddb"

        fun isBuiltinId(id: String): Boolean =
            id == BUILTIN_ID || id == FLUIDR3MONO_ID || id == TIMGM6MB_ID

        /** 官方库短名（无条目在手时按 id 显示标签用），非官方返回 null。 */
        fun builtinShortName(id: String): String? = when (id) {
            BUILTIN_ID -> "GeneralUser GS"
            FLUIDR3MONO_ID -> "FluidR3 Mono"
            TIMGM6MB_ID -> "TimGM6mb"
            else -> null
        }
    }
}
