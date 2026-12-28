import SwiftUI
// 模块化拆分：自 DAWViews.swift 纯搬移，入口与逻辑不变。

// MARK: - 混音台（通道条：Pan / 垂直推子 / 电平 / M·S + Master）

/// 通道条统一度量：所有通道条与 Master 共用同一套
/// 行高/行距/推子高，尺寸由外部算好后以定宽定高
/// 下发，不再靠 maxHeight:.infinity 在 ScrollView
/// 不定高提案里各自按内容固有高撑——旧版 Master
/// 缺 Timbre/Pan/M·S 三行、推子起点与长度都和
/// 通道条对不齐，Pan 系统 Slider 的固有最小宽
/// 还会把通道条内容顶出定宽框，看起来大小不一。
/// 按条高分四档逐级撤非核心行，核心行（名称 /
/// Pan 滑杆 / M·S / dB / 推子+电平）任何档都保留：
/// - full（≥260）：全行；
/// - compact（188..<260）：撤副标题与 Stereo Out；
/// - short（152..<188）：再撤 Timbre 标签；
/// - mini（<152，下限 132）：再撤 Pan 标签、收紧
///   行距与上下内边距。
/// 每档下限处推子行高仍 ≥46（mini@132 为 51），
/// 不靠推子下限硬撑溢出。Master 在缺行位置留
/// 等高占位槽，撤掉的行不留槽，逐行对齐。
/// 条宽由布局层取整后下发（下限 76、上限竖 132/
/// 横 120），条高同样取整：分屏/旋转动画中尺寸
/// 只按整点跳变，不逐帧以亚像素重排整排通道条；
/// Equatable 供 ChannelStrip 直接比对整套度量。
struct MixerStripMetrics: Equatable {
    let stripWidth: CGFloat
    let stripHeight: CGFloat

    enum Tier { case full, compact, short, mini }
    var tier: Tier {
        switch stripHeight {
        case 260...: return .full
        case 188..<260: return .compact
        case 152..<188: return .short
        default: return .mini
        }
    }
    /// 窄条模式（条宽 <56）：横屏 15 通道一屏看全
    /// 时条宽约 44，副标题/Timbre/Pan 标签/Stereo
    /// 全撤，名称只显通道号，M/S 改窄键（见
    /// ChannelStrip），核心行（号/Pan/M·S/dB/推子
    /// +电平）保留。高度分档 tier 与宽度正交。
    var narrow: Bool { stripWidth < 56 }
    var showSub: Bool { tier == .full && !narrow }
    var showStereo: Bool { tier == .full && !narrow }
    var showTimbre: Bool {
        (tier == .full || tier == .compact) && !narrow
    }
    var showPanLabel: Bool { tier != .mini && !narrow }

    /// 窄条内边距随条宽收：34 宽时左右各 2，
    /// 内宽 30 才放得下推子 20+间距 4+电平 6 与
    /// 双 M/S 各 13，不被下限顶出条外被裁。
    var hPad: CGFloat {
        narrow ? (stripWidth < 40 ? 2 : 4) : 6
    }
    var innerWidth: CGFloat { stripWidth - hPad * 2 }
    /// 上下内边距（左右恒 6，innerWidth 已扣）。
    var vPad: CGFloat { tier == .mini ? 4 : 6 }
    var gap: CGFloat {
        switch tier {
        case .full: return 4
        case .compact, .short: return 3
        case .mini: return 2
        }
    }
    var nameH: CGFloat {
        switch tier {
        case .full: return 17
        case .compact, .short: return 15
        case .mini: return 14
        }
    }
    var subH: CGFloat { showSub ? 13 : 0 }
    var timbreH: CGFloat { showTimbre ? 16 : 0 }
    var panSliderH: CGFloat {
        switch tier {
        case .full: return 20
        case .compact, .short: return 16
        case .mini: return 14
        }
    }
    var panLabelH: CGFloat {
        showPanLabel ? (tier == .full ? 13 : 11) : 0
    }
    var panH: CGFloat {
        panSliderH + (showPanLabel ? 1 + panLabelH : 0)
    }
    /// MSButton 固有高 20，任何档不压。
    var msH: CGFloat { 20 }
    var dbH: CGFloat {
        switch tier {
        case .full: return 13
        case .compact, .short: return 12
        case .mini: return 11
        }
    }
    var stereoH: CGFloat { showStereo ? 13 : 0 }
    /// 推子行高精确 = 条高 − 可见固定行 − 行距 −
    /// 上下内边距，不设下限硬撑：总高恒等于条高，
    /// 矮条不溢出被裁。分档保证下限 132 时仍 ≥46。
    var faderH: CGFloat {
        let rows: [CGFloat] = [4, nameH, subH, timbreH,
                               panH, msH, dbH, stereoH]
            .filter { $0 > 0 }
        let fixed = rows.reduce(0, +)
            + gap * CGFloat(rows.count) // 含推子行共 rows+1 行
            + vPad * 2
        return stripHeight - fixed
    }
    var faderW: CGFloat {
        // 推子吃满：全档内宽扣电平表与间距 4 后
        // 全给推子（旧版只占内宽 55% 且封顶 130，
        // 宽条两侧大片空白、命中面也小）；下限 14
        // 只防极窄时负宽，不把整行顶出条宽被裁。
        // 例：条宽 44→内宽 36→推子 26；34→30→20；
        // 132→120→98（电平 18）。
        return max(14, innerWidth - meterW - 4)
    }
    var meterW: CGFloat {
        if narrow { return 6 }
        return stripWidth >= 160 ? 26
            : (stripWidth >= 120 ? 18 : 14)
    }
}

struct MixerView: View {
    var embedded = false
    @EnvironmentObject private var engine: CorePlayer
    @ObservedObject private var selection = CoreChannelSelection.shared
    @Environment(\.colorScheme) private var scheme
    /// 拖动预览值：松手才提交 CorePlayer（真实乐器模式
    /// 每次提交都会重建播放，拖动中不逐帧提交）。
    @State private var previewVolumes: [Int: Float] = [:]
    @State private var previewPans: [Int: Float] = [:]
    @State private var previewMaster: Float?

    var body: some View {
        let pal = Palette(isDark: scheme == .dark)
        if let parsed = engine.parsed {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    if embedded {
                        Text("\(parsed.channels.count) 通道")
                            .scaledFont(size: 11, weight: .medium, relativeTo: .caption)
                            .foregroundStyle(pal.secondary)
                            .lineLimit(1)
                            .fixedSize()
                    } else {
                        ModuleHeader(number: "01", title: "混音台",
                                     pal: pal) {
                            Text("\(parsed.channels.count) 通道")
                                .scaledFont(size: 10, design: .monospaced, relativeTo: .caption)
                                .foregroundStyle(pal.faint)
                        }
                        .fixedSize()
                    }
                    Spacer()
                    Button {
                        engine.clearMuteSolo()
                        saveMixerSettings()
                    } label: {
                        Label("清除 M/S", systemImage: "speaker.slash")
                    }
                    .buttonStyle(ChipButtonStyle(pal: pal))
                }
                .padding(.horizontal, DesignTokens.dawMargin)
                .frame(minHeight: embedded ? 30 : 36)
                if parsed.channels.isEmpty {
                    Text("这首曲目没有音符通道，换一首播放。")
                        .scaledFont(size: 13, relativeTo: .subheadline)
                        .foregroundStyle(pal.secondary)
                        .frame(maxWidth: .infinity,
                               alignment: .leading)
                        .padding(.horizontal,
                                 DesignTokens.dawMargin)
                        .padding(.vertical, 10)
                }
                GeometryReader { geo in
                // Master 固定右侧常驻、通道区独立横滚：
                // 多通道时不用滚到最末尾才够得着主输出。
                // 条宽上限收紧（竖 132/横 120，少通道不再
                // 撑成大宽条）、下限 76（多通道一屏多露
                // 通道）；少通道条宽拉满到上限后在通道区
                // 内居中，不贴左。条高吃满可用高，下限
                // 132（mini 档完整不裁，geo 更矮时整排
                // 纵滚够得着）；上限按朝向/通道数收：横屏
                // 360、少通道竖 420/横 300 防撑出空白大条，
                // 竖屏多通道保留 600。条宽/高均向下取整，
                // 旋转/分屏动画中不逐帧亚像素重排。
                let channelCount = parsed.channels.count
                let landscape = geo.size.width > geo.size.height
                let widthCap: CGFloat = channelCount <= 2 ? (landscape ? 170 : 210) : (landscape ? 120 : 132)
                // 总宽 = (通道+Master) 条宽 + 通道间距
                // (n-1)*6 + 分隔区 13（6+分隔线 1+6）
                // + 左右边距 32（DAW 边距 16，与顶栏
                // dawMargin 同口径），反解填满条宽：
                // (n+1)*条宽 + n*6 + 39 = 总宽。
                let fitWidth = (geo.size.width - 39
                    - CGFloat(channelCount) * 6)
                    / CGFloat(channelCount + 1)
                let fewChannels = fitWidth >= widthCap
                    || channelCount <= 2
                let heightCap: CGFloat = landscape
                    ? (fewChannels ? 420 : 360)
                    : (fewChannels ? 720 : 600)
                // kotiya 拍板横屏 15 通道一屏看全：
                // fitWidth ≥34 时条宽就按 fitWidth
                // 自适应收窄（进窄条模式），全部通道
                // +Master 一屏排满不靠横滚。阈值 38→34
                // 是为边距统一 16 后仍一屏：15 通道
                // 需面板宽 ≥39+90+16*34=673（旧边距 4
                // +阈值 38 需 723，边距改大反而更早
                // 一屏）。例面板 812：fit=(812-39-90)
                // /16=42.7→条宽 42 全露；700→35.7→35
                // 全露。fitWidth <34（竖屏多通道/SE
                // 横屏 627：fit=31.1）条宽守 76 下限
                // 横滚，不把推子/M·S 压到点不着；
                // 34 宽窄条靠内边距 2+命中扩张保操作。
                let stripWidth = (fitWidth >= 34
                    ? min(widthCap, fitWidth)
                    : max(76, fitWidth)).rounded(.down)
                let stripHeight = min(heightCap,
                                      max(132, geo.size.height - 8))
                    .rounded(.down)
                let metrics = MixerStripMetrics(
                    stripWidth: stripWidth,
                    stripHeight: stripHeight)
                // 通道区视口 = 总宽扣左右边距 32、
                // 分隔区 13 与 Master 条宽，与下方
                // 布局逐项一致（32+13=45）。
                let channelViewportW = max(
                    0, geo.size.width - 45 - stripWidth)
                let channelContentW = CGFloat(channelCount)
                    * stripWidth
                    + CGFloat(max(0, channelCount - 1)) * 6
                let channelFits = channelContentW
                    <= channelViewportW + 0.5
                let contentH = stripHeight + 8
                let fitsH = contentH <= geo.size.height + 0.5
                // 外层只管纵向（矮高 mini 溢出时纵滚，
                // 放得下禁滚）；通道横滚在内层独立开关，
                // 其 scrollDisabled 就近覆盖外层环境值。
                // 两轴各管一向，不与推子/Pan 抢拖动；
                // 通道全放得下时横滚禁用，拖动实时跟手。
                ScrollView(.vertical, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 6) {
                        ScrollView(.horizontal,
                                   showsIndicators: false) {
                            HStack(alignment: .top, spacing: 6) {
                                ForEach(Array(parsed.channels.enumerated()),
                                        id: \.element.channel) { index, info in
                                    ChannelStrip(
                                        info: info,
                                        volume: previewVolumes[info.channel]
                                                ?? engine.channelVolume(info.channel),
                                        pan: previewPans[info.channel]
                                                ?? engine.channelPan(info.channel),
                                        muted: engine.mutedChannels.contains(info.channel),
                                        solo: engine.soloChannels.contains(info.channel),
                                        dimmed: coreEffectiveMuted(engine).contains(info.channel),
                                        selected: selection.effectiveChannel(in: parsed) == info.channel,
                                        timbreLabel: coreGlobalTimbreLabel(engine),
                                        timbreAssigned: false,
                                        pal: pal, metrics: metrics,
                                        onSelect: { selection.channel = info.channel },
                                        onMute: {
                                            engine.toggleMute(info.channel)
                                            saveMixerSettings()
                                        },
                                        onSolo: {
                                            engine.toggleSolo(info.channel)
                                            saveMixerSettings()
                                        },
                                        onVolume: { value, commit in
                                            if commit {
                                                previewVolumes[info.channel] = nil
                                                // 值未变（点按选通道）只清
                                                // 预览，不重建真实乐器播放
                                                if abs(value - engine
                                                    .channelVolume(info.channel))
                                                    > 0.001 {
                                                    engine.setChannelVolume(
                                                        info.channel, value)
                                                }
                                                saveMixerSettings()
                                            } else {
                                                previewVolumes[info.channel] = value
                                                // P9 推子实时生效：拖动中
                                                // 即提交引擎（applyChannelGain
                                                // 即时改增益，SF2 重建由引擎
                                                // 0.3s 防抖合并），不等松手。
                                                // 变化 >0.004 才提交防逐帧刷
                                                // Published。
                                                if abs(value - engine
                                                    .channelVolume(info.channel))
                                                    > 0.004 {
                                                    engine.setChannelVolume(
                                                        info.channel, value)
                                                }
                                            }
                                        },
                                        onPan: { value, commit in
                                            if commit {
                                                previewPans[info.channel] = nil
                                                if abs(value - engine
                                                    .channelPan(info.channel))
                                                    > 0.001 {
                                                    engine.setChannelPan(
                                                        info.channel, value)
                                                }
                                                saveMixerSettings()
                                            } else {
                                                previewPans[info.channel] = value
                                                // P9 Pan 同推子实时生效
                                                if abs(value - engine
                                                    .channelPan(info.channel))
                                                    > 0.008 {
                                                    engine.setChannelPan(
                                                        info.channel, value)
                                                }
                                            }
                                        })
                                    .equatable()
                                    .moduleEntrance(index)
                                }
                            }
                            // 定宽 frame：放得下时通道组在
                            // 视口内居中（少通道填满不贴
                            // 左），溢出时贴左按实际宽横滚。
                            .frame(width: max(channelContentW,
                                              channelViewportW),
                                   height: stripHeight,
                                   alignment: channelFits
                                       ? .center : .leading)
                        }
                        .frame(width: channelViewportW,
                               height: stripHeight)
                        .scrollDisabled(channelFits)
                        Rectangle().fill(pal.border)
                            .frame(width: 1, height: stripHeight)
                        masterStrip(pal: pal, metrics: metrics)
                            .moduleEntrance(0)
                    }
                    // 左右 DAW 边距 16 与顶栏对齐；
                    // 上下留 4 保条高（stripHeight
                    // 按 geo-8 算，与此处同步）。
                    .padding(.horizontal,
                             DesignTokens.dawMargin)
                    .padding(.vertical, 4)
                    // 定尺寸 frame：纵向放得下居中（矮条
                    // 不贴顶），溢出贴顶纵滚、被裁部分
                    // 够得着；横向贴右保 Master 常驻可见。
                    .frame(width: geo.size.width,
                           height: max(contentH, geo.size.height),
                           alignment: Alignment(
                               horizontal: .trailing,
                               vertical: fitsH ? .center : .top))
                }
                .scrollDisabled(fitsH)
                }
            }
            // P9：打开混音台/换曲时按曲恢复通道设置
            .task(id: engine.currentTrack?.id) {
                restoreMixerSettings()
            }
        } else {
            EmptySongView()
        }
    }

    // MARK: P9 通道设置按曲保存/恢复

    /// 按曲存档（UserDefaults JSON，键含曲目 id）：
    /// 音量/Pan/Mute/Solo。引擎 load 时重置通道态
    /// 且 CorePlayer 不在本批文件内，故在混音台层
    /// 提交时存、打开/换曲时恢复（力所能及：没打开
    /// 过混音台的曲目播放中不自动恢复，打开即恢复）。
    private struct MixerTrackSettings: Codable {
        var volumes: [String: Float] = [:]
        var pans: [String: Float] = [:]
        var muted: [Int] = []
        var solo: [Int] = []
    }

    private func mixerSettingsKey(_ trackID: String) -> String {
        "mixerPerTrackV1.\(trackID)"
    }

    private func saveMixerSettings() {
        guard let trackID = engine.currentTrack?.id else {
            return
        }
        let settings = MixerTrackSettings(
            volumes: Dictionary(uniqueKeysWithValues:
                engine.channelVolumes.map {
                    (String($0.key), $0.value)
                }),
            pans: Dictionary(uniqueKeysWithValues:
                engine.channelPans.map {
                    (String($0.key), $0.value)
                }),
            muted: engine.mutedChannels.sorted(),
            solo: engine.soloChannels.sorted())
        if let data = try? JSONEncoder().encode(settings) {
            UserDefaults.standard.set(
                data, forKey: mixerSettingsKey(trackID))
        }
    }

    /// 恢复守卫：仅当引擎通道态仍是 load 后默认态
    /// （音量全 1/Pan 全 0/无 M·S）才恢复——用户已
    /// 在音轨头等别处调整过时不覆盖其新调整；混音台
    /// 重开同曲时状态本就正确也不重复恢复。
    private func restoreMixerSettings() {
        guard let trackID = engine.currentTrack?.id,
              engine.mutedChannels.isEmpty,
              engine.soloChannels.isEmpty,
              engine.channelVolumes.values
                  .allSatisfy({ $0 == 1 }),
              engine.channelPans.values
                  .allSatisfy({ $0 == 0 }),
              let data = UserDefaults.standard.data(
                  forKey: mixerSettingsKey(trackID)),
              let settings = try? JSONDecoder().decode(
                  MixerTrackSettings.self, from: data)
        else { return }
        // 批量落定只重建一次（逐项 setter 时每个
        // Mute/Solo 都触发一次 SF2 立即重建连环卡）
        engine.applyMixerSettings(
            volumes: Dictionary(
                settings.volumes.compactMap { key, value in
                    Int(key).map { ($0, value) }
                }, uniquingKeysWith: { _, last in last }),
            pans: Dictionary(
                settings.pans.compactMap { key, value in
                    Int(key).map { ($0, value) }
                }, uniquingKeysWith: { _, last in last }),
            muted: Set(settings.muted),
            solo: Set(settings.solo))
    }

    /// Master 与通道条同宽同高、逐行等高对齐：
    /// 无 Timbre/Pan/M·S 的位置留等高占位槽，
    /// 推子起点/行程与通道条完全一致。
    private func masterStrip(pal: Palette,
                             metrics: MixerStripMetrics)
        -> some View {
        VStack(spacing: metrics.gap) {
            Capsule().fill(pal.green)
                .frame(width: min(24, metrics.innerWidth),
                       height: 4)
            // 34 极窄条只显「主」，三字必截断
            Text(metrics.stripWidth < 40 ? "主"
                 : metrics.narrow ? "主输出" : "Master")
                .scaledFont(size: 11, weight: .semibold, relativeTo: .caption)
                .foregroundStyle(pal.text).keyText()
                .frame(maxWidth: .infinity,
                       minHeight: metrics.nameH,
                       maxHeight: metrics.nameH)
            if metrics.showSub {
                Text("主输出")
                    .scaledFont(size: 9, relativeTo: .caption)
                    .foregroundStyle(pal.faint)
                    .lineLimit(1).truncationMode(.tail)
                    .frame(maxWidth: .infinity,
                           minHeight: metrics.subH,
                           maxHeight: metrics.subH)
            }
            if metrics.showTimbre {
                placeholderSlot(pal: pal, height: metrics.timbreH)
            }
            VStack(spacing: 1) {
                Capsule().fill(pal.faderTrack)
                    .frame(width: metrics.innerWidth * 0.72,
                           height: 4)
                    .frame(height: metrics.panSliderH)
                if metrics.showPanLabel {
                    Text("声像 —")
                        .scaledFont(size: 9, design: .monospaced, relativeTo: .caption)
                        .foregroundStyle(pal.faint)
                        .lineLimit(1)
                        .frame(height: metrics.panLabelH)
                }
            }
            .frame(width: metrics.innerWidth,
                   height: metrics.panH)
            placeholderSlot(pal: pal, height: metrics.msH)
            Text(dbText(previewMaster ?? engine.masterVolume))
                .scaledFont(size: 9, design: .monospaced, relativeTo: .caption)
                .foregroundStyle(pal.secondary)
                .lineLimit(1)
                .frame(maxWidth: .infinity,
                       minHeight: metrics.dbH,
                       maxHeight: metrics.dbH)
            HStack(alignment: .bottom, spacing: 4) {
                VerticalFader(value: previewMaster ?? engine.masterVolume,
                              pal: pal) { value, commit in
                    if commit {
                        previewMaster = nil
                        if abs(value - engine.masterVolume)
                            > 0.001 {
                            engine.setMasterVolume(value)
                        }
                    } else {
                        previewMaster = value
                        // P9 Master 推子实时生效（阈值
                        // 0.01：masterVolume 变化会写
                        // UserDefaults，限频防刷盘）
                        if abs(value - engine.masterVolume)
                            > 0.01 {
                            engine.setMasterVolume(value)
                        }
                    }
                }
                .frame(width: metrics.faderW,
                       height: metrics.faderH)
                TrackLevelMeterV(channel: nil)
                    .frame(width: metrics.meterW,
                           height: metrics.faderH)
            }
            .frame(width: metrics.innerWidth,
                   height: metrics.faderH)
            if metrics.showStereo {
                Text("立体声")
                    .scaledFont(size: 9, relativeTo: .caption)
                    .foregroundStyle(pal.faint)
                    .lineLimit(1).truncationMode(.tail)
                    .frame(maxWidth: .infinity,
                           minHeight: metrics.stereoH,
                           maxHeight: metrics.stereoH)
            }
        }
        .frame(width: metrics.innerWidth,
               height: metrics.stripHeight - metrics.vPad * 2,
               alignment: .top)
        .padding(.horizontal, metrics.hPad)
        .padding(.vertical, metrics.vPad)
        .frame(width: metrics.stripWidth,
               height: metrics.stripHeight)
        .background(pal.panel)
        .clipShape(RoundedRectangle(cornerRadius: DesignTokens.smallCardRadius))
        .overlay(RoundedRectangle(cornerRadius: DesignTokens.smallCardRadius)
            .stroke(pal.borderStrong))
        .clipped()
    }

    private func placeholderSlot(pal: Palette,
                                 height: CGFloat) -> some View {
        Text("—")
            .scaledFont(size: 9, relativeTo: .caption)
            .foregroundStyle(pal.faint)
            .frame(maxWidth: .infinity,
                   minHeight: height, maxHeight: height)
    }
}

/// 通道条：值不变时 equatable 跳过重绘，电平表子视图独立刷新
struct ChannelStrip: View, Equatable {
    let info: CoreChannelInfo
    let volume: Float
    let pan: Float
    let muted: Bool
    let solo: Bool
    let dimmed: Bool
    let selected: Bool
    let timbreLabel: String
    let timbreAssigned: Bool
    let pal: Palette
    let metrics: MixerStripMetrics
    let onSelect: () -> Void
    let onMute: () -> Void
    let onSolo: () -> Void
    let onVolume: (Float, Bool) -> Void
    let onPan: (Float, Bool) -> Void
    @Environment(\.accessibilityReduceMotion)
    private var reduceMotion

    static func == (lhs: ChannelStrip, rhs: ChannelStrip) -> Bool {
        lhs.info.channel == rhs.info.channel
            && lhs.info.program == rhs.info.program
            // P9：补 noteCount，换曲同通道同音色但
            // 音符数变时副标题不留旧数
            && lhs.info.noteCount == rhs.info.noteCount
            && lhs.volume == rhs.volume && lhs.pan == rhs.pan
            && lhs.muted == rhs.muted && lhs.solo == rhs.solo
            && lhs.dimmed == rhs.dimmed && lhs.selected == rhs.selected
            && lhs.timbreLabel == rhs.timbreLabel
            && lhs.timbreAssigned == rhs.timbreAssigned
            && lhs.pal.isDark == rhs.pal.isDark
            && lhs.metrics == rhs.metrics
    }

    var body: some View {
        let color = Palette.channelColor(info.channel, dark: pal.isDark)
        VStack(spacing: metrics.gap) {
            // 选中与否只换色不换宽，色条不再大小不一
            Capsule().fill(selected ? pal.green : color)
                .frame(width: min(24, metrics.innerWidth),
                       height: 4)
            // 窄条只显通道号（乐器名 36 宽必截成
            // 省略号无信息量），无障碍仍报乐器名
            Text(metrics.narrow
                 ? "\(info.channel + 1)"
                 : coreInstrumentName(info))
                .scaledFont(size: 11, weight: selected ? .semibold : .regular, relativeTo: .caption)
                .foregroundStyle(dimmed ? pal.faint : pal.text)
                .keyText(minScale: 0.75)
                .frame(maxWidth: .infinity,
                       minHeight: metrics.nameH,
                       maxHeight: metrics.nameH)
            if metrics.showSub {
                Text("#\(info.channel + 1) · \(info.noteCount.formatted()) 音")
                    .scaledFont(size: 9, relativeTo: .caption).foregroundStyle(pal.faint)
                    .lineLimit(1).truncationMode(.tail)
                    .minimumScaleFactor(0.75)
                    .frame(maxWidth: .infinity,
                           minHeight: metrics.subH,
                           maxHeight: metrics.subH)
            }
            if metrics.showTimbre {
                TimbreTag(text: timbreLabel, pal: pal,
                          assigned: timbreAssigned)
                    .frame(maxWidth: metrics.innerWidth,
                           minHeight: metrics.timbreH,
                           maxHeight: metrics.timbreH)
            }
            // Pan：自绘滑杆定宽，不再被系统 Slider
            // 固有最小宽顶出条宽；相对拖动无跳变
            VStack(spacing: 1) {
                PanSlider(value: pan, pal: pal, onChange: onPan)
                    .frame(width: metrics.innerWidth,
                           height: metrics.panSliderH)
                if metrics.showPanLabel {
                    Text(panLabel)
                        .scaledFont(size: 9, design: .monospaced, relativeTo: .caption)
                        .foregroundStyle(pal.secondary)
                        .lineLimit(1).truncationMode(.tail)
                        .frame(height: metrics.panLabelH)
                }
            }
            .frame(width: metrics.innerWidth,
                   height: metrics.panH)
            HStack(spacing: 4) {
                if metrics.narrow {
                    // 窄条 M/S 窄键：MSButton 定宽 26×2
                    // 超内宽 36，自绘同色窄键各
                    // (内宽-4)/2 宽、高同 20 对齐行高
                    narrowMSButton(
                        label: "M", active: muted,
                        activeColor: pal.muteRed, action: onMute)
                    narrowMSButton(
                        label: "S", active: solo,
                        activeColor: pal.soloYellow, action: onSolo)
                } else {
                    MSButton(label: "M", active: muted, activeColor: pal.muteRed,
                             pal: pal, action: onMute)
                    MSButton(label: "S", active: solo, activeColor: pal.soloYellow,
                             pal: pal, action: onSolo)
                }
            }
            .frame(maxWidth: .infinity,
                   minHeight: metrics.msH,
                   maxHeight: metrics.msH)
            Text(dbText(volume))
                .scaledFont(size: 9, design: .monospaced, relativeTo: .caption)
                .foregroundStyle(pal.secondary)
                .lineLimit(1)
                .frame(maxWidth: .infinity,
                       minHeight: metrics.dbH,
                       maxHeight: metrics.dbH)
            HStack(alignment: .bottom, spacing: 4) {
                VerticalFader(value: volume, pal: pal, onChange: onVolume)
                    .frame(width: metrics.faderW,
                           height: metrics.faderH)
                TrackLevelMeterV(channel: info.channel)
                    .frame(width: metrics.meterW,
                           height: metrics.faderH)
            }
            .frame(width: metrics.innerWidth,
                   height: metrics.faderH)
            if metrics.showStereo {
                Text("立体声")
                    .scaledFont(size: 9, relativeTo: .caption).foregroundStyle(pal.faint)
                    .lineLimit(1).truncationMode(.tail)
                    .frame(maxWidth: .infinity,
                           minHeight: metrics.stereoH,
                           maxHeight: metrics.stereoH)
            }
        }
        .frame(width: metrics.innerWidth,
               height: metrics.stripHeight - metrics.vPad * 2,
               alignment: .top)
        .padding(.horizontal, metrics.hPad)
        .padding(.vertical, metrics.vPad)
        .frame(width: metrics.stripWidth,
               height: metrics.stripHeight)
        .background(selected ? pal.greenSoft : pal.panel)
        .clipShape(RoundedRectangle(cornerRadius: metrics.narrow ? 8 : 12))
        .overlay(RoundedRectangle(cornerRadius: metrics.narrow ? 8 : 12)
            .stroke(selected ? pal.borderStrong : pal.border,
                    lineWidth: 1))
        .clipped()
        .animation(UI2Motion.resolve(
            reduceMotion: reduceMotion,
            .easeInOut(duration: 0.2)), value: selected)
        .contentShape(Rectangle())
        .onTapGesture { onSelect() }
        .accessibilityAction(named: "选中此通道") {
            onSelect()
        }
    }

    private func narrowMSButton(label: String, active: Bool,
                                activeColor: Color,
                                action: @escaping () -> Void)
        -> some View {
        Button(action: action) {
            Text(label)
                .scaledFont(size: 10, weight: .bold, relativeTo: .caption)
                .foregroundStyle(active
                    ? (label == "M" ? Color.white : pal.text)
                    : pal.secondary)
                // 宽按内宽均分不设 14 下限：34 条
                // 内宽 30 时各 13，下限会顶出条外。
                .frame(width: max(10,
                                  (metrics.innerWidth - 4) / 2),
                       height: 20)
                .liquidGlassButton(
                    in: Capsule(),
                    tint: active
                        ? (label == "M" ? activeColor
                           : pal.greenSoft)
                        : pal.panelAlt)
                .contentShape(Rectangle())
                // 窄键命中扩：横向扩 2（双键间距 4，
                // 各扩 2 恰相接不重叠）、纵向扩 12
                // 达 44 高（同 MSButton 口径；Pan
                // 拖动 highPriority 不被抢）。
                .expandedTouchTarget(horizontal: 2,
                                     vertical: 12)
        }
        .buttonStyle(PressScaleButtonStyle())
        .accessibilityLabel(label == "M" ? "静音" : "独奏")
        .accessibilityValue(active ? "已开启" : "已关闭")
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private var panLabel: String {
        if abs(pan) < 0.03 { return "居中" }
        return pan < 0 ? "左\(Int((-pan * 100).rounded()))" : "右\(Int((pan * 100).rounded()))"
    }
}

/// Pan 滑杆：相对拖动（按下记起点，位移换算值），
/// 按下不跳变、minimumDistance 0 实时跟手指，
/// 拖动全程无动画事务+animation(nil) 禁隐式
/// 动画；highPriority 压过混音台横滚。
/// 松手才 commit（同推子，防真实乐器逐帧重建），
/// 值没变不 commit（点按选通道不误触发重建）。
private struct PanSlider: View {
    let value: Float
    let pal: Palette
    let onChange: (Float, Bool) -> Void
    @State private var dragStart: (value: Float, x: CGFloat)?
    @State private var dragValue: Float?

    var body: some View {
        GeometryReader { geo in
            let shown = dragValue ?? value
            let thumb: CGFloat = min(16, geo.size.height)
            let travel = max(1, geo.size.width - thumb)
            let thumbX = travel * CGFloat((shown + 1) / 2)
            ZStack(alignment: .leading) {
                Capsule().fill(pal.faderTrack)
                    .frame(height: 4)
                    .frame(maxHeight: .infinity)
                // 中央刻度
                Rectangle().fill(pal.borderStrong)
                    .frame(width: 1, height: 8)
                    .offset(x: geo.size.width / 2 - 0.5)
                    .frame(maxHeight: .infinity)
                Circle().fill(pal.faderThumb)
                    .frame(width: thumb, height: thumb)
                    .overlay(Circle().stroke(pal.borderStrong))
                    .offset(x: thumbX)
                    .frame(maxHeight: .infinity)
            }
            .contentShape(Rectangle())
            // 窄条 Pan 行高仅 14~20：命中纵向扩
            // 6 达 26~32（再大盖住 M/S 点按区）、
            // 横向扩 2 吃满条内边距。
            .expandedTouchTarget(horizontal: 2,
                                 vertical: 6)
            // 拖动期间禁隐式动画：拇指位置只跟手指，
            // 不被父级/入场动画事务带出滞后滑动
            .animation(nil, value: shown)
            .accessibilityElement()
            .accessibilityLabel("声像")
            .accessibilityValue(
                abs(shown) < 0.03 ? "中央"
                    : shown < 0 ? "左 \(Int((-shown * 100).rounded()))"
                    : "右 \(Int((shown * 100).rounded()))")
            .accessibilityAdjustableAction { direction in
                let step: Float = direction == .increment
                    ? 0.1 : -0.1
                onChange(min(1, max(-1, value + step)), true)
            }
            .highPriorityGesture(DragGesture(minimumDistance: 0)
                .onChanged { gesture in
                    // 整次更新走无动画事务：预览值/dB/
                    // Pan 标签同步跳变，不吃隐式动画
                    var transaction = Transaction()
                    transaction.animation = nil
                    withTransaction(transaction) {
                        if dragStart == nil {
                            dragStart = (value, gesture.location.x)
                        }
                        guard let start = dragStart else { return }
                        var newValue = start.value
                            + Float((gesture.location.x - start.x)
                                    / travel) * 2
                        // 到端重锚：冲过头再反向拖立即跟手，
                        // 不留钳制死区行程
                        if newValue > 1 {
                            dragStart = (1, gesture.location.x)
                        } else if newValue < -1 {
                            dragStart = (-1, gesture.location.x)
                        }
                        newValue = min(1, max(-1, newValue))
                        // 中央吸附
                        if abs(newValue) < 0.02 { newValue = 0 }
                        dragValue = newValue
                        onChange(newValue, false)
                    }
                }
                .onEnded { _ in
                    var transaction = Transaction()
                    transaction.animation = nil
                    withTransaction(transaction) {
                        // 统一 commit 清预览；值未变时父级
                        // 去重，不触发真实乐器重建
                        if let dragValue {
                            onChange(dragValue, true)
                        }
                        dragStart = nil
                        dragValue = nil
                    }
                })
        }
    }
}

/// 垂直推子：相对拖动（按下记起点值/位置，位移
/// 换算），按下不跳变、minimumDistance 0 实时跟
/// 手指，拖动全程无动画事务+animation(nil) 禁
/// 隐式动画；highPriority 压过混音台
/// 纵/横滚动手势。松手才提交（真实乐器重建一次），
/// 值没变不提交（点按选通道不误触发重建）。
struct VerticalFader: View {
    let value: Float
    let pal: Palette
    let onChange: (Float, Bool) -> Void
    @State private var dragStart: (value: Float, y: CGFloat)?
    @State private var dragValue: Float?

    var body: some View {
        GeometryReader { geo in
            let shown = dragValue ?? value
            let thumbH: CGFloat = 18
            // 窄推子（宽 20）拇指随宽收，不溢出
            // 条外被裁；推子吃满后宽条拇指封顶 44
            let thumbW = max(12, min(44, geo.size.width - 4))
            let travel = max(1, geo.size.height - thumbH)
            let thumbY = travel * CGFloat(1 - shown)
            ZStack(alignment: .top) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(pal.faderTrack)
                    .frame(width: 6)
                    .frame(maxWidth: .infinity)
                if geo.size.width >= 32 {
                    // 0dB 刻度（value=1 顶）与 -∞ 底标
                    VStack {
                        Text("0").scaledFont(size: 9, design: .monospaced, relativeTo: .caption)
                        Spacer()
                        // 音量图标标签：竖滑杆不再悬空无说明（截图问题 4）
                        Image(systemName: "speaker.wave.2")
                            .font(.system(size: 9))
                        Text("-∞").font(.system(size: 9, design: .monospaced))
                    }
                    .foregroundStyle(pal.faint)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                RoundedRectangle(cornerRadius: 4)
                    .fill(pal.faderThumb)
                    .frame(width: thumbW, height: thumbH)
                    .overlay(Rectangle().fill(pal.accent)
                        .frame(width: thumbW, height: 2))
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    .overlay(RoundedRectangle(cornerRadius: 4)
                        .stroke(pal.borderStrong))
                    .offset(y: thumbY)
            }
            .contentShape(Rectangle())
            // 窄推子命中横向扩 3：左侧吃条内边距、
            // 右侧盖间距/电平表边（纯显示无手势），
            // 拖动面达推子宽+6 不抢相邻通道条。
            .expandedTouchTarget(horizontal: 3)
            // 拖动期间禁隐式动画：推子帽只跟手指，
            // 不被父级/入场动画事务带出滞后滑动
            .animation(nil, value: shown)
            .accessibilityElement()
            .accessibilityLabel("音量推子")
            .accessibilityValue(dbText(value))
            .accessibilityAdjustableAction { direction in
                let step: Float = direction == .increment
                    ? 0.05 : -0.05
                onChange(min(1, max(0, value + step)), true)
            }
            // minimumDistance 4：横滚通道条/点按选
            // 通道不被推子 minimumDistance 0 抢走
            // （旧版横滑起手在推子上只改音量不滚动）；
            // 纵拖过 4 才接管，起点按接管位置锚定不跳变。
            // 旧 6pt 死区+恒滞后 6pt，推子起拖不灵敏。
            .highPriorityGesture(DragGesture(minimumDistance: 4)
                .onChanged { gesture in
                    // 整次更新走无动画事务：预览值/dB
                    // 同步跳变，不吃隐式动画
                    var transaction = Transaction()
                    transaction.animation = nil
                    withTransaction(transaction) {
                        if dragStart == nil {
                            dragStart = (value, gesture.location.y)
                        }
                        guard let start = dragStart else { return }
                        var newValue = start.value
                            + Float((start.y - gesture.location.y)
                                    / travel)
                        if newValue > 1 {
                            dragStart = (1, gesture.location.y)
                        } else if newValue < 0 {
                            dragStart = (0, gesture.location.y)
                        }
                        newValue = min(1, max(0, newValue))
                        dragValue = newValue
                        onChange(newValue, false)
                    }
                }
                .onEnded { _ in
                    var transaction = Transaction()
                    transaction.animation = nil
                    withTransaction(transaction) {
                        if let dragValue {
                            onChange(dragValue, true)
                        }
                        dragStart = nil
                        dragValue = nil
                    }
                })
        }
    }
}
