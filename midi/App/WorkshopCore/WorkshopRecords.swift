import Foundation

/// 导出记录唯一写入方：最近 20 条，UserDefaults 键与 JSON
/// 格式与旧版完全兼容（workshopExportRecords），
/// 损坏时备份 .bak 后写回空数组，不静默丢数据。
enum WCExportRecordStore {
    private static let key = "workshopExportRecords"
    private static let maxRecords = 20

    static func load(
        defaults: UserDefaults = .standard
    ) -> [WCExportRecord] {
        guard let data = defaults.data(forKey: key) else { return [] }
        if let decoded = try? JSONDecoder().decode(
            [WCExportRecord].self, from: data) {
            return decoded
        }
        backupCorrupt(key: key, data: data, defaults: defaults)
        defaults.set(Data("[]".utf8), forKey: key)
        return []
    }

    @discardableResult
    static func record(
        fileName: String, kindLabel: String,
        defaults: UserDefaults = .standard
    ) -> [WCExportRecord] {
        var records = load(defaults: defaults)
        records.insert(WCExportRecord(
            fileName: fileName, kindLabel: kindLabel, date: Date()),
            at: 0)
        records = Array(records.prefix(maxRecords))
        if let data = try? JSONEncoder().encode(records) {
            defaults.set(data, forKey: key)
        }
        return records
    }

    static func clear(defaults: UserDefaults = .standard) {
        if let data = defaults.data(forKey: key),
           (try? JSONDecoder().decode(
               [WCExportRecord].self, from: data)) == nil {
            backupCorrupt(key: key, data: data, defaults: defaults)
        }
        defaults.removeObject(forKey: key)
    }

    private static func backupCorrupt(
        key: String, data: Data, defaults: UserDefaults
    ) {
        guard !data.isEmpty else { return }
        let first = "\(key).bak"
        if let existing = defaults.data(forKey: first) {
            if existing == data { return }
            var candidate = "\(key).bak."
                + "\(Int(Date().timeIntervalSince1970 * 1000))"
            var counter = 2
            while let other = defaults.data(forKey: candidate),
                  other != data {
                candidate = "\(key).bak."
                    + "\(Int(Date().timeIntervalSince1970 * 1000))"
                    + "-\(counter)"
                counter += 1
            }
            if defaults.data(forKey: candidate) == data { return }
            defaults.set(data, forKey: candidate)
        } else {
            defaults.set(data, forKey: first)
        }
    }
}
