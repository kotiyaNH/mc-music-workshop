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

    /// 黑白灰（单色风格/黑白灰套装）零暖色：
    /// 下列暖白/暖墨/暖卡双态换中性灰阶；
    /// duet 原值逐字不变；其余套装/自定义
    /// 经 derivedHex 按套装色相保明度派生
    /// （卡片/侧栏/底栏/玻璃零暖棕）；
    /// 绿/红状态色不走 pick，恒保留。
    private var mono: Bool {
        UI2ThemeStore.shared.isMonoAppearance
    }
    private func pick(_ dark: Int, _ light: Int,
                      monoDark: Int,
                      monoLight: Int) -> Color {
        if mono {
            return hex(isDark ? monoDark : monoLight)
        }
        return Color(hex: DesignTokens.derivedHex(
            UInt32(clamping: isDark ? dark : light)))
    }
    /// 无自定义壁纸时零模糊层：material 返回
    /// nil、窗底 tint 实底（见 blurMaterial /
    /// windowGlass）。读持久化标记快照，
    /// 不跨 MainActor 隔离。
    private var hasWallpaper: Bool {
        UI2WallpaperStore.hasImageSnapshot
    }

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
        pick(0x26304A, 0xF7F0E1,
             monoDark: 0x262626, monoLight: 0xF2F2F2)
            .opacity(0.42)
    }
    var desktopBottom: Color {
        pick(0x0B101E, 0xF3EDE3,
             monoDark: 0x0A0A0A, monoLight: 0xEDEDED)
            .opacity(0.60)
    }
    /// 玻璃胶囊（26.3.0）：半透明填充 + 顶部高光发丝，无硬边框；
    /// 层级靠透明度与光感，不靠描边。浅色为白玻璃。
    var glassFill: Color {
        DesignTokens.suiteGlassTint
            .opacity(isDark ? 0.12 : 0.35)
    }
    var glassHighlight: Color {
        isDark ? DesignTokens.suiteGlassTint.opacity(0.22)
               : DesignTokens.suiteGlassInk.opacity(0.10)
    }
    /// 窗口毛玻璃 tint（叠在 material 之上的一层）：静态值
    /// = 默认 12% 档 0.54，供无设置上下文处（标题栏等叠在
    /// 窗底之上的层）使用；带设置处走 windowGlass(blurPercent:)。
    /// 无壁纸时实底（opacity 1）：底下只有画布，
    /// 半透 tint + material 是白叠模糊层。
    var windowGlass: Color {
        pick(0x0B0B0D, 0xFFFFFF,
             monoDark: 0x0A0A0A, monoLight: 0xFFFFFF)
            .opacity(hasWallpaper ? 0.54 : 1.0)
    }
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
        // 无壁纸零模糊层：无可模糊的下层内容，
        // material 一律 nil，窗底走实底 tint
        guard hasWallpaper else { return nil }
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
        // 无壁纸实底，与 blurMaterial nil 配套
        guard hasWallpaper else { return 1.0 }
        let percent = clampedBlur(blurPercent)
        guard percent >= 0.5 else { return 1.0 }
        return 0.68 - (percent / 30.0) * 0.34
    }
    func windowGlass(blurPercent: Double) -> Color {
        let opacity = windowGlassOpacity(blurPercent: blurPercent)
        return pick(0x0B0B0D, 0xFFFFFF,
                    monoDark: 0x0A0A0A,
                    monoLight: 0xFFFFFF)
            .opacity(opacity)
    }
    /// 模块卡填充：55% 不透明，叠在 ≈87% 等效窗底上卡区
    /// 等效 ≈94%，卡内文字对比足；桌面图标底同此值，浮在
    /// 莫奈壁纸上靠此 + 描边与窗内卡片同层级语言。
    var cardFill: Color {
        pick(0xF5F0E9, 0xEFE6D8,
             monoDark: 0xFFFFFF, monoLight: 0xEDEDED)
            .opacity(isDark ? 0.12 : 0.55)
    }
    /// 悬浮条玻璃（任务栏/胶囊浮层）：76% 不透明，叠在
    /// liquidGlass 的 material 之上等效 ≈83%，浮在壁纸/
    /// 窗口之上文字不被下层色块抢读；旧 glassFill 0.07
    /// 透底不可读。
    var barGlass: Color {
        pick(0x17171B, 0xFFFFFF,
             monoDark: 0x1A1A1A, monoLight: 0xFFFFFF)
            .opacity(0.76)
    }
    // 外壳面不透明：菜单栏/任务栏外框/0% 模糊档实底，
    // 不盖窗口玻璃（在窗外）。
    var chrome: Color {
        pick(0x0A0A0A, 0xFAF9F5,
             monoDark: 0x000000, monoLight: 0xF7F7F7)
    }
    var windowBG: Color {
        pick(0x101010, 0xFAF9F5,
             monoDark: 0x0A0A0A, monoLight: 0xF7F7F7)
    }
    // 窗内面半透明（26.4.6）：旧版全不透明铺满内容区，把窗口
    // material 玻璃盖死。panel/header/lane 降到 0.5–0.65，
    // 模糊与壁纸透得出来，文字对比仍由窗底+面双层保证。
    // 27.8.30 与 DesignTokens 卡面同源抬一档：
    // 深暖白提亮、浅 EFE6D8/E7D9C4，禁冷白卡。
    var panel: Color {
        pick(0xF5F0E9, 0xEFE6D8,
             monoDark: 0xFFFFFF, monoLight: 0xEDEDED)
            .opacity(isDark ? 0.10 : 0.72)
    }
    var panelAlt: Color {
        pick(0xF5F0E9, 0xE7D9C4,
             monoDark: 0xFFFFFF, monoLight: 0xE0E0E0)
            .opacity(isDark ? 0.16 : 0.80)
    }
    var titleFocused: Color {
        pick(0x2A221C, 0xE7D9C4,
             monoDark: 0x1C1C1C, monoLight: 0xE0E0E0)
            .opacity(0.65)
    }
    var titleUnfocused: Color {
        pick(0x1A1613, 0xEFE6D8,
             monoDark: 0x111111, monoLight: 0xEDEDED)
            .opacity(0.50)
    }
    var headerBG: Color {
        pick(0x0A0A0A, 0xFAF9F5,
             monoDark: 0x000000, monoLight: 0xF7F7F7)
            .opacity(0.50)
    }

    // 文字
    var text: Color {
        pick(0xF5F0E9, 0x2D2520,
             monoDark: 0xF2F2F2, monoLight: 0x1C1C1C)
    }
    // 与 DesignTokens inkSecondary/inkTertiary
    // 同值（27.8.30）：旧浅 faint 65584C 比
    // secondary 6E6258 深、层级倒挂，已修正；
    // 双态暖灰，恒 secondary 深于 faint。
    var secondary: Color {
        pick(0xC4B5A5, 0x5C4F43,
             monoDark: 0xC7C7C7, monoLight: 0x484848)
    }
    var faint: Color {
        pick(0xAEA08F, 0x6E6053,
             monoDark: 0xAEAEAE, monoLight: 0x636363)
    }
    var border: Color {
        pick(0xF5F0E9, 0x2D2520,
             monoDark: 0xFFFFFF, monoLight: 0x000000)
            .opacity(0.18)
    }
    var borderStrong: Color {
        pick(0xF5F0E9, 0x2D2520,
             monoDark: 0xFFFFFF, monoLight: 0x000000)
            .opacity(isDark ? 0.30 : 0.32)
    }

    // 强调 / 状态：accent 中性化（深色近白 / 浅色近黑），
    // 白（浅色为黑）只给主操作与选中态；危险/静音红克制保留，
    // 独奏/循环/AB 激活态同为白底黑字（浅色反转）。
    var accent: Color {
        pick(0xF5F0E9, 0x2D2520,
             monoDark: 0xF2F2F2, monoLight: 0x1C1C1C)
    }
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
    var greenSoft: Color {
        isDark ? DesignTokens.suiteGlassTint.opacity(0.16)
               : DesignTokens.suiteGlassInk.opacity(0.10)
    }
    var onAccent: Color { isDark ? hex(0x111111) : .white }
    var playGreen: Color { accent } // 主操作填充（名沿旧，值已中性）
    // 浅 danger 旧 C04545 压浅面板 4.43:1，
    // 压深 B83A3A（5.0:1）
    var danger: Color { isDark ? hex(0xE08A8A) : hex(0xB83A3A) }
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
    var laneBG: Color {
        pick(0x0A0A0A, 0xFAF9F5,
             monoDark: 0x000000, monoLight: 0xF7F7F7)
            .opacity(0.55)
    }
    var laneAlt: Color {
        pick(0x2A221C, 0xEFE6D8,
             monoDark: 0x1C1C1C, monoLight: 0xEDEDED)
            .opacity(0.50)
    }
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
    var keyLabel: Color {
        pick(0x9A8D80, 0x666666,
             monoDark: 0x9A9A9A, monoLight: 0x666666)
    }

    // LCD 走带屏（黑白灰：深色纯黑底近白字 / 浅色灰底近黑字）
    var displayBG: Color {
        pick(0x000000, 0xF3EDE3,
             monoDark: 0x000000, monoLight: 0xE8E8E8)
    }
    var displayText: Color {
        pick(0xF5F0E9, 0x2D2520,
             monoDark: 0xF2F2F2, monoLight: 0x1C1C1C)
    }
    var displayDim: Color { isDark ? hex(0x8E8E8E) : hex(0x666666) }

    // 电平表（灰阶，顶部过载红保留）
    var meterBG: Color {
        pick(0x1E1E1E, 0xF3EDE3,
             monoDark: 0x1E1E1E, monoLight: 0xE8E8E8)
    }
    var meterGreen: Color { isDark ? hex(0xB8B8B8) : hex(0x4D4D4D) }
    var meterYellow: Color { isDark ? hex(0xF2F2F2) : hex(0x111111) }
    var meterRed: Color { isDark ? hex(0xE08A8A) : hex(0xC04545) }
    var faderTrack: Color {
        pick(0x262626, 0xD8CBBB,
             monoDark: 0x262626, monoLight: 0xD8D8D8)
    }
    var faderThumb: Color {
        pick(0xF2F2F2, 0x2D2520,
             monoDark: 0xF2F2F2, monoLight: 0x1C1C1C)
    }

    var staffBG: Color {
        pick(0x141414, 0xFAF9F5,
             monoDark: 0x141414, monoLight: 0xF7F7F7)
            .opacity(0.65)
    }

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
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.92 : 1)
            // 与全 App 同闸门：减弱动态/优雅动画关 = 瞬时，
            // 不再只停缩放却留弹簧动画在跑
            .animation(UI2Motion.resolve(
                reduceMotion: reduceMotion,
                UI2Motion.pressCurve),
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


/// 应用版本：读包内 MARKETING_VERSION + 构建号
/// （CFBundleVersion），界面不再硬编码版本号
/// （主线涨版只改 project.yml，关于/设置自动跟随）。
/// 构建号必须显：同营销版多包（27.8.5 多次私发）
/// 只显 v27.8.5 分不清装的是哪包（安卓关于页
/// 早已显「版本 x（构建 n）」，iOS 对齐）。
enum AppInfo {
    static var version: String {
        let v = Bundle.main.object(
            forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        let build = Bundle.main.object(
            forInfoDictionaryKey: "CFBundleVersion") as? String
        guard let v else { return "" }
        guard let build, !build.isEmpty else {
            return "v\(v)"
        }
        return "v\(v)（构建 \(build)）"
    }
}



// MARK: - 模块化组件（v2.0.12：每页/窗口统一模块体系）

/// 模块头：编号 + 字距小标签标题（+ 可选尾部计数/操作）。
/// compact=true 时只留编号（走带/工具栏等高度受限处，
/// 标题走 accessibilityLabel，不占宽）。
struct ModuleHeader<Trailing: View>: View {
    let number: String
    let title: String
    let pal: Palette
    var compact = false
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(spacing: 6) {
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
                .fill(DesignTokens.suiteGlassTint.opacity(
                    pal.isDark ? 0.10 : 0.32))
        }
        .overlay(RoundedRectangle(cornerRadius: DesignTokens.cardRadius, style: .continuous)
            .stroke(DesignTokens.suiteGlassTint.opacity(pal.isDark ? 0.22 : 0.55),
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




extension View {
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
/// 页边距 24、卡间距 16、分区距 24（4 倍数体系，
/// 见 DesignTokens）、封面圆角随尺寸放大。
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
                    .fill(DesignTokens.suiteGlassTint.opacity(
                        pal.isDark ? 0.11 : 0.34))
            }
            .overlay(RoundedRectangle(cornerRadius: DesignTokens.cardRadius,
                                      style: .continuous)
                .stroke(DesignTokens.suiteGlassTint.opacity(
                    pal.isDark ? 0.24 : 0.60), lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: DesignTokens.cardRadius,
                                           style: .continuous))
        }
        .buttonStyle(PressScaleButtonStyle())
        .accessibilityLabel(title)
    }
}


