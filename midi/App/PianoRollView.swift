import SwiftUI
import UIKit
// 模块化拆分：自 Editors.swift 纯搬移，入口与逻辑不变。

// MARK: - 钢琴卷帘（音高键盘标尺 + 三级网格 + 力度色阶 + 力度条）

struct PianoRollView: View {
    var embedded = false
    @EnvironmentObject private var engine: CorePlayer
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
                Toggle("力度条", isOn: $showVelocity)
                    .toggleStyle(.switch).controlSize(.mini)
                    .tint(pal.controlTint)
                    .font(.system(size: 11)).fixedSize()
                Toggle("跟随", isOn: $follow)
                    .toggleStyle(.switch).controlSize(.mini)
                    .tint(pal.controlTint)
                    .font(.system(size: 11)).fixedSize()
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
                    Toggle("力度条", isOn: $showVelocity)
                        .toggleStyle(.switch).controlSize(.mini)
                        .tint(pal.controlTint)
                        .font(.system(size: 11)).fixedSize()
                    Toggle("跟随", isOn: $follow)
                        .toggleStyle(.switch).controlSize(.mini)
                        .tint(pal.controlTint)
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
                .tint(pal.controlTint)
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
    @ObservedObject private var selection = CoreChannelSelection.shared

    var body: some View {
        let count = range.high - range.low + 1
        let rowH = height / CGFloat(count)
        let channel = selection.effectiveChannel(in: engine.parsed)
        let activePitches = Set(engine.parsed?
            .activeNotes(atSeconds: engine.position)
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
                if pitch % 12 == 0, rowH >= 8 {
                    context.draw(Text("C\(pitch / 12 - 1)")
                                    .font(.system(size: 9, weight: .semibold,
                                                  design: .monospaced))
                                    // 激活键 accent 底（深色近白）必须
                                    // onAccent 字，旧版白字白底看不见
                                    .foregroundColor(active ? pal.onAccent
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
            // 可见窗音符（二分定位）：选中轨力度色阶，其他轨轨道色淡显
            for note in parsed.notes(
                from: start - parsed.maxNoteDuration, to: end)
            where note.end > start
                && note.pitch >= rangeLow && note.pitch <= rangeHigh {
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
            for note in parsed.notes(
                from: start - parsed.maxNoteDuration, to: end)
            where note.end > start && note.channel == selectedChannel {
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
    @EnvironmentObject private var engine: CorePlayer
    @EnvironmentObject private var library: CoreLibrary
    @Environment(\.colorScheme) private var scheme
    @State private var mode = 0
    @State private var statusText: String?
    /// 状态语义：成功绿、失败红、提示灰（26.4.6 P0-2，
    /// 旧版失败也绿字）。
    @State private var statusKind: StatusKind = .info
    /// 当前编辑器注册的拦截动作（切模式/换歌确认用，P0-3）。
    @State private var editorActions: MidiEditorActions?
    @State private var editorActionsSongID: String?
    @State private var pendingMode: Int?
    @State private var showSongChangeConfirm = false
    /// 编辑器快照（曲目标识/标题/解析结果）：编辑中换歌且 dirty
    /// 时不立即跟随，先弹确认；取消则继续编辑旧曲（草稿已存），
    /// 导出/放弃后才采纳新曲。`.id(snapshotID)` 强制换歌重建
    /// 编辑状态，防 @StateObject 初值只生效一次串曲（P0-1）。
    @State private var editorSongID: String?
    @State private var editorTitle = "未命名"
    @State private var editorParsed: CoreParsedMIDI?

    private enum StatusKind { case success, error, info }

    var body: some View {
        let pal = Palette(isDark: scheme == .dark)
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Picker("模式", selection: Binding(
                    get: { mode },
                    set: { requestMode($0) })) {
                    Text("钢琴卷帘").tag(0)
                    Text("MIDI 编辑").tag(1)
                    Text("歌词和弦").tag(2)
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 420)
                if let statusText {
                    Text(statusText)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(statusColor(pal))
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
                    // 快照未就绪（首帧）时用当前曲兜底，onAppear
                    // 采纳快照后 .id 不变、编辑状态不重建。
                    MidiEditorView(
                        parsed: editorParsed ?? parsed,
                        title: editorSongID == nil
                            ? (engine.currentTrack.map {
                                library.displayTitle(for: $0)
                            } ?? "未命名")
                            : editorTitle,
                        songID: editorSongID
                            ?? engine.currentTrack?.id ?? "",
                        onExport: { data, suggestedName in
                            exportEdited(data: data,
                                         name: suggestedName)
                        },
                        onClose: { requestMode(0) },
                        onRegisterActions: { songID, actions in
                            if let actions {
                                editorActions = actions
                                editorActionsSongID = songID
                            } else if editorActionsSongID == songID {
                                editorActions = nil
                                editorActionsSongID = nil
                            }
                        })
                    .id(editorSongID ?? engine.currentTrack?.id ?? "-")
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
        .confirmationDialog(
            "有未保存改动",
            isPresented: Binding(
                get: { pendingMode != nil },
                set: { if !$0 { pendingMode = nil } }),
            titleVisibility: .visible) {
            Button("导出保存") {
                let target = pendingMode ?? 0
                pendingMode = nil
                // 导出失败留在编辑器，dirty 与草稿保留
                if editorActions?.export() == true {
                    adoptCurrentSong(clearStatus: false)
                    mode = target
                }
            }
            Button("放弃改动", role: .destructive) {
                let target = pendingMode ?? 0
                pendingMode = nil
                editorActions?.discard()
                adoptCurrentSong()
                mode = target
            }
            Button("取消", role: .cancel) { pendingMode = nil }
        } message: {
            Text("切换模式前如何处理未导出的改动？草稿已自动保存，放弃将删除草稿。")
        }
        .confirmationDialog(
            "已切换曲目，编辑器有未保存改动",
            isPresented: $showSongChangeConfirm,
            titleVisibility: .visible) {
            Button("导出保存旧曲") {
                if editorActions?.export() == true {
                    adoptCurrentSong(clearStatus: false)
                }
            }
            Button("放弃旧曲改动", role: .destructive) {
                editorActions?.discard()
                adoptCurrentSong()
            }
            Button("继续编辑旧曲", role: .cancel) {
                statusText = "继续编辑旧曲（草稿已自动保存），当前播放为新曲"
                statusKind = .info
            }
        } message: {
            Text("旧曲改动尚未导出。导出/放弃后编辑器切换到新曲；继续编辑则保留旧曲编辑器。")
        }
        .onAppear {
            if editorSongID == nil { adoptCurrentSong() }
        }
        .onChange(of: engine.currentTrack?.id) { _, _ in
            handleSongChange()
        }
    }

    private func statusColor(_ pal: Palette) -> Color {
        switch statusKind {
        case .success: return pal.green
        case .error: return pal.danger
        case .info: return pal.secondary
        }
    }

    /// 切模式拦截：离开编辑器且 dirty 先确认（P0-3）。
    private func requestMode(_ newMode: Int) {
        guard newMode != mode else { return }
        if mode == 1, editorActions?.isDirty() == true {
            pendingMode = newMode
            return
        }
        if newMode == 1 { adoptCurrentSong() }
        statusText = nil
        mode = newMode
    }

    /// 换歌拦截：编辑中且 dirty 不采纳新曲，先确认（P0-1/P0-3）；
    /// 其余情况立即采纳，编辑器靠 .id(songID) 重建。
    private func handleSongChange() {
        guard editorSongID != engine.currentTrack?.id else {
            statusText = nil
            return
        }
        if mode == 1, editorActions?.isDirty() == true {
            showSongChangeConfirm = true
        } else {
            adoptCurrentSong()
        }
    }

    private func adoptCurrentSong(clearStatus: Bool = true) {
        editorSongID = engine.currentTrack?.id
        editorTitle = engine.currentTrack.map {
            library.displayTitle(for: $0)
        } ?? "未命名"
        editorParsed = engine.parsed
        if clearStatus { statusText = nil }
    }

    /// 编辑导出落盘入库：写临时文件后走 CoreLibrary 导入
    /// （校验/去重/重名加序号都在曲库）。文件名先消毒防
    /// 路径穿越，返回是否真的成功，失败保留 dirty（P0-2）。
    @discardableResult
    private func exportEdited(data: Data, name: String) -> Bool {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                MidiExportFileName.sanitizedFileName(name))
        do {
            try data.write(to: tmp, options: .atomic)
            defer { try? FileManager.default.removeItem(at: tmp) }
            if let track = library.importFile(at: tmp) {
                statusText = "已保存到曲库：\(library.displayTitle(for: track))"
                statusKind = .success
                return true
            }
            statusText = library.errorMessage ?? "编辑导出失败，请重试"
            statusKind = .error
            return false
        } catch {
            statusText = "编辑导出失败：\(error.localizedDescription)"
            statusKind = .error
            return false
        }
    }
}
