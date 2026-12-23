package ci.kz.kotiya.midiplayer

import android.content.Context
import android.os.Build
import android.util.Log
import java.io.File
import java.io.PrintWriter
import java.io.StringWriter
import java.text.SimpleDateFormat
import java.util.ArrayDeque
import java.util.Date
import java.util.Locale
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.locks.ReentrantLock
import kotlin.concurrent.withLock

// MARK: - 应用日志（诊断用，与 iOS AppLog.swift 对称）
//
// 模块编号：
//   01 环形缓冲（内存最近 500 条，线程安全）
//   02 文件落盘（filesDir/logs/app.log，512KB 轮转一份 .1）
//   03 崩溃捕获（未捕获异常落盘后链回原 handler，不吞崩溃）
//   04 对外 API（分级/关键操作/查看快照/导出/清空）
//
// 接入：AppLog.install(context) 幂等，越早越好（当前在设置
// 面板打开时接入；日后入口加一行即可提前到冷启动）。
// install 前的日志只进环形缓冲，install 时补落盘，不丢。
// 约定：不要把曲名、文件路径、令牌等隐私写进日志；
// 导出只由用户在设置里主动分享。

internal object AppLog {

    // 01 环形缓冲
    private const val CAPACITY = 500
    private const val MAX_MESSAGE_CHARS = 4_000

    // 02 文件落盘
    private const val MAX_FILE_BYTES = 512L * 1024
    // ReentrantLock：崩溃路径可 tryLock 超时，避免锁被
    // 崩溃线程占着时 handler 挂死、进程不退
    private val lock = ReentrantLock()
    private val fileLock = Any()
    private val ring = ArrayDeque<String>(CAPACITY)
    private val writer = Executors.newSingleThreadExecutor { runnable ->
        Thread(runnable, "app-log-writer").apply { isDaemon = true }
    }
    @Volatile private var logFile: File? = null
    @Volatile private var installed = false

    enum class Level(val tag: String) {
        DEBUG("D"), INFO("I"), WARN("W"), ERROR("E"), ACTION("A"),
        CRASH("C"),
    }

    /** 幂等接入：定落盘文件、装崩溃 handler、记会话头。 */
    fun install(context: Context) {
        lock.withLock {
            if (installed) return
            installed = true
            val file = File(context.filesDir, "logs/app.log")
            logFile = file
            // install 前积压的环形缓冲补落盘（锁内入队保序，
            // 不与 install 后新日志重复/乱序），再写会话头
            val backlog = ring.toList()
            writer.execute { backlog.forEach { appendLine(file, it) } }
        }
        installCrashHandler()
        val version = runCatching {
            context.packageManager
                .getPackageInfo(context.packageName, 0).versionName
        }.getOrNull() ?: "?"
        info(
            "AppLog",
            "会话开始 v$version Android ${Build.VERSION.RELEASE}" +
                " (API ${Build.VERSION.SDK_INT}) ${Build.MODEL}",
        )
    }

    // 03 崩溃捕获：同步落盘后链回原 handler，系统照常处理
    private fun installCrashHandler() {
        val previous = Thread.getDefaultUncaughtExceptionHandler()
        Thread.setDefaultUncaughtExceptionHandler { thread, error ->
            runCatching {
                record(
                    Level.CRASH, "Crash",
                    "未捕获异常（线程 ${thread.name}）", error,
                    sync = true,
                )
            }
            if (previous != null) {
                previous.uncaughtException(thread, error)
            } else {
                android.os.Process.killProcess(android.os.Process.myPid())
            }
        }
    }

    // 04 对外 API

    fun debug(tag: String, message: String) =
        record(Level.DEBUG, tag, message, null)

    fun info(tag: String, message: String) =
        record(Level.INFO, tag, message, null)

    fun warn(tag: String, message: String, error: Throwable? = null) =
        record(Level.WARN, tag, message, error)

    fun error(tag: String, message: String, error: Throwable? = null) =
        record(Level.ERROR, tag, message, error)

    /** 关键操作：导入/导出/删除/清空等用户动作留痕。 */
    fun action(name: String, detail: String? = null) =
        record(
            Level.ACTION, "Action",
            if (detail.isNullOrBlank()) name else "$name：$detail",
            null,
        )

    /** 环形缓冲快照（旧→新），设置里查看用。 */
    fun entries(): List<String> = lock.withLock { ring.toList() }

    val entryCount: Int get() = lock.withLock { ring.size }

    /** 落盘文件大小（未 install 时为 0）。 */
    val fileSizeBytes: Long get() = logFile?.length() ?: 0L

    /**
     * 导出快照：环形缓冲 + 落盘文件里更早的部分合并去重太
     * 复杂且易错，导出以落盘文件（含 .1）为准，未 install
     * 时退回环形缓冲。写到 cacheDir/exports 走 FileProvider
     * 分享（与工坊导出同一通道）。
     */
    fun exportFile(context: Context): File {
        install(context)
        flush()
        val dir = File(context.cacheDir, "exports").apply { mkdirs() }
        val stamp = SimpleDateFormat("yyyyMMdd-HHmmss", Locale.US)
            .format(Date())
        val out = File(dir, "mc-music-log-$stamp.txt")
        val text = buildString {
            val file = logFile
            val rotated = file?.let { File(it.path + ".1") }
            if (rotated?.exists() == true) {
                append(rotated.readText())
            }
            if (file?.exists() == true) {
                append(file.readText())
            }
            if (isEmpty()) {
                entries().forEach { appendLine(it) }
            }
        }
        out.writeText(text.ifEmpty { "（日志为空）\n" })
        return out
    }

    /** 清空环形缓冲与落盘文件（含轮转份）。 */
    fun clear() {
        lock.withLock {
            ring.clear()
            val file = logFile ?: return
            // 与异步写入同队列串行，避免清完又被旧任务写回
            writer.execute {
                synchronized(fileLock) {
                    runCatching {
                        file.delete()
                        File(file.path + ".1").delete()
                    }
                }
            }
        }
        flush()
    }

    /** 等异步落盘队列排空（导出/清空/崩溃前用）。 */
    fun flush() {
        runCatching { writer.submit { }.get() }
    }

    private fun record(
        level: Level,
        tag: String,
        message: String,
        error: Throwable?,
        sync: Boolean = false,
    ) {
        val line = format(level, tag, message, error)
        if (sync && !lock.tryLock(200, TimeUnit.MILLISECONDS)) {
            // 锁被占（多半正是崩溃线程）：跳过环形缓冲，
            // 直写文件保住崩溃行，随后链回原 handler
            logFile?.let { appendLine(it, line) }
            Log.e(tag, message, error)
            return
        }
        try {
            lock.withLock {
                if (ring.size >= CAPACITY) ring.pollFirst()
                ring.addLast(line)
                val file = logFile
                if (file != null) {
                    if (sync || level == Level.CRASH ||
                        level == Level.ERROR
                    ) {
                        // 错误/崩溃同步落盘，进程马上可能没了
                        appendLine(file, line)
                    } else {
                        writer.execute { appendLine(file, line) }
                    }
                }
            }
            when (level) {
                Level.ERROR, Level.CRASH -> Log.e(tag, message, error)
                Level.WARN -> Log.w(tag, message, error)
                else -> Log.i(tag, message)
            }
        } finally {
            // sync 路径 tryLock 多拿一层，withLock 已自平衡
            if (sync) lock.unlock()
        }
    }

    private fun format(
        level: Level,
        tag: String,
        message: String,
        error: Throwable?,
    ): String {
        val time = SimpleDateFormat("yyyy-MM-dd HH:mm:ss.SSS", Locale.US)
            .format(Date())
        val body = message.take(MAX_MESSAGE_CHARS)
            .replace("\r", " ").replace("\n", " ⏎ ")
        val head = "$time [${level.tag}] $tag" +
            " (${Thread.currentThread().name}): $body"
        if (error == null) return head
        val stack = StringWriter().also {
            error.printStackTrace(PrintWriter(it))
        }.toString().trimEnd()
        // 堆栈逐行缩进，查看/导出时与下一条分得清
        return head + "\n" + stack.lineSequence()
            .joinToString("\n") { "    $it" }
    }

    /** 追加一行；超限先轮转 app.log → app.log.1（只留一份）。 */
    private fun appendLine(file: File, line: String) {
        // 同步/异步两路写入共用 fileLock，轮转不与追加打架
        synchronized(fileLock) { runCatching {
            file.parentFile?.mkdirs()
            if (file.length() > MAX_FILE_BYTES) {
                val rotated = File(file.path + ".1")
                rotated.delete()
                file.renameTo(rotated)
            }
            file.appendText(line + "\n")
        } }
    }
}
