import ActivityKit
import Foundation

/// Live Activity 共享属性（App 与扩展同源编译）。
/// 计时走系统 timerInterval：状态只带起止日期，
/// 系统逐秒推进，App 不手动刷秒。
struct PlaybackActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var title: String
        var isPlaying: Bool
        /// 系统计时区间（已按倍速折算墙钟）；
        /// 暂停时区间为空意义，用 elapsed 静态显。
        var startDate: Date
        var endDate: Date
        var elapsed: Double
        var duration: Double
    }
}
