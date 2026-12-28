import ActivityKit
import Foundation

/// Live Activity 生命周期：播放起、暂停/切曲/seek/
/// 变速更新区间、停播结束。计时本身由系统
/// timerInterval 推进，这里只在状态变化时推一次。
@MainActor
enum LiveActivityManager {
    private static var activity:
        Activity<PlaybackActivityAttributes>?
    private static var lastState:
        PlaybackActivityAttributes.ContentState?

    static func sync(title: String, isPlaying: Bool,
                     position: Double, duration: Double,
                     rate: Double) {
        guard ActivityAuthorizationInfo()
            .areActivitiesEnabled, duration > 0 else {
            return
        }
        let safeRate = rate > 0 ? rate : 1
        let now = Date()
        let start = now.addingTimeInterval(
            -position / safeRate)
        let end = start.addingTimeInterval(
            duration / safeRate)
        let state = PlaybackActivityAttributes
            .ContentState(
                title: title, isPlaying: isPlaying,
                startDate: start, endDate: end,
                elapsed: position, duration: duration)
        // 只在切歌/暂停/seek/变速推：同状态
        // （结束时刻差<1s）不重复推，剩余时间
        // 交系统 timerInterval 计时
        if let lastState,
           lastState.title == state.title,
           lastState.isPlaying == state.isPlaying,
           abs(lastState.endDate.timeIntervalSince(
               state.endDate)) < 1 {
            return
        }
        lastState = state
        let content = ActivityContent(
            state: state, staleDate: end)
        if let activity {
            Task { await activity.update(content) }
        } else {
            activity = try? Activity.request(
                attributes: PlaybackActivityAttributes(),
                content: content)
        }
    }

    static func end() {
        guard let activity else { return }
        self.activity = nil
        lastState = nil
        Task {
            await activity.end(nil,
                               dismissalPolicy: .immediate)
        }
    }
}
