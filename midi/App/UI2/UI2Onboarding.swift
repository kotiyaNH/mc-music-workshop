import SwiftUI

// MARK: - 开屏引导欢迎页（27.8.28 Duet 风格，平板适配版）
// 多线条全屏游荡打圈横穿（对齐网站 .347，无光点、
// 粗线、速度×2），串起四页。口号放第一页，标题
// 不规则排字（字号错落基线微扰衬线混排）。只首次一遍：
// 根容器以 duetOnboardingSeenV1 标记控制自动显示，
// 看完/跳过落盘永久不再自动弹（升级老用户新标记
// 未看过也只自动看这一遍）；设置「重新观看开屏
// 引导」手动重播，关闭回设置。
// 线层 allowsHitTesting(false) 不挡触摸；减少动态
// 效果时静态线；TimelineView 限 30fps 不卡顿。
//
// 平板适配（双端口径一致）：以容器短边判形态，
// 短边 >=600pt 为平板（iPad 横竖屏均是；iPad 窄
// 分屏/设置 sheet 短边 <600pt 自动退手机档不挤），
// 手机横屏短边 <600pt 仍紧凑档。平板内容限宽
// 640pt 居中（外加 32pt 页边），横竖屏同一栏、
// 整组垂直居中留白均衡，不拉伸不贴底；口号字号
// 随可用宽放大到 46pt 且按 13.45em 字宽反推不
// 溢出不断尾字。线条恒全屏铺满含安全区外，内容
// 层在安全区内排布（GeometryReader 默认避让），
// 跳过/指示/下一步热区 >=44pt。
//
// 与本视图同文案同功能，根容器已切本视图；设置

struct UI2OnboardingScreen: View {
    /// 完成/跳过回调：首次由根容器落盘标记，
    /// 设置重播只关页回设置，不重置业务状态。
    var onFinish: () -> Void
    @Environment(\.accessibilityReduceMotion)
    private var reduceMotion
    @State private var page = 0
    /// 页高随 Dynamic Type 缩放：正文 scaledFont
    /// 在 AX 字号下涨高，固定高会裁底部。
    @ScaledMetric(relativeTo: .headline)
    private var pageHeight: CGFloat = 210
    @ScaledMetric(relativeTo: .headline)
    private var pageHeightLandscape: CGFloat = 150
    @ScaledMetric(relativeTo: .headline)
    private var pageHeightTablet: CGFloat = 180

    private struct Page {
        let title: String
        let body: String
    }

    private let pages: [Page] = [
        Page(title: "为解决问题的人打造的移动端应用",
             body: "MC音乐工坊，把 MIDI 带进 Minecraft。"),
        Page(title: "导入 MIDI",
             body: "多选导入，重复的自动跳过。"),
        Page(title: "先听，再导出",
             body: "实时预览就是注入后的声音。"),
        Page(title: "注入或导出",
             body: "批量注入存档，或导出函数与结构。"),
    ]

    /// 不规则排字：字号错落、基线微扰、衬线混排，
    /// 有骨架的混乱不乱码；正文保持规整可读。
    private static func irregularTitle(
        _ title: String, base: CGFloat
    ) -> AttributedString {
        let scales: [CGFloat] = [1, 0.82, 1.12, 0.9, 1.05,
                                 0.86, 1.08, 0.94, 1, 0.84]
        let shifts: [CGFloat] = [0, 3, -2, 2, -3, 1, -1, 3, 0, -2]
        var out = AttributedString()
        for (i, ch) in title.enumerated() {
            var run = AttributedString(String(ch))
            run.font = .system(
                size: base * scales[i % scales.count],
                weight: i % 3 == 0 ? .bold : .semibold,
                design: .serif)
            run.baselineOffset = shifts[i % shifts.count]
            out += run
        }
        return out
    }

    var body: some View {
        GeometryReader { geo in
            // 三档形态：平板（短边>=600pt，横竖同栏
            // 居中）/ 手机横屏紧凑（宽>高且短边
            // <600pt）/ 手机竖屏（原样）。
            let tablet = min(geo.size.width,
                             geo.size.height) >= 600
            let compactLandscape = !tablet
                && geo.size.width > geo.size.height
            // 平板口号字号：14 字不规则字宽合计约
            // 13.45em，按可用内宽/13.72 反推封顶
            // 46pt，窄平板自动收小保一行不断尾字。
            let titleBase: CGFloat = tablet
                ? min(46, max(38,
                      min(640, geo.size.width - 64) / 13.72))
                : (compactLandscape ? 30 : 40)
            let padH: CGFloat = tablet
                ? 32 : DesignTokens.margin
            // 内容栏总宽（含页边）：平板内文 640pt
            // 封顶，手机竖 680 / 横 860 封顶不拉满。
            let columnMax: CGFloat = tablet
                ? 704 : (compactLandscape ? 860 : 680)
            ZStack {
                DesignTokens.duetCanvas.ignoresSafeArea()
                DuetMultiLinesView(seed: Double(page) * 1.7,
                                   progress: Double(page))
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                VStack(alignment: .leading, spacing: 0) {
                    if tablet {
                        // 平板整组垂直居中，上下留白
                        // 均衡（跳过另钉栏右上）。
                        Spacer(minLength: 0)
                    }
                    TabView(selection: $page) {
                        ForEach(pages.indices, id: \.self) { i in
                            VStack(alignment: .leading,
                                   spacing: tablet
                                       ? 12
                                       : DesignTokens.titleGap) {
                                Text(Self.irregularTitle(
                                    pages[i].title,
                                    base: titleBase))
                                    .foregroundStyle(
                                        DesignTokens.duetInk)
                                    .fixedSize(horizontal: false,
                                               vertical: true)
                                if !pages[i].body.isEmpty {
                                    Text(pages[i].body)
                                        .scaledFont(
                                            size: tablet ? 19 : 17,
                                            weight: .regular,
                                            relativeTo: .headline)
                                        .foregroundStyle(
                                            DesignTokens
                                                .duetInkSecondary)
                                        .fixedSize(
                                            horizontal: false,
                                            vertical: true)
                                }
                            }
                            .frame(maxWidth: tablet ? 640 : 560,
                                   alignment: .leading)
                            .frame(maxWidth: .infinity,
                                   alignment: .leading)
                            .tag(i)
                        }
                    }
                    .tabViewStyle(.page(indexDisplayMode: .never))
                    .frame(height: tablet
                           ? pageHeightTablet
                           : (compactLandscape
                               ? pageHeightLandscape
                               : pageHeight))
                    // 页指示行高 44pt（点本身 8pt 居中），
                    // 无障碍整行一元素。
                    HStack(spacing: 8) {
                        ForEach(pages.indices, id: \.self) { i in
                            Capsule()
                                .fill(i == page
                                      ? DesignTokens
                                          .duetOrangeIndicator
                                      : DesignTokens
                                          .duetInkSecondary
                                          .opacity(0.4))
                                .frame(width: i == page ? 20 : 8,
                                       height: 8)
                        }
                    }
                    .frame(height: 44)
                    .accessibilityLabel(
                        "第 \(page + 1) 页，共 \(pages.count) 页")
                    Button {
                        if page < pages.count - 1 {
                            withAnimation(UI2Motion.resolve(
                                reduceMotion: reduceMotion,
                                .easeInOut(duration: 0.35))) {
                                page += 1
                            }
                        } else {
                            onFinish()
                        }
                    } label: {
                        Text(page < pages.count - 1
                             ? "下一步" : "开始使用")
                            .scaledFont(size: 17, weight: .semibold, relativeTo: .headline)
                            .foregroundStyle(
                                DesignTokens.primaryInk)
                            .frame(maxWidth: .infinity,
                                   minHeight: tablet ? 60 : 56)
                            .background(DesignTokens.primaryFill,
                                        in: Capsule())
                            .contentShape(Capsule())
                    }
                    .buttonStyle(PressScaleButtonStyle())
                    if tablet {
                        Spacer(minLength: 0)
                    }
                }
                .padding(.horizontal, padH)
                .padding(.bottom, tablet
                         ? 0 : DesignTokens.margin)
                .frame(maxWidth: columnMax)
                .frame(maxWidth: .infinity,
                       maxHeight: .infinity,
                       alignment: tablet ? .center : .bottom)
                // 跳过钉内容栏右上（与栏同宽对齐），
                // 安全区内不贴屏角；末页不显（覆盖层
                // 不占布局，无跳动）。手机档同钉法，
                // 内容组底锚不变。
                if page < pages.count - 1 {
                    HStack {
                        Spacer()
                        Button("跳过") { onFinish() }
                            .scaledFont(size: 16, weight: .medium, relativeTo: .body)
                            .foregroundStyle(
                                DesignTokens.duetInkSecondary)
                            .frame(minWidth: 64,
                                   minHeight: tablet ? 48 : 44)
                            .contentShape(Rectangle())
                            .accessibilityLabel("跳过开屏引导")
                    }
                    .padding(.horizontal, padH)
                    .frame(maxWidth: columnMax)
                    .padding(.top, tablet
                             ? 32 : DesignTokens.margin)
                    .frame(maxWidth: .infinity,
                           maxHeight: .infinity,
                           alignment: .top)
                    .accessibilitySortPriority(1)
                }
            }
        }
        // 开屏是模态层：VoiceOver 不穿透到底层页面
        // （根容器另对底层 accessibilityHidden）。
        .accessibilityAddTraits(.isModal)
    }
}
