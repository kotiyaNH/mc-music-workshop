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
import java.io.File
import java.net.HttpURLConnection
import java.net.URL
import java.net.URLEncoder
import java.security.MessageDigest
import java.util.UUID
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject

/**
 * 曲库云同步（无账号方案，双端同协议，iOS 见 LibrarySync.swift）。
 *
 * 01 协议模型：同步包 JSON，收藏 / 播放列表 / 每轨音色 / 播放记忆。
 * 02 本地状态：墓碑与播放列表只存本文件的状态键，不改现有 Store。
 * 03 导出对账：把 PlaybackMemory / ChannelTimbreStore 现状并入状态。
 * 04 导入合并：逐条「时间戳新者胜」，删除靠墓碑传播，不靠缺席推断。
 * 05 落盘应用：合并结果写回现有 Store（匹配到本地曲目的部分）。
 * 06 Supabase 骨架：可选 REST 同步，无配置（无密钥）绝不启用、不联网。
 * 07 玻璃卡 UI：编号模块、黑白灰玻璃，只回调不自作主张接线。
 *
 * 跨端键（关键）：现有 Song.id / 收藏 / 音色键都是本机绝对路径，
 * 双端互不可认。同步包一律用可移植键：
 *  - 曲目 songKey = 文件名（如 "夜曲.mid"）；同名不同曲会串，
 *    这是无内容哈希模型下的已知取舍，导入报告会列未匹配项。
 *  - 音色：noteblock / builtin-* 原样（安卓 "builtin" 与 iOS
 *    "builtin-generaluser-gs" 互译）；自定义库统一 "file:<文件名>.sf2"
 *    （安卓本地 "custom:<文件名>"，iOS 本地为绝对路径）。
 * 本机没有的曲目/音色条目保留在同步状态里（孤儿条目），
 * 之后导入同名文件再导出/导入即可生效，绝不因缺席被删。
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

data class LibrarySyncPackage(
    val exportedAtMs: Long,
    val deviceId: String,
    val favorites: List<SyncFavorite> = emptyList(),
    val playlists: List<SyncPlaylist> = emptyList(),
    val channelTimbres: List<SyncChannelTimbres> = emptyList(),
    val playback: List<SyncPlayback> = emptyList(),
)

/** 导入/合并结果报告：UI 必须把未匹配与警告如实给用户看。 */
data class LibrarySyncReport(
    val favoritesApplied: Int = 0,
    val playlistsAlive: Int = 0,
    val timbresApplied: Int = 0,
    val playbackApplied: Int = 0,
    /** 本机曲库里没有同名文件的 songKey（条目已保留，未丢弃）。 */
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
    /** 本机 songId（绝对路径）-> songKey（文件名）。 */
    fun songKeyOf(songId: String): String =
        songId.substringAfterLast('/').substringAfterLast('\\')

    fun isValidSongKey(key: String): Boolean =
        key.isNotBlank() &&
            key.length <= LibrarySyncProtocol.MAX_NAME_CHARS &&
            '/' !in key && '\\' !in key && key != "." && key != ".."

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

    fun isValidTimbreId(id: String): Boolean =
        id.isNotBlank() && id.length <= LibrarySyncProtocol.MAX_NAME_CHARS &&
            (id == NOTEBLOCK_TIMBRE_ID || id.startsWith("builtin-") ||
                (id.startsWith("file:") &&
                    isValidSongKey(id.removePrefix("file:"))))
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
        return root.toString(2)
    }

    /**
     * 解析并清洗外部同步包：schema/版本不对、超大小直接拒绝；
     * 单条坏数据跳过（不整包陪葬）；未来时间戳钳到 [nowMs]+5 分钟，
     * 防某台设备时钟跑飞后靠未来时间戳永久压过所有合并。
     */
    fun decode(text: String, nowMs: Long = System.currentTimeMillis()):
        LibrarySyncPackage {
        if (text.toByteArray(Charsets.UTF_8).size >
            LibrarySyncProtocol.MAX_PACKAGE_BYTES
        ) {
            throw LibrarySyncException("同步包超过 2 MB 上限，已拒绝导入。")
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

        val favorites = mutableListOf<SyncFavorite>()
        val favArray = root.optJSONArray("favorites")
        if (favArray != null) {
            for (i in 0 until minOf(
                favArray.length(), LibrarySyncProtocol.MAX_ENTRIES,
            )) {
                val obj = favArray.optJSONObject(i) ?: continue
                val key = obj.optString("songKey")
                if (!LibrarySyncKeys.isValidSongKey(key)) continue
                favorites += SyncFavorite(
                    songKey = key,
                    updatedAtMs = clampTs(obj.optLong("updatedAtMs")),
                    deleted = obj.optBoolean("deleted"),
                    originDeviceId = obj.optString("originDeviceId")
                        .take(LibrarySyncProtocol.MAX_NAME_CHARS),
                )
            }
        }
        val playlists = mutableListOf<SyncPlaylist>()
        val plArray = root.optJSONArray("playlists")
        if (plArray != null) {
            for (i in 0 until minOf(
                plArray.length(), LibrarySyncProtocol.MAX_PLAYLISTS,
            )) {
                val obj = plArray.optJSONObject(i) ?: continue
                val id = obj.optString("id")
                if (id.isBlank() ||
                    id.length > LibrarySyncProtocol.MAX_NAME_CHARS
                ) {
                    continue
                }
                val keys = mutableListOf<String>()
                val keyArray = obj.optJSONArray("songKeys")
                if (keyArray != null) {
                    for (j in 0 until minOf(
                        keyArray.length(),
                        LibrarySyncProtocol.MAX_PLAYLIST_SONGS,
                    )) {
                        val key = keyArray.optString(j)
                        if (LibrarySyncKeys.isValidSongKey(key) &&
                            key !in keys
                        ) {
                            keys += key
                        }
                    }
                }
                playlists += SyncPlaylist(
                    id = id,
                    name = obj.optString("name", "未命名列表")
                        .ifBlank { "未命名列表" }
                        .take(LibrarySyncProtocol.MAX_NAME_CHARS),
                    songKeys = keys,
                    createdAtMs = clampTs(obj.optLong("createdAtMs")),
                    updatedAtMs = clampTs(obj.optLong("updatedAtMs")),
                    deleted = obj.optBoolean("deleted"),
                    originDeviceId = obj.optString("originDeviceId")
                        .take(LibrarySyncProtocol.MAX_NAME_CHARS),
                )
            }
        }
        val timbres = mutableListOf<SyncChannelTimbres>()
        val timArray = root.optJSONArray("channelTimbres")
        if (timArray != null) {
            for (i in 0 until minOf(
                timArray.length(), LibrarySyncProtocol.MAX_ENTRIES,
            )) {
                val obj = timArray.optJSONObject(i) ?: continue
                val key = obj.optString("songKey")
                if (!LibrarySyncKeys.isValidSongKey(key)) continue
                val channels = mutableMapOf<Int, String>()
                val chObj = obj.optJSONObject("channels")
                if (chObj != null) {
                    for (chKey in chObj.keys()) {
                        val channel = chKey.toIntOrNull() ?: continue
                        if (channel !in 0..15) continue
                        val timbreId = chObj.optString(chKey)
                        if (LibrarySyncKeys.isValidTimbreId(timbreId)) {
                            channels[channel] = timbreId
                        }
                    }
                }
                timbres += SyncChannelTimbres(
                    songKey = key,
                    channels = channels,
                    updatedAtMs = clampTs(obj.optLong("updatedAtMs")),
                    deleted = obj.optBoolean("deleted"),
                    originDeviceId = obj.optString("originDeviceId")
                        .take(LibrarySyncProtocol.MAX_NAME_CHARS),
                )
            }
        }
        val playback = mutableListOf<SyncPlayback>()
        val pbArray = root.optJSONArray("playback")
        if (pbArray != null) {
            for (i in 0 until minOf(
                pbArray.length(), LibrarySyncProtocol.MAX_ENTRIES,
            )) {
                val obj = pbArray.optJSONObject(i) ?: continue
                val key = obj.optString("songKey")
                if (!LibrarySyncKeys.isValidSongKey(key)) continue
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
                    originDeviceId = obj.optString("originDeviceId")
                        .take(LibrarySyncProtocol.MAX_NAME_CHARS),
                )
            }
        }
        return LibrarySyncPackage(
            exportedAtMs = clampTs(root.optLong("exportedAtMs")),
            deviceId = root.optString("deviceId")
                .take(LibrarySyncProtocol.MAX_NAME_CHARS),
            favorites = favorites,
            playlists = playlists,
            channelTimbres = timbres,
            playback = playback,
        )
    }
}

// ---------------------------------------------------------------------------
// 04 合并策略（纯函数，双端逐条一致；可单测）
// ---------------------------------------------------------------------------

object LibrarySyncMerge {

    /**
     * 胜负判定：updatedAtMs 大者胜；同刻墓碑胜存活（删除不被
     * 同刻的旧快照复活）；再同则 originDeviceId 字典序大者胜，
     * 保证双端对同一对条目得出同一结论（收敛）。
     */
    private fun <T> pick(
        local: T?,
        remote: T,
        updatedAt: (T) -> Long,
        deleted: (T) -> Boolean,
        origin: (T) -> String,
    ): T {
        if (local == null) return remote
        val localTs = updatedAt(local)
        val remoteTs = updatedAt(remote)
        if (remoteTs != localTs) return if (remoteTs > localTs) remote else local
        if (deleted(remote) != deleted(local)) {
            return if (deleted(remote)) remote else local
        }
        return if (origin(remote) > origin(local)) remote else local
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
            )
        }
        val playlists = local.playlists.associateBy { it.id }.toMutableMap()
        remote.playlists.forEach { entry ->
            playlists[entry.id] = pick(
                playlists[entry.id], entry,
                { it.updatedAtMs }, { it.deleted }, { it.originDeviceId },
            )
        }
        val timbres = local.channelTimbres.associateBy { it.songKey }
            .toMutableMap()
        remote.channelTimbres.forEach { entry ->
            timbres[entry.songKey] = pick(
                timbres[entry.songKey], entry,
                { it.updatedAtMs }, { it.deleted }, { it.originDeviceId },
            )
        }
        val playback = local.playback.associateBy { it.songKey }
            .toMutableMap()
        remote.playback.forEach { entry ->
            playback[entry.songKey] = pick(
                playback[entry.songKey], entry,
                { it.updatedAtMs }, { it.deleted }, { it.originDeviceId },
            )
        }
        return LibrarySyncPackage(
            exportedAtMs = maxOf(local.exportedAtMs, remote.exportedAtMs),
            deviceId = local.deviceId,
            favorites = favorites.values.sortedBy { it.songKey },
            playlists = playlists.values.sortedBy { it.id },
            channelTimbres = timbres.values.sortedBy { it.songKey },
            playback = playback.values.sortedBy { it.songKey },
        )
    }

    /** 清理过期墓碑（默认不自动调用；清后旧设备可能复活已删条目）。 */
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
     * 已应用标记（只存本机、不进同步包）：区分「孤儿条目从未
     * 应用到本机」与「已应用后用户本地取消/清空」。前者导出
     * 对账绝不能误判删除写墓碑（同名曲后导入时条目要能生效），
     * 后者才靠墓碑传播删除。标记 = 类型|songKey|updatedAtMs。
     */
    private const val APPLIED_KEY = "library_sync_applied_v1"

    private fun appliedMarker(
        kind: String,
        songKey: String,
        updatedAtMs: Long,
    ): String = "$kind|$songKey|$updatedAtMs"

    private fun loadApplied(context: Context): MutableSet<String> {
        val raw = prefs(context).getString(APPLIED_KEY, null)
        if (raw.isNullOrBlank()) return mutableSetOf()
        return try {
            val array = JSONArray(raw)
            (0 until array.length())
                .mapNotNull { array.optString(it).takeIf { v -> v.isNotEmpty() } }
                .toMutableSet()
        } catch (_: Exception) {
            mutableSetOf()
        }
    }

    /** 落盘并按当前包条目修剪，标记不无限增长。 */
    private fun saveApplied(
        context: Context,
        markers: Set<String>,
        pkg: LibrarySyncPackage,
    ) {
        val valid = mutableSetOf<String>()
        pkg.favorites.forEach {
            valid += appliedMarker("fav", it.songKey, it.updatedAtMs)
        }
        pkg.channelTimbres.forEach {
            valid += appliedMarker("tim", it.songKey, it.updatedAtMs)
        }
        prefs(context).edit()
            .putString(
                APPLIED_KEY,
                JSONArray(markers.intersect(valid).sorted()).toString(),
            )
            .apply()
    }

    private fun prefs(context: Context) =
        context.applicationContext
            .getSharedPreferences("midi_player", Context.MODE_PRIVATE)

    @Synchronized
    fun deviceId(context: Context): String {
        val prefs = prefs(context)
        prefs.getString(DEVICE_KEY, null)?.let { return it }
        val id = UUID.randomUUID().toString()
        prefs.edit().putString(DEVICE_KEY, id).apply()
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
            LibrarySyncCodec.decode(raw)
                .copy(deviceId = deviceId(context))
        } catch (_: Exception) {
            // 状态损坏：先备份 .bak 再回空状态，不无声冲掉墓碑原文
            CorruptDataBackup.backup(prefs(context), STATE_KEY, raw)
            LibrarySyncPackage(
                exportedAtMs = 0L,
                deviceId = deviceId(context),
            )
        }
    }

    @Synchronized
    fun saveState(context: Context, pkg: LibrarySyncPackage) {
        prefs(context).edit()
            .putString(STATE_KEY, LibrarySyncCodec.encode(pkg))
            .apply()
    }

    // -- 播放列表 CRUD（现有模型无播放列表，列表只活在同步状态里） --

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
        val entry = SyncPlaylist(
            id = existing?.id ?: UUID.randomUUID().toString(),
            name = name.trim().ifBlank { "未命名列表" }
                .take(LibrarySyncProtocol.MAX_NAME_CHARS),
            songKeys = songKeys.filter {
                LibrarySyncKeys.isValidSongKey(it)
            }.distinct(),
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
        return entry
    }

    /** 删列表 = 写墓碑（不是抹掉），否则另一台设备会把它同步回来。 */
    @Synchronized
    fun deletePlaylist(context: Context, id: String) {
        val state = loadState(context)
        val existing = state.playlists.firstOrNull { it.id == id } ?: return
        val tombstone = existing.copy(
            songKeys = emptyList(),
            updatedAtMs = System.currentTimeMillis(),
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
    }

    /** 显式记录收藏变化（UI 接线后调用，时间戳才准；未接线时靠导出对账）。 */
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

    /**
     * 导出：先与现有 Store 对账再编码。
     * 对账规则（防误判删除）：只有「本机曲库里有这首歌」时，
     * 缺席才算取消收藏/清空音色并写墓碑；孤儿条目原样保留。
     * [songs] 为本机曲库快照；[localFontIds] 本机音色库 id 集合
     * （导出侧只用于校验，音色条目本身按可移植 id 写出）。
     */
    @Synchronized
    fun exportPackage(
        context: Context,
        songs: List<Song>,
    ): LibrarySyncPackage {
        PlaybackMemory.init(context)
        val now = System.currentTimeMillis()
        val device = deviceId(context)
        val state = loadState(context)
        val knownKeys = songs.map { LibrarySyncKeys.songKeyOf(it.id) }.toSet()
        val keyByLocalId = songs.associate {
            it.id to LibrarySyncKeys.songKeyOf(it.id)
        }

        val applied = loadApplied(context)
        // 收藏对账
        val localFavKeys = PlaybackMemory.favorites.value
            .mapNotNull { keyByLocalId[it] }.toSet()
        val favorites = state.favorites.associateBy { it.songKey }
            .toMutableMap()
        for (key in localFavKeys) {
            val existing = favorites[key]
            if (existing == null || existing.deleted) {
                favorites[key] = SyncFavorite(key, now, false, device)
            }
            favorites[key]?.let {
                applied += appliedMarker("fav", key, it.updatedAtMs)
            }
        }
        // 只有已应用过的收藏在本地缺席才算取消收藏写墓碑；
        // 从未应用的孤儿条目原样保留，绝不靠导出删远端收藏。
        for ((key, entry) in favorites.toMap()) {
            if (!entry.deleted && key in knownKeys &&
                key !in localFavKeys &&
                appliedMarker("fav", key, entry.updatedAtMs) in applied
            ) {
                favorites[key] = entry.copy(
                    updatedAtMs = now,
                    deleted = true,
                    originDeviceId = device,
                )
            }
        }

        // 每轨音色对账（直读 channel_timbres_v1 全量，与 DataStores 同键）
        val localTimbres = loadAllChannelTimbres(context, keyByLocalId)
        val timbres = state.channelTimbres.associateBy { it.songKey }
            .toMutableMap()
        for ((key, channels) in localTimbres) {
            val existing = timbres[key]
            // 未完全应用的条目（部分通道音色缺失，只应用了
            // 子集）：本地子集与条目一致时保留完整条目，
            // 缺失通道不被子集覆盖丢失。
            val isUnappliedSubset = existing != null &&
                !existing.deleted &&
                appliedMarker("tim", key, existing.updatedAtMs) !in applied &&
                channels.all { (ch, id) -> existing.channels[ch] == id }
            if (isUnappliedSubset) continue
            if (existing == null || existing.deleted ||
                existing.channels != channels
            ) {
                timbres[key] = SyncChannelTimbres(
                    key, channels, now, false, device,
                )
            }
            timbres[key]?.let {
                applied += appliedMarker("tim", key, it.updatedAtMs)
            }
        }
        for ((key, entry) in timbres.toMap()) {
            if (!entry.deleted && key in knownKeys &&
                key !in localTimbres &&
                appliedMarker("tim", key, entry.updatedAtMs) in applied
            ) {
                timbres[key] = entry.copy(
                    channels = emptyMap(),
                    updatedAtMs = now,
                    deleted = true,
                    originDeviceId = device,
                )
            }
        }

        // 播放记忆对账：缺席不算删除（prune 也会造成缺席），只 upsert。
        val playback = state.playback.associateBy { it.songKey }
            .toMutableMap()
        val lastPlayed = PlaybackMemory.lastPlayed.value
        val resume = PlaybackMemory.resume.value
        for (song in songs) {
            val key = LibrarySyncKeys.songKeyOf(song.id)
            val lastMs = ((lastPlayed[song.id] ?: 0.0) * 1000).toLong()
            val resumeSec = resume[song.id] ?: 0.0
            if (lastMs <= 0L && resumeSec < 3.0) continue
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
                // 最近播放时刻本身是可信时间戳；只有断点变化才用 now，
                // 免得旧设备首次导出靠 now 压过另一台的新记录。
                val stamp = if (resumeChanged && existing != null) {
                    now
                } else {
                    maxOf(lastMs, existing?.updatedAtMs ?: lastMs)
                }
                playback[key] = SyncPlayback(
                    songKey = key,
                    lastPlayedAtMs = lastMs,
                    resumeSec = cleanResume,
                    updatedAtMs = stamp.coerceAtMost(now),
                    deleted = false,
                    originDeviceId = device,
                )
            }
        }

        val pkg = LibrarySyncPackage(
            exportedAtMs = now,
            deviceId = device,
            favorites = favorites.values.sortedBy { it.songKey },
            playlists = state.playlists.sortedBy { it.id },
            channelTimbres = timbres.values.sortedBy { it.songKey },
            playback = playback.values.sortedBy { it.songKey },
        )
        saveState(context, pkg)
        saveApplied(context, applied, pkg)
        return pkg
    }

    fun exportJson(context: Context, songs: List<Song>): String =
        LibrarySyncCodec.encode(exportPackage(context, songs))

    /**
     * 导入：解码 -> 与本地状态合并 -> 落状态 -> 应用到现有 Store。
     * 应用只动匹配到本机曲目的条目；未匹配的保留在状态里并进报告。
     */
    @Synchronized
    fun importJson(
        context: Context,
        text: String,
        songs: List<Song>,
        localFontIds: Set<String>,
    ): LibrarySyncReport {
        val remote = LibrarySyncCodec.decode(text)
        return importPackage(context, remote, songs, localFontIds)
    }

    @Synchronized
    fun importPackage(
        context: Context,
        remote: LibrarySyncPackage,
        songs: List<Song>,
        localFontIds: Set<String>,
    ): LibrarySyncReport {
        PlaybackMemory.init(context)
        val merged = LibrarySyncMerge.merge(loadState(context), remote)
        saveState(context, merged)
        return applyToStores(context, merged, songs, localFontIds)
    }

    private fun loadAllChannelTimbres(
        context: Context,
        keyByLocalId: Map<String, String>,
    ): Map<String, Map<Int, String>> {
        val raw = prefs(context).getString("channel_timbres_v1", null)
        if (raw.isNullOrBlank()) return emptyMap()
        val root = try {
            JSONObject(raw)
        } catch (_: Exception) {
            return emptyMap() // 损坏备份由 ChannelTimbreStore 负责，这里不抢写
        }
        val result = mutableMapOf<String, Map<Int, String>>()
        for (songId in root.keys()) {
            val key = keyByLocalId[songId] ?: continue
            val perSong = root.optJSONObject(songId) ?: continue
            val channels = mutableMapOf<Int, String>()
            for (chKey in perSong.keys()) {
                val channel = chKey.toIntOrNull() ?: continue
                if (channel !in 0..15) continue
                val localId = perSong.optString(chKey)
                if (localId.isNotBlank()) {
                    channels[channel] =
                        LibrarySyncKeys.portableTimbreId(localId)
                }
            }
            if (channels.isNotEmpty()) result[key] = channels
        }
        return result
    }

    private fun applyToStores(
        context: Context,
        pkg: LibrarySyncPackage,
        songs: List<Song>,
        localFontIds: Set<String>,
    ): LibrarySyncReport {
        val localIdByKey = songs.associate {
            LibrarySyncKeys.songKeyOf(it.id) to it.id
        }
        val applied = loadApplied(context)
        val unmatchedSongs = sortedSetOf<String>()
        val unmatchedTimbres = sortedSetOf<String>()
        val warnings = mutableListOf<String>()
        var favoritesApplied = 0
        var timbresApplied = 0
        var playbackApplied = 0

        // 收藏：经 PlaybackMemory.toggleFavorite 写（内存流 + 落盘一致）
        for (entry in pkg.favorites) {
            val localId = localIdByKey[entry.songKey]
            if (localId == null) {
                if (!entry.deleted) unmatchedSongs += entry.songKey
                continue
            }
            val shouldFav = !entry.deleted
            if (PlaybackMemory.isFavorite(localId) != shouldFav) {
                PlaybackMemory.toggleFavorite(localId)
                favoritesApplied++
            }
            applied += appliedMarker(
                "fav", entry.songKey, entry.updatedAtMs,
            )
        }

        // 每轨音色：经 ChannelTimbreStore.save；墓碑 = 清空该曲指定。
        // 自定义库本机缺失的通道不写（保留状态条目），其余通道照常应用；
        // 全部通道都缺失时不动现有指定，避免把本地指定误清。
        for (entry in pkg.channelTimbres) {
            val localId = localIdByKey[entry.songKey]
            if (localId == null) {
                if (!entry.deleted) unmatchedSongs += entry.songKey
                continue
            }
            if (entry.deleted) {
                if (ChannelTimbreStore.load(context, localId).isNotEmpty()) {
                    ChannelTimbreStore.save(context, localId, emptyMap())
                    timbresApplied++
                }
                applied += appliedMarker(
                    "tim", entry.songKey, entry.updatedAtMs,
                )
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
            if (ChannelTimbreStore.load(context, localId) != resolved) {
                ChannelTimbreStore.save(context, localId, resolved)
                timbresApplied++
            }
            // 部分通道音色缺失时不记已应用，导出保留完整条目
            if (missing == 0) {
                applied += appliedMarker(
                    "tim", entry.songKey, entry.updatedAtMs,
                )
            }
        }

        // 播放记忆：断点经 saveResume（<3s 自动清，墓碑同理）；
        // 最近播放无批量 setter，直写 playback_memory 键落盘——
        // 内存 StateFlow 不刷新，重启后生效（报告里明说，不假装即时）。
        val memoryPrefs = context.applicationContext
            .getSharedPreferences("playback_memory", Context.MODE_PRIVATE)
        val lastPlayedJson = try {
            JSONObject(memoryPrefs.getString("lastPlayedSongs", null) ?: "{}")
        } catch (_: Exception) {
            JSONObject()
        }
        var lastPlayedDirty = false
        for (entry in pkg.playback) {
            val localId = localIdByKey[entry.songKey]
            if (localId == null) {
                if (!entry.deleted) unmatchedSongs += entry.songKey
                continue
            }
            if (entry.deleted) {
                val hadResume = PlaybackMemory.resume.value
                    .containsKey(localId)
                PlaybackMemory.saveResume(localId, 0.0, 0.0)
                if (lastPlayedJson.has(localId)) {
                    lastPlayedJson.remove(localId)
                    lastPlayedDirty = true
                    playbackApplied++
                } else if (hadResume) {
                    playbackApplied++
                }
                continue
            }
            // 只数真变化：重复导入同一包不虚报应用条数
            var changed = false
            val cleanResume =
                if (entry.resumeSec >= 3.0) entry.resumeSec else 0.0
            if ((PlaybackMemory.resume.value[localId] ?: 0.0) !=
                cleanResume
            ) {
                changed = true
            }
            PlaybackMemory.saveResume(localId, entry.resumeSec, 0.0)
            if (entry.lastPlayedAtMs > 0) {
                val seconds = entry.lastPlayedAtMs / 1000.0
                if (lastPlayedJson.optDouble(localId, 0.0) != seconds) {
                    lastPlayedJson.put(localId, seconds)
                    lastPlayedDirty = true
                    changed = true
                }
            }
            if (changed) playbackApplied++
        }
        if (lastPlayedDirty) {
            memoryPrefs.edit()
                .putString("lastPlayedSongs", lastPlayedJson.toString())
                .apply()
            warnings += "最近播放已落盘，重启 App 后在「最近」里生效" +
                "（现有 PlaybackMemory 无批量写入接口）。"
        }

        saveApplied(context, applied, pkg)
        return LibrarySyncReport(
            favoritesApplied = favoritesApplied,
            playlistsAlive = pkg.playlists.count { !it.deleted },
            timbresApplied = timbresApplied,
            playbackApplied = playbackApplied,
            unmatchedSongKeys = unmatchedSongs.toList(),
            unmatchedTimbreIds = unmatchedTimbres.toList(),
            warnings = warnings,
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
 * 同步码只以 SHA-256 哈希作行键上传，原文不出设备；
 * 但 anon key + 同步码哈希的持有者可读写该行——RLS 必须只放行
 * 本表且同步码要够长（建议 16+ 位随机串），这不是账号级安全。
 */
data class SupabaseSyncConfig(
    val baseUrl: String = "",
    val anonKey: String = "",
    val syncCode: String = "",
) {
    val isEnabled: Boolean
        get() = baseUrl.startsWith("https://") &&
            anonKey.isNotBlank() && syncCode.length >= 12
}

object SupabaseLibrarySync {

    private fun rowKey(syncCode: String): String =
        MessageDigest.getInstance("SHA-256")
            .digest(syncCode.toByteArray(Charsets.UTF_8))
            .joinToString("") { "%02x".format(it) }

    private fun endpoint(config: SupabaseSyncConfig): String =
        config.baseUrl.trimEnd('/') + "/rest/v1/library_sync_packages"

    /** 拉远端包；远端无此行返回 null；未启用直接抛错（不静默联网）。 */
    suspend fun pull(config: SupabaseSyncConfig): LibrarySyncPackage? {
        requireEnabled(config)
        val query = "?sync_code=eq." +
            URLEncoder.encode(rowKey(config.syncCode), "UTF-8") +
            "&select=package"
        val body = request(config, "GET", endpoint(config) + query, null)
        val rows = JSONArray(body)
        if (rows.length() == 0) return null
        val pkgJson = rows.optJSONObject(0)?.optJSONObject("package")
            ?: throw LibrarySyncException("云端同步包格式不正确。")
        return LibrarySyncCodec.decode(pkgJson.toString())
    }

    /** 推本地包（upsert 覆盖整行；合并在客户端 pull 后做，不靠服务端）。 */
    suspend fun push(config: SupabaseSyncConfig, pkg: LibrarySyncPackage) {
        requireEnabled(config)
        val payload = JSONArray().put(
            JSONObject()
                .put("sync_code", rowKey(config.syncCode))
                .put("package", JSONObject(LibrarySyncCodec.encode(pkg))),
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
                "云同步未启用：需填写 https 项目地址、anon key 与" +
                    "至少 12 位同步码。",
            )
        }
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
            val stream = if (code in 200..299) {
                connection.inputStream
            } else {
                connection.errorStream
            }
            val text = stream?.bufferedReader(Charsets.UTF_8)
                ?.use { it.readText() } ?: ""
            if (code !in 200..299) {
                throw LibrarySyncException(
                    "云同步请求失败（HTTP $code），请检查项目地址、" +
                        "anon key 与表权限。",
                )
            }
            text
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
            enabled = true,
            onClick = onExport,
        )
        Spacer(Modifier.height(8.dp))
        LibrarySyncModuleRow(
            number = "02",
            title = "导入并合并",
            subtitle = "新者胜、删除墓碑生效，不覆盖较新的本机数据",
            enabled = true,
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
            enabled = cloudEnabled,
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

/** 从文件读同步包文本（大小上限在 decode 里再查一遍）。 */
fun readLibrarySyncFile(file: File): String {
    if (file.length() > LibrarySyncProtocol.MAX_PACKAGE_BYTES) {
        throw LibrarySyncException("同步包超过 2 MB 上限，已拒绝导入。")
    }
    return file.readText(Charsets.UTF_8)
}
