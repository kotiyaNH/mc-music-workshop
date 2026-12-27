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
    /// 空间景深模态升起/回弹：底部弹簧升起带一点
    /// 回弹，与页面切换同手感家族、略沉。
    static let modalCurve = Animation.spring(
        response: 0.38, dampingFraction: 0.86)
    /// 景深模态退出：阻尼更高，滑出不回弹过冲。
    static let modalDismissCurve = Animation.spring(
        response: 0.38, dampingFraction: 0.92)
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
                    lineWidth: 0.5))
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
                        .opacity(0.32 * strength),
                    DesignTokens.themed(melt)
                        .opacity(0.18 * strength),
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
                // 27.8.17 防压字：栏体区(0~0.45)近实，
                // 滚动标题从浮栏下过不再叠读
                .init(color: DesignTokens.canvas
                    .opacity(0.96 * strength), location: 0),
                .init(color: DesignTokens.canvas
                    .opacity(0.88 * strength), location: 0.45),
                .init(color: DesignTokens.canvas
                    .opacity(0.35 * strength), location: 0.75),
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

// MARK: - 空间景深模态卡

/// 空间景深模态参数（单一口径，勿在调用方另写一份）：
/// 背景内容同步缩到 0.92 + 黑压暗 34% + 圆角，
/// 前景卡底部弹簧升起；下拽/左边缘右滑 1:1 跟手，
/// 背景随拖拽进度恢复，侧滑时背景 0.3x 视差。
enum UI2DepthModal {
    /// 模态全开时背景缩放
    static let backgroundScale: CGFloat = 0.92
    /// 模态全开时背景压暗（黑 overlay 不透明度）
    static let dimOpacity: Double = 0.34
    /// 左边缘侧滑起手区宽（pt）：仅此区内右滑关闭，
    /// 区外横滑/滚动全归前景内容自身，不抢占。
    static let edgeWidth: CGFloat = 24
    /// 侧滑视差系数：背景位移速率 = 前景的 0.3x
    static let parallaxFactor: CGFloat = 0.3
    /// 方向判定锁定距离（pt）：位移过此值按主导轴
    /// 锁定下拽/侧滑，锁定后不串轴。
    static let axisLockDistance: CGFloat = 10
}

/// 空间景深模态容器：替代 fullScreenCover。
///
/// 几何：容器留在系统安全区内（背景页布局零变化），
/// 用 GeometryReader 的 safeAreaInsets 推全屏尺寸。
/// 前景真全屏贴四边（顶/底/左右零露边），卡内以
/// safeAreaInset 把顶部/左右安全区原样还给前景内容
/// （灵动岛/横屏岛侧避让与全屏时一致；
/// 底部不还，前景贴物理底边）。静止时顶圆角/描边/
/// 阴影全收为零，不留卡片边线；升起/下拽/侧滑时
/// 随 depth 恢复，景深只在过渡与拖拽揭示时显现。
/// 键盘安全区未忽略，键盘升起前景内容仍被顶起。
///
/// 联动：背景缩放/压暗/圆角/视差全是 cardOffset 的
/// 纯函数（depth = 1 - max(x/宽, y/高)），弹簧升起、
/// 1:1 拖拽、回弹、退出共用同一派生，天然同步，
/// 无第二份动画状态。视差位移 = 0.3·dx·(1-dx/宽)：
/// 起手速率恰 0.3x、两端（dx=0 与 dx=宽）归零，
/// 与静止/关闭后背景位置连续不跳变。
///
/// 手势：整卡下拽走普通 .gesture（子视图的滚动/
/// 滑杆/分屏拖拽优先，父手势只吃空白区纵向拖）；
/// 左边缘 24pt 透明条单独吃手势、方向判定二选一
/// （右滑主导=侧滑关闭，下拽主导=下拽关闭），
/// 与整卡手势靠子级优先不双触发。锁定瞬间记下
/// lockTranslation 并扣除，卡片无跳变、速率 1:1
/// （恒定滞后一个锁定距离）。松手过距离阈值或
/// 预测落点过阈值（快甩）关闭，否则弹簧回弹。
///
/// 无障碍/动效：模态开时背景禁触摸 + accessibility
/// Hidden、卡片 .isModal + escape 动作关闭；优雅动画
/// 关或减弱动态时升起/退出/回弹全瞬时（拖拽跟手是
/// 直接操纵，仍 1:1，不受动效开关影响）。
struct UI2DepthModalContainer<Background: View,
                             Foreground: View>: View {
    @Binding var isPresented: Bool
    private let background: () -> Background
    private let foreground: () -> Foreground

    @Environment(\.accessibilityReduceMotion)
    private var reduceMotion
    /// 观察优雅动画开关：resolve 读同一口径，
    /// 开关变化即重渲染（防假开关）。
    @ObservedObject private var desktop = DesktopStore.shared

    private enum Axis { case undecided, vertical, horizontal }
    private enum Phase {
        case idle, presenting, presented, dismissing
    }

    @State private var mounted = false
    @State private var phase: Phase = .idle
    /// 卡片位移：升起 (0,高)→0，下拽 y>0，侧滑 x>0，
    /// 退出滑到 (0,高) 或 (宽,0)。背景景深由此派生。
    @State private var cardOffset: CGSize = .zero
    @State private var dragAxis: Axis = .undecided
    @State private var lockTranslation: CGSize?
    /// 拖拽/escape 发起关闭时的退出方向；
    /// 前景内关闭按钮直接改绑定时默认 .vertical。
    @State private var pendingDismissAxis: Axis = .vertical
    /// 升起/退出竞态守卫：快速开关/退出中重开时
    /// 旧动画完成回调不误卸载新一轮模态。
    @State private var generation = 0

    init(isPresented: Binding<Bool>,
         @ViewBuilder background: @escaping () -> Background,
         @ViewBuilder foreground: @escaping () -> Foreground) {
        self._isPresented = isPresented
        self.background = background
        self.foreground = foreground
    }

    private var motionEnabled: Bool {
        !reduceMotion && desktop.config.elegantMotion
    }

    var body: some View {
        GeometryReader { geo in
            let insets = geo.safeAreaInsets
            // 全屏尺寸 = 安全区尺寸 + 四边 insets；
            // 键盘升起时 size 缩、bottom inset 涨，
            // 和恒定，卡片几何不随键盘跳变。
            let full = CGSize(
                width: geo.size.width
                    + insets.leading + insets.trailing,
                height: geo.size.height
                    + insets.top + insets.bottom)
            let depth = depthProgress(full: full)
            ZStack(alignment: .topLeading) {
                // 景深底：背景缩小时露出的边，深色纯黑、
                // 浅色近白（canvas 双态，状态栏字不被
                // 黑底吞掉；压暗只作用于背景本体）
                DesignTokens.canvas
                    .frame(width: full.width,
                           height: full.height)
                    .offset(x: -insets.leading,
                            y: -insets.top)
                    .opacity(mounted ? 1 : 0)
                    .allowsHitTesting(false)
                backgroundLayer(geo: geo, full: full,
                                insets: insets, depth: depth)
                // 压暗层：34% × depth，随拖拽恢复变亮
                Color.black
                    .opacity(UI2DepthModal.dimOpacity
                             * Double(depth))
                    .frame(width: full.width,
                           height: full.height)
                    .offset(x: -insets.leading,
                            y: -insets.top)
                    .allowsHitTesting(false)
                if mounted {
                    foregroundCard(full: full, insets: insets,
                                   depth: depth)
                }
            }
            .frame(width: geo.size.width,
                   height: geo.size.height,
                   alignment: .topLeading)
            .onChange(of: isPresented) { _, presented in
                if presented {
                    beginPresent(full: full)
                } else {
                    beginDismiss(axis: pendingDismissAxis,
                                 full: full)
                }
            }
            .onChange(of: full) { _, newFull in
                // 旋转/分屏改尺寸：退出目标改到新尺寸，
                // 防卡片没滑出屏就被完成回调卸载跳变
                guard phase == .dismissing else { return }
                cardOffset = exitOffset(
                    axis: pendingDismissAxis, full: newFull)
            }
            .onAppear {
                if isPresented { beginPresent(full: full) }
            }
        }
    }

    // MARK: 背景层（缩放 + 圆角 + 视差）

    private func backgroundLayer(geo: GeometryProxy,
                                 full: CGSize,
                                 insets: EdgeInsets,
                                 depth: CGFloat) -> some View {
        let scale = 1 - (1 - UI2DepthModal.backgroundScale)
            * depth
        // 缩放锚点取物理屏中心（换算到安全区坐标）
        let anchor = UnitPoint(
            x: (full.width / 2 - insets.leading)
                / max(geo.size.width, 1),
            y: (full.height / 2 - insets.top)
                / max(geo.size.height, 1))
        return background()
            .frame(width: geo.size.width,
                   height: geo.size.height)
            // 圆角裁剪恒挂：depth=0 时半径 0、裁剪框
            // = 全屏，与未裁剪等价，背景页状态不因
            // 开关模态切换视图身份而重置（滚动位置等）
            .clipShape(RoundedRectangle(
                cornerRadius: DesignTokens.cardRadius * depth,
                style: .continuous)
                .size(width: full.width, height: full.height)
                .offset(x: -insets.leading, y: -insets.top))
            .scaleEffect(scale, anchor: anchor)
            .offset(x: parallaxOffset(full: full), y: 0)
            .allowsHitTesting(!(mounted && depth > 0.5))
            .accessibilityHidden(mounted)
    }

    /// 景深进度 0（关闭）...1（全开），cardOffset 派生
    private func depthProgress(full: CGSize) -> CGFloat {
        guard mounted, full.width > 0, full.height > 0
        else { return 0 }
        let progress = max(cardOffset.width / full.width,
                           cardOffset.height / full.height)
        return min(max(1 - progress, 0), 1)
    }

    /// 侧滑视差：0.3·dx·(1-dx/宽)，起手 0.3x 速率、
    /// 两端归零（见类型注释），下拽时恒 0。
    private func parallaxOffset(full: CGSize) -> CGFloat {
        guard full.width > 0 else { return 0 }
        let dx = min(max(cardOffset.width, 0), full.width)
        return UI2DepthModal.parallaxFactor * dx
            * (1 - dx / full.width)
    }

    // MARK: 前景卡

    /// 前景真全屏：宽高 = 物理全屏、贴四边零露边。
    /// 顶圆角只在过渡/拖拽（depth<1）时按
    /// cardRadius×(1-depth) 出现，静止 depth=1 时
    /// 半径/描边/阴影全零，不留差一点全屏的边线。
    private func foregroundCard(full: CGSize,
                                insets: EdgeInsets,
                                depth: CGFloat)
        -> some View {
        let reveal = min(max(1 - depth, 0), 1)
        let topRadius = DesignTokens.cardRadius * reveal
        let shape = UnevenRoundedRectangle(
            topLeadingRadius: topRadius,
            bottomLeadingRadius: 0,
            bottomTrailingRadius: 0,
            topTrailingRadius: topRadius,
            style: .continuous)
        return foreground()
            // 把安全区四边全还给前景内容：底部也还
            // （旧版不还底，内容贴物理底边靠手算
            // padding 抵消，胶囊组贴底被切真机实证；
            // 现系统自动扣底部 inset，背景仍全屏）。
            // 四边 inset 必须挂在 frame(full) 内侧：
            // 挂外侧时内容已被定死全屏尺寸，inset
            // 无处收缩、整组失效（胶囊组贴底被切
            // 即此因）；内侧先扣四边、再定全屏框，
            // 内容恰落回安全区尺寸，背景仍贴四边。
            .safeAreaInset(edge: .bottom, spacing: 0) {
                Color.clear
                    .frame(height: insets.bottom)
                    .allowsHitTesting(false)
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                Color.clear
                    .frame(height: insets.top)
                    .allowsHitTesting(false)
            }
            .safeAreaInset(edge: .leading, spacing: 0) {
                Color.clear
                    .frame(width: insets.leading)
                    .allowsHitTesting(false)
            }
            .safeAreaInset(edge: .trailing, spacing: 0) {
                Color.clear
                    .frame(width: insets.trailing)
                    .allowsHitTesting(false)
            }
            .frame(width: full.width, height: full.height)
            .background(DesignTokens.canvas)
            .clipShape(shape)
            // 描边/阴影随 reveal 淡入：静止全屏时
            // 全零，四边不留边线/投影露边
            .overlay(shape.stroke(
                DesignTokens.glassStroke
                    .opacity(Double(reveal)),
                lineWidth: DesignTokens.glassStrokeWidth)
                .allowsHitTesting(false))
            .shadow(color: Color.black
                        .opacity(0.32 * Double(reveal)),
                    radius: 18, x: 0, y: -2)
            .overlay(alignment: .leading) {
                edgeStrip(full: full)
            }
            .offset(x: -insets.leading + cardOffset.width,
                    y: -insets.top + cardOffset.height)
            // 整卡只认下拽（横滑不抢前景内横滑/滚动）；
            // 普通 .gesture 子级优先，滚动/滑杆/分屏
            // 拖拽先吃，空白区纵向拖才落到这里
            .gesture(dragGesture(allowsHorizontal: false,
                                 full: full))
            .accessibilityAddTraits(.isModal)
            .accessibilityAction(.escape) {
                requestDismiss(axis: .vertical)
            }
            .onAppear {
                if phase == .presenting {
                    animatePresent(generation: generation)
                }
            }
    }

    /// 左边缘 24pt 起手条：透明、吃手势、方向判定
    /// 二选一（右滑侧滑关闭 / 下拽下拽关闭）。
    /// 覆盖卡内左 24pt 的点按（前景左 margin 24，
    /// 恰压到内容左缘不压内容，横屏岛侧全在
    /// 安全区内不压内容），换侧滑不抢内横滑。
    private func edgeStrip(full: CGSize) -> some View {
        Color.clear
            .frame(width: UI2DepthModal.edgeWidth)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(dragGesture(allowsHorizontal: true,
                                 full: full))
            .accessibilityHidden(true)
    }

    // MARK: 升起 / 退出状态机

    private func beginPresent(full: CGSize) {
        // 状态机自愈：旧 phase 可能是回调失效留下的
        // 僵尸态，没挂载就强制复位，不被守卫吞掉
        if !mounted { phase = .idle }
        guard phase == .idle || phase == .dismissing
        else { return }
        generation += 1
        let gen = generation
        pendingDismissAxis = .vertical
        dragAxis = .undecided
        lockTranslation = nil
        let wasMounted = mounted
        if !mounted {
            mounted = true
            cardOffset = CGSize(width: 0, height: full.height)
        }
        // 退出中重开：mounted 仍在，从当前位移滑回
        phase = .presenting
        guard motionEnabled else {
            cardOffset = .zero
            phase = .presented
            return
        }
        // 下一帧直接起弹簧，不单靠卡片 onAppear：
        // 前景首帧重活（大曲面板）时 onAppear 可能
        // 迟到/被吞，卡片停在屏下、背景压暗像卡死
        // （真机实证）。onAppear 仍可触发，animate
        // 自带 phase 守卫不会重复跑。
        _ = wasMounted
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                animatePresent(generation: gen)
            }
        }
        // 看门狗：1.2 秒还没 presented 直接落位，
        // 绝不留压暗背景+无卡片的卡死界面
        DispatchQueue.main.asyncAfter(
            deadline: .now() + 1.2) {
            MainActor.assumeIsolated {
                guard isPresented, mounted, cardOffset != .zero
                else { return }
                cardOffset = .zero
                phase = .presented
            }
        }
    }

    private func animatePresent(generation gen: Int) {
        guard gen == generation, isPresented, mounted,
              phase == .presenting else { return }
        withAnimation(
            UI2Motion.resolve(
                reduceMotion: reduceMotion,
                UI2Motion.modalCurve),
            completionCriteria: .logicallyComplete) {
            cardOffset = .zero
        } completion: {
            guard gen == generation, isPresented
            else { return }
            phase = .presented
        }
    }

    private func beginDismiss(axis: Axis, full: CGSize) {
        guard mounted else {
            phase = .idle
            return
        }
        generation += 1
        let gen = generation
        phase = .dismissing
        dragAxis = .undecided
        lockTranslation = nil
        guard motionEnabled else {
            mounted = false
            cardOffset = .zero
            phase = .idle
            return
        }
        withAnimation(
            UI2Motion.resolve(
                reduceMotion: reduceMotion,
                UI2Motion.modalDismissCurve),
            completionCriteria: .logicallyComplete) {
            cardOffset = exitOffset(axis: axis, full: full)
        } completion: {
            guard gen == generation, !isPresented
            else { return }
            mounted = false
            cardOffset = .zero
            phase = .idle
        }
    }

    private func exitOffset(axis: Axis,
                            full: CGSize) -> CGSize {
        axis == .horizontal
            ? CGSize(width: full.width, height: 0)
            : CGSize(width: 0, height: full.height)
    }

    /// 拖拽/escape 发起关闭：记方向后改绑定，
    /// onChange 统一走 beginDismiss（与前景内关闭
    /// 按钮改绑定同一出口，方向默认下拽）。
    private func requestDismiss(axis: Axis) {
        guard isPresented else { return }
        pendingDismissAxis = axis
        isPresented = false
    }

    // MARK: 拖拽（下拽 + 左边缘侧滑，方向判定）

    private func dragGesture(allowsHorizontal: Bool,
                             full: CGSize) -> some Gesture {
        // global 坐标：卡片跟手移动时 translation 不
        // 因自身位移反馈抖动，1:1 干净
        DragGesture(
            minimumDistance: allowsHorizontal ? 8 : 12,
            coordinateSpace: .global)
            .onChanged { value in
                handleDragChanged(value,
                                  allowsHorizontal:
                                    allowsHorizontal,
                                  full: full)
            }
            .onEnded { value in
                handleDragEnded(value, full: full)
            }
    }

    private func handleDragChanged(
        _ value: DragGesture.Value,
        allowsHorizontal: Bool,
        full: CGSize) {
        // 升起/退出动画中不接拖拽，防位移跳变
        guard phase == .presented else { return }
        let t = value.translation
        if dragAxis == .undecided {
            guard let axis = lockAxis(
                translation: t,
                allowsHorizontal: allowsHorizontal)
            else { return }
            dragAxis = axis
            lockTranslation = t
        }
        guard let lock = lockTranslation else { return }
        // 扣除锁定瞬间位移：无跳变、速率 1:1，
        // 反向拖过起点钳 0 不越过静止位
        switch dragAxis {
        case .vertical:
            cardOffset = CGSize(
                width: 0,
                height: min(max(t.height - lock.height, 0),
                            full.height))
        case .horizontal:
            cardOffset = CGSize(
                width: min(max(t.width - lock.width, 0),
                           full.width),
                height: 0)
        case .undecided:
            break
        }
    }

    /// 方向判定：主导轴须明显占优（1.2 倍）才锁定；
    /// 位移已大仍含糊时按占优轴硬锁，不无限等待。
    /// 整卡手势 allowsHorizontal=false，横向永不锁定
    /// （前景内横滑/滚动不被抢）；上拖/左拖不锁定。
    private func lockAxis(translation t: CGSize,
                          allowsHorizontal: Bool) -> Axis? {
        let dx = t.width
        let dy = t.height
        let distance = UI2DepthModal.axisLockDistance
        if allowsHorizontal, dx > distance,
           dx > abs(dy) * 1.2 {
            return .horizontal
        }
        if dy > distance, dy > abs(dx) * 1.2 {
            return .vertical
        }
        if max(dx, dy) > distance * 2.4 {
            // 硬锁也须主导轴占优（按绝对值比）：
            // 旧版只比带符号值，上滑中右漂 25pt
            // （dy=-40）会被硬锁成侧滑关闭、左滑
            // 中下漂会被硬锁成下拽关闭，角度判反。
            // 45° 对角（dx=dy）边条优先侧滑、
            // 整卡（不许横）落下拽，不无限等待。
            if allowsHorizontal, dx > 0,
               dx >= abs(dy) {
                return .horizontal
            }
            if dy > 0, dy >= abs(dx) {
                return .vertical
            }
        }
        return nil
    }

    private func handleDragEnded(_ value: DragGesture.Value,
                                 full: CGSize) {
        let axis = dragAxis
        let lock = lockTranslation ?? .zero
        dragAxis = .undecided
        lockTranslation = nil
        guard phase == .presented, axis != .undecided
        else { return }
        // 预测落点含速度：快甩小位移也可关闭
        let predicted = CGSize(
            width: value.predictedEndTranslation.width
                - lock.width,
            height: value.predictedEndTranslation.height
                - lock.height)
        let shouldDismiss: Bool
        switch axis {
        case .vertical:
            let threshold = min(
                max(full.height * 0.16, 96), 168)
            shouldDismiss = cardOffset.height > threshold
                || (cardOffset.height > 36
                    && predicted.height > full.height * 0.45)
        case .horizontal:
            shouldDismiss = cardOffset.width
                    > full.width * 0.30
                || (cardOffset.width > 36
                    && predicted.width > full.width * 0.55)
        case .undecided:
            shouldDismiss = false
        }
        if shouldDismiss {
            requestDismiss(axis: axis)
        } else {
            // 回弹：优雅动画关/减弱动态时瞬时归位
            withAnimation(UI2Motion.resolve(
                reduceMotion: reduceMotion,
                UI2Motion.modalCurve)) {
                cardOffset = .zero
            }
        }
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
                    ProgressView()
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
                .frame(maxWidth: .infinity,
                       minHeight: DesignTokens
                           .capsulePrimaryHeight)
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
                        .font(.system(size: 14, weight: .semibold))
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
                        }
                        .contentShape(Capsule())
                        // 视觉 38 高，命中扩到 44
                        .expandedTouchTarget(vertical: 3)
                }
                .buttonStyle(LiquidPressButtonStyle())
                .disabled(options.count < 2)
                .accessibilityAddTraits(
                    selection == option.value
                        ? .isSelected : [])
            }
        }
        .padding(4)
        .liquidGlassSurface(in: Capsule(), interactive: true)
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
            .background {
                if filled {
                    Circle()
                        .fill(DesignTokens.primaryFill)
                }
            }
            .glassEffect(filled ? .regular
                         : .regular,
                         in: Circle())
            .contentShape(Circle())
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
            .font(.system(size: landscape ? 15 : 17,
                          weight: .semibold))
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
    var body: some View {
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
    @Namespace private var ns
    @Environment(\.accessibilityReduceMotion)
    private var reduceMotion

    var body: some View {
        // 27.8.18 底衬走 background 跟随内容宽：
        // 旧 ZStack 里 Capsule().fill 贪宽撑满提议
        // 宽度，胶囊钻到左右圆钮底下重叠挤压
        // （402pt 真机：内容216却画成约250）。
        HStack(spacing: 2) {
            ForEach(options, id: \.value) { option in
                segmentButton(option)
            }
        }
        .padding(4)
        .background { GlassPlatter(shape: Capsule()) }
        .frame(height: height)
        .animation(UI2Motion.resolve(
            reduceMotion: reduceMotion,
            UI2Motion.sliderCurve), value: selection)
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
                        .font(.system(
                            size: fontSize,
                            weight: selected
                                ? .bold : .semibold))
                        .lineLimit(1)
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
                   height: height - 8)
            .frame(maxWidth: segmentWidth == nil
                   ? .infinity : nil)
            .background {
                if selected {
                    Capsule()
                        .fill(DesignTokens.barSelectedFill)
                        .overlay(Capsule().stroke(
                            LinearGradient(
                                colors: [
                                    DesignTokens
                                        .glassHighlight,
                                    DesignTokens
                                        .glassHighlightLow],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing),
                            lineWidth: 0.5))
                        .matchedGeometryEffect(
                            id: "glassSegmentSlider",
                            in: ns)
                }
            }
            .contentShape(Capsule())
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
            if filled {
                Circle().fill(DesignTokens.barSelectedFill)
                    .allowsHitTesting(false)
            } else {
                GlassPlatter(shape: Circle())
            }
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
    }
}

