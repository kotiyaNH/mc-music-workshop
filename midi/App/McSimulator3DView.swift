import SwiftUI
import Combine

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
/// 渲染（26.4.5 MC 原版风）：Canvas 自绘透视投影 + 近平面
/// 裁剪 + 背面/隐藏面剔除 + 画家算法。原版配色：命令橙、
/// 连锁青、循环紫、石按钮灰、草方块地面（棋盘像素+泥土
/// 裙边）、方块太阳/像素云/星空、MC 面向光照（顶1.0/底
/// 0.5/南北0.8/东西0.6）+ 线性雾。近处面绘 4×4 程序像素
/// 纹理（边框+中心徽记+逐格抖动，仿 16×16 贴图）。
/// 流畅优先：空间哈希+占位集隐藏面剔除、视锥剔除只绘
/// 可见、LOD（近像素/中内框/远纯色无描边，像素面预算
/// 140）、候选超上限抽稀（选中/点亮恒画）、30Hz 时钟按需
/// 启停（无输入且未点亮时不唤醒视图）。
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

// 立方体拓扑/光照/材质常量（提文件级 static 免每帧
// 分配；09 模拟器同值，改一处须同步另一处）。
private let fpCubeCorners: [(Double, Double, Double)] = [
    (0, 0, 0), (1, 0, 0), (1, 1, 0), (0, 1, 0),
    (0, 0, 1), (1, 0, 1), (1, 1, 1), (0, 1, 1),
]
private let fpCubeFaceIdx = [
    [3, 2, 6, 7], [0, 1, 5, 4], [0, 1, 2, 3],
    [4, 5, 6, 7], [0, 4, 7, 3], [1, 5, 6, 2],
]
// MC 面向光照：顶 1.0 / 底 0.5 / 北南 0.8 / 东西 0.6
private let fpFaceShades = [1.0, 0.5, 0.8, 0.8, 0.6, 0.6]
// 相邻占位偏移（隐藏面剔除）：顶/底/北/南/西/东
private let fpNeighborOffsets: [(Int, Int, Int)] = [
    (0, 1, 0), (0, -1, 0), (0, 0, -1),
    (0, 0, 1), (-1, 0, 0), (1, 0, 0),
]
// 原版材质：命令橙 / 连锁青 / 循环紫；石按钮灰
private let fpMaterials: [(Double, Double, Double)] = [
    (0.85, 0.50, 0.20), (0.37, 0.61, 0.56),
    (0.48, 0.31, 0.65),
]
private let fpButtonRGB = (0.55, 0.55, 0.55)
private let fpCloudBlocks: [(Double, Double, Double, Double)] = [
    (0, 8, 92, 16), (18, 0, 52, 16), (58, 4, 40, 14),
]

/// 最新塔持有者（引用类型）：时钟 sink 闭包捕获订阅
/// 时刻的 struct 副本，let sim 是旧塔——换塔时若正按住
/// 移动（时钟不重启），tick/眼位钳制继续按旧塔算。
/// @State 持有 holder、body 每帧刷新，advance/step
/// 永远读最新塔（同 09 McSimLatest 法）。
private final class McSim3DLatest {
    var sim: Simulation?
    init(sim: Simulation) { self.sim = sim }
}

/// 玻璃胶囊按住按钮：@GestureState 驱动，按下/抬起/
/// 被系统取消都经 onChange 通知（旧版 onChanged 每事件
/// 重复写同值 @State，且取消时 hold 标志卡 true 时钟
/// 常驻持续移动）。
private struct McHoldPill: View {
    let label: String
    let pal: Palette
    let onHold: (Bool) -> Void
    @GestureState private var pressed = false

    var body: some View {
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
                    .updating($pressed) { _, state, _ in
                        state = true
                    }
            )
            .onChange(of: pressed) { _, value in
                onHold(value)
            }
            .onDisappear {
                if pressed { onHold(false) }
            }
    }
}

/// 空间哈希（格长 16）：整塔再大，每帧/每次点选只碰眼位
/// 附近桶，不全表扫描。chain 判定一并预计算。
private final class FpSpatialIndex {
    /// 方块种类：0 命令（橙）/ 1 连锁（青）/ 2 循环（紫）
    let kind: [Int]
    /// 占位集：隐藏面剔除（相邻有块的面不绘，密塔省大半面）
    private var occupied: Set<Int64> = []
    private var buckets: [Int64: [Int]] = [:]

    init(sim: Simulation) {
        kind = sim.blocks.map {
            $0.blockName.contains("repeating") ? 2
                : $0.blockName.contains("chain") ? 1 : 0
        }
        occupied.reserveCapacity(sim.blocks.count)
        for (i, b) in sim.blocks.enumerated() {
            occupied.insert(Self.pack(b.x, b.y, b.z))
            let key = Self.key(Self.cell(b.x), Self.cell(b.y),
                               Self.cell(b.z))
            buckets[key, default: []].append(i)
        }
    }

    func isOccupied(_ x: Int, _ y: Int, _ z: Int) -> Bool {
        occupied.contains(Self.pack(x, y, z))
    }

    private static func pack(_ x: Int, _ y: Int, _ z: Int) -> Int64 {
        (Int64(x + 524288) << 42) | (Int64(y + 524288) << 21)
            | Int64(z + 524288)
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
    // 摇杆量由 @GestureState 位置派生：手势结束/取消
    // 自动复位（旧版 joyX/joyY 只在 onEnded 清零，
    // 取消残留致持续移动+时钟常驻）。
    @GestureState private var joyLocation: CGPoint? = nil
    private var joyVector: (Double, Double) {
        guard let loc = joyLocation else { return (0, 0) }
        var dx = (Double(loc.x) - 56) / 56
        var dy = (Double(loc.y) - 56) / 56
        let mag = hypot(dx, dy)
        if mag > 1 {
            dx /= mag
            dy /= mag
        }
        return (abs(dx) < 0.08 ? 0 : dx,
                abs(dy) < 0.08 ? 0 : -dy)
    }
    private var joyX: Double { joyVector.0 }
    private var joyY: Double { joyVector.1 }
    @State private var holdFwd = false
    @State private var holdBack = false
    @State private var holdUp = false
    @State private var holdDown = false
    @State private var selected: Int? = nil
    @State private var index: FpSpatialIndex
    @State private var canvasSize: CGSize = .zero
    // 视角拖动以手势起点朝向+总位移绝对计算（无增量
    // 残留）；lookActive 由 @GestureState 驱动，取消时
    // onChange 复位 lookStart/lookMoved，下次拖动不跳变。
    @GestureState private var lookActive = false
    @State private var lookMoved = false
    @State private var lookStart: Date? = nil
    @State private var lookStartYaw: Double = 0
    @State private var lookStartPitch: Double = 0
    @State private var latest: McSim3DLatest
    // 逐 tick 点亮（同 09 模拟器口径，无声只点亮）
    @State private var tickPlaying = false
    @State private var tickFloat: Double = 0
    @State private var activeIndex = -1
    @State private var lastTick: Date? = nil
    /// 30Hz 时钟按需启停（26.4.5）：旧版 autoconnect 常驻
    /// 每 33ms 唤醒一次，哪怕静止/滚出屏外。现仅移动输入
    /// 或逐 tick 点亮时订阅，停下即取消。
    @State private var clock: AnyCancellable? = nil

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
        _latest = State(initialValue: McSim3DLatest(sim: sim))
    }

    /// 出生点：塔正前方（-Z 侧）外，望向塔心。
    private static func spawn(_ sim: Simulation)
        -> (x: Double, y: Double, z: Double,
            yaw: Double, pitch: Double) {
        // 出生距离钳到视距内（≤24 < 视距 30/雾全距
        // 34）：旧版 max(12, 占地*0.9) 占地>33 格时
        // 出生点在视距外，开局看不见塔，且 ez 可越过
        // 眼位钳制下限 -40 致首次移动视角跳变。大塔
        // 出生在塔前 24 格看正面（走动/飞到此块看全）。
        let dist = min(24.0, max(12.0,
                                 Double(max(sim.sizeX,
                                            sim.sizeZ)) * 0.9))
        let ex = Double(sim.sizeX) / 2
        let ey = min(Double(sim.sizeY) + 40,
                     max(3.0, Double(sim.sizeY) * 0.55 + 2))
        let ez = max(-39.0, -dist)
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
            + "|\(mcTowerDigest(sim))"
    }

    private var anyInput: Bool {
        joyX != 0 || joyY != 0 || holdFwd || holdBack
            || holdUp || holdDown
    }

    var body: some View {
        latest.sim = sim
        return VStack(alignment: .leading, spacing: 8) {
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
                 + " · 点选方块看命令 · 灰块=石按钮")
                .font(.system(size: 11))
                .foregroundStyle(pal.faint)
            selectedInfo
        }
        .onChange(of: anyInput) { _, _ in syncClock() }
        .onChange(of: tickPlaying) { _, _ in syncClock() }
        .onChange(of: resetFingerprint) { _, _ in
            latest.sim = sim
            index = FpSpatialIndex(sim: sim)
            reset()
        }
        .onDisappear {
            clearInput()
            tickPlaying = false
            clock?.cancel()
            clock = nil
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

    private func syncClock() {
        if anyInput || tickPlaying {
            guard clock == nil else { return }
            lastTick = nil
            clock = Timer.publish(every: 1.0 / 30.0, on: .main,
                                  in: .common)
                .autoconnect()
                .sink { _ in advance() }
        } else {
            clock?.cancel()
            clock = nil
            lastTick = nil
        }
    }

    private func clearInput() {
        // joyX/joyY 由 @GestureState 派生，手势结束/取消
        // 自动归零，无需（也不能）在此清。
        holdFwd = false; holdBack = false
        holdUp = false; holdDown = false
        lastTick = nil
    }

    // MARK: 移动

    private func advance() {
        // 读 holder 最新塔：闭包捕获的 struct 里 sim 是
        // 订阅时刻旧值，换塔且时钟未重启时不串旧塔。
        guard let cur = latest.sim else { return }
        // 墙钟 dt（点亮与移动共用）：旧版点亮固定步进
        // 20/30，掉帧即慢放。dt 钳 0.25s 防长卡跳变，
        // 移动另钳 0.05 保手感（同旧版）。
        let now = Date()
        let dt = lastTick.map {
            min(0.25, max(0, now.timeIntervalSince($0)))
        } ?? (1.0 / 30.0)
        lastTick = now
        // 逐 tick 点亮推进（20 tick/秒，同 09 模拟器）
        if tickPlaying {
            tickFloat = min(Double(cur.totalTicks),
                            tickFloat + dt * 20)
            var next = activeIndex + 1
            while next < cur.blocks.count
                && Double(cur.blocks[next].tick) <= tickFloat {
                activeIndex = cur.blocks[next].index
                next += 1
            }
            if tickFloat >= Double(cur.totalTicks) {
                tickPlaying = false
            }
        }
        guard anyInput else { return }
        step(dt: min(dt, 0.05), sim: cur)
    }

    /// 一帧移动：摇杆 + 按住键合成，水平面内走、升降独立。
    private func step(dt: Double, sim: Simulation) {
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

        // 射线-AABB（slab 法，t 上限 maxT）：旧版 t 无
        // 上限，候选桶盒角上 ~83 格外雾中不可见块也
        // 能被点中；axes 元组数组逐候选分配一并去掉。
        func rayAabb(_ bx: Int, _ by: Int, _ bz: Int,
                     _ ox: Double, _ oy: Double, _ oz: Double,
                     _ ddx: Double, _ ddy: Double, _ ddz: Double,
                     maxT: Double) -> Double? {
            var tMin = 0.0
            var tMax = maxT
            func slab(_ o: Double, _ d: Double,
                      _ lo: Double) -> Bool {
                if abs(d) < 1e-6 {
                    return o >= lo && o <= lo + 1
                }
                var t1 = (lo - o) / d
                var t2 = (lo + 1 - o) / d
                if t1 > t2 { swap(&t1, &t2) }
                tMin = max(tMin, t1)
                tMax = min(tMax, t2)
                return tMin <= tMax
            }
            guard slab(ox, ddx, Double(bx)),
                  slab(oy, ddy, Double(by)),
                  slab(oz, ddz, Double(bz)) else { return nil }
            return tMin
        }

        let candidates = index.query(x: eyeX, y: eyeY, z: eyeZ,
                                     radius: fpPickRadius)
        var bestT = fpPickRadius
        var best: Int? = nil
        for bi in candidates {
            let b = sim.blocks[bi]
            if let t = rayAabb(b.x, b.y, b.z, eyeX, eyeY, eyeZ,
                               dx, dy, dz, maxT: bestT),
               t < bestT {
                bestT = t
                best = b.index
            }
        }
        if let t = rayAabb(sim.buttonX, sim.buttonY, sim.buttonZ,
                           eyeX, eyeY, eyeZ, dx, dy, dz,
                           maxT: bestT),
           t < bestT {
            bestT = t
            best = -1
        }
        if best == nil {
            // 落空兜底：屏幕距离 30pt 内最近块心（按钮
            // 一并参与），距离钳点选半径内；旧版不查
            // 遮挡，隔墙能点中背后块——选出后向块心
            // 发射线验遮挡，被挡则不选。
            var fb: [(Int, Int, Int, Int)] = candidates.map {
                let b = sim.blocks[$0]
                return (b.index, b.x, b.y, b.z)
            }
            fb.append((-1, sim.buttonX, sim.buttonY,
                       sim.buttonZ))
            var bestDist = 30.0
            var fbCenter: (Double, Double, Double)? = nil
            for (idx, bx, by, bz) in fb {
                let px = Double(bx) + 0.5 - eyeX
                let py = Double(by) + 0.5 - eyeY
                let pz = Double(bz) + 0.5 - eyeZ
                let dist = sqrt(px * px + py * py + pz * pz)
                guard dist <= fpPickRadius else { continue }
                let camZ = px * fx + py * fy + pz * fz
                guard camZ > fpNear else { continue }
                let sx = w / 2 + (px * rx + pz * rz) / camZ * focal
                let syPx = h / 2
                    - (px * ux + py * uy + pz * uz) / camZ * focal
                let d = hypot(sx - Double(tap.x),
                              syPx - Double(tap.y))
                if d < bestDist {
                    bestDist = d
                    best = idx
                    fbCenter = (px, py, pz)
                }
            }
            if let chosen = best, let c = fbCenter {
                let len = sqrt(c.0 * c.0 + c.1 * c.1 + c.2 * c.2)
                if len > 0.6 {
                    let ux2 = c.0 / len
                    let uy2 = c.1 / len
                    let uz2 = c.2 / len
                    let limit = len - 0.6
                    var occluded = false
                    for (idx, bx, by, bz) in fb
                    where idx != chosen {
                        if rayAabb(bx, by, bz, eyeX, eyeY, eyeZ,
                                   ux2, uy2, uz2,
                                   maxT: limit) != nil {
                            occluded = true
                            break
                        }
                    }
                    if occluded { best = nil }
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
                .updating($joyLocation) { value, state, _ in
                    state = value.location
                }
        )
    }

    private var holdButtons: some View {
        VStack(alignment: .trailing, spacing: 6) {
            HStack(spacing: 6) {
                McHoldPill(label: "升", pal: pal) {
                    holdUp = $0
                }
                McHoldPill(label: "降", pal: pal) {
                    holdDown = $0
                }
            }
            HStack(spacing: 6) {
                McHoldPill(label: "前进", pal: pal) {
                    holdFwd = $0
                }
                McHoldPill(label: "后退", pal: pal) {
                    holdBack = $0
                }
            }
        }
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
                .updating($lookActive) { _, state, _ in
                    state = true
                }
                .onChanged { value in
                    if lookStart == nil {
                        lookStart = Date()
                        lookStartYaw = yaw
                        lookStartPitch = pitch
                        lookMoved = false
                    }
                    if hypot(value.translation.width,
                             value.translation.height) > 6 {
                        lookMoved = true
                    }
                    if lookMoved {
                        yaw = lookStartYaw
                            + Double(value.translation.width)
                                * fpLookSens
                        pitch = min(fpPitchMax, max(-fpPitchMax,
                            lookStartPitch
                                - Double(value.translation.height)
                                    * fpLookSens))
                    }
                }
                .onEnded { value in
                    if !lookMoved,
                       let start = lookStart,
                       Date().timeIntervalSince(start) < 0.5 {
                        pick(at: value.location)
                    }
                    lookMoved = false
                    lookStart = nil
                }
        )
        .onChange(of: lookActive) { _, active in
            // 手势被系统取消时 onEnded 不来，靠
            // @GestureState 复位清起点，下次拖动重新
            // 捕获朝向不跳变。
            if !active {
                lookMoved = false
                lookStart = nil
            }
        }
    }

    /// MC 原版风绘制（26.4.5）：天空（方块太阳/像素云/星）+
    /// 草方块地面 + 方块面（隐藏面/背面/视锥剔除、LOD 像素
    /// 纹理、面向光照、线性雾、画家排序）。只绘可见：候选
    /// 先过距离+视锥过滤再抽稀到上限，选中/点亮恒补画。
    private func draw(context: GraphicsContext, size: CGSize) {
        let sy = sin(yaw), cy = cos(yaw)
        let sp = sin(pitch), cp = cos(pitch)
        let fx = -sy * cp, fy = sp, fz = cy * cp
        let rx = -cy, rz = -sy
        let ux = sy * sp, uy = cp, uz = -cy * sp
        let focal = Double(size.height) * fpFocalK
        let halfW = Double(size.width) / 2
        let halfH = Double(size.height) / 2
        let dark = pal.isDark
        // 雾色 = 地平线色（原版昼：雾蓝；夜：深蓝）
        let fogRGB: (Double, Double, Double) = dark
            ? (0.10, 0.14, 0.26) : (0.75, 0.85, 1.0)
        // 天空渐变（原版天顶 #78A7FF → 地平线 #C0D8FF）
        context.fill(Path(CGRect(origin: .zero, size: size)),
                     with: .linearGradient(
                        Gradient(colors: [
                            dark ? Color(red: 0.02, green: 0.03,
                                         blue: 0.10)
                                : Color(red: 0.47, green: 0.65,
                                        blue: 1.0),
                            Color(red: fogRGB.0, green: fogRGB.1,
                                  blue: fogRGB.2),
                        ]),
                        startPoint: .zero,
                        endPoint: CGPoint(x: 0, y: size.height)))
        // 方块太阳（原版方形太阳，固定方位，随视角平移）
        var sunRel = (0.6 - yaw).truncatingRemainder(
            dividingBy: 2 * Double.pi)
        if sunRel > Double.pi { sunRel -= 2 * Double.pi }
        if sunRel < -Double.pi { sunRel += 2 * Double.pi }
        if abs(sunRel) < 1.25 {
            let sunX = halfW + tan(sunRel) * focal
            let sunY = halfH - tan(0.55 - pitch) * focal
            let sunR = max(16.0, Double(size.height) * 0.09)
            if sunY > -sunR * 2 && sunY < Double(size.height) + sunR {
                context.fill(
                    Path(CGRect(x: sunX - sunR * 1.7,
                                y: sunY - sunR * 1.7,
                                width: sunR * 3.4,
                                height: sunR * 3.4)),
                    with: .color(Color(red: 1, green: 0.98,
                                       blue: 0.85)
                        .opacity(dark ? 0.10 : 0.28)))
                context.fill(
                    Path(CGRect(x: sunX - sunR, y: sunY - sunR,
                                width: sunR * 2, height: sunR * 2)),
                    with: .color(dark
                        ? Color(red: 0.92, green: 0.94, blue: 1)
                        : Color(red: 1, green: 0.99, blue: 0.92)))
            }
        }
        if dark {
            // 星空（确定性伪随机，随 yaw 视差平移）
            for i in 0..<48 {
                let fx0 = abs(sin(Double(i) * 12.9898) * 43758.5453)
                    .truncatingRemainder(dividingBy: 1)
                let fy0 = abs(sin(Double(i) * 78.233) * 12543.123)
                    .truncatingRemainder(dividingBy: 1)
                var sx = fx0 * Double(size.width) - yaw * 90
                sx = sx.truncatingRemainder(
                    dividingBy: Double(size.width))
                if sx < 0 { sx += Double(size.width) }
                let starY = fy0 * Double(size.height) * 0.55
                    + pitch * 60
                if starY >= 0 && starY < Double(size.height) {
                    let r: CGFloat = i % 6 == 0 ? 1.8 : 1.1
                    context.fill(Path(ellipseIn: CGRect(
                            x: sx - r, y: starY - r,
                            width: r * 2, height: r * 2)),
                        with: .color(Color.white.opacity(0.75)))
                }
            }
        } else if pitch > -0.95 {
            // 像素云（原版方块云：白色方块簇，随 yaw 平移）
            let span = Double(size.width) + 260
            for i in 0..<7 {
                var cx = Double(i) * 173 - yaw * 150
                cx = cx.truncatingRemainder(dividingBy: span)
                if cx < 0 { cx += span }
                cx -= 130
                let cloudY = 14 + Double(i % 3) * 30 + pitch * 70
                if cloudY < -24 || cloudY > Double(size.height) {
                    continue
                }
                let cloud = Color.white.opacity(0.62)
                for b in fpCloudBlocks {
                    context.fill(Path(CGRect(
                        x: cx + b.0, y: cloudY + b.1,
                        width: b.2, height: b.3)),
                        with: .color(cloud))
                }
            }
        }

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
        /// Sutherland–Hodgman 裁 z>=fpNear（面/地面共用）
        func clipNear(_ input: [(Double, Double, Double)])
            -> [(Double, Double, Double)] {
            var output: [(Double, Double, Double)] = []
            guard !input.isEmpty else { return output }
            for k in 0..<input.count {
                let cur = input[k]
                let prev = input[(k + input.count - 1) % input.count]
                let curIn = cur.2 >= fpNear
                let prevIn = prev.2 >= fpNear
                if curIn != prevIn {
                    let t = (fpNear - prev.2) / (cur.2 - prev.2)
                    output.append((prev.0 + (cur.0 - prev.0) * t,
                                   prev.1 + (cur.1 - prev.1) * t,
                                   fpNear))
                }
                if curIn { output.append(cur) }
            }
            return output
        }
        /// 线性雾：18 格内无雾，34 格全雾（视距 30 边缘融进
        /// 地平线，同原版雾效口径）；光照在调用前已乘。
        func fogged(_ rgb: (Double, Double, Double),
                    depth: Double) -> Color {
            let f = min(1, max(0, (34 - depth) / 16))
            return Color(
                red: min(1, fogRGB.0 + (rgb.0 - fogRGB.0) * f),
                green: min(1, fogRGB.1 + (rgb.1 - fogRGB.1) * f),
                blue: min(1, fogRGB.2 + (rgb.2 - fogRGB.2) * f))
        }
        func fillPoly(_ pts: [CGPoint], _ color: Color) {
            guard pts.count >= 3 else { return }
            var path = Path()
            path.move(to: pts[0])
            for pt in pts.dropFirst() { path.addLine(to: pt) }
            path.closeSubpath()
            context.fill(path, with: .color(color))
        }

        // 草方块地面：棋盘像素格（原版草顶两绿交错+逐格抖动）
        // + 泥土裙边。格边长按占地自适应（≤28 格/向），只绘
        // 视距内格，远格被雾吃掉不细绘。
        let gm = 8.0
        let cellSize = max(1.0, ceil(Double(max(sim.sizeX,
                                                sim.sizeZ)) / 28))
        let grassA: (Double, Double, Double) = dark
            ? (0.20, 0.36, 0.16) : (0.49, 0.74, 0.31)
        let grassB: (Double, Double, Double) = dark
            ? (0.16, 0.30, 0.13) : (0.42, 0.66, 0.26)
        var gx = -gm
        var cellIx = 0
        while gx < Double(sim.sizeX) + gm {
            var gz = -gm
            var cellIz = 0
            while gz < Double(sim.sizeZ) + gm {
                let cx = gx + cellSize / 2
                let cz = gz + cellSize / 2
                let dx = cx - eyeX, dz = cz - eyeZ
                if dx * dx + dz * dz
                    <= (fpViewRadius + cellSize)
                        * (fpViewRadius + cellSize) {
                    let quad = clipNear([
                        cam(gx, 0, gz),
                        cam(gx + cellSize, 0, gz),
                        cam(gx + cellSize, 0, gz + cellSize),
                        cam(gx, 0, gz + cellSize),
                    ])
                    if quad.count >= 3 {
                        var depth = 0.0
                        for q in quad { depth += q.2 }
                        depth /= Double(quad.count)
                        let jitter = 0.94 + 0.10 * abs(
                            sin(Double(cellIx * 31 + cellIz * 57)
                                * 12.9898))
                            .truncatingRemainder(dividingBy: 1)
                        let base = (cellIx + cellIz) % 2 == 0
                            ? grassA : grassB
                        fillPoly(quad.map(screen),
                                 fogged((base.0 * jitter,
                                         base.1 * jitter,
                                         base.2 * jitter),
                                        depth: depth))
                    }
                }
                gz += cellSize
                cellIz += 1
            }
            gx += cellSize
            cellIx += 1
        }
        // 泥土裙边（地面四边下垂 1.2 格，原版泥土棕）
        let dirt: (Double, Double, Double) = dark
            ? (0.30, 0.20, 0.13) : (0.54, 0.37, 0.24)
        let skirt: [[(Double, Double, Double)]] = [
            [(-gm, 0, -gm), (Double(sim.sizeX) + gm, 0, -gm),
             (Double(sim.sizeX) + gm, -1.2, -gm), (-gm, -1.2, -gm)],
            [(Double(sim.sizeX) + gm, 0, -gm),
             (Double(sim.sizeX) + gm, 0, Double(sim.sizeZ) + gm),
             (Double(sim.sizeX) + gm, -1.2, Double(sim.sizeZ) + gm),
             (Double(sim.sizeX) + gm, -1.2, -gm)],
            [(Double(sim.sizeX) + gm, 0, Double(sim.sizeZ) + gm),
             (-gm, 0, Double(sim.sizeZ) + gm),
             (-gm, -1.2, Double(sim.sizeZ) + gm),
             (Double(sim.sizeX) + gm, -1.2, Double(sim.sizeZ) + gm)],
            [(-gm, 0, Double(sim.sizeZ) + gm), (-gm, 0, -gm),
             (-gm, -1.2, -gm), (-gm, -1.2, Double(sim.sizeZ) + gm)],
        ]
        for side in skirt {
            let quad = clipNear(side.map { cam($0.0, $0.1, $0.2) })
            if quad.count >= 3 {
                var depth = 0.0
                for q in quad { depth += q.2 }
                depth /= Double(quad.count)
                fillPoly(quad.map(screen),
                         fogged(dirt, depth: depth))
            }
        }

        struct Face {
            var depth: Double
            var points: [CGPoint]
            var rgb: (Double, Double, Double)
            var stroke: Bool
            var seed: Int
        }
        var faces: [Face] = []
        faces.reserveCapacity(4096)

        func addCube(_ bx: Int, _ by: Int, _ bz: Int,
                     _ base: (Double, Double, Double),
                     _ stroke: Bool, cullHidden: Bool) {
            let ccx = Double(bx) + 0.5 - eyeX
            let ccy = Double(by) + 0.5 - eyeY
            let ccz = Double(bz) + 0.5 - eyeZ
            let distSq = ccx * ccx + ccy * ccy + ccz * ccz
            let maxDist = fpViewRadius + 1
            if distSq > maxDist * maxDist && !stroke { return }
            // 视锥剔除（球-视锥）：整块在视野外不投影不绘
            let camX = ccx * rx + ccz * rz
            let camY = ccx * ux + ccy * uy + ccz * uz
            let camZ = ccx * fx + ccy * fy + ccz * fz
            if !stroke {
                if camZ < -0.9 { return }
                let limX = max(camZ, 0) * halfW / focal + 0.9
                let limY = max(camZ, 0) * halfH / focal + 0.9
                if abs(camX) > limX || abs(camY) > limY { return }
            }
            let projected = fpCubeCorners.map {
                cam(Double(bx) + $0.0, Double(by) + $0.1,
                    Double(bz) + $0.2)
            }
            for (fi, idx) in fpCubeFaceIdx.enumerated() {
                // 隐藏面剔除：相邻格有方块，此面永不可见
                if cullHidden {
                    let n = fpNeighborOffsets[fi]
                    if index.isOccupied(bx + n.0, by + n.1,
                                        bz + n.2) {
                        continue
                    }
                }
                // 背面剔除（面平面判定）：眼在面外侧才可见
                let faceVisible: Bool
                switch fi {
                case 0: faceVisible = eyeY > Double(by) + 1
                case 1: faceVisible = eyeY < Double(by)
                case 2: faceVisible = eyeZ < Double(bz)
                case 3: faceVisible = eyeZ > Double(bz) + 1
                case 4: faceVisible = eyeX < Double(bx)
                default: faceVisible = eyeX > Double(bx) + 1
                }
                guard faceVisible else { continue }
                let output = clipNear(idx.map { projected[$0] })
                guard output.count >= 3 else { continue }
                let pts = output.map(screen)
                // 屏幕外剔除：面包围盒全在画布外不绘
                // （单轮求 bbox+depth，免四轮 map 分配）
                var minX = Double.infinity
                var maxX = -Double.infinity
                var minY = Double.infinity
                var maxY = -Double.infinity
                for pt in pts {
                    minX = min(minX, Double(pt.x))
                    maxX = max(maxX, Double(pt.x))
                    minY = min(minY, Double(pt.y))
                    maxY = max(maxY, Double(pt.y))
                }
                if !stroke && (maxX < 0
                               || minX > Double(size.width)
                               || maxY < 0
                               || minY > Double(size.height)) {
                    continue
                }
                var depth = 0.0
                for q in output { depth += q.2 }
                depth /= Double(output.count)
                let sh = fpFaceShades[fi]
                faces.append(Face(
                    depth: depth, points: pts,
                    rgb: (base.0 * sh, base.1 * sh, base.2 * sh),
                    stroke: stroke,
                    seed: bx * 73856093 ^ by * 19349663
                        ^ bz * 83492791 ^ fi * 2971215073))
            }
        }

        func baseColor(_ block: SimBlock, _ bi: Int)
            -> (Double, Double, Double) {
            let material = fpMaterials[index.kind[bi]]
            if selected == block.index { return (1, 1, 1) }
            if block.index == activeIndex { return (1, 0.95, 0.75) }
            let age = tickFloat - Double(block.tick)
            if activeIndex >= 0, age >= 0, age < 12 {
                let glow = (1 - age / 12) * 0.75
                return (material.0 + (1 - material.0) * glow,
                        material.1 + (0.95 - material.1) * glow,
                        material.2 + (0.75 - material.2) * glow)
            }
            if activeIndex >= 0,
               Double(block.tick) <= tickFloat {
                let grey = (material.0 + material.1
                            + material.2) / 3
                return ((material.0 * 0.45 + grey * 0.55) * 0.62,
                        (material.1 * 0.45 + grey * 0.55) * 0.62,
                        (material.2 * 0.45 + grey * 0.55) * 0.62)
            }
            return material
        }

        // 只绘可见：先距离+视锥过滤，抽稀预算只花在可见块
        let candidates = index.query(x: eyeX, y: eyeY, z: eyeZ,
                                     radius: fpViewRadius)
        var visible: [Int] = []
        visible.reserveCapacity(min(candidates.count, fpMaxCubes))
        let maxDistSq = (fpViewRadius + 1) * (fpViewRadius + 1)
        for bi in candidates {
            let b = sim.blocks[bi]
            let dx = Double(b.x) + 0.5 - eyeX
            let dy = Double(b.y) + 0.5 - eyeY
            let dz = Double(b.z) + 0.5 - eyeZ
            if dx * dx + dy * dy + dz * dz > maxDistSq
                && selected != b.index && activeIndex != b.index {
                continue
            }
            let camZ = dx * fx + dy * fy + dz * fz
            if camZ < -0.9 && selected != b.index { continue }
            let camX = dx * rx + dz * rz
            let camY = dx * ux + dy * uy + dz * uz
            if selected != b.index
                && (abs(camX) > max(camZ, 0) * halfW / focal + 0.9
                    || abs(camY)
                        > max(camZ, 0) * halfH / focal + 0.9) {
                continue
            }
            visible.append(bi)
        }
        // ceil 真封顶：旧版 visible/1800 整数除法，
        // 3599 可见时 stride=1 全画（近 2 倍上限）。
        let stride = max(1, (visible.count + fpMaxCubes - 1)
                             / fpMaxCubes)
        var selectedDrawn = false
        var activeDrawn = false
        var ci = 0
        while ci < visible.count {
            let bi = visible[ci]
            ci += stride
            let block = sim.blocks[bi]
            if selected == block.index { selectedDrawn = true }
            if activeIndex == block.index { activeDrawn = true }
            addCube(block.x, block.y, block.z,
                    baseColor(block, bi),
                    selected == block.index, cullHidden: true)
        }
        // 选中/点亮块被抽稀跳过或在视距外时补画（恒可见）
        if let sel = selected, sel >= 0, !selectedDrawn,
           sel < sim.blocks.count {
            let b = sim.blocks[sel]
            addCube(b.x, b.y, b.z, (1, 1, 1), true,
                    cullHidden: true)
        }
        if activeIndex >= 0, !activeDrawn,
           activeIndex < sim.blocks.count,
           selected != activeIndex {
            let b = sim.blocks[activeIndex]
            addCube(b.x, b.y, b.z, (1, 0.95, 0.75), false,
                    cullHidden: true)
        }
        addCube(sim.buttonX, sim.buttonY, sim.buttonZ,
                selected == -1 ? (1, 1, 1) : fpButtonRGB,
                selected == -1, cullHidden: false)
        faces.sort { $0.depth > $1.depth }
        // LOD：近（<15 且面够大）4×4 像素纹理，预算 140 面；
        // 中（<22）内框线；远纯色无描边（省 stroke）。
        var pixelBudget = 140
        for face in faces {
            fillPoly(face.points,
                     fogged(face.rgb, depth: face.depth))
            var sumX = 0.0, sumY = 0.0
            for pt in face.points {
                sumX += Double(pt.x)
                sumY += Double(pt.y)
            }
            let fcx = sumX / Double(face.points.count)
            let fcy = sumY / Double(face.points.count)
            var radius = 0.0
            for pt in face.points {
                radius = max(radius, hypot(
                    Double(pt.x) - fcx, Double(pt.y) - fcy))
            }
            if face.points.count == 4, face.depth < 15,
               radius > 24, pixelBudget > 0 {
                pixelBudget -= 1
                // 程序像素纹理（仿原版 16×16 贴图降采样 4×4）：
                // 边框深、中心徽记亮、逐格确定性抖动
                let p = face.points
                func bilinear(_ u: Double, _ v: Double) -> CGPoint {
                    let top = CGPoint(
                        x: p[0].x + (p[1].x - p[0].x) * CGFloat(u),
                        y: p[0].y + (p[1].y - p[0].y) * CGFloat(u))
                    let bot = CGPoint(
                        x: p[3].x + (p[2].x - p[3].x) * CGFloat(u),
                        y: p[3].y + (p[2].y - p[3].y) * CGFloat(u))
                    return CGPoint(
                        x: top.x + (bot.x - top.x) * CGFloat(v),
                        y: top.y + (bot.y - top.y) * CGFloat(v))
                }
                for cellY in 0..<4 {
                    for cellX in 0..<4 {
                        let u0 = Double(cellX) / 4
                        let v0 = Double(cellY) / 4
                        let u1 = Double(cellX + 1) / 4
                        let v1 = Double(cellY + 1) / 4
                        let border = cellX == 0 || cellX == 3
                            || cellY == 0 || cellY == 3
                        let emblem = !border
                            && (cellX == cellY
                                || cellX + cellY == 3)
                        var scale = border ? 0.72
                            : emblem ? 1.22 : 1.0
                        let hash = abs(sin(Double(
                            abs(face.seed % 9973)
                                + cellX * 31 + cellY * 57)
                            * 12.9898))
                            .truncatingRemainder(dividingBy: 1)
                        scale *= 0.94 + 0.10 * hash
                        fillPoly(
                            [bilinear(u0, v0), bilinear(u1, v0),
                             bilinear(u1, v1), bilinear(u0, v1)],
                            fogged((face.rgb.0 * scale,
                                    face.rgb.1 * scale,
                                    face.rgb.2 * scale),
                                   depth: face.depth))
                    }
                }
            } else if face.depth < 22, radius > 14 {
                var inner = Path()
                for (i, pt) in face.points.enumerated() {
                    let ip = CGPoint(
                        x: fcx + (Double(pt.x) - fcx) * 0.58,
                        y: fcy + (Double(pt.y) - fcy) * 0.58)
                    if i == 0 { inner.move(to: ip) }
                    else { inner.addLine(to: ip) }
                }
                inner.closeSubpath()
                context.stroke(
                    inner,
                    with: .color(Color.black.opacity(0.35)),
                    lineWidth: 1)
            }
            if face.depth < 22 || face.stroke {
                var path = Path()
                path.move(to: face.points[0])
                for point in face.points.dropFirst() {
                    path.addLine(to: point)
                }
                path.closeSubpath()
                context.stroke(
                    path,
                    with: .color(face.stroke
                        ? Color(red: 0.85, green: 0.25, blue: 0.25)
                        : Color.black.opacity(0.30)),
                    lineWidth: face.stroke ? 2.5 : 1)
            }
        }
    }
}
