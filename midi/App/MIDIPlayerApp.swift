import SwiftUI

extension CorePlayer {
    /// 点播入口：队列对齐给定列表（上下首/循环走 Core
    /// 队列），断点续播走 CoreLibrary.resumePosition。
    /// 队列未变时跳过 setQueue，避免重复解析。
    func playFromLibrary(_ track: CoreTrack,
                         queue tracks: [CoreTrack],
                         library: CoreLibrary,
                         autoplay: Bool = true) {
        var list = tracks
        if !list.contains(where: { $0.id == track.id }) {
            list.insert(track, at: 0)
        }
        if queue.map(\.id) != list.map(\.id),
           let index = list.firstIndex(where: {
               $0.id == track.id
           }) {
            setQueue(list, startAt: index, autoplay: false)
        }
        load(track: track, autoplay: autoplay,
             startAt: library.resumePosition(for: track))
    }
}

@main
struct MIDIPlayerApp: App {
    @StateObject private var library: CoreLibrary
    @StateObject private var engine: CorePlayer
    // 音色目录/下载/导入归 CoreSoundFontCatalog（单例，
    // 与 DesktopStore 同口径注入）；选用走
    // CorePlayer.setSoundFont/setSoundMode，id 一律 Core id。
    @StateObject private var catalog = CoreSoundFontCatalog.shared
    @StateObject private var ui = UIState()
    @StateObject private var desktop = DesktopStore.shared
    @AppStorage("themeModeV3") private var themeModeRaw = ThemeMode.system.rawValue

    init() {
        let library = CoreLibrary()
        let engine = CorePlayer()
        let catalog = CoreSoundFontCatalog.shared
        catalog.reload()
        // selectedSoundFont 旧 id（builtin-* / 含 .sf2 文件名 /
        // 旧绝对路径）归一为 Core id 落盘；库已不存在（自定义
        // 文件被删等）回退随包库。未下载的目录库在 items 内，
        // 保留选中，下载完成回调再同步引擎生效。
        let normalizedID = CoreSoundFontCatalog.normalizedCoreID(
            engine.soundFontID)
        if catalog.item(forCoreID: normalizedID) == nil {
            engine.setSoundFont(id: CoreSoundFontLocator.builtinID)
        } else if normalizedID != engine.soundFontID {
            engine.setSoundFont(id: normalizedID)
        }
        // 最近播放 / 断点保存走 CoreLibrary（旧数据同键兼容）
        engine.onTrackStarted = { [weak library] track in
            library?.recordPlayed(track)
        }
        engine.onPositionTick = { [weak library] track, pos in
            library?.saveResume(track: track, position: pos)
        }
        // 下载校验落盘后：正选中该库才同步引擎重建
        // （音色页 onAppear 会以同一口径重设此回调）。
        catalog.onDownloadFinished = { [weak engine] coreID in
            guard let engine,
                  CoreSoundFontCatalog.normalizedCoreID(
                      engine.soundFontID) == coreID else { return }
            if let item = CoreSoundFontCatalog.shared
                .item(forCoreID: coreID),
               !CoreSoundFontCatalog.shared.canLoad(item) {
                engine.setSoundFont(
                    id: CoreSoundFontLocator.builtinID)
                CoreSoundFontCatalog.shared.errorMessage =
                    "音色库「\(item.shortName)」下载后"
                    + "无法加载，已回退 TimGM6mb，"
                    + "可删除后重新下载。"
                return
            }
            engine.setSoundFont(id: coreID)
        }
        _library = StateObject(wrappedValue: library)
        _engine = StateObject(wrappedValue: engine)
    }

    var body: some Scene {
        WindowGroup {
            UI2RootContainer()
                .environmentObject(library)
                .environmentObject(engine)
                .environmentObject(engine.playbackClock)
                .environmentObject(catalog)
                .environmentObject(ui)
                .environmentObject(desktop)
                // 默认 themeModeV3=system → nil 跟随系统实时切换；
                // 手动选浅/深才固定。旧 key themeModeV2 的 dark
                // 不再读取，不会锁死。
                .preferredColorScheme(
                    ThemeMode(rawValue: themeModeRaw)?.colorScheme)
                // 导航/底栏与状态栏同源：手动深/浅固定、跟随系统
                // 传 nil 实时跟随，切换即时全界面生效。
                .toolbarColorScheme(
                    ThemeMode(rawValue: themeModeRaw)?.colorScheme,
                    for: .navigationBar, .tabBar, .bottomBar)
                .onOpenURL { url in
                    // 外部分享/打开方式导入全覆盖：MIDI（含无
                    // 扩展名/kar/rmi，靠 MThd 头判定）、SF2、
                    // 同步包 JSON；成败都明说，不静默吞。
                    let ext = url.pathExtension.lowercased()
                    if ["zip", "mcworld", "mcpack",
                        "mcaddon"].contains(ext) {
                        // 存档压缩包分享进来：解压只读识别，
                        // 结果在工坊导出步 MC 文件夹区。
                        WCMcFolderStore.shared
                            .importArchive(at: url)
                        library.errorMessage =
                            "存档压缩包导入中，去工坊导出步"
                            + "「MC 文件夹」区看识别结果"
                    } else if ["sf2", "sf3", "dls"].contains(ext) {
                        importSoundFont(at: url)
                    } else if ext == "json" {
                        importSyncPack(at: url)
                    } else if let track = library.importFile(at: url) {
                        engine.playFromLibrary(
                            track, queue: library.tracks,
                            library: library)
                        if library.errorMessage == nil {
                            library.errorMessage =
                                "已导入并播放："
                                + library.displayTitle(for: track)
                        }
                    } else if library.errorMessage == nil {
                        library.errorMessage =
                            "导入失败：不是有效的 MIDI 文件"
                    }
                }
        }
    }

    /// 外部分享同步包 JSON：与设置页同一合并口径。
    private func importSyncPack(at url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer {
            if scoped { url.stopAccessingSecurityScopedResource() }
        }
        do {
            catalog.reload()
            library.flushMemory()
            let report = try LibrarySyncStore.importJSON(
                try readLibrarySyncFile(at: url),
                tracks: library.tracks,
                localFontIDs: Set(catalog.items.map(\.legacyID)))
            library.reloadAfterSyncImport()
            library.errorMessage =
                "同步包合并完成：收藏 \(report.favoritesApplied)、"
                + "播放列表 \(report.playlistsAlive)"
        } catch {
            library.errorMessage =
                "同步包导入失败：" + error.localizedDescription
        }
    }

    /// 外部打开 .sf2：入库后校验可加载才选用。catalog 导入
    /// 不改选中，校验失败不误选（库保留在列表里）；
    /// 导入本身失败由 catalog.errorMessage 经根容器 Alert 明说。
    private func importSoundFont(at url: URL) {
        guard let item = catalog.importFile(at: url) else { return }
        if let bankURL = catalog.url(for: item),
           CoreSoundFontLocator.canLoad(url: bankURL) {
            engine.setSoundFont(id: item.id)
            engine.setSoundMode(.soundFont)
        } else {
            catalog.errorMessage =
                "音色库已导入但无法加载，未选用"
        }
    }
}
