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
    static let canvas = adaptive(
        dark: UIColor(rgb: 0x1A1613),
        light: UIColor(rgb: 0xFAF9F5))
    /// 主文字/图标：深白 / 浅近黑
    static let ink = adaptive(
        dark: UIColor(rgb: 0xF5F0E9),
        light: UIColor(rgb: 0x2D2520))
    /// 次级文字：双态暖灰实色（深 #C4B5A5
    /// 9.0:1 / 浅 #5C4F43 7.5:1，卡面 7.8/6.4:1）。
    /// 旧深纯白 72% 冷、浅暖棕，深浅色相不一。
    static let inkSecondary = adaptive(
        dark: UIColor(rgb: 0xC4B5A5),
        light: UIColor(rgb: 0x5C4F43))
    /// 弱文字：恒弱于次级一档（深 #AEA08F
    /// 7.0:1 / 浅 #6E6053 5.8:1，卡面 6.1/4.9:1）。
    /// 旧浅 #65584C 比次级 #6E6258 还深，
    /// 层级倒挂（弱字抢次级），本批修正。
    static let inkTertiary = adaptive(
        dark: UIColor(rgb: 0xAEA08F),
        light: UIColor(rgb: 0x6E6053))
    /// 危险/删除：深浅双值。旧写死 0xE5484D 在
    /// 浅底只有 3.53:1，小字不达标。
    static var danger: Color {
        themed(adaptive(dark: UIColor(rgb: 0xFF8A80),
                        light: UIColor(rgb: 0xC62F35)))
    }
    /// 成功状态字：旧写死 0x1F8A4C 浅底 3.94:1。
    static var success: Color {
        themed(adaptive(dark: UIColor(rgb: 0x4CC38A),
                        light: UIColor(rgb: 0x177A44)))
    }
    /// 卡片面（27.8.30 抬一档分层）：深暖白 9% /
    /// 浅 #EFE6D8（对画布 1.16:1，旧 1.11:1
    /// 卡边几乎看不见、与描边一起糊）。
    static let card = adaptive(
        dark: UIColor(rgb: 0xF5F0E9)
            .withAlphaComponent(0.09),
        light: UIColor(rgb: 0xEFE6D8))
    /// 卡片面（更实）：深暖白 15% / 浅 #E7D9C4
    /// （对画布 1.27:1），与 card 拉开一档。
    static let cardStrong = adaptive(
        dark: UIColor(rgb: 0xF5F0E9)
            .withAlphaComponent(0.15),
        light: UIColor(rgb: 0xE7D9C4))
    /// 暖卡面：浅 EFE6D8 / 深 2A221C（对画布
    /// 1.16/1.15:1），内容卡统一（禁彩虹深卡、
    /// 灰褐渐变压浅底）。
    static let warmCard = adaptive(
        dark: UIColor(rgb: 0x2A221C),
        light: UIColor(rgb: 0xEFE6D8))
    /// 面板不透明底（真机修复）：cardStrong 深色
    /// 仅白 12%，叠在封面环境光上大面积透出、
    /// 文字与封面叠读。工作室面板内容区先铺此
    /// 不透明底（深 #17181C / 浅同 cardStrong），
    /// 再叠 cardStrong 提亮，封面零透出。
    static let panelOpaque = adaptive(
        dark: UIColor(rgb: 0x2A221C),
        light: UIColor(rgb: 0xEFE6D8))
    /// 玻璃/卡面描边（27.8.30 抬一档+暖色）：
    /// 深暖白 24% / 浅暖墨 18%（对画布约
    /// 2.1/1.5:1）；旧白18%/黑12% 浅色卡边
    /// 近乎消失、深色冷白与暖底打架。
    static let glassStroke = adaptive(
        dark: UIColor(rgb: 0xF5F0E9)
            .withAlphaComponent(0.24),
        light: UIColor(rgb: 0x2D2520)
            .withAlphaComponent(0.18))
    static let glassStrokeWidth: CGFloat = 0.5
    /// 主操作实心键：深白底黑字 / 浅黑底白字（反转）
    static let primaryFill = adaptive(dark: .white,
                                      light: UIColor(rgb: 0x2D2520))
    static let primaryInk = adaptive(dark: .black,
                                     light: .white)
    /// 环境光遮罩：深黑 35%（底已纯黑、光晕已降强，
    /// 只压氛围不糊底）/ 浅白 55% 提亮保黑字
    static let ambientVeil = adaptive(
        dark: UIColor.black.withAlphaComponent(0.35),
        light: UIColor(rgb: 0xFAF9F5).withAlphaComponent(0.55))
    /// 自定义壁纸专用遮罩：壁纸亮度不可控，不能再
    /// 降遮罩。极端反亮度实算：浅色黑壁纸上奶油
    /// 85% 合成约 #D4D4D0，ink 约 10.1:1、次级字
    /// 约 4.0:1（次级字多压卡面，不直压背景）；
    /// 深色白壁纸上黑 78% 合成约 #383838，ink
    /// 约 10.3:1、次级字约 5.6:1。壁纸仍透出轮廓，
    /// 但不再把正文打到不可读。
    static let wallpaperVeil = adaptive(
        dark: UIColor.black.withAlphaComponent(0.78),
        light: UIColor(rgb: 0xFAF9F5).withAlphaComponent(0.85))
    /// 选中滑块渐变两端（27.8.21 黑滑块）：
    /// 顶 #2A2A2E 微光→底纯黑，液态反光不灰；
    /// 深浅同黑，字走 barSelectedInk 白。
    static let selectionTop = adaptive(
        dark: UIColor(red: 42 / 255, green: 42 / 255,
                      blue: 46 / 255, alpha: 1),
        light: UIColor(rgb: 0x3A302A))
    static let selectionBottom = adaptive(
        dark: .black, light: UIColor(rgb: 0x2D2520))
    /// 悬浮栏玻璃底衬 tint（27.8.20）：与左右圆钮
    /// 同透明同材质——圆钮是纯 glassEffect 无底色，
    /// 胶囊旧垫深#1C1C1E@88%太不透（真机截图）。
    /// 只留白6%/浅10%微光托轮廓，内容透出折射；
    /// 选中滑块纯黑保留可辨。
    static let barGlassTint = adaptive(
        dark: UIColor.white.withAlphaComponent(0.06),
        light: UIColor.white.withAlphaComponent(0.10))
    /// 顶/底栏选中块（27.8.21，27.8.30 与
    /// liquidSelectionSlider 渐变统一为一套：
    /// 底端恒本色、顶端 selectionTop 微光，
    /// 分段条不再另走纯实心）：纯黑 + 白字
    /// （对比 21:1），深浅同黑；旧灰 #66666B
    /// 真机嫌灰。黑块靠 0.5 高光描边在黑底
    /// 分界。与 primaryFill 分开，顶底同源。
    static let barSelectedFill = adaptive(
        dark: .black, light: UIColor(rgb: 0x2D2520))
    static let barSelectedInk = adaptive(
        dark: .white, light: .white)
    /// Duet 风格 token（27.8.28 开屏引导，全面运用）：
    /// 陶土橙只作线条与关键强调，选中/主操作保留
    /// 黑白规矩；浅奶油纸+暖墨、深暖黑+暖白。
    /// 对比：暖墨 #2D2520/奶油 #FAF9F5 ≈14.5:1，
    /// 暖白 #F5F0E9/暖黑 #1A1613 ≈14.8:1，
    /// 次级暖灰双态均 ≥7:1，橙线为图形元素 ≥3:1。
    static let duetOrange = Color(hex: 0xD97757)
    /// 橙作选中/焦点/页码等非文本指示时用深一档：
    /// #D97757 浅色压奶油纸仅约 2.96:1、压浅暖卡
    /// 约 2.68:1，低于非文本 3:1；浅色 #B44A24
    /// 约 5.05/4.57:1。装饰橙线仍用 duetOrange。
    static let duetOrangeIndicator = adaptive(
        dark: UIColor(rgb: 0xD97757),
        light: UIColor(rgb: 0xB44A24))
    static let duetCanvas = adaptive(
        dark: UIColor(rgb: 0x1A1613),
        light: UIColor(rgb: 0xFAF9F5))
    static let duetInk = adaptive(
        dark: UIColor(rgb: 0xF5F0E9),
        light: UIColor(rgb: 0x2D2520))
    /// 与 inkSecondary 同值同源，禁再各写一份
    /// 漂移成两套次级色。
    static let duetInkSecondary = adaptive(
        dark: UIColor(rgb: 0xC4B5A5),
        light: UIColor(rgb: 0x5C4F43))
    /// 浮动顶栏防压字背衬：画布色渐隐，滚动内容
    /// 从栏下过时标题不与分段叠读（不吃触摸）。
    static let topBarScrim = adaptive(
        dark: UIColor(rgb: 0x1A1613).withAlphaComponent(0.82),
        light: UIColor(rgb: 0xFAF9F5).withAlphaComponent(0.82))
    /// 玻璃描边渐变高光端
    static let glassHighlight = adaptive(
        dark: UIColor.white.withAlphaComponent(0.20),
        light: UIColor.white.withAlphaComponent(0.32))
    static let glassHighlightLow = adaptive(
        dark: UIColor.white.withAlphaComponent(0.10),
        light: UIColor.black.withAlphaComponent(0.08))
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
    /// 底距单一口径 dockBottomPadding：竖屏
    /// max(16, 底部安全区)——刘海机 34 不贴底
    /// 被切、SE 安全区 0 时 16 不悬空；
    /// 横屏显式档 12（间距不走系数缩放）。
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
        landscape
            ? 12
            : max(dockBottomInset, windowBottomSafeInset)
    }
    /// 滚动末行避让（物理底口径，竖屏）：
    /// 底距 + 胶囊高 + 间隙（刘海机 34+56+16
    /// =106、SE 16+56+16=88），同源推导。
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
    /// 目标（底距+胶囊高+间隙；横屏底距显式
    /// 12、胶囊缩放 48、间隙恒 16，合计 76）
    /// 减底部安全区，下限 16 保呼吸。
    /// 刘海机 106−34=72、SE 88−0=88。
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
    /// 播放页底部胶囊组距物理底 16 时，安全区内
    /// 坐标 padding（可为负：内容被模态容器还了
    /// 底部安全区，负 padding 把胶囊压回物理底
    /// 上方 16，与 Dock 同口径，不再 34+8=42）。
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
    case monet, mono
    var id: String { rawValue }
    var label: String {
        self == .monet ? "莫奈彩色" : "黑白单色"
    }
}

/// 莫奈强调色（策展色，深/浅双值保对比度；
/// 去蓝色写死：全 App tint/强调统一走此选择）。
struct MonetAccent: Identifiable, Hashable {
    let id: String
    let name: String
    let darkHex: UInt32
    let lightHex: UInt32

    var color: Color {
        DesignTokens.adaptive(
            dark: UIColor(rgb: darkHex),
            light: UIColor(rgb: lightHex))
    }

    static let all: [MonetAccent] = [
        .init(id: "duet", name: "陶土橙",
              darkHex: 0xE08A6B, lightHex: 0xB44A24),
        .init(id: "lily", name: "睡莲青",
              darkHex: 0x5EC8B8, lightHex: 0x147D6E),
        .init(id: "iris", name: "鸢尾紫",
              darkHex: 0xB3A6E0, lightHex: 0x5B4B9E),
        .init(id: "sunrise", name: "日出橘",
              darkHex: 0xF2A488, lightHex: 0xB44A24),
        .init(id: "rose", name: "玫瑰粉",
              darkHex: 0xE8A9C9, lightHex: 0xB04A7E),
        .init(id: "willow", name: "柳绿",
              darkHex: 0xA8C686, lightHex: 0x4F7A33),
        .init(id: "wheat", name: "麦金",
              darkHex: 0xE8C46A, lightHex: 0x8A5F0E),
        .init(id: "cobalt", name: "钴蓝",
              darkHex: 0x8FB0DC, lightHex: 0x33527E),
        .init(id: "neutral", name: "中性黑白",
              darkHex: 0xF2F2F2, lightHex: 0x111318),
    ]
    static let fallback = all[0]
}

extension UIColor {
    convenience init(rgb: UInt32) {
        self.init(red: CGFloat((rgb >> 16) & 0xFF) / 255,
                  green: CGFloat((rgb >> 8) & 0xFF) / 255,
                  blue: CGFloat(rgb & 0xFF) / 255, alpha: 1)
    }
}

/// 主题中枢：风格/强调色/封面灰度持久化，
/// 根视图观察本 store 后以 .tint + environment
/// 下发，设置页可视化选择写回此处即时生效。
final class UI2ThemeStore: ObservableObject {
    static let shared = UI2ThemeStore()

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
        let savedAccent = d.string(forKey: "ui2AccentV1")
        // 落盘值失效（旧版本色板）归一到默认，
        // 防设置页无一色板选中、强调色却已回退
        accentID = MonetAccent.all.contains {
            $0.id == savedAccent
        } ? (savedAccent ?? MonetAccent.fallback.id)
            : MonetAccent.fallback.id
        monoCoverGray = d.object(forKey: "ui2MonoCoverGray")
            as? Bool ?? true
    }

    var isMono: Bool { style == .mono }

    var accent: MonetAccent {
        MonetAccent.all.first { $0.id == accentID }
            ?? MonetAccent.fallback
    }

    /// 生效强调色：单色模式恒中性黑白
    var accentColor: Color {
        isMono ? DesignTokens.ink : accent.color
    }
}

extension DesignTokens {
    /// 全 App 强调色唯一口径（禁各页写死蓝/青 tint）
    static var accent: Color {
        UI2ThemeStore.shared.accentColor
    }
    static var isMono: Bool { UI2ThemeStore.shared.isMono }
    /// 深色面（工坊彩卡/封面）上的强调色：恒取深色值，
    /// 浅色模式 accent 的深值压深卡对比不足故分开。
    static var accentOnDark: Color {
        isMono ? .white
            : Color(hex: UI2ThemeStore.shared.accent.darkHex)
    }

    /// 彩色转主题色：单色模式取同明度灰阶，
    /// 莫奈模式原样。工坊彩卡/设置图标/环境光走此口。
    static func themed(_ color: Color) -> Color {
        guard isMono else { return color }
        // 动态色先按当前 trait 解析再取 RGB，
        // 否则 getRed 失败原样返回，单色漏彩
        let ui = UIColor(color).resolvedColor(
            with: UITraitCollection.current)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0
        var a: CGFloat = 0
        guard ui.getRed(&r, green: &g, blue: &b,
                        alpha: &a) else { return color }
        let lum = 0.299 * r + 0.587 * g + 0.114 * b
        return Color(uiColor: UIColor(
            red: lum, green: lum, blue: lum, alpha: a))
    }
    static func themed(hex: UInt32) -> Color {
        themed(Color(hex: hex))
    }
}
