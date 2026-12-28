import SwiftUI
import Combine

/// 工坊 3D 强化（第一人称漫游，独立文件，只新建不改
/// McSimulatorView）：10 编号模块——站在塔外第一人称走动看
/// 命令方块塔：左下虚拟摇杆平移、拖动画布转视角、右下按住
/// 前进/后退/升/降、点选命令方块（或红按钮）在下方显示其
/// 真实命令文本（可选中复制），可飞到此块。
/// 坐标口径与 WCPreview 完全一致：方块 (x,y,z) 占
/// [x,x+1]×[y,y+1]×[z,z+1]，渲染只吃 surfaceBlocks，
/// y 向上，index 即链序。与安卓 McSimulator3D.kt 同数学、
/// 同常量（视距 30 / 点选 48 / 候选上限 1100 / 近平面
/// 0.12 / 速度 7 格每秒 / 焦距=高×0.85）。
///
/// 渲染（26.4.5 MC 原版风，与安卓逐项对齐）：Canvas 自绘
/// 透视投影 + 近平面裁剪 + 背面/隐藏面/视锥剔除 + 画家
/// 算法。原版材质色（命令 #C46A1B/连锁 #27876F/循环
/// #7D3C98/石质按钮/点亮 #FFF2BF）、方块面光照（顶1.0/
/// 底0.5/南北0.8档/东西0.6档+冷暖色偏+像素噪点）、草
/// 方块地面（棋盘草格+网格线+泥土裙边）、原版天空
/// （方太阳/月亮+方块云+星空）与雾（13 格外渐入地平线，
/// 远端留 12%）。纹理细节分档：近大面 4×4 格线+像素格+
/// 内嵌面板+铆钉，中面纹理格，远小面纯色无描边。
/// 流畅优先：空间哈希+占位集隐藏面剔除、距离 LOD 确定性
/// 哈希稳定抽稀（选中/点亮恒画）、30Hz 时钟按需启停。
/// 无碰撞（可穿墙飞），避免密塔内卡死；眼位钳在塔外扩 40 格内。
///
/// 接入（与 McSimulatorModule 同签名）：
///  McSimulator3DModule(preview: session.preview,
///                      resetKey: resetKey, pal: pal,
///                      entranceIndex: 5)
struct McSimulator3DModule: View {
    let preview: WCPreview?
    /// 曲目+设置指纹（工坊 resetKey）：变化即复位视角
    /// 与选中，旧塔状态不串新塔（同 McSimulatorModule）。
    var resetKey = ""
    let pal: Palette
    var entranceIndex = 8

    @State private var showFull = false
    /// B1：打开全屏时快照塔，全屏期间 preview 变
    /// nil 也不空白被困（同 09 模拟器）。
    @State private var fullPreview: WCPreview?

    var body: some View {
        // D6 拍平：去编号 ModuleCard 卡层，只留
        // 小标题 + 内容直接铺。
        VStack(alignment: .leading, spacing: 10) {
            Text("工坊 3D 漫游")
                .scaledFont(size: 13, weight: .bold, relativeTo: .subheadline)
                .tracking(1)
                .foregroundStyle(pal.secondary)
            if let sim = preview {
                McSimulator3DContent(sim: sim, resetKey: resetKey,
                                     pal: pal,
                                     onToggleFull: {
                                         fullPreview = preview
                                         showFull = true
                                     })
            } else {
                Text("选曲解析后，这里第一人称走进命令方块塔，"
                     + "点选任意方块看它的命令。")
                    .scaledFont(size: 12, relativeTo: .footnote)
                    .foregroundStyle(pal.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .moduleEntrance(entranceIndex)
        .fullScreenCover(isPresented: $showFull, onDismiss: {
            fullPreview = nil
        }) {
            // B1：优先打开时快照；都 nil 时占位+退出。
            if let sim = fullPreview ?? preview {
                VStack(alignment: .leading, spacing: 8) {
                    ZStack {
                        FloatingTopTitle(
                            title: "工坊 3D 漫游 · 全屏")
                        HStack {
                            Color.clear.frame(
                                width: DesignTokens
                                    .roundButtonSize,
                                height: 1)
                            Spacer(minLength: 0)
                            Button {
                                showFull = false
                            } label: {
                                FloatingTopCircleLabel(
                                    systemImage: "xmark")
                            }
                            .buttonStyle(
                                PressScaleButtonStyle())
                            .accessibilityLabel("退出全屏")
                        }
                    }
                    .frame(height: DesignTokens
                        .capsulePrimaryHeight)
                    McSimulator3DContent(sim: sim, resetKey: resetKey,
                                         pal: pal, full: true)
                }
                .padding(14)
                .frame(maxWidth: .infinity, maxHeight: .infinity,
                       alignment: .topLeading)
                .background((pal.isDark ? Color(white: 0.05)
                             : Color(white: 0.96)).ignoresSafeArea())
            } else {
                VStack(spacing: 14) {
                    Text("模拟塔已失效（换曲或清曲）")
                        .scaledFont(size: 15, weight: .medium, relativeTo: .body)
                        .foregroundStyle(pal.secondary)
                    Button("退出全屏") { showFull = false }
                        .scaledFont(size: 12, weight: .bold, relativeTo: .footnote)
                        .foregroundStyle(pal.text)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(pal.barGlass, in: Capsule())
                        .expandedTouchTarget(vertical: 6)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background((pal.isDark ? Color(white: 0.05)
                             : Color(white: 0.96)).ignoresSafeArea())
            }
        }
    }
}

// MARK: - 常量（与安卓 McSimulator3D.kt 逐项一致）

private let fpViewRadius = 30.0
private let fpPickRadius = 48.0
private let fpMaxCubes = 1100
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
// MC 面向光照（同安卓）：顶 1.0/底 0.5/南北 0.8 档
// （南亮北暗）/东西 0.6 档（东亮西暗），再叠冷暖
// 色偏（顶/南偏暖，北/西偏冷）
private let fpFaceShades = [1.0, 0.50, 0.72, 0.88, 0.56, 0.66]
private let fpTintR = [1.05, 0.96, 0.94, 1.04, 0.95, 1.0]
private let fpTintG = [1.0, 0.98, 0.98, 1.0, 0.98, 1.0]
private let fpTintB = [0.93, 1.02, 1.06, 0.95, 1.05, 1.0]
// 相邻占位偏移（隐藏面剔除）：顶/底/北/南/西/东
private let fpNeighborOffsets: [(Int, Int, Int)] = [
    (0, 1, 0), (0, -1, 0), (0, 0, -1),
    (0, 0, 1), (-1, 0, 0), (1, 0, 0),
]
// 原版材质（同安卓）：命令 #C46A1B / 连锁 #27876F /
// 循环 #7D3C98，点亮 #FFF2BF；石质按钮 #7F7F7F
private let fpMaterials: [(Double, Double, Double)] = [
    (Double(0xC4) / 255, Double(0x6A) / 255, Double(0x1B) / 255),
    (Double(0x27) / 255, Double(0x87) / 255, Double(0x6F) / 255),
    (Double(0x7D) / 255, Double(0x3C) / 255, Double(0x98) / 255),
]
private let fpGlowRGB: (Double, Double, Double) =
    (1.0, 0xF2 / 255, 0xBF / 255)
private let fpButtonRGB = (0.5, 0.5, 0.5)

/// 最新塔持有者（引用类型）：时钟 sink 闭包捕获订阅
/// 时刻的 struct 副本，let sim 是旧塔——换塔时若正按住
/// 移动（时钟不重启），tick/眼位钳制继续按旧塔算。
/// @State 持有 holder、body 每帧刷新，advance/step
/// 永远读最新塔（同 09 McSimLatest 法）。
private final class McSim3DLatest {
    var sim: WCPreview?
    init(sim: WCPreview) { self.sim = sim }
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
            .scaledFont(size: 12, weight: .bold, relativeTo: .footnote)
            .foregroundStyle(pal.text)
            .padding(.horizontal, 14).padding(.vertical, 9)
            .liquidGlass(in: Capsule(), base: pal.barGlass,
                             interactive: true)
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

/// 确定性哈希到 [0,1)（同安卓 fpHash01）：LOD 抽稀/像素
/// 噪点共用，同种子恒定不闪烁。
private func fpHash01(_ seed: Int, _ salt: Int) -> Double {
    // Int32 溢出语义与 Kotlin Int 一致，两端同种子同值
    var h = Int32(truncatingIfNeeded: seed) &* 374761393
        &+ Int32(truncatingIfNeeded: salt) &* 668265263
    h = (h ^ (h >> 13)) &* 1274126177
    return Double((h >> 8) & 0xFFFF) / 65535
}

/// 空间哈希（格长 16）：整塔再大，每帧/每次点选只碰眼位
/// 附近桶，不全表扫描。chain 判定一并预计算。
private final class FpSpatialIndex {
    /// 方块种类：0 命令（橙）/ 1 连锁（青）/ 2 循环（紫）
    let kind: [Int]
    /// 表面块标记（吃 WCPreview.surfaceBlocks）：内部块
    /// 永不进候选，预算全花在表面，计数/导出不受
    /// 渲染裁剪影响。
    let surface: [Bool]
    /// 占位集：隐藏面剔除（相邻有块的面不绘，密塔省大半面）
    private var occupied: Set<Int64> = []
    private var buckets: [Int64: [Int]] = [:]

    init(sim: WCPreview) {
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
        // 按钮坐标一并占位（同安卓）：贴按钮的面不绘
        occupied.insert(Self.pack(sim.buttonX, sim.buttonY,
                                  sim.buttonZ))
        // 表面标记直接吃引擎 surfaceBlocks，不再本地
        // 按占位集复算（与导出/等距预览同一口径）。
        let surfaceIndices = Set(sim.surfaceBlocks.map(\.index))
        surface = sim.blocks.map { surfaceIndices.contains($0.index) }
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
/// selected：nil 无选中，-1 红按钮，>=0 为 WCPreviewBlock.index。
private struct McSimulator3DContent: View {
    let sim: WCPreview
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

    init(sim: WCPreview, resetKey: String, pal: Palette,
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
    private static func spawn(_ sim: WCPreview)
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
                     + " · 高 \(sim.sizeY) 层 · \(sim.blocks.count.formatted()) 块")
                    .scaledFont(size: 11, relativeTo: .caption).tracking(1)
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
                Text("进度 \(Int(tickFloat)) / \(sim.totalTicks) 步")
                    .scaledFont(size: 11, design: .monospaced, relativeTo: .caption)
                    .foregroundStyle(pal.secondary)
                Spacer(minLength: 0)
            }
            Text("左摇杆走动 · 拖动转视角 · 按住前进/后退/升/降"
                 + " · 点选方块看命令 · 灰块=石按钮")
                .scaledFont(size: 11, relativeTo: .caption)
                .foregroundStyle(pal.faint)
            selectedInfo
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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
    private func step(dt: Double, sim: WCPreview) {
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
                    .frame(maxWidth: .infinity,
                           maxHeight: .infinity)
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
        .frame(maxWidth: .infinity,
               maxHeight: full ? .infinity : 280)
        .frame(height: full ? nil : 280)
        .background(pal.isDark ? Color(white: 0.06)
                        : Color(white: 0.95),
                    in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private var hud: some View {
        let deg = ((yaw * 180 / Double.pi)
            .truncatingRemainder(dividingBy: 360) + 360)
            .truncatingRemainder(dividingBy: 360)
        return Text(String(format: "X %.1f · Y %.1f · Z %.1f · %d°",
                           eyeX, eyeY, eyeZ, Int(deg.rounded())))
            .scaledFont(size: 11, design: .monospaced, relativeTo: .caption)
            .foregroundStyle(pal.text)
            .padding(.horizontal, 10).padding(.vertical, 5)
            .liquidGlass(in: Capsule(), base: pal.barGlass)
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
                .scaledFont(size: 12, weight: .bold, relativeTo: .footnote)
                .foregroundStyle(pal.text)
                .padding(.horizontal, 12).padding(.vertical, 7)
                .liquidGlass(in: Capsule(), base: pal.barGlass,
                             interactive: true)
                .overlay(Capsule().stroke(pal.glassHighlight,
                                          lineWidth: 1))
        }
        .buttonStyle(SubtlePressButtonStyle())
    }

    /// 选中信息：命令方块显示链序/tick/坐标/方块名/命令
    /// 文本（可选中复制），按钮显示触发说明。
    private var selectedInfo: some View {
        let block: WCPreviewBlock? = selected.flatMap { sel in
            sel >= 0 && sel < sim.blocks.count ? sim.blocks[sel] : nil
        }
        return VStack(alignment: .leading, spacing: 4) {
            Text(block.map {
                "命令方块 #\(($0.index + 1).formatted()) · 第 \($0.tick.formatted()) 步"
                    + " · (\($0.x), \($0.y), \($0.z)) · \($0.blockName)"
            } ?? (selected == -1
                ? "按钮 · (\(sim.buttonX), \(sim.buttonY), "
                    + "\(sim.buttonZ))"
                : "未选中方块"))
                .scaledFont(size: 11, relativeTo: .caption).tracking(1)
                .foregroundStyle(pal.secondary)
                .lineLimit(1)
            Text(block?.command
                 ?? (selected == -1
                     ? "按此按钮触发整条命令链（回 05 模拟器"
                         + "按「按按钮」试听）。"
                     : "点选画面中任意命令方块，这里显示它的命令。"))
                .scaledFont(size: 12, design: .monospaced, relativeTo: .footnote)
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
                    in: RoundedRectangle(cornerRadius: 18, style: .continuous))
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
        // 雾色 = 地平线色（同安卓：昼 #C0D8FF / 夜 #1B2A4A）
        let fogRGB: (Double, Double, Double) = dark
            ? (Double(0x1B) / 255, Double(0x2A) / 255, Double(0x4A) / 255)
            : (0xC0 / 255, 0xD8 / 255, 1.0)
        // 天空渐变（同安卓：天顶 #77A4FF / 夜 #050510
        // → 地平线雾色）
        context.fill(Path(CGRect(origin: .zero, size: size)),
                     with: .linearGradient(
                        Gradient(colors: [
                            dark ? Color(red: 0x05 / 255,
                                         green: 0x05 / 255,
                                         blue: 0x10 / 255)
                                : Color(red: 0x77 / 255,
                                        green: 0xA4 / 255,
                                        blue: 1.0),
                            Color(red: fogRGB.0, green: fogRGB.1,
                                  blue: fogRGB.2),
                        ]),
                        startPoint: .zero,
                        endPoint: CGPoint(x: 0, y: size.height)))
        // 方太阳/方月亮（同安卓）：固定世界方向投影，
        // 夜里月亮在太阳对侧，屏幕外不画
        do {
            let dirX = dark ? -0.45 : 0.45
            let dirY = 0.72
            let dirZ = dark ? -0.35 : 0.35
            let camX = dirX * rx + dirZ * rz
            let camY = dirX * ux + dirY * uy + dirZ * uz
            let camZ = dirX * fx + dirY * fy + dirZ * fz
            if camZ > 0.25 {
                let sx = halfW + camX / camZ * focal
                let sy2 = halfH - camY / camZ * focal
                let half = focal * 0.055
                if sx > -half * 3
                    && sx < Double(size.width) + half * 3
                    && sy2 > -half * 3
                    && sy2 < Double(size.height) + half * 3 {
                    context.fill(
                        Path(CGRect(x: sx - half * 1.9,
                                    y: sy2 - half * 1.9,
                                    width: half * 3.8,
                                    height: half * 3.8)),
                        with: .color((dark
                            ? Color(red: 0xD8 / 255,
                                    green: 0xE2 / 255,
                                    blue: 0xF2 / 255)
                            : Color(red: 1, green: 0xF3 / 255,
                                    blue: 0xB0 / 255))
                            .opacity(0.28)))
                    context.fill(
                        Path(CGRect(x: sx - half, y: sy2 - half,
                                    width: half * 2,
                                    height: half * 2)),
                        with: .color(dark
                            ? Color(red: 0xE8 / 255,
                                    green: 0xEE / 255,
                                    blue: 0xF8 / 255)
                            : Color(red: 1, green: 0xF8 / 255,
                                    blue: 0xD6 / 255)))
                }
            }
        }
        if dark {
            // 星空（iOS 保留：安卓夜空只有月亮+云，
            // 星点不抢内容且夜塔氛围好）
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
        }
        // 方块云（同安卓：8 朵确定性位置随 yaw 视差漂移，
        // 矩形拼块，夜里压暗 #2A3550）
        do {
            let cloud = (dark
                ? Color(red: 0x2A / 255, green: 0x35 / 255,
                        blue: 0x50 / 255)
                : Color.white)
                .opacity(dark ? 0.55 : 0.62)
            let yawPx = yaw * focal * 0.9
            let pitchPx = pitch * focal * 0.7
            for i in 0..<8 {
                let span = Double(size.width) + 360
                var cx = (Double(i) * 263 - yawPx)
                    .truncatingRemainder(dividingBy: span)
                if cx < 0 { cx += span }
                cx -= 180
                let cyy = Double(size.height)
                    * (0.05 + Double(i % 3) * 0.075)
                    + pitchPx + Double(i % 2) * 9
                if cyy < -30
                    || cyy > Double(size.height) * 0.55 {
                    continue
                }
                let cw = 84 + Double(i % 4) * 46
                let ch = 13 + Double(i % 3) * 4
                let rects: [(Double, Double, Double, Double)] = [
                    (cx, cyy, cw, ch),
                    (cx + cw * 0.22, cyy - ch * 0.75,
                     cw * 0.5, ch * 0.75),
                    (cx + cw * 0.55, cyy + ch * 0.7,
                     cw * 0.38, ch * 0.6),
                ]
                for r in rects {
                    context.fill(Path(CGRect(
                        x: r.0, y: r.1, width: r.2, height: r.3)),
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
        /// 五平面裁剪（同安卓）：近平面 + 左右上下视锥。
        /// 只裁近平面时贴脸面顶点投影到画布外数千像素，
        /// 填充拉丝/破碎；裁到视锥内后屏幕坐标恒在画布
        /// （+8pt 描边余量）内。网格线仍用 clipNear。
        func clipFrustum(_ input: [(Double, Double, Double)])
            -> [(Double, Double, Double)] {
            let tanW = halfW / focal + 8 / focal
            let tanH = halfH / focal + 8 / focal
            // 平面 a·x+b·y+c·z <= d 为内侧
            let planes: [(Double, Double, Double, Double)] = [
                (0, 0, -1, -fpNear),
                (1, 0, -tanW, 0), (-1, 0, -tanW, 0),
                (0, 1, -tanH, 0), (0, -1, -tanH, 0),
            ]
            var poly = input
            for (a, b, c, d) in planes {
                if poly.isEmpty { break }
                var output: [(Double, Double, Double)] = []
                for k in 0..<poly.count {
                    let cur = poly[k]
                    let prev = poly[(k + poly.count - 1)
                        % poly.count]
                    let curS = d - (a * cur.0 + b * cur.1
                        + c * cur.2)
                    let prevS = d - (a * prev.0 + b * prev.1
                        + c * prev.2)
                    if (curS >= 0) != (prevS >= 0) {
                        let t = prevS / (prevS - curS)
                        output.append((
                            prev.0 + (cur.0 - prev.0) * t,
                            prev.1 + (cur.1 - prev.1) * t,
                            prev.2 + (cur.2 - prev.2) * t))
                    }
                    if curS >= 0 { output.append(cur) }
                }
                poly = output
            }
            return poly
        }
        /// 坐标打包（同 FpSpatialIndex.pack 口径）
        func packCoord(_ x: Int, _ y: Int, _ z: Int) -> Int64 {
            (Int64(x + 524288) << 42)
                | (Int64(y + 524288) << 21)
                | Int64(z + 524288)
        }
        /// 雾（同安卓）：13 格内无雾，13→视距 30 二次渐入
        /// 地平线色，远端保留 12% 材质色不完全消失；
        /// 光照在调用前已乘。
        func fogged(_ rgb: (Double, Double, Double),
                    depth: Double) -> Color {
            let t = min(1, max(0, (depth - 13)
                                / (fpViewRadius - 13)))
            let f = 1 - t * t * 0.88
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
        let gm = 6.0 // 占地外扩（同安卓）
        let cellSize = max(1.0, ceil(Double(max(sim.sizeX,
                                                sim.sizeZ)) / 28))
        // 草色同安卓：昼 #8CBC5C/#6E9C42，夜 #37572E/#2A4524
        let grassA: (Double, Double, Double) = dark
            ? (Double(0x37) / 255, Double(0x57) / 255, Double(0x2E) / 255)
            : (Double(0x8C) / 255, Double(0xBC) / 255, Double(0x5C) / 255)
        let grassB: (Double, Double, Double) = dark
            ? (Double(0x2A) / 255, Double(0x45) / 255, Double(0x24) / 255)
            : (Double(0x6E) / 255, Double(0x9C) / 255, Double(0x42) / 255)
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
                    let quad = clipFrustum([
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
            let quad = clipFrustum(side.map { cam($0.0, $0.1, $0.2) })
            if quad.count >= 3 {
                var depth = 0.0
                for q in quad { depth += q.2 }
                depth /= Double(quad.count)
                fillPoly(quad.map(screen),
                         fogged(dirt, depth: depth))
            }
        }

        // 草地网格线（同安卓）：深绿半透明贴草方块描边，
        // 占地大时抽稀到约 48 条/向；近平面裁剪后投影
        do {
            let gridColor = (dark
                ? Color(red: 0x0E / 255, green: 0x1F / 255,
                        blue: 0x10 / 255)
                : Color(red: 0x3E / 255, green: 0x6B / 255,
                        blue: 0x2E / 255)).opacity(0.35)
            func gridLine(_ x0: Double, _ z0: Double,
                          _ x1: Double, _ z1: Double) {
                // clipNear 按多边形裁：线段跨近平面时输出
                // 3 点（交点重复），取首尾即裁后线段
                let seg = clipNear([cam(x0, 0, z0),
                                    cam(x1, 0, z1)])
                guard seg.count >= 2,
                      let last = seg.last else { return }
                var path = Path()
                path.move(to: screen(seg[0]))
                path.addLine(to: screen(last))
                context.stroke(path, with: .color(gridColor),
                               lineWidth: 1)
            }
            let stepX = max(1, sim.sizeX / 48)
            var gx = -6
            while gx <= sim.sizeX + 6 {
                gridLine(Double(gx), -6, Double(gx),
                         Double(sim.sizeZ + 6))
                gx += stepX
            }
            let stepZ = max(1, sim.sizeZ / 48)
            var gz = -6
            while gz <= sim.sizeZ + 6 {
                gridLine(-6, Double(gz),
                         Double(sim.sizeX + 6), Double(gz))
                gz += stepZ
            }
        }

        struct Face {
            var depth: Double
            var points: [CGPoint]
            var rgb: (Double, Double, Double)
            var stroke: Bool
            /// 块下标（按钮 -1）：纹理噪点种子，同安卓
            var seed: Int
            /// 材质种类 0 命令/1 连锁/2 循环/3 按钮
            var kind: Int
        }
        var faces: [Face] = []
        faces.reserveCapacity(4096)
        // 本帧实际绘制的块坐标集：隐藏面只对已绘邻块
        // 剔除，预算/视锥外邻块不误杀（旧版按全占用集
        // 剔除，邻块被抽稀后留下透空破碎面）。addCube
        // 调用前填充。
        var drawnSet: Set<Int64> = []

        func addCube(_ bx: Int, _ by: Int, _ bz: Int,
                     _ base: (Double, Double, Double),
                     _ stroke: Bool, cullHidden: Bool,
                     kind: Int = 0, seed: Int = 0,
                     force: Bool = false) {
            let exempt = stroke || force
            let ccx = Double(bx) + 0.5 - eyeX
            let ccy = Double(by) + 0.5 - eyeY
            let ccz = Double(bz) + 0.5 - eyeZ
            let distSq = ccx * ccx + ccy * ccy + ccz * ccz
            let maxDist = fpViewRadius + 1
            if distSq > maxDist * maxDist && !exempt { return }
            // 视锥剔除（球-视锥）：整块在视野外不投影不绘
            let camX = ccx * rx + ccz * rz
            let camY = ccx * ux + ccy * uy + ccz * uz
            let camZ = ccx * fx + ccy * fy + ccz * fz
            if !exempt {
                if camZ < -1.2 { return }
                let limX = max(camZ, 0) * halfW / focal + 1.5
                let limY = max(camZ, 0) * halfH / focal + 1.5
                if abs(camX) > limX || abs(camY) > limY { return }
            }
            let projected = fpCubeCorners.map {
                cam(Double(bx) + $0.0, Double(by) + $0.1,
                    Double(bz) + $0.2)
            }
            for (fi, idx) in fpCubeFaceIdx.enumerated() {
                // 隐藏面剔除：只对本帧实际绘制的邻块剔除
                // （同安卓）；邻块在预算/视锥外时此面必须
                // 画，否则透空看到塔内空洞，面片破碎悬空
                if cullHidden {
                    // 底面贴地永不可见（同安卓）
                    if fi == 1 && by <= 0 { continue }
                    let n = fpNeighborOffsets[fi]
                    if drawnSet.contains(packCoord(
                        bx + n.0, by + n.1, bz + n.2)) {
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
                let quad = idx.map { projected[$0] }
                // 深度键 = 未裁剪面心深度（4 角均值）：裁剪
                // 顶点落在近平面上会把均值拉近，贴脸面排序
                // 盖过更近的块；面心恒定不受裁剪影响
                let centerDepth = quad.map { $0.2 }
                    .reduce(0, +) / 4
                let output = clipFrustum(quad)
                guard output.count >= 3 else { continue }
                let pts = output.map(screen)
                // 屏幕外剔除：面包围盒全在画布外不绘
                // （单轮求 bbox，免四轮 map 分配；留 8px
                // 余量防描边/纹理被画布边缘切掉）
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
                if !stroke && (maxX < -8
                               || minX > Double(size.width) + 8
                               || maxY < -8
                               || minY > Double(size.height) + 8) {
                    continue
                }
                let depth = centerDepth
                // 光照 × 冷暖色偏 × 确定性像素噪点 ±5%
                // （同安卓，同块同面恒定）
                let sh = fpFaceShades[fi]
                    * (0.95 + fpHash01(seed, fi + 31) * 0.10)
                faces.append(Face(
                    depth: depth, points: pts,
                    rgb: (base.0 * sh * fpTintR[fi],
                          base.1 * sh * fpTintG[fi],
                          base.2 * sh * fpTintB[fi]),
                    stroke: stroke,
                    seed: seed * 6 + fi, kind: kind))
            }
        }

        func baseColor(_ block: WCPreviewBlock, _ bi: Int)
            -> (Double, Double, Double) {
            let material = fpMaterials[index.kind[bi]]
            if selected == block.index { return (1, 1, 1) }
            if block.index == activeIndex { return fpGlowRGB }
            let age = tickFloat - Double(block.tick)
            if activeIndex >= 0, age >= 0, age < 12 {
                let glow = (1 - age / 12) * 0.75
                return (material.0
                            + (fpGlowRGB.0 - material.0) * glow,
                        material.1
                            + (fpGlowRGB.1 - material.1) * glow,
                        material.2
                            + (fpGlowRGB.2 - material.2) * glow)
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
            // 只渲染表面：内部块不进候选（选中/点亮恒画，
            // 保证定位功能不丢）；表面判定与导出同一占位集。
            if !index.surface[bi]
                && selected != b.index
                && activeIndex != b.index { continue }
            let dx = Double(b.x) + 0.5 - eyeX
            let dy = Double(b.y) + 0.5 - eyeY
            let dz = Double(b.z) + 0.5 - eyeZ
            if dx * dx + dy * dy + dz * dz > maxDistSq
                && selected != b.index && activeIndex != b.index {
                continue
            }
            let camZ = dx * fx + dy * fy + dz * fz
            let forced = selected == b.index
                || activeIndex == b.index
            if camZ < -1.2 && !forced { continue }
            let camX = dx * rx + dz * rz
            let camY = dx * ux + dy * uy + dz * uz
            if !forced
                && (abs(camX) > max(camZ, 0) * halfW / focal + 1.5
                    || abs(camY)
                        > max(camZ, 0) * halfH / focal + 1.5) {
                continue
            }
            visible.append(bi)
        }
        // 最近优先预算（同安卓）：距离+视锥过滤后取最近
        // fpMaxCubes 块。旧版哈希抽稀在塔面随机挖洞、
        // 邻面又被隐藏剔除，整塔破碎悬空；最近优先保证
        // 近景表面完整闭合，超预算远块整体不画由雾收尾。
        // 选中/点亮块钉住恒画。
        if visible.count > fpMaxCubes {
            func sortKey(_ bi: Int) -> Double {
                let b = sim.blocks[bi]
                if selected == b.index
                    || activeIndex == b.index {
                    return 0
                }
                let dx = Double(b.x) + 0.5 - eyeX
                let dy = Double(b.y) + 0.5 - eyeY
                let dz = Double(b.z) + 0.5 - eyeZ
                return dx * dx + dy * dy + dz * dz
            }
            visible.sort { sortKey($0) < sortKey($1) }
            visible = Array(visible.prefix(fpMaxCubes))
        }
        var selectedDrawn = false
        var activeDrawn = false
        for bi in visible {
            let block = sim.blocks[bi]
            drawnSet.insert(packCoord(block.x, block.y,
                                      block.z))
            if selected == block.index { selectedDrawn = true }
            if activeIndex == block.index { activeDrawn = true }
        }
        drawnSet.insert(packCoord(sim.buttonX, sim.buttonY,
                                  sim.buttonZ))
        if let sel = selected, sel >= 0, !selectedDrawn,
           sel < sim.blocks.count {
            let b = sim.blocks[sel]
            drawnSet.insert(packCoord(b.x, b.y, b.z))
        }
        if activeIndex >= 0, !activeDrawn,
           activeIndex < sim.blocks.count {
            let b = sim.blocks[activeIndex]
            drawnSet.insert(packCoord(b.x, b.y, b.z))
        }
        for bi in visible {
            let block = sim.blocks[bi]
            addCube(block.x, block.y, block.z,
                    baseColor(block, bi),
                    selected == block.index, cullHidden: true,
                    kind: index.kind[bi], seed: bi)
        }
        // 选中/点亮块在视距/视锥外时补画（恒可见）
        if let sel = selected, sel >= 0, !selectedDrawn,
           sel < sim.blocks.count {
            let b = sim.blocks[sel]
            addCube(b.x, b.y, b.z, (1, 1, 1), true,
                    cullHidden: true,
                    kind: sel < index.kind.count
                        ? index.kind[sel] : 0, seed: sel)
        }
        if activeIndex >= 0, !activeDrawn,
           activeIndex < sim.blocks.count,
           selected != activeIndex {
            let b = sim.blocks[activeIndex]
            addCube(b.x, b.y, b.z, fpGlowRGB, false,
                    cullHidden: true,
                    kind: index.kind[activeIndex],
                    seed: activeIndex, force: true)
        }
        addCube(sim.buttonX, sim.buttonY, sim.buttonZ,
                selected == -1 ? (1, 1, 1) : fpButtonRGB,
                selected == -1, cullHidden: false,
                kind: 3, seed: -1, force: true)
        // 等深（共面相邻面）按种子定序，帧间不跳变
        faces.sort {
            $0.depth != $1.depth ? $0.depth > $1.depth
                : $0.seed < $1.seed
        }
        // 纹理细节分档（同安卓）：近大面全纹理（格线+像素
        // 格+内嵌面板+铆钉），中面纹理格，远小面纯色；
        // 边描边只给近/中面，远面雾+LOD 纯色更像原版远景。
        for face in faces {
            fillPoly(face.points,
                     fogged(face.rgb, depth: face.depth))
            let facePx = focal / max(face.depth, 0.5)
            let detail = face.depth < 9 && facePx > 52 ? 2
                : face.depth < 17 && facePx > 30 ? 1 : 0
            func strokePoly(_ pts: [CGPoint], _ color: Color,
                            _ width: CGFloat) {
                guard pts.count >= 2 else { return }
                var path = Path()
                path.move(to: pts[0])
                for pt in pts.dropFirst() { path.addLine(to: pt) }
                path.closeSubpath()
                context.stroke(path, with: .color(color),
                               lineWidth: width)
            }
            if detail > 0 {
                strokePoly(face.points,
                           Color.black.opacity(
                               detail == 2 ? 0.38 : 0.24), 1)
            }
            if detail > 0, face.points.count == 4 {
                // 纹理格双线性点：面四角 p0-p1 / p3-p2 插值
                let pts = face.points
                func quad(_ u: Double, _ v: Double) -> CGPoint {
                    let top = CGPoint(
                        x: pts[0].x + (pts[1].x - pts[0].x)
                            * CGFloat(u),
                        y: pts[0].y + (pts[1].y - pts[0].y)
                            * CGFloat(u))
                    let bot = CGPoint(
                        x: pts[3].x + (pts[2].x - pts[3].x)
                            * CGFloat(u),
                        y: pts[3].y + (pts[2].y - pts[3].y)
                            * CGFloat(u))
                    return CGPoint(
                        x: top.x + (bot.x - top.x) * CGFloat(v),
                        y: top.y + (bot.y - top.y) * CGFloat(v))
                }
                // 4×4 格线（仿原版 16×16 贴图粗粒度版）
                let lineColor = Color.black.opacity(
                    detail == 2 ? 0.26 : 0.17)
                for g in 1...3 {
                    let t = Double(g) / 4
                    var line = Path()
                    line.move(to: quad(t, 0))
                    line.addLine(to: quad(t, 1))
                    line.move(to: quad(0, t))
                    line.addLine(to: quad(1, t))
                    context.stroke(line, with: .color(lineColor),
                                   lineWidth: 1)
                }
                // 确定性像素格：两格深、一格浅，同面恒定
                for cell in 0..<3 {
                    let cu = min(3, Int(fpHash01(
                        face.seed, cell * 3 + 41) * 4))
                    let cv = min(3, Int(fpHash01(
                        face.seed, cell * 3 + 42) * 4))
                    let u0 = Double(cu) / 4
                    let v0 = Double(cv) / 4
                    fillPoly(
                        [quad(u0, v0), quad(u0 + 0.25, v0),
                         quad(u0 + 0.25, v0 + 0.25),
                         quad(u0, v0 + 0.25)],
                        cell < 2
                            ? Color.black.opacity(0.15)
                            : Color.white.opacity(0.13))
                }
                if detail == 2 {
                    // 内嵌面板：中央提亮+深描边（命令块正面
                    // 面板感），按钮面板更小；四角铆钉
                    let inset = face.kind == 3 ? 0.34 : 0.25
                    let panel = [quad(inset, inset),
                                 quad(1 - inset, inset),
                                 quad(1 - inset, 1 - inset),
                                 quad(inset, 1 - inset)]
                    fillPoly(panel, Color.white.opacity(0.16))
                    strokePoly(panel,
                               Color.black.opacity(0.40), 1.2)
                    let spread = max(
                        abs(pts[0].x - quad(0.5, 0.5).x),
                        abs(pts[0].y - quad(0.5, 0.5).y))
                    let rivetR = max(1.4, spread * 0.045)
                    for ru in [0.125, 0.875] {
                        for rv in [0.125, 0.875] {
                            let c = quad(ru, rv)
                            context.fill(
                                Path(ellipseIn: CGRect(
                                    x: c.x - rivetR,
                                    y: c.y - rivetR,
                                    width: rivetR * 2,
                                    height: rivetR * 2)),
                                with: .color(Color.black
                                    .opacity(0.38)))
                        }
                    }
                }
            }
            if face.stroke {
                // 选中描边 #C65B5B 2.5pt（同安卓）
                strokePoly(face.points,
                           Color(red: 0xC6 / 255,
                                 green: 0x5B / 255,
                                 blue: 0x5B / 255), 2.5)
            }
        }
    }
}
