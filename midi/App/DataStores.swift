import Foundation
// 模块化拆分：自 Stores.swift 纯搬移，入口与逻辑不变。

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

/// 每轨音色落盘：songID -> {通道: 音色 id}，一首一份。
/// 切歌恢复（引擎校验后生效）；删库全曲剥除；重命名/恢复
/// 改名随曲迁移；真删后 prune。损坏备份 .bak 后写空对象。
@MainActor
enum ChannelTimbreStore {
    private static let key = "channelTimbresV1"

    private static func loadRoot() -> [String: [String: String]] {
        guard let data = UserDefaults.standard.data(forKey: key)
        else { return [:] }
        if let decoded = try? JSONDecoder().decode(
            [String: [String: String]].self, from: data) {
            return decoded
        }
        CorruptDataBackup.backup(key: key, data: data)
        UserDefaults.standard.set(Data("{}".utf8), forKey: key)
        return [:]
    }

    private static func saveRoot(_ root: [String: [String: String]]) {
        if let data = try? JSONEncoder().encode(root) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    static func load(songID: String) -> [Int: String] {
        guard let perSong = loadRoot()[songID] else { return [:] }
        var result: [Int: String] = [:]
        for (channelKey, timbre) in perSong {
            if let channel = Int(channelKey),
               (0...15).contains(channel), !timbre.isEmpty {
                result[channel] = timbre
            }
        }
        return result
    }

    static func save(songID: String, timbres: [Int: String]) {
        var root = loadRoot()
        if timbres.isEmpty {
            root.removeValue(forKey: songID)
        } else {
            root[songID] = Dictionary(uniqueKeysWithValues:
                timbres.filter { (0...15).contains($0.key)
                    && !$0.value.isEmpty }
                    .map { (String($0.key), $0.value) })
            if root[songID]?.isEmpty == true {
                root.removeValue(forKey: songID)
            }
        }
        saveRoot(root)
    }

    static func migrate(from oldID: String, to newID: String) {
        guard oldID != newID else { return }
        var root = loadRoot()
        guard let from = root.removeValue(forKey: oldID) else { return }
        var to = root[newID] ?? [:]
        for (channel, timbre) in from where to[channel] == nil {
            to[channel] = timbre
        }
        root[newID] = to
        saveRoot(root)
    }

    /// 音色 id 迁移（旧绝对路径 -> 文件名），全曲引用一并改。
    static func migrateFontID(from oldID: String, to newID: String) {
        guard oldID != newID else { return }
        var root = loadRoot()
        var changed = false
        for songID in Array(root.keys) {
            var perSong = root[songID] ?? [:]
            for (channel, timbre) in perSong where timbre == oldID {
                perSong[channel] = newID
                changed = true
            }
            root[songID] = perSong
        }
        if changed { saveRoot(root) }
    }

    static func removeFont(_ fontID: String) {
        var root = loadRoot()
        var changed = false
        for songID in Array(root.keys) {
            let before = root[songID] ?? [:]
            let after = before.filter { $0.value != fontID }
            if after.count != before.count {
                changed = true
                if after.isEmpty {
                    root.removeValue(forKey: songID)
                } else {
                    root[songID] = after
                }
            }
        }
        if changed { saveRoot(root) }
    }

    /// 旧版 songID 为绝对路径：容器路径变化后按文件名迁移到新 id，
    /// 不让每轨音色因换容器被 prune 永久删除。
    static func migrateLegacyIDs(validIDs: Set<String>) {
        var root = loadRoot()
        var changed = false
        for key in Array(root.keys) where key.contains("/") {
            let name = (key as NSString).lastPathComponent
            guard validIDs.contains(name), let value = root[key]
            else { continue }
            root.removeValue(forKey: key)
            if root[name] == nil { root[name] = value }
            changed = true
        }
        if changed { saveRoot(root) }
    }

    /// 未知 id 不立即删：首次缺失记时间戳，宽限 7 天后才删，
    /// 删除前整表备份。防扫描异常/容器迁移误清全部记忆。
    static func pruneUnknown(validIDs: Set<String>) {
        migrateLegacyIDs(validIDs: validIDs)
        var root = loadRoot()
        let graceKey = "channelTimbresPruneGrace"
        var grace = UserDefaults.standard.dictionary(forKey: graceKey)
            as? [String: Double] ?? [:]
        let now = Date().timeIntervalSince1970
        var changed = false
        for key in Array(root.keys) where !validIDs.contains(key) {
            if let first = grace[key] {
                if now - first > 7 * 24 * 3600 {
                    if let data = try? JSONEncoder().encode(root) {
                        CorruptDataBackup.backup(key: key, data: data)
                    }
                    root.removeValue(forKey: key)
                    grace.removeValue(forKey: key)
                    changed = true
                }
            } else {
                grace[key] = now
            }
        }
        grace = grace.filter { root[$0.key] != nil
            && !validIDs.contains($0.key) }
        UserDefaults.standard.set(grace, forKey: graceKey)
        if changed { saveRoot(root) }
    }
}

/// 导出记录（开始菜单/设置/工坊共用同一份，最近 20 条）。
struct WorkshopExportRecord: Codable, Identifiable {
    var id = UUID()
    let fileName: String
    let kindLabel: String
    let date: Date
}

/// 导出记录唯一写入方：工坊追加、设置/工坊清空都经这里；
/// 损坏时备份 .bak 后写回空数组。
@MainActor
enum ExportRecordStore {
    private static let key = "workshopExportRecords"
    private static let maxRecords = 20

    static func load() -> [WorkshopExportRecord] {
        guard let data = UserDefaults.standard.data(forKey: key)
        else { return [] }
        if let decoded = try? JSONDecoder().decode(
            [WorkshopExportRecord].self, from: data) {
            return decoded
        }
        CorruptDataBackup.backup(key: key, data: data)
        UserDefaults.standard.set(Data("[]".utf8), forKey: key)
        return []
    }

    @discardableResult
    static func record(fileName: String,
                       kindLabel: String) -> [WorkshopExportRecord] {
        var records = load()
        records.insert(WorkshopExportRecord(
            fileName: fileName, kindLabel: kindLabel, date: Date()),
            at: 0)
        records = Array(records.prefix(maxRecords))
        if let data = try? JSONEncoder().encode(records) {
            UserDefaults.standard.set(data, forKey: key)
        }
        return records
    }

    static func clear() {
        if let data = UserDefaults.standard.data(forKey: key),
           (try? JSONDecoder().decode(
               [WorkshopExportRecord].self, from: data)) == nil {
            CorruptDataBackup.backup(key: key, data: data)
        }
        UserDefaults.standard.removeObject(forKey: key)
    }
}
