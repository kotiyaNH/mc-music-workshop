import SwiftUI

/// MC 模拟器（26.4.0，独立文件）：命令方块塔模拟播放
/// （逐 tick 点亮 + 音符盒发声 + 按钮触发 + 播放/暂停/进度/倍速
/// + 当前命令高亮，语法跟随工坊选择）与 3D 结构漫游
/// （拖动旋转、双指缩放，坐标与导出 layoutPositions 一致）。
struct McSimulatorModule: View {
    let simulation: Simulation?
    /// 曲目+设置指纹（工坊 estimateKey）：变化即重置播放
    /// 状态，旧版只看 totalTicks，同长曲目/改设置后仍按
    /// 旧 tick/activeIndex 索引新塔、旧声部继续响。
    var resetKey = ""
    let pal: Palette
    var entranceIndex = 8

    @State private var playing = false
    @State private var tickFloat: Double = 0
    @State private var speed: Double = 1
    @State private var activeIndex = -1
    @State private var yaw: Double = 0.7
    @State private var pitch: Double = 0.55
    @State private var zoom: Double = 1
    @State private var lastDrag: CGSize = .zero
    @State private var lastZoom: Double = 1
    // @State 持有：struct 重建不换合成器，旧声部不 orphan
    @State private var synth = NoteBlockSynth()
    private let timer = Timer.publish(every: 1.0 / 30.0, on: .main,
                                      in: .common).autoconnect()

    var body: some View {
        ModuleCard(number: "10", title: "MC 模拟器", pal: pal,
                   entranceIndex: entranceIndex) {
            if let sim = simulation {
                VStack(alignment: .leading, spacing: 10) {
                    Text("\(sim.syntax.label) · 占地 \(sim.sizeX)×\(sim.sizeZ)"
                         + " · 高 \(sim.sizeY) 层 · \(sim.blocks.count) 块"
                         + " · \(sim.totalTicks / 20) 秒")
                        .font(.system(size: 11)).tracking(1)
                        .foregroundStyle(pal.secondary)
                    tower3D(sim)
                    Text("拖动旋转 · 双指缩放 · 红块=按钮 · 白块=当前触发")
                        .font(.system(size: 11))
                        .foregroundStyle(pal.faint)
                    HStack(spacing: 8) {
                        pill("按按钮", primary: true) {
                            tickFloat = 0
                            activeIndex = -1
                            synth.stopAll()
                            playing = true
                        }
                        pill(playing ? "暂停" : "播放") {
                            if !playing,
                               tickFloat >= Double(sim.totalTicks) {
                                tickFloat = 0
                                activeIndex = -1
                            }
                            playing.toggle()
                            if !playing { synth.stopAll() }
                        }
                        pill("停止") {
                            playing = false
                            tickFloat = 0
                            activeIndex = -1
                            synth.stopAll()
                        }
                        ForEach([0.5, 1.0, 1.5, 2.0], id: \.self) { s in
                            pill("\(s)×", selected: speed == s) {
                                speed = s
                            }
                        }
                    }
                    HStack(spacing: 8) {
                        Text("tick \(Int(tickFloat)) / \(sim.totalTicks)")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(pal.secondary)
                        Slider(
                            value: Binding(
                                get: {
                                    sim.totalTicks > 0
                                        ? tickFloat / Double(sim.totalTicks)
                                        : 0
                                },
                                set: { fraction in
                                    playing = false
                                    synth.stopAll()
                                    tickFloat = fraction
                                        * Double(sim.totalTicks)
                                    activeIndex = sim.blocks
                                        .last { Double($0.tick) <= tickFloat }?
                                        .index ?? -1
                                }),
                            in: 0...1)
                            .tint(pal.text)
                    }
                    commandBox(sim)
                }
            } else {
                Text("选曲解析后，这里模拟命令方块塔逐 tick 播放与 3D 结构，"
                     + "导出前先验有没有声、结构对不对。")
                    .font(.system(size: 12))
                    .foregroundStyle(pal.secondary)
            }
        }
        .onReceive(timer) { _ in advance() }
        .onChange(of: resetFingerprint) { _, _ in
            playing = false
            tickFloat = 0
            activeIndex = -1
            synth.stopAll()
        }
        .onDisappear {
            playing = false
            synth.stopAll()
        }
    }

    /// 重置指纹：曲目+设置指纹 + 模拟塔本身的廉价特征
    /// （设置先变、塔后到时，塔到达再重置一次，不在旧塔
    /// 上续播到新塔）。
    private var resetFingerprint: String {
        guard let sim = simulation else { return resetKey + "|none" }
        return resetKey + "|\(sim.totalTicks)|\(sim.blocks.count)"
            + "|\(sim.sizeX)x\(sim.sizeY)x\(sim.sizeZ)"
            + "|\(sim.syntax)|\(sim.layout)"
    }

    private func advance() {
        guard playing, let sim = simulation else { return }
        tickFloat = min(Double(sim.totalTicks),
                        tickFloat + (1.0 / 30.0) * 20 * speed)
        var next = activeIndex + 1
        while next < sim.blocks.count
            && Double(sim.blocks[next].tick) <= tickFloat {
            activeIndex = sim.blocks[next].index
            for ev in sim.blocks[next].notes { play(ev) }
            next += 1
        }
        if tickFloat >= Double(sim.totalTicks) { playing = false }
    }

    private func play(_ ev: NoteEvent) {
        let instrument: NBInstrument
        switch ev.sound {
        case .harp: instrument = .harp
        case .bass: instrument = .bass
        case .guitar: instrument = .guitar
        case .flute: instrument = .flute
        case .bell: instrument = .bell
        case .drums: instrument = .forDrumPitch(ev.midi)
        }
        synth.play(instrument: instrument,
                   pitch: min(127, max(0, ev.midi)),
                   velocity: Int(ev.volume * 127),
                   gain: Float(min(1, max(0, ev.volume))),
                   channel: min(15, max(0, ev.channel)))
    }

    private func pill(_ label: String, primary: Bool = false,
                      selected: Bool = false,
                      action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 12,
                              weight: primary || selected
                                  ? .bold : .regular))
                .foregroundStyle(primary ? pal.onAccent : pal.text)
                .padding(.horizontal, 12).padding(.vertical, 7)
                .background(
                    primary ? pal.accent
                        : selected ? pal.panelAlt : pal.panelAlt.opacity(0.6),
                    in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private func commandBox(_ sim: Simulation) -> some View {
        let active = activeIndex >= 0 && activeIndex < sim.blocks.count
            ? sim.blocks[activeIndex] : nil
        return VStack(alignment: .leading, spacing: 4) {
            Text(active.map {
                "当前命令 #\($0.index + 1) · tick \($0.tick)"
                    + " · (\($0.x), \($0.y), \($0.z))"
            } ?? "当前命令：按按钮开始模拟")
                .font(.system(size: 11)).tracking(1)
                .foregroundStyle(pal.secondary)
            Text(active?.command ?? "—")
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(pal.text)
                .lineLimit(3)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(pal.panelAlt,
                    in: RoundedRectangle(cornerRadius: 14))
    }

    private func tower3D(_ sim: Simulation) -> some View {
        Canvas { context, size in
            let cx = Double(sim.sizeX) / 2
            let cz = Double(sim.sizeZ) / 2
            let cy = Double(sim.sizeY) / 2
            let extent = max(4.0, Double(max(sim.sizeX,
                                             max(sim.sizeY, sim.sizeZ))))
            let scale = min(size.width, size.height) / extent * 0.92 * zoom
            let cosY = cos(yaw), sinY = sin(yaw)
            let cosP = cos(pitch), sinP = sin(pitch)
            func project(_ x: Double, _ y: Double,
                         _ z: Double) -> (CGPoint, Double) {
                let dx = x - cx, dy = y - cy, dz = z - cz
                let rx = dx * cosY - dz * sinY
                let rz = dx * sinY + dz * cosY
                let ry = dy * cosP - rz * sinP
                let depth = dy * sinP + rz * cosP
                let persp = 1.0 / (1.0 + depth * 0.012)
                return (CGPoint(x: size.width / 2 + rx * scale * persp,
                                y: size.height / 2 - ry * scale * persp),
                        depth)
            }
            let grid = pal.isDark
                ? Color.white.opacity(0.10) : Color.black.opacity(0.10)
            for i in 0...sim.sizeX {
                var path = Path()
                path.move(to: project(Double(i), 0, 0).0)
                path.addLine(to: project(Double(i), 0,
                                         Double(sim.sizeZ)).0)
                context.stroke(path, with: .color(grid), lineWidth: 1)
            }
            for i in 0...sim.sizeZ {
                var path = Path()
                path.move(to: project(0, 0, Double(i)).0)
                path.addLine(to: project(Double(sim.sizeX), 0,
                                         Double(i)).0)
                context.stroke(path, with: .color(grid), lineWidth: 1)
            }
            struct Face {
                var depth: Double
                var points: [CGPoint]
                var color: Color
                var stroke: Bool
            }
            var faces: [Face] = []
            let stride = max(1, sim.blocks.count / 2200)
            func addCube(_ x: Int, _ y: Int, _ z: Int,
                         _ base: Color, _ stroke: Bool) {
                let corners: [(Double, Double, Double)] = [
                    (0, 0, 0), (1, 0, 0), (1, 1, 0), (0, 1, 0),
                    (0, 0, 1), (1, 0, 1), (1, 1, 1), (0, 1, 1),
                ]
                let faceIdx = [
                    [3, 2, 6, 7], [0, 1, 5, 4], [0, 1, 2, 3],
                    [4, 5, 6, 7], [0, 4, 7, 3], [1, 5, 6, 2],
                ]
                let shades = [1.0, 0.45, 0.72, 0.85, 0.6, 0.78]
                let projected = corners.map {
                    project(Double(x) + $0.0, Double(y) + $0.1,
                            Double(z) + $0.2)
                }
                for (fi, idx) in faceIdx.enumerated() {
                    let pts = idx.map { projected[$0].0 }
                    let cross = (pts[1].x - pts[0].x)
                        * (pts[2].y - pts[0].y)
                        - (pts[1].y - pts[0].y) * (pts[2].x - pts[0].x)
                    if fi != 0 && cross <= 0 { continue }
                    let depth = idx.map { projected[$0].1 }
                        .reduce(0, +) / 4
                    faces.append(Face(
                        depth: depth, points: pts,
                        color: base.opacity(shades[fi]),
                        stroke: stroke))
                }
            }
            for block in sim.blocks {
                if block.index % stride != 0
                    && block.index != activeIndex { continue }
                let base: Color
                if block.index == activeIndex {
                    base = .white
                } else if Double(block.tick) <= tickFloat
                            && activeIndex >= 0 {
                    base = pal.isDark ? Color(white: 0.23)
                        : Color(white: 0.79)
                } else if block.blockName.contains("chain") {
                    base = pal.isDark ? Color(white: 0.48)
                        : Color(white: 0.56)
                } else {
                    base = pal.isDark ? Color(white: 0.85)
                        : Color(white: 0.35)
                }
                addCube(block.x, block.y, block.z, base,
                        block.index == activeIndex)
            }
            addCube(sim.buttonX, sim.buttonY, sim.buttonZ,
                    Color(red: 0.78, green: 0.36, blue: 0.36), false)
            faces.sort { $0.depth > $1.depth }
            for face in faces {
                var path = Path()
                path.move(to: face.points[0])
                for point in face.points.dropFirst() {
                    path.addLine(to: point)
                }
                path.closeSubpath()
                context.fill(path, with: .color(face.color))
                if face.stroke {
                    context.stroke(
                        path,
                        with: .color(Color(red: 0.78, green: 0.36,
                                           blue: 0.36)),
                        lineWidth: 2)
                }
            }
        }
        .frame(height: 240)
        .background(pal.isDark ? Color(white: 0.06)
                        : Color(white: 0.95),
                    in: RoundedRectangle(cornerRadius: 14))
        .gesture(
            DragGesture()
                .onChanged { value in
                    yaw += (value.translation.width - lastDrag.width)
                        * 0.008
                    pitch = min(1.35, max(0.08, pitch
                        + (value.translation.height - lastDrag.height)
                            * 0.008))
                    lastDrag = value.translation
                }
                .onEnded { _ in lastDrag = .zero }
        )
        .simultaneousGesture(
            MagnifyGesture()
                .onChanged { value in
                    zoom = min(4, max(0.35,
                                      lastZoom * value.magnification))
                }
                .onEnded { _ in lastZoom = zoom }
        )
    }
}
