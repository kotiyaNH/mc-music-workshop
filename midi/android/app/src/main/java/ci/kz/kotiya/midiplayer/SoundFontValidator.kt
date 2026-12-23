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
// 模块化拆分：自 SoundFonts.kt 纯搬移，入口与逻辑不变。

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
    // 校验结果缓存（path+size+mtime）：reload/条目构建会反复问，
    // seek 校验虽便宜也不必每次读盘；文件变了键自动失效
    private val cache = HashMap<String, String?>()

    fun validate(file: File): String? {
        val key = try {
            file.canonicalPath + "|" + file.length() + "|" +
                file.lastModified()
        } catch (_: Exception) {
            return "音色库文件不存在或不可读"
        }
        synchronized(cache) {
            if (cache.containsKey(key)) return cache[key]
        }
        val result = try {
            validateUncached(file)
        } catch (_: Exception) {
            // 契约：任何损坏/截断都返回原因字符串，绝不抛异常
            "音色库文件不完整或已损坏"
        }
        synchronized(cache) {
            if (cache.size > 64) cache.clear()
            cache[key] = result
        }
        return result
    }

    private fun validateUncached(file: File): String? {
        if (!file.isFile || file.length() < 44) {
            return "文件太小或不存在，不是有效的音色库"
        }
        RandomAccessFile(file, "r").use { raf ->
            val total = raf.length()
            val head = ByteArray(12)
            raf.readFully(head)
            val riff = String(head, 0, 4, Charsets.US_ASCII)
            val form = String(head, 8, 4, Charsets.US_ASCII)
            if (riff != "RIFF") return "这不是音色库文件（缺少 RIFF 头）"
            if (form == "DLS ") return "不支持 DLS 音色库，请导入 .sf2 文件"
            if (form != "sfbk") return "这不是 SoundFont 音色库（格式 $form）"
            // pdta 必备子块（SF2 规格）：缺任何一个 TSF 都建不出
            // 预设/乐器，旧版只查 pdta+smpl 存在，48 字节伪文件
            // 也能过、导入后无声
            val requiredPdta = setOf(
                "phdr", "pbag", "pmod", "pgen",
                "inst", "ibag", "imod", "igen", "shdr",
            )
            val pdtaSizes = HashMap<String, Long>()
            var shdrPos = -1L
            var shdrSize = 0L
            var smplSize = -1L
            var smplIsOgg = false
            var pos = 12L
            val chunkHead = ByteArray(8)
            while (pos + 8 <= total) {
                raf.seek(pos)
                raf.readFully(chunkHead)
                val id = String(chunkHead, 0, 4, Charsets.US_ASCII)
                val size = u32le(chunkHead, 4)
                // 严格边界：块体不许越过文件尾（旧版容忍 +1 且
                // sdta 子块不验边界，截断文件抛 EOFException）
                if (size > total - pos - 8) {
                    return "音色库文件不完整或已损坏"
                }
                if (id == "LIST" && size >= 4) {
                    val typeBytes = ByteArray(4)
                    raf.readFully(typeBytes)
                    val type = String(typeBytes, Charsets.US_ASCII)
                    val listEnd = pos + 8 + size
                    if (type == "pdta" || type == "sdta") {
                        var sub = pos + 12
                        while (sub + 8 <= listEnd) {
                            raf.seek(sub)
                            raf.readFully(chunkHead)
                            val subId =
                                String(chunkHead, 0, 4, Charsets.US_ASCII)
                            val subSize = u32le(chunkHead, 4)
                            if (subSize > listEnd - sub - 8) {
                                return "音色库文件不完整或已损坏"
                            }
                            if (type == "pdta") {
                                pdtaSizes[subId] = subSize
                                if (subId == "shdr") {
                                    shdrPos = sub + 8
                                    shdrSize = subSize
                                }
                            } else if (subId == "smpl") {
                                // 任一 smpl 是 Ogg 即 SF3（旧版后块
                                // 覆盖前块结论可绕过）
                                if (subSize >= 4) {
                                    val magic = ByteArray(4)
                                    raf.readFully(magic)
                                    if (String(
                                            magic, Charsets.US_ASCII
                                        ) == "OggS"
                                    ) {
                                        smplIsOgg = true
                                    }
                                }
                                if (smplSize < 0) smplSize = subSize
                            }
                            sub += 8 + subSize + (subSize and 1)
                        }
                    }
                }
                pos += 8 + size + (size and 1)
            }
            if (smplIsOgg) {
                return "这是 SF3 音色库（Ogg 压缩采样），暂不支持，请导入未压缩的 .sf2"
            }
            if (!pdtaSizes.keys.containsAll(requiredPdta) ||
                smplSize < 4
            ) {
                return "音色库缺少乐器或采样数据，已损坏或不完整"
            }
            // 记录级校验：phdr 38B/条、shdr 46B/条，至少各 2 条
            // （1 条真实 + 1 条终端）；shdr 采样范围必须落在 smpl 内
            val phdrSize = pdtaSizes["phdr"] ?: 0L
            if (phdrSize < 76 || phdrSize % 38L != 0L ||
                shdrSize < 92 || shdrSize % 46L != 0L
            ) {
                return "音色库乐器数据已损坏"
            }
            val smplSamples = smplSize / 2
            val record = ByteArray(46)
            var offset = 0L
            while (offset + 46 <= shdrSize) {
                raf.seek(shdrPos + offset)
                raf.readFully(record)
                // shdr: name20 + start/end/startloop/endloop u32le
                val start = u32le(record, 20)
                val end = u32le(record, 24)
                val loopStart = u32le(record, 28)
                val loopEnd = u32le(record, 32)
                val isTerminal = offset + 46 >= shdrSize
                if (!isTerminal &&
                    (start > end || end > smplSamples ||
                        loopStart > loopEnd || loopEnd > smplSamples)
                ) {
                    return "音色库采样数据已损坏"
                }
                offset += 46
            }
            return null
        }
    }

    private fun u32le(bytes: ByteArray, offset: Int): Long =
        (bytes[offset].toLong() and 0xFF) or
            ((bytes[offset + 1].toLong() and 0xFF) shl 8) or
            ((bytes[offset + 2].toLong() and 0xFF) shl 16) or
            ((bytes[offset + 3].toLong() and 0xFF) shl 24)
}
