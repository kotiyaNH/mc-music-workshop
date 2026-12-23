import SwiftUI
import UniformTypeIdentifiers

// MARK: - UI2 工坊（全重写路4）
// Wallet 层叠彩色步骤卡 + 双段玻璃胶囊（流水线/导出记录）。
// 状态常驻：WorkshopStore.shared 单例 + 展开步/页签 @AppStorage，
// 切页回来选曲/语法/布局/展开位置全不丢。
// 每个按钮真实接线：选曲/语法/声部/布局/模拟器/导出/注入/记录
// 全部调用现有引擎，无摆设按钮、无 6 宫格死空态。

/// 引擎接口协议占位（新逻辑层落地时实现此协议替换适配器，
/// UI 只依赖协议面：选曲、语法、估算、导出、记录）。
protocol UI2WorkshopEngine: AnyObject {
    var store: WorkshopStore { get }
    func load(song: Song?)
    func refreshEstimate(muted: Set<Int>, transpose: Int,
                         volumes: [Int: Double],
                         syntax: CommandSyntax)
}

/// 现有引擎适配器：直连 WorkshopStore.shared（已审计逻辑）。
@MainActor final class UI2WorkshopEngineAdapter: UI2WorkshopEngine {
    static let shared = UI2WorkshopEngineAdapter()
    var store: WorkshopStore { WorkshopStore.shared }
    func load(song: Song?) { store.load(song: song) }
    func refreshEstimate(muted: Set<Int>, transpose: Int,
                         volumes: [Int: Double],
                         syntax: CommandSyntax) {
        store.refreshEstimate(muted: muted, transpose: transpose,
                              volumes: volumes, syntax: syntax)
    }
}

enum UI2WorkshopStep: String, CaseIterable, Identifiable {
    case song, syntax, voices, layout, simulator, export
    var id: String { rawValue }
    var number: String {
        switch self {
        case .song: return "01"
        case .syntax: return "02"
        case .voices: return "03"
        case .layout: return "04"
        case .simulator: return "05"
        case .export: return "06"
        }
    }
    var title: String {
        switch self {
        case .song: return "选曲"
        case .syntax: return "命令语法"
        case .voices: return "声部"
        case .layout: return "布局占地"
        case .simulator: return "模拟器"
        case .export: return "导出与注入"
        }
    }
    var icon: String {
        switch self {
        case .song: return "music.note.list"
        case .syntax: return "textformat"
        case .voices: return "slider.horizontal.3"
        case .layout: return "square.grid.3x3"
        case .simulator: return "cube.transparent"
        case .export: return "square.and.arrow.up"
        }
    }
    /// Wallet 彩色卡：每步一色（低饱和唱片色，非随机）
    var colors: [Color] {
        switch self {
        case .song:
            return [Color(hex: 0x7A1F2B), Color(hex: 0x3D0E18)]
        case .syntax:
            return [Color(hex: 0x8A5A14), Color(hex: 0x3E2808)]
        case .voices:
            return [Color(hex: 0x0E4D4A), Color(hex: 0x062826)]
        case .layout:
            return [Color(hex: 0x1D3A7A), Color(hex: 0x0C1A3D)]
        case .simulator:
            return [Color(hex: 0x3D2A6B), Color(hex: 0x1B1233)]
        case .export:
            return [Color(hex: 0x14532D), Color(hex: 0x07281A)]
        }
    }
    var help: String {
        switch self {
        case .song:
            return "选一首曲目导出。手选优先；不手选时跟随正在"
                + "播放的曲目，无播放曲时用曲库第一首。"
        case .syntax:
            return "明确选网易/国际就所有格式都按所选语法生成，"
                + "不强制固定；跟随格式为自动档。不匹配只警告，"
                + "再点一次导出按你的选择继续。"
        case .voices:
            return "逐通道覆盖音符盒音色；多音色叠加给每个非鼓"
                + "音符再叠一层；混音台带入默认关，显式开才带入"
                + "静音/独奏/音量/移调。"
        case .layout:
            return "紧凑满铺占地小塔更矮；螺旋外观好看。边长自动"
                + "按曲长放大，塔高不超上限；手动边长太小时导出"
                + "也会自动放大。命令方块上限 150k，超限拦截。"
        case .simulator:
            return "等距塔与导出同一布局数据一一对应，只渲染表面"
                + "块；模拟器逐 tick 点亮发声，3D 可第一人称漫游"
                + "点选方块看命令。"
        case .export:
            return "网易世界 zip / 结构文件 / 注入存档副本 / 国际"
                + " .mcworld。注入只读原存档、生成副本另存。分享"
                + "面板真正存出才记导出记录。"
        }
    }
}

struct UI2WorkshopView: View {
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var engine: PlayerEngine
    @ObservedObject private var store = WorkshopStore.shared
    /// 0=流水线 1=导出记录（常驻）
    @AppStorage("ui2WorkshopTab") private var tab = 0
    @AppStorage("ui2WorkshopStep") private var stepRaw =
        UI2WorkshopStep.song.rawValue
    @State private var helpStep: UI2WorkshopStep?

    private var expanded: UI2WorkshopStep {
        UI2WorkshopStep(rawValue: stepRaw) ?? .song
    }

    private var effectiveSong: Song? {
        if let id = store.selectedSongID,
           let song = library.songs.first(where: { $0.id == id }) {
            return song
        }
        return engine.currentSong ?? library.songs.first
    }

    private var sameSongAsPlaying: Bool {
        guard let song = effectiveSong else { return false }
        return engine.currentSong?.id == song.id
    }

    private var mixerApplies: Bool {
        store.applyMixer && sameSongAsPlaying
    }

    private var mixerZeroVolumeCount: Int {
        engine.channelVolumes.values.filter { $0 <= 0.01 }.count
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

    private var primaryExportKind: WorkshopExportKind {
        store.commandStyle == .international ? .mcworld : .flatWorld
    }

    private var estimateKey: String {
        let muted = effectiveMuted.sorted().map(String.init)
            .joined(separator: ",")
        let overrides = store.soundOverrides.keys.sorted()
            .map { "\($0)=\(store.soundOverrides[$0]?.rawValue ?? "")" }
            .joined(separator: ",")
        return "\(store.parsedSongID ?? "-")|\(store.parsed != nil)|"
            + "\(store.commandStyle.rawValue)|\(store.layoutKind)|"
            + "\(store.sideManual ? store.side : 0)|\(muted)|"
            + "\(effectiveTranspose)|\(overrides)|"
            + "\(store.layerEnabled)|"
            + "\(store.layerEnabled ? store.layerSound.rawValue : "-")"
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            if tab == 0 {
                pipeline
            } else {
                recordsList
            }
        }
        .background(DesignTokens.canvas)
        .onAppear {
            UI2WorkshopEngineAdapter.shared.load(song: effectiveSong)
        }
        .onChange(of: effectiveSong?.id) { _, _ in
            store.load(song: effectiveSong)
        }
        .onChange(of: library.songs.map(\.id)) { _, ids in
            if let id = store.selectedSongID, !ids.contains(id) {
                store.selectedSongID = nil
                store.setStatus("手选曲目已被删除，已切回跟随当前播放。",
                                .warning)
            }
        }
        .task(id: estimateKey) {
            UI2WorkshopEngineAdapter.shared.refreshEstimate(
                muted: effectiveMuted,
                transpose: effectiveTranspose,
                volumes: effectiveVolumes,
                syntax: primaryExportKind.syntax(
                    style: store.commandStyle))
        }
        .sheet(item: $store.shareFile) { file in
            WorkshopShareSheet(url: file.url) {
                store.shareCompleted(file)
            }
            .id(file.id)
        }
        .sheet(item: $helpStep) { step in
            helpSheet(step)
        }
    }

    // MARK: 顶栏（安全区内，不贴灵动岛）

    private var topBar: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text("MC 工坊")
                    .font(DesignTokens.titleFont(24))
                    .foregroundStyle(.white)
                Text(effectiveSong.map {
                    $0.displayTitle(in: library.songs)
                } ?? "未选曲目")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.55))
                    .lineLimit(1)
            }
            Spacer()
            GlassSegmented(
                options: [(0, "工坊流水线"), (1, "导出记录")],
                selection: $tab)
            WhiteCircleButton(systemImage: "square.and.arrow.up",
                              size: 44) {
                tab = 0
                stepRaw = UI2WorkshopStep.export.rawValue
            }
            .accessibilityLabel("快速导出")
        }
        .padding(.horizontal, DesignTokens.margin)
        .padding(.top, 10)
        .padding(.bottom, 12)
    }

    // MARK: Wallet 层叠步骤卡

    private var pipeline: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: -14) {
                ForEach(UI2WorkshopStep.allCases) { step in
                    stepCard(step)
                        .zIndex(step == expanded ? 10
                                : Double(UI2WorkshopStep.allCases
                                    .firstIndex(of: step) ?? 0))
                }
                statusLine
                    .padding(.top, 26)
            }
            .padding(.horizontal, DesignTokens.margin)
            .padding(.bottom, DesignTokens.dockClearance)
        }
    }

    private func stepCard(_ step: UI2WorkshopStep) -> some View {
        let isOpen = step == expanded
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.snappy(duration: 0.32)) {
                    stepRaw = step.rawValue
                }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: step.icon)
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 30)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("\(step.number) · \(step.title)")
                            .font(DesignTokens.headingFont(17))
                            .foregroundStyle(.white)
                        Text(stepSummary(step))
                            .font(.system(size: 12))
                            .foregroundStyle(.white.opacity(0.62))
                            .lineLimit(1)
                    }
                    Spacer()
                    Image(systemName: isOpen
                          ? "chevron.up" : "chevron.down")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.white.opacity(0.7))
                }
                .padding(.horizontal, 18)
                .frame(height: 74)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(step.title)步骤")
            .accessibilityAddTraits(isOpen ? .isSelected : [])

            if isOpen {
                VStack(alignment: .leading, spacing: 14) {
                    stepContent(step)
                    Button {
                        helpStep = step
                    } label: {
                        Label("这一步说明", systemImage: "info.circle")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.75))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 30)
                .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: DesignTokens.largeCardRadius,
                             style: .continuous)
                .fill(LinearGradient(colors: step.colors,
                                     startPoint: .topLeading,
                                     endPoint: .bottomTrailing))
                .overlay(RoundedRectangle(
                    cornerRadius: DesignTokens.largeCardRadius,
                    style: .continuous)
                    .stroke(Color.white.opacity(0.18), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.45), radius: 16, y: 8)
        }
    }

    private func stepSummary(_ step: UI2WorkshopStep) -> String {
        switch step {
        case .song:
            return effectiveSong.map {
                $0.displayTitle(in: library.songs)
            } ?? "曲库是空的，先导入 MIDI"
        case .syntax:
            return store.commandStyle.label
        case .voices:
            if let parsed = store.parsed {
                return "\(parsed.channels.count) 个声部"
                    + (store.layerEnabled ? " · 叠加开" : "")
                    + (mixerApplies ? " · 混音带入" : "")
            }
            return store.isParsing ? "解析中…" : "选曲后解析声部"
        case .layout:
            let kind = store.layoutKind == .spiral
                ? "螺旋" : "紧凑满铺"
            if let estimate = store.estimate {
                return "\(kind) · 占地 \(estimate.sizeX)×"
                    + "\(estimate.sizeZ) · 塔高 \(estimate.sizeY)"
            }
            return "\(kind) · 边长 \(store.side)"
        case .simulator:
            if let sim = store.simulation {
                return "塔 \(sim.sizeX)×\(sim.sizeZ) · "
                    + "\(sim.blocks.count) 块，与导出一一对应"
            }
            return "选曲解析后生成塔形"
        case .export:
            if let label = store.exportingLabel { return label }
            return "主推 \(primaryExportKind.label)"
        }
    }

    @ViewBuilder
    private func stepContent(_ step: UI2WorkshopStep) -> some View {
        switch step {
        case .song: songContent
        case .syntax: syntaxContent
        case .voices: voicesContent
        case .layout: layoutContent
        case .simulator: simulatorContent
        case .export: exportContent
        }
    }

    // MARK: 01 选曲

    private var songContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            if library.songs.isEmpty {
                Text("曲库是空的。用左下角 + 导入 MIDI 后回来选曲。")
                    .font(.system(size: 13))
                    .foregroundStyle(.white.opacity(0.75))
            } else {
                Button {
                    store.selectedSongID = nil
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: store.selectedSongID == nil
                              ? "checkmark.circle.fill" : "play.circle")
                            .foregroundStyle(.white)
                        Text("跟随当前播放")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.white)
                        Spacer()
                    }
                    .padding(12)
                    .background(Color.white.opacity(
                        store.selectedSongID == nil ? 0.20 : 0.08),
                        in: RoundedRectangle(cornerRadius: 16,
                                             style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                ForEach(library.songs) { song in
                    Button {
                        store.selectedSongID = song.id
                    } label: {
                        HStack(spacing: 10) {
                            CoverArtView(song: song, menuEnabled: false)
                                .frame(width: 44, height: 44)
                                .clipShape(RoundedRectangle(
                                    cornerRadius: 12, style: .continuous))
                            VStack(alignment: .leading, spacing: 1) {
                                Text(song.displayTitle(in: library.songs))
                                    .font(.system(size: 14,
                                                  weight: .semibold))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                                Text(song.subtitle)
                                    .font(.system(size: 11))
                                    .foregroundStyle(
                                        .white.opacity(0.6))
                            }
                            Spacer()
                            if effectiveSong?.id == song.id {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 13, weight: .bold))
                                    .foregroundStyle(.white)
                            }
                        }
                        .padding(8)
                        .background(Color.white.opacity(
                            effectiveSong?.id == song.id ? 0.16 : 0.05),
                            in: RoundedRectangle(cornerRadius: 16,
                                                 style: .continuous))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            if store.isParsing {
                Label("正在解析 MIDI…", systemImage: "hourglass")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.75))
            } else if let parseError = store.parseError {
                Text(parseError)
                    .font(.system(size: 12))
                    .foregroundStyle(Color(hex: 0xFF9D94))
                Button("重新解析") {
                    if let song = effectiveSong {
                        store.load(song: song, force: true)
                    }
                }
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(.white)
                .buttonStyle(.plain)
            } else if let parsed = store.parsed {
                Text("\(parsed.channels.count) 个声部 · "
                     + "\(parsed.notes.count) 个音符")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.7))
            }
        }
    }

    // MARK: 02 语法

    private var syntaxContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(CommandStyle.allCases) { style in
                Button {
                    withAnimation(.snappy(duration: 0.22)) {
                        store.commandStyle = style
                    }
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: store.commandStyle == style
                              ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 18))
                            .foregroundStyle(.white)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(style.label)
                                .font(.system(size: 15, weight: .bold))
                                .foregroundStyle(.white)
                            Text(syntaxSnippet(style))
                                .font(.system(size: 11,
                                              design: .monospaced))
                                .foregroundStyle(.white.opacity(0.6))
                                .lineLimit(1)
                        }
                        Spacer()
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.white.opacity(
                        store.commandStyle == style ? 0.22 : 0.08),
                        in: RoundedRectangle(cornerRadius: 18,
                                             style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 18,
                                              style: .continuous)
                        .stroke(Color.white.opacity(
                            store.commandStyle == style ? 0.5 : 0.14),
                            lineWidth: 0.5))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(
                    store.commandStyle == style ? .isSelected : [])
            }
            Text(store.commandStyle.detail)
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.72))
        }
    }

    private func syntaxSnippet(_ style: CommandStyle) -> String {
        switch style {
        case .netease: return "execute @a ~ ~1.62 ~ playsound …"
        case .international:
            return "execute as @a at @s … run playsound …"
        case .follow: return "按导出格式自动建议语法"
        }
    }

    // MARK: 03 声部

    private var voicesContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let parsed = store.parsed {
                ForEach(parsed.channels, id: \.channel) { channel in
                    HStack(spacing: 10) {
                        Text("通道 \(channel.channel + 1)")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 64, alignment: .leading)
                        Menu {
                            ForEach(Sound.allCases, id: \.rawValue) { sound in
                                Button {
                                    if sound == channel.defaultSound {
                                        store.soundOverrides[
                                            channel.channel] = nil
                                    } else {
                                        store.soundOverrides[
                                            channel.channel] = sound
                                    }
                                } label: {
                                    if (store.soundOverrides[channel.channel]
                                        ?? channel.defaultSound) == sound {
                                        Label(sound.label,
                                              systemImage: "checkmark")
                                    } else {
                                        Text(sound.label)
                                    }
                                }
                            }
                        } label: {
                            HStack(spacing: 4) {
                                if store.soundOverrides[channel.channel]
                                    != nil {
                                    Circle().fill(Color(hex: 0x7EE2A8))
                                        .frame(width: 6, height: 6)
                                }
                                Text((store.soundOverrides[channel.channel]
                                      ?? channel.defaultSound).label)
                                    .font(.system(size: 13,
                                                  weight: .semibold))
                                    .foregroundStyle(.white)
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.system(size: 10))
                                    .foregroundStyle(.white.opacity(0.6))
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(Color.white.opacity(0.14),
                                        in: Capsule())
                        }
                        Text("\(channel.noteCount) 音符")
                            .font(.system(size: 12))
                            .foregroundStyle(.white.opacity(0.6))
                        Spacer()
                    }
                }
            } else {
                Text(store.isParsing
                     ? "解析中，完成后逐通道选音色。"
                     : "先在 01 选一首曲目。")
                    .font(.system(size: 13))
                    .foregroundStyle(.white.opacity(0.75))
            }
            Divider().overlay(Color.white.opacity(0.18))
            Toggle("多音色叠加（非鼓音符再叠一层）",
                   isOn: $store.layerEnabled)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .tint(Color(hex: 0x2DD4BF))
            HStack(spacing: 8) {
                ForEach([Sound.harp, .bell, .guitar, .bass, .flute],
                        id: \.rawValue) { sound in
                    Button {
                        store.layerSound = sound
                    } label: {
                        Text(sound.label)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(
                                store.layerSound == sound
                                    ? .black : .white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(
                                store.layerSound == sound
                                    ? Color.white
                                    : Color.white.opacity(0.14),
                                in: Capsule())
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(!store.layerEnabled)
                    .opacity(store.layerEnabled ? 1 : 0.45)
                }
            }
            Divider().overlay(Color.white.opacity(0.18))
            Toggle("带入混音台设置（静音/独奏/音量/移调）",
                   isOn: $store.applyMixer)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .tint(Color(hex: 0x2DD4BF))
                .disabled(store.exportingLabel != nil)
            Text(mixerDetailText)
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.7))
            if mixerApplies, mixerAnomaly {
                Text(mixerWarnText)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color(hex: 0xFF9D94))
            }
        }
    }

    private var mixerAnomaly: Bool {
        !engine.mutedChannels.isEmpty || !engine.soloChannels.isEmpty
            || mixerZeroVolumeCount > 0
    }

    private var mixerWarnText: String {
        "⚠ 带入会让导出缺声部：静音 \(engine.mutedChannels.count) 轨"
            + " · 独奏 \(engine.soloChannels.count) 轨"
            + " · 音量归零 \(mixerZeroVolumeCount) 轨。不要就关掉上方开关。"
    }

    private var mixerDetailText: String {
        if effectiveSong == nil { return "选曲后可带入混音台设置。" }
        if !sameSongAsPlaying {
            return "混音台设置属于正在播放的曲目，工坊曲目与播放"
                + "曲目一致时才带入。"
        }
        if !store.applyMixer { return "导出不带混音台设置（原曲全声部）。" }
        var parts: [String] = []
        if !engine.mutedChannels.isEmpty {
            parts.append("静音 \(engine.mutedChannels.count) 轨")
        }
        if !engine.soloChannels.isEmpty {
            parts.append("独奏 \(engine.soloChannels.count) 轨")
        }
        if engine.transpose != 0 {
            parts.append("移调 \(engine.transpose > 0 ? "+" : "")"
                         + "\(engine.transpose)")
        }
        return parts.isEmpty
            ? "混音台无调整，导出与原曲一致。"
            : "将带入：" + parts.joined(separator: " · ")
    }

    // MARK: 04 布局

    private var layoutContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                layoutChip(.dense, "紧凑满铺")
                layoutChip(.spiral, "螺旋")
            }
            Text(store.layoutKind == .dense
                 ? "每层填满、层末升格反向，占地小、塔更矮。"
                 : "螺旋上升塔，外观好看；长曲自动放大边长。")
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.7))
            HStack {
                Text("占地边长 \(store.side)×\(store.side)"
                     + (store.sideManual ? "（手动）" : "（自动）"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                Spacer()
                Text("自动")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.7))
                Toggle("自动", isOn: Binding(
                    get: { !store.sideManual },
                    set: { store.sideManual = !$0 }))
                    .labelsHidden()
                    .tint(Color(hex: 0x60A5FA))
            }
            Slider(value: Binding(
                get: { Double(store.side) },
                set: { value in
                    store.sideManual = true
                    store.side = min(2048, max(8,
                        Int((value / 2).rounded()) * 2))
                }),
                   in: 8...Double(max(64, store.side)), step: 2)
                .tint(Color(hex: 0x60A5FA))
            if let estimate = store.estimate {
                HStack(spacing: 8) {
                    statBox("\(estimate.sizeY) 层", "塔高")
                    statBox("\(estimate.sizeX)×\(estimate.sizeZ)", "占地")
                    statBox("\(estimate.events)", "音符命令")
                    statBox("\(estimate.blocks)", "命令方块")
                }
                if estimate.blocks > WorkshopStore.maxExportBlocks {
                    Text("⚠ 超过 \(WorkshopStore.maxExportBlocks) 块上限，"
                         + "导出会被拦截：换布局或关叠加。")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color(hex: 0xFF9D94))
                }
            } else if let estimateError = store.estimateError {
                Text("估算失败：\(estimateError)（不是无命令，"
                     + "换布局/边长重试）")
                    .font(.system(size: 12))
                    .foregroundStyle(Color(hex: 0xFF9D94))
            } else {
                Text(store.isEstimating ? "估算中…" : "选曲解析后显示估算")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.7))
            }
            Divider().overlay(Color.white.opacity(0.18))
            TextField(effectiveSong.map {
                $0.displayTitle(in: library.songs)
            } ?? "歌名（留空用曲目标题）", text: $store.title)
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
            TextField("结构名", text: $store.structureName)
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
            Toggle("导出世界时预置隐藏方块到背包",
                   isOn: $store.presetEnabled)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .tint(Color(hex: 0x60A5FA))
            if store.presetEnabled {
                Picker("方块", selection: $store.presetBlockId) {
                    ForEach(InventoryPreset.hiddenBlocks) { block in
                        Text(block.label).tag(block.id)
                    }
                }
                .pickerStyle(.menu)
                .tint(.white)
                Stepper("背包格 \(store.presetSlot)（0-8 快捷栏）",
                        value: $store.presetSlot, in: 0...35)
                    .font(.system(size: 13))
                    .foregroundStyle(.white)
                Stepper("数量 \(store.presetCount)",
                        value: $store.presetCount, in: 1...64)
                    .font(.system(size: 13))
                    .foregroundStyle(.white)
            }
        }
    }

    private func layoutChip(_ kind: LayoutKind,
                            _ title: String) -> some View {
        Button {
            store.layoutKind = kind
        } label: {
            Text(title)
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(store.layoutKind == kind
                                 ? .black : .white)
                .padding(.horizontal, 18)
                .padding(.vertical, 10)
                .background(store.layoutKind == kind
                            ? Color.white
                            : Color.white.opacity(0.14),
                            in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(store.layoutKind == kind
                                ? .isSelected : [])
    }

    private func statBox(_ value: String, _ label: String) -> some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(label)
                .font(.system(size: 10))
                .foregroundStyle(.white.opacity(0.55))
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 9)
        .background(Color.white.opacity(0.10),
                    in: RoundedRectangle(cornerRadius: 14,
                                         style: .continuous))
    }

    // MARK: 05 模拟器（等距 + 3D，只渲染表面）

    private var simulatorContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            WorkshopTowerPreview(
                estimate: store.estimate,
                simulation: store.simulation,
                side: store.simulation?.sizeX
                    ?? store.estimate?.sizeX ?? store.side,
                layout: store.layoutKind,
                layerEnabled: store.layerEnabled,
                pal: Palette(isDark: true))
            if !store.commandPreview.isEmpty {
                Text(commandSampleTitle)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.8))
                ForEach(Array(store.commandPreview.enumerated()),
                        id: \.offset) { _, command in
                    Text(command)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.85))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(Color.black.opacity(0.35),
                                    in: RoundedRectangle(cornerRadius: 10,
                                                         style: .continuous))
                }
            }
            McSimulatorModule(simulation: store.simulation,
                              resetKey: estimateKey,
                              pal: Palette(isDark: true),
                              entranceIndex: 4)
            McSimulator3DModule(simulation: store.simulation,
                                resetKey: estimateKey,
                                pal: Palette(isDark: true),
                                entranceIndex: 5)
        }
    }

    private var commandSampleTitle: String {
        let label = store.commandStyle
            .resolve(isMcWorld: false).label
        return "命令样例（\(label)）"
    }

    // MARK: 06 导出与注入

    private var exportContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let label = store.exportingLabel {
                Text(label)
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.white)
                ProgressView(value: Double(store.exportProgress))
                    .tint(.white)
                HStack {
                    Text(store.exportStage)
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.7))
                    Spacer()
                    Text("\(Int(store.exportProgress * 100))%")
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(.white)
                }
                Button(role: .destructive) {
                    store.cancelExport()
                } label: {
                    Label(store.exportCancelling
                          ? "取消中…" : "取消导出",
                          systemImage: "xmark.circle")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(Color(hex: 0xFF9D94))
                }
                .buttonStyle(.plain)
                .disabled(store.exportCancelling)
            } else {
                ForEach(visibleExportKinds) { kind in
                    exportButton(kind)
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
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 9)
                        .background(Color.white.opacity(0.14),
                                    in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                if let last = store.lastExport {
                    Button {
                        store.reshareLastExport()
                    } label: {
                        Label("分享刚导出的文件",
                              systemImage: "square.and.arrow.up")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                    Text(last.url.lastPathComponent)
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.6))
                        .lineLimit(1)
                }
                exportHint
            }
        }
    }

    private var visibleExportKinds: [WorkshopExportKind] {
        store.showAllExports
            ? [primaryExportKind]
                + WorkshopExportKind.allCases.filter {
                    $0 != primaryExportKind
                }
            : [primaryExportKind]
    }

    private var exportDisabled: Bool {
        store.parsed == nil || store.isEstimating
            || store.estimateError != nil
            || (store.estimate?.events ?? 0) == 0
    }

    @ViewBuilder
    private var exportHint: some View {
        if store.parsed != nil, store.isEstimating {
            Text("估算中，等估算完成再导出。")
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.7))
        } else if store.parsed != nil,
                  let estimateError = store.estimateError {
            Text("估算失败：\(estimateError)（不是无命令）")
                .font(.system(size: 12))
                .foregroundStyle(Color(hex: 0xFF9D94))
        } else if store.parsed != nil,
                  let estimate = store.estimate,
                  estimate.events == 0 {
            Text("当前没有可导出的命令：检查混音台静音/独奏"
                 + "是否把声部全关了。")
                .font(.system(size: 12))
                .foregroundStyle(Color(hex: 0xFF9D94))
        } else if store.parsed == nil {
            Text("先在 01 选曲并等解析完成。")
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.7))
        }
    }

    private func exportButton(_ kind: WorkshopExportKind) -> some View {
        let primary = kind == primaryExportKind
        return Button {
            startExport(kind)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: kind.icon)
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(primary ? .black : .white)
                VStack(alignment: .leading, spacing: 2) {
                    Text(kind.label)
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(primary ? .black : .white)
                        .multilineTextAlignment(.leading)
                    Text(kind.detail(style: store.commandStyle))
                        .font(.system(size: 11))
                        .foregroundStyle(primary
                                         ? Color.black.opacity(0.65)
                                         : .white.opacity(0.65))
                        .multilineTextAlignment(.leading)
                }
                Spacer()
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(primary ? Color.white
                        : Color.white.opacity(0.12),
                        in: RoundedRectangle(cornerRadius: 20,
                                             style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(exportDisabled)
        .opacity(exportDisabled ? 0.45 : 1)
    }

    private func startExport(_ kind: WorkshopExportKind) {
        if store.interceptIntlSyntax(
            kind: kind, muted: effectiveMuted,
            transpose: effectiveTranspose,
            volumes: effectiveVolumes) {
            return
        }
        if store.interceptMixerExport(
            applies: mixerApplies,
            mutedCount: engine.mutedChannels.count,
            soloCount: engine.soloChannels.count,
            zeroVolumeCount: mixerZeroVolumeCount,
            kind: kind, muted: effectiveMuted,
            transpose: effectiveTranspose,
            volumes: effectiveVolumes) {
            return
        }
        if kind == .injectSave {
            startInject(kind)
            return
        }
        store.export(
            kind: kind,
            songTitle: effectiveSong.map {
                $0.displayTitle(in: library.songs)
            } ?? "",
            muted: effectiveMuted,
            transpose: effectiveTranspose,
            volumes: effectiveVolumes,
            mixerApplies: mixerApplies,
            mixerMutedCount: engine.mutedChannels.count,
            mixerSoloCount: engine.soloChannels.count,
            mixerZeroVolumeCount: mixerZeroVolumeCount)
    }

    private func startInject(_ kind: WorkshopExportKind) {
        guard store.parsed != nil else {
            store.setStatus("导出失败：先选一首曲目并等解析完成，"
                            + "再注入存档", .error)
            return
        }
        guard store.exportingLabel == nil else {
            store.setStatus("正在导出，等当前导出完成后再注入存档",
                            .warning)
            return
        }
        let pickedSongID = effectiveSong?.id
        let types = [UTType.zip]
            + [UTType(filenameExtension: "mcworld")].compactMap { $0 }
        DocumentPicker.shared.present(
            types: types, allowsMultiple: false
        ) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else {
                    store.setStatus("没有选到存档文件，请重新点注入"
                                    + "存档选择。", .warning)
                    return
                }
                guard effectiveSong?.id == pickedSongID,
                      store.parsedSongID == pickedSongID else {
                    store.setStatus("选文件期间曲目已变化，注入已"
                                    + "取消，请重新点注入存档。",
                                    .warning)
                    return
                }
                store.export(
                    kind: kind,
                    songTitle: effectiveSong.map {
                        $0.displayTitle(in: library.songs)
                    } ?? "",
                    muted: effectiveMuted,
                    transpose: effectiveTranspose,
                    volumes: effectiveVolumes,
                    mixerApplies: mixerApplies,
                    mixerMutedCount: engine.mutedChannels.count,
                    mixerSoloCount: engine.soloChannels.count,
                    mixerZeroVolumeCount: mixerZeroVolumeCount,
                    saveURL: url)
            case .failure(let error):
                if (error as NSError).code != NSUserCancelledError {
                    store.setStatus(
                        "导出失败：\(error.localizedDescription)",
                        .error)
                }
            }
        }
    }

    // MARK: 导出记录

    private var recordsList: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("最近 20 条，分享保存成功才记录")
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.55))
                    Spacer()
                    if !store.exportRecords.isEmpty {
                        Button("清空") { store.clearExportRecords() }
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Color(hex: 0xFF9D94))
                            .buttonStyle(.plain)
                    }
                }
                if store.exportRecords.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "tray")
                            .font(.system(size: 30))
                            .foregroundStyle(.white.opacity(0.4))
                        Text("还没有导出记录")
                            .font(DesignTokens.headingFont(16))
                            .foregroundStyle(.white)
                        Button {
                            tab = 0
                            stepRaw = UI2WorkshopStep.export.rawValue
                        } label: {
                            Text("去导出一首")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundStyle(.black)
                                .padding(.horizontal, 20)
                                .padding(.vertical, 11)
                                .background(Capsule().fill(.white))
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 60)
                } else {
                    ForEach(store.exportRecords) { record in
                        HStack(spacing: 10) {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(Color(hex: 0x7EE2A8))
                            VStack(alignment: .leading, spacing: 1) {
                                Text(record.fileName)
                                    .font(.system(size: 13,
                                                  weight: .semibold))
                                    .foregroundStyle(.white)
                                    .lineLimit(2)
                                Text(record.kindLabel)
                                    .font(.system(size: 11))
                                    .foregroundStyle(.white.opacity(0.55))
                            }
                            Spacer()
                            Text(record.date.formatted(
                                .dateTime.month().day().hour().minute()
                                    .locale(Locale(identifier: "zh_CN"))))
                                .font(.system(size: 11,
                                              design: .monospaced))
                                .foregroundStyle(.white.opacity(0.55))
                        }
                        .padding(14)
                        .background(Color.white.opacity(0.07),
                                    in: RoundedRectangle(cornerRadius: 18,
                                                         style: .continuous))
                    }
                }
            }
            .padding(.horizontal, DesignTokens.margin)
            .padding(.bottom, DesignTokens.dockClearance)
        }
    }

    @ViewBuilder
    private var statusLine: some View {
        if let status = store.status {
            let color: Color = switch store.statusKind {
            case .success: Color(hex: 0x7EE2A8)
            case .warning: Color.orange
            case .error: Color(hex: 0xFF9D94)
            case .cancelled, .info: Color.white.opacity(0.6)
            }
            HStack(spacing: 7) {
                Circle().fill(color).frame(width: 7, height: 7)
                Text(status)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(color)
                Spacer()
            }
            .padding(14)
            .background(Color.white.opacity(0.07),
                        in: RoundedRectangle(cornerRadius: 16,
                                             style: .continuous))
        }
    }

    private func helpSheet(_ step: UI2WorkshopStep) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("\(step.number) · \(step.title)")
                    .font(DesignTokens.titleFont(22))
                    .foregroundStyle(.white)
                Spacer()
                WhiteCircleButton(systemImage: "checkmark", size: 44) {
                    helpStep = nil
                }
                .accessibilityLabel("关闭说明")
            }
            Text(step.help)
                .font(.system(size: 15))
                .foregroundStyle(.white.opacity(0.8))
                .lineSpacing(4)
            Spacer()
        }
        .padding(DesignTokens.margin)
        .frame(maxWidth: .infinity, maxHeight: .infinity,
               alignment: .topLeading)
        .background(DesignTokens.canvas)
        .presentationDetents([.medium])
    }
}
