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

    static let fallback = CoverPalette.curated[5]
}

/// 12 套策展色盘（高对比低脏度，禁止随机 HSV）：
/// 炽烈 0-3 / 沉静 4-7 / 律动 8-11。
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
        make("电光钴蓝", mesh: [0x04122E, 0x0A2A66, 0x1448B8,
                              0x071C47, 0x1B5FE0, 0x4D8DFF,
                              0x02081A, 0x04122E, 0x0D3380],
             glow: 0x1448B8, melt: 0x030B21, accent: 0x7FB0FF),
        make("复古橘红", mesh: [0x2E0D04, 0x66200A, 0xB03A12,
                              0x471707, 0xD95A24, 0xF08A4B,
                              0x180702, 0x2E0D04, 0x7A2A0E],
             glow: 0xB03A12, melt: 0x1F0903, accent: 0xFF9E66),
        make("深海松绿", mesh: [0x031A14, 0x07382B, 0x0D5C46,
                              0x05261D, 0x12805F, 0x2FA37E,
                              0x02100C, 0x031A14, 0x0A4634],
             glow: 0x0D5C46, melt: 0x02120E, accent: 0x5CC9A3),
        make("午夜极光青", mesh: [0x02181F, 0x053845, 0x0A5E73,
                               0x032630, 0x0E8296, 0x2FB3C4,
                               0x010E13, 0x02181F, 0x074554],
             glow: 0x0A5E73, melt: 0x021014, accent: 0x5FD4E6),
        make("烟熏暮紫", mesh: [0x170B26, 0x2E1750, 0x4A2780,
                              0x21103A, 0x6236A3, 0x8A5CC4,
                              0x0D0618, 0x170B26, 0x381E66],
             glow: 0x4A2780, melt: 0x10081C, accent: 0xB18FE0),
        make("暗金墨灰", mesh: [0x1A1608, 0x38300F, 0x5C4E18,
                              0x26200B, 0x7A6620, 0xA38A38,
                              0x0F0D04, 0x1A1608, 0x473B12],
             glow: 0x5C4E18, melt: 0x141106, accent: 0xD4B85C),
        make("深靛荧光青", mesh: [0x0A0A2E, 0x16165C, 0x2222A3,
                               0x101047, 0x0E7A8A, 0x17C4D9,
                               0x050518, 0x0A0A2E, 0x1A1A73],
             glow: 0x2222A3, melt: 0x07071F, accent: 0x3FE0F2),
        make("暗夜抹茶绿", mesh: [0x101F08, 0x22400F, 0x38661A,
                               0x182E0B, 0x4E8A24, 0x76B33F,
                               0x0A1405, 0x101F08, 0x2C5214],
             glow: 0x38661A, melt: 0x0C1706, accent: 0x9BD45C),
        make("酒红玫瑰金", mesh: [0x26060F, 0x4D0E22, 0x7A1A38,
                               0x380A19, 0x9E2A4D, 0xC45C7A,
                               0x160309, 0x26060F, 0x5E1430],
             glow: 0x7A1A38, melt: 0x1A040B, accent: 0xE08AA3),
        make("黑曜石银蓝", mesh: [0x0A1018, 0x182636, 0x2A425E,
                               0x111C29, 0x3D5E85, 0x6189B3,
                               0x05080D, 0x0A1018, 0x20344A],
             glow: 0x2A425E, melt: 0x080D14, accent: 0x93B8D9),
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
