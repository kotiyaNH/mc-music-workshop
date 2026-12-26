import SwiftUI

// MARK: - 曲目 / 歌单长按菜单（全表面共用）
//
// 曲库大卡、列表、专辑、歌单卡与详情、搜索、中控最近、
// 歌单工具共用同一套菜单与确认框，避免各页接线不一致：
// 播放 / 收藏 / 加入歌单（可新建）/ 分享原文件 / 重命名 /
// 删除（移回收站，确认后执行）。歌单卡另有播放 / 重命名 /
// 分享整单文件 / 删除歌单。
// 每个宿主页面持有一个 controller 并挂 ui2TrackActions，
// sheet 内页面自带 controller，确认框不被 sheet 压住。

@MainActor
final class UI2TrackActionController: ObservableObject {
    @Published var renameTarget: CoreTrack?
    @Published var renameText = ""
    @Published var deleteTarget: CoreTrack?
    @Published var renamePlaylistTarget: UI2Playlist?
    @Published var renamePlaylistText = ""
    @Published var deletePlaylistTarget: UI2Playlist?
    @Published var notice: String?
    /// 重命名成功回调（曲库 hero 对齐新 id 等宿主状态）。
    var onRenamed: ((CoreTrack, CoreTrack) -> Void)?
    /// 删除歌单成功回调（宿主清选中态）。
    var onPlaylistDeleted: ((UI2Playlist) -> Void)?

    func requestRename(_ track: CoreTrack, title: String,
                       onRenamed: ((CoreTrack, CoreTrack)
                                   -> Void)? = nil) {
        renameText = title
        self.onRenamed = onRenamed
        renameTarget = track
    }

    func requestDelete(_ track: CoreTrack) {
        deleteTarget = track
    }

    func requestRenamePlaylist(_ playlist: UI2Playlist) {
        renamePlaylistText = playlist.name
        renamePlaylistTarget = playlist
    }

    func requestDeletePlaylist(
        _ playlist: UI2Playlist,
        onDeleted: ((UI2Playlist) -> Void)? = nil) {
        onPlaylistDeleted = onDeleted
        deletePlaylistTarget = playlist
    }
}

private struct UI2TrackActionsModifier: ViewModifier {
    @ObservedObject var controller: UI2TrackActionController
    @EnvironmentObject private var library: CoreLibrary
    @EnvironmentObject private var engine: CorePlayer
    @ObservedObject private var playlistStore =
        UI2PlaylistStore.shared

    func body(content: Content) -> some View {
        content
            .environmentObject(controller)
            .alert("重命名曲目",
                   isPresented: presented(\.renameTarget)) {
                TextField("曲名", text: $controller.renameText)
                    .autocorrectionDisabled()
                Button("取消", role: .cancel) {
                    controller.renameTarget = nil
                }
                Button("保存") { saveRename() }
            } message: {
                Text("将重命名曲目文件，收藏、歌单与最近播放随之迁移。")
            }
            .alert("删除曲目？",
                   isPresented: presented(\.deleteTarget)) {
                Button("取消", role: .cancel) {
                    controller.deleteTarget = nil
                }
                Button("移入回收站", role: .destructive) {
                    deleteTrack()
                }
            } message: {
                Text(deleteMessage)
            }
            .alert("重命名歌单",
                   isPresented: presented(
                    \.renamePlaylistTarget)) {
                TextField("歌单名称",
                          text: $controller.renamePlaylistText)
                    .autocorrectionDisabled()
                Button("取消", role: .cancel) {
                    controller.renamePlaylistTarget = nil
                }
                Button("保存") { savePlaylistRename() }
            }
            .alert("删除歌单？",
                   isPresented: presented(
                    \.deletePlaylistTarget)) {
                Button("取消", role: .cancel) {
                    controller.deletePlaylistTarget = nil
                }
                Button("删除歌单", role: .destructive) {
                    deletePlaylist()
                }
            } message: {
                Text("歌单将被删除，曲目本身不受影响。")
            }
            .alert("提示", isPresented: noticePresented) {
                Button("好", role: .cancel) {
                    controller.notice = nil
                }
            } message: {
                Text(controller.notice ?? "")
            }
    }

    private func presented<T>(
        _ keyPath: ReferenceWritableKeyPath<
            UI2TrackActionController, T?>) -> Binding<Bool> {
        Binding(get: { controller[keyPath: keyPath] != nil },
                set: { if !$0 { controller[keyPath: keyPath] = nil } })
    }

    private var noticePresented: Binding<Bool> {
        Binding(get: { controller.notice != nil },
                set: { if !$0 { controller.notice = nil } })
    }

    private var deleteMessage: String {
        guard let target = controller.deleteTarget else {
            return ""
        }
        return "「\(library.displayTitle(for: target))」"
            + "将移入回收站，可在设置里恢复。"
    }

    private func saveRename() {
        guard let target = controller.renameTarget else { return }
        let trimmed = controller.renameText
            .trimmingCharacters(in: .whitespacesAndNewlines)
        controller.renameTarget = nil
        guard !trimmed.isEmpty else {
            controller.notice = "名称不能为空，未重命名。"
            return
        }
        let wasCurrent = engine.currentTrack?.id == target.id
        let wasPlaying = engine.wantsPlayback
        let position = engine.position
        guard let renamed = library.renameFile(
            track: target, newTitle: trimmed) else {
            // 失败原因转本地提示：宿主是 Sheet 时
            // 根 Alert 会被压住看不见；清掉原错误
            // 防关 Sheet 后再弹一遍同样的。
            controller.notice = library.errorMessage
                ?? "重命名失败，文件保留原名。"
            library.errorMessage = nil
            controller.onRenamed = nil
            return
        }
        if renamed.id != target.id {
            // 歌单存 trackID，id 随文件名变，必须同步迁移，
            // 否则歌单里这首变缺失（旧重命名漏了这步）。
            playlistStore.migrateTrackID(
                from: target.id, to: renamed.id)
            if wasCurrent {
                // 让 CorePlayer.loadInternal 原地替换队列槽位，
                // 避免 removeFromQueue 清掉 queueIndex 与睡眠定时。
                engine.load(track: renamed,
                            autoplay: wasPlaying,
                            startAt: position)
            } else {
                engine.removeFromQueue(trackID: target.id)
            }
            controller.onRenamed?(target, renamed)
        }
        controller.onRenamed = nil
    }

    private func deleteTrack() {
        guard let target = controller.deleteTarget else { return }
        controller.deleteTarget = nil
        library.delete(track: target)
        if library.track(id: target.id) == nil {
            engine.removeFromQueue(trackID: target.id)
        } else {
            // 删除失败文件还在：不先清队列冒充已删，
            // 失败原因本地明示（Sheet 内根 Alert
            // 会被压住）。
            controller.notice = library.errorMessage
                ?? "删除失败，文件保留在曲库。"
            library.errorMessage = nil
        }
    }

    private func savePlaylistRename() {
        guard let target = controller.renamePlaylistTarget
        else { return }
        let name = controller.renamePlaylistText
        controller.renamePlaylistTarget = nil
        if !playlistStore.rename(id: target.id, name: name) {
            controller.notice = playlistStore.saveBlocked
                ? UI2PlaylistStore.blockedMessage
                : "名称不能为空，未重命名。"
        }
    }

    private func deletePlaylist() {
        guard let target = controller.deletePlaylistTarget
        else { return }
        controller.deletePlaylistTarget = nil
        if playlistStore.delete(id: target.id) {
            controller.onPlaylistDeleted?(target)
        } else {
            controller.notice = playlistStore.saveBlocked
                ? UI2PlaylistStore.blockedMessage
                : "删除歌单失败，未删除。"
        }
        controller.onPlaylistDeleted = nil
    }
}

extension View {
    func ui2TrackActions(
        _ controller: UI2TrackActionController) -> some View {
        modifier(UI2TrackActionsModifier(controller: controller))
    }
}

/// 曲目菜单项：长按 contextMenu 与 ··· Menu 共用。
/// queue 为当前表面队列（播放整队），playlistID 非空时
/// 额外给「从本歌单移除」。
struct UI2TrackMenuItems: View {
    let track: CoreTrack
    var queue: [CoreTrack] = []
    var title: String? = nil
    var playlistID: String? = nil
    var onRenamed: ((CoreTrack, CoreTrack) -> Void)? = nil

    @EnvironmentObject private var library: CoreLibrary
    @EnvironmentObject private var engine: CorePlayer
    @EnvironmentObject private var controller:
        UI2TrackActionController
    @ObservedObject private var playlistStore =
        UI2PlaylistStore.shared

    /// 当前曲菜单与大卡/列表同一 toggle 口径：
    /// 在播显暂停、准备中显准备中（再点不取消
    /// 意图）、失败显重试；非当前曲单 load 带断点。
    private var isCurrent: Bool {
        engine.currentTrack?.id == track.id
    }
    private var playLabel: String {
        guard isCurrent else { return "播放" }
        if engine.isPreparingPlayback { return "准备中" }
        if engine.loadFailed { return "重试播放" }
        return engine.isPlaying ? "暂停" : "播放"
    }
    private var playIcon: String {
        guard isCurrent else { return "play" }
        if engine.isPreparingPlayback { return "hourglass" }
        if engine.loadFailed { return "arrow.clockwise" }
        return engine.isPlaying ? "pause" : "play"
    }

    var body: some View {
        Button {
            if isCurrent {
                // 菜单播当前曲：接管菜单队列+toggle，
                // 不整曲重载、下一首不回退旧队列
                engine.adoptQueue(queue.isEmpty
                                  ? library.tracks : queue)
                engine.togglePlay()
            } else {
                engine.playFromLibrary(
                    track,
                    queue: queue.isEmpty
                        ? library.tracks : queue,
                    resumePosition:
                        library.resumePosition(for: track))
            }
        } label: { Label(playLabel, systemImage: playIcon) }
        Button {
            library.toggleFavorite(track)
        } label: {
            Label(library.isFavorite(track)
                  ? "取消收藏" : "收藏",
                  systemImage: library.isFavorite(track)
                      ? "star.slash" : "star")
        }
        Menu {
            ForEach(playlistStore.playlists) { playlist in
                Button {
                    togglePlaylist(playlist)
                } label: {
                    Label(playlist.name,
                          systemImage: playlist.trackIDs
                              .contains(track.id)
                              ? "checkmark" : "music.note.list")
                }
            }
            if !playlistStore.playlists.isEmpty {
                Divider()
            }
            Button {
                createPlaylistAndAdd()
            } label: {
                Label("新建歌单并加入", systemImage: "plus")
            }
        } label: {
            Label("加入歌单", systemImage: "text.badge.plus")
        }
        if let playlistID {
            Button {
                if !playlistStore.removeTrack(
                    playlistID: playlistID, trackID: track.id) {
                    controller.notice =
                        playlistStore.saveBlocked
                        ? UI2PlaylistStore.blockedMessage
                        : "移除失败，未移除。"
                }
            } label: {
                Label("从本歌单移除",
                      systemImage: "minus.circle")
            }
        }
        ShareLink(item: track.url) {
            Label("分享", systemImage: "square.and.arrow.up")
        }
        Button {
            controller.requestRename(
                track,
                title: title ?? library.displayTitle(for: track),
                onRenamed: onRenamed)
        } label: { Label("重命名", systemImage: "pencil") }
        Divider()
        Button(role: .destructive) {
            controller.requestDelete(track)
        } label: { Label("删除", systemImage: "trash") }
    }

    private func togglePlaylist(_ playlist: UI2Playlist) {
        if playlist.trackIDs.contains(track.id) {
            controller.notice = playlistStore.removeTrack(
                playlistID: playlist.id, trackID: track.id)
                ? "已从歌单「\(playlist.name)」移除。"
                : (playlistStore.saveBlocked
                   ? UI2PlaylistStore.blockedMessage
                   : "移除失败，未移除。")
        } else if playlistStore.addTrack(
            playlistID: playlist.id, trackID: track.id) {
            controller.notice = "已加入歌单「\(playlist.name)」。"
        } else if playlistStore.saveBlocked {
            controller.notice = UI2PlaylistStore.blockedMessage
        } else {
            controller.notice = "歌单已达上限 "
                + "\(UI2PlaylistStore.maxTracks) 首，未加入。"
        }
    }

    private func createPlaylistAndAdd() {
        guard let created = playlistStore.create(name: "")
        else {
            controller.notice = playlistStore.saveBlocked
                ? UI2PlaylistStore.blockedMessage
                : "歌单已达上限 "
                    + "\(UI2PlaylistStore.maxPlaylists) 个，未创建。"
            return
        }
        controller.notice = playlistStore.addTrack(
            playlistID: created.id, trackID: track.id)
            ? "已新建歌单「\(created.name)」并加入。"
            : "已新建歌单「\(created.name)」，但加入失败。"
    }
}

/// 歌单菜单项：歌单卡 / 头像行长按共用。
struct UI2PlaylistMenuItems: View {
    let playlist: UI2Playlist
    var onDeleted: ((UI2Playlist) -> Void)? = nil

    @EnvironmentObject private var library: CoreLibrary
    @EnvironmentObject private var engine: CorePlayer
    @EnvironmentObject private var controller:
        UI2TrackActionController
    @ObservedObject private var playlistStore =
        UI2PlaylistStore.shared

    var body: some View {
        let tracks = playlistStore.resolve(
            playlist, tracks: library.tracks).0
        let firstIsCurrent = tracks.first.map {
            engine.currentTrack?.id == $0.id
        } ?? false
        Button {
            if let first = tracks.first {
                if firstIsCurrent {
                    engine.adoptQueue(tracks)
                    engine.togglePlay()
                } else {
                    engine.playFromLibrary(
                        first, queue: tracks,
                        resumePosition:
                            library.resumePosition(for: first))
                }
            }
        } label: {
            Label(firstIsCurrent
                  && engine.isPreparingPlayback
                  ? "准备中"
                  : firstIsCurrent && engine.loadFailed
                      ? "重试播放"
                      : firstIsCurrent && engine.isPlaying
                          ? "暂停" : "播放歌单",
                  systemImage: firstIsCurrent
                      && engine.isPlaying
                      ? "pause" : "play")
        }
            .disabled(tracks.isEmpty)
        if !tracks.isEmpty {
            ShareLink(items: tracks.map(\.url)) {
                Label("分享整单文件",
                      systemImage: "square.and.arrow.up")
            }
        }
        Button {
            controller.requestRenamePlaylist(playlist)
        } label: { Label("重命名歌单", systemImage: "pencil") }
        Divider()
        Button(role: .destructive) {
            controller.requestDeletePlaylist(
                playlist, onDeleted: onDeleted)
        } label: { Label("删除歌单", systemImage: "trash") }
    }
}
