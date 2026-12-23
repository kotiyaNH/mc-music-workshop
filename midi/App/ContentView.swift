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
        // iOS 单页化（用户拍板）：竖屏/横屏/iPad 全走单页，
        // 多窗口桌面/开始菜单/任务栏不再作为入口。
        phoneLayout
        // 背景铺满安全区外（状态栏/刘海/灵动岛/横屏左右/Home 条
        // 区域同色），内容仍在安全区内不被遮。旧版背景只到安全区
        // 边缘 + 状态栏无条件隐藏，深色下顶部露白、状态栏不自适应。
        .background {
            // 环境光背景（26.3.0 玻璃胶囊）：左上光晕晕染，
            // chrome 退后、玻璃卡片浮在光上。
            AuroraBackgroundView()
                .ignoresSafeArea()
        }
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
                .padding(.bottom, 190)
                .allowsHitTesting(false)
                .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2),
                   value: ui.importStatus)
        .sheet(isPresented: $ui.showHelp) { HelpView() }
    }

    /// 手机竖屏：单窗口全屏 + 常驻走带 + 底部导航
    private var phoneLayout: some View {
        VStack(spacing: 0) {
            PhoneTopBarView()
            LyricBarView()
            WindowContentView(kind: ui.phoneTab, isDark: scheme == .dark)
                .id(ui.phoneTab)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                // 内容区透明：极光背景贯通，卡片自带 bento 玻璃面
                .background(Color.clear)
                .transition(.opacity.combined(
                    with: .scale(scale: 0.985)))
                .animation(reduceMotion ? nil : .snappy(duration: 0.22),
                           value: ui.phoneTab)
            // 走带+底栏不被键盘顶起挤压内容：键盘盖住它们，
            // 搜索/输入区靠滚动避让（各页 scrollDismissesKeyboard）。
            VStack(spacing: 6) {
                TransportView()
                    .frame(height: 118)
                PhoneBottomNavView()
                    .padding(.horizontal, 12)
                    .padding(.bottom, 8)
            }
            .ignoresSafeArea(.keyboard, edges: .bottom)
        }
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

/// 手机顶栏：一排标题+当前曲名+导入，不再叠菜单/工具栏/日期。
struct PhoneTopBarView: View {
    @EnvironmentObject private var engine: PlayerEngine
    @EnvironmentObject private var ui: UIState
    @Environment(\.colorScheme) private var scheme
    @AppStorage("themeModeV3") private var themeModeRaw = ThemeMode.system.rawValue
    private var pal: Palette { Palette(isDark: scheme == .dark) }

    var body: some View {
        HStack(spacing: 8) {
            if ui.phoneHistoryCount > 0 {
                Button { ui.phoneBack() } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(pal.text)
                        .frame(width: 32, height: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("返回上一页")
            }
            Circle().fill(pal.green).frame(width: 7, height: 7)
            VStack(alignment: .leading, spacing: 1) {
                Text("MC 音乐工坊")
                    .font(.system(size: 10, weight: .semibold))
                    .tracking(2.5)
                    .foregroundStyle(pal.faint)
                    .lineLimit(1)
                Text(engine.currentSong?.title ?? "未打开曲目")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(pal.text)
                    .keyText(minScale: 0.8)
            }
            Spacer(minLength: 4)
            Button { ui.requestImport(.midi) } label: {
                Label("导入 MIDI", systemImage: "square.and.arrow.down")
                    .font(.system(size: 13, weight: .semibold))
                    .keyText()
                    .foregroundStyle(pal.onAccent)
                    .padding(.horizontal, 14).frame(minHeight: 34)
                    .background(pal.playGreen, in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(PressScaleButtonStyle())
            // 次级入口收敛到一处：五线谱/音色手机底栏放不下，
            // 旧版手机上根本打不开；主题/帮助也归这里，不再散落。
            Menu {
                Button { ui.phoneTab = .score } label: {
                    Label("五线谱",
                          systemImage: ui.phoneTab == .score
                              ? "checkmark" : "music.note.list")
                }
                Button { ui.phoneTab = .soundFont } label: {
                    Label("音色",
                          systemImage: ui.phoneTab == .soundFont
                              ? "checkmark" : "waveform")
                }
                Divider()
                Menu("深浅模式") {
                    ForEach(ThemeMode.allCases) { mode in
                        Button { themeModeRaw = mode.rawValue } label: {
                            Label(mode.label,
                                  systemImage: themeModeRaw == mode.rawValue
                                      ? "checkmark" : mode.icon)
                        }
                    }
                }
                Button { ui.showHelp = true } label: {
                    Label("使用说明", systemImage: "questionmark.circle")
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(pal.secondary)
                    .frame(width: 36, height: 36)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("更多：五线谱、音色、深浅模式、使用说明")
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 56)
        .background(Color.clear)
        .onChange(of: engine.currentSong?.id) { _, _ in
            // 在曲库点歌后自动切到音轨页看播放
            if ui.phoneTab == .library { ui.phoneTab = .project }
        }
    }
}

/// 悬浮底栏（2ONE 式）：左圆钮（帮助）+ 中毛玻璃胶囊
/// 图标导航（选中深圆底）+ 右头像圆钮（设置）。
/// 单页全部功能入口齐全：音轨/卷帘/混音/曲库/工坊在胶囊，
/// 五线谱/音色在顶栏菜单，设置在胶囊与头像钮。
struct PhoneBottomNavView: View {
    @EnvironmentObject private var ui: UIState
    @EnvironmentObject private var desktop: DesktopStore
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var pal: Palette { Palette(isDark: scheme == .dark) }

    private var tabs: [WindowKind] {
        [.project, .roll, .mixer, .library, .workshop, .settings]
            .filter { !desktop.isHidden($0) }
    }
    @Namespace private var navNS

    var body: some View {
        HStack(spacing: 10) {
            circleButton(icon: "ellipsis", label: "使用说明") {
                ui.showHelp = true
            }
            HStack(spacing: 2) {
                ForEach(tabs) { kind in
                    navButton(kind)
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 6)
            .background {
                Capsule().fill(Color.white.opacity(
                    pal.isDark ? 0.14 : 0.38))
            }
            .overlay(Capsule().stroke(
                Color.white.opacity(pal.isDark ? 0.22 : 0.55),
                lineWidth: 1))
            .shadow(color: .black.opacity(0.25), radius: 14, y: 4)
            circleButton(icon: "person.crop.circle.fill",
                         label: "设置") {
                withAnimation(reduceMotion ? nil
                              : .snappy(duration: 0.22)) {
                    ui.phoneTab = .settings
                }
            }
        }
        .onChange(of: desktop.config.hiddenKinds) { _, _ in
            if desktop.isHidden(ui.phoneTab) {
                ui.phoneTab = [.project, .roll, .library, .settings]
                    .first { !desktop.isHidden($0) } ?? .settings
            }
        }
        .animation(reduceMotion ? nil : .snappy(duration: 0.22),
                   value: ui.phoneTab)
    }

    private func circleButton(icon: String, label: String,
                              action: @escaping () -> Void)
        -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(pal.text)
                .frame(width: 48, height: 48)
                .background {
                    Circle().fill(Color.white.opacity(
                        pal.isDark ? 0.14 : 0.38))
                }
                .overlay(Circle().stroke(
                    Color.white.opacity(pal.isDark ? 0.22 : 0.55),
                    lineWidth: 1))
                .contentShape(Circle())
        }
        .buttonStyle(PressScaleButtonStyle())
        .accessibilityLabel(label)
    }

    private func navButton(_ kind: WindowKind) -> some View {
        let selected = ui.phoneTab == kind
        return Button {
            withAnimation(reduceMotion ? nil
                          : .snappy(duration: 0.22)) {
                ui.phoneTab = kind
            }
        } label: {
            VStack(spacing: 2) {
                Image(systemName: kind.icon)
                    .font(.system(size: 16, weight: .semibold))
                Text(kind.title)
                    .font(.system(size: 9,
                                  weight: selected ? .bold : .medium))
                    .keyText(minScale: 0.7)
            }
            .foregroundStyle(selected ? Color.white : pal.text)
            .frame(width: 46, height: 44)
            .background {
                if selected {
                    Capsule().fill(Color.black.opacity(0.45))
                        .matchedGeometryEffect(
                            id: "phoneNavSelection", in: navNS)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleButtonStyle())
        .accessibilityLabel(kind.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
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
        case .library: LibraryView()
        case .soundFont: SoundFontView()
        case .settings: SettingsView()
        case .workshop: WorkshopView()
        }
    }
}
