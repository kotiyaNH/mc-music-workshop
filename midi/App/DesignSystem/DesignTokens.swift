import SwiftUI

/// Phase 1 设计 token（用户定版，禁止自行魔改）：
/// OLED 近黑基色、封面环境光、Liquid Glass、白实心键。
/// 严禁固定蓝紫渐变作通用底；底栏图标无文字标签。
enum DesignTokens {
    /// 全局底层画布 #08090C
    static let canvas = Color(red: 8 / 255, green: 9 / 255,
                              blue: 12 / 255)
    /// 玻璃极细高光内描边
    static let glassStroke = Color.white.opacity(0.18)
    static let glassStrokeWidth: CGFloat = 0.5
    /// 卡片圆角 26–32
    static let cardRadius: CGFloat = 28
    static let largeCardRadius: CGFloat = 32
    static let smallCardRadius: CGFloat = 26
    /// 页边距 / 间距
    static let margin: CGFloat = 20
    static let gap: CGFloat = 12
    static let sectionGap: CGFloat = 26
    /// 悬浮 Dock 尺寸
    static let dockRoundSize: CGFloat = 48
    static let dockCapsuleHeight: CGFloat = 52
    /// 内容底部安全间距（避悬浮 Dock）
    static let dockClearance: CGFloat = 84
    /// 环境光切歌过渡
    static let ambientTransition: Double = 0.45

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
