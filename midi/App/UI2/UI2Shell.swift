import SwiftUI

// MARK: - UI2 外壳（全重写路3-甲）
//
// 规范：双态画布（深纯黑 OLED #000000 / 浅近白 #F2F3F5，
// DesignTokens.canvas 动态色）、真 Liquid Glass
// （.glassEffect + GlassEffectContainer）、底栏纯图标
// 无文字、一屏一层玻璃（Dock 为唯一玻璃层，页面内
// 勿再叠玻璃）。环境光两态都在：浅色强度降至 45%，
// Backdrop 遮罩走 ambientVeil（深黑 60% / 浅白 55%）
// 保 ink 文字 ≥4.5:1；黑白单色模式环境光转灰阶。
//
// 集成契约（集成方负责）：
// 1. 祖先注入 .environmentObject(CorePlayer) 与
//    .environmentObject(CoreLibrary)，Dock 依赖二者。
// 2. 曲库页居中大卡 CoverArtView.onPalette 回调里调
//    UI2AmbientStore.shared.setExplore(_:)；离开曲库
//    由 UI2RootView 切 tab 时自动 clearExplore()，
//    回到曲库页需页面 onAppear/居中变化时重新上报。
// 3. 播放页大封面 onPalette 调 setPlayback(_:)；
//    Dock 右圆钮亦会在当前曲封面就绪时自动上报。
// 4. 三个导入回调与 showStudio 绑定由父级接线
//    （文件选择器 / 同步包处理），本文件不做导入逻辑。

// MARK: - 横屏紧凑判定（iPhone 横屏）

/// iPhone 横屏 verticalSizeClass == .compact（高约
/// 390pt），竖屏与 iPad 均为 .regular。各页以此切
/// 紧凑布局，竖屏数值原样保留零变化；左右安全区
/// （灵动岛侧）由系统 safe area 避让，内容/Dock
/// 均在安全区内排布，不贴岛。
enum UI2Landscape {
    static func isCompact(
        _ sizeClass: UserInterfaceSizeClass?) -> Bool {
        sizeClass == .compact
    }
    /// 横屏 Dock 避让：物理口径底距10+胶囊48
    /// +间隙14=72 减底部安全区（DesignTokens 推导），
    /// 各页滚动内容末行滚出 Dock 之上用。
    static var dockClearance: CGFloat {
        DesignTokens.bottomClearancePadding(
            landscape: true)
    }
}

// MARK: - Tab

/// 根导航四页：曲库 / 工坊 / 搜索音色 / 中控。
/// 底栏只显 SF Symbol，title 仅供无障碍朗读。
enum UI2Tab: String, CaseIterable, Identifiable, Hashable {
    case explore
    case workshop
    case searchSound
    case control

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .explore: return "rectangle.stack"
        case .workshop: return "cube"
        case .searchSound: return "magnifyingglass"
        case .control: return "square.grid.2x2"
        }
    }

    /// 模块隐藏映射（设置页 WindowKind 口径）：
    /// 曲库/工坊/音色三 tab 可隐藏，中控台恒显
    /// （设置入口在此，防全部藏没锁死）。
    var windowKind: WindowKind? {
        switch self {
        case .explore: return .library
        case .workshop: return .workshop
        case .searchSound: return .soundFont
        case .control: return nil
        }
    }

    var accessibilityTitle: String {
        switch self {
        case .explore: return "曲库"
        case .workshop: return "MC 工坊"
        case .searchSound: return "搜索与音色"
        case .control: return "中控台"
        }
    }
}

// MARK: - 环境光中枢

/// 环境光来源（优先级从高到低）。
enum UI2AmbientSource {
    /// 曲库页随居中大卡，强光
    case explore
    /// 播放随当前曲，弱光
    case playback
    /// 无来源，fallback 中性底
    case idle
}

/// 环境光优先级中枢（单例）：
/// explore 氛围（0.34）> playback 弱（0.20）> fallback 中性。
/// 曲库页上报居中卡 palette，播放上报当前曲 palette，
/// Backdrop 只读 effectivePalette / effectiveIntensity。
@MainActor
final class UI2AmbientStore: ObservableObject {
    static let shared = UI2AmbientStore()

    /// 曲库居中大卡 palette（强跟随）
    @Published private(set) var explorePalette: CoverPalette?
    /// 当前播放曲 palette（弱跟随）
    @Published private(set) var playbackPalette: CoverPalette?

    /// explore 氛围强度（纯黑底上只留光晕不抬底色）
    static let exploreIntensity: Double = 0.34
    /// playback 弱光强度
    static let playbackIntensity: Double = 0.20
    /// 无来源时 fallback 强度（只留一丝色相）
    static let idleIntensity: Double = 0.05

    private init() {}

    // MARK: 上报

    /// 曲库页居中卡变化时上报（同值不重复发布防抖动）
    func setExplore(_ palette: CoverPalette) {
        guard explorePalette != palette else { return }
        explorePalette = palette
    }

    /// 离开曲库页清除，回落播放弱光 / 中性底
    func clearExplore() {
        guard explorePalette != nil else { return }
        explorePalette = nil
    }

    /// 当前曲 palette 上报；传 nil 表示停止播放清回中性底
    func setPlayback(_ palette: CoverPalette?) {
        guard playbackPalette != palette else { return }
        playbackPalette = palette
    }

    // MARK: 生效值（按优先级计算）

    var source: UI2AmbientSource {
        if explorePalette != nil { return .explore }
        if playbackPalette != nil { return .playback }
        return .idle
    }

    var effectivePalette: CoverPalette {
        explorePalette ?? playbackPalette ?? .fallback
    }

    var effectiveIntensity: Double {
        switch source {
        case .explore: return Self.exploreIntensity
        case .playback: return Self.playbackIntensity
        case .idle: return Self.idleIntensity
        }
    }
}

// MARK: - 环境光底布

/// 双态画布（canvas）+ ambientGlow 大半径径向柔光 +
/// accent 辅光 + ambientVeil 遮罩（ink 对比 ≥4.5:1）。
/// 浅色环境光强度 ×0.45（近白底上不抢黑字），
/// 黑白单色模式柔光经 themed() 转灰阶。
/// palette / 强度变化 0.45s easeInOut 过渡；
/// 不拦截触摸，铺满含安全区外。
struct UI2Backdrop: View {
    @ObservedObject private var ambient = UI2AmbientStore.shared
    @ObservedObject private var desktop = DesktopStore.shared
    /// 观察主题中枢：单色/强调色切换即时重绘柔光
    @ObservedObject private var theme = UI2ThemeStore.shared
    @ObservedObject private var wallpaper = UI2WallpaperStore.shared
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion)
    private var reduceMotion

    private var palette: CoverPalette { ambient.effectivePalette }
    /// 生效强度：浅色降 alpha（×0.45），深色原强度
    private var intensity: Double {
        ambient.effectiveIntensity
            * (colorScheme == .light ? 0.45 : 1)
    }

    /// 窗口模糊设置（0...100%，默认 25）：0 = 静态画布无环境光，
    /// 越大柔光越散越亮，滑杆实时生效。
    private var blurPercent: Double {
        desktop.config.blurPercent
    }

    var body: some View {
        ZStack {
            DesignTokens.canvas
            // 自定义壁纸层（无壁纸为空）：在环境光之下、
            // 画布之上，玻璃/Dock 采样到的就是壁纸
            UI2WallpaperBackdropLayer()
            if blurPercent > 0.5 {
                Group {
                    mainGlow
                    accentGlow
                    // 全页渐变模糊融底：环境色化成色雾
                    // 融进画布下半部，各页同源
                    GradientBlurMelt(
                        melt: palette.cardBottomMeltColor,
                        glow: palette.ambientGlowColor,
                        start: 0.34,
                        strength: intensity)
                }
                // 全程单调：旧版半径 48% 后封顶、透明度
                // 30% 后封顶，滑杆后半段像没效果。现在
                // 0...100 全程映射，100% 半径 35 仍有性能上限。
                .blur(radius: blurPercent * 0.35)
                .drawingGroup()
                .opacity(0.25 + blurPercent / 100 * 0.75)
            }
            // 双态遮罩：深黑 35% 压氛围 / 浅白 55%
            // 提亮保黑字，均 ≥4.5:1，柔光色相仍可见。
            // 有壁纸时降至 35%（压暗改由壁纸滑杆控制，
            // 否则壁纸被遮罩埋掉）。
            DesignTokens.ambientVeil
                .opacity(wallpaper.hasImage ? 0.35 : 1)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .animation(transition, value: palette)
        .animation(transition, value: intensity)
    }

    private var transition: Animation? {
        UI2Motion.resolve(
            reduceMotion: reduceMotion,
            .easeInOut(
                duration: DesignTokens.ambientTransition))
    }

    /// 主柔光：顶部居中大半径径向衰减
    private var mainGlow: some View {
        RadialGradient(
            colors: [
                DesignTokens.themed(palette.ambientGlowColor)
                    .opacity(intensity),
                DesignTokens.themed(palette.ambientGlowColor)
                    .opacity(intensity * 0.42),
                .clear,
            ],
            center: UnitPoint(x: 0.5, y: 0.14),
            startRadius: 40,
            endRadius: 760)
    }

    /// 辅光：右下 accent 低强度呼应，避免单点死板
    private var accentGlow: some View {
        RadialGradient(
            colors: [
                DesignTokens.themed(palette.accentColor)
                    .opacity(intensity * 0.30),
                .clear,
            ],
            center: UnitPoint(x: 0.86, y: 0.74),
            startRadius: 20,
            endRadius: 460)
    }
}

// MARK: - 三段悬浮 Dock

/// 三段悬浮 Dock（本屏唯一玻璃层）：
/// 左 48 圆玻璃「+」Menu（导入 MIDI / .sf2 / 同步包，
/// 菜单由系统锚定按钮向上弹出，不压 Dock）；
/// 中 56 高玻璃胶囊（主胶囊档） 4 纯图标，选中半透明液态高光
/// 滑块 matchedGeometryEffect 滑动（禁死白实心）；
/// 右 48 圆形封面 + 2pt 进度环，点击开播放页。
/// 每个按钮均接线：导入走回调、tab 走绑定、
/// 封面走 onOpenStudio，无死按钮。
struct UI2Dock: View {
    @Binding var tab: UI2Tab
    let onImportMidi: () -> Void
    let onImportSoundFont: () -> Void
    let onImportSync: () -> Void
    let onOpenStudio: () -> Void

    @Namespace private var dockNS
    @State private var showImportDialog = false
    @Environment(\.accessibilityReduceMotion)
    private var reduceMotion
    @Environment(\.verticalSizeClass)
    private var verticalSizeClass
    @ObservedObject private var desktop = DesktopStore.shared

    /// 横屏紧凑：Dock 整体缩小并限宽居中，
    /// 390pt 高里不挤内容、不遮末行。
    private var isLandscape: Bool {
        UI2Landscape.isCompact(verticalSizeClass)
    }
    private var roundSize: CGFloat {
        DesignTokens.scaled(DesignTokens.dockRoundSize,
                            landscape: isLandscape)
    }
    private var capsuleHeight: CGFloat {
        DesignTokens.scaled(
            DesignTokens.dockCapsuleHeight,
            landscape: isLandscape)
    }
    private var iconSize: CGFloat { isLandscape ? 19 : 22 }

    /// 模块隐藏消费：被隐藏的 tab 不进 Dock；
    /// 走带（transport）隐藏时右封面钮一并移除，
    /// 中控台恒显保设置恢复入口。
    private var visibleTabs: [UI2Tab] {
        UI2Tab.allCases.filter { item in
            guard let kind = item.windowKind else { return true }
            return !desktop.isHidden(kind)
        }
    }

    var body: some View {
        GlassEffectContainer(spacing: 12) {
            HStack(alignment: .bottom,
                   spacing: isLandscape ? 10 : 12) {
                importMenuButton
                tabCapsule
                if !desktop.isHidden(.transport) {
                    UI2DockCoverButton(size: roundSize,
                                       action: onOpenStudio)
                }
            }
        }
        // 横屏限宽居中（安全区内，左右避灵动岛），
        // 不再横贯整屏压内容
        .frame(maxWidth: isLandscape ? 560 : .infinity)
        .padding(.horizontal, DesignTokens.margin)
        // 底距单一口径 DesignTokens.dockBottomPadding
        // （刘海机 34=安全区、SE 12 不悬空、横 10），
        // 与末行避让 clearance 同源推导不脱节；
        // 旧 +22 魔法数使实际底距 34、clearance
        // 却按 84 算，末行被 Dock 顶压 6pt。
        .padding(.bottom, DesignTokens.dockBottomPadding(
            landscape: isLandscape))
        .animation(UI2Motion.resolve(
            reduceMotion: reduceMotion,
            .easeInOut(duration: 0.3)),
            value: isLandscape)
    }

    // MARK: 左：导入菜单

    private var importMenuButton: some View {
        // 原生 confirmationDialog 替代 Menu：Menu 消失动画
        // 与 DocumentPicker 呈现竞态，真机菜单项点不动/
        // 选择器被吞（截图实证）；dialog 关闭后回调呈现。
        Button { showImportDialog = true } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: iconSize, weight: .semibold))
                .foregroundStyle(DesignTokens.ink)
                .frame(width: roundSize, height: roundSize)
                .liquidGlassSurface(in: Circle(),
                                    interactive: true,
                                    clear: true)
                .contentShape(Circle())
                // 热区扩到 56（横屏视觉 41 也保底
                // 56，真机反馈左下三点有点不动）
                .expandedTouchTarget(
                    horizontal: max(0, (56 - roundSize) / 2),
                    vertical: max(0, (56 - roundSize) / 2))
        }
        .buttonStyle(PressScaleButtonStyle())
        .accessibilityLabel("导入：MIDI、音色、同步包")
        .confirmationDialog("导入", isPresented: $showImportDialog,
                            titleVisibility: .visible) {
            Button("导入 MIDI") { onImportMidi() }
            Button("导入 .sf2 音色") { onImportSoundFont() }
            Button("导入同步包") { onImportSync() }
            Button("取消", role: .cancel) {}
        }
    }

    // MARK: 中：四图标胶囊

    private var tabCapsule: some View {
        HStack(spacing: 2) {
            ForEach(visibleTabs) { item in
                tabButton(item)
            }
        }
        .padding(4)
        .frame(maxWidth: .infinity)
        .frame(height: capsuleHeight)
        .liquidGlassSurface(in: Capsule(),
                            interactive: true,
                            clear: true)
        .sensoryFeedback(.selection, trigger: tab)
    }

    private func tabButton(_ item: UI2Tab) -> some View {
        Button {
            withAnimation(UI2Motion.resolve(
                reduceMotion: reduceMotion,
                .snappy(duration: 0.28))) {
                tab = item
            }
        } label: {
            Image(systemName: item.icon)
                .symbolEffect(.bounce, value: tab == item)
                .scaleEffect(tab == item ? 1.1 : 1)
                .font(.system(size: iconSize, weight: .semibold))
                .foregroundStyle(
                    tab == item
                        ? Color.white
                        : DesignTokens.ink)
                .frame(maxWidth: .infinity)
                .frame(height: capsuleHeight - 8)
                .background {
                    if tab == item {
                        selectionSlider
                    }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(PressScaleButtonStyle())
        .animation(UI2Motion.resolve(
            reduceMotion: reduceMotion,
            UI2Motion.popCurve), value: tab)
        .accessibilityLabel(item.accessibilityTitle)
        .accessibilityAddTraits(tab == item ? .isSelected : [])
    }

    /// 选中滑块（2ONE 图二）：深色实心圆压玻璃胶囊，
    /// 白图标，随 tab 液态滑动（matchedGeometry）。
    private var selectionSlider: some View {
        Circle()
            .fill(Color.black.opacity(0.72))
            .frame(width: capsuleHeight - 8,
                   height: capsuleHeight - 8)
            .matchedGeometryEffect(id: "ui2DockSelection",
                                   in: dockNS)
    }
}

// MARK: - Dock 右圆钮（封面 + 进度环）

/// 右 48 圆钮：currentTrack ?? 曲库首曲封面
/// （未播放显首曲，不退音符）；曲库全空才显音符占位。
/// 外圈 2pt 进度环 = position / duration。
/// 独立叶子订阅 engine，position 高频发布只重绘本钮。
struct UI2DockCoverButton: View {
    /// 总径（竖屏 48 / 横屏 ×0.85，由 Dock 传入）
    var size: CGFloat = DesignTokens.dockRoundSize
    let action: () -> Void

    @EnvironmentObject private var engine: CorePlayer
    @EnvironmentObject private var library: CoreLibrary
    @Environment(\.accessibilityReduceMotion)
    private var reduceMotion

    /// 展示曲：当前曲优先，未播放显曲库首曲
    private var displayTrack: CoreTrack? {
        engine.currentTrack ?? library.tracks.first
    }

    var body: some View {
        Button(action: action) {
            ZStack {
                coverContent
                progressRing
                // 解析/SF2 加载中同步转圈（同 Studio
                // 播放键/曲库列表口径）：旧版 Dock
                // 只显封面+进度环，准备中与暂停无
                // 区别、还报「已暂停」。
                if engine.currentTrack != nil,
                   engine.isPreparingPlayback {
                    PreparingPlaybackIndicator(color: .white)
                        .padding(5)
                        .background(Circle()
                            .fill(.black.opacity(0.38)))
                }
            }
            .frame(width: size, height: size)
            .contentShape(Circle())
        }
        .buttonStyle(PressScaleButtonStyle())
        .accessibilityLabel(accessibilityText)
        .onChange(of: engine.currentTrack?.id) { _, id in
            // 停止播放清回中性底，避免残留上一曲弱光
            if id == nil {
                UI2AmbientStore.shared.setPlayback(nil)
            }
        }
    }

    // MARK: 封面 / 占位

    @ViewBuilder
    private var coverContent: some View {
        if let track = displayTrack {
            CoverArtView(track: track,
                         onPalette: { palette in
                             reportPlayback(palette, for: track)
                         },
                         menuEnabled: false)
                .equatable()
                .frame(width: coverDiameter,
                       height: coverDiameter)
                .clipShape(Circle())
                .overlay(Circle().stroke(
                    DesignTokens.glassStroke,
                    lineWidth: DesignTokens.glassStrokeWidth))
        } else {
            Image(systemName: "music.note")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(DesignTokens.inkSecondary)
                .frame(width: size, height: size)
                .liquidGlassSurface(in: Circle(),
                                    interactive: true,
                                    clear: true)
        }
    }

    /// 封面直径：48 总径减进度环占位（环外径 48）
    private var coverDiameter: CGFloat { size - 4 }

    /// 仅当前曲封面 palette 上报播放弱光；
    /// 未播放时展示的首曲不上报，保持中性底。
    private func reportPlayback(_ palette: CoverPalette,
                                for track: CoreTrack) {
        guard engine.isCurrent(track) else { return }
        UI2AmbientStore.shared.setPlayback(palette)
    }

    // MARK: 进度环（叶子观察时钟，15fps 只重绘环）

    private var progressRing: some View {
        UI2DockProgressRingLeaf(size: size)
    }

    // MARK: 无障碍

    private var accessibilityText: String {
        guard let track = displayTrack else {
            return "打开播放页，暂无歌曲"
        }
        let name = library.displayTitle(for: track)
        let state = engine.isCurrent(track)
            ? (engine.isPreparingPlayback ? "准备中"
               : engine.loadFailed ? "播放失败"
               : engine.isPlaying ? "正在播放" : "已暂停")
            : "未播放"
        return "打开播放页，\(state)：\(name)"
    }
}

// MARK: - 根视图

/// UI2 根视图：Backdrop + 按 tab 切换的内容 +
/// 悬浮 Dock；内容铺满滚到 Dock 下方渐变模糊透出；
/// 播放页走空间景深模态卡（UI2DepthModalContainer：
/// 底部弹簧升起、背景缩 0.92 压暗 34%、下拽与左
/// 边缘右滑关闭），由父级 showStudio 绑定控制，
/// Dock 右圆钮点击即置 true，studio 内关闭按钮
/// 改绑定即下拽式退出。主题跟随设置
/// （App 根 preferredColorScheme），本壳不强制深色：
/// 画布/文字/玻璃全走 DesignTokens 双态动态色
/// （深 OLED 近黑白字 / 浅近白底黑字），单色模式
/// 环境光转灰阶、强调色恒黑白。
/// 页面视图由集成方以 @ViewBuilder 注入，
/// 只构建当前 tab 页（切页销毁旧页状态）。
struct UI2RootView: View {
    @Binding private var tab: UI2Tab
    @Binding private var showStudio: Bool

    private let onImportMidi: () -> Void
    private let onImportSoundFont: () -> Void
    private let onImportSync: () -> Void

    @Environment(\.accessibilityReduceMotion)
    private var reduceMotion
    @Environment(\.verticalSizeClass)
    private var verticalSizeClass
    @ObservedObject private var desktop = DesktopStore.shared
    /// tab 切换方向（曲库<工坊<搜索<中控序向）：
    /// 内容按方向滑入，空间连续。
    @State private var tabForward = true

    private var isLandscape: Bool {
        UI2Landscape.isCompact(verticalSizeClass)
    }

    /// Dock 写入拦截：先定方向再切 tab，过渡才朝对侧滑
    private var tabBinding: Binding<UI2Tab> {
        Binding(get: { tab }, set: { newTab in
            let tabs = UI2Tab.allCases
            tabForward = (tabs.firstIndex(of: newTab) ?? 0)
                >= (tabs.firstIndex(of: tab) ?? 0)
            tab = newTab
        })
    }

    private let explore: () -> AnyView
    private let workshop: () -> AnyView
    private let searchSound: () -> AnyView
    private let control: () -> AnyView
    private let studio: () -> AnyView

    init<Explore: View, Workshop: View, Search: View,
         Control: View, Studio: View>(
        tab: Binding<UI2Tab>,
        showStudio: Binding<Bool>,
        onImportMidi: @escaping () -> Void,
        onImportSoundFont: @escaping () -> Void,
        onImportSync: @escaping () -> Void,
        @ViewBuilder explore: @escaping () -> Explore,
        @ViewBuilder workshop: @escaping () -> Workshop,
        @ViewBuilder searchSound: @escaping () -> Search,
        @ViewBuilder control: @escaping () -> Control,
        @ViewBuilder studio: @escaping () -> Studio
    ) {
        self._tab = tab
        self._showStudio = showStudio
        self.onImportMidi = onImportMidi
        self.onImportSoundFont = onImportSoundFont
        self.onImportSync = onImportSync
        self.explore = { AnyView(explore()) }
        self.workshop = { AnyView(workshop()) }
        self.searchSound = { AnyView(searchSound()) }
        self.control = { AnyView(control()) }
        self.studio = { AnyView(studio()) }
    }

    var body: some View {
        // 空间景深模态：背景 = Backdrop + tab 内容 +
        // Dock（升起时同步缩 0.92 压暗 34%），前景 =
        // 播放页卡（下拽/左边缘右滑关闭，见容器注释）；
        // 不再叠 gradientBlurAppear，升起本身即入场。
        // 播放页走系统原生全屏呈现：自研景深模态
        // 真机多次卡在压暗背景+卡片不升起（状态机/
        // 首帧重活堵主线程），原生呈现根治这一类
        ZStack {
            UI2Backdrop()
            content
                .ui2StaggerAppear(1, key: "shell-content")
        }
        // Dock 只占底部 overlay 条，绝不做全屏
        // 层压在页面上方：旧 dockLayer 全高
        // VStack+Spacer 铺满整屏压在各页顶栏
        // 之上，Spacer 区与顶栏分段胶囊重叠，
        // 是顶栏点不动的覆盖层嫌疑之一（同
        // Spacer 吃命中真机实证类）；overlay
        // 只占色雾高 160 的底部条，够不着顶栏。
        .overlay(alignment: .bottom) { dockLayer }
        .fullScreenCover(isPresented: $showStudio) {
            studio()
        }
        .onChange(of: tab) { _, newTab in
            // 离开曲库清强光，回落播放弱光 / 中性底
            if newTab != .explore {
                UI2AmbientStore.shared.clearExplore()
            }
            // 回调切到已被隐藏的页（如设置里打开工坊）也切走
            ensureVisibleTab()
        }
        .onChange(of: DesktopStore.shared.config.hiddenKinds) {
            _, _ in
            ensureVisibleTab()
        }
        .onAppear { ensureVisibleTab() }
    }

    /// 当前 tab 页面；铺满全高，内容滚到悬浮 Dock
    /// 下方由玻璃模糊透出（2ONE 图二），各页滚动
    /// 内容自带底部 inset 保末行可滚出 Dock 之上。
    private var content: some View {
        Group {
            switch tab {
            case .explore: explore()
            case .workshop: workshop()
            case .searchSound: searchSound()
            case .control: control()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .transition(.gradientBlurSlide(forward: tabForward))
        .animation(UI2Motion.resolve(
            reduceMotion: reduceMotion,
            UI2Motion.pageCurve), value: tab)
    }

    /// 当前 tab 被模块隐藏时切到首个可见 tab，
    /// 防 Dock 无选中、内容停在已隐藏页。
    private func ensureVisibleTab() {
        guard let kind = tab.windowKind,
              desktop.isHidden(kind) else { return }
        tab = UI2Tab.allCases.first { item in
            guard let itemKind = item.windowKind
            else { return true }
            return !desktop.isHidden(itemKind)
        } ?? .control
    }

    private var dockLayer: some View {
        // Dock 背后垫渐变模糊色雾：各页内容滑进 Dock
        // 区域先化开，不在玻璃缝隙里锐利透出乱字
        // （工坊截图底栏下「模拟器」透出实证）；
        // 色雾延到屏幕底边，无直角切线。
        // 只占底部一条（色雾高），不铺满全屏
        // 挡上面按钮触摸：无全高 VStack/Spacer。
        ZStack(alignment: .bottom) {
            GradientBlurScrim(edge: .bottom,
                              height: isLandscape ? 96 : 160)
                .ignoresSafeArea(.container, edges: .bottom)
                .allowsHitTesting(false)
            UI2Dock(tab: tabBinding,
                    onImportMidi: onImportMidi,
                    onImportSoundFont: onImportSoundFont,
                    onImportSync: onImportSync,
                    onOpenStudio: { showStudio = true })
        }
        .frame(maxWidth: .infinity, alignment: .bottom)
        .ui2StaggerAppear(2, key: "shell-dock")
        // 贴物理底边：安全区只避 Home 指示条，
        // 悬浮 Dock 与原生 tab bar 同口径压进
        // 指示条区，底距由 dockBottomInset 定。
        // 键盘区一并忽略：旧版只忽略 container，
        // 键盘升起时 Dock 被键盘安全区顶到键盘
        // 上方悬浮，盖住键盘「完成」条与搜索
        // 结果/输入框下沿；原生 tab bar 是停在
        // 物理底被键盘盖住，Dock 同口径。
        .ignoresSafeArea(.container, edges: .bottom)
        .ignoresSafeArea(.keyboard, edges: .bottom)
    }
}

/// Dock 进度环叶子：单独观察播放时钟，
/// position 高频发布不重绘 Dock/封面/根容器。
private struct UI2DockProgressRingLeaf: View {
    var size: CGFloat = DesignTokens.dockRoundSize
    @EnvironmentObject private var engine: CorePlayer
    @EnvironmentObject private var clock: PlaybackClock

    var body: some View {
        ZStack {
            Circle()
                .stroke(DesignTokens.canvas.opacity(0.55),
                        lineWidth: 4)
            Circle()
                .stroke(DesignTokens.ink.opacity(0.22),
                        lineWidth: 2)
            Circle()
                .trim(from: 0, to: progress)
                .stroke(DesignTokens.ink,
                        style: StrokeStyle(lineWidth: 2,
                                           lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: size - 2, height: size - 2)
        .allowsHitTesting(false)
    }

    /// 0...1 钳制；无当前曲恒 0（首曲不冒充进度）
    private var progress: Double {
        guard engine.currentTrack != nil else { return 0 }
        let total = engine.duration > 0
            ? engine.duration
            : (engine.currentTrack?.duration ?? 0)
        guard total > 0, total.isFinite,
              clock.position.isFinite else { return 0 }
        return min(max(clock.position / total, 0), 1)
    }
}
