package ci.kz.kotiya.midiplayer.core2

import android.content.Context
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import org.json.JSONArray
import org.json.JSONObject
import java.util.UUID

/**
 * 用户歌单（27.1 新功能）：id/名称/曲目 id 有序列表/创建时间。
 * 持久化 SharedPreferences `playlists_v1`（JSON 数组），
 * 与 iOS `playlists.v1` 同字段口径（id/name/trackIDs/createdAt 秒）。
 * 曲目被删后 id 保留在歌单里，展示层过滤不存在的曲并明示，
 * 不静默改写用户歌单。
 */
data class CorePlaylist(
    val id: String,
    val name: String,
    val trackIds: List<String>,
    val createdAt: Double,
)

/** 智能列表种类：由曲库状态实时派生，不落盘。 */
enum class CoreSmartList(val label: String) {
    RECENT("最近播放"),
    FAVORITES("收藏"),
    NEVER_PLAYED("从未播放"),
    LONGEST("最长曲目"),
    MOST_NOTES("音符最多"),
}

class CorePlaylistStore(context: Context) {
    private val prefs = context.applicationContext
        .getSharedPreferences(PREFS, Context.MODE_PRIVATE)
    private val _playlists =
        MutableStateFlow<List<CorePlaylist>>(emptyList())
    val playlists: StateFlow<List<CorePlaylist>> =
        _playlists.asStateFlow()

    init {
        _playlists.value = load()
    }

    private fun load(): List<CorePlaylist> {
        val raw = prefs.getString(KEY, null) ?: return emptyList()
        return try {
            val arr = JSONArray(raw)
            buildList {
                for (i in 0 until arr.length()) {
                    val o = arr.optJSONObject(i) ?: continue
                    val id = o.optString("id").takeIf { it.isNotBlank() }
                        ?: continue
                    val name = o.optString("name").trim()
                        .take(MAX_NAME).ifBlank { "未命名歌单" }
                    val idsArr = o.optJSONArray("trackIDs")
                    val ids = buildList {
                        if (idsArr != null) {
                            for (j in 0 until idsArr.length()) {
                                idsArr.optString(j)
                                    .takeIf { it.isNotBlank() }
                                    ?.let { add(it) }
                            }
                        }
                    }.distinct().take(MAX_TRACKS)
                    add(
                        CorePlaylist(
                            id = id,
                            name = name,
                            trackIds = ids,
                            createdAt = o.optDouble("createdAt", 0.0),
                        ),
                    )
                }
            }.take(MAX_PLAYLISTS)
        } catch (_: Exception) {
            // 损坏数据不锁死：备份原文后回空，歌单可重建
            prefs.edit().putString(KEY + "_corrupt_backup", raw)
                .remove(KEY).apply()
            emptyList()
        }
    }

    private fun save() {
        val arr = JSONArray()
        for (p in _playlists.value) {
            arr.put(
                JSONObject()
                    .put("id", p.id)
                    .put("name", p.name)
                    .put("trackIDs", JSONArray(p.trackIds))
                    .put("createdAt", p.createdAt),
            )
        }
        prefs.edit().putString(KEY, arr.toString()).apply()
    }

    @Synchronized
    fun create(name: String): CorePlaylist? {
        if (_playlists.value.size >= MAX_PLAYLISTS) return null
        val clean = name.trim().take(MAX_NAME)
            .ifBlank { "我的歌单 ${_playlists.value.size + 1}" }
        val playlist = CorePlaylist(
            id = UUID.randomUUID().toString(),
            name = clean,
            trackIds = emptyList(),
            createdAt = System.currentTimeMillis() / 1000.0,
        )
        _playlists.value = _playlists.value + playlist
        save()
        return playlist
    }

    @Synchronized
    fun rename(id: String, name: String): Boolean {
        val clean = name.trim().take(MAX_NAME)
        if (clean.isBlank()) return false
        if (_playlists.value.none { it.id == id }) return false
        _playlists.value = _playlists.value.map {
            if (it.id == id) it.copy(name = clean) else it
        }
        save()
        return true
    }

    @Synchronized
    fun delete(id: String): Boolean {
        val next = _playlists.value.filter { it.id != id }
        if (next.size == _playlists.value.size) return false
        _playlists.value = next
        save()
        return true
    }

    /** 加入曲目（已在歌单内不重复）；返回是否真的加入。 */
    @Synchronized
    fun addTrack(playlistId: String, trackId: String): Boolean {
        val target = _playlists.value.firstOrNull { it.id == playlistId }
            ?: return false
        if (trackId in target.trackIds ||
            target.trackIds.size >= MAX_TRACKS
        ) {
            return false
        }
        _playlists.value = _playlists.value.map {
            if (it.id == playlistId) {
                it.copy(trackIds = it.trackIds + trackId)
            } else {
                it
            }
        }
        save()
        return true
    }

    @Synchronized
    fun removeTrack(playlistId: String, trackId: String): Boolean {
        val target = _playlists.value.firstOrNull { it.id == playlistId }
            ?: return false
        if (trackId !in target.trackIds) return false
        _playlists.value = _playlists.value.map {
            if (it.id == playlistId) {
                it.copy(trackIds = it.trackIds - trackId)
            } else {
                it
            }
        }
        save()
        return true
    }

    /** 歌单内移动（上移/下移按钮与拖拽共用）。 */
    @Synchronized
    fun moveTrack(playlistId: String, from: Int, to: Int): Boolean {
        val target = _playlists.value.firstOrNull { it.id == playlistId }
            ?: return false
        if (from !in target.trackIds.indices ||
            to !in target.trackIds.indices || from == to
        ) {
            return false
        }
        val ids = target.trackIds.toMutableList()
        ids.add(to, ids.removeAt(from))
        _playlists.value = _playlists.value.map {
            if (it.id == playlistId) it.copy(trackIds = ids) else it
        }
        save()
        return true
    }

    /** 解析歌单曲目（保序，缺失曲目跳过并计数明示）。 */
    fun resolve(
        playlist: CorePlaylist,
        tracks: List<CoreTrack>,
    ): Pair<List<CoreTrack>, Int> {
        val byId = tracks.associateBy { it.id }
        val resolved = playlist.trackIds.mapNotNull { byId[it] }
        return resolved to (playlist.trackIds.size - resolved.size)
    }

    companion object {
        private const val PREFS = "playlists_v1"
        private const val KEY = "playlists"
        const val MAX_PLAYLISTS = 100
        const val MAX_TRACKS = 1000
        const val MAX_NAME = 60

        /** 智能列表实时派生（最近/收藏走 CoreLibrary 记忆）。 */
        fun smartTracks(
            kind: CoreSmartList,
            tracks: List<CoreTrack>,
            favorites: Set<String>,
            lastPlayed: Map<String, Double>,
            limit: Int = 50,
        ): List<CoreTrack> = when (kind) {
            CoreSmartList.RECENT -> tracks
                .filter { it.id in lastPlayed }
                .sortedByDescending { lastPlayed[it.id] ?: 0.0 }
            CoreSmartList.FAVORITES -> tracks
                .filter { it.id in favorites }
                .sortedByDescending { lastPlayed[it.id] ?: 0.0 }
            CoreSmartList.NEVER_PLAYED -> tracks
                .filter { it.id !in lastPlayed }
            CoreSmartList.LONGEST -> tracks
                .sortedByDescending { it.duration }
            CoreSmartList.MOST_NOTES -> tracks
                .sortedByDescending { it.noteCount }
        }.take(limit.coerceIn(1, 500))
    }
}
