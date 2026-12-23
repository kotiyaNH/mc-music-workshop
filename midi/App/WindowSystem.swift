import SwiftUI

/// DAW 面板窗口：走带 / 音轨 / 钢琴卷帘 / 五线谱 / 混音台 / 曲库 / 音色 / 设置 / MC 工坊
/// 全部可自由拖动、八向缩放，默认按预览 v2 平铺。
enum WindowKind: String, CaseIterable, Codable, Identifiable {
    case transport, project, roll, score, mixer, library, soundFont, settings, workshop
    var id: String { rawValue }
    var title: String {
        switch self {
        case .transport: return "走带"
        case .project: return "音轨"
        case .roll: return "钢琴卷帘"
        case .score: return "五线谱"
        case .mixer: return "混音台"
        case .library: return "曲库"
        case .soundFont: return "音色"
        case .settings: return "设置"
        case .workshop: return "MC 工坊"
        }
    }
    var icon: String {
        switch self {
        case .transport: return "play.rectangle"
        case .project: return "square.stack.3d.up"
        case .roll: return "pianokeys"
        case .score: return "music.note.list"
        case .mixer: return "slider.vertical.3"
        case .library: return "folder"
        case .soundFont: return "waveform"
        case .settings: return "gearshape"
        case .workshop: return "cube.box"
        }
    }
    /// 每种窗口的最小尺寸（走带矮、混音台需容纳通道条）
    var minSize: CGSize {
        switch self {
        // 标题栏 38 + 内容 66（一行控件+进度），旧 86 内容只剩 48 必裁切
        case .transport: return CGSize(width: 320, height: 104)
        case .project: return CGSize(width: 300, height: 160)
        case .roll: return CGSize(width: 300, height: 170)
        case .score: return CGSize(width: 280, height: 190)
        case .mixer: return CGSize(width: 280, height: 190)
        case .library: return CGSize(width: 270, height: 220)
        case .soundFont: return CGSize(width: 270, height: 220)
        case .settings: return CGSize(width: 340, height: 300)
        case .workshop: return CGSize(width: 300, height: 360)
        }
    }
}

/// 窗口状态：位置/大小按桌面占比持久化，旋转/分屏按比例适配不跑屏
struct WindowState: Codable {
    var relX: Double
    var relY: Double
    var relW: Double
    var relH: Double
    var open: Bool
    var minimized: Bool
    var maximized: Bool
    var z: Int
}

extension WindowState {
    private enum CodingKeys: String, CodingKey {
        case relX, relY, relW, relH, open, minimized, maximized, z
    }
    /// 逐字段容错：缺/坏字段只回该字段默认，不整份布局重置
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        relX = ((try? c.decodeIfPresent(Double.self, forKey: .relX))
                ?? nil) ?? 0.1
        relY = ((try? c.decodeIfPresent(Double.self, forKey: .relY))
                ?? nil) ?? 0.1
        relW = ((try? c.decodeIfPresent(Double.self, forKey: .relW))
                ?? nil) ?? 0.5
        relH = ((try? c.decodeIfPresent(Double.self, forKey: .relH))
                ?? nil) ?? 0.5
        open = ((try? c.decodeIfPresent(Bool.self, forKey: .open))
                ?? nil) ?? false
        minimized = ((try? c.decodeIfPresent(Bool.self,
                      forKey: .minimized)) ?? nil) ?? false
        maximized = ((try? c.decodeIfPresent(Bool.self,
                      forKey: .maximized)) ?? nil) ?? false
        z = ((try? c.decodeIfPresent(Int.self, forKey: .z))
             ?? nil) ?? 0
    }
}

/// Microsoft Motion 规范：Win11 窗口动画一一对齐。
/// - 打开 Direct Entrance：缩放 0.92→1 + 淡入，250ms，cubic-bezier(0,0,0,1)
/// - 关闭 Direct Exit：缩放 1→0.94 + 淡出，167ms，同曲线（先播完再真正关闭）
/// - 最小化/任务栏还原 Point-to-Point：向底部任务栏收缩/展开
///   （下移 + 缩放至约 0.8 + 淡出/淡入），250ms，cubic-bezier(0.55,0.55,0,1)
/// - 最大化/还原 Point-to-Point 几何过渡：250ms，同曲线
enum WinMotion {
    static let directEntrance = Animation.timingCurve(0, 0, 0, 1, duration: 0.250)
    static let directExit = Animation.timingCurve(0, 0, 0, 1, duration: 0.167)
    static let pointToPoint = Animation.timingCurve(0.55, 0.55, 0, 1, duration: 0.250)
}

/// 窗口 transient 动画阶段（不持久化）。关闭/最小化在阶段结束前
/// 不落 open/minimized，窗口保持渲染播完动画；期间禁用手势防冲突。
enum WindowPhase: Equatable {
    case idle, opening, closing, minimizing, restoring, geometry

    var duration: TimeInterval {
        switch self {
        case .idle: return 0
        case .opening, .restoring, .geometry: return 0.250
        case .closing: return 0.167
        case .minimizing: return 0.250
        }
    }
}

@MainActor
final class WindowManager: ObservableObject {
    @Published private(set) var states: [WindowKind: WindowState] = [:]
    @Published private(set) var focused: WindowKind = .project
    @Published private(set) var phases: [WindowKind: WindowPhase] = [:]
    var lastDesktopSize: CGSize = CGSize(width: 1024, height: 700)
    private var zCounter = 10
    /// 是否有完整保存布局（9 kind 齐全才算，残缺布局回默认平铺）。
    /// 载入时判定、resetLayout 后置真；不能用 states 非空判定——
    /// 清洗会补齐缺失 kind，补齐后恒非空。
    private(set) var hasSavedLayout = false
    /// 阶段令牌：动画被打断/取代时旧 completion 不得再落状态
    private var phaseTokens: [WindowKind: Int] = [:]
    private var launchEntranceDone = false
    /// v3：DAW 平铺布局（走带/混音台新窗口），旧布局不沿用
    private let defaultsKey = "windowLayoutV3"

    init() {
        var raw: [WindowKind: WindowState] = [:]
        if let data = UserDefaults.standard.data(forKey: defaultsKey) {
            if let decoded = try? JSONDecoder().decode(
                [String: WindowState].self, from: data) {
                for (key, value) in decoded {
                    if let kind = WindowKind(rawValue: key) {
                        raw[kind] = value
                    }
                }
            } else {
                // 损坏布局先备份 .bak（不覆盖旧备份）再回默认；
                // 默认布局随后 save() 写回，不冲掉备份
                CorruptDataBackup.backup(key: defaultsKey, data: data)
            }
        }
        // 残缺布局（缺 kind）不算已保存：DesktopView 首现时
        // resetLayout 平铺，而不是缺失窗逐个以 0.8 巨窗打开。
        hasSavedLayout = raw.count == WindowKind.allCases.count
        states = Self.sanitized(raw)
        zCounter = max(10, states.values.map(\.z).max() ?? 10)
        // 焦点不变量：启动即落在 z 最高可见窗（无可见窗才回退
        // .project，此时菜单三键禁用，见 hasVisibleFocusedWindow）
        focused = topmostVisibleKind() ?? .project
        // 启动入场：已保存布局的可见窗口首帧即 opening 变换，
        // DesktopView onAppear 时再启动阶段计时（finishLaunchEntrance）
        for kind in WindowKind.allCases where isVisible(kind) {
            phases[kind] = .opening
        }
    }

    /// 载入清洗（同 DesktopStore.sanitized 口径）：NaN/Inf 坐标
    /// 尺寸回退默认、占比钳制、z 钳制后按序重排防溢出/平局、
    /// 缺失 kind 补关闭态默认、关窗的 minimized/maximized 清零。
    /// 不清洗时 NaN 经 clampRect 传播使窗口消失且毒数据回写，
    /// z=Int.max 时 focus 的 +1 直接整数溢出崩溃。
    private static func sanitized(
        _ raw: [WindowKind: WindowState]) -> [WindowKind: WindowState] {
        func clamp(_ v: Double, _ range: ClosedRange<Double>,
                   fallback: Double) -> Double {
            v.isFinite ? min(range.upperBound, max(range.lowerBound, v))
                       : fallback
        }
        var out: [WindowKind: WindowState] = [:]
        for kind in WindowKind.allCases {
            var s = raw[kind] ?? WindowState(
                relX: 0.1, relY: 0.1, relW: 0.8, relH: 0.8,
                open: false, minimized: false, maximized: false, z: 0)
            s.relX = clamp(s.relX, 0...1, fallback: 0.1)
            s.relY = clamp(s.relY, 0...1, fallback: 0.1)
            s.relW = clamp(s.relW, 0.05...1, fallback: 0.5)
            s.relH = clamp(s.relH, 0.05...1, fallback: 0.5)
            if !s.open { s.minimized = false; s.maximized = false }
            s.z = min(10_000, max(0, s.z))
            out[kind] = s
        }
        // z 按原序重排为 0..<9：保层级、去平局、远离溢出
        let order = Dictionary(uniqueKeysWithValues:
            WindowKind.allCases.enumerated().map { ($0.element, $0.offset) })
        let ranked = WindowKind.allCases.sorted {
            (out[$0]?.z ?? 0, order[$0] ?? 0)
                < (out[$1]?.z ?? 0, order[$1] ?? 0)
        }
        for (rank, kind) in ranked.enumerated() { out[kind]?.z = rank }
        return out
    }

    /// z 最高可见窗（退出动画中、被隐藏模块不算）。
    /// 隐藏判定读 DesktopStore.shared：与 WindowChrome 读
    /// elegantMotion 同一先例；焦点选择必须与桌面渲染的
    /// 可见性一致，否则 reset 后焦点落在被藏起来的窗上。
    private func topmostVisibleKind() -> WindowKind? {
        WindowKind.allCases
            .filter { isVisible($0)
                && phase($0) != .closing && phase($0) != .minimizing
                && !DesktopStore.shared.isHidden($0) }
            .max { state($0).z < state($1).z }
    }

    /// 该窗是否为当前最顶可见窗（任务栏点已聚焦窗时先判此：
    /// 非最顶先置顶、不最小化）
    func isTopmostVisible(_ kind: WindowKind) -> Bool {
        isVisible(kind) && !WindowKind.allCases.contains {
            $0 != kind && isVisible($0) && state($0).z > state(kind).z
        }
    }

    /// 菜单「最大化/关闭当前窗口」可用性：focused 真在桌面上
    /// 可见才启用，不凭空打开/作用到看不见的窗
    var hasVisibleFocusedWindow: Bool {
        isVisible(focused)
            && phase(focused) != .closing
            && phase(focused) != .minimizing
            && !DesktopStore.shared.isHidden(focused)
    }

    func finishLaunchEntrance() {
        guard !launchEntranceDone else { return }
        launchEntranceDone = true
        for kind in WindowKind.allCases where phase(kind) == .opening {
            beginPhase(kind, .opening)
        }
    }

    func state(_ kind: WindowKind) -> WindowState {
        states[kind] ?? WindowState(relX: 0.1, relY: 0.1, relW: 0.8, relH: 0.8,
                                    open: false, minimized: false,
                                    maximized: false, z: 0)
    }

    func phase(_ kind: WindowKind) -> WindowPhase {
        phases[kind] ?? .idle
    }

    func isVisible(_ kind: WindowKind) -> Bool {
        let s = state(kind)
        return s.open && !s.minimized
    }

    /// 桌面渲染条件：关闭/最小化动画播完前仍渲染（状态延迟落盘，
    /// 这里再显式包含退出阶段，防将来改落盘时序时动画被截断）。
    func isRendered(_ kind: WindowKind) -> Bool {
        isVisible(kind) || phase(kind) == .closing || phase(kind) == .minimizing
    }

    /// 唯一钳制规则：窗口完整收在桌面内。拖动预览、缩放预览、
    /// 松手提交、rel 还原四处共用，预览与提交严格一致、松手不跳。
    /// （旧版预览允许探出桌面、提交再收回，边缘松手必跳变。）
    static func clampRect(_ rect: CGRect, kind: WindowKind,
                          in size: CGSize) -> CGRect {
        // NaN/Inf 防线：min/max 传播 NaN 会让 frame 全 NaN
        // 窗口消失；非有限输入回退到最小尺寸/原点
        guard size.width.isFinite, size.height.isFinite,
              size.width > 0, size.height > 0 else { return .zero }
        let minW = min(kind.minSize.width, size.width)
        let minH = min(kind.minSize.height, size.height)
        let rawW = rect.width.isFinite ? rect.width : minW
        let rawH = rect.height.isFinite ? rect.height : minH
        let rawX = rect.minX.isFinite ? rect.minX : 0
        let rawY = rect.minY.isFinite ? rect.minY : 0
        let w = min(size.width, max(minW, rawW))
        let h = min(size.height, max(minH, rawH))
        let x = min(max(0, rawX), max(0, size.width - w))
        let y = min(max(0, rawY), max(0, size.height - h))
        return CGRect(x: x, y: y, width: w, height: h)
    }

    func frame(_ kind: WindowKind, in size: CGSize) -> CGRect {
        let s = state(kind)
        if s.maximized {
            return CGRect(x: 0, y: 0, width: size.width, height: size.height)
        }
        return Self.clampRect(
            CGRect(x: s.relX * size.width, y: s.relY * size.height,
                   width: s.relW * size.width, height: s.relH * size.height),
            kind: kind, in: size)
    }

    private func update(_ kind: WindowKind, save: Bool = true,
                        _ mutate: (inout WindowState) -> Void) {
        var s = state(kind)
        mutate(&s)
        states[kind] = s
        if save { self.save() }
    }

    private func save() {
        var dict: [String: WindowState] = [:]
        for (kind, value) in states { dict[kind.rawValue] = value }
        if let data = try? JSONEncoder().encode(dict) {
            UserDefaults.standard.set(data, forKey: defaultsKey)
        }
    }

    // MARK: - 动画阶段调度

    /// 进入动画阶段；duration 后执行 completion 并回 idle。
    /// 多留 34ms：Chrome 在下一 runloop 才起播动画，防尾帧被截断。
    /// 阶段被新动作取代时令牌失效，旧 completion 直接丢弃。
    private func beginPhase(_ kind: WindowKind, _ phase: WindowPhase,
                            completion: (() -> Void)? = nil) {
        let token = (phaseTokens[kind] ?? 0) + 1
        phaseTokens[kind] = token
        phases[kind] = phase
        let wait = phase.duration + 0.034
        Task { @MainActor [weak self] in
            try? await Task.sleep(
                nanoseconds: UInt64(wait * 1_000_000_000))
            guard let self, self.phaseTokens[kind] == token else { return }
            completion?()
            if self.phaseTokens[kind] == token {
                self.phases[kind] = .idle
            }
        }
    }

    private func cancelPhase(_ kind: WindowKind) {
        phaseTokens[kind] = (phaseTokens[kind] ?? 0) + 1
        phases[kind] = .idle
    }

    /// 只改 focused/z，不写盘：z 随下一次结构性保存（开/关/拖放提交等）
    /// 一并落盘。拖动起手若同步 JSON 编码+写盘，会在起手帧卡顿。
    /// 已聚焦且已在最顶时直接 no-op，不广播重绘。
    private func focus(_ kind: WindowKind) {
        var topZ = states.values.map(\.z).max() ?? 0
        guard focused != kind || state(kind).z < topZ else { return }
        if zCounter >= 100_000 {
            // z 只增不减的溢出防线：保序重排回小数值再继续
            states = Self.sanitized(states)
            zCounter = 10
            topZ = states.values.map(\.z).max() ?? 0
        }
        zCounter = max(zCounter, topZ) + 1
        focused = kind
        update(kind, save: false) { $0.z = zCounter }
    }

    func bringToFront(_ kind: WindowKind) {
        // 关闭/最小化动画中或已不可见的窗口不置顶：simultaneous
        // TapGesture 在点 ✕/— 后仍会触发，曾把 focused 设回已关窗口，
        // 之后菜单三键作用到看不见的窗口上。
        guard isVisible(kind),
              phase(kind) != .closing, phase(kind) != .minimizing,
              !DesktopStore.shared.isHidden(kind)
        else { return }
        focus(kind)
    }

    /// 隐藏后把焦点交给 z 最高可见窗口（退出动画中/被隐藏
    /// 模块不算）；focused 本就不可见时一并修正
    private func fixFocus(afterHiding kind: WindowKind) {
        guard focused == kind || !isVisible(focused)
                || DesktopStore.shared.isHidden(focused) else { return }
        focused = topmostVisibleKind() ?? .project
    }

    func openWindow(_ kind: WindowKind) {
        // 被删除（隐藏）的模块不许被任何入口凭空打开
        // （导入/磁贴/小部件都走这里），恢复后才可开
        guard !DesktopStore.shared.isHidden(kind) else { return }
        let s = state(kind)
        if s.open && !s.minimized {
            switch phase(kind) {
            case .closing:
                // 关闭动画中重开：取消关闭，播 Direct Entrance 入场
                focus(kind)
                beginPhase(kind, .opening)
                save()
            case .minimizing:
                // 最小化动画中还原：取消最小化，反向展开
                focus(kind)
                beginPhase(kind, .restoring)
                save()
            default:
                bringToFront(kind)
            }
            return
        }
        let wasMinimized = s.open && s.minimized
        update(kind, save: false) {
            $0.open = true
            $0.minimized = false
        }
        focus(kind)
        beginPhase(kind, wasMinimized ? .restoring : .opening)
        save()
    }

    func close(_ kind: WindowKind) {
        let s = state(kind)
        guard s.open, phase(kind) != .closing else { return }
        if s.minimized {
            // 已最小化、不可见：无动画直接关
            cancelPhase(kind)
            update(kind) {
                $0.open = false
                $0.minimized = false
                $0.maximized = false
            }
            fixFocus(afterHiding: kind)
            return
        }
        // 先播 Direct Exit（167ms），播完才真正关闭
        beginPhase(kind, .closing) { [weak self] in
            guard let self else { return }
            self.update(kind) {
                $0.open = false
                $0.minimized = false
                $0.maximized = false
            }
            self.fixFocus(afterHiding: kind)
        }
    }

    func minimize(_ kind: WindowKind) {
        let s = state(kind)
        guard s.open, !s.minimized,
              phase(kind) != .minimizing, phase(kind) != .closing
        else { return }
        // 先向任务栏收缩（250ms Point-to-Point），播完才隐藏
        beginPhase(kind, .minimizing) { [weak self] in
            guard let self else { return }
            self.update(kind) { $0.minimized = true }
            self.fixFocus(afterHiding: kind)
        }
    }

    func minimizeAll() {
        for kind in WindowKind.allCases where isVisible(kind) {
            minimize(kind)
        }
    }

    func toggleMaximize(_ kind: WindowKind) {
        let s = state(kind)
        if phase(kind) == .closing || phase(kind) == .minimizing {
            // 退出动画中点最大化（菜单三键）：先取消退出、还原窗口
            openWindow(kind)
            return
        }
        if !s.open || s.minimized {
            // 无起始框可过渡：直接以最大化形态播入场动画
            update(kind, save: false) {
                $0.maximized = true
                $0.open = true
                $0.minimized = false
            }
            focus(kind)
            beginPhase(kind, s.open ? .restoring : .opening)
            save()
            return
        }
        // 几何过渡：frame/position/content 尺寸在同一动画事务内插值
        beginPhase(kind, .geometry)
        withAnimation(WinMotion.pointToPoint) {
            update(kind, save: false) { $0.maximized.toggle() }
            focus(kind)
        }
        save()
    }

    /// 任务栏点击：未开→打开；最小化→还原；已聚焦→最小化；否则置顶。
    /// 关闭/最小化动画中点击 = 取消退出并还原。
    func taskbarTap(_ kind: WindowKind) {
        if phase(kind) == .closing || phase(kind) == .minimizing {
            openWindow(kind)
            return
        }
        let s = state(kind)
        if !s.open || s.minimized {
            openWindow(kind)
        } else if focused == kind && isTopmostVisible(kind) {
            // 已聚焦但被别的窗压住时先置顶，不直接最小化
            minimize(kind)
        } else {
            bringToFront(kind)
        }
    }

    /// 拖动/缩放结束时一次性提交（过程中只走本地预览，不写盘不广播）。
    /// 与预览共用 clampRect，提交位置与预览严格一致。
    func setFrame(_ kind: WindowKind, _ rect: CGRect, in size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        let r = Self.clampRect(rect, kind: kind, in: size)
        update(kind) {
            // Double 占比换算误差 ~1e-13，远小于 1pt，非抖动来源；
            // 预览已整数点对齐，rel 还原后仍落在同一整数点。
            $0.relX = r.minX / size.width
            $0.relY = r.minY / size.height
            $0.relW = r.width / size.width
            $0.relH = r.height / size.height
            $0.maximized = false
        }
    }

    /// 拖动结束吸附：贴左/右半屏，贴顶最大化（走带只吸附不半屏）。
    /// 半屏/全宽吸附走 Point-to-Point 几何动画：frame/position/
    /// 内容尺寸同一事务插值，尺寸位置同步、不拉伸不跳变；
    /// 贴顶最大化复用 toggleMaximize 的 geometry 阶段动画。
    func snap(_ kind: WindowKind, in size: CGSize) {
        let rect = frame(kind, in: size)
        if kind == .transport {
            if rect.minY <= 6 {
                withAnimation(WinMotion.pointToPoint) {
                    setFrame(kind, CGRect(x: 0, y: 0, width: size.width,
                                          height: rect.height), in: size)
                }
            }
            return
        }
        if rect.minY <= 6 {
            if !state(kind).maximized { toggleMaximize(kind) }
        } else if rect.minX <= 6 {
            withAnimation(WinMotion.pointToPoint) {
                setFrame(kind, CGRect(x: 0, y: 0, width: size.width / 2,
                                      height: size.height), in: size)
            }
        } else if rect.maxX >= size.width - 6 {
            withAnimation(WinMotion.pointToPoint) {
                setFrame(kind, CGRect(x: size.width / 2, y: 0,
                                      width: size.width / 2,
                                      height: size.height), in: size)
            }
        }
    }

    /// 默认布局（预览 v2 平铺）：
    /// 平板横屏：走带顶全宽 → 音轨 → 钢琴卷帘（含力度）→ 混音台底全宽；
    /// 五线谱/曲库/音色/设置默认关闭，菜单/任务栏打开（浮动覆盖）。
    /// 平板竖屏同序压缩；手机竖屏走带+音轨+卷帘，混音台默认收起可展开。
    func resetLayout(for size: CGSize) {
        launchEntranceDone = true
        let previouslyVisible = Set(WindowKind.allCases.filter { isVisible($0) })
        let landscape = size.width > size.height
        let wide = size.width >= 900
        func make(_ x: Double, _ y: Double, _ w: Double, _ h: Double,
                  open: Bool, z: Int) -> WindowState {
            WindowState(relX: x, relY: y, relW: w, relH: h,
                        open: open, minimized: false, maximized: false, z: z)
        }
        if size.height < 420 {
            // 矮桌面（手机横屏）：四窗平铺必然互相遮挡，只开
            // 走带+音轨上下分，卷帘/混音台走任务栏按需打开。
            states = [
                .transport: make(0, 0, 1, 0.36, open: true, z: 5),
                .project: make(0, 0.37, 1, 0.63, open: true, z: 4),
                .roll: make(0, 0.10, 1, 0.85, open: false, z: 3),
                .mixer: make(0, 0.10, 1, 0.85, open: false, z: 2),
                .score: make(0.05, 0.08, 0.9, 0.88, open: false, z: 1),
                .library: make(0.08, 0.06, 0.84, 0.9, open: false, z: 0),
                .soundFont: make(0.08, 0.06, 0.84, 0.9, open: false, z: 0),
                .settings: make(0.08, 0.06, 0.84, 0.9, open: false, z: 0),
                .workshop: make(0.05, 0.05, 0.9, 0.92, open: false, z: 0),
            ]
        } else if wide && landscape {
            states = [
                .transport: make(0, 0, 1, 0.14, open: true, z: 5),
                .project: make(0, 0.145, 1, 0.285, open: true, z: 4),
                .roll: make(0, 0.435, 1, 0.27, open: true, z: 3),
                .mixer: make(0, 0.71, 1, 0.29, open: true, z: 2),
                .score: make(0.34, 0.16, 0.64, 0.72, open: false, z: 1),
                .library: make(0.32, 0.16, 0.36, 0.62, open: false, z: 0),
                .soundFont: make(0.32, 0.16, 0.36, 0.62, open: false, z: 0),
                .settings: make(0.26, 0.12, 0.48, 0.70, open: false, z: 0),
                .workshop: make(0.28, 0.10, 0.40, 0.80, open: false, z: 0),
            ]
        } else if size.width >= 700 {
            states = [
                .transport: make(0, 0, 1, 0.11, open: true, z: 5),
                .project: make(0, 0.115, 1, 0.305, open: true, z: 4),
                .roll: make(0, 0.425, 1, 0.30, open: true, z: 3),
                .mixer: make(0, 0.73, 1, 0.27, open: true, z: 2),
                .score: make(0.10, 0.14, 0.88, 0.66, open: false, z: 1),
                .library: make(0.16, 0.12, 0.68, 0.74, open: false, z: 0),
                .soundFont: make(0.20, 0.14, 0.60, 0.68, open: false, z: 0),
                .settings: make(0.20, 0.12, 0.60, 0.74, open: false, z: 0),
                .workshop: make(0.14, 0.08, 0.66, 0.82, open: false, z: 0),
            ]
        } else {
            // iPhone 竖屏：走带/音轨/卷帘平铺，混音台收起（任务栏/走带按钮展开）
            states = [
                .transport: make(0, 0, 1, 0.13, open: true, z: 5),
                .project: make(0, 0.135, 1, 0.40, open: true, z: 4),
                .roll: make(0, 0.54, 1, 0.46, open: true, z: 3),
                .mixer: make(0, 0.52, 1, 0.48, open: false, z: 2),
                .score: make(0, 0.16, 1, 0.68, open: false, z: 1),
                .library: make(0, 0.05, 1, 0.90, open: false, z: 0),
                .soundFont: make(0, 0.08, 1, 0.84, open: false, z: 0),
                .settings: make(0, 0.05, 1, 0.90, open: false, z: 0),
                .workshop: make(0, 0.05, 1, 0.90, open: false, z: 0),
            ]
        }
        zCounter = 10
        hasSavedLayout = true
        // 取消所有未播完的退出动画（防旧 completion 在重置后关窗口）；
        // 新出现的窗口播 Direct Entrance（首次启动即走此路），
        // 原本可见的只换框不重播入场。
        for kind in WindowKind.allCases {
            if state(kind).open && !previouslyVisible.contains(kind) {
                beginPhase(kind, .opening)
            } else {
                cancelPhase(kind)
            }
        }
        // 焦点不变量：落在 z 最高可见窗（旧版写死 .project，
        // 其 z=4 < 走带 5，聚焦窗不是最顶）
        focused = topmostVisibleKind() ?? .project
        save()
    }
}

// MARK: - 窗口外壳（标题栏拖动、八向缩放、三键、Win11 动画）
//
// 性能/防抖：
// - 拖动只改本窗口 dragOffset（整数点对齐），缩放只改 previewRect
//   边框（内容冻结起始尺寸裁剪），都不写 WindowManager、不广播、
//   不写盘；松手在同一无动画事务内提交 setFrame 并清零预览，
//   预览位置与提交位置严格一致，无一帧双重位移/回跳。
// - 内容不做 equatable 隔离（会挡 @EnvironmentObject 发布，v0.2.4 实测）；
//   拖动只走 offset 渲染位移，内容尺寸不变不重排。
// - 动画阶段（phase != idle）整窗禁用命中，防手势与动画冲突。

struct WindowChrome: View {
    let kind: WindowKind
    let desktopSize: CGSize
    let phase: WindowPhase
    @EnvironmentObject private var windows: WindowManager
    @EnvironmentObject private var desktop: DesktopStore
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var previewRect: CGRect?
    @State private var dragStartRect: CGRect?
    @State private var resizeStartRect: CGRect?
    @State private var isResizing = false
    @State private var dragOffset: CGSize = .zero
    @State private var isDragging = false
    // Win11 动画变换（scale/opacity/下移），目标值由 phase 驱动；
    // 打断动画时 withAnimation 从当前呈现值平滑改向，不跳变。
    @State private var animScale: CGFloat
    @State private var animOpacity: Double
    @State private var animOffsetY: CGFloat

    private let titleHeight: CGFloat = 38

    init(kind: WindowKind, desktopSize: CGSize, phase: WindowPhase) {
        self.kind = kind
        self.desktopSize = desktopSize
        self.phase = phase
        // 入场起始变换在首帧前定好，onAppear 再动画到恒等
        switch phase {
        case .opening:
            _animScale = State(initialValue: 0.82)
            _animOpacity = State(initialValue: 0)
            _animOffsetY = State(initialValue: 26)
        case .restoring:
            _animScale = State(initialValue: 0.8)
            _animOpacity = State(initialValue: 0)
            _animOffsetY = State(
                initialValue: min(140, desktopSize.height * 0.18))
        default:
            _animScale = State(initialValue: 1)
            _animOpacity = State(initialValue: 1)
            _animOffsetY = State(initialValue: 0)
        }
    }

    var body: some View {
        let pal = Palette(isDark: scheme == .dark)
        let committed = windows.frame(kind, in: desktopSize)
        let rect = previewRect ?? committed
        let isFocused = windows.focused == kind
        let maximized = windows.state(kind).maximized
        // 缩放中内容冻结在起始尺寸，只动边框；移动时尺寸不变内容不重排
        let contentSize = (isResizing ? resizeStartRect?.size : nil) ?? rect.size
        // 统一窗框（v2.0.10）：圆角 16（最大化 0）；聚焦 accent 光
        // 边框 + 投影光晕，非聚焦变暗去光晕；拖动/缩放边框再加粗高亮。
        let corner: CGFloat = maximized ? 0 : 22
        let interacting = isResizing || previewRect != nil || isDragging
        VStack(alignment: .leading, spacing: 0) {
            titleBar(pal: pal, focused: isFocused, rect: committed)
            WindowContentView(kind: kind, isDark: scheme == .dark)
                .frame(width: max(0, contentSize.width),
                       height: max(0, contentSize.height - titleHeight))
        }
        .frame(width: rect.width, height: rect.height, alignment: .topLeading)
        .background {
            // 真 backdrop：material 最底层模糊其下全部内容
            // （壁纸 + 下层窗口），tint 叠其上补等效覆盖至
            // ≥85%（档位与估算见 Palette.blurMaterial）。
            // 顺序不可换：tint 在下会把下层先盖成平色，
            // material 无内容可糊。窗口为桌面 ZStack 同级
            // 兄弟 + zIndex 排序，上层窗 material 采样到的
            // 正是下层窗，下层文字糊成不可读色块。
            ZStack {
                if let material = pal.blurMaterial(
                    blurPercent: desktop.config.blurPercent) {
                    Rectangle().fill(material)
                }
                pal.windowGlass(
                    blurPercent: desktop.config.blurPercent)
                // 原生液态玻璃层（iOS 26）：只加折射边缘与
                // 高光，可读覆盖由上两层 ≥85% 保证；模糊
                // 关（0%）时 tint 全不透明，玻璃层仍给边缘
                // 光感但不透下层。非 interactive：整窗拖动
                // 已有手势，按压反馈留给胶囊/按钮。
                Color.clear.glassEffect(
                    .regular,
                    in: RoundedRectangle(cornerRadius: corner))
            }
        }
        .clipped()
        .clipShape(RoundedRectangle(cornerRadius: corner))
        .overlay {
            // 非焦点压暗：常驻层只动 opacity，焦点切换随
            // 下方 isFocused 动画平滑过渡（旧版条件插入会
            // 跳变，浅色 0.05 几乎看不出层级）。深 0.22 /
            // 浅 0.10 叠加标题次级字、弱边框、弱投影，
            // 叠窗时焦点窗一眼可辨，下层窗退后但仍可读。
            RoundedRectangle(cornerRadius: corner)
                .fill(Color.black.opacity(
                    isFocused ? 0
                              : (scheme == .dark ? 0.22 : 0.10)))
                .allowsHitTesting(false)
        }
        .overlay(
            RoundedRectangle(cornerRadius: corner)
                .stroke(interacting || isFocused
                            ? pal.borderStrong
                            : pal.border,
                        lineWidth: interacting ? 2 : isFocused ? 1.5 : 1)
        )
        .overlay {
            // 最大化/动画中/拖动中不挂缩放手柄：旧版最大化时手柄仍在
            // 边缘吞触摸，盖住标题三键与内容边缘控件。
            if !maximized && phase == .idle && !isDragging {
                resizeHandles(rect: rect)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            // 右下角斜纹 resize 把手（26.3.1，Mac 式）
            if !maximized && phase == .idle {
                ResizeGrip(color: pal.faint)
                    .padding(5)
                    .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .top) {
            // 缩放尺寸徽标：跟随 previewRect 实时宽×高，松手消失；
            // 只动 opacity/scale，不参与布局。
            if isResizing {
                HStack(spacing: 5) {
                    Circle().fill(pal.green).frame(width: 6, height: 6)
                    Text("\(Int(rect.width)) × \(Int(rect.height))")
                        .font(.system(size: 11, weight: .medium,
                                      design: .monospaced))
                        .foregroundStyle(pal.text)
                        .contentTransition(.numericText())
                }
                .padding(.horizontal, 10).frame(height: 24)
                .background(pal.panelAlt, in: Capsule())
                .overlay(Capsule().stroke(pal.borderStrong, lineWidth: 1))
                .padding(.top, titleHeight + 8)
                .allowsHitTesting(false)
                .transition(.opacity.combined(
                    with: .scale(scale: 0.92)))
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18),
                   value: isResizing)
        .shadow(color: .black.opacity(isFocused ? 0.40 : 0.16),
                radius: isFocused ? 16 : 6, y: isFocused ? 6 : 3)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2),
                   value: isFocused)
        // scale 必须在 position 之前：锚点才是窗口中心而非桌面中心
        .scaleEffect(animScale)
        .opacity(animOpacity)
        .position(x: rect.midX, y: rect.midY)
        .offset(x: dragOffset.width, y: dragOffset.height + animOffsetY)
        .zIndex(Double(windows.state(kind).z))
        .allowsHitTesting(phase == .idle)
        .simultaneousGesture(TapGesture().onEnded {
            // 点击内容置顶（Win11 行为）；拖动/缩放松手、动画中、
            // 已聚焦时一律 no-op，避免松手瞬间多一次全桌面重绘。
            guard phase == .idle, !isDragging, !isResizing,
                  windows.focused != kind else { return }
            windows.bringToFront(kind)
        })
        .onAppear { applyPhase(phase, rect: committed) }
        .onChange(of: phase) { _, newPhase in
            applyPhase(newPhase, rect: committed)
        }
        .onDisappear { resetGestures() }
    }

    /// phase → 变换目标。下一 runloop 起播，保证起始变换已提交一帧；
    /// 起播前核对 phase 未被取代，防旧动画盖新状态。
    private func applyPhase(_ newPhase: WindowPhase, rect: CGRect) {
        if newPhase != .idle {
            // 动画开始即清拖动/缩放预览，防手势残留与动画叠加位移
            resetGestures()
        }
        let expected = newPhase
        DispatchQueue.main.async {
            guard windows.phase(kind) == expected else { return }
            if reduceMotion || !DesktopStore.shared.config.elegantMotion {
                // 减弱动态效果（v2.0.5）/ 设置关优雅动画（26.3.7）：不缩放/不位移，只短淡入淡出
                animScale = 1
                animOffsetY = 0
                withAnimation(.easeInOut(duration: 0.15)) {
                    animOpacity = (expected == .closing
                                   || expected == .minimizing) ? 0 : 1
                }
                return
            }
            switch expected {
            case .opening:
                withAnimation(.spring(response: 0.42, dampingFraction: 0.62)) { // 26.3.1 弹性过冲
                    animScale = 1
                    animOpacity = 1
                    animOffsetY = 0
                }
            case .restoring:
                withAnimation(WinMotion.pointToPoint) {
                    animScale = 1
                    animOpacity = 1
                    animOffsetY = 0
                }
            case .closing:
                withAnimation(WinMotion.directExit) {
                    animScale = 0.9
                    animOpacity = 0
                    animOffsetY = 18
                }
            case .minimizing:
                withAnimation(WinMotion.pointToPoint) {
                    animScale = 0.8
                    animOpacity = 0
                    animOffsetY = minimizeTravel(rect: rect)
                }
            case .geometry:
                // 框过渡由 WindowManager 的 withAnimation 驱动；变换
                // 同步回恒等，防入场未起播就最大化时卡在 0.92/透明。
                withAnimation(WinMotion.pointToPoint) {
                    animScale = 1
                    animOpacity = 1
                    animOffsetY = 0
                }
            case .idle:
                // 重置布局会把动画中的窗口直接 cancelPhase 到
                // idle：变换必须回恒等，否则关闭/最小化动画的
                // 半透明目标会继续播完，窗口卡在半透明/缩小。
                // 正常播完入 idle 时本已恒等，重复设置无副作用。
                withAnimation(WinMotion.pointToPoint) {
                    animScale = 1
                    animOpacity = 1
                    animOffsetY = 0
                }
            }
        }
    }

    /// 最小化下移距离：朝底部任务栏收缩，窗口越靠上飞得越远（封顶）
    private func minimizeTravel(rect: CGRect) -> CGFloat {
        min(desktopSize.height * 0.45,
            max(28, (desktopSize.height - rect.midY) * 0.45))
    }

    private func resetGestures() {
        previewRect = nil
        dragStartRect = nil
        resizeStartRect = nil
        isDragging = false
        isResizing = false
        dragOffset = .zero
    }

    private func titleBar(pal: Palette, focused: Bool, rect: CGRect) -> some View {
        HStack(spacing: 8) {
            // Mac 样式（26.3.1）：红黄绿圆点 19pt 左上
            // （红关/黄最小化/绿最大化），标题居中，
            // 右侧等宽占位平衡；非聚焦圆点变灰。
            trafficDot(color: Color(red: 1, green: 0.37, blue: 0.34),
                       focused: focused, label: "关闭") {
                windows.close(kind)
            }
            trafficDot(color: Color(red: 1, green: 0.73, blue: 0.18),
                       focused: focused, label: "最小化") {
                windows.minimize(kind)
            }
            trafficDot(color: Color(red: 0.16, green: 0.78, blue: 0.25),
                       focused: focused, label: "最大化/还原") {
                windows.toggleMaximize(kind)
            }
            VStack(alignment: .center, spacing: 0) {
                Text(kind.title)
                    .font(.system(size: 13,
                                  weight: focused ? .semibold : .regular))
                    .foregroundStyle(focused ? pal.text : pal.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .minimumScaleFactor(0.8)
                    .keyText()
                WindowSubtitleView(kind: kind, pal: pal)
            }
            .frame(maxWidth: .infinity)
            Spacer().frame(width: 19 * 3 + 8 * 2)
        }
        .padding(.leading, 12)
        .padding(.trailing, 12)
        .frame(height: titleHeight)
        // 标题栏纯色：聚焦/非聚焦靠明暗层级，无渐变。
        // 双击标题栏最大化/还原：手势挂背景层，三键按钮在上层
        // 先消费点击，双击三键不会误触发；与拖动手势并存
        // （双击无位移，拖动提交同框 + moved<4 不吸附）。
        .background {
            ZStack {
                // 聚焦标题带抬一层 cardFill，非聚焦透明与窗
                // backdrop 同底（再被压暗层压低），层级靠
                // 明暗台阶而非描边。旧版两态 alpha 近同
                // （0.42/0.26→同档后更接近），台阶消失。
                if focused { pal.cardFill }
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) {
                        guard phase == .idle else { return }
                        windows.toggleMaximize(kind)
                    }
            }
        }
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(pal.border)
                .frame(height: 1)
        }
        .contentShape(Rectangle())
        .highPriorityGesture(
            // 必须用全局坐标系：本地坐标系下窗口移动会反噬 translation 导致跳变/振荡
            DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { value in
                    guard phase == .idle, !isResizing,
                          !windows.state(kind).maximized else { return }
                    if dragStartRect == nil {
                        dragStartRect = rect
                        isDragging = true
                        // 起手置顶只改 focused/z 不写盘（见 focus()）
                        if windows.focused != kind {
                            windows.bringToFront(kind)
                        }
                    }
                    guard let start = dragStartRect else { return }
                    // offset 钳制与提交 clampRect 等价（窗口完整在桌面内），
                    // 再整数点对齐：分数 offset 会让文字每帧重新光栅化
                    // 发虚/抖动；钳制界本身可为 .5，贴边时以钳制界为准，
                    // 保证预览位置与提交位置严格一致。
                    let minDX = -start.minX
                    let maxDX = desktopSize.width - start.maxX
                    let minDY = -start.minY
                    let maxDY = desktopSize.height - start.maxY
                    dragOffset = CGSize(
                        width: min(max(value.translation.width.rounded(),
                                       minDX), maxDX),
                        height: min(max(value.translation.height.rounded(),
                                        minDY), maxDY))
                }
                .onEnded { _ in
                    guard let start = dragStartRect,
                          !windows.state(kind).maximized else {
                        resetGestures()
                        return
                    }
                    // 用最后一帧预览 offset 提交（不用 onEnded 的
                    // translation 重算），预览=提交；同一无动画事务内
                    // 落框 + 清零 offset，无一帧双重位移。
                    let final = CGRect(
                        x: start.minX + dragOffset.width,
                        y: start.minY + dragOffset.height,
                        width: start.width, height: start.height)
                    let moved = max(abs(dragOffset.width),
                                    abs(dragOffset.height))
                    withTransaction(Transaction(animation: nil)) {
                        windows.setFrame(kind, final, in: desktopSize)
                        dragOffset = .zero
                        isDragging = false
                        dragStartRect = nil
                    }
                    // 贴边吸附（snap 此前从未接线，帮助文案却承诺
                    // 贴左右半屏/贴顶最大化）：真拖动过才吸附，
                    // 标题栏点按/微移不误触发最大化。
                    if moved >= 4 {
                        windows.snap(kind, in: desktopSize)
                    }
                }
        )
    }

    /// Mac 红黄绿圆点：直径 19pt、热区 27x36、按压缩放。
    private func trafficDot(color: Color, focused: Bool, label: String,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Circle()
                .fill(focused ? color : Color.gray.opacity(0.45))
                .overlay(Circle().stroke(
                    Color.black.opacity(0.18), lineWidth: 1))
                .frame(width: 19, height: 19)
                .frame(width: 27, height: 36)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleButtonStyle())
        .accessibilityLabel(label)
        .help(label)
    }

    /// 缩放手柄（边 14pt/角 28pt，收窄防误触内容；26.3.7 修标题栏
    /// 误触发 resize）：标题栏区域只拖动不 resize——上边只留
    /// 顶部 8pt 窄条、左右上角都下移标题栏下方、左右边从标题栏
    /// 下方起。标题栏拖动另挂 highPriorityGesture 双保险。
    private func resizeHandles(rect: CGRect) -> some View {
        let edge: CGFloat = 14
        let corner: CGFloat = 28
        let dotZone: CGFloat = 112
        let topWidth = max(1, rect.width - dotZone - corner)
        return ZStack {
            handle(width: topWidth, height: 8,
                   x: dotZone + topWidth / 2, y: 4,
                   edges: [.top])
            handle(width: rect.width - corner * 2, height: edge,
                   x: rect.width / 2, y: rect.height - edge / 2,
                   edges: [.bottom])
            handle(width: edge,
                   height: rect.height - titleHeight - corner,
                   x: edge / 2,
                   y: titleHeight + (rect.height - titleHeight) / 2,
                   edges: [.leading])
            handle(width: edge,
                   height: rect.height - titleHeight - corner,
                   x: rect.width - edge / 2,
                   y: titleHeight + (rect.height - titleHeight) / 2,
                   edges: [.trailing])
            handle(width: corner, height: corner, x: corner / 2,
                   y: titleHeight + corner / 2,
                   edges: [.top, .leading])
            handle(width: corner, height: corner,
                   x: rect.width - corner / 2,
                   y: titleHeight + corner / 2,
                   edges: [.top, .trailing])
            handle(width: corner, height: corner, x: corner / 2,
                   y: rect.height - corner / 2,
                   edges: [.bottom, .leading])
            handle(width: corner, height: corner,
                   x: rect.width - corner / 2, y: rect.height - corner / 2,
                   edges: [.bottom, .trailing])
        }
        .frame(width: rect.width, height: rect.height)
    }

    private func handle(width: CGFloat, height: CGFloat, x: CGFloat, y: CGFloat,
                        edges: Edge.Set) -> some View {
        Color.clear
            .frame(width: max(1, width), height: max(1, height))
            .contentShape(Rectangle())
            .position(x: x, y: y)
            .simultaneousGesture(
                TapGesture(count: 2).onEnded {
                    guard edges.contains(.top), phase == .idle else {
                        return
                    }
                    windows.toggleMaximize(kind)
                })
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { value in
                        guard phase == .idle, !isDragging,
                              !windows.state(kind).maximized else { return }
                        if resizeStartRect == nil {
                            resizeStartRect = windows.frame(
                                kind, in: desktopSize)
                            isResizing = true
                            if windows.focused != kind {
                                windows.bringToFront(kind)
                            }
                        }
                        guard let start = resizeStartRect else { return }
                        previewRect = resized(start, edges: edges,
                                              translation: value.translation)
                    }
                    .onEnded { _ in
                        guard let final = previewRect,
                              !windows.state(kind).maximized else {
                            resetGestures()
                            return
                        }
                        // 提交最后一帧预览框本身，同一无动画事务内
                        // 落框 + 清预览，边框不跳。
                        withTransaction(Transaction(animation: nil)) {
                            windows.setFrame(kind, final, in: desktopSize)
                            previewRect = nil
                            resizeStartRect = nil
                            isResizing = false
                        }
                    }
            )
    }

    /// 边锚定缩放：拖哪边哪边动、对边不动；钳制在边上做
    /// （左/上边不越桌面、触最小尺寸时锚定右/下边），
    /// 最后整数点对齐 + clampRect 兜底，预览=提交。
    private func resized(_ start: CGRect, edges: Edge.Set,
                         translation: CGSize) -> CGRect {
        var left = start.minX
        var right = start.maxX
        var top = start.minY
        var bottom = start.maxY
        let minW = min(kind.minSize.width, desktopSize.width)
        let minH = min(kind.minSize.height, desktopSize.height)
        if edges.contains(.leading) {
            left = min(max(0, start.minX + translation.width), right - minW)
        }
        if edges.contains(.trailing) {
            right = max(min(desktopSize.width,
                            start.maxX + translation.width), left + minW)
        }
        if edges.contains(.top) {
            top = min(max(0, start.minY + translation.height), bottom - minH)
        }
        if edges.contains(.bottom) {
            bottom = max(min(desktopSize.height,
                             start.maxY + translation.height), top + minH)
        }
        return WindowManager.clampRect(
            CGRect(x: left.rounded(), y: top.rounded(),
                   width: (right - left).rounded(),
                   height: (bottom - top).rounded()),
            kind: kind, in: desktopSize)
    }
}


/// 标题栏副标题：播放相关窗口显示当前曲名，曲库/音色显示计数/
/// 当前音色，其余不显示（取不到不硬凑）。
/// 独立小视图订阅 engine：播放进度高频发布只重绘这一行字，
/// 不拖整窗重绘（WindowChrome 本身不订阅 engine）。
struct WindowSubtitleView: View {
    let kind: WindowKind
    let pal: Palette
    @EnvironmentObject private var engine: PlayerEngine
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var soundFonts: SoundFontStore

    private var text: String? {
        switch kind {
        case .transport, .project, .roll, .score, .mixer:
            return engine.currentSong?.title
        case .library:
            return library.songs.isEmpty ? nil : "\(library.songs.count) 首"
        case .soundFont:
            return soundFonts.selected.name
        case .settings, .workshop:
            return nil
        }
    }

    var body: some View {
        if let text, !text.isEmpty {
            Text(text)
                .font(.system(size: 10))
                .foregroundStyle(pal.faint)
                .lineLimit(1)
                .truncationMode(.middle)
                .keyText(minScale: 0.85)
        }
    }
}

/// 右下角斜纹 resize 把手（26.3.1）。
struct ResizeGrip: View {
    let color: Color
    var body: some View {
        Canvas { context, size in
            for i in 0...2 {
                let o = CGFloat(i) * size.width / 3
                var path = Path()
                path.move(to: CGPoint(x: o, y: size.height))
                path.addLine(to: CGPoint(x: size.width, y: o))
                context.stroke(path,
                               with: .color(color.opacity(0.55)),
                               style: StrokeStyle(lineWidth: 1.6,
                                                  lineCap: .round))
            }
        }
        .frame(width: 18, height: 18)
    }
}
