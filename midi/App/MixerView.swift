import SwiftUI
// 模块化拆分：自 DAWViews.swift 纯搬移，入口与逻辑不变。

// MARK: - 混音台（通道条：Pan / 垂直推子 / 电平 / M·S + Master）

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
                // 少通道时通道条拉宽填满整行，不再固定
                // 82 挤左侧、右侧大片空白（真机反馈）；
                // 多通道放不下才横滚，条宽下限 82
                let stripCount = parsed.channels.count + 1
                let fitWidth = (geo.size.width - 8
                    - CGFloat(max(0, stripCount - 1)) * 6)
                    / CGFloat(max(1, stripCount))
                let stripWidth = min(168, max(82, fitWidth))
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
                                pal: pal, stripWidth: stripWidth,
                                onSelect: { selection.channel = info.channel },
                                onMute: { engine.toggleMute(info.channel) },
                                onSolo: { engine.toggleSolo(info.channel) },
                                onVolume: { value, commit in
                                    if commit {
                                        previewVolumes[info.channel] = nil
                                        engine.setChannelVolume(
                                            info.channel, value)
                                    } else {
                                        previewVolumes[info.channel] = value
                                    }
                                },
                                onPan: { value, commit in
                                    if commit {
                                        previewPans[info.channel] = nil
                                        engine.setChannelPan(
                                            info.channel, value)
                                    } else {
                                        previewPans[info.channel] = value
                                    }
                                })
                            .equatable()
                            .moduleEntrance(index)
                        }
                        masterStrip(pal: pal, stripWidth: stripWidth)
                            .moduleEntrance(parsed.channels.count)
                    }
                    .frame(height: max(200, geo.size.height - 8))
                    .padding(4)
                }
                }
            }
        } else {
            EmptySongView()
        }
    }

    private func masterStrip(pal: Palette,
                             stripWidth: CGFloat = 82) -> some View {
        VStack(spacing: 4) {
            Capsule().fill(pal.green).frame(width: 18, height: 4)
            Text("Master")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(pal.text).keyText()
            Text("主输出")
                .font(.system(size: 9)).foregroundStyle(pal.faint)
                .lineLimit(1).truncationMode(.tail)
            Text(dbText(previewMaster ?? engine.masterVolume))
                .font(.system(size: 9, design: .monospaced))
                .foregroundStyle(pal.secondary)
            HStack(alignment: .bottom, spacing: 4) {
                VerticalFader(value: previewMaster ?? engine.masterVolume,
                              pal: pal) { value, commit in
                    if commit {
                        previewMaster = nil
                        engine.setMasterVolume(value)
                    } else {
                        previewMaster = value
                    }
                }
                .frame(width: max(30, min(52, stripWidth - 48)))
                TrackLevelMeterV(channel: nil)
                    .frame(width: stripWidth > 110 ? 18 : 12)
            }
            .frame(maxHeight: .infinity)
            Text("Stereo Out")
                .font(.system(size: 9)).foregroundStyle(pal.faint)
                .lineLimit(1).truncationMode(.tail)
        }
        .padding(6)
        .frame(width: stripWidth)
        .frame(maxHeight: .infinity)
        .background(pal.panel)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(pal.borderStrong))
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
    var stripWidth: CGFloat = 82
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
            && lhs.stripWidth == rhs.stripWidth
    }

    var body: some View {
        let color = Palette.channelColor(info.channel, dark: pal.isDark)
        VStack(spacing: 4) {
            Capsule().fill(selected ? pal.green : color)
                .frame(width: selected ? 18 : nil, height: 4)
                .frame(maxWidth: .infinity)
            Text(coreInstrumentName(info))
                .font(.system(size: 11, weight: selected ? .semibold : .regular))
                .foregroundStyle(dimmed ? pal.faint : pal.text)
                .keyText(minScale: 0.75)
            Text("CH \(info.channel + 1) · \(info.noteCount) 音")
                .font(.system(size: 9)).foregroundStyle(pal.faint)
                .lineLimit(1).truncationMode(.tail)
                .minimumScaleFactor(0.75)
            TimbreTag(text: timbreLabel, pal: pal,
                      assigned: timbreAssigned)
                .frame(maxWidth: stripWidth - 12)
            // Pan
            VStack(spacing: 1) {
                Slider(value: Binding(get: { Double(pan) },
                                      set: { onPan(Float($0), false) }),
                       in: -1...1, onEditingChanged: { editing in
                    if !editing { onPan(pan, true) }
                })
                .controlSize(.mini)
                .tint(pal.controlTint)
                Text(panLabel)
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundStyle(pal.secondary)
                    .lineLimit(1).truncationMode(.tail)
            }
            HStack(spacing: 4) {
                MSButton(label: "M", active: muted, activeColor: pal.muteRed,
                         pal: pal, action: onMute)
                MSButton(label: "S", active: solo, activeColor: pal.soloYellow,
                         pal: pal, action: onSolo)
            }
            Text(dbText(volume))
                .font(.system(size: 9, design: .monospaced))
                .foregroundStyle(pal.secondary)
            HStack(alignment: .bottom, spacing: 4) {
                VerticalFader(value: volume, pal: pal, onChange: onVolume)
                    .frame(width: max(30, min(52, stripWidth - 48)))
                TrackLevelMeterV(channel: info.channel)
                    .frame(width: stripWidth > 110 ? 18 : 12)
            }
            .frame(maxHeight: .infinity)
            Text("Stereo Out")
                .font(.system(size: 9)).foregroundStyle(pal.faint)
                .lineLimit(1).truncationMode(.tail)
        }
        .padding(6)
        .frame(width: stripWidth)
        .frame(maxHeight: .infinity)
        .background(selected ? pal.greenSoft : pal.panel)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14)
            .stroke(selected ? pal.borderStrong : pal.border,
                    lineWidth: 1))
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

/// 垂直推子：拖动改值（commit=false），松手提交（真实乐器重建一次）
struct VerticalFader: View {
    let value: Float
    let pal: Palette
    let onChange: (Float, Bool) -> Void
    @State private var dragValue: Float?

    var body: some View {
        GeometryReader { geo in
            let shown = dragValue ?? value
            let thumbH: CGFloat = 18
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
                    .frame(width: 28, height: thumbH)
                    .overlay(RoundedRectangle(cornerRadius: 8)
                        .stroke(pal.borderStrong))
                    .overlay(Rectangle().fill(pal.accent)
                        .frame(width: 28, height: 2))
                    .offset(y: thumbY)
            }
            .contentShape(Rectangle())
            .accessibilityElement()
            .accessibilityLabel("音量推子")
            .accessibilityValue(dbText(value))
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { gesture in
                    let frac = 1 - (gesture.location.y - thumbH / 2) / travel
                    let newValue = Float(min(1, max(0, frac)))
                    dragValue = newValue
                    onChange(newValue, false)
                }
                .onEnded { _ in
                    if let dragValue { onChange(dragValue, true) }
                    dragValue = nil
                })
        }
    }
}
