import SwiftUI
import UIKit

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

/// 全局布局规范（治混乱：间距/圆角/栏高只此一套，各页引用，
/// 不再 6/8/10/12/16 随手混用）：页边距 12、卡内距 12、
/// 工具栏高 40、卡圆角 14、胶囊控件、窗口圆角 16。
enum Layout {
    static let page: CGFloat = 12
    static let card: CGFloat = 12
    static let gap: CGFloat = 8
    static let toolbar: CGFloat = 40
    static let cardRadius: CGFloat = 14
    static let chipHeight: CGFloat = 32
}

extension View {
    /// 关键文字防截断：单行 + 允许收紧/缩放（动态字体大字号、
    /// 长曲名、窄屏时先缩字不切字）。正文段落不要用（应换行）。
    func keyText(minScale: CGFloat = 0.75) -> some View {
        lineLimit(1)
            .minimumScaleFactor(minScale)
            .allowsTightening(true)
            .truncationMode(.tail)
    }
    /// 键盘上方「完成」条：搜索/输入框统一收键盘入口，
    /// 不靠用户猜下滑手势。配合 scrollDismissesKeyboard。
    func keyboardDoneBar() -> some View {
        toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("完成") {
                    UIApplication.shared.sendAction(
                        #selector(UIResponder.resignFirstResponder),
                        to: nil, from: nil, for: nil)
                }
            }
        }
    }
}

/// 状态栏/键盘/UIKit 弹层深浅同步：preferredColorScheme 只管
/// SwiftUI 层，状态栏文字、键盘、文档选择器/分享面板走 window
/// 的 overrideUserInterfaceStyle。根视图按有效 scheme 同步它，
/// 手动深/浅与跟随系统（scheme 已解析）都一致：
/// 深色主题 → .dark → 状态栏白字；浅色 → .light → 黑字。
enum InterfaceStyleSync {
    @MainActor
    static func apply(isDark: Bool) {
        let style: UIUserInterfaceStyle = isDark ? .dark : .light
        for scene in UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene }) {
            for window in scene.windows
            where window.overrideUserInterfaceStyle != style {
                window.overrideUserInterfaceStyle = style
            }
        }
    }
}

/// 统一胶囊按钮样式（替代各页 .bordered 系统蓝/灰混搭）：
/// panelAlt 底 + border 边 + 主文字；danger 时红字。
struct ChipButtonStyle: ButtonStyle {
    let pal: Palette
    var danger = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(danger ? pal.danger : pal.text)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .padding(.horizontal, 10)
            .frame(minHeight: Layout.chipHeight)
            .background(pal.glassFill, in: Capsule())
            .overlay(Capsule().stroke(
                LinearGradient(colors: [pal.glassHighlight, .clear],
                               startPoint: .top, endPoint: .bottom),
                lineWidth: 1))
            .contentShape(Capsule())
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

/// 音色小标签（音轨行 / 混音台 / 每轨音色行共用）：单独指定过
/// 用浅灰 greenSoft 底 + green 字（绿只作已指定标记），
/// 跟随全局用中性底 + 次级字，
/// 深浅主题都靠 Palette 取色，不写死颜色。
struct TimbreTag: View {
    let text: String
    let pal: Palette
    var assigned = false

    var body: some View {
        Text(text)
            .font(.system(size: 9, weight: assigned ? .semibold : .regular))
            // 已指定浅灰底配主文字（同安卓 TimbreTag），
            // 绿字在浅灰底对比度不足
            .foregroundStyle(assigned ? pal.text : pal.secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .padding(.horizontal, 6)
            .frame(minHeight: 16)
            .background(assigned ? pal.greenSoft : pal.panelAlt,
                        in: Capsule())
            .overlay(Capsule().stroke(pal.border, lineWidth: 1))
            .accessibilityLabel("音色 \(text)")
    }
}

/// 黑白灰 DAW 配色：深色近黑层级 + 近白主操作，浅色反转
/// （近白层级 + 近黑主操作），音轨/波形/电平均灰阶，
/// 仅危险/静音/过载保留克制红。默认跟随系统，
/// 手动选浅/深才固定。
/// 系统切换时 preferredColorScheme(nil) 实时跟。正文对比度 ≥4.5:1
/// （主文字 12.13/13.44、次级 7.86/7.33、弱文字 5.25/5.48，深/浅）。
/// 胶囊菜单/页签 + 圆角矩形窗口按钮 + 16pt 圆角窗口卡片，高密度小字号。
struct Palette {
    let isDark: Bool

    // 桌面 / 外壳（黑白灰：深色近黑层级 / 浅色反转近白层级，
    // 聚焦靠明暗差，不用彩色光晕）
    var desktopTop: Color { isDark ? hex(0x2B2B30) : hex(0xFFFFFF) }
    var desktopBottom: Color { isDark ? hex(0x0A0A0B) : hex(0xE8E8EC) }
    /// 玻璃胶囊（26.3.0）：半透明填充 + 顶部高光发丝，无硬边框；
    /// 层级靠透明度与光感，不靠描边。浅色为白玻璃。
    var glassFill: Color { isDark ? Color.white.opacity(0.07)
                                  : Color.black.opacity(0.045) }
    var glassHighlight: Color { isDark ? Color.white.opacity(0.22)
                                       : Color.black.opacity(0.10) }
    /// 窗口毛玻璃：68% 不透明底 + material 真背景模糊。
    /// 旧值 40% 底 + ultraThin 太透，下层文字/网格形状透出抢读；
    /// 现底色加实、material 升档（见 blurMaterial），下层只剩
    /// 模糊光影。浅色为白玻璃。此静态值 = 默认 12% 档，供
    /// 无设置上下文处（标题栏等叠在窗底之上的层）使用。
    var windowGlass: Color { isDark ? hex(0x0B0B0D).opacity(0.68)
                                    : Color.white.opacity(0.68) }
    /// 模糊设置（0~30%）生效：0% 去 material 且底色全不透明；
    /// 默认 12% = regularMaterial 真模糊 + 68% 底；越高
    /// material 越厚、底色只略透（下限 58%，不再透到 28%），
    /// 保证任何档位下层都不透字。返回值 nil = 不叠 material。
    func blurMaterial(blurPercent: Double) -> Material? {
        switch blurPercent {
        case ..<0.5: return nil
        case ..<8: return .thinMaterial
        case ..<20: return .regularMaterial
        default: return .thickMaterial
        }
    }
    func windowGlass(blurPercent: Double) -> Color {
        // 12% → 0.68；30% → 下限 0.58（thickMaterial 兜底模糊）
        let opacity = blurPercent < 0.5
            ? 1.0
            : max(0.58, 0.86 - blurPercent * 0.015)
        return isDark ? hex(0x0B0B0D).opacity(opacity)
                      : Color.white.opacity(opacity)
    }
    /// 模块卡填充（26.3.8）：60% 不透明，与窗口底（默认 68%）
    /// 叠加约 87% 覆盖，卡内文字对比保持可读。
    var cardFill: Color { isDark ? hex(0x17171B).opacity(0.60)
                                 : Color.white.opacity(0.60) }
    /// 悬浮条玻璃（任务栏，26.4.0 同安卓 BarGlass）：比窗口玻璃
    /// 更实（78% 不透明），四边留白浮在桌面上保文字对比。
    var barGlass: Color { isDark ? hex(0x17171B).opacity(0.78)
                                 : Color.white.opacity(0.78) }
    var chrome: Color { isDark ? hex(0x0A0A0A) : hex(0xF7F7F7) }
    var windowBG: Color { isDark ? hex(0x101010) : hex(0xFFFFFF) }
    var panel: Color { isDark ? hex(0x161616) : hex(0xF7F7F7) }
    var panelAlt: Color { isDark ? hex(0x1E1E1E) : hex(0xECECEC) }
    var titleFocused: Color { isDark ? hex(0x1E1E1E) : hex(0xECECEC) }
    var titleUnfocused: Color { isDark ? hex(0x0A0A0A) : hex(0xF2F2F2) }
    var headerBG: Color { isDark ? hex(0x0A0A0A) : hex(0xF7F7F7) }

    // 文字
    var text: Color { isDark ? hex(0xF2F2F2) : hex(0x111111) }
    var secondary: Color { isDark ? hex(0xB8B8B8) : hex(0x4D4D4D) }
    var faint: Color { isDark ? hex(0x8E8E8E) : hex(0x6E6E6E) }
    var border: Color { isDark ? Color.white.opacity(0.14)
                               : Color.black.opacity(0.16) }
    var borderStrong: Color { isDark ? Color.white.opacity(0.28)
                                     : Color.black.opacity(0.30) }

    // 强调 / 状态：accent 中性化（深色近白 / 浅色近黑），
    // 白（浅色为黑）只给主操作与选中态；危险/静音红克制保留，
    // 独奏/循环/AB 激活态同为白底黑字（浅色反转）。
    var accent: Color { isDark ? hex(0xF2F2F2) : hex(0x111111) }
    /// 唯一彩色点缀：只给状态点/已覆盖标记/成功与进度，
    /// 绝不做绿框/光晕/大面积填充（26.4.0 选中底改浅灰）。
    var green: Color { isDark ? hex(0x3DDC84) : hex(0x1E9E57) }
    /// 选中浅灰底（26.4.0 同安卓 greenSoft 值：深色白 16% /
    /// 浅色黑 10%）：选中 chip / 已覆盖行 / 收藏选中底，
    /// 绿只留状态点，不再铺选中底色。
    var greenSoft: Color { isDark ? Color.white.opacity(0.16)
                                  : Color.black.opacity(0.10) }
    var onAccent: Color { isDark ? hex(0x111111) : .white }
    var playGreen: Color { accent } // 主操作填充（名沿旧，值已中性）
    var danger: Color { isDark ? hex(0xE08A8A) : hex(0xC04545) }
    var playhead: Color { isDark ? hex(0xE08A8A) : hex(0xC04545) }
    var loopYellow: Color { accent }
    var loopFill: Color { accent.opacity(isDark ? 0.14 : 0.10) }
    var abHighlight: Color { loopFill }
    var soloYellow: Color { accent }
    var muteRed: Color { hex(0xC04545) }
    /// 关闭按钮：红底（浅红填充）+ 红字，与最小化/最大化灰底区分
    var closeBG: Color { danger.opacity(isDark ? 0.22 : 0.14) }
    /// 聚焦窗框（中性强边框，无彩色光晕）
    var focusGlow: Color { borderStrong }

    // 编辑区
    var laneBG: Color { isDark ? hex(0x0A0A0A) : hex(0xFFFFFF) }
    var laneAlt: Color { isDark ? hex(0x141414) : hex(0xF2F2F2) }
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
    var keyBlack: Color { isDark ? hex(0x000000) : hex(0x1A1A1A) }
    var keyLabel: Color { hex(0x666666) }

    // LCD 走带屏（黑白灰：深色纯黑底近白字 / 浅色灰底近黑字）
    var displayBG: Color { isDark ? hex(0x000000) : hex(0xECECEC) }
    var displayText: Color { isDark ? hex(0xF2F2F2) : hex(0x111111) }
    var displayDim: Color { isDark ? hex(0x8E8E8E) : hex(0x6E6E6E) }

    // 电平表（灰阶，顶部过载红保留）
    var meterBG: Color { isDark ? hex(0x1E1E1E) : hex(0xECECEC) }
    var meterGreen: Color { isDark ? hex(0xB8B8B8) : hex(0x4D4D4D) }
    var meterYellow: Color { isDark ? hex(0xF2F2F2) : hex(0x111111) }
    var meterRed: Color { isDark ? hex(0xE08A8A) : hex(0xC04545) }
    var faderTrack: Color { isDark ? hex(0x262626) : hex(0xD9D9D9) }
    var faderThumb: Color { isDark ? hex(0xF2F2F2) : hex(0xFFFFFF) }

    var staffBG: Color { isDark ? hex(0x141414) : hex(0xFFFFFF) }

    private func hex(_ value: Int) -> Color {
        Color(red: Double((value >> 16) & 0xFF) / 255,
              green: Double((value >> 8) & 0xFF) / 255,
              blue: Double(value & 0xFF) / 255)
    }

    static func channelColor(_ channel: Int, dark: Bool) -> Color {
        // 音轨灰阶：16 通道以明度区分（相邻通道明度跳开），
        // 深色亮灰→中灰、浅色近黑→中灰，波形/音符统一灰阶。
        let darkPalette: [Int] = [
            0xE8E8E8, 0x9A9A9A, 0xC8C8C8, 0x767676,
            0xD8D8D8, 0x8A8A8A, 0xB8B8B8, 0x666666,
            0xF2F2F2, 0xA8A8A8, 0x7E7E7E, 0xCECECE,
            0x5C5C5C, 0xDEDEDE, 0x929292, 0xB0B0B0,
        ]
        let lightPalette: [Int] = [
            0x1A1A1A, 0x6E6E6E, 0x3D3D3D, 0x8C8C8C,
            0x2B2B2B, 0x7A7A7A, 0x4D4D4D, 0x9C9C9C,
            0x111111, 0x5C5C5C, 0x848484, 0x333333,
            0xA8A8A8, 0x262626, 0x666666, 0x454545,
        ]
        let v = (dark ? darkPalette : lightPalette)[((channel % 16) + 16) % 16]
        return Color(red: Double((v >> 16) & 0xFF) / 255,
                     green: Double((v >> 8) & 0xFF) / 255,
                     blue: Double(v & 0xFF) / 255)
    }

    /// 力度灰阶：弱→灰、强→近白（深色）/近黑（浅色），
    /// 明度与不透明度随力度上升。
    static func velocityColor(_ velocity: Int, dark: Bool) -> Color {
        let t = min(1, max(0, Double(velocity) / 127))
        let v = dark ? 0.38 + 0.57 * t : 0.62 - 0.55 * t
        return Color(red: v, green: v, blue: v)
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
    @Published var phoneTab: WindowKind = .project {
        didSet {
            guard !isPhoneBacking, oldValue != phoneTab else { return }
            phoneHistory.append(oldValue)
            if phoneHistory.count > 20 {
                phoneHistory.removeFirst(phoneHistory.count - 20)
            }
            phoneHistoryCount = phoneHistory.count
        }
    }
    private var phoneHistory: [WindowKind] = []
    private var isPhoneBacking = false
    @Published private(set) var phoneHistoryCount = 0

    /// 手机返回上一页（顶栏返回键，同安卓系统返回关窗逻辑）
    func phoneBack() {
        guard let prev = phoneHistory.popLast() else { return }
        isPhoneBacking = true
        phoneTab = prev
        isPhoneBacking = false
        phoneHistoryCount = phoneHistory.count
    }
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
/// accent 填充 + onAccent 字，未选透明；等宽平分。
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
                        .keyText(minScale: 0.7)
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: 28)
                        .background(selected ? pal.accent : Color.clear,
                                    in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(PressScaleButtonStyle())
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(3)
        .background(pal.glassFill, in: Capsule())
        .overlay(Capsule().stroke(
            LinearGradient(colors: [pal.glassHighlight, .clear],
                           startPoint: .top, endPoint: .bottom),
            lineWidth: 1))
        .animation(reduceMotion ? nil : .snappy(duration: 0.22),
                   value: selection)
    }
}

/// 进度条：胶囊轨道 + green 填充（进度=状态点缀，无渐变）。
/// 填充用 scaleEffect 横向缩放（transform-only，不触发布局），
/// fraction 变化平滑过渡；减弱动态效果时直接落位。
struct GradientProgressBar: View {
    let fraction: Double
    let pal: Palette
    var height: CGFloat = 6
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Capsule().fill(pal.panelAlt)
            .overlay(alignment: .leading) {
                Capsule()
                    .fill(pal.green)
                    .scaleEffect(x: max(0.001, min(1, max(0, fraction))),
                                 y: 1, anchor: .leading)
            }
            .clipShape(Capsule())
        .frame(height: height)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.25),
                   value: fraction)
        .accessibilityElement()
        .accessibilityValue("\(Int(min(1, max(0, fraction)) * 100))%")
    }
}

// MARK: - 模块化组件（v2.0.12：每页/窗口统一模块体系）

/// 模块头：绿点 + 编号 + 字距小标签标题（+ 可选尾部计数/操作）。
/// compact=true 时只留编号+绿点（走带/工具栏等高度受限处，
/// 标题走 accessibilityLabel，不占宽）。
struct ModuleHeader<Trailing: View>: View {
    let number: String
    let title: String
    let pal: Palette
    var compact = false
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(pal.green).frame(width: 6, height: 6)
            Text(number)
                .font(.system(size: 10, weight: .semibold,
                              design: .monospaced))
                .foregroundStyle(pal.faint)
            if !compact {
                Text(title)
                    .font(.system(size: 15, weight: .bold))
                    .tracking(1)
                    .foregroundStyle(pal.text)
                    .keyText()
            }
            Spacer(minLength: 0)
            trailing()
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(number) \(title)")
    }
}

extension ModuleHeader where Trailing == EmptyView {
    init(number: String, title: String, pal: Palette,
         compact: Bool = false) {
        self.init(number: number, title: title, pal: pal,
                  compact: compact) { EmptyView() }
    }
}

/// 模块卡：编号小标签头 + 内容，统一内边距 12 / 圆角 14 /
/// panel 底 + border 层级边框（中性边，绝无绿框/光晕）。
/// entranceIndex 驱动交错入场（见 ModuleEntrance）。
struct ModuleCard<Content: View, Trailing: View>: View {
    let number: String
    let title: String
    let pal: Palette
    var entranceIndex = 0
    @ViewBuilder var trailing: () -> Trailing
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ModuleHeader(number: number, title: title, pal: pal) {
                trailing()
            }
            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(pal.cardFill,
                    in: RoundedRectangle(cornerRadius: 26,
                                         style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous)
            .stroke(LinearGradient(
                colors: [pal.glassHighlight, .clear],
                startPoint: .top, endPoint: .bottom), lineWidth: 1))
        .moduleEntrance(entranceIndex)
    }
}

extension ModuleCard where Trailing == EmptyView {
    init(number: String, title: String, pal: Palette,
         entranceIndex: Int = 0,
         @ViewBuilder content: @escaping () -> Content) {
        self.init(number: number, title: title, pal: pal,
                  entranceIndex: entranceIndex,
                  trailing: { EmptyView() }, content: content)
    }
}

/// 模块交错入场：opacity + 上移 8pt（transform-only）。
/// 基础延迟 0.26s 对齐窗口 Direct Entrance（250ms）——
/// 窗口先落位、模块再依次浮现，不与窗口缩放叠帧抢戏；
/// 手机页切换（220ms）同理衔接。减弱动态效果时直接显示。
struct ModuleEntrance: ViewModifier {
    let index: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = false

    func body(content: Content) -> some View {
        content
            .opacity(shown || reduceMotion ? 1 : 0)
            .offset(y: shown || reduceMotion ? 0 : 8)
            .onAppear {
                guard !reduceMotion, !shown else { return }
                withAnimation(.easeOut(duration: 0.32)
                    .delay(0.26 + Double(min(index, 8)) * 0.045)) {
                    shown = true
                }
            }
    }
}

/// 统计格（26.3.1 模块拆细）：大数字 + 字距微标签。
struct StatTiles: View {
    let tiles: [(String, String)]
    let pal: Palette
    var entranceIndex = 0
    var body: some View {
        HStack(spacing: 8) {
            ForEach(Array(tiles.enumerated()), id: \.offset) { _, tile in
                VStack(spacing: 2) {
                    Text(tile.0)
                        .font(.system(size: 20, weight: .heavy))
                        .foregroundStyle(pal.text).keyText()
                    Text(tile.1)
                        .font(.system(size: 11)).tracking(1.5)
                        .foregroundStyle(pal.faint).keyText()
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .background(pal.cardFill,
                            in: RoundedRectangle(cornerRadius: 18,
                                                 style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 18,
                                          style: .continuous)
                    .stroke(LinearGradient(
                        colors: [pal.glassHighlight, .clear],
                        startPoint: .top, endPoint: .bottom),
                        lineWidth: 1))
            }
        }
        .moduleEntrance(entranceIndex)
    }
}

/// 窗口大标题（26.3.1，2ONE 式）：大字 + 字距微标签副题。
struct WindowBigTitle: View {
    let title: String
    let subtitle: String
    let pal: Palette
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 28, weight: .heavy))
                .foregroundStyle(pal.text).keyText()
            Text(subtitle)
                .font(.system(size: 11)).tracking(3)
                .foregroundStyle(pal.faint).keyText()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// 播放键呼吸（26.3.1）：缓慢缩放，减弱动态时停。
struct BreathingModifier: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var up = false
    func body(content: Content) -> some View {
        content
            .scaleEffect(up && !reduceMotion ? 1.06 : 1)
            .animation(reduceMotion ? nil
                       : .easeInOut(duration: 0.9)
                           .repeatForever(autoreverses: true),
                       value: up)
            .onAppear { up = true }
    }
}

extension View {
    func breathing() -> some View { modifier(BreathingModifier()) }
    func moduleEntrance(_ index: Int) -> some View {
        modifier(ModuleEntrance(index: index))
    }
}

/// 网格动态背景（26.4.2，用户预览定版）：36pt 网格白 5.5%
/// 缓慢漂移循环 14s + 右上光晕呼吸 7s + 三颗光点上浮 9s。
/// TimelineView 单层 Canvas，性能克制；优雅动画关或减弱
/// 动态效果时静止。黑白灰：深色白线、浅色黑线。
struct GridBackgroundView: View {
    @EnvironmentObject private var desktop: DesktopStore
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let animated = desktop.config.elegantMotion && !reduceMotion
        TimelineView(.animation(minimumInterval: 1.0 / 30.0,
                                paused: !animated)) { ctx in
            Canvas { g, size in
                let dark = scheme == .dark
                let t = animated
                    ? ctx.date.timeIntervalSinceReferenceDate : 0
                let cell: CGFloat = 36
                let off = CGFloat(t.truncatingRemainder(dividingBy: 14)
                                  / 14) * cell
                let line = (dark ? Color.white : Color.black)
                    .opacity(dark ? 0.055 : 0.05)
                var path = Path()
                var x = -cell + off
                while x < size.width {
                    path.move(to: CGPoint(x: x, y: 0))
                    path.addLine(to: CGPoint(x: x, y: size.height))
                    x += cell
                }
                var y = -cell + off
                while y < size.height {
                    path.move(to: CGPoint(x: 0, y: y))
                    path.addLine(to: CGPoint(x: size.width, y: y))
                    y += cell
                }
                g.stroke(path, with: .color(line), lineWidth: 1)
                // 右上光晕呼吸（7s 正弦）
                let b = animated
                    ? 0.5 + 0.5 * sin(t / 7 * 2 * .pi) : 0.5
                let glowR = size.width * (0.55 + 0.10 * b)
                let center = CGPoint(x: size.width * 0.92,
                                     y: -size.height * 0.05)
                g.fill(Path(ellipseIn: CGRect(
                        x: center.x - glowR, y: center.y - glowR,
                        width: glowR * 2, height: glowR * 2)),
                       with: .radialGradient(
                        Gradient(colors: [
                            (dark ? Color.white : Color.black)
                                .opacity(0.05 + 0.03 * b),
                            .clear]),
                        center: center, startRadius: 0,
                        endRadius: glowR))
                // 光点上浮（三颗错峰 9s）
                if animated {
                    let spots: [(CGFloat, Double)] =
                        [(0.18, 0), (0.72, 0.33), (0.48, 0.66)]
                    for (fx, delay) in spots {
                        let p = (t / 9 + delay)
                            .truncatingRemainder(dividingBy: 1)
                        let alpha = p < 0.25
                            ? p / 0.25 * 0.5 : (1 - p) / 0.75 * 0.5
                        let r: CGFloat = 2
                        g.fill(Path(ellipseIn: CGRect(
                                x: size.width * fx - r,
                                y: size.height * (1.02 - p * 0.85) - r,
                                width: r * 2, height: r * 2)),
                               with: .color(
                                (dark ? Color.white : Color.black)
                                    .opacity(alpha)))
                    }
                }
            }
        }
        .allowsHitTesting(false)
    }
}
