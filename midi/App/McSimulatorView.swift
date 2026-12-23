import SwiftUI
import Combine

/// 最新塔持有者（引用类型）：Timer sink 闭包捕获的是
/// struct 副本，let simulation 会停在订阅时刻的旧塔；
/// @State 持有 holder、body 每帧刷新 holder.sim，时钟
/// advance 永远读最新塔。10 工坊 3D 同法（各自 holder）。
final class McSimLatest {
    var sim: Simulation?
    /// 表面块缓存（只渲染表面）：按塔摘要+块数失效，
    /// 每帧旋转不重建全占位集（大塔 15 万块）。
    var surfaceKey: String = ""
    var surfaceBlocks: [SimBlock] = []
}

/// 塔内容廉价摘要（FNV-1a）：按钮坐标 + 首尾及抽样
/// （≤65 块）的坐标/tick/方块名/命令全混入。重置指纹
/// 只看尺寸/块数时，同特征换塔不触发重置、旧状态串
/// 新塔；摘要把块位置与命令纳入，碰撞只剩抽样外差异。
func mcTowerDigest(_ sim: Simulation) -> UInt64 {
    var h: UInt64 = 1469598103934665603
    func mix(_ v: UInt64) {
        h ^= v
        h &*= 1099511628211
    }
    func mixInt(_ v: Int) { mix(UInt64(bitPattern: Int64(v))) }
    func mixBlock(_ b: SimBlock) {
        mixInt(b.index); mixInt(b.x); mixInt(b.y); mixInt(b.z)
        mixInt(b.tick)
        for scalar in b.blockName.unicodeScalars {
            mix(UInt64(scalar.value))
        }
        mix(0xFF)
        for scalar in b.command.unicodeScalars {
            mix(UInt64(scalar.value))
        }
        mix(0xFE)
    }
    mixInt(sim.buttonX); mixInt(sim.buttonY); mixInt(sim.buttonZ)
    let n = sim.blocks.count
    if n > 0 {
        let step = max(1, n / 64)
        var i = 0
        while i < n {
            mixBlock(sim.blocks[i])
            i += step
        }
        mixBlock(sim.blocks[n - 1])
    }
    return h
}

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
    // 视角 = 基准值 + 进行中手势量（@GestureState 手势
    // 结束/被系统取消都自动复位）：旧版 lastDrag/lastZoom
    // 只在 onEnded 复位，取消残留致下次拖动跳变。
    @State private var baseYaw: Double = 0.7
    @State private var basePitch: Double = 0.55
    @State private var baseZoom: Double = 1
    @GestureState private var dragOffset: CGSize = .zero
    @GestureState private var magnify: CGFloat = 1
    private var yaw: Double {
        baseYaw + Double(dragOffset.width) * 0.008
    }
    private var pitch: Double {
        min(1.35, max(0.08,
                      basePitch + Double(dragOffset.height) * 0.008))
    }
    private var zoom: Double {
        min(4, max(0.35, baseZoom * Double(magnify)))
    }
    // @State 持有：struct 重建不换合成器，旧声部不 orphan
    @State private var synth = NoteBlockSynth()
    @State private var showFull = false
    @State private var latest = McSimLatest()
    /// 30Hz 时钟按需启停（同 10）：只在播放时订阅，
    /// 静止/无曲/滚出屏外不唤醒。旧版 autoconnect 常驻。
    @State private var clock: AnyCancellable? = nil
    @State private var lastAdvance: Date? = nil

    // 立方体拓扑/光照/材质常量（提 static 免每块每帧
    // 分配；光照系数与材质色与 10 工坊 3D 逐项一致：
    // 顶1.0/底0.5/南北0.8/东西0.6，命令橙/连锁青/
    // 循环紫/石按钮灰）。
    private static let cubeCorners: [(Double, Double, Double)] = [
        (0, 0, 0), (1, 0, 0), (1, 1, 0), (0, 1, 0),
        (0, 0, 1), (1, 0, 1), (1, 1, 1), (0, 1, 1),
    ]
    private static let cubeFaceIdx = [
        [3, 2, 6, 7], [0, 1, 5, 4], [0, 1, 2, 3],
        [4, 5, 6, 7], [0, 4, 7, 3], [1, 5, 6, 2],
    ]
    private static let faceShades = [1.0, 0.5, 0.8, 0.8, 0.6, 0.6]
    private static let neighborOffsets: [(Int, Int, Int)] = [
        (0, 1, 0), (0, -1, 0), (0, 0, -1),
        (0, 0, 1), (-1, 0, 0), (1, 0, 0),
    ]
    private static let materials: [(Double, Double, Double)] = [
        (0.85, 0.50, 0.20), (0.37, 0.61, 0.56),
        (0.48, 0.31, 0.65),
    ]
    private static let buttonRGB = (0.55, 0.55, 0.55)

    private static func packCell(_ x: Int, _ y: Int,
                                 _ z: Int) -> Int64 {
        (Int64(x + 524288) << 42) | (Int64(y + 524288) << 21)
            | Int64(z + 524288)
    }

    var body: some View {
        latest.sim = simulation
        return ModuleCard(number: "09", title: "MC 模拟器", pal: pal,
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
                        Text("拖动旋转 · 双指缩放 · 灰块=石按钮 · 亮块=当前触发")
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
        .onChange(of: playing) { _, _ in syncClock() }
        .onChange(of: resetFingerprint) { _, _ in
            latest.sim = simulation
            playing = false
            tickFloat = 0
            activeIndex = -1
            synth.stopAll()
            clock?.cancel()
            clock = nil
            lastAdvance = nil
        }
        .onDisappear {
            playing = false
            synth.stopAll()
            clock?.cancel()
            clock = nil
            lastAdvance = nil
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
            + "|\(mcTowerDigest(sim))"
    }

    private func syncClock() {
        if playing {
            guard clock == nil else { return }
            lastAdvance = nil
            clock = Timer.publish(every: 1.0 / 30.0, on: .main,
                                  in: .common)
                .autoconnect()
                .sink { _ in advance() }
        } else {
            clock?.cancel()
            clock = nil
            lastAdvance = nil
        }
    }

    private func advance() {
        // 读 holder 最新塔（闭包捕获的 struct 里
        // simulation 是订阅时刻旧值，换塔不串旧塔）。
        guard playing, let sim = latest.sim else { return }
        // 墙钟 dt 推进：掉帧/卡顿不慢放、不与音频漂移；
        // dt 钳 0.25s 防长卡后一帧齐发大批音符。
        let now = Date()
        let dt = lastAdvance.map {
            min(0.25, max(0, now.timeIntervalSince($0)))
        } ?? (1.0 / 30.0)
        lastAdvance = now
        tickFloat = min(Double(sim.totalTicks),
                        tickFloat + dt * 20 * speed)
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
            // 真针孔式透视：相机距塔心 camDist，persp =
            // camDist/(camDist+depth)。旧版 1/(1+depth*0.012)
            // 在 depth≤-83（塔任一维≳167 格）分母过零，
            // 角点翻转/无限放大。camDist 随 extent 放大
            // （≥2.2 倍，|depth|≤~0.71extent 分母恒正），
            // 再钳分母下限兜底地面外扩角点。
            let camDist = max(80.0, extent * 2.2)
            func project(_ x: Double, _ y: Double,
                         _ z: Double) -> (CGPoint, Double) {
                let dx = x - cx, dy = y - cy, dz = z - cz
                let rx = dx * cosY - dz * sinY
                let rz = dx * sinY + dz * cosY
                let ry = dy * cosP - rz * sinP
                let depth = dy * sinP + rz * cosP
                let persp = camDist
                    / max(camDist * 0.25, camDist + depth)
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
            let gridStepX = max(1, (sim.sizeX + 6) / 60)
            for i in stride(from: -3, through: sim.sizeX + 3,
                            by: gridStepX) {
                var path = Path()
                path.move(to: project(Double(i), 0, -margin).0)
                path.addLine(to: project(Double(i), 0,
                                         Double(sim.sizeZ) + margin).0)
                context.stroke(path, with: .color(grid), lineWidth: 1)
            }
            let gridStepZ = max(1, (sim.sizeZ + 6) / 60)
            for i in stride(from: -3, through: sim.sizeZ + 3,
                            by: gridStepZ) {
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
            faces.reserveCapacity(4096)
            // 只渲染表面（预览一一对应）：先按全占位集
            // 筛表面块（六邻居任一为空，按钮占位），内部
            // 块永不绘制；预算抽稀只在表面块里抽，不再
            // 随机抽到内部块挖洞。计数仍是 sim.blocks
            // 全量，与导出同源不受渲染裁剪影响。
            let surfaceKey = "\(sim.blocks.count)"
                + "|\(sim.sizeX)x\(sim.sizeY)x\(sim.sizeZ)"
                + "|\(mcTowerDigest(sim))"
            if latest.surfaceKey != surfaceKey {
                var occupiedCells = Set<Int64>()
                occupiedCells.reserveCapacity(
                    sim.blocks.count + 1)
                for block in sim.blocks {
                    occupiedCells.insert(
                        McSimulatorModule.packCell(
                            block.x, block.y, block.z))
                }
                occupiedCells.insert(McSimulatorModule.packCell(
                    sim.buttonX, sim.buttonY, sim.buttonZ))
                latest.surfaceBlocks = sim.blocks.filter { block in
                    McSimulatorModule.neighborOffsets
                        .contains { n in
                            !occupiedCells.contains(
                                McSimulatorModule.packCell(
                                    block.x + n.0,
                                    block.y + n.1,
                                    block.z + n.2))
                        }
                }
                latest.surfaceKey = surfaceKey
            }
            var surfaceBlocks = latest.surfaceBlocks
            if activeIndex >= 0,
               activeIndex < sim.blocks.count,
               !surfaceBlocks.contains(
                   where: { $0.index == activeIndex }) {
                surfaceBlocks.append(sim.blocks[activeIndex])
            }
            // ceil 真封顶：表面块超 2200 时按表面序号抽稀。
            let drawStride = max(
                1, (surfaceBlocks.count + 2199) / 2200)
            var drawnBlocks: [SimBlock] = []
            drawnBlocks.reserveCapacity(
                min(surfaceBlocks.count, 2201))
            for (order, block) in surfaceBlocks.enumerated()
            where order % drawStride == 0
                || block.index == activeIndex {
                drawnBlocks.append(block)
            }
            // 本帧实际绘制块占位集：隐藏面只在相邻块也
            // 被画时剔除（抽稀跳过的邻块不遮挡，剔了
            // 会挖洞透视）。
            var drawnCells = Set<Int64>()
            drawnCells.reserveCapacity(drawnBlocks.count)
            for block in drawnBlocks {
                drawnCells.insert(McSimulatorModule.packCell(
                    block.x, block.y, block.z))
            }
            func addCube(_ x: Int, _ y: Int, _ z: Int,
                         _ base: (Double, Double, Double),
                         _ stroke: Bool, cullHidden: Bool) {
                let projected = McSimulatorModule.cubeCorners.map {
                    project(Double(x) + $0.0, Double(y) + $0.1,
                            Double(z) + $0.2)
                }
                for (fi, idx) in McSimulatorModule.cubeFaceIdx
                    .enumerated() {
                    // 隐藏面剔除：相邻格有绘制块，此面
                    // 被完全遮挡（密塔内部面不再透出）。
                    if cullHidden {
                        let n = McSimulatorModule
                            .neighborOffsets[fi]
                        if drawnCells.contains(
                            McSimulatorModule.packCell(
                                x + n.0, y + n.1, z + n.2)) {
                            continue
                        }
                    }
                    let pts = idx.map { projected[$0].0 }
                    let cross = (pts[1].x - pts[0].x)
                        * (pts[2].y - pts[0].y)
                        - (pts[1].y - pts[0].y) * (pts[2].x - pts[0].x)
                    if fi != 0 && cross <= 0 { continue }
                    var depth = 0.0
                    for i in idx { depth += projected[i].1 }
                    depth /= 4
                    // RGB 真乘法光照（同 10 系数）：旧版
                    // base.opacity(shade) 拿透明度冒充
                    // 明暗，侧/底面半透明透视后块。
                    let sh = McSimulatorModule.faceShades[fi]
                    faces.append(Face(
                        depth: depth, points: pts,
                        color: Color(
                            red: min(1, base.0 * sh),
                            green: min(1, base.1 * sh),
                            blue: min(1, base.2 * sh)),
                        stroke: stroke))
                }
            }
            for block in drawnBlocks {
                // MC 实体材质（同 10）：命令橙、连锁青、
                // 循环紫；逐 tick 点亮：当前块亮黄白、
                // 刚触发 12 tick 内余辉渐衰、已触发去
                // 饱和变暗、未触发原色
                let kind = block.blockName.contains("repeating")
                    ? 2 : block.blockName.contains("chain") ? 1 : 0
                let material = McSimulatorModule.materials[kind]
                let age = tickFloat - Double(block.tick)
                let base: (Double, Double, Double)
                if block.index == activeIndex {
                    base = (1, 0.95, 0.75)
                } else if activeIndex >= 0, age >= 0, age < 12 {
                    let glow = (1 - age / 12) * 0.75
                    base = (material.0 + (1 - material.0) * glow,
                            material.1 + (0.95 - material.1) * glow,
                            material.2 + (0.75 - material.2) * glow)
                } else if Double(block.tick) <= tickFloat
                            && activeIndex >= 0 {
                    let grey = (material.0 + material.1
                                + material.2) / 3
                    base = ((material.0 * 0.45 + grey * 0.55) * 0.62,
                            (material.1 * 0.45 + grey * 0.55) * 0.62,
                            (material.2 * 0.45 + grey * 0.55) * 0.62)
                } else {
                    base = material
                }
                addCube(block.x, block.y, block.z, base,
                        block.index == activeIndex,
                        cullHidden: true)
            }
            addCube(sim.buttonX, sim.buttonY, sim.buttonZ,
                    McSimulatorModule.buttonRGB, false,
                    cullHidden: false)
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
                var sumX = 0.0, sumY = 0.0
                for pt in face.points {
                    sumX += Double(pt.x)
                    sumY += Double(pt.y)
                }
                let cxp = sumX / Double(face.points.count)
                let cyp = sumY / Double(face.points.count)
                var spread = 0.0
                for pt in face.points {
                    spread = max(spread, hypot(
                        Double(pt.x) - cxp, Double(pt.y) - cyp))
                }
                if spread > 9 {
                    var inner = Path()
                    for (i, pt) in face.points.enumerated() {
                        let ip = CGPoint(
                            x: cxp + (Double(pt.x) - cxp) * 0.58,
                            y: cyp + (Double(pt.y) - cyp) * 0.58)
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
                        with: .color(Color(red: 0.85, green: 0.25,
                                           blue: 0.25)),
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
                .updating($dragOffset) { value, state, _ in
                    state = value.translation
                }
                .onEnded { value in
                    baseYaw += Double(value.translation.width)
                        * 0.008
                    basePitch = min(1.35, max(0.08, basePitch
                        + Double(value.translation.height)
                            * 0.008))
                }
        )
        .simultaneousGesture(
            MagnifyGesture()
                .updating($magnify) { value, state, _ in
                    state = value.magnification
                }
                .onEnded { value in
                    baseZoom = min(4, max(0.35, baseZoom
                        * Double(value.magnification)))
                }
        )
    }
}
