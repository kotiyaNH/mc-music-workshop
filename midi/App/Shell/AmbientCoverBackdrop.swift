import SwiftUI

/// 环境光底布：纯黑 OLED 底 + 当前曲 CoverPalette
/// 低明度大半径柔光，切歌 0.45s 平滑过渡。
/// 禁止固定蓝紫渐变通用底。
struct AmbientCoverBackdrop: View {
    @EnvironmentObject private var engine: PlayerEngine
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var palette: CoverPalette = .fallback

    var body: some View {
        ZStack {
            DesignTokens.canvas
            RadialGradient(
                colors: [palette.ambientGlowColor.opacity(0.55),
                         palette.ambientGlowColor.opacity(0.18),
                         .clear],
                center: UnitPoint(x: 0.5, y: 0.18),
                startRadius: 40, endRadius: 560)
            RadialGradient(
                colors: [palette.accentColor.opacity(0.16),
                         .clear],
                center: UnitPoint(x: 0.85, y: 0.75),
                startRadius: 20, endRadius: 420)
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
        .task(id: engine.currentSong?.id) {
            guard let song = engine.currentSong else {
                palette = .fallback
                return
            }
            if let sig = await MidiCoverArtEngine
                .extractSignature(song: song) {
                let custom = MidiCoverArtEngine
                    .customURL(fingerprint: sig.fingerprint)
                if let data = try? Data(contentsOf: custom),
                   let image = UIImage(data: data) {
                    palette = CoverPalette.fromCustomImage(image)
                } else {
                    palette = sig.palette
                }
            }
        }
    }
}
