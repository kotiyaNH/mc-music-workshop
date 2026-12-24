import Foundation

// MARK: - 存档压缩包导入（文件夹授权的兜底全支持）
//
// 为什么必须有这条路：网易 MC 在 iOS 上不把
// minecraftWorlds 暴露给「文件」App，文件夹选择器里
// 根本找不到/点不开存档目录——不是按钮坏了，是系统
// 不给。合法兜底 = 用户把存档压缩包（.zip/.mcworld）
// 分享/导入进来，工坊在沙盒里解压只读识别。
// - 解压防 zip-slip（拒绝 .. / 绝对路径 / 符号链接条目
//   落盘后校验仍在容器内）、条目数/单条目/总量封顶、
//   CRC 由 WCZipReader.entryData 校验；
// - 存档可位于包根、单层文件夹、minecraftWorlds 子层
//   或任意 ≤6 层嵌套，逐个找 level.dat；
// - 进来时加密状态由 WCMcFolder.listSaves 同口径探测
//   明示，扫描自动解密只读，磁盘（解压副本）不改；
// - 导出重新打包保持当前状态：进来加密出去仍加密、
//   进来明文出去仍明文，除非用户明确点加密/解密统一。

enum WCArchiveImport {

    struct Imported: Sendable {
        /// 解压容器目录（沙盒临时区，调用方负责保留/清理）。
        var container: URL
        var archiveName: String
        var saves: [WCMcSaveEntry]
    }

    private static let maxEntries = 200_000
    private static let maxEntryBytes = 512 * 1024 * 1024
    private static let maxTotalBytes = 2 * 1024 * 1024 * 1024

    /// 导入存档压缩包：校验 zip 魔数 → 安全解压 →
    /// 定位全部世界存档。失败抛人话错误，绝不静默。
    static func importArchive(at url: URL) throws -> Imported {
        let fm = FileManager.default
        let ext = url.pathExtension.lowercased()
        // 魔数先行：扩展名可伪造，内容说了算。
        guard let handle = try? FileHandle(forReadingFrom: url),
              let magic = try? handle.read(upToCount: 4),
              magic.count == 4 else {
            throw WCError("读不到这个文件，请重新选择存档压缩包。")
        }
        try? handle.close()
        let isZip = magic[0] == 0x50 && magic[1] == 0x4B
            && (magic[2] == 0x03 || magic[2] == 0x05
                || magic[2] == 0x07)
        guard isZip else {
            if ext == "7z" || ext == "rar" {
                throw WCError(".\(ext) 压缩包暂不支持，请先解压后"
                    + "重新压缩成 .zip 再导入，或直接导入"
                    + " .mcworld 存档。")
            }
            throw WCError("这不是 zip 存档压缩包（.\(ext)）。"
                + "请导入存档 .zip 或 .mcworld 文件。")
        }

        let reader = try WCZipReader(url: url)
        defer { reader.close() }
        guard reader.entries.count <= maxEntries else {
            throw WCError("压缩包条目太多"
                + "（\(reader.entries.count)），已拒绝导入。")
        }
        var total = 0
        for meta in reader.entries {
            guard meta.rawSize >= 0,
                  meta.rawSize <= maxEntryBytes else {
                throw WCError("压缩包里有超大文件"
                    + "（\(meta.name)），已拒绝导入。")
            }
            total += meta.rawSize
            guard total <= maxTotalBytes else {
                throw WCError("存档解压后超过 2GB，已拒绝导入。")
            }
        }

        let container = fm.temporaryDirectory
            .appendingPathComponent("McArchiveImports",
                                    isDirectory: true)
            .appendingPathComponent(UUID().uuidString,
                                    isDirectory: true)
        do {
            try fm.createDirectory(at: container,
                                   withIntermediateDirectories: true)
            let containerPath = container.standardizedFileURL.path
            for meta in reader.entries {
                // 跳过目录项与 macOS 资源叉垃圾。
                if meta.name.hasSuffix("/")
                    || meta.name.hasPrefix("__MACOSX/")
                    || meta.name.contains("/__MACOSX/") { continue }
                guard let dest = safeDestination(
                    entryName: meta.name, container: container,
                    containerPath: containerPath) else {
                    throw WCError("压缩包里有不安全的路径"
                        + "（\(meta.name)），已拒绝导入。")
                }
                let data = try reader.entryData(
                    meta, maxBytes: maxEntryBytes)
                try fm.createDirectory(
                    at: dest.deletingLastPathComponent(),
                    withIntermediateDirectories: true)
                // 符号链接条目解压成普通文件内容后，
                // 再校验落点仍在容器内（防链接目录穿越）。
                let parentPath = dest.deletingLastPathComponent()
                    .resolvingSymlinksInPath().standardizedFileURL.path
                guard parentPath == containerPath
                        || parentPath.hasPrefix(containerPath + "/")
                else {
                    throw WCError("压缩包里有不安全的路径"
                        + "（\(meta.name)），已拒绝导入。")
                }
                try data.write(to: dest, options: [.atomic])
            }
        } catch {
            try? fm.removeItem(at: container)
            throw error
        }

        let saves = findSaves(in: container)
        guard !saves.isEmpty else {
            try? fm.removeItem(at: container)
            throw WCError("压缩包里没找到世界存档"
                + "（没有 level.dat）。请确认压缩的是存档"
                + "文件夹本身，或包含 minecraftWorlds 的包。")
        }
        return Imported(
            container: container,
            archiveName: url.lastPathComponent,
            saves: saves)
    }

    /// zip-slip 防护：拒绝绝对路径、..、空组件与反斜杠
    /// 穿越，落点必须严格在容器内。
    private static func safeDestination(
        entryName: String, container: URL, containerPath: String
    ) -> URL? {
        let normalized = entryName.replacingOccurrences(
            of: "\\", with: "/")
        guard !normalized.hasPrefix("/"),
              !normalized.contains(":") else { return nil }
        var dest = container
        for part in normalized.split(separator: "/") {
            let component = String(part)
            guard component != "..", component != ".",
                  !component.isEmpty else { return nil }
            dest.appendPathComponent(component)
        }
        let path = dest.standardizedFileURL.path
        guard path.hasPrefix(containerPath + "/") else { return nil }
        return dest
    }

    /// 找存档：先走 listSaves 常规口径（根/子层/
    /// minecraftWorlds），找不到再深度 ≤6 递归找
    /// level.dat，兼容任意嵌套打包。
    private static func findSaves(in container: URL) -> [WCMcSaveEntry] {
        if let found = try? WCMcFolder.listSaves(root: container),
           !found.isEmpty {
            return found
        }
        let fm = FileManager.default
        var saves: [WCMcSaveEntry] = []
        var seen = Set<String>()
        func walk(_ dir: URL, depth: Int) {
            guard depth <= 6, saves.count < 200 else { return }
            if fm.fileExists(
                atPath: dir.appendingPathComponent("level.dat").path),
               let found = try? WCMcFolder.listSaves(root: dir) {
                for save in found
                where seen.insert(save.url.standardizedFileURL.path)
                    .inserted {
                    saves.append(save)
                }
                return
            }
            let children = (try? fm.contentsOfDirectory(
                at: dir, includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles])) ?? []
            for child in children
            where (try? child.resourceValues(
                forKeys: [.isDirectoryKey]))?.isDirectory == true {
                walk(child, depth: depth + 1)
            }
        }
        walk(container, depth: 0)
        return saves
    }

    /// 重新打包存档导出：保持当前加密状态原样打包
    /// （进来加密出去加密、进来明文出去明文），
    /// 条目以存档根为包根，与游戏导入口径一致。
    static func exportArchive(
        save: WCMcSaveEntry, to destination: URL
    ) throws {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: save.url,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]) else {
            throw WCError("读不到存档目录，无法打包导出。")
        }
        let rootPath = save.url.standardizedFileURL.path
        var entries: [WCZip.FileEntry] = []
        for case let file as URL in enumerator {
            guard (try? file.resourceValues(
                forKeys: [.isRegularFileKey]))?.isRegularFile == true
            else { continue }
            let path = file.standardizedFileURL.path
            guard path.hasPrefix(rootPath + "/") else { continue }
            let relative = String(path.dropFirst(rootPath.count + 1))
            // 导出子目录与备份不进存档包。
            if relative.hasPrefix(WCMcFolder.exportFolderName + "/")
                || relative.contains(".backup-") { continue }
            entries.append(WCZip.FileEntry(
                name: relative, url: file, storeOnly: false))
        }
        guard !entries.isEmpty else {
            throw WCError("存档目录是空的，无法打包导出。")
        }
        guard entries.count < 0xFFFF else {
            throw WCError("存档文件太多，无法打包成单个 zip。")
        }
        entries.sort { $0.name < $1.name }
        try WCZip.writeFiles(entries, to: destination)
        // 回读校验：包能打开且条目数一致才算成功。
        let reader = try WCZipReader(url: destination)
        defer { reader.close() }
        guard reader.entries.count == entries.count else {
            throw WCError("打包回读校验失败，请重试导出。")
        }
    }
}
