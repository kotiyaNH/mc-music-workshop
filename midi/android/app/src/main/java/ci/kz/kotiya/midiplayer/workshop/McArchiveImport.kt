package ci.kz.kotiya.midiplayer.workshop

import java.io.File
import java.io.FileOutputStream
import java.io.OutputStream
import java.io.RandomAccessFile
import java.security.MessageDigest
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.zip.ZipEntry
import java.util.zip.ZipFile
import java.util.zip.ZipOutputStream

/** 存档压缩包导入/打包/加密变换的人话错误，UI 直接展示 message。 */
class McArchiveException(message: String, cause: Throwable? = null) :
    Exception(message, cause)

/**
 * 存档进来时的加密状态（只读 db 文件头判定，不改磁盘），
 * 与 iOS WCMcSaveEncryptionState 同口径。
 */
enum class McSaveEncryptionState(val label: String) {
    /** db 范围内活文件全为网易加密。 */
    ENCRYPTED("网易加密"),

    /** db 范围内活文件全为解密明文。 */
    PLAIN("解密明文"),

    /** 一部分加密、一部分明文（中断/手工处理过）。 */
    MIXED("加密/明文混合"),

    /** 旧版 AES 加密（魔数 0x901D3001），无法处理。 */
    OLD_ENCRYPTED("旧版加密"),

    /** 没有 db/CURRENT。 */
    NO_DATABASE("无数据库"),

    /** 读不到文件头或文件数异常，状态不明。 */
    UNREADABLE("状态不明"),
}

/**
 * MC 存档压缩包导入核心（安卓同步 iOS 27.4.8 存档包导入，
 * 路径口径写对：容器与目标两边都取 canonicalPath 再比，
 * 不复制 iOS 曾出现的两边口径不一致 bug）。
 *
 * - [importArchive]：校验 zip、限额流式解压到新容器目录，
 *   递归找 level.dat 存档并探测加密状态；失败清容器，
 *   不留半成品。
 * - [repackage]：按存档当前加密状态原样打包（不加解密），
 *   写后回读校验。
 * - [transformEncryption]：整份备份 + 逐文件原子替换 +
 *   失败全回滚，把 db 统一到目标加密状态。
 *
 * 加解密字节变换全部复用 [SaveCrypto]，本文件不另写一份。
 */
object McArchiveImport {

    /**
     * zip 条目数上限（含目录项与被跳过的条目），与 iOS
     * WorkshopArchiveImport.maxEntries 同口径（zip32 中央
     * 目录 u16 真实上限）。
     */
    const val MAX_ENTRIES = 65_534

    /**
     * 单条目解压后上限 128MB，与 iOS WCZip.maxInflatedBytes
     * 同口径；声明大小先粗筛，实际读出字节再把关。
     */
    const val MAX_ENTRY_BYTES = 128L * 1024 * 1024

    /**
     * 全部条目解压后总量上限 1GB，与 iOS maxTotalBytes
     * 同口径；声明总量先粗筛，实际读出字节再把关。
     */
    const val MAX_TOTAL_BYTES = 1024L * 1024 * 1024

    /** 导入缓存（容器父目录）总占用上限，超限按最久未用清理。 */
    const val CACHE_MAX_BYTES = 2L * 1024 * 1024 * 1024

    /** 导入缓存容器过期时长：超过 7 天未用的旧容器清理。 */
    const val CACHE_MAX_AGE_MS = 7L * 24 * 60 * 60 * 1000

    /** 找存档的递归深度上限（容器根为第 0 层）。 */
    const val MAX_SEARCH_DEPTH = 6

    /** 一个包里最多认的存档数，防异常包拖死列表。 */
    const val MAX_SAVES = 200

    /** 导出子目录名（与 iOS 一致），打包时排除。 */
    const val EXPORT_FOLDER_NAME = "MC音乐工坊导出"

    private const val MAX_DB_FILES = 10_000
    private const val MAX_CURRENT_BYTES = 64 * 1024
    private const val MAX_MANIFEST_BYTES = 16 * 1024 * 1024
    private const val BUFFER_SIZE = 64 * 1024

    /** 发现的一个存档：目录、显示名、加密状态（含中文 label）。 */
    data class SaveEntry(
        val dir: File,
        val name: String,
        val encryptionState: McSaveEncryptionState,
    ) {
        val encryptionLabel: String get() = encryptionState.label
    }

    /** 导入结果：解压容器目录、压缩包名、包内全部存档。 */
    data class ImportResult(
        val container: File,
        val archiveName: String,
        val saves: List<SaveEntry>,
    )

    /** 打包结果：输出文件、条目数、未压缩总字节、跳过的符号链接数。 */
    data class RepackageResult(
        val outFile: File,
        val entryCount: Int,
        val totalBytes: Long,
        val skippedSymlinks: Int,
    )

    /**
     * 加密变换回执。[skipped] 为 true 表示进来时已是目标
     * 状态、未写任何文件（[backupDir] 为 null）。
     */
    data class TransformResult(
        val skipped: Boolean,
        val changedFiles: List<String>,
        val backupDir: File?,
        val stateBefore: McSaveEncryptionState,
        val stateAfter: McSaveEncryptionState,
        val message: String,
        /** WAL 非空警告（只警告不拒绝，与 iOS 同口径）；无则 null。 */
        val warning: String? = null,
    )

    // ---------------------------------------------------------------
    // 导入：校验 + 限额解压 + 找存档
    // ---------------------------------------------------------------

    /**
     * 把存档压缩包 [zipFile] 解压到 [containerParent] 下新建
     * 的容器目录（以包名命名、同名加后缀），找出包内全部
     * 存档。任一步失败抛 [McArchiveException] 并删除容器，
     * 不留半成品；原压缩包不改动。
     */
    fun importArchive(zipFile: File, containerParent: File): ImportResult {
        if (!zipFile.isFile) {
            throw McArchiveException("找不到要导入的压缩包文件，请重新选择。")
        }
        requireZipMagic(zipFile)
        if (!containerParent.isDirectory && !containerParent.mkdirs()) {
            throw McArchiveException("无法创建导入目录，请检查存储空间后重试。")
        }
        // 导入缓存只进不出会涨到数 GB：每次导入前先清理
        // 过期/超限的旧容器（保留最新一个，可能正被 UI 展示）。
        pruneImportCache(containerParent)
        val archiveName = zipFile.nameWithoutExtension
            .ifBlank { "导入存档" }
        val container = uniqueChildDir(
            containerParent, sanitizeDirName(archiveName),
        )
        try {
            if (!container.mkdirs()) {
                throw McArchiveException("无法创建导入目录，请检查存储空间后重试。")
            }
            extractZip(zipFile, container)
            val saves = findSaves(container, archiveName)
            if (saves.isEmpty()) {
                throw McArchiveException(
                    "压缩包里没找到 MC 存档（没有 level.dat），" +
                        "请确认选的是存档包而不是行为包/资源包。",
                )
            }
            // 刷新 mtime 标记最近使用，缓存清理按此做 LRU。
            container.setLastModified(System.currentTimeMillis())
            return ImportResult(container, archiveName, saves)
        } catch (e: McArchiveException) {
            container.deleteRecursively()
            throw e
        } catch (e: Exception) {
            container.deleteRecursively()
            throw McArchiveException(
                "导入压缩包失败：${e.message ?: "文件可能已损坏"}",
                e,
            )
        }
    }

    /** 缓存清理结果：删掉的容器数与释放字节数。 */
    data class PruneResult(val removedDirs: Int, val freedBytes: Long)

    /**
     * 清理导入缓存：[containerParent] 下每个子目录是一个
     * 导入容器。规则（[importArchive] 每次导入前自动调用，
     * 也可单独调用）：
     * - 最新修改的一个容器永不删（可能正被 UI 展示/操作）；
     * - 其余容器超过 [maxAgeMs] 未用直接删（过期清理）；
     * - 剩余总占用超过 [maxBytes] 时按最久未用（mtime
     *   最旧）逐个删，直到压回上限内（LRU）。
     * 只删直接子目录，不动父目录里的普通文件；删除失败
     * 的容器跳过不抛错，下次导入再试。
     */
    fun pruneImportCache(
        containerParent: File,
        maxBytes: Long = CACHE_MAX_BYTES,
        maxAgeMs: Long = CACHE_MAX_AGE_MS,
        nowMs: Long = System.currentTimeMillis(),
    ): PruneResult {
        val dirs = containerParent.listFiles()
            ?.filter { it.isDirectory }
            ?.sortedByDescending { it.lastModified() }
            ?: return PruneResult(0, 0)
        if (dirs.size <= 1) return PruneResult(0, 0)
        var removed = 0
        var freed = 0L
        // 第一个（最新）保留，其余先过过期线
        val survivors = mutableListOf(dirs.first())
        for (dir in dirs.drop(1)) {
            if (nowMs - dir.lastModified() > maxAgeMs) {
                val size = dirSizeBytes(dir)
                if (dir.deleteRecursively()) {
                    removed++
                    freed += size
                } else {
                    survivors.add(dir)
                }
            } else {
                survivors.add(dir)
            }
        }
        // 再按 LRU 压总占用：从最旧的非最新容器开始删
        val sizes = survivors.associateWith { dirSizeBytes(it) }
        var total = sizes.values.sum()
        val oldestFirst = survivors.drop(1)
            .sortedBy { it.lastModified() }
        for (dir in oldestFirst) {
            if (total <= maxBytes) break
            val size = sizes[dir] ?: 0L
            if (dir.deleteRecursively()) {
                removed++
                freed += size
                total -= size
            }
        }
        return PruneResult(removed, freed)
    }

    /** 目录总占用（递归求和，读不到的按 0 计，不抛错）。 */
    private fun dirSizeBytes(dir: File): Long {
        var total = 0L
        val stack = mutableListOf(dir)
        while (stack.isNotEmpty()) {
            val current = stack.removeAt(stack.lastIndex)
            val children = current.listFiles() ?: continue
            for (child in children) {
                if (child.isDirectory) {
                    stack.add(child)
                } else {
                    total += child.length()
                }
            }
        }
        return total
    }

    /** zip 魔数校验：PK\x03\x04（普通）/ PK\x05\x06（空包）/ PK\x07\x08（分卷标记）。 */
    private fun requireZipMagic(zipFile: File) {
        val head = ByteArray(4)
        var got = 0
        try {
            zipFile.inputStream().use { input ->
                while (got < head.size) {
                    val n = input.read(head, got, head.size - got)
                    if (n < 0) break
                    got += n
                }
            }
        } catch (e: Exception) {
            throw McArchiveException("读不了这个压缩包文件，请重新选择。", e)
        }
        val ok = got == 4 && head[0] == 'P'.code.toByte() &&
            head[1] == 'K'.code.toByte() &&
            ((head[2] == 3.toByte() && head[3] == 4.toByte()) ||
                (head[2] == 5.toByte() && head[3] == 6.toByte()) ||
                (head[2] == 7.toByte() && head[3] == 8.toByte()))
        if (!ok) {
            throw McArchiveException(
                "这不是 zip 压缩包（文件头不是 PK），" +
                    "请确认选的是 .zip/.mcworld 存档包。",
            )
        }
    }

    /**
     * 流式解压到 [container]，全程限额与 Zip Slip 防护：
     * - 条目数、单条目、总量上限都按实际读出的字节计数，
     *   不只信 zip 头里声明的大小（防 zip bomb 谎报）；
     * - 拒绝绝对路径与 `..` 组件；
     * - 目标 canonicalPath 必须落在容器 canonicalPath 内，
     *   两边同取 canonical（解析符号链接）再比，口径一致；
     * - 跳过 __MACOSX 与目录项；
     * - 重复条目（净化后同路径的第二个文件条目）直接拒绝，
     *   与 iOS 同口径：游戏取哪条不确定，不许后写覆盖先写；
     * - 符号链接条目按普通文件写：java.util.zip.ZipFile
     *   不暴露 Unix 链接属性、我们也从不创建链接，链接
     *   条目的内容（目标路径文本）只会落成普通文件，
     *   天然不会穿出容器。
     */
    private fun extractZip(zipFile: File, container: File) {
        val containerCanonical = container.canonicalFile
        val containerPrefix = containerCanonical.path + File.separator
        var entryCount = 0
        var totalBytes = 0L
        var declaredTotalBytes = 0L
        val seenPaths = HashSet<String>()
        val buffer = ByteArray(BUFFER_SIZE)
        try {
            ZipFile(zipFile).use { zf ->
                val entries = zf.entries()
                while (entries.hasMoreElements()) {
                    val entry = entries.nextElement()
                    entryCount++
                    if (entryCount > MAX_ENTRIES) {
                        throw McArchiveException(
                            "压缩包条目太多（超过 $MAX_ENTRIES 个），已拒绝导入。",
                        )
                    }
                    val rawName = entry.name
                    if (rawName == "__MACOSX" ||
                        rawName.startsWith("__MACOSX/")
                    ) {
                        continue
                    }
                    val normalized = normalizeEntryName(rawName)
                        ?: continue // 纯目录/空名条目，跳过
                    // 声明大小先粗筛，实际计数在下面流式把关
                    if (entry.size > MAX_ENTRY_BYTES) {
                        throw McArchiveException(
                            "压缩包里有文件过大（${entry.name} 超过 128MB），已拒绝导入。",
                        )
                    }
                    if (entry.size > 0) {
                        declaredTotalBytes += entry.size
                        if (declaredTotalBytes > MAX_TOTAL_BYTES) {
                            throw McArchiveException(
                                "压缩包解压后过大（超过 1GB），已拒绝导入。",
                            )
                        }
                    }
                    // 重复条目拒绝（目录项不算，净化后同路径才算）
                    if (!entry.isDirectory &&
                        !seenPaths.add(normalized)
                    ) {
                        throw McArchiveException(
                            "压缩包里有重复条目（${entry.name}），已拒绝导入。",
                        )
                    }
                    val target = File(containerCanonical, normalized)
                    val targetCanonical = target.canonicalPath
                    if (!targetCanonical.startsWith(containerPrefix)) {
                        throw McArchiveException(
                            "压缩包里有不安全的路径（${entry.name}），已拒绝导入。",
                        )
                    }
                    if (entry.isDirectory) continue
                    if (target.isDirectory) {
                        throw McArchiveException(
                            "压缩包结构冲突（${entry.name} 与目录同名），已拒绝导入。",
                        )
                    }
                    val parent = target.parentFile
                    if (parent != null && !parent.isDirectory &&
                        !parent.mkdirs()
                    ) {
                        throw McArchiveException(
                            "解压时创建目录失败，请检查存储空间后重试。",
                        )
                    }
                    var entryBytes = 0L
                    zf.getInputStream(entry).use { input ->
                        target.outputStream().buffered().use { output ->
                            while (true) {
                                val n = input.read(buffer)
                                if (n < 0) break
                                entryBytes += n
                                totalBytes += n
                                if (entryBytes > MAX_ENTRY_BYTES) {
                                    throw McArchiveException(
                                        "压缩包里有文件过大" +
                                            "（${entry.name} 解压后超过 128MB），已拒绝导入。",
                                    )
                                }
                                if (totalBytes > MAX_TOTAL_BYTES) {
                                    throw McArchiveException(
                                        "压缩包解压后过大（超过 1GB），已拒绝导入。",
                                    )
                                }
                                output.write(buffer, 0, n)
                            }
                        }
                    }
                }
            }
        } catch (e: McArchiveException) {
            throw e
        } catch (e: Exception) {
            throw McArchiveException(
                "压缩包解压失败，文件可能已损坏：${e.message ?: "未知错误"}",
                e,
            )
        }
    }

    /**
     * 条目名净化：反斜杠按分隔符处理，拒绝绝对路径
     * （`/` 开头或盘符）与 `..` 组件，滤掉空/`.` 组件。
     * 返回 null 表示没有实际文件路径（目录项），调用方跳过。
     */
    private fun normalizeEntryName(rawName: String): String? {
        if (rawName.contains('\u0000')) {
            throw McArchiveException("压缩包里有不安全的路径，已拒绝导入。")
        }
        val unified = rawName.replace('\\', '/')
        if (unified.startsWith("/") ||
            Regex("^[A-Za-z]:").containsMatchIn(unified)
        ) {
            throw McArchiveException(
                "压缩包里有不安全的绝对路径（$rawName），已拒绝导入。",
            )
        }
        val parts = unified.split('/').filter { it.isNotEmpty() && it != "." }
        if (parts.any { it == ".." }) {
            throw McArchiveException(
                "压缩包里有不安全的路径（$rawName），已拒绝导入。",
            )
        }
        if (parts.isEmpty()) return null
        return parts.joinToString("/")
    }

    /**
     * 在 [container] 内找全部存档：包根、单层子目录、
     * minecraftWorlds 子层都覆盖，统一用递归 ≤[MAX_SEARCH_DEPTH]
     * 层找 level.dat 实现，按 canonicalPath 去重。跳过
     * db/行为包/资源包/导出/备份目录，不在里面误认存档。
     */
    fun findSaves(
        container: File,
        archiveName: String = container.name,
    ): List<SaveEntry> {
        val found = LinkedHashMap<String, SaveEntry>()
        val stack = mutableListOf(container to 0)
        while (stack.isNotEmpty()) {
            val (dir, depth) = stack.removeAt(stack.lastIndex)
            if (File(dir, "level.dat").isFile) {
                val key = dir.canonicalPath
                if (!found.containsKey(key)) {
                    if (found.size >= MAX_SAVES) {
                        throw McArchiveException(
                            "压缩包里的存档太多（超过 $MAX_SAVES 个），已拒绝导入。",
                        )
                    }
                    found[key] = SaveEntry(
                        dir = dir,
                        name = saveDisplayName(dir, container, archiveName),
                        encryptionState = detectEncryptionState(dir),
                    )
                }
            }
            if (depth >= MAX_SEARCH_DEPTH) continue
            val children = dir.listFiles() ?: continue
            // 逆序入栈，出栈即正序，结果确定
            for (child in children.sortedByDescending { it.name }) {
                if (!child.isDirectory) continue
                if (isSkippedSearchDir(child.name)) continue
                stack.add(child to depth + 1)
            }
        }
        return found.values.sortedBy { it.dir.path }
    }

    private fun isSkippedSearchDir(name: String): Boolean =
        name == "__MACOSX" || name == "db" ||
            name == "behavior_packs" || name == "resource_packs" ||
            name == EXPORT_FOLDER_NAME || name.contains(".backup-")

    /** 显示名：levelname.txt（≤4KB）优先，否则目录名；包根存档用包名。 */
    private fun saveDisplayName(
        dir: File,
        container: File,
        archiveName: String,
    ): String {
        val nameFile = File(dir, "levelname.txt")
        if (nameFile.isFile && nameFile.length() in 1..4096) {
            val text = try {
                String(nameFile.readBytes(), Charsets.UTF_8).trim()
            } catch (e: Exception) {
                ""
            }
            if (text.isNotEmpty()) return text
        }
        return if (dir.canonicalPath == container.canonicalPath) {
            archiveName
        } else {
            dir.name
        }
    }

    // ---------------------------------------------------------------
    // 加密状态探测（只读文件头）
    // ---------------------------------------------------------------

    /**
     * 判定存档加密状态：读 db/CURRENT、其指向的 MANIFEST 与
     * MANIFEST 引用的存活表（.ldb/.sst）文件头魔数。只数活
     * 文件，孤儿旧表/旧 MANIFEST 残留不参与判定（与 iOS 同
     * 口径），活文件清单读不出时回退到 db 内全部范围内文件。
     */
    fun detectEncryptionState(saveDir: File): McSaveEncryptionState {
        val dbDir = File(saveDir, "db")
        if (!File(dbDir, "CURRENT").isFile) {
            return McSaveEncryptionState.NO_DATABASE
        }
        val files = transformableDbFiles(dbDir)
        if (files.isEmpty() || files.size > MAX_DB_FILES) {
            return McSaveEncryptionState.UNREADABLE
        }
        val counted = liveDbFiles(dbDir) ?: files
        var encrypted = 0
        var plain = 0
        for (file in counted) {
            if (file.length() == 0L) continue
            val header = readHeader(file)
                ?: return McSaveEncryptionState.UNREADABLE
            if (header.isEmpty()) return McSaveEncryptionState.UNREADABLE
            if (SaveCrypto.hasOldMagic(header)) {
                return McSaveEncryptionState.OLD_ENCRYPTED
            }
            if (SaveCrypto.hasMagic(header)) encrypted++ else plain++
        }
        return when {
            encrypted > 0 && plain > 0 -> McSaveEncryptionState.MIXED
            encrypted > 0 -> McSaveEncryptionState.ENCRYPTED
            else -> McSaveEncryptionState.PLAIN
        }
    }

    /** db 直接子层在加解密范围内的普通文件，按名排序。 */
    private fun transformableDbFiles(dbDir: File): List<File> =
        (dbDir.listFiles() ?: emptyArray())
            .filter { it.isFile && SaveCrypto.isCryptoDbName(it.name) }
            .sortedBy { it.name }

    /**
     * 活文件清单：CURRENT + 指向的 MANIFEST + 存活表。
     * 任一步读不出返回 null，调用方回退全文件判定。
     */
    private fun liveDbFiles(dbDir: File): List<File>? {
        val currentFile = File(dbDir, "CURRENT")
        val currentRaw = readBoundedOrNull(currentFile, MAX_CURRENT_BYTES)
            ?: return null
        if (SaveCrypto.hasOldMagic(currentRaw)) return null
        val key: ByteArray?
        val manifestName: String
        if (SaveCrypto.hasMagic(currentRaw)) {
            val detected = try {
                SaveCrypto.detectKey(currentRaw)
            } catch (e: Exception) {
                return null
            }
            key = detected.first
            manifestName = detected.second
        } else {
            key = null
            manifestName = SaveCrypto.validatedManifestName(currentRaw)
                ?: return null
        }
        val manifestFile = File(dbDir, manifestName)
        val manifestRaw = readBoundedOrNull(manifestFile, MAX_MANIFEST_BYTES)
            ?: return null
        val manifestPlain = when {
            SaveCrypto.hasMagic(manifestRaw) -> {
                val k = key ?: return null
                try {
                    SaveCrypto.decrypt(manifestRaw, k)
                } catch (e: Exception) {
                    return null
                }
            }
            SaveCrypto.hasOldMagic(manifestRaw) -> return null
            else -> manifestRaw
        }
        val info = try {
            LevelDb.parseManifest(manifestPlain)
        } catch (e: Exception) {
            return null
        }
        val live = LinkedHashMap<String, File>()
        live[currentFile.name] = currentFile
        live[manifestFile.name] = manifestFile
        for (number in info.liveTables.sorted()) {
            val padded = String.format(Locale.US, "%06d", number)
            for (ext in listOf("ldb", "sst")) {
                val table = File(dbDir, "$padded.$ext")
                if (table.isFile) {
                    live[table.name] = table
                    break
                }
            }
        }
        return live.values.toList()
    }

    private fun readHeader(file: File): ByteArray? = try {
        val head = ByteArray(SaveCrypto.MAGIC.size)
        var got = 0
        file.inputStream().use { input ->
            while (got < head.size) {
                val n = input.read(head, got, head.size - got)
                if (n < 0) break
                got += n
            }
        }
        head.copyOf(got)
    } catch (e: Exception) {
        null
    }

    private fun readBoundedOrNull(file: File, maxBytes: Int): ByteArray? {
        if (!file.isFile || file.length() > maxBytes) return null
        return try {
            val data = file.readBytes()
            if (data.size > maxBytes) null else data
        } catch (e: Exception) {
            null
        }
    }

    // ---------------------------------------------------------------
    // 原样打包
    // ---------------------------------------------------------------

    /**
     * 把存档按当前加密状态原样打包到 [outFile]（不加解密、
     * 不改存档任何文件）：条目以存档根为根，排除导出子
     * 目录、名字带 `.backup-` 的文件/目录与变换临时文件，
     * 符号链接不跟随、不打包（计数回报），空目录不保留
     * （只写文件条目）。先写同目录临时
     * 文件再改名发布，写后回读校验条目数与条目名。
     */
    fun repackage(saveDir: File, outFile: File): RepackageResult {
        if (!saveDir.isDirectory || !File(saveDir, "level.dat").isFile) {
            throw McArchiveException("这不是一个完整的存档目录（缺 level.dat），无法打包。")
        }
        if (outFile.isDirectory) {
            throw McArchiveException("打包目标是一个目录，请换个文件名。")
        }
        val saveCanonical = saveDir.canonicalFile
        val outCanonical = outFile.canonicalPath
        if (outCanonical == saveCanonical.path ||
            outCanonical.startsWith(saveCanonical.path + File.separator)
        ) {
            throw McArchiveException("打包文件不能放在存档目录里面，请换个位置。")
        }
        val outParent = outFile.absoluteFile.parentFile
            ?: throw McArchiveException("打包目标路径不合法，请换个位置。")
        if (!outParent.isDirectory && !outParent.mkdirs()) {
            throw McArchiveException("无法创建打包目录，请检查存储空间后重试。")
        }

        // 收集文件：手动 DFS，不跟随符号链接（防穿出存档/成环）
        val files = mutableListOf<Pair<File, String>>()
        var skippedSymlinks = 0
        val stack = mutableListOf(saveDir to "")
        while (stack.isNotEmpty()) {
            val (dir, prefix) = stack.removeAt(stack.lastIndex)
            val children = dir.listFiles()
                ?: throw McArchiveException("读不了存档目录 ${dir.name}，打包已取消。")
            for (child in children.sortedByDescending { it.name }) {
                if (child.name.contains(".backup-") ||
                    child.name.startsWith(".mcws-tmp-")
                ) {
                    continue
                }
                if (prefix.isEmpty() && child.isDirectory &&
                    child.name == EXPORT_FOLDER_NAME
                ) {
                    continue
                }
                if (java.nio.file.Files.isSymbolicLink(child.toPath())) {
                    skippedSymlinks++
                    continue
                }
                val rel = if (prefix.isEmpty()) {
                    child.name
                } else {
                    "$prefix/${child.name}"
                }
                if (child.isDirectory) {
                    stack.add(child to rel)
                } else if (child.isFile) {
                    files.add(child to rel)
                }
            }
        }
        files.sortBy { it.second }
        if (files.isEmpty()) {
            throw McArchiveException("存档目录是空的，没有可打包的文件。")
        }

        val tmp = File(outParent, ".mcws-pack-${System.nanoTime()}.tmp")
        var totalBytes = 0L
        try {
            ZipOutputStream(
                FileOutputStream(tmp).buffered(),
            ).use { zip ->
                val buffer = ByteArray(BUFFER_SIZE)
                for ((file, rel) in files) {
                    val entry = ZipEntry(rel)
                    if (file.lastModified() > 0) {
                        entry.time = file.lastModified()
                    }
                    zip.putNextEntry(entry)
                    file.inputStream().buffered().use { input ->
                        while (true) {
                            val n = input.read(buffer)
                            if (n < 0) break
                            totalBytes += n
                            zip.write(buffer, 0, n)
                        }
                    }
                    zip.closeEntry()
                }
            }
            if (!tmp.renameTo(outFile)) {
                throw McArchiveException("打包文件发布失败，请检查存储空间后重试。")
            }
        } catch (e: McArchiveException) {
            tmp.delete()
            throw e
        } catch (e: Exception) {
            tmp.delete()
            throw McArchiveException(
                "打包失败：${e.message ?: "请检查存储空间后重试"}",
                e,
            )
        }

        // 回读校验：条目数与条目名必须与写入一致
        try {
            ZipFile(outFile).use { zf ->
                val names = mutableListOf<String>()
                val entries = zf.entries()
                while (entries.hasMoreElements()) {
                    names.add(entries.nextElement().name)
                }
                if (names.size != files.size ||
                    names.toSet() != files.map { it.second }.toSet()
                ) {
                    throw McArchiveException(
                        "打包后回读校验不一致（写入 ${files.size} 条、" +
                            "读回 ${names.size} 条），已删除坏包，请重试。",
                    )
                }
            }
        } catch (e: McArchiveException) {
            outFile.delete()
            throw e
        } catch (e: Exception) {
            outFile.delete()
            throw McArchiveException("打包后回读校验失败，已删除坏包，请重试。", e)
        }
        return RepackageResult(outFile, files.size, totalBytes, skippedSymlinks)
    }

    // ---------------------------------------------------------------
    // 加密状态变换（备份 + 原子替换 + 回滚）
    // ---------------------------------------------------------------

    /**
     * 把存档 db 统一到目标状态（[toEncrypted]=true 加密
     * 回去，false 解密）。已是目标状态直接返回已跳过、
     * 不写任何文件。否则：WAL（.log 非空）只明示警告后
     * 继续（kotiya 拍板，与 iOS 同口径，警告进回执
     * [TransformResult.warning] 与 message）；整份
     * 存档备份到同级 `<存档名>.backup-<时间戳>`；逐文件
     * 临时文件 + rename 原子替换（加密 CURRENT 先写、
     * 解密 CURRENT 最后写，中途断电也是可读的混合状态）；
     * 任一步失败把 db 文件全部回滚到备份。只动 db 直接
     * 子层范围内文件，LOCK/.log/level.dat 永不触碰。
     */
    fun transformEncryption(
        saveDir: File,
        toEncrypted: Boolean,
    ): TransformResult {
        if (!saveDir.isDirectory) {
            throw McArchiveException("找不到这个存档目录，无法变换加密状态。")
        }
        val before = detectEncryptionState(saveDir)
        when (before) {
            McSaveEncryptionState.OLD_ENCRYPTED ->
                throw McArchiveException(SaveCrypto.OLD_ENCRYPTION_MESSAGE)
            McSaveEncryptionState.NO_DATABASE ->
                throw McArchiveException("这个存档没有数据库，无法加密/解密。")
            McSaveEncryptionState.UNREADABLE ->
                throw McArchiveException(
                    "存档加密状态读不出来，已拒绝改动，请刷新后重试。",
                )
            else -> Unit
        }
        val targetState = if (toEncrypted) {
            McSaveEncryptionState.ENCRYPTED
        } else {
            McSaveEncryptionState.PLAIN
        }
        // 魔数优先于小文件/活文件判定：before 只看活文件，
        // 空文件无魔数=明文、孤儿状态相反时不能报已是目标
        // 就收工，全部范围内文件逐个魔数对齐才免写。
        val allAligned = transformableDbFiles(File(saveDir, "db"))
            .all { file ->
                val header = readHeader(file)
                header != null &&
                    SaveCrypto.hasMagic(header) == toEncrypted
            }
        if (before == targetState && allAligned) {
            return TransformResult(
                skipped = true,
                changedFiles = emptyList(),
                backupDir = null,
                stateBefore = before,
                stateAfter = before,
                message = "存档现在就是${before.label}，" +
                    "已是目标状态，未改动任何文件。",
            )
        }

        val dbDir = File(saveDir, "db")
        // WAL 非空 = 可能有未落盘记录。kotiya 拍板只警告
        // 不拒绝（真实网易存档 .log 常态非空，一票否决会
        // 让变换恒拒绝）：明示警告后继续，整份备份+哈希
        // 校验+失败全回滚照旧，.log 本身永不触碰。
        val walBytes = (dbDir.listFiles() ?: emptyArray())
            .filter {
                it.isFile &&
                    it.name.lowercase(Locale.US).endsWith(".log")
            }
            .sumOf { it.length() }
        val walWarning = if (walBytes > 0) {
            "警告：存档数据库还有未落盘的日志（$walBytes 字节），" +
                "已按你的选择继续${if (toEncrypted) "加密" else "解密"}；" +
                "整份备份已保留，日志文件未触碰。" +
                "如进游戏异常，先正常保存退出或用备份恢复。"
        } else {
            null
        }

        var files = transformableDbFiles(dbDir)
        if (files.isEmpty() || files.size > MAX_DB_FILES) {
            throw McArchiveException("数据库文件数量异常，已拒绝改动。")
        }
        // 预检：文件头/大小全过才动手，旧魔数直接拦
        for (file in files) {
            val header = readHeader(file)
                ?: throw McArchiveException(
                    "${file.name} 读不出来，已拒绝改动。",
                )
            if (SaveCrypto.hasOldMagic(header)) {
                throw McArchiveException(SaveCrypto.OLD_ENCRYPTION_MESSAGE)
            }
            val cap = if (file.name == "CURRENT") {
                MAX_CURRENT_BYTES.toLong()
            } else {
                MAX_ENTRY_BYTES
            }
            if (file.length() > cap) {
                throw McArchiveException("${file.name} 过大，已拒绝改动。")
            }
        }
        val key = resolveTransformKey(dbDir, before)
        // 顺序防中断：加密 CURRENT 先行，解密 CURRENT 最后
        files = files.sortedWith(
            compareBy<File> { file ->
                val isCurrent = file.name == "CURRENT"
                when {
                    !isCurrent -> 1
                    toEncrypted -> 0
                    else -> 2
                }
            }.thenBy { it.name },
        )

        // 整份备份到同级 .backup-<时间戳>，db 文件哈希校验
        val parent = saveDir.absoluteFile.parentFile
            ?: throw McArchiveException("存档路径不合法，无法备份，已拒绝改动。")
        val stamp = SimpleDateFormat("yyyyMMdd-HHmmss", Locale.US)
            .format(Date())
        val backupDir = uniqueChildDir(
            parent, "${saveDir.name}.backup-$stamp",
        )
        val originalHashes = files.associate { it.name to sha256(it) }
        try {
            copyTree(saveDir, backupDir)
            for (file in files) {
                val backupFile = File(File(backupDir, "db"), file.name)
                if (!backupFile.isFile ||
                    sha256(backupFile) != originalHashes[file.name]
                ) {
                    throw McArchiveException(
                        "备份 ${file.name} 校验失败，已取消，存档未改动。",
                    )
                }
            }
        } catch (e: McArchiveException) {
            backupDir.deleteRecursively()
            throw e
        } catch (e: Exception) {
            backupDir.deleteRecursively()
            throw McArchiveException(
                "备份存档失败，已取消，存档未改动：" +
                    (e.message ?: "请检查存储空间"),
                e,
            )
        }

        val changed = mutableListOf<String>()
        try {
            for (file in files) {
                val header = readHeader(file)
                    ?: throw McArchiveException("${file.name} 读不出来")
                if (SaveCrypto.hasMagic(header) == toEncrypted) {
                    continue // 该文件已是目标状态（混合统一时跳过）
                }
                val sizeBefore = file.length()
                atomicReplace(file) { output ->
                    file.inputStream().buffered().use { input ->
                        SaveCrypto.transformStream(
                            input, output, toEncrypted, key,
                            ByteArray(BUFFER_SIZE),
                        )
                    }
                }
                val expectedSize = if (toEncrypted) {
                    sizeBefore + SaveCrypto.MAGIC.size
                } else {
                    sizeBefore - SaveCrypto.MAGIC.size
                }
                val newHeader = readHeader(file)
                if (file.length() != expectedSize || newHeader == null ||
                    SaveCrypto.hasMagic(newHeader) != toEncrypted
                ) {
                    throw McArchiveException("${file.name} 写后校验失败")
                }
                changed.add(file.name)
            }
            val after = detectEncryptionState(saveDir)
            if (after != targetState) {
                throw McArchiveException(
                    "变换后状态为${after.label}，与目标不一致",
                )
            }
        } catch (e: Exception) {
            // 全回滚：db 范围内文件逐个从备份原子写回 + 哈希校验
            val rollbackFailed = mutableListOf<String>()
            for (file in files) {
                val backupFile = File(File(backupDir, "db"), file.name)
                try {
                    atomicReplace(file) { output ->
                        backupFile.inputStream().buffered().use { input ->
                            input.copyTo(output, BUFFER_SIZE)
                        }
                    }
                    if (sha256(file) != originalHashes[file.name]) {
                        rollbackFailed.add(file.name)
                    }
                } catch (rollbackError: Exception) {
                    rollbackFailed.add(file.name)
                }
            }
            if (rollbackFailed.isEmpty()) {
                throw McArchiveException(
                    "加密状态变换失败，已全部回滚到进来时状态" +
                        "（${before.label}），存档完好，整份备份保留在" +
                        " ${backupDir.name}。原因：${e.message ?: "未知错误"}",
                    e,
                )
            }
            throw McArchiveException(
                "变换失败且 ${rollbackFailed.size} 个文件回滚未完成" +
                    "（${rollbackFailed.joinToString("、")}），" +
                    "请勿进游戏，用整份备份恢复：${backupDir.path}",
                e,
            )
        }

        return TransformResult(
            skipped = false,
            changedFiles = changed,
            backupDir = backupDir,
            stateBefore = before,
            stateAfter = targetState,
            message = (walWarning?.plus("\n") ?: "") +
                "进来时是${before.label}，已" +
                (if (toEncrypted) "加密回去" else "解密") +
                "：改了 ${changed.size} 个数据库文件，" +
                "现在是${targetState.label}。整份备份在同级" +
                " ${backupDir.name}，LOCK/.log/level.dat 未触碰。",
            warning = walWarning,
        )
    }

    /**
     * 变换用密钥：CURRENT 已加密则从中识别（默认/自定义）；
     * CURRENT 明文但状态混合时，先用默认密钥试解一个已加密
     * 文件并校验（MANIFEST 可解析 / 表尾 LevelDB 魔数），
     * 验不过拒绝乱改；纯明文加密回去用默认密钥。
     */
    private fun resolveTransformKey(
        dbDir: File,
        before: McSaveEncryptionState,
    ): ByteArray {
        val currentRaw = readBoundedOrNull(
            File(dbDir, "CURRENT"), MAX_CURRENT_BYTES,
        ) ?: throw McArchiveException(
            "db/CURRENT 读不出来或过大，已拒绝改动。",
        )
        if (SaveCrypto.hasMagic(currentRaw)) {
            return try {
                SaveCrypto.detectKey(currentRaw).first
            } catch (e: Exception) {
                throw McArchiveException(
                    e.message ?: "无法识别存档加密密钥，已拒绝改动。",
                    e,
                )
            }
        }
        if (before == McSaveEncryptionState.MIXED) {
            val probe = transformableDbFiles(dbDir).firstOrNull { file ->
                val header = readHeader(file)
                header != null && SaveCrypto.hasMagic(header)
            }
            if (probe == null || !verifyDefaultKeyProbe(probe)) {
                throw McArchiveException(
                    "存档加密状态不一致：db/CURRENT 是明文但部分" +
                        "数据库文件已加密，且默认密钥试解未通过校验，" +
                        "无法可靠统一，请先用解密工具处理后再试。",
                )
            }
        }
        return SaveCrypto.DEFAULT_KEY.copyOf()
    }

    /** 默认密钥试解校验：MANIFEST 全文解析 / 表文件尾魔数（不整份进内存）。 */
    private fun verifyDefaultKeyProbe(file: File): Boolean {
        return try {
            if (SaveCrypto.isManifestName(file.name)) {
                val raw = readBoundedOrNull(file, MAX_MANIFEST_BYTES)
                    ?: return false
                if (!SaveCrypto.hasMagic(raw)) return false
                LevelDb.parseManifest(
                    SaveCrypto.decrypt(raw, SaveCrypto.DEFAULT_KEY),
                )
                true
            } else {
                // LevelDB 表尾 8 字节魔数 0xdb4775248b80fb57（小端）
                val size = file.length()
                if (size < SaveCrypto.MAGIC.size + 48) return false
                val tail = ByteArray(8)
                RandomAccessFile(file, "r").use { raf ->
                    raf.seek(size - tail.size)
                    raf.readFully(tail)
                }
                val expected = byteArrayOf(
                    0x57, 0xFB.toByte(), 0x80.toByte(), 0x8B.toByte(),
                    0x24, 0x75, 0x47, 0xDB.toByte(),
                )
                val plainOffset = size - tail.size - SaveCrypto.MAGIC.size
                expected.indices.all { i ->
                    val keyByte = SaveCrypto.DEFAULT_KEY[
                        ((plainOffset + i) % SaveCrypto.DEFAULT_KEY.size)
                            .toInt()
                    ]
                    (tail[i].toInt() xor keyByte.toInt()).toByte() ==
                        expected[i]
                }
            }
        } catch (e: Exception) {
            false
        }
    }

    // ---------------------------------------------------------------
    // 通用小工具
    // ---------------------------------------------------------------

    /** 同目录临时文件写满 fsync 后 rename 原子替换 [dest]。 */
    private fun atomicReplace(dest: File, write: (OutputStream) -> Unit) {
        val dir = dest.absoluteFile.parentFile
            ?: throw McArchiveException("${dest.name} 路径不合法，无法写入。")
        val tmp = File(dir, ".mcws-tmp-${dest.name}-${System.nanoTime()}")
        try {
            FileOutputStream(tmp).use { fos ->
                val output = fos.buffered()
                write(output)
                output.flush()
                fos.fd.sync()
            }
            if (!tmp.renameTo(dest)) {
                throw McArchiveException("替换 ${dest.name} 失败，已取消。")
            }
        } catch (e: McArchiveException) {
            tmp.delete()
            throw e
        } catch (e: Exception) {
            tmp.delete()
            throw McArchiveException(
                "写入 ${dest.name} 失败：${e.message ?: "未知错误"}",
                e,
            )
        }
    }

    /** 整棵复制目录（符号链接按目标内容复制成普通文件，目录链接跳过防环）。 */
    private fun copyTree(src: File, dst: File) {
        val stack = mutableListOf(src to dst)
        while (stack.isNotEmpty()) {
            val (from, to) = stack.removeAt(stack.lastIndex)
            if (!to.isDirectory && !to.mkdirs()) {
                throw McArchiveException("备份时创建目录失败，请检查存储空间。")
            }
            val children = from.listFiles()
                ?: throw McArchiveException("备份时读不了目录 ${from.name}。")
            for (child in children) {
                val target = File(to, child.name)
                when {
                    child.isDirectory &&
                        !java.nio.file.Files.isSymbolicLink(child.toPath()) ->
                        stack.add(child to target)
                    child.isFile -> {
                        child.inputStream().buffered().use { input ->
                            target.outputStream().buffered().use { output ->
                                input.copyTo(output, BUFFER_SIZE)
                            }
                        }
                        if (child.lastModified() > 0) {
                            target.setLastModified(child.lastModified())
                        }
                    }
                    // 目录符号链接/特殊文件跳过，不跟随
                }
            }
        }
    }

    private fun sha256(file: File): String {
        val digest = MessageDigest.getInstance("SHA-256")
        file.inputStream().buffered().use { input ->
            val buffer = ByteArray(BUFFER_SIZE)
            while (true) {
                val n = input.read(buffer)
                if (n < 0) break
                digest.update(buffer, 0, n)
            }
        }
        return digest.digest().joinToString("") {
            (it.toInt() and 0xFF).toString(16).padStart(2, '0')
        }
    }

    /** [parent] 下不重名的子目录路径（不创建），同名加 -2/-3… */
    private fun uniqueChildDir(parent: File, base: String): File {
        var candidate = File(parent, base)
        var n = 2
        while (candidate.exists()) {
            candidate = File(parent, "$base-$n")
            n++
        }
        return candidate
    }

    private fun sanitizeDirName(raw: String): String {
        val cleaned = raw.map { c ->
            if (c in "\\/:*?\"<>|" || c.isISOControl()) '_' else c
        }.joinToString("").trim().trim('.').take(60)
        return cleaned.ifBlank { "导入存档" }
    }
}

/**
 * 纯逻辑自检（不用 JUnit）：临时目录构造 zip 断言导入、
 * Zip Slip 拒绝、加密变换往返、原样打包、重复条目拒绝、
 * 解压上限与导入缓存清理。2026-12-25 已用 Temurin JRE 17
 * + Kotlin 2.0.21 纯 JVM 编译运行通过（8 项）；复跑需同包
 * SaveCrypto/LevelDb 一起编译，跑
 * McArchiveImportSelfCheck.main。
 */
object McArchiveImportSelfCheck {

    @JvmStatic
    fun main(args: Array<String>) {
        println(check())
    }

    fun check(): String {
        val root = java.nio.file.Files.createTempDirectory(
            "mc-archive-selfcheck",
        ).toFile()
        try {
            val passed = mutableListOf<String>()

            // 1) 正常包：包根存档 + 行为包函数 + __MACOSX 垃圾
            val goodZip = File(root, "测试存档.zip")
            writeZip(
                goodZip,
                listOf(
                    "level.dat" to byteArrayOf(1, 2, 3),
                    "levelname.txt" to "测试世界".toByteArray(Charsets.UTF_8),
                    "db/CURRENT" to "MANIFEST-000001\n"
                        .toByteArray(Charsets.US_ASCII),
                    "db/MANIFEST-000001" to byteArrayOf(9, 9, 9),
                    "behavior_packs/huanxiang_bp/functions/" +
                        "huanxiang/audit/escape.mcfunction" to
                        "say hi\n".toByteArray(Charsets.UTF_8),
                    "__MACOSX/._level.dat" to byteArrayOf(0),
                ),
            )
            val importParent = File(root, "imports").apply { mkdirs() }
            val result = McArchiveImport.importArchive(goodZip, importParent)
            expect(result.saves.size == 1) { "应找到 1 个存档" }
            val save = result.saves.single()
            expect(save.name == "测试世界") { "存档名应取 levelname.txt" }
            expect(
                save.encryptionState == McSaveEncryptionState.PLAIN,
            ) { "明文 db 应判定为解密明文，实际 ${save.encryptionLabel}" }
            val escape = File(
                save.dir,
                "behavior_packs/huanxiang_bp/functions/" +
                    "huanxiang/audit/escape.mcfunction",
            )
            expect(escape.isFile && escape.readText() == "say hi\n") {
                "行为包函数条目应完整解压"
            }
            expect(!File(result.container, "__MACOSX").exists()) {
                "__MACOSX 应被跳过"
            }
            passed.add("正常包导入+状态判定")

            // 2) Zip Slip：../evil 必须被拒且不落盘、容器清理
            val evilZip = File(root, "evil.zip")
            writeZip(
                evilZip,
                listOf(
                    "level.dat" to byteArrayOf(1),
                    "../evil.txt" to "evil".toByteArray(Charsets.UTF_8),
                ),
            )
            val childrenBefore = importParent.listFiles()?.size ?: 0
            var rejected = false
            try {
                McArchiveImport.importArchive(evilZip, importParent)
            } catch (e: McArchiveException) {
                rejected = true
            }
            expect(rejected) { "../evil 条目应被拒绝" }
            expect(!File(root, "evil.txt").exists()) {
                "evil.txt 不应写到容器外"
            }
            expect(
                (importParent.listFiles()?.size ?: 0) == childrenBefore,
            ) { "导入失败应清理容器不留半成品" }
            passed.add("Zip Slip 拒绝")

            // 3) minecraftWorlds 子层 + 加密状态判定
            val nestedZip = File(root, "nested.zip")
            writeZip(
                nestedZip,
                listOf(
                    "minecraftWorlds/world1/level.dat" to byteArrayOf(1),
                    "minecraftWorlds/world1/db/CURRENT" to SaveCrypto.encrypt(
                        "MANIFEST-000001\n".toByteArray(Charsets.US_ASCII),
                    ),
                    "minecraftWorlds/world1/db/MANIFEST-000001" to
                        SaveCrypto.encrypt(byteArrayOf(9, 9, 9)),
                ),
            )
            val nested = McArchiveImport.importArchive(nestedZip, importParent)
            expect(nested.saves.size == 1) { "minecraftWorlds 子层应找到存档" }
            expect(
                nested.saves.single().encryptionState ==
                    McSaveEncryptionState.ENCRYPTED,
            ) { "加密 db 应判定为网易加密" }
            passed.add("子层查找+加密判定")

            // 4) 加密变换往返 + 已是目标状态跳过 + WAL 只警告
            val encrypted = McArchiveImport.transformEncryption(
                save.dir, toEncrypted = true,
            )
            expect(!encrypted.skipped && encrypted.changedFiles.size == 2) {
                "明文->加密应改 CURRENT 与 MANIFEST"
            }
            expect(
                encrypted.backupDir?.isDirectory == true &&
                    encrypted.backupDir.name.contains(".backup-"),
            ) { "应整份备份到同级 .backup-<时间戳>" }
            val skipped = McArchiveImport.transformEncryption(
                save.dir, toEncrypted = true,
            )
            expect(skipped.skipped && skipped.backupDir == null) {
                "已是加密状态应跳过不写文件"
            }
            val wal = File(save.dir, "db/000003.log")
            wal.writeBytes(byteArrayOf(1, 2, 3))
            // WAL 只警告不拒绝（kotiya 拍板）：带警告继续
            // 解密，.log 原样未触碰，备份照旧生成。
            val decrypted = McArchiveImport.transformEncryption(
                save.dir, toEncrypted = false,
            )
            expect(decrypted.warning?.contains("未落盘") == true) {
                "WAL 非空应明示警告"
            }
            expect(decrypted.message.contains("警告")) {
                "回执 message 应带 WAL 警告"
            }
            expect(
                wal.readBytes().contentEquals(byteArrayOf(1, 2, 3)),
            ) { ".log 应未触碰" }
            expect(decrypted.backupDir?.isDirectory == true) {
                "WAL 警告继续时仍应整份备份"
            }
            wal.delete()
            expect(
                decrypted.stateAfter == McSaveEncryptionState.PLAIN &&
                    File(save.dir, "db/CURRENT").readText() ==
                    "MANIFEST-000001\n",
            ) { "解密往返后 CURRENT 应还原明文" }
            passed.add("加密变换往返+跳过+WAL 只警告")

            // 5) 原样打包：排除导出目录与 .backup- 文件
            File(save.dir, "MC音乐工坊导出").mkdirs()
            File(save.dir, "MC音乐工坊导出/x.txt").writeText("x")
            File(save.dir, "db/CURRENT.backup-20260101").writeText("old")
            val outZip = File(root, "repacked.zip")
            val repacked = McArchiveImport.repackage(save.dir, outZip)
            val names = ZipFile(outZip).use { zf ->
                val list = mutableListOf<String>()
                val entries = zf.entries()
                while (entries.hasMoreElements()) {
                    list.add(entries.nextElement().name)
                }
                list
            }
            expect(names.size == repacked.entryCount) {
                "回读条目数应与打包结果一致"
            }
            expect("level.dat" in names && "db/CURRENT" in names) {
                "打包条目应以存档根为根"
            }
            expect(names.none { it.contains("MC音乐工坊导出") }) {
                "导出子目录应被排除"
            }
            expect(names.none { it.contains(".backup-") }) {
                ".backup- 文件应被排除"
            }
            passed.add("原样打包+排除规则")


            // 6) 重复条目拒绝（ZipOutputStream 写不出重复
            // 条目，用手写 raw zip 构造；含 ./ 前缀净化后同名）
            val dupZip = File(root, "dup.zip")
            writeRawZip(
                dupZip,
                listOf(
                    "level.dat" to byteArrayOf(1),
                    "db/CURRENT" to byteArrayOf(2),
                    "./db/CURRENT" to byteArrayOf(3),
                ),
            )
            var dupRejected = false
            try {
                McArchiveImport.importArchive(dupZip, importParent)
            } catch (e: McArchiveException) {
                dupRejected = e.message?.contains("重复条目") == true
            }
            expect(dupRejected) { "重复条目应被拒绝并明示" }
            passed.add("重复条目拒绝")

            // 7) 上限与 iOS 同口径 + 声明大小粗筛拒绝
            expect(McArchiveImport.MAX_ENTRIES == 65_534) {
                "条目上限应与 iOS 一致"
            }
            expect(
                McArchiveImport.MAX_ENTRY_BYTES ==
                    128L * 1024 * 1024,
            ) { "单条目上限应为 128MB" }
            expect(
                McArchiveImport.MAX_TOTAL_BYTES ==
                    1024L * 1024 * 1024,
            ) { "总量上限应为 1GB" }
            val bigEntryZip = File(root, "big-entry.zip")
            writeRawZip(
                bigEntryZip,
                listOf("level.dat" to byteArrayOf(1)),
                declaredSizes = listOf(129L * 1024 * 1024),
            )
            var bigRejected = false
            try {
                McArchiveImport.importArchive(bigEntryZip, importParent)
            } catch (e: McArchiveException) {
                bigRejected = e.message?.contains("128MB") == true
            }
            expect(bigRejected) { "单条目声明超 128MB 应被拒绝" }
            val bigTotalZip = File(root, "big-total.zip")
            writeRawZip(
                bigTotalZip,
                (1..9).map { "f$it.bin" to byteArrayOf(1) },
                declaredSizes = List(9) { 120L * 1024 * 1024 },
            )
            var totalRejected = false
            try {
                McArchiveImport.importArchive(bigTotalZip, importParent)
            } catch (e: McArchiveException) {
                totalRejected = e.message?.contains("1GB") == true
            }
            expect(totalRejected) { "声明总量超 1GB 应被拒绝" }
            passed.add("解压上限对齐iOS")

            // 8) 导入缓存清理：过期删、超限 LRU 删、最新保留
            val cacheParent = File(root, "cache").apply { mkdirs() }
            val now = System.currentTimeMillis()
            fun makeContainer(name: String, bytes: Int, ageMs: Long) {
                val dir = File(cacheParent, name).apply { mkdirs() }
                File(dir, "data.bin").writeBytes(ByteArray(bytes))
                dir.setLastModified(now - ageMs)
            }
            makeContainer("newest", 400, 0)
            makeContainer("recent", 400, 60_000)
            makeContainer("old-lru", 400, 120_000)
            makeContainer(
                "expired", 400,
                McArchiveImport.CACHE_MAX_AGE_MS + 60_000,
            )
            File(cacheParent, "keep.txt").writeText("x")
            val pruned = McArchiveImport.pruneImportCache(
                cacheParent, maxBytes = 900, nowMs = now,
            )
            expect(!File(cacheParent, "expired").exists()) {
                "过期容器应被清理"
            }
            expect(!File(cacheParent, "old-lru").exists()) {
                "超限时最久未用容器应被 LRU 清理"
            }
            expect(File(cacheParent, "newest").isDirectory) {
                "最新容器永不清理"
            }
            expect(File(cacheParent, "recent").isDirectory) {
                "压回上限内后应停止清理"
            }
            expect(File(cacheParent, "keep.txt").isFile) {
                "父目录普通文件不动"
            }
            expect(pruned.removedDirs == 2 && pruned.freedBytes == 800L) {
                "清理回执应报 2 个容器 800 字节，实际 $pruned"
            }
            passed.add("导入缓存清理")

            return "McArchiveImport 自检通过：${passed.joinToString("、")}"
        } finally {
            root.deleteRecursively()
        }
    }


    /**
     * 手写 stored 方法 zip：ZipOutputStream 拒绝重复条目、
     * 也不能谎报声明大小，自检构造恶意包只能手写本地头 +
     * 中央目录。[declaredSizes] 给定时中央目录/本地头里
     * 的未压缩大小写谎报值（实际数据仍是 entries 的字节）。
     */
    private fun writeRawZip(
        file: File,
        entries: List<Pair<String, ByteArray>>,
        declaredSizes: List<Long>? = null,
    ) {
        fun le16(out: java.io.ByteArrayOutputStream, v: Int) {
            out.write(v and 0xFF)
            out.write((v shr 8) and 0xFF)
        }
        fun le32(out: java.io.ByteArrayOutputStream, v: Long) {
            for (shift in 0..24 step 8) {
                out.write(((v shr shift) and 0xFF).toInt())
            }
        }
        val body = java.io.ByteArrayOutputStream()
        val central = java.io.ByteArrayOutputStream()
        entries.forEachIndexed { index, (name, data) ->
            val nameBytes = name.toByteArray(Charsets.UTF_8)
            val crc = java.util.zip.CRC32()
                .apply { update(data) }.value
            val declared = declaredSizes?.get(index)
                ?: data.size.toLong()
            val localOffset = body.size().toLong()
            le32(body, 0x04034b50)
            le16(body, 20) // version needed
            le16(body, 0x800) // UTF-8 文件名标记
            le16(body, 0) // stored
            le16(body, 0); le16(body, 0x21) // 时间/日期
            le32(body, crc)
            le32(body, data.size.toLong()) // 压缩大小（stored 同长）
            le32(body, declared) // 未压缩声明大小
            le16(body, nameBytes.size)
            le16(body, 0)
            body.write(nameBytes)
            body.write(data)

            le32(central, 0x02014b50)
            le16(central, 20); le16(central, 20)
            le16(central, 0x800)
            le16(central, 0)
            le16(central, 0); le16(central, 0x21)
            le32(central, crc)
            le32(central, data.size.toLong())
            le32(central, declared)
            le16(central, nameBytes.size)
            le16(central, 0); le16(central, 0); le16(central, 0)
            le16(central, 0)
            le32(central, 0)
            le32(central, localOffset)
            central.write(nameBytes)
        }
        val centralOffset = body.size().toLong()
        body.write(central.toByteArray())
        le32(body, 0x06054b50)
        le16(body, 0); le16(body, 0)
        le16(body, entries.size)
        le16(body, entries.size)
        le32(body, central.size().toLong())
        le32(body, centralOffset)
        le16(body, 0)
        file.writeBytes(body.toByteArray())
    }

    private fun writeZip(file: File, entries: List<Pair<String, ByteArray>>) {
        ZipOutputStream(FileOutputStream(file).buffered()).use { zip ->
            for ((name, data) in entries) {
                zip.putNextEntry(ZipEntry(name))
                zip.write(data)
                zip.closeEntry()
            }
        }
    }

    private inline fun expect(condition: Boolean, message: () -> String) {
        if (!condition) {
            throw IllegalStateException("自检失败：${message()}")
        }
    }
}
