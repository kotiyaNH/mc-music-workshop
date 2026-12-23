import SwiftUI
import UniformTypeIdentifiers

// MARK: - UI2 设置 Sheet + 引导页（全重写路4）
// 深色玻璃 Sheet，右上纯白圆形 ✓ 关闭，高圆角分组卡：
// 外观 / 播放 / 语法 / 模块 / 曲库文件 / 关于 / 诊断。
// 每行真实接线（主题、模糊、动画、循环、倍速、移调、音量、
// 歌词、睡眠、语法、模块隐藏、重命名、回收站、同步包、
// 日志查看/导出/清空），无摆设行。玻璃一屏一层：分组卡用
// 暗底实色+细描边，不叠透文字压文字；白字底色压暗保对比。

/// 设置引擎接口协议占位（新逻辑层实现后替换适配器）。
protocol UI2SettingsEngine: AnyObject {
    var desktop: DesktopStore { get }
    var workshop: WorkshopStore { get }
}

final class UI2SettingsEngineAdapter: UI2SettingsEngine {
    static let shared = UI2SettingsEngineAdapter()
    var desktop: DesktopStore { DesktopStore.shared }
    var workshop: WorkshopStore { WorkshopStore.shared }
}

struct UI2SettingsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var engine: PlayerEngine
    @EnvironmentObject private var soundFonts: SoundFontStore
    @ObservedObject private var desktop = DesktopStore.shared
    @ObservedObject private var workshop = WorkshopStore.shared
    @AppStorage("themeModeV3") private var themeModeRaw =
        ThemeMode.system.rawValue

    /// 父级导航回调（打开工坊/音色页/说明）；未传时用内建
    /// 说明 Sheet 与音色分组兜底，按钮永不落空。
    var onOpenWorkshop: (() -> Void)? = nil
    var onOpenSoundFont: (() -> Void)? = nil
    var onOpenHelp: (() -> Void)? = nil

    @State private var renameTarget: Song?
    @State private var renameText = ""
    @State private var deleteTarget: Song?
    @State private var statusText: String?
    @State private var trashTick = 0
    @State private var emptyTrashConfirm = false
    @State private var clearRecordsConfirm = false
    @State private var showLogs = false
    @State private var logTick = 0
    @State private var clearLogsConfirm = false
    @State private var showHelp = false
    @State private var syncStatus = ""
    @State private var syncShareURL: URL?
    @State private var logShareURL: URL?

    private var trashFiles: [URL] {
        _ = trashTick
        return library.trashFiles()
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 22) {
                    Text("设置")
                        .font(DesignTokens.titleFont(30))
                        .foregroundStyle(.white)
                        .padding(.top, 8)
                    appearanceGroup
                    playbackGroup
                    syntaxGroup
                    modulesGroup
                    libraryGroup
                    aboutGroup
                    diagnosticsGroup
                    if let statusText {
                        Text(statusText)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(Color(hex: 0x7EE2A8))
                    }
                }
                .padding(.horizontal, DesignTokens.margin)
                .padding(.bottom, 40)
                .frame(maxWidth: 680, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            WhiteCircleButton(systemImage: "checkmark", size: 48) {
                dismiss()
            }
            .accessibilityLabel("完成并关闭设置")
            .padding(.top, 14)
            .padding(.trailing, DesignTokens.margin)
        }
        .background(DesignTokens.canvas)
        .preferredColorScheme(.dark)
        .alert("重命名曲目", isPresented: Binding(
            get: { renameTarget != nil },
            set: { if !$0 { renameTarget = nil } })) {
            TextField("新名称", text: $renameText)
            Button("取消", role: .cancel) { renameTarget = nil }
            Button("保存") {
                if let song = renameTarget {
                    let wasCurrent = engine.currentSong?.id == song.id
                    if let renamed = library.rename(
                        song: song, newTitle: renameText), wasCurrent {
                        engine.load(song: renamed,
                                    autoplay: engine.isPlaying)
                    }
                    statusText = "已重命名"
                }
                renameTarget = nil
            }
        }
        .confirmationDialog("移入回收站？", isPresented: Binding(
            get: { deleteTarget != nil },
            set: { if !$0 { deleteTarget = nil } }),
                            titleVisibility: .visible) {
            Button("移入回收站", role: .destructive) {
                if let song = deleteTarget {
                    library.delete(song: song)
                    trashTick += 1
                    statusText = "已移入回收站，可在曲库文件里恢复"
                }
                deleteTarget = nil
            }
            Button("取消", role: .cancel) { deleteTarget = nil }
        } message: {
            Text(deleteTarget.map {
                "「\($0.displayTitle(in: library.songs))」将移入"
                    + "回收站，可恢复或清空。"
            } ?? "")
        }
        .confirmationDialog("清空回收站？",
                            isPresented: $emptyTrashConfirm,
                            titleVisibility: .visible) {
            Button("清空", role: .destructive) {
                let removed = library.emptyTrash()
                trashTick += 1
                statusText = "回收站已清空（\(removed) 首）"
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("回收站里 \(trashFiles.count) 首曲目将被真删，"
                 + "不可恢复。")
        }
        .confirmationDialog("清空导出记录？",
                            isPresented: $clearRecordsConfirm,
                            titleVisibility: .visible) {
            Button("清空", role: .destructive) {
                ExportRecordStore.clear()
                workshop.clearExportRecords()
                statusText = "导出记录已清空"
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("只清记录列表，已导出的文件不受影响。")
        }
        .confirmationDialog("清空诊断日志？",
                            isPresented: $clearLogsConfirm,
                            titleVisibility: .visible) {
            Button("清空", role: .destructive) {
                AppLog.clear()
                AppLog.action("日志已清空")
                logTick += 1
                statusText = "日志已清空"
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("内存与落盘日志都会删除，不可恢复。")
        }
        .sheet(isPresented: $showHelp) { helpSheet }
        .sheet(item: Binding(
            get: { syncShareURL.map { WorkshopShareFile(url: $0) } },
            set: { if $0 == nil { syncShareURL = nil } })) { file in
            ShareSheet(items: [file.url])
        }
        .sheet(item: Binding(
            get: { logShareURL.map { WorkshopShareFile(url: $0) } },
            set: { if $0 == nil { logShareURL = nil } })) { file in
            ShareSheet(items: [file.url])
        }
        .onAppear { AppLog.install() }
    }

    // MARK: 分组卡骨架

    private func group<Content: View>(
        _ title: String, icon: String, color: Color,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: icon)
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(color)
                .tracking(1)
            VStack(alignment: .leading, spacing: 14) {
                content()
            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.white.opacity(0.06),
                        in: RoundedRectangle(
                            cornerRadius: DesignTokens.cardRadius,
                            style: .continuous))
            .overlay(RoundedRectangle(
                cornerRadius: DesignTokens.cardRadius,
                style: .continuous)
                .stroke(Color.white.opacity(0.14), lineWidth: 0.5))
        }
    }

    private func toggleRow(_ title: String, subtitle: String,
                           isOn: Binding<Bool>) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.white)
                Text(subtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.55))
            }
            Spacer()
            Toggle(title, isOn: isOn)
                .labelsHidden()
                .tint(Color(hex: 0x2DD4BF))
        }
    }

    private func actionRow(_ title: String, icon: String,
                           destructive: Bool = false,
                           action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .semibold))
                    .frame(width: 24)
                Text(title)
                    .font(.system(size: 15, weight: .medium))
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.white.opacity(0.4))
            }
            .foregroundStyle(destructive
                             ? Color(hex: 0xFF9D94) : .white)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func chipRow<T: Hashable>(
        options: [(T, String)], selection: Binding<T>
    ) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(options, id: \.0) { option in
                    Button {
                        selection.wrappedValue = option.0
                    } label: {
                        Text(option.1)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(
                                selection.wrappedValue == option.0
                                    ? .black : .white)
                            .padding(.horizontal, 15)
                            .padding(.vertical, 9)
                            .background(
                                selection.wrappedValue == option.0
                                    ? Color.white
                                    : Color.white.opacity(0.12),
                                in: Capsule())
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(
                        selection.wrappedValue == option.0
                            ? .isSelected : [])
                }
            }
        }
    }

    // MARK: 外观

    private var appearanceGroup: some View {
        group("外观", icon: "paintpalette",
              color: Color(hex: 0xF0ABFC)) {
            chipRow(options: ThemeMode.allCases.map {
                ($0.rawValue, $0.label)
            }, selection: $themeModeRaw)
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("背景模糊")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(.white)
                    Spacer()
                    Text("\(Int(desktop.config.blurPercent))%")
                        .font(.system(size: 13, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.6))
                }
                Slider(value: Binding(
                    get: { desktop.config.blurPercent },
                    set: { desktop.setBlurPercent($0) }),
                       in: 0...30, step: 1)
                    .tint(Color(hex: 0xF0ABFC))
                Text("0% 为静态深底，默认 12%")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.55))
            }
            toggleRow("优雅动画",
                      subtitle: "环境光流动与页面过渡动画",
                      isOn: Binding(
                        get: { desktop.config.elegantMotion },
                        set: { desktop.setElegantMotion($0) }))
        }
    }

    // MARK: 播放

    private var playbackGroup: some View {
        group("播放", icon: "play.circle",
              color: Color(hex: 0x7EE2A8)) {
            chipRow(options: LoopMode.allCases.map {
                ($0, $0.label)
            }, selection: $engine.loopMode)
            chipRow(options: PlayerEngine.speeds.map {
                ($0, String(format: "%.2g×", $0))
            }, selection: Binding(get: { engine.rate },
                                   set: { engine.setRate($0) }))
            Stepper("移调：\(engine.transpose > 0 ? "+" : "")"
                    + "\(engine.transpose) 半音（鼓不移）",
                    value: Binding(get: { engine.transpose },
                                   set: { engine.setTranspose($0) }),
                    in: -12...12)
                .font(.system(size: 15))
                .foregroundStyle(.white)
            HStack(spacing: 12) {
                Text("主音量")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.white)
                Slider(value: Binding(
                    get: { Double(engine.masterVolume) },
                    set: { engine.setMasterVolume(Float($0),
                                                  commit: false) }),
                       in: 0...1, onEditingChanged: { editing in
                    if !editing {
                        engine.setMasterVolume(engine.masterVolume,
                                               commit: true)
                    }
                })
                    .tint(Color(hex: 0x7EE2A8))
                Text("\(Int(engine.masterVolume * 100))%")
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.6))
                    .frame(width: 42, alignment: .trailing)
            }
            toggleRow("显示歌词", subtitle: "播放页歌词条",
                      isOn: $engine.showLyrics)
            toggleRow("练习提速",
                      subtitle: "AB 循环每圈 +0.05×",
                      isOn: $engine.practiceSpeedUp)
            Picker("睡眠定时", selection: Binding(
                get: { engine.sleepRemaining
                    .map { Int(($0 / 60).rounded(.up)) } ?? 0 },
                set: { engine.setSleepTimer(
                    minutes: $0 == 0 ? nil : $0) })) {
                Text("关闭").tag(0)
                ForEach([15, 30, 45, 60], id: \.self) { minutes in
                    Text("\(minutes) 分钟").tag(minutes)
                }
            }
            .pickerStyle(.menu)
            .tint(.white)
            .font(.system(size: 15))
            .foregroundStyle(.white)
            Text("后台播放与锁屏、控制中心控制可用。")
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.55))
        }
    }

    // MARK: 语法

    private var syntaxGroup: some View {
        group("工坊默认语法", icon: "textformat",
              color: Color(hex: 0xFCD34D)) {
            chipRow(options: CommandStyle.allCases.map {
                ($0, $0.label)
            }, selection: $workshop.commandStyle)
            Text(workshop.commandStyle.detail)
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.65))
            actionRow("打开 MC 工坊", icon: "cube.box") {
                dismiss()
                onOpenWorkshop?()
            }
        }
    }

    // MARK: 模块

    private var modulesGroup: some View {
        group("模块", icon: "square.grid.2x2",
              color: Color(hex: 0x93C5FD)) {
            Text("隐藏后从导航移除，可随时恢复；设置不可隐藏。")
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.55))
            ForEach(WindowKind.allCases) { kind in
                HStack(spacing: 10) {
                    Image(systemName: kind.icon)
                        .foregroundStyle(.white.opacity(0.7))
                        .frame(width: 24)
                    Text(kind.title)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(.white)
                    if desktop.isHidden(kind) {
                        Text("已隐藏")
                            .font(.system(size: 12))
                            .foregroundStyle(.white.opacity(0.5))
                    }
                    Spacer()
                    if kind != .settings {
                        Button(desktop.isHidden(kind)
                               ? "恢复" : "隐藏") {
                            desktop.setHidden(
                                kind,
                                hidden: !desktop.isHidden(kind))
                        }
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(desktop.isHidden(kind)
                                         ? .white
                                         : Color(hex: 0xFF9D94))
                        .buttonStyle(.plain)
                    }
                }
            }
            actionRow("打开音色页（下载/导入/每轨音色）",
                      icon: "waveform") {
                dismiss()
                onOpenSoundFont?()
            }
            ForEach(soundFonts.items) { item in
                HStack(spacing: 10) {
                    Image(systemName: item.isDownloadable
                          && !item.isDownloaded
                          ? "arrow.down.circle" : "music.note")
                        .foregroundStyle(.white.opacity(0.6))
                        .frame(width: 24)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(item.shortName)
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Text(item.isDownloadable && !item.isDownloaded
                             ? "未下载 · \(item.sizeText)"
                             : item.sizeText)
                            .font(.system(size: 12))
                            .foregroundStyle(.white.opacity(0.55))
                    }
                    Spacer()
                    if soundFonts.selectedID == item.id {
                        Text("默认")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(Capsule().fill(.white))
                    }
                }
            }
        }
    }

    // MARK: 曲库文件

    private var libraryGroup: some View {
        group("曲库文件", icon: "folder",
              color: Color(hex: 0xFDBA74)) {
            if library.songs.isEmpty {
                Text("曲库是空的，导入 MIDI 后在这里管理。")
                    .font(.system(size: 13))
                    .foregroundStyle(.white.opacity(0.6))
            }
            ForEach(library.songs) { song in
                HStack(spacing: 10) {
                    CoverArtView(song: song, menuEnabled: false)
                        .frame(width: 40, height: 40)
                        .clipShape(RoundedRectangle(cornerRadius: 11,
                                                    style: .continuous))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(song.displayTitle(in: library.songs))
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Text(song.subtitle)
                            .font(.system(size: 12))
                            .foregroundStyle(.white.opacity(0.55))
                    }
                    Spacer()
                    Button("重命名") {
                        renameTarget = song
                        renameText = song.displayTitle(
                            in: library.songs)
                    }
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .buttonStyle(.plain)
                    Button(role: .destructive) {
                        deleteTarget = song
                    } label: {
                        Image(systemName: "trash")
                            .foregroundStyle(Color(hex: 0xFF9D94))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(
                        "删除 \(song.displayTitle(in: library.songs))")
                }
            }
            if !trashFiles.isEmpty {
                Divider().overlay(Color.white.opacity(0.15))
                Text("回收站（\(trashFiles.count) 首）")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.white.opacity(0.8))
                ForEach(trashFiles, id: \.path) { trashed in
                    HStack(spacing: 10) {
                        Text(library.trashTitle(trashed))
                            .font(.system(size: 14))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Spacer()
                        Button("恢复") {
                            let title = library.trashTitle(trashed)
                            statusText = library.restoreTrash(trashed)
                                ? "已恢复「\(title)」到曲库"
                                : "恢复失败，文件还在回收站"
                            trashTick += 1
                        }
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                        .buttonStyle(.plain)
                    }
                }
                actionRow("清空回收站", icon: "trash",
                          destructive: true) {
                    emptyTrashConfirm = true
                }
            }
            Divider().overlay(Color.white.opacity(0.15))
            actionRow("导出同步包", icon: "square.and.arrow.up") {
                exportSync()
            }
            actionRow("导入同步包", icon: "square.and.arrow.down") {
                importSync()
            }
            if !syncStatus.isEmpty {
                Text(syncStatus)
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.7))
            }
            actionRow("清空导出记录", icon: "clock.arrow.circlepath",
                      destructive: true) {
                clearRecordsConfirm = true
            }
        }
    }

    private func exportSync() {
        do {
            let json = try LibrarySyncStore.exportJSON(
                songs: library.songs)
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent(librarySyncFileName())
            try json.write(to: url, atomically: true,
                           encoding: .utf8)
            syncStatus = "同步包已生成：\(url.lastPathComponent)"
            syncShareURL = url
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
                guard let url = urls.first else { return }
                do {
                    let report = try LibrarySyncStore.importJSON(
                        try readLibrarySyncFile(at: url),
                        songs: library.songs,
                        localFontIDs: Set(soundFonts.items.map(\.id)))
                    syncStatus = "导入合并完成：收藏 "
                        + "\(report.favoritesApplied)、播放列表 "
                        + "\(report.playlistsAlive)、每轨音色 "
                        + "\(report.timbresApplied)、播放记忆 "
                        + "\(report.playbackApplied)"
                } catch {
                    syncStatus = "同步包导入失败："
                        + error.localizedDescription
                }
            }
        }
    }

    // MARK: 关于 / 诊断

    private var aboutGroup: some View {
        group("关于", icon: "info.circle",
              color: Color(hex: 0xC4B5FD)) {
            HStack {
                Text("MC音乐工坊")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.white)
                Spacer()
                Text(AppInfo.version)
                    .font(.system(size: 14, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.6))
            }
            HStack {
                Text("曲库")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.white)
                Spacer()
                Text("\(library.songs.count) 首")
                    .font(.system(size: 14))
                    .foregroundStyle(.white.opacity(0.6))
            }
            actionRow("使用说明", icon: "questionmark.circle") {
                if let onOpenHelp {
                    dismiss()
                    onOpenHelp()
                } else {
                    showHelp = true
                }
            }
            Text("音色库 TimGM6mb 随包附带；GeneralUser GS、"
                 + "FluidR3 Mono 按需下载并校验 SHA-256，许可证"
                 + "随包附带。音符块音色为自研合成，不含游戏采样。")
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.6))
        }
    }

    private var diagnosticsGroup: some View {
        group("诊断日志", icon: "doc.text.magnifyingglass",
              color: Color(hex: 0x94A3B8)) {
            Text(logSummary)
                .font(.system(size: 13))
                .foregroundStyle(.white.opacity(0.7))
            Text("记录崩溃、错误与关键操作，只存本机不自动上传。")
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.55))
            HStack(spacing: 18) {
                Button {
                    showLogs.toggle()
                    if showLogs {
                        AppLog.action("查看诊断日志")
                        logTick += 1
                    }
                } label: {
                    Label(showLogs ? "收起" : "查看",
                          systemImage: "doc.text.magnifyingglass")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
                Button {
                    exportLogs()
                } label: {
                    Label("导出", systemImage: "square.and.arrow.up")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
                Button(role: .destructive) {
                    clearLogsConfirm = true
                } label: {
                    Label("清空", systemImage: "trash")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color(hex: 0xFF9D94))
                }
                .buttonStyle(.plain)
            }
            if showLogs {
                HStack {
                    Spacer()
                    Button("刷新") { logTick += 1 }
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                        .buttonStyle(.plain)
                }
                ScrollView(.vertical, showsIndicators: true) {
                    Text(logText)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.75))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 240)
                .padding(12)
                .background(Color.black.opacity(0.45),
                            in: RoundedRectangle(cornerRadius: 14,
                                                 style: .continuous))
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
            logShareURL = try AppLog.exportURL()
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
                    .font(DesignTokens.titleFont(24))
                    .foregroundStyle(.white)
                Spacer()
                WhiteCircleButton(systemImage: "checkmark", size: 44) {
                    showHelp = false
                }
                .accessibilityLabel("关闭说明")
            }
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    helpLine("导入", "左下角 + 导入 .mid/.midi、"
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
        }
        .padding(DesignTokens.margin)
        .frame(maxWidth: .infinity, maxHeight: .infinity,
               alignment: .topLeading)
        .background(DesignTokens.canvas)
        .presentationDetents([.medium, .large])
    }

    private func helpLine(_ title: String, _ body: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(DesignTokens.headingFont(16))
                .foregroundStyle(.white)
            Text(body)
                .font(.system(size: 14))
                .foregroundStyle(.white.opacity(0.72))
        }
    }
}

// MARK: - 首次引导页
// 暗黑青蓝顶部背光 + 不对称 Bento 玻璃网格（左高主卡高亮
// 细描边，右/下暗玻璃卡，每卡左上白图标+左下粗体短文案）
// + 底部纯白胶囊「开始使用」。每卡可点：选中高亮并显示一句
// 说明（真交互非摆设），开始使用回调父级并落盘已引导标记。

struct UI2OnboardingView: View {
    var onStart: () -> Void
    @AppStorage("ui2OnboardingDone") private var onboardingDone = false
    @State private var selected = 0

    private struct Tile: Identifiable {
        let id: Int
        let icon: String
        let title: String
        let detail: String
    }

    private let tiles: [Tile] = [
        Tile(id: 0, icon: "music.note.list", title: "导入 MIDI",
             detail: "左下角 + 导入曲目，封面按曲目内容自动生成。"),
        Tile(id: 1, icon: "play.circle.fill", title: "沉浸播放",
             detail: "右下圆形封面打开全屏播放、音轨、卷帘与混音。"),
        Tile(id: 2, icon: "cube.box.fill", title: "MC 工坊",
             detail: "把曲目导出成命令方块音乐，注入存档副本。"),
        Tile(id: 3, icon: "waveform", title: "音色库",
             detail: "音符盒合成或 SoundFont，支持导入 .sf2。"),
        Tile(id: 4, icon: "pencil.and.ruler", title: "编辑草稿",
             detail: "改音符自动存草稿，导出生成全新 MIDI 文件。"),
    ]

    var body: some View {
        ZStack {
            DesignTokens.canvas.ignoresSafeArea()
            // 青蓝顶部背光（引导页专属，非通用底）
            RadialGradient(
                colors: [Color(hex: 0x0E7490).opacity(0.85),
                         Color(hex: 0x155E9C).opacity(0.35),
                         Color.clear],
                center: .top, startRadius: 0, endRadius: 520)
                .ignoresSafeArea()
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("MC音乐工坊")
                        .font(DesignTokens.titleFont(34))
                        .foregroundStyle(.white)
                    Text("把 MIDI 变成游戏里能响的音乐")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(.white.opacity(0.7))
                }
                .padding(.top, 18)

                HStack(alignment: .top, spacing: 12) {
                    tileView(tiles[0], tall: true)
                        .frame(maxWidth: .infinity)
                    VStack(spacing: 12) {
                        tileView(tiles[1], tall: false)
                        tileView(tiles[2], tall: false)
                    }
                    .frame(maxWidth: .infinity)
                }
                HStack(spacing: 12) {
                    tileView(tiles[3], tall: false)
                    tileView(tiles[4], tall: false)
                }

                Text(tiles[selected].detail)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.white.opacity(0.85))
                    .frame(minHeight: 40, alignment: .topLeading)
                    .animation(.easeInOut(duration: 0.2),
                               value: selected)

                Spacer(minLength: 0)
                WhiteCapsuleButton(title: "开始使用") {
                    onboardingDone = true
                    onStart()
                }
            }
            .padding(.horizontal, DesignTokens.margin)
            .padding(.bottom, 24)
        }
        .preferredColorScheme(.dark)
    }

    private func tileView(_ tile: Tile, tall: Bool) -> some View {
        let isSelected = selected == tile.id
        return Button {
            withAnimation(.snappy(duration: 0.25)) {
                selected = tile.id
            }
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                Image(systemName: tile.icon)
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(.white)
                Spacer(minLength: 14)
                Text(tile.title)
                    .font(DesignTokens.headingFont(18))
                    .foregroundStyle(.white)
            }
            .padding(18)
            .frame(maxWidth: .infinity,
                   minHeight: tall ? 252 : 120,
                   alignment: .leading)
            .background(Color.white.opacity(isSelected ? 0.16 : 0.07),
                        in: RoundedRectangle(
                            cornerRadius: DesignTokens.cardRadius,
                            style: .continuous))
            .overlay(RoundedRectangle(
                cornerRadius: DesignTokens.cardRadius,
                style: .continuous)
                .stroke(Color.white.opacity(isSelected ? 0.75 : 0.22),
                        lineWidth: isSelected ? 1 : 0.5))
            .contentShape(RoundedRectangle(
                cornerRadius: DesignTokens.cardRadius,
                style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
