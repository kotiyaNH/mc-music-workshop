import SwiftUI
// 模块化拆分：自 WorkshopView.swift 纯搬移，入口与逻辑不变。

/// 真结构预览（与安卓 WsTowerPreview 同口径）：按导出
/// layoutPositions 同一算法复算每个命令方块的真实坐标，
/// 左侧视（x-y 投影，越靠前越亮）+ 右俯视（x-z 投影，
/// 越高越亮）方块点阵。首块命令方块橙、连锁青、按钮红，
/// 尺寸标注在两图题行与图例行；螺旋俯视是周边环、紧凑
/// 是满铺面，一眼分清。不再画收分层板金字塔。
struct WorkshopTowerPreview: View {
    let estimate: Estimate?
    let side: Int
    let layout: LayoutKind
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

    private var sizeX: Int { max(2, estimate?.sizeX ?? side) }
    private var sizeY: Int { max(0, estimate?.sizeY ?? 0) }
    private var sizeZ: Int {
        max(2, estimate?.sizeZ ?? (side + (layout == .dense ? 1 : 0)))
    }
    private var blocks: Int { max(0, estimate?.blocks ?? 0) }

    private struct Cell {
        var intensity: Double = 0
        var command = false
        var button = false
    }

    /// 与 MusicExporter.layoutPositions 同算法的真实坐标
    /// （螺旋周边盘旋升格 / 紧凑蛇形满铺，z 偏移 1 留按钮行）。
    private func positions() -> [(x: Int, y: Int, z: Int)] {
        guard blocks > 0 else { return [] }
        let s = sizeX
        var result: [(x: Int, y: Int, z: Int)] = []
        result.reserveCapacity(blocks)
        if layout == .dense {
            var y = 0
            while result.count < blocks {
                let zOrder: [Int] = y % 2 == 0
                    ? Array(0..<s) : Array((0..<s).reversed())
                for (rowIdx, z) in zOrder.enumerated() {
                    let xOrder: [Int] = rowIdx % 2 == 0
                        ? Array(0..<s) : Array((0..<s).reversed())
                    for x in xOrder where result.count < blocks {
                        result.append((x: x, y: y, z: z + 1))
                    }
                }
                y += 1
            }
        } else {
            var x = 0
            var y = 0
            var z = s - 1
            result.append((x: x, y: y, z: z))
            let dirs = [(1, 0), (0, -1), (-1, 0), (0, 1)]
            var run = 0
            while result.count < blocks {
                let dir = dirs[run % 4]
                var step = 0
                while step < s - 1, result.count < blocks {
                    x += dir.0
                    z += dir.1
                    result.append((x: x, y: y, z: z))
                    step += 1
                }
                if result.count >= blocks { break }
                y += 1
                result.append((x: x, y: y, z: z))
                run += 1
            }
        }
        return result
    }

    private var buttonPos: (x: Int, y: Int, z: Int) {
        layout == .dense ? (x: 0, y: 0, z: 0)
            : (x: 0, y: 1, z: sizeX - 1)
    }

    /// 投影分箱：每轴最多 56 箱，长曲大塔也不糊不卡；
    /// 箱内保留最高亮度与命令/按钮标记，标记不被抽稀吃掉。
    private func cells(sideView: Bool,
                       positions: [(x: Int, y: Int, z: Int)])
        -> (cells: [Int: Cell], cols: Int, rows: Int) {
        let dimCols = sizeX
        let dimRows = sideView ? max(1, sizeY) : sizeZ
        let cols = min(dimCols, 56)
        let rows = min(dimRows, 56)
        var map: [Int: Cell] = [:]
        func put(col: Int, row: Int, intensity: Double,
                 command: Bool, button: Bool) {
            let bc = min(cols - 1, col * cols / max(1, dimCols))
            let br = min(rows - 1, row * rows / max(1, dimRows))
            let key = br * 1000 + bc
            var cell = map[key] ?? Cell()
            cell.intensity = max(cell.intensity, intensity)
            cell.command = cell.command || command
            cell.button = cell.button || button
            map[key] = cell
        }
        for (index, pos) in positions.enumerated() {
            if sideView {
                put(col: pos.x, row: pos.y,
                    intensity: Double(pos.z + 1) / Double(sizeZ),
                    command: index == 0, button: false)
            } else {
                put(col: pos.x, row: pos.z,
                    intensity: sizeY > 0
                        ? Double(pos.y + 1) / Double(sizeY) : 1,
                    command: index == 0, button: false)
            }
        }
        if blocks > 0 {
            let b = buttonPos
            if sideView {
                put(col: b.x, row: b.y, intensity: 1,
                    command: false, button: true)
            } else {
                put(col: b.x, row: b.z, intensity: 1,
                    command: false, button: true)
            }
        }
        return (map, cols, rows)
    }

    var body: some View {
        // 真实坐标只复算一次，两投影共用
        let allPositions = positions()
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                projection(title: "侧视", sideView: true,
                           dim: estimate == nil
                               ? "宽 \(sizeX) 格"
                               : "宽 \(sizeX) × 高 \(sizeY) 格",
                           positions: allPositions)
                projection(title: "俯视", sideView: false,
                           dim: "\(sizeX) × \(sizeZ) 格",
                           positions: allPositions)
            }
            HStack(spacing: 10) {
                legend(commandColor, "命令方块")
                legend(chainColor, "连锁")
                legend(buttonColor, "按钮")
                Spacer()
                Text(estimate == nil
                     ? "选曲解析后显示"
                     : "\(sizeX)×\(sizeY)×\(sizeZ) 格 · \(blocks) 块"
                        + (layerEnabled ? " · 叠加开" : ""))
                    .font(.system(size: 11))
                    .foregroundStyle(pal.secondary)
                    .lineLimit(1).minimumScaleFactor(0.8)
            }
        }
        .accessibilityLabel(estimate.map {
            "结构预览：\(layout == .spiral ? "螺旋" : "紧凑满铺")，"
                + "尺寸 \($0.sizeX) 乘 \($0.sizeY) 乘 \($0.sizeZ) 格，"
                + "命令方块 \($0.blocks) 块，橙色首块、青色连锁、"
                + "红色按钮"
        } ?? "结构预览：尚未解析曲目")
    }

    private func legend(_ color: Color, _ label: String) -> some View {
        HStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 2)
                .fill(color)
                .frame(width: 9, height: 9)
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(pal.secondary)
        }
    }

    private func projection(
        title: String, sideView: Bool, dim: String,
        positions: [(x: Int, y: Int, z: Int)]) -> some View {
        let data = cells(sideView: sideView, positions: positions)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(pal.text)
                Spacer()
                Text(dim)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(pal.faint)
                    .lineLimit(1).minimumScaleFactor(0.8)
            }
            Canvas { context, size in
                let pad: CGFloat = 10
                let availW = max(10, size.width - pad * 2)
                let availH = max(10, size.height - pad * 2)
                // 方块等比：格边长取两轴较小者，居中
                let cellSide = min(availW / CGFloat(data.cols),
                                   availH / CGFloat(data.rows))
                let gridW = cellSide * CGFloat(data.cols)
                let gridH = cellSide * CGFloat(data.rows)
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
                for (key, cell) in data.cells {
                    let bc = key % 1000
                    let br = key / 1000
                    // 侧视 y 向上、俯视 z 向下（北在上）
                    let drawRow = sideView
                        ? data.rows - 1 - br : br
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
                if estimate == nil {
                    Text("待解析")
                        .font(.system(size: 11))
                        .foregroundStyle(pal.faint)
                }
            }
        }
        .frame(maxWidth: .infinity)
    }
}
