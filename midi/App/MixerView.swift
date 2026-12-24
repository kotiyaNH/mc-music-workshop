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
/// 紧凑档（条高 < 260，横屏/分屏小窗）撤副标题
/// 与 Stereo Out 行、收紧行距，推子仍有可用行程；
/// Master 在缺行位置留等高占位槽，逐行对齐。
struct MixerStripMetrics {
    let stripWidth: CGFloat
    let stripHeight: CGFloat

    var compact: Bool { stripHeight < 260 }
    var innerWidth: CGFloat { stripWidth - 12 }
    var gap: CGFloat { compact ? 3 : 4 }
    var nameH: CGFloat { compact ? 15 : 17 }
    var subH: CGFloat { compact ? 0 : 13 }
    var timbreH: CGFloat { 16 }
    var panSliderH: CGFloat { compact ? 16 : 20 }
    var panLabelH: CGFloat { compact ? 11 : 13 }
    var panH: CGFloat { panSliderH + 1 + panLabelH }
    var msH: CGFloat { 20 }
    var dbH: CGFloat { compact ? 12 : 13 }
    var stereoH: CGFloat { compact ? 0 : 13 }
    /// 推子行高 = 条高减全部固定行/行距/内边距，
    /// 每条完全一致；条高下限保证推子行程 ≥ 51。
    var faderH: CGFloat {
        let rows: [CGFloat] = [4, nameH, subH, timbreH,
                               panH, msH, dbH, stereoH]
            .filter { $0 > 0 }
        let fixed = rows.reduce(0, +)
            + gap * CGFloat(rows.count) // 含推子行共 rows+1 行
            + 12 // 上下内边距
        return max(36, stripHeight - fixed)
    }
    var faderW: CGFloat {
        min(84, max(36, innerWidth * 0.45))
    }
    var meterW: CGFloat { stripWidth > 120 ? 18 : 14 }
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
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(pal.secondary)
                            .lineLimit(1)
                            .fixedSize()
                    } else {
                        ModuleHeader(number: "01", title: "混音台",
                                     pal: pal) {
                            Text("\(parsed.channels.count) 通道")
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(pal.faint)
                        }
                        .fixedSize()
                    }
                    Spacer()
                    Button { engine.clearMuteSolo() } label: {
                        Label("清除 M/S", systemImage: "speaker.slash")
                    }
                    .buttonStyle(ChipButtonStyle(pal: pal))
                }
                .padding(.horizontal, Layout.page)
                .frame(minHeight: embedded ? 30 : 36)
                .background(pal.headerBG)
                Divider()
                GeometryReader { geo in
                // 少通道时通道条拉宽填满整行（上限 196，
                // 再宽居中不贴左留大片空白）；多通道放
                // 不下才横滚，条宽下限 88。条高吃满可用
                // 高（下限 176 保证紧凑档推子行程、上限
                // 600 防 iPad 全屏推子过长），所有条同
                // 宽同高定值下发，横竖屏/分屏都对齐。
                let stripCount = parsed.channels.count + 1
                let fitWidth = (geo.size.width - 8
                    - CGFloat(max(0, stripCount - 1)) * 6)
                    / CGFloat(max(1, stripCount))
                let metrics = MixerStripMetrics(
                    stripWidth: min(196, max(88, fitWidth)),
                    stripHeight: min(600,
                                     max(176, geo.size.height - 8)))
                let contentW = CGFloat(stripCount)
                    * metrics.stripWidth
                    + CGFloat(max(0, stripCount - 1)) * 6 + 8
                let contentH = metrics.stripHeight + 8
                let fits = contentW <= geo.size.width + 0.5
                    && contentH <= geo.size.height + 0.5
                ScrollView([.horizontal, .vertical],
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
                                onMute: { engine.toggleMute(info.channel) },
                                onSolo: { engine.toggleSolo(info.channel) },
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
                                    } else {
                                        previewVolumes[info.channel] = value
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
                                    } else {
                                        previewPans[info.channel] = value
                                    }
                                })
                            .equatable()
                            .moduleEntrance(index)
                        }
                        masterStrip(pal: pal, metrics: metrics)
                            .moduleEntrance(parsed.channels.count)
                    }
                    .padding(4)
                    // 内容比视口小（少通道/矮条）时居中，
                    // 不贴左上；比视口大时按实际尺寸滚动
                    .frame(minWidth: geo.size.width,
                           minHeight: geo.size.height,
                           alignment: .center)
                }
                // 全部放得下时禁滚：滚动手势不再和推子/
                // Pan 抢拖动，拖动实时跟手指
                .scrollDisabled(fits)
                }
            }
        } else {
            EmptySongView()
        }
    }

    /// Master 与通道条同宽同高、逐行等高对齐：
    /// 无 Timbre/Pan/M·S 的位置留等高占位槽，
    /// 推子起点/行程与通道条完全一致。
    private func masterStrip(pal: Palette,
                             metrics: MixerStripMetrics)
        -> some View {
        VStack(spacing: metrics.gap) {
            Capsule().fill(pal.green)
                .frame(width: 24, height: 4)
            Text("Master")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(pal.text).keyText()
                .frame(maxWidth: .infinity,
                       minHeight: metrics.nameH,
                       maxHeight: metrics.nameH)
            if !metrics.compact {
                Text("主输出")
                    .font(.system(size: 9))
                    .foregroundStyle(pal.faint)
                    .lineLimit(1).truncationMode(.tail)
                    .frame(maxWidth: .infinity,
                           minHeight: metrics.subH,
                           maxHeight: metrics.subH)
            }
            placeholderSlot(pal: pal, height: metrics.timbreH)
            VStack(spacing: 1) {
                Capsule().fill(pal.faderTrack)
                    .frame(width: metrics.innerWidth * 0.72,
                           height: 4)
                    .frame(height: metrics.panSliderH)
                Text("Pan —")
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundStyle(pal.faint)
                    .lineLimit(1)
                    .frame(height: metrics.panLabelH)
            }
            .frame(width: metrics.innerWidth,
                   height: metrics.panH)
            placeholderSlot(pal: pal, height: metrics.msH)
            Text(dbText(previewMaster ?? engine.masterVolume))
                .font(.system(size: 9, design: .monospaced))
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
            if !metrics.compact {
                Text("Stereo Out")
                    .font(.system(size: 9))
                    .foregroundStyle(pal.faint)
                    .lineLimit(1).truncationMode(.tail)
                    .frame(maxWidth: .infinity,
                           minHeight: metrics.stereoH,
                           maxHeight: metrics.stereoH)
            }
        }
        .frame(width: metrics.innerWidth,
               height: metrics.stripHeight - 12,
               alignment: .top)
        .padding(6)
        .frame(width: metrics.stripWidth,
               height: metrics.stripHeight)
        .background(pal.panel)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14)
            .stroke(pal.borderStrong))
        .clipped()
    }

    private func placeholderSlot(pal: Palette,
                                 height: CGFloat) -> some View {
        Text("—")
            .font(.system(size: 9))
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
            && lhs.volume == rhs.volume && lhs.pan == rhs.pan
            && lhs.muted == rhs.muted && lhs.solo == rhs.solo
            && lhs.dimmed == rhs.dimmed && lhs.selected == rhs.selected
            && lhs.timbreLabel == rhs.timbreLabel
            && lhs.timbreAssigned == rhs.timbreAssigned
            && lhs.pal.isDark == rhs.pal.isDark
            && lhs.metrics.stripWidth == rhs.metrics.stripWidth
            && lhs.metrics.stripHeight == rhs.metrics.stripHeight
    }

    var body: some View {
        let color = Palette.channelColor(info.channel, dark: pal.isDark)
        VStack(spacing: metrics.gap) {
            // 选中与否只换色不换宽，色条不再大小不一
            Capsule().fill(selected ? pal.green : color)
                .frame(width: 24, height: 4)
            Text(coreInstrumentName(info))
                .font(.system(size: 11, weight: selected ? .semibold : .regular))
                .foregroundStyle(dimmed ? pal.faint : pal.text)
                .keyText(minScale: 0.75)
                .frame(maxWidth: .infinity,
                       minHeight: metrics.nameH,
                       maxHeight: metrics.nameH)
            if !metrics.compact {
                Text("CH \(info.channel + 1) · \(info.noteCount) 音")
                    .font(.system(size: 9)).foregroundStyle(pal.faint)
                    .lineLimit(1).truncationMode(.tail)
                    .minimumScaleFactor(0.75)
                    .frame(maxWidth: .infinity,
                           minHeight: metrics.subH,
                           maxHeight: metrics.subH)
            }
            TimbreTag(text: timbreLabel, pal: pal,
                      assigned: timbreAssigned)
                .frame(maxWidth: metrics.innerWidth,
                       minHeight: metrics.timbreH,
                       maxHeight: metrics.timbreH)
            // Pan：自绘滑杆定宽，不再被系统 Slider
            // 固有最小宽顶出条宽；相对拖动无跳变
            VStack(spacing: 1) {
                PanSlider(value: pan, pal: pal, onChange: onPan)
                    .frame(width: metrics.innerWidth,
                           height: metrics.panSliderH)
                Text(panLabel)
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundStyle(pal.secondary)
                    .lineLimit(1).truncationMode(.tail)
                    .frame(height: metrics.panLabelH)
            }
            .frame(width: metrics.innerWidth,
                   height: metrics.panH)
            HStack(spacing: 4) {
                MSButton(label: "M", active: muted, activeColor: pal.muteRed,
                         pal: pal, action: onMute)
                MSButton(label: "S", active: solo, activeColor: pal.soloYellow,
                         pal: pal, action: onSolo)
            }
            .frame(maxWidth: .infinity,
                   minHeight: metrics.msH,
                   maxHeight: metrics.msH)
            Text(dbText(volume))
                .font(.system(size: 9, design: .monospaced))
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
            if !metrics.compact {
                Text("Stereo Out")
                    .font(.system(size: 9)).foregroundStyle(pal.faint)
                    .lineLimit(1).truncationMode(.tail)
                    .frame(maxWidth: .infinity,
                           minHeight: metrics.stereoH,
                           maxHeight: metrics.stereoH)
            }
        }
        .frame(width: metrics.innerWidth,
               height: metrics.stripHeight - 12,
               alignment: .top)
        .padding(6)
        .frame(width: metrics.stripWidth,
               height: metrics.stripHeight)
        .background(selected ? pal.greenSoft : pal.panel)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14)
            .stroke(selected ? pal.borderStrong : pal.border,
                    lineWidth: 1))
        .clipped()
        .animation(UI2Motion.resolve(
            reduceMotion: reduceMotion,
            .easeInOut(duration: 0.2)), value: selected)
        .contentShape(Rectangle())
        .onTapGesture { onSelect() }
    }

    private var panLabel: String {
        if abs(pan) < 0.03 { return "Pan C" }
        return pan < 0 ? "Pan L\(Int(-pan * 100))" : "Pan R\(Int(pan * 100))"
    }
}

/// Pan 滑杆：相对拖动（按下记起点，位移换算值），
/// 按下不跳变、minimumDistance 0 实时跟手指，
/// 更新不包动画；highPriority 压过混音台横滚。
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
            .accessibilityElement()
            .accessibilityLabel("声像 Pan")
            .accessibilityValue(
                abs(shown) < 0.03 ? "中央"
                    : shown < 0 ? "左 \(Int(-shown * 100))"
                    : "右 \(Int(shown * 100))")
            .accessibilityAdjustableAction { direction in
                let step: Float = direction == .increment
                    ? 0.1 : -0.1
                onChange(min(1, max(-1, value + step)), true)
            }
            .highPriorityGesture(DragGesture(minimumDistance: 0)
                .onChanged { gesture in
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
                .onEnded { _ in
                    // 统一 commit 清预览；值未变时父级
                    // 去重，不触发真实乐器重建
                    if let dragValue {
                        onChange(dragValue, true)
                    }
                    dragStart = nil
                    dragValue = nil
                })
        }
    }
}

/// 垂直推子：相对拖动（按下记起点值/位置，位移
/// 换算），按下不跳变、minimumDistance 0 实时跟
/// 手指，更新不包动画；highPriority 压过混音台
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
            let thumbW = max(28, min(44, geo.size.width - 12))
            let travel = max(1, geo.size.height - thumbH)
            let thumbY = travel * CGFloat(1 - shown)
            ZStack(alignment: .top) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(pal.faderTrack)
                    .frame(width: 6)
                    .frame(maxWidth: .infinity)
                // 0dB 刻度（value=1 顶）与 -∞ 底标
                VStack {
                    Text("0").font(.system(size: 9, design: .monospaced))
                    Spacer()
                    // 音量图标标签：竖滑杆不再悬空无说明（截图问题 4）
                    Image(systemName: "speaker.wave.2")
                        .font(.system(size: 9))
                    Text("-∞").font(.system(size: 9, design: .monospaced))
                }
                .foregroundStyle(pal.faint)
                .frame(maxWidth: .infinity, alignment: .leading)
                RoundedRectangle(cornerRadius: 8)
                    .fill(pal.faderThumb)
                    .frame(width: thumbW, height: thumbH)
                    .overlay(RoundedRectangle(cornerRadius: 8)
                        .stroke(pal.borderStrong))
                    .overlay(Rectangle().fill(pal.accent)
                        .frame(width: thumbW, height: 2))
                    .offset(y: thumbY)
            }
            .contentShape(Rectangle())
            .accessibilityElement()
            .accessibilityLabel("音量推子")
            .accessibilityValue(dbText(value))
            .accessibilityAdjustableAction { direction in
                let step: Float = direction == .increment
                    ? 0.05 : -0.05
                onChange(min(1, max(0, value + step)), true)
            }
            .highPriorityGesture(DragGesture(minimumDistance: 0)
                .onChanged { gesture in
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
                .onEnded { _ in
                    if let dragValue {
                        onChange(dragValue, true)
                    }
                    dragStart = nil
                    dragValue = nil
                })
        }
    }
}
