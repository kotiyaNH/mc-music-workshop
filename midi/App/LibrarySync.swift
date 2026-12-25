import Foundation
import SwiftUI
import CryptoKit

/// 曲库云同步（无账号方案，双端同协议，安卓见 LibrarySync.kt）。
///
/// 01 协议模型：同步包 JSON，收藏 / 播放列表 / 每轨音色 /
///    播放记忆 / 显示名别名（aliases 为新增可选字段，旧包
///    缺字段按空处理、旧端忽略未知字段，version 仍为 1）。
/// 02 本地状态：墓碑只存本文件的状态键；歌单本体在
///    UI 歌单存储 playlists.v1（UI2PlaylistStore）。
/// 03 导出对账：把 CoreLibrary 同键的收藏/最近/断点/别名
///    与 UI 歌单现状并入状态（歌单 trackID 转指纹键，
///    本地删除靠已应用标记写墓碑，未回写远端歌单不误删）。
/// 04 导入合并：先本地对账再逐条「时间戳新者胜」，
///    删除靠墓碑传播，不靠缺席推断。
/// 05 落盘应用：合并结果写回 CoreLibrary 同键与
///    playlists.v1（歌单未匹配曲目留文件名条目，
///    同名异曲冲突不串认），调用方随后
///    library.reloadAfterSyncImport() 刷新内存；
///    报告 summaryText 明示 warnings/未匹配。
///    每轨音色 Core 已无此功能：旧字段只透传/墓碑处理，
///    本机指定仍存 channelTimbresV1（内联读写，不依赖旧 Store）。
/// 06 Supabase 骨架：可选 REST 同步，无配置（无密钥）绝不启用、不联网。
/// 07 玻璃卡 UI：编号模块、黑白灰玻璃，只回调不自作主张接线。
///
/// 跨端键（关键）：本机 CoreTrack.id 是文件名（相对键，容器路径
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
///    （安卓本地 "custom:<文件名>"，iOS 本地为绝对路径或
///    Core 音色 id，转换幂等，透传不漂移）。
/// 本机没有的曲目/音色条目保留在同步状态里（孤儿条目），
/// 之后导入同内容文件再导出/导入即可生效，绝不因缺席被删。

// MARK: - 01 协议模型

enum LibrarySyncProtocol {
    static let schema = "mc-music-workshop/library-sync"
    static let version = 1
    static let maxPackageBytes = 2 * 1024 * 1024
    static let maxEntries = 10_000
    static let maxPlaylists = 1_000
    static let maxPlaylistTracks = 10_000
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
    /// 通道 "0"..."15" -> 可移植音色 id（与 channelTimbresV1 同键型）。
    var channels: [String: String]
    var updatedAtMs: Int64
    var deleted: Bool = false
    var originDeviceId: String = ""
}

struct SyncPlayback: Codable, Equatable {
    var songKey: String
    /// 最近播放时刻（毫秒；本地 lastPlayedSongs 存的是秒 Double）。
    var lastPlayedAtMs: Int64 = 0
    /// 断点秒数；0 = 无断点（与 CoreLibrary 的 <3s 清除规则一致）。
    var resumeSec: Double = 0
    var updatedAtMs: Int64
    var deleted: Bool = false
    var originDeviceId: String = ""
}

/// 显示名别名（新增可选字段）：旧包无此字段按空处理。
struct SyncAlias: Codable, Equatable {
    var songKey: String
    var alias: String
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
    var aliases: [SyncAlias] = []
}

/// 容错解码：缺字段给默认值（与安卓 opt* 行为一致），
/// 旧包/手改包不因少一个可选字段整包被拒；字段类型
/// 损坏（收藏 deleted 写成字符串、时间戳写成字符串、
/// songKeys 混入数字等）逐字段抢救/回默认，数组内
/// 单条坏数据逐条剔除——此前一处类型错整包解码失败，
/// 本地状态直接进损坏闸门砖化、导入整包被拒。
private struct FlexibleString: Decodable {
    let value: String?
    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let text = try? container.decode(String.self) {
            value = text
        } else if let number = try? container.decode(Int64.self) {
            value = String(number)
        } else if let number = try? container.decode(Double.self),
                  number.isFinite {
            value = String(number)
        } else {
            value = nil
        }
    }
}

/// 数组逐条容错：单条解不出回 nil 由调用方剔除。
private struct FailableDecodable<T: Decodable>: Decodable {
    let value: T?
    init(from decoder: Decoder) throws {
        value = try? T(from: decoder)
    }
}

extension KeyedDecodingContainer {
    func flexibleString(forKey key: Key) -> String {
        (try? decodeIfPresent(FlexibleString.self,
                              forKey: key))?.value ?? ""
    }

    func flexibleInt64(forKey key: Key) -> Int64 {
        if let value = try? decodeIfPresent(
            Int64.self, forKey: key) {
            return value
        }
        if let value = try? decodeIfPresent(
            Double.self, forKey: key),
           value.isFinite {
            return Int64(min(max(value, -9.0e18), 9.0e18))
        }
        if let text = try? decodeIfPresent(
            String.self, forKey: key),
           let value = Int64(text.trimmingCharacters(
               in: .whitespaces)) {
            return value
        }
        return 0
    }

    func flexibleBool(forKey key: Key) -> Bool {
        if let value = try? decodeIfPresent(
            Bool.self, forKey: key) {
            return value
        }
        if let value = try? decodeIfPresent(
            Int64.self, forKey: key) {
            return value != 0
        }
        if let text = try? decodeIfPresent(
            String.self, forKey: key) {
            return ["true", "1", "yes"].contains(
                text.trimmingCharacters(
                    in: .whitespaces).lowercased())
        }
        return false
    }

    func flexibleDouble(forKey key: Key) -> Double {
        if let value = try? decodeIfPresent(
            Double.self, forKey: key),
           value.isFinite {
            return value
        }
        if let text = try? decodeIfPresent(
            String.self, forKey: key),
           let value = Double(text.trimmingCharacters(
               in: .whitespaces)), value.isFinite {
            return value
        }
        return 0
    }

    func flexibleStringArray(forKey key: Key) -> [String] {
        (try? decodeIfPresent(
            [FlexibleString].self, forKey: key))?
            .compactMap(\.value) ?? []
    }

    func flexibleStringDict(forKey key: Key)
        -> [String: String] {
        let raw = try? decodeIfPresent(
            [String: FlexibleString].self, forKey: key)
        var result: [String: String] = [:]
        for (name, item) in raw ?? [:] {
            if let value = item.value { result[name] = value }
        }
        return result
    }

    func flexibleArray<T: Decodable>(
        _ type: T.Type, forKey key: Key) -> [T] {
        (try? decodeIfPresent(
            [FailableDecodable<T>].self, forKey: key))?
            .compactMap(\.value) ?? []
    }
}

extension SyncFavorite {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        songKey = c.flexibleString(forKey: .songKey)
        updatedAtMs = c.flexibleInt64(forKey: .updatedAtMs)
        deleted = c.flexibleBool(forKey: .deleted)
        originDeviceId = c.flexibleString(forKey: .originDeviceId)
    }
}

extension SyncPlaylist {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.flexibleString(forKey: .id)
        name = c.flexibleString(forKey: .name)
        songKeys = c.flexibleStringArray(forKey: .songKeys)
        createdAtMs = c.flexibleInt64(forKey: .createdAtMs)
        updatedAtMs = c.flexibleInt64(forKey: .updatedAtMs)
        deleted = c.flexibleBool(forKey: .deleted)
        originDeviceId = c.flexibleString(forKey: .originDeviceId)
    }
}

extension SyncChannelTimbres {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        songKey = c.flexibleString(forKey: .songKey)
        channels = c.flexibleStringDict(forKey: .channels)
        updatedAtMs = c.flexibleInt64(forKey: .updatedAtMs)
        deleted = c.flexibleBool(forKey: .deleted)
        originDeviceId = c.flexibleString(forKey: .originDeviceId)
    }
}

extension SyncPlayback {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        songKey = c.flexibleString(forKey: .songKey)
        lastPlayedAtMs = c.flexibleInt64(forKey: .lastPlayedAtMs)
        resumeSec = c.flexibleDouble(forKey: .resumeSec)
        updatedAtMs = c.flexibleInt64(forKey: .updatedAtMs)
        deleted = c.flexibleBool(forKey: .deleted)
        originDeviceId = c.flexibleString(forKey: .originDeviceId)
    }
}

extension SyncAlias {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        songKey = c.flexibleString(forKey: .songKey)
        alias = c.flexibleString(forKey: .alias)
        updatedAtMs = c.flexibleInt64(forKey: .updatedAtMs)
        deleted = c.flexibleBool(forKey: .deleted)
        originDeviceId = c.flexibleString(forKey: .originDeviceId)
    }
}

extension LibrarySyncPackage {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schema = c.flexibleString(forKey: .schema)
        // version 类型损坏回 -1 走版本不支持报错，
        // 不把坏包误认成当前版本。
        version = (try? c.decodeIfPresent(
            Int.self, forKey: .version)) ?? -1
        exportedAtMs = c.flexibleInt64(forKey: .exportedAtMs)
        deviceId = c.flexibleString(forKey: .deviceId)
        favorites = c.flexibleArray(
            SyncFavorite.self, forKey: .favorites)
        playlists = c.flexibleArray(
            SyncPlaylist.self, forKey: .playlists)
        channelTimbres = c.flexibleArray(
            SyncChannelTimbres.self, forKey: .channelTimbres)
        playback = c.flexibleArray(
            SyncPlayback.self, forKey: .playback)
        aliases = c.flexibleArray(
            SyncAlias.self, forKey: .aliases)
    }
}

/// 导入/合并结果报告：UI 必须把未匹配与警告如实给用户看。
struct LibrarySyncReport: Equatable {
    var favoritesApplied = 0
    var playlistsAlive = 0
    /// 真正回写进本机歌单存储（playlists.v1）的歌单数；
    /// playlistsAlive 是合并包内活歌单数，两者不等时
    /// summaryText 必须明示差额，不报假成功（P1）。
    var playlistsApplied = 0
    var timbresApplied = 0
    var playbackApplied = 0
    var aliasesApplied = 0
    /// 未能自动应用到本机曲目的条目标签（文件名+指纹短码；
    /// 含同名歧义/同名异曲冲突，条目已保留，未丢弃）。
    var unmatchedTrackKeys: [String] = []
    /// 本机没有对应 sf2 文件的可移植音色 id（条目已保留）。
    var unmatchedTimbreIds: [String] = []
    var warnings: [String] = []

    /// 三处导入提示共用回执（分享打开/设置页/根容器）：
    /// warnings 与未匹配一律明示，有未自动应用项时
    /// 不写「合并完成」假成功。列表过长截断并报总数。
    var summaryText: String {
        func capped(_ items: [String]) -> String {
            let shown = items.prefix(10).joined(separator: "、")
            return items.count > 10
                ? shown + "…等 \(items.count) 项" : shown
        }
        let issues = warnings.count + unmatchedTrackKeys.count
            + unmatchedTimbreIds.count
            + max(playlistsAlive - playlistsApplied, 0)
        var lines: [String] = []
        lines.append(
            (issues > 0
                ? "同步包已合并，但有 \(issues) 项未自动应用"
                    + "（条目已保留，未丢弃）："
                : "同步包合并完成：")
                + "收藏 \(favoritesApplied)、"
                + "歌单 \(playlistsApplied)/\(playlistsAlive)、"
                + "每轨音色 \(timbresApplied)、"
                + "播放记忆 \(playbackApplied)、"
                + "别名 \(aliasesApplied)")
        if playlistsAlive > playlistsApplied {
            lines.append("歌单有 \(playlistsAlive - playlistsApplied) 个"
                + "未回写本机（超上限或落盘失败），"
                + "条目保留在同步状态。")
        }
        if !unmatchedTrackKeys.isEmpty {
            lines.append("未匹配曲目 \(unmatchedTrackKeys.count) 首"
                + "（本机没有或同名无法消歧）："
                + capped(unmatchedTrackKeys))
        }
        if !unmatchedTimbreIds.isEmpty {
            lines.append("未匹配音色 \(unmatchedTimbreIds.count) 个"
                + "（本机没有对应 sf2）："
                + capped(unmatchedTimbreIds))
        }
        if !warnings.isEmpty {
            lines.append("警告：\n"
                + warnings.prefix(10)
                    .joined(separator: "\n")
                + (warnings.count > 10
                    ? "\n…另有 \(warnings.count - 10) 条警告"
                    : ""))
        }
        return lines.joined(separator: "\n")
    }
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
    /// 音符盒音色可移植 id（旧引擎常量值，协议字面量不变）。
    static let noteBlockTimbreID = "noteblock"

    /// 指纹键解析结果；fingerprint 为内容哈希或元数据哈希。
    struct TrackKeyParts {
        let fingerprint: String
        let sizeBytes: Int64
        let durationMs: Int64
        let noteCount: Int
        let channelCount: Int
        let fileName: String
        /// true = 文件不可读时的元数据指纹（v2m），非内容哈希。
        let metaOnly: Bool
    }

    /// 本机 id / 路径 -> 文件名（旧版纯文件名键、音色文件名提取）。
    /// 新条目一律用 fingerprintKey。
    static func legacyFileName(of localID: String) -> String {
        (localID as NSString).lastPathComponent
            .components(separatedBy: "\\").last ?? localID
    }

    /// 曲目的文件名 / 截断名 / v2 指纹键：一律委托
    /// CoreSyncKeys（与安卓逐字一致、共用内容哈希缓存），
    /// 本文件只做解析校验与消歧，不另算一套指纹。
    static func fileName(of track: CoreTrack) -> String {
        CoreSyncKeys.fileName(of: track)
    }

    static func namePart(of track: CoreTrack) -> String {
        CoreSyncKeys.namePart(of: track)
    }

    /// 会读文件算哈希：调用方须在后台线程（现设置页主线程
    /// 调用靠 CoreSyncKeys 缓存免重读）。文件被删/不可读/
    /// 超上限时自动退 v2m 元数据指纹。
    static func fingerprintKey(of track: CoreTrack) -> String {
        CoreSyncKeys.fingerprintKey(of: track)
    }

    private static func durationMs(of track: CoreTrack) -> Int64 {
        guard track.duration.isFinite, track.duration > 0 else { return 0 }
        // 与安卓 roundToLong 同为四舍五入；钳上限防 Int64 trap
        return Int64(min((track.duration * 1000).rounded(),
                         9.0e18))
    }

    private static func fileSize(of url: URL) -> Int64 {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))
            .flatMap { $0.fileSize }
        return max(Int64(size ?? 0), 0)
    }

    /// 解析指纹键；旧纯文件名键返回 nil。文件名段可含冒号
    /// （split 上限 7 段，与安卓 split(limit=7) 一致）。
    static func parseTrackKey(_ key: String) -> TrackKeyParts? {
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
        return TrackKeyParts(
            fingerprint: fingerprint, sizeBytes: size,
            durationMs: durationMs, noteCount: Int(notes),
            channelCount: Int(channels), fileName: name,
            metaOnly: metaOnly)
    }

    static func isFingerprintKey(_ key: String) -> Bool {
        parseTrackKey(key) != nil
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
    static func isValidTrackKey(_ key: String) -> Bool {
        if key.utf16.count > LibrarySyncProtocol.maxNameChars {
            return false
        }
        if key.hasPrefix("v2:") || key.hasPrefix("v2m:") {
            return parseTrackKey(key) != nil
        }
        return isValidLegacyName(key)
    }

    /// 报告展示标签：文件名（指纹键附短码，同名异曲可区分）。
    static func displayLabel(of key: String) -> String {
        guard let parts = parseTrackKey(key) else { return key }
        return "\(parts.fileName)（指纹 \(parts.fingerprint.prefix(8))）"
    }

    /// 元数据回退匹配判定：文件名已相同的前提下，音符数/
    /// 通道数相等且时长差 ≤1s 才认作同一首（重编码/改
    /// 元数据）。空曲（无音符无通道）额外要求字节数相等，
    /// 防同名空文件串认。与安卓 metaCompatible 一致。
    static func metaCompatible(_ parts: TrackKeyParts,
                               track: CoreTrack) -> Bool {
        if parts.noteCount != max(track.noteCount, 0) { return false }
        if parts.channelCount != max(track.channelCount, 0) {
            return false
        }
        // 差值防 Int64 溢出 trap（手改包可给天文时长）
        let localMs = durationMs(of: track)
        let diff = parts.durationMs >= localMs
            ? parts.durationMs - localMs : localMs - parts.durationMs
        if diff > 1000 { return false }
        if parts.noteCount == 0 && parts.channelCount == 0 {
            let localSize = fileSize(of: track.url)
            if parts.sizeBytes <= 0 || localSize != parts.sizeBytes {
                return false
            }
        }
        return true
    }

    /// 本机音色 id -> 可移植 id。幂等：可移植形式再转换
    /// 不变（透传往返不漂移）。本机形式兼容旧绝对路径 /
    /// 含 .sf2 文件名 / Core 裸 id（文件名去扩展名）。
    static func portableTimbreID(_ localID: String) -> String {
        if localID == noteBlockTimbreID { return localID }
        if localID == "builtin" { return "builtin-generaluser-gs" }
        if localID.hasPrefix("builtin-") { return localID }
        if localID.hasPrefix("custom:") {
            return "file:" + String(localID.dropFirst("custom:".count))
        }
        if localID.hasPrefix("file:") { return localID }
        let name = legacyFileName(of: localID)
        if name.lowercased().hasSuffix(".sf2") {
            return "file:" + name
        }
        return "file:" + name + ".sf2"
    }

    /// builtin-* 可移植 id 对应的 Core 音色 id（目录库改名后
    /// 同一库的另一口径；本机有任一口径即算有此库）。
    private static let builtinCoreIDs: [String: String] = [
        "builtin-generaluser-gs": "GeneralUser-GS",
        "builtin-fluidr3mono": "FluidR3Mono_GM",
        "builtin-timgm6mb": CoreSoundFontLocator.builtinID,
    ]

    /// 可移植音色 id -> 本机存储 id；本机没有此库时返回 nil
    /// （调用方保留条目、不剥除现有指定）。localFontIDs 两种
    /// 口径都认：旧 id（builtin-* / 绝对路径）与 Core id
    /// （目录库 id / 文件名去扩展名）。返回值经
    /// portableTimbreID 转换必还原原可移植 id（往返稳定）：
    /// builtin-* 存可移植形式本身，file:* 存命中的本机形式。
    static func localTimbreID(_ portableID: String,
                              localFontIDs: Set<String>) -> String? {
        if portableID == noteBlockTimbreID { return portableID }
        let portable = portableID == "builtin"
            ? "builtin-generaluser-gs" : portableID
        if portable.hasPrefix("builtin-") {
            // 未知 builtin-*（未来版本/手改包）本机没有此库：
            // 返回 nil 走未匹配保留，绝不写进每轨音色、随后
            // 导出误判清空写墓碑把条目删掉。
            if localFontIDs.contains(portable) { return portable }
            if let coreID = builtinCoreIDs[portable],
               localFontIDs.contains(coreID) {
                return portable
            }
            return nil
        }
        if portable.hasPrefix("file:") {
            let fileName = String(portable.dropFirst("file:".count))
            let bare = (fileName as NSString).deletingPathExtension
            return localFontIDs.first {
                legacyFileName(of: $0) == fileName || $0 == bare
            }
        }
        return nil
    }

    static func isValidTimbreID(_ id: String) -> Bool {
        guard !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              id.utf16.count <= LibrarySyncProtocol.maxNameChars
        else { return false }
        if id == noteBlockTimbreID { return true }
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

    private static func encodedData(
        _ pkg: LibrarySyncPackage) throws -> Data {
        var sorted = pkg
        sorted.favorites.sort { $0.songKey < $1.songKey }
        sorted.playlists.sort { $0.id < $1.id }
        sorted.channelTimbres.sort { $0.songKey < $1.songKey }
        sorted.playback.sort { $0.songKey < $1.songKey }
        sorted.aliases.sort { $0.songKey < $1.songKey }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(sorted)
    }

    static func encode(_ pkg: LibrarySyncPackage) throws -> String {
        let data = try encodedData(pkg)
        // 编码即查 2 MB 上限（6d P1-4）：超限当场报错，
        // 不产出自己 decode 不回、云端存了也拉不回的包。
        guard data.count <= LibrarySyncProtocol.maxPackageBytes else {
            throw LibrarySyncError.message(
                "同步包超过 2 MB 上限（\(ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file))），"
                    + "已拒绝导出/保存。请清理过期条目后重试。")
        }
        return String(decoding: data, as: UTF8.self)
    }

    /// 2 MB 砖化清理路径（数据止血）：先清超过保留期
    /// 的墓碑，仍超限则按时间从旧到新分批清墓碑直至
    /// 装得下——墓碑只增不减时旧版 saveState 永远抛
    /// 超限、导出/导入/云同步全砖且无清理入口
    /// （pruneTombstones 此前零调用）。活条目永不清：
    /// 活条目本身超 2 MB 时原样返回由 encode 如实
    /// 报错，不静默丢用户数据。清墓碑的代价是超期
    /// 未同步的旧设备可能复活已删条目，保留期
    /// 180 天内的墓碑只在装不下时才动最旧的。
    static func prunedToFit(
        _ pkg: LibrarySyncPackage,
        nowMs: Int64 = LibrarySyncClock.nowMs()
    ) -> LibrarySyncPackage {
        var result = LibrarySyncMerge.pruneTombstones(
            pkg,
            beforeMs: nowMs
                - LibrarySyncProtocol.tombstoneRetentionMs)
        func fits(_ candidate: LibrarySyncPackage) -> Bool {
            (try? encodedData(candidate).count)
                .map { $0 <= LibrarySyncProtocol.maxPackageBytes }
                ?? false
        }
        while !fits(result) {
            // 全部墓碑按时间排序，删最旧一半（至少 1 条）
            var tombstones: [(Int64, String, String)] = []
            for entry in result.favorites where entry.deleted {
                tombstones.append(
                    (entry.updatedAtMs, "fav", entry.songKey))
            }
            for entry in result.playlists where entry.deleted {
                tombstones.append(
                    (entry.updatedAtMs, "pl", entry.id))
            }
            for entry in result.channelTimbres where entry.deleted {
                tombstones.append(
                    (entry.updatedAtMs, "tim", entry.songKey))
            }
            for entry in result.playback where entry.deleted {
                tombstones.append(
                    (entry.updatedAtMs, "pb", entry.songKey))
            }
            for entry in result.aliases where entry.deleted {
                tombstones.append(
                    (entry.updatedAtMs, "alias", entry.songKey))
            }
            guard !tombstones.isEmpty else { break }
            tombstones.sort { $0.0 < $1.0 }
            let removeCount = max(1, tombstones.count / 2)
            var removeKeys: [String: Set<String>] = [:]
            for (_, kind, key) in tombstones.prefix(removeCount) {
                removeKeys[kind, default: []].insert(key)
            }
            result.favorites.removeAll {
                $0.deleted
                    && (removeKeys["fav"]?.contains($0.songKey)
                        ?? false)
            }
            result.playlists.removeAll {
                $0.deleted
                    && (removeKeys["pl"]?.contains($0.id)
                        ?? false)
            }
            result.channelTimbres.removeAll {
                $0.deleted
                    && (removeKeys["tim"]?.contains($0.songKey)
                        ?? false)
            }
            result.playback.removeAll {
                $0.deleted
                    && (removeKeys["pb"]?.contains($0.songKey)
                        ?? false)
            }
            result.aliases.removeAll {
                $0.deleted
                    && (removeKeys["alias"]?.contains($0.songKey)
                        ?? false)
            }
        }
        return result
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

    static func dedupeAliases(
        _ entries: [SyncAlias]) -> [SyncAlias] {
        dedupe(entries, key: \.songKey,
               updatedAt: \.updatedAtMs, deleted: \.deleted,
               origin: \.originDeviceId) { $0.alias }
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
    static func decode(
        _ text: String,
        nowMs: Int64 = LibrarySyncClock.nowMs(),
        maxBytes: Int = LibrarySyncProtocol.maxPackageBytes)
        throws -> LibrarySyncPackage {
        // 外部包严格 2 MB；本机状态读回放宽（调用方
        // 传大上限）：状态已超限时若按外部口径拒绝，
        // loadState 进损坏闸门砖化且清理路径永远
        // 走不到。读回后 saveState 经 prunedToFit
        // 清墓碑收回上限内。
        guard text.utf8.count <= maxBytes else {
            throw LibrarySyncError.message("同步包超过 2 MB 上限，已拒绝导入。")
        }
        let raw: LibrarySyncPackage
        do {
            raw = try JSONDecoder().decode(
                LibrarySyncPackage.self, from: Data(text.utf8))
        } catch {
            throw LibrarySyncError.message("同步包文件损坏或格式不对，请重新导出再导入。")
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
            .filter { LibrarySyncKeys.isValidTrackKey($0.songKey) }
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
                    .prefix(LibrarySyncProtocol.maxPlaylistTracks)
                    .filter {
                        LibrarySyncKeys.isValidTrackKey($0)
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
            .filter { LibrarySyncKeys.isValidTrackKey($0.songKey) }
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
            .filter { LibrarySyncKeys.isValidTrackKey($0.songKey) }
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
        pkg.aliases = dedupeAliases(Array(raw.aliases
            .prefix(LibrarySyncProtocol.maxEntries)
            .filter { LibrarySyncKeys.isValidTrackKey($0.songKey) }
            .compactMap { entry -> SyncAlias? in
                let alias = clip(entry.alias.trimmingCharacters(
                    in: .whitespacesAndNewlines))
                // 非墓碑空别名拒绝（同音色空 channels 口径）：
                // 正常导出永不产生，留着会在 apply 时清本地别名。
                if !entry.deleted && alias.isEmpty { return nil }
                return SyncAlias(
                    songKey: entry.songKey,
                    alias: entry.deleted ? "" : alias,
                    updatedAtMs: clampTs(entry.updatedAtMs),
                    deleted: entry.deleted,
                    originDeviceId: clip(entry.originDeviceId))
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

    /// 胜负判定全序（与 dedupe 同序）：updatedAtMs 大者
    /// 胜；同刻墓碑胜存活；再同 originDeviceId 大者胜；
    /// 最后内容规范串大者胜。缺内容决胜时同刻同源
    /// （同设备两份副本/origin 皆空）内容不同的条目
    /// 按合并方向各胜一边，merge(A,B) != merge(B,A)
    /// 永不收敛、每次同步来回翻。
    private static func pick<T>(
        local: T?,
        remote: T,
        updatedAt: (T) -> Int64,
        deleted: (T) -> Bool,
        origin: (T) -> String,
        content: (T) -> String
    ) -> T {
        guard let local else { return remote }
        if updatedAt(remote) != updatedAt(local) {
            return updatedAt(remote) > updatedAt(local) ? remote : local
        }
        if deleted(remote) != deleted(local) {
            return deleted(remote) ? remote : local
        }
        if origin(remote) != origin(local) {
            return origin(remote) > origin(local) ? remote : local
        }
        return content(remote) > content(local) ? remote : local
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
                origin: \.originDeviceId) {
                "\($0.songKey)|\($0.deleted)"
            }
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
                origin: \.originDeviceId) {
                "\($0.name)|\($0.createdAtMs)|"
                    + $0.songKeys.joined(separator: ",")
            }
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
                origin: \.originDeviceId) { entry in
                entry.channels.keys.sorted()
                    .map { "\($0)=\(entry.channels[$0] ?? "")" }
                    .joined(separator: ",")
            }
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
                origin: \.originDeviceId) {
                "\($0.lastPlayedAtMs)|\($0.resumeSec)"
            }
        }
        var aliases = Dictionary(
            LibrarySyncCodec.dedupeAliases(local.aliases)
                .map { ($0.songKey, $0) },
            uniquingKeysWith: { first, _ in first })
        for entry in LibrarySyncCodec.dedupeAliases(
            remote.aliases) {
            aliases[entry.songKey] = pick(
                local: aliases[entry.songKey], remote: entry,
                updatedAt: \.updatedAtMs, deleted: \.deleted,
                origin: \.originDeviceId) { $0.alias }
        }
        return LibrarySyncPackage(
            exportedAtMs: max(local.exportedAtMs, remote.exportedAtMs),
            deviceId: local.deviceId,
            favorites: favorites.values.sorted { $0.songKey < $1.songKey },
            playlists: playlists.values.sorted { $0.id < $1.id },
            channelTimbres: timbres.values.sorted { $0.songKey < $1.songKey },
            playback: playback.values.sorted { $0.songKey < $1.songKey },
            aliases: aliases.values.sorted { $0.songKey < $1.songKey })
    }

    /// 清理过期墓碑（导出对账/prunedToFit 自动调用；
    /// 清后超期未同步的旧设备可能复活已删条目）。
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
        result.aliases = pkg.aliases.filter {
            !$0.deleted || $0.updatedAtMs >= beforeMs
        }
        return result
    }
}

// MARK: - 05 本地同步状态 + 导出对账 + 导入应用

/// 同步状态唯一读写方。状态键与 CoreLibrary 记忆键分开：
///  - 状态包（墓碑/播放列表/孤儿条目）：librarySyncStateV1
///  - 设备 id：librarySyncDeviceId（随机 UUID，非账号）
/// 收藏/最近/断点/别名以 CoreLibrary 同键为准
/// （favSongs/lastPlayedSongs/resumeSongs/librarySongAliases，
/// 格式见 CoreLibrary：[String] / [String: Double] 秒 /
/// [String: Double] 秒 / [String: String]，键均为曲目文件名 id），
/// 本对象导出时直读对账、导入时直写落盘，调用方随后
/// library.reload() 刷新内存。每轨音色指定存
/// channelTimbresV1（JSON [曲目 id: [通道: 音色 id]]），
/// 本文件内联读写透传，不依赖旧 Store。
extension Notification.Name {
    /// 同步状态损坏闸门置位/解除（恢复视图据此刷新，
    /// 设置页开着时损坏发生也能立刻出现恢复出口）。
    static let librarySyncCorruptGateChanged =
        Notification.Name("librarySyncCorruptGateChanged")
}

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

    /// nonisolated：恢复视图 body/初始化直接读，
    /// UserDefaults 本身线程安全。
    nonisolated static var isCorruptGateActive: Bool {
        UserDefaults.standard.bool(
            forKey: "librarySyncStateCorruptV1")
    }

    private static func postCorruptGateChanged() {
        NotificationCenter.default.post(
            name: .librarySyncCorruptGateChanged, object: nil)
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
                      String(decoding: data, as: UTF8.self),
                      maxBytes: 64 * 1024 * 1024)
            else { continue }
            defaults.set(data, forKey: stateKey)
            defaults.removeObject(forKey: corruptGateKey)
            postCorruptGateChanged()
            _ = pkg
            return
        }
        throw LibrarySyncError.message(
            "没有可用的同步状态备份（备份也已损坏或不存在），"
                + "只能确认重置。")
    }

    /// 确认重置：先备份现状态原文，再清状态/已应用标记并
    /// 解除闸门。丢本机播放列表与墓碑（收藏/音色/断点/别名
    /// 在各自键里，不受影响，导出对账会重新生成）。
    static func confirmResetCorruptState() throws {
        let defaults = UserDefaults.standard
        if let data = defaults.data(forKey: stateKey), !data.isEmpty {
            CorruptDataBackup.backup(key: stateKey, data: data)
        }
        defaults.removeObject(forKey: stateKey)
        defaults.removeObject(forKey: appliedKey)
        defaults.removeObject(forKey: corruptGateKey)
        postCorruptGateChanged()
    }

    private static func appliedMarker(_ kind: String, _ songKey: String,
                                      _ updatedAtMs: Int64) -> String {
        "\(kind)|\(songKey)|\(updatedAtMs)"
    }

    private static func loadApplied() -> Set<String> {
        // SEC4：类型损坏先备份原文再回空/抢救。
        Set(CorruptDataBackup.loadStringArray(key: appliedKey))
    }

    /// 变更时间戳：不小于 now 且严格大于旧戳，
    /// 本地时钟回拨/同毫秒连改也不让新改动输给旧条目。
    private static func nextStamp(existing: Int64,
                                  now: Int64) -> Int64 {
        existing >= Int64.max - 1
            ? existing : max(now, existing + 1)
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
        for entry in pkg.aliases {
            valid.insert(appliedMarker("alias", entry.songKey,
                                       entry.updatedAtMs))
        }
        // 歌单已回写标记（P1）：区分「远端歌单从未
        // 回写本机」与「已回写后用户本地删除」，后者
        // 导出对账才写墓碑传播删除。
        for entry in pkg.playlists {
            valid.insert(appliedMarker("pl", entry.id,
                                       entry.updatedAtMs))
        }
        CorruptDataBackup.setUnlessBlocked(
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
            // 本机状态放宽大小上限读回：已超 2 MB 的
            // 状态若按外部包口径拒绝会进损坏闸门砖化，
            // 墓碑清理路径永远走不到；读回后下一次
            // saveState 经 prunedToFit 收回上限内。
            var pkg = try LibrarySyncCodec.decode(
                String(decoding: data, as: UTF8.self),
                maxBytes: 64 * 1024 * 1024)
            pkg.deviceId = deviceId()
            return pkg
        } catch {
            // 状态损坏：备份 .bak + 置持久闸门再回空状态。
            // 空状态只供只读展示，导出/导入/回推全被闸门拦
            // （见 corruptGateKey），不扩散覆盖他端。
            // 恢复出口 LibrarySyncCorruptRecoveryView
            // 自带最小视图，设置页一行接线即可达。
            CorruptDataBackup.backup(key: stateKey, data: data)
            let wasActive = isCorruptGateActive
            UserDefaults.standard.set(true, forKey: corruptGateKey)
            if !wasActive { postCorruptGateChanged() }
            return LibrarySyncPackage(exportedAtMs: 0, deviceId: deviceId())
        }
    }

    /// 落盘失败必须抛错（6d P0-3）：编码失败/超 2 MB/闸门
    /// 中一律 throw，调用方中止后续应用，不假装已保存。
    static func saveState(_ pkg: LibrarySyncPackage) throws {
        try requireNoCorruptGate()
        // 落盘前清过期/超限墓碑（prunedToFit）：墓碑
        // 只增不减撑爆 2 MB 后旧版每次保存都抛超限
        // 砖化且无清理入口。活条目本身超限仍如实抛。
        let fitted = LibrarySyncCodec.prunedToFit(pkg)
        let text = try LibrarySyncCodec.encode(fitted)
        UserDefaults.standard.set(Data(text.utf8), forKey: stateKey)
    }

    // -- 本机曲目索引与键消歧（与安卓索引消歧逐项一致） --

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
    private struct TrackIndex {
        let keyByLocalID: [String: String]
        private let byKey: [String: [CoreTrack]]
        private let byFingerprint: [String: [CoreTrack]]
        private let byExactName: [String: [CoreTrack]]
        private let byNamePart: [String: [CoreTrack]]

        init(tracks: [CoreTrack]) {
            var keys: [String: String] = [:]
            for track in tracks {
                keys[track.id] = LibrarySyncKeys.fingerprintKey(of: track)
            }
            keyByLocalID = keys
            byKey = Dictionary(grouping: tracks) { keys[$0.id] ?? "" }
            byFingerprint = Dictionary(grouping: tracks) {
                LibrarySyncKeys.parseTrackKey(keys[$0.id] ?? "")?
                    .fingerprint ?? ""
            }
            byExactName = Dictionary(grouping: tracks) {
                LibrarySyncKeys.fileName(of: $0)
            }
            byNamePart = Dictionary(grouping: tracks) {
                LibrarySyncKeys.namePart(of: $0)
            }
        }

        /// iOS CoreTrack.id=文件名，同名拷贝同 id，去重防重复应用。
        private static func uniqueIDs(_ tracks: [CoreTrack]) -> [String] {
            var seen = Set<String>()
            return tracks.map(\.id).filter { seen.insert($0).inserted }
        }

        func resolve(_ key: String) -> Resolution {
            guard let parts = LibrarySyncKeys.parseTrackKey(key) else {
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
                LibrarySyncKeys.metaCompatible(parts, track: $0)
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
        _ pkg: LibrarySyncPackage, index: TrackIndex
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
        transformed.aliases = pkg.aliases.map {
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
        for entry in original.aliases {
            translate("alias", entry.songKey, entry.updatedAtMs)
        }
        return result
    }

    // -- 播放列表 CRUD（P1 接通：同步状态与 UI 歌单
    //    playlists.v1 双向写穿，不再只活在同步状态里） --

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
                LibrarySyncKeys.isValidTrackKey($0) && seen.insert($0).inserted
            },
            createdAtMs: existing?.createdAtMs ?? now,
            // nextStamp：同毫秒删后重建/时钟回拨时
            // 新条目也严格大于墓碑，不被删除压回复活失败。
            updatedAtMs: existing.map {
                nextStamp(existing: $0.updatedAtMs, now: now)
            } ?? now,
            deleted: false,
            originDeviceId: deviceId())
        state.playlists.removeAll { $0.id == entry.id }
        state.playlists.append(entry)
        // 回写 UI 歌单（指纹键 -> 文件名条目，未匹配
        // 保留文件名，文件回来即恢复显示）。
        // 落盘顺序 UI 先行：UI 落盘失败如实抛错且
        // 同步状态不动（旧版先存状态再写 UI，失败
        // 报了错但歌单已进同步状态、会扩散他端并
        // 在下次导入复活本机）；状态保存失败则回滚
        // UI 到原样，不留半成品。
        let store = UI2PlaylistStore.shared
        store.reload()
        let previousPlaylists = store.playlists
        var trackSeen = Set<String>()
        let core = UI2Playlist(
            id: entry.id,
            name: String(entry.name
                .prefix(UI2PlaylistStore.maxName)),
            trackIDs: entry.songKeys
                .map {
                    LibrarySyncKeys.parseTrackKey($0)?.fileName
                        ?? $0
                }
                .filter { trackSeen.insert($0).inserted },
            createdAt: Double(entry.createdAtMs) / 1000)
        let next = store.playlists
            .filter { $0.id != entry.id } + [core]
        guard store.replaceAll(next) else {
            throw LibrarySyncError.message(
                "歌单落盘失败（本机歌单存储不可写），"
                    + "未保存，请重试。")
        }
        do {
            try saveState(state)
        } catch {
            _ = store.replaceAll(previousPlaylists)
            throw error
        }
        var applied = loadApplied()
        applied.insert(appliedMarker(
            "pl", entry.id, entry.updatedAtMs))
        saveApplied(applied, pkg: state)
        return entry
    }

    /// 删列表 = 写墓碑（不是抹掉），否则另一台设备会把它同步回来。
    /// 本机不存在的 id 也写墓碑：远端副本之后同步进来
    /// 时能被压住，不复活。UI 歌单同步删除，免导出
    /// 对账以 UI 现状为准把歌单复活。
    static func deletePlaylist(id: String) throws {
        try requireNoCorruptGate()
        var state = loadState()
        let now = LibrarySyncClock.nowMs()
        var entry = state.playlists.first { $0.id == id }
            ?? SyncPlaylist(
                id: id, name: "已删除列表", songKeys: [],
                createdAtMs: now, updatedAtMs: now,
                deleted: true, originDeviceId: deviceId())
        entry.songKeys = []
        entry.updatedAtMs = nextStamp(
            existing: entry.updatedAtMs, now: now)
        entry.deleted = true
        entry.originDeviceId = deviceId()
        state.playlists.removeAll { $0.id == id }
        state.playlists.append(entry)
        // UI 先删并验落盘：旧版 store.delete 忽略
        // 落盘失败报成功，UI 歌单还在，下次导出
        // 对账把墓碑翻回活条目（删除复活）。
        // UI 删除成功后状态保存失败：导出对账凭
        // 已应用标记仍会写墓碑，删除不丢。
        let store = UI2PlaylistStore.shared
        store.reload()
        let remaining = store.playlists
            .filter { $0.id != id }
        if remaining.count != store.playlists.count,
           !store.replaceAll(remaining) {
            throw LibrarySyncError.message(
                "歌单删除落盘失败（本机歌单存储不可写），"
                    + "未删除，请重试。")
        }
        try saveState(state)
    }

    /// 显式记录收藏变化（UI 接线后调用，时间戳才准；未接线时靠导出对账）。
    /// songKey 须为指纹键（见 LibrarySyncKeys.fingerprintKey）；
    /// 拿得到 CoreTrack 时优先用上方重载生成，免传旧文件名键。
    static func markFavorite(track: CoreTrack, favorite: Bool) throws {
        try markFavorite(
            songKey: LibrarySyncKeys.fingerprintKey(of: track),
            favorite: favorite)
    }

    static func markFavorite(songKey: String, favorite: Bool) throws {
        try requireNoCorruptGate()
        guard LibrarySyncKeys.isValidTrackKey(songKey) else { return }
        var state = loadState()
        let now = LibrarySyncClock.nowMs()
        let existing = state.favorites
            .first { $0.songKey == songKey }
        // nextStamp：同毫秒取消后重收藏时新条目
        // 严格大于墓碑（同刻墓碑胜存活，裸 now
        // 会让重收藏被自己的墓碑压掉）。
        let stamp = existing.map {
            nextStamp(existing: $0.updatedAtMs, now: now)
        } ?? now
        state.favorites.removeAll { $0.songKey == songKey }
        state.favorites.append(SyncFavorite(
            songKey: songKey,
            updatedAtMs: stamp,
            deleted: !favorite,
            originDeviceId: deviceId()))
        try saveState(state)
        var applied = loadApplied()
        applied.insert(appliedMarker("fav", songKey, stamp))
        saveApplied(applied, pkg: state)
    }

    // -- CoreLibrary 同键直读直写（键/格式与 CoreLibrary 一致） --

    private static func loadFavoriteIDs() -> Set<String> {
        // SEC4：损坏先备份原文再回空/逐条抢救。
        Set(CorruptDataBackup.loadStringArray(key: "favSongs"))
    }

    /// [曲目 id: 秒] 字典；NaN/Inf/负值/超上限不入（同
    /// CoreLibrary init 过滤，防污染同步导出与换算 trap）。
    /// SEC4：类型损坏先备份原文再逐条抢救。
    private static func loadSecondsDict(
        _ key: String, maxValue: Double) -> [String: Double] {
        CorruptDataBackup.loadSecondsDict(
            key: key, maxValue: maxValue)
    }

    private static func loadAliasesByID() -> [String: String] {
        CorruptDataBackup.loadStringDict(
            key: "librarySongAliases")
    }

    // -- 每轨音色指定 channelTimbresV1 内联读写（透传存储层） --
    // 格式与旧版一致：JSON [曲目 id: [通道 "0"..."15": 音色 id]]。
    // Core 无每轨音色功能，本层只保证旧字段往返不丢、墓碑可清。

    private static let timbreKey = "channelTimbresV1"

    /// nil = 有数据但损坏（调用方决定备份修复或放弃）；
    /// 无数据返回空表。
    private static func loadTimbreRoot() -> [String: [String: String]]? {
        guard let data = UserDefaults.standard.data(forKey: timbreKey)
        else { return [:] }
        return try? JSONDecoder().decode(
            [String: [String: String]].self, from: data)
    }

    @discardableResult
    private static func saveTimbreRoot(
        _ root: [String: [String: String]]) -> Bool {
        // SEC4：损坏原文备份失败被封锁时不覆盖。
        guard let data = try? JSONEncoder().encode(root) else {
            return false
        }
        return CorruptDataBackup.setUnlessBlocked(
            data, forKey: timbreKey)
    }

    /// 单曲指定（通道号 -> 本机存储 id）；非法通道/空 id 滤除。
    private static func timbres(
        in root: [String: [String: String]],
        trackID: String) -> [Int: String] {
        var result: [Int: String] = [:]
        for (channelKey, timbre) in root[trackID] ?? [:] {
            if let channel = Int(channelKey),
               (0...15).contains(channel), !timbre.isEmpty {
                result[channel] = timbre
            }
        }
        return result
    }

    private static func setTimbres(
        _ timbres: [Int: String], trackID: String,
        in root: inout [String: [String: String]]) {
        let cleaned = Dictionary(uniqueKeysWithValues:
            timbres.filter { (0...15).contains($0.key)
                && !$0.value.isEmpty }
                .map { (String($0.key), $0.value) })
        if cleaned.isEmpty {
            root.removeValue(forKey: trackID)
        } else {
            root[trackID] = cleaned
        }
    }

    /// 导出：先与 CoreLibrary 同键现状对账再编码。
    /// 对账规则（防误判删除）：只有「本机曲库里有这首歌」时，
    /// 缺席才算取消收藏/清空音色/删别名并写墓碑；孤儿/歧义
    /// 条目原样保留。tracks 为本机曲库快照（CoreLibrary.tracks）；
    /// 算指纹键读文件，调用方须后台（现设置页主线程调用靠
    /// CoreSyncKeys 哈希缓存免重读）。
    static func exportPackage(tracks: [CoreTrack]) throws
        -> LibrarySyncPackage {
        try requireNoCorruptGate()
        let now = LibrarySyncClock.nowMs()
        let device = deviceId()
        let index = TrackIndex(tracks: tracks)
        let rawState = loadState()
        let canonical = canonicalize(rawState, index: index)
        let state = canonical.pkg
        let knownKeys = Set(index.keyByLocalID.values)
        let keyByLocalID = index.keyByLocalID

        var applied = translateApplied(
            loadApplied(), original: rawState,
            keyMap: canonical.keyMap)
        // 收藏对账（favSongs）；键存在但类型损坏时读出为空，
        // 此时禁止写取消墓碑（防误判全清），条目原样保留。
        let favoritesReadable = UserDefaults.standard
            .object(forKey: "favSongs") == nil
            || UserDefaults.standard.stringArray(
                forKey: "favSongs") != nil
        let localFavKeys = Set(loadFavoriteIDs()
            .compactMap { keyByLocalID[$0] })
        var favorites = Dictionary(
            state.favorites.map { ($0.songKey, $0) },
            uniquingKeysWith: { first, _ in first })
        for key in localFavKeys {
            if favorites[key] == nil || favorites[key]?.deleted == true {
                // nextStamp：墓碑时间戳在未来（他端时钟
                // 快/同毫秒）时裸 now 的复活条目合并
                // 必输给墓碑，收藏永远恢复不了。
                favorites[key] = SyncFavorite(
                    songKey: key,
                    updatedAtMs: favorites[key].map {
                        nextStamp(existing: $0.updatedAtMs,
                                  now: now)
                    } ?? now,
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
            && favoritesReadable && !localFavKeys.contains(key)
            && applied.contains(appliedMarker(
                "fav", key, entry.updatedAtMs)) {
            var tombstone = entry
            // 墓碑必须 nextStamp：裸 now 在同毫秒/
            // 条目时间戳来自快时钟设备时不大于活
            // 条目，合并后删除被旧活条目压回复活。
            tombstone.updatedAtMs = nextStamp(
                existing: entry.updatedAtMs, now: now)
            tombstone.deleted = true
            tombstone.originDeviceId = device
            favorites[key] = tombstone
        }

        // 每轨音色对账（直读 channelTimbresV1 全量，透传）；
        // 本地表损坏（nil）时整段跳过，状态条目原样保留。
        let localTimbres = loadAllChannelTimbres(
            keyByLocalID: keyByLocalID)
        var timbres = Dictionary(
            state.channelTimbres.map { ($0.songKey, $0) },
            uniquingKeysWith: { first, _ in first })
        for (key, channels) in localTimbres ?? [:] {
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
                    updatedAtMs: existing.map {
                        nextStamp(existing: $0.updatedAtMs,
                                  now: now)
                    } ?? now,
                    deleted: false,
                    originDeviceId: device)
            }
            if let entry = timbres[key] {
                applied.insert(appliedMarker(
                    "tim", key, entry.updatedAtMs))
            }
        }
        for (key, entry) in timbres
        where !entry.deleted && knownKeys.contains(key)
            && localTimbres != nil && localTimbres?[key] == nil
            && applied.contains(appliedMarker(
                "tim", key, entry.updatedAtMs)) {
            var tombstone = entry
            tombstone.channels = [:]
            tombstone.updatedAtMs = nextStamp(
                existing: entry.updatedAtMs, now: now)
            tombstone.deleted = true
            tombstone.originDeviceId = device
            timbres[key] = tombstone
        }

        // 播放记忆对账（lastPlayedSongs/resumeSongs，秒）：
        // 缺席不算删除（prune 也会造成缺席），只 upsert。
        let lastPlayedByID = loadSecondsDict(
            "lastPlayedSongs", maxValue: 4_102_444_800)
        let resumeByID = loadSecondsDict(
            "resumeSongs", maxValue: 30 * 24 * 3600)
        var playback = Dictionary(
            state.playback.map { ($0.songKey, $0) },
            uniquingKeysWith: { first, _ in first })
        for track in tracks {
            guard let key = index.keyByLocalID[track.id] else { continue }
            let lastMs = Int64((lastPlayedByID[track.id] ?? 0) * 1000)
            let resumeSec = resumeByID[track.id] ?? 0
            if lastMs <= 0 && resumeSec < 3 { continue }
            let existing = playback[key]
            // 墓碑后本地仍留旧时刻（旧版回写/手改）：旧时刻
            // 不许把已删播放记忆以 now 复活。墓碑后真重播
            // （lastMs 更新）或新断点（resume>=3，导入墓碑
            // 时已被清）才算新活动。
            if existing?.deleted == true, resumeSec < 3,
               lastMs <= (existing?.updatedAtMs ?? 0) {
                continue
            }
            let resumeChanged = existing == nil
                || existing?.resumeSec != (resumeSec >= 3 ? resumeSec : 0)
            let changed = existing == nil || existing?.deleted == true
                || existing?.lastPlayedAtMs != lastMs || resumeChanged
            if changed {
                // 最近播放时刻本身是可信时间戳；只有断点
                // 变化/墓碑复活才推进到 nextStamp，
                // 免得旧设备首次导出靠 now 压过另一台的
                // 新记录，也免裸 now 输给未来墓碑复活失败。
                let stamp: Int64
                if let existing {
                    stamp = resumeChanged || existing.deleted
                        ? nextStamp(
                            existing: existing.updatedAtMs,
                            now: now)
                        : max(existing.updatedAtMs,
                              min(lastMs, now))
                } else {
                    stamp = lastMs > 0 ? min(lastMs, now) : now
                }
                playback[key] = SyncPlayback(
                    songKey: key,
                    lastPlayedAtMs: lastMs,
                    resumeSec: resumeSec >= 3 ? resumeSec : 0,
                    updatedAtMs: stamp,
                    deleted: false,
                    originDeviceId: device)
            }
        }

        // 别名对账（librarySongAliases）：同收藏的墓碑规则——
        // 只有已应用过的别名在本地缺席才算删除写墓碑，
        // 孤儿条目原样保留。
        let aliasesReadable = UserDefaults.standard
            .object(forKey: "librarySongAliases") == nil
            || UserDefaults.standard.dictionary(
                forKey: "librarySongAliases") as? [String: String] != nil
        var localAliasByKey: [String: String] = [:]
        for (trackID, alias) in loadAliasesByID()
            .sorted(by: { $0.key < $1.key }) {
            guard let key = keyByLocalID[trackID] else { continue }
            let cleaned = String(alias.trimmingCharacters(
                in: .whitespacesAndNewlines)
                .prefix(LibrarySyncProtocol.maxNameChars))
            if !cleaned.isEmpty { localAliasByKey[key] = cleaned }
        }
        var aliases = Dictionary(
            state.aliases.map { ($0.songKey, $0) },
            uniquingKeysWith: { first, _ in first })
        for (key, alias) in localAliasByKey {
            let existing = aliases[key]
            if existing == nil || existing?.deleted == true
                || existing?.alias != alias {
                aliases[key] = SyncAlias(
                    songKey: key, alias: alias,
                    updatedAtMs: existing.map {
                        nextStamp(existing: $0.updatedAtMs,
                                  now: now)
                    } ?? now,
                    deleted: false,
                    originDeviceId: device)
            }
            if let entry = aliases[key] {
                applied.insert(appliedMarker(
                    "alias", key, entry.updatedAtMs))
            }
        }
        for (key, entry) in aliases
        where !entry.deleted && knownKeys.contains(key)
            && aliasesReadable && localAliasByKey[key] == nil
            && applied.contains(appliedMarker(
                "alias", key, entry.updatedAtMs)) {
            var tombstone = entry
            tombstone.alias = ""
            tombstone.updatedAtMs = nextStamp(
                existing: entry.updatedAtMs, now: now)
            tombstone.deleted = true
            tombstone.originDeviceId = device
            aliases[key] = tombstone
        }

        // 歌单对账（P1）：UI 歌单 playlists.v1 转指纹键
        // 并入状态。曲目本机有曲 -> 指纹键；本机缺曲
        // （已删/未导入）-> 沿用状态条目同文件名既有键，
        // 没有则退旧纯文件名键，条目保留不丢。
        let playlistStore = UI2PlaylistStore.shared
        playlistStore.reload()
        let corePlaylists = playlistStore.playlists
        var playlists = Dictionary(
            state.playlists.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first })
        let corePlaylistIDs = Set(corePlaylists.map(\.id))
        for core in corePlaylists {
            let existing = playlists[core.id]
            var convertedKeys: [String] = []
            for trackID in core.trackIDs {
                let trimmedID = trackID.trimmingCharacters(
                    in: .whitespacesAndNewlines)
                guard !trimmedID.isEmpty else { continue }
                let key = keyByLocalID[trimmedID]
                    ?? existing?.songKeys.first { candidate in
                        (LibrarySyncKeys.parseTrackKey(candidate)?
                            .fileName ?? candidate) == trimmedID
                    }
                    ?? (LibrarySyncKeys.isValidTrackKey(trimmedID)
                        ? trimmedID : nil)
                guard let key,
                      !convertedKeys.contains(key) else { continue }
                convertedKeys.append(key)
            }
            // 保留无法在 UI 歌单表示的既有键，原位合并
            // （数据止血）：同名异曲（回写时不进 UI）、
            // UI 表示与前键撞名被去重的、超 UI 曲目上限
            // 被截断的（按既有顺序中可表示键的位次判定，
            // 位次在上限内却不在 UI 的是用户真移除，
            // 删除正常传播）。旧版两病：①保留键一律
            // 追加队尾，顺序漂移使每次导出都判「已变」
            // 盖新时间戳，压过他端真实编辑；②歌单超
            // 1000 首时全部既有键无条件保留，用户在
            // UI 删掉的曲也保留，删除永不传播。
            if let existing, !existing.deleted {
                let convertedSet = Set(convertedKeys)
                var retained = Set<String>()
                var representableRank = 0
                var seenRepresentations = Set<String>()
                for key in existing.songKeys {
                    let resolution = index.resolve(key)
                    let representation: String?
                    switch resolution.kind {
                    case .matched, .fallback:
                        representation =
                            resolution.localIDs.first
                    case .ambiguous, .unmatched:
                        representation = LibrarySyncKeys
                            .parseTrackKey(key)?.fileName ?? key
                    case .nameConflict:
                        representation = nil
                    }
                    guard let representation else {
                        if !convertedSet.contains(key) {
                            retained.insert(key)
                        }
                        continue
                    }
                    representableRank += 1
                    let collides = !seenRepresentations
                        .insert(representation).inserted
                    if !convertedSet.contains(key),
                       collides
                        || representableRank
                            > UI2PlaylistStore.maxTracks {
                        retained.insert(key)
                    }
                }
                if !retained.isEmpty {
                    // 原位合并：保留键留在既有位置，
                    // UI 可见键按 UI 顺序依次填入其余
                    // 槽位（用户重排/增删如实反映，
                    // 新增键补在队尾）；未变时结果与
                    // 既有顺序逐字一致，不盖时间戳。
                    var queue = convertedKeys
                    var merged: [String] = []
                    for key in existing.songKeys {
                        if retained.contains(key) {
                            merged.append(key)
                        } else if !queue.isEmpty {
                            merged.append(queue.removeFirst())
                        }
                    }
                    merged.append(contentsOf: queue)
                    var seen = Set<String>()
                    convertedKeys = merged
                        .filter { seen.insert($0).inserted }
                        .prefix(
                            LibrarySyncProtocol.maxPlaylistTracks)
                        .map { $0 }
                }
            }
            let createdAtMs = core.createdAt.isFinite
                ? Int64(min(max(core.createdAt * 1000, 0),
                            9.0e15).rounded())
                : 0
            // UI 歌单名上限 60、协议 512：未改名时沿用
            // 状态完整名，不因回写截断把长名改短扩散。
            let name: String
            if let existing, !existing.deleted,
               existing.name.count > core.name.count,
               String(existing.name
                   .prefix(UI2PlaylistStore.maxName)) == core.name {
                name = existing.name
            } else {
                name = core.name
            }
            // createdAtMs 既有非零时以既有为准（下方
            // 写入也保留既有值）：UI 的 Double 秒与
            // 状态毫秒互转有舍入差时，旧版每次导出
            // 都判「已变」盖新时间戳压过他端编辑。
            let unchanged = existing != nil
                && existing?.deleted == false
                && existing?.name == name
                && existing?.songKeys == convertedKeys
                && ((existing?.createdAtMs ?? 0) > 0
                    || existing?.createdAtMs == createdAtMs)
            if !unchanged {
                playlists[core.id] = SyncPlaylist(
                    id: core.id,
                    name: name,
                    songKeys: convertedKeys,
                    createdAtMs: (existing?.createdAtMs ?? 0) > 0
                        ? existing!.createdAtMs : createdAtMs,
                    updatedAtMs: existing.map {
                        nextStamp(existing: $0.updatedAtMs,
                                  now: now)
                    } ?? now,
                    deleted: false,
                    originDeviceId: device)
            }
            if let entry = playlists[core.id] {
                applied.insert(appliedMarker(
                    "pl", core.id, entry.updatedAtMs))
            }
        }
        // 本地删歌单写墓碑：只有已回写/已对账过的歌单
        // 在 UI 缺席才算删除；从未回写的远端歌单（旧
        // 状态/超上限未回写）原样保留，绝不靠缺席误删。
        for (id, entry) in playlists
        where !entry.deleted && !corePlaylistIDs.contains(id)
            && applied.contains(appliedMarker(
                "pl", id, entry.updatedAtMs)) {
            var tombstone = entry
            tombstone.songKeys = []
            tombstone.updatedAtMs = nextStamp(
                existing: entry.updatedAtMs, now: now)
            tombstone.deleted = true
            tombstone.originDeviceId = device
            playlists[id] = tombstone
        }
        // 歌单封顶优先保留本机 UI 歌单：被截掉的本机
        // 歌单会在导入回写时被当已删抹掉。
        let cappedPlaylists: [SyncPlaylist] = {
            let all = Array(playlists.values)
            guard all.count
                > LibrarySyncProtocol.maxPlaylists else {
                return all
            }
            let coreEntries = all.filter {
                corePlaylistIDs.contains($0.id)
            }
            let others = all
                .filter { !corePlaylistIDs.contains($0.id) }
                .sorted { $0.updatedAtMs > $1.updatedAtMs }
            return coreEntries + others.prefix(
                max(LibrarySyncProtocol.maxPlaylists
                    - coreEntries.count, 0))
        }()

        // 导出即清理过期墓碑、超 2 MB 时清最旧墓碑
        // 收回上限内（prunedToFit）：返回包与落盘
        // 状态一致，exportJSON 不再编码超限砖化。
        let pkg = LibrarySyncCodec.prunedToFit(
            LibrarySyncPackage(
                exportedAtMs: now,
                deviceId: device,
                favorites: favorites.values
                    .sorted { $0.songKey < $1.songKey },
                playlists: cappedPlaylists
                    .sorted { $0.id < $1.id },
                channelTimbres: timbres.values
                    .sorted { $0.songKey < $1.songKey },
                playback: playback.values
                    .sorted { $0.songKey < $1.songKey },
                aliases: aliases.values
                    .sorted { $0.songKey < $1.songKey }),
            nowMs: now)
        try saveState(pkg)
        saveApplied(applied, pkg: pkg)
        return pkg
    }

    static func exportJSON(tracks: [CoreTrack]) throws -> String {
        try LibrarySyncCodec.encode(exportPackage(tracks: tracks))
    }

    /// 导入：解码 -> 与本地状态合并 -> 落状态 -> 应用到
    /// CoreLibrary 同键。应用只动匹配到本机曲目的条目；
    /// 未匹配的保留在状态里并进报告。调用方随后
    /// library.reload() 刷新内存。
    static func importJSON(_ text: String,
                           tracks: [CoreTrack],
                           localFontIDs: Set<String>)
        throws -> LibrarySyncReport {
        let remote = try LibrarySyncCodec.decode(text)
        return try importPackage(remote, tracks: tracks,
                                 localFontIDs: localFontIDs)
    }

    static func importPackage(_ remote: LibrarySyncPackage,
                              tracks: [CoreTrack],
                              localFontIDs: Set<String>) throws
        -> LibrarySyncReport {
        try requireNoCorruptGate()
        // 先本地导出式对账（P1）：本地歌单新建/改名/
        // 删除、收藏取消等先并入状态并写墓碑，再与
        // 远端合并。否则本地已删歌单会被旧远端包
        // 复活、本地新改动会被旧时间戳压掉。
        _ = try exportPackage(tracks: tracks)
        let index = TrackIndex(tracks: tracks)
        let mergedRaw = LibrarySyncMerge.merge(
            local: loadState(), remote: remote)
        let canonical = canonicalize(mergedRaw, index: index)
        let merged = canonical.pkg
        let applied = translateApplied(
            loadApplied(), original: mergedRaw,
            keyMap: canonical.keyMap)
        // 先落盘、成功才应用到本地键（6d P0-3）：落盘失败
        // 抛错中止，本地键不动，下次导出不会反转本次导入。
        try saveState(merged)
        return applyToLocalKeys(merged, index: index,
                             localFontIDs: localFontIDs,
                             applied: applied,
                             extraWarnings: canonical.warnings)
    }

    /// 本机全部每轨音色指定 -> 指纹键 -> 可移植 channels。
    /// channelTimbresV1 损坏返回 nil：导出对账跳过音色段
    /// （状态条目原样保留），绝不因读不出本地指定就误判
    /// 清空写墓碑；备份修复在导入应用时做。
    private static func loadAllChannelTimbres(
        keyByLocalID: [String: String]
    ) -> [String: [String: String]]? {
        guard let root = loadTimbreRoot() else { return nil }
        var result: [String: [String: String]] = [:]
        for (trackID, perTrack) in root.sorted(by: { $0.key < $1.key }) {
            guard let key = keyByLocalID[trackID] else { continue }
            var channels: [String: String] = [:]
            for (channelKey, localID) in perTrack
                .sorted(by: { $0.key < $1.key }) {
                guard let channel = Int(channelKey),
                      (0...15).contains(channel), !localID.isEmpty
                else { continue }
                channels["\(channel)"] =
                    LibrarySyncKeys.portableTimbreID(localID)
            }
            if !channels.isEmpty { result[key] = channels }
        }
        return result
    }

    private static func applyToLocalKeys(
        _ pkg: LibrarySyncPackage,
        index: TrackIndex,
        localFontIDs: Set<String>,
        applied initialApplied: Set<String>,
        extraWarnings: [String]
    ) -> LibrarySyncReport {
        var report = LibrarySyncReport()
        report.warnings = extraWarnings
        var applied = initialApplied
        var unmatchedTracks = Set<String>()
        var unmatchedTimbres = Set<String>()
        let defaults = UserDefaults.standard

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
                unmatchedTracks.insert(
                    LibrarySyncKeys.displayLabel(of: key))
                return nil
            case .nameConflict:
                report.warnings.append(
                    "同名但内容指纹不同，未自动应用："
                        + LibrarySyncKeys.displayLabel(of: key)
                        + "（条目已保留）")
                unmatchedTracks.insert(
                    LibrarySyncKeys.displayLabel(of: key))
                return nil
            case .unmatched:
                if !deleted {
                    unmatchedTracks.insert(
                        LibrarySyncKeys.displayLabel(of: key))
                }
                return nil
            }
        }

        // 收藏：直写 favSongs（同内容多拷贝全部应用，
        // iOS 同名同 id 已在索引去重）。上限与
        // CoreLibrary.toggleFavorite 一致（1000）；达上限
        // 未能应用的不记已应用标记，免导出误判取消写墓碑。
        var favoriteIDs = loadFavoriteIDs()
        var favoritesDirty = false
        var pendingFavApplied: [String] = []
        for entry in pkg.favorites {
            guard let localIDs = resolveOrReport(
                entry.songKey, deleted: entry.deleted) else { continue }
            let shouldFav = !entry.deleted
            var changed = false
            var fullyApplied = true
            for localID in localIDs
            where favoriteIDs.contains(localID) != shouldFav {
                if shouldFav {
                    guard favoriteIDs.count < 1000 else {
                        fullyApplied = false
                        continue
                    }
                    favoriteIDs.insert(localID)
                } else {
                    favoriteIDs.remove(localID)
                }
                favoritesDirty = true
                changed = true
            }
            if changed { report.favoritesApplied += 1 }
            if fullyApplied {
                pendingFavApplied.append(appliedMarker(
                    "fav", entry.songKey, entry.updatedAtMs))
            }
        }
        var favoritesSaved = true
        if favoritesDirty,
           !CorruptDataBackup.setUnlessBlocked(
               favoriteIDs.sorted(), forKey: "favSongs") {
            favoritesSaved = false
            report.warnings.append(
                "收藏存储损坏且备份失败，未覆盖原文，"
                    + "本次收藏变更未落盘。")
        }
        if favoritesSaved {
            applied.formUnion(pendingFavApplied)
        }

        // 每轨音色（透传）：直写 channelTimbresV1；墓碑 =
        // 清空该曲指定。自定义库本机缺失的通道不写（保留
        // 状态条目），其余通道照常应用；全部通道都缺失时
        // 不动现有指定，避免把本地指定误清。损坏原文先
        // 备份 .bak 再以空表重建（同旧存储层口径）。
        var timbreRoot: [String: [String: String]] = [:]
        var timbreRootLoaded = false
        var timbreDirty = false
        var pendingTimApplied: [String] = []
        func ensureTimbreRoot() {
            guard !timbreRootLoaded else { return }
            timbreRootLoaded = true
            if let root = loadTimbreRoot() {
                timbreRoot = root
            } else {
                if let data = defaults.data(forKey: timbreKey),
                   !CorruptDataBackup.backup(
                       key: timbreKey, data: data) {
                    // 备份失败封锁该键，后续保存不覆盖原文。
                    _ = CorruptDataBackup.backupValue(
                        key: timbreKey)
                    report.warnings.append(
                        "每轨音色存储损坏且备份失败，"
                            + "未覆盖原文。")
                }
                timbreRoot = [:]
                timbreDirty = true
            }
        }
        for entry in pkg.channelTimbres {
            guard let localIDs = resolveOrReport(
                entry.songKey, deleted: entry.deleted) else { continue }
            ensureTimbreRoot()
            if entry.deleted {
                var changed = false
                for localID in localIDs
                where !timbres(in: timbreRoot, trackID: localID).isEmpty {
                    setTimbres([:], trackID: localID, in: &timbreRoot)
                    timbreDirty = true
                    changed = true
                }
                if changed { report.timbresApplied += 1 }
                pendingTimApplied.append(appliedMarker(
                    "tim", entry.songKey, entry.updatedAtMs))
                continue
            }
            // 非墓碑空 channels 绝不清本地指定（6d P1-6；
            // decode 已拒绝，此处防绕过 decode 的构造包）
            if entry.channels.isEmpty { continue }
            var resolved: [Int: String] = [:]
            var missing = 0
            for (channelKey, portableID) in entry.channels {
                guard let channel = Int(channelKey),
                      (0...15).contains(channel) else { continue }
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
            where timbres(in: timbreRoot, trackID: localID) != resolved {
                setTimbres(resolved, trackID: localID, in: &timbreRoot)
                timbreDirty = true
                changed = true
            }
            if changed { report.timbresApplied += 1 }
            // 部分通道音色缺失时不记已应用：导出对账保留完整
            // 条目（见 exportPackage 子集保护），不丢缺失通道。
            if missing == 0 {
                pendingTimApplied.append(appliedMarker(
                    "tim", entry.songKey, entry.updatedAtMs))
            }
        }
        var timbreSaved = true
        if timbreDirty {
            timbreSaved = saveTimbreRoot(timbreRoot)
        }
        if timbreSaved {
            applied.formUnion(pendingTimApplied)
        }

        // 播放记忆：直写 lastPlayedSongs / resumeSongs（秒）；
        // 断点 <3s 清除（同 CoreLibrary.saveResume 规则），
        // 墓碑同理清两键。只数真变化，重复导入不虚报。
        var lastPlayed = loadSecondsDict(
            "lastPlayedSongs", maxValue: 4_102_444_800)
        var resume = loadSecondsDict(
            "resumeSongs", maxValue: 30 * 24 * 3600)
        var lastPlayedDirty = false
        var resumeDirty = false
        for entry in pkg.playback {
            guard let localIDs = resolveOrReport(
                entry.songKey, deleted: entry.deleted) else { continue }
            var changed = false
            if entry.deleted {
                for localID in localIDs {
                    if resume.removeValue(forKey: localID) != nil {
                        resumeDirty = true
                        changed = true
                    }
                    if lastPlayed.removeValue(forKey: localID) != nil {
                        lastPlayedDirty = true
                        changed = true
                    }
                }
            } else {
                let cleanResume = (entry.resumeSec.isFinite
                    && entry.resumeSec >= 3)
                    ? min(entry.resumeSec, 30 * 24 * 3600) : 0
                for localID in localIDs {
                    if (resume[localID] ?? 0) != cleanResume {
                        if cleanResume > 0 {
                            resume[localID] = cleanResume
                        } else {
                            resume.removeValue(forKey: localID)
                        }
                        resumeDirty = true
                        changed = true
                    }
                    if entry.lastPlayedAtMs > 0 {
                        let seconds = Double(entry.lastPlayedAtMs) / 1000
                        if lastPlayed[localID] != seconds {
                            lastPlayed[localID] = seconds
                            lastPlayedDirty = true
                            changed = true
                        }
                    }
                }
            }
            if changed { report.playbackApplied += 1 }
        }
        if lastPlayedDirty,
           !CorruptDataBackup.setUnlessBlocked(
               lastPlayed, forKey: "lastPlayedSongs") {
            report.warnings.append(
                "最近播放存储损坏且备份失败，未覆盖原文。")
        }
        if resumeDirty,
           !CorruptDataBackup.setUnlessBlocked(
               resume, forKey: "resumeSongs") {
            report.warnings.append(
                "断点存储损坏且备份失败，未覆盖原文。")
        }

        // 别名：直写 librarySongAliases；墓碑 = 清除别名。
        // 非墓碑空别名绝不清本地别名（decode 已拒绝，
        // 此处防绕过 decode 的构造包）。
        var aliasesByID = loadAliasesByID()
        var aliasesDirty = false
        var pendingAliasApplied: [String] = []
        for entry in pkg.aliases {
            guard let localIDs = resolveOrReport(
                entry.songKey, deleted: entry.deleted) else { continue }
            let cleaned = String(entry.alias.trimmingCharacters(
                in: .whitespacesAndNewlines)
                .prefix(LibrarySyncProtocol.maxNameChars))
            if !entry.deleted && cleaned.isEmpty { continue }
            var changed = false
            for localID in localIDs {
                if entry.deleted {
                    if aliasesByID.removeValue(forKey: localID) != nil {
                        aliasesDirty = true
                        changed = true
                    }
                } else if aliasesByID[localID] != cleaned {
                    aliasesByID[localID] = cleaned
                    aliasesDirty = true
                    changed = true
                }
            }
            if changed { report.aliasesApplied += 1 }
            pendingAliasApplied.append(appliedMarker(
                "alias", entry.songKey, entry.updatedAtMs))
        }
        var aliasesSaved = true
        if aliasesDirty,
           !CorruptDataBackup.setUnlessBlocked(
               aliasesByID, forKey: "librarySongAliases") {
            aliasesSaved = false
            report.warnings.append(
                "别名存储损坏且备份失败，未覆盖原文，"
                    + "本次别名变更未落盘。")
        }
        if aliasesSaved {
            applied.formUnion(pendingAliasApplied)
        }

        // 歌单回写 UI 存储 playlists.v1（P1）：指纹键
        // -> 本地文件名；未匹配/歧义保留文件名条目
        // （文件回来即恢复，展示层明示缺失）；同名异曲
        // 冲突不进 UI（文件名会串认到本地错曲），条目
        // 保留在同步状态、导出对账时原样保留不丢。
        // 墓碑歌单不回写 = 本地删除。
        let playlistStore = UI2PlaylistStore.shared
        playlistStore.reload()
        let alivePlaylists = pkg.playlists
            .filter { !$0.deleted }
            .sorted {
                $0.createdAtMs != $1.createdAtMs
                    ? $0.createdAtMs < $1.createdAtMs
                    : $0.id < $1.id
            }
        var syncedPlaylists: [UI2Playlist] = []
        for entry in alivePlaylists {
            var trackIDs: [String] = []
            for key in entry.songKeys {
                let resolution = index.resolve(key)
                let localID: String?
                switch resolution.kind {
                case .matched, .fallback:
                    localID = resolution.localIDs.first
                case .ambiguous, .unmatched:
                    if resolution.kind == .unmatched {
                        unmatchedTracks.insert(
                            LibrarySyncKeys.displayLabel(of: key))
                    }
                    localID = LibrarySyncKeys
                        .parseTrackKey(key)?.fileName ?? key
                case .nameConflict:
                    unmatchedTracks.insert(
                        LibrarySyncKeys.displayLabel(of: key))
                    localID = nil
                }
                guard let localID,
                      !localID.trimmingCharacters(
                          in: .whitespacesAndNewlines).isEmpty,
                      !trackIDs.contains(localID)
                else { continue }
                trackIDs.append(localID)
            }
            if trackIDs.count > UI2PlaylistStore.maxTracks {
                report.warnings.append(
                    "歌单「\(entry.name.prefix(30))」曲目超过"
                        + "本机上限 \(UI2PlaylistStore.maxTracks) 首，"
                        + "超出部分保留在同步状态、未回写本机")
            }
            let cleanName = String(entry.name
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .prefix(UI2PlaylistStore.maxName))
            syncedPlaylists.append(UI2Playlist(
                id: entry.id,
                name: cleanName.isEmpty ? "未命名歌单" : cleanName,
                trackIDs: Array(trackIDs
                    .prefix(UI2PlaylistStore.maxTracks)),
                createdAt: Double(entry.createdAtMs) / 1000))
        }
        // 本机现有但合并包里没有的歌单（封顶截断/
        // 导入期间新建）保留不抹：下次导出对账会
        // 重新并入同步。
        let pkgPlaylistIDs = Set(pkg.playlists.map(\.id))
        let preservedLocal = playlistStore.playlists
            .filter { !pkgPlaylistIDs.contains($0.id) }
        var seenPlaylistIDs = Set<String>()
        let finalPlaylists = (preservedLocal + syncedPlaylists)
            .filter { seenPlaylistIDs.insert($0.id).inserted }
        let writtenPlaylists = Array(finalPlaylists
            .prefix(UI2PlaylistStore.maxPlaylists))
        let playlistOverflow = finalPlaylists.count
            - writtenPlaylists.count
        if playlistOverflow > 0 {
            report.warnings.append(
                "歌单数超过本机上限 "
                    + "\(UI2PlaylistStore.maxPlaylists) 个，"
                    + "\(playlistOverflow) 个未回写本机"
                    + "（条目已保留在同步状态）")
        }
        let writtenIDs = Set(writtenPlaylists.map(\.id))
        if playlistStore.replaceAll(writtenPlaylists) {
            report.playlistsApplied = syncedPlaylists
                .filter { writtenIDs.contains($0.id) }.count
            // 只给真正回写进 UI 的歌单（及墓碑）记
            // 已应用：超上限未回写的若记标记，导出
            // 对账会误判本地删除写墓碑删掉远端歌单。
            for entry in pkg.playlists
            where entry.deleted || writtenIDs.contains(entry.id) {
                applied.insert(appliedMarker(
                    "pl", entry.id, entry.updatedAtMs))
            }
        } else {
            report.warnings.append(
                "歌单回写本机歌单存储失败，歌单未落盘"
                    + "（条目已保留在同步状态，可重试导入）。")
        }

        saveApplied(applied, pkg: pkg)
        report.playlistsAlive = alivePlaylists.count
        report.unmatchedTrackKeys = unmatchedTracks.sorted()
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
                         tracks: [CoreTrack],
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
                    tracks: tracks)
                let row = try await pullRow(config: config)
                let report: LibrarySyncReport
                if let row {
                    report = try LibrarySyncStore.importPackage(
                        row.package, tracks: tracks,
                        localFontIDs: localFontIDs)
                } else {
                    // 云端无行：仍走一遍本地合并应用，
                    // 把状态里活歌单回写 UI 并产出诚实
                    // 报告，不再只报 playlistsAlive 假数。
                    _ = local
                    report = try LibrarySyncStore.importPackage(
                        LibrarySyncPackage(
                            exportedAtMs: 0,
                            deviceId: LibrarySyncStore.deviceId()),
                        tracks: tracks,
                        localFontIDs: localFontIDs)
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
    /// 损坏闸门状态：置位时卡内直接给出恢复出口
    /// 并禁用导出/导入/云同步（旧版恢复函数零 UI
    /// 调用，损坏即永久死锁只能卸载）。
    @State private var corruptGateActive =
        LibrarySyncStore.isCorruptGateActive
    var onRecovered: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: Layout.gap) {
            Text("曲库同步")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(pal.text)
            Text("无账号：同步包文件双端互导，或自备云端。收藏、播放列表、"
                 + "别名与播放记忆按时间合并，删除也会同步。")
                .font(.system(size: 12))
                .foregroundStyle(pal.secondary)
            if corruptGateActive {
                LibrarySyncCorruptRecoveryView(
                    pal: pal, onRecovered: onRecovered)
            }
            moduleRow(number: "01", title: "导出同步包",
                      subtitle: "生成 JSON 文件，传到另一台设备导入",
                      enabled: !corruptGateActive,
                      action: onExport)
            moduleRow(number: "02", title: "导入并合并",
                      subtitle: "新者胜、删除墓碑生效，不覆盖较新的本机数据",
                      enabled: !corruptGateActive,
                      action: onImport)
            moduleRow(number: "03", title: "云端同步（可选）",
                      subtitle: cloudEnabled
                          ? "拉取合并后回推"
                          : "未配置 Supabase 地址/密钥/同步码，不联网",
                      enabled: cloudEnabled && !corruptGateActive,
                      action: onCloudSync)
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
        .onReceive(NotificationCenter.default.publisher(
            for: .librarySyncCorruptGateChanged)) { _ in
            corruptGateActive =
                LibrarySyncStore.isCorruptGateActive
        }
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

/// 同步状态损坏恢复出口（自带最小视图，数据止血）：
/// 闸门未置位时不占位；置位时给出「从备份恢复」与
/// 「确认重置」两条真实出路，成败如实显示。设置页
/// 接线只需一行（放在同步包行附近）：
///   LibrarySyncCorruptRecoveryView {
///       library.reloadAfterSyncImport()
///   }
/// LibrarySyncCard 已内嵌本视图，接卡即自动有出口。
struct LibrarySyncCorruptRecoveryView: View {
    let pal: Palette?
    let onRecovered: () -> Void
    @State private var isActive =
        LibrarySyncStore.isCorruptGateActive
    @State private var statusText = ""
    @State private var confirmingReset = false

    init(pal: Palette? = nil,
         onRecovered: @escaping () -> Void = {}) {
        self.pal = pal
        self.onRecovered = onRecovered
    }

    var body: some View {
        Group {
            if isActive {
                VStack(alignment: .leading, spacing: 10) {
                    Text("本机同步状态已损坏")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(
                            pal?.text ?? DesignTokens.ink)
                    Text("为防空状态覆盖另一台设备，导出/导入/"
                         + "云同步已暂停。原文已备份，可先从"
                         + "备份恢复；没有可用备份时确认重置"
                         + "（丢本机播放列表与删除记录，收藏/"
                         + "别名/断点不受影响，导出时会重新"
                         + "生成）。")
                        .font(.system(size: 12))
                        .foregroundStyle(
                            pal?.secondary
                                ?? DesignTokens.inkSecondary)
                    HStack(spacing: 10) {
                        Button("从备份恢复") { recover() }
                            .font(.system(
                                size: 13, weight: .semibold))
                        Button("确认重置", role: .destructive) {
                            confirmingReset = true
                        }
                        .font(.system(
                            size: 13, weight: .semibold))
                    }
                    if !statusText.isEmpty {
                        Text(statusText)
                            .font(.system(size: 12))
                            .foregroundStyle(
                                pal?.secondary
                                    ?? DesignTokens.inkSecondary)
                    }
                }
                .padding(12)
                .background(
                    pal?.glassFill ?? DesignTokens.card,
                    in: RoundedRectangle(cornerRadius: 14))
                .confirmationDialog(
                    "确认重置同步状态？",
                    isPresented: $confirmingReset,
                    titleVisibility: .visible) {
                    Button("确认重置", role: .destructive) {
                        reset()
                    }
                    Button("取消", role: .cancel) {}
                } message: {
                    Text("将清掉本机播放列表与删除记录"
                         + "（损坏原文备份仍保留），"
                         + "收藏/别名/断点不受影响。")
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(
            for: .librarySyncCorruptGateChanged)) { _ in
            isActive = LibrarySyncStore.isCorruptGateActive
        }
    }

    private func recover() {
        Task { @MainActor in
            do {
                try LibrarySyncStore.recoverFromBackup()
                statusText = "已从备份恢复同步状态。"
                isActive = LibrarySyncStore.isCorruptGateActive
                onRecovered()
            } catch {
                statusText = error.localizedDescription
            }
        }
    }

    private func reset() {
        Task { @MainActor in
            do {
                try LibrarySyncStore.confirmResetCorruptState()
                statusText = "同步状态已重置，可重新导出/导入。"
                isActive = LibrarySyncStore.isCorruptGateActive
                onRecovered()
            } catch {
                statusText = error.localizedDescription
            }
        }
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
