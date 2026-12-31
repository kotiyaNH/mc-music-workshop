import Foundation

/// 存档注入：把结构模板写进存档副本的 LevelDB，
/// 原存档只读。输入加密/解密自动识别（网易加密自动
/// 解密读取 MANIFEST/表），输出按 opt.saveEncryption
/// （加密沿用输入密钥，无输入密钥用默认密钥）。
/// 探测平台语法只作建议/警告，绝不强制改写用户明确
/// 选择；自动档才按探测走。写后回校验通过才原子改名
/// 到输出，失败只删自建临时文件。
enum WCInjector {

    static let maxSaveBytes = 1024 * 1024 * 1024

    // MARK: - 探测（只读）

    /// 探测存档：db 前缀、MANIFEST、存活表数、平台语法、
    /// 命令开关。探测失败不抛错给语法项（warning 说明），
    /// 但结构性损坏（无 db/CURRENT、MANIFEST 坏）抛错。
    static func probe(saveURL: URL) throws -> WCProbeResult {
        let reader = try WCZipReader(url: saveURL)
        defer { reader.close() }
        let dbPrefix = try locateDbPrefix(reader)
        let walNote = walWarning(reader, dbPrefix: dbPrefix)
        let detection = try WCSaveCrypto.detect(
            reader: reader, dbPrefix: dbPrefix)
        let (manifestName, info, _) = try readManifest(
            reader, dbPrefix: dbPrefix, detection: detection)
        let level = probeLevelDat(reader)
        let stateNote = detection.state == .encrypted
            ? "存档为网易加密，注入时自动解密读取"
            : "存档为解密明文"
        let root = String(dbPrefix.dropLast("db/".count))
        let existing = existingFunctionNames(
            reader: reader, root: root)
        return WCProbeResult(
            saveEncryption: detection.state,
            detectedSyntax: level.syntax,
            commandsEnabled: level.commandsEnabled,
            dbPrefix: dbPrefix,
            manifestName: manifestName,
            liveTableCount: info.liveTables.count,
            warning: [level.warning, stateNote, walNote]
                .compactMap { $0 }.joined(separator: "；"),
            spawnX: level.spawn?.0,
            spawnY: level.spawn?.1,
            spawnZ: level.spawn?.2,
            existingFunctionNames: existing)
    }

    /// 扫存档已有外来函数名 stem（只读条目表）：
    /// 工坊自有旧包（mcw_<本族>）同族函数是上次
    /// 注入的自己，重复注入替换更新，不进重名
    /// 校验集；外来包同名仍拦。
    static func existingFunctionNames(
        reader: WCZipReader, root: String
    ) -> [String] {
        let prefix = root + "behavior_packs/"
        return reader.entries.compactMap { meta in
            guard meta.name.hasPrefix(prefix),
                  meta.name.hasSuffix(".mcfunction")
            else { return nil }
            let relative = String(
                meta.name.dropFirst(prefix.count))
            let parts = relative.split(separator: "/")
            guard parts.count == 3,
                  parts[1] == "functions" else {
                return nil
            }
            let stem = String(parts[2].dropLast(
                ".mcfunction".count))
            guard !WCMcFolder.isOwnWorkshopPackStem(
                pack: String(parts[0]), stem: stem)
            else { return nil }
            return stem
        }
    }

    struct LevelProbe {
        var syntax: WCCommandSyntax?
        var commandsEnabled: Bool?
        var entryName: String?
        var patchedData: Data?
        var warning: String?
        /// level.dat 存在但解析失败（一步注入据此
        /// 明示拒绝，不假装已开命令开关）。
        var parseFailed = false
        /// 存档出生点 SpawnX/Y/Z（塔默认坐标用）。
        var spawn: (Int, Int, Int)?
    }

    /// 命令开关字段名（根字段与嵌套 gamerule
    /// compound 内同名，大小写变体一并认）。
    /// 每组是同一开关的大小写变体：组内任一为 1
    /// 且无显式 0 即算开，缺失只补组内第一个名，
    /// 不因变体缺席误判原本未开。
    static let commandFlagGroups = [
        ["cheatsEnabled"],
        ["commandsEnabled"],
        ["commandblocksenabled", "commandBlocksEnabled"],
    ]

    /// 给 level.dat 字段开命令开关：根字段缺失
    /// 也写、为 0 改 1；嵌套 gamerule/gamerules
    /// compound 存在时里面同名字段一并开（嵌套
    /// 值可能覆盖根字段，只改根会被盖回去）。
    /// 返回 (新字段, 原本是否已全开, 是否改动)。
    static func patchCommandFlags(
        _ fields: [(String, WCNbtValue)]
    ) -> (fields: [(String, WCNbtValue)],
          originallyEnabled: Bool, changed: Bool) {
        var result = fields
        var originallyEnabled = true
        var changed = false
        func patch(
            _ list: [(String, WCNbtValue)],
            createMissing: Bool
        ) -> [(String, WCNbtValue)] {
            var list = list
            for group in commandFlagGroups {
                var present = false
                for idx in list.indices
                where group.contains(list[idx].0) {
                    present = true
                    if list[idx].1.intValue != 1 {
                        originallyEnabled = false
                        changed = true
                        list[idx] = (list[idx].0, .byteVal(1))
                    }
                }
                if !present, createMissing {
                    originallyEnabled = false
                    changed = true
                    list.append((group[0], .byteVal(1)))
                }
            }
            return list
        }
        result = patch(result, createMissing: true)
        for idx in result.indices {
            let lower = result[idx].0.lowercased()
            guard lower == "gamerule" || lower == "gamerules",
                  case .compoundVal(let nested)
                    = result[idx].1 else { continue }
            // 嵌套里只改已有字段：嵌套缺字段不
            // 覆盖根字段，不误判原本未开。
            result[idx] = (result[idx].0, .compoundVal(
                patch(nested, createMissing: false)))
        }
        return (result, originallyEnabled, changed)
    }

    /// level.dat 字节开命令开关（一步注入目录版
    /// 与 zip 版共用）：existing 为 nil（缺失）时
    /// 用内置模板补写一份并开开关，明示补写；
    /// 解析失败抛错，不拿模板覆盖损坏的原文件。
    static func patchedLevelDatData(
        existing: Data?
    ) throws -> (data: Data, originallyEnabled: Bool,
                 created: Bool) {
        let raw: Data
        let created: Bool
        if let existing {
            raw = existing
            created = false
        } else {
            raw = try WCLevelDatTemplate.data()
            created = true
        }
        guard raw.count > 8 else {
            throw WCError("level.dat 太小，无法开命令开关")
        }
        let fields = try WCNbtReader(data: raw.subdata(
            in: (raw.startIndex + 8)..<raw.endIndex))
            .readTypedRootFields()
        let patched = patchCommandFlags(fields)
        let nbt = try WCNbtTypedWriter.writeCompound(
            name: "", fields: patched.fields)
        var out = Data()
        out.append(raw.prefix(4))
        for i in 0..<4 {
            out.append(UInt8((nbt.count >> (8 * i)) & 0xFF))
        }
        out.append(nbt)
        return (out, patched.originallyEnabled && !created,
                created)
    }

    /// 校验 level.dat 命令开关已全开（根+嵌套）。
    static func levelDatCommandsEnabled(
        _ data: Data
    ) -> Bool {
        guard data.count > 8,
              let fields = try? WCNbtReader(
                data: data.subdata(
                    in: (data.startIndex + 8)..<data.endIndex))
                .readTypedRootFields()
        else { return false }
        return patchCommandFlags(fields).originallyEnabled
    }

    private static func locateDbPrefix(
        _ reader: WCZipReader
    ) throws -> String {
        if reader.meta(named: "db/CURRENT") != nil { return "db/" }
        // 必须以 "/db/CURRENT" 结尾：裸 hasSuffix 会把
        // "adb/CURRENT" 这类无关目录误认成数据库。
        if let found = reader.entries.first(
            where: { $0.name.hasSuffix("/db/CURRENT") }) {
            return String(found.name.dropLast("CURRENT".count))
        }
        throw WCError("存档里找不到 db/CURRENT，不是世界存档")
    }

    /// WAL 非空只警告不拒绝（kotiya 拍板）：真实网易
    /// 存档 .log 常非空，一票否决等于注入恒不可用。
    /// .log 条目原样拷贝进副本，警告提醒最近改动
    /// 可能未落盘、注入副本可能漏掉这部分。
    private static func walWarning(
        _ reader: WCZipReader, dbPrefix: String
    ) -> String? {
        guard let wal = reader.entries.first(where: { entry in
            entry.rawSize > 0
                && entry.name.hasPrefix(dbPrefix)
                && !entry.name.dropFirst(dbPrefix.count).contains("/")
                && entry.name.lowercased().hasSuffix(".log")
        }) else { return nil }
        let walName = String(wal.name.dropFirst(dbPrefix.count))
        return "注意：存档数据库日志非空（db/\(walName) "
            + "\(wal.rawSize) 字节），最近改动可能未落盘，"
            + "注入副本可能漏掉这部分；日志已原样保留。"
            + "若进游戏异常，请先在游戏里正常保存退出后"
            + "重新导出存档再注入"
    }

    /// 读 MANIFEST（加密输入先解密）：返回名、解析信息
    /// 与 MANIFEST 明文字节（注入追加 edit 用）。
    private static func readManifest(
        _ reader: WCZipReader, dbPrefix: String,
        detection: WCSaveCrypto.Detection
    ) throws -> (name: String, info: WCLevelDb.ManifestInfo,
                 plainBytes: Data) {
        let manifestName = String(
            decoding: detection.currentPlain, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !manifestName.isEmpty, !manifestName.contains("/"),
              !manifestName.contains("\\"), manifestName != ".."
        else {
            throw WCError("存档 CURRENT 指向的 MANIFEST 名不合法")
        }
        guard let manifestMeta = reader.meta(
            named: dbPrefix + manifestName) else {
            throw WCError("存档缺少 MANIFEST 文件")
        }
        let manifestPlain = try WCSaveCrypto.plainData(
            try reader.entryData(
                manifestMeta, maxBytes: 16 * 1024 * 1024),
            entryLabel: "db/\(manifestName)", key: detection.key,
            validate: {
                (try? WCLevelDb.parseManifest($0)) != nil
            })
        return (manifestName,
                try WCLevelDb.parseManifest(manifestPlain),
                manifestPlain)
    }

    /// 读 level.dat 判网易/国际 + 命令开关；开关
    /// 缺失或为 0 都生成副本 patch 写 1（根字段
    /// + 嵌套 gamerule，原存档不动），否则注入
    /// 成功也无声。level.dat 整个缺失时 entryName
    /// 为 nil，一步注入据此补写模板（见
    /// patchedLevelDatData(existing: nil)）。
    static func probeLevelDat(
        _ reader: WCZipReader
    ) -> LevelProbe {
        let entry = reader.meta(named: "level.dat")
            ?? reader.entries
                .filter { $0.name.hasSuffix("/level.dat") }
                .min { $0.name.count < $1.name.count }
        guard let entry else {
            return LevelProbe(
                syntax: nil, commandsEnabled: nil, entryName: nil,
                patchedData: nil,
                warning: "存档里找不到 level.dat，未能探测平台语法，"
                    + "已按所选语法注入（函数注入会补写一份"
                    + "并打开命令开关）；若无声请换语法重试")
        }
        do {
            let raw = try reader.entryData(
                entry, maxBytes: 4 * 1024 * 1024)
            guard raw.count > 8 else {
                throw WCError("level.dat 太小")
            }
            let fields = try WCNbtReader(data: raw.subdata(
                in: (raw.startIndex + 8)..<raw.endIndex))
                .readTypedRootFields()
            let syntax: WCCommandSyntax = fields.contains {
                $0.0.hasPrefix("netease") || $0.0 == "prid"
            } ? .netease : .international
            let patched = try patchedLevelDatData(existing: raw)
            func fieldInt(_ name: String) -> Int? {
                fields.first { $0.0 == name }?.1.intValue
            }
            let spawn: (Int, Int, Int)? =
                if let x = fieldInt("SpawnX"),
                   let y = fieldInt("SpawnY"),
                   let z = fieldInt("SpawnZ") {
                    (x, y, z)
                } else { nil }
            return LevelProbe(
                syntax: syntax,
                commandsEnabled: patched.originallyEnabled,
                entryName: entry.name,
                patchedData: patched.originallyEnabled
                    ? nil : patched.data,
                warning: patched.originallyEnabled
                    ? nil
                    : "存档命令开关原为关/未声明，"
                        + "已在副本打开（含嵌套 gamerule）",
                spawn: spawn)
        } catch {
            return LevelProbe(
                syntax: nil, commandsEnabled: nil,
                entryName: entry.name, patchedData: nil,
                warning: "未能探测存档平台"
                    + "（\(error.localizedDescription)），"
                    + "已按所选语法注入；若无声请换语法重试",
                parseFailed: true)
        }
    }

    // MARK: - 注入

    /// 注入到 outputURL（原子落盘 + 回校验真回执）。
    /// commandStyle 三档：follow 按探测（探测不到用网易建议），
    /// 明确选择永远优先、与探测不一致只在回执 warning 明说。
    /// opt.syntax 在注入时被解析结果覆盖（其余设置不变）。
    static func inject(
        saveURL: URL, outputURL: URL, song: WCSong,
        opt: WCOptions, commandStyle: WCCommandStyle,
        fileName: String,
        onProgress: @escaping WCProgress = { _, _ in },
        cancel: WCCancelToken? = nil
    ) throws -> WCReceipt {
        try WCAtomicFile.guardNotAlias(
            input: saveURL, output: outputURL,
            message: "注入输出不能覆盖原存档")
        let size = try saveURL.resourceValues(
            forKeys: [.fileSizeKey]).fileSize
        guard let size else {
            throw WCError("无法读取存档文件大小，请重新选择存档 zip")
        }
        guard size <= maxSaveBytes else {
            throw WCError("存档太大了（超过 1GB），无法注入")
        }
        let parent = outputURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: parent, withIntermediateDirectories: true)
        let tempURL = parent.appendingPathComponent(
            ".wc-inject-\(UUID().uuidString).tmp")
        do {
            let result = try injectStreaming(
                saveURL: saveURL, tempURL: tempURL, song: song,
                opt: opt, commandStyle: commandStyle,
                onProgress: onProgress, cancel: cancel)
            // 改名前复核别名 + 回校验临时产物
            try WCAtomicFile.guardNotAlias(
                input: saveURL, output: outputURL,
                message: "注入输出不能覆盖原存档")
            try verifyInjected(
                tempURL: tempURL, dbPrefix: result.dbPrefix,
                manifestName: result.manifestName,
                newFileNum: result.newFileNum,
                templateKey: result.templateKey,
                outputEncryption: result.outputEncryption,
                key: result.outputKey)
            try WCAtomicFile.renameReplacing(
                temp: tempURL, destination: outputURL)
            onProgress(1, result.warning
                .map { "导出完成（\($0)）" } ?? "导出完成")
            let attrs = try FileManager.default
                .attributesOfItem(atPath: outputURL.path)
            let byteCount = (attrs[.size] as? NSNumber)?.intValue ?? 0
            return WCReceipt(
                kind: .injectSave, fileName: fileName,
                url: outputURL, byteCount: byteCount,
                syntax: result.syntax, blocks: result.blocks,
                events: result.events, sizeX: result.size.0,
                sizeY: result.size.1, sizeZ: result.size.2,
                warning: result.warning, verified: true)
        } catch {
            try? FileManager.default.removeItem(at: tempURL)
            throw error
        }
    }

    private struct InjectResult {
        var syntax: WCCommandSyntax
        var warning: String?
        var blocks: Int
        var events: Int
        var size: (Int, Int, Int)
        var dbPrefix: String
        var manifestName: String
        var newFileNum: Int64
        var templateKey: Data
        var outputEncryption: WCSaveEncryption
        var outputKey: [UInt8]
    }

    private static func injectStreaming(
        saveURL: URL, tempURL: URL, song: WCSong,
        opt: WCOptions, commandStyle: WCCommandStyle,
        onProgress: @escaping WCProgress, cancel: WCCancelToken?
    ) throws -> InjectResult {
        let reader = try WCZipReader(url: saveURL)
        defer { reader.close() }
        guard reader.entries.count < 0xFFFF else {
            throw WCError(
                "存档条目数 \(reader.entries.count) 已达 zip 上限，"
                    + "无法注入")
        }
        let dbPrefix = try locateDbPrefix(reader)
        let walNote = walWarning(reader, dbPrefix: dbPrefix)
        // 输入加密状态自动识别；输出按 opt.saveEncryption，
        // 加密沿用输入密钥（明文输入用默认密钥）。
        let detection = try WCSaveCrypto.detect(
            reader: reader, dbPrefix: dbPrefix)
        let outputEncryption = opt.saveEncryption
        let outputKey = detection.key ?? WCSaveCrypto.defaultKey
        let level = probeLevelDat(reader)

        // 语法解析：自动档按探测，明确选择优先只警告。
        var warnings: [String] = []
        warnings.append(WCSaveCrypto.stateNote(
            input: detection.state, output: outputEncryption))
        if let walNote { warnings.append(walNote) }
        if let warning = level.warning { warnings.append(warning) }
        let effectiveSyntax: WCCommandSyntax
        if commandStyle == .follow {
            effectiveSyntax = level.syntax ?? .netease
        } else {
            effectiveSyntax = commandStyle.resolve(
                suggested: level.syntax ?? .netease)
            if let detected = level.syntax,
               detected != effectiveSyntax {
                warnings.append(
                    "警告：探测到存档是\(detected.label)，"
                        + "已按你选的\(effectiveSyntax.label)注入"
                        + "（未强制改写）；若进游戏无声请换语法重试")
            }
        }
        var effectiveOpt = opt
        effectiveOpt.syntax = effectiveSyntax
        // 预置结构名强制跟随模板名，防背包结构方块指向不存在模板。
        effectiveOpt.inventoryPreset.structureName = ""

        let estimate = WCEngine.estimate(song, effectiveOpt)
        if let limitError = estimate.limitError {
            throw WCError(limitError)
        }
        guard estimate.events > 0 else {
            throw WCError("当前没有可导出的命令：检查声部静音"
                + "是否把声部全关了。")
        }
        // 塔生成坐标：自定义 XYZ 或默认出生点附近；
        // 解析结果写进模板 structure_world_origin，
        // 回执明示占地范围，加载前先确认无建筑防盖。
        let origin = effectiveOpt.towerOrigin(
            sizeX: estimate.sizeX, spawn: level.spawn)
        effectiveOpt.towerOriginCustom = true
        effectiveOpt.towerX = origin.0
        effectiveOpt.towerY = origin.1
        effectiveOpt.towerZ = origin.2
        warnings.append(
            "塔生成坐标（占地最小角）"
            + " X \(origin.0) Y \(origin.1) Z \(origin.2)，"
            + "占地 X \(origin.0).."
            + "\(origin.0 + estimate.sizeX - 1)、"
            + "Y \(origin.1).."
            + "\(origin.1 + estimate.sizeY - 1)、"
            + "Z \(origin.2).."
            + "\(origin.2 + estimate.sizeZ - 1)；"
            + (opt.towerOriginCustom
               ? "自定义坐标。"
               : "默认出生点附近。")
            + "用结构方块在该坐标加载前，先确认"
            + "占地范围内没有建筑，避免覆盖。")
        let template = try WCExporter.buildStructure(
            song: song, opt: effectiveOpt,
            onProgress: { p, stage in onProgress(p * 0.45, stage) },
            cancel: cancel)

        let (manifestName, info, manifestBytes) = try readManifest(
            reader, dbPrefix: dbPrefix, detection: detection)
        let maxExisting = reader.entries
            .filter { $0.name.hasPrefix(dbPrefix) }
            .compactMap {
                WCLevelDb.fileNumberOf(
                    String($0.name.dropFirst(dbPrefix.count)))
            }
            .max() ?? 0
        let newFileNum = max(info.nextFile, maxExisting + 1)
        guard newFileNum >= 1, newFileNum <= 1_000_000_000 else {
            throw WCError("存档文件号异常，已拒绝注入")
        }

        // 扫描存活表最大 sequence；预置开启时找最新 ~local_player
        // （删除墓碑同样参与竞争，不让旧值复活）。
        var maxSeq = info.lastSequence
        var existingPlayer: Data?
        var existingPlayerSeq: Int64 = -1
        for num in info.liveTables.sorted() {
            try cancel?.check()
            let padded = String(
                format: "%06lld",
                locale: Locale(identifier: "en_US_POSIX"), num)
            guard let tableMeta = reader.meta(
                    named: dbPrefix + padded + ".ldb")
                    ?? reader.meta(named: dbPrefix + padded + ".sst")
            else {
                throw WCError(
                    "存档残缺：MANIFEST 引用的表文件 \(padded).ldb "
                        + "缺失，已拒绝注入。"
                        + "请重新导出完整存档后重试。")
            }
            let tableBytes = try WCSaveCrypto.plainData(
                try reader.entryData(
                    tableMeta, maxBytes: 256 * 1024 * 1024),
                entryLabel: "db/\(padded) 表文件",
                key: detection.key,
                validate: WCSaveCrypto.isLevelDbTablePlain)
            for (ikey, value) in try WCLevelDb.readTable(tableBytes)
            where ikey.count >= 8 {
                var tag: UInt64 = 0
                for i in 0..<8 {
                    tag |= UInt64(ikey[ikey.endIndex - 8 + i])
                        << UInt64(8 * i)
                }
                let recordSeq = Int64(bitPattern: tag >> 8)
                if recordSeq > maxSeq { maxSeq = recordSeq }
                if effectiveOpt.inventoryPreset.enabled,
                   ikey.count == WCExporter.localPlayerKey.count + 8,
                   ikey.prefix(WCExporter.localPlayerKey.count)
                       == WCExporter.localPlayerKey,
                   tag & 0xFF <= 1,
                   recordSeq > existingPlayerSeq {
                    existingPlayer = tag & 0xFF == 1 ? value : nil
                    existingPlayerSeq = recordSeq
                }
            }
        }
        onProgress(0.62, "扫描原存档数据库…")
        try cancel?.check()

        let templateKey = Data(
            ("structuretemplate_"
                + WCEngine.effectiveStructureName(effectiveOpt)).utf8)
        var records: [(Data, Data)] = [(templateKey, template)]
        if effectiveOpt.inventoryPreset.enabled {
            let size = (estimate.sizeX, estimate.sizeY,
                        estimate.sizeZ)
            if let existingPlayer {
                if let patched = WCExporter.patchPlayerInventory(
                    existingPlayer, opt: effectiveOpt, size: size) {
                    records.append(
                        (WCExporter.localPlayerKey, patched))
                } else {
                    warnings.append(
                        "玩家数据解析失败，已放弃背包预置"
                            + "（结构模板已注入）")
                }
            } else {
                warnings.append(
                    "存档无本地玩家记录，已放弃背包预置"
                        + "（结构模板已注入）")
            }
        }
        guard maxSeq >= 0,
              maxSeq < (Int64(1) << 56) - 1024 else {
            throw WCError("存档 sequence 异常，已拒绝注入")
        }
        let seq = maxSeq + 1
        onProgress(0.66, "打包数据库…")
        let table = try WCLevelDb.buildTable(
            records: records, seqStart: seq
        ) { f in
            onProgress(0.66 + 0.16 * f, "打包数据库…")
        }
        let edit = WCLevelDb.buildVersionEdit(
            nextFile: newFileNum + 1,
            lastSequence: seq + Int64(records.count) - 1,
            fileNum: newFileNum,
            fileSize: Int64(table.bytes.count),
            smallest: table.smallest, largest: table.largest)
        let newManifest = WCLevelDb.appendLogRecord(
            manifestBytes, payload: edit)
        let newTableName = dbPrefix + String(
            format: "%06lld.ldb",
            locale: Locale(identifier: "en_US_POSIX"), newFileNum)
        try cancel?.check()
        onProgress(0.85, "压缩存档 zip…")

        // 流式写出：未改条目原样拷贝压缩载荷，MANIFEST 与
        // level.dat（命令开关 patch 时）换新内容，末尾追加新表。
        guard FileManager.default.createFile(
            atPath: tempURL.path, contents: nil) else {
            throw WCError("无法创建注入临时文件")
        }
        let output = try FileHandle(forWritingTo: tempURL)
        var outputClosed = false
        defer { if !outputClosed { try? output.close() } }
        var centralOut = Data()
        var offset: UInt64 = 0
        var writtenCount = 0

        func writeEntry(
            nameBytes: [UInt8], method: Int, flags: Int,
            crc: UInt32, compSize: Int, rawSize: Int,
            externalAttrs: UInt32,
            writePayload: () throws -> Void
        ) throws {
            guard offset <= 0xFFFF_FFFF else {
                throw WCError("注入后存档超过 4GB，不支持 zip64")
            }
            guard nameBytes.count <= 0xFFFF,
                  compSize >= 0, compSize <= 0xFFFF_FFFF,
                  rawSize >= 0, rawSize <= 0xFFFF_FFFF else {
                throw WCError("存档条目名或大小超出 zip 上限，无法注入")
            }
            let localOffset = UInt32(offset)
            let outFlags = UInt16(flags & ~0x0008) | 0x0800
            var local = Data()
            WCZip.append32(0x0403_4B50, to: &local)
            WCZip.append16(20, to: &local)
            WCZip.append16(outFlags, to: &local)
            WCZip.append16(UInt16(method), to: &local)
            WCZip.append16(0, to: &local)
            WCZip.append16((0 << 9) | (1 << 5) | 1, to: &local)
            WCZip.append32(crc, to: &local)
            WCZip.append32(UInt32(compSize), to: &local)
            WCZip.append32(UInt32(rawSize), to: &local)
            WCZip.append16(UInt16(nameBytes.count), to: &local)
            WCZip.append16(0, to: &local)
            local.append(contentsOf: nameBytes)
            try output.write(contentsOf: local)
            offset += UInt64(local.count)
            try writePayload()
            offset += UInt64(compSize)

            WCZip.append32(0x0201_4B50, to: &centralOut)
            WCZip.append16(20, to: &centralOut)
            WCZip.append16(20, to: &centralOut)
            WCZip.append16(outFlags, to: &centralOut)
            WCZip.append16(UInt16(method), to: &centralOut)
            WCZip.append16(0, to: &centralOut)
            WCZip.append16((0 << 9) | (1 << 5) | 1, to: &centralOut)
            WCZip.append32(crc, to: &centralOut)
            WCZip.append32(UInt32(compSize), to: &centralOut)
            WCZip.append32(UInt32(rawSize), to: &centralOut)
            WCZip.append16(UInt16(nameBytes.count), to: &centralOut)
            WCZip.append16(0, to: &centralOut)
            WCZip.append16(0, to: &centralOut)
            WCZip.append16(0, to: &centralOut)
            WCZip.append16(0, to: &centralOut)
            WCZip.append32(externalAttrs, to: &centralOut)
            WCZip.append32(localOffset, to: &centralOut)
            centralOut.append(contentsOf: nameBytes)
            writtenCount += 1
        }

        func writeGenerated(name: String, data: Data) throws {
            var method = 0
            var payload = data
            if !data.isEmpty, let comp = WCZip.deflateRaw(data),
               comp.count < data.count {
                method = 8
                payload = comp
            }
            try writeEntry(
                nameBytes: [UInt8](name.utf8), method: method,
                flags: 0x0800, crc: WCZip.crc32(data),
                compSize: payload.count, rawSize: data.count,
                externalAttrs: 0
            ) {
                try output.write(contentsOf: payload)
            }
        }

        // 输入/输出状态一致时未改条目原样流式拷贝（加密
        // 保持加密、明文保持明文，字节不变）；状态变化时
        // db 范围内条目逐个解压变换，范围外仍流式拷贝。
        // 状态一致也不能整包原样拷贝：混合存档（CURRENT
        // 与个别表状态不同）逐文件对齐到目标状态，
        // 否则回执说加密、包里还躺着明文表。stored 条目
        // 读 4 字节头便宜判定；deflate 条目直接对齐。
        let stateMismatch = detection.state != outputEncryption
        func entryNeedsTransform(
            _ entry: WCZipReader.Meta
        ) -> Bool {
            guard WCSaveCrypto.isTransformableEntry(
                entry.name, dbPrefix: dbPrefix)
            else { return false }
            if stateMismatch || entry.method != 0 { return true }
            // 魔数优先于小文件捷径：<4 字节（含空）无魔数
            // 即明文，加密输出必须变换补魔数头，不能因
            // 太小原样拷贝留下无魔数文件；解密输出本就
            // 明文，无需变换。
            guard entry.rawSize >= 4,
                  let head = try? reader.readExact(
                      at: entry.dataOffset, count: 4)
            else { return outputEncryption == .encrypted }
            return WCSaveCrypto.isEncrypted(head)
                != (outputEncryption == .encrypted)
                || WCSaveCrypto.isOldEncrypted(head)
        }
        let totalRaw = max(1, reader.entries.reduce(0) {
            $0 + $1.rawSize
        })
        var copiedRaw = 0
        var manifestReplaced = false
        var levelDatReplaced = false
        for entry in reader.entries {
            try cancel?.check()
            if entry.name == dbPrefix + manifestName,
               !manifestReplaced {
                manifestReplaced = true
                try writeGenerated(
                    name: entry.name,
                    data: WCSaveCrypto.applyToPlain(
                        newManifest, target: outputEncryption,
                        key: outputKey))
            } else if entryNeedsTransform(entry) {
                // 变换要整条驻内存：非存活旧表可任意大，
                // 超表上限明确拒绝，不拿 1GB 条目把
                // 内存吃满崩掉（存活表扫描同为 256MB）。
                guard entry.rawSize
                        <= WCLevelDb.maxTableBytes else {
                    throw WCError(
                        "存档数据库文件 \(entry.name) 过大"
                            + "（超过 256MB），无法注入。")
                }
                let raw = try reader.entryData(
                    entry, maxBytes: max(entry.rawSize, 1))
                try writeGenerated(
                    name: entry.name,
                    data: try WCSaveCrypto.transform(
                        raw, entryName: entry.name,
                        dbPrefix: dbPrefix,
                        to: outputEncryption, key: outputKey))
            } else if let patched = level.patchedData,
                      entry.name == level.entryName,
                      !levelDatReplaced {
                levelDatReplaced = true
                try writeGenerated(name: entry.name, data: patched)
            } else {
                try writeEntry(
                    nameBytes: entry.nameBytes, method: entry.method,
                    flags: entry.flags, crc: entry.crc,
                    compSize: entry.compSize, rawSize: entry.rawSize,
                    externalAttrs: entry.externalAttrs
                ) {
                    var remaining = entry.compSize
                    var readAt = entry.dataOffset
                    while remaining > 0 {
                        try cancel?.check()
                        let step = min(64 * 1024, remaining)
                        let chunk = try reader.readExact(
                            at: readAt, count: step)
                        try output.write(contentsOf: chunk)
                        readAt += UInt64(step)
                        remaining -= step
                    }
                }
            }
            copiedRaw += entry.rawSize
            onProgress(0.85 + 0.14 * Double(copiedRaw)
                / Double(totalRaw), "压缩存档 zip…")
        }
        try writeGenerated(
            name: newTableName,
            data: WCSaveCrypto.applyToPlain(
                table.bytes, target: outputEncryption,
                key: outputKey))
        guard offset <= 0xFFFF_FFFF else {
            throw WCError("注入后存档超过 4GB，不支持 zip64")
        }
        let centralStart = UInt32(offset)
        try output.write(contentsOf: centralOut)
        var eocdOut = Data()
        WCZip.append32(0x0605_4B50, to: &eocdOut)
        WCZip.append16(0, to: &eocdOut)
        WCZip.append16(0, to: &eocdOut)
        WCZip.append16(UInt16(writtenCount), to: &eocdOut)
        WCZip.append16(UInt16(writtenCount), to: &eocdOut)
        WCZip.append32(UInt32(centralOut.count), to: &eocdOut)
        WCZip.append32(centralStart, to: &eocdOut)
        WCZip.append16(0, to: &eocdOut)
        try output.write(contentsOf: eocdOut)
        try output.synchronize()
        try output.close()
        outputClosed = true

        return InjectResult(
            syntax: effectiveSyntax,
            warning: warnings.isEmpty
                ? nil : warnings.joined(separator: "；"),
            blocks: estimate.blocks, events: estimate.events,
            size: (estimate.sizeX, estimate.sizeY, estimate.sizeZ),
            dbPrefix: dbPrefix, manifestName: manifestName,
            newFileNum: newFileNum, templateKey: templateKey,
            outputEncryption: outputEncryption,
            outputKey: outputKey)
    }

    /// 写后只读回校验：MANIFEST 引用新表、新表含模板键；
    /// 加密输出先验魔数头再解密读，明文输出不得带魔数头。

    /// 选存档注入函数：把当前曲目的函数行为包直接
    /// 写进存档副本的 behavior_packs/，并无条件双写
    /// 注册 world_behavior_packs.json 与
    /// netease_world_behavior_packs.json（不存在则
    /// 创建；任一已有文件损坏/解析失败抛错拒绝注入，
    /// 绝不静默清空原有行为包），原存档只读。进世界
    /// 输入 /function <函数名> 播放，不用再单独导入包。
    /// 核心 API 可复用：存档区一步注入与选曲注入同口径。
    static func injectFunction(
        saveURL: URL, outputURL: URL, song: WCSong,
        opt: WCOptions, commandStyle: WCCommandStyle,
        fileName: String,
        onProgress: @escaping WCProgress = { _, _ in },
        cancel: WCCancelToken? = nil
    ) throws -> WCReceipt {
        try WCAtomicFile.guardNotAlias(
            input: saveURL, output: outputURL,
            message: "注入输出不能覆盖原存档")
        let size = try saveURL.resourceValues(
            forKeys: [.fileSizeKey]).fileSize
        guard let size, size <= maxSaveBytes else {
            throw WCError("存档太大了（超过 1GB），无法注入")
        }
        // 先探测再生成：语法三档贯通——自动档按
        // 存档探测，明确选择优先只警告；level.dat
        // 命令开关缺失/为 0 在副本打开，整个缺失
        // 补写模板，解析失败明示拒绝不假成功。
        let reader = try WCZipReader(url: saveURL)
        defer { reader.close() }
        let dbPrefix = try locateDbPrefix(reader)
        let root = String(dbPrefix.dropLast("db/".count))
        // 自定义指令与存档已有外来函数重名：
        // 拒绝注入（UI 已禁用按钮，此处核心兜底，
        // 不静默移除外来同名包冒充更新）；自有
        // 旧包已在 existingFunctionNames 滤掉，
        // 重复注入自己照常替换。
        if !opt.commandName.isEmpty,
           let error = WCMcFolder.duplicateCommandError(
               opt.commandName,
               existing: existingFunctionNames(
                   reader: reader, root: root)) {
            throw WCError(error)
        }
        let detection = try WCSaveCrypto.detect(
            reader: reader, dbPrefix: dbPrefix)
        let level = probeLevelDat(reader)
        if level.parseFailed {
            throw WCError("存档 level.dat 解析失败，"
                + "无法确认/打开命令开关，已拒绝注入"
                + "（不拿模板覆盖原文件）。请在游戏里"
                + "正常保存退出后重新导出存档再试。")
        }
        let effectiveSyntax: WCCommandSyntax
        var notes: [String] = []
        if commandStyle == .follow {
            effectiveSyntax = level.syntax ?? .netease
        } else {
            effectiveSyntax = commandStyle.resolve(
                suggested: level.syntax ?? .netease)
            if let detected = level.syntax,
               detected != effectiveSyntax {
                notes.append("存档探测为\(detected.label)，"
                    + "函数按你选的\(effectiveSyntax.label)"
                    + "生成（未强制改写），无声请换语法重试")
            }
        }
        var effectiveOpt = opt
        effectiveOpt.syntax = effectiveSyntax
        // 临时目录提前建：函数包直写临时文件流式打包，
        // 不建整包 Data 驻留到注入回校验；defer 统一
        // 清理（中途抛错同样清）。
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory
            .appendingPathComponent(
                "wc-inject-fn-\(UUID().uuidString)",
                isDirectory: true)
        try fm.createDirectory(
            at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }
        let packURL = tempDir.appendingPathComponent(
            "pack.mcpack")
        onProgress(0.05, "生成函数行为包…")
        let built = try WCExporter.buildFunctionPackToFile(
            song: song, opt: effectiveOpt,
            destination: packURL, cancel: cancel)
        let report = built.report
        let base = report.functionName
        // 包身份以报告为准（内容哈希派生），
        // manifest 与双注册三处同 UUID/版本。
        let packUUID = report.packUUID
        let packVersion = report.packVersion
        notes.insert(contentsOf: report.warnings, at: 0)
        // level 说明下面按实况单写一条，不与
        // probe warning 重复两遍。
        if level.entryName != nil,
           level.commandsEnabled != false,
           let w = level.warning { notes.append(w) }
        if level.entryName == nil {
            notes.append("存档缺 level.dat，已在副本补写"
                + "一份并打开命令开关")
        } else if level.commandsEnabled == false {
            notes.append("存档命令开关原为关/未声明，"
                + "已在副本打开（含嵌套 gamerule）")
        }
        let packDir = "\(root)behavior_packs/mcw_\(base)/"
        let registerNames = [
            root + "world_behavior_packs.json",
            root + "netease_world_behavior_packs.json",
        ]
        // 同名函数跨包扫描：存档里已有同净化名
        // 函数族的包（旧版注入/手动导入的 mcpack）
        // 与新包同名并存时，两份 tick.json 会同名
        // 双跑、时钟跳格漏音。工坊自己的旧包
        // （mcw_ 前缀）整包移除并注销；外来包只
        // 删同名函数文件 + 剪 tick.json 注册，
        // 其余内容不动，回执明示。
        let sanitized = WCMcFolder.sanitizedStem(
            ofBase: base)
        let packsPrefix = root + "behavior_packs/"
        var packStems: [String: [String]] = [:]
        var packUUIDs: [String: String] = [:]
        var packTickJSON: [String: String] = [:]
        for meta in reader.entries {
            guard meta.name.hasPrefix(packsPrefix),
                  !meta.name.hasSuffix("/") else { continue }
            let relative = String(
                meta.name.dropFirst(packsPrefix.count))
            let parts = relative.split(separator: "/")
            guard parts.count >= 2 else { continue }
            let pack = String(parts[0])
            if parts.count == 2, parts[1] == "manifest.json",
               let data = try? reader.entryData(
                   meta, maxBytes: 4 * 1024 * 1024),
               let object = try? JSONSerialization
                   .jsonObject(with: data)
                   as? [String: Any],
               let header = object["header"]
                   as? [String: Any],
               let uuid = header["uuid"] as? String {
                packUUIDs[pack] = uuid
            }
            if parts.count == 3, parts[1] == "functions" {
                let file = String(parts[2])
                if file.hasSuffix(".mcfunction") {
                    packStems[pack, default: []].append(
                        String(file.dropLast(
                            ".mcfunction".count)))
                } else if file == "tick.json" {
                    packTickJSON[pack] = meta.name
                }
            }
        }
        var removedPackDirs: [String] = []
        var prunedFunctionFiles: Set<String> = []
        var prunedTickJSON: [String: Data] = [:]
        var staleUUIDs: Set<String> = [packUUID,
            WCMcFolder.stableUUID(seed: "header:\(base)"),
            WCMcFolder.stableUUID(
                seed: "header:\(sanitized)"),
            WCMcFolder.stableUUID(
                seed: "header:v2:\(base)")]
        for (pack, stems) in packStems {
            let dir = packsPrefix + pack + "/"
            if dir == packDir { continue }
            let family = stems.filter {
                WCMcFolder.isFunctionFamilyStem(
                    $0, sanitized: sanitized)
            }
            guard !family.isEmpty else { continue }
            if pack.hasPrefix("mcw_") {
                removedPackDirs.append(dir)
                if let uuid = packUUIDs[pack] {
                    staleUUIDs.insert(uuid)
                }
                notes.append("已移除存档里同名旧函数包 "
                    + "\(pack)（防同名 tick 双跑）")
            } else {
                for stem in family {
                    prunedFunctionFiles.insert(
                        dir + "functions/" + stem
                            + ".mcfunction")
                }
                if let tickName = packTickJSON[pack],
                   let meta = reader.meta(named: tickName),
                   let data = try? reader.entryData(
                       meta, maxBytes: 4 * 1024 * 1024) {
                    if let pruned = WCMcFolder.prunedTickJSON(
                        data, sanitized: sanitized) {
                        prunedTickJSON[tickName] = pruned
                    } else {
                        notes.append("存档行为包 \(pack) 的 "
                            + "tick.json 解析不了，未剪"
                            + "同名注册，进游戏若双跑请"
                            + "手动停用该包")
                    }
                }
                notes.append("已从存档行为包 \(pack) 移除"
                    + "同名函数 \(family.count) 个"
                    + "（其余内容保留，防同名双跑）")
            }
        }
        // 逐条目落临时文件再流式打包，峰值内存只与
        // 单条目相关；旧同名包条目与注册文件跳过，
        // 注册文件改写后单独加入。tempDir 已在生成
        // 函数包前建好（见上）。
        var fileEntries: [WCZip.FileEntry] = []
        var counter = 0
        func stage(_ name: String, _ data: Data) throws {
            counter += 1
            let url = tempDir.appendingPathComponent(
                "\(counter).bin")
            try data.write(to: url)
            fileEntries.append(WCZip.FileEntry(
                name: name, url: url, storeOnly: false))
        }
        onProgress(0.2, "拷贝存档并注入函数…")
        for meta in reader.entries {
            try cancel?.check()
            if meta.name.hasPrefix(packDir)
                || registerNames.contains(meta.name)
                || removedPackDirs.contains(where: {
                    meta.name.hasPrefix($0)
                })
                || prunedFunctionFiles.contains(meta.name) {
                continue
            }
            if let pruned = prunedTickJSON[meta.name] {
                try stage(meta.name, pruned)
                continue
            }
            if meta.name.hasSuffix("/") { continue }
            guard meta.rawSize <= 256 * 1024 * 1024 else {
                throw WCError("存档内文件过大"
                    + "（\(meta.name)），无法注入")
            }
            var data = try reader.entryData(
                meta, maxBytes: max(meta.rawSize, 1))
            if meta.name == level.entryName,
               let patched = level.patchedData {
                data = patched
            } else {
                data = try WCSaveCrypto.transform(
                    data, entryName: meta.name,
                    dbPrefix: dbPrefix,
                    to: opt.saveEncryption,
                    key: detection.key
                        ?? WCSaveCrypto.defaultKey)
            }
            try stage(meta.name, data)
        }
        // 行为包条目：从直写落盘的 .mcpack 逐条读出
        // 写入（entryData 逐条 CRC 校验），无整包 Data。
        let packReader = try WCZipReader(url: packURL)
        for meta in packReader.entries {
            let data = try packReader.entryData(
                meta, maxBytes: max(meta.rawSize, 1))
            try stage(packDir + meta.name, data)
        }
        packReader.close()
        // 旧同名包 UUID（内容哈希变了 UUID 也变）：
        // 注册里一并清掉，免得新旧两份都注册、
        // 旧包 tick 还在跑叠播。staleUUIDs 已含
        // 上面扫描移除的旧包 UUID。
        if let oldMeta = reader.meta(
                named: packDir + "manifest.json"),
           let oldData = try? reader.entryData(
                oldMeta, maxBytes: 4 * 1024 * 1024),
           let oldObject = try? JSONSerialization
                .jsonObject(with: oldData) as? [String: Any],
           let oldHeader = oldObject["header"]
                as? [String: Any],
           let oldUUID = oldHeader["uuid"] as? String {
            staleUUIDs.insert(oldUUID)
        }
        // level.dat 缺失：补写模板并开命令开关。
        if level.entryName == nil {
            let created = try patchedLevelDatData(
                existing: nil)
            try stage(root + "level.dat", created.data)
        }
        // 注册：无条件双写两份注册文件（不存在则
        // 创建），已有列表保留并去重追加本包；任一
        // 已有文件损坏/解析失败抛错拒绝注入，绝不
        // 静默清空原有行为包。UUID/版本与 manifest
        // 同一份报告值，三处同步。
        for name in registerNames {
            var list: [[String: Any]] = []
            if let meta = reader.meta(named: name) {
                let data = try reader.entryData(
                    meta, maxBytes: 4 * 1024 * 1024)
                guard let parsed = try? JSONSerialization
                        .jsonObject(with: data),
                      let array = parsed
                        as? [[String: Any]] else {
                    throw WCError("存档行为包注册文件 "
                        + "\(name) 解析失败，已拒绝注入"
                        + "（怕注销存档原有行为包）")
                }
                list = array.filter {
                    !staleUUIDs.contains(
                        $0["pack_id"] as? String ?? "")
                }
            }
            list.append([
                "pack_id": packUUID,
                "version": packVersion,
            ])
            let data = try JSONSerialization.data(
                withJSONObject: list,
                options: [.prettyPrinted, .sortedKeys])
            try stage(name, data)
        }
        onProgress(0.85, "打包注入副本…")
        // 先落输出同目录自建临时文件回校验，
        // 通过且复核别名后才原子改名发布：
        // 旧版直写 outputURL、校验失败无条件
        // 删 outputURL，输出与既有文件同名时
        // 先覆盖再删除毁既有文件；失败只删
        // 自己新建的临时文件，输出原样不动。
        let parent = outputURL.deletingLastPathComponent()
        let tempURL = parent.appendingPathComponent(
            ".wc-inject-fn-\(UUID().uuidString).tmp")
        // 回校验：双注册齐全且含本包、行为包条目
        // 完整自检通过才发布，失败删临时件抛错。
        do {
            try WCZip.writeFiles(fileEntries, to: tempURL)
            let verify = try WCZipReader(url: tempURL)
            defer { verify.close() }
            for name in registerNames {
                guard let meta = verify.meta(named: name) else {
                    throw WCError("注入回校验失败：缺注册文件 "
                        + name)
                }
                let data = try verify.entryData(
                    meta, maxBytes: 4 * 1024 * 1024)
                guard let parsed = try? JSONSerialization
                        .jsonObject(with: data),
                      let array = parsed
                        as? [[String: Any]],
                      array.filter({
                          ($0["pack_id"] as? String) == packUUID
                      }).count == 1,
                      array.first(where: {
                          ($0["pack_id"] as? String) == packUUID
                      }).map({ entry in
                          (entry["version"] as? [Any])?
                              .compactMap {
                                  ($0 as? NSNumber)?.intValue
                              } == packVersion
                      }) == true else {
                    throw WCError("注入回校验失败：注册文件 "
                        + "\(name) 本包 UUID/版本与 manifest "
                        + "不一致")
                }
            }
            // level.dat 必须在且命令开关全开
            let levelName = level.entryName
                ?? (root + "level.dat")
            guard let levelMeta = verify.meta(
                    named: levelName),
                  let levelData = try? verify.entryData(
                      levelMeta, maxBytes: 4 * 1024 * 1024),
                  levelDatCommandsEnabled(levelData)
            else {
                throw WCError("注入回校验失败：level.dat "
                    + "缺失或命令开关未打开")
            }
            // 包条目全量数组保留：validateFunctionPack
            // （WorkshopMcFolder）按名随机访问 manifest/
            // tick/start/stop/桶做跨条目核对，接口只收
            // 全量条目；逐条目流式读验需改该校验器接口，
            // 在本文件复制一份校验逻辑会与原校验器分叉，
            // 风险高于收益。此处逐条 entryData 已逐条
            // CRC 校验，且整包 Data 已消除（直写临时
            // 文件），峰值只剩这一份解压条目集。
            var packEntries: [(name: String, data: Data)] = []
            packEntries.reserveCapacity(verify.entries.count)
            for meta in verify.entries
            where meta.name.hasPrefix(packDir)
                && !meta.name.hasSuffix("/") {
                packEntries.append((
                    name: String(meta.name.dropFirst(
                        packDir.count)),
                    data: try verify.entryData(
                        meta, maxBytes: 128 * 1024 * 1024)))
            }
            try WCMcFolder.validateFunctionPack(
                entries: packEntries, expectedFunction: base,
                expectedNotes: report.generatedNoteCount,
                expectedSyntax: effectiveSyntax,
                expectedUUID: packUUID,
                expectedVersion: packVersion)
            guard let manifestMeta = verify.meta(
                    named: packDir + "manifest.json"),
                  let manifestData = try? verify.entryData(
                      manifestMeta, maxBytes: 4 * 1024 * 1024),
                  let manifestObject = try? JSONSerialization
                      .jsonObject(with: manifestData)
                      as? [String: Any],
                  let header = manifestObject["header"]
                      as? [String: Any],
                  (header["uuid"] as? String) == packUUID,
                  (header["version"] as? [Any])?.compactMap({
                      ($0 as? NSNumber)?.intValue
                  }) == packVersion else {
                throw WCError("注入回校验失败：manifest "
                    + "UUID/版本与注册不一致")
            }
            // 改名前复核别名：防校验期间输出被
            // 换成指向原存档的链接再改名覆盖。
            try WCAtomicFile.guardNotAlias(
                input: saveURL, output: outputURL,
                message: "注入输出不能覆盖原存档")
            try WCAtomicFile.renameReplacing(
                temp: tempURL, destination: outputURL)
        } catch {
            try? fm.removeItem(at: tempURL)
            throw error
        }
        onProgress(1, "注入完成")
        let attrs = try fm.attributesOfItem(
            atPath: outputURL.path)
        let byteCount = (attrs[.size] as? NSNumber)?
            .intValue ?? 0
        return WCReceipt(
            kind: .injectFunctionSave, fileName: fileName,
            url: outputURL, byteCount: byteCount,
            syntax: effectiveSyntax, blocks: 0,
            events: report.generatedNoteCount,
            sizeX: 0, sizeY: 0, sizeZ: 0,
            warning: (["实际语法：\(effectiveSyntax.label)；"
                + "生成 \(report.generatedNoteCount) 音；"
                + "进世界输入 /function \(base) 播放"
                + "（停止加 _stop）"] + notes)
                .joined(separator: "；"),
            verified: true)
    }


    /// 07 批量注入：多首歌依次注入同一存档副本链，
    /// 每首独立行为包/曲名/指令名/文件拆分；任一首
    /// 失败整批不发布（只删自建临时文件，输出与
    /// 原存档原样不动），不交半成品。
    /// 重复自定义指令名/实际函数名直接拒绝，防后一首
    /// 静默覆盖前一首。
    static func injectFunctionBatch(
        saveURL: URL, outputURL: URL,
        items: [(song: WCSong, opt: WCOptions)],
        commandStyle: WCCommandStyle,
        fileName: String,
        onProgress: @escaping WCProgress = { _, _ in },
        cancel: WCCancelToken? = nil
    ) throws -> WCReceipt {
        guard items.count >= 2 else {
            throw WCError("批量注入至少勾选 2 首歌")
        }
        // 原始输入与最终输出别名校验（canonical
        // 路径解析 + inode 双查）：批量末步的
        // 输入是临时链文件，单首校验查不到原档
        // 与最终输出同档，旧版末步直写 outputURL
        // 覆盖原档、失败再无条件删 outputURL，
        // 原存档直接被毁。入口先拦，发布前复核。
        try WCAtomicFile.guardNotAlias(
            input: saveURL, output: outputURL,
            message: "注入输出不能覆盖原存档")
        // 批量文件预算：自动档小桶多文件，5 首叠加
        // 网易加载资源卡死（真机）。批量每桶至少
        // 4000 行，文件数压到约每首 10 个内；单首
        // 极细档不受影响。
        let items = items.map { item -> (song: WCSong, opt: WCOptions) in
            var opt = item.opt
            opt.bucketLineCap = max(opt.bucketLineCap, 4000)
            return (song: item.song, opt: opt)
        }
        var customNames = Set<String>()
        for item in items where !item.opt.commandName.isEmpty {
            if let error = WCMcFolder
                .customCommandNameError(item.opt.commandName) {
                throw WCError("《\(item.opt.title)》\(error)")
            }
            guard customNames.insert(item.opt.commandName)
                .inserted else {
                throw WCError("批量注入指令名重复：/function "
                    + item.opt.commandName
                    + "，请给每首歌改不同的指令名")
            }
        }
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory
            .appendingPathComponent(
                "wc-batch-inject-\(UUID().uuidString)",
                isDirectory: true)
        try fm.createDirectory(
            at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }
        // 末步产物先落输出同目录自建临时文件，
        // 整批（含函数名去重）通过才原子改名
        // 发布到 outputURL；失败只删该临时文件
        // 与 tempDir，绝不无条件删 outputURL。
        var finalTempURL: URL?
        var current = saveURL
        var receipts: [WCReceipt] = []
        var functionNames: [String] = []
        do {
            for (index, item) in items.enumerated() {
                try cancel?.check()
                let isLast = index == items.count - 1
                let target: URL
                if isLast {
                    let parent = outputURL
                        .deletingLastPathComponent()
                    try fm.createDirectory(
                        at: parent,
                        withIntermediateDirectories: true)
                    let temp = parent.appendingPathComponent(
                        ".wc-batch-inject-"
                            + "\(UUID().uuidString).tmp")
                    finalTempURL = temp
                    target = temp
                } else {
                    target = tempDir.appendingPathComponent(
                        "step-\(index).zip")
                }
                let receipt = try injectFunction(
                    saveURL: current, outputURL: target,
                    song: item.song, opt: item.opt,
                    commandStyle: commandStyle,
                    fileName: "",
                    onProgress: { fraction, stage in
                        onProgress(
                            (Double(index) + fraction)
                                / Double(items.count),
                            "07 批量注入 \(index + 1)/"
                                + "\(items.count)《"
                                + "\(item.opt.title)》\(stage)")
                    }, cancel: cancel)
                var name: String?
                if let warning = receipt.warning,
                   let range = warning.range(of: "/function ") {
                    name = warning[range.upperBound...]
                        .split(whereSeparator: {
                            $0.isWhitespace || $0 == "（"
                                || $0 == "；"
                        }).first.map(String.init)
                }
                guard let name else {
                    throw WCError("批量注入回执缺函数名："
                        + item.opt.title)
                }
                guard !functionNames.contains(name),
                      !functionNames.contains(where: {
                          WCMcFolder.sanitizedStem(ofBase: $0)
                              == WCMcFolder.sanitizedStem(
                                  ofBase: name)
                      }) else {
                    throw WCError("批量注入函数名重复：/function "
                        + name + "，请改曲名或指令名")
                }
                functionNames.append(name)
                receipts.append(receipt)
                current = target
            }
            // 发布前复核原始输入与最终输出别名，
            // 再把末步临时产物原子改名到输出。
            try WCAtomicFile.guardNotAlias(
                input: saveURL, output: outputURL,
                message: "注入输出不能覆盖原存档")
            if let finalTempURL {
                try WCAtomicFile.renameReplacing(
                    temp: finalTempURL,
                    destination: outputURL)
            }
        } catch {
            if let finalTempURL {
                try? fm.removeItem(at: finalTempURL)
            }
            throw error
        }
        guard let last = receipts.last else {
            throw WCError("批量注入未完成")
        }
        let lines = zip(items, functionNames).map {
            "《\($0.0.opt.title)》/function \($0.1)"
        }
        onProgress(1, "07 批量注入完成")
        return WCReceipt(
            kind: .batchInjectFunctionSave,
            fileName: fileName, url: outputURL,
            byteCount: last.byteCount, syntax: last.syntax,
            blocks: 0,
            events: receipts.reduce(0) { $0 + $1.events },
            sizeX: 0, sizeY: 0, sizeZ: 0,
            warning: "07 批量注入 \(items.count) 首："
                + lines.joined(separator: "；")
                + "；实际语法：\(last.syntax.label)",
            verified: true)
    }

    /// 塔批量注入：勾多首一次注入同一存档副本。
    /// 每首结构名按曲名派生且批内唯一（不再全叫
    /// 「音乐」互相覆盖），塔坐标沿 X 依次错开
    /// （占地+16 间隔不重叠），背包预置结构方块
    /// 逐首错格。链式复用单首注入，任一失败整批
    /// 不发布、原存档不动。
    static func injectTowerBatch(
        saveURL: URL, outputURL: URL,
        items: [(song: WCSong, opt: WCOptions)],
        commandStyle: WCCommandStyle,
        fileName: String,
        onProgress: @escaping WCProgress = { _, _ in },
        cancel: WCCancelToken? = nil
    ) throws -> WCReceipt {
        guard items.count >= 2 else {
            throw WCError("塔批量注入至少勾选 2 首歌")
        }
        try WCAtomicFile.guardNotAlias(
            input: saveURL, output: outputURL,
            message: "注入输出不能覆盖原存档")
        let probe = try probe(saveURL: saveURL)
        let spawn: (Int, Int, Int)? =
            if let x = probe.spawnX, let y = probe.spawnY,
               let z = probe.spawnZ { (x, y, z) } else { nil }
        var usedNames = Set<String>()
        var prepared: [(song: WCSong, opt: WCOptions,
                        name: String, origin: (Int, Int, Int))] = []
        var cursorX: Int?
        for (index, item) in items.enumerated() {
            var opt = item.opt
            var name = WCEngine.effectiveStructureName(opt)
            var suffix = 2
            while usedNames.contains(name) {
                name = WCEngine.effectiveStructureName(opt)
                    + "-\(suffix)"
                suffix += 1
            }
            usedNames.insert(name)
            opt.structureName = name
            opt.inventoryPreset.structureName = ""
            let estimate = WCEngine.estimate(item.song, opt)
            if let limitError = estimate.limitError {
                throw WCError("《\(opt.title)》\(limitError)")
            }
            guard estimate.events > 0 else {
                throw WCError("《\(opt.title)》没有可导出的命令")
            }
            var origin = opt.towerOrigin(
                sizeX: estimate.sizeX, spawn: spawn)
            if let cursorX {
                origin = (cursorX, origin.1, origin.2)
            }
            cursorX = origin.0 + estimate.sizeX + 16
            opt.towerOriginCustom = true
            opt.towerX = origin.0
            opt.towerY = origin.1
            opt.towerZ = origin.2
            if opt.inventoryPreset.enabled {
                opt.inventoryPreset.items =
                    opt.inventoryPreset.items.map { presetItem in
                        var shifted = presetItem
                        shifted.slot =
                            (presetItem.slot + index) % 36
                        return shifted
                    }
            }
            prepared.append((item.song, opt, name, origin))
        }
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory
            .appendingPathComponent(
                "wc-tower-batch-\(UUID().uuidString)",
                isDirectory: true)
        try fm.createDirectory(
            at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }
        var finalTempURL: URL?
        var current = saveURL
        var last: WCReceipt?
        do {
            for (index, item) in prepared.enumerated() {
                try cancel?.check()
                let isLast = index == prepared.count - 1
                let target: URL
                if isLast {
                    let parent = outputURL
                        .deletingLastPathComponent()
                    try fm.createDirectory(
                        at: parent,
                        withIntermediateDirectories: true)
                    let temp = parent.appendingPathComponent(
                        ".wc-tower-batch-"
                            + "\(UUID().uuidString).tmp")
                    finalTempURL = temp
                    target = temp
                } else {
                    target = tempDir.appendingPathComponent(
                        "step-\(index).zip")
                }
                last = try inject(
                    saveURL: current, outputURL: target,
                    song: item.song, opt: item.opt,
                    commandStyle: commandStyle, fileName: "",
                    onProgress: { fraction, stage in
                        onProgress(
                            (Double(index) + fraction)
                                / Double(prepared.count),
                            "塔批量注入 \(index + 1)/"
                                + "\(prepared.count)"
                                + "《\(item.opt.title)》\(stage)")
                    }, cancel: cancel)
                current = target
            }
            try WCAtomicFile.guardNotAlias(
                input: saveURL, output: outputURL,
                message: "注入输出不能覆盖原存档")
            if let finalTempURL {
                try WCAtomicFile.renameReplacing(
                    temp: finalTempURL,
                    destination: outputURL)
            }
        } catch {
            if let finalTempURL {
                try? fm.removeItem(at: finalTempURL)
            }
            throw error
        }
        guard let last else {
            throw WCError("塔批量注入未完成")
        }
        let lines = prepared.map {
            "《\($0.opt.title)》结构名 \($0.name)，"
                + "坐标 X \($0.origin.0) Y \($0.origin.1)"
                + " Z \($0.origin.2)"
        }
        onProgress(1, "塔批量注入完成")
        return WCReceipt(
            kind: .injectSave, fileName: fileName,
            url: outputURL, byteCount: last.byteCount,
            syntax: last.syntax, blocks: last.blocks,
            events: last.events, sizeX: last.sizeX,
            sizeY: last.sizeY, sizeZ: last.sizeZ,
            warning: "塔批量注入 \(prepared.count) 首："
                + lines.joined(separator: "；")
                + "。进游戏用各自结构方块在对应坐标加载，"
                + "加载前确认占地无建筑。",
            verified: true)
    }

    private static func verifyInjected(
        tempURL: URL, dbPrefix: String, manifestName: String,
        newFileNum: Int64, templateKey: Data,
        outputEncryption: WCSaveEncryption, key: [UInt8]
    ) throws {
        let reader = try WCZipReader(url: tempURL)
        defer { reader.close() }
        func plainChecked(
            _ meta: WCZipReader.Meta, maxBytes: Int
        ) throws -> Data {
            let raw = try reader.entryData(meta, maxBytes: maxBytes)
            // 明文输出靠后续解析成功证明，不查魔数
            // （明文首字节偶然撞魔数不能误报）；
            // 加密输出必须带魔数头且能解密。
            guard outputEncryption == .encrypted else {
                return raw
            }
            guard WCSaveCrypto.isEncrypted(raw),
                  !WCSaveCrypto.isOldEncrypted(raw) else {
                throw WCError("注入回校验失败：\(meta.name) "
                    + "加密状态与选择不一致")
            }
            return try WCSaveCrypto.plainData(
                raw, entryLabel: meta.name, key: key)
        }
        // CURRENT 与 MANIFEST/新表同验：三者状态一致
        // 才算输出状态属实。
        guard let currentMeta = reader.meta(
            named: dbPrefix + "CURRENT") else {
            throw WCError("注入回校验失败：无 CURRENT")
        }
        let currentPlain = try plainChecked(
            currentMeta, maxBytes: WCSaveCrypto.maxCurrentSize)
        guard String(decoding: currentPlain, as: UTF8.self)
            .trimmingCharacters(
                in: .whitespacesAndNewlines)
            == manifestName else {
            throw WCError("注入回校验失败：CURRENT "
                + "指向与 MANIFEST 不一致")
        }
        guard let manifestMeta = reader.meta(
            named: dbPrefix + manifestName) else {
            throw WCError("注入回校验失败：无 MANIFEST")
        }
        let info = try WCLevelDb.parseManifest(
            try plainChecked(manifestMeta,
                             maxBytes: 16 * 1024 * 1024))
        guard info.liveTables.contains(newFileNum) else {
            throw WCError("注入回校验失败：MANIFEST 未引用新表")
        }
        let padded = String(
            format: "%06lld",
            locale: Locale(identifier: "en_US_POSIX"), newFileNum)
        guard let tableMeta = reader.meta(
            named: dbPrefix + padded + ".ldb") else {
            throw WCError("注入回校验失败：无新表")
        }
        let records = try WCLevelDb.readTable(
            try plainChecked(tableMeta,
                             maxBytes: 256 * 1024 * 1024))
        guard records.contains(where: {
            $0.0.count == templateKey.count + 8
                && $0.0.prefix(templateKey.count) == templateKey
        }) else {
            throw WCError("注入回校验失败：模板记录缺失")
        }
    }
}
