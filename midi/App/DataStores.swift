import Foundation
// 模块化拆分：自 Stores.swift 纯搬移，入口与逻辑不变。
//

// MARK: - 数据层单一数据源（损坏备份 / 每轨音色 / 导出记录）

/// 损坏 JSON 备份：解析失败先备份到 `<key>.bak` 再写默认；
/// 已有 .bak 永不覆盖，不同原文另存带时间戳的备份键。
enum CorruptDataBackup {
    static func backup(key: String, data: Data) {
        guard !data.isEmpty else { return }
        let defaults = UserDefaults.standard
        let first = "\(key).bak"
        if let existing = defaults.data(forKey: first) {
            if existing == data { return }
            var candidate = "\(key).bak.\(Int(Date().timeIntervalSince1970 * 1000))"
            var counter = 2
            while let other = defaults.data(forKey: candidate),
                  other != data {
                candidate = "\(key).bak.\(Int(Date().timeIntervalSince1970 * 1000))-\(counter)"
                counter += 1
            }
            if defaults.data(forKey: candidate) == data { return }
            defaults.set(data, forKey: candidate)
        } else {
            defaults.set(data, forKey: first)
        }
    }
}

/// 每轨音色落盘：曲目 id -> {通道: 音色 id}，一首一份。
/// 切歌恢复（引擎校验后生效）；删库全曲剥除；重命名/恢复
/// 改名随曲迁移；真删后 prune。损坏备份 .bak 后写空对象。
