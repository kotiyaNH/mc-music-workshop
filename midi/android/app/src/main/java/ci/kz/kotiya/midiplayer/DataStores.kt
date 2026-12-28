package ci.kz.kotiya.midiplayer

import android.content.Context
import android.content.SharedPreferences
import ci.kz.kotiya.midiplayer.workshop.InventoryPreset
import org.json.JSONArray
import org.json.JSONObject

/**
 * 数据层单一数据源（26.3.9 D 路）：导出记录、工坊语法/选项、
 * 每轨音色、损坏 JSON 备份统一收口到这里。UI/引擎只调本文件
 * 的接口，不再各自直读直写 SharedPreferences 同一键，避免
 * 双写互相覆盖（工坊写一份、开始菜单写一份、设置清一份）。
 */

private fun midiPrefs(context: Context): SharedPreferences =
    context.applicationContext.getSharedPreferences(
        "midi_player", Context.MODE_PRIVATE,
    )

/**
 * 类型化安全读：旧版本/损坏数据把键存成别的类型时，
 * 裸 getString/getInt/getBoolean 抛 ClassCastException
 * 进工坊首帧即闪退。runCatching 回退默认值，坏键等
 * 下次正常写入覆盖。
 */
private fun SharedPreferences.safeString(
    key: String,
    default: String?,
): String? = runCatching { getString(key, default) }
    .getOrDefault(default)

private fun SharedPreferences.safeBoolean(
    key: String,
    default: Boolean,
): Boolean = runCatching { getBoolean(key, default) }
    .getOrDefault(default)

private fun SharedPreferences.safeInt(
    key: String,
    default: Int,
): Int = runCatching { getInt(key, default) }
    .getOrDefault(default)

/**
 * 损坏 JSON 备份：解析失败时先把原文备份到 `<key>.bak`，
 * 调用方再写默认值。已有 .bak 永不覆盖——原文与已有备份
 * 不同时另存 `<key>.bak.<时间戳>`，旧备份不丢。
 */
object CorruptDataBackup {
    /**
     * 同步 commit 备份；true = 原文已安全备份（或已有相同
     * 备份/无需备份），调用方才可覆盖原键。false 时调用方
     * 必须保留损坏原文，绝不先冲掉再说。
     */
    @Synchronized
    fun backup(
        prefs: SharedPreferences,
        key: String,
        raw: String?,
    ): Boolean {
        if (raw.isNullOrBlank()) return true
        val first = "$key.bak"
        val existing = prefs.safeString(first, null)
        if (existing == raw) return true
        val target = if (existing == null) {
            first
        } else {
            var candidate = "$key.bak.${System.currentTimeMillis()}"
            var counter = 2
            while (prefs.contains(candidate) &&
                prefs.safeString(candidate, null) != raw
            ) {
                candidate = "$key.bak.${System.currentTimeMillis()}-$counter"
                counter++
            }
            if (prefs.safeString(candidate, null) == raw) return true
            candidate
        }
        return prefs.edit().putString(target, raw).commit()
    }
}

/** 一条导出记录（开始菜单/设置/工坊共用同一份）。 */
data class ExportRecordData(
    val kind: String,
    val fileName: String,
    val timeMs: Long,
    /** 形式/位置/加解密摘要（旧记录为空，向后兼容）。 */
    val detail: String = "",
)

/**
 * 导出记录唯一写入方：工坊生成、开始菜单落盘、设置清空
 * 全部经这里串行读写（@Synchronized），上限统一 20 条，
 * 字段统一 kind/name/time。损坏时备份 .bak 后写回空数组。
 */
object ExportHistoryStore {
    private const val KEY = "export_history"
    private const val KEYS_KEY = "export_history_keys"
    private const val MAX_RECORDS = 20

    @Synchronized
    fun load(context: Context): List<ExportRecordData> =
        loadLocked(midiPrefs(context))

    @Synchronized
    fun record(
        context: Context,
        kind: String,
        fileName: String,
        detail: String = "",
    ): List<ExportRecordData> {
        val prefs = midiPrefs(context)
        val updated = (listOf(
            ExportRecordData(
                kind, fileName,
                System.currentTimeMillis(), detail,
            ),
        ) + loadLocked(prefs)).take(MAX_RECORDS)
        saveLocked(prefs, updated)
        return updated
    }

    /** 同一生成件重复保存/直导入只落一条记录。 */
    @Synchronized
    fun recordOnce(
        context: Context,
        recordKey: String,
        kind: String,
        fileName: String,
        detail: String = "",
    ): List<ExportRecordData> {
        if (recordKey.isBlank()) {
            return record(context, kind, fileName, detail)
        }
        val prefs = midiPrefs(context)
        val keys = try {
            val array = JSONArray(
                prefs.safeString(KEYS_KEY, "[]") ?: "[]",
            )
            List(array.length()) { array.optString(it) }
        } catch (_: Exception) {
            emptyList()
        }
        if (recordKey in keys) return loadLocked(prefs)
        val updated = record(context, kind, fileName, detail)
        val nextKeys = (listOf(recordKey) + keys)
            .distinct().take(MAX_RECORDS)
        val array = JSONArray()
        nextKeys.forEach { array.put(it) }
        prefs.edit().putString(KEYS_KEY, array.toString())
            .commit()
        return updated
    }

    @Synchronized
    fun clear(context: Context) {
        val prefs = midiPrefs(context)
        // 清空前若原文已损坏，先备份再清，不让坏数据无声消失
        val raw = prefs.safeString(KEY, null)
        if (!raw.isNullOrBlank()) {
            try {
                JSONArray(raw)
            } catch (_: Exception) {
                CorruptDataBackup.backup(prefs, KEY, raw)
            }
        }
        prefs.edit().remove(KEY).remove(KEYS_KEY).commit()
    }

    private fun loadLocked(prefs: SharedPreferences): List<ExportRecordData> {
        val raw = prefs.safeString(KEY, null) ?: return emptyList()
        if (raw.isBlank()) return emptyList()
        return try {
            val array = JSONArray(raw)
            List(array.length()) { index ->
                val obj = array.optJSONObject(index)
                ExportRecordData(
                    kind = obj?.optString("kind", "导出") ?: "导出",
                    fileName = obj?.optString("name", "") ?: "",
                    timeMs = obj?.optLong("time", 0L) ?: 0L,
                    detail = obj?.optString("detail", "")
                        ?: "",
                )
            }.filter { it.fileName.isNotBlank() }
        } catch (_: Exception) {
            if (CorruptDataBackup.backup(prefs, KEY, raw)) {
                prefs.edit().putString(KEY, "[]").commit()
            }
            emptyList()
        }
    }

    private fun saveLocked(
        prefs: SharedPreferences,
        records: List<ExportRecordData>,
    ) {
        val array = JSONArray()
        for (record in records) {
            array.put(
                JSONObject()
                    .put("kind", record.kind)
                    .put("name", record.fileName)
                    .put("time", record.timeMs)
                    .put("detail", record.detail),
            )
        }
        prefs.edit().putString(KEY, array.toString()).commit()
    }
}

/**
 * 工坊语法与选项的单一数据源。
 *
 * 语法：唯一键 `command_style`（CommandStyle 名：FOLLOW /
 * NETEASE / INTERNATIONAL），设置页与工坊共读共写。旧双写键
 * `workshop_syntax` 只作一次性迁移：canonical 缺失时迁入，
 * 之后删除，永不再写。工坊读样式本身：FOLLOW 为自动档
 * （按格式/存档探测建议），显式网易/国际不被格式改写；
 * 工坊里切换才落盘，不在打开时覆盖设置的 FOLLOW。
 */
object WorkshopPrefs {
    private const val KEY_STYLE = "command_style"
    private const val KEY_LEGACY_SYNTAX = "workshop_syntax"

    /** 工坊有效语法名（NETEASE / INTERNATIONAL）。 */
    @Synchronized
    fun syntaxName(context: Context): String {
        val prefs = midiPrefs(context)
        var canonical = prefs.safeString(KEY_STYLE, null)
        val legacy = prefs.safeString(KEY_LEGACY_SYNTAX, null)
        if (legacy != null) {
            val editor = prefs.edit().remove(KEY_LEGACY_SYNTAX)
            if (canonical == null) {
                canonical = legacy
                editor.putString(KEY_STYLE, legacy)
            }
            editor.commit()
        }
        return if (canonical == "INTERNATIONAL") {
            "INTERNATIONAL"
        } else {
            "NETEASE"
        }
    }

    /** 当前样式名（FOLLOW / NETEASE / INTERNATIONAL），未设置默认网易。 */
    @Synchronized
    fun styleName(context: Context): String {
        syntaxName(context) // 触发旧键一次性迁移
        val stored = midiPrefs(context).safeString(KEY_STYLE, null)
        return if (stored == "FOLLOW" || stored == "INTERNATIONAL") {
            stored
        } else {
            "NETEASE"
        }
    }

    /** 工坊内切换样式：只写 canonical 键。false = 落盘失败。 */
    @Synchronized
    fun setSyntax(context: Context, syntaxName: String): Boolean =
        midiPrefs(context).edit()
            .putString(KEY_STYLE, syntaxName)
            .remove(KEY_LEGACY_SYNTAX)
            .commit()

    /** 工坊选项（真持久化：重启/杀进程后仍在，不只 rememberSaveable）。 */
    data class Options(
        val layoutName: String = "SPIRAL",
        val layerEnabled: Boolean = false,
        val layerSoundName: String = "BELL",
        val presetEnabled: Boolean = false,
        val presetBlockId: String = "minecraft:structure_block",
        val presetSlot: Int = 0,
        val presetCount: Int = 1,
        val pickedSongId: String? = null,
        val showAllExports: Boolean = false,
    )

    @Synchronized
    fun loadOptions(context: Context): Options {
        val prefs = midiPrefs(context)
        return Options(
            layoutName = prefs.safeString("workshop_layout", null)
                ?: "SPIRAL",
            layerEnabled = prefs.safeBoolean("workshop_layer_enabled", false),
            layerSoundName = prefs.safeString("workshop_layer_sound", null)
                ?: "BELL",
            presetEnabled = prefs.safeBoolean(
                "workshop_preset_enabled", false,
            ),
            // 落盘坏值/旧白名单外 id 回退，不带进组合期 require
            presetBlockId = InventoryPreset.sanitizedBlockId(
                prefs.safeString("workshop_preset_block", null),
            ),
            presetSlot = prefs.safeInt("workshop_preset_slot", 0)
                .coerceIn(0, 35),
            presetCount = prefs.safeInt("workshop_preset_count", 1)
                .coerceIn(1, 64),
            pickedSongId = prefs.safeString("workshop_picked_song", null),
            showAllExports = prefs.safeBoolean(
                "workshop_show_all_exports", false,
            ),
        )
    }

    /** false = 落盘失败，调用方不得报已保存。 */
    @Synchronized
    fun saveOptions(context: Context, options: Options): Boolean {
        val editor = midiPrefs(context).edit()
            .putString("workshop_layout", options.layoutName)
            .putBoolean("workshop_layer_enabled", options.layerEnabled)
            .putString("workshop_layer_sound", options.layerSoundName)
            .putBoolean("workshop_preset_enabled", options.presetEnabled)
            .putString(
                "workshop_preset_block",
                InventoryPreset.sanitizedBlockId(
                    options.presetBlockId,
                ),
            )
            .putInt("workshop_preset_slot", options.presetSlot.coerceIn(0, 35))
            .putInt(
                "workshop_preset_count",
                options.presetCount.coerceIn(1, 64),
            )
            .putBoolean("workshop_show_all_exports", options.showAllExports)
        if (options.pickedSongId == null) {
            editor.remove("workshop_picked_song")
        } else {
            editor.putString("workshop_picked_song", options.pickedSongId)
        }
        return editor.commit()
    }
}

/**
 * 每轨音色落盘：songId -> {通道: 音色 id}，一首一份。
 * 切歌恢复该曲指定（引擎校验通道存在/库可用/不超上限后
 * 生效，失效条目由引擎回写清洗）；删音色库时全曲剥除引用；
 * 重命名/回收站恢复改名时随曲迁移；曲目真删后 prune 清理。
 * 损坏时备份 .bak 后写回空对象。
 */
object ChannelTimbreStore {
    private const val KEY = "channel_timbres_v1"

    @Synchronized
    fun load(context: Context, songId: String): Map<Int, String> {
        val root = loadRootLocked(midiPrefs(context))
        val perSong = root.optJSONObject(songId) ?: return emptyMap()
        val result = mutableMapOf<Int, String>()
        for (key in perSong.keys()) {
            val channel = key.toIntOrNull() ?: continue
            if (channel !in 0..15) continue
            val timbre = perSong.optString(key, "")
            if (timbre.isNotBlank()) result[channel] = timbre
        }
        return result
    }

    @Synchronized
    fun save(context: Context, songId: String, timbres: Map<Int, String>): Boolean {
        val prefs = midiPrefs(context)
        val root = loadRootLocked(prefs)
        if (timbres.isEmpty()) {
            root.remove(songId)
        } else {
            val perSong = JSONObject()
            for ((channel, timbre) in timbres) {
                if (channel in 0..15 && timbre.isNotBlank()) {
                    perSong.put(channel.toString(), timbre)
                }
            }
            if (perSong.length() == 0) {
                root.remove(songId)
            } else {
                root.put(songId, perSong)
            }
        }
        return prefs.edit().putString(KEY, root.toString()).commit()
    }

    /** 重命名/恢复改名：指定随新 songId 走（目标已有则合并，目标优先）。 */
    @Synchronized
    fun migrate(context: Context, fromId: String, toId: String): Boolean {
        if (fromId == toId) return true
        val prefs = midiPrefs(context)
        val root = loadRootLocked(prefs)
        val from = root.optJSONObject(fromId) ?: return true
        val to = root.optJSONObject(toId) ?: JSONObject()
        for (key in from.keys()) {
            if (!to.has(key)) to.put(key, from.optString(key))
        }
        root.remove(fromId)
        root.put(toId, to)
        return prefs.edit().putString(KEY, root.toString()).commit()
    }

    /** 曲目真删（回收站清空且曲库无同名）：清该曲每轨音色指定。 */
    @Synchronized
    fun removeSong(context: Context, songId: String): Boolean {
        val prefs = midiPrefs(context)
        val root = loadRootLocked(prefs)
        if (!root.has(songId)) return true
        root.remove(songId)
        return prefs.edit().putString(KEY, root.toString()).commit()
    }

    /** 删音色库：所有曲目里引用它的轨回退跟随全局。 */
    @Synchronized
    fun removeFont(context: Context, fontId: String): Boolean {
        val prefs = midiPrefs(context)
        val root = loadRootLocked(prefs)
        var changed = false
        for (songId in root.keys().asSequence().toList()) {
            val perSong = root.optJSONObject(songId) ?: continue
            for (channel in perSong.keys().asSequence().toList()) {
                if (perSong.optString(channel) == fontId) {
                    perSong.remove(channel)
                    changed = true
                }
            }
            if (perSong.length() == 0) root.remove(songId)
        }
        return if (changed) {
            prefs.edit().putString(KEY, root.toString()).commit()
        } else {
            true
        }
    }

    /** 曲库扫描后清掉不存在曲目（含回收站原路径保留）的残留。 */
    @Synchronized
    fun pruneUnknown(context: Context, validIds: Set<String>): Boolean {
        val prefs = midiPrefs(context)
        val root = loadRootLocked(prefs)
        var changed = false
        for (songId in root.keys().asSequence().toList()) {
            if (songId !in validIds) {
                root.remove(songId)
                changed = true
            }
        }
        return if (changed) {
            prefs.edit().putString(KEY, root.toString()).commit()
        } else {
            true
        }
    }

    private fun loadRootLocked(prefs: SharedPreferences): JSONObject {
        val raw = prefs.safeString(KEY, null) ?: return JSONObject()
        if (raw.isBlank()) return JSONObject()
        return try {
            JSONObject(raw)
        } catch (_: Exception) {
            if (CorruptDataBackup.backup(prefs, KEY, raw)) {
                prefs.edit().putString(KEY, "{}").commit()
            }
            JSONObject()
        }
    }
}
