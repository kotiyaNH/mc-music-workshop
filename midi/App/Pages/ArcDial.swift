import SwiftUI

/// 双层同心弧形刻度转盘（2ONE 调谐旋钮）：
/// 内环全部/收藏/最近，外环工坊状态；标签沿弧线排布，
/// 中心白放大、两侧灰倾斜下沉，环间一圈弧形细刻度。
/// 支持点按与横向拨动（拖拽步进）+ 轻触觉反馈。
/// 固定高度锚定 Dock 上方，空态时不跳变。
struct ArcDial: View {
    @Binding var innerIndex: Int
    @Binding var outerIndex: Int
    let innerItems: [String]
    let outerItems: [String]

    static let height: CGFloat = 122

    var body: some View {
        ZStack {
            tickArc
            VStack(spacing: 2) {
                ArcRow(items: outerItems, selected: $outerIndex,
                       radius: 340, spread: 15,
                       selectedSize: 12, normalSize: 11)
                ArcRow(items: innerItems, selected: $innerIndex,
                       radius: 300, spread: 21,
                       selectedSize: 17, normalSize: 13)
            }
            .offset(y: -6)
            // 中心指示点（两环共用轴线）
            VStack(spacing: 0) {
                Spacer()
                Circle().fill(Color.white)
                    .frame(width: 5, height: 5)
                Rectangle().fill(Color.white.opacity(0.7))
                    .frame(width: 1.5, height: 10)
            }
            .offset(y: -2)
        }
        .frame(height: Self.height)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
    }

    /// 环间弧形细刻度线：沿大半径圆弧排布，中心刻度加长加亮
    private var tickArc: some View {
        Canvas { context, size in
            let center = CGPoint(x: size.width / 2,
                                 y: size.height + 268)
            let radius: CGFloat = 330
            for tick in -20...20 {
                let angle = Double(tick) * 1.55
                    * Double.pi / 180 - Double.pi / 2
                let length: CGFloat = tick == 0 ? 13
                    : (tick % 5 == 0 ? 9 : 6)
                let inner = CGPoint(
                    x: center.x + cos(angle) * (radius - length),
                    y: center.y + sin(angle) * (radius - length))
                let outer = CGPoint(
                    x: center.x + cos(angle) * radius,
                    y: center.y + sin(angle) * radius)
                var path = Path()
                path.move(to: inner)
                path.addLine(to: outer)
                let color = tick == 0
                    ? Color.white
                    : Color.white.opacity(0.32)
                context.stroke(path, with: .color(color),
                               lineWidth: tick == 0 ? 2 : 1.2)
            }
        }
        .accessibilityHidden(true)
    }
}

/// 单环弧形标签行：按与选中项距离沿弧下沉+倾斜+变灰，
/// 横向拨动步进一格（拖拽结束按位移方向）。
private struct ArcRow: View {
    let items: [String]
    @Binding var selected: Int
    let radius: CGFloat
    /// 相邻标签圆心角（度）
    let spread: Double
    let selectedSize: CGFloat
    let normalSize: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 26) {
            ForEach(Array(items.enumerated()), id: \.offset) {
                index, item in
                arcLabel(item: item, index: index)
            }
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 14)
                .onEnded { value in
                    let dx = value.translation.width
                    guard abs(dx) > 22 else { return }
                    // 向左拨 = 下一项（旋钮顺时针感）
                    step(dx < 0 ? 1 : -1)
                })
        .animation(reduceMotion ? nil : .snappy(duration: 0.28),
                   value: selected)
    }

    private func arcLabel(item: String, index: Int) -> some View {
        let distance = index - selected
        let isSelected = distance == 0
        let angle = Double(distance) * spread
        let drop = radius * (1 - cos(angle * Double.pi / 180))
        return Button { select(index) } label: {
            Text(item)
                .font(.system(size: isSelected
                              ? selectedSize : normalSize,
                              weight: isSelected ? .heavy : .medium))
                .foregroundStyle(isSelected
                                 ? Color.white
                                 : Color.white.opacity(0.42))
                .lineLimit(1)
                .fixedSize()
                .rotationEffect(.degrees(angle * 0.55))
                .offset(y: drop)
                .padding(.horizontal, 4)
                .padding(.vertical, 6)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(item)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func select(_ index: Int) {
        guard index != selected,
              items.indices.contains(index) else { return }
        selected = index
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    private func step(_ delta: Int) {
        select(min(max(selected + delta, 0), items.count - 1))
    }
}
