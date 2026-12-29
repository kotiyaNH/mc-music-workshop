import SwiftUI

/// UI2 全屏播放工作室：双态 canvas（深近黑 / 浅真浅底）
/// + 当前曲封面环境光（浅色降 alpha、单色灰阶），
/// 大艺术封面 / 极细进度 / 大播控，底部悬浮玻璃工具栏
/// 展开歌词·LCD·音色·音轨混音·卷帘五线谱面板。
/// 播放页真布局（2026-12-25 重排）：顶栏一行（收起 +
/// 曲目信息只出现一次）/ 封面弹性吃剩余空间先缩小 /
/// 歌名一行 + 收藏 + 编辑入口 / 进度 / 播控 / A-B·倍速·
/// 移调 / 胶囊组五入口，底部四组 layoutPriority 守住
/// 完整可见，不再手算预留高度魔法数。编辑入口全屏
/// 打开 MidiEditorView，不做面板。
/// 播放/seek/AB/变速/移调全走 CorePlayer，内容面板
/// 复用现成 DAW 视图只换挂载；一屏一层玻璃（面板为
/// cardStrong 卡面，不与工具栏玻璃叠层）。
struct UI2StudioView: View {
    /// 收起工作室 / 空库去曲库（父级注入，禁死按钮）
    let onClose: () -> Void

    @EnvironmentObject private var engine: CorePlayer
    @EnvironmentObject private var library: CoreLibrary
    @EnvironmentObject private var ui: UIState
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
    @ObservedObject private var wallpaper =
        UI2WallpaperStore.shared
    /// 显示歌词开关（同旧引擎 UserDefaults 键，
    /// 设置页与本页共用 AppStorage 真生效）
    @AppStorage("showLyrics") private var showLyrics = true

    @State private var palette: CoverPalette = .neutralPlaceholder
    @State private var panel: Panel = .none
    /// 面板三档：半屏/中档（约 75% 中间区）/
    /// 全屏，拖动松手吸附最近档，双击循环切档，
    /// 持久化存枚举。旧两档值 half/full 原样
    /// 兼容，旧 studioPanelRatioV2 一次性迁移
    /// （≥0.88→全屏、≥0.65→中档，其余→半屏）。
    @AppStorage("studioPanelDetentV1")
    private var panelDetentRaw = ""
    private var panelDetent: PanelDetent {
        PanelDetent(rawValue: panelDetentRaw) ?? .half
    }
    /// 兼容旧读写点：true=全屏档。
    private var panelExpanded: Bool {
        get { panelDetent == .full }
        nonmutating set { panelDetentRaw = newValue
            ? PanelDetent.full.rawValue
            : PanelDetent.half.rawValue }
    }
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
    /// 拖动中的面板实时高（不落盘，松手吸附三档）
    @State private var panelLiveHeight: CGFloat?
    @State private var trackMixerDragStart:
        (ratio: Double, translation: CGFloat)?
    @State private var trackMixerDragging = false
    @State private var splitDragStartHeight:
        (height: CGFloat, translation: CGFloat)?
    @State private var splitDragging = false
    /// 面板把手拖动角度判定：横向主导的拖动整段
    /// 拒绝（不改面板高），松手清零。见 panelHandle。
    @State private var splitDragRejected = false
    /// 分屏条拖动角度判定：垂直于分屏轴主导的
    /// 拖动整段拒绝，松手清零。见 trackMixerDivider。
    @State private var trackMixerDragRejected = false
    @State private var didAutoLoad = false
    /// 编辑入口：全屏 cover 打开 MidiEditorView
    /// （不做面板）；导出回执 editorStatus 显示在
    /// 标题行下方，切歌清除（同删除批前口径）。
    @State private var showEditor = false
    /// 打开编辑器时钉住的曲目与解析快照：播放
    /// 自动切到下一首时编辑器不跟着换曲重建
    /// （旧版直接读 engine.parsed/track，切歌
    /// 即换编辑对象，未导出改动只剩草稿且
    /// 用户无感知）。
    @State private var editorTrack: CoreTrack?
    @State private var editorParsed: CoreParsedMIDI?
    @State private var editorStatus: String?
    /// 播放页曲目改名（长按歌名）：与曲库共用
    /// UI2TrackActions，改名落文件、收藏/歌单/最近
    /// 迁移、当前曲重载保进度，导出标题随新名重载。
    @StateObject private var trackActions =
        UI2TrackActionController()

    private enum PanelDetent: String, CaseIterable {
        case half, medium, full
        var label: String {
            switch self {
            case .half: return "半屏"
            case .medium: return "中档"
            case .full: return "全屏"
            }
        }
        var next: PanelDetent {
            switch self {
            case .half: return .medium
            case .medium: return .full
            case .full: return .half
            }
        }
    }

    private func setPanelDetent(_ detent: PanelDetent) {
        panelDetentRaw = detent.rawValue
    }

    /// 双击/展开钮循环切档：半屏→中档→全屏→半屏。
    private func cyclePanelDetent() {
        setPanelDetent(panelDetent.next)
    }

    /// 展开钮直达真全屏（27.6.6 真机：三档循环
    /// 点一次只到中档，用户要的全屏仍是小块+
    /// 上方空白）。半屏/中档点展开=全屏吃满
    /// 中间区；全屏点收起=回半屏。中档只由
    /// 拖动吸附/双击把手循环到达。
    private func togglePanelFull() {
        setPanelDetent(panelDetent == .full
                       ? .half : .full)
    }
    private enum Panel: Hashable {
        case none, lyrics, lcd, sound, tracksMixer, rollScore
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
        .ui2TrackActions(trackActions)
        .animation(UI2Motion.resolve(
                       reduceMotion: reduceMotion,
                       .easeInOut(
                           duration: DesignTokens
                               .ambientTransition)),
                   value: palette)
        // 面板开合/档位动画单源于此两条：各入口
        // （工具栏/面板头/把手吸附/双击/无障碍/
        // 程序关面板）只改状态、不再各自包
        // withAnimation，旧版同一次变化根级
        // 0.28 与显式 0.34/0.3 双份叠跑、时长
        // 互相打架。把手吸附时 panelLiveHeight
        // 清空与 panelExpanded 同事务，由此条
        // 一并动画到目标档。
        .animation(UI2Motion.resolve(
                       reduceMotion: reduceMotion,
                       .snappy(duration: 0.34)), value: panel)
        .animation(UI2Motion.resolve(
                       reduceMotion: reduceMotion,
                       .snappy(duration: 0.34)),
                   value: panelDetentRaw)
        // 旋转横竖屏布局切换走同一动画闸门平滑过渡
        .animation(UI2Motion.resolve(
                       reduceMotion: reduceMotion,
                       .snappy(duration: 0.34)),
                   value: isCompactHeight)
        .onChange(of: showLyrics) { _, show in
            if !show, panel == .lyrics {
                panel = .none
            }
        }
        .onChange(of: desktop.config.hiddenKinds) { _, _ in
            if !panelVisible(panel) {
                panel = .none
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
        .animation(UI2Motion.resolve(
                       reduceMotion: reduceMotion,
                       .snappy(duration: 0.25)),
                   value: editorStatus)
        .onChange(of: track?.id) { _, _ in
            editorStatus = nil
        }
        // 深层入口面板级导航（空曲页磁贴/音轨
        // 菜单「打开音色页」）：切到对应面板，
        // 被隐藏的模块先恢复，入口不落空。
        .onChange(of: ui.navRequestID) { _, _ in
            guard let kind = ui.navRequestKind else { return }
            switch kind {
            case .soundFont:
                desktop.setHidden(.soundFont, hidden: false)
                panel = .sound
            case .project:
                desktop.setHidden(.project, hidden: false)
                tracksMixerSegment = .tracks
                panel = .tracksMixer
            case .mixer:
                desktop.setHidden(.mixer, hidden: false)
                tracksMixerSegment = .mixer
                panel = .tracksMixer
            case .roll:
                desktop.setHidden(.roll, hidden: false)
                rollSegment = .roll
                panel = .rollScore
            case .score:
                desktop.setHidden(.score, hidden: false)
                rollSegment = .score
                panel = .rollScore
            case .transport:
                panel = .none
            case .library, .workshop, .settings:
                break
            }
        }
        .fullScreenCover(isPresented: $showEditor) {
            editorCover
        }
        .onAppear {
            PlaybackSettingsPersistence.shared.attach(engine)
            migratePanelDetent()
        }
        .task(id: library.tracks.first?.id) {
            // 先升起后加载：首帧同步解析大曲会堵
            // 主线程，模态弹簧与看门狗都排不进去
            try? await Task.sleep(for: .milliseconds(400))
            ensureLoaded()
        }
        .task(id: track?.id) { await refreshPalette() }
    }

    /// 旧比例键一次性迁移到三档枚举：
    /// ≥0.88→全屏、≥0.65→中档，其余→半屏；
    /// 已存两档枚举 half/full 直接兼容不迁移；
    /// 迁移后删旧键，跨几何口径不再复活塌陷值。
    private func migratePanelDetent() {
        guard panelDetentRaw.isEmpty else { return }
        let defaults = UserDefaults.standard
        if defaults.object(
            forKey: "studioPanelRatioV2") != nil {
            let old = defaults.double(
                forKey: "studioPanelRatioV2")
            panelDetentRaw = old >= 0.88
                ? PanelDetent.full.rawValue
                : (old >= 0.65
                   ? PanelDetent.medium.rawValue
                   : PanelDetent.half.rawValue)
            defaults.removeObject(
                forKey: "studioPanelRatioV2")
        } else {
            panelDetentRaw = PanelDetent.half.rawValue
        }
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

    // MARK: - 背景：画布实底；壁纸时才叠环境光模糊层

    private var backdrop: some View {
        // 默认无壁纸零模糊层：只有套装画布实底。
        // 有壁纸才叠壁纸层 + 环境光（浅色 alpha
        // 降至深色 45%，单色经 themed 转灰阶）+
        // 融底 + wallpaperVeil 保对比。
        let glowScale = colorScheme == .dark ? 1.0 : 0.45
        let glow = DesignTokens.themed(palette.ambientGlowColor)
        let glowAccent = DesignTokens.themed(palette.accentColor)
        return ZStack {
            DesignTokens.canvas
            if wallpaper.hasImage {
                UI2WallpaperBackdropLayer()
                if desktop.config.blurPercent > 0.5,
                   colorScheme == .dark {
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
                    // 同 UI2Backdrop：渐变已柔，不挂全屏
                    // blur+drawingGroup 离屏栅格（发热大头），
                    // 滑杆仍控制柔光透明度。
                    .opacity(0.25
                             + desktop.config.blurPercent / 100 * 0.75)
                }
                GradientBlurMelt(
                    melt: palette.cardBottomMeltColor,
                    glow: palette.ambientGlowColor,
                    start: 0.30, strength: glowScale)
                // 壁纸专用保底遮罩（同 UI2Backdrop
                // 口径，深 58%/浅 62%）：反亮度壁纸
                // 不把歌名/歌词直压背景打到不可读
                DesignTokens.wallpaperVeil
            }
        }
        .ignoresSafeArea()
    }

    // MARK: - 空库：单行提示 + 去曲库

    private var emptyLibrary: some View {
        VStack(spacing: 18) {
            if library.isLoading {
                ProgressView()
                    .controlSize(.large)
                    .tint(DesignTokens.accent)
            }
            Text(library.isLoading
                 ? "正在加载曲库…"
                 : "曲库是空的，先导入 MIDI")
                .scaledFont(size: 15, weight: .medium, relativeTo: .body)
                .foregroundStyle(DesignTokens.inkSecondary)
                .multilineTextAlignment(.center)
            if !library.isLoading {
                WhiteCapsuleButton(title: "去曲库") { onClose() }
                    .frame(maxWidth: 240)
            }
        }
        .padding(.horizontal, DesignTokens.margin)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - 主内容（真布局：封面弹性、底部四组守恒）

    /// 布局口径（2026-12-25 播放页重排）：
    /// - 单列 VStack 真布局：顶栏 / 中间区（封面或
    ///   面板）/ 底部组。中间区 layoutPriority 0 吃
    ///   剩余空间，封面 aspectRatio fit 在中间区内
    ///   自适应，矮屏/横屏先缩封面；底部四组（进度/
    ///   播控/A-B 行/胶囊组）layoutPriority + 纵向
    ///   fixedSize 守住完整，永不被挤出屏外。不再
    ///   手算底部预留高度魔法数。
    /// - 面板两档：中间区 GeometryReader 实测高 H，
    ///   半屏 = min(H, max(H×0.54, 最小可用 300))，
    ///   H≤300 放不下半屏直接全屏（不改存储档，
    ///   空间恢复自动回半屏）；全屏 = H，胶囊组保留。
    ///   最小可用高本页本地 300，不引用
    ///   DesignTokens.panelMinUsableHeight（360
    ///   在矮屏把半屏顶成近全屏、mini 标题带
    ///   只剩一条空白，见 studioMiddle 吸收）。
    /// - 顶栏竖屏恒在（含全屏面板，收起入口不丢）；
    ///   横屏仅无面板时在，面板时收起钮在面板头。
    /// - merged 底栏（合并两行）只许横屏；竖屏
    ///   矮屏（安全区高 <720）开面板时底部四组
    ///   纵排压缩间距、组不合并，面板吃剩余高。
    private struct PanelGeometry {
        var middleHeight: CGFloat
        var halfHeight: CGFloat
        var mediumHeight: CGFloat
        var panelHeight: CGFloat
        var effectiveFull: Bool
        var forcedFull: Bool

        func height(for detent: PanelDetent) -> CGFloat {
            switch detent {
            case .half: return halfHeight
            case .medium: return mediumHeight
            case .full: return middleHeight
            }
        }

        /// 松手吸附最近档（三档高度取最近）。
        func nearestDetent(to height: CGFloat)
            -> PanelDetent {
            PanelDetent.allCases.min {
                abs(self.height(for: $0) - height)
                    < abs(self.height(for: $1) - height)
            } ?? .half
        }
    }

    /// 面板半屏最小可用高（本页本地口径 300，
    /// 不动 DesignTokens 的 360，理由见上）。
    private let panelMinUsableHeight: CGFloat = 300

    private func panelGeometry(
        middleHeight: CGFloat) -> PanelGeometry {
        let half = min(middleHeight, max(
            middleHeight * DesignTokens.panelHalfRatio,
            panelMinUsableHeight))
        // 中档约 75% 中间区，且至少比半屏高 40
        // 保三档可分辨（矮中间区半屏被最小高
        // 顶高时 75% 可能反低于半屏）；贴近全屏
        // 时并入全屏，余量由 absorbBlank 吸收。
        var medium = min(middleHeight, max(
            middleHeight * 0.75, half + 40))
        if medium > middleHeight - 40 {
            medium = middleHeight
        }
        let forced = half >= middleHeight
        let geometry = PanelGeometry(
            middleHeight: middleHeight,
            halfHeight: half,
            mediumHeight: medium,
            panelHeight: half,
            effectiveFull: forced
                || panelDetent == .full,
            forcedFull: forced && panelDetent != .full)
        let detent = geometry.height(for: panelDetent)
        let live = panelLiveHeight.map {
            min(max($0, half), middleHeight)
        }
        var result = geometry
        result.panelHeight = live ?? detent
        return result
    }

    private var showHeader: Bool {
        !isCompactHeight || panel == .none
    }

    private var studioContent: some View {
        GeometryReader { geo in
            // merged 只许横屏：竖屏矮屏合并两行会把
            // 进度与播控、次级与胶囊组挤到同行截断；
            // 竖屏矮屏改四组纵排压缩间距（见
            // studioBottomBar compressed），面板
            // 高度由 panelGeometry 钳进剩余空间。
            let merged = isCompactHeight
            let portraitShort = !isCompactHeight
                && panel != .none
                && geo.size.height < 720
            VStack(spacing: isCompactHeight ? 8
                            : portraitShort ? 6 : 10) {
                if showHeader {
                    header
                }
                studioMiddle
                    .frame(maxWidth: .infinity,
                           maxHeight: .infinity)
                    .layoutPriority(0)
                studioBottomBar(merged: merged,
                                compressed: portraitShort)
                    .layoutPriority(2)
                    .fixedSize(horizontal: false,
                               vertical: true)
                    // 底组整块下移到底边距与首页 Dock
                    // 对等（物理底 12）：只 offset 不改
                    // 布局高，封面位置原地不动。现口径
                    // 安全区内 +8/6 离物理底 42/27，
                    // 比首页多 30/17，下移补齐差值。
                    .offset(y: max(0,
                        DesignTokens.windowBottomSafeInset
                            + (isCompactHeight ? 6 : 8)
                            - DesignTokens.scaled(
                                DesignTokens.dockBottomInset,
                                landscape: isCompactHeight)))
            }
            .padding(.horizontal, DesignTokens.margin)
            .padding(.top, DesignTokens.topBarInset)
            // 底部胶囊组保持在安全区内正边距，避免负 padding 压 Home 指示条
            .padding(.bottom, isCompactHeight ? 6 : 8)
            .frame(maxWidth: isCompactHeight
                   ? .infinity : 720)
            .frame(maxWidth: .infinity,
                   maxHeight: .infinity)
        }
        .transaction { txn in
            if splitDragging || trackMixerDragging {
                txn.animation = nil
            }
        }
    }

    @ViewBuilder
    private var studioMiddle: some View {
        if panel != .none {
            GeometryReader { geo in
                let geometry = panelGeometry(
                    middleHeight: geo.size.height)
                // mini 标题带定高、余量吸收进面板
                // （27.6.4 真机：歌词和弦半屏上方大
                // 空白+和弦进行 chips 被面板底边切
                // 一半——半屏 300 装不下当前和弦卡+
                // 进行整行，余量又全塞 mini 带居中
                // 成空带）。现 mini 带封顶 72（52
                // 封面+上下呼吸），超出余量全给面板
                // 长高，内容按可用高排布、进行行
                // 完整可见或可滚到底；顶部不留空带。
                // 余量 <64 塞不下 mini 且非拖动中时
                // 面板吸收余量贴满中间区（吸收态即
                // 视觉全屏，面板头按强制全屏呈现）。
                // 拖动中不吸收（否则下拖先走死区再
                // 跳变），余量暂由 Spacer/mini 承接，
                // 面板底边全程不动，松手吸附后吸收。
                // 无 mini 时 spacing 归 0：旧版恒 8，
                // 全屏时 VStack 总高 = H+8 溢出中间区。
                let remaining = max(
                    0, geo.size.height
                        - geometry.panelHeight)
                let showMini = remaining >= 64
                let absorbBlank = !showMini
                    && remaining > 0
                    && !geometry.effectiveFull
                    && !splitDragging
                let halfFitsWithMini =
                    geo.size.height - geometry.halfHeight >= 64
                // 用闭包算出定值：ViewBuilder 里写
                // var+if 赋值会被当成 () 视图报错。
                let displayGeometry: PanelGeometry = {
                    var g = geometry
                    // 27.8.7 全屏保证吃满中间区：全屏档
                    // 非拖动中面板高恒 = 中间区高（顶栏
                    // 信息胶囊下方到进度条上方），不留
                    // 面板下方空白带；混音推子/电平条
                    // 随面板内容高拉满（MixerView 按
                    // 可用高算条高）。进度/播控/A-B/
                    // 胶囊组四组原样保留不遮挡，退出
                    // 全屏回半屏原状。
                    if g.effectiveFull, !splitDragging {
                        g.panelHeight = geo.size.height
                    }
                    if absorbBlank {
                        g.panelHeight = geo.size.height
                        g.effectiveFull = true
                        // 仅当半屏档也放不下 mini 时才禁用收起按钮
                        g.forcedFull = !halfFitsWithMini
                    }
                    return g
                }()
                VStack(spacing: showMini ? 8 : 0) {
                    if showMini {
                        miniTitleRow(
                            availableHeight: remaining - 8,
                            availableWidth: geo.size.width)
                            .frame(height: remaining - 8)
                    } else if remaining > 0,
                              !absorbBlank {
                        Spacer(minLength: 0)
                    }
                    panelBlock(
                        effectiveFull:
                            displayGeometry.effectiveFull,
                        forcedFull:
                            displayGeometry.forcedFull)
                        .frame(height:
                                   displayGeometry
                                       .panelHeight)
                        .overlay(alignment: .bottom) {
                            if !isCompactHeight {
                                panelHandle(
                                    geometry:
                                        displayGeometry)
                            }
                        }
                        .clipped()
                }
                .frame(maxWidth: .infinity,
                       maxHeight: .infinity)
            }
        } else if isCompactHeight {
            GeometryReader { geo in
                let side = min(
                    geo.size.height,
                    max(150, geo.size.width * 0.38))
                HStack(alignment: .center, spacing: 20) {
                    coverBlock(maxSide: side)
                    VStack(spacing: 8) {
                        VStack(spacing: 0) {
                            titleRow
                            editorStatusRow
                        }
                        seekGroup
                        controlsGroup
                        secondaryGroup
                        toolbarGroup
                    }
                    .frame(maxWidth: .infinity)
                    .layoutPriority(1)
                }
                .frame(maxWidth: .infinity,
                       maxHeight: .infinity)
                .transition(.opacity)
            }
        } else {
            coverBlock()
                .frame(maxWidth: .infinity,
                       maxHeight: .infinity)
                .transition(.opacity)
        }
    }

    /// 半屏上方标题行：封面同时受剩余高度与水平宽度约束，
    /// 确保歌名至少保留可读宽度，不再被封面挤到 80pt。
    private func miniTitleRow(
        availableHeight: CGFloat,
        availableWidth: CGFloat) -> some View {
        let widthCap = max(52, min(116, availableWidth * 0.28))
        let coverSide = min(
            widthCap, max(52, availableHeight - 16))
        return HStack(spacing: 12) {
            if let track {
                CoverArtView(track: track,
                             menuEnabled: false)
                    .equatable()
                    .frame(width: coverSide,
                           height: coverSide)
                    .clipShape(RoundedRectangle(
                        cornerRadius: DesignTokens
                            .smallCardRadius,
                        style: .continuous))
            }
            titleRenameMenu(
                Text(track.map {
                    library.displayTitle(for: $0)
                } ?? "未在播放")
                    .scaledFont(size: 20, weight: .heavy, design: .rounded, relativeTo: .title3)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7))
            Spacer(minLength: 8)
            favoriteButton
            editButton
        }
    }

    // MARK: 底部四组（任何档位完整可见）

    private var seekGroup: some View {
        UI2SeekLeaf(seekDrag: $seekDrag,
                    accent: DesignTokens.accent)
            // 进度命中 44 + 间距 4 + 时间行约 14，
            // 取 4 倍数 64（旧 52 时命中只有 28）
            .frame(height: 64)
            .layoutPriority(1)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var controlsGroup: some View {
        controls
            .frame(height: isCompactHeight ? 60 : 76)
            .layoutPriority(1)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var secondaryGroup: some View {
        secondaryControls
            .frame(height: DesignTokens
                .capsuleSecondaryHeight)
            .layoutPriority(1)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var toolbarGroup: some View {
        toolbar
            .frame(height: DesignTokens.scaled(
                DesignTokens.capsulePrimaryHeight,
                landscape: isCompactHeight))
            .layoutPriority(1)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// 编辑导出回执：标题行下方一行，可手动清除；
    /// 无回执时零高不占位（恒渲染防 VStack 空子
    /// 视图多吃一份 spacing，高度变化由封面弹性
    /// 吸收、底部四组不动）。
    private var editorStatusRow: some View {
        HStack(spacing: 8) {
            Text(editorStatus ?? "")
                .scaledFont(size: 12, weight: .medium, relativeTo: .footnote)
                .foregroundStyle(DesignTokens.inkSecondary)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 4)
            Button {
                editorStatus = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(
                        DesignTokens.inkSecondary)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
                    // 视觉 24，命中扩到 44
                    .expandedTouchTarget(horizontal: 10,
                                         vertical: 10)
            }
            .buttonStyle(PressScaleButtonStyle())
            .disabled(editorStatus == nil)
            .accessibilityLabel("清除编辑回执")
        }
        .frame(height: editorStatus == nil ? 0 : 28)
        .opacity(editorStatus == nil ? 0 : 1)
        .clipped()
        .accessibilityHidden(editorStatus == nil)
    }

    /// 底部固定区：四组恒在（含全屏胶囊组）。
    /// merged 合并两行只许横屏（调用方已钳，
    /// 此处再守 isCompactHeight 防误传）；竖屏
    /// 矮屏 compressed 四组纵排、间距 10→6
    /// 压缩让高，组不合并不消失。
    @ViewBuilder
    private func studioBottomBar(
        merged: Bool,
        compressed: Bool = false) -> some View {
        if panel != .none, merged, isCompactHeight {
            VStack(spacing: 0) {
                editorStatusRow
                VStack(spacing: 8) {
                    HStack(spacing: 16) {
                        seekGroup
                            .frame(maxWidth: .infinity)
                        controls
                            .frame(height: isCompactHeight
                                   ? 60 : 76)
                            .layoutPriority(1)
                            .fixedSize(horizontal: true,
                                       vertical: true)
                    }
                    HStack(spacing: 12) {
                        secondaryGroup
                            .fixedSize(horizontal: true,
                                       vertical: true)
                        toolbarGroup
                    }
                }
            }
        } else if panel != .none {
            VStack(spacing: compressed ? 6 : 10) {
                VStack(spacing: 0) {
                    editorStatusRow
                    seekGroup
                }
                controlsGroup
                secondaryGroup
                toolbarGroup
            }
        } else if isCompactHeight {
            EmptyView()
        } else {
            VStack(spacing: 14) {
                VStack(spacing: 0) {
                    titleRow
                    editorStatusRow
                }
                seekGroup
                controlsGroup
                secondaryGroup
                toolbarGroup
            }
        }
    }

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

    /// 面板把手：贴面板底边（抓取区整宽 × 28，
    /// 可见胶囊 56×6）。拖动实时改面板高
    /// （钳在半屏高…中间区全高之间，布局高同步
    /// 重排），松手吸附最近档并持久化枚举；
    /// 双击切换档位，无障碍增减即全屏/半屏。
    /// 面板内容底部已留 28 inset（panelBlock），
    /// 把手不压内容、滚动能滚到把手上方。
    private func panelHandle(
        geometry: PanelGeometry) -> some View {
        Capsule()
            .fill(DesignTokens.inkSecondary
                .opacity(splitDragging ? 0.9 : 0.55))
            .frame(width: 56, height: 6)
            .frame(maxWidth: .infinity, minHeight: 28)
            .contentShape(Rectangle())
            .gesture(
                // global 坐标：把手随面板高移动，
                // local translation 被自身位移反馈
                // 抵消→振荡抽搐（真机根因）。
                DragGesture(minimumDistance: 0,
                            coordinateSpace: .global)
                    .onChanged { value in
                        var txn = Transaction()
                        txn.animation = nil
                        withTransaction(txn) {
                            // 角度门：位移过 5 才判定，
                            // 纵向主导才接管改高，横向
                            // 主导整段拒绝——旧版
                            // minimumDistance 0 无角度
                            // 判定，贴底横滑（混音通道/
                            // 横滚）蹭到把手带一点纵向
                            // 漂移就改面板高。接管瞬间
                            // 以当前位移为锚，无跳变、
                            // 之后 1:1（恒滞后判定距离，
                            // 同模态下拽口径）。
                            if splitDragStartHeight == nil {
                                if splitDragRejected {
                                    return
                                }
                                let t = value.translation
                                guard max(abs(t.width),
                                          abs(t.height))
                                        > 5 else { return }
                                guard abs(t.height)
                                        >= abs(t.width)
                                else {
                                    splitDragRejected = true
                                    return
                                }
                                splitDragStartHeight = (
                                    geometry.panelHeight,
                                    value.translation.height)
                                splitDragging = true
                            }
                            guard let start =
                                    splitDragStartHeight
                            else { return }
                            let raw = start.height
                                - (value.translation.height
                                   - start.translation)
                            panelLiveHeight = min(
                                max(raw, geometry.halfHeight),
                                geometry.middleHeight)
                        }
                    }
                    .onEnded { _ in
                        let live = panelLiveHeight
                            ?? geometry.panelHeight
                        let wasDragging =
                            splitDragStartHeight != nil
                        var txn = Transaction()
                        txn.animation = nil
                        withTransaction(txn) {
                            splitDragStartHeight = nil
                            splitDragging = false
                            splitDragRejected = false
                        }
                        // 未接管（点按/横滑被拒）不吸附
                        // 不改档；接管过才吸附，动画走
                        // 根级 panelExpanded 单源（同
                        // 事务 panelLiveHeight 清空一并
                        // 动画），不再显式包一份打架。
                        if wasDragging {
                            setPanelDetent(
                                geometry.nearestDetent(
                                    to: live))
                            panelLiveHeight = nil
                        }
                    })
            .simultaneousGesture(
                TapGesture(count: 2).onEnded {
                    // 双击循环切档，动画走根级单源
                    cyclePanelDetent()
                })
            .accessibilityLabel("调整面板大小")
            .accessibilityValue(
                geometry.effectiveFull
                    ? PanelDetent.full.label
                    : panelDetent.label)
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment:
                    if panelDetent == .half {
                        setPanelDetent(.medium)
                    } else if panelDetent == .medium {
                        setPanelDetent(.full)
                    }
                case .decrement:
                    if panelDetent == .full {
                        setPanelDetent(.medium)
                    } else if panelDetent == .medium {
                        setPanelDetent(.half)
                    }
                @unknown default:
                    break
                }
            }
    }

    /// 顶栏一行：收起钮 + 曲目信息（时长·通道·音符，
    /// 全页只出现这一次，标题行不再重复小字）。
    private var header: some View {
        let buttonSize = DesignTokens.scaled(
            DesignTokens.roundButtonSize,
            landscape: isCompactHeight)
        return HStack {
            glassRoundButton("chevron.down",
                             label: "收起工作室",
                             size: buttonSize) {
                onClose()
            }
            Spacer()
            if let track {
                Text(track.subtitle(
                    displayTitle: library
                        .displayTitle(for: track)))
                    .truncationMode(.middle)
                    .scaledFont(size: 12, weight: .medium, design: .monospaced, relativeTo: .footnote)
                    .foregroundStyle(
                        DesignTokens.inkSecondary)
                    .lineLimit(1)
                    .padding(.horizontal, 16)
                    .frame(height: buttonSize)
                    // 文字容器不用 clear 玻璃（对比不可控）
                    .liquidGlassSurface(in: Capsule(),
                                        interactive: true)
            }
            Spacer()
            Color.clear.frame(width: buttonSize,
                              height: buttonSize)
        }
    }

    private func glassRoundButton(_ icon: String, label: String,
                                  size: CGFloat = DesignTokens
                                      .roundButtonSize,
                                  action: @escaping () -> Void)
        -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(DesignTokens.ink)
                .frame(width: size, height: size)
                .liquidGlassSurface(in: Circle(),
                                    interactive: false)
                .contentShape(Circle())
                // 横屏圆钮 ×0.85 视觉 41，命中补回 48
                .expandedTouchTarget(
                    horizontal: max(0, (48 - size) / 2),
                    vertical: max(0, (48 - size) / 2))
        }
        .buttonStyle(PressScaleButtonStyle())
        .accessibilityLabel(label)
    }

    // MARK: - 大封面（柔投影，无生硬描边）

    /// 封面只建一次（旧版 overlay 再建一份模糊副本
    /// 做底部融化，双份 Canvas/图片渲染；现只叠
    /// GradientBlurMelt 渐变层）。弹性尺寸：
    /// aspectRatio fit + maxHeight infinity 吃中间区
    /// 剩余空间，矮屏先缩封面不挤下方四组；maxSide
    /// 为边长上限（竖屏 420、横屏按宽比传入）。
    @ViewBuilder
    private func coverBlock(maxSide: CGFloat = 420)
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
                .overlay {
                    // 封面底部渐变融进环境色
                    GradientBlurMelt(
                        melt: palette.cardBottomMeltColor,
                        glow: palette.ambientGlowColor,
                        start: 0.55, strength: 0.9)
                        .allowsHitTesting(false)
                }
                .clipShape(RoundedRectangle(
                    cornerRadius: DesignTokens
                        .largeCardRadius,
                    style: .continuous))
                .shadow(color: DesignTokens
                            .themed(palette.ambientGlowColor)
                            .opacity(colorScheme == .dark
                                     ? 0.45 : 0.25),
                        radius: 24, y: 12)
                .shadow(color: DesignTokens.shadow,
                        radius: 14, y: 8)
                .scaleEffect(engine.isPlaying
                             && !reduceMotion ? 1 : 0.97)
                .animation(UI2Motion.resolve(
                               reduceMotion: reduceMotion,
                               .easeInOut(duration: 0.35)),
                           value: engine.isPlaying)
                // 弹性 frame 最后挂：方形封面在中间区
                // 内居中，overlay/裁剪/投影只作用于
                // 方形本体，不被贪婪高拉成长方形
                .frame(maxWidth: maxSide,
                       maxHeight: .infinity)
        }
    }

    // MARK: - 标题 / 收藏 / 编辑

    /// 歌名一行 + 收藏 + 编辑入口（曲目信息小字只在
    /// 顶栏，不再重复）。

    /// 歌名长按菜单：改名入口（播放页此前无改名，
    /// 只能回曲库长按）。
    @ViewBuilder
    private func titleRenameMenu(
        _ content: some View) -> some View {
        content.contextMenu {
            if let track {
                Button {
                    trackActions.requestRename(
                        track,
                        title: library.displayTitle(for: track))
                } label: {
                    Label("重命名", systemImage: "pencil")
                }
            }
        }
    }

    private var titleRow: some View {
        HStack(alignment: .center, spacing: 12) {
            titleRenameMenu(
                Text(track.map {
                    library.displayTitle(for: $0)
                } ?? "未在播放")
                    .font(DesignTokens.titleFont(
                        isCompactHeight ? 22 : 26))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7))
            Spacer(minLength: 8)
            favoriteButton
            editButton
        }
    }

    @ViewBuilder
    private var favoriteButton: some View {
        if let track {
            glassRoundButton(
                library.isFavorite(track)
                    ? "star.fill" : "star",
                label: library.isFavorite(track)
                    ? "取消收藏" : "收藏",
                size: DesignTokens.scaled(
                    DesignTokens.roundButtonSize,
                    landscape: isCompactHeight)) {
                library.toggleFavorite(track)
            }
        }
    }

    /// 编辑入口圆钮：全屏打开编辑器（不做面板）。
    /// 无曲目/解析未就绪时给回执提示，不崩不死钮。
    private var editButton: some View {
        glassRoundButton(
            "pencil.and.list.clipboard",
            label: "MIDI 编辑",
            size: DesignTokens.scaled(
                DesignTokens.roundButtonSize,
                landscape: isCompactHeight)) {
            if track == nil {
                editorStatus = "先导入一首曲目再编辑"
            } else if engine.parsed == nil
                        || engine.isPreparing
                        || engine.currentTrack?.id != track?.id {
                editorStatus = "曲目加载中，稍后再编辑"
            } else {
                editorTrack = track
                editorParsed = engine.parsed
                showEditor = true
            }
        }
        .opacity(track == nil ? 0.4 : 1)
    }

    /// 编辑器全屏 cover：用打开时钉住的快照，
    /// 播放切歌不换编辑对象；无快照时占位 +
    /// 关闭，不崩。
    @ViewBuilder
    private var editorCover: some View {
        if let parsed = editorParsed, let track = editorTrack {
            MidiEditorView(
                parsed: parsed,
                title: library.displayTitle(for: track),
                songID: track.id,
                onExport: { data, name in
                    exportEdited(data: data, name: name)
                },
                onClose: {
                    showEditor = false
                    editorTrack = nil
                    editorParsed = nil
                })
                .id(track.id)
        } else {
            VStack(spacing: 18) {
                Text("先播放一首曲目再编辑")
                    .scaledFont(size: 15, weight: .medium, relativeTo: .body)
                    .foregroundStyle(
                        DesignTokens.inkSecondary)
                WhiteCapsuleButton(title: "关闭") {
                    showEditor = false
                    editorTrack = nil
                    editorParsed = nil
                }
                .frame(maxWidth: 240)
            }
            .padding(.horizontal, DesignTokens.margin)
            .frame(maxWidth: .infinity,
                   maxHeight: .infinity)
            .background(DesignTokens.canvas)
        }
    }

    /// 编辑导出落盘（613b856 恢复）：写临时文件走
    /// 曲库导入，成功/失败回执 editorStatus 显示在
    /// 播放页标题行下方。
    private func exportEdited(data: Data,
                              name: String) -> Bool {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                MidiExportFileName.sanitizedFileName(name))
        do {
            try data.write(to: tmp, options: .atomic)
            defer {
                try? FileManager.default
                    .removeItem(at: tmp)
            }
            if let saved = library.importFile(at: tmp) {
                editorStatus = "已保存到曲库："
                    + library.displayTitle(for: saved)
                return true
            }
            editorStatus = library.errorMessage
                ?? "编辑导出失败，请重试"
            // 已并入 editorStatus 明示，清掉原错误
            // 防关编辑器后根 Alert 再弹一遍同样的。
            library.errorMessage = nil
            return false
        } catch {
            editorStatus = "编辑导出失败"
            return false
        }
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
                            active: engine.loopMode != .off) {
                cycleLoopMode()
            }
            .accessibilityHint("点按切换循环模式")
            plainIconButton("backward.end.fill", label: "上一首",
                            size: 30) {
                stepTrack(-1)
            }
            // 过渡/加载转圈全归 WhiteCircleButton 内
            // 单份处理：此处禁再叠 contentTransition
            // （与钮内 Image 双份 replace 叠跑成
            // 重影），禁 overlay 转圈压图标（同色
            // 叠暂停符成叠图标）。解析中与 SF2 加载
            // 中同为准备态（isPreparingPlayback，
            // 同曲库大卡/列表口径）转圈独占图标槽
            // 明示；旧版只认 SF2 加载，解析中显
            // play.fill 像没点上、诱导连点。
            WhiteCircleButton(
                systemImage: engine.isPlaying
                    || engine.isPreparingPlayback
                    ? "pause.fill" : "play.fill",
                size: isCompactHeight ? 60 : 76,
                isLoading: engine.isPreparingPlayback) {
                togglePlay()
            }
            .accessibilityLabel(engine.isLoadingSoundFont
                                ? "音色加载中"
                                : engine.isPreparing
                                    ? "曲目加载中"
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
        .frame(height: DesignTokens
            .capsuleSecondaryHeight)
        .liquidGlassSurface(in: Capsule(), interactive: false)
    }

    private func abButton(_ label: String, set: Bool,
                          enabled: Bool = true,
                          action: @escaping () -> Void)
        -> some View {
        Button(action: action) {
            Text(label)
                .scaledFont(size: 13, weight: .bold, design: .monospaced, relativeTo: .subheadline)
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
                    Label(speedText(speed),
                          systemImage: engine.rate == speed
                              ? "checkmark" : "gauge")
                }
            }
        } label: {
            Text(speedText(engine.rate))
                .scaledFont(size: 14, weight: .semibold, design: .monospaced, relativeTo: .body)
                .foregroundStyle(DesignTokens.ink)
                .frame(minWidth: 58, minHeight: 44)
                .liquidGlassSurface(in: Capsule(),
                                    interactive: false)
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
                .scaledFont(size: 14, weight: .semibold, design: .monospaced, relativeTo: .body)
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
        .liquidGlassSurface(in: Capsule(), interactive: false)
    }

    private var transposeText: String {
        engine.transpose > 0 ? "+\(engine.transpose)"
                             : "\(engine.transpose)"
    }
}

// MARK: - 底部悬浮玻璃工具栏 + 面板

extension UI2StudioView {
    private func togglePanel(_ target: Panel) {
        // 动画走根级 panel 单源（见 body）
        panel = panel == target ? .none : target
    }

    /// 纯图标工具栏：歌词和弦 / LCD / 音色 | 音轨混音 /
    /// 卷帘五线谱，点展开、再点收起。
    /// 面板可见性：显示歌词开关管歌词入口，模块隐藏
    /// 管音色/音轨混音/卷帘五线谱（双段两项全藏才撤
    /// 入口，只藏一项时分段只剩另一项，见 panelHeader）。
    private func panelVisible(_ target: Panel) -> Bool {
        switch target {
        case .none, .lcd: return true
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
        // 27.8.15 撤 GlassEffectContainer（罩按钮组吃触摸定罪类）
        Group {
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
                .padding(4)
                .liquidGlassSurface(in: Capsule(),
                                    interactive: false)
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
                    .padding(4)
                    .liquidGlassSurface(in: Capsule(),
                                        interactive: false)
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
                       height: DesignTokens.scaled(
                           DesignTokens
                               .capsulePrimaryHeight,
                           landscape: isCompactHeight) - 8)
                .background {
                    if panel == target {
                        Color.clear
                            .liquidGlassButton(
                                in: Capsule(),
                                tint: DesignTokens
                                    .primaryFill)
                    } else {
                        Color.clear
                            .liquidGlassButton(
                                in: Capsule())
                    }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(PressScaleButtonStyle())
        .accessibilityLabel(label)
    }

    /// 面板：cardStrong 卡面 + clipped，防玻璃叠影/内容溢出。
    @ViewBuilder
    private func panelBlock(effectiveFull: Bool,
                            forcedFull: Bool) -> some View {
        VStack(spacing: isCompactHeight ? 6 : 10) {
            panelHeader(effectiveFull: effectiveFull,
                        forcedFull: forcedFull)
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
                // 把手贴底占 28：内容底部让出，
                // 滚动末行能滚到把手上方不被压
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    Color.clear
                        .frame(height: isCompactHeight
                               ? 0 : 28)
                        .allowsHitTesting(false)
                }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .transition(.gradientBlurPop)
    }

    /// 面板头：带分段控件时竖屏改两行（标题行 +
    /// 分段行）。旧版标题/分段/展开/关闭四件挤
    /// 一行：393 宽面板内标题只剩约 70pt 被截成
    /// 「卷帘·五…」，分段右缘还压到展开圆钮下
    /// （真机 NG）。两行后标题整行宽不截断，
    /// 分段与圆钮各占一行互不挤压；横屏宽裕
    /// 保持一行，标题定宽不参与压缩。
    @ViewBuilder
    private func panelHeader(effectiveFull: Bool,
                             forcedFull: Bool) -> some View {
        if hasPanelSegmented && !isCompactHeight {
            VStack(alignment: .leading, spacing: 8) {
                panelHeaderTitleRow(
                    effectiveFull: effectiveFull,
                    forcedFull: forcedFull)
                panelSegmented
            }
        } else {
            HStack(spacing: 10) {
                panelHeaderTitle
                Spacer(minLength: 4)
                panelSegmented
                panelHeaderButtons(
                    effectiveFull: effectiveFull,
                    forcedFull: forcedFull)
            }
        }
    }

    private var hasPanelSegmented: Bool {
        (panel == .tracksMixer && tracksMixerIsSingle
            && !desktop.isHidden(.project)
            && !desktop.isHidden(.mixer))
            || (panel == .rollScore
                && rollOptions.count > 1)
    }

    private func panelHeaderTitleRow(
        effectiveFull: Bool,
        forcedFull: Bool) -> some View {
        HStack(spacing: 10) {
            panelHeaderTitle
            Spacer(minLength: 4)
            panelHeaderButtons(
                effectiveFull: effectiveFull,
                forcedFull: forcedFull)
        }
    }

    @ViewBuilder
    private var panelHeaderTitle: some View {
        HStack(spacing: 10) {
            // 横屏半屏撤了通栏顶栏：收起工作室入口
            // 挪到面板头最左，不让横屏无路可退
            if isCompactHeight {
                glassRoundButton("chevron.down",
                                 label: "收起工作室",
                                 size: DesignTokens.scaled(
                                     DesignTokens
                                         .roundButtonSize,
                                     landscape: true)) {
                    onClose()
                }
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(panelTitle)
                    .scaledFont(size: 17, weight: .bold, relativeTo: .headline)
                    .lineLimit(1)
                    .fixedSize(horizontal: true,
                               vertical: false)
                // 横屏面板顶栏已撤，曲名收进面板头；
                // 竖屏顶栏恒在，曲目信息不重复
                if isCompactHeight, let track {
                    Text(library.displayTitle(for: track))
                        .scaledFont(size: 12, weight: .medium, relativeTo: .footnote)
                        .foregroundStyle(
                            DesignTokens.inkSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .layoutPriority(1)
        }
    }

    @ViewBuilder
    private var panelSegmented: some View {
        if panel == .tracksMixer, tracksMixerIsSingle,
           !desktop.isHidden(.project),
           !desktop.isHidden(.mixer) {
            // 单段模式切换：音轨/混音二选一
            GlassSegmented(
                options: [(TracksMixerSegment.tracks,
                           "音轨"),
                          (TracksMixerSegment.mixer,
                           "混音")],
                selection: $tracksMixerSegment)
                .fixedSize(horizontal: true,
                           vertical: false)
        }
        if panel == .rollScore,
           rollOptions.count > 1 {
            GlassSegmented(
                options: rollOptions,
                selection: $rollSegment)
                .fixedSize(horizontal: true,
                           vertical: false)
        }
    }

    @ViewBuilder
    private func panelHeaderButtons(
        effectiveFull: Bool,
        forcedFull: Bool) -> some View {
        // 27.8.7 入口明示：展开钮由纯图标圆钮
        // 改玻璃胶囊「图标+全屏/半屏」文字，
        // 高与关闭圆钮同档（竖 48/横 41），
        // 行为不变：半屏/中档点按直达全屏吃满
        // 中间区，全屏点按回半屏；档位动画走
        // 根级 panelDetentRaw snappy，不硬切。
        Button {
            // 强制全屏（放不下半屏）时点按不改
            // 存储档，空间恢复自动回半屏
            guard !forcedFull else { return }
            togglePanelFull()
        } label: {
            HStack(spacing: DesignTokens.iconGap) {
                Image(systemName: effectiveFull
                      ? "arrow.down.right.and.arrow.up.left"
                      : "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 15,
                                  weight: .semibold))
                Text(effectiveFull ? "半屏" : "全屏")
                    .scaledFont(size: 15, weight: .semibold, relativeTo: .body)
                    .lineLimit(1)
                    .fixedSize(horizontal: true,
                               vertical: false)
            }
            .foregroundStyle(DesignTokens.ink)
            .padding(.horizontal, DesignTokens.gap)
            .frame(height: DesignTokens.scaled(
                DesignTokens.roundButtonSize,
                landscape: isCompactHeight))
            .liquidGlassSurface(in: Capsule(),
                                interactive: false)
            .contentShape(Capsule())
        }
        .buttonStyle(PressScaleButtonStyle())
        .accessibilityLabel(forcedFull
            ? "已全屏，空间不足以半屏"
            : panelDetent == .full
                ? "收起到半屏" : "全屏")
        .opacity(forcedFull ? 0.4 : 1)
        glassRoundButton("xmark", label: "关闭面板",
                         size: DesignTokens.scaled(
                             DesignTokens
                                 .roundButtonSize,
                             landscape: isCompactHeight)) {
            panel = .none
            panelExpanded = false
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
        }
    }

    @ViewBuilder
    private var panelContent: some View {
        // 解析中 engine.parsed 还是上一首：依赖解析结果
        // 的面板先占位，防旧曲数据串到新曲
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
                .scrollEdgeGradientBlur(top: 36,
                                        bottom: 48)
        case .tracksMixer:
            tracksMixerSplit
                .scrollEdgeGradientBlur(top: 36,
                                        bottom: 48)
        case .rollScore:
            Group {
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
            }
            .scrollEdgeGradientBlur(top: 36, bottom: 48)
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
    /// 单段判定（D6 半屏默认单段不双截；
    /// 2026-12-25 P0 后 geo 为面板实际档位高，
    /// 不再是冻结全高，半屏不再误判双段双截）：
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
            let fit = (mixerW - 39 - CGFloat(count) * 6)
                / CGFloat(count + 1)
            return fit < 34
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
                // 单段/横屏左右/竖屏上下同一棵树经
                // AnyLayout 切方向：旧版三分支各挂
                // 一份 Project/Mixer，旋转或跨单段
                // 阈值即重建，滚动/展开状态全丢。
                // 子视图恒同序（轨道/分屏条/混音），
                // 单段只撤另一段与分屏条。
                let horizontal = isCompactHeight
                let avail = max(
                    0, (horizontal ? geo.size.width
                        : geo.size.height) - 24)
                let bounds = horizontal
                    ? trackMixerBounds(
                        avail: avail, minFirst: 300,
                        minSecond: 240, hardFirst: 280,
                        hardSecond: 220)
                    : trackMixerBounds(
                        avail: avail, minFirst: 170,
                        minSecond: 270, hardFirst: 150,
                        hardSecond: 160)
                let first = (avail * CGFloat(clampedRatio(
                    trackMixerStoredRatio(
                        horizontal: horizontal),
                    bounds))).rounded()
                let splitLayout = horizontal
                    ? AnyLayout(HStackLayout(spacing: 0))
                    : AnyLayout(VStackLayout(spacing: 0))
                splitLayout {
                    if !single
                        || tracksMixerSegment == .tracks {
                        ProjectView(embedded: true)
                            .frame(
                                width: single
                                    ? geo.size.width
                                    : (horizontal
                                       ? first
                                       : geo.size.width),
                                height: single
                                    ? geo.size.height
                                    : (horizontal
                                       ? geo.size.height
                                       : first),
                                alignment: .topLeading)
                            .clipped()
                    }
                    if !single {
                        trackMixerDivider(
                            avail: avail, bounds: bounds,
                            horizontal: horizontal)
                    }
                    if !single
                        || tracksMixerSegment == .mixer {
                        MixerView(embedded: true)
                            .frame(
                                width: single
                                    ? geo.size.width
                                    : (horizontal
                                       ? max(0, avail - first)
                                       : geo.size.width),
                                height: single
                                    ? geo.size.height
                                    : (horizontal
                                       ? geo.size.height
                                       : max(0, avail - first)),
                                alignment: .topLeading)
                            .clipped()
                    }
                }
                .transaction { txn in
                    if trackMixerDragging || splitDragging {
                        txn.animation = nil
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
        let dividerWidth: CGFloat = horizontal ? 6 : 56
        let dividerHeight: CGFloat = horizontal ? 56 : 6
        let dividerMinWidth: CGFloat? = horizontal ? 24 : nil
        let dividerMaxWidth: CGFloat? =
            horizontal ? nil : .infinity
        let dividerMinHeight: CGFloat? = horizontal ? nil : 24
        let dividerMaxHeight: CGFloat? =
            horizontal ? .infinity : nil
        return Capsule()
            .fill(DesignTokens.inkSecondary
                .opacity(trackMixerDragging ? 0.9 : 0.55))
            .frame(width: dividerWidth, height: dividerHeight)
            .frame(minWidth: dividerMinWidth,
                   maxWidth: dividerMaxWidth,
                   minHeight: dividerMinHeight,
                   maxHeight: dividerMaxHeight)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0,
                            coordinateSpace: .global)
                    .onChanged { value in
                        let delta = horizontal
                            ? value.translation.width
                            : value.translation.height
                        // 拖动全程禁隐式动画：尺寸每帧
                        // 直达，不被动画追赶叠出重影
                        var txn = Transaction()
                        txn.animation = nil
                        withTransaction(txn) {
                            // 角度门（同面板把手）：位移
                            // 过 5 才判定，沿分屏轴主导
                            // 才接管，垂直主导整段拒绝
                            // ——旧版 minimumDistance 0
                            // 无判定，竖屏上下分屏时横滑
                            // 通道条蹭到分屏条带纵漂移
                            // 就改比例，反之亦然。接管
                            // 以当前位移为锚无跳变。
                            if trackMixerDragStart == nil {
                                if trackMixerDragRejected {
                                    return
                                }
                                let t = value.translation
                                let along = horizontal
                                    ? abs(t.width)
                                    : abs(t.height)
                                let across = horizontal
                                    ? abs(t.height)
                                    : abs(t.width)
                                guard max(along, across)
                                        > 5 else { return }
                                guard along >= across
                                else {
                                    trackMixerDragRejected =
                                        true
                                    return
                                }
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
                            trackMixerDragRejected = false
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

    private func emptyPanelText(_ text: String) -> some View {
        Text(text)
            .scaledFont(size: 15, weight: .medium, relativeTo: .body)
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
        ("倍速", speedText(engine.rate),
         "移调", engine.transpose > 0
             ? "+\(engine.transpose)"
             : "\(engine.transpose)"),
    ]
    return ScrollView(.vertical, showsIndicators: false) {
        VStack(spacing: 0) {
            ForEach(Array(rows.enumerated()),
                    id: \.element.0) { index, row in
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
            .scaledFont(size: 12, weight: .medium, relativeTo: .footnote)
            .foregroundStyle(DesignTokens.inkSecondary)
        Spacer(minLength: 4)
        Text(value)
            .scaledFont(size: 20, weight: .semibold, design: .monospaced, relativeTo: .title3)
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
/// 纵拖拒绝：纵向主导整段不 seek（下拽关闭蹭到进度条）
@State private var seekRejected = false

var body: some View {
VStack(spacing: 4) {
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
    .scaledFont(size: 12, weight: .medium, design: .monospaced, relativeTo: .footnote)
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
    .frame(height: 44)
    .contentShape(Rectangle())
    .animation(UI2Motion.resolve(
        reduceMotion: reduceMotion,
        UI2Motion.popCurve), value: seekDrag == nil)
    .gesture(
        DragGesture(minimumDistance: 0)
            .onChanged { drag in
                guard engine.duration > 0 else { return }
                if seekRejected { return }
                let t = drag.translation
                if abs(t.height) > 12,
                   abs(t.height) > abs(t.width) {
                    seekRejected = true
                    seekDrag = nil
                    return
                }
                let r = min(1, max(0,
                    drag.location.x / width))
                seekDrag = Double(r) * duration
            }
            .onEnded { _ in
                if !seekRejected, let target = seekDrag {
                    engine.seek(to: target)
                }
                seekDrag = nil
                seekRejected = false
            })
}
.frame(height: 44)
.accessibilityLabel("播放进度")
.accessibilityValue(
    "\(formatTime(seekDrag ?? clock.position)) / "
    + "\(formatTime(engine.duration))")
.accessibilityHint("上下滑动快进或快退 10 秒")
.accessibilityAdjustableAction { direction in
    guard engine.duration > 0 else { return }
    let base = seekDrag ?? clock.position
    switch direction {
    case .increment:
        engine.seek(to: min(engine.duration,
                            base + 10))
    case .decrement:
        engine.seek(to: max(0, base - 10))
    @unknown default:
        break
    }
}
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
                .padding(.horizontal,
                         DesignTokens.dawMargin)
                .padding(.top, 12)
                // 底部多留 16：滚到底时末行离开
                // 面板底边与把手，不贴边半露
                .padding(.bottom, 28)
        }
        .scrollEdgeGradientBlur(top: 48, bottom: 40)
    }
}
