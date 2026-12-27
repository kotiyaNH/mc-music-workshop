import SwiftUI
import UIKit

// MARK: - UI2 外壳（全重写路3-甲）
//
// 规范：双态画布（深纯黑 OLED #000000 / 浅近白 #F2F3F5，
// DesignTokens.canvas 动态色）、底栏纯图标无文字。
// 27.8.11 底栏原生化（kotiya 真机反馈整栏无反馈/
// 点开无功能，要求底下也用原生）：左导入三点与
// 右封面命中层为原生 UIButton、中四 tab 为原生
// UISegmentedControl，与顶栏 27.8.6 同口径，玻璃/
// 命中/按压/选中全系统行为；不再用
// GlassEffectContainer + interactive glassEffect
// 包 SwiftUI Button（interactive 玻璃自带触摸
// 交互层，整栏三件全被它罩住是整栏失效嫌疑，
// 且功能层不再挂入场变换）。环境光两态都在：
// 浅色强度降至 45%，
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

/// 三段悬浮 Dock（27.8.11 全原生，与顶栏
/// 27.8.6 同口径）：左 48 原生玻璃圆钮三点
/// （导入 MIDI / .sf2 / 同步包，confirmationDialog
/// 系统呈现）；中 56 高原生 UISegmentedControl
/// 纯图标段，选中态/滑动全系统呈现；右 48 圆形
/// 封面 + 2pt 进度环（视觉不拦触摸）+ 原生
/// UIButton 命中层，点击开播放页。每钮原生
/// 按压反馈 + 点按震动（含点已选中 tab）。
/// 每个按钮均接线：导入走回调、tab 走绑定、
/// 封面走 onOpenStudio，无死按钮。
struct UI2Dock: View {
    @Binding var tab: UI2Tab
    let onImportMidi: () -> Void
    let onImportSoundFont: () -> Void
    let onImportSync: () -> Void
    let onOpenStudio: () -> Void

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

    /// 底栏点按震动：命中即震（含点已选中 tab，
    /// 见 DockSegmentedControl.touchesEnded 补震），
    /// 真机一测分清「没点中」还是「点了没切」。
    /// 与顶栏 topBarHaptic 同档（.light）。
    private func dockHaptic() {
        UIImpactFeedbackGenerator(style: .light)
            .impactOccurred()
    }

    var body: some View {
        // 无 GlassEffectContainer / interactive
        // glass 包裹：三件全原生控件，命中与玻璃
        // 质感由系统控件本体提供（同顶栏）。
        HStack(alignment: .bottom,
               spacing: isLandscape ? 10 : 12) {
            importMenuButton
            tabCapsule
            if !desktop.isHidden(.transport) {
                UI2DockCoverButton(size: roundSize) {
                    dockHaptic()
                    onOpenStudio()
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
        // 原生玻璃 UIButton（同顶栏
        // NativeGlassCircleButton 口径），热区
        // point(inside:) 扩到 ≥56×56（横屏视觉
        // 41 也保底，真机反馈左下三点有点不动），
        // 视觉圆径 roundSize 不变、布局不让位。
        // 原生 confirmationDialog 替代 Menu：Menu
        // 消失动画与 DocumentPicker 呈现竞态，
        // 真机菜单项点不动/选择器被吞（截图
        // 实证）；dialog 关闭后回调呈现，三导入
        // + 取消一项不少。
        NativeDockGlassButton(
            systemImage: "ellipsis",
            label: "导入：MIDI、音色、同步包",
            iconSize: iconSize,
            visualSize: roundSize) {
            dockHaptic()
            showImportDialog = true
        }
        .frame(width: roundSize, height: roundSize)
        .confirmationDialog("导入", isPresented: $showImportDialog,
                            titleVisibility: .visible) {
            Button("导入 MIDI") { onImportMidi() }
            Button("导入 .sf2 音色") { onImportSoundFont() }
            Button("导入同步包") { onImportSync() }
            Button("取消", role: .cancel) {}
        }
    }

    // MARK: 中：四图标原生分段

    private var tabCapsule: some View {
        // 原生 UISegmentedControl 图标段：隐藏
        // 模块动态增删段（visibleTabs 变化即
        // 重建段），选中态系统呈现，切换震动
        // 在回调、点已选中段震动在 onReselect
        // （valueChanged 不为重选触发）。
        // 旧 sensoryFeedback(.selection) 撤掉，
        // 防与回调震动叠成双震；程序化切 tab
        // （隐藏模块 ensureVisibleTab）不震。
        NativeDockSegmented(
            tabs: visibleTabs,
            selectedIndex: visibleTabs.firstIndex(
                of: tab) ?? 0,
            iconSize: iconSize,
            capsuleHeight: capsuleHeight,
            onSelect: { index in
                guard visibleTabs.indices
                    .contains(index) else { return }
                dockHaptic()
                tab = visibleTabs[index]
            },
            onReselect: { dockHaptic() })
        .frame(maxWidth: .infinity)
        .frame(height: capsuleHeight)
    }
}

// MARK: - Dock 右圆钮（封面 + 进度环）

/// 右 48 圆钮：currentTrack ?? 曲库首曲封面
/// （未播放显首曲，不退音符）；曲库全空才显音符占位。
/// 外圈 2pt 进度环 = position / duration。
/// 独立叶子订阅 engine，position 高频发布只重绘本钮。
/// 27.8.11 原生化：封面/进度环/准备指示只作
/// 视觉（allowsHitTesting 关死，不拦触摸），
/// 命中层为原生 UIButton（热区 ≥56×56，
/// 按压高亮 + 整钮缩放反馈），点开播放页。
struct UI2DockCoverButton: View {
    /// 总径（竖屏 48 / 横屏 ×0.85，由 Dock 传入）
    var size: CGFloat = DesignTokens.dockRoundSize
    let action: () -> Void

    @EnvironmentObject private var engine: CorePlayer
    @EnvironmentObject private var library: CoreLibrary
    @Environment(\.accessibilityReduceMotion)
    private var reduceMotion
    /// 原生命中层按压态（touchDown/up/cancel
    /// 回调驱动）：整钮缩放作按压反馈，
    /// 替代旧 PressScaleButtonStyle。
    @State private var pressed = false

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
                        .fill(.black.opacity(0.38)))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            // 原生命中层盖在视觉之上：无障碍标签
            // 挂 UIButton 本体（accessibilityText
            // 口径不变），视觉层不进无障碍树抢焦点
            // 靠命中层标签朗读。
            NativeDockCoverHitButton(
                label: accessibilityText,
                visualSize: size,
                action: action,
                onPressChanged: { isPressed in
                    withAnimation(UI2Motion.resolve(
                        reduceMotion: reduceMotion,
                        .easeOut(duration: 0.15))) {
                        pressed = isPressed
                    }
                })
            .frame(width: size, height: size)
        }
        .frame(width: size, height: size)
        .scaleEffect(pressed ? 0.92 : 1)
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
                .frame(width: size, height: size)
                .background(Circle()
                    .fill(DesignTokens.ink.opacity(0.08)))
                .overlay(Circle().stroke(
                    DesignTokens.glassStroke,
                    lineWidth: DesignTokens.glassStrokeWidth))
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

// MARK: - 底栏原生组件桥接（27.8.11）

/// 扩大命中区按钮基类：视觉 bounds 不变，
/// point(inside:) 把命中扩到至少 56×56
/// （竖屏视觉 48 扩 4/边、横屏 41 扩 7.5/边）。
/// 扩张量小于 Dock 间距（竖 12 / 横 10），
/// 不与相邻分段控件重叠抢触摸；布局尺寸
/// 不让位（旧 expandedTouchTarget 的原生
/// 等价，命中判定走 UIKit 本体）。
private class DockExpandedHitButton: UIButton {
    var minimumHitSize: CGFloat = 56

    override func point(
        inside point: CGPoint,
        with event: UIEvent?) -> Bool {
        let dx = max(0, (minimumHitSize
            - bounds.width) / 2)
        let dy = max(0, (minimumHitSize
            - bounds.height) / 2)
        return bounds.insetBy(dx: -dx, dy: -dy)
            .contains(point)
    }
}

/// 左导入三点：原生玻璃 UIButton（与顶栏
/// NativeGlassCircleButton 同口径：系统玻璃
/// configuration + capsule 圆角），命中/
/// 按压全系统行为。sizeThatFits 把提案尺寸
/// 真交给控件（同顶栏分段撑高教训：不实现
/// 时控件按固有尺寸居中、frame 只是透明框）。
private struct NativeDockGlassButton: UIViewRepresentable {
    let systemImage: String
    let label: String
    let iconSize: CGFloat
    let visualSize: CGFloat
    let action: () -> Void

    func sizeThatFits(
        _ proposal: ProposedViewSize,
        uiView: DockExpandedHitButton,
        context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? visualSize,
               height: proposal.height ?? visualSize)
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(action: action)
    }

    func makeUIView(
        context: Context) -> DockExpandedHitButton {
        let button = DockExpandedHitButton(type: .system)
        button.addTarget(
            context.coordinator,
            action: #selector(Coordinator.tapped),
            for: .touchUpInside)
        return button
    }

    func updateUIView(_ button: DockExpandedHitButton,
                      context: Context) {
        context.coordinator.action = action
        var config = UIButton.Configuration.glass()
        config.cornerStyle = .capsule
        let symbol = UIImage.SymbolConfiguration(
            pointSize: iconSize,
            weight: .semibold)
        config.image = UIImage(
            systemName: systemImage,
            withConfiguration: symbol)
        button.configuration = config
        button.accessibilityLabel = label
    }

    final class Coordinator: NSObject {
        var action: () -> Void
        init(action: @escaping () -> Void) {
            self.action = action
        }
        @objc func tapped() { action() }
    }
}

/// 中四 tab 原生分段控件本体：补两件系统
/// 不给的事——点已选中段的反馈回调（系统
/// 不发 valueChanged）、图标段无障碍标签
/// （段子视图数量与段数对得上才贴，对不上
/// 宁可不贴，不乱贴装饰子视图）。
private final class DockSegmentedControl:
    UISegmentedControl {
    var segmentLabels: [String] = [] {
        didSet { setNeedsLayout() }
    }
    var onReselect: (() -> Void)?
    private var selectedAtTouchDown =
        UISegmentedControl.noSegment

    override func touchesBegan(
        _ touches: Set<UITouch>,
        with event: UIEvent?) {
        selectedAtTouchDown = selectedSegmentIndex
        super.touchesBegan(touches, with: event)
    }

    override func touchesEnded(
        _ touches: Set<UITouch>,
        with event: UIEvent?) {
        super.touchesEnded(touches, with: event)
        // 切换成功时 valueChanged 已震动回调；
        // 选中未变（点已选中段，或按下拖回
        // 原段松手）在此补震，手指在控件外
        // 松开不震。两路互斥不双震。
        guard let touch = touches.first else { return }
        let point = touch.location(in: self)
        if bounds.contains(point),
           selectedSegmentIndex == selectedAtTouchDown {
            onReselect?()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let segments = subviews
            .filter { $0 is UIControl }
            .sorted { $0.frame.minX < $1.frame.minX }
        guard segments.count == numberOfSegments,
              segmentLabels.count == numberOfSegments
        else { return }
        for (segment, label) in zip(segments,
                                    segmentLabels) {
            segment.accessibilityLabel = label
        }
    }
}

/// 中四 tab：原生 UISegmentedControl 图标段
/// 桥接，玻璃质感/命中/选中动画全系统负责，
/// SwiftUI 只同步段集与选中下标。隐藏模块
/// 增删段：tabs 或图标尺寸（横竖屏）变化
/// 才重建段，平时 update 只同步选中下标，
/// 不打断系统选中动画。下标外部变化仅同步
/// 不回调（防状态回写环，同顶栏口径）。
private struct NativeDockSegmented: UIViewRepresentable {
    let tabs: [UI2Tab]
    let selectedIndex: Int
    let iconSize: CGFloat
    let capsuleHeight: CGFloat
    let onSelect: (Int) -> Void
    let onReselect: () -> Void

    /// 关键：返回提案宽高真撑满胶囊位
    /// （宽 = Dock 中段剩余宽、高 = 主胶囊
    /// 档 56/横 48），不实现时控件只按固有
    /// 高约 32 居中绘制（顶栏 27.8.7 实证）。
    func sizeThatFits(
        _ proposal: ProposedViewSize,
        uiView: DockSegmentedControl,
        context: Context) -> CGSize? {
        CGSize(
            width: proposal.width
                ?? uiView.intrinsicContentSize.width,
            height: proposal.height ?? capsuleHeight)
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(onSelect: onSelect)
    }

    func makeUIView(
        context: Context) -> DockSegmentedControl {
        let control = DockSegmentedControl(
            items: tabs.map { segmentImage($0) })
        control.selectedSegmentIndex = selectedIndex
        control.apportionsSegmentWidthsByContent = false
        // 图标恒 ink 口径（.label 双态自适应），
        // 不吃根 tint 强调色；选中滑块系统呈现。
        control.tintColor = .label
        control.segmentLabels = tabs.map(
            \.accessibilityTitle)
        control.onReselect = onReselect
        context.coordinator.tabs = tabs
        context.coordinator.iconSize = iconSize
        control.addTarget(
            context.coordinator,
            action: #selector(
                Coordinator.valueChanged(_:)),
            for: .valueChanged)
        return control
    }

    func updateUIView(_ control: DockSegmentedControl,
                      context: Context) {
        context.coordinator.onSelect = onSelect
        control.onReselect = onReselect
        if context.coordinator.tabs != tabs
            || context.coordinator.iconSize != iconSize {
            context.coordinator.tabs = tabs
            context.coordinator.iconSize = iconSize
            control.removeAllSegments()
            for (index, item) in tabs.enumerated() {
                control.insertSegment(
                    with: segmentImage(item),
                    at: index,
                    animated: false)
            }
            control.segmentLabels = tabs.map(
                \.accessibilityTitle)
        }
        if control.selectedSegmentIndex != selectedIndex {
            control.selectedSegmentIndex = selectedIndex
        }
    }

    private func segmentImage(_ item: UI2Tab) -> UIImage {
        let symbol = UIImage.SymbolConfiguration(
            pointSize: iconSize,
            weight: .semibold)
        return UIImage(systemName: item.icon,
                       withConfiguration: symbol)
            ?? UIImage()
    }

    final class Coordinator: NSObject {
        var tabs: [UI2Tab] = []
        var iconSize: CGFloat = 0
        var onSelect: (Int) -> Void
        init(onSelect: @escaping (Int) -> Void) {
            self.onSelect = onSelect
        }
        @objc func valueChanged(
            _ sender: UISegmentedControl) {
            onSelect(sender.selectedSegmentIndex)
        }
    }
}

/// 右封面原生命中层：透明 UIButton 盖在
/// 封面+进度环视觉之上（视觉不拦触摸），
/// 热区 ≥56×56。按压反馈双路：configuration
/// 高亮底（isHighlighted 系统状态驱动）+
/// onPressChanged 驱动 SwiftUI 整钮缩放；
/// 松手/滑出/取消都复位按压态防卡死，
/// touchUpInside 先复位再执行 action
/// （开播放页前缩放已回原位）。
private struct NativeDockCoverHitButton:
    UIViewRepresentable {
    let label: String
    let visualSize: CGFloat
    let action: () -> Void
    let onPressChanged: (Bool) -> Void

    func sizeThatFits(
        _ proposal: ProposedViewSize,
        uiView: DockExpandedHitButton,
        context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? visualSize,
               height: proposal.height ?? visualSize)
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(action: action,
                    onPressChanged: onPressChanged)
    }

    func makeUIView(
        context: Context) -> DockExpandedHitButton {
        let button = DockExpandedHitButton(type: .system)
        var config = UIButton.Configuration.plain()
        config.cornerStyle = .capsule
        config.background.backgroundColor = .clear
        button.configuration = config
        button.configurationUpdateHandler = { btn in
            var updated = btn.configuration
                ?? UIButton.Configuration.plain()
            updated.background.backgroundColor =
                btn.isHighlighted
                ? UIColor.white.withAlphaComponent(0.18)
                : .clear
            btn.configuration = updated
        }
        button.addTarget(
            context.coordinator,
            action: #selector(Coordinator.pressedDown),
            for: .touchDown)
        button.addTarget(
            context.coordinator,
            action: #selector(Coordinator.tapped),
            for: .touchUpInside)
        button.addTarget(
            context.coordinator,
            action: #selector(Coordinator.pressEnded),
            for: [.touchUpOutside, .touchCancel])
        return button
    }

    func updateUIView(_ button: DockExpandedHitButton,
                      context: Context) {
        context.coordinator.action = action
        context.coordinator.onPressChanged =
            onPressChanged
        button.accessibilityLabel = label
    }

    final class Coordinator: NSObject {
        var action: () -> Void
        var onPressChanged: (Bool) -> Void
        init(action: @escaping () -> Void,
             onPressChanged: @escaping (Bool) -> Void) {
            self.action = action
            self.onPressChanged = onPressChanged
        }
        @objc func pressedDown() {
            onPressChanged(true)
        }
        @objc func tapped() {
            onPressChanged(false)
            action()
        }
        @objc func pressEnded() {
            onPressChanged(false)
        }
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
        // 功能层不挂入场变换（27.8.11 撤
        // ui2StaggerAppear）：入场 offset/blur/
        // opacity 与原生控件命中同层叠加是
        // 整栏无反馈嫌疑之一，Dock 首帧即
        // 原位可点。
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
