package ci.kz.kotiya.midiplayer

import android.content.Context
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import ci.kz.kotiya.midiplayer.core2.CoreLibrary
import ci.kz.kotiya.midiplayer.core2.CorePlaylist
import ci.kz.kotiya.midiplayer.core2.CorePlaylistStore
import ci.kz.kotiya.midiplayer.core2.CoreSyncKeys
import ci.kz.kotiya.midiplayer.core2.CoreTrack
import java.io.ByteArrayOutputStream
import java.io.File
import java.net.HttpURLConnection
import java.net.URI
import java.net.URL
import java.net.URLEncoder
import java.security.MessageDigest
import java.util.UUID
import kotlin.math.abs
import kotlin.math.roundToLong
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject

/**
 * 曲库云同步（无账号方案，双端同协议，iOS 见 LibrarySync.swift）。
 *
 * 01 协议模型：同步包 JSON，收藏 / 播放列表 / 每轨音色 / 播放记忆 /
 *    显示名别名（aliases 为新增可选字段，与 iOS 同名同构：旧包
 *    缺字段按空处理、旧端忽略未知字段，version 仍为 1）。
 * 02 本地状态：墓碑只存本文件的状态键；歌单本体在
 *    CorePlaylistStore、别名在 library_aliases，本文件只存
 *    同步条目（指纹键 + 时间戳 + 墓碑）。
 * 03 导出对账：把 PlaybackMemory / ChannelTimbreStore /
 *    CorePlaylistStore / 别名表现状并入状态（歌单曲目 id
 *    转指纹键、别名按指纹键）。导入合并前先做同一套对账，
 *    本地取消收藏/清空音色/删歌单/删别名的墓碑先落状态
 *    再 merge，旧包活条目压不过墓碑、不会复活。
 * 04 导入合并：逐条「时间戳新者胜」，删除靠墓碑传播，不靠缺席推断。
 * 05 落盘应用：合并结果写回现有 Store（匹配到本地曲目的部分）。
 * 06 Supabase 骨架：可选 REST 同步，无配置（无密钥）绝不启用、不联网。
 * 07 玻璃卡 UI：编号模块、黑白灰玻璃，只回调不自作主张接线。
 *
 * 跨端键（关键）：现有 Song.id / 收藏 / 音色键都是本机绝对路径，
 * 双端互不可认。同步包一律用可移植键：
 *  - 曲目 songKey（26.4.6 起）= 内容指纹复合键
 *    "v2:<文件内容 SHA-256>:<字节数>:<时长ms>:<音符数>:<通道数>:<文件名>"；
 *    文件不可读时退化为元数据指纹 "v2m:<元数据哈希>:..."（同结构）。
 *    同名不同曲指纹不同，绝不互覆；内容相同改名仍可匹配。
 *  - 旧包/旧状态的纯文件名键（v1）兼容：本机同名恰一首时迁移为
 *    指纹键并应用；同名多首无法消歧时拒绝自动应用、保留条目并进
 *    冲突报告，绝不落到错的那首。指纹不中但文件名唯一且时长/
 *    音符数/通道数吻合（文件被重编码）时按元数据回退匹配并警告。
 *  - 音色：noteblock / builtin-* 原样（安卓 "builtin" 与 iOS
 *    "builtin-generaluser-gs" 互译）；自定义库统一 "file:<文件名>.sf2"
 *    （安卓本地 "custom:<文件名>"，iOS 本地为绝对路径）。
 * 本机没有的曲目/音色条目保留在同步状态里（孤儿条目），
 * 之后导入同一文件再导出/导入即可生效，绝不因缺席被删。
 * 协议 version 仍为 1（字段不变、仅键语义扩展）：旧端可解码本包，
 * 指纹键在其上只会未匹配保留，不会串曲；iOS 需同步指纹键实现
 * 后双端才能互认新键（见 LibrarySync.swift，属 iOS 路任务）。
 */

// ---------------------------------------------------------------------------
// 01 协议模型
// ---------------------------------------------------------------------------

object LibrarySyncProtocol {
    const val SCHEMA = "mc-music-workshop/library-sync"
    const val VERSION = 1
    const val MAX_PACKAGE_BYTES = 2 * 1024 * 1024
    const val MAX_ENTRIES = 10_000
    const val MAX_PLAYLISTS = 1_000
    const val MAX_PLAYLIST_SONGS = 10_000
    const val MAX_NAME_CHARS = 512
    /** 墓碑建议保留期；清掉后旧设备再同步可能复活已删条目。 */
    const val TOMBSTONE_RETENTION_MS = 180L * 24 * 60 * 60 * 1000

    /**
     * 本机状态包上限（与传输包 2MB 解耦）：状态可大于可导出包，
     * 但绝不因超传输上限被自己的 loadState 当损坏清空。
     */
    const val MAX_STATE_BYTES = 16 * 1024 * 1024
}

data class SyncFavorite(
    val songKey: String,
    val updatedAtMs: Long,
    val deleted: Boolean = false,
    val originDeviceId: String = "",
)

data class SyncPlaylist(
    val id: String,
    val name: String,
    val songKeys: List<String>,
    val createdAtMs: Long,
    val updatedAtMs: Long,
    val deleted: Boolean = false,
    val originDeviceId: String = "",
)

data class SyncChannelTimbres(
    val songKey: String,
    /** 通道 0..15 -> 可移植音色 id（见文件头）。 */
    val channels: Map<Int, String>,
    val updatedAtMs: Long,
    val deleted: Boolean = false,
    val originDeviceId: String = "",
)

data class SyncPlayback(
    val songKey: String,
    /** 最近播放时刻（毫秒；本地 lastPlayedSongs 存的是秒 Double）。 */
    val lastPlayedAtMs: Long = 0L,
    /** 断点秒数；0 = 无断点（与 PlaybackMemory 的 <3s 清除规则一致）。 */
    val resumeSec: Double = 0.0,
    val updatedAtMs: Long,
    val deleted: Boolean = false,
    val originDeviceId: String = "",
)

/**
 * 显示名别名（新增可选字段，字段名与 iOS SyncAlias 逐字一致）：
 * songKey 指纹键 + alias + updatedAtMs + deleted 墓碑 +
 * originDeviceId，逐键 LWW。旧包无 aliases 字段按空处理；
 * 旧端解码本包忽略未知字段，别名只是不同步、不崩不串。
 */
data class SyncAlias(
    val songKey: String,
    val alias: String,
    val updatedAtMs: Long,
    val deleted: Boolean = false,
    val originDeviceId: String = "",
)

data class LibrarySyncPackage(
    val exportedAtMs: Long,
    val deviceId: String,
    val favorites: List<SyncFavorite> = emptyList(),
    val playlists: List<SyncPlaylist> = emptyList(),
    val channelTimbres: List<SyncChannelTimbres> = emptyList(),
    val playback: List<SyncPlayback> = emptyList(),
    val aliases: List<SyncAlias> = emptyList(),
)

/** 导入/合并结果报告：UI 必须把未匹配与警告如实给用户看。 */
data class LibrarySyncReport(
    val favoritesApplied: Int = 0,
    val playlistsAlive: Int = 0,
    val timbresApplied: Int = 0,
    val playbackApplied: Int = 0,
    val aliasesApplied: Int = 0,
    /**
     * 未能自动应用到本机曲目的条目标签（文件名+指纹短码；含同名
     * 歧义/同名异曲冲突，细节见 warnings；条目已保留，未丢弃）。
     */
    val unmatchedSongKeys: List<String> = emptyList(),
    /** 本机没有对应 sf2 文件的可移植音色 id（条目已保留）。 */
    val unmatchedTimbreIds: List<String> = emptyList(),
    val warnings: List<String> = emptyList(),
)

class LibrarySyncException(message: String) : Exception(message)

// ---------------------------------------------------------------------------
// 02 可移植键与校验
// ---------------------------------------------------------------------------

object LibrarySyncKeys {
    /**
     * 指纹键中文件名的最大保留长度（仅展示/回退匹配用）。
     * v2 键的生成/解析/校验全部委托 core2 [CoreSyncKeys]，
     * 本文件不再自带一份实现，避免双口径漂移导致同步包对不上。
     */
    internal const val MAX_NAME_PART_CHARS =
        CoreSyncKeys.MAX_NAME_PART_CHARS

    /** Song -> CoreTrack 适配（file 为空时用 id 占位，哈希退元数据）。 */
    private fun coreTrackOf(song: Song): CoreTrack = CoreTrack(
        id = song.id,
        title = song.title,
        file = song.file ?: File(song.id),
        duration = song.duration,
        channelCount = song.channelCount,
        noteCount = song.noteCount,
    )

    /** 指纹键解析结果；[fingerprint] 为内容哈希或元数据哈希。 */
    data class SongKeyParts(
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
     * 本机 songId（绝对路径）-> 旧版纯文件名键。
     * 仅供旧数据兼容/音色文件名提取；新条目一律用 [fingerprintKey]。
     */
    fun songKeyOf(songId: String): String =
        songId.substringAfterLast('/').substringAfterLast('\\')

    /** 曲目的文件名（指纹键与旧键回退匹配共用口径）。 */
    fun fileNameOf(song: Song): String =
        CoreSyncKeys.fileNameOf(coreTrackOf(song))

    /** 指纹键/回退匹配共用的文件名截断口径（不切断代理对）。 */
    internal fun namePartOf(song: Song): String =
        CoreSyncKeys.namePartOf(coreTrackOf(song))

    private fun durationMsOf(song: Song): Long =
        if (song.duration.isFinite() && song.duration > 0) {
            (song.duration * 1000.0).roundToLong().coerceAtLeast(0L)
        } else {
            0L
        }

    /**
     * 曲目的稳定同步键（内容指纹优先，元数据指纹兜底），
     * 与 core2 [CoreSyncKeys.fingerprintKey] 逐字同口径。
     * 会读文件算哈希：调用方须在 IO 线程（导出/导入已是）。
     */
    fun fingerprintKey(song: Song): String =
        CoreSyncKeys.fingerprintKey(coreTrackOf(song))

    /** 解析指纹键；旧纯文件名键返回 null。 */
    fun parseSongKey(key: String): SongKeyParts? =
        CoreSyncKeys.parseKey(key)?.let { parts ->
            SongKeyParts(
                fingerprint = parts.fingerprint,
                sizeBytes = parts.sizeBytes,
                durationMs = parts.durationMs,
                noteCount = parts.noteCount,
                channelCount = parts.channelCount,
                fileName = parts.fileName,
                metaOnly = parts.metaOnly,
            )
        }

    fun isFingerprintKey(key: String): Boolean = parseSongKey(key) != null

    private fun isValidLegacyName(name: String): Boolean =
        name.isNotBlank() &&
            name.length <= LibrarySyncProtocol.MAX_NAME_CHARS &&
            '/' !in name && '\\' !in name && name != "." && name != ".."

    /**
     * 合法 songKey：指纹键，或旧纯文件名键。
     * 以 "v2:"/"v2m:" 开头但解析失败的一律拒绝，不降级当文件名
     * （防伪造/截断的指纹键被当旧键误匹配）。
     */
    fun isValidSongKey(key: String): Boolean =
        CoreSyncKeys.isValidKey(key)

    /** 报告展示标签：文件名（指纹键附短码，同名异曲可区分）。 */
    fun displayLabelOf(key: String): String =
        CoreSyncKeys.displayLabel(key)

    /**
     * 元数据回退匹配判定：文件名已相同的前提下，字节数相等、
     * 音符数/通道数相等且时长差 ≤1s 才认作同一首。字节数
     * 一律要求相等（不只空曲）：同名不同曲靠时长/音符/通道
     * 撞齐的概率不低，字节数不等即拒绝回退、条目保留待
     * 确认，绝不串认到同名异曲。代价：文件真被重编码
     * （字节数变）时回退不再命中，走未匹配保留而非误认。
     */
    internal fun metaCompatible(parts: SongKeyParts, song: Song): Boolean {
        if (parts.noteCount != song.noteCount.coerceAtLeast(0)) return false
        if (parts.channelCount != song.channelCount.coerceAtLeast(0)) {
            return false
        }
        if (abs(parts.durationMs - durationMsOf(song)) > 1000L) return false
        val localSize = song.file?.let {
            try {
                it.length()
            } catch (_: Exception) {
                0L
            }
        } ?: 0L
        if (parts.sizeBytes <= 0L || localSize != parts.sizeBytes) {
            return false
        }
        return true
    }

    /** 本机音色 id -> 可移植 id。 */
    fun portableTimbreId(localId: String): String = when {
        localId == NOTEBLOCK_TIMBRE_ID -> localId
        localId == "builtin" -> "builtin-generaluser-gs"
        localId.startsWith("builtin-") -> localId
        localId.startsWith("custom:") ->
            "file:" + localId.removePrefix("custom:")
        localId.startsWith("file:") -> localId
        else -> "file:" + songKeyOf(localId)
    }

    /**
     * 可移植音色 id -> 本机 id；自定义库在本机不存在时返回 null
     * （调用方保留条目、不剥除现有指定）。
     * [localFontIds] 为本机 SoundFontStore 现有 id 集合。
     */
    fun localTimbreId(portableId: String, localFontIds: Set<String>): String? =
        when {
            portableId == NOTEBLOCK_TIMBRE_ID -> portableId
            portableId == "builtin-generaluser-gs" -> "builtin"
            // 未知 builtin-* 本机没有此库：走未匹配保留，绝不
            // 写进每轨音色再被引擎清洗、导出误判清空写墓碑。
            portableId.startsWith("builtin-") ->
                portableId.takeIf { it in localFontIds }
            portableId.startsWith("file:") -> {
                val candidate = "custom:" + portableId.removePrefix("file:")
                candidate.takeIf { it in localFontIds }
            }
            else -> null
        }

    fun isValidTimbreId(id: String): Boolean {
        if (id.isBlank() ||
            id.length > LibrarySyncProtocol.MAX_NAME_CHARS
        ) {
            return false
        }
        return when {
            id == NOTEBLOCK_TIMBRE_ID -> true
            id.startsWith("builtin-") -> {
                val suffix = id.removePrefix("builtin-")
                suffix.isNotBlank() && '/' !in suffix && '\\' !in suffix
            }
            id.startsWith("file:") ->
                isValidLegacyName(id.removePrefix("file:"))
            else -> false
        }
    }
}

// ---------------------------------------------------------------------------
// 03 编解码（org.json，与 DataStores.kt 同风格；双端字段逐字一致）
// ---------------------------------------------------------------------------

object LibrarySyncCodec {

    fun encode(pkg: LibrarySyncPackage): String {
        val root = JSONObject()
            .put("schema", LibrarySyncProtocol.SCHEMA)
            .put("version", LibrarySyncProtocol.VERSION)
            .put("exportedAtMs", pkg.exportedAtMs)
            .put("deviceId", pkg.deviceId)
        root.put("favorites", JSONArray().apply {
            pkg.favorites.sortedBy { it.songKey }.forEach { f ->
                put(JSONObject()
                    .put("songKey", f.songKey)
                    .put("updatedAtMs", f.updatedAtMs)
                    .put("deleted", f.deleted)
                    .put("originDeviceId", f.originDeviceId))
            }
        })
        root.put("playlists", JSONArray().apply {
            pkg.playlists.sortedBy { it.id }.forEach { p ->
                put(JSONObject()
                    .put("id", p.id)
                    .put("name", p.name)
                    .put("songKeys", JSONArray(p.songKeys))
                    .put("createdAtMs", p.createdAtMs)
                    .put("updatedAtMs", p.updatedAtMs)
                    .put("deleted", p.deleted)
                    .put("originDeviceId", p.originDeviceId))
            }
        })
        root.put("channelTimbres", JSONArray().apply {
            pkg.channelTimbres.sortedBy { it.songKey }.forEach { t ->
                val channels = JSONObject()
                t.channels.toSortedMap().forEach { (ch, id) ->
                    channels.put(ch.toString(), id)
                }
                put(JSONObject()
                    .put("songKey", t.songKey)
                    .put("channels", channels)
                    .put("updatedAtMs", t.updatedAtMs)
                    .put("deleted", t.deleted)
                    .put("originDeviceId", t.originDeviceId))
            }
        })
        root.put("playback", JSONArray().apply {
            pkg.playback.sortedBy { it.songKey }.forEach { p ->
                put(JSONObject()
                    .put("songKey", p.songKey)
                    .put("lastPlayedAtMs", p.lastPlayedAtMs)
                    .put("resumeSec", p.resumeSec)
                    .put("updatedAtMs", p.updatedAtMs)
                    .put("deleted", p.deleted)
                    .put("originDeviceId", p.originDeviceId))
            }
        })
        root.put("aliases", JSONArray().apply {
            pkg.aliases.sortedBy { it.songKey }.forEach { a ->
                put(JSONObject()
                    .put("songKey", a.songKey)
                    .put("alias", a.alias)
                    .put("updatedAtMs", a.updatedAtMs)
                    .put("deleted", a.deleted)
                    .put("originDeviceId", a.originDeviceId))
            }
        })
        return root.toString(2)
    }

    /** 编码后字节数（导出/推送前查传输上限用）。 */
    fun encodedSizeBytes(pkg: LibrarySyncPackage): Int =
        encode(pkg).toByteArray(Charsets.UTF_8).size

    /** 解码结果：包 + 清洗警告（截断/跳过/去重绝不静默）。 */
    data class DecodedPackage(
        val pkg: LibrarySyncPackage,
        val warnings: List<String> = emptyList(),
    )

    fun decode(
        text: String,
        nowMs: Long = System.currentTimeMillis(),
        maxBytes: Int = LibrarySyncProtocol.MAX_PACKAGE_BYTES,
    ): LibrarySyncPackage = decodeWithReport(text, nowMs, maxBytes).pkg

    /**
     * 解析并清洗外部同步包：schema/版本不对、超大小直接拒绝；
     * 单条坏数据跳过（不整包陪葬）；未来时间戳钳到 [nowMs]+5 分钟，
     * 防某台设备时钟跑飞后靠未来时间戳永久压过所有合并。
     * 一切截断/跳过/重复键都计数进 warnings，由导入报告如实呈现；
     * 重复 songKey/id 按合并规则去重，不依赖数组顺序。
     * [maxBytes] 传输包默认 2MB；本机状态包传 MAX_STATE_BYTES。
     */
    fun decodeWithReport(
        text: String,
        nowMs: Long = System.currentTimeMillis(),
        maxBytes: Int = LibrarySyncProtocol.MAX_PACKAGE_BYTES,
    ): DecodedPackage {
        if (text.toByteArray(Charsets.UTF_8).size > maxBytes) {
            throw LibrarySyncException(
                "同步包超过 ${maxBytes / (1024 * 1024)} MB 上限，已拒绝导入。",
            )
        }
        val root = try {
            JSONObject(text)
        } catch (_: Exception) {
            throw LibrarySyncException("同步包不是有效的 JSON。")
        }
        if (root.optString("schema") != LibrarySyncProtocol.SCHEMA) {
            throw LibrarySyncException("这不是 MC 音乐工坊的曲库同步包。")
        }
        val version = root.optInt("version", -1)
        if (version != LibrarySyncProtocol.VERSION) {
            throw LibrarySyncException(
                "同步包版本 v$version 不受支持（本机支持 " +
                    "v${LibrarySyncProtocol.VERSION}），请升级 App。",
            )
        }
        fun clampTs(value: Long): Long =
            value.coerceIn(0L, nowMs + 5 * 60 * 1000L)

        var truncatedEntries = 0
        var invalidSkipped = 0
        var namesTruncated = 0
        fun cappedLength(array: JSONArray?, cap: Int): Int {
            if (array == null) return 0
            if (array.length() > cap) {
                truncatedEntries += array.length() - cap
            }
            return minOf(array.length(), cap)
        }
        fun cappedName(raw: String): String {
            if (raw.length > LibrarySyncProtocol.MAX_NAME_CHARS) {
                namesTruncated++
            }
            return raw.take(LibrarySyncProtocol.MAX_NAME_CHARS)
        }

        val favorites = mutableListOf<SyncFavorite>()
        val favArray = root.optJSONArray("favorites")
        for (i in 0 until cappedLength(
            favArray, LibrarySyncProtocol.MAX_ENTRIES,
        )) {
            val obj = favArray?.optJSONObject(i)
            val key = obj?.optString("songKey").orEmpty()
            if (obj == null || !LibrarySyncKeys.isValidSongKey(key)) {
                invalidSkipped++
                continue
            }
            favorites += SyncFavorite(
                songKey = key,
                updatedAtMs = clampTs(obj.optLong("updatedAtMs")),
                deleted = obj.optBoolean("deleted"),
                originDeviceId = cappedName(obj.optString("originDeviceId")),
            )
        }
        val playlists = mutableListOf<SyncPlaylist>()
        val plArray = root.optJSONArray("playlists")
        for (i in 0 until cappedLength(
            plArray, LibrarySyncProtocol.MAX_PLAYLISTS,
        )) {
            val obj = plArray?.optJSONObject(i)
            val id = obj?.optString("id").orEmpty()
            if (obj == null || id.isBlank() ||
                id.length > LibrarySyncProtocol.MAX_NAME_CHARS
            ) {
                invalidSkipped++
                continue
            }
            val keys = mutableListOf<String>()
            val keyArray = obj.optJSONArray("songKeys")
            for (j in 0 until cappedLength(
                keyArray, LibrarySyncProtocol.MAX_PLAYLIST_SONGS,
            )) {
                val key = keyArray?.optString(j).orEmpty()
                if (LibrarySyncKeys.isValidSongKey(key)) {
                    if (key !in keys) keys += key
                } else {
                    invalidSkipped++
                }
            }
            playlists += SyncPlaylist(
                id = id,
                name = cappedName(
                    obj.optString("name", "未命名列表")
                        .ifBlank { "未命名列表" },
                ),
                songKeys = keys,
                createdAtMs = clampTs(obj.optLong("createdAtMs")),
                updatedAtMs = clampTs(obj.optLong("updatedAtMs")),
                deleted = obj.optBoolean("deleted"),
                originDeviceId = cappedName(obj.optString("originDeviceId")),
            )
        }
        val timbres = mutableListOf<SyncChannelTimbres>()
        val timArray = root.optJSONArray("channelTimbres")
        for (i in 0 until cappedLength(
            timArray, LibrarySyncProtocol.MAX_ENTRIES,
        )) {
            val obj = timArray?.optJSONObject(i)
            val key = obj?.optString("songKey").orEmpty()
            if (obj == null || !LibrarySyncKeys.isValidSongKey(key)) {
                invalidSkipped++
                continue
            }
            val channels = mutableMapOf<Int, String>()
            val chObj = obj.optJSONObject("channels")
            if (chObj != null) {
                for (chKey in chObj.keys()) {
                    val channel = chKey.toIntOrNull()
                    val timbreId = chObj.optString(chKey)
                    if (channel == null || channel !in 0..15 ||
                        !LibrarySyncKeys.isValidTimbreId(timbreId)
                    ) {
                        invalidSkipped++
                        continue
                    }
                    channels[channel] = timbreId
                }
            }
            timbres += SyncChannelTimbres(
                songKey = key,
                channels = channels,
                updatedAtMs = clampTs(obj.optLong("updatedAtMs")),
                deleted = obj.optBoolean("deleted"),
                originDeviceId = cappedName(obj.optString("originDeviceId")),
            )
        }
        val playback = mutableListOf<SyncPlayback>()
        val pbArray = root.optJSONArray("playback")
        for (i in 0 until cappedLength(
            pbArray, LibrarySyncProtocol.MAX_ENTRIES,
        )) {
            val obj = pbArray?.optJSONObject(i)
            val key = obj?.optString("songKey").orEmpty()
            if (obj == null || !LibrarySyncKeys.isValidSongKey(key)) {
                invalidSkipped++
                continue
            }
            val resume = obj.optDouble("resumeSec", 0.0)
            playback += SyncPlayback(
                songKey = key,
                lastPlayedAtMs = clampTs(obj.optLong("lastPlayedAtMs")),
                // 上限 30 天：防手改包 1e308 断点污染本地记忆
                resumeSec = if (resume.isFinite() && resume >= 3.0) {
                    minOf(resume, 30.0 * 24 * 3600)
                } else {
                    0.0
                },
                updatedAtMs = clampTs(obj.optLong("updatedAtMs")),
                deleted = obj.optBoolean("deleted"),
                originDeviceId = cappedName(obj.optString("originDeviceId")),
            )
        }
        val aliases = mutableListOf<SyncAlias>()
        // 旧包无 aliases 字段：optJSONArray 为 null，按空处理不崩
        val aliasArray = root.optJSONArray("aliases")
        for (i in 0 until cappedLength(
            aliasArray, LibrarySyncProtocol.MAX_ENTRIES,
        )) {
            val obj = aliasArray?.optJSONObject(i)
            val key = obj?.optString("songKey").orEmpty()
            if (obj == null || !LibrarySyncKeys.isValidSongKey(key)) {
                invalidSkipped++
                continue
            }
            val deleted = obj.optBoolean("deleted")
            val alias = cappedName(obj.optString("alias").trim())
            // 非墓碑空别名拒绝（同 iOS 口径）：正常导出永不
            // 产生，留着会在 apply 时清掉本地别名。
            if (!deleted && alias.isEmpty()) {
                invalidSkipped++
                continue
            }
            aliases += SyncAlias(
                songKey = key,
                alias = if (deleted) "" else alias,
                updatedAtMs = clampTs(obj.optLong("updatedAtMs")),
                deleted = deleted,
                originDeviceId = cappedName(obj.optString("originDeviceId")),
            )
        }
        val raw = LibrarySyncPackage(
            exportedAtMs = clampTs(root.optLong("exportedAtMs")),
            deviceId = cappedName(root.optString("deviceId")),
            favorites = favorites,
            playlists = playlists,
            channelTimbres = timbres,
            playback = playback,
            aliases = aliases,
        )
        // 重复键去重：与空包合并即按 pick 规则逐键收敛（与数组顺序无关）
        val deduped = LibrarySyncMerge.merge(
            LibrarySyncPackage(raw.exportedAtMs, raw.deviceId),
            raw,
        )
        val duplicates = (favorites.size - deduped.favorites.size) +
            (playlists.size - deduped.playlists.size) +
            (timbres.size - deduped.channelTimbres.size) +
            (playback.size - deduped.playback.size) +
            (aliases.size - deduped.aliases.size)
        val warnings = mutableListOf<String>()
        if (truncatedEntries > 0) {
            warnings += "同步包条目超上限，已截断 $truncatedEntries 条" +
                "（超出部分未导入）"
        }
        if (invalidSkipped > 0) {
            warnings += "同步包有 $invalidSkipped 条无效数据已跳过"
        }
        if (namesTruncated > 0) {
            warnings += "同步包有 $namesTruncated 个名称超长已截断"
        }
        if (duplicates > 0) {
            warnings += "同步包有 $duplicates 条重复键已按新者胜去重"
        }
        val emptyTimbres = deduped.channelTimbres.count {
            !it.deleted && it.channels.isEmpty()
        }
        if (emptyTimbres > 0) {
            warnings += "同步包有 $emptyTimbres 条音色条目通道为空，" +
                "已保留但不应用（不清空本机指定）"
        }
        return DecodedPackage(deduped, warnings)
    }
}

// ---------------------------------------------------------------------------
// 04 合并策略（纯函数，双端逐条一致；可单测）
// ---------------------------------------------------------------------------

object LibrarySyncMerge {

    /**
     * 胜负判定：updatedAtMs 大者胜；同刻墓碑胜存活（删除不被
     * 同刻的旧快照复活）；再同 originDeviceId 字典序大者胜；
     * 仍同（同机同毫秒两改/备份还原）按内容指纹串字典序大者胜。
     * 全序判定保证双端对同一对条目得出同一结论（收敛），
     * 不再恒取 local 导致双端各执一词。
     */
    private fun <T> pick(
        local: T?,
        remote: T,
        updatedAt: (T) -> Long,
        deleted: (T) -> Boolean,
        origin: (T) -> String,
        contentKey: (T) -> String,
    ): T {
        if (local == null) return remote
        val localTs = updatedAt(local)
        val remoteTs = updatedAt(remote)
        if (remoteTs != localTs) return if (remoteTs > localTs) remote else local
        if (deleted(remote) != deleted(local)) {
            return if (deleted(remote)) remote else local
        }
        if (origin(remote) != origin(local)) {
            return if (origin(remote) > origin(local)) remote else local
        }
        return if (contentKey(remote) > contentKey(local)) remote else local
    }

    /** 条目数封顶：超限保留时间戳最新者（同刻按 key 字典序，确定性）。 */
    private fun <T> capNewest(
        entries: List<T>,
        cap: Int,
        updatedAt: (T) -> Long,
        key: (T) -> String,
    ): List<T> = if (entries.size <= cap) {
        entries
    } else {
        entries.sortedWith(
            compareByDescending<T> { updatedAt(it) }.thenBy { key(it) },
        ).take(cap)
    }

    /** 逐键合并两个同步包（本地状态包 + 远端包），结果可直接落盘。 */
    fun merge(
        local: LibrarySyncPackage,
        remote: LibrarySyncPackage,
    ): LibrarySyncPackage {
        val favorites = local.favorites.associateBy { it.songKey }
            .toMutableMap()
        remote.favorites.forEach { entry ->
            favorites[entry.songKey] = pick(
                favorites[entry.songKey], entry,
                { it.updatedAtMs }, { it.deleted }, { it.originDeviceId },
                { it.deleted.toString() },
            )
        }
        val playlists = local.playlists.associateBy { it.id }.toMutableMap()
        remote.playlists.forEach { entry ->
            playlists[entry.id] = pick(
                playlists[entry.id], entry,
                { it.updatedAtMs }, { it.deleted }, { it.originDeviceId },
                { it.name + "\u0000" + it.songKeys.joinToString("\u0000") },
            )
        }
        val timbres = local.channelTimbres.associateBy { it.songKey }
            .toMutableMap()
        remote.channelTimbres.forEach { entry ->
            timbres[entry.songKey] = pick(
                timbres[entry.songKey], entry,
                { it.updatedAtMs }, { it.deleted }, { it.originDeviceId },
                { entry2 ->
                    entry2.channels.toSortedMap().entries
                        .joinToString(",") { (ch, id) -> "$ch=$id" }
                },
            )
        }
        val playback = local.playback.associateBy { it.songKey }
            .toMutableMap()
        remote.playback.forEach { entry ->
            playback[entry.songKey] = pick(
                playback[entry.songKey], entry,
                { it.updatedAtMs }, { it.deleted }, { it.originDeviceId },
                { "${it.lastPlayedAtMs}:${it.resumeSec}" },
            )
        }
        val aliases = local.aliases.associateBy { it.songKey }
            .toMutableMap()
        remote.aliases.forEach { entry ->
            aliases[entry.songKey] = pick(
                aliases[entry.songKey], entry,
                { it.updatedAtMs }, { it.deleted }, { it.originDeviceId },
                { it.alias },
            )
        }
        return LibrarySyncPackage(
            exportedAtMs = maxOf(local.exportedAtMs, remote.exportedAtMs),
            deviceId = local.deviceId,
            favorites = capNewest(
                favorites.values.toList(),
                LibrarySyncProtocol.MAX_ENTRIES,
                { it.updatedAtMs }, { it.songKey },
            ).sortedBy { it.songKey },
            playlists = capNewest(
                playlists.values.toList(),
                LibrarySyncProtocol.MAX_PLAYLISTS,
                { it.updatedAtMs }, { it.id },
            ).map {
                it.copy(
                    songKeys = it.songKeys.distinct().take(
                        LibrarySyncProtocol.MAX_PLAYLIST_SONGS,
                    ),
                )
            }.sortedBy { it.id },
            channelTimbres = capNewest(
                timbres.values.toList(),
                LibrarySyncProtocol.MAX_ENTRIES,
                { it.updatedAtMs }, { it.songKey },
            ).sortedBy { it.songKey },
            playback = capNewest(
                playback.values.toList(),
                LibrarySyncProtocol.MAX_ENTRIES,
                { it.updatedAtMs }, { it.songKey },
            ).sortedBy { it.songKey },
            aliases = capNewest(
                aliases.values.toList(),
                LibrarySyncProtocol.MAX_ENTRIES,
                { it.updatedAtMs }, { it.songKey },
            ).sortedBy { it.songKey },
        )
    }

    /** 清理过期墓碑（清后旧设备再同步可能复活已删条目）。 */
    fun pruneTombstones(
        pkg: LibrarySyncPackage,
        beforeMs: Long,
    ): LibrarySyncPackage = pkg.copy(
        favorites = pkg.favorites.filter {
            !it.deleted || it.updatedAtMs >= beforeMs
        },
        playlists = pkg.playlists.filter {
            !it.deleted || it.updatedAtMs >= beforeMs
        },
        channelTimbres = pkg.channelTimbres.filter {
            !it.deleted || it.updatedAtMs >= beforeMs
        },
        playback = pkg.playback.filter {
            !it.deleted || it.updatedAtMs >= beforeMs
        },
        aliases = pkg.aliases.filter {
            !it.deleted || it.updatedAtMs >= beforeMs
        },
    )
}

// ---------------------------------------------------------------------------
// 05 本地同步状态 + 导出对账 + 导入应用
// ---------------------------------------------------------------------------

/**
 * 同步状态唯一读写方。状态键与现有 Store 分开：
 *  - 状态包（墓碑/播放列表/孤儿条目）：midi_player/library_sync_state_v1
 *  - 设备 id：midi_player/library_sync_device_id（随机 UUID，非账号）
 * 现有收藏/断点/每轨音色仍以 PlaybackMemory / ChannelTimbreStore 为准，
 * 本对象只在导出时对账、导入时回写，不双写同一键。
 */
object LibrarySyncStore {
    private const val STATE_KEY = "library_sync_state_v1"
    private const val DEVICE_KEY = "library_sync_device_id"

    /**
     * 损坏闸门（与 iOS librarySyncStateCorruptV1 同口径，持久
     * 标记）：loadState 解码失败即置位。闸门下导出/导入/云
     * 同步与一切状态写入全拒并报错——损坏后回空状态若继续
     * 合并，墓碑全丢、已删条目会被旧包/云端活条目复活，
     * 空包回推还会覆盖另一台设备。只能 [recoverFromBackup]
     * 从 .bak 恢复或 [confirmResetCorruptState] 确认重置后
     * 解除；重启不自动解除。只读列表（playlists）不受闸门
     * 影响，但读到的是空状态，UI 应查 [isCorruptGateActive]
     * 明示并给恢复入口。
     */
    private const val CORRUPT_GATE_KEY = "library_sync_state_corrupt_v1"

    fun isCorruptGateActive(context: Context): Boolean =
        prefs(context).getBoolean(CORRUPT_GATE_KEY, false)

    private fun requireNoCorruptGate(context: Context) {
        if (isCorruptGateActive(context)) {
            throw LibrarySyncException(
                "本机同步状态已损坏（原文已备份），为防删除记录" +
                    "丢失导致已删内容复活、空状态覆盖另一台设备，" +
                    "导出/导入/云同步已暂停。请先从备份恢复同步" +
                    "状态，或确认重置后再同步。",
            )
        }
    }

    /**
     * 从 .bak 恢复：依次试 `<STATE_KEY>.bak` 与带时间戳的
     * 备份键，首个能解码的写回状态并解除闸门（单次 commit，
     * 失败抛错且闸门保持）；全失败抛错，只能确认重置。
     */
    @Synchronized
    fun recoverFromBackup(context: Context) {
        val prefs = prefs(context)
        val candidates = prefs.all.keys
            .filter {
                it == "$STATE_KEY.bak" ||
                    it.startsWith("$STATE_KEY.bak.")
            }
            .sorted()
        for (key in candidates) {
            val raw = prefs.getString(key, null) ?: continue
            val decoded = try {
                LibrarySyncCodec.decodeWithReport(
                    raw,
                    maxBytes = LibrarySyncProtocol.MAX_STATE_BYTES,
                )
            } catch (_: Exception) {
                continue
            }
            val ok = prefs.edit()
                .putString(STATE_KEY, raw)
                .remove(CORRUPT_GATE_KEY)
                .commit()
            if (!ok) {
                throw LibrarySyncException(
                    "同步状态恢复落盘失败，请重试。",
                )
            }
            pendingStateWarning = null
            return
        }
        throw LibrarySyncException(
            "没有可用的同步状态备份（备份也已损坏或不存在），" +
                "只能确认重置。",
        )
    }

    /**
     * 确认重置：先备份现状态原文，再清状态/已应用标记并
     * 解除闸门（单次 commit，失败抛错）。丢本机同步歌单
     * 条目与墓碑（收藏/音色/断点/别名在各自键里不受影响，
     * 导出对账会重新生成；已删条目可能被旧包带回，重置后
     * 首次导入请核对）。
     */
    @Synchronized
    fun confirmResetCorruptState(context: Context) {
        val prefs = prefs(context)
        val raw = prefs.getString(STATE_KEY, null)
        if (!raw.isNullOrBlank()) {
            CorruptDataBackup.backup(prefs, STATE_KEY, raw)
        }
        val ok = prefs.edit()
            .remove(STATE_KEY)
            .remove(APPLIED_KEY)
            .remove(CORRUPT_GATE_KEY)
            .commit()
        if (!ok) {
            throw LibrarySyncException("同步状态重置落盘失败，请重试。")
        }
        pendingStateWarning = null
    }

    /**
     * 已应用标记（只存本机、不进同步包）：区分「孤儿条目从未
     * 应用到本机」与「已应用后用户本地取消/清空」。前者导出
     * 对账绝不能误判删除写墓碑（同名曲后导入时条目要能生效），
     * 后者才靠墓碑传播删除。标记 = SHA-256(kind|key|ts)，
     * key 含 '|' 也不碰撞；旧版 "kind|key|ts" 明文标记仍可读，
     * 落盘时自动规范化为哈希标记。
     */
    private const val APPLIED_KEY = "library_sync_applied_v1"

    /** 状态损坏/截断等需在下一次导入报告里如实呈现的警告。 */
    @Volatile
    private var pendingStateWarning: String? = null

    private fun appliedMarker(
        kind: String,
        songKey: String,
        updatedAtMs: Long,
    ): String {
        val raw = "${kind.length}:$kind:${songKey.length}:$songKey:" +
            updatedAtMs
        val hash = MessageDigest.getInstance("SHA-256")
            .digest(raw.toByteArray(Charsets.UTF_8))
            .joinToString("") { "%02x".format(it) }
        return "m2:$hash"
    }

    private fun legacyAppliedMarker(
        kind: String,
        songKey: String,
        updatedAtMs: Long,
    ): String = "$kind|$songKey|$updatedAtMs"

    private fun isApplied(
        applied: Set<String>,
        kind: String,
        songKey: String,
        updatedAtMs: Long,
    ): Boolean = appliedMarker(kind, songKey, updatedAtMs) in applied ||
        legacyAppliedMarker(kind, songKey, updatedAtMs) in applied

    private fun loadApplied(context: Context): MutableSet<String> {
        val raw = prefs(context).getString(APPLIED_KEY, null)
        if (raw.isNullOrBlank()) return mutableSetOf()
        return try {
            val array = JSONArray(raw)
            (0 until array.length())
                .mapNotNull { array.optString(it).takeIf { v -> v.isNotEmpty() } }
                .toMutableSet()
        } catch (_: Exception) {
            // 标记损坏先备份原文再回空：回空是安全方向（缺席
            // 不误判删除），但原文不无声冲掉。
            CorruptDataBackup.backup(prefs(context), APPLIED_KEY, raw)
            pendingStateWarning = "本机同步已应用标记损坏，已备份并清空" +
                "（本地取消收藏/清空音色可能不再传播删除）"
            mutableSetOf()
        }
    }

    /** 落盘并按当前包条目修剪/规范化，标记不无限增长。 */
    private fun saveApplied(
        context: Context,
        markers: Set<String>,
        pkg: LibrarySyncPackage,
    ) {
        val valid = mutableSetOf<String>()
        val legacyToNew = mutableMapOf<String, String>()
        fun register(kind: String, key: String, ts: Long) {
            val marker = appliedMarker(kind, key, ts)
            valid += marker
            legacyToNew[legacyAppliedMarker(kind, key, ts)] = marker
        }
        pkg.favorites.forEach { register("fav", it.songKey, it.updatedAtMs) }
        pkg.channelTimbres.forEach {
            register("tim", it.songKey, it.updatedAtMs)
        }
        pkg.aliases.forEach {
            register("alias", it.songKey, it.updatedAtMs)
        }
        // 歌单标记 key 用歌单 id：区分「已回写 Core 后用户
        // 本地删歌单」与「远端歌单从未回写」，前者导出对账
        // 才写墓碑，后者绝不靠缺席误删远端歌单。
        pkg.playlists.forEach { register("pl", it.id, it.updatedAtMs) }
        val normalized = markers.mapNotNull { marker ->
            when {
                marker in valid -> marker
                marker in legacyToNew -> legacyToNew[marker]
                else -> null
            }
        }.toSet()
        val ok = prefs(context).edit()
            .putString(
                APPLIED_KEY,
                JSONArray(normalized.sorted()).toString(),
            )
            .commit()
        if (!ok) {
            throw LibrarySyncException("同步标记落盘失败，请重试。")
        }
    }

    private fun prefs(context: Context) =
        context.applicationContext
            .getSharedPreferences("midi_player", Context.MODE_PRIVATE)

    @Synchronized
    fun deviceId(context: Context): String {
        val prefs = prefs(context)
        prefs.getString(DEVICE_KEY, null)?.let { return it }
        val id = UUID.randomUUID().toString()
        // 同步落盘：apply 异步窗口内杀进程会换设备 id，origin 漂移
        prefs.edit().putString(DEVICE_KEY, id).commit()
        return id
    }

    @Synchronized
    fun loadState(context: Context): LibrarySyncPackage {
        val raw = prefs(context).getString(STATE_KEY, null)
        if (raw.isNullOrBlank()) {
            return LibrarySyncPackage(
                exportedAtMs = 0L,
                deviceId = deviceId(context),
            )
        }
        return try {
            // 本机状态用独立上限：超传输包 2MB 不等于损坏，绝不清空墓碑
            val decoded = LibrarySyncCodec.decodeWithReport(
                raw,
                maxBytes = LibrarySyncProtocol.MAX_STATE_BYTES,
            )
            if (decoded.warnings.isNotEmpty()) {
                pendingStateWarning = "本机同步状态读取警告：" +
                    decoded.warnings.joinToString("；")
            }
            decoded.pkg.copy(deviceId = deviceId(context))
        } catch (_: Exception) {
            // 状态损坏：先备份 .bak（同步落盘），再置损坏闸门
            // 并回空状态供只读展示。绝不让空状态进入合并/导出
            // ——墓碑全丢会让已删条目复活、空包覆盖他端。
            // 恢复出口：recoverFromBackup / confirmResetCorruptState。
            CorruptDataBackup.backup(prefs(context), STATE_KEY, raw)
            prefs(context).edit()
                .putBoolean(CORRUPT_GATE_KEY, true)
                .commit()
            pendingStateWarning = "本机同步状态损坏，已备份原文并暂停" +
                "同步（防已删条目复活）；请从备份恢复或确认重置"
            LibrarySyncPackage(
                exportedAtMs = 0L,
                deviceId = deviceId(context),
            )
        }
    }

    /**
     * 同步落盘（commit）：失败抛错让调用方如实报失败，
     * 绝不 apply 异步假装成功导致内存/磁盘静默分叉。
     */
    @Synchronized
    fun saveState(context: Context, pkg: LibrarySyncPackage) {
        // 损坏闸门下拒绝一切状态写入（导出/导入/歌单 CRUD/
        // 收藏标记全经此处）：空状态落盘即墓碑原文被冲掉。
        requireNoCorruptGate(context)
        val encoded = LibrarySyncCodec.encode(pkg)
        if (encoded.toByteArray(Charsets.UTF_8).size >
            LibrarySyncProtocol.MAX_STATE_BYTES
        ) {
            throw LibrarySyncException(
                "同步状态超过本机上限，已拒绝落盘（请清理曲库条目后重试）。",
            )
        }
        val ok = prefs(context).edit()
            .putString(STATE_KEY, encoded)
            .commit()
        if (!ok) {
            throw LibrarySyncException("同步状态落盘失败，请重试。")
        }
    }

    /**
     * 清理过期墓碑（导入/导出时接线，不再是死代码）。
     * 本机 origin 的墓碑豁免：其时间戳可能是条目旧时间+1
     * （见 nextStamp），按时间戳清会把尚未传播的删除提前抹掉；
     * 条目总数封顶（合并时）兜底防无限增长。
     */
    private fun pruneExpiredTombstones(
        pkg: LibrarySyncPackage,
        nowMs: Long,
        device: String,
    ): LibrarySyncPackage {
        val cutoff = nowMs - LibrarySyncProtocol.TOMBSTONE_RETENTION_MS
        fun <T> prune(
            entries: List<T>,
            deleted: (T) -> Boolean,
            updatedAt: (T) -> Long,
            origin: (T) -> String,
        ): List<T> = entries.filter {
            !deleted(it) || updatedAt(it) >= cutoff || origin(it) == device
        }
        return pkg.copy(
            favorites = prune(
                pkg.favorites, { it.deleted },
                { it.updatedAtMs }, { it.originDeviceId },
            ),
            playlists = prune(
                pkg.playlists, { it.deleted },
                { it.updatedAtMs }, { it.originDeviceId },
            ),
            channelTimbres = prune(
                pkg.channelTimbres, { it.deleted },
                { it.updatedAtMs }, { it.originDeviceId },
            ),
            playback = prune(
                pkg.playback, { it.deleted },
                { it.updatedAtMs }, { it.originDeviceId },
            ),
            aliases = prune(
                pkg.aliases, { it.deleted },
                { it.updatedAtMs }, { it.originDeviceId },
            ),
        )
    }

    // -- 本机曲目索引与键消歧（P0 核心） --

    private enum class ResolutionKind {
        MATCHED, FALLBACK, AMBIGUOUS, NAME_CONFLICT, UNMATCHED,
    }

    private data class Resolution(
        val kind: ResolutionKind,
        val localIds: List<String> = emptyList(),
        val canonicalKey: String? = null,
    )

    /**
     * 本机曲库索引：指纹键/指纹哈希/文件名三路查找。
     * 内容相同的多份拷贝同指纹，条目应用到全部拷贝（同一首曲）；
     * 元数据指纹或旧文件名键同名多首则歧义，拒绝自动应用。
     */
    private class SongIndex(val songs: List<Song>) {
        /**
         * 本机 id 统一口径 = 文件名（CoreTrack.id）：Song.id 传
         * 文件名或旧绝对路径都归一化，与 PlaybackMemory/
         * CoreLibrary 内存键对齐，收藏/最近/断点不再串不上。
         */
        fun localIdOf(song: Song): String =
            CoreLibrary.normalizeId(song.id)
                .ifBlank { LibrarySyncKeys.fileNameOf(song) }

        // (曲目, 本机 id, 指纹键) 三元组一次算齐：groupBy
        // 一律走 localIdOf 归一化口径，绝不拿原始 song.id
        // （可能是绝对路径）查 keyByLocalId 再 !! 强解——
        // 传路径 id 时查不到直接 NPE 崩导出/导入。
        private val indexed: List<Triple<Song, String, String>> =
            songs.map { song ->
                Triple(
                    song,
                    localIdOf(song),
                    LibrarySyncKeys.fingerprintKey(song),
                )
            }
        val keyByLocalId: Map<String, String> =
            indexed.associate { it.second to it.third }
        val songById: Map<String, Song> =
            indexed.associate { it.second to it.first }
        private val byKey: Map<String, List<Song>> =
            indexed.groupBy({ it.third }, { it.first })
        private val byFingerprint: Map<String, List<Song>> =
            indexed.groupBy(
                {
                    LibrarySyncKeys.parseSongKey(it.third)
                        ?.fingerprint ?: it.third
                },
                { it.first },
            )
        private val byExactName: Map<String, List<Song>> =
            songs.groupBy { LibrarySyncKeys.fileNameOf(it) }
        private val byNamePart: Map<String, List<Song>> =
            songs.groupBy { LibrarySyncKeys.namePartOf(it) }

        fun resolve(key: String): Resolution {
            val parts = LibrarySyncKeys.parseSongKey(key)
            if (parts == null) {
                // 旧纯文件名键：同名恰一首才迁移+应用，多首拒绝
                val candidates = byExactName[key].orEmpty()
                return when {
                    candidates.size == 1 -> Resolution(
                        ResolutionKind.MATCHED,
                        listOf(localIdOf(candidates[0])),
                        keyByLocalId[localIdOf(candidates[0])],
                    )
                    candidates.size > 1 -> Resolution(
                        ResolutionKind.AMBIGUOUS,
                    )
                    else -> Resolution(ResolutionKind.UNMATCHED)
                }
            }
            val exact = byKey[key].orEmpty()
            if (exact.isNotEmpty()) {
                return if (parts.metaOnly && exact.size > 1) {
                    Resolution(ResolutionKind.AMBIGUOUS)
                } else {
                    Resolution(
                        ResolutionKind.MATCHED,
                        exact.map { localIdOf(it) },
                        key,
                    )
                }
            }
            // 同内容改名：指纹哈希命中即同一首，键规范化为本机键
            val sameContent = byFingerprint[parts.fingerprint].orEmpty()
            if (sameContent.isNotEmpty()) {
                return if (parts.metaOnly && sameContent.size > 1) {
                    Resolution(ResolutionKind.AMBIGUOUS)
                } else {
                    Resolution(
                        ResolutionKind.MATCHED,
                        sameContent.map { localIdOf(it) },
                        keyByLocalId[localIdOf(sameContent[0])],
                    )
                }
            }
            // 指纹不中：文件名唯一且元数据吻合才回退（重编码场景）
            val nameCandidates = byNamePart[parts.fileName].orEmpty()
            val metaMatches = nameCandidates.filter {
                LibrarySyncKeys.metaCompatible(parts, it)
            }
            return when {
                metaMatches.size == 1 -> Resolution(
                    ResolutionKind.FALLBACK,
                    listOf(localIdOf(metaMatches[0])),
                    keyByLocalId[localIdOf(metaMatches[0])],
                )
                metaMatches.size > 1 -> Resolution(
                    ResolutionKind.AMBIGUOUS,
                )
                nameCandidates.isNotEmpty() -> Resolution(
                    ResolutionKind.NAME_CONFLICT,
                )
                else -> Resolution(ResolutionKind.UNMATCHED)
            }
        }
    }

    private data class Canonicalized(
        val pkg: LibrarySyncPackage,
        val keyMap: Map<String, String>,
        val warnings: List<String>,
    )

    /**
     * 把包内可消歧的旧键/回退键迁移为本机指纹键并去重合并；
     * 歧义/冲突/未匹配条目原样保留（绝不猜、绝不丢）。
     */
    private fun canonicalize(
        pkg: LibrarySyncPackage,
        index: SongIndex,
    ): Canonicalized {
        val keyMap = mutableMapOf<String, String>()
        val warnings = mutableListOf<String>()
        fun mapKey(key: String, warnAmbiguous: Boolean): String {
            val resolution = index.resolve(key)
            return when (resolution.kind) {
                ResolutionKind.MATCHED, ResolutionKind.FALLBACK -> {
                    val canonical = resolution.canonicalKey ?: key
                    if (canonical != key) {
                        keyMap[key] = canonical
                        if (resolution.kind == ResolutionKind.FALLBACK) {
                            warnings += "条目按文件名+元数据匹配" +
                                "（内容指纹不同，文件可能被重编码）：" +
                                LibrarySyncKeys.displayLabelOf(key)
                        }
                    }
                    canonical
                }
                ResolutionKind.AMBIGUOUS -> {
                    if (warnAmbiguous) {
                        warnings += "播放列表含同名多首无法消歧的曲目，" +
                            "已保留原键待确认：" +
                            LibrarySyncKeys.displayLabelOf(key)
                    }
                    key
                }
                ResolutionKind.NAME_CONFLICT -> {
                    if (warnAmbiguous) {
                        warnings += "播放列表含同名但指纹不同的曲目，" +
                            "未自动关联：" +
                            LibrarySyncKeys.displayLabelOf(key)
                    }
                    key
                }
                ResolutionKind.UNMATCHED -> key
            }
        }
        val transformed = pkg.copy(
            favorites = pkg.favorites.map {
                it.copy(songKey = mapKey(it.songKey, false))
            },
            playlists = pkg.playlists.map { playlist ->
                playlist.copy(
                    songKeys = playlist.songKeys
                        .map { mapKey(it, true) }
                        .distinct(),
                )
            },
            channelTimbres = pkg.channelTimbres.map {
                it.copy(songKey = mapKey(it.songKey, false))
            },
            playback = pkg.playback.map {
                it.copy(songKey = mapKey(it.songKey, false))
            },
            aliases = pkg.aliases.map {
                it.copy(songKey = mapKey(it.songKey, false))
            },
        )
        // 迁移后可能与既有指纹条目撞键：按合并规则收敛去重
        val deduped = LibrarySyncMerge.merge(
            LibrarySyncPackage(transformed.exportedAtMs, transformed.deviceId),
            transformed,
        )
        return Canonicalized(deduped, keyMap, warnings.distinct())
    }

    /** 键迁移后把已应用标记一并翻译，免得删除传播断链。 */
    private fun translateApplied(
        applied: Set<String>,
        original: LibrarySyncPackage,
        keyMap: Map<String, String>,
    ): MutableSet<String> {
        val result = applied.toMutableSet()
        if (keyMap.isEmpty()) return result
        fun translate(kind: String, key: String, ts: Long) {
            val newKey = keyMap[key] ?: return
            if (isApplied(applied, kind, key, ts)) {
                result += appliedMarker(kind, newKey, ts)
            }
        }
        original.favorites.forEach {
            translate("fav", it.songKey, it.updatedAtMs)
        }
        original.channelTimbres.forEach {
            translate("tim", it.songKey, it.updatedAtMs)
        }
        original.aliases.forEach {
            translate("alias", it.songKey, it.updatedAtMs)
        }
        return result
    }

    /**
     * 对账推断出的变化（取消收藏/清空音色/删歌单/删别名等）
     * 事件时刻未知，只知在条目时间之后、发现时刻 [nowMs] 之前。
     * 盖章公式：max(条目+1, min(now, 条目+保留期))。
     *  - 下限条目+1：保证压过条目本身，删除/变化能传播，
     *    旧包活条目合并时压不过墓碑、不复活；
     *  - 取 now：墓碑时刻贴近真实删除的发现时刻，保留期
     *    按应用/发现时刻起算，pruneExpiredTombstones 不会
     *    因条目时间太旧把刚写的墓碑当过期清掉（旧 +1 盖章
     *    靠本机 origin 豁免才没被清，换机传播后即过期）；
     *  - 上限条目+保留期：条目时间异常久远时不把墓碑盖到
     *    远未来压死对方此后一切新变化，封顶后对方保留期
     *    之后的变化仍能胜出。
     */
    /**
     * 歌单保留键原位合并：[converted] 是 Core 表现状转出的
     * 键（用户顺序为准），[retained] 是 Core 表表示不了、
     * 须保留的既有键。保留键按它在 [existing] 里最近的前
     * 驱已表示键锚定插入（无前驱置队首），不追加队尾——
     * 追加队尾会让每次导出顺序都变、判已变盖新时间戳，
     * 压过对方真实编辑。无重排时结果与 [existing] 逐项
     * 一致，导出判未变、不推进时间戳。
     */
    internal fun mergeRetainedPlaylistKeys(
        existing: List<String>,
        converted: List<String>,
        retained: Set<String>,
    ): List<String> {
        if (retained.isEmpty()) return converted
        val convertedSet = converted.toSet()
        val head = mutableListOf<String>()
        val afterAnchor = mutableMapOf<String, MutableList<String>>()
        var anchor: String? = null
        for (key in existing) {
            when {
                key in convertedSet -> anchor = key
                key in retained -> {
                    val a = anchor
                    if (a == null) {
                        head += key
                    } else {
                        afterAnchor.getOrPut(a) { mutableListOf() } += key
                    }
                }
            }
        }
        val result = mutableListOf<String>()
        result += head
        for (key in converted) {
            result += key
            afterAnchor[key]?.let { result += it }
        }
        // retained 里不在 existing 的（不应发生）兜底不丢
        val existingSet = existing.toSet()
        for (key in retained) {
            if (key !in existingSet && key !in result) result += key
        }
        return result.distinct()
    }

    private fun nextStamp(existingTs: Long, nowMs: Long): Long {
        if (existingTs >= Long.MAX_VALUE - 1) return existingTs
        val floor = existingTs + 1
        val cap = if (existingTs >
            Long.MAX_VALUE - LibrarySyncProtocol.TOMBSTONE_RETENTION_MS
        ) {
            Long.MAX_VALUE
        } else {
            existingTs + LibrarySyncProtocol.TOMBSTONE_RETENTION_MS
        }
        return maxOf(floor, minOf(nowMs, cap))
    }

    // -- 播放列表 CRUD（本体在 CorePlaylistStore，同步状态
    //    存指纹键条目；此处写状态并同步回写 Core 表，
    //    否则导出对账会以 Core 现状为准把改动冲掉） --

    @Synchronized
    fun playlists(context: Context): List<SyncPlaylist> =
        loadState(context).playlists.filter { !it.deleted }
            .sortedBy { it.createdAtMs }

    @Synchronized
    fun upsertPlaylist(
        context: Context,
        id: String?,
        name: String,
        songKeys: List<String>,
    ): SyncPlaylist {
        val now = System.currentTimeMillis()
        val state = loadState(context)
        val existing = state.playlists.firstOrNull { it.id == id }
        if (existing == null &&
            state.playlists.size >= LibrarySyncProtocol.MAX_PLAYLISTS
        ) {
            throw LibrarySyncException("播放列表数量已达上限。")
        }
        val entry = SyncPlaylist(
            id = existing?.id ?: UUID.randomUUID().toString(),
            name = name.trim().ifBlank { "未命名列表" }
                .take(LibrarySyncProtocol.MAX_NAME_CHARS),
            songKeys = songKeys.filter {
                LibrarySyncKeys.isValidSongKey(it)
            }.distinct().take(LibrarySyncProtocol.MAX_PLAYLIST_SONGS),
            createdAtMs = existing?.createdAtMs ?: now,
            updatedAtMs = now,
            deleted = false,
            originDeviceId = deviceId(context),
        )
        saveState(
            context,
            state.copy(
                playlists = state.playlists.filter { it.id != entry.id } +
                    entry,
            ),
        )
        // 回写 Core 表（指纹键 -> 文件名，未匹配保留文件名）
        val store = CorePlaylistStore.getInstance(context)
        store.reload()
        val core = CorePlaylist(
            id = entry.id,
            name = entry.name.take(CorePlaylistStore.MAX_NAME),
            trackIds = entry.songKeys.map {
                LibrarySyncKeys.parseSongKey(it)?.fileName ?: it
            }.distinct().take(CorePlaylistStore.MAX_TRACKS),
            createdAt = entry.createdAtMs / 1000.0,
        )
        val nextCore = store.playlists.value
            .filter { it.id != entry.id } + core
        if (!store.replaceAll(nextCore)) {
            throw LibrarySyncException("歌单回写落盘失败，请重试。")
        }
        val applied = loadApplied(context)
        applied += appliedMarker("pl", entry.id, entry.updatedAtMs)
        saveApplied(
            context, applied,
            loadState(context),
        )
        return entry
    }

    /**
     * 删列表 = 写墓碑（不是抹掉），否则另一台设备会把它同步回来。
     * 本机不存在的 id 也写墓碑：远端副本之后同步进来时能被压住，
     * 不会复活成活列表。
     */
    @Synchronized
    fun deletePlaylist(context: Context, id: String) {
        val state = loadState(context)
        val existing = state.playlists.firstOrNull { it.id == id }
        val now = System.currentTimeMillis()
        val tombstone = existing?.copy(
            songKeys = emptyList(),
            updatedAtMs = now,
            deleted = true,
            originDeviceId = deviceId(context),
        ) ?: SyncPlaylist(
            id = id,
            name = "已删除列表",
            songKeys = emptyList(),
            createdAtMs = now,
            updatedAtMs = now,
            deleted = true,
            originDeviceId = deviceId(context),
        )
        saveState(
            context,
            state.copy(
                playlists = state.playlists.filter { it.id != id } +
                    tombstone,
            ),
        )
        // Core 表同步删除：只写墓碑不删本体，导出对账会
        // 以 Core 现状为准把歌单复活。删失败如实抛错，
        // 不报成功（墓碑已落盘，重试删除幂等）。
        val store = CorePlaylistStore.getInstance(context)
        store.reload()
        if (store.playlists.value.any { it.id == id } &&
            !store.delete(id)
        ) {
            throw LibrarySyncException("歌单本体删除落盘失败，请重试。")
        }
    }

    /**
     * 显式记录收藏变化（UI 接线后调用，时间戳才准；未接线时靠导出对账）。
     * [songKey] 须为指纹键（见 [LibrarySyncKeys.fingerprintKey]）；
     * 传旧纯文件名键只会生成旧键条目，导入端同名多首时将被拒绝。
     */
    @Synchronized
    fun markFavorite(context: Context, songKey: String, favorite: Boolean) {
        if (!LibrarySyncKeys.isValidSongKey(songKey)) return
        val state = loadState(context)
        val entry = SyncFavorite(
            songKey = songKey,
            updatedAtMs = System.currentTimeMillis(),
            deleted = !favorite,
            originDeviceId = deviceId(context),
        )
        val next = state.copy(
            favorites = state.favorites
                .filter { it.songKey != songKey } + entry,
        )
        saveState(context, next)
        val applied = loadApplied(context)
        applied += appliedMarker("fav", songKey, entry.updatedAtMs)
        saveApplied(context, applied, next)
    }

    /** [markFavorite] 的曲目版：自动算指纹键（读文件，须 IO 线程调用）。 */
    @Synchronized
    fun markFavorite(context: Context, song: Song, favorite: Boolean) {
        markFavorite(
            context,
            LibrarySyncKeys.fingerprintKey(song),
            favorite,
        )
    }

    /**
     * 导出：先迁移旧键、再与现有 Store 对账、最后编码。
     * 对账范围：收藏/每轨音色/播放记忆（PlaybackMemory、
     * ChannelTimbreStore）、歌单（CorePlaylistStore 曲目 id
     * 转指纹键并入）、别名（library_aliases 按指纹键并入）。
     * 对账规则（防误判删除）：只有「本机曲库里有这首歌」且
     * 条目已应用过时，缺席才算取消收藏/清空音色/删别名
     * 并写墓碑；歌单同理（已回写过且 Core 缺席才算删）；
     * 孤儿/歧义/未匹配条目原样保留。
     * [songs] 为本机曲库快照（算指纹键读文件，须 IO 线程）。
     */
    @Synchronized
    fun exportPackage(
        context: Context,
        songs: List<Song>,
    ): LibrarySyncPackage {
        requireNoCorruptGate(context)
        // 先从落盘重读：CoreLibrary 刚写的收藏/断点也要进导出，
        // 不能拿 PlaybackMemory 旧缓存对账（会漏导出甚至误判取消）。
        PlaybackMemory.reload(context)
        CoreLibrary.peekInstance()?.reloadMemoryAndAliases()
        val now = System.currentTimeMillis()
        val device = deviceId(context)
        val index = SongIndex(songs)
        val rawState = loadState(context)
        val canonical = canonicalize(rawState, index)
        val state = canonical.pkg
        val knownKeys = index.keyByLocalId.values.toSet()
        val applied = translateApplied(
            loadApplied(context), rawState, canonical.keyMap,
        )

        // 收藏对账（同内容多拷贝任一收藏即该指纹收藏）
        val localFavKeys = PlaybackMemory.favorites.value
            .mapNotNull { index.keyByLocalId[it] }.toSet()
        val favorites = state.favorites.associateBy { it.songKey }
            .toMutableMap()
        for (key in localFavKeys) {
            val existing = favorites[key]
            when {
                existing == null -> favorites[key] =
                    SyncFavorite(key, now, false, device)
                existing.deleted -> favorites[key] = existing.copy(
                    updatedAtMs = nextStamp(existing.updatedAtMs, now),
                    deleted = false,
                    originDeviceId = device,
                )
            }
            favorites[key]?.let {
                applied += appliedMarker("fav", key, it.updatedAtMs)
            }
        }
        // 只有已应用过的收藏在本地缺席才算取消收藏写墓碑；
        // 从未应用的孤儿/歧义条目原样保留，绝不靠导出删远端收藏。
        for ((key, entry) in favorites.toMap()) {
            if (!entry.deleted && key in knownKeys &&
                key !in localFavKeys &&
                isApplied(applied, "fav", key, entry.updatedAtMs)
            ) {
                favorites[key] = entry.copy(
                    updatedAtMs = nextStamp(entry.updatedAtMs, now),
                    deleted = true,
                    originDeviceId = device,
                )
            }
        }

        // 每轨音色对账（直读 channel_timbres_v1 全量，与 DataStores 同键）
        val localTimbres = loadAllChannelTimbres(context, index)
        val timbres = state.channelTimbres.associateBy { it.songKey }
            .toMutableMap()
        for ((key, channels) in localTimbres) {
            val existing = timbres[key]
            // 未完全应用的条目（部分通道音色缺失）：本地与条目
            // 交集一致时保留完整条目，缺失通道不被子集覆盖丢失，
            // 本地多出的通道暂不同步；交集冲突说明用户真改了，
            // 以本地为准覆盖（缺失通道随之放弃，保本地修改优先）。
            val isUnappliedSubset = existing != null &&
                !existing.deleted &&
                !isApplied(applied, "tim", key, existing.updatedAtMs) &&
                channels.all { (ch, id) ->
                    existing.channels[ch] == null ||
                        existing.channels[ch] == id
                }
            if (isUnappliedSubset && existing.channels != channels) {
                continue
            }
            if (existing == null || existing.deleted ||
                existing.channels != channels
            ) {
                timbres[key] = SyncChannelTimbres(
                    key,
                    channels,
                    existing?.let { nextStamp(it.updatedAtMs, now) } ?: now,
                    false,
                    device,
                )
            }
            timbres[key]?.let {
                if (it.channels == channels) {
                    applied += appliedMarker("tim", key, it.updatedAtMs)
                }
            }
        }
        for ((key, entry) in timbres.toMap()) {
            if (!entry.deleted && key in knownKeys &&
                key !in localTimbres &&
                isApplied(applied, "tim", key, entry.updatedAtMs)
            ) {
                timbres[key] = entry.copy(
                    channels = emptyMap(),
                    updatedAtMs = nextStamp(entry.updatedAtMs, now),
                    deleted = true,
                    originDeviceId = device,
                )
            }
        }

        // 播放记忆对账：缺席不算删除（prune 也会造成缺席），只 upsert。
        // 同内容多拷贝聚合：最近播放取最新，断点随最新那份。
        val playback = state.playback.associateBy { it.songKey }
            .toMutableMap()
        val lastPlayed = PlaybackMemory.lastPlayed.value
        val resume = PlaybackMemory.resume.value
        val localPlayback = mutableMapOf<String, Pair<Long, Double>>()
        for (song in songs.sortedBy { index.localIdOf(it) }) {
            val localId = index.localIdOf(song)
            val key = index.keyByLocalId[localId] ?: continue
            val lastMs = ((lastPlayed[localId] ?: 0.0) * 1000).toLong()
            val resumeSec = resume[localId] ?: 0.0
            if (lastMs <= 0L && resumeSec < 3.0) continue
            val current = localPlayback[key]
            if (current == null || lastMs > current.first ||
                (lastMs == current.first && resumeSec > current.second)
            ) {
                localPlayback[key] = lastMs to resumeSec
            }
        }
        for ((key, local) in localPlayback) {
            val (lastMs, resumeSec) = local
            val existing = playback[key]
            // 墓碑已应用但内存 lastPlayed 未刷新（直写落盘、
            // 重启才生效）：旧时刻不许把已删播放记忆复活。
            // 墓碑后真重播或新断点才算新活动。
            if (existing?.deleted == true && resumeSec < 3.0 &&
                lastMs <= existing.updatedAtMs
            ) {
                continue
            }
            val cleanResume = if (resumeSec >= 3.0) resumeSec else 0.0
            val resumeChanged = existing == null ||
                existing.resumeSec != cleanResume
            val changed = existing == null || existing.deleted ||
                existing.lastPlayedAtMs != lastMs || resumeChanged
            if (changed) {
                // 最近播放时刻本身是可信时间戳；断点变化且无播放
                // 时刻可依时才用 now，免得旧设备首次导出靠 now
                // 压过另一台的新记录。
                val stamp = when {
                    resumeChanged && lastMs <= 0L -> now
                    resumeChanged && existing != null &&
                        lastMs <= existing.updatedAtMs ->
                        nextStamp(existing.updatedAtMs, now)
                    else -> maxOf(lastMs, existing?.updatedAtMs ?: lastMs)
                }
                playback[key] = SyncPlayback(
                    songKey = key,
                    lastPlayedAtMs = lastMs,
                    resumeSec = cleanResume,
                    updatedAtMs = stamp,
                    deleted = false,
                    originDeviceId = device,
                )
            }
        }

        // 歌单对账：CorePlaylistStore 本体转指纹键并入状态。
        // 曲目 id 本机有曲 -> 指纹键；本机缺曲（已删/未导入）
        // -> 优先沿用状态条目里同文件名的既有键，没有则退
        // 旧纯文件名键，条目保留不丢（对方同名唯一可认，
        // 本机回写时文件名原样保留、文件回来即恢复）。
        val playlistStore = CorePlaylistStore.getInstance(context)
        playlistStore.reload()
        val corePlaylists = playlistStore.playlists.value
        val playlists = state.playlists.associateBy { it.id }
            .toMutableMap()
        val corePlaylistIds = corePlaylists.map { it.id }.toSet()
        for (core in corePlaylists) {
            val existing = playlists[core.id]
            val convertedKeys = mutableListOf<String>()
            for (trackIdRaw in core.trackIds) {
                val trackId = CoreLibrary.normalizeId(trackIdRaw)
                if (trackId.isBlank()) continue
                val key = index.keyByLocalId[trackId]
                    ?: existing?.songKeys?.firstOrNull { candidate ->
                        (LibrarySyncKeys.parseSongKey(candidate)
                            ?.fileName ?: candidate) == trackId
                    }
                    ?: trackId.takeIf {
                        LibrarySyncKeys.isValidSongKey(it)
                    }
                    ?: continue
                if (key !in convertedKeys) convertedKeys += key
            }
            // 保留无法在本机 Core 表表示的既有键：同名异曲
            // （回写时不进 Core 表）、未匹配/歧义（只剩文件
            // 名、删没删无从判定，保守保留），或超 Core 曲目
            // 上限被截断的部分。截断判定按回写窗口模拟：既有
            // 键按序转文件名（异曲冲突跳过）去重，前
            // MAX_TRACKS 个是 Core 能表示的窗口；窗口内已
            // 匹配却不在 Core 表的键是用户真移除——哪怕歌单
            // 总数超 1000 上限也不保留，删除照常传播（旧版
            // 超上限全保留，删曲永远传不出去）；窗口外才是
            // 被截断、用户没机会删的，保留不丢。
            // 保留键原位合并（锚定前驱），不追加队尾，
            // 无重排时导出判未变、不无故推进时间戳。
            var mergedKeys: List<String> = convertedKeys
            if (existing != null && !existing.deleted) {
                val representable = LinkedHashSet<String>()
                for (key in existing.songKeys) {
                    if (representable.size >=
                        CorePlaylistStore.MAX_TRACKS
                    ) {
                        break
                    }
                    if (index.resolve(key).kind ==
                        ResolutionKind.NAME_CONFLICT
                    ) {
                        continue
                    }
                    representable += LibrarySyncKeys
                        .parseSongKey(key)?.fileName ?: key
                }
                val retained = mutableSetOf<String>()
                for (key in existing.songKeys) {
                    if (key in convertedKeys) continue
                    val kind = index.resolve(key).kind
                    val keep = when (kind) {
                        ResolutionKind.AMBIGUOUS,
                        ResolutionKind.NAME_CONFLICT,
                        ResolutionKind.UNMATCHED -> true
                        ResolutionKind.MATCHED,
                        ResolutionKind.FALLBACK ->
                            (LibrarySyncKeys.parseSongKey(key)
                                ?.fileName ?: key) !in representable
                    }
                    if (keep) retained += key
                }
                mergedKeys = mergeRetainedPlaylistKeys(
                    existing.songKeys, convertedKeys, retained,
                )
            }
            val createdAtMs = (core.createdAt * 1000.0)
                .let {
                    if (it.isFinite()) {
                        it.coerceIn(0.0, 9.0e15)
                    } else {
                        0.0
                    }
                }.roundToLong()
            // Core 歌单名上限 60、协议 512：未改名时沿用
            // 状态里的完整名，不因回写截断把长名改短扩散。
            val name = if (existing != null && !existing.deleted &&
                existing.name.length > core.name.length &&
                existing.name.take(CorePlaylistStore.MAX_NAME) ==
                core.name
            ) {
                existing.name
            } else {
                core.name
            }
            // createdAt 以状态为准（Core 秒级 Double 往返有
            // 舍入）：拿 Core 派生值与状态比会每导出都判已变
            // 盖新时间戳。状态缺失（0）时才用 Core 值补一次。
            val effectiveCreatedAtMs = existing?.createdAtMs
                ?.takeIf { it > 0 } ?: createdAtMs
            val unchanged = existing != null && !existing.deleted &&
                existing.name == name &&
                existing.songKeys == mergedKeys &&
                existing.createdAtMs == effectiveCreatedAtMs
            if (!unchanged) {
                playlists[core.id] = SyncPlaylist(
                    id = core.id,
                    name = name,
                    songKeys = mergedKeys,
                    createdAtMs = effectiveCreatedAtMs,
                    updatedAtMs = existing?.let {
                        nextStamp(it.updatedAtMs, now)
                    } ?: now,
                    deleted = false,
                    originDeviceId = device,
                )
            }
            playlists[core.id]?.let {
                applied += appliedMarker("pl", core.id, it.updatedAtMs)
            }
        }
        // 本地删歌单写墓碑：只有已回写/已对账过的歌单在
        // Core 缺席才算删除；从未回写的远端歌单（旧状态/
        // 超上限未回写）原样保留，绝不靠缺席误删。
        for ((id, entry) in playlists.toMap()) {
            if (!entry.deleted && id !in corePlaylistIds &&
                isApplied(applied, "pl", id, entry.updatedAtMs)
            ) {
                playlists[id] = entry.copy(
                    songKeys = emptyList(),
                    updatedAtMs = nextStamp(entry.updatedAtMs, now),
                    deleted = true,
                    originDeviceId = device,
                )
            }
        }

        // 别名对账：library_aliases 现状按指纹键并入，墓碑
        // 规则同收藏（已应用过 + 本机有曲 + 本地缺席才算
        // 删除）。别名表损坏读不出（null）整段跳过、状态
        // 条目原样保留，绝不误判删光写墓碑。
        val aliases = state.aliases.associateBy { it.songKey }
            .toMutableMap()
        val localAliases = loadLibraryAliasesOrNull(context)
        if (localAliases != null) {
            val localAliasByKey = mutableMapOf<String, String>()
            for ((localId, aliasRaw) in localAliases.entries
                .sortedBy { it.key }
            ) {
                val key = index.keyByLocalId[
                    CoreLibrary.normalizeId(localId),
                ] ?: continue
                val alias = aliasRaw.trim()
                    .take(LibrarySyncProtocol.MAX_NAME_CHARS)
                if (alias.isNotEmpty() && key !in localAliasByKey) {
                    localAliasByKey[key] = alias
                }
            }
            for ((key, alias) in localAliasByKey) {
                val existing = aliases[key]
                if (existing == null || existing.deleted ||
                    existing.alias != alias
                ) {
                    aliases[key] = SyncAlias(
                        songKey = key,
                        alias = alias,
                        updatedAtMs = existing?.let {
                            nextStamp(it.updatedAtMs, now)
                        } ?: now,
                        deleted = false,
                        originDeviceId = device,
                    )
                }
                aliases[key]?.let {
                    applied += appliedMarker(
                        "alias", key, it.updatedAtMs,
                    )
                }
            }
            for ((key, entry) in aliases.toMap()) {
                if (!entry.deleted && key in knownKeys &&
                    key !in localAliasByKey &&
                    isApplied(applied, "alias", key, entry.updatedAtMs)
                ) {
                    aliases[key] = entry.copy(
                        alias = "",
                        updatedAtMs = nextStamp(entry.updatedAtMs, now),
                        deleted = true,
                        originDeviceId = device,
                    )
                }
            }
        }

        // 条目封顶（与 merge 同口径保留最新）：状态落盘后
        // loadState 解码也会截断，提前按时间戳截、不用
        // 数组顺序误截新条目。
        fun <T> capEntries(
            entries: List<T>,
            cap: Int,
            updatedAt: (T) -> Long,
        ): List<T> = if (entries.size <= cap) {
            entries
        } else {
            entries.sortedByDescending(updatedAt).take(cap)
        }

        val pkg = pruneExpiredTombstones(
            LibrarySyncPackage(
                exportedAtMs = now,
                deviceId = device,
                favorites = favorites.values.sortedBy { it.songKey },
                // 歌单封顶优先保留本机 Core 歌单：被截掉的
                // 本机歌单会在导入回写时被当已删抹掉。
                playlists = run {
                    val all = playlists.values.toList()
                    if (all.size <= LibrarySyncProtocol.MAX_PLAYLISTS) {
                        all
                    } else {
                        val coreEntries = all.filter {
                            it.id in corePlaylistIds
                        }
                        val others = all
                            .filter { it.id !in corePlaylistIds }
                            .sortedByDescending { it.updatedAtMs }
                        coreEntries + others.take(
                            (LibrarySyncProtocol.MAX_PLAYLISTS -
                                coreEntries.size).coerceAtLeast(0),
                        )
                    }
                }.sortedBy { it.id },
                channelTimbres = timbres.values.sortedBy { it.songKey },
                playback = playback.values.sortedBy { it.songKey },
                aliases = capEntries(
                    aliases.values.toList(),
                    LibrarySyncProtocol.MAX_ENTRIES,
                ) { it.updatedAtMs }.sortedBy { it.songKey },
            ),
            now,
            device,
        )
        saveState(context, pkg)
        saveApplied(context, applied, pkg)
        return pkg
    }

    /**
     * 导出 JSON：超传输上限直接抛错说明，绝不生成对方导入不了的包
     * （本地状态已保存，不丢数据；清理条目后可再导出）。
     */
    fun exportJson(context: Context, songs: List<Song>): String {
        val pkg = exportPackage(context, songs)
        val encoded = LibrarySyncCodec.encode(pkg)
        if (encoded.toByteArray(Charsets.UTF_8).size >
            LibrarySyncProtocol.MAX_PACKAGE_BYTES
        ) {
            throw LibrarySyncException(
                "同步包超过 2 MB 上限，未生成导出文件" +
                    "（本地状态已保留，请清理旧条目后重试）。",
            )
        }
        return encoded
    }

    /**
     * 导入：解码 -> 本地导出式对账（墓碑先行）-> 合并 ->
     * 键迁移/消歧 -> 先应用到 Store（收藏/音色/播放记忆/
     * 别名/歌单回写 CorePlaylistStore）-> 再落状态（commit）。
     * 先应用后落状态使崩溃窗口可自愈：
     * 状态未推进时重导同一包幂等补齐，导出对账也能从 Store
     * 现状重建条目；反之先落状态崩溃会让状态与 Store 分叉。
     * 应用只动消歧匹配到本机曲目的条目；歧义/冲突/未匹配保留
     * 在状态里并进报告。须 IO 线程（算指纹读文件）。
     */
    @Synchronized
    fun importJson(
        context: Context,
        text: String,
        songs: List<Song>,
        localFontIds: Set<String>,
    ): LibrarySyncReport {
        val decoded = LibrarySyncCodec.decodeWithReport(text)
        return importPackageInternal(
            context, decoded.pkg, songs, localFontIds, decoded.warnings,
        )
    }

    @Synchronized
    fun importPackage(
        context: Context,
        remote: LibrarySyncPackage,
        songs: List<Song>,
        localFontIds: Set<String>,
    ): LibrarySyncReport =
        importPackageInternal(context, remote, songs, localFontIds, emptyList())

    private fun importPackageInternal(
        context: Context,
        remote: LibrarySyncPackage,
        songs: List<Song>,
        localFontIds: Set<String>,
        decodeWarnings: List<String>,
    ): LibrarySyncReport {
        // 损坏闸门：拒绝合并。本地墓碑已随损坏状态不可读，
        // 拿空状态与远端合并会让已删条目全部复活。
        requireNoCorruptGate(context)
        val now = System.currentTimeMillis()
        val device = deviceId(context)
        val index = SongIndex(songs)
        // 导入合并前先导出式对账本地现状（含取消收藏/
        // 清空音色/删歌单/删别名墓碑）再 merge：本地删除
        // 若只活在 Store 现状里、还没导出过，直接拿旧状态
        // 与远端旧包合并，旧包活条目会把已删内容复活并
        // 回写 Store。对账后墓碑盖章贴近发现时刻，旧包
        // 条目时间更早、压不过墓碑。对账失败抛错中止导入，
        // 绝不在未对账的本地状态上合并。
        val local = exportPackage(context, songs)
        val mergedRaw = LibrarySyncMerge.merge(local, remote)
        val canonical = canonicalize(mergedRaw, index)
        val merged = canonical.pkg
        val applied = translateApplied(
            loadApplied(context), mergedRaw, canonical.keyMap,
        )
        val extraWarnings = mutableListOf<String>()
        pendingStateWarning?.let {
            extraWarnings += it
            pendingStateWarning = null
        }
        extraWarnings += decodeWarnings
        extraWarnings += canonical.warnings
        if (merged.favorites.size >= LibrarySyncProtocol.MAX_ENTRIES ||
            merged.channelTimbres.size >= LibrarySyncProtocol.MAX_ENTRIES ||
            merged.playback.size >= LibrarySyncProtocol.MAX_ENTRIES ||
            merged.aliases.size >= LibrarySyncProtocol.MAX_ENTRIES ||
            merged.playlists.size >= LibrarySyncProtocol.MAX_PLAYLISTS
        ) {
            extraWarnings += "同步条目数已达上限，最旧条目可能已被截断"
        }
        if (LibrarySyncCodec.encodedSizeBytes(merged) >
            LibrarySyncProtocol.MAX_PACKAGE_BYTES
        ) {
            extraWarnings += "同步状态已超过 2 MB 导出上限，" +
                "导出将被拒绝（本地条目保留，请清理后重试）"
        }
        val report = applyToStores(
            context, merged, index, localFontIds, applied, extraWarnings,
        )
        // 合并结果已写盘：曲库内存态立即重读，UI 收藏/最近/别名
        // 即时对上，且后续 reload/prune 不会拿旧缓存覆盖写回。
        PlaybackMemory.reload(context)
        CoreLibrary.peekInstance()?.reloadMemoryAndAliases()
        // 过期远端墓碑先应用（删掉本机残留）再清理落盘
        saveState(
            context,
            pruneExpiredTombstones(merged, now, device),
        )
        return report
    }

    private fun loadAllChannelTimbres(
        context: Context,
        index: SongIndex,
    ): Map<String, Map<Int, String>> {
        val raw = prefs(context).getString("channel_timbres_v1", null)
        if (raw.isNullOrBlank()) return emptyMap()
        val root = try {
            JSONObject(raw)
        } catch (_: Exception) {
            return emptyMap() // 损坏备份由 ChannelTimbreStore 负责，这里不抢写
        }
        val result = mutableMapOf<String, MutableMap<Int, String>>()
        // songId 字典序遍历：同内容多拷贝音色不一致时结果确定
        val songIds = mutableListOf<String>()
        for (songId in root.keys()) songIds += songId
        for (songId in songIds.sorted()) {
            // 音色落盘键是旧绝对路径，索引键是文件名：归一化再查。
            val key = index.keyByLocalId[CoreLibrary.normalizeId(songId)]
                ?: continue
            val perSong = root.optJSONObject(songId) ?: continue
            val channels = result.getOrPut(key) { mutableMapOf() }
            for (chKey in perSong.keys()) {
                val channel = chKey.toIntOrNull() ?: continue
                if (channel !in 0..15) continue
                val localId = perSong.optString(chKey)
                if (localId.isNotBlank() && channel !in channels) {
                    channels[channel] =
                        LibrarySyncKeys.portableTimbreId(localId)
                }
            }
        }
        return result.filterValues { it.isNotEmpty() }
    }

    private fun applyToStores(
        context: Context,
        pkg: LibrarySyncPackage,
        index: SongIndex,
        localFontIds: Set<String>,
        applied: MutableSet<String>,
        extraWarnings: List<String>,
    ): LibrarySyncReport {
        val unmatchedSongs = sortedSetOf<String>()
        val unmatchedTimbres = sortedSetOf<String>()
        val warnings = extraWarnings.toMutableList()
        var favoritesApplied = 0
        var timbresApplied = 0
        var playbackApplied = 0

        // 消歧失败统一进冲突报告，绝不猜测落到同名错曲
        fun resolveOrReport(key: String, deleted: Boolean): List<String>? {
            val resolution = index.resolve(key)
            return when (resolution.kind) {
                ResolutionKind.MATCHED, ResolutionKind.FALLBACK ->
                    resolution.localIds
                ResolutionKind.AMBIGUOUS -> {
                    warnings += "同名多首无法消歧，未自动应用：" +
                        LibrarySyncKeys.displayLabelOf(key) +
                        "（条目已保留）"
                    unmatchedSongs += LibrarySyncKeys.displayLabelOf(key)
                    null
                }
                ResolutionKind.NAME_CONFLICT -> {
                    warnings += "同名但内容指纹不同，未自动应用：" +
                        LibrarySyncKeys.displayLabelOf(key) +
                        "（条目已保留）"
                    unmatchedSongs += LibrarySyncKeys.displayLabelOf(key)
                    null
                }
                ResolutionKind.UNMATCHED -> {
                    if (!deleted) {
                        unmatchedSongs +=
                            LibrarySyncKeys.displayLabelOf(key)
                    }
                    null
                }
            }
        }

        // 收藏：经 PlaybackMemory.toggleFavorite 写（内存流 + 落盘一致）
        for (entry in pkg.favorites) {
            val localIds = resolveOrReport(entry.songKey, entry.deleted)
                ?: continue
            val shouldFav = !entry.deleted
            var changed = false
            for (localId in localIds) {
                if (PlaybackMemory.isFavorite(localId) != shouldFav) {
                    PlaybackMemory.toggleFavorite(localId)
                    changed = true
                }
            }
            if (changed) favoritesApplied++
            applied += appliedMarker(
                "fav", entry.songKey, entry.updatedAtMs,
            )
        }

        // 每轨音色：经 ChannelTimbreStore.save；墓碑 = 清空该曲指定。
        // 音色落盘键保旧绝对路径口径，localId（文件名）在此翻译，
        // 否则写出文件名键与既有绝对路径键成双份、导出查不到。
        fun timbreStoreId(localId: String): String =
            index.songById[localId]?.file?.absolutePath ?: localId
        // 自定义库本机缺失的通道：已解析通道合并覆盖到现有指定上，
        // 缺失通道保留本地原指定（绝不子集整表覆盖误删）；
        // 全部通道都缺失时不动现有指定。空通道活条目不清空本机。
        for (entry in pkg.channelTimbres) {
            val localIds = resolveOrReport(entry.songKey, entry.deleted)
                ?: continue
            if (entry.deleted) {
                var changed = false
                for (localId in localIds) {
                    val storeId = timbreStoreId(localId)
                    if (ChannelTimbreStore.load(context, storeId)
                        .isNotEmpty()
                    ) {
                        if (!ChannelTimbreStore.save(
                                context, storeId, emptyMap(),
                            )
                        ) {
                            throw LibrarySyncException(
                                "音色落盘失败，请重试导入。",
                            )
                        }
                        changed = true
                    }
                }
                if (changed) timbresApplied++
                applied += appliedMarker(
                    "tim", entry.songKey, entry.updatedAtMs,
                )
                continue
            }
            if (entry.channels.isEmpty()) {
                warnings += "音色条目通道为空，未应用（不清空本机指定）：" +
                    LibrarySyncKeys.displayLabelOf(entry.songKey)
                continue
            }
            val resolved = mutableMapOf<Int, String>()
            var missing = 0
            for ((channel, portableId) in entry.channels) {
                val localTimbre = LibrarySyncKeys
                    .localTimbreId(portableId, localFontIds)
                if (localTimbre == null) {
                    missing++
                    unmatchedTimbres += portableId
                } else {
                    resolved[channel] = localTimbre
                }
            }
            if (resolved.isEmpty() && missing > 0) continue
            var changed = false
            for (localId in localIds) {
                val storeId = timbreStoreId(localId)
                val existingLocal =
                    ChannelTimbreStore.load(context, storeId)
                val target = if (missing == 0) {
                    resolved
                } else {
                    existingLocal + resolved
                }
                if (existingLocal != target) {
                    if (!ChannelTimbreStore.save(
                            context, storeId, target,
                        )
                    ) {
                        throw LibrarySyncException(
                            "音色落盘失败，请重试导入。",
                        )
                    }
                    changed = true
                }
            }
            if (changed) timbresApplied++
            // 部分通道音色缺失时不记已应用，导出保留完整条目
            if (missing == 0) {
                applied += appliedMarker(
                    "tim", entry.songKey, entry.updatedAtMs,
                )
            }
        }

        // 播放记忆：断点经 saveResume（<3s 自动清，墓碑同理），
        // 最近播放经 setLastPlayed——都走 PlaybackMemory 内存流+
        // 落盘，即时生效，不再直写 prefs 键等重启。
        // 本机活动更新时绝不回退断点/最近播放（整条 LWW 的兜底）。
        for (entry in pkg.playback) {
            val localIds = resolveOrReport(entry.songKey, entry.deleted)
                ?: continue
            var changed = false
            for (localId in localIds) {
                val localLastMs =
                    ((PlaybackMemory.lastPlayed.value[localId] ?: 0.0) *
                        1000).toLong()
                if (entry.deleted) {
                    // 本机在墓碑之后又播放过：不删新活动
                    if (localLastMs > entry.updatedAtMs) continue
                    val hadResume = PlaybackMemory.resume.value
                        .containsKey(localId)
                    PlaybackMemory.saveResume(localId, 0.0, 0.0)
                    if (localLastMs > 0L) {
                        PlaybackMemory.setLastPlayed(localId, 0.0)
                        changed = true
                    } else if (hadResume) {
                        changed = true
                    }
                    continue
                }
                if (localLastMs > entry.lastPlayedAtMs &&
                    localLastMs > entry.updatedAtMs
                ) {
                    // 本机最近播放更新：断点与时刻都不回退
                    continue
                }
                val cleanResume =
                    if (entry.resumeSec >= 3.0) entry.resumeSec else 0.0
                if ((PlaybackMemory.resume.value[localId] ?: 0.0) !=
                    cleanResume
                ) {
                    changed = true
                }
                val duration = index.songById[localId]?.duration ?: 0.0
                PlaybackMemory.saveResume(
                    localId, entry.resumeSec, duration,
                )
                if (entry.lastPlayedAtMs > localLastMs) {
                    PlaybackMemory.setLastPlayed(
                        localId, entry.lastPlayedAtMs / 1000.0,
                    )
                    changed = true
                }
            }
            if (changed) playbackApplied++
        }

        // 别名：批量写 library_aliases（墓碑 = 清除别名）；
        // 非墓碑空别名绝不清本地别名（decode 已拒绝，
        // 此处防绕过 decode 的构造包）。落盘失败抛错、
        // 状态不推进，重导同一包幂等补齐。
        var aliasesApplied = 0
        val currentAliases = loadLibraryAliases(context)
        val aliasUpdates = mutableMapOf<String, String?>()
        val aliasAppliedEntries = mutableListOf<SyncAlias>()
        for (entry in pkg.aliases) {
            val localIds = resolveOrReport(entry.songKey, entry.deleted)
                ?: continue
            val cleaned = entry.alias.trim()
                .take(LibrarySyncProtocol.MAX_NAME_CHARS)
            if (!entry.deleted && cleaned.isEmpty()) continue
            var changed = false
            for (localId in localIds) {
                val target = if (entry.deleted) null else cleaned
                if (currentAliases[localId] != target) changed = true
                aliasUpdates[localId] = target
            }
            if (changed) aliasesApplied++
            aliasAppliedEntries += entry
        }
        if (!applyLibraryAliases(context, aliasUpdates)) {
            throw LibrarySyncException("别名落盘失败，请重试导入。")
        }
        for (entry in aliasAppliedEntries) {
            applied += appliedMarker(
                "alias", entry.songKey, entry.updatedAtMs,
            )
        }

        // 歌单回写 CorePlaylistStore：指纹键 -> 本地文件名；
        // 未匹配/歧义保留文件名条目（文件回来即恢复，展示
        // 层明示缺失）；同名异曲冲突不进 Core 表（文件名会
        // 串认到本地错曲），条目保留在同步状态、导出对账
        // 时原样保留不丢。墓碑歌单不回写 = 本地删除。
        val playlistStore = CorePlaylistStore.getInstance(context)
        playlistStore.reload()
        val alivePlaylists = pkg.playlists.filter { !it.deleted }
            .sortedWith(
                compareBy<SyncPlaylist> { it.createdAtMs }
                    .thenBy { it.id },
            )
        val syncedCorePlaylists = mutableListOf<CorePlaylist>()
        var playlistOverflow = 0
        for (entry in alivePlaylists) {
            val trackIds = mutableListOf<String>()
            for (key in entry.songKeys) {
                val resolution = index.resolve(key)
                val localId = when (resolution.kind) {
                    ResolutionKind.MATCHED,
                    ResolutionKind.FALLBACK ->
                        resolution.localIds.firstOrNull()
                    ResolutionKind.AMBIGUOUS,
                    ResolutionKind.UNMATCHED -> {
                        if (resolution.kind ==
                            ResolutionKind.UNMATCHED
                        ) {
                            unmatchedSongs +=
                                LibrarySyncKeys.displayLabelOf(key)
                        }
                        LibrarySyncKeys.parseSongKey(key)?.fileName
                            ?: key
                    }
                    ResolutionKind.NAME_CONFLICT -> {
                        unmatchedSongs +=
                            LibrarySyncKeys.displayLabelOf(key)
                        null
                    }
                }
                val normalized = localId
                    ?.let { CoreLibrary.normalizeId(it) }
                    ?.takeIf { it.isNotBlank() }
                if (normalized != null && normalized !in trackIds) {
                    trackIds.add(normalized)
                }
            }
            if (trackIds.size > CorePlaylistStore.MAX_TRACKS) {
                warnings += "歌单「${entry.name.take(30)}」曲目超过" +
                    "本机上限 ${CorePlaylistStore.MAX_TRACKS} 首，" +
                    "超出部分保留在同步状态、未回写本机"
            }
            syncedCorePlaylists += CorePlaylist(
                id = entry.id,
                name = entry.name.trim()
                    .take(CorePlaylistStore.MAX_NAME)
                    .ifBlank { "未命名歌单" },
                trackIds = trackIds.take(CorePlaylistStore.MAX_TRACKS),
                createdAt = entry.createdAtMs / 1000.0,
            )
        }
        // 本机现有但合并包里没有的歌单（封顶截断/导入期间
        // 新建）保留不抹：下次导出对账会重新并入同步。
        val pkgPlaylistIds = pkg.playlists.map { it.id }.toSet()
        val preservedLocal = playlistStore.playlists.value
            .filter { it.id !in pkgPlaylistIds }
        val finalCorePlaylists = (preservedLocal +
            syncedCorePlaylists)
            .distinctBy { it.id }
            .take(CorePlaylistStore.MAX_PLAYLISTS)
        playlistOverflow = preservedLocal.size +
            syncedCorePlaylists.size - finalCorePlaylists.size
        if (playlistOverflow > 0) {
            warnings += "歌单数超过本机上限 " +
                "${CorePlaylistStore.MAX_PLAYLISTS} 个，" +
                "$playlistOverflow 个未回写本机" +
                "（条目已保留在同步状态）"
        }
        if (!playlistStore.replaceAll(finalCorePlaylists)) {
            throw LibrarySyncException("歌单回写落盘失败，请重试导入。")
        }
        // 只给真正回写进 Core 的歌单（及墓碑）记已应用：
        // 超上限未回写的若记标记，导出对账会误判本地
        // 删除写墓碑、把远端歌单删掉。
        val writtenPlaylistIds = finalCorePlaylists
            .map { it.id }.toSet()
        for (entry in pkg.playlists) {
            if (entry.deleted || entry.id in writtenPlaylistIds) {
                applied += appliedMarker(
                    "pl", entry.id, entry.updatedAtMs,
                )
            }
        }

        saveApplied(context, applied, pkg)
        return LibrarySyncReport(
            favoritesApplied = favoritesApplied,
            playlistsAlive = pkg.playlists.count { !it.deleted },
            timbresApplied = timbresApplied,
            playbackApplied = playbackApplied,
            aliasesApplied = aliasesApplied,
            unmatchedSongKeys = unmatchedSongs.toList(),
            unmatchedTimbreIds = unmatchedTimbres.toList(),
            warnings = warnings.distinct(),
        )
    }
}

// ---------------------------------------------------------------------------
// 06 Supabase REST 骨架（可选；无密钥不启用，绝不默认联网）
// ---------------------------------------------------------------------------

/**
 * 无账号云同步骨架：用户自备 Supabase 项目 + 自选同步码。
 * 服务端只需一张表（建表 SQL 见汇报/注释）：
 *   create table library_sync_packages (
 *     sync_code text primary key,
 *     package jsonb not null,
 *     updated_at timestamptz not null default now());
 *
 * ⚠️ 启用前必修（当前 cloudEnabled=false、无调用方，属潜伏问题，
 * 本批只做低风险加固，绝不假装修好）：
 *  1. 无 CAS/ETag：整行 upsert 覆盖，并发同步后推覆盖先推，
 *     删除可复活、收藏可丢失。须加版本列条件更新+冲突重试。
 *  2. 行键是同步码的无盐 SHA-256：同步码即 bearer 能力，
 *     泄露/弱码可被离线爆破后读写整行。须改慢哈希/加盐或
 *     真账号鉴权；本批仅提高同步码熵门槛（见 isEnabled）。
 *  3. 包体明文 JSON 上云，无端到端加密：服务端/anon key
 *     持有者可见收藏/播放记录。须客户端加密后再上传。
 *  4. RLS 策略不在代码内：若放行 anon 读整表，可枚举全部
 *     行键与包内容。启用时须随代码附建表+RLS 并实测。
 * 本批已加固：baseUrl 主机白名单（仅 *.supabase.co/.in，
 * 防 anon key 发往任意主机）、响应流式限长（防 OOM）、
 * 禁重定向、推送前查包大小、同步码熵校验。
 * 自托管 Supabase（自定义域名）暂不支持，启用云同步时再议。
 */
data class SupabaseSyncConfig(
    val baseUrl: String = "",
    val anonKey: String = "",
    val syncCode: String = "",
) {
    /**
     * 校验并规范化项目地址：仅 https + Supabase 官方域名，
     * 无 userinfo/query/fragment/自定义路径/非标准端口。
     * 不合格返回 null（anon key 绝不发往未校验主机）。
     */
    fun validatedBaseUrl(): String? {
        val uri = try {
            URI(baseUrl.trim())
        } catch (_: Exception) {
            return null
        }
        if (uri.scheme != "https") return null
        val host = uri.host?.lowercase() ?: return null
        if (!host.endsWith(".supabase.co") &&
            !host.endsWith(".supabase.in")
        ) {
            return null
        }
        if (uri.userInfo != null || uri.query != null ||
            uri.fragment != null
        ) {
            return null
        }
        val path = uri.path.orEmpty()
        if (path.isNotEmpty() && path != "/") return null
        if (uri.port != -1 && uri.port != 443) return null
        return "https://$host"
    }

    /** 同步码熵门槛：长且字符类多样，纯数字串不通过。 */
    private fun syncCodeStrongEnough(): Boolean {
        val code = syncCode
        if (code.any { it.isWhitespace() || it.isISOControl() }) {
            return false
        }
        var classes = 0
        if (code.any { it.isLowerCase() }) classes++
        if (code.any { it.isUpperCase() }) classes++
        if (code.any { it.isDigit() }) classes++
        if (code.any { !it.isLetterOrDigit() }) classes++
        return (code.length >= 16 && classes >= 3) ||
            (code.length >= 24 && classes >= 2)
    }

    val isEnabled: Boolean
        get() = validatedBaseUrl() != null &&
            anonKey.matches(Regex("^[A-Za-z0-9._-]{20,}$")) &&
            syncCodeStrongEnough()
}

object SupabaseLibrarySync {

    /** 响应体上限：包上限 + JSON 包装/转义余量，流式读取边读边查。 */
    private const val MAX_RESPONSE_BYTES =
        LibrarySyncProtocol.MAX_PACKAGE_BYTES + 1024 * 1024
    private const val MAX_ERROR_BYTES = 64 * 1024

    private fun rowKey(syncCode: String): String =
        MessageDigest.getInstance("SHA-256")
            .digest(syncCode.toByteArray(Charsets.UTF_8))
            .joinToString("") { "%02x".format(it) }

    private fun endpoint(config: SupabaseSyncConfig): String =
        (config.validatedBaseUrl()
            ?: throw LibrarySyncException("云同步项目地址不合法。")) +
            "/rest/v1/library_sync_packages"

    /** 拉远端包；远端无此行返回 null；未启用直接抛错（不静默联网）。 */
    suspend fun pull(config: SupabaseSyncConfig): LibrarySyncPackage? {
        requireEnabled(config)
        val query = "?sync_code=eq." +
            URLEncoder.encode(rowKey(config.syncCode), "UTF-8") +
            "&select=package"
        val body = request(config, "GET", endpoint(config) + query, null)
        val rows = try {
            JSONArray(body)
        } catch (_: Exception) {
            throw LibrarySyncException("云端同步包格式不正确。")
        }
        if (rows.length() == 0) return null
        val pkgJson = rows.optJSONObject(0)?.optJSONObject("package")
            ?: throw LibrarySyncException("云端同步包格式不正确。")
        return LibrarySyncCodec.decode(pkgJson.toString())
    }

    /**
     * 推本地包（upsert 覆盖整行；合并在客户端 pull 后做）。
     * ⚠️ 无 CAS：并发覆盖问题未修，启用前必修（见文件头骨架注释）。
     */
    suspend fun push(config: SupabaseSyncConfig, pkg: LibrarySyncPackage) {
        requireEnabled(config)
        val encoded = LibrarySyncCodec.encode(pkg)
        if (encoded.toByteArray(Charsets.UTF_8).size >
            LibrarySyncProtocol.MAX_PACKAGE_BYTES
        ) {
            throw LibrarySyncException(
                "同步包超过 2 MB 上限，未推送（请清理旧条目后重试）。",
            )
        }
        val payload = JSONArray().put(
            JSONObject()
                .put("sync_code", rowKey(config.syncCode))
                .put("package", JSONObject(encoded)),
        ).toString()
        request(
            config, "POST", endpoint(config), payload,
            extraHeaders = mapOf(
                "Prefer" to "resolution=merge-duplicates,return=minimal",
            ),
        )
    }

    /**
     * 一次完整云同步：导出对账 -> 拉远端 -> 合并应用 -> 回推合并结果。
     * 任一步失败抛 LibrarySyncException，本地状态不回滚已合并部分
     * （合并本身幂等，重试即可）。
     * ⚠️ pull 与 push 之间无并发控制，启用前必修 CAS（见上）。
     */
    suspend fun syncOnce(
        context: Context,
        config: SupabaseSyncConfig,
        songs: List<Song>,
        localFontIds: Set<String>,
    ): LibrarySyncReport {
        requireEnabled(config)
        val local = LibrarySyncStore.exportPackage(context, songs)
        val remote = pull(config)
        val report = if (remote == null) {
            LibrarySyncReport(
                playlistsAlive = local.playlists.count { !it.deleted },
            )
        } else {
            LibrarySyncStore.importPackage(
                context, remote, songs, localFontIds,
            )
        }
        push(config, LibrarySyncStore.loadState(context))
        return report
    }

    private fun requireEnabled(config: SupabaseSyncConfig) {
        if (!config.isEnabled) {
            throw LibrarySyncException(
                "云同步未启用：需填写 Supabase https 项目地址、" +
                    "anon key 与足够强的同步码" +
                    "（至少 16 位且含大小写/数字/符号中三类）。",
            )
        }
    }

    /** 流式限长读响应：超限立即抛错，绝不全量读入后才查大小。 */
    private fun readLimited(
        stream: java.io.InputStream?,
        maxBytes: Int,
    ): String {
        if (stream == null) return ""
        val out = ByteArrayOutputStream()
        stream.buffered().use { input ->
            val buffer = ByteArray(32 * 1024)
            var total = 0
            while (true) {
                val read = input.read(buffer)
                if (read < 0) break
                total += read
                if (total > maxBytes) {
                    throw LibrarySyncException(
                        "云同步响应过大，已中止读取。",
                    )
                }
                out.write(buffer, 0, read)
            }
        }
        return out.toString(Charsets.UTF_8.name())
    }

    private suspend fun request(
        config: SupabaseSyncConfig,
        method: String,
        url: String,
        body: String?,
        extraHeaders: Map<String, String> = emptyMap(),
    ): String = withContext(Dispatchers.IO) {
        val connection = URL(url).openConnection() as HttpURLConnection
        try {
            connection.requestMethod = method
            connection.connectTimeout = 15_000
            connection.readTimeout = 30_000
            // 禁重定向：防被带到未校验主机（anon key 不外泄）
            connection.instanceFollowRedirects = false
            connection.setRequestProperty("apikey", config.anonKey)
            connection.setRequestProperty(
                "Authorization", "Bearer ${config.anonKey}",
            )
            connection.setRequestProperty("Content-Type", "application/json")
            extraHeaders.forEach { (k, v) ->
                connection.setRequestProperty(k, v)
            }
            if (body != null) {
                connection.doOutput = true
                connection.outputStream.use {
                    it.write(body.toByteArray(Charsets.UTF_8))
                }
            }
            val code = connection.responseCode
            if (code in 200..299) {
                readLimited(connection.inputStream, MAX_RESPONSE_BYTES)
            } else {
                // 错误体只限长读弃，不回显服务端原文到 UI
                runCatching {
                    readLimited(connection.errorStream, MAX_ERROR_BYTES)
                }
                throw LibrarySyncException(
                    "云同步请求失败（HTTP $code），请检查项目地址、" +
                        "anon key 与表权限。",
                )
            }
        } finally {
            connection.disconnect()
        }
    }
}

// ---------------------------------------------------------------------------
// 07 玻璃卡 UI（编号模块 / 黑白灰玻璃；只回调，接线由调用方决定）
// ---------------------------------------------------------------------------

/**
 * 同步面板卡：01 导出同步包 / 02 导入合并 / 03 云端同步（可选）。
 * [cloudEnabled] 为 false 时 03 置灰并说明未配置，不假装可用。
 * [busy] 为 true 时三行全禁用，防连点并发触发导入/导出。
 * 文件选择/分享/落盘由调用方在回调里接现有 FilePicker/分享流。
 */
@Composable
fun LibrarySyncCard(
    statusText: String,
    cloudEnabled: Boolean,
    onExport: () -> Unit,
    onImport: () -> Unit,
    onCloudSync: () -> Unit,
    modifier: Modifier = Modifier,
    busy: Boolean = false,
) {
    Column(
        modifier = modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(26.dp))
            .background(Win.CardFill)
            .border(
                1.dp,
                Brush.verticalGradient(
                    listOf(Win.GlassHighlight, Win.Border),
                ),
                RoundedCornerShape(26.dp),
            )
            .padding(16.dp),
    ) {
        Text(
            "曲库同步",
            color = Win.TextMain,
            fontSize = 16.sp,
            fontWeight = FontWeight.SemiBold,
        )
        Spacer(Modifier.height(4.dp))
        Text(
            "无账号：同步包文件双端互导，或自备云端。收藏、播放列表、" +
                "每轨音色与播放记忆按时间合并，删除也会同步。",
            color = Win.TextDim,
            fontSize = 12.sp,
        )
        Spacer(Modifier.height(12.dp))
        LibrarySyncModuleRow(
            number = "01",
            title = "导出同步包",
            subtitle = "生成 JSON 文件，传到另一台设备导入",
            enabled = !busy,
            onClick = onExport,
        )
        Spacer(Modifier.height(8.dp))
        LibrarySyncModuleRow(
            number = "02",
            title = "导入并合并",
            subtitle = "新者胜、删除墓碑生效，不覆盖较新的本机数据",
            enabled = !busy,
            onClick = onImport,
        )
        Spacer(Modifier.height(8.dp))
        LibrarySyncModuleRow(
            number = "03",
            title = "云端同步（可选）",
            subtitle = if (cloudEnabled) {
                "拉取合并后回推"
            } else {
                "未配置 Supabase 地址/密钥/同步码，不联网"
            },
            enabled = cloudEnabled && !busy,
            onClick = onCloudSync,
        )
        if (statusText.isNotBlank()) {
            Spacer(Modifier.height(12.dp))
            Text(statusText, color = Win.TextDim, fontSize = 12.sp)
        }
    }
}

@Composable
private fun LibrarySyncModuleRow(
    number: String,
    title: String,
    subtitle: String,
    enabled: Boolean,
    onClick: () -> Unit,
) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(14.dp))
            .background(Win.GlassFill)
            .border(1.dp, Win.Border, RoundedCornerShape(14.dp))
            .clickable(enabled = enabled, onClick = onClick)
            .padding(horizontal = 12.dp, vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(
            number,
            color = if (enabled) Win.TextMain else Win.TextDisabled,
            fontSize = 13.sp,
            fontWeight = FontWeight.SemiBold,
        )
        Spacer(Modifier.width(12.dp))
        Column(Modifier.weight(1f)) {
            Text(
                title,
                color = if (enabled) Win.TextMain else Win.TextDisabled,
                fontSize = 14.sp,
                fontWeight = FontWeight.Medium,
            )
            Text(subtitle, color = Win.TextDim, fontSize = 11.sp)
        }
        Text(
            "›",
            color = if (enabled) Win.TextDim else Win.TextDisabled,
            fontSize = 18.sp,
        )
    }
}

/** 建议的导出文件名（调用方落盘/分享时用）。 */
fun librarySyncFileName(nowMs: Long = System.currentTimeMillis()): String {
    val stamp = java.text.SimpleDateFormat(
        "yyyyMMdd-HHmmss", java.util.Locale.US,
    ).format(java.util.Date(nowMs))
    return "mc-library-sync-$stamp.json"
}

/**
 * 从文件读同步包文本：流式限长读（不先全量读入再查大小，
 * 特殊文件/竞态下也守得住上限），UTF-8 严格解码。
 */
fun readLibrarySyncFile(file: File): String {
    val maxBytes = LibrarySyncProtocol.MAX_PACKAGE_BYTES
    val out = ByteArrayOutputStream()
    file.inputStream().buffered().use { input ->
        val buffer = ByteArray(32 * 1024)
        var total = 0
        while (true) {
            val read = input.read(buffer)
            if (read < 0) break
            total += read
            if (total > maxBytes) {
                throw LibrarySyncException(
                    "同步包超过 2 MB 上限，已拒绝导入。",
                )
            }
            out.write(buffer, 0, read)
        }
    }
    return try {
        Charsets.UTF_8.newDecoder()
            .onMalformedInput(java.nio.charset.CodingErrorAction.REPORT)
            .onUnmappableCharacter(
                java.nio.charset.CodingErrorAction.REPORT,
            )
            .decode(java.nio.ByteBuffer.wrap(out.toByteArray()))
            .toString()
    } catch (_: Exception) {
        throw LibrarySyncException("同步包不是有效的 UTF-8 文本。")
    }
}
