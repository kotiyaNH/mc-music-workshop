import SwiftUI

/// UI2 全屏播放工作室：双态 canvas（深近黑 / 浅真浅底）
/// + 当前曲封面环境光（浅色降 alpha、单色灰阶），
/// 大艺术封面 / 极细进度 / 大播控，底部悬浮玻璃工具栏
/// 展开歌词·LCD·音色·音轨混音·卷帘五线谱面板。
/// 播放/seek/AB/变速/移调全走 CorePlayer，内容面板
/// 复用现成 DAW 视图只换挂载；一屏一层玻璃（面板为
/// cardStrong 卡面，不与工具栏玻璃叠层）。
struct UI2StudioView: View {
    /// 收起工作室 / 空库去曲库（父级注入，禁死按钮）
    let onClose: () -> Void

    @EnvironmentObject private var engine: CorePlayer
    @EnvironmentObject private var library: CoreLibrary
    @Environment(\.accessibilityReduceMotion)
    private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    /// iPhone 横屏 verticalSizeClass=.compact（高约
    /// 390pt）：纵向堆叠必溢出，改左右分栏/紧凑行。
    /// 竖屏恒 .regular，下方所有 compact 分支不触发，
    /// 竖屏布局零变化。iPad 横竖屏均 .regular 不受影响。
    @Environment(\.verticalSizeClass)
    private var verticalSizeClass
    private var isCompactHeight: Bool {
        verticalSizeClass == .compact
    }
    @ObservedObject private var themeStore = UI2ThemeStore.shared
    @ObservedObject private var desktop = DesktopStore.shared
    /// 显示歌词开关（同旧引擎 UserDefaults 键，
    /// 设置页与本页共用 AppStorage 真生效）
    @AppStorage("showLyrics") private var showLyrics = true

    @State private var palette: CoverPalette = .neutralPlaceholder
    @State private var panel: Panel = .none
    /// 面板半屏/全屏：半屏保留标题+播控+工具栏，
    /// 全屏面板占满只留进度+播控（轨道区不被挤）。
    @State private var panelExpanded = false
    @State private var seekDrag: Double?
    @State private var rollSegment = RollSegment.roll
    /// 音轨面板分屏比例（轨道占可用长比）：横竖
    /// 独立持久化，互不污染——旧版共用一个比例，
    /// 横屏拖宽轨道回竖屏就把混音挤到叠压，反之
    /// 亦然。竖屏沿用旧键（老用户分配不丢，默认
    /// 轨道 58%）；横屏新键默认轨道 55%（横向宽
    /// 裕，轨道吃更多小节、混音仍留足通道条）。
    // v2 键：布局重排后默认竖 52%/横 50%（旧 58/55
    // 把混音挤到通道条裁切），旧分配不沿用。
    @AppStorage("studioTrackMixerRatioV3")
    private var trackMixerRatioPortrait: Double = 0.44
    @AppStorage("studioTrackMixerRatioLandscapeV3")
    private var trackMixerRatioLandscape: Double = 0.50
    /// 拖动中的实时比例（不写 AppStorage）：旧版每帧
    /// 写 @AppStorage 触发 UserDefaults 同步+整页失效，
    /// 是拖动抽搐主因。松手才持久化一次。
    @State private var trackMixerLiveRatio: Double?
    @State private var trackMixerLiveHorizontal = false
    @State private var panelLiveRatio: Double?
    @State private var trackMixerDragStart:
        (ratio: Double, translation: CGFloat)?
    @State private var trackMixerDragging = false
    @State private var editorStatus: String?
    /// 半屏分屏比例（面板占内容高比）：中间分屏条
    /// 拖动自分配空间，持久化记住上次分配。
    @AppStorage("studioPanelRatioV2")
    private var panelRatio: Double = 0.54
    @State private var splitDragStartRatio:
        (ratio: Double, translation: CGFloat)?
    @State private var splitDragging = false
    @State private var didAutoLoad = false

    private enum Panel: Hashable {
        case none, lyrics, lcd, sound, tracksMixer, rollScore
        case editor
    }
    private enum RollSegment: Hashable { case roll, score }
    /// 音轨/混音单段模式当前段（默认混音：横屏
    /// 15 通道一屏看全诉求在混音段）。
    private enum TracksMixerSegment: Hashable {
        case tracks, mixer
    }
    @State private var tracksMixerSegment =
        TracksMixerSegment.mixer
    /// 当前是否单段模式（几何判定，见
    /// tracksMixerIsSingleMode）；面板头据此显隐
    /// 音轨/混音切换胶囊，分屏模式不留死开关。
    @State private var tracksMixerIsSingle = false

    /// 当前曲；无播放曲兜底曲库首曲，并同步 load 到
    /// engine（见 ensureLoaded），面板数据与显示曲一致。
    private var track: CoreTrack? {
        engine.currentTrack ?? library.tracks.first
    }

    private var isEmptyLibrary: Bool {
        engine.currentTrack == nil && library.tracks.isEmpty
    }

    var body: some View {
        ZStack {
            backdrop
            if isEmptyLibrary {
                emptyLibrary
            } else {
                studioContent
            }
        }
        .foregroundStyle(DesignTokens.ink)
        .tint(DesignTokens.accent)
        .animation(UI2Motion.resolve(
                       reduceMotion: reduceMotion,
                       .easeInOut(
                           duration: DesignTokens
                               .ambientTransition)),
                   value: palette)
        .animation(UI2Motion.resolve(
                       reduceMotion: reduceMotion,
                       .snappy(duration: 0.28)), value: panel)
        .animation(UI2Motion.resolve(
                       reduceMotion: reduceMotion,
                       .snappy(duration: 0.34)),
                   value: panelExpanded)
        // 旋转横竖屏布局切换走同一动画闸门平滑过渡
        .animation(UI2Motion.resolve(
                       reduceMotion: reduceMotion,
                       .snappy(duration: 0.34)),
                   value: isCompactHeight)
        .onChange(of: showLyrics) { _, show in
            if !show, panel == .lyrics {
                panel = .none
                panelExpanded = false
            }
        }
        .onChange(of: desktop.config.hiddenKinds) { _, _ in
            if !panelVisible(panel) {
                panel = .none
                panelExpanded = false
            }
            // 卷帘/五线谱选中段被隐藏时切到仍可见的段
            // （音轨面板上下同屏，隐藏哪段只撤哪段）
            if rollSegment == .roll,
               desktop.isHidden(.roll),
               !desktop.isHidden(.score) {
                rollSegment = .score
            } else if rollSegment == .score,
                      desktop.isHidden(.score),
                      !desktop.isHidden(.roll) {
                rollSegment = .roll
            }
        }
        .onAppear {
            PlaybackSettingsPersistence.shared.attach(engine)
        }
        .onChange(of: track?.id) { _, _ in
            editorStatus = nil
        }
        .task(id: library.tracks.first?.id) { ensureLoaded() }
        .task(id: track?.id) { await refreshPalette() }
    }

    /// 无播放曲时把兜底首曲 load 进 engine（不自动播），
    /// 只做一次，避免用户停播/清曲后被反复劫持。
    private func ensureLoaded() {
        guard !didAutoLoad, engine.currentTrack == nil,
              let first = library.tracks.first else { return }
        didAutoLoad = true
        engine.playFromLibrary(first, queue: library.tracks,
                               library: library,
                               autoplay: false)
    }

    /// 环境光跟随播放曲：新色就绪前保留旧色，0.45s
    /// 平滑过渡不闪烁；同步喂全局环境光 store。
    private func refreshPalette() async {
        guard let track else { return }
        let trackID = track.id
        guard let sig = await MidiCoverArtEngine
            .extractSignature(track: track),
              !Task.isCancelled,
              self.track?.id == trackID else {
            // 提取失败不残留上一首环境光冒充当前曲
            if !Task.isCancelled,
               self.track?.id == trackID {
                palette = .neutralPlaceholder
                UI2AmbientStore.shared.setPlayback(nil)
            }
            return
        }
        let custom = MidiCoverArtEngine
            .customURL(fingerprint: sig.fingerprint)
        if let data = try? Data(contentsOf: custom),
           let image = UIImage(data: data) {
            palette = CoverPalette.fromCustomImage(image)
        } else {
            palette = sig.palette
        }
        UI2AmbientStore.shared.setPlayback(palette)
    }

    // MARK: - 背景：封面环境光（浅色降 alpha）+ ambientVeil

    private var backdrop: some View {
        // 浅色真浅底：环境光 alpha 降至深色 45%，
        // 单色经 themed 转灰阶；veil 深黑压亮 / 浅白提亮
        let glowScale = colorScheme == .dark ? 1.0 : 0.45
        let glow = DesignTokens.themed(palette.ambientGlowColor)
        let glowAccent = DesignTokens.themed(palette.accentColor)
        return ZStack {
            DesignTokens.canvas
            UI2WallpaperBackdropLayer()
            if desktop.config.blurPercent > 0.5 {
                Group {
            RadialGradient(
                colors: [glow.opacity(0.65 * glowScale),
                         glow.opacity(0.22 * glowScale),
                         .clear],
                center: UnitPoint(x: 0.5, y: 0.16),
                startRadius: 30, endRadius: 620)
            RadialGradient(
                colors: [glowAccent.opacity(0.20 * glowScale),
                         .clear],
                center: UnitPoint(x: 0.88, y: 0.72),
                startRadius: 20, endRadius: 460)
                }
                .blur(radius: desktop.config.blurPercent * 0.35)
                .opacity(0.25
                         + desktop.config.blurPercent / 100 * 0.75)
            }
            GradientBlurMelt(
                melt: palette.cardBottomMeltColor,
                glow: palette.ambientGlowColor,
                start: 0.30, strength: glowScale)
            LinearGradient(
                colors: [DesignTokens.ambientVeil.opacity(0.3),
                         DesignTokens.ambientVeil],
                startPoint: UnitPoint(x: 0.5, y: 0.38),
                endPoint: .bottom)
        }
        .ignoresSafeArea()
    }

    // MARK: - 空库：单行提示 + 去曲库

    private var emptyLibrary: some View {
        VStack(spacing: 18) {
            Text("曲库是空的，先导入 MIDI")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(DesignTokens.inkSecondary)
                .multilineTextAlignment(.center)
            WhiteCapsuleButton(title: "去曲库") { onClose() }
                .frame(maxWidth: 240)
        }
        .padding(.horizontal, DesignTokens.margin)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - 主内容

    /// 底部贴边口径：模态卡已贴物理底边且不还底部
    /// 安全区，内容框底边即物理底边；内层再
    /// ignoresSafeArea(.bottom) 会按底部 safe inset
    /// 二次扩张、把工具栏胶囊顶出屏外截断一半。
    /// 故先实测该 inset 并等量加进底部 padding
    /// 抵消扩张，工具栏恒完整落在物理底边上方
    /// 14pt（横屏 8pt），与机型 inset 无关。
    private var studioContent: some View {
        GeometryReader { geo in
            studioContentBody(
                bottomSafeInset: geo.safeAreaInsets.bottom)
                .frame(width: geo.size.width,
                       height: geo.size.height)
        }
    }

    private func studioContentBody(
        bottomSafeInset: CGFloat) -> some View {
        Group {
            if panel != .none, panelExpanded {
                // 全屏：面板占满，标题收进面板头一行，
                // 只留进度+播控，不再三处重复标题挤轨道区。
                // 横屏进度与播控同行，面板内容拿到
                // 240+ 高，混音通道条（最小 200）整条
                // 可见不用纵滚。
                // 面板硬封顶：内容最小高（编辑卡等）
                // 曾撑爆 VStack 把播控顶出屏外只露半圆。
                // 预留进度+播控+间距，面板只拿余量。
                // 真机修复：旧预留竖 153 恰等于
                // 名义高（进度49+播控76+距28），
                // 进度时间字行高实际约 52，总高超
                // 容器后 VStack 居中溢出、播控半切
                // 屏外。现进度定高 52、播控定高 76、
                // 预留竖 168（余量 12）/横 76
                // （行高 60+距 8+余量 8），播控
                // 完整保留不半露。
                GeometryReader { geo in
                VStack(spacing: isCompactHeight ? 8 : 14) {
                    panelBlock
                        .frame(height: max(120,
                            geo.size.height
                            - (isCompactHeight ? 76 : 168)))
                        .clipped()
                    if isCompactHeight {
                        HStack(spacing: 16) {
                            UI2SeekLeaf(
                                seekDrag: $seekDrag,
                                accent: DesignTokens.accent)
                                .frame(maxWidth: .infinity)
                            controls
                                .fixedSize(horizontal: true,
                                           vertical: false)
                        }
                        .frame(height: 60)
                    } else {
                        UI2SeekLeaf(seekDrag: $seekDrag,
                                    accent: DesignTokens.accent)
                            .frame(height: 52)
                        controls
                            .frame(height: 76)
                    }
                }
                }
            } else if panel != .none, isCompactHeight {
                // 横屏半屏：面板全宽占上（轨道/卷帘吃满
                // 横向宽度），底部两紧凑行——进度与播控
                // 同行、AB/变速/移调与工具栏同行，标题
                // 收进面板头（见 panelHeader），收起钮
                // 也在面板头。390 高下固定件约 128，
                // 面板仍有 210+，不像竖屏分屏被压到 109。
                GeometryReader { geo in
                VStack(spacing: 8) {
                    panelBlock
                        .frame(height: max(100,
                            geo.size.height - 136))
                        .clipped()
                    HStack(spacing: 16) {
                        UI2SeekLeaf(
                            seekDrag: $seekDrag,
                            accent: DesignTokens.accent)
                            .frame(maxWidth: .infinity)
                        // 播控按自然宽单行，剩余全给进度条
                        controls
                            .fixedSize(horizontal: true,
                                       vertical: false)
                    }
                    HStack(spacing: 12) {
                        secondaryControls
                            .fixedSize(horizontal: true,
                                       vertical: false)
                        toolbar
                    }
                }
                }
            } else if panel != .none {
                // 半屏分屏：中间分屏条拖动自分配面板/
                // 底部空间（轨道想大就往下拉）。面板
                // 拉大后底部先撤 AB/变速/移调、再撤
                // 标题+工具栏，只留进度+播控——切换到
                // 音轨状态用不上的不占地方。
                GeometryReader { geo in
                    // 底部可选件按剩余空间逐级撤：面板
                    // 高度连续变化不跳变，空间不够先撤
                    // AB/变速/移调，再撤标题，最后工具栏
                    let panelH = panelHeight(
                        total: geo.size.height)
                    let remaining = geo.size.height
                        - panelH - splitReserve
                    // 可选件按累计真实高逐级撤（真机
                    // 修复）：工具栏 52+距10=62、标题
                    // 50+距10=60、次级 44+距10=54。
                    // 旧阈值各自独立判，remaining=124
                    // 时三件同显需 176，VStack 溢出
                    // 把播控/工具栏顶出屏外半切重影。
                    // 编辑面板内已有歌名，标题行恒撤
                    // 防同名两遍（真机录屏）。
                    let showToolbar = remaining >= 62
                    let showTitle = panel != .editor
                        && remaining >= 122
                    let showSecondary = remaining
                        >= (panel == .editor ? 116 : 176)
                    VStack(spacing: 10) {
                        header
                        panelBlock.frame(height: panelH)
                            .clipped()
                        splitDivider(
                            total: geo.size.height)
                        if showTitle {
                            titleRow
                                .transition(.gradientBlurPop)
                        }
                        UI2SeekLeaf(
                            seekDrag: $seekDrag,
                            accent: DesignTokens.accent)
                            .frame(height: 52)
                        controls
                            .frame(height: 76)
                        if showSecondary {
                            secondaryControls
                                .transition(.gradientBlurPop)
                        }
                        if showToolbar {
                            toolbar
                                .transition(.gradientBlurPop)
                        }
                        Spacer(minLength: 0)
                    }
                }
            } else if isCompactHeight {
                // 横屏播放页：封面左、标题/进度/播控/
                // 次级/工具栏右栏纵排，顶栏通栏。封面
                // 边长按可用高与宽钳制（小屏 SE 横屏
                // 667×375 也不溢出），右栏固定件约
                // 286 高，390 屏高内完整放下不滚动。
                VStack(spacing: 8) {
                    header
                    GeometryReader { geo in
                        let side = min(
                            geo.size.height,
                            max(150, geo.size.width * 0.38))
                        HStack(alignment: .center,
                               spacing: 20) {
                            coverBlock(side: side)
                                .transition(
                                    .gradientBlurPop)
                            VStack(spacing: 8) {
                                titleRow
                                UI2SeekLeaf(
                                    seekDrag: $seekDrag,
                                    accent: DesignTokens
                                        .accent)
                                controls
                                secondaryControls
                                toolbar
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .frame(maxWidth: .infinity,
                               maxHeight: .infinity)
                    }
                }
            } else {
                VStack(spacing: 14) {
                    header
                    coverBlock()
                        .transition(.gradientBlurPop)
                    titleRow
                    UI2SeekLeaf(seekDrag: $seekDrag,
                                accent: DesignTokens.accent)
                    controls
                    secondaryControls
                    toolbar
                }
            }
        }
        // 横向安全区（灵动岛侧）由系统安全区避让，
        // 这里只加常规边距；横屏放宽 720 上限吃满
        // 宽度、上下边距收紧给内容让高。
        .padding(.horizontal, DesignTokens.margin)
        .padding(.top, isCompactHeight ? 6 : 10)
        // 底部 padding = 贴边距 + 实测 bottom inset，
        // 与下方 ignoresSafeArea 的扩张等量抵消
        // （见 studioContent 注释），胶囊不截断
        .padding(.bottom, (isCompactHeight ? 8 : 14)
                 + bottomSafeInset)
        .frame(maxWidth: isCompactHeight ? .infinity : 720)
        .frame(maxWidth: .infinity)
        // 播控贴物理底边（同 Dock 口径），
        // 不再安全区+16 靠上留大黑条
        .ignoresSafeArea(.container, edges: .bottom)
    }

    /// 半屏固定件底线：顶栏 44 + 分屏条 36 +
    /// 进度定高 52 + 播控定高 76 + 行距 40 +
    /// 余量 8 = 256。面板上限 = 总高 - 此值，
    /// 底部进度+播控完整不半切。
    private var splitReserve: CGFloat { 256 }

    /// 比例有效区间（单一钳制口径）：布局与拖动
    /// 共用同一组上下限。旧版拖动钳 0.32...0.86、
    /// 布局再钳一遍面板高，两层钳制不一致——大半
    /// 拖动行程落在布局钳死区里，比例在变、面板
    /// 不动，反向拖还要先走完死区，就是「分屏条
    /// 拖不动/不跟手」的根因。现拖动直接钳到布局
    /// 有效区间，起拖点取当前有效比例（持久化旧值
    /// 在区间外也不跳变/不留死区），位移按可用长
    /// 1:1 换算，更新不包动画，实时跟手指。
    private func ratioBounds(avail: CGFloat,
                             minFirst: CGFloat,
                             minSecond: CGFloat)
        -> ClosedRange<Double> {
        guard avail > 0 else { return 0.5...0.5 }
        let lower = min(1, max(0, Double(minFirst / avail)))
        let upper = min(1, max(lower,
                               Double((avail - minSecond)
                                      / avail)))
        return lower...upper
    }

    private func clampedRatio(_ ratio: Double,
                              _ bounds: ClosedRange<Double>)
        -> Double {
        min(bounds.upperBound, max(bounds.lowerBound, ratio))
    }

    /// 轨道/混音比例读写按方向分流（横竖独立键），
    /// 复位默认值同理：竖 58%、横 55%。
    private func trackMixerStoredRatio(horizontal: Bool)
        -> Double {
        if trackMixerDragging,
           trackMixerLiveHorizontal == horizontal,
           let live = trackMixerLiveRatio {
            return live
        }
        return horizontal ? trackMixerRatioLandscape
                          : trackMixerRatioPortrait
    }

    /// 拖动中只写 live（不落盘）；非拖动（双击/无障碍）
    /// 直接持久化。
    private func setTrackMixerRatio(_ ratio: Double,
                                    horizontal: Bool) {
        if trackMixerDragging {
            trackMixerLiveRatio = ratio
            trackMixerLiveHorizontal = horizontal
        } else if horizontal {
            trackMixerRatioLandscape = ratio
        } else {
            trackMixerRatioPortrait = ratio
        }
    }

    private func commitTrackMixerRatio(horizontal: Bool) {
        if let live = trackMixerLiveRatio {
            if horizontal {
                trackMixerRatioLandscape = live
            } else {
                trackMixerRatioPortrait = live
            }
        }
        trackMixerLiveRatio = nil
    }

    private func trackMixerDefaultRatio(horizontal: Bool)
        -> Double {
        horizontal ? 0.50 : 0.44
    }

    /// 轨道/混音比例有效区间：下限用内容真实最小，
    /// 不再用低于真实最小的旧底线（竖 140/120、
    /// 横 240/200）——旧底线下固定行/工具栏放不下，
    /// 内容溢出定高/定宽框压到另一段上叠压裁切。
    /// - avail 足够：两段各守真实最小，区间内 1:1 拖。
    /// - avail 不足：比例兜底——缺口从两段真实最小
    ///   同步让步（有效最小随缺口等量下调、但不低于
    ///   硬底线），区间随 avail 缩小连续变宽、无跳变，
    ///   分配仍按存储比例钳制，分屏条照常可拖；
    ///   硬底线 = 固定件总长（竖轨道工具栏 44+分隔 1
    ///   +卡内边距 8+音轨头 54+标尺 22=129、混音头
    ///   30+分隔 1=31；横轨道工具栏固定件 ≈330、
    ///   混音双通道条 88×2+距 6+边距 8=190），守住
    ///   硬底线固定件永不溢出，弹性区（lane/通道条）
    ///   在各自 ScrollView 内滚动不叠压。
    /// - avail 连硬底线都放不下：钉住轨道硬底线、
    ///   混音拿余量裁切滚动，区间收成一点；此时
    ///   分屏条拖动不写比例（见 divider），不毁掉
    ///   空间恢复后要用的存储分配。
    private func trackMixerBounds(avail: CGFloat,
                                  minFirst: CGFloat,
                                  minSecond: CGFloat,
                                  hardFirst: CGFloat,
                                  hardSecond: CGFloat)
        -> ClosedRange<Double> {
        guard avail > 0 else { return 0.5...0.5 }
        if avail >= minFirst + minSecond {
            return ratioBounds(avail: avail,
                               minFirst: minFirst,
                               minSecond: minSecond)
        }
        let deficit = minFirst + minSecond - avail
        let effFirst = max(hardFirst, minFirst - deficit)
        let effSecond = max(hardSecond,
                            minSecond - deficit)
        if effFirst + effSecond <= avail {
            return ratioBounds(avail: avail,
                               minFirst: effFirst,
                               minSecond: effSecond)
        }
        let pinned = min(1, max(0,
                                Double(hardFirst / avail)))
        return pinned...pinned
    }

    private func panelRatioBounds(total: CGFloat)
        -> ClosedRange<Double> {
        // 面板至少 160（极矮时底线让步）、至多
        // 总高减固定件底线；下限同旧版 min(220, 40%)
        let maxPanel = max(160, total - splitReserve)
        return ratioBounds(
            avail: total,
            minFirst: min(220, total * 0.4),
            minSecond: total - maxPanel)
    }

    /// 面板高：有效比例 × 总高，与拖动钳制同口径，
    /// 拖多少面板就动多少，无死区。
    private func panelHeight(total: CGFloat) -> CGFloat {
        // 取整到 pt：小数高逐帧变化让整面板文字/Canvas
        // 每帧重排重绘，拖动抽搐；取整后同 pt 内不重排。
        (total * CGFloat(clampedRatio(
            panelLiveRatio ?? panelRatio,
            panelRatioBounds(total: total)))).rounded()
    }

    /// 分屏条：抓取区整宽 × 36（可见胶囊 56×6，
    /// 拖动中加深），minimumDistance 0 按下即跟、
    /// 位移 1:1 分配空间不包动画，双击复位 42%
    /// （钳进有效区间），无障碍可调。
    private func splitDivider(total: CGFloat) -> some View {
        let bounds = panelRatioBounds(total: total)
        let effective = clampedRatio(
            panelLiveRatio ?? panelRatio, bounds)
        return Capsule()
            .fill(DesignTokens.inkSecondary
                .opacity(splitDragging ? 0.9 : 0.55))
            .frame(width: 56, height: 6)
            .frame(maxWidth: .infinity, minHeight: 36)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        // 全程禁隐式动画 + 只写 live 比例
                        // 不落盘，松手才持久化（抽搐根治）
                        var txn = Transaction()
                        txn.animation = nil
                        withTransaction(txn) {
                            if splitDragStartRatio == nil {
                                splitDragStartRatio = (
                                    effective,
                                    value.translation.height)
                                splitDragging = true
                            }
                            guard let start =
                                    splitDragStartRatio
                            else { return }
                            let raw = start.ratio + Double(
                                (value.translation.height
                                 - start.translation)
                                    / max(1, total))
                            let clamped = clampedRatio(
                                raw, bounds)
                            panelLiveRatio = clamped
                            if raw != clamped {
                                splitDragStartRatio = (
                                    clamped,
                                    value.translation.height)
                            }
                        }
                    }
                    .onEnded { _ in
                        var txn = Transaction()
                        txn.animation = nil
                        withTransaction(txn) {
                            if let live = panelLiveRatio {
                                panelRatio = live
                            }
                            panelLiveRatio = nil
                            splitDragStartRatio = nil
                            splitDragging = false
                        }
                    })
            .simultaneousGesture(
                TapGesture(count: 2).onEnded {
                    withAnimation(UI2Motion.resolve(
                        reduceMotion: reduceMotion,
                        .snappy(duration: 0.3))) {
                        panelRatio = clampedRatio(0.54, bounds)
                    }
                })
            .accessibilityLabel("调整面板大小")
            .accessibilityValue(
                "\(Int((effective * 100).rounded()))%")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment:
                    panelRatio = clampedRatio(
                        effective + 0.05, bounds)
                case .decrement:
                    panelRatio = clampedRatio(
                        effective - 0.05, bounds)
                @unknown default:
                    break
                }
            }
    }

    private var header: some View {
        HStack {
            glassRoundButton("chevron.down", label: "收起工作室") {
                onClose()
            }
            Spacer()
            if let track {
                Text(track.subtitle(displayTitle: library.displayTitle(for: track)))
                    .truncationMode(.middle)
                    .font(.system(size: 12, weight: .medium,
                                  design: .monospaced))
                    .foregroundStyle(DesignTokens.inkSecondary)
                    .lineLimit(1)
            }
            Spacer()
            Color.clear.frame(width: 44, height: 44)
        }
    }

    private func glassRoundButton(_ icon: String, label: String,
                                  size: CGFloat = 44,
                                  action: @escaping () -> Void)
        -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(DesignTokens.ink)
                .frame(width: size, height: size)
                .liquidGlassSurface(in: Circle(),
                                    interactive: true)
                .contentShape(Circle())
                // 横屏面板头视觉 38，命中补回 44
                .expandedTouchTarget(
                    horizontal: max(0, (44 - size) / 2),
                    vertical: max(0, (44 - size) / 2))
        }
        .buttonStyle(PressScaleButtonStyle())
        .accessibilityLabel(label)
    }

    // MARK: - 大封面（柔投影，无生硬描边）

    /// side 非空=横屏定边长小封面；空=竖屏大封面
    /// 原样（上限 420、占满剩余空间居中）。
    @ViewBuilder
    private func coverBlock(side: CGFloat? = nil)
        -> some View {
        if let track {
            CoverArtView(track: track,
                         onPalette: { newPalette in
                             // 长按换自定义封面后环境光同步
                             palette = newPalette
                             UI2AmbientStore.shared
                                 .setPlayback(newPalette)
                         })
                .equatable()
                .aspectRatio(1, contentMode: .fit)
                .frame(maxWidth: side ?? 420,
                       maxHeight: side ?? 420)
                .overlay {
                    // 封面底部渐变模糊融进环境色
                    ZStack {
                        CoverArtView(track: track,
                                     menuEnabled: false)
                            .equatable()
                            .scaleEffect(1.10)
                            .blur(radius: 10)
                            .mask(LinearGradient(
                                stops: [
                                    .init(color: .clear,
                                          location: 0.52),
                                    .init(color: .black
                                        .opacity(0.6),
                                          location: 0.80),
                                    .init(color: .black,
                                          location: 1),
                                ],
                                startPoint: .top,
                                endPoint: .bottom))
                        GradientBlurMelt(
                            melt: palette
                                .cardBottomMeltColor,
                            glow: palette.ambientGlowColor,
                            start: 0.55, strength: 0.9)
                    }
                    .allowsHitTesting(false)
                }
                .clipShape(RoundedRectangle(
                    cornerRadius: DesignTokens.largeCardRadius,
                    style: .continuous))
                .shadow(color: DesignTokens
                            .themed(palette.ambientGlowColor)
                            .opacity(colorScheme == .dark
                                     ? 0.45 : 0.25),
                        radius: 24, y: 12)
                .shadow(color: DesignTokens.shadow,
                        radius: 14, y: 8)
                .scaleEffect(engine.isPlaying && !reduceMotion
                             ? 1 : 0.97)
                .animation(UI2Motion.resolve(
                               reduceMotion: reduceMotion,
                               .easeInOut(duration: 0.35)),
                           value: engine.isPlaying)
                .frame(maxWidth: side ?? .infinity,
                       maxHeight: side ?? .infinity,
                       alignment: .top)
        }
    }

    // MARK: - 标题 / 收藏 / 编辑

    private var titleRow: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(track.map { library.displayTitle(for: $0) }
                     ?? "未在播放")
                    .font(DesignTokens.titleFont(
                        isCompactHeight ? 22 : 26))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                if !subtitleText.isEmpty {
                    Text(subtitleText)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(DesignTokens.inkSecondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            if let track {
                glassRoundButton(
                    library.isFavorite(track)
                        ? "heart.fill" : "heart",
                    label: library.isFavorite(track)
                        ? "取消收藏" : "收藏") {
                    library.toggleFavorite(track)
                }
                glassRoundButton("pencil.and.list.clipboard",
                                 label: "MIDI 编辑") {
                    togglePanel(.editor)
                }
            }
        }
    }

    private var subtitleText: String {
        guard let track else { return "" }
        // 未命名曲目小字：原始文件名+大小+添加日期
        if let detail = track.unnamedDetailSubtitle(
            displayTitle: library.displayTitle(for: track)) {
            return detail
        }
        return "\(track.channelCount) 通道 · "
            + "\(track.noteCount) 音符"
    }
}

// MARK: - 进度 / 播控

extension UI2StudioView {
    private var controls: some View {
        // 横屏单行紧凑：间距 26→14、主钮 76→60，
        // 与进度同行/进右栏都不挤；竖屏原尺寸。
        HStack(spacing: isCompactHeight ? 14 : 26) {
            plainIconButton(loopIcon,
                            label: engine.loopMode.label,
                            active: engine.loopMode != .list) {
                cycleLoopMode()
            }
            plainIconButton("backward.end.fill", label: "上一首",
                            size: 30) {
                stepTrack(-1)
            }
            // 过渡/加载转圈全归 WhiteCircleButton 内
            // 单份处理：此处禁再叠 contentTransition
            // （与钮内 Image 双份 replace 叠跑成
            // 重影），禁 overlay 转圈压图标（同色
            // 叠暂停符成叠图标）。SF2 加载中转圈
            // 独占图标槽明示，不假装在播。
            WhiteCircleButton(
                systemImage: engine.isPlaying
                    || engine.isLoadingSoundFont
                    ? "pause.fill" : "play.fill",
                size: isCompactHeight ? 60 : 76,
                isLoading: engine.isLoadingSoundFont) {
                togglePlay()
            }
            .accessibilityLabel(engine.isLoadingSoundFont
                                ? "音色加载中"
                                : engine.isPlaying
                                    ? "暂停" : "播放")
            plainIconButton("forward.end.fill", label: "下一首",
                            size: 30) {
                stepTrack(1)
            }
            plainIconButton("stop.fill", label: "停止") {
                engine.stopPlayback()
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var loopIcon: String {
        switch engine.loopMode {
        case .list: return "repeat"
        case .one: return "repeat.1"
        case .shuffle: return "shuffle"
        case .off: return "repeat"
        }
    }

    private func cycleLoopMode() {
        switch engine.loopMode {
        case .list: engine.loopMode = .one
        case .one: engine.loopMode = .shuffle
        case .shuffle: engine.loopMode = .off
        case .off: engine.loopMode = .list
        }
    }

    private func togglePlay() {
        if engine.currentTrack == nil, let track {
            engine.playFromLibrary(track, queue: library.tracks,
                                   library: library)
        } else {
            engine.togglePlay()
        }
    }

    /// 上/下首统一走 engine.next()/previous()（W5）：
    /// 上一首 >3 秒回曲首、下一首尊重 loopMode
    /// （随机/列表循环/播完停）、按 wantsPlayback
    /// 播放意图续播，口径与锁屏远程命令一致，
    /// 不再自算下标分叉。队列为空先按曲库顺序
    /// setQueue 建队列（定位当前曲，无当前曲定位
    /// 首曲），再交给 next/previous 步进。
    private func stepTrack(_ delta: Int) {
        if engine.queue.isEmpty {
            guard !library.tracks.isEmpty else { return }
            // 队列为空但有当前曲且已播 >3 秒：上一首
            // 先回曲首（同 previous() 口径），不建
            // 队列重载打断当前位置。
            if delta < 0, engine.currentTrack != nil,
               engine.position > 3 {
                engine.seek(to: 0)
                return
            }
            let hadCurrent = engine.currentTrack != nil
            let start = engine.currentTrack.flatMap { current in
                library.tracks.firstIndex { $0.id == current.id }
            } ?? 0
            engine.setQueue(library.tracks, startAt: start,
                            autoplay: engine.wantsPlayback)
            // 原本无当前曲：setQueue 已落首曲待播，
            // 不再步进跳过首曲（上一首亦停首曲）。
            guard hadCurrent else { return }
        }
        if delta > 0 {
            engine.next()
        } else {
            engine.previous()
        }
    }

    private func plainIconButton(_ icon: String, label: String,
                                 size: CGFloat = 22,
                                 active: Bool = false,
                                 action: @escaping () -> Void)
        -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(active ? DesignTokens.accent
                                        : DesignTokens.ink)
                .frame(width: isCompactHeight ? 44 : 48,
                       height: isCompactHeight ? 44 : 48)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleButtonStyle())
        .accessibilityLabel(label)
    }

    /// AB 设点/清除 + 变速 Menu + 移调 ±
    private var secondaryControls: some View {
        HStack(spacing: isCompactHeight ? 8 : 10) {
            abCapsule
            speedMenu
            transposeCapsule
        }
        .frame(maxWidth: .infinity)
    }

    private var abCapsule: some View {
        HStack(spacing: 2) {
            abButton("A", set: engine.abA != nil,
                     enabled: engine.currentTrack != nil) {
                engine.setABPointA()
            }
            abButton("B", set: engine.abB != nil,
                     enabled: engine.abA != nil
                         && engine.currentTrack != nil) {
                engine.setABPointB()
            }
            if engine.abA != nil || engine.abB != nil {
                Button { engine.clearAB() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(DesignTokens.inkSecondary)
                        .frame(width: 30, height: 36)
                        .contentShape(Rectangle())
                        .expandedTouchTarget(horizontal: 7,
                                             vertical: 4)
                }
                .buttonStyle(PressScaleButtonStyle())
                .accessibilityLabel("清除 AB 循环")
            }
        }
        .padding(.horizontal, 6)
        .liquidGlassSurface(in: Capsule(), interactive: true)
    }

    private func abButton(_ label: String, set: Bool,
                          enabled: Bool = true,
                          action: @escaping () -> Void)
        -> some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 13, weight: .bold,
                              design: .monospaced))
                .foregroundStyle(set ? DesignTokens.primaryInk
                                     : DesignTokens.ink)
                .frame(width: 36, height: 36)
                .background {
                    if set {
                        Circle().fill(DesignTokens.primaryFill)
                    }
                }
                .contentShape(Circle())
                .expandedTouchTarget(horizontal: 4,
                                     vertical: 4)
        }
        .buttonStyle(PressScaleButtonStyle())
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.4)
        .accessibilityLabel("设 AB 循环 \(label) 点")
        .accessibilityValue(set ? "已设置" : "未设置")
        .accessibilityAddTraits(set ? .isSelected : [])
    }

    private var speedMenu: some View {
        Menu {
            ForEach(CorePlayer.speeds, id: \.self) { speed in
                Button {
                    engine.setRate(speed)
                } label: {
                    Label(String(format: "%.2g×", speed),
                          systemImage: engine.rate == speed
                              ? "checkmark" : "gauge")
                }
            }
        } label: {
            Text(String(format: "%.2f×", engine.rate))
                .font(.system(size: 14, weight: .semibold,
                              design: .monospaced))
                .foregroundStyle(DesignTokens.ink)
                .frame(minWidth: 58, minHeight: 44)
                .liquidGlassSurface(in: Capsule(),
                                    interactive: true)
                .contentShape(Capsule())
        }
        .accessibilityLabel("变速")
    }

    private var transposeCapsule: some View {
        HStack(spacing: 0) {
            Button {
                engine.setTranspose(engine.transpose - 1)
            } label: {
                Image(systemName: "minus")
                    .frame(width: 38, height: 44)
                    .contentShape(Rectangle())
                    .expandedTouchTarget(horizontal: 3)
            }
            .disabled(engine.transpose <= -12)
            .opacity(engine.transpose <= -12 ? 0.35 : 1)
            .accessibilityLabel("降半音")
            Text(transposeText)
                .font(.system(size: 14, weight: .semibold,
                              design: .monospaced))
                .frame(minWidth: 34)
            Button {
                engine.setTranspose(engine.transpose + 1)
            } label: {
                Image(systemName: "plus")
                    .frame(width: 38, height: 44)
                    .contentShape(Rectangle())
                    .expandedTouchTarget(horizontal: 3)
            }
            .disabled(engine.transpose >= 12)
            .opacity(engine.transpose >= 12 ? 0.35 : 1)
            .accessibilityLabel("升半音")
        }
        .buttonStyle(PressScaleButtonStyle())
        .foregroundStyle(DesignTokens.ink)
        .liquidGlassSurface(in: Capsule(), interactive: true)
    }

    private var transposeText: String {
        engine.transpose > 0 ? "+\(engine.transpose)"
                             : "\(engine.transpose)"
    }
}

// MARK: - 底部悬浮玻璃工具栏 + 面板

extension UI2StudioView {
    private func togglePanel(_ target: Panel) {
        withAnimation(UI2Motion.resolve(
            reduceMotion: reduceMotion,
            .snappy(duration: 0.34))) {
            panel = panel == target ? .none : target
            if panel == .none { panelExpanded = false }
        }
    }

    /// 纯图标工具栏：歌词和弦 / LCD / 音色 | 音轨混音 /
    /// 卷帘五线谱，点展开、再点收起。
    /// 面板可见性：显示歌词开关管歌词入口，模块隐藏
    /// 管音色/音轨混音/卷帘五线谱（双段两项全藏才撤
    /// 入口，只藏一项时分段只剩另一项，见 panelHeader）。
    private func panelVisible(_ target: Panel) -> Bool {
        switch target {
        case .none, .lcd, .editor: return true
        case .lyrics: return showLyrics
        case .sound: return !desktop.isHidden(.soundFont)
        case .tracksMixer:
            return !desktop.isHidden(.project)
                || !desktop.isHidden(.mixer)
        case .rollScore:
            return !desktop.isHidden(.roll)
                || !desktop.isHidden(.score)
        }
    }

    private var toolbar: some View {
        GlassEffectContainer(spacing: 12) {
            // 横屏工具栏单行不换行：按钮收窄、组距
            // 收紧，图标不截断（纯图标无文字可截）
            HStack(spacing: isCompactHeight ? 8 : 12) {
                HStack(spacing: 2) {
                    if panelVisible(.lyrics) {
                        toolButton("text.quote",
                                   label: "歌词和弦",
                                   target: .lyrics)
                    }
                    toolButton("gauge.with.dots.needle.33percent",
                               label: "LCD 仪表", target: .lcd)
                    if panelVisible(.sound) {
                        toolButton("waveform", label: "音色",
                                   target: .sound)
                    }
                }
                .padding(isCompactHeight ? 3 : 4)
                .liquidGlassSurface(in: Capsule(),
                                    interactive: true)
                Spacer(minLength: 0)
                if panelVisible(.tracksMixer)
                    || panelVisible(.rollScore) {
                    HStack(spacing: 2) {
                        if panelVisible(.tracksMixer) {
                            toolButton(
                                "square.stack.3d.up",
                                label: "音轨列表与混音台",
                                target: .tracksMixer)
                        }
                        if panelVisible(.rollScore) {
                            toolButton(
                                "pianokeys",
                                label: "钢琴卷帘与五线谱",
                                target: .rollScore)
                        }
                    }
                    .padding(isCompactHeight ? 3 : 4)
                    .liquidGlassSurface(in: Capsule(),
                                        interactive: true)
                }
            }
        }
    }

    private func toolButton(_ icon: String, label: String,
                            target: Panel) -> some View {
        Button { togglePanel(target) } label: {
            Image(systemName: icon)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(panel == target
                                 ? DesignTokens.primaryInk
                                 : DesignTokens.ink)
                .frame(width: isCompactHeight ? 46 : 52,
                       height: 44)
                .background {
                    if panel == target {
                        Capsule().fill(DesignTokens.primaryFill)
                    }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(PressScaleButtonStyle())
        .accessibilityLabel(label)
    }

    /// 面板：cardStrong 卡面 + clipped，防玻璃叠影/内容溢出。
    @ViewBuilder
    private var panelBlock: some View {
        VStack(spacing: isCompactHeight ? 6 : 10) {
            panelHeader
            panelContent
                .frame(maxWidth: .infinity,
                       maxHeight: .infinity)
                // D6 音轨段去圆角卡层：音轨/混音内容
                // 自带面板底，外层再套 cardStrong 圆角
                // 卡是卡套卡且吃掉四边空间（混音横屏
                // 一屏看全更需要满宽）；其余面板保留。
                .background {
                    // 不透明底先行（真机修复）：旧版
                    // 只有 cardStrong 白 12%，封面
                    // 环境光整片透进面板叠文字。
                    // 现 panelOpaque 铺满再叠提亮，
                    // 音轨段同样铺底防透（无圆角卡层）。
                    ZStack {
                        RoundedRectangle(
                            cornerRadius: panel == .tracksMixer
                                ? 0 : DesignTokens.cardRadius,
                            style: .continuous)
                            .fill(DesignTokens.panelOpaque)
                        if panel != .tracksMixer {
                            RoundedRectangle(
                                cornerRadius:
                                    DesignTokens.cardRadius,
                                style: .continuous)
                                .fill(DesignTokens.cardStrong)
                        }
                    }
                }
                .overlay {
                    if panel != .tracksMixer {
                        RoundedRectangle(
                            cornerRadius:
                                DesignTokens.cardRadius,
                            style: .continuous)
                            .stroke(
                                DesignTokens.glassStroke,
                                lineWidth: DesignTokens
                                    .glassStrokeWidth)
                            .allowsHitTesting(false)
                    }
                }
                .clipShape(RoundedRectangle(
                    cornerRadius: panel == .tracksMixer
                        ? 0 : DesignTokens.cardRadius,
                    style: .continuous))
                .clipped()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .transition(.gradientBlurPop)
    }

    @ViewBuilder
    private var panelHeader: some View {
        HStack(spacing: 10) {
            // 横屏半屏撤了通栏顶栏：收起工作室入口
            // 挪到面板头最左，不让横屏无路可退
            if isCompactHeight, !panelExpanded {
                glassRoundButton("chevron.down",
                                 label: "收起工作室",
                                 size: 38) {
                    onClose()
                }
            }
            // 标题可截断压缩，分段/圆钮固定尺寸：
            // 旧版分段标签被挤成竖排两字（音/轨）
            VStack(alignment: .leading, spacing: 1) {
                Text(panelTitle)
                    .font(DesignTokens.headingFont(17))
                    .lineLimit(1)
                    .truncationMode(.tail)
                // 横屏半屏标题行已撤，曲名收进面板头；
                // 编辑面板内工具行已有歌名，此处恒
                // 不再重复（真机录屏同名两遍）
                if panel != .editor,
                   panelExpanded || isCompactHeight,
                   let track {
                    Text(library.displayTitle(for: track))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(
                            DesignTokens.inkSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .layoutPriority(-1)
            if let editorStatus, panel == .editor {
                Text(editorStatus)
                    .font(.system(size: 12))
                    .foregroundStyle(DesignTokens.inkSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(-1)
            }
            Spacer(minLength: 4)
            if panel == .tracksMixer, tracksMixerIsSingle,
               !desktop.isHidden(.project),
               !desktop.isHidden(.mixer) {
                // 单段模式切换：音轨/混音二选一满幅
                GlassSegmented(
                    options: [(TracksMixerSegment.tracks,
                               "音轨"),
                              (TracksMixerSegment.mixer,
                               "混音")],
                    selection: $tracksMixerSegment)
            }
            if panel == .rollScore,
               rollOptions.count > 1 {
                GlassSegmented(
                    options: rollOptions,
                    selection: $rollSegment)
            }
            glassRoundButton(
                panelExpanded
                    ? "arrow.down.right.and.arrow.up.left"
                    : "arrow.up.left.and.arrow.down.right",
                label: panelExpanded ? "收回半屏" : "展开全屏",
                size: isCompactHeight ? 38 : 44) {
                withAnimation(UI2Motion.resolve(
                    reduceMotion: reduceMotion,
                    .snappy(duration: 0.34))) {
                    panelExpanded.toggle()
                }
            }
            glassRoundButton("xmark", label: "关闭面板",
                             size: isCompactHeight ? 38 : 44) {
                panel = .none
                panelExpanded = false
            }
        }
    }

    private var rollOptions: [(RollSegment, String)] {
        var options: [(RollSegment, String)] = []
        if !desktop.isHidden(.roll) {
            options.append((.roll, "卷帘"))
        }
        if !desktop.isHidden(.score) {
            options.append((.score, "五线谱"))
        }
        return options
    }

    private var panelTitle: String {
        switch panel {
        case .none: return ""
        case .lyrics: return "歌词和弦"
        case .lcd: return "LCD 仪表"
        case .sound: return "音色"
        case .tracksMixer: return "音轨 · 混音"
        case .rollScore: return "卷帘 · 五线谱"
        case .editor: return "MIDI 编辑"
        }
    }

    @ViewBuilder
    private var panelContent: some View {
        // 解析中 engine.parsed 还是上一首：依赖解析结果
        // 的面板先占位，防编辑器把旧曲音符存进新曲草稿
        if engine.isPreparing, panel != .sound,
           panel != .none {
            emptyPanelText("正在加载曲目…")
        } else {
        switch panel {
        case .none:
            Color.clear
        case .lyrics:
            UI2LyricsLeaf()
        case .lcd:
            UI2LCDLeaf()
        case .sound:
            SoundFontView()
        case .tracksMixer:
            tracksMixerSplit
        case .rollScore:
            if rollSegment == .score,
               !desktop.isHidden(.score) {
                ScoreView(embedded: true)
            } else if !desktop.isHidden(.roll) {
                PianoRollView(embedded: true)
            } else if !desktop.isHidden(.score) {
                ScoreView(embedded: true)
            } else {
                emptyPanelText("卷帘与五线谱已在设置中隐藏")
            }
        case .editor:
            editorPanel
        }
        }
    }

    /// 音轨面板布局：竖屏上轨道（lane）下混音
    /// （通道条）同屏；横屏改左右分栏——左轨道
    /// 吃横向宽度看更多小节、右混音通道条整高
    /// 横排。中间分屏条拖动自分配（横竖比例独立
    /// 持久化），双击复位竖 58%/横 55%。两段定宽/
    /// 定高框左上锚定+裁切：内容超框只裁弹性尾部，
    /// 不居中溢出压到分屏条与另一段。拖动期间容器
    /// 禁隐式动画（transaction 置 nil）：旧版根级
    /// panel/横竖动画事务渗进分屏，拖动每帧尺寸
    /// 都被动画追赶，旧帧残影叠新帧成重影。隐藏
    /// 哪段只撤哪段，另一段占满。
    /// 单段判定（D6 半屏默认单段不双截）：
    /// - 竖屏：可用高-分屏条 < 轨道最小 170 +
    ///   混音最小 270 = 440 时双段必双截（半屏
    ///   内容约 402、avail 378，旧版轨道 lane
    ///   只剩 46、混音条 173 两头截），改单段
    ///   满高，面板头胶囊切换；拖高/展开到
    ///   avail ≥440 自动回双段分屏。
    /// - 横屏：混音段宽下条宽 fit <38（15 通道
    ///   半宽约 374、fit 约 17）时单段满宽，
    ///   混音条宽自适应约 44 一屏看全（见
    ///   MixerView）；少通道 fit ≥38 保持左右
    ///   分屏同屏。
    private func tracksMixerIsSingleMode(
        size: CGSize) -> Bool {
        if isCompactHeight {
            let avail = max(0, size.width - 24)
            let bounds = trackMixerBounds(
                avail: avail,
                minFirst: 300, minSecond: 240,
                hardFirst: 280, hardSecond: 220)
            let leftW = (avail * CGFloat(clampedRatio(
                trackMixerStoredRatio(horizontal: true),
                bounds))).rounded()
            let mixerW = max(0, avail - leftW)
            let count = engine.parsed?.channels.count ?? 0
            guard count > 0 else { return false }
            let fit = (mixerW - 15 - CGFloat(count) * 6)
                / CGFloat(count + 1)
            return fit < 38
        }
        return size.height - 24 < 440
    }

    @ViewBuilder
    private var tracksMixerSplit: some View {
        let showTracks = !desktop.isHidden(.project)
        let showMixer = !desktop.isHidden(.mixer)
        if showTracks, showMixer {
            GeometryReader { geo in
                let single = tracksMixerIsSingleMode(
                    size: geo.size)
                Group {
                    if single {
                        // 单段满幅（默认混音），切换在
                        // 面板头胶囊；不双截、不嵌套滚
                        if tracksMixerSegment == .tracks {
                            ProjectView(embedded: true)
                        } else {
                            MixerView(embedded: true)
                        }
                    } else if isCompactHeight {
                        landscapeTracksMixerSplit(geo: geo)
                    } else {
                        portraitTracksMixerSplit(geo: geo)
                    }
                }
                .frame(maxWidth: .infinity,
                       maxHeight: .infinity)
                .onAppear {
                    tracksMixerIsSingle = single
                }
                .onChange(of: single) { _, value in
                    tracksMixerIsSingle = value
                }
            }
        } else if showTracks {
            ProjectView(embedded: true)
        } else if showMixer {
            MixerView(embedded: true)
        } else {
            emptyPanelText("音轨与混音台已在设置中隐藏")
        }
    }

    /// 横屏左右分屏（少通道 fit 足够时）：左轨道
    /// 吃横向宽度看更多小节、右混音通道条整高
    /// 横排，分屏条拖动自分配（比例独立持久化）。
    private func landscapeTracksMixerSplit(
        geo: GeometryProxy) -> some View {
        let dividerW: CGFloat = 24
        let avail = max(0, geo.size.width - dividerW)
        let bounds = trackMixerBounds(
            avail: avail,
            minFirst: 300, minSecond: 240,
            hardFirst: 280, hardSecond: 220)
        let leftW = (avail * CGFloat(clampedRatio(
            trackMixerStoredRatio(horizontal: true),
            bounds))).rounded()
        return HStack(spacing: 0) {
            ProjectView(embedded: true)
                .frame(width: leftW,
                       alignment: .topLeading)
                .clipped()
            trackMixerDivider(avail: avail,
                              bounds: bounds,
                              horizontal: true)
            MixerView(embedded: true)
                .frame(width: max(0, avail - leftW),
                       alignment: .topLeading)
                .clipped()
        }
        .transaction { txn in
            if trackMixerDragging || splitDragging {
                txn.animation = nil
            }
        }
    }

    /// 竖屏上下分屏（可用高足够双段时）：上轨道
    /// 下混音，分屏条拖动自分配。
    private func portraitTracksMixerSplit(
        geo: GeometryProxy) -> some View {
        let dividerH: CGFloat = 24
        let avail = max(0, geo.size.height - dividerH)
        let bounds = trackMixerBounds(
            avail: avail,
            minFirst: 170, minSecond: 270,
            hardFirst: 150, hardSecond: 160)
        let topH = (avail * CGFloat(clampedRatio(
            trackMixerStoredRatio(horizontal: false),
            bounds))).rounded()
        return VStack(spacing: 0) {
            ProjectView(embedded: true)
                .frame(height: topH,
                       alignment: .topLeading)
                .clipped()
            trackMixerDivider(avail: avail,
                              bounds: bounds)
            MixerView(embedded: true)
                .frame(height: max(0, avail - topH),
                       alignment: .topLeading)
                .clipped()
        }
        .transaction { txn in
            if trackMixerDragging || splitDragging {
                txn.animation = nil
            }
        }
    }

    /// 轨道/混音分屏条：抓取区 32 厚整边（可见
    /// 胶囊 56×6，拖动中加深），minimumDistance 0
    /// 按下即跟、位移按可用长 1:1 分配（旧版按含
    /// 分隔条的总长换算且双层钳制，拖动滞后+死区），
    /// 起拖取有效比例、到界重锚，反向立即跟手无
    /// 死区；每帧写入包 animation=nil 事务（与容器
    /// .transaction 双保险），隐式动画不追赶尺寸
    /// 造成重影。双击复位该方向默认值（竖 58%/
    /// 横 55%，钳进有效区间）；区间钉死一点时
    /// （avail 连硬底线都放不下）拖动/双击/无障碍
    /// 均不写比例，空间恢复后存储分配原样生效。
    /// 竖屏上下/横屏左右，无障碍可调。
    private func trackMixerDivider(
        avail: CGFloat,
        bounds: ClosedRange<Double>,
        horizontal: Bool = false) -> some View {
        let effective = clampedRatio(
            trackMixerStoredRatio(horizontal: horizontal),
            bounds)
        let locked = bounds.lowerBound >= bounds.upperBound
        return Capsule()
            .fill(DesignTokens.inkSecondary
                .opacity(trackMixerDragging ? 0.9 : 0.55))
            .frame(width: horizontal ? 6 : 56,
                   height: horizontal ? 56 : 6)
            .frame(minWidth: horizontal ? 24 : nil,
                   maxWidth: horizontal ? nil : .infinity,
                   minHeight: horizontal ? nil : 24,
                   maxHeight: horizontal ? .infinity : nil)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let delta = horizontal
                            ? value.translation.width
                            : value.translation.height
                        // 拖动全程禁隐式动画：尺寸每帧
                        // 直达，不被动画追赶叠出重影
                        var txn = Transaction()
                        txn.animation = nil
                        withTransaction(txn) {
                            if trackMixerDragStart == nil {
                                trackMixerDragStart = (
                                    effective, delta)
                                trackMixerDragging = true
                            }
                            guard !locked,
                                  let start =
                                    trackMixerDragStart
                            else { return }
                            let raw = start.ratio + Double(
                                (delta - start.translation)
                                    / max(1, avail))
                            let clamped = clampedRatio(
                                raw, bounds)
                            setTrackMixerRatio(
                                clamped,
                                horizontal: horizontal)
                            // 到界重锚：冲过头再反向
                            // 立即跟手，无死区
                            if raw != clamped {
                                trackMixerDragStart = (
                                    clamped, delta)
                            }
                        }
                    }
                    .onEnded { _ in
                        var txn = Transaction()
                        txn.animation = nil
                        withTransaction(txn) {
                            commitTrackMixerRatio(
                                horizontal: horizontal)
                            trackMixerDragStart = nil
                            trackMixerDragging = false
                        }
                    })
            .simultaneousGesture(
                TapGesture(count: 2).onEnded {
                    guard !locked else { return }
                    withAnimation(UI2Motion.resolve(
                        reduceMotion: reduceMotion,
                        .snappy(duration: 0.3))) {
                        setTrackMixerRatio(
                            clampedRatio(
                                trackMixerDefaultRatio(
                                    horizontal: horizontal),
                                bounds),
                            horizontal: horizontal)
                    }
                })
            .accessibilityLabel(horizontal
                                ? "调整轨道与混音宽度"
                                : "调整轨道与混音高度")
            .accessibilityValue(
                "轨道 \(Int((effective * 100).rounded()))%")
            .accessibilityAdjustableAction { direction in
                guard !locked else { return }
                switch direction {
                case .increment:
                    setTrackMixerRatio(
                        clampedRatio(effective + 0.05,
                                     bounds),
                        horizontal: horizontal)
                case .decrement:
                    setTrackMixerRatio(
                        clampedRatio(effective - 0.05,
                                     bounds),
                        horizontal: horizontal)
                @unknown default:
                    break
                }
            }
    }

    @ViewBuilder
    private var editorPanel: some View {
        if let parsed = engine.parsed, let track {
            MidiEditorView(
                parsed: parsed,
                title: library.displayTitle(for: track),
                songID: track.id,
                onExport: { data, name in
                    exportEdited(data: data, name: name)
                },
                onClose: {
                    panel = .none
                    panelExpanded = false
                })
                .id(track.id)
        } else {
            emptyPanelText("先播放一首曲目再编辑")
        }
    }

    private func exportEdited(data: Data, name: String) -> Bool {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                MidiExportFileName.sanitizedFileName(name))
        do {
            try data.write(to: tmp, options: .atomic)
            defer { try? FileManager.default.removeItem(at: tmp) }
            if let saved = library.importFile(at: tmp) {
                editorStatus = "已保存到曲库："
                    + library.displayTitle(for: saved)
                return true
            }
            editorStatus = library.errorMessage
                ?? "编辑导出失败，请重试"
            return false
        } catch {
            editorStatus = "编辑导出失败"
            return false
        }
    }

    private func emptyPanelText(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(DesignTokens.inkSecondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// LCD 叶子：position 驱动的时间/小节只重绘本面板。
private struct UI2LCDLeaf: View {
    @EnvironmentObject private var engine: CorePlayer
    @EnvironmentObject private var clock: PlaybackClock


var body: some View {
    let bbt = engine.parsed?.barBeatTick(
        atSeconds: clock.position)
    let rows: [(String, String, String, String)] = [
        ("小节.拍", bbt.map { "\($0.bar).\($0.beat).\($0.tick)" }
             ?? "—",
         "BPM", engine.parsed.map {
             String(format: "%.1f",
                    $0.bpm(atSeconds: clock.position))
         } ?? "—"),
        ("拍号", engine.parsed?.timeSignatureText ?? "—",
         "调号", engine.parsed?.keySignatureText ?? "—"),
        ("时间", formatTimeTenths(clock.position),
         "总时长", formatTime(engine.duration)),
        ("倍速", String(format: "%.2g×", engine.rate),
         "移调", engine.transpose > 0
             ? "+\(engine.transpose)"
             : "\(engine.transpose)"),
    ]
    return ScrollView(.vertical, showsIndicators: false) {
        VStack(spacing: 0) {
            ForEach(Array(rows.enumerated()),
                    id: \.offset) { index, row in
                HStack(spacing: 20) {
                    lcdCell(row.0, row.1)
                    lcdCell(row.2, row.3)
                }
                .padding(.vertical, 14)
                if index < rows.count - 1 {
                    Divider().overlay(
                        DesignTokens.glassStroke)
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 6)
    }
    .scrollEdgeGradientBlur(top: 36, bottom: 48)
}

private func lcdCell(_ caption: String, _ value: String)
    -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 8) {
        Text(caption)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(DesignTokens.inkSecondary)
        Spacer(minLength: 4)
        Text(value)
            .font(.system(size: 20, weight: .semibold,
                          design: .monospaced))
            .lineLimit(1)
            .minimumScaleFactor(0.6)
    }
    .frame(maxWidth: .infinity)
}
}

// MARK: - position 叶子（20fps 发布只重绘叶子）

/// 进度叶子：独立订阅 engine，position 高频发布
/// 只重绘进度条，不波及封面/标题/工具栏整页。
private struct UI2SeekLeaf: View {
@EnvironmentObject private var engine: CorePlayer
@EnvironmentObject private var clock: PlaybackClock
@Environment(\.accessibilityReduceMotion)
private var reduceMotion
@Binding var seekDrag: Double?
let accent: Color

var body: some View {
VStack(spacing: 6) {
    seekBar
    HStack {
        Text(formatTime(seekDrag ?? clock.position))
        .contentTransition(.numericText())
        Spacer()
        if let a = engine.abA {
            Text(abText(a: a))
                .foregroundStyle(accent)
        }
        Spacer()
        Text("-\(formatTime(max(0, engine.duration - (seekDrag ?? clock.position))))")
    }
    .font(.system(size: 12, weight: .medium,
                  design: .monospaced))
    .foregroundStyle(DesignTokens.inkSecondary)
}
}

private func abText(a: Double) -> String {
if let b = engine.abB {
    return "AB \(formatTime(a))–\(formatTime(b))"
}
return "A \(formatTime(a))"
}

/// 极细 3pt 可拖进度：拖动只预览，松手 seek；
/// AB 区段高亮。
private var seekBar: some View {
GeometryReader { geo in
    let width = max(1, geo.size.width)
    let duration = max(0.1, engine.duration)
    let value = seekDrag ?? clock.position
    let ratio = min(1, max(0, value / duration))
    ZStack(alignment: .leading) {
        Capsule().fill(DesignTokens.ink.opacity(0.18))
            .frame(height: seekDrag == nil ? 3 : 6)
        if let a = engine.abA {
            let start = min(width, max(0,
                CGFloat(a / duration) * width))
            let end = min(width, max(start,
                CGFloat((engine.abB ?? duration)
                        / duration) * width))
            Capsule()
                .fill(accent.opacity(0.45))
                .frame(width: max(0, end - start),
                       height: seekDrag == nil ? 3 : 6)
                .offset(x: start)
        }
        Capsule().fill(accent)
            .frame(width: width * CGFloat(ratio),
                   height: seekDrag == nil ? 3 : 6)
        // 圆钮中心钉手指：旧版固定 -5 偏移，拖动
        // 放大到 15 后中心偏 2.5pt 不跟手；现按
        // 当前直径一半回扣，放大动画走统一曲线
        Circle().fill(accent)
            .frame(width: seekDrag == nil ? 9 : 17,
                   height: seekDrag == nil ? 9 : 17)
            .offset(x: width * CGFloat(ratio)
                    - (seekDrag == nil ? 4.5 : 8.5))
    }
    .frame(height: 28)
    .contentShape(Rectangle())
    .animation(UI2Motion.resolve(
        reduceMotion: reduceMotion,
        UI2Motion.popCurve), value: seekDrag == nil)
    .gesture(
        DragGesture(minimumDistance: 0)
            .onChanged { drag in
                guard engine.duration > 0 else { return }
                let r = min(1, max(0,
                    drag.location.x / width))
                seekDrag = Double(r) * duration
            }
            .onEnded { _ in
                if let target = seekDrag {
                    engine.seek(to: target)
                }
                seekDrag = nil
            })
}
.frame(height: 28)
.accessibilityLabel("播放进度")
}
}

/// 歌词叶子：position 驱动的当前行只重绘歌词面板。
private struct UI2LyricsLeaf: View {
    @EnvironmentObject private var engine: CorePlayer
    @EnvironmentObject private var clock: PlaybackClock
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            LyricsChordsView(
                parsed: engine.parsed,
                position: clock.position,
                pal: Palette(isDark: colorScheme == .dark),
                moduleNumber: "01",
                isPlaying: engine.isPlaying,
                onSeek: { engine.seek(to: $0) })
                .padding(12)
        }
        .scrollEdgeGradientBlur(top: 48, bottom: 64)
    }
}
