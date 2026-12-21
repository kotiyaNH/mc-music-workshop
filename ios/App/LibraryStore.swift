import Foundation

/// 曲库条目：导入过的 MIDI 副本（应用支持目录 library/）+ 元信息。
struct LibraryEntry: Codable, Identifiable {
    var id: String
    var displayName: String
    var noteCount: Int
    var channelCount: Int
    var durationSec: Double
    var addedAt: Int64 // 毫秒时间戳
}

/// 最近导出记录。
struct ExportRecord: Codable {
    var fileName: String
    var kindLabel: String
    var at: Int64 // 毫秒时间戳
}

/// 曲库与最近导出持久化：MIDI 副本存 library/<id>.mid，
/// 索引存 UserDefaults JSON。全部本地，不联网。移植自安卓 LibraryStore.kt。
enum LibraryStore {

    private static let keyLibrary = "library_entries"
    private static let keyExports = "recent_exports"
    private static let maxExports = 20

    static func libraryDir() -> URL {
        let base = FileManager.default.urls(
            for: .applicationSupportDirectory, in: .userDomainMask
        ).first ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("library", isDirectory: true)
        try? FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: true
        )
        return dir
    }

    static func entries() -> [LibraryEntry] {
        guard let data = UserDefaults.standard.data(forKey: keyLibrary),
              let list = try? JSONDecoder().decode([LibraryEntry].self, from: data)
        else { return [] }
        return list
            .filter { FileManager.default.fileExists(atPath: fileFor(id: $0.id).path) }
            .sorted { $0.addedAt > $1.addedAt }
    }

    static func fileFor(id: String) -> URL {
        libraryDir().appendingPathComponent("\(id).mid")
    }

    /// 把导入的 MIDI 存入曲库（同名同大小同内容视为同一首，更新时间）。
    @discardableResult
    static func add(
        displayName: String,
        bytes: Data,
        noteCount: Int,
        channelCount: Int,
        durationSec: Double
    ) -> LibraryEntry {
        // FNV-1a 内容哈希做 id（安卓用 hashCode，口径不同但行为一致）
        var hash: UInt64 = 14695981039346656037
        for byte in Data("\(displayName):\(bytes.count):".utf8) {
            hash = (hash ^ UInt64(byte)) &* 1099511628211
        }
        for byte in bytes {
            hash = (hash ^ UInt64(byte)) &* 1099511628211
        }
        let id = String(hash, radix: 16)
        try? bytes.write(to: fileFor(id: id))
        let entry = LibraryEntry(
            id: id,
            displayName: displayName,
            noteCount: noteCount,
            channelCount: channelCount,
            durationSec: durationSec,
            addedAt: Int64(Date().timeIntervalSince1970 * 1000)
        )
        let updated = (entries().filter { $0.id != id } + [entry])
            .sorted { $0.addedAt > $1.addedAt }
        saveEntries(updated)
        return entry
    }

    static func remove(id: String) {
        try? FileManager.default.removeItem(at: fileFor(id: id))
        saveEntries(entries().filter { $0.id != id })
    }

    static func clearAll() {
        for entry in entries() {
            try? FileManager.default.removeItem(at: fileFor(id: entry.id))
        }
        saveEntries([])
    }

    private static func saveEntries(_ list: [LibraryEntry]) {
        if let data = try? JSONEncoder().encode(list) {
            UserDefaults.standard.set(data, forKey: keyLibrary)
        }
    }

    static func recentExports() -> [ExportRecord] {
        guard let data = UserDefaults.standard.data(forKey: keyExports),
              let list = try? JSONDecoder().decode([ExportRecord].self, from: data)
        else { return [] }
        return list.sorted { $0.at > $1.at }
    }

    static func recordExport(fileName: String, kindLabel: String) {
        let record = ExportRecord(
            fileName: fileName,
            kindLabel: kindLabel,
            at: Int64(Date().timeIntervalSince1970 * 1000)
        )
        let updated = Array(([record] + recentExports()).prefix(maxExports))
        if let data = try? JSONEncoder().encode(updated) {
            UserDefaults.standard.set(data, forKey: keyExports)
        }
    }
}

/// 应用区文件目录（沙盒 Windows 文件对话框的浏览根）：
/// Documents/导入（外部文件归档）、Documents/导出（导出产物，文件 App 可见）。
enum AppFiles {
    static var documentsDir: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
    }

    static var importDir: URL { ensure(documentsDir.appendingPathComponent("导入", isDirectory: true)) }
    static var exportDir: URL { ensure(documentsDir.appendingPathComponent("导出", isDirectory: true)) }

    @discardableResult
    static func ensure(_ dir: URL) -> URL {
        try? FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: true
        )
        return dir
    }

    static func ensureDirectories() {
        _ = importDir
        _ = exportDir
        _ = LibraryStore.libraryDir()
        _ = SampleBank.customDir()
    }

    /// 外部文件归档进「导入」文件夹（同名同大小跳过，不同则加序号），返回归档后 URL。
    @discardableResult
    static func archiveCopy(of source: URL, into directory: URL) -> URL? {
        let fm = FileManager.default
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: source) else { return nil }
        var dest = directory.appendingPathComponent(source.lastPathComponent)
        if fm.fileExists(atPath: dest.path) {
            if let existing = try? Data(contentsOf: dest), existing == data {
                return dest
            }
            let base = source.deletingPathExtension().lastPathComponent
            let ext = source.pathExtension
            var n = 2
            repeat {
                let name = ext.isEmpty ? "\(base) (\(n))" : "\(base) (\(n)).\(ext)"
                dest = directory.appendingPathComponent(name)
                n += 1
            } while fm.fileExists(atPath: dest.path)
        }
        do {
            try data.write(to: dest)
            return dest
        } catch {
            return nil
        }
    }
}
