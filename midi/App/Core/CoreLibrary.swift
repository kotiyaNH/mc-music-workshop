import CryptoKit
import Foundation

extension Notification.Name {
    /// 曲目文件重命名成功（userInfo: oldID/newTrack）。
    /// 两处重命名 UI 共用收尾：歌单迁移在 renameFile
    /// 内完成，队列清理由 App 层观察此通知统一处理，
    /// 不再一处迁一处漏（P5）。
    static let coreLibraryTrackRenamed =
        Notification.Name("coreLibraryTrackRenamed")
    /// 曲目移入回收站成功（userInfo: trackID）。
    static let coreLibraryTrackDeleted =
        Notification.Name("coreLibraryTrackDeleted")
}

// MARK: - Core 曲库存储（全重写路1）
// 数据兼容旧版：Documents/MIDIPlayer（trash 子目录）、
// UserDefaults 键 favSongs/lastPlayedSongs/resumeSongs/
// librarySongAliases；曲目 id = 文件名；v2 指纹同步键
// 与安卓逐字一致。

struct CoreTrack: Identifiable, Hashable {
    let id: String          // 文件名（含扩展名）
    let title: String       // 文件名去扩展名（原始名）
    let url: URL
    let duration: Double
    let channelCount: Int
    let noteCount: Int
    /// 文件大小（字节），扫描/导入时填充；0 = 未知，
    /// 未命名小字格式化时回退读文件属性。
    var fileSizeBytes: Int64 = 0
    /// 添加日期（文件创建日，缺失退修改日），
    /// 扫描/导入时填充；nil = 未知，同上回退。
    var addedAt: Date? = nil

    var subtitle: String {
        "\(CoreTimeFormat.string(duration)) · \(channelCount) 通道 · \(noteCount.formatted()) 音符"
    }

    /// 未命名曲目小字：原始文件名 + 大小 + 添加日期，
    /// 如「3d38…c4.mid · 128 KB · 2026-12-23 添加」。
    /// 仅显示名为「未命名曲目（N）」时返回（用户明确要
    /// 看原始文件名，此处是唯一露哈希名的地方）；
    /// 已改名/有原名的曲目返回 nil，走普通 subtitle。
    func unnamedDetailSubtitle(displayTitle: String) -> String? {
        guard displayTitle == "未命名曲目"
            || displayTitle.hasPrefix("未命名曲目 ") else {
            return nil
        }
        var size = fileSizeBytes
        var added = addedAt
        if size <= 0 || added == nil {
            let values = try? url.resourceValues(forKeys: [
                .fileSizeKey, .creationDateKey,
                .contentModificationDateKey])
            if size <= 0, let fileSize = values?.fileSize {
                size = Int64(fileSize)
            }
            if added == nil {
                added = values?.creationDate
                    ?? values?.contentModificationDate
            }
        }
        // 长哈希文件名缩成头…尾，大小与日期不再被
        // 截断挤掉（真机小字只剩半截哈希）。
        var parts = [Self.shortFileName(id)]
        if size > 0 {
            parts.append(Self.fileSizeText(size))
        }
        if let added {
            parts.append("\(Self.addedDateText(added)) 添加")
        }
        return parts.joined(separator: " · ")
    }

    /// 标题下方小字统一口径：未命名显原始文件名+大小+
    /// 添加日期，其余显时长·通道·音符（音符数千分位、
    /// 大小/日期随系统区域；安卓同处仍裸数字，待同步）。
    func subtitle(displayTitle: String) -> String {
        unnamedDetailSubtitle(displayTitle: displayTitle)
            ?? subtitle
    }

    private static func shortFileName(_ name: String) -> String {
        let ext = (name as NSString).pathExtension
        let stem = (name as NSString).deletingPathExtension
        guard stem.count > 16 else { return name }
        let head = stem.prefix(8)
        let tail = stem.suffix(4)
        return ext.isEmpty ? "\(head)…\(tail)"
            : "\(head)…\(tail).\(ext)"
    }

    /// 文件大小与全 App 同一口径（ByteCountFormatter
    /// .file：十进制 KB/MB + 区域小数点）。旧版自算
    /// 1024 进制却标 KB，同一文件在曲库小字与音色页/
    /// 设置页大小对不上。
    private static func fileSizeText(_ bytes: Int64) -> String {
        ByteCountFormatter.string(
            fromByteCount: bytes, countStyle: .file)
    }

    /// 添加日期随系统区域/历法（旧版写死 yyyy-MM-dd，
    /// 非公历区域年份也错）。
    private static func addedDateText(_ date: Date) -> String {
        date.formatted(.dateTime.year().month().day())
    }
}

enum CoreTimeFormat {
    /// 时长唯一口径：<1 小时 m:ss，≥1 小时 h:mm:ss
    /// （旧版 90 分钟显「90:00」，与播放器惯例不符
    /// 且易误读）。非有限/负数钳 0，畸形 MIDI 天文
    /// 时长钳上限防 Int trap。
    static func string(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let total = Int(min(seconds, 359_999_999).rounded())
        return clock(totalSeconds: total)
    }

    static func tenths(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00.0" }
        let value = Int((min(seconds, 359_999_999) * 10).rounded())
        return clock(totalSeconds: value / 10)
            + ".\(value % 10)"
    }

    private static func clock(totalSeconds total: Int) -> String {
        let hours = total / 3600
        let minutes = (total / 60) % 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d",
                          hours, minutes, secs)
        }
        return String(format: "%d:%02d", minutes, secs)
    }
}

// MARK: 统一显示名（消哈希）

enum CoreTitleFormatter {
    /// 哈希名判定（与安卓 isHashLikeTitle 同口径）。
    static func isHashName(_ title: String) -> Bool {
        let text = title.trimmingCharacters(in: .whitespaces)
        if text.isEmpty { return true }
        if text.contains(where: { !$0.isASCII }) { return false }
        if text.contains(" ") { return false }
        let parts = text.split(separator: "-",
                               omittingEmptySubsequences: false)
        if parts.count == 5,
           zip(parts, [8, 4, 4, 4, 12]).allSatisfy({
               $0.count == $1 && $0.allSatisfy(\.isHexDigit)
           }) {
            return true
        }
        if text.allSatisfy(\.isHexDigit), text.count >= 16,
           text.contains(where: \.isNumber),
           text.contains(where: \.isLetter) {
            return true
        }
        if text.allSatisfy(\.isNumber), text.count >= 10 { return true }
        return text.count >= 24
            && text.allSatisfy {
                $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_"
            }
            && text.contains(where: \.isNumber)
            && text.contains(where: \.isUppercase)
            && text.contains(where: \.isLowercase)
    }

    /// 剥「哈希前缀+分隔符」：<64位哈希>_夜曲 -> 夜曲。
    static func strippingHashPrefix(_ raw: String) -> String? {
        if raw.count > 37 {
            let head = String(raw.prefix(36))
            let parts = head.split(separator: "-",
                                   omittingEmptySubsequences: false)
            let sep = raw[raw.index(raw.startIndex, offsetBy: 36)]
            if parts.count == 5,
               zip(parts, [8, 4, 4, 4, 12]).allSatisfy({
                   $0.count == $1 && $0.allSatisfy(\.isHexDigit)
               }),
               ["-", "_", " ", "·", "."].contains(sep) {
                let rest = String(raw.dropFirst(37))
                    .trimmingCharacters(
                        in: CharacterSet(charactersIn: "-_ ·."))
                if !rest.isEmpty, !isHashName(rest) { return rest }
            }
        }
        let separators: Set<Character> = ["-", "_", " ", "·", "."]
        guard let cut = raw.firstIndex(where: {
            separators.contains($0)
        }) else { return nil }
        let prefix = String(raw[..<cut])
        let rest = String(raw[raw.index(after: cut)...])
            .trimmingCharacters(
                in: CharacterSet(charactersIn: "-_ ·."))
        guard !rest.isEmpty, !isHashName(rest),
              isHashPrefix(prefix) else { return nil }
        return rest
    }

    private static func isHashPrefix(_ prefix: String) -> Bool {
        if prefix.count >= 16, prefix.allSatisfy(\.isHexDigit),
           prefix.contains(where: \.isNumber),
           prefix.contains(where: \.isLetter) {
            return true
        }
        return prefix.count >= 10 && prefix.allSatisfy(\.isNumber)
    }

    /// 哈希名编号：按 id 排序赋值，新导入不让已有编号漂移。
    static func unnamedNumbers(tracks: [CoreTrack]) -> [String: Int] {
        let hashed = tracks.filter { isHashName($0.title) }
            .sorted { $0.id < $1.id }
        var result: [String: Int] = [:]
        for (index, track) in hashed.enumerated() {
            result[track.id] = index + 1
        }
        return result
    }

    /// 单行化：别名/文件名里的换行制表压成空格，
    /// 免列表与锁屏标题被撑成多行假名。
    private static func singleLine(_ text: String) -> String {
        // 只压换行/制表，保留标题内正常空格。
        String(text.map {
            $0.isNewline || $0 == "\t" ? " " : $0
        }).trimmingCharacters(in: .whitespaces)
    }

    /// 别名 > 去哈希前缀原名 > 未命名曲目 N > 原名。永不露哈希。
    static func title(for track: CoreTrack,
                      aliases: [String: String],
                      unnamed: [String: Int]) -> String {
        if let alias = aliases[track.id]?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !alias.isEmpty, !isHashName(alias) {
            // 哈希形态别名（同步包带入等）不采纳，
            // 落到下面原名规则，永不露哈希。
            return singleLine(alias)
        }
        let raw = track.title
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let stripped = strippingHashPrefix(raw) {
            return singleLine(stripped)
        }
        if isHashName(raw) {
            if let number = unnamed[track.id] {
                return "未命名曲目 \(number)"
            }
            return "未命名曲目"
        }
        return singleLine(raw)
    }
}

extension CoreTrack {
    /// 无曲库上下文兜底（纯哈希名无编号）。
    var displayTitle: String {
        CoreTitleFormatter.title(for: self, aliases: [:], unnamed: [:])
    }

    /// 有曲库上下文：编号与曲库完全一致。UI 一律走此入口
    /// 或 CoreLibrary.displayTitle(for:)。
    func displayTitle(in tracks: [CoreTrack],
                      aliases: [String: String]) -> String {
        CoreTitleFormatter.title(
            for: self, aliases: aliases,
            unnamed: CoreTitleFormatter.unnamedNumbers(tracks: tracks))
    }
}

// MARK: v2 指纹同步键（与安卓逐字一致）

enum CoreSyncKeys {
    static let maxNamePartChars = 180
    private static let maxHashBytes: Int64 = 128 * 1024 * 1024

    struct KeyParts {
        let fingerprint: String
        let sizeBytes: Int64
        let durationMs: Int64
        let noteCount: Int
        let channelCount: Int
        let fileName: String
        let metaOnly: Bool
    }

    static func fileName(of track: CoreTrack) -> String {
        let raw = track.url.lastPathComponent
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let name = raw.isEmpty ? track.id : raw
        return name.replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "\\", with: "_")
    }

    /// UTF-16 code unit 截 180，不切断代理对（安卓 take 同口径）。
    static func namePart(of track: CoreTrack) -> String {
        var units = Array(fileName(of: track).utf16
            .prefix(maxNamePartChars))
        if let last = units.last, (0xD800...0xDBFF).contains(last) {
            units.removeLast()
        }
        return String(decoding: units, as: UTF16.self)
    }

    private static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data)
            .map { String(format: "%02x", $0) }.joined()
    }

    private static let cacheLock = NSLock()
    private static var hashCache: [String: String] = [:]

    /// 流式内容哈希（缓存 path|size|mtime）；不可读返回 nil。
    static func contentHash(of url: URL) -> String? {
        let values = try? url.resourceValues(forKeys: [
            .fileSizeKey, .isRegularFileKey,
            .contentModificationDateKey])
        let size = Int64(values?.fileSize ?? 0)
        guard values?.isRegularFile == true,
              size > 0, size <= maxHashBytes else { return nil }
        let mtime = values?.contentModificationDate?
            .timeIntervalSince1970 ?? 0
        let cacheKey = "\(url.path)|\(size)|\(mtime)"
        cacheLock.lock()
        let cached = hashCache[cacheKey]
        cacheLock.unlock()
        if let cached { return cached }
        guard let handle = try? FileHandle(forReadingFrom: url)
        else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        do {
            while let chunk = try handle.read(upToCount: 64 * 1024),
                  !chunk.isEmpty {
                hasher.update(data: chunk)
            }
        } catch {
            return nil
        }
        let hash = hasher.finalize()
            .map { String(format: "%02x", $0) }.joined()
        cacheLock.lock()
        if hashCache.count > 4096 { hashCache.removeAll() }
        hashCache[cacheKey] = hash
        cacheLock.unlock()
        return hash
    }

    /// v2:<sha256>:<size>:<durationMs>:<notes>:<channels>:<name>
    /// 文件不可读退 v2m 元数据指纹。会读文件：后台调用。
    static func fingerprintKey(of track: CoreTrack) -> String {
        let name = namePart(of: track)
        let size = max(Int64((try? track.url.resourceValues(
            forKeys: [.fileSizeKey]))?.fileSize ?? 0), 0)
        let durationMs: Int64 = track.duration.isFinite
            && track.duration > 0
            ? Int64(min((track.duration * 1000).rounded(), 9.0e18))
            : 0
        let notes = max(track.noteCount, 0)
        let channels = max(track.channelCount, 0)
        let meta = "\(size):\(durationMs):\(notes):\(channels):\(name)"
        if let hash = contentHash(of: track.url) {
            return "v2:\(hash):\(meta)"
        }
        let metaHash = sha256Hex(Data(
            "meta|\(name)|\(size)|\(durationMs)|\(notes)|\(channels)"
                .utf8))
        return "v2m:\(metaHash):\(meta)"
    }

    /// 解析指纹键；旧纯文件名键返回 nil。文件名段可含冒号。
    static func parseKey(_ key: String) -> KeyParts? {
        let metaOnly: Bool
        if key.hasPrefix("v2:") {
            metaOnly = false
        } else if key.hasPrefix("v2m:") {
            metaOnly = true
        } else {
            return nil
        }
        let parts = key.split(separator: ":", maxSplits: 6,
                              omittingEmptySubsequences: false)
            .map(String.init)
        guard parts.count == 7 else { return nil }
        let fingerprint = parts[1]
        guard fingerprint.count == 64,
              fingerprint.allSatisfy({
                  ("0"..."9").contains($0) || ("a"..."f").contains($0)
              }),
              let size = Int64(parts[2]),
              let durationMs = Int64(parts[3]),
              let notes = Int64(parts[4]),
              notes <= Int64(Int32.max),
              let channels = Int64(parts[5]),
              channels <= Int64(Int32.max),
              size >= 0, durationMs >= 0, notes >= 0,
              (0...1024).contains(channels)
        else { return nil }
        return KeyParts(fingerprint: fingerprint, sizeBytes: size,
                        durationMs: durationMs, noteCount: Int(notes),
                        channelCount: Int(channels),
                        fileName: parts[6], metaOnly: metaOnly)
    }
}

// MARK: 曲库

@MainActor
final class CoreLibrary: ObservableObject {
    @Published private(set) var tracks: [CoreTrack] = [] {
        didSet {
            tracksRevision += 1
            trackIndex = Dictionary(
                tracks.map { ($0.id, $0) },
                uniquingKeysWith: { first, _ in first })
            cachedFavoriteTracks = nil
            cachedRecentTracks = nil
        }
    }
    /// id -> 曲目索引（tracks 变化时重建），track(id:)
    /// 与 recentTracks 不再线性扫/逐次建字典。
    private var trackIndex: [String: CoreTrack] = [:]
    private var cachedFavoriteTracks: [CoreTrack]?
    private var cachedRecentTracks: [CoreTrack]?
    /// 曲库版本计数：视图 onChange 用它替代
    /// tracks.map(\.id) 每帧建数组比较。
    private(set) var tracksRevision = 0
    /// 首扫/重扫中：tracks 为空时区分「还在扫」与
    /// 「真空库」，空态不误报。UI 空态应先看此标记。
    @Published private(set) var isLoading = true
    @Published private(set) var favorites: Set<String> = [] {
        didSet { cachedFavoriteTracks = nil }
    }
    @Published private(set) var aliases: [String: String] = [:]
    @Published private(set) var lastPlayed: [String: Double] = [:] {
        didSet { cachedRecentTracks = nil }
    }
    @Published private(set) var trashTracks: [URL] = []
    @Published var errorMessage: String?

    private var resume: [String: Double] = [:]
    private let defaults = UserDefaults.standard
    private var cache: [String: (mtime: Date, size: Int,
                                  track: CoreTrack)] = [:]
    private var generation = 0
    private var saveWork: DispatchWorkItem?
    /// 未命名编号缓存（apply 时算一次）：displayTitle
    /// 逐行调用不再全库排序重算。
    private var cachedUnnamed: [String: Int] = [:]

    /// 旧版数据目录（兼容）：Documents/MIDIPlayer。
    /// 只建一次：旧版计算属性每次访问都
    /// createDirectory，冷启索引过滤逐首访问
    /// 即逐首系统调用堵主线程，扫描/导入同理。
    nonisolated static let directory: URL = {
        let docs = FileManager.default.urls(
            for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent("MIDIPlayer",
                                              isDirectory: true)
        try? FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: true)
        return dir
    }()

    nonisolated static let trashDirectory: URL = {
        let dir = directory.appendingPathComponent("trash",
                                                   isDirectory: true)
        try? FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: true)
        return dir
    }()

    init() {
        // SEC4：损坏先备份原文再回空/逐条抢救，
        // 不再类型一错整表静默变空被下次保存覆盖。
        favorites = Set(CorruptDataBackup
            .loadStringArray(key: "favSongs"))
        aliases = CorruptDataBackup
            .loadStringDict(key: "librarySongAliases")
        lastPlayed = CorruptDataBackup.loadSecondsDict(
            key: "lastPlayedSongs", maxValue: 4_102_444_800)
        resume = CorruptDataBackup.loadSecondsDict(
            key: "resumeSongs", maxValue: 30 * 24 * 3600)
        // P4：元数据索引冷启先出列表（不逐首解析）；
        // 但只展示 mtime+大小与索引条目一致的曲目：
        // 文件被外部替换/编辑过时索引元数据已过期，
        // 先展示旧时长/音符数就是过期展示（且点播
        // 按旧元数据走）。stat 逐首核对很便宜，
        // 不一致的条目等后台 reload 重解析后再入列。
        let indexed = Self.loadMetadataIndex()
            .filter { entry in
                let url = Self.directory
                    .appendingPathComponent(entry.id)
                guard let values = try? url.resourceValues(
                    forKeys: [.contentModificationDateKey,
                              .fileSizeKey]),
                      let mtime = values.contentModificationDate,
                      let size = values.fileSize
                else { return false }
                return size == entry.size
                    && abs(entry.mtime
                        - mtime.timeIntervalSince1970) < 0.001
            }
            .sorted { $0.mtime > $1.mtime }
        if !indexed.isEmpty {
            tracks = indexed.map { entry in
                CoreTrack(
                    id: entry.id,
                    title: (entry.id as NSString)
                        .deletingPathExtension,
                    url: Self.directory
                        .appendingPathComponent(entry.id),
                    duration: entry.duration,
                    channelCount: entry.channelCount,
                    noteCount: entry.noteCount,
                    fileSizeBytes: Int64(entry.size),
                    addedAt: entry.addedAt.map {
                        Date(timeIntervalSince1970: $0)
                    })
            }
            cachedUnnamed = CoreTitleFormatter
                .unnamedNumbers(tracks: tracks)
            // init 内 didSet 不触发，索引手动对齐。
            trackIndex = Dictionary(
                tracks.map { ($0.id, $0) },
                uniquingKeysWith: { first, _ in first })
        }
        reload()
    }

    // MARK: 元数据索引（P4 持久化，冷启免逐首全解析）

    /// 索引条目：mtime+大小双校验，任一变化即失效
    /// 重解析。索引是派生缓存，损坏直接丢弃重建，
    /// 不备份（原文 MIDI 文件本身才是数据源）。
    struct MetadataIndexEntry: Codable, Equatable {
        var id: String
        var mtime: Double
        var size: Int
        var duration: Double
        var channelCount: Int
        var noteCount: Int
        var fileSizeBytes: Int64
        var addedAt: Double?
    }

    private struct MetadataIndexFile: Codable {
        var version: Int
        var entries: [MetadataIndexEntry]
    }

    nonisolated static var metadataIndexURL: URL {
        directory.appendingPathComponent(
            ".library-metadata-index.json")
    }

    nonisolated static func loadMetadataIndex()
        -> [MetadataIndexEntry] {
        guard let data = try? Data(
                contentsOf: metadataIndexURL),
              let file = try? JSONDecoder().decode(
                  MetadataIndexFile.self, from: data),
              file.version == 1
        else { return [] }
        var seen = Set<String>()
        return file.entries.filter { entry in
            // 类型/范围损坏条目逐条剔除、重复 id 只留
            // 首条：冷启列表不出现重复行/负数元数据。
            guard !entry.id.isEmpty,
                  !entry.id.contains("/"),
                  !entry.id.contains("\\"),
                  entry.duration.isFinite,
                  entry.duration >= 0,
                  entry.mtime.isFinite, entry.mtime >= 0,
                  entry.size >= 0,
                  entry.channelCount >= 0,
                  entry.channelCount <= 1024,
                  entry.noteCount >= 0,
                  entry.fileSizeBytes >= 0,
                  seen.insert(entry.id).inserted
            else { return false }
            return true
        }
    }

    /// 索引写序闸门：并发扫描（reload 后台扫 +
    /// reloadSync 主线程扫）旧版谁后写完谁赢，
    /// 慢的旧扫描会把新索引覆盖回旧状态，冷启
    /// 元数据倒退。扫描开工领序号，落盘只认
    /// 不小于已写序号的（新快照恒胜）。
    private nonisolated static let indexWriteLock = NSLock()
    private nonisolated(unsafe) static var indexScanSeq = 0
    private nonisolated(unsafe) static var indexWrittenSeq = 0

    nonisolated static func nextIndexScanSeq() -> Int {
        indexWriteLock.lock()
        defer { indexWriteLock.unlock() }
        indexScanSeq += 1
        return indexScanSeq
    }

    nonisolated static func saveMetadataIndex(
        _ entries: [MetadataIndexEntry], scanSeq: Int) {
        let file = MetadataIndexFile(
            version: 1,
            entries: entries.sorted { $0.id < $1.id })
        guard let data = try? JSONEncoder().encode(file)
        else { return }
        indexWriteLock.lock()
        defer { indexWriteLock.unlock() }
        guard scanSeq >= indexWrittenSeq else { return }
        indexWrittenSeq = scanSeq
        try? data.write(to: metadataIndexURL, options: .atomic)
    }

    // MARK: 显示名 / 筛选

    func displayTitle(for track: CoreTrack) -> String {
        CoreTitleFormatter.title(for: track, aliases: aliases,
                                 unnamed: cachedUnnamed)
    }

    func isFavorite(_ track: CoreTrack) -> Bool {
        favorites.contains(track.id)
    }

    /// 收藏/最近列表缓存：视图 body 反复取用（播放中
    /// 15fps 失效重绘），旧版每次全库 filter/建字典+排序；
    /// 只在 tracks/favorites/lastPlayed 变化时重算。
    var favoriteTracks: [CoreTrack] {
        if let cachedFavoriteTracks { return cachedFavoriteTracks }
        let result = tracks.filter { favorites.contains($0.id) }
        cachedFavoriteTracks = result
        return result
    }

    var recentTracks: [CoreTrack] {
        if let cachedRecentTracks { return cachedRecentTracks }
        // 同时刻以 id 定序，免字典序抖动让最近列表跳行。
        let result = lastPlayed.sorted {
            $0.value != $1.value
                ? $0.value > $1.value : $0.key < $1.key
        }.compactMap { trackIndex[$0.key] }
        cachedRecentTracks = result
        return result
    }

    func track(id: String) -> CoreTrack? {
        trackIndex[id]
    }

    // MARK: 扫描

    func reload(completion: (() -> Void)? = nil) {
        generation += 1
        let current = generation
        isLoading = true
        let snapshot = cache
        Task.detached(priority: .userInitiated) { [weak self] in
            let scanned = Self.scan(cache: snapshot)
            await MainActor.run {
                guard let self, current == self.generation
                else {
                    completion?()
                    return
                }
                guard let scanned else {
                    // 扫描失败不清库，但加载态必须落下，
                    // 免空态永久转圈/误报。
                    self.isLoading = false
                    completion?()
                    return
                }
                self.apply(scanned)
                completion?()
            }
        }
    }

    private func reloadSync() {
        generation += 1
        if let scanned = Self.scan(cache: cache) {
            apply(scanned)
        } else {
            isLoading = false
        }
    }

    private struct ScanResult {
        var tracks: [CoreTrack]
        var cache: [String: (mtime: Date, size: Int, track: CoreTrack)]
        var knownIDs: Set<String>
        var trash: [URL]
        var trashOK: Bool
    }

    private nonisolated static func scan(
        cache: [String: (mtime: Date, size: Int, track: CoreTrack)]
    ) -> ScanResult? {
        let scanSeq = nextIndexScanSeq()
        let dir = directory
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.contentModificationDateKey,
                                         .fileSizeKey])
        else { return nil }  // 扫描失败不清库
        let midiFiles = files.filter {
            ["mid", "midi"].contains($0.pathExtension.lowercased())
        }
        var mtimes: [String: Date] = [:]
        var sizes: [String: Int] = [:]
        for url in midiFiles {
            let values = try? url.resourceValues(forKeys: [
                .contentModificationDateKey, .fileSizeKey])
            mtimes[url.path] = values?.contentModificationDate
                ?? .distantPast
            sizes[url.path] = values?.fileSize ?? -1
        }
        let sorted = midiFiles.sorted {
            let lhs = mtimes[$0.path] ?? .distantPast
            let rhs = mtimes[$1.path] ?? .distantPast
            // 同 mtime（同步批量落盘）以文件名定序，
            // 免每次重扫列表顺序抖动。
            return lhs != rhs ? lhs > rhs
                : $0.lastPathComponent < $1.lastPathComponent
        }
        var result: [CoreTrack] = []
        var newCache: [String: (mtime: Date, size: Int,
                                 track: CoreTrack)] = [:]
        // P4：持久化元数据索引，mtime+大小命中免全解析
        // （冷启大曲库不再逐首读文件解析才出列表）。
        let loadedIndex = loadMetadataIndex()
        let indexByID = Dictionary(
            loadedIndex.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first })
        for url in sorted {
            let mtime = mtimes[url.path] ?? .distantPast
            let size = sizes[url.path] ?? -1
            if let cached = cache[url.lastPathComponent],
               cached.mtime == mtime, cached.size == size {
                result.append(cached.track)
                newCache[url.lastPathComponent] = cached
            } else if let entry = indexByID[url.lastPathComponent],
                      entry.size == size,
                      abs(entry.mtime
                          - mtime.timeIntervalSince1970) < 0.001 {
                let track = CoreTrack(
                    id: entry.id,
                    title: (entry.id as NSString)
                        .deletingPathExtension,
                    url: url, duration: entry.duration,
                    channelCount: entry.channelCount,
                    noteCount: entry.noteCount,
                    fileSizeBytes: Int64(size),
                    addedAt: entry.addedAt.map {
                        Date(timeIntervalSince1970: $0)
                    })
                newCache[entry.id] = (mtime, size, track)
                result.append(track)
            } else if let track = makeTrack(url: url) {
                newCache[url.lastPathComponent] = (mtime, size, track)
                result.append(track)
            }
        }
        // 索引回写：只记成功解析/命中的曲目；内容
        // 未变不写盘，免每次重扫都落一次文件。
        let nextIndex = newCache.values.map { cached in
            MetadataIndexEntry(
                id: cached.track.id,
                mtime: cached.mtime.timeIntervalSince1970,
                size: cached.size,
                duration: cached.track.duration,
                channelCount: cached.track.channelCount,
                noteCount: cached.track.noteCount,
                fileSizeBytes: cached.track.fileSizeBytes,
                addedAt: cached.track.addedAt?
                    .timeIntervalSince1970)
        }.sorted { $0.id < $1.id }
        if nextIndex != loadedIndex.sorted(by: { $0.id < $1.id }) {
            saveMetadataIndex(nextIndex, scanSeq: scanSeq)
        }
        // 不可解析/超限的 MIDI 文件虽不入 tracks，
        // 其收藏/别名/断点仍算已知，不被 prune 误删
        // （文件修好或换回同名内容后记忆还在）。
        var known = Set(midiFiles.map(\.lastPathComponent))
        var trash: [URL] = []
        var trashOK = true
        let trashDir = trashDirectory
        if FileManager.default.fileExists(atPath: trashDir.path) {
            if let trashed = try? FileManager.default
                .contentsOfDirectory(
                    at: trashDir,
                    includingPropertiesForKeys:
                        [.contentModificationDateKey]) {
                trash = trashed.filter {
                    ["mid", "midi"].contains(
                        $0.pathExtension.lowercased())
                }
                for file in trash {
                    known.insert(trashOriginalName(file))
                }
            } else {
                trashOK = false
            }
        }
        // mtime 预取一次：旧版排序比较器里逐次
        // resourceValues 系统调用，O(n log n) 次 stat。
        var trashMtimes: [String: Date] = [:]
        for url in trash {
            trashMtimes[url.path] = (try? url.resourceValues(
                forKeys: [.contentModificationDateKey])
                .contentModificationDate) ?? .distantPast
        }
        trash.sort {
            let lhs = trashMtimes[$0.path] ?? .distantPast
            let rhs = trashMtimes[$1.path] ?? .distantPast
            return lhs != rhs ? lhs > rhs
                : $0.lastPathComponent < $1.lastPathComponent
        }
        return ScanResult(tracks: result, cache: newCache,
                          knownIDs: known, trash: trash,
                          trashOK: trashOK)
    }

    private func apply(_ scanned: ScanResult) {
        cache = scanned.cache
        tracks = scanned.tracks
        trashTracks = scanned.trash
        cachedUnnamed = CoreTitleFormatter
            .unnamedNumbers(tracks: scanned.tracks)
        isLoading = false
        guard scanned.trashOK else { return }
        migrateLegacyIDs(validIDs: scanned.knownIDs)
        pruneUnknown(validIDs: scanned.knownIDs)
    }

    private nonisolated static func makeTrack(url: URL) -> CoreTrack? {
        let values = try? url.resourceValues(forKeys: [
            .fileSizeKey, .creationDateKey,
            .contentModificationDateKey])
        let size = values.flatMap { $0.fileSize } ?? -1
        guard size >= 0, size <= CoreParsedMIDI.maxFileBytes,
              let data = try? Data(contentsOf: url),
              let parsed = try? CoreParsedMIDI.parse(data)
        else { return nil }
        // 扫描已付的解析入缓存，紧接着点播免重解析
        // （旧版扫描解析只取元数据即丢弃）
        CoreParseCache.store(
            key: url.path,
            mtime: values?.contentModificationDate ?? .distantPast,
            size: size, parsed: parsed)
        return CoreTrack(
            id: url.lastPathComponent,
            title: url.deletingPathExtension().lastPathComponent,
            url: url, duration: parsed.duration,
            channelCount: parsed.channels.count,
            noteCount: parsed.notes.count,
            fileSizeBytes: Int64(size),
            addedAt: values?.creationDate
                ?? values?.contentModificationDate)
    }

    /// 解析结果 LRU 缓存（路径+mtime+大小校验）：
    /// 单曲循环每圈、上下首切回、工坊/封面与播放重复
    /// 解析同一文件是纯浪费（大文件整读+全解析）。
    /// 上限 3 首且单首 notes+events 超 60 万不入缓存，
    /// 防黑乐谱常驻内存。结构体拷贝共享数组（COW）。
    /// 解析单曲（播放/工坊用，后台调用）。
    nonisolated static func parse(track: CoreTrack) throws
        -> CoreParsedMIDI {
        let values = try? track.url.resourceValues(
            forKeys: [.fileSizeKey, .contentModificationDateKey])
        let size = values?.fileSize ?? -1
        guard size >= 0, size <= CoreParsedMIDI.maxFileBytes else {
            throw CoreMIDIParseError.tooLarge
        }
        let mtime = values?.contentModificationDate ?? .distantPast
        let key = track.url.path
        // 在途去重：同文件已有线程在解析则等它入缓存；
        // 它失败/超限未入缓存时本线程接手解析（不比
        // 旧版差）。30s 分段等待只防错过广播，解析
        // 线程 defer 必清 inFlight 并广播。
        CoreParseCache.condition.lock()
        while true {
            if let entry = CoreParseCache.entries[key],
               entry.mtime == mtime, entry.size == size {
                CoreParseCache.order.removeAll { $0 == key }
                CoreParseCache.order.append(key)
                let cached = entry.parsed
                CoreParseCache.condition.unlock()
                return cached
            }
            if !CoreParseCache.inFlight.contains(key) {
                CoreParseCache.inFlight.insert(key)
                break
            }
            _ = CoreParseCache.condition.wait(
                until: Date().addingTimeInterval(30))
            if !CoreParseCache.inFlight.contains(key),
               CoreParseCache.entries[key] == nil {
                // 在途解析已结束但未入缓存（失败/超限）：
                // 本线程接手
                CoreParseCache.inFlight.insert(key)
                break
            }
        }
        CoreParseCache.condition.unlock()
        defer {
            CoreParseCache.condition.lock()
            CoreParseCache.inFlight.remove(key)
            CoreParseCache.condition.broadcast()
            CoreParseCache.condition.unlock()
        }
        let parsed = try CoreParsedMIDI.parse(
            Data(contentsOf: track.url))
        CoreParseCache.store(key: key, mtime: mtime,
                             size: size, parsed: parsed)
        return parsed
    }

    // MARK: 导入（去重 + 原子落盘）

    /// 导入结果（后台 worker 产出，主线程只应用）：
    /// 新入库曲目/失败/重复 id/同名改名回执/需清旧
    /// 记忆的 id/扫描缓存种子。
    struct ImportOutcome {
        var imported: [CoreTrack] = []
        var failures: [String] = []
        var duplicateIDs: [String] = []
        var renames: [(from: String, to: String)] = []
        var staleClearIDs: [String] = []
        var cacheSeeds: [(id: String, mtime: Date,
                          size: Int, track: CoreTrack)] = []
    }

    /// 同步入口（旧调用方兼容）：流水线本体已拆到
    /// 后台 worker，本入口仍在调用线程执行 worker；
    /// 新调用方一律走 importFilesAsync（P3）。
    @discardableResult
    func importFiles(at sources: [URL]) -> [CoreTrack] {
        errorMessage = nil
        let outcome = Self.importWorker(
            sources: sources, existingTracks: tracks,
            trashURLs: trashTracks, progress: nil)
        applyImportOutcome(outcome)
        reloadSync()
        finishImportMessage(outcome)
        let ids = Set(outcome.imported.map(\.id))
        return tracks.filter { ids.contains($0.id) }
    }

    /// P3：导入全流水线（协调读/哈希去重/解析/原子
    /// 落盘）挪后台，主线程只收进度与结果并应用
    /// 记忆清理+重扫；大文件/批量不再卡界面与
    /// 播放调度。progress 在主线程回调（已完成数,
    /// 总数, 当前文件名）。
    @discardableResult
    func importFilesAsync(
        at sources: [URL],
        progress: ((Int, Int, String) -> Void)? = nil
    ) async -> [CoreTrack] {
        errorMessage = nil
        let existing = tracks
        let trash = trashTracks
        let outcome = await Task.detached(
            priority: .userInitiated) {
            Self.importWorker(
                sources: sources, existingTracks: existing,
                trashURLs: trash,
                progress: progress.map { callback in
                    { done, total, name in
                        Task { @MainActor in
                            callback(done, total, name)
                        }
                    }
                })
        }.value
        applyImportOutcome(outcome)
        await withCheckedContinuation { continuation in
            reload { continuation.resume() }
        }
        finishImportMessage(outcome)
        let ids = Set(outcome.imported.map(\.id))
        let inLibrary = tracks.filter { ids.contains($0.id) }
        // 重扫被更新一代扫描取代时 tracks 可能未含
        // 新曲：回执以 worker 真落盘结果为准不报假空。
        return inLibrary.isEmpty && !outcome.imported.isEmpty
            ? outcome.imported : inLibrary
    }

    /// 主线程应用 worker 结果：清同名旧曲记忆与歌单
    /// 引用（P5，新曲不顶旧曲收藏/别名/歌单位）、
    /// 种扫描缓存免重扫重解析新曲。
    private func applyImportOutcome(_ outcome: ImportOutcome) {
        var memoryDirty = false
        for id in outcome.staleClearIDs {
            if favorites.remove(id) != nil { memoryDirty = true }
            if aliases.removeValue(forKey: id) != nil {
                memoryDirty = true
            }
            if lastPlayed.removeValue(forKey: id) != nil {
                memoryDirty = true
            }
            if resume.removeValue(forKey: id) != nil {
                memoryDirty = true
            }
            UI2PlaylistStore.shared.removeTrackIDEverywhere(id)
            // 同名新曲占旧 id：每轨音色与编辑草稿同样
            // 是旧曲引用，不清会串认到新曲（草稿按
            // songID 加载，旧草稿会套到新曲上）。
            ChannelTimbreStore.remove(trackID: id)
            EditorDraftFiles.remove(songID: id)
        }
        if memoryDirty { saveMemory(immediate: true) }
        for seed in outcome.cacheSeeds {
            cache[seed.id] = (seed.mtime, seed.size, seed.track)
        }
    }

    /// 导入回执统一出口：失败/重复/同名改名全明示
    /// （P7 同名静默改名不再无声），多类并存全列。
    private func finishImportMessage(_ outcome: ImportOutcome) {
        var sections: [String] = []
        if !outcome.failures.isEmpty {
            sections.append(
                "导入失败 \(outcome.failures.count) 个：\n"
                    + outcome.failures.joined(separator: "\n"))
        }
        if !outcome.duplicateIDs.isEmpty {
            let titles = outcome.duplicateIDs.map { id in
                track(id: id).map { displayTitle(for: $0) } ?? id
            }
            sections.append("已在曲库中，未重复导入：\n"
                + titles.joined(separator: "\n"))
        }
        if !outcome.renames.isEmpty {
            sections.append("同名不同曲，已改名导入：\n"
                + outcome.renames.map {
                    "「\($0.from)」→「\($0.to)」"
                }.joined(separator: "\n"))
        }
        errorMessage = sections.isEmpty
            ? nil : sections.joined(separator: "\n")
    }

    /// 后台导入 worker（nonisolated，可 detached）：
    /// 只读快照入参、只写曲库目录新文件，不碰任何
    /// @MainActor 状态。压缩包在此明示去向（P2：
    /// 曲库选择器选到 zip 不再报「不是 MIDI」误导）。
    nonisolated static func importWorker(
        sources: [URL], existingTracks: [CoreTrack],
        trashURLs: [URL],
        progress: (@Sendable (Int, Int, String) -> Void)?
    ) -> ImportOutcome {
        var outcome = ImportOutcome()
        // 内容哈希去重（先按大小过滤，免全库读）
        let sourceSizes = Set(sources.compactMap {
            (try? FileManager.default.attributesOfItem(
                atPath: $0.path))?[.size] as? Int
        })
        var hashToTrack: [String: CoreTrack] = [:]
        for track in existingTracks {
            if !sourceSizes.isEmpty {
                let size = (try? track.url.resourceValues(
                    forKeys: [.fileSizeKey]))?.fileSize
                if let size, !sourceSizes.contains(size) { continue }
            }
            if let hash = CoreSyncKeys.contentHash(of: track.url) {
                hashToTrack[hash] = track
            }
        }
        for (offset, source) in sources.enumerated() {
            progress?(offset, sources.count,
                      source.lastPathComponent)
            let scoped = source.startAccessingSecurityScopedResource()
            defer {
                if scoped {
                    source.stopAccessingSecurityScopedResource()
                }
            }
            do {
                let ext = source.pathExtension.lowercased()
                if ["zip", "mcworld", "mcpack", "mcaddon",
                    "7z", "rar"].contains(ext) {
                    outcome.failures.append(
                        "\(source.lastPathComponent)：这是压缩包，"
                            + "曲库导入不直接解包。请用「打开方式/"
                            + "分享」把压缩包发给本 App，会自动"
                            + "识别存档/MIDI/音色/同步包；存档包"
                            + "也可去工坊导出步选「存档里已有"
                            + "的音乐」选进来识别。")
                    continue
                }
                let sourceSize = (try? FileManager.default
                    .attributesOfItem(atPath: source.path))?[.size]
                    as? Int ?? -1
                guard sourceSize >= 0,
                      sourceSize <= CoreParsedMIDI.maxFileBytes else {
                    outcome.failures.append(
                        "\(source.lastPathComponent)：文件过大（上限 64MB）")
                    continue
                }
                // 协调读：外部打开 iCloud 未下载文件时触发
                // 下载再读，裸 Data(contentsOf:) 直接失败
                // 表现为「分享进来不导入」。
                var coordinated: Data?
                var coordError: Error?
                NSFileCoordinator().coordinate(
                    readingItemAt: source, options: [],
                    error: nil) { readURL in
                    do { coordinated = try Data(contentsOf: readURL) }
                    catch { coordError = error }
                }
                if let coordError { throw coordError }
                guard let data = coordinated else {
                    outcome.failures.append(
                        "\(source.lastPathComponent)：文件读取失败")
                    continue
                }
                // 扩展名伪装的压缩包同样明示去向。
                if data.count >= 4,
                   (data.prefix(2) == Data([0x50, 0x4B])
                       && [0x03, 0x05, 0x07].contains(data[2]))
                       || data.prefix(6) == Data(
                           [0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C])
                       || data.prefix(4) == Data(
                           [0x52, 0x61, 0x72, 0x21]) {
                    outcome.failures.append(
                        "\(source.lastPathComponent)：这是压缩包"
                            + "（扩展名不符），请用「打开方式/"
                            + "分享」发给本 App 自动识别，"
                            + "或改回 .zip 后分享导入。")
                    continue
                }
                let hash = SHA256.hash(data: data)
                    .map { String(format: "%02x", $0) }.joined()
                // 并发导入同内容：另一线程正在导入同一
                // 哈希时等它落盘，再按重复处理；不等
                // 则两份都入库成「名」「名 2」双份。
                // claimOrWait 返回已落盘曲目 = 重复；
                // 返回 nil = 本线程已占该哈希导入权，
                // 结束时 endHash 释放（失败则等待方
                // 接手导入，不丢文件）。
                var hashClaimed = false
                if let landed = ImportClaims
                    .claimOrWait(hash: hash) {
                    if hashToTrack[hash] == nil {
                        hashToTrack[hash] = landed
                    }
                } else {
                    hashClaimed = true
                }
                defer {
                    if hashClaimed {
                        ImportClaims.endHash(hash)
                    }
                }
                if let existing = hashToTrack[hash] {
                    if hashClaimed {
                        // 快照已有同内容：登记完成，
                        // 等待方醒来按重复处理，
                        // 不再各导一份。
                        ImportClaims.completeHash(
                            hash, track: existing)
                    }
                    outcome.duplicateIDs.append(existing.id)
                    if !outcome.imported.contains(where: {
                        $0.id == existing.id
                    }) {
                        outcome.imported.append(existing)
                    }
                    continue
                }
                guard data.count >= 14,
                      data.prefix(4) == Data("MThd".utf8) else {
                    outcome.failures.append(
                        "\(source.lastPathComponent)：不是 MIDI 文件")
                    continue
                }
                let parsed = try CoreParsedMIDI.parse(data)
                var name = sanitizedFileName(
                    source.lastPathComponent)
                if !["mid", "midi"].contains(
                    (name as NSString).pathExtension.lowercased()) {
                    name += ".mid"
                }
                if (name as NSString).deletingPathExtension
                    .trimmingCharacters(
                        in: .whitespacesAndNewlines).isEmpty {
                    name = "未命名.mid"
                }
                // 并发导入同名占名（数据止血）：选名与
                // 登记占用在同一把锁内完成，另一导入
                // 线程选名时跳过已占用名；旧版两线程
                // 都选同一 dest、.atomic 写互相覆盖，
                // 先导入的那首被静默吞掉。占用登记
                // 持续到落盘完成（文件存在后选名
                // 自然跳过），失败则释放并清残文件。
                let dest = claimDestination(
                    in: directory, name: name)
                defer { releaseDestination(dest) }
                if dest.lastPathComponent != name {
                    outcome.renames.append(
                        (from: name, to: dest.lastPathComponent))
                }
                do {
                    try data.write(to: dest, options: .atomic)
                } catch {
                    try? FileManager.default
                        .removeItem(at: dest)
                    throw error
                }
                // 导入校验已解析，入缓存免点播/重扫重解析
                let destValues = try? dest.resourceValues(
                    forKeys: [.fileSizeKey,
                              .contentModificationDateKey])
                CoreParseCache.store(
                    key: dest.path,
                    mtime: destValues?.contentModificationDate
                        ?? .distantPast,
                    size: destValues?.fileSize ?? data.count,
                    parsed: parsed)
                let track = CoreTrack(
                    id: dest.lastPathComponent,
                    title: dest.deletingPathExtension()
                        .lastPathComponent,
                    url: dest, duration: parsed.duration,
                    channelCount: parsed.channels.count,
                    noteCount: parsed.notes.count,
                    fileSizeBytes: Int64(data.count),
                    addedAt: Date())
                outcome.cacheSeeds.append(
                    (id: track.id,
                     mtime: destValues?.contentModificationDate
                         ?? .distantPast,
                     size: destValues?.fileSize ?? data.count,
                     track: track))
                // 新入库文件占了旧 id（旧曲在回收站/已真删）：
                // 旧曲的收藏/别名/最近/断点/歌单引用一律
                // 不串到新曲。与回收站同名同内容（删后
                // 重导入同一首）：身份未变，保留其记忆。
                let sameAsTrashed = trashURLs.contains {
                    trashOriginalName($0) == track.id
                        && CoreSyncKeys.contentHash(of: $0) == hash
                }
                if !sameAsTrashed {
                    outcome.staleClearIDs.append(track.id)
                }
                outcome.imported.append(track)
                hashToTrack[hash] = track
                ImportClaims.completeHash(hash, track: track)
            } catch {
                outcome.failures.append(
                    "\(source.lastPathComponent)：\(error.localizedDescription)")
            }
        }
        progress?(sources.count, sources.count, "")
        return outcome
    }

    @discardableResult
    func importFile(at source: URL) -> CoreTrack? {
        importFiles(at: [source]).first
    }

    private nonisolated static func sanitizedFileName(
        _ raw: String) -> String {
        let cleaned = raw
            .components(separatedBy: CharacterSet(
                charactersIn: "/\\:*?\"<>|")
                .union(.controlCharacters))
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "未命名.mid" : cleaned
    }

    private nonisolated static func uniqueDestination(
        in dir: URL, name: String) -> URL {
        var dest = dir.appendingPathComponent(name)
        var counter = 2
        // 已被并发导入占用的目标名同样视为已存在，
        // 删除/恢复/重命名选名不撞正在落盘的导入。
        while FileManager.default.fileExists(atPath: dest.path)
            || ImportClaims.isClaimed(dest.path) {
            let base = (name as NSString).deletingPathExtension
            let ext = (name as NSString).pathExtension
            dest = dir.appendingPathComponent(
                "\(base) \(counter).\(ext.isEmpty ? "mid" : ext)")
            counter += 1
        }
        return dest
    }

    /// 原子占名：锁内选名+登记占用后返回，
    /// 调用方落盘完成/失败后必须 releaseDestination。
    private nonisolated static func claimDestination(
        in dir: URL, name: String) -> URL {
        ImportClaims.lock.lock()
        defer { ImportClaims.lock.unlock() }
        let dest = uniqueDestination(in: dir, name: name)
        ImportClaims.claimedPaths.insert(dest.path)
        return dest
    }

    private nonisolated static func releaseDestination(
        _ dest: URL) {
        ImportClaims.lock.lock()
        ImportClaims.claimedPaths.remove(dest.path)
        ImportClaims.lock.unlock()
    }

    // MARK: 回收站 / 重命名 / 别名

    private nonisolated static func trashOriginalName(
        _ trashed: URL) -> String {
        trashed.lastPathComponent.replacingOccurrences(
            of: "^\\d+_", with: "", options: .regularExpression)
    }

    func trashTitle(_ trashed: URL) -> String {
        // 与曲库同口径：别名优先、哈希名不露
        // （回收站曲不在 tracks 内，无未命名编号）。
        let original = Self.trashOriginalName(trashed)
        let ghost = CoreTrack(
            id: original,
            title: (original as NSString).deletingPathExtension,
            url: trashed, duration: 0, channelCount: 0,
            noteCount: 0)
        return CoreTitleFormatter.title(for: ghost,
                                        aliases: aliases,
                                        unnamed: cachedUnnamed)
    }

    func delete(track: CoreTrack) {
        guard FileManager.default.fileExists(atPath: track.url.path)
        else {
            // 文件已不在（外部删除/同步清理）：清幽灵条目
            // 与断点并重扫，不报「删除失败」假错。
            cache.removeValue(forKey: track.id)
            if resume.removeValue(forKey: track.id) != nil {
                saveMemory(immediate: true)
            }
            reloadSync()
            NotificationCenter.default.post(
                name: .coreLibraryTrackDeleted, object: nil,
                userInfo: ["trackID": track.id])
            return
        }
        let stamp = Int(Date().timeIntervalSince1970 * 1000)
        let dest = Self.uniqueDestination(
            in: Self.trashDirectory,
            name: "\(stamp)_\(track.url.lastPathComponent)")
        do {
            try FileManager.default.moveItem(at: track.url, to: dest)
        } catch {
            do {
                try FileManager.default.copyItem(
                    at: track.url, to: dest)
                try FileManager.default.removeItem(at: track.url)
            } catch {
                try? FileManager.default.removeItem(at: dest)
                errorMessage = "删除失败，文件保留在曲库"
                return
            }
        }
        cache.removeValue(forKey: track.id)
        // 删曲即重置断点：恢复/同名重导入不串旧进度
        // （收藏/最近/别名保留，恢复回收站仍在）
        if resume.removeValue(forKey: track.id) != nil {
            saveMemory(immediate: true)
        }
        errorMessage = nil
        reloadSync()
        // P5：队列清理统一走通知（App 层观察），
        // 调用方漏 removeFromQueue 也不留已删曲在队列。
        NotificationCenter.default.post(
            name: .coreLibraryTrackDeleted, object: nil,
            userInfo: ["trackID": track.id])
    }

    @discardableResult
    func restoreTrash(_ trashed: URL) -> Bool {
        guard FileManager.default.fileExists(atPath: trashed.path)
        else { return false }
        let original = Self.trashOriginalName(trashed)
        // 原名仍被库内现曲占用时，收藏/别名/歌单/
        // 音色/草稿引用属于现曲，恢复曲改序号名入
        // 库绝不迁走现曲引用（安卓 restoreTrash
        // 口径）；旧版无条件迁移等于偷现曲收藏与
        // 歌单位、恢复曲串位。原名不在库却因竞态
        // 改名时才随迁。
        let originalInLibrary = FileManager.default
            .fileExists(atPath: Self.directory
                .appendingPathComponent(original).path)
        let dest = Self.uniqueDestination(in: Self.directory,
                                          name: original)
        do {
            try FileManager.default.moveItem(at: trashed, to: dest)
        } catch {
            do {
                try FileManager.default.copyItem(
                    at: trashed, to: dest)
                try FileManager.default.removeItem(at: trashed)
            } catch {
                errorMessage = "恢复失败，文件保留在回收站"
                return false
            }
        }
        errorMessage = nil
        if dest.lastPathComponent != original,
           !originalInLibrary {
            // 原名不在库、恢复成「名 2」时记忆/歌单/
            // 音色/草稿一并迁到新 id，缺一处丢一处。
            migrateMemory(from: original, to: dest.lastPathComponent)
            UI2PlaylistStore.shared.migrateTrackID(
                from: original, to: dest.lastPathComponent)
            ChannelTimbreStore.migrate(
                from: original, to: dest.lastPathComponent)
            EditorDraftFiles.migrate(
                from: original, to: dest.lastPathComponent)
        }
        reloadSync()
        return true
    }

    @discardableResult
    func emptyTrash() -> Int {
        var removed = 0
        var failed = 0
        var memoryDirty = false
        var deletedOriginals = Set<String>()
        for file in trashTracks {
            guard (try? FileManager.default
                .removeItem(at: file)) != nil else {
                failed += 1
                continue
            }
            removed += 1
            deletedOriginals.insert(
                Self.trashOriginalName(file))
        }
        if removed > 0 {
            // 真删串认清理（安卓 emptyTrash 口径）：
            // 曲库无同名现曲、回收站也无同名残留时，
            // 别名/每轨音色/编辑草稿/歌单引用/断点
            // 一并清，防同名不同曲重导入串认旧引用。
            // 回收站还有同名另一份时引用留给那份
            // （旧版逐份清，第一份真删就把可恢复的
            // 第二份歌单引用清掉）；库内有同名现曲
            // 时引用属于现曲不动。收藏/最近保留
            // 7 天宽限 prune（同内容重导入仍认得）。
            let remainingOriginals = Set(
                ((try? FileManager.default
                    .contentsOfDirectory(
                        at: Self.trashDirectory,
                        includingPropertiesForKeys: nil))
                    ?? []).map { Self.trashOriginalName($0) })
            for original in deletedOriginals
            where !remainingOriginals.contains(original)
                && track(id: original) == nil {
                UI2PlaylistStore.shared
                    .removeTrackIDEverywhere(original)
                ChannelTimbreStore.remove(trackID: original)
                EditorDraftFiles.remove(songID: original)
                if aliases.removeValue(forKey: original) != nil {
                    memoryDirty = true
                }
                if resume.removeValue(forKey: original) != nil {
                    memoryDirty = true
                }
            }
        }
        if memoryDirty { saveMemory(immediate: true) }
        if failed > 0 {
            errorMessage = "回收站有 \(failed) 首删除失败，已保留"
        } else if removed > 0 {
            errorMessage = nil
        }
        if removed > 0 { reloadSync() }
        return removed
    }

    /// 同步包导出/导入前：防抖待写记忆先落盘，
    /// 同步层直读 UserDefaults 才不漏最新收藏/最近/断点。
    func flushMemory() { saveMemory(immediate: true) }

    /// 同步包导入后：收藏/别名/最近/断点从落盘重读进内存
    /// 并重扫曲库。只 reload() 扫文件会留旧内存态，
    /// 下一次 saveMemory 把同步结果整表覆盖回去。
    func reloadAfterSyncImport() {
        saveWork?.cancel()
        saveWork = nil
        favorites = Set(CorruptDataBackup
            .loadStringArray(key: "favSongs"))
        aliases = CorruptDataBackup
            .loadStringDict(key: "librarySongAliases")
        lastPlayed = CorruptDataBackup.loadSecondsDict(
            key: "lastPlayedSongs", maxValue: 4_102_444_800)
        resume = CorruptDataBackup.loadSecondsDict(
            key: "resumeSongs", maxValue: 30 * 24 * 3600)
        // 歌单同步回写落盘后刷新 UI 存储（P1）。
        UI2PlaylistStore.shared.reload()
        reload()
    }

    /// 改显示名（别名，不动文件；空串清除别名）。
    func setAlias(_ alias: String?, for track: CoreTrack) {
        let cleaned = alias?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let cleaned, !cleaned.isEmpty {
            aliases[track.id] = cleaned
        } else {
            aliases.removeValue(forKey: track.id)
        }
        saveMemory(immediate: true)
    }

    /// 重命名文件（记忆随 id 迁移）；失败不动原文件。
    @discardableResult
    func renameFile(track: CoreTrack, newTitle: String) -> CoreTrack? {
        let cleaned = newTitle
            .components(separatedBy: CharacterSet(
                charactersIn: "/\\:*?\"<>|")
                .union(.controlCharacters))
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else {
            return track
        }
        if cleaned == track.title {
            if aliases.removeValue(forKey: track.id) != nil {
                saveMemory(immediate: true)
            }
            return track
        }
        guard FileManager.default.fileExists(atPath: track.url.path)
        else {
            errorMessage = "曲目文件已不存在，列表已刷新"
            reloadSync()
            return nil
        }
        let ext = track.url.pathExtension.isEmpty
            ? "mid" : track.url.pathExtension
        let dest: URL
        if cleaned.lowercased() == track.title.lowercased() {
            // 仅改大小写：目标即自身，uniqueDestination
            // 会误判占用生成「名 2」；经临时名两段移动。
            dest = Self.directory.appendingPathComponent(
                "\(cleaned).\(ext)")
            let staging = Self.directory.appendingPathComponent(
                ".rename-\(UUID().uuidString).tmp")
            do {
                try FileManager.default.moveItem(
                    at: track.url, to: staging)
                try FileManager.default.moveItem(
                    at: staging, to: dest)
            } catch {
                if !FileManager.default.fileExists(
                    atPath: track.url.path),
                   FileManager.default.fileExists(
                    atPath: staging.path) {
                    try? FileManager.default.moveItem(
                        at: staging, to: track.url)
                }
                errorMessage = "重命名失败，文件保留原名"
                return nil
            }
        } else {
            dest = Self.uniqueDestination(
                in: Self.directory, name: "\(cleaned).\(ext)")
            do {
                try FileManager.default.moveItem(
                    at: track.url, to: dest)
            } catch {
                errorMessage = "重命名失败，文件保留原名"
                return nil
            }
        }
        errorMessage = nil
        let newID = dest.lastPathComponent
        if track.id != newID {
            let defaults = UserDefaults.standard
            let oldMixerKey = "mixerPerTrackV1.\(track.id)"
            let newMixerKey = "mixerPerTrackV1.\(newID)"
            if let mixerData = defaults.data(forKey: oldMixerKey) {
                defaults.removeObject(forKey: oldMixerKey)
                if defaults.object(forKey: newMixerKey) == nil {
                    defaults.set(mixerData, forKey: newMixerKey)
                }
            }
        }
        // 文件真改名后清除旧别名，避免列表/播放页仍显示旧名
        aliases.removeValue(forKey: track.id)
        migrateMemory(from: track.id, to: newID)
        // P5 共用收尾：歌单引用迁移收进 renameFile，
        // 两处重命名 UI（一处迁一处漏）从此同口径；
        // 已迁的调用方再调 migrateTrackID 是空操作。
        UI2PlaylistStore.shared.migrateTrackID(
            from: track.id, to: newID)
        // 每轨音色与编辑草稿同为 id 引用：不迁则
        // 改名丢音色/丢草稿，旧草稿还会被同名新曲
        // 串认（安卓 migrateReferences 口径）。
        ChannelTimbreStore.migrate(
            from: track.id, to: newID)
        EditorDraftFiles.migrate(
            from: track.id, to: newID)
        cache.removeValue(forKey: track.id)
        reloadSync()
        let renamed = self.track(id: dest.lastPathComponent)
        if let renamed, renamed.id != track.id {
            NotificationCenter.default.post(
                name: .coreLibraryTrackRenamed, object: nil,
                userInfo: ["oldID": track.id,
                           "newTrack": renamed])
        }
        return renamed
    }

    // MARK: 收藏 / 最近 / 断点

    func toggleFavorite(_ track: CoreTrack) {
        if favorites.contains(track.id) {
            favorites.remove(track.id)
        } else if favorites.count < 1000 {
            favorites.insert(track.id)
        } else {
            errorMessage = "收藏已达上限（1000 首），未添加"
            return
        }
        saveMemory(immediate: true)
    }

    func recordPlayed(_ track: CoreTrack) {
        lastPlayed[track.id] = Date().timeIntervalSince1970
        if lastPlayed.count > 50 {
            lastPlayed = Dictionary(uniqueKeysWithValues:
                lastPlayed.sorted { $0.value > $1.value }
                    .prefix(50).map { ($0.key, $0.value) })
        }
        saveMemory()
    }

    func saveResume(track: CoreTrack, position: Double) {
        if !position.isFinite || position < 3
            || (track.duration > 0
                && position >= track.duration - 3) {
            guard resume[track.id] != nil else { return }
            resume.removeValue(forKey: track.id)
        } else {
            guard resume[track.id] != position else { return }
            resume[track.id] = position
        }
        // 断点 5 秒一存：立即落盘，暂停/杀进程不丢
        // 防抖窗口内的最后位置。
        saveMemory(immediate: true)
    }

    func resumePosition(for track: CoreTrack) -> Double {
        guard let pos = resume[track.id], pos >= 3,
              track.duration <= 0 || pos < track.duration - 3
        else { return 0 }
        return pos
    }

    private func migrateMemory(from oldID: String, to newID: String) {
        guard oldID != newID else { return }
        if favorites.remove(oldID) != nil { favorites.insert(newID) }
        // 目标已有引用不覆盖（安卓 migrateMemory
        // 口径）：目标引用属于占名曲/先到者，覆盖
        // 等于把两首的记忆串成一首。
        if let value = aliases.removeValue(forKey: oldID),
           aliases[newID] == nil {
            aliases[newID] = value
        }
        if let value = lastPlayed.removeValue(forKey: oldID),
           lastPlayed[newID] == nil {
            lastPlayed[newID] = value
        }
        if let value = resume.removeValue(forKey: oldID),
           resume[newID] == nil {
            resume[newID] = value
        }
        saveMemory(immediate: true)
    }

    /// 旧绝对路径 id 按文件名迁移。
    private func migrateLegacyIDs(validIDs: Set<String>) {
        let legacy = Set(favorites)
            .union(lastPlayed.keys).union(resume.keys)
            .union(aliases.keys)
            .filter { $0.contains("/") }
        for old in legacy {
            let name = (old as NSString).lastPathComponent
            if validIDs.contains(name) {
                migrateMemory(from: old, to: name)
            }
        }
    }

    /// 未知 id 7 天宽限后 prune，删前备份。
    private func pruneUnknown(validIDs: Set<String>) {
        let graceKey = "playbackMemoryPruneGrace"
        var grace = CorruptDataBackup.loadSecondsDict(
            key: graceKey, maxValue: 4_102_444_800)
        let now = Date().timeIntervalSince1970
        let unknown = Set(favorites)
            .union(lastPlayed.keys).union(resume.keys)
            .union(aliases.keys)
            .subtracting(validIDs)
        var expired: Set<String> = []
        for id in unknown {
            if let first = grace[id] {
                if now - first > 7 * 24 * 3600 { expired.insert(id) }
            } else {
                grace[id] = now
            }
        }
        grace = grace.filter {
            unknown.contains($0.key) && !expired.contains($0.key)
        }
        CorruptDataBackup.setUnlessBlocked(grace, forKey: graceKey)
        guard !expired.isEmpty else { return }
        defaults.set(
            ["favorites": Array(favorites),
             "lastPlayed": lastPlayed, "resume": resume,
             "aliases": aliases] as [String: Any],
            forKey: "playbackMemoryPruneBackup")
        favorites.subtract(expired)
        for id in expired {
            lastPlayed.removeValue(forKey: id)
            resume.removeValue(forKey: id)
            aliases.removeValue(forKey: id)
        }
        saveMemory(immediate: true)
    }

    private func saveMemory(immediate: Bool = false) {
        saveWork?.cancel()
        let write = { [weak self] in
            guard let self else { return }
            // SEC4：损坏原文备份失败被封锁的键跳过
            // 写入，未确认不覆盖；其余键照常落盘。
            CorruptDataBackup.setUnlessBlocked(
                Array(self.favorites), forKey: "favSongs")
            CorruptDataBackup.setUnlessBlocked(
                self.aliases, forKey: "librarySongAliases")
            CorruptDataBackup.setUnlessBlocked(
                self.lastPlayed, forKey: "lastPlayedSongs")
            CorruptDataBackup.setUnlessBlocked(
                self.resume, forKey: "resumeSongs")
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
}

/// 解析结果 LRU 缓存存储（见 CoreLibrary.parse）：
/// 文件级非隔离 + 锁，后台解析线程安全取用。
private enum CoreParseCache {
    struct Entry {
        var mtime: Date
        var size: Int
        var parsed: CoreParsedMIDI
    }
    /// 条件锁兼作在途解析去重：预取与点播/工坊同时
    /// 解析同一黑 MIDI 时只跑一份，其余等结果入缓存
    /// 后直接取（旧版并发各解析一份，CPU 互抢、
    /// 点播那份反而更慢）。
    static let condition = NSCondition()
    static var entries: [String: Entry] = [:]
    static var order: [String] = []
    static var inFlight: Set<String> = []

    /// 入缓存（超 60 万 notes+events 不入，防常驻内存）。
    /// 调用方不持锁。
    static func store(key: String, mtime: Date, size: Int,
                      parsed: CoreParsedMIDI) {
        guard parsed.notes.count + parsed.events.count
            <= 600_000 else { return }
        condition.lock()
        entries[key] = Entry(mtime: mtime, size: size,
                             parsed: parsed)
        order.removeAll { $0 == key }
        order.append(key)
        while order.count > 3 {
            entries.removeValue(forKey: order.removeFirst())
        }
        condition.unlock()
    }
}

/// 并发导入占用登记（数据止血）：目标路径占名 +
/// 内容哈希在途去重。导入 worker 可多线程并发
/// （分享导入/批量导入/设置导入同时触发），旧版
/// 选名与落盘之间无锁，同名互覆盖、同内容双份。
private enum ImportClaims {
    // 递归锁：claimDestination 持锁选名时
    // uniqueDestination 内还会查 isClaimed。
    static let lock = NSRecursiveLock()
    static var claimedPaths: Set<String> = []

    static func isClaimed(_ path: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return claimedPaths.contains(path)
    }

    private static let condition = NSCondition()
    private static var inFlightHashes: Set<String> = []
    /// 已落盘登记带 mtime+大小：文件被删/改名后
    /// 同路径被另一首占时登记失效，不误判重复。
    private static var completedHashes:
        [String: (track: CoreTrack, mtime: Date, size: Int)] = [:]

    /// 占哈希导入权或等在途导入完成：返回已落盘的
    /// 同内容曲目（调用方按重复处理），或 nil 表示
    /// 本线程已占用、须在结束时 endHash。已完成
    /// 登记的曲目文件若已被删，登记作废重新导入。
    static func claimOrWait(hash: String) -> CoreTrack? {
        condition.lock()
        defer { condition.unlock() }
        while true {
            if let landed = completedHashes[hash] {
                let values = try? landed.track.url
                    .resourceValues(forKeys: [
                        .contentModificationDateKey,
                        .fileSizeKey])
                if values?.contentModificationDate
                    == landed.mtime,
                   values?.fileSize == landed.size {
                    return landed.track
                }
                completedHashes.removeValue(forKey: hash)
            }
            if !inFlightHashes.contains(hash) {
                inFlightHashes.insert(hash)
                return nil
            }
            // 分段等待防错过广播；在途方 defer 必
            // endHash 并广播。
            _ = condition.wait(
                until: Date().addingTimeInterval(30))
        }
    }

    static func completeHash(_ hash: String,
                             track: CoreTrack) {
        condition.lock()
        if completedHashes.count > 256 {
            completedHashes.removeAll()
        }
        let values = try? track.url.resourceValues(
            forKeys: [.contentModificationDateKey,
                      .fileSizeKey])
        completedHashes[hash] = (
            track: track,
            mtime: values?.contentModificationDate
                ?? .distantPast,
            size: values?.fileSize ?? -1)
        condition.unlock()
    }

    static func endHash(_ hash: String) {
        condition.lock()
        inFlightHashes.remove(hash)
        condition.broadcast()
        condition.unlock()
    }
}
