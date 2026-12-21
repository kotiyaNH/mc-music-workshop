import SwiftUI
import UniformTypeIdentifiers

/// 地图画页面语言配色：浅色纯白 / 深色纯黑底，绿色主色 #1B7A43 系，
/// 深浅跟随系统（preferredColorScheme 切换时动态色自动跟随）。
extension Color {
    static let mapGreen = Color(red: 0.106, green: 0.478, blue: 0.263)
    static let pageBackground = Color(UIColor { trait in
        trait.userInterfaceStyle == .dark ? .black : .white
    })
    static let cardBackground = Color(UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor(red: 0.078, green: 0.086, blue: 0.078, alpha: 1)
            : UIColor(red: 0.949, green: 0.957, blue: 0.953, alpha: 1)
    })
    static let capsuleBackground = Color(UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor(red: 0.133, green: 0.133, blue: 0.133, alpha: 1)
            : UIColor(red: 0.914, green: 0.925, blue: 0.918, alpha: 1)
    })
}

/// MC音乐工坊 iOS 主界面：Win11 风骨架（标题栏/菜单栏/三栏卡片/状态栏）
/// + iOS 原生控件。iPad 横屏三栏，竖屏/窄屏曲库与导出收进抽屉（sheet）。
struct ContentView: View {
    @StateObject private var model = AppModel()
    @AppStorage("theme_mode") private var themeModeRaw: Int = ThemeMode.system.rawValue
    @State private var chromeCollapsed = false

    private var themeMode: ThemeMode {
        ThemeMode(rawValue: themeModeRaw) ?? .system
    }

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let isWide = width >= 840
            let isVeryWide = width >= 1100
            let isCompact = width < 600
            VStack(spacing: 0) {
                titleBar(isCompact: isCompact)
                if !chromeCollapsed {
                    menuBar(isWide: isWide, isVeryWide: isVeryWide)
                }
                Divider()
                if model.isParsing {
                    ProgressView()
                        .progressViewStyle(.linear)
                }
                if !chromeCollapsed {
                    toolBar(isWide: isWide, isVeryWide: isVeryWide,
                            isCompact: isCompact)
                }
                mainColumns(width: width, isWide: isWide,
                            isVeryWide: isVeryWide, isCompact: isCompact)
                Divider()
                statusBar(isCompact: isCompact)
            }
            .background(Color.pageBackground)
        }
        .preferredColorScheme(themeMode.colorScheme)
        .tint(Color.mapGreen)
        .onOpenURL { url in
            model.openExternal(url: url)
        }
        .sheet(item: $model.activeFileDialog) { dialog in
            WinFileDialog(
                request: dialog.request,
                onExternalImport: { completion in
                    model.externalImportForDialog(
                        types: model.externalImportTypes(for: dialog.action),
                        completion: completion
                    )
                },
                onConfirm: { files in model.fileDialogConfirm(files) },
                onDismiss: { model.activeFileDialog = nil }
            )
            .presentationDetents([.large])
            .fileImporter(
                isPresented: $model.showDialogDocumentPicker,
                allowedContentTypes: model.documentPickerTypes,
                allowsMultipleSelection: model.documentPickerMulti
            ) { result in
                switch result {
                case .success(let urls):
                    model.documentPickerFinished(urls)
                case .failure:
                    model.documentPickerFinished([])
                }
            }
        }
        .fileImporter(
            isPresented: $model.showDocumentPicker,
            allowedContentTypes: model.documentPickerTypes,
            allowsMultipleSelection: model.documentPickerMulti
        ) { result in
            switch result {
            case .success(let urls):
                model.documentPickerFinished(urls)
            case .failure:
                model.documentPickerFinished([])
            }
        }
        .sheet(isPresented: $model.showLibrarySheet) {
            NavigationStack {
                libraryColumn
                    .navigationTitle("曲库")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("完成") { model.showLibrarySheet = false }
                        }
                    }
            }
            .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $model.showExportSheet) {
            NavigationStack {
                exportPanel
                    .navigationTitle("导出设置")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("完成") { model.showExportSheet = false }
                        }
                    }
            }
            .presentationDetents([.large])
        }
        .alert("清空曲库？", isPresented: $model.showClearLibraryConfirm) {
            Button("清空", role: .destructive) { model.clearLibrary() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将删除曲库里 \(model.libraryEntries.count) 首导入副本，原文件不受影响。")
        }
        .alert("使用说明", isPresented: $model.showHelp) {
            Button("知道了", role: .cancel) {}
        } message: {
            Text(helpText)
        }
        .alert("导入失败", isPresented: Binding(
            get: { model.importError != nil },
            set: { if !$0 { model.importError = nil } }
        )) {
            Button("知道了", role: .cancel) {}
        } message: {
            Text(model.importError ?? "")
        }
        .alert("关于 MC音乐工坊", isPresented: $model.showAbout) {
            Button("关闭", role: .cancel) {}
        } message: {
            Text(aboutText)
        }
        .overlay {
            if let label = model.exportingLabel {
                exportOverlay(label: label)
            }
        }
        .onChange(of: model.layoutKind) { _, _ in model.refreshAutoSide() }
        .onChange(of: model.effectiveMuted) { _, _ in model.refreshAutoSide() }
    }

    private var helpText: String {
        """
        1. 点「导入」用 Windows 文件对话框选择 .mid/.midi（可多选批量），对话框里点「从外部导入…」可从文件 App 选文件并归档进应用区；导入过的在曲库里，点一下重新打开。也可以在其他 App 里把 .mid 文件分享/打开到本应用。
        2. 每行是一个 MIDI 通道：换音色、M 静音、S 独奏、拖音量；试听和导出都按当前设置。
        3. 中间是音轨图：点按或拖动定位，工具栏 −/＋ 缩放，「适应」铺满宽度。
        4. 导出格式可选：国际版 .mcworld 塔已生成在出生点旁、按按钮即播；网易版平坦地图 zip 导入后用结构方块加载 mystructure:音乐；.mcstructure 是结构文件；注入存档导出新副本、原存档不动。保存也走 Windows 对话框，扩展名精确不被改，产物在应用区「导出」文件夹（文件 App 可见，也可点分享按钮发出去）。
        5. 移调/变速在导出面板，试听同步生效。音色默认内置 CC0 采样，也可导入自己的音色包（zip 或 harp.wav/bass.wav 等文件；ogg 因 iOS 系统不支持会回退内置）。
        6. 菜单栏每项都是真功能，视图菜单可切主题与显隐栏位。
        """
    }

    private var aboutText: String {
        "把 MIDI 转成《我的世界》命令方块音乐 v2.0.1：地图画页面语言" +
        "窗口骨架 + iOS 原生控件，沙盒 Windows 文件对话框" +
        "导入导出（扩展名精确 .mcworld/.zip/.mcstructure）。" +
        "网易版旧语法 / 国际版基岩语法双导出，连锁命令方块链，" +
        "音色映射到音符盒。试听内置 CC0 采样（VCSL/VSCO2 CE），" +
        "可导入自己的音色包。全部在本机离线完成。非官方同人工具，与 Mojang/Microsoft/网易无隶属关系，未使用原版采样。"
    }

    // MARK: - 标题栏 / 菜单栏

    private func windowButton(_ glyph: String, label: String,
                              tint: Color = .primary,
                              action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(glyph)
                .font(.callout.bold())
                .foregroundStyle(tint)
                .frame(width: 40, height: 40)
                .background(Color.capsuleBackground)
                .clipShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func titleBar(isCompact: Bool) -> some View {
        HStack(spacing: 8) {
            CommandBlockGlyph()
                .frame(width: 22, height: 22)
                .padding(7)
                .background(Color.mapGreen)
                .clipShape(RoundedRectangle(cornerRadius: 10))
            Text("MC音乐工坊 — \(model.song?.fileName ?? "未命名工程")")
                .font(.headline)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer()
            // 圆形窗口按钮（真功能）：— 折叠/展开菜单与工具栏，
            // ▢ 切换曲库/导出栏显隐，✕ 停止试听并关闭当前工程。
            windowButton("—", label: chromeCollapsed ? "展开菜单栏" : "折叠菜单栏") {
                chromeCollapsed.toggle()
            }
            windowButton("▢", label: "切换曲库与导出栏") {
                let next = !(model.showLibraryPane && model.showExportPane)
                model.showLibraryPane = next
                model.showExportPane = next
            }
            windowButton("✕", label: "关闭当前工程", tint: .red) {
                model.stopPlayback()
                model.song = nil
                model.status = "已关闭工程，导入 MIDI 开始"
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(Color.pageBackground)
    }

    /// 横滑区右侧渐隐提示：暗示右边还有可滑内容，不拦截触摸。
    private var scrollFadeHint: some View {
        LinearGradient(
            colors: [Color.pageBackground.opacity(0),
                     Color.pageBackground],
            startPoint: .leading, endPoint: .trailing
        )
        .frame(width: 28)
        .allowsHitTesting(false)
    }

    private func menuBar(isWide: Bool, isVeryWide: Bool) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Menu {
                    Button("导入 MIDI…") { model.openImportDialog() }
                    Button("从文件 App 导入…") {
                        model.presentDocumentPicker(
                            types: AppModel.midiTypes, multi: true
                        ) { urls in
                            let archived = urls.compactMap {
                                AppFiles.archiveCopy(of: $0, into: AppFiles.importDir)
                            }
                            model.importMidiFiles(archived)
                        }
                    }
                    Button("打开曲库") { model.showLibrarySheet = true }
                        .disabled(isVeryWide && model.showLibraryPane)
                    if model.recentExports.isEmpty {
                        Button("最近导出（暂无）") {}.disabled(true)
                    } else {
                        ForEach(Array(model.recentExports.prefix(5).enumerated()),
                                id: \.offset) { _, record in
                            Button("最近导出：\(record.fileName)") {
                                model.status =
                                    "最近导出：\(record.fileName)（\(record.kindLabel)）"
                            }
                        }
                    }
                } label: {
                    Text("文件")
                        .font(.callout.bold())
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 9)
                        .background(Color.capsuleBackground)
                        .clipShape(Capsule())
                }
                Menu {
                    Button("全部取消静音") { model.unmuteAll() }
                        .disabled(model.mutedChannels.isEmpty)
                    Button("全部静音") { model.muteAll() }
                        .disabled(model.channels.isEmpty ||
                                  model.mutedChannels.count >= model.channels.count)
                    Button("清除独奏") { model.clearSolo() }
                        .disabled(model.soloChannels.isEmpty)
                    Button("恢复默认音色") { model.resetSounds() }
                        .disabled(model.soundOverrides.isEmpty)
                    Button("重置轨道音量") { model.resetVolumes() }
                        .disabled(model.channelVolumes.isEmpty)
                    Button("重置移调与变速") { model.resetTransposeSpeed() }
                        .disabled(model.transpose == 0 && model.speed == 1.0)
                } label: {
                    Text("编辑")
                        .font(.callout.bold())
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 9)
                        .background(Color.capsuleBackground)
                        .clipShape(Capsule())
                }
                Menu {
                    Button("MIDI 文件（可多选）…") { model.openImportDialog() }
                    Button("音色包…") { model.openSoundPackDialog() }
                    Button("解密存档（注入导出）…") {
                        model.launchExport(kind: .injectSave)
                    }
                    .disabled(model.song == nil)
                } label: {
                    Text("导入")
                        .font(.callout.bold())
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 9)
                        .background(Color.capsuleBackground)
                        .clipShape(Capsule())
                }
                Menu {
                    ForEach(ExportKind.allCases) { kind in
                        Button {
                            model.launchExport(kind: kind)
                        } label: {
                            if model.exportFormat == kind {
                                Label(kind.label + "…", systemImage: "checkmark")
                            } else {
                                Text(kind.label + "…")
                            }
                        }
                        .disabled(model.song == nil || model.exportingLabel != nil)
                    }
                    Divider()
                    Button("生成并导出（当前格式）") {
                        model.launchExport(kind: model.exportFormat)
                    }
                    .disabled(model.song == nil || model.exportingLabel != nil)
                } label: {
                    Text("导出")
                        .font(.callout.bold())
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 9)
                        .background(Color.capsuleBackground)
                        .clipShape(Capsule())
                }
                Menu {
                    ForEach(ThemeMode.allCases) { mode in
                        Button {
                            themeModeRaw = mode.rawValue
                        } label: {
                            if themeMode == mode {
                                Label("主题：" + mode.label, systemImage: "checkmark")
                            } else {
                                Text("主题：" + mode.label)
                            }
                        }
                    }
                    Divider()
                    Button(model.showLibraryPane ? "隐藏曲库栏" : "显示曲库栏") {
                        model.showLibraryPane.toggle()
                    }
                    .disabled(!isVeryWide)
                    Button(model.showExportPane ? "隐藏导出栏" : "显示导出栏") {
                        model.showExportPane.toggle()
                    }
                    .disabled(!isWide)
                    Divider()
                    Button("适应宽度") { model.zoomToFit() }
                        .disabled(model.song == nil)
                    Button("放大时间轴") { model.zoomBy(1.3) }
                    Button("缩小时间轴") { model.zoomBy(1 / 1.3) }
                } label: {
                    Text("视图")
                        .font(.callout.bold())
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 9)
                        .background(Color.capsuleBackground)
                        .clipShape(Capsule())
                }
                Menu {
                    Button(model.isPlaying ? "停止试听" : "播放试听") {
                        if model.isPlaying {
                            model.stopPlayback()
                        } else {
                            model.startPlayback()
                        }
                    }
                    .disabled(model.song == nil)
                    Button("切回内置 CC0 音色") { model.useBuiltinPack() }
                    Button("恢复自动占地") { model.sideManual = false }
                        .disabled(!model.sideManual)
                    Button("清空曲库") { model.showClearLibraryConfirm = true }
                        .disabled(model.libraryEntries.isEmpty)
                } label: {
                    Text("工具")
                        .font(.callout.bold())
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 9)
                        .background(Color.capsuleBackground)
                        .clipShape(Capsule())
                }
                Menu {
                    Button("使用说明") { model.showHelp = true }
                    Button("关于 MC音乐工坊") { model.showAbout = true }
                } label: {
                    Text("帮助")
                        .font(.callout.bold())
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 9)
                        .background(Color.capsuleBackground)
                        .clipShape(Capsule())
                }
            }
            .font(.callout)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
        }
        .overlay(alignment: .trailing) { scrollFadeHint }
        .background(Color.pageBackground)
    }

    // MARK: - 工具栏

    private func toolBar(isWide: Bool, isVeryWide: Bool,
                         isCompact: Bool) -> some View {
        // 播放只保留走带一处（菜单「工具」里也有），工具栏不再重复放播放按钮。
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                Button("导入") { model.openImportDialog() }
                    .buttonStyle(.borderedProminent)
                    .accessibilityLabel("导入 MIDI")
                Button("导出") { model.launchExport(kind: model.exportFormat) }
                    .buttonStyle(.bordered)
                    .disabled(model.song == nil || model.exportingLabel != nil)
                    .accessibilityLabel("导出")
                if !isCompact {
                    Button("音色包") { model.openSoundPackDialog() }
                        .buttonStyle(.bordered)
                }
                if !isVeryWide {
                    Button("曲库") { model.showLibrarySheet = true }
                        .buttonStyle(.bordered)
                }
                if !isWide {
                    Button("导出设置") { model.showExportSheet = true }
                        .buttonStyle(.bordered)
                }
                Divider().frame(height: 20)
                Button("−") { model.zoomBy(1 / 1.3) }
                    .buttonStyle(.bordered)
                    .accessibilityLabel("缩小时间轴")
                Text("\(Int((model.pxPerTick * 50).rounded()))%")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 44)
                Button("＋") { model.zoomBy(1.3) }
                    .buttonStyle(.bordered)
                    .accessibilityLabel("放大时间轴")
                if !isCompact {
                    Button("适应") { model.zoomToFit() }
                        .buttonStyle(.bordered)
                        .disabled(model.song == nil)
                }
                if let exported = model.lastExportedURL {
                    ShareLink(item: exported) {
                        if isCompact {
                            Label("分享导出文件",
                                  systemImage: "square.and.arrow.up")
                                .labelStyle(.iconOnly)
                        } else {
                            Label("分享导出文件",
                                  systemImage: "square.and.arrow.up")
                        }
                    }
                    .buttonStyle(.bordered)
                    .accessibilityLabel("分享导出文件")
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
        }
        .overlay(alignment: .trailing) { scrollFadeHint }
        .background(
            RoundedRectangle(cornerRadius: 24)
                .fill(Color.cardBackground)
        )
        .padding(.horizontal, 10)
        .padding(.top, 8)
    }

    // MARK: - 三栏

    private func mainColumns(width: CGFloat, isWide: Bool,
                             isVeryWide: Bool, isCompact: Bool) -> some View {
        // 栏宽随窗宽缩放（同安卓 MainActivity 公式思路），中间 lane 不被挤没。
        let libraryWidth: CGFloat = width >= 1400 ? 264 : (width >= 1200 ? 240 : 216)
        let exportWidth: CGFloat = width >= 1400 ? 344 : (width >= 1100 ? 308 : 288)
        let showLibrary = isVeryWide && model.showLibraryPane
            && !model.trackWindowMaximized
        let showExport = isWide && model.showExportPane
            && !model.trackWindowMaximized
        let centerWidth = width - 20
            - (showLibrary ? libraryWidth + 10 : 0)
            - (showExport ? exportWidth + 10 : 0)
        return HStack(spacing: 10) {
            if showLibrary {
                card { libraryColumn }
                    .frame(width: libraryWidth)
            }
            // 固定占位容器内做缩放/透明度动画，不引起三栏重排抖动；
            // 关闭后窗口移出层级，不留透明层挡点击，底部按钮恢复。
            ZStack(alignment: .bottom) {
                if model.trackWindowVisible {
                    card {
                        centerColumn(isCompact: isCompact,
                                     centerWidth: centerWidth)
                    }
                    .scaleEffect(
                        x: model.trackWindowMaximized
                            ? 1 : model.trackWindowWidthFrac,
                        y: model.trackWindowMaximized
                            ? 1 : model.trackWindowHeightFrac,
                        anchor: .topLeading)
                    .shadow(radius: model.trackWindowDragging ? 24 : 4)
                    .offset(model.trackWindowMaximized
                        ? .zero : model.trackWindowOffset)
                    .overlay(alignment: .trailing) {
                        if !model.trackWindowMaximized {
                            Color.clear.frame(width: 20)
                                .contentShape(Rectangle())
                                .gesture(DragGesture().onChanged { v in
                                    model.trackWindowWidthFrac = min(1, max(
                                        0.45,
                                        model.trackWindowWidthBase
                                            + v.translation.width / 800))
                                }.onEnded { _ in
                                    model.trackWindowWidthBase =
                                        model.trackWindowWidthFrac
                                })
                        }
                    }
                    .overlay(alignment: .bottom) {
                        if !model.trackWindowMaximized {
                            Color.clear.frame(height: 20)
                                .contentShape(Rectangle())
                                .gesture(DragGesture().onChanged { v in
                                    model.trackWindowHeightFrac = min(1, max(
                                        0.4,
                                        model.trackWindowHeightBase
                                            + v.translation.height / 800))
                                }.onEnded { _ in
                                    model.trackWindowHeightBase =
                                        model.trackWindowHeightFrac
                                })
                        }
                    }
                    .overlay(alignment: .bottomTrailing) {
                        if !model.trackWindowMaximized {
                            Color.clear.frame(width: 36, height: 36)
                                .contentShape(Rectangle())
                                .gesture(DragGesture().onChanged { v in
                                    model.trackWindowWidthFrac = min(1, max(
                                        0.45,
                                        model.trackWindowWidthBase
                                            + v.translation.width / 800))
                                    model.trackWindowHeightFrac = min(1, max(
                                        0.4,
                                        model.trackWindowHeightBase
                                            + v.translation.height / 800))
                                }.onEnded { _ in
                                    model.trackWindowWidthBase =
                                        model.trackWindowWidthFrac
                                    model.trackWindowHeightBase =
                                        model.trackWindowHeightFrac
                                })
                        }
                    }
                    .transition(.asymmetric(
                        insertion: .opacity
                            .combined(with: .scale(scale: 0.96))
                            .combined(with: .offset(y: 12)),
                        removal: .opacity
                            .combined(with: .scale(scale: 0.96))
                            .combined(with: .offset(y: 12))
                    ))
                } else {
                    Button {
                        model.trackWindowVisible = true
                    } label: {
                        Text(model.isPlaying
                            ? "预览轨道 ● 播放中 \(model.totalTicks > 0 ? model.playback.tick * 100 / model.totalTicks : 0)%（点此恢复）"
                            : "预览轨道（点此恢复）")
                            .padding(.horizontal, 18)
                            .padding(.vertical, 12)
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityLabel("恢复预览轨道窗口")
                    .padding(.bottom, 16)
                    .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(.easeOut(duration: model.trackWindowVisible ? 0.22 : 0.18),
                       value: model.trackWindowVisible)
            if showExport {
                card { exportPanel }
                    .frame(width: exportWidth)
            }
        }
        .padding(10)
        .frame(maxHeight: .infinity)
    }

    private func card<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .frame(maxHeight: .infinity)
            .background(Color.cardBackground)
            .clipShape(RoundedRectangle(cornerRadius: 24))
            .shadow(color: Color.black.opacity(0.06), radius: 4, y: 1)
    }

    // MARK: - 中栏：走带 + 信息 + 轨道时间线

    private func centerColumn(isCompact: Bool,
                              centerWidth: CGFloat) -> some View {
        VStack(spacing: 0) {
            // Windows 风格标题栏：最小化/最大化/关闭，点击立即生效
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 7)
                    .fill(Color(red: 0.91, green: 0.53, blue: 0.20))
                    .frame(width: 28, height: 28)
                    .overlay {
                        Image(systemName: "play.fill")
                            .font(.caption)
                            .foregroundStyle(.white)
                    }
                Text("预览轨道" + (model.song.map { " — \($0.fileName)" } ?? ""))
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                Button {
                    model.trackWindowVisible = false
                } label: {
                    Text("—").frame(width: 44, height: 44)
                }
                .accessibilityLabel("最小化预览轨道")
                Button {
                    model.trackWindowMaximized.toggle()
                } label: {
                    Text(model.trackWindowMaximized ? "❐" : "□")
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel("最大化或还原预览轨道")
                Button {
                    model.trackWindowVisible = false
                    model.trackWindowMaximized = false
                } label: {
                    Text("×").foregroundStyle(.red)
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel("关闭预览轨道")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
            .background(Color.capsuleBackground)
            .gesture(
                DragGesture()
                    .onChanged { value in
                        guard !model.trackWindowMaximized else { return }
                        model.trackWindowDragging = true
                        model.trackWindowOffset = CGSize(
                            width: min(300, max(-300,
                                model.trackWindowOffsetBase.width
                                    + value.translation.width)),
                            height: min(300, max(-100,
                                model.trackWindowOffsetBase.height
                                    + value.translation.height))
                        )
                    }
                    .onEnded { _ in
                        model.trackWindowOffsetBase = model.trackWindowOffset
                        model.trackWindowDragging = false
                    }
            )
            .onTapGesture(count: 2) {
                model.trackWindowMaximized.toggle()
            }
            TransportBar(model: model, playback: model.playback)
            songInfoBar
            Divider()
            if model.song == nil {
                emptyState
            } else if model.channels.isEmpty {
                Text("这个文件里没有可用的音符通道")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                trackArea(isCompact: isCompact, centerWidth: centerWidth)
            }
        }
    }

    private var songInfoBar: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let song = model.song {
                Text("\(song.fileName) · \(song.channels.count) 通道 · \(song.notes.count) 音符 · 时长 \(formatSeconds(song.durationSec)) · \(song.trackCount) 轨")
                    .font(.callout)
                    .lineLimit(1)
                    .truncationMode(.middle)
                let named = song.trackNames.filter {
                    !$0.trimmingCharacters(in: .whitespaces).isEmpty
                }
                if !named.isEmpty {
                    Text("轨道名：" + named.joined(separator: " / "))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            } else {
                Text("导入 MIDI 后，这里显示文件信息；左侧调音色与静音/独奏，右侧导出。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 2)
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Text("把 MIDI 变成命令方块音乐")
                .font(.title3)
                .bold()
            Text("导入 .mid/.midi 后按通道调音色、试听，再导出平坦地图、结构文件，或注入解密存档副本。")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            HStack(spacing: 10) {
                Button(model.isParsing ? "正在解析…" : "导入 .mid 文件") {
                    model.openImportDialog()
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.isParsing)
                    .buttonStyle(.bordered)
                    .disabled(model.isParsing)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func trackArea(isCompact: Bool,
                           centerWidth: CGFloat) -> some View {
        // iPhone compact 轨道头约 150pt；宽屏占中间栏约 38%（176...292，
        // 同安卓公式），且 lane 至少留 200pt。
        let desiredHead: CGFloat = isCompact
            ? 150
            : min(292, max(176, centerWidth * 0.38))
        let headWidth = max(120, min(desiredHead, centerWidth - 200))
        let headCompact = headWidth < 240
        let rowHeight: CGFloat = 112
        return VStack(spacing: 0) {
            HStack(spacing: 0) {
                Text("  轨道（M 静音 / S 独奏）")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(width: headWidth, alignment: .leading)
                RulerCanvas(model: model, playback: model.playback)
                    .frame(maxWidth: .infinity)
            }
            .frame(height: 32)
            .background(Color.capsuleBackground)
            Divider()
            ScrollView(.vertical) {
                HStack(alignment: .top, spacing: 0) {
                    VStack(spacing: 0) {
                        ForEach(model.channels, id: \.channel) { info in
                            TrackHeadRow(model: model, info: info,
                                         compact: headCompact)
                                .frame(width: headWidth, height: rowHeight)
                            Divider()
                        }
                    }
                    LaneCanvas(model: model, playback: model.playback,
                               rowHeight: rowHeight)
                        .frame(maxWidth: .infinity)
                        .frame(height: rowHeight * CGFloat(model.channels.count))
                }
            }
        }
    }

    // MARK: - 左栏：曲库

    private var libraryColumn: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("曲库")
                .font(.headline)
                .padding(.horizontal, 14)
                .padding(.top, 12)
            HStack(spacing: 8) {
                Button("导入 MIDI") { model.openImportDialog() }
                    .buttonStyle(.borderedProminent)
                    .accessibilityLabel("导入 MIDI")
                    .buttonStyle(.bordered)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            if model.libraryEntries.isEmpty {
                Text("导入过的 MIDI 会存在这里，点一下重新打开。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 14)
            } else {
                List {
                    ForEach(model.libraryEntries) { entry in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(entry.displayName)
                                .font(.callout)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .bold(model.song?.fileName == entry.displayName)
                            Text("\(entry.channelCount) 通道 · \(entry.noteCount) 音符 · \(formatSeconds(entry.durationSec))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            HStack(spacing: 8) {
                                Button("打开") { model.openLibraryEntry(entry) }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                Button("删除", role: .destructive) {
                                    model.removeLibraryEntry(entry)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
                .listStyle(.plain)
            }
            if !model.recentExports.isEmpty {
                Divider()
                Text("最近导出")
                    .font(.subheadline)
                    .bold()
                    .padding(.horizontal, 14)
                    .padding(.top, 8)
                ForEach(Array(model.recentExports.prefix(5).enumerated()),
                        id: \.offset) { _, record in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(record.fileName)
                            .font(.caption)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text(record.kindLabel)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 3)
                }
                Spacer(minLength: 8)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: - 右栏：导出面板

    private var exportPanel: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 14) {
                Text("导出设置")
                    .font(.headline)

                sectionLabel("导出格式")
                Menu {
                    ForEach(ExportKind.allCases) { kind in
                        Button {
                            model.exportFormat = kind
                        } label: {
                            if model.exportFormat == kind {
                                Label(kind.label, systemImage: "checkmark")
                            } else {
                                Text(kind.label)
                            }
                        }
                    }
                } label: {
                    HStack {
                        Text(model.exportFormat.label)
                            .lineLimit(1)
                        Spacer()
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(Color.capsuleBackground)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(.plain)
                Text(model.exportFormat.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)

                sectionLabel("命令样式")
                Menu {
                    ForEach(CommandStyle.allCases) { style in
                        Button {
                            model.commandStyle = style
                        } label: {
                            if model.commandStyle == style {
                                Label(style.label, systemImage: "checkmark")
                            } else {
                                Text(style.label)
                            }
                        }
                    }
                } label: {
                    HStack {
                        Text(model.commandStyle.label)
                            .lineLimit(1)
                        Spacer()
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(Color.capsuleBackground)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(.plain)
                Text(model.commandStyle.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)

                sectionLabel("背包预置方块")
                Toggle("启用预置", isOn: $model.inventoryPresetEnabled)
                if model.inventoryPresetEnabled {
                    Menu {
                        ForEach(InventoryPreset.hiddenBlocks, id: \.id) { block in
                            Button {
                                model.inventoryPresetBlockId = block.id
                            } label: {
                                if model.inventoryPresetBlockId == block.id {
                                    Label("\(block.label)（\(block.id)）",
                                          systemImage: "checkmark")
                                } else {
                                    Text("\(block.label)（\(block.id)）")
                                }
                            }
                        }
                    } label: {
                        HStack {
                            Text("\(model.inventoryPresetBlockLabel)（\(model.inventoryPresetBlockId)）")
                                .lineLimit(1)
                            Spacer()
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.caption)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(Color.capsuleBackground)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("预置方块类型")

                    Menu {
                        Section("快捷栏") {
                            ForEach(0..<9, id: \.self) { slot in
                                Button {
                                    model.inventoryPresetSlot = slot
                                } label: {
                                    if model.inventoryPresetSlot == slot {
                                        Label("快捷栏 \(slot + 1)",
                                              systemImage: "checkmark")
                                    } else {
                                        Text("快捷栏 \(slot + 1)")
                                    }
                                }
                            }
                        }
                        Section("背包") {
                            ForEach(9..<36, id: \.self) { slot in
                                Button {
                                    model.inventoryPresetSlot = slot
                                } label: {
                                    if model.inventoryPresetSlot == slot {
                                        Label("背包 \(slot - 8)",
                                              systemImage: "checkmark")
                                    } else {
                                        Text("背包 \(slot - 8)")
                                    }
                                }
                            }
                        }
                    } label: {
                        HStack {
                            Text("格子：\(model.inventoryPresetSlotLabel)")
                                .lineLimit(1)
                            Spacer()
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.caption)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(Color.capsuleBackground)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("预置格子")

                    Stepper(
                        "数量 \(model.inventoryPresetCount)",
                        value: $model.inventoryPresetCount,
                        in: 1...64
                    )
                    HStack(spacing: 8) {
                        ForEach([1, 16, 64], id: \.self) { count in
                            Button("\(count)") {
                                model.inventoryPresetCount = count
                            }
                            .buttonStyle(.bordered)
                            .frame(maxWidth: .infinity)
                        }
                    }

                    if model.inventoryPresetBlockId ==
                        "minecraft:structure_block" {
                        TextField(
                            "结构名（留空用 \(model.structureName)）",
                            text: $model.inventoryPresetStructureName
                        )
                        .textFieldStyle(.roundedBorder)
                        .autocorrectionDisabled()
                    }
                    Text("平坦地图/国际版/注入存档导出时把所选方块放进玩家背包指定格，结构文件不带背包；注入存档会替换该格原有物品。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                sectionLabel("歌曲")
                TextField("歌名", text: $model.title)
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
                TextField("结构名", text: $model.structureName)
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
                VStack(alignment: .leading, spacing: 2) {
                    Text("移调 \(model.transpose > 0 ? "+" : "")\(model.transpose) 半音")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Slider(
                        value: Binding(
                            get: { Double(model.transpose) },
                            set: { model.transpose = Int($0.rounded()) }
                        ),
                        in: -12...12,
                        step: 1,
                        onEditingChanged: { editing in
                            if !editing { model.setTranspose(model.transpose) }
                        }
                    )
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("变速 \(String(format: "%.2f", model.speed))×")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Slider(
                        value: Binding(
                            get: { model.speed },
                            set: { model.speed = ($0 * 20).rounded() / 20 }
                        ),
                        in: 0.5...2.0,
                        onEditingChanged: { editing in
                            if !editing { model.setSpeed(model.speed) }
                        }
                    )
                }

                sectionLabel("摆放")
                Picker("摆放", selection: $model.layoutKind) {
                    Text("紧凑满铺").tag(LayoutKind.dense)
                    Text("螺旋").tag(LayoutKind.spiral)
                }
                .pickerStyle(.segmented)
                Text(model.layoutKind == .dense
                    ? "每层填满、层末升格反向，占地小、塔更矮。"
                    : "螺旋上升塔，占地更大、外观好看，适合短歌。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text("占地边长 \(model.side)×\(model.side)\(model.sideManual ? "（手动）" : "（自动）")")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("自动")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Toggle("自动", isOn: Binding(
                            get: { !model.sideManual },
                            set: { autoOn in
                                if autoOn {
                                    model.sideManual = false
                                    model.refreshAutoSide()
                                }
                            }
                        ))
                        .labelsHidden()
                    }
                    Slider(
                        value: Binding(
                            get: { Double(model.side) },
                            set: { newValue in
                                model.side = min(32, max(8,
                                    Int((newValue / 2).rounded()) * 2))
                                model.sideManual = true
                            }
                        ),
                        in: 8...32,
                        step: 2
                    )
                }

                sectionLabel("结构预览")
                StructurePreview(
                    estimate: model.estimate,
                    layoutKind: model.layoutKind,
                    side: model.side
                )

                sectionLabel("试听音色")
                Text("当前：\(model.soundPackLabel)")
                    .font(.callout)
                HStack(spacing: 8) {
                    Button("导入音色包") { model.openSoundPackDialog() }
                        .buttonStyle(.bordered)
                        .accessibilityLabel("导入音色包")
                        .frame(maxWidth: .infinity)
                    Button("切回内置") { model.useBuiltinPack() }
                        .buttonStyle(.bordered)
                        .frame(maxWidth: .infinity)
                }
                Text("音色包：zip 或多个 wav/mp3，文件名 harp/bass/guitar/bell/flute/bd/snare/hat 自动对应乐器。内置为 CC0 采样。")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                VStack(alignment: .leading, spacing: 4) {
                    Text("实时估算")
                        .font(.callout)
                        .bold()
                    if let estimate = model.estimate {
                        Text("命令方块约 \(estimate.blocks) 个 · 事件 \(estimate.events) 个")
                            .font(.callout)
                        Text("尺寸 \(estimate.sizeX)×\(estimate.sizeY)×\(estimate.sizeZ)（塔高 \(estimate.sizeY) 格）")
                            .font(.callout)
                    } else {
                        Text(model.song != nil ? "估算不可用" : "导入 MIDI 后显示方块数与尺寸")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(Color.capsuleBackground)
                .clipShape(RoundedRectangle(cornerRadius: 14))

                Button("生成并导出") {
                    model.launchExport(kind: model.exportFormat)
                }
                .buttonStyle(.borderedProminent)
                .accessibilityLabel("导出")
                .frame(maxWidth: .infinity)
                .disabled(model.song == nil || model.exportingLabel != nil)
                Text("静音/独奏、音色覆盖、轨道音量、移调、变速对试听和导出都生效；重复叠音自动合并。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(16)
        }
    }

    private func sectionLabel(_ text: String) -> some View {
        Text(text)
            .font(.callout)
            .bold()
            .foregroundStyle(Color.mapGreen)
    }

    // MARK: - 状态栏 / 导出遮罩

    private func statusBar(isCompact: Bool) -> some View {
        HStack(spacing: 8) {
            Circle()
                .fill(Color.mapGreen)
                .frame(width: 8, height: 8)
            Text(model.status)
                .font(.caption)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            if !isCompact, let estimate = model.estimate {
                Text("约 \(estimate.blocks) 方块 · \(estimate.sizeX)×\(estimate.sizeY)×\(estimate.sizeZ)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Text(model.isPlaying ? "● 播放中" : "○ 已停止")
                .font(.caption)
                .foregroundStyle(model.isPlaying ? Color.mapGreen : Color.secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(Color.pageBackground)
    }

    private func exportOverlay(label: String) -> some View {
        ZStack {
            Color.black.opacity(0.35)
                .ignoresSafeArea()
            VStack(spacing: 12) {
                Text(label)
                    .font(.headline)
                ProgressView(value: Double(model.exportProgress), total: 1.0)
                    .progressViewStyle(.linear)
                    .frame(width: 280)
                Text("\(model.exportStage) \(Int((model.exportProgress * 100).rounded()))%")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("取消导出", role: .destructive) {
                    model.cancelExport()
                }
                .buttonStyle(.bordered)
            }
            .padding(24)
            .background(Color.pageBackground)
            .clipShape(RoundedRectangle(cornerRadius: 24))
            .shadow(radius: 12)
        }
    }
}

// MARK: - 走带（单独订阅 PlaybackState，tick 变化只刷新这里与画布）

struct TransportBar: View {
    @ObservedObject var model: AppModel
    @ObservedObject var playback: PlaybackState

    var body: some View {
        HStack(spacing: 8) {
            Button {
                model.startPlayback()
            } label: {
                Image(systemName: "play.fill").frame(width: 28, height: 28)
            }
            .buttonStyle(.borderedProminent)
            .disabled(model.song == nil || model.isPlaying)
            .accessibilityLabel("播放")
            Button {
                model.stopPlayback()
            } label: {
                Image(systemName: "stop.fill").frame(width: 28, height: 28)
            }
            .buttonStyle(.bordered)
            .disabled(model.song == nil || !model.isPlaying)
            .accessibilityLabel("暂停")
            Text(formatTickTime(min(max(playback.tick, 0), model.totalTicks)))
                .font(.callout)
                .monospacedDigit()
            Slider(
                value: Binding(
                    get: { Double(min(playback.tick, model.totalTicks)) },
                    set: { playback.tick = Int($0.rounded()) }
                ),
                in: 0...Double(max(model.totalTicks, 1)),
                onEditingChanged: { editing in
                    if !editing { model.seek(toTick: playback.tick) }
                }
            )
            .disabled(model.song == nil)
            .accessibilityLabel("播放进度")
            Text(formatTickTime(model.totalTicks))
                .font(.callout)
                .foregroundStyle(.secondary)
                .monospacedDigit()
            Button("适应") { model.zoomToFit() }
                .buttonStyle(.bordered)
                .disabled(model.song == nil)
                .lineLimit(1)
                .fixedSize()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }
}

// MARK: - 命令方块小图标（与应用图标同源配色，程序绘制）

struct CommandBlockGlyph: View {
    var body: some View {
        Canvas { context, size in
            let w = size.width
            let h = size.height
            func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                CGPoint(x: x / 108 * w, y: y / 108 * h)
            }
            func polygon(_ points: [(CGFloat, CGFloat)], _ color: Color) {
                var path = Path()
                path.move(to: point(points[0].0, points[0].1))
                for p in points.dropFirst() { path.addLine(to: point(p.0, p.1)) }
                path.closeSubpath()
                context.fill(path, with: .color(color))
            }
            polygon([(54, 18), (88, 36), (54, 54), (20, 36)],
                    Color(red: 0.949, green: 0.635, blue: 0.294))
            polygon([(20, 36), (54, 54), (54, 92), (20, 74)],
                    Color(red: 0.788, green: 0.416, blue: 0.141))
            polygon([(54, 54), (88, 36), (88, 74), (54, 92)],
                    Color(red: 0.878, green: 0.498, blue: 0.180))
            polygon([(46, 40), (70, 54), (46, 68)], .white)
        }
    }
}

// MARK: - 轨道头一行

struct TrackHeadRow: View {
    @ObservedObject var model: AppModel
    let info: ChannelInfo
    let compact: Bool

    private var sound: Sound {
        model.soundOverrides[info.channel] ?? info.defaultSound
    }
    private var muted: Bool { model.mutedChannels.contains(info.channel) }
    private var solo: Bool { model.soloChannels.contains(info.channel) }
    private var volume: Double { model.channelVolumes[info.channel] ?? 1.0 }

    var body: some View {
        // 静音只淡 lane 里的音符，轨道头控件不淡（方便随时取消静音）。
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Text("Ch\(info.channel + 1)")
                    .font(.callout)
                    .bold()
                    .lineLimit(1)
                if !compact {
                    Text(info.isDrums ? "鼓轨" : gmFamilyName(info.program))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Text("\(info.noteCount) 音符 · \(info.minMidi)–\(info.maxMidi)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                toggleChip("M", active: muted, color: .red,
                           label: "通道\(info.channel + 1) \(muted ? "取消静音" : "静音")") {
                    model.toggleMute(info.channel)
                }
                toggleChip("S", active: solo, color: .orange,
                           label: "通道\(info.channel + 1) \(solo ? "取消独奏" : "独奏")") {
                    model.toggleSolo(info.channel)
                }
            }
            Menu {
                ForEach(Sound.allCases, id: \.id) { candidate in
                    Button {
                        model.changeSound(info: info, newSound: candidate)
                    } label: {
                        let label = candidate == .drums
                            ? "\(candidate.label)（\(candidate.id)）"
                            : "\(candidate.label)（\(candidate.id)，基准 \(candidate.base)）"
                        if candidate == sound {
                            Label(label, systemImage: "checkmark")
                        } else {
                            Text(label)
                        }
                    }
                }
            } label: {
                HStack(spacing: 2) {
                    Text(compact ? sound.label : "音色：\(sound.label)（\(sound.id)）")
                        .font(.caption)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption2)
                }
                .padding(.horizontal, 8)
                .frame(minHeight: 28)
                .background(Color.capsuleBackground)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("通道\(info.channel + 1) 音色：\(sound.label)")
            HStack(spacing: 4) {
                if !compact {
                    Text("音量")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Slider(
                    value: Binding(
                        get: { volume },
                        set: { model.setChannelVolume(info.channel, $0) }
                    ),
                    in: 0...1,
                    onEditingChanged: { editing in
                        if !editing { model.commitChannelVolume() }
                    }
                )
                // 命中区加高，视觉不变
                .frame(minHeight: 32)
                .contentShape(Rectangle())
                .accessibilityLabel("通道\(info.channel + 1) 音量")
                Text("\(Int((volume * 100).rounded()))%")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .frame(width: 34, alignment: .trailing)
                    .monospacedDigit()
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
    }

    private func toggleChip(
        _ label: String, active: Bool, color: Color, label a11yLabel: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(label)
                .font(.caption)
                .bold()
                // 触控目标约 40pt
                .frame(width: 40, height: 36)
                .background(active ? color : Color.capsuleBackground)
                .foregroundStyle(active ? Color.white : Color.secondary)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(a11yLabel)
    }
}

// MARK: - 标尺与音轨画布

struct RulerCanvas: View {
    @ObservedObject var model: AppModel
    @ObservedObject var playback: PlaybackState

    var body: some View {
        Canvas { context, size in
            let pxPerTick = model.pxPerTick
            let offset = model.timelineOffsetPx
            let rulerTicks = 2 * AppModel.ticksPerSecond // 每 2 秒一格
            let startTick = max(0, Int(offset / pxPerTick))
            let endTick = Int((offset + Double(size.width)) / pxPerTick) + 1
            var tick = (startTick / rulerTicks) * rulerTicks
            while tick <= endTick {
                let x = CGFloat(Double(tick) * pxPerTick - offset)
                var line = Path()
                line.move(to: CGPoint(x: x, y: size.height - 8))
                line.addLine(to: CGPoint(x: x, y: size.height))
                context.stroke(line, with: .color(.secondary), lineWidth: 1)
                context.draw(
                    Text(formatTickTime(tick))
                        .font(.system(size: 10))
                        .foregroundColor(.secondary),
                    at: CGPoint(x: x + 3, y: 9),
                    anchor: .leading
                )
                tick += rulerTicks
            }
            // 播放头
            let playX = CGFloat(Double(playback.tick) * pxPerTick - offset)
            if playX >= 0 && playX <= size.width {
                var line = Path()
                line.move(to: CGPoint(x: playX, y: 0))
                line.addLine(to: CGPoint(x: playX, y: size.height))
                context.stroke(line, with: .color(.red), lineWidth: 1.5)
            }
        }
        .gesture(seekGesture)
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { width in
            model.laneWidthPx = Double(width)
        }
    }

    private var seekGesture: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                let tick = Int(((Double(value.location.x) +
                    model.timelineOffsetPx) / model.pxPerTick).rounded())
                playback.tick = min(max(tick, 0), model.totalTicks)
            }
            .onEnded { _ in
                model.seek(toTick: playback.tick)
            }
    }
}

struct LaneCanvas: View {
    @ObservedObject var model: AppModel
    @ObservedObject var playback: PlaybackState
    let rowHeight: CGFloat
    @Environment(\.colorScheme) private var colorScheme

    // 深色底用亮色；浅色底用深色（不用 yellow/mint/cyan 等浅色，保证对比）。
    private static let darkChannelColors: [Color] = [
        .orange, .blue, .green, .purple, .pink, .teal,
        .indigo, .brown, .cyan, .mint, .red, .yellow,
        .orange, .blue, .green, .gray,
    ]
    private static let lightChannelColors: [Color] = [
        Color(red: 0.85, green: 0.42, blue: 0.05),
        Color(red: 0.10, green: 0.35, blue: 0.85),
        Color(red: 0.10, green: 0.55, blue: 0.25),
        Color(red: 0.45, green: 0.25, blue: 0.75),
        Color(red: 0.80, green: 0.20, blue: 0.45),
        Color(red: 0.00, green: 0.50, blue: 0.50),
        Color(red: 0.25, green: 0.30, blue: 0.80),
        Color(red: 0.50, green: 0.32, blue: 0.18),
        Color(red: 0.00, green: 0.45, blue: 0.65),
        Color(red: 0.05, green: 0.60, blue: 0.40),
        Color(red: 0.85, green: 0.15, blue: 0.15),
        Color(red: 0.70, green: 0.52, blue: 0.00),
        Color(red: 0.85, green: 0.42, blue: 0.05),
        Color(red: 0.10, green: 0.35, blue: 0.85),
        Color(red: 0.10, green: 0.55, blue: 0.25),
        Color(red: 0.40, green: 0.40, blue: 0.42),
    ]

    private var channelColors: [Color] {
        colorScheme == .dark
            ? Self.darkChannelColors : Self.lightChannelColors
    }

    var body: some View {
        Canvas { context, size in
            guard let song = model.song else { return }
            let pxPerTick = model.pxPerTick
            let offset = model.timelineOffsetPx
            let startTick = Int(offset / pxPerTick) - 1
            let endTick = Int((offset + Double(size.width)) / pxPerTick) + 1
            let channels = model.channels
            // 索引走 AppModel 缓存，不在每 tick 重建字典
            let laneIndex = model.laneIndex
            let rowIndex = laneIndex.rowIndex
            let infoByChannel = laneIndex.infoByChannel
            let muted = model.effectiveMuted
            let colors = channelColors
            // 行分隔线
            for row in 0...channels.count {
                let y = CGFloat(row) * rowHeight
                var line = Path()
                line.move(to: CGPoint(x: 0, y: y))
                line.addLine(to: CGPoint(x: size.width, y: y))
                context.stroke(line, with: .color(Color.secondary.opacity(0.25)),
                               lineWidth: 0.5)
            }
            // 可见音符：二分定位起始下标，只遍历窗口内音符
            let notes = song.notes
            var lo = 0
            var hi = notes.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if notes[mid].gameTick < startTick {
                    lo = mid + 1
                } else {
                    hi = mid
                }
            }
            var index = lo
            let noteWidth = max(CGFloat(pxPerTick * 2), 3)
            while index < notes.count && notes[index].gameTick <= endTick {
                let note = notes[index]
                index += 1
                guard let row = rowIndex[note.channel],
                      let info = infoByChannel[note.channel] else { continue }
                let x = CGFloat(Double(note.gameTick) * pxPerTick - offset)
                // 音高在行内映射：通道音域内高音在上、低音在下
                let range = max(info.maxMidi - info.minMidi, 1)
                let ratio = Double(note.midi - info.minMidi) / Double(range)
                let y = CGFloat(row) * rowHeight +
                    CGFloat(1 - ratio) * (rowHeight - 14) + 4
                // 静音只淡 lane 音符，不淡轨道头控件
                let dimmed = muted.contains(note.channel)
                let color = colors[note.channel % colors.count]
                    .opacity(dimmed ? 0.22 : 0.92)
                let rect = CGRect(x: x, y: y, width: noteWidth, height: 6)
                context.fill(
                    Path(roundedRect: rect, cornerRadius: 2),
                    with: .color(color)
                )
            }
            // 播放头
            let playX = CGFloat(Double(playback.tick) * pxPerTick - offset)
            if playX >= 0 && playX <= size.width {
                var line = Path()
                line.move(to: CGPoint(x: playX, y: 0))
                line.addLine(to: CGPoint(x: playX, y: size.height))
                context.stroke(line, with: .color(.red), lineWidth: 1.5)
            }
        }
        .background(Color.pageBackground.opacity(0.5))
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    let tick = Int(((Double(value.location.x) +
                        model.timelineOffsetPx) / model.pxPerTick).rounded())
                    playback.tick = min(max(tick, 0), model.totalTicks)
                }
                .onEnded { _ in
                    model.seek(toTick: playback.tick)
                }
        )
    }
}

// MARK: - 结构预览（等距三面明暗塔，与安卓 StructurePreview 同算法）

struct StructurePreview: View {
    let estimate: Estimate?
    let layoutKind: LayoutKind
    let side: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Canvas { context, size in
                let sizeX = estimate?.sizeX ?? side
                let sizeY = estimate?.sizeY ?? 8
                let sizeZ = estimate?.sizeZ ?? side
                func stepFor(_ n: Int) -> Int { max(1, (n + 13) / 14) }
                let stepX = stepFor(sizeX)
                let stepY = stepFor(sizeY)
                let stepZ = stepFor(sizeZ)
                let drawX = (sizeX + stepX - 1) / stepX
                let drawY = (sizeY + stepY - 1) / stepY
                let drawZ = (sizeZ + stepZ - 1) / stepZ
                let unitW = size.width / (CGFloat(drawX + drawZ) * 0.87 + 2)
                let unitH = size.height /
                    (CGFloat(drawY) * 1.35 + CGFloat(drawX + drawZ) * 0.5 + 2)
                let u = max(min(unitW, unitH), 2)
                let originX = size.width / 2
                let groundY = size.height - u * 1.6
                func project(_ gx: Int, _ gy: Int, _ gz: Int) -> CGPoint {
                    CGPoint(
                        x: originX + CGFloat(gx - gz) * u * 0.87,
                        y: groundY - CGFloat(gx + gz) * u * 0.5 -
                            CGFloat(gy) * u * 1.35
                    )
                }
                func cube(_ gx: Int, _ gy: Int, _ gz: Int,
                          top: Color, left: Color, right: Color) {
                    let c = project(gx, gy, gz)
                    let hw = u * 0.87
                    let hh = u * 0.5
                    let vh = u * 1.35
                    var topPath = Path()
                    topPath.move(to: CGPoint(x: c.x, y: c.y - vh))
                    topPath.addLine(to: CGPoint(x: c.x + hw, y: c.y - vh + hh))
                    topPath.addLine(to: CGPoint(x: c.x, y: c.y - vh + 2 * hh))
                    topPath.addLine(to: CGPoint(x: c.x - hw, y: c.y - vh + hh))
                    topPath.closeSubpath()
                    var leftPath = Path()
                    leftPath.move(to: CGPoint(x: c.x - hw, y: c.y - vh + hh))
                    leftPath.addLine(to: CGPoint(x: c.x, y: c.y - vh + 2 * hh))
                    leftPath.addLine(to: CGPoint(x: c.x, y: c.y + 2 * hh - u * 0.35))
                    leftPath.addLine(to: CGPoint(x: c.x - hw, y: c.y + hh - u * 0.35))
                    leftPath.closeSubpath()
                    var rightPath = Path()
                    rightPath.move(to: CGPoint(x: c.x + hw, y: c.y - vh + hh))
                    rightPath.addLine(to: CGPoint(x: c.x, y: c.y - vh + 2 * hh))
                    rightPath.addLine(to: CGPoint(x: c.x, y: c.y + 2 * hh - u * 0.35))
                    rightPath.addLine(to: CGPoint(x: c.x + hw, y: c.y + hh - u * 0.35))
                    rightPath.closeSubpath()
                    context.fill(leftPath, with: .color(left))
                    context.fill(rightPath, with: .color(right))
                    context.fill(topPath, with: .color(top))
                }
                let topColor = Color(red: 0.878, green: 0.541, blue: 0.235)
                let leftColor = Color(red: 0.725, green: 0.416, blue: 0.157)
                let rightColor = Color(red: 0.561, green: 0.310, blue: 0.106)
                let topAlt = Color(red: 0.788, green: 0.463, blue: 0.184)
                for gy in 0..<drawY {
                    for gz in stride(from: drawZ - 1, through: 0, by: -1) {
                        for gx in 0..<drawX {
                            let onShell = gx == 0 || gz == 0 ||
                                gx == drawX - 1 || gz == drawZ - 1 ||
                                gy == drawY - 1
                            let filled = layoutKind == .dense
                                ? onShell
                                : (gx == 0 || gz == 0 ||
                                   gx == drawX - 1 || gz == drawZ - 1)
                            if !filled { continue }
                            let alt = (gx + gz + gy) % 3 == 0
                            cube(gx, gy, gz,
                                 top: alt ? topAlt : topColor,
                                 left: leftColor, right: rightColor)
                        }
                    }
                }
                // 按钮标记：紧凑布局在塔底北面，螺旋在塔底上方
                let buttonPos = layoutKind == .dense
                    ? project(0, 0, -1)
                    : project(0, 1, drawZ - 1)
                let radius = max(u * 0.42, 4)
                let center = CGPoint(x: buttonPos.x, y: buttonPos.y - u * 0.4)
                let circle = Path(ellipseIn: CGRect(
                    x: center.x - radius, y: center.y - radius,
                    width: radius * 2, height: radius * 2
                ))
                context.fill(circle, with: .color(Color(red: 0.961, green: 0.961, blue: 0.961)))
                context.stroke(circle,
                               with: .color(Color(red: 0.259, green: 0.259, blue: 0.259)),
                               lineWidth: 2)
            }
            .frame(height: 190)
            .background(Color.capsuleBackground)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            Text(estimate == nil
                ? "导入 MIDI 后显示塔形预览（占地 \(side)×\(side)）"
                : "\(layoutKind == .dense ? "紧凑满铺" : "螺旋") · 尺寸 \(estimate!.sizeX)×\(estimate!.sizeY)×\(estimate!.sizeZ) · \(estimate!.blocks) 个命令方块 · 白点为按钮位置")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}
