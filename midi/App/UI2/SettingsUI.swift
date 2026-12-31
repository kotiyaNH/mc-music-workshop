import SwiftUI
import ExpressiveUI
import UniformTypeIdentifiers

// MARK: - UI2 设置 Sheet + 引导页（全重写路4）
// 双态玻璃 Sheet（浅真浅底/深 OLED），右上主色圆形 ✓ 关闭：
// 外观 / 播放 / 语法 / 模块 / 曲库文件 / 关于 / 诊断。
// 每行真实接线（主题、模糊、动画、循环、倍速、移调、音量、
// 歌词、睡眠、语法、模块隐藏、重命名、回收站、同步包、
// 日志查看/导出/清空），无摆设行。玻璃一屏一层：分组卡用
// 分组卡 card 实色+glassStroke 细描边，文字走 ink 双态保对比；
// 外观区含风格双卡/莫奈套装/自定义色/封面灰度，写 UI2ThemeStore。

/// 设置页模块清单（rawValue/标题/图标与 WindowKind 一致）。
/// 隐藏/模糊/动画一律读写 DesktopStore.shared（壳层同一
/// 数据源）：曾本地 AppStorage 双写 desktopConfigV1，
/// Shell 内存态不刷新，改了不生效且会被反覆盖。
private enum SettingsModuleKind: String, CaseIterable, Identifiable {
    case transport, project, roll, score, mixer, library
    case soundFont, settings, workshop
    var id: String { rawValue }
    var title: String {
        switch self {
        case .transport: return "走带"
        case .project: return "音轨"
        case .roll: return "钢琴卷帘"
        case .score: return "五线谱"
        case .mixer: return "混音台"
        case .library: return "曲库"
        case .soundFont: return "音色"
        case .settings: return "设置"
        case .workshop: return "MC 工坊"
        }
    }
    var icon: String {
        switch self {
        case .transport: return "play.rectangle"
        case .project: return "square.stack.3d.up"
        case .roll: return "pianokeys"
        case .score: return "music.note.list"
        case .mixer: return "slider.vertical.3"
        case .library: return "folder"
        case .soundFont: return "waveform"
        case .settings: return "gearshape"
        case .workshop: return "cube.box"
        }
    }
}

/// B2：设置页全部呈现合并单枚举（旧版 1 alert +
/// 4 confirmationDialog + 3 sheet 共 8 个修饰符挂
/// 同一视图，SwiftUI 同视图多呈现互吞、有的点了
/// 没反应）。现单 @State 互斥驱动 3 个修饰符
/// （alert / confirmationDialog / sheet 各一），
/// 任一时刻至多一种呈现，不存在互吞。
private enum SettingsPresentation: Identifiable {
    case rename(CoreTrack)
    case delete(CoreTrack)
    case emptyTrash
    case clearRecords
    case clearLogs
    case clearStorage
    case help
    case onboardingReplay
    case shareSync(URL)
    case shareLog(URL)

    var id: String {
        switch self {
        case .rename(let t): return "rename-\(t.id)"
        case .delete(let t): return "delete-\(t.id)"
        case .emptyTrash: return "emptyTrash"
        case .clearRecords: return "clearRecords"
        case .clearLogs: return "clearLogs"
        case .clearStorage: return "clearStorage"
        case .help: return "help"
        case .onboardingReplay: return "onboardingReplay"
        case .shareSync(let u): return "shareSync-\(u.path)"
        case .shareLog(let u): return "shareLog-\(u.path)"
        }
    }
    var isSheet: Bool {
        switch self {
        case .help, .onboardingReplay, .shareSync,
             .shareLog: return true
        default: return false
        }
    }
    var isDialog: Bool {
        switch self {
        case .delete, .emptyTrash, .clearRecords,
             .clearLogs, .clearStorage: return true
        default: return false
        }
    }
}

/// 设置 Sheet 入口锚点：中控台「回收站与同步 /
/// 设置 / 诊断日志」三入口旧版都打开同一页顶部，
/// 点回收站/日志看到的是设置。现按锚点滚动到
/// 对应分组，诊断锚点自动展开日志。
enum UI2SettingsAnchor {
    case top, trashSync, diagnostics, help

    var title: String {
        switch self {
        case .top: return "设置"
        case .trashSync: return "回收站与同步"
        case .diagnostics: return "诊断日志"
        case .help: return "使用说明"
        }
    }
    var scrollID: String? {
        switch self {
        case .top: return nil
        case .trashSync: return "settings-trash-sync"
        case .diagnostics: return "settings-diagnostics"
        case .help: return "settings-about"
        }
    }
}

struct UI2SettingsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var library: CoreLibrary
    @EnvironmentObject private var engine: CorePlayer
    @ObservedObject private var catalog = CoreSoundFontCatalog.shared
    @ObservedObject private var workshop = WCWorkshopSession.shared
    @ObservedObject private var themeStore = UI2ThemeStore.shared
    @AppStorage("themeModeV3") private var themeModeRaw =
        ThemeMode.system.rawValue
    @ObservedObject private var desktop = DesktopStore.shared
    /// 窗口模糊仅壁纸时生效：无壁纸禁用滑杆
    @ObservedObject private var wallpaper =
        UI2WallpaperStore.shared
    /// 显示歌词（同旧键，播放页读同一 AppStorage）
    @AppStorage("showLyrics") private var showLyrics = true
    /// 主音量拖动预览：松手才提交（真实乐器重建防逐帧）。
    @State private var previewMasterVolume: Float?

    private func isModuleHidden(_ kind: SettingsModuleKind) -> Bool {
        desktop.config.hiddenKinds.contains(kind.rawValue)
    }

    private func setModuleHidden(_ kind: SettingsModuleKind,
                                 hidden: Bool) {
        guard kind != .settings,
              let windowKind = WindowKind(rawValue: kind.rawValue)
        else { return }
        desktop.setHidden(windowKind, hidden: hidden)
    }

    /// 父级导航回调（打开工坊/音色页/说明）；未传时用内建
    /// 说明 Sheet 与音色分组兜底，按钮永不落空。
    var onOpenWorkshop: (() -> Void)? = nil
    var onOpenSoundFont: (() -> Void)? = nil
    var onOpenHelp: (() -> Void)? = nil
    /// 入口锚点（回收站/诊断直达对应分组）。
    var anchor: UI2SettingsAnchor = .top

    /// B2 单枚举呈现（见 SettingsPresentation）。
    @State private var presentation: SettingsPresentation?
    @State private var renameText = ""
    @State private var statusText: String?
    @State private var trashTick = 0
    @State private var showLogs = false
    @State private var logTick = 0
    @State private var syncStatus = ""
    @State private var storageItems: [StorageItem] = []
    @State private var storageSelected: Set<StorageCategory> =
        Set(StorageCategory.allCases.filter(\.defaultSelected))
    @State private var storageBusy = false
    @Environment(\.accessibilityReduceMotion)
    private var reduceMotion
    @Environment(\.verticalSizeClass)
    private var verticalSizeClass
    @Environment(\.ui2PhoneForm) private var phoneForm

    /// iPhone 横屏紧凑：分组双列、标题栏收窄；
    /// 竖屏单列原样零变化。
    private var isLandscape: Bool {
        UI2Landscape.isCompact(verticalSizeClass)
    }

    private var trashFiles: [URL] {
        _ = trashTick
        return library.trashTracks
    }

    var body: some View {
        // 原生栏结构：标题+关闭钮走 safeAreaBar，
        // 设置内容滑到栏下渐变模糊，不再标题随滚
        // + 关闭钮悬浮压内容、边缘 mask 切黑带。
        ScrollViewReader { proxy in
        ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading,
                       // 手机模块组卡间 16；平板原档
                       // 设置层级：组间手机/横屏 16、
                       // 平板竖屏 24（4 倍数体系）
                       spacing: phoneForm || isLandscape
                           ? DesignTokens.gap
                           : DesignTokens.sectionGap) {
                    if let statusText {
                        Text(statusText)
                            .scaledFont(size: 13, weight: .medium, relativeTo: .subheadline)
                            // 错误文案不恒绿装成功（夜审 P2）
                            .foregroundStyle(
                                statusText.contains("失败")
                                || statusText.contains("不能为空")
                                || statusText.contains("未接线")
                                || statusText.contains("错误")
                                ? DesignTokens.danger
                                : DesignTokens.success)
                    }
                    if isLandscape, !phoneForm {
                        // 横屏双列分组（平板）：手动分列（网格按行
                        // 等高会留大片空洞），宽换高少滚动
                        HStack(alignment: .top, spacing: 16) {
                            VStack(alignment: .leading,
                                   spacing: 16) {
                                appearanceGroup
                                syntaxGroup
                                aboutGroup
                                    .id("settings-about")
                            }
                            .frame(maxWidth: .infinity,
                                   alignment: .leading)
                            VStack(alignment: .leading,
                                   spacing: 16) {
                                playbackGroup
                                modulesGroup
                                libraryGroup
                                storageGroup
                                diagnosticsGroup
                                    .id("settings-diagnostics")
                            }
                            .frame(maxWidth: .infinity,
                                   alignment: .leading)
                        }
                    } else {
                        settingsGroups
                    }
                }
                .padding(.horizontal, DesignTokens.margin)
                .padding(.top, 8)
                // Sheet 容器已避让安全区，使用正边距防止内容压 Home 指示条
                .padding(.bottom, 24)
                .frame(maxWidth: isLandscape ? 980 : 680,
                       alignment: .leading)
                .frame(maxWidth: .infinity)
                .animation(UI2Motion.resolve(
                    reduceMotion: reduceMotion,
                    .easeInOut(duration: 0.3)),
                    value: isLandscape)
            }
            .scrollEdgeEffectStyle(.soft,
                                   for: [.top, .bottom])
            .scrollDismissesKeyboard(.interactively)
        .task {
            // 锚点直达：等 Sheet 呈现+分组布局后滚动；
            // 诊断入口先展开日志再滚，落点即日志区。
            guard let scrollID = anchor.scrollID else { return }
            if anchor == .diagnostics, !showLogs {
                withAnimation(UI2Motion.resolve(
                    reduceMotion: reduceMotion,
                    UI2Motion.popCurve)) {
                    showLogs = true
                }
                AppLog.action("查看诊断日志")
                logTick += 1
            }
            try? await Task.sleep(for: .milliseconds(380))
            guard !Task.isCancelled else { return }
            withAnimation(UI2Motion.resolve(
                reduceMotion: reduceMotion,
                .easeInOut(duration: 0.35))) {
                proxy.scrollTo(scrollID, anchor: .top)
            }
            // 帮助锚点直达说明 Sheet，不让用户
            // 再在关于区找「使用说明」行。
            if anchor == .help {
                presentation = .help
            }
        }
        }
        .overlay(alignment: .top) {
            GradientBlurScrim(
                edge: .top,
                height: isLandscape ? 100 : 140,
                strength: 0.85)
                .ignoresSafeArea(.container, edges: .top)
                .allowsHitTesting(false)
        }
        .overlay(alignment: .bottom) {
            GradientBlurScrim(
                edge: .bottom,
                height: isLandscape ? 80 : 112,
                strength: 0.8)
                .ignoresSafeArea(.container,
                                 edges: .bottom)
                .allowsHitTesting(false)
        }
        .safeAreaBar(edge: .top, spacing: 0) {
            // 悬浮顶栏（首页口径）：中间纯标题文字
            // （无胶囊底）、右玻璃圆钮，无整宽实底、
            // 无分割线，内容从栏下色雾透出。
            ZStack {
                FloatingTopTitle(
                    title: anchor.title,
                    landscape: isLandscape)
                HStack {
                    Color.clear
                        .frame(width: DesignTokens.scaled(
                            DesignTokens.roundButtonSize,
                            landscape: isLandscape),
                               height: 1)
                    Spacer(minLength: 0)
                    Button {
                        dismiss()
                    } label: {
                        // 完成钮视觉 44 与标题 17 同档，
                        // 不再 56 白圆压屏（27.8.37）；
                        // 命中仍 44 达标
                        NativeCircleLabel(
                            systemImage: "checkmark",
                            diameter: isLandscape ? 40 : 44,
                            iconSize: 17,
                            filled: true)
                    }
                    .buttonStyle(PressScaleButtonStyle())
                    .accessibilityLabel("完成并关闭设置")
                }
            }
            .frame(height: DesignTokens.scaled(
                DesignTokens.capsulePrimaryHeight,
                landscape: isLandscape))
            .padding(.horizontal, DesignTokens.margin)
            .padding(.top, DesignTokens.topBarInset)
            .padding(.bottom, 8)
            .frame(maxWidth: isLandscape ? 980 : 680)
            .frame(maxWidth: .infinity)
        }
        .background(DesignTokens.canvas)
        // D7：重命名输入框键盘上方「完成」条
        .keyboardDoneBar()
        .tint(themeStore.accentColor)
        // B2：单枚举互斥驱动——alert（重命名）/
        // confirmationDialog（四种确认共用一个）/
        // sheet（说明/同步包分享/日志分享共用一个），
        // 不再 8 个呈现修饰符同视图互吞。
        .alert("重命名曲目", isPresented: Binding(
            get: {
                if case .rename = presentation { return true }
                return false
            },
            set: { if !$0 { presentation = nil } })) {
            TextField("新名称", text: $renameText)
            Button("取消", role: .cancel) {
                presentation = nil
            }
            Button("保存") {
                if case .rename(let track) = presentation {
                    if renameText.trimmingCharacters(
                        in: .whitespaces).isEmpty {
                        statusText = "名称不能为空，未改动"
                    } else {
                        let wasCurrent =
                            engine.isCurrent(track)
                        let position = engine.position
                        // 准备中（解析/SF2 加载）已登记
                        // 的起播意图也算，同曲目菜单口径
                        let playing = engine.wantsPlayback
                        if let renamed = library.renameFile(
                            track: track, newTitle: renameText) {
                            if wasCurrent,
                               renamed.id != track.id {
                                // 保留播放位置，改名不重播
                                engine.load(
                                    track: renamed,
                                    autoplay: playing,
                                    startAt: position)
                            }
                            statusText = renamed.id != track.id
                                ? "已重命名为「"
                                    + library.displayTitle(
                                        for: renamed) + "」"
                                : "名称未改动"
                        } else {
                            statusText =
                                "重命名失败，文件保留原名"
                        }
                    }
                }
                presentation = nil
            }
        }
        .confirmationDialog(
            dialogTitle,
            isPresented: Binding(
                get: { presentation?.isDialog == true },
                set: { if !$0 { presentation = nil } }),
            titleVisibility: .visible) {
            dialogActions
        } message: {
            Text(dialogMessage)
        }
        .sheet(item: Binding(
            get: {
                presentation?.isSheet == true
                    ? presentation : nil
            },
            set: { if $0 == nil { presentation = nil } })
        ) { item in
            switch item {
            case .help:
                helpSheet.gradientBlurAppear()
            case .onboardingReplay:
                // 设置手动重播：关页回设置，
                // 不落盘不重置业务状态
                UI2OnboardingScreen(onFinish: {
                    presentation = nil
                })
                .gradientBlurAppear()
            case .shareSync(let url), .shareLog(let url):
                ShareSheet(items: [url])
            default:
                EmptyView()
            }
        }
        .onAppear {
            AppLog.install()
            catalog.reload()
            PlaybackSettingsPersistence.shared.attach(engine)
        }
        .onDisappear {
            // 拖动中关设置：预览音量也要落点
            if let previewMasterVolume {
                engine.setMasterVolume(previewMasterVolume)
                self.previewMasterVolume = nil
            }
        }
    }

    // MARK: B2 单枚举确认框（标题/动作/说明按 case 分发）

    private var dialogTitle: String {
        switch presentation {
        case .delete: return "移入回收站？"
        case .emptyTrash: return "清空回收站？"
        case .clearRecords: return "清空导出记录？"
        case .clearLogs: return "清空诊断日志？"
        case .clearStorage: return "清理所选缓存？"
        default: return ""
        }
    }

    private var dialogMessage: String {
        switch presentation {
        case .delete(let track):
            return "「\(library.displayTitle(for: track))」将移入"
                + "回收站，可恢复或清空。"
        case .emptyTrash:
            return "回收站里 \(trashFiles.count) 首曲目将被真删，"
                + "不可恢复。"
        case .clearRecords:
            return "只清记录列表，已导出的文件不受影响。"
        case .clearLogs:
            return "内存与落盘日志都会删除，不可恢复。"
        case .clearStorage:
            let names = storageItems.filter {
                storageSelected.contains($0.category)
            }.map { $0.category.title }.joined(separator: "、")
            return "将清理：\(names)，可释放约 "
                + ByteCountFormatter.string(
                    fromByteCount: storageSelectedBytes,
                    countStyle: .file)
                + "。曲库歌曲、用户存档、自定义封面、"
                + "导入的音色不会删除。"
        default:
            return ""
        }
    }

    @ViewBuilder
    private var dialogActions: some View {
        switch presentation {
        case .delete(let track):
            Button("移入回收站", role: .destructive) {
                let title = library.displayTitle(for: track)
                library.delete(track: track)
                trashTick += 1
                if library.tracks.contains(
                    where: { $0.id == track.id }) {
                    statusText = "删除「\(title)」失败，"
                        + "文件保留在曲库"
                } else {
                    engine.removeFromQueue(trackID: track.id)
                    statusText = "已移入回收站，"
                        + "可在曲库文件里恢复"
                }
                presentation = nil
            }
            Button("取消", role: .cancel) {
                presentation = nil
            }
        case .emptyTrash:
            Button("清空", role: .destructive) {
                let before = trashFiles.count
                let removed = library.emptyTrash()
                trashTick += 1
                statusText = removed >= before
                    ? "回收站已清空（\(removed) 首）"
                    : "已删 \(removed) 首，"
                        + "还有 \(before - removed) 首没删掉"
                presentation = nil
            }
            Button("取消", role: .cancel) {
                presentation = nil
            }
        case .clearRecords:
            Button("清空", role: .destructive) {
                workshop.clearExportRecords()
                statusText = "导出记录已清空"
                presentation = nil
            }
            Button("取消", role: .cancel) {
                presentation = nil
            }
        case .clearStorage:
            Button("清理", role: .destructive) {
                let selected = storageSelected
                presentation = nil
                storageBusy = true
                Task {
                    let freed = await Task.detached(
                        priority: .utility) {
                        StorageManager.clear(selected)
                    }.value
                    if selected.contains(.exportRecords) {
                        workshop.clearExportRecords()
                    }
                    if selected.contains(.downloadedSoundFonts) {
                        catalog.reload()
                    }
                    if selected.contains(.logs) { logTick += 1 }
                    storageItems = await Task.detached(
                        priority: .utility) {
                        StorageManager.scan()
                    }.value
                    storageBusy = false
                    statusText = "已清理，释放 "
                        + ByteCountFormatter.string(
                            fromByteCount: freed,
                            countStyle: .file)
                }
            }
            Button("取消", role: .cancel) {
                presentation = nil
            }
        case .clearLogs:
            Button("清空", role: .destructive) {
                AppLog.clear()
                AppLog.action("日志已清空")
                logTick += 1
                statusText = "日志已清空"
                presentation = nil
            }
            Button("取消", role: .cancel) {
                presentation = nil
            }
        default:
            Button("取消", role: .cancel) {
                presentation = nil
            }
        }
    }

    /// 全部分组（竖屏单列 / 横屏双列共用同一份，
    /// 锚点 id 只挂诊断组一份）
    @ViewBuilder
    private var settingsGroups: some View {
        appearanceGroup
        playbackGroup
        syntaxGroup
        modulesGroup
        libraryGroup
        storageGroup
        aboutGroup
            .id("settings-about")
        diagnosticsGroup
            .id("settings-diagnostics")
    }

    // MARK: 分组卡骨架

    @ViewBuilder
    private func group<Content: View>(
        _ title: String, icon: String, color: Color,
        @ViewBuilder content: @escaping () -> Content
    ) -> some View {
        if phoneForm {
            // 手机模块卡：头一行（图标+标题）在卡内，
            // 内容区内距 16、行间 16、头与内容 8
            PhoneModule(title: title) {
                VStack(alignment: .leading,
                       spacing: DesignTokens.gap) {
                    content()
                }
            }
        } else {
        VStack(alignment: .leading,
               spacing: DesignTokens.titleGap) {
            // 分组标题 17 粗（与手机模块头同档，
            // 高于行标题 15），图标强调色点缀
            HStack(spacing: DesignTokens.titleGap) {
                Image(systemName: icon)
                    .foregroundStyle(DesignTokens.accent)
                Text(title)
                    .foregroundStyle(DesignTokens.ink)
            }
            .scaledFont(size: 17, weight: .bold, relativeTo: .headline)
            VStack(alignment: .leading,
                   spacing: DesignTokens.gap) {
                content()
            }
            .padding(DesignTokens.gap)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(DesignTokens.card,
                        in: RoundedRectangle(
                            cornerRadius: DesignTokens.cardRadius,
                            style: .continuous))
            .overlay(RoundedRectangle(
                cornerRadius: DesignTokens.cardRadius,
                style: .continuous)
                .stroke(DesignTokens.glassStroke, lineWidth: DesignTokens.glassStrokeWidth))
        }
        }
    }

    private func toggleRow(_ title: String,
                           subtitle: String? = nil,
                           isOn: Binding<Bool>) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .scaledFont(size: 15, weight: .medium, relativeTo: .body)
                    .foregroundStyle(DesignTokens.ink)
                if let subtitle {
                    Text(subtitle)
                        .scaledFont(size: 12, weight: .regular, relativeTo: .footnote)
                        .foregroundStyle(DesignTokens.inkSecondary)
                }
            }
            Spacer()
            Toggle(title, isOn: isOn)
                .labelsHidden()
                .tint(DesignTokens.accent)
        }
    }

    private func actionRow(_ title: String, icon: String,
                           destructive: Bool = false,
                           action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .semibold))
                    .frame(width: 24)
                Text(title)
                    .scaledFont(size: 15, weight: .medium, relativeTo: .body)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(DesignTokens.inkTertiary)
            }
            .foregroundStyle(destructive
                             ? DesignTokens.danger : DesignTokens.ink)
            .contentShape(Rectangle())
            // 文字行视觉约 20 高，命中扩到 44
            .expandedTouchTarget(vertical: 12)
        }
        .buttonStyle(PressScaleButtonStyle())
    }

    @ViewBuilder
    private func chipRow<T: Hashable>(
        options: [(T, String)], selection: Binding<T>
    ) -> some View {
        if themeStore.isExpressive {
            ScrollView(.horizontal,
                       showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(options, id: \.0) {
                        option in
                        ExpressiveFilterChip(
                            LocalizedStringKey(option.1),
                            selectedSystemImage:
                                "checkmark",
                            isSelected: Binding(
                                get: {
                                    selection.wrappedValue
                                        == option.0
                                },
                                set: { isOn in
                                    if isOn {
                                        selection
                                            .wrappedValue =
                                            option.0
                                    }
                                }),
                            shapes: .morphing)
                    }
                }
                .frame(height: 48)
            }
            .scrollEdgeGradientBlur(
                axis: .horizontal,
                leading: 24, trailing: 24)
        } else {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(options, id: \.0) { option in
                    Button {
                        selection.wrappedValue = option.0
                    } label: {
                        Text(option.1)
                            .scaledFont(size: 13, weight: .semibold, relativeTo: .subheadline)
                            .foregroundStyle(
                                selection.wrappedValue == option.0
                                    ? DesignTokens.primaryInk : DesignTokens.ink)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 8)
                            .liquidGlassButton(in: Capsule(), tint: selection.wrappedValue == option.0 ? DesignTokens.primaryFill : DesignTokens.cardStrong)
                            .contentShape(Capsule())
                            // 视觉约 35 高，命中扩到 44
                            .expandedTouchTarget(vertical: 5)
                    }
                    .buttonStyle(PressScaleButtonStyle())
                    .accessibilityAddTraits(
                        selection.wrappedValue == option.0
                            ? .isSelected : [])
                }
            }
            .frame(height: 44)
        }
        .scrollEdgeGradientBlur(axis: .horizontal, leading: 24, trailing: 24)
        }
    }

    /// 等宽分段（主题模式三档）：同宽同高同胶囊轨，
    /// 不再 chip 按字宽不等宽 + 横滚雾黑带
    /// （27.8.37 按钮不协调根源）。
    @ViewBuilder
    private func segmentedRow<T: Hashable>(
        options: [(T, String)], selection: Binding<T>
    ) -> some View {
        if themeStore.isExpressive {
            GlassSegmented(
                options: options.map {
                    (value: $0.0, title: $0.1)
                },
                selection: selection)
        } else {
        HStack(spacing: 4) {
            ForEach(options, id: \.0) { option in
                Button {
                    selection.wrappedValue = option.0
                } label: {
                    Text(option.1)
                        .scaledFont(size: 13, weight: .semibold, relativeTo: .subheadline)
                        .foregroundStyle(
                            selection.wrappedValue == option.0
                                ? DesignTokens.primaryInk
                                : DesignTokens.ink)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity,
                               minHeight: 36)
                        // 只选中段画胶囊滑块；未选中
                        // 透明靠外层轨，旧版每段一层
                        // 玻璃胶囊套外层轨成套娃
                        // （跟随系统/浅色/深色截图）。
                        .background {
                            if selection.wrappedValue
                                == option.0 {
                                Color.clear
                                    .liquidGlassButton(
                                        in: Capsule(),
                                        tint: DesignTokens
                                            .primaryFill)
                            }
                        }
                        .contentShape(Capsule())
                        // 段视觉高 36 不变，命中上下
                        // 各扩 4 到 44（正好吃满外层
                        // 轨 padding 4，不越轨抢邻段）
                        .expandedTouchTarget(vertical: 4)
                }
                .buttonStyle(PressScaleButtonStyle())
                .accessibilityAddTraits(
                    selection.wrappedValue == option.0
                        ? .isSelected : [])
            }
        }
        .padding(4)
        .background(DesignTokens.cardStrong,
                    in: Capsule())
        }
    }

    // MARK: 外观

    private var appearanceGroup: some View {
        group("外观", icon: "paintpalette",
              color: DesignTokens.themed(hex: 0xC026D3)) {
            segmentedRow(options: ThemeMode.allCases.map {
                ($0.rawValue, $0.label)
            }, selection: $themeModeRaw)
            // 主题风格双卡（预览色块可视化选择）
            HStack(spacing: 16) {
                styleCard(.monet)
                styleCard(.mono)
                styleCard(.expressive)
            }
            // 莫奈套装 + 自定义色（单色时禁用并注明）：
            // 点选整套生效（强调/次强调/底色倾向），
            // 自定义按种子色相整套派生中性值。
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("外观套装")
                        .scaledFont(size: 15, weight: .medium, relativeTo: .body)
                        .foregroundStyle(DesignTokens.ink)
                    Spacer()
                    if themeStore.accentID
                        != MonetSuite.fallback.id {
                        Button("恢复默认") {
                            themeStore.resetAccent()
                        }
                        .scaledFont(size: 13, weight: .medium, relativeTo: .subheadline)
                        .foregroundStyle(DesignTokens.accent)
                        .frame(minHeight: 44)
                    }
                }
                LazyVGrid(columns: [
                    GridItem(.flexible(), spacing: 16),
                    GridItem(.flexible(), spacing: 16),
                ], spacing: 16) {
                    ForEach(MonetSuite.all) { suite in
                        suiteCard(suite)
                    }
                }
                customColorRow
                if themeStore.isMono {
                    Text("单色下不可换，切回莫奈彩色后可用。")
                        .scaledFont(size: 12, weight: .regular, relativeTo: .footnote)
                        .foregroundStyle(DesignTokens.inkSecondary)
                }
            }
            .opacity(themeStore.isMono ? 0.45 : 1)
            .disabled(themeStore.isMono)
            // 封面恒保留彩色，不设灰度开关
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("窗口模糊")
                        .scaledFont(size: 15, weight: .medium, relativeTo: .body)
                        .foregroundStyle(DesignTokens.ink)
                    Spacer()
                    Text("\(Int(desktop.config.blurPercent.rounded()))%")
                        .scaledFont(size: 13, weight: .regular, design: .monospaced, relativeTo: .subheadline)
                        .foregroundStyle(DesignTokens.inkSecondary)
                }
                AdaptiveSlider(value: Binding(
                    get: { desktop.config.blurPercent },
                    set: {
                        desktop.setBlurPercent(
                            $0, persist: false)
                    }),
                       in: 0...100, step: 1,
                       onEditingChanged: { editing in
                           if !editing {
                               desktop.setBlurPercent(
                                   desktop.config
                                       .blurPercent)
                           }
                       })
                    .tint(DesignTokens.accent)
                    .accessibilityLabel("窗口模糊")
                    .disabled(!wallpaper.hasImage)
                Text(wallpaper.hasImage
                     ? "0% 关闭，默认 25%"
                     : "设置壁纸后生效，无壁纸时不叠模糊层")
                    .scaledFont(size: 12, weight: .regular, relativeTo: .footnote)
                    .foregroundStyle(DesignTokens.inkSecondary)
            }
            .opacity(wallpaper.hasImage ? 1 : 0.55)
            // 桌面壁纸（相册选图/模糊/压暗/恢复默认，
            // 实现见 UI2Wallpaper.swift）
            UI2WallpaperSettingsSection()
            toggleRow("优雅动画",
                      isOn: Binding(
                        get: { desktop.config.elegantMotion },
                        set: { desktop.setElegantMotion($0) }))
        }
    }

    /// 主题风格预览卡：莫奈 = 强调色块，单色 = 灰阶块；
    /// 选中描边走 accent（单色时即 ink）+ 右上对勾。
    private func styleCard(_ style: UI2ThemeStyle) -> some View {
        let selected = themeStore.style == style
        let swatches: [Color] = style == .mono
            ? [DesignTokens.ink, DesignTokens.inkSecondary,
               DesignTokens.inkTertiary, DesignTokens.cardStrong]
            : [themeStore.accentColor,
               themeStore.secondaryColor]
                + MonetSuite.all.prefix(2).map(\.color)
        return Button {
            themeStore.style = style
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    ForEach(swatches, id: \.self) { color in
                        // 色块与套装卡同档 24（27.8.37
                        // 统一，旧 16/28 两套不协调）
                        RoundedRectangle(
                            cornerRadius: 7,
                            style: .continuous)
                            .fill(color)
                            .frame(width: 24, height: 24)
                            .overlay(RoundedRectangle(
                                cornerRadius: 7,
                                style: .continuous)
                                .stroke(
                                    DesignTokens.glassStroke,
                                    lineWidth:
                                        DesignTokens.glassStrokeWidth))
                    }
                    Spacer(minLength: 0)
                    if selected {
                        Image(systemName: "checkmark")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(
                                DesignTokens.onAccent)
                            .frame(width: 24, height: 24)
                            .background(
                                DesignTokens.accent,
                                in: RoundedRectangle(
                                    cornerRadius: 7,
                                    style: .continuous))
                    }
                }
                Text(style.label)
                    .scaledFont(size: 15, weight: .semibold, relativeTo: .body)
                    .foregroundStyle(DesignTokens.ink)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            // 嵌在分组卡内：靠更实一档底色分层，
            // 不再同色卡套卡 + 描边硬撑；选中才描边
            .background(DesignTokens.cardStrong,
                        in: RoundedRectangle(
                            cornerRadius: DesignTokens.smallCardRadius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: DesignTokens.smallCardRadius,
                                      style: .continuous)
                .stroke(DesignTokens.accent, lineWidth: 2)
                .opacity(selected ? 1 : 0))
            .contentShape(RoundedRectangle(cornerRadius: DesignTokens.smallCardRadius,
                                           style: .continuous))
        }
        .buttonStyle(PressScaleButtonStyle())
        .accessibilityLabel("主题风格 \(style.label)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// 莫奈套装卡：强调/次强调/底色倾向三枚圆角
    /// 方色块预览整套，点选写 store.accentID
    /// 整套即时生效；选中描边 + 对勾（勾底强调色、
    /// 勾字 onAccent 按亮度自动黑/白）。
    private func suiteCard(_ suite: MonetSuite) -> some View {
        let selected = themeStore.accentID == suite.id
        let canvasTint = DesignTokens.adaptive(
            dark: UIColor(rgb: suite.canvasDarkHex),
            light: UIColor(rgb: suite.canvasLightHex))
        return Button {
            themeStore.accentID = suite.id
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    ForEach([suite.color, suite.secondaryColor,
                                   canvasTint], id: \.self) { color in
                        RoundedRectangle(
                            cornerRadius: 7,
                            style: .continuous)
                            .fill(color)
                            .frame(width: 24, height: 24)
                            .overlay(RoundedRectangle(
                                cornerRadius: 7,
                                style: .continuous)
                                .stroke(
                                    DesignTokens.glassStroke,
                                    lineWidth:
                                        DesignTokens.glassStrokeWidth))
                    }
                    Spacer(minLength: 0)
                    if selected {
                        Image(systemName: "checkmark")
                            .font(.system(size: 11,
                                          weight: .bold))
                            .foregroundStyle(
                                DesignTokens.onAccent)
                            .frame(width: 24, height: 24)
                            .background(
                                DesignTokens.accent,
                                in: RoundedRectangle(
                                    cornerRadius: 7,
                                    style: .continuous))
                    }
                }
                Text(suite.name)
                    .scaledFont(size: 15,
                                weight: selected
                                    ? .bold : .medium,
                                relativeTo: .subheadline)
                    .foregroundStyle(DesignTokens.ink)
                    .lineLimit(1)
            }
            .padding(16)
            .frame(maxWidth: .infinity,
                   minHeight: 56, alignment: .leading)
            .background(DesignTokens.cardStrong,
                        in: RoundedRectangle(
                            cornerRadius: DesignTokens.smallCardRadius,
                            style: .continuous))
            .overlay(RoundedRectangle(
                cornerRadius: DesignTokens.smallCardRadius,
                style: .continuous)
                .stroke(DesignTokens.accent, lineWidth: 2)
                .opacity(selected ? 1 : 0))
            .contentShape(RoundedRectangle(
                cornerRadius: DesignTokens.smallCardRadius,
                style: .continuous))
        }
        .buttonStyle(PressScaleButtonStyle())
        .accessibilityLabel("外观套装 \(suite.name)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// 自定义颜色（套装之外）：系统 ColorPicker
    /// 选种子色，生效值经 AccentContrast 钳制保
    /// 双模式 AA（过浅压深/过深提亮），中性值
    /// 按种子色相整套派生；选色即切到自定义
    /// 并持久化，重启保留。
    private var customColorRow: some View {
        let selected = themeStore.isCustom
        return HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 7,
                             style: .continuous)
                .fill(Color(hex: themeStore.customHex))
                .frame(width: 24, height: 24)
                .overlay(RoundedRectangle(
                    cornerRadius: 7, style: .continuous)
                    .stroke(DesignTokens.glassStroke,
                            lineWidth:
                                DesignTokens.glassStrokeWidth))
            VStack(alignment: .leading, spacing: 4) {
                Text("自定义颜色")
                    .scaledFont(size: 15,
                                weight: selected
                                    ? .bold : .medium,
                                relativeTo: .subheadline)
                    .foregroundStyle(DesignTokens.ink)
                Text(selected ? "使用中" : "整套跟随色相")
                    .scaledFont(size: 12, weight: .regular,
                                relativeTo: .footnote)
                    .foregroundStyle(
                        DesignTokens.inkSecondary)
            }
            Spacer(minLength: 0)
            // 27.8.37 删「使用」文字钮：与色轮双入口
            // 不协调，选色即使用；已选过自定义时
            // 点色块区恢复（见下方 onTapGesture）
            ColorPicker(
                "自定义颜色",
                selection: Binding(
                    get: { Color(hex: themeStore.customHex) },
                    set: { picked in
                        let ui = UIColor(picked)
                            .resolvedColor(
                                with: UITraitCollection.current)
                        var r: CGFloat = 0, g: CGFloat = 0
                        var b: CGFloat = 0, a: CGFloat = 0
                        guard ui.getRed(&r, green: &g,
                                        blue: &b, alpha: &a)
                        else { return }
                        themeStore.customHex =
                            (UInt32((r * 255).rounded()) << 16)
                            | (UInt32((g * 255).rounded()) << 8)
                            | UInt32((b * 255).rounded())
                        themeStore.accentID =
                            UI2ThemeStore.customID
                    }),
                supportsOpacity: false)
                .labelsHidden()
                .frame(minWidth: 44, minHeight: 44)
                .accessibilityLabel("选择自定义强调色")
        }
        .padding(16)
        .frame(maxWidth: .infinity, minHeight: 56)
        .background(DesignTokens.cardStrong,
                    in: RoundedRectangle(
                        cornerRadius: DesignTokens.smallCardRadius,
                        style: .continuous))
        .overlay(RoundedRectangle(
            cornerRadius: DesignTokens.smallCardRadius,
            style: .continuous)
            .stroke(DesignTokens.accent, lineWidth: 2)
            .opacity(selected ? 1 : 0))
        .contentShape(RoundedRectangle(
            cornerRadius: DesignTokens.smallCardRadius,
            style: .continuous))
        .onTapGesture {
            if !selected {
                themeStore.accentID =
                    UI2ThemeStore.customID
            }
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    // MARK: 播放

    private var playbackGroup: some View {
        group("播放", icon: "play.circle",
              color: DesignTokens.success) {
            chipRow(options: CoreLoopMode.allCases.map {
                ($0, $0.label)
            }, selection: $engine.loopMode)
            chipRow(options: CorePlayer.speeds.map {
                ($0, speedText($0))
            }, selection: Binding(get: { engine.rate },
                                   set: { engine.setRate($0) }))
            Stepper("移调：\(engine.transpose > 0 ? "+" : "")"
                    + "\(engine.transpose) 半音（鼓不移）",
                    value: Binding(get: { engine.transpose },
                                   set: { engine.setTranspose($0) }),
                    in: -12...12)
                .scaledFont(size: 15, weight: .regular, relativeTo: .body)
                .foregroundStyle(DesignTokens.ink)
            HStack(spacing: 12) {
                Text("主音量")
                    .scaledFont(size: 15, weight: .medium, relativeTo: .body)
                    .foregroundStyle(DesignTokens.ink)
                AdaptiveSlider(value: Binding(
                    get: { Double(previewMasterVolume
                                  ?? engine.masterVolume) },
                    set: { previewMasterVolume = Float($0) }),
                       in: 0...1, onEditingChanged: { editing in
                    if !editing, let previewMasterVolume {
                        engine.setMasterVolume(previewMasterVolume)
                        self.previewMasterVolume = nil
                    }
                })
                    .tint(DesignTokens.accent)
                    .accessibilityLabel("主音量")
                Text("\(Int(((previewMasterVolume ?? engine.masterVolume) * 100).rounded()))%")
                    .scaledFont(size: 12, weight: .regular, design: .monospaced, relativeTo: .footnote)
                    .foregroundStyle(DesignTokens.inkSecondary)
                    .frame(width: 42, alignment: .trailing)
            }
            toggleRow("显示歌词", isOn: $showLyrics)
            toggleRow("练习提速",
                      subtitle: "AB 循环每圈 +0.05×",
                      isOn: $engine.practiceSpeedUp)
            Picker("睡眠定时", selection: Binding(
                // 剩余分钟向下走时吸附到档位，避免
                // selection 落在无 tag 值上变空白
                get: {
                    guard let remaining = engine.sleepRemaining
                    else { return 0 }
                    let minutes = Int((remaining / 60)
                        .rounded(.up))
                    return [15, 30, 45, 60].first {
                        $0 >= minutes
                    } ?? 60
                },
                set: { engine.setSleepTimer(
                    minutes: $0 == 0 ? nil : $0) })) {
                Text("关闭").tag(0)
                ForEach([15, 30, 45, 60], id: \.self) { minutes in
                    Text("\(minutes) 分钟").tag(minutes)
                }
            }
            .pickerStyle(.menu)
            .tint(DesignTokens.accent)
            .scaledFont(size: 15, weight: .regular, relativeTo: .body)
            .foregroundStyle(DesignTokens.ink)
        }
    }

    // MARK: 语法

    private var syntaxGroup: some View {
        group("工坊默认语法", icon: "textformat",
              color: DesignTokens.themed(hex: 0xC77400)) {
            chipRow(options: WCCommandStyle.allCases.map {
                ($0, $0.label)
            }, selection: $workshop.commandStyle)
            Text(workshop.commandStyle.detail)
                .scaledFont(size: 12, weight: .regular, relativeTo: .footnote)
                .foregroundStyle(DesignTokens.inkSecondary)
            actionRow("打开 MC 工坊", icon: "cube.box") {
                if let onOpenWorkshop {
                    dismiss()
                    onOpenWorkshop()
                } else {
                    statusText = "工坊入口未接线，"
                        + "请从底栏进入 MC 工坊"
                }
            }
        }
    }

    // MARK: 模块

    private var modulesGroup: some View {
        group("模块", icon: "square.grid.2x2",
              color: DesignTokens.themed(hex: 0x2F6FBE)) {
            Text("隐藏后入口消失，可在此恢复。")
                .scaledFont(size: 12, weight: .regular, relativeTo: .footnote)
                .foregroundStyle(DesignTokens.inkSecondary)
            ForEach(SettingsModuleKind.allCases) { kind in
                HStack(spacing: 12) {
                    Image(systemName: kind.icon)
                        .foregroundStyle(DesignTokens.ink.opacity(0.7))
                        .frame(width: 24)
                    Text(kind.title)
                        .scaledFont(size: 15, weight: .medium, relativeTo: .body)
                        .foregroundStyle(DesignTokens.ink)
                    if isModuleHidden(kind) {
                        Text("已隐藏")
                            .scaledFont(size: 12, weight: .regular, relativeTo: .footnote)
                            .foregroundStyle(DesignTokens.inkTertiary)
                    }
                    Spacer()
                    if kind != .settings {
                        Button {
                            setModuleHidden(
                                kind, hidden: !isModuleHidden(kind))
                        } label: {
                            Text(isModuleHidden(kind)
                                 ? "恢复" : "隐藏")
                                .scaledFont(size: 13, weight: .semibold, relativeTo: .subheadline)
                                .foregroundStyle(
                                    isModuleHidden(kind)
                                        ? DesignTokens.ink
                                        : DesignTokens.danger)
                                // 文字按钮命中扩到 44 高
                                .expandedTouchTarget(
                                    horizontal: 8, vertical: 14)
                        }
                        .buttonStyle(PressScaleButtonStyle())
                    }
                }
            }
            actionRow("打开音色页",
                      icon: "waveform") {
                if let onOpenSoundFont {
                    dismiss()
                    onOpenSoundFont()
                } else {
                    statusText = "音色页入口未接线，"
                        + "请从搜索页切到音色库"
                }
            }
            ForEach(catalog.items) { item in
              Button {
                selectSoundFont(item)
              } label: {
                HStack(spacing: 12) {
                    Image(systemName: item.isDownloadable
                          && !item.isDownloaded
                          ? "arrow.down.circle" : "music.note")
                        .foregroundStyle(DesignTokens.inkSecondary)
                        .frame(width: 24)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.shortName)
                            .scaledFont(size: 15, weight: .medium, relativeTo: .subheadline)
                            .foregroundStyle(DesignTokens.ink)
                            .lineLimit(1)
                        Text(item.isDownloadable && !item.isDownloaded
                             ? "未下载 · \(item.sizeText)"
                             : item.sizeText)
                            .scaledFont(size: 12, weight: .regular, relativeTo: .footnote)
                            .foregroundStyle(DesignTokens.inkSecondary)
                    }
                    Spacer()
                    if CoreSoundFontCatalog.normalizedCoreID(
                        engine.soundFontID) == item.id {
                        Text("默认")
                            .scaledFont(size: 11, weight: .bold, relativeTo: .caption2)
                            .foregroundStyle(DesignTokens.primaryInk)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .liquidGlassButton(in: Capsule(), tint: DesignTokens.primaryFill)
                    }
                }
                .contentShape(Rectangle())
              }
              .buttonStyle(PressScaleButtonStyle())
              .accessibilityLabel(
                "设为默认音色 \(item.shortName)")
            }
        }
    }

    /// 音色行点选设默认，与音色页同一口径：未下载
    /// 先落选中并下载（完成前回退 TimGM6mb，下载
    /// 完自动生效）；已下载校验失败不设默认并明说。
    /// 旧版设置页拒绝未下载、音色页只下载不落选中，
    /// 两处状态互相矛盾。
    private func selectSoundFont(_ item: CoreSoundFontItem) {
        if item.isDownloadable, !item.isDownloaded {
            engine.setSoundFont(id: item.id)
            engine.setSoundMode(.soundFont)
            catalog.download(item)
            statusText = "默认音色已设为「\(item.shortName)」，"
                + "下载中，完成前回退 TimGM6mb"
            return
        }
        guard catalog.canLoad(item) else {
            statusText = "「\(item.shortName)」无法加载，"
                + "未设为默认"
                + (item.isDownloadable
                   ? "，可到音色页删除后重新下载" : "")
            return
        }
        engine.setSoundFont(id: item.id)
        engine.setSoundMode(.soundFont)
        statusText = "默认音色已设为「\(item.shortName)」"
    }

    // MARK: 曲库文件

    private var libraryGroup: some View {
        group("曲库文件", icon: "folder",
              color: DesignTokens.themed(hex: 0xC25E10)) {
            if library.tracks.isEmpty {
                Text(library.isLoading
                     ? "正在加载曲库…"
                     : "曲库是空的，导入 MIDI 后在这里管理。")
                    .scaledFont(size: 13, weight: .regular, relativeTo: .subheadline)
                    .foregroundStyle(DesignTokens.inkSecondary)
            }
            // 曲库文件组懒加载：全库数百首不全量建行，
            // 滚动到哪建哪（间距与组内档一致）。
            LazyVStack(alignment: .leading,
                       spacing: DesignTokens.gap) {
                ForEach(library.tracks) { track in
                    HStack(spacing: 12) {
                        ZStack {
                            RoundedRectangle(cornerRadius: DesignTokens.smallCardRadius,
                                             style: .continuous)
                                .fill(DesignTokens.cardStrong)
                            Image(systemName: "music.note")
                                .foregroundStyle(DesignTokens.ink.opacity(0.75))
                        }
                        .frame(width: 40, height: 40)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(library.displayTitle(for: track))
                                .scaledFont(size: 15, weight: .medium, relativeTo: .subheadline)
                                .foregroundStyle(DesignTokens.ink)
                                .lineLimit(1)
                            Text(track.subtitle(displayTitle: library.displayTitle(for: track)))
                                .truncationMode(.middle)
                                .scaledFont(size: 12, weight: .regular, relativeTo: .footnote)
                                .foregroundStyle(DesignTokens.inkSecondary)
                                .lineLimit(1)
                        }
                        Spacer()
                        // 重命名图标化：SE 行宽还给曲名，
                        // 与删除钮同 44×44 命中
                        Button {
                            renameText = library.displayTitle(for: track)
                            presentation = .rename(track)
                        } label: {
                            Image(systemName: "pencil")
                                .scaledFont(size: 16, weight: .semibold, relativeTo: .body)
                                .foregroundStyle(DesignTokens.ink)
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(PressScaleButtonStyle())
                        .accessibilityLabel(
                            "重命名 \(library.displayTitle(for: track))")
                        Button(role: .destructive) {
                            presentation = .delete(track)
                        } label: {
                            Image(systemName: "trash")
                                .foregroundStyle(DesignTokens.danger)
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(PressScaleButtonStyle())
                        .accessibilityLabel(
                            "删除 \(library.displayTitle(for: track))")
                    }
                }
            }
            // 回收站与同步锚点（回收站为空时落点为
            // 下方同步包行，入口永不落空）。
            Color.clear.frame(height: 1)
                .id("settings-trash-sync")
            if trashFiles.isEmpty {
                Divider().overlay(DesignTokens.glassStroke)
                Text(library.isLoading
                     ? "回收站：正在加载…"
                     : "回收站是空的，删除的曲目会先到这里，可恢复。")
                    .scaledFont(size: 13, weight: .regular, relativeTo: .subheadline)
                    .foregroundStyle(DesignTokens.inkSecondary)
            }
            if !trashFiles.isEmpty {
                Divider().overlay(DesignTokens.glassStroke)
                Text("回收站（\(trashFiles.count) 首）")
                    .scaledFont(size: 15, weight: .semibold, relativeTo: .body)
                    .foregroundStyle(DesignTokens.ink.opacity(0.8))
                LazyVStack(alignment: .leading,
                           spacing: DesignTokens.gap) {
                    ForEach(trashFiles, id: \.path) { trashed in
                        HStack(spacing: 12) {
                            Text(trashDisplayTitle(trashed))
                                .scaledFont(size: 15, weight: .medium, relativeTo: .body)
                                .foregroundStyle(DesignTokens.ink)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer()
                            Button {
                                let title = trashDisplayTitle(trashed)
                                statusText = library.restoreTrash(trashed)
                                    ? "已恢复「\(title)」到曲库"
                                    : "恢复失败，文件还在回收站"
                                trashTick += 1
                            } label: {
                                Text("恢复")
                                    .scaledFont(size: 13, weight: .semibold, relativeTo: .subheadline)
                                    .foregroundStyle(DesignTokens.ink)
                                    .expandedTouchTarget(
                                        horizontal: 8, vertical: 14)
                            }
                            .buttonStyle(PressScaleButtonStyle())
                        }
                    }
                }
                actionRow("清空回收站", icon: "trash",
                          destructive: true) {
                    presentation = .emptyTrash
                }
            }
            Divider().overlay(DesignTokens.glassStroke)
            LibrarySyncCorruptRecoveryView {
                library.reloadAfterSyncImport()
            }
            actionRow("导出同步包", icon: "square.and.arrow.up") {
                exportSync()
            }
            actionRow("导入同步包", icon: "square.and.arrow.down") {
                importSync()
            }
            if !syncStatus.isEmpty {
                Text(syncStatus)
                    .scaledFont(size: 12, weight: .regular, relativeTo: .footnote)
                    .foregroundStyle(DesignTokens.ink.opacity(0.7))
            }
        }
    }

    /// 回收站显示名：别名 > 去哈希前缀 > 未命名曲目，
    /// 永不露哈希文件名（trashTitle 是原始名）。
    private func trashDisplayTitle(_ trashed: URL) -> String {
        let original = trashed.lastPathComponent
            .replacingOccurrences(
                of: "^\\d+_", with: "",
                options: .regularExpression)
        if let alias = library.aliases[original]?
            .trimmingCharacters(in: .whitespaces),
           !alias.isEmpty {
            return alias
        }
        let raw = library.trashTitle(trashed)
        if let stripped = CoreTitleFormatter
            .strippingHashPrefix(raw) {
            return stripped
        }
        return CoreTitleFormatter.isHashName(raw)
            ? "未命名曲目" : raw
    }

    private func exportSync() {
        do {
            library.flushMemory()
            let json = try LibrarySyncStore.exportJSON(
                tracks: library.tracks)
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent(librarySyncFileName())
            try json.write(to: url, atomically: true,
                           encoding: .utf8)
            syncStatus = "同步包已生成：\(url.lastPathComponent)"
            presentation = .shareSync(url)
        } catch {
            syncStatus = "同步包导出失败："
                + error.localizedDescription
        }
    }

    private func importSync() {
        DocumentPicker.shared.present(
            types: [.json, .data], allowsMultiple: false
        ) { result in
            switch result {
            case .failure(let error):
                if (error as? CocoaError)?.code != .userCancelled {
                    syncStatus = "同步包导入失败："
                        + error.localizedDescription
                }
            case .success(let urls):
                guard let url = urls.first else {
                    syncStatus = "同步包导入失败：没有拿到"
                        + "所选文件，请重新选择（若文件在 "
                        + "iCloud，先下载到本地再导入）"
                    return
                }
                // 选到压缩包走探包分流（与分享导入
                // 同口径），包内同步包照样能导入。
                if ["zip", "mcworld", "mcpack",
                    "mcaddon", "7z", "rar"].contains(
                    url.pathExtension.lowercased()) {
                    Task { @MainActor in
                        await SharedArchiveImporter.handle(
                            url: url, library: library,
                            catalog: catalog) { message in
                            syncStatus = message
                        }
                    }
                    return
                }
                do {
                    // 与根容器/分享导入同口径：先 reload
                    // 防目录过期；可移植音色 id 是旧口径
                    // legacyID，传 Core id 会让每轨音色
                    // 全部对不上、同步往返丢音色指定。
                    catalog.reload()
                    library.flushMemory()
                    let report = try LibrarySyncStore.importJSON(
                        try readLibrarySyncFile(at: url),
                        tracks: library.tracks,
                        localFontIDs: Set(
                            catalog.items.map(\.legacyID)))
                    library.reloadAfterSyncImport()
                    syncStatus = report.summaryText
                } catch {
                    syncStatus = "同步包导入失败："
                        + error.localizedDescription
                }
            }
        }
    }

    // MARK: 管理空间（27.8.23）

    private var storageSelectedBytes: Int64 {
        storageItems.filter {
            storageSelected.contains($0.category)
        }.reduce(0) { $0 + $1.bytes }
    }

    private var storageGroup: some View {
        group("管理空间", icon: "internaldrive",
              color: DesignTokens.themed(hex: 0x0E7490)) {
            Text("勾选要清理的缓存。曲库歌曲、用户存档、"
                 + "自定义封面、导入的音色不会删除。")
                .scaledFont(size: 12, weight: .regular, relativeTo: .footnote)
                .foregroundStyle(DesignTokens.inkSecondary)
            if storageItems.isEmpty {
                Text("正在计算占用…")
                    .scaledFont(size: 13, weight: .regular, relativeTo: .subheadline)
                    .foregroundStyle(DesignTokens.inkSecondary)
            }
            ForEach(storageItems) { item in
                HStack(spacing: 12) {
                    Button {
                        if storageSelected.contains(item.category) {
                            storageSelected.remove(item.category)
                        } else {
                            storageSelected.insert(item.category)
                        }
                    } label: {
                        Image(systemName: storageSelected
                            .contains(item.category)
                            ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 22))
                            .foregroundStyle(storageSelected
                                .contains(item.category)
                                ? DesignTokens.accent
                                : DesignTokens.inkTertiary)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PressScaleButtonStyle())
                    .disabled(item.bytes == 0 || storageBusy)
                    .opacity(item.bytes == 0 ? 0.35 : 1)
                    .accessibilityLabel(
                        "选择清理\(item.category.title)")
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.category.title)
                            .scaledFont(size: 15, weight: .medium, relativeTo: .subheadline)
                            .foregroundStyle(DesignTokens.ink)
                        Text(item.category.detail)
                            .scaledFont(size: 12, weight: .regular, relativeTo: .footnote)
                            .foregroundStyle(
                                DesignTokens.inkSecondary)
                    }
                    Spacer()
                    Text(ByteCountFormatter.string(
                        fromByteCount: item.bytes,
                        countStyle: .file))
                        .scaledFont(size: 13, weight: .regular, design: .monospaced, relativeTo: .subheadline)
                        .foregroundStyle(DesignTokens.inkSecondary)
                }
            }
            HStack(spacing: 12) {
                Text("已选可释放 "
                     + ByteCountFormatter.string(
                        fromByteCount: storageSelectedBytes,
                        countStyle: .file))
                    .scaledFont(size: 13, weight: .semibold, relativeTo: .subheadline)
                    .foregroundStyle(DesignTokens.ink)
                Spacer()
                Button {
                    presentation = .clearStorage
                } label: {
                    Text(storageBusy ? "清理中…" : "一键清理")
                        .scaledFont(size: 13, weight: .semibold, relativeTo: .subheadline)
                        .foregroundStyle(DesignTokens.danger)
                        .expandedTouchTarget(horizontal: 6,
                                             vertical: 14)
                }
                .buttonStyle(PressScaleButtonStyle())
                .disabled(storageSelectedBytes == 0
                          || storageBusy)
                .opacity(storageSelectedBytes == 0
                         || storageBusy ? 0.4 : 1)
            }
        }
        .task {
            storageItems = await Task.detached(
                priority: .utility) {
                StorageManager.scan()
            }.value
        }
    }

    // MARK: 关于 / 诊断

    private var aboutGroup: some View {
        group("关于", icon: "info.circle",
              color: DesignTokens.duetOrange) {
            HStack {
                Text("MC音乐工坊")
                    .scaledFont(size: 15, weight: .medium, relativeTo: .body)
                    .foregroundStyle(DesignTokens.ink)
                Spacer()
                Text(AppInfo.version)
                    .scaledFont(size: 13, weight: .regular, design: .monospaced, relativeTo: .subheadline)
                    .foregroundStyle(DesignTokens.inkSecondary)
            }
            HStack {
                Text("曲库")
                    .scaledFont(size: 15, weight: .medium, relativeTo: .body)
                    .foregroundStyle(DesignTokens.ink)
                Spacer()
                Text("\(library.tracks.count) 首")
                    .scaledFont(size: 13, weight: .regular, relativeTo: .subheadline)
                    .foregroundStyle(DesignTokens.inkSecondary)
            }
            actionRow("使用说明", icon: "questionmark.circle") {
                if let onOpenHelp {
                    dismiss()
                    onOpenHelp()
                } else {
                    presentation = .help
                }
            }
            actionRow("重新观看开屏引导",
                      icon: "sparkles") {
                presentation = .onboardingReplay
            }
            Text("版权与许可证：本项目原创代码、界面、文档、图标与"
                 + "自研音符盒合成配方版权归作者及贡献者所有；仓库未"
                 + "另行声明的内容不因公开可见而自动授予复制、修改、"
                 + "再分发或商业使用许可。")
                .scaledFont(size: 12, weight: .regular, relativeTo: .footnote)
                .foregroundStyle(DesignTokens.inkSecondary)
            Text("音色库：TimGM6mb 1.3（Tim Brechbill、David Bolton）"
                 + "随包附带，未修改独立数据文件，GPL-2；"
                 + "GeneralUser GS v2.0.3（S. Christian Collins）"
                 + "与 FluidR3 Mono（Frank Wen、Michael Cowgill）"
                 + "按需下载并校验 SHA-256，分别为 GeneralUser GS "
                 + "License v2.0 与 MIT，完整许可证文本随包附带。"
                 + "FluidR3 由官方 SF3 解码转 SF2、采样率上限 "
                 + "22050 Hz，除格式转换外不作其他修改。")
                .scaledFont(size: 12, weight: .regular, relativeTo: .footnote)
                .foregroundStyle(DesignTokens.inkSecondary)
            Text("商标与文件：Minecraft 为 Mojang / Microsoft 的商标；"
                 + "本项目为非官方同人工具，与 Mojang、Microsoft、"
                 + "网易无隶属、合作、赞助或背书关系，未使用其原版"
                 + "采样、贴图、模型或代码。你导入的 MIDI、音色库、"
                 + "图片与存档版权归各自原作者，转换或导出不转移版权，"
                 + "请只处理你有权使用的文件。详细声明见仓库 NOTICE.md。")
                .scaledFont(size: 12, weight: .regular, relativeTo: .footnote)
                .foregroundStyle(DesignTokens.inkSecondary)
        }
    }

    private var diagnosticsGroup: some View {
        group("诊断日志", icon: "doc.text.magnifyingglass",
              color: DesignTokens.themed(hex: 0x64748B)) {
            Text(logSummary)
                .scaledFont(size: 13, weight: .regular, relativeTo: .subheadline)
                .foregroundStyle(DesignTokens.ink.opacity(0.7))
            Text("记录崩溃、错误与关键操作，只存本机不自动上传。")
                .scaledFont(size: 12, weight: .regular, relativeTo: .footnote)
                .foregroundStyle(DesignTokens.inkSecondary)
            HStack(spacing: 16) {
                Button {
                    // 日志区展开/收起走统一曲线：旧版
                    // 整块硬插入顶走下方分组。
                    withAnimation(UI2Motion.resolve(
                        reduceMotion: reduceMotion,
                        UI2Motion.popCurve)) {
                        showLogs.toggle()
                    }
                    if showLogs {
                        AppLog.action("查看诊断日志")
                        logTick += 1
                    }
                } label: {
                    Label(showLogs ? "收起" : "查看",
                          systemImage: "doc.text.magnifyingglass")
                        .scaledFont(size: 15, weight: .semibold, relativeTo: .subheadline)
                        .foregroundStyle(DesignTokens.ink)
                        .expandedTouchTarget(horizontal: 6,
                                             vertical: 14)
                }
                .buttonStyle(PressScaleButtonStyle())
                Button {
                    exportLogs()
                } label: {
                    Label("导出", systemImage: "square.and.arrow.up")
                        .scaledFont(size: 15, weight: .semibold, relativeTo: .subheadline)
                        .foregroundStyle(DesignTokens.ink)
                        .expandedTouchTarget(horizontal: 6,
                                             vertical: 14)
                }
                .buttonStyle(PressScaleButtonStyle())
                Button(role: .destructive) {
                    presentation = .clearLogs
                } label: {
                    Label("清空", systemImage: "trash")
                        .scaledFont(size: 15, weight: .semibold, relativeTo: .subheadline)
                        .foregroundStyle(DesignTokens.danger)
                        .expandedTouchTarget(horizontal: 6,
                                             vertical: 14)
                }
                .buttonStyle(PressScaleButtonStyle())
            }
            if showLogs {
                HStack {
                    Spacer()
                    Button { logTick += 1 } label: {
                        Text("刷新")
                            .scaledFont(size: 13, weight: .semibold, relativeTo: .subheadline)
                            .foregroundStyle(DesignTokens.ink)
                            .expandedTouchTarget(horizontal: 8,
                                                 vertical: 14)
                    }
                    .buttonStyle(PressScaleButtonStyle())
                }
                ScrollView(.vertical, showsIndicators: false) {
                    Text(logText)
                        .scaledFont(size: 10.5,
                                    design: .monospaced,
                                    relativeTo: .caption)
                        .foregroundStyle(DesignTokens.ink.opacity(0.75))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollEdgeGradientBlur(top: 28, bottom: 36)
                .frame(height: isLandscape ? 140 : 240)
                // 去内卡：日志直接落在分组卡上，
                // 不再同色卡套卡（旧 padding+card 底）
            }
        }
    }

    private var logSummary: String {
        _ = logTick
        let size = ByteCountFormatter.string(
            fromByteCount: AppLog.fileSizeBytes, countStyle: .file)
        return "内存最近 \(AppLog.entryCount) 条 · 落盘 \(size)"
    }

    private var logText: String {
        _ = logTick
        let entries = AppLog.entries()
        return entries.isEmpty
            ? "（暂无日志）" : entries.joined(separator: "\n")
    }

    private func exportLogs() {
        AppLog.action("导出诊断日志")
        do {
            presentation = .shareLog(try AppLog.exportURL())
            logTick += 1
        } catch {
            AppLog.error("Settings", "导出日志失败", error: error)
            logTick += 1
            statusText = "导出失败：" + error.localizedDescription
        }
    }

    private var helpSheet: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("使用说明")
                    .font(DesignTokens.titleFont(
                        isLandscape ? 20 : 24))
                    .foregroundStyle(DesignTokens.ink)
                Spacer()
                WhiteCircleButton(systemImage: "checkmark", size: 44) {
                    presentation = nil
                }
                .accessibilityLabel("关闭说明")
            }
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 16) {
                    helpLine("导入", "左下角「…」导入 .mid/.midi、"
                             + ".sf2 音色或同步包。")
                    helpLine("播放", "点大卡白色播放键；右下圆形封面"
                             + "打开全屏播放与工作室。")
                    helpLine("工坊", "选曲→语法→声部→布局→模拟器→"
                             + "导出/注入，层叠卡点开每一步。")
                    helpLine("语法", "明确选网易/国际永远优先，"
                             + "不匹配只警告、由你决定继续。")
                    helpLine("编辑", "播放页编辑钮进 MIDI 编辑器，"
                             + "改动自动存草稿，导出生成新文件。")
                }
            }
            .scrollEdgeGradientBlur(top: 48, bottom: 64)
        }
        .padding(.horizontal, DesignTokens.margin)
        .padding(.vertical,
                 isLandscape ? 12 : DesignTokens.margin)
        .frame(maxWidth: .infinity, maxHeight: .infinity,
               alignment: .topLeading)
        .background(DesignTokens.canvas)
        .presentationDetents(isLandscape
            ? [.large] : [.medium, .large])
    }

    private func helpLine(_ title: String, _ body: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .scaledFont(size: 16, weight: .bold, relativeTo: .body)
                .foregroundStyle(DesignTokens.ink)
            Text(body)
                .scaledFont(size: 14, weight: .regular, relativeTo: .subheadline)
                .foregroundStyle(DesignTokens.ink.opacity(0.72))
        }
    }
}
