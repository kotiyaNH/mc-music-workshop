import SwiftUI
import UniformTypeIdentifiers

/// 专业 DAW 骨架：菜单条 / 歌词条（可选）/ 桌面窗口区
/// （走带·音轨·钢琴卷帘·五线谱·混音台·曲库·音色·设置，全部可拖可缩放，
/// 默认按预览 v2 平铺）/ 状态+任务栏。全部菜单项为真功能。
struct ContentView: View {
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var engine: PlayerEngine
    @EnvironmentObject private var soundFonts: SoundFontStore
    @EnvironmentObject private var windows: WindowManager
    @EnvironmentObject private var ui: UIState
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var taskbarNS
    @AppStorage("themeModeV3") private var themeModeRaw = ThemeMode.system.rawValue
    @State private var desktopSize: CGSize = .zero
    @State private var showStartMenu = false

    private var pal: Palette { Palette(isDark: scheme == .dark) }

    var body: some View {
        VStack(spacing: 0) {
            // 标题行已隐藏（v2.0.4）：菜单行顶到最上，空间让给工具栏
            menuBar
            toolbar
            if engine.showLyrics, let parsed = engine.parsed,
               !parsed.lyrics.isEmpty {
                lyricBar(parsed)
            }
            // 桌面独立子视图。注意：绝不能给它加 .equatable()——
            // v0.2.6 实测 EquatableView 的 == 只比深浅时，SwiftUI 会
            // 连带跳过 DesktopView 内部 @EnvironmentObject(WindowManager)
            // 的发布，窗口开/关/最小化/最大化/动画阶段全部不刷新
            // （关不掉、放大缩小没效果、没动态）。播放高频刷新靠
            // 内容层 Canvas equatable 与局部订阅隔离，不靠桌面隔离。
            DesktopView(isDark: scheme == .dark, desktopSize: $desktopSize)
            statusTaskBar
        }
        .background(pal.chrome)
        .foregroundStyle(pal.text)
        // 主题交叉淡入（v2.0.5）：深浅切换时颜色平滑过渡，
        // 减弱动态效果时直接切换
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.35),
                   value: scheme)
        // 默认强制全屏：状态栏与系统浮层隐藏
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        .onAppear(perform: wireCallbacks)
        // UIKit 文档选择器治本（见 DocumentPicker）：不用 .fileImporter，
        // 侧载静默失败 + Menu 触发呈现被吞两个坑一起绕开。
        .onChange(of: ui.importMode) { _, mode in
            guard let mode else { return }
            DocumentPicker.shared.present(
                types: importTypes(for: mode),
                allowsMultiple: mode == .midi) { result in
                handleImport(result)
            }
        }
        .overlay {
            if showStartMenu { startMenuOverlay }
        }
        .sheet(isPresented: $ui.showHelp) { HelpView() }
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
            if (error as NSError).code != NSUserCancelledError {
                library.errorMessage = "打开文件失败：\(error.localizedDescription)"
            }
            return
        case .success(let urls) where urls.isEmpty:
            library.errorMessage = "没有拿到所选文件，请重新选择（若文件在 iCloud，先在文件 App 里下载到本地再导入）"
            return
        case .success:
            break
        }
        guard case .success(let urls) = result else { return }
        switch mode {
        case .soundFont:
            if soundFonts.importFile(at: urls[0]) {
                engine.setSoundMode(.real)
                engine.soundFontChanged()
            }
        default:
            let imported = library.importFiles(at: urls)
            if let first = imported.first {
                engine.load(song: first, autoplay: true)
                windows.openWindow(.transport)
                windows.openWindow(.project)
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

    // MARK: - 菜单条（标题 + 菜单 + 当前窗口三键）

    private var menuBar: some View {
        HStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    fileMenu; editMenu; playMenu; trackMenu
                    soundMenu; viewMenu; helpMenu
                }
                .padding(.vertical, 6)
            }
            // 状态栏已隐藏，日期时间自己显示（每分钟刷新）
            TimelineView(.everyMinute) { context in
                Text(context.date.formatted(
                    .dateTime.month().day().weekday(.abbreviated)
                        .hour().minute()
                        .locale(Locale(identifier: "zh_CN"))))
                    .font(.system(size: 14, weight: .medium,
                                  design: .monospaced))
                    .foregroundStyle(pal.accent)
                    .lineLimit(1)
            }
            titleButton("minus", label: "最小化全部窗口") {
                windows.minimizeAll()
            }
            titleButton("square", label: "最大化/还原当前窗口") {
                windows.toggleMaximize(windows.focused)
            }
            titleButton("xmark", label: "关闭当前窗口") {
                windows.close(windows.focused)
            }
        }
        .padding(.horizontal, 12)
        .background(pal.chrome)
    }

    private var toolbar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 8) {
            toolbarButton("导入曲目", icon: "square.and.arrow.down",
                          primary: true) {
                ui.importMode = .midi
            }
            toolbarButton("曲库", icon: "folder") {
                ui.libraryFavoritesOnly = false
                windows.openWindow(.library)
            }
            toolbarButton("音色库", icon: "waveform") {
                windows.openWindow(.soundFont)
            }
            toolbarButton("收藏", icon: "star") {
                ui.libraryFavoritesOnly = true
                windows.openWindow(.library)
            }
            toolbarButton("MC工坊", icon: "cube.box") {
                windows.openWindow(.workshop)
            }
            toolbarButton("设置", icon: "gearshape") {
                windows.openWindow(.settings)
            }
            Spacer(minLength: 4)
            Button {
                engine.cycleSpeed()
            } label: {
                Text(String(format: "%.2g×", engine.rate))
                    .font(.system(size: 13, weight: .semibold,
                                  design: .monospaced))
                    .contentTransition(.numericText())
                    .animation(.snappy(duration: 0.25), value: engine.rate)
                    .foregroundStyle(pal.accent)
                    .padding(.horizontal, 12).frame(height: 36)
                    .background(pal.desktopBottom, in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("播放速度，点按切换")
        }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(pal.panelAlt.opacity(0.55),
                    in: RoundedRectangle(cornerRadius: 18))
        .padding(.horizontal, 10).padding(.bottom, 8)
        .background(pal.chrome)
        .overlay(alignment: .bottom) {
            Rectangle().fill(pal.border).frame(height: 1)
        }
    }

    private func toolbarButton(_ title: String, icon: String,
                               primary: Bool = false,
                               action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .medium))
                Text(title)
                    .font(.system(size: 14,
                                  weight: primary ? .semibold : .regular))
            }
            .foregroundStyle(primary ? pal.onAccent : pal.text)
            .padding(.horizontal, 14).frame(height: 36)
                .background(primary ? pal.playGreen : pal.panelAlt,
                            in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(PressScaleButtonStyle())
    }

    private func titleButton(_ icon: String, label: String,
                             action: @escaping () -> Void) -> some View {
        // 圆形窗口按钮（莫奈预览）：热区仍 40x28 不变。
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(icon == "xmark" ? Color.white : pal.text)
                .frame(width: 32, height: 32)
                .background(icon == "xmark" ? pal.muteRed : pal.panelAlt,
                            in: Circle())
                .overlay(Circle().stroke(pal.border, lineWidth: 1))
                .frame(width: 40, height: 40)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .help(label)
    }

    private func menuLabel(_ title: String, icon: String) -> some View {
        // 胶囊菜单（莫奈预览，地图画同款页面语言）：高度不变。
        HStack(spacing: 5) {
            Image(systemName: icon).font(.system(size: 12, weight: .medium))
            Text(title).font(.system(size: 14, weight: .medium))
        }
        .foregroundStyle(pal.accent)
            .padding(.horizontal, 15).frame(height: 34)
            .background(pal.panelAlt, in: Capsule())
            .overlay(Capsule().stroke(pal.border, lineWidth: 1))
            .contentShape(Capsule())
    }

    private var fileMenu: some View {
        Menu {
            Button { ui.importMode = .midi } label: {
                Label("导入 MIDI（可多选）…",
                      systemImage: "square.and.arrow.down")
            }
            Button { ui.importMode = .soundFont } label: {
                Label("导入 SF2 音色库…", systemImage: "waveform")
            }
            Divider()
            Button {
                ui.libraryFavoritesOnly = false
                windows.openWindow(.library)
            } label: { Label("打开曲库", systemImage: "folder") }
            Divider()
            Button(role: .destructive) {
                if let song = engine.currentSong {
                    engine.stopAndClear()
                    library.delete(song: song)
                }
            } label: { Label("删除当前曲目", systemImage: "trash") }
            .disabled(engine.currentSong == nil)
            Button { windows.close(windows.focused) } label: {
                Label("关闭当前窗口", systemImage: "xmark")
            }
            Button { windows.resetLayout(for: desktopSize) } label: {
                Label("重置窗口布局（DAW 平铺）",
                      systemImage: "rectangle.3.group")
            }
        } label: { menuLabel("文件", icon: "folder") }
    }

    private var editMenu: some View {
        Menu {
            Button { engine.setTranspose(engine.transpose + 1) } label: {
                Label("移调 +1 半音", systemImage: "plus")
            }
            Button { engine.setTranspose(engine.transpose - 1) } label: {
                Label("移调 −1 半音", systemImage: "minus")
            }
            Button { engine.setTranspose(0) } label: {
                Label("移调归零", systemImage: "arrow.counterclockwise")
            }
            Divider()
            Button { engine.setABPointA() } label: {
                Label("设 A 点（当前位置）", systemImage: "a.square")
            }
            Button { engine.setABPointB() } label: {
                Label("设 B 点（当前位置）", systemImage: "b.square")
            }
            Button { engine.clearAB() } label: {
                Label("清除 AB 循环", systemImage: "xmark.circle")
            }
            Divider()
            Button {
                engine.setMasterVolume(engine.masterVolume + 0.1, commit: true)
            } label: { Label("主音量 +10%", systemImage: "speaker.wave.2") }
            Button {
                engine.setMasterVolume(engine.masterVolume - 0.1, commit: true)
            } label: { Label("主音量 −10%", systemImage: "speaker.wave.1") }
            Button { engine.clearMuteSolo() } label: {
                Label("清除全部静音/独奏", systemImage: "speaker.slash")
            }
        } label: { menuLabel("编辑", icon: "slider.horizontal.3") }
    }

    private var playMenu: some View {
        Menu {
            Button { engine.togglePlay() } label: {
                Label(engine.isPlaying ? "暂停" : "播放",
                      systemImage: engine.isPlaying ? "pause" : "play")
            }
            Button { engine.stopPlayback() } label: {
                Label("停止", systemImage: "stop")
            }
            Button { engine.onPrevious?() } label: {
                Label("上一首", systemImage: "backward.end")
            }
            Button { engine.onNext?() } label: {
                Label("下一首", systemImage: "forward.end")
            }
            Divider()
            Button { engine.seekBy(-5) } label: {
                Label("快退 5 秒", systemImage: "gobackward.5")
            }
            Button { engine.seekBy(5) } label: {
                Label("快进 5 秒", systemImage: "goforward.5")
            }
            Menu("倍速") {
                ForEach(PlayerEngine.speeds, id: \.self) { speed in
                    Button {
                        engine.setRate(speed)
                    } label: {
                        Label(String(format: "%.2g×", speed),
                              systemImage: engine.rate == speed
                                ? "checkmark" : "gauge")
                    }
                }
            }
            Menu("循环模式") {
                ForEach(LoopMode.allCases) { mode in
                    Button {
                        engine.loopMode = mode
                    } label: {
                        Label(mode.label,
                              systemImage: engine.loopMode == mode
                                ? "checkmark" : mode.icon)
                    }
                }
            }
        } label: { menuLabel("播放", icon: "play") }
    }

    private var trackMenu: some View {
        Menu {
            if let parsed = engine.parsed {
                ForEach(parsed.channels) { info in
                    Menu("\(info.channel + 1). \(info.instrumentName)") {
                        Button { engine.toggleMute(info.channel) } label: {
                            Label(engine.mutedChannels.contains(info.channel)
                                  ? "取消静音" : "静音",
                                  systemImage: engine.mutedChannels
                                    .contains(info.channel)
                                    ? "speaker.wave.2" : "speaker.slash")
                        }
                        Button { engine.toggleSolo(info.channel) } label: {
                            Label(engine.soloChannels.contains(info.channel)
                                  ? "取消独奏" : "独奏",
                                  systemImage: "headphones")
                        }
                        Button { engine.selectedChannel = info.channel } label: {
                            Label("选为卷帘/乐谱轨", systemImage: "pianokeys")
                        }
                    }
                }
                Divider()
                Button { engine.clearMuteSolo() } label: {
                    Label("清除全部静音/独奏", systemImage: "speaker.slash")
                }
            } else {
                Text("未打开曲目")
            }
        } label: { menuLabel("音轨", icon: "square.stack.3d.up") }
    }

    private var soundMenu: some View {
        Menu {
            ForEach(SoundMode.allCases) { mode in
                Button {
                    engine.setSoundMode(mode)
                } label: {
                    Label(mode.label,
                          systemImage: engine.soundMode == mode
                            ? "checkmark" : "waveform")
                }
            }
            Divider()
            ForEach(soundFonts.items) { item in
                Button {
                    soundFonts.select(item)
                    engine.setSoundMode(.real)
                    engine.soundFontChanged()
                } label: {
                    Label(item.name,
                          systemImage: soundFonts.selectedID == item.id
                            ? "checkmark" : "music.note")
                }
            }
            Divider()
            Button { ui.importMode = .soundFont } label: {
                Label("导入 SF2 音色库…",
                      systemImage: "square.and.arrow.down")
            }
            Button { windows.openWindow(.soundFont) } label: {
                Label("打开音色窗口", systemImage: "waveform")
            }
        } label: { menuLabel("音色", icon: "waveform") }
    }

    private var viewMenu: some View {
        Menu {
            ForEach(WindowKind.allCases) { kind in
                Button {
                    windows.openWindow(kind)
                } label: {
                    Label(kind.title,
                          systemImage: windows.isVisible(kind)
                            ? "checkmark" : kind.icon)
                }
            }
            Divider()
            Menu("深浅模式") {
                ForEach(ThemeMode.allCases) { mode in
                    Button {
                        themeModeRaw = mode.rawValue
                    } label: {
                        Label(mode.label,
                              systemImage: themeModeRaw == mode.rawValue
                                ? "checkmark" : "circle.lefthalf.filled")
                    }
                }
            }
            Button { engine.showLyrics.toggle() } label: {
                Label(engine.showLyrics ? "隐藏歌词" : "显示歌词",
                      systemImage: "text.quote")
            }
            Button { windows.toggleMaximize(windows.focused) } label: {
                Label("最大化/还原当前窗口",
                      systemImage: "arrow.up.left.and.arrow.down.right")
            }
            Button { windows.minimizeAll() } label: {
                Label("最小化全部窗口", systemImage: "minus.rectangle")
            }
            Button { windows.resetLayout(for: desktopSize) } label: {
                Label("重置窗口布局（DAW 平铺）",
                      systemImage: "rectangle.3.group")
            }
        } label: { menuLabel("视图", icon: "rectangle.on.rectangle") }
    }

    private var helpMenu: some View {
        Menu {
            Button { ui.showHelp = true } label: {
                Label("使用说明与快捷键", systemImage: "questionmark.circle")
            }
            Button { windows.openWindow(.settings) } label: {
                Label("关于 MC音乐工坊 v2.0.9", systemImage: "info.circle")
            }
        } label: { menuLabel("帮助", icon: "questionmark.circle") }
    }

    private func lyricBar(_ parsed: ParsedMIDI) -> some View {
        let lyric = parsed.lyric(at: engine.position)
        return HStack(spacing: 8) {
            Image(systemName: "text.quote")
                .font(.system(size: 11)).foregroundStyle(pal.accent)
            if let current = lyric.current {
                Text(current)
                    .font(.system(size: 14, weight: .semibold)).lineLimit(1)
            } else {
                Image(systemName: "music.note")
                    .font(.system(size: 12)).foregroundStyle(pal.faint)
            }
            if let next = lyric.next {
                Text(next).font(.system(size: 11))
                    .foregroundStyle(pal.secondary).lineLimit(1)
            }
            Spacer()
        }
        .padding(.horizontal, 10)
        .frame(height: 26)
        .background(pal.accent.opacity(0.10))
    }

    // MARK: - 桌面窗口区（见文件末 DesktopView / WindowContentView）

    // MARK: - 状态 + 任务栏


    // MARK: - 开始菜单（Win10 样式：左窄图标栏 / 中窗口列表 / 右磁贴）

    private func toggleStartMenu() {
        withAnimation(reduceMotion ? nil
                      : .spring(response: 0.32, dampingFraction: 0.88)) {
            showStartMenu.toggle()
        }
    }

    private func closeStartMenu() {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
            showStartMenu = false
        }
    }

    private var startMenuOverlay: some View {
        GeometryReader { geo in
            ZStack(alignment: .bottomLeading) {
                // 点面板外关闭；只在菜单打开时拦截桌面点击
                Color.black.opacity(0.22)
                    .contentShape(Rectangle())
                    .onTapGesture { closeStartMenu() }
                startMenuPanel(
                    width: min(560, geo.size.width - 16),
                    height: min(440, max(280, geo.size.height - 72)))
                    .padding(.leading, 8)
                    .padding(.bottom, 56) // 任务栏 48 + 间隔 8
                    .transition(reduceMotion ? .opacity
                                : .move(edge: .bottom)
                                    .combined(with: .opacity))
            }
        }
    }

    private func startMenuPanel(width: CGFloat, height: CGFloat) -> some View {
        let listWidth = max(118, (width - 46) * 0.42)
        return HStack(spacing: 0) {
            // 左侧窄图标栏
            VStack(spacing: 6) {
                railButton("square.grid.2x2.fill", label: "关闭开始菜单",
                           active: true) { closeStartMenu() }
                railButton("folder", label: "曲库") {
                    ui.libraryFavoritesOnly = false
                    windows.openWindow(.library)
                    closeStartMenu()
                }
                railButton("waveform", label: "音色") {
                    windows.openWindow(.soundFont)
                    closeStartMenu()
                }
                Spacer()
                railButton("gearshape", label: "设置") {
                    windows.openWindow(.settings)
                    closeStartMenu()
                }
                railButton("questionmark.circle", label: "使用说明") {
                    ui.showHelp = true
                    closeStartMenu()
                }
            }
            .padding(.vertical, 10)
            .frame(width: 46)
            .background(pal.chrome)
            Divider()
            // 中间窗口列表
            VStack(alignment: .leading, spacing: 4) {
                Text("窗口")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(pal.faint)
                    .padding(.horizontal, 8).padding(.top, 10)
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 2) {
                        ForEach(WindowKind.allCases) { kind in
                            startWindowRow(kind)
                        }
                    }
                }
            }
            .frame(width: listWidth)
            .padding(.horizontal, 6)
            // 右侧磁贴
            VStack(alignment: .leading, spacing: 8) {
                Text("常用")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(pal.faint)
                    .padding(.top, 10)
                Button {
                    ui.importMode = .midi
                    closeStartMenu()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "square.and.arrow.down")
                            .font(.system(size: 20, weight: .semibold))
                        Text("导入 MIDI")
                            .font(.system(size: 17, weight: .semibold))
                    }
                    .foregroundStyle(pal.onAccent)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(pal.playGreen,
                                in: RoundedRectangle(cornerRadius: 10))
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressScaleButtonStyle())
                HStack(spacing: 8) {
                    startTile("收藏", icon: "star") {
                        ui.libraryFavoritesOnly = true
                        windows.openWindow(.library)
                        closeStartMenu()
                    }
                    startTile("最近", icon: "clock.arrow.circlepath") {
                        ui.libraryFavoritesOnly = false
                        windows.openWindow(.library)
                        closeStartMenu()
                    }
                }
                HStack(spacing: 8) {
                    startTile("重置布局", icon: "rectangle.3.group") {
                        windows.resetLayout(for: desktopSize)
                        closeStartMenu()
                    }
                    startTile("使用说明", icon: "questionmark.circle") {
                        ui.showHelp = true
                        closeStartMenu()
                    }
                }
            }
            .padding(.trailing, 12)
            .padding(.bottom, 12)
            .frame(maxWidth: .infinity)
        }
        .frame(width: width, height: height)
        .background(pal.windowBG)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12)
            .stroke(pal.borderStrong, lineWidth: 1))
        .shadow(color: .black.opacity(0.45), radius: 18, y: 6)
    }

    private func railButton(_ icon: String, label: String,
                            active: Bool = false,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(active ? pal.accent : pal.secondary)
                .frame(width: 38, height: 38)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .help(label)
    }

    private func startWindowRow(_ kind: WindowKind) -> some View {
        let visible = windows.isVisible(kind)
        return Button {
            windows.openWindow(kind)
            closeStartMenu()
        } label: {
            HStack(spacing: 9) {
                Image(systemName: kind.icon)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(visible ? pal.accent : pal.secondary)
                    .frame(width: 22)
                Text(kind.title)
                    .font(.system(size: 14,
                                  weight: visible ? .semibold : .regular))
                    .foregroundStyle(pal.text)
                    .lineLimit(1)
                Spacer(minLength: 2)
                if visible {
                    Circle().fill(pal.accent).frame(width: 6, height: 6)
                }
            }
            .padding(.horizontal, 8).frame(height: 40)
            .background(visible ? pal.panelAlt : Color.clear,
                        in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func startTile(_ title: String, icon: String,
                           action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 7) {
                Image(systemName: icon)
                    .font(.system(size: 19, weight: .medium))
                    .foregroundStyle(pal.accent)
                Text(title)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(pal.text)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(pal.panelAlt,
                        in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10)
                .stroke(pal.border, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleButtonStyle())
    }

    private var statusTaskBar: some View {
        HStack(spacing: 4) {
            Button { toggleStartMenu() } label: {
                HStack(spacing: 6) {
                    Image(systemName: "square.grid.2x2.fill")
                        .font(.system(size: 15, weight: .semibold))
                    Text("开始").font(.system(size: 13, weight: .semibold))
                }
                .foregroundStyle(showStartMenu ? pal.onAccent : pal.accent)
                .padding(.horizontal, 12).frame(height: 38)
                .background(showStartMenu ? pal.playGreen : pal.panelAlt,
                            in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10)
                    .stroke(pal.border, lineWidth: 1))
                .contentShape(Rectangle())
            }
            .buttonStyle(PressScaleButtonStyle())
            .accessibilityLabel("开始菜单")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 3) {
                    ForEach(WindowKind.allCases) { kind in
                        taskbarButton(kind)
                    }
                }
            }
            Spacer(minLength: 4)
            statusText
            TimelineView(.periodic(from: .now, by: 20)) { context in
                Text(context.date, format: .dateTime.hour().minute())
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(pal.secondary)
            }
            .padding(.trailing, 8)
        }
        .padding(.horizontal, 6).frame(height: 48)
        .background(pal.chrome)
        .overlay(alignment: .top) {
            Rectangle().fill(pal.border).frame(height: 1)
        }
    }

    private var statusText: some View {
        HStack(spacing: 10) {
            HStack(spacing: 4) {
                Image(systemName: engine.parsed == nil ? "checkmark.circle"
                      : engine.isPlaying ? "play.fill" : "pause.fill")
                    .font(.system(size: 10))
                Text(engine.parsed == nil ? "就绪"
                     : engine.isPlaying ? "播放中" : "已暂停")
            }
            if let parsed = engine.parsed {
                Text("\(parsed.channels.count) 轨 · \(parsed.notes.count) 音符")
                Text(engine.soundMode == .noteBlock
                     ? "音符块" : "真实乐器 · \(soundFonts.selected.name)")
                    .lineLimit(1)
                Text(engine.loopMode.label)
                if engine.transpose != 0 {
                    Text("移调 \(engine.transpose > 0 ? "+" : "")\(engine.transpose)")
                }
            }
        }
        .font(.system(size: 11)).foregroundStyle(pal.secondary)
        .lineLimit(1)
    }

    private func taskbarButton(_ kind: WindowKind) -> some View {
        let state = windows.state(kind)
        let isFocused = windows.focused == kind && windows.isVisible(kind)
        return Button {
            windows.taskbarTap(kind)
        } label: {
            VStack(spacing: 2) {
                HStack(spacing: 3) {
                    Image(systemName: kind.icon)
                        .font(.system(size: 12))
                    Text(kind.title)
                        .font(.system(size: 11))
                        .lineLimit(1)
                }
                .foregroundStyle(isFocused ? pal.onAccent : pal.text)
                Rectangle()
                    .fill(state.open && !isFocused ? pal.accent : Color.clear)
                    .frame(width: 10, height: 2)
            }
            .padding(.horizontal, 12)
            .frame(height: 40)
            .background {
                // 选中底色滑动（v2.0.5）：绿色胶囊在按钮间滑移，
                // 不再逐个瞬时换色；减弱动态时直接落位
                Capsule().fill(pal.panelAlt)
                if isFocused {
                    Capsule().fill(pal.playGreen)
                        .matchedGeometryEffect(id: "taskbarSelection",
                                               in: taskbarNS)
                }
            }
            .contentShape(Rectangle())
            .animation(reduceMotion ? nil
                       : .spring(response: 0.35, dampingFraction: 0.85),
                       value: windows.focused)
        }
        .buttonStyle(PressScaleButtonStyle())
        .accessibilityLabel("\(kind.title)窗口")
        .help(kind.title)
    }
}

/// 桌面窗口区。只订阅 WindowManager，窗口状态（开/关/最小化/
/// 最大化/动画阶段）变化必然刷新。禁止 Equatable 隔离（见上）。
struct DesktopView: View {
    let isDark: Bool
    @Binding var desktopSize: CGSize
    @EnvironmentObject private var windows: WindowManager

    var body: some View {
        let pal = Palette(isDark: isDark)
        GeometryReader { geo in
            ZStack {
                LinearGradient(colors: [pal.desktopTop, pal.desktopBottom],
                               startPoint: .top, endPoint: .bottom)
                ForEach(WindowKind.allCases) { kind in
                    // 关闭/最小化动画播完前保持渲染（isRendered）
                    if windows.isRendered(kind) {
                        WindowChrome(kind: kind, desktopSize: geo.size,
                                     phase: windows.phase(kind))
                    }
                }
            }
            .clipped()
            .onAppear {
                desktopSize = geo.size
                windows.lastDesktopSize = geo.size
                if !windows.hasSavedLayout {
                    windows.resetLayout(for: geo.size)
                } else {
                    windows.finishLaunchEntrance()
                }
            }
            .onChange(of: geo.size) { _, newSize in
                desktopSize = newSize
                windows.lastDesktopSize = newSize
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
        case .roll: PianoRollView()
        case .score: ScoreView()
        case .mixer: MixerView()
        case .library: LibraryView()
        case .soundFont: SoundFontView()
        case .settings: SettingsView()
        case .workshop: WorkshopView()
        }
    }
}
