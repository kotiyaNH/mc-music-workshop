import SwiftUI
import UIKit

/// 设计 token（用户拍板：浅色真浅底、双端一致）：
/// 深色 OLED 近黑 + 白字，浅色近白底 + 黑字，
/// 全部走动态色随 colorScheme 双态切换；
/// 封面环境光两态都在，浅色降 alpha 靠 Backdrop。
/// 严禁固定蓝紫渐变作通用底；底栏图标无文字标签。
/// 对比度（27.8.30 实算）：浅奶油纸上 ink
/// 14.3:1、次级 7.5:1、弱字 5.8:1（卡面
/// 6.4/4.9:1）；深暖黑上 ink 15.9:1、次级
/// 9.0:1、弱字 7.0:1。层级恒 ink>次级>弱字，
/// 双态同为暖灰，不再深冷白/浅暖棕两套。
enum DesignTokens {
    /// 动态色：深/浅两值，trait 变化自动重解析
    /// （App 根 preferredColorScheme 驱动）。
    static func adaptive(dark: UIColor,
                         light: UIColor) -> Color {
        Color(uiColor: UIColor { trait in
            trait.userInterfaceStyle == .dark ? dark : light
        })
    }

    /// 全局底层画布：深纯黑 OLED #000000（像素熄灭省电，
    /// 环境色只做氛围光晕不抬底色）/ 浅近白 #F2F3F5
    /// 画布底色倾向随莫奈套装（默认陶土橙恒
    /// 暖黑 #1A1613 / 奶油纸 #FAF9F5，老用户无感；
    /// 其余套装/自定义经 derivedHex 按套装色相
    /// 派生保明度，零暖棕残留，墨字对比实算
    /// 深 14.8~15.9:1、浅 13.3~14.8:1）。
    /// mono/duet 派生为恒等，原值逐字不变。
    static var canvas: Color {
        let suite = UI2ThemeStore.shared.suiteCanvas
        return adaptive(
            dark: UIColor(rgb: derivedHex(suite.dark)),
            light: UIColor(rgb: derivedHex(suite.light)))
    }
    /// 主文字/图标：深白 / 浅近黑。黑白灰（风格
    /// 或套装）只换背景/文字/强调为中性灰阶，
    /// 功能彩色（红绿灯/彩虹卡/封面/状态）不灰化。
    static var ink: Color {
        neutralAdaptive(dark: 0xF5F0E9, light: 0x2D2520,
                        monoDark: 0xF2F2F2,
                        monoLight: 0x1C1C1E)
    }
    /// 次级文字：双态暖灰实色（深 #C4B5A5
    /// 9.0:1 / 浅 #5C4F43 7.5:1，卡面 7.8/6.4:1）。
    /// 旧深纯白 72% 冷、浅暖棕，深浅色相不一。
    static var inkSecondary: Color {
        neutralAdaptive(dark: 0xC4B5A5, light: 0x5C4F43,
                        monoDark: 0xC7C7CC,
                        monoLight: 0x48484A)
    }
    /// 弱文字：恒弱于次级一档（深 #AEA08F
    /// 7.0:1 / 浅 #6E6053 5.8:1，卡面 6.1/4.9:1）。
    /// 旧浅 #65584C 比次级 #6E6258 还深，
    /// 层级倒挂（弱字抢次级），本批修正。
    static var inkTertiary: Color {
        neutralAdaptive(dark: 0xBBAFA1, light: 0x65584C,
                        monoDark: 0xAEAEB2,
                        monoLight: 0x5A5A5D)
    }
    /// 危险/删除：深浅双值。旧写死 0xE5484D 在
    /// 浅底只有 3.53:1，小字不达标。
    static var danger: Color {
        // 状态色恒保留彩色，黑白灰也不灰化
        adaptive(dark: UIColor(rgb: 0xFF9289),
                 light: UIColor(rgb: 0xB22A30))
    }
    /// 成功状态字：旧写死 0x1F8A4C 浅底 3.94:1。
    static var success: Color {
        adaptive(dark: UIColor(rgb: 0x51C58E),
                 light: UIColor(rgb: 0x146B3C))
    }
    /// 卡片面（27.8.30 抬一档分层）：深暖白 9% /
    /// 浅 #EFE6D8（对画布 1.16:1，旧 1.11:1
    /// 卡边几乎看不见、与描边一起糊）。
    static var card: Color {
        // 黑白灰深色纯白同 alpha；非 mono 深色
        // 暖白/浅色套装卡面均按套装色相派生
        adaptive(
            dark: (UI2ThemeStore.shared.isMonoAppearance
                   ? UIColor.white
                   : UIColor(rgb: derivedHex(0xF5F0E9)))
                .withAlphaComponent(0.09),
            light: UIColor(rgb: derivedHex(
                UI2ThemeStore.shared.suiteCardLight)))
    }
    /// 卡片面（更实）：深暖白 15% / 浅 #E7D9C4
    /// （对画布 1.27:1），与 card 拉开一档。
    static var cardStrong: Color {
        adaptive(
            dark: (UI2ThemeStore.shared.isMonoAppearance
                   ? UIColor.white
                   : UIColor(rgb: derivedHex(0xF5F0E9)))
                .withAlphaComponent(0.15),
            light: UIColor(rgb: derivedHex(
                UI2ThemeStore.shared.suiteCardStrongLight)))
    }
    /// 暖卡面：浅 EFE6D8 / 深 2A221C（对画布
    /// 1.16/1.15:1），内容卡统一（禁彩虹深卡、
    /// 灰褐渐变压浅底）。
    static var warmCard: Color {
        adaptive(
            dark: UIColor(rgb: derivedHex(
                UI2ThemeStore.shared.suitePanelDark)),
            light: UIColor(rgb: derivedHex(
                UI2ThemeStore.shared.suiteCardLight)))
    }
    /// 面板不透明底（真机修复）：cardStrong 深色
    /// 仅白 12%，叠在封面环境光上大面积透出、
    /// 文字与封面叠读。工作室面板内容区先铺此
    /// 不透明底（深 #17181C / 浅同 cardStrong），
    /// 再叠 cardStrong 提亮，封面零透出。
    static var panelOpaque: Color {
        adaptive(
            dark: UIColor(rgb: derivedHex(
                UI2ThemeStore.shared.suitePanelDark)),
            light: UIColor(rgb: derivedHex(
                UI2ThemeStore.shared.suiteCardLight)))
    }
    /// 玻璃/卡面描边（27.8.30 抬一档+暖色）：
    /// 深暖白 24% / 浅暖墨 18%（对画布约
    /// 2.1/1.5:1）；旧白18%/黑12% 浅色卡边
    /// 近乎消失、深色冷白与暖底打架。
    /// 黑白灰（风格/套装）纯白/纯黑同 alpha，
    /// 非 mono 暖白/暖墨原样。
    static var glassStroke: Color {
        // mono 纯白/纯黑；其余暖白/暖墨按套装
        // 色相派生（duet 恒等），玻璃描边零暖棕
        adaptive(
            dark: (UI2ThemeStore.shared.isMonoAppearance
                   ? UIColor.white
                   : UIColor(rgb: derivedHex(0xF5F0E9)))
                .withAlphaComponent(0.24),
            light: (UI2ThemeStore.shared.isMonoAppearance
                    ? UIColor.black
                    : UIColor(rgb: derivedHex(0x2D2520)))
                .withAlphaComponent(0.18))
    }
    static let glassStrokeWidth: CGFloat = 0.5
    /// 主操作实心键：深白底黑字 / 浅黑底白字（反转）
    static var primaryFill: Color {
        adaptive(dark: .white,
                 light: UIColor(rgb: UI2ThemeStore.shared
                     .isMonoAppearance
                     ? 0x1C1C1E : derivedHex(0x2D2520)))
    }
    static let primaryInk = adaptive(dark: .black,
                                     light: .white)
    // 环境光遮罩 ambientVeil 已删：无壁纸零
    // 模糊层后无调用方，有壁纸走 wallpaperVeil
    /// 自定义壁纸专用遮罩：深黑 65%/浅画布色
    /// 79%（27.8.42 对比度批：保 inkSecondary
    /// 直压壁纸仍达标，壁纸仍透出深约 25%/
    /// 浅约 15% 含默认压暗，不退回近实底）。
    static var wallpaperVeil: Color {
        adaptive(
            dark: UIColor.black.withAlphaComponent(0.65),
            light: UIColor(rgb: derivedHex(
                UI2ThemeStore.shared.suiteCanvas.light))
                .withAlphaComponent(0.79))
    }
    /// 悬浮栏玻璃底衬 tint（27.8.20）：与左右圆钮
    /// 同透明同材质——圆钮是纯 glassEffect 无底色，
    /// 胶囊旧垫深#1C1C1E@88%太不透（真机截图）。
    /// 只留白6%/浅10%微光托轮廓，内容透出折射；
    /// 选中滑块纯黑保留可辨。
    static var barGlassTint: Color {
        // mono/duet 纯白原样；其余套装玻璃底衬
        // 换套装色相近白，同 alpha 只换色相
        let base = derivesFromSuite
            ? UIColor(rgb: derivedHex(0xF5F0E9))
            : UIColor.white
        return adaptive(
            dark: base.withAlphaComponent(0.06),
            light: base.withAlphaComponent(0.10))
    }
    /// 玻璃/卡面白色高光的套装版：mono/duet 纯白
    /// 恒等，其余套装色相近白（Theme 卡面/玻璃
    /// 高光共用，alpha 调用方叠）。
    static var suiteGlassTint: Color {
        derivesFromSuite
            ? Color(hex: derivedHex(0xF5F0E9)) : .white
    }
    /// 浅色玻璃暗高光的套装版：mono/duet 纯黑
    /// 恒等，其余套装色相深墨。
    static var suiteGlassInk: Color {
        derivesFromSuite
            ? Color(hex: derivedHex(0x2D2520)) : .black
    }
    /// 顶/底栏选中块（纯色实底，渐变已撤；
    /// liquidSelectionSlider 同源此色，
    /// 只留玻璃高光描边）：纯黑 + 白字
    /// （对比 21:1），深浅同黑；旧灰 #66666B
    /// 真机嫌灰。黑块靠 0.5 高光描边在黑底
    /// 分界。与 primaryFill 分开，顶底同源。
    static var barSelectedFill: Color {
        adaptive(dark: .black,
                 light: UIColor(rgb: UI2ThemeStore.shared
                     .isMonoAppearance
                     ? 0x1C1C1E : derivedHex(0x2D2520)))
    }
    static let barSelectedInk = adaptive(
        dark: .white, light: .white)
    /// Duet 风格 token（27.8.28 开屏引导，全面运用）：
    /// 陶土橙只作线条与关键强调，选中/主操作保留
    /// 黑白规矩；浅奶油纸+暖墨、深暖黑+暖白。
    /// 对比：暖墨 #2D2520/奶油 #FAF9F5 ≈14.5:1，
    /// 暖白 #F5F0E9/暖黑 #1A1613 ≈14.8:1，
    /// 次级暖灰双态均 ≥7:1，橙线为图形元素 ≥3:1。
    /// 游荡线主色：默认套装恒陶土橙 #D97757，
    /// 换套装/自定义色后线条点缀跟随强调色
    /// （单色恒中性墨，见 UI2ThemeStore.lineColor）。
    static var duetOrange: Color {
        UI2ThemeStore.shared.lineColor
    }
    /// 橙作选中/焦点/页码等非文本指示时用深一档：
    /// #D97757 浅色压奶油纸仅约 2.96:1、压浅暖卡
    /// 约 2.68:1，低于非文本 3:1；浅色 #B44A24
    /// 约 5.05/4.57:1。装饰橙线仍用 duetOrange。
    static var duetOrangeIndicator: Color {
        UI2ThemeStore.shared.accentColor
    }
    static var duetCanvas: Color { canvas }
    /// 与 ink 同源（黑白灰时中性灰阶），禁再
    /// 各写一份漂移成两套文字色。
    static var duetInk: Color { ink }
    static var duetInkSecondary: Color { inkSecondary }
    /// 浮动顶栏防压字背衬：画布色渐隐，滚动内容
    /// 从栏下过时标题不与分段叠读（不吃触摸）。
    static var topBarScrim: Color {
        let suite = UI2ThemeStore.shared.suiteCanvas
        return adaptive(
            dark: UIColor(rgb: derivedHex(suite.dark))
                .withAlphaComponent(0.82),
            light: UIColor(rgb: derivedHex(suite.light))
                .withAlphaComponent(0.82))
    }
    /// 玻璃描边渐变高光端（套装色相版，见
    /// suiteGlassTint；mono/duet 纯白/纯黑恒等）
    static var glassHighlight: Color {
        let base = derivesFromSuite
            ? UIColor(rgb: derivedHex(0xF5F0E9))
            : UIColor.white
        return adaptive(
            dark: base.withAlphaComponent(0.20),
            light: base.withAlphaComponent(0.32))
    }
    static var glassHighlightLow: Color {
        let darkBase = derivesFromSuite
            ? UIColor(rgb: derivedHex(0xF5F0E9))
            : UIColor.white
        let lightBase = derivesFromSuite
            ? UIColor(rgb: derivedHex(0x2D2520))
            : UIColor.black
        return adaptive(
            dark: darkBase.withAlphaComponent(0.10),
            light: lightBase.withAlphaComponent(0.08))
    }
    /// 投影：浅色更淡
    static let shadow = adaptive(
        dark: UIColor.black.withAlphaComponent(0.20),
        light: UIColor.black.withAlphaComponent(0.12))
    /// 圆角三档（2026-12-25 安全区统一规范）：
    /// 大卡 32 / 卡 28 / 小件 16，禁再散落字面量。
    static let cardRadius: CGFloat = 28
    static let largeCardRadius: CGFloat = 32
    static let smallCardRadius: CGFloat = 16
    /// 间距体系（2026-12-26 kotiya 提示词）：
    /// 全部 4 的倍数，由外到内递减、同层级同档：
    /// 页边距 24 / 卡片间·不同组 16 /
    /// 标题与说明·同组 8 / 文字与图标 4。
    /// 真实视觉间距合并计算：同一间隙只垫一份，
    /// 不 spacing+padding 双叠。间距横屏不缩放
    /// （×0.85 数学上落不回 4 倍数），横竖同档；
    /// scaled 只留给组件尺寸。
    static let margin: CGFloat = 24
    static let dawMargin: CGFloat = 16
    static let gap: CGFloat = 16
    static let sectionGap: CGFloat = 24
    static let titleGap: CGFloat = 8
    static let iconGap: CGFloat = 4
    /// 顶栏距安全区顶 8（同组档，横竖同值）。
    static let topBarInset: CGFloat = 8
    /// 胶囊/圆钮三档：主胶囊 56 / 次胶囊 44 /
    /// 圆钮 48；横屏一律 ×0.85 单系数，不各页自写。
    static let capsulePrimaryHeight: CGFloat = 56
    static let capsuleSecondaryHeight: CGFloat = 44
    static let roundButtonSize: CGFloat = 48
    /// 顶/底栏同档（27.8.17 iPhone17标尺402pt）：
    /// 胶囊高=圆钮径=56，图标20，段字17，横×0.85。
    static let barHeight: CGFloat = 56
    static let barIconSize: CGFloat = 20
    static let landscapeScale: CGFloat = 0.85
    static func scaled(_ value: CGFloat,
                       landscape: Bool) -> CGFloat {
        landscape ? (value * landscapeScale).rounded()
                  : value
    }
    /// 悬浮 Dock：圆钮 48 / 胶囊 56（主胶囊档）。
    /// 无小横条适配（2026-12-29 kotiya）：
    /// 最新系统已无常驻 Home 小横条，根视图与
    /// 播放页 persistentSystemOverlays(.hidden)
    /// 请求自动隐藏，不再按有横条预留 32 空白。
    /// 竖屏胶囊距物理底 16（原生悬浮栏口径）、
    /// 横屏 12，空间还给内容；首页 Dock 与
    /// 播放页长胶囊同源。系统 safeArea 仍报
    /// 34 只是手势区，不等于横条占位。
    /// clearance 由底距+胶囊高+间隙同源推导，
    /// 禁再各写一份魔法数脱节（旧实际 Dock
    /// 顶 34+56=90，clearance 却按 84，末行
    /// 被压 6pt、转盘与 Dock 重叠）。
    static let dockRoundSize: CGFloat = roundButtonSize
    static let dockCapsuleHeight: CGFloat =
        capsulePrimaryHeight
    static let dockBottomInset: CGFloat = 16
    /// Dock 顶与内容末行间隙（竖屏口径，横 ×0.85）
    static let dockContentGap: CGFloat = 16
    /// Dock 距物理底边（Dock 层忽略底部安全区，
    /// padding 直接用此值）。
    static func dockBottomPadding(
        landscape: Bool = false) -> CGFloat {
        landscape ? 12 : dockBottomInset
    }
    /// 滚动末行避让（物理底口径，竖屏）：
    /// 底距 + 胶囊高 + 间隙（16+56+16=88，
    /// 无横条不再多留 18），同源推导。
    static var bottomClearancePhysical: CGFloat {
        dockBottomPadding() + dockCapsuleHeight
            + dockContentGap
    }
    /// 兼容旧调用：直接转发物理推导（竖屏），
    /// SE/刘海机自动适配，不再固定 58/50。
    static var dockClearance: CGFloat {
        bottomClearancePadding()
    }
    /// 当前窗口底部安全区（物理推导用；读 key
    /// window，旋转/键盘不改变 home 指示条 inset）。
    static var windowBottomSafeInset: CGFloat {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first { $0.isKeyWindow }?
            .safeAreaInsets.bottom ?? 0
    }
    /// 安全区内坐标的末行避让 padding：物理
    /// 目标（底距+胶囊高+间隙；横屏底距 12、
    /// 胶囊缩放 48、间隙恒 16，合计 76）
    /// 减底部安全区，下限 16 保呼吸。
    /// Air 88−34=54、SE 88−0=88。
    /// extra 叠加悬浮批量栏等。
    static func bottomClearancePadding(
        landscape: Bool = false,
        extra: CGFloat = 0) -> CGFloat {
        let target = dockBottomPadding(
                landscape: landscape)
            + scaled(dockCapsuleHeight,
                     landscape: landscape)
            + dockContentGap
        return max(16, target - windowBottomSafeInset)
            + extra
    }
    /// 底部胶囊距物理底 16（横屏 12）时，安全区
    /// 内坐标 padding（可为负：内容被模态容器还了
    /// 底部安全区，负 padding 换算回物理口径；
    /// Air 安全区 34 时 padding −18，胶囊底边距
    /// 物理底 16，无小横条不留空白带）。
    static func physicalBottomPadding(
        _ physical: CGFloat = dockBottomInset,
        landscape: Bool = false) -> CGFloat {
        (landscape ? 12 : physical)
            - windowBottomSafeInset
    }
    /// 面板两档（P0）：半屏高 =
    /// max(中间区 × 0.54, 最小可用高 360)，
    /// 放不下直接全屏（见 UI2Studio）。
    static let panelHalfRatio: CGFloat = 0.54
    static let panelMinUsableHeight: CGFloat = 360
    /// 环境光切歌过渡
    static let ambientTransition: Double = 0.3

    static func titleFont(_ size: CGFloat) -> Font {
        .system(size: size, weight: .heavy, design: .rounded)
    }
    static func headingFont(_ size: CGFloat) -> Font {
        .system(size: size, weight: .bold)
    }
}

extension Color {
    /// 0xRRGGBB 十六进制色（策展色盘用，禁止随机 HSV）
    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255)
    }
}

// MARK: - 主题风格 / 强调色（用户追加：黑白单色 + 莫奈强调色可换）

/// 主题风格：莫奈彩色（默认）/ 黑白单色
/// （纯黑白灰，封面保留彩色或灰度可选）。
enum UI2ThemeStyle: String, CaseIterable, Identifiable {
    case monet, mono, expressive
    var id: String { rawValue }
    var label: String {
        switch self {
        case .monet: return "莫奈彩色"
        case .mono: return "黑白单色"
        case .expressive: return "Expressive"
        }
    }
}

/// 莫奈套装（双端同套同名同色值，安卓 Ui2Theme.kt
/// MonetSuite 表逐字对应）：每套含强调色（深/浅双值）
/// + 次强调（深/浅）+ 底色倾向（深画布/浅画布/浅卡/
/// 浅强卡/深面板），点选整套生效。默认陶土橙即现行
/// 暖黑/奶油纸，老用户无感。
/// 对比度实算（WCAG 相对亮度）：六套强调色压各自
/// 画布深 6.9~10.6:1、浅 4.7~6.9:1；次强调深
/// 6.8~10.6:1、浅 4.6~5.6:1；墨字压画布深
/// ≥15.5:1、浅 ≥13.8:1。强调底配字走 onAccent
/// 按亮度自动黑/白（六套深值配黑 ≥8.0:1、
/// 浅值配白 ≥5.0:1）。
struct MonetSuite: Identifiable, Hashable {
    let id: String
    let name: String
    let accentDarkHex: UInt32
    let accentLightHex: UInt32
    let secondaryDarkHex: UInt32
    let secondaryLightHex: UInt32
    let canvasDarkHex: UInt32
    let canvasLightHex: UInt32
    let cardLightHex: UInt32
    let cardStrongLightHex: UInt32
    let panelDarkHex: UInt32
    /// 游荡线主色（默认套装恒 #D97757 不随深浅变）
    let lineHex: UInt32

    var color: Color {
        DesignTokens.adaptive(
            dark: UIColor(rgb: accentDarkHex),
            light: UIColor(rgb: accentLightHex))
    }
    var secondaryColor: Color {
        DesignTokens.adaptive(
            dark: UIColor(rgb: secondaryDarkHex),
            light: UIColor(rgb: secondaryLightHex))
    }

    static let all: [MonetSuite] = [
        .init(id: "duet", name: "陶土橙",
              accentDarkHex: 0xE08A6B,
              accentLightHex: 0x9E4020,
              secondaryDarkHex: 0xC9A227,
              secondaryLightHex: 0x7D560C,
              canvasDarkHex: 0x1A1613,
              canvasLightHex: 0xFAF9F5,
              cardLightHex: 0xEFE6D8,
              cardStrongLightHex: 0xE7D9C4,
              panelDarkHex: 0x2A221C,
              lineHex: 0xD97757),
        .init(id: "lily", name: "睡莲紫蓝",
              accentDarkHex: 0xA9A3E3,
              accentLightHex: 0x5548A0,
              secondaryDarkHex: 0x5EC8B8,
              secondaryLightHex: 0x10685B,
              canvasDarkHex: 0x17171F,
              canvasLightHex: 0xF7F5FA,
              cardLightHex: 0xE9E6F2,
              cardStrongLightHex: 0xDDD8EC,
              panelDarkHex: 0x22222E,
              lineHex: 0x8B84D6),
        .init(id: "rose", name: "雾粉",
              accentDarkHex: 0xE8A9C9,
              accentLightHex: 0x9E3A6B,
              secondaryDarkHex: 0xF0B48C,
              secondaryLightHex: 0x8A4828,
              canvasDarkHex: 0x1D1618,
              canvasLightHex: 0xFAF5F3,
              cardLightHex: 0xF2E4E2,
              cardStrongLightHex: 0xEAD3D2,
              panelDarkHex: 0x2C2124,
              lineHex: 0xD98AB0),
        .init(id: "willow", name: "鼠尾草绿",
              accentDarkHex: 0xA8C686,
              accentLightHex: 0x3F652A,
              secondaryDarkHex: 0xD8C98A,
              secondaryLightHex: 0x6E5C26,
              canvasDarkHex: 0x161A15,
              canvasLightHex: 0xF6F8F2,
              cardLightHex: 0xE6ECDC,
              cardStrongLightHex: 0xD9E2C9,
              panelDarkHex: 0x21271F,
              lineHex: 0x8FB573),
        .init(id: "cobalt", name: "雾蓝灰",
              accentDarkHex: 0x9FB6CC,
              accentLightHex: 0x3E5C76,
              secondaryDarkHex: 0xC4B5A5,
              secondaryLightHex: 0x685A4E,
              canvasDarkHex: 0x15191D,
              canvasLightHex: 0xF4F6F8,
              cardLightHex: 0xE2E8EE,
              cardStrongLightHex: 0xD2DCE5,
              panelDarkHex: 0x20262C,
              lineHex: 0x7E9DB8),
        .init(id: "wheat", name: "暖金",
              accentDarkHex: 0xE8C46A,
              accentLightHex: 0x7D560C,
              secondaryDarkHex: 0xE08A6B,
              secondaryLightHex: 0x9A3F1F,
              canvasDarkHex: 0x1B1811,
              canvasLightHex: 0xFAF7EE,
              cardLightHex: 0xF0E7D2,
              cardStrongLightHex: 0xE7D9BC,
              panelDarkHex: 0x2A2519,
              lineHex: 0xD9AE4A),
        // 黑白灰：只换背景/文字/强调；深色纯黑底
        // （iOS #000000，安卓同套深灰 #121212），
        // 红绿灯/彩虹卡/封面/状态色保留彩色。
        .init(id: "mono", name: "黑白灰",
              accentDarkHex: 0xE8E8E8,
              accentLightHex: 0x2B2B2B,
              secondaryDarkHex: 0xBDBDBD,
              secondaryLightHex: 0x5A5A5A,
              canvasDarkHex: 0x000000,
              canvasLightHex: 0xF7F7F7,
              cardLightHex: 0xEDEDED,
              cardStrongLightHex: 0xE0E0E0,
              panelDarkHex: 0x1C1C1E,
              lineHex: 0x9A9A9A),
    ]
    static let fallback = all[0]

    /// 旧单色板 id 迁移（27.8.33 前九色）：
    /// 鸢尾紫→睡莲紫蓝、日出橘→陶土橙、
    /// 中性黑白→黑白灰，其余同 id 归入同名套装。
    static func migratedID(_ saved: String?) -> String {
        switch saved {
        case "iris": return "lily"
        case "sunrise": return "duet"
        case "neutral": return "mono"
        case "custom": return "custom"
        default:
            return all.contains { $0.id == saved }
                ? (saved ?? fallback.id) : fallback.id
        }
    }
}

/// 自定义色对比兜底（双端同一算法，安卓
/// Ui2Theme.kt accentVariantFor 逐字对应）：
/// 用户选的原色只作种子，生效色按模式钳制——
/// 基准改 cardStrong（27.8.42：accent 多压
/// 强卡面，压画布达标压卡面仍可能不足）：
/// 浅色向黑缩放至压浅强卡 #E7D9C4 ≥4.6:1，
/// 深色向白混合至压深强卡合成色 #3B3733
/// （暖白 15% 叠暖黑画布）≥4.6:1；色相不变。
/// 强调底配字 onAccent 按相对亮度在黑/白中取
/// 对比高者，数学下限 √21≈4.58:1 恒达 AA。
enum AccentContrast {
    static func luminance(_ hex: UInt32) -> Double {
        func lin(_ v: UInt32) -> Double {
            let c = Double(v) / 255
            return c <= 0.04045 ? c / 12.92
                : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * lin((hex >> 16) & 0xFF)
            + 0.7152 * lin((hex >> 8) & 0xFF)
            + 0.0722 * lin(hex & 0xFF)
    }

    static func ratio(_ a: UInt32, _ b: UInt32) -> Double {
        let (x, y) = (luminance(a), luminance(b))
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }

    /// dark=true 产深色模式生效值，false 产浅色值。
    static func variant(seed: UInt32, dark: Bool) -> UInt32 {
        let canvas: UInt32 = dark ? 0x3B3733 : 0xE7D9C4
        if ratio(seed, canvas) >= 4.6 { return seed }
        var r = Double((seed >> 16) & 0xFF)
        var g = Double((seed >> 8) & 0xFF)
        var b = Double(seed & 0xFF)
        // 40 步二分式逼近：浅色乘 0.92 向黑、
        // 深色向白靠 8%，任一色最多 40 步必过线
        // （纯白→近黑、纯黑→近白），循环有界。
        for _ in 0..<40 {
            if dark {
                r += (255 - r) * 0.08
                g += (255 - g) * 0.08
                b += (255 - b) * 0.08
            } else {
                r *= 0.92; g *= 0.92; b *= 0.92
            }
            let hex = (UInt32(r.rounded()) << 16)
                | (UInt32(g.rounded()) << 8)
                | UInt32(b.rounded())
            if ratio(hex, canvas) >= 4.6 { return hex }
        }
        return dark ? 0xF5F0E9 : 0x2D2520
    }

    /// 强调底上的字：黑/白取对比高者（恒 ≥4.58:1）。
    static func onAccentHex(_ bg: UInt32) -> UInt32 {
        ratio(bg, 0x000000) >= ratio(bg, 0xFFFFFF)
            ? 0x000000 : 0xFFFFFF
    }
}

extension UIColor {
    convenience init(rgb: UInt32) {
        self.init(red: CGFloat((rgb >> 16) & 0xFF) / 255,
                  green: CGFloat((rgb >> 8) & 0xFF) / 255,
                  blue: CGFloat(rgb & 0xFF) / 255, alpha: 1)
    }
}

/// 主题中枢：风格/莫奈套装/自定义色/封面灰度
/// 持久化，根视图观察本 store 后以 .tint +
/// environment 下发，设置页选择写回即时生效。
/// 持久化键双端同名同义：ui2AccentV1 存套装 id
/// 或 "custom"，ui2CustomAccentV1 存自定义种子
/// 色 0xRRGGBB 整数（安卓 SharedPreferences 同键）。
final class UI2ThemeStore: ObservableObject {
    static let shared = UI2ThemeStore()
    static let customID = "custom"
    /// 自定义种子默认陶土橙 D97757（生效值经钳制）
    static let defaultCustomHex: UInt32 = 0xD97757

    @Published var style: UI2ThemeStyle {
        didSet {
            UserDefaults.standard.set(
                style.rawValue, forKey: "ui2ThemeStyleV1")
        }
    }
    @Published var accentID: String {
        didSet {
            UserDefaults.standard.set(
                accentID, forKey: "ui2AccentV1")
        }
    }
    @Published var customHex: UInt32 {
        didSet {
            UserDefaults.standard.set(
                Int(customHex), forKey: "ui2CustomAccentV1")
        }
    }
    /// 黑白模式下封面是否灰度（关 = 封面保留彩色）
    @Published var monoCoverGray: Bool {
        didSet {
            UserDefaults.standard.set(
                monoCoverGray, forKey: "ui2MonoCoverGray")
        }
    }

    private init() {
        let d = UserDefaults.standard
        style = UI2ThemeStyle(
            rawValue: d.string(forKey: "ui2ThemeStyleV1")
                ?? "") ?? .monet
        accentID = MonetSuite.migratedID(
            d.string(forKey: "ui2AccentV1"))
        let savedCustom = d.object(
            forKey: "ui2CustomAccentV1") as? Int
        customHex = savedCustom.map {
            UInt32(clamping: $0) & 0xFFFFFF
        } ?? Self.defaultCustomHex
        // 封面恒保留彩色（kotiya 定）：旧默认灰度
        // 废止，未显式开启过的一律彩色
        monoCoverGray = d.object(forKey: "ui2MonoCoverGray")
            as? Bool ?? false
    }

    var isMono: Bool { style == .mono }
    var isExpressive: Bool { style == .expressive }
    /// 黑白灰外观生效（单色风格或黑白灰套装）：
    /// 只驱动背景/文字/强调中性化，功能彩色不跟随
    var isMonoAppearance: Bool {
        isMono || accentID == "mono"
    }
    var isCustom: Bool { accentID == Self.customID }

    /// 当前套装（自定义底色倾向以默认套装为
    /// 模板按种子色相派生，见 derivedHex；
    /// 单色走黑白灰套装）。
    var suite: MonetSuite {
        MonetSuite.all.first { $0.id == accentID }
            ?? MonetSuite.fallback
    }

    /// 生效强调色深/浅双值（自定义经对比钳制）。
    var accentDarkHex: UInt32 {
        isCustom
            ? AccentContrast.variant(seed: customHex,
                                     dark: true)
            : suite.accentDarkHex
    }
    var accentLightHex: UInt32 {
        isCustom
            ? AccentContrast.variant(seed: customHex,
                                     dark: false)
            : suite.accentLightHex
    }

    /// 生效强调色：单色模式恒中性黑白
    var accentColor: Color {
        if isMono { return DesignTokens.ink }
        return DesignTokens.adaptive(
            dark: UIColor(rgb: accentDarkHex),
            light: UIColor(rgb: accentLightHex))
    }

    /// 次强调色（套装配套；自定义时取种子钳制值
    /// 同强调，单色恒次级墨）。
    var secondaryColor: Color {
        if isMono { return DesignTokens.inkSecondary }
        if isCustom { return accentColor }
        return suite.secondaryColor
    }

    /// 强调底配字：按生效强调色亮度自动黑/白，
    /// 深/浅模式各算各的（双值分别判定）。
    var onAccentColor: Color {
        if isMono { return DesignTokens.primaryInk }
        return DesignTokens.adaptive(
            dark: UIColor(rgb: AccentContrast.onAccentHex(
                accentDarkHex)),
            light: UIColor(rgb: AccentContrast.onAccentHex(
                accentLightHex)))
    }

    /// 游荡线主色：套装 lineHex / 自定义种子钳制
    /// 深值（线为图形元素，压双底均可辨）/
    /// 单色中性墨。
    var lineColor: Color {
        if isMono { return DesignTokens.ink }
        if isCustom {
            return Color(hex: AccentContrast.variant(
                seed: customHex, dark: true))
        }
        return Color(hex: suite.lineHex)
    }
    /// 线色生效 hex（编号字亮度判定用，与
    /// lineColor 同源；mono 无单值走 primaryInk）。
    var lineHexEffective: UInt32 {
        isCustom
            ? AccentContrast.variant(seed: customHex,
                                     dark: true)
            : suite.lineHex
    }

    // 底色倾向：单色风格走黑白灰套装（深纯黑/
    // 浅近白，背景随套装变）；自定义以默认
    // 套装为模板，token 层按种子色相派生
    private var tintSuite: MonetSuite {
        if isMono {
            return MonetSuite.all.first { $0.id == "mono" }
                ?? MonetSuite.fallback
        }
        return isCustom ? MonetSuite.fallback : suite
    }
    var suiteCanvas: (dark: UInt32, light: UInt32) {
        (tintSuite.canvasDarkHex, tintSuite.canvasLightHex)
    }
    var suiteCardLight: UInt32 { tintSuite.cardLightHex }
    var suiteCardStrongLight: UInt32 {
        tintSuite.cardStrongLightHex
    }
    var suitePanelDark: UInt32 { tintSuite.panelDarkHex }

    /// 套装色相派生生效：非 mono 非 duet
    /// （含自定义，按种子色相）。mono/duet
    /// 派生恒等，原值逐字不变。
    var derivesFromSuite: Bool {
        !isMonoAppearance
            && accentID != MonetSuite.fallback.id
    }
    private var suiteSeedHex: UInt32 {
        isCustom ? customHex : suite.lineHex
    }

    /// 中性暖值按套装色相派生（HSL 保明度）：
    /// 色相换套装 lineHex（自定义换种子），
    /// 明度逐值保留（对比度层级不塌，实算见
    /// canvas 注），饱和钳 0.14~0.42（下限给
    /// 近灰值一丝套装色相，上限防卡面过艳）；
    /// 种子近无彩（灰/黑/白）时饱和归零，
    /// 中性值转纯灰阶，零暖棕。功能彩色
    /// （红绿灯/状态/封面/彩虹卡）不走此口。
    func derivedHex(_ hex: UInt32) -> UInt32 {
        guard derivesFromSuite else { return hex }
        func rgb(_ v: UInt32) -> (Double, Double, Double) {
            (Double((v >> 16) & 0xFF) / 255,
             Double((v >> 8) & 0xFF) / 255,
             Double(v & 0xFF) / 255)
        }
        func hsl(_ v: UInt32)
            -> (hue: Double, sat: Double, light: Double) {
            let (r, g, b) = rgb(v)
            let mx = Swift.max(r, g, b)
            let mn = Swift.min(r, g, b)
            let light = (mx + mn) / 2
            let delta = mx - mn
            guard delta > 0 else { return (0, 0, light) }
            let sat = delta / (1 - abs(2 * light - 1))
            let hue: Double
            if mx == r {
                hue = 60 * ((g - b) / delta)
                    .truncatingRemainder(dividingBy: 6)
            } else if mx == g {
                hue = 60 * ((b - r) / delta + 2)
            } else {
                hue = 60 * ((r - g) / delta + 4)
            }
            return (hue < 0 ? hue + 360 : hue, sat, light)
        }
        let seed = hsl(suiteSeedHex)
        let orig = hsl(hex)
        let sat = seed.sat < 0.03
            ? 0 : Swift.min(Swift.max(orig.sat, 0.14), 0.42)
        let chroma = (1 - abs(2 * orig.light - 1)) * sat
        let x = chroma * (1 - abs(
            (seed.hue / 60).truncatingRemainder(
                dividingBy: 2) - 1))
        let m = orig.light - chroma / 2
        let sector = Int(seed.hue / 60) % 6
        let comps: (Double, Double, Double)
        switch sector {
        case 0: comps = (chroma, x, 0)
        case 1: comps = (x, chroma, 0)
        case 2: comps = (0, chroma, x)
        case 3: comps = (0, x, chroma)
        case 4: comps = (x, 0, chroma)
        default: comps = (chroma, 0, x)
        }
        func byte(_ v: Double) -> UInt32 {
            UInt32(Swift.min(255, Swift.max(
                0, ((v + m) * 255).rounded())))
        }
        return (byte(comps.0) << 16)
            | (byte(comps.1) << 8) | byte(comps.2)
    }

    /// 恢复默认：陶土橙套装（自定义种子保留，
    /// 再切回自定义仍是上次选的颜色）。
    func resetAccent() { accentID = MonetSuite.fallback.id }
}

extension DesignTokens {
    /// 全 App 强调色唯一口径（禁各页写死蓝/青 tint）
    static var accent: Color {
        UI2ThemeStore.shared.accentColor
    }
    static var isMono: Bool { UI2ThemeStore.shared.isMono }
    /// 黑白灰外观（单色风格或黑白灰套装）：
    /// 中性化判定唯一口径，写死暖色一律经此派生。
    static var isMonoAppearance: Bool {
        UI2ThemeStore.shared.isMonoAppearance
    }
    /// 套装色相派生（见 UI2ThemeStore.derivedHex）：
    /// mono/duet 恒等，其余保明度换色相。
    static func derivedHex(_ hex: UInt32) -> UInt32 {
        UI2ThemeStore.shared.derivedHex(hex)
    }
    static var derivesFromSuite: Bool {
        UI2ThemeStore.shared.derivesFromSuite
    }
    /// 中性双态色：mono 走中性双值，其余
    /// 暖双值按套装色相派生（duet 恒等）。
    static func neutralAdaptive(dark: UInt32,
                                light: UInt32,
                                monoDark: UInt32,
                                monoLight: UInt32) -> Color {
        isMonoAppearance
            ? adaptive(dark: UIColor(rgb: monoDark),
                       light: UIColor(rgb: monoLight))
            : adaptive(dark: UIColor(rgb: derivedHex(dark)),
                       light: UIColor(rgb: derivedHex(light)))
    }
    /// 写死暖中性色派生：mono 换中性值，
    /// duet 原值逐字不变，其余套装/自定义
    /// 按套装色相保明度派生（功能彩色不走此口）。
    static func neutralized(_ normal: Color,
                            mono: Color) -> Color {
        if isMonoAppearance { return mono }
        guard derivesFromSuite else { return normal }
        var r: CGFloat = 0, g: CGFloat = 0
        var b: CGFloat = 0, a: CGFloat = 0
        guard UIColor(normal).getRed(
            &r, green: &g, blue: &b, alpha: &a)
        else { return normal }
        let hex = (UInt32((r * 255).rounded()) << 16)
            | (UInt32((g * 255).rounded()) << 8)
            | UInt32((b * 255).rounded())
        return Color(hex: derivedHex(hex)).opacity(a)
    }
    static func neutralized(hex: UInt32,
                            monoHex: UInt32) -> Color {
        Color(hex: isMonoAppearance
              ? monoHex : derivedHex(hex))
    }
    /// 开关/滑杆关态轨（暖灰 8A7A68 / mono 中灰）
    static var controlOffTrack: Color {
        neutralized(hex: 0x8A7A68, monoHex: 0x8A8A8A)
    }
    /// 白圆钮描边（暖墨 / mono 近黑，alpha 调用方叠）
    static var knobStroke: Color {
        neutralized(hex: 0x2D2520, monoHex: 0x1C1C1E)
    }
    /// 开屏游荡细线：duet 细金线原样，mono
    /// 次级墨灰阶，其余套装走配套次强调色
    /// （自定义同强调），不留金棕残留。
    static var duetGoldLine: Color {
        if isMonoAppearance { return inkSecondary }
        if !derivesFromSuite {
            return Color(hex: 0xC9A227)
        }
        return accentSecondary
    }
    /// 方式彩虹卡选中环：浅色用 accent 深值
    /// （accentLightHex），不用线色（线色浅色
    /// 压奶油纸/浅卡 <3:1 非文本亦不足）；
    /// 深色用 accent 深色值，mono 中性强调。
    static var methodSelectionRing: Color { accent }
    /// accent 深档（恒浅色模式值）：白底/浅面
    /// 上的强调图形（封面选中对勾）深色模式
    /// 也不用浅值压白（对比不足）。
    static var accentDeep: Color {
        isMono ? Color(hex: 0x2B2B2B)
            : Color(hex: UI2ThemeStore.shared
                .accentLightHex)
    }
    /// 工坊编号字：底为 duetOrange 线色，按底
    /// 亮度自动黑/白（onAccentHex 同法，恒
    /// ≥4.58:1）。单色风格底为墨色双态反转，
    /// 走 primaryInk 不变；黑白灰套装（莫奈
    /// 风格）底为 lineHex #9A9A9A 双态同值，
    /// 必须走 onAccent 自动取黑——旧版按
    /// isMonoAppearance 一并走 primaryInk，
    /// 浅色白字压 #9A9A9A 仅约 2.8:1。
    static var stepNumberInk: Color {
        if isMono { return primaryInk }
        return Color(hex: AccentContrast.onAccentHex(
            UI2ThemeStore.shared.lineHexEffective))
    }
    /// 次强调色（套装配套色，自定义/单色见 store 注）
    static var accentSecondary: Color {
        UI2ThemeStore.shared.secondaryColor
    }
    /// 强调底配字（亮度自动黑/白，恒 AA）
    static var onAccent: Color {
        UI2ThemeStore.shared.onAccentColor
    }
    /// 深色面（工坊彩卡/封面）上的强调色：恒取深色值，
    /// 浅色模式 accent 的深值压深卡对比不足故分开。
    static var accentOnDark: Color {
        isMono ? .white
            : Color(hex: UI2ThemeStore.shared.accentDarkHex)
    }

    /// 功能彩色恒原样：黑白灰只换背景/文字/
    /// 强调，红绿灯/彩虹卡/封面/状态色/设置图标
    /// 保留彩色（kotiya 定，双端同口径）。
    static func themed(_ color: Color) -> Color { color }
    static func themed(hex: UInt32) -> Color {
        Color(hex: hex)
    }
}
