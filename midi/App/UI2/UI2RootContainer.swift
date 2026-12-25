import SwiftUI
import UniformTypeIdentifiers

// MARK: - UI2 根容器（集成接线）
//
// 把 UI2RootView 的全部回调接真：三导入走 UIKit
// DocumentPicker（侧载 .fileImporter 静默失败的老坑），
// 中控台五回调真跳转，设置 Sheet 回调真切 tab，
// 引导页首次显示，错误统一 Alert 不静默。
// 播放/曲库走 CorePlayer/CoreLibrary：上下首、播完
// 续播、循环/随机由 Core 队列内建，不再外挂回调。
// 音色库目录/下载/导入走 CoreSoundFontCatalog 注入，
// 选用走 CorePlayer.setSoundFont/setSoundMode（Core id）。

struct UI2RootContainer: View {
    @Environment(\.accessibilityReduceMotion)
    private var reduceMotion
    @Environment(\.verticalSizeClass)
    private var verticalSizeClass

    /// iPhone 横屏紧凑（高约 390pt）：设置 Sheet
    /// 强制大 detent 占满可用高，内容页各自切
    /// 紧凑布局；竖屏 detent 不变。
    private var isLandscape: Bool {
        UI2Landscape.isCompact(verticalSizeClass)
    }
    @EnvironmentObject private var library: CoreLibrary
    @EnvironmentObject private var engine: CorePlayer
    // 音色库目录/下载/导入（见文件头）
    @EnvironmentObject private var catalog: CoreSoundFontCatalog
    @EnvironmentObject private var ui: UIState
    /// 主题中枢：根部观察，风格/强调色/封面灰度变化
    /// 即重渲染整棵树下发（封面灰度由 CoverArtView
    /// 自读 store，本处只保证重渲染与 tint 下发）。
    @ObservedObject private var themeStore = UI2ThemeStore.shared

    @State private var tab: UI2Tab = .explore
    @State private var showStudio = false
    @State private var showSettings = false
    @State private var settingsAnchor: UI2SettingsAnchor = .top
    @State private var editorTrack: CoreTrack?
    @State private var editorParsed: CoreParsedMIDI?
    @State private var editorLoadFailed = false
    @State private var notice: String?
    @AppStorage("ui2OnboardingDone")
    private var onboardingDone = false

    var body: some View {
        ZStack {
            UI2RootView(
                tab: $tab,
                showStudio: $showStudio,
                onImportMidi: { importMidi() },
                onImportSoundFont: { importSoundFont() },
                onImportSync: { importSync() },
                explore: {
                    UI2ExploreView(
                        onImport: { importMidi() },
                        onOpenSound: { tab = .searchSound })
                },
                workshop: { UI2WorkshopView() },
                searchSound: { UI2SearchSoundView() },
                control: {
                    UI2ControlView(
                        onOpenWorkshop: { tab = .workshop },
                        onOpenEditor: { openEditor() },
                        onOpenTrashSync: {
                            settingsAnchor = .trashSync
                            showSettings = true
                        },
                        onOpenSettings: {
                            settingsAnchor = .top
                            showSettings = true
                        },
                        onOpenDiagnostics: {
                            settingsAnchor = .diagnostics
                            showSettings = true
                        })
                },
                studio: {
                    UI2StudioView(onClose: { showStudio = false })
                })
            if !onboardingDone {
                UI2OnboardingView(onStart: {
                    onboardingDone = true
                })
                .transition(.gradientBlurPop)
                .zIndex(10)
            }
        }
        .tint(themeStore.accentColor)
        .onAppear {
            // 冷启即恢复播放设置（循环/音量/移调/音色模式），
            // 不等进设置/播放页才 attach
            PlaybackSettingsPersistence.shared.attach(engine)
        }
        .animation(UI2Motion.resolve(
                       reduceMotion: reduceMotion,
                       .easeInOut(duration: 0.3)),
                   value: onboardingDone)
        // 旋转切横竖屏：布局尺寸经闸门平滑过渡
        .animation(UI2Motion.resolve(
                       reduceMotion: reduceMotion,
                       .easeInOut(duration: 0.3)),
                   value: isLandscape)
        .sheet(isPresented: $showSettings) {
            UI2SettingsSheet(
                onOpenWorkshop: { tab = .workshop },
                onOpenSoundFont: { tab = .searchSound },
                onOpenHelp: nil,
                anchor: settingsAnchor)
                // 横屏高只有约 390pt，恒大 detent 占满
                .presentationDetents([.large])
                .gradientBlurAppear()
                .tint(themeStore.accentColor)
        }
        // 编辑页推倒重做为干净全屏页：全屏覆盖
        // 呈现（原 sheet），安全区由编辑页自身
        // 按 DesignTokens 口径排布。
        .fullScreenCover(item: $editorTrack) { track in
            editorSheet(track)
                .gradientBlurAppear()
                .tint(themeStore.accentColor)
        }
        .alert("提示", isPresented: errorPresented) {
            Button("好", role: .cancel) { clearErrors() }
        } message: {
            Text(currentError ?? "")
        }
    }

    // MARK: 编辑器（中控台入口：当前曲或首曲，真解析真导出）

    @ViewBuilder
    private func editorSheet(_ track: CoreTrack) -> some View {
        Group {
            if let parsed = editorParsed {
                // 编辑器合并（E1）：中控台与工作室
                // 共用 MidiEditorView 一套（撤销/选中/
                // 草稿/力度/试听全共享），.id 防串曲
                MidiEditorView(
                    parsed: parsed,
                    title: library.displayTitle(for: track),
                    songID: track.id,
                    onExport: { data, name in
                        exportEdited(data: data, name: name)
                    },
                    onClose: { editorTrack = nil })
                    .id(track.id)
            } else {
                VStack(spacing: 16) {
                    Text(editorLoadFailed
                         ? "这首曲目解析失败，无法编辑"
                         : "正在解析曲目…")
                        .foregroundStyle(DesignTokens.ink)
                    WhiteCapsuleButton(title: "关闭") {
                        editorTrack = nil
                    }
                }
                .frame(maxWidth: .infinity,
                       maxHeight: .infinity)
                .background(DesignTokens.canvas)
            }
        }
        .task(id: track.id) {
            editorParsed = nil
            editorLoadFailed = false
            // 后台解析（CoreLibrary.parse），不卡主线程
            let parsed = await Task.detached(
                priority: .userInitiated) {
                try? CoreLibrary.parse(track: track)
            }.value
            guard !Task.isCancelled else { return }
            editorParsed = parsed
            editorLoadFailed = parsed == nil
        }
    }

    private func openEditor() {
        if let track = engine.currentTrack
            ?? library.tracks.first {
            editorTrack = track
        } else {
            notice = "曲库是空的，先导入一首 MIDI 再编辑。"
        }
    }

    private func exportEdited(data: Data, name: String) -> Bool {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                MidiExportFileName.sanitizedFileName(name))
        do {
            try data.write(to: tmp, options: .atomic)
            defer { try? FileManager.default.removeItem(at: tmp) }
            if library.importFile(at: tmp) != nil {
                return true
            }
            notice = library.errorMessage ?? "编辑导出失败，请重试"
            return false
        } catch {
            notice = "编辑导出失败：\(error.localizedDescription)"
            return false
        }
    }

    // MARK: 三导入（DocumentPicker 真接线）

    private func importMidi() {
        // 必须包含系统 public.midi-audio(.midi)，只给自定义
        // 类型时文件 App 能勾选但点打开回调为空（实测老坑）
        var types: [UTType] = [.midi,
                               UTType(importedAs: "ci.kz.kotiya.midi"),
                               .audio, .data]
        types += ["mid", "midi"].compactMap {
            UTType(filenameExtension: $0)
        }
        DocumentPicker.shared.present(
            types: types, allowsMultiple: true) { result in
            handleMidiImport(result)
        }
    }

    private func handleMidiImport(
        _ result: Result<[URL], Error>) {
        switch result {
        case .failure(let error):
            if (error as NSError).code != NSUserCancelledError {
                library.errorMessage =
                    "打开文件失败：\(error.localizedDescription)"
            }
        case .success(let urls) where urls.isEmpty:
            library.errorMessage =
                "没有拿到所选文件，请重新选择（若文件在 iCloud，"
                + "先在文件 App 里下载到本地再导入）"
        case .success(let urls):
            Task { @MainActor in
                await Task.yield()
                let imported = await library.importFilesAsync(at: urls)
                if let first = imported.first {
                    engine.playFromLibrary(
                        first, queue: library.tracks,
                        library: library)
                    tab = .explore
                } else if library.errorMessage == nil {
                    library.errorMessage =
                        "导入失败：文件未能入库，请确认是有效的 "
                        + ".mid / .midi 文件后重试。"
                }
            }
        }
    }

    private func importSoundFont() {
        let types = ["sf2", "sf3", "dls"].compactMap {
            UTType(filenameExtension: $0)
        } + [.data]
        DocumentPicker.shared.present(
            types: types, allowsMultiple: false) { result in
            switch result {
            case .failure(let error):
                if (error as NSError).code != NSUserCancelledError {
                    catalog.errorMessage =
                        "打开文件失败：\(error.localizedDescription)"
                }
            case .success(let urls):
                // catalog 导入不改选中；导入失败由
                // catalog.errorMessage 经统一 Alert 明说。
                guard let url = urls.first else { return }
                Task { @MainActor in
                    guard let item = await catalog
                        .importFileAsync(at: url)
                    else { return }
                if let bankURL = catalog.url(for: item),
                   CoreSoundFontLocator.canLoad(url: bankURL) {
                    engine.setSoundFont(id: item.id)
                    engine.setSoundMode(.soundFont)
                    tab = .searchSound
                    } else {
                        notice = "音色库已导入但无法加载，未选用"
                    }
                }
            }
        }
    }

    private func importSync() {
        DocumentPicker.shared.present(
            types: [.json, .data], allowsMultiple: false) { result in
            switch result {
            case .failure(let error):
                if (error as NSError).code != NSUserCancelledError {
                    notice = "同步包导入失败："
                        + error.localizedDescription
                }
            case .success(let urls):
                guard let url = urls.first else { return }
                do {
                    // 同步包可移植 id 仍是旧口径（builtin-* /
                    // 含 .sf2 文件名），传 legacyID 与旧注入等值；
                    // 先 reload 防目录过期漏认本机库。
                    catalog.reload()
                    library.flushMemory()
                    let report = try LibrarySyncStore.importJSON(
                        try readLibrarySyncFile(at: url),
                        tracks: library.tracks,
                        localFontIDs: Set(
                            catalog.items.map(\.legacyID)))
                    // 同步落盘的收藏/别名/记忆刷新进 CoreLibrary
                    library.reloadAfterSyncImport()
                    notice = report.summaryText
                } catch {
                    notice = "同步包导入失败："
                        + error.localizedDescription
                }
            }
        }
    }

    // MARK: 错误统一出口

    private var currentError: String? {
        notice ?? engine.errorMessage
            ?? library.errorMessage ?? catalog.errorMessage
    }

    private var errorPresented: Binding<Bool> {
        // B3 根 alert 排队：设置/编辑 sheet 打开时
        // 不呈现 alert（会被 sheet 压住吞掉），
        // 错误保留不清，sheet 关闭后自动弹出。
        Binding(get: {
                    currentError != nil && !showSettings
                        && editorTrack == nil
                },
                set: { if !$0 { clearErrors() } })
    }

    private func clearErrors() {
        notice = nil
        engine.errorMessage = nil
        library.errorMessage = nil
        catalog.errorMessage = nil
    }

}
