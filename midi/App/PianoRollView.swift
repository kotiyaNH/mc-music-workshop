import SwiftUI
import UIKit
// 模块化拆分：自 Editors.swift 纯搬移，入口与逻辑不变。

// MARK: - 钢琴卷帘（音高键盘标尺 + 三级网格 + 力度色阶 + 力度条）

struct PianoRollView: View {
    var embedded = false
    @EnvironmentObject private var engine: CorePlayer
    @EnvironmentObject private var playbackClock: PlaybackClock
    @ObservedObject private var selection = CoreChannelSelection.shared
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
                    let rawStart = viewportStart(position: playbackClock.position,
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
                                           selectedChannel: selection.effectiveChannel(in: parsed),
                                           abA: engine.abA, abB: engine.abB,
                                           duration: engine.duration, pal: pal)
                                .equatable()
                                .frame(width: rollWidth, height: rollHeight)
                                if showVelocity {
                                    VelocityCanvas(parsed: parsed,
                                                   songKey: songKey(parsed),
                                                   start: start,
                                                   pxPerSecond: pxPerSecond,
                                                   selectedChannel: selection.effectiveChannel(in: parsed),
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

    private func songKey(_ parsed: CoreParsedMIDI) -> String {
        "\(engine.currentTrack?.id ?? "-")-\(parsed.notes.count)"
    }

    private func quantized(_ start: Double, parsed: CoreParsedMIDI) -> Double {
        let beat = max(0.05, parsed.seconds(atTick: parsed.ticksPerBeat)
                              - parsed.seconds(atTick: 0))
        return floor(start / (beat / 2)) * (beat / 2)
    }

    private func pitchRange(_ parsed: CoreParsedMIDI) -> (low: Int, high: Int) {
        let low = max(0, parsed.minPitch - 2)
        let high = min(127, parsed.maxPitch + 2)
        return (low, max(high, min(127, low + 23)))
    }

    private func toolbar(pal: Palette, parsed: CoreParsedMIDI) -> some View {
        // 窄屏两行：旧版一行塞标题+选轨+说明+双开关+滑杆，
        // 手机上必然溢出截断。ViewThatFits 按实际宽度选版式，
        // 宽屏一行不浪费高度，窄屏自动两行完整显示。
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                if !embedded {
                    ModuleHeader(number: "01", title: "钢琴卷帘", pal: pal)
                }
                TrackPicker()
                Spacer(minLength: 8)
                CompactSwitch(label: "力度条", isOn: $showVelocity,
                                  tint: pal.controlTint).fixedSize()
                CompactSwitch(label: "跟随", isOn: $follow,
                                  tint: pal.controlTint).fixedSize()
                zoomControls(pal: pal, flexible: false)
            }
            .padding(.horizontal, Layout.page)
            .frame(minHeight: 36)
            .fixedSize(horizontal: true, vertical: false)
            VStack(spacing: 2) {
                HStack(spacing: 8) {
                    if !embedded {
                        ModuleHeader(number: "01", title: "钢琴卷帘", pal: pal)
                            .fixedSize()
                    }
                    TrackPicker().layoutPriority(1)
                    Spacer(minLength: 2)
                    CompactSwitch(label: "力度条",
                                  isOn: $showVelocity,
                                  tint: pal.controlTint).fixedSize()
                    CompactSwitch(label: "跟随", isOn: $follow,
                                  tint: pal.controlTint).fixedSize()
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
            CompactSlider(value: $pxPerSecond, range: 15...260,
                          tint: pal.controlTint)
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
    @EnvironmentObject private var engine: CorePlayer
    @EnvironmentObject private var playbackClock: PlaybackClock
    @ObservedObject private var selection = CoreChannelSelection.shared

    var body: some View {
        let count = range.high - range.low + 1
        let rowH = height / CGFloat(count)
        let channel = selection.effectiveChannel(in: engine.parsed)
        let activePitches = Set(engine.parsed?
            .activeNotes(atSeconds: playbackClock.position)
            .filter { $0.channel == channel }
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
                if pitch % 12 == 0 {
                    // C 标签（D5）：行高 <8 不整列消失，
                    // 按八度抽稀保留；y 钳进画布防
                    // 顶/底行被裁
                    let octaveStep = rowH >= 14 ? 1
                        : rowH >= 7 ? 2 : 3
                    if (pitch / 12) % octaveStep == 0 {
                        let labelY = min(
                            max(6, y + rowH / 2),
                            max(6, size.height - 6))
                        context.draw(Text("C\(pitch / 12 - 1)")
                                        .font(.system(size: 9, weight: .semibold,
                                                      design: .monospaced))
                                        // 激活键 accent 底（深色近白）必须
                                        // onAccent 字，旧版白字白底看不见
                                        .foregroundColor(active ? pal.onAccent
                                                         : pal.keyLabel),
                                     at: CGPoint(x: size.width - 3, y: labelY),
                                     anchor: .trailing)
                    }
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
                engine.audition(pitch: pitch, channel: channel)
            }
        })
    }
}

/// 卷帘静态画布：三级网格 + 灰色循环区 + 力度灰阶音符（只画可见窗）
struct RollCanvas: View, Equatable {
    let parsed: CoreParsedMIDI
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
            // 可见窗音符（二分定位）：选中轨力度色阶，其他轨轨道色淡显。
            // 像素列聚合封顶：卷帘份额 2800（+力度 800+
            // 键盘/网格 <4000/帧）；未超限逐音原样画。
            // row 打包 pitch*32+channel（channel<16 不串），
            // 聚合后仍能分选中轨/其他轨与音高行。
            var items: [DrawCell] = []
            for note in parsed.notesOverlapping(from: start, to: end)
            where note.pitch >= rangeLow && note.pitch <= rangeHigh {
                items.append(DrawCell(
                    minX: (note.start - start) * pxPerSecond,
                    maxX: (note.end - start) * pxPerSecond,
                    row: note.pitch * 32 + note.channel,
                    velocity: note.velocity,
                    selected: note.channel == selectedChannel,
                    count: 1))
            }
            let cells = PixelColumnAggregation.aggregate(
                items, width: Double(size.width), budget: 2800)
            for cell in cells {
                let pitch = cell.row / 32
                let channel = cell.row % 32
                let x = CGFloat(cell.minX)
                let w = max(3, CGFloat(cell.maxX - cell.minX))
                let y = CGFloat(rangeHigh - pitch) * rowH
                let rect = CGRect(x: x, y: y + 0.5, width: w,
                                  height: max(2.5, rowH - 1))
                let color = cell.selected
                    ? Palette.velocityColor(cell.velocity,
                                            dark: pal.isDark)
                    : Palette.channelColor(channel,
                                           dark: pal.isDark)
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
    let parsed: CoreParsedMIDI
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
            // 力度杆像素列聚合：份额 800，同列取最大
            // 力度（峰值不被弱音盖掉）；未超限逐音原样。
            var items: [DrawCell] = []
            for note in parsed.notesOverlapping(from: start, to: end)
            where note.channel == selectedChannel {
                let x = (note.start - start) * pxPerSecond
                items.append(DrawCell(
                    minX: x, maxX: x, row: 0,
                    velocity: note.velocity,
                    selected: true, count: 1))
            }
            let cells = PixelColumnAggregation.aggregate(
                items, width: Double(size.width), budget: 800)
            for cell in cells {
                let x = CGFloat(cell.minX)
                let h = CGFloat(cell.velocity) / 127
                    * (size.height - 8)
                let color = Palette.velocityColor(cell.velocity,
                                                  dark: pal.isDark)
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
