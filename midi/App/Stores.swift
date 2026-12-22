import Foundation
import CryptoKit

struct Song: Identifiable, Hashable {
    let id: String
    let title: String
    let url: URL
    let duration: Double
    let channelCount: Int
    let noteCount: Int
    var subtitle: String {
        "\(formatTime(duration)) · \(channelCount) 通道 · \(noteCount) 音符"
    }
}

func formatTime(_ seconds: Double) -> String {
    guard seconds.isFinite, seconds >= 0 else { return "0:00" }
    let total = Int(seconds.rounded())
    return String(format: "%d:%02d", total / 60, total % 60)
}

func formatTimeTenths(_ seconds: Double) -> String {
    guard seconds.isFinite, seconds >= 0 else { return "0:00.0" }
    let tenths = Int((seconds * 10).rounded())
    return String(format: "%d:%02d.%d", tenths / 600, (tenths / 10) % 60, tenths % 10)
}

// MARK: - 播放记忆（收藏 / 最近播放 / 断点续播，双端同规则）

@MainActor
final class PlaybackMemory: ObservableObject {
    static let shared = PlaybackMemory()
    @Published private(set) var favorites: Set<String> = []
    @Published private(set) var lastPlayed: [String: Double] = [:]
    @Published private(set) var resume: [String: Double] = [:]

    private let defaults = UserDefaults.standard

    init() {
        favorites = Set(defaults.stringArray(forKey: "favSongs") ?? [])
        lastPlayed = defaults.dictionary(forKey: "lastPlayedSongs")
            as? [String: Double] ?? [:]
        resume = defaults.dictionary(forKey: "resumeSongs")
            as? [String: Double] ?? [:]
    }

    private func save() {
        defaults.set(Array(favorites), forKey: "favSongs")
        defaults.set(lastPlayed, forKey: "lastPlayedSongs")
        defaults.set(resume, forKey: "resumeSongs")
    }

    func isFavorite(_ id: String) -> Bool { favorites.contains(id) }

    func toggleFavorite(_ id: String) {
        if favorites.contains(id) { favorites.remove(id) }
        else { favorites.insert(id) }
        save()
    }

    func recordPlayed(_ id: String) {
        lastPlayed[id] = Date().timeIntervalSince1970
        // 只保留最近 50 首的时间戳，防无限增长（最近播放只用前 5）
        if lastPlayed.count > 50 {
            lastPlayed = Dictionary(uniqueKeysWithValues:
                lastPlayed.sorted { $0.value > $1.value }.prefix(50)
                    .map { ($0.key, $0.value) })
        }
        save()
    }

    /// 进度太靠前（<3s）或接近结尾视为没听/听完，清掉断点。
    func saveResume(id: String, position: Double, duration: Double) {
        // 值没变不写盘（断点每 5 秒保存一次）
        if position < 3 || (duration > 0 && position > duration - 3) {
            guard resume[id] != nil else { return }
            resume.removeValue(forKey: id)
        } else {
            guard resume[id] != position else { return }
            resume[id] = position
        }
        save()
    }

    func resumePosition(id: String, duration: Double) -> Double {
        guard let pos = resume[id], pos >= 3,
              duration <= 0 || pos < duration - 3 else { return 0 }
        return pos
    }

    func clear(id: String) {
        favorites.remove(id)
        lastPlayed.removeValue(forKey: id)
        resume.removeValue(forKey: id)
        save()
    }

    func recentIDs(limit: Int = 5) -> [String] {
        lastPlayed.sorted { $0.value > $1.value }
            .prefix(limit).map(\.key)
    }
}

// MARK: - 曲库

@MainActor
final class LibraryStore: ObservableObject {
    @Published private(set) var songs: [Song] = []
    @Published var errorMessage: String?
    /// 已解析曲目缓存（路径 -> 修改时间/大小/曲目）：reload 时
    /// 未变文件直接复用，不再全库重解析卡主线程。
    private var songCache: [String: (mtime: Date, size: Int, song: Song)] = [:]

    private var directory: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent("MIDIPlayer", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    init() { reload() }

    func reload() {
        var result: [Song] = []
        let files = (try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        let midiFiles = files
            .filter { ["mid", "midi"].contains($0.pathExtension.lowercased()) }
            .sorted {
                let a = (try? $0.resourceValues(forKeys: [.contentModificationDateKey])
                    .contentModificationDate) ?? .distantPast
                let b = (try? $1.resourceValues(forKeys: [.contentModificationDateKey])
                    .contentModificationDate) ?? .distantPast
                return a > b
            }
        for url in midiFiles {
            let values = try? url.resourceValues(
                forKeys: [.contentModificationDateKey, .fileSizeKey])
            let mtime = values?.contentModificationDate ?? .distantPast
            let size = values?.fileSize ?? -1
            if let cached = songCache[url.path],
               cached.mtime == mtime, cached.size == size {
                result.append(cached.song)
            } else if let song = Self.makeSong(url: url) {
                songCache[url.path] = (mtime, size, song)
                result.append(song)
            }
        }
        // 清掉已删文件的缓存项
        let alive = Set(midiFiles.map(\.path))
        songCache = songCache.filter { alive.contains($0.key) }
        songs = result
    }

    private static func makeSong(url: URL) -> Song? {
        guard let data = try? Data(contentsOf: url),
              let parsed = try? ParsedMIDI.parse(data) else { return nil }
        return Song(id: url.path,
                    title: url.deletingPathExtension().lastPathComponent,
                    url: url,
                    duration: parsed.duration,
                    channelCount: parsed.channels.count,
                    noteCount: parsed.notes.count)
    }

    /// 导入单个 MIDI（文件选择器副本或外部 App 打开）
    @discardableResult
    func importFile(at source: URL) -> Song? {
        importFiles(at: [source]).first
    }

    /// 多选批量导入；逐个验证，失败的汇总报错、成功的照常入库
    @discardableResult
    func importFiles(at sources: [URL]) -> [Song] {
        var imported: [Song] = []
        var failures: [String] = []
        // 已有曲目内容哈希表：重复导入直接打开已有，不再堆「名字 2.mid」副本
        var hashToSong: [String: Song] = [:]
        // 先按文件大小过滤再算哈希：大小不同内容必不同，
        // 避免每次导入把整个曲库读一遍（拿不到大小时全量兜底）
        let sourceSizes = Set(sources.compactMap {
            (try? FileManager.default.attributesOfItem(atPath: $0.path))?[.size] as? Int
        })
        for song in songs {
            let url = song.url
            if !sourceSizes.isEmpty {
                let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize
                if let size, !sourceSizes.contains(size) { continue }
            }
            if let data = try? Data(contentsOf: url) {
                hashToSong[Self.contentHash(data)] = song
            }
        }
        var duplicates: [String] = []
        for source in sources {
            let scoped = source.startAccessingSecurityScopedResource()
            var scopedStopped = false
            do {
                let data = try Data(contentsOf: source)
                if scoped {
                    source.stopAccessingSecurityScopedResource()
                    scopedStopped = true
                }
                if let existing = hashToSong[Self.contentHash(data)] {
                    duplicates.append(existing.title)
                    if !imported.contains(where: { $0.id == existing.id }) {
                        imported.append(existing)
                    }
                    continue
                }
                guard data.count >= 14, data.prefix(4) == Data("MThd".utf8) else {
                    failures.append("\(source.lastPathComponent)：不是 MIDI 文件（文件头不是 MThd）")
                    continue
                }
                _ = try ParsedMIDI.parse(data)
                var name = source.lastPathComponent
                if name.isEmpty { name = "未命名.mid" }
                if !["mid", "midi"].contains((name as NSString).pathExtension.lowercased()) {
                    name += ".mid"
                }
                var dest = directory.appendingPathComponent(name)
                var counter = 2
                while FileManager.default.fileExists(atPath: dest.path) {
                    let base = (name as NSString).deletingPathExtension
                    let ext = (name as NSString).pathExtension
                    dest = directory.appendingPathComponent("\(base) \(counter).\(ext)")
                    counter += 1
                }
                try data.write(to: dest)
                if let song = Self.makeSong(url: dest) {
                    imported.append(song)
                    // 同批重复文件也去重
                    hashToSong[Self.contentHash(data)] = song
                } else {
                    // 写盘后解析不出曲目：删掉坏副本并明确报错，
                    // 不留「文件在目录里但曲库看不见」的静默失败
                    try? FileManager.default.removeItem(at: dest)
                    failures.append("\(source.lastPathComponent)：解析失败，未入库")
                }
            } catch {
                if scoped && !scopedStopped {
                    source.stopAccessingSecurityScopedResource()
                }
                failures.append("\(source.lastPathComponent)：\(error.localizedDescription)")
            }
        }
        reload()
        // reload 后 id 以路径为准，回填最新对象
        let ids = Set(imported.map(\.id))
        let result = songs.filter { ids.contains($0.id) }
        if result.count < imported.count {
            failures.append("有 \(imported.count - result.count) 首未能在曲库中显示，请重试导入")
        }
        if !failures.isEmpty {
            errorMessage = "导入失败 \(failures.count) 个：\n" + failures.joined(separator: "\n")
        } else if !duplicates.isEmpty {
            errorMessage = "已在曲库中，未重复导入：\n"
                + duplicates.joined(separator: "\n")
        }
        return result
    }

    func delete(song: Song) {
        try? FileManager.default.removeItem(at: song.url)
        PlaybackMemory.shared.clear(id: song.id)
        reload()
    }

    private static func contentHash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - 音色库（sf2）

struct SoundFontItem: Identifiable, Hashable {
    let id: String
    let name: String
    /// 已导入库的文件地址；内置库为 nil，靠 bundleResource 解析包内文件。
    let url: URL?
    let sizeText: String
    /// 内置库在 App 包内的文件名（如 "GeneralUser-GS.sf2"），
    /// 已导入库为 nil。三套内置库都不可删。
    let bundleResource: String?
    var isBuiltin: Bool { bundleResource != nil }
    /// 去掉「（内置）」后缀的短名（预设胶囊 / 音轨标签用）。
    var shortName: String {
        name.hasSuffix("（内置）") ? String(name.dropLast(4)) : name
    }
}

@MainActor
final class SoundFontStore: ObservableObject {
    @Published private(set) var items: [SoundFontItem] = []
    @Published private(set) var selectedID: String {
        didSet { UserDefaults.standard.set(selectedID, forKey: "selectedSoundFont") }
    }
    @Published var errorMessage: String?

    static let builtinID = "builtin-generaluser-gs"
    static let fluidID = "builtin-fluidr3mono"
    static let timGMID = "builtin-timgm6mb"

    /// 三套内置库（顺序即预设胶囊顺序，包内文件名与 CI 放入 App/ 的一致）。
    static let builtinItems: [SoundFontItem] = [
        SoundFontItem(id: builtinID, name: "GeneralUser GS（内置）",
                      url: nil, sizeText: "约 32 MB",
                      bundleResource: "GeneralUser-GS.sf2"),
        SoundFontItem(id: fluidID, name: "FluidR3 Mono（内置）",
                      url: nil, sizeText: "随包附带",
                      bundleResource: "FluidR3Mono_GM.sf2"),
        SoundFontItem(id: timGMID, name: "TimGM6mb（内置）",
                      url: nil, sizeText: "随包附带",
                      bundleResource: "TimGM6mb.sf2"),
    ]

    private var directory: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent("SoundFonts", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    init() {
        selectedID = UserDefaults.standard.string(forKey: "selectedSoundFont")
            ?? Self.builtinID
        reload()
        if !items.contains(where: { $0.id == selectedID }) {
            selectedID = Self.builtinID
        }
    }

    var selected: SoundFontItem {
        items.first { $0.id == selectedID } ?? items[0]
    }

    var builtinLibraryItems: [SoundFontItem] { items.filter(\.isBuiltin) }
    var importedItems: [SoundFontItem] { items.filter { !$0.isBuiltin } }

    func item(forID id: String) -> SoundFontItem? {
        items.first { $0.id == id }
    }

    /// 按库 id 解析文件地址：内置库在 App 包内，已导入库在应用区。
    func url(forID id: String) -> URL? {
        guard let item = item(forID: id) else { return nil }
        return url(for: item)
    }

    func url(for item: SoundFontItem) -> URL? {
        if let url = item.url { return url }
        guard let resource = item.bundleResource else { return nil }
        let name = (resource as NSString).deletingPathExtension
        let ext = (resource as NSString).pathExtension
        return Bundle.main.url(forResource: name, withExtension: ext)
    }

    /// 当前全局选中库的文件地址（按选中库解析）。
    var currentURL: URL? { url(for: selected) }

    /// 音色 id 的显示名：音符盒 / 库短名 / 未知 id 兜底。
    func timbreLabel(forID id: String) -> String {
        if id == PlayerEngine.noteBlockTimbreID { return "音符盒" }
        return item(forID: id)?.shortName ?? "未知音色库"
    }

    func reload() {
        var result = Self.builtinItems
        let files = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        for url in files.filter({ $0.pathExtension.lowercased() == "sf2" })
            .sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            result.append(SoundFontItem(
                id: url.path,
                name: url.deletingPathExtension().lastPathComponent,
                url: url,
                sizeText: ByteCountFormatter.string(fromByteCount: Int64(size),
                                                    countStyle: .file),
                bundleResource: nil))
        }
        items = result
    }

    func select(_ item: SoundFontItem) {
        selectedID = item.id
    }

    /// 导入自定义 sf2：复制进应用区并选中。
    /// sf3（Ogg 压缩采样）/ dls 明确不支持，直接报错不入库。
    @discardableResult
    func importFile(at source: URL) -> Bool {
        let ext = source.pathExtension.lowercased()
        if ext == "sf3" {
            errorMessage = "不支持 SF3 音色库（Ogg 压缩采样），请换 SF2 格式。"
            return false
        }
        if ext == "dls" {
            errorMessage = "不支持 DLS 音色库，请换 SF2 格式。"
            return false
        }
        guard ext == "sf2" else {
            errorMessage = "请选择 .sf2 音色库文件（SF3 / DLS 不支持）。"
            return false
        }
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        do {
            // 只读文件头校验 RIFF/sfbk 魔数，不整份读入（大库不卡）
            let handle = try FileHandle(forReadingFrom: source)
            defer { try? handle.close() }
            let head = handle.readData(ofLength: 12)
            guard head.count == 12,
                  Array(head[0..<4]) == Array("RIFF".utf8),
                  Array(head[8..<12]) == Array("sfbk".utf8) else {
                errorMessage = "这不是有效的 SF2 音色库（文件头校验失败）。"
                return false
            }
            var dest = directory.appendingPathComponent(source.lastPathComponent)
            var counter = 2
            while FileManager.default.fileExists(atPath: dest.path) {
                let base = source.deletingPathExtension().lastPathComponent
                dest = directory.appendingPathComponent("\(base) \(counter).sf2")
                counter += 1
            }
            try FileManager.default.copyItem(at: source, to: dest)
            reload()
            selectedID = dest.path
            return true
        } catch {
            errorMessage = "音色库导入失败：\(error.localizedDescription)"
            return false
        }
    }

    func delete(_ item: SoundFontItem) {
        // 三套内置库不可删（UI 也不给删除按钮，这里再兜底）
        guard !item.isBuiltin, let url = item.url else { return }
        try? FileManager.default.removeItem(at: url)
        if selectedID == item.id { selectedID = Self.builtinID }
        reload()
    }
}
