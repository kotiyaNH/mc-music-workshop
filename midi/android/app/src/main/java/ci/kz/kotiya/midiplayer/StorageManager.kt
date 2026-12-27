package ci.kz.kotiya.midiplayer

import android.content.Context
import java.io.File

/**
 * 管理空间（27.8.23）：只统计/清理白名单缓存。
 * 曲库 filesDir/MIDIPlayer（含回收站）、用户存档、
 * 自定义封面 filesDir/covers、用户导入音色
 * filesDir/soundfonts 永不在任何分类内。
 */
enum class StorageCategory(
    val title: String,
    val detail: String,
    val defaultSelected: Boolean,
) {
    COVERS("封面缓存", "安卓封面实时绘制，无磁盘缓存；自定义封面不删", true),
    IMPORT_TEMP("导入临时文件", "存档解包、在线与分享导入的中间文件", true),
    EXPORT_TEMP("预览与导出临时文件", "分享、批量导出留下的临时副本", true),
    EXPORT_RECORDS("导出记录", "只清记录列表，已导出文件不受影响", false),
    DOWNLOADED_SOUND_FONTS(
        "已下载音色库",
        "按需下载的大库，删后要重新下载；导入的音色不删",
        false,
    ),
    LOGS("诊断日志", "本机诊断日志", true),
}

data class StorageItem(
    val category: StorageCategory,
    val bytes: Long,
    val fileCount: Int,
)

object StorageManager {
    /** 每类白名单根；记录/封面无文件根单独处理。 */
    private fun roots(
        context: Context,
        category: StorageCategory,
    ): List<File> {
        val cache = context.cacheDir
        return when (category) {
            StorageCategory.COVERS -> emptyList()
            StorageCategory.IMPORT_TEMP -> listOf(
                File(cache, "mc-archive-imports"),
                File(cache, "online-import"),
                File(cache, "shared-archives"),
                File(cache, "library-sync-"),
            )
            StorageCategory.EXPORT_TEMP -> listOf(
                File(cache, "exports"),
                File(cache, "ui2_wallpaper_import.tmp"),
            )
            StorageCategory.EXPORT_RECORDS -> emptyList()
            StorageCategory.DOWNLOADED_SOUND_FONTS -> listOf(
                File(context.filesDir, "soundfonts-downloaded"),
            )
            StorageCategory.LOGS -> listOf(
                File(context.filesDir, "logs"),
            )
        }
    }

    /** 以 - 结尾的根按 cacheDir 顶层名前缀匹配。 */
    private fun matched(
        context: Context,
        category: StorageCategory,
    ): List<File> {
        val out = mutableListOf<File>()
        for (root in roots(context, category)) {
            if (root.name.endsWith("-")) {
                root.parentFile?.listFiles()
                    ?.filter { it.name.startsWith(root.name) }
                    ?.let { out += it }
            } else if (root.exists()) {
                out += root
            }
        }
        return out
    }

    private fun measure(file: File): Pair<Long, Int> {
        if (!file.exists()) return 0L to 0
        if (file.isFile) return file.length() to 1
        var bytes = 0L
        var files = 0
        file.walkTopDown().forEach {
            if (it.isFile) {
                bytes += it.length()
                files++
            }
        }
        return bytes to files
    }

    fun scan(context: Context): List<StorageItem> {
        val app = context.applicationContext
        return StorageCategory.entries.map { category ->
            when (category) {
                StorageCategory.COVERS ->
                    StorageItem(category, 0L, 0)
                StorageCategory.EXPORT_RECORDS -> {
                    val raw = app.getSharedPreferences(
                        "midi_player", Context.MODE_PRIVATE,
                    ).getString("export_history", null)
                    StorageItem(
                        category,
                        raw?.toByteArray(Charsets.UTF_8)
                            ?.size?.toLong() ?: 0L,
                        ExportHistoryStore.load(app).size,
                    )
                }
                else -> {
                    var bytes = 0L
                    var files = 0
                    for (file in matched(app, category)) {
                        val m = measure(file)
                        bytes += m.first
                        files += m.second
                    }
                    StorageItem(category, bytes, files)
                }
            }
        }
    }

    /** 清理所选分类，返回实际释放字节（清前-清后）。 */
    fun clear(
        context: Context,
        selected: Set<StorageCategory>,
    ): Long {
        val app = context.applicationContext
        val before = scan(app)
            .filter { it.category in selected }
            .sumOf { it.bytes }
        for (category in selected) {
            when (category) {
                StorageCategory.COVERS -> Unit
                StorageCategory.EXPORT_RECORDS ->
                    ExportHistoryStore.clear(app)
                StorageCategory.LOGS -> AppLog.clear()
                else -> for (file in matched(app, category)) {
                    if (file.isDirectory) {
                        // 前缀临时目录整棵删；固定根清孩子留根
                        if (file.parentFile == app.cacheDir &&
                            file.name.startsWith("library-sync-")
                        ) {
                            file.deleteRecursively()
                        } else {
                            file.listFiles()?.forEach {
                                it.deleteRecursively()
                            }
                        }
                    } else {
                        file.delete()
                    }
                }
            }
        }
        val after = scan(app)
            .filter { it.category in selected }
            .sumOf { it.bytes }
        return maxOf(before - after, 0L)
    }

    fun formatBytes(bytes: Long): String = when {
        bytes >= 1024L * 1024 * 1024 ->
            "%.2f GB".format(bytes / 1073741824.0)
        bytes >= 1024L * 1024 ->
            "%.1f MB".format(bytes / 1048576.0)
        bytes >= 1024L -> "%.1f KB".format(bytes / 1024.0)
        else -> "$bytes B"
    }
}
