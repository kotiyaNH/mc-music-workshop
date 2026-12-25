import Foundation
import CryptoKit

// MARK: - MC 存档压缩包接入（只读扫描 + 状态统一）
//
// 安全口径（文件管理铁律）：
// - 存档只来自压缩包导入的沙盒解压副本（原包不动）；
//   文件夹入口已删（网易 MC 文件夹不暴露给「文件」）；
// - 默认只读：扫描存档只读 db 文件字节（加密存档自动
//   在内存解密），不写存档任何文件；加密状态在列表/
//   扫描结果按实况明示；
// - 唯一改存档副本的操作是用户确认后的加密回去/解密
//   统一（transformSaveEncryption）：只动 db 范围内
//   文件，整份备份+原子写+校验+失败回滚；
// - db 目录/文件为符号链接时拒绝变换，真实路径必须
//   仍在存档内，防改到目录外；
// - 覆盖既有文件前先备份（.backup-<时间>），原子写
//   （同目录临时文件 + fsync + rename），写后 SHA-256
//   回读校验，校验失败自动用备份恢复。

/// 存档进来时的加密状态（只读文件头判定，不改磁盘）。
enum WCMcSaveEncryptionState: String, Equatable, Sendable {
    /// db 范围内文件全为网易加密。
    case encrypted
    /// db 范围内文件全为解密明文。
    case plain
    /// 一部分加密、一部分明文（中断/手工处理过）。
    case mixed
    /// 旧版 AES 加密，无法处理。
    case oldEncrypted
    /// 没有 db/CURRENT。
    case noDatabase
    /// 读不到文件头，状态不明。
    case unreadable

    var label: String {
        switch self {
        case .encrypted: return "网易加密"
        case .plain: return "解密明文"
        case .mixed: return "加密/明文混合"
        case .oldEncrypted: return "旧版加密"
        case .noDatabase: return "无数据库"
        case .unreadable: return "状态不明"
        }
    }

    var icon: String {
        switch self {
        case .encrypted: return "lock.fill"
        case .plain: return "lock.open.fill"
        case .mixed: return "lock.rotation"
        case .oldEncrypted, .unreadable:
            return "exclamationmark.triangle.fill"
        case .noDatabase: return "archivebox"
        }
    }

    /// 进来时状态提醒（人话一句）。
    var incomingNote: String {
        switch self {
        case .encrypted:
            return "进来时是网易加密：已自动解密只读识别，"
                + "磁盘上仍保持加密、未改动。"
        case .plain:
            return "进来时是解密明文：直接只读识别，"
                + "磁盘未改动；需要时可一键加密回去。"
        case .mixed:
            return "进来时是加密/明文混合：能读的部分已识别，"
                + "建议一键统一加密或解密，操作前会自动备份。"
        case .oldEncrypted:
            return "进来时是旧版加密（AES），目前无法解密识别。"
        case .noDatabase:
            return "这个存档没有数据库，无法识别命令方块。"
        case .unreadable:
            return "存档加密状态读不出来，请重新导入压缩包。"
        }
    }

    /// 当前状态提醒（变换后标签用实况，不再写进来时）。
    var currentNote: String {
        switch self {
        case .encrypted:
            return "现在是网易加密：导出压缩包保持加密，"
                + "网易版可直接导入。"
        case .plain:
            return "现在是解密明文：导出压缩包保持明文，"
                + "国际版可直接打开；需要时可一键加密回去。"
        case .mixed:
            return "现在是加密/明文混合：建议一键统一加密"
                + "或解密，操作前会自动备份。"
        case .oldEncrypted:
            return "现在是旧版加密（AES），目前无法解密识别。"
        case .noDatabase:
            return "这个存档没有数据库，无法识别命令方块。"
        case .unreadable:
            return "存档加密状态读不出来，请重新导入压缩包。"
        }
    }
}

/// 导入容器内发现的一个世界存档。
struct WCMcSaveEntry: Identifiable, Equatable, Sendable {
    var id: String { url.path }
    var name: String
    var url: URL
    var modified: Date?
    var hasDb: Bool
    var encryptionState: WCMcSaveEncryptionState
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
    /// 存档进来时的加密状态（扫描不改磁盘状态）。
    var encryptionState: WCMcSaveEncryptionState
    var commandBlockCount: Int
    var playsoundCount: Int
    var sequenceCount: Int
    var durationTicks: Int
    var events: [WCMcPlaysoundEvent]
    var warnings: [String]
    /// 存档已有行为包函数名（冲突检查用）
    var existingFunctionNames: [String] = []
}

/// 加密状态变换回执。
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

    /// 在导入容器内找世界存档：目录本身是存档、直接子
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
            // 只读前 4KB：先整文件读入再查大小，
            // 异常大 levelname 会在列表阶段吃满内存。
            let nameData: Data? = {
                guard let handle = try? FileHandle(
                    forReadingFrom: nameFile) else { return nil }
                defer { try? handle.close() }
                return try? handle.read(upToCount: 4096)
            }()
            if let data = nameData {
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
                hasDb: hasDb,
                encryptionState: detectEncryptionState(saveURL: dir)))
        }

        func children(_ dir: URL) -> [URL] {
            let items = (try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [])) ?? []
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

    // MARK: 加密状态探测（只读文件头）

    private static func readHeader(_ url: URL) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: url)
        else { return nil }
        defer { try? handle.close() }
        return try? handle.read(upToCount: 4)
    }

    /// db 直接子层在加解密范围内的文件（CURRENT /
    /// MANIFEST-* / *.ldb / *.sst），按名排序。
    /// LOCK、*.log 等不在范围内，永不触碰。
    static func transformableDbFiles(
        dbDir: URL
    ) -> [URL] {
        let items = (try? FileManager.default.contentsOfDirectory(
            at: dbDir, includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles])) ?? []
        return items.filter { url in
            WCSaveCrypto.isTransformableDbFile(url.lastPathComponent)
                && ((try? url.resourceValues(
                    forKeys: [.isRegularFileKey]))?.isRegularFile
                    == true)
        }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// 判定存档进来时的加密状态：只读范围内文件头 4 字节，
    /// 不解密、不写盘。文件数封顶防异常目录拖死列表。
    static func detectEncryptionState(
        saveURL: URL
    ) -> WCMcSaveEncryptionState {
        let dbDir = saveURL.appendingPathComponent(
            "db", isDirectory: true)
        let current = dbDir.appendingPathComponent("CURRENT")
        guard FileManager.default.fileExists(atPath: current.path)
        else { return .noDatabase }
        let files = transformableDbFiles(dbDir: dbDir)
        guard !files.isEmpty, files.count <= 10_000 else {
            return .unreadable
        }
        // 只数活文件：CURRENT + 其指向的 MANIFEST +
        // MANIFEST 引用的存活表。孤儿旧表/旧 MANIFEST
        // 残留不参与判定（与注入按 CURRENT+存活表读
        // 同口径），否则解密干净的存档会被残留误报混合。
        let counted = liveDbFiles(dbDir: dbDir) ?? files
        var encrypted = 0
        var plain = 0
        for file in counted {
            let size = (try? file.resourceValues(
                forKeys: [.fileSizeKey]))?.fileSize ?? 0
            if size == 0 { continue }
            guard let header = readHeader(file) else {
                return .unreadable
            }
            if WCSaveCrypto.isOldEncrypted(header) {
                return .oldEncrypted
            }
            if WCSaveCrypto.isEncrypted(header) {
                encrypted += 1
            } else {
                plain += 1
            }
        }
        if encrypted > 0, plain > 0 { return .mixed }
        return encrypted > 0 ? .encrypted : .plain
    }

    /// 活文件清单：CURRENT + 指向的 MANIFEST + 存活表。
    /// 任一步读不出返回 nil，调用方回退全文件判定。
    private static func liveDbFiles(dbDir: URL) -> [URL]? {
        let fm = FileManager.default
        let currentURL = dbDir.appendingPathComponent("CURRENT")
        guard let currentRaw = try? readBounded(
            currentURL, maxBytes: WCSaveCrypto.maxCurrentSize),
              !WCSaveCrypto.isOldEncrypted(currentRaw)
        else { return nil }
        let key: [UInt8]?
        let currentPlain: Data
        if WCSaveCrypto.isEncrypted(currentRaw) {
            guard let resolved = try? WCSaveCrypto.resolveKey(
                encryptedCurrent: currentRaw) else { return nil }
            key = resolved
            currentPlain = WCSaveCrypto.decrypt(
                currentRaw, key: resolved) ?? Data()
        } else {
            key = nil
            currentPlain = currentRaw
        }
        let manifestName = String(
            decoding: currentPlain, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard WCSaveCrypto.isManifestName(manifestName)
        else { return nil }
        let manifestURL = dbDir.appendingPathComponent(manifestName)
        guard let manifestRaw = try? readBounded(
            manifestURL, maxBytes: 16 * 1024 * 1024),
              let manifestPlain = try? WCSaveCrypto.plainData(
                manifestRaw, entryLabel: manifestName, key: key,
                validate: {
                    (try? WCLevelDb.parseManifest($0)) != nil
                }),
              let info = try? WCLevelDb.parseManifest(manifestPlain)
        else { return nil }
        var live: [URL] = [currentURL, manifestURL]
        for number in info.liveTables.sorted() {
            let padded = String(
                format: "%06lld",
                locale: Locale(identifier: "en_US_POSIX"), number)
            for ext in ["ldb", "sst"] {
                let url = dbDir.appendingPathComponent(
                    "\(padded).\(ext)")
                if fm.fileExists(atPath: url.path) {
                    live.append(url)
                    break
                }
            }
        }
        return live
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
            // 必须是独立命令词：title/say 里出现
            // "playsound" 字样不算发声事件，否则
            // 节拍表会混进假音、函数文件多播假命令。
            command.split(whereSeparator: {
                $0 == " " || $0 == "\t"
            }).contains {
                $0.lowercased() == "playsound"
                    || $0.lowercased() == "/playsound"
            }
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
        // db 为符号链接时真实路径可能在存档外，拒绝跟随。
        if (try? dbDir.resourceValues(
                forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink
            == true {
            throw WCError("存档 db 是符号链接，已拒绝识别。")
        }
        let currentRaw = try readBounded(
            currentURL, maxBytes: WCSaveCrypto.maxCurrentSize)
        if WCSaveCrypto.isOldEncrypted(currentRaw) {
            throw WCSaveCrypto.oldEncryptionError
        }
        let incomingState = detectEncryptionState(saveURL: save.url)
        var warnings: [String] = [incomingState.incomingNote]
        let key: [UInt8]?
        let currentPlain: Data
        if WCSaveCrypto.isEncrypted(currentRaw) {
            let resolved = try WCSaveCrypto.resolveKey(
                encryptedCurrent: currentRaw)
            key = resolved
            currentPlain = WCSaveCrypto.decrypt(
                currentRaw, key: resolved) ?? Data()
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
            entryLabel: "db/\(manifestName)", key: key,
            validate: {
                (try? WCLevelDb.parseManifest($0)) != nil
            })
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
                walBytes = min(walBytes + min(size, 1 << 40),
                               1 << 40)
            }
            if let number = WCLevelDb.fileNumberOf(name),
               name.lowercased().hasSuffix(".ldb")
                || name.lowercased().hasSuffix(".sst") {
                // 同号 .ldb/.sst 并存时固定取 .ldb，
                // 与注入/活文件判定同口径，不靠目录
                // 列举顺序随机选表。
                if tableByNumber[number] == nil
                    || name.lowercased().hasSuffix(".ldb") {
                    tableByNumber[number] = file
                }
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
        // 驻内存方块实体总量封顶：条目数上限挡不住
        // 单值几十 MB 的存档把内存吃满。
        var retainedBytes = 0
        let maxRetainedBytes = 256 * 1024 * 1024
        for number in info.liveTables.sorted() {
            guard let tableURL = tableByNumber[number] else {
                warnings.append("存活表 \(number) 文件缺失，已跳过。")
                continue
            }
            let plain = try WCSaveCrypto.plainData(
                try readBounded(tableURL,
                                maxBytes: WCLevelDb.maxTableBytes),
                entryLabel: tableURL.lastPathComponent, key: key,
                validate: WCSaveCrypto.isLevelDbTablePlain)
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
                if let old = latest[userKey] {
                    if old.seq >= seq { continue }
                    retainedBytes -= old.value.count
                }
                retainedBytes += value.count
                guard retainedBytes <= maxRetainedBytes else {
                    throw WCError("存档方块实体数据量过大，"
                        + "已停止扫描以免内存溢出。")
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
                    // TickDelay 钳制：异常大值累加会溢出
                    // tick 计数，正常延迟远小于此上限。
                    delay: min(max(0, int("TickDelay") ?? 0),
                               1_000_000),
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

        // 扫存档已有函数名，输出名冲突当场可查
        var existingFunctions: [String] = []
        let packsDir = save.url.appendingPathComponent(
            "behavior_packs", isDirectory: true)
        if let packs = try? FileManager.default
            .contentsOfDirectory(at: packsDir,
                includingPropertiesForKeys: nil) {
            for pack in packs {
                let fnDir = pack.appendingPathComponent(
                    "functions", isDirectory: true)
                if let fns = try? FileManager.default
                    .contentsOfDirectory(at: fnDir,
                        includingPropertiesForKeys: nil) {
                    existingFunctions += fns
                        .filter { $0.pathExtension
                            == "mcfunction" }
                        .map { $0.deletingPathExtension()
                            .lastPathComponent }
                }
            }
        }
        let (events, sequenceCount, seqWarnings) =
            buildSequences(blocks)
        warnings.append(contentsOf: seqWarnings)
        return WCMcScanResult(
            saveName: save.name,
            encryptionState: incomingState,
            commandBlockCount: blocks.count,
            playsoundCount: events.count,
            sequenceCount: sequenceCount,
            durationTicks: events.map(\.tick).max() ?? 0,
            events: events,
            warnings: warnings,
            existingFunctionNames: existingFunctions)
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
                        func dist(_ i: Int) -> Int64 {
                            abs(Int64(blocks[i].x) - Int64(from.x))
                                + abs(Int64(blocks[i].y)
                                      - Int64(from.y))
                                + abs(Int64(blocks[i].z)
                                      - Int64(from.z))
                        }
                        let da = dist(a)
                        let db = dist(b)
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
                // tick 饱和累加：delay 已钳制仍防长链溢出。
                let step = first || block.mode == 2
                    || block.delay > 0 ? block.delay : 1
                first = false
                tick = min(tick + step, Int.max / 2)
                guard block.isPlaysound else { continue }
                let parsed = parsePlaysound(block.command)
                var eventTick = tick
                if let r = block.command.range(
                    of: "scores={[^}]*=([0-9]+)",
                    options: .regularExpression) {
                    let part = String(
                        block.command[r])
                    if let eq = part.lastIndex(of: "="),
                       let v = Int(part[
                           part.index(after: eq)...]) {
                        eventTick = v
                    }
                }
                events.append(WCMcPlaysoundEvent(
                    sequence: seqIndex + 1,
                    tick: eventTick,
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
            .split(whereSeparator: {
                $0 == " " || $0 == "\t"
            }).map(String.init)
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

    /// 输出名净化 = 游戏函数名净化：基岩/网易版
    /// 函数名只认小写字母、数字、下划线、连字符，
    /// 中文/大写/点号文件名游戏直接报「没有找到
    /// 函数」。旧版只换路径非法字符，自动名=存档名
    /// （常为中文）原样进函数名，真机必失败且自检
    /// 查不出。现严格净化：小写化、非法字符换
    /// 下划线、全被换掉（纯中文名）时用 fallback
    /// 加原名短哈希防多首撞名。
    static func sanitizeOutputName(
        _ raw: String, fallback: String
    ) -> String {
        var cleaned = ""
        for scalar in raw.lowercased().unicodeScalars {
            let v = scalar.value
            if (97...122).contains(v)
                || (48...57).contains(v)
                || v == 95 || v == 45 {
                cleaned.unicodeScalars.append(scalar)
            } else {
                cleaned.append("_")
            }
        }
        while cleaned.contains("__") {
            cleaned = cleaned.replacingOccurrences(
                of: "__", with: "_")
        }
        cleaned = cleaned.trimmingCharacters(
            in: CharacterSet(charactersIn: "_-"))
        if cleaned.count > 48 {
            cleaned = String(cleaned.prefix(48))
                .trimmingCharacters(
                    in: CharacterSet(charactersIn: "_-"))
        }
        // 纯数字/数字开头或全空：函数名不可靠，
        // 退 fallback + 原名哈希（同名同哈希，
        // 不同中文名不撞）。
        let hasLetter = cleaned.unicodeScalars.contains {
            (97...122).contains($0.value)
        }
        if !hasLetter {
            // 纯数字名保留原样加 m_ 前缀（如 1→m_1），
            // 不变哈希；全空/纯中文才退 fallback+哈希
            if !cleaned.isEmpty {
                return "m_" + cleaned
            }
            return fallback + "_" + shortHash(raw)
        }
        if let first = cleaned.unicodeScalars.first,
           (48...57).contains(first.value) {
            cleaned = "m_" + cleaned
        }
        return cleaned
    }

    /// 原名短哈希（FNV-1a 32 位，6 位十六进制）：
    /// 中文名退 fallback 时区分不同曲目、计分板
    /// 目标名与包 UUID 派生共用。
    static func shortHash(_ text: String) -> String {
        var hash: UInt32 = 0x811c_9dc5
        for byte in text.utf8 {
            hash ^= UInt32(byte)
            hash = hash &* 0x0100_0193
        }
        return String(format: "%06x", hash & 0xFF_FFFF)
    }

    /// 由种子派生稳定 UUID（同名同包，重复导入
    /// 覆盖同一行为包，不堆一堆同名包）。
    static func stableUUID(seed: String) -> String {
        var bytes: [UInt8] = []
        var state: UInt32 = 0x811c_9dc5
        for i in 0..<16 {
            for byte in seed.utf8 {
                state ^= UInt32(byte) &+ UInt32(i)
                state = state &* 0x0100_0193
                state ^= state >> 13
            }
            bytes.append(UInt8(truncatingIfNeeded: state >> 8))
        }
        bytes[6] = (bytes[6] & 0x0F) | 0x40
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        let hex = bytes.map { String(format: "%02x", $0) }
        return hex[0..<4].joined() + "-"
            + hex[4..<6].joined() + "-"
            + hex[6..<8].joined() + "-"
            + hex[8..<10].joined() + "-"
            + hex[10..<16].joined()
    }

    private struct BeatTable: Codable {
        var name: String
        var sourceSave: String
        var incomingEncryptionState: String
        var commandBlockCount: Int
        var playsoundCount: Int
        var sequenceCount: Int
        var durationTicks: Int
        var warnings: [String]
        var events: [WCMcPlaysoundEvent]
    }

    /// 生成可直接进游戏播放的行为包 + 节拍表：
    /// - <base>.mcpack：行为包（manifest +
    ///   functions/<base>.mcfunction 启动 +
    ///   <base>_tick 每 tick 调度 + <base>_stop
    ///   停止 + tick.json）。导入游戏、在世界
    ///   行为包里启用后输入 /function <base>
    ///   即按节拍播放。旧版只给裸 .mcfunction，
    ///   游戏只加载已启用行为包 functions/ 里的
    ///   函数，裸文件放哪都报「没有找到函数」；
    ///   且全部命令同 tick 执行根本不是音乐。
    /// - <base>-节拍表.json：工坊工程口径。
    /// - <base>.mcfunction：启动函数副本（手动
    ///   放进已有行为包时用，须同放 _tick/_stop
    ///   并在 tick.json 注册，包内已齐）。

    /// 分桶调度：每 20 tick 一桶子函数，tick 函数
    /// 只 dispatch 当前桶。大曲若全表扫描，每 tick
    /// 要跑几万条 execute 判断，游戏必卡/截断。
    static func bucketedTickEntries(
        base: String, objective: String,
        events: [(tick: Int, command: String)],
        duration: Int, displayName: String? = nil
    ) -> [(name: String, text: String)] {
        let bucketSize = 20
        var buckets: [Int: [String]] = [:]
        for event in events {
            buckets[event.tick / bucketSize, default: []]
                .append("execute @a[scores={\(objective)="
                    + "\(event.tick)}] ~ ~ ~ "
                    + event.command)
        }
        var tickLines: [String] = [
            "# \(base) 每 tick 调度（tick.json 注册，勿手动运行）",
            "scoreboard players add "
                + "@a[scores={\(objective)p=1}] "
                + "\(objective) 1",
        ]
        for bucket in buckets.keys.sorted() {
            let lo = bucket * bucketSize
            let hi = lo + bucketSize - 1
            tickLines.append(
                "execute @a[scores={\(objective)p=1,"
                + "\(objective)=\(lo)..\(hi)}] ~ ~ ~ "
                + "function \(base)_b\(bucket)")
            let pct = duration > 0
                ? min(100, lo * 100 / duration) : 100
            let title = (displayName ?? base)
                .replacingOccurrences(of: "\"", with: "")
            func mmss(_ ticks: Int) -> String {
                let sec = max(0, ticks) / 20
                return String(format: "%d:%02d",
                              sec / 60, sec % 60)
            }
            let filled = pct / 5
            let bar = String(repeating: "█", count: filled)
                + String(repeating: "░",
                         count: 20 - filled)
            tickLines.append(
                "execute @a[scores={\(objective)p=1,"
                + "\(objective)=\(lo)}] ~ ~ ~ titleraw "
                + "@a actionbar {\"rawtext\":[{\"text\":"
                + "\"♪ \(title)\\n\(bar) \(pct)% "
                + "剩余 \(mmss(duration - lo)) / "
                + "共 \(mmss(duration))\"}]}")
        }
        tickLines.append(
            "scoreboard players set "
            + "@a[scores={\(objective)="
            + "\(duration + 1)..}] \(objective)p 0")
        var entries: [(name: String, text: String)] = [(
            "functions/\(base)_tick.mcfunction",
            tickLines.joined(separator: "\n") + "\n")]
        for bucket in buckets.keys.sorted() {
            entries.append((
                "functions/\(base)_b\(bucket).mcfunction",
                (buckets[bucket] ?? [])
                    .joined(separator: "\n") + "\n"))
        }
        return entries
    }

    static func makeExportFiles(
        result: WCMcScanResult, outputName: String,
        displayName: String? = nil
    ) throws -> [(fileName: String, data: Data)] {
        let base = sanitizeOutputName(
            outputName, fallback: "playsound")
        let table = BeatTable(
            name: base,
            sourceSave: result.saveName,
            incomingEncryptionState:
                result.encryptionState.label,
            commandBlockCount: result.commandBlockCount,
            playsoundCount: result.playsoundCount,
            sequenceCount: result.sequenceCount,
            durationTicks: result.durationTicks,
            warnings: result.warnings,
            events: result.events)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let json = try encoder.encode(table)

        func commentSafe(_ text: String) -> String {
            text.replacingOccurrences(of: "\n", with: " ")
                .replacingOccurrences(of: "\r", with: " ")
        }
        // 计分板目标名 ≤16 字符：mcw_ + 哈希 6 位。
        let objective = "mcw_" + shortHash(base)
        let startText = [
            "# \(commentSafe(base)) 启动：/function \(base)",
            "# 来源存档：\(commentSafe(result.saveName))"
                + "（只读识别，未改存档）",
            "# playsound \(result.playsoundCount) 音 · "
                + "时长 \(result.durationTicks) tick · "
                + "停止：/function \(base)_stop",
            "gamerule maxcommandchainlength 1000000",
            "scoreboard objectives add \(objective) dummy",
            "scoreboard objectives add \(objective)p dummy",
            "scoreboard players set @a \(objective) -1",
            "scoreboard players set @a \(objective)p 1",
            "tellraw @a {\"rawtext\":[{\"text\":"
                + "\"开始播放，停止：/function "
                + "\(base)_stop\"}]}",
        ].joined(separator: "\n") + "\n"
        let stopText = [
            "# \(commentSafe(base)) 停止",
            "scoreboard players set @a \(objective)p 0",
            "stopsound @a",
        ].joined(separator: "\n") + "\n"
        // 相同序列只留一份（备份副本去重），
        // 不同序列全保留：只播最大一条会丢歌。
        let bySeq = Dictionary(grouping: result.events,
                               by: \.sequence)
        var seqSeen = Set<String>()
        var mainSeq: [WCMcPlaysoundEvent] = []
        for seq in bySeq.values.sorted(
            by: { $0.count > $1.count }) {
            let sig = seq.map {
                "\($0.tick)|\($0.command)"
            }.joined(separator: ";")
            guard seqSeen.insert(sig).inserted
            else { continue }
            mainSeq.append(contentsOf: seq)
        }
        var bucketEvents: [(tick: Int, command: String)] = []
        for event in mainSeq {
            var command = commentSafe(event.command)
                .trimmingCharacters(in: .whitespaces)
            if command.hasPrefix("/") {
                command = String(command.dropFirst())
            }
            guard !command.isEmpty else { continue }
            let parsed = parsePlaysound(command)
            if !parsed.sound.isEmpty {
                let vol = min(max(parsed.volume ?? 1, 0), 1) * 0.6
                let pitch = min(max(parsed.pitch ?? 1, 0.01), 256)
                command = "execute @a ~ ~ ~ playsound "
                    + "\(parsed.sound) @s ~ ~ ~ "
                    + "\(vol) \(pitch) \(vol)"
            }
            bucketEvents.append((event.tick * 4, command))
        }
        // 同 tick 去重+限流：脉冲推断会把大量音挤在
        // 同一 tick，全放爆音震脑；同命令只留一条，
        // 每 tick 最多 24 条。
        // 摊开不删音：同 tick 超过 24 的顺延到
        // 后续 tick，音数守恒、时长随之拉长。
        bucketEvents.sort { $0.tick < $1.tick }
        var perTick: [Int: Int] = [:]
        bucketEvents = bucketEvents.map { e in
            var t = e.tick
            while perTick[t, default: 0] >= 24 { t += 1 }
            perTick[t, default: 0] += 1
            return (tick: t, command: e.command)
        }
        let tickEntries = bucketedTickEntries(
            base: base, objective: objective,
            events: bucketEvents,
            duration: bucketEvents.map(\.tick).max() ?? 0,
            displayName: displayName ?? result.saveName)
        let tickJSON = "{\"values\":[\"\(base)_tick\"]}\n"
        let manifest: [String: Any] = [
            "format_version": 2,
            "header": [
                "name": "MC音乐工坊 · \(base)",
                "description": "函数播放：/function \(base)"
                    + "（\(result.playsoundCount) 音）",
                "uuid": stableUUID(seed: "header:" + base),
                "version": [1, 0, 0],
                "min_engine_version": [1, 16, 0],
            ],
            "modules": [[
                "type": "data",
                "uuid": stableUUID(seed: "module:" + base),
                "version": [1, 0, 0],
            ]],
        ]
        let manifestData = try JSONSerialization.data(
            withJSONObject: manifest,
            options: [.prettyPrinted, .sortedKeys])
        let pack = try WCZip.write(entries: [
            WCZip.Entry(name: "manifest.json",
                        data: manifestData),
            WCZip.Entry(
                name: "functions/\(base).mcfunction",
                data: Data(startText.utf8)),
        ] + tickEntries.map {
            WCZip.Entry(name: $0.name,
                        data: Data($0.text.utf8))
        } + [
            WCZip.Entry(
                name: "functions/\(base)_stop.mcfunction",
                data: Data(stopText.utf8)),
            WCZip.Entry(name: "functions/tick.json",
                        data: Data(tickJSON.utf8)),
        ])
        return [
            ("\(base).mcpack", pack),
            ("\(base)-节拍表.json", json),
            ("\(base).mcfunction", Data(startText.utf8)),
        ]
    }

    // MARK: 存档加密/解密回去（备份 + 原子写 + 校验 + 回滚）
    //
    // 这是唯一会改存档本体的操作，用户在 UI 明确确认后
    // 才调用：只动 db 直接子层范围内文件（CURRENT /
    // MANIFEST-* / *.ldb / *.sst），LOCK、*.log、level.dat
    // 与目录结构永不触碰。改前整份备份到容器导出
    // 子目录，逐文件原子替换+哈希校验，任一步失败把已改
    // 文件全部回滚到备份。顺序防中断：加密先写 CURRENT
    // （状态先变加密、明文表仍可读），解密最后写 CURRENT
    // （状态保持加密、明文表仍可读），中途断电也是可读
    // 的混合状态，可一键统一。

    /// 把存档 db 统一到目标加密状态（加密回去/解密）。
    /// 进来时已是目标状态则不写任何文件直接回执。
    static func transformSaveEncryption(
        save: WCMcSaveEntry, root: URL,
        to target: WCSaveEncryption
    ) throws -> WCMcWriteReceipt {
        let fm = FileManager.default
        // 存档必须在导入容器内（解析符号链接后判定），
        // 防容器外的路径被误改。
        let rootPath = root.resolvingSymlinksInPath()
            .standardizedFileURL.path
        let savePath = save.url.resolvingSymlinksInPath()
            .standardizedFileURL.path
        guard savePath == rootPath
                || savePath.hasPrefix(rootPath + "/") else {
            throw WCError("存档不在导入容器内，已拒绝改动。")
        }
        let incoming = detectEncryptionState(saveURL: save.url)
        switch incoming {
        case .oldEncrypted:
            throw WCSaveCrypto.oldEncryptionError
        case .noDatabase:
            throw WCError("这个存档没有数据库，无法加密/解密。")
        case .unreadable:
            throw WCError("存档加密状态读不出来，已拒绝改动，"
                + "请刷新后重试。")
        case .encrypted, .plain, .mixed:
            break
        }
        let targetState: WCMcSaveEncryptionState =
            target == .encrypted ? .encrypted : .plain
        let dbDir = save.url.appendingPathComponent(
            "db", isDirectory: true)
        if incoming == targetState {
            // incoming 只看活文件：孤儿旧表/旧
            // MANIFEST 状态相反时不能报「已是目标」
            // 就收工——导出打包会把孤儿原样带出，
            // 包里仍是混合状态。全部范围内文件
            // 都对齐才免写，否则往下统一变换。
            let allAligned = transformableDbFiles(dbDir: dbDir)
                .allSatisfy { file in
                    let size = (try? file.resourceValues(
                        forKeys: [.fileSizeKey]))?.fileSize ?? 0
                    if size == 0 { return true }
                    guard let header = readHeader(file)
                    else { return false }
                    return WCSaveCrypto.isEncrypted(header)
                        == (target == .encrypted)
                }
            if allAligned {
                return WCMcWriteReceipt(
                    directory: save.url, fileNames: [],
                    backupNames: [],
                    message: "存档现在就是\(incoming.label)，"
                        + "已是目标状态，未改动任何文件。")
            }
        }

        let currentURL = dbDir.appendingPathComponent("CURRENT")
        let currentRaw = try readBounded(
            currentURL, maxBytes: WCSaveCrypto.maxCurrentSize)
        let key: [UInt8]
        if WCSaveCrypto.isEncrypted(currentRaw) {
            key = try WCSaveCrypto.resolveKey(
                encryptedCurrent: currentRaw)
        } else if transformableDbFiles(dbDir: dbDir)
            .contains(where: { file in
                readHeader(file).map(
                    WCSaveCrypto.isEncrypted) == true
            }) {
            // CURRENT 明文但有文件已加密（含活文件
            // 明文、孤儿加密）：先用默认密钥
            // 试解一个已加密文件并校验（MANIFEST 可解析
            // 或表尾魔数），验过才统一，验不过拒绝乱改。
            let probe = transformableDbFiles(dbDir: dbDir)
                .first { file in
                    guard let header = readHeader(file)
                    else { return false }
                    return WCSaveCrypto.isEncrypted(header)
                }
            var verified = false
            if let probe,
               let raw = try? readBounded(
                   probe, maxBytes: WCLevelDb.maxTableBytes),
               let trial = WCSaveCrypto.decrypt(
                   raw, key: WCSaveCrypto.defaultKey) {
                verified = WCSaveCrypto.isManifestName(
                    probe.lastPathComponent)
                    ? (try? WCLevelDb.parseManifest(trial)) != nil
                    : WCSaveCrypto.isLevelDbTablePlain(trial)
            }
            guard verified else {
                throw WCError("存档加密状态不一致：db/CURRENT "
                    + "是明文但部分数据库文件已加密，且默认"
                    + "密钥试解未通过校验，无法可靠统一，"
                    + "请先用解密工具处理后再试。")
            }
            key = WCSaveCrypto.defaultKey
        } else {
            key = WCSaveCrypto.defaultKey
        }

        // WAL 非空只警告不拒绝（kotiya 拍板）：真实网易
        // 存档 .log 常非空，一票否决等于功能恒不可用；
        // .log 本身不在变换范围、原样保留，警告提醒
        // 最近改动可能未落盘、与表状态可能对不上。
        let walBytes = ((try? fm.contentsOfDirectory(
            at: dbDir, includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles])) ?? [])
            .filter {
                $0.lastPathComponent.lowercased()
                    .hasSuffix(".log")
            }
            .reduce(0) {
                min($0 + min((try? $1.resourceValues(
                    forKeys: [.fileSizeKey]))?.fileSize ?? 0,
                    1 << 40), 1 << 40)
            }
        let walWarning = walBytes > 0
            ? "注意：数据库日志非空（\(walBytes) 字节），"
                + "最近改动可能未落盘，日志原样保留未变换；"
                + "若进游戏异常，请先在游戏里正常保存退出"
                + "后重新导出存档再试。"
            : nil
        // db 目录为符号链接时真实路径在存档外，变换会
        // 改到目录外文件，拒绝；逐文件真实父目录也验。
        if (try? dbDir.resourceValues(
                forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink
            == true {
            throw WCError("存档 db 是符号链接，已拒绝改动。")
        }
        let resolvedDbPath = dbDir.resolvingSymlinksInPath()
            .standardizedFileURL.path
        guard resolvedDbPath == savePath + "/db" else {
            throw WCError("存档 db 真实路径不在存档内，"
                + "已拒绝改动。")
        }
        var files = transformableDbFiles(dbDir: dbDir)
        guard !files.isEmpty, files.count <= 10_000 else {
            throw WCError("数据库文件数量异常，已拒绝改动。")
        }
        // 预检：文件头/大小全过才动手，旧魔数直接拦。
        for file in files {
            if (try? file.resourceValues(
                    forKeys: [.isSymbolicLinkKey]))?
                .isSymbolicLink == true
                || file.resolvingSymlinksInPath()
                    .standardizedFileURL
                    .deletingLastPathComponent().path
                    != resolvedDbPath {
                throw WCError("\(file.lastPathComponent) "
                    + "是符号链接或指向存档外，已拒绝改动。")
            }
            guard let header = readHeader(file) else {
                throw WCError("\(file.lastPathComponent) 读不出来，"
                    + "已拒绝改动。")
            }
            if WCSaveCrypto.isOldEncrypted(header) {
                throw WCSaveCrypto.oldEncryptionError
            }
            let size = (try? file.resourceValues(
                forKeys: [.fileSizeKey]))?.fileSize ?? 0
            let cap = file.lastPathComponent == "CURRENT"
                ? WCSaveCrypto.maxCurrentSize
                : WCLevelDb.maxTableBytes
            guard size <= cap else {
                throw WCError("\(file.lastPathComponent) 过大，"
                    + "已拒绝改动。")
            }
        }
        // 顺序：加密 CURRENT 先行，解密 CURRENT 最后。
        files.sort { a, b in
            let aCurrent = a.lastPathComponent == "CURRENT"
            let bCurrent = b.lastPathComponent == "CURRENT"
            if aCurrent != bCurrent {
                return target == .encrypted ? aCurrent : bCurrent
            }
            return a.lastPathComponent < b.lastPathComponent
        }

        // 整份备份到导出子目录（不进存档目录内部）。
        let backupDir = exportDirectory(
            root: root, outputName: save.name)
            .appendingPathComponent(
                // 秒级时间戳同秒连做两次变换会撞同一
                // 备份目录、后一份覆盖前一份备份。
                "存档加密备份-\(backupStamp())-"
                    + String(UUID().uuidString.prefix(8)),
                isDirectory: true)
        try fm.createDirectory(at: backupDir,
                               withIntermediateDirectories: true)
        var originals: [(file: URL, backup: URL, hash: String)] = []
        for file in files {
            let data = try Data(contentsOf: file)
            let backup = backupDir.appendingPathComponent(
                file.lastPathComponent)
            try WCAtomicFile.write(data, to: backup)
            let verify = try Data(contentsOf: backup)
            guard sha256(verify) == sha256(data) else {
                throw WCError("备份 \(file.lastPathComponent) "
                    + "校验失败，已取消，存档未改动。")
            }
            originals.append((file, backup, sha256(data)))
        }

        var changed: [String] = []
        do {
            for entry in originals {
                let data = try Data(contentsOf: entry.file)
                let transformed = try WCSaveCrypto.transform(
                    data,
                    entryName: "db/\(entry.file.lastPathComponent)",
                    dbPrefix: "db/", to: target, key: key)
                guard transformed != data else { continue }
                try WCAtomicFile.write(transformed, to: entry.file)
                let written = try Data(contentsOf: entry.file)
                guard sha256(written) == sha256(transformed) else {
                    throw WCError("\(entry.file.lastPathComponent) "
                        + "写后校验失败")
                }
                changed.append(entry.file.lastPathComponent)
            }
            let after = detectEncryptionState(saveURL: save.url)
            guard after == targetState else {
                throw WCError("变换后状态为\(after.label)，"
                    + "与目标不一致")
            }
        } catch {
            // 回滚全部文件到备份（逐个原子写+校验）。
            var rollbackFailed: [String] = []
            for entry in originals {
                guard let backupData = try? Data(
                    contentsOf: entry.backup) else {
                    rollbackFailed.append(entry.file.lastPathComponent)
                    continue
                }
                do {
                    try WCAtomicFile.write(backupData, to: entry.file)
                    let restored = try Data(contentsOf: entry.file)
                    if sha256(restored) != entry.hash {
                        rollbackFailed.append(
                            entry.file.lastPathComponent)
                    }
                } catch {
                    rollbackFailed.append(entry.file.lastPathComponent)
                }
            }
            if rollbackFailed.isEmpty {
                throw WCError("加密状态变换失败，已全部回滚到"
                    + "进来时状态（\(incoming.label)），存档完好。"
                    + "原因：\(error.localizedDescription)")
            }
            throw WCError("变换失败且 \(rollbackFailed.count) 个文件"
                + "回滚未完成，请勿进游戏，用备份恢复："
                + backupDir.path)
        }

        return WCMcWriteReceipt(
            directory: backupDir,
            fileNames: changed,
            backupNames: [backupDir.lastPathComponent],
            message: "变换前是\(incoming.label)，已"
                + (target == .encrypted ? "加密回去" : "解密")
                + "：改了 \(changed.count) 个数据库文件，"
                + "现在是\(targetState.label)。"
                + "原文件整份备份在导出子目录，"
                + "LOCK/.log/level.dat 未触碰。"
                + (walWarning.map { " " + $0 } ?? ""))
    }

    // MARK: 导出目录与原子写（备份 + 校验）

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
                throw WCError("备份校验失败，已取消写入，"
                    + "原文件未改动。")
            }
            backupURL = candidate
        }
        do {
            try WCAtomicFile.write(data, to: dest)
            let written = try Data(contentsOf: dest)
            guard sha256(written) == sha256(data) else {
                throw WCError("写入校验失败")
            }
        } catch {
            // 校验/写入失败：有备份就恢复，没有就删半成品
            if let backupURL,
               let backupData = try? Data(contentsOf: backupURL) {
                try? WCAtomicFile.write(backupData, to: dest)
                throw WCError("写入失败，已自动恢复备份，"
                    + "原导出文件完好。")
            }
            try? fm.removeItem(at: dest)
            throw WCError("写入失败：\(error.localizedDescription)")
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
