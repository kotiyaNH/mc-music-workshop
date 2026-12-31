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
    /// 所在维度（0 主世界/1 下界/2 末地，选曲路径 0）：
    /// 邻接/聚类按维度隔离，同坐标不同维度不串链。
    var dimension: Int = 0
}

/// 只读扫描结果。
struct WCMcScanResult: Sendable {
    var saveName: String
    /// 存档进来时的加密状态（扫描不改磁盘状态）。
    var encryptionState: WCMcSaveEncryptionState
    var commandBlockCount: Int
    /// 扫描到的 playsound 音数（生成前口径；实际生成
    /// 音数以 WCMcGenerationReport.generatedNoteCount
    /// 为准，去重/排除后可能更少）。
    var playsoundCount: Int
    var sequenceCount: Int
    var durationTicks: Int
    var events: [WCMcPlaysoundEvent]
    var warnings: [String]
    /// 存档已有行为包函数名（冲突检查用）
    var existingFunctionNames: [String] = []
    /// 已识别序列内非 playsound 命令数（生成时丢弃，
    /// 计入报告 nonSoundDroppedCount）。
    var nonSoundCount: Int = 0
    /// 存档内 title/titleraw 命令识别出的原曲名
    /// （活动栏默认名；识别不到为 nil，界面留空
    /// 提示填，绝不拿存档名冒充）。
    var detectedTitle: String? = nil
    /// 节拍被压扁的序列 id（无时钟+链延迟全0）：
    /// 生成时若并入主簇必须拒绝，绝不把整曲
    /// 压成几秒齐响（27.8.7 真机 4:42→0:10）。
    var flattenedSequenceIDs: Set<Int> = []
}

/// 函数包生成报告（27.8.3 统一口径）：界面音数/时长/
/// 函数名、节拍表、manifest、start 注释与生成回执
/// 全部以本报告为准，不再拿扫描数冒充生成数。
struct WCMcGenerationReport: Equatable, Sendable {
    /// 实际写入函数包的 playsound 条数（摊开不删音）。
    var generatedNoteCount: Int
    /// 扫描到的 playsound 条数（选曲路径为去重后命令数）。
    var scannedNoteCount: Int
    /// 精确重复 + 近重复备份被去重的序列数。
    var deduplicatedSequenceCount: Int
    /// 去重序列里含的音数（对账用）。
    var deduplicatedNoteCount: Int = 0
    /// 主簇外被排除的序列数 / 音数。
    var excludedSequenceCount: Int
    var excludedNoteCount: Int
    /// 非声音命令丢弃数（含声音名解析为空的 playsound）。
    var nonSoundDroppedCount: Int
    /// 实际生成时长（tick，含 24/tick 摊开后的拉长）。
    var durationTicks: Int
    /// 实际函数名（/function <functionName>）。
    var functionName: String
    /// 实际并入生成的序列数。
    var includedSequenceCount: Int = 0
    /// 生成期警告（去重/排除/摊开等，人话）。
    var warnings: [String] = []
    /// 实际生成语法（所选三档解析结果，回执明示，
    /// 自检按此套期望核对，绝不写死网易）。
    var syntax: WCCommandSyntax = .netease
    /// 近重复（Jaccard>=0.9）去重序列数
    /// （deduplicatedSequenceCount 的子集）。
    var nearDuplicateSequenceCount: Int = 0
    /// 音量归零被丢弃的音数（不生成 playsound）。
    var droppedZeroVolumeCount: Int = 0
    /// 音高超出基岩域 256 被钳的音数。
    var pitchFoldedCount: Int = 0
    /// 同 tick 同声同音高合并掉的音数
    /// （能量合并只播一份，不叠音不占摊开名额）。
    var mergedNoteCount: Int = 0
    /// 包内容哈希（函数文件字节 FNV-1a 64，
    /// manifest 除外）：UUID/版本随它变，
    /// 内容改了游戏认得出是新包。
    var contentHash: String = ""
    /// 包 header UUID（manifest 与双注册三处同值）。
    var packUUID: String = ""
    /// 包版本（manifest header/module 与双注册
    /// 三处同值，随内容哈希派生）。
    var packVersion: [Int] = [1, 0, 0]
    /// 并入生成的压扁序列数（>0 时导出拒绝）。
    var flattenedIncludedCount: Int = 0
}

/// 合并包里单首的生成报告（批量回执/自检用）。
struct WCMergedSongReport: Equatable, Sendable {
    var title: String
    /// 实际函数名 /function <base>。
    var base: String
    /// 净化名（函数族认亲用，自定义名=base）。
    var sanitized: String
    var noteCount: Int
    var bucketCount: Int
    var durationTicks: Int
    var droppedZeroVolumeCount: Int
    var warnings: [String] = []
}

/// 批量合并单包生成报告：一份 manifest、一份
/// tick.json、共享 tick/sched，每首 start/stop/
/// 桶在同一包内共用调度。
struct WCMergedFunctionPackReport: Equatable, Sendable {
    var batchBase: String
    var songs: [WCMergedSongReport]
    var syntax: WCCommandSyntax
    var contentHash: String = ""
    var packUUID: String = ""
    var packVersion: [Int] = [1, 0, 0]
    var totalNoteCount: Int {
        songs.reduce(0) { $0 + $1.noteCount }
    }
    var totalBucketCount: Int {
        songs.reduce(0) { $0 + $1.bucketCount }
    }
    var totalDroppedZeroVolumeCount: Int {
        songs.reduce(0) { $0 + $1.droppedZeroVolumeCount }
    }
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
    /// 函数播放每 tick 最多发声条数（超出顺延摊开不删音）。
    static let maxNotesPerTick = 24
    /// 分数/节拍饱和上限（防异常分数溢出与天文时长）。
    static let maxTickMagnitude = 100_000_000
    /// 函数包时长上限：每 20 tick 一桶文件，超限拒绝生成
    /// 而不是产出几十万桶文件的坏包（约 13.9 小时）。
    static let maxFunctionDurationTicks = 1_000_000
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
        /// 维度（方块实体键 13 字节时 bytes 8...11，
        /// 9 字节主世界 0）：邻接只在同维度内走。
        var dimension: Int = 0
        /// facing_direction（子区块 palette 读出，
        /// 0 下/1 上/2 北/3 南/4 西/5 东）；
        /// 读不到为 nil，排序退回邻接推断。
        var facing: Int? = nil
        var isPlaysound: Bool {
            // 剥 execute 包装后首词必须是 playsound：
            // title/say 里出现 "playsound" 字样不算
            // 发声事件，否则节拍表会混进假音。
            let inner = WCMcFolder.stripExecutePrefix(
                WCMcFolder.normalizeCommand(command))
            let head = inner.split(whereSeparator: {
                $0 == " " || $0 == "\t"
            }).first?.lowercased()
            return head == "playsound"
        }
    }

    /// facing_direction -> 邻接方向向量。
    static func facingDelta(_ facing: Int?)
        -> (Int, Int, Int)? {
        switch facing {
        case 0: return (0, -1, 0)
        case 1: return (0, 1, 0)
        case 2: return (0, 0, -1)
        case 3: return (0, 0, 1)
        case 4: return (-1, 0, 0)
        case 5: return (1, 0, 0)
        default: return nil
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
            // 13 字节键 bytes 8...11 是维度小端 int32，
            // 9 字节键主世界维度 0。维度不带进
            // RawBlock，同坐标下界/末地方块会与
            // 主世界串成一条链。
            var dimension = 0
            if userKey.count == 13 {
                var raw: UInt32 = 0
                for i in 0..<4 {
                    raw |= UInt32(userKey[
                        userKey.startIndex + 8 + i])
                        << UInt32(8 * i)
                }
                dimension = Int(Int32(bitPattern: raw))
            }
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
                    z: int("z") ?? 0,
                    dimension: dimension))
            }
        }
        if brokenEntities > 0 {
            warnings.append("\(brokenEntities) 处方块实体数据"
                + "损坏或过大，已跳过。")
        }
        // 朝向第二遍：facing_direction 只在子区块
        // palette 里（实体 NBT 没有），只重读含命令
        // 方块的子区块（tag 0x2F），按朝向走链才
        // 不会在转弯/交叉处走错序。读不到朝向的
        // 块排序退回邻接推断并明示数量。
        if !blocks.isEmpty {
            let faced = applyFacings(
                blocks: &blocks, info: info,
                tableByNumber: tableByNumber, key: key)
            let missing = blocks.filter {
                $0.isPlaysound && $0.facing == nil
            }.count
            if faced == 0, missing > 0 {
                warnings.append("没读到命令方块朝向"
                    + "（子区块 palette 缺失或格式不认），"
                    + "链序按邻接推断，转弯处可能与"
                    + "原触发顺序不一致。")
            } else if missing > 0 {
                warnings.append("\(missing) 个 playsound "
                    + "命令方块没读到朝向，排序按邻接"
                    + "推断，其余按朝向走链。")
            }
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
        let built = buildSequences(blocks)
        warnings.append(contentsOf: built.warnings)
        return WCMcScanResult(
            saveName: save.name,
            encryptionState: incomingState,
            commandBlockCount: blocks.count,
            playsoundCount: built.events.count,
            sequenceCount: built.sequenceCount,
            durationTicks: built.events.map(\.tick).max() ?? 0,
            events: built.events,
            warnings: warnings,
            existingFunctionNames: existingFunctions,
            nonSoundCount: built.nonSoundCount,
            detectedTitle: detectTitle(blocks),
            flattenedSequenceIDs: built.flattenedSequenceIDs)
    }

    private static func floorDiv(_ a: Int, _ b: Int) -> Int {
        let q = a / b
        return (a % b != 0 && (a < 0) != (b < 0)) ? q - 1 : q
    }

    /// 子区块键：chunkX/chunkZ 小端 + [维度] +
    /// tag 0x2F + subY 字节（负 subY 两补码字节）。
    private static func subchunkKey(
        dimension: Int, chunkX: Int, chunkZ: Int, subY: Int,
        explicitDimension: Bool = false
    ) -> Data {
        var out = Data()
        func put32(_ value: Int) {
            let raw = UInt32(bitPattern: Int32(
                truncatingIfNeeded: value))
            for i in 0..<4 {
                out.append(UInt8((raw >> UInt32(8 * i)) & 0xFF))
            }
        }
        put32(chunkX)
        put32(chunkZ)
        if dimension != 0 || explicitDimension {
            put32(dimension)
        }
        out.append(0x2F)
        out.append(UInt8(subY & 0xFF))
        return out
    }

    /// 解析子区块（version 8/9、第一层 palette）里
    /// 命令方块的 facing_direction：返回
    /// 局部索引 (lx<<8)|(lz<<4)|ly -> 朝向。
    /// 格式不认/越界返回空，不猜。
    private static func subchunkCommandFacings(
        _ data: Data
    ) -> [Int: Int] {
        let bytes = [UInt8](data)
        guard bytes.count >= 3,
              bytes[0] == 8 || bytes[0] == 9,
              bytes[1] >= 1 else { return [:] }
        var offset = bytes[0] == 9 ? 3 : 2
        guard offset < bytes.count else { return [:] }
        let bits = Int(bytes[offset] >> 1)
        offset += 1
        guard bits <= 16 else { return [:] }
        var words: [UInt32] = []
        if bits > 0 {
            let blocksPerWord = 32 / bits
            let wordCount = (4096 + blocksPerWord - 1)
                / blocksPerWord
            guard offset + wordCount * 4 + 4 <= bytes.count
            else { return [:] }
            words.reserveCapacity(wordCount)
            for w in 0..<wordCount {
                var word: UInt32 = 0
                for i in 0..<4 {
                    word |= UInt32(bytes[offset + w * 4 + i])
                        << UInt32(8 * i)
                }
                words.append(word)
            }
            offset += wordCount * 4
        }
        guard offset + 4 <= bytes.count else { return [:] }
        var paletteCountRaw: UInt32 = 0
        for i in 0..<4 {
            paletteCountRaw |= UInt32(bytes[offset + i])
                << UInt32(8 * i)
        }
        offset += 4
        let paletteCount = Int(Int32(
            bitPattern: paletteCountRaw))
        guard paletteCount >= 0, paletteCount <= 65536
        else { return [:] }
        // palette 是连续小端 NBT compound 根流
        let reader = WCNbtReader(
            data: Data(bytes[offset...]))
        var paletteFacing: [Int?] = []
        paletteFacing.reserveCapacity(paletteCount)
        for _ in 0..<paletteCount {
            guard let fields = try? reader
                .readNextTypedRootFields() else {
                return [:]
            }
            func field(_ name: String) -> WCNbtValue? {
                fields.first(where: { $0.0 == name })?.1
            }
            var name = ""
            if case .str(let v)? = field("name") { name = v }
            var facing: Int? = nil
            if name.contains("command_block"),
               case .compoundVal(let states)? = field("states"),
               let value = states.first(where: {
                   $0.0 == "facing_direction"
               })?.1.intValue,
               (0...5).contains(value) {
                facing = value
            }
            paletteFacing.append(facing)
        }
        var result: [Int: Int] = [:]
        if bits == 0 {
            if let facing = paletteFacing.first ?? nil {
                for idx in 0..<4096 { result[idx] = facing }
            }
            return result
        }
        let blocksPerWord = 32 / bits
        let mask: UInt32 = bits >= 32
            ? 0xFFFF_FFFF : (UInt32(1) << UInt32(bits)) - 1
        for idx in 0..<4096 {
            let word = words[idx / blocksPerWord]
            let shift = UInt32((idx % blocksPerWord) * bits)
            let paletteIndex = Int((word >> shift) & mask)
            if paletteIndex < paletteFacing.count,
               let facing = paletteFacing[paletteIndex] {
                result[idx] = facing
            }
        }
        return result
    }

    /// 第二遍读存活表，只留含命令方块的子区块
    /// 最新版本，解析 palette 朝向写回 blocks。
    /// 返回读到朝向的块数；任何一步失败只少朝向，
    /// 不让扫描整体失败（朝向是排序增强不是必需）。
    private static func applyFacings(
        blocks: inout [RawBlock],
        info: WCLevelDb.ManifestInfo,
        tableByNumber: [Int64: URL],
        key: [UInt8]?
    ) -> Int {
        var needed: [Data: [Int]] = [:]
        for (i, block) in blocks.enumerated() {
            let key = subchunkKey(
                dimension: block.dimension,
                chunkX: floorDiv(block.x, 16),
                chunkZ: floorDiv(block.z, 16),
                subY: floorDiv(block.y, 16))
            needed[key, default: []].append(i)
            if block.dimension == 0 {
                // 个别存档主世界也显式写维度 0
                // （14 字节键），两种都认。
                let explicit = subchunkKey(
                    dimension: 0,
                    chunkX: floorDiv(block.x, 16),
                    chunkZ: floorDiv(block.z, 16),
                    subY: floorDiv(block.y, 16),
                    explicitDimension: true)
                needed[explicit, default: []].append(i)
            }
        }
        var latest: [Data: (seq: UInt64, value: Data)] = [:]
        var retainedBytes = 0
        for number in info.liveTables.sorted() {
            guard let tableURL = tableByNumber[number],
                  let raw = try? readBounded(
                      tableURL,
                      maxBytes: WCLevelDb.maxTableBytes),
                  let plain = try? WCSaveCrypto.plainData(
                      raw, entryLabel: tableURL.lastPathComponent,
                      key: key,
                      validate: WCSaveCrypto.isLevelDbTablePlain),
                  let records = try? WCLevelDb.readTable(plain)
            else { continue }
            for (internalKey, value) in records {
                guard internalKey.count > 8 else { continue }
                let userKey = Data(internalKey.dropLast(8))
                guard needed[userKey] != nil else { continue }
                let suffix = internalKey.suffix(8)
                var packed: UInt64 = 0
                for (i, byte) in suffix.enumerated() {
                    packed |= UInt64(byte) << UInt64(8 * i)
                }
                let seq = packed >> 8
                guard UInt8(packed & 0xFF) == 1 else { continue }
                if let old = latest[userKey] {
                    if old.seq >= seq { continue }
                    retainedBytes -= old.value.count
                }
                retainedBytes += value.count
                guard retainedBytes <= 64 * 1024 * 1024
                else { return 0 }
                latest[userKey] = (seq, value)
            }
        }
        var faced = 0
        for (subKey, indices) in needed {
            guard let record = latest[subKey] else { continue }
            let facings = subchunkCommandFacings(record.value)
            if facings.isEmpty { continue }
            for i in indices {
                let block = blocks[i]
                let lx = block.x - floorDiv(block.x, 16) * 16
                let ly = block.y - floorDiv(block.y, 16) * 16
                let lz = block.z - floorDiv(block.z, 16) * 16
                if let facing = facings[
                    (lx << 8) | (lz << 4) | ly] {
                    blocks[i].facing = facing
                    faced += 1
                }
            }
        }
        return faced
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

    /// 从存档命令里识别原曲名：title 文本、titleraw/
    /// tellraw rawtext 首行（♪曲名…）。进度/结束/
    /// 停止提示不算曲名。出现频次最高者胜（活动栏
    /// 每桶重复曲名），识别不到返回 nil。
    private static func detectTitle(
        _ blocks: [RawBlock]
    ) -> String? {
        func cleanCandidate(_ raw: String) -> String? {
            var text = WCMcFolder.displayTitle(raw)
            text = text
                .split(separator: "\n").first.map(String.init)
                ?? text
            text = text.trimmingCharacters(
                in: .whitespacesAndNewlines)
            if let range = text.range(of: "开始播放") {
                text = String(text[..<range.lowerBound])
            }
            text = text.trimmingCharacters(
                in: CharacterSet(charactersIn: "♪ \t\r\n"))
            guard !text.isEmpty, text.count <= 128,
                  !text.contains("播放结束"),
                  !text.contains("剩余"),
                  !text.contains("/function"),
                  !text.contains("%"),
                  text.unicodeScalars.contains(where: {
                      CharacterSet.alphanumerics.contains($0)
                  }) else { return nil }
            return text
        }
        var frequency: [String: Int] = [:]
        for block in blocks {
            // 剥 execute 前缀：曲名常藏在
            // execute @a ~ ~ ~ title …（网易）或
            // execute as @a at @s run titleraw …
            // （国际）里，不剥永远识别不到。
            let command = stripExecutePrefix(
                normalizeCommand(block.command))
            let tokens = command.split(
                whereSeparator: { $0 == " " || $0 == "\t" })
                .map(String.init)
            guard let head = tokens.first?.lowercased()
            else { continue }
            var candidate: String?
            if head == "title", tokens.count >= 4,
               ["title", "subtitle", "actionbar"]
                   .contains(tokens[2].lowercased()) {
                candidate = cleanCandidate(
                    tokens.dropFirst(3).joined(separator: " "))
            } else if head == "titleraw" || head == "tellraw",
                      // JSON 起点定位 {"rawtext"，不能取
                      // 首个 {（选择器 scores={…} 在前）。
                      let keyRange = command.range(
                        of: "\"rawtext\""),
                      let brace = command[
                        ..<keyRange.lowerBound]
                        .lastIndex(of: "{"),
                      let data = String(command[brace...])
                          .data(using: .utf8),
                      let object = try? JSONSerialization
                          .jsonObject(with: data)
                          as? [String: Any],
                      let rawtext = object["rawtext"]
                          as? [[String: Any]] {
                let joined = rawtext.compactMap {
                    $0["text"] as? String
                }.joined()
                // tellraw 闲聊不算曲名：须带 ♪ 或开始播放。
                if head == "titleraw"
                    || joined.contains("♪")
                    || joined.contains("开始播放") {
                    candidate = cleanCandidate(joined)
                }
            }
            if let candidate {
                frequency[candidate, default: 0] += 1
            }
        }
        return frequency.max { a, b in
            if a.value != b.value { return a.value < b.value }
            if a.key.count != b.key.count {
                return a.key.count < b.key.count
            }
            return a.key > b.key
        }?.key
    }

    /// 剥掉命令的 execute 包装（可嵌套多层），
    /// 返回内层命令。国际式认 " run " 分隔；
    /// 网易式 execute <选择器> <x> <y> <z> <命令>
    /// 剥前 5 个 token（选择器内无空格）。
    /// 剥不干净原样返回，不猜。
    static func stripExecutePrefix(_ raw: String) -> String {
        var command = raw.trimmingCharacters(
            in: .whitespacesAndNewlines)
        for _ in 0..<4 {
            let lower = command.lowercased()
            guard lower == "execute"
                    || lower.hasPrefix("execute ")
                    || lower.hasPrefix("execute\t")
            else { break }
            // 国际式才有 run 分隔（execute as … run）；
            // 网易式内层标题里出现 " run " 不误剥。
            if let run = lower.range(of: " run "),
               lower[..<run.lowerBound].contains(" as ") {
                command = String(command[run.upperBound...])
                    .trimmingCharacters(
                        in: .whitespacesAndNewlines)
                continue
            }
            // 找前 5 个 token 的结束位置（选择器
            // []/{} 内的空格不算分隔），内层命令
            // 按原文切出，JSON 里的空格不被压扁。
            var depth = 0
            var tokenCount = 0
            var inToken = false
            var inQuote = false
            var escaped = false
            var innerStart: String.Index?
            for index in command.indices {
                let ch = command[index]
                if escaped {
                    escaped = false
                } else if ch == "\\", inQuote {
                    escaped = true
                } else if ch == "\"" {
                    inQuote.toggle()
                } else if !inQuote {
                    if ch == "[" || ch == "{" { depth += 1 }
                    if ch == "]" || ch == "}" {
                        depth = max(0, depth - 1)
                    }
                }
                if (ch == " " || ch == "\t"), depth == 0,
                   !inQuote {
                    if inToken {
                        tokenCount += 1
                        inToken = false
                        if tokenCount == 5 {
                            innerStart = command.index(
                                after: index)
                            break
                        }
                    }
                } else {
                    inToken = true
                }
            }
            guard let innerStart else { break }
            command = String(command[innerStart...])
                .trimmingCharacters(
                    in: .whitespacesAndNewlines)
            if command.isEmpty { break }
        }
        return command
    }

    // MARK: 序列重建与节拍

    /// 连锁邻接组件按路径遍历排顺序，TickDelay 累加为
    /// 节拍；孤立脉冲方块按同排空间顺序合并，节拍靠
    /// 红石触发无法从方块恢复，按每步 1 tick 占位并
    /// 警告明说，不冒充真实节拍。
    private static func buildSequences(
        _ blocks: [RawBlock]
    ) -> (events: [WCMcPlaysoundEvent], sequenceCount: Int,
          warnings: [String], nonSoundCount: Int,
          flattenedSequenceIDs: Set<Int>) {
        var warnings: [String] = []
        // 坐标键带维度：同坐标不同维度是两块，
        // 邻接绝不跨维度串链。
        struct Pos: Hashable {
            var x: Int; var y: Int; var z: Int; var dim: Int
        }
        var indexByPos: [Pos: Int] = [:]
        var duplicatePos = 0
        for (i, block) in blocks.enumerated() {
            let pos = Pos(x: block.x, y: block.y, z: block.z,
                          dim: block.dimension)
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
                               z: b.z + d.2, dim: b.dimension)]
            }
        }
        // 朝向指向的邻居（链的真正下一块：连锁块
        // 被它背后朝向它的块触发）。
        func facingTarget(_ i: Int) -> Int? {
            let b = blocks[i]
            guard let d = facingDelta(b.facing) else {
                return nil
            }
            return indexByPos[Pos(
                x: b.x + d.0, y: b.y + d.1, z: b.z + d.2,
                dim: b.dimension)]
        }
        // 有没有邻居朝向指向 i（有=它是链中段，
        // 不是起点）。
        func pointedTo(_ i: Int) -> Bool {
            neighbors(i).contains { facingTarget($0) == i }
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
            // 起点：没被邻居朝向指着的优先（真链头），
            // 其次脉冲/循环、度数最小、坐标序。
            let start = component.min { a, b in
                let aPointed = pointedTo(a)
                let bPointed = pointedTo(b)
                if aPointed != bPointed { return !aPointed }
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
                // 按朝向走链：当前块朝向指着的邻居是
                // 真下一块，绝对优先；其次连锁模式；
                // 朝向指回当前块的是前驱方向，最后选。
                let target = facingTarget(current)
                if let next = candidates.min(by: { a, b in
                    let aTarget = a == target
                    let bTarget = b == target
                    if aTarget != bTarget { return aTarget }
                    let aChain = blocks[a].mode == 2
                    let bChain = blocks[b].mode == 2
                    if aChain != bChain { return aChain }
                    let aBack = facingTarget(a) == current
                    let bBack = facingTarget(b) == current
                    if aBack != bBack { return !aBack }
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
            byRow["\(blocks[i].dimension)|\(blocks[i].y)"
                + "|\(blocks[i].z)", default: []]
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
        var nonSoundCount = 0
        var partialScoreCount = 0
        var clampedScoreCount = 0
        var noClockSequenceCount = 0
        var flattenedSequenceCount = 0
        var flattenedSequenceIDs: Set<Int> = []
        var rejectedKeywordNotes: [String] = []
        // 先逐序列算原始节拍（时钟序列为绝对分数），
        // 再统一减全曲基准：绝不各序列各自归一化
        // 到 0，否则晚进的并行轨会被拉到曲首叠播。
        struct PendingSequence {
            var seqIndex: Int
            var order: [Int]
            var soundPositions: [Int]
            var rawTicks: [Int64]
            var usedClock: Bool
        }
        var pending: [PendingSequence] = []
        for (seqIndex, order) in sequences.enumerated() {
            // 链序节拍（TickDelay 累加，饱和封顶）。
            var chainTicks: [Int] = []
            chainTicks.reserveCapacity(order.count)
            var tick = 0
            var first = true
            for i in order {
                let block = blocks[i]
                let step = first || block.mode == 2
                    || block.delay > 0 ? block.delay : 1
                first = false
                tick = min(tick + step, maxTickMagnitude)
                chainTicks.append(tick)
                if !block.isPlaysound { nonSoundCount += 1 }
            }
            let soundPositions = order.indices.filter {
                blocks[order[$0]].isPlaysound
            }
            // 真节拍：只认与音乐时钟相关的 scores 目标。
            var candidates: [[String: Int64]] = []
            candidates.reserveCapacity(soundPositions.count)
            for pos in soundPositions {
                let parsed = parseScoreCandidates(
                    blocks[order[pos]].command)
                candidates.append(parsed.values)
                clampedScoreCount += parsed.clamped
            }
            let clockChoice = chooseClockObjective(
                candidates: candidates,
                total: soundPositions.count)
            if let rejected = clockChoice.rejectedKeyword {
                rejectedKeywordNotes.append(
                    "序列 \(seqIndex + 1) 的计分目标 "
                    + "「\(rejected.name)」名字像时钟，"
                    + "但只覆盖 \(rejected.covered)/"
                    + "\(soundPositions.count) 个音，"
                    + "低于最低覆盖率一半，未当作时钟。")
            }
            var rawAssigned: [Int64] = []
            rawAssigned.reserveCapacity(soundPositions.count)
            if let objective = clockChoice.objective {
                let raw: [Int64?] = candidates.map {
                    $0[objective]
                }
                let scored = raw.indices.filter { raw[$0] != nil }
                partialScoreCount += raw.count - scored.count
                // 无分数事件按链序在相邻有分数事件间插值，
                // 首/尾按链节拍差顺延，不与有分数事件混排乱序。
                var prevScored: [Int?] = []
                var last: Int?
                for p in raw.indices {
                    prevScored.append(last)
                    if raw[p] != nil { last = p }
                }
                var nextScored: [Int?] =
                    [Int?](repeating: nil, count: raw.count)
                last = nil
                for p in raw.indices.reversed() {
                    nextScored[p] = last
                    if raw[p] != nil { last = p }
                }
                var values: [Int64] = []
                values.reserveCapacity(raw.count)
                for p in raw.indices {
                    let chain = Int64(
                        chainTicks[soundPositions[p]])
                    let value: Int64
                    if let own = raw[p] {
                        value = own
                    } else if let prev = prevScored[p],
                              let next = nextScored[p],
                              let rawPrev = raw[prev],
                              let rawNext = raw[next] {
                        let chainPrev = Int64(
                            chainTicks[soundPositions[prev]])
                        let chainNext = Int64(
                            chainTicks[soundPositions[next]])
                        value = chainNext == chainPrev
                            ? rawPrev
                            : rawPrev + (rawNext - rawPrev)
                                * (chain - chainPrev)
                                / (chainNext - chainPrev)
                    } else if let prev = prevScored[p],
                              let rawPrev = raw[prev] {
                        value = rawPrev + chain - Int64(
                            chainTicks[soundPositions[prev]])
                    } else if let next = nextScored[p],
                              let rawNext = raw[next] {
                        value = rawNext - (Int64(
                            chainTicks[soundPositions[next]])
                            - chain)
                    } else {
                        value = chain
                    }
                    values.append(min(
                        max(value, -Int64(maxTickMagnitude)),
                        Int64(maxTickMagnitude)))
                }
                // 绝对分数先原样保留，循环外统一
                // 减全曲基准（见 pending 处理）。
                rawAssigned = values
            } else {
                rawAssigned = soundPositions.map {
                    Int64(chainTicks[$0])
                }
                if soundPositions.count > 1 {
                    noClockSequenceCount += 1
                    if Set(rawAssigned).count <= 1 {
                        flattenedSequenceCount += 1
                        flattenedSequenceIDs.insert(
                            seqIndex + 1)
                    }
                }
            }
            pending.append(PendingSequence(
                seqIndex: seqIndex, order: order,
                soundPositions: soundPositions,
                rawTicks: rawAssigned,
                usedClock: clockChoice.objective != nil))
        }
        // 全曲统一基准：全部时钟序列绝对分数的
        // 最小值，只减这一个数。链序序列节拍本就
        // 相对曲首，不再减。晚进并行轨的起始偏移
        // 因此保留，不被各自归一化到 0。
        let globalBase = pending
            .filter(\.usedClock)
            .flatMap(\.rawTicks).min() ?? 0
        for sequence in pending {
            let assigned: [Int] = sequence.rawTicks.map {
                let value = sequence.usedClock
                    ? $0 - globalBase : $0
                return Int(min(max(value, 0),
                               Int64(maxTickMagnitude)))
            }
            for (offset, pos)
            in sequence.soundPositions.enumerated() {
                let block = blocks[sequence.order[pos]]
                let parsed = parsePlaysound(block.command)
                events.append(WCMcPlaysoundEvent(
                    sequence: sequence.seqIndex + 1,
                    tick: assigned[offset],
                    command: normalizeCommand(block.command),
                    sound: parsed.sound,
                    volume: parsed.volume,
                    pitch: parsed.pitch,
                    x: block.x, y: block.y, z: block.z,
                    mode: block.mode,
                    tickDelay: block.delay,
                    dimension: block.dimension))
            }
        }
        warnings.append(contentsOf: rejectedKeywordNotes)
        if flattenedSequenceCount > 0 {
            warnings.append(
                "\(flattenedSequenceCount) 段序列没识别到"
                + "音乐时钟、链延迟又全为 0，节拍被压扁"
                + "在同一 tick——这不是原曲节拍，只是"
                + "占位，生成后会同刻齐响，请校准或换"
                + "带时钟分数的存档。")
        } else if noClockSequenceCount > 0 {
            warnings.append(
                "\(noClockSequenceCount) 段序列没识别到"
                + "音乐时钟，节拍按命令链 TickDelay "
                + "推断，可能与原曲不一致，不冒充"
                + "原曲节拍，请试听校准。")
        }
        if partialScoreCount > 0 {
            warnings.append("\(partialScoreCount) 个 playsound "
                + "没有时钟分数，已按链序插值/顺延排节拍，"
                + "请试听校准。")
        }
        if clampedScoreCount > 0 {
            warnings.append("\(clampedScoreCount) 个时钟分数"
                + "超出合理范围，已饱和钳制。")
        }
        events.sort {
            ($0.sequence, $0.tick, $0.x, $0.y, $0.z)
                < ($1.sequence, $1.tick, $1.x, $1.y, $1.z)
        }
        return (events: events, sequenceCount: sequences.count,
                warnings: warnings, nonSoundCount: nonSoundCount,
                flattenedSequenceIDs: flattenedSequenceIDs)
    }

    /// 解析命令里全部 scores={目标=值} 候选：区间 a..b
    /// 与 a.. 取 a，..b 无下界不取，负数照收，超大值
    /// 饱和钳制。同目标多处出现只认第一处。
    private static func parseScoreCandidates(
        _ command: String
    ) -> (values: [String: Int64], clamped: Int) {
        var values: [String: Int64] = [:]
        var clamped = 0
        var searchFrom = command.startIndex
        while let head = command.range(
            of: "scores={", options: .caseInsensitive,
            range: searchFrom..<command.endIndex),
              let close = command.range(
                of: "}", range: head.upperBound..<command.endIndex) {
            let inside = command[head.upperBound..<close.lowerBound]
            for entry in inside.split(separator: ",") {
                let parts = entry.split(
                    separator: "=", maxSplits: 1)
                guard parts.count == 2 else { continue }
                let objective = parts[0].trimmingCharacters(
                    in: .whitespaces)
                guard !objective.isEmpty,
                      objective.unicodeScalars.allSatisfy({
                          CharacterSet.alphanumerics
                              .contains($0)
                              || $0 == "_" || $0 == "-"
                              || $0 == "."
                      }),
                      values[objective] == nil else { continue }
                var rawValue = parts[1].trimmingCharacters(
                    in: .whitespaces)
                if rawValue.hasPrefix("..") { continue }
                if let dots = rawValue.range(of: "..") {
                    rawValue = String(
                        rawValue[..<dots.lowerBound])
                    if rawValue.isEmpty { continue }
                }
                let cap = Int64(maxTickMagnitude)
                if let parsed = Int64(rawValue) {
                    if parsed > cap || parsed < -cap {
                        clamped += 1
                    }
                    values[objective] = min(max(parsed, -cap), cap)
                } else if rawValue.allSatisfy({
                    $0.isNumber || $0 == "-" || $0 == "+"
                }), rawValue.contains(where: { $0.isNumber }) {
                    // 数字串超出 Int64：按符号饱和。
                    clamped += 1
                    values[objective] = rawValue.hasPrefix("-")
                        ? -cap : cap
                }
            }
            searchFrom = close.upperBound
        }
        return (values, clamped)
    }

    /// 选音乐时钟目标：含 tick/time/clock/music/score
    /// 的优先，但关键词目标也有最低覆盖率——至少
    /// 覆盖一半 playsound 才认，偶发同名目标（如
    /// 某处 tick=5 门控）不许冒充全曲时钟，拒绝时
    /// 带回 rejectedKeyword 明示。无关键词时只认
    /// 覆盖>=80% 且取值变化的目标，恒定值（如
    /// 播放开关 p=1）不当时钟。
    private static func chooseClockObjective(
        candidates: [[String: Int64]], total: Int
    ) -> (objective: String?,
          rejectedKeyword: (name: String, covered: Int)?) {
        guard total > 0 else { return (nil, nil) }
        var frequency: [String: Int] = [:]
        var distinct: [String: Set<Int64>] = [:]
        var firstSeen: [String: Int] = [:]
        for (index, candidate) in candidates.enumerated() {
            for (objective, value) in candidate {
                frequency[objective, default: 0] += 1
                distinct[objective, default: []].insert(value)
                if firstSeen[objective] == nil {
                    firstSeen[objective] = index
                }
            }
        }
        func isKeyword(_ objective: String) -> Bool {
            let lower = objective.lowercased()
            return ["tick", "time", "clock", "music", "score"]
                .contains { lower.contains($0) }
        }
        // 值跨度：真时钟跨度数千 tick，小值域目标
        // （beat=0..3/声部号）跨度个位数。best 先
        // 比跨度再比频次，小值域不得压过真时钟
        // 把全曲压扁（27.8.7 调查机制 B）。
        func span(_ objective: String) -> Int64 {
            guard let values = distinct[objective],
                  let lo = values.min(),
                  let hi = values.max() else { return 0 }
            return hi - lo
        }
        func best(_ pool: [String]) -> String? {
            pool.max { a, b in
                let sa = span(a), sb = span(b)
                if sa != sb { return sa < sb }
                let fa = frequency[a] ?? 0
                let fb = frequency[b] ?? 0
                if fa != fb { return fa < fb }
                return (firstSeen[a] ?? 0) > (firstSeen[b] ?? 0)
            }
        }
        let eligible = frequency.keys.filter { objective in
            // 全覆盖且恒定值是门控（如 tick=1.. / p=1），
            // 不是时钟，哪怕名字含关键词；部分覆盖的
            // 恒定关键词值可作锚点，其余按链序插值。
            if (distinct[objective]?.count ?? 0) <= 1,
               (frequency[objective] ?? 0) >= total,
               total > 1 {
                return false
            }
            if isKeyword(objective) {
                // 关键词最低覆盖率：一半；但值跨度
                // >=200 tick 且取值多样的真时钟豁免
                // （只有主轨带分数、伴奏靠连锁时覆盖
                // 可低至三成，锚点插值保留全曲范围；
                // 偶发 tick=5 门控跨度 0 不豁免）。
                // 27.8.5 覆盖门槛曾把这类存档压扁。
                if (frequency[objective] ?? 0) * 2 >= total {
                    return true
                }
                return span(objective) >= 200
                    && (distinct[objective]?.count ?? 0) >= 20
            }
            return (distinct[objective]?.count ?? 0) > 1
                || total == 1
        }
        // 被覆盖率刷掉的关键词目标（频次最高者）
        // 带回明示，不静默当它不存在。
        let rejectedKeyword = frequency.keys
            .filter {
                isKeyword($0)
                    && (frequency[$0] ?? 0) * 2 < total
                    && !(span($0) >= 200
                         && (distinct[$0]?.count ?? 0) >= 20)
            }
            .max {
                (frequency[$0] ?? 0) < (frequency[$1] ?? 0)
            }
            .map { (name: $0, covered: frequency[$0] ?? 0) }
        let keywordBest = best(eligible.filter(isKeyword))
        let overallBest = best(Array(eligible))
        if let keywordBest {
            // 关键词目标只是偶发、另一目标几乎全覆盖时，
            // 全覆盖者才是真时钟，不被名字带偏。
            if let overallBest, overallBest != keywordBest,
               !isKeyword(overallBest),
               (frequency[overallBest] ?? 0) * 5 >= total * 4,
               (frequency[overallBest] ?? 0)
                   >= 2 * (frequency[keywordBest] ?? 0) {
                return (overallBest, rejectedKeyword)
            }
            return (keywordBest, rejectedKeyword)
        }
        guard let overallBest,
              (frequency[overallBest] ?? 0) * 5 >= total * 4
        else { return (nil, rejectedKeyword) }
        return (overallBest, rejectedKeyword)
    }

    private static func normalizeCommand(_ raw: String) -> String {
        var command = raw
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if command.hasPrefix("/") { command.removeFirst() }
        return command
    }

    /// 分词：尊重 []/{} 选择器参数与引号内的空格
    /// （@a[scores={tick=5}, name="a b"] 是一个
    /// token），与安卓 tokenize 同口径。
    static func tokenizeCommand(_ command: String)
        -> [String] {
        var tokens: [String] = []
        var current = ""
        var depth = 0
        var inQuote = false
        var escaped = false
        for ch in command {
            if escaped {
                current.append(ch)
                escaped = false
            } else if ch == "\\", inQuote {
                current.append(ch)
                escaped = true
            } else if ch == "\"" {
                current.append(ch)
                inQuote.toggle()
            } else if !inQuote, ch == "[" || ch == "{" {
                depth += 1
                current.append(ch)
            } else if !inQuote, ch == "]" || ch == "}" {
                depth = max(0, depth - 1)
                current.append(ch)
            } else if !inQuote, depth == 0,
                      ch == " " || ch == "\t" {
                if !current.isEmpty {
                    tokens.append(current)
                    current = ""
                }
            } else {
                current.append(ch)
            }
        }
        if !current.isEmpty { tokens.append(current) }
        return tokens
    }

    /// 坐标 token：~ / ^ 相对形式（可带偏移）或
    /// 纯数字绝对坐标。混合写法（~ 64 ~）三格
    /// 都是坐标 token。
    private static func isCoordinateToken(
        _ token: String
    ) -> Bool {
        if Double(token) != nil { return true }
        guard let first = token.first,
              first == "~" || first == "^" else {
            return false
        }
        let rest = token.dropFirst()
        return rest.isEmpty || Double(rest) != nil
    }

    /// 解析 playsound 声音/音量/音调（语法：
    /// playsound <声音> [目标] [x y z] [音量]
    /// [音调] [最小音量]）。声音名剥引号小写化；
    /// 目标选择器含空格靠分词保整；混合坐标
    /// （~ 64 ~ / 100 ~ 200 / ~~~ 粘连）都认；
    /// 音量/音调只取坐标后头两个数字，不把
    /// 坐标/选择器残数当音量。解析不到留空。
    private static func parsePlaysound(
        _ command: String
    ) -> (sound: String, volume: Double?, pitch: Double?) {
        let tokens = tokenizeCommand(normalizeCommand(command))
        guard let at = tokens.firstIndex(where: {
            $0.lowercased() == "playsound"
        }), at + 1 < tokens.count else {
            return ("", nil, nil)
        }
        var sound = tokens[at + 1]
        if sound.count >= 2, sound.hasPrefix("\""),
           sound.hasSuffix("\"") {
            sound = String(sound.dropFirst().dropLast())
        }
        sound = sound.lowercased()
        var rest = Array(tokens.dropFirst(at + 2))
        // 目标：@选择器 / 引号玩家名 / 裸玩家名
        // （非坐标非数字的头 token）。省略目标
        // 直接坐标/音量时不误吞。
        if let first = rest.first,
           first.hasPrefix("@") || first.hasPrefix("\"")
               || (!isCoordinateToken(first)
                   && Double(first) == nil) {
            rest.removeFirst()
        }
        // 坐标：~~~ 粘连占一格；否则三格坐标
        // token（相对/绝对混合）占三格；只写
        // 一两格相对坐标的残写法按相对格剥。
        if let first = rest.first,
           first.filter({ $0 == "~" || $0 == "^" }).count >= 2,
           first.allSatisfy({
               $0 == "~" || $0 == "^" || $0.isNumber
                   || $0 == "." || $0 == "-" || $0 == "+"
           }) {
            rest.removeFirst()
        } else if rest.count >= 3,
                  rest.prefix(3).allSatisfy(isCoordinateToken) {
            rest.removeFirst(3)
        } else {
            var stripped = 0
            while stripped < 3, let first = rest.first,
                  first.hasPrefix("~") || first.hasPrefix("^"),
                  isCoordinateToken(first) {
                rest.removeFirst()
                stripped += 1
            }
        }
        let volume = rest.first.flatMap { Double($0) }
        let pitch = rest.count > 1
            ? Double(rest[1]) : nil
        return (sound,
                volume.flatMap { $0.isFinite ? $0 : nil },
                pitch.flatMap { $0.isFinite ? $0 : nil })
    }

    // MARK: 转换文件（节拍表 JSON + .mcfunction）

    /// 输出名净化 = 游戏函数名净化：基岩/网易版
    /// 函数名只认小写字母、数字、下划线、连字符，
    /// 中文/大写/点号文件名游戏直接报「没有找到
    /// 函数」。严格净化：小写化、非法字符换下划线、
    /// 全被换掉（纯中文/空名）时统一退
    /// playsound + 原名短哈希防多首撞名。
    /// fallback 参数只为兼容旧调用保留，27.8.3 起
    /// 唯一口径恒为 "playsound"，传存档名等其它
    /// fallback 不再生效（回执函数名不一致的根源）。
    /// 新代码一律用 functionName(outputName:)。
    static func sanitizeOutputName(
        _ raw: String, fallback: String = "playsound"
    ) -> String {
        _ = fallback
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
            return "playsound_" + shortHash(raw)
        }
        if let first = cleaned.unicodeScalars.first,
           (48...57).contains(first.value) {
            cleaned = "m_" + cleaned
        }
        return cleaned
    }

    /// 函数名唯一入口（UI/回执/生成共用）：输出名
    /// 净化，纯中文/空退 playsound_<hash>。
    /// 这是净化名（前缀），实际包内函数名还要带
    /// 内容短哈希，见 contentBase。
    static func functionName(outputName: String) -> String {
        sanitizeOutputName(outputName, fallback: "playsound")
    }

    /// 自定义指令名校验：合法才原样用作函数名，
    /// 不净化不加哈希。空格/中文/大写进游戏必报
    /// 找不到函数，必须拦下提示用户改。
    static func customCommandNameError(
        _ raw: String
    ) -> String? {
        let name = raw.trimmingCharacters(
            in: .whitespacesAndNewlines)
        if name.isEmpty { return "指令名不能为空" }
        // 首尾空格不静默 trim 掉：用户以为的名字
        // 与实际函数名不一致，必须明示改掉
        if raw != name {
            return "指令名首尾不能有空格"
        }
        if name.count > 41 {
            return "指令名最长 41 个字符"
        }
        guard let first = name.unicodeScalars.first,
              (97...122).contains(first.value) else {
            return "指令名须小写字母开头，不能空格/中文/大写/数字开头"
        }
        guard name.unicodeScalars.allSatisfy({
            (97...122).contains($0.value)
                || (48...57).contains($0.value)
                || $0 == "_" || $0 == "-"
        }) else {
            return "指令名只能小写字母、数字、下划线、连字符，不能空格/中文/大写"
        }
        if isBatchReservedName(name) {
            return "指令名 \(name) 是批量合并包保留名"
                + "（batch / batch_<6位哈希>），"
                + "请改个名字，避免与共享调度重名"
        }
        if name.hasSuffix("_") || name.hasSuffix("-")
            || name == "tick"
            || name.hasSuffix("_tick")
            || name.hasSuffix("_stop")
            || name.hasSuffix("_sched")
            || name.range(of: "_b[0-9]+$",
                          options: .regularExpression) != nil
            || name.range(of: "_[0-9a-f]{6}$",
                          options: .regularExpression) != nil {
            return "指令名不能以 _、-、_tick、_stop、_sched 或 _b数字结尾"
        }
        return nil
    }

    /// 批量合并包保留名：batch 本身与
    /// batch_<6位十六进制>（合并包 batchBase
    /// 形态）。歌名净化成 batch 时实际函数名
    /// 会是 batch_<内容哈希>，与合并包共享
    /// tick/sched（batch_<哈希>_tick/_sched）
    /// 同形，注入认亲会误剪共享调度，必须拦/
    /// 避开（自定义名拦截、自动名改茎）。
    static func isBatchReservedName(_ name: String) -> Bool {
        if name == "batch" { return true }
        guard name.hasPrefix("batch_") else { return false }
        let hash = name.dropFirst("batch_".count)
        return hash.count == 6 && hash.allSatisfy {
            $0.isNumber || ("a"..."f").contains($0)
        }
    }

    /// 共享调度 stem（batch_<哈希>_tick/_sched）：
    /// 永远不算任何单首歌的函数族，剪外来包/
    /// 单首撞合并包时不许误删共享调度。
    static func isSharedBatchStem(_ stem: String) -> Bool {
        for suffix in ["_tick", "_sched"]
        where stem.hasSuffix(suffix) {
            return isBatchReservedName(
                String(stem.dropLast(suffix.count)))
                && stem != "batch" + suffix
        }
        return false
    }

    /// 自动净化名避开保留名：batch→batch_song、
    /// batch_<哈希>→batch_<哈希>_song，实际
    /// 函数名再带内容哈希后与共享调度不同形。
    /// 自定义名不走这里（customCommandNameError
    /// 直接拦截明示改名）。
    static func functionStemAvoidingBatchReserved(
        _ sanitized: String
    ) -> String {
        isBatchReservedName(sanitized)
            ? sanitized + "_song" : sanitized
    }

    /// 批量合并包 base：选曲顺序的实际函数名 +
    /// 语法 + 每首桶行数上限共同哈希（顺序/语法/
    /// 分桶任一变，batchBase 变、包目录变，旧批
    /// 按重叠规则整包替换，不与新批同目录混装）。
    static func batchBase(
        bases: [String], syntax: WCCommandSyntax,
        bucketLineCaps: [Int]
    ) -> String {
        let signature = bases.joined(separator: "|")
            + "|" + syntax.rawValue + "|"
            + bucketLineCaps.map(String.init)
                .joined(separator: ",")
        return "batch_" + shortHash(signature)
    }

    /// 名字唯一键：lowercase + NFKC 归一（全角/
    /// 兼容字形/大小写差异的同名在批量里算
    /// 重复，防进游戏/文件系统撞名）。
    static func normalizedNameKey(_ name: String) -> String {
        ((name as NSString)
            .decomposedStringWithCompatibilityMapping
            as NSString)
            .precomposedStringWithCanonicalMapping
            .lowercased()
    }

    /// 结构名校验：禁止 minecraft 命名空间
    /// （原版结构命名空间，写入会与游戏自带
    /// 模板撞名/被拒），其余形态沿用既有净化。
    static func structureNameError(
        _ name: String
    ) -> String? {
        let trimmed = name.trimmingCharacters(
            in: .whitespacesAndNewlines)
        if let colon = trimmed.firstIndex(of: ":"),
           trimmed[..<colon].lowercased() == "minecraft" {
            return "结构名不能用 minecraft 命名空间"
                + "（\(trimmed)），请改成自己的命名空间，"
                + "如 mystructure:曲名"
        }
        return nil
    }

    /// 实际函数名 = 净化名 + 内容短哈希：
    /// 同名不同曲/同曲改版/不同语法在同一世界
    /// 不再同名跨包并存（两份 tick.json 同名
    /// 双跑会让时钟一 tick 跳两格、漏音变速）。
    /// 签名由生成方按最终音符表拼（语法+时长+
    /// 每音 tick|声音|音量|音调），预览报告与
    /// 实际生成同一份 selectGeneration 口径，
    /// 界面显示指令以报告 functionName 为准。
    static func contentBase(
        sanitized: String, signature: String
    ) -> String {
        let stem = sanitized.count > 41
            ? String(sanitized.prefix(41))
                .trimmingCharacters(
                    in: CharacterSet(charactersIn: "_-"))
            : sanitized
        return stem + "_" + shortHash(signature)
    }

    /// 从实际函数名剥内容哈希后缀得净化名
    /// （无哈希后缀的旧名原样返回）。
    static func sanitizedStem(ofBase base: String) -> String {
        let parts = base.split(separator: "_")
        guard let last = parts.last, last.count == 6,
              last.allSatisfy({
                  $0.isNumber || ("a"..."f").contains($0)
              }), parts.count > 1 else { return base }
        return String(base.dropLast(7))
    }

    /// tick.json 剪掉某净化名函数族的注册值，
    /// 其余原样保留；解析不了返回 nil（调用方
    /// 明示警告不静默改）。
    static func prunedTickJSON(
        _ data: Data, sanitized: String
    ) -> Data? {
        guard let object = try? JSONSerialization
                .jsonObject(with: data) as? [String: Any],
              let values = object["values"] as? [String]
        else { return nil }
        // tick 叠加防线：同名注册去重保序，同一
        // tick 函数被注册两遍会每 tick 双跑叠播
        var seen = Set<String>()
        let kept = values.filter {
            !isFunctionFamilyStem($0, sanitized: sanitized)
                && seen.insert($0).inserted
        }
        var out = object
        out["values"] = kept
        return try? JSONSerialization.data(
            withJSONObject: out,
            options: [.prettyPrinted, .sortedKeys])
    }

    /// 函数文件 stem 是否属于某净化名的函数族：
    /// 本名 / 本名_<6位哈希>，各带可选后缀
    /// _tick/_stop/_sched/_b<桶号>。注入扫描
    /// 同名旧包靠它认亲，不误伤 song2 这类
    /// 只是前缀相同的别的歌。
    static func isFunctionFamilyStem(
        _ stem: String, sanitized: String
    ) -> Bool {
        // 共享调度 stem 永不算单首函数族（防
        // sanitized=batch/batch_<哈希> 的旧歌
        // 误剪合并包共享 tick/sched）。
        if isSharedBatchStem(stem) { return false }
        func stripSuffix(_ value: String) -> String {
            for suffix in ["_tick", "_stop", "_sched"] {
                if value.hasSuffix(suffix) {
                    return String(value.dropLast(suffix.count))
                }
            }
            if let range = value.range(
                of: "_b[0-9]+$", options: .regularExpression) {
                return String(value[..<range.lowerBound])
            }
            return value
        }
        let core = stripSuffix(stem)
        if core == sanitized { return true }
        guard core.hasPrefix(sanitized + "_") else {
            return false
        }
        let hash = core.dropFirst(sanitized.count + 1)
        return hash.count == 6 && hash.allSatisfy {
            $0.isNumber || ("a"..."f").contains($0)
        }
    }

    /// 函数 stem 是否属于工坊自有旧包：包目录
    /// mcw_<函数族>（自定义名 mcw_a6，或默认名
    /// mcw_a6_<6位哈希>）里的同族函数是上次
    /// 注入的自己，重复注入直接替换更新，不算
    /// 重名；外来包同名仍拒绝，防剪别人的函数。
    static func isOwnWorkshopPackStem(
        pack: String, stem: String
    ) -> Bool {
        guard pack.hasPrefix("mcw_") else { return false }
        let packBase = String(pack.dropFirst("mcw_".count))
        // 合并包 mcw_batch_<哈希> 里全部 stem
        // （每首 start/stop/桶 + 共享 tick/sched）
        // 都是自有：重复批量/单首撞合并包走注入
        // 核心的替换/剪段逻辑，不在重名校验里
        // 被自己拦下。
        if isBatchReservedName(packBase),
           packBase != "batch" {
            return true
        }
        return isFunctionFamilyStem(stem, sanitized: packBase)
            || isFunctionFamilyStem(
                stem,
                sanitized: sanitizedStem(ofBase: packBase))
    }

    /// 合并包共享 sched 里每首标记段的注释行
    /// 前缀：单首注入撞合并包时按标记只剪该首
    /// 段、保留其余歌，标记行即段界。
    static let mergedSongMarkerPrefix = "# mcw-song:"

    /// 每玩家一份时钟的计分板目标名（≤16 字符）：
    /// 时钟 mcw_<hash>、播放开关 mcw_<hash>p、
    /// 镜像假持有者 #mcw<hash>（中途加入者同步用）。
    static func clockObjective(functionName base: String) -> String {
        "mcw_" + shortHash(base)
    }

    static func playingObjective(
        functionName base: String
    ) -> String {
        clockObjective(functionName: base) + "p"
    }

    static func clockHolder(functionName base: String) -> String {
        "#mcw" + shortHash(base)
    }

    /// 已停标记目标 mcw_<hash>s：手动 stop 过的
    /// 玩家记 1，tick 的中途加入同步只认 0/无分数
    /// 者，停了不会被下一 tick 自动拉回播放。
    static func seenObjective(functionName base: String) -> String {
        clockObjective(functionName: base) + "s"
    }

    /// 全工坊共享的当前曲目标：start 把全员写成
    /// 本曲 id，其它歌的 tick 因 owner 不匹配自动
    /// 停摆（关开关等效），不用知道其它歌的
    /// 目标名也能清理。stop 只清执行者自己。
    static let ownerObjective = "mcw_owner"

    /// 本曲在共享 owner 目标里的 id（短哈希数值，
    /// 恒非 0，0 表示未在播任何工坊曲）。
    static func ownerId(functionName base: String) -> Int {
        let value = Int(shortHash(base), radix: 16) ?? 0
        return value == 0 ? 1 : value
    }

    /// 包内容身份：对函数文件条目（manifest 除外，
    /// 免循环依赖）做 FNV-1a 64 哈希，UUID 与
    /// 版本随内容派生——内容改了 UUID/版本都变，
    /// 游戏不会把新包当旧包忽略；内容没改则
    /// 完全一致，重复导入不堆包。manifest 与
    /// 双注册三处必须用同一份返回值。
    static func packIdentity(
        base: String,
        entries: [(name: String, data: Data)]
    ) -> (contentHash: String, headerUUID: String,
          moduleUUID: String, version: [Int]) {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        func mix(_ bytes: some Collection<UInt8>) {
            for byte in bytes {
                hash ^= UInt64(byte)
                hash = hash &* 0x0000_0100_0000_01b3
            }
        }
        for entry in entries.sorted(by: { $0.name < $1.name })
        where entry.name != "manifest.json" {
            mix(entry.name.utf8)
            mix([0])
            mix(entry.data)
            mix([0xFF])
        }
        let contentHash = String(
            format: "%016llx", hash)
        // 版本字节安全单调版（27.8.43 P0 a6 未找到）：
        // 大版本 大版本网易不认整包忽略；
        // 改分钟三字节每段≤255，UUID 换 v2 种子
        // 逃已装大版本降级忽略。
        let minutes = max(0, Int(
            Date().timeIntervalSince1970) / 60
            - 26_297_280)
        let version = [(minutes >> 16) & 0xFF,
                       (minutes >> 8) & 0xFF,
                       minutes & 0xFF]
        // UUID 种子带内容哈希：同 base 内容变了
        // UUID 也变，游戏/注册不会把新包当旧包
        // 忽略；旧种子 header:v2:<base> 由注入
        // staleUUID 清理存量注册。
        return (
            contentHash: contentHash,
            headerUUID: stableUUID(
                seed: "header:v2:\(base):\(contentHash)"),
            moduleUUID: stableUUID(
                seed: "module:v2:\(base):\(contentHash)"),
            version: version)
    }

    /// manifest 数据（唯一口径）：header/module
    /// UUID 与版本来自 packIdentity，描述带实际
    /// 语法与生成计数，自检按此核对。
    static func manifestData(
        base: String, report: WCMcGenerationReport,
        identity: (contentHash: String, headerUUID: String,
                   moduleUUID: String, version: [Int])
    ) throws -> Data {
        let description: String =
            "函数播放：/function \(base)"
            + "（\(report.syntax.label)，生成 "
            + "\(report.generatedNoteCount) 音，"
            + "扫描 \(report.scannedNoteCount) 音，"
            + "去重 \(report.deduplicatedSequenceCount) 序列，"
            + "排除 \(report.excludedSequenceCount) 序列/"
            + "\(report.excludedNoteCount) 音，"
            + "非声音丢弃 \(report.nonSoundDroppedCount)，"
            + "音量归零丢弃 "
            + "\(report.droppedZeroVolumeCount)）"
        let header: [String: Any] = [
            "name": "MC音乐工坊 · \(base)",
            "description": description,
            "uuid": identity.headerUUID,
            "version": identity.version,
            "min_engine_version": [1, 16, 0],
        ]
        let modules: [[String: Any]] = [[
            "type": "data",
            "uuid": identity.moduleUUID,
            "version": identity.version,
        ]]
        let manifest: [String: Any] = [
            "format_version": 2,
            "header": header,
            "modules": modules,
        ]
        return try JSONSerialization.data(
            withJSONObject: manifest,
            options: [.prettyPrinted, .sortedKeys])
    }

    /// 合并包 manifest（一份）：描述列全部
    /// /function <base> + 总音符 + 语法，自检
    /// 按此核对；UUID/版本来自 packIdentity
    /// （base=batchBase），min_engine 同单包。
    static func mergedManifestData(
        batchBase: String,
        songs: [(base: String, noteCount: Int)],
        syntax: WCCommandSyntax,
        identity: (contentHash: String, headerUUID: String,
                   moduleUUID: String, version: [Int])
    ) throws -> Data {
        let totalNotes = songs.reduce(0) { $0 + $1.noteCount }
        let listing = songs.map {
            "/function \($0.base)（\($0.noteCount) 音）"
        }.joined(separator: "、")
        let description = "批量函数播放（合并单包共用调度）："
            + listing
            + "（\(syntax.label)，共 \(songs.count) 首，"
            + "生成 \(totalNotes) 音）"
        let header: [String: Any] = [
            "name": "MC音乐工坊 · \(batchBase)",
            "description": description,
            "uuid": identity.headerUUID,
            "version": identity.version,
            "min_engine_version": [1, 16, 0],
        ]
        let modules: [[String: Any]] = [[
            "type": "data",
            "uuid": identity.moduleUUID,
            "version": identity.version,
        ]]
        let manifest: [String: Any] = [
            "format_version": 2,
            "header": header,
            "modules": modules,
        ]
        return try JSONSerialization.data(
            withJSONObject: manifest,
            options: [.prettyPrinted, .sortedKeys])
    }

    /// rawtext JSON（曲名完整转义：引号/反斜杠/换行/
    /// 控制字符全走 JSONSerialization，禁止删字糊弄）。
    static func rawTextJSON(_ text: String) -> String {
        let object: [String: Any] = [
            "rawtext": [["text": text]],
        ]
        guard let data = try? JSONSerialization.data(
            withJSONObject: object, options: [.sortedKeys])
        else { return "{\"rawtext\":[{\"text\":\"\"}]}" }
        return String(decoding: data, as: UTF8.self)
    }

    /// 活动栏曲名净化（唯一口径）：剥 § 格式码
    /// （含 §k 乱码字）、换行/控制字符换空格、
    /// 空格折叠、限长 48 字加省略号。曲名再长
    /// 再怪也只占活动栏一行，不撑爆 titleraw。
    static func displayTitle(_ raw: String) -> String {
        var out = ""
        var skipNext = false
        for ch in raw {
            if skipNext { skipNext = false; continue }
            if ch == "§" { skipNext = true; continue }
            if ch == "\n" || ch == "\r" || ch == "\t"
                || ch.unicodeScalars.allSatisfy({
                    $0.value < 0x20 || $0.value == 0x7F
                }) {
                out.append(" ")
            } else {
                out.append(ch)
            }
        }
        let collapsed = out.split(whereSeparator: {
            $0 == " "
        }).joined(separator: " ")
        if collapsed.count > 48 {
            return String(collapsed.prefix(48)) + "…"
        }
        return collapsed
    }

    /// 注释行安全化（只用于 # 注释，不进命令正文）。
    static func commentSafe(_ text: String) -> String {
        text.replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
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
        var displayName: String
        var sourceSave: String
        var incomingEncryptionState: String
        var commandBlockCount: Int
        /// 实际生成音数（与函数包 playsound 条数一致）。
        var playsoundCount: Int
        var scannedPlaysoundCount: Int
        /// 实际并入生成的序列数。
        var sequenceCount: Int
        var scannedSequenceCount: Int
        var deduplicatedSequenceCount: Int
        var deduplicatedNoteCount: Int
        var excludedSequenceCount: Int
        var excludedNoteCount: Int
        var nonSoundDroppedCount: Int
        var nearDuplicateSequenceCount: Int
        var droppedZeroVolumeCount: Int
        var pitchFoldedCount: Int
        var mergedNoteCount: Int
        /// 实际生成语法（网易旧语法/国际新语法）。
        var syntax: String
        var contentHash: String
        var packUUID: String
        var packVersion: [Int]
        /// 实际生成时长（含摊开拉长）。
        var durationTicks: Int
        var warnings: [String]
        /// 实际生成事件（tick 为摊开后 tick）。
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

    // MARK: 序列选择（去重 / 近重复 / 空间聚类）

    /// 生成报告预览（不打包）：界面音数/时长/函数名
    /// 与实际生成一致，UI 显示与回执共用。
    static func generationReport(
        result: WCMcScanResult, outputName: String,
        syntax: WCCommandSyntax,
        customCommandName: String? = nil
    ) throws -> WCMcGenerationReport {
        if let customCommandName,
           let error = customCommandNameError(
               customCommandName) {
            throw WCError(error)
        }
        return try selectGeneration(
            result: result,
            base: customCommandName
                ?? functionName(outputName: outputName),
            syntax: syntax,
            exactBase: customCommandName != nil).report
    }

    /// 声音名严格校验：只认小写 ASCII
    /// [a-z0-9_.\-:] 且首字字母数字。旧版用
    /// CharacterSet.alphanumerics，中文/大写
    /// 声音名也放行，进游戏是无效命令。
    /// 解析层已小写化，这里只验不改。
    private static func isValidSoundName(_ sound: String) -> Bool {
        guard let first = sound.unicodeScalars.first,
              (97...122).contains(first.value)
                  || (48...57).contains(first.value)
        else { return false }
        return sound.unicodeScalars.allSatisfy {
            (97...122).contains($0.value)
                || (48...57).contains($0.value)
                || $0 == "_" || $0 == "-" || $0 == "."
                || $0 == ":"
        }
    }

    private static func formatCommandNumber(_ value: Double) -> String {
        let safe = value.isFinite ? value : 0
        var text = String(
            format: "%.6g",
            locale: Locale(identifier: "en_US_POSIX"), safe)
        if text.contains(".") && !text.contains("e")
            && !text.contains("E") {
            while text.hasSuffix("0") { text.removeLast() }
            if text.hasSuffix(".") { text.removeLast() }
        }
        return text.isEmpty ? "0" : text
    }

    /// 单份发声命令正文：只播给自己（@s），minvol
    /// 与 vol 相同，离开声源范围也能听全。
    static func normalizedPlaysoundCommand(
        sound: String, volume: Double, pitch: Double
    ) -> String {
        let vol = min(max(volume.isFinite ? volume : 1, 0), 1)
        // 音高全音域直写不折叠，仅超基岩域
        // 256 钳顶（与选曲路 sanitizedPitch 同式）。
        let pit = WCEngine.sanitizedPitch(
            pitch.isFinite ? pitch : 1)
        return "playsound \(sound) @s ~ ~ ~ "
            + "\(formatCommandNumber(vol)) "
            + "\(formatCommandNumber(pit)) "
            + "\(formatCommandNumber(vol))"
    }

    /// 24/tick 摊开不删音（不级联版）：先按
    /// 优先级（音量大/音高高=主音优先，伴奏
    /// 降级）把每 tick 头 24 音钉在原 tick，
    /// 超限的伴奏音再顺延到后面有空位的 tick，
    /// 绝不挤走后面 tick 原本的音——旧版贪心
    /// 顺延会级联漂移，整段节奏越拖越偏。
    /// priorities 与 ticks 等长（大者优先），
    /// 返回每音实际 tick + 移位统计。
    static func spreadTicksPrioritized(
        _ ticks: [Int], priorities: [Double]
    ) throws -> (assigned: [Int], moved: Int,
                 maxShift: Int) {
        var assigned = [Int](repeating: 0, count: ticks.count)
        var occupancy: [Int: Int] = [:]
        // 第一遍：每 tick 按优先级钉头 24 音
        var byTick: [Int: [Int]] = [:]
        for (i, tick) in ticks.enumerated() {
            let t = max(0, tick)
            guard t <= maxFunctionDurationTicks else {
                throw WCError("曲目时长 \(t) tick 超过"
                    + "函数包上限 \(maxFunctionDurationTicks) "
                    + "tick，已拒绝生成。")
            }
            byTick[t, default: []].append(i)
        }
        var overflow: [Int] = []
        for (tick, indices) in byTick {
            let ranked = indices.sorted { a, b in
                let pa = a < priorities.count
                    ? priorities[a] : 0
                let pb = b < priorities.count
                    ? priorities[b] : 0
                if pa != pb { return pa > pb }
                return a < b
            }
            for (rank, i) in ranked.enumerated() {
                if rank < maxNotesPerTick {
                    assigned[i] = tick
                    occupancy[tick, default: 0] += 1
                } else {
                    overflow.append(i)
                }
            }
        }
        // 第二遍：超限音按原 tick/优先级顺延到
        // 最早空位（指针单调推进，不回头挤人）。
        overflow.sort { a, b in
            if ticks[a] != ticks[b] {
                return ticks[a] < ticks[b]
            }
            let pa = a < priorities.count ? priorities[a] : 0
            let pb = b < priorities.count ? priorities[b] : 0
            if pa != pb { return pa > pb }
            return a < b
        }
        var moved = 0
        var maxShift = 0
        var pointer = 0
        for i in overflow {
            var t = max(pointer, max(0, ticks[i]) + 1)
            while occupancy[t, default: 0] >= maxNotesPerTick {
                t += 1
                guard t <= maxFunctionDurationTicks else {
                    throw WCError("曲目过长或同刻音符过多，"
                        + "摊开后超过函数包时长上限，"
                        + "已拒绝生成。")
                }
            }
            guard t <= maxFunctionDurationTicks else {
                throw WCError("曲目过长或同刻音符过多，"
                    + "摊开后超过函数包时长上限，"
                    + "已拒绝生成。")
            }
            occupancy[t, default: 0] += 1
            assigned[i] = t
            pointer = t
            moved += 1
            maxShift = max(maxShift, t - max(0, ticks[i]))
        }
        return (assigned, moved, maxShift)
    }

    /// 摊开量大警告（移位多/顺延久/时长拉长
    /// 任一达标）：明说数字，不让用户听感
    /// 偏移了还以为是原曲。未达标返回 nil。
    static func spreadWarning(
        moved: Int, maxShift: Int, noteCount: Int,
        duration: Int, originalDuration: Int
    ) -> String? {
        guard moved > 0 else { return nil }
        let extensionTicks = duration - originalDuration
        let large = maxShift >= 20
            || moved >= max(100, noteCount / 10)
            || extensionTicks >= 20
        if large {
            return "摊开量大：同 tick 超过 "
                + "\(maxNotesPerTick) 音，\(moved) 音"
                + "顺延（最大顺延 \(maxShift) tick，"
                + "约 \(String(format: "%.1f", Double(maxShift) / 20.0)) 秒），"
                + "主音保留原 tick、伴奏优先顺延，"
                + "时长 \(duration) tick，节奏可能"
                + "听感偏移，不删音。"
        }
        return "同 tick 超过 \(maxNotesPerTick) 音"
            + "已顺延摊开不删音（\(moved) 音移位，"
            + "最大顺延 \(maxShift) tick），时长 "
            + "\(duration) tick。"
    }

    /// 序列语义：精确重复去重；近重复备份
    /// （(tick,sound,pitch) Jaccard>=0.9）保留音多者；
    /// 其余按空间包围盒聚类（各向扩 32 相交同簇），
    /// 主簇=音数*(时长+1) 最大者，簇内全部合并
    /// （并行轨不丢），簇外排除。全部丢弃/排除计数
    /// 进报告。返回实际生成事件（已摊开）与报告。
    private static func selectGeneration(
        result: WCMcScanResult, base: String,
        syntax: WCCommandSyntax,
        exactBase: Bool = false
    ) throws -> (events: [WCMcPlaysoundEvent],
                 report: WCMcGenerationReport) {
        struct Group {
            var id: Int
            var events: [WCMcPlaysoundEvent]
        }
        struct NoteKey: Hashable {
            var tick: Int
            var sound: String
            var pitchBits: UInt64
            var volumeBits: UInt64
        }
        struct TripleKey: Hashable {
            var tick: Int
            var sound: String
            var pitchBits: UInt64
        }
        let scannedNoteCount = result.events.count
        var invalidSoundCount = 0
        var droppedZeroVolumeCount = 0
        var groups: [Group] = []
        let bySequence = Dictionary(
            grouping: result.events, by: \.sequence)
        for id in bySequence.keys.sorted() {
            var valid: [WCMcPlaysoundEvent] = []
            for event in bySequence[id] ?? [] {
                let parsed = parsePlaysound(event.command)
                let sound = isValidSoundName(event.sound)
                    ? event.sound : parsed.sound
                guard isValidSoundName(sound) else {
                    invalidSoundCount += 1
                    continue
                }
                let volume = min(
                    max(event.volume ?? parsed.volume ?? 1, 0),
                    1) * 0.6
                // 音量归零的音不生成，计数进报告，
                // 不写 vol=0 的假发声行充数。
                guard volume > 0 else {
                    droppedZeroVolumeCount += 1
                    continue
                }
                // 先保留原音高（去重键用原值，
                // 计数只数最终生成音，见 included 处）；
                // 命令正文直写原音高。
                let rawPitch = event.pitch ?? parsed.pitch ?? 1
                let pitch = rawPitch.isFinite && rawPitch > 0
                    ? rawPitch : 1
                var normalized = event
                normalized.tick = min(
                    max(event.tick, 0), maxTickMagnitude)
                normalized.sound = sound
                normalized.volume = volume
                normalized.pitch = pitch
                normalized.command = normalizedPlaysoundCommand(
                    sound: sound, volume: volume, pitch: pitch)
                valid.append(normalized)
            }
            groups.append(Group(id: id, events: valid))
        }
        var deduplicatedSequenceCount = 0
        var deduplicatedNoteCount = 0
        var nearDuplicateSequenceCount = 0
        var excludedSequenceCount = max(
            0, result.sequenceCount - groups.count)
        var excludedNoteCount = 0

        // 无有效声音的序列直接排除（声音名坏的已计数）。
        var candidates: [Group] = []
        for group in groups {
            if group.events.isEmpty {
                excludedSequenceCount += 1
            } else {
                candidates.append(group)
            }
        }

        // 精确重复：(tick,sound,pitch,vol) 多重集相同。
        var seenExact: [[NoteKey]: Int] = [:]
        var exactKept: [Group] = []
        for group in candidates {
            let key = group.events.map {
                NoteKey(
                    tick: $0.tick, sound: $0.sound,
                    pitchBits: WCEngine.sanitizedPitch($0.pitch ?? 1).bitPattern,
                    volumeBits: ($0.volume ?? 0).bitPattern)
            }.sorted {
                ($0.tick, $0.sound, $0.pitchBits, $0.volumeBits)
                    < ($1.tick, $1.sound, $1.pitchBits,
                       $1.volumeBits)
            }
            if seenExact[key] != nil {
                deduplicatedSequenceCount += 1
                deduplicatedNoteCount += group.events.count
            } else {
                seenExact[key] = group.id
                exactKept.append(group)
            }
        }

        // 近重复备份：音多者先保留，与已保留者
        // Jaccard>=0.9 的后到者去重。前缀过滤避免
        // 序列很多时两两全比。
        let tokenSets: [Set<TripleKey>] = exactKept.map { group in
            Set(group.events.map {
                TripleKey(
                    tick: $0.tick, sound: $0.sound,
                    pitchBits: WCEngine.sanitizedPitch($0.pitch ?? 1).bitPattern)
            })
        }
        var tokenFrequency: [TripleKey: Int] = [:]
        for set in tokenSets {
            for token in set {
                tokenFrequency[token, default: 0] += 1
            }
        }
        func prefixTokens(_ set: Set<TripleKey>) -> [TripleKey] {
            let ordered = set.sorted {
                let fa = tokenFrequency[$0] ?? 0
                let fb = tokenFrequency[$1] ?? 0
                if fa != fb { return fa < fb }
                return ($0.tick, $0.sound, $0.pitchBits)
                    < ($1.tick, $1.sound, $1.pitchBits)
            }
            let keep = set.count
                - Int((Double(set.count) * 0.9).rounded(.up)) + 1
            return Array(ordered.prefix(max(1, keep)))
        }
        let order = exactKept.indices.sorted {
            if exactKept[$0].events.count
                != exactKept[$1].events.count {
                return exactKept[$0].events.count
                    > exactKept[$1].events.count
            }
            return exactKept[$0].id < exactKept[$1].id
        }
        var retained: [Int] = []
        var prefixIndex: [TripleKey: [Int]] = [:]
        for index in order {
            let set = tokenSets[index]
            var rivals = Set<Int>()
            for token in prefixTokens(set) {
                for rival in prefixIndex[token] ?? [] {
                    rivals.insert(rival)
                }
            }
            var isNearDuplicate = false
            for rival in rivals {
                let other = tokenSets[rival]
                let smaller = min(set.count, other.count)
                let larger = max(set.count, other.count)
                guard smaller * 10 >= larger * 9 else { continue }
                let intersection = set.count <= other.count
                    ? set.filter { other.contains($0) }.count
                    : other.filter { set.contains($0) }.count
                let union = set.count + other.count - intersection
                if union > 0, intersection * 10 >= union * 9 {
                    isNearDuplicate = true
                    break
                }
            }
            if isNearDuplicate {
                nearDuplicateSequenceCount += 1
                deduplicatedSequenceCount += 1
                deduplicatedNoteCount += exactKept[index]
                    .events.count
            } else {
                retained.append(index)
                for token in prefixTokens(set) {
                    prefixIndex[token, default: []].append(index)
                }
            }
        }
        let keptGroups = retained.map { exactKept[$0] }

        // 空间聚类：包围盒各向扩 32 相交为同簇
        // （等价于各轴间隙<=64），并查集 + x 轴扫描。
        var parent = Array(keptGroups.indices)
        func find(_ i: Int) -> Int {
            var root = i
            while parent[root] != root { root = parent[root] }
            var current = i
            while parent[current] != root {
                let next = parent[current]
                parent[current] = root
                current = next
            }
            return root
        }
        func union(_ a: Int, _ b: Int) {
            let ra = find(a)
            let rb = find(b)
            if ra != rb { parent[max(ra, rb)] = min(ra, rb) }
        }
        struct Box {
            var dim: Int
            var minX: Int64; var maxX: Int64
            var minY: Int64; var maxY: Int64
            var minZ: Int64; var maxZ: Int64
        }
        let boxes: [Box] = keptGroups.map { group in
            Box(
                dim: group.events.first?.dimension ?? 0,
                minX: Int64(group.events.map(\.x).min() ?? 0),
                maxX: Int64(group.events.map(\.x).max() ?? 0),
                minY: Int64(group.events.map(\.y).min() ?? 0),
                maxY: Int64(group.events.map(\.y).max() ?? 0),
                minZ: Int64(group.events.map(\.z).min() ?? 0),
                maxZ: Int64(group.events.map(\.z).max() ?? 0))
        }
        func intersects(_ a: Box, _ b: Box) -> Bool {
            // 不同维度永不同簇（同坐标异维度不是
            // 并行轨，是两首/两处音乐）。
            a.dim == b.dim
                && a.minX - 32 <= b.maxX + 32
                && b.minX - 32 <= a.maxX + 32
                && a.minY - 32 <= b.maxY + 32
                && b.minY - 32 <= a.maxY + 32
                && a.minZ - 32 <= b.maxZ + 32
                && b.minZ - 32 <= a.maxZ + 32
        }
        var active: [Int] = []
        for index in keptGroups.indices.sorted(by: {
            boxes[$0].minX < boxes[$1].minX
        }) {
            active.removeAll {
                boxes[$0].maxX + 64 < boxes[index].minX
            }
            var matchedRoots = Set<Int>()
            for other in active {
                let root = find(other)
                if matchedRoots.contains(root) { continue }
                if intersects(boxes[index], boxes[other]) {
                    matchedRoots.insert(root)
                    union(index, other)
                }
            }
            active.append(index)
        }
        var clusters: [Int: [Int]] = [:]
        for index in keptGroups.indices {
            clusters[find(index), default: []].append(index)
        }
        func clusterScore(_ members: [Int]) -> Int64 {
            let notes = members.reduce(0) {
                $0 + keptGroups[$1].events.count
            }
            let duration = members.flatMap {
                keptGroups[$0].events.map(\.tick)
            }.max() ?? 0
            return Int64(notes) * (Int64(duration) + 1)
        }
        let mainMembers = clusters.values.max { a, b in
            let sa = clusterScore(a)
            let sb = clusterScore(b)
            if sa != sb { return sa < sb }
            let na = a.reduce(0) { $0 + keptGroups[$1].events.count }
            let nb = b.reduce(0) { $0 + keptGroups[$1].events.count }
            if na != nb { return na < nb }
            let da = a.flatMap {
                keptGroups[$0].events.map(\.tick)
            }.max() ?? 0
            let db = b.flatMap {
                keptGroups[$0].events.map(\.tick)
            }.max() ?? 0
            if da != db { return da < db }
            return (a.map { keptGroups[$0].id }.min() ?? 0)
                > (b.map { keptGroups[$0].id }.min() ?? 0)
        } ?? []
        let mainSet = Set(mainMembers)
        var included: [WCMcPlaysoundEvent] = []
        for index in keptGroups.indices {
            if mainSet.contains(index) {
                included.append(contentsOf: keptGroups[index].events)
            } else {
                excludedSequenceCount += 1
                excludedNoteCount += keptGroups[index].events.count
            }
        }
        included.sort { a, b in
            if a.tick != b.tick { return a.tick < b.tick }
            if a.sequence != b.sequence {
                return a.sequence < b.sequence
            }
            if a.x != b.x { return a.x < b.x }
            if a.y != b.y { return a.y < b.y }
            if a.z != b.z { return a.z < b.z }
            if a.sound != b.sound { return a.sound < b.sound }
            return (a.pitch ?? 1) < (b.pitch ?? 1)
        }
        // 同 tick 同声同音高合并（并行轨同音
        // 只播一份，增益相加 Σv 合并音量）：
        // 不合并会叠音爆音、还白占 24/tick 名额
        // 把真音挤去顺延。选曲路径 dedupCommands
        // 早已合并，扫描路径此前漏了。
        struct MergeKey: Hashable {
            var tick: Int; var sound: String
            var pitchBits: UInt64
        }
        var mergeIndex: [MergeKey: Int] = [:]
        var mergeEnergy: [Double] = []
        var merged: [WCMcPlaysoundEvent] = []
        var mergedNoteCount = 0
        for event in included {
            let key = MergeKey(
                tick: event.tick, sound: event.sound,
                pitchBits: WCEngine.sanitizedPitch(
                    event.pitch ?? 1).bitPattern)
            let vol = event.volume ?? 0
            if let at = mergeIndex[key] {
                mergeEnergy[at] += vol
                mergedNoteCount += 1
            } else {
                mergeIndex[key] = merged.count
                mergeEnergy.append(vol)
                merged.append(event)
            }
        }
        for index in merged.indices
        where mergeEnergy[index] > 0 {
            let vol = min(1.0, mergeEnergy[index])
            merged[index].volume = vol
            merged[index].command = normalizedPlaysoundCommand(
                sound: merged[index].sound, volume: vol,
                pitch: merged[index].pitch ?? 1)
        }
        included = merged
        let lastNoteTick = included.map(\.tick).max() ?? 0
        // 摊开优先级：音量大优先、音高高优先
        // （主旋律钉原 tick，伴奏降级顺延）。
        let spread = try spreadTicksPrioritized(
            included.map(\.tick),
            priorities: included.map {
                ($0.volume ?? 0) * 10
                    + min(WCEngine.sanitizedPitch(
                        $0.pitch ?? 1), 2.0)
            })
        for index in included.indices {
            included[index].tick = spread.assigned[index]
        }
        included.sort { a, b in
            if a.tick != b.tick { return a.tick < b.tick }
            if a.sound != b.sound { return a.sound < b.sound }
            return (a.pitch ?? 1) < (b.pitch ?? 1)
        }
        // 时长取 max(摊开后最后音, 原曲时长)：
        // 尾部静默/延音段不截尾，活动栏 100%
        // 与播放结束落在原曲真正的结尾。
        let spreadEnd = included.map(\.tick).max() ?? 0
        let originalDuration = max(
            0, result.durationTicks)
        guard originalDuration
                <= maxFunctionDurationTicks else {
            throw WCError("原曲时长 \(originalDuration) tick "
                + "超过函数包上限 "
                + "\(maxFunctionDurationTicks) tick，"
                + "已拒绝生成。")
        }
        let duration = max(spreadEnd, originalDuration)
        // 超域钳顶计数只数实际生成音；节拍表
        // 音高与包内命令一致（全音域原值）。
        var pitchFoldedCount = 0
        for index in included.indices {
            let rawPitch = included[index].pitch ?? 1
            if rawPitch > 256.0 {
                pitchFoldedCount += 1
            }
            included[index].pitch =
                WCEngine.sanitizedPitch(rawPitch)
        }
        let nonSoundDroppedCount = result.nonSoundCount
            + invalidSoundCount
        var warnings: [String] = []
        if deduplicatedSequenceCount > 0 {
            warnings.append("去重 \(deduplicatedSequenceCount) "
                + "段重复/备份序列（\(deduplicatedNoteCount) 音，"
                + "其中近重复 Jaccard>=0.9 "
                + "\(nearDuplicateSequenceCount) 段），"
                + "只播一份。")
        }
        if droppedZeroVolumeCount > 0 {
            warnings.append("丢弃音量归零 "
                + "\(droppedZeroVolumeCount) 音（不发声）。")
        }
        if pitchFoldedCount > 0 {
            warnings.append("\(pitchFoldedCount) 音音高超出 "
                + "256，已钳到 256。")
        }
        if excludedSequenceCount > 0 {
            warnings.append("排除主簇外 \(excludedSequenceCount) "
                + "段序列（\(excludedNoteCount) 音），"
                + "不与主曲叠播。")
        }
        if nonSoundDroppedCount > 0 {
            warnings.append("丢弃非声音命令 "
                + "\(nonSoundDroppedCount) 条。")
        }
        if mergedNoteCount > 0 {
            warnings.append("同 tick 同音合并 "
                + "\(mergedNoteCount) 音（只播一份"
                + "不叠音）。")
        }
        if let warning = spreadWarning(
            moved: spread.moved, maxShift: spread.maxShift,
            noteCount: included.count,
            duration: spreadEnd,
            originalDuration: lastNoteTick) {
            warnings.append(warning)
        }
        if originalDuration > spreadEnd {
            warnings.append("原曲时长 \(originalDuration) "
                + "tick 长于最后音 \(spreadEnd) tick，"
                + "尾部静默保留不截尾。")
        }
        // 实际函数名带内容短哈希（同名跨包不并存）
        var signature = syntax.label + "|\(duration)|"
        for event in included {
            signature += "\(event.tick)|\(event.sound)|"
                + formatCommandNumber(event.volume ?? 0)
                + "|"
                + formatCommandNumber(event.pitch ?? 1)
                + ";"
        }
        let actualBase = exactBase ? base : contentBase(
            sanitized: base, signature: signature)
        let report = WCMcGenerationReport(
            generatedNoteCount: included.count,
            scannedNoteCount: scannedNoteCount,
            deduplicatedSequenceCount: deduplicatedSequenceCount,
            deduplicatedNoteCount: deduplicatedNoteCount,
            excludedSequenceCount: excludedSequenceCount,
            excludedNoteCount: excludedNoteCount,
            nonSoundDroppedCount: nonSoundDroppedCount,
            durationTicks: duration,
            functionName: actualBase,
            includedSequenceCount: mainMembers.count,
            warnings: warnings,
            syntax: syntax,
            nearDuplicateSequenceCount:
                nearDuplicateSequenceCount,
            droppedZeroVolumeCount: droppedZeroVolumeCount,
            pitchFoldedCount: pitchFoldedCount,
            mergedNoteCount: mergedNoteCount,
            flattenedIncludedCount: mainMembers.filter {
                result.flattenedSequenceIDs.contains(
                    keptGroups[$0].id)
            }.count)
        return (included, report)
    }

    // MARK: 启动 / 停止 / 活动栏（单份时钟统一口径）

    static func mmss(_ ticks: Int) -> String {
        let sec = max(0, ticks) / 20
        return String(format: "%d:%02d", sec / 60, sec % 60)
    }

    /// 活动栏两行：♪原曲名 / 进度条 pct% 剩余 / 共。
    static func activityBarText(
        title: String, tick: Int, duration: Int
    ) -> String {
        let pct = duration > 0
            ? min(100, max(0, tick) * 100 / duration) : 100
        let filled = pct / 5
        let bar = String(repeating: "█", count: filled)
            + String(repeating: "░", count: 20 - filled)
        return "♪ \(displayTitle(title))\n\(bar) \(pct)% "
            + "剩余 \(mmss(duration - tick)) / "
            + "共 \(mmss(duration))"
    }

    /// 启动函数：先清理其它歌（stopsound @a 停掉
    /// 正在响的音、共享 owner 改写成本曲使其它歌
    /// tick 自动停摆=关开关等效），再建目标、开
    /// 命令链上限、全员时钟 -1 开开关清已停标记、
    /// 假持有者时钟 -1、提示开始与停止指令。
    /// scoreboard/stopsound/tellraw 两语法同形，
    /// 语法差异只在 tick/桶的 execute 包装。
    /// sharedObjectiveBase 非空=合并包：clock/
    /// playing/seen/holder 由 batchBase 派生全批
    /// 共用，owner 仍是本首 ownerId(base)，靠
    /// 共享 mcw_owner 区分当前歌；行口径与
    /// 单包逐字一致。
    static func functionStartText(
        base: String, displayName: String,
        report: WCMcGenerationReport,
        extraComments: [String] = [],
        sharedObjectiveBase: String? = nil
    ) -> String {
        let objectiveBase = sharedObjectiveBase ?? base
        let clock = clockObjective(
            functionName: objectiveBase)
        let playing = playingObjective(
            functionName: objectiveBase)
        let seen = seenObjective(
            functionName: objectiveBase)
        let holder = clockHolder(
            functionName: objectiveBase)
        let owner = ownerId(functionName: base)
        let cleanTitle = displayTitle(displayName)
        let title = cleanTitle.isEmpty ? base : cleanTitle
        var lines = [
            "# \(commentSafe(base)) 启动：/function \(base)"
                + "（\(report.syntax.label)）",
        ]
        lines.append(contentsOf: extraComments.map {
            "# " + commentSafe($0)
        })
        lines.append(
            "# 生成 \(report.generatedNoteCount) 音"
            + "（扫描 \(report.scannedNoteCount) 音，"
            + "去重 \(report.deduplicatedSequenceCount) 序列，"
            + "排除 \(report.excludedSequenceCount) 序列/"
            + "\(report.excludedNoteCount) 音，"
            + "非声音丢弃 \(report.nonSoundDroppedCount)，"
            + "音量归零丢弃 \(report.droppedZeroVolumeCount)）"
            + " · 时长 \(report.durationTicks) tick"
            + " · 停止：/function \(base)_stop")
        lines.append(contentsOf: [
            "scoreboard objectives add \(clock) dummy",
            "scoreboard objectives add \(playing) dummy",
            "scoreboard objectives add \(seen) dummy",
            "scoreboard objectives add \(ownerObjective) dummy",
            "gamerule maxcommandchainlength 1000000",
            "gamerule functioncommandlimit 1000000",
            // 先清理其它歌：停掉正在响的音，owner
            // 改写后其它歌 tick 不再推进/发声。
            "stopsound @a",
            "scoreboard players set @a \(clock) -1",
            "scoreboard players set @a \(playing) 1",
            "scoreboard players set @a \(seen) 0",
            "scoreboard players set @a \(ownerObjective) \(owner)",
            "scoreboard players set \(holder) \(clock) -1",
            "tellraw @a " + rawTextJSON(
                "♪ \(title) 开始播放，停止："
                + "/function \(base)_stop"),
        ])
        return lines.joined(separator: "\n") + "\n"
    }

    /// 停止函数：只停执行者自己（关自己的开关、
    /// 记已停标记防 tick 拉回、清 owner、停自己
    /// 的音），其他人继续听，绝不 @a 全停。
    /// 合并包 seen 共用：已停标记写本首
    /// ownerId（不是 1），共享 sched 的
    /// seen-reset 只清别首的标记、本首保留，
    /// 停了不会被中途加入同步拉回。
    static func functionStopText(
        base: String,
        sharedObjectiveBase: String? = nil
    ) -> String {
        let objectiveBase = sharedObjectiveBase ?? base
        let seenValue = sharedObjectiveBase == nil
            ? 1 : ownerId(functionName: base)
        return [
            "# \(commentSafe(base)) 停止（只停执行者）",
            "scoreboard players set @s "
                + "\(playingObjective(functionName: objectiveBase)) 0",
            "scoreboard players set @s "
                + "\(seenObjective(functionName: objectiveBase)) \(seenValue)",
            "scoreboard players set @s \(ownerObjective) 0",
            "stopsound @s",
        ].joined(separator: "\n") + "\n"
    }

    /// execute 包装（语法分流唯一处）：
    /// - 网易旧语法：execute <选择器> ~ ~ ~ <命令>
    ///   （桶内 @s 形式带 ~ ~1.62 ~ 抬到眼高）。
    /// - 国际新语法：execute as <选择器> at @s
    ///   positioned ~ ~1.62 ~ run <命令>；
    ///   无定位需求时 execute as <选择器> run。
    static func executeWrap(
        syntax: WCCommandSyntax, selector: String,
        atEyeHeight: Bool, command: String,
        sourceHeight: Double? = nil
    ) -> String {
        // atEyeHeight=发声行：声源抬到头顶上方
        // （眼高+3*vol）防移动声像左右摆；
        // 未给高度时按 vol=1 的 4.62。
        let height = WCEngine.sourceHeightText(
            volume: sourceHeight.map {
                ($0 - 1.62) / 3.0
            } ?? 1.0)
        switch syntax {
        case .netease:
            return "execute \(selector) "
                + (atEyeHeight ? "~ ~\(height) ~ " : "~ ~ ~ ")
                + command
        case .international:
            return atEyeHeight
                ? "execute as \(selector) at @s "
                    + "positioned ~ ~\(height) ~ run " + command
                : "execute as \(selector) run " + command
        }
    }

    /// 分桶调度（单份时钟，27.8.23 合并）：按行数
    /// 动态分桶，每桶最多 2000 行（音符+活动栏）。
    /// 基岩/网易 functionCommandLimit 上限 10000，
    /// 单次调用含子函数全算：整曲塞一个文件时
    /// >10000 音会被截断丢音，且每 tick 全量求值
    /// 上万行选择器必卡。2000 行/桶时每 tick 求值
    /// 约 2000+调度行，远低于上限；几百桶并到
    /// ceil(总行数/2000) 桶。tick.json
    /// 常驻的 <base>_tick 只做单行门控 dispatch
    /// （有人在播本曲才进 <base>_sched），没播时
    /// 每 tick 只求值四行目标初始化+一行门控，
    /// 不再全量求值上百行 dispatch 拖慢世界；
    /// sched 顺序：初始化分数 -> 中途加入者同步（已停
    /// 标记 seen=1 者不拉回）-> 假持有者镜像 +1
    /// -> 全员时钟差值同步到镜像（断线重进时钟
    /// 落后多少补多少）-> 按桶 dispatch -> 播完
    /// 关开关。dispatch 两语法都只触发一次：
    /// 网易 execute @a[…] 逐人进桶、桶内 @s 发声；
    /// 国际 execute as @a[…,c=1] 单次进桶、桶内
    /// execute as @a[scores=…] at @s positioned
    /// ~ ~1.62 ~ run 逐人发声。任一写法每人只听
    /// 一份，禁止 playsound @a 叠份。
    /// 事件须已按 24/tick 密度限幅摊开且音量>0
    /// （调用方 selectGeneration/选曲去重负责并
    /// 计数进报告）；这里发现超限/归零/坏声音名
    /// 直接抛错，绝不静默删音让报告对不上。
    /// 每桶行数：无曲目信息时的默认 4000；有曲目时
    /// 按播放复杂度自动建议（recommendedSplit）。
    /// 执行模型：每 tick 调度只进当前桶，但桶内每行
    /// 都带 clock 精确门控逐行求值，调度文件每 tick
    /// 还要扫全部桶的 dispatch 行——每 tick 求值量
    /// 约 = 单桶行数 + 桶数，整曲求值量约 =
    /// 时长 tick ×（单桶行数 + 桶数）。桶越小每 tick
    /// 越轻但文件越多、首次加载越慢；自动建议在
    /// 全部档位里按两者总成本取最优，不再固定 4000
    /// （小歌 4000 一桶到底，每 tick 白扫整曲）。
    /// 可调 10...9000（27.8.33 极限档）：极细
    /// 10 行/桶播放每 tick 最轻、文件最多；极粗
    /// 9000 行/桶文件最少，仍留 functionCommandLimit
    /// 10000 调度余量，不再往上顶满。
    static let recommendedBucketLineCap = 4000
    static let bucketLineCapRange = 10...9000
    /// 可选档位（极限档，27.8.33）：极细
    /// 10/25/50、常规档、极粗 9000，
    /// 共 16 档；滑杆另可 10 步进微调。极限档
    /// 是给用户自己选的，不藏不拦，只在警告里
    /// 把代价说清（极细文件多加载慢、极粗每
    /// tick 整桶求值重）。
    static let bucketLineCapOptions = [
        10, 25, 50, 100, 200, 300, 500, 750,
        1000, 1500, 2000, 3000, 4000, 6000,
        8000, 9000,
    ]

    /// 档位 chip 文案：两端极限档带标记，
    /// 自动建议档带「荐」，每档标该档约多少
    /// 文件、播放每 tick 约翻多少行（单桶
    /// 最多行 + 调度桶数），选之前账算清。
    static func bucketLineCapLabel(
        _ option: Int, recommendedCap: Int,
        fileCount: Int, evalPerTick: Int
    ) -> String {
        var label = "\(option)"
        if option == 10 { label += " 极细" }
        if option == 9000 { label += " 极粗" }
        if option == recommendedCap {
            label += " 荐"
        }
        label += " · \(fileCount)文件"
            + " · 每刻\(evalPerTick)行"
        return label
    }

    struct SplitRecommendation: Equatable {
        var cap: Int
        /// 总执行行数（音符 + 活动栏，每行实际
        /// 执行一次；求值次数远多于执行次数）。
        var totalLines: Int
        var avgNotesPerTick: Double
        var peakNotesPerTick: Int
        /// 建议档下每 tick 约求值行数
        /// （单桶最多行 + 调度 dispatch 桶数）。
        var evalPerTick: Int
        var bucketCount: Int
        var fileCount: Int
        var reason: String
    }

    /// 按播放复杂度自动建议每桶行数：输入总执行
    /// 次数（音数+活动栏）、时长、每 tick 分布
    /// （平均/峰值密度），逐档模拟拆分，成本 =
    /// 时长 ×（单桶行数 + 桶数）+ 每文件加载
    /// 折算 3000 次求值 × 文件数，取成本最低档；
    /// 同成本取文件更少的大档。
    static func recommendedSplit(
        noteCount: Int, durationTicks: Int,
        tickCounts: [Int] = []
    ) -> SplitRecommendation {
        // 无歌零值（0 音 0 时长）恒默认 4000：
        // 旧版各档成本全等、<= 取最后一档，
        // 没选歌先误荐 9000 极粗并被自动应用。
        // 与安卓同口径，选歌后才按复杂度荐档。
        if max(noteCount, 0) == 0,
           max(durationTicks, 0) == 0,
           tickCounts.allSatisfy({ $0 <= 0 }) {
            let split = splitEstimate(
                noteCount: 0, durationTicks: 0,
                bucketLineCap: recommendedBucketLineCap)
            return SplitRecommendation(
                cap: recommendedBucketLineCap,
                totalLines: split.totalLines,
                avgNotesPerTick: 0,
                peakNotesPerTick: 0,
                evalPerTick: split.maxBucketLines
                    + split.bucketCount,
                bucketCount: split.bucketCount,
                fileCount: split.fileCount,
                reason: "还没选歌，先按默认每桶 "
                    + "\(recommendedBucketLineCap) 行；"
                    + "选歌后按这首歌的复杂度自动建议。")
        }
        let duration = max(durationTicks, 1)
        let avg = Double(max(noteCount, 0))
            / Double(duration)
        let peak = tickCounts.max()
            ?? max(1, Int(avg.rounded(.up)))
        var best: (cap: Int, split: SplitEstimate,
                   cost: Double)?
        for cap in bucketLineCapOptions {
            // 极小歌（≤100 音）自动档下限 100，与安卓同口径
            if noteCount >= 1, noteCount <= 100, cap < 100 {
                continue
            }
            let split = splitEstimate(
                noteCount: noteCount,
                durationTicks: durationTicks,
                tickCounts: tickCounts,
                bucketLineCap: cap)
            let cost = Double(duration)
                * Double(split.maxBucketLines
                    + split.bucketCount)
                + 3000 * Double(split.fileCount)
            // 同成本仅文件更少才取大档：极小歌
            // 全档同文件数时不再一路 tie 到
            // 9000 极粗（与安卓同口径）
            if best == nil || cost < best!.cost
                || (cost == best!.cost
                    && split.fileCount
                        < best!.split.fileCount) {
                best = (cap, split, cost)
            }
        }
        let chosen = best!
        let evalPerTick = chosen.split.maxBucketLines
            + chosen.split.bucketCount
        let avgText = String(
            format: "%.2f", avg)
        let reason = "自动建议每桶 \(chosen.cap) 行："
            + "共 \(chosen.split.totalLines) 行执行 · "
            + "平均 \(avgText) 音/tick · "
            + "峰值 \(peak) 音/tick，每 tick 约求值 "
            + "\(evalPerTick) 行、约 "
            + "\(chosen.split.fileCount) 个文件。"
            + "桶越小每 tick 越轻、文件越多加载越慢，"
            + "已按总成本取最优。"
        return SplitRecommendation(
            cap: chosen.cap,
            totalLines: chosen.split.totalLines,
            avgNotesPerTick: avg,
            peakNotesPerTick: peak,
            evalPerTick: evalPerTick,
            bucketCount: chosen.split.bucketCount,
            fileCount: chosen.split.fileCount,
            reason: reason)
    }

    /// 拆分三档智能（27.8.42，与安卓同口径）：
    /// 均衡 = recommendedSplit 成本最优档；
    /// 更少文件 = 每刻求值 ≤2×均衡 的候选档中
    /// 文件最少（同文件取每刻更小）；
    /// 更轻每tick = 文件数 ≤2×均衡 的候选档中
    /// 每刻最小（同每刻取文件更少），与均衡
    /// 同档时 UI 注「已是最轻」。
    /// 候选 = bucketLineCapOptions 16 档，
    /// 自定义任意 10...9000 走文本框。
    struct SplitTier: Equatable {
        var cap: Int
        var split: SplitEstimate
        var evalPerTick: Int {
            split.maxBucketLines + split.bucketCount
        }
    }
    static func splitTiers(
        noteCount: Int, durationTicks: Int,
        tickCounts: [Int] = []
    ) -> (fewer: SplitTier, balanced: SplitTier,
          lighter: SplitTier) {
        let rec = recommendedSplit(
            noteCount: noteCount,
            durationTicks: durationTicks,
            tickCounts: tickCounts)
        func tier(_ cap: Int) -> SplitTier {
            SplitTier(cap: cap, split: splitEstimate(
                noteCount: noteCount,
                durationTicks: durationTicks,
                tickCounts: tickCounts,
                bucketLineCap: cap))
        }
        let balanced = tier(rec.cap)
        let all = bucketLineCapOptions.map(tier)
        let fewer = all
            .filter {
                $0.evalPerTick
                    <= 2 * balanced.evalPerTick
            }
            .min {
                ($0.split.fileCount, $0.evalPerTick)
                    < ($1.split.fileCount,
                       $1.evalPerTick)
            } ?? balanced
        let lighter = all
            .filter {
                $0.split.fileCount
                    <= 2 * balanced.split.fileCount
            }
            .min {
                ($0.evalPerTick, $0.split.fileCount)
                    < ($1.evalPerTick,
                       $1.split.fileCount)
            } ?? balanced
        return (fewer, balanced, lighter)
    }

    /// 自定义指令重名校验：与存档已有函数
    /// （主函数名精确命中，或已有同族
    /// _tick/_stop/_sched/_bN/哈希族）重名、
    /// 或批量内彼此重名，返回提示文案；
    /// 空名不查（生成时用默认函数名）。
    static func duplicateCommandError(
        _ name: String,
        existing: [String] = [],
        batchOthers: [String] = []
    ) -> String? {
        let trimmed = name.trimmingCharacters(
            in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if batchOthers.contains(trimmed) {
            return "指令名重名：批量里已有另一首"
                + "用 /function \(trimmed)，"
                + "改个不同的名字再生成。"
        }
        if existing.contains(trimmed)
            || existing.contains(where: {
                isFunctionFamilyStem(
                    $0, sanitized: trimmed)
            }) {
            return "指令名重名：存档里已有函数 "
                + "/function \(trimmed)，"
                + "改个不同的名字再生成/注入。"
        }
        return nil
    }

    struct SplitEstimate: Equatable {
        var bucketCount: Int
        var fileCount: Int
        var totalLines: Int
        var maxBucketLines: Int
        var warning: String?
    }

    /// 文件数预估：与 bucketedTickEntries 同模拟
    /// （活动栏行+同 tick 整组不切），预估=实际。
    /// tickCounts 为摊开后每 tick 音数；无分布时
    /// 按总音数均匀摊且 span 与 24/tick 生成摊开
    /// 同口径拉长（曲库粗估，标注预估）。
    static func splitEstimate(
        noteCount: Int, durationTicks: Int,
        tickCounts: [Int] = [], bucketLineCap: Int
    ) -> SplitEstimate {
        let cap = min(max(bucketLineCap, 10), 9000)
        var duration = max(durationTicks, 0)
        var perTick: [Int: Int] = [:]
        if tickCounts.isEmpty {
            // 均匀摊与生成摊开同口径：每 tick 至多
            // 24 音，音密时时长被摊开拉长，span 取
            // max(duration+1, ceil(noteCount/24))，
            // 有效时长随 span 延展（活动栏/收尾行
            // 同步），预估不再低估文件数
            let notes = max(noteCount, 0)
            let spreadSpan: Int =
                (notes + maxNotesPerTick - 1)
                / maxNotesPerTick
            let span: Int = max(duration + 1, spreadSpan, 1)
            duration = span - 1
            let base = notes / span
            var rest = notes % span
            for tick in 0..<span {
                var count = base
                if rest > 0 { count += 1; rest -= 1 }
                if count > 0 { perTick[tick] = count }
            }
        } else {
            for (tick, count) in tickCounts.enumerated()
            where count > 0 {
                perTick[tick] = count
            }
        }
        var barTick = 0
        while barTick <= duration {
            perTick[barTick, default: 0] += 1
            barTick += 20
        }
        if duration % 20 != 0 {
            perTick[duration, default: 0] += 1
        }
        perTick[duration + 1, default: 0] += 1
        var buckets = 0
        var lines = 0
        var maxLines = 0
        var total = 0
        for tick in perTick.keys.sorted() {
            let group = perTick[tick] ?? 0
            total += group
            if lines > 0 && lines + group > cap {
                buckets += 1
                maxLines = max(maxLines, lines)
                lines = 0
            }
            lines += group
            if lines >= cap {
                buckets += 1
                maxLines = max(maxLines, lines)
                lines = 0
            }
        }
        if lines > 0 || buckets == 0 {
            buckets += 1
            maxLines = max(maxLines, lines)
        }
        // 文件 = 桶 + 主函数/tick/sched/stop/tick.json/manifest
        let files = buckets + 6
        let warning: String?
        if maxLines > cap {
            // 单文件超上限最严重，优先级最高：
            // 摊开后单 tick 至多 24 音+活动栏，
            // cap 小于整组时整 tick 入桶必超
            warning = "单 tick 最多 \(maxNotesPerTick) 音"
                + "加活动栏整组入桶，单文件约 "
                + "\(maxLines) 行超每桶 \(cap) 行上限，"
                + "已按整 tick 入桶不丢音；"
                + "可调大每桶行数。"
        } else if cap >= 6000 {
            warning = (cap >= 9000 ? "极粗档" : "")
                + "每桶 \(cap) 行偏大：文件更少，但每 tick "
                + "要逐行求值整桶，网易可能卡；"
                + "可点自动建议按这首歌的复杂度取档。"
        } else if cap <= 50 {
            warning = "极细档每桶 \(cap) 行：约 \(files) "
                + "个文件，播放每 tick 最轻，但第一次"
                + "进游戏加载明显变慢；可点自动建议"
                + "按这首歌的复杂度取档。"
        } else if files > 200 {
            warning = "约 \(files) 个文件偏多："
                + "第一次进游戏加载会变慢；"
                + "可调大每桶行数减少文件。"
        } else {
            warning = nil
        }
        return SplitEstimate(
            bucketCount: buckets, fileCount: files,
            totalLines: total, maxBucketLines: maxLines,
            warning: warning)
    }

    /// 单首分桶结果：桶文件 + 调度核心段
    /// （joiner 同步/holder/clock 同步/dispatch/
    /// end）。单包 sched 与合并包标记段共用
    /// 同一份核心段生成，口径不分叉；objective
    /// 单包传本首 clock、合并包传共享 clock。
    private struct BucketedSong {
        var bucketRanges: [(lo: Int, hi: Int)]
        var buckets: [[String]]
        var coreSegmentLines: [String]
    }

    private static func bucketedSong(
        base: String, objective: String,
        events: [(tick: Int, command: String)],
        duration: Int, displayName: String? = nil,
        syntax: WCCommandSyntax,
        bucketLineCap: Int = recommendedBucketLineCap
    ) throws -> BucketedSong {
        let bucketLineCap = min(max(bucketLineCap, 10), 9000)
        let clock = objective
        let playing = objective + "p"
        let seen = objective + "s"
        let holder = objective.hasPrefix("mcw_")
            ? "#mcw" + String(objective.dropFirst(4))
            : "#" + objective
        let owner = ownerId(functionName: base)
        let cleanTitle = displayTitle(displayName ?? "")
        let title = cleanTitle.isEmpty ? base : cleanTitle
        var normalized: [(tick: Int, order: Int,
                          command: String,
                          volume: Double)] = []
        normalized.reserveCapacity(events.count)
        for (order, event) in events.enumerated() {
            let parsed = parsePlaysound(event.command)
            guard isValidSoundName(parsed.sound) else {
                throw WCError("函数生成事件声音名不合法"
                    + "（\(parsed.sound)），已拒绝生成，"
                    + "不静默删音。")
            }
            let volume = parsed.volume ?? 1
            guard volume.isFinite, volume > 0 else {
                throw WCError("函数生成事件音量归零未"
                    + "提前计数丢弃，已拒绝生成，"
                    + "不静默删音。")
            }
            normalized.append((
                tick: max(0, event.tick), order: order,
                command: normalizedPlaysoundCommand(
                    sound: parsed.sound,
                    volume: volume,
                    pitch: parsed.pitch ?? 1),
                volume: volume))
        }
        normalized.sort {
            ($0.tick, $0.order) < ($1.tick, $1.order)
        }
        // 同 tick 密度限幅校验：调用方已摊开到
        // <=24/tick 且报告时长含摊开，这里超限
        // 说明报告与实际不一致，抛错不二次摊开
        // 把时长偷偷拉长。
        var perTick: [Int: Int] = [:]
        for event in normalized {
            perTick[event.tick, default: 0] += 1
            guard perTick[event.tick, default: 0]
                    <= maxNotesPerTick else {
                throw WCError("tick \(event.tick) 有超过 "
                    + "\(maxNotesPerTick) 音未摊开，"
                    + "已拒绝生成。")
            }
        }
        let maxTick = normalized.map(\.tick).max() ?? 0
        guard duration >= maxTick else {
            throw WCError("生成报告时长 \(duration) tick "
                + "小于实际最后音 \(maxTick) tick，"
                + "口径不一致，已拒绝生成。")
        }
        let effectiveDuration = max(duration, 0)
        guard effectiveDuration <= maxFunctionDurationTicks
        else {
            throw WCError("曲目时长 \(effectiveDuration) tick "
                + "超过函数包上限 "
                + "\(maxFunctionDurationTicks) tick，"
                + "已拒绝生成。")
        }
        // 结束语在 duration+1 tick（与 100% 活动栏
        // 错开一 tick，不再同 tick 互相覆盖），
        // 桶数要盖住结束 tick。
        let endTick = effectiveDuration + 1
        // 桶内选择器：网易以 @s（dispatch 逐人进桶，
        // @s 即听者）；国际以 @a（单次进桶，逐人
        // 执行）。都带 playing/owner/clock 精确门控。
        func bucketSelector(tick: Int) -> String {
            let scores = "\(playing)=1,"
                + "\(ownerObjective)=\(owner),"
                + "\(clock)=\(tick)"
            return syntax == .international
                ? "@a[scores={\(scores)}]"
                : "@s[scores={\(scores)}]"
        }
        // 时间线条目：活动栏每 20 tick 一行与音符
        // 同桶计数，桶界不切同一 tick。
        var timeline: [(tick: Int, order: Int, line: String)] = []
        var barTick = 0
        while barTick <= effectiveDuration {
            timeline.append((barTick, -2, executeWrap(
                syntax: syntax,
                selector: bucketSelector(tick: barTick),
                atEyeHeight: false,
                command: "titleraw @s actionbar "
                    + rawTextJSON(activityBarText(
                        title: title, tick: barTick,
                        duration: effectiveDuration)))))
            barTick += 20
        }
        if effectiveDuration % 20 != 0 {
            timeline.append((effectiveDuration, -1, executeWrap(
                syntax: syntax,
                selector: bucketSelector(
                    tick: effectiveDuration),
                atEyeHeight: false,
                command: "titleraw @s actionbar "
                    + rawTextJSON(activityBarText(
                        title: title,
                        tick: effectiveDuration,
                        duration: effectiveDuration)))))
        }
        timeline.append((endTick, Int.max, executeWrap(
            syntax: syntax,
            selector: bucketSelector(tick: endTick),
            atEyeHeight: false,
            command: "titleraw @s actionbar "
                + rawTextJSON("♪ \(title) 播放结束"))))
        for event in normalized {
            timeline.append((event.tick, event.order,
                executeWrap(
                    syntax: syntax,
                    selector: bucketSelector(tick: event.tick),
                    atEyeHeight: true,
                    command: event.command,
                    sourceHeight: WCEngine.sourceHeight(
                        volume: event.volume))))
        }
        timeline.sort { ($0.tick, $0.order) < ($1.tick, $1.order) }
        // 动态分桶：同 tick 整组入桶，每桶 <=2000 行；
        // 桶范围 lo..hi 连续覆盖 0...endTick。
        var bucketRanges: [(lo: Int, hi: Int)] = []
        var buckets: [[String]] = []
        var index = 0
        while index < timeline.count {
            let lo = bucketRanges.last.map { $0.hi + 1 } ?? 0
            var lines: [String] = []
            var hi = lo
            while index < timeline.count {
                let tick = timeline[index].tick
                var group: [String] = []
                var j = index
                while j < timeline.count
                    && timeline[j].tick == tick {
                    group.append(timeline[j].line)
                    j += 1
                }
                if !lines.isEmpty
                    && lines.count + group.count > bucketLineCap {
                    break
                }
                lines += group
                hi = tick
                index = j
                if lines.count >= bucketLineCap { break }
            }
            if index >= timeline.count { hi = endTick }
            bucketRanges.append((lo, hi))
            buckets.append(lines)
        }
        if buckets.isEmpty {
            bucketRanges = [(0, endTick)]
            buckets = [[]]
        }
        let bucketCount = buckets.count
        let gate = "@a[scores={\(playing)=1,"
            + "\(ownerObjective)=\(owner)},c=1]"
        let joiners = "@a[scores={\(playing)=0,\(seen)=0}]"
        // 调度核心段：中途加入者同步（有人在播
        // 本曲时，新人 playing=0 且未手动停过
        // seen=0，时钟对齐镜像、开开关、owner
        // 记本曲）-> 假持有者镜像 +1 -> 全员
        // 时钟差值同步 -> 按桶 dispatch ->
        // 播完关开关。单包 sched 在此段前加
        // 目标/初始化头，合并包标记段在此段前
        // 加 seen-reset。
        var coreSegmentLines: [String] = [
            executeWrap(
                syntax: syntax, selector: gate,
                atEyeHeight: false,
                command: "scoreboard players operation "
                    + "\(joiners) \(clock) = \(holder) \(clock)"),
            executeWrap(
                syntax: syntax, selector: gate,
                atEyeHeight: false,
                command: "scoreboard players set "
                    + "\(joiners) \(ownerObjective) \(owner)"),
            executeWrap(
                syntax: syntax, selector: gate,
                atEyeHeight: false,
                command: "scoreboard players set "
                    + "\(joiners) \(playing) 1"),
            executeWrap(
                syntax: syntax, selector: gate,
                atEyeHeight: false,
                command: "scoreboard players add "
                    + "\(holder) \(clock) 1"),
            "scoreboard players operation "
                + "@a[scores={\(playing)=1,"
                + "\(ownerObjective)=\(owner)}] \(clock) "
                + "= \(holder) \(clock)",
        ]
        for bucket in 0..<bucketCount {
            let lo = bucketRanges[bucket].lo
            let hi = bucketRanges[bucket].hi
            // 网易逐人进桶（@s 发声）；国际 c=1
            // 单次进桶（桶内 as @a 逐人发声）。
            let selector = syntax == .international
                ? "@a[scores={\(playing)=1,"
                    + "\(ownerObjective)=\(owner),"
                    + "\(clock)=\(lo)..\(hi)},c=1]"
                : "@a[scores={\(playing)=1,"
                    + "\(ownerObjective)=\(owner),"
                    + "\(clock)=\(lo)..\(hi)}]"
            coreSegmentLines.append(executeWrap(
                syntax: syntax, selector: selector,
                atEyeHeight: false,
                command: "function \(base)_b\(bucket)"))
        }
        coreSegmentLines.append(
            "scoreboard players set "
            + "@a[scores={\(ownerObjective)=\(owner),"
            + "\(clock)=\(effectiveDuration + 1)..}] "
            + "\(playing) 0")
        return BucketedSong(
            bucketRanges: bucketRanges, buckets: buckets,
            coreSegmentLines: coreSegmentLines)
    }

    static func bucketedTickEntries(
        base: String, objective: String,
        events: [(tick: Int, command: String)],
        duration: Int, displayName: String? = nil,
        syntax: WCCommandSyntax,
        bucketLineCap: Int = recommendedBucketLineCap
    ) throws -> [(name: String, text: String)] {
        let song = try bucketedSong(
            base: base, objective: objective,
            events: events, duration: duration,
            displayName: displayName, syntax: syntax,
            bucketLineCap: bucketLineCap)
        let clock = objective
        let playing = objective + "p"
        let seen = objective + "s"
        let owner = ownerId(functionName: base)
        let gate = "@a[scores={\(playing)=1,"
            + "\(ownerObjective)=\(owner)},c=1]"
        var schedLines: [String] = [
            "# \(commentSafe(base)) 调度（tick 门控进入，勿手动运行）"
                + "（\(syntax.label)，tick.json 注册，"
                + "勿手动运行）",
            // 四目标先建齐再引用（同安卓 sched）：
            // start 没跑过/目标被删时 players add 与
            // 选择器 scores 引用不存在的目标会整行失效。
            "scoreboard objectives add \(clock) dummy",
            "scoreboard objectives add \(playing) dummy",
            "scoreboard objectives add \(seen) dummy",
            "scoreboard objectives add \(ownerObjective) dummy",
            // 初始化：无分数者得 0（中途加入者识别）。
            "scoreboard players add @a \(playing) 0",
            "scoreboard players add @a \(seen) 0",
            "scoreboard players add @a \(ownerObjective) 0",
        ]
        schedLines.append(contentsOf: song.coreSegmentLines)
        // 常驻 tick：四行目标初始化（门控与 sched
        // 引用的目标必须存在）+ 单行门控 dispatch。
        // 没人在播本曲时上百行 dispatch/同步全部
        // 不求值；多首歌的包同时启用也不拖世界。
        let tickLines = [
            "# \(commentSafe(base)) 每 tick 门控"
                + "（\(syntax.label)，tick.json 注册，"
                + "勿手动运行）",
            "scoreboard objectives add \(clock) dummy",
            "scoreboard objectives add \(playing) dummy",
            "scoreboard objectives add \(seen) dummy",
            "scoreboard objectives add \(ownerObjective) dummy",
            executeWrap(
                syntax: syntax, selector: gate,
                atEyeHeight: false,
                command: "function \(base)_sched"),
        ]
        var entries: [(name: String, text: String)] = [
            ("functions/\(base)_tick.mcfunction",
             tickLines.joined(separator: "\n") + "\n"),
            ("functions/\(base)_sched.mcfunction",
             schedLines.joined(separator: "\n") + "\n"),
        ]
        for bucket in song.buckets.indices {
            entries.append((
                "functions/\(base)_b\(bucket).mcfunction",
                song.buckets[bucket]
                    .joined(separator: "\n") + "\n"))
        }
        return entries
    }

    /// 合并包共享调度：共享 tick（四目标 +
    /// 单门 playing=1 -> 共享 sched）+ 共享
    /// sched（公共头目标/初始化 + 每首标记段）
    /// + 每首桶文件。标记段以
    /// `# mcw-song:<base>` 开头，含 seen-reset
    /// （清别首已停标记、本首保留）+ 核心段。
    /// 每首无自己的 _tick/_sched 文件。
    static func mergedScheduleEntries(
        batchBase: String,
        songs: [(base: String,
                 events: [(tick: Int, command: String)],
                 duration: Int, displayName: String?,
                 bucketLineCap: Int)],
        syntax: WCCommandSyntax
    ) throws -> (tickText: String, schedText: String,
                  buckets: [[(name: String, text: String)]]) {
        let clock = clockObjective(functionName: batchBase)
        let playing = playingObjective(
            functionName: batchBase)
        let seen = seenObjective(functionName: batchBase)
        var schedLines: [String] = [
            "# \(commentSafe(batchBase)) 共享调度"
                + "（\(syntax.label)，tick 门控进入，"
                + "勿手动运行）",
            "scoreboard objectives add \(clock) dummy",
            "scoreboard objectives add \(playing) dummy",
            "scoreboard objectives add \(seen) dummy",
            "scoreboard objectives add \(ownerObjective) dummy",
            "scoreboard players add @a \(playing) 0",
            "scoreboard players add @a \(seen) 0",
            "scoreboard players add @a \(ownerObjective) 0",
        ]
        var allBuckets: [[(name: String, text: String)]] = []
        for song in songs {
            let bucketed = try bucketedSong(
                base: song.base, objective: clock,
                events: song.events,
                duration: song.duration,
                displayName: song.displayName,
                syntax: syntax,
                bucketLineCap: song.bucketLineCap)
            let owner = ownerId(functionName: song.base)
            let gate = "@a[scores={\(playing)=1,"
                + "\(ownerObjective)=\(owner)},c=1]"
            schedLines.append(
                mergedSongMarkerPrefix + song.base)
            // seen-reset：本首在播时，把停过别首
            // 的标记（seen 非 0 非本首 id）清回 0，
            // 这些人随后被 joiner 同步拉进本首；
            // 停过本首的 seen=id 保留不拉回。
            if owner > 1 {
                schedLines.append(executeWrap(
                    syntax: syntax, selector: gate,
                    atEyeHeight: false,
                    command: "scoreboard players set "
                        + "@a[scores={\(seen)=1..\(owner - 1)}] "
                        + "\(seen) 0"))
            }
            schedLines.append(executeWrap(
                syntax: syntax, selector: gate,
                atEyeHeight: false,
                command: "scoreboard players set "
                    + "@a[scores={\(seen)=\(owner + 1)..}] "
                    + "\(seen) 0"))
            schedLines.append(
                contentsOf: bucketed.coreSegmentLines)
            allBuckets.append(
                bucketed.buckets.enumerated().map {
                    (name: "functions/\(song.base)_b\($0.offset).mcfunction",
                     text: $0.element
                        .joined(separator: "\n") + "\n")
                })
        }
        let tickLines = [
            "# \(commentSafe(batchBase)) 每 tick 门控"
                + "（\(syntax.label)，tick.json 注册，"
                + "勿手动运行）",
            "scoreboard objectives add \(clock) dummy",
            "scoreboard objectives add \(playing) dummy",
            "scoreboard objectives add \(seen) dummy",
            "scoreboard objectives add \(ownerObjective) dummy",
            executeWrap(
                syntax: syntax,
                selector: "@a[scores={\(playing)=1},c=1]",
                atEyeHeight: false,
                command: "function \(batchBase)_sched"),
        ]
        return (
            tickText: tickLines.joined(separator: "\n") + "\n",
            schedText: schedLines.joined(separator: "\n") + "\n",
            buckets: allBuckets)
    }

    /// 生成行为包 + 节拍表并返回生成报告：音数/时长/
    /// 函数名以报告为准（去重/排除/摊开后实际值），
    /// 节拍表、manifest、start 注释同口径。生成后
    /// 立即自检回读，校验不过抛错不交坏包。
    static func makeExportFilesWithReport(
        result: WCMcScanResult, outputName: String,
        displayName: String? = nil,
        syntax: WCCommandSyntax,
        customCommandName: String? = nil,
        bucketLineCap: Int = recommendedBucketLineCap
    ) throws -> (files: [(fileName: String, data: Data)],
                 report: WCMcGenerationReport) {
        if let customCommandName,
           let error = customCommandNameError(
               customCommandName) {
            throw WCError(error)
        }
        let sanitized = customCommandName
            ?? functionStemAvoidingBatchReserved(
                functionName(outputName: outputName))
        let selection = try selectGeneration(
            result: result, base: sanitized, syntax: syntax,
            exactBase: customCommandName != nil)
        var report = selection.report
        // 实际函数名以报告为准（净化名+内容哈希）
        let base = report.functionName
        // 压扁拦截：无时钟节拍的序列并入生成会把
        // 整曲压到同一 tick 再摊成几秒齐响爆音
        // （真机 4:42→0:10）。拒绝生成并指明正路：
        // 工坊选曲注入（音符带真实秒数）或换带
        // 时钟分数的存档。预览报告仍可看警告。
        guard report.flattenedIncludedCount == 0 else {
            throw WCError("已拒绝生成：存档里 "
                + "\(report.flattenedIncludedCount) 段序列"
                + "没识别到音乐时钟、链延迟全为 0，"
                + "节拍被压扁，生成只会把整曲压成"
                + "几秒齐响（总时长仅 "
                + "\(mmss(report.durationTicks))）。"
                + "这不是工坊选曲的音符；要注入选的歌，"
                + "请切回工坊「工坊所选歌」来源注入；要转存档"
                + "已有音乐，请换带时钟分数的存档。")
        }
        guard report.generatedNoteCount > 0 else {
            throw WCError("没有可生成的 playsound："
                + "扫描 \(report.scannedNoteCount) 音，"
                + "去重 \(report.deduplicatedSequenceCount) 序列、"
                + "排除 \(report.excludedSequenceCount) 序列、"
                + "非声音丢弃 \(report.nonSoundDroppedCount)、"
                + "音量归零丢弃 "
                + "\(report.droppedZeroVolumeCount)。")
        }
        // 活动栏曲名：界面传入（用户重命名/存档
        // 识别名，UI 按识别名>工坊名预填）优先，
        // 其次存档内识别原曲名，再退函数名；
        // 绝不拿存档名冒充原曲名。
        let rawTitle = (displayName?.isEmpty == false)
            ? displayName! : (result.detectedTitle ?? base)
        let cleanTitle = displayTitle(rawTitle)
        let title = cleanTitle.isEmpty ? base : cleanTitle
        let startText = functionStartText(
            base: base, displayName: title, report: report,
            extraComments: [
                "来源存档：\(result.saveName)（只读识别，未改存档）",
            ])
        let stopText = functionStopText(base: base)
        let tickEntries = try bucketedTickEntries(
            base: base,
            objective: clockObjective(functionName: base),
            events: selection.events.map {
                (tick: $0.tick, command: $0.command)
            },
            duration: report.durationTicks,
            displayName: title,
            syntax: syntax, bucketLineCap: bucketLineCap)
        let tickJSON = "{\"values\":[\"\(base)_tick\"]}\n"
        // 先组函数条目算内容身份，再写 manifest：
        // UUID/版本随内容哈希，报告带回同一份，
        // 双注册照报告写，三处同步。
        let functionEntries: [(name: String, data: Data)] = [
            ("functions/\(base).mcfunction",
             Data(startText.utf8)),
        ] + tickEntries.map {
            (name: $0.name, data: Data($0.text.utf8))
        } + [
            ("functions/\(base)_stop.mcfunction",
             Data(stopText.utf8)),
            ("functions/tick.json", Data(tickJSON.utf8)),
        ]
        let identity = packIdentity(
            base: base, entries: functionEntries)
        report.contentHash = identity.contentHash
        report.packUUID = identity.headerUUID
        report.packVersion = identity.version
        let manifest = try manifestData(
            base: base, report: report, identity: identity)
        let table = BeatTable(
            name: base,
            displayName: title,
            sourceSave: result.saveName,
            incomingEncryptionState:
                result.encryptionState.label,
            commandBlockCount: result.commandBlockCount,
            playsoundCount: report.generatedNoteCount,
            scannedPlaysoundCount: report.scannedNoteCount,
            sequenceCount: report.includedSequenceCount,
            scannedSequenceCount: result.sequenceCount,
            deduplicatedSequenceCount:
                report.deduplicatedSequenceCount,
            deduplicatedNoteCount: report.deduplicatedNoteCount,
            excludedSequenceCount: report.excludedSequenceCount,
            excludedNoteCount: report.excludedNoteCount,
            nonSoundDroppedCount: report.nonSoundDroppedCount,
            nearDuplicateSequenceCount:
                report.nearDuplicateSequenceCount,
            droppedZeroVolumeCount:
                report.droppedZeroVolumeCount,
            pitchFoldedCount: report.pitchFoldedCount,
            mergedNoteCount: report.mergedNoteCount,
            syntax: syntax.label,
            contentHash: report.contentHash,
            packUUID: report.packUUID,
            packVersion: report.packVersion,
            durationTicks: report.durationTicks,
            warnings: result.warnings + report.warnings,
            events: selection.events)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let json = try encoder.encode(table)
        let pack = try WCZip.write(entries: [
            WCZip.Entry(name: "manifest.json", data: manifest),
        ] + functionEntries.map {
            WCZip.Entry(name: $0.name, data: $0.data)
        })
        try validateFunctionPack(
            data: pack, expectedFunction: base,
            expectedNotes: report.generatedNoteCount,
            expectedSyntax: syntax,
            expectedUUID: report.packUUID,
            expectedVersion: report.packVersion)
        return (files: [
            ("\(base).mcpack", pack),
            ("\(base)-节拍表.json", json),
            ("\(base).mcfunction", Data(startText.utf8)),
        ], report: report)
    }

    static func makeExportFiles(
        result: WCMcScanResult, outputName: String,
        displayName: String? = nil,
        syntax: WCCommandSyntax,
        customCommandName: String? = nil
    ) throws -> [(fileName: String, data: Data)] {
        try makeExportFilesWithReport(
            result: result, outputName: outputName,
            displayName: displayName, syntax: syntax,
            customCommandName: customCommandName).files
    }

    // MARK: 函数包自检（生成/注入回读共用）

    /// titleraw/tellraw 行的 rawtext 真解析：
    /// JSON 起点定位 {"rawtext"（首个 { 是
    /// 选择器 scores={…}，取它必解析失败），
    /// rawtext 数组每项 text 为字符串且
    /// 拼接非空，返回拼接文本。
    private static func rawTextValue(
        of line: String
    ) -> String? {
        guard let keyRange = line.range(
                of: "\"rawtext\""),
              let brace = line[..<keyRange.lowerBound]
                .lastIndex(of: "{"),
              let data = String(line[brace...])
                .data(using: .utf8),
              let object = try? JSONSerialization
                .jsonObject(with: data) as? [String: Any],
              let rawtext = object["rawtext"]
                as? [[String: Any]],
              !rawtext.isEmpty else { return nil }
        var joined = ""
        for item in rawtext {
            guard let part = item["text"] as? String
            else { return nil }
            joined += part
        }
        return joined.isEmpty ? nil : joined
    }

    /// 单桶逐行真解析（单包/合并包共用）：
    /// 活动栏 titleraw JSON、playsound 参数域/
    /// 包装形态/tick 落桶，返回音数与每 tick
    /// 分布（24/tick 上限由调用方逐首判定，
    /// 合并包不跨首求和）。
    private static func bucketLineProblems(
        label: String, bucketIndex: Int,
        bucketCount: Int, lines rawLines: [String],
        lo: Int, hi: Int, duration: Int,
        clock: String, playing: String, owner: Int,
        syntax: WCCommandSyntax
    ) -> (problems: [String], playsoundCount: Int,
          perTick: [Int: Int]) {
        var problems: [String] = []
        func add(_ problem: String) {
            if problems.count < 50 {
                problems.append(problem)
            }
        }
        func wrap(_ selector: String, _ command: String,
                  eye: Bool = false,
                  volume: Double = 1.0) -> String {
            executeWrap(
                syntax: syntax, selector: selector,
                atEyeHeight: eye, command: command,
                sourceHeight: WCEngine.sourceHeight(
                    volume: volume))
        }
        func bucketSelector(tick: Int) -> String {
            let scores = "\(playing)=1,"
                + "\(ownerObjective)=\(owner),"
                + "\(clock)=\(tick)"
            return syntax == .international
                ? "@a[scores={\(scores)}]"
                : "@s[scores={\(scores)}]"
        }
        let bucketLines = rawLines.filter {
            !$0.isEmpty && !$0.hasPrefix("#")
        }
        if bucketLines.count > 9000 {
            add("\(label) \(bucketLines.count) 行"
                + "超过 9000 硬上限")
        }
        if lo <= duration && duration <= hi {
            let finalPrefix = wrap(
                bucketSelector(tick: duration),
                "titleraw @s actionbar ")
            let finalBars = bucketLines.filter {
                $0.hasPrefix(finalPrefix)
            }.compactMap { rawTextValue(of: $0) }
            if !finalBars.contains(where: {
                $0.contains("100%")
            }) {
                add("\(label) 时长 tick 缺 100% 活动栏")
            }
        }
        if bucketIndex == bucketCount - 1 {
            // 结束语必须在 duration+1 tick，
            // 与 100% 活动栏同 tick 即覆盖 bug。
            let endPrefix = wrap(
                bucketSelector(tick: duration + 1),
                "titleraw @s actionbar ")
            let endBars = bucketLines.filter {
                $0.hasPrefix(endPrefix)
            }.compactMap { rawTextValue(of: $0) }
            if !endBars.contains(where: {
                $0.contains("播放结束")
            }) {
                add("\(label) 结束 tick 缺播放结束提示")
            }
        }
        var playsoundCount = 0
        var perTick: [Int: Int] = [:]
        for line in bucketLines {
            if line.contains("titleraw @s actionbar ") {
                if rawTextValue(of: line) == nil {
                    add("\(label) 活动栏 JSON 不合法")
                }
                continue
            }
            let tokens = line.split(separator: " ")
                .map(String.init)
            guard let at = tokens.firstIndex(
                of: "playsound") else {
                add("\(label) 含无法识别的行："
                    + String(line.prefix(80)))
                continue
            }
            playsoundCount += 1
            // playsound sound @s ~ ~ ~ vol pitch minvol
            guard tokens.count - at == 9 else {
                add("\(label) playsound 参数不全："
                    + String(line.prefix(80)))
                continue
            }
            let sound = tokens[at + 1]
            if !isValidSoundName(sound) {
                add("\(label) 声音名不合法：\(sound)")
            }
            if tokens[at + 2] != "@s"
                || Array(tokens[(at + 3)..<(at + 6)])
                    != ["~", "~", "~"] {
                add("\(label) playsound 不是 @s 单份居中")
            }
            let vol = Double(tokens[at + 6])
            let pitch = Double(tokens[at + 7])
            let minvol = Double(tokens[at + 8])
            if let vol {
                if !(vol > 0 && vol <= 1) {
                    add("\(label) 音量 \(vol) 不在 (0,1]")
                }
            } else {
                add("\(label) 音量不是数字")
            }
            if let pitch {
                if !(pitch > 0 && pitch <= 256) {
                    add("\(label) 音高 \(pitch) "
                        + "不在 (0,256] 基岩域")
                }
            } else {
                add("\(label) 音高不是数字")
            }
            if let vol, let minvol,
               abs(vol - minvol) > 0.000_001 {
                add("\(label) minvol != vol")
            }
            guard let clockRange = line.range(
                    of: "\(clock)="),
                  let close = line.range(
                    of: "}]",
                    range: clockRange.upperBound..<line.endIndex),
                  let tick = Int(line[clockRange.upperBound..<close.lowerBound])
            else {
                add("\(label) playsound 行缺 tick")
                continue
            }
            let expectedPrefix = wrap(
                bucketSelector(tick: tick),
                "playsound ", eye: true,
                volume: vol ?? 1.0)
            if !line.hasPrefix(expectedPrefix) {
                add("\(label) playsound 包装不是"
                    + "\(syntax.label)形态："
                    + String(line.prefix(80)))
            }
            perTick[tick, default: 0] += 1
            if tick < lo || tick > hi {
                add("\(label) 含 tick \(tick) 的音"
                    + "（范围 \(lo)..\(hi)）")
            }
        }
        return (problems, playsoundCount, perTick)
    }

    /// 全包语法/叠份扫描（单包/合并包共用）：
    /// 禁 playsound @a 叠份、活动栏 @a、网易/
    /// 国际 execute 形态混串。
    private static func packSyntaxProblems(
        entries: [(name: String, data: Data)],
        syntax: WCCommandSyntax
    ) -> [String] {
        var problems: [String] = []
        for entry in entries
        where entry.name.hasSuffix(".mcfunction") {
            let text = String(
                decoding: entry.data, as: UTF8.self)
            for rawLine in text.split(separator: "\n") {
                let line = String(rawLine)
                if line.contains("playsound @a") {
                    problems.append(
                        "\(entry.name) 含 playsound @a 叠份写法")
                }
                if line.contains("titleraw @a actionbar") {
                    problems.append(
                        "\(entry.name) 活动栏不是 @s 单份")
                }
                switch syntax {
                case .netease:
                    if line.hasPrefix("execute as ") {
                        problems.append(
                            "\(entry.name) 网易包混入国际 execute as")
                    }
                    if line.hasPrefix("execute @a")
                        && line.split(separator: " ")
                            .contains("playsound") {
                        problems.append(
                            "\(entry.name) 含 execute @a 嵌套 playsound")
                    }
                case .international:
                    if line.hasPrefix("execute @") {
                        problems.append(
                            "\(entry.name) 国际包混入网易旧 execute")
                    }
                    if line.hasPrefix("execute as ")
                        && !line.contains(" run ") {
                        problems.append(
                            "\(entry.name) 国际 execute 缺 run")
                    }
                }
            }
        }
        return problems
    }

    /// 真解析自检（不做子串糊弄）：manifest/tick.json
    /// JSON 解析、UUID 格式与期望值、版本三段与
    /// 期望值、start 清理顺序、stop 只停执行者、
    /// tick 同步/dispatch 按所选语法逐行期望且
    /// dispatch 每桶恰一次、桶内每行分类解析
    /// （活动栏 titleraw JSON 真解析、playsound
    /// 参数/音量 (0,1]/音高 [0.5,2.0]/minvol=vol/
    /// tick 落桶/每 tick<=24）、语法变体不串
    /// （网易包无 execute as、国际包无旧 execute）。
    /// 返回问题清单（空=通过）。
    static func functionPackProblems(
        entries: [(name: String, data: Data)],
        expectedFunction base: String,
        expectedNotes: Int,
        expectedSyntax syntax: WCCommandSyntax = .netease,
        expectedUUID: String? = nil,
        expectedVersion: [Int]? = nil
    ) -> [String] {
        var problems: [String] = []
        func add(_ problem: String) {
            if problems.count < 50 {
                problems.append(problem)
            } else if problems.count == 50 {
                problems.append("…其余问题省略")
            }
        }
        var byName: [String: Data] = [:]
        for entry in entries {
            if byName[entry.name] != nil {
                add("行为包条目重复：\(entry.name)")
            }
            byName[entry.name] = entry.data
        }
        func text(_ name: String) -> String? {
            byName[name].map {
                String(decoding: $0, as: UTF8.self)
            }
        }
        func lines(_ name: String) -> [String] {
            (text(name) ?? "").split(
                separator: "\n", omittingEmptySubsequences: false
            ).map(String.init)
        }
        func isUUID(_ value: String?) -> Bool {
            guard let value else { return false }
            return UUID(uuidString: value) != nil
        }
        func versionArray(_ value: Any?) -> [Int]? {
            (value as? [Any])?.compactMap {
                ($0 as? NSNumber)?.intValue
            }
        }
        func rawText(of line: String) -> String? {
            rawTextValue(of: line)
        }
        let clock = clockObjective(functionName: base)
        let playing = playingObjective(functionName: base)
        let seen = seenObjective(functionName: base)
        let holder = clockHolder(functionName: base)
        let owner = ownerId(functionName: base)

        // manifest 真解析
        if let data = byName["manifest.json"],
           let object = try? JSONSerialization.jsonObject(
               with: data) as? [String: Any],
           let header = object["header"] as? [String: Any] {
            if (object["format_version"] as? NSNumber)?
                .intValue != 2 {
                add("manifest format_version 不是 2")
            }
            let description = header["description"] as? String ?? ""
            if !description.contains("/function \(base)") {
                add("manifest 描述函数名不一致")
            }
            if !description.contains("\(expectedNotes) 音") {
                add("manifest 音数与期望不一致")
            }
            if !description.contains(syntax.label) {
                add("manifest 描述语法不是\(syntax.label)")
            }
            let engine = versionArray(
                header["min_engine_version"])
            if engine != [1, 16, 0] {
                add("manifest min_engine_version 不是 [1,16,0]")
            }
            let headerUUID = header["uuid"] as? String
            if !isUUID(headerUUID) {
                add("manifest header uuid 不是合法 UUID")
            }
            if let expectedUUID, headerUUID != expectedUUID {
                add("manifest header uuid 与期望不一致")
            }
            let headerVersion = versionArray(header["version"])
            if headerVersion?.count != 3 {
                add("manifest header version 不是三段")
            }
            if let headerVersion,
               headerVersion.contains(
                   where: { !(0...255).contains($0) }) {
                add("manifest header version 段超字节")
            }
            if let expectedVersion,
               headerVersion != expectedVersion {
                add("manifest header version 与期望不一致")
            }
            let modules = object["modules"] as? [[String: Any]]
            let dataModules = modules?.filter {
                ($0["type"] as? String) == "data"
            } ?? []
            if dataModules.count != 1 {
                add("manifest data 模块不是恰好一个")
            } else if let module = dataModules.first {
                let moduleUUID = module["uuid"] as? String
                if !isUUID(moduleUUID) {
                    add("manifest module uuid 不是合法 UUID")
                }
                if moduleUUID == headerUUID {
                    add("manifest header/module uuid 相同")
                }
                if versionArray(module["version"])
                    != headerVersion {
                    add("manifest module version 与 header 不一致")
                }
            }
        } else {
            add("行为包缺 manifest.json 或解析失败")
        }

        // tick.json 真解析
        if let data = byName["functions/tick.json"],
           let object = try? JSONSerialization.jsonObject(
               with: data) as? [String: Any],
           let values = object["values"] as? [String] {
            if values != ["\(base)_tick"] {
                add("tick.json 注册不是 \(base)_tick")
            }
        } else {
            add("行为包缺 functions/tick.json 或解析失败")
        }

        // start / stop
        let startName = "functions/\(base).mcfunction"
        let stopName = "functions/\(base)_stop.mcfunction"
        let tickName = "functions/\(base)_tick.mcfunction"
        let schedName = "functions/\(base)_sched.mcfunction"
        for name in [startName, stopName, tickName, schedName]
        where byName[name] == nil {
            add("行为包缺 \(name)")
        }
        let startLines = lines(startName)
        let startExpected = [
            "scoreboard objectives add \(clock) dummy",
            "scoreboard objectives add \(playing) dummy",
            "scoreboard objectives add \(seen) dummy",
            "scoreboard objectives add \(ownerObjective) dummy",
            "gamerule maxcommandchainlength 1000000",
            "gamerule functioncommandlimit 1000000",
            // 先清理其它歌再重置本曲
            "stopsound @a",
            "scoreboard players set @a \(clock) -1",
            "scoreboard players set @a \(playing) 1",
            "scoreboard players set @a \(seen) 0",
            "scoreboard players set @a \(ownerObjective) \(owner)",
            "scoreboard players set \(holder) \(clock) -1",
        ]
        var lastIndex = -1
        for expected in startExpected {
            if let index = startLines.firstIndex(of: expected) {
                if index < lastIndex {
                    add("启动函数顺序错误：\(expected)")
                }
                lastIndex = index
            } else {
                add("启动函数缺：\(expected)")
            }
        }
        let startTellraw = startLines.filter {
            $0.hasPrefix("tellraw @a ")
        }
        if startTellraw.count != 1
            || rawText(of: startTellraw.first ?? "")?
                .contains("/function \(base)_stop") != true {
            add("启动函数开始/停止提示缺失或 JSON 不合法")
        }
        let stopLines = lines(stopName).filter {
            !$0.isEmpty && !$0.hasPrefix("#")
        }
        let stopExpected = [
            "scoreboard players set @s \(playing) 0",
            "scoreboard players set @s \(seen) 1",
            "scoreboard players set @s \(ownerObjective) 0",
            "stopsound @s",
        ]
        if stopLines != stopExpected {
            add("停止函数不是只停执行者四行："
                + stopLines.joined(separator: " | "))
        }

        // tick 门控 + sched 调度顺序与时长：
        // 常驻 tick 只许四行目标初始化+单行门控
        // dispatch，全量调度在 sched 里。
        let tickLines = lines(tickName).filter {
            !$0.isEmpty && !$0.hasPrefix("#")
        }
        let schedLines = lines(schedName)
        let gate = "@a[scores={\(playing)=1,"
            + "\(ownerObjective)=\(owner)},c=1]"
        let joiners = "@a[scores={\(playing)=0,\(seen)=0}]"
        func wrap(_ selector: String, _ command: String,
                  eye: Bool = false,
                  volume: Double = 1.0) -> String {
            executeWrap(
                syntax: syntax, selector: selector,
                atEyeHeight: eye, command: command,
                sourceHeight: WCEngine.sourceHeight(
                    volume: volume))
        }
        let tickExpected = [
            "scoreboard objectives add \(clock) dummy",
            "scoreboard objectives add \(playing) dummy",
            "scoreboard objectives add \(seen) dummy",
            "scoreboard objectives add \(ownerObjective) dummy",
            "scoreboard players add @a \(playing) 0",
            "scoreboard players add @a \(seen) 0",
            "scoreboard players add @a \(ownerObjective) 0",
            wrap(gate, "scoreboard players operation "
                + "\(joiners) \(clock) = \(holder) \(clock)"),
            wrap(gate, "scoreboard players set "
                + "\(joiners) \(ownerObjective) \(owner)"),
            wrap(gate, "scoreboard players set "
                + "\(joiners) \(playing) 1"),
            wrap(gate, "scoreboard players add "
                + "\(holder) \(clock) 1"),
            "scoreboard players operation "
                + "@a[scores={\(playing)=1,"
                + "\(ownerObjective)=\(owner)}] \(clock) "
                + "= \(holder) \(clock)",
        ]
        let gateExpected = [
            "scoreboard objectives add \(clock) dummy",
            "scoreboard objectives add \(playing) dummy",
            "scoreboard objectives add \(seen) dummy",
            "scoreboard objectives add \(ownerObjective) dummy",
            wrap(gate, "function \(base)_sched"),
        ]
        if tickLines != gateExpected {
            add("tick 不是单行门控 dispatch："
                + tickLines.joined(separator: " | "))
        }
        lastIndex = -1
        for expected in tickExpected {
            if let index = schedLines.firstIndex(of: expected) {
                if index < lastIndex {
                    add("sched 调度顺序错误：\(expected)")
                }
                lastIndex = index
            } else {
                add("sched 调度缺（\(syntax.label)）：\(expected)")
            }
        }
        var duration: Int?
        for line in schedLines.reversed()
        where line.hasPrefix("scoreboard players set @a[scores={") {
            if let clockRange = line.range(of: "\(clock)="),
               let dots = line.range(
                   of: "..}]",
                   range: clockRange.upperBound..<line.endIndex),
               let end = Int(line[
                   clockRange.upperBound..<dots.lowerBound]) {
                duration = end - 1
            }
            break
        }
        guard let duration, duration >= 0 else {
            add("sched 调度缺结尾关开关行")
            return problems
        }
        // 动态桶（27.8.23）：范围从 sched dispatch
        // 真解析，连续覆盖 0...duration+1，每桶
        // 行数 <=2000（functionCommandLimit 10000
        // 的安全余量，单文件整曲会截断丢音）。
        var bucketRanges: [(lo: Int, hi: Int)] = []
        let dispatchPattern = "\(clock)=(\\d+)\\.\\.(\\d+)"
        for line in schedLines
        where line.contains(" function \(base)_b") {
            guard let regex = try? NSRegularExpression(
                    pattern: dispatchPattern),
                  let match = regex.firstMatch(
                    in: line,
                    range: NSRange(line.startIndex...,
                                   in: line)),
                  let loRange = Range(match.range(at: 1),
                                      in: line),
                  let hiRange = Range(match.range(at: 2),
                                      in: line),
                  let lo = Int(line[loRange]),
                  let hi = Int(line[hiRange])
            else {
                add("导出自检没过：调度范围读不出来（内部错误，请重试或换个函数名）："
                    + String(line.prefix(80)))
                continue
            }
            bucketRanges.append((lo, hi))
        }
        let bucketCount = bucketRanges.count
        if bucketCount == 0 {
            add("导出自检没过：没有生成调度桶（内部错误）")
            return problems
        }
        for (bucket, range) in bucketRanges.enumerated() {
            let expectedLo = bucket == 0
                ? 0 : bucketRanges[bucket - 1].hi + 1
            if range.lo != expectedLo || range.hi < range.lo {
                add("桶 \(bucket) 范围 \(range.lo)..\(range.hi)"
                    + " 不连续（期望 lo=\(expectedLo)）")
            }
            let selector = syntax == .international
                ? "@a[scores={\(playing)=1,"
                    + "\(ownerObjective)=\(owner),"
                    + "\(clock)=\(range.lo)..\(range.hi)},c=1]"
                : "@a[scores={\(playing)=1,"
                    + "\(ownerObjective)=\(owner),"
                    + "\(clock)=\(range.lo)..\(range.hi)}]"
            let expected = wrap(
                selector, "function \(base)_b\(bucket)")
            if schedLines.filter({ $0 == expected }).count != 1 {
                add("sched dispatch 桶 \(bucket) 不是恰 1 行")
            }
        }
        if bucketRanges.last?.hi != duration + 1 {
            add("末桶未盖住结束 tick \(duration + 1)")
        }
        let actualDispatch = schedLines.filter {
            $0.contains(" function \(base)_b")
        }
        if actualDispatch.count != bucketCount {
            add("sched dispatch 总行数 "
                + "\(actualDispatch.count) != 桶数 \(bucketCount)")
        }

        // 桶文件逐行真解析（与合并包校验共用
        // bucketLineProblems，逐首口径一致）
        var playsoundCount = 0
        var perTick: [Int: Int] = [:]
        for bucket in 0..<bucketCount {
            let name = "functions/\(base)_b\(bucket).mcfunction"
            guard byName[name] != nil else {
                add("行为包缺桶文件 \(name)")
                continue
            }
            let checked = bucketLineProblems(
                label: "桶 \(bucket)",
                bucketIndex: bucket,
                bucketCount: bucketCount,
                lines: lines(name),
                lo: bucketRanges[bucket].lo,
                hi: bucketRanges[bucket].hi,
                duration: duration, clock: clock,
                playing: playing, owner: owner,
                syntax: syntax)
            checked.problems.forEach(add)
            playsoundCount += checked.playsoundCount
            for (tick, count) in checked.perTick {
                perTick[tick, default: 0] += count
            }
        }
        // 多余函数文件（旧桶残留/函数名不一致）
        for name in byName.keys
        where name.hasPrefix("functions/")
            && name.hasSuffix(".mcfunction") {
            let stem = String(name.dropFirst("functions/".count)
                .dropLast(".mcfunction".count))
            if stem == base || stem == "\(base)_tick"
                || stem == "\(base)_sched"
                || stem == "\(base)_stop" {
                continue
            }
            let bucketPrefix = "\(base)_b"
            if stem.hasPrefix(bucketPrefix),
               let bucket = Int(
                   stem.dropFirst(bucketPrefix.count)),
               (0..<bucketCount).contains(bucket) {
                continue
            }
            add("行为包含多余函数文件：\(name)")
        }
        if playsoundCount != expectedNotes {
            add("playsound 条数 \(playsoundCount) "
                + "与期望 \(expectedNotes) 不一致")
        }
        for (tick, count) in perTick where count > maxNotesPerTick {
            add("tick \(tick) 有 \(count) 音，超过 "
                + "\(maxNotesPerTick)")
        }
        // 语法变体不串 + 禁止叠份（全包扫描，
        // 与合并包校验共用）
        packSyntaxProblems(
            entries: entries, syntax: syntax).forEach(add)
        return problems
    }

    static func validateFunctionPack(
        entries: [(name: String, data: Data)],
        expectedFunction: String, expectedNotes: Int,
        expectedSyntax: WCCommandSyntax = .netease,
        expectedUUID: String? = nil,
        expectedVersion: [Int]? = nil
    ) throws {
        let problems = functionPackProblems(
            entries: entries, expectedFunction: expectedFunction,
            expectedNotes: expectedNotes,
            expectedSyntax: expectedSyntax,
            expectedUUID: expectedUUID,
            expectedVersion: expectedVersion)
        guard problems.isEmpty else {
            throw WCError("函数包自检失败："
                + problems.joined(separator: "；"))
        }
    }

    /// .mcpack 数据版自检（生成后/注入前回读）。
    static func validateFunctionPack(
        data: Data, expectedFunction: String,
        expectedNotes: Int,
        expectedSyntax: WCCommandSyntax = .netease,
        expectedUUID: String? = nil,
        expectedVersion: [Int]? = nil
    ) throws {
        let temp = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "wc-validate-\(UUID().uuidString).mcpack")
        defer { try? FileManager.default.removeItem(at: temp) }
        try data.write(to: temp)
        let reader: WCZipReader
        do {
            reader = try WCZipReader(url: temp)
        } catch {
            throw WCError("函数包自检失败：行为包不是有效 zip"
                + "（\(error.localizedDescription)）")
        }
        defer { reader.close() }
        var entries: [(name: String, data: Data)] = []
        for meta in reader.entries where !meta.name.hasSuffix("/") {
            entries.append((
                name: meta.name,
                data: try reader.entryData(
                    meta, maxBytes: 128 * 1024 * 1024)))
        }
        try validateFunctionPack(
            entries: entries, expectedFunction: expectedFunction,
            expectedNotes: expectedNotes,
            expectedSyntax: expectedSyntax,
            expectedUUID: expectedUUID,
            expectedVersion: expectedVersion)
    }

    /// 合并包真解析自检（独立校验器，不循环
    /// 单包校验）：tick.json 精确一份共享注册、
    /// manifest 描述列全部歌/总音符/语法、文件
    /// 白名单（每首 start/stop/桶 + 共享
    /// tick/sched，无每首 tick/sched）、共享
    /// tick 精确形态、每首标记段
    /// seen-reset/joiner/holder/sync/dispatch/
    /// end 恰一次且桶范围连续 0..duration+1、
    /// 每首 start/stop 精确行、桶逐首解析
    /// playsound 数与每 tick<=24（逐首不求和）、
    /// owner 两两不同非零、全包语法/叠份扫描。
    static func mergedFunctionPackProblems(
        entries: [(name: String, data: Data)],
        batchBase: String,
        songs: [(base: String, expectedNotes: Int)],
        expectedSyntax syntax: WCCommandSyntax = .netease,
        expectedUUID: String? = nil,
        expectedVersion: [Int]? = nil
    ) -> [String] {
        var problems: [String] = []
        func add(_ problem: String) {
            if problems.count < 50 {
                problems.append(problem)
            } else if problems.count == 50 {
                problems.append("…其余问题省略")
            }
        }
        var byName: [String: Data] = [:]
        for entry in entries {
            if byName[entry.name] != nil {
                add("合并包条目重复：\(entry.name)")
            }
            byName[entry.name] = entry.data
        }
        func lines(_ name: String) -> [String] {
            guard let data = byName[name] else { return [] }
            return String(decoding: data, as: UTF8.self)
                .split(separator: "\n",
                       omittingEmptySubsequences: false)
                .map(String.init)
        }
        func commandLines(_ name: String) -> [String] {
            lines(name).filter {
                !$0.isEmpty && !$0.hasPrefix("#")
            }
        }
        func wrap(_ selector: String, _ command: String)
            -> String {
            executeWrap(
                syntax: syntax, selector: selector,
                atEyeHeight: false, command: command)
        }
        if !isBatchReservedName(batchBase)
            || batchBase == "batch" {
            add("batchBase 不是 batch_<6位哈希>：\(batchBase)")
        }
        if Set(songs.map { $0.base }).count != songs.count {
            add("合并包内函数名重复")
        }
        let owners = songs.map {
            ownerId(functionName: $0.base)
        }
        if owners.contains(0)
            || Set(owners).count != owners.count {
            add("合并包 ownerId 撞号或为零：\(owners)")
        }
        let clock = clockObjective(functionName: batchBase)
        let playing = playingObjective(
            functionName: batchBase)
        let seen = seenObjective(functionName: batchBase)
        let holder = clockHolder(functionName: batchBase)
        let totalNotes = songs.reduce(0) {
            $0 + $1.expectedNotes
        }

        // manifest 真解析
        if let data = byName["manifest.json"],
           let object = try? JSONSerialization.jsonObject(
               with: data) as? [String: Any],
           let header = object["header"] as? [String: Any] {
            if (object["format_version"] as? NSNumber)?
                .intValue != 2 {
                add("合并包 manifest format_version 不是 2")
            }
            let description =
                header["description"] as? String ?? ""
            for song in songs
            where !description.contains(
                "/function \(song.base)") {
                add("合并包 manifest 描述缺 "
                    + "/function \(song.base)")
            }
            if !description.contains("\(totalNotes) 音") {
                add("合并包 manifest 总音数与期望不一致")
            }
            if !description.contains(syntax.label) {
                add("合并包 manifest 描述语法不是"
                    + syntax.label)
            }
            let engine = (header["min_engine_version"]
                as? [Any])?.compactMap {
                    ($0 as? NSNumber)?.intValue
                }
            if engine != [1, 16, 0] {
                add("合并包 manifest min_engine_version "
                    + "不是 [1,16,0]")
            }
            let headerUUID = header["uuid"] as? String
            if headerUUID.flatMap({
                UUID(uuidString: $0)
            }) == nil {
                add("合并包 manifest header uuid 不合法")
            }
            if let expectedUUID, headerUUID != expectedUUID {
                add("合并包 manifest header uuid 与期望不一致")
            }
            let headerVersion = (header["version"]
                as? [Any])?.compactMap {
                    ($0 as? NSNumber)?.intValue
                }
            if headerVersion?.count != 3
                || (headerVersion?.contains {
                    !(0...255).contains($0)
                } ?? true) {
                add("合并包 manifest header version 不合法")
            }
            if let expectedVersion,
               headerVersion != expectedVersion {
                add("合并包 manifest header version "
                    + "与期望不一致")
            }
            let modules = object["modules"]
                as? [[String: Any]]
            let dataModules = modules?.filter {
                ($0["type"] as? String) == "data"
            } ?? []
            if dataModules.count != 1 {
                add("合并包 manifest data 模块不是恰好一个")
            } else if let module = dataModules.first {
                let moduleUUID = module["uuid"] as? String
                if moduleUUID.flatMap({
                    UUID(uuidString: $0)
                }) == nil || moduleUUID == headerUUID {
                    add("合并包 manifest module uuid 不合法")
                }
                let moduleVersion = (module["version"]
                    as? [Any])?.compactMap {
                        ($0 as? NSNumber)?.intValue
                    }
                if moduleVersion != headerVersion {
                    add("合并包 manifest module version "
                        + "与 header 不一致")
                }
            }
        } else {
            add("合并包缺 manifest.json 或解析失败")
        }

        // tick.json 精确一份共享注册
        if let data = byName["functions/tick.json"],
           let object = try? JSONSerialization.jsonObject(
               with: data) as? [String: Any],
           let values = object["values"] as? [String] {
            if values != ["\(batchBase)_tick"] {
                add("合并包 tick.json 注册不是恰 "
                    + "[\(batchBase)_tick]：\(values)")
            }
        } else {
            add("合并包缺 functions/tick.json 或解析失败")
        }

        // 共享 tick 精确形态：四目标 + 单门
        let tickName =
            "functions/\(batchBase)_tick.mcfunction"
        let schedName =
            "functions/\(batchBase)_sched.mcfunction"
        let tickExpected = [
            "scoreboard objectives add \(clock) dummy",
            "scoreboard objectives add \(playing) dummy",
            "scoreboard objectives add \(seen) dummy",
            "scoreboard objectives add \(ownerObjective) dummy",
            wrap("@a[scores={\(playing)=1},c=1]",
                 "function \(batchBase)_sched"),
        ]
        if commandLines(tickName) != tickExpected {
            add("合并包共享 tick 不是四目标+单门形态："
                + commandLines(tickName)
                    .joined(separator: " | "))
        }

        // 共享 sched：公共头 + 每首标记段
        let schedLines = lines(schedName)
            .filter { !$0.isEmpty }
        let markerIndices = schedLines.indices.filter {
            schedLines[$0].hasPrefix(mergedSongMarkerPrefix)
        }
        let markers = markerIndices.map {
            String(schedLines[$0].dropFirst(
                mergedSongMarkerPrefix.count))
        }
        if markers != songs.map { $0.base } {
            add("合并包 sched 标记段不是按选曲顺序每首恰一段："
                + markers.joined(separator: ","))
        }
        let headLines = (markerIndices.first.map {
            Array(schedLines[..<$0])
        } ?? schedLines).filter { !$0.hasPrefix("#") }
        let headExpected = [
            "scoreboard objectives add \(clock) dummy",
            "scoreboard objectives add \(playing) dummy",
            "scoreboard objectives add \(seen) dummy",
            "scoreboard objectives add \(ownerObjective) dummy",
            "scoreboard players add @a \(playing) 0",
            "scoreboard players add @a \(seen) 0",
            "scoreboard players add @a \(ownerObjective) 0",
        ]
        if headLines != headExpected {
            add("合并包 sched 公共头不是目标+初始化："
                + headLines.joined(separator: " | "))
        }
        var bucketCounts: [String: Int] = [:]
        var durations: [String: Int] = [:]
        var rangesByBase: [String: [(lo: Int, hi: Int)]] = [:]
        for (position, song) in songs.enumerated() {
            let base = song.base
            let owner = ownerId(functionName: base)
            guard position < markerIndices.count,
                  markers[position] == base else {
                bucketCounts[base] = 0
                continue
            }
            let start = markerIndices[position] + 1
            let end = position + 1 < markerIndices.count
                ? markerIndices[position + 1]
                : schedLines.count
            let segment = Array(schedLines[start..<end])
            if segment.contains(where: {
                $0.hasPrefix("#")
            }) {
                add("合并包 \(base) 标记段含注释行")
            }
            // dispatch 范围/桶号真解析
            var ranges: [(lo: Int, hi: Int)] = []
            var bucketIndices: [Int] = []
            let rangePattern =
                "\(clock)=(\\d+)\\.\\.(\\d+)"
            for line in segment
            where line.contains(" function \(base)_b") {
                if let regex = try? NSRegularExpression(
                        pattern: rangePattern),
                   let match = regex.firstMatch(
                       in: line,
                       range: NSRange(
                           line.startIndex..., in: line)),
                   let loRange = Range(
                       match.range(at: 1), in: line),
                   let hiRange = Range(
                       match.range(at: 2), in: line),
                   let lo = Int(line[loRange]),
                   let hi = Int(line[hiRange]) {
                    ranges.append((lo, hi))
                } else {
                    add("合并包 \(base) dispatch 范围"
                        + "读不出来："
                        + String(line.prefix(80)))
                }
                if let tail = line.components(
                        separatedBy: " function \(base)_b")
                        .last,
                   let bucket = Int(tail) {
                    bucketIndices.append(bucket)
                }
            }
            bucketCounts[base] = ranges.count
            rangesByBase[base] = ranges
            if bucketIndices != Array(0..<ranges.count) {
                add("合并包 \(base) dispatch 桶号不连续："
                    + "\(bucketIndices)")
            }
            // duration 由 end 行解析
            var duration: Int?
            if let last = segment.last,
               let clockRange = last.range(of: "\(clock)="),
               let dots = last.range(
                   of: "..}]",
                   range: clockRange.upperBound..<last.endIndex),
               let endTick = Int(last[
                   clockRange.upperBound..<dots.lowerBound]) {
                duration = endTick - 1
            }
            guard let duration, duration >= 0 else {
                add("合并包 \(base) 标记段缺 end 行")
                continue
            }
            durations[base] = duration
            for (bucket, range) in ranges.enumerated() {
                let expectedLo = bucket == 0
                    ? 0 : ranges[bucket - 1].hi + 1
                if range.lo != expectedLo
                    || range.hi < range.lo {
                    add("合并包 \(base) 桶 \(bucket) 范围 "
                        + "\(range.lo)..\(range.hi) 不连续")
                }
            }
            if ranges.last?.hi != duration + 1 {
                add("合并包 \(base) 末桶未盖住结束 tick "
                    + "\(duration + 1)")
            }
            // 标记段精确形态重建比对
            let gate = "@a[scores={\(playing)=1,"
                + "\(ownerObjective)=\(owner)},c=1]"
            let joiners =
                "@a[scores={\(playing)=0,\(seen)=0}]"
            var expected: [String] = []
            if owner > 1 {
                expected.append(wrap(
                    gate,
                    "scoreboard players set "
                        + "@a[scores={\(seen)=1..\(owner - 1)}] "
                        + "\(seen) 0"))
            }
            expected.append(wrap(
                gate,
                "scoreboard players set "
                    + "@a[scores={\(seen)=\(owner + 1)..}] "
                    + "\(seen) 0"))
            expected.append(wrap(
                gate,
                "scoreboard players operation "
                    + "\(joiners) \(clock) = \(holder) \(clock)"))
            expected.append(wrap(
                gate,
                "scoreboard players set "
                    + "\(joiners) \(ownerObjective) \(owner)"))
            expected.append(wrap(
                gate,
                "scoreboard players set "
                    + "\(joiners) \(playing) 1"))
            expected.append(wrap(
                gate,
                "scoreboard players add "
                    + "\(holder) \(clock) 1"))
            expected.append(
                "scoreboard players operation "
                + "@a[scores={\(playing)=1,"
                + "\(ownerObjective)=\(owner)}] \(clock) "
                + "= \(holder) \(clock)")
            for (bucket, range) in ranges.enumerated() {
                let selector = syntax == .international
                    ? "@a[scores={\(playing)=1,"
                        + "\(ownerObjective)=\(owner),"
                        + "\(clock)=\(range.lo)..\(range.hi)},c=1]"
                    : "@a[scores={\(playing)=1,"
                        + "\(ownerObjective)=\(owner),"
                        + "\(clock)=\(range.lo)..\(range.hi)}]"
                expected.append(wrap(
                    selector,
                    "function \(base)_b\(bucket)"))
            }
            expected.append(
                "scoreboard players set "
                + "@a[scores={\(ownerObjective)=\(owner),"
                + "\(clock)=\(duration + 1)..}] "
                + "\(playing) 0")
            if segment != expected {
                add("合并包 \(base) 标记段形态不精确"
                    + "（seen-reset/joiner/holder/sync/"
                    + "dispatch/end 须恰一次且顺序固定）")
            }
        }

        // 文件白名单
        var expectedNames: Set<String> = [
            "manifest.json", "functions/tick.json",
            tickName, schedName,
        ]
        for song in songs {
            expectedNames.insert(
                "functions/\(song.base).mcfunction")
            expectedNames.insert(
                "functions/\(song.base)_stop.mcfunction")
            for bucket in 0..<(bucketCounts[song.base] ?? 0) {
                expectedNames.insert(
                    "functions/\(song.base)_b\(bucket).mcfunction")
            }
            for suffix in ["_tick", "_sched"]
            where byName[
                "functions/\(song.base)\(suffix).mcfunction"
            ] != nil {
                add("合并包含每首独立调度文件 "
                    + "\(song.base)\(suffix)，应共用共享调度")
            }
        }
        for name in expectedNames where byName[name] == nil {
            add("合并包缺文件 \(name)")
        }
        for name in byName.keys
        where !expectedNames.contains(name) {
            add("合并包含白名单外文件：\(name)")
        }

        // 每首 start/stop 精确行 + 桶逐首解析
        for song in songs {
            let base = song.base
            let owner = ownerId(functionName: base)
            let startLines = commandLines(
                "functions/\(base).mcfunction")
            let startExpected = [
                "scoreboard objectives add \(clock) dummy",
                "scoreboard objectives add \(playing) dummy",
                "scoreboard objectives add \(seen) dummy",
                "scoreboard objectives add \(ownerObjective) dummy",
                "gamerule maxcommandchainlength 1000000",
                "gamerule functioncommandlimit 1000000",
                "stopsound @a",
                "scoreboard players set @a \(clock) -1",
                "scoreboard players set @a \(playing) 1",
                "scoreboard players set @a \(seen) 0",
                "scoreboard players set @a "
                    + "\(ownerObjective) \(owner)",
                "scoreboard players set \(holder) \(clock) -1",
            ]
            if Array(startLines.prefix(startExpected.count))
                != startExpected
                || startLines.count != startExpected.count + 1
                || !(startLines.last?.hasPrefix(
                        "tellraw @a ") ?? false)
                || rawTextValue(of: startLines.last ?? "")?
                    .contains("/function \(base)_stop") != true {
                add("合并包 \(base) start 行不精确："
                    + startLines.joined(separator: " | "))
            }
            let stopExpected = [
                "scoreboard players set @s \(playing) 0",
                "scoreboard players set @s \(seen) \(owner)",
                "scoreboard players set @s \(ownerObjective) 0",
                "stopsound @s",
            ]
            if commandLines(
                "functions/\(base)_stop.mcfunction"
            ) != stopExpected {
                add("合并包 \(base) stop 不是只停执行者"
                    + "且 seen=ownerId 四行")
            }
            guard let duration = durations[base],
                  let ranges = rangesByBase[base] else {
                continue
            }
            var playsoundCount = 0
            var perTick: [Int: Int] = [:]
            for (bucket, range) in ranges.enumerated() {
                let name =
                    "functions/\(base)_b\(bucket).mcfunction"
                guard byName[name] != nil else { continue }
                let checked = bucketLineProblems(
                    label: "\(base) 桶 \(bucket)",
                    bucketIndex: bucket,
                    bucketCount: ranges.count,
                    lines: lines(name),
                    lo: range.lo, hi: range.hi,
                    duration: duration, clock: clock,
                    playing: playing, owner: owner,
                    syntax: syntax)
                checked.problems.forEach(add)
                playsoundCount += checked.playsoundCount
                for (tick, count) in checked.perTick {
                    perTick[tick, default: 0] += count
                }
            }
            if playsoundCount != song.expectedNotes {
                add("合并包 \(base) playsound 条数 "
                    + "\(playsoundCount) 与期望 "
                    + "\(song.expectedNotes) 不一致")
            }
            for (tick, count) in perTick
            where count > maxNotesPerTick {
                add("合并包 \(base) tick \(tick) 有 "
                    + "\(count) 音，超过 \(maxNotesPerTick)")
            }
        }

        // 全包语法/叠份扫描 + 每首调度引用扫描
        packSyntaxProblems(
            entries: entries, syntax: syntax).forEach(add)
        for entry in entries
        where entry.name.hasSuffix(".mcfunction") {
            let text = String(
                decoding: entry.data, as: UTF8.self)
            for song in songs
            where text.contains("function \(song.base)_tick")
                || text.contains(
                    "function \(song.base)_sched") {
                add("合并包 \(entry.name) 引用每首独立"
                    + "调度 \(song.base)_tick/_sched")
            }
        }
        return problems
    }

    static func validateMergedFunctionPack(
        entries: [(name: String, data: Data)],
        batchBase: String,
        songs: [(base: String, expectedNotes: Int)],
        expectedSyntax: WCCommandSyntax = .netease,
        expectedUUID: String? = nil,
        expectedVersion: [Int]? = nil
    ) throws {
        let problems = mergedFunctionPackProblems(
            entries: entries, batchBase: batchBase,
            songs: songs, expectedSyntax: expectedSyntax,
            expectedUUID: expectedUUID,
            expectedVersion: expectedVersion)
        guard problems.isEmpty else {
            throw WCError("合并函数包自检失败："
                + problems.joined(separator: "；"))
        }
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
                    // 空文件无魔数=明文，只与解密目标对齐；
                    // 加密目标须补魔数头，不能算已对齐。
                    if size == 0 { return target != .encrypted }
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
                functionName(outputName: outputName),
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
