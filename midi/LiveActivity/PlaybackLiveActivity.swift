import ActivityKit
import SwiftUI
import WidgetKit

@main
struct PlaybackWidgetBundle: WidgetBundle {
    var body: some Widget {
        PlaybackLiveActivity()
    }
}

/// 灵动岛/锁屏活动（27.8.45 重做）：
/// 旧版纯黑胶囊只剩音符+正计时、没曲名没
/// 封面（真机截图）。新版陶土橙封面块+
/// 波形、曲名、剩余时间、橙进度条，底
/// 暖黑与 App 同源。暂停即结束活动（见
/// LiveActivityManager），岛上只存在真
/// 播放态，暂停文案仅过渡瞬间兜底。
struct PlaybackLiveActivity: Widget {
    /// 陶土橙 #D97757（Duet 主色，扩展内
    /// 无 DesignTokens，写死同值）。
    static let accent = Color(
        red: 0.851, green: 0.467, blue: 0.341)
    static let deepAccent = Color(
        red: 0.706, green: 0.290, blue: 0.141)
    /// 深暖黑 #1A1613，与 App 深色画布同源。
    static let warmBlack = Color(
        red: 0.102, green: 0.086, blue: 0.075)

    var body: some WidgetConfiguration {
        ActivityConfiguration(
            for: PlaybackActivityAttributes.self
        ) { context in
            lockScreen(context.state)
                .activityBackgroundTint(Self.warmBlack)
                .activitySystemActionForegroundColor(
                    Self.accent)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    coverTile(size: 44)
                }
                DynamicIslandExpandedRegion(.center) {
                    VStack(alignment: .leading,
                           spacing: 2) {
                        Text(context.state.title)
                            .font(.headline)
                            .lineLimit(1)
                        Text(context.state.isPlaying
                             ? "正在播放" : "已暂停")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    remainingText(context.state)
                        .font(.headline)
                        .foregroundStyle(Self.accent)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    progressRow(context.state)
                }
            } compactLeading: {
                Image(systemName: "waveform")
                    .font(.system(size: 15,
                                  weight: .semibold))
                    .foregroundStyle(Self.accent)
            } compactTrailing: {
                remainingText(context.state)
                    .font(.system(size: 14,
                                  weight: .semibold))
                    .foregroundStyle(Self.accent)
            } minimal: {
                Image(systemName: "waveform")
                    .foregroundStyle(Self.accent)
            }
            .keylineTint(Self.accent)
        }
    }

    // MARK: 锁屏

    private func lockScreen(
        _ state: PlaybackActivityAttributes.ContentState
    ) -> some View {
        HStack(spacing: 12) {
            coverTile(size: 48)
            VStack(alignment: .leading, spacing: 6) {
                Text(state.title)
                    .font(.headline).lineLimit(1)
                    .foregroundStyle(.white)
                progressRow(state)
            }
            remainingText(state)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Self.accent)
        }
        .padding(14)
    }

    // MARK: 共用件

    /// 封面块：陶土橙渐变圆角块+白波形，
    /// 代旧版裸音符。无圆点装饰。
    private func coverTile(size: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: size * 0.28,
                         style: .continuous)
            .fill(LinearGradient(
                colors: [Self.accent, Self.deepAccent],
                startPoint: .topLeading,
                endPoint: .bottomTrailing))
            .frame(width: size, height: size)
            .overlay {
                Image(systemName: "waveform")
                    .font(.system(size: size * 0.42,
                                  weight: .semibold))
                    .foregroundStyle(.white)
            }
    }

    /// 剩余时间（倒计时），代旧版正计时
    /// 2:50 不知还剩多久。
    @ViewBuilder
    private func remainingText(
        _ state: PlaybackActivityAttributes.ContentState
    ) -> some View {
        if state.isPlaying {
            Text(timerInterval:
                    state.startDate...state.endDate,
                 countsDown: true)
                .monospacedDigit()
        } else {
            Text(Self.mmss(
                max(0, state.duration - state.elapsed)))
                .monospacedDigit()
        }
    }

    private func progressRow(
        _ state: PlaybackActivityAttributes.ContentState
    ) -> some View {
        HStack(spacing: 8) {
            if state.isPlaying {
                Text(timerInterval:
                        state.startDate...state.endDate,
                     countsDown: false)
                    .font(.caption2).monospacedDigit()
                    .foregroundStyle(.secondary)
                ProgressView(
                    timerInterval:
                        state.startDate...state.endDate,
                    countsDown: false)
                    .tint(Self.accent)
            } else {
                Text(Self.mmss(state.elapsed))
                    .font(.caption2).monospacedDigit()
                    .foregroundStyle(.secondary)
                ProgressView(
                    value: min(max(state.elapsed, 0),
                               max(state.duration, 1)),
                    total: max(state.duration, 1))
                    .tint(Self.accent)
            }
        }
    }

    static func mmss(_ seconds: Double) -> String {
        let total = max(0, Int(seconds))
        return String(format: "%d:%02d",
                      total / 60, total % 60)
    }
}
