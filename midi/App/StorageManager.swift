import Foundation

/// 管理空间（27.8.23）：只统计/清理白名单缓存。
/// 曲库 Documents/MIDIPlayer（含回收站）、用户存档、
/// 自定义封面、用户导入音色 Documents/SoundFonts
/// 永不在任何分类内，删除函数也只接受白名单根目录。
enum StorageCategory: String, CaseIterable, Identifiable {
    case covers, importTemp, exportTemp
    case exportRecords, downloadedSoundFonts, logs
    var id: String { rawValue }
    var title: String {
        switch self {
        case .covers: return "封面缓存"
        case .importTemp: return "导入临时文件"
        case .exportTemp: return "预览与导出临时文件"
        case .exportRecords: return "导出记录"
        case .downloadedSoundFonts: return "已下载音色库"
        case .logs: return "诊断日志"
        }
    }
    var detail: String {
        switch self {
        case .covers: return "自动生成的封面图，自定义封面不删"
        case .importTemp: return "存档解包与在线导入的中间文件"
        case .exportTemp: return "分享、批量导出留下的临时副本"
        case .exportRecords: return "只清记录列表，已导出文件不受影响"
        case .downloadedSoundFonts:
            return "按需下载的大库，删后要重新下载；导入的音色不删"
        case .logs: return "本机诊断日志"
        }
    }
    /// 默认勾选：纯缓存默认选；记录/已下载音色要用户主动选。
    var defaultSelected: Bool {
        switch self {
        case .exportRecords, .downloadedSoundFonts: return false
        default: return true
        }
    }
}

struct StorageItem: Identifiable {
    let category: StorageCategory
    let bytes: Int64
    let fileCount: Int
    var id: String { category.rawValue }
}

enum StorageManager {
    private static var tempRoot: URL {
        FileManager.default.temporaryDirectory
    }

    /// 每类白名单根（目录或文件）；记录类无文件根，
    /// 走 UserDefaults 键单独统计/清理。
    private static func roots(
        _ category: StorageCategory
    ) -> [URL] {
        switch category {
        case .covers:
            return [MidiCoverArtEngine.cacheDirectory]
        case .importTemp:
            return ["McArchiveImports", "archive-probe-",
                    "midi-download-"].map {
                tempRoot.appendingPathComponent($0)
            }
        case .exportTemp:
            return ["WorkshopExports", "McArchiveExports",
                    "McInjectExports", "McFolderExports",
                    "batch-export-", "批量导出-",
                    "wc-inject-fn-", "wc-validate-",
                    "mc-music-log-"].map {
                tempRoot.appendingPathComponent($0)
            }
        case .exportRecords:
            return []
        case .downloadedSoundFonts:
            return [CoreSoundFontLocator.directories[1]]
        case .logs:
            let base = FileManager.default.urls(
                for: .applicationSupportDirectory,
                in: .userDomainMask).first ?? tempRoot
            return [base.appendingPathComponent(
                "AppLog", isDirectory: true)]
        }
    }

    /// 前缀根（archive-probe-<uuid> 等）在临时目录
    /// 顶层按名前缀匹配；完整名根直接用。
    private static func matchedURLs(
        _ category: StorageCategory
    ) -> [URL] {
        var out: [URL] = []
        for root in roots(category) {
            let name = root.lastPathComponent
            if name.hasSuffix("-") {
                let parent = root.deletingLastPathComponent()
                let children = (try? FileManager.default
                    .contentsOfDirectory(
                        at: parent,
                        includingPropertiesForKeys: nil)) ?? []
                out += children.filter {
                    $0.lastPathComponent.hasPrefix(name)
                }
            } else if FileManager.default.fileExists(
                atPath: root.path) {
                out.append(root)
            }
        }
        return out
    }

    /// 封面目录只算/删渲染图与签名，_custom.jpg 跳过。
    private static func isProtected(
        _ url: URL, category: StorageCategory
    ) -> Bool {
        category == .covers
            && url.lastPathComponent.hasSuffix("_custom.jpg")
    }

    private static func measure(
        _ url: URL, category: StorageCategory
    ) -> (bytes: Int64, files: Int) {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path,
                            isDirectory: &isDir)
        else { return (0, 0) }
        if !isDir.boolValue {
            if isProtected(url, category: category) {
                return (0, 0)
            }
            let size = (try? url.resourceValues(
                forKeys: [.fileSizeKey]))?.fileSize ?? 0
            return (Int64(size), 1)
        }
        var bytes: Int64 = 0
        var files = 0
        let keys: [URLResourceKey] = [.fileSizeKey, .isDirectoryKey]
        if let walker = fm.enumerator(
            at: url, includingPropertiesForKeys: keys) {
            for case let child as URL in walker {
                if isProtected(child, category: category) {
                    continue
                }
                let values = try? child.resourceValues(
                    forKeys: Set(keys))
                if values?.isDirectory != true {
                    bytes += Int64(values?.fileSize ?? 0)
                    files += 1
                }
            }
        }
        return (bytes, files)
    }

    static func scan() -> [StorageItem] {
        StorageCategory.allCases.map { category in
            if category == .exportRecords {
                let data = UserDefaults.standard.data(
                    forKey: "workshopExportRecords")
                let count = WCExportRecordStore.load().count
                return StorageItem(
                    category: category,
                    bytes: Int64(data?.count ?? 0),
                    fileCount: count)
            }
            var bytes: Int64 = 0
            var files = 0
            for url in matchedURLs(category) {
                let m = measure(url, category: category)
                bytes += m.bytes
                files += m.files
            }
            return StorageItem(category: category,
                               bytes: bytes, fileCount: files)
        }
    }

    /// 清理所选分类，返回实际释放字节（清前-清后）。
    /// 只删白名单根的孩子（封面保留自定义），
    /// 根目录本身保留给后续写入。
    @discardableResult
    static func clear(
        _ selected: Set<StorageCategory>
    ) -> Int64 {
        let before = scan().filter {
            selected.contains($0.category)
        }.reduce(0) { $0 + $1.bytes }
        let fm = FileManager.default
        for category in selected {
            switch category {
            case .exportRecords:
                WCExportRecordStore.clear()
            case .logs:
                AppLog.clear()
            case .covers:
                _ = MidiCoverArtEngine.clearCache()
            default:
                for url in matchedURLs(category) {
                    var isDir: ObjCBool = false
                    guard fm.fileExists(
                        atPath: url.path,
                        isDirectory: &isDir) else { continue }
                    if isDir.boolValue {
                        let children = (try? fm
                            .contentsOfDirectory(
                                at: url,
                                includingPropertiesForKeys: nil))
                            ?? []
                        // 前缀匹配的临时目录整棵删；
                        // 固定根只清孩子保留根
                        if url.lastPathComponent.contains("-")
                            && url.deletingLastPathComponent()
                                .path == tempRoot.path
                            && category != .downloadedSoundFonts {
                            try? fm.removeItem(at: url)
                        } else {
                            for child in children
                            where !isProtected(
                                child, category: category) {
                                try? fm.removeItem(at: child)
                            }
                        }
                    } else {
                        try? fm.removeItem(at: url)
                    }
                }
            }
        }
        let after = scan().filter {
            selected.contains($0.category)
        }.reduce(0) { $0 + $1.bytes }
        return max(before - after, 0)
    }
}
