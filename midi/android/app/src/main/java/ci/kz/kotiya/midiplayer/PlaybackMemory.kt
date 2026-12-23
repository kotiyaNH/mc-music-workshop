package ci.kz.kotiya.midiplayer

import android.content.Context
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import org.json.JSONObject

/** 播放记忆（收藏 / 最近播放 / 断点续播），与 iOS 同规则同语义。 */
object PlaybackMemory {
    private val _favorites = MutableStateFlow<Set<String>>(emptySet())
    val favorites: StateFlow<Set<String>> = _favorites.asStateFlow()
    private val _lastPlayed = MutableStateFlow<Map<String, Double>>(emptyMap())
    val lastPlayed: StateFlow<Map<String, Double>> = _lastPlayed.asStateFlow()
    private val _resume = MutableStateFlow<Map<String, Double>>(emptyMap())
    val resume: StateFlow<Map<String, Double>> = _resume.asStateFlow()

    private var prefs: android.content.SharedPreferences? = null

    @Synchronized
    fun init(context: Context) {
        if (prefs != null) return
        val p = context.applicationContext
            .getSharedPreferences("playback_memory", Context.MODE_PRIVATE)
        prefs = p
        _favorites.value = p.getStringSet("favSongs", emptySet())
            ?.toSet() ?: emptySet()
        _lastPlayed.value = decode(p, "lastPlayedSongs")
        _resume.value = decode(p, "resumeSongs")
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
                if (value.isFinite() && value >= 0) result[k] = value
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
        if (_favorites.value != savedFavorites) {
            editor.putStringSet("favSongs", _favorites.value)
            savedFavorites = _favorites.value
            dirty = true
        }
        if (_lastPlayed.value != savedLastPlayed) {
            editor.putString(
                "lastPlayedSongs", JSONObject(_lastPlayed.value).toString(),
            )
            savedLastPlayed = _lastPlayed.value
            dirty = true
        }
        if (_resume.value != savedResume) {
            editor.putString(
                "resumeSongs", JSONObject(_resume.value).toString(),
            )
            savedResume = _resume.value
            dirty = true
        }
        if (dirty) editor.apply()
    }

    fun isFavorite(id: String): Boolean = id in _favorites.value

    @Synchronized
    fun toggleFavorite(id: String) {
        _favorites.value = if (id in _favorites.value) {
            _favorites.value - id
        } else {
            _favorites.value + id
        }
        save()
    }

    @Synchronized
    fun recordPlayed(id: String) {
        val updated = _lastPlayed.value +
            (id to System.currentTimeMillis() / 1000.0)
        // 只保留最近 50 首的时间戳，防无限增长（最近播放只用前 5）
        _lastPlayed.value = if (updated.size > 50) {
            updated.entries.sortedByDescending { it.value }
                .take(50).associate { it.key to it.value }
        } else {
            updated
        }
        save()
    }

    /** 进度太靠前（<3s）或接近结尾视为没听/听完，清掉断点。 */
    @Synchronized
    fun saveResume(id: String, position: Double, duration: Double) {
        // NaN 比较全为 false 会被当正常断点存入，随后
        // JSONObject(map) 写 NaN 抛异常污染每次落盘
        val next = if (!position.isFinite() || position < 3 ||
            (duration > 0 && position > duration - 3)
        ) {
            _resume.value - id
        } else {
            _resume.value + (id to position)
        }
        if (next == _resume.value) return
        _resume.value = next
        save()
    }

    fun resumePosition(id: String, duration: Double): Double {
        val pos = _resume.value[id] ?: return 0.0
        return if (pos >= 3 && (duration <= 0 || pos < duration - 3)) {
            pos
        } else {
            0.0
        }
    }

    /** 重命名后记忆迁移（收藏/最近/断点跟新路径走） */
    @Synchronized
    fun migrate(fromId: String, toId: String) {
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
        _favorites.value = _favorites.value - id
        _lastPlayed.value = _lastPlayed.value - id
        _resume.value = _resume.value - id
        save()
    }

    /** 曲库扫描后清掉不存在曲目的残留记录，防旧 id 长期占位。 */
    @Synchronized
    fun pruneUnknown(validIds: Set<String>) {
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

    fun recentIds(limit: Int = 5): List<String> =
        _lastPlayed.value.entries.sortedByDescending { it.value }
            .take(maxOf(0, limit)).map { it.key }
}
