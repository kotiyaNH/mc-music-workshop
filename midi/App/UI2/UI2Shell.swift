import SwiftUI
import UIKit

// MARK: - UI2 外壳（全重写路3-甲）
//
// 规范：双态画布（深纯黑 OLED #000000 / 浅近白 #F2F3F5，
// DesignTokens.canvas 动态色）、底栏纯图标无文字。
// 27.8.15 原生导航（kotiya「把原来拆了」）：
// 自研 Dock/玻璃底衬/滑块/GlassEffectContainer
// 整套删除——真机定罪容器玻璃宿主层压内容之上
// 吃触摸+折射滑块成波浪。底栏改系统 TabView
// （iOS 26 原生液态玻璃 tab bar），导入三点+
// 封面进度钮进系统 tabViewBottomAccessory。
// 默认无壁纸零模糊层：Backdrop 只有套装画布
// 实底，不叠环境光/融底/遮罩；有自定义壁纸
// 才启用模糊层（环境光强度浅色降至 45% +
// wallpaperVeil 保 ink ≥4.5:1，见 DesignTokens
// 实算）；黑白单色模式环境光转灰阶。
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
/// 平板多窗口内无 Dock：悬浮件底距只留呼吸，
/// 不叠 Dock 避让悬空压内容（夜审第4轮）
private struct UI2InTabletWindowKey: EnvironmentKey {
    static let defaultValue = false
}
extension EnvironmentValues {
    var ui2InTabletWindow: Bool {
        get { self[UI2InTabletWindowKey.self] }
        set { self[UI2InTabletWindowKey.self] = newValue }
    }
}

/// 手机形态（短边 <600，单页 + Dock）：根容器
/// 非平板分支注入 true；各页只在此为 true 时走
/// 手机模块化排布，平板多窗口恒 false 不受影响。
/// iPad 窄分屏退单页同属手机形态。
private struct UI2PhoneFormKey: EnvironmentKey {
    static let defaultValue = false
}
extension EnvironmentValues {
    var ui2PhoneForm: Bool {
        get { self[UI2PhoneFormKey.self] }
        set { self[UI2PhoneFormKey.self] = newValue }
    }
}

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

/// 双态画布（canvas）实底；有自定义壁纸才叠
/// 壁纸层 + ambientGlow 大半径径向柔光 + accent
/// 辅光 + 融底 + wallpaperVeil 遮罩。无壁纸
/// 零模糊层（窗口模糊滑杆只在有壁纸时生效，
/// 设置页已配套禁用）。浅色环境光强度 ×0.45，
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
            // 模糊层仅壁纸时启用：无壁纸只有画布
            // 实底，环境光/融底/遮罩全不叠
            if wallpaper.hasImage {
                // 自定义壁纸层：在环境光之下、画布
                // 之上，玻璃/Dock 采样到的就是壁纸
                UI2WallpaperBackdropLayer()
                if blurPercent > 0.5 {
                    Group {
                        // 环境彩光只深色（深色高光保留）；
                        // 浅色撤彩色径向渐变，只留融底罩
                        if colorScheme == .dark {
                            mainGlow
                            accentGlow
                        }
                        // 全页渐变模糊融底：环境色化成色雾
                        // 融进画布下半部，各页同源
                        GradientBlurMelt(
                            melt: palette.cardBottomMeltColor,
                            glow: palette.ambientGlowColor,
                            start: 0.34,
                            strength: intensity,
                            bottomOpacity: 0.34)
                    }
                    // 不再挂全屏 .blur+drawingGroup：径向
                    // 渐变本身已是柔光（半径 460~760），
                    // 默认再糊 8.75pt 观感近乎无差，却让
                    // 每次 palette 动画（切卡/切歌 0.3s）
                    // 逐帧全屏离屏栅格+高斯（约 12MB 层
                    // ×36 帧/次），滚动选卡即持续发热。
                    // 滑杆仍全程控制柔光透明度。
                    .opacity(0.25 + blurPercent / 100 * 0.75)
                }
                // 壁纸专用保底遮罩（深 65%/浅 79%，
                // 保 secondary，仍透壁纸）
                DesignTokens.wallpaperVeil
            }
            // 内容页背景不铺多线条（只开屏引导保留）：
            // 全屏游荡线压内容又费电，编号橙点缀在
            // 各页卡头保留即可。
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

/// 三段悬浮 Dock（27.8.12 全部重做）：左玻璃圆钮
/// 三点（导入 MIDI / .sf2 / 同步包，
/// confirmationDialog 系统呈现）；中玻璃胶囊
/// 四图标段，选中滑块液态滑动；右圆形封面 +
/// 进度环 + 玻璃环底衬，点击开播放页。三件同高
/// 56（横屏缩放），每钮按压缩放 + 点按震动
/// （含点已选中 tab），无死按钮。
/// zoom 转场源标记（无命名空间时直通）
struct ZoomSource: ViewModifier {
    var namespace: Namespace.ID?
    func body(content: Content) -> some View {
        if let namespace {
            content.matchedTransitionSource(
                id: "studio", in: namespace)
        } else {
            content
        }
    }
}

struct UI2Dock: View {
    @Binding var tab: UI2Tab
    let onImportMidi: () -> Void
    let onImportSoundFont: () -> Void
    let onImportSync: () -> Void
    let onOpenStudio: () -> Void
    var zoomNamespace: Namespace.ID? = nil

    @Environment(\.accessibilityReduceMotion)
    private var reduceMotion
    @Environment(\.verticalSizeClass)
    private var verticalSizeClass
    @ObservedObject private var desktop = DesktopStore.shared
    /// 底栏色雾仅壁纸时启用（无壁纸零模糊层）
    @ObservedObject private var wallpaper =
        UI2WallpaperStore.shared
    /// 导入三点确认弹窗状态（27.8.16 回归补回：
    /// Dock 回归时引用了附件条时代的弹窗状态，
    /// 声明须随 Dock 一起回来，否则编译未定义）。
    @State private var showImportDialog = false

    /// 横屏紧凑：Dock 整体缩小并限宽居中，
    /// 390pt 高里不挤内容、不遮末行。
    private var isLandscape: Bool {
        UI2Landscape.isCompact(verticalSizeClass)
    }
    private var capsuleHeight: CGFloat {
        DesignTokens.scaled(
            DesignTokens.dockCapsuleHeight,
            landscape: isLandscape)
    }
    private var iconSize: CGFloat { isLandscape ? 17 : 20 }

    /// 模块隐藏消费：被隐藏的 tab 不进 Dock；
    /// 走带（transport）隐藏时右封面钮一并移除，
    /// 中控台恒显保设置恢复入口。
    private var visibleTabs: [UI2Tab] {
        UI2Tab.allCases.filter { item in
            guard let kind = item.windowKind else { return true }
            return !desktop.isHidden(kind)
        }
    }

    /// 底栏点按震动：命中即震（含点已选中 tab，
    /// onReselect 补震），
    /// 真机一测分清「没点中」还是「点了没切」。
    /// 与顶栏 topBarHaptic 同档（.light）。
    private func dockHaptic() {
        UIImpactFeedbackGenerator(style: .light)
            .impactOccurred()
    }

    var body: some View {
        // 27.8.16 最小触摸修复：原样回归 8941c06，
        // 仅拆 GlassEffectContainer 罩整排按钮层
        // （宿主层压按钮吃触摸+折射滑块成波浪）；
        // 玻璃底衬各自 non-interactive 关命中。
        HStack(alignment: .center,
               spacing: isLandscape ? 10 : 12) {
            importMenuButton
            tabCapsule
            if !desktop.isHidden(.transport) {
                UI2DockCoverButton(size: capsuleHeight) {
                    dockHaptic()
                    onOpenStudio()
                }
                .modifier(ZoomSource(
                    namespace: zoomNamespace))
            }
        }
        // 宽屏单页（Stage Manager）胶囊封顶 560，
        // 不随窗宽拉满、四段被撑成巨段
        .frame(maxWidth: 560)
        .padding(.horizontal, DesignTokens.margin)
        // 无小横条适配：Dock 层已 ignoresSafeArea
        // 贴物理底，padding 用正值距物理底 16
        // （横屏 12）。旧版 Dock 在 safeAreaInset
        // 内靠负 padding 换算，挪进 ZStack 后胶囊
        // 伸出父容器底边，父层命中裁剪把整排
        // 按钮触摸吃掉（build155 真机全点不动）。
        .padding(.bottom, DesignTokens.dockBottomPadding(
            landscape: isLandscape))
        .animation(UI2Motion.resolve(
            reduceMotion: reduceMotion,
            .easeInOut(duration: 0.3)),
            value: isLandscape)
        // 底雾根层单源（UI2RootView），Dock
        // 不再自带，避免与根层叠层
    }

    // MARK: 左：导入菜单

    private var importMenuButton: some View {
        // 玻璃圆钮三点：视觉与胶囊同高 56，命中
        // 整圆；confirmationDialog 三导入+取消不变
        // （Menu 与 DocumentPicker 呈现竞态老坑）。
        Button {
            dockHaptic()
            showImportDialog = true
        } label: {
            GlassCircleLabel(
                systemImage: "ellipsis",
                diameter: capsuleHeight,
                iconSize: iconSize)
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

    // MARK: 中：四图标玻璃分段

    private var tabCapsule: some View {
        // 玻璃底衬胶囊 + 图标段：隐藏模块动态
        // 增删段，选中滑块液态滑动，点已选中
        // 震动；程序化切 tab 不震（回调只在点按）。
        GlassSegmentedBar(
            options: visibleTabs.map {
                .init(value: $0, systemImage: $0.icon,
                      label: $0.accessibilityTitle)
            },
            selection: Binding(
                get: { tab },
                set: { newTab in
                    dockHaptic()
                    tab = newTab
                }),
            height: capsuleHeight,
            iconSize: iconSize,
            onReselect: { dockHaptic() },
            solidSelection: true)
        .frame(maxWidth: .infinity)
    }
}

// MARK: - 封面钮（Dock 右圆钮，封面 + 进度环）

/// 右 48 圆钮：currentTrack ?? 曲库首曲封面
/// （未播放显首曲，不退音符）；曲库全空才显音符占位。
/// 外圈 2pt 进度环 = position / duration。
/// 独立叶子订阅 engine，position 高频发布只重绘本钮。
/// 27.8.12 重做：玻璃环底衬 + 封面/进度环视觉
/// （不拦触摸）+ 整圆命中 Button（56×56，
/// 按压缩放反馈），点开播放页。
struct UI2DockCoverButton: View {
    /// 总径（竖屏 48 / 横屏 ×0.85，由 Dock 传入）
    var size: CGFloat = 44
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
        ZStack {
            coverContent
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            progressRing
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            // 解析/SF2 加载中同步转圈（同 Studio
            // 播放键/曲库列表口径）：旧版 Dock
            // 只显封面+进度环，准备中与暂停无
            // 区别、还报「已暂停」。
            if engine.currentTrack != nil,
               engine.isPreparingPlayback {
                PreparingPlaybackIndicator(color: .white)
                    .padding(5)
                    .background(Circle()
                        .fill(.black.opacity(0.55)))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            // 玻璃环底衬 + 整圆命中 Button：
            // 视觉层不拦触摸，命中面整圆。
            Button(action: action) {
                Color.clear
                    .frame(width: size, height: size)
                    .contentShape(Circle())
                    .expandedTouchTarget(
                        horizontal: max(
                            0, (44 - size) / 2),
                        vertical: max(
                            0, (44 - size) / 2))
            }
            .buttonStyle(PressScaleButtonStyle())
            .accessibilityLabel(accessibilityText)
        }
        .frame(width: size, height: size)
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
            // 占位圆不再挂 interactive glass
            // （底栏整类撤掉，见文件头）：中性
            // 填充 + 玻璃描边保圆钮轮廓，命中
            // 全归原生命中层。
            Image(systemName: "music.note")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(DesignTokens.inkSecondary)
                .frame(width: coverDiameter,
                       height: coverDiameter)
                .background(Circle()
                    .fill(DesignTokens.ink.opacity(0.08)))
                .overlay(Circle().stroke(
                    DesignTokens.glassStroke,
                    lineWidth: DesignTokens.glassStrokeWidth))
        }
    }

    /// 封面大圆缩小配图标（kotiya 定，双端）：
    /// 视觉封面 40、进度环 44，命中仍整钮 56，
    /// 不再 52 大圆压过 20 图标。
    private var coverDiameter: CGFloat {
        min(size - 16, 40)
    }
    private var ringDiameter: CGFloat {
        coverDiameter + 4
    }

    /// 仅当前曲封面 palette 上报播放弱光；
    /// 未播放时展示的首曲不上报，保持中性底。
    private func reportPlayback(_ palette: CoverPalette,
                                for track: CoreTrack) {
        guard engine.isCurrent(track) else { return }
        UI2AmbientStore.shared.setPlayback(palette)
    }

    // MARK: 进度环（叶子观察时钟，15fps 只重绘环）

    private var progressRing: some View {
        UI2DockProgressRingLeaf(size: ringDiameter)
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

// MARK: - 根视图（系统原生 TabView）

/// UI2 根视图（27.8.15）：8941c06 三段 Dock 原样回归，safeAreaInset 承载
/// （iOS 26 原生液态玻璃 tab bar，触摸/选中态/
/// 折射全系统行为），导入三点与封面进度钮进
/// 系统 tabViewBottomAccessory（原生玻璃胶囊）。
/// 自研 overlay Dock/双 ignoresSafeArea/色雾底带/
/// 内容转场全删。隐藏模块动态增删 tab，中控恒显；
/// 走带隐藏时封面钮撤下。切 tab 震动保留作诊断
/// （系统栏点按本有反馈，震动在 Binding set）。
/// 页面由集成方注入，TabView 保留各页状态。
struct UI2RootView: View {
    @Binding private var tab: UI2Tab
    @Binding private var showStudio: Bool

    private let onImportMidi: () -> Void
    private let onImportSoundFont: () -> Void
    private let onImportSync: () -> Void

    @ObservedObject private var desktop = DesktopStore.shared
    /// zoom 转场命名空间：Dock 封面钮→播放页
    @Namespace private var zoomNamespace
    @Environment(\.verticalSizeClass)
    private var verticalSizeClass
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion)
    private var reduceMotion
    // 平板多窗口状态（手机不启用）：开窗顺序即 z 序；
    // 打开/最小化/最大化/焦点/offset 持久化，
    // 重启与形态切换不丢窗位（UserDefaults 直读初值）。
    @State private var openWindows: [UI2Tab] =
        UI2RootView.loadTabs("ui2TabletOpenWindows")
        ?? [.explore, .workshop]
    @State private var minimizedWindows: Set<UI2Tab> =
        Set(UI2RootView.loadTabs(
            "ui2TabletMinimizedWindows") ?? [])
    @State private var maximizedWindows: Set<UI2Tab> =
        Set(UI2RootView.loadTabs(
            "ui2TabletMaximizedWindows") ?? [])
    @State private var focusedWindow: UI2Tab =
        UI2Tab(rawValue: UserDefaults.standard
            .string(forKey: "ui2TabletFocusedWindow")
            ?? "") ?? .workshop
    @State private var windowOffsets: [UI2Tab: CGSize] =
        UI2RootView.loadOffsets()
    /// 平板形态滞回：进 620/退 580，拖分屏临界
    /// 不反复跨 600 重建整页丢页内状态
    @State private var tabletForm: Bool?
    @State private var dragBases: [UI2Tab: CGSize] = [:]
    @State private var dragSamples:
        [UI2Tab: [(Date, CGSize)]] = [:]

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

    /// 模块隐藏消费：被隐藏的 tab 不进 tab bar，
    /// 中控台恒显保设置恢复入口。
    private var visibleTabs: [UI2Tab] {
        UI2Tab.allCases.filter { item in
            guard let kind = item.windowKind else { return true }
            return !desktop.isHidden(kind)
        }
    }

    private static func loadTabs(
        _ key: String) -> [UI2Tab]? {
        guard let raw = UserDefaults.standard
            .string(forKey: key) else { return nil }
        return raw.split(separator: ",")
            .compactMap { UI2Tab(rawValue: String($0)) }
    }

    private static func loadOffsets()
        -> [UI2Tab: CGSize] {
        guard let raw = UserDefaults.standard
            .string(forKey: "ui2TabletWindowOffsets")
        else { return [:] }
        var result: [UI2Tab: CGSize] = [:]
        for part in raw.split(separator: ";") {
            let fields = part.split(separator: ":")
            guard fields.count == 2,
                  let tab = UI2Tab(
                      rawValue: String(fields[0]))
            else { continue }
            let xy = fields[1].split(separator: ",")
            guard xy.count == 2,
                  let x = Double(xy[0]),
                  let y = Double(xy[1])
            else { continue }
            result[tab] = CGSize(width: x, height: y)
        }
        return result
    }

    private func persistWindows() {
        let defaults = UserDefaults.standard
        defaults.set(
            openWindows.map(\.rawValue)
                .joined(separator: ","),
            forKey: "ui2TabletOpenWindows")
        defaults.set(
            minimizedWindows.map(\.rawValue)
                .joined(separator: ","),
            forKey: "ui2TabletMinimizedWindows")
        defaults.set(
            maximizedWindows.map(\.rawValue)
                .joined(separator: ","),
            forKey: "ui2TabletMaximizedWindows")
        defaults.set(focusedWindow.rawValue,
                     forKey: "ui2TabletFocusedWindow")
        let offsets: [String] = windowOffsets.map {
            item, offset in
            "\(item.rawValue):\(offset.width),\(offset.height)"
        }
        defaults.set(offsets.joined(separator: ";"),
                     forKey: "ui2TabletWindowOffsets")
    }

    /// 尺寸变化 clamp offset：标题栏恒可达
    /// （横向至少露 96、纵向不越顶/任务栏上方），
    /// 最大化窗清 offset 回居中。
    private func clampWindowOffsets(in size: CGSize) {
        var changed = false
        for item in Array(windowOffsets.keys) {
            if maximizedWindows.contains(item) {
                windowOffsets[item] = nil
                changed = true
                continue
            }
            guard let offset = windowOffsets[item]
            else { continue }
            let win = windowSize(item, in: size)
            let clamped = CGSize(
                width: min(max(offset.width,
                               -win.width + 96),
                           size.width - 96),
                height: min(max(offset.height, 0),
                            size.height - 96))
            if clamped != offset {
                windowOffsets[item] = clamped
                changed = true
            }
        }
        if changed { persistWindows() }
    }

    var body: some View {
        GeometryReader { geo in
            // 形态按设备+短边判：iPhone 横屏仍手机，
            // iPad 窄分屏退单页，平板全屏多窗口无导航栏；
            // 滞回进 620/退 580 防临界抖动重建
            let shortSide = min(geo.size.width,
                                geo.size.height)
            let isTablet =
                UIDevice.current.userInterfaceIdiom == .pad
                && (tabletForm ?? (shortSide >= 600))
            ZStack {
                UI2Backdrop()
                if isTablet {
                    tabletWindows(size: geo.size)
                } else {
                    // 三层写死：内容 / 底雾 / Dock。
                    // 旧版底雾 overlay 挂在 page 上、
                    // Dock 走 safeAreaInset：雾的底边
                    // 被 inset 边界截在 Dock 顶一线，
                    // 强雾段戛然而止=横贯硬线断开
                    // （build154 真机绿圈）。顶雾同理
                    // 不再挂根层压顶栏，改各页挂在
                    // 内容与顶栏之间（见各页）。
                    ZStack(alignment: .bottom) {
                        page(for: tab)
                            .frame(maxWidth: .infinity,
                                   maxHeight: .infinity)
                            .environment(
                                \.ui2PhoneForm, true)
                            // 只预留 Dock 高度给滚动
                            // 避让，Dock 本体在雾上层
                            .safeAreaInset(edge: .bottom, spacing: 0) {
                                Color.clear
                                    .frame(height:
                                        DesignTokens.scaled(
                                            DesignTokens
                                                .dockCapsuleHeight,
                                            landscape:
                                                UI2Landscape
                                                    .isCompact(
                                                        verticalSizeClass))
                                        + DesignTokens
                                            .physicalBottomPadding(
                                                landscape:
                                                    UI2Landscape
                                                        .isCompact(
                                                            verticalSizeClass)))
                                    .allowsHitTesting(false)
                            }
                        // 底雾+Dock 同层贴物理底：
                        // 整层 ignoresSafeArea，雾从
                        // 物理底盖满到 Dock 上方羽化，
                        // 不留安全区那截无雾硬线；
                        // Dock 正 padding 完整落在
                        // 层内，触摸不被父层裁。
                        // 雾关触摸（组件内+此处双关），
                        // 只糊不拦，Dock 在雾上恒锐利。
                        ZStack(alignment: .bottom) {
                            GradientBlurScrim(
                                edge: .bottom,
                                height: UI2Landscape
                                    .isCompact(
                                        verticalSizeClass)
                                    ? 104 : 140,
                                strength: 0.8,
                                plateau: UI2Landscape
                                    .isCompact(
                                        verticalSizeClass)
                                    ? 0.58 : 0.51)
                                .allowsHitTesting(false)
                            UI2Dock(
                                tab: $tab,
                                onImportMidi: onImportMidi,
                                onImportSoundFont:
                                    onImportSoundFont,
                                onImportSync: onImportSync,
                                onOpenStudio: {
                                    showStudio = true
                                },
                                zoomNamespace:
                                    zoomNamespace)
                        }
                        .frame(maxWidth: .infinity,
                               maxHeight: .infinity,
                               alignment: .bottom)
                        .ignoresSafeArea(
                            .container,
                            edges: .bottom)
                    }
                    .frame(maxWidth: .infinity,
                           maxHeight: .infinity)
                }
            }
            .frame(width: geo.size.width,
                   height: geo.size.height)
            .onAppear {
                if tabletForm == nil {
                    tabletForm = shortSide >= 600
                }
            }
            .onChange(of: geo.size) { _, size in
                clampWindowOffsets(in: size)
                let short = min(size.width, size.height)
                if tabletForm == true, short < 580 {
                    tabletForm = false
                } else if tabletForm == false,
                          short >= 620 {
                    tabletForm = true
                }
            }
        }
        .fullScreenCover(isPresented: $showStudio) {
            studio()
                .navigationTransition(.zoom(
                    sourceID: "studio",
                    in: zoomNamespace))
        }
        .onChange(of: tab) { _, newTab in
            if newTab != .explore {
                UI2AmbientStore.shared.clearExplore()
            }
            ensureVisibleTab()
        }
        .onChange(of: DesktopStore.shared.config.hiddenKinds) {
            _, _ in
            ensureVisibleTab()
            // 聚焦窗被模块隐藏：焦点回退可见窗，
            // 不留在已消失的窗上（任务栏误标）。
            if !visibleTabs.contains(focusedWindow),
               let next = focusFallback(
                   excluding: focusedWindow) {
                focusedWindow = next
            }
        }
        .onAppear { ensureVisibleTab() }
        // 无小横条适配（2026-12-29 kotiya）：
        // 最新系统无常驻 Home 小横条，全 App
        // 请求自动隐藏，底胶囊按距底 16 排。
        .persistentSystemOverlays(.hidden)
    }


    // MARK: 平板多窗口（无导航栏）

    /// 窗口状态（任务栏/窗口菜单 共用一口径）：
    /// 判定序关闭>最小化>全屏>聚焦>已打开——
    /// 无可见窗时 focusedWindow 可为旧值，
    /// 不得把最小化/已关闭窗误标聚焦黑底。
    private enum TabletWindowState {
        case focused, open, minimized, maximized, closed
        var suffix: String {
            switch self {
            case .focused: return "当前窗口"
            case .open: return "已打开"
            case .minimized: return "已最小化"
            case .maximized: return "全屏"
            case .closed: return "未打开"
            }
        }
    }

    private func windowState(
        _ item: UI2Tab) -> TabletWindowState {
        if !openWindows.contains(item) { return .closed }
        if minimizedWindows.contains(item) {
            return .minimized
        }
        if maximizedWindows.contains(item) {
            return .maximized
        }
        return item == focusedWindow ? .focused : .open
    }

    /// 焦点回退只落可见窗（已打开、未最小化、
    /// 未被模块隐藏），按 z 序取最上层；
    /// 无可见窗返回 nil，调用方不硬指最小化窗。
    private func focusFallback(
        excluding item: UI2Tab) -> UI2Tab? {
        openWindows.reversed().first {
            $0 != item
                && !minimizedWindows.contains($0)
                && visibleTabs.contains($0)
        }
    }

    private var windowAnimation: Animation? {
        UI2Motion.resolve(reduceMotion: reduceMotion,
                          UI2Motion.pageCurve)
    }

    private func openWindow(_ item: UI2Tab) {
        withAnimation(windowAnimation) {
            openWindows.removeAll { $0 == item }
            openWindows.append(item)
            minimizedWindows.remove(item)
            focusedWindow = item
            tab = item
        }
        persistWindows()
    }

    /// 最小化：动画过渡（窗向底部任务栏收，
    /// 见 tabletWindow transition），焦点转移
    /// 到下一可见窗并同步 tab，不瞬间消失、
    /// 不把焦点留在看不见的窗上。
    private func minimizeWindow(_ item: UI2Tab) {
        withAnimation(windowAnimation) {
            minimizedWindows.insert(item)
            if focusedWindow == item,
               let next = focusFallback(excluding: item) {
                focusedWindow = next
                tab = next
            }
        }
        persistWindows()
    }

    /// 关闭：清 maximized/minimized（重开回
    /// 普通窗，不回全屏/最小化），焦点只回退
    /// 可见窗；拖动锚一并清防重开串位。
    private func closeWindow(_ item: UI2Tab) {
        withAnimation(windowAnimation) {
            openWindows.removeAll { $0 == item }
            maximizedWindows.remove(item)
            minimizedWindows.remove(item)
            dragBases[item] = nil
            if focusedWindow == item,
               let next = focusFallback(excluding: item) {
                focusedWindow = next
                tab = next
            }
        }
        persistWindows()
    }

    /// 最大化/还原大小：关/最小化态先打开还原
    /// 再切全屏，焦点恒落本窗。
    private func toggleMaximizeWindow(_ item: UI2Tab) {
        withAnimation(windowAnimation) {
            if !openWindows.contains(item) {
                openWindows.append(item)
            } else {
                openWindows.removeAll { $0 == item }
                openWindows.append(item)
            }
            minimizedWindows.remove(item)
            if maximizedWindows.contains(item) {
                maximizedWindows.remove(item)
            } else {
                maximizedWindows.insert(item)
                // 最大化清 offset，渲染时居中
                windowOffsets[item] = nil
            }
            focusedWindow = item
            tab = item
        }
        persistWindows()
    }

    /// 任务栏点按：已聚焦可见窗再点=最小化
    /// （任务栏惯例），其余一律恢复/打开并聚焦。
    private func taskbarTap(_ item: UI2Tab) {
        if windowState(item) == .focused
            || (windowState(item) == .maximized
                && focusedWindow == item) {
            minimizeWindow(item)
        } else {
            openWindow(item)
        }
    }

    private func windowSize(
        _ item: UI2Tab, in size: CGSize
    ) -> CGSize {
        if maximizedWindows.contains(item) {
            return CGSize(
                width: size.width - 32,
                height: size.height - 96)
        }
        // 默认双窗扣左右边距 24×2+窗间 16 后
        // 曲库 42% / 工坊 58%，并排不重叠；
        // 其余窗取可用宽一半。
        let available = max(size.width - 64, 320)
        let fraction: CGFloat
        switch item {
        case .explore: fraction = 0.42
        case .workshop: fraction = 0.58
        case .searchSound, .control: fraction = 0.50
        }
        return CGSize(
            width: min(max(available * fraction, 320),
                       size.width - 48),
            height: max(size.height - 120, 420))
    }

    private func defaultOffset(
        _ item: UI2Tab, in size: CGSize
    ) -> CGSize {
        let win = windowSize(item, in: size)
        switch item {
        case .explore:
            return CGSize(width: 24, height: 24)
        case .workshop:
            // 紧贴曲库窗右侧（24+42%可用宽+16），
            // 与曲库默认位不重叠
            let exploreWidth = windowSize(
                .explore, in: size).width
            return CGSize(
                width: min(24 + exploreWidth + 16,
                           max(24, size.width
                               - win.width - 24)),
                height: 24)
        case .searchSound:
            return CGSize(
                width: max(24, (size.width - win.width) / 2 - 60),
                height: 56)
        case .control:
            return CGSize(
                width: max(24, (size.width - win.width) / 2 + 60),
                height: 56)
        }
    }

    @ViewBuilder
    private func tabletWindows(size: CGSize) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(openWindows, id: \.self) { item in
                if !minimizedWindows.contains(item),
                   visibleTabs.contains(item) {
                    tabletWindow(item, in: size)
                        .zIndex(item == focusedWindow ? 10 : 1)
                        // 最小化/关闭/恢复过渡：向底部
                        // 任务栏方向收放+淡出，不瞬间
                        // 消失（减动效时 withAnimation
                        // 传 nil 自动瞬时）。
                        .transition(.scale(
                            scale: 0.92, anchor: .bottom)
                            .combined(with: .opacity))
                }
            }
        }
        .frame(width: size.width, height: size.height,
               alignment: .topLeading)
        // 平板底部图标条（27.8.30）：左「窗口」
        // Menu、中央四 tab 任务栏常驻、右封面
        // 钮。只占底条 overlay：旧全高 VStack+
        // Spacer 罩所有窗口之上，窗口顶栏触摸
        // 被透明容器层先吃（点不动嫌疑根治）。
        .overlay(alignment: .bottom) {
            HStack(alignment: .bottom, spacing: 16) {
                allWindowsMenu
                Spacer(minLength: 0)
                tabletTaskbar
                Spacer(minLength: 0)
                if !desktop.isHidden(.transport) {
                    UI2DockCoverButton(size: 56) {
                        showStudio = true
                    }
                    .modifier(ZoomSource(
                        namespace: zoomNamespace))
                }
            }
            .padding(.horizontal, DesignTokens.margin)
            .padding(.bottom, 16)
        }
    }

    /// 窗口菜单：按已打开/已最小化/未打开分区，
    /// 区头带计数、每项带状态后缀；导入保留。
    private var allWindowsMenu: some View {
        let opened = visibleTabs.filter {
            let state = windowState($0)
            return state == .focused || state == .open
                || state == .maximized
        }
        let minimized = visibleTabs.filter {
            windowState($0) == .minimized
        }
        let closed = visibleTabs.filter {
            windowState($0) == .closed
        }
        return Menu {
            menuSection("已打开", items: opened)
            menuSection("已最小化", items: minimized)
            menuSection("未打开", items: closed)
            Divider()
            Button("导入 MIDI") { onImportMidi() }
            Button("导入 .sf2 音色") {
                onImportSoundFont()
            }
            Button("导入同步包") { onImportSync() }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "square.grid.2x2")
                Text("窗口")
                    .font(.system(
                        size: 14, weight: .semibold))
                if !minimized.isEmpty {
                    // 最小化计数徽（数字胶囊非圆点）：
                    // 有窗藏起来时入口自己报数。
                    Text("\(minimized.count)")
                        .font(.system(
                            size: 12, weight: .bold))
                        .foregroundStyle(
                            DesignTokens.barSelectedInk)
                        .padding(.horizontal, 7)
                        .frame(height: 20)
                        .background(Capsule().fill(
                            DesignTokens
                                .duetOrangeIndicator))
                }
            }
            .foregroundStyle(DesignTokens.ink)
            .padding(.horizontal, 16)
            .frame(height: 48)
            .glassEffect(.regular, in: Capsule())
            .contentShape(Capsule())
        }
        .accessibilityLabel(minimized.isEmpty
            ? "窗口与导入"
            : "窗口与导入，\(minimized.count) 个窗口已最小化")
    }

    @ViewBuilder
    private func menuSection(
        _ title: String, items: [UI2Tab]
    ) -> some View {
        if !items.isEmpty {
            Section("\(title) · \(items.count)") {
                ForEach(items) { item in
                    Button {
                        openWindow(item)
                    } label: {
                        Label(
                            "\(item.accessibilityTitle) · "
                                + windowState(item).suffix,
                            systemImage: item.icon)
                    }
                }
            }
        }
    }

    /// 中央任务栏：四 tab 常驻（模块被设置隐藏
    /// 的不进栏，同窗口菜单 口径），状态不用
    /// 圆点——聚焦黑底、最小化橙短条+变淡、
    /// 全屏橙长条、已打开中长墨条、已关闭
    /// 最淡无条。点按恢复/聚焦（已聚焦再点
    /// 最小化），长按菜单还原/最小化/最大化/
    /// 关闭。
    private var tabletTaskbar: some View {
        HStack(spacing: 4) {
            ForEach(visibleTabs) { item in
                taskbarButton(item)
            }
        }
        .padding(8)
        // 玻璃底衬走 GlassPlatter 背景层
        // （allowsHitTesting 关），不把玻璃
        // 宿主层罩在按钮之上吃触摸（老坑）。
        .background { GlassPlatter(shape: Capsule()) }
    }

    private func taskbarButton(_ item: UI2Tab) -> some View {
        let state = windowState(item)
        let isFocused = state == .focused
            || (state == .maximized
                && focusedWindow == item)
        return Button {
            taskbarTap(item)
        } label: {
            VStack(spacing: 4) {
                Image(systemName: item.icon)
                    .font(.system(size: 20,
                                  weight: .semibold))
                // 状态条（非圆点）：长短+颜色编码
                Capsule()
                    .fill(taskbarBarColor(state,
                                          focused: isFocused))
                    .frame(width: taskbarBarWidth(state),
                           height: 3)
            }
            .foregroundStyle(isFocused
                ? DesignTokens.barSelectedInk
                : DesignTokens.ink)
            .frame(width: 52, height: 44)
            .background {
                if isFocused {
                    RoundedRectangle(cornerRadius: 16,
                                     style: .continuous)
                        .fill(DesignTokens.barSelectedFill)
                }
            }
            .opacity(taskbarOpacity(state))
            .contentShape(RoundedRectangle(
                cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(PressScaleButtonStyle())
        .contextMenu {
            Button {
                openWindow(item)
            } label: {
                Label(state == .closed ? "打开" : "还原",
                      systemImage: "macwindow")
            }
            .disabled(state == .focused)
            Button {
                minimizeWindow(item)
            } label: {
                Label("最小化", systemImage: "minus")
            }
            .disabled(state == .closed
                      || state == .minimized)
            Button {
                toggleMaximizeWindow(item)
            } label: {
                Label(state == .maximized
                      ? "还原大小" : "最大化",
                      systemImage: state == .maximized
                      ? "arrow.down.right.and.arrow.up.left"
                      : "arrow.up.left.and.arrow.down.right")
            }
            Button(role: .destructive) {
                closeWindow(item)
            } label: {
                Label("关闭", systemImage: "xmark")
            }
            .disabled(state == .closed)
        }
        .accessibilityLabel(
            "\(item.accessibilityTitle)，\(state.suffix)")
        .accessibilityHint("点按恢复或最小化，长按更多操作")
        .accessibilityAddTraits(isFocused ? .isSelected : [])
    }

    private func taskbarBarWidth(
        _ state: TabletWindowState) -> CGFloat {
        switch state {
        case .maximized: return 28
        case .focused: return 20
        case .open: return 16
        case .minimized: return 12
        case .closed: return 0
        }
    }

    private func taskbarBarColor(
        _ state: TabletWindowState,
        focused: Bool) -> Color {
        switch state {
        case .maximized, .minimized:
            return DesignTokens.duetOrangeIndicator
        case .focused:
            return DesignTokens.barSelectedInk
        case .open:
            return DesignTokens.inkSecondary
        case .closed:
            return .clear
        }
    }

    private func taskbarOpacity(
        _ state: TabletWindowState) -> Double {
        switch state {
        case .focused, .maximized: return 1
        case .open: return 0.85
        case .minimized: return 0.55
        case .closed: return 0.35
        }
    }

    private func tabletWindow(
        _ item: UI2Tab, in size: CGSize
    ) -> some View {
        let win = windowSize(item, in: size)
        let base: CGSize
        if maximizedWindows.contains(item) {
            // 最大化清 offset 后居中（底留任务栏）
            base = CGSize(
                width: (size.width - win.width) / 2,
                height: max(16, (size.height - 80
                                  - win.height) / 2))
        } else {
            base = windowOffsets[item]
                ?? defaultOffset(item, in: size)
        }
        return VStack(spacing: 0) {
            // 红绿灯命中 44×44、中心距 44 不重叠
            // （旧宽 28+间距 8，横向命中差 16）
            HStack(spacing: 0) {
                trafficButton(color: Color(hex: 0xFF5F57), label: "关闭窗口") {
                    closeWindow(item)
                }
                trafficButton(color: Color(hex: 0xFEBC2E), label: "最小化窗口") {
                    minimizeWindow(item)
                }
                trafficButton(color: Color(hex: 0x28C840), label: "最大化窗口") {
                    toggleMaximizeWindow(item)
                }
                // 拖动区只罩标题+空白，不罩红绿灯：
                // 按下直接拖（不用长按）、阈值 1pt
                // 跟手；红绿灯点按/双击最大化钮
                // 不被拖动手势抢。全局坐标算位移，
                // 窗口移动不反噬 translation 抖动。
                HStack(spacing: 0) {
                    Text(item.accessibilityTitle)
                        .scaledFont(size: 15, weight: .semibold, design: .serif, relativeTo: .body)
                        .foregroundStyle(DesignTokens.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity,
                       maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 1,
                                coordinateSpace: .global)
                        .onChanged { value in
                            if dragBases[item] == nil {
                                dragBases[item] = base
                            }
                            let start = dragBases[item]
                                ?? base
                            windowOffsets[item] = CGSize(
                                width: min(max(
                                    start.width
                                        + value.translation
                                            .width,
                                    -win.width + 96),
                                    size.width - 96),
                                height: min(max(
                                    start.height
                                        + value.translation
                                            .height,
                                    0),
                                    size.height - 96))
                            focusedWindow = item
                            var samples =
                                dragSamples[item] ?? []
                            samples.append(
                                (Date(), value.translation))
                            dragSamples[item] =
                                samples.filter {
                                    Date().timeIntervalSince(
                                        $0.0) < 0.1
                                }
                        }
                        .onEnded { _ in
                            dragBases[item] = nil
                            let samples =
                                dragSamples[item] ?? []
                            dragSamples[item] = nil
                            guard let first = samples.first,
                                  let last = samples.last,
                                  last.0 > first.0,
                                  let cur =
                                    windowOffsets[item]
                            else { return }
                            let dt = last.0
                                .timeIntervalSince(first.0)
                            let vx = (last.1.width
                                - first.1.width) / dt
                            let vy = (last.1.height
                                - first.1.height) / dt
                            var target = cur
                            if abs(cur.width) < 24 {
                                target.width = 0
                            }
                            if abs(cur.height) < 24 {
                                target.height = 0
                            }
                            target.width = min(max(
                                target.width,
                                -win.width + 96),
                                size.width - 96)
                            target.height = min(max(
                                target.height, 0),
                                size.height - 96)
                            let dist = max(hypot(
                                target.width - cur.width,
                                target.height - cur.height),
                                1)
                            let vNorm = min(max(
                                hypot(vx, vy) / dist,
                                -8), 8)
                            withAnimation(UI2Motion.resolve(
                                reduceMotion: reduceMotion,
                                .interpolatingSpring(
                                    stiffness: 380,
                                    damping: 35,
                                    initialVelocity:
                                        vNorm))) {
                                windowOffsets[item] = target
                            }
                            persistWindows()
                        })
            }
            .padding(.horizontal, 16)
            .frame(height: 48)
            page(for: item)
                .environment(\.ui2InTabletWindow, true)
                .frame(maxWidth: .infinity,
                       maxHeight: .infinity)
                .clipped()
        }
        .frame(width: win.width, height: win.height)
        .background(DesignTokens.panelOpaque)
        .clipShape(RoundedRectangle(
            cornerRadius: DesignTokens.cardRadius,
            style: .continuous))
        .overlay(RoundedRectangle(
            cornerRadius: DesignTokens.cardRadius,
            style: .continuous)
            .stroke(item == focusedWindow
                    ? DesignTokens.duetOrangeIndicator
                    : DesignTokens.glassStroke,
                    lineWidth: item == focusedWindow ? 1.5 : 0.5))
        .shadow(color: .black.opacity(0.18),
                radius: 18, y: 6)
        .offset(x: base.width, y: base.height)
        .onTapGesture {
            focusedWindow = item
            tab = item
            persistWindows()
        }
    }

    private func trafficButton(
        color: Color, label: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Circle().fill(color)
                .overlay(Circle().stroke(
                    DesignTokens.knobStroke.opacity(0.28),
                    lineWidth: 0.5))
                .frame(width: 14, height: 14)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    @ViewBuilder
    private func page(for item: UI2Tab) -> some View {
        switch item {
        case .explore: explore()
        case .workshop: workshop()
        case .searchSound: searchSound()
        case .control: control()
        }
    }

    /// 当前 tab 被模块隐藏时切到首个可见 tab。
    private func ensureVisibleTab() {
        guard let kind = tab.windowKind,
              desktop.isHidden(kind) else { return }
        tab = visibleTabs.first ?? .control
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
        .frame(width: size, height: size)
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
