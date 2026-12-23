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
                lineWidth: 0.8)
                .allowsHitTesting(false))
            .shadow(color: DesignTokens.shadow,
                    radius: 14, y: 6)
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
                .shadow(color: DesignTokens.shadow,
                        radius: 8, y: 2)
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
                .blur(radius: 42)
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
                .font(.system(size: size * 0.38, weight: .bold))
                .foregroundStyle(DesignTokens.primaryInk)
                .frame(width: size, height: size)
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
    var subtitle: String? = nil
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
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(DesignTokens.inkSecondary)
                        .lineLimit(1)
                }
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
                    Text(option.title)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(DesignTokens.ink)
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
