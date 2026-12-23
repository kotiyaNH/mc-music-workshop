import Foundation

/// 原子落盘：同目录唯一临时文件写满 + fsync + POSIX rename
/// 替换目标。失败只删自建临时文件，绝不删/截断既有目标；
/// rename 替换符号链接本身、不跟随写穿。
enum WCAtomicFile {

    static func write(_ data: Data, to destination: URL) throws {
        let parent = destination.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: parent, withIntermediateDirectories: true)
        let temp = parent.appendingPathComponent(
            ".wc-export-\(UUID().uuidString).tmp")
        do {
            guard FileManager.default.createFile(
                atPath: temp.path, contents: nil) else {
                throw WCError("无法创建导出临时文件")
            }
            let handle = try FileHandle(forWritingTo: temp)
            do {
                try handle.write(contentsOf: data)
                try handle.synchronize()
                try handle.close()
            } catch {
                try? handle.close()
                throw error
            }
            try renameReplacing(temp: temp, destination: destination)
        } catch {
            try? FileManager.default.removeItem(at: temp)
            throw error
        }
    }

    /// 把已写满并 sync 的临时文件原子改名到目标。
    static func renameReplacing(temp: URL, destination: URL) throws {
        let parent = destination.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: parent, withIntermediateDirectories: true)
        guard rename(temp.path, destination.path) == 0 else {
            throw WCError(
                "导出落盘失败（\(String(cString: strerror(errno)))）")
        }
        syncDirectory(parent)
    }

    static func syncDirectory(_ dir: URL) {
        let fd = open(dir.path, O_RDONLY)
        if fd >= 0 {
            fsync(fd)
            close(fd)
        }
    }

    /// 文件身份（设备:inode），符号/硬链接别名同值。
    static func fileIdentity(_ url: URL) -> String? {
        guard let attrs = try? FileManager.default
            .attributesOfItem(atPath: url.path),
              let dev = attrs[.systemNumber] as? NSNumber,
              let ino = attrs[.systemFileNumber] as? NSNumber
        else { return nil }
        return "\(dev.int64Value):\(ino.int64Value)"
    }

    /// 守卫输出不得与输入同文件（路径解析 + inode 双查）。
    static func guardNotAlias(input: URL, output: URL,
                              message: String) throws {
        let inputResolved = input.resolvingSymlinksInPath()
            .standardizedFileURL
        let outputResolved = output.resolvingSymlinksInPath()
            .standardizedFileURL
        guard inputResolved != outputResolved else {
            throw WCError(message)
        }
        if let inputId = fileIdentity(input),
           let outputId = fileIdentity(output),
           inputId == outputId {
            throw WCError(message)
        }
    }
}
