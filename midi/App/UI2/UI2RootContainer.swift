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
    /// editorParsed 归属曲目：换曲打开编辑器时
    /// .task 清空前首帧不得拿上一首解析结果配
    /// 新曲标题/songID 渲染（草稿会串曲）。
    @State private var editorParsedTrackID: String?
    @State private var editorLoadFailed = false
    @State private var editorRetry = 0
    @State private var notice: String?
    /// 多选批量导入进度（27.8.24）：done/total+当前文件，
    /// 导入中底部浮卡显示，批末清掉并报成功/失败数。
    @State private var importProgress:
        (done: Int, total: Int, name: String)?
    /// 开屏引导只首次一遍（27.8.28）：新标记
    /// 未看过才自动显示（升级老用户同理只看
    /// 这一遍），看完/跳过落盘永久不再自动弹；
    /// 之后只有设置手动重播。绝不每次启动都放。
    @AppStorage("duetOnboardingSeenV1")
    private var onboardingSeen = false
    /// 根手机形态（短边<600）：注入环境供页面与
    /// 设置 Sheet 共读，不按 idiom 自判
    @State private var rootPhoneForm = true

    var body: some View {
        GeometryReader { geo in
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
                        onOpenSound: { openTab(.searchSound) })
                },
                workshop: { UI2WorkshopView() },
                searchSound: { UI2SearchSoundView() },
                control: {
                    UI2ControlView(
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
            // 开屏引导期间底层整页对 VoiceOver 隐藏，
            // 与引导页 .isModal 双保险不穿透朗读/点按。
            .accessibilityHidden(!onboardingSeen)
            if let prog = importProgress {
                VStack(spacing: 8) {
                    Text("正在导入 \(prog.done)/\(prog.total)")
                        .font(.headline)
                    AdaptiveProgressView(
                        value: Double(prog.done),
                        total: Double(max(prog.total, 1)))
                    Text(prog.name)
                        .font(.caption)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .padding(16)
                .background(.regularMaterial,
                            in: RoundedRectangle(
                                cornerRadius: 20))
                // 宽屏浮卡封顶 560 居中，不拉满整宽
                .frame(maxWidth: 560)
                .padding(.horizontal, 24)
                .frame(maxWidth: .infinity,
                       maxHeight: .infinity,
                       alignment: .bottom)
                .padding(.bottom, 96)
                .zIndex(9)
            }
            if !onboardingSeen {
                UI2OnboardingScreen(onFinish: {
                    onboardingSeen = true
                })
                .transition(.gradientBlurPop)
                .zIndex(10)
            }
        }
        .frame(width: geo.size.width,
               height: geo.size.height)
        // 根注入手机形态（短边<600），设置 Sheet
        // 读此值，不再按 idiom 自判
        .environment(\.ui2PhoneForm,
                     min(geo.size.width,
                         geo.size.height) < 600)
        }
        .environment(\.ui2PhoneForm, rootPhoneForm)
        .onGeometryChange(for: Bool.self) {
            min($0.size.width, $0.size.height) < 600
        } action: { phone in
            rootPhoneForm = phone
        }
        .tint(themeStore.accentColor)
        .expressiveTheme()
        .foregroundStyle(DesignTokens.ink)
        .onAppear {
            // 冷启即恢复播放设置（循环/音量/移调/音色模式），
            // 不等进设置/播放页才 attach
            PlaybackSettingsPersistence.shared.attach(engine)
        }
        .animation(UI2Motion.resolve(
                       reduceMotion: reduceMotion,
                       .easeInOut(duration: 0.3)),
                   value: onboardingSeen)
        // 旋转不动画整树布局：根层 animation 挂
        // isLandscape 会把窗口尺寸变化一起插值，
        // 横屏首帧内容只占左半、底栏被推出屏外
        // （真机截图）。尺寸即时到位，各页内部
        // 紧凑切换自带局部动画。
        .sheet(isPresented: $showSettings) {
            UI2SettingsSheet(
                onOpenSoundFont: { openTab(.searchSound) },
                onOpenHelp: nil,
                anchor: settingsAnchor)
                // 手机形态读根注入值（短边<600）
                // 横屏高只有约 390pt，恒大 detent 占满
                .presentationDetents([.medium, .large])
                .presentationBackgroundInteraction(
                    .enabled(upThrough: .medium))
                .gradientBlurAppear()
                .tint(themeStore.accentColor)
                .expressiveTheme()
        }
        // 编辑页推倒重做为干净全屏页：全屏覆盖
        // 呈现（原 sheet），安全区由编辑页自身
        // 按 DesignTokens 口径排布。
        .fullScreenCover(item: $editorTrack) { track in
            editorSheet(track)
                .gradientBlurAppear()
                .tint(themeStore.accentColor)
                .expressiveTheme()
        }
        // 深层入口导航请求（空曲页磁贴/音轨菜单）：
        // 页级 kind 切 tab 并收播放页，面板级 kind
        // 打开播放页由其内部切面板，设置开 Sheet。
        .onChange(of: ui.navRequestID) { _, _ in
            guard let kind = ui.navRequestKind else { return }
            switch kind {
            case .library:
                showStudio = false
                openTab(.explore)
            case .workshop:
                showStudio = false
                openTab(.workshop)
            case .settings:
                settingsAnchor = .top
                showSettings = true
            case .transport, .project, .roll, .score,
                 .mixer, .soundFont:
                DesktopStore.shared.setHidden(
                    .transport, hidden: false)
                showStudio = true
            }
        }
        .onChange(of: ui.importRequestID) { _, _ in
            switch ui.importMode {
            case .midi: importMidi()
            case .soundFont: importSoundFont()
            case nil: break
            }
            ui.importMode = nil
            ui.setImportStatus(nil)
        }
        .onChange(of: ui.showHelp) { _, show in
            guard show else { return }
            ui.showHelp = false
            settingsAnchor = .help
            showSettings = true
        }
        .alert("提示", isPresented: errorPresented) {
            // 只靠 binding set 清当前一条：按钮动作
            // 再清一次会把排队的下一条也吞掉
            Button("好", role: .cancel) {}
        } message: {
            Text(currentError ?? "")
        }
    }

    /// 显式入口打开某页：该页被模块隐藏时先恢复
    /// 再切页。旧版直接赋值 tab，Shell 的
    /// ensureVisibleTab 立刻把已隐藏页切走，
    /// 设置「打开音色页」/
    /// 曲库「音色」点了像没反应（隐藏只应撤底栏
    /// 入口，不应让显式跳转成死钮）。
    private func openTab(_ target: UI2Tab) {
        if let kind = target.windowKind {
            DesktopStore.shared.setHidden(kind, hidden: false)
        }
        tab = target
    }

    /// 所选文件是压缩包时走探包分流（与外部分享
    /// 同一入口）：旧版应用内导入选到 zip 只会
    /// 报「不是有效的 MIDI/同步包」，分享进来
    /// 却能导入，同一文件两条路结果不一致。
    private func isArchive(_ url: URL) -> Bool {
        ["zip", "mcworld", "mcpack", "mcaddon",
         "7z", "rar"].contains(
            url.pathExtension.lowercased())
    }

    private func importArchive(_ url: URL) {
        Task { @MainActor in
            await SharedArchiveImporter.handle(
                url: url, library: library,
                catalog: catalog) { message in
                notice = message
            }
        }
    }

    // MARK: 编辑器（中控台入口：当前曲或首曲，真解析真导出）

    @ViewBuilder
    private func editorSheet(_ track: CoreTrack) -> some View {
        Group {
            if let parsed = editorParsed,
               editorParsedTrackID == track.id {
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
                    if !editorLoadFailed {
                        AdaptiveProgressView()
                            .controlSize(.large)
                            .tint(DesignTokens.accent)
                    }
                    Text(editorLoadFailed
                         ? "这首曲目解析失败，无法编辑。"
                            + "文件可能已损坏或被移走。"
                         : "正在解析曲目…")
                        .foregroundStyle(DesignTokens.ink)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, DesignTokens.margin)
                    if editorLoadFailed {
                        WhiteCapsuleButton(title: "重新解析") {
                            editorRetry += 1
                        }
                        .frame(maxWidth: 240)
                    }
                    WhiteCapsuleButton(title: "关闭") {
                        editorTrack = nil
                    }
                    .frame(maxWidth: 240)
                }
                .frame(maxWidth: .infinity,
                       maxHeight: .infinity)
                .background(DesignTokens.canvas)
            }
        }
        .task(id: "\(track.id)-\(editorRetry)") {
            editorParsed = nil
            editorParsedTrackID = nil
            editorLoadFailed = false
            // 后台解析（CoreLibrary.parse），不卡主线程
            let parsed = await Task.detached(
                priority: .userInitiated) {
                try? CoreLibrary.parse(track: track)
            }.value
            guard !Task.isCancelled else { return }
            editorParsed = parsed
            editorParsedTrackID = parsed == nil
                ? nil : track.id
            editorLoadFailed = parsed == nil
        }
    }

    private func openEditor() {
        if let track = engine.currentTrack
            ?? library.tracks.first {
            editorTrack = track
        } else {
            notice = library.isLoading
                ? "正在加载曲库，稍等片刻再编辑。"
                : "曲库是空的，先导入 MIDI"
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
            // 已并入 notice 明示，清掉原错误防根
            // Alert 关闭编辑器后再弹一遍同样的。
            library.errorMessage = nil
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
            // 压缩包逐个探包分流，其余按 MIDI 入库；
            // 混选时两条路都走，不整批陪葬。
            let archives = urls.filter { isArchive($0) }
            let plain = urls.filter { !isArchive($0) }
            for archive in archives { importArchive(archive) }
            guard !plain.isEmpty else { return }
            Task { @MainActor in
                await Task.yield()
                importProgress = (0, plain.count, "")
                let imported = await library
                    .importFilesAsync(at: plain) {
                        done, total, name in
                        importProgress = (done, total, name)
                    }
                importProgress = nil
                // 多选回执：成功数明示；失败/重复/同名
                // 改名由 library.errorMessage 逐项列出
                // （同名不同曲自动改名、内容重复跳过）。
                if plain.count > 1, !imported.isEmpty,
                   library.errorMessage == nil {
                    notice = "导入完成：成功 "
                        + "\(imported.count) 首"
                        + (archives.isEmpty ? ""
                           : "，另有 \(archives.count) 个压缩包在处理")
                }
                if let first = imported.first {
                    // 单 load 带断点（旧入口双解析）
                    engine.playFromLibrary(
                        first, queue: library.tracks,
                        resumePosition:
                            library.resumePosition(for: first))
                    openTab(.explore)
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
                guard let url = urls.first else {
                    catalog.errorMessage =
                        "没有拿到所选文件，请重新选择"
                        + "（若文件在 iCloud，先在文件 App "
                        + "里下载到本地再导入）"
                    return
                }
                if isArchive(url) {
                    importArchive(url)
                    return
                }
                Task { @MainActor in
                    guard let item = await catalog
                        .importFileAsync(at: url)
                    else { return }
                if let bankURL = catalog.url(for: item),
                   CoreSoundFontLocator.canLoad(url: bankURL) {
                    engine.setSoundFont(id: item.id)
                    engine.setSoundMode(.soundFont)
                    openTab(.searchSound)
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
                guard let url = urls.first else {
                    notice = "没有拿到所选文件，请重新选择"
                        + "（若文件在 iCloud，先在文件 App "
                        + "里下载到本地再导入）"
                    return
                }
                if isArchive(url) {
                    importArchive(url)
                    return
                }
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

    /// 只清当前展示的那一条，其余排队逐条弹：
    /// 旧版四源一并清，引擎与曲库同时报错时
    /// 第二条被静默吞掉，用户无从恢复。
    private func clearErrors() {
        if notice != nil {
            notice = nil
        } else if engine.errorMessage != nil {
            engine.errorMessage = nil
        } else if library.errorMessage != nil {
            library.errorMessage = nil
        } else {
            catalog.errorMessage = nil
        }
    }

}
