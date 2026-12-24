import SwiftUI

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
    static func staggerDelay(_ index: Int) -> Double {
        Double(min(max(index, 0), 8)) * 0.05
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
    func liquidGlassSurface<S: Shape>(in shape: S,
                                      interactive: Bool = false,
                                      clear: Bool = false)
        -> some View {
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

    /// 选中态液态高光滑块（半透明折射感，非死白实心）
    func liquidSelectionSlider() -> some View {
        self.background {
            Capsule()
                .fill(LinearGradient(
                    colors: [DesignTokens.selectionTop,
                             DesignTokens.selectionBottom],
                    startPoint: .top, endPoint: .bottom))
                .overlay(Capsule().stroke(
                    LinearGradient(
                        colors: [DesignTokens.glassHighlight,
                                 DesignTokens.glassHighlightLow],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing),
                    lineWidth: 0.8))
        }
    }
}

/// 渐变模糊融底（全局共用）：封面/环境色在下半部
/// 先被大半径模糊成色雾，再以多停靠点渐变融进
/// melt / 画布，消灭硬切边。卡片内另叠一份封面
/// 本体做真模糊（见 UI2Explore.cardBottomShade），
/// 本组件负责无封面场景（工坊/中控/底布）的色雾层。
struct GradientBlurMelt: View {
    let melt: Color
    var glow: Color? = nil
    /// 渐变起始位置（0...1，越小融得越早）
    var start: Double = 0.40
    var strength: Double = 1

    var body: some View {
        ZStack {
            // 色雾：底部大半径模糊光团，边缘天然羽化
            RadialGradient(
                colors: [
                    DesignTokens.themed(glow ?? melt)
                        .opacity(0.55 * strength),
                    DesignTokens.themed(melt)
                        .opacity(0.30 * strength),
                    .clear,
                ],
                center: UnitPoint(x: 0.5, y: 1.05),
                startRadius: 10, endRadius: 420)
            // 性能：径向渐变本身已羽化到 clear，
            // 不再叠 blur(42)——每卡/每页一份大半径
            // 离屏模糊是滚动卡顿发热主因之一。
            // 多停靠点渐变：透明→半融→全融，无硬线
            LinearGradient(
                stops: [
                    .init(color: .clear, location: start),
                    .init(color: DesignTokens.themed(melt)
                        .opacity(0.28 * strength),
                          location: start + 0.22),
                    .init(color: DesignTokens.themed(melt)
                        .opacity(0.68 * strength),
                          location: start + 0.42),
                    .init(color: DesignTokens.themed(melt)
                        .opacity(0.96 * strength),
                          location: 1),
                ],
                startPoint: .top, endPoint: .bottom)
        }
        .allowsHitTesting(false)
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
                    .opacity(0.42), location: 0),
                .init(color: DesignTokens.canvas
                    .opacity(0.18), location: 0.5),
                .init(color: DesignTokens.canvas
                    .opacity(0.05), location: 0.82),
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

    var body: some View {
        let start: UnitPoint = edge == .bottom ? .bottom : .top
        let end: UnitPoint = edge == .bottom ? .top : .bottom
        // 性能：不再叠 ultraThinMaterial 全宽材质层
        // （Dock 玻璃本体已真模糊其下内容）；只留
        // 画布色多停靠点渐变把内容化开，浓度补足。
        LinearGradient(
            stops: [
                .init(color: DesignTokens.canvas
                    .opacity(0.78 * strength), location: 0),
                .init(color: DesignTokens.canvas
                    .opacity(0.42 * strength), location: 0.36),
                .init(color: DesignTokens.canvas
                    .opacity(0.12 * strength), location: 0.66),
                .init(color: .clear, location: 1),
            ],
            startPoint: start, endPoint: end)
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
    @State private var shown = false
    @Environment(\.accessibilityReduceMotion)
    private var reduceMotion

    func body(content: Content) -> some View {
        content
            .opacity(shown ? 1 : 0)
            .blur(radius: shown ? 0 : 6)
            .offset(y: shown ? 0 : 18)
            .onAppear {
                withAnimation(UI2Motion.resolve(
                    reduceMotion: reduceMotion,
                    UI2Motion.pageCurve)?
                    .delay(UI2Motion.staggerDelay(index))) {
                    shown = true
                }
            }
    }
}

extension View {
    /// 入场错峰（见 UI2StaggerAppear），index 越大越晚。
    func ui2StaggerAppear(_ index: Int) -> some View {
        modifier(UI2StaggerAppear(index: index))
    }

    /// 卡片滚动连续变换：滑入视口时由下沉/缩小/
/// 半透明连续长到原位，滑出反向——滚动本身
    /// 即动画，不靠逐卡状态（无重渲染、无离屏模糊，
    /// 变换/透明度 GPU 直走不卡滚动）。
    func ui2CardScrollTransition() -> some View {
        scrollTransition(.animated, axis: .vertical) {
            content, phase in
            content
                .opacity(1 - abs(phase.value) * 0.45)
                .scaleEffect(1 - abs(phase.value) * 0.05)
                .offset(y: abs(phase.value) * 22)
        }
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
        content
            .opacity(shown ? 1 : 0)
            .blur(radius: shown ? 0 : 8)
            .scaleEffect(shown ? 1 : 0.98)
            .offset(y: shown ? 0 : 16)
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
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion)
    private var reduceMotion

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .contentTransition(.symbolEffect(.replace))
                .animation(UI2Motion.resolve(
                    reduceMotion: reduceMotion,
                    .snappy(duration: 0.25)),
                    value: systemImage)
                .font(.system(size: max(size, 44) * 0.38,
                              weight: .bold))
                .foregroundStyle(DesignTokens.primaryInk)
                // 命中下限 44：调用方传小 size 也不缩水
                .frame(width: max(size, 44),
                       height: max(size, 44))
                .background(Circle().fill(DesignTokens.primaryFill))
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
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(DesignTokens.primaryInk)
                .frame(maxWidth: .infinity, minHeight: 56)
                .background(Capsule().fill(DesignTokens.primaryFill))
                .contentShape(Capsule())
        }
        .buttonStyle(PressScaleButtonStyle())
    }
}

/// Bento 玻璃胶囊卡：图标左上、粗体文案左下。
struct BentoGlassTile: View {
    @ObservedObject private var ambient = UI2AmbientStore.shared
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
                    .font(DesignTokens.headingFont(17))
                    .foregroundStyle(DesignTokens.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .padding(18)
            .frame(maxWidth: .infinity, maxHeight: .infinity,
                   alignment: .leading)
            .background {
                // 中控卡吃全局环境色：底部渐变模糊融底
                GradientBlurMelt(
                    melt: ambient.effectivePalette
                        .cardBottomMeltColor,
                    glow: ambient.effectivePalette
                        .ambientGlowColor,
                    start: 0.30, strength: 0.55)
                    .clipShape(RoundedRectangle(
                        cornerRadius: DesignTokens.cardRadius,
                        style: .continuous))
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
    @Namespace private var ns
    @Environment(\.accessibilityReduceMotion)
    private var reduceMotion

    var body: some View {
        // 空选项不留死胶囊；单选项禁用点按（点了无变化）
        if options.isEmpty {
            EmptyView()
        } else {
        HStack(spacing: 2) {
            ForEach(options, id: \.value) { option in
                Button {
                    withAnimation(UI2Motion.resolve(
                        reduceMotion: reduceMotion,
                        .snappy(duration: 0.25))) {
                        selection = option.value
                    }
                } label: {
                    // 标签单行不换行：被挤时整段固定宽，
                    // 让外层标题截断，不竖排两字
                    Text(option.title)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(DesignTokens.ink)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .fixedSize(horizontal: true,
                                   vertical: false)
                        .padding(.horizontal, 16)
                        .frame(minHeight: 38)
                        .background {
                            if selection == option.value {
                                Color.clear
                                    .liquidSelectionSlider()
                                    .matchedGeometryEffect(
                                        id: "glassSegment", in: ns)
                            }
                        }
                        .contentShape(Capsule())
                        // 视觉 38 高，命中扩到 44
                        .expandedTouchTarget(vertical: 3)
                }
                .buttonStyle(PressScaleButtonStyle())
                .disabled(options.count < 2)
                .accessibilityAddTraits(
                    selection == option.value
                        ? .isSelected : [])
            }
        }
        .padding(4)
        .liquidGlassSurface(in: Capsule(), interactive: true)
        }
    }
}
