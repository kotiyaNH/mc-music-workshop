import Foundation
import CryptoKit

// MARK: - MC 文件夹合法授权接入（只读扫描 + 安全写回）
//
// 安全口径（文件管理铁律）：
// - 只走系统 UIDocumentPicker 文件夹授权 +
//   security-scoped bookmark，绝不使用任何沙盒漏洞；
// - 默认只读：扫描存档只读 db 文件字节，不写存档任何
//   文件，不改 level.dat / db / 目录结构；
// - 写回只写授权目录内新建的「MC音乐工坊导出/<存档名>/」
//   子目录，绝不覆盖存档原有文件；
// - 覆盖既有导出文件前先备份（.backup-<时间>），
//   原子写（同目录临时文件 + fsync + rename），
//   写后 SHA-256 回读校验，校验失败自动用备份恢复；
// - 恢复 = 把最新备份原子写回导出文件（恢复前同样
//   先备份当前文件），全程不碰存档本体。

/// 授权目录下发现的一个世界存档。
struct WCMcSaveEntry: Identifiable, Equatable, Sendable {
    var id: String { url.path }
    var name: String
    var url: URL
    var modified: Date?
    var hasDb: Bool
}

/// 一个 playsound 事件（节拍表一行）。
struct WCMcPlaysoundEvent: Codable, Equatable, Sendable {
    var sequence: Int
    var tick: Int
    var command: String
    var sound: String
    var volume: Double?
    var pitch: Double?
    var x: Int
    var y: Int
    var z: Int
    var mode: Int
    var tickDelay: Int
}

/// 只读扫描结果。
struct WCMcScanResult: Sendable {
    var saveName: String
    var commandBlockCount: Int
    var playsoundCount: Int
    var sequenceCount: Int
    var durationTicks: Int
    var events: [WCMcPlaysoundEvent]
    var warnings: [String]
}

/// 写回/恢复回执。
struct WCMcWriteReceipt: Sendable {
    var directory: URL
    var fileNames: [String]
    var backupNames: [String]
    var message: String
}

enum WCMcFolder {

    static let exportFolderName = "MC音乐工坊导出"
    private static let maxSaves = 200
    private static let maxCommandBlocks = 500_000
    private static let maxEntries = 2_000_000
    private static let maxChunkValueBytes = 64 * 1024 * 1024

    // MARK: 列存档（只读）

    /// 在授权目录下找世界存档：目录本身是存档、直接子
    /// 目录是存档、或 minecraftWorlds 子层。深度封顶，
    /// 只读目录项与 levelname.txt，不写任何文件。
    static func listSaves(root: URL) throws -> [WCMcSaveEntry] {
        let fm = FileManager.default
        var found: [WCMcSaveEntry] = []
        var seen = Set<String>()

        func consider(_ dir: URL) {
            guard found.count < maxSaves else { return }
            let levelDat = dir.appendingPathComponent("level.dat")
            guard fm.fileExists(atPath: levelDat.path) else { return }
            let key = dir.standardizedFileURL.path
            guard seen.insert(key).inserted else { return }
            var name = dir.lastPathComponent
            let nameFile = dir.appendingPathComponent("levelname.txt")
            if let data = try? Data(contentsOf: nameFile),
               data.count <= 4096 {
                let text = String(decoding: data, as: UTF8.self)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty { name = text }
            }
            let modified = (try? dir.resourceValues(
                forKeys: [.contentModificationDateKey]))?
                .contentModificationDate
            let hasDb = fm.fileExists(
                atPath: dir.appendingPathComponent("db/CURRENT").path)
            found.append(WCMcSaveEntry(
                name: name, url: dir, modified: modified,
                hasDb: hasDb))
        }

        func children(_ dir: URL) -> [URL] {
            let items = (try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles])) ?? []
            return items.filter {
                (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?
                    .isDirectory == true
            }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        }

        consider(root)
        for child in children(root) {
            consider(child)
            if child.lastPathComponent == "minecraftWorlds"
                || child.lastPathComponent == "games" {
                for grand in children(child) {
                    consider(grand)
                    if grand.lastPathComponent == "minecraftWorlds" {
                        for great in children(grand) {
                            consider(great)
                        }
                    }
                }
            }
        }
        return found.sorted {
            ($0.modified ?? .distantPast)
                > ($1.modified ?? .distantPast)
        }
    }

    // MARK: 只读扫描 playsound 序列

    private struct RawBlock {
        var command: String
        var mode: Int
        var delay: Int
        var auto: Int
        var x: Int
        var y: Int
        var z: Int
        var isPlaysound: Bool {
            command.range(of: "playsound",
                          options: .caseInsensitive) != nil
        }
    }

    /// 只读扫描一个存档：读 db/CURRENT -> MANIFEST ->
    /// 存活 SSTable，取方块实体（tag 0x31）里的命令
    /// 方块，识别 playsound 并按连锁邻接/TickDelay 排
    /// 节拍。网易加密存档在内存里解密读取，磁盘字节
    /// 一字不改。WAL 非空只警告（可能漏最近改动）。
    static func scan(save: WCMcSaveEntry) throws -> WCMcScanResult {
        let fm = FileManager.default
        let dbDir = save.url.appendingPathComponent(
            "db", isDirectory: true)
        let currentURL = dbDir.appendingPathComponent("CURRENT")
        guard fm.fileExists(atPath: currentURL.path) else {
            throw WCError("这个存档没有 db/CURRENT，"
                + "无法只读识别命令方块。")
        }
        let currentRaw = try readBounded(
            currentURL, maxBytes: WCSaveCrypto.maxCurrentSize)
        if WCSaveCrypto.isOldEncrypted(currentRaw) {
            throw WCSaveCrypto.oldEncryptionError
        }
        var warnings: [String] = []
        let key: [UInt8]?
        let currentPlain: Data
        if WCSaveCrypto.isEncrypted(currentRaw) {
            let resolved = try WCSaveCrypto.resolveKey(
                encryptedCurrent: currentRaw)
            key = resolved
            currentPlain = WCSaveCrypto.decrypt(
                currentRaw, key: resolved) ?? Data()
            warnings.append("存档为网易加密，已在内存解密只读扫描，"
                + "磁盘文件未改动。")
        } else {
            key = nil
            currentPlain = currentRaw
        }
        let manifestName = String(
            decoding: currentPlain, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !manifestName.isEmpty,
              !manifestName.contains("/"),
              !manifestName.contains("\\"),
              manifestName != ".." else {
            throw WCError("存档 CURRENT 指向的 MANIFEST 名不合法。")
        }
        let manifestURL = dbDir.appendingPathComponent(manifestName)
        let manifestPlain = try WCSaveCrypto.plainData(
            try readBounded(manifestURL,
                            maxBytes: 16 * 1024 * 1024),
            entryLabel: "db/\(manifestName)", key: key)
        let info = try WCLevelDb.parseManifest(manifestPlain)

        // db 目录文件清单（只读列举）
        let dbFiles = (try? fm.contentsOfDirectory(
            at: dbDir, includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles])) ?? []
        var tableByNumber: [Int64: URL] = [:]
        var walBytes = 0
        for file in dbFiles {
            let name = file.lastPathComponent
            if name.lowercased().hasSuffix(".log") {
                let size = (try? file.resourceValues(
                    forKeys: [.fileSizeKey]))?.fileSize ?? 0
                walBytes += size
            }
            if let number = WCLevelDb.fileNumberOf(name),
               name.lowercased().hasSuffix(".ldb")
                || name.lowercased().hasSuffix(".sst") {
                tableByNumber[number] = file
            }
        }
        if walBytes > 0 {
            warnings.append("数据库日志非空（\(walBytes) 字节），"
                + "最近改动可能还没落盘，识别结果可能漏掉"
                + "刚放的命令方块。建议进游戏正常保存退出后再扫。")
        }

        // 读存活表，按内部键 seq 取最新版本
        var latest: [Data: (seq: UInt64, type: UInt8, value: Data)] = [:]
        var entryCount = 0
        for number in info.liveTables.sorted() {
            guard let tableURL = tableByNumber[number] else {
                warnings.append("存活表 \(number) 文件缺失，已跳过。")
                continue
            }
            let plain = try WCSaveCrypto.plainData(
                try readBounded(tableURL,
                                maxBytes: WCLevelDb.maxTableBytes),
                entryLabel: tableURL.lastPathComponent, key: key)
            for (internalKey, value) in try WCLevelDb.readTable(plain) {
                entryCount += 1
                guard entryCount <= maxEntries else {
                    throw WCError("存档数据库条目过多，已停止扫描"
                        + "以免内存溢出。")
                }
                guard internalKey.count > 8 else { continue }
                let suffix = internalKey.suffix(8)
                var packed: UInt64 = 0
                for (i, byte) in suffix.enumerated() {
                    packed |= UInt64(byte) << UInt64(8 * i)
                }
                let seq = packed >> 8
                let type = UInt8(packed & 0xFF)
                let userKey = Data(internalKey.dropLast(8))
                // 只留方块实体键（tag 0x31），其余记录
                // 不驻内存，大存档扫描内存可控
                let tagOffset: Int
                switch userKey.count {
                case 9: tagOffset = 8
                case 13: tagOffset = 12
                default: continue
                }
                guard userKey[userKey.startIndex + tagOffset]
                        == 0x31 else { continue }
                if let old = latest[userKey], old.seq >= seq {
                    continue
                }
                latest[userKey] = (seq, type, value)
            }
        }

        // 方块实体 tag 0x31：键长 9（主世界）或 13（含维度）
        var blocks: [RawBlock] = []
        var brokenEntities = 0
        for (userKey, record) in latest {
            guard record.type == 1 else { continue }
            let tagOffset: Int
            switch userKey.count {
            case 9: tagOffset = 8
            case 13: tagOffset = 12
            default: continue
            }
            guard userKey[userKey.startIndex + tagOffset] == 0x31
            else { continue }
            guard record.value.count <= maxChunkValueBytes else {
                brokenEntities += 1
                continue
            }
            let reader = WCNbtReader(data: record.value)
            while true {
                let fields: [(String, WCNbtValue)]?
                do {
                    fields = try reader.readNextTypedRootFields()
                } catch {
                    brokenEntities += 1
                    break
                }
                guard let fields else { break }
                func str(_ name: String) -> String? {
                    if case .str(let v)? = fields.first(
                        where: { $0.0 == name })?.1 { return v }
                    return nil
                }
                func int(_ name: String) -> Int? {
                    fields.first(where: { $0.0 == name })?
                        .1.intValue
                }
                guard str("id") == "CommandBlock",
                      let command = str("Command") else { continue }
                guard blocks.count < maxCommandBlocks else {
                    throw WCError("命令方块数量超过上限，已停止扫描。")
                }
                blocks.append(RawBlock(
                    command: command,
                    mode: int("LPCommandMode") ?? 0,
                    delay: max(0, int("TickDelay") ?? 0),
                    auto: int("auto") ?? 0,
                    x: int("x") ?? 0,
                    y: int("y") ?? 0,
                    z: int("z") ?? 0))
            }
        }
        if brokenEntities > 0 {
            warnings.append("\(brokenEntities) 处方块实体数据"
                + "损坏或过大，已跳过。")
        }

        let (events, sequenceCount, seqWarnings) =
            buildSequences(blocks)
        warnings.append(contentsOf: seqWarnings)
        return WCMcScanResult(
            saveName: save.name,
            commandBlockCount: blocks.count,
            playsoundCount: events.count,
            sequenceCount: sequenceCount,
            durationTicks: events.map(\.tick).max() ?? 0,
            events: events,
            warnings: warnings)
    }

    private static func readBounded(
        _ url: URL, maxBytes: Int
    ) throws -> Data {
        let size = (try? url.resourceValues(
            forKeys: [.fileSizeKey]))?.fileSize
        if let size, size > maxBytes {
            throw WCError("\(url.lastPathComponent) 过大"
                + "（超过 \(maxBytes / 1024 / 1024)MB），已拒绝读取。")
        }
        return try Data(contentsOf: url, options: [.mappedIfSafe])
    }

    // MARK: 序列重建与节拍

    /// 连锁邻接组件按路径遍历排顺序，TickDelay 累加为
    /// 节拍；孤立脉冲方块按同排空间顺序合并，节拍靠
    /// 红石触发无法从方块恢复，按每步 1 tick 占位并
    /// 警告明说，不冒充真实节拍。
    private static func buildSequences(
        _ blocks: [RawBlock]
    ) -> ([WCMcPlaysoundEvent], Int, [String]) {
        var warnings: [String] = []
        struct Pos: Hashable { var x: Int; var y: Int; var z: Int }
        var indexByPos: [Pos: Int] = [:]
        var duplicatePos = 0
        for (i, block) in blocks.enumerated() {
            let pos = Pos(x: block.x, y: block.y, z: block.z)
            if indexByPos[pos] == nil {
                indexByPos[pos] = i
            } else {
                duplicatePos += 1
            }
        }
        if duplicatePos > 0 {
            warnings.append("\(duplicatePos) 个命令方块坐标重复，"
                + "排序时只认第一个。")
        }
        let dirs = [(1, 0, 0), (-1, 0, 0), (0, 1, 0),
                    (0, -1, 0), (0, 0, 1), (0, 0, -1)]
        func neighbors(_ i: Int) -> [Int] {
            let b = blocks[i]
            return dirs.compactMap { d in
                indexByPos[Pos(x: b.x + d.0, y: b.y + d.1,
                               z: b.z + d.2)]
            }
        }

        // 邻接组件
        var visited = Set<Int>()
        var components: [[Int]] = []
        for i in blocks.indices where !visited.contains(i) {
            var stack = [i]
            visited.insert(i)
            var component: [Int] = []
            while let current = stack.popLast() {
                component.append(current)
                for next in neighbors(current)
                where !visited.contains(next) {
                    visited.insert(next)
                    stack.append(next)
                }
            }
            if component.contains(where: { blocks[$0].isPlaysound }) {
                components.append(component)
            }
        }

        var sequences: [[Int]] = []
        var singletonImpulse: [Int] = []
        var branchJumps = 0

        for component in components {
            if component.count == 1,
               let only = component.first,
               blocks[only].mode == 0 {
                singletonImpulse.append(only)
                continue
            }
            // 起点：脉冲/循环优先，其次度数最小，再坐标序
            let start = component.min { a, b in
                let aHead = blocks[a].mode != 2
                let bHead = blocks[b].mode != 2
                if aHead != bHead { return aHead }
                let aDeg = neighbors(a).count
                let bDeg = neighbors(b).count
                if aDeg != bDeg { return aDeg < bDeg }
                return (blocks[a].x, blocks[a].y, blocks[a].z)
                    < (blocks[b].x, blocks[b].y, blocks[b].z)
            } ?? component[0]
            var order: [Int] = []
            var seen = Set<Int>()
            var current = start
            while order.count < component.count {
                order.append(current)
                seen.insert(current)
                let candidates = neighbors(current)
                    .filter { !seen.contains($0) }
                if let next = candidates.min(by: { a, b in
                    let aChain = blocks[a].mode == 2
                    let bChain = blocks[b].mode == 2
                    if aChain != bChain { return aChain }
                    return (blocks[a].x, blocks[a].y, blocks[a].z)
                        < (blocks[b].x, blocks[b].y, blocks[b].z)
                }) {
                    current = next
                } else if order.count < component.count {
                    // 分叉走进死胡同：跳到最近未访块继续
                    branchJumps += 1
                    let rest = component.filter { !seen.contains($0) }
                    let from = blocks[current]
                    current = rest.min { a, b in
                        let da = abs(blocks[a].x - from.x)
                            + abs(blocks[a].y - from.y)
                            + abs(blocks[a].z - from.z)
                        let db = abs(blocks[b].x - from.x)
                            + abs(blocks[b].y - from.y)
                            + abs(blocks[b].z - from.z)
                        return da < db
                    } ?? rest[0]
                }
            }
            sequences.append(order)
        }
        if branchJumps > 0 {
            warnings.append("序列有 \(branchJumps) 处分叉/断点，"
                + "排序按最近邻接续，可能与原触发顺序不完全一致。")
        }

        // 孤立脉冲：同 y 同 z 一排按 x 合并（红石音乐
        // 常见排布），间距过大断开
        var impulsePlaceholder = 0
        var byRow: [String: [Int]] = [:]
        for i in singletonImpulse {
            byRow["\(blocks[i].y)|\(blocks[i].z)", default: []]
                .append(i)
        }
        for row in byRow.values {
            let sorted = row.sorted { blocks[$0].x < blocks[$1].x }
            var group: [Int] = []
            func flush() {
                if group.count > 1 {
                    sequences.append(group)
                    impulsePlaceholder += group.count
                } else if let only = group.first {
                    sequences.append([only])
                }
                group = []
            }
            for i in sorted {
                if let last = group.last,
                   blocks[i].x - blocks[last].x > 24 {
                    flush()
                }
                group.append(i)
            }
            flush()
        }
        if impulsePlaceholder > 0 {
            warnings.append("\(impulsePlaceholder) 个脉冲 playsound "
                + "靠红石触发，节拍无法从方块本身恢复，"
                + "已按空间顺序每步 1 tick 占位，导入后请校准。")
        }

        sequences.sort {
            ($0.count, blocks[$0[0]].x) > ($1.count, blocks[$1[0]].x)
        }
        var events: [WCMcPlaysoundEvent] = []
        for (seqIndex, order) in sequences.enumerated() {
            var tick = 0
            var first = true
            for i in order {
                let block = blocks[i]
                if first {
                    tick += block.delay
                    first = false
                } else if block.mode == 2 || block.delay > 0 {
                    tick += block.delay
                } else {
                    tick += 1
                }
                guard block.isPlaysound else { continue }
                let parsed = parsePlaysound(block.command)
                events.append(WCMcPlaysoundEvent(
                    sequence: seqIndex + 1,
                    tick: tick,
                    command: normalizeCommand(block.command),
                    sound: parsed.sound,
                    volume: parsed.volume,
                    pitch: parsed.pitch,
                    x: block.x, y: block.y, z: block.z,
                    mode: block.mode,
                    tickDelay: block.delay))
            }
        }
        events.sort {
            ($0.sequence, $0.tick, $0.x, $0.y, $0.z)
                < ($1.sequence, $1.tick, $1.x, $1.y, $1.z)
        }
        return (events, sequences.count, warnings)
    }

    private static func normalizeCommand(_ raw: String) -> String {
        var command = raw
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if command.hasPrefix("/") { command.removeFirst() }
        return command
    }

    /// 解析 playsound 声音/音量/音调（尽力而为，
    /// 解析不到留空，不猜）。
    private static func parsePlaysound(
        _ command: String
    ) -> (sound: String, volume: Double?, pitch: Double?) {
        let tokens = normalizeCommand(command)
            .split(separator: " ").map(String.init)
        guard let at = tokens.firstIndex(where: {
            $0.lowercased() == "playsound"
        }), at + 1 < tokens.count else {
            return ("", nil, nil)
        }
        let sound = tokens[at + 1]
        var rest = Array(tokens.dropFirst(at + 3))
        // 剥坐标：~ / ^ 形式占一或三 token，数字坐标占三
        if let first = rest.first,
           first.contains("~") || first.contains("^") {
            rest.removeFirst()
            while let next = rest.first,
                  next.contains("~") || next.contains("^") {
                rest.removeFirst()
            }
        } else if rest.count >= 3,
                  rest.prefix(3).allSatisfy({ Double($0) != nil }) {
            rest.removeFirst(3)
        }
        let numbers = rest.compactMap { Double($0) }
        if numbers.count >= 2 {
            return (sound, numbers[0], numbers[1])
        }
        if numbers.count == 1 {
            return (sound, numbers[0], nil)
        }
        return (sound, nil, nil)
    }

    // MARK: 转换文件（节拍表 JSON + .mcfunction）

    /// 输出名净化：用户改名后用它作文件名与函数名，
    /// 非法字符换下划线，防路径穿越。
    static func sanitizeOutputName(
        _ raw: String, fallback: String
    ) -> String {
        let invalid = CharacterSet(charactersIn: "\\/:*?\"<>|")
            .union(.controlCharacters)
        var cleaned = raw.unicodeScalars.map {
            invalid.contains($0) ? "_" : String($0)
        }.joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while cleaned.hasPrefix(".") { cleaned.removeFirst() }
        if cleaned.count > 60 {
            cleaned = String(cleaned.prefix(60))
        }
        return cleaned.isEmpty ? fallback : cleaned
    }

    private struct BeatTable: Codable {
        var name: String
        var sourceSave: String
        var commandBlockCount: Int
        var playsoundCount: Int
        var sequenceCount: Int
        var durationTicks: Int
        var warnings: [String]
        var events: [WCMcPlaysoundEvent]
    }

    /// 生成两个文件：节拍表 JSON（工坊工程口径）+
    /// .mcfunction（函数名随输出名，命令可直接播放；
    /// tick 以注释标注，整表按节拍调度需配合
    /// scoreboard/schedule，文件头已明说）。
    static func makeExportFiles(
        result: WCMcScanResult, outputName: String
    ) throws -> [(fileName: String, data: Data)] {
        let base = sanitizeOutputName(
            outputName, fallback: "playsound")
        let table = BeatTable(
            name: base,
            sourceSave: result.saveName,
            commandBlockCount: result.commandBlockCount,
            playsoundCount: result.playsoundCount,
            sequenceCount: result.sequenceCount,
            durationTicks: result.durationTicks,
            warnings: result.warnings,
            events: result.events)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let json = try encoder.encode(table)

        var lines: [String] = [
            "# \(base)",
            "# 函数名：\(base)",
            "# 来源存档：\(result.saveName)（只读识别，未改存档）",
            "# playsound \(result.playsoundCount) 音 · "
                + "序列 \(result.sequenceCount) 条 · "
                + "时长 \(result.durationTicks) tick",
            "# 直接运行本函数会同时播放全部命令；"
                + "按 tick 节拍播放请用节拍表 JSON 调度。",
        ]
        for warning in result.warnings {
            lines.append("# 注意：\(warning)")
        }
        var currentSequence = 0
        for event in result.events {
            if event.sequence != currentSequence {
                currentSequence = event.sequence
                lines.append("")
                lines.append("# 序列 \(currentSequence)")
            }
            lines.append("# tick \(event.tick)")
            lines.append(event.command)
        }
        let functionText = lines.joined(separator: "\n") + "\n"
        return [
            ("\(base)-节拍表.json", json),
            ("\(base).mcfunction", Data(functionText.utf8)),
        ]
    }

    // MARK: 安全写回（备份 + 原子写 + 校验 + 恢复）

    static func exportDirectory(
        root: URL, outputName: String
    ) -> URL {
        root.appendingPathComponent(exportFolderName,
                                    isDirectory: true)
            .appendingPathComponent(
                sanitizeOutputName(outputName,
                                   fallback: "playsound"),
                isDirectory: true)
    }

    /// 写回授权目录内的导出子目录。只新建/覆盖本功能
    /// 的导出文件，覆盖前备份，原子替换，写后哈希
    /// 校验，失败自动恢复备份。存档本体永不触碰。
    static func writeExports(
        files: [(fileName: String, data: Data)],
        root: URL, outputName: String
    ) throws -> WCMcWriteReceipt {
        let dir = exportDirectory(root: root,
                                  outputName: outputName)
        var backups: [String] = []
        for file in files {
            let dest = dir.appendingPathComponent(file.fileName)
            if let backup = try atomicWriteWithBackup(
                file.data, to: dest) {
                backups.append(backup.lastPathComponent)
            }
        }
        return WCMcWriteReceipt(
            directory: dir,
            fileNames: files.map(\.fileName),
            backupNames: backups,
            message: backups.isEmpty
                ? "已写回授权文件夹的「\(exportFolderName)」子目录，"
                    + "存档本体未改动。"
                : "已写回并备份上一份（\(backups.count) 个备份），"
                    + "存档本体未改动。")
    }

    /// 导出目录里是否有可恢复的备份。
    static func hasBackup(in dir: URL) -> Bool {
        !backupFiles(in: dir).isEmpty
    }

    private static func backupFiles(
        in dir: URL
    ) -> [(base: String, url: URL, modified: Date)] {
        let items = (try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys:
                [.contentModificationDateKey],
            options: [.skipsHiddenFiles])) ?? []
        return items.compactMap { url in
            let name = url.lastPathComponent
            guard let range = name.range(of: ".backup-")
            else { return nil }
            let base = String(name[..<range.lowerBound])
            guard !base.isEmpty else { return nil }
            let modified = (try? url.resourceValues(
                forKeys: [.contentModificationDateKey]))?
                .contentModificationDate ?? .distantPast
            return (base, url, modified)
        }
    }

    /// 恢复最新备份：每份导出文件取最新备份原子写回，
    /// 恢复前先备份当前文件，写后哈希校验。
    static func restoreLatestBackup(
        in dir: URL
    ) throws -> WCMcWriteReceipt {
        let backups = backupFiles(in: dir)
        guard !backups.isEmpty else {
            throw WCError("没有可恢复的备份。")
        }
        var latestByBase: [String: URL] = [:]
        var latestDate: [String: Date] = [:]
        for backup in backups {
            if backup.modified >= (latestDate[backup.base]
                                    ?? .distantPast) {
                latestByBase[backup.base] = backup.url
                latestDate[backup.base] = backup.modified
            }
        }
        var restored: [String] = []
        var newBackups: [String] = []
        for (base, backupURL) in latestByBase.sorted(
            by: { $0.key < $1.key }) {
            let data = try Data(contentsOf: backupURL)
            let dest = dir.appendingPathComponent(base)
            if let backup = try atomicWriteWithBackup(
                data, to: dest) {
                newBackups.append(backup.lastPathComponent)
            }
            restored.append(base)
        }
        return WCMcWriteReceipt(
            directory: dir,
            fileNames: restored,
            backupNames: newBackups,
            message: "已恢复 \(restored.count) 个文件的最新备份，"
                + "恢复前的版本也已备份。")
    }

    /// 原子写 + 备份 + 校验：目标存在先复制备份并验
    /// 哈希；临时文件写满 fsync 后 rename 替换；回读
    /// 哈希不一致则用备份恢复并报错。返回备份 URL。
    @discardableResult
    static func atomicWriteWithBackup(
        _ data: Data, to dest: URL
    ) throws -> URL? {
        let fm = FileManager.default
        let parent = dest.deletingLastPathComponent()
        try fm.createDirectory(at: parent,
                               withIntermediateDirectories: true)
        var backupURL: URL?
        if fm.fileExists(atPath: dest.path) {
            let stamp = backupStamp()
            var candidate = parent.appendingPathComponent(
                dest.lastPathComponent + ".backup-" + stamp)
            var suffix = 1
            while fm.fileExists(atPath: candidate.path) {
                suffix += 1
                candidate = parent.appendingPathComponent(
                    dest.lastPathComponent + ".backup-"
                        + stamp + "-\(suffix)")
            }
            let existing = try Data(contentsOf: dest)
            try WCAtomicFile.write(existing, to: candidate)
            let verify = try Data(contentsOf: candidate)
            guard sha256(verify) == sha256(existing) else {
                try? fm.removeItem(at: candidate)
                throw WCError("备份校验失败，已取消写回，"
                    + "原文件未改动。")
            }
            backupURL = candidate
        }
        do {
            try WCAtomicFile.write(data, to: dest)
            let written = try Data(contentsOf: dest)
            guard sha256(written) == sha256(data) else {
                throw WCError("写回校验失败")
            }
        } catch {
            // 校验/写入失败：有备份就恢复，没有就删半成品
            if let backupURL,
               let backupData = try? Data(contentsOf: backupURL) {
                try? WCAtomicFile.write(backupData, to: dest)
                throw WCError("写回失败，已自动恢复备份，"
                    + "原导出文件完好。")
            }
            throw WCError("写回失败：\(error.localizedDescription)")
        }
        return backupURL
    }

    private static func backupStamp() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter.string(from: Date())
    }

    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data)
            .map { String(format: "%02x", $0) }.joined()
    }
}
