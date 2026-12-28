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

/**
 * 文件名是否像机器哈希（导入时源文件无名/被改成哈希的曲目）：
 * 直接委托 [CoreLibrary.isHashLikeTitle] 单一口径（含纯字母
 * hex 判定），两处各写一份必然漂移漏哈希。
 */
internal fun isHashLikeTitle(title: String): Boolean =
    CoreLibrary.isHashLikeTitle(title)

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

/**
 * 同步对账专用读：落盘原文损坏时返回 null（且不备份/不清空），
 * 调用方据此跳过别名对账、保留同步状态条目——绝不能把
 * 「读不出」当「用户删光了别名」写墓碑扩散到另一台。
 * 无数据返回空表；键归一化为文件名 id。
 */
internal fun loadLibraryAliasesOrNull(
    context: Context,
): Map<String, String>? = synchronized(aliasLock) {
    val prefs = context.getSharedPreferences(ALIAS_PREFS, Context.MODE_PRIVATE)
    // 裸读防 ClassCast：键被旧版/损坏数据存成别类型时
    // getString 抛异常进工坊首帧闪退；读不出按损坏处理
    // 返回 null，调用方跳过对账不扩散墓碑。
    val raw = runCatching { prefs.getString(ALIAS_KEY, null) }
        .getOrElse { return@synchronized null }
    if (raw.isNullOrBlank()) return@synchronized emptyMap()
    try {
        val obj = JSONObject(raw)
        val result = mutableMapOf<String, String>()
        for (key in obj.keys()) {
            val value = obj.optString(key, "")
            if (value.isNotBlank()) {
                result[CoreLibrary.normalizeId(key)] = value
            }
        }
        result
    } catch (_: Exception) {
        null
    }
}

private fun loadLibraryAliasesLocked(
    context: Context,
): Map<String, String> {
    val prefs = context.getSharedPreferences(ALIAS_PREFS, Context.MODE_PRIVATE)
    // 同上防 ClassCast 裸读闪退；类型损坏无原文可备份，
    // 回空表，下次写入即覆盖修复该键。
    val raw = runCatching { prefs.getString(ALIAS_KEY, null) }
        .getOrNull()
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
    // 同曲的全部旧键变体（文件名键/不同目录的绝对路径键）
    // 一并清：只清当前两种键，旧路径键读入归一化后会把
    // 已删/已改的别名复活。
    val normalized = CoreLibrary.normalizeId(songId)
    current.keys.removeAll { CoreLibrary.normalizeId(it) == normalized }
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

/**
 * 同步导入批量应用别名：[updates] 键为文件名 id（或旧路径，
 * 内部归一化），值 null/空白 = 清除别名。锁内重读整表、
 * 只改涉及的键（同曲旧键变体一并清，防复活）、commit
 * 同步落盘一次；返回是否落盘成功，失败调用方不得推进
 * 同步状态（重导同一包幂等补齐）。落盘键口径同
 * [updateLibraryAlias]（旧绝对路径，与 CoreLibrary 互读）。
 */
internal fun applyLibraryAliases(
    context: Context,
    updates: Map<String, String?>,
): Boolean = synchronized(aliasLock) {
    if (updates.isEmpty()) return@synchronized true
    val current = loadLibraryAliasesLocked(context).toMutableMap()
    for ((songId, alias) in updates) {
        val normalized = CoreLibrary.normalizeId(songId)
        if (normalized.isBlank()) continue
        current.keys.removeAll {
            CoreLibrary.normalizeId(it) == normalized
        }
        val value = alias?.trim().orEmpty()
        if (value.isNotEmpty()) {
            val persistedKey = java.io.File(
                java.io.File(context.filesDir, "MIDIPlayer"), normalized,
            ).absolutePath
            current[persistedKey] = value
        }
    }
    context.getSharedPreferences(ALIAS_PREFS, Context.MODE_PRIVATE)
        .edit()
        .putString(ALIAS_KEY, JSONObject(current).toString())
        .commit()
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

    /** 未命名曲目小字：原始文件名 + 大小 + 添加日期
     *  （与 core2 CoreTrack 同口径）；非未命名返回 null。 */
    fun unnamedDetailSubtitle(displayTitle: String): String? {
        if (displayTitle != "未命名曲目" &&
            !displayTitle.startsWith("未命名曲目 ")
        ) {
            return null
        }
        val parts = mutableListOf(id)
        val size = file?.let {
            runCatching { it.length() }.getOrDefault(0L)
        } ?: 0L
        if (size > 0L) {
            parts += ci.kz.kotiya.midiplayer.core2
                .coreFileSizeText(size)
        }
        val added = file?.let {
            ci.kz.kotiya.midiplayer.core2
                .coreFileAddedAtMillis(it)
        } ?: 0L
        if (added > 0L) {
            parts += ci.kz.kotiya.midiplayer.core2
                .coreAddedDateText(added) + " 添加"
        }
        return parts.joinToString(" · ")
    }

    /** 标题下方小字统一口径（同 CoreTrack.subtitleFor）。 */
    fun subtitleFor(displayTitle: String): String =
        unnamedDetailSubtitle(displayTitle) ?: subtitle
}

fun formatTime(seconds: Double): String {
    if (!seconds.isFinite() || seconds < 0) return "0:00"
    val total = minOf(seconds, 359_999_999.0).let {
        kotlin.math.round(it).toInt()
    }
    return String.format(java.util.Locale.US, "%d:%02d", total / 60, total % 60)
}

enum class RepeatMode { LIST, ONE, SHUFFLE }
