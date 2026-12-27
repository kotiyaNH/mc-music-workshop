import SwiftUI
import UIKit

/// 五线谱窗口：选中轨实时乐谱，高/低音双谱表，按小节分页跟随，
/// 播放高亮、点音符跳转、缩放、导出 PNG。
/// 简化记谱：升号临时记号、符干/符尾、附点、休止符、小节号、调号；
/// 连音线 beam 与连音弧 tie 与安卓 Score.kt 对齐（26.3.0 补齐）。
struct ScoreView: View {
    var embedded = false
    @EnvironmentObject private var engine: CorePlayer
    @ObservedObject private var selection = CoreChannelSelection.shared
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion)
    private var reduceMotion
    @State private var zoom: Double = 1.0
    @State private var follow = true
    @State private var manualPage = 0
    @State private var shareImage: ShareImage?

    struct ShareImage: Identifiable {
        let id = UUID()
        let image: UIImage
    }

    var body: some View {
        let pal = Palette(isDark: scheme == .dark)
        if let parsed = engine.parsed {
            // 时钟只进叶子层算页码：旧版整页观察
            // PlaybackClock，15fps 全页 body+谱面
            // Canvas 全量重绘；现内容 Equatable，
            // 页码/缩放/通道不变时整页跳过重绘，
            // 高亮由独立叶子层单独画。
            ScoreClockLeaf(
                embedded: embedded, parsed: parsed,
                songID: engine.currentTrack?.id ?? "",
                channel: selection.effectiveChannel(in: parsed),
                duration: engine.duration,
                zoom: $zoom, follow: $follow,
                manualPage: manualPage,
                reduceMotion: reduceMotion, pal: pal,
                onManualPage: { page in
                    follow = false
                    manualPage = page
                },
                onExportPNG: { page, measuresPerPage in
                    exportPNG(parsed: parsed, page: page,
                              measuresPerPage: measuresPerPage,
                              pal: pal)
                },
                onSeek: { engine.seek(to: $0) })
            .overlay(alignment: .top) {
                if parsed.channels.isEmpty {
                    Text("这首曲目没有音符通道，换一首播放。")
                        .scaledFont(size: 13, relativeTo: .subheadline)
                        .foregroundStyle(pal.secondary)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(pal.panelAlt, in: Capsule())
                        .padding(.top, 8)
                }
            }
            .sheet(item: $shareImage) { item in
                ShareSheet(items: [item.image])
            }
        } else {
            EmptySongView()
        }
    }

    @MainActor
    private func exportPNG(parsed: CoreParsedMIDI, page: Int,
                           measuresPerPage: Int, pal: Palette) {
        let content = ScoreCanvas(parsed: parsed,
                                  songID: engine.currentTrack?.id ?? "",
                                  channel: selection.effectiveChannel(in: parsed),
                                  page: page,
                                  measuresPerPage: measuresPerPage,
                                  zoom: zoom,
                                  position: engine.playbackClock.position,
                                  pal: pal) { _ in }
            .frame(width: 1200, height: 640)
            .background(pal.staffBG)
        let renderer = ImageRenderer(content: content)
        renderer.scale = 2
        if let image = renderer.uiImage {
            shareImage = ShareImage(image: image)
        }
    }
}

/// 时钟叶子：15fps 只重算页码整数，内容层
/// Equatable 命中即整页不重绘（见 ScoreContent）。
private struct ScoreClockLeaf: View {
    let embedded: Bool
    let parsed: CoreParsedMIDI
    let songID: String
    let channel: Int
    let duration: Double
    @Binding var zoom: Double
    @Binding var follow: Bool
    let manualPage: Int
    let reduceMotion: Bool
    let pal: Palette
    let onManualPage: (Int) -> Void
    let onExportPNG: (Int, Int) -> Void
    let onSeek: (Double) -> Void
    @EnvironmentObject private var clock: PlaybackClock

    /// 小节数按宽：目标小节宽 100*zoom，画布宽
    /// （面板宽扣左右边距 16*2）扣谱表左边距
    /// （窄屏 56/宽屏 74，与 ScoreCanvas 同口径）
    /// 与右留白 14 后均分，钳 2...8。旧版只看
    /// zoom 恒 4 小节：竖屏每小节仅约 62 宽音符
    /// 挤叠、横屏每小节 170+ 大片空白。例竖屏
    /// 画布 318：可用 248→2 小节×124；横屏画布
    /// 740：可用 652→7 小节×93；zoom 0.6 竖屏
    /// 目标 60→4 小节，zoom 2 横屏目标 200→3。
    private func measuresPerPage(width: CGFloat) -> Int {
        let canvasWidth = max(0, width
                              - DesignTokens.dawMargin * 2)
        let leftMargin: CGFloat = canvasWidth < 560 ? 56 : 74
        let available = max(0, canvasWidth - leftMargin - 14)
        let target = max(40, 100 * CGFloat(zoom))
        return max(2, min(8,
                          Int((available / target).rounded())))
    }

    var body: some View {
        GeometryReader { geo in
        let measuresPerPage = measuresPerPage(
            width: geo.size.width)
        let totalMeasures = max(1, Int(parsed.tick(
            atSeconds: max(0, duration))
            / parsed.ticksPerBar) + 1)
        let totalPages = max(1, (totalMeasures + measuresPerPage - 1)
                                    / measuresPerPage)
        // 位置/页码钳制：负位置或越界手动页不
        // 算出负页/超尾页（旧版 follow 页可为负）
        let currentMeasure = max(0, Int(parsed.tick(
            atSeconds: max(0, clock.position))
            / parsed.ticksPerBar))
        let page = follow
            ? min(totalPages - 1,
                  max(0, currentMeasure / measuresPerPage))
            : min(totalPages - 1, max(0, manualPage))
        ScoreContent(
            embedded: embedded, parsed: parsed, songID: songID,
            channel: channel, page: page, totalPages: totalPages,
            measuresPerPage: measuresPerPage,
            zoom: $zoom, follow: $follow,
            reduceMotion: reduceMotion, pal: pal,
            onManualPage: onManualPage,
            onExportPNG: onExportPNG, onSeek: onSeek)
        .equatable()
        }
    }
}

/// 谱面内容（工具栏+静态谱面）：Equatable 挡住
/// 时钟 15fps 与 engine 无关发布（如 program
/// 变化）的整页失效；播放高亮走独立叶子层。
private struct ScoreContent: View, Equatable {
    let embedded: Bool
    let parsed: CoreParsedMIDI
    let songID: String
    let channel: Int
    let page: Int
    let totalPages: Int
    let measuresPerPage: Int
    @Binding var zoom: Double
    @Binding var follow: Bool
    let reduceMotion: Bool
    let pal: Palette
    let onManualPage: (Int) -> Void
    let onExportPNG: (Int, Int) -> Void
    let onSeek: (Double) -> Void

    static func == (lhs: ScoreContent, rhs: ScoreContent) -> Bool {
        lhs.embedded == rhs.embedded
            && lhs.songID == rhs.songID
            && lhs.channel == rhs.channel
            && lhs.page == rhs.page
            && lhs.totalPages == rhs.totalPages
            && lhs.measuresPerPage == rhs.measuresPerPage
            && lhs.zoom == rhs.zoom
            && lhs.follow == rhs.follow
            && lhs.reduceMotion == rhs.reduceMotion
            && lhs.pal.isDark == rhs.pal.isDark
            && lhs.parsed.notes.count == rhs.parsed.notes.count
            && lhs.parsed.duration == rhs.parsed.duration
    }

    var body: some View {
        VStack(spacing: 0) {
            // 窄屏两行完整显示（旧版一行塞选轨+翻页+跟随+
            // 缩放+导出，手机必溢出）；宽屏一行。
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    if !embedded {
                        ModuleHeader(number: "01", title: "五线谱", pal: pal)
                    }
                    TrackPicker()
                    Spacer(minLength: 8)
                    pageControls
                    zoomControls(flexible: false)
                    exportButton(iconOnly: false)
                }
                .padding(.horizontal, DesignTokens.dawMargin)
                .frame(minHeight: 36)
                .fixedSize(horizontal: true, vertical: false)
                VStack(spacing: 2) {
                    HStack(spacing: 8) {
                        if !embedded {
                            ModuleHeader(number: "01", title: "五线谱",
                                         pal: pal).fixedSize()
                        }
                        TrackPicker().layoutPriority(1)
                        Spacer(minLength: 2)
                        exportButton(iconOnly: true)
                    }
                    HStack(spacing: 8) {
                        pageControls
                        zoomControls(flexible: true)
                    }
                }
                .padding(.horizontal, DesignTokens.dawMargin)
                .padding(.vertical, 4)
            }
            .frame(maxWidth: .infinity)
            // D6 矮面板/横屏不硬裁：谱面内容高下限
            // 134（线距 7 时双谱 14×7=98 + 上下
            // 各 18 呼吸）；可用高不足时纵滚够得着
            // 低音谱，不再硬裁。可用高足够时内容高
            // = 可用高、无滚动，行为与旧版一致。
            GeometryReader { geo in
                let contentHeight = max(geo.size.height, 134)
                ScrollView(.vertical, showsIndicators: false) {
                    ZStack {
                        // 静态谱面：position=-1 无高亮，
                        // Equatable 命中不重绘
                        ScoreCanvas(
                            parsed: parsed, songID: songID,
                            channel: channel, page: page,
                            measuresPerPage: measuresPerPage,
                            zoom: zoom, position: -1,
                            pal: pal,
                            width: geo.size.width,
                            height: contentHeight) { time in
                            onSeek(time)
                        }
                        .equatable()
                        // 高亮叶子：15fps 只画当前小节
                        // 底色+活跃音符头，不重绘全谱
                        ScoreHighlightLeaf(
                            parsed: parsed, songID: songID,
                            channel: channel, page: page,
                            measuresPerPage: measuresPerPage,
                            zoom: zoom, pal: pal,
                            width: geo.size.width,
                            height: contentHeight)
                    }
                    .frame(width: geo.size.width,
                           height: contentHeight)
                }
                .scrollDisabled(geo.size.height >= 134)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // 谱面左右 DAW 边距 16 与工具栏对齐
            // （旧版谱面贴边、边框 inset 4）；圆角
            // 走 smallCardRadius 令牌，谱面裁同
            // 圆角不戳框角。measuresPerPage 已按
            // 扣边距后的画布宽计算（见时钟叶子）。
            .clipShape(RoundedRectangle(
                cornerRadius: DesignTokens.smallCardRadius))
            .overlay {
                RoundedRectangle(
                    cornerRadius: DesignTokens.smallCardRadius)
                    .stroke(pal.border, lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .padding(.horizontal, DesignTokens.dawMargin)
            .padding(.bottom, 8)
            .moduleEntrance(1)
        }
    }

    private var pageControls: some View {
        HStack(spacing: 6) {
            Button {
                onManualPage(max(0, page - 1))
            } label: { Image(systemName: "chevron.left") }
            .buttonStyle(ChipButtonStyle(pal: pal))
            // 到界禁用明示，不再点了无反应装死
            .disabled(page <= 0)
            .opacity(page <= 0 ? 0.4 : 1)
            .accessibilityLabel("上一页")
            Text("第 \(page + 1)/\(totalPages) 页")
                .scaledFont(size: 11, relativeTo: .caption).foregroundStyle(pal.secondary)
                .keyText().fixedSize()
                .contentTransition(.numericText())
                .animation(UI2Motion.resolve(
                    reduceMotion: reduceMotion,
                    .easeInOut(duration: 0.25)), value: page)
            Button {
                onManualPage(min(totalPages - 1, page + 1))
            } label: { Image(systemName: "chevron.right") }
            .buttonStyle(ChipButtonStyle(pal: pal))
            .disabled(page >= totalPages - 1)
            .opacity(page >= totalPages - 1 ? 0.4 : 1)
            .accessibilityLabel("下一页")
            CompactSwitch(label: "跟随", isOn: $follow,
                          tint: pal.controlTint).fixedSize()
        }
    }

    private func zoomControls(flexible: Bool) -> some View {
        HStack(spacing: 6) {
            CompactSlider(value: $zoom, range: 0.6...2.0,
                          tint: pal.controlTint)
                .accessibilityLabel("乐谱缩放")
                .frame(width: flexible ? nil : 80)
                .frame(maxWidth: flexible ? .infinity : nil)
            Text("\(Int(zoom * 100))%")
                .scaledFont(size: 11, relativeTo: .caption).foregroundStyle(pal.secondary)
                .frame(width: 38, alignment: .leading)
        }
    }

    private func exportButton(iconOnly: Bool) -> some View {
        Button {
            onExportPNG(page, measuresPerPage)
        } label: {
            if iconOnly {
                Image(systemName: "square.and.arrow.up")
            } else {
                Label("导出 PNG", systemImage: "square.and.arrow.up")
            }
        }
        .buttonStyle(ChipButtonStyle(pal: pal))
        .accessibilityLabel("导出 PNG")
    }
}

/// 播放高亮叶子：只观察时钟，15fps 只重绘
/// 当前小节底色与活跃音符（布局走缓存）。
private struct ScoreHighlightLeaf: View {
    let parsed: CoreParsedMIDI
    let songID: String
    let channel: Int
    let page: Int
    let measuresPerPage: Int
    let zoom: Double
    let pal: Palette
    let width: CGFloat
    let height: CGFloat
    @EnvironmentObject private var clock: PlaybackClock

    var body: some View {
        ScoreCanvas(
            parsed: parsed, songID: songID,
            channel: channel, page: page,
            measuresPerPage: measuresPerPage,
            zoom: zoom, position: clock.position,
            pal: pal, width: width, height: height,
            highlightOnly: true) { _ in }
        .allowsHitTesting(false)
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    @Environment(\.colorScheme) private var scheme
    func makeUIViewController(context: Context) -> UIActivityViewController {
        let vc = UIActivityViewController(activityItems: items,
                                          applicationActivities: nil)
        vc.overrideUserInterfaceStyle = scheme == .dark ? .dark : .light
        return vc
    }
    func updateUIViewController(_ controller: UIActivityViewController,
                                context: Context) {
        controller.overrideUserInterfaceStyle =
            scheme == .dark ? .dark : .light
    }
}

// MARK: - 谱面绘制

struct ScoreCanvas: View, Equatable {
    let parsed: CoreParsedMIDI
    /// 曲目稳定标识（CoreTrack.id），布局缓存键的一部分（P1-1）。
    var songID: String = ""
    let channel: Int
    let page: Int
    let measuresPerPage: Int
    let zoom: Double
    let position: Double
    let pal: Palette
    /// 画布尺寸（Equatable 比较用；0=导出等
    /// 一次性渲染不参与比较优化）。
    var width: CGFloat = 0
    var height: CGFloat = 0
    /// 只画播放高亮（当前小节底色+活跃音符），
    /// 静态谱面由另一层 Equatable 画布承担。
    var highlightOnly = false
    var onTapNote: (Double) -> Void

    static func == (lhs: ScoreCanvas, rhs: ScoreCanvas) -> Bool {
        lhs.songID == rhs.songID
            && lhs.channel == rhs.channel
            && lhs.page == rhs.page
            && lhs.measuresPerPage == rhs.measuresPerPage
            && lhs.zoom == rhs.zoom
            && lhs.position == rhs.position
            && lhs.width == rhs.width
            && lhs.height == rhs.height
            && lhs.highlightOnly == rhs.highlightOnly
            && lhs.pal.isDark == rhs.pal.isDark
            && lhs.parsed.notes.count == rhs.parsed.notes.count
            && lhs.parsed.duration == rhs.parsed.duration
    }

    /// 音高 → (谱面级数, 是否升号)：以 C 为 0 级的自然音阶
    private func staffStep(_ pitch: Int) -> (step: Int, sharp: Bool) {
        let table: [(Int, Bool)] = [(0, false), (0, true), (1, false), (1, true),
                                    (2, false), (3, false), (3, true), (4, false),
                                    (4, true), (5, false), (5, true), (6, false)]
        let octave = pitch / 12 - 1
        let entry = table[pitch % 12]
        return (octave * 7 + entry.0, entry.1)
    }

    var body: some View {
        GeometryReader { geo in
            let layout = cachedLayout(size: geo.size)
            Canvas { context, size in
                if highlightOnly {
                    drawHighlight(context: context, size: size,
                                  layout: layout)
                } else {
                    draw(context: context, size: size, layout: layout)
                }
            }
            .background(highlightOnly ? Color.clear : pal.staffBG)
            .contentShape(Rectangle())
            // 点按选音用 SpatialTapGesture：旧
            // DragGesture(0) 与外层纵滚抢手势，
            // 矮面板滚不动；点按不拦拖动滚动。
            .gesture(SpatialTapGesture().onEnded { value in
                if let hit = layout.notes.min(by: {
                    hypot($0.point.x - value.location.x,
                          $0.point.y - value.location.y)
                        < hypot($1.point.x - value.location.x,
                                $1.point.y - value.location.y)
                }), hypot(hit.point.x - value.location.x,
                          hit.point.y - value.location.y) < 36 {
                    onTapNote(hit.note.start)
                }
            })
        }
    }

    private struct PlacedNote {
        let note: CoreNote
        let point: CGPoint
        let treble: Bool
        let sharp: Bool
        let dotted: Bool
        let flag: Bool
    }

    private struct Layout {
        let notes: [PlacedNote]
        let trebleTop: CGFloat
        let bassTop: CGFloat
        let lineGap: CGFloat
        let leftMargin: CGFloat
        let measureWidth: CGFloat
        let firstMeasure: Int64
        /// 本页无音符起始的小节偏移（休止判定预计算，
        /// 替代每小节全扫 channelNotes，P1-1）。
        let restMeasures: Set<Int>
        /// tie 后继索引：placed 下标 -> 首尾相接同音高音符下标
        /// （字典索引替代 O(P²) 线性查找，P1-1）。
        let tieNext: [Int: Int]
        /// beam 预计算（原每帧排序成组，现随布局缓存）。
        let beamStemEnd: [Int: CGFloat]
        let beamUp: [Int: Bool]
        let beamBars: [(CGPoint, CGPoint, Bool)]
    }

    /// 布局缓存键：曲目/channel/页/每页小节/zoom 为主，
    /// 尺寸与内容指纹防同 id 换内容、窗口缩放后误用旧布局。
    private struct LayoutKey: Hashable {
        let songID: String
        let channel: Int
        let page: Int
        let measuresPerPage: Int
        let zoomBits: UInt64
        let width: Double
        let height: Double
        let notesCount: Int
        let durationBits: UInt64
        let ticksPerBar: Int64
        let ticksPerBeat: Int64
        let keySharps: Int
        let timeNumerator: Int
        let timeDenominator: Int
    }

    /// 布局缓存（仅主线程访问：SwiftUI body/ImageRenderer）。
    /// position 变化只重绘高亮，不重算布局（P1-1）。
    private final class LayoutCache {
        private var entries: [LayoutKey: Layout] = [:]
        private var order: [LayoutKey] = []
        private let capacity = 12

        func layout(for key: LayoutKey,
                    build: () -> Layout) -> Layout {
            if let hit = entries[key] { return hit }
            let built = build()
            entries[key] = built
            order.append(key)
            while order.count > capacity {
                entries.removeValue(forKey: order.removeFirst())
            }
            return built
        }
    }

    private static let layoutCache = LayoutCache()

    private func cachedLayout(size: CGSize) -> Layout {
        let key = LayoutKey(
            songID: songID, channel: channel, page: page,
            measuresPerPage: measuresPerPage,
            zoomBits: zoom.bitPattern,
            width: Double(size.width), height: Double(size.height),
            notesCount: parsed.notes.count,
            durationBits: parsed.duration.bitPattern,
            ticksPerBar: parsed.ticksPerBar,
            ticksPerBeat: parsed.ticksPerBeat,
            keySharps: parsed.keySignatureSharps,
            timeNumerator: parsed.timeSignatureNumerator,
            timeDenominator: parsed.timeSignatureDenominator)
        return Self.layoutCache.layout(for: key) {
            makeLayout(size: size)
        }
    }

    private func makeLayout(size: CGSize) -> Layout {
        // D6 线距按高封顶：双谱总高 14×lineGap +
        // 上下各 18 呼吸须 ≤ 可用高。旧版线距只看
        // zoom、trebleTop 下限 28，矮面板/横屏
        // （高 140 时低音谱底 168）硬裁 28+。
        // 例：高 176→线距 10（zoom1 不变）；高 160
        // →线距 8.9；高 134→线距 7；高 100→4.6 全谱
        // 可见（下限 4.5 防线距塌没，此时靠外层
        // 纵滚补足，见 ScoreView 内容高下限 134）。
        // 全屏高画布线距随高放大吃满（旧封顶
        // 16，全屏谱面只占中间一小块上下空白）
        let desiredGap = max(7, min(30, max(
            10 * CGFloat(zoom),
            (size.height - 36) / 14)))
        let gapByHeight = (size.height - 36) / 14
        let lineGap = min(desiredGap, max(4.5, gapByHeight))
        let staffHeight = lineGap * 4
        let totalHeight = staffHeight * 2 + lineGap * 6
        // 左边距随线距与画布宽自适应（竖屏大谱面不再把谱号/拍号挤叠）
        let baseLeft: CGFloat = size.width < 560 ? 56 : 74
        let leftMargin = min(size.width * 0.28,
                             max(baseLeft, lineGap * 3.8))
        // 顶部留白须容纳调号/小节号（高画布防贴顶压第一线）
        let minTop = max(24, min(42, lineGap * 1.45 + 10))
        let trebleTop = min(
            max(minTop, (size.height - totalHeight) / 2),
            max(18, size.height - totalHeight - 6))
        let bassTop = trebleTop + staffHeight + lineGap * 6
        // 小节宽按可用宽均分，下限 8 只防负宽：
        // 旧下限 24 在极窄画布总宽超画布硬裁
        // 右侧小节；现总宽恒 ≤ 画布宽-14。
        let measureWidth = max(
            8, (size.width - leftMargin - 14)
                / CGFloat(max(1, measuresPerPage)))
        let firstMeasure = Int64(page * measuresPerPage)
        let startTick = firstMeasure * parsed.ticksPerBar
        let endTick = startTick + Int64(measuresPerPage) * parsed.ticksPerBar
        var placed: [PlacedNote] = []
        // 二分切片取本页音符：旧版每页布局全表
        // 扫描过滤，50 万音符翻页即全扫一遍。
        for note in parsed.notes(startTickFrom: startTick,
                                 to: endTick)
        where note.channel == channel {
            let measure = Int(note.startTick / parsed.ticksPerBar
                              - firstMeasure)
            let frac = min(1, max(0,
                Double(note.startTick % parsed.ticksPerBar)
                    / Double(max(1, parsed.ticksPerBar))))
            // 小节内边距随小节宽收（宽小节 12、
            // 窄小节按 1/4），旧固定 12+（宽-24）
            // 在小节宽 <24 时 x 反向溢出小节左侧
            let inset = min(12, measureWidth / 4)
            let rawX = leftMargin
                + CGFloat(measure) * measureWidth
                + inset
                + CGFloat(frac) * (measureWidth - inset * 2)
            // 音符点钳进画布：极端音高 y 超界时
            // 钳到边缘仍可见（加线/符干/高亮同
            // 口径），x 不出左右留白
            let x = min(max(leftMargin + 6, rawX),
                        max(leftMargin + 6, size.width - 18))
            let treble = note.pitch >= 60
            let (step, sharp) = staffStep(note.pitch)
            // 高音谱表底线 E4(step 30)，低音谱表底线 G2(step 18)
            let baseStep = treble ? 30 : 18
            let top = treble ? trebleTop : bassTop
            let rawY = top + staffHeight
                - CGFloat(step - baseStep) * lineGap / 2
            let y = min(max(10, rawY),
                        max(10, size.height - 10))
            let durationBeats = Double(note.endTick - note.startTick)
                / Double(parsed.ticksPerBeat)
            let dotted = durationBeats >= 1.4 && durationBeats < 1.9
                || durationBeats >= 2.8 && durationBeats < 3.4
            placed.append(PlacedNote(note: note, point: CGPoint(x: x, y: y),
                                     treble: treble, sharp: sharp,
                                     dotted: dotted, flag: durationBeats < 0.9))
        }
        // 绘制封顶：本页音符超 1000 时按像素列+
        // 谱面行聚合取代表音（每音符头/符干/符尾
        // 多个图元，1000 音 ≈ ≤4000 图元/帧）；
        // 未超限原样，常规乐谱零视觉差。聚合后
        // beam/tie/休止判定都以代表集为准。
        if placed.count > 1000 {
            var items: [DrawCell] = []
            items.reserveCapacity(placed.count)
            for (index, placedNote) in placed.enumerated() {
                let row = Int((placedNote.point.y
                               / max(1, lineGap / 2)).rounded())
                    + (placedNote.treble ? 0 : 1000)
                items.append(DrawCell(
                    minX: Double(placedNote.point.x),
                    maxX: Double(placedNote.point.x),
                    row: row,
                    velocity: placedNote.note.velocity,
                    selected: false, count: 1,
                    representative: index))
            }
            let cells = PixelColumnAggregation.aggregate(
                items, width: Double(size.width), budget: 1000)
            let keep = Set(cells.map(\.representative))
            placed = placed.enumerated()
                .filter { keep.contains($0.offset) }
                .map(\.element)
        }
        // 休止判定预计算：placed 即本页本通道起始音符，
        // 无起始音符的小节偏移集合（与旧逐小节 contains 等价）。
        var measuresWithNotes = Set<Int>()
        for placedNote in placed {
            measuresWithNotes.insert(Int(
                placedNote.note.startTick / parsed.ticksPerBar
                    - firstMeasure))
        }
        let restMeasures = Set(0..<measuresPerPage)
            .subtracting(measuresWithNotes)
        // tie 字典索引：(pitch, channel, startTick) -> 首个下标，
        // 与旧 first{} 取首个匹配的语义一致。
        var indexByStart: [String: Int] = [:]
        for (index, placedNote) in placed.enumerated() {
            let key = "\(placedNote.note.pitch)|"
                + "\(placedNote.note.channel)|"
                + "\(placedNote.note.startTick)"
            if indexByStart[key] == nil { indexByStart[key] = index }
        }
        var tieNext: [Int: Int] = [:]
        for (index, placedNote) in placed.enumerated() {
            let key = "\(placedNote.note.pitch)|"
                + "\(placedNote.note.channel)|"
                + "\(placedNote.note.endTick)"
            if let next = indexByStart[key] { tieNext[index] = next }
        }
        // 连音线 beam（26.3.0，与安卓 beamPass 对齐；26.4.6
        // 随布局缓存预计算）：同谱表、
        // 同小节内相邻八分/十六分音符成组，统一符干方向
        // （离中线最远音决定），梁斜率随音高走向并钳制，
        // 每根符干至少 2.2 个线距；成组音符不再画符尾。
        var beamStemEnd: [Int: CGFloat] = [:]
        var beamUp: [Int: Bool] = [:]
        var beamBars: [(CGPoint, CGPoint, Bool)] = []
        let sortedIdx = placed.indices.sorted {
            placed[$0].note.startTick
                < placed[$1].note.startTick
        }
        for treble in [true, false] {
            var group: [Int] = []
            func closeGroup() {
                defer { group = [] }
                guard group.count >= 2 else { return }
                let top = treble ? trebleTop : bassTop
                let middleY = top + staffHeight / 2
                let far = group.max {
                    abs(placed[$0].point.y - middleY)
                        < abs(placed[$1].point.y - middleY)
                }!
                let up = placed[far].point.y > middleY
                let ys = group.map { placed[$0].point.y }
                var beamY = up ? ys.min()! - lineGap * 3.3
                               : ys.max()! + lineGap * 3.3
                let slope = (placed[group.last!].point.y
                             - placed[group.first!].point.y) * 0.3
                let dy = min(lineGap * 0.7, max(-lineGap * 0.7, slope))
                for (i, idx) in group.enumerated() {
                    let t = CGFloat(i) / CGFloat(group.count - 1)
                    let yAt = beamY + dy * t
                    let y = placed[idx].point.y
                    if up, yAt > y - lineGap * 2.2 {
                        beamY -= yAt - (y - lineGap * 2.2)
                    }
                    if !up, yAt < y + lineGap * 2.2 {
                        beamY += (y + lineGap * 2.2) - yAt
                    }
                }
                // 梁 Y 钳进画布：极端音高组梁不超界
                beamY = min(max(6, beamY),
                            max(6, size.height - 6))
                let headHalf = lineGap * 1.25 / 2 - 1
                for (i, idx) in group.enumerated() {
                    let t = CGFloat(i) / CGFloat(group.count - 1)
                    beamStemEnd[idx] = min(
                        max(6, beamY + dy * t),
                        max(6, size.height - 6))
                    beamUp[idx] = up
                }
                let first = placed[group.first!].point
                let last = placed[group.last!].point
                beamBars.append((
                    CGPoint(x: first.x + (up ? headHalf : -headHalf),
                            y: beamY),
                    CGPoint(x: last.x + (up ? headHalf : -headHalf),
                            y: min(max(6, beamY + dy),
                                   max(6, size.height - 6))),
                    up))
            }
            for idx in sortedIdx {
                let placedNote = placed[idx]
                guard placedNote.treble == treble, placedNote.flag else {
                    continue
                }
                if let prev = group.last {
                    let prevNote = placed[prev].note
                    let gap = placedNote.note.startTick - prevNote.startTick
                    let sameMeasure = placedNote.note.startTick
                        / parsed.ticksPerBar
                        == prevNote.startTick / parsed.ticksPerBar
                    if gap <= 0 || gap > parsed.ticksPerBeat / 2
                        || !sameMeasure {
                        closeGroup()
                    }
                }
                group.append(idx)
            }
            closeGroup()
        }
        return Layout(notes: placed, trebleTop: trebleTop, bassTop: bassTop,
                      lineGap: lineGap, leftMargin: leftMargin,
                      measureWidth: measureWidth, firstMeasure: firstMeasure,
                      restMeasures: restMeasures, tieNext: tieNext,
                      beamStemEnd: beamStemEnd, beamUp: beamUp,
                      beamBars: beamBars)
    }

    private func draw(context: GraphicsContext, size: CGSize, layout: Layout) {
        let lineGap = layout.lineGap
        let staffHeight = lineGap * 4
        let ink = pal.text
        // 当前小节底色
        let currentMeasure = parsed.tick(atSeconds: position) / parsed.ticksPerBar
        // position<0 = 静态层：不画小节底色（高亮层画）
        if position >= 0, currentMeasure >= layout.firstMeasure,
           currentMeasure < layout.firstMeasure
               + Int64(measuresPerPage) {
            let x = layout.leftMargin
                + CGFloat(currentMeasure - layout.firstMeasure) * layout.measureWidth
            // 高亮底色钳进画布上下界
            let highlightY = max(0, layout.trebleTop - 14)
            context.fill(Path(CGRect(
                x: x, y: highlightY,
                width: layout.measureWidth,
                height: min(size.height - highlightY,
                            staffHeight * 2
                                + lineGap * 6 + 28))),
                         with: .color(pal.accent.opacity(0.10)))
        }
        for top in [layout.trebleTop, layout.bassTop] {
            for line in 0..<5 {
                let y = top + CGFloat(line) * lineGap
                var path = Path()
                path.move(to: CGPoint(x: 12, y: y))
                path.addLine(to: CGPoint(
                    x: max(12, size.width - 12), y: y))
                context.stroke(path, with: .color(ink.opacity(0.75)), lineWidth: 1)
            }
        }
        // 谱号 + 拍号 + 调号：位置/字号随左边距
        // 缩放（窄屏 56 时谱号中心 22、拍号 40，
        // 旧固定 30/58 在 56 左边距下拍号压进
        // 第一小节、与音符重叠）
        let clefScale = min(1, layout.leftMargin / 74)
        let glyphGap = min(lineGap, max(10, layout.leftMargin / 4.2))
        let clefX = max(16, layout.leftMargin * 0.36)
        let timeX = max(clefX + 18, layout.leftMargin - max(14, glyphGap * 1.1))
        let trebleClefSize = min(64, glyphGap * 4.8 * clefScale)
        let bassClefSize = min(44, glyphGap * 3.2 * clefScale)
        let timeFontSize = min(26, glyphGap * 1.55 * clefScale)
        let keyFontSize = min(14, max(10, lineGap * 0.85))
        context.draw(Text("𝄞").font(.system(
                        size: trebleClefSize))
                        .foregroundColor(ink),
                     at: CGPoint(x: clefX, y: layout.trebleTop + staffHeight * 0.56),
                     anchor: .center)
        context.draw(Text("𝄢").font(.system(
                        size: bassClefSize))
                        .foregroundColor(ink),
                     at: CGPoint(x: clefX, y: layout.bassTop + staffHeight * 0.42),
                     anchor: .center)
        context.draw(Text("\(parsed.timeSignatureNumerator)")
                        .font(.system(size: timeFontSize, weight: .bold, design: .serif))
                        .foregroundColor(ink),
                     at: CGPoint(x: timeX, y: layout.trebleTop + lineGap),
                     anchor: .center)
        context.draw(Text("\(parsed.timeSignatureDenominator)")
                        .font(.system(size: timeFontSize, weight: .bold, design: .serif))
                        .foregroundColor(ink),
                     at: CGPoint(x: timeX, y: layout.trebleTop + lineGap * 3),
                     anchor: .center)
        if parsed.keySignatureSharps != 0 {
            let symbol = parsed.keySignatureSharps > 0 ? "♯" : "♭"
            let count = min(7, abs(parsed.keySignatureSharps))
            context.draw(Text("\(symbol)×\(count)")
                            .font(.system(size: keyFontSize,
                                          weight: .semibold))
                            .foregroundColor(ink),
                         at: CGPoint(x: 12,
                                     y: max(10, layout.trebleTop - max(12, keyFontSize))),
                         anchor: .leading)
        }
        // 小节线 + 小节号
        for measure in 0...measuresPerPage {
            let x = layout.leftMargin + CGFloat(measure) * layout.measureWidth
            for top in [layout.trebleTop, layout.bassTop] {
                var path = Path()
                path.move(to: CGPoint(x: x, y: top))
                path.addLine(to: CGPoint(x: x, y: top + staffHeight))
                context.stroke(path, with: .color(ink.opacity(0.75)), lineWidth: 1)
            }
            if measure < measuresPerPage {
                context.draw(Text("\(layout.firstMeasure + Int64(measure) + 1)")
                                .font(.system(size: 10))
                                .foregroundColor(pal.secondary),
                             at: CGPoint(x: x + 4,
                                         y: max(8, layout.trebleTop - 12)),
                             anchor: .leading)
            }
        }
        // 休止符：整小节空 → 全休止（判定已随布局预计算，P1-1）
        for measure in 0..<measuresPerPage {
            if layout.restMeasures.contains(measure) {
                let x = layout.leftMargin + CGFloat(measure) * layout.measureWidth
                    + layout.measureWidth / 2
                for top in [layout.trebleTop, layout.bassTop] {
                    context.fill(Path(CGRect(x: x - lineGap * 0.7,
                                             y: top + lineGap,
                                             width: lineGap * 1.4,
                                             height: lineGap * 0.45)),
                                 with: .color(ink.opacity(0.8)))
                }
            }
        }
        // 音符
        for (noteIndex, placed) in layout.notes.enumerated() {
            let active = placed.note.start <= position && position < placed.note.end
            let color = active ? pal.accent : ink
            let top = placed.treble ? layout.trebleTop : layout.bassTop
            let headW = lineGap * 1.25
            let headH = lineGap * 0.92
            // 加线
            var ledgerY = top - lineGap
            while ledgerY >= placed.point.y - 1 {
                drawLedger(context: context, x: placed.point.x, y: ledgerY,
                           width: headW + 8, color: ink)
                ledgerY -= lineGap
            }
            ledgerY = top + staffHeight + lineGap
            while ledgerY <= placed.point.y + 1 {
                drawLedger(context: context, x: placed.point.x, y: ledgerY,
                           width: headW + 8, color: ink)
                ledgerY += lineGap
            }
            if placed.sharp {
                context.draw(Text("♯").font(.system(size: lineGap * 1.5))
                                .foregroundColor(color),
                             at: CGPoint(
                                x: max(8, placed.point.x
                                       - headW * 0.95),
                                y: placed.point.y),
                             anchor: .center)
            }
            let head = CGRect(x: placed.point.x - headW / 2,
                              y: placed.point.y - headH / 2,
                              width: headW, height: headH)
            context.fill(Path(ellipseIn: head), with: .color(color))
            // 符干：高音区向下、低音区向上；beam 成组时统一方向
            // 并延长到梁（见上方 beamPass）
            let stemUp = layout.beamUp[noteIndex]
                ?? (placed.point.y > top + staffHeight / 2)
            let stemX = stemUp ? head.maxX - 1 : head.minX + 1
            // 符干端/符尾/附点钳进画布：边缘音符
            // 不戳出谱面框
            let stemEndY = min(
                max(4, layout.beamStemEnd[noteIndex]
                    ?? (stemUp
                        ? placed.point.y - lineGap * 3.2
                        : placed.point.y + lineGap * 3.2)),
                max(4, size.height - 4))
            var stem = Path()
            stem.move(to: CGPoint(x: stemX, y: placed.point.y))
            stem.addLine(to: CGPoint(x: stemX, y: stemEndY))
            context.stroke(stem, with: .color(color), lineWidth: 1.4)
            if placed.flag, layout.beamStemEnd[noteIndex] == nil {
                var flag = Path()
                flag.move(to: CGPoint(x: stemX, y: stemEndY))
                flag.addQuadCurve(
                    to: CGPoint(
                        x: min(size.width - 2,
                               stemX + lineGap * 1.1),
                        y: min(max(4, stemEndY
                                   + (stemUp ? lineGap * 1.4
                                             : -lineGap * 1.4)),
                               max(4, size.height - 4))),
                    control: CGPoint(
                        x: min(size.width - 2,
                               stemX + lineGap * 1.2),
                        y: stemEndY + (stemUp ? lineGap * 0.3
                                              : -lineGap * 0.3)))
                context.stroke(flag, with: .color(color), lineWidth: 1.6)
            }
            if placed.dotted {
                let dot = CGRect(
                    x: min(size.width - 6, head.maxX + 3),
                    y: min(max(2, placed.point.y - 2),
                           max(2, size.height - 6)),
                    width: 4, height: 4)
                context.fill(Path(ellipseIn: dot), with: .color(color))
            }
        }
        // 连梁本体：斜四边形，厚度 0.45 线距，向符干内侧
        for (p1, p2, up) in layout.beamBars {
            let thick = lineGap * 0.45 * (up ? 1 : -1)
            var bar = Path()
            bar.move(to: p1)
            bar.addLine(to: p2)
            bar.addLine(to: CGPoint(x: p2.x, y: p2.y + thick))
            bar.addLine(to: CGPoint(x: p1.x, y: p1.y + thick))
            bar.closeSubpath()
            context.fill(bar, with: .color(ink))
        }
        // 连音弧 tie（26.3.0，与安卓对齐）：同音高同通道、
        // 首尾相接的音符画弧，弧在符干反侧；跨页时画到页尾。
        let pageEndTick = (layout.firstMeasure
                           + Int64(measuresPerPage))
            * parsed.ticksPerBar
        for (noteIndex, placed) in layout.notes.enumerated() {
            let note = placed.note
            let next = layout.tieNext[noteIndex]
                .map { layout.notes[$0] }
            let top = placed.treble ? layout.trebleTop : layout.bassTop
            let stemUp = placed.point.y > top + staffHeight / 2
            let dir: CGFloat = stemUp ? 1 : -1
            let y = min(max(6, placed.point.y
                            + dir * lineGap * 0.85),
                        max(6, size.height - 6))
            let x1 = placed.point.x + lineGap * 0.55
            let x2: CGFloat
            if let next {
                x2 = next.point.x - lineGap * 0.55
            } else if note.endTick > pageEndTick {
                x2 = size.width - 14
            } else {
                continue
            }
            guard x2 > x1 + 4 else { continue }
            var arc = Path()
            arc.move(to: CGPoint(x: x1, y: y))
            arc.addQuadCurve(
                to: CGPoint(x: x2, y: y),
                control: CGPoint(x: (x1 + x2) / 2,
                                 y: y + dir * lineGap * 1.1))
            context.stroke(arc, with: .color(ink), lineWidth: 1.6)
        }
        if layout.notes.isEmpty {
            let midY = (layout.trebleTop + staffHeight + layout.bassTop) / 2
            context.draw(Text("本页该轨道无音符")
                            .font(.system(size: 13))
                            .foregroundColor(pal.secondary),
                         at: CGPoint(x: size.width / 2, y: midY),
                         anchor: .center)
        }
    }

    /// 高亮层绘制：当前小节底色 + 活跃音符头/符干
    /// accent 重描（几何与静态层同口径），其余不画。
    private func drawHighlight(context: GraphicsContext,
                               size: CGSize, layout: Layout) {
        let lineGap = layout.lineGap
        let staffHeight = lineGap * 4
        let currentMeasure = parsed.tick(atSeconds: position)
            / parsed.ticksPerBar
        if currentMeasure >= layout.firstMeasure,
           currentMeasure < layout.firstMeasure
               + Int64(measuresPerPage) {
            let x = layout.leftMargin
                + CGFloat(currentMeasure - layout.firstMeasure)
                * layout.measureWidth
            let highlightY = max(0, layout.trebleTop - 14)
            context.fill(Path(CGRect(
                x: x, y: highlightY,
                width: layout.measureWidth,
                height: min(size.height - highlightY,
                            staffHeight * 2
                                + lineGap * 6 + 28))),
                with: .color(pal.accent.opacity(0.10)))
        }
        let headW = lineGap * 1.25
        let headH = lineGap * 0.92
        for (noteIndex, placed) in layout.notes.enumerated()
        where placed.note.start <= position
            && position < placed.note.end {
            let top = placed.treble ? layout.trebleTop
                                    : layout.bassTop
            let head = CGRect(x: placed.point.x - headW / 2,
                              y: placed.point.y - headH / 2,
                              width: headW, height: headH)
            context.fill(Path(ellipseIn: head),
                         with: .color(pal.accent))
            let stemUp = layout.beamUp[noteIndex]
                ?? (placed.point.y > top + staffHeight / 2)
            let stemX = stemUp ? head.maxX - 1 : head.minX + 1
            let stemEndY = min(
                max(4, layout.beamStemEnd[noteIndex]
                    ?? (stemUp
                        ? placed.point.y - lineGap * 3.2
                        : placed.point.y + lineGap * 3.2)),
                max(4, size.height - 4))
            var stem = Path()
            stem.move(to: CGPoint(x: stemX, y: placed.point.y))
            stem.addLine(to: CGPoint(x: stemX, y: stemEndY))
            context.stroke(stem, with: .color(pal.accent),
                           lineWidth: 1.4)
        }
    }

    private func drawLedger(context: GraphicsContext, x: CGFloat, y: CGFloat,
                            width: CGFloat, color: Color) {
        var path = Path()
        path.move(to: CGPoint(x: x - width / 2, y: y))
        path.addLine(to: CGPoint(x: x + width / 2, y: y))
        context.stroke(path, with: .color(color.opacity(0.75)), lineWidth: 1)
    }
}
