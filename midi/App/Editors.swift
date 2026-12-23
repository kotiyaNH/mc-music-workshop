import SwiftUI
import UIKit

// MARK: - 共用小件

struct EmptySongView: View {
    @EnvironmentObject private var ui: UIState
    @EnvironmentObject private var windows: WindowManager
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let pal = Palette(isDark: scheme == .dark)
        // 主按钮走 Palette 绿胶囊，不用系统蓝 borderedProminent；
        // 内容靠上收紧，不占满整屏居中。
        ModuleCard(number: "01", title: "曲目", pal: pal,
                   entranceIndex: 0) {
        VStack(spacing: 8) {
            Image(systemName: "music.note")
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(pal.accent)
                .frame(width: 44, height: 44)
                .background(pal.accent.opacity(0.14), in: Circle())
            Text("未打开曲目")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(pal.text)
            Text("从曲库选一首，或导入 .mid / .midi 文件")
                .font(.system(size: 11)).foregroundStyle(pal.secondary)
                .multilineTextAlignment(.center)
            ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                Button { windows.openWindow(.library) } label: {
                    Label("打开曲库", systemImage: "folder")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(pal.onAccent)
                        .padding(.horizontal, 14).frame(height: 32)
                        .background(pal.playGreen, in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(PressScaleButtonStyle())
                Button { ui.requestImport(.midi) } label: {
                    Label("导入 MIDI", systemImage: "square.and.arrow.down")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(pal.text)
                        .padding(.horizontal, 14).frame(height: 32)
                        .background(pal.panelAlt, in: Capsule())
                        .overlay(Capsule().stroke(pal.border, lineWidth: 1))
                        .contentShape(Capsule())
                }
                .buttonStyle(PressScaleButtonStyle())
            }
            VStack(spacing: 8) {
                Button { windows.openWindow(.library) } label: {
                    Label("打开曲库", systemImage: "folder")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(pal.onAccent)
                        .padding(.horizontal, 14).frame(minHeight: 32)
                        .background(pal.playGreen, in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(PressScaleButtonStyle())
                Button { ui.requestImport(.midi) } label: {
                    Label("导入 MIDI", systemImage: "square.and.arrow.down")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(pal.text)
                        .padding(.horizontal, 14).frame(minHeight: 32)
                        .background(pal.panelAlt, in: Capsule())
                        .overlay(Capsule().stroke(pal.border, lineWidth: 1))
                        .contentShape(Capsule())
                }
                .buttonStyle(PressScaleButtonStyle())
            }
            }
            .padding(.top, 2)
        }
        .frame(maxWidth: .infinity)
        }
        .frame(maxWidth: 420)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .padding(.top, 28)
        .padding(.horizontal, 16)
    }
}

struct TrackPicker: View {
    @EnvironmentObject private var engine: PlayerEngine
    var body: some View {
        if let parsed = engine.parsed {
            Menu {
                ForEach(parsed.channels) { info in
                    Button {
                        engine.selectedChannel = info.channel
                    } label: {
                        Label("\(info.channel + 1). \(NBInstrument.mappingLabel(for: info))",
                              systemImage: engine.selectedChannel == info.channel
                                ? "checkmark" : "music.note")
                    }
                }
            } label: {
                let current = parsed.channels.first { $0.channel == engine.selectedChannel }
                Label(current.map { "\($0.channel + 1). \($0.instrumentName)" } ?? "轨道",
                      systemImage: "chevron.up.chevron.down")
                    .font(.system(size: 11, weight: .medium))
                    .keyText(minScale: 0.8)
            }
        }
    }
}

/// 视口起点：跟随播放头或手动偏移
func viewportStart(position: Double, duration: Double,
                   visibleSeconds: Double, follow: Bool,
                   manualStart: Double) -> Double {
    let maxStart = max(0, duration - visibleSeconds)
    if follow {
        return min(maxStart, max(0, position - visibleSeconds * 0.3))
    }
    return min(maxStart, max(0, manualStart))
}

/// 播放头覆盖层：独立小 Canvas 观察 engine，只重绘 2pt 红线，
/// 不触发音符/网格静态画布重绘
struct PlayheadOverlay: View {
    let start: Double
    let pxPerSecond: Double
    @EnvironmentObject private var engine: PlayerEngine
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let pal = Palette(isDark: scheme == .dark)
        Canvas { context, size in
            let x = CGFloat((engine.position - start) * pxPerSecond)
            guard x >= -2, x <= size.width + 2 else { return }
            var path = Path()
            path.move(to: CGPoint(x: x, y: 0))
            path.addLine(to: CGPoint(x: x, y: size.height))
            context.stroke(path, with: .color(pal.playhead), lineWidth: 2)
            var triangle = Path()
            triangle.move(to: CGPoint(x: x - 5, y: 0))
            triangle.addLine(to: CGPoint(x: x + 5, y: 0))
            triangle.addLine(to: CGPoint(x: x, y: 7))
            triangle.closeSubpath()
            context.fill(triangle, with: .color(pal.playhead))
        }
        .allowsHitTesting(false)
    }
}

// MARK: - 音轨区（左侧音轨头 + 右侧片段 lane）

struct ProjectView: View {
    @EnvironmentObject private var engine: PlayerEngine
    @EnvironmentObject private var soundFonts: SoundFontStore
    @EnvironmentObject private var windows: WindowManager
    @EnvironmentObject private var ui: UIState
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var pxPerSecond: Double = 30
    @State private var follow = true
    @State private var manualStart: Double = 0
    @State private var fragments: [Int: [(Double, Double)]] = [:]
    @State private var fragmentsKey = ""
    /// 音轨显示顺序（通道号数组，空 = 曲目原始顺序）；只影响本窗口，
    /// 换歌重置。长按拖动实时改序，音轨头与 lane 同步。
    @State private var channelOrder: [Int] = []
    /// 长按松手弹出的音轨菜单目标通道
    @State private var contextChannel: Int?
    /// 长按已触发/正在拖移的通道（高亮用）
    @State private var dragChannel: Int?
    @State private var gesture = LaneGestureState()
    @State private var longPressWork: DispatchWorkItem?
    /// 捏合开始时的基准（缩放锚定用）
    @State private var pinchBase: (px: Double, start: Double, anchorX: Double)?
    @State private var rulerBaseStart: Double?
    @State private var rulerPreviewed = false
    /// 最近一次捏合结束时刻：标尺 drag 在捏合后松手不误 seek
    @State private var lastPinchEnd: Double = 0

    /// lane 统一手势状态：一根手指的点按/滑动/长按全走一个
    /// DragGesture 状态机，避免 Tap/LongPress/Drag 三个手势互相
    /// 抢占导致点按误触或长按不触发。
    private struct LaneGestureState {
        enum Axis { case horizontal, vertical }
        var active = false
        var startLocation: CGPoint = .zero
        var baseStart: Double = 0
        var axis: Axis?
        var armed = false       // 长按已到时
        var reordered = false   // 长按后已拖动移轨
        var suppress = false    // 捏合介入，本次触摸不再处理
    }

    var body: some View {
        let pal = Palette(isDark: scheme == .dark)
        if let parsed = engine.parsed {
            let channels = orderedChannels(parsed)
            VStack(spacing: 0) {
                if sizeClass == .compact {
                    songHeader(pal: pal, parsed: parsed)
                }
                toolbar(pal: pal, parsed: parsed)
                Divider()
                GeometryReader { geo in
                    let headerWidth: CGFloat = geo.size.width >= 900 ? 260
                        : geo.size.width >= 560 ? 210 : 124
                    let rowHeight: CGFloat = geo.size.width < 560 ? 50 : 56
                    let laneWidth = max(80, geo.size.width - headerWidth - 16)
                    let visibleSeconds = Double(laneWidth) / pxPerSecond
                    let rawStart = viewportStart(position: engine.position,
                                                 duration: engine.duration,
                                                 visibleSeconds: visibleSeconds,
                                                 follow: follow,
                                                 manualStart: manualStart)
                    // 跟随起点量化到拍，静态 lane 画布不必每帧重绘
                    let start = follow ? quantized(rawStart, parsed: parsed)
                                       : rawStart
                    VStack(spacing: 0) {
                        ruler(pal: pal, parsed: parsed, headerWidth: headerWidth,
                              laneWidth: laneWidth, start: start)
                        ScrollView(.vertical) {
                            HStack(alignment: .top, spacing: 0) {
                                headers(pal: pal, channels: channels,
                                        width: headerWidth, rowHeight: rowHeight)
                                ZStack(alignment: .topLeading) {
                                    LanesCanvas(
                                        parsed: parsed,
                                        channels: channels,
                                        songKey: songKey(parsed),
                                        fragments: fragments,
                                        start: start,
                                        pxPerSecond: pxPerSecond,
                                        rowHeight: rowHeight,
                                        selectedChannel: engine.selectedChannel,
                                        dimmed: engine.effectiveMuted,
                                        abA: engine.abA, abB: engine.abB,
                                        duration: engine.duration,
                                        pal: pal)
                                    .equatable()
                                    .frame(width: laneWidth,
                                           height: rowHeight
                                               * CGFloat(channels.count))
                                    if let dragChannel,
                                       let row = channels.firstIndex(
                                           where: { $0.channel == dragChannel }) {
                                        Rectangle()
                                            .fill(pal.accent.opacity(0.08))
                                            .overlay(Rectangle().stroke(
                                                pal.borderStrong, lineWidth: 1))
                                            .frame(width: laneWidth,
                                                   height: rowHeight)
                                            .offset(y: rowHeight * CGFloat(row))
                                            .allowsHitTesting(false)
                                    }
                                    PlayheadOverlay(start: start,
                                                    pxPerSecond: pxPerSecond)
                                        .frame(width: laneWidth,
                                               height: rowHeight
                                                   * CGFloat(channels.count))
                                }
                                .contentShape(Rectangle())
                                // simultaneous：纵向滚动仍交给 ScrollView，
                                // 横向预览/长按移轨时再 scrollDisabled 锁定
                                .simultaneousGesture(laneDrag(
                                    start: start, laneWidth: laneWidth,
                                    rowHeight: rowHeight, channels: channels))
                                .simultaneousGesture(pinchGesture(
                                    start: start, laneWidth: laneWidth))
                            }
                        }
                        .scrollDisabled(gesture.armed
                                        || gesture.axis == .horizontal
                                        || pinchBase != nil)
                    }
                    // 音轨收进一张圆角卡：明暗层级区分窗口底
                    .background(pal.panel)
                    .clipShape(RoundedRectangle(cornerRadius: 14))
                    .overlay(RoundedRectangle(cornerRadius: 14)
                        .stroke(pal.border, lineWidth: 1))
                    .padding(8)
                    .moduleEntrance(1)
                }
            }
                .sheet(isPresented: Binding(
                get: { contextChannel != nil },
                set: { if !$0 { contextChannel = nil } })) {
                if let channel = contextChannel,
                   let info = parsed.channels.first(
                       where: { $0.channel == channel }) {
                    TrackContextSheet(info: info)
                }
            }
            .onAppear { rebuildFragmentsIfNeeded(parsed) }
            .onChange(of: engine.currentSong?.id) { _, _ in
                if let parsed = engine.parsed {
                    rebuildFragmentsIfNeeded(parsed)
                }
                manualStart = 0
                channelOrder = []
                contextChannel = nil
                dragChannel = nil
            }
        } else {
            EmptySongView()
        }
    }

    private func orderedChannels(_ parsed: ParsedMIDI) -> [MIDIChannelInfo] {
        guard !channelOrder.isEmpty else { return parsed.channels }
        let byChannel = Dictionary(uniqueKeysWithValues:
            parsed.channels.map { ($0.channel, $0) })
        var result = channelOrder.compactMap { byChannel[$0] }
        // 顺序表里没有的通道（理论上不该发生）补到末尾，不丢轨
        for info in parsed.channels
        where !channelOrder.contains(info.channel) {
            result.append(info)
        }
        return result
    }

    // MARK: - lane 手势（点按 seek / 滑动预览 / 长按移轨 / 长按菜单 / 捏合）

    private func laneDrag(start: Double, laneWidth: CGFloat,
                          rowHeight: CGFloat,
                          channels: [MIDIChannelInfo]) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                laneDragChanged(value, start: start, laneWidth: laneWidth,
                                rowHeight: rowHeight, channels: channels)
            }
            .onEnded { value in
                laneDragEnded(value, rowHeight: rowHeight, channels: channels)
            }
    }

    private func laneDragChanged(_ value: DragGesture.Value, start: Double,
                                 laneWidth: CGFloat, rowHeight: CGFloat,
                                 channels: [MIDIChannelInfo]) {
        if pinchBase != nil {
            gesture.suppress = true
            return
        }
        if !gesture.active {
            gesture = LaneGestureState(active: true,
                                       startLocation: value.startLocation,
                                       baseStart: start)
            scheduleLongPress(at: value.startLocation,
                              rowHeight: rowHeight, channels: channels)
        }
        guard !gesture.suppress else { return }
        let dx = value.translation.width
        let dy = value.translation.height
        if gesture.armed {
            // 长按到时后拖动 = 移动音轨顺序（实时改序）
            if hypot(dx, dy) > 8 {
                gesture.reordered = true
                reorderDrag(toY: value.location.y,
                            rowHeight: rowHeight, channels: channels)
            }
            return
        }
        if gesture.axis == nil, hypot(dx, dy) > 10 {
            // 方向锁定：横向=时间轴预览，纵向=交给 ScrollView 滚音轨
            gesture.axis = abs(dx) >= abs(dy) ? .horizontal : .vertical
            cancelLongPress()
        }
        if gesture.axis == .horizontal {
            follow = false
            let visible = Double(laneWidth) / pxPerSecond
            manualStart = min(max(0, engine.duration - visible),
                              max(0, gesture.baseStart
                                  - Double(dx) / pxPerSecond))
        }
    }

    private func laneDragEnded(_ value: DragGesture.Value,
                               rowHeight: CGFloat,
                               channels: [MIDIChannelInfo]) {
        cancelLongPress()
        let finished = gesture
        let channel = dragChannel
        gesture = LaneGestureState()
        dragChannel = nil
        guard finished.active, !finished.suppress, pinchBase == nil
        else { return }
        if finished.armed {
            // 长按松手未拖动 = 音轨右键菜单；已拖动则顺序已实时落定
            if !finished.reordered { contextChannel = channel }
            return
        }
        if finished.axis == nil {
            // 点按任意位置 = 进度跳到该处，并选中所在音轨
            let row = Int(finished.startLocation.y / rowHeight)
            if channels.indices.contains(row) {
                engine.selectedChannel = channels[row].channel
            }
            engine.seek(to: finished.baseStart
                        + Double(finished.startLocation.x) / pxPerSecond)
        }
        // 横向滑动预览：manualStart 已更新，停在预览位置；
        // 点工具栏「跟随」可回到播放头跟随。
    }

    private func scheduleLongPress(at location: CGPoint,
                                   rowHeight: CGFloat,
                                   channels: [MIDIChannelInfo]) {
        cancelLongPress()
        let row = Int(location.y / rowHeight)
        guard channels.indices.contains(row) else { return }
        let channel = channels[row].channel
        let work = DispatchWorkItem {
            Task { @MainActor in
                // 到时仍按着且没滑动/没捏合才算长按
                guard gesture.active, !gesture.suppress, gesture.axis == nil
                else { return }
                gesture.armed = true
                dragChannel = channel
                engine.selectedChannel = channel
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            }
        }
        longPressWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: work)
    }

    private func cancelLongPress() {
        longPressWork?.cancel()
        longPressWork = nil
    }

    private func reorderDrag(toY y: CGFloat, rowHeight: CGFloat,
                             channels: [MIDIChannelInfo]) {
        guard let dragChannel else { return }
        var order = channelOrder.isEmpty
            ? channels.map(\.channel) : channelOrder
        guard let from = order.firstIndex(of: dragChannel) else { return }
        let target = min(order.count - 1, max(0, Int(y / rowHeight)))
        guard target != from else { return }
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) {
            order.move(fromOffsets: IndexSet(integer: from),
                       toOffset: target > from ? target + 1 : target)
            channelOrder = order
        }
    }

    /// 双指捏合缩放轨道显示长度（与工具栏滑杆同上下限 6...110 px/s），
    /// 以捏合中心对应的时刻为锚，缩放后该时刻仍在手指下。
    private func pinchGesture(start: Double,
                              laneWidth: CGFloat) -> some Gesture {
        MagnifyGesture(minimumScaleDelta: 0.01)
            .onChanged { value in
                cancelLongPress()
                gesture.suppress = true
                if pinchBase == nil {
                    pinchBase = (px: pxPerSecond, start: start,
                                 anchorX: Double(value.startAnchor.x)
                                     * Double(laneWidth))
                }
                guard let base = pinchBase else { return }
                let newPx = min(110, max(6, base.px
                                         * Double(value.magnification)))
                let anchorTime = base.start + base.anchorX / base.px
                follow = false
                pxPerSecond = newPx
                manualStart = max(0, anchorTime - base.anchorX / newPx)
            }
            .onEnded { _ in
                pinchBase = nil
                lastPinchEnd = Date().timeIntervalSince1970
            }
    }

    private func songKey(_ parsed: ParsedMIDI) -> String {
        "\(engine.currentSong?.id ?? "-")-\(parsed.notes.count)"
    }

    private func quantized(_ start: Double, parsed: ParsedMIDI) -> Double {
        let beat = max(0.05, (parsed.seconds(atTick: parsed.ticksPerBeat)
                              - parsed.seconds(atTick: 0)))
        return floor(start / beat) * beat
    }

    /// 片段合并单趟扫描（notes 已按 start 排序），只在换歌时算一次
    private func rebuildFragmentsIfNeeded(_ parsed: ParsedMIDI) {
        let key = songKey(parsed)
        guard key != fragmentsKey else { return }
        fragmentsKey = key
        var result: [Int: [(Double, Double)]] = [:]
        for note in parsed.notes {
            var channelFragments = result[note.channel] ?? []
            if var last = channelFragments.last, note.start - last.1 < 0.9 {
                last.1 = max(last.1, note.end)
                channelFragments[channelFragments.count - 1] = last
            } else {
                channelFragments.append((note.start, note.end))
            }
            result[note.channel] = channelFragments
        }
        fragments = result
    }

    /// 播放页大标题（手机竖屏）：字距小标签 + 曲名大字（≤2 行）
    /// + 元信息灰字；桌面窗口不占高。
    private func songHeader(pal: Palette, parsed: ParsedMIDI) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ModuleHeader(number: "01", title: "音轨", pal: pal)
                .fixedSize()
                .moduleEntrance(0)
            Text(engine.currentSong?.title ?? "未命名曲目")
                .font(.system(size: 26, weight: .bold))
                .foregroundStyle(pal.text)
                .lineLimit(2)
                .minimumScaleFactor(0.75)
                .allowsTightening(true)
            Text("\(parsed.channels.count) 轨 · \(parsed.notes.count) 音符 · \(formatTime(engine.duration))")
                .font(.system(size: 12))
                .foregroundStyle(pal.secondary)
                .keyText()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Layout.page + 4)
        .padding(.top, 14)
        .padding(.bottom, 10)
        .background(pal.cardFill)
    }

    private func toolbar(pal: Palette, parsed: ParsedMIDI) -> some View {
        GeometryReader { geo in
            let narrow = geo.size.width < 560
            HStack(spacing: narrow ? 5 : 8) {
                if !narrow {
                    ModuleHeader(number: "01", title: "音轨", pal: pal)
                        .fixedSize()
                }
                if !narrow {
                    Text("\(parsed.channels.count) 轨 · \(parsed.notes.count) 音符")
                        .font(.system(size: 11)).foregroundStyle(pal.secondary)
                        .lineLimit(1).fixedSize()
                }
                Spacer(minLength: 2)
                Button("A") { engine.setABPointA() }
                    .buttonStyle(ChipButtonStyle(pal: pal))
                    .help("设 AB 循环 A 点")
                Button("B") { engine.setABPointB() }
                    .buttonStyle(ChipButtonStyle(pal: pal))
                if engine.abA != nil {
                    Button { engine.clearAB() } label: {
                        if narrow {
                            Image(systemName: "xmark.circle")
                        } else {
                            Label("清除 AB", systemImage: "xmark.circle")
                        }
                    }
                    .buttonStyle(ChipButtonStyle(pal: pal))
                    .accessibilityLabel("清除 AB")
                }
                // 跟随开关固定尺寸：旧版窄屏被挤压成竖排两字+大开关
                Toggle("跟随", isOn: $follow)
                    .toggleStyle(.switch).controlSize(.mini)
                    .font(.system(size: 11))
                    .fixedSize()
                if !narrow {
                    Image(systemName: "minus.magnifyingglass")
                        .font(.system(size: 11)).foregroundStyle(pal.secondary)
                }
                Slider(value: $pxPerSecond, in: 6...110)
                    .controlSize(.mini)
                    .tint(pal.accent)
                    .frame(width: narrow ? 56 : 84)
                if !narrow {
                    Image(systemName: "plus.magnifyingglass")
                        .font(.system(size: 11)).foregroundStyle(pal.secondary)
                }
            }
            .padding(.horizontal, Layout.page)
            .frame(minHeight: 36)
        }
        .frame(minHeight: 36)
        .background(pal.headerBG)
    }

    private func ruler(pal: Palette, parsed: ParsedMIDI, headerWidth: CGFloat,
                       laneWidth: CGFloat, start: Double) -> some View {
        HStack(spacing: 0) {
            Text("音轨")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(pal.secondary)
                .frame(width: headerWidth, height: 22, alignment: .leading)
                .padding(.leading, 8)
                .background(pal.headerBG)
            ZStack(alignment: .topLeading) {
                RulerCanvas(parsed: parsed, songKey: songKey(parsed),
                            start: start, pxPerSecond: pxPerSecond,
                            abA: engine.abA, abB: engine.abB,
                            duration: engine.duration, pal: pal)
                .equatable()
                .frame(width: laneWidth, height: 22)
                PlayheadOverlay(start: start, pxPerSecond: pxPerSecond)
                    .frame(width: laneWidth, height: 22)
            }
            .background(pal.panelAlt)
            .contentShape(Rectangle())
            // 标尺与 lane 同规则：点按 seek、滑动预览滚动、捏合缩放。
            // 旧版拖动中每帧 seek，真实乐器每帧重建播放器，现改为松手落点。
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { value in
                    guard pinchBase == nil else { return }
                    if rulerBaseStart == nil { rulerBaseStart = start }
                    if abs(value.translation.width) > 10 {
                        rulerPreviewed = true
                        follow = false
                        manualStart = max(0, (rulerBaseStart ?? start)
                            - Double(value.translation.width) / pxPerSecond)
                    }
                }
                .onEnded { value in
                    if !rulerPreviewed, pinchBase == nil,
                       Date().timeIntervalSince1970 - lastPinchEnd > 0.3 {
                        engine.seek(to: (rulerBaseStart ?? start)
                            + Double(value.startLocation.x) / pxPerSecond)
                    }
                    rulerBaseStart = nil
                    rulerPreviewed = false
                })
            .simultaneousGesture(pinchGesture(start: start,
                                              laneWidth: laneWidth))
        }
    }

    private func headers(pal: Palette, channels: [MIDIChannelInfo],
                         width: CGFloat, rowHeight: CGFloat) -> some View {
        VStack(spacing: 0) {
            ForEach(channels) { info in
                TrackHeaderRow(
                    info: info,
                    width: width, rowHeight: rowHeight,
                    volume: engine.channelVolume(info.channel),
                    muted: engine.mutedChannels.contains(info.channel),
                    solo: engine.soloChannels.contains(info.channel),
                    dimmed: engine.effectiveMuted.contains(info.channel),
                    selected: engine.selectedChannel == info.channel,
                    dragHighlighted: dragChannel == info.channel,
                    timbreLabel: soundFonts.timbreLabel(
                        forID: engine.effectiveTimbre(for: info.channel)),
                    timbreAssigned:
                        engine.channelTimbres[info.channel] != nil,
                    pal: pal,
                    onSelect: { engine.selectedChannel = info.channel },
                    onMute: { engine.toggleMute(info.channel) },
                    onSolo: { engine.toggleSolo(info.channel) },
                    onVolume: { value, commit in
                        engine.setChannelVolume(
                            info.channel,
                            commit ? engine.channelVolume(info.channel) : value,
                            commit: commit)
                    })
                .equatable()
            }
        }
        .frame(width: width)
    }
}

/// 音轨右键菜单（长按松手弹出）：音量滑杆单独调本轨、静音/独奏/
/// 移调/音色/恢复默认音量，全部接已有功能。
struct TrackContextSheet: View {
    let info: MIDIChannelInfo
    @EnvironmentObject private var engine: PlayerEngine
    @EnvironmentObject private var soundFonts: SoundFontStore
    @EnvironmentObject private var windows: WindowManager
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let pal = Palette(isDark: scheme == .dark)
        let color = Palette.channelColor(info.channel, dark: pal.isDark)
        let volume = engine.channelVolume(info.channel)
        ScrollView {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Rectangle().fill(color).frame(width: 5, height: 40)
                    .clipShape(RoundedRectangle(cornerRadius: 2))
                VStack(alignment: .leading, spacing: 2) {
                    Text("音轨 \(info.channel + 1) · \(info.instrumentName)")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(pal.text)
                        .lineLimit(2).minimumScaleFactor(0.8)
                    Text("点按跳转进度 · 滑动预览 · 双指捏合缩放 · 长按拖动移轨")
                        .font(.system(size: 11)).foregroundStyle(pal.faint)
                }
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 20)).foregroundStyle(pal.faint)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("关闭")
            }
            HStack(spacing: 10) {
                Image(systemName: volume == 0 ? "speaker.slash"
                      : "speaker.wave.2")
                    .font(.system(size: 14)).foregroundStyle(pal.secondary)
                    .frame(width: 22)
                Text("音量").font(.system(size: 14)).foregroundStyle(pal.text)
                Slider(value: Binding(
                    get: { Double(engine.channelVolume(info.channel)) },
                    set: { engine.setChannelVolume(info.channel,
                                                   Float($0), commit: false) }),
                       in: 0...1, onEditingChanged: { editing in
                    if !editing {
                        engine.setChannelVolume(
                            info.channel,
                            engine.channelVolume(info.channel), commit: true)
                    }
                })
                .tint(color)
                Text("\(Int((volume * 100).rounded()))%")
                    .font(.system(size: 13, weight: .semibold,
                                  design: .monospaced))
                    .foregroundStyle(pal.accent)
                    .frame(width: 48, alignment: .trailing)
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            .background(pal.panelAlt,
                        in: RoundedRectangle(cornerRadius: 10))
            menuRow(pal: pal,
                    icon: engine.mutedChannels.contains(info.channel)
                        ? "speaker.wave.2" : "speaker.slash",
                    title: engine.mutedChannels.contains(info.channel)
                        ? "取消静音" : "静音",
                    checked: engine.mutedChannels.contains(info.channel)) {
                engine.toggleMute(info.channel)
            }
            menuRow(pal: pal, icon: "headphones",
                    title: engine.soloChannels.contains(info.channel)
                        ? "取消独奏" : "独奏",
                    checked: engine.soloChannels.contains(info.channel)) {
                engine.toggleSolo(info.channel)
            }
            menuRow(pal: pal, icon: "pianokeys", title: "选为卷帘/乐谱轨",
                    checked: engine.selectedChannel == info.channel) {
                engine.selectedChannel = info.channel
            }
            HStack(spacing: 10) {
                Image(systemName: "arrow.up.arrow.down")
                    .font(.system(size: 14)).foregroundStyle(pal.secondary)
                    .frame(width: 22)
                Text("移调（全局，鼓不移）")
                    .font(.system(size: 14)).foregroundStyle(pal.text)
                Spacer()
                Stepper(value: Binding(
                    get: { engine.transpose },
                    set: { engine.setTranspose($0) }), in: -12...12) {
                    Text("\(engine.transpose > 0 ? "+" : "")\(engine.transpose) 半音")
                        .font(.system(size: 13, design: .monospaced))
                        .foregroundStyle(pal.secondary)
                }
                .fixedSize()
            }
            .padding(.horizontal, 12).frame(minHeight: 44)
            .background(pal.panelAlt,
                        in: RoundedRectangle(cornerRadius: 10))
            HStack(spacing: 10) {
                Image(systemName: "waveform")
                    .font(.system(size: 14)).foregroundStyle(pal.secondary)
                    .frame(width: 22)
                Text("本轨音色").font(.system(size: 14)).foregroundStyle(pal.text)
                Spacer()
                Menu {
                    Button {
                        engine.setChannelTimbre(info.channel, nil)
                    } label: {
                        Label("跟随全局",
                              systemImage: engine.channelTimbres[info.channel]
                                  == nil
                                  ? "checkmark" : "arrow.triangle.branch")
                    }
                    Button {
                        engine.setChannelTimbre(
                            info.channel, PlayerEngine.noteBlockTimbreID)
                    } label: {
                        Label("音符盒",
                              systemImage: engine.channelTimbres[info.channel]
                                  == PlayerEngine.noteBlockTimbreID
                                  ? "checkmark" : "cube")
                    }
                    Divider()
                    ForEach(soundFonts.builtinLibraryItems) { item in
                        Button {
                            engine.setChannelTimbre(info.channel, item.id)
                        } label: {
                            Label(item.shortName,
                                  systemImage:
                                      engine.channelTimbres[info.channel]
                                          == item.id
                                      ? "checkmark" : "music.note")
                        }
                    }
                    if !soundFonts.importedItems.isEmpty {
                        Divider()
                        ForEach(soundFonts.importedItems) { item in
                            Button {
                                engine.setChannelTimbre(info.channel, item.id)
                            } label: {
                                Label(item.shortName,
                                      systemImage:
                                          engine.channelTimbres[info.channel]
                                              == item.id
                                          ? "checkmark" : "music.note")
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        TimbreTag(
                            text: soundFonts.timbreLabel(
                                forID: engine.effectiveTimbre(
                                    for: info.channel)),
                            pal: pal,
                            assigned: engine.channelTimbres[info.channel]
                                != nil)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(pal.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .accessibilityLabel("本轨音色")
                Button {
                    dismiss()
                    windows.openWindow(.soundFont)
                } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 14)).foregroundStyle(pal.accent)
                        .frame(width: 30, height: 30)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("打开音色窗口")
                .help("打开音色窗口（一键预设 / 每轨音色 / 选 SF2 音色库）")
            }
            .padding(.horizontal, 12).frame(minHeight: 44)
            .background(pal.panelAlt,
                        in: RoundedRectangle(cornerRadius: 10))
            menuRow(pal: pal, icon: "arrow.counterclockwise",
                    title: "恢复默认音量", checked: false) {
                engine.resetChannelVolume(info.channel)
            }
        }
        .padding(Layout.page + 6)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .scrollDismissesKeyboard(.interactively)
        .presentationDetents([.fraction(0.68), .large])
        .presentationDragIndicator(.visible)
    }

    private func menuRow(pal: Palette, icon: String, title: String,
                         checked: Bool,
                         action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 14)).foregroundStyle(pal.secondary)
                    .frame(width: 22)
                Text(title).font(.system(size: 14)).foregroundStyle(pal.text)
                Spacer()
                if checked {
                    Image(systemName: "checkmark")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(pal.accent)
                }
            }
            .padding(.horizontal, 12).frame(minHeight: 44)
            .background(pal.panelAlt,
                        in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// 音轨头：色条 / 乐器名 / M·S / 音量滑杆 / 电平表（电平子视图独立刷新）
struct TrackHeaderRow: View, Equatable {
    let info: MIDIChannelInfo
    let width: CGFloat
    let rowHeight: CGFloat
    let volume: Float
    let muted: Bool
    let solo: Bool
    let dimmed: Bool
    let selected: Bool
    let dragHighlighted: Bool
    let timbreLabel: String
    let timbreAssigned: Bool
    let pal: Palette
    let onSelect: () -> Void
    let onMute: () -> Void
    let onSolo: () -> Void
    let onVolume: (Float, Bool) -> Void

    static func == (lhs: TrackHeaderRow, rhs: TrackHeaderRow) -> Bool {
        lhs.info.channel == rhs.info.channel
            && lhs.info.program == rhs.info.program
            && lhs.width == rhs.width && lhs.rowHeight == rhs.rowHeight
            && lhs.volume == rhs.volume && lhs.muted == rhs.muted
            && lhs.solo == rhs.solo && lhs.dimmed == rhs.dimmed
            && lhs.selected == rhs.selected
            && lhs.dragHighlighted == rhs.dragHighlighted
            && lhs.timbreLabel == rhs.timbreLabel
            && lhs.timbreAssigned == rhs.timbreAssigned
            && lhs.pal.isDark == rhs.pal.isDark
    }

    var body: some View {
        let color = Palette.channelColor(info.channel, dark: pal.isDark)
        HStack(spacing: 0) {
            Rectangle().fill(selected ? pal.green : color)
                .frame(width: 4)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(String(format: "%02d", info.channel + 1))
                        .font(.system(size: 9, design: .monospaced))
                        .foregroundStyle(selected ? pal.green : pal.faint)
                    Text(info.instrumentName)
                        .font(.system(size: 13,
                                      weight: selected ? .semibold : .medium))
                        .foregroundStyle(dimmed ? pal.faint : pal.text)
                        .keyText(minScale: 0.75)
                        .layoutPriority(1)
                    TimbreTag(text: timbreLabel, pal: pal,
                              assigned: timbreAssigned)
                        .frame(maxWidth: width >= 260 ? 110 : 76)
                    Spacer(minLength: 2)
                    MSButton(label: "M", active: muted,
                             activeColor: pal.muteRed, pal: pal, action: onMute)
                    MSButton(label: "S", active: solo,
                             activeColor: pal.soloYellow, pal: pal, action: onSolo)
                }
                HStack(spacing: 5) {
                    Slider(value: Binding(get: { Double(volume) },
                                          set: { onVolume(Float($0), false) }),
                           in: 0...1, onEditingChanged: { editing in
                        if !editing { onVolume(volume, true) }
                    })
                    .controlSize(.mini)
                    .tint(pal.faint)
                    if width >= 150 {
                        Text(dbText(volume))
                            .font(.system(size: 9, design: .monospaced))
                            .foregroundStyle(pal.faint)
                            .frame(width: 44, alignment: .leading)
                            .lineLimit(1)
                        TrackLevelMeterH(channel: info.channel)
                            .frame(width: 40, height: 8)
                    }
                }
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
        }
        .frame(width: width, height: rowHeight)
        .background(dragHighlighted ? pal.accent.opacity(0.14)
                    : selected ? pal.greenSoft : pal.headerBG)
        .animation(.easeInOut(duration: 0.2), value: selected)
        .overlay(alignment: .bottom) {
            Rectangle().fill(pal.border).frame(height: 1)
        }
        .contentShape(Rectangle())
        .onTapGesture { onSelect() }
    }
}

/// 标尺静态画布：小节号 + 灰色循环/AB 区顶条
struct RulerCanvas: View, Equatable {
    let parsed: ParsedMIDI
    let songKey: String
    let start: Double
    let pxPerSecond: Double
    let abA: Double?
    let abB: Double?
    let duration: Double
    let pal: Palette

    static func == (lhs: RulerCanvas, rhs: RulerCanvas) -> Bool {
        lhs.songKey == rhs.songKey && lhs.start == rhs.start
            && lhs.pxPerSecond == rhs.pxPerSecond
            && lhs.abA == rhs.abA && lhs.abB == rhs.abB
            && lhs.pal.isDark == rhs.pal.isDark
    }

    var body: some View {
        Canvas { context, size in
            let end = start + Double(size.width) / pxPerSecond
            if let a = abA {
                let b = abB ?? duration
                let x1 = CGFloat((a - start) * pxPerSecond)
                let x2 = CGFloat((b - start) * pxPerSecond)
                context.fill(Path(CGRect(x: x1, y: 0,
                                         width: max(0, x2 - x1), height: 7)),
                             with: .color(pal.loopYellow))
                context.draw(Text("循环区").font(.system(size: 9, weight: .semibold))
                                .foregroundColor(Color.black),
                             at: CGPoint(x: x1 + 3, y: 3.5), anchor: .leading)
            }
            let barSeconds = max(0.05, parsed.seconds(atTick: parsed.ticksPerBar)
                                    - parsed.seconds(atTick: 0))
            let beatSeconds = barSeconds / Double(parsed.timeSignatureNumerator)
            var t = floor(start / beatSeconds) * beatSeconds
            while t < end {
                let x = CGFloat((t - start) * pxPerSecond)
                let tick = parsed.tick(atSeconds: t)
                let isBar = tick % parsed.ticksPerBar < parsed.ticksPerBeat / 2
                var path = Path()
                path.move(to: CGPoint(x: x, y: isBar ? 8 : 14))
                path.addLine(to: CGPoint(x: x, y: size.height))
                context.stroke(path,
                               with: .color(isBar ? pal.gridBar : pal.gridBeat),
                               lineWidth: 1)
                if isBar {
                    context.draw(Text("\(tick / parsed.ticksPerBar + 1)")
                                    .font(.system(size: 9, design: .monospaced))
                                    .foregroundColor(pal.secondary),
                                 at: CGPoint(x: x + 3, y: 15), anchor: .leading)
                }
                t += beatSeconds
            }
        }
    }
}

/// 音轨 lane 静态画布：只画可见时间窗（二分定位），单趟分发到各行
struct LanesCanvas: View, Equatable {
    let parsed: ParsedMIDI
    /// 显示顺序（长按拖动改序后与 parsed.channels 不同）
    let channels: [MIDIChannelInfo]
    let songKey: String
    let fragments: [Int: [(Double, Double)]]
    let start: Double
    let pxPerSecond: Double
    let rowHeight: CGFloat
    let selectedChannel: Int
    let dimmed: Set<Int>
    let abA: Double?
    let abB: Double?
    let duration: Double
    let pal: Palette

    static func == (lhs: LanesCanvas, rhs: LanesCanvas) -> Bool {
        lhs.songKey == rhs.songKey
            && lhs.channels.map(\.channel) == rhs.channels.map(\.channel)
            && lhs.start == rhs.start
            && lhs.pxPerSecond == rhs.pxPerSecond
            && lhs.rowHeight == rhs.rowHeight
            && lhs.selectedChannel == rhs.selectedChannel
            && lhs.dimmed == rhs.dimmed
            && lhs.abA == rhs.abA && lhs.abB == rhs.abB
            && lhs.fragments.count == rhs.fragments.count
            && lhs.pal.isDark == rhs.pal.isDark
    }

    var body: some View {
        Canvas { context, size in
            let end = start + Double(size.width) / pxPerSecond
            if let a = abA {
                let b = abB ?? duration
                let x1 = CGFloat((a - start) * pxPerSecond)
                let x2 = CGFloat((b - start) * pxPerSecond)
                context.fill(Path(CGRect(x: x1, y: 0,
                                         width: max(0, x2 - x1),
                                         height: size.height)),
                             with: .color(pal.loopFill))
            }
            // 三级网格（小节/拍/十六分，按间距自适应省略过密层级）
            drawGrid(context: context, size: size, end: end)
            var rowOfChannel: [Int: Int] = [:]
            for (row, info) in channels.enumerated() {
                rowOfChannel[info.channel] = row
                let y = CGFloat(row) * rowHeight
                if row % 2 == 1 {
                    context.fill(Path(CGRect(x: 0, y: y, width: size.width,
                                             height: rowHeight)),
                                 with: .color(pal.laneAlt))
                }
                if selectedChannel == info.channel {
                    context.fill(Path(CGRect(x: 0, y: y, width: size.width,
                                             height: rowHeight)),
                                 with: .color(pal.accent.opacity(0.07)))
                }
                let color = Palette.channelColor(info.channel, dark: pal.isDark)
                let isDimmed = dimmed.contains(info.channel)
                for fragment in fragments[info.channel] ?? []
                where fragment.1 > start && fragment.0 < end {
                    let x1 = CGFloat((fragment.0 - start) * pxPerSecond)
                    let x2 = CGFloat((fragment.1 - start) * pxPerSecond)
                    let rect = CGRect(x: x1, y: y + 4,
                                      width: max(3, x2 - x1),
                                      height: rowHeight - 8)
                    context.fill(Path(roundedRect: rect, cornerRadius: 3),
                                 with: .color(color.opacity(isDimmed ? 0.14 : 0.30)))
                    context.stroke(Path(roundedRect: rect, cornerRadius: 3),
                                   with: .color(color.opacity(isDimmed ? 0.3 : 0.85)),
                                   lineWidth: 1)
                }
                var divider = Path()
                divider.move(to: CGPoint(x: 0, y: y + rowHeight))
                divider.addLine(to: CGPoint(x: size.width, y: y + rowHeight))
                context.stroke(divider, with: .color(pal.grid), lineWidth: 0.5)
            }
            // 可见窗音符单趟绘制（parsed.notes 二分定位起点）
            let pitchSpan = Double(max(1, parsed.maxPitch - parsed.minPitch))
            for note in parsed.notes(from: start, to: end) {
                guard let row = rowOfChannel[note.channel] else { continue }
                let y = CGFloat(row) * rowHeight
                let x = CGFloat((note.start - start) * pxPerSecond)
                let w = max(2, CGFloat((note.end - note.start) * pxPerSecond))
                let frac = Double(note.pitch - parsed.minPitch) / pitchSpan
                let ny = y + rowHeight - 7 - CGFloat(frac) * (rowHeight - 14)
                let color = Palette.channelColor(note.channel, dark: pal.isDark)
                context.fill(Path(CGRect(x: x, y: ny, width: w, height: 3)),
                             with: .color(color.opacity(
                                dimmed.contains(note.channel) ? 0.3 : 1)))
            }
        }
        .background(pal.laneBG)
    }

    private func drawGrid(context: GraphicsContext, size: CGSize, end: Double) {
        let barSeconds = max(0.05, parsed.seconds(atTick: parsed.ticksPerBar)
                                - parsed.seconds(atTick: 0))
        let beatSeconds = barSeconds / Double(parsed.timeSignatureNumerator)
        let sixteenth = beatSeconds / 4
        let step = sixteenth * pxPerSecond >= 7 ? sixteenth
            : beatSeconds * pxPerSecond >= 7 ? beatSeconds : barSeconds
        var t = floor(start / step) * step
        while t < end {
            let x = CGFloat((t - start) * pxPerSecond)
            let tick = parsed.tick(atSeconds: t)
            let isBar = tick % parsed.ticksPerBar < parsed.ticksPerBeat / 8
            let isBeat = tick % parsed.ticksPerBeat < parsed.ticksPerBeat / 8
            var path = Path()
            path.move(to: CGPoint(x: x, y: 0))
            path.addLine(to: CGPoint(x: x, y: size.height))
            context.stroke(path, with: .color(isBar ? pal.gridBar
                                              : isBeat ? pal.gridBeat
                                              : pal.gridSixteenth),
                           lineWidth: 1)
            t += step
        }
    }
}

// MARK: - 钢琴卷帘（音高键盘标尺 + 三级网格 + 力度色阶 + 力度条）

struct PianoRollView: View {
    @EnvironmentObject private var engine: PlayerEngine
    @Environment(\.colorScheme) private var scheme
    @State private var pxPerSecond: Double = 70
    @State private var follow = true
    @State private var manualStart: Double = 0
    @State private var showVelocity = true

    var body: some View {
        let pal = Palette(isDark: scheme == .dark)
        if let parsed = engine.parsed {
            VStack(spacing: 0) {
                toolbar(pal: pal, parsed: parsed)
                Divider()
                GeometryReader { geo in
                    let keysWidth: CGFloat = geo.size.width < 560 ? 44 : 58
                    let rollWidth = max(80, geo.size.width - keysWidth)
                    let velocityHeight: CGFloat = showVelocity ? 52 : 0
                    let rollHeight = max(60, geo.size.height - velocityHeight)
                    let visibleSeconds = Double(rollWidth) / pxPerSecond
                    let rawStart = viewportStart(position: engine.position,
                                                 duration: engine.duration,
                                                 visibleSeconds: visibleSeconds,
                                                 follow: follow,
                                                 manualStart: manualStart)
                    let start = follow ? quantized(rawStart, parsed: parsed)
                                       : rawStart
                    let range = pitchRange(parsed)
                    HStack(spacing: 0) {
                        VStack(spacing: 0) {
                            PianoKeysView(range: range, width: keysWidth,
                                          height: rollHeight, pal: pal)
                            if showVelocity {
                                Text("力度")
                                    .font(.system(size: 9))
                                    .foregroundStyle(pal.faint)
                                    .padding(.leading, 4)
                                    .frame(width: keysWidth,
                                           height: velocityHeight,
                                           alignment: .topLeading)
                                    .background(pal.headerBG)
                            }
                        }
                        ZStack(alignment: .topLeading) {
                            VStack(spacing: 0) {
                                RollCanvas(parsed: parsed,
                                           songKey: songKey(parsed),
                                           start: start,
                                           pxPerSecond: pxPerSecond,
                                           rangeLow: range.low,
                                           rangeHigh: range.high,
                                           selectedChannel: engine.selectedChannel,
                                           abA: engine.abA, abB: engine.abB,
                                           duration: engine.duration, pal: pal)
                                .equatable()
                                .frame(width: rollWidth, height: rollHeight)
                                if showVelocity {
                                    VelocityCanvas(parsed: parsed,
                                                   songKey: songKey(parsed),
                                                   start: start,
                                                   pxPerSecond: pxPerSecond,
                                                   selectedChannel: engine.selectedChannel,
                                                   pal: pal)
                                    .equatable()
                                    .frame(width: rollWidth,
                                           height: velocityHeight)
                                }
                            }
                            PlayheadOverlay(start: start,
                                            pxPerSecond: pxPerSecond)
                                .frame(width: rollWidth, height: geo.size.height)
                        }
                        .contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 0).onEnded { value in
                            if abs(value.translation.width) < 6 {
                                engine.seek(to: start
                                    + Double(value.location.x) / pxPerSecond)
                            } else if !follow {
                                manualStart = max(0, start
                                    - Double(value.translation.width)
                                    / pxPerSecond)
                            }
                        })
                    }
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 14)
                        .stroke(pal.border, lineWidth: 1)
                        .padding(4)
                        .allowsHitTesting(false)
                }
                .moduleEntrance(1)
            }
            } else {
            EmptySongView()
        }
    }

    private func songKey(_ parsed: ParsedMIDI) -> String {
        "\(engine.currentSong?.id ?? "-")-\(parsed.notes.count)"
    }

    private func quantized(_ start: Double, parsed: ParsedMIDI) -> Double {
        let beat = max(0.05, parsed.seconds(atTick: parsed.ticksPerBeat)
                              - parsed.seconds(atTick: 0))
        return floor(start / (beat / 2)) * (beat / 2)
    }

    private func pitchRange(_ parsed: ParsedMIDI) -> (low: Int, high: Int) {
        let low = max(0, parsed.minPitch - 2)
        let high = min(127, parsed.maxPitch + 2)
        return (low, max(high, min(127, low + 23)))
    }

    private func toolbar(pal: Palette, parsed: ParsedMIDI) -> some View {
        // 窄屏两行：旧版一行塞标题+选轨+说明+双开关+滑杆，
        // 手机上必然溢出截断。ViewThatFits 按实际宽度选版式，
        // 宽屏一行不浪费高度，窄屏自动两行完整显示。
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                ModuleHeader(number: "01", title: "钢琴卷帘", pal: pal)
                TrackPicker()
                Spacer(minLength: 8)
                Toggle("力度条", isOn: $showVelocity)
                    .toggleStyle(.switch).controlSize(.mini)
                    .font(.system(size: 11)).fixedSize()
                Toggle("跟随", isOn: $follow)
                    .toggleStyle(.switch).controlSize(.mini)
                    .font(.system(size: 11)).fixedSize()
                zoomControls(pal: pal, flexible: false)
            }
            .padding(.horizontal, Layout.page)
            .frame(minHeight: 36)
            .fixedSize(horizontal: true, vertical: false)
            VStack(spacing: 2) {
                HStack(spacing: 8) {
                    ModuleHeader(number: "01", title: "钢琴卷帘", pal: pal)
                        .fixedSize()
                    TrackPicker().layoutPriority(1)
                    Spacer(minLength: 2)
                    Toggle("力度条", isOn: $showVelocity)
                        .toggleStyle(.switch).controlSize(.mini)
                        .font(.system(size: 11)).fixedSize()
                    Toggle("跟随", isOn: $follow)
                        .toggleStyle(.switch).controlSize(.mini)
                        .font(.system(size: 11)).fixedSize()
                }
                zoomControls(pal: pal, flexible: true)
            }
            .padding(.horizontal, Layout.page)
            .padding(.vertical, 4)
        }
        .frame(maxWidth: .infinity)
        .background(pal.headerBG)
    }

    private func zoomControls(pal: Palette, flexible: Bool) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "minus.magnifyingglass")
                .font(.system(size: 11)).foregroundStyle(pal.secondary)
            Slider(value: $pxPerSecond, in: 15...260)
                .controlSize(.mini)
                .tint(pal.accent)
                .frame(width: flexible ? nil : 84)
                .frame(maxWidth: flexible ? .infinity : nil)
            Image(systemName: "plus.magnifyingglass")
                .font(.system(size: 11)).foregroundStyle(pal.secondary)
            Text("\(Int(pxPerSecond / 70 * 100))%")
                .font(.system(size: 9, design: .monospaced))
                .foregroundStyle(pal.faint)
                .frame(width: 36, alignment: .leading)
        }
    }
}

/// 左侧音高键盘标尺：黑白键 + C 标记 + 活跃音高亮，点按试听
struct PianoKeysView: View {
    let range: (low: Int, high: Int)
    let width: CGFloat
    let height: CGFloat
    let pal: Palette
    @EnvironmentObject private var engine: PlayerEngine

    var body: some View {
        let count = range.high - range.low + 1
        let rowH = height / CGFloat(count)
        let activePitches = Set(engine.parsed?.activeNotes(at: engine.position)
            .filter { $0.channel == engine.selectedChannel }
            .map(\.pitch) ?? [])
        Canvas { context, size in
            for pitch in range.low...range.high {
                let y = CGFloat(range.high - pitch) * rowH
                let black = [1, 3, 6, 8, 10].contains(pitch % 12)
                let active = activePitches.contains(pitch)
                let fill: Color = active ? pal.accent
                    : black ? pal.keyBlack : pal.keyWhite
                context.fill(Path(CGRect(x: 0, y: y,
                                         width: black ? size.width * 0.62
                                                      : size.width,
                                         height: rowH)),
                             with: .color(fill))
                if !black {
                    var line = Path()
                    line.move(to: CGPoint(x: 0, y: y + rowH))
                    line.addLine(to: CGPoint(x: size.width, y: y + rowH))
                    context.stroke(line, with: .color(pal.grid), lineWidth: 0.5)
                }
                if pitch % 12 == 0, rowH >= 8 {
                    context.draw(Text("C\(pitch / 12 - 1)")
                                    .font(.system(size: 9, weight: .semibold,
                                                  design: .monospaced))
                                    .foregroundColor(active ? Color.white
                                                     : pal.keyLabel),
                                 at: CGPoint(x: size.width - 3, y: y + rowH / 2),
                                 anchor: .trailing)
                }
            }
        }
        .frame(width: width, height: height)
        .background(pal.headerBG)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0).onEnded { value in
            let row = Int(value.location.y / max(1, rowH))
            let pitch = range.high - row
            if (0...127).contains(pitch) {
                engine.audition(pitch: pitch, channel: engine.selectedChannel)
            }
        })
    }
}

/// 卷帘静态画布：三级网格 + 灰色循环区 + 力度灰阶音符（只画可见窗）
struct RollCanvas: View, Equatable {
    let parsed: ParsedMIDI
    let songKey: String
    let start: Double
    let pxPerSecond: Double
    let rangeLow: Int
    let rangeHigh: Int
    let selectedChannel: Int
    let abA: Double?
    let abB: Double?
    let duration: Double
    let pal: Palette

    static func == (lhs: RollCanvas, rhs: RollCanvas) -> Bool {
        lhs.songKey == rhs.songKey && lhs.start == rhs.start
            && lhs.pxPerSecond == rhs.pxPerSecond
            && lhs.rangeLow == rhs.rangeLow && lhs.rangeHigh == rhs.rangeHigh
            && lhs.selectedChannel == rhs.selectedChannel
            && lhs.abA == rhs.abA && lhs.abB == rhs.abB
            && lhs.pal.isDark == rhs.pal.isDark
    }

    var body: some View {
        Canvas { context, size in
            let end = start + Double(size.width) / pxPerSecond
            let count = rangeHigh - rangeLow + 1
            let rowH = size.height / CGFloat(count)
            // 黑键行底纹
            for pitch in rangeLow...rangeHigh
            where [1, 3, 6, 8, 10].contains(pitch % 12) {
                let y = CGFloat(rangeHigh - pitch) * rowH
                context.fill(Path(CGRect(x: 0, y: y, width: size.width,
                                         height: rowH)),
                             with: .color(pal.blackKeyRow))
            }
            // C 行分隔
            for pitch in rangeLow...rangeHigh where pitch % 12 == 0 {
                let y = CGFloat(rangeHigh - pitch) * rowH + rowH
                var path = Path()
                path.move(to: CGPoint(x: 0, y: y))
                path.addLine(to: CGPoint(x: size.width, y: y))
                context.stroke(path, with: .color(pal.gridBeat), lineWidth: 0.7)
            }
            if let a = abA {
                let b = abB ?? duration
                let x1 = CGFloat((a - start) * pxPerSecond)
                let x2 = CGFloat((b - start) * pxPerSecond)
                context.fill(Path(CGRect(x: x1, y: 0,
                                         width: max(0, x2 - x1),
                                         height: size.height)),
                             with: .color(pal.loopFill))
                context.fill(Path(CGRect(x: x1, y: 0,
                                         width: max(0, x2 - x1), height: 5)),
                             with: .color(pal.loopYellow))
            }
            drawGrid(context: context, size: size, end: end)
            // 可见窗音符（二分定位）：选中轨力度色阶，其他轨轨道色淡显
            for note in parsed.notes(from: start, to: end)
            where note.pitch >= rangeLow && note.pitch <= rangeHigh {
                let selected = note.channel == selectedChannel
                let x = CGFloat((note.start - start) * pxPerSecond)
                let w = max(3, CGFloat((note.end - note.start) * pxPerSecond))
                let y = CGFloat(rangeHigh - note.pitch) * rowH
                let rect = CGRect(x: x, y: y + 0.5, width: w,
                                  height: max(2.5, rowH - 1))
                let color = selected
                    ? Palette.velocityColor(note.velocity, dark: pal.isDark)
                    : Palette.channelColor(note.channel, dark: pal.isDark)
                        .opacity(0.28)
                context.fill(Path(roundedRect: rect, cornerRadius: 1.5),
                             with: .color(color))
            }
        }
        .background(pal.laneBG)
    }

    private func drawGrid(context: GraphicsContext, size: CGSize, end: Double) {
        let barSeconds = max(0.05, parsed.seconds(atTick: parsed.ticksPerBar)
                                - parsed.seconds(atTick: 0))
        let beatSeconds = barSeconds / Double(parsed.timeSignatureNumerator)
        let sixteenth = beatSeconds / 4
        let step = sixteenth * pxPerSecond >= 7 ? sixteenth
            : beatSeconds * pxPerSecond >= 7 ? beatSeconds : barSeconds
        var t = floor(start / step) * step
        while t < end {
            let x = CGFloat((t - start) * pxPerSecond)
            let tick = parsed.tick(atSeconds: t)
            let isBar = tick % parsed.ticksPerBar < parsed.ticksPerBeat / 8
            let isBeat = tick % parsed.ticksPerBeat < parsed.ticksPerBeat / 8
            var path = Path()
            path.move(to: CGPoint(x: x, y: 0))
            path.addLine(to: CGPoint(x: x, y: size.height))
            context.stroke(path, with: .color(isBar ? pal.gridBar
                                              : isBeat ? pal.gridBeat
                                              : pal.gridSixteenth),
                           lineWidth: 1)
            t += step
        }
    }
}

/// 力度条区：选中轨可见音符的力度杆（蓝→红）
struct VelocityCanvas: View, Equatable {
    let parsed: ParsedMIDI
    let songKey: String
    let start: Double
    let pxPerSecond: Double
    let selectedChannel: Int
    let pal: Palette

    static func == (lhs: VelocityCanvas, rhs: VelocityCanvas) -> Bool {
        lhs.songKey == rhs.songKey && lhs.start == rhs.start
            && lhs.pxPerSecond == rhs.pxPerSecond
            && lhs.selectedChannel == rhs.selectedChannel
            && lhs.pal.isDark == rhs.pal.isDark
    }

    var body: some View {
        Canvas { context, size in
            let end = start + Double(size.width) / pxPerSecond
            var base = Path()
            base.move(to: CGPoint(x: 0, y: size.height - 0.5))
            base.addLine(to: CGPoint(x: size.width, y: size.height - 0.5))
            context.stroke(base, with: .color(pal.gridBeat), lineWidth: 1)
            for note in parsed.notes(from: start, to: end)
            where note.channel == selectedChannel {
                let x = CGFloat((note.start - start) * pxPerSecond)
                let h = CGFloat(note.velocity) / 127 * (size.height - 8)
                let color = Palette.velocityColor(note.velocity, dark: pal.isDark)
                var stem = Path()
                stem.move(to: CGPoint(x: x, y: size.height))
                stem.addLine(to: CGPoint(x: x, y: size.height - h))
                context.stroke(stem, with: .color(color), lineWidth: 1.6)
                context.fill(Path(ellipseIn: CGRect(
                                x: x - 2, y: size.height - h - 2,
                                width: 4, height: 4)),
                             with: .color(color))
            }
        }
        .background(pal.panel)
        .overlay(alignment: .top) {
            Rectangle().fill(pal.border).frame(height: 1)
        }
    }
}

// MARK: - 卷帘窗三模式（26.4.2）：卷帘 / MIDI 编辑 / 歌词和弦

struct RollWindowView: View {
    @EnvironmentObject private var engine: PlayerEngine
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.colorScheme) private var scheme
    @State private var mode = 0
    @State private var statusText: String?

    var body: some View {
        let pal = Palette(isDark: scheme == .dark)
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Picker("模式", selection: $mode) {
                    Text("钢琴卷帘").tag(0)
                    Text("MIDI 编辑").tag(1)
                    Text("歌词和弦").tag(2)
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 420)
                if let statusText {
                    Text(statusText)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(pal.green)
                        .lineLimit(1)
                }
                Spacer()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            Divider()
            if let parsed = engine.parsed {
                switch mode {
                case 1:
                    MidiEditorView(
                        parsed: parsed,
                        title: engine.currentSong?.title ?? "未命名",
                        onExport: { data, suggestedName in
                            exportEdited(data: data,
                                         name: suggestedName)
                        },
                        onClose: { mode = 0 })
                case 2:
                    ScrollView {
                        LyricsChordsView(
                            parsed: parsed,
                            position: engine.position,
                            pal: pal,
                            moduleNumber: "01",
                            isPlaying: engine.isPlaying,
                            onSeek: { engine.seek(to: $0) })
                            .padding(12)
                    }
                default:
                    PianoRollView()
                }
            } else {
                EmptySongView()
            }
        }
    }

    /// 编辑导出落盘入库：写临时文件后走曲库导入（校验/去重/
    /// 重名加序号都在 LibraryStore），成功回显新曲名。
    private func exportEdited(data: Data, name: String) {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent(name)
        do {
            try data.write(to: tmp, options: .atomic)
            defer { try? FileManager.default.removeItem(at: tmp) }
            if let song = library.importFile(at: tmp) {
                statusText = "已保存到曲库：\(song.title)"
            } else {
                statusText = library.errorMessage
                    ?? "编辑导出失败，请重试"
            }
        } catch {
            statusText = "编辑导出失败：\(error.localizedDescription)"
        }
    }
}
