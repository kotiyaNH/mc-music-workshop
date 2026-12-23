import SwiftUI
import UniformTypeIdentifiers

/// iOS 单页布局（用户拍板照 2ONE）：动态极光背景 +
/// 顶栏 + 歌词条 + 功能页 + 常驻走带 + 悬浮胶囊底栏。
/// 播放高频发布隔离：歌词/走带/导入为独立叶子视图订阅。
struct ContentView: View {
    @EnvironmentObject private var ui: UIState
    @EnvironmentObject private var desktop: DesktopStore
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var pal: Palette { Palette(isDark: scheme == .dark) }

    var body: some View {
        // Phase 1 新根壳：AmbientCoverBackdrop（OLED 基色+
        // 封面环境光）+ 三段悬浮 Dock，旧底栏/迷你走带拆除。
        RootContainerView()
        .foregroundStyle(pal.text)
        .tint(pal.accent)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.35),
                   value: scheme)
        // 状态栏常显且随主题：preferredColorScheme（App 层）定
        // SwiftUI 深浅，这里再同步 window override，状态栏文字
        // 深色白字/浅色黑字，手动与跟随系统都即时生效。
        .statusBarHidden(false)
        .persistentSystemOverlays(.automatic)
        .onAppear {
            InterfaceStyleSync.apply(isDark: scheme == .dark)
        }
        .onChange(of: scheme) { _, newScheme in
            InterfaceStyleSync.apply(isDark: newScheme == .dark)
        }
        .modifier(ImportBridge())
        .overlay(alignment: .bottom) {
            if let status = ui.importStatus {
                HStack(spacing: 6) {
                    Image(systemName: "square.and.arrow.down")
                        .font(.system(size: 11, weight: .semibold))
                    Text(status)
                        .font(.system(size: 12, weight: .medium))
                        .keyText(minScale: 0.8)
                }
                .foregroundStyle(pal.text)
                .padding(.horizontal, 14)
                .frame(minHeight: 34)
                .frame(maxWidth: 520)
                // 液态玻璃胶囊（helper 三层）+ material 跟随
                // 模糊设置：0% 无 material + chrome 实底真关，
                // >0 barGlass 可读底（旧 glassFill 0.07 透底
                // 字压窗口内容不可读）
                .liquidGlass(
                    in: Capsule(),
                    base: desktop.config.blurPercent < 0.5
                        ? pal.chrome : pal.barGlass,
                    material: pal.blurMaterial(
                        blurPercent: desktop.config.blurPercent))
                .overlay(Capsule().stroke(
                    LinearGradient(colors: [pal.glassHighlight, .clear],
                                   startPoint: .top, endPoint: .bottom),
                    lineWidth: 1))
                .shadow(color: .black.opacity(0.3), radius: 8, y: 2)
                .padding(.bottom, 96)
                .allowsHitTesting(false)
                .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2),
                   value: ui.importStatus)
        .sheet(isPresented: $ui.showHelp) { HelpView() }
    }

}

/// 导入/错误/播放回调叶子：独立订阅 engine/library/soundFonts，
/// 播放 position 高频发布只重绘本修饰器（无可见内容），不拖整屏。
struct ImportBridge: ViewModifier {
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var engine: PlayerEngine
    @EnvironmentObject private var soundFonts: SoundFontStore
    @EnvironmentObject private var ui: UIState
    @EnvironmentObject private var desktop: DesktopStore

    func body(content: Content) -> some View {
        content
            .onAppear(perform: wireCallbacks)
            // UIKit 文档选择器治本（见 DocumentPicker）：不用 .fileImporter，
            // 侧载静默失败 + Menu 触发呈现被吞两个坑一起绕开。
            .onChange(of: ui.importRequestID) { _, _ in
                guard let mode = ui.importMode else { return }
                DocumentPicker.shared.present(
                    types: importTypes(for: mode),
                    allowsMultiple: mode == .midi) { result in
                    handleImport(result)
                }
            }
            .alert("提示", isPresented: errorPresented) {
                Button("好", role: .cancel) { clearErrors() }
            } message: {
                Text(currentError ?? "")
            }
    }

    // MARK: - 导入 / 错误（UTType 逻辑勿动：v0.2.1 实测修复）

    private func importTypes(for mode: UIState.ImportMode) -> [UTType] {
        switch mode {
        case .soundFont:
            return ["sf2", "sf3", "dls"].compactMap {
                UTType(filenameExtension: $0)
            } + [.data]
        default:
            // 必须包含系统 public.midi-audio(.midi)：只给自定义类型时，
            // 文件 App 里能勾选但点「打开」回调为空/无反应（v0.2.0 实测）。
            // 再加 .audio/.data 兜底无扩展名文件，导入时校验 MThd 文件头。
            var types: [UTType] = [.midi, UTType(importedAs: "ci.kz.kotiya.midi"),
                                   .audio, .data]
            types += ["mid", "midi"].compactMap { UTType(filenameExtension: $0) }
            return types
        }
    }

    private func handleImport(_ result: Result<[URL], Error>) {
        let mode = ui.importMode
        ui.importMode = nil
        switch result {
        case .failure(let error):
            // 取消选择是 CocoaError.userCancelled，不报错；其余明确提示，不吞错误
            if (error as NSError).code == NSUserCancelledError {
                ui.setImportStatus(nil)
            } else {
                ui.setImportStatus("导入失败：打开文件失败")
                library.errorMessage = "打开文件失败：\(error.localizedDescription)"
            }
            return
        case .success(let urls) where urls.isEmpty:
            ui.setImportStatus("导入失败：没有拿到所选文件")
            library.errorMessage = "没有拿到所选文件，请重新选择（若文件在 iCloud，先在文件 App 里下载到本地再导入）"
            return
        case .success:
            break
        }
        guard case .success(let urls) = result else { return }
        ui.setImportStatus("正在导入…", autoClear: false)
        // 先让「正在导入」刷出一帧，再跑同步复制/解析/入库，
        // 否则主线程忙完前界面毫无反应（用户报「点了没反应」）。
        Task { @MainActor in
            await Task.yield()
            switch mode {
            case .soundFont:
                let previous = soundFonts.selected
                if soundFonts.importFile(at: urls[0]) {
                    // 导入即选为全局：超 3 套上限或加载失败时
                    // 回退原选中库，导入的库保留在列表里可再选
                    if engine.applyGlobalTimbre(soundFonts.selectedID,
                                               store: soundFonts) {
                        ui.setImportStatus(
                            "音色库已导入：\(soundFonts.selected.name)")
                    } else {
                        soundFonts.select(previous)
                        ui.setImportStatus("音色库已导入但未选用，详见提示")
                    }
                } else {
                    // 具体原因已写入 soundFonts.errorMessage 走 Alert
                    ui.setImportStatus("音色库导入失败")
                }
            default:
                let imported = library.importFiles(at: urls)
                if let first = imported.first {
                    engine.load(song: first, autoplay: true)
                    // 被隐藏模块不强开（openWindow 亦有守卫），
                    // 手机页只切到未隐藏的音轨
                    if !desktop.isHidden(.transport) {
                        ui.phoneTab = .transport
                    }
                    if !desktop.isHidden(.project) {
                        ui.phoneTab = .project
                        ui.phoneTab = .project
                    }
                    ui.setImportStatus(imported.count > 1
                        ? "已导入 \(imported.count) 首，正在播放《\(first.title)》"
                        : "已导入《\(first.title)》")
                } else if library.errorMessage == nil {
                    // 兜底：入库为空又没报错时也必须明确提示，不静默
                    ui.setImportStatus("导入失败：文件未能入库")
                    library.errorMessage = "导入失败：文件未能入库，请确认是有效的 .mid / .midi 文件后重试。"
                } else {
                    ui.setImportStatus("导入失败，详见提示")
                }
            }
        }
    }

    private var currentError: String? {
        engine.errorMessage ?? library.errorMessage ?? soundFonts.errorMessage
    }

    private var errorPresented: Binding<Bool> {
        Binding(get: { currentError != nil },
                set: { if !$0 { clearErrors() } })
    }

    private func clearErrors() {
        engine.errorMessage = nil
        library.errorMessage = nil
        soundFonts.errorMessage = nil
    }

    // MARK: - 曲目导航

    private func wireCallbacks() {
        engine.onNext = { [weak engine, weak library] in
            guard let engine, let library else { return }
            Self.playNext(engine: engine, library: library, shuffle: false)
        }
        engine.onPrevious = { [weak engine, weak library] in
            guard let engine, let library,
                  let current = engine.currentSong,
                  let idx = library.songs.firstIndex(where: { $0.id == current.id }),
                  !library.songs.isEmpty else { return }
            engine.load(song: library.songs[(idx - 1 + library.songs.count)
                                                % library.songs.count],
                        autoplay: true)
        }
        engine.onTrackEnded = { [weak engine, weak library] in
            guard let engine, let library else { return }
            Self.playNext(engine: engine, library: library,
                          shuffle: engine.loopMode == .shuffle)
        }
    }

    private static func playNext(engine: PlayerEngine, library: LibraryStore,
                                 shuffle: Bool) {
        guard !library.songs.isEmpty else { return }
        if shuffle, library.songs.count > 1 {
            var candidates = library.songs.filter { $0.id != engine.currentSong?.id }
            candidates.shuffle()
            if let next = candidates.first {
                engine.load(song: next, autoplay: true)
            }
            return
        }
        guard let current = engine.currentSong,
              let idx = library.songs.firstIndex(where: { $0.id == current.id })
        else {
            if let first = library.songs.first {
                engine.load(song: first, autoplay: true)
            }
            return
        }
        engine.load(song: library.songs[(idx + 1) % library.songs.count],
                    autoplay: true)
    }
}

/// 歌词条叶子：只订阅 engine，位置发布只重绘这一条。
struct LyricBarView: View {
    @EnvironmentObject private var engine: PlayerEngine
    @Environment(\.colorScheme) private var scheme
    private var pal: Palette { Palette(isDark: scheme == .dark) }

    var body: some View {
        if engine.showLyrics, let parsed = engine.parsed,
           !parsed.lyrics.isEmpty {
            lyricBar(parsed)
        }
    }

    private func lyricBar(_ parsed: ParsedMIDI) -> some View {
        let lyric = parsed.lyric(at: engine.position)
        return HStack(spacing: 8) {
            Image(systemName: "text.quote")
                .font(.system(size: 11)).foregroundStyle(pal.accent)
            if let current = lyric.current {
                Text(current)
                    .font(.system(size: 14, weight: .semibold))
                    .keyText(minScale: 0.85)
                    .layoutPriority(1)
            } else {
                Image(systemName: "music.note")
                    .font(.system(size: 12)).foregroundStyle(pal.faint)
            }
            if let next = lyric.next {
                Text(next).font(.system(size: 11))
                    .foregroundStyle(pal.secondary).keyText()
            }
            Spacer()
        }
        .padding(.horizontal, 14)
        .frame(height: 30)
        .background(Color.white.opacity(pal.isDark ? 0.12 : 0.35),
                    in: Capsule())
        .overlay(Capsule().stroke(
            Color.white.opacity(pal.isDark ? 0.20 : 0.50),
            lineWidth: 1))
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
    }
}

/// 窗口内容分发。禁止 Equatable 隔离：内容视图靠 @EnvironmentObject
/// 订阅 engine/library，equatable 会连带挡住发布（同 DesktopView 教训）。
struct WindowContentView: View {
    let kind: WindowKind
    let isDark: Bool

    var body: some View {
        switch kind {
        case .transport: TransportView()
        case .project: ProjectView()
        case .roll: RollWindowView()
        case .score: ScoreView()
        case .mixer: MixerView()
        case .library: ExploreView()
        case .soundFont: SoundFontView()
        case .settings: SettingsView()
        case .workshop: WorkshopView()
        }
    }
}
