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
    // 畸形 MIDI 时长可达天文数字，Int() 直接 trap 崩溃；钳上限
    let total = Int(min(seconds, 359_999_999).rounded())
    return String(format: "%d:%02d", total / 60, total % 60)
}

func formatTimeTenths(_ seconds: Double) -> String {
    guard seconds.isFinite, seconds >= 0 else { return "0:00.0" }
    let tenths = Int((min(seconds, 359_999_999) * 10).rounded())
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
        // NaN/Inf/负值不入内存（同安卓）：污染同步导出与落盘
        // 上限防 Int64(秒*1000) 等换算 trap（2100 年 / 30 天）
        lastPlayed = (defaults.dictionary(forKey: "lastPlayedSongs")
            as? [String: Double] ?? [:])
            .filter { $0.value.isFinite && $0.value >= 0
                && $0.value <= 4_102_444_800 }
        resume = (defaults.dictionary(forKey: "resumeSongs")
            as? [String: Double] ?? [:])
            .filter { $0.value.isFinite && $0.value >= 0
                && $0.value <= 30 * 24 * 3600 }
    }

    private var saveWork: DispatchWorkItem?

    /// 落盘防抖：断点每 5 秒保存不再三键全写；收藏/迁移等
    /// 重要变更走 immediate 立即写。
    private func save(immediate: Bool = false) {
        saveWork?.cancel()
        let write = { [weak self] in
            guard let self else { return }
            self.defaults.set(Array(self.favorites), forKey: "favSongs")
            self.defaults.set(self.lastPlayed, forKey: "lastPlayedSongs")
            self.defaults.set(self.resume, forKey: "resumeSongs")
        }
        if immediate {
            write()
        } else {
            let work = DispatchWorkItem(block: write)
            saveWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5,
                                          execute: work)
        }
    }

    func isFavorite(_ id: String) -> Bool { favorites.contains(id) }

    func toggleFavorite(_ id: String) {
        if favorites.contains(id) { favorites.remove(id) }
        else if favorites.count < 1000 { favorites.insert(id) }
        save(immediate: true)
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
        if !position.isFinite || position < 3
            || (duration > 0 && position > duration - 3) {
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
        // 目标已有记忆不覆盖（同安卓/ChannelTimbreStore 合并）
        if let v = lastPlayed.removeValue(forKey: oldID),
           lastPlayed[newID] == nil {
            lastPlayed[newID] = v
        }
        if let v = resume.removeValue(forKey: oldID),
           resume[newID] == nil {
            resume[newID] = v
        }
        save(immediate: true)
    }

    func clear(id: String) {
        favorites.remove(id)
        lastPlayed.removeValue(forKey: id)
        resume.removeValue(forKey: id)
        save()
    }

    /// 旧版 id 为绝对路径：按文件名迁移收藏/最近/断点到新 id，
    /// 容器路径变化（重装恢复/迁移）不再丢记忆。
    func migrateLegacyIDs(validIDs: Set<String>) {
        let legacy = Set(favorites)
            .union(lastPlayed.keys).union(resume.keys)
            .filter { $0.contains("/") }
        for old in legacy {
            let name = (old as NSString).lastPathComponent
            if validIDs.contains(name) {
                migrate(from: old, to: name)
            }
        }
    }

    /// 未知 id 不立即删：首次缺失记时间戳，宽限 7 天后才删，
    /// 删除前整份备份到 playbackMemoryPruneBackup。
    func pruneUnknown(validIDs: Set<String>) {
        migrateLegacyIDs(validIDs: validIDs)
        let graceKey = "playbackMemoryPruneGrace"
        var grace = defaults.dictionary(forKey: graceKey)
            as? [String: Double] ?? [:]
        let now = Date().timeIntervalSince1970
        let unknown = Set(favorites)
            .union(lastPlayed.keys).union(resume.keys)
            .subtracting(validIDs)
        var expired: Set<String> = []
        for id in unknown {
            if let first = grace[id] {
                if now - first > 7 * 24 * 3600 { expired.insert(id) }
            } else {
                grace[id] = now
            }
        }
        grace = grace.filter { unknown.contains($0.key)
            && !expired.contains($0.key) }
        defaults.set(grace, forKey: graceKey)
        guard !expired.isEmpty else { return }
        defaults.set(
            ["favorites": Array(favorites),
             "lastPlayed": lastPlayed, "resume": resume] as [String: Any],
            forKey: "playbackMemoryPruneBackup")
        favorites.subtract(expired)
        for id in expired {
            lastPlayed.removeValue(forKey: id)
            resume.removeValue(forKey: id)
        }
        save(immediate: true)
    }

    func recentIDs(limit: Int = 5) -> [String] {
        lastPlayed.sorted { $0.value > $1.value }
            .prefix(max(0, limit)).map(\.key)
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
    private var reloadGeneration = 0

    private var directory: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent("MIDIPlayer", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    init() { reload() }

    /// 扫描+解析放后台（旧版 @MainActor init 同步全库 parse，
    /// 大曲库启动冻结）；结果回主线程发布，代次防旧扫描覆盖新。
    func reload() {
        reloadGeneration += 1
        let generation = reloadGeneration
        let dir = directory
        let cache = songCache
        Task.detached(priority: .userInitiated) { [weak self] in
            let scanned = Self.scan(directory: dir, cache: cache)
            await MainActor.run {
                guard let self,
                      generation == self.reloadGeneration,
                      let scanned else { return }
                self.applyScan(scanned)
            }
        }
    }

    /// 变更后同步对齐（导入/删除/重命名后调用方依赖 songs 立即更新）。
    private func reloadSync() {
        reloadGeneration += 1
        if let scanned = Self.scan(directory: directory,
                                   cache: songCache) {
            applyScan(scanned)
        }
    }

    private struct ScanResult {
        var songs: [Song]
        var cache: [String: (mtime: Date, size: Int, song: Song)]
        var knownIDs: Set<String>
        var trashScanOK: Bool
    }

    private nonisolated static func scan(
        directory: URL,
        cache: [String: (mtime: Date, size: Int, song: Song)]
    ) -> ScanResult? {
        // 扫描失败绝不清空曲库与收藏/断点/每轨音色
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey,
                                         .fileSizeKey])
        else { return nil }
        // 排序键预计算，比较器内不再同步 IO
        var mtimes: [String: Date] = [:]
        var sizes: [String: Int] = [:]
        let midiFiles = files.filter {
            ["mid", "midi"].contains($0.pathExtension.lowercased())
        }
        for url in midiFiles {
            let values = try? url.resourceValues(
                forKeys: [.contentModificationDateKey, .fileSizeKey])
            mtimes[url.path] = values?.contentModificationDate
                ?? .distantPast
            sizes[url.path] = values?.fileSize ?? -1
        }
        let sorted = midiFiles.sorted {
            (mtimes[$0.path] ?? .distantPast)
                > (mtimes[$1.path] ?? .distantPast)
        }
        var result: [Song] = []
        var newCache: [String: (mtime: Date, size: Int, song: Song)] = [:]
        for url in sorted {
            let mtime = mtimes[url.path] ?? .distantPast
            let size = sizes[url.path] ?? -1
            if let cached = cache[url.lastPathComponent],
               cached.mtime == mtime, cached.size == size {
                result.append(cached.song)
                newCache[url.lastPathComponent] = cached
            } else if let song = makeSong(url: url) {
                newCache[url.lastPathComponent] = (mtime, size, song)
                result.append(song)
            }
        }
        // 回收站按原文件名保留记忆；回收站扫描失败时不 prune
        // （旧版 trashFiles 失败返回空导致误清回收站记忆）
        let trashDir = directory.appendingPathComponent(
            "trash", isDirectory: true)
        var known = Set(result.map(\.id))
        var trashOK = true
        if FileManager.default.fileExists(atPath: trashDir.path) {
            if let trashed = try? FileManager.default
                .contentsOfDirectory(at: trashDir,
                                     includingPropertiesForKeys: nil) {
                for file in trashed
                where ["mid", "midi"].contains(
                    file.pathExtension.lowercased()) {
                    known.insert(file.lastPathComponent
                        .replacingOccurrences(
                            of: "^\\d+_", with: "",
                            options: .regularExpression))
                }
            } else {
                trashOK = false
            }
        }
        return ScanResult(songs: result, cache: newCache,
                          knownIDs: known, trashScanOK: trashOK)
    }

    private func applyScan(_ scanned: ScanResult) {
        songCache = scanned.cache
        songs = scanned.songs
        guard scanned.trashScanOK else { return }
        // 旧绝对路径键先迁移（含封面别名），再宽限 prune
        Self.migrateLegacyAliases(validIDs: scanned.knownIDs)
        PlaybackMemory.shared.pruneUnknown(validIDs: scanned.knownIDs)
        ChannelTimbreStore.pruneUnknown(validIDs: scanned.knownIDs)
    }

    private static func migrateLegacyAliases(validIDs: Set<String>) {
        let key = "librarySongAliases"
        guard var aliases = UserDefaults.standard
            .dictionary(forKey: key) as? [String: String] else { return }
        var changed = false
        for old in Array(aliases.keys) where old.contains("/") {
            let name = (old as NSString).lastPathComponent
            guard validIDs.contains(name),
                  let value = aliases.removeValue(forKey: old)
            else { continue }
            if aliases[name] == nil { aliases[name] = value }
            changed = true
        }
        if changed {
            UserDefaults.standard.set(aliases, forKey: key)
        }
    }

    private nonisolated static func makeSong(url: URL) -> Song? {
        // 先查大小再读入：超限文件不整份读进内存
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))
            .flatMap { $0.fileSize } ?? -1
        guard size >= 0, size <= ParsedMIDI.maxFileBytes,
              let data = try? Data(contentsOf: url),
              let parsed = try? ParsedMIDI.parse(data) else { return nil }
        // id = 文件名（相对键）：容器路径变化不失效收藏/断点/音色
        return Song(id: url.lastPathComponent,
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
                let sourceSize = (try? FileManager.default
                    .attributesOfItem(atPath: source.path))?[.size]
                    as? Int ?? -1
                guard sourceSize >= 0,
                      sourceSize <= ParsedMIDI.maxFileBytes else {
                    failures.append("\(source.lastPathComponent)：文件过大（上限 64MB），未导入")
                    if scoped {
                        source.stopAccessingSecurityScopedResource()
                    }
                    continue
                }
                let data = try Data(contentsOf: source)
                if scoped {
                    source.stopAccessingSecurityScopedResource()
                    scopedStopped = true
                }
                // 哈希只算一次（旧版去重查一次、入库后再算一次，
                // 大文件导入主线程白跑一遍全量哈希）
                let importHash = Self.contentHash(data)
                if let existing = hashToSong[importHash] {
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
                let parsedImport = try ParsedMIDI.parse(data)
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
                try data.write(to: dest, options: .atomic)
                // 复用已解析结果构造 Song，不再写盘后重读重解析
                let song = Song(
                    id: dest.lastPathComponent,
                    title: dest.deletingPathExtension().lastPathComponent,
                    url: dest, duration: parsedImport.duration,
                    channelCount: parsedImport.channels.count,
                    noteCount: parsedImport.notes.count)
                imported.append(song)
                // 同批重复文件也去重
                hashToSong[Self.contentHash(data)] = song
            } catch {
                if scoped && !scopedStopped {
                    source.stopAccessingSecurityScopedResource()
                }
                failures.append("\(source.lastPathComponent)：\(error.localizedDescription)")
            }
        }
        reloadSync()
        // reload 后按文件名 id 回填最新对象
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
        let filtered = files.filter {
            ["mid", "midi"].contains($0.pathExtension.lowercased())
        }
        var mtimes: [String: Date] = [:]
        for url in filtered {
            mtimes[url.path] = (try? url.resourceValues(
                forKeys: [.contentModificationDateKey])
                .contentModificationDate) ?? .distantPast
        }
        return filtered.sorted {
            (mtimes[$0.path] ?? .distantPast)
                > (mtimes[$1.path] ?? .distantPast)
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
        songCache.removeValue(forKey: song.id)
        reloadSync()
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
        if dest.lastPathComponent != original {
            PlaybackMemory.shared.migrate(
                from: original, to: dest.lastPathComponent)
            ChannelTimbreStore.migrate(
                from: original, to: dest.lastPathComponent)
        }
        reloadSync()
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
        if removed > 0 { reloadSync() }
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
        PlaybackMemory.shared.migrate(
            from: song.id, to: dest.lastPathComponent)
        ChannelTimbreStore.migrate(
            from: song.id, to: dest.lastPathComponent)
        songCache.removeValue(forKey: song.id)
        reloadSync()
        return songs.first { $0.id == dest.lastPathComponent }
    }

    private static func contentHash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
