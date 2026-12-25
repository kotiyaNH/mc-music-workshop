import Foundation

/// 信号 handler 专用预开 fd（全局量，C 回调可直接引用）
private var appLogCrashFD: Int32 = -1

// MARK: - 应用日志（诊断用，与安卓 AppLog.kt 对称）
//
// 模块编号：
//   01 环形缓冲（内存最近 500 条，线程安全）
//   02 文件落盘（Application Support/AppLog/app.log，
//      512KB 轮转一份 .1）
//   03 崩溃捕获（NSException + 致命信号，落盘后链回原
//      处理/恢复默认重抛，不吞崩溃）
//   04 对外 API（分级/关键操作/查看快照/导出/清空）
//
// 接入：AppLog.install() 幂等，越早越好（当前在设置打开
// 时接入；日后入口加一行即可提前到冷启动）。install 前的
// 日志只进环形缓冲，install 时补落盘，不丢。
// 约定：不要把曲名、文件路径、令牌等隐私写进日志；
// 导出只由用户在设置里主动分享。

enum AppLog {

    // 01 环形缓冲
    private static let capacity = 500
    private static let maxMessageChars = 4_000

    // 02 文件落盘
    private static let maxFileBytes: UInt64 = 512 * 1024
    // 递归锁：崩溃 handler 可能在已持锁线程上重入
    private static let lock = NSRecursiveLock()
    private static var ring: [String] = []
    private static let writer = DispatchQueue(
        label: "ci.kz.kotiya.midiplayer.app-log")
    private static var logFileURL: URL?
    private static var installed = false
    private static var previousExceptionHandler:
        (@convention(c) (NSException) -> Void)?

    enum Level: String {
        case debug = "D", info = "I", warn = "W", error = "E"
        case action = "A", crash = "C"
    }

    /// 幂等接入：定落盘文件、装崩溃 handler、记会话头。
    static func install() {
        lock.lock()
        if installed {
            lock.unlock()
            return
        }
        installed = true
        let base = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent(
            "AppLog", isDirectory: true)
        try? FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("app.log")
        logFileURL = file
        appLogCrashFD = open(file.path, O_WRONLY | O_CREAT | O_APPEND, 0o644)
        // install 前积压的环形缓冲补落盘（锁内入队保序）
        let backlog = ring
        writer.async { backlog.forEach { appendLine($0, to: file) } }
        // handler 安装也在锁内：旧版解锁后才装，
        // 并发 install 的第二个调用见 installed
        // 直接返回、以为已装完，崩溃 handler 实际
        // 还没挂上，窗口期崩溃丢日志。
        installCrashHandlers()
        lock.unlock()
        let version = Bundle.main.infoDictionary?[
            "CFBundleShortVersionString"] as? String ?? "?"
        let build = Bundle.main.infoDictionary?[
            "CFBundleVersion"] as? String ?? "?"
        info("AppLog",
             "会话开始 v\(version) (\(build)) "
                 + ProcessInfo.processInfo.operatingSystemVersionString)
    }

    // 03 崩溃捕获
    private static func installCrashHandlers() {
        previousExceptionHandler = NSGetUncaughtExceptionHandler()
        NSSetUncaughtExceptionHandler { exception in
            AppLog.record(
                .crash, tag: "Crash",
                message: "未捕获异常 \(exception.name.rawValue)："
                    + (exception.reason ?? "无原因")
                    + "\n" + exception.callStackSymbols
                        .joined(separator: "\n"),
                sync: true)
            AppLog.previousExceptionHandler?(exception)
        }
        // 致命信号（Swift fatalError/野指针等）：单次
        // dprintf 直写预开 fd，随后恢复默认处理重抛，
        // 系统照常生成崩溃报告。
        for sig in [SIGABRT, SIGSEGV, SIGBUS, SIGILL, SIGFPE,
                    SIGTRAP] {
            signal(sig) { received in
                let fd = appLogCrashFD
                if fd >= 0 {
                    // 单次 dprintf 直写预开 fd，不走 Swift
                    // 分配路径；随后 fsync 保证落盘
                    let msg: StaticString = "\n[CRASH] signal\n"
                    msg.withUTF8Buffer { buf in
                        _ = write(fd, buf.baseAddress, buf.count)
                    }
                    fsync(fd)
                }
                signal(received, SIG_DFL)
                raise(received)
            }
        }
    }

    // 04 对外 API

    static func debug(_ tag: String, _ message: String) {
        record(.debug, tag: tag, message: message)
    }

    static func info(_ tag: String, _ message: String) {
        record(.info, tag: tag, message: message)
    }

    static func warn(_ tag: String, _ message: String,
                     error: Error? = nil) {
        record(.warn, tag: tag, message: message, error: error)
    }

    static func error(_ tag: String, _ message: String,
                      error: Error? = nil) {
        record(.error, tag: tag, message: message, error: error)
    }

    /// 关键操作：导入/导出/删除/清空等用户动作留痕。
    static func action(_ name: String, detail: String? = nil) {
        record(.action, tag: "Action",
               message: detail.flatMap {
                   $0.isEmpty ? nil : "\(name)：\($0)"
               } ?? name)
    }

    /// 环形缓冲快照（旧→新），设置里查看用。
    static func entries() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return ring
    }

    static var entryCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return ring.count
    }

    /// 落盘文件大小（未 install 时为 0）。
    static var fileSizeBytes: Int64 {
        lock.lock()
        let url = logFileURL
        lock.unlock()
        guard let url,
              let size = try? FileManager.default
                  .attributesOfItem(atPath: url.path)[.size]
                  as? NSNumber
        else { return 0 }
        return size.int64Value
    }

    /// 导出快照：以落盘文件（含 .1）为准，未 install 时
    /// 退回环形缓冲；写临时文件走系统分享。
    static func exportURL() throws -> URL {
        install()
        flush()
        lock.lock()
        let logFile = logFileURL
        lock.unlock()
        var text = ""
        if let file = logFile {
            let rotated = URL(fileURLWithPath: file.path + ".1")
            if let old = try? String(
                contentsOf: rotated, encoding: .utf8) {
                text += old
            }
            if let current = try? String(
                contentsOf: file, encoding: .utf8) {
                text += current
            }
        }
        if text.isEmpty {
            text = entries().joined(separator: "\n")
        }
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.dateFormat = "yyyyMMdd-HHmmss"
        let out = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "mc-music-log-\(stamp.string(from: Date())).txt")
        try (text.isEmpty ? "（日志为空）\n" : text)
            .write(to: out, atomically: true, encoding: .utf8)
        return out
    }

    /// 清空环形缓冲与落盘文件（含轮转份）。
    static func clear() {
        lock.lock()
        ring.removeAll()
        let file = logFileURL
        if let file {
            // 与异步写入同队列串行，避免清完又被旧任务写回；
            // 信号 fd 指向旧 inode，清后重开指向新文件
            writer.async {
                try? FileManager.default.removeItem(at: file)
                try? FileManager.default.removeItem(
                    at: URL(fileURLWithPath: file.path + ".1"))
                if appLogCrashFD >= 0 { close(appLogCrashFD) }
                appLogCrashFD = open(file.path,
                               O_WRONLY | O_CREAT | O_APPEND, 0o644)
            }
        }
        lock.unlock()
        flush()
    }

    /// 等异步落盘队列排空（导出/清空前用）。
    static func flush() {
        writer.sync {}
    }

    private static func record(
        _ level: Level, tag: String, message: String,
        error: Error? = nil, sync: Bool = false
    ) {
        let line = format(level, tag: tag, message: message,
                          error: error)
        lock.lock()
        if ring.count >= capacity { ring.removeFirst() }
        ring.append(line)
        if let file = logFileURL {
            if sync || level == .crash || level == .error {
                // 错误/崩溃同步落盘，进程马上可能没了；
                // 仍走 writer 队列与异步追加串行，不撕裂
                writer.sync { appendLine(line, to: file) }
            } else {
                writer.async { appendLine(line, to: file) }
            }
        }
        lock.unlock()
        NSLog("[%@] %@: %@", level.rawValue, tag, message)
    }

    private static func format(
        _ level: Level, tag: String, message: String,
        error: Error?
    ) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        let cap = level == .crash ? 12_000 : maxMessageChars
        let lines = String(message.prefix(cap))
            .replacingOccurrences(of: "\r", with: " ")
            .components(separatedBy: "\n")
        let thread = Thread.isMainThread
            ? "main" : (Thread.current.name ?? "bg")
        var head = "\(formatter.string(from: Date())) "
            + "[\(level.rawValue)] \(tag) (\(thread)): "
            + (lines.first ?? "")
        if lines.count > 1 {
            // 堆栈等多行内容逐行缩进，与下一条分得清
            head += "\n" + lines.dropFirst()
                .map { "    \($0)" }.joined(separator: "\n")
        }
        if let error {
            head += "\n    " + String(
                describing: error)
                .replacingOccurrences(of: "\n", with: "\n    ")
        }
        return head
    }

    /// 追加一行；超限先轮转 app.log → app.log.1（只留
    /// 一份）并重开信号 fd。只在 writer 队列上调用，
    /// 同步/异步两路天然串行。
    private static func appendLine(_ line: String, to file: URL) {
        let fm = FileManager.default
        if let size = (try? fm.attributesOfItem(
            atPath: file.path)[.size]) as? NSNumber,
           size.uint64Value > maxFileBytes {
            let rotated = URL(fileURLWithPath: file.path + ".1")
            try? fm.removeItem(at: rotated)
            try? fm.moveItem(at: file, to: rotated)
            if appLogCrashFD >= 0 { close(appLogCrashFD) }
            appLogCrashFD = open(file.path,
                           O_WRONLY | O_CREAT | O_APPEND, 0o644)
        }
        guard let data = (line + "\n").data(using: .utf8)
        else { return }
        if let handle = try? FileHandle(forWritingTo: file) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            try? data.write(to: file)
        }
    }
}
