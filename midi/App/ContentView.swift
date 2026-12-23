import SwiftUI
import UniformTypeIdentifiers

/// 布局分工（v2.0.10 手机适配）：
/// - 手机竖屏（宽<700 且竖向）：单窗口全屏 + 顶部一排（标题+导入）
///   + 常驻走带 + 底部导航，不套桌面窗口隐喻；
/// - 平板/横屏：多窗口桌面（菜单条/桌面窗口区/状态+任务栏）。
/// 播放高频发布隔离：ContentView 本体不订阅 PlayerEngine，
/// 菜单/歌词/任务栏/导入都是独立叶子视图订阅，position 发布
/// 只重绘叶子，不再整屏重建（旧版卡顿主因）。
struct ContentView: View {
    @EnvironmentObject private var windows: WindowManager
    @EnvironmentObject private var ui: UIState
    @EnvironmentObject private var desktop: DesktopStore
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var desktopSize: CGSize = .zero
    @State private var showStartMenu = false
    @State private var isPhoneLayout = false

    private var pal: Palette { Palette(isDark: scheme == .dark) }

    var body: some View {
        GeometryReader { geo in
            let phone = geo.size.width < 700
                && geo.size.height > geo.size.width
            Group {
                if phone {
                    phoneLayout
                } else {
                    desktopLayout
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .onAppear { isPhoneLayout = phone }
            .onChange(of: phone) { _, isPhone in
                isPhoneLayout = isPhone
                // 切手机布局自动关开始菜单：菜单挂根 overlay，
                // 不关会残留盖在单窗布局上
                if isPhone { closeStartMenu() }
            }
        }
        // 背景铺满安全区外（状态栏/刘海/灵动岛/横屏左右/Home 条
        // 区域同色），内容仍在安全区内不被遮。旧版背景只到安全区
        // 边缘 + 状态栏无条件隐藏，深色下顶部露白、状态栏不自适应。
        .background {
            // 环境光背景（26.3.0 玻璃胶囊）：左上光晕晕染，
            // chrome 退后、玻璃卡片浮在光上。
            ZStack {
                RadialGradient(colors: [pal.desktopTop, pal.desktopBottom],
                               center: UnitPoint(x: 0.15, y: 0),
                               startRadius: 0, endRadius: 900)
                GridBackgroundView()
            }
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
            // 隐藏模块即关窗口本体（DesktopStore 靠回调解耦，
            // 不持有 WindowManager）
            desktop.onHideKind = { [weak windows] kind in
                windows?.close(kind)
            }
        }
        .onChange(of: scheme) { _, newScheme in
            InterfaceStyleSync.apply(isDark: newScheme == .dark)
        }
        .modifier(ImportBridge())
        .overlay {
            if showStartMenu { startMenuOverlay }
        }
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
                .padding(.bottom, 74) // 悬浮任务栏 66 + 间隔 8
                .allowsHitTesting(false)
                .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2),
                   value: ui.importStatus)
        .sheet(isPresented: $ui.showHelp) { HelpView() }
    }

    /// 平板/横屏：多窗口桌面
    private var desktopLayout: some View {
        VStack(spacing: 0) {
            MenuBarView(desktopSize: desktopSize)
            LyricBarView()
            // 桌面独立子视图。注意：绝不能给它加 .equatable()——
            // v0.2.6 实测 EquatableView 的 == 只比深浅时，SwiftUI 会
            // 连带跳过 DesktopView 内部 @EnvironmentObject(WindowManager)
            // 的发布，窗口开/关/最小化/最大化/动画阶段全部不刷新。
            DesktopView(isDark: scheme == .dark, desktopSize: $desktopSize)
            StatusTaskBarView(showStartMenu: $showStartMenu) {
                toggleStartMenu()
            }
        }
    }

    /// 手机竖屏：单窗口全屏 + 常驻走带 + 底部导航
    private var phoneLayout: some View {
        VStack(spacing: 0) {
            PhoneTopBarView()
            LyricBarView()
            WindowContentView(kind: ui.phoneTab, isDark: scheme == .dark)
                .id(ui.phoneTab)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background {
                    // 同桌面窗口毛玻璃：material 真模糊桌面网格层
                    // + 加实底色。网格只在桌面层画、被玻璃模糊压住，
                    // 不再在窗内叠一层清晰网格抢内容。
                    ZStack {
                        if let material = pal.blurMaterial(
                            blurPercent: desktop.config.blurPercent) {
                            Rectangle().fill(material)
                        }
                        pal.windowGlass(
                            blurPercent: desktop.config.blurPercent)
                        // 原生液态玻璃边缘层（同桌面窗口）
                        Color.clear.glassEffect(
                            .regular, in: Rectangle())
                    }
                }
                .transition(.opacity.combined(
                    with: .scale(scale: 0.985)))
                .animation(reduceMotion ? nil : .snappy(duration: 0.22),
                           value: ui.phoneTab)
            // 走带+底栏不被键盘顶起挤压内容：键盘盖住它们，
            // 搜索/输入区靠滚动避让（各页 scrollDismissesKeyboard）。
            VStack(spacing: 0) {
                Divider()
                TransportView()
                    .frame(height: 118)
                PhoneBottomNavView()
            }
            .ignoresSafeArea(.keyboard, edges: .bottom)
        }
    }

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
                    width: min(560, max(280, geo.size.width - 16)),
                    height: min(440, max(240, geo.size.height - 64)))
                    .padding(.leading, 12)
                    .padding(.bottom, 74) // 悬浮任务栏 66 + 间隔 8
                    .transition(reduceMotion ? .opacity
                                : .scale(scale: 0.96,
                                         anchor: .bottomLeading)
                                    .combined(with: .opacity)
                                    .combined(with: .move(edge: .bottom)))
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
                // 左栏只留关闭/帮助：曲库/音色/设置在中间
                // 窗口列表已有，旧版两处重复入口
                Spacer()
                railButton("questionmark.circle", label: "使用说明") {
                    ui.showHelp = true
                    closeStartMenu()
                }
            }
            .padding(.vertical, 10)
            .frame(width: 46)
            .background(pal.cardFill)
            Divider()
            // 中间窗口列表
            VStack(alignment: .leading, spacing: 4) {
                ModuleHeader(number: "01", title: "窗口", pal: pal)
                    .padding(.horizontal, 8).padding(.top, 10)
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 2) {
                        ForEach(Array(WindowKind.allCases.filter {
                            !desktop.isHidden($0)
                        }.enumerated()),
                                id: \.element.id) { index, kind in
                            startWindowRow(kind)
                                .moduleEntrance(index)
                        }
                    }
                }
            }
            .frame(width: listWidth)
            .padding(.horizontal, 6)
            // 右侧磁贴
            VStack(alignment: .leading, spacing: 8) {
                ModuleHeader(number: "02", title: "常用", pal: pal)
                    .padding(.top, 10)
                Button {
                    ui.requestImport(.midi)
                    closeStartMenu()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "square.and.arrow.down")
                            .font(.system(size: 20, weight: .semibold))
                        Text("导入 MIDI")
                            .font(.system(size: 17, weight: .semibold))
                            .keyText()
                    }
                    .foregroundStyle(pal.onAccent)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(pal.playGreen,
                                in: RoundedRectangle(cornerRadius: 14))
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressScaleButtonStyle())
                HStack(spacing: 8) {
                    startTile("收藏", icon: "star", entranceIndex: 1) {
                        ui.libraryFavoritesOnly = true
                        openFromStartMenu(.library)
                    }
                    startTile("最近", icon: "clock.arrow.circlepath", entranceIndex: 2) {
                        ui.libraryFavoritesOnly = false
                        openFromStartMenu(.library)
                    }
                }
                HStack(spacing: 8) {
                    startTile("重置布局", icon: "rectangle.3.group", entranceIndex: 3) {
                        windows.resetLayout(for: desktopSize)
                        closeStartMenu()
                    }
                    startTile("使用说明", icon: "questionmark.circle", entranceIndex: 4) {
                        ui.showHelp = true
                        closeStartMenu()
                    }
                }
                HStack(spacing: 8) {
                    startTile("MC工坊", icon: "cube.box", entranceIndex: 5) {
                        openFromStartMenu(.workshop)
                    }
                    startTile("导出记录", icon: "clock.arrow.circlepath", entranceIndex: 6) {
                        ui.workshopFocusRecords = true
                        openFromStartMenu(.workshop)
                    }
                }
            }
            .padding(.trailing, 12)
            .padding(.bottom, 12)
            .frame(maxWidth: .infinity)
        }
        .frame(width: width, height: height)
        .background {
            // 开始菜单玻璃背景：同窗口毛玻璃，material 档位与
            // 底色不透明度都跟随设置-外观-背景模糊（旧版写死
            // ultraThin + 40% 底，太透且 0% 档关不掉）
            ZStack {
                if let material = pal.blurMaterial(
                    blurPercent: desktop.config.blurPercent) {
                    Rectangle().fill(material)
                }
                pal.windowGlass(
                    blurPercent: desktop.config.blurPercent)
                // 原生液态玻璃边缘层（同窗口）
                Color.clear.glassEffect(
                    .regular,
                    in: RoundedRectangle(cornerRadius: 16))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16)
            .stroke(pal.borderStrong, lineWidth: 1))
        .shadow(color: .black.opacity(0.45), radius: 18, y: 6)
    }

    private func railButton(_ icon: String, label: String,
                            active: Bool = false,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(active ? pal.green : pal.secondary)
                .frame(width: 38, height: 38)
                .background(active ? pal.greenSoft : Color.clear,
                            in: RoundedRectangle(cornerRadius: 14))
                .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleButtonStyle())
        .accessibilityLabel(label)
        .help(label)
    }

    /// 开始菜单开窗统一入口：桌面开窗置顶；手机布局下同步
    /// 切 phoneTab（只 openWindow 在单窗布局看不到变化）；
    /// 被隐藏模块不打开不切页
    private func openFromStartMenu(_ kind: WindowKind) {
        if !desktop.isHidden(kind) {
            windows.openWindow(kind)
            if isPhoneLayout { ui.phoneTab = kind }
        }
        closeStartMenu()
    }

    private func startWindowRow(_ kind: WindowKind) -> some View {
        let visible = windows.isVisible(kind)
        return Button {
            openFromStartMenu(kind)
        } label: {
            HStack(spacing: 9) {
                Image(systemName: kind.icon)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(visible ? pal.green : pal.secondary)
                    .frame(width: 22)
                Text(kind.title)
                    .font(.system(size: 14,
                                  weight: visible ? .semibold : .regular))
                    .foregroundStyle(pal.text)
                    .lineLimit(1)
                Spacer(minLength: 2)
                if visible {
                    Circle().fill(pal.green).frame(width: 6, height: 6)
                }
            }
            .padding(.horizontal, 8).frame(height: 40)
            .background(visible ? pal.greenSoft : Color.clear,
                        in: RoundedRectangle(cornerRadius: 14))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func startTile(_ title: String, icon: String,
                           entranceIndex: Int = 0,
                           action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 7) {
                Image(systemName: icon)
                    .font(.system(size: 19, weight: .medium))
                    .foregroundStyle(pal.accent)
                Text(title)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(pal.text)
                    .keyText(minScale: 0.8)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(pal.panelAlt,
                        in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14)
                .stroke(pal.border, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleButtonStyle())
        .moduleEntrance(entranceIndex)
    }
}

/// 导入/错误/播放回调叶子：独立订阅 engine/library/soundFonts，
/// 播放 position 高频发布只重绘本修饰器（无可见内容），不拖整屏。
struct ImportBridge: ViewModifier {
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var engine: PlayerEngine
    @EnvironmentObject private var soundFonts: SoundFontStore
    @EnvironmentObject private var windows: WindowManager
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
                        windows.openWindow(.transport)
                    }
                    if !desktop.isHidden(.project) {
                        windows.openWindow(.project)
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

/// 桌面菜单条叶子：菜单胶囊横滚 + 日期（宽屏才显示）+ 导入/倍速。
/// 旧工具栏行与顶栏三键已去重移除：入口都在菜单/开始菜单/任务栏，
/// 窗口控制只留窗口标题栏一套。
struct MenuBarView: View {
    let desktopSize: CGSize
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var engine: PlayerEngine
    @EnvironmentObject private var soundFonts: SoundFontStore
    @EnvironmentObject private var windows: WindowManager
    @EnvironmentObject private var ui: UIState
    @EnvironmentObject private var desktop: DesktopStore
    @Environment(\.colorScheme) private var scheme
    @AppStorage("themeModeV3") private var themeModeRaw = ThemeMode.system.rawValue

    private var pal: Palette { Palette(isDark: scheme == .dark) }

    var body: some View {
        GeometryReader { geo in
            HStack(spacing: 8) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        fileMenu; editMenu; playMenu; trackMenu
                        soundMenu; viewMenu; helpMenu
                    }
                    .padding(.vertical, 6)
                }
                if geo.size.width >= 900 {
                    TimelineView(.everyMinute) { context in
                        Text(context.date.formatted(
                            .dateTime.month().day().weekday(.abbreviated)
                                .hour().minute()
                                .locale(Locale(identifier: "zh_CN"))))
                            .font(.system(size: 13, weight: .medium,
                                          design: .monospaced))
                            .foregroundStyle(pal.accent)
                            .lineLimit(1).fixedSize()
                    }
                }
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
                Button { engine.cycleSpeed() } label: {
                    Text(String(format: "%.2g×", engine.rate))
                        .font(.system(size: 13, weight: .semibold,
                                      design: .monospaced))
                        .foregroundStyle(pal.accent)
                        .padding(.horizontal, 12).frame(height: 34)
                        .background(pal.panelAlt, in: Capsule())
                        .overlay(Capsule().stroke(pal.border, lineWidth: 1))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("播放速度，点按切换")
            }
            .padding(.horizontal, 12)
            .frame(height: 46)
        }
        .frame(height: 46)
        .background(pal.chrome)
        .overlay(alignment: .bottom) {
            Rectangle().fill(pal.border).frame(height: 1)
        }
    }

    private func menuLabel(_ title: String, icon: String) -> some View {
        // 胶囊菜单（黑白灰页面语言）：高度不变。
        HStack(spacing: 5) {
            Image(systemName: icon).font(.system(size: 12, weight: .medium))
            Text(title).font(.system(size: 13, weight: .medium))
                .keyText()
        }
        .foregroundStyle(pal.accent)
            .padding(.horizontal, 12).frame(minHeight: 34)
            .background(pal.panelAlt, in: Capsule())
            .overlay(Capsule().stroke(pal.border, lineWidth: 1))
            .contentShape(Capsule())
    }

    private var fileMenu: some View {
        Menu {
            Button { ui.requestImport(.midi) } label: {
                Label("导入 MIDI（可多选）…",
                      systemImage: "square.and.arrow.down")
            }
            Button { ui.requestImport(.soundFont) } label: {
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
            .disabled(!windows.hasVisibleFocusedWindow)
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

    /// 音色菜单：与音色窗一键预设一致——音符盒 / 三套内置库 /
    /// 已导入库整曲换全局，单独指定轨不动，超上限拒绝保持原状态。
    private var soundMenu: some View {
        Menu {
            Button {
                engine.applyGlobalTimbre(PlayerEngine.noteBlockTimbreID,
                                        store: soundFonts)
            } label: {
                Label("音符盒",
                      systemImage: engine.globalTimbreID()
                          == PlayerEngine.noteBlockTimbreID
                          ? "checkmark" : "cube")
            }
            Divider()
            ForEach(soundFonts.builtinLibraryItems) { item in
                Button {
                    engine.applyGlobalTimbre(item.id, store: soundFonts)
                } label: {
                    Label(item.shortName,
                          systemImage: engine.globalTimbreID() == item.id
                              ? "checkmark" : "music.note")
                }
            }
            if !soundFonts.importedItems.isEmpty {
                Divider()
                ForEach(soundFonts.importedItems) { item in
                    Button {
                        engine.applyGlobalTimbre(item.id, store: soundFonts)
                    } label: {
                        Label(item.shortName,
                              systemImage: engine.globalTimbreID() == item.id
                                  ? "checkmark" : "music.note")
                    }
                }
            }
            Divider()
            Button { ui.requestImport(.soundFont) } label: {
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
            ForEach(WindowKind.allCases.filter {
                !desktop.isHidden($0)
            }) { kind in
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
            // focused 不可见时禁用，不凭空最大化打开没在看的窗
            .disabled(!windows.hasVisibleFocusedWindow)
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
                Label("关于 MC音乐工坊 \(AppInfo.version)", systemImage: "info.circle")
            }
        } label: { menuLabel("帮助", icon: "questionmark.circle") }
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
        .padding(.horizontal, 10)
        .frame(height: 26)
        // 审计：旧 accent 0.10 透底，歌词压在壁纸色块上
        // 对比不足；改 chrome 不透明底（同菜单栏层级）
        .background(pal.chrome)
    }
}

/// 状态+任务栏叶子：独立订阅 engine/windows。
struct StatusTaskBarView: View {
    @Binding var showStartMenu: Bool
    let onToggleStartMenu: () -> Void
    @EnvironmentObject private var engine: PlayerEngine
    @EnvironmentObject private var windows: WindowManager
    @EnvironmentObject private var ui: UIState
    @EnvironmentObject private var soundFonts: SoundFontStore
    @EnvironmentObject private var desktop: DesktopStore
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var taskbarNS
    private var pal: Palette { Palette(isDark: scheme == .dark) }

    var body: some View { statusTaskBar }

    private var statusTaskBar: some View {
        // 任务栏悬浮玻璃胶囊（26.4.0 同安卓）：四边留白
        // （左右 12 / 上 4 / 下 10）浮在桌面上，52 高胶囊 +
        // barGlass 玻璃底 + 顶部高光 + 投影，不再贴底直角条。
        GeometryReader { geo in
        HStack(spacing: 6) {
            Button { onToggleStartMenu() } label: {
                HStack(spacing: 6) {
                    Image(systemName: "square.grid.2x2.fill")
                        .font(.system(size: 15, weight: .semibold))
                    Text("开始").font(.system(size: 13, weight: .semibold))
                        .keyText()
                }
                .foregroundStyle(showStartMenu ? pal.onAccent : pal.accent)
                .padding(.horizontal, 12).frame(height: 38)
                .background(showStartMenu ? pal.playGreen : pal.glassFill,
                            in: Capsule())
                .overlay(Capsule().stroke(pal.border, lineWidth: 1))
                .contentShape(Rectangle())
            }
            .buttonStyle(PressScaleButtonStyle())
            .accessibilityLabel("开始菜单")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 3) {
                    // 与开始菜单/视图菜单同一可见性口径：
                    // 被隐藏模块不在任务栏出现
                    ForEach(WindowKind.allCases.filter {
                        !desktop.isHidden($0)
                    }) { kind in
                        taskbarButton(kind)
                    }
                }
            }
            Spacer(minLength: 4)
            if geo.size.width >= 900 { statusText }
            TimelineView(.periodic(from: .now, by: 20)) { context in
                Text(context.date, format: .dateTime.hour().minute())
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(pal.secondary)
            }
            .padding(.trailing, 4)
        }
        .padding(.horizontal, 8)
        .frame(height: 52)
        // 任务栏胶囊原生液态玻璃（glassEffect 折射边缘）+
        // material 跟随模糊设置（旧版写死 ultraThin，0% 档
        // 关不掉）：0% 无 material + chrome 实底，>0
        // barGlass 可读底等效 ≈83%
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
        .shadow(color: .black.opacity(0.25), radius: 16, y: 4)
        .padding(.horizontal, 12)
        .padding(.top, 4)
        .padding(.bottom, 10)
        }
        .frame(height: 66)
    }

    private var statusText: some View {
        HStack(spacing: 10) {
            HStack(spacing: 4) {
                Circle()
                    .fill(engine.isPlaying ? pal.green : pal.faint)
                    .frame(width: 6, height: 6)
                Image(systemName: engine.parsed == nil ? "checkmark.circle"
                      : engine.isPlaying ? "play.fill" : "pause.fill")
                    .font(.system(size: 10))
                Text(engine.parsed == nil ? "就绪"
                     : engine.isPlaying ? "播放中" : "已暂停")
            }
            if let parsed = engine.parsed {
                Text("\(parsed.channels.count) 轨 · \(parsed.notes.count) 音符")
                Text(soundFonts.timbreLabel(forID: engine.globalTimbreID())
                     + (engine.channelTimbres.isEmpty
                        ? ""
                        : " · \(engine.channelTimbres.count) 轨单独指定"))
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
                        .font(.system(size: 11,
                                      weight: isFocused
                                          ? .semibold : .regular))
                        .keyText(minScale: 0.8)
                }
                .foregroundStyle(pal.text)
                Rectangle()
                    .fill(state.open ? pal.green : Color.clear)
                    .frame(width: 10, height: 2)
            }
            .padding(.horizontal, 12)
            .frame(height: 40)
            .background {
                // 选中底色滑动（v2.0.5）：白色（浅色黑色）胶囊在按钮间滑移，
                // 不再逐个瞬时换色；减弱动态时直接落位
                Capsule().fill(pal.panelAlt)
                if isFocused {
                    Capsule().fill(pal.greenSoft)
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
        .padding(.horizontal, 12)
        .frame(minHeight: 52)
        .background(pal.chrome)
        .overlay(alignment: .bottom) {
            Rectangle().fill(pal.border).frame(height: 1)
        }
        .onChange(of: engine.currentSong?.id) { _, _ in
            // 在曲库点歌后自动切到音轨页看播放
            if ui.phoneTab == .library { ui.phoneTab = .project }
        }
    }
}

/// 手机底部导航：纯文字（选中近白/近黑、未选灰），单窗口切换。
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
        HStack(spacing: 2) {
            ForEach(tabs) { kind in
                let selected = ui.phoneTab == kind
                Button {
                    // 与页面切换同一事务/曲线，选中态与内容同步落位
                    withAnimation(reduceMotion ? nil
                                  : .snappy(duration: 0.22)) {
                        ui.phoneTab = kind
                    }
                } label: {
                    VStack(spacing: 3) {
                        Text(kind.title)
                            .font(.system(size: 13,
                                          weight: selected ? .bold : .regular))
                            .keyText(minScale: 0.75)
                            .foregroundStyle(selected ? pal.text : pal.faint)
                        Circle()
                            .fill(selected ? pal.green : Color.clear)
                            .frame(width: 5, height: 5)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: 46)
                    .background {
                        if selected {
                            Capsule().fill(pal.greenSoft)
                                .matchedGeometryEffect(
                                    id: "phoneNavSelection", in: navNS)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressScaleButtonStyle())
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(pal.chrome)
        .onChange(of: desktop.config.hiddenKinds) { _, _ in
            // 当前页模块被删除时回退首个未隐藏页（音轨也可能
            // 被删，设置永不隐藏兜底），不留空白页
            if desktop.isHidden(ui.phoneTab) {
                ui.phoneTab = [.project, .roll, .library, .settings]
                    .first { !desktop.isHidden($0) } ?? .settings
            }
        }
        .overlay(alignment: .top) {
            Rectangle().fill(pal.border).frame(height: 1)
        }
        .animation(reduceMotion ? nil : .snappy(duration: 0.22),
                   value: ui.phoneTab)
    }
}

/// 桌面窗口区。只订阅 WindowManager，窗口状态（开/关/最小化/
/// 最大化/动画阶段）变化必然刷新。禁止 Equatable 隔离（见上）。
struct DesktopView: View {
    let isDark: Bool
    @Binding var desktopSize: CGSize
    @EnvironmentObject private var windows: WindowManager
    @EnvironmentObject private var desktop: DesktopStore

    var body: some View {
        let pal = Palette(isDark: isDark)
        GeometryReader { geo in
            ZStack {
                // 极低 alpha 染色只加纵深：旧版不透明渐变整层
                // 盖住根层莫奈网格壁纸，窗口 material 只能模糊
                // 平色渐变=「模糊不生效」根因，被盖的网格动画
                // 还白烧一层全屏渲染。染色后网格透出，窗口/
                // 小部件玻璃真模糊它。
                LinearGradient(
                    colors: [pal.desktopTop.opacity(0.15),
                             pal.desktopBottom.opacity(0.15)],
                    startPoint: .top, endPoint: .bottom)
                    .allowsHitTesting(false)
                // 桌面图标 + 小部件层（26.3.7，窗口之下）
                DesktopLayerView(size: geo.size)
                ForEach(WindowKind.allCases) { kind in
                    // 关闭/最小化动画播完前保持渲染（isRendered）；
                    // 被隐藏模块不渲染本体（关闭动画期间除外，
                    // 播完 Direct Exit 再消失），与菜单/任务栏一致
                    if windows.isRendered(kind),
                       !desktop.isHidden(kind)
                           || windows.phase(kind) == .closing {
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
