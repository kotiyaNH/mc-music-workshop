import SwiftUI
import CoreImage

/// 封面配套色盘：环境光 / 大卡底部融色 / 强调色，
/// 供 AmbientCoverBackdrop 与大卡渐变无缝衔接。
struct CoverPalette: Equatable {
    let name: String
    /// MeshGradient 3×3 网格色（9 色）
    let meshColors: [Color]
    let ambientGlowColor: Color
    let cardBottomMeltColor: Color
    let accentColor: Color

    /// idle 无封面兜底随外观套装：陶土橙烟熏
    /// 陶土、睡莲暮紫、雾粉酒红、鼠尾草抹茶、
    /// 雾蓝灰银灰、暖金暗金，黑白灰黑曜石
    /// 银灰（封面派生环境光属功能色保留，
    /// 只套装化无来源兜底，零暖棕残留）
    static var fallback: CoverPalette {
        let store = UI2ThemeStore.shared
        if store.isMonoAppearance { return curated[11] }
        switch store.accentID {
        case "lily": return curated[6]
        case "rose": return curated[10]
        case "willow": return curated[9]
        case "cobalt": return curated[11]
        case "wheat": return curated[7]
        case UI2ThemeStore.customID:
            // 自定义按种子色相分桶，无彩种子走银灰
            let hex = store.customHex
            let r = Double((hex >> 16) & 0xFF) / 255
            let g = Double((hex >> 8) & 0xFF) / 255
            let b = Double(hex & 0xFF) / 255
            let mx = Swift.max(r, g, b)
            let mn = Swift.min(r, g, b)
            guard mx - mn > 0.03 else { return curated[11] }
            let delta = mx - mn
            var hue: Double
            if mx == r {
                hue = 60 * ((g - b) / delta)
                    .truncatingRemainder(dividingBy: 6)
            } else if mx == g {
                hue = 60 * ((b - r) / delta + 2)
            } else {
                hue = 60 * ((r - g) / delta + 4)
            }
            if hue < 0 { hue += 360 }
            switch hue {
            case ..<20, 330...: return curated[10]
            case ..<45: return curated[5]
            case ..<75: return curated[7]
            case ..<170: return curated[9]
            default: return curated[6]
            }
        default: return curated[5]
        }
    }
}

/// 12 套策展色盘（高对比低脏度，禁止随机 HSV）：
/// 炽烈 0-3 / 沉静 4-7 / 律动 8-11。
/// 无蓝盘：旧钴蓝/极光青/靛青/银蓝四盘真机
/// 整屏发蓝，已换品红/陶土/紫粉/银灰。
/// BPM+密度缩小候选组，指纹哈希定唯一色盘。
extension CoverPalette {
    static let curated: [CoverPalette] = [
        make("绯红黑胶", mesh: [0x2B060D, 0x5C0E1E, 0x8F1D33,
                              0x3D0A16, 0xA62639, 0xD94F5C,
                              0x12040A, 0x2B060D, 0x57182A],
             glow: 0x8F1D33, melt: 0x1A0409, accent: 0xFF7A85),
        make("琥珀熔岩", mesh: [0x2A1200, 0x5C2A05, 0x94450A,
                              0x3D1C02, 0xC46A12, 0xE89B3C,
                              0x140900, 0x2A1200, 0x63300A],
             glow: 0x94450A, melt: 0x1C0D02, accent: 0xFFB35C),
        make("电光品红", mesh: [0x2E041E, 0x660A3E, 0xB8145F,
                              0x47072E, 0xE01E7A, 0xFF5CA8,
                              0x180210, 0x2E041E, 0x800F4D],
             glow: 0xB8145F, melt: 0x1F0314, accent: 0xFF8FC0),
        make("复古橘红", mesh: [0x2E0D04, 0x66200A, 0xB03A12,
                              0x471707, 0xD95A24, 0xF08A4B,
                              0x180702, 0x2E0D04, 0x7A2A0E],
             glow: 0xB03A12, melt: 0x1F0903, accent: 0xFF9E66),
        make("深海松绿", mesh: [0x031A14, 0x07382B, 0x0D5C46,
                              0x05261D, 0x12805F, 0x2FA37E,
                              0x02100C, 0x031A14, 0x0A4634],
             glow: 0x0D5C46, melt: 0x02120E, accent: 0x5CC9A3),
        make("烟熏陶土", mesh: [0x241009, 0x4A2110, 0x7A3A1C,
                              0x331709, 0x9E5226, 0xC47A42,
                              0x140A05, 0x241009, 0x5C2C14],
             glow: 0x7A3A1C, melt: 0x180C05, accent: 0xE0A06A),
        make("烟熏暮紫", mesh: [0x170B26, 0x2E1750, 0x4A2780,
                              0x21103A, 0x6236A3, 0x8A5CC4,
                              0x0D0618, 0x170B26, 0x381E66],
             glow: 0x4A2780, melt: 0x10081C, accent: 0xB18FE0),
        make("暗金墨灰", mesh: [0x1A1608, 0x38300F, 0x5C4E18,
                              0x26200B, 0x7A6620, 0xA38A38,
                              0x0F0D04, 0x1A1608, 0x473B12],
             glow: 0x5C4E18, melt: 0x141106, accent: 0xD4B85C),
        make("深紫荧光粉", mesh: [0x1E0A2E, 0x3A145C, 0x5C22A3,
                              0x2A0F47, 0x7A1E9E, 0xC44DD9,
                              0x100518, 0x1E0A2E, 0x471773],
             glow: 0x5C22A3, melt: 0x12071F, accent: 0xE06AF2),
        make("暗夜抹茶绿", mesh: [0x101F08, 0x22400F, 0x38661A,
                               0x182E0B, 0x4E8A24, 0x76B33F,
                               0x0A1405, 0x101F08, 0x2C5214],
             glow: 0x38661A, melt: 0x0C1706, accent: 0x9BD45C),
        make("酒红玫瑰金", mesh: [0x26060F, 0x4D0E22, 0x7A1A38,
                               0x380A19, 0x9E2A4D, 0xC45C7A,
                               0x160309, 0x26060F, 0x5E1430],
             glow: 0x7A1A38, melt: 0x1A040B, accent: 0xE08AA3),
        make("黑曜石银灰", mesh: [0x141414, 0x262626, 0x3D3D3D,
                              0x1C1C1C, 0x525252, 0x7A7A7A,
                              0x0A0A0A, 0x141414, 0x333333],
             glow: 0x3D3D3D, melt: 0x0D0D0D, accent: 0xC9C9C9),
    ]

    private static func make(_ name: String, mesh: [UInt32],
                             glow: UInt32, melt: UInt32,
                             accent: UInt32) -> CoverPalette {
        CoverPalette(name: name,
                     meshColors: mesh.map { Color(hex: $0) },
                     ambientGlowColor: Color(hex: glow),
                     cardBottomMeltColor: Color(hex: melt),
                     accentColor: Color(hex: accent))
    }

    /// BPM+密度选组、指纹哈希定盘（确定性）。
    static func select(bpm: Double, noteDensity: Double,
                       trackCount: Int, hash: UInt64) -> CoverPalette {
        let group: Range<Int>
        if bpm >= 140 || noteDensity >= 8 {
            group = 0..<4          // 炽烈
        } else if trackCount >= 8 || noteDensity >= 4 {
            group = 8..<12         // 律动
        } else {
            group = 4..<8          // 沉静
        }
        // splitmix64 雪崩后再取模：相邻指纹色盘分散，
        // 不再整屏撞同一套红（模板分配同口径）
        var z = hash &+ 0x9E3779B97F4A7C15
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        z = z ^ (z >> 31)
        let index = group.lowerBound
            + Int(z % UInt64(group.count))
        return curated[index]
    }

    private static let ciContext = CIContext()

    /// 自定义相册封面兜底取色：CIAreaAverage 提取主色，
    /// 压低饱和/明度生成暗调 CoverPalette，环境光不断档。
    static func fromCustomImage(_ image: UIImage) -> CoverPalette {
        guard let ci = CIImage(image: image) else { return .fallback }
        let extent = ci.extent
        guard extent.width > 0, extent.height > 0,
              let filter = CIFilter(name: "CIAreaAverage",
                                    parameters: [
                                        kCIInputImageKey: ci,
                                        kCIInputExtentKey:
                                            CIVector(cgRect: extent),
                                    ]),
              let output = filter.outputImage else { return .fallback }
        var pixel: [UInt8] = [0, 0, 0, 0]
        Self.ciContext.render(output, toBitmap: &pixel,
                           rowBytes: 4,
                           bounds: CGRect(x: 0, y: 0, width: 1,
                                          height: 1),
                           format: .RGBA8,
                           colorSpace: CGColorSpaceCreateDeviceRGB())
        // 近全透明图平均色无意义，回退策展色盘
        guard pixel[3] >= 16 else { return .fallback }
        let r = Double(pixel[0]) / 255
        let g = Double(pixel[1]) / 255
        let b = Double(pixel[2]) / 255
        let base = Color(red: r, green: g, blue: b)
        // 暗调网格：主色向黑压三档，中心略亮
        func dim(_ f: Double) -> Color {
            Color(red: r * f, green: g * f, blue: b * f)
        }
        return CoverPalette(
            name: "自定义封面",
            meshColors: [dim(0.35), dim(0.6), dim(0.85),
                         dim(0.45), base, dim(1.0),
                         dim(0.2), dim(0.35), dim(0.55)],
            ambientGlowColor: dim(0.75),
            cardBottomMeltColor: dim(0.16),
            accentColor: dim(1.0))
    }
}

/// FNV-1a 确定性哈希（指纹→色盘/模板分配）
func coverHash(_ text: String) -> UInt64 {
    var hash: UInt64 = 0xcbf29ce484222325
    for byte in text.utf8 {
        hash ^= UInt64(byte)
        hash = hash &* 0x100000001b3
    }
    return hash
}
