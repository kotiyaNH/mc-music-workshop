import Foundation
// 模块化拆分：自 Stores.swift 纯搬移，入口与逻辑不变。
//

// MARK: - 数据层单一数据源（损坏备份 / 每轨音色 / 导出记录）

/// 损坏 JSON 备份：解析失败先备份到 `<key>.bak` 再写默认；
/// 已有 .bak 永不覆盖，不同原文另存带时间戳的备份键。
///
/// SEC4 口径（歌单/别名/收藏/最近/断点等本地存储）：
///  - 解码/类型校验失败：先把损坏原文备份（Data 键存原文，
///    plist 型键存 PropertyList 序列化），备份回读校验成功
///    后才允许回空并被后续保存覆盖；备份失败则该键进入
///    封锁集，后续自动保存跳过它，未经确认绝不覆盖原文。
///  - 能逐条抢救的（歌单数组、字典条目）抢救有效条目，
///    原文照样先备份，不整表陪葬。
enum CorruptDataBackup {
    /// 备份失败被封锁的键（本进程内）：保存路径必须查
    /// isBlocked 后跳过，宁可不落盘也不覆盖损坏原文。
    private static let lock = NSLock()
    private static var blockedKeys: Set<String> = []

    static func isBlocked(_ key: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return blockedKeys.contains(key)
    }

    private static func block(_ key: String) {
        lock.lock()
        blockedKeys.insert(key)
        lock.unlock()
    }

    /// 用户确认放弃损坏原文后解除封锁（备份仍保留）。
    static func confirmOverwrite(_ key: String) {
        lock.lock()
        blockedKeys.remove(key)
        lock.unlock()
    }

    /// 备份原文并回读校验；返回是否备份成功。
    /// 已有相同备份视为成功（不重复堆时间戳键）。
    @discardableResult
    static func backup(key: String, data: Data) -> Bool {
        guard !data.isEmpty else { return true }
        let defaults = UserDefaults.standard
        let first = "\(key).bak"
        if let existing = defaults.data(forKey: first) {
            if existing == data { return true }
            var candidate = "\(key).bak.\(Int(Date().timeIntervalSince1970 * 1000))"
            var counter = 2
            while let other = defaults.data(forKey: candidate),
                  other != data {
                candidate = "\(key).bak.\(Int(Date().timeIntervalSince1970 * 1000))-\(counter)"
                counter += 1
            }
            if defaults.data(forKey: candidate) == data {
                return true
            }
            defaults.set(data, forKey: candidate)
            return defaults.data(forKey: candidate) == data
        }
        defaults.set(data, forKey: first)
        return defaults.data(forKey: first) == data
    }

    /// 备份 UserDefaults 现值原文：Data 存原文，其余 plist
    /// 型（数组/字典/字符串/数值）存 plist 序列化。
    /// 键不存在返回 true（无原文可丢）；备份失败封锁该键
    /// 并返回 false，调用方不得再覆盖它。
    @discardableResult
    static func backupValue(key: String) -> Bool {
        let defaults = UserDefaults.standard
        guard let value = defaults.object(forKey: key) else {
            return true
        }
        let data: Data?
        if let raw = value as? Data {
            data = raw
        } else {
            data = try? PropertyListSerialization.data(
                fromPropertyList: value, format: .binary,
                options: 0)
        }
        guard let data, !data.isEmpty,
              backup(key: key, data: data) else {
            block(key)
            return false
        }
        return true
    }

    /// 带损坏备份的 [String] 读取（favSongs 等）：
    /// 类型不对先备份原文再回空；数组内非字符串条目
    /// 逐条剔除抢救其余，原文照样备份。
    static func loadStringArray(key: String) -> [String] {
        let defaults = UserDefaults.standard
        guard let value = defaults.object(forKey: key) else {
            return []
        }
        if let strings = value as? [String] { return strings }
        backupValue(key: key)
        if let mixed = value as? [Any] {
            return mixed.compactMap { $0 as? String }
        }
        return []
    }

    /// 带损坏备份的 [String: String] 读取（别名等）：
    /// 类型不对先备份原文，逐条抢救字符串值条目。
    static func loadStringDict(key: String) -> [String: String] {
        let defaults = UserDefaults.standard
        guard let value = defaults.object(forKey: key) else {
            return [:]
        }
        if let dict = value as? [String: String] { return dict }
        backupValue(key: key)
        guard let mixed = value as? [String: Any] else {
            return [:]
        }
        var result: [String: String] = [:]
        for (name, item) in mixed {
            if let text = item as? String {
                result[name] = text
            }
        }
        return result
    }

    /// 带损坏备份的 [String: Double] 读取（最近/断点）：
    /// 类型不对先备份原文，逐条抢救数值条目；非有限/
    /// 负值/超上限条目剔除（与 CoreLibrary 旧过滤同口径）。
    /// Bool 在 plist 里是 NSNumber 子类，必须排除，
    /// 否则 true 会被抢救成 1.0 秒假数据。
    static func loadSecondsDict(
        key: String, maxValue: Double) -> [String: Double] {
        let defaults = UserDefaults.standard
        guard let value = defaults.object(forKey: key) else {
            return [:]
        }
        func clean(_ dict: [String: Double]) -> [String: Double] {
            dict.filter { $0.value.isFinite && $0.value >= 0
                && $0.value <= maxValue }
        }
        // Bool 值会桥接成 1.0 混进 [String: Double]，
        // 含 Bool 的字典一律走下方逐条抢救并备份原文。
        let hasBool = (value as? [String: Any])?.values
            .contains { Self.isBoolValue($0) } ?? false
        if !hasBool, let dict = value as? [String: Double] {
            return clean(dict)
        }
        backupValue(key: key)
        guard let mixed = value as? [String: Any] else {
            return [:]
        }
        var result: [String: Double] = [:]
        for (name, item) in mixed {
            if Self.isBoolValue(item) { continue }
            if let number = item as? NSNumber {
                result[name] = number.doubleValue
            }
        }
        return clean(result)
    }

    /// plist Bool 精确判定：NSNumber(1.0) 用 `is Bool`
    /// 也会桥接成功误判，必须比 CFBoolean 类型。
    private static func isBoolValue(_ value: Any) -> Bool {
        CFGetTypeID(value as CFTypeRef)
            == CFBooleanGetTypeID()
    }

    /// 覆盖写守卫：封锁中的键跳过写入返回 false，
    /// 其余正常写返回 true。自动保存一律走这里。
    @discardableResult
    static func setUnlessBlocked(
        _ value: Any, forKey key: String) -> Bool {
        guard !isBlocked(key) else { return false }
        UserDefaults.standard.set(value, forKey: key)
        return true
    }
}

/// 每轨音色落盘：曲目 id -> {通道: 音色 id}，一首一份。
/// 切歌恢复（引擎校验后生效）；删库全曲剥除；重命名/恢复
/// 改名随曲迁移；真删后 prune。损坏备份 .bak 后写空对象。

/// 每轨音色指定（channelTimbresV1）引用迁移/清理：
/// 键为曲目 id（文件名）。重命名/回收站恢复改名时随曲
/// 迁移，真删/同名新曲占 id 时清理——此前 iOS 这两处
/// 都没接，改名丢音色、真删后同名新曲串认旧音色
/// （安卓 ChannelTimbreStore.migrate/removeSong 口径）。
/// 损坏原文先备份，备份失败封锁不覆盖（SEC4）。
enum ChannelTimbreStore {
    static let key = "channelTimbresV1"

    /// nil = 有数据但损坏且不可抢救（调用方放弃本次
    /// 迁移/清理，绝不拿空表覆盖原文）；无数据回空表。
    /// 单条坏值逐条剔除抢救其余。
    private static func loadRoot() -> [String: [String: String]]? {
        guard let data = UserDefaults.standard.data(forKey: key)
        else { return [:] }
        if let root = try? JSONDecoder().decode(
            [String: [String: String]].self, from: data) {
            return root
        }
        guard CorruptDataBackup.backup(key: key, data: data)
        else {
            _ = CorruptDataBackup.backupValue(key: key)
            return nil
        }
        guard let object = try? JSONSerialization.jsonObject(
                with: data) as? [String: Any] else { return nil }
        var salvaged: [String: [String: String]] = [:]
        for (trackID, value) in object {
            guard let channels = value as? [String: Any]
            else { continue }
            var cleaned: [String: String] = [:]
            for (channel, timbre) in channels {
                if let timbre = timbre as? String,
                   !timbre.isEmpty {
                    cleaned[channel] = timbre
                }
            }
            if !cleaned.isEmpty { salvaged[trackID] = cleaned }
        }
        return salvaged
    }

    private static func saveRoot(
        _ root: [String: [String: String]]) {
        if let data = try? JSONEncoder().encode(root) {
            CorruptDataBackup.setUnlessBlocked(data, forKey: key)
        }
    }

    /// 改名随迁：目标已有指定不覆盖（目标的指定属于
    /// 占名曲/先到者，与安卓 migrateMemory 口径一致），
    /// 旧键一律移除防同名新曲串认。
    static func migrate(from oldID: String, to newID: String) {
        guard oldID != newID, var root = loadRoot(),
              let entry = root.removeValue(forKey: oldID)
        else { return }
        if root[newID] == nil { root[newID] = entry }
        saveRoot(root)
    }

    /// 真删/同名新曲占 id：清该 id 的音色指定。
    static func remove(trackID: String) {
        guard var root = loadRoot(),
              root.removeValue(forKey: trackID) != nil
        else { return }
        saveRoot(root)
    }
}

/// 编辑草稿文件引用迁移/清理（草稿本体在
/// MidiEditorView 的 MidiEditorDraftStore，按 songID
/// 落 ApplicationSupport/MidiEditorDrafts/<base64url>.json）。
/// 重命名改 id 后草稿不迁 = 草稿丢失且旧草稿会被同名
/// 新曲串认；真删/同名新曲占 id 同理须清。本枚举只动
/// 文件与 JSON 内 songID 字段，不解码音符本体。
/// 注意：编辑器打开期间的待写 save 走其串行队列，
/// 本处文件迁移与之无锁协调——编辑器内改名场景仍需
/// MidiEditorDraftStore 提供同队列 migrate（父线接）。
enum EditorDraftFiles {
    private static func fileURL(songID: String) -> URL? {
        guard !songID.isEmpty,
              let base = FileManager.default.urls(
                for: .applicationSupportDirectory,
                in: .userDomainMask).first else { return nil }
        let encoded = Data(songID.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return base.appendingPathComponent(
            "MidiEditorDrafts", isDirectory: true)
            .appendingPathComponent(encoded + ".json")
    }

    /// 改名随迁：两份都存在时保留修改时间较新的一份
    /// 内容落到新 id，旧文件一律移除防串认。
    static func migrate(from oldID: String, to newID: String) {
        guard oldID != newID,
              let oldURL = fileURL(songID: oldID),
              let newURL = fileURL(songID: newID),
              FileManager.default.fileExists(
                atPath: oldURL.path)
        else { return }
        let fm = FileManager.default
        if fm.fileExists(atPath: newURL.path) {
            let oldMtime = (try? oldURL.resourceValues(
                forKeys: [.contentModificationDateKey])
                .contentModificationDate) ?? .distantPast
            let newMtime = (try? newURL.resourceValues(
                forKeys: [.contentModificationDateKey])
                .contentModificationDate) ?? .distantPast
            if oldMtime <= newMtime {
                try? fm.removeItem(at: oldURL)
                return
            }
        }
        // 改写 JSON 内 songID 后原子落新文件再删旧：
        // 只搬文件不改 songID，草稿加载校验
        // decoded.songID == songID 会判无效丢弃。
        guard let data = try? Data(contentsOf: oldURL),
              var object = try? JSONSerialization.jsonObject(
                with: data) as? [String: Any] else {
            // 草稿文件已损坏：不迁移坏数据，也不留旧 id
            // 串认同名新曲。
            try? fm.removeItem(at: oldURL)
            return
        }
        object["songID"] = newID
        guard let rewritten = try? JSONSerialization.data(
            withJSONObject: object) else { return }
        try? fm.createDirectory(
            at: newURL.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        if (try? rewritten.write(
            to: newURL, options: .atomic)) != nil {
            try? fm.removeItem(at: oldURL)
        }
    }

    /// 真删/同名新曲占 id：清该 id 的编辑草稿。
    static func remove(songID: String) {
        guard let url = fileURL(songID: songID) else { return }
        try? FileManager.default.removeItem(at: url)
    }
}
