import SwiftUI

/// Duet 多线条（只开屏引导用，内容页背景不铺）：
/// 陶土橙主线 + 细金线 + 暖墨/暖白细线四线交织
/// 游荡，只留线本身不准有光点/圆点。
/// 每线一条连续实线单路径、单次描边：恒定粗细、
/// 恒定 alpha，无分段渐隐/粗细呼吸造成的间隙与
/// 258 段逐段描边（旧版 84+64+52+58 段/帧）。
/// 现在 4 次描边/帧，每线 ≤64 个采样点。
/// progress 为翻页外部进度，弹簧跟随可中断；
/// 纯 Canvas 不挡触摸；减少动态效果或 scenePhase
/// 非 active（后台/非活跃）时静态一帧不跑
/// TimelineView；活跃时封顶 30fps。
struct DuetMultiLinesView: View {
    var seed: Double = 0
    var progress: Double = 0
    var intensity: Double = 1

    @Environment(\.accessibilityReduceMotion)
    private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Group {
            // 动画总闸：减弱动态/优雅动画关/非活跃
            // 均静态一帧（旧版只看减弱动态）
            if reduceMotion || !UI2Motion.elegantEnabled
                || scenePhase != .active {
                canvas(time: 7)
            } else {
                TimelineView(
                    .animation(minimumInterval: 1.0 / 30.0)
                ) { context in
                    canvas(
                        time: context.date
                            .timeIntervalSinceReferenceDate
                            .truncatingRemainder(dividingBy: 360))
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .animation(
            (reduceMotion || !UI2Motion.elegantEnabled)
                ? nil
                : .spring(response: 0.55, dampingFraction: 0.82),
            value: progress)
    }

    private struct LineSpec {
        let color: Color
        let phase: Double
        let freqX: Double
        let freqY: Double
        let amp: Double
        let baseWidth: CGFloat
        /// 采样点数（轨迹长），每线 ≤64
        let trail: Int
        let alpha: Double
    }

    private var specs: [LineSpec] {
        [
            LineSpec(
                color: DesignTokens.duetOrange, phase: 0,
                freqX: 0.71, freqY: 0.53, amp: 0.64,
                baseWidth: 6.4, trail: 64, alpha: 0.95),
            LineSpec(
                color: DesignTokens.duetGoldLine, phase: 2.4,
                freqX: 0.97, freqY: 0.67, amp: 0.56,
                baseWidth: 3.2, trail: 56, alpha: 0.75),
            LineSpec(
                color: DesignTokens.duetInk, phase: 4.9,
                freqX: 0.59, freqY: 0.83, amp: 0.52,
                baseWidth: 2.6, trail: 48, alpha: 0.50),
            LineSpec(
                color: DesignTokens.duetOrange, phase: 7.3,
                freqX: 1.13, freqY: 0.91, amp: 0.58,
                baseWidth: 3.6, trail: 52, alpha: 0.34),
        ]
    }

    private func point(
        _ spec: LineSpec, at: Double, size: CGSize
    ) -> CGPoint {
        // 速度×2（0.42→0.84）；正弦调制让方向随时反转
        let tt = at * 0.84 + 0.9 * sin(at * 0.31 + spec.phase)
            + seed + spec.phase + progress * 1.9
        let x = 0.5 + spec.amp * sin(tt * spec.freqX)
            + 0.09 * sin(tt * 1.93 + spec.phase)
            + 0.04 * cos(tt * 3.11 + spec.phase * 2)
        let y = 0.48 + spec.amp * sin(tt * spec.freqY + 2.1)
            + 0.08 * cos(tt * 1.57 + spec.phase)
            + 0.035 * sin(tt * 2.71)
        return CGPoint(
            x: size.width * min(max(x, -0.18), 1.18),
            y: size.height * min(max(y, -0.18), 1.18))
    }

    private func canvas(time: Double) -> some View {
        Canvas { context, size in
            // 4 线 = 4 条单路径 = 4 次描边/帧；
            // 粗细/alpha 全程恒定，线连续无间隙。
            // 平板短边 >=600pt 线宽随短边放大封顶
            // 1.25 倍，大屏不显细；手机恒 1 倍原样，
            // 轨迹/减动效静态帧不变。
            let widthFactor = min(
                max(min(size.width, size.height) / 600, 1),
                1.25)
            for spec in specs {
                var path = Path()
                path.move(to: point(
                    spec,
                    at: time - Double(spec.trail) * 0.05,
                    size: size))
                for i in 1...spec.trail {
                    path.addLine(to: point(
                        spec,
                        at: time - Double(spec.trail - i) * 0.05,
                        size: size))
                }
                context.stroke(
                    path,
                    with: .color(spec.color.opacity(
                        spec.alpha
                            * min(max(intensity, 0), 1))),
                    style: StrokeStyle(
                        lineWidth: spec.baseWidth * widthFactor,
                        lineCap: .round,
                        lineJoin: .round))
            }
        }
    }
}
