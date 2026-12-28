import ActivityKit
import SwiftUI
import WidgetKit

@main
struct PlaybackWidgetBundle: WidgetBundle {
    var body: some Widget {
        PlaybackLiveActivity()
    }
}

struct PlaybackLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(
            for: PlaybackActivityAttributes.self
        ) { context in
            HStack(spacing: 12) {
                Image(systemName: context.state.isPlaying
                      ? "music.note" : "pause.fill")
                VStack(alignment: .leading, spacing: 4) {
                    Text(context.state.title)
                        .font(.headline).lineLimit(1)
                    if context.state.isPlaying {
                        ProgressView(
                            timerInterval: context.state
                                .startDate...context.state
                                .endDate,
                            countsDown: false)
                    }
                }
                Spacer()
                if context.state.isPlaying {
                    Text(timerInterval: context.state
                            .startDate...context.state
                            .endDate,
                         countsDown: false)
                        .monospacedDigit()
                } else {
                    Text(Self.mmss(context.state.elapsed))
                        .monospacedDigit()
                }
            }
            .padding()
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Image(systemName: "music.note")
                }
                DynamicIslandExpandedRegion(.center) {
                    Text(context.state.title).lineLimit(1)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if context.state.isPlaying {
                        Text(timerInterval: context.state
                                .startDate...context.state
                                .endDate,
                             countsDown: false)
                            .monospacedDigit()
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    if context.state.isPlaying {
                        ProgressView(
                            timerInterval: context.state
                                .startDate...context.state
                                .endDate,
                            countsDown: false)
                    }
                }
            } compactLeading: {
                Image(systemName: "music.note")
            } compactTrailing: {
                if context.state.isPlaying {
                    Text(timerInterval: context.state
                            .startDate...context.state
                            .endDate,
                         countsDown: false)
                        .monospacedDigit()
                } else {
                    Image(systemName: "pause.fill")
                }
            } minimal: {
                Image(systemName: "music.note")
            }
        }
    }

    static func mmss(_ seconds: Double) -> String {
        let total = max(0, Int(seconds))
        return String(format: "%d:%02d",
                      total / 60, total % 60)
    }
}
