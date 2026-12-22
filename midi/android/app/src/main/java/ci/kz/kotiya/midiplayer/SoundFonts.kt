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
import java.util.Locale

/** 每轨音色里「音符盒」的特殊 id（其余为音色库 id，缺省=跟随全局）。 */
const val NOTEBLOCK_TIMBRE_ID = "noteblock"

/**
 * 一个音色库条目：三套内置库之一或用户导入的 .sf2。
 * 内置库 [file] 为 null、[assetName] 为 assets 文件名（提取到
 * filesDir 同名后 mmap）；导入库 [file] 为 filesDir/soundfonts 下文件。
 */
data class SoundFontEntry(
    val id: String,
    val name: String,
    val file: File?,
    val sizeBytes: Long,
    val isBuiltin: Boolean,
    val assetName: String? = null,
) {
    val sizeLabel: String get() = formatBytes(sizeBytes)

    /** 短名（去掉「（内置）」后缀），胶囊/每轨标签用。 */
    val shortName: String get() = name.removeSuffix("（内置）")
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
 * 自定义音色库管理：导入复制到 filesDir/soundfonts，列表/删除/选择持久化。
 * 大文件复制走 IO 线程分块 + 进度状态，绝不整份读进内存。
 * 选择的实际加载/切换由 PlayerEngine 负责（加载成功才切换）。
 */
class SoundFontStore(private val appContext: Context) {
    private val _entries = MutableStateFlow<List<SoundFontEntry>>(emptyList())
    val entries: StateFlow<List<SoundFontEntry>> = _entries.asStateFlow()

    private val _importState = MutableStateFlow(SoundFontImportState())
    val importState: StateFlow<SoundFontImportState> = _importState.asStateFlow()

    private val ioScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    private val directory: File
        get() {
            val dir = File(appContext.filesDir, "soundfonts")
            if (!dir.exists()) dir.mkdirs()
            return dir
        }

    init {
        ioScope.launch { reload() }
    }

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

    /** 三套内置库（顺序与一键预设胶囊一致），均不可删。 */
    fun builtinEntries(): List<SoundFontEntry> = listOf(
        builtinEntry(BUILTIN_ID),
        builtinEntry(FLUIDR3MONO_ID),
        builtinEntry(TIMGM6MB_ID),
    )

    fun builtinEntry(id: String = BUILTIN_ID): SoundFontEntry = when (id) {
        FLUIDR3MONO_ID -> SoundFontEntry(
            id = FLUIDR3MONO_ID,
            name = "FluidR3 Mono（内置）",
            file = null,
            sizeBytes = builtinBytes(FLUIDR3MONO_ASSET),
            isBuiltin = true,
            assetName = FLUIDR3MONO_ASSET,
        )
        TIMGM6MB_ID -> SoundFontEntry(
            id = TIMGM6MB_ID,
            name = "TimGM6mb（内置）",
            file = null,
            sizeBytes = builtinBytes(TIMGM6MB_ASSET),
            isBuiltin = true,
            assetName = TIMGM6MB_ASSET,
        )
        else -> SoundFontEntry(
            id = BUILTIN_ID,
            name = "GeneralUser GS（内置）",
            file = null,
            sizeBytes = BUILTIN_BYTES,
            isBuiltin = true,
            assetName = BUILTIN_ASSET,
        )
    }

    /** 内置库大小：已提取文件优先，其次 assets 未压缩长度，未知为 0。 */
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
                builtinEntry()
            }

    /** 按持久化 id 恢复条目（列表扫描是异步的，不能等它）。 */
    fun entryForSavedId(id: String?): SoundFontEntry {
        // 旧持久化 id "builtin" = GeneralUser GS，兼容不变
        if (id == null || isBuiltinId(id) || !id.startsWith("custom:")) {
            return builtinEntry(id ?: BUILTIN_ID)
        }
        val file = File(directory, id.removePrefix("custom:"))
        if (!file.exists()) return builtinEntry()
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

    /** 删除已导入音色库文件（IO 线程）。三套内置均不可删。 */
    fun delete(entry: SoundFontEntry) {
        if (entry.isBuiltin) return
        val file = entry.file ?: return
        ioScope.launch {
            file.delete()
            reload()
        }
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

        fun isBuiltinId(id: String): Boolean =
            id == BUILTIN_ID || id == FLUIDR3MONO_ID || id == TIMGM6MB_ID

        /** 内置库短名（无条目在手时按 id 显示标签用），非内置返回 null。 */
        fun builtinShortName(id: String): String? = when (id) {
            BUILTIN_ID -> "GeneralUser GS"
            FLUIDR3MONO_ID -> "FluidR3 Mono"
            TIMGM6MB_ID -> "TimGM6mb"
            else -> null
        }
    }
}
