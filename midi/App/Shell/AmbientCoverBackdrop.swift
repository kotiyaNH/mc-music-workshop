import SwiftUI

/// 环境光优先级中枢：曲库页当前居中大卡 palette 强跟随；
/// 离开曲库页 clearExplore() 后回落当前播放曲的低干扰暗底，
/// 全程 0.45s 平滑过渡不闪烁。
@MainActor
final class AmbientPaletteStore: ObservableObject {
    static let shared = AmbientPaletteStore()
    @Published private(set) var explorePalette: CoverPalette?
    @Published private(set) var exploreSourceID: String?

    private init() {}

    func report(_ palette: CoverPalette, source: String) {
        if explorePalette != palette {
            explorePalette = palette
        }
        exploreSourceID = source
    }

    func clearExplore() {
        explorePalette = nil
        exploreSourceID = nil
    }
}

/// 环境光底布：纯黑 OLED 底 + CoverPalette 低明度大半径
/// 柔光。曲库页随居中大卡肉眼可见色相过渡（暗绯红/深海
/// 青/琥珀金/暮紫）；其余 Tab 低干扰暗底。禁固定蓝紫底。
struct AmbientCoverBackdrop: View {
    @EnvironmentObject private var engine: PlayerEngine
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var store = AmbientPaletteStore.shared
    @State private var enginePalette: CoverPalette = .fallback

    private var palette: CoverPalette {
        store.explorePalette ?? enginePalette
    }
    /// 曲库页强光、其余页弱光（低干扰）
    private var intensity: Double {
        store.explorePalette != nil ? 1.0 : 0.38
    }

    var body: some View {
        ZStack {
            DesignTokens.canvas
            RadialGradient(
                colors: [
                    palette.ambientGlowColor
                        .opacity(0.78 * intensity),
                    palette.ambientGlowColor
                        .opacity(0.30 * intensity),
                    .clear],
                center: UnitPoint(x: 0.5, y: 0.16),
                startRadius: 40, endRadius: 600)
            RadialGradient(
                colors: [
                    palette.accentColor.opacity(0.22 * intensity),
                    .clear],
                center: UnitPoint(x: 0.85, y: 0.72),
                startRadius: 20, endRadius: 460)
            // 60% 暗色遮罩保文字对比度（下半压暗）
            LinearGradient(
                colors: [.clear,
                         Color.black.opacity(0.6)],
                startPoint: UnitPoint(x: 0.5, y: 0.45),
                endPoint: .bottom)
        }
        .ignoresSafeArea()
        .animation(reduceMotion ? nil
                   : .easeInOut(
                       duration: DesignTokens.ambientTransition),
                   value: palette)
        .animation(reduceMotion ? nil
                   : .easeInOut(
                       duration: DesignTokens.ambientTransition),
                   value: intensity)
        .task(id: engine.currentSong?.id) {
            guard let song = engine.currentSong else {
                enginePalette = .fallback
                return
            }
            if let sig = await MidiCoverArtEngine
                .extractSignature(song: song) {
                let custom = MidiCoverArtEngine
                    .customURL(fingerprint: sig.fingerprint)
                if let data = try? Data(contentsOf: custom),
                   let image = UIImage(data: data) {
                    enginePalette = CoverPalette
                        .fromCustomImage(image)
                } else {
                    enginePalette = sig.palette
                }
            }
        }
    }
}
