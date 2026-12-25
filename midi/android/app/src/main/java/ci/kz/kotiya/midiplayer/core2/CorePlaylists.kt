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
 *
 * 全 App 单例共享一份状态（同 CoreLibrary 口径）：无论哪处
 * `CorePlaylistStore(context)` 构造，读写的都是同一 StateFlow，
 * 同步导入回写后 UI 立即看到，不再各实例一份旧缓存互相覆盖。
 * 关键写一律 commit 同步落盘，失败回滚内存态并如实返回失败，
 * 绝不 apply 异步假装成功（杀进程丢写会让同步对账误判删除）。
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
    private val _playlists = sharedState().playlists
    val playlists: StateFlow<List<CorePlaylist>> =
        _playlists.asStateFlow()

    init {
        // 只首个实例做初始加载，后续构造只是同一状态的门面；
        // 外部直写落盘后靠 reload() 显式重读，不靠新实例。
        if (sharedState().initialized.compareAndSet(false, true)) {
            _playlists.value = load()
        }
    }

    /** trackId 归一化：绝对/相对路径都只取文件名段（同 CoreLibrary）。 */
    private fun normalizeTrackId(id: String): String =
        id.trim().substringAfterLast('/').substringAfterLast('\\')

    /** 归一化 + 去空白 + 去重 + 封顶，load/写入口统一口径。 */
    private fun normalizeTrackIds(ids: List<String>): List<String> =
        ids.map { normalizeTrackId(it) }
            .filter { it.isNotBlank() }
            .distinct()
            .take(MAX_TRACKS)

    /** 原文备份（不覆盖已有不同备份）；true = 已安全备份。 */
    private fun backupRaw(backupKey: String, raw: String): Boolean {
        val existing = prefs.getString(backupKey, null)
        if (existing == raw) return true
        val target = if (existing == null) {
            backupKey
        } else {
            var candidate = "$backupKey.${System.currentTimeMillis()}"
            var counter = 2
            while (prefs.contains(candidate) &&
                prefs.getString(candidate, null) != raw
            ) {
                candidate =
                    "$backupKey.${System.currentTimeMillis()}-$counter"
                counter++
            }
            if (prefs.getString(candidate, null) == raw) return true
            candidate
        }
        return prefs.edit().putString(target, raw).commit()
    }

    private fun load(): List<CorePlaylist> {
        val raw = prefs.getString(KEY, null) ?: return emptyList()
        return try {
            val arr = JSONArray(raw)
            if (arr.length() > MAX_PLAYLISTS) {
                // 超上限截断前备份全文：下一次 mutate 落盘会
                // 把截掉的歌单永久抹掉，先留原文可恢复。
                backupRaw(KEY + "_overflow_backup", raw)
            }
            val seenIds = mutableSetOf<String>()
            buildList {
                for (i in 0 until arr.length()) {
                    val o = arr.optJSONObject(i) ?: continue
                    val id = o.optString("id").trim()
                        .takeIf { it.isNotBlank() } ?: continue
                    // 歌单 id 去重：同 id 多条只认首条，后条是
                    // 旧实例并发写出的残影，留着会让 rename/
                    // delete/move 命中哪条全靠顺序。
                    if (!seenIds.add(id)) continue
                    val name = o.optString("name").trim()
                        .take(MAX_NAME).ifBlank { "未命名歌单" }
                    val idsArr = o.optJSONArray("trackIDs")
                    val ids = buildList {
                        if (idsArr != null) {
                            for (j in 0 until idsArr.length()) {
                                add(idsArr.optString(j))
                            }
                        }
                    }
                    val createdAt = o.optDouble("createdAt", 0.0)
                    add(
                        CorePlaylist(
                            id = id,
                            name = name,
                            trackIds = normalizeTrackIds(ids),
                            createdAt = if (createdAt.isFinite() &&
                                createdAt >= 0
                            ) {
                                createdAt
                            } else {
                                0.0
                            },
                        ),
                    )
                }
            }.take(MAX_PLAYLISTS)
        } catch (_: Exception) {
            // 损坏数据不锁死：备份原文后回空，歌单可重建。
            // 备份键不覆盖旧备份（已有不同原文另存时间戳键）；
            // 备份落盘失败则保留损坏原文不删，下次读再试，
            // 绝不先冲掉原文再报已备份。
            if (backupRaw(KEY + "_corrupt_backup", raw)) {
                prefs.edit().remove(KEY).commit()
            }
            emptyList()
        }
    }

    /**
     * 从落盘重读内存态（同步导入回写后、导出对账前调用），
     * 旧缓存不覆盖新结果。
     */
    fun reload() {
        synchronized(sharedState().lock) {
            sharedState().initialized.set(true)
            _playlists.value = load()
        }
    }

    /** 同步落盘（commit）；false = 写失败，调用方须回滚。 */
    private fun save(): Boolean {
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
        return prefs.edit().putString(KEY, arr.toString()).commit()
    }

    /**
     * 变更统一入口：先重读落盘（防外部直写后旧缓存覆盖），
     * 算新态、落盘，commit 失败回滚内存态返回 false。
     * 共享锁内串行执行，跨实例不互相覆盖。
     */
    private fun mutate(
        transform: (List<CorePlaylist>) -> List<CorePlaylist>?,
    ): Boolean = synchronized(sharedState().lock) {
        val before = load()
        _playlists.value = before
        val next = transform(before) ?: return@synchronized false
        if (next == before) return@synchronized true
        _playlists.value = next
        if (!save()) {
            _playlists.value = before
            return@synchronized false
        }
        true
    }

    fun create(name: String): CorePlaylist? {
        var created: CorePlaylist? = null
        val ok = mutate { current ->
            if (current.size >= MAX_PLAYLISTS) return@mutate null
            val clean = name.trim().take(MAX_NAME)
                .ifBlank { "我的歌单 ${current.size + 1}" }
            val playlist = CorePlaylist(
                id = UUID.randomUUID().toString(),
                name = clean,
                trackIds = emptyList(),
                createdAt = System.currentTimeMillis() / 1000.0,
            )
            created = playlist
            current + playlist
        }
        return if (ok) created else null
    }

    fun rename(id: String, name: String): Boolean {
        val clean = name.trim().take(MAX_NAME)
        if (clean.isBlank()) return false
        return mutate { current ->
            if (current.none { it.id == id }) return@mutate null
            current.map {
                if (it.id == id) it.copy(name = clean) else it
            }
        }
    }

    fun delete(id: String): Boolean = mutate { current ->
        val next = current.filter { it.id != id }
        if (next.size == current.size) null else next
    }

    /** 加入曲目（已在歌单内不重复）；返回是否真的加入。 */
    fun addTrack(playlistId: String, trackId: String): Boolean {
        val normalized = normalizeTrackId(trackId)
        if (normalized.isBlank()) return false
        var added = false
        val ok = mutate { current ->
            val target = current.firstOrNull { it.id == playlistId }
                ?: return@mutate null
            if (normalized in target.trackIds ||
                target.trackIds.size >= MAX_TRACKS
            ) {
                return@mutate null
            }
            added = true
            current.map {
                if (it.id == playlistId) {
                    it.copy(trackIds = it.trackIds + normalized)
                } else {
                    it
                }
            }
        }
        return ok && added
    }

    fun removeTrack(playlistId: String, trackId: String): Boolean {
        val normalized = normalizeTrackId(trackId)
        return mutate { current ->
            val target = current.firstOrNull { it.id == playlistId }
                ?: return@mutate null
            if (normalized !in target.trackIds) return@mutate null
            current.map {
                if (it.id == playlistId) {
                    it.copy(trackIds = it.trackIds - normalized)
                } else {
                    it
                }
            }
        }
    }

    /**
     * 歌单内移动：按 [trackId] 与相邻**可见**曲交换位置。
     * [visibleTrackIds] 是展示层过滤掉缺失曲后的有序 id 表，
     * [delta] 负数上移、正数下移（只走一格）。缺失曲的 id
     * 仍留在全量表里原地不动——旧下标版拿可见下标去全量表
     * 里移，歌单含缺失曲时移的是错的那首。
     */
    fun moveTrack(
        playlistId: String,
        trackId: String,
        visibleTrackIds: List<String>,
        delta: Int,
    ): Boolean {
        if (delta == 0) return false
        val normalized = normalizeTrackId(trackId)
        val visible = visibleTrackIds.map { normalizeTrackId(it) }
            .filter { it.isNotBlank() }.distinct()
        val visibleIndex = visible.indexOf(normalized)
        if (visibleIndex < 0) return false
        val neighborIndex = visibleIndex + if (delta > 0) 1 else -1
        if (neighborIndex !in visible.indices) return false
        val neighbor = visible[neighborIndex]
        return mutate { current ->
            val target = current.firstOrNull { it.id == playlistId }
                ?: return@mutate null
            val from = target.trackIds.indexOf(normalized)
            val to = target.trackIds.indexOf(neighbor)
            if (from < 0 || to < 0 || from == to) return@mutate null
            val ids = target.trackIds.toMutableList()
            ids[from] = neighbor
            ids[to] = normalized
            current.map {
                if (it.id == playlistId) it.copy(trackIds = ids) else it
            }
        }
    }

    /**
     * 旧下标版移动（全量表下标）：展示层下标是可见表下标，
     * 歌单含缺失曲时两者错位、会移错曲。新调用一律用
     * trackId + 可见表版；此版仅为旧调用方编译兼容保留。
     */
    @Deprecated(
        "下标是全量表下标，与可见表错位会移错曲；" +
            "改用 moveTrack(playlistId, trackId, visibleTrackIds, delta)",
    )
    fun moveTrack(playlistId: String, from: Int, to: Int): Boolean =
        mutate { current ->
            val target = current.firstOrNull { it.id == playlistId }
                ?: return@mutate null
            if (from !in target.trackIds.indices ||
                to !in target.trackIds.indices || from == to
            ) {
                return@mutate null
            }
            val ids = target.trackIds.toMutableList()
            ids.add(to, ids.removeAt(from))
            current.map {
                if (it.id == playlistId) it.copy(trackIds = ids) else it
            }
        }

    /**
     * 曲目文件改名/恢复改名：全部歌单 trackIds 里的旧 id
     * 原位换新 id（保序）；新 id 已在同一歌单时只删旧 id
     * 去重，不出现同一首两条。无引用时不落盘返回 true。
     */
    fun migrateTrackId(fromId: String, toId: String): Boolean {
        val from = normalizeTrackId(fromId)
        val to = normalizeTrackId(toId)
        if (from.isBlank() || to.isBlank() || from == to) return true
        return mutate { current ->
            if (current.none { from in it.trackIds }) {
                return@mutate current
            }
            current.map { playlist ->
                if (from !in playlist.trackIds) {
                    playlist
                } else {
                    playlist.copy(
                        trackIds = playlist.trackIds
                            .map { if (it == from) to else it }
                            .distinct(),
                    )
                }
            }
        }
    }

    /**
     * 曲目真删（回收站清空且曲库无同名）：全部歌单剔除
     * 该 id 引用，不留指向已删曲的残影。无引用不落盘。
     */
    fun removeTrackIdAll(trackId: String): Boolean {
        val normalized = normalizeTrackId(trackId)
        if (normalized.isBlank()) return true
        return mutate { current ->
            if (current.none { normalized in it.trackIds }) {
                return@mutate current
            }
            current.map { playlist ->
                if (normalized in playlist.trackIds) {
                    playlist.copy(
                        trackIds = playlist.trackIds - normalized,
                    )
                } else {
                    playlist
                }
            }
        }
    }

    /**
     * 同步导入整表回写：id 去重、trackId 归一化、封顶后
     * commit 落盘；失败回滚返回 false，调用方不得推进
     * 同步状态（重导同一包可幂等补齐）。
     */
    fun replaceAll(playlists: List<CorePlaylist>): Boolean {
        val seenIds = mutableSetOf<String>()
        val next = playlists.mapNotNull { playlist ->
            val id = playlist.id.trim()
            if (id.isBlank() || !seenIds.add(id)) return@mapNotNull null
            CorePlaylist(
                id = id,
                name = playlist.name.trim().take(MAX_NAME)
                    .ifBlank { "未命名歌单" },
                trackIds = normalizeTrackIds(playlist.trackIds),
                createdAt = if (playlist.createdAt.isFinite() &&
                    playlist.createdAt >= 0
                ) {
                    playlist.createdAt
                } else {
                    0.0
                },
            )
        }.take(MAX_PLAYLISTS)
        return mutate { next }
    }

    /** 解析歌单曲目（保序，缺失曲目跳过并计数明示）。 */
    fun resolve(
        playlist: CorePlaylist,
        tracks: List<CoreTrack>,
    ): Pair<List<CoreTrack>, Int> {
        val byId = tracks.associateBy { normalizeTrackId(it.id) }
        val resolved = playlist.trackIds.mapNotNull {
            byId[normalizeTrackId(it)]
        }
        return resolved to (playlist.trackIds.size - resolved.size)
    }

    companion object {
        private const val PREFS = "playlists_v1"
        private const val KEY = "playlists"
        const val MAX_PLAYLISTS = 100
        const val MAX_TRACKS = 1000
        const val MAX_NAME = 60

        /** 全 App 共用的一份歌单状态（见类头单例说明）。 */
        private class SharedState {
            val playlists =
                MutableStateFlow<List<CorePlaylist>>(emptyList())
            val initialized =
                java.util.concurrent.atomic.AtomicBoolean(false)
            /** 跨实例变更锁：实例锁不同，靠共享锁串行读-改-写。 */
            val lock = Any()
        }

        @Volatile
        private var sharedInstance: SharedState? = null

        private fun sharedState(): SharedState =
            sharedInstance ?: synchronized(this) {
                sharedInstance ?: SharedState().also {
                    sharedInstance = it
                }
            }

        @Volatile
        private var instance: CorePlaylistStore? = null

        /** 全 App 唯一歌单 Store（UI/同步共用同一实例）。 */
        fun getInstance(context: Context): CorePlaylistStore =
            instance ?: synchronized(this) {
                instance ?: CorePlaylistStore(
                    context.applicationContext,
                ).also { instance = it }
            }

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
