import SwiftUI

/// Duet 多线条（27.8.28，与安卓 DuetMultiLines 同口径）：
/// 陶土橙主线 + 细金线 + 暖墨/暖白细线三线交织不规律
/// 游荡，粗细呼吸、错峰生长、线头光点拖尾。
/// progress 为滚动/展开/主题切换外部进度，弹簧跟随
/// 可中断（新目标从当前值接续）；线到哪哪亮由调用方
/// 以同一 progress 点亮编号/卡片。纯 Canvas 不挡触摸；
/// 减少动态效果时静态线；TimelineView 封顶 30fps，
/// 每线 ≤84 段守性能。
struct DuetMultiLinesView: View {
    var seed: Double = 0
    var progress: Double = 0
    var intensity: Double = 1

    @Environment(\.accessibilityReduceMotion)
    private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Group {
            if reduceMotion {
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
            reduceMotion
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
        let trail: Int
        let alpha: Double
    }

    private var specs: [LineSpec] {
        [
            LineSpec(
                color: DesignTokens.duetOrange, phase: 0,
                freqX: 0.71, freqY: 0.53, amp: 0.40,
                baseWidth: 3.2, trail: 84, alpha: 0.95),
            LineSpec(
                color: Color(hex: 0xC9A227), phase: 2.4,
                freqX: 0.97, freqY: 0.67, amp: 0.34,
                baseWidth: 1.4, trail: 64, alpha: 0.70),
            LineSpec(
                color: DesignTokens.duetInk, phase: 4.9,
                freqX: 0.59, freqY: 0.83, amp: 0.30,
                baseWidth: 1.1, trail: 52, alpha: 0.42),
        ]
    }

    private func point(
        _ spec: LineSpec, at: Double, size: CGSize
    ) -> CGPoint {
        let tt = at * 0.42 + seed + spec.phase + progress * 1.9
        let x = 0.5 + spec.amp * sin(tt * spec.freqX)
            + 0.09 * sin(tt * 1.93 + spec.phase)
            + 0.04 * cos(tt * 3.11 + spec.phase * 2)
        let y = 0.48 + spec.amp * sin(tt * spec.freqY + 2.1)
            + 0.08 * cos(tt * 1.57 + spec.phase)
            + 0.035 * sin(tt * 2.71)
        return CGPoint(
            x: size.width * min(max(x, 0.02), 0.98),
            y: size.height * min(max(y, 0.02), 0.98))
    }

    private func canvas(time: Double) -> some View {
        Canvas { context, size in
            for spec in specs {
                var previous = point(
                    spec, at: time - Double(spec.trail) * 0.05,
                    size: size)
                for i in 1...spec.trail {
                    let p = point(
                        spec,
                        at: time - Double(spec.trail - i) * 0.05,
                        size: size)
                    let ratio = Double(i) / Double(spec.trail)
                    let breathe = 0.72 + 0.38 * sin(
                        time * 0.9 + ratio * 9 + spec.phase)
                    var path = Path()
                    path.move(to: previous)
                    path.addLine(to: p)
                    context.stroke(
                        path,
                        with: .color(spec.color.opacity(
                            (0.04 + spec.alpha * ratio * ratio)
                                * min(max(intensity, 0), 1))),
                        style: StrokeStyle(
                            lineWidth: (0.7 + spec.baseWidth
                                * CGFloat(ratio))
                                * CGFloat(breathe),
                            lineCap: .round))
                    previous = p
                }
                let head = point(spec, at: time, size: size)
                for (radius, alpha) in
                    [(20.0, 0.10), (11.0, 0.18), (3.6, 1.0)] {
                    let rect = CGRect(
                        x: head.x - radius, y: head.y - radius,
                        width: radius * 2, height: radius * 2)
                    context.fill(
                        Path(ellipseIn: rect),
                        with: .color(spec.color.opacity(
                            alpha * min(max(intensity, 0), 1))))
                }
            }
        }
    }
}
