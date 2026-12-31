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
        byteCount: Int? = nil, shortHash: String? = nil,
        defaults: UserDefaults = .standard
    ) -> [WCExportRecord] {
        var records = load(defaults: defaults)
        records.insert(WCExportRecord(
            fileName: fileName, kindLabel: kindLabel,
            date: Date(), byteCount: byteCount,
            shortHash: shortHash),
            at: 0)
        records = Array(records.prefix(maxRecords))
        if let data = try? JSONEncoder().encode(records) {
            defaults.set(data, forKey: key)
        }
        return records
    }

    /// 按回执落记录：大小取回执字节数，短哈希
    /// 流式读产物文件算（读不到为 nil，不拦记录）。
    @discardableResult
    static func record(
        receipt: WCReceipt,
        defaults: UserDefaults = .standard
    ) -> [WCExportRecord] {
        record(
            fileName: receipt.fileName,
            kindLabel: "\(receipt.kind.label) · "
                + receipt.syntax.label,
            byteCount: receipt.byteCount,
            shortHash: shortContentHash(fileURL: receipt.url),
            defaults: defaults)
    }

    /// 文件内容短哈希（FNV-1a 64 流式读，
    /// 12 位十六进制）：同名产物区分版本用，
    /// 不是安全哈希。
    static func shortContentHash(fileURL: URL) -> String? {
        guard let handle = try? FileHandle(
            forReadingFrom: fileURL) else { return nil }
        defer { try? handle.close() }
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        while let chunk = try? handle.read(
            upToCount: 256 * 1024), !chunk.isEmpty {
            for byte in chunk {
                hash ^= UInt64(byte)
                hash = hash &* 0x0000_0100_0000_01b3
            }
        }
        return String(format: "%012llx", hash & 0xFFFF_FFFF_FFFF)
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
