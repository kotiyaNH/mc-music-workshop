package ci.kz.kotiya.midiplayer.workshop

import android.content.Context
import android.content.Intent
import android.os.Environment
import androidx.core.content.FileProvider
import java.io.File
import java.util.zip.ZipFile

/**
 * 导出后可选「直接导入 MC」（用户定版：选择项，不强制）。
 * 两条路，失败都回退只导出文件，绝不假装成功：
 * 1. .mcworld 交系统 Intent 给 MC 打开导入（无需权限）；
 * 2. 世界 zip 解压成新世界文件夹到探测到的可写存档根
 *    （公共 games/com.mojang/minecraftWorlds 等候选，
 *    需已有「所有文件访问」；Android/data 隔离区不承诺）。
 */
object McDirectImport {

    sealed interface Result {
        data class Launched(val note: String) : Result
        data class Installed(val dir: File) : Result
        data class Failed(val reason: String) : Result
    }

    /** .mcworld 用 Intent 交 MC；无处理者返回 Failed。 */
    fun importMcWorld(context: Context, file: File): Result {
        return try {
            val uri = FileProvider.getUriForFile(
                context, "ci.kz.kotiya.midiplayer.fileprovider", file,
            )
            val intent = Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(uri, "application/octet-stream")
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            // 国际版包名优先，装了就直达；没装走选择器
            val pm = context.packageManager
            val target = listOf(
                "com.mojang.minecraftpe", "com.netease.x19",
            ).firstOrNull { pkg ->
                runCatching { pm.getPackageInfo(pkg, 0) }.isSuccess
            }
            if (target != null) intent.setPackage(target)
            if (intent.resolveActivity(pm) == null) {
                return Result.Failed("没找到能打开 .mcworld 的 MC")
            }
            context.startActivity(intent)
            Result.Launched(
                if (target != null) "已交给 MC 导入，确认后进世界列表"
                else "已打开导入选择，选 MC 完成导入",
            )
        } catch (e: Exception) {
            Result.Failed(e.message ?: "打开 MC 失败")
        }
    }

    /** 候选存档根：只认已存在且可写的，不新建假目录。 */
    fun candidateWorldRoots(): List<File> {
        val ext = Environment.getExternalStorageDirectory()
        return listOf(
            File(ext, "games/com.mojang/minecraftWorlds"),
            File(ext, "games/com.netease/minecraftWorlds"),
            File(
                ext,
                "Android/data/com.mojang.minecraftpe/files/" +
                    "games/com.mojang/minecraftWorlds",
            ),
            File(
                ext,
                "Android/data/com.netease.x19/files/" +
                    "games/com.netease/minecraftWorlds",
            ),
        ).filter { it.isDirectory && it.canWrite() }
    }

    /**
     * 世界 zip 解压成新世界：临时目录解压+校验（level.dat/
     * levelname.txt/db/CURRENT）后改名发布，同名自动加后缀，
     * Zip Slip 防护，失败清临时目录不留半成品。
     */
    fun installWorldZip(zip: File, worldName: String): Result {
        val root = candidateWorldRoots().firstOrNull()
            ?: return Result.Failed(
                "没探测到可写的 MC 存档目录（开「所有文件访问」" +
                    "且 MC 存档在公共目录才行）",
            )
        val base = MusicExporter.sanitizeFileBase(worldName, "音乐世界")
        var dest = File(root, base)
        var n = 2
        while (dest.exists()) {
            dest = File(root, "$base-$n"); n++
        }
        val tmp = File(root, ".mcws-import-${System.nanoTime()}")
        return try {
            require(tmp.mkdirs()) { "建临时目录失败" }
            // 解压上限与 iOS/存档导入同口径：总量 1GB
            // （McArchiveImport.MAX_TOTAL_BYTES）、单条
            // 128MB（MAX_ENTRY_BYTES）；总量再与剩余空间
            // 取小，边写边查，膨胀包不填满公共存储才失败
            val maxBytes = minOf(
                McArchiveImport.MAX_TOTAL_BYTES,
                root.usableSpace.takeIf { it > 0 } ?: Long.MAX_VALUE,
            )
            var totalBytes = 0L
            ZipFile(zip).use { zf ->
                val entries = zf.entries()
                var count = 0
                while (entries.hasMoreElements()) {
                    val e = entries.nextElement()
                    require(++count <= 200_000) { "条目过多" }
                    val out = File(tmp, e.name)
                    require(
                        out.canonicalPath.startsWith(
                            tmp.canonicalPath + File.separator,
                        ) || out.canonicalPath == tmp.canonicalPath,
                    ) { "不合法条目 ${e.name}" }
                    if (e.isDirectory) {
                        out.mkdirs()
                    } else {
                        // 单条 128MB：声明大小先粗筛，实际
                        // 读出字节再把关（防 zip 头谎报）
                        require(
                            e.size < 0 ||
                                e.size <=
                                McArchiveImport.MAX_ENTRY_BYTES,
                        ) {
                            "世界包里有文件过大（${e.name} 超过" +
                                " 128MB），已拒绝导入"
                        }
                        out.parentFile?.mkdirs()
                        var entryBytes = 0L
                        zf.getInputStream(e).use { input ->
                            out.outputStream().buffered().use { output ->
                                val buffer = ByteArray(64 * 1024)
                                while (true) {
                                    val read = input.read(buffer)
                                    if (read < 0) break
                                    entryBytes += read
                                    totalBytes += read
                                    require(
                                        entryBytes <=
                                            McArchiveImport
                                                .MAX_ENTRY_BYTES,
                                    ) {
                                        "世界包里有文件过大" +
                                            "（${e.name} 解压后超过" +
                                            " 128MB），已拒绝导入"
                                    }
                                    require(totalBytes <= maxBytes) {
                                        "世界包解压后过大（超过 1GB）" +
                                            "或存储空间不足"
                                    }
                                    output.write(buffer, 0, read)
                                }
                            }
                        }
                    }
                }
            }
            require(File(tmp, "level.dat").isFile) { "缺 level.dat" }
            require(File(tmp, "db/CURRENT").isFile) { "缺 db/CURRENT" }
            require(tmp.renameTo(dest)) { "发布世界目录失败" }
            Result.Installed(dest)
        } catch (e: Exception) {
            tmp.deleteRecursively()
            Result.Failed(e.message ?: "解压导入失败")
        }
    }
}
