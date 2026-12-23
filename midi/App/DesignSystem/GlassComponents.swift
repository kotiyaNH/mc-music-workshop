import SwiftUI

/// iOS 26 原生 Liquid Glass 封装（强制 .glassEffect，
/// 禁止 ultraThinMaterial 糊弄 Dock/顶部胶囊）。
extension View {
    /// 玻璃面：glassEffect + 0.5pt 白 0.18 高光内描边
    func liquidGlassSurface<S: Shape>(in shape: S,
                                      interactive: Bool = false)
        -> some View {
        self
            .glassEffect(interactive
                         ? Glass.regular.interactive()
                         : Glass.regular,
                         in: shape)
            .overlay(shape.stroke(DesignTokens.glassStroke,
                                  lineWidth:
                                    DesignTokens.glassStrokeWidth)
                .allowsHitTesting(false))
    }
}

/// 纯白实心圆播放键（黑图标），强调操作统一此样式。
struct WhiteCircleButton: View {
    let systemImage: String
    var size: CGFloat = 56
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: size * 0.38, weight: .bold))
                .foregroundStyle(.black)
                .frame(width: size, height: size)
                .background(Circle().fill(.white))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
    }
}

/// 纯白实心胶囊主按钮（黑字），如引导页「开始使用」。
struct WhiteCapsuleButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(.black)
                .frame(maxWidth: .infinity, minHeight: 56)
                .background(Capsule().fill(.white))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// Bento 玻璃胶囊卡：图标左上、粗体文案左下。
struct BentoGlassTile: View {
    let icon: String
    let title: String
    var subtitle: String? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 0) {
                Image(systemName: icon)
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(.white)
                Spacer(minLength: 12)
                Text(title)
                    .font(DesignTokens.headingFont(17))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.55))
                        .lineLimit(1)
                }
            }
            .padding(18)
            .frame(maxWidth: .infinity, maxHeight: .infinity,
                   alignment: .leading)
            .liquidGlassSurface(
                in: RoundedRectangle(
                    cornerRadius: DesignTokens.cardRadius,
                    style: .continuous),
                interactive: true)
            .contentShape(RoundedRectangle(
                cornerRadius: DesignTokens.cardRadius,
                style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

/// 双段玻璃切换胶囊（工坊流水线/导出记录、搜索/音色）。
struct GlassSegmented<T: Hashable>: View {
    let options: [(value: T, title: String)]
    @Binding var selection: T
    @Namespace private var ns

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.value) { option in
                Button {
                    withAnimation(.snappy(duration: 0.25)) {
                        selection = option.value
                    }
                } label: {
                    Text(option.title)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(
                            selection == option.value
                                ? Color.black : Color.white)
                        .padding(.horizontal, 16)
                        .frame(minHeight: 38)
                        .background {
                            if selection == option.value {
                                Capsule().fill(.white)
                                    .matchedGeometryEffect(
                                        id: "glassSegment", in: ns)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .liquidGlassSurface(in: Capsule(), interactive: true)
    }
}
