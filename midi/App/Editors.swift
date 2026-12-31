import SwiftUI
import UIKit

// MARK: - 共用小件

struct EmptySongView: View {
    @EnvironmentObject private var ui: UIState
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let pal = Palette(isDark: scheme == .dark)
        // 空状态模块总览：主卡（选曲/导入）+ bento 模块网格
        // 填满屏，不再一张小卡悬在顶部、中部大面积空白。
        ScrollView {
            VStack(alignment: .leading, spacing: NativeLayout.gap) {
                hero(pal: pal)
                BentoGrid(items: overviewItems, pal: pal)
            }
            .padding(.horizontal, NativeLayout.margin)
            .padding(.top, 12)
            .padding(.bottom, 16)
            .frame(maxWidth: 900)
            .frame(maxWidth: .infinity)
        }
        .scrollContentBackground(.hidden)
    }

    private func hero(pal: Palette) -> some View {
        ModuleCard(number: "01", title: "曲目", pal: pal,
                   entranceIndex: 0) {
            VStack(alignment: .leading, spacing: 10) {
                Image(systemName: "music.note")
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(pal.text)
                Text("未打开曲目")
                    .scaledFont(size: 26, weight: .heavy, relativeTo: .title)
                    .foregroundStyle(pal.text)
                Text("从曲库选一首，或导入 MIDI 开始")
                    .scaledFont(size: 13, relativeTo: .subheadline)
                    .foregroundStyle(pal.secondary)
                HStack(spacing: 8) {
                    actionButton(title: "打开曲库", icon: "folder",
                                 primary: true, pal: pal) {
                        ui.requestNav(.library)
                    }
                    actionButton(title: "导入 MIDI",
                                 icon: "square.and.arrow.down",
                                 primary: false, pal: pal) {
                        ui.requestImport(.midi)
                    }
                }
                .padding(.top, 4)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 8)
        }
    }

    private func actionButton(title: String, icon: String,
                              primary: Bool, pal: Palette,
                              action: @escaping () -> Void)
        -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .scaledFont(size: 13, weight: .semibold, relativeTo: .subheadline)
                .foregroundStyle(primary ? pal.onAccent : pal.text)
                .padding(.horizontal, 16).frame(minHeight: 44)
                .background(primary ? pal.playGreen : pal.panelAlt,
                            in: Capsule())
                .overlay(Capsule().stroke(
                    primary ? Color.clear : pal.border, lineWidth: 1))
                .contentShape(Capsule())
        }
        .buttonStyle(PressScaleButtonStyle())
    }

    private var overviewItems: [BentoItem] {
        [
            BentoItem(icon: "folder", title: "曲库",
                      subtitle: "选曲播放") { ui.requestNav(.library) },
            BentoItem(icon: "cube.box", title: "MC 工坊",
                      subtitle: "导出命令方块音乐") {
                ui.requestNav(.workshop)
            },
            BentoItem(icon: "waveform", title: "音色",
                      subtitle: "音色库与预设") {
                ui.requestNav(.soundFont)
            },
            BentoItem(icon: "music.note.list", title: "五线谱",
                      subtitle: "乐谱查看") { ui.requestNav(.score) },
            BentoItem(icon: "gearshape", title: "设置",
                      subtitle: "外观与播放") {
                ui.requestNav(.settings)
            },
            BentoItem(icon: "questionmark.circle", title: "说明",
                      subtitle: "使用帮助") { ui.showHelp = true },
        ]
    }
}

struct TrackPicker: View {
    @EnvironmentObject private var engine: CorePlayer
    @ObservedObject private var selection = CoreChannelSelection.shared
    var body: some View {
        if let parsed = engine.parsed {
            Menu {
                ForEach(parsed.channels) { info in
                    Button {
                        selection.channel = info.channel
                    } label: {
                        Label("\(info.channel + 1). \(coreNBMappingLabel(info))",
                              systemImage: selection.effectiveChannel(in: parsed) == info.channel
                                ? "checkmark" : "music.note")
                    }
                }
            } label: {
                let current = parsed.channels.first {
                    $0.channel == selection.effectiveChannel(in: parsed)
                }
                Label(current.map { "\($0.channel + 1). \(coreInstrumentName($0))" } ?? "轨道",
                      systemImage: "chevron.up.chevron.down")
                    .scaledFont(size: 11, weight: .medium, relativeTo: .caption)
                    .keyText(minScale: 0.8)
                    // 选轨命中补齐：行高 36+扩 4=44
                    .padding(.horizontal, 4)
                    .frame(minHeight: 36)
                    .contentShape(Rectangle())
                    .expandedTouchTarget(vertical: 4)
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
    /// 拖动预览时刻：非 nil 时播放头钉在手指下
    /// 1:1 跟手（松手才真 seek，防逐帧重建播放器）
    var overrideTime: Double? = nil
    /// 只观察时钟：播放头 15fps 只重绘本 Canvas
    @EnvironmentObject private var clock: PlaybackClock
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let pal = Palette(isDark: scheme == .dark)
        Canvas { context, size in
            let x = CGFloat(((overrideTime ?? clock.position)
                             - start) * pxPerSecond)
            guard x >= -2, x <= size.width + 2 else { return }
            var path = Path()
            path.move(to: CGPoint(x: x, y: 0))
            path.addLine(to: CGPoint(x: x, y: size.height))
            context.stroke(path, with: .color(pal.playhead),
                           lineWidth: overrideTime == nil ? 2 : 3)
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

/// ProjectView 工具栏胶囊：与 ChipButtonStyle 同视觉，
/// 仅横向内距可调——极窄档收内距给 A/B 留固定宽，
/// 标签 fixedSize 防被 HStack 压缩成空椭圆裁字
/// （真机横屏左栏窄时 A/B 文字被裁没）。
/// 改 ChipButtonStyle 视觉时同步这里。
private struct ProjectChipButtonStyle: ButtonStyle {
    let pal: Palette
    var horizontalPadding: CGFloat = 10
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaledFont(size: 12, weight: .medium, relativeTo: .footnote)
            .foregroundStyle(pal.text)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, horizontalPadding)
            .frame(minHeight: Layout.chipHeight)
            // 拆套娃：A/B 纯文字，不再颗颗胶囊底
            .contentShape(Rectangle())
            // chip 视觉 32 高，命中扩到 44（同 ChipButtonStyle）
            .expandedTouchTarget(vertical: 6)
            .scaleEffect(configuration.isPressed
                         ? 0.96 : 1)
    }
}

struct ProjectView: View {
    /// 播放页内嵌：面板头已有标题，跳过曲名大头防重复挤轨道区
    var embedded = false
    @EnvironmentObject private var engine: CorePlayer
    @EnvironmentObject private var clock: PlaybackClock
    @EnvironmentObject private var library: CoreLibrary
    @ObservedObject private var selection = CoreChannelSelection.shared
    @EnvironmentObject private var ui: UIState
    /// 音量拖动预览：松手才提交（真实乐器重建防逐帧）。
    @State private var previewVolumes: [Int: Float] = [:]
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.verticalSizeClass) private var vSizeClass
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
    /// 标尺纵拖拒绝：纵向主导整段不 scrub/seek
    @State private var rulerRejected = false
    /// 标尺拖动预览时刻（播放头跟手，松手 seek）
    @State private var scrubTime: Double?
    /// 最近一次捏合结束时刻：标尺 drag 在捏合后松手不误 seek
    @State private var lastPinchEnd: Double = 0
    /// 每条轨道独立高度（通道号→pt，JSON 存 AppStorage）；
    /// 没调过的轨道用均分默认高。拖动中走 live 值，
    /// 松手才落盘，防逐帧写 UserDefaults。
    @AppStorage("dawTrackHeightsV1")
    private var trackHeightsJSON = ""
    @State private var liveTrackHeights: [Int: CGFloat] = [:]
    @State private var resizingChannel: Int?
    @State private var resizeBaseHeight: CGFloat = 0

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
            GeometryReader { outer in
                // 矮高判定用容器实高（竖屏上下分屏
                // 拖矮也算），横屏 verticalSizeClass
                // 必紧凑；工具栏宽分级、头条与行高
                // 共用这一档，尺寸只此一处来源。
                let compactHeight =
                    vSizeClass == .compact
                    || outer.size.height < 360
                VStack(spacing: 0) {
                    if sizeClass == .compact, !embedded {
                        songHeader(pal: pal, parsed: parsed,
                                   compact: compactHeight)
                    }
                    toolbar(pal: pal, parsed: parsed,
                            width: outer.size.width,
                            compact: compactHeight,
                            // 曲名头已显示轨数/时长时工具栏
                            // 不再重复（D3 去重）
                            showCounts: embedded
                                || sizeClass != .compact)
                    Divider()
                    if channels.isEmpty {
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
                        // 音轨头横放上面、轨道下面铺满
                        // （用户确认）：头不再占左侧整列，
                        // lane 吃满全宽；头条横向滚动一排
                        // 矮高/横屏紧凑档：头条常规 54（卡高
                        // 46）→紧凑 44、lane
                        // 行高下限 50/56→28，且优先按可用高
                        // 均分恰好铺满（均分在下限…140 间
                        // 直接取均分），不再被下限顶出裁切/
                        // 被迫滚动；轨多到均分 <28 才下限滚动。
                        // 常规档公式与旧版等价（下限 50/56）。
                        let headStripHeight: CGFloat =
                            compactHeight ? 44 : 54
                        // 少轨行高适度拉伸但封顶 140：旧代码
                        // 封顶 420（注释写 140 没落地），
                        // 1~2 轨 lane 撑满整屏大片空白、
                        // 音符纵向拉成细线。封顶后少轨
                        // lane 贴顶、卡内余白在底部。
                        let baseRow: CGFloat = compactHeight ? 28
                            : (geo.size.width < 560 ? 50 : 56)
                        // 逐轨高钳制下限跟档：紧凑 28 /
                        // 常规 36。旧版 clamp 恒 36，
                        // 紧凑均分 28 被顶回 36、总高
                        // 超可用高被迫滚动。
                        let trackFloor: CGFloat =
                            compactHeight ? 28 : 36
                        let avail = max(0, geo.size.height
                                        - 22 - headStripHeight - 8)
                        let fitRow = channels.isEmpty ? baseRow
                            : avail / CGFloat(channels.count)
                        // 行高取整：分屏拖动时小数行高让
                        // lane Canvas 每帧全重绘抽搐
                        // iPhone Air 高屏（420×912）面板
                        // 内容高约 335，单轨封顶 140
                        // lane 下方留 80+ 空白（真机图）；
                        // 内嵌封顶放宽到填满可用高，
                        // 独立窗保留 140 防细线拉伸。
                        let rowHeight = min(
                            embedded ? 320 : 140, max(
                                baseRow, fitRow.rounded()))
                        // 每条轨道上下可调：各自高度
                        // （拖底边把手），没调过用均分默认
                        let rowHeights = effectiveHeights(
                            channels: channels,
                            defaultHeight: rowHeight,
                            floor: trackFloor)
                        let totalLaneHeight = rowHeights
                            .reduce(0, +)
                        // lane 宽 = 容器宽扣卡左右边距
                        // 16*2（与工具栏 dawMargin 对齐，
                        // 旧卡边距 4 时 lane 贴边、工具栏
                        // 文字却在 16 处，左右不对齐）；
                        // 下限只防除零/负宽。
                        let laneWidth = max(
                            24, geo.size.width
                                - (embedded ? 0
                                   : DesignTokens
                                       .dawMargin * 2))
                        let visibleSeconds = Double(laneWidth) / pxPerSecond
                        let rawStart = viewportStart(position: clock.position,
                                                     duration: engine.duration,
                                                     visibleSeconds: visibleSeconds,
                                                     follow: follow,
                                                     manualStart: manualStart)
                        // 画布起点量化到拍免每帧重绘，但显示
                        // 起点用原始值、画布靠 offset 平滑补齐：
                        // 旧版播放头每拍跳一格不跟手（真机）
                        let start = follow ? quantized(rawStart, parsed: parsed)
                                           : rawStart
                        let displayStart = rawStart
                        let canvasShift = CGFloat(
                            (start - displayStart) * pxPerSecond)
                        let beatPad = CGFloat(
                            max(0.05, parsed.seconds(
                                atTick: parsed.ticksPerBeat)
                                - parsed.seconds(atTick: 0))
                            * pxPerSecond) + 2
                        VStack(spacing: 0) {
                            headers(pal: pal, channels: channels,
                                    height: headStripHeight)
                            ruler(pal: pal, parsed: parsed,
                                  laneWidth: laneWidth, start: start,
                                  displayStart: displayStart,
                                  canvasShift: canvasShift,
                                  beatPad: beatPad)
                            ScrollView(.vertical) {
                                    ZStack(alignment: .topLeading) {
                                        LanesCanvas(
                                            parsed: parsed,
                                            channels: channels,
                                            songKey: songKey(parsed),
                                            fragments: fragments,
                                            start: start,
                                            pxPerSecond: pxPerSecond,
                                            rowHeights: rowHeights,
                                            selectedChannel: selection.effectiveChannel(in: parsed),
                                            dimmed: coreEffectiveMuted(engine),
                                            abA: engine.abA, abB: engine.abB,
                                            duration: engine.duration,
                                            pal: pal)
                                        .equatable()
                                        .frame(width: laneWidth + beatPad,
                                               height: totalLaneHeight)
                                        .offset(x: canvasShift)
                                        if let dragChannel,
                                           let row = channels.firstIndex(
                                               where: { $0.channel == dragChannel }) {
                                            Rectangle()
                                                .fill(pal.accent.opacity(0.08))
                                                .overlay(Rectangle().stroke(
                                                    pal.borderStrong, lineWidth: 1))
                                                .frame(width: laneWidth,
                                                       height: rowHeights[row])
                                                .offset(y: rowOffset(
                                                    row, heights: rowHeights))
                                                .allowsHitTesting(false)
                                        }
                                        PlayheadOverlay(
                                            start: displayStart,
                                            pxPerSecond: pxPerSecond,
                                            overrideTime: scrubTime)
                                            .frame(width: laneWidth,
                                                   height: totalLaneHeight)
                                        // 每条轨道底边把手：
                                        // 上下拖单独调这条轨高。
                                        // 命中高 44 以底边为中心
                                        // （±22）；最小行高 28/36
                                        // 时相邻把手带重叠，靠
                                        // zIndex 行序定胜负（后行
                                        // 在上），且行高下限 >22
                                        // 保每条可见把手线本身
                                        // 不被邻行把手带盖住。
                                        ForEach(Array(channels.enumerated()),
                                                id: \.element.channel) { row, info in
                                            trackResizeHandle(
                                                pal: pal, info: info,
                                                height: rowHeights[row],
                                                floor: trackFloor)
                                                .frame(width: laneWidth,
                                                       height: 44)
                                                .offset(y: rowOffset(
                                                    row, heights: rowHeights)
                                                    + rowHeights[row] - 22)
                                                .zIndex(Double(row))
                                        }
                                    }
                                    .frame(width: laneWidth,
                                           alignment: .topLeading)
                                    .clipped()
                                    .contentShape(Rectangle())
                                    // simultaneous：纵向滚动仍交给 ScrollView，
                                    // 横向预览/长按移轨时再 scrollDisabled 锁定
                                    .simultaneousGesture(laneDrag(
                                        start: displayStart,
                                        laneWidth: laneWidth,
                                        rowHeights: rowHeights, channels: channels))
                                    .simultaneousGesture(pinchGesture(
                                        start: displayStart,
                                        laneWidth: laneWidth))
                            }
                            .scrollDisabled(gesture.armed
                                            || gesture.axis == .horizontal
                                            || pinchBase != nil
                                            || resizingChannel != nil)
                        }
                        .frame(maxWidth: .infinity,
                               maxHeight: .infinity,
                               alignment: .top)
                        // 拆套娃：撤内层圆角卡+描边，
                        // lane 平铺满宽（内嵌贴边，
                        // 独立窗保留 DAW 边距）
                        .padding(.horizontal, embedded
                                 ? 0 : DesignTokens.dawMargin)
                        .padding(.vertical, 4)
                        .moduleEntrance(1)
                    }
                }
                .frame(width: outer.size.width,
                       height: outer.size.height)
            }
            .sheet(isPresented: Binding(
                get: { contextChannel != nil },
                set: { if !$0 { contextChannel = nil } })) {
                if let channel = contextChannel,
                   let info = parsed.channels.first(
                       where: { $0.channel == channel }) {
                    TrackContextSheet(info: info)
                        .gradientBlurAppear()
                }
            }
            .onAppear { rebuildFragmentsIfNeeded(parsed) }
            .onChange(of: engine.currentTrack?.id) { _, _ in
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

    private func orderedChannels(_ parsed: CoreParsedMIDI) -> [CoreChannelInfo] {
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

    // MARK: - 每条轨道上下可调（独立高度）

    /// 单轨高度钳制：下限跟档（紧凑 28 /
    /// 常规 36，调用方传 floor），上限防一条
    /// 轨吃掉整屏（iPhone Air 面板内可滚）。
    private func clampTrackHeight(_ h: CGFloat,
                                  floor: CGFloat) -> CGFloat {
        min(360, max(floor, h.rounded()))
    }

    private func storedHeights() -> [Int: CGFloat] {
        guard let data = trackHeightsJSON.data(using: .utf8),
              let raw = try? JSONDecoder().decode(
                [String: Double].self, from: data)
        else { return [:] }
        var result: [Int: CGFloat] = [:]
        for (key, value) in raw {
            if let channel = Int(key) {
                // 存储下限取紧凑档 28：常规档读
                // 到 28 存值只在显示时钳到 36，
                // 不毁掉紧凑档存下的高度。
                result[channel] = clampTrackHeight(
                    CGFloat(value), floor: 28)
            }
        }
        return result
    }

    private func effectiveHeights(channels: [CoreChannelInfo],
                                  defaultHeight: CGFloat,
                                  floor: CGFloat) -> [CGFloat] {
        let stored = storedHeights()
        return channels.map {
            clampTrackHeight(liveTrackHeights[$0.channel]
                             ?? stored[$0.channel]
                             ?? defaultHeight,
                             floor: floor)
        }
    }

    private func persistTrackHeight(channel: Int, height: CGFloat,
                                    floor: CGFloat) {
        var stored = storedHeights()
        stored[channel] = clampTrackHeight(height,
                                           floor: floor)
        let raw = Dictionary(uniqueKeysWithValues:
            stored.map { (String($0.key), Double($0.value)) })
        if let data = try? JSONEncoder().encode(raw),
           let text = String(data: data, encoding: .utf8) {
            trackHeightsJSON = text
        }
    }

    private func resetTrackHeight(channel: Int) {
        var stored = storedHeights()
        stored[channel] = nil
        liveTrackHeights[channel] = nil
        let raw = Dictionary(uniqueKeysWithValues:
            stored.map { (String($0.key), Double($0.value)) })
        if let data = try? JSONEncoder().encode(raw),
           let text = String(data: data, encoding: .utf8) {
            trackHeightsJSON = text
        }
    }

    private func rowOffset(_ row: Int, heights: [CGFloat]) -> CGFloat {
        heights.prefix(row).reduce(0, +)
    }

    private func rowIndex(atY y: CGFloat, heights: [CGFloat]) -> Int {
        var acc: CGFloat = 0
        for (row, h) in heights.enumerated() {
            if y < acc + h { return row }
            acc += h
        }
        return max(0, heights.count - 1)
    }

    /// 轨道底边把手：整宽 44 命中（底边为中心
    /// ±22）、居中短线示意；上下拖 1:1 调这条
    /// 轨（钳制下限 floor 跟档），双击回默认，
    /// 无障碍可增减。global 坐标防把手跟随自身高度反馈。
    private func trackResizeHandle(pal: Palette,
                                   info: CoreChannelInfo,
                                   height: CGFloat,
                                   floor: CGFloat) -> some View {
        let active = resizingChannel == info.channel
        return ZStack {
            Color.clear
            Capsule()
                .fill(active ? pal.accent
                      : pal.secondary.opacity(0.55))
                .frame(width: active ? 56 : 40, height: 4)
        }
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 2,
                             coordinateSpace: .global)
            .onChanged { value in
                if resizingChannel != info.channel {
                    resizingChannel = info.channel
                    resizeBaseHeight = height
                    cancelLongPress()
                }
                liveTrackHeights[info.channel] =
                    clampTrackHeight(resizeBaseHeight
                                     + value.translation.height,
                                     floor: floor)
            }
            .onEnded { _ in
                if let live = liveTrackHeights[info.channel] {
                    persistTrackHeight(channel: info.channel,
                                       height: live,
                                       floor: floor)
                }
                liveTrackHeights[info.channel] = nil
                resizingChannel = nil
            })
        .onTapGesture(count: 2) {
            resetTrackHeight(channel: info.channel)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("轨道 \(info.channel + 1) 高度")
        .accessibilityValue("\(Int(height)) 点")
        .accessibilityAdjustableAction { direction in
            let delta: CGFloat = direction == .increment ? 12 : -12
            persistTrackHeight(channel: info.channel,
                               height: height + delta,
                               floor: floor)
        }
    }

    // MARK: - lane 手势（点按 seek / 滑动预览 / 长按移轨 / 长按菜单 / 捏合）

    private func laneDrag(start: Double, laneWidth: CGFloat,
                          rowHeights: [CGFloat],
                          channels: [CoreChannelInfo]) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                laneDragChanged(value, start: start, laneWidth: laneWidth,
                                rowHeights: rowHeights, channels: channels)
            }
            .onEnded { value in
                laneDragEnded(value, rowHeights: rowHeights, channels: channels)
            }
    }

    private func laneDragChanged(_ value: DragGesture.Value, start: Double,
                                 laneWidth: CGFloat, rowHeights: [CGFloat],
                                 channels: [CoreChannelInfo]) {
        if pinchBase != nil {
            gesture.suppress = true
            return
        }
        if !gesture.active {
            gesture = LaneGestureState(active: true,
                                       startLocation: value.startLocation,
                                       baseStart: start)
            scheduleLongPress(at: value.startLocation,
                              rowHeights: rowHeights, channels: channels)
        }
        if resizingChannel != nil { gesture.suppress = true }
        guard !gesture.suppress else { return }
        let dx = value.translation.width
        let dy = value.translation.height
        if gesture.armed {
            // 长按到时后拖动 = 移动音轨顺序（实时改序）
            if hypot(dx, dy) > 8 {
                gesture.reordered = true
                reorderDrag(toY: value.location.y,
                            rowHeights: rowHeights, channels: channels)
            }
            return
        }
        if gesture.axis == nil, hypot(dx, dy) > 6 {
            // 方向锁定：横向=时间轴预览，纵向=交给 ScrollView 滚音轨
            gesture.axis = abs(dx) >= abs(dy) ? .horizontal : .vertical
            cancelLongPress()
        }
        if gesture.axis == .horizontal {
            follow = false
            // 扣掉方向锁定阈值：旧版过阈值后整段
            // 位移一次生效，画面跳一截不跟手；
            // 阈值 10→6 减恒滞后，方向判定仍稳。
            let effDx = dx - (dx >= 0 ? 6 : -6)
            let visible = Double(laneWidth) / pxPerSecond
            manualStart = min(max(0, engine.duration - visible),
                              max(0, gesture.baseStart
                                  - Double(effDx) / pxPerSecond))
        }
    }

    private func laneDragEnded(_ value: DragGesture.Value,
                               rowHeights: [CGFloat],
                               channels: [CoreChannelInfo]) {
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
            // 点按任意位置 = 进度跳到该处，并选中所在音轨；
            // 落在轨道底边把手带（底边上方 22 内，
            // 与 44 命中带同宽）不 seek（那是调高区）；
            // 最小行高 28 时行顶仍留 6pt 可点 seek。
            let row = rowIndex(atY: finished.startLocation.y, heights: rowHeights)
            let rowBottom = rowOffset(row, heights: rowHeights)
                + (rowHeights.indices.contains(row) ? rowHeights[row] : 0)
            if abs(finished.startLocation.y - rowBottom) <= 22 { return }
            if channels.indices.contains(row) {
                selection.channel = channels[row].channel
            }
            engine.seek(to: finished.baseStart
                        + Double(finished.startLocation.x) / pxPerSecond)
        }
        // 横向滑动预览：manualStart 已更新，停在预览位置；
        // 点工具栏「跟随」可回到播放头跟随。
    }

    private func scheduleLongPress(at location: CGPoint,
                                   rowHeights: [CGFloat],
                                   channels: [CoreChannelInfo]) {
        cancelLongPress()
        let row = rowIndex(atY: location.y, heights: rowHeights)
        guard channels.indices.contains(row) else { return }
        let channel = channels[row].channel
        let work = DispatchWorkItem {
            Task { @MainActor in
                // 到时仍按着且没滑动/没捏合才算长按
                guard gesture.active, !gesture.suppress, gesture.axis == nil
                else { return }
                gesture.armed = true
                dragChannel = channel
                selection.channel = channel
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

    private func reorderDrag(toY y: CGFloat, rowHeights: [CGFloat],
                             channels: [CoreChannelInfo]) {
        guard let dragChannel else { return }
        var order = channelOrder.isEmpty
            ? channels.map(\.channel) : channelOrder
        guard let from = order.firstIndex(of: dragChannel) else { return }
        let target = min(order.count - 1, max(0, rowIndex(atY: y, heights: rowHeights)))
        guard target != from else { return }
        withAnimation(UI2Motion.resolve(
            reduceMotion: reduceMotion,
            .snappy(duration: 0.2))) {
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

    private func songKey(_ parsed: CoreParsedMIDI) -> String {
        "\(engine.currentTrack?.id ?? "-")-\(parsed.notes.count)"
    }

    private func quantized(_ start: Double, parsed: CoreParsedMIDI) -> Double {
        let beat = max(0.05, (parsed.seconds(atTick: parsed.ticksPerBeat)
                              - parsed.seconds(atTick: 0)))
        return floor(start / beat) * beat
    }

    /// 片段合并单趟扫描（notes 已按 start 排序），只在换歌时算一次
    private func rebuildFragmentsIfNeeded(_ parsed: CoreParsedMIDI) {
        let key = songKey(parsed)
        guard key != fragmentsKey else { return }
        fragmentsKey = key
        var result: [Int: [(Double, Double)]] = [:]
        for note in parsed.notes {
            // 字典下标 _modify 原地改：旧版先把整条
            // 通道片段数组拷出再写回，每音一次 COW
            // 全拷贝，片段多时平方级拷贝卡主线程。
            if let last = result[note.channel]?.last,
               note.start - last.1 < 0.9 {
                let index = (result[note.channel]?.count ?? 1) - 1
                result[note.channel]?[index].1 =
                    max(last.1, note.end)
            } else {
                result[note.channel, default: []]
                    .append((note.start, note.end))
            }
        }
        fragments = result
    }

    /// 播放页大标题（手机竖屏）：字距小标签 + 曲名大字（≤2 行）
    /// + 元信息灰字；桌面窗口不占高。矮高/横屏紧凑档
    /// 压成单行小头（曲名截断、元信息只留轨数+时长），
    /// 不再用大标题把音轨区顶到叠压。
    @ViewBuilder
    private func songHeader(pal: Palette, parsed: CoreParsedMIDI,
                            compact: Bool) -> some View {
        let title = engine.currentTrack.map {
            library.displayTitle(for: $0)
        } ?? "未命名曲目"
        if compact {
            HStack(spacing: 8) {
                ModuleHeader(number: "01", title: "音轨", pal: pal)
                    .fixedSize()
                Text(title)
                    .scaledFont(size: 17, weight: .bold, relativeTo: .headline)
                    .foregroundStyle(pal.text)
                    .lineLimit(2)
                    .minimumScaleFactor(0.75)
                    .allowsTightening(true)
                    .layoutPriority(1)
                Spacer(minLength: 4)
                Text("\(parsed.channels.count) 轨 · \(CoreTimeFormat.string(engine.duration))")
                    .scaledFont(size: 11, relativeTo: .caption)
                    .foregroundStyle(pal.secondary)
                    .lineLimit(1)
                    .fixedSize()
            }
            .padding(.horizontal, DesignTokens.dawMargin)
            .padding(.vertical, 8)
            .background(pal.cardFill)
        } else {
            VStack(alignment: .leading, spacing: 4) {
                ModuleHeader(number: "01", title: "音轨", pal: pal)
                    .fixedSize()
                    .moduleEntrance(0)
                Text(title)
                    .scaledFont(size: 26, weight: .bold, relativeTo: .title)
                    .foregroundStyle(pal.text)
                    .lineLimit(2)
                    .minimumScaleFactor(0.75)
                    .allowsTightening(true)
                Text("\(parsed.channels.count) 轨 · \(parsed.notes.count.formatted()) 音符 · \(CoreTimeFormat.string(engine.duration))")
                    .scaledFont(size: 12, relativeTo: .footnote)
                    .foregroundStyle(pal.secondary)
                    .keyText()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, DesignTokens.dawMargin)
            .padding(.top, 14)
            .padding(.bottom, 10)
            .background(pal.cardFill)
        }
    }

    /// 工具栏按容器宽分级（横屏左栏可窄到 240）：
    /// ≥680 全量（模块头+全轨数+清除 AB 标签+缩放图标）；
    /// 560…679 短轨数+清除图标；400…559 去模块头/缩放
    /// 图标；320…399 再去轨数；<320 极窄收胶囊内距/
    /// 边距/间距。A/B/清除/跟随全档 fixedSize 不压缩，
    /// 唯一弹性件是缩放滑杆（min 48、layoutPriority
    /// 高于 Spacer 先伸长），窄宽只缩滑杆与间距，
    /// 不再把 A/B 压成空椭圆裁字、跟随与缩放互挤。
    /// 宽到连固定件+48 滑杆都放不下（有 AB 清除键
    /// <230、无 <198）改双行；再窄到双行首行也放不
    /// 下（<176）改三行。功能全保留、不溢出。
    /// 矮高/横屏紧凑档高 36（常规 44、双行 68、三行 100）。
    private func toolbar(pal: Palette, parsed: CoreParsedMIDI,
                         width: CGFloat, compact: Bool,
                         showCounts: Bool = true) -> some View {
        let twoRow = width < (engine.abA != nil ? 230 : 198)
        let threeRow = width < 176
        let full = width >= 680
        let extreme = width < 320
        let chipPadding: CGFloat = extreme ? 7 : 10
        // 左右协调：内嵌时轨道/头条/标尺贴内容
        // 边（页边 24），工具栏不再多缩一层，
        // 左右缘与面板头/底部长胶囊齐平；独立
        // 窗保留 DAW 边距。
        let hPadding: CGFloat = embedded ? 0
            : extreme ? 6
            : (width < 400 ? 8 : Layout.page)
        let spacing: CGFloat = full ? 8
            : (width >= 560 ? 6 : (extreme ? 4 : 5))
        let sliderCap: CGFloat = full ? 110
            : (width >= 400 ? 96 : (extreme ? 64 : 72))
        return Group {
            if threeRow {
                VStack(spacing: 6) {
                    HStack(spacing: 4) {
                        abControls(pal: pal, clearLabel: false,
                                   chipPadding: 7)
                        Spacer(minLength: 4)
                    }
                    HStack(spacing: 4) {
                        followControl(pal: pal)
                        Spacer(minLength: 4)
                    }
                    HStack(spacing: 6) {
                        zoomIcon("minus.magnifyingglass", pal: pal)
                        zoomSlider(pal: pal, cap: .infinity)
                        zoomIcon("plus.magnifyingglass", pal: pal)
                    }
                }
                .padding(.horizontal, 6)
                .frame(height: 100)
            } else if twoRow {
                VStack(spacing: 6) {
                    HStack(spacing: 4) {
                        abControls(pal: pal, clearLabel: false,
                                   chipPadding: 7)
                        Spacer(minLength: 4)
                        followControl(pal: pal)
                    }
                    HStack(spacing: 6) {
                        zoomIcon("minus.magnifyingglass", pal: pal)
                        zoomSlider(pal: pal, cap: .infinity)
                        zoomIcon("plus.magnifyingglass", pal: pal)
                    }
                }
                .padding(.horizontal, 6)
                .frame(height: 68)
            } else {
                HStack(spacing: spacing) {
                    if width >= 560 {
                        ModuleHeader(number: "01", title: "音轨",
                                     pal: pal)
                            .fixedSize()
                    }
                    if width >= 400, showCounts {
                        Text(full
                             ? "\(parsed.channels.count) 轨 · \(parsed.notes.count.formatted()) 音符"
                             : "\(parsed.channels.count) 轨")
                            .scaledFont(size: 11, weight: .medium, relativeTo: .caption)
                            .foregroundStyle(pal.secondary)
                            .lineLimit(1)
                            .fixedSize()
                    }
                    Spacer(minLength: 2)
                    abControls(pal: pal, clearLabel: full,
                               chipPadding: chipPadding)
                    followControl(pal: pal)
                    if width >= 560 {
                        zoomIcon("minus.magnifyingglass", pal: pal)
                    }
                    zoomSlider(pal: pal, cap: sliderCap)
                    if width >= 560 {
                        zoomIcon("plus.magnifyingglass", pal: pal)
                    }
                }
                .padding(.horizontal, hPadding)
                .frame(height: compact ? 36 : 44)
            }
        }
        .background(embedded ? Color.clear
                             : pal.headerBG)
    }

    /// A/B 设点 + 清除 AB：全档 fixedSize，文字永不裁。
    @ViewBuilder
    private func abControls(pal: Palette, clearLabel: Bool,
                            chipPadding: CGFloat) -> some View {
        Button("A") { engine.setABPointA() }
            .buttonStyle(ProjectChipButtonStyle(
                pal: pal, horizontalPadding: chipPadding))
            .fixedSize(horizontal: true, vertical: false)
            .help("设 AB 循环 A 点")
            .accessibilityLabel("设 AB 循环 A 点")
        Button("B") { engine.setABPointB() }
            .buttonStyle(ProjectChipButtonStyle(
                pal: pal, horizontalPadding: chipPadding))
            .fixedSize(horizontal: true, vertical: false)
            .help("设 AB 循环 B 点")
            .accessibilityLabel("设 AB 循环 B 点")
        if engine.abA != nil {
            Button { engine.clearAB() } label: {
                if clearLabel {
                    Label("清除 AB", systemImage: "xmark.circle")
                } else {
                    Image(systemName: "xmark.circle")
                }
            }
            .buttonStyle(ProjectChipButtonStyle(
                pal: pal, horizontalPadding: chipPadding))
            .fixedSize(horizontal: true, vertical: false)
            .help("清除 AB 循环")
            .accessibilityLabel("清除 AB")
        }
    }

    /// 跟随开关固定尺寸：窄屏不被挤压成竖排两字+大开关。
    private func followControl(pal: Palette) -> some View {
        CompactSwitch(label: "跟随", isOn: $follow,
                      tint: pal.controlTint)
            .fixedSize(horizontal: true, vertical: false)
    }

    /// 缩放滑杆：工具栏唯一弹性件，min 48 不再写死宽
    /// 把挤压转嫁给 A/B；优先级高于 Spacer 先伸长。
    private func zoomSlider(pal: Palette, cap: CGFloat) -> some View {
        CompactSlider(value: $pxPerSecond, range: 6...110,
                      tint: pal.controlTint)
            .frame(minWidth: 48, maxWidth: cap)
            .layoutPriority(1)
            .accessibilityLabel("轨道缩放")
    }

    private func zoomIcon(_ name: String, pal: Palette) -> some View {
        Image(systemName: name)
            .font(.system(size: 11))
            .foregroundStyle(pal.secondary)
            .fixedSize()
            .accessibilityHidden(true)
    }

    private func ruler(pal: Palette, parsed: CoreParsedMIDI,
                       laneWidth: CGFloat, start: Double,
                       displayStart: Double, canvasShift: CGFloat,
                       beatPad: CGFloat) -> some View {
            ZStack(alignment: .topLeading) {
                RulerCanvas(parsed: parsed, songKey: songKey(parsed),
                            start: start, pxPerSecond: pxPerSecond,
                            abA: engine.abA, abB: engine.abB,
                            duration: engine.duration, pal: pal)
                .equatable()
                .frame(width: laneWidth + beatPad, height: 22)
                .offset(x: canvasShift)
                PlayheadOverlay(start: displayStart,
                                pxPerSecond: pxPerSecond,
                                overrideTime: scrubTime)
                    .frame(width: laneWidth, height: 22)
            }
            .background(embedded ? Color.clear
                                 : pal.panelAlt)
            .contentShape(Rectangle())
            .clipped()
            // 标尺拖动 = 播放头跟手 scrub：手指 x 即
            // 预览时刻，播放头 1:1 钉在手指下（无阈值
            // 无跳变），松手才真 seek（防逐帧重建
            // 播放器）；点按同口径落点。捏合缩放保留。
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { value in
                    guard pinchBase == nil else { return }
                    // 纵拖（下拽关闭/滚面板）蹭到标尺：
                    // 纵向主导过 10 整段拒绝并撤预览，
                    // 旧版松手照样 seek 到横落点。
                    if rulerRejected { return }
                    let t = value.translation
                    if abs(t.height) > 10,
                       abs(t.height) > abs(t.width) {
                        rulerRejected = true
                        scrubTime = nil
                        return
                    }
                    if rulerBaseStart == nil {
                        rulerBaseStart = displayStart
                    }
                    rulerPreviewed =
                        abs(value.translation.width) > 2
                    scrubTime = min(
                        max(0, engine.duration),
                        max(0, (rulerBaseStart ?? displayStart)
                            + Double(value.location.x)
                            / pxPerSecond))
                }
                .onEnded { value in
                    if !rulerRejected, pinchBase == nil,
                       Date().timeIntervalSince1970
                           - lastPinchEnd > 0.3,
                       let target = scrubTime {
                        engine.seek(to: target)
                    }
                    scrubTime = nil
                    rulerBaseStart = nil
                    rulerPreviewed = false
                    rulerRejected = false
                })
            .simultaneousGesture(pinchGesture(
                start: displayStart, laneWidth: laneWidth))
    }

    /// 音轨头横排条：每轨一张紧凑头卡横向滚动，
    /// 选中/静音/独奏/音量全保留；轨道在下方铺满。
    /// 紧凑档头条高 44（卡 36）改单行排布，卡加宽
    /// 到 208 给乐器名留截断空间（横向滚动不受影响）。
    private func headers(pal: Palette, channels: [CoreChannelInfo],
                         height: CGFloat) -> some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
            ForEach(channels) { info in
                TrackHeaderRow(
                    info: info,
                    width: height <= 44 ? 208 : 176,
                    rowHeight: height - 8,
                    volume: previewVolumes[info.channel]
                        ?? engine.channelVolume(info.channel),
                    muted: engine.mutedChannels.contains(info.channel),
                    solo: engine.soloChannels.contains(info.channel),
                    dimmed: coreEffectiveMuted(engine)
                        .contains(info.channel),
                    selected: selection.channel == info.channel,
                    dragHighlighted: dragChannel == info.channel,
                    timbreLabel: coreGlobalTimbreLabel(engine),
                    timbreAssigned: false,
                    pal: pal,
                    onSelect: { selection.channel = info.channel },
                    onMute: { engine.toggleMute(info.channel) },
                    onSolo: { engine.toggleSolo(info.channel) },
                    onVolume: { value, commit in
                        if commit {
                            previewVolumes[info.channel] = nil
                            engine.setChannelVolume(info.channel, value)
                        } else {
                            previewVolumes[info.channel] = value
                        }
                    })
                .equatable()
            }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
        }
        .frame(height: height)
        .scrollIndicators(.hidden)
        .scrollEdgeGradientBlur(axis: .horizontal,
                                leading: 24,
                                trailing: 24)
        .background(embedded ? Color.clear
                             : pal.headerBG)
    }
}

/// 音轨右键菜单（长按松手弹出）：音量滑杆单独调本轨、静音/独奏/
/// 移调/音色/恢复默认音量，全部接已有功能。
struct TrackContextSheet: View {
    let info: CoreChannelInfo
    @EnvironmentObject private var engine: CorePlayer
    @ObservedObject private var selection = CoreChannelSelection.shared
    @EnvironmentObject private var ui: UIState
    /// 音量拖动预览：松手才提交（真实乐器重建防逐帧）。
    @State private var previewVolume: Float?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let pal = Palette(isDark: scheme == .dark)
        let color = Palette.channelColor(info.channel, dark: pal.isDark)
        let volume = previewVolume ?? engine.channelVolume(info.channel)
        ScrollView {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Rectangle().fill(color).frame(width: 5, height: 40)
                    .clipShape(RoundedRectangle(cornerRadius: 2))
                VStack(alignment: .leading, spacing: 2) {
                    Text("音轨 \(info.channel + 1) · \(coreInstrumentName(info))")
                        .scaledFont(size: 17, weight: .semibold, relativeTo: .headline)
                        .foregroundStyle(pal.text)
                        .lineLimit(2).minimumScaleFactor(0.8)
                    Text("点按跳转进度 · 滑动预览 · 双指捏合缩放 · 长按拖动移轨")
                        .scaledFont(size: 11, relativeTo: .caption).foregroundStyle(pal.faint)
                }
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 20)).foregroundStyle(pal.faint)
                        .frame(width: 36, height: 36)
                        .contentShape(Rectangle())
                        // 命中扩到 44
                        .expandedTouchTarget(horizontal: 4,
                                             vertical: 4)
                }
                .buttonStyle(PressScaleButtonStyle())
                .accessibilityLabel("关闭")
            }
            HStack(spacing: 10) {
                Image(systemName: volume == 0 ? "speaker.slash"
                      : "speaker.wave.2")
                    .font(.system(size: 14)).foregroundStyle(pal.secondary)
                    .frame(width: 22)
                Text("音量").scaledFont(size: 14, relativeTo: .body).foregroundStyle(pal.text)
                AdaptiveSlider(value: Binding(
                    get: { Double(volume) },
                    set: { previewVolume = Float($0) }),
                       in: 0...1, onEditingChanged: { editing in
                    if !editing, let previewVolume {
                        engine.setChannelVolume(info.channel,
                                                previewVolume)
                        self.previewVolume = nil
                    }
                })
                .tint(pal.controlTint)
                .accessibilityLabel("音轨音量")
                Text("\(Int((volume * 100).rounded()))%")
                    .scaledFont(size: 13, weight: .semibold, design: .monospaced, relativeTo: .subheadline)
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
                    checked: selection.channel == info.channel) {
                selection.channel = info.channel
            }
            HStack(spacing: 10) {
                Image(systemName: "arrow.up.arrow.down")
                    .font(.system(size: 14)).foregroundStyle(pal.secondary)
                    .frame(width: 22)
                Text("移调（全局，鼓不移）")
                    .scaledFont(size: 14, relativeTo: .body).foregroundStyle(pal.text)
                Spacer()
                Stepper(value: Binding(
                    get: { engine.transpose },
                    set: { engine.setTranspose($0) }), in: -12...12) {
                    Text("\(engine.transpose > 0 ? "+" : "")\(engine.transpose) 半音")
                        .scaledFont(size: 13, design: .monospaced, relativeTo: .subheadline)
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
                Text("全局音色").font(.system(size: 14)).foregroundStyle(pal.text)
                Spacer()
                TimbreTag(text: coreGlobalTimbreLabel(engine),
                          pal: pal, assigned: false)
                Button {
                    dismiss()
                    ui.requestNav(.soundFont)
                } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 14)).foregroundStyle(pal.accent)
                        .frame(width: 30, height: 30)
                        .contentShape(Rectangle())
                        // 命中扩到 44
                        .expandedTouchTarget(horizontal: 7,
                                             vertical: 7)
                }
                .buttonStyle(PressScaleButtonStyle())
                .accessibilityLabel("打开音色页")
                .help("打开音色窗口（一键预设 / 选音色库）")
            }
            .padding(.horizontal, 12).frame(minHeight: 44)
            .background(pal.panelAlt,
                        in: RoundedRectangle(cornerRadius: 10))
            menuRow(pal: pal, icon: "arrow.counterclockwise",
                    title: "恢复默认音量", checked: false) {
                engine.setChannelVolume(info.channel, 1)
            }
        }
        .padding(Layout.page + 6)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .scrollDismissesKeyboard(.interactively)
        .presentationDetents([.medium, .large])
        .presentationBackgroundInteraction(
            .enabled(upThrough: .medium))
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
        .buttonStyle(PressScaleButtonStyle())
    }
}

/// 音轨头：色条 / 乐器名 / M·S / 音量滑杆 / 电平表（电平子视图独立刷新）
struct TrackHeaderRow: View, Equatable {
    let info: CoreChannelInfo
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
    @Environment(\.accessibilityReduceMotion)
    private var reduceMotion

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
            // 头条紧凑档卡高 36：两行排布（M/S 20 +
            // 间距 + 滑杆 24 + 内距）必溢出被裁，改
            // 单行——编号/乐器名/M/S/音量全保留，
            // 只去 dB/电平/音色标签三个纯显示件。
            if rowHeight <= 38 {
                compactContent
            } else {
                regularContent
            }
        }
        .frame(width: width, height: rowHeight)
        // 拆套娃：头条平铺，选中/拖动才显底
        .background(dragHighlighted ? pal.accent.opacity(0.14)
                    : selected ? pal.greenSoft : Color.clear)
        .animation(UI2Motion.resolve(
            reduceMotion: reduceMotion,
            .easeInOut(duration: 0.2)), value: selected)
        .overlay(alignment: .bottom) {
            Rectangle().fill(pal.border).frame(height: 1)
        }
        .contentShape(Rectangle())
        .onTapGesture { onSelect() }
        .accessibilityAction(named: "选中此音轨") {
            onSelect()
        }
    }

    /// 紧凑单行：乐器名弹性截断，M/S 与音量滑杆
    /// 固定宽不压缩；总高 24（滑杆布局高）居中于
    /// 36 卡内，不溢出不裁切。
    private var compactContent: some View {
        HStack(spacing: 5) {
            channelNumber
            instrumentName
                .frame(maxWidth: .infinity, alignment: .leading)
            msButtons
            volumeSlider.frame(width: 48)
        }
        .padding(.horizontal, 7)
        .frame(maxHeight: .infinity, alignment: .center)
    }

    private var regularContent: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 5) {
                channelNumber
                instrumentName
                if width >= 170 {
                    TimbreTag(text: timbreLabel, pal: pal,
                              assigned: timbreAssigned)
                        .frame(maxWidth: width >= 260
                               ? 110 : 76)
                }
                Spacer(minLength: 2)
                if width >= 150 {
                    msButtons
                }
            }
            HStack(spacing: 5) {
                // 滑杆布局高钳 20（钮 16 仍完整）：
                // 20+2+20+上下内距 4 = 卡高 46 恰好；
                // 旧版 20+3+24+8=55 溢出 46 卡被裁。
                volumeSlider.frame(height: 20)
                if width < 150 {
                    msButtons
                }
                if width >= 150 {
                    Text(dbText(volume))
                        .scaledFont(size: 9, design: .monospaced, relativeTo: .caption)
                        .foregroundStyle(pal.faint)
                        .frame(width: 44, alignment: .leading)
                        .lineLimit(1)
                    TrackLevelMeterH(channel: info.channel)
                        .frame(width: 40, height: 8)
                }
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .frame(maxHeight: .infinity, alignment: .center)
    }

    /// 编号固定宽单行：旧版被乐器名挤成 0/1 竖排换行
    private var channelNumber: some View {
        Text(String(format: "%02d", info.channel + 1))
            .scaledFont(size: 9, design: .monospaced, relativeTo: .caption)
            .foregroundStyle(selected ? pal.green : pal.faint)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
    }

    /// 乐器名单行尾截断/缩字，不挤压两侧固定件
    private var instrumentName: some View {
        Text(coreInstrumentName(info))
            .scaledFont(size: 13, weight: selected ? .semibold : .medium, relativeTo: .subheadline)
            .foregroundStyle(dimmed ? pal.faint : pal.text)
            .keyText(minScale: 0.75)
    }

    @ViewBuilder
    private var msButtons: some View {
        MSButton(label: "M", active: muted,
                 activeColor: pal.muteRed, pal: pal, action: onMute)
            .fixedSize()
        MSButton(label: "S", active: solo,
                 activeColor: pal.soloYellow, pal: pal, action: onSolo)
            .fixedSize()
    }

    private var volumeSlider: some View {
        CompactSlider(
            value: Binding(
                get: { Double(volume) },
                set: { onVolume(Float($0), false) }),
            range: 0...1, tint: pal.controlTint,
            onEditingChanged: { editing, finalValue in
                // 提交滑杆给的终值，不用闭包捕获的
                // volume（点按定位时捕获值是旧值，
                // 提交旧值会把点按音量弹回去）
                if !editing {
                    onVolume(Float(finalValue), true)
                }
            })
            .accessibilityLabel("第 \(info.channel + 1) 通道音量")
    }
}

/// 标尺静态画布：小节号 + 循环/AB 区顶条（loopYellow=accent
/// 深近白/浅近黑，「循环区」字必须 onAccent，旧版写死黑字
/// 浅色下黑底黑字不可见，26.4.5 审计 P0）
struct RulerCanvas: View, Equatable {
    let parsed: CoreParsedMIDI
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
                                .foregroundColor(pal.onAccent),
                             at: CGPoint(x: x1 + 3, y: 3.5), anchor: .leading)
            }
            let barSeconds = max(0.05, parsed.seconds(atTick: parsed.ticksPerBar)
                                    - parsed.seconds(atTick: 0))
            let beatSeconds = barSeconds / Double(parsed.timeSignatureNumerator)
            // 拍距 <7pt 只画小节线（同安卓 drawBeatGrid），
            // 旧版每拍一竖线缩放出去糊成竖线墙
            let beatPx = beatSeconds * pxPerSecond
            let barPx = barSeconds * pxPerSecond
            var t = floor(start / beatSeconds) * beatSeconds
            while t < end {
                let x = CGFloat((t - start) * pxPerSecond)
                let tick = parsed.tick(atSeconds: t)
                let isBar = tick % parsed.ticksPerBar < parsed.ticksPerBeat / 2
                if isBar || beatPx >= 7 {
                    var path = Path()
                    path.move(to: CGPoint(x: x, y: isBar ? 8 : 14))
                    path.addLine(to: CGPoint(x: x, y: size.height))
                    context.stroke(path,
                                   with: .color(isBar ? pal.gridBar
                                                : pal.gridBeat),
                                   lineWidth: 1)
                }
                if isBar && barPx >= 26 {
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
    let parsed: CoreParsedMIDI
    /// 显示顺序（长按拖动改序后与 parsed.channels 不同）
    let channels: [CoreChannelInfo]
    let songKey: String
    let fragments: [Int: [(Double, Double)]]
    let start: Double
    let pxPerSecond: Double
    let rowHeights: [CGFloat]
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
            && lhs.rowHeights == rhs.rowHeights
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
            var rowTops: [CGFloat] = []
            var accY: CGFloat = 0
            for h in rowHeights { rowTops.append(accY); accY += h }
            for (row, info) in channels.enumerated() {
                rowOfChannel[info.channel] = row
                let rowHeight = rowHeights.indices.contains(row)
                    ? rowHeights[row] : 56
                let y = rowTops.indices.contains(row)
                    ? rowTops[row] : accY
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
                // 片段带像素列聚合：份额 600（+音符
                // 3000+网格 <4000/帧）；二分跳过窗前
                // 片段，不再每行全扫本通道全部片段。
                let channelFragments = fragments[info.channel] ?? []
                var fragLo = 0
                var fragHi = channelFragments.count
                while fragLo < fragHi {
                    let mid = (fragLo + fragHi) / 2
                    if channelFragments[mid].1 <= start {
                        fragLo = mid + 1
                    } else { fragHi = mid }
                }
                var fragItems: [DrawCell] = []
                var fragIndex = fragLo
                while fragIndex < channelFragments.count,
                      channelFragments[fragIndex].0 < end {
                    let fragment = channelFragments[fragIndex]
                    fragItems.append(DrawCell(
                        minX: (fragment.0 - start) * pxPerSecond,
                        maxX: (fragment.1 - start) * pxPerSecond,
                        row: row, velocity: 0,
                        selected: false, count: 1))
                    fragIndex += 1
                }
                // 每行份额按行数均分，总量恒 ≤600
                let fragBudget = max(1, 600
                    / max(1, channels.count))
                let fragCells = PixelColumnAggregation
                    .aggregate(fragItems,
                               width: Double(size.width),
                               budget: fragBudget)
                for cell in fragCells {
                    let x1 = CGFloat(cell.minX)
                    let x2 = CGFloat(cell.maxX)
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
            // 可见窗音符单趟绘制（parsed.notes 二分定位起点）。
            // 像素列聚合份额 3000：row 打包
            // 通道行*128+音高，聚合后行内纵位置
            // （音高映射）与通道色都不串。
            let pitchSpan = Double(max(1, parsed.maxPitch - parsed.minPitch))
            var items: [DrawCell] = []
            for note in parsed.notesOverlapping(from: start, to: end) {
                guard let row = rowOfChannel[note.channel] else { continue }
                items.append(DrawCell(
                    minX: (note.start - start) * pxPerSecond,
                    maxX: (note.end - start) * pxPerSecond,
                    row: row * 128 + note.pitch,
                    velocity: note.velocity,
                    selected: false, count: 1))
            }
            let cells = PixelColumnAggregation.aggregate(
                items, width: Double(size.width), budget: 3000)
            for cell in cells {
                let row = cell.row / 128
                let pitch = cell.row % 128
                guard channels.indices.contains(row) else { continue }
                let channel = channels[row].channel
                let rowHeight = rowHeights.indices.contains(row)
                    ? rowHeights[row] : 56
                let y = rowTops.indices.contains(row)
                    ? rowTops[row] : 0
                let x = CGFloat(cell.minX)
                let w = max(2, CGFloat(cell.maxX - cell.minX))
                let frac = Double(pitch - parsed.minPitch) / pitchSpan
                let ny = y + rowHeight - 7 - CGFloat(frac) * (rowHeight - 14)
                let color = Palette.channelColor(channel, dark: pal.isDark)
                context.fill(Path(CGRect(x: x, y: ny, width: w, height: 3)),
                             with: .color(color.opacity(
                                dimmed.contains(channel) ? 0.3 : 1)))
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
