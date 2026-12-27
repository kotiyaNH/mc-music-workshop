import SwiftUI
/// 真结构预览：吃 WCPreview.surfaceBlocks 的真实坐标
/// （与导出逐块同源），左侧视（x-y 投影，越靠前越亮）
/// + 右俯视（x-z 投影，越高越亮）方块点阵。首块命令
/// 方块橙、连锁青、按钮红；螺旋俯视是周边环、紧凑是
/// 满铺面，一眼分清。preview 未到（估算中/超限）时
/// 按 WCLayout 公式用估算块数复算塔形兜底。
struct WorkshopTowerPreview: View {
    let estimate: WCEstimate?
    var preview: WCPreview? = nil
    let side: Int
    let layout: WCLayout
    let layerEnabled: Bool
    let pal: Palette

    // MC 方块本色（莫奈式降饱和）：命令橙 / 连锁青 / 按钮红
    private var commandColor: Color {
        Color(red: 0.88, green: 0.55, blue: 0.16)
    }
    private var chainColor: Color {
        Color(red: 0.16, green: 0.62, blue: 0.50)
    }
    private var buttonColor: Color {
        Color(red: 0.85, green: 0.27, blue: 0.30)
    }

    private var sizeX: Int {
        max(2, preview?.sizeX ?? estimate?.sizeX ?? side)
    }
    private var sizeY: Int {
        max(0, preview?.sizeY ?? estimate?.sizeY ?? 0)
    }
    private var sizeZ: Int {
        max(2, preview?.sizeZ ?? estimate?.sizeZ
            ?? (side + (layout == .dense ? 1 : 0)))
    }
    private var blocks: Int {
        max(0, preview?.blocks.count ?? estimate?.blocks ?? 0)
    }

    private struct Cell {
        var intensity: Double = 0
        var command = false
        var button = false
    }

    /// 两投影分箱结果（每轴 ≤56 箱，固定大小数组）。
    private struct Binned {
        var sideCells: [Cell]
        var topCells: [Cell]
        var cols: Int
        var sideRows: Int
        var topRows: Int
    }

    private var buttonPos: (x: Int, y: Int, z: Int) {
        if let preview {
            return (x: preview.buttonX,
                    y: preview.buttonY,
                    z: preview.buttonZ)
        }
        return layout == .dense ? (x: 0, y: 0, z: 0)
            : (x: 0, y: 1, z: sizeX - 1)
    }

    /// 单遍分箱（P0 修复）：不再生成全量坐标数组、不再
    /// reserveCapacity(blocks)、两投影一遍算完；块数超
    /// 抽稀上限时按步长抽样进箱（首/末块必进，命令/按钮
    /// 标记不被抽稀吃掉），主线程工作量有硬上限，
    /// 导出进度高频重渲染也不冻结。
    private func binned() -> Binned {
        let dimCols = max(1, sizeX)
        let dimSideRows = max(1, sizeY)
        let dimTopRows = max(1, sizeZ)
        let cols = min(dimCols, 56)
        let sideRows = min(dimSideRows, 56)
        let topRows = min(dimTopRows, 56)
        var result = Binned(
            sideCells: Array(repeating: Cell(), count: cols * sideRows),
            topCells: Array(repeating: Cell(), count: cols * topRows),
            cols: cols, sideRows: sideRows, topRows: topRows)
        guard blocks > 0 else { return result }
        let stride = max(1, blocks / 60_000)
        func bin(x: Int, y: Int, z: Int, command: Bool) {
            let bc = min(cols - 1, max(0, x) * cols / dimCols)
            let sideRow = min(sideRows - 1,
                              max(0, y) * sideRows / dimSideRows)
            let topRow = min(topRows - 1,
                             max(0, z) * topRows / dimTopRows)
            let sideIdx = sideRow * cols + bc
            result.sideCells[sideIdx].intensity = max(
                result.sideCells[sideIdx].intensity,
                min(1, Double(z + 1) / Double(max(1, sizeZ))))
            result.sideCells[sideIdx].command =
                result.sideCells[sideIdx].command || command
            let topIdx = topRow * cols + bc
            result.topCells[topIdx].intensity = max(
                result.topCells[topIdx].intensity,
                sizeY > 0 ? min(1, Double(y + 1) / Double(sizeY)) : 1)
            result.topCells[topIdx].command =
                result.topCells[topIdx].command || command
        }
        // 第 i 块坐标 O(1) 公式（与 WC 布局同算法：
        // 螺旋周边盘旋升格 / 紧凑蛇形满铺，z 偏移 1
        // 留按钮行），仅 preview 未到时兜底：只迭代
        // 抽样下标，迭代次数封顶 ~60k。
        let s = sizeX
        func position(_ i: Int) -> (x: Int, y: Int, z: Int) {
            if layout == .dense {
                let layer = i / (s * s)
                let rem = i % (s * s)
                let rowIdx = rem / s
                let within = rem % s
                let z = layer % 2 == 0 ? rowIdx : s - 1 - rowIdx
                let x = rowIdx % 2 == 0 ? within : s - 1 - within
                return (x: x, y: layer, z: z + 1)
            }
            if i == 0 { return (x: 0, y: 0, z: s - 1) }
            let cycle = (i - 1) / (4 * s)
            let k = (i - 1) % (4 * s) + 1
            let run = (k - 1) / s
            let t = (k - 1) % s + 1
            let tp = min(t, s - 1)
            let y = 4 * cycle + run + (t == s ? 1 : 0)
            switch run {
            case 0: return (x: tp, y: y, z: s - 1)
            case 1: return (x: s - 1, y: y, z: s - 1 - tp)
            case 2: return (x: s - 1 - tp, y: y, z: 0)
            default: return (x: 0, y: y, z: tp)
            }
        }
        if let preview {
            // 同源表面块：坐标直接取 surfaceBlocks
            // （= 导出布局的表面子集），不再公式复算；
            // 分箱/抽稀只是渲染聚合，计数与尺寸仍是
            // 全量真实值。抽稀步长按表面块数算。
            let surface = preview.surfaceBlocks
            let surfaceStride = max(1, surface.count / 60_000)
            var i = 0
            while i < surface.count {
                let b = surface[i]
                bin(x: b.x, y: b.y, z: b.z,
                    command: b.index == 0)
                i += surfaceStride
            }
            if let last = surface.last,
               (surface.count - 1) % surfaceStride != 0 {
                bin(x: last.x, y: last.y, z: last.z,
                    command: false)
            }
        } else {
            var i = 0
            while i < blocks {
                let pos = position(i)
                bin(x: pos.x, y: pos.y, z: pos.z,
                    command: i == 0)
                i += stride
            }
            if (blocks - 1) % stride != 0 {
                let pos = position(blocks - 1)
                bin(x: pos.x, y: pos.y, z: pos.z,
                    command: false)
            }
        }
        // 按钮标记最后盖上，不被抽稀/覆盖吃掉
        let b = buttonPos
        let bc = min(cols - 1, max(0, b.x) * cols / dimCols)
        let sideRow = min(sideRows - 1,
                          max(0, b.y) * sideRows / dimSideRows)
        result.sideCells[sideRow * cols + bc].button = true
        result.sideCells[sideRow * cols + bc].intensity = max(
            result.sideCells[sideRow * cols + bc].intensity, 1)
        let topRow = min(topRows - 1,
                         max(0, b.z) * topRows / dimTopRows)
        result.topCells[topRow * cols + bc].button = true
        result.topCells[topRow * cols + bc].intensity = max(
            result.topCells[topRow * cols + bc].intensity, 1)
        return result
    }

    var body: some View {
        // 分箱只算一次（单遍、抽稀封顶），两投影共用
        let data = binned()
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                projection(title: "侧视", sideView: true,
                           dim: estimate == nil && preview == nil
                               ? "宽 \(sizeX) 格"
                               : "宽 \(sizeX) × 高 \(sizeY) 格",
                           cells: data.sideCells, cols: data.cols,
                           rows: data.sideRows)
                projection(title: "俯视", sideView: false,
                           dim: "\(sizeX) × \(sizeZ) 格",
                           cells: data.topCells, cols: data.cols,
                           rows: data.topRows)
            }
            HStack(spacing: 10) {
                legend(commandColor, "命令方块")
                legend(chainColor, "连锁")
                legend(buttonColor, "按钮")
                Spacer()
                Text(estimate == nil && preview == nil
                     ? "选曲解析后显示"
                     : "\(sizeX)×\(sizeY)×\(sizeZ) 格 · \(blocks.formatted()) 块"
                        + (layerEnabled ? " · 叠加开" : ""))
                    .scaledFont(size: 11, relativeTo: .caption)
                    .foregroundStyle(pal.secondary)
                    .lineLimit(1).minimumScaleFactor(0.8)
            }
        }
        .accessibilityLabel(accessibilityText)
    }

    private var accessibilityText: String {
        guard estimate != nil || preview != nil else {
            return "结构预览：尚未解析曲目"
        }
        var parts: [String] = []
        parts.append("结构预览："
            + (layout == .spiral ? "螺旋" : "紧凑满铺"))
        parts.append("尺寸 \(sizeX) 乘 \(sizeY) 乘 \(sizeZ) 格")
        parts.append("命令方块 \(blocks.formatted()) 块")
        parts.append("橙色首块、青色连锁、红色按钮")
        return parts.joined(separator: "，")
    }

    private func legend(_ color: Color, _ label: String) -> some View {
        HStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 2)
                .fill(color)
                .frame(width: 9, height: 9)
            Text(label)
                .scaledFont(size: 11, relativeTo: .caption)
                .foregroundStyle(pal.secondary)
        }
    }

    private func projection(
        title: String, sideView: Bool, dim: String,
        cells: [Cell], cols: Int, rows: Int) -> some View {
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(title)
                    .scaledFont(size: 11, weight: .semibold, relativeTo: .caption)
                    .foregroundStyle(pal.text)
                Spacer()
                Text(dim)
                    .scaledFont(size: 10, design: .monospaced, relativeTo: .caption)
                    .foregroundStyle(pal.faint)
                    .lineLimit(1).minimumScaleFactor(0.8)
            }
            Canvas { context, size in
                let pad: CGFloat = 10
                let availW = max(10, size.width - pad * 2)
                let availH = max(10, size.height - pad * 2)
                // 方块等比：格边长取两轴较小者，居中
                let cellSide = min(availW / CGFloat(cols),
                                   availH / CGFloat(rows))
                let gridW = cellSide * CGFloat(cols)
                let gridH = cellSide * CGFloat(rows)
                let originX = (size.width - gridW) / 2
                let originY = (size.height - gridH) / 2
                // 占地/立面轮廓
                let outline = Path(CGRect(
                    x: originX, y: originY,
                    width: gridW, height: gridH))
                context.stroke(outline,
                               with: .color(pal.borderStrong),
                               lineWidth: 1)
                let gap: CGFloat = cellSide >= 6 ? 1 : 0.5
                for (key, cell) in cells.enumerated()
                where cell.intensity > 0 || cell.command || cell.button {
                    let bc = key % cols
                    let br = key / cols
                    // 侧视 y 向上、俯视 z 向下（北在上）
                    let drawRow = sideView
                        ? rows - 1 - br : br
                    let rect = CGRect(
                        x: originX + CGFloat(bc) * cellSide + gap / 2,
                        y: originY + CGFloat(drawRow) * cellSide
                            + gap / 2,
                        width: max(1, cellSide - gap),
                        height: max(1, cellSide - gap))
                    if cell.command {
                        context.fill(Path(roundedRect: rect,
                                          cornerRadius: 1.5),
                                     with: .color(commandColor))
                    } else if cell.intensity > 0 {
                        context.fill(
                            Path(roundedRect: rect, cornerRadius: 1.5),
                            with: .color(chainColor.opacity(
                                0.30 + 0.70 * cell.intensity)))
                    }
                    if cell.button {
                        let r = max(2.5, cellSide * 0.34)
                        let center = CGPoint(x: rect.midX,
                                             y: rect.midY)
                        let dot = Path(ellipseIn: CGRect(
                            x: center.x - r, y: center.y - r,
                            width: r * 2, height: r * 2))
                        context.fill(dot, with: .color(buttonColor))
                        context.stroke(dot,
                                       with: .color(.white
                                           .opacity(0.85)),
                                       lineWidth: 1)
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 138)
            .background(pal.glassFill,
                        in: RoundedRectangle(cornerRadius: 14,
                                            style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14,
                                      style: .continuous)
                .stroke(pal.border, lineWidth: 1))
            .overlay {
                if estimate == nil && preview == nil {
                    Text("待解析")
                        .scaledFont(size: 11, relativeTo: .caption)
                        .foregroundStyle(pal.faint)
                }
            }
        }
        .frame(maxWidth: .infinity)
    }
}
