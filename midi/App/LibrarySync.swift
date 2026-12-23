import Foundation
import SwiftUI
import CryptoKit

/// 曲库云同步（无账号方案，双端同协议，安卓见 LibrarySync.kt）。
///
/// 01 协议模型：同步包 JSON，收藏 / 播放列表 / 每轨音色 / 播放记忆。
/// 02 本地状态：墓碑与播放列表只存本文件的状态键，不改现有 Store。
/// 03 导出对账：把 PlaybackMemory / ChannelTimbreStore 现状并入状态。
/// 04 导入合并：逐条「时间戳新者胜」，删除靠墓碑传播，不靠缺席推断。
/// 05 落盘应用：合并结果写回现有 Store（匹配到本地曲目的部分）。
/// 06 Supabase 骨架：可选 REST 同步，无配置（无密钥）绝不启用、不联网。
/// 07 玻璃卡 UI：编号模块、黑白灰玻璃，只回调不自作主张接线。
///
/// 跨端键（关键）：本机 Song.id 是文件名（相对键，容器路径
/// 变化不失效），但同名不同曲在本机仍同 id；同步包一律用
/// 可移植指纹键（与安卓 LibrarySync.kt 逐字一致）：
///  - 曲目 songKey（26.4.6 起）= 内容指纹复合键
///    "v2:<文件 SHA-256 hex>:<字节数>:<时长ms>:<音符数>:<通道数>:<文件名>"；
///    文件不可读/过大/哈希失败时退化为元数据指纹
///    "v2m:<sha256('meta|名|大小|时长|音符|通道')>:<大小>:<时长ms>:<音符>:<通道>:<文件名>"
///    （同结构）。旧纯文件名键导入时唯一同名才迁移、多首歧义
///    拒绝自动应用，绝不落到错曲。
///  - 音色：noteblock / builtin-* 原样（安卓 "builtin" 与 iOS
///    "builtin-generaluser-gs" 互译）；自定义库统一 "file:<文件名>.sf2"
///    （安卓本地 "custom:<文件名>"，iOS 本地为绝对路径）。
/// 本机没有的曲目/音色条目保留在同步状态里（孤儿条目），
/// 之后导入同内容文件再导出/导入即可生效，绝不因缺席被删。

// MARK: - 01 协议模型

enum LibrarySyncProtocol {
    static let schema = "mc-music-workshop/library-sync"
    static let version = 1
    static let maxPackageBytes = 2 * 1024 * 1024
    static let maxEntries = 10_000
    static let maxPlaylists = 1_000
    static let maxPlaylistSongs = 10_000
    static let maxNameChars = 512
    /// 墓碑建议保留期；清掉后旧设备再同步可能复活已删条目。
    static let tombstoneRetentionMs: Int64 = 180 * 24 * 60 * 60 * 1000
}

struct SyncFavorite: Codable, Equatable {
    var songKey: String
    var updatedAtMs: Int64
    var deleted: Bool = false
    var originDeviceId: String = ""
}

struct SyncPlaylist: Codable, Equatable, Identifiable {
    var id: String
    var name: String
    var songKeys: [String]
    var createdAtMs: Int64
    var updatedAtMs: Int64
    var deleted: Bool = false
    var originDeviceId: String = ""
}

struct SyncChannelTimbres: Codable, Equatable {
    var songKey: String
    /// 通道 "0"..."15" -> 可移植音色 id（与 ChannelTimbreStore 同键型）。
    var channels: [String: String]
    var updatedAtMs: Int64
    var deleted: Bool = false
    var originDeviceId: String = ""
}

struct SyncPlayback: Codable, Equatable {
    var songKey: String
    /// 最近播放时刻（毫秒；本地 lastPlayedSongs 存的是秒 Double）。
    var lastPlayedAtMs: Int64 = 0
    /// 断点秒数；0 = 无断点（与 PlaybackMemory 的 <3s 清除规则一致）。
    var resumeSec: Double = 0
    var updatedAtMs: Int64
    var deleted: Bool = false
    var originDeviceId: String = ""
}

struct LibrarySyncPackage: Codable, Equatable {
    var schema: String = LibrarySyncProtocol.schema
    var version: Int = LibrarySyncProtocol.version
    var exportedAtMs: Int64
    var deviceId: String
    var favorites: [SyncFavorite] = []
    var playlists: [SyncPlaylist] = []
    var channelTimbres: [SyncChannelTimbres] = []
    var playback: [SyncPlayback] = []
}

/// 容错解码：缺字段给默认值（与安卓 opt* 行为一致），
/// 旧包/手改包不因少一个可选字段整包被拒；类型错仍抛错。
extension SyncFavorite {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        songKey = try c.decodeIfPresent(String.self, forKey: .songKey) ?? ""
        updatedAtMs = try c.decodeIfPresent(
            Int64.self, forKey: .updatedAtMs) ?? 0
        deleted = try c.decodeIfPresent(Bool.self, forKey: .deleted) ?? false
        originDeviceId = try c.decodeIfPresent(
            String.self, forKey: .originDeviceId) ?? ""
    }
}

extension SyncPlaylist {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        songKeys = try c.decodeIfPresent(
            [String].self, forKey: .songKeys) ?? []
        createdAtMs = try c.decodeIfPresent(
            Int64.self, forKey: .createdAtMs) ?? 0
        updatedAtMs = try c.decodeIfPresent(
            Int64.self, forKey: .updatedAtMs) ?? 0
        deleted = try c.decodeIfPresent(Bool.self, forKey: .deleted) ?? false
        originDeviceId = try c.decodeIfPresent(
            String.self, forKey: .originDeviceId) ?? ""
    }
}

extension SyncChannelTimbres {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        songKey = try c.decodeIfPresent(String.self, forKey: .songKey) ?? ""
        channels = try c.decodeIfPresent(
            [String: String].self, forKey: .channels) ?? [:]
        updatedAtMs = try c.decodeIfPresent(
            Int64.self, forKey: .updatedAtMs) ?? 0
        deleted = try c.decodeIfPresent(Bool.self, forKey: .deleted) ?? false
        originDeviceId = try c.decodeIfPresent(
            String.self, forKey: .originDeviceId) ?? ""
    }
}

extension SyncPlayback {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        songKey = try c.decodeIfPresent(String.self, forKey: .songKey) ?? ""
        lastPlayedAtMs = try c.decodeIfPresent(
            Int64.self, forKey: .lastPlayedAtMs) ?? 0
        resumeSec = try c.decodeIfPresent(
            Double.self, forKey: .resumeSec) ?? 0
        updatedAtMs = try c.decodeIfPresent(
            Int64.self, forKey: .updatedAtMs) ?? 0
        deleted = try c.decodeIfPresent(Bool.self, forKey: .deleted) ?? false
        originDeviceId = try c.decodeIfPresent(
            String.self, forKey: .originDeviceId) ?? ""
    }
}

extension LibrarySyncPackage {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schema = try c.decodeIfPresent(String.self, forKey: .schema) ?? ""
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? -1
        exportedAtMs = try c.decodeIfPresent(
            Int64.self, forKey: .exportedAtMs) ?? 0
        deviceId = try c.decodeIfPresent(String.self, forKey: .deviceId) ?? ""
        favorites = try c.decodeIfPresent(
            [SyncFavorite].self, forKey: .favorites) ?? []
        playlists = try c.decodeIfPresent(
            [SyncPlaylist].self, forKey: .playlists) ?? []
        channelTimbres = try c.decodeIfPresent(
            [SyncChannelTimbres].self, forKey: .channelTimbres) ?? []
        playback = try c.decodeIfPresent(
            [SyncPlayback].self, forKey: .playback) ?? []
    }
}

/// 导入/合并结果报告：UI 必须把未匹配与警告如实给用户看。
struct LibrarySyncReport: Equatable {
    var favoritesApplied = 0
    var playlistsAlive = 0
    var timbresApplied = 0
    var playbackApplied = 0
    /// 未能自动应用到本机曲目的条目标签（文件名+指纹短码；
    /// 含同名歧义/同名异曲冲突，条目已保留，未丢弃）。
    var unmatchedSongKeys: [String] = []
    /// 本机没有对应 sf2 文件的可移植音色 id（条目已保留）。
    var unmatchedTimbreIds: [String] = []
    var warnings: [String] = []
}

enum LibrarySyncError: LocalizedError {
    case message(String)
    /// 云端条件写冲突：pull 后行已被他端改动（version 不符，
    /// 0 行更新）。syncOnce 据此 re-pull 合并重试一次。
    case cloudConflict
    var errorDescription: String? {
        switch self {
        case .message(let text): return text
        case .cloudConflict:
            return "云端同步包已被另一台设备更新（版本冲突）。"
        }
    }
}

// MARK: - 02 可移植键与校验

enum LibrarySyncKeys {
    /// 指纹键中文件名的最大保留长度（仅展示/回退匹配用；
    /// 与安卓同为 UTF-16 code unit 口径，不切断代理对）。
    static let maxNamePartChars = 180

    /// 超过此大小不做内容哈希（防异常大文件拖死导出），退元数据指纹。
    private static let maxHashBytes: Int64 = 128 * 1024 * 1024

    // 内容哈希缓存：路径|大小|mtime -> SHA-256，同进程重复
    // 导出/导入不重读（与安卓 hashCache 同口径）。导出/导入
    // 现由设置页在主线程同步调用，首次仍会读文件算哈希；
    // 调用方应移后台，缓存只免重复读、不免首次读。
    private static let hashCacheLock = NSLock()
    private static var hashCache: [String: String] = [:]

    /// 指纹键解析结果；fingerprint 为内容哈希或元数据哈希。
    struct SongKeyParts {
        let fingerprint: String
        let sizeBytes: Int64
        let durationMs: Int64
        let noteCount: Int
        let channelCount: Int
        let fileName: String
        /// true = 文件不可读时的元数据指纹（v2m），非内容哈希。
        let metaOnly: Bool
    }

    /// 本机 songID（文件名）-> 旧版纯文件名键。
    /// 仅供旧数据兼容/音色文件名提取；新条目一律用 fingerprintKey。
    static func songKey(of songID: String) -> String {
        (songID as NSString).lastPathComponent
            .components(separatedBy: "\\").last ?? songID
    }

    /// 曲目的文件名（指纹键与旧键回退匹配共用口径，与安卓一致）。
    static func fileName(of song: Song) -> String {
        let fromURL = song.url.lastPathComponent
        let raw: String
        if !fromURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            raw = fromURL
        } else if !songKey(of: song.id)
            .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            raw = songKey(of: song.id)
        } else {
            raw = (song.title.trimmingCharacters(
                in: .whitespacesAndNewlines).isEmpty
                ? "unnamed" : song.title) + ".mid"
        }
        return raw.replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "\\", with: "_")
    }

    /// 指纹键/回退匹配共用的文件名截断口径：按 UTF-16
    /// code unit 截 180（安卓 String.take 同口径），尾部
    /// 高代理单独悬空时再丢一格，不切断代理对。
    static func namePart(of song: Song) -> String {
        var units = Array(fileName(of: song).utf16
            .prefix(maxNamePartChars))
        if let last = units.last, (0xD800...0xDBFF).contains(last) {
            units.removeLast()
        }
        return String(decoding: units, as: UTF16.self)
    }

    private static func durationMs(of song: Song) -> Int64 {
        guard song.duration.isFinite, song.duration > 0 else { return 0 }
        // 与安卓 roundToLong 同为四舍五入；钳上限防 Int64 trap
        return Int64(min((song.duration * 1000).rounded(),
                         9.0e18))
    }

    private static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data)
            .map { String(format: "%02x", $0) }.joined()
    }

    private static func fileSize(of url: URL) -> Int64 {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))
            .flatMap { $0.fileSize }
        return max(Int64(size ?? 0), 0)
    }

    /// 流式内容哈希；文件缺失/过大/读失败返回 nil（退元数据指纹）。
    private static func contentHash(of url: URL) -> String? {
        let values = try? url.resourceValues(forKeys: [
            .fileSizeKey, .isRegularFileKey, .contentModificationDateKey])
        let size = Int64(values?.fileSize ?? 0)
        guard values?.isRegularFile == true,
              size > 0, size <= maxHashBytes else { return nil }
        let mtime = values?.contentModificationDate?
            .timeIntervalSince1970 ?? 0
        let cacheKey = "\(url.path)|\(size)|\(mtime)"
        hashCacheLock.lock()
        let cached = hashCache[cacheKey]
        hashCacheLock.unlock()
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
        hashCacheLock.lock()
        if hashCache.count > 4096 { hashCache.removeAll() }
        hashCache[cacheKey] = hash
        hashCacheLock.unlock()
        return hash
    }

    /// 曲目的稳定同步键（内容指纹优先，元数据指纹兜底），
    /// 格式与安卓 fingerprintKey 逐字一致。会读文件算哈希：
    /// 调用方须在后台线程（现设置页主线程调用靠缓存免重读）。
    /// Song.url 恒存在，故无「拿不到文件」入口；文件被删/
    /// 不可读/超 128MB 时自动退 v2m 元数据指纹。
    static func fingerprintKey(of song: Song) -> String {
        let name = namePart(of: song)
        let size = fileSize(of: song.url)
        let durationMs = durationMs(of: song)
        let notes = max(song.noteCount, 0)
        let channels = max(song.channelCount, 0)
        let meta = "\(size):\(durationMs):\(notes):\(channels):\(name)"
        if let hash = contentHash(of: song.url) {
            return "v2:\(hash):\(meta)"
        }
        let metaHash = sha256Hex(Data(
            "meta|\(name)|\(size)|\(durationMs)|\(notes)|\(channels)"
                .utf8))
        return "v2m:\(metaHash):\(meta)"
    }

    /// 解析指纹键；旧纯文件名键返回 nil。文件名段可含冒号
    /// （split 上限 7 段，与安卓 split(limit=7) 一致）。
    static func parseSongKey(_ key: String) -> SongKeyParts? {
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
              channels <= Int64(Int32.max)
        else { return nil }
        let name = parts[6]
        guard size >= 0, durationMs >= 0, notes >= 0,
              (0...1024).contains(channels),
              isValidLegacyName(name)
        else { return nil }
        return SongKeyParts(
            fingerprint: fingerprint, sizeBytes: size,
            durationMs: durationMs, noteCount: Int(notes),
            channelCount: Int(channels), fileName: name,
            metaOnly: metaOnly)
    }

    static func isFingerprintKey(_ key: String) -> Bool {
        parseSongKey(key) != nil
    }

    private static func isValidLegacyName(_ name: String) -> Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && name.utf16.count <= LibrarySyncProtocol.maxNameChars
            && !name.contains("/") && !name.contains("\\")
            && name != "." && name != ".."
    }

    /// 合法 songKey：指纹键，或旧纯文件名键。
    /// 以 "v2:"/"v2m:" 开头但解析失败的一律拒绝，不降级当
    /// 文件名（防伪造/截断的指纹键被当旧键误匹配）。
    static func isValidSongKey(_ key: String) -> Bool {
        if key.utf16.count > LibrarySyncProtocol.maxNameChars {
            return false
        }
        if key.hasPrefix("v2:") || key.hasPrefix("v2m:") {
            return parseSongKey(key) != nil
        }
        return isValidLegacyName(key)
    }

    /// 报告展示标签：文件名（指纹键附短码，同名异曲可区分）。
    static func displayLabel(of key: String) -> String {
        guard let parts = parseSongKey(key) else { return key }
        return "\(parts.fileName)（指纹 \(parts.fingerprint.prefix(8))）"
    }

    /// 元数据回退匹配判定：文件名已相同的前提下，音符数/
    /// 通道数相等且时长差 ≤1s 才认作同一首（重编码/改
    /// 元数据）。空曲（无音符无通道）额外要求字节数相等，
    /// 防同名空文件串认。与安卓 metaCompatible 一致。
    static func metaCompatible(_ parts: SongKeyParts,
                               song: Song) -> Bool {
        if parts.noteCount != max(song.noteCount, 0) { return false }
        if parts.channelCount != max(song.channelCount, 0) {
            return false
        }
        // 差值防 Int64 溢出 trap（手改包可给天文时长）
        let localMs = durationMs(of: song)
        let diff = parts.durationMs >= localMs
            ? parts.durationMs - localMs : localMs - parts.durationMs
        if diff > 1000 { return false }
        if parts.noteCount == 0 && parts.channelCount == 0 {
            let localSize = fileSize(of: song.url)
            if parts.sizeBytes <= 0 || localSize != parts.sizeBytes {
                return false
            }
        }
        return true
    }

    /// 本机音色 id -> 可移植 id。
    static func portableTimbreID(_ localID: String) -> String {
        if localID == PlayerEngine.noteBlockTimbreID { return localID }
        if localID == "builtin" { return "builtin-generaluser-gs" }
        if localID.hasPrefix("builtin-") { return localID }
        if localID.hasPrefix("custom:") {
            return "file:" + String(localID.dropFirst("custom:".count))
        }
        if localID.hasPrefix("file:") { return localID }
        return "file:" + songKey(of: localID)
    }

    /// 可移植音色 id -> 本机 id；自定义库在本机不存在时返回 nil
    /// （调用方保留条目、不剥除现有指定）。
    /// localFontIDs 为本机 SoundFontStore 现有 id 集合（自定义为路径）。
    static func localTimbreID(_ portableID: String,
                              localFontIDs: Set<String>) -> String? {
        if portableID == PlayerEngine.noteBlockTimbreID { return portableID }
        if portableID == "builtin" { return SoundFontStore.builtinID }
        if portableID.hasPrefix("builtin-") {
            // 未知 builtin-*（未来版本/手改包）本机没有此库：
            // 返回 nil 走未匹配保留，绝不写进每轨音色再被引擎
            // 清洗、随后导出误判清空写墓碑把条目删掉。
            return localFontIDs.contains(portableID) ? portableID : nil
        }
        if portableID.hasPrefix("file:") {
            let fileName = String(portableID.dropFirst("file:".count))
            return localFontIDs.first { songKey(of: $0) == fileName }
        }
        return nil
    }

    static func isValidTimbreID(_ id: String) -> Bool {
        guard !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              id.utf16.count <= LibrarySyncProtocol.maxNameChars
        else { return false }
        if id == PlayerEngine.noteBlockTimbreID { return true }
        if id.hasPrefix("builtin-") {
            let suffix = String(id.dropFirst("builtin-".count))
            return !suffix.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && !suffix.contains("/") && !suffix.contains("\\")
        }
        if id.hasPrefix("file:") {
            return isValidLegacyName(
                String(id.dropFirst("file:".count)))
        }
        return false
    }
}

// MARK: - 03 编解码（Codable；双端字段逐字一致）

enum LibrarySyncCodec {

    static func encode(_ pkg: LibrarySyncPackage) throws -> String {
        var sorted = pkg
        sorted.favorites.sort { $0.songKey < $1.songKey }
        sorted.playlists.sort { $0.id < $1.id }
        sorted.channelTimbres.sort { $0.songKey < $1.songKey }
        sorted.playback.sort { $0.songKey < $1.songKey }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(sorted)
        // 编码即查 2 MB 上限（6d P1-4）：超限当场报错，
        // 不产出自己 decode 不回、云端存了也拉不回的包。
        guard data.count <= LibrarySyncProtocol.maxPackageBytes else {
            throw LibrarySyncError.message(
                "同步包超过 2 MB 上限（\(data.count) 字节），"
                    + "已拒绝导出/保存。请清理过期条目后重试。")
        }
        return String(decoding: data, as: UTF8.self)
    }

    /// 重复键确定性去重（6d P1-5）：同键多条按全序决胜——
    /// updatedAtMs 大者 > 墓碑 > originDeviceId 大者 >
    /// 内容规范串大者——与数组顺序无关，双端必收敛。
    /// （merge 的 pick 同序；内容串只作最后决胜。）
    static func dedupeFavorites(
        _ entries: [SyncFavorite]) -> [SyncFavorite] {
        dedupe(entries, key: \.songKey,
               updatedAt: \.updatedAtMs, deleted: \.deleted,
               origin: \.originDeviceId) { "\($0.songKey)|\($0.deleted)" }
    }

    static func dedupePlaylists(
        _ entries: [SyncPlaylist]) -> [SyncPlaylist] {
        dedupe(entries, key: \.id,
               updatedAt: \.updatedAtMs, deleted: \.deleted,
               origin: \.originDeviceId) {
            "\($0.name)|\($0.createdAtMs)|"
                + $0.songKeys.joined(separator: ",")
        }
    }

    static func dedupeTimbres(
        _ entries: [SyncChannelTimbres]) -> [SyncChannelTimbres] {
        dedupe(entries, key: \.songKey,
               updatedAt: \.updatedAtMs, deleted: \.deleted,
               origin: \.originDeviceId) { entry in
            entry.channels.keys.sorted()
                .map { "\($0)=\(entry.channels[$0] ?? "")" }
                .joined(separator: ",")
        }
    }

    static func dedupePlayback(
        _ entries: [SyncPlayback]) -> [SyncPlayback] {
        dedupe(entries, key: \.songKey,
               updatedAt: \.updatedAtMs, deleted: \.deleted,
               origin: \.originDeviceId) {
            "\($0.lastPlayedAtMs)|\($0.resumeSec)"
        }
    }

    private static func dedupe<T>(
        _ entries: [T],
        key: (T) -> String,
        updatedAt: (T) -> Int64,
        deleted: (T) -> Bool,
        origin: (T) -> String,
        content: (T) -> String
    ) -> [T] {
        var best: [String: T] = [:]
        for entry in entries {
            let k = key(entry)
            guard let current = best[k] else {
                best[k] = entry
                continue
            }
            let wins: Bool
            if updatedAt(entry) != updatedAt(current) {
                wins = updatedAt(entry) > updatedAt(current)
            } else if deleted(entry) != deleted(current) {
                wins = deleted(entry)
            } else if origin(entry) != origin(current) {
                wins = origin(entry) > origin(current)
            } else {
                wins = content(entry) > content(current)
            }
            if wins { best[k] = entry }
        }
        return best.values.sorted { key($0) < key($1) }
    }

    /// 解析并清洗外部同步包：schema/版本不对、超大小直接拒绝；
    /// 单条坏数据跳过（不整包陪葬）；未来时间戳钳到 now+5 分钟，
    /// 防某台设备时钟跑飞后靠未来时间戳永久压过所有合并。
    static func decode(_ text: String,
                       nowMs: Int64 = LibrarySyncClock.nowMs())
        throws -> LibrarySyncPackage {
        guard text.utf8.count <= LibrarySyncProtocol.maxPackageBytes else {
            throw LibrarySyncError.message("同步包超过 2 MB 上限，已拒绝导入。")
        }
        let raw: LibrarySyncPackage
        do {
            raw = try JSONDecoder().decode(
                LibrarySyncPackage.self, from: Data(text.utf8))
        } catch {
            throw LibrarySyncError.message("同步包不是有效的 JSON，或字段类型不对。")
        }
        guard raw.schema == LibrarySyncProtocol.schema else {
            throw LibrarySyncError.message("这不是 MC 音乐工坊的曲库同步包。")
        }
        guard raw.version == LibrarySyncProtocol.version else {
            throw LibrarySyncError.message(
                "同步包版本 v\(raw.version) 不受支持（本机支持 "
                    + "v\(LibrarySyncProtocol.version)），请升级 App。")
        }
        func clampTs(_ value: Int64) -> Int64 {
            min(max(value, 0), nowMs + 5 * 60 * 1000)
        }
        func clip(_ value: String) -> String {
            String(value.prefix(LibrarySyncProtocol.maxNameChars))
        }
        var pkg = LibrarySyncPackage(
            exportedAtMs: clampTs(raw.exportedAtMs),
            deviceId: clip(raw.deviceId))
        pkg.favorites = dedupeFavorites(Array(raw.favorites
            .prefix(LibrarySyncProtocol.maxEntries)
            .filter { LibrarySyncKeys.isValidSongKey($0.songKey) }
            .map {
                SyncFavorite(songKey: $0.songKey,
                             updatedAtMs: clampTs($0.updatedAtMs),
                             deleted: $0.deleted,
                             originDeviceId: clip($0.originDeviceId))
            }))
        pkg.playlists = dedupePlaylists(Array(raw.playlists
            .prefix(LibrarySyncProtocol.maxPlaylists)
            .filter {
                !$0.id.isEmpty
                    && $0.id.count <= LibrarySyncProtocol.maxNameChars
            }
            .map { entry in
                var seen = Set<String>()
                let keys = entry.songKeys
                    .prefix(LibrarySyncProtocol.maxPlaylistSongs)
                    .filter {
                        LibrarySyncKeys.isValidSongKey($0)
                            && seen.insert($0).inserted
                    }
                return SyncPlaylist(
                    id: entry.id,
                    name: clip(entry.name.isEmpty ? "未命名列表" : entry.name),
                    songKeys: keys,
                    createdAtMs: clampTs(entry.createdAtMs),
                    updatedAtMs: clampTs(entry.updatedAtMs),
                    deleted: entry.deleted,
                    originDeviceId: clip(entry.originDeviceId))
            }))
        pkg.channelTimbres = dedupeTimbres(Array(raw.channelTimbres
            .prefix(LibrarySyncProtocol.maxEntries)
            .filter { LibrarySyncKeys.isValidSongKey($0.songKey) }
            .compactMap { entry -> SyncChannelTimbres? in
                // 通道键规范化 "01"->"1"（6d P1-6）：按
                // (通道号, 音色 id) 排序后首个胜，确定性
                // 不依赖字典迭代顺序。
                var channels: [String: String] = [:]
                let pairs = entry.channels
                    .compactMap { pair -> (Int, String)? in
                        guard let channel = Int(pair.key),
                              (0...15).contains(channel),
                              LibrarySyncKeys.isValidTimbreID(pair.value)
                        else { return nil }
                        return (channel, pair.value)
                    }
                    .sorted { ($0.0, $0.1) < ($1.0, $1.1) }
                for (channel, timbreID) in pairs
                where channels["\(channel)"] == nil {
                    channels["\(channel)"] = timbreID
                }
                // 非墓碑空 channels 拒绝（6d P1-6）：正常导出
                // 永不产生，留着会在 apply 时清掉本地指定。
                if !entry.deleted && channels.isEmpty { return nil }
                return SyncChannelTimbres(
                    songKey: entry.songKey,
                    channels: channels,
                    updatedAtMs: clampTs(entry.updatedAtMs),
                    deleted: entry.deleted,
                    originDeviceId: clip(entry.originDeviceId))
            }))
        pkg.playback = dedupePlayback(Array(raw.playback
            .prefix(LibrarySyncProtocol.maxEntries)
            .filter { LibrarySyncKeys.isValidSongKey($0.songKey) }
            .map {
                SyncPlayback(
                    songKey: $0.songKey,
                    lastPlayedAtMs: clampTs($0.lastPlayedAtMs),
                    // 上限 30 天：防手改包 1e308 断点污染本地记忆
                    resumeSec: ($0.resumeSec.isFinite && $0.resumeSec >= 3)
                        ? min($0.resumeSec, 30 * 24 * 3600) : 0,
                    updatedAtMs: clampTs($0.updatedAtMs),
                    deleted: $0.deleted,
                    originDeviceId: clip($0.originDeviceId))
            }))
        return pkg
    }
}

enum LibrarySyncClock {
    static func nowMs() -> Int64 {
        Int64(Date().timeIntervalSince1970 * 1000)
    }
}

// MARK: - 04 合并策略（纯函数，双端逐条一致；可单测）

enum LibrarySyncMerge {

    /// 胜负判定：updatedAtMs 大者胜；同刻墓碑胜存活（删除不被
    /// 同刻的旧快照复活）；再同则 originDeviceId 字典序大者胜，
    /// 保证双端对同一对条目得出同一结论（收敛）。
    private static func pick<T>(
        local: T?,
        remote: T,
        updatedAt: (T) -> Int64,
        deleted: (T) -> Bool,
        origin: (T) -> String
    ) -> T {
        guard let local else { return remote }
        if updatedAt(remote) != updatedAt(local) {
            return updatedAt(remote) > updatedAt(local) ? remote : local
        }
        if deleted(remote) != deleted(local) {
            return deleted(remote) ? remote : local
        }
        return origin(remote) > origin(local) ? remote : local
    }

    /// 逐键合并两个同步包（本地状态包 + 远端包），结果可直接落盘。
    static func merge(local: LibrarySyncPackage,
                      remote: LibrarySyncPackage) -> LibrarySyncPackage {
        var favorites = Dictionary(
            LibrarySyncCodec.dedupeFavorites(local.favorites)
                .map { ($0.songKey, $0) },
            uniquingKeysWith: { first, _ in first })
        for entry in LibrarySyncCodec.dedupeFavorites(
            remote.favorites) {
            favorites[entry.songKey] = pick(
                local: favorites[entry.songKey], remote: entry,
                updatedAt: \.updatedAtMs, deleted: \.deleted,
                origin: \.originDeviceId)
        }
        var playlists = Dictionary(
            LibrarySyncCodec.dedupePlaylists(local.playlists)
                .map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first })
        for entry in LibrarySyncCodec.dedupePlaylists(
            remote.playlists) {
            playlists[entry.id] = pick(
                local: playlists[entry.id], remote: entry,
                updatedAt: \.updatedAtMs, deleted: \.deleted,
                origin: \.originDeviceId)
        }
        var timbres = Dictionary(
            LibrarySyncCodec.dedupeTimbres(local.channelTimbres)
                .map { ($0.songKey, $0) },
            uniquingKeysWith: { first, _ in first })
        for entry in LibrarySyncCodec.dedupeTimbres(
            remote.channelTimbres) {
            timbres[entry.songKey] = pick(
                local: timbres[entry.songKey], remote: entry,
                updatedAt: \.updatedAtMs, deleted: \.deleted,
                origin: \.originDeviceId)
        }
        var playback = Dictionary(
            LibrarySyncCodec.dedupePlayback(local.playback)
                .map { ($0.songKey, $0) },
            uniquingKeysWith: { first, _ in first })
        for entry in LibrarySyncCodec.dedupePlayback(
            remote.playback) {
            playback[entry.songKey] = pick(
                local: playback[entry.songKey], remote: entry,
                updatedAt: \.updatedAtMs, deleted: \.deleted,
                origin: \.originDeviceId)
        }
        return LibrarySyncPackage(
            exportedAtMs: max(local.exportedAtMs, remote.exportedAtMs),
            deviceId: local.deviceId,
            favorites: favorites.values.sorted { $0.songKey < $1.songKey },
            playlists: playlists.values.sorted { $0.id < $1.id },
            channelTimbres: timbres.values.sorted { $0.songKey < $1.songKey },
            playback: playback.values.sorted { $0.songKey < $1.songKey })
    }

    /// 清理过期墓碑（默认不自动调用；清后旧设备可能复活已删条目）。
    static func pruneTombstones(_ pkg: LibrarySyncPackage,
                                beforeMs: Int64) -> LibrarySyncPackage {
        var result = pkg
        result.favorites = pkg.favorites.filter {
            !$0.deleted || $0.updatedAtMs >= beforeMs
        }
        result.playlists = pkg.playlists.filter {
            !$0.deleted || $0.updatedAtMs >= beforeMs
        }
        result.channelTimbres = pkg.channelTimbres.filter {
            !$0.deleted || $0.updatedAtMs >= beforeMs
        }
        result.playback = pkg.playback.filter {
            !$0.deleted || $0.updatedAtMs >= beforeMs
        }
        return result
    }
}

// MARK: - 05 本地同步状态 + 导出对账 + 导入应用

/// 同步状态唯一读写方。状态键与现有 Store 分开：
///  - 状态包（墓碑/播放列表/孤儿条目）：librarySyncStateV1
///  - 设备 id：librarySyncDeviceId（随机 UUID，非账号）
/// 现有收藏/断点/每轨音色仍以 PlaybackMemory / ChannelTimbreStore 为准，
/// 本对象只在导出时对账、导入时回写，不双写同一键。
@MainActor
enum LibrarySyncStore {
    private static let stateKey = "librarySyncStateV1"
    private static let deviceKey = "librarySyncDeviceId"
    /// 已应用标记（只存本机、不进同步包）：区分「孤儿条目从未
    /// 应用到本机」与「已应用后用户本地取消/清空」。前者导出
    /// 对账绝不能误判删除写墓碑（同名曲后导入时条目要能生效），
    /// 后者才靠墓碑传播删除。标记 = 类型|songKey|updatedAtMs。
    private static let appliedKey = "librarySyncAppliedV1"
    /// 损坏闸门（6d P0-3，持久标记）：loadState 解码失败即
    /// 置位。闸门下 exportPackage/importPackage/syncOnce 与
    /// 一切状态写入全拒并报错——绝不让损坏后的空包导出/
    /// 回推扩散覆盖云端与他端。只能 recoverFromBackup()
    /// 从 .bak 恢复或 confirmResetCorruptState() 确认重置
    /// 后解除；重启不自动解除。
    private static let corruptGateKey = "librarySyncStateCorruptV1"

    static var isCorruptGateActive: Bool {
        UserDefaults.standard.bool(forKey: corruptGateKey)
    }

    private static func requireNoCorruptGate() throws {
        if isCorruptGateActive {
            throw LibrarySyncError.message(
                "本机同步状态已损坏（原文已备份），为防空状态"
                    + "覆盖另一台设备，导出/导入/云同步已暂停。"
                    + "请在设置「文件与存储」从备份恢复或确认重置。")
        }
    }

    /// 从 .bak 恢复：依次试 `<stateKey>.bak` 与带时间戳的
    /// 备份键，首个能解码的写回状态并解除闸门；全失败
    /// 抛错且闸门保持（只能确认重置）。
    static func recoverFromBackup() throws {
        let defaults = UserDefaults.standard
        let candidates = defaults.dictionaryRepresentation().keys
            .filter { $0 == "\(stateKey).bak"
                || $0.hasPrefix("\(stateKey).bak.") }
            .sorted()
        for key in candidates {
            guard let data = defaults.data(forKey: key),
                  let pkg = try? LibrarySyncCodec.decode(
                      String(decoding: data, as: UTF8.self))
            else { continue }
            defaults.set(data, forKey: stateKey)
            defaults.removeObject(forKey: corruptGateKey)
            _ = pkg
            return
        }
        throw LibrarySyncError.message(
            "没有可用的同步状态备份（备份也已损坏或不存在），"
                + "只能确认重置。")
    }

    /// 确认重置：先备份现状态原文，再清状态/已应用标记并
    /// 解除闸门。丢本机播放列表与墓碑（收藏/音色/断点在
    /// 各自 Store 里，不受影响，导出对账会重新生成）。
    static func confirmResetCorruptState() throws {
        let defaults = UserDefaults.standard
        if let data = defaults.data(forKey: stateKey), !data.isEmpty {
            CorruptDataBackup.backup(key: stateKey, data: data)
        }
        defaults.removeObject(forKey: stateKey)
        defaults.removeObject(forKey: appliedKey)
        defaults.removeObject(forKey: corruptGateKey)
    }

    private static func appliedMarker(_ kind: String, _ songKey: String,
                                      _ updatedAtMs: Int64) -> String {
        "\(kind)|\(songKey)|\(updatedAtMs)"
    }

    private static func loadApplied() -> Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: appliedKey) ?? [])
    }

    /// 落盘并按当前包条目修剪，标记不无限增长。
    private static func saveApplied(_ markers: Set<String>,
                                    pkg: LibrarySyncPackage) {
        var valid = Set<String>()
        for entry in pkg.favorites {
            valid.insert(appliedMarker("fav", entry.songKey,
                                       entry.updatedAtMs))
        }
        for entry in pkg.channelTimbres {
            valid.insert(appliedMarker("tim", entry.songKey,
                                       entry.updatedAtMs))
        }
        UserDefaults.standard.set(
            Array(markers.intersection(valid)).sorted(),
            forKey: appliedKey)
    }

    static func deviceId() -> String {
        if let existing = UserDefaults.standard.string(forKey: deviceKey) {
            return existing
        }
        let id = UUID().uuidString
        UserDefaults.standard.set(id, forKey: deviceKey)
        return id
    }

    static func loadState() -> LibrarySyncPackage {
        guard let data = UserDefaults.standard.data(forKey: stateKey),
              !data.isEmpty else {
            return LibrarySyncPackage(exportedAtMs: 0, deviceId: deviceId())
        }
        do {
            var pkg = try LibrarySyncCodec.decode(
                String(decoding: data, as: UTF8.self))
            pkg.deviceId = deviceId()
            return pkg
        } catch {
            // 状态损坏：备份 .bak + 置持久闸门再回空状态。
            // 空状态只供只读展示，导出/导入/回推全被闸门拦
            // （见 corruptGateKey），不扩散覆盖他端。
            CorruptDataBackup.backup(key: stateKey, data: data)
            UserDefaults.standard.set(true, forKey: corruptGateKey)
            return LibrarySyncPackage(exportedAtMs: 0, deviceId: deviceId())
        }
    }

    /// 落盘失败必须抛错（6d P0-3）：编码失败/超 2 MB/闸门
    /// 中一律 throw，调用方中止后续应用，不假装已保存。
    static func saveState(_ pkg: LibrarySyncPackage) throws {
        try requireNoCorruptGate()
        let text = try LibrarySyncCodec.encode(pkg)
        UserDefaults.standard.set(Data(text.utf8), forKey: stateKey)
    }

    // -- 本机曲目索引与键消歧（与安卓 SongIndex 逐项一致） --

    private enum ResolutionKind {
        case matched, fallback, ambiguous, nameConflict, unmatched
    }

    private struct Resolution {
        let kind: ResolutionKind
        var localIDs: [String] = []
        var canonicalKey: String? = nil
    }

    /// 本机曲库索引：指纹键/指纹哈希/文件名三路查找。
    /// 内容相同的多份拷贝同指纹，条目应用到全部拷贝（同一
    /// 首曲）；元数据指纹或旧文件名键同名多首则歧义，拒绝
    /// 自动应用。构造时逐曲算指纹（读文件，调用方须后台）。
    private struct SongIndex {
        let keyByLocalID: [String: String]
        private let byKey: [String: [Song]]
        private let byFingerprint: [String: [Song]]
        private let byExactName: [String: [Song]]
        private let byNamePart: [String: [Song]]

        init(songs: [Song]) {
            var keys: [String: String] = [:]
            for song in songs {
                keys[song.id] = LibrarySyncKeys.fingerprintKey(of: song)
            }
            keyByLocalID = keys
            byKey = Dictionary(grouping: songs) { keys[$0.id] ?? "" }
            byFingerprint = Dictionary(grouping: songs) {
                LibrarySyncKeys.parseSongKey(keys[$0.id] ?? "")?
                    .fingerprint ?? ""
            }
            byExactName = Dictionary(grouping: songs) {
                LibrarySyncKeys.fileName(of: $0)
            }
            byNamePart = Dictionary(grouping: songs) {
                LibrarySyncKeys.namePart(of: $0)
            }
        }

        /// iOS Song.id=文件名，同名拷贝同 id，去重防重复应用。
        private static func uniqueIDs(_ songs: [Song]) -> [String] {
            var seen = Set<String>()
            return songs.map(\.id).filter { seen.insert($0).inserted }
        }

        func resolve(_ key: String) -> Resolution {
            guard let parts = LibrarySyncKeys.parseSongKey(key) else {
                // 旧纯文件名键：同名恰一首才迁移+应用，多首拒绝
                let candidates = byExactName[key] ?? []
                switch candidates.count {
                case 1:
                    return Resolution(
                        kind: .matched,
                        localIDs: [candidates[0].id],
                        canonicalKey: keyByLocalID[candidates[0].id])
                case 2...:
                    return Resolution(kind: .ambiguous)
                default:
                    return Resolution(kind: .unmatched)
                }
            }
            let exact = byKey[key] ?? []
            if !exact.isEmpty {
                if parts.metaOnly && exact.count > 1 {
                    return Resolution(kind: .ambiguous)
                }
                return Resolution(kind: .matched,
                                  localIDs: Self.uniqueIDs(exact),
                                  canonicalKey: key)
            }
            // 同内容改名：指纹哈希命中即同一首，键规范化为本机键
            let sameContent = byFingerprint[parts.fingerprint] ?? []
            if !sameContent.isEmpty {
                if parts.metaOnly && sameContent.count > 1 {
                    return Resolution(kind: .ambiguous)
                }
                return Resolution(
                    kind: .matched,
                    localIDs: Self.uniqueIDs(sameContent),
                    canonicalKey: keyByLocalID[sameContent[0].id])
            }
            // 指纹不中：文件名唯一且元数据吻合才回退（重编码场景）
            let nameCandidates = byNamePart[parts.fileName] ?? []
            let metaMatches = nameCandidates.filter {
                LibrarySyncKeys.metaCompatible(parts, song: $0)
            }
            switch metaMatches.count {
            case 1:
                return Resolution(
                    kind: .fallback,
                    localIDs: [metaMatches[0].id],
                    canonicalKey: keyByLocalID[metaMatches[0].id])
            case 2...:
                return Resolution(kind: .ambiguous)
            default:
                return Resolution(
                    kind: nameCandidates.isEmpty
                        ? .unmatched : .nameConflict)
            }
        }
    }

    private struct Canonicalized {
        let pkg: LibrarySyncPackage
        let keyMap: [String: String]
        let warnings: [String]
    }

    /// 把包内可消歧的旧键/回退键迁移为本机指纹键并去重
    /// 合并；歧义/冲突/未匹配条目原样保留（绝不猜、绝不丢）。
    private static func canonicalize(
        _ pkg: LibrarySyncPackage, index: SongIndex
    ) -> Canonicalized {
        var keyMap: [String: String] = [:]
        var warnings: [String] = []
        func mapKey(_ key: String, warnAmbiguous: Bool) -> String {
            let resolution = index.resolve(key)
            switch resolution.kind {
            case .matched, .fallback:
                let canonical = resolution.canonicalKey ?? key
                if canonical != key {
                    keyMap[key] = canonical
                    if resolution.kind == .fallback {
                        warnings.append(
                            "条目按文件名+元数据匹配"
                                + "（内容指纹不同，文件可能被重编码）："
                                + LibrarySyncKeys.displayLabel(of: key))
                    }
                }
                return canonical
            case .ambiguous:
                if warnAmbiguous {
                    warnings.append(
                        "播放列表含同名多首无法消歧的曲目，"
                            + "已保留原键待确认："
                            + LibrarySyncKeys.displayLabel(of: key))
                }
                return key
            case .nameConflict:
                if warnAmbiguous {
                    warnings.append(
                        "播放列表含同名但指纹不同的曲目，"
                            + "未自动关联："
                            + LibrarySyncKeys.displayLabel(of: key))
                }
                return key
            case .unmatched:
                return key
            }
        }
        var transformed = pkg
        transformed.favorites = pkg.favorites.map {
            var entry = $0
            entry.songKey = mapKey($0.songKey, warnAmbiguous: false)
            return entry
        }
        transformed.playlists = pkg.playlists.map { playlist in
            var entry = playlist
            var seen = Set<String>()
            entry.songKeys = playlist.songKeys
                .map { mapKey($0, warnAmbiguous: true) }
                .filter { seen.insert($0).inserted }
            return entry
        }
        transformed.channelTimbres = pkg.channelTimbres.map {
            var entry = $0
            entry.songKey = mapKey($0.songKey, warnAmbiguous: false)
            return entry
        }
        transformed.playback = pkg.playback.map {
            var entry = $0
            entry.songKey = mapKey($0.songKey, warnAmbiguous: false)
            return entry
        }
        // 迁移后可能与既有指纹条目撞键：按合并规则收敛去重
        let deduped = LibrarySyncMerge.merge(
            local: LibrarySyncPackage(
                exportedAtMs: transformed.exportedAtMs,
                deviceId: transformed.deviceId),
            remote: transformed)
        var seenWarnings = Set<String>()
        return Canonicalized(
            pkg: deduped, keyMap: keyMap,
            warnings: warnings.filter {
                seenWarnings.insert($0).inserted
            })
    }

    /// 键迁移后把已应用标记一并翻译，免得删除传播断链。
    private static func translateApplied(
        _ applied: Set<String>,
        original: LibrarySyncPackage,
        keyMap: [String: String]
    ) -> Set<String> {
        var result = applied
        guard !keyMap.isEmpty else { return result }
        func translate(_ kind: String, _ key: String, _ ts: Int64) {
            guard let newKey = keyMap[key],
                  applied.contains(appliedMarker(kind, key, ts))
            else { return }
            result.insert(appliedMarker(kind, newKey, ts))
        }
        for entry in original.favorites {
            translate("fav", entry.songKey, entry.updatedAtMs)
        }
        for entry in original.channelTimbres {
            translate("tim", entry.songKey, entry.updatedAtMs)
        }
        return result
    }

    // -- 播放列表 CRUD（现有模型无播放列表，列表只活在同步状态里） --

    static func playlists() -> [SyncPlaylist] {
        loadState().playlists
            .filter { !$0.deleted }
            .sorted { $0.createdAtMs < $1.createdAtMs }
    }

    @discardableResult
    static func upsertPlaylist(id: String?,
                               name: String,
                               songKeys: [String]) throws -> SyncPlaylist {
        try requireNoCorruptGate()
        let now = LibrarySyncClock.nowMs()
        var state = loadState()
        let existing = state.playlists.first { $0.id == id }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        var seen = Set<String>()
        let entry = SyncPlaylist(
            id: existing?.id ?? UUID().uuidString,
            name: String((trimmed.isEmpty ? "未命名列表" : trimmed)
                .prefix(LibrarySyncProtocol.maxNameChars)),
            songKeys: songKeys.filter {
                LibrarySyncKeys.isValidSongKey($0) && seen.insert($0).inserted
            },
            createdAtMs: existing?.createdAtMs ?? now,
            updatedAtMs: now,
            deleted: false,
            originDeviceId: deviceId())
        state.playlists.removeAll { $0.id == entry.id }
        state.playlists.append(entry)
        try saveState(state)
        return entry
    }

    /// 删列表 = 写墓碑（不是抹掉），否则另一台设备会把它同步回来。
    static func deletePlaylist(id: String) throws {
        try requireNoCorruptGate()
        var state = loadState()
        guard var entry = state.playlists.first(where: { $0.id == id })
        else { return }
        entry.songKeys = []
        entry.updatedAtMs = LibrarySyncClock.nowMs()
        entry.deleted = true
        entry.originDeviceId = deviceId()
        state.playlists.removeAll { $0.id == id }
        state.playlists.append(entry)
        try saveState(state)
    }

    /// 显式记录收藏变化（UI 接线后调用，时间戳才准；未接线时靠导出对账）。
    /// songKey 须为指纹键（见 LibrarySyncKeys.fingerprintKey）；
    /// 拿得到 Song 时优先用下方重载生成，免传旧文件名键。
    static func markFavorite(song: Song, favorite: Bool) throws {
        try markFavorite(
            songKey: LibrarySyncKeys.fingerprintKey(of: song),
            favorite: favorite)
    }

    static func markFavorite(songKey: String, favorite: Bool) throws {
        try requireNoCorruptGate()
        guard LibrarySyncKeys.isValidSongKey(songKey) else { return }
        var state = loadState()
        let now = LibrarySyncClock.nowMs()
        state.favorites.removeAll { $0.songKey == songKey }
        state.favorites.append(SyncFavorite(
            songKey: songKey,
            updatedAtMs: now,
            deleted: !favorite,
            originDeviceId: deviceId()))
        try saveState(state)
        var applied = loadApplied()
        applied.insert(appliedMarker("fav", songKey, now))
        saveApplied(applied, pkg: state)
    }

    /// 导出：先与现有 Store 对账再编码。
    /// 对账规则（防误判删除）：只有「本机曲库里有这首歌」时，
    /// 缺席才算取消收藏/清空音色并写墓碑；孤儿/歧义条目原样保留。
    /// songs 为本机曲库快照（LibraryStore.songs）；算指纹键
    /// 读文件，调用方须后台（现设置页主线程调用靠哈希缓存）。
    static func exportPackage(songs: [Song]) throws
        -> LibrarySyncPackage {
        try requireNoCorruptGate()
        let now = LibrarySyncClock.nowMs()
        let device = deviceId()
        let index = SongIndex(songs: songs)
        let rawState = loadState()
        let canonical = canonicalize(rawState, index: index)
        let state = canonical.pkg
        let knownKeys = Set(index.keyByLocalID.values)
        let keyByLocalID = index.keyByLocalID

        var applied = translateApplied(
            loadApplied(), original: rawState,
            keyMap: canonical.keyMap)
        // 收藏对账
        let localFavKeys = Set(PlaybackMemory.shared.favorites
            .compactMap { keyByLocalID[$0] })
        var favorites = Dictionary(
            state.favorites.map { ($0.songKey, $0) },
            uniquingKeysWith: { first, _ in first })
        for key in localFavKeys {
            if favorites[key] == nil || favorites[key]?.deleted == true {
                favorites[key] = SyncFavorite(
                    songKey: key, updatedAtMs: now,
                    deleted: false, originDeviceId: device)
            }
            if let entry = favorites[key] {
                applied.insert(appliedMarker(
                    "fav", key, entry.updatedAtMs))
            }
        }
        // 只有已应用过的收藏在本地缺席才算取消收藏写墓碑；
        // 从未应用的孤儿条目（同名曲刚导入、还没再导入同步包）
        // 原样保留，绝不靠导出把远端收藏删掉。
        for (key, entry) in favorites
        where !entry.deleted && knownKeys.contains(key)
            && !localFavKeys.contains(key)
            && applied.contains(appliedMarker(
                "fav", key, entry.updatedAtMs)) {
            var tombstone = entry
            tombstone.updatedAtMs = now
            tombstone.deleted = true
            tombstone.originDeviceId = device
            favorites[key] = tombstone
        }

        // 每轨音色对账（直读 channelTimbresV1 全量，与 Stores 同键）
        let localTimbres = loadAllChannelTimbres(keyByLocalID: keyByLocalID)
        var timbres = Dictionary(
            state.channelTimbres.map { ($0.songKey, $0) },
            uniquingKeysWith: { first, _ in first })
        for (key, channels) in localTimbres {
            let existing = timbres[key]
            // 未完全应用的条目（部分通道音色本机缺失，只应用了
            // 子集）：本地子集与条目一致时保留完整条目，缺失
            // 通道等音色补齐后再导入生效，不被子集覆盖丢失。
            let isUnappliedSubset = existing != nil
                && existing?.deleted == false
                && !applied.contains(appliedMarker(
                    "tim", key, existing?.updatedAtMs ?? -1))
                && channels.allSatisfy {
                    existing?.channels[$0.key] == $0.value
                }
            if isUnappliedSubset {
                continue
            }
            if existing == nil || existing?.deleted == true
                || existing?.channels != channels {
                timbres[key] = SyncChannelTimbres(
                    songKey: key, channels: channels,
                    updatedAtMs: now, deleted: false,
                    originDeviceId: device)
            }
            if let entry = timbres[key] {
                applied.insert(appliedMarker(
                    "tim", key, entry.updatedAtMs))
            }
        }
        for (key, entry) in timbres
        where !entry.deleted && knownKeys.contains(key)
            && localTimbres[key] == nil
            && applied.contains(appliedMarker(
                "tim", key, entry.updatedAtMs)) {
            var tombstone = entry
            tombstone.channels = [:]
            tombstone.updatedAtMs = now
            tombstone.deleted = true
            tombstone.originDeviceId = device
            timbres[key] = tombstone
        }

        // 播放记忆对账：缺席不算删除（prune 也会造成缺席），只 upsert。
        var playback = Dictionary(
            state.playback.map { ($0.songKey, $0) },
            uniquingKeysWith: { first, _ in first })
        for song in songs {
            guard let key = index.keyByLocalID[song.id] else { continue }
            let lastMs = Int64(
                (PlaybackMemory.shared.lastPlayed[song.id] ?? 0) * 1000)
            let resumeSec = PlaybackMemory.shared.resume[song.id] ?? 0
            if lastMs <= 0 && resumeSec < 3 { continue }
            let existing = playback[key]
            // 墓碑已应用但 PlaybackMemory 内存 lastPlayed 未刷新
            // （直写落盘、重启才生效）：旧时刻不许把已删播放
            // 记忆以 now 复活。墓碑后真重播（lastMs 更新）或
            // 新断点（resume>=3，导入时已被清）才算新活动。
            if existing?.deleted == true, resumeSec < 3,
               lastMs <= (existing?.updatedAtMs ?? 0) {
                continue
            }
            let resumeChanged = existing == nil
                || existing?.resumeSec != (resumeSec >= 3 ? resumeSec : 0)
            let changed = existing == nil || existing?.deleted == true
                || existing?.lastPlayedAtMs != lastMs || resumeChanged
            if changed {
                // 最近播放时刻本身是可信时间戳；只有断点变化才用 now，
                // 免得旧设备首次导出靠 now 压过另一台的新记录。
                let stamp = resumeChanged && existing != nil
                    ? now : max(lastMs, existing?.updatedAtMs ?? lastMs)
                playback[key] = SyncPlayback(
                    songKey: key,
                    lastPlayedAtMs: lastMs,
                    resumeSec: resumeSec >= 3 ? resumeSec : 0,
                    updatedAtMs: min(stamp, now),
                    deleted: false,
                    originDeviceId: device)
            }
        }

        let pkg = LibrarySyncPackage(
            exportedAtMs: now,
            deviceId: device,
            favorites: favorites.values.sorted { $0.songKey < $1.songKey },
            playlists: state.playlists.sorted { $0.id < $1.id },
            channelTimbres: timbres.values.sorted { $0.songKey < $1.songKey },
            playback: playback.values.sorted { $0.songKey < $1.songKey })
        try saveState(pkg)
        saveApplied(applied, pkg: pkg)
        return pkg
    }

    static func exportJSON(songs: [Song]) throws -> String {
        try LibrarySyncCodec.encode(exportPackage(songs: songs))
    }

    /// 导入：解码 -> 与本地状态合并 -> 落状态 -> 应用到现有 Store。
    /// 应用只动匹配到本机曲目的条目；未匹配的保留在状态里并进报告。
    static func importJSON(_ text: String,
                           songs: [Song],
                           localFontIDs: Set<String>)
        throws -> LibrarySyncReport {
        let remote = try LibrarySyncCodec.decode(text)
        return try importPackage(remote, songs: songs,
                                 localFontIDs: localFontIDs)
    }

    static func importPackage(_ remote: LibrarySyncPackage,
                              songs: [Song],
                              localFontIDs: Set<String>) throws
        -> LibrarySyncReport {
        try requireNoCorruptGate()
        let index = SongIndex(songs: songs)
        let mergedRaw = LibrarySyncMerge.merge(
            local: loadState(), remote: remote)
        let canonical = canonicalize(mergedRaw, index: index)
        let merged = canonical.pkg
        let applied = translateApplied(
            loadApplied(), original: mergedRaw,
            keyMap: canonical.keyMap)
        // 先落盘、成功才应用到 Store（6d P0-3）：落盘失败
        // 抛错中止，Store 不动，下次导出不会反转本次导入。
        try saveState(merged)
        return applyToStores(merged, index: index,
                             localFontIDs: localFontIDs,
                             applied: applied,
                             extraWarnings: canonical.warnings)
    }

    private static func loadAllChannelTimbres(
        keyByLocalID: [String: String]
    ) -> [String: [String: String]] {
        guard let data = UserDefaults.standard.data(
                forKey: "channelTimbresV1"),
              let root = try? JSONDecoder().decode(
                [String: [String: String]].self, from: data)
        else { return [:] } // 损坏备份由 ChannelTimbreStore 负责，不抢写
        var result: [String: [String: String]] = [:]
        for (songID, perSong) in root {
            guard let key = keyByLocalID[songID] else { continue }
            var channels: [String: String] = [:]
            for (channelKey, localID) in perSong {
                guard let channel = Int(channelKey),
                      (0...15).contains(channel), !localID.isEmpty
                else { continue }
                channels[channelKey] =
                    LibrarySyncKeys.portableTimbreID(localID)
            }
            if !channels.isEmpty { result[key] = channels }
        }
        return result
    }

    private static func applyToStores(
        _ pkg: LibrarySyncPackage,
        index: SongIndex,
        localFontIDs: Set<String>,
        applied initialApplied: Set<String>,
        extraWarnings: [String]
    ) -> LibrarySyncReport {
        var report = LibrarySyncReport()
        report.warnings = extraWarnings
        var applied = initialApplied
        var unmatchedSongs = Set<String>()
        var unmatchedTimbres = Set<String>()

        // 消歧失败统一进冲突报告，绝不猜测落到同名错曲
        func resolveOrReport(_ key: String,
                             deleted: Bool) -> [String]? {
            let resolution = index.resolve(key)
            switch resolution.kind {
            case .matched, .fallback:
                return resolution.localIDs
            case .ambiguous:
                report.warnings.append(
                    "同名多首无法消歧，未自动应用："
                        + LibrarySyncKeys.displayLabel(of: key)
                        + "（条目已保留）")
                unmatchedSongs.insert(
                    LibrarySyncKeys.displayLabel(of: key))
                return nil
            case .nameConflict:
                report.warnings.append(
                    "同名但内容指纹不同，未自动应用："
                        + LibrarySyncKeys.displayLabel(of: key)
                        + "（条目已保留）")
                unmatchedSongs.insert(
                    LibrarySyncKeys.displayLabel(of: key))
                return nil
            case .unmatched:
                if !deleted {
                    unmatchedSongs.insert(
                        LibrarySyncKeys.displayLabel(of: key))
                }
                return nil
            }
        }

        // 收藏：经 PlaybackMemory.toggleFavorite 写（内存 + 落盘一致）；
        // 同内容多拷贝全部应用（iOS 同名同 id 已在索引去重）
        for entry in pkg.favorites {
            guard let localIDs = resolveOrReport(
                entry.songKey, deleted: entry.deleted) else { continue }
            let shouldFav = !entry.deleted
            var changed = false
            for localID in localIDs
            where PlaybackMemory.shared.isFavorite(localID) != shouldFav {
                PlaybackMemory.shared.toggleFavorite(localID)
                changed = true
            }
            if changed { report.favoritesApplied += 1 }
            applied.insert(appliedMarker(
                "fav", entry.songKey, entry.updatedAtMs))
        }

        // 每轨音色：经 ChannelTimbreStore.save；墓碑 = 清空该曲指定。
        // 自定义库本机缺失的通道不写（保留状态条目），其余通道照常应用；
        // 全部通道都缺失时不动现有指定，避免把本地指定误清。
        for entry in pkg.channelTimbres {
            guard let localIDs = resolveOrReport(
                entry.songKey, deleted: entry.deleted) else { continue }
            if entry.deleted {
                var changed = false
                for localID in localIDs
                where !ChannelTimbreStore.load(songID: localID).isEmpty {
                    ChannelTimbreStore.save(songID: localID, timbres: [:])
                    changed = true
                }
                if changed { report.timbresApplied += 1 }
                applied.insert(appliedMarker(
                    "tim", entry.songKey, entry.updatedAtMs))
                continue
            }
            // 非墓碑空 channels 绝不清本地指定（6d P1-6；
            // decode 已拒绝，此处防绕过 decode 的构造包）
            if entry.channels.isEmpty { continue }
            var resolved: [Int: String] = [:]
            var missing = 0
            for (channelKey, portableID) in entry.channels {
                guard let channel = Int(channelKey) else { continue }
                if let local = LibrarySyncKeys.localTimbreID(
                    portableID, localFontIDs: localFontIDs) {
                    resolved[channel] = local
                } else {
                    missing += 1
                    unmatchedTimbres.insert(portableID)
                }
            }
            if resolved.isEmpty && missing > 0 { continue }
            var changed = false
            for localID in localIDs
            where ChannelTimbreStore.load(songID: localID) != resolved {
                ChannelTimbreStore.save(songID: localID, timbres: resolved)
                changed = true
            }
            if changed { report.timbresApplied += 1 }
            // 部分通道音色缺失时不记已应用：导出对账保留完整
            // 条目（见 exportPackage 子集保护），不丢缺失通道。
            if missing == 0 {
                applied.insert(appliedMarker(
                    "tim", entry.songKey, entry.updatedAtMs))
            }
        }

        // 播放记忆：断点经 saveResume（<3s 自动清，墓碑同理）；
        // 最近播放无批量 setter，直写 lastPlayedSongs 键落盘——
        // 内存不刷新，重启后生效（报告里明说，不假装即时）。
        var lastPlayed = UserDefaults.standard.dictionary(
            forKey: "lastPlayedSongs") as? [String: Double] ?? [:]
        var lastPlayedDirty = false
        for entry in pkg.playback {
            guard let localIDs = resolveOrReport(
                entry.songKey, deleted: entry.deleted) else { continue }
            if entry.deleted {
                var changed = false
                for localID in localIDs {
                    if PlaybackMemory.shared.resume[localID] != nil {
                        changed = true
                    }
                    PlaybackMemory.shared.saveResume(
                        id: localID, position: 0, duration: 0)
                    if lastPlayed.removeValue(forKey: localID) != nil {
                        lastPlayedDirty = true
                        changed = true
                    }
                }
                if changed { report.playbackApplied += 1 }
                continue
            }
            // 只数真变化：重复导入同一包不虚报应用条数
            var changed = false
            let cleanResume = entry.resumeSec >= 3 ? entry.resumeSec : 0
            for localID in localIDs {
                if (PlaybackMemory.shared.resume[localID] ?? 0)
                    != cleanResume {
                    changed = true
                }
                PlaybackMemory.shared.saveResume(
                    id: localID, position: entry.resumeSec, duration: 0)
                if entry.lastPlayedAtMs > 0 {
                    let seconds = Double(entry.lastPlayedAtMs) / 1000
                    if lastPlayed[localID] != seconds {
                        lastPlayed[localID] = seconds
                        lastPlayedDirty = true
                        changed = true
                    }
                }
            }
            if changed { report.playbackApplied += 1 }
        }
        if lastPlayedDirty {
            UserDefaults.standard.set(lastPlayed, forKey: "lastPlayedSongs")
            report.warnings.append(
                "最近播放已落盘，重启 App 后在「最近」里生效"
                    + "（现有 PlaybackMemory 无批量写入接口）。")
        }

        saveApplied(applied, pkg: pkg)
        report.playlistsAlive = pkg.playlists.filter { !$0.deleted }.count
        report.unmatchedSongKeys = unmatchedSongs.sorted()
        report.unmatchedTimbreIds = unmatchedTimbres.sorted()
        return report
    }
}

// MARK: - 06 Supabase REST 骨架（可选；无密钥不启用，绝不默认联网）

/// 无账号云同步骨架：用户自备 Supabase 项目 + 同步码。
///
/// ⚠️ 启用前必修（6d P0-1/P0-2，未完成前 Settings 里
/// cloudEnabled 必须保持 false，不假装已修好）：
///  1. 表必须有 version 列做条件写（下方 SQL）；旧表无
///     version 时 pull/push 直接报错拒绝，绝不退回无条件
///     整行覆盖（并发丢更新、墓碑丢失复活）。
///  2. 必须 enable row level security 并配 policy（下方
///     SQL）；但 anon key 是客户端分发的非秘密，anon
///     policy 只能限表、不能按同步码隔离行——真隔离需
///     security definer RPC / Edge Function 在服务端校验
///     同步码哈希后才读写该行，光开 RLS 不够。
///  3. 同步码必须高熵：由 App 生成的随机串（建议 20+
///     位），不许用户自选弱码；行键是无盐 SHA-256，弱码
///     哈希泄漏即可离线爆破。isEnabled 已做长度/多样性
///     下限检查，但生成器接线前仍不得启用。
///  4. 包体必须客户端加密后再上传（同步码经 KDF 派生
///     密钥、AEAD 加密，服务端只存密文）；当前明文 jsonb
///     上传收藏/列表/曲名，未加密前不得启用。
///  5. anonKey/syncCode 必须存 Keychain，不得明文落
///     UserDefaults（本结构体只是内存载体，无持久化）。
///
/// 建表 SQL（启用前必修项 1/2 的服务端部分）：
///   create table library_sync_packages (
///     sync_code text primary key,          -- 同步码 SHA-256
///     package jsonb not null,              -- 加密后应改 text 密文
///     version bigint not null default 1,   -- 条件写版本号
///     updated_at timestamptz not null default now());
///   alter table library_sync_packages
///     enable row level security;
///   -- 旧表迁移：alter table library_sync_packages
///   --   add column if not exists version bigint
///   --   not null default 1;
///   -- policy 示例（仅限表、非行隔离，见必修项 2）：
///   create policy library_sync_anon_select
///     on library_sync_packages for select to anon using (true);
///   create policy library_sync_anon_insert
///     on library_sync_packages for insert to anon
///     with check (true);
///   create policy library_sync_anon_update
///     on library_sync_packages for update to anon
///     using (true) with check (true);
///   -- 不给 delete policy：删行走墓碑，不物理删。
struct SupabaseSyncConfig: Equatable {
    var baseURL: String = ""
    var anonKey: String = ""
    var syncCode: String = ""

    /// baseURL 严格校验（6d P1-8）：URLComponents 解析，
    /// 必须 https + 有 host、无 userinfo/query/fragment、
    /// 路径为空或 "/"（Supabase 项目根地址）。防把
    /// anonKey 发往任意主机/路径。
    var validatedBaseURL: URL? {
        guard let components = URLComponents(string: baseURL),
              components.scheme == "https",
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil,
              components.path.isEmpty || components.path == "/"
        else { return nil }
        var root = components
        root.path = ""
        return root.url
    }

    var isEnabled: Bool {
        validatedBaseURL != nil
            && !anonKey.isEmpty
            && syncCode.count >= 16
            && Set(syncCode).count >= 8
    }
}

enum SupabaseLibrarySync {

    /// 云拉取响应大小上限（6d P1-8）：包上限 + JSON 外壳
    /// （version/updated_at 等）余量；流式读取超限即断，
    /// 不把整个大响应读进内存再查。
    private static let maxResponseBytes =
        LibrarySyncProtocol.maxPackageBytes + 64 * 1024

    private static func rowKey(syncCode: String) -> String {
        SHA256.hash(data: Data(syncCode.utf8))
            .map { String(format: "%02x", $0) }.joined()
    }

    private static func endpoint(
        _ config: SupabaseSyncConfig,
        queryItems: [URLQueryItem] = []
    ) throws -> URL {
        guard let base = config.validatedBaseURL else {
            throw LibrarySyncError.message(
                "云同步地址不正确：需 https 项目根地址。")
        }
        guard var components = URLComponents(
            url: base, resolvingAgainstBaseURL: false) else {
            throw LibrarySyncError.message("云同步地址不正确。")
        }
        components.path = "/rest/v1/library_sync_packages"
        components.queryItems = queryItems.isEmpty ? nil : queryItems
        guard let url = components.url else {
            throw LibrarySyncError.message("云同步地址不正确。")
        }
        return url
    }

    /// pull 结果：包 + 行 version（条件写凭据）+ updated_at。
    struct CloudRow {
        var package: LibrarySyncPackage
        var version: Int64
        var updatedAt: String?
    }

    /// 拉远端行；无此行返回 nil；表无 version 列直接报错
    /// （启用前必修，绝不无条件覆盖）。未启用抛错不联网。
    static func pullRow(config: SupabaseSyncConfig) async
        throws -> CloudRow? {
        try requireEnabled(config)
        let url = try endpoint(config, queryItems: [
            URLQueryItem(name: "sync_code",
                         value: "eq.\(rowKey(syncCode: config.syncCode))"),
            URLQueryItem(name: "select",
                         value: "package,version,updated_at"),
        ])
        let body = try await request(
            config: config, method: "GET", url: url, body: nil)
        guard let rows = try? JSONSerialization.jsonObject(
                with: Data(body.utf8)) as? [[String: Any]] else {
            throw LibrarySyncError.message("云端同步包格式不正确。")
        }
        guard let first = rows.first else { return nil }
        guard let packageObject = first["package"] else {
            throw LibrarySyncError.message("云端同步包格式不正确。")
        }
        guard let version = (first["version"] as? NSNumber)?
                .int64Value else {
            throw LibrarySyncError.message(
                "云端表缺少 version 列，无法做条件写；"
                    + "启用前必修：按 LibrarySync.swift 建表"
                    + "注释加 version 列与 RLS policy。")
        }
        let data = try JSONSerialization.data(
            withJSONObject: packageObject)
        return CloudRow(
            package: try LibrarySyncCodec.decode(
                String(decoding: data, as: UTF8.self)),
            version: version,
            updatedAt: first["updated_at"] as? String)
    }

    /// 拉远端包（兼容入口）；条件写流程请用 pullRow 取 version。
    static func pull(config: SupabaseSyncConfig) async
        throws -> LibrarySyncPackage? {
        try await pullRow(config: config)?.package
    }

    /// 条件写推包（6d P0-1，绝不无条件整行覆盖）：
    ///  - expectedVersion 非 nil：PATCH 带
    ///    sync_code=eq.<键>&version=eq.<expected>，写
    ///    version=expected+1；0 行更新 = 他端已改，抛
    ///    .cloudConflict。
    ///  - expectedVersion 为 nil（远端无行）：INSERT
    ///    version=1；主键冲突（他端抢先建行）同样抛
    ///    .cloudConflict。
    /// 返回新 version。
    @discardableResult
    static func push(config: SupabaseSyncConfig,
                     pkg: LibrarySyncPackage,
                     expectedVersion: Int64?) async throws -> Int64 {
        try requireEnabled(config)
        let packageObject = try JSONSerialization.jsonObject(
            with: Data(try LibrarySyncCodec.encode(pkg).utf8))
        let formatter = ISO8601DateFormatter()
        if let expectedVersion {
            let payload: [String: Any] = [
                "package": packageObject,
                "version": expectedVersion + 1,
                "updated_at": formatter.string(from: Date()),
            ]
            let body = String(
                decoding: try JSONSerialization.data(
                    withJSONObject: payload), as: UTF8.self)
            let url = try endpoint(config, queryItems: [
                URLQueryItem(
                    name: "sync_code",
                    value: "eq.\(rowKey(syncCode: config.syncCode))"),
                URLQueryItem(name: "version",
                             value: "eq.\(expectedVersion)"),
            ])
            let response = try await request(
                config: config, method: "PATCH", url: url,
                body: body,
                extraHeaders: ["Prefer": "return=representation"])
            let rows = (try? JSONSerialization.jsonObject(
                with: Data(response.utf8))) as? [[String: Any]]
            guard let rows, !rows.isEmpty else {
                throw LibrarySyncError.cloudConflict
            }
            return expectedVersion + 1
        }
        let payload: [[String: Any]] = [[
            "sync_code": rowKey(syncCode: config.syncCode),
            "package": packageObject,
            "version": 1,
            "updated_at": formatter.string(from: Date()),
        ]]
        let body = String(
            decoding: try JSONSerialization.data(
                withJSONObject: payload), as: UTF8.self)
        do {
            _ = try await request(
                config: config, method: "POST",
                url: try endpoint(config), body: body,
                extraHeaders: ["Prefer": "return=representation"])
        } catch let error as LibrarySyncError {
            // 主键冲突（HTTP 409）= 他端抢先建行，按冲突处理
            if case .message(let text) = error,
               text.contains("HTTP 409") {
                throw LibrarySyncError.cloudConflict
            }
            throw error
        }
        return 1
    }

    /// 一次完整云同步：导出对账 -> 拉远端 -> 合并应用 ->
    /// 条件写回推。冲突（0 行更新）则 re-pull 合并重试
    /// 一次，再冲突报错（不无限重试、不无条件覆盖）。
    /// 本地状态损坏闸门下在联网前即拒绝（防空包回推）。
    @MainActor
    static func syncOnce(config: SupabaseSyncConfig,
                         songs: [Song],
                         localFontIDs: Set<String>) async
        throws -> LibrarySyncReport {
        try requireEnabled(config)
        if LibrarySyncStore.isCorruptGateActive {
            throw LibrarySyncError.message(
                "本机同步状态已损坏，云同步已暂停；请先在设置"
                    + "「文件与存储」从备份恢复或确认重置。")
        }
        var lastConflict: Error?
        for attempt in 0...1 {
            do {
                let local = try LibrarySyncStore.exportPackage(
                    songs: songs)
                let row = try await pullRow(config: config)
                let report: LibrarySyncReport
                if let row {
                    report = try LibrarySyncStore.importPackage(
                        row.package, songs: songs,
                        localFontIDs: localFontIDs)
                } else {
                    var empty = LibrarySyncReport()
                    empty.playlistsAlive =
                        local.playlists.filter { !$0.deleted }.count
                    report = empty
                }
                try await push(
                    config: config,
                    pkg: LibrarySyncStore.loadState(),
                    expectedVersion: row?.version)
                return report
            } catch LibrarySyncError.cloudConflict {
                lastConflict = LibrarySyncError.cloudConflict
                if attempt == 1 { break }
                // 冲突：下一轮 re-pull 最新行、再合并、再条件写
            }
        }
        throw LibrarySyncError.message(
            "云同步版本冲突：另一台设备刚同步过，本机已重试"
                + "一次仍冲突，请稍后再同步。（"
                + (lastConflict?.localizedDescription ?? "") + "）")
    }

    private static func requireEnabled(_ config: SupabaseSyncConfig) throws {
        if !config.isEnabled {
            throw LibrarySyncError.message(
                "云同步未启用：需填写 https 项目根地址、anon key"
                    + "与至少 16 位高熵同步码（启用前必修见"
                    + " LibrarySync.swift 建表注释）。")
        }
    }

    private static func request(
        config: SupabaseSyncConfig,
        method: String,
        url: URL,
        body: String?,
        extraHeaders: [String: String] = [:]
    ) async throws -> String {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 30
        request.setValue(config.anonKey, forHTTPHeaderField: "apikey")
        request.setValue("Bearer \(config.anonKey)",
                         forHTTPHeaderField: "Authorization")
        request.setValue("application/json",
                         forHTTPHeaderField: "Content-Type")
        for (key, value) in extraHeaders {
            request.setValue(value, forHTTPHeaderField: key)
        }
        if let body {
            request.httpBody = Data(body.utf8)
        }
        // 流式读取并限流（6d P1-8）：超上限立即断开报错，
        // 不先把整个响应读进内存。
        let (bytes, response) = try await URLSession.shared.bytes(
            for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        var data = Data()
        data.reserveCapacity(min(maxResponseBytes, 64 * 1024))
        for try await byte in bytes {
            data.append(byte)
            if data.count > maxResponseBytes {
                throw LibrarySyncError.message(
                    "云端响应超过大小上限，已拒绝。")
            }
        }
        guard (200...299).contains(status) else {
            throw LibrarySyncError.message(
                "云同步请求失败（HTTP \(status)），请检查项目地址、"
                    + "anon key 与表权限。")
        }
        return String(decoding: data, as: UTF8.self)
    }
}

// MARK: - 07 玻璃卡 UI（编号模块 / 黑白灰玻璃；只回调，接线由调用方决定）

/// 同步面板卡：01 导出同步包 / 02 导入合并 / 03 云端同步（可选）。
/// cloudEnabled 为 false 时 03 置灰并说明未配置，不假装可用。
/// 文件选择/分享/落盘由调用方在回调里接现有 DocumentPicker/分享流。
struct LibrarySyncCard: View {
    let pal: Palette
    let statusText: String
    let cloudEnabled: Bool
    let onExport: () -> Void
    let onImport: () -> Void
    let onCloudSync: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Layout.gap) {
            Text("曲库同步")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(pal.text)
            Text("无账号：同步包文件双端互导，或自备云端。收藏、播放列表、"
                 + "每轨音色与播放记忆按时间合并，删除也会同步。")
                .font(.system(size: 12))
                .foregroundStyle(pal.secondary)
            moduleRow(number: "01", title: "导出同步包",
                      subtitle: "生成 JSON 文件，传到另一台设备导入",
                      enabled: true, action: onExport)
            moduleRow(number: "02", title: "导入并合并",
                      subtitle: "新者胜、删除墓碑生效，不覆盖较新的本机数据",
                      enabled: true, action: onImport)
            moduleRow(number: "03", title: "云端同步（可选）",
                      subtitle: cloudEnabled
                          ? "拉取合并后回推"
                          : "未配置 Supabase 地址/密钥/同步码，不联网",
                      enabled: cloudEnabled, action: onCloudSync)
            if !statusText.isEmpty {
                Text(statusText)
                    .font(.system(size: 12))
                    .foregroundStyle(pal.secondary)
            }
        }
        .padding(16)
        .background(pal.cardFill, in: RoundedRectangle(cornerRadius: 26))
        .overlay(
            RoundedRectangle(cornerRadius: 26)
                .stroke(
                    LinearGradient(
                        colors: [pal.glassHighlight, pal.border],
                        startPoint: .top, endPoint: .bottom),
                    lineWidth: 1))
    }

    private func moduleRow(number: String, title: String,
                           subtitle: String, enabled: Bool,
                           action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Text(number)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(enabled ? pal.text : pal.faint)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(enabled ? pal.text : pal.faint)
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(pal.secondary)
                        .multilineTextAlignment(.leading)
                }
                Spacer()
                Text("›")
                    .font(.system(size: 18))
                    .foregroundStyle(enabled ? pal.secondary : pal.faint)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(pal.glassFill,
                        in: RoundedRectangle(cornerRadius: 14))
            .overlay(
                RoundedRectangle(cornerRadius: 14)
                    .stroke(pal.border, lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }
}

/// 建议的导出文件名（调用方落盘/分享时用）。
func librarySyncFileName(now: Date = Date()) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyyMMdd-HHmmss"
    return "mc-library-sync-\(formatter.string(from: now)).json"
}

/// 从文件读同步包文本（大小上限在 decode 里再查一遍）。
func readLibrarySyncFile(at url: URL) throws -> String {
    let values = try url.resourceValues(forKeys: [.fileSizeKey])
    if let size = values.fileSize,
       size > LibrarySyncProtocol.maxPackageBytes {
        throw LibrarySyncError.message("同步包超过 2 MB 上限，已拒绝导入。")
    }
    return try String(contentsOf: url, encoding: .utf8)
}
