import SwiftUI
import ExpressiveUI

/// 优雅动画开关（DesktopStore.config.elegantMotion）的
/// 统一闸门：关 = 所有 UI2 过渡/滑块/淡入瞬时完成，
/// 与系统「减弱动态」叠加（任一关即无动画）。
/// 设置页开关写 DesktopStore，本处为唯一读取口径，
/// 防各页各读一份读漏成假开关。
@MainActor
enum UI2Motion {
    static var elegantEnabled: Bool {
        DesktopStore.shared.config.elegantMotion
    }

    /// 解析动画：减弱动态或优雅动画关 → nil（瞬时）。
    static func resolve(reduceMotion: Bool,
                        _ animation: Animation) -> Animation? {
        (reduceMotion || !elegantEnabled) ? nil : animation
    }

    /// 全 App 统一曲线（一进到底同手感）：页面切换
    /// 弹簧带一点回弹，控件点按更利落，入场错峰
    /// 每级 50ms 封顶 8 级。各页禁止自创时长/曲线，
    /// 动画链才连贯（真机：动画太少且各走各的）。
    static let pageCurve = Animation.spring(
        response: 0.42, dampingFraction: 0.86)
    static let popCurve = Animation.spring(
        response: 0.34, dampingFraction: 0.80)
    /// 选中滑块液态滑动（27.8.21）：弹簧带过冲
    /// 回弹，旧 snappy 0.28 太利落真机看不出动。
    static let sliderCurve = Animation.spring(
        response: 0.42, dampingFraction: 0.68)
    /// 点按液态形变回弹：压扁后弹回带过冲。
    static let pressCurve = Animation.spring(
        response: 0.24, dampingFraction: 0.55)
    static func staggerDelay(_ index: Int) -> Double {
        Double(min(max(index, 0), 8)) * 0.05
    }
}

/// 液态点按形变（27.8.21）：按下横拉纵压
/// （x1.04/y0.92）像液滴受压，松开弹簧过冲
/// 弹回；旧等比缩 0.96 真机看不出动效。
/// 只变形不变命中（scaleEffect 不改布局帧）。
struct LiquidPressButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion)
    private var reduceMotion
    func makeBody(configuration: Configuration)
        -> some View {
        let pressed = configuration.isPressed
            && !reduceMotion
        return configuration.label
            .scaleEffect(x: pressed ? 1.04 : 1,
                         y: pressed ? 0.92 : 1)
            .animation(UI2Motion.resolve(
                reduceMotion: reduceMotion,
                UI2Motion.pressCurve),
                value: configuration.isPressed)
    }
}

/// 轻按压反馈：大卡/整行/封面砖用。PressScale 的
/// 0.92 对整行太跳、.plain 又完全无反馈（点没点上
/// 分不清）；此处 0.98 微缩+微淡，同闸门可打断，
/// 减弱动态/优雅动画关时瞬时且不缩放。
struct SubtlePressButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion)
    private var reduceMotion
    func makeBody(configuration: Configuration)
        -> some View {
        let pressed = configuration.isPressed
            && !reduceMotion
        return configuration.label
            .scaleEffect(pressed ? 0.98 : 1)
            .animation(UI2Motion.resolve(
                reduceMotion: reduceMotion,
                UI2Motion.pressCurve),
                value: configuration.isPressed)
    }
}

extension View {
    /// 触控区扩展（视觉不变）：先 padding 撑大命中面、
    /// contentShape 锁定、再负 padding 还原布局尺寸。
    /// 小胶囊/图标键靠此达 ≥44pt 命中高（HIG），
    /// 不靠放大视觉本体挤占相邻布局。扩张量须落在
    /// 祖先 bounds 内才吃得到命中，调用方按行高选。
    func expandedTouchTarget(horizontal: CGFloat = 0,
                             vertical: CGFloat = 0)
        -> some View {
        self
            .padding(.horizontal, horizontal)
            .padding(.vertical, vertical)
            .contentShape(Rectangle())
            .padding(.horizontal, -horizontal)
            .padding(.vertical, -vertical)
    }
}

/// iOS 26 原生 Liquid Glass 封装（强制 .glassEffect，
/// 禁止 ultraThinMaterial 糊弄 Dock/顶部胶囊）。
extension View {
    /// 玻璃面：glassEffect + 0.5pt 白 0.18 高光内描边
    @ViewBuilder
    func liquidGlassSurface<S: Shape>(in shape: S,
                                      interactive: Bool = false,
                                      clear: Bool = false)
        -> some View {
        if UI2ThemeStore.shared.isExpressive {
            // Expressive：Material 实底面代玻璃
            self
                .background(shape.fill(
                    DesignTokens.cardStrong))
                .overlay(shape.stroke(
                    DesignTokens.glassStroke,
                    lineWidth: 1)
                    .allowsHitTesting(false))
        } else {
        self
            .glassEffect(clear
                         ? (interactive
                            ? Glass.clear.interactive()
                            : Glass.clear)
                         : (interactive
                            ? Glass.regular.interactive()
                            : Glass.regular),
                         in: shape)
            .overlay(shape.stroke(
                LinearGradient(
                    colors: [DesignTokens.glassHighlight,
                             DesignTokens.glassHighlightLow,
                             DesignTokens.glassStroke],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing),
                lineWidth: 0.5)
                .allowsHitTesting(false))
            // 性能：玻璃面不再自带阴影（23 处实例滚动
            // 时逐块离屏阴影合成）；深度靠玻璃本体+
            // 高光描边，Dock 另有色雾垫底。
        }
    }

    /// 按钮液态玻璃单源（27.8.42）：tint 玻璃
    /// + interactive 按压折射 + 高光描边。
    /// 所有按钮面（Dock 段/封面钮/WhiteCircle/
    /// Capsule/Chip/MS/分段选中）统一走此口，
    /// 禁 GlassEffectContainer 罩按钮（吃触摸
    /// 定罪类），内容卡不玻璃不走此口。
    /// tint 为 nil = 无色 regular 玻璃；有 tint
    /// 先垫 tint 72% 保字对比、玻璃再 tint
    /// 同色折射，不再纯黑/纯白实底冒充。
    @ViewBuilder
    func liquidGlassButton<S: Shape>(
        in shape: S, tint: Color? = nil,
        interactive: Bool = true
    ) -> some View {
        if UI2ThemeStore.shared.isExpressive {
            // Expressive 按钮面单源：Material
            // 实底（tint 恒全色、primaryFill 即
            // 强调实底）+ outline 发丝，无玻璃
            // 折射；按压 ripple 由按钮样式层
            // expressiveStateLayer 承担。
            self
                .background(shape.fill(
                    tint ?? DesignTokens.cardStrong))
                .overlay(shape.stroke(
                    DesignTokens.glassStroke,
                    lineWidth: 1)
                    .allowsHitTesting(false))
        } else {
        self
            .background {
                if let tint {
                    shape.fill(tint.opacity(0.72))
                }
            }
            .glassEffect(
                interactive
                    ? (tint.map {
                        Glass.regular.tint($0)
                            .interactive()
                    } ?? Glass.regular.interactive())
                    : (tint.map {
                        Glass.regular.tint($0)
                    } ?? Glass.regular),
                in: shape)
            .overlay(shape.stroke(
                LinearGradient(
                    colors: [DesignTokens.glassHighlight,
                             DesignTokens.glassHighlightLow,
                             DesignTokens.glassStroke],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing),
                lineWidth: 0.5)
                .allowsHitTesting(false))
        }
    }

    /// 选中态滑块：tint 玻璃代纯黑实底
    /// （barSelectedFill 只作 tint 色源，
    /// 滑块本体半透折射、字仍 barSelectedInk）。
    func liquidSelectionSlider() -> some View {
        // 滑块是背景底衬不是按钮：非 interactive
        // 玻璃，不与段按钮抢触摸（选中段点不动
        // 嫌疑根治），且整层关命中只作视觉。
        self.background {
            Color.clear.liquidGlassButton(
                in: Capsule(),
                tint: DesignTokens.barSelectedFill,
                interactive: false)
                .allowsHitTesting(false)
        }
    }
}

/// 渐变模糊融底（全局共用）：封面/环境色在下半部
/// 先被大半径模糊成色雾，再以多停靠点渐变融进
/// melt / 画布，消灭硬切边。卡片内另叠一份封面
/// 本体做真模糊（见 UI2Explore.cardBottomShade），
/// 本组件负责无封面场景（工坊/中控/底布）的色雾层。
struct GradientBlurMelt: View {
    @Environment(\.colorScheme) private var meltScheme
    let melt: Color
    var glow: Color? = nil
    /// 渐变起始位置（0...1，越小融得越早）
    var start: Double = 0.40
    var strength: Double = 1
    /// 压在封面本体上（卡片融底）：融向深融色，
    /// 深浅同饱和。浅色融向奶油画布会整卡罩
    /// 约18%白纱洗白封面（27.8.38真机量化：
    /// 浅色饱和0.46-0.61 vs 深色0.62-0.78）。
    /// 非封面场景（底布/工坊）仍融向画布。
    var overCover: Bool = false
    /// 底端融色不透明度上限：卡片融底默认
    /// 0.96 全融；壁纸底布传 0.34 封顶，
    /// 否则下半壁纸被融色整片盖没、与上半
    /// 断成两截（27.8.54 真机截图）。
    var bottomOpacity: Double = 0.96

    var body: some View {
        // 浅色融向奶油纸，不压灰褐（kotiya 截图根源）
        let meltTarget = (meltScheme == .light
            && !overCover)
            ? DesignTokens.canvas : DesignTokens.themed(melt)
        let glowAlpha = (meltScheme == .light
            && !overCover) ? 0.10 : 0.32
        let meltFactor = (meltScheme == .light
            && !overCover) ? 0.5 : 1.0
        return ZStack {
            RadialGradient(
                colors: [
                    DesignTokens.themed(glow ?? melt)
                        .opacity(glowAlpha * strength),
                    meltTarget.opacity(0.18 * strength),
                    .clear,
                ],
                center: UnitPoint(x: 0.5, y: 1.05),
                startRadius: 10, endRadius: 420)
            // 性能：径向渐变本身已羽化到 clear，
            // 不再叠 blur(42)——每卡/每页一份大半径
            // 离屏模糊是滚动卡顿发热主因之一。
            // 多停靠点渐变：透明→半融→全融，无硬线
            // 浅色融底只半强：全强奶油白盖封面下半
            // 发白（27.8.37 真机），黑罩保白字对比
            LinearGradient(
                stops: [
                    .init(color: .clear, location: start),
                    .init(color: meltTarget
                        .opacity(bottomOpacity * 0.29
                                 * strength
                                 * meltFactor),
                          location: start + 0.22),
                    .init(color: meltTarget
                        .opacity(bottomOpacity * 0.71
                                 * strength
                                 * meltFactor),
                          location: start + 0.42),
                    .init(color: meltTarget
                        .opacity(bottomOpacity
                                 * strength
                                 * meltFactor),
                          location: 1),
                ],
                startPoint: .top, endPoint: .bottom)
        }
        .allowsHitTesting(false)
    }
}

/// 全局统一玻璃搜索框：与分段/筛选 pill 同
/// liquidGlassSurface 胶囊材质、同高（barHeight
/// 缩放）、同圆角、图标16/正文16/占位同档。
/// 旧搜索框画布色0.65实底冒充玻璃，与上方
/// 玻璃胶囊材质高度字色全另一套（27.8.38截图）。
struct GlassSearchField: View {
    @Binding var query: String
    var placeholder: String = "搜索曲目"
    var landscape: Bool = false
    var ink: Color = DesignTokens.ink
    var inkSecondary: Color = DesignTokens.inkSecondary
    var onFocusChange: ((Bool) -> Void)? = nil
    @FocusState private var focused: Bool
    @ObservedObject private var themeStore =
        UI2ThemeStore.shared
    var body: some View {
        if themeStore.isExpressive {
            ExpressiveSearchBar(
                text: $query,
                placeholder: LocalizedStringKey(
                    placeholder))
                .focused($focused)
                .onChange(of: focused) { _, v in
                    onFocusChange?(v)
                }
        } else {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(inkSecondary)
            TextField(placeholder, text: $query,
                      prompt: Text(placeholder)
                          .foregroundStyle(inkSecondary))
                .scaledFont(size: 16, relativeTo: .body)
                .foregroundStyle(ink)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .focused($focused)
                .onSubmit { focused = false }
                .onChange(of: focused) { _, v in
                    onFocusChange?(v)
                }
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(inkSecondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressScaleButtonStyle())
                .accessibilityLabel("清除搜索")
            }
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity,
               minHeight: DesignTokens.scaled(
                   DesignTokens.barHeight,
                   landscape: landscape))
        .liquidGlassSurface(in: Capsule(),
                            interactive: true)
        }
    }
}

/// 滚动边缘渐变模糊（全局，内嵌小滚动区用）：
/// 只叠材质模糊色雾（ultraThinMaterial 被渐变 mask
/// 羽化，真模糊其下内容）+ 画布色渐变，绝不 mask
/// 内容本体——旧版 mask 把内容淡成透明露出深色底布，
/// 在滚动框直边处切出一条直角黑带（工坊真机实证）。
/// 主页面顶/底栏改走原生 safeAreaBar +
/// scrollEdgeEffectStyle(.soft)（见各页），本组件只
/// 留给日志/歌词/横滑 chip 等无栏内嵌滚动区。
/// overlay 不拦触摸，内容仍可点。
struct ScrollEdgeGradientBlur: ViewModifier {
    var axis: Axis = .vertical
    var top: CGFloat = 54
    var bottom: CGFloat = 72
    var leading: CGFloat = 24
    var trailing: CGFloat = 24

    func body(content: Content) -> some View {
        content
            // 原生渐变模糊边缘（iOS 26 scroll edge
            // effect soft）：内容滑入边缘时系统逐级
            // 模糊淡出，与工具栏下效果同源。
            .scrollEdgeEffectStyle(
                .soft,
                for: axis == .vertical
                    ? [.top, .bottom] : [.leading, .trailing])
            .overlay { fogOverlay }
    }

    // MARK: 模糊色雾 overlay

    @ViewBuilder
    private var fogOverlay: some View {
        if axis == .vertical {
            VStack(spacing: 0) {
                fogStrip(length: top, fromStart: true)
                Spacer(minLength: 0)
                fogStrip(length: bottom, fromStart: false)
            }
            .allowsHitTesting(false)
        } else {
            HStack(spacing: 0) {
                fogStrip(length: leading, fromStart: true)
                Spacer(minLength: 0)
                fogStrip(length: trailing, fromStart: false)
            }
            .allowsHitTesting(false)
        }
    }

    /// 单边色雾：材质真模糊 + 画布色渐变，均被同向
    /// 渐变 mask 羽化到透明，与 mask 淡出同相位。
    private func fogStrip(length: CGFloat,
                          fromStart: Bool) -> some View {
        let start: UnitPoint = axis == .vertical
            ? (fromStart ? .top : .bottom)
            : (fromStart ? .leading : .trailing)
        let end: UnitPoint = axis == .vertical
            ? (fromStart ? .bottom : .top)
            : (fromStart ? .trailing : .leading)
        // 性能：真模糊交给原生 scrollEdgeEffectStyle
        // (.soft)（上方已挂），此处只叠画布色渐变；
        // 旧版再叠 ultraThinMaterial = 双重模糊，
        // 全 App 27 处滚动区每处一份材质离屏采样。
        return LinearGradient(
            stops: [
                .init(color: DesignTokens.canvas
                    .opacity(0.28), location: 0),
                .init(color: DesignTokens.canvas
                    .opacity(0.12), location: 0.5),
                .init(color: DesignTokens.canvas
                    .opacity(0.03), location: 0.82),
                .init(color: .clear, location: 1),
            ],
            startPoint: start, endPoint: end)
        .frame(width: axis == .horizontal ? length : nil,
               height: axis == .vertical ? length : nil)
        .frame(maxWidth: axis == .vertical ? .infinity : nil,
               maxHeight: axis == .horizontal ? .infinity : nil)
    }
}

extension View {
    /// 全局滚动边缘渐变模糊：竖向滚动区上下淡出，
    /// 横向传 axis: .horizontal 左右淡出。
    func scrollEdgeGradientBlur(axis: Axis = .vertical,
                                top: CGFloat = 54,
                                bottom: CGFloat = 72,
                                leading: CGFloat = 24,
                                trailing: CGFloat = 24)
        -> some View {
        modifier(ScrollEdgeGradientBlur(
            axis: axis, top: top, bottom: bottom,
            leading: leading, trailing: trailing))
    }
}

/// 栏下渐变模糊色雾（Dock/悬浮栏专用）：材质真模糊
/// + 画布色渐变，靠栏一侧最浓、向内容侧多停靠点
/// 羽化到透明。垫在玻璃 Dock 背后，内容滑进 Dock
/// 区域先化成色雾，不再在 Dock 缝隙里锐利透出乱字；
/// 玻璃本体仍透出模糊后的环境色（2ONE 图二）。
/// 不拦触摸。
struct GradientBlurScrim: View {
    enum Edge { case top, bottom }
    var edge: Edge = .bottom
    var height: CGFloat = 160
    /// 0...1 整体强度
    var strength: Double = 1
    /// 平台段占比（从栏边算）：栏区内保持
    /// 近全强，越过栏底边才羽化。旧梯度从
    /// 物理边线性衰减，最浓处全落在状态栏/
    /// 栏后空区，到栏底边已淡完，内容在胶囊
    /// 下锐利透出=没雾（27.8.54 build154
    /// 真机：白方式条整条锐利压顶栏下）。
    var plateau: Double = 0.58

    var body: some View {
        let start: UnitPoint = edge == .bottom ? .bottom : .top
        let end: UnitPoint = edge == .bottom ? .top : .bottom
        let p = min(max(plateau, 0.1), 0.85)
        let feather = 1 - p
        // 材质真模糊层+渐变蒙版（栏区平台全糊、
        // 栏外羽化到透明），画布色渐变同相位
        // 衬底防锐利透字；单源一层不叠加，
        // 不重蹈 27.8.37 三层洗白。羽化段多
        // 停靠点收尾到 0，雾边无硬线。
        ZStack {
            Rectangle()
                .fill(.ultraThinMaterial)
                .mask(LinearGradient(
                    stops: [
                        .init(color: .black.opacity(
                            0.94 * strength), location: 0),
                        .init(color: .black.opacity(
                            0.90 * strength),
                            location: p * 0.55),
                        .init(color: .black.opacity(
                            0.78 * strength),
                            location: p),
                        .init(color: .black.opacity(
                            0.34 * strength),
                            location: p + feather * 0.38),
                        .init(color: .black.opacity(
                            0.10 * strength),
                            location: p + feather * 0.72),
                        .init(color: .clear, location: 1),
                    ],
                    startPoint: start, endPoint: end))
            LinearGradient(
                stops: [
                    .init(color: DesignTokens.canvas
                        .opacity(0.66 * strength),
                        location: 0),
                    .init(color: DesignTokens.canvas
                        .opacity(0.60 * strength),
                        location: p * 0.55),
                    .init(color: DesignTokens.canvas
                        .opacity(0.50 * strength),
                        location: p),
                    .init(color: DesignTokens.canvas
                        .opacity(0.20 * strength),
                        location: p + feather * 0.38),
                    .init(color: DesignTokens.canvas
                        .opacity(0.05 * strength),
                        location: p + feather * 0.72),
                    .init(color: .clear, location: 1),
                ],
                startPoint: start, endPoint: end)
        }
        .frame(height: height)
        .frame(maxWidth: .infinity)
        .allowsHitTesting(false)
    }
}

/// 渐变模糊弹出过渡的形变：透明 + 大半径模糊 +
/// 微缩放 + 下沉，identity 全清。页面切换/卡片展开/
/// 面板弹出统一走此形变，不再硬切/纯淡入。
struct GradientBlurShape: ViewModifier {
    var opacity: Double
    var blur: CGFloat
    var scale: CGFloat
    var yOffset: CGFloat
    var xOffset: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .opacity(opacity)
            .blur(radius: blur)
            .scaleEffect(scale)
            .offset(x: xOffset, y: yOffset)
    }
}

extension AnyTransition {
    /// 渐变模糊弹出：进场由模糊色雾凝聚成形
    /// （透明/模糊18/缩0.97/下沉14 → 清晰），
    /// 退场反向化开。配合 withAnimation 或
    /// .animation(value:) 使用；动画开关由调用方
    /// 经 UI2Motion.resolve 闸门（关 = 瞬时）。
    static var gradientBlurPop: AnyTransition {
        .asymmetric(
            insertion: .modifier(
                active: GradientBlurShape(
                    opacity: 0, blur: 8, scale: 0.97,
                    yOffset: 14),
                identity: GradientBlurShape(
                    opacity: 1, blur: 0, scale: 1, yOffset: 0)),
            removal: .modifier(
                active: GradientBlurShape(
                    opacity: 0, blur: 8, scale: 0.98,
                    yOffset: 8),
                identity: GradientBlurShape(
                    opacity: 1, blur: 0, scale: 1, yOffset: 0)))
    }

    /// 方向性渐变模糊滑入：进场从前进方向一侧
    /// 凝聚滑入、退场向反侧化开，空间连续性
    /// （单曲→歌单→专辑、tab 左右、歌单详情进出
    /// 都按序向滑，不再原地淡入淡出）。
    static func gradientBlurSlide(forward: Bool)
        -> AnyTransition {
        let enter: CGFloat = forward ? 36 : -36
        return .asymmetric(
            insertion: .modifier(
                active: GradientBlurShape(
                    opacity: 0, blur: 8, scale: 0.98,
                    yOffset: 6, xOffset: enter),
                identity: GradientBlurShape(
                    opacity: 1, blur: 0, scale: 1,
                    yOffset: 0, xOffset: 0)),
            removal: .modifier(
                active: GradientBlurShape(
                    opacity: 0, blur: 8, scale: 0.98,
                    yOffset: 6, xOffset: -enter),
                identity: GradientBlurShape(
                    opacity: 1, blur: 0, scale: 1,
                    yOffset: 0, xOffset: 0)))
    }
}

/// 入场错峰：按 index 延迟凝聚升起（透明/微模糊/
/// 下沉 → 清晰），顶栏→内容→转盘→Dock 一条链
/// 依次进场。优雅动画关/减弱动态时瞬时呈现。
struct UI2StaggerAppear: ViewModifier {
    var index: Int
    /// 首入标识：同 key 只播一次（2026-12-25
    /// 安全区统一：入场上浮只首入播，切 tab
    /// 销毁重建页面不再重播上浮/模糊）。
    var key: String = ""
    @State private var shown = false
    @Environment(\.accessibilityReduceMotion)
    private var reduceMotion
    /// 已播 key 集（进程内；冷启重置即首入）。
    @MainActor private static var playedKeys:
        Set<String> = []

    private var playKey: String {
        key.isEmpty ? "stagger-\(index)" : key
    }

    func body(content: Content) -> some View {
        // 已播 key 重建（切 tab 销毁重建）或动效关
        // 时首帧即呈现：旧版 shown 初值恒 false，
        // onAppear 才翻 true，重建闪一帧透明/模糊，
        // 与「只首入播」口径相悖。首入时 playedKeys
        // 尚无此 key（onAppear 内才写入且同事务
        // 翻 shown），入场动画不受影响。
        let instant = reduceMotion
            || !UI2Motion.elegantEnabled
        let visible = shown || instant
            || Self.playedKeys.contains(playKey)
        return content
            .opacity(visible ? 1 : 0)
            .blur(radius: visible ? 0 : 6)
            .offset(y: visible ? 0 : 18)
            .onAppear {
                if Self.playedKeys.contains(playKey) {
                    shown = true
                    return
                }
                Self.playedKeys.insert(playKey)
                withAnimation(UI2Motion.resolve(
                    reduceMotion: reduceMotion,
                    UI2Motion.pageCurve)?
                    .delay(UI2Motion.staggerDelay(index))) {
                    shown = true
                }
            }
    }
}

/// 卡片滚动变换实现体：减弱动态/优雅动画关时
/// 恒等变换（旧版无条件缩放下沉，绕过动画总闸）。
struct UI2CardScrollTransition: ViewModifier {
    @Environment(\.accessibilityReduceMotion)
    private var reduceMotion

    func body(content: Content) -> some View {
        let motion = UI2Motion.elegantEnabled
            && !reduceMotion
        content.scrollTransition(
            .animated, axis: .vertical) { view, phase in
            view
                .opacity(motion
                         ? 1 - abs(phase.value) * 0.18 : 1)
                .scaleEffect(motion
                             ? 1 - abs(phase.value) * 0.05 : 1)
                .offset(y: motion
                        ? abs(phase.value) * 22 : 0)
        }
    }
}

extension View {
    /// 入场错峰（见 UI2StaggerAppear），index 越大越晚。
    func ui2StaggerAppear(_ index: Int,
                          key: String = "") -> some View {
        modifier(UI2StaggerAppear(index: index, key: key))
    }

    /// 卡片滚动连续变换：滑入视口时由下沉/缩小/
/// 半透明连续长到原位，滑出反向——滚动本身
    /// 即动画，不靠逐卡状态（无重渲染、无离屏模糊，
    /// 变换/透明度 GPU 直走不卡滚动）。
    func ui2CardScrollTransition() -> some View {
        modifier(UI2CardScrollTransition())
    }
}

/// sheet/fullScreenCover 内容渐变模糊入场：系统负责
/// 升起动画，本修饰符让内容本体由模糊色雾凝聚
/// （透明/模糊16/缩0.98/下沉16 → 清晰），与系统
/// 升起叠加成渐变模糊弹出。优雅动画关/减弱动态
/// 时瞬时呈现。
struct GradientBlurAppear: ViewModifier {
    @State private var shown = false
    @Environment(\.accessibilityReduceMotion)
    private var reduceMotion

    func body(content: Content) -> some View {
        // 动效关时首帧即呈现，不闪一帧透明等
        // onAppear 翻 shown（同 UI2StaggerAppear）。
        let visible = shown || reduceMotion
            || !UI2Motion.elegantEnabled
        return content
            .opacity(visible ? 1 : 0)
            .blur(radius: visible ? 0 : 8)
            .scaleEffect(visible ? 1 : 0.98)
            .offset(y: visible ? 0 : 16)
            .onAppear {
                withAnimation(UI2Motion.resolve(
                    reduceMotion: reduceMotion,
                    .easeOut(duration: 0.38))) {
                    shown = true
                }
            }
    }
}

extension View {
    /// sheet/全屏内容渐变模糊入场（见 GradientBlurAppear）。
    func gradientBlurAppear() -> some View {
        modifier(GradientBlurAppear())
    }
}

/// 主操作实心圆键（深白底黑图标/浅黑底白图标），强调操作统一此样式。
struct WhiteCircleButton: View {
    let systemImage: String
    var size: CGFloat = 56
    /// 加载态：转圈与图标同槽互斥，永不叠显。
    /// 旧版调用方在钮外 overlay 转圈、图标仍显，
    /// 同色叠在暂停符上成重影。默认关，其余
    /// 调用方（对勾/导出）零变化。
    var isLoading: Bool = false
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion)
    private var reduceMotion

    var body: some View {
        Button(action: action) {
            ZStack {
                // 符号 replace 过渡全钮只此一份、只挂
                // Image 本体（同曲库行口径）。调用方
                // 禁再在钮外叠 contentTransition/
                // animation：双份 replace 叠跑，
                // 新旧符号同屏残留成重影，且外层以
                // isPlaying 为键、内层以图标名为键，
                // 加载态翻图标时两键不同步更易卡住。
                Image(systemName: systemImage)
                    .contentTransition(
                        .symbolEffect(.replace))
                    .animation(UI2Motion.resolve(
                        reduceMotion: reduceMotion,
                        .snappy(duration: 0.25)),
                        value: systemImage)
                    .font(.system(
                        size: max(size, 44) * 0.38,
                        weight: .bold))
                    .foregroundStyle(
                        DesignTokens.primaryInk)
                    .opacity(isLoading ? 0 : 1)
                if isLoading {
                    AdaptiveProgressView()
                        .controlSize(.large)
                        .tint(DesignTokens.primaryInk)
                }
            }
            .animation(UI2Motion.resolve(
                reduceMotion: reduceMotion,
                .snappy(duration: 0.25)),
                value: isLoading)
            // 命中下限 44：调用方传小 size 也不缩水
            .frame(width: max(size, 44),
                   height: max(size, 44))
            .liquidGlassButton(in: Circle(),
                               tint: DesignTokens.primaryFill)
            .contentShape(Circle())
        }
        .buttonStyle(PressScaleButtonStyle())
    }
}

/// 主操作实心胶囊（深白底黑字/浅黑底白字），如引导页「开始使用」。
struct WhiteCapsuleButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .scaledFont(size: 17, weight: .bold, relativeTo: .headline)
                .foregroundStyle(DesignTokens.primaryInk)
                .frame(maxWidth: .infinity,
                       minHeight: DesignTokens
                           .capsulePrimaryHeight)
                .liquidGlassButton(in: Capsule(),
                                   tint: DesignTokens.primaryFill)
                .contentShape(Capsule())
        }
        .buttonStyle(PressScaleButtonStyle())
    }
}

/// Bento 玻璃胶囊卡：图标左上、粗体文案左下。
struct BentoGlassTile: View {
    let icon: String
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 0) {
                Image(systemName: icon)
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(DesignTokens.ink)
                Spacer(minLength: 12)
                Text(title)
                    .scaledFont(size: 17, weight: .bold, relativeTo: .headline)
                    .foregroundStyle(DesignTokens.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .padding(18)
            .frame(maxWidth: .infinity, maxHeight: .infinity,
                   alignment: .leading)
            .background {
                // 浅暖实卡/深暖黑实卡，不吃环境融底
                // （旧融底浅色成灰褐渐变，kotiya 截图）。
                RoundedRectangle(
                    cornerRadius: DesignTokens.cardRadius,
                    style: .continuous)
                    .fill(DesignTokens.warmCard)
            }
            .liquidGlassSurface(
                in: RoundedRectangle(
                    cornerRadius: DesignTokens.cardRadius,
                    style: .continuous),
                interactive: true)
            .contentShape(RoundedRectangle(
                cornerRadius: DesignTokens.cardRadius,
                style: .continuous))
        }
        .buttonStyle(PressScaleButtonStyle())
    }
}

/// 双段玻璃切换胶囊（工坊流水线/导出记录、搜索/音色）。
struct GlassSegmented<T: Hashable>: View {
    let options: [(value: T, title: String)]
    @Binding var selection: T
    @ObservedObject private var themeStore =
        UI2ThemeStore.shared
    @Namespace private var ns
    @Environment(\.accessibilityReduceMotion)
    private var reduceMotion

    var body: some View {
        // 空选项不留死胶囊；单选项禁用点按（点了无变化）
        if options.isEmpty {
            EmptyView()
        } else if themeStore.isExpressive {
            ExpressiveConnectedButtonGroup(
                selection: $selection,
                options: options.map {
                    .init(value: $0.value,
                          label: LocalizedStringKey(
                              $0.title))
                })
                .expressiveMinimumInteractiveSize(0)
        } else {
        HStack(spacing: 2) {
            ForEach(options, id: \.value) { option in
                Button {
                    // 动画单源：下方 .animation(value:
                    // selection) 统一驱动滑块，点按与
                    // 程序改选（隐藏模块自动切段等）
                    // 同曲线；旧版只有点按包
                    // withAnimation，程序改选滑块硬跳。
                    selection = option.value
                } label: {
                    // 标签单行不换行：被挤时整段固定宽，
                    // 让外层标题截断，不竖排两字
                    Text(option.title)
                        .scaledFont(size: 14, weight: .semibold, relativeTo: .body)
                        .foregroundStyle(
                            selection == option.value
                            ? DesignTokens.barSelectedInk
                            : DesignTokens.ink)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .fixedSize(horizontal: true,
                                   vertical: false)
                        .padding(.horizontal, 16)
                        .frame(minHeight: DesignTokens
                               .capsuleSecondaryHeight - 8)
                        .background {
                            if selection == option.value {
                                Color.clear
                                    .liquidSelectionSlider()
                                    .matchedGeometryEffect(
                                        id: "glassSegment", in: ns)
                            }
                            // 未选中段不画底：外层玻璃轨
                            // 已是胶囊，每段再套玻璃胶囊
                            // 成胶囊套胶囊（真机截图）。
                            // 只选中滑块一层。
                        }
                        .contentShape(Capsule())
                        // 视觉 36 高（44-8），命中扩到 44
                        .expandedTouchTarget(vertical: 4)
                }
                .buttonStyle(LiquidPressButtonStyle())
                .disabled(options.count < 2)
                .accessibilityAddTraits(
                    selection == option.value
                        ? .isSelected : [])
            }
        }
        // 27.8.51 kotiya 真机：顶部胶囊没了，
        // 全页分段恢复外层玻璃轨（段36+内距8
        // =次级胶囊高44），选中滑块在轨内。
        .padding(4)
        .background { GlassPlatter(shape: Capsule()) }
        .animation(UI2Motion.resolve(
                       reduceMotion: reduceMotion,
                       UI2Motion.sliderCurve),
                   value: selection)
        }
    }
}


// MARK: - 原生顶栏控件（27.8.15 拆自研层）
//
// 真机定罪：GlassEffectContainer 罩整排 plain
// Button，容器玻璃宿主层压内容之上——触摸被吃
// （顶/底同死、无震动）+ 实心滑块被折射成波浪
// （截图鬼样子）。GlassPlatter/GlassSegmentedBar/
// GlassCircleLabel 整套删除，顶栏改系统原生
// segmented Picker + 原生玻璃圆钮面，不再有
// 自研底衬/滑块/容器。静息反光弱于自研底衬是
// 原生控件的已知代价，换触摸与形状正确。

/// 顶栏分段（27.8.19 与曲库单曲胶囊对齐）：
/// 旧系统 segmented Picker 框高56但控件本体
/// 只有小一号（真机搜索/工坊胶囊比圆钮矮一截，
/// 一大一小）。改用曲库同款 GlassSegmentedBar：
/// 胶囊高=圆钮径=barHeight 56（横×0.85），
/// 段字17（横15），选中黑滑块同源。
struct FloatingTopSegmented<T: Hashable>: View {
    let options: [(value: T, title: String)]
    @Binding var selection: T
    var segmentWidth: CGFloat = 66
    var fontSize: CGFloat = 17
    var landscape: Bool = false
    @State private var reselectTick = 0

    var body: some View {
        GlassSegmentedBar(
            options: options.map {
                .init(value: $0.value, title: $0.title)
            },
            selection: $selection,
            height: DesignTokens.scaled(
                DesignTokens.barHeight,
                landscape: landscape),
            segmentWidth: DesignTokens.scaled(
                segmentWidth, landscape: landscape),
            fontSize: landscape ? 15 : 17,
            onReselect: { reselectTick += 1 })
        .sensoryFeedback(.selection, trigger: selection)
        .sensoryFeedback(.selection, trigger: reselectTick)
    }
}

/// 原生玻璃圆钮面：系统 glassEffect 圆 + 图标，
/// Button/Menu 共用；filled 为实心反色（完成钮）。
struct NativeCircleLabel: View {
    let systemImage: String
    var diameter: CGFloat = 48
    var iconSize: CGFloat = 17
    var filled: Bool = false
    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: iconSize,
                          weight: .semibold))
            .foregroundStyle(filled
                ? DesignTokens.primaryInk
                : DesignTokens.ink)
            .frame(width: diameter, height: diameter)
            .liquidGlassButton(
                in: Circle(),
                tint: filled
                    ? DesignTokens.primaryFill : nil)
            .contentShape(Circle())
            // 工具栏命中恒≥44：横屏视觉径40时
            // 扩命中不扩视觉（27.8.38）
            .expandedTouchTarget(
                horizontal: max(0, (44 - diameter) / 2),
                vertical: max(0, (44 - diameter) / 2))
    }
}

/// 首页顶栏圆钮面：48 原生玻璃圆（横屏 ×0.85）。
struct FloatingTopCircleLabel: View {
    let systemImage: String
    var landscape: Bool = false
    var filled: Bool = false

    var body: some View {
        NativeCircleLabel(
            systemImage: systemImage,
            diameter: DesignTokens.scaled(
                DesignTokens.barHeight,
                landscape: landscape),
            iconSize: landscape ? 17 : 20,
            filled: filled)
    }
}

/// 顶栏中间纯标题文字：无分段页（设置/全屏）
/// 标题只是标题，无胶囊底、无玻璃面、不吃触摸，
/// 真居中；胶囊只留给真分段/真按钮
/// （27.8.4 真机：设置两字套 56 高胶囊成高椭圆假按钮）。
struct FloatingTopTitle: View {
    let title: String
    var landscape: Bool = false

    var body: some View {
        Text(title)
            .scaledFont(size: landscape ? 15 : 17,
                        weight: .semibold,
                        relativeTo: .body)
            .foregroundStyle(DesignTokens.ink)
            .lineLimit(1)
            .accessibilityAddTraits(.isHeader)
            .allowsHitTesting(false)
    }
}

// MARK: - 更换封面入口（E 线封面选择组件接入点）

/// 更换封面目标：单曲 / 歌单 / 专辑分开，
/// 入口不藏——单曲长按与 ··· 菜单、专辑卡
/// 长按、歌单卡与歌单详情长按、搜索行长按
/// 均有「更换封面」；播放页封面长按入口由
/// CoverArtView 自带菜单保留。
enum UI2CoverEntryTarget: Identifiable {
    case track(id: String, title: String)
    case playlist(id: String, title: String)
    /// 专辑卡即单曲大卡，id 为该曲 id，
    /// target 仍按专辑区分（E 线决定落点）。
    case album(id: String, title: String)

    var id: String {
        switch self {
        case .track(let id, _): return "track:\(id)"
        case .playlist(let id, _): return "playlist:\(id)"
        case .album(let id, _): return "album:\(id)"
        }
    }

    /// E 线实际 API：CoverTarget.track(fingerprint:)/
    /// playlist(id:)/album(key:) + CoverPickerView。
    /// 单曲 id 必须是内容指纹（入口处后台用
    /// MidiCoverArtEngine.coverFingerprint 解析，
    /// 整文件 SHA256 不许主线程同步算），
    /// 否则选择与 CoverArtView 显示对不上。
    var pickerTarget: CoverTarget {
        switch self {
        case .track(let id, _):
            return .track(fingerprint: id)
        case .playlist(let id, _):
            return .playlist(id: id)
        case .album(let id, _):
            return .album(key: id)
        }
    }

    var pickerTitle: String {
        switch self {
        case .track(_, let title),
             .playlist(_, let title),
             .album(_, let title):
            return title
        }
    }
}

extension View {
    /// 更换封面选择器 sheet：保存后关 sheet 并
    /// 回调入口侧刷新（封面 revision/色板缓存），
    /// 使单曲/列表/大卡/搜索/歌单/专辑代表
    /// 封面同批生效；播放页/Dock 靠 CoverArtView
    /// 观察 E 线封面 store 生效。
    func ui2CoverPicker(
        target: Binding<UI2CoverEntryTarget?>,
        onSaved: @escaping () -> Void) -> some View {
        sheet(item: target) { entry in
            CoverPickerView(
                target: entry.pickerTarget,
                title: entry.pickerTitle,
                onChange: { _ in onSaved() })
        }
    }
}

// MARK: - 悬浮栏玻璃底衬（27.8.12 原样回归（27.8.16），仅拆 GlassEffectContainer 罩按钮层）
//
// 根因定性（真机多轮）：UISegmentedControl 静息态
// 本来就是深灰平色轨道（内容层控件，玻璃只在
// 按压拖动时短暂成透镜），指望它静息有液态
// 玻璃反光永远等不到；UIButton glass 在纯黑
// 画布上没内容可折射只剩暗色。正确结构：
// 玻璃做浮动底衬（platter），控件坐在玻璃上。
// 铁律：底衬是兄弟层非祖先层，non-interactive
// + allowsHitTesting(false) 关死，永远不进命中
// 链；interactive 只给控件本体；每钮显式
// contentShape 与视觉形状一致。禁 clear 玻璃
// （不自适应明暗、纯黑下近全透明）。

/// 玻璃底衬：tint 身体 + regular 玻璃折射 +
/// 边缘高光渐变描边 + 柔和投影。只长相不命中。
struct GlassPlatter<S: Shape>: View {
    let shape: S
    @ObservedObject private var themeStore =
        UI2ThemeStore.shared
    var body: some View {
        if themeStore.isExpressive {
            shape
                .fill(DesignTokens.cardStrong)
                .overlay(shape.stroke(
                    DesignTokens.glassStroke,
                    lineWidth: 1))
                .shadow(color: DesignTokens.shadow,
                        radius: 12, x: 0, y: 4)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        } else {
        shape
            .fill(DesignTokens.barGlassTint)
            .glassEffect(.regular, in: shape)
            .overlay(shape.stroke(
                LinearGradient(
                    colors: [DesignTokens.glassHighlight,
                             DesignTokens.glassHighlightLow,
                             DesignTokens.glassStroke],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing),
                lineWidth: 0.5))
            .shadow(color: DesignTokens.shadow,
                    radius: 12, x: 0, y: 4)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

/// 玻璃栏分段：胶囊玻璃底衬 + plain Button 段 +
/// 选中滑块液态滑动。文字段（顶栏）与图标段
/// （底栏）共用；点已选中段走 onReselect
/// （震动反馈不缺席）。段高撑满胶囊，命中面
/// = 整段矩形，不靠字形。
struct GlassSegmentedBar<T: Hashable>: View {
    struct Option {
        let value: T
        let title: String?
        let systemImage: String?
        let label: String
        init(value: T, title: String) {
            self.value = value
            self.title = title
            self.systemImage = nil
            self.label = title
        }
        init(value: T, systemImage: String,
             label: String) {
            self.value = value
            self.title = nil
            self.systemImage = systemImage
            self.label = label
        }
    }
    let options: [Option]
    @Binding var selection: T
    var height: CGFloat = 48
    /// 单段宽；nil = 等分撑满（底栏图标段）
    var segmentWidth: CGFloat? = nil
    var fontSize: CGFloat = 17
    var iconSize: CGFloat = 20
    var onReselect: (() -> Void)? = nil
    var solidSelection = false
    /// 外层玻璃轨：全页顶栏/曲库/Dock 恒显
    /// （27.8.51 kotiya 真机要求恢复，撤轨后
    /// 顶部只剩选中黑块、未选中段裸字）。
    var showsTrack = true
    @ObservedObject private var themeStore =
        UI2ThemeStore.shared
    @Namespace private var ns
    @Environment(\.accessibilityReduceMotion)
    private var reduceMotion

    var body: some View {
        if themeStore.isExpressive {
            expressiveBar
        } else {
        // 27.8.18 底衬走 background 跟随内容宽：
        // 旧 ZStack 里 Capsule().fill 贪宽撑满提议
        // 宽度，胶囊钻到左右圆钮底下重叠挤压
        // （402pt 真机：内容216却画成约250）。
        HStack(spacing: 2) {
            ForEach(options, id: \.value) { option in
                segmentButton(option)
            }
        }
        .padding(showsTrack ? 4 : 0)
        .background {
            if showsTrack {
                GlassPlatter(shape: Capsule())
            }
        }
        .frame(height: height)
        .animation(UI2Motion.resolve(
            reduceMotion: reduceMotion,
            UI2Motion.sliderCurve), value: selection)
        }
    }

    /// Expressive 分段栏：无重选走官方
    /// Connected 组；有重选（Dock 震动/
    /// 播放面板收起）走 expressiveButton
    /// toggle 段自组行，点已选段仍回调。
    @ViewBuilder
    private var expressiveBar: some View {
        let size: ExpressiveToggleButtonStyle.Size =
            height >= 52 ? .medium : .small
        if onReselect == nil {
            ExpressiveConnectedButtonGroup(
                selection: $selection,
                size: size,
                options: options.map { option in
                    .init(
                        value: option.value,
                        label: LocalizedStringKey(
                            option.label),
                        systemImage: option.systemImage,
                        showsLabel:
                            option.title != nil)
                })
                .expressiveMinimumInteractiveSize(0)
                .frame(
                    width: segmentWidth.map {
                        $0 * CGFloat(options.count)
                    },
                    height: height)
        } else {
            HStack(spacing: 2) {
                ForEach(options, id: \.value) {
                    option in
                    Toggle(isOn: Binding(
                        get: {
                            selection == option.value
                        },
                        set: { isOn in
                            if isOn {
                                selection = option.value
                            } else {
                                onReselect?()
                            }
                        })) {
                        Group {
                            if let title = option.title {
                                Text(title)
                                    .lineLimit(1)
                                    .minimumScaleFactor(
                                        0.75)
                            } else if let image =
                                        option.systemImage {
                                Image(systemName: image)
                            }
                        }
                        .frame(width: segmentWidth)
                        .frame(maxWidth:
                            segmentWidth == nil
                                ? .infinity : nil)
                    }
                    .toggleStyle(.expressiveButton(
                        .filled, size: size))
                    .accessibilityLabel(option.label)
                }
            }
            .expressiveMinimumInteractiveSize(0)
            .frame(height: height)
        }
    }

    private func segmentButton(_ option: Option)
        -> some View {
        let selected = selection == option.value
        return Button {
            if selected {
                onReselect?()
            } else {
                selection = option.value
            }
        } label: {
            Group {
                if let title = option.title {
                    Text(title)
                        .scaledFont(
                            size: fontSize,
                            weight: selected
                                ? .bold : .semibold,
                            relativeTo: .body)
                        .lineLimit(1)
                        // 窄窗段宽被压时先缩字不截断
                        .minimumScaleFactor(0.75)
                        .allowsTightening(true)
                } else if let image = option.systemImage {
                    Image(systemName: image)
                        .font(.system(
                            size: iconSize,
                            weight: .semibold))
                }
            }
            .foregroundStyle(selected
                ? DesignTokens.barSelectedInk
                : DesignTokens.ink)
            .frame(width: segmentWidth,
                   height: showsTrack ? height - 8
                                      : height)
            .frame(maxWidth: segmentWidth == nil
                   ? .infinity : nil)
            .background {
                if selected && solidSelection {
                    Capsule()
                        .fill(DesignTokens.barSelectedFill)
                        .matchedGeometryEffect(
                            id: "glassSegmentSlider",
                            in: ns)
                } else if selected {
                    // 选中 tint 玻璃滑块单源
                    Color.clear
                        .liquidSelectionSlider()
                        .matchedGeometryEffect(
                            id: "glassSegmentSlider",
                            in: ns)
                }
                // 未选中段透明：外层 GlassPlatter
                // 玻璃轨 + 选中滑块已两层，段再
                // 套玻璃胶囊即套娃（单曲/歌单/
                // 专辑真机截图）。
            }
            .contentShape(Capsule())
            // 横屏 height 48 时段命中仅 40 高，
            // 扩到 44（扩张落在外层 padding 4 内，
            // 不溢出胶囊、不罩容器）；竖屏 56 时为 0
            .expandedTouchTarget(
                vertical: max(0, (44 - (height - 8)) / 2))
        }
        .buttonStyle(LiquidPressButtonStyle())
        .accessibilityLabel(option.label)
        .accessibilityAddTraits(
            selected ? .isSelected : [])
    }
}

/// 玻璃圆钮面：玻璃底衬圆 + 图标，Button/Menu
/// 共用同一张脸。命中面整圆（contentShape），
/// 不靠图标字形。
struct GlassCircleLabel: View {
    let systemImage: String
    var diameter: CGFloat = 48
    var iconSize: CGFloat = 17
    var filled: Bool = false
    var body: some View {
        ZStack {
            Color.clear
                .liquidGlassButton(
                    in: Circle(),
                    tint: filled
                        ? DesignTokens.barSelectedFill
                        : DesignTokens.barGlassTint)
                .allowsHitTesting(false)
            Image(systemName: systemImage)
                .font(.system(size: iconSize,
                              weight: .semibold))
                .foregroundStyle(filled
                    ? DesignTokens.barSelectedInk
                    : DesignTokens.ink)
                .allowsHitTesting(false)
        }
        .frame(width: diameter, height: diameter)
        .contentShape(Circle())
        // 工具栏命中恒≥44（同 NativeCircleLabel）
        .expandedTouchTarget(
            horizontal: max(0, (44 - diameter) / 2),
            vertical: max(0, (44 - diameter) / 2))
    }
}

