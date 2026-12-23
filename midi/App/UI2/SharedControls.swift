import SwiftUI

// MARK: - 共用小件（自 DAWViews 提取，旧走带已删）（M/S、电平表、dB）

func dbText(_ volume: Float) -> String {
    if volume <= 0.001 { return "-∞ dB" }
    return String(format: "%.1f dB", 20 * log10(Double(volume)))
}

struct MSButton: View {
    let label: String
    let active: Bool
    let activeColor: Color
    let pal: Palette
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 10, weight: .bold))
                // S 选中浅灰底配主文字（同安卓），绿字对比度不足
                .foregroundStyle(active
                    ? (label == "M" ? Color.white : pal.text)
                    : pal.secondary)
                .frame(width: 26, height: 20)
                .background(active
                    ? (label == "M" ? activeColor : pal.greenSoft)
                    : pal.panelAlt, in: Capsule())
                .overlay(Capsule().stroke(pal.border))
                .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleButtonStyle())
        .accessibilityLabel(label == "M" ? "静音" : "独奏")
    }
}

/// 分段电平表（纯绘制，level 0...1）；调用方负责局部刷新
struct SegmentMeter: View {
    let level: Double
    let pal: Palette
    var vertical = false
    var segments = 14

    var body: some View {
        Canvas { context, size in
            let lit = Int((min(1, max(0, level)) * Double(segments)).rounded())
            for i in 0..<segments {
                let color: Color = i >= segments - 2 ? pal.meterRed
                    : i >= segments - 4 ? pal.meterYellow : pal.meterGreen
                let rect: CGRect
                if vertical {
                    let h = size.height / CGFloat(segments)
                    rect = CGRect(x: 0, y: size.height - CGFloat(i + 1) * h + 1,
                                  width: size.width, height: max(1, h - 2))
                } else {
                    let w = size.width / CGFloat(segments)
                    rect = CGRect(x: CGFloat(i) * w + 0.5, y: 0,
                                  width: max(1, w - 1), height: size.height)
                }
                context.fill(Path(roundedRect: rect, cornerRadius: 1),
                             with: .color(i < lit ? color
                                          : pal.meterBG.opacity(0.9)))
            }
        }
    }
}

/// 单轨横向电平：独立观察 engine，只重绘这一小条（估算：活跃音符力度峰值）
struct TrackLevelMeterH: View {
    let channel: Int
    @EnvironmentObject private var engine: PlayerEngine
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let pal = Palette(isDark: scheme == .dark)
        let level = engine.isPlaying
            && !engine.effectiveMuted.contains(channel)
            ? (engine.parsed?.level(channel: channel, at: engine.position) ?? 0)
                * Double(engine.channelVolume(channel))
            : 0
        SegmentMeter(level: level, pal: pal)
    }
}

/// 单轨/Master 纵向电平（混音台）
struct TrackLevelMeterV: View {
    let channel: Int? // nil = Master（各轨峰值）
    @EnvironmentObject private var engine: PlayerEngine
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let pal = Palette(isDark: scheme == .dark)
        SegmentMeter(level: level, pal: pal, vertical: true, segments: 18)
    }
    private var level: Double {
        guard engine.isPlaying, let parsed = engine.parsed else { return 0 }
        if let channel {
            guard !engine.effectiveMuted.contains(channel) else { return 0 }
            return parsed.level(channel: channel, at: engine.position)
                * Double(engine.channelVolume(channel))
        }
        var peak = 0.0
        for info in parsed.channels
        where !engine.effectiveMuted.contains(info.channel) {
            peak = max(peak, parsed.level(channel: info.channel,
                                          at: engine.position)
                       * Double(engine.channelVolume(info.channel)))
        }
        return peak * Double(engine.masterVolume)
    }
}

