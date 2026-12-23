import SwiftUI
import UniformTypeIdentifiers

// MARK: - UI2 根容器（集成接线）
//
// 把 UI2RootView 的全部回调接真：三导入走 UIKit
// DocumentPicker（侧载 .fileImporter 静默失败的老坑），
// 中控台五回调真跳转，设置 Sheet 回调真切 tab，
// 引导页首次显示，错误统一 Alert 不静默。
// 引擎仍为旧 PlayerEngine/LibraryStore/WorkshopStore
// （UI2 按此接口写）；Core/WorkshopCore 新引擎已入仓
// 待切，见集成汇报，不假装全切。

struct UI2RootContainer: View {
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var engine: PlayerEngine
    @EnvironmentObject private var soundFonts: SoundFontStore
    @EnvironmentObject private var ui: UIState

    @State private var tab: UI2Tab = .explore
    @State private var showStudio = false
    @State private var showSettings = false
    @State private var editorSong: Song?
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
                        onOpenTrashSync: { showSettings = true },
                        onOpenSettings: { showSettings = true },
                        onOpenDiagnostics: { showSettings = true })
                },
                studio: {
                    UI2StudioView(onClose: { showStudio = false })
                })
            if !onboardingDone {
                UI2OnboardingView(onStart: {
                    onboardingDone = true
                })
                .transition(.opacity)
                .zIndex(10)
            }
        }
        .animation(.easeInOut(duration: 0.3),
                   value: onboardingDone)
        .sheet(isPresented: $showSettings) {
            UI2SettingsSheet(
                onOpenWorkshop: { tab = .workshop },
                onOpenSoundFont: { tab = .searchSound },
                onOpenHelp: nil)
        }
        .sheet(item: $editorSong) { song in
            editorSheet(song)
        }
        .alert("提示", isPresented: errorPresented) {
            Button("好", role: .cancel) { clearErrors() }
        } message: {
            Text(currentError ?? "")
        }
        .onAppear(perform: wireCallbacks)
    }

    // MARK: 编辑器（中控台入口：当前曲或首曲，真解析真导出）

    @ViewBuilder
    private func editorSheet(_ song: Song) -> some View {
        if let data = try? Data(contentsOf: song.url),
           let parsed = try? ParsedMIDI.parse(data) {
            UI2EditorView(
                parsed: parsed,
                title: song.displayTitle(in: library.songs),
                songID: song.id,
                onExport: { data, name in
                    exportEdited(data: data, name: name)
                },
                onClose: { editorSong = nil })
        } else {
            VStack(spacing: 16) {
                Text("这首曲目解析失败，无法编辑")
                    .foregroundStyle(.white)
                WhiteCapsuleButton(title: "关闭") {
                    editorSong = nil
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(DesignTokens.canvas)
            .preferredColorScheme(.dark)
        }
    }

    private func openEditor() {
        if let song = engine.currentSong ?? library.songs.first {
            editorSong = song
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
                let imported = library.importFiles(at: urls)
                if let first = imported.first {
                    engine.load(song: first, autoplay: true)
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
                    soundFonts.errorMessage =
                        "打开文件失败：\(error.localizedDescription)"
                }
            case .success(let urls):
                guard let url = urls.first else { return }
                let previous = soundFonts.selected
                if soundFonts.importFile(at: url) {
                    if engine.applyGlobalTimbre(
                        soundFonts.selectedID, store: soundFonts) {
                        tab = .searchSound
                    } else {
                        soundFonts.select(previous)
                        notice = "音色库已导入但未选用，详见提示"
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
                    let report = try LibrarySyncStore.importJSON(
                        try readLibrarySyncFile(at: url),
                        songs: library.songs,
                        localFontIDs: Set(soundFonts.items.map(\.id)))
                    notice = "同步包合并完成：收藏 "
                        + "\(report.favoritesApplied)、播放列表 "
                        + "\(report.playlistsAlive)、每轨音色 "
                        + "\(report.timbresApplied)、播放记忆 "
                        + "\(report.playbackApplied)"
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
            ?? library.errorMessage ?? soundFonts.errorMessage
    }

    private var errorPresented: Binding<Bool> {
        Binding(get: { currentError != nil },
                set: { if !$0 { clearErrors() } })
    }

    private func clearErrors() {
        notice = nil
        engine.errorMessage = nil
        library.errorMessage = nil
        soundFonts.errorMessage = nil
    }

    // MARK: 曲目导航（上下首 / 播完续播）

    private func wireCallbacks() {
        engine.onNext = { [weak engine, weak library] in
            guard let engine, let library else { return }
            Self.playNext(engine: engine, library: library,
                          shuffle: false)
        }
        engine.onPrevious = { [weak engine, weak library] in
            guard let engine, let library,
                  let current = engine.currentSong,
                  let idx = library.songs.firstIndex(
                    where: { $0.id == current.id }),
                  !library.songs.isEmpty else { return }
            engine.load(
                song: library.songs[
                    (idx - 1 + library.songs.count)
                        % library.songs.count],
                autoplay: true)
        }
        engine.onTrackEnded = { [weak engine, weak library] in
            guard let engine, let library else { return }
            Self.playNext(engine: engine, library: library,
                          shuffle: engine.loopMode == .shuffle)
        }
    }

    private static func playNext(engine: PlayerEngine,
                                 library: LibraryStore,
                                 shuffle: Bool) {
        guard !library.songs.isEmpty else { return }
        if shuffle, library.songs.count > 1 {
            var candidates = library.songs.filter {
                $0.id != engine.currentSong?.id
            }
            candidates.shuffle()
            if let next = candidates.first {
                engine.load(song: next, autoplay: true)
            }
            return
        }
        guard let current = engine.currentSong,
              let idx = library.songs.firstIndex(
                where: { $0.id == current.id })
        else {
            if let first = library.songs.first {
                engine.load(song: first, autoplay: true)
            }
            return
        }
        engine.load(
            song: library.songs[(idx + 1) % library.songs.count],
            autoplay: true)
    }
}
