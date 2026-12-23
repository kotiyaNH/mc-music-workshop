package ci.kz.kotiya.midiplayer

import android.content.Context
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import org.json.JSONObject

/**
 * 播放记忆（收藏 / 最近播放 / 断点续播），与 iOS 同规则同语义。
 *
 * ID 口径与 core2.CoreLibrary 统一：内存里一律文件名 id，
 * 落盘键一律旧版绝对路径（filesDir/MIDIPlayer/<文件名>），
 * 读入时两种键都认并归一化。CoreLibrary 与本对象共写同一
 * SharedPreferences，故每次读写前先从落盘重读，同步导入/
 * 对方写入的结果绝不被本对象旧缓存覆盖写回。
 */
object PlaybackMemory {
    private val _favorites = MutableStateFlow<Set<String>>(emptySet())
    val favorites: StateFlow<Set<String>> = _favorites.asStateFlow()
    private val _lastPlayed = MutableStateFlow<Map<String, Double>>(emptyMap())
    val lastPlayed: StateFlow<Map<String, Double>> = _lastPlayed.asStateFlow()
    private val _resume = MutableStateFlow<Map<String, Double>>(emptyMap())
    val resume: StateFlow<Map<String, Double>> = _resume.asStateFlow()

    private var prefs: android.content.SharedPreferences? = null
    private var appContext: Context? = null

    /** id 归一化：绝对路径/相对路径都只取文件名段（同 CoreLibrary）。 */
    fun normalizeId(id: String): String =
        id.trim().substringAfterLast('/').substringAfterLast('\\')

    /** 落盘键：旧版绝对路径口径，与 CoreLibrary 互读。 */
    private fun persistedKey(id: String): String {
        val name = normalizeId(id)
        val ctx = appContext ?: return name
        return java.io.File(
            java.io.File(ctx.filesDir, "MIDIPlayer"), name,
        ).absolutePath
    }

    @Synchronized
    fun init(context: Context) {
        if (prefs != null) {
            appContext = context.applicationContext
            return
        }
        reload(context)
    }

    /**
     * 从落盘重读内存态（同步合并/导入后、导出对账前调用），
     * 旧缓存不覆盖新结果。落盘快照一并对齐，save() 只写真变化。
     */
    @Synchronized
    fun reload(context: Context) {
        appContext = context.applicationContext
        if (prefs == null) {
            prefs = context.applicationContext.getSharedPreferences(
                "playback_memory", Context.MODE_PRIVATE,
            )
        }
        reloadLocked()
    }

    /** 调用方须持本对象锁。prefs 未初始化时无事可做。 */
    private fun reloadLocked() {
        val p = prefs ?: return
        _favorites.value = p.getStringSet("favSongs", emptySet())
            ?.mapTo(mutableSetOf()) { normalizeId(it) } ?: emptySet()
        _lastPlayed.value = decode(p, "lastPlayedSongs")
        _resume.value = decode(p, "resumeSongs")
        savedFavorites = _favorites.value
        savedLastPlayed = _lastPlayed.value
        savedResume = _resume.value
    }

    private fun decode(
        prefs: android.content.SharedPreferences,
        key: String,
    ): Map<String, Double> {
        val raw = prefs.getString(key, null)
        if (raw.isNullOrBlank()) return emptyMap()
        return try {
            val obj = JSONObject(raw)
            val result = mutableMapOf<String, Double>()
            for (k in obj.keys()) {
                // NaN/Inf/负值不入内存：JSONObject 写 NaN 会抛，
                // 一条坏值拖垮之后每次 save（同 iOS 容错口径）
                val value = obj.optDouble(k, 0.0)
                if (value.isFinite() && value >= 0) {
                    val id = normalizeId(k)
                    result[id] = maxOf(result[id] ?: 0.0, value)
                }
            }
            result
        } catch (_: Exception) {
            // 损坏先备份 .bak（不覆盖旧备份）再写默认空对象，
            // 不让后续 save() 把坏原文无声冲掉
            CorruptDataBackup.backup(prefs, key, raw)
            prefs.edit().putString(key, "{}").apply()
            emptyMap()
        }
    }

    // 上次落盘快照：断点每 5 秒保存一次，只写真正变了的键，
    // 避免每次全量 JSON 编码三份数据
    private var savedFavorites: Set<String>? = null
    private var savedLastPlayed: Map<String, Double>? = null
    private var savedResume: Map<String, Double>? = null

    @Synchronized
    private fun save() {
        val p = prefs ?: return
        val editor = p.edit()
        var dirty = false
        // 收藏是关键写：同步状态/已应用标记 commit 落盘后，
        // 收藏若还停在 apply 异步队列里被杀进程丢写，下次
        // 导出对账会把「已应用收藏本地缺席」误判取消收藏
        // 写墓碑扩散。收藏变更一律 commit；最近/断点高频
        // 写仍 apply（丢一笔只回退几秒进度）。
        var critical = false
        if (_favorites.value != savedFavorites) {
            critical = true
            editor.putStringSet(
                "favSongs",
                _favorites.value.mapTo(mutableSetOf()) { persistedKey(it) },
            )
            savedFavorites = _favorites.value
            dirty = true
        }
        if (_lastPlayed.value != savedLastPlayed) {
            editor.putString(
                "lastPlayedSongs",
                JSONObject(
                    _lastPlayed.value.entries.associate {
                        persistedKey(it.key) to it.value
                    },
                ).toString(),
            )
            savedLastPlayed = _lastPlayed.value
            dirty = true
        }
        if (_resume.value != savedResume) {
            editor.putString(
                "resumeSongs",
                JSONObject(
                    _resume.value.entries.associate {
                        persistedKey(it.key) to it.value
                    },
                ).toString(),
            )
            savedResume = _resume.value
            dirty = true
        }
        if (dirty) {
            if (critical) editor.commit() else editor.apply()
        }
    }

    @Synchronized
    fun isFavorite(id: String): Boolean {
        reloadLocked()
        return normalizeId(id) in _favorites.value
    }

    @Synchronized
    fun toggleFavorite(id: String) {
        reloadLocked()
        val normalized = normalizeId(id)
        _favorites.value = if (normalized in _favorites.value) {
            _favorites.value - normalized
        } else {
            _favorites.value + normalized
        }
        save()
    }

    @Synchronized
    fun recordPlayed(id: String) {
        reloadLocked()
        val updated = _lastPlayed.value +
            (normalizeId(id) to System.currentTimeMillis() / 1000.0)
        // 只保留最近 50 首的时间戳，防无限增长（最近播放只用前 5）
        _lastPlayed.value = if (updated.size > 50) {
            updated.entries.sortedByDescending { it.value }
                .take(50).associate { it.key to it.value }
        } else {
            updated
        }
        save()
    }

    /**
     * 同步导入写最近播放时刻（epoch 秒，<=0 清除）：走内存流+落盘，
     * 不再直写 prefs 键导致内存态过期、重启才生效。
     */
    @Synchronized
    fun setLastPlayed(id: String, epochSec: Double) {
        reloadLocked()
        val normalized = normalizeId(id)
        _lastPlayed.value = if (!epochSec.isFinite() || epochSec <= 0) {
            _lastPlayed.value - normalized
        } else {
            _lastPlayed.value + (normalized to epochSec)
        }
        save()
    }

    /** 进度太靠前（<3s）或接近结尾视为没听/听完，清掉断点。 */
    @Synchronized
    fun saveResume(id: String, position: Double, duration: Double) {
        reloadLocked()
        val normalized = normalizeId(id)
        // NaN 比较全为 false 会被当正常断点存入，随后
        // JSONObject(map) 写 NaN 抛异常污染每次落盘
        val next = if (!position.isFinite() || position < 3 ||
            (duration > 0 && position > duration - 3)
        ) {
            _resume.value - normalized
        } else {
            _resume.value + (normalized to position)
        }
        if (next == _resume.value) return
        _resume.value = next
        save()
    }

    @Synchronized
    fun resumePosition(id: String, duration: Double): Double {
        reloadLocked()
        val pos = _resume.value[normalizeId(id)] ?: return 0.0
        return if (pos >= 3 && (duration <= 0 || pos < duration - 3)) {
            pos
        } else {
            0.0
        }
    }

    /** 重命名后记忆迁移（收藏/最近/断点跟新路径走） */
    @Synchronized
    fun migrate(fromIdRaw: String, toIdRaw: String) {
        reloadLocked()
        val fromId = normalizeId(fromIdRaw)
        val toId = normalizeId(toIdRaw)
        if (fromId == toId) return
        if (fromId in _favorites.value) {
            _favorites.value = _favorites.value - fromId + toId
        }
        // 目标已有记忆（回收站原路径保留等）不覆盖，与
        // ChannelTimbreStore.migrate 合并口径一致
        _lastPlayed.value[fromId]?.let {
            _lastPlayed.value = _lastPlayed.value - fromId +
                if (toId in _lastPlayed.value) {
                    emptyMap()
                } else {
                    mapOf(toId to it)
                }
        }
        _resume.value[fromId]?.let {
            _resume.value = _resume.value - fromId +
                if (toId in _resume.value) {
                    emptyMap()
                } else {
                    mapOf(toId to it)
                }
        }
        save()
    }

    @Synchronized
    fun clear(id: String) {
        reloadLocked()
        val normalized = normalizeId(id)
        _favorites.value = _favorites.value - normalized
        _lastPlayed.value = _lastPlayed.value - normalized
        _resume.value = _resume.value - normalized
        save()
    }

    /** 曲库扫描后清掉不存在曲目的残留记录，防旧 id 长期占位。 */
    @Synchronized
    fun pruneUnknown(validIdsRaw: Set<String>) {
        reloadLocked()
        val validIds = validIdsRaw.mapTo(mutableSetOf()) { normalizeId(it) }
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
        save()
    }

    @Synchronized
    fun recentIds(limit: Int = 5): List<String> {
        reloadLocked()
        return _lastPlayed.value.entries.sortedByDescending { it.value }
            .take(maxOf(0, limit)).map { it.key }
    }
}
