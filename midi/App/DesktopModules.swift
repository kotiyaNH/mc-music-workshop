import SwiftUI

// MARK: - 桌面模块系统（26.3.7）
//
// App 内 Windows 桌面：桌面图标快捷方式 + 正在播放小部件 +
// 模块管理（内置模块可删除/恢复、用户模块增删改）。
// 全部状态一份 Codable 存 UserDefaults，损坏/旧版本自动回默认，
// 不让坏数据锁死桌面。设置窗永不允许隐藏（恢复入口防锁死）。

struct DesktopShortcut: Codable, Identifiable, Equatable {
    var id = UUID()
    /// 目标窗口 rawValue；用户模块同样指向一个窗口
    var kindRaw: String
    var title: String
    /// 桌面占比坐标（图标中心），旋转/分屏按比例适配
    var relX: Double
    var relY: Double
    var isUserModule: Bool = false
    var note: String = ""

    var kind: WindowKind? { WindowKind(rawValue: kindRaw) }
}

struct DesktopConfig: Codable {
    var shortcuts: [DesktopShortcut] = DesktopConfig.defaultShortcuts
    /// 被删除（隐藏）的内置模块 kind rawValue 集合
    var hiddenKinds: [String] = []
    var showIcons: Bool = true
    var showWidget: Bool = true
    /// 背景模糊强度（%），默认 12（用户定）
    var blurPercent: Double = 12
    /// 优雅动画开关（关 = 直接切换，减弱动态效果时强制关）
    var elegantMotion: Bool = true

    static let defaultShortcuts: [DesktopShortcut] = [
        DesktopShortcut(kindRaw: WindowKind.library.rawValue,
                        title: "曲库", relX: 0.055, relY: 0.10),
        DesktopShortcut(kindRaw: WindowKind.workshop.rawValue,
                        title: "MC 工坊", relX: 0.055, relY: 0.30),
        DesktopShortcut(kindRaw: WindowKind.soundFont.rawValue,
                        title: "音色", relX: 0.055, relY: 0.50),
        DesktopShortcut(kindRaw: WindowKind.settings.rawValue,
                        title: "设置", relX: 0.055, relY: 0.70),
    ]
}

// 逐字段容错解码：缺字段/单字段类型坏只回该字段默认，
/// 不让整份配置重置（旧版合成 Codable 任一字段缺失即全丢）。
extension DesktopShortcut {
    private enum CodingKeys: String, CodingKey {
        case id, kindRaw, title, relX, relY, isUserModule, note
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = ((try? c.decodeIfPresent(UUID.self, forKey: .id))
              ?? nil) ?? UUID()
        kindRaw = ((try? c.decodeIfPresent(String.self,
                    forKey: .kindRaw)) ?? nil) ?? ""
        title = ((try? c.decodeIfPresent(String.self,
                  forKey: .title)) ?? nil) ?? ""
        relX = ((try? c.decodeIfPresent(Double.self, forKey: .relX))
                ?? nil) ?? 0.055
        relY = ((try? c.decodeIfPresent(Double.self, forKey: .relY))
                ?? nil) ?? 0.10
        isUserModule = ((try? c.decodeIfPresent(Bool.self,
                         forKey: .isUserModule)) ?? nil) ?? false
        note = ((try? c.decodeIfPresent(String.self, forKey: .note))
                ?? nil) ?? ""
    }
}

extension DesktopConfig {
    private enum CodingKeys: String, CodingKey {
        case shortcuts, hiddenKinds, showIcons, showWidget
        case blurPercent, elegantMotion
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        shortcuts = ((try? c.decodeIfPresent(
            [DesktopShortcut].self, forKey: .shortcuts)) ?? nil)
            ?? DesktopConfig.defaultShortcuts
        hiddenKinds = ((try? c.decodeIfPresent(
            [String].self, forKey: .hiddenKinds)) ?? nil) ?? []
        showIcons = ((try? c.decodeIfPresent(Bool.self,
                      forKey: .showIcons)) ?? nil) ?? true
        showWidget = ((try? c.decodeIfPresent(Bool.self,
                       forKey: .showWidget)) ?? nil) ?? true
        blurPercent = ((try? c.decodeIfPresent(Double.self,
                        forKey: .blurPercent)) ?? nil) ?? 12
        elegantMotion = ((try? c.decodeIfPresent(Bool.self,
                          forKey: .elegantMotion)) ?? nil) ?? true
    }
}

@MainActor
final class DesktopStore: ObservableObject {
    static let shared = DesktopStore()
    @Published private(set) var config: DesktopConfig {
        didSet { save() }
    }
    private let key = "desktopConfigV1"
    /// 快捷方式数量上限：图标层全量渲染，防无上限堆叠/耗帧
    static let maxShortcuts = 24
    /// 模块被隐藏时的回调（ContentView 接线到 WindowManager.close）：
    /// DesktopStore 不持有 WindowManager，靠回调解耦；
    /// 隐藏即关本体，不只藏入口。未接线时任务栏/DesktopView
    /// 的可见性过滤仍保证藏得住。
    var onHideKind: (@MainActor (WindowKind) -> Void)?

    init() {
        if let data = UserDefaults.standard.data(forKey: key) {
            if let decoded = try? JSONDecoder().decode(
                DesktopConfig.self, from: data) {
                config = Self.sanitized(decoded)
            } else {
                // 损坏先备份 .bak（不覆盖旧备份）再写默认
                CorruptDataBackup.backup(key: key, data: data)
                config = DesktopConfig()
                save()
            }
        } else {
            config = DesktopConfig()
        }
    }

    /// 坏数据清洗：坐标钳制、目标窗口不存在的快捷方式丢弃、
    /// 设置永不隐藏、模糊强度钳制。
    private static func sanitized(_ c: DesktopConfig) -> DesktopConfig {
        var c = c
        // id 去重（重复 UUID 使 ForEach 身份冲突、拖动/选中串扰，
        // 首个保留）+ 数量上限
        var seenIDs = Set<UUID>()
        c.shortcuts = Array(c.shortcuts.compactMap { s -> DesktopShortcut? in
            guard s.kind != nil, seenIDs.insert(s.id).inserted
            else { return nil }
            var s = s
            s.relX = min(0.97, max(0.03, s.relX.isFinite ? s.relX : 0.055))
            s.relY = min(0.95, max(0.05, s.relY.isFinite ? s.relY : 0.10))
            s.title = String(s.title.prefix(24))
            s.note = String(s.note.prefix(80))
            return s
        }.prefix(maxShortcuts))
        // 排序落盘：Set 转 Array 顺序随机使 onChange 误触发
        c.hiddenKinds = Array(Set(c.hiddenKinds.filter {
            $0 != WindowKind.settings.rawValue
                && WindowKind(rawValue: $0) != nil
        })).sorted()
        c.blurPercent = min(30, max(0,
            c.blurPercent.isFinite ? c.blurPercent : 12))
        return c
    }

    private func save() {
        if let data = try? JSONEncoder().encode(config) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    func isHidden(_ kind: WindowKind) -> Bool {
        config.hiddenKinds.contains(kind.rawValue)
    }

    /// 删除内置模块 = 隐藏（可恢复）；设置拒绝隐藏防锁死。
    /// 隐藏同时经 onHideKind 关闭该窗口本体（任务栏/
    /// DesktopView/菜单可见性口径一致，见 ContentView）。
    func setHidden(_ kind: WindowKind, hidden: Bool) {
        guard kind != .settings else { return }
        var kinds = Set(config.hiddenKinds)
        if hidden { kinds.insert(kind.rawValue) }
        else { kinds.remove(kind.rawValue) }
        let sorted = Array(kinds).sorted()
        // 集合未变不赋值：防 didSet 整份写盘 + 无意义广播
        if sorted != config.hiddenKinds {
            config.hiddenKinds = sorted
        }
        if hidden { onHideKind?(kind) }
    }

    func addShortcut(kind: WindowKind, title: String,
                     userModule: Bool, note: String = "") {
        guard config.shortcuts.count < Self.maxShortcuts else { return }
        // 3×4 网格找首个空位（旧版按 count 循环，第 13 个起
        // 与已有图标精确重叠，删除后再加也重叠）；全满则
        // 阶梯偏移叠放，不精确重合
        var slot: (x: Double, y: Double)?
        for row in 0..<4 where slot == nil {
            for col in 0..<3 {
                let x = 0.055 + Double(col) * 0.09
                let y = 0.10 + Double(row) * 0.20
                let occupied = config.shortcuts.contains {
                    abs($0.relX - x) < 0.01 && abs($0.relY - y) < 0.01
                }
                if !occupied { slot = (x, y); break }
            }
        }
        let n = config.shortcuts.count
        let pos = slot ?? (x: 0.055 + Double(n % 5) * 0.018,
                           y: 0.10 + Double(n % 5) * 0.03)
        config.shortcuts.append(DesktopShortcut(
            kindRaw: kind.rawValue,
            title: title.isEmpty ? kind.title : String(title.prefix(24)),
            relX: pos.x, relY: pos.y,
            isUserModule: userModule,
            note: String(note.prefix(80))))
    }

    func updateShortcut(_ shortcut: DesktopShortcut) {
        guard let i = config.shortcuts.firstIndex(
            where: { $0.id == shortcut.id }) else { return }
        // 清洗后为空（kind 无效）直接移除，不把未清洗原值
        // 塞回留隐形快捷方式
        if let cleaned = Self.sanitized(
            DesktopConfig(shortcuts: [shortcut])).shortcuts.first {
            config.shortcuts[i] = cleaned
        } else {
            config.shortcuts.remove(at: i)
        }
    }

    func removeShortcut(id: UUID) {
        config.shortcuts.removeAll { $0.id == id }
    }

    func moveShortcut(id: UUID, relX: Double, relY: Double) {
        guard let i = config.shortcuts.firstIndex(
            where: { $0.id == id }) else { return }
        // NaN 经 min/max 仍为 NaN：写进 config 后 JSONEncoder
        // 抛错、整个桌面配置从此永不持久化。非有限值保留原位
        if relX.isFinite {
            config.shortcuts[i].relX = min(0.97, max(0.03, relX))
        }
        if relY.isFinite {
            config.shortcuts[i].relY = min(0.95, max(0.05, relY))
        }
    }

    /// 恢复默认桌面只重置图标/小部件/隐藏，保留模糊与动画偏好
    func resetDesktop() {
        config = DesktopConfig(
            blurPercent: config.blurPercent,
            elegantMotion: config.elegantMotion)
    }

    func setShowIcons(_ v: Bool) { config.showIcons = v }
    func setShowWidget(_ v: Bool) { config.showWidget = v }
    func setBlurPercent(_ v: Double) {
        // 同 moveShortcut：NaN 入 config 会毒化整份持久化
        guard v.isFinite else { return }
        config.blurPercent = min(30, max(0, v))
    }
    func setElegantMotion(_ v: Bool) { config.elegantMotion = v }
}

// MARK: - 桌面层（图标 + 小部件，窗口之下）

struct DesktopLayerView: View {
    let size: CGSize
    @EnvironmentObject private var desktop: DesktopStore
    @EnvironmentObject private var windows: WindowManager
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let pal = Palette(isDark: scheme == .dark)
        ZStack {
            // 26.4.5：删桌面全屏 Material——旧版先把壁纸整层
            // 糊掉，窗口玻璃再模糊一层已糊的图，模糊自然不
            // 生效且白耗一层全屏离屏渲染。壁纸保持清晰莫奈
            // 细节，只由窗口/菜单/小部件的玻璃去模糊它。
            if desktop.config.showIcons {
                ForEach(desktop.config.shortcuts) { shortcut in
                    if let kind = shortcut.kind,
                       !desktop.isHidden(kind) {
                        DesktopIconView(shortcut: shortcut, pal: pal,
                                    desktopSize: size) {
                            windows.openWindow(kind)
                        }
                        .position(
                            x: shortcut.relX * size.width,
                            y: shortcut.relY * size.height)
                    }
                }
            }
            // 有最大化窗口时不画小部件：旧版透过窗口毛玻璃
            // 压在窗口内容上像浮层；窄桌面收窄不压窗口标题栏
            if desktop.config.showWidget,
               !WindowKind.allCases.contains(where: {
                   let s = windows.state($0)
                   return s.open && !s.minimized && s.maximized
               }) {
                let widgetW = min(320, max(200, size.width * 0.34))
                NowPlayingWidgetView(pal: pal)
                    .frame(width: widgetW)
                    .position(x: size.width - widgetW / 2 - 14,
                              y: 64)
                    .transition(.opacity.combined(
                        with: .scale(scale: 0.96)))
            }
        }
        .animation(reduceMotion || !desktop.config.elegantMotion
                   ? nil : .spring(response: 0.38, dampingFraction: 0.86),
                   value: desktop.config.showWidget)
        .animation(reduceMotion || !desktop.config.elegantMotion
                   ? nil : .spring(response: 0.38, dampingFraction: 0.86),
                   value: desktop.config.showIcons)
    }
}

private struct DesktopIconView: View {
    let shortcut: DesktopShortcut
    let pal: Palette
    let desktopSize: CGSize
    let onOpen: () -> Void
    @EnvironmentObject private var desktop: DesktopStore
    @State private var dragOffset: CGSize = .zero
    @State private var selected = false

    var body: some View {
        VStack(spacing: 5) {
            Image(systemName: shortcut.kind?.icon ?? "square.grid.2x2")
                .font(.system(size: 21, weight: .medium))
                .foregroundStyle(pal.text)
                .frame(width: 52, height: 52)
                .background(pal.cardFill,
                            in: RoundedRectangle(cornerRadius: 15))
                .overlay(RoundedRectangle(cornerRadius: 15).stroke(
                    selected ? pal.borderStrong : pal.glassHighlight,
                    lineWidth: 1))
            Text(shortcut.title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(pal.text)
                .lineLimit(1)
                .padding(.horizontal, 7).padding(.vertical, 2)
                .frame(maxWidth: 84)
                // 审计：标签裸字压莫奈色块，阴影救不了浅色
                // 块；加 barGlass 液态玻璃胶囊底（material+
                // 0.76 底），任意壁纸色上可读
                .liquidGlass(in: Capsule(), base: pal.barGlass)
                .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
        }
        .offset(dragOffset)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { onOpen() }
        .onTapGesture { selected.toggle() }
        .gesture(
            DragGesture(minimumDistance: 6)
                .onChanged { dragOffset = $0.translation }
                .onEnded { value in
                    // 松手落位并记忆（占比坐标，store 钳制防跑屏）
                    desktop.moveShortcut(
                        id: shortcut.id,
                        relX: shortcut.relX + Double(
                            value.translation.width
                                / max(1, desktopSize.width)),
                        relY: shortcut.relY + Double(
                            value.translation.height
                                / max(1, desktopSize.height)))
                    dragOffset = .zero
                })
        .contextMenu {
            Button { onOpen() } label: {
                Label("打开", systemImage: "arrow.up.forward.app")
            }
            Button(role: .destructive) {
                desktop.removeShortcut(id: shortcut.id)
            } label: {
                Label("删除快捷方式", systemImage: "trash")
            }
        }
        .accessibilityLabel("桌面图标 \(shortcut.title)，双击打开")
    }
}

/// 正在播放小部件：曲名/进度/播放暂停，空状态给导入提示。
struct NowPlayingWidgetView: View {
    let pal: Palette
    @EnvironmentObject private var desktop: DesktopStore
    @EnvironmentObject private var engine: PlayerEngine
    @EnvironmentObject private var windows: WindowManager

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Circle().fill(engine.isPlaying ? pal.green : pal.faint)
                    .frame(width: 6, height: 6)
                Text("正在播放")
                    .font(.system(size: 10, weight: .bold))
                    .tracking(2)
                    .foregroundStyle(pal.faint)
                Spacer()
                Text("\(formatTime(engine.position)) / "
                     + formatTime(engine.duration))
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(pal.faint)
            }
            Text(engine.currentSong?.title ?? "未打开曲目")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(pal.text)
                .lineLimit(1)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(pal.glassFill)
                    Capsule().fill(pal.accent)
                        .frame(width: geo.size.width * progress)
                }
            }
            .frame(height: 4)
            HStack(spacing: 10) {
                Button {
                    engine.togglePlay()
                } label: {
                    Image(systemName: engine.isPlaying
                          ? "pause.fill" : "play.fill")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(pal.onAccent)
                        .frame(width: 38, height: 38)
                        .background(pal.accent, in: Circle())
                }
                .buttonStyle(PressScaleButtonStyle())
                .disabled(engine.currentSong == nil)
                .opacity(engine.currentSong == nil ? 0.4 : 1)
                Button {
                    windows.openWindow(.transport)
                } label: {
                    Text("打开走带")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(pal.secondary)
                }
                .buttonStyle(.plain)
                Spacer()
            }
        }
        .padding(13)
        .background {
            // 小部件同窗口毛玻璃：material 真模糊 + 加实底色，
            // 空状态也不发白、下层不透字
            ZStack {
                if let material = pal.blurMaterial(
                    blurPercent: desktop.config.blurPercent) {
                    RoundedRectangle(cornerRadius: 20)
                        .fill(material)
                }
                RoundedRectangle(cornerRadius: 20)
                    .fill(pal.windowGlass(
                        blurPercent: desktop.config.blurPercent))
                // 原生液态玻璃边缘层（同窗口）
                Color.clear.glassEffect(
                    .regular,
                    in: RoundedRectangle(cornerRadius: 20))
            }
        }
        .overlay(RoundedRectangle(cornerRadius: 20).stroke(
            LinearGradient(colors: [pal.glassHighlight, .clear],
                           startPoint: .top, endPoint: .bottom),
            lineWidth: 1))
        .shadow(color: .black.opacity(0.28), radius: 12, y: 4)
    }

    private var progress: Double {
        guard engine.duration > 0 else { return 0 }
        return min(1, max(0, engine.position / engine.duration))
    }
}
