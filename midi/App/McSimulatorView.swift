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
    @State private var showFull = false
    private let timer = Timer.publish(every: 1.0 / 30.0, on: .main,
                                      in: .common).autoconnect()

    var body: some View {
        ModuleCard(number: "09", title: "MC 模拟器", pal: pal,
                   entranceIndex: entranceIndex) {
            if let sim = simulation {
                VStack(alignment: .leading, spacing: 10) {
                    Text("\(sim.syntax.label) · 占地 \(sim.sizeX)×\(sim.sizeZ)"
                         + " · 高 \(sim.sizeY) 层 · \(sim.blocks.count) 块"
                         + " · \(sim.totalTicks / 20) 秒")
                        .font(.system(size: 11)).tracking(1)
                        .foregroundStyle(pal.secondary)
                    tower3D(sim)
                    HStack(spacing: 8) {
                        Text("拖动旋转 · 双指缩放 · 红块=按钮 · 亮块=当前触发")
                            .font(.system(size: 11))
                            .foregroundStyle(pal.faint)
                        Spacer(minLength: 0)
                        pill("全屏") { showFull = true }
                    }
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
                        Spacer(minLength: 0)
                    }
                    // 倍速单独一行：旧版 7 胶囊一行窄屏溢出裁切
                    HStack(spacing: 8) {
                        Text("倍速").font(.system(size: 11))
                            .foregroundStyle(pal.faint)
                        ForEach([0.5, 1.0, 1.5, 2.0], id: \.self) { s in
                            pill("\(s)×", selected: speed == s) {
                                speed = s
                            }
                        }
                        Spacer(minLength: 0)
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
                            .tint(pal.controlTint)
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
        .fullScreenCover(isPresented: $showFull) {
            if let sim = simulation {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("MC 模拟器 · 全屏")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(pal.text)
                        Spacer()
                        pill("退出全屏") { showFull = false }
                    }
                    tower3D(sim, full: true)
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
                        Spacer(minLength: 0)
                    }
                    commandBox(sim)
                }
                .padding(14)
                .frame(maxWidth: .infinity, maxHeight: .infinity,
                       alignment: .topLeading)
                .background(pal.isDark ? Color(white: 0.05)
                            : Color(white: 0.96))
            }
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

    private func tower3D(_ sim: Simulation,
                         full: Bool = false) -> some View {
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
            // 天空渐变（MC 实体感）：深色夜空 / 浅色莫奈蓝天
            let skyTop = pal.isDark
                ? Color(red: 0.04, green: 0.06, blue: 0.14)
                : Color(red: 0.55, green: 0.72, blue: 0.90)
            let skyBot = pal.isDark
                ? Color(red: 0.16, green: 0.24, blue: 0.38)
                : Color(red: 0.88, green: 0.93, blue: 0.97)
            context.fill(Path(CGRect(origin: .zero, size: size)),
                         with: .linearGradient(
                            Gradient(colors: [skyTop, skyBot]),
                            startPoint: .zero,
                            endPoint: CGPoint(x: 0, y: size.height)))
            // 地面：占地外扩 3 格填充 + 网格（草地灰绿/夜地面）
            let margin = 3.0
            var ground = Path()
            ground.move(to: project(-margin, 0, -margin).0)
            ground.addLine(to: project(Double(sim.sizeX) + margin,
                                       0, -margin).0)
            ground.addLine(to: project(Double(sim.sizeX) + margin,
                                       0, Double(sim.sizeZ) + margin).0)
            ground.addLine(to: project(-margin, 0,
                                       Double(sim.sizeZ) + margin).0)
            ground.closeSubpath()
            context.fill(ground, with: .color(pal.isDark
                ? Color(red: 0.10, green: 0.16, blue: 0.11)
                : Color(red: 0.45, green: 0.62, blue: 0.38)))
            let grid = Color.white.opacity(pal.isDark ? 0.14 : 0.28)
            for i in -3...(sim.sizeX + 3) {
                var path = Path()
                path.move(to: project(Double(i), 0, -margin).0)
                path.addLine(to: project(Double(i), 0,
                                         Double(sim.sizeZ) + margin).0)
                context.stroke(path, with: .color(grid), lineWidth: 1)
            }
            for i in -3...(sim.sizeZ + 3) {
                var path = Path()
                path.move(to: project(-margin, 0, Double(i)).0)
                path.addLine(to: project(Double(sim.sizeX) + margin,
                                         0, Double(i)).0)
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
                // 方向光照：顶最亮、南/东次之、北/西暗、底最暗
                let shades = [1.12, 0.42, 0.68, 0.95, 0.58, 0.86]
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
                // MC 实体材质：命令块橙、连锁块青绿；
                // 逐 tick 点亮：当前块亮黄白、刚触发 12 tick
                // 内余辉渐衰、已触发去饱和变暗、未触发原色
                let material: (Double, Double, Double) =
                    block.blockName.contains("chain")
                    ? (0.16, 0.55, 0.47) : (0.85, 0.51, 0.17)
                let age = tickFloat - Double(block.tick)
                let base: Color
                if block.index == activeIndex {
                    base = Color(red: 1, green: 0.95, blue: 0.75)
                } else if activeIndex >= 0, age >= 0, age < 12 {
                    let glow = (1 - age / 12) * 0.75
                    base = Color(
                        red: material.0 + (1 - material.0) * glow,
                        green: material.1 + (0.95 - material.1) * glow,
                        blue: material.2 + (0.75 - material.2) * glow)
                } else if Double(block.tick) <= tickFloat
                            && activeIndex >= 0 {
                    let grey = (material.0 + material.1
                                + material.2) / 3
                    base = Color(
                        red: (material.0 * 0.45 + grey * 0.55) * 0.62,
                        green: (material.1 * 0.45 + grey * 0.55) * 0.62,
                        blue: (material.2 * 0.45 + grey * 0.55) * 0.62)
                } else {
                    base = Color(red: material.0, green: material.1,
                                 blue: material.2)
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
                // 实体描边 + 内嵌面板线（命令方块纹理感）；
                // 面太小跳过内嵌保帧率
                context.stroke(path,
                               with: .color(Color.black.opacity(0.30)),
                               lineWidth: 1)
                let cxp = face.points.map(\.x).reduce(0, +)
                    / Double(face.points.count)
                let cyp = face.points.map(\.y).reduce(0, +)
                    / Double(face.points.count)
                let spread = face.points.map {
                    hypot($0.x - cxp, $0.y - cyp)
                }.max() ?? 0
                if spread > 9 {
                    var inner = Path()
                    for (i, pt) in face.points.enumerated() {
                        let ip = CGPoint(
                            x: cxp + (pt.x - cxp) * 0.58,
                            y: cyp + (pt.y - cyp) * 0.58)
                        if i == 0 { inner.move(to: ip) }
                        else { inner.addLine(to: ip) }
                    }
                    inner.closeSubpath()
                    context.stroke(
                        inner,
                        with: .color(Color.black.opacity(0.35)),
                        lineWidth: 1)
                }
                if face.stroke {
                    context.stroke(
                        path,
                        with: .color(Color(red: 0.78, green: 0.36,
                                           blue: 0.36)),
                        lineWidth: 2)
                }
            }
        }
        .frame(maxHeight: full ? .infinity : 240)
        .frame(height: full ? nil : 240)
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
