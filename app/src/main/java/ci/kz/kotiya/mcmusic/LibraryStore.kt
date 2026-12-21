package ci.kz.kotiya.mcmusic

import android.content.Context
import ci.kz.kotiya.mcmusic.engine.HIDDEN_BLOCK_PRESETS
import ci.kz.kotiya.mcmusic.engine.LayoutKind
import ci.kz.kotiya.mcmusic.engine.Sound
import java.io.File
import org.json.JSONArray
import org.json.JSONObject

/** 曲库条目：导入过的 MIDI 副本（filesDir/library/）+ 元信息。 */
data class LibraryEntry(
    val id: String,
    val displayName: String,
    val noteCount: Int,
    val channelCount: Int,
    val durationSec: Double,
    val addedAt: Long,
)

/** 最近导出记录。 */
data class ExportRecord(
    val fileName: String,
    val kindLabel: String,
    val at: Long,
    /** 导出文件完整路径（旧记录无此字段时为空）。 */
    val path: String = "",
)

/**
 * 曲库与最近导出持久化：MIDI 副本存 filesDir/library/<id>.mid，
 * 索引存 SharedPreferences JSON。全部本地，不联网。
 */
object LibraryStore {

    private const val PREFS = "mc_music_workshop"
    private const val KEY_LIBRARY = "library_entries"
    private const val KEY_EXPORTS = "recent_exports"
    private const val MAX_EXPORTS = 20

    private fun libraryDir(context: Context): File =
        File(context.filesDir, "library").apply { mkdirs() }

    fun entries(context: Context): List<LibraryEntry> {
        val raw = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            .getString(KEY_LIBRARY, null) ?: return emptyList()
        return try {
            val array = JSONArray(raw)
            // 逐条解析：单条损坏只跳过该条，不能让整个曲库看起来被清空，
            // 更不能在下次 add() 时把其余条目的索引一并覆盖掉。
            val parsed = ArrayList<LibraryEntry>()
            for (index in 0 until array.length()) {
                try {
                    val obj = array.getJSONObject(index)
                    val id = obj.optString("id")
                    val name = obj.optString("name")
                    if (id.isBlank() || name.isBlank()) continue
                    parsed.add(
                        LibraryEntry(
                            id = id,
                            displayName = name,
                            noteCount = obj.optInt("notes"),
                            channelCount = obj.optInt("channels"),
                            durationSec = obj.optDouble("duration"),
                            addedAt = obj.optLong("at"),
                        ),
                    )
                } catch (_: Exception) {
                    // 跳过损坏条目，其余照常显示。
                }
            }
            parsed.filter { entry -> fileFor(context, entry.id).exists() }
                .sortedByDescending { it.addedAt }
        } catch (_: Exception) {
            emptyList()
        }
    }

    fun fileFor(context: Context, id: String): File =
        File(libraryDir(context), "$id.mid")

    /** 把导入的 MIDI 存入曲库（同名同大小视为同一首，更新时间）。 */
    fun add(
        context: Context,
        displayName: String,
        bytes: ByteArray,
        noteCount: Int,
        channelCount: Int,
        durationSec: Double,
    ): LibraryEntry {
        val id = Integer.toHexString(
            (displayName + ":" + bytes.size + ":" + bytes.contentHashCode()).hashCode(),
        )
        // 原子写：先写临时文件再改名。进程被杀/断电时不会把同 id 的
        // 旧副本截断成半截文件，索引也不会指向坏文件。
        val target = fileFor(context, id)
        val temp = File(target.parentFile, "$id.mid.tmp")
        temp.writeBytes(bytes)
        if (!temp.renameTo(target)) {
            temp.copyTo(target, overwrite = true)
            temp.delete()
        }
        val entry = LibraryEntry(
            id = id,
            displayName = displayName,
            noteCount = noteCount,
            channelCount = channelCount,
            durationSec = durationSec,
            addedAt = System.currentTimeMillis(),
        )
        val updated = (entries(context).filter { it.id != id } + entry)
            .sortedByDescending { it.addedAt }
        saveEntries(context, updated)
        return entry
    }

    fun remove(context: Context, id: String) {
        fileFor(context, id).delete()
        saveEntries(context, entries(context).filter { it.id != id })
    }

    /** 一次清空：删全部副本并只写一次索引（逐条 remove 是 O(n^2) 重写）。 */
    fun clearAll(context: Context) {
        for (entry in entries(context)) {
            fileFor(context, entry.id).delete()
        }
        saveEntries(context, emptyList())
    }

    private fun saveEntries(context: Context, list: List<LibraryEntry>) {
        val array = JSONArray()
        for (entry in list) {
            array.put(
                JSONObject()
                    .put("id", entry.id)
                    .put("name", entry.displayName)
                    .put("notes", entry.noteCount)
                    .put("channels", entry.channelCount)
                    .put("duration", entry.durationSec)
                    .put("at", entry.addedAt),
            )
        }
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            .edit().putString(KEY_LIBRARY, array.toString()).commit()
    }

    fun recentExports(context: Context): List<ExportRecord> {
        val raw = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            .getString(KEY_EXPORTS, null) ?: return emptyList()
        return try {
            val array = JSONArray(raw)
            val parsed = ArrayList<ExportRecord>()
            for (index in 0 until array.length()) {
                try {
                    val obj = array.getJSONObject(index)
                    val name = obj.optString("name")
                    if (name.isBlank()) continue
                    parsed.add(
                        ExportRecord(
                            fileName = name,
                            kindLabel = obj.optString("kind"),
                            at = obj.optLong("at"),
                            path = obj.optString("path"),
                        ),
                    )
                } catch (_: Exception) {
                    // 跳过损坏条目。
                }
            }
            parsed.sortedByDescending { it.at }
        } catch (_: Exception) {
            emptyList()
        }
    }

    fun recordExport(
        context: Context,
        fileName: String,
        kindLabel: String,
        path: String = "",
    ) {
        val updated = (listOf(
            ExportRecord(fileName, kindLabel, System.currentTimeMillis(), path),
        ) + recentExports(context)).take(MAX_EXPORTS)
        val array = JSONArray()
        for (record in updated) {
            array.put(
                JSONObject()
                    .put("name", record.fileName)
                    .put("kind", record.kindLabel)
                    .put("at", record.at)
                    .put("path", record.path),
            )
        }
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            .edit().putString(KEY_EXPORTS, array.toString()).commit()
    }
}

/**
 * 上次会话状态：进程被系统回收/用户划掉后台后，重新打开能恢复到
 * 上次打开的曲目与全部编辑设置（曲目本体在曲库里，这里只存 id 与设置）。
 * 主题与音色包选择各自已有持久化，不在此重复。
 */
data class SessionState(
    val libraryId: String,
    val displayName: String,
    val mutedChannels: Set<Int>,
    val soloChannels: Set<Int>,
    val soundOverrides: Map<Int, Sound>,
    val channelVolumes: Map<Int, Double>,
    val transpose: Int,
    val speed: Float,
    val title: String,
    val structureName: String,
    val layoutKind: LayoutKind,
    val side: Int,
    val sideManual: Boolean,
    val exportFormatName: String,
    val commandStyleName: String = "FOLLOW",
    // 背包预置方块设置；旧会话没有这些字段时默认关闭、快捷栏第 1 格、数量 1。
    val inventoryPresetEnabled: Boolean = false,
    val inventoryPresetBlockId: String = "minecraft:structure_block",
    val inventoryPresetSlot: Int = 0,
    val inventoryPresetCount: Int = 1,
    val inventoryPresetStructureName: String = "",
    val showLibraryPane: Boolean,
    val showExportPane: Boolean,
    val injectSourcePath: String?,
    val playbackTick: Int,
)

object SessionStore {

    private const val PREFS = "mc_music_workshop"
    private const val KEY_SESSION = "last_session"

    fun save(context: Context, session: SessionState) {
        try {
            val obj = JSONObject()
                .put("libraryId", session.libraryId)
                .put("displayName", session.displayName)
                .put("muted", JSONArray(session.mutedChannels.toList()))
                .put("solo", JSONArray(session.soloChannels.toList()))
                .put(
                    "overrides",
                    JSONObject().apply {
                        for ((channel, sound) in session.soundOverrides) {
                            put(channel.toString(), sound.name)
                        }
                    },
                )
                .put(
                    "volumes",
                    JSONObject().apply {
                        for ((channel, volume) in session.channelVolumes) {
                            put(channel.toString(), volume)
                        }
                    },
                )
                .put("transpose", session.transpose)
                .put("speed", session.speed.toDouble())
                .put("title", session.title)
                .put("structureName", session.structureName)
                .put("layout", session.layoutKind.name)
                .put("side", session.side)
                .put("sideManual", session.sideManual)
                .put("exportFormat", session.exportFormatName)
                .put("commandStyle", session.commandStyleName)
                .put("presetEnabled", session.inventoryPresetEnabled)
                .put("presetBlockId", session.inventoryPresetBlockId)
                .put("presetSlot", session.inventoryPresetSlot)
                .put("presetCount", session.inventoryPresetCount)
                .put("presetStructureName", session.inventoryPresetStructureName)
                .put("showLibraryPane", session.showLibraryPane)
                .put("showExportPane", session.showExportPane)
                .put("injectSourcePath", session.injectSourcePath ?: "")
                .put("tick", session.playbackTick)
            context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
                .edit().putString(KEY_SESSION, obj.toString()).apply()
        } catch (_: Exception) {
            // 会话保存失败不影响使用，下次打开回到空状态。
        }
    }

    fun load(context: Context): SessionState? {
        val raw = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            .getString(KEY_SESSION, null) ?: return null
        return try {
            val obj = JSONObject(raw)
            val libraryId = obj.optString("libraryId")
            if (libraryId.isBlank()) return null
            fun intSet(key: String): Set<Int> {
                val array = obj.optJSONArray(key) ?: return emptySet()
                val result = HashSet<Int>()
                for (i in 0 until array.length()) result.add(array.optInt(i))
                return result
            }
            val overrides = HashMap<Int, Sound>()
            obj.optJSONObject("overrides")?.let { map ->
                val keys = map.keys()
                while (keys.hasNext()) {
                    val key = keys.next()
                    val channel = key.toIntOrNull() ?: continue
                    val sound = Sound.values()
                        .firstOrNull { it.name == map.optString(key) } ?: continue
                    overrides[channel] = sound
                }
            }
            val volumes = HashMap<Int, Double>()
            obj.optJSONObject("volumes")?.let { map ->
                val keys = map.keys()
                while (keys.hasNext()) {
                    val key = keys.next()
                    val channel = key.toIntOrNull() ?: continue
                    volumes[channel] = map.optDouble(key, 1.0).coerceIn(0.0, 1.0)
                }
            }
            SessionState(
                libraryId = libraryId,
                displayName = obj.optString("displayName"),
                mutedChannels = intSet("muted"),
                soloChannels = intSet("solo"),
                soundOverrides = overrides,
                channelVolumes = volumes,
                transpose = obj.optInt("transpose").coerceIn(-12, 12),
                speed = obj.optDouble("speed", 1.0).toFloat().coerceIn(0.5f, 2f),
                title = obj.optString("title"),
                structureName = obj.optString("structureName"),
                layoutKind = LayoutKind.values()
                    .firstOrNull { it.name == obj.optString("layout") }
                    ?: LayoutKind.DENSE,
                side = obj.optInt("side", 16).coerceIn(8, 32),
                sideManual = obj.optBoolean("sideManual"),
                exportFormatName = obj.optString("exportFormat"),
                commandStyleName = obj.optString("commandStyle", "FOLLOW"),
                inventoryPresetEnabled = obj.optBoolean("presetEnabled"),
                inventoryPresetBlockId = obj.optString(
                    "presetBlockId",
                    "minecraft:structure_block",
                ).takeIf { id -> HIDDEN_BLOCK_PRESETS.any { it.first == id } }
                    ?: "minecraft:structure_block",
                inventoryPresetSlot = obj.optInt("presetSlot").coerceIn(0, 35),
                inventoryPresetCount = obj.optInt("presetCount", 1).coerceIn(1, 64),
                inventoryPresetStructureName = obj.optString("presetStructureName"),
                showLibraryPane = obj.optBoolean("showLibraryPane", true),
                showExportPane = obj.optBoolean("showExportPane", true),
                injectSourcePath = obj.optString("injectSourcePath")
                    .takeIf { it.isNotBlank() },
                playbackTick = obj.optInt("tick").coerceAtLeast(0),
            )
        } catch (_: Exception) {
            null
        }
    }
}
