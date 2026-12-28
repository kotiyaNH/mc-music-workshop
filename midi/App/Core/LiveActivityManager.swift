import ActivityKit
import Foundation

/// Live Activity 生命周期（kotiya 口径）：
/// 只有真在播放（用户主动留后台继续播）才
/// 保留灵动岛；暂停只短暂保留 5 分钟过期
/// 自动结束；停止/播完/退出立即结束；
/// 没在播绝不新建（旧版暂停/加载/seek 都
/// sync 新建且 staleDate=曲终、无过期，
/// 灵动岛常驻后台）。计时由系统
/// timerInterval 推进，只在状态变化推一次。
@MainActor
enum LiveActivityManager {
    private static var activity:
        Activity<PlaybackActivityAttributes>?
    private static var lastState:
        PlaybackActivityAttributes.ContentState?
    private static var pauseExpiryTask: Task<Void, Never>?
    /// 暂停保留时长：过期自动 end，不常驻。
    static let pauseKeepSeconds: TimeInterval = 300

    /// 启动清理：上次划掉/杀进程遗留的活动
    /// 本进程静态引用为 nil，旧版会再 request
    /// 一个叠加重复。启动时未在播一律结束
    /// 全部遗留，不留孤儿灵动岛。
    static func cleanupOrphans() {
        let orphans = Activity<PlaybackActivityAttributes>
            .activities
        guard !orphans.isEmpty else { return }
        activity = nil
        lastState = nil
        Task {
            for orphan in orphans {
                await orphan.end(
                    nil, dismissalPolicy: .immediate)
            }
        }
    }

    static func sync(title: String, isPlaying: Bool,
                     position: Double, duration: Double,
                     rate: Double) {
        guard ActivityAuthorizationInfo()
            .areActivitiesEnabled, duration > 0 else {
            return
        }
        // 没在播且无现存活动：绝不新建。
        // 暂停/加载/seek/切歌备好态都不上岛，
        // 只有真起播才 request。
        if !isPlaying, activity == nil {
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
        // （结束时刻差<1s）不重复推
        if let lastState,
           lastState.title == state.title,
           lastState.isPlaying == state.isPlaying,
           abs(lastState.endDate.timeIntervalSince(
               state.endDate)) < 1 {
            return
        }
        lastState = state
        // staleDate：播放=曲终（播完系统标过期，
        // 本地播完路径另行立即 end）；暂停=
        // 现在+5 分钟，并本地定时到点真 end，
        // stale 只变灰不消失，必须主动结束。
        let stale = isPlaying
            ? end
            : now.addingTimeInterval(pauseKeepSeconds)
        let content = ActivityContent(
            state: state, staleDate: stale)
        if let activity {
            Task { await activity.update(content) }
        } else if isPlaying {
            // 领养遗留活动防重复 request 叠加
            if let existing = Activity<
                PlaybackActivityAttributes>.activities.first {
                activity = existing
                Task { await existing.update(content) }
            } else {
                activity = try? Activity.request(
                    attributes: PlaybackActivityAttributes(),
                    content: content)
            }
        }
        if isPlaying {
            pauseExpiryTask?.cancel()
            pauseExpiryTask = nil
        } else {
            schedulePauseExpiry()
        }
    }

    private static func schedulePauseExpiry() {
        pauseExpiryTask?.cancel()
        pauseExpiryTask = Task {
            try? await Task.sleep(
                for: .seconds(pauseKeepSeconds))
            guard !Task.isCancelled else { return }
            end()
        }
    }

    /// 立即结束全部活动（含遗留），停止/播完/
    /// 退出/退后台未播放统一走这里。
    static func end() {
        pauseExpiryTask?.cancel()
        pauseExpiryTask = nil
        activity = nil
        lastState = nil
        let all = Activity<PlaybackActivityAttributes>
            .activities
        guard !all.isEmpty else { return }
        Task {
            for item in all {
                await item.end(
                    nil, dismissalPolicy: .immediate)
            }
        }
    }
}
