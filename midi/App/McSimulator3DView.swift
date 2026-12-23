import SwiftUI

/// 工坊 3D 强化（第一人称漫游，独立文件，只新建不改
/// McSimulatorView）：10 编号模块——站在塔外第一人称走动看
/// 命令方块塔：左下虚拟摇杆平移、拖动画布转视角、右下按住
/// 前进/后退/升/降、点选命令方块（或红按钮）在下方显示其
/// 真实命令文本（可选中复制），可飞到此块。
/// 坐标口径与 McSimulatorView/MusicExporter.buildSimulation
/// 完全一致：方块 (x,y,z) 占 [x,x+1]×[y,y+1]×[z,z+1]，
/// y 向上，index 即链序。与安卓 McSimulator3D.kt 同数学、
/// 同常量（视距 30 / 点选 48 / 候选上限 1800 / 近平面
/// 0.12 / 速度 7 格每秒 / 焦距=高×0.85）。
///
/// 渲染：SwiftUI Canvas 自绘透视投影 + 近平面裁剪 + 背面
/// 剔除 + 画家算法 + 距离雾化，黑白灰玻璃（命令块浅、
/// 连锁深、按钮红、选中白+红描边）。性能克制：空间哈希只查
/// 视距内方块、候选超上限抽稀（选中块恒画）、移动时钟仅在
/// 有输入时推进（同 McSimulatorView 的 30Hz Timer）。
/// 无碰撞（可穿墙飞），避免密塔内卡死；眼位钳在塔外扩 40 格内。
///
/// 接入（与 McSimulatorModule 同签名）：
///  McSimulator3DModule(simulation: store.simulation,
///                      resetKey: estimateKey, pal: pal,
///                      entranceIndex: 8)
struct McSimulator3DModule: View {
    let simulation: Simulation?
    /// 曲目+设置指纹（工坊 estimateKey）：变化即复位视角
    /// 与选中，旧塔状态不串新塔（同 McSimulatorModule）。
    var resetKey = ""
    let pal: Palette
    var entranceIndex = 8

    @State private var showFull = false

    var body: some View {
        ModuleCard(number: "10", title: "工坊 3D 漫游", pal: pal,
                   entranceIndex: entranceIndex) {
            if let sim = simulation {
                McSimulator3DContent(sim: sim, resetKey: resetKey,
                                     pal: pal,
                                     onToggleFull: { showFull = true })
            } else {
                Text("选曲解析后，这里第一人称走进命令方块塔，"
                     + "点选任意方块看它的命令。")
                    .font(.system(size: 12))
                    .foregroundStyle(pal.secondary)
            }
        }
        .fullScreenCover(isPresented: $showFull) {
            if let sim = simulation {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("工坊 3D 漫游 · 全屏")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(pal.text)
                        Spacer()
                        Button("退出全屏") { showFull = false }
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(pal.text)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(pal.barGlass, in: Capsule())
                    }
                    McSimulator3DContent(sim: sim, resetKey: resetKey,
                                         pal: pal, full: true)
                }
                .padding(14)
                .frame(maxWidth: .infinity, maxHeight: .infinity,
                       alignment: .topLeading)
                .background(pal.isDark ? Color(white: 0.05)
                            : Color(white: 0.96))
            }
        }
    }
}

// MARK: - 常量（与安卓 McSimulator3D.kt 逐项一致）

private let fpViewRadius = 30.0
private let fpPickRadius = 48.0
private let fpMaxCubes = 1800
private let fpNear = 0.12
private let fpSpeed = 7.0
private let fpLookSens = 0.005
private let fpPitchMax = 1.45
private let fpFocalK = 0.85

/// 空间哈希（格长 16）：整塔再大，每帧/每次点选只碰眼位
/// 附近桶，不全表扫描。chain 判定一并预计算。
private final class FpSpatialIndex {
    let isChain: [Bool]
    private var buckets: [Int64: [Int]] = [:]

    init(sim: Simulation) {
        isChain = sim.blocks.map { $0.blockName.contains("chain") }
        for (i, b) in sim.blocks.enumerated() {
            let key = Self.key(Self.cell(b.x), Self.cell(b.y),
                               Self.cell(b.z))
            buckets[key, default: []].append(i)
        }
    }

    func query(x: Double, y: Double, z: Double,
               radius: Double) -> [Int] {
        var out: [Int] = []
        let x0 = Self.cell(Int(floor(x - radius)))
        let x1 = Self.cell(Int(floor(x + radius)))
        let y0 = Self.cell(Int(floor(y - radius)))
        let y1 = Self.cell(Int(floor(y + radius)))
        let z0 = Self.cell(Int(floor(z - radius)))
        let z1 = Self.cell(Int(floor(z + radius)))
        for cx in x0...x1 {
            for cy in y0...y1 {
                for cz in z0...z1 {
                    if let arr = buckets[Self.key(cx, cy, cz)] {
                        out.append(contentsOf: arr)
                    }
                }
            }
        }
        return out
    }

    private static func cell(_ v: Int) -> Int {
        v >= 0 ? v / 16 : -((-v + 15) / 16)
    }

    private static func key(_ cx: Int, _ cy: Int,
                            _ cz: Int) -> Int64 {
        (Int64(cx + 2048) << 42) | (Int64(cy + 2048) << 21)
            | Int64(cz + 2048)
    }
}

/// 第一人称漫游内容：相机/摇杆/按住键/选中状态全在本视图，
/// 朝向约定与安卓一致：yaw=0 朝 +Z，增大向右转（朝 -X）；
/// pitch>0 抬头。前向 f=(-sinYaw·cosPitch, sinPitch,
/// cosYaw·cosPitch)，右向 r=(-cosYaw,0,-sinYaw)，上向 u=r×f。
/// selected：nil 无选中，-1 红按钮，>=0 为 SimBlock.index。
private struct McSimulator3DContent: View {
    let sim: Simulation
    let resetKey: String
    let pal: Palette
    var full = false
    var onToggleFull: (() -> Void)? = nil

    @State private var eyeX: Double
    @State private var eyeY: Double
    @State private var eyeZ: Double
    @State private var yaw: Double
    @State private var pitch: Double
    @State private var joyX: Double = 0
    @State private var joyY: Double = 0
    @State private var holdFwd = false
    @State private var holdBack = false
    @State private var holdUp = false
    @State private var holdDown = false
    @State private var selected: Int? = nil
    @State private var index: FpSpatialIndex
    @State private var canvasSize: CGSize = .zero
    @State private var lookLast: CGSize = .zero
    @State private var lookMoved = false
    @State private var lookStart: Date? = nil
    // 逐 tick 点亮（同 09 模拟器口径，无声只点亮）
    @State private var tickPlaying = false
    @State private var tickFloat: Double = 0
    @State private var activeIndex = -1
    @State private var lastTick: Date? = nil
    private let timer = Timer.publish(every: 1.0 / 30.0, on: .main,
                                      in: .common).autoconnect()

    init(sim: Simulation, resetKey: String, pal: Palette,
         full: Bool = false,
         onToggleFull: (() -> Void)? = nil) {
        self.sim = sim
        self.resetKey = resetKey
        self.pal = pal
        self.full = full
        self.onToggleFull = onToggleFull
        let spawn = Self.spawn(sim)
        _eyeX = State(initialValue: spawn.x)
        _eyeY = State(initialValue: spawn.y)
        _eyeZ = State(initialValue: spawn.z)
        _yaw = State(initialValue: spawn.yaw)
        _pitch = State(initialValue: spawn.pitch)
        _index = State(initialValue: FpSpatialIndex(sim: sim))
    }

    /// 出生点：塔正前方（-Z 侧）外，望向塔心。
    private static func spawn(_ sim: Simulation)
        -> (x: Double, y: Double, z: Double,
            yaw: Double, pitch: Double) {
        let dist = max(12.0, Double(max(sim.sizeX, sim.sizeZ)) * 0.9)
        let ex = Double(sim.sizeX) / 2
        let ey = max(3.0, Double(sim.sizeY) * 0.55 + 2)
        let ez = -dist
        let dx = Double(sim.sizeX) / 2 - ex
        let dy = Double(sim.sizeY) / 2 - ey
        let dz = Double(sim.sizeZ) / 2 - ez
        return (ex, ey, ez, atan2(-dx, dz),
                min(fpPitchMax, max(-fpPitchMax,
                                    atan2(dy, hypot(dx, dz)))))
    }

    /// 重置指纹：同 McSimulatorView 口径（曲目+设置+塔特征）。
    private var resetFingerprint: String {
        resetKey + "|\(sim.totalTicks)|\(sim.blocks.count)"
            + "|\(sim.sizeX)x\(sim.sizeY)x\(sim.sizeZ)"
            + "|\(sim.syntax)|\(sim.layout)"
    }

    private var anyInput: Bool {
        joyX != 0 || joyY != 0 || holdFwd || holdBack
            || holdUp || holdDown
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Circle().fill(pal.faint)
                    .frame(width: 6, height: 6)
                Text("\(sim.syntax.label) · 占地 \(sim.sizeX)×\(sim.sizeZ)"
                     + " · 高 \(sim.sizeY) 层 · \(sim.blocks.count) 块")
                    .font(.system(size: 11)).tracking(1)
                    .foregroundStyle(pal.secondary)
                    .lineLimit(1)
                Spacer()
                pill("复位视角") { reset() }
                if !full {
                    pill("全屏") { onToggleFull?() }
                }
            }
            viewport
            // 逐 tick 点亮控制：按按钮从头点亮整条链
            HStack(spacing: 8) {
                pill("按按钮点亮") {
                    tickFloat = 0
                    activeIndex = -1
                    tickPlaying = true
                }
                pill(tickPlaying ? "暂停" : "播放") {
                    if !tickPlaying,
                       tickFloat >= Double(sim.totalTicks) {
                        tickFloat = 0
                        activeIndex = -1
                    }
                    tickPlaying.toggle()
                }
                Text("tick \(Int(tickFloat)) / \(sim.totalTicks)")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(pal.secondary)
                Spacer(minLength: 0)
            }
            Text("左摇杆走动 · 拖动转视角 · 按住前进/后退/升/降"
                 + " · 点选方块看命令 · 红块=按钮")
                .font(.system(size: 11))
                .foregroundStyle(pal.faint)
            selectedInfo
        }
        .onReceive(timer) { _ in advance() }
        .onChange(of: resetFingerprint) { _, _ in
            index = FpSpatialIndex(sim: sim)
            reset()
        }
        .onDisappear {
            clearInput()
            tickPlaying = false
        }
    }

    private func reset() {
        let s = Self.spawn(sim)
        eyeX = s.x; eyeY = s.y; eyeZ = s.z
        yaw = s.yaw; pitch = s.pitch
        selected = nil
        tickPlaying = false
        tickFloat = 0
        activeIndex = -1
        clearInput()
    }

    private func clearInput() {
        joyX = 0; joyY = 0
        holdFwd = false; holdBack = false
        holdUp = false; holdDown = false
        lastTick = nil
    }

    // MARK: 移动

    private func advance() {
        // 逐 tick 点亮推进（20 tick/秒，同 09 模拟器）
        if tickPlaying {
            tickFloat = min(Double(sim.totalTicks),
                            tickFloat + 20.0 / 30.0)
            var next = activeIndex + 1
            while next < sim.blocks.count
                && Double(sim.blocks[next].tick) <= tickFloat {
                activeIndex = sim.blocks[next].index
                next += 1
            }
            if tickFloat >= Double(sim.totalTicks) {
                tickPlaying = false
            }
        }
        guard anyInput else {
            lastTick = nil
            return
        }
        let now = Date()
        let dt = lastTick.map {
            min(0.05, max(0, now.timeIntervalSince($0)))
        } ?? (1.0 / 30.0)
        lastTick = now
        step(dt: dt)
    }

    /// 一帧移动：摇杆 + 按住键合成，水平面内走、升降独立。
    private func step(dt: Double) {
        guard dt > 0 else { return }
        var strafe = joyX
        var forward = joyY + (holdFwd ? 1 : 0) - (holdBack ? 1 : 0)
        let mag = hypot(strafe, forward)
        if mag > 1 {
            strafe /= mag
            forward /= mag
        }
        let vertical = (holdUp ? 1.0 : 0) - (holdDown ? 1.0 : 0)
        let sy = sin(yaw), cy = cos(yaw)
        // 右向 r=(-cy,0,-sy)，水平前向 fh=(-sy,0,cy)
        eyeX = min(Double(sim.sizeX) + 40,
                   max(-40, eyeX + (-cy * strafe - sy * forward)
                       * fpSpeed * dt))
        eyeZ = min(Double(sim.sizeZ) + 40,
                   max(-40, eyeZ + (-sy * strafe + cy * forward)
                       * fpSpeed * dt))
        eyeY = min(Double(sim.sizeY) + 40,
                   max(0.4, eyeY + vertical * fpSpeed * 0.8 * dt))
    }

    /// 飞到选中块前方 6 格并望向它（按钮同理）。
    private func flyToSelected() {
        guard let sel = selected else { return }
        let bx: Int, by: Int, bz: Int
        if sel == -1 {
            bx = sim.buttonX; by = sim.buttonY; bz = sim.buttonZ
        } else if sel >= 0, sel < sim.blocks.count {
            let b = sim.blocks[sel]
            bx = b.x; by = b.y; bz = b.z
        } else {
            return
        }
        let cx = Double(bx) + 0.5
        let cy = Double(by) + 0.5
        let cz = Double(bz) + 0.5
        eyeX = min(Double(sim.sizeX) + 40,
                   max(-40, cx + sin(yaw) * 6))
        eyeZ = min(Double(sim.sizeZ) + 40,
                   max(-40, cz - cos(yaw) * 6))
        eyeY = min(Double(sim.sizeY) + 40, max(0.4, cy + 1))
        let dx = cx - eyeX, dy = cy - eyeY, dz = cz - eyeZ
        yaw = atan2(-dx, dz)
        pitch = min(fpPitchMax, max(-fpPitchMax,
                                    atan2(dy, hypot(dx, dz))))
    }

    // MARK: 点选

    /// 过触点的射线与视距内方块 AABB 求交取最近（按钮一并
    /// 参与）；落空兜底取屏幕距离 30pt 内最近的块心，
    /// 仍无则取消选中。与安卓 pick 同口径。
    private func pick(at tap: CGPoint) {
        let w = Double(canvasSize.width)
        let h = Double(canvasSize.height)
        guard w > 0, h > 0 else { return }
        let sy = sin(yaw), cy = cos(yaw)
        let sp = sin(pitch), cp = cos(pitch)
        let fx = -sy * cp, fy = sp, fz = cy * cp
        let rx = -cy, rz = -sy
        let ux = sy * sp, uy = cp, uz = -cy * sp
        let focal = h * fpFocalK
        let ax = (Double(tap.x) - w / 2) / focal
        let ay = (h / 2 - Double(tap.y)) / focal
        let dx = fx + rx * ax + ux * ay
        let dy = fy + uy * ay
        let dz = fz + rz * ax + uz * ay

        func rayAabb(_ bx: Int, _ by: Int, _ bz: Int) -> Double? {
            var tMin = 0.0
            var tMax = Double.infinity
            let axes: [(Double, Double, Double)] = [
                (eyeX, dx, Double(bx)),
                (eyeY, dy, Double(by)),
                (eyeZ, dz, Double(bz)),
            ]
            for (o, d, lo) in axes {
                if abs(d) < 1e-6 {
                    if o < lo || o > lo + 1 { return nil }
                } else {
                    var t1 = (lo - o) / d
                    var t2 = (lo + 1 - o) / d
                    if t1 > t2 { swap(&t1, &t2) }
                    tMin = max(tMin, t1)
                    tMax = min(tMax, t2)
                    if tMin > tMax { return nil }
                }
            }
            return tMin
        }

        let candidates = index.query(x: eyeX, y: eyeY, z: eyeZ,
                                     radius: fpPickRadius)
        var bestT = Double.infinity
        var best: Int? = nil
        for bi in candidates {
            let b = sim.blocks[bi]
            if let t = rayAabb(b.x, b.y, b.z), t < bestT {
                bestT = t
                best = b.index
            }
        }
        if let t = rayAabb(sim.buttonX, sim.buttonY, sim.buttonZ),
           t < bestT {
            best = -1
        }
        if best == nil {
            var bestDist = 30.0
            for bi in candidates {
                let b = sim.blocks[bi]
                let px = Double(b.x) + 0.5 - eyeX
                let py = Double(b.y) + 0.5 - eyeY
                let pz = Double(b.z) + 0.5 - eyeZ
                let camZ = px * fx + py * fy + pz * fz
                guard camZ > fpNear else { continue }
                let sx = w / 2 + (px * rx + pz * rz) / camZ * focal
                let syPx = h / 2
                    - (px * ux + py * uy + pz * uz) / camZ * focal
                let d = hypot(sx - Double(tap.x),
                              syPx - Double(tap.y))
                if d < bestDist {
                    bestDist = d
                    best = b.index
                }
            }
        }
        selected = best
    }

    // MARK: 视口（画布 + HUD + 摇杆 + 按住键）

    private var viewport: some View {
        GeometryReader { geo in
            ZStack {
                canvas
                hud
                    .frame(maxWidth: .infinity, maxHeight: .infinity,
                           alignment: .topLeading)
                    .padding(8)
                    .allowsHitTesting(false)
                crosshair
                    .allowsHitTesting(false)
                joystick
                    .frame(maxWidth: .infinity, maxHeight: .infinity,
                           alignment: .bottomLeading)
                    .padding(12)
                holdButtons
                    .frame(maxWidth: .infinity, maxHeight: .infinity,
                           alignment: .bottomTrailing)
                    .padding(12)
            }
            .onAppear { canvasSize = geo.size }
            .onChange(of: geo.size) { _, newSize in
                canvasSize = newSize
            }
        }
        .frame(maxHeight: full ? .infinity : 280)
        .frame(height: full ? nil : 280)
        .background(pal.isDark ? Color(white: 0.06)
                        : Color(white: 0.95),
                    in: RoundedRectangle(cornerRadius: 14))
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }

    private var hud: some View {
        let deg = ((yaw * 180 / Double.pi)
            .truncatingRemainder(dividingBy: 360) + 360)
            .truncatingRemainder(dividingBy: 360)
        return Text(String(format: "X %.1f · Y %.1f · Z %.1f · %d°",
                           eyeX, eyeY, eyeZ, Int(deg.rounded())))
            .font(.system(size: 11, design: .monospaced))
            .foregroundStyle(pal.text)
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(pal.barGlass, in: Capsule())
            .overlay(Capsule().stroke(pal.glassHighlight,
                                      lineWidth: 1))
    }

    private var crosshair: some View {
        ZStack {
            Rectangle().frame(width: 14, height: 1.5)
            Rectangle().frame(width: 1.5, height: 14)
        }
        .foregroundStyle(pal.text.opacity(0.75))
    }

    private var joystick: some View {
        ZStack {
            Circle().fill(pal.glassFill)
            Circle().stroke(pal.glassHighlight, lineWidth: 1)
            Circle()
                .fill(pal.barGlass)
                .overlay(Circle().stroke(pal.glassHighlight,
                                         lineWidth: 1))
                .frame(width: 44, height: 44)
                .offset(x: joyX * 34, y: -joyY * 34)
        }
        .frame(width: 112, height: 112)
        .contentShape(Circle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    var dx = (Double(value.location.x) - 56) / 56
                    var dy = (Double(value.location.y) - 56) / 56
                    let mag = hypot(dx, dy)
                    if mag > 1 {
                        dx /= mag
                        dy /= mag
                    }
                    joyX = abs(dx) < 0.08 ? 0 : dx
                    joyY = abs(dy) < 0.08 ? 0 : -dy
                }
                .onEnded { _ in
                    joyX = 0
                    joyY = 0
                }
        )
    }

    private var holdButtons: some View {
        VStack(alignment: .trailing, spacing: 6) {
            HStack(spacing: 6) {
                holdPill("升") { holdUp = $0 }
                holdPill("降") { holdDown = $0 }
            }
            HStack(spacing: 6) {
                holdPill("前进") { holdFwd = $0 }
                holdPill("后退") { holdBack = $0 }
            }
        }
    }

    /// 玻璃胶囊按住按钮：按下置 true、抬起置 false。
    private func holdPill(_ label: String,
                          onHold: @escaping (Bool) -> Void)
        -> some View {
        Text(label)
            .font(.system(size: 12, weight: .bold))
            .foregroundStyle(pal.text)
            .padding(.horizontal, 14).padding(.vertical, 9)
            .background(pal.barGlass, in: Capsule())
            .overlay(Capsule().stroke(pal.glassHighlight,
                                      lineWidth: 1))
            .contentShape(Capsule())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in onHold(true) }
                    .onEnded { _ in onHold(false) }
            )
    }

    private func pill(_ label: String,
                      action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(pal.text)
                .padding(.horizontal, 12).padding(.vertical, 7)
                .background(pal.barGlass, in: Capsule())
                .overlay(Capsule().stroke(pal.glassHighlight,
                                          lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    /// 选中信息：命令方块显示链序/tick/坐标/方块名/命令
    /// 文本（可选中复制），按钮显示触发说明。
    private var selectedInfo: some View {
        let block: SimBlock? = selected.flatMap { sel in
            sel >= 0 && sel < sim.blocks.count ? sim.blocks[sel] : nil
        }
        return VStack(alignment: .leading, spacing: 4) {
            Text(block.map {
                "命令方块 #\($0.index + 1) · tick \($0.tick)"
                    + " · (\($0.x), \($0.y), \($0.z)) · \($0.blockName)"
            } ?? (selected == -1
                ? "按钮 · (\(sim.buttonX), \(sim.buttonY), "
                    + "\(sim.buttonZ))"
                : "未选中方块"))
                .font(.system(size: 11)).tracking(1)
                .foregroundStyle(pal.secondary)
                .lineLimit(1)
            Text(block?.command
                 ?? (selected == -1
                     ? "按此按钮触发整条命令链（回 09 模拟器"
                         + "按「按按钮」试听）。"
                     : "点选画面中任意命令方块，这里显示它的命令。"))
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(pal.text)
                .lineLimit(6)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            if selected != nil {
                HStack(spacing: 6) {
                    pill("飞到此块") { flyToSelected() }
                    pill("清除选中") { selected = nil }
                }
                .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(pal.panelAlt,
                    in: RoundedRectangle(cornerRadius: 14))
    }

    // MARK: 画布（投影/裁剪/拣选手势）

    /// 拖动转视角、轻点拣选（同一手势按位移/时长区分，
    /// 不与摇杆/按钮抢触摸——它们是上层独立视图）。
    private var canvas: some View {
        Canvas { context, size in
            draw(context: context, size: size)
        }
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    if lookStart == nil { lookStart = Date() }
                    let delta = CGSize(
                        width: value.translation.width
                            - lookLast.width,
                        height: value.translation.height
                            - lookLast.height)
                    if hypot(value.translation.width,
                             value.translation.height) > 6 {
                        lookMoved = true
                    }
                    if lookMoved {
                        yaw += Double(delta.width) * fpLookSens
                        pitch = min(fpPitchMax, max(-fpPitchMax,
                            pitch - Double(delta.height)
                                * fpLookSens))
                    }
                    lookLast = value.translation
                }
                .onEnded { value in
                    if !lookMoved,
                       let start = lookStart,
                       Date().timeIntervalSince(start) < 0.5 {
                        pick(at: value.location)
                    }
                    lookLast = .zero
                    lookMoved = false
                    lookStart = nil
                }
        )
    }

    /// 地面网格（近平面裁剪线段）+ 视距内方块面片（近平面
    /// 裁剪多边形 + 背面剔除 + 雾化 + 画家排序）。
    /// 颜色以 RGB 三元组算雾化后转 Color（黑白灰 + 按钮红）。
    private func draw(context: GraphicsContext, size: CGSize) {
        let sy = sin(yaw), cy = cos(yaw)
        let sp = sin(pitch), cp = cos(pitch)
        let fx = -sy * cp, fy = sp, fz = cy * cp
        let rx = -cy, rz = -sy
        let ux = sy * sp, uy = cp, uz = -cy * sp
        let focal = Double(size.height) * fpFocalK
        let halfW = Double(size.width) / 2
        let halfH = Double(size.height) / 2
        // 雾化目标 = 天空地平线色（同安卓）
        let bg: (Double, Double, Double) = pal.isDark
            ? (0.16, 0.25, 0.38) : (0.88, 0.93, 0.97)
        // 天空渐变
        context.fill(Path(CGRect(origin: .zero, size: size)),
                     with: .linearGradient(
                        Gradient(colors: [
                            pal.isDark
                                ? Color(red: 0.04, green: 0.06,
                                        blue: 0.14)
                                : Color(red: 0.55, green: 0.72,
                                        blue: 0.90),
                            Color(red: bg.0, green: bg.1, blue: bg.2),
                        ]),
                        startPoint: .zero,
                        endPoint: CGPoint(x: 0, y: size.height)))

        // 世界点 -> 相机空间 (x右, y上, z前)
        func cam(_ x: Double, _ y: Double, _ z: Double)
            -> (Double, Double, Double) {
            let dx = x - eyeX, dy = y - eyeY, dz = z - eyeZ
            return (dx * rx + dz * rz,
                    dx * ux + dy * uy + dz * uz,
                    dx * fx + dy * fy + dz * fz)
        }
        func screen(_ p: (Double, Double, Double)) -> CGPoint {
            CGPoint(x: halfW + p.0 / p.2 * focal,
                    y: halfH - p.1 / p.2 * focal)
        }

        // 地面网格：占地内线，抽稀到约 48 条/向
        let grid = pal.isDark
            ? Color.white.opacity(0.10) : Color.black.opacity(0.10)
        func gridLine(_ x0: Double, _ z0: Double,
                      _ x1: Double, _ z1: Double) {
            var a = cam(x0, 0, z0)
            var b = cam(x1, 0, z1)
            if a.2 < fpNear && b.2 < fpNear { return }
            if a.2 < fpNear || b.2 < fpNear {
                let t = (fpNear - a.2) / (b.2 - a.2)
                let ix = a.0 + (b.0 - a.0) * t
                let iy = a.1 + (b.1 - a.1) * t
                if a.2 < fpNear {
                    a = (ix, iy, fpNear)
                } else {
                    b = (ix, iy, fpNear)
                }
            }
            var path = Path()
            path.move(to: screen(a))
            path.addLine(to: screen(b))
            context.stroke(path, with: .color(grid), lineWidth: 1)
        }
        // 地面填充（占地外扩 6 格）+ 扩展网格
        let gm = 6.0
        let groundCorners = [
            cam(-gm, 0, -gm),
            cam(Double(sim.sizeX) + gm, 0, -gm),
            cam(Double(sim.sizeX) + gm, 0, Double(sim.sizeZ) + gm),
            cam(-gm, 0, Double(sim.sizeZ) + gm),
        ]
        if groundCorners.allSatisfy({ $0.2 >= fpNear }) {
            var ground = Path()
            ground.move(to: screen(groundCorners[0]))
            for c in groundCorners.dropFirst() {
                ground.addLine(to: screen(c))
            }
            ground.closeSubpath()
            context.fill(ground, with: .color(pal.isDark
                ? Color(red: 0.10, green: 0.16, blue: 0.11)
                : Color(red: 0.45, green: 0.62, blue: 0.38)))
        }
        let stepX = max(1, sim.sizeX / 48)
        var gx = -6
        while gx <= sim.sizeX + 6 {
            gridLine(Double(gx), -gm, Double(gx),
                     Double(sim.sizeZ) + gm)
            gx += stepX
        }
        let stepZ = max(1, sim.sizeZ / 48)
        var gz = -6
        while gz <= sim.sizeZ + 6 {
            gridLine(-gm, Double(gz), Double(sim.sizeX) + gm,
                     Double(gz))
            gz += stepZ
        }

        struct Face {
            var depth: Double
            var points: [CGPoint]
            var color: Color
            var stroke: Bool
        }
        var faces: [Face] = []
        faces.reserveCapacity(2048)
        let corners: [(Double, Double, Double)] = [
            (0, 0, 0), (1, 0, 0), (1, 1, 0), (0, 1, 0),
            (0, 0, 1), (1, 0, 1), (1, 1, 1), (0, 1, 1),
        ]
        let faceIdx = [
            [3, 2, 6, 7], [0, 1, 5, 4], [0, 1, 2, 3],
            [4, 5, 6, 7], [0, 4, 7, 3], [1, 5, 6, 2],
        ]
        let shades = [1.12, 0.42, 0.68, 0.95, 0.58, 0.86]
        let buttonRGB = (0.78, 0.36, 0.36)

        func addCube(_ bx: Int, _ by: Int, _ bz: Int,
                     _ base: (Double, Double, Double),
                     _ stroke: Bool) {
            let ccx = Double(bx) + 0.5 - eyeX
            let ccy = Double(by) + 0.5 - eyeY
            let ccz = Double(bz) + 0.5 - eyeZ
            let distSq = ccx * ccx + ccy * ccy + ccz * ccz
            let maxDist = fpViewRadius + 1
            if distSq > maxDist * maxDist && !stroke { return }
            let projected = corners.map {
                cam(Double(bx) + $0.0, Double(by) + $0.1,
                    Double(bz) + $0.2)
            }
            for (fi, idx) in faceIdx.enumerated() {
                // 背面剔除（面平面判定）：眼在面外侧才可见。
                // 不用屏幕叉积——旧面表绕序非一致外向（南北面
                // 同向），叉积在第一人称下会误画背面
                let faceVisible: Bool
                switch fi {
                case 0: faceVisible = eyeY > Double(by) + 1 // 顶
                case 1: faceVisible = eyeY < Double(by) // 底
                case 2: faceVisible = eyeZ < Double(bz) // 北
                case 3: faceVisible = eyeZ > Double(bz) + 1 // 南
                case 4: faceVisible = eyeX < Double(bx) // 西
                default: faceVisible = eyeX > Double(bx) + 1 // 东
                }
                guard faceVisible else { continue }
                // Sutherland–Hodgman 裁 z>=fpNear
                let input = idx.map { projected[$0] }
                var output: [(Double, Double, Double)] = []
                for k in 0..<input.count {
                    let cur = input[k]
                    let prev = input[(k + input.count - 1)
                                     % input.count]
                    let curIn = cur.2 >= fpNear
                    let prevIn = prev.2 >= fpNear
                    if curIn != prevIn {
                        let t = (fpNear - prev.2) / (cur.2 - prev.2)
                        output.append((
                            prev.0 + (cur.0 - prev.0) * t,
                            prev.1 + (cur.1 - prev.1) * t,
                            fpNear))
                    }
                    if curIn { output.append(cur) }
                }
                guard output.count >= 3 else { continue }
                let pts = output.map(screen)
                let depth = output.map { $0.2 }.reduce(0, +)
                    / Double(output.count)
                let sh = shades[fi]
                let fog = min(1, max(0.30,
                                     1 / (1 + depth * 0.018)))
                let color = Color(
                    red: min(1, bg.0 + (base.0 * sh - bg.0) * fog),
                    green: min(1, bg.1 + (base.1 * sh - bg.1) * fog),
                    blue: min(1, bg.2 + (base.2 * sh - bg.2) * fog))
                faces.append(Face(depth: depth, points: pts,
                                  color: color, stroke: stroke))
            }
        }

        let candidates = index.query(x: eyeX, y: eyeY, z: eyeZ,
                                     radius: fpViewRadius)
        let stride = max(1, candidates.count / fpMaxCubes)
        var selectedDrawn = false
        var ci = 0
        while ci < candidates.count {
            let bi = candidates[ci]
            ci += stride
            let block = sim.blocks[bi]
            let isSel = selected == block.index
            if isSel { selectedDrawn = true }
            // MC 材质（命令橙/连锁青绿）+ 逐 tick 点亮余辉
            let material: (Double, Double, Double) =
                index.isChain[bi] ? (0.16, 0.55, 0.47)
                : (0.85, 0.51, 0.17)
            let age = tickFloat - Double(block.tick)
            let base: (Double, Double, Double)
            if isSel {
                base = (1, 1, 1)
            } else if block.index == activeIndex {
                base = (1, 0.95, 0.75)
            } else if activeIndex >= 0, age >= 0, age < 12 {
                let glow = (1 - age / 12) * 0.75
                base = (material.0 + (1 - material.0) * glow,
                        material.1 + (0.95 - material.1) * glow,
                        material.2 + (0.75 - material.2) * glow)
            } else if activeIndex >= 0,
                      Double(block.tick) <= tickFloat {
                let grey = (material.0 + material.1
                            + material.2) / 3
                base = ((material.0 * 0.45 + grey * 0.55) * 0.62,
                        (material.1 * 0.45 + grey * 0.55) * 0.62,
                        (material.2 * 0.45 + grey * 0.55) * 0.62)
            } else {
                base = material
            }
            addCube(block.x, block.y, block.z, base, isSel)
        }
        // 选中块被抽稀跳过或在视距外时补画（描边恒可见）
        if let sel = selected, sel >= 0, !selectedDrawn,
           sel < sim.blocks.count {
            let b = sim.blocks[sel]
            addCube(b.x, b.y, b.z, (1, 1, 1), true)
        }
        addCube(sim.buttonX, sim.buttonY, sim.buttonZ,
                selected == -1 ? (1, 1, 1) : buttonRGB,
                selected == -1)
        faces.sort { $0.depth > $1.depth }
        for face in faces {
            var path = Path()
            path.move(to: face.points[0])
            for point in face.points.dropFirst() {
                path.addLine(to: point)
            }
            path.closeSubpath()
            context.fill(path, with: .color(face.color))
            context.stroke(path,
                           with: .color(Color.black.opacity(0.30)),
                           lineWidth: 1)
            let fcx = face.points.map(\.x).reduce(0, +)
                / Double(face.points.count)
            let fcy = face.points.map(\.y).reduce(0, +)
                / Double(face.points.count)
            if (face.points.map { hypot($0.x - fcx, $0.y - fcy) }
                .max() ?? 0) > 14 {
                var inner = Path()
                for (i, pt) in face.points.enumerated() {
                    let ip = CGPoint(x: fcx + (pt.x - fcx) * 0.58,
                                     y: fcy + (pt.y - fcy) * 0.58)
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
                    with: .color(Color(red: buttonRGB.0,
                                       green: buttonRGB.1,
                                       blue: buttonRGB.2)),
                    lineWidth: 2.5)
            }
        }
    }
}
