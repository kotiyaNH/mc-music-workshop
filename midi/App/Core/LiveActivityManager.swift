import ActivityKit
import Foundation

/// Live Activity 生命周期（kotiya 口径）：
/// 有播放意图才保留灵动岛——真在播放，
/// 以及切歌解析/SF2 加载等有意图的过渡
/// （旧版只看 isPlaying，过渡期误判暂停
/// 把岛杀掉，起播再重建闪烁）；明确
/// 暂停/停止/播完/退出立即结束（暂停
/// 即清口径不变），无意图绝不新建。
/// 计时由系统 timerInterval 推进，只在
/// 状态变化推一次。
///
/// 竞态闸门：generation 在 end 与每次
/// 发起 request/update 时递增，过期异步
/// 完成不写 lastState（旧版 update 在途
/// 时暂停 end，完成回调又把状态写回，
/// 恢复播放被同状态去重吞掉永不重建）；
/// lastState 只在 request/update 成功后
/// 写，失败清状态供下次 sync 重试（旧版
/// 先写后发，request 失败也被去重挡住）；
/// 正在结束的活动登记 endingIDs 不得
/// 领养（旧版暂停后立刻恢复会领养垂死
/// 活动，update 落空岛消失且不再重建）。
@MainActor
enum LiveActivityManager {
    private static var activity:
        Activity<PlaybackActivityAttributes>?
    private static var lastState:
        PlaybackActivityAttributes.ContentState?
    private static var generation = 0
    private static var endingIDs: Set<String> = []

    /// 启动清理：上次划掉/杀进程遗留的活动
    /// 本进程静态引用为 nil，旧版会再 request
    /// 一个叠加重复。启动时未在播一律结束
    /// 全部遗留，不留孤儿灵动岛。
    static func cleanupOrphans() {
        end()
    }

    /// wantsPlayback 为播放意图（含 pending
    /// autoplay）：有意图的加载过渡保留并
    /// 更新活动（新曲名/落点先上岛，计时按
    /// 落点推进，真起播再 sync 校准）；无
    /// 意图即明确暂停/停止/播完落定，立即
    /// 结束全部活动、绝不新建也不保留。
    static func sync(title: String,
                     wantsPlayback: Bool,
                     position: Double, duration: Double,
                     rate: Double) {
        guard wantsPlayback else {
            end()
            return
        }
        guard ActivityAuthorizationInfo()
            .areActivitiesEnabled, duration > 0 else {
            return
        }
        // 持有的活动已结束/被用户划掉/正在
        // 结束：清引用与状态，下面重建，
        // 不对着死活动 update 还以为在岛上。
        if let held = activity, isDead(held) {
            activity = nil
            lastState = nil
        }
        let safeRate = rate > 0 ? rate : 1
        let now = Date()
        let start = now.addingTimeInterval(
            -position / safeRate)
        let endDate = start.addingTimeInterval(
            duration / safeRate)
        let state = PlaybackActivityAttributes
            .ContentState(
                title: title, isPlaying: true,
                startDate: start, endDate: endDate,
                elapsed: position, duration: duration)
        // 只在切歌/seek/变速推：同状态（结束
        // 时刻差<1s）且活动还活着不重复推。
        // lastState 只记成功推达的状态，失败
        // 已清，此处命中即岛上真是这份状态。
        if activity != nil, let lastState,
           lastState.title == state.title,
           lastState.isPlaying == state.isPlaying,
           abs(lastState.endDate.timeIntervalSince(
               state.endDate)) < 1 {
            return
        }
        // staleDate=曲终：划掉应用系统不给
        // 回调，岛最迟曲终标过期；本地播完/
        // 暂停/停止路径另行立即 end。
        let content = ActivityContent(
            state: state, staleDate: endDate)
        if let held = activity {
            push(content, state: state, to: held)
            return
        }
        // 领养存活遗留活动防重复 request 叠加；
        // 正在结束/已结束的一律不领养。
        let existing = Activity<
            PlaybackActivityAttributes>.activities
            .first { !isDead($0) }
        if let existing {
            activity = existing
            push(content, state: state, to: existing)
            return
        }
        // 新建：成功才写 lastState；失败清引用
        // 与状态，下次 sync（起播/seek/切歌）
        // 重新 request，不被去重永久挡住。
        generation += 1
        do {
            let created = try Activity.request(
                attributes: PlaybackActivityAttributes(),
                content: content)
            activity = created
            lastState = state
            endDuplicates(except: created.id)
        } catch {
            activity = nil
            lastState = nil
        }
    }

    /// 立即结束全部活动（含遗留），暂停/停止/
    /// 播完/退出/退后台无播放意图统一走这里。
    /// 代际递增作废在途 update 的状态回写。
    static func end() {
        generation += 1
        activity = nil
        lastState = nil
        let all = Activity<PlaybackActivityAttributes>
            .activities
        endActivities(all)
    }

    /// 推更新：完成且代际未过期、目标仍是
    /// 当前活动才写 lastState；推达时活动
    /// 已结束/被划掉则清引用与状态，下次
    /// sync 重建。顺带结束其余存活重复活动
    /// （request 新建与旧活动垂死重叠等）。
    private static func push(
        _ content: ActivityContent<
            PlaybackActivityAttributes.ContentState>,
        state: PlaybackActivityAttributes.ContentState,
        to target: Activity<PlaybackActivityAttributes>
    ) {
        endDuplicates(except: target.id)
        generation += 1
        let gen = generation
        Task {
            await target.update(content)
            guard gen == generation,
                  activity?.id == target.id else { return }
            if isEnded(target) {
                activity = nil
                lastState = nil
            } else {
                lastState = state
            }
        }
    }

    private static func isEnded(
        _ item: Activity<PlaybackActivityAttributes>
    ) -> Bool {
        item.activityState == .ended
            || item.activityState == .dismissed
    }

    private static func isDead(
        _ item: Activity<PlaybackActivityAttributes>
    ) -> Bool {
        isEnded(item) || endingIDs.contains(item.id)
    }

    private static func endDuplicates(except keepID: String) {
        let all = Activity<PlaybackActivityAttributes>
            .activities
        var duplicates: [Activity<
            PlaybackActivityAttributes>] = []
        for item in all where item.id != keepID {
            duplicates.append(item)
        }
        endActivities(duplicates)
    }

    /// 登记 endingIDs 后异步结束：结束完成前
    /// sync 不得领养这些活动；完成后移除
    /// 登记（届时 activityState 已是 ended，
    /// 领养检查仍会排除）。
    private static func endActivities(
        _ items: [Activity<PlaybackActivityAttributes>]
    ) {
        for item in items
        where !endingIDs.contains(item.id) {
            endingIDs.insert(item.id)
            Task {
                await item.end(
                    nil, dismissalPolicy: .immediate)
                endingIDs.remove(item.id)
            }
        }
    }
}
