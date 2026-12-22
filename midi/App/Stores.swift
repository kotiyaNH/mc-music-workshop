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

    /// 重命名后记忆迁移（收藏/最近/断点跟新路径走）
    func migrate(from oldID: String, to newID: String) {
        guard oldID != newID else { return }
        if favorites.remove(oldID) != nil { favorites.insert(newID) }
        if let v = lastPlayed.removeValue(forKey: oldID) {
            lastPlayed[newID] = v
        }
        if let v = resume.removeValue(forKey: oldID) {
            resume[newID] = v
        }
        save()
    }

    func clear(id: String) {
        favorites.remove(id)
        lastPlayed.removeValue(forKey: id)
        resume.removeValue(forKey: id)
        save()
    }

    /// 曲库扫描后清掉不存在曲目的残留（回收站原路径保留）。
    func pruneUnknown(validIDs: Set<String>) {
        let fav = favorites.intersection(validIDs)
        let played = lastPlayed.filter { validIDs.contains($0.key) }
        let res = resume.filter { validIDs.contains($0.key) }
        guard fav != favorites || played != lastPlayed
                || res != resume else { return }
        favorites = fav
        lastPlayed = played
        resume = res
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
        // 扫描失败绝不清空曲库与收藏/断点/每轨音色：
        // 保留旧数据，下次扫描成功再对齐（同安卓）
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey])
        else { return }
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
        // 收藏/最近/断点/每轨音色只清真不存在的曲目；
        // 回收站里的按原路径保留，恢复后不丢
        var known = alive
        for trashed in trashFiles() {
            known.insert(directory
                .appendingPathComponent(trashOriginalName(trashed)).path)
        }
        PlaybackMemory.shared.pruneUnknown(validIDs: known)
        ChannelTimbreStore.pruneUnknown(validIDs: known)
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

    // 回收站：删曲只移入 directory/trash/（时间戳前缀防重名），
    // 可在设置「文件与存储」恢复或清空，与安卓同规则。
    // 收藏/最近/断点/每轨音色保留，恢复时随路径迁移。
    private var trashDirectory: URL {
        let dir = directory.appendingPathComponent(
            "trash", isDirectory: true)
        try? FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func trashOriginalName(_ trashed: URL) -> String {
        trashed.lastPathComponent.replacingOccurrences(
            of: "^\\d+_", with: "", options: .regularExpression)
    }

    func trashTitle(_ trashed: URL) -> String {
        (trashOriginalName(trashed) as NSString)
            .deletingPathExtension
    }

    func trashFiles() -> [URL] {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: trashDirectory,
            includingPropertiesForKeys: [.contentModificationDateKey]))
            ?? []
        return files
            .filter { ["mid", "midi"].contains(
                $0.pathExtension.lowercased()) }
            .sorted {
                let a = (try? $0.resourceValues(
                    forKeys: [.contentModificationDateKey])
                    .contentModificationDate) ?? .distantPast
                let b = (try? $1.resourceValues(
                    forKeys: [.contentModificationDateKey])
                    .contentModificationDate) ?? .distantPast
                return a > b
            }
    }

    func delete(song: Song) {
        let stamp = Int(Date().timeIntervalSince1970 * 1000)
        var dest = trashDirectory.appendingPathComponent(
            "\(stamp)_\(song.url.lastPathComponent)")
        var counter = 2
        while FileManager.default.fileExists(atPath: dest.path) {
            let base = dest.deletingPathExtension().lastPathComponent
            dest = trashDirectory.appendingPathComponent(
                "\(base) \(counter).\(dest.pathExtension)")
            counter += 1
        }
        // 移入失败宁可留在曲库，也不直接删文件
        do {
            try FileManager.default.moveItem(at: song.url, to: dest)
        } catch {
            do {
                try FileManager.default.copyItem(at: song.url, to: dest)
                try FileManager.default.removeItem(at: song.url)
            } catch {
                try? FileManager.default.removeItem(at: dest)
                return
            }
        }
        songCache.removeValue(forKey: song.url.path)
        reload()
    }

    /// 从回收站恢复一首（同名自动加序号并迁移记忆/每轨音色）。
    @discardableResult
    func restoreTrash(_ trashed: URL) -> Bool {
        guard FileManager.default.fileExists(atPath: trashed.path)
        else { return false }
        let original = trashOriginalName(trashed)
        var dest = directory.appendingPathComponent(original)
        var counter = 2
        while FileManager.default.fileExists(atPath: dest.path) {
            let base = (original as NSString).deletingPathExtension
            let ext = (original as NSString).pathExtension
            dest = directory.appendingPathComponent(
                "\(base) \(counter).\(ext.isEmpty ? "mid" : ext)")
            counter += 1
        }
        do {
            try FileManager.default.moveItem(at: trashed, to: dest)
        } catch {
            do {
                try FileManager.default.copyItem(at: trashed, to: dest)
                try FileManager.default.removeItem(at: trashed)
            } catch {
                return false
            }
        }
        let originalPath = directory
            .appendingPathComponent(original).path
        if dest.path != originalPath {
            PlaybackMemory.shared.migrate(
                from: originalPath, to: dest.path)
            ChannelTimbreStore.migrate(
                from: originalPath, to: dest.path)
        }
        reload()
        return true
    }

    /// 清空回收站（真删文件），返回删除个数。
    @discardableResult
    func emptyTrash() -> Int {
        var removed = 0
        for file in trashFiles() {
            if (try? FileManager.default.removeItem(at: file)) != nil {
                removed += 1
            }
        }
        if removed > 0 { reload() }
        return removed
    }

    /// 重命名曲目文件（26.3.7 文件管理）：清洗非法字符、
    /// 同名自动加序号、收藏/最近/断点记忆迁移到新 id。
    /// 失败返回 nil 不动原文件。
    @discardableResult
    func rename(song: Song, newTitle: String) -> Song? {
        let cleaned = newTitle
            .components(separatedBy: CharacterSet(
                charactersIn: "/\\:*?\"<>|"))
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
        guard !cleaned.isEmpty, cleaned != song.title else {
            return song
        }
        let ext = song.url.pathExtension.isEmpty
            ? "mid" : song.url.pathExtension
        var dest = directory.appendingPathComponent(
            "\(cleaned).\(ext)")
        var counter = 2
        while FileManager.default.fileExists(atPath: dest.path) {
            dest = directory.appendingPathComponent(
                "\(cleaned) \(counter).\(ext)")
            counter += 1
        }
        do {
            try FileManager.default.moveItem(at: song.url, to: dest)
        } catch {
            return nil
        }
        PlaybackMemory.shared.migrate(from: song.id, to: dest.path)
        ChannelTimbreStore.migrate(from: song.id, to: dest.path)
        songCache.removeValue(forKey: song.url.path)
        reload()
        return songs.first { $0.id == dest.path }
    }

    private static func contentHash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - 音色库（sf2）

/// 按需下载库的下载状态（SoundFontStore.downloadStates 按库 id 存）。
struct SoundFontDownloadState: Equatable {
    /// 0...1，校验阶段为 1。
    var progress: Double = 0
    var isDownloading = false
    /// 失败文案（行内展示，不弹全局 Alert 打断操作）。
    var errorMessage: String?
}

struct SoundFontItem: Identifiable, Hashable {
    let id: String
    let name: String
    /// 文件地址：已导入库 / 已下载库为应用区文件；随包库与
    /// 未下载库为 nil（随包靠 bundleResource 解析，未下载无文件）。
    let url: URL?
    let sizeText: String
    /// 随包库在 App 包内的文件名（如 "TimGM6mb.sf2"）；
    /// 按需下载库与已导入库为 nil。
    let bundleResource: String?
    /// 按需下载库的下载地址；随包 / 已导入库为 nil。
    let downloadURL: URL?
    /// 按需下载库的预期 SHA-256（小写十六进制）。
    let sha256: String?
    /// 按需下载库的预期字节数（进度分母 + 完整性核验）。
    let expectedBytes: Int64?
    /// 三套目录库（随包 TimGM6mb + 按需下载 GeneralUser GS /
    /// FluidR3 Mono）：不可按自定义库删除，下载库只能删下载文件。
    /// 不再只靠 bundleResource 判断（下载库 bundleResource 为 nil）。
    var isBuiltin: Bool { bundleResource != nil || downloadURL != nil }
    var isDownloadable: Bool { downloadURL != nil }
    /// reload 构造目录库时已按预期大小核验过文件，这里只看 url；
    /// 文件被外部删掉时 url(for:) 仍会复核存在性并返回 nil。
    var isDownloaded: Bool { isDownloadable && url != nil }
    /// 去掉「（内置）/（下载）」后缀的短名（预设胶囊 / 音轨标签用）。
    var shortName: String {
        if name.hasSuffix("（内置）") || name.hasSuffix("（下载）") {
            return String(name.dropLast(4))
        }
        return name
    }
}

@MainActor
final class SoundFontStore: ObservableObject {
    @Published private(set) var items: [SoundFontItem] = []
    @Published private(set) var selectedID: String {
        didSet { UserDefaults.standard.set(selectedID, forKey: "selectedSoundFont") }
    }
    @Published var errorMessage: String?
    /// 按需下载状态：id -> 进度 / 下载中 / 失败文案。
    @Published private(set) var downloadStates: [String: SoundFontDownloadState] = [:]
    /// 下载校验通过并落盘后回调（App 层接 PlayerEngine 重建：
    /// 全局选中库 / 每轨指定引用到该库时自动生效）。
    var onDownloadFinished: ((String) -> Void)?

    static let builtinID = "builtin-generaluser-gs"
    static let fluidID = "builtin-fluidr3mono"
    static let timGMID = "builtin-timgm6mb"
    /// 默认 / 回退库：唯一随包库，开箱可用。
    static let fallbackID = timGMID

    // 按需下载源（写死：GitHub Release soundfonts-v1，哈希写死校验）
    private static let generalUserDownloadURL = URL(string:
        "https://github.com/kotiyaNH/mc-music-workshop/releases/download/soundfonts-v1/GeneralUser-GS.sf2")!
    private static let generalUserSHA256 =
        "9575028c7a1f589f5770fccc8cff2734566af40cd26ed836944e9a5152688cfe"
    private static let generalUserBytes: Int64 = 32_319_396
    private static let fluidDownloadURL = URL(string:
        "https://github.com/kotiyaNH/mc-music-workshop/releases/download/soundfonts-v1/FluidR3Mono_GM.sf2")!
    private static let fluidSHA256 =
        "0fc912917105c6ade23a33688e7025e64bea0b3303083c181672a1f7ece2fddb"
    private static let fluidBytes: Int64 = 79_518_842

    /// 三套目录库（顺序即预设胶囊顺序）。每次访问按下载目录
    /// 现状重构：GU/Fluid 已下载才带 url，未下载 url 为 nil；
    /// TimGM6mb 随包。接线未就绪时 PlayerEngine 也靠它兜底解析。
    static var builtinItems: [SoundFontItem] {
        func downloadable(id: String, name: String, downloadURL: URL,
                          sha256: String, bytes: Int64) -> SoundFontItem {
            let dest = downloadedDirectory
                .appendingPathComponent(downloadURL.lastPathComponent)
            let size = (try? dest.resourceValues(forKeys: [.fileSizeKey])
                .fileSize).map(Int64.init)
            // 大小对不上视为没下完/损坏：不给 url，重新下载覆盖
            let ready = size == bytes
            return SoundFontItem(
                id: id, name: name, url: ready ? dest : nil,
                sizeText: ByteCountFormatter.string(
                    fromByteCount: bytes, countStyle: .file),
                bundleResource: nil, downloadURL: downloadURL,
                sha256: sha256, expectedBytes: bytes)
        }
        return [
            downloadable(id: builtinID, name: "GeneralUser GS（下载）",
                         downloadURL: generalUserDownloadURL,
                         sha256: generalUserSHA256, bytes: generalUserBytes),
            downloadable(id: fluidID, name: "FluidR3 Mono（下载）",
                         downloadURL: fluidDownloadURL,
                         sha256: fluidSHA256, bytes: fluidBytes),
            SoundFontItem(id: timGMID, name: "TimGM6mb（内置）",
                          url: nil, sizeText: "随包附带",
                          bundleResource: "TimGM6mb.sf2",
                          downloadURL: nil, sha256: nil, expectedBytes: nil),
        ]
    }

    /// 自定义导入库目录（reload 只扫这里）。
    private var directory: URL {
        let docs = FileManager.default.urls(
            for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent("SoundFonts", isDirectory: true)
        try? FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// 按需下载库目录：与自定义目录独立，reload 不扫它，
    /// 下载库不会被重复列成自定义库；resume/staging 隐藏文件也放这。
    private static var downloadedDirectory: URL {
        let docs = FileManager.default.urls(
            for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent(
            "SoundFontsDownloaded", isDirectory: true)
        try? FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: true)
        return dir
    }

    // 下载管理内部状态
    private var downloadTasks: [String: URLSessionDownloadTask] = [:]
    private var progressObservations: [String: [NSKeyValueObservation]] = [:]
    private var resumeDataByID: [String: Data] = [:]
    /// 代次：取消/删除/重试后旧任务完成回调一律作废，
    /// 防已删下载被迟到的完成回调复活。
    private var downloadGenerations: [String: Int] = [:]
    private let downloadSession: URLSession = {
        let config = URLSessionConfiguration.default
        config.waitsForConnectivity = false // 断网立即失败走续传文案
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 6 * 60 * 60
        return URLSession(configuration: config)
    }()

    // 导入待确认：importFile 先选中导入库，调用方随即走
    // applyGlobalTimbre 校验（上限/可加载/重建）；校验失败时
    // rollbackImportedSelection 恢复导入前选中，不误选。
    private var lastImportedID: String?
    private var selectionBeforeImportID: String?

    init() {
        selectedID = UserDefaults.standard.string(forKey: "selectedSoundFont")
            ?? Self.fallbackID
        reload()
        if !items.contains(where: { $0.id == selectedID }) {
            selectedID = Self.fallbackID
        }
        // 保存的全局库是未下载的 GU/Fluid 时保留选中（用户偏好），
        // 播放侧 PlayerEngine.globalTimbreID 回退 TimGM6mb，
        // 下载完成后自动生效，不崩也不误播缺失文件。
    }

    var selected: SoundFontItem {
        items.first { $0.id == selectedID }
            ?? items.first { $0.id == Self.fallbackID }
            ?? items[0]
    }

    var builtinLibraryItems: [SoundFontItem] { items.filter(\.isBuiltin) }
    var importedItems: [SoundFontItem] { items.filter { !$0.isBuiltin } }

    func item(forID id: String) -> SoundFontItem? {
        items.first { $0.id == id }
    }

    /// 该库是按需下载库且还没下载（选用/指定时应先触发下载）。
    func needsDownload(id: String) -> Bool {
        guard let item = item(forID: id) else { return false }
        return item.isDownloadable && !item.isDownloaded
    }

    /// 按库 id 解析文件地址：随包库在 App 包内，已下载/已导入
    /// 库在应用区；未下载库返回 nil。
    func url(forID id: String) -> URL? {
        guard let item = item(forID: id) else { return nil }
        return url(for: item)
    }

    func url(for item: SoundFontItem) -> URL? {
        if item.isDownloadable {
            guard item.isDownloaded, let url = item.url,
                  FileManager.default.fileExists(atPath: url.path)
            else { return nil }
            return url
        }
        if let url = item.url {
            return FileManager.default.fileExists(atPath: url.path)
                ? url : nil
        }
        guard let resource = item.bundleResource else { return nil }
        let name = (resource as NSString).deletingPathExtension
        let ext = (resource as NSString).pathExtension
        return Bundle.main.url(forResource: name, withExtension: ext)
    }

    /// 当前全局选中库的文件地址（未下载时为 nil，播放回退 TimGM）。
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
                bundleResource: nil, downloadURL: nil,
                sha256: nil, expectedBytes: nil))
        }
        items = result
        // 已下载库的残留失败/暂停状态清掉（行内以已下载为准）
        for item in result where item.isDownloaded {
            if downloadStates[item.id]?.isDownloading != true {
                downloadStates.removeValue(forKey: item.id)
            }
        }
    }

    func select(_ item: SoundFontItem) {
        selectedID = item.id
    }

    // MARK: - 按需下载

    private func stagingURL(for id: String) -> URL {
        Self.downloadedDirectory
            .appendingPathComponent(".staging-\(id).sf2")
    }

    private func resumeDataURL(for id: String) -> URL {
        Self.downloadedDirectory
            .appendingPathComponent(".resume-\(id).data")
    }

    private func storedResumeData(for id: String) -> Data? {
        if let data = resumeDataByID[id] { return data }
        // 落盘的 resumeData 跨重启续传；失效时完成回调会清掉重下
        return try? Data(contentsOf: resumeDataURL(for: id))
    }

    private func saveResumeData(_ data: Data?, for id: String) {
        if let data {
            resumeDataByID[id] = data
            try? data.write(to: resumeDataURL(for: id), options: .atomic)
        } else {
            resumeDataByID.removeValue(forKey: id)
            try? FileManager.default.removeItem(at: resumeDataURL(for: id))
        }
    }

    /// 下载按需库：防重复点；有 resumeData 时断点续传；
    /// 完成后 SHA-256 校验，通过才移动到正式位置并刷新列表。
    func download(_ item: SoundFontItem) {
        download(item, allowResumeRetry: true)
    }

    private func download(_ item: SoundFontItem, allowResumeRetry: Bool) {
        guard item.isDownloadable, let downloadURL = item.downloadURL
        else { return }
        if item.isDownloaded { reload(); return }
        // 防重复下载：任务在跑或状态为下载中直接忽略
        guard downloadTasks[item.id] == nil,
              downloadStates[item.id]?.isDownloading != true else { return }
        let generation = (downloadGenerations[item.id] ?? 0) + 1
        downloadGenerations[item.id] = generation
        let previousProgress = downloadStates[item.id]?.progress ?? 0
        downloadStates[item.id] = SoundFontDownloadState(
            progress: previousProgress, isDownloading: true,
            errorMessage: nil)
        let resumeData = storedResumeData(for: item.id)
        let staging = stagingURL(for: item.id)
        let completion: @Sendable (URL?, URLResponse?, Error?) -> Void = {
            [weak self] location, response, error in
            // 临时文件在完成回调返回后即被系统删除：
            // 先同步搬到 staging，再回主线程处理校验/状态。
            var stagedURL: URL?
            var moveError: Error?
            let httpStatus = (response as? HTTPURLResponse)?.statusCode
            if error == nil, let location,
               httpStatus.map({ (200..<300).contains($0) }) ?? true {
                do {
                    try? FileManager.default.removeItem(at: staging)
                    try FileManager.default.moveItem(at: location, to: staging)
                    stagedURL = staging
                } catch {
                    moveError = error
                }
            }
            guard let self else { return }
            Task { @MainActor in
                self.handleDownloadCompletion(
                    item: item, generation: generation,
                    stagedURL: stagedURL, httpStatus: httpStatus,
                    error: error, moveError: moveError,
                    usedResumeData: resumeData != nil,
                    allowResumeRetry: allowResumeRetry)
            }
        }
        let task: URLSessionDownloadTask
        if let resumeData {
            task = downloadSession.downloadTask(
                withResumeData: resumeData, completionHandler: completion)
        } else {
            var request = URLRequest(url: downloadURL)
            request.cachePolicy = .reloadIgnoringLocalCacheData
            task = downloadSession.downloadTask(
                with: request, completionHandler: completion)
        }
        downloadTasks[item.id] = task
        // 进度：以预期字节数为分母（续传时 completed 含已下部分）
        let expected = item.expectedBytes ?? 0
        // fractionCompleted 与 completedUnitCount 双观察：
        // 续传/未知总长时任一变化都能刷新进度
        let observeProgress: (Progress) -> Void = {
            [weak self] progress in
            let fraction: Double
            if expected > 0, progress.completedUnitCount > 0 {
                fraction = max(progress.fractionCompleted,
                               Double(progress.completedUnitCount)
                                   / Double(expected))
            } else {
                fraction = progress.fractionCompleted
            }
            guard let self else { return }
            Task { @MainActor in
                self.updateDownloadProgress(
                    id: item.id, generation: generation, fraction: fraction)
            }
        }
        progressObservations[item.id] = [
            task.progress.observe(\.fractionCompleted,
                                  options: [.new]) { progress, _ in
                observeProgress(progress)
            },
            task.progress.observe(\.completedUnitCount,
                                  options: [.new]) { progress, _ in
                observeProgress(progress)
            },
        ]
        task.resume()
    }

    private func updateDownloadProgress(id: String, generation: Int,
                                        fraction: Double) {
        guard downloadGenerations[id] == generation,
              var state = downloadStates[id], state.isDownloading
        else { return }
        let clamped = min(1, max(0, fraction))
        // 节流：变化太小不刷 UI（ProgressView 不需要每帧更新）
        guard clamped >= 1 || abs(clamped - state.progress) >= 0.002
        else { return }
        state.progress = clamped
        downloadStates[id] = state
    }

    private func handleDownloadCompletion(
        item: SoundFontItem, generation: Int, stagedURL: URL?,
        httpStatus: Int?, error: Error?, moveError: Error?,
        usedResumeData: Bool, allowResumeRetry: Bool
    ) {
        // 已取消/删除/被新一轮取代：迟到回调不复活状态与文件
        guard downloadGenerations[item.id] == generation else {
            if let stagedURL {
                try? FileManager.default.removeItem(at: stagedURL)
            }
            return
        }
        downloadTasks.removeValue(forKey: item.id)
        progressObservations.removeValue(forKey: item.id)
        let progress = downloadStates[item.id]?.progress ?? 0

        if let error {
            let urlError = error as? URLError
            if urlError?.code == .cancelled {
                downloadStates[item.id] = SoundFontDownloadState(
                    progress: progress, isDownloading: false,
                    errorMessage: nil)
                return
            }
            let newResumeData = (error as NSError).userInfo[
                NSURLSessionDownloadTaskResumeData] as? Data
            if let newResumeData {
                saveResumeData(newResumeData, for: item.id)
            } else if usedResumeData && allowResumeRetry {
                // resumeData 已失效（临时文件被系统清理等）：
                // 清掉后自动从头重试一次，不让用户卡在续传失败
                saveResumeData(nil, for: item.id)
                downloadStates[item.id] = SoundFontDownloadState(
                    progress: 0, isDownloading: false, errorMessage: nil)
                download(item, allowResumeRetry: false)
                return
            }
            let hasResume = storedResumeData(for: item.id) != nil
            downloadStates[item.id] = SoundFontDownloadState(
                progress: progress, isDownloading: false,
                errorMessage: Self.downloadFailureMessage(
                    for: urlError, hasResume: hasResume))
            return
        }
        if let httpStatus, !(200..<300).contains(httpStatus) {
            downloadStates[item.id] = SoundFontDownloadState(
                progress: progress, isDownloading: false,
                errorMessage: "下载失败（服务器返回 HTTP \(httpStatus)），"
                    + "请稍后点「重试」。")
            return
        }
        guard let stagedURL else {
            downloadStates[item.id] = SoundFontDownloadState(
                progress: progress, isDownloading: false,
                errorMessage: "下载失败："
                    + (moveError?.localizedDescription ?? "文件保存失败")
                    + "，请点「重试」。")
            return
        }
        // 校验阶段：进度满格、仍算下载中（防重复点/删除竞态靠代次）
        downloadStates[item.id] = SoundFontDownloadState(
            progress: 1, isDownloading: true, errorMessage: nil)
        let expectedBytes = item.expectedBytes
        let expectedSHA = item.sha256?.lowercased()
        Task { [weak self] in
            // 分块算哈希放后台，不整份读入内存、不卡主线程
            let result: Result<String, Error> = await Task.detached(
                priority: .utility) {
                do {
                    return .success(try Self.sha256Hex(ofFileAt: stagedURL))
                } catch {
                    return .failure(error)
                }
            }.value
            guard let self,
                  self.downloadGenerations[item.id] == generation else {
                try? FileManager.default.removeItem(at: stagedURL)
                return
            }
            let size = (try? stagedURL.resourceValues(
                forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
            let hashOK: Bool
            switch result {
            case .success(let hex):
                hashOK = expectedSHA == nil || hex == expectedSHA
            case .failure:
                hashOK = false
            }
            guard size == expectedBytes || expectedBytes == nil, hashOK
            else {
                // 校验失败：丢弃损坏文件并清 resume（续传只会
                // 续出同样的坏文件），提示重新下载
                try? FileManager.default.removeItem(at: stagedURL)
                self.saveResumeData(nil, for: item.id)
                self.downloadStates[item.id] = SoundFontDownloadState(
                    progress: 0, isDownloading: false,
                    errorMessage: "文件校验失败（大小或 SHA-256 不一致），"
                        + "已丢弃损坏文件，请重新下载。")
                return
            }
            guard let downloadURL = item.downloadURL else { return }
            let dest = Self.downloadedDirectory
                .appendingPathComponent(downloadURL.lastPathComponent)
            do {
                try? FileManager.default.removeItem(at: dest)
                try FileManager.default.moveItem(at: stagedURL, to: dest)
            } catch {
                self.downloadStates[item.id] = SoundFontDownloadState(
                    progress: 1, isDownloading: false,
                    errorMessage: "下载完成但保存失败："
                        + error.localizedDescription + "，请点「重试」。")
                return
            }
            self.saveResumeData(nil, for: item.id)
            self.downloadStates.removeValue(forKey: item.id)
            self.reload()
            self.onDownloadFinished?(item.id)
        }
    }

    private static func downloadFailureMessage(for error: URLError?,
                                               hasResume: Bool) -> String {
        let resumeNote = hasResume
            ? "已保留下载进度，联网后点「重试」可续传。"
            : "请检查网络后点「重试」。"
        switch error?.code {
        case .notConnectedToInternet, .networkConnectionLost,
             .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed,
             .internationalRoamingOff, .callIsActive:
            return "网络连接失败。" + resumeNote
        case .timedOut:
            return "下载超时。" + resumeNote
        case .dataNotAllowed:
            return "蜂窝数据不可用（系统设置限制）。" + resumeNote
        default:
            let detail = error?.localizedDescription ?? "未知错误"
            return "下载失败：\(detail)。" + resumeNote
        }
    }

    /// 分块读文件算 SHA-256（1 MB 一块，大库不占内存）。
    private nonisolated static func sha256Hex(ofFileAt url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = handle.readData(ofLength: 1024 * 1024)
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// 是否有可续传数据（含跨重启落盘的 resumeData）。
    func hasResumeData(for item: SoundFontItem) -> Bool {
        resumeDataByID[item.id] != nil
            || FileManager.default.fileExists(
                atPath: resumeDataURL(for: item.id).path)
    }

    /// 取消下载：保留 resumeData 与进度，之后可继续下载。
    func cancelDownload(_ item: SoundFontItem) {
        guard downloadTasks[item.id] != nil
                || downloadStates[item.id]?.isDownloading == true
        else { return }
        downloadGenerations[item.id] =
            (downloadGenerations[item.id] ?? 0) + 1
        downloadTasks[item.id]?.cancel(byProducingResumeData: {
            [weak self] data in
            guard let self, let data else { return }
            Task { @MainActor in self.saveResumeData(data, for: item.id) }
        })
        downloadTasks.removeValue(forKey: item.id)
        progressObservations.removeValue(forKey: item.id)
        let progress = downloadStates[item.id]?.progress ?? 0
        downloadStates[item.id] = SoundFontDownloadState(
            progress: progress, isDownloading: false, errorMessage: nil)
    }

    /// 删除已下载文件释放空间（下载中调用则先取消并清续传数据）。
    /// 全局选中该库时回退 TimGM6mb；每轨引用回退由调用方接
    /// PlayerEngine.handleSoundFontDeleted。
    func deleteDownloaded(_ item: SoundFontItem) {
        guard item.isDownloadable else { return }
        downloadGenerations[item.id] =
            (downloadGenerations[item.id] ?? 0) + 1
        downloadTasks[item.id]?.cancel()
        downloadTasks.removeValue(forKey: item.id)
        progressObservations.removeValue(forKey: item.id)
        downloadStates.removeValue(forKey: item.id)
        saveResumeData(nil, for: item.id)
        try? FileManager.default.removeItem(at: stagingURL(for: item.id))
        if let downloadURL = item.downloadURL {
            let dest = Self.downloadedDirectory
                .appendingPathComponent(downloadURL.lastPathComponent)
            try? FileManager.default.removeItem(at: dest)
        }
        if selectedID == item.id { selectedID = Self.fallbackID }
        reload()
    }

    // MARK: - 导入 / 删除自定义库

    /// 导入自定义 sf2：复制进应用区并选中（待 applyGlobalTimbre
    /// 校验确认，失败 rollbackImportedSelection 恢复原选中）。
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
            selectionBeforeImportID = selectedID
            reload()
            lastImportedID = dest.path
            selectedID = dest.path
            return true
        } catch {
            errorMessage = "音色库导入失败：\(error.localizedDescription)"
            return false
        }
    }

    /// 导入待确认库在导入前的选中 id（重建失败回滚用）。
    func selectionBeforeImport(for id: String) -> String? {
        lastImportedID == id ? selectionBeforeImportID : nil
    }

    /// 导入库经 applyGlobalTimbre 校验失败：恢复导入前选中，
    /// 导入的库保留在列表里但不误选。非导入待确认库则无操作。
    func rollbackImportedSelection(id: String) {
        guard lastImportedID == id else { return }
        if let previous = selectionBeforeImportID,
           items.contains(where: { $0.id == previous }) {
            selectedID = previous
        } else {
            selectedID = Self.fallbackID
        }
        lastImportedID = nil
        selectionBeforeImportID = nil
    }

    /// 导入库校验通过并已生效：清待确认标记。
    func confirmImportedSelection(id: String) {
        guard lastImportedID == id else { return }
        lastImportedID = nil
        selectionBeforeImportID = nil
    }

    func delete(_ item: SoundFontItem) {
        // 目录库不可按自定义库删（下载库走 deleteDownloaded，
        // 随包库不可删；UI 也不给对应按钮，这里再兜底）
        guard !item.isBuiltin, let url = item.url else { return }
        try? FileManager.default.removeItem(at: url)
        if selectedID == item.id { selectedID = Self.fallbackID }
        reload()
    }
}


// MARK: - 数据层单一数据源（损坏备份 / 每轨音色 / 导出记录）

/// 损坏 JSON 备份：解析失败先备份到 `<key>.bak` 再写默认；
/// 已有 .bak 永不覆盖，不同原文另存带时间戳的备份键。
enum CorruptDataBackup {
    static func backup(key: String, data: Data) {
        guard !data.isEmpty else { return }
        let defaults = UserDefaults.standard
        let first = "\(key).bak"
        if let existing = defaults.data(forKey: first) {
            if existing == data { return }
            var candidate = "\(key).bak.\(Int(Date().timeIntervalSince1970 * 1000))"
            var counter = 2
            while let other = defaults.data(forKey: candidate),
                  other != data {
                candidate = "\(key).bak.\(Int(Date().timeIntervalSince1970 * 1000))-\(counter)"
                counter += 1
            }
            if defaults.data(forKey: candidate) == data { return }
            defaults.set(data, forKey: candidate)
        } else {
            defaults.set(data, forKey: first)
        }
    }
}

/// 每轨音色落盘：songID -> {通道: 音色 id}，一首一份。
/// 切歌恢复（引擎校验后生效）；删库全曲剥除；重命名/恢复
/// 改名随曲迁移；真删后 prune。损坏备份 .bak 后写空对象。
enum ChannelTimbreStore {
    private static let key = "channelTimbresV1"

    private static func loadRoot() -> [String: [String: String]] {
        guard let data = UserDefaults.standard.data(forKey: key)
        else { return [:] }
        if let decoded = try? JSONDecoder().decode(
            [String: [String: String]].self, from: data) {
            return decoded
        }
        CorruptDataBackup.backup(key: key, data: data)
        UserDefaults.standard.set(Data("{}".utf8), forKey: key)
        return [:]
    }

    private static func saveRoot(_ root: [String: [String: String]]) {
        if let data = try? JSONEncoder().encode(root) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    static func load(songID: String) -> [Int: String] {
        guard let perSong = loadRoot()[songID] else { return [:] }
        var result: [Int: String] = [:]
        for (channelKey, timbre) in perSong {
            if let channel = Int(channelKey),
               (0...15).contains(channel), !timbre.isEmpty {
                result[channel] = timbre
            }
        }
        return result
    }

    static func save(songID: String, timbres: [Int: String]) {
        var root = loadRoot()
        if timbres.isEmpty {
            root.removeValue(forKey: songID)
        } else {
            root[songID] = Dictionary(uniqueKeysWithValues:
                timbres.filter { (0...15).contains($0.key)
                    && !$0.value.isEmpty }
                    .map { (String($0.key), $0.value) })
            if root[songID]?.isEmpty == true {
                root.removeValue(forKey: songID)
            }
        }
        saveRoot(root)
    }

    static func migrate(from oldID: String, to newID: String) {
        guard oldID != newID else { return }
        var root = loadRoot()
        guard let from = root.removeValue(forKey: oldID) else { return }
        var to = root[newID] ?? [:]
        for (channel, timbre) in from where to[channel] == nil {
            to[channel] = timbre
        }
        root[newID] = to
        saveRoot(root)
    }

    static func removeFont(_ fontID: String) {
        var root = loadRoot()
        var changed = false
        for songID in Array(root.keys) {
            let before = root[songID] ?? [:]
            let after = before.filter { $0.value != fontID }
            if after.count != before.count {
                changed = true
                if after.isEmpty {
                    root.removeValue(forKey: songID)
                } else {
                    root[songID] = after
                }
            }
        }
        if changed { saveRoot(root) }
    }

    static func pruneUnknown(validIDs: Set<String>) {
        var root = loadRoot()
        let before = root.count
        root = root.filter { validIDs.contains($0.key) }
        if root.count != before { saveRoot(root) }
    }
}

/// 导出记录（开始菜单/设置/工坊共用同一份，最近 20 条）。
struct WorkshopExportRecord: Codable, Identifiable {
    var id = UUID()
    let fileName: String
    let kindLabel: String
    let date: Date
}

/// 导出记录唯一写入方：工坊追加、设置/工坊清空都经这里；
/// 损坏时备份 .bak 后写回空数组。
@MainActor
enum ExportRecordStore {
    private static let key = "workshopExportRecords"
    private static let maxRecords = 20

    static func load() -> [WorkshopExportRecord] {
        guard let data = UserDefaults.standard.data(forKey: key)
        else { return [] }
        if let decoded = try? JSONDecoder().decode(
            [WorkshopExportRecord].self, from: data) {
            return decoded
        }
        CorruptDataBackup.backup(key: key, data: data)
        UserDefaults.standard.set(Data("[]".utf8), forKey: key)
        return []
    }

    @discardableResult
    static func record(fileName: String,
                       kindLabel: String) -> [WorkshopExportRecord] {
        var records = load()
        records.insert(WorkshopExportRecord(
            fileName: fileName, kindLabel: kindLabel, date: Date()),
            at: 0)
        records = Array(records.prefix(maxRecords))
        if let data = try? JSONEncoder().encode(records) {
            UserDefaults.standard.set(data, forKey: key)
        }
        return records
    }

    static func clear() {
        if let data = UserDefaults.standard.data(forKey: key),
           (try? JSONDecoder().decode(
               [WorkshopExportRecord].self, from: data)) == nil {
            CorruptDataBackup.backup(key: key, data: data)
        }
        UserDefaults.standard.removeObject(forKey: key)
    }
}
