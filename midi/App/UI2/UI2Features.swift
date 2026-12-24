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

    private init() {
        if let data = UserDefaults.standard.data(forKey: key),
           let decoded = try? JSONDecoder()
               .decode([UI2Playlist].self, from: data) {
            playlists = Array(decoded.prefix(Self.maxPlaylists))
        }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(playlists) {
            UserDefaults.standard.set(data, forKey: key)
        }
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
        playlists.append(playlist)
        save()
        return playlist
    }

    @discardableResult
    func rename(id: String, name: String) -> Bool {
        let clean = String(name.trimmingCharacters(
            in: .whitespacesAndNewlines).prefix(Self.maxName))
        guard !clean.isEmpty,
              let index = playlists.firstIndex(where: { $0.id == id })
        else { return false }
        playlists[index].name = clean
        save()
        return true
    }

    func delete(id: String) {
        playlists.removeAll { $0.id == id }
        save()
    }

    @discardableResult
    func addTrack(playlistID: String, trackID: String) -> Bool {
        guard let index = playlists
            .firstIndex(where: { $0.id == playlistID }),
            !playlists[index].trackIDs.contains(trackID),
            playlists[index].trackIDs.count < Self.maxTracks
        else { return false }
        playlists[index].trackIDs.append(trackID)
        save()
        return true
    }

    /// 曲目重命名 id 迁移：全部歌单保序替换，
    /// 已含新 id 时去重防同一首出现两次。
    func migrateTrackID(from oldID: String, to newID: String) {
        guard oldID != newID else { return }
        var changed = false
        for index in playlists.indices
        where playlists[index].trackIDs.contains(oldID) {
            var seen = Set<String>()
            playlists[index].trackIDs = playlists[index]
                .trackIDs.map { $0 == oldID ? newID : $0 }
                .filter { seen.insert($0).inserted }
            changed = true
        }
        if changed { save() }
    }

    func removeTrack(playlistID: String, trackID: String) {
        guard let index = playlists
            .firstIndex(where: { $0.id == playlistID })
        else { return }
        playlists[index].trackIDs.removeAll { $0 == trackID }
        save()
    }

    func moveTrack(playlistID: String, from: Int, to: Int) {
        guard let index = playlists
            .firstIndex(where: { $0.id == playlistID }),
            playlists[index].trackIDs.indices.contains(from),
            playlists[index].trackIDs.indices.contains(to),
            from != to
        else { return }
        let id = playlists[index].trackIDs.remove(at: from)
        playlists[index].trackIDs.insert(id, at: to)
        save()
    }

    /// 保序解析，缺失曲目计数明示不静默改单。
    func resolve(_ playlist: UI2Playlist,
                 tracks: [CoreTrack]) -> ([CoreTrack], Int) {
        let byID = Dictionary(
            tracks.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first })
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
                    (library.lastPlayed[$0.id] ?? 0)
                        > (library.lastPlayed[$1.id] ?? 0)
                }
        case .neverPlayed:
            result = all.filter { library.lastPlayed[$0.id] == nil }
        case .longest:
            result = all.sorted { $0.duration > $1.duration }
        case .mostNotes:
            result = all.sorted { $0.noteCount > $1.noteCount }
        }
        return Array(result.prefix(50))
    }
}

// MARK: 入口

struct UI2FeaturesEntryButton: View {
    @State private var open = false

    var body: some View {
        Button {
            open = true
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "music.note.list")
                Text("歌单 · 工具")
                    .font(.system(size: 13, weight: .bold))
            }
            .foregroundStyle(DesignTokens.ink)
            .padding(.horizontal, 14)
            .frame(height: 38)
            .liquidGlassSurface(in: Capsule(), interactive: true)
            .contentShape(Capsule())
        }
        .buttonStyle(PressScaleButtonStyle())
        .sheet(isPresented: $open) {
            UI2FeaturesView(onClose: { open = false })
                .gradientBlurAppear()
                .presentationBackground(DesignTokens.canvas)
        }
    }
}

private enum UI2FeatureTab: String, CaseIterable, Identifiable {
    case playlists, smart, batch, tools
    var id: String { rawValue }
    var label: String {
        switch self {
        case .playlists: return "歌单"
        case .smart: return "智能列表"
        case .batch: return "批量导出"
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
            case .batch:
                UI2BatchExportView()
                    .transition(.gradientBlurPop)
            case .tools:
                UI2ToolsView()
                    .transition(.gradientBlurPop)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .safeAreaBar(edge: .top, spacing: 0) {
            // 横屏头单行：标题+页签 chip 横滚+关闭，
            // 不占两行高度（390 屏高下省约 50）；
            // chip 不换行、标题单行截断。
            Group {
                if isCompactHeight {
                    HStack(spacing: 12) {
                        Text("歌单与工具")
                            .font(.system(size: 18,
                                          weight: .heavy))
                            .foregroundStyle(DesignTokens.ink)
                            .lineLimit(1)
                            .fixedSize()
                        featureTabChips
                        closeButton
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 10)
                    .padding(.bottom, 8)
                } else {
                    VStack(spacing: 12) {
                        HStack {
                            Text("歌单与工具")
                                .font(.system(size: 22,
                                              weight: .heavy))
                                .foregroundStyle(
                                    DesignTokens.ink)
                            Spacer()
                            closeButton
                        }
                        featureTabChips
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 20)
                    .padding(.bottom, 10)
                }
            }
            .frame(maxWidth: .infinity)
        }
        .animation(UI2Motion.resolve(
            reduceMotion: reduceMotion,
            .easeInOut(duration: 0.32)), value: tab)
        .animation(UI2Motion.resolve(
            reduceMotion: reduceMotion,
            .snappy(duration: 0.34)), value: isCompactHeight)
        .padding(.horizontal, isCompactHeight ? 16 : 20)
        .background(DesignTokens.canvas)
        .ui2TrackActions(trackActions)
        .onAppear {
            PlaybackSettingsPersistence.shared.attach(player)
        }
        .confirmationDialog(
            "删除歌单？",
            isPresented: Binding(
                get: { pendingDelete != nil },
                set: { if !$0 { pendingDelete = nil } }),
            titleVisibility: .visible) {
            Button("删除歌单", role: .destructive) {
                if let target = pendingDelete {
                    store.delete(id: target.id)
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

    private var featureTabChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(UI2FeatureTab.allCases) { item in
                    featureChip(item.label, tab == item) {
                        tab = item
                    }
                }
            }
        }
        .scrollEdgeGradientBlur(axis: .horizontal,
                                leading: 24, trailing: 24)
    }

    private var closeButton: some View {
        Button("关闭") { onClose() }
            .font(.system(size: 14, weight: .bold))
            .foregroundStyle(DesignTokens.ink)
            .padding(.horizontal, 16)
            .frame(height: 44)
            .liquidGlassSurface(in: Capsule(),
                                interactive: true)
            .buttonStyle(PressScaleButtonStyle())
    }

    private func playQueue(_ queue: [CoreTrack],
                           start: CoreTrack) {
        guard !queue.isEmpty,
              let index = queue.firstIndex(where: { $0.id == start.id })
        else { return }
        player.setQueue(queue, startAt: index, autoplay: true)
        library.recordPlayed(start)
    }

    // MARK: 歌单

    @State private var newName = ""
    @State private var expandedID: String?
    @State private var addingToID: String?
    @State private var renamingID: String?
    @State private var renameText = ""
    @State private var status: String?
    @State private var pendingDelete: UI2Playlist?

    private var playlistsTab: some View {
        ScrollView(.vertical, showsIndicators: false) {
            LazyVStack(spacing: 12) {
                HStack(spacing: 8) {
                    featureField($newName, hint: "新歌单名称")
                    Button("新建歌单") {
                        if let created = store.create(name: newName) {
                            newName = ""
                            expandedID = created.id
                            status = "已创建歌单「\(created.name)」"
                        } else {
                            status = "歌单已达上限 "
                                + "\(UI2PlaylistStore.maxPlaylists) 个"
                        }
                    }
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(DesignTokens.primaryInk)
                    .padding(.horizontal, 18)
                    .frame(height: 44)
                    .background(Capsule()
                        .fill(DesignTokens.primaryFill))
                    .buttonStyle(PressScaleButtonStyle())
                }
                if let status {
                    Text(status)
                        .font(.system(size: 13))
                        .foregroundStyle(DesignTokens.inkSecondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if store.playlists.isEmpty {
                    Text("还没有歌单。新建一个，把曲库里的曲加进来整单播放。")
                        .font(.system(size: 13))
                        .foregroundStyle(DesignTokens.inkSecondary)
                }
                if isCompactHeight {
                    // 横屏歌单卡双列，利用宽度少滚动
                    LazyVGrid(columns: [
                        GridItem(.flexible(), spacing: 12),
                        GridItem(.flexible(), spacing: 12),
                    ], spacing: 12) {
                        ForEach(store.playlists) { playlist in
                            playlistCard(playlist)
                                .frame(maxHeight: .infinity,
                                       alignment: .top)
                                // 展开的歌单横跨双列，
                                // 曲目行不被半宽挤压、
                                // 另一列不留整行空洞
                                .gridCellColumns(
                                    expandedID == playlist.id
                                        ? 2 : 1)
                        }
                    }
                } else {
                    ForEach(store.playlists) { playlist in
                        playlistCard(playlist)
                    }
                }
            }
        }
        .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
        .contentMargins(.bottom, 24, for: .scrollContent)
    }

    @ViewBuilder
    private func playlistCard(_ playlist: UI2Playlist) -> some View {
        let (resolved, missing) = store.resolve(
            playlist, tracks: library.tracks)
        let expanded = expandedID == playlist.id
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(playlist.name)
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(DesignTokens.ink)
                        .lineLimit(1)
                    Text("\(resolved.count) 首"
                         + (missing > 0
                            ? " · \(missing) 首已不在曲库" : ""))
                        .font(.system(size: 12))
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
                        addingToID = addingToID == playlist.id
                            ? nil : playlist.id
                    }
                    featureChip("重命名", renamingID == playlist.id) {
                        if renamingID == playlist.id {
                            renamingID = nil
                        } else {
                            renamingID = playlist.id
                            renameText = playlist.name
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
                                status = "名称不能为空"
                            }
                        }
                    }
                }
                if addingToID == playlist.id {
                    Text("点曲目加入歌单（已在单内的不再重复）")
                        .font(.system(size: 12))
                        .foregroundStyle(DesignTokens.inkSecondary)
                    if library.tracks.isEmpty {
                        Text("曲库是空的，先导入 MIDI。")
                            .font(.system(size: 13))
                            .foregroundStyle(DesignTokens.inkSecondary)
                    }
                    ForEach(library.tracks) { track in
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
                            } else {
                                status = "歌单已达上限 "
                                    + "\(UI2PlaylistStore.maxTracks) 首"
                            }
                        }
                    }
                }
                if resolved.isEmpty {
                    Text("歌单是空的，点「添加曲目」选曲。")
                        .font(.system(size: 13))
                        .foregroundStyle(DesignTokens.inkSecondary)
                }
                ForEach(Array(resolved.enumerated()),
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
                            store.removeTrack(
                                playlistID: playlist.id,
                                trackID: track.id)
                        }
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
        store.moveTrack(playlistID: playlist.id,
                        from: from, to: to)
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
                    .font(.system(size: 13))
                    .foregroundStyle(DesignTokens.inkSecondary)
            }
            ScrollView(.vertical, showsIndicators: false) {
                if isCompactHeight {
                    LazyVGrid(columns: [
                        GridItem(.flexible(), spacing: 8),
                        GridItem(.flexible(), spacing: 8),
                    ], spacing: 8) {
                        ForEach(list) { track in
                            smartRow(track, list: list)
                        }
                    }
                } else {
                    LazyVStack(spacing: 8) {
                        ForEach(list) { track in
                            smartRow(track, list: list)
                        }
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
            return "曲库是空的，先导入 MIDI。"
        }
        switch smartKind {
        case .recent: return "还没有播放记录，播一首就会出现在这里。"
        case .favorites: return "还没有收藏曲目。"
        case .neverPlayed: return "曲库里的曲都播过了。"
        case .longest, .mostNotes: return "曲库是空的，先导入 MIDI。"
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
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(DesignTokens.ink)
                        .lineLimit(1)
                    Text(track.subtitle(displayTitle: library.displayTitle(for: track)))
                        .truncationMode(.middle)
                        .font(.system(size: 11))
                        .foregroundStyle(DesignTokens.inkSecondary)
                        .lineLimit(1)
                }
                Spacer()
                Text(trailing)
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(DesignTokens.inkSecondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(RoundedRectangle(cornerRadius: 16,
                                         style: .continuous)
                .fill(DesignTokens.cardStrong))
            .contentShape(RoundedRectangle(cornerRadius: 16,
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
        TextField(hint, text: text)
            .font(.system(size: 14))
            .foregroundStyle(DesignTokens.ink)
            .padding(.horizontal, 12)
            .frame(height: 44)
            .background(RoundedRectangle(cornerRadius: 16,
                                         style: .continuous)
                .fill(DesignTokens.cardStrong))
    }
}

func featureChip(_ title: String, _ selected: Bool,
                 danger: Bool = false,
                 action: @escaping () -> Void) -> some View {
    Button(action: action) {
        Text(title)
            .font(.system(size: 13, weight: .semibold))
            .lineLimit(1)
            .foregroundStyle(
                danger ? DesignTokens.themed(.red)
                    : selected ? DesignTokens.primaryInk
                    : DesignTokens.ink)
            .padding(.horizontal, 14)
            .frame(height: 36)
            .background(Capsule().fill(
                selected ? DesignTokens.primaryFill
                    : DesignTokens.cardStrong))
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
    func makeUIViewController(
        context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url],
                                 applicationActivities: nil)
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
    @State private var task: Task<Void, Never>?
    @State private var batchTask: Task<
        (zipURL: URL?, receipts: [UI2BatchReceipt],
         cancelled: Bool), Never>?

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
        [.structure, .flatWorld, .mcworld]
    }
    /// 选中里仍在曲库的数目（删曲后 selected 留旧 id，
    /// 显示/按钮一律按此数，不报假数、不落空）
    private var chosenCount: Int {
        library.tracks.filter { selected.contains($0.id) }
            .count
    }

    // body 拆子视图：整段 VStack 一次推断在 CI 超时
    // （730 行 Text 拼接处报错），逐段独立推断
    private var hintText: String {
        "语法跟随工坊设置：\(syntax.label) · 已选 \(chosenCount) 首 · 逐首真导出打包一个 zip，超限单首失败不拖累整批"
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
        if let progressText {
            Text(progressText)
                .font(.system(size: 13))
                .foregroundStyle(mismatch && confirmMismatch
                                 ? DesignTokens.themed(.red)
                                 : DesignTokens.inkSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func receiptText(_ receipt: UI2BatchReceipt) -> String {
        let mark: String = receipt.ok ? "✓ " : "✗ "
        return "\(mark)\(receipt.title)：\(receipt.detail)"
    }

    private func receiptRow(_ receipt: UI2BatchReceipt) -> some View {
        let color: Color = receipt.ok
            ? DesignTokens.ink
            : DesignTokens.themed(.red)
        return Text(receiptText(receipt))
            .font(.system(size: 12))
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
                        .font(.system(size: 12))
                        .foregroundStyle(DesignTokens.inkSecondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private var emptyView: some View {
        if library.tracks.isEmpty {
            Text("曲库是空的，先导入 MIDI。")
                .font(.system(size: 13))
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
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(DesignTokens.ink)
                        .lineLimit(1)
                    Text(subtitle)
                        .truncationMode(.middle)
                        .font(.system(size: 11))
                        .foregroundStyle(DesignTokens.inkSecondary)
                        .lineLimit(1)
                }
                Spacer()
                Text(checkLabel)
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(checked
                                     ? DesignTokens.ink
                                     : DesignTokens.inkSecondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(RoundedRectangle(
                cornerRadius: 16, style: .continuous)
                .fill(DesignTokens.cardStrong))
            .contentShape(RoundedRectangle(
                cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(PressScaleButtonStyle())
    }

    private var trackList: some View {
        ScrollView(.vertical, showsIndicators: false) {
            if isCompactHeight {
                // 横屏勾选列表双列，少滚动
                LazyVGrid(columns: [
                    GridItem(.flexible(), spacing: 8),
                    GridItem(.flexible(), spacing: 8),
                ], spacing: 8) {
                    ForEach(library.tracks) { track in
                        trackRow(track)
                    }
                }
            } else {
                LazyVStack(spacing: 8) {
                    ForEach(library.tracks) { track in
                        trackRow(track)
                    }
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
                    .font(.system(size: 11))
                    .foregroundStyle(
                        DesignTokens.inkSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .frame(maxWidth: .infinity,
                           alignment: .leading)
            } else {
                kindPicker
                Text(hintText)
                    .font(.system(size: 12))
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
            UI2ShareSheet(url: item.url)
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
        receipts = []
        let exportKind = kind
        let exportSyntax = syntax
        let titles = Dictionary(
            chosen.map { ($0.id, library.displayTitle(for: $0)) },
            uniquingKeysWith: { first, _ in first })
        let batch = Task.detached(priority: .userInitiated) {
            Self.runBatch(chosen: chosen, titles: titles,
                          kind: exportKind, syntax: exportSyntax,
                          onProgress: { text in
                              Task { @MainActor in
                                  // 旧版批量全程无进度文案，
                                  // 长批看起来像卡死
                                  progressText = text
                              }
                          })
        }
        batchTask = batch
        task = Task {
            let result = await batch.value
            receipts = result.receipts
            exporting = false
            confirmMismatch = false
            batchTask = nil
            if result.cancelled {
                progressText = "批量导出已取消（已完成 "
                    + "\(result.receipts.count) 首，未打包）。"
            } else if let url = result.zipURL {
                progressText = "批量导出完成：成功 "
                    + "\(result.receipts.filter(\.ok).count) 首，失败 "
                    + "\(result.receipts.filter { !$0.ok }.count) 首，"
                    + "已打包 zip。"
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
                    syntax: syntax)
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
                let kb = Double(receipt.byteCount) / 1024.0
                receipts.append(UI2BatchReceipt(
                    title: title, ok: true,
                    detail: "\(fileName) · \(receipt.blocks) 块 · "
                        + String(format: "%.1f KB", kb)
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
                detail: String(
                    format: "%.1f KB · SHA %@（已回读校验）",
                    Double(zipSize) / 1024.0, String(sha.prefix(12)))))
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
            return lo > 0 ? line[lo - 1].program : line[0].program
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
                      durationSec: parsed.duration)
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
        ScrollView(.vertical, showsIndicators: false) {
            // 横屏节拍器/调音器左右并排，各占半宽；
            // 竖屏原上下堆叠
            if isCompactHeight {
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
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(DesignTokens.ink)
            HStack {
                Text("\(bpm) BPM")
                    .font(.system(size: 30, weight: .heavy))
                    .foregroundStyle(DesignTokens.ink)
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
            Slider(value: Binding(
                get: { Double(bpm) },
                set: { bpm = min(max(Int($0), 30), 240) }),
                   in: 30...240, step: 1)
                .tint(DesignTokens.accent)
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
                .font(.system(size: 12))
                .foregroundStyle(DesignTokens.inkSecondary)
            if let audioStatus {
                Text(audioStatus)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(DesignTokens.themed(.red))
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
                .font(.system(size: 13))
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
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(DesignTokens.ink)
            Text("点音名发声，再点停。A4 = 440Hz。")
                .font(.system(size: 12))
                .foregroundStyle(DesignTokens.inkSecondary)
            Text("吉他标准调弦")
                .font(.system(size: 12))
                .foregroundStyle(DesignTokens.inkSecondary)
            noteChips([
                ("E2 ⑥", 40), ("A2 ⑤", 45), ("D3 ④", 50),
                ("G3 ③", 55), ("B3 ②", 59), ("E4 ①", 64),
            ], showFreq: true)
            Text("半音阶 C4–C5")
                .font(.system(size: 12))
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
