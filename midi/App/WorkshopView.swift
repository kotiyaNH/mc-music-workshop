import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// MC 工坊窗口：把曲库/当前播放的 MIDI 导出为命令方块音乐
/// （网易版世界 zip / .mcstructure / 注入解密存档副本 /
/// 国际版 .mcworld）。
/// 引擎为 ios/App 复制过来的 MidiEngine + MusicExporter 等 5 文件，
/// 导出语义与旧 MC 工坊（及安卓版）一致；混音台带入默认关，
/// 须在 06 模块显式打开且选中曲即当前播放曲时，静音/独奏、
/// 通道音量、移调才带入导出（防静默带入致导出无声）。

struct WorkshopView: View {
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var engine: PlayerEngine
    @EnvironmentObject private var ui: UIState
    @Environment(\.colorScheme) private var scheme
    @ObservedObject private var store = WorkshopStore.shared
    /// nil = 跟随当前播放曲；非 nil = 手选（存 store 常驻，
    /// 切页回来不丢）
    private var selectedSongID: String? {
        get { store.selectedSongID }
        nonmutating set { store.selectedSongID = newValue }
    }
    /// 别名/未命名编号缓存：displayTitle 每行都调，不再每次
    /// 全量 loadAliases+重算编号（大曲库 O(n²)）；曲库变化
    /// 或进工坊时刷新。
    @State private var cachedAliases: [String: String] = [:]
    @State private var cachedUnnamed: [String: Int] = [:]

    private var pal: Palette { Palette(isDark: scheme == .dark) }

    private var effectiveSong: Song? {
        if let selectedSongID,
           let song = library.songs.first(where: { $0.id == selectedSongID }) {
            return song
        }
        // 无播放曲时兜底曲库第一首：否则工坊只剩 01 曲目+
        // 记录两模块，其余功能全隐藏（真机「全面异常」）
        return engine.currentSong ?? library.songs.first
    }

    /// 工坊显示名与曲库同口径：别名 > 哈希名「未命名曲目 N」
    /// > 原名；当前播放曲不在曲库列表时哈希名也兜底未命名，
    /// 工坊里永不直出哈希长名（导出默认歌名同走此名）。
    private func displayTitle(_ song: Song) -> String {
        let shown = LibraryNaming.displayTitle(
            song: song, aliases: cachedAliases,
            unnamed: cachedUnnamed)
        if shown == song.title, LibraryNaming.isHashName(song.title) {
            return "未命名曲目"
        }
        return shown
    }

    /// 工坊曲目与正在播放曲目是否同一首（混音台设置只属于播放曲，
    /// 选了别的曲不串上一首的混音设置）。
    private var sameSongAsPlaying: Bool {
        guard let song = effectiveSong else { return false }
        return engine.currentSong?.id == song.id
    }

    /// 混音台带入是否实际生效：默认关，须在 06 模块显式打开，
    /// 且工坊曲目即当前播放曲（同安卓，防静音/音量 0 静默带入
    /// 导致导出无声）。
    private var mixerApplies: Bool {
        store.applyMixer && sameSongAsPlaying
    }

    /// 通道音量归零轨数（带入会让这些声部无声，红色清单/拦截用）。
    private var mixerZeroVolumeCount: Int {
        engine.channelVolumes.values.filter { $0 <= 0.01 }.count
    }

    /// 带入异常：有静音/独奏/音量归零，导出会缺声部甚至无声。
    private var mixerAnomaly: Bool {
        !engine.mutedChannels.isEmpty || !engine.soloChannels.isEmpty
            || mixerZeroVolumeCount > 0
    }

    /// 按语法主推的导出格式（同安卓）：网易/跟随主推网易版世界
    /// zip，国际主推 .mcworld；其余格式折叠在「其他导出格式…」。
    private var primaryExportKind: WorkshopExportKind {
        store.commandStyle == .international ? .mcworld : .flatWorld
    }

    private var visibleExportKinds: [WorkshopExportKind] {
        store.showAllExports
            ? [primaryExportKind]
                + WorkshopExportKind.allCases.filter {
                    $0 != primaryExportKind
                }
            : [primaryExportKind]
    }

    private var effectiveMuted: Set<Int> {
        guard mixerApplies, let parsed = store.parsed else { return [] }
        var result = engine.mutedChannels
        if !engine.soloChannels.isEmpty {
            for info in parsed.channels
            where !engine.soloChannels.contains(info.channel) {
                result.insert(info.channel)
            }
        }
        return result
    }

    private var effectiveTranspose: Int {
        mixerApplies ? engine.transpose : 0
    }

    private var effectiveVolumes: [Int: Double] {
        mixerApplies
            ? engine.channelVolumes.mapValues { Double($0) } : [:]
    }

    private func refreshNamingCache() {
        cachedAliases = LibraryNaming.loadAliases()
        cachedUnnamed = LibraryNaming.unnamedNumbers(songs: library.songs)
    }

    /// 估算指纹只含估算真依赖的字段：title/structureName/
    /// preset 不进（打字不再全量重估算+重置模拟器），它们
    /// 只影响导出指纹（store.settingsKey + didSet 失效）。
    private var estimateKey: String {
        let muted = effectiveMuted.sorted().map(String.init)
            .joined(separator: ",")
        let volumes = effectiveVolumes.keys.sorted()
            .map { "\($0)=\(effectiveVolumes[$0] ?? 1)" }
            .joined(separator: ",")
        let overrides = store.soundOverrides.keys.sorted()
            .map { "\($0)=\(store.soundOverrides[$0]?.rawValue ?? "")" }
            .joined(separator: ",")
        return "\(store.parsedSongID ?? "-")|\(store.parsed != nil)|"
            + "\(store.commandStyle.rawValue)|"
            + "\(store.layoutKind)|\(store.sideManual ? store.side : 0)|"
            + "\(muted)|\(effectiveTranspose)|\(volumes)|\(overrides)|"
            + "\(store.layerEnabled)|"
            + "\(store.layerEnabled ? store.layerSound.rawValue : "-")"
    }

    var body: some View {
        // 宽屏（≥640）两列模块、窄屏单列；GeometryReader 只取
        // 宽度判定列数，ScrollView 负责纵向滚动（高度不锁死）。
        GeometryReader { geo in
        ScrollViewReader { proxy in
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if NativeLayout.isWide(geo.size.width) {
                    HStack(alignment: .top, spacing: 12) {
                        VStack(alignment: .leading, spacing: 12) {
                            songSection
                            if effectiveSong != nil {
                                syntaxSection
                                layoutSection
                                namePresetSection
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                        VStack(alignment: .leading, spacing: 12) {
                            if effectiveSong == nil {
                                emptyOverview
                            }
                            if effectiveSong != nil {
                                channelsSection
                                mixerSection
                                layerSection
                                previewSection
                                simulatorSection
                                exportSection
                            }
                            recordsSection
                                .id("exportRecords")
                        }
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                    }
                } else {
                    songSection
                    if effectiveSong == nil {
                        emptyOverview
                    }
                    if effectiveSong != nil {
                        syntaxSection
                        layoutSection
                        namePresetSection
                        channelsSection
                        mixerSection
                        layerSection
                        previewSection
                        simulatorSection
                        exportSection
                    }
                    recordsSection
                        .id("exportRecords")
                }
                if let status = store.status {
                    // 颜色按状态语义枚举：警告橙、失败红、
                    // 成功绿、取消/提示灰，不靠文案前缀猜
                    let statusColor: Color = switch store.statusKind {
                    case .success: pal.green
                    case .warning: Color.orange
                    case .error: pal.danger
                    case .cancelled, .info: pal.secondary
                    }
                    HStack(spacing: 6) {
                        Circle()
                            .fill(statusColor)
                            .frame(width: 6, height: 6)
                        Text(status)
                            .font(.system(size: 12))
                            .foregroundStyle(statusColor)
                    }
                    .transition(.opacity)
                }
            }
            .padding(.horizontal, NativeLayout.margin)
            .padding(.top, 12)
            .padding(.bottom, 24)
            .frame(maxWidth: .infinity, alignment: .leading)
            .animation(.easeInOut(duration: 0.2), value: store.status)
        }
        .scrollDismissesKeyboard(.interactively)
        .onAppear { focusRecordsIfNeeded(proxy) }
        .onChange(of: ui.workshopFocusRecords) { _, _ in
            focusRecordsIfNeeded(proxy)
        }
        }
        }
        .keyboardDoneBar()
        .onAppear {
            refreshNamingCache()
            store.load(song: effectiveSong)
        }
        .onChange(of: effectiveSong?.id) { _, _ in
            store.load(song: effectiveSong)
        }
        .onChange(of: library.songs.map(\.id)) { _, ids in
            refreshNamingCache()
            // 手选曲已被删：清选中并明说，不静默回退播放曲
            if let selectedSongID, !ids.contains(selectedSongID) {
                self.selectedSongID = nil
                store.setStatus("手选曲目已被删除，已切回跟随当前播放。",
                                .warning)
            }
        }
        .task(id: estimateKey) {
            store.refreshEstimate(
                muted: effectiveMuted,
                transpose: effectiveTranspose,
                volumes: effectiveVolumes,
                syntax: primaryExportKind.syntax(style: store.commandStyle))
        }
        .sheet(item: $store.shareFile) { file in
            WorkshopShareSheet(url: file.url) {
                store.shareCompleted(file)
            }
            .id(file.id)
        }
    }

    /// 无曲目模块总览：语法/布局/预览/导出等模块卡预览
    /// 填满屏，点任意卡去曲库选曲（导入走顶栏主入口）。
    private var emptyOverview: some View {
        BentoGrid(items: [
            BentoItem(icon: "textformat", title: "命令语法",
                      subtitle: "网易 / 国际 / 自动") {
                ui.phoneTab = .library
            },
            BentoItem(icon: "square.grid.3x3", title: "布局占地",
                      subtitle: "塔形与边长") { ui.phoneTab = .library },
            BentoItem(icon: "cube.box", title: "结构预览",
                      subtitle: "与导出一一对应") {
                ui.phoneTab = .library
            },
            BentoItem(icon: "play.rectangle", title: "模拟器",
                      subtitle: "表面渲染预览") {
                ui.phoneTab = .library
            },
            BentoItem(icon: "square.and.arrow.up", title: "导出",
                      subtitle: "世界 / 结构 / 注入") {
                ui.phoneTab = .library
            },
            BentoItem(icon: "folder", title: "打开曲库",
                      subtitle: "选一首开始") { ui.phoneTab = .library },
        ], pal: pal)
    }

    // MARK: - 曲目

    private var songSection: some View {
        ModuleCard(number: "01", title: "曲目", pal: pal,
                   entranceIndex: 0) {
        if let song = effectiveSong {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "cube.box.fill")
                    .font(.system(size: 22))
                    .foregroundStyle(pal.accent)
                    .overlay(alignment: .topTrailing) {
                        if mixerApplies {
                            Circle().fill(pal.green)
                                .frame(width: 7, height: 7)
                                .offset(x: 3, y: -3)
                        }
                    }
                VStack(alignment: .leading, spacing: 3) {
                    Text(displayTitle(song))
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(pal.text)
                        .lineLimit(2)
                    Text(song.subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(pal.secondary)
                    if let parsed = store.parsed {
                        let exported = parsed.channels.filter {
                            !effectiveMuted.contains($0.channel)
                        }.count
                        Text("声部 \(parsed.channels.count) 个 · 导出 \(exported) 个"
                             + (mixerApplies
                                ? "（静音/独奏/音量/移调跟随混音台）"
                                : sameSongAsPlaying
                                    ? "（混音台带入关，原样导出）"
                                    : "（非当前播放曲，原样导出）"))
                            .font(.system(size: 11))
                            .foregroundStyle(pal.secondary)
                    } else if store.isParsing {
                        Text("正在解析 MIDI…")
                            .font(.system(size: 11))
                            .foregroundStyle(pal.secondary)
                    } else if let parseError = store.parseError {
                        Text(parseError)
                            .font(.system(size: 11))
                            .foregroundStyle(pal.danger)
                        // 解析失败不自动重试，手动点才重跑
                        Button("重新解析") {
                            store.load(song: song, force: true)
                        }
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(pal.accent)
                    }
                }
                Spacer()
                songMenu
            }
            .padding(12)
            .background(pal.panelAlt,
                        in: RoundedRectangle(cornerRadius: 14))
        } else {
            Text("还没有选曲目：先在曲库播放一首，或从下面点选一首导出。")
                .font(.system(size: 12))
                .foregroundStyle(pal.secondary)
            if library.songs.isEmpty {
                Text("曲库是空的，用顶栏或曲库页的「导入」添加 MIDI 文件。")
                    .font(.system(size: 12))
                    .foregroundStyle(pal.faint)
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(library.songs) { song in
                        Button {
                            selectedSongID = song.id
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "music.note")
                                    .foregroundStyle(pal.accent)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(displayTitle(song))
                                        .font(.system(size: 13))
                                        .foregroundStyle(pal.text)
                                        .lineLimit(1)
                                    Text(song.subtitle)
                                        .font(.system(size: 11))
                                        .foregroundStyle(pal.secondary)
                                }
                                Spacer()
                            }
                            .padding(.vertical, 8)
                            .padding(.horizontal, 10)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        if song.id != library.songs.last?.id {
                            Divider().overlay(pal.border)
                        }
                    }
                }
                .background(pal.panelAlt,
                            in: RoundedRectangle(cornerRadius: 14))
            }
        }
        }
    }

    private var songMenu: some View {
        Menu {
            Button {
                selectedSongID = nil
            } label: {
                Label("跟随当前播放",
                      systemImage: selectedSongID == nil
                          ? "checkmark" : "play.circle")
            }
            Divider()
            ForEach(library.songs) { song in
                Button {
                    selectedSongID = song.id
                } label: {
                    if selectedSongID == song.id {
                        Label(displayTitle(song), systemImage: "checkmark")
                    } else {
                        Text(displayTitle(song))
                    }
                }
            }
        } label: {
            Label("换一首", systemImage: "music.note.list")
                .font(.system(size: 12))
        }
        .buttonStyle(ChipButtonStyle(pal: pal))
        .fixedSize()
    }

    // MARK: - 声部与音色覆盖

    @ViewBuilder
    private var channelsSection: some View {
        if let parsed = store.parsed {
            ModuleCard(number: "05", title: "声部", pal: pal,
                       entranceIndex: 4) {
            VStack(alignment: .leading, spacing: 6) {
                Text("共 \(parsed.channels.count) 个声部 · "
                     + "\(parsed.notes.count) 个音符 · 点音色名可切换覆盖")
                    .font(.system(size: 11))
                    .foregroundStyle(pal.secondary)
                ForEach(parsed.channels, id: \.channel) { ch in
                    HStack(spacing: 8) {
                        Text("通道 \(ch.channel + 1)")
                            .font(.system(size: 12))
                            .foregroundStyle(pal.secondary)
                            .keyText()
                            .frame(width: 56, alignment: .leading)
                        Menu {
                            ForEach(Sound.allCases, id: \.rawValue) { sound in
                                Button {
                                    if sound == ch.defaultSound {
                                        store.soundOverrides[ch.channel] = nil
                                    } else {
                                        store.soundOverrides[ch.channel] =
                                            sound
                                    }
                                } label: {
                                    if (store.soundOverrides[ch.channel]
                                            ?? ch.defaultSound) == sound {
                                        Label(sound.label,
                                              systemImage: "checkmark")
                                    } else {
                                        Text(sound.label)
                                    }
                                }
                            }
                        } label: {
                            HStack(spacing: 4) {
                                if store.soundOverrides[ch.channel] != nil {
                                    Circle().fill(pal.green)
                                        .frame(width: 6, height: 6)
                                }
                                Text((store.soundOverrides[ch.channel]
                                        ?? ch.defaultSound).label)
                                    .font(.system(size: 12,
                                                  weight: store.soundOverrides[ch.channel] != nil
                                                      ? .semibold : .regular))
                                    .foregroundStyle(
                                        store.soundOverrides[ch.channel] != nil
                                            ? pal.green : pal.accent)
                            }
                        }
                        .frame(width: 84, alignment: .leading)
                        Text("\(ch.noteCount) 音符")
                            .font(.system(size: 12))
                            .foregroundStyle(pal.secondary)
                        Spacer()
                    }
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(store.soundOverrides[ch.channel] != nil
                                    ? pal.greenSoft : Color.clear,
                                in: RoundedRectangle(cornerRadius: 10))
                    .animation(.easeInOut(duration: 0.2),
                               value: store.soundOverrides[ch.channel])
                }
            }
            }
        }
    }

    // MARK: - 命令语法（独立模块：新旧二选一醒目，切换即落盘；
    // 明确选择决定所有格式语法，自动档才按格式建议）

    private var syntaxSection: some View {
        ModuleCard(number: "02", title: "命令语法", pal: pal,
                   entranceIndex: 1) {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                syntaxCard(
                    style: .netease, badge: "旧",
                    title: "网易旧语法",
                    subtitle: "网易版 / 同内核版本",
                    snippet: "execute @a ~ ~1.62 ~ playsound …")
                syntaxCard(
                    style: .international, badge: "新",
                    title: "国际新语法",
                    subtitle: "国际基岩新版",
                    snippet: "execute as @a at @s … run playsound …")
            }
            // 第三项：跟随格式（小行，不抢二选一的视觉权重）
            Button {
                store.commandStyle = .follow
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: store.commandStyle == .follow
                          ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 14))
                        .foregroundStyle(store.commandStyle == .follow
                                         ? pal.green : pal.faint)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("跟随格式（自动）")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(pal.text)
                        Text("自动档按格式建议：网易 zip/结构/注入用网易旧语法，.mcworld 用国际新语法")
                            .font(.system(size: 11))
                            .foregroundStyle(pal.secondary)
                    }
                    Spacer()
                }
                .padding(.horizontal, 12).padding(.vertical, 9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(pal.glassFill,
                            in: RoundedRectangle(cornerRadius: 16,
                                                style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16,
                                          style: .continuous)
                    .stroke(store.commandStyle == .follow
                            ? pal.borderStrong : pal.border, lineWidth: 1))
                .contentShape(Rectangle())
            }
            .buttonStyle(PressScaleButtonStyle())
            .accessibilityAddTraits(store.commandStyle == .follow
                                    ? .isSelected : [])
            HStack(alignment: .top, spacing: 6) {
                Circle().fill(pal.green)
                    .frame(width: 6, height: 6)
                    .padding(.top, 4)
                Text(store.commandStyle.detail)
                    .font(.system(size: 11))
                    .foregroundStyle(pal.secondary)
            }
        }
        .animation(.snappy(duration: 0.22), value: store.commandStyle)
        }
    }

    /// 语法大卡：选中 = accent 填充（深色白卡/浅色黑卡）+
    /// onAccent 字（白卡黑字、黑卡白字，副字不低于 0.78
    /// 不透明度保对比度）+ 对勾，未选 = 玻璃底。
    private func syntaxCard(style: CommandStyle, badge: String,
                            title: String, subtitle: String,
                            snippet: String) -> some View {
        let selected = store.commandStyle == style
        return Button {
            store.commandStyle = style
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(badge)
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(selected ? pal.accent : pal.text)
                        .frame(width: 20, height: 20)
                        .background(selected ? pal.onAccent : pal.panelAlt,
                                    in: Circle())
                    Spacer()
                    if selected {
                        Image(systemName: "checkmark")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(pal.onAccent)
                    }
                }
                Text(title)
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(selected ? pal.onAccent : pal.text)
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(selected
                                     ? pal.onAccent.opacity(0.85)
                                     : pal.secondary)
                Text(snippet)
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(selected
                                     ? pal.onAccent.opacity(0.78)
                                     : pal.faint)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
            .padding(12)
            .frame(maxWidth: .infinity, minHeight: 104,
                   alignment: .topLeading)
            .background(selected ? pal.accent : pal.glassFill,
                        in: RoundedRectangle(cornerRadius: 20,
                                            style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(selected ? Color.clear : pal.border, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleButtonStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    // MARK: - 布局与占地

    private var layoutSection: some View {
        ModuleCard(number: "03", title: "布局与占地", pal: pal,
                   entranceIndex: 2) {
        VStack(alignment: .leading, spacing: 10) {
            sectionLabel("摆放")
            CapsuleTabs(
                options: [(.dense, "紧凑满铺"), (.spiral, "螺旋")],
                selection: $store.layoutKind, pal: pal)
            Text(store.layoutKind == .dense
                 ? "每层填满、层末升格反向，占地小、塔更矮。"
                 : "螺旋上升塔，默认 8×8、外观好看；长曲自动"
                    + "放大边长，塔高不超过 "
                    + "\(MusicExporter.maxTowerHeight) 格，"
                    + "不会超高失败。手动边长太小时导出也会自动放大。")
                .font(.system(size: 11))
                .foregroundStyle(pal.secondary)

            HStack {
                Text("占地边长 \(store.side)×\(store.side)"
                     + (store.sideManual ? "（手动）" : "（自动）"))
                    .font(.system(size: 12))
                    .foregroundStyle(pal.secondary)
                Spacer()
                Text("自动")
                    .font(.system(size: 11))
                    .foregroundStyle(pal.secondary)
                // 真开关：拨关进手动（锁定当前边长），拨开回自动
                Toggle("自动", isOn: Binding(
                    get: { !store.sideManual },
                    set: { store.sideManual = !$0 }))
                    .labelsHidden()
                    .tint(pal.controlTint)
            }
            Slider(
                value: Binding(
                    get: { Double(store.side) },
                    set: { newValue in
                        store.sideManual = true
                        store.side = min(2048, max(8,
                            Int((newValue / 2).rounded()) * 2))
                    }),
                // 上限固定下限 64：自动边长 48 拖小后范围
                // 不收缩、还能拖回去；长曲自动边长超 64 时
                // 范围跟随实际边长
                in: 8...Double(max(64, store.side)), step: 2)
                .tint(pal.controlTint)
        }
        }
    }

    private var namePresetSection: some View {
        ModuleCard(number: "04", title: "名称与预置", pal: pal,
                   entranceIndex: 3) {
        VStack(alignment: .leading, spacing: 10) {
            sectionLabel("名称")
            TextField(effectiveSong.map(displayTitle) ?? "歌名",
                      text: $store.title)
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
                .submitLabel(.next)
            TextField("结构名", text: $store.structureName)
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
                .submitLabel(.done)
            Text("歌名留空用曲目标题；结构名是结构方块里加载用的名字，"
                 + "默认 \(WorkshopStore.defaultStructureName)。")
                .font(.system(size: 11))
                .foregroundStyle(pal.secondary)

            sectionLabel("背包预置方块")
            Toggle("导出世界时预置隐藏方块到背包",
                   isOn: $store.presetEnabled)
                .font(.system(size: 12))
                .tint(pal.controlTint)
            if store.presetEnabled {
                Picker("方块", selection: $store.presetBlockId) {
                    ForEach(InventoryPreset.hiddenBlocks) { block in
                        Text(block.label).tag(block.id)
                    }
                }
                .pickerStyle(.menu)
                Stepper("背包格 \(store.presetSlot)（0-8 快捷栏）",
                        value: $store.presetSlot, in: 0...35)
                    .font(.system(size: 12))
                Stepper("数量 \(store.presetCount)",
                        value: $store.presetCount, in: 1...64)
                    .font(.system(size: 12))
            }
        }
        }
    }

    // MARK: - 混音台带入（默认关、显式开、红色清单、一键关，
    // 行为同安卓混音台带入；编号按窄屏视觉顺序 06，
    // 双端均顺序编号不跳号不重号）

    private var mixerSection: some View {
        ModuleCard(number: "06", title: "混音台带入", pal: pal,
                   entranceIndex: 5) {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 8) {
                Button {
                    store.applyMixer.toggle()
                } label: {
                    Text(store.applyMixer
                         ? "带入：开（点此关）" : "带入：关")
                        .font(.system(size: 12,
                                      weight: store.applyMixer
                                          ? .semibold : .regular))
                        .foregroundStyle(store.applyMixer
                                         ? pal.onAccent : pal.text)
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .background(store.applyMixer
                                        ? pal.accent : pal.glassFill,
                                    in: Capsule())
                        .overlay(Capsule().stroke(pal.border,
                                                  lineWidth: 1))
                        .contentShape(Capsule())
                }
                .buttonStyle(PressScaleButtonStyle())
                .disabled(store.exportingLabel != nil)
                .accessibilityAddTraits(store.applyMixer
                                        ? .isSelected : [])
                Text(mixerDetailText)
                    .font(.system(size: 12))
                    .foregroundStyle(pal.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if mixerApplies, mixerAnomaly {
                Text("⚠ 带入会让导出缺声部："
                     + "静音 \(engine.mutedChannels.count) 轨"
                     + " · 独奏 \(engine.soloChannels.count) 轨"
                     + " · 音量归零 \(mixerZeroVolumeCount) 轨。"
                     + "不要就点上方关掉。")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(pal.danger)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: store.applyMixer)
        }
    }

    private var mixerDetailText: String {
        if effectiveSong == nil {
            return "选曲后可带入混音台设置。"
        }
        if !sameSongAsPlaying {
            return "混音台设置属于正在播放的曲目，"
                + "工坊曲目与播放曲目一致时才带入。"
        }
        if !store.applyMixer {
            return "导出不带混音台设置（原曲全声部）。"
        }
        var parts: [String] = []
        if !engine.mutedChannels.isEmpty {
            parts.append("静音 \(engine.mutedChannels.count) 轨")
        }
        if !engine.soloChannels.isEmpty {
            parts.append("独奏 \(engine.soloChannels.count) 轨")
        }
        let volumeCount = engine.channelVolumes.values
            .filter { $0 != 1 }.count
        if volumeCount > 0 {
            parts.append("音量调整 \(volumeCount) 轨")
        }
        if engine.transpose != 0 {
            parts.append("移调 "
                         + "\(engine.transpose > 0 ? "+" : "")"
                         + "\(engine.transpose)")
        }
        return parts.isEmpty
            ? "混音台无调整，导出与原曲一致。"
            : "将带入：" + parts.joined(separator: " · ")
    }

    // MARK: - 多音色叠加

    private var layerSection: some View {
        ModuleCard(number: "07", title: "多音色叠加", pal: pal,
                   entranceIndex: 6) {
        VStack(alignment: .leading, spacing: 10) {
            Toggle("非鼓音符额外叠加一层音色",
                   isOn: $store.layerEnabled)
                .font(.system(size: 12))
                .tint(pal.controlTint)
            sectionLabel("叠加音色")
            CapsuleTabs(
                options: [Sound.harp, .bell, .guitar, .bass, .flute]
                    .map { ($0, $0.label) },
                selection: $store.layerSound, pal: pal)
                .disabled(!store.layerEnabled)
                .opacity(store.layerEnabled ? 1 : 0.45)
            Text("开启后每个非鼓音符再叠一条所选音色（与原音色相同"
                 + "时不重复，鼓不叠加），两条音量各除以 √2 分摊，"
                 + "总响度基本不变；命令数随之增加，见下方估算。")
                .font(.system(size: 11))
                .foregroundStyle(pal.secondary)
            if store.layerEnabled, let estimate = store.estimate {
                Text(layerEstimateText(estimate))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(pal.green)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: store.layerEnabled)
        }
    }

    private func layerEstimateText(_ estimate: Estimate) -> String {
        let base = estimate.baseEvents
        let events = estimate.events
        guard base > 0 else {
            return "叠加后命令 \(events) 条（叠加前 \(base) 条）"
        }
        let percent = Double(events - base) / Double(base) * 100
        return "叠加后命令 \(events) 条（叠加前 \(base) 条，"
            + String(format: "+%.1f%%", percent) + "）"
    }

    // MARK: - 结构预览（等距塔 + 估算统计 + 命令样例，原估算模块并入）

    /// 预览摘要文案（拆出独立函数，避免 ViewBuilder 内
    /// 长字符串拼接表达式类型检查超时）。
    private func previewSummaryText(
        _ estimate: Estimate
    ) -> String {
        var parts: [String] = []
        parts.append(store.layoutKind == .spiral ? "螺旋" : "紧凑满铺")
        parts.append("边长 \(estimate.sizeX)")
        parts.append(store.layerEnabled ? "叠加开" : "叠加关")
        parts.append("同刻叠音自动合并防爆音")
        if store.isEstimating { parts.append("估算更新中…") }
        return parts.joined(separator: " · ")
    }

    private func towerWarnText(_ estimate: Estimate) -> String {
        var parts: [String] = []
        parts.append("⚠ 塔高 \(estimate.sizeY)/\(MusicExporter.maxTowerHeight) 格接近上限：")
        parts.append("长曲已自动放大边长到 \(estimate.sizeX)，")
        parts.append("导出不会超高失败；进游戏放置时塔顶别超过世界高度。")
        return parts.joined()
    }

    private var commandSampleText: String {
        var parts: [String] = []
        parts.append("样例语法：")
        parts.append(store.commandStyle.resolve(isMcWorld: false).label)
        parts.append("，所有导出格式都按你的语法选择生成；")
        parts.append("自动档则按格式建议（网易 zip/结构/注入")
        parts.append("网易旧语法、.mcworld 国际新语法）。")
        if store.commandStyle == .international {
            parts.append("⚠ 此语法导到网易版会无声，导出时会警告确认。")
        } else if store.commandStyle == .netease {
            parts.append("⚠ 此语法导 .mcworld 到国际新版可能无声，")
            parts.append("导出时会警告确认。")
        }
        parts.append("切换语法/音色/叠加后实时刷新。")
        return parts.joined()
    }

    private var previewSection: some View {
        ModuleCard(number: "08", title: "结构预览", pal: pal,
                   entranceIndex: 7) {
        VStack(alignment: .leading, spacing: 10) {
            WorkshopTowerPreview(
                estimate: store.estimate,
                simulation: store.simulation,
                side: store.simulation?.sizeX
                    ?? store.estimate?.sizeX ?? store.side,
                layout: store.layoutKind,
                layerEnabled: store.layerEnabled, pal: pal)
            if let estimate = store.estimate {
                // 数字与导出同口径：有模拟塔（同 buildBlocks
                // +layoutPositions）时尺寸/块数取模拟塔全量，
                // 音符命令 = 总块 - 3（gamerule/标题/结束）；
                // 无模拟塔才用估算公式值。
                let sim = store.simulation
                let statSizeY = sim?.sizeY ?? estimate.sizeY
                let statSizeX = sim?.sizeX ?? estimate.sizeX
                let statSizeZ = sim?.sizeZ ?? estimate.sizeZ
                let statBlocks = sim?.blocks.count
                    ?? estimate.blocks
                let statEvents = sim.map {
                    max(0, $0.blocks.count - 3)
                } ?? estimate.events
                HStack(spacing: 8) {
                    previewStat("\(statSizeY) 层", "塔高")
                    previewStat("\(statSizeX)×\(statSizeZ)",
                                "占地")
                    previewStat("\(statEvents)", "音符命令")
                    previewStat("\(statBlocks)", "命令方块")
                }
                Text(previewSummaryText(estimate))
                    .font(.system(size: 11))
                    .foregroundStyle(pal.secondary)
                if estimate.sizeY >= MusicExporter.towerHeightWarn {
                    Text(towerWarnText(estimate))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(pal.danger)
                }
            } else if let estimateError = store.estimateError {
                // 估算失败与无命令严格区分（同安卓）
                Text("估算失败：\(estimateError)（不是无命令，换布局/边长重试）")
                    .font(.system(size: 12))
                    .foregroundStyle(pal.danger)
            } else {
                Text(store.isParsing ? "解析中，完成后显示塔形、方块数与尺寸"
                     : store.isEstimating ? "估算中…"
                     : "选曲解析后显示塔形预览")
                    .font(.system(size: 12))
                    .foregroundStyle(pal.secondary)
            }

            HStack(spacing: 8) {
                sectionLabel("命令样例（结构/注入同款语法）")
                Spacer()
                Text(store.commandStyle.resolve(isMcWorld: false).label)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(pal.onAccent)
                    .padding(.horizontal, 9).padding(.vertical, 3)
                    .background(pal.accent, in: Capsule())
            }
            if store.commandPreview.isEmpty {
                Text(store.estimateError != nil
                     ? "估算失败，样例暂不可用（不是无命令）。"
                     : "解析完成后显示 gamerule + 前 5 条真实命令，"
                        + "切换语法立刻变化。")
                    .font(.system(size: 11))
                    .foregroundStyle(pal.faint)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(store.commandPreview.enumerated()),
                            id: \.offset) { index, command in
                        HStack(alignment: .top, spacing: 8) {
                            Text("\(index + 1)")
                                .font(.system(size: 10, weight: .bold,
                                              design: .monospaced))
                                .foregroundStyle(pal.faint)
                                .frame(width: 14, alignment: .trailing)
                                .padding(.top, 1)
                            Text(command)
                                .font(.system(size: 10.5,
                                              design: .monospaced))
                                .foregroundStyle(pal.text)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity,
                                       alignment: .leading)
                        }
                        .padding(.horizontal, 10).padding(.vertical, 7)
                        .background(pal.panelAlt,
                                    in: RoundedRectangle(cornerRadius: 10))
                    }
                }
                Text(commandSampleText)
                    .font(.system(size: 11))
                    .foregroundStyle(pal.secondary)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: store.estimate?.sizeY)
        .animation(.easeInOut(duration: 0.2),
                   value: store.commandPreview)
        }
    }

    private func previewStat(_ value: String, _ label: String) -> some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(pal.text)
                .lineLimit(1).minimumScaleFactor(0.7)
            Text(label)
                .font(.system(size: 10)).tracking(1)
                .foregroundStyle(pal.faint)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .background(pal.panelAlt,
                    in: RoundedRectangle(cornerRadius: 12))
    }

    // MARK: - MC 模拟器（09 号模块，宽窄屏都在结构预览后；
    // 数据由 store 与估算同批构建，语法跟随选择）

    private var simulatorSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            McSimulatorModule(simulation: store.simulation,
                              resetKey: estimateKey, pal: pal,
                              entranceIndex: 8)
            // 3D 第一人称漫游（26.4.2）：与模拟器同 simulation
            McSimulator3DModule(simulation: store.simulation,
                                resetKey: estimateKey, pal: pal,
                                entranceIndex: 9)
        }
    }

    // MARK: - 导出（按语法主推一种、其余折叠，同安卓）

    /// 导出区语法说明：明确选择适用于所有格式，只警告
    /// 不拦截、不强改（用户定版不准强制固定语法）。
    private var exportSyntaxHeaderText: String {
        var parts: [String] = []
        switch store.commandStyle {
        case .international:
            parts.append("当前国际新语法：所有格式都按此导出，")
            parts.append("主推国际版 .mcworld；")
            parts.append("网易版导入国际语法会无声，别导错。")
        case .follow:
            parts.append("当前跟随格式（自动）：按格式建议语法，")
            parts.append("主推网易版世界 zip，")
            parts.append("导入网易版按按钮即播。")
        case .netease:
            parts.append("当前网易旧语法：所有格式都按此导出，")
            parts.append("主推网易版世界 zip，")
            parts.append("导入网易版按按钮即播。")
        }
        return parts.joined()
    }

    private var exportSyntaxWarnText: String {
        var parts: [String] = []
        if store.commandStyle == .international {
            parts.append("⚠ 国际新语法导网易世界 zip/结构/注入到")
            parts.append("网易版会无声，点导出会先警告确认，")
            parts.append("确认后仍按国际新语法继续。")
        } else {
            parts.append("⚠ 网易旧语法导 .mcworld 到国际新版")
            parts.append("可能无声，点导出会先警告确认，")
            parts.append("确认后仍按网易旧语法继续。")
        }
        return parts.joined()
    }

    private var exportSection: some View {
        ModuleCard(number: "11", title: "导出", pal: pal,
                   entranceIndex: 10) {
        VStack(alignment: .leading, spacing: 10) {
            if let exportingLabel = store.exportingLabel {
                VStack(alignment: .leading, spacing: 6) {
                    Text(exportingLabel)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(pal.text)
                    GradientProgressBar(
                        fraction: Double(store.exportProgress), pal: pal,
                        height: 8)
                    HStack {
                        Text(store.exportStage)
                            .font(.system(size: 11))
                            .foregroundStyle(pal.secondary)
                        Spacer()
                        Text("\(Int(store.exportProgress * 100))%")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(pal.green)
                            .contentTransition(.numericText())
                    }
                    Button(role: .destructive) {
                        store.cancelExport()
                    } label: {
                        Label(store.exportCancelling
                                  ? "取消中…" : "取消导出",
                              systemImage: "xmark.circle")
                    }
                    .buttonStyle(ChipButtonStyle(pal: pal, danger: true))
                    .disabled(store.exportCancelling)
                }
                .padding(12)
                .background(pal.panelAlt,
                            in: RoundedRectangle(cornerRadius: 14))
            } else {
                Text(exportSyntaxHeaderText)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(pal.text)
                if store.commandStyle != .follow {
                    Text(exportSyntaxWarnText)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(pal.danger)
                }
                if !store.showAllExports {
                    Text("其他格式（结构文件/注入存档副本等）在下方"
                         + "「其他导出格式…」里展开。注入副本：选解密"
                         + "存档 zip（只读、原存档不动）→ 生成副本 → "
                         + "在分享面板另存。")
                        .font(.system(size: 11))
                        .foregroundStyle(pal.secondary)
                }
                ForEach(visibleExportKinds) { kind in
                    Button {
                        if store.interceptIntlSyntax(
                            kind: kind, muted: effectiveMuted,
                            transpose: effectiveTranspose,
                            volumes: effectiveVolumes) {
                            // 先警告再选文件，避免选完存档才被拦；
                            // 确认按 kind+设置指纹，换格式重新警告
                        } else if store.interceptMixerExport(
                            applies: mixerApplies,
                            mutedCount: engine.mutedChannels.count,
                            soloCount: engine.soloChannels.count,
                            zeroVolumeCount: mixerZeroVolumeCount,
                            kind: kind, muted: effectiveMuted,
                            transpose: effectiveTranspose,
                            volumes: effectiveVolumes) {
                            // 混音台异常首次拦截：只警告不导出，
                            // 注入也在选文件前拦，免得选完重选
                        } else if kind == .injectSave {
                            // 注入存档：先选解密存档 zip（副本只读，
                            // 生成注入副本另存），选完自动开导，
                            // 与安卓流程一致。
                            if store.parsed == nil {
                                store.setStatus(
                                    "导出失败：先选一首曲目并等解析完成，再注入存档",
                                    .error)
                            } else if store.exportingLabel != nil {
                                store.setStatus(
                                    "正在导出，等当前导出完成后再注入存档",
                                    .warning)
                            } else {
                                // 选文件期间快照守卫：回调时曲目
                                // 已变则不按旧快照导出，请重选
                                let pickedSongID = effectiveSong?.id
                                let types = [UTType.zip]
                                    + [UTType(filenameExtension: "mcworld")]
                                        .compactMap { $0 }
                                DocumentPicker.shared.present(
                                    types: types, allowsMultiple: false
                                ) { result in
                                    switch result {
                                    case .success(let urls):
                                        guard let url = urls.first
                                        else {
                                            store.setStatus(
                                                "没有选到存档文件，请重新点注入存档选择。",
                                                .warning)
                                            return
                                        }
                                        guard effectiveSong?.id
                                                == pickedSongID,
                                              store.parsedSongID
                                                == pickedSongID
                                        else {
                                            store.setStatus(
                                                "选文件期间曲目已变化，注入已取消，请重新点注入存档。",
                                                .warning)
                                            return
                                        }
                                        store.export(
                                            kind: kind,
                                            songTitle:
                                                effectiveSong.map(displayTitle) ?? "",
                                            muted: effectiveMuted,
                                            transpose: effectiveTranspose,
                                            volumes: effectiveVolumes,
                                            mixerApplies: mixerApplies,
                                            mixerMutedCount:
                                                engine.mutedChannels.count,
                                            mixerSoloCount:
                                                engine.soloChannels.count,
                                            mixerZeroVolumeCount:
                                                mixerZeroVolumeCount,
                                            saveURL: url)
                                    case .failure(let error):
                                        if (error as NSError).code
                                            != NSUserCancelledError {
                                            store.setStatus(
                                                "导出失败：\(error.localizedDescription)",
                                                .error)
                                        }
                                    }
                                }
                            }
                        } else {
                            store.export(
                                kind: kind,
                                songTitle: effectiveSong.map(displayTitle) ?? "",
                                muted: effectiveMuted,
                                transpose: effectiveTranspose,
                                volumes: effectiveVolumes,
                                mixerApplies: mixerApplies,
                                mixerMutedCount:
                                    engine.mutedChannels.count,
                                mixerSoloCount:
                                    engine.soloChannels.count,
                                mixerZeroVolumeCount:
                                    mixerZeroVolumeCount)
                        }
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: kind.icon)
                                .font(.system(size: 18))
                                .foregroundStyle(kind == primaryExportKind
                                                 ? pal.onAccent : pal.accent)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(kind.label)
                                    .font(.system(size: 13, weight: .semibold))
                                    .lineLimit(2)
                                    .minimumScaleFactor(0.85)
                                    .foregroundStyle(kind == primaryExportKind
                                                     ? pal.onAccent : pal.text)
                                Text(kind.detail(style: store.commandStyle))
                                    .font(.system(size: 11))
                                    .foregroundStyle(kind == primaryExportKind
                                                     ? pal.onAccent
                                                         .opacity(0.8)
                                                     : pal.secondary)
                                    .multilineTextAlignment(.leading)
                            }
                            Spacer()
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            kind == primaryExportKind
                                ? pal.playGreen : pal.glassFill,
                            in: RoundedRectangle(cornerRadius: 22,
                                                style: .continuous))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PressScaleButtonStyle())
                    // 未解析/估算中/估算失败/0 条命令时禁用导出，
                    // 四种状态下方文案严格区分（同安卓）。
                    .disabled(store.parsed == nil
                              || store.isEstimating
                              || store.estimateError != nil
                              || (store.estimate?.events ?? 0) == 0)
                    .opacity(store.parsed == nil
                             || store.isEstimating
                             || store.estimateError != nil
                             || (store.estimate?.events ?? 0) == 0
                             ? 0.5 : 1)
                }
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        store.showAllExports.toggle()
                    }
                } label: {
                    Label(store.showAllExports
                              ? "收起其他格式" : "其他导出格式…",
                          systemImage: store.showAllExports
                              ? "chevron.up" : "chevron.down")
                        .font(.system(size: 12))
                }
                .buttonStyle(ChipButtonStyle(pal: pal))
                .accessibilityAddTraits(store.showAllExports
                                        ? .isSelected : [])
                if let last = store.lastExport {
                    Button {
                        store.reshareLastExport()
                    } label: {
                        Label("分享刚导出的文件（\(last.url.lastPathComponent)）",
                              systemImage: "square.and.arrow.up")
                            .font(.system(size: 12))
                            .lineLimit(1)
                    }
                    .buttonStyle(ChipButtonStyle(pal: pal))
                }
                if store.parsed != nil, store.isEstimating {
                    Text("估算中，等估算完成再导出。")
                        .font(.system(size: 12))
                        .foregroundStyle(pal.secondary)
                } else if store.parsed != nil,
                          let estimateError = store.estimateError {
                    Text("估算失败：\(estimateError)（不是无命令，"
                         + "换布局/边长重试）")
                        .font(.system(size: 12))
                        .foregroundStyle(pal.danger)
                } else if store.parsed != nil,
                          let estimate = store.estimate,
                          estimate.events == 0 {
                    Text("当前没有可导出的命令：检查混音台静音/独奏"
                         + "是否把声部全关了（音量归零的音符不导出）。")
                        .font(.system(size: 12))
                        .foregroundStyle(pal.danger)
                }
                Text("分享面板里真正存/发出去才记导出记录，"
                     + "取消分享不记；改设置或换曲后上次文件失效。")
                    .font(.system(size: 11))
                    .foregroundStyle(pal.faint)
            }
        }
        .animation(.easeInOut(duration: 0.25),
                   value: store.exportingLabel != nil)
        .animation(.easeInOut(duration: 0.2),
                   value: store.showAllExports)
        }
    }

    /// 开始菜单「导出记录」磁贴：打开工坊后滚到记录区并清标志
    private func focusRecordsIfNeeded(_ proxy: ScrollViewProxy) {
        guard ui.workshopFocusRecords else { return }
        ui.workshopFocusRecords = false
        DispatchQueue.main.async {
            withAnimation(.easeInOut(duration: 0.3)) {
                proxy.scrollTo("exportRecords", anchor: .top)
            }
        }
    }

    private var recordsSection: some View {
        ModuleCard(number: "12", title: "导出记录", pal: pal,
                   entranceIndex: 11,
                   trailing: {
                       if !store.exportRecords.isEmpty {
                           Button("清空") { store.clearExportRecords() }
                               .font(.system(size: 11))
                               .foregroundStyle(pal.secondary)
                               .buttonStyle(.plain)
                       }
                   }) {
        VStack(alignment: .leading, spacing: 6) {
            if store.exportRecords.isEmpty {
                Text("还没有导出记录，分享保存成功后会记在这里（最近 20 条）。")
                    .font(.system(size: 11))
                    .foregroundStyle(pal.faint)
            } else {
                ForEach(store.exportRecords) { record in
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(pal.green)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(record.fileName)
                                .font(.system(size: 12))
                                .foregroundStyle(pal.text)
                                .lineLimit(2)
                                .minimumScaleFactor(0.85)
                            Text(record.kindLabel)
                                .font(.system(size: 10))
                                .foregroundStyle(pal.faint)
                                .lineLimit(1)
                        }
                        Spacer()
                        Text(record.date.formatted(
                            .dateTime.month().day().hour().minute()
                                .locale(Locale(identifier: "zh_CN"))))
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(pal.faint)
                            .fixedSize()
                    }
                    .padding(.vertical, 6)
                    .padding(.horizontal, 10)
                    .background(pal.panelAlt,
                                in: RoundedRectangle(cornerRadius: 10))
                    .transition(.opacity.combined(
                        with: .move(edge: .top)))
                }
            }
        }
        .animation(.snappy(duration: 0.3),
                   value: store.exportRecords.map(\.id))
        }
    }

    /// 模块内子标签：字距小标签，与 ModuleHeader 同体系降一级
    private func sectionLabel(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold))
            .tracking(1.5)
            .foregroundStyle(pal.secondary)
    }
}
