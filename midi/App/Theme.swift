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

/// 旧 DAW 布局名（清退中）：数值全部转发
/// DesignTokens 单一口径（2026-12-25 安全区
/// 统一：DAW 二级边距 16、圆角 28/16、次胶囊
/// 44），不再自成第二套 token。DAW 文件
/// （卷帘/乐谱/编辑器等）改名迁移前经此转发
/// 自动跟随新规范；新代码直接用 DesignTokens。
enum Layout {
    static let page: CGFloat = DesignTokens.dawMargin
    static let card: CGFloat = DesignTokens.gap
    static let gap: CGFloat = 8
    static let toolbar: CGFloat =
        DesignTokens.capsuleSecondaryHeight
    static let cardRadius: CGFloat =
        DesignTokens.cardRadius
    static let chipHeight: CGFloat = 32
}

/// scaledFont 的实现体：@ScaledMetric 须挂在
/// ViewModifier 上才随 Dynamic Type 环境变化重算。
struct ScaledFontModifier: ViewModifier {
    @ScaledMetric private var size: CGFloat
    private let weight: Font.Weight
    private let design: Font.Design

    init(baseSize: CGFloat, weight: Font.Weight,
         design: Font.Design,
         relativeTo style: Font.TextStyle) {
        _size = ScaledMetric(wrappedValue: baseSize,
                             relativeTo: style)
        self.weight = weight
        self.design = design
    }

    func body(content: Content) -> some View {
        content.font(.system(size: size, weight: weight,
                             design: design))
    }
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
    /// Dynamic Type 适配入口：固定设计字号按系统
    /// 大字体设置缩放（@ScaledMetric），替代
    /// .font(.system(size:)) 写死 pt——写死字号不随
    /// 设置缩放，是大字体全 App 不生效的根源。
    /// 各页把 .font(.system(size: N, weight: W))
    /// 换成 .scaledFont(size: N, weight: W) 即可，
    /// 基准字号不变、只多跟随系统缩放；relativeTo
    /// 选与设计字号接近的文本样式定缩放曲线。
    /// 本入口不设 dynamicTypeSize 上限，不阻断
    /// 无障碍大字号（布局防截断靠 keyText/换行）。
    func scaledFont(size: CGFloat,
                    weight: Font.Weight = .regular,
                    design: Font.Design = .default,
                    relativeTo style: Font.TextStyle = .body)
        -> some View {
        modifier(ScaledFontModifier(
            baseSize: size, weight: weight,
            design: design, relativeTo: style))
    }
    /// 键盘上方「完成」条：搜索/输入框统一收键盘入口，
    /// 不靠用户猜下滑手势。配合 scrollDismissesKeyboard。
    /// 签名稳定：各输入页直接 .keyboardDoneBar() 挂载。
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
            .scaledFont(size: 12, weight: .medium,
                        relativeTo: .footnote)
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
            // chip 视觉 32 高，命中扩到 44
            .expandedTouchTarget(vertical: 6)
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
            .scaledFont(size: 9,
                        weight: assigned ? .semibold : .regular,
                        relativeTo: .caption2)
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
    /// 壁纸基底（26.4.5 莫奈）：深色睡莲夜塘靛蓝、浅色
    /// 晨雾鸢尾的暖象牙→淡紫，细节色块见 GridBackgroundView。
    /// 必须半透：此色两处使用——根层径向渐变（在壁纸之下）
    /// 与 DesktopView 线性渐变（在壁纸之上、窗口之下）。
    /// 旧版不透明时桌面层把根层莫奈色块整层盖死，窗口
    /// material 只能模糊到一层平色渐变 =「模糊不生效」
    /// 的真根因。现上层渐变只压 42%→60%，色块保留
    /// 58%→40% 进入桌面与窗口 backdrop；根层半透叠在
    /// 系统窗底（深黑/浅白）上同色相，不露底色差。
    var desktopTop: Color {
        (isDark ? hex(0x26304A) : hex(0xF7F0E1)).opacity(0.42)
    }
    var desktopBottom: Color {
        (isDark ? hex(0x0B101E) : hex(0xDCE3F2)).opacity(0.60)
    }
    /// 玻璃胶囊（26.3.0）：半透明填充 + 顶部高光发丝，无硬边框；
    /// 层级靠透明度与光感，不靠描边。浅色为白玻璃。
    var glassFill: Color { isDark ? Color.white.opacity(0.12)
                                  : Color.white.opacity(0.35) }
    var glassHighlight: Color { isDark ? Color.white.opacity(0.22)
                                       : Color.black.opacity(0.10) }
    /// 窗口毛玻璃 tint（叠在 material 之上的一层）：静态值
    /// = 默认 12% 档 0.54，供无设置上下文处（标题栏等叠在
    /// 窗底之上的层）使用；带设置处走 windowGlass(blurPercent:)。
    var windowGlass: Color { isDark ? hex(0x0B0B0D).opacity(0.54)
                                    : Color.white.opacity(0.54) }
    /// 模糊设置（0~30%，与安卓 percent 语义对齐）：material
    /// 五档 + tint 不透明度连续插值，滑杆每 1% 都有可见变化
    /// （旧版三档+三档底色，12→19% 拖动零变化=假连续）。
    /// 真 backdrop 序：material 最底层先模糊其下全部内容
    /// （壁纸 + 下层窗口 + 图标），tint 再叠其上压覆盖率；
    /// 顺序反了模糊的就不是下层。各调用点 ZStack 均为此序。
    /// tint 0.68→0.34 连续降（见 windowGlassOpacity），
    /// material 同步升档变厚，等效覆盖
    /// 1-(1-material alpha)(1-tint alpha) 在默认 12% 约
    /// 82%（regular alpha 约 0.60、tint 0.544），下层文字
    /// 糊成色块不可读、只剩莫奈色晕；低档透射更高是滑杆
    /// 「少模糊」的本意。0% = 无 material + tint 1.00 真关。
    /// NaN/越界先钳制。返回值 nil = 不叠 material。
    private func clampedBlur(_ percent: Double) -> Double {
        percent.isFinite ? min(30, max(0, percent)) : 12
    }
    func blurMaterial(blurPercent: Double) -> Material? {
        switch clampedBlur(blurPercent) {
        case ..<0.5: return nil
        case ..<6: return .ultraThinMaterial
        case ..<12: return .thinMaterial
        case ..<18: return .regularMaterial
        case ..<24: return .thickMaterial
        default: return .ultraThickMaterial
        }
    }
    /// 窗底 tint 不透明度（连续）：0% 为 1（真关），>0 后
    /// 0.68 线性降到 30% 时的 0.34（12% 时 0.544，与静态
    /// windowGlass 默认档一致）；material 同步升档补覆盖，
    /// 等效覆盖不随滑杆塌陷成透字。
    func windowGlassOpacity(blurPercent: Double) -> Double {
        let percent = clampedBlur(blurPercent)
        guard percent >= 0.5 else { return 1.0 }
        return 0.68 - (percent / 30.0) * 0.34
    }
    func windowGlass(blurPercent: Double) -> Color {
        let opacity = windowGlassOpacity(blurPercent: blurPercent)
        return isDark ? hex(0x0B0B0D).opacity(opacity)
                      : Color.white.opacity(opacity)
    }
    /// 模块卡填充：55% 不透明，叠在 ≈87% 等效窗底上卡区
    /// 等效 ≈94%，卡内文字对比足；桌面图标底同此值，浮在
    /// 莫奈壁纸上靠此 + 描边与窗内卡片同层级语言。
    var cardFill: Color { isDark ? Color.white.opacity(0.10)
                                 : Color.white.opacity(0.38) }
    /// 悬浮条玻璃（任务栏/胶囊浮层）：76% 不透明，叠在
    /// liquidGlass 的 material 之上等效 ≈83%，浮在壁纸/
    /// 窗口之上文字不被下层色块抢读；旧 glassFill 0.07
    /// 透底不可读。
    var barGlass: Color { isDark ? hex(0x17171B).opacity(0.76)
                                 : Color.white.opacity(0.76) }
    // 外壳面不透明：菜单栏/任务栏外框/0% 模糊档实底，
    // 不盖窗口玻璃（在窗外）。
    var chrome: Color { isDark ? hex(0x0A0A0A) : hex(0xF7F7F7) }
    var windowBG: Color { isDark ? hex(0x101010) : hex(0xFFFFFF) }
    // 窗内面半透明（26.4.6）：旧版全不透明铺满内容区，把窗口
    // material 玻璃盖死。panel/header/lane 降到 0.5–0.65，
    // 模糊与壁纸透得出来，文字对比仍由窗底+面双层保证。
    var panel: Color { isDark ? Color.white.opacity(0.08)
                              : Color.white.opacity(0.32) }
    var panelAlt: Color { isDark ? Color.white.opacity(0.13)
                                 : Color.white.opacity(0.45) }
    var titleFocused: Color { isDark ? hex(0x1E1E1E).opacity(0.65)
                                     : hex(0xECECEC).opacity(0.65) }
    var titleUnfocused: Color { isDark ? hex(0x0A0A0A).opacity(0.50)
                                       : hex(0xF2F2F2).opacity(0.50) }
    var headerBG: Color { isDark ? hex(0x0A0A0A).opacity(0.50)
                                 : hex(0xF7F7F7).opacity(0.50) }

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
    var green: Color { isDark ? hex(0x3DDC84) : hex(0x177A44) } // 浅色旧 1E9E57 白底 3.45:1 小字不达标
    /// Toggle/Slider 专用 tint（26.4.5 审计 P0）：根视图
    /// .tint(accent) 深色近白/浅色近黑，开关开启态轨道与
    /// 白色旋钮同色、滑杆填充与拇指同色，状态不可辨。
    /// 控件一律用 green（状态色）：白旋钮/拇指在绿轨上
    /// 深浅两模式都清晰。所有 Toggle/Slider 显式标此值，
    /// 不再靠根 tint 继承。
    var controlTint: Color { green }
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
    var laneBG: Color { isDark ? hex(0x0A0A0A).opacity(0.55)
                               : Color.white.opacity(0.55) }
    var laneAlt: Color { isDark ? hex(0x141414).opacity(0.50)
                                : hex(0xF2F2F2).opacity(0.50) }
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

    var staffBG: Color { isDark ? hex(0x141414).opacity(0.65) : Color.white.opacity(0.65) }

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
            // 与全 App 同闸门：减弱动态/优雅动画关 = 瞬时，
            // 不再只停缩放却留弹簧动画在跑
            .animation(UI2Motion.resolve(
                reduceMotion: reduceMotion,
                .spring(response: 0.25, dampingFraction: 0.7)),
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
    /// 跨页导航请求（空曲页磁贴/音轨菜单等深层
    /// 入口用）：根容器与播放页按 kind 消费。
    /// 旧版这些入口只写 phoneTab/showHelp/
    /// importMode，无人观察，点了全是死钮。
    @Published private(set) var navRequestID = 0
    private(set) var navRequestKind: WindowKind?
    func requestNav(_ kind: WindowKind) {
        navRequestKind = kind
        navRequestID += 1
    }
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
                        .scaledFont(size: 12,
                                    weight: selected
                                        ? .semibold : .regular,
                                    relativeTo: .footnote)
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
                .scaledFont(size: 10, weight: .semibold,
                            design: .monospaced,
                            relativeTo: .caption)
                .foregroundStyle(pal.faint)
            if !compact {
                Text(title)
                    .scaledFont(size: 15, weight: .bold,
                            relativeTo: .subheadline)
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
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: DesignTokens.cardRadius, style: .continuous)
                .fill(LinearGradient(
                    colors: [Color.white.opacity(pal.isDark ? 0.14 : 0.42),
                             Color.white.opacity(pal.isDark ? 0.05 : 0.22)],
                    startPoint: .topLeading, endPoint: .bottomTrailing))
        }
        .overlay(RoundedRectangle(cornerRadius: DesignTokens.cardRadius, style: .continuous)
            .stroke(Color.white.opacity(pal.isDark ? 0.22 : 0.55),
                    lineWidth: 1))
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
        // 减弱动态或优雅动画关：直接显示，不留隐形帧
        let instant = reduceMotion || !UI2Motion.elegantEnabled
        content
            .opacity(shown || instant ? 1 : 0)
            .offset(y: shown || instant ? 0 : 8)
            .onAppear {
                guard !instant, !shown else { return }
                withAnimation(UI2Motion.resolve(
                    reduceMotion: reduceMotion,
                    .easeOut(duration: 0.32)
                        .delay(0.26
                               + Double(min(index, 8)) * 0.045))) {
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
                        .scaledFont(size: 20, weight: .heavy,
                                    relativeTo: .title3)
                        .foregroundStyle(pal.text).keyText()
                    Text(tile.1)
                        .scaledFont(size: 11, relativeTo: .caption)
                        .tracking(1.5)
                        .foregroundStyle(pal.faint).keyText()
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .background(pal.cardFill,
                            in: RoundedRectangle(cornerRadius: DesignTokens.smallCardRadius,
                                                 style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: DesignTokens.smallCardRadius,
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
                .scaledFont(size: 28, weight: .heavy,
                        relativeTo: .title)
                .foregroundStyle(pal.text).keyText()
            Text(subtitle)
                .scaledFont(size: 11, relativeTo: .caption)
                .tracking(3)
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

    /// 原生液态玻璃（iOS 26 glassEffect）+ 可读底：
    /// 部署目标 iOS 26，无需 availability 守卫。三层序：
    /// material 真模糊下层 → base tint 补等效覆盖（调用方
    /// 给 barGlass/windowGlass 等已抬升的底，勿传 glassFill
    /// 这类 0.07 透底）→ glassEffect 层只贡献折射边缘、
    /// 高光与 interactive 按压反馈，不承担覆盖率。
    /// 单靠 .regular 玻璃下层文字仍可辨，故可读底不可省；
    /// 玻璃层在 tint 之上、内容之下，覆盖率只增不减。
    /// interactive 只给真按钮/胶囊，静态浮层传 false。
    /// material 默认 ultraThin；跟随模糊设置的调用方传
    /// Palette.blurMaterial(blurPercent:)（0% 为 nil =
    /// 无 material，base 应传实底色真关）。
    func liquidGlass<S: Shape>(in shape: S, base: Color,
                               interactive: Bool = false,
                               material: Material? = nil)
        -> some View {
        background {
            ZStack {
                if let material {
                    shape.fill(material)
                }
                shape.fill(base)
                Color.clear.glassEffect(
                    interactive
                        ? Glass.regular.interactive()
                        : Glass.regular,
                    in: shape)
            }
        }
    }
}

/// 原生布局 token（学开源 SoundOne Design.swift 的量级自定）：
/// 页边距 20、卡间距 12、分区距 26、封面圆角随尺寸放大。
enum NativeLayout {
    // 转发 DesignTokens 单一口径（见 Layout 注释）
    static let margin: CGFloat = DesignTokens.margin
    static let gap: CGFloat = DesignTokens.gap
    static let sectionGap: CGFloat =
        DesignTokens.sectionGap
    static let heroRadius: CGFloat =
        DesignTokens.cardRadius
    static let panelRadius: CGFloat =
        DesignTokens.cardRadius
    /// 自适应档位：竖屏单列主模块，横屏/iPad 双列 bento。
    static func isWide(_ width: CGFloat) -> Bool { width >= 640 }
    /// bento 网格列数：窄屏 2 小卡，宽屏 3，大屏 4。
    static func bentoColumns(_ width: CGFloat) -> Int {
        if width >= 1024 { return 4 }
        if width >= 640 { return 3 }
        return 2
    }
}

/// bento 总览项：空状态/模块总览共用，图标左上粗字左下。
struct BentoItem: Identifiable {
    let icon: String
    let title: String
    var subtitle: String? = nil
    let action: () -> Void
    var id: String { title }
}

/// 自适应 bento 网格：adaptive 列（最小 148pt），
/// 竖屏 2 列、横屏/iPad 自动 3-4 列；高度随行数，
/// 空状态用它填满屏，不再一张卡+大面积空白。
struct BentoGrid: View {
    let items: [BentoItem]
    let pal: Palette
    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 148),
                                     spacing: NativeLayout.gap)],
                  spacing: NativeLayout.gap) {
            ForEach(items) { item in
                BentoTile(icon: item.icon, title: item.title,
                          pal: pal, subtitle: item.subtitle,
                          action: item.action)
                    .frame(height: 118)
            }
        }
    }
}

extension View {
    /// 原生玻璃胶囊：clear interactive glassEffect 折射 +
    /// 顶部高光渐变细边 + 轻投影；减弱透明度时退实底。
    /// 学 SoundOne crystal 手法，参数自定，不复制其代码。
    func nativeGlassCapsule(dark: Bool) -> some View {
        modifier(NativeGlassCapsule(dark: dark))
    }
}

private struct NativeGlassCapsule: ViewModifier {
    let dark: Bool
    @Environment(\.accessibilityReduceTransparency)
    private var solid
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        if solid {
            content
                .background(
                    Color(white: dark ? 0.20 : 0.96),
                    in: Capsule())
                .overlay(Capsule().strokeBorder(
                    Color.white.opacity(dark ? 0.36 : 0.7),
                    lineWidth: 0.8).allowsHitTesting(false))
        } else {
            content
                .background(
                    Color.black.opacity(
                        contrast == .increased ? 0.42
                            : (dark ? 0.16 : 0.05)),
                    in: Capsule())
                .background(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(0.18),
                            Color.white.opacity(0.05),
                            Color.white.opacity(0.13)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing),
                    in: Capsule())
                .glassEffect(.clear.interactive(), in: Capsule())
                .overlay(Capsule().strokeBorder(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(0.62),
                            Color.white.opacity(0.08),
                            Color.white.opacity(0.30)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing),
                    lineWidth: 0.8).allowsHitTesting(false))
                .shadow(color: .black.opacity(0.14),
                        radius: 10, y: 4)
        }
    }
}

/// 动态极光背景（2ONE 式环境色）：蓝→青→绿→紫→粉
/// 缓慢流动循环的大色晕 + 底部压暗，全屏贯通顶/底栏，
/// 不再黑灰拼色。TimelineView 24fps 单层 Canvas，
/// 每帧只算 5 个径向渐变色（色标插值），不建大对象。
/// 模糊设置 0% 或减弱动态/关优雅动画时静态深底。
struct AuroraBackgroundView: View {
    @EnvironmentObject private var desktop: DesktopStore
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// 色标循环：蓝 青 绿 紫 粉（RGB 0~1）
    private static let stops: [(Double, Double, Double)] = [
        (0.10, 0.32, 0.85), (0.05, 0.72, 0.85),
        (0.10, 0.75, 0.45), (0.48, 0.30, 0.85),
        (0.90, 0.38, 0.62),
    ]

    private func cycleColor(phase: Double, offset: Double,
                            alpha: Double) -> Color {
        let stops = Self.stops
        let total = Double(stops.count)
        var pos = (phase + offset).truncatingRemainder(dividingBy: 1)
        if pos < 0 { pos += 1 }
        let scaled = pos * total
        let index = Int(scaled) % stops.count
        let next = (index + 1) % stops.count
        let frac = scaled - Double(Int(scaled))
        let a = stops[index]
        let b = stops[next]
        return Color(red: a.0 + (b.0 - a.0) * frac,
                     green: a.1 + (b.1 - a.1) * frac,
                     blue: a.2 + (b.2 - a.2) * frac)
            .opacity(alpha)
    }

    var body: some View {
        let blurOff = desktop.config.blurPercent < 0.5
        let animated = desktop.config.elegantMotion
            && !reduceMotion && !blurOff
        TimelineView(.animation(minimumInterval: 1.0 / 24.0,
                                paused: !animated)) { ctx in
            Canvas { g, size in
                let dark = scheme == .dark
                // 静态深底（0% 档）/ 浅色奶油底
                let baseRect = Path(CGRect(origin: .zero, size: size))
                if blurOff {
                    g.fill(baseRect, with: .color(
                        dark ? Color(red: 0.04, green: 0.05,
                                     blue: 0.09)
                             : Color(red: 0.93, green: 0.94,
                                     blue: 0.97)))
                } else {
                    g.fill(baseRect, with: .linearGradient(
                        Gradient(colors: dark
                            ? [Color(red: 0.03, green: 0.10,
                                     blue: 0.22),
                               Color(red: 0.02, green: 0.03,
                                     blue: 0.08)]
                            : [Color(red: 0.82, green: 0.90,
                                     blue: 0.98),
                               Color(red: 0.94, green: 0.90,
                                     blue: 0.96)]),
                        startPoint: .zero,
                        endPoint: CGPoint(x: size.width,
                                          y: size.height)))
                    let t = animated
                        ? ctx.date.timeIntervalSinceReferenceDate : 0
                    // 一整圈变色约 36 秒，缓慢流动
                    let phase = (t / 36).truncatingRemainder(
                        dividingBy: 1)
                    let base = max(size.width, size.height)
                    let blobs: [(CGFloat, CGFloat, CGFloat,
                                 Double, Double)] = [
                        (0.10, 0.05, 0.75, 0.00, 0.85),
                        (0.92, 0.22, 0.65, 0.20, 0.75),
                        (0.75, 0.78, 0.80, 0.40, 0.70),
                        (0.08, 0.90, 0.70, 0.60, 0.65),
                        (0.48, 0.45, 0.55, 0.80, 0.55),
                    ]
                    for blob in blobs {
                        let drift = animated
                            ? CGFloat(sin(t / 14 * 2 * .pi
                                          + blob.3 * 6.28)) * 26
                            : 0
                        let center = CGPoint(
                            x: size.width * blob.0 + drift,
                            y: size.height * blob.1 - drift * 0.5)
                        let radius = base * blob.2
                        let alpha = blob.4 * (dark ? 0.62 : 0.42)
                        g.fill(Path(ellipseIn: CGRect(
                                x: center.x - radius,
                                y: center.y - radius,
                                width: radius * 2,
                                height: radius * 2)),
                               with: .radialGradient(
                                Gradient(colors: [
                                    cycleColor(phase: phase,
                                               offset: blob.3,
                                               alpha: alpha),
                                    .clear]),
                                center: center, startRadius: 0,
                                endRadius: radius))
                    }
                }
                // 顶部亮晕：环境光从上洒下（学 CoverLight
                // softLight 高光层），玻璃面透色一致
                if !blurOff {
                    let glowCenter = CGPoint(
                        x: size.width * 0.72,
                        y: -size.height * 0.08)
                    let glowRadius = max(size.width, size.height)
                    g.fill(Path(ellipseIn: CGRect(
                            x: glowCenter.x - glowRadius,
                            y: glowCenter.y - glowRadius,
                            width: glowRadius * 2,
                            height: glowRadius * 2)),
                           with: .radialGradient(
                            Gradient(colors: [
                                Color.white.opacity(
                                    dark ? 0.20 : 0.34),
                                .clear]),
                            center: glowCenter, startRadius: 0,
                            endRadius: glowRadius))
                }
                // 五档压暗（学 CoverLight stops）：顶轻压、
                // 中段放开透色、底部深压托住底栏文字
                let shade = dark
                    ? [0.18, 0.04, 0.16, 0.42, 0.56]
                    : [0.02, 0.0, 0.03, 0.08, 0.14]
                g.fill(baseRect, with: .linearGradient(
                    Gradient(stops: [
                        .init(color: .black.opacity(shade[0]),
                              location: 0),
                        .init(color: .black.opacity(shade[1]),
                              location: 0.32),
                        .init(color: .black.opacity(shade[2]),
                              location: 0.52),
                        .init(color: .black.opacity(shade[3]),
                              location: 0.84),
                        .init(color: .black.opacity(shade[4]),
                              location: 1),
                    ]),
                    startPoint: .zero,
                    endPoint: CGPoint(x: 0, y: size.height)))
            }
        }
        .allowsHitTesting(false)
    }
}

/// Bento 玻璃卡（参考图样式）：大圆角 28、半透明玻璃面、
/// 细亮边、图标左上、粗体大字左下。功能入口/模块磁贴用。
struct BentoTile: View {
    let icon: String
    let title: String
    let pal: Palette
    var subtitle: String? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 0) {
                Image(systemName: icon)
                    .scaledFont(size: 26, weight: .semibold,
                            relativeTo: .title2)
                    .foregroundStyle(pal.text)
                Spacer(minLength: 18)
                Text(title)
                    .scaledFont(size: 19, weight: .heavy,
                            relativeTo: .title3)
                    .foregroundStyle(pal.text)
                    .keyText(minScale: 0.8)
                if let subtitle {
                    Text(subtitle)
                        .scaledFont(size: 12, relativeTo: .footnote)
                        .foregroundStyle(pal.secondary)
                        .keyText()
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity,
                   alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: DesignTokens.cardRadius,
                                 style: .continuous)
                    .fill(LinearGradient(
                        colors: [
                            Color.white.opacity(
                                pal.isDark ? 0.16 : 0.45),
                            Color.white.opacity(
                                pal.isDark ? 0.05 : 0.22)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing))
            }
            .overlay(RoundedRectangle(cornerRadius: DesignTokens.cardRadius,
                                      style: .continuous)
                .stroke(Color.white.opacity(
                    pal.isDark ? 0.24 : 0.60), lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: DesignTokens.cardRadius,
                                           style: .continuous))
        }
        .buttonStyle(PressScaleButtonStyle())
        .accessibilityLabel(title)
    }
}

/// 弧形分类词（2ONE 调谐旋钮）：中心词白色放大，
/// 两侧灰色倾斜渐远，底下一排刻度线。
struct ArcCategoryPicker: View {
    let items: [String]
    let selectedIndex: Int
    let pal: Palette
    let onSelect: (Int) -> Void

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 14) {
                ForEach(Array(items.enumerated()),
                        id: \.offset) { index, item in
                    arcLabel(item: item, index: index)
                }
            }
            HStack(spacing: 5) {
                ForEach(0..<21, id: \.self) { tick in
                    Rectangle()
                        .fill(tick == 10 ? pal.text
                              : pal.faint.opacity(0.55))
                        .frame(width: 1.5,
                               height: tick == 10 ? 11 : 7)
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func arcLabel(item: String, index: Int) -> some View {
        let distance = index - selectedIndex
        let selected = distance == 0
        return Button { onSelect(index) } label: {
            Text(item)
                .scaledFont(size: selected ? 15 : 12,
                            weight: selected ? .bold : .medium,
                            relativeTo: .subheadline)
                .foregroundStyle(selected ? pal.text
                                 : pal.faint)
                .keyText(minScale: 0.8)
                .rotationEffect(.degrees(Double(distance) * 7))
                .offset(y: CGFloat(abs(distance)) * 5)
                .opacity(selected ? 1 : 0.75)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

