package ci.kz.kotiya.midiplayer

import android.content.Context
import ci.kz.kotiya.midiplayer.core2.CoreLibrary
import ci.kz.kotiya.midiplayer.core2.CoreTrack
import org.json.JSONObject

// 从 LibraryCoverWall.kt 原样抽出（安卓集成 C）：isHashLikeTitle/
// libraryDisplayNames/loadLibraryAliases 及配套 updateLibraryAlias
// （别名读写成对，漏搬则重命名功能丢失）。别名存储键不变：
// SharedPreferences "library_aliases" / 键 "aliases"（整表 JSON）。
// 依赖：Song（LibraryStore.kt）、CorruptDataBackup（DataStores.kt）。
// 注意：core2.CoreLibrary 伴生对象内也有 isHashLikeTitle（成员函数，
// 非顶层），与本文件根包顶层函数不冲突；同时 import 两者时须用
// 全限定名区分，现有 ui2 只 import 根包版。

// MARK: - 显示名（哈希名编号 + 别名）

private const val ALIAS_PREFS = "library_aliases"
private const val ALIAS_KEY = "aliases"

private val UUID_REGEX = Regex(
    "^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-" +
        "[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$",
)

/**
 * 文件名是否像机器哈希（导入时源文件无名/被改成哈希的曲目）：
 * 长十六进制、UUID、纯数字时间戳、长 base64 式令牌。含中文或
 * 空格的一律视为真名，不误伤正常曲名。
 */
internal fun isHashLikeTitle(title: String): Boolean {
    val t = title.trim()
    if (t.isEmpty()) return true
    if (t.any { it.code > 127 }) return false
    if (t.contains(' ')) return false
    if (UUID_REGEX.matches(t)) return true
    val hex = t.all {
        it in '0'..'9' || it in 'a'..'f' || it in 'A'..'F'
    }
    if (hex && t.length >= 16 &&
        t.any { it.isDigit() } && t.any { it.isLetter() }
    ) {
        return true
    }
    if (t.all { it.isDigit() } && t.length >= 10) return true
    return t.length >= 24 &&
        t.all { it.isLetterOrDigit() || it == '-' || it == '_' } &&
        t.any { it.isDigit() } &&
        t.any { it.isUpperCase() } &&
        t.any { it.isLowerCase() }
}

/**
 * 每首曲的显示名，与曲库/走带/搜索/中控同一口径：直接委托
 * [CoreLibrary.displayTitles]（别名 > 去哈希前缀原名 > 按归一化
 * 文件名排序编号「未命名曲目 N」）。旧实现不剥哈希前缀、
 * 别名按绝对路径键查文件名 id，工坊会裸露哈希且别名对不上。
 * [aliases] 键可为文件名或旧绝对路径，内部归一化。
 */
internal fun libraryDisplayNames(
    songs: List<Song>,
    aliases: Map<String, String>,
): Map<String, String> = CoreLibrary.displayTitles(
    songs.map { song ->
        CoreTrack(
            id = song.id,
            title = song.title,
            file = song.file ?: java.io.File(song.id),
            duration = song.duration,
            channelCount = song.channelCount,
            noteCount = song.noteCount,
        )
    },
    aliases,
)

// 别名读写锁：整表 JSON 单键存储，读-改-写必须串行，
// 否则封面墙与工坊等两处并发改名会互相冲掉对方的新别名。
private val aliasLock = Any()

/**
 * 别名表（键归一化为文件名 id，与 CoreLibrary 内存口径一致；
 * 落盘仍是旧绝对路径键，两种键读入都认）。
 */
internal fun loadLibraryAliases(context: Context): Map<String, String> =
    synchronized(aliasLock) {
        loadLibraryAliasesLocked(context).entries
            .associate { CoreLibrary.normalizeId(it.key) to it.value }
    }

private fun loadLibraryAliasesLocked(
    context: Context,
): Map<String, String> {
    val prefs = context.getSharedPreferences(ALIAS_PREFS, Context.MODE_PRIVATE)
    val raw = prefs.getString(ALIAS_KEY, null)
    if (raw.isNullOrBlank()) return emptyMap()
    return try {
        val obj = JSONObject(raw)
        val result = mutableMapOf<String, String>()
        for (key in obj.keys()) {
            val value = obj.optString(key, "")
            if (value.isNotBlank()) result[key] = value
        }
        result
    } catch (_: Exception) {
        // 损坏先备份再清空，与 PlaybackMemory 同口径，不无声冲掉原文
        CorruptDataBackup.backup(prefs, ALIAS_KEY, raw)
        prefs.edit().putString(ALIAS_KEY, "{}").commit()
        emptyMap()
    }
}


/**
 * 单曲别名更新：锁内重读最新整表、只改这一键、同步落盘，
 * 返回合并后的最新表供 UI 刷新。[alias] 为 null/空白 = 恢复默认名。
 * 别名仍以本机路径 id 为键：文件被移动/改名后别名失效
 * （需 LibraryStore.migrate 钩子同步迁移，属其他文件任务）；
 * 已删曲目的别名不清理——回收站恢复后同路径别名应保留。
 */
internal fun updateLibraryAlias(
    context: Context,
    songId: String,
    alias: String?,
): Map<String, String> = synchronized(aliasLock) {
    val current = loadLibraryAliasesLocked(context).toMutableMap()
    // 落盘键统一旧绝对路径口径（与 CoreLibrary.saveAliases 互读）：
    // 传文件名 id 时补曲库目录，传绝对路径原样；同曲旧文件名键一并清。
    val persistedKey = if ('/' in songId || '\\' in songId) {
        songId
    } else {
        java.io.File(
            java.io.File(context.filesDir, "MIDIPlayer"), songId,
        ).absolutePath
    }
    current.remove(CoreLibrary.normalizeId(songId))
    val value = alias?.trim().orEmpty()
    if (value.isEmpty()) {
        current.remove(persistedKey)
    } else {
        current[persistedKey] = value
    }
    context.getSharedPreferences(ALIAS_PREFS, Context.MODE_PRIVATE)
        .edit()
        .putString(ALIAS_KEY, JSONObject(current).toString())
        .commit()
    // 返回归一化键表，与 loadLibraryAliases 口径一致供 UI 直接查。
    current.entries.associate {
        CoreLibrary.normalizeId(it.key) to it.value
    }
}

/** 旧 Song 模型：工坊/同步/LibraryNames 仍用，字段与旧版一致。 */
data class Song(
    val id: String,
    val title: String,
    val file: java.io.File?,
    val duration: Double,
    val channelCount: Int,
    val noteCount: Int,
) {
    val subtitle: String
        get() = "${formatTime(duration)} · $channelCount 通道 · $noteCount 音符"
}

fun formatTime(seconds: Double): String {
    if (!seconds.isFinite() || seconds < 0) return "0:00"
    val total = minOf(seconds, 359_999_999.0).let {
        kotlin.math.round(it).toInt()
    }
    return String.format(java.util.Locale.US, "%d:%02d", total / 60, total % 60)
}

enum class RepeatMode { LIST, ONE, SHUFFLE }
