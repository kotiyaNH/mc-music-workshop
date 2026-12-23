import SwiftUI
import UniformTypeIdentifiers

extension Notification.Name {
    /// 命令语法（UserDefaults 键 "commandStyle"）已变更。
    /// 设置页改值后发此通知，userInfo["rawValue"] 为新 raw 值。
    ///
    /// 跨路需求（WorkshopStore.swift，本路不改该文件）：
    /// WorkshopStore 必须观察此通知（或 UserDefaults
    /// .didChangeNotification），收到后重读 "commandStyle"、
    /// 非法 raw 回退 .netease（与本页一致），与现值不同才
    /// 更新 @Published commandStyle（并重置
    /// intlSyntaxConfirmed）。在此之前，设置页改语法后已
    /// 存活的工坊仍用旧语法导出，须重启才生效（6c P0-1）。
    /// 工坊内改值时也应发同一通知，设置页靠观察
    /// UserDefaults 变化刷新显示。
    static let commandStyleDidChange =
        Notification.Name("mc.commandStyleDidChange")
}

// MARK: - 设置（26.3.7 Windows 11 样式）
//
// 左分类导航 + 右详情卡片；宽屏双栏、窄屏（手机竖屏/小窗）
// 单栏下钻。分类细化：外观/播放/音色/窗口与模块/文件与存储/
// 工坊/关于。每分类独立编号模块，量身排版不浪费空间。

enum SettingsCategory: String, CaseIterable, Identifiable {
    case appearance, playback, sound, modules, files, workshop, about
    var id: String { rawValue }
    var title: String {
        switch self {
        case .appearance: return "外观"
        case .playback: return "播放"
        case .sound: return "音色"
        case .modules: return "窗口与模块"
        case .files: return "文件与存储"
        case .workshop: return "工坊"
        case .about: return "关于"
        }
    }
    var icon: String {
        switch self {
        case .appearance: return "paintpalette"
        case .playback: return "play.circle"
        case .sound: return "waveform"
        case .modules: return "square.grid.2x2"
        case .files: return "folder"
        case .workshop: return "cube.box"
        case .about: return "info.circle"
        }
    }
    var number: String {
        String(format: "%02d",
               (Self.allCases.firstIndex(of: self) ?? 0) + 1)
    }
}

struct Win11SettingsView: View {
    @Environment(\.colorScheme) private var scheme
    @State private var selected: SettingsCategory? = .appearance

    var body: some View {
        let pal = Palette(isDark: scheme == .dark)
        GeometryReader { geo in
            if geo.size.width >= 560 {
                HStack(spacing: 0) {
                    categoryList(pal: pal)
                        .frame(width: 176)
                    Divider()
                    detail(pal: pal)
                        .frame(maxWidth: .infinity)
                }
            } else if let selected {
                VStack(spacing: 0) {
                    HStack(spacing: 6) {
                        Button {
                            self.selected = nil
                        } label: {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(pal.text)
                                .frame(width: 34, height: 34)
                                .background(pal.glassFill, in: Circle())
                        }
                        .buttonStyle(PressScaleButtonStyle())
                        Text(selected.title)
                            .font(.system(size: 17, weight: .bold))
                            .foregroundStyle(pal.text)
                        Spacer()
                    }
                    .padding(.horizontal, 12).padding(.top, 10)
                    detail(pal: pal)
                }
            } else {
                categoryList(pal: pal)
            }
        }
        .onAppear { AppLog.install() }
    }

    private func categoryList(pal: Palette) -> some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 3) {
                Text("设置")
                    .font(.system(size: 22, weight: .bold))
                    .foregroundStyle(pal.text)
                    .padding(.horizontal, 10).padding(.top, 14)
                    .padding(.bottom, 8)
                ForEach(SettingsCategory.allCases) { cat in
                    Button {
                        selected = cat
                    } label: {
                        HStack(spacing: 9) {
                            Image(systemName: cat.icon)
                                .font(.system(size: 14, weight: .medium))
                                .frame(width: 22)
                            Text(cat.title)
                                .font(.system(size: 13.5,
                                              weight: selected == cat
                                                  ? .semibold : .regular))
                            Spacer()
                            if selected == cat {
                                Circle().fill(pal.green)
                                    .frame(width: 6, height: 6)
                            }
                        }
                        .foregroundStyle(pal.text)
                        .padding(.horizontal, 10)
                        .frame(height: 40)
                        .background(selected == cat
                                    ? pal.glassFill : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 12))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 8).padding(.bottom, 14)
        }
    }

    @ViewBuilder
    private func detail(pal: Palette) -> some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 14) {
                switch selected ?? .appearance {
                case .appearance: AppearanceSettings(pal: pal)
                case .playback: PlaybackSettings(pal: pal)
                case .sound: SoundSettings(pal: pal)
                case .modules: ModuleSettings(pal: pal)
                case .files: FileSettings(pal: pal)
                case .workshop: WorkshopSettings(pal: pal)
                case .about: AboutSettings(pal: pal)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// 详情卡片：编号模块头 + 玻璃卡内容。
struct SettingsCard<Content: View>: View {
    let number: String
    let title: String
    let pal: Palette
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ModuleHeader(number: number, title: title, pal: pal)
            VStack(alignment: .leading, spacing: 12) { content() }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(pal.cardFill,
                            in: RoundedRectangle(cornerRadius: 18))
                .overlay(RoundedRectangle(cornerRadius: 18).stroke(
                    LinearGradient(
                        colors: [pal.glassHighlight, .clear],
                        startPoint: .top, endPoint: .bottom),
                    lineWidth: 1))
        }
    }
}

struct SettingsToggleRow: View {
    let title: String
    let subtitle: String
    @Binding var isOn: Bool
    let pal: Palette

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(pal.text)
                Text(subtitle).font(.system(size: 11))
                    .foregroundStyle(pal.faint)
            }
            Spacer()
            Toggle("", isOn: $isOn).labelsHidden()
                .tint(pal.controlTint)
        }
    }
}

// MARK: - 外观

private struct AppearanceSettings: View {
    let pal: Palette
    @EnvironmentObject private var desktop: DesktopStore
    @EnvironmentObject private var windows: WindowManager
    @AppStorage("themeModeV3") private var themeModeRaw =
        ThemeMode.system.rawValue
    @State private var resetConfirm: String?

    var body: some View {
        SettingsCard(number: "01", title: "主题", pal: pal) {
            CapsuleTabs(
                options: ThemeMode.allCases.map { ($0.rawValue, $0.label) },
                selection: $themeModeRaw, pal: pal)
        }
        SettingsCard(number: "02", title: "桌面", pal: pal) {
            SettingsToggleRow(
                title: "桌面图标快捷方式",
                subtitle: "双击打开窗口，长按删除，拖动记忆位置",
                isOn: Binding(get: { desktop.config.showIcons },
                              set: { desktop.setShowIcons($0) }),
                pal: pal)
            SettingsToggleRow(
                title: "正在播放小部件",
                subtitle: "桌面右上显示曲名、进度与播放控制",
                isOn: Binding(get: { desktop.config.showWidget },
                              set: { desktop.setShowWidget($0) }),
                pal: pal)
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("背景模糊").font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(pal.text)
                    Spacer()
                    Text("\(Int(desktop.config.blurPercent))%")
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(pal.secondary)
                }
                Slider(value: Binding(
                    get: { desktop.config.blurPercent },
                    set: { desktop.setBlurPercent($0) }),
                       in: 0...30, step: 1)
                    .tint(pal.controlTint)
                Text("桌面与开始菜单玻璃背景模糊强度，默认 12%")
                    .font(.system(size: 11)).foregroundStyle(pal.faint)
            }
            SettingsToggleRow(
                title: "优雅动画",
                subtitle: "窗口开/关/最小化/最大化平滑过渡",
                isOn: Binding(get: { desktop.config.elegantMotion },
                              set: { desktop.setElegantMotion($0) }),
                pal: pal)
        }
        SettingsCard(number: "03", title: "布局", pal: pal) {
            Button {
                resetConfirm = "layout"
            } label: {
                Label("重置窗口布局", systemImage: "rectangle.3.group")
                    .font(.system(size: 13.5, weight: .medium))
            }
            .buttonStyle(.plain).foregroundStyle(pal.text)
            Button {
                resetConfirm = "desktop"
            } label: {
                Label("恢复默认桌面（图标/小部件/模块）",
                      systemImage: "arrow.counterclockwise")
                    .font(.system(size: 13.5, weight: .medium))
            }
            .buttonStyle(.plain).foregroundStyle(pal.text)
        }
        .confirmationDialog("确认重置？", isPresented: Binding(
            get: { resetConfirm != nil },
            set: { if !$0 { resetConfirm = nil } }),
                            titleVisibility: .visible) {
            Button("重置", role: .destructive) {
                if resetConfirm == "layout" {
                    windows.resetLayout(for: windows.lastDesktopSize)
                    windows.openWindow(.settings)
                } else {
                    desktop.resetDesktop()
                }
                resetConfirm = nil
            }
            Button("取消", role: .cancel) { resetConfirm = nil }
        } message: {
            Text(resetConfirm == "layout"
                 ? "窗口位置/大小恢复默认平铺，曲库与播放设置不受影响。"
                 : "桌面图标、小部件与模块隐藏状态恢复默认，用户模块快捷方式会被清掉。")
        }
    }
}

// MARK: - 播放

private struct PlaybackSettings: View {
    let pal: Palette
    @EnvironmentObject private var engine: PlayerEngine

    var body: some View {
        SettingsCard(number: "01", title: "播放顺序与倍速", pal: pal) {
            Picker("循环模式", selection: $engine.loopMode) {
                ForEach(LoopMode.allCases) { mode in
                    Label(mode.label, systemImage: mode.icon).tag(mode)
                }
            }
            .pickerStyle(.menu).tint(pal.text)
            CapsuleTabs(
                options: PlayerEngine.speeds.map {
                    ($0, String(format: "%.2g×", $0))
                },
                selection: Binding(get: { engine.rate },
                                   set: { engine.setRate($0) }),
                pal: pal)
            Stepper("移调：\(engine.transpose > 0 ? "+" : "")"
                    + "\(engine.transpose) 半音（鼓不移）",
                    value: Binding(get: { engine.transpose },
                                   set: { engine.setTranspose($0) }),
                    in: -12...12)
                .font(.system(size: 13.5))
            HStack(spacing: 10) {
                Text("主音量").font(.system(size: 13.5))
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
                    .tint(pal.controlTint)
                Text("\(Int(engine.masterVolume * 100))%")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(pal.secondary)
                    .frame(width: 40, alignment: .trailing)
            }
        }
        SettingsCard(number: "02", title: "后台与定时", pal: pal) {
            Toggle("显示歌词", isOn: $engine.showLyrics)
                .tint(pal.controlTint)
                .font(.system(size: 13.5))
            Toggle("练习提速（AB 循环每圈 +0.05×）",
                   isOn: $engine.practiceSpeedUp)
                .tint(pal.controlTint)
                .font(.system(size: 13.5))
            Picker("睡眠定时", selection: Binding(
                get: { engine.sleepRemaining
                    .map { Int(($0 / 60).rounded(.up)) } ?? 0 },
                set: { engine.setSleepTimer(
                    minutes: $0 == 0 ? nil : $0) })) {
                Text("关闭").tag(0)
                ForEach([15, 30, 45, 60], id: \.self) { m in
                    Text("\(m) 分钟").tag(m)
                }
            }
            .pickerStyle(.menu).tint(pal.text)
            Text("后台播放与锁屏、控制中心控制可用；切到后台不中断。")
                .font(.system(size: 11)).foregroundStyle(pal.faint)
        }
    }
}

// MARK: - 音色

private struct SoundSettings: View {
    let pal: Palette
    @EnvironmentObject private var soundFonts: SoundFontStore
    @EnvironmentObject private var engine: PlayerEngine
    @EnvironmentObject private var windows: WindowManager
    @State private var deleteFontTarget: SoundFontItem?

    var body: some View {
        SettingsCard(number: "01", title: "默认音色库", pal: pal) {
            ForEach(soundFonts.items) { item in
                HStack(spacing: 9) {
                    Image(systemName: item.isDownloadable
                          && !item.isDownloaded
                          ? "arrow.down.circle" : "music.note")
                        .foregroundStyle(pal.secondary)
                        .frame(width: 22)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(item.shortName)
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(pal.text).lineLimit(1)
                        Text(item.isDownloadable && !item.isDownloaded
                             ? "未下载 · \(item.sizeText)"
                             : item.sizeText)
                            .font(.system(size: 11))
                            .foregroundStyle(pal.faint)
                    }
                    Spacer()
                    if soundFonts.selectedID == item.id {
                        Text("默认")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(pal.onAccent)
                            .padding(.horizontal, 9).padding(.vertical, 3)
                            .background(pal.accent, in: Capsule())
                    }
                    if item.isDownloaded {
                        Button(role: .destructive) {
                            deleteFontTarget = item
                        } label: {
                            Image(systemName: "trash")
                                .foregroundStyle(pal.danger)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("删除已下载的 \(item.shortName)")
                    }
                }
            }
            Button {
                windows.openWindow(.soundFont)
            } label: {
                Label("打开音色窗口（下载/导入/每轨音色）",
                      systemImage: "waveform")
                    .font(.system(size: 13.5, weight: .medium))
            }
            .buttonStyle(.plain).foregroundStyle(pal.text)
            Text("基础包只带 TimGM6mb；大库按需下载、SHA-256 校验、本地缓存离线可用。")
                .font(.system(size: 11)).foregroundStyle(pal.faint)
        }
        .confirmationDialog("删除已下载音色库？", isPresented: Binding(
            get: { deleteFontTarget != nil },
            set: { if !$0 { deleteFontTarget = nil } }),
                            titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                if let item = deleteFontTarget {
                    // 先删文件（store 内全局回退 TimGM6mb），
                    // 再通知引擎剥每轨引用并重建，不绕过回退
                    let wasSelected = soundFonts.selectedID == item.id
                    soundFonts.deleteDownloaded(item)
                    engine.handleSoundFontDeleted(
                        item.id, wasGlobalSelected: wasSelected)
                }
                deleteFontTarget = nil
            }
            Button("取消", role: .cancel) { deleteFontTarget = nil }
        } message: {
            Text(deleteFontTarget.map {
                "将删除「\($0.shortName)」的下载文件，之后要用需重新下载。"
                    + (soundFonts.selectedID == $0.id
                       ? "它正是当前音色库，会先切回随包 TimGM6mb，指定过它的音轨改回跟随全局。"
                       : "指定过它的音轨会改回跟随全局。")
            } ?? "")
        }
    }
}

// MARK: - 窗口与模块

private struct ModuleSettings: View {
    let pal: Palette
    @EnvironmentObject private var desktop: DesktopStore
    @EnvironmentObject private var windows: WindowManager
    @State private var newTitle = ""
    @State private var newNote = ""
    @State private var newKind: WindowKind = .library
    @State private var editing: DesktopShortcut?

    var body: some View {
        SettingsCard(number: "01", title: "内置模块", pal: pal) {
            Text("删除 = 从桌面、开始菜单与视图菜单隐藏，可随时恢复；设置不可删除，防锁死。")
                .font(.system(size: 11)).foregroundStyle(pal.faint)
            ForEach(WindowKind.allCases) { kind in
                HStack(spacing: 9) {
                    Image(systemName: kind.icon)
                        .foregroundStyle(pal.secondary).frame(width: 22)
                    Text(kind.title)
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(pal.text)
                    if desktop.isHidden(kind) {
                        Text("已删除")
                            .font(.system(size: 11))
                            .foregroundStyle(pal.faint)
                    }
                    Spacer()
                    if kind != .settings {
                        Button(desktop.isHidden(kind) ? "恢复" : "删除") {
                            let hide = !desktop.isHidden(kind)
                            desktop.setHidden(kind, hidden: hide)
                            if hide { windows.close(kind) }
                        }
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(desktop.isHidden(kind)
                                         ? pal.text : pal.danger)
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        SettingsCard(number: "02", title: "桌面快捷方式与用户模块",
                     pal: pal) {
            if desktop.config.shortcuts.isEmpty {
                Text("桌面没有快捷方式，在下方添加。")
                    .font(.system(size: 12)).foregroundStyle(pal.faint)
            }
            ForEach(desktop.config.shortcuts) { shortcut in
                HStack(spacing: 9) {
                    Image(systemName: shortcut.kind?.icon
                          ?? "square.grid.2x2")
                        .foregroundStyle(pal.secondary).frame(width: 22)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(shortcut.title)
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(pal.text).lineLimit(1)
                        Text((shortcut.isUserModule ? "用户模块 · " : "")
                             + (shortcut.kind?.title ?? "")
                             + (shortcut.note.isEmpty
                                ? "" : " · \(shortcut.note)"))
                            .font(.system(size: 11))
                            .foregroundStyle(pal.faint).lineLimit(1)
                    }
                    Spacer()
                    Button("编辑") { editing = shortcut }
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(pal.text).buttonStyle(.plain)
                    Button(role: .destructive) {
                        desktop.removeShortcut(id: shortcut.id)
                    } label: {
                        Image(systemName: "trash")
                            .foregroundStyle(pal.danger)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("删除 \(shortcut.title)")
                }
            }
            Divider()
            TextField("新模块名称（留空用窗口名）", text: $newTitle)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 13))
            TextField("备注（可选）", text: $newNote)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 13))
            HStack(spacing: 10) {
                Picker("打开窗口", selection: $newKind) {
                    ForEach(WindowKind.allCases.filter {
                        !desktop.isHidden($0)
                    }) { kind in
                        Text(kind.title).tag(kind)
                    }
                }
                .pickerStyle(.menu).tint(pal.text)
                Spacer()
                Button("添加模块") {
                    desktop.addShortcut(kind: newKind, title: newTitle,
                                        userModule: true, note: newNote)
                    newTitle = ""; newNote = ""
                }
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(pal.onAccent)
                .padding(.horizontal, 14).padding(.vertical, 7)
                .background(pal.accent, in: Capsule())
                .buttonStyle(PressScaleButtonStyle())
            }
        }
        .sheet(item: $editing) { shortcut in
            ShortcutEditor(shortcut: shortcut, pal: pal)
        }
    }
}

private struct ShortcutEditor: View {
    @State var shortcut: DesktopShortcut
    let pal: Palette
    @EnvironmentObject private var desktop: DesktopStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                TextField("名称", text: $shortcut.title)
                TextField("备注", text: $shortcut.note)
                Picker("打开窗口", selection: $shortcut.kindRaw) {
                    ForEach(WindowKind.allCases) { kind in
                        Text(kind.title).tag(kind.rawValue)
                    }
                }
            }
            .navigationTitle("编辑模块")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        desktop.updateShortcut(shortcut)
                        dismiss()
                    }
                }
            }
        }
        .presentationDetents([.medium])
    }
}

// MARK: - 文件与存储

private struct FileSettings: View {
    let pal: Palette
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var soundFonts: SoundFontStore
    @EnvironmentObject private var engine: PlayerEngine
    @State private var renameTarget: Song?
    @State private var renameText = ""
    @State private var deleteTarget: Song?
    @State private var statusText: String?
    @State private var trashTick = 0
    @State private var emptyTrashConfirm = false
    @State private var clearRecordsConfirm = false
    @State private var deleteFontsConfirm = false
    @State private var syncStatus = ""
    @State private var syncShareURL: URL?
    @State private var clearTempConfirm = false
    @State private var syncGateTick = 0

    private var exportRecords: [WorkshopExportRecord] {
        ExportRecordStore.load()
    }

    private var trashFiles: [URL] {
        _ = trashTick
        return library.trashFiles()
    }

    private var downloadedFonts: [SoundFontItem] {
        soundFonts.items.filter(\.isDownloaded)
    }

    var body: some View {
        // 曲库同步（26.4.2）：导出生成 JSON 走系统分享，
        // 导入走文档选择器合并；云端未配置置灰
        // 云同步启用前必修（version 条件写/RLS/同步码高熵/
        // 包体加密，见 LibrarySync.swift 建表注释）未完成，
        // cloudEnabled 保持 false，不假装可用。
        LibrarySyncCard(
            pal: pal,
            statusText: syncStatus,
            cloudEnabled: false,
            onExport: exportSync,
            onImport: importSync,
            onCloudSync: {})
        corruptGateCard
        SettingsCard(number: "01", title: "曲库文件", pal: pal) {
            if library.songs.isEmpty {
                Text("曲库是空的，导入 MIDI 后在这里管理。")
                    .font(.system(size: 12)).foregroundStyle(pal.faint)
            }
            ForEach(library.songs) { song in
                HStack(spacing: 9) {
                    Image(systemName: "music.note")
                        .foregroundStyle(pal.secondary).frame(width: 22)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(song.title)
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(pal.text).lineLimit(1)
                        Text(song.subtitle)
                            .font(.system(size: 11))
                            .foregroundStyle(pal.faint)
                    }
                    Spacer()
                    Button("重命名") {
                        renameTarget = song
                        renameText = song.title
                    }
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(pal.text).buttonStyle(.plain)
                    Button(role: .destructive) {
                        deleteTarget = song
                    } label: {
                        Image(systemName: "trash")
                            .foregroundStyle(pal.danger)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("删除 \(song.title)")
                }
            }
        }
        SettingsCard(number: "02", title: "回收站", pal: pal) {
            if trashFiles.isEmpty {
                Text("回收站是空的。删除的曲目先移入这里，可恢复。")
                    .font(.system(size: 12)).foregroundStyle(pal.faint)
            }
            ForEach(trashFiles, id: \.path) { trashed in
                HStack(spacing: 9) {
                    Text(library.trashTitle(trashed))
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(pal.text).lineLimit(1)
                    Spacer()
                    Button("恢复") {
                        let title = library.trashTitle(trashed)
                        statusText = library.restoreTrash(trashed)
                            ? "已恢复「\(title)」到曲库"
                            : "恢复失败，文件还在回收站"
                        trashTick += 1
                    }
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(pal.text).buttonStyle(.plain)
                }
            }
            if !trashFiles.isEmpty {
                Button(role: .destructive) {
                    emptyTrashConfirm = true
                } label: {
                    Text("清空回收站（\(trashFiles.count) 首）")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(pal.danger)
                }
                .buttonStyle(.plain)
                Text("清空后文件真删，不可恢复。")
                    .font(.system(size: 11)).foregroundStyle(pal.faint)
            }
        }
        SettingsCard(number: "03", title: "导出记录", pal: pal) {
            if exportRecords.isEmpty {
                Text("还没有导出记录。")
                    .font(.system(size: 12)).foregroundStyle(pal.faint)
            } else {
                ForEach(exportRecords) { record in
                    HStack(spacing: 9) {
                        Image(systemName: "cube.box")
                            .foregroundStyle(pal.secondary).frame(width: 22)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(record.fileName)
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(pal.text).lineLimit(1)
                            Text(record.kindLabel)
                                .font(.system(size: 11))
                                .foregroundStyle(pal.faint)
                        }
                        Spacer()
                    }
                }
                Button(role: .destructive) {
                    clearRecordsConfirm = true
                } label: {
                    Text("清空导出记录")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(pal.danger)
                }
                .buttonStyle(.plain)
            }
        }
        SettingsCard(number: "04", title: "缓存与音色库", pal: pal) {
            // 临时文件与已下载大库分开清：清缓存不连带删大库。
            // 只删自有前缀/子目录（见 clearOwnTempFiles），
            // 先确认：待分享的同步包/工坊导出暂存也在其中。
            Button {
                clearTempConfirm = true
            } label: {
                Label("只清临时文件", systemImage: "trash")
                    .font(.system(size: 13.5, weight: .medium))
            }
            .buttonStyle(.plain).foregroundStyle(pal.text)
            Text("只删本 App 的同步包、日志与工坊导出等临时文件，不动音色库、曲库与其它临时文件。")
                .font(.system(size: 11)).foregroundStyle(pal.faint)
            Button(role: .destructive) {
                deleteFontsConfirm = true
            } label: {
                Text("删除已下载音色库（\(downloadedFonts.count) 个）")
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(downloadedFonts.isEmpty
                                     ? pal.faint : pal.danger)
            }
            .buttonStyle(.plain)
            .disabled(downloadedFonts.isEmpty)
            Text("删除后大音色库需重新下载；内置 TimGM6mb、曲库与收藏不受影响。")
                .font(.system(size: 11)).foregroundStyle(pal.faint)
            if let statusText {
                Text(statusText)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(pal.green)
            }
        }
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
                }
                deleteTarget = nil
            }
            Button("取消", role: .cancel) { deleteTarget = nil }
        } message: {
            Text(deleteTarget.map {
                "「\($0.title)」将移入回收站，可在上方回收站恢复或清空。"
            } ?? "")
        }
        .confirmationDialog("清空回收站？", isPresented:
                            $emptyTrashConfirm,
                            titleVisibility: .visible) {
            Button("清空", role: .destructive) {
                let removed = library.emptyTrash()
                trashTick += 1
                statusText = "回收站已清空（\(removed) 首）"
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("回收站里 \(trashFiles.count) 首曲目将被真删，不可恢复。")
        }
        .confirmationDialog("清空导出记录？", isPresented:
                            $clearRecordsConfirm,
                            titleVisibility: .visible) {
            Button("清空", role: .destructive) {
                ExportRecordStore.clear()
                statusText = "导出记录已清空"
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("只清记录列表，已导出的文件不受影响。")
        }
        .confirmationDialog("清理临时文件？", isPresented:
                            $clearTempConfirm,
                            titleVisibility: .visible) {
            Button("清理", role: .destructive) {
                clearOwnTempFiles()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将删除本 App 的同步包、日志导出与工坊导出暂存等临时文件（含刚生成待分享的同步包），不可恢复。曲库、音色库与其它临时文件不受影响。")
        }
        .confirmationDialog("删除已下载音色库？", isPresented:
                            $deleteFontsConfirm,
                            titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                var removed = 0
                for item in downloadedFonts {
                    let wasSelected = soundFonts.selectedID == item.id
                    soundFonts.deleteDownloaded(item)
                    engine.handleSoundFontDeleted(
                        item.id, wasGlobalSelected: wasSelected)
                    removed += 1
                }
                statusText = "已删除 \(removed) 个已下载音色库"
                    + "（正在用的已回退 TimGM6mb）"
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将删除 \(downloadedFonts.count) 个已下载音色库，之后要用需重新下载。正在用的会先切回随包 TimGM6mb，指定过它们的音轨改回跟随全局。临时文件、曲库与收藏不受影响。")
        }
        .sheet(item: Binding(
            get: { syncShareURL.map { WorkshopShareFile(url: $0) } },
            set: { if $0 == nil { syncShareURL = nil } })) { file in
            ShareSheet(items: [file.url])
        }
    }

    /// 本地同步状态损坏闸门（6d P0-3）：损坏时导出/导入/
    /// 云同步全拒（防空包扩散覆盖他端），只能从 .bak 恢复
    /// 或确认重置后解除。无闸门时不显示。
    @ViewBuilder
    private var corruptGateCard: some View {
        let _ = syncGateTick
        if LibrarySyncStore.isCorruptGateActive {
            SettingsCard(number: "!", title: "同步状态已损坏",
                         pal: pal) {
                Text("本机同步状态解析失败，原文已备份。为防空状态覆盖另一台设备，同步包导出、导入与云同步已暂停。请先尝试从备份恢复；恢复不了再确认重置（重置会丢本机播放列表与删除记录，收藏/音色/断点本身不受影响）。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(pal.secondary)
                Button {
                    do {
                        try LibrarySyncStore.recoverFromBackup()
                        syncStatus = "已从备份恢复同步状态，闸门解除"
                    } catch {
                        syncStatus = "备份恢复失败："
                            + error.localizedDescription
                    }
                    syncGateTick += 1
                } label: {
                    Label("从备份恢复", systemImage: "arrow.uturn.backward")
                        .font(.system(size: 13.5, weight: .medium))
                }
                .buttonStyle(.plain).foregroundStyle(pal.text)
                Button(role: .destructive) {
                    do {
                        try LibrarySyncStore.confirmResetCorruptState()
                        syncStatus = "同步状态已重置，闸门解除"
                    } catch {
                        syncStatus = "重置失败："
                            + error.localizedDescription
                    }
                    syncGateTick += 1
                } label: {
                    Text("确认重置同步状态")
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(pal.danger)
                }
                .buttonStyle(.plain)
            }
        }
    }

    /// 只清本 App 自有临时文件（6c P0-2）：按本仓实际命名
    /// 白名单删，绝不全删系统临时目录（会误删在途分享/
    /// 系统与他方暂存）。自有命名（grep temporaryDirectory
    /// 核实）：mc-library-sync-*（同步包）、mc-music-log-*
    /// （日志导出）、ws-inject-in-*/ws-inject-out-*（注入
    /// 中间 zip）、WorkshopExports/ 子目录（工坊导出暂存）。
    /// 编辑器导出暂存用曲名命名、无自有前缀，不在此清。
    private func clearOwnTempFiles() {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory
        let prefixes = ["mc-library-sync-", "mc-music-log-",
                        "ws-inject-in-", "ws-inject-out-"]
        var removed = 0
        var failed = 0
        if let names = try? fm.contentsOfDirectory(atPath: tmp.path) {
            for name in names
            where prefixes.contains(where: { name.hasPrefix($0) }) {
                do {
                    try fm.removeItem(
                        at: tmp.appendingPathComponent(name))
                    removed += 1
                } catch { failed += 1 }
            }
        }
        let exports = tmp.appendingPathComponent(
            "WorkshopExports", isDirectory: true)
        if let names = try? fm.contentsOfDirectory(
            atPath: exports.path) {
            for name in names {
                do {
                    try fm.removeItem(
                        at: exports.appendingPathComponent(name))
                    removed += 1
                } catch { failed += 1 }
            }
        }
        statusText = "已清理本 App 临时文件 \(removed) 个"
            + (failed > 0 ? "，\(failed) 个删除失败" : "")
            + "（曲库、音色库与其它临时文件不受影响）"
    }

    /// 导出同步包：生成 JSON 写临时文件后系统分享
    /// （存文件/隔空投送/发到另一台设备均可）。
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

    /// 导入同步包：文档选择器选 JSON，合并后报告回显卡片。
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
                        + (report.unmatchedSongKeys.isEmpty ? ""
                           : "；本机缺同名曲目 "
                             + "\(report.unmatchedSongKeys.count) 首"
                             + "（条目已保留，导入同名文件后生效）")
                        + (report.warnings.isEmpty ? ""
                           : "；" + report.warnings
                               .joined(separator: "；"))
                } catch {
                    syncStatus = "同步包导入失败："
                        + error.localizedDescription
                }
            }
        }
    }
}

// MARK: - 工坊

private struct WorkshopSettings: View {
    let pal: Palette
    // 与工坊共用唯一键 commandStyle；从未设置或 raw 非法时
    // 一律回退网易旧语法，与 WorkshopStore 口径一致
    // （防网易导入国际语法无声；不显示假的「跟随」）。
    @AppStorage("commandStyle") private var commandStyleRaw =
        CommandStyle.netease.rawValue
    @EnvironmentObject private var windows: WindowManager
    // 外部（工坊内）改 UserDefaults 时刷新本页显示
    @State private var defaultsTick = 0

    /// 规范化选中值：非法 raw 显示为 .netease（与生效一致，
    /// CapsuleTabs 必有匹配项）；改值写回并广播通知，
    /// WorkshopStore 须观察 .commandStyleDidChange 刷新
    /// 其 @Published commandStyle（跨路需求见文件头注释）。
    private var selection: Binding<String> {
        Binding(
            get: {
                (CommandStyle(rawValue: commandStyleRaw)
                    ?? .netease).rawValue
            },
            set: { newRaw in
                let style = CommandStyle(rawValue: newRaw)
                    ?? .netease
                commandStyleRaw = style.rawValue
                NotificationCenter.default.post(
                    name: .commandStyleDidChange,
                    object: nil,
                    userInfo: ["rawValue": style.rawValue])
            })
    }

    var body: some View {
        let _ = defaultsTick
        SettingsCard(number: "01", title: "默认命令语法", pal: pal) {
            CapsuleTabs(
                options: CommandStyle.allCases.map {
                    ($0.rawValue, $0.label)
                },
                selection: selection, pal: pal)
            Text((CommandStyle(rawValue: commandStyleRaw)
                    ?? .netease).detail)
                .font(.system(size: 11)).foregroundStyle(pal.faint)
            Button {
                windows.openWindow(.workshop)
            } label: {
                Label("打开 MC 工坊", systemImage: "cube.box")
                    .font(.system(size: 13.5, weight: .medium))
            }
            .buttonStyle(.plain).foregroundStyle(pal.text)
            Text("导出格式、塔布局与叠加音色在工坊窗口内逐曲调整；这里定的是默认语法。")
                .font(.system(size: 11)).foregroundStyle(pal.faint)
        }
        .onReceive(NotificationCenter.default.publisher(
            for: UserDefaults.didChangeNotification)) { _ in
            defaultsTick += 1
        }
    }
}

// MARK: - 关于

private struct AboutSettings: View {
    let pal: Palette
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var ui: UIState
    @State private var logTick = 0
    @State private var showLogs = false
    @State private var clearLogsConfirm = false
    @State private var logShareURL: URL?
    @State private var logStatus: String?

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

    var body: some View {
        SettingsCard(number: "01", title: "MC音乐工坊", pal: pal) {
            LabeledContent("版本", value: AppInfo.version)
                .font(.system(size: 13.5))
            LabeledContent("曲库", value: "\(library.songs.count) 首")
                .font(.system(size: 13.5))
            Button {
                ui.showHelp = true
            } label: {
                Label("使用说明与快捷键",
                      systemImage: "questionmark.circle")
                    .font(.system(size: 13.5, weight: .medium))
            }
            .buttonStyle(.plain).foregroundStyle(pal.text)
        }
        SettingsCard(number: "02", title: "许可证", pal: pal) {
            Text("音色库 TimGM6mb 随包附带；GeneralUser GS（S. Christian Collins）、FluidR3 Mono 按需下载并校验 SHA-256，许可证随包附带。音符块音色为自研合成，不含任何游戏采样。")
                .font(.system(size: 11.5)).foregroundStyle(pal.secondary)
        }
        SettingsCard(number: "03", title: "诊断日志", pal: pal) {
            Text(logSummary)
                .font(.system(size: 12)).foregroundStyle(pal.secondary)
            Text("记录崩溃、错误与关键操作，排查问题时导出发给开发者。只存在本机，不自动上传。")
                .font(.system(size: 11)).foregroundStyle(pal.faint)
            HStack(spacing: 16) {
                Button {
                    showLogs.toggle()
                    if showLogs {
                        AppLog.action("查看诊断日志")
                        logTick += 1
                    }
                } label: {
                    Label(showLogs ? "收起日志" : "查看日志",
                          systemImage: "doc.text.magnifyingglass")
                        .font(.system(size: 13.5, weight: .medium))
                }
                .buttonStyle(.plain).foregroundStyle(pal.text)
                Button {
                    exportLogs()
                } label: {
                    Label("导出日志",
                          systemImage: "square.and.arrow.up")
                        .font(.system(size: 13.5, weight: .medium))
                }
                .buttonStyle(.plain).foregroundStyle(pal.text)
                Button(role: .destructive) {
                    clearLogsConfirm = true
                } label: {
                    Label("清空", systemImage: "trash")
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(pal.danger)
                }
                .buttonStyle(.plain)
            }
            if showLogs {
                HStack {
                    Spacer()
                    Button("刷新") { logTick += 1 }
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(pal.text)
                        .buttonStyle(.plain)
                }
                ScrollView(.vertical, showsIndicators: true) {
                    Text(logText)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(pal.secondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity,
                               alignment: .leading)
                }
                .frame(height: 240)
                .padding(10)
                .background(pal.glassFill,
                            in: RoundedRectangle(cornerRadius: 12))
            }
            if let logStatus {
                Text(logStatus)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(pal.green)
            }
        }
        .confirmationDialog("清空诊断日志？", isPresented:
                            $clearLogsConfirm,
                            titleVisibility: .visible) {
            Button("清空", role: .destructive) {
                AppLog.clear()
                AppLog.action("日志已清空")
                logTick += 1
                logStatus = "日志已清空"
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("内存与落盘日志（含轮转备份）都会删除，不可恢复。")
        }
        .sheet(item: Binding(
            get: { logShareURL.map { WorkshopShareFile(url: $0) } },
            set: { if $0 == nil { logShareURL = nil } })) { file in
            ShareSheet(items: [file.url])
        }
    }

    private func exportLogs() {
        AppLog.action("导出诊断日志")
        do {
            logShareURL = try AppLog.exportURL()
            logTick += 1
            logStatus = nil
        } catch {
            AppLog.error("Settings", "导出日志失败", error: error)
            logTick += 1
            logStatus = "导出失败：" + error.localizedDescription
        }
    }
}
