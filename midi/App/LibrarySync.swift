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
/// 跨端键（关键）：现有 Song.id / 收藏 / 音色键都是本机绝对路径，
/// 双端互不可认。同步包一律用可移植键：
///  - 曲目 songKey = 文件名（如 "夜曲.mid"）；同名不同曲会串，
///    这是无内容哈希模型下的已知取舍，导入报告会列未匹配项。
///  - 音色：noteblock / builtin-* 原样（安卓 "builtin" 与 iOS
///    "builtin-generaluser-gs" 互译）；自定义库统一 "file:<文件名>.sf2"
///    （安卓本地 "custom:<文件名>"，iOS 本地为绝对路径）。
/// 本机没有的曲目/音色条目保留在同步状态里（孤儿条目），
/// 之后导入同名文件再导出/导入即可生效，绝不因缺席被删。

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
    /// 本机曲库里没有同名文件的 songKey（条目已保留，未丢弃）。
    var unmatchedSongKeys: [String] = []
    /// 本机没有对应 sf2 文件的可移植音色 id（条目已保留）。
    var unmatchedTimbreIds: [String] = []
    var warnings: [String] = []
}

enum LibrarySyncError: LocalizedError {
    case message(String)
    var errorDescription: String? {
        switch self {
        case .message(let text): return text
        }
    }
}

// MARK: - 02 可移植键与校验

enum LibrarySyncKeys {
    /// 本机 songID（绝对路径）-> songKey（文件名）。
    static func songKey(of songID: String) -> String {
        (songID as NSString).lastPathComponent
    }

    static func isValidSongKey(_ key: String) -> Bool {
        !key.isEmpty
            && key.count <= LibrarySyncProtocol.maxNameChars
            && !key.contains("/") && !key.contains("\\")
            && key != "." && key != ".."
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
        guard !id.isEmpty,
              id.count <= LibrarySyncProtocol.maxNameChars else { return false }
        if id == PlayerEngine.noteBlockTimbreID { return true }
        if id.hasPrefix("builtin-") { return true }
        if id.hasPrefix("file:") {
            return isValidSongKey(String(id.dropFirst("file:".count)))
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
        return String(decoding: data, as: UTF8.self)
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
        pkg.favorites = raw.favorites
            .prefix(LibrarySyncProtocol.maxEntries)
            .filter { LibrarySyncKeys.isValidSongKey($0.songKey) }
            .map {
                SyncFavorite(songKey: $0.songKey,
                             updatedAtMs: clampTs($0.updatedAtMs),
                             deleted: $0.deleted,
                             originDeviceId: clip($0.originDeviceId))
            }
        pkg.playlists = raw.playlists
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
            }
        pkg.channelTimbres = raw.channelTimbres
            .prefix(LibrarySyncProtocol.maxEntries)
            .filter { LibrarySyncKeys.isValidSongKey($0.songKey) }
            .map { entry in
                let channels = entry.channels.filter { pair in
                    guard let channel = Int(pair.key),
                          (0...15).contains(channel) else { return false }
                    return LibrarySyncKeys.isValidTimbreID(pair.value)
                }
                return SyncChannelTimbres(
                    songKey: entry.songKey,
                    channels: channels,
                    updatedAtMs: clampTs(entry.updatedAtMs),
                    deleted: entry.deleted,
                    originDeviceId: clip(entry.originDeviceId))
            }
        pkg.playback = raw.playback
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
            }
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
            local.favorites.map { ($0.songKey, $0) },
            uniquingKeysWith: { first, _ in first })
        for entry in remote.favorites {
            favorites[entry.songKey] = pick(
                local: favorites[entry.songKey], remote: entry,
                updatedAt: \.updatedAtMs, deleted: \.deleted,
                origin: \.originDeviceId)
        }
        var playlists = Dictionary(
            local.playlists.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first })
        for entry in remote.playlists {
            playlists[entry.id] = pick(
                local: playlists[entry.id], remote: entry,
                updatedAt: \.updatedAtMs, deleted: \.deleted,
                origin: \.originDeviceId)
        }
        var timbres = Dictionary(
            local.channelTimbres.map { ($0.songKey, $0) },
            uniquingKeysWith: { first, _ in first })
        for entry in remote.channelTimbres {
            timbres[entry.songKey] = pick(
                local: timbres[entry.songKey], remote: entry,
                updatedAt: \.updatedAtMs, deleted: \.deleted,
                origin: \.originDeviceId)
        }
        var playback = Dictionary(
            local.playback.map { ($0.songKey, $0) },
            uniquingKeysWith: { first, _ in first })
        for entry in remote.playback {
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
            // 状态损坏：先备份 .bak 再回空状态，不无声冲掉墓碑原文
            CorruptDataBackup.backup(key: stateKey, data: data)
            return LibrarySyncPackage(exportedAtMs: 0, deviceId: deviceId())
        }
    }

    static func saveState(_ pkg: LibrarySyncPackage) {
        if let text = try? LibrarySyncCodec.encode(pkg) {
            UserDefaults.standard.set(Data(text.utf8), forKey: stateKey)
        }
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
                               songKeys: [String]) -> SyncPlaylist {
        let now = LibrarySyncClock.nowMs()
        var state = loadState()
        let existing = state.playlists.first { $0.id == id }
        let trimmed = name.trimmingCharacters(in: .whitespaces)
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
        saveState(state)
        return entry
    }

    /// 删列表 = 写墓碑（不是抹掉），否则另一台设备会把它同步回来。
    static func deletePlaylist(id: String) {
        var state = loadState()
        guard var entry = state.playlists.first(where: { $0.id == id })
        else { return }
        entry.songKeys = []
        entry.updatedAtMs = LibrarySyncClock.nowMs()
        entry.deleted = true
        entry.originDeviceId = deviceId()
        state.playlists.removeAll { $0.id == id }
        state.playlists.append(entry)
        saveState(state)
    }

    /// 显式记录收藏变化（UI 接线后调用，时间戳才准；未接线时靠导出对账）。
    static func markFavorite(songKey: String, favorite: Bool) {
        guard LibrarySyncKeys.isValidSongKey(songKey) else { return }
        var state = loadState()
        let now = LibrarySyncClock.nowMs()
        state.favorites.removeAll { $0.songKey == songKey }
        state.favorites.append(SyncFavorite(
            songKey: songKey,
            updatedAtMs: now,
            deleted: !favorite,
            originDeviceId: deviceId()))
        saveState(state)
        var applied = loadApplied()
        applied.insert(appliedMarker("fav", songKey, now))
        saveApplied(applied, pkg: state)
    }

    /// 导出：先与现有 Store 对账再编码。
    /// 对账规则（防误判删除）：只有「本机曲库里有这首歌」时，
    /// 缺席才算取消收藏/清空音色并写墓碑；孤儿条目原样保留。
    /// songs 为本机曲库快照（LibraryStore.songs）。
    static func exportPackage(songs: [Song]) -> LibrarySyncPackage {
        let now = LibrarySyncClock.nowMs()
        let device = deviceId()
        let state = loadState()
        let knownKeys = Set(songs.map { LibrarySyncKeys.songKey(of: $0.id) })
        let keyByLocalID = Dictionary(
            songs.map { ($0.id, LibrarySyncKeys.songKey(of: $0.id)) },
            uniquingKeysWith: { first, _ in first })

        var applied = loadApplied()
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
            let key = LibrarySyncKeys.songKey(of: song.id)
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
        saveState(pkg)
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
        return importPackage(remote, songs: songs,
                             localFontIDs: localFontIDs)
    }

    static func importPackage(_ remote: LibrarySyncPackage,
                              songs: [Song],
                              localFontIDs: Set<String>)
        -> LibrarySyncReport {
        let merged = LibrarySyncMerge.merge(
            local: loadState(), remote: remote)
        saveState(merged)
        return applyToStores(merged, songs: songs,
                             localFontIDs: localFontIDs)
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
        songs: [Song],
        localFontIDs: Set<String>
    ) -> LibrarySyncReport {
        let localIDByKey = Dictionary(
            songs.map { (LibrarySyncKeys.songKey(of: $0.id), $0.id) },
            uniquingKeysWith: { first, _ in first })
        var report = LibrarySyncReport()
        var applied = loadApplied()
        var unmatchedSongs = Set<String>()
        var unmatchedTimbres = Set<String>()

        // 收藏：经 PlaybackMemory.toggleFavorite 写（内存 + 落盘一致）
        for entry in pkg.favorites {
            guard let localID = localIDByKey[entry.songKey] else {
                if !entry.deleted { unmatchedSongs.insert(entry.songKey) }
                continue
            }
            let shouldFav = !entry.deleted
            if PlaybackMemory.shared.isFavorite(localID) != shouldFav {
                PlaybackMemory.shared.toggleFavorite(localID)
                report.favoritesApplied += 1
            }
            applied.insert(appliedMarker(
                "fav", entry.songKey, entry.updatedAtMs))
        }

        // 每轨音色：经 ChannelTimbreStore.save；墓碑 = 清空该曲指定。
        // 自定义库本机缺失的通道不写（保留状态条目），其余通道照常应用；
        // 全部通道都缺失时不动现有指定，避免把本地指定误清。
        for entry in pkg.channelTimbres {
            guard let localID = localIDByKey[entry.songKey] else {
                if !entry.deleted { unmatchedSongs.insert(entry.songKey) }
                continue
            }
            if entry.deleted {
                if !ChannelTimbreStore.load(songID: localID).isEmpty {
                    ChannelTimbreStore.save(songID: localID, timbres: [:])
                    report.timbresApplied += 1
                }
                applied.insert(appliedMarker(
                    "tim", entry.songKey, entry.updatedAtMs))
                continue
            }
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
            if ChannelTimbreStore.load(songID: localID) != resolved {
                ChannelTimbreStore.save(songID: localID, timbres: resolved)
                report.timbresApplied += 1
            }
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
            guard let localID = localIDByKey[entry.songKey] else {
                if !entry.deleted { unmatchedSongs.insert(entry.songKey) }
                continue
            }
            if entry.deleted {
                let hadResume = PlaybackMemory.shared
                    .resume[localID] != nil
                PlaybackMemory.shared.saveResume(
                    id: localID, position: 0, duration: 0)
                if lastPlayed.removeValue(forKey: localID) != nil {
                    lastPlayedDirty = true
                    report.playbackApplied += 1
                } else if hadResume {
                    report.playbackApplied += 1
                }
                continue
            }
            // 只数真变化：重复导入同一包不虚报应用条数
            var changed = false
            let cleanResume = entry.resumeSec >= 3 ? entry.resumeSec : 0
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

/// 无账号云同步骨架：用户自备 Supabase 项目 + 自选同步码。
/// 服务端只需一张表：
///   create table library_sync_packages (
///     sync_code text primary key,
///     package jsonb not null,
///     updated_at timestamptz not null default now());
/// 同步码只以 SHA-256 哈希作行键上传，原文不出设备；
/// 但 anon key + 同步码哈希的持有者可读写该行——RLS 必须只放行
/// 本表且同步码要够长（建议 16+ 位随机串），这不是账号级安全。
struct SupabaseSyncConfig: Equatable {
    var baseURL: String = ""
    var anonKey: String = ""
    var syncCode: String = ""

    var isEnabled: Bool {
        baseURL.hasPrefix("https://")
            && !anonKey.isEmpty && syncCode.count >= 12
    }
}

enum SupabaseLibrarySync {

    private static func rowKey(syncCode: String) -> String {
        SHA256.hash(data: Data(syncCode.utf8))
            .map { String(format: "%02x", $0) }.joined()
    }

    private static func endpoint(_ config: SupabaseSyncConfig) -> String {
        config.baseURL.hasSuffix("/")
            ? String(config.baseURL.dropLast())
                + "/rest/v1/library_sync_packages"
            : config.baseURL + "/rest/v1/library_sync_packages"
    }

    /// 拉远端包；远端无此行返回 nil；未启用直接抛错（不静默联网）。
    static func pull(config: SupabaseSyncConfig) async
        throws -> LibrarySyncPackage? {
        try requireEnabled(config)
        let encoded = rowKey(syncCode: config.syncCode)
            .addingPercentEncoding(
                withAllowedCharacters: .alphanumerics) ?? ""
        let url = endpoint(config)
            + "?sync_code=eq.\(encoded)&select=package"
        let body = try await request(
            config: config, method: "GET", url: url, body: nil)
        guard let rows = try? JSONSerialization.jsonObject(
                with: Data(body.utf8)) as? [[String: Any]],
              let first = rows.first,
              let packageObject = first["package"] else {
            if body.trimmingCharacters(in: .whitespacesAndNewlines)
                == "[]" {
                return nil
            }
            throw LibrarySyncError.message("云端同步包格式不正确。")
        }
        let data = try JSONSerialization.data(
            withJSONObject: packageObject)
        return try LibrarySyncCodec.decode(
            String(decoding: data, as: UTF8.self))
    }

    /// 推本地包（upsert 覆盖整行；合并在客户端 pull 后做，不靠服务端）。
    static func push(config: SupabaseSyncConfig,
                     pkg: LibrarySyncPackage) async throws {
        try requireEnabled(config)
        let packageObject = try JSONSerialization.jsonObject(
            with: Data(try LibrarySyncCodec.encode(pkg).utf8))
        let payload: [[String: Any]] = [[
            "sync_code": rowKey(syncCode: config.syncCode),
            "package": packageObject,
        ]]
        let body = String(
            decoding: try JSONSerialization.data(
                withJSONObject: payload), as: UTF8.self)
        _ = try await request(
            config: config, method: "POST", url: endpoint(config),
            body: body,
            extraHeaders: [
                "Prefer": "resolution=merge-duplicates,return=minimal",
            ])
    }

    /// 一次完整云同步：导出对账 -> 拉远端 -> 合并应用 -> 回推合并结果。
    /// 任一步失败抛错；已合并部分不回滚（合并幂等，重试即可）。
    @MainActor
    static func syncOnce(config: SupabaseSyncConfig,
                         songs: [Song],
                         localFontIDs: Set<String>) async
        throws -> LibrarySyncReport {
        try requireEnabled(config)
        let local = LibrarySyncStore.exportPackage(songs: songs)
        let report: LibrarySyncReport
        if let remote = try await pull(config: config) {
            report = LibrarySyncStore.importPackage(
                remote, songs: songs, localFontIDs: localFontIDs)
        } else {
            var empty = LibrarySyncReport()
            empty.playlistsAlive =
                local.playlists.filter { !$0.deleted }.count
            report = empty
        }
        try await push(config: config, pkg: LibrarySyncStore.loadState())
        return report
    }

    private static func requireEnabled(_ config: SupabaseSyncConfig) throws {
        if !config.isEnabled {
            throw LibrarySyncError.message(
                "云同步未启用：需填写 https 项目地址、anon key 与"
                    + "至少 12 位同步码。")
        }
    }

    private static func request(
        config: SupabaseSyncConfig,
        method: String,
        url: String,
        body: String?,
        extraHeaders: [String: String] = [:]
    ) async throws -> String {
        guard let requestURL = URL(string: url) else {
            throw LibrarySyncError.message("云同步地址不正确。")
        }
        var request = URLRequest(url: requestURL)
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
        let (data, response) = try await URLSession.shared.data(
            for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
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
