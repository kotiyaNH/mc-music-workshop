import SwiftUI

enum ThemeMode: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    var label: String {
        switch self {
        case .system: return "跟随系统"
        case .light: return "浅色"
        case .dark: return "深色"
        }
    }
    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
    /// 走带主题按钮三态循环：跟随系统 → 浅色 → 深色 → 跟随系统。
    /// 图标表示当前模式（不是点按后变什么），跟随态一眼可辨，
    /// 且能循环回跟随，不会一点就永久脱离系统。
    var next: ThemeMode {
        switch self {
        case .system: return .light
        case .light: return .dark
        case .dark: return .system
        }
    }
    var icon: String {
        switch self {
        case .system: return "circle.lefthalf.filled"
        case .light: return "sun.max"
        case .dark: return "moon"
        }
    }
}

/// 莫奈色 DAW 配色：浅色雾蓝主色；深色为纯深黑中性底
/// （#000/#0A0A0A/#141414/#1E1E1E，不夹色调）+ 绿色点缀，
/// 音轨保留莫奈五色。默认跟随系统，
/// 手动选浅/深才固定。
/// 系统切换时 preferredColorScheme(nil) 实时跟。正文对比度 ≥4.5:1
/// （主文字 12.13/13.44、次级 7.86/7.33、弱文字 5.25/5.48，深/浅）。
/// 胶囊菜单/页签 + 圆角矩形窗口按钮 + 16pt 圆角窗口卡片，高密度小字号。
struct Palette {
    let isDark: Bool

    // 桌面 / 外壳
    var desktopTop: Color { isDark ? hex(0x0A0A0A) : hex(0xEDF1F5) }
    var desktopBottom: Color { isDark ? hex(0x000000) : hex(0xDFE7EF) }
    var chrome: Color { isDark ? hex(0x0A0A0A) : hex(0xF4F7FA) }
    var windowBG: Color { isDark ? hex(0x141414) : hex(0xFFFFFF) }
    var panel: Color { isDark ? hex(0x141414) : hex(0xFFFFFF) }
    var panelAlt: Color { isDark ? hex(0x1E1E1E) : hex(0xE8EEF3) }
    var titleFocused: Color { isDark ? hex(0x1E1E1E) : hex(0xE8EEF3) }
    var titleUnfocused: Color { isDark ? hex(0x0A0A0A) : hex(0xEDF1F5) }
    var headerBG: Color { isDark ? hex(0x0A0A0A) : hex(0xF4F7FA) }

    // 文字
    var text: Color { isDark ? hex(0xF2F2F2) : hex(0x24303C) }
    var secondary: Color { isDark ? hex(0xB8B8B8) : hex(0x46586A) }
    var faint: Color { isDark ? hex(0x8E8E8E) : hex(0x5B6B7A) }
    var border: Color { isDark ? Color.white.opacity(0.14)
                               : Color.black.opacity(0.16) }
    var borderStrong: Color { isDark ? Color.white.opacity(0.28)
                                     : Color.black.opacity(0.30) }

    // 强调 / 状态
    var accent: Color { isDark ? hex(0x8FCB9B) : hex(0x3F6E96) }
    var onAccent: Color { isDark ? hex(0x14261A) : .white }
    var playGreen: Color { isDark ? hex(0x8FCB9B) : hex(0x3F6E96) } // 深色绿主按钮（配深字）/ 浅色雾蓝
    var danger: Color { isDark ? hex(0xE08A8A) : hex(0xB85C70) }
    var playhead: Color { isDark ? hex(0xE08A8A) : hex(0xC65B5B) }
    var loopYellow: Color { hex(0xD3B96E) }
    var loopFill: Color { loopYellow.opacity(isDark ? 0.13 : 0.20) }
    var abHighlight: Color { loopFill }
    var soloYellow: Color { hex(0xEAD9A0) }
    var muteRed: Color { hex(0xB85C70) }
    /// 关闭按钮：红底（浅红填充）+ 红字，与最小化/最大化灰底区分
    var closeBG: Color { danger.opacity(isDark ? 0.22 : 0.14) }
    /// 聚焦窗框光晕（深色绿 / 浅色雾蓝，跟随 accent 不夹杂）
    var focusGlow: Color { accent.opacity(isDark ? 0.45 : 0.35) }

    // 编辑区
    var laneBG: Color { isDark ? hex(0x0A0A0A) : hex(0xFFFFFF) }
    var laneAlt: Color { isDark ? hex(0x141414) : hex(0xF2F5F8) }
    var grid: Color { isDark ? Color.white.opacity(0.10)
                             : Color.black.opacity(0.12) }
    var gridBar: Color { isDark ? Color.white.opacity(0.30)
                                : Color.black.opacity(0.34) }
    var gridBeat: Color { isDark ? Color.white.opacity(0.16)
                                 : Color.black.opacity(0.18) }
    var gridSixteenth: Color { isDark ? Color.white.opacity(0.055)
                                      : Color.black.opacity(0.06) }
    var blackKeyRow: Color { isDark ? Color.white.opacity(0.045)
                                    : Color.black.opacity(0.055) }
    var keyWhite: Color { isDark ? hex(0xEDEDED) : hex(0xFFFFFF) }
    var keyBlack: Color { isDark ? hex(0x000000) : hex(0x2E3A47) }
    var keyLabel: Color { hex(0x46586A) }

    // LCD 走带屏（深色纯黑底 + 等宽绿字；浅色鼠尾草绿底）
    var displayBG: Color { isDark ? hex(0x000000) : hex(0xE3EDEA) }
    var displayText: Color { isDark ? hex(0x9FD8AE) : hex(0x2F6B57) }
    var displayDim: Color { isDark ? hex(0x7FBF92) : hex(0x4E7A66) }

    // 电平表
    var meterBG: Color { isDark ? hex(0x1E1E1E) : hex(0xE8EEF3) }
    var meterGreen: Color { hex(0x9DBE9C) }
    var meterYellow: Color { hex(0xEAD9A0) }
    var meterRed: Color { hex(0xE08A8A) }
    var faderTrack: Color { isDark ? hex(0x262626) : hex(0xD3DEE8) }
    var faderThumb: Color { isDark ? hex(0xF2F2F2) : hex(0xFFFFFF) }

    var staffBG: Color { isDark ? hex(0x141414) : hex(0xFFFDF6) }

    private func hex(_ value: Int) -> Color {
        Color(red: Double((value >> 16) & 0xFF) / 255,
              green: Double((value >> 8) & 0xFF) / 255,
              blue: Double(value & 0xFF) / 255)
    }

    static func channelColor(_ channel: Int, dark: Bool) -> Color {
        // 莫奈五色按声部循环：雾蓝/薰衣草紫/睡莲粉/鼠尾草绿/奶油黄，
        // 16 通道为五色深浅变体（与安卓 TrackColors 同值）。
        let darkPalette: [Int] = [
            0x8FB4D4, 0xB3A6D6, 0xE3A7B5, 0x9DBE9C,
            0xEAD9A0, 0x7FA8C4, 0xA394CC, 0xD695A6,
            0x8FB08E, 0xDFC98C, 0xA9C8E2, 0xC2B6E0,
            0xEBBCC6, 0xAECBA9, 0xF0E2B4, 0x6E97B8,
        ]
        let lightPalette: [Int] = [
            0x5E8DB0, 0x8F7FC0, 0xC97F95, 0x6F9A6E,
            0xC2A355, 0x4A7CA5, 0x7E6DB2, 0xB96E84,
            0x5F8A5E, 0xB0913F, 0x7FA8C4, 0xA394CC,
            0xD695A6, 0x8FB08E, 0xD3B96E, 0x3F6E96,
        ]
        let v = (dark ? darkPalette : lightPalette)[((channel % 16) + 16) % 16]
        return Color(red: Double((v >> 16) & 0xFF) / 255,
                     green: Double((v >> 8) & 0xFF) / 255,
                     blue: Double(v & 0xFF) / 255)
    }

    /// 力度色阶：雾蓝（弱）→ 睡莲红（强），低饱和莫奈色。
    static func velocityColor(_ velocity: Int) -> Color {
        let t = min(1, max(0, Double(velocity) / 127))
        let low = (0.50, 0.66, 0.77), high = (0.78, 0.36, 0.36)
        return Color(red: low.0 + (high.0 - low.0) * t,
                     green: low.1 + (high.1 - low.1) * t,
                     blue: low.2 + (high.2 - low.2) * t)
            .opacity(0.55 + 0.45 * t)
    }
}

extension View {
    func palette(_ scheme: ColorScheme) -> Palette {
        Palette(isDark: scheme == .dark)
    }
}

/// 按钮按压反馈（v2.0.3 动画）：按下缩到 0.96、松手弹簧回弹；
/// 系统开启「减弱动态效果」时不缩放。
struct PressScaleButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.96 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.7),
                       value: configuration.isPressed)
    }
}

/// 全局 UI 状态：导入请求、帮助弹窗
@MainActor
final class UIState: ObservableObject {
    enum ImportMode: String, Identifiable {
        case midi, soundFont
        var id: String { rawValue }
    }
    @Published var importMode: ImportMode?
    /// 导入请求序号：每次点导入都递增。旧版只靠 importMode 值变化
    /// 触发 onChange——选择器呈现失败/回调丢失时 importMode 卡在
    /// 非 nil，之后再点导入赋同值不触发，点击永远没反应。
    @Published private(set) var importRequestID = 0
    /// 导入状态提示（打开选择器/导入中/成功/失败），不许静默失败
    @Published var importStatus: String?
    private var importStatusToken = 0

    func requestImport(_ mode: ImportMode) {
        importMode = mode
        importRequestID += 1
        setImportStatus("正在打开文件选择器…", autoClear: false)
    }

    func setImportStatus(_ text: String?, autoClear: Bool = true) {
        importStatusToken += 1
        importStatus = text
        guard autoClear, text != nil else { return }
        let token = importStatusToken
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard let self, self.importStatusToken == token else { return }
            self.importStatus = nil
        }
    }

    @Published var showHelp = false
    /// 曲库「只看收藏」开关：开始菜单/工具栏磁贴与曲库内按钮共用，
    /// 磁贴点开曲库时直接落到收藏列表，不是只开窗。
    @Published var libraryFavoritesOnly = false
    /// 开始菜单「导出记录」磁贴：打开工坊并滚到导出记录区
    @Published var workshopFocusRecords = false
    /// 手机竖屏当前页（单窗口全屏 + 底部导航）
    @Published var phoneTab: WindowKind = .project
}


/// 应用版本：读包内 MARKETING_VERSION，界面不再硬编码版本号
/// （主线涨版只改 project.yml，关于/设置自动跟随）。
enum AppInfo {
    static var version: String {
        let v = Bundle.main.object(
            forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        return v.map { "v\($0)" } ?? ""
    }
}

/// 胶囊页签（v2.0.10 美化批）：替代系统 segmented，选中胶囊
/// playGreen 填充 + onAccent 字，未选透明；等宽平分。
/// 减弱动态效果时不播滑移动画。
struct CapsuleTabs<Value: Hashable>: View {
    let options: [(Value, String)]
    @Binding var selection: Value
    let pal: Palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.0) { option in
                let selected = selection == option.0
                Button {
                    selection = option.0
                } label: {
                    Text(option.1)
                        .font(.system(size: 12,
                                      weight: selected ? .semibold : .regular))
                        .foregroundStyle(selected ? pal.onAccent : pal.secondary)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity)
                        .frame(height: 28)
                        .background(selected ? pal.playGreen : Color.clear,
                                    in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(3)
        .background(pal.panelAlt, in: Capsule())
        .overlay(Capsule().stroke(pal.border, lineWidth: 1))
        .animation(reduceMotion ? nil : .snappy(duration: 0.22),
                   value: selection)
    }
}

/// 渐变进度条（v2.0.10 美化批）：胶囊轨道 + accent→鼠尾草绿渐变填充。
struct GradientProgressBar: View {
    let fraction: Double
    let pal: Palette
    var height: CGFloat = 6

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(pal.panelAlt)
                Capsule()
                    .fill(LinearGradient(
                        colors: [pal.accent, pal.meterGreen],
                        startPoint: .leading, endPoint: .trailing))
                    .frame(width: geo.size.width
                           * min(1, max(0, fraction)))
            }
        }
        .frame(height: height)
        .accessibilityElement()
        .accessibilityValue("\(Int(min(1, max(0, fraction)) * 100))%")
    }
}
