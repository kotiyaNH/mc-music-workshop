package ci.kz.kotiya.mcmusic

import android.content.Context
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
            List(array.length()) { index ->
                val obj = array.getJSONObject(index)
                LibraryEntry(
                    id = obj.getString("id"),
                    displayName = obj.getString("name"),
                    noteCount = obj.optInt("notes"),
                    channelCount = obj.optInt("channels"),
                    durationSec = obj.optDouble("duration"),
                    addedAt = obj.optLong("at"),
                )
            }.filter { entry -> fileFor(context, entry.id).exists() }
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
        fileFor(context, id).writeBytes(bytes)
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
            .edit().putString(KEY_LIBRARY, array.toString()).apply()
    }

    fun recentExports(context: Context): List<ExportRecord> {
        val raw = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            .getString(KEY_EXPORTS, null) ?: return emptyList()
        return try {
            val array = JSONArray(raw)
            List(array.length()) { index ->
                val obj = array.getJSONObject(index)
                ExportRecord(
                    fileName = obj.getString("name"),
                    kindLabel = obj.optString("kind"),
                    at = obj.optLong("at"),
                )
            }.sortedByDescending { it.at }
        } catch (_: Exception) {
            emptyList()
        }
    }

    fun recordExport(context: Context, fileName: String, kindLabel: String) {
        val updated = (listOf(
            ExportRecord(fileName, kindLabel, System.currentTimeMillis()),
        ) + recentExports(context)).take(MAX_EXPORTS)
        val array = JSONArray()
        for (record in updated) {
            array.put(
                JSONObject()
                    .put("name", record.fileName)
                    .put("kind", record.kindLabel)
                    .put("at", record.at),
            )
        }
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            .edit().putString(KEY_EXPORTS, array.toString()).apply()
    }
}
