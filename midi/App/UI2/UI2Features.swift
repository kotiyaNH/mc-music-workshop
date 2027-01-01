import AVFoundation
import CryptoKit
import SwiftUI
import UIKit

// MARK: - 27.1 新功能：歌单 / 智能列表 / 批量导出 / 节拍器·调音器
//
// 独立文件挂根容器入口，不动并行路文件。全部真接线：
// 歌单落盘 UserDefaults `playlists.v1`（与安卓同字段口径），
// 播放走 CorePlayer 队列，批量导出走 WCExporter 逐首真回执
// 打包 zip 分享，节拍器/参考音走 AVAudioEngine 真发声。
// 智能推荐只用本地曲库真实信号打分（收藏/最近/从未播放/
// 与收藏曲的时长·通道·音符相似度）；链接导入只做用户
// 粘贴的 MIDI 直链下载导入，不内置任何在线目录与曲目。

struct UI2Playlist: Identifiable, Codable, Equatable {
    var id: String
    var name: String
    var trackIDs: [String]
    var createdAt: Double
}

@MainActor
final class UI2PlaylistStore: ObservableObject {
    static let shared = UI2PlaylistStore()
    static let maxPlaylists = 100
    static let maxTracks = 1000
    static let maxName = 60

    @Published private(set) var playlists: [UI2Playlist] = []
    private let key = "playlists.v1"
    /// 损坏原文备份失败时封锁落盘（SEC4）：内存照常
    /// 可用，但未确认不覆盖损坏原文。
    private(set) var saveBlocked = false
    /// 落盘被封锁时的统一明示：各入口失败原因
    /// 不许误报成「已达上限/名称不能为空」。
    static let blockedMessage =
        "歌单存储损坏且备份失败，未保存（损坏原文已保留）。"

    private init() {
        playlists = Self.loadFromDisk(key: key)
        saveBlocked = CorruptDataBackup.isBlocked(key)
    }

    /// SEC4：整表解码失败先备份损坏原文，再逐条抢救
    /// 能解码的歌单（单条坏数据不整表陪葬）；全坏回空。
    /// 原文在备份成功前绝不被覆盖——本函数只读不写，
    /// 覆盖只发生在下一次显式 save() 且备份已落盘。
    private static func loadFromDisk(key: String) -> [UI2Playlist] {
        let defaults = UserDefaults.standard
        guard let value = defaults.object(forKey: key) else {
            return []
        }
        guard let data = value as? Data else {
            // 类型被写坏（非 Data）：备份 plist 原文回空。
            CorruptDataBackup.backupValue(key: key)
            return []
        }
        if let decoded = try? JSONDecoder()
            .decode([UI2Playlist].self, from: data) {
            return sanitized(decoded)
        }
        guard CorruptDataBackup.backup(key: key, data: data)
        else {
            // 备份失败：封锁后续覆盖，原文留在原键。
            _ = CorruptDataBackup.backupValue(key: key)
            return []
        }
        guard let array = try? JSONSerialization
            .jsonObject(with: data) as? [Any] else {
            return []
        }
        var salvaged: [UI2Playlist] = []
        for element in array {
            guard salvaged.count < maxPlaylists,
                  let elementData = try? JSONSerialization
                      .data(withJSONObject: element),
                  let playlist = try? JSONDecoder()
                      .decode(UI2Playlist.self,
                              from: elementData)
            else { continue }
            salvaged.append(playlist)
        }
        return sanitized(salvaged)
    }

    /// 读入清洗与 replaceAll 同口径：id 去重
    /// （首个胜，重复 id 会让 ForEach/重命名/
    /// 删除互相串位）、曲目去重封顶、空名补默认、
    /// 名称封顶、createdAt 非有限/负值归零。
    /// 旧版整表解码成功就原样进内存，坏数据
    /// （旧版/手改/他端写入）往返一圈才被清洗，
    /// 期间界面与落盘口径不一致。
    private static func sanitized(
        _ raw: [UI2Playlist]) -> [UI2Playlist] {
        var seen = Set<String>()
        return raw
            .filter { !$0.id.isEmpty
                && seen.insert($0.id).inserted }
            .prefix(maxPlaylists)
            .enumerated()
            .map { index, playlist in
                var copy = playlist
                let name = String(playlist.name
                    .trimmingCharacters(
                        in: .whitespacesAndNewlines)
                    .prefix(maxName))
                copy.name = name.isEmpty
                    ? "我的歌单 \(index + 1)" : name
                var trackSeen = Set<String>()
                copy.trackIDs = playlist.trackIDs
                    .filter { !$0.isEmpty
                        && trackSeen.insert($0).inserted }
                    .prefix(maxTracks).map { $0 }
                if !copy.createdAt.isFinite
                    || copy.createdAt < 0 {
                    copy.createdAt = 0
                }
                return copy
            }
    }

    /// 同步回写/外部改盘后重读（LibrarySync 导入落盘
    /// playlists.v1 后调用，UI 立刻见新歌单不重启）。
    func reload() {
        playlists = Self.loadFromDisk(key: key)
        saveBlocked = CorruptDataBackup.isBlocked(key)
    }

    /// 整表替换并落盘（同步导入回写）：封顶、去重 id
    /// （首个胜）、曲目封顶；落盘失败返回 false，
    /// 调用方必须明示、不报假成功。内存只在落盘
    /// 成功后更新，失败不留「界面有、盘上没有」假象。
    @discardableResult
    func replaceAll(_ next: [UI2Playlist]) -> Bool {
        let cleaned = Self.sanitized(next)
        guard !saveBlocked,
              let data = try? JSONEncoder().encode(cleaned),
              CorruptDataBackup.setUnlessBlocked(
                  data, forKey: key)
        else { return false }
        playlists = cleaned
        return true
    }

    @discardableResult
    private func save() -> Bool {
        guard !saveBlocked,
              let data = try? JSONEncoder().encode(playlists)
        else { return false }
        return CorruptDataBackup.setUnlessBlocked(
            data, forKey: key)
    }

    /// 落盘失败回滚内存，不报假成功。
    private func commit(_ before: [UI2Playlist]) -> Bool {
        if save() { return true }
        playlists = before
        return false
    }

    @discardableResult
    func create(name: String) -> UI2Playlist? {
        guard playlists.count < Self.maxPlaylists else { return nil }
        let clean = String(name.trimmingCharacters(
            in: .whitespacesAndNewlines).prefix(Self.maxName))
        let playlist = UI2Playlist(
            id: UUID().uuidString,
            name: clean.isEmpty
                ? "我的歌单 \(playlists.count + 1)" : clean,
            trackIDs: [],
            createdAt: Date().timeIntervalSince1970)
        let before = playlists
        playlists.append(playlist)
        return commit(before) ? playlist : nil
    }

    @discardableResult
    func rename(id: String, name: String) -> Bool {
        let clean = String(name.trimmingCharacters(
            in: .whitespacesAndNewlines).prefix(Self.maxName))
        guard !clean.isEmpty,
              let index = playlists.firstIndex(where: { $0.id == id })
        else { return false }
        let before = playlists
        playlists[index].name = clean
        return commit(before)
    }

    @discardableResult
    func delete(id: String) -> Bool {
        let before = playlists
        playlists.removeAll { $0.id == id }
        return commit(before)
    }

    @discardableResult
    func addTrack(playlistID: String, trackID: String) -> Bool {
        guard let index = playlists
            .firstIndex(where: { $0.id == playlistID }),
            !playlists[index].trackIDs.contains(trackID),
            playlists[index].trackIDs.count < Self.maxTracks
        else { return false }
        let before = playlists
        playlists[index].trackIDs.append(trackID)
        return commit(before)
    }

    /// 曲目重命名 id 迁移：全部歌单保序替换，
    /// 已含新 id 时去重防同一首出现两次。
    @discardableResult
    func migrateTrackID(from oldID: String, to newID: String) -> Bool {
        guard oldID != newID else { return true }
        let before = playlists
        var changed = false
        for index in playlists.indices
        where playlists[index].trackIDs.contains(oldID) {
            var seen = Set<String>()
            playlists[index].trackIDs = playlists[index]
                .trackIDs.map { $0 == oldID ? newID : $0 }
                .filter { seen.insert($0).inserted }
            changed = true
        }
        return changed ? commit(before) : true
    }

    /// 真删/同名新曲入库时清全部歌单引用：引用留着
    /// 会在同名不同曲导入后串认到新曲（P5）。
    @discardableResult
    func removeTrackIDEverywhere(_ trackID: String) -> Bool {
        let before = playlists
        var changed = false
        for index in playlists.indices
        where playlists[index].trackIDs.contains(trackID) {
            playlists[index].trackIDs.removeAll { $0 == trackID }
            changed = true
        }
        return changed ? commit(before) : true
    }

    @discardableResult
    func removeTrack(playlistID: String, trackID: String) -> Bool {
        guard let index = playlists
            .firstIndex(where: { $0.id == playlistID })
        else { return false }
        let before = playlists
        playlists[index].trackIDs.removeAll { $0 == trackID }
        return commit(before)
    }

    @discardableResult
    func moveTrack(playlistID: String, from: Int, to: Int) -> Bool {
        guard let index = playlists
            .firstIndex(where: { $0.id == playlistID }),
            playlists[index].trackIDs.indices.contains(from),
            playlists[index].trackIDs.indices.contains(to),
            from != to
        else { return false }
        let before = playlists
        let id = playlists[index].trackIDs.remove(at: from)
        playlists[index].trackIDs.insert(id, at: to)
        return commit(before)
    }

    /// 保序解析，缺失曲目计数明示不静默改单。
    func resolve(_ playlist: UI2Playlist,
                 tracks: [CoreTrack]) -> ([CoreTrack], Int) {
        resolve(playlist, byID: Self.trackIndex(tracks))
    }

    /// 曲库索引只建一次下传：歌单卡每张 body 都
    /// 重建全曲库 Dictionary 是 O(卡数×曲库)。
    static func trackIndex(
        _ tracks: [CoreTrack]
    ) -> [String: CoreTrack] {
        Dictionary(
            tracks.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first })
    }

    func resolve(
        _ playlist: UI2Playlist,
        byID: [String: CoreTrack]
    ) -> ([CoreTrack], Int) {
        let resolved = playlist.trackIDs.compactMap { byID[$0] }
        return (resolved, playlist.trackIDs.count - resolved.count)
    }
}

enum UI2SmartList: String, CaseIterable, Identifiable {
    case recent, favorites, neverPlayed, longest, mostNotes
    var id: String { rawValue }
    var label: String {
        switch self {
        case .recent: return "最近播放"
        case .favorites: return "收藏"
        case .neverPlayed: return "从未播放"
        case .longest: return "最长曲目"
        case .mostNotes: return "音符最多"
        }
    }

    /// CoreLibrary 为 @MainActor，智能列表只在主线程
    /// （View body）调用，显式标注隔离。
    @MainActor
    func tracks(from library: CoreLibrary) -> [CoreTrack] {
        let all = library.tracks
        let result: [CoreTrack]
        switch self {
        case .recent:
            result = library.recentTracks
        case .favorites:
            result = all.filter { library.favorites.contains($0.id) }
                .sorted {
                    let x = library.lastPlayed[$0.id] ?? 0
                    let y = library.lastPlayed[$1.id] ?? 0
                    return x != y ? x > y : $0.id < $1.id
                }
        case .neverPlayed:
            result = all.filter { library.lastPlayed[$0.id] == nil }
        case .longest:
            // 同长以 id 定序，截 50 时入选不随
            // 库序漂移跳行
            result = all.sorted {
                $0.duration != $1.duration
                    ? $0.duration > $1.duration
                    : $0.id < $1.id
            }
        case .mostNotes:
            result = all.sorted {
                $0.noteCount != $1.noteCount
                    ? $0.noteCount > $1.noteCount
                    : $0.id < $1.id
            }
        }
        return Array(result.prefix(50))
    }
}

// MARK: 智能推荐（本地真实信号打分）

struct UI2Recommendation: Identifiable {
    let track: CoreTrack
    let score: Double
    let reason: String
    var id: String { track.id }
}

/// 只读本地信号：收藏（相似度种子）、最近播放（无收藏时
/// 作种子 + 刚听过的降权）、从未播放、久未听、与种子曲
/// 的时长/通道/音符数相似度。不联网、不编造热度。
/// 候选默认排除收藏曲（收藏是种子不是推荐对象）；全库
/// 皆收藏时才把收藏曲本身按久未听排。纯函数快照输入，
/// 视图层决定何时重算，播放后列表不跳行。
enum UI2Recommender {
    static let limit = 12

    static func recommendations(
        tracks: [CoreTrack], favorites: Set<String>,
        lastPlayed: [String: Double],
        excludingID: String? = nil, now: Date = Date()
    ) -> [UI2Recommendation] {
        guard !tracks.isEmpty else { return [] }
        let byID = Dictionary(
            tracks.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first })
        let favoriteTracks = tracks.filter {
            favorites.contains($0.id)
        }
        let seedIsFavorite = !favoriteTracks.isEmpty
        let seed: [CoreTrack] = seedIsFavorite
            ? favoriteTracks
            : lastPlayed.sorted {
                $0.value != $1.value
                    ? $0.value > $1.value : $0.key < $1.key
            }
                .prefix(10).compactMap { byID[$0.key] }
        let seedIDs = Set(seed.map(\.id))
        let baseProfile = profile(of: seed)

        var candidates = tracks.filter {
            !favorites.contains($0.id)
        }
        if candidates.isEmpty { candidates = tracks }
        if candidates.count > 1, let excludingID {
            candidates.removeAll { $0.id == excludingID }
        }

        let scored = candidates.map { track in
            score(track, seed: seed, seedIDs: seedIDs,
                  baseProfile: baseProfile,
                  seedIsFavorite: seedIsFavorite,
                  lastPlayed: lastPlayed, now: now)
        }
        return Array(scored.sorted {
            if $0.score != $1.score { return $0.score > $1.score }
            // 同分定序防抖：从未播放优先，再按 id
            let aNever = lastPlayed[$0.track.id] == nil
            let bNever = lastPlayed[$1.track.id] == nil
            if aNever != bNever { return aNever }
            return $0.track.id < $1.track.id
        }.prefix(limit))
    }

    private struct Profile {
        var duration: Double?
        var channels: Double?
        var notes: Double?
    }

    private static func profile(of seed: [CoreTrack]) -> Profile {
        Profile(
            duration: median(seed.map(\.duration).filter { $0 > 0 }),
            channels: median(seed.map {
                Double($0.channelCount)
            }.filter { $0 > 0 }),
            notes: median(seed.map {
                Double($0.noteCount)
            }.filter { $0 > 0 }))
    }

    private static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let mid = sorted.count / 2
        return sorted.count.isMultiple(of: 2)
            ? (sorted[mid - 1] + sorted[mid]) / 2
            : sorted[mid]
    }

    /// 相似度 0...1：时长/音符数按倍率接近度（min/max），
    /// 通道数按差值衰减；缺失维度不计入权重。
    private static func similarity(
        of track: CoreTrack, profile: Profile
    ) -> Double? {
        var weighted = 0.0
        var weights = 0.0
        func add(_ weight: Double, _ closeness: Double) {
            weighted += weight * closeness
            weights += weight
        }
        if let target = profile.duration, track.duration > 0 {
            add(0.35, min(track.duration, target)
                / max(track.duration, target))
        }
        if let target = profile.channels, track.channelCount > 0 {
            let diff = abs(Double(track.channelCount) - target)
            add(0.30, 1 / (1 + diff / 3))
        }
        if let target = profile.notes, track.noteCount > 0 {
            let notes = Double(track.noteCount)
            add(0.35, min(notes, target) / max(notes, target))
        }
        return weights > 0 ? weighted / weights : nil
    }

    private static func score(
        _ track: CoreTrack, seed: [CoreTrack],
        seedIDs: Set<String>, baseProfile: Profile,
        seedIsFavorite: Bool,
        lastPlayed: [String: Double], now: Date
    ) -> UI2Recommendation {
        // 种子含候选本身（无收藏用最近播放作种子、全库
        // 皆收藏）时剔除自己再算画像，免自相似灌分。
        let profile = seedIDs.contains(track.id)
            ? self.profile(of: seed.filter { $0.id != track.id })
            : baseProfile
        let similarityValue = similarity(
            of: track, profile: profile)
        // 无种子时相似度取中性值，只让其它信号定序，
        // 理由文案不声称相似。
        var score = (similarityValue ?? 0.35) * 55
        let last = lastPlayed[track.id]
        let days = last.map {
            max(0, (now.timeIntervalSince1970 - $0) / 86_400)
        }
        let isNewArrival = track.addedAt.map {
            now.timeIntervalSince($0) <= 14 * 86_400
        } ?? false
        if last == nil {
            score += 18
            if isNewArrival { score += 6 }
        } else if let days {
            score += min(days, 60) / 60 * 18
            if days < 1 { score -= 25 }
            else if days < 3 { score -= 12 }
            else if days < 7 { score -= 5 }
        }
        let similar = (similarityValue ?? 0) >= 0.72
        let similarReason = seedIsFavorite
            ? "与你的收藏相近" : "与最近听的相近"
        let reason: String
        if last == nil, isNewArrival {
            reason = "新加入，还没听过"
        } else if last == nil, similar {
            reason = "还没听过，\(similarReason)"
        } else if last == nil {
            reason = "还没听过"
        } else if let days, similar, days >= 30 {
            reason = "\(similarReason)，久未听"
        } else if similar {
            reason = similarReason
        } else if let days, days >= 365 {
            reason = "一年多没听了"
        } else if let days, days >= 60 {
            reason = "\(Int(days / 30)) 个月没听了"
        } else if let days, days >= 30 {
            reason = "久未听，上次是 \(Int(days)) 天前"
        } else if let days, days >= 7 {
            reason = "有些日子没听了"
        } else if let days, days >= 1 {
            reason = "最近播放过"
        } else {
            reason = "刚听过不久"
        }
        return UI2Recommendation(
            track: track, score: score, reason: reason)
    }
}

// MARK: 入口


private enum UI2FeatureTab: String, CaseIterable, Identifiable {
    case playlists, smart, recommend, online, batch, tools
    var id: String { rawValue }
    var label: String {
        switch self {
        case .playlists: return "歌单"
        case .smart: return "智能列表"
        case .recommend: return "智能推荐"
        case .online: return "链接导入"
        case .batch: return "批量导出文件"
        case .tools: return "节拍器·调音器"
        }
    }
}

struct UI2FeaturesView: View {
    @EnvironmentObject private var library: CoreLibrary
    @EnvironmentObject private var player: CorePlayer
    @StateObject private var store = UI2PlaylistStore.shared
    @StateObject private var trackActions =
        UI2TrackActionController()
    @State private var tab: UI2FeatureTab = .playlists
    @Environment(\.accessibilityReduceMotion)
    private var reduceMotion
    /// iPhone 横屏 .compact：Sheet 头改单行、列表
    /// 双列；竖屏 .regular 原样零变化。
    @Environment(\.verticalSizeClass)
    private var verticalSizeClass
    private var isCompactHeight: Bool {
        UI2Landscape.isCompact(verticalSizeClass)
    }
    let onClose: () -> Void

    var body: some View {
        // 原生栏结构：标题+页签 chip 走 safeAreaBar，
        // 各页签内容滑到栏下渐变模糊，不再固定头
        // + 滚动框直角硬切。
        Group {
            switch tab {
            case .playlists:
                playlistsTab
                    .transition(.gradientBlurPop)
            case .smart:
                smartTab
                    .transition(.gradientBlurPop)
            case .recommend:
                UI2RecommendView()
                    .transition(.gradientBlurPop)
            case .online:
                UI2LinkImportView()
                    .transition(.gradientBlurPop)
            case .batch:
                UI2BatchExportView()
                    .transition(.gradientBlurPop)
            case .tools:
                UI2ToolsView()
                    .transition(.gradientBlurPop)
            }
        }
        // 页边距只加内容一层（旧版 safeAreaBar
        // 后再加外层 padding，顶栏左右叠成 40）
        .padding(.horizontal, DesignTokens.margin)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .top) {
            GradientBlurScrim(
                edge: .top,
                height: isCompactHeight ? 128 : 196,
                strength: 1,
                plateau: isCompactHeight ? 0.52 : 0.67)
                .ignoresSafeArea(.container, edges: .top)
                .allowsHitTesting(false)
        }
        .overlay(alignment: .bottom) {
            GradientBlurScrim(
                edge: .bottom,
                height: isCompactHeight ? 80 : 112,
                strength: 0.8, plateau: 0.36)
                .ignoresSafeArea(.container,
                                 edges: .bottom)
                .allowsHitTesting(false)
        }
        .safeAreaBar(edge: .top, spacing: 0) {
            // 悬浮顶栏（首页口径）：左玻璃圆关闭钮
            // + 页签收进一颗可横滚玻璃胶囊，无整宽
            // 实底、无标题行占高，内容从栏下透出。
            HStack(spacing: 16) {
                closeButton
                featureTabCapsule
            }
            .frame(height: DesignTokens.scaled(
                DesignTokens.capsulePrimaryHeight,
                landscape: isCompactHeight))
            .padding(.horizontal, DesignTokens.margin)
            .padding(.top, DesignTokens.topBarInset)
            .padding(.bottom, 8)
            .frame(maxWidth: .infinity)
        }
        .animation(UI2Motion.resolve(
            reduceMotion: reduceMotion,
            .easeInOut(duration: 0.32)), value: tab)
        .animation(UI2Motion.resolve(
            reduceMotion: reduceMotion,
            .snappy(duration: 0.34)), value: isCompactHeight)
        .background(DesignTokens.canvas)
        // 键盘完成条页面级只挂一份：旧版每个
        // 输入框各挂一份，新建+重命名同屏时
        // 键盘上方叠两条「完成」。
        .keyboardDoneBar()
        .ui2TrackActions(trackActions)
        .onAppear {
            PlaybackSettingsPersistence.shared.attach(player)
        }
        // 本页是 Sheet：曲库错误（收藏达上限/
        // 重命名/删除失败）走根 Alert 会被 Sheet
        // 压住看不见，转到本页 controller 的
        // 本地提示框明示并清掉原错误防重复弹。
        .onChange(of: library.errorMessage) { _, message in
            guard let message else { return }
            library.errorMessage = nil
            trackActions.notice = message
        }
        .confirmationDialog(
            "删除歌单？",
            isPresented: Binding(
                get: { pendingDelete != nil },
                set: { if !$0 { pendingDelete = nil } }),
            titleVisibility: .visible) {
            Button("删除歌单", role: .destructive) {
                if let target = pendingDelete {
                    if store.delete(id: target.id) {
                        if expandedID == target.id {
                            expandedID = nil
                        }
                        if addingToID == target.id {
                            addingToID = nil
                        }
                        if renamingID == target.id {
                            renamingID = nil
                        }
                        status = "已删除歌单「\(target.name)」"
                    } else {
                        status = store.saveBlocked
                            ? UI2PlaylistStore.blockedMessage
                            : "删除歌单失败，未删除。"
                    }
                }
                pendingDelete = nil
            }
            Button("取消", role: .cancel) {
                pendingDelete = nil
            }
        } message: {
            Text(pendingDelete.map {
                "「\($0.name)」将被删除，曲目本身不受影响。"
            } ?? "")
        }
    }

    /// 页签胶囊：6 页签收进一颗悬浮玻璃胶囊
    /// 横滚，选中深色实心（同首页分段），
    /// 不再一排实底 chip。
    private var featureTabCapsule: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 2) {
                ForEach(UI2FeatureTab.allCases) { item in
                    Button {
                        tab = item
                    } label: {
                        Text(item.label)
                            .font(.system(
                                size: isCompactHeight
                                    ? 15 : 17,
                                weight: tab == item
                                    ? .bold : .semibold))
                            .foregroundStyle(tab == item
                                ? Color.white
                                : DesignTokens.ink)
                            .lineLimit(1)
                            .padding(.horizontal, 14)
                            .frame(height: isCompactHeight
                                   ? 40 : 48)
                            .background {
                                if tab == item {
                                    Color.clear
                                        .liquidSelectionSlider()
                                }
                            }
                            .contentShape(Capsule())
                    }
                    .buttonStyle(PressScaleButtonStyle())
                    .accessibilityAddTraits(
                        tab == item ? .isSelected : [])
                }
            }
            .padding(4)
        }
        // 文字容器不用 clear 玻璃：压任意壁纸对比
        // 不可控，regular 自带磨砂保字可读
        // 玻璃是容器底衬非按钮：非 interactive，
        // 不罩六页签触摸
        .liquidGlassSurface(in: Capsule(),
                            interactive: false)
        .scrollEdgeGradientBlur(axis: .horizontal,
                                leading: 24, trailing: 24)
        .animation(UI2Motion.resolve(
                       reduceMotion: reduceMotion,
                       UI2Motion.popCurve),
                   value: tab)
    }

    private var closeButton: some View {
        Button {
            onClose()
        } label: {
            FloatingTopCircleLabel(
                systemImage: "xmark",
                landscape: isCompactHeight)
        }
        .buttonStyle(PressScaleButtonStyle())
        .accessibilityLabel("关闭歌单与工具")
    }

    private func playQueue(_ queue: [CoreTrack],
                           start: CoreTrack) {
        guard queue.contains(where: { $0.id == start.id })
        else { return }
        // 全入口统一：当前曲接管队列+toggle，
        // 别的曲单 load 带断点 resume。旧版
        // setQueue 从头重载绕过 resume、当前曲
        // 也重播，且点按即 recordPlayed——解析
        // 失败的曲也被记进最近播放。最近播放
        // 只由真起播回调 onTrackStarted 记。
        if player.isCurrent(start) {
            player.adoptQueue(queue)
            player.togglePlay()
        } else {
            player.playFromLibrary(
                start, queue: queue,
                resumePosition:
                    library.resumePosition(for: start))
        }
    }

    // MARK: 歌单

    @State private var newName = ""
    @State private var expandedID: String?
    @State private var addingToID: String?
    @State private var addSearch = ""
    @State private var renamingID: String?
    @State private var renameText = ""
    @State private var status: String?
    @State private var pendingDelete: UI2Playlist?
    /// 已入单显示行数（按歌单存）：网格格内
    /// Lazy 不生效，大歌单全量建行展开即卡。
    @State private var visibleTrackCounts: [String: Int] = [:]
    /// 歌单页实测内宽：列数按宽分档
    @State private var playlistsWidth: CGFloat = 0

    private var playlistsTab: some View {
        // 列数按可用宽：手机竖 1、横屏/iPad 2、
        // 宽屏 3，最大化窗歌单卡不再拉满整行
        let playlistCols = playlistsWidth >= 1000 ? 3
            : (playlistsWidth >= 640 ? 2 : 1)
        return ScrollView(.vertical, showsIndicators: false) {
            LazyVStack(spacing: 12) {
                HStack(spacing: 8) {
                    featureField($newName, hint: "新歌单名称")
                    Button("新建歌单") {
                        if let created = store.create(name: newName) {
                            newName = ""
                            expandedID = created.id
                            status = "已创建歌单「\(created.name)」"
                        } else {
                            status = store.saveBlocked
                                ? UI2PlaylistStore.blockedMessage
                                : "歌单已达上限 "
                                    + "\(UI2PlaylistStore.maxPlaylists) 个"
                        }
                    }
                    .scaledFont(size: 14, weight: .bold, relativeTo: .body)
                    .foregroundStyle(DesignTokens.primaryInk)
                    .padding(.horizontal, 18)
                    .frame(height: 44)
                    .liquidGlassButton(in: Capsule(), tint: DesignTokens.primaryFill)
                    .buttonStyle(PressScaleButtonStyle())
                }
                if let status {
                    Text(status)
                        .scaledFont(size: 13, relativeTo: .subheadline)
                        .foregroundStyle(DesignTokens.inkSecondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if store.playlists.isEmpty {
                    Text("还没有歌单。新建一个，把曲库里的曲加进来整单播放。")
                        .scaledFont(size: 13, relativeTo: .subheadline)
                        .foregroundStyle(DesignTokens.inkSecondary)
                }
                // 同一网格只改列数：旧版横网格竖
                // ForEach 两棵树，旋转歌单卡重建、
                // 重命名框焦点与键盘丢失。
                let trackIndex = UI2PlaylistStore
                    .trackIndex(library.tracks)
                LazyVGrid(columns: Array(
                    repeating: GridItem(.flexible(),
                                        spacing: 12),
                    count: playlistCols),
                    spacing: 12) {
                    ForEach(store.playlists) { playlist in
                        playlistCard(playlist, trackIndex: trackIndex)
                            .frame(maxHeight: .infinity,
                                   alignment: .top)
                            // 展开的歌单横跨整行，
                            // 曲目行不被半宽挤压、
                            // 另一列不留整行空洞
                            .gridCellColumns(
                                expandedID == playlist.id
                                    ? playlistCols : 1)
                    }
                }
            }
        }
        .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
        .contentMargins(.bottom, 24, for: .scrollContent)
        // 滑列表交互式收键盘（新建/重命名输入时）
        .scrollDismissesKeyboard(.interactively)
        .background(GeometryReader { geo in
            Color.clear
                .onAppear {
                    playlistsWidth = geo.size.width
                }
                .onChange(of: geo.size.width) { _, w in
                    playlistsWidth = w
                }
        })
    }

    @ViewBuilder
    private func playlistCard(
        _ playlist: UI2Playlist,
        trackIndex: [String: CoreTrack]
    ) -> some View {
        let (resolved, missing) = store.resolve(
            playlist, byID: trackIndex)
        let expanded = expandedID == playlist.id
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(playlist.name)
                        .scaledFont(size: 16, weight: .bold, relativeTo: .body)
                        .foregroundStyle(DesignTokens.ink)
                        .lineLimit(1)
                    Text("\(resolved.count) 首"
                         + (missing > 0
                            ? " · \(missing) 首已不在曲库" : ""))
                        .scaledFont(size: 12, relativeTo: .footnote)
                        .foregroundStyle(DesignTokens.inkSecondary)
                }
                Spacer()
                featureChip("播放全部", false) {
                    if let first = resolved.first {
                        playQueue(resolved, start: first)
                    }
                }
                .disabled(resolved.isEmpty)
                .opacity(resolved.isEmpty ? 0.4 : 1)
                featureChip(expanded ? "收起" : "展开", expanded) {
                    withAnimation(UI2Motion.resolve(
                        reduceMotion: reduceMotion,
                        .snappy(duration: 0.32))) {
                        expandedID = expanded ? nil : playlist.id
                        if !expanded {
                            visibleTrackCounts[playlist.id] = 60
                        }
                    }
                }
            }
            .contentShape(Rectangle())
            .contextMenu {
                UI2PlaylistMenuItems(playlist: playlist) {
                    deleted in
                    if expandedID == deleted.id {
                        expandedID = nil
                    }
                }
            }
            if expanded {
                VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    featureChip("添加曲目", addingToID == playlist.id) {
                        // 添加/重命名区与歌单展开同曲线，
                        // 不再在已展开卡内硬插入顶走曲目列。
                        withAnimation(UI2Motion.resolve(
                            reduceMotion: reduceMotion,
                            .snappy(duration: 0.32))) {
                            addingToID = addingToID == playlist.id
                                ? nil : playlist.id
                        }
                    }
                    featureChip("重命名", renamingID == playlist.id) {
                        withAnimation(UI2Motion.resolve(
                            reduceMotion: reduceMotion,
                            .snappy(duration: 0.32))) {
                            if renamingID == playlist.id {
                                renamingID = nil
                            } else {
                                renamingID = playlist.id
                                renameText = playlist.name
                            }
                        }
                    }
                    featureChip("删除歌单", false, danger: true) {
                        pendingDelete = playlist
                    }
                }
                if renamingID == playlist.id {
                    HStack(spacing: 8) {
                        featureField($renameText, hint: "歌单名称")
                        featureChip("保存", true) {
                            if store.rename(id: playlist.id,
                                            name: renameText) {
                                renamingID = nil
                                status = "已重命名"
                            } else {
                                status = store.saveBlocked
                                    ? UI2PlaylistStore
                                        .blockedMessage
                                    : "名称不能为空"
                            }
                        }
                    }
                }
                if addingToID == playlist.id {
                    Text("点曲目加入歌单（已在单内的不再重复）")
                        .scaledFont(size: 12, relativeTo: .footnote)
                        .foregroundStyle(DesignTokens.inkSecondary)
                    if library.tracks.isEmpty {
                        Text(library.isLoading
                             ? "正在加载曲库…"
                             : "曲库是空的，先导入 MIDI")
                            .scaledFont(size: 13, relativeTo: .subheadline)
                            .foregroundStyle(DesignTokens.inkSecondary)
                    } else {
                        // 全曲库一次建行会卡（网格格内
                        // Lazy 不生效）：搜索过滤+只建
                        // 前 60 行，搜得到才加得到不丢功能
                        featureField($addSearch,
                                     hint: "搜索曲名")
                    }
                    let addCandidates = library.tracks.filter {
                        addSearch.isEmpty
                            || library.displayTitle(for: $0)
                                .localizedCaseInsensitiveContains(
                                    addSearch)
                    }
                    ForEach(Array(addCandidates.prefix(60))) {
                        track in
                        let inside = playlist.trackIDs.contains(track.id)
                        trackRow(track, trailing: inside
                                 ? "已在单内" : "＋ 加入",
                                 queue: library.tracks,
                                 playlistID: playlist.id) {
                            if store.addTrack(
                                playlistID: playlist.id,
                                trackID: track.id) {
                                status = "已加入「"
                                    + library.displayTitle(
                                        for: track) + "」"
                            } else if inside {
                                status = "已在歌单内"
                            } else if store.saveBlocked {
                                status = UI2PlaylistStore
                                    .blockedMessage
                            } else {
                                status = "歌单已达上限 "
                                    + "\(UI2PlaylistStore.maxTracks) 首"
                            }
                        }
                    }
                    if addCandidates.count > 60 {
                        Text("共 \(addCandidates.count) 首，"
                             + "只显示前 60 首，搜索曲名"
                             + "缩小范围")
                            .scaledFont(size: 12, relativeTo: .footnote)
                            .foregroundStyle(
                                DesignTokens.inkSecondary)
                    } else if addCandidates.isEmpty
                        && !library.tracks.isEmpty {
                        Text("没有匹配「\(addSearch)」的歌")
                            .scaledFont(size: 12, relativeTo: .footnote)
                            .foregroundStyle(
                                DesignTokens.inkSecondary)
                    }
                }
                if resolved.isEmpty {
                    Text(missing > 0
                         ? "歌单里的 \(missing) 首已不在曲库，点「添加曲目」重新选曲。"
                         : "歌单是空的，点「添加曲目」选曲。")
                        .scaledFont(size: 13, relativeTo: .subheadline)
                        .foregroundStyle(DesignTokens.inkSecondary)
                }
                let visibleCount = min(
                    visibleTrackCounts[playlist.id] ?? 60,
                    resolved.count)
                ForEach(Array(resolved.prefix(visibleCount)
                            .enumerated()),
                        id: \.element.id) { index, track in
                    HStack(spacing: 6) {
                        trackRow(track, trailing: "▶",
                                 queue: resolved,
                                 playlistID: playlist.id) {
                            playQueue(resolved, start: track)
                        }
                        featureChip("↑", false) {
                            moveResolved(playlist,
                                         resolved: resolved,
                                         from: index, delta: -1)
                        }
                        .disabled(index == 0)
                        .opacity(index == 0 ? 0.4 : 1)
                        featureChip("↓", false) {
                            moveResolved(playlist,
                                         resolved: resolved,
                                         from: index, delta: 1)
                        }
                        .disabled(index >= resolved.count - 1)
                        .opacity(index >= resolved.count - 1 ? 0.4 : 1)
                        featureChip("移除", false, danger: true) {
                            if !store.removeTrack(
                                playlistID: playlist.id,
                                trackID: track.id) {
                                status = store.saveBlocked
                                    ? UI2PlaylistStore
                                        .blockedMessage
                                    : "移除失败，未移除。"
                            }
                        }
                    }
                }
                if visibleCount < resolved.count {
                    featureChip(
                        "显示更多（已显示 \(visibleCount)"
                            + "/共 \(resolved.count)）",
                        false) {
                        visibleTrackCounts[playlist.id] =
                            visibleCount + 60
                    }
                }
                }
                .transition(.gradientBlurPop)
            }
        }
        .padding(16)
        .background(RoundedRectangle(
            cornerRadius: DesignTokens.cardRadius, style: .continuous)
            .fill(DesignTokens.card))
        .overlay(RoundedRectangle(
            cornerRadius: DesignTokens.cardRadius, style: .continuous)
            .stroke(DesignTokens.glassStroke,
                    lineWidth: DesignTokens.glassStrokeWidth))
    }

    /// 按解析后相邻曲移动：trackIDs 里混有已删曲目时，
    /// 解析下标 != trackIDs 下标，直接用解析下标会移错曲。
    private func moveResolved(_ playlist: UI2Playlist,
                              resolved: [CoreTrack],
                              from index: Int, delta: Int) {
        let target = index + delta
        guard resolved.indices.contains(index),
              resolved.indices.contains(target),
              let from = playlist.trackIDs.firstIndex(
                  of: resolved[index].id),
              let to = playlist.trackIDs.firstIndex(
                  of: resolved[target].id)
        else { return }
        if !store.moveTrack(playlistID: playlist.id,
                            from: from, to: to),
           store.saveBlocked {
            status = UI2PlaylistStore.blockedMessage
        }
    }

    // MARK: 智能列表

    @State private var smartKind: UI2SmartList = .recent

    private var smartTab: some View {
        let list = smartKind.tracks(from: library)
        return VStack(spacing: 12) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(UI2SmartList.allCases) { item in
                        featureChip(item.label, smartKind == item) {
                            smartKind = item
                        }
                    }
                    featureChip("播放全部", false) {
                        if let first = list.first {
                            playQueue(list, start: first)
                        }
                    }
                    .disabled(list.isEmpty)
                    .opacity(list.isEmpty ? 0.4 : 1)
                }
            }
            .scrollEdgeGradientBlur(axis: .horizontal, leading: 24, trailing: 24)
            if list.isEmpty {
                Text(smartEmptyText)
                    .scaledFont(size: 13, relativeTo: .subheadline)
                    .foregroundStyle(DesignTokens.inkSecondary)
            }
            ScrollView(.vertical, showsIndicators: false) {
                // 按可用宽自适应列数：手机竖 1 列、
                // 横屏/iPad 2 列、宽屏 3 列，不再
                // iPad 单列拉满整行空一大截
                LazyVGrid(columns: [GridItem(
                    .adaptive(minimum: 340), spacing: 8)],
                    spacing: 8) {
                    ForEach(list) { track in
                        smartRow(track, list: list)
                    }
                }
            }
            .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
        .contentMargins(.bottom, 24, for: .scrollContent)
        }
    }

    private func smartRow(_ track: CoreTrack,
                          list: [CoreTrack]) -> some View {
        HStack(spacing: 6) {
            trackRow(track, trailing: "▶", queue: list) {
                playQueue(list, start: track)
            }
            featureChip(
                library.isFavorite(track)
                    ? "♥ 已收藏" : "♡ 收藏",
                library.isFavorite(track)) {
                library.toggleFavorite(track)
            }
        }
    }

    private var smartEmptyText: String {
        if library.tracks.isEmpty {
            return library.isLoading
                ? "正在加载曲库…"
                : "曲库是空的，先导入 MIDI"
        }
        switch smartKind {
        case .recent: return "还没有播放记录，播一首就会出现在这里。"
        case .favorites: return "还没有收藏曲目。"
        case .neverPlayed: return "曲库里的曲都播过了。"
        case .longest, .mostNotes: return "曲库是空的，先导入 MIDI"
        }
    }

    // MARK: 共用件

    private func trackRow(_ track: CoreTrack, trailing: String,
                          queue: [CoreTrack] = [],
                          playlistID: String? = nil,
                          action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(library.displayTitle(for: track))
                        .scaledFont(size: 14, weight: .semibold, relativeTo: .body)
                        .foregroundStyle(DesignTokens.ink)
                        .lineLimit(1)
                    Text(track.subtitle(displayTitle: library.displayTitle(for: track)))
                        .truncationMode(.middle)
                        .scaledFont(size: 11, relativeTo: .caption)
                        .foregroundStyle(DesignTokens.inkSecondary)
                        .lineLimit(1)
                }
                Spacer()
                Text(trailing)
                    .scaledFont(size: 12, weight: .bold, relativeTo: .footnote)
                    .foregroundStyle(DesignTokens.inkSecondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(RoundedRectangle(cornerRadius: DesignTokens.smallCardRadius,
                                         style: .continuous)
                .fill(DesignTokens.cardStrong))
            .contentShape(RoundedRectangle(cornerRadius: DesignTokens.smallCardRadius,
                                           style: .continuous))
        }
        .buttonStyle(PressScaleButtonStyle())
        .contextMenu {
            UI2TrackMenuItems(track: track, queue: queue,
                              playlistID: playlistID)
        }
    }

    private func featureField(_ text: Binding<String>,
                              hint: String) -> some View {
        TextField(hint, text: text,
                  prompt: Text(hint)
                      .foregroundStyle(
                          DesignTokens.inkSecondary))
            .scaledFont(size: 14, relativeTo: .body)
            .foregroundStyle(DesignTokens.ink)
            .autocorrectionDisabled()
            .submitLabel(.done)
            .padding(.horizontal, 12)
            .frame(height: 44)
            .background(RoundedRectangle(cornerRadius: DesignTokens.smallCardRadius,
                                         style: .continuous)
                .fill(DesignTokens.cardStrong))
    }
}

func featureChip(_ title: String, _ selected: Bool,
                 danger: Bool = false,
                 action: @escaping () -> Void) -> some View {
    // 选中态只留一层胶囊：tint 玻璃单源
    // （liquidGlassButton 内垫 tint+折射），
    // 不再黑胶囊底叠玻璃胶囊双层
    let tint: Color? = selected
        ? DesignTokens.barSelectedFill : nil
    return Button(action: action) {
        Text(title)
            .scaledFont(size: 13, weight: .semibold, relativeTo: .subheadline)
            .lineLimit(1)
            .foregroundStyle(
                danger ? DesignTokens.danger
                    : selected ? Color.white
                    : DesignTokens.ink)
            .padding(.horizontal, 14)
            .frame(height: DesignTokens
                .capsuleSecondaryHeight)
            // 文字容器不用 clear 玻璃（对比不可控）
            .liquidGlassButton(in: Capsule(), tint: tint)
            .contentShape(Capsule())
    }
    .buttonStyle(PressScaleButtonStyle())
}

// MARK: 批量导出（WCExporter 逐首真回执打包 zip）

private struct UI2BatchReceipt: Identifiable {
    var id = UUID()
    var title: String
    var ok: Bool
    var detail: String
}

private struct UI2ShareItem: Identifiable {
    var id = UUID()
    var url: URL
}

private struct UI2ShareSheet: UIViewControllerRepresentable {
    let url: URL
    let onFinished: (Bool) -> Void
    func makeUIViewController(
        context: Context) -> UIActivityViewController {
        let vc = UIActivityViewController(
            activityItems: [url],
            applicationActivities: nil)
        vc.completionWithItemsHandler = { _, completed, _, _ in
            DispatchQueue.main.async { onFinished(completed) }
        }
        return vc
    }
    func updateUIViewController(
        _ vc: UIActivityViewController, context: Context) {}
}

struct UI2BatchExportView: View {
    @EnvironmentObject private var library: CoreLibrary
    @Environment(\.verticalSizeClass)
    private var verticalSizeClass
    private var isCompactHeight: Bool {
        UI2Landscape.isCompact(verticalSizeClass)
    }
    @State private var selected: Set<String> = []
    @State private var kind: WCExportKind = .structure
    @State private var exporting = false
    @State private var progressText: String?
    @State private var receipts: [UI2BatchReceipt] = []
    @State private var confirmMismatch = false
    @State private var shareItem: UI2ShareItem?
    @State private var lastBatchURL: URL?
    @State private var lastBatchShared = false
    @State private var task: Task<Void, Never>?
    @State private var batchTask: Task<
        (zipURL: URL?, receipts: [UI2BatchReceipt],
         cancelled: Bool), Never>?
    /// 批量代际：取消/切页后旧批的迟到进度与
    /// 收尾不得写回（更不得覆盖新一批的状态/
    /// 分享页）。await batch.value 不响应取消，
    /// 只靠 task.cancel() 拦不住收尾写回。
    @State private var batchGeneration = 0

    private var style: WCCommandStyle {
        WCWorkshopSession.shared.commandStyle
    }
    private var syntax: WCCommandSyntax {
        style.resolve(suggested: kind.suggestedSyntax)
    }
    private var mismatch: Bool {
        style != .follow && syntax != kind.suggestedSyntax
    }
    private var kinds: [WCExportKind] {
        [.structure, .flatWorld, .mcworld, .functionPack]
    }
    /// 选中里仍在曲库的数目（删曲后 selected 留旧 id，
    /// 显示/按钮一律按此数，不报假数、不落空）
    private var chosenCount: Int {
        library.tracks.filter { selected.contains($0.id) }
            .count
    }

    // body 拆子视图：整段 VStack 一次推断在 CI 超时
    // （730 行 Text 拼接处报错），逐段独立推断
    /// 存档加密状态跟随工坊选择器（S3）：结构文件不含
    /// 数据库不适用，其余明示当前选择，绝不默认明文
    /// 悄悄导出。选择器在工坊导出步，持久化同键。
    private var saveEncryption: WCSaveEncryption {
        WCWorkshopSession.shared.saveEncryption
    }
    private var encryptionNote: String {
        kind == .structure
            ? "结构文件不含存档数据库，加密设置不适用"
            : "存档状态跟随工坊选择器：\(saveEncryption.label)"
                + "（\(saveEncryption.detail)）"
    }

    private var hintText: String {
        "语法跟随工坊设置：\(syntax.label) · \(encryptionNote) · 已选 \(chosenCount) 首 · 逐首真导出打包一个 zip，超限单首失败不拖累整批"
    }

    private var kindPicker: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(kinds) { item in
                    featureChip(item.label, kind == item) {
                        kind = item
                        confirmMismatch = false
                    }
                    .disabled(exporting)
                    .opacity(exporting ? 0.5 : 1)
                }
            }
        }
        .scrollEdgeGradientBlur(axis: .horizontal, leading: 24, trailing: 24)
    }

    private var exportTitle: String {
        confirmMismatch
            ? "确认按\(syntax.label)导出"
            : "批量导出 \(chosenCount) 首"
    }

    private var actionRow: some View {
        HStack(spacing: 8) {
            featureChip("全选", false) {
                selected = Set(library.tracks.map(\.id))
            }
            .disabled(exporting)
            featureChip("清空", false) { selected = [] }
                .disabled(exporting)
            Spacer()
            if exporting {
                featureChip("取消导出", false, danger: true) {
                    // detached 不继承外层取消，必须
                    // 直接取消批量任务本体
                    batchGeneration += 1
                    exporting = false
                    progressText = "批量导出已取消。"
                    batchTask?.cancel()
                    task?.cancel()
                }
            } else {
                featureChip(exportTitle, true) { startExport() }
                    .disabled(chosenCount == 0)
                    .opacity(chosenCount == 0 ? 0.4 : 1)
            }
        }
    }

    /// 横屏操作行：无 Spacer 的自然宽版，与格式
    /// 选择同行不互相挤压（actionRow 的 Spacer
    /// 在同行时宽度不可控）。
    private var compactActionRow: some View {
        HStack(spacing: 8) {
            featureChip("全选", false) {
                selected = Set(library.tracks.map(\.id))
            }
            .disabled(exporting)
            featureChip("清空", false) { selected = [] }
                .disabled(exporting)
            if exporting {
                featureChip("取消导出", false, danger: true) {
                    batchGeneration += 1
                    exporting = false
                    progressText = "批量导出已取消。"
                    batchTask?.cancel()
                    task?.cancel()
                }
            } else {
                featureChip(exportTitle, true) { startExport() }
                    .disabled(chosenCount == 0)
                    .opacity(chosenCount == 0 ? 0.4 : 1)
            }
        }
    }

    @ViewBuilder
    private var progressView: some View {
        VStack(alignment: .leading, spacing: 8) {
        if let progressText {
            Text(progressText)
                .scaledFont(size: 13, relativeTo: .subheadline)
                .foregroundStyle(mismatch && confirmMismatch
                                 ? DesignTokens.danger
                                 : DesignTokens.inkSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        if let lastBatchURL, !exporting {
            featureChip(
                lastBatchShared
                    ? "再次分享批量 zip"
                    : "再次分享批量 zip（待保存）",
                false) {
                if FileManager.default.fileExists(
                    atPath: lastBatchURL.path) {
                    shareItem = UI2ShareItem(url: lastBatchURL)
                } else {
                    progressText = "批量 zip 缓存已清理，"
                        + "请重新导出。"
                    self.lastBatchURL = nil
                }
            }
        }
        }
    }

    private func receiptText(_ receipt: UI2BatchReceipt) -> String {
        let mark: String = receipt.ok ? "✓ " : "✗ "
        return "\(mark)\(receipt.title)：\(receipt.detail)"
    }

    private func receiptRow(_ receipt: UI2BatchReceipt) -> some View {
        let color: Color = receipt.ok
            ? DesignTokens.ink
            : DesignTokens.danger
        return Text(receiptText(receipt))
            .scaledFont(size: 12, relativeTo: .footnote)
            .foregroundStyle(color)
    }

    @ViewBuilder
    private var receiptsView: some View {
        if !receipts.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                if isCompactHeight {
                    // 横屏回执双列，高度让给勾选列表
                    LazyVGrid(columns: [
                        GridItem(.flexible(), spacing: 12,
                                 alignment: .leading),
                        GridItem(.flexible(), spacing: 12,
                                 alignment: .leading),
                    ], alignment: .leading, spacing: 4) {
                        ForEach(Array(receipts.prefix(8))) {
                            receipt in
                            receiptRow(receipt)
                        }
                    }
                } else {
                    ForEach(Array(receipts.prefix(8))) {
                        receipt in
                        receiptRow(receipt)
                    }
                }
                if receipts.count > 8 {
                    Text("…另有 \(receipts.count - 8) 条回执")
                        .scaledFont(size: 12, relativeTo: .footnote)
                        .foregroundStyle(DesignTokens.inkSecondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private var emptyView: some View {
        if library.tracks.isEmpty {
            Text(library.isLoading
                 ? "正在加载曲库…"
                 : "曲库是空的，先导入 MIDI")
                .scaledFont(size: 13, relativeTo: .subheadline)
                .foregroundStyle(DesignTokens.inkSecondary)
        }
    }

    private func trackRow(_ track: CoreTrack) -> some View {
        let checked: Bool = selected.contains(track.id)
        let title: String = library.displayTitle(for: track)
        let subtitle: String = track.subtitle(displayTitle: title)
        let checkLabel: String = checked ? "☑ 已选" : "☐ 选择"
        return Button {
            guard !exporting else { return }
            if checked {
                selected.remove(track.id)
            } else {
                selected.insert(track.id)
            }
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .scaledFont(size: 14, weight: .semibold, relativeTo: .body)
                        .foregroundStyle(DesignTokens.ink)
                        .lineLimit(1)
                    Text(subtitle)
                        .truncationMode(.middle)
                        .scaledFont(size: 11, relativeTo: .caption)
                        .foregroundStyle(DesignTokens.inkSecondary)
                        .lineLimit(1)
                }
                Spacer()
                Text(checkLabel)
                    .scaledFont(size: 13, weight: .bold, relativeTo: .subheadline)
                    .foregroundStyle(checked
                                     ? DesignTokens.ink
                                     : DesignTokens.inkSecondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(RoundedRectangle(
                cornerRadius: DesignTokens.smallCardRadius, style: .continuous)
                .fill(DesignTokens.cardStrong))
            .contentShape(RoundedRectangle(
                cornerRadius: DesignTokens.smallCardRadius, style: .continuous))
        }
        .buttonStyle(PressScaleButtonStyle())
    }

    private var trackList: some View {
        ScrollView(.vertical, showsIndicators: false) {
            // 按可用宽自适应列数：横屏/iPad 双列、
            // 宽屏三列，勾选少滚动（同智能列表口径）
            LazyVGrid(columns: [GridItem(
                .adaptive(minimum: 340), spacing: 8)],
                spacing: 8) {
                ForEach(library.tracks) { track in
                    trackRow(track)
                }
            }
        }
        .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
        .contentMargins(.bottom, 24, for: .scrollContent)
    }

    var body: some View {
        // 横屏格式/全选/导出同行、提示单行，
        // 高度让给勾选列表；竖屏原三行堆叠。
        VStack(spacing: isCompactHeight ? 8 : 12) {
            if isCompactHeight {
                HStack(spacing: 8) {
                    kindPicker
                    compactActionRow
                }
                Text(hintText)
                    .scaledFont(size: 11, relativeTo: .caption)
                    .foregroundStyle(
                        DesignTokens.inkSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .frame(maxWidth: .infinity,
                           alignment: .leading)
            } else {
                kindPicker
                Text(hintText)
                    .scaledFont(size: 12, relativeTo: .footnote)
                    .foregroundStyle(
                        DesignTokens.inkSecondary)
                    .frame(maxWidth: .infinity,
                           alignment: .leading)
                actionRow
            }
            progressView
            receiptsView
            emptyView
            trackList
        }
        .sheet(item: $shareItem) { item in
            UI2ShareSheet(url: item.url) { completed in
                if completed {
                    lastBatchShared = true
                    WCWorkshopSession.shared.markShared(
                        key: item.url.path,
                        fileName: item.url.lastPathComponent,
                        kindLabel: "功能页批量导出")
                    progressText = "已分享/保存批量 zip"
                        + "「\(item.url.lastPathComponent)」"
                        + "，导出记录已落。"
                } else if !lastBatchShared {
                    progressText = "批量 zip 已生成但还没"
                        + "保存/分享：点下方「再次分享」"
                        + "再保存。"
                }
            }
        }
        .onChange(of: library.tracks.map(\.id)) { _, ids in
            selected.formIntersection(Set(ids))
        }
        .onChange(of: selected) { _, _ in
            if !exporting { confirmMismatch = false }
        }
        .onChange(of: syntax.label) { _, _ in
            confirmMismatch = false
        }
        .onDisappear {
            // 切页签/关 Sheet：取消批量，不留后台导出
            // 完成后往已销毁视图塞分享页
            batchGeneration += 1
            exporting = false
            batchTask?.cancel()
            task?.cancel()
        }
    }

    private func startExport() {
        let chosen = library.tracks.filter { selected.contains($0.id) }
        guard !exporting else { return }
        guard !chosen.isEmpty else {
            selected = []
            progressText = "所选曲目已不在曲库，请重新选择。"
            return
        }
        if mismatch && !confirmMismatch {
            confirmMismatch = true
            progressText = "警告：你选的是\(syntax.label)，与该格式"
                + "通常用的语法不一致，进游戏可能无声。"
                + "再点一次按\(syntax.label)继续。"
            return
        }
        exporting = true
        lastBatchURL = nil
        lastBatchShared = false
        batchGeneration += 1
        let generation = batchGeneration
        receipts = []
        let exportKind = kind
        let exportSyntax = syntax
        // 加密状态在开工时定格：导出中途改选择器
        // 不让整批一半加密一半明文。
        let exportEncryption = saveEncryption
        let encryptionLabel = exportKind == .structure
            ? "结构文件（无存档数据库）"
            : exportEncryption.label
        let titles = Dictionary(
            chosen.map { ($0.id, library.displayTitle(for: $0)) },
            uniquingKeysWith: { first, _ in first })
        let batch = Task.detached(priority: .userInitiated) {
            Self.runBatch(chosen: chosen, titles: titles,
                          kind: exportKind, syntax: exportSyntax,
                          saveEncryption: exportEncryption,
                          onProgress: { text in
                              Task { @MainActor in
                                  // 旧版批量全程无进度文案，
                                  // 长批看起来像卡死；已取消/
                                  // 被新批取代的进度不写回
                                  guard generation
                                      == batchGeneration,
                                      exporting else { return }
                                  progressText = text
                              }
                          })
        }
        batchTask = batch
        task = Task {
            let result = await batch.value
            // 已取消（切页/点取消后又开了新批）：
            // 旧批收尾不写状态、不弹分享页。
            guard generation == batchGeneration,
                  !Task.isCancelled else { return }
            receipts = result.receipts
            exporting = false
            confirmMismatch = false
            batchTask = nil
            if result.cancelled {
                progressText = "批量导出已取消（已完成 "
                    + "\(result.receipts.count) 首，未打包）。"
            } else if let url = result.zipURL {
                progressText = "批量导出完成（\(encryptionLabel)）：成功 "
                    + "\(result.receipts.filter(\.ok).count) 首，失败 "
                    + "\(result.receipts.filter { !$0.ok }.count) 首，"
                    + "已打包 zip。"
                lastBatchURL = url
                lastBatchShared = false
                shareItem = UI2ShareItem(url: url)
            } else {
                progressText = "批量导出全部失败，没有生成文件，"
                    + "原因见上方回执。"
            }
        }
    }

    /// 后台逐首导出：解析→估算预检（螺旋超体积自动切
    /// 紧凑，与安卓批量同口径）→WCExporter.exportToFile
    /// （原子落盘+回读校验真回执）→WCZip.writeFiles 流式
    /// 打包（旧版全部条目 Data+整包 Data 双驻留）→回读
    /// 逐条目 CRC 核对 + 整包 SHA-256 回执。
    private nonisolated static func runBatch(
        chosen: [CoreTrack], titles: [String: String],
        kind: WCExportKind, syntax: WCCommandSyntax,
        saveEncryption: WCSaveEncryption,
        onProgress: @escaping @Sendable (String) -> Void
    ) -> (zipURL: URL?, receipts: [UI2BatchReceipt],
          cancelled: Bool) {
        var receipts: [UI2BatchReceipt] = []
        var fileEntries: [WCZip.FileEntry] = []
        var usedNames: Set<String> = []
        // UUID 目录/文件名：旧版秒级时间戳，同秒两批互相
        // 覆盖、临时目录撞车
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "batch-export-\(UUID().uuidString)",
                isDirectory: true)
        try? FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        // 模板只读一次（旧版逐首重读）；失败保持 nil 交
        // 导出器降级并在回执 warning 明示，不假装
        let levelDat = kind == .structure
            ? nil : try? WCLevelDatTemplate.data()

        for (index, track) in chosen.enumerated() {
            if Task.isCancelled { break }
            let title = titles[track.id] ?? track.displayTitle
            onProgress("正在导出 \(index + 1)/\(chosen.count)：\(title)")
            do {
                let parsed = try CoreLibrary.parse(track: track)
                let song = makeSong(track: track, title: title,
                                    parsed: parsed)
                var options = WCOptions(
                    title: title, layout: .spiral, autoSide: true,
                    syntax: syntax,
                    saveEncryption: saveEncryption)
                // 预检：超限先拦不建命令串；螺旋长曲体积
                // 平方膨胀超限时自动切紧凑满铺，别整首必
                // 失败（批量无布局选择器，与安卓一致）
                var estimate = WCEngine.estimate(song, options)
                var layoutNote = ""
                if estimate.limitError != nil,
                   estimate.blocks <= WCEngine.maxExportBlocks {
                    options.layout = .dense
                    // 布局不影响去重计数，只重算尺寸公式
                    estimate = WCEngine.estimateFromCounts(
                        events: estimate.events,
                        baseEvents: estimate.baseEvents, options)
                    layoutNote = " · 紧凑布局"
                }
                if let limitError = estimate.limitError {
                    throw WCError(limitError)
                }
                guard estimate.events > 0 else {
                    throw WCError("没有可导出的命令")
                }
                let base = WCEngine.sanitizeFileBase(
                    title.isEmpty ? "音乐" : title, fallback: "音乐")
                let rawName = kind.fileName(base: base, syntax: syntax)
                let ext = (rawName as NSString).pathExtension
                let stem = (rawName as NSString)
                    .deletingPathExtension
                var fileName = rawName
                var suffix = 2
                // 大小写不敏感去重（解压到不敏感文件系统
                // 不互相覆盖）；后缀拼原 stem，不叠 -2-3
                while usedNames.contains(fileName.lowercased()) {
                    fileName = "\(stem)-\(suffix).\(ext)"
                    suffix += 1
                }
                usedNames.insert(fileName.lowercased())
                let destination = dir.appendingPathComponent(fileName)
                // 取消透传：进度回调里查批量任务取消并
                // 触发令牌，单首长导出中途也能停（旧版
                // 只能等整首做完）
                let token = WCCancelToken()
                let receipt = try WCExporter.exportToFile(
                    kind: kind, song: song, opt: options,
                    destination: destination, fileName: fileName,
                    levelDatTemplate: levelDat,
                    onProgress: { _, _ in
                        if Task.isCancelled { token.cancel() }
                    },
                    cancel: token)
                let size = (try? FileManager.default
                    .attributesOfItem(atPath: destination.path)[.size]
                    as? Int) ?? nil
                guard size == receipt.byteCount else {
                    throw WCError("导出回读字节不一致")
                }
                fileEntries.append(WCZip.FileEntry(
                    name: fileName, url: destination,
                    storeOnly: kind != .structure))
                receipts.append(UI2BatchReceipt(
                    title: title, ok: true,
                    detail: "\(fileName) · \(receipt.blocks.formatted()) 块 · "
                        + ByteCountFormatter.string(
                            fromByteCount: Int64(receipt.byteCount),
                            countStyle: .file)
                        + (kind == .structure
                            ? ""
                            : " · \(saveEncryption.label)")
                        + layoutNote
                        + (receipt.warning.map { " · \($0)" } ?? "")))
            } catch is CancellationError {
                break
            } catch {
                receipts.append(UI2BatchReceipt(
                    title: title, ok: false,
                    detail: error.localizedDescription))
            }
        }
        if Task.isCancelled {
            return (nil, receipts, true)
        }
        guard !fileEntries.isEmpty else {
            return (nil, receipts, false)
        }
        let stamp = Int(Date().timeIntervalSince1970)
        let zipURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "批量导出-\(stamp)-\(UUID().uuidString.prefix(8)).zip")
        do {
            onProgress("打包并回读校验批量 zip（\(fileEntries.count) 首）…")
            let manifest = try WCZip.writeFiles(
                fileEntries, to: zipURL)
            // 回读校验：条目名/大小/CRC 与写入清单逐项一致
            // （逐条目解压验 CRC，坏包删掉不交分享）
            let reader = try WCZipReader(url: zipURL)
            defer { reader.close() }
            guard reader.entries.count == manifest.count else {
                throw WCError("批量 zip 回校验条目数不一致，请重试")
            }
            for (meta, expected) in zip(reader.entries, manifest) {
                guard meta.name == expected.name,
                      meta.rawSize == expected.rawSize,
                      meta.crc == expected.crc else {
                    throw WCError("批量 zip 回校验不一致，请重试")
                }
                _ = try reader.entryData(
                    meta, maxBytes: max(1, meta.rawSize))
            }
            // 整包 SHA-256 流式算（回执可核对，不整读内存）
            var hasher = SHA256()
            let handle = try FileHandle(forReadingFrom: zipURL)
            defer { try? handle.close() }
            while let chunk = try handle.read(upToCount: 65_536),
                  !chunk.isEmpty {
                hasher.update(data: chunk)
            }
            let sha = hasher.finalize()
                .map { String(format: "%02x", $0) }.joined()
            let zipSize = (try? FileManager.default
                .attributesOfItem(atPath: zipURL.path)[.size]
                as? Int) ?? 0
            receipts.append(UI2BatchReceipt(
                title: "打包", ok: true,
                detail: ByteCountFormatter.string(
                    fromByteCount: Int64(zipSize),
                    countStyle: .file)
                    + " · SHA \(sha.prefix(12))（已回读校验）"))
            return (zipURL, receipts, false)
        } catch {
            // 坏包不留临时目录冒充成品
            try? FileManager.default.removeItem(at: zipURL)
            return (nil, receipts + [UI2BatchReceipt(
                title: "打包", ok: false,
                detail: error.localizedDescription)], false)
        }
    }

    /// CoreParsedMIDI -> WCSong（与工坊同口径：
    /// gameTick = 5 + round(秒*20)，program 按时间线二分）。
    private nonisolated static func makeSong(
        track: CoreTrack, title: String,
        parsed: CoreParsedMIDI) -> WCSong {
        var timelines: [Int: [(tick: Int64, program: Int)]] = [:]
        for event in parsed.events where event.kind == 0xC0 {
            timelines[event.channel, default: []]
                .append((event.tick, Int(event.data1)))
        }
        func program(channel: Int, atTick tick: Int64) -> Int {
            guard let line = timelines[channel], !line.isEmpty
            else {
                return parsed.channels
                    .first { $0.channel == channel }?.program ?? 0
            }
            var lo = 0
            var hi = line.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if line[mid].tick <= tick { lo = mid + 1 }
                else { hi = mid }
            }
            return lo > 0 ? line[lo - 1].program : 0
        }
        let notes = parsed.notes.map { note in
            WCNote(
                gameTick: 5 + Int((note.start * 20).rounded()),
                channel: note.channel,
                midi: note.pitch,
                velocity: note.velocity,
                sound: note.channel == 9
                    ? .drums
                    : WCSound.forProgram(
                        program(channel: note.channel,
                                atTick: note.startTick)))
        }
        var byChannel: [Int: [WCNote]] = [:]
        for note in notes {
            byChannel[note.channel, default: []].append(note)
        }
        let channels = parsed.channels.map { info in
            let list = byChannel[info.channel] ?? []
            return WCChannel(
                channel: info.channel,
                program: info.program,
                noteCount: list.count,
                minMidi: list.map(\.midi).min() ?? 0,
                maxMidi: list.map(\.midi).max() ?? 0,
                defaultSound: info.channel == 9
                    ? .drums : WCSound.forProgram(info.program))
        }
        return WCSong(id: track.id, title: title,
                      fileName: title + ".mid", notes: notes,
                      channels: channels,
                      durationSec: parsed.duration,
                      bendEventCount: parsed.events.reduce(into: 0) { count, event in
                          if event.kind == 0xE0,
                             (Int(event.data2) << 7
                              | Int(event.data1)) != 8192 {
                              count += 1
                          }
                      })
    }
}

// MARK: 节拍器 · 调音器（AVAudioEngine 真发声）

@MainActor
final class UI2ToneEngine: ObservableObject {
    static let shared = UI2ToneEngine()
    private let engine = AVAudioEngine()
    /// 节拍与参考音分开播放器：共用一个时参考音循环
    /// 会把点击排到循环之后（永不响），停参考音
    /// 又会掐掉节拍。
    private let clickPlayer = AVAudioPlayerNode()
    private let referencePlayer = AVAudioPlayerNode()
    @Published private(set) var referenceName: String?

    private init() {
        engine.attach(clickPlayer)
        engine.attach(referencePlayer)
        let format = AVAudioFormat(
            standardFormatWithSampleRate: 44100, channels: 1)!
        engine.connect(clickPlayer, to: engine.mainMixerNode,
                       format: format)
        engine.connect(referencePlayer,
                       to: engine.mainMixerNode,
                       format: format)
    }

    /// 启动失败如实返回 false，UI 不假装在响。
    @discardableResult
    private func ensureRunning() -> Bool {
        if engine.isRunning { return true }
        do {
            try AVAudioSession.sharedInstance().setCategory(
                .playback, mode: .default)
            try AVAudioSession.sharedInstance()
                .setActive(true)
            try engine.start()
            return engine.isRunning
        } catch {
            return false
        }
    }

    private func toneBuffer(freq: Double, seconds: Double,
                            decay: Bool) -> AVAudioPCMBuffer? {
        let rate = 44100.0
        let frames = AVAudioFrameCount(rate * seconds)
        guard let format = AVAudioFormat(
            standardFormatWithSampleRate: rate, channels: 1),
            let buffer = AVAudioPCMBuffer(
                pcmFormat: format, frameCapacity: frames),
            let channel = buffer.floatChannelData?[0]
        else { return nil }
        buffer.frameLength = frames
        for i in 0..<Int(frames) {
            let t = Double(i) / rate
            let env = decay ? 1.0 - Double(i) / Double(frames) : 1.0
            let value = sin(2 * Double.pi * freq * t) * 0.75
                + sin(4 * Double.pi * freq * t) * 0.2
            channel[i] = Float(value * env * 0.55)
        }
        return buffer
    }

    /// 节拍点击：强拍 1568Hz 弱拍 1046Hz，60ms 衰减。
    @discardableResult
    func click(accent: Bool) -> Bool {
        guard ensureRunning(),
              let buffer = toneBuffer(
                  freq: accent ? 1568 : 1046,
                  seconds: 0.06, decay: true)
        else { return false }
        if !clickPlayer.isPlaying { clickPlayer.play() }
        clickPlayer.scheduleBuffer(buffer, at: nil,
                                   options: [])
        return true
    }

    /// 参考音持续发声（1 秒缓冲无缝循环），再点同名停。
    /// 返回 false = 没发声（引擎起不来），UI 须明示。
    @discardableResult
    func toggleReference(name: String, freq: Double) -> Bool {
        if referenceName == name {
            stopReference()
            return true
        }
        guard ensureRunning(),
              let buffer = toneBuffer(
                  freq: freq, seconds: 1.0, decay: false)
        else { return false }
        referencePlayer.stop()
        referencePlayer.scheduleBuffer(
            buffer, at: nil, options: [.loops])
        referencePlayer.play()
        referenceName = name
        return true
    }

    func stopReference() {
        referencePlayer.stop()
        referenceName = nil
    }
}

struct UI2ToolsView: View {
    @Environment(\.verticalSizeClass)
    private var verticalSizeClass
    private var isCompactHeight: Bool {
        UI2Landscape.isCompact(verticalSizeClass)
    }
    @StateObject private var tone = UI2ToneEngine.shared
    @State private var bpm = 100
    @State private var beatsPerBar = 4
    @State private var running = false
    @State private var beat = -1
    @State private var task: Task<Void, Never>?
    @State private var lastTap: Date?
    @State private var tapCount = 0
    @State private var audioStatus: String?

    var body: some View {
        GeometryReader { geo in
        ScrollView(.vertical, showsIndicators: false) {
            // 横屏或宽屏（iPad）节拍器/调音器左右
            // 并排各占半宽；手机竖屏上下堆叠。
            // 旧版只看横屏，iPad 两卡单列拉满整宽
            if isCompactHeight || geo.size.width >= 720 {
                HStack(alignment: .top, spacing: 12) {
                    metronomeCard
                        .frame(maxWidth: .infinity)
                    tunerCard
                        .frame(maxWidth: .infinity)
                }
            } else {
                VStack(spacing: 12) {
                    metronomeCard
                    tunerCard
                }
            }
        }
        }
        .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
        .contentMargins(.bottom, 24, for: .scrollContent)
        .onDisappear {
            stopMetronome()
            tone.stopReference()
        }
    }

    private var metronomeCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("节拍器")
                .scaledFont(size: 16, weight: .bold, relativeTo: .body)
                .foregroundStyle(DesignTokens.ink)
            HStack {
                Text("\(bpm) BPM")
                    .scaledFont(size: 30, weight: .heavy, relativeTo: .title)
                    .foregroundStyle(DesignTokens.ink)
                    // 大字体下不挤拍点行：单行收紧
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                Spacer()
                HStack(spacing: 6) {
                    ForEach(0..<beatsPerBar, id: \.self) { index in
                        Circle()
                            .fill(beat == index
                                  ? (index == 0
                                     ? DesignTokens.accent
                                     : DesignTokens.ink)
                                  : DesignTokens.ink.opacity(0.18))
                            .frame(width: index == 0 ? 16 : 12,
                                   height: index == 0 ? 16 : 12)
                    }
                }
            }
            AdaptiveSlider(value: Binding(
                get: { Double(bpm) },
                set: { bpm = min(max(Int($0), 30), 240) }),
                   in: 30...240, step: 1)
                .tint(DesignTokens.accent)
                .accessibilityLabel("节拍器速度")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach([60, 80, 100, 120, 140, 160],
                            id: \.self) { preset in
                        featureChip("\(preset)", bpm == preset) {
                            bpm = preset
                        }
                    }
                }
            }
            .scrollEdgeGradientBlur(axis: .horizontal, leading: 24, trailing: 24)
            // 横屏半宽卡内此行放不下：横滚不挤压截断；
            // 竖屏原行原样（不套滚动/渐变遮罩）
            if isCompactHeight {
                ScrollView(.horizontal,
                           showsIndicators: false) {
                    beatsPerBarRow
                }
                .scrollEdgeGradientBlur(axis: .horizontal,
                                        leading: 24,
                                        trailing: 24)
            } else {
                beatsPerBarRow
            }
            HStack(spacing: 8) {
                featureChip(running ? "停止" : "开始", true) {
                    if running { stopMetronome() }
                    else { startMetronome() }
                }
                featureChip("点按测速", false) { tapTempo() }
            }
            Text("改 BPM/拍数下一拍生效。")
                .scaledFont(size: 12, relativeTo: .footnote)
                .foregroundStyle(DesignTokens.inkSecondary)
            if let audioStatus {
                Text(audioStatus)
                    .scaledFont(size: 12, weight: .semibold, relativeTo: .footnote)
                    .foregroundStyle(DesignTokens.danger)
            }
        }
        .padding(16)
        .background(RoundedRectangle(
            cornerRadius: DesignTokens.cardRadius, style: .continuous)
            .fill(DesignTokens.card))
    }

    private var beatsPerBarRow: some View {
        HStack(spacing: 8) {
            Text("每小节")
                .scaledFont(size: 13, relativeTo: .subheadline)
                .foregroundStyle(DesignTokens.inkSecondary)
            ForEach(2...6, id: \.self) { count in
                featureChip("\(count) 拍",
                            beatsPerBar == count) {
                    beatsPerBar = count
                    if beat >= count { beat = count - 1 }
                }
            }
        }
    }

    private func startMetronome() {
        stopMetronome()
        running = true
        task = Task { @MainActor in
            var current = 0
            var next = ContinuousClock.now
            while !Task.isCancelled {
                beat = current
                if !tone.click(accent: current == 0) {
                    audioStatus = "音频引擎启动失败，"
                        + "节拍器没有发声"
                    stopMetronome()
                    return
                }
                audioStatus = nil
                let interval = Duration.seconds(
                    60.0 / Double(min(max(bpm, 30), 240)))
                next += interval
                let wait = next - ContinuousClock.now
                if wait > .zero {
                    try? await Task.sleep(for: wait)
                } else {
                    next = ContinuousClock.now
                }
                current = (current + 1) % min(max(beatsPerBar, 2), 6)
            }
        }
    }

    private func stopMetronome() {
        task?.cancel()
        task = nil
        running = false
        beat = -1
    }

    private func tapTempo() {
        let now = Date()
        if let lastTap {
            let gap = now.timeIntervalSince(lastTap)
            if gap >= 0.25 && gap <= 2.0 {
                let measured = min(max(Int(60.0 / gap),
                                       30), 240)
                bpm = tapCount == 0
                    ? measured
                    : min(max((bpm + measured) / 2, 30), 240)
                tapCount += 1
            } else {
                tapCount = 0
            }
        }
        lastTap = now
    }

    private var tunerCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("调音器")
                .scaledFont(size: 16, weight: .bold, relativeTo: .body)
                .foregroundStyle(DesignTokens.ink)
            Text("点音名发声，再点停。A4 = 440Hz。")
                .scaledFont(size: 12, relativeTo: .footnote)
                .foregroundStyle(DesignTokens.inkSecondary)
            Text("吉他标准调弦")
                .scaledFont(size: 12, relativeTo: .footnote)
                .foregroundStyle(DesignTokens.inkSecondary)
            noteChips([
                ("E2 ⑥", 40), ("A2 ⑤", 45), ("D3 ④", 50),
                ("G3 ③", 55), ("B3 ②", 59), ("E4 ①", 64),
            ], showFreq: true)
            Text("半音阶 C4–C5")
                .scaledFont(size: 12, relativeTo: .footnote)
                .foregroundStyle(DesignTokens.inkSecondary)
            noteChips(
                ["C4", "C#4", "D4", "D#4", "E4", "F4", "F#4",
                 "G4", "G#4", "A4", "A#4", "B4", "C5"]
                    .enumerated().map { ($0.element, 60 + $0.offset) },
                showFreq: false)
            if let name = tone.referenceName {
                featureChip("停止参考音（\(name)）", false,
                            danger: true) {
                    tone.stopReference()
                }
            }
        }
        .padding(16)
        .background(RoundedRectangle(
            cornerRadius: DesignTokens.cardRadius, style: .continuous)
            .fill(DesignTokens.card))
    }

    private func noteChips(_ notes: [(String, Int)],
                           showFreq: Bool) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 92),
                                     spacing: 8)],
                  alignment: .leading, spacing: 8) {
            ForEach(notes, id: \.0) { name, midi in
                let freq = 440.0 * pow(2.0, Double(midi - 69) / 12.0)
                featureChip(
                    showFreq
                        ? "\(name) · \(String(format: "%.1f", freq))Hz"
                        : name,
                    tone.referenceName == name) {
                    audioStatus = tone.toggleReference(
                        name: name, freq: freq)
                        ? nil
                        : "音频引擎启动失败，参考音没有发声"
                }
            }
        }
    }
}

// MARK: 智能推荐页（本地信号打分，点按整队播放）

struct UI2RecommendView: View {
    @EnvironmentObject private var library: CoreLibrary
    @EnvironmentObject private var player: CorePlayer
    @Environment(\.accessibilityReduceMotion)
    private var reduceMotion
    @Environment(\.verticalSizeClass)
    private var verticalSizeClass
    private var isCompactHeight: Bool {
        UI2Landscape.isCompact(verticalSizeClass)
    }
    /// 快照列表：进页/刷新/曲库增删时重算。点播写
    /// lastPlayed、点收藏改 favorites 都不触发重算，
    /// 列表不跳行、收藏可原地撤销。
    @State private var items: [UI2Recommendation] = []

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 8) {
                featureChip("播放全部", true) {
                    if let first = items.first {
                        play(first.track)
                    }
                }
                .disabled(items.isEmpty)
                .opacity(items.isEmpty ? 0.4 : 1)
                featureChip("刷新", false) { refresh() }
                Spacer()
            }
            if let emptyText {
                Text(emptyText)
                    .scaledFont(size: 13, relativeTo: .subheadline)
                    .foregroundStyle(DesignTokens.inkSecondary)
                    .frame(maxWidth: .infinity,
                           alignment: .leading)
            }
            ScrollView(.vertical, showsIndicators: false) {
                // 按可用宽自适应列数（同智能列表口径）
                LazyVGrid(columns: [GridItem(
                    .adaptive(minimum: 340), spacing: 8)],
                    spacing: 8) {
                    ForEach(items) { item in
                        row(item)
                    }
                }
            }
            .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
            .contentMargins(.bottom, 24, for: .scrollContent)
        }
        .onAppear { refresh() }
        .onChange(of: library.tracksRevision) { _, _ in
            refresh()
        }
    }

    private var emptyText: String? {
        guard items.isEmpty else { return nil }
        if library.tracks.isEmpty {
            return library.isLoading
                ? "正在读取曲库…"
                : "曲库是空的，先导入 MIDI，"
                    + "或到「链接导入」粘贴下载链接。"
        }
        return "暂时没有可推荐的曲目。"
    }

    private func refresh() {
        let next = UI2Recommender.recommendations(
            tracks: library.tracks,
            favorites: library.favorites,
            lastPlayed: library.lastPlayed,
            excludingID: player.currentTrack?.id)
        withAnimation(UI2Motion.resolve(
            reduceMotion: reduceMotion,
            .snappy(duration: 0.32))) {
            items = next
        }
    }

    private func play(_ track: CoreTrack) {
        let queue = items.map(\.track)
        guard queue.contains(where: { $0.id == track.id })
        else { return }
        // 同歌单入口统一口径：当前曲接管+toggle，
        // 别的曲带 resume 单 load，不预记最近播放
        if player.isCurrent(track) {
            player.adoptQueue(queue)
            player.togglePlay()
        } else {
            player.playFromLibrary(
                track, queue: queue,
                resumePosition:
                    library.resumePosition(for: track))
        }
    }

    private func row(_ item: UI2Recommendation) -> some View {
        let track = item.track
        let title = library.displayTitle(for: track)
        return HStack(spacing: 6) {
            Button {
                play(track)
            } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title)
                            .scaledFont(size: 14, weight: .semibold, relativeTo: .body)
                            .foregroundStyle(DesignTokens.ink)
                            .lineLimit(1)
                        Text(item.reason)
                            .scaledFont(size: 12, weight: .semibold, relativeTo: .footnote)
                            .foregroundStyle(DesignTokens.inkSecondary)
                            .lineLimit(1)
                        Text(track.subtitle(displayTitle: title))
                            .truncationMode(.middle)
                            .scaledFont(size: 11, relativeTo: .caption)
                            .foregroundStyle(
                                DesignTokens.inkSecondary)
                            .lineLimit(1)
                    }
                    Spacer()
                    Text("▶")
                        .scaledFont(size: 12, weight: .bold, relativeTo: .footnote)
                        .foregroundStyle(
                            DesignTokens.inkSecondary)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(RoundedRectangle(
                    cornerRadius: DesignTokens.smallCardRadius, style: .continuous)
                    .fill(DesignTokens.cardStrong))
                .contentShape(RoundedRectangle(
                    cornerRadius: DesignTokens.smallCardRadius, style: .continuous))
            }
            .buttonStyle(PressScaleButtonStyle())
            .contextMenu {
                UI2TrackMenuItems(track: track,
                                  queue: items.map(\.track))
            }
            featureChip(
                library.isFavorite(track)
                    ? "♥ 已收藏" : "♡ 收藏",
                library.isFavorite(track)) {
                library.toggleFavorite(track)
            }
        }
    }
}

// MARK: 链接导入（粘贴 MIDI 直链下载导入）
//
// 只下载用户粘贴的直链，不内置目录、不预置曲目。
// 校验：http/https、下载中 64MB 上限熔断、HTTP 状态、
// 落盘后 MThd 文件头；入库走 library.importFile(at:)
//（内部再验 MThd/64MB 并按内容哈希去重）。

@MainActor
final class UI2OnlineImportModel: ObservableObject {
    enum Phase: Equatable {
        case idle, downloading, importing
    }

    @Published private(set) var phase: Phase = .idle
    /// 已知总长时的下载进度 0...1，未知为 nil（转圈）。
    @Published private(set) var progress: Double?
    @Published private(set) var downloadedBytes: Int64 = 0
    @Published private(set) var status: String?
    @Published private(set) var statusIsError = false

    private var downloader: UI2MIDIDownloader?
    private weak var library: CoreLibrary?
    /// 取消标记：下载恰在完成瞬间被取消/切页时，
    /// onFinish 的成功回调可能已排队；靠标记拦下，
    /// 不把用户已取消的曲目偷偷导入曲库。
    private var cancelled = false

    var isBusy: Bool { phase != .idle }

    func start(urlText: String, library: CoreLibrary) {
        guard !isBusy else { return }
        let text = urlText.trimmingCharacters(
            in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            fail("先粘贴 MIDI 下载链接。")
            return
        }
        guard let url = Self.parseURL(text) else {
            fail("链接格式不对，确认复制完整。")
            return
        }
        guard let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            fail("链接要以 http:// 或 https:// 开头。")
            return
        }
        guard let host = url.host, !host.isEmpty else {
            fail("链接不完整，确认复制完整。")
            return
        }
        self.library = library
        cancelled = false
        phase = .downloading
        progress = nil
        downloadedBytes = 0
        status = "正在下载…"
        statusIsError = false
        let downloader = UI2MIDIDownloader()
        self.downloader = downloader
        downloader.onProgress = { [weak self] written, expected in
            Task { @MainActor in
                guard let self, self.phase == .downloading
                else { return }
                self.downloadedBytes = written
                self.progress = expected.map {
                    min(1, Double(written) / Double($0))
                }
            }
        }
        downloader.onFinish = { [weak self] result in
            Task { @MainActor in
                guard let self else {
                    // 页面已销毁：下载到的临时文件
                    // 无人导入也无人清理，必须删掉，
                    // 不在临时目录泄漏整包下载。
                    if case .success(let fileURL) = result {
                        try? FileManager.default.removeItem(
                            at: fileURL
                                .deletingLastPathComponent())
                    }
                    return
                }
                self.downloader = nil
                if self.cancelled {
                    if case .success(let fileURL) = result {
                        try? FileManager.default.removeItem(
                            at: fileURL
                                .deletingLastPathComponent())
                    }
                    self.phase = .idle
                    self.progress = nil
                    self.fail("已取消下载。")
                    return
                }
                switch result {
                case .success(let fileURL):
                    await self.importDownloaded(fileURL)
                case .failure(let failure):
                    self.phase = .idle
                    self.progress = nil
                    self.fail(failure.message)
                }
            }
        }
        downloader.start(url: url)
    }

    func cancel() {
        // 导入阶段已落盘入库、无法撤销，不假装取消；
        // 下载阶段（含完成回调排队中）一律拦下。
        guard phase == .downloading else { return }
        cancelled = true
        downloader?.cancel()
    }

    private func fail(_ message: String) {
        status = message
        statusIsError = true
    }

    /// URL(string:) 拒中文/空格路径时百分号编码再试；
    /// % 手动并入 allowed 集，已编码链接不双重编码。
    private static func parseURL(_ text: String) -> URL? {
        if let url = URL(string: text) { return url }
        let allowed = CharacterSet.urlQueryAllowed
            .union(CharacterSet(charactersIn: "%"))
        guard let encoded = text.addingPercentEncoding(
            withAllowedCharacters: allowed) else {
            return nil
        }
        return URL(string: encoded)
    }

    private func importDownloaded(_ fileURL: URL) async {
        // 临时目录整包清掉，不留下载残留
        defer {
            try? FileManager.default.removeItem(
                at: fileURL.deletingLastPathComponent())
        }
        guard let library else {
            phase = .idle
            progress = nil
            fail("曲库不可用，请重新打开此页再试。")
            return
        }
        guard Self.hasMIDIHeader(fileURL) else {
            phase = .idle
            progress = nil
            fail("下载到的不是 MIDI 文件，"
                + "确认链接指向 .mid 文件，而不是网页。")
            return
        }
        phase = .importing
        progress = nil
        status = "下载完成，正在导入…"
        statusIsError = false
        let knownIDs = Set(library.tracks.map(\.id))
        // P3：导入流水线在后台（读文件/哈希/解析/落盘），
        // 主线程只收结果，播放调度不被拖住。
        let track = await library.importFilesAsync(
            at: [fileURL]).first
        // 结果在此页状态里明说，清掉曲库的全局报错，
        // 免根容器再弹一次同样的 Alert。
        let libraryError = library.errorMessage
        library.errorMessage = nil
        phase = .idle
        if let track, knownIDs.contains(track.id) {
            status = "已在曲库中，未重复导入："
                + library.displayTitle(for: track)
            statusIsError = false
        } else if let track {
            status = "已导入曲库："
                + library.displayTitle(for: track)
            statusIsError = false
        } else {
            fail(libraryError ?? "导入失败，文件可能已损坏。")
        }
    }

    /// MThd 文件头 + 最小头长 14 字节（与入库校验同口径）。
    /// 扩展名只作文件名参考：无扩展名的 CDN 直链只要
    /// 文件头是 MThd 照样入库，.mid 扩展名但内容是
    /// 网页的一律拦下。
    private static func hasMIDIHeader(_ fileURL: URL) -> Bool {
        guard let handle = try? FileHandle(
            forReadingFrom: fileURL) else { return false }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 14),
              head.count >= 14 else { return false }
        return head.prefix(4) == Data("MThd".utf8)
    }
}

/// URLSession 下载：进度回调、64MB 熔断、HTTP 状态校验、
/// 落临时目录（文件名取响应建议名/链接末段，扩展名
/// 归一为 .mid/.midi 供入库命名）。错误一律人话。
private struct UI2DownloadFailure: Error {
    let message: String
}

private final class UI2MIDIDownloader: NSObject,
    URLSessionDownloadDelegate {
    static let maxBytes: Int64 = 64 * 1024 * 1024

    var onProgress: ((Int64, Int64?) -> Void)?
    var onFinish: ((Result<URL, UI2DownloadFailure>) -> Void)?

    private var session: URLSession?
    private var task: URLSessionDownloadTask?
    // presetFailure 由主线程 cancel/熔断写、delegate
    // 队列读，finished 只在 delegate 队列；前者加锁
    // 防数据竞争读到半写状态。
    private let stateLock = NSLock()
    private var presetFailureStorage: String?
    private var presetFailure: String? {
        get {
            stateLock.lock()
            defer { stateLock.unlock() }
            return presetFailureStorage
        }
        set {
            stateLock.lock()
            presetFailureStorage = newValue
            stateLock.unlock()
        }
    }
    private var finished = false

    func start(url: URL) {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 600
        let session = URLSession(
            configuration: config, delegate: self,
            delegateQueue: nil)
        self.session = session
        let task = session.downloadTask(with: url)
        self.task = task
        task.resume()
    }

    func cancel() {
        presetFailure = "已取消下载。"
        task?.cancel()
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        if totalBytesExpectedToWrite > Self.maxBytes
            || totalBytesWritten > Self.maxBytes {
            presetFailure = "文件超过 64MB 上限，已停止下载。"
            downloadTask.cancel()
            return
        }
        onProgress?(totalBytesWritten,
                    totalBytesExpectedToWrite > 0
                        ? totalBytesExpectedToWrite : nil)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        if let http = downloadTask.response
            as? HTTPURLResponse,
           !(200..<300).contains(http.statusCode) {
            finishFailure(Self.httpMessage(http.statusCode))
            return
        }
        let size = (try? FileManager.default
            .attributesOfItem(atPath: location.path)[.size]
            as? Int) ?? nil
        guard let size, size > 0 else {
            finishFailure("下载到的文件是空的，"
                + "确认下载链接有效。")
            return
        }
        guard Int64(size) <= Self.maxBytes else {
            finishFailure("文件超过 64MB 上限，"
                + "已停止下载。")
            return
        }
        let name = Self.fileName(
            suggested: downloadTask.response?.suggestedFilename,
            url: downloadTask.currentRequest?.url
                ?? downloadTask.originalRequest?.url)
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "midi-download-\(UUID().uuidString)",
                isDirectory: true)
        do {
            try FileManager.default.createDirectory(
                at: dir, withIntermediateDirectories: true)
            let destination = dir.appendingPathComponent(name)
            try FileManager.default.moveItem(
                at: location, to: destination)
            finish(.success(destination))
        } catch {
            try? FileManager.default.removeItem(at: dir)
            finishFailure("下载文件保存失败，请重试。")
        }
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        if let error {
            finishFailure(presetFailure
                ?? Self.humanMessage(error))
        } else if !finished {
            finishFailure("下载未完成，请重试。")
        }
        session.finishTasksAndInvalidate()
    }

    private func finishFailure(_ message: String) {
        finish(.failure(UI2DownloadFailure(message: message)))
    }

    private func finish(
        _ result: Result<URL, UI2DownloadFailure>
    ) {
        guard !finished else { return }
        finished = true
        onFinish?(result)
    }

    private static func fileName(
        suggested: String?, url: URL?
    ) -> String {
        var name = suggested ?? url?.lastPathComponent ?? ""
        name = name.removingPercentEncoding ?? name
        // SEC1：建议名来自服务器 Content-Disposition，
        // 可含 ../../ 路径穿越直落曲库绕过校验。
        // 只取最后一段并剥 / 与 \，落点恒在临时目录内。
        name = name.components(separatedBy: "/").last ?? name
        name = name.components(separatedBy: "\\").last ?? name
        name = (name as NSString).lastPathComponent
        name = name.trimmingCharacters(
            in: .whitespacesAndNewlines)
        // 冒号/控制字符在文件系统与分享面板里都会
        // 变样，统一换下划线；前导点防隐藏文件。
        name = String(String.UnicodeScalarView(
            name.unicodeScalars.map {
                CharacterSet(charactersIn: ":")
                    .union(.controlCharacters)
                    .contains($0) ? "_" : $0
            }))
        while name.hasPrefix(".") { name.removeFirst() }
        if name == "." || name == ".." { name = "" }
        let ext = (name as NSString).pathExtension.lowercased()
        var stem = (name as NSString).deletingPathExtension
            .trimmingCharacters(in: .whitespacesAndNewlines)
        // 服务器建议名可长达数百字，超文件系统单名
        // 上限时 moveItem 必失败且重试永远同错；
        // 截到 100 字（保留扩展名口径）再落盘。
        if stem.count > 100 { stem = String(stem.prefix(100)) }
        stem = stem.trimmingCharacters(
            in: .whitespacesAndNewlines)
        if ["mid", "midi"].contains(ext), !stem.isEmpty {
            return stem + "." + ext
        }
        return (stem.isEmpty ? "下载曲目" : stem) + ".mid"
    }

    private static func httpMessage(_ code: Int) -> String {
        switch code {
        case 403:
            return "服务器拒绝下载（403），"
                + "可能需要登录或链接已过期。"
        case 404:
            return "链接打不开（404），确认下载链接没贴错。"
        default:
            return "服务器返回错误（\(code)），下载失败。"
        }
    }

    private static func humanMessage(_ error: Error) -> String {
        switch (error as? URLError)?.code {
        case .cancelled:
            return "已取消下载。"
        case .notConnectedToInternet, .networkConnectionLost:
            return "网络连接中断，检查网络后重试。"
        case .timedOut:
            return "下载超时，检查网络后重试。"
        case .cannotFindHost, .cannotConnectToHost,
             .dnsLookupFailed:
            return "连不上这个地址，确认链接无误。"
        case .appTransportSecurityRequiresSecureConnection:
            return "该链接是 http 明文，系统不允许下载，"
                + "请换 https 开头的下载链接。"
        case .secureConnectionFailed,
             .serverCertificateUntrusted,
             .serverCertificateHasBadDate,
             .serverCertificateNotYetValid:
            return "安全连接失败，服务器证书可能有问题。"
        default:
            return "下载失败：\(error.localizedDescription)"
        }
    }
}

struct UI2LinkImportView: View {
    @EnvironmentObject private var library: CoreLibrary
    @Environment(\.accessibilityReduceMotion)
    private var reduceMotion
    @StateObject private var model = UI2OnlineImportModel()
    @State private var urlText = ""

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 10) {
                Text("粘贴 MIDI 下载链接")
                    .scaledFont(size: 16, weight: .bold, relativeTo: .body)
                    .foregroundStyle(DesignTokens.ink)
                Text("下载后存入曲库，单文件上限 64MB。")
                    .scaledFont(size: 12, relativeTo: .footnote)
                    .foregroundStyle(DesignTokens.inkSecondary)
                HStack(spacing: 8) {
                    TextField("https://…/song.mid",
                              text: $urlText,
                              prompt: Text("https://…/song.mid")
                                  .foregroundStyle(
                                      DesignTokens
                                          .inkSecondary))
                        .scaledFont(size: 14, relativeTo: .body)
                        .foregroundStyle(DesignTokens.ink)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.go)
                        .onSubmit { start() }
                        .disabled(model.isBusy)
                        .padding(.horizontal, 12)
                        .frame(height: 44)
                        .background(RoundedRectangle(
                            cornerRadius: DesignTokens.smallCardRadius,
                            style: .continuous)
                            .fill(DesignTokens.cardStrong))
                    actionButton
                }
                if model.phase == .downloading {
                    if let progress = model.progress {
                        AdaptiveProgressView(value: progress)
                            .tint(DesignTokens.accent)
                    } else {
                        AdaptiveProgressView()
                            .tint(DesignTokens.accent)
                    }
                    Text(progressText)
                        .scaledFont(size: 12, relativeTo: .footnote)
                        .foregroundStyle(
                            DesignTokens.inkSecondary)
                }
                if let status = model.status {
                    Text(status)
                        .scaledFont(size: 13, weight: .semibold, relativeTo: .subheadline)
                        .foregroundStyle(model.statusIsError
                            ? DesignTokens.danger
                            : DesignTokens.inkSecondary)
                        .frame(maxWidth: .infinity,
                               alignment: .leading)
                }
            }
            .padding(16)
            .background(RoundedRectangle(
                cornerRadius: DesignTokens.cardRadius,
                style: .continuous)
                .fill(DesignTokens.card))
            .overlay(RoundedRectangle(
                cornerRadius: DesignTokens.cardRadius,
                style: .continuous)
                .stroke(DesignTokens.glassStroke,
                        lineWidth:
                            DesignTokens.glassStrokeWidth))
        }
        .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
        .contentMargins(.bottom, 24, for: .scrollContent)
        // 滑内容交互式收键盘（粘贴链接输入时）
        .scrollDismissesKeyboard(.interactively)
        .animation(UI2Motion.resolve(
            reduceMotion: reduceMotion,
            .snappy(duration: 0.32)), value: model.phase)
        .animation(UI2Motion.resolve(
            reduceMotion: reduceMotion,
            .snappy(duration: 0.32)), value: model.status)
        .onDisappear {
            // 切页签/关 Sheet 取消下载，不留后台任务
            // 完成后往已销毁视图塞状态（与批量导出同口径）
            model.cancel()
        }
    }

    private var progressText: String {
        let downloaded = "已下载 "
            + ByteCountFormatter.string(
                fromByteCount: model.downloadedBytes,
                countStyle: .file)
        guard let progress = model.progress else {
            return downloaded
        }
        return downloaded
            + "（\(Int((progress * 100).rounded()))%）"
    }

    @ViewBuilder
    private var actionButton: some View {
        switch model.phase {
        case .downloading:
            Button("取消") { model.cancel() }
                .scaledFont(size: 14, weight: .bold, relativeTo: .body)
                .foregroundStyle(DesignTokens.danger)
                .padding(.horizontal, 18)
                .frame(height: 44)
                .background(Capsule()
                    .fill(DesignTokens.cardStrong))
                .buttonStyle(PressScaleButtonStyle())
        case .idle, .importing:
            Button(model.phase == .importing
                   ? "导入中"
                   : (model.statusIsError
                      ? "重试下载" : "下载导入")) { start() }
                .scaledFont(size: 14, weight: .bold, relativeTo: .body)
                .foregroundStyle(DesignTokens.primaryInk)
                .padding(.horizontal, 18)
                .frame(height: 44)
                .liquidGlassButton(in: Capsule(), tint: DesignTokens.primaryFill)
                .buttonStyle(PressScaleButtonStyle())
                .disabled(model.phase == .importing)
                .opacity(model.phase == .importing ? 0.5 : 1)
        }
    }

    private func start() {
        model.start(urlText: urlText, library: library)
    }
}
