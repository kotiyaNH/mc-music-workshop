import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - UI2 工坊（新引擎接线）
// Wallet 层叠彩色步骤卡 + 双段玻璃胶囊（流水线/导出记录）。
// 双态：画布/顶栏/记录/状态走 DesignTokens 动态色
// （浅色真浅底黑字）；步骤卡两态恒深色渐变，卡上白字
// 保留，渐变经 themed() 使黑白单色模式转灰阶；
// tint 统一 DesignTokens.accent（用户选莫奈强调色）。
// 状态常驻：WCWorkshopSession.shared 单例 + 展开步/页签/
// 手选曲 @AppStorage，切页回来选曲/语法/布局/展开位置全不丢。
// 曲库/播放走 CoreLibrary/CorePlayer/CoreTrack，解析走
// CoreParsedMIDI 转 WCSong，估算/预览/导出/注入/记录
// 全走 WCWorkshopSession，预览/模拟器吃 WCPreview。

/// 工坊导出步输入框焦点身份（标题/结构名/
/// MC 存档输出名称共用）：焦点状态由工坊页
/// 持有并下传，旋转换布局树后可恢复焦点
/// （见 UI2WorkshopView.focusedField）。
enum UI2WorkshopField: Hashable {
    case title, structureName, outputName
}

/// CoreParsedMIDI -> WCSong：gameTick = 5 + round(秒*20)，
/// 音色按音符时刻该通道 program 分组（鼓通道固定鼓组），
/// 与 WCNote 约定一致。program 中途切换按 events 时间线
/// 二分取音符 startTick 时刻的值，不用首个 program 糊弄。
private enum WCWorkshopSongFactory {
    static func make(track: CoreTrack, title: String,
                     parsed: CoreParsedMIDI) -> WCSong {
        var timelines: [Int: [(tick: Int64, program: Int)]] = [:]
        for event in parsed.events where event.kind == 0xC0 {
            timelines[event.channel, default: []]
                .append((event.tick, Int(event.data1)))
        }
        func program(channel: Int, atTick tick: Int64) -> Int {
            guard let line = timelines[channel], !line.isEmpty
            else {
                return parsed.channels
                    .first { $0.channel == channel }?.program ?? 0
            }
            var lo = 0
            var hi = line.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if line[mid].tick <= tick {
                    lo = mid + 1
                } else {
                    hi = mid
                }
            }
            return lo > 0 ? line[lo - 1].program : line[0].program
        }
        let notes = parsed.notes.map { note in
            WCNote(
                // 钳制防畸形长曲 start*20 超 Int 范围陷阱崩溃
                gameTick: 5 + Int((min(max(note.start, 0), 5_000_000)
                    * 20).rounded()),
                channel: note.channel,
                midi: note.pitch,
                velocity: note.velocity,
                sound: note.channel == 9
                    ? .drums
                    : WCSound.forProgram(
                        program(channel: note.channel,
                                atTick: note.startTick)))
        }
        var byChannel: [Int: [WCNote]] = [:]
        for note in notes {
            byChannel[note.channel, default: []].append(note)
        }
        let channels = parsed.channels.map { info in
            let list = byChannel[info.channel] ?? []
            return WCChannel(
                channel: info.channel,
                program: info.program,
                noteCount: list.count,
                minMidi: list.map(\.midi).min() ?? 0,
                maxMidi: list.map(\.midi).max() ?? 0,
                defaultSound: info.channel == 9
                    ? .drums : WCSound.forProgram(info.program))
        }
        return WCSong(id: track.id, title: title,
                      fileName: track.id, notes: notes,
                      channels: channels,
                      durationSec: parsed.duration)
    }
}

/// 带完成回调的分享面板：真正存/发出去才落导出记录
/// （session.markShared），取消不记。
private struct WCShareSheet: UIViewControllerRepresentable {
    let url: URL
    let onCompleted: () -> Void
    @Environment(\.colorScheme) private var scheme
    func makeUIViewController(
        context: Context
    ) -> UIActivityViewController {
        let vc = UIActivityViewController(
            activityItems: [url], applicationActivities: nil)
        vc.overrideUserInterfaceStyle =
            scheme == .dark ? .dark : .light
        vc.completionWithItemsHandler = { _, completed, _, _ in
            if completed {
                DispatchQueue.main.async { onCompleted() }
            }
        }
        return vc
    }
    func updateUIViewController(
        _ controller: UIActivityViewController, context: Context
    ) {
        controller.overrideUserInterfaceStyle =
            scheme == .dark ? .dark : .light
    }
}

/// 待分享回执：url 已对齐 receipt.fileName（注入实际
/// 语法与预测不一致时改名），记录绑定回执本身。
private struct WCShareItem: Identifiable {
    let id = UUID()
    let url: URL
    let receipt: WCReceipt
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
    /// Wallet 彩色卡：每步一色（低饱和唱片色，非随机）；
    /// themed() 使黑白单色模式同明度转灰阶
    var colors: [Color] {
        switch self {
        case .song:
            return [DesignTokens.themed(hex: 0x7A1F2B),
                        DesignTokens.themed(hex: 0x3D0E18)]
        case .syntax:
            return [DesignTokens.themed(hex: 0x8A5A14),
                        DesignTokens.themed(hex: 0x3E2808)]
        case .voices:
            return [DesignTokens.themed(hex: 0x0E4D4A),
                        DesignTokens.themed(hex: 0x062826)]
        case .layout:
            return [DesignTokens.themed(hex: 0x1D3A7A),
                        DesignTokens.themed(hex: 0x0C1A3D)]
        case .simulator:
            return [DesignTokens.themed(hex: 0x3D2A6B),
                        DesignTokens.themed(hex: 0x1B1233)]
        case .export:
            return [DesignTokens.themed(hex: 0x14532D),
                        DesignTokens.themed(hex: 0x07281A)]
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
            return "逐个通道调静音、音量和音符盒音色；多音色"
                + "叠加会给每个非鼓音符再叠一层；混音台设置"
                + "默认不带入，手动打开才带入。"
        case .layout:
            return "紧凑满铺占地小、塔更矮；螺旋更好看。边长会"
                + "按曲长自动放大，塔高不超上限；手动边长太小"
                + "时导出也会自动放大。命令方块最多 15 万个。"
        case .simulator:
            return "预览的塔和导出结果一模一样，只显示表面方块；"
                + "模拟器会一步步点亮发声，3D 里可以走进去，"
                + "点方块看它的命令。"
        case .export:
            return "可以导出网易世界压缩包、结构文件、国际版"
                + " .mcworld，也可以把音乐写进存档的副本——"
                + "原存档不会动。真正保存成功才记导出记录。"
        }
    }
}

struct UI2WorkshopView: View {
    @Environment(\.accessibilityReduceMotion)
    private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    /// iPhone 横屏 .compact（高约 390pt）：流水线
    /// 改左步骤栏+右内容分栏；竖屏 .regular 恒走
    /// 原 Wallet 层叠，零变化。
    @Environment(\.verticalSizeClass)
    private var verticalSizeClass
    private var isCompactHeight: Bool {
        verticalSizeClass == .compact
    }
    /// 观察主题中枢：单色/强调色切换即时重绘彩卡与 tint
    @ObservedObject private var theme = UI2ThemeStore.shared
    @ObservedObject private var ambient = UI2AmbientStore.shared
    @EnvironmentObject private var library: CoreLibrary
    @EnvironmentObject private var player: CorePlayer
    @ObservedObject private var session = WCWorkshopSession.shared
    /// 0=流水线 1=导出记录（常驻）
    @AppStorage("ui2WorkshopTab") private var tab = 0
    @AppStorage("ui2WorkshopStep") private var stepRaw =
        UI2WorkshopStep.song.rawValue
    /// 手选曲目 id（空=跟随当前播放，常驻）
    @AppStorage("ui2WorkshopSelectedTrackID")
    private var selectedTrackID = ""
    @State private var helpStep: UI2WorkshopStep?
    @State private var isParsing = false
    @State private var parseError: String?
    @State private var loadGeneration = 0
    /// 模拟器二选一：等距/3D 只挂一个（双 30Hz
    /// Canvas 同挂是工坊页发热大头）
    @AppStorage("ui2SimulatorMode") private var simulatorMode = 0
    @State private var shareItem: WCShareItem?
    /// 已落记录的回执 id：同一回执重复分享不重复记账
    @State private var recordedReceiptIDs: Set<UUID> = []
    /// 混音台警告确认指纹：同 kind+同设置再点才放行。
    @State private var mixerConfirmedKey: String?
    /// 导出步两输入框焦点：竖屏层叠卡与横屏
    /// 分栏是两棵树，旋转换树焦点被系统收掉；
    /// 记最近焦点+丢失时刻，旋转后 0.5s 内
    /// 恢复（主动点完成收键盘后旋转不复活，
    /// 见 body onChange(isCompactHeight)）。
    @FocusState private var focusedField: UI2WorkshopField?
    @State private var lastFocusedField: UI2WorkshopField?
    @State private var focusLostAt: Date?

    private var expanded: UI2WorkshopStep {
        UI2WorkshopStep(rawValue: stepRaw) ?? .song
    }

    /// 画布上状态色：深色用浅色值、浅色用深色值
    /// （浅粉/浅绿压近白底仅 ~1.5:1，必须换深值），
    /// 再经 themed() 使单色模式转灰阶。卡内状态色
    /// 恒深卡底，直接 themed(hex:) 浅值即可。
    private func canvasStatusColor(dark: UInt32,
                                   light: UInt32) -> Color {
        DesignTokens.themed(
            hex: colorScheme == .dark ? dark : light)
    }
    private var canvasError: Color {
        canvasStatusColor(dark: 0xFF9D94, light: 0xC0392B)
    }
    private var canvasSuccess: Color {
        canvasStatusColor(dark: 0x7EE2A8, light: 0x1E7A46)
    }
    private var canvasWarning: Color {
        canvasStatusColor(dark: 0xFF9500, light: 0xB45309)
    }

    private var effectiveTrack: CoreTrack? {
        if !selectedTrackID.isEmpty,
           let track = library.track(id: selectedTrackID) {
            return track
        }
        return player.currentTrack ?? library.tracks.first
    }

    private var sameTrackAsPlaying: Bool {
        guard let track = effectiveTrack else { return false }
        return player.currentTrack?.id == track.id
    }

    private var mixerApplies: Bool {
        session.applyMixer && sameTrackAsPlaying && session.song != nil
    }

    private var mixerZeroVolumeCount: Int {
        player.channelVolumes.values.filter { $0 <= 0.01 }.count
    }

    private var primaryExportKind: WCExportKind {
        session.commandStyle == .international
            ? .mcworld : .flatWorld
    }

    /// 模拟器重置指纹：曲目+影响塔形的设置（不含标题/
    /// 结构名，打字不重置模拟器）。
    private var resetKey: String {
        let muted = session.mutedChannels.sorted()
            .map(String.init).joined(separator: ",")
        let overrides = session.soundOverrides.keys.sorted()
            .map { "\($0)=\(session.soundOverrides[$0]?.rawValue ?? "")" }
            .joined(separator: ",")
        let volumes = session.channelVolumes.keys.sorted()
            .map { "\($0)=\(session.channelVolumes[$0] ?? 1)" }
            .joined(separator: ",")
        return "\(session.song?.id ?? "-")"
            + "|\(session.commandStyle.rawValue)"
            + "|\(session.layout.rawValue)"
            + "|\(session.autoSide ? 0 : session.side)"
            + "|\(muted)|\(session.transpose)|\(overrides)"
            + "|\(volumes)|\(session.layerEnabled)"
            + "|\(session.layerEnabled ? session.layerSound.rawValue : "-")"
    }

    var body: some View {
        // 顶栏玻璃浮层（同歌单页参照）：分段胶囊
        // + 两侧圆钮浮在内容上方，不占死高度；
        // 内容首行留浮层高避让，滚动时从浮层下
        // 滚过，顶部色雾渐变模糊不锐利透字。
        Group {
            if tab == 0 {
                if isCompactHeight {
                    compactPipeline
                        .transition(.gradientBlurPop)
                } else {
                    pipeline
                        .transition(.gradientBlurPop)
                }
            } else {
                recordsList
                    .transition(.gradientBlurPop)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .top) {
            GradientBlurScrim(
                edge: .top,
                height: isCompactHeight ? 100 : 148,
                strength: 0.92)
                .ignoresSafeArea(.container, edges: .top)
        }
        .overlay(alignment: .top) { topBar }
        // D7：键盘完成条（Theme.keyboardDoneBar），
        // 覆盖本页全部输入框（含 MC 存档输出名称）。
        .keyboardDoneBar()
        .animation(UI2Motion.resolve(
            reduceMotion: reduceMotion,
            .easeInOut(duration: 0.32)), value: tab)
        // 旋转横竖屏分栏切换走同一动画闸门
        .animation(UI2Motion.resolve(
            reduceMotion: reduceMotion,
            .snappy(duration: 0.34)), value: isCompactHeight)
        .onChange(of: focusedField) { _, field in
            if let field {
                lastFocusedField = field
                focusLostAt = nil
            } else {
                focusLostAt = Date()
            }
        }
        .onChange(of: isCompactHeight) { _, _ in
            // 旋转换树丢焦点则恢复：焦点还在或
            // 刚丢（<0.5s，与旋转同一事务）才算
            // 旋转所致；主动收键盘后旋转不复活。
            guard let field = focusedField
                    ?? lastFocusedField else { return }
            if focusedField == nil {
                guard let lost = focusLostAt,
                      Date().timeIntervalSince(lost) < 0.5
                else { return }
            }
            DispatchQueue.main.async {
                focusedField = field
            }
        }
        // 不铺不透明画布：根 Backdrop 环境光/壁纸透出
        .onAppear {
            // 落盘页签/模拟器模式失效值归一，防分段
            // 控件无选中、内容与标题对不上
            if tab != 0, tab != 1 { tab = 0 }
            if simulatorMode != 0, simulatorMode != 1 {
                simulatorMode = 0
            }
            loadEffective()
            // 离开期间混音台改动不触发本页 onChange，
            // 回工坊时按常驻开关重同步，防导出带旧混音；
            // 播放已切走则恢复手动声部，防混音残留进导出。
            if mixerApplies {
                syncMixerToSession()
            } else if session.applyMixer,
                      !sameTrackAsPlaying {
                restorePreMixer()
            }
        }
        .onChange(of: effectiveTrack?.id) { _, _ in
            loadEffective()
        }
        .onReceive(NotificationCenter.default.publisher(
            for: .coreLibraryTrackRenamed)) { note in
            guard let oldID = note.userInfo?["oldID"] as? String,
                  let renamed = note.userInfo?["newTrack"]
                      as? CoreTrack,
                  selectedTrackID == oldID
            else { return }
            selectedTrackID = renamed.id
        }
        .onChange(of: library.tracks.map(\.id)) { _, ids in
            if !selectedTrackID.isEmpty,
               !ids.contains(selectedTrackID) {
                selectedTrackID = ""
                session.setStatus(
                    "手选曲目已被删除，已切回跟随当前播放。",
                    .warning)
            }
        }
        .onChange(of: sameTrackAsPlaying) { _, same in
            if mixerApplies {
                syncMixerToSession()
            } else if session.applyMixer, !same {
                // 播放切走：混音不再属于工坊曲目，恢复
                // 手动声部，绝不带着旧混音静默导出缺声部
                restorePreMixer()
            }
        }
        .onChange(of: player.isPreparing) { _, preparing in
            // 播放器解析完才重置混音台，此时才同步新曲混音
            if !preparing, mixerApplies { syncMixerToSession() }
        }
        .onChange(of: player.mutedChannels) { _, _ in
            if mixerApplies { syncMixerToSession() }
        }
        .onChange(of: player.soloChannels) { _, _ in
            if mixerApplies { syncMixerToSession() }
        }
        .onChange(of: player.channelVolumes) { _, _ in
            if mixerApplies { syncMixerToSession() }
        }
        .onChange(of: player.transpose) { _, _ in
            if mixerApplies { syncMixerToSession() }
        }
        .onChange(of: session.lastReceipt?.id) { _, _ in
            if let receipt = session.lastReceipt {
                presentShare(receipt)
            }
        }
        .sheet(item: $shareItem) { item in
            WCShareSheet(url: item.url) {
                if recordedReceiptIDs
                    .insert(item.receipt.id).inserted {
                    session.markShared(item.receipt)
                }
            }
            .id(item.id)
        }
        .sheet(item: $helpStep) { step in
            helpSheet(step)
                .gradientBlurAppear()
        }
    }

    // MARK: 选曲加载（CoreParsedMIDI -> WCSong -> session）

    private func loadEffective(force: Bool = false) {
        guard let track = effectiveTrack else {
            loadGeneration += 1
            isParsing = false
            parseError = nil
            if session.song != nil { session.select(song: nil) }
            return
        }
        if !force, session.song?.id == track.id {
            // 切去别曲解析中又切回当前曲：必须作废在途解析
            // 并复位 isParsing，否则旧解析完成时被代际/曲目
            // 守卫丢弃、无人复位，导出按钮永久禁用。
            loadGeneration += 1
            isParsing = false
            parseError = nil
            return
        }
        loadGeneration += 1
        let generation = loadGeneration
        isParsing = true
        parseError = nil
        let title = library.displayTitle(for: track)
        // 正在播放同一首时复用播放器已解析结果，免重读文件
        let playingParsed = player.currentTrack?.id == track.id
            ? player.parsed : nil
        Task.detached(priority: .userInitiated) {
            let result = Result { () -> WCSong in
                let parsed = try playingParsed
                    ?? CoreLibrary.parse(track: track)
                return WCWorkshopSongFactory.make(
                    track: track, title: title, parsed: parsed)
            }
            await MainActor.run {
                guard generation == loadGeneration else { return }
                guard effectiveTrack?.id == track.id else {
                    // 目标曲已变但没人发起新解析：复位并补解析
                    isParsing = false
                    loadEffective()
                    return
                }
                isParsing = false
                switch result {
                case .success(let song):
                    session.select(song: song)
                    if mixerApplies { syncMixerToSession() }
                case .failure(let error):
                    // 解析失败不留旧曲冒充当前曲导出
                    session.select(song: nil)
                    parseError = error.localizedDescription
                    session.setStatus(
                        "解析失败：\(error.localizedDescription)",
                        .error)
                }
            }
        }
    }

    /// 混音台带入：静音（含独奏反选）/音量/移调写进
    /// session，估算/预览/导出同源生效。
    private func syncMixerToSession() {
        // 播放器解析新曲期间混音台还是上一首的（解析完才
        // 重置），此时同步会把旧曲混音记到新曲头上；
        // isPreparing 落下时 onChange 会补同步。
        guard mixerApplies, !player.isPreparing,
              let song = session.song else { return }
        if session.preMixerSnapshot == nil {
            session.preMixerSnapshot = (
                muted: session.mutedChannels,
                volumes: session.channelVolumes,
                transpose: session.transpose)
        }
        var muted = player.mutedChannels
        if !player.soloChannels.isEmpty {
            for channel in song.channels
            where !player.soloChannels.contains(channel.channel) {
                muted.insert(channel.channel)
            }
        }
        session.mutedChannels = muted
        session.channelVolumes = player.channelVolumes
            .mapValues { Double($0) }
        session.transpose = player.transpose
    }

    /// 恢复混音带入前的手动声部（无快照=从未真正带入，
    /// 手动设置原样保留，不清零）。
    private func restorePreMixer() {
        guard let snapshot = session.preMixerSnapshot else {
            return
        }
        session.preMixerSnapshot = nil
        session.mutedChannels = snapshot.muted
        session.channelVolumes = snapshot.volumes
        session.transpose = snapshot.transpose
    }

    // MARK: 顶栏玻璃浮层（同歌单页：分段居中浮层
    // + 两侧圆钮，浮在内容上方不占死高度）

    /// 浮层占高：顶距 10 + 胶囊 56 + 底呼吸 24；
    /// 内容首行按此留白，首卡标题不被浮层压住，
    /// 滚动时从浮层下滚过（色雾渐变保可读）。
    private var topOverlayClearance: CGFloat {
        DesignTokens.scaled(
            DesignTokens.topBarInset
                + DesignTokens.capsulePrimaryHeight + 24,
            landscape: isCompactHeight)
    }

    private var topBar: some View {
        // 单层 HStack（同曲库顶栏根治）：旧
        // ZStack 把整宽 HStack+Spacer 压在分段
        // 胶囊上层，Spacer 盖住分段点不动；
        // 两侧圆钮等宽，分段天然真居中。
        HStack(spacing: 0) {
            topRoundButton(
                "info.circle",
                label: "当前步骤说明") {
                helpStep = expanded
            }
            Spacer(minLength: 0)
                .allowsHitTesting(false)
            FloatingTopSegmented(
                options: [(0, "流水线"), (1, "记录")],
                selection: $tab,
                segmentWidth: 72,
                fontSize: 15,
                landscape: isCompactHeight)
            Spacer(minLength: 0)
                .allowsHitTesting(false)
            topRoundButton(
                "square.and.arrow.up",
                label: "跳到导出步骤") {
                withAnimation(UI2Motion.resolve(
                    reduceMotion: reduceMotion,
                    .snappy(duration: 0.3))) {
                    tab = 0
                    stepRaw =
                        UI2WorkshopStep.export.rawValue
                }
            }
        }
        .frame(height: DesignTokens.scaled(
            DesignTokens.capsulePrimaryHeight,
            landscape: isCompactHeight))
        .padding(.horizontal, DesignTokens.margin)
        .padding(.top, DesignTokens.scaled(
            DesignTokens.topBarInset,
            landscape: isCompactHeight))
        .padding(.bottom, 8)
    }

    private func topRoundButton(
        _ icon: String, label: String,
        action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(DesignTokens.ink)
                .frame(width: DesignTokens.scaled(
                           DesignTokens.roundButtonSize,
                           landscape: isCompactHeight),
                       height: DesignTokens.scaled(
                           DesignTokens.roundButtonSize,
                           landscape: isCompactHeight))
                .liquidGlassSurface(in: Circle(),
                                    interactive: true,
                                    clear: true)
                .contentShape(Circle())
        }
        .buttonStyle(PressScaleButtonStyle())
        .accessibilityLabel(label)
    }

    // MARK: 流水线步骤卡

    private var pipeline: some View {
        ScrollView(.vertical, showsIndicators: false) {
            // 回归原来的 Wallet 堆叠样式：负间距
            // 叠卡、展开卡置顶层。展开卡底部多留
            // 堆叠量内边距，内容不被下一张卡压；
            // Dock 避让靠下方 safeAreaInset。
            VStack(spacing: -22) {
                ForEach(Array(UI2WorkshopStep.allCases
                    .enumerated()), id: \.element.id) {
                    index, step in
                    stepCard(step)
                        .scaleEffect(step == expanded
                            ? 1 : 0.985, anchor: .top)
                        .offset(y: step == expanded ? 0 : 4)
                        .zIndex(step == expanded
                            ? 100 : Double(index))
                }
                statusLine
                    .padding(.top, 34)
            }
            // 堆叠卡切换统一柔和弹簧：展开顶层上浮、
            // 其余下沉让位，内容连贯不硬切不闪。
            .animation(UI2Motion.resolve(
                reduceMotion: reduceMotion,
                .spring(response: 0.45,
                        dampingFraction: 0.85)),
                value: expanded)
            .padding(.horizontal, DesignTokens.margin)
            .padding(.top, topOverlayClearance)
            .padding(.bottom, 16)
        }
        // Dock 避让走 safeAreaInset 收缩滚动视口：
        // 只给内容末尾加 padding 时，滚动中途展开卡
        // 仍会滑到悬浮 Dock 下被压（真机 NG）；
        // 视口底边抬到 Dock 上方，内容任何滚动
        // 位置都不进 Dock 区，末行完整可滚。
        .safeAreaInset(edge: .bottom, spacing: 0) {
            Color.clear
                .frame(height: DesignTokens.dockClearance)
                .allowsHitTesting(false)
        }
        .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
        // 滑内容交互式收键盘（导出标题/结构名/
        // 输出名称输入时），配合完成条
        .scrollDismissesKeyboard(.interactively)
    }

    /// 横屏流水线左右分栏：左栏 6 步常驻可选
    /// （不再钱包层叠滚找步骤），右栏当前步内容
    /// 独立滚动。两栏底部都留 Dock 避让，末行可
    /// 滚出悬浮 Dock 之上；左右安全区由系统避让
    /// （灵动岛侧），只加常规边距。
    private var compactPipeline: some View {
        GeometryReader { geo in
            let railW = min(300, max(230,
                                      geo.size.width * 0.38))
            HStack(alignment: .top, spacing: 16) {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 8) {
                        ForEach(UI2WorkshopStep.allCases) {
                            step in
                            stepRailRow(step)
                        }
                    }
                    .padding(.bottom, 16)
                }
                .frame(width: railW)
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    Color.clear
                        .frame(height: UI2Landscape.dockClearance)
                        .allowsHitTesting(false)
                }
                .scrollEdgeEffectStyle(.soft,
                                       for: [.top, .bottom])
                .scrollDismissesKeyboard(.interactively)
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 14) {
                        stepCard(expanded)
                        statusLine
                    }
                    .padding(.bottom, 16)
                }
                .frame(maxWidth: .infinity)
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    Color.clear
                        .frame(height: UI2Landscape.dockClearance)
                        .allowsHitTesting(false)
                }
                .scrollEdgeEffectStyle(.soft,
                                       for: [.top, .bottom])
                .scrollDismissesKeyboard(.interactively)
            }
            .padding(.horizontal, DesignTokens.margin)
            .padding(.top, topOverlayClearance)
        }
    }

    /// 左栏步骤行：选中步用其彩卡色（与右栏卡同源），
    /// 未选玻璃卡面；摘要单行截断不撑宽栏。
    private func stepRailRow(_ step: UI2WorkshopStep)
        -> some View {
        let isOpen = step == expanded
        return Button {
            withAnimation(UI2Motion.resolve(
                reduceMotion: reduceMotion,
                .snappy(duration: 0.32))) {
                stepRaw = step.rawValue
            }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: step.icon)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(isOpen ? .white
                                     : DesignTokens.ink)
                    .frame(width: 26)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(step.number)
                            .font(.system(size: 10,
                                          weight: .bold,
                                          design: .monospaced))
                            .foregroundStyle(isOpen
                                ? .white.opacity(0.85)
                                : DesignTokens.inkSecondary)
                        Text(step.title)
                            .font(.system(size: 15,
                                          weight: .bold))
                            .foregroundStyle(isOpen ? .white
                                             : DesignTokens.ink)
                            .lineLimit(1)
                    }
                    Text(stepSummary(step))
                        .font(.system(size: 11))
                        .foregroundStyle(isOpen
                            ? .white.opacity(0.72)
                            : DesignTokens.inkSecondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(isOpen
                        ? .white.opacity(0.85)
                        : DesignTokens.inkTertiary)
            }
            .padding(.horizontal, 14)
            .frame(height: 52)
            .background {
                if isOpen {
                    RoundedRectangle(
                        cornerRadius: DesignTokens.smallCardRadius, style: .continuous)
                        .fill(LinearGradient(
                            colors: cardColors(step),
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing))
                } else {
                    RoundedRectangle(
                        cornerRadius: DesignTokens.smallCardRadius, style: .continuous)
                        .fill(DesignTokens.card)
                }
            }
            .overlay(RoundedRectangle(cornerRadius: DesignTokens.smallCardRadius,
                                      style: .continuous)
                .stroke(isOpen
                        ? Color.white.opacity(0.22)
                        : DesignTokens.glassStroke,
                        lineWidth: DesignTokens.glassStrokeWidth))
            .contentShape(RoundedRectangle(cornerRadius: DesignTokens.smallCardRadius,
                                           style: .continuous))
        }
        .buttonStyle(PressScaleButtonStyle())
        .accessibilityLabel("\(step.title)步骤")
        .accessibilityAddTraits(isOpen ? .isSelected : [])
    }

    private func stepCard(_ step: UI2WorkshopStep) -> some View {
        let isOpen = step == expanded
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(UI2Motion.resolve(
                    reduceMotion: reduceMotion,
                    .spring(response: 0.45,
                            dampingFraction: 0.85))) {
                    stepRaw = step.rawValue
                }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: step.icon)
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 30)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 7) {
                            Text(step.number)
                                .font(.system(size: 11,
                                              weight: .bold,
                                              design: .monospaced))
                                .foregroundStyle(.white.opacity(0.85))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Color.white.opacity(0.16),
                                            in: Capsule())
                            Text(step.title)
                                .font(DesignTokens.headingFont(17))
                                .foregroundStyle(.white)
                        }
                        Text(stepSummary(step))
                            .font(.system(size: 12))
                            .foregroundStyle(.white.opacity(0.72))
                            .lineLimit(1)
                    }
                    Spacer()
                    Image(systemName: "chevron.down")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.white.opacity(0.85))
                        .frame(width: 28, height: 28)
                        .background(Color.white.opacity(0.14),
                                    in: Circle())
                        .rotationEffect(.degrees(isOpen ? 180 : 0))
                }
                .padding(.horizontal, 18)
                .frame(height: isCompactHeight ? 60 : 74)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressScaleButtonStyle())
            .accessibilityLabel("\(step.title)步骤")
            .accessibilityAddTraits(isOpen ? .isSelected : [])

            if isOpen {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Spacer()
                        Button {
                            helpStep = step
                        } label: {
                            Image(systemName: "info.circle")
                                .font(.system(size: 15))
                                .foregroundStyle(.white.opacity(0.7))
                                .frame(width: 30, height: 24)
                                .contentShape(Rectangle())
                                // 视觉 30×24，命中扩到 44×44
                                .expandedTouchTarget(
                                    horizontal: 7, vertical: 10)
                        }
                        .buttonStyle(PressScaleButtonStyle())
                        .accessibilityLabel("\(step.title)说明")
                    }
                    .padding(.bottom, 0)
                    stepContent(step)
                }
                .padding(.horizontal, 18)
                .padding(.bottom, isCompactHeight ? 18 : 46)
                .transition(.opacity.combined(
                    with: .offset(y: 14)))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            // 卡两态恒深色：白字保留。顶部加 30% 黑罩
            // （渐变至底部 16%）：最浅琥珀卡顶白 62%
            // 次级字由 3.3:1 提到 4.75:1，标题 >7:1；
            // 罩更重会把彩卡压成近黑，故不用 54%。
            RoundedRectangle(cornerRadius: DesignTokens.cardRadius,
                             style: .continuous)
                .fill(LinearGradient(colors: cardColors(step),
                                     startPoint: .topLeading,
                                     endPoint: .bottomTrailing))
                .overlay(RoundedRectangle(
                    cornerRadius: DesignTokens.cardRadius,
                    style: .continuous)
                    .fill(LinearGradient(
                        colors: [.black.opacity(0.38),
                                 .black.opacity(0.24)],
                        startPoint: .top,
                        endPoint: .bottom)))
                .overlay {
                    // 工坊卡底部渐变模糊融进全局环境色
                    GradientBlurMelt(
                        melt: ambient.effectivePalette
                            .cardBottomMeltColor,
                        glow: ambient.effectivePalette
                            .ambientGlowColor,
                        start: 0.6, strength: 0.4)
                        .clipShape(RoundedRectangle(
                            cornerRadius:
                                DesignTokens.cardRadius,
                            style: .continuous))
                }
                .overlay(RoundedRectangle(
                    cornerRadius: DesignTokens.cardRadius,
                    style: .continuous)
                    .stroke(isOpen
                            ? Color.white.opacity(0.22)
                            : DesignTokens.glassStroke,
                            lineWidth: DesignTokens.glassStrokeWidth))
                .shadow(color: .black.opacity(
                            colorScheme == .dark ? 0.32 : 0.20),
                        radius: 26, y: 14)
        }
    }

    /// 卡色跟主题：浅色模式降饱和转深灰调，不与浅底
    /// 割裂；两态恒深面保白字对比（罩后次级字 ≥4.5:1）。
    private func cardColors(_ step: UI2WorkshopStep) -> [Color] {
        guard colorScheme == .light else { return step.colors }
        let muted: [UI2WorkshopStep: (UInt32, UInt32)] = [
            .song: (0x5C2A30, 0x2E1518),
            .syntax: (0x5C4620, 0x2E2110),
            .voices: (0x24403E, 0x122120),
            .layout: (0x2A3448, 0x151B28),
            .simulator: (0x38304C, 0x1C1828),
            .export: (0x24402E, 0x122118),
        ]
        let pair = muted[step] ?? (0x333333, 0x1A1A1A)
        return [DesignTokens.themed(hex: pair.0),
                DesignTokens.themed(hex: pair.1)]
    }

    private func stepSummary(_ step: UI2WorkshopStep) -> String {
        switch step {
        case .song:
            return effectiveTrack.map {
                library.displayTitle(for: $0)
            } ?? (library.isLoading
                  ? "正在加载曲库…"
                  : "曲库是空的，先导入 MIDI")
        case .syntax:
            return session.commandStyle.label
        case .voices:
            if let song = session.song {
                return "\(song.channels.count) 个声部"
                    + (session.layerEnabled ? " · 叠加开" : "")
                    + (mixerApplies ? " · 混音带入" : "")
            }
            return isParsing ? "解析中…" : "选曲后解析声部"
        case .layout:
            let kind = session.layout.label
            if let estimate = session.estimate {
                return "\(kind) · 占地 \(estimate.sizeX)×"
                    + "\(estimate.sizeZ) · 塔高 \(estimate.sizeY)"
            }
            return "\(kind) · 边长 \(session.side)"
        case .simulator:
            if let preview = session.preview {
                return "塔 \(preview.sizeX)×\(preview.sizeZ) · "
                    + "\(preview.blocks.count.formatted()) 块，与导出一一对应"
            }
            return "选曲解析后生成塔形"
        case .export:
            if session.isExporting {
                return "导出中 \(Int(session.exportProgress * 100))%"
            }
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

    /// 曲目色块（按 id 确定性取色，不冒充封面图）
    private func trackBadge(_ track: CoreTrack) -> some View {
        let palette: [Color] = [
            DesignTokens.themed(hex: 0x7A1F2B),
            DesignTokens.themed(hex: 0x8A5A14),
            DesignTokens.themed(hex: 0x0E4D4A),
            DesignTokens.themed(hex: 0x1D3A7A),
            DesignTokens.themed(hex: 0x3D2A6B),
            DesignTokens.themed(hex: 0x14532D),
        ]
        let seed = track.id.unicodeScalars
            .reduce(0) { $0 + Int($1.value) }
        return RoundedRectangle(cornerRadius: DesignTokens.smallCardRadius, style: .continuous)
            .fill(palette[seed % palette.count])
            .overlay(
                Image(systemName: "music.note")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.9)))
            .frame(width: 44, height: 44)
    }

    /// 选曲列表封顶：全库数百首全量建行展开即卡；
    /// 已选曲恒在列，其余取前 80（跟随当前播放
    /// 不受限，曲库页选播后再回来跟随即可）。
    private var songListTracks: [CoreTrack] {
        var list = Array(library.tracks.prefix(80))
        if !selectedTrackID.isEmpty,
           !list.contains(where: { $0.id == selectedTrackID }),
           let selected = library.track(id: selectedTrackID) {
            list.insert(selected, at: 0)
        }
        return list
    }

    private var songContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            if library.tracks.isEmpty {
                Text(library.isLoading
                     ? "正在加载曲库…"
                     : "曲库是空的。用左下角 + 导入 MIDI 后回来选曲。")
                    .font(.system(size: 13))
                    .foregroundStyle(.white.opacity(0.75))
            } else {
                Button {
                    selectedTrackID = ""
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: selectedTrackID.isEmpty
                              ? "checkmark.circle.fill" : "play.circle")
                            .foregroundStyle(.white)
                        Text("跟随当前播放")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.white)
                        Spacer()
                    }
                    .padding(.horizontal, 12)
                    .frame(minHeight: 60)
                    .background(Color.white.opacity(
                        selectedTrackID.isEmpty ? 0.20 : 0.08),
                        in: RoundedRectangle(cornerRadius: DesignTokens.smallCardRadius,
                                             style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressScaleButtonStyle())
                // LazyVStack：80 行只建可见行，
                // 不再展开选曲整表建行卡顿
                LazyVStack(alignment: .leading, spacing: 10) {
                ForEach(songListTracks) { track in
                    Button {
                        selectedTrackID = track.id
                    } label: {
                        HStack(spacing: 10) {
                            trackBadge(track)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(library.displayTitle(for: track))
                                    .font(.system(size: 14,
                                                  weight: .semibold))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                                Text(track.subtitle(displayTitle: library.displayTitle(for: track)))
                                    .truncationMode(.middle)
                                    .font(.system(size: 11))
                                    .foregroundStyle(
                                        .white.opacity(0.6))
                                    .lineLimit(1)
                            }
                            Spacer()
                            if effectiveTrack?.id == track.id {
                                Image(systemName: selectedTrackID.isEmpty
                                      ? "play.fill" : "checkmark")
                                    .font(.system(size: 13, weight: .bold))
                                    .foregroundStyle(.white)
                            }
                        }
                        .padding(8)
                        .background(Color.white.opacity(
                            effectiveTrack?.id == track.id
                                ? 0.16 : 0.05),
                            in: RoundedRectangle(cornerRadius: DesignTokens.smallCardRadius,
                                                 style: .continuous))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PressScaleButtonStyle())
                }
                }
            }
            if library.tracks.count > 80 {
                Text("曲库共 \(library.tracks.count) 首，这里只列前 "
                     + "80 首（已选曲恒在列）；其余先在曲库"
                     + "播放，再用「跟随当前播放」选它。")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.65))
            }
            if isParsing {
                Label("正在解析 MIDI…", systemImage: "hourglass")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.75))
            } else if let parseError {
                Text(parseError)
                    .font(.system(size: 12))
                    .foregroundStyle(DesignTokens.themed(hex: 0xFF9D94))
                Button("重新解析") { loadEffective(force: true) }
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.white)
                    .buttonStyle(PressScaleButtonStyle())
            } else if let song = session.song {
                Text("\(song.channels.count) 个声部 · "
                     + "\(song.notes.count.formatted()) 个音符")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.7))
            }
        }
    }

    // MARK: 02 语法（三档不强制）

    private var syntaxContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(WCCommandStyle.allCases) { style in
                Button {
                    withAnimation(UI2Motion.resolve(
                        reduceMotion: reduceMotion,
                        .snappy(duration: 0.22))) {
                        session.commandStyle = style
                    }
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: session.commandStyle == style
                              ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 18))
                            .foregroundStyle(.white)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(style.label)
                                .font(.system(size: 15, weight: .bold))
                                .foregroundStyle(.white)
                            // SE 窄宽命令样例换行不截断
                            Text(syntaxSnippet(style))
                                .font(.system(size: 11,
                                              design: .monospaced))
                                .foregroundStyle(.white.opacity(0.6))
                                .lineLimit(2)
                                .fixedSize(horizontal: false,
                                           vertical: true)
                        }
                        Spacer()
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.white.opacity(
                        session.commandStyle == style ? 0.22 : 0.08),
                        in: RoundedRectangle(cornerRadius: DesignTokens.smallCardRadius,
                                             style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: DesignTokens.smallCardRadius,
                                              style: .continuous)
                        .stroke(Color.white.opacity(
                            session.commandStyle == style
                                ? 0.5 : 0.14),
                            lineWidth: 0.5))
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressScaleButtonStyle())
                .accessibilityAddTraits(
                    session.commandStyle == style ? .isSelected : [])
            }
            Text(session.commandStyle.detail)
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.72))
        }
    }

    private func syntaxSnippet(_ style: WCCommandStyle) -> String {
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
            if let song = session.song {
                if song.channels.isEmpty {
                    Text("这首曲目没有可显示的声部"
                         + "（无音符通道），换一首再导出。")
                        .font(.system(size: 13))
                        .foregroundStyle(.white.opacity(0.75))
                }
                ForEach(song.channels) { channel in
                    channelRow(channel)
                }
            } else {
                Text(isParsing
                     ? "解析中，完成后逐通道选音色。"
                     : "先在 01 选一首曲目。")
                    .font(.system(size: 13))
                    .foregroundStyle(.white.opacity(0.75))
            }
            Divider().overlay(Color.white.opacity(0.18))
            Stepper("移调 \(session.transpose > 0 ? "+" : "")"
                    + "\(session.transpose) 半音",
                    value: $session.transpose, in: -12...12)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .disabled(mixerApplies)
                .opacity(mixerApplies ? 0.45 : 1)
            Toggle("多音色叠加（非鼓音符再叠一层）",
                   isOn: $session.layerEnabled)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .tint(DesignTokens.accentOnDark)
            // 五 chip 总宽超 SE 卡内宽：横滑不压缩
            ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach([WCSound.harp, .bell, .guitar, .bass, .flute]) {
                    sound in
                    Button {
                        session.layerSound = sound
                    } label: {
                        Text(sound.label)
                            .font(.system(size: 13, weight: .semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .foregroundStyle(
                                session.layerSound == sound
                                    ? .black : .white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(
                                session.layerSound == sound
                                    ? Color.white
                                    : Color.white.opacity(0.14),
                                in: Capsule())
                            .contentShape(Capsule())
                            // 视觉约 34 高，命中扩到 44
                            .expandedTouchTarget(vertical: 5)
                    }
                    .buttonStyle(PressScaleButtonStyle())
                    .disabled(!session.layerEnabled)
                    .opacity(session.layerEnabled ? 1 : 0.45)
                }
            }
            .frame(height: 44)
            }
            Divider().overlay(Color.white.opacity(0.18))
            Toggle("带入混音台设置（静音/独奏/音量/移调）",
                   isOn: Binding(
                    get: { session.applyMixer },
                    set: { on in
                        session.applyMixer = on
                        mixerConfirmedKey = nil
                        if on {
                            if mixerApplies { syncMixerToSession() }
                        } else {
                            restorePreMixer()
                        }
                    }))
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .tint(DesignTokens.accentOnDark)
                .disabled(session.isExporting)
            Text(mixerDetailText)
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.7))
            if mixerApplies, mixerAnomaly {
                Text(mixerWarnText)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(DesignTokens.themed(hex: 0xFF9D94))
            }
        }
    }

    private func channelRow(_ channel: WCChannel) -> some View {
        let muted = session.mutedChannels.contains(channel.channel)
        let volume = session.channelVolumes[channel.channel] ?? 1
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                // 音符数移入通道标签下方固定槽：
                // 不再随音色菜单宽度左右移位/挤压
                VStack(alignment: .leading, spacing: 1) {
                    Text("通道 \(channel.channel + 1)")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text("\(channel.noteCount.formatted()) 音符")
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.6))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                .frame(width: 68, alignment: .leading)
                Menu {
                    ForEach(WCSound.allCases) { sound in
                        Button {
                            session.setSound(
                                sound == channel.defaultSound
                                    ? nil : sound,
                                channel: channel.channel)
                        } label: {
                            if (session.soundOverrides[channel.channel]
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
                        if session.soundOverrides[channel.channel]
                            != nil {
                            Circle().fill(DesignTokens.themed(hex: 0x7EE2A8))
                                .frame(width: 6, height: 6)
                        }
                        Text((session.soundOverrides[channel.channel]
                              ?? channel.defaultSound).label)
                            .font(.system(size: 13,
                                          weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 10))
                            .foregroundStyle(.white.opacity(0.6))
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(Color.white.opacity(0.14),
                                in: Capsule())
                    // 菜单胶囊视觉约 32 高，命中扩到 44
                    .expandedTouchTarget(vertical: 6)
                }
                Spacer()
                Button {
                    session.toggleMute(channel: channel.channel)
                } label: {
                    Image(systemName: muted
                          ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(muted
                                         ? DesignTokens.themed(hex: 0xFF9D94)
                                         : .white)
                        .frame(width: 44, height: 36)
                        .background(Color.white.opacity(0.12),
                                    in: Capsule())
                        .contentShape(Capsule())
                        .expandedTouchTarget(vertical: 4)
                }
                .buttonStyle(PressScaleButtonStyle())
                // 混音带入中静音/音量以混音台为准，手动改
                // 会被下次同步覆盖且与警告口径脱节，禁用
                .disabled(mixerApplies)
                .accessibilityLabel(muted ? "取消静音" : "静音")
            }
            HStack(spacing: 8) {
                Text("音量")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.6))
                Slider(value: Binding(
                    get: { volume },
                    set: {
                        session.setVolume($0,
                                          channel: channel.channel)
                    }), in: 0...1)
                    .tint(DesignTokens.accentOnDark)
                    .controlSize(.small)
                    .disabled(mixerApplies)
                    .accessibilityLabel(
                        "第 \(channel.channel + 1) 通道音量")
                Text("\(Int((volume * 100).rounded()))%")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.75))
                    .frame(width: 42, alignment: .trailing)
            }
        }
        .opacity(muted ? 0.55 : 1)
    }

    private var mixerAnomaly: Bool {
        !player.mutedChannels.isEmpty
            || !player.soloChannels.isEmpty
            || mixerZeroVolumeCount > 0
    }

    private var mixerWarnText: String {
        "⚠ 带入会让导出缺声部：静音 \(player.mutedChannels.count) 轨"
            + " · 独奏 \(player.soloChannels.count) 轨"
            + " · 音量归零 \(mixerZeroVolumeCount) 轨。不要就关掉上方开关。"
    }

    private var mixerDetailText: String {
        if effectiveTrack == nil { return "选曲后可带入混音台设置。" }
        if !sameTrackAsPlaying {
            return "混音台设置属于正在播放的曲目，工坊曲目与播放"
                + "曲目一致时才带入。"
        }
        if !session.applyMixer { return "导出不带混音台设置（原曲全声部）。" }
        var parts: [String] = []
        if !player.mutedChannels.isEmpty {
            parts.append("静音 \(player.mutedChannels.count) 轨")
        }
        if !player.soloChannels.isEmpty {
            parts.append("独奏 \(player.soloChannels.count) 轨")
        }
        if player.transpose != 0 {
            parts.append("移调 \(player.transpose > 0 ? "+" : "")"
                         + "\(player.transpose)")
        }
        return parts.isEmpty
            ? "混音台无调整，导出与原曲一致。"
            : "将带入：" + parts.joined(separator: " · ")
    }

    // MARK: 04 布局

    private var layoutContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                layoutChip(.dense)
                layoutChip(.spiral)
            }
            Text(session.layout == .dense
                 ? "每层填满、层末升格反向，占地小、塔更矮。"
                 : "螺旋上升塔，外观好看；长曲自动放大边长。")
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.7))
            HStack {
                Text(session.autoSide
                     ? "占地边长 自动"
                        + (session.estimate.map {
                            "（当前 \($0.side)×\($0.side)）"
                        } ?? "")
                     : "占地边长 \(session.side)×\(session.side)（手动）")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                Spacer()
                Text("自动")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.7))
                Toggle("自动", isOn: $session.autoSide)
                    .labelsHidden()
                    .tint(DesignTokens.accentOnDark)
            }
            Slider(value: Binding(
                get: { Double(session.side) },
                set: { value in
                    session.side = min(2048, max(8,
                        Int((value / 2).rounded()) * 2))
                }),
                   in: 8...256, step: 2)
                .tint(DesignTokens.accentOnDark)
                .controlSize(.small)
                .disabled(session.autoSide)
                .accessibilityLabel("塔底边长")
                .opacity(session.autoSide ? 0.35 : 1)
            if session.autoSide {
                Text("自动边长中，关掉「自动」才能手动拖。")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.6))
            }
            if let estimate = session.estimate {
                HStack(spacing: 8) {
                    statBox("\(estimate.sizeY) 层", "塔高")
                    statBox("\(estimate.sizeX)×\(estimate.sizeZ)",
                            "占地")
                    statBox("\(estimate.events.formatted())", "音符命令")
                    statBox("\(estimate.blocks.formatted())", "方块总数")
                }
                Text("方块总数 = 音符命令 + 3（启动/停止/复位）。")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.6))
                if let limitError = estimate.limitError {
                    Text("⚠ \(limitError)")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(DesignTokens.themed(hex: 0xFF9D94))
                } else if estimate.towerHeightWarning {
                    Text("⚠ 塔高 \(estimate.sizeY) 层接近上限，"
                         + "进游戏注意建筑高度。")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(DesignTokens.themed(hex: 0xFF9500))
                }
            } else if let previewError = session.previewError {
                Text("估算失败：\(previewError)（不是无命令，"
                     + "换布局/边长重试）")
                    .font(.system(size: 12))
                    .foregroundStyle(DesignTokens.themed(hex: 0xFF9D94))
            } else {
                Text(session.song == nil
                     ? "选曲解析后显示估算" : "估算中…")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.7))
            }
            Divider().overlay(Color.white.opacity(0.18))
            workshopField(
                label: "导出标题",
                placeholder: effectiveTrack.map {
                    library.displayTitle(for: $0)
                } ?? "留空用曲目标题",
                text: $session.title,
                hint: "留空自动用曲目标题",
                focus: .title)
            workshopField(
                label: "结构名（命名空间:名称）",
                placeholder: "mystructure:音乐",
                text: $session.structureName,
                hint: structureNameHint,
                isError: !structureNameValid,
                focus: .structureName)
            Toggle("导出世界时预置隐藏方块到背包",
                   isOn: presetBinding(
                    get: { $0.enabled },
                    set: { preset, value in
                        preset.enabled = value
                    }))
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .tint(DesignTokens.accentOnDark)
            if session.inventoryPreset.enabled {
                blockGrid
                backpackGrid
                HStack(spacing: 10) {
                    Text(session.inventoryPreset.activeItem.map { "\(WCInventoryPreset.label(for: $0.blockId)) 数量 \($0.count)" } ?? "数量")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                    Spacer()
                    countStepper
                }
            }
        }
    }

    /// 结构名校验：空=默认；非空须 命名空间:名称，
    /// 命名空间小写字母/数字/._-，名称可含中文（不含空格与 /）。
    private var structureNameValid: Bool {
        let name = session.structureName
            .trimmingCharacters(in: .whitespaces)
        if name.isEmpty { return true }
        let parts = name.split(separator: ":",
                               omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty,
              !parts[1].isEmpty else { return false }
        let nsOK = parts[0].allSatisfy {
            $0.isLowercase || $0.isNumber
                || "._-".contains($0)
        }
        let nameOK = !parts[1].contains(where: {
            $0.isWhitespace || $0 == "/"
        })
        return nsOK && nameOK
    }
    private var structureNameHint: String {
        structureNameValid
            ? "结构文件里的标识，如 mystructure:音乐"
            : "格式不对：须为 小写命名空间:名称（不含空格或 /），如 mystructure:音乐"
    }

    /// 带标签的圆角输入框（深卡面、白字、内边距齐）。
    private func workshopField(
        label: String, placeholder: String,
        text: Binding<String>, hint: String,
        isError: Bool = false, focus: UI2WorkshopField
    ) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white.opacity(0.8))
            TextField(placeholder, text: text)
                .font(.system(size: 15))
                .foregroundStyle(.white)
                .tint(DesignTokens.accentOnDark)
                .autocorrectionDisabled()
                .focused($focusedField, equals: focus)
                .submitLabel(.done)
                .onSubmit { focusedField = nil }
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
                .background(Color.black.opacity(0.28),
                            in: RoundedRectangle(cornerRadius: DesignTokens.smallCardRadius,
                                                 style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: DesignTokens.smallCardRadius,
                                          style: .continuous)
                    .stroke(isError
                            ? DesignTokens.themed(hex: 0xFF9D94)
                            : Color.white.opacity(0.16),
                            lineWidth: isError ? 1 : 0.5))
            Text(hint)
                .font(.system(size: 11))
                .foregroundStyle(isError
                                 ? DesignTokens.themed(hex: 0xFF9D94)
                                 : .white.opacity(0.6))
        }
    }

    /// 方块可视化网格：图标+名称，选中强调色描边。
    private var blockGrid: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("预置方块（可多选）")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.8))
                Spacer()
                Text("已选 \(session.inventoryPreset.items.count) 种")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.6))
            }
            LazyVGrid(columns: [
                GridItem(.adaptive(minimum: 66, maximum: 96), spacing: 8)
            ], spacing: 8) {
                ForEach(WCInventoryPreset.hiddenBlocks) { block in
                    let selected =
                        session.inventoryPreset.isSelected(block.id)
                    let item = session.inventoryPreset.items
                        .first { $0.blockId == block.id }
                    Button {
                        var preset = session.inventoryPreset
                        preset.toggle(blockId: block.id)
                        session.inventoryPreset = preset.validated()
                    } label: {
                        VStack(spacing: 4) {
                            Image(systemName: blockIcon(block.id))
                                .font(.system(size: 18,
                                              weight: .semibold))
                                .foregroundStyle(selected
                                                 ? .black : .white)
                            Text(block.label)
                                .font(.system(size: 10,
                                              weight: .semibold))
                                .foregroundStyle(selected
                                                 ? .black
                                                 : .white.opacity(0.85))
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                        }
                        .padding(.top, item == nil ? 0 : 10)
                        .frame(maxWidth: .infinity)
                        .frame(height: 66)
                        .overlay(alignment: .topTrailing) {
                            if let item {
                                Text("格\(item.slot)")
                                    .font(.system(size: 9,
                                                  weight: .bold,
                                                  design: .monospaced))
                                    .foregroundStyle(.black)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(DesignTokens.accentOnDark,
                                                in: Capsule())
                                    .padding(4)
                            }
                        }
                        .background(selected ? Color.white
                                    : Color.black.opacity(0.28),
                                    in: RoundedRectangle(
                                        cornerRadius: 12,
                                        style: .continuous))
                        .overlay(RoundedRectangle(
                            cornerRadius: 12, style: .continuous)
                            .stroke(selected
                                    ? DesignTokens.accentOnDark
                                    : Color.white.opacity(0.14),
                                    lineWidth: selected ? 1.5 : 0.5))
                        .contentShape(RoundedRectangle(
                            cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(PressScaleButtonStyle())
                    .accessibilityAddTraits(selected
                                           ? .isSelected : [])
                }
            }
        }
    }

    private func blockIcon(_ id: String) -> String {
        switch id {
        case "minecraft:command_block": return "command"
        case "minecraft:chain_command_block": return "link"
        case "minecraft:repeating_command_block":
            return "arrow.triangle.2.circlepath"
        case "minecraft:barrier": return "nosign"
        case "minecraft:light_block": return "lightbulb.fill"
        case "minecraft:structure_void": return "square.dashed"
        case "minecraft:deny": return "xmark.octagon.fill"
        case "minecraft:allow": return "checkmark.seal.fill"
        case "minecraft:border_block": return "square.inset.filled"
        default: return "cube.fill"
        }
    }

    /// 背包 36 格可视化：9 列 × 4 行，底行 0-8 快捷栏，
    /// 点格选中（与游戏背包同排布口径）。
    private var backpackGrid: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(session.inventoryPreset.activeItem.map {
                    "编辑：\(WCInventoryPreset.label(for: $0.blockId))"
                        + " · 格 \($0.slot)"
                } ?? "未选方块")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.8))
                Spacer()
                Text("点空格移动编辑项")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.6))
            }
            LazyVGrid(columns: Array(
                repeating: GridItem(.flexible(), spacing: 5),
                count: 9), spacing: 5) {
                ForEach(Array(9..<36) + Array(0..<9),
                        id: \.self) { slot in
                    let occupant =
                        session.inventoryPreset.item(atSlot: slot)
                    let selected = occupant != nil
                    let isActive = occupant?.blockId
                        == session.inventoryPreset.activeBlockId
                    Button {
                        var preset = session.inventoryPreset
                        preset.tapSlot(slot)
                        session.inventoryPreset = preset.validated()
                    } label: {
                        ZStack {
                            // 背包格约 29pt，圆角 16 近圆；
                            // 指定圆角 8 保方格感
                            RoundedRectangle(cornerRadius: 8,
                                             style: .continuous)
                                .fill(selected ? Color.white
                                      : Color.black.opacity(0.28))
                            if let occupant {
                                Image(systemName: blockIcon(
                                    occupant.blockId))
                                    .font(.system(size: 13,
                                                  weight: .bold))
                                    .foregroundStyle(.black)
                            } else {
                                Text("\(slot)")
                                    .font(.system(size: 9,
                                                  design: .monospaced))
                                    .foregroundStyle(
                                        .white.opacity(0.45))
                            }
                        }
                        .aspectRatio(1, contentMode: .fit)
                        .overlay(RoundedRectangle(
                            cornerRadius: 8, style: .continuous)
                            .stroke(isActive
                                    ? DesignTokens.accentOnDark
                                    : (slot < 9
                                       ? Color.white.opacity(0.4)
                                       : Color.white.opacity(0.14)),
                                    lineWidth: isActive ? 2
                                        : (slot < 9 ? 1 : 0.5)))
                        .contentShape(RoundedRectangle(
                            cornerRadius: 8, style: .continuous))
                    }
                    .buttonStyle(PressScaleButtonStyle())
                    .accessibilityLabel("背包格 \(slot)")
                    .accessibilityAddTraits(selected
                                           ? .isSelected : [])
                }
            }
            Text("底行 0-8 为快捷栏（描边更亮）。")
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.6))
        }
    }

    /// 数量步进：到界禁用变淡，不假装可点。
    private var countStepper: some View {
        let activeCount = session.inventoryPreset.activeItem?.count
        return HStack(spacing: 0) {
            stepperButton("minus", label: "背包数量减少",
                          disabled: activeCount.map { $0 <= 1 } ?? true) {
                var preset = session.inventoryPreset
                preset.setActiveCount(
                    (preset.activeItem?.count ?? 1) - 1)
                session.inventoryPreset = preset.validated()
            }
            Divider().frame(height: 20)
                .overlay(Color.white.opacity(0.2))
            stepperButton("plus", label: "背包数量增加",
                          disabled: activeCount.map { $0 >= 64 } ?? true) {
                var preset = session.inventoryPreset
                preset.setActiveCount(
                    (preset.activeItem?.count ?? 1) + 1)
                session.inventoryPreset = preset.validated()
            }
        }
        .background(Color.black.opacity(0.28), in: Capsule())
        .overlay(Capsule().stroke(Color.white.opacity(0.14),
                                  lineWidth: 0.5))
    }

    private func stepperButton(
        _ icon: String, label: String, disabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 46, height: 34)
                .contentShape(Capsule())
                // 视觉 34 高，命中扩到 44
                .expandedTouchTarget(vertical: 5)
        }
        .buttonStyle(PressScaleButtonStyle())
        .disabled(disabled)
        .opacity(disabled ? 0.3 : 1)
        .accessibilityLabel(label)
    }

    /// 背包预置绑定：改任一字段都整份写回 session，
    /// 触发估算/预览刷新（直接改字段不触发 didSet）。
    private func presetBinding<T>(
        get: @escaping (WCInventoryPreset) -> T,
        set: @escaping (inout WCInventoryPreset, T) -> Void
    ) -> Binding<T> {
        Binding(
            get: { get(session.inventoryPreset) },
            set: { value in
                var preset = session.inventoryPreset
                set(&preset, value)
                session.inventoryPreset = preset.validated()
            })
    }

    private func layoutChip(_ kind: WCLayout) -> some View {
        let selected = session.layout == kind
        return Button {
            withAnimation(UI2Motion.resolve(
                reduceMotion: reduceMotion,
                .snappy(duration: 0.22))) {
                session.layout = kind
            }
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                layoutDiagram(kind)
                    .frame(height: 54)
                HStack(spacing: 6) {
                    Text(kind.label)
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(selected ? .black : .white)
                    Spacer()
                    if selected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 15))
                            .foregroundStyle(.black)
                    }
                }
                Text(kind == .dense
                     ? "逐层填满 · 占地小"
                     : "螺旋上升 · 外观好看")
                    .font(.system(size: 11))
                    .foregroundStyle(selected
                                     ? Color.black.opacity(0.6)
                                     : .white.opacity(0.65))
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? Color.white
                        : Color.white.opacity(0.12),
                        in: RoundedRectangle(cornerRadius: DesignTokens.smallCardRadius,
                                             style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: DesignTokens.smallCardRadius,
                                      style: .continuous)
                .stroke(Color.white.opacity(selected ? 0 : 0.16),
                        lineWidth: 0.5))
            .contentShape(RoundedRectangle(cornerRadius: DesignTokens.smallCardRadius,
                                           style: .continuous))
        }
        .buttonStyle(PressScaleButtonStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// 布局示意：dense 满铺网格 / spiral 螺旋点阵，
    /// 颜色随选中态反转保对比。
    private func layoutDiagram(_ kind: WCLayout) -> some View {
        let selected = session.layout == kind
        let ink = selected ? Color.black : Color.white
        return Canvas { ctx, size in
            if kind == .dense {
                let cols = 8, rows = 4
                let cw = size.width / CGFloat(cols)
                let ch = size.height / CGFloat(rows)
                for r in 0..<rows {
                    for c in 0..<cols {
                        let rect = CGRect(
                            x: CGFloat(c) * cw + 1.5,
                            y: CGFloat(r) * ch + 1.5,
                            width: cw - 3, height: ch - 3)
                        ctx.fill(Path(roundedRect: rect,
                                      cornerRadius: 3),
                                 with: .color(ink.opacity(
                                    0.25 + 0.55 * Double(r)
                                        / Double(rows))))
                    }
                }
            } else {
                let cx = size.width / 2, cy = size.height / 2
                for i in 0..<42 {
                    let t = Double(i) / 41
                    let ang = t * .pi * 5
                    let rad = 4 + t * min(cx, cy) * 0.92
                    let x = cx + CGFloat(cos(ang)) * rad
                    let y = cy + CGFloat(sin(ang)) * rad * 0.72
                    let d: CGFloat = 3 + CGFloat(t) * 5
                    ctx.fill(Path(ellipseIn: CGRect(
                        x: x - d / 2, y: y - d / 2,
                        width: d, height: d)),
                             with: .color(ink.opacity(0.3 + 0.6 * t)))
                }
            }
        }
        .accessibilityHidden(true)
    }

    private func statBox(_ value: String, _ label: String) -> some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.system(size: 15, weight: .bold,
                              design: .monospaced))
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(label)
                .font(.system(size: 10))
                .foregroundStyle(.white.opacity(0.55))
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 9)
        .background(Color.black.opacity(0.28),
                    in: RoundedRectangle(cornerRadius: DesignTokens.smallCardRadius,
                                         style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: DesignTokens.smallCardRadius,
                                  style: .continuous)
            .stroke(Color.white.opacity(0.14), lineWidth: 0.5))
    }

    // MARK: 05 模拟器（等距 + 3D，只渲染表面）

    private var simulatorContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            WorkshopTowerPreview(
                estimate: session.estimate,
                preview: session.preview,
                side: session.preview?.sizeX
                    ?? session.estimate?.sizeX ?? session.side,
                layout: session.layout,
                layerEnabled: session.layerEnabled,
                pal: Palette(isDark: true))
            if !session.commandPreview.isEmpty {
                Text(commandSampleTitle)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.8))
                ForEach(Array(session.commandPreview.enumerated()),
                        id: \.offset) { _, command in
                    Text(command)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.85))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(Color.black.opacity(0.35),
                                    in: RoundedRectangle(cornerRadius: DesignTokens.smallCardRadius,
                                                         style: .continuous))
                }
            }
            Picker("模拟器", selection: $simulatorMode) {
                Text("等距模拟").tag(0)
                Text("3D 模拟").tag(1)
            }
            .pickerStyle(.segmented)
            if simulatorMode == 0 {
                McSimulatorModule(preview: session.preview,
                                  resetKey: resetKey,
                                  pal: Palette(isDark: true),
                                  entranceIndex: 4)
            } else {
                McSimulator3DModule(preview: session.preview,
                                    resetKey: resetKey,
                                    pal: Palette(isDark: true),
                                    entranceIndex: 5)
            }
        }
    }

    private var commandSampleTitle: String {
        let label = session.commandStyle
            .resolve(suggested: .netease).label
        return "命令样例（\(label)）"
    }

    // MARK: 06 导出与注入

    private var exportContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("选一种格式导出，存出成功才记记录。")
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.7))
            // 状态行在导出卡内：失败/拦截/播放指令
            // 不再埋到页面最底部像没反应
            statusLine
            if session.isExporting {
                Text("导出中…")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.white)
                ProgressView(value: session.exportProgress)
                    .tint(.white)
                HStack {
                    Text(session.exportStage)
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.7))
                    Spacer()
                    Text("\(Int(session.exportProgress * 100))%")
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(.white)
                }
                Button(role: .destructive) {
                    session.cancelExport()
                } label: {
                    Label("取消导出", systemImage: "xmark.circle")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(DesignTokens.themed(hex: 0xFF9D94))
                }
                .buttonStyle(PressScaleButtonStyle())
            } else {
                ForEach(visibleExportKinds) { kind in
                    exportButton(kind)
                }
                functionTutorial
                if let receipt = session.lastReceipt {
                    Button {
                        reshare(receipt)
                    } label: {
                        Label("分享刚导出的文件",
                              systemImage: "square.and.arrow.up")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, DesignTokens.margin)
                            .padding(.vertical, 9)
                            .background(Color.white.opacity(0.14),
                                        in: Capsule())
                            .contentShape(Capsule())
                    }
                    .buttonStyle(PressScaleButtonStyle())
                    Text(receipt.fileName)
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.6))
                        .lineLimit(1)
                }
                exportHint
            }
            saveEncryptionSelector
            // MC 存档区在格式下方：存档转函数入口
            WCMcFolderSection(
                outputFocus: $focusedField,
                session: session,
                workshopSongTitle: effectiveTrack.map {
                    library.displayTitle(for: $0)
                })
        }
    }


    /// 函数导入教程：三种选择一步步说清，
    /// 不让人对着格式名猜。
    private var functionTutorial: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("函数导入教程", systemImage: "book")
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(.white)
            Text("方式一 · 函数行为包：点上面「函数行为包"
                 + " .mcpack」导出，把包分享到游戏导入，"
                 + "在世界设置的行为包里启用，进世界输入"
                 + " /function 函数名 播放。")
            Text("方式二 · 选存档注入函数：点「选存档注入"
                 + "函数」，选你的存档文件，生成的副本"
                 + "直接导入游戏，进世界输入 /function "
                 + "函数名 播放，不用再导入行为包。")
            Text("方式三 · 存档转函数：下面 MC 存档区导入"
                 + "带音乐的存档，识别后点「生成行为包"
                 + "文件（不注入存档）」，拿到行为包后"
                 + "同方式一；这一步只是生成文件，"
                 + "还没注入存档。")
            Text("停止播放：/function 函数名_stop。"
                 + "函数名在导出回执里，中文曲名会自动"
                 + "换成安全名，照回执里写的输入。")
        }
        .font(.system(size: 12))
        .foregroundStyle(.white.opacity(0.85))
        .multilineTextAlignment(.leading)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.08),
                    in: RoundedRectangle(
                        cornerRadius: 16, style: .continuous))
    }

    /// 存档加密选择（持久化在 session）：世界 zip /
    /// .mcworld / 注入副本适用；结构文件不含数据库，
    /// 明示不适用。导出中禁用，防中途改口径。
    private var saveEncryptionSelector: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("存档加密")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.white)
                ForEach(WCSaveEncryption.allCases) { choice in
                    let selected = session.saveEncryption == choice
                    Button {
                        session.userSetSaveEncryption(choice)
                    } label: {
                        Label(choice.label,
                              systemImage: choice.icon)
                            .font(.system(size: 12,
                                          weight: .semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .foregroundStyle(selected
                                             ? .black : .white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(
                                selected ? Color.white
                                    : Color.white.opacity(0.14),
                                in: Capsule())
                            .contentShape(Capsule())
                    }
                    .buttonStyle(PressScaleButtonStyle())
                    .accessibilityAddTraits(
                        selected ? .isSelected : [])
                }
                Spacer()
            }
            Text(session.saveEncryption.detail
                 + "注入存档时默认跟随进来状态（加密进来"
                 + "默认加密、明文默认明文），手动改过则按"
                 + "手动选择。结构文件不受此选择影响。")
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.65))
                .multilineTextAlignment(.leading)
        }
        .disabled(session.isExporting)
        .opacity(session.isExporting ? 0.45 : 1)
    }

    /// 全部导出格式直接摆出来给人选，不藏在
    /// 「其他格式」后面（主推排第一）。
    private var visibleExportKinds: [WCExportKind] {
        [primaryExportKind]
            + WCExportKind.allCases.filter {
                $0 != primaryExportKind
            }
    }

    private func exportDisabled(
        _ kind: WCExportKind
    ) -> Bool {
        session.song == nil || isParsing
            || session.estimate == nil
            || (!kind.isFunctionKind
                && session.estimate?.isOverLimit == true)
            || (kind.isFunctionKind
                ? (session.estimate?.functionEvents ?? 0)
                : (session.estimate?.events ?? 0)) == 0
    }

    @ViewBuilder
    private var exportHint: some View {
        if session.song != nil, session.estimate == nil {
            Text("估算中，等估算完成再导出。")
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.7))
        } else if let limitError = session.estimate?.limitError {
            Text(limitError)
                .font(.system(size: 12))
                .foregroundStyle(DesignTokens.themed(hex: 0xFF9D94))
        } else if session.song != nil,
                  let estimate = session.estimate,
                  estimate.events == 0 {
            Text("当前没有可导出的命令：检查声部静音"
                 + "是否把声部全关了。")
                .font(.system(size: 12))
                .foregroundStyle(DesignTokens.themed(hex: 0xFF9D94))
        } else if session.song == nil {
            Text("先在 01 选曲并等解析完成。")
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.7))
        }
    }

    /// 函数类生成预览后缀：音数/时长为函数口径
    /// 实际生成值（折叠合并/摊开后），与回执
    /// 生成报告一致，不拿塔估算冒充。
    private func functionPreviewSuffix(
        _ kind: WCExportKind
    ) -> String {
        guard kind.isFunctionKind,
              let estimate = session.estimate
        else { return "" }
        return "将生成 \(estimate.functionEvents.formatted()) 音 · "
            + "时长 \(estimate.functionDurationTicks.formatted()) tick。"
    }

    private func exportButton(_ kind: WCExportKind) -> some View {
        let primary = kind == primaryExportKind
        return Button {
            startExport(kind)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: kind.icon)
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(primary ? .black : .white)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 7) {
                        Text(kind.label)
                            .font(.system(size: 15, weight: .bold))
                        if primary {
                            Text("主推")
                                .font(.system(size: 10,
                                              weight: .bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(
                                    DesignTokens.accentOnDark,
                                    in: Capsule())
                        }
                    }
                        .foregroundStyle(primary ? .black : .white)
                        .multilineTextAlignment(.leading)
                    Text(kind.detail(style: session.commandStyle)
                        + functionPreviewSuffix(kind))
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
                        in: RoundedRectangle(cornerRadius: DesignTokens.smallCardRadius,
                                             style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleButtonStyle())
        .disabled(exportDisabled(kind))
        .opacity(exportDisabled(kind) ? 0.45 : 1)
    }

    /// 导出落点：唯一子目录 + 真文件名，分享面板里
    /// 看到的就是回执文件名，同名重复导出不互相覆盖。
    private func exportDestination(fileName: String) -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("WorkshopExports",
                                    isDirectory: true)
            .appendingPathComponent(UUID().uuidString,
                                    isDirectory: true)
        try? FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent(fileName)
    }

    private func startExport(_ kind: WCExportKind) {
        if session.applyMixer, sameTrackAsPlaying,
           player.isPreparing {
            session.setStatus(
                "正在解析播放曲目，等混音台同步完成再导出。",
                .warning)
            return
        }
        // 警告再点继续：语法不匹配先拦（注入在选文件前
        // 拦，免选完才警告重选），混音台缺声部再拦；
        // session.export/inject 内同指纹复核后放行。
        if session.interceptSyntaxWarning(kind: kind) { return }
        if interceptMixerExport(kind: kind) { return }
        if kind == .injectSave
            || kind == .injectFunctionSave {
            startInject(kind)
            return
        }
        let syntax = session.commandStyle
            .resolve(suggested: kind.suggestedSyntax)
        let base = WCEngine.sanitizeFileBase(
            session.title.isEmpty
                ? (session.song?.title ?? "音乐") : session.title,
            fallback: "音乐")
        session.export(
            kind: kind,
            destination: exportDestination(
                fileName: kind.fileName(base: base, syntax: syntax)))
    }

    /// 混音台警告拦截：第一次点展示警告，同 kind+同设置
    /// 再点放行，改设置重新警告。
    private func interceptMixerExport(kind: WCExportKind) -> Bool {
        guard mixerApplies, mixerAnomaly else { return false }
        let key = "\(kind.rawValue)|"
            + session.options(for: kind).fingerprint
        guard mixerConfirmedKey != key else { return false }
        mixerConfirmedKey = key
        session.setStatus(
            "警告：混音台带入中（静音 \(player.mutedChannels.count) 轨、"
                + "独奏 \(player.soloChannels.count) 轨、"
                + "音量归零 \(mixerZeroVolumeCount) 轨），"
                + "导出的音乐会缺声部甚至无声。"
                + "再点一次该导出按钮确认，或到 03 关掉带入。",
            .warning)
        return true
    }

    private func startInject(
        _ kind: WCExportKind = .injectSave
    ) {
        guard session.song != nil else {
            session.setStatus("导出失败：先选一首曲目并等解析完成，"
                              + "再注入存档", .error)
            return
        }
        guard !session.isExporting else {
            session.setStatus("正在导出，等当前导出完成后再注入存档",
                              .warning)
            return
        }
        let pickedTrackID = effectiveTrack?.id
        // mcworld 必须用已声明导入类型：filenameExtension
        // 未声明时返回 nil，文件在选择器里灰掉点不了。
        let types = [UTType.zip,
                     UTType(importedAs: "ci.kz.kotiya.mcworld")]
        DocumentPicker.shared.present(
            types: types, allowsMultiple: false
        ) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else {
                    session.setStatus("没有选到存档文件，请重新点注入"
                                      + "存档选择。", .warning)
                    return
                }
                guard effectiveTrack?.id == pickedTrackID,
                      session.song?.id == pickedTrackID else {
                    session.setStatus("选文件期间曲目已变化，注入已"
                                      + "取消，请重新点注入存档。",
                                      .warning)
                    return
                }
                // DocumentPicker asCopy 已给沙盒副本。
                // 先 probe 探测进来加密状态回填默认选择
                // （用户手动改过则不覆盖），再注入；
                // 扩展名保持进来口径（.mcworld 进出同名）。
                session.setStatus("正在识别存档加密状态…",
                                  .info)
                let pickedURL = url
                Task.detached(priority: .userInitiated) {
                    let result = Result {
                        try WCInjector.probe(saveURL: pickedURL)
                    }
                    await MainActor.run {
                        guard effectiveTrack?.id == pickedTrackID,
                              session.song?.id == pickedTrackID
                        else {
                            session.setStatus(
                                "识别期间曲目已变化，注入已取消，"
                                    + "请重新点注入存档。",
                                .warning)
                            return
                        }
                        switch result {
                        case .failure(let error):
                            session.setStatus(
                                "存档识别失败："
                                    + error.localizedDescription,
                                .error)
                        case .success(let probe):
                            let effective = session
                                .applyProbedSaveEncryption(
                                    probe.saveEncryption)
                            session.setStatus(
                                "存档进来是"
                                    + "\(probe.saveEncryption.label)，"
                                    + "注入副本将保持"
                                    + "\(effective.label)"
                                    + (probe.warning.map {
                                        "（\($0)）"
                                    } ?? ""),
                                .info)
                            let syntax = session.commandStyle
                                .resolve(
                                    suggested: kind
                                        .suggestedSyntax)
                            let base = WCEngine
                                .sanitizeFileBase(
                                    pickedURL
                                        .deletingPathExtension()
                                        .lastPathComponent,
                                    fallback: "存档")
                            let ext = pickedURL.pathExtension
                                .lowercased() == "mcworld"
                                ? "mcworld" : "zip"
                            let zipName = kind
                                .fileName(base: base,
                                          syntax: syntax)
                            let fileName = ext == "zip"
                                ? zipName
                                : String(zipName.dropLast(4))
                                    + ".mcworld"
                            session.inject(
                                saveURL: pickedURL,
                                destination: exportDestination(
                                    fileName: fileName),
                                outputExtension: ext,
                                kind: kind)
                        }
                    }
                }
            case .failure(let error):
                if (error as NSError).code != NSUserCancelledError {
                    session.setStatus(
                        "导出失败：\(error.localizedDescription)",
                        .error)
                }
            }
        }
    }

    // MARK: 分享（回执驱动）

    private func presentShare(_ receipt: WCReceipt) {
        shareItem = WCShareItem(url: alignedURL(receipt),
                                receipt: receipt)
    }

    private func reshare(_ receipt: WCReceipt) {
        let url = alignedURL(receipt)
        guard FileManager.default.fileExists(atPath: url.path)
        else {
            session.setStatus("分享失败：缓存文件已清理，请重新导出。",
                              .error)
            return
        }
        shareItem = WCShareItem(url: url, receipt: receipt)
    }

    /// 磁盘文件名对齐回执文件名（注入探测语法与预测
    /// 不一致时），分享出去的名字与记录一致。
    private func alignedURL(_ receipt: WCReceipt) -> URL {
        if receipt.url.lastPathComponent == receipt.fileName {
            return receipt.url
        }
        let dest = receipt.url.deletingLastPathComponent()
            .appendingPathComponent(receipt.fileName)
        if FileManager.default.fileExists(atPath: dest.path) {
            return dest
        }
        if (try? FileManager.default.moveItem(
            at: receipt.url, to: dest)) != nil {
            return dest
        }
        return receipt.url
    }

    // MARK: 导出记录

    private var recordsList: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("最近 20 条，分享保存成功才记录")
                        .font(.system(size: 12))
                        .foregroundStyle(DesignTokens.inkSecondary)
                    Spacer()
                    if !session.exportRecords.isEmpty {
                        Button("清空") {
                            session.clearExportRecords()
                        }
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(canvasError)
                        .buttonStyle(PressScaleButtonStyle())
                    }
                }
                if session.exportRecords.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "tray")
                            .font(.system(size: 30))
                            .foregroundStyle(DesignTokens.inkTertiary)
                        Text("还没有导出记录")
                            .font(DesignTokens.headingFont(16))
                            .foregroundStyle(DesignTokens.ink)
                        Button {
                            tab = 0
                            stepRaw = UI2WorkshopStep.export.rawValue
                        } label: {
                            Text("去导出一首")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundStyle(DesignTokens.primaryInk)
                                .padding(.horizontal, 20)
                                .padding(.vertical, 11)
                                .background(Capsule()
                                    .fill(DesignTokens.primaryFill))
                                .contentShape(Capsule())
                        }
                        .buttonStyle(PressScaleButtonStyle())
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical,
                             isCompactHeight ? 28 : 60)
                } else if isCompactHeight {
                    // 横屏记录双列，利用宽度少滚动
                    LazyVGrid(columns: [
                        GridItem(.flexible(), spacing: 10),
                        GridItem(.flexible(), spacing: 10),
                    ], spacing: 10) {
                        ForEach(session.exportRecords) { record in
                            recordRow(record)
                                .frame(maxHeight: .infinity,
                                       alignment: .top)
                        }
                    }
                } else {
                    ForEach(session.exportRecords) { record in
                        recordRow(record)
                    }
                }
            }
            .padding(.horizontal, DesignTokens.margin)
            .padding(.top, topOverlayClearance)
            .padding(.bottom, 16)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            Color.clear
                .frame(height: isCompactHeight
                       ? UI2Landscape.dockClearance
                       : DesignTokens.dockClearance)
                .allowsHitTesting(false)
        }
        .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
        .scrollDismissesKeyboard(.interactively)
    }

    /// 导出记录日期随系统区域（旧版写死 zh_CN）；
    /// 非今年带年份，免去年记录与今年混淆。
    private func recordDateText(_ date: Date) -> String {
        let sameYear = Calendar.current.isDate(
            date, equalTo: Date(), toGranularity: .year)
        return sameYear
            ? date.formatted(
                .dateTime.month().day().hour().minute())
            : date.formatted(
                .dateTime.year().month().day()
                    .hour().minute())
    }

    private func recordRow(_ record: WCExportRecord)
        -> some View {
        HStack(spacing: 10) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(canvasSuccess)
            VStack(alignment: .leading, spacing: 1) {
                Text(record.fileName)
                    .font(.system(size: 13,
                                  weight: .semibold))
                    .foregroundStyle(DesignTokens.ink)
                    .lineLimit(2)
                Text(record.kindLabel)
                    .font(.system(size: 11))
                    .foregroundStyle(
                        DesignTokens.inkSecondary)
            }
            Spacer()
            Text(recordDateText(record.date))
                .font(.system(size: 11,
                              design: .monospaced))
                .foregroundStyle(
                    DesignTokens.inkSecondary)
                .fixedSize(horizontal: true, vertical: false)
                .layoutPriority(1)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DesignTokens.card,
                    in: RoundedRectangle(cornerRadius: DesignTokens.smallCardRadius,
                                         style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: DesignTokens.smallCardRadius,
                                  style: .continuous)
            .stroke(DesignTokens.glassStroke,
                    lineWidth:
                        DesignTokens.glassStrokeWidth))
    }

    @ViewBuilder
    private var statusLine: some View {
        if let status = session.status {
            let color: Color = switch session.statusKind {
            case .success: canvasSuccess
            case .warning: canvasWarning
            case .error: canvasError
            case .cancelled, .info: DesignTokens.inkSecondary
            }
            HStack(spacing: 7) {
                Circle().fill(color).frame(width: 7, height: 7)
                Text(status)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(color)
                Spacer()
            }
            .padding(14)
            .background(DesignTokens.card,
                        in: RoundedRectangle(cornerRadius: DesignTokens.smallCardRadius,
                                             style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: DesignTokens.smallCardRadius,
                                      style: .continuous)
                .stroke(DesignTokens.glassStroke,
                        lineWidth: DesignTokens.glassStrokeWidth))
        }
    }

    private func helpSheet(_ step: UI2WorkshopStep) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("\(step.number) · \(step.title)")
                    .font(DesignTokens.titleFont(22))
                    .foregroundStyle(DesignTokens.ink)
                Spacer()
                WhiteCircleButton(systemImage: "checkmark", size: 44) {
                    helpStep = nil
                }
                .accessibilityLabel("关闭说明")
            }
            ScrollView(.vertical, showsIndicators: false) {
                Text(step.help)
                    .font(.system(size: 15))
                    .foregroundStyle(DesignTokens.inkSecondary)
                    .lineSpacing(4)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, DesignTokens.margin)
        .padding(.top, 10)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity,
               alignment: .topLeading)
        .background(DesignTokens.canvas)
        // 横屏 medium 档只剩约 195 高，说明文字
        // 会被截；横屏直接全高
        .presentationDetents(isCompactHeight
                             ? [.large] : [.medium])
    }
}
