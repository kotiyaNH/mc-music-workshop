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

    /// 扫目标存档已有结构模板名（只读）：遍历
    /// 存活 LevelDB 表的 structuretemplate_ 键
    /// 前缀，按 sequence 取每键最新状态（删除
    /// 墓碑不算已有）。塔注入前同名冲突校验用；
    /// 表文件逐个读（与注入扫描同成本），UI
    /// 按需调用，不进 probe 默认路径。
    static func existingStructureTemplateNames(
        saveURL: URL
    ) throws -> [String] {
        let reader = try WCZipReader(url: saveURL)
        defer { reader.close() }
        let dbPrefix = try locateDbPrefix(reader)
        let detection = try WCSaveCrypto.detect(
            reader: reader, dbPrefix: dbPrefix)
        let (_, info, _) = try readManifest(
            reader, dbPrefix: dbPrefix, detection: detection)
        var latest: [String: (seq: Int64, alive: Bool)] = [:]
        for num in info.liveTables.sorted() {
            let padded = String(
                format: "%06lld",
                locale: Locale(identifier: "en_US_POSIX"), num)
            guard let tableMeta = reader.meta(
                    named: dbPrefix + padded + ".ldb")
                    ?? reader.meta(named: dbPrefix + padded + ".sst")
            else {
                throw WCError(
                    "存档残缺：MANIFEST 引用的表文件 "
                        + "\(padded).ldb 缺失。")
            }
            let tableBytes = try WCSaveCrypto.plainData(
                try reader.entryData(
                    tableMeta, maxBytes: 256 * 1024 * 1024),
                entryLabel: "db/\(padded) 表文件",
                key: detection.key,
                validate: WCSaveCrypto.isLevelDbTablePlain)
            for (ikey, _) in try WCLevelDb.readTable(
                tableBytes) where ikey.count >= 8 {
                let userKey = ikey.dropLast(8)
                let prefix = Data("structuretemplate_".utf8)
                guard userKey.count > prefix.count,
                      userKey.prefix(prefix.count) == prefix
                else { continue }
                var tag: UInt64 = 0
                for i in 0..<8 {
                    tag |= UInt64(ikey[ikey.endIndex - 8 + i])
                        << UInt64(8 * i)
                }
                let seq = Int64(bitPattern: tag >> 8)
                let name = String(
                    decoding: userKey.dropFirst(prefix.count),
                    as: UTF8.self)
                if seq >= (latest[name]?.seq ?? -1) {
                    latest[name] = (seq, tag & 0xFF == 1)
                }
            }
        }
        return latest.filter { $0.value.alive }
            .map(\.key).sorted()
    }

    /// 结构名是否自有智能名（mystructure:<曲名>
    /// 及批量唯一后缀 -N）：同曲重复注入替换
    /// 明示；手填名与存档已有模板同名按外来
    /// 拦截改名，防覆盖别人的结构。
    static func isOwnSmartStructureName(
        _ name: String, opt: WCOptions
    ) -> Bool {
        let smart = WCEngine.smartStructureName(
            title: opt.title)
        return name == smart || name.hasPrefix(smart + "-")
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
        let structureName = WCEngine.effectiveStructureName(
            effectiveOpt)
        if let error = WCMcFolder.structureNameError(
            structureName) {
            throw WCError(error)
        }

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
        // 已有结构模板键（structuretemplate_ 前缀，
        // 按 sequence 取最新存活状态）：同名冲突
        // 在生成模板前拦截，不覆盖外来结构。
        var structureTemplates:
            [String: (seq: Int64, alive: Bool)] = [:]
        let templatePrefix = Data("structuretemplate_".utf8)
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
                let userKey = ikey.dropLast(8)
                if userKey.count > templatePrefix.count,
                   userKey.prefix(templatePrefix.count)
                       == templatePrefix {
                    let name = String(
                        decoding: userKey.dropFirst(
                            templatePrefix.count),
                        as: UTF8.self)
                    if recordSeq
                        >= (structureTemplates[name]?.seq
                            ?? -1) {
                        structureTemplates[name] =
                            (recordSeq, tag & 0xFF == 1)
                    }
                }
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
        if structureTemplates[structureName]?.alive == true {
            if isOwnSmartStructureName(
                structureName, opt: effectiveOpt) {
                warnings.append(
                    "存档已有同名结构模板 \(structureName)"
                    + "（自有智能结构名，同曲重复注入），"
                    + "本次替换旧模板；若那是别人的结构，"
                    + "改结构名再注入")
            } else {
                throw WCError(
                    "存档已有同名结构模板 \(structureName)，"
                    + "为防覆盖外来结构已拦截注入；"
                    + "请改结构名再注入")
            }
        }
        let template = try WCExporter.buildStructure(
            song: song, opt: effectiveOpt,
            onProgress: { p, stage in
                onProgress(0.62 + p * 0.04, stage)
            },
            cancel: cancel)

        let templateKey = Data(
            ("structuretemplate_" + structureName).utf8)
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

    /// 函数包注入计划：单包与合并包共用注入核
    /// 的参数面（包目录/base 列表+batchBase/
    /// 净化名列表/语法定后 builder 产物/校验/
    /// 回执文案）。builder 在语法解析后调用，
    /// 把 .mcpack 写进 core 的临时目录。
    private struct FunctionPackPlan {
        var packDirName: String
        var bases: [String]
        var sanitizeds: [String]
        var batchBase: String?
        var packUUID: String
        var packVersion: [Int]
        var totalNotes: Int
        var packURL: URL
        var kind: WCExportKind
        var completionStage: String
        var initialNotes: [String]
        var saveEncryption: WCSaveEncryption
        var validate: ([(name: String, data: Data)],
                       WCCommandSyntax) throws -> Void
        var receiptWarning: ([String],
                             WCCommandSyntax) -> String
    }

    /// 共享 sched 标记段解析：返回标记 base 顺序。
    private static func mergedMarkerBases(
        schedText: String
    ) -> [String] {
        schedText.split(separator: "\n").compactMap { line in
            line.hasPrefix(WCMcFolder.mergedSongMarkerPrefix)
                ? String(line.dropFirst(
                    WCMcFolder.mergedSongMarkerPrefix.count))
                : nil
        }
    }

    /// 从共享 sched 剪掉指定歌的标记段，其余
    /// 公共头/标记段原样保留。
    private static func prunedMergedSched(
        _ text: String, removing: Set<String>
    ) -> String {
        var kept: [String] = []
        var skipping = false
        for line in text.split(
            separator: "\n", omittingEmptySubsequences: false
        ).map(String.init) {
            if line.hasPrefix(
                WCMcFolder.mergedSongMarkerPrefix) {
                let base = String(line.dropFirst(
                    WCMcFolder.mergedSongMarkerPrefix.count))
                skipping = removing.contains(base)
            }
            if !skipping { kept.append(line) }
        }
        while kept.last?.isEmpty == true { kept.removeLast() }
        return kept.joined(separator: "\n") + "\n"
    }

    /// 剪段后同步合并包 manifest 描述（去掉被剪
    /// 歌的 /function 列表项、重算总音数），
    /// 解析不了返回 nil 保留原 manifest。
    private static func prunedMergedManifest(
        _ data: Data, removing: Set<String>
    ) -> Data? {
        guard var object = try? JSONSerialization
                .jsonObject(with: data) as? [String: Any],
              var header = object["header"]
                as? [String: Any],
              let description = header["description"]
                as? String,
              let regex = try? NSRegularExpression(
                  pattern: "/function (\\S+)（(\\d+) 音）")
        else { return nil }
        let matches = regex.matches(
            in: description,
            range: NSRange(description.startIndex...,
                           in: description))
        var listing: [String] = []
        var total = 0
        for match in matches {
            guard let baseRange = Range(
                    match.range(at: 1), in: description),
                  let countRange = Range(
                    match.range(at: 2), in: description)
            else { continue }
            let base = String(description[baseRange])
            if removing.contains(base) { continue }
            let count = Int(description[countRange]) ?? 0
            listing.append("/function \(base)（\(count) 音）")
            total += count
        }
        guard !listing.isEmpty else { return nil }
        let syntaxLabel = description.contains("国际新语法")
            ? "国际新语法" : "网易旧语法"
        header["description"] =
            "批量函数播放（合并单包共用调度）："
            + listing.joined(separator: "、")
            + "（\(syntaxLabel)，共 \(listing.count) 首，"
            + "生成 \(total) 音）"
        object["header"] = header
        return try? JSONSerialization.data(
            withJSONObject: object,
            options: [.prettyPrinted, .sortedKeys])
    }

    /// 函数包注入核（单首/批量合并共用）：
    /// 探测语法 -> builder 生成包 -> 旧包聚合
    /// 处理 -> 拷贝存档条目注入包 -> 双注册 ->
    /// 回校验 -> 原子发布。旧包规则：
    /// - 旧合并包与新批任一 family 重叠：整包
    ///   移除+注销，回执点名因此消失的歌；
    ///   不重叠旧合并包共存不动。
    /// - 每首旧单包 mcw_<family> 整包移除。
    /// - 外来包剪全部 family 文件 + tick.json
    ///   链式剪全部 family 注册。
    /// - 单首撞合并包：只剪该首 family 文件 +
    ///   共享 sched 标记段，保留其余歌；剪完
    ///   无歌则整包移除+注销。
    /// - 同 packDir（重复同批/同歌）直接替换。
    private static func injectFunctionPackCore(
        saveURL: URL, outputURL: URL,
        commandStyle: WCCommandStyle,
        fileName: String, customNames: [String],
        builder: (WCCommandSyntax, URL,
                  @escaping WCProgress) throws
            -> FunctionPackPlan,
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
        let reader = try WCZipReader(url: saveURL)
        defer { reader.close() }
        let dbPrefix = try locateDbPrefix(reader)
        let root = String(dbPrefix.dropLast("db/".count))
        // 自定义指令与存档已有外来函数重名拒绝；
        // 自有旧包（含合并包全部 stem）已在
        // existingFunctionNames 滤掉，重复注入
        // 自己照常替换/剪段。
        let existing = existingFunctionNames(
            reader: reader, root: root)
        for customName in customNames {
            if let error = WCMcFolder.duplicateCommandError(
                customName, existing: existing) {
                throw WCError(error)
            }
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
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory
            .appendingPathComponent(
                "wc-inject-fn-\(UUID().uuidString)",
                isDirectory: true)
        try fm.createDirectory(
            at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }
        onProgress(0.05, "生成函数行为包…")
        let plan = try builder(
            effectiveSyntax, tempDir, onProgress)
        notes.insert(contentsOf: plan.initialNotes, at: 0)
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
        let packDir = "\(root)behavior_packs/"
            + "\(plan.packDirName)/"
        let registerNames = [
            root + "world_behavior_packs.json",
            root + "netease_world_behavior_packs.json",
        ]
        // 扫存档已有行为包：stem/UUID/tick.json/
        // 合并包标记段（读共享 sched）。
        let packsPrefix = root + "behavior_packs/"
        struct ExistingPack {
            var stems: [String] = []
            var uuid: String?
            var tickJSONName: String?
            var manifestName: String?
            var schedName: String?
            var schedText: String?
            var markerBases: [String] = []
        }
        var packs: [String: ExistingPack] = [:]
        for meta in reader.entries {
            guard meta.name.hasPrefix(packsPrefix),
                  !meta.name.hasSuffix("/") else { continue }
            let relative = String(
                meta.name.dropFirst(packsPrefix.count))
            let parts = relative.split(separator: "/")
            guard parts.count >= 2 else { continue }
            let pack = String(parts[0])
            if parts.count == 2, parts[1] == "manifest.json" {
                packs[pack, default: ExistingPack()]
                    .manifestName = meta.name
                if let data = try? reader.entryData(
                        meta, maxBytes: 4 * 1024 * 1024),
                   let object = try? JSONSerialization
                       .jsonObject(with: data)
                       as? [String: Any],
                   let header = object["header"]
                       as? [String: Any],
                   let uuid = header["uuid"] as? String {
                    packs[pack, default: ExistingPack()]
                        .uuid = uuid
                }
            }
            if parts.count == 3, parts[1] == "functions" {
                let file = String(parts[2])
                if file.hasSuffix(".mcfunction") {
                    let stem = String(file.dropLast(
                        ".mcfunction".count))
                    packs[pack, default: ExistingPack()]
                        .stems.append(stem)
                    let packBase = pack.hasPrefix("mcw_")
                        ? String(pack.dropFirst(4)) : ""
                    if stem == packBase + "_sched",
                       WCMcFolder.isBatchReservedName(
                           packBase),
                       let data = try? reader.entryData(
                           meta, maxBytes: 64 * 1024 * 1024) {
                        let text = String(
                            decoding: data, as: UTF8.self)
                        packs[pack, default: ExistingPack()]
                            .schedName = meta.name
                        packs[pack, default: ExistingPack()]
                            .schedText = text
                        packs[pack, default: ExistingPack()]
                            .markerBases =
                            mergedMarkerBases(schedText: text)
                    }
                } else if file == "tick.json" {
                    packs[pack, default: ExistingPack()]
                        .tickJSONName = meta.name
                }
            }
        }
        var removedPackDirs: [String] = []
        var prunedFunctionFiles: Set<String> = []
        var modifiedEntries: [String: Data] = [:]
        var staleUUIDs: Set<String> = [plan.packUUID]
        for (base, sanitized) in zip(
            plan.bases, plan.sanitizeds) {
            staleUUIDs.insert(WCMcFolder.stableUUID(
                seed: "header:\(base)"))
            staleUUIDs.insert(WCMcFolder.stableUUID(
                seed: "header:\(sanitized)"))
            staleUUIDs.insert(WCMcFolder.stableUUID(
                seed: "header:v2:\(base)"))
        }
        if let batchBase = plan.batchBase {
            staleUUIDs.insert(WCMcFolder.stableUUID(
                seed: "header:\(batchBase)"))
            staleUUIDs.insert(WCMcFolder.stableUUID(
                seed: "header:v2:\(batchBase)"))
        }
        func familyStems(_ stems: [String]) -> [String] {
            stems.filter { stem in
                plan.sanitizeds.contains {
                    WCMcFolder.isFunctionFamilyStem(
                        stem, sanitized: $0)
                }
            }
        }
        func markerOverlaps(_ marker: String) -> Bool {
            plan.bases.contains(marker)
                || plan.sanitizeds.contains {
                    WCMcFolder.isFunctionFamilyStem(
                        marker, sanitized: $0)
                }
        }
        for pack in packs.keys.sorted() {
            guard let existingPack = packs[pack] else {
                continue
            }
            let dir = packsPrefix + pack + "/"
            let isMerged = !existingPack.markerBases.isEmpty
            if dir == packDir {
                // 重复同批/同歌替换：旧包条目整体
                // 跳过（下方拷贝逻辑），UUID 注销；
                // 哈希碰撞等异常下点名消失的歌。
                if isMerged {
                    let disappearing = existingPack
                        .markerBases.filter {
                            !markerOverlaps($0)
                        }
                    if !disappearing.isEmpty {
                        notes.append(
                            "已替换同目录旧合并包 \(pack)，"
                            + "其中未再包含的歌将消失："
                            + disappearing.map {
                                "/function \($0)"
                            }.joined(separator: "、"))
                    }
                }
                continue
            }
            if isMerged {
                let overlapping = existingPack.markerBases
                    .filter(markerOverlaps)
                guard !overlapping.isEmpty else {
                    continue
                }
                if plan.batchBase != nil {
                    removedPackDirs.append(dir)
                    if let uuid = existingPack.uuid {
                        staleUUIDs.insert(uuid)
                    }
                    let disappearing = existingPack
                        .markerBases.filter {
                            !markerOverlaps($0)
                        }
                    notes.append(
                        "已移除与新批重叠的旧合并包 \(pack)"
                        + (disappearing.isEmpty
                            ? "（其中歌已全部包含在新批）"
                            : "，其中未再包含的歌将消失："
                                + disappearing.map {
                                    "/function \($0)"
                                }.joined(separator: "、")))
                } else {
                    let remaining = existingPack.markerBases
                        .filter {
                            !overlapping.contains($0)
                        }
                    if remaining.isEmpty {
                        removedPackDirs.append(dir)
                        if let uuid = existingPack.uuid {
                            staleUUIDs.insert(uuid)
                        }
                        notes.append(
                            "已移除合并包 \(pack)"
                            + "（其中歌已被本次单首注入替换，"
                            + "无剩余歌）")
                    } else {
                        for stem in familyStems(
                            existingPack.stems) {
                            prunedFunctionFiles.insert(
                                dir + "functions/" + stem
                                    + ".mcfunction")
                        }
                        if let schedName =
                                existingPack.schedName,
                           let schedText =
                                existingPack.schedText {
                            modifiedEntries[schedName] = Data(
                                prunedMergedSched(
                                    schedText,
                                    removing: Set(overlapping))
                                    .utf8)
                        }
                        if let manifestName =
                                existingPack.manifestName,
                           let meta = reader.meta(
                               named: manifestName),
                           let data = try? reader.entryData(
                               meta,
                               maxBytes: 4 * 1024 * 1024),
                           let pruned = prunedMergedManifest(
                               data,
                               removing: Set(overlapping)) {
                            modifiedEntries[manifestName] =
                                pruned
                        }
                        notes.append(
                            "已从合并包 \(pack) 剪掉同名歌 "
                            + overlapping.map {
                                "/function \($0)"
                            }.joined(separator: "、")
                            + "，保留其余歌："
                            + remaining.map {
                                "/function \($0)"
                            }.joined(separator: "、"))
                    }
                }
                continue
            }
            let family = familyStems(existingPack.stems)
            guard !family.isEmpty else { continue }
            if pack.hasPrefix("mcw_") {
                removedPackDirs.append(dir)
                if let uuid = existingPack.uuid {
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
                if let tickName = existingPack.tickJSONName,
                   let meta = reader.meta(named: tickName),
                   let data = try? reader.entryData(
                       meta, maxBytes: 4 * 1024 * 1024) {
                    var pruned: Data? = data
                    for sanitized in plan.sanitizeds {
                        pruned = pruned.flatMap {
                            WCMcFolder.prunedTickJSON(
                                $0, sanitized: sanitized)
                        }
                    }
                    if let pruned {
                        modifiedEntries[tickName] = pruned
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
        if let oldUUID = packs[plan.packDirName]?.uuid {
            staleUUIDs.insert(oldUUID)
        }
        // 逐条目落临时文件再流式打包。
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
            if let modified = modifiedEntries[meta.name] {
                try stage(meta.name, modified)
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
                    to: outputEncryption(for: plan),
                    key: detection.key
                        ?? WCSaveCrypto.defaultKey)
            }
            try stage(meta.name, data)
        }
        let packReader = try WCZipReader(url: plan.packURL)
        for meta in packReader.entries {
            let data = try packReader.entryData(
                meta, maxBytes: max(meta.rawSize, 1))
            try stage(packDir + meta.name, data)
        }
        packReader.close()
        if level.entryName == nil {
            let created = try patchedLevelDatData(
                existing: nil)
            try stage(root + "level.dat", created.data)
        }
        // 注册双写：已有列表保留、清 stale UUID、
        // 追加本包；解析失败拒绝不静默清空。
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
                "pack_id": plan.packUUID,
                "version": plan.packVersion,
            ])
            let data = try JSONSerialization.data(
                withJSONObject: list,
                options: [.prettyPrinted, .sortedKeys])
            try stage(name, data)
        }
        onProgress(0.85, "打包注入副本…")
        let parent = outputURL.deletingLastPathComponent()
        try fm.createDirectory(
            at: parent, withIntermediateDirectories: true)
        let tempURL = parent.appendingPathComponent(
            ".wc-inject-fn-\(UUID().uuidString).tmp")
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
                          ($0["pack_id"] as? String)
                              == plan.packUUID
                      }).count == 1,
                      array.first(where: {
                          ($0["pack_id"] as? String)
                              == plan.packUUID
                      }).map({ entry in
                          (entry["version"] as? [Any])?
                              .compactMap {
                                  ($0 as? NSNumber)?.intValue
                              } == plan.packVersion
                      }) == true else {
                    throw WCError("注入回校验失败：注册文件 "
                        + "\(name) 本包 UUID/版本与 manifest "
                        + "不一致")
                }
            }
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
            var packEntries: [(name: String, data: Data)] = []
            for meta in verify.entries
            where meta.name.hasPrefix(packDir)
                && !meta.name.hasSuffix("/") {
                packEntries.append((
                    name: String(meta.name.dropFirst(
                        packDir.count)),
                    data: try verify.entryData(
                        meta, maxBytes: 128 * 1024 * 1024)))
            }
            try plan.validate(packEntries, effectiveSyntax)
            guard let manifestMeta = verify.meta(
                    named: packDir + "manifest.json"),
                  let manifestData = try? verify.entryData(
                      manifestMeta, maxBytes: 4 * 1024 * 1024),
                  let manifestObject = try? JSONSerialization
                      .jsonObject(with: manifestData)
                      as? [String: Any],
                  let header = manifestObject["header"]
                      as? [String: Any],
                  (header["uuid"] as? String) == plan.packUUID,
                  (header["version"] as? [Any])?.compactMap({
                      ($0 as? NSNumber)?.intValue
                  }) == plan.packVersion else {
                throw WCError("注入回校验失败：manifest "
                    + "UUID/版本与注册不一致")
            }
            try WCAtomicFile.guardNotAlias(
                input: saveURL, output: outputURL,
                message: "注入输出不能覆盖原存档")
            try WCAtomicFile.renameReplacing(
                temp: tempURL, destination: outputURL)
        } catch {
            try? fm.removeItem(at: tempURL)
            throw error
        }
        onProgress(1, plan.completionStage)
        let attrs = try fm.attributesOfItem(
            atPath: outputURL.path)
        let byteCount = (attrs[.size] as? NSNumber)?
            .intValue ?? 0
        return WCReceipt(
            kind: plan.kind, fileName: fileName,
            url: outputURL, byteCount: byteCount,
            syntax: effectiveSyntax, blocks: 0,
            events: plan.totalNotes,
            sizeX: 0, sizeY: 0, sizeZ: 0,
            warning: plan.receiptWarning(
                notes, effectiveSyntax),
            verified: true)
    }

    /// 输出加密状态由调用方 opt 决定，core 通过
    /// plan 携带（见 FunctionPackPlan 扩展字段
    /// saveEncryption）。
    private static func outputEncryption(
        for plan: FunctionPackPlan
    ) -> WCSaveEncryption {
        plan.saveEncryption
    }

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
        try injectFunctionPackCore(
            saveURL: saveURL, outputURL: outputURL,
            commandStyle: commandStyle, fileName: fileName,
            customNames: opt.commandName.isEmpty
                ? [] : [opt.commandName],
            builder: { syntax, tempDir, _ in
                var effectiveOpt = opt
                effectiveOpt.syntax = syntax
                let packURL = tempDir.appendingPathComponent(
                    "pack.mcpack")
                let built = try WCExporter
                    .buildFunctionPackToFile(
                        song: song, opt: effectiveOpt,
                        destination: packURL, cancel: cancel)
                let report = built.report
                let base = report.functionName
                return FunctionPackPlan(
                    packDirName: "mcw_\(base)",
                    bases: [base],
                    sanitizeds: [WCMcFolder.sanitizedStem(
                        ofBase: base)],
                    batchBase: nil,
                    packUUID: report.packUUID,
                    packVersion: report.packVersion,
                    totalNotes: report.generatedNoteCount,
                    packURL: packURL,
                    kind: .injectFunctionSave,
                    completionStage: "注入完成",
                    initialNotes: report.warnings,
                    saveEncryption: opt.saveEncryption,
                    validate: { entries, syntax in
                        try WCMcFolder.validateFunctionPack(
                            entries: entries,
                            expectedFunction: base,
                            expectedNotes:
                                report.generatedNoteCount,
                            expectedSyntax: syntax,
                            expectedUUID: report.packUUID,
                            expectedVersion:
                                report.packVersion)
                    },
                    receiptWarning: { notes, syntax in
                        (["实际语法：\(syntax.label)；"
                            + "生成 \(report.generatedNoteCount) 音；"
                            + "进世界输入 /function \(base) 播放"
                            + "（停止加 _stop）"] + notes)
                            .joined(separator: "；")
                    })
            },
            onProgress: onProgress, cancel: cancel)
    }

    /// 批量函数注入：多首歌合并成一个行为包
    /// 共用调度，一次注入同一存档副本；任一首
    /// 失败整批不发布（只删自建临时文件，输出
    /// 与原存档原样不动），不交半成品。批内
    /// 自定义名重复/非法/保留名、实际函数名/
    /// ownerId 撞号直接拒绝点名改名。
    static func injectFunctionBatch(
        saveURL: URL, outputURL: URL,
        items: [(song: WCSong, opt: WCOptions)],
        commandStyle: WCCommandStyle,
        fileName: String,
        onProgress: @escaping WCProgress = { _, _ in },
        cancel: WCCancelToken? = nil
    ) throws -> WCReceipt {
        guard items.count >= 2 else {
            throw WCError("批量函数注入至少勾选 2 首歌")
        }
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
        try WCExporter.validateBatchCommandNames(items: items)
        return try injectFunctionPackCore(
            saveURL: saveURL, outputURL: outputURL,
            commandStyle: commandStyle, fileName: fileName,
            customNames: items.compactMap {
                $0.opt.commandName.isEmpty
                    ? nil : $0.opt.commandName
            },
            builder: { syntax, tempDir, progress in
                let packURL = tempDir.appendingPathComponent(
                    "pack.mcpack")
                let built = try WCExporter
                    .buildMergedFunctionPackToFile(
                        items: items.map { item in
                            var opt = item.opt
                            opt.syntax = syntax
                            return (song: item.song, opt: opt)
                        },
                        destination: packURL,
                        onProgress: { fraction, stage in
                            progress(
                                0.05 + 0.13 * fraction, stage)
                        },
                        cancel: cancel)
                let report = built.report
                return FunctionPackPlan(
                    packDirName: "mcw_\(report.batchBase)",
                    bases: report.songs.map(\.base),
                    sanitizeds: report.songs.map(\.sanitized),
                    batchBase: report.batchBase,
                    packUUID: report.packUUID,
                    packVersion: report.packVersion,
                    totalNotes: report.totalNoteCount,
                    packURL: packURL,
                    kind: .batchInjectFunctionSave,
                    completionStage: "批量函数注入完成",
                    initialNotes: report.songs.flatMap { song in
                        song.warnings.map {
                            "《\(song.title)》\($0)"
                        }
                    },
                    saveEncryption: items[0].opt.saveEncryption,
                    validate: { entries, syntax in
                        try WCMcFolder
                            .validateMergedFunctionPack(
                                entries: entries,
                                batchBase: report.batchBase,
                                songs: report.songs.map {
                                    (base: $0.base,
                                     expectedNotes: $0.noteCount)
                                },
                                expectedSyntax: syntax,
                                expectedUUID: report.packUUID,
                                expectedVersion:
                                    report.packVersion)
                    },
                    receiptWarning: { notes, syntax in
                        // 第一个 /function 必须是第一首：
                        // 逐首行排在所有说明/警告之前。
                        let lines = report.songs.map {
                            "《\($0.title)》/function \($0.base)"
                                + "（\($0.noteCount) 音，"
                                + "\($0.bucketCount) 桶）"
                        }
                        var parts = [
                            "批量函数注入 \(report.songs.count) 首"
                                + "（合并单包共用调度）："
                                + lines.joined(separator: "；"),
                            "实际语法：\(syntax.label)",
                            "共 \(report.totalNoteCount) 音、"
                                + "\(report.totalBucketCount) 桶",
                            "多首歌在一个行为包里共用一份"
                                + " tick/sched 调度，逐首"
                                + " /function 播放、加 _stop 停止",
                        ]
                        if report
                            .totalDroppedZeroVolumeCount > 0 {
                            parts.append(
                                "丢弃音量归零 "
                                + "\(report.totalDroppedZeroVolumeCount)"
                                + " 音（不发声）")
                        }
                        parts.append(contentsOf: notes)
                        return parts.joined(separator: "；")
                    })
            },
            onProgress: onProgress, cancel: cancel)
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
        // 背包格预算：预置开启时每首每个预置项
        // 全批不同格（最终背包里逐首结构方块
        // 并存），总数超 36 格明确冲突报错，
        // 不静默同格覆盖。
        let totalPresetItems = items.reduce(0) {
            $0 + ($1.opt.inventoryPreset.enabled
                ? $1.opt.inventoryPreset.items.count : 0)
        }
        if totalPresetItems > 36 {
            throw WCError(
                "塔批量背包格冲突：\(items.count) 首共 "
                + "\(totalPresetItems) 个背包预置项，"
                + "超过背包 36 格，无法全批不同格；"
                + "请减少勾选歌数或预置项，"
                + "或关闭背包预置再注入")
        }
        var usedNames = Set<String>()
        var usedSlots = Set<Int>()
        func nextFreeSlot(desired: Int) -> Int? {
            for offset in 0..<36 {
                let candidate = (desired + offset) % 36
                if !usedSlots.contains(candidate) {
                    return candidate
                }
            }
            return nil
        }
        var prepared: [(song: WCSong, opt: WCOptions,
                        name: String,
                        origin: (Int, Int, Int),
                        slots: [(blockId: String, slot: Int)],
                        blocks: Int, events: Int)] = []
        var cursorX: Int?
        for (index, item) in items.enumerated() {
            var opt = item.opt
            var name = WCEngine.effectiveStructureName(opt)
            if let error = WCMcFolder.structureNameError(
                name) {
                throw WCError("《\(opt.title)》\(error)")
            }
            var suffix = 2
            while usedNames.contains(
                WCMcFolder.normalizedNameKey(name)) {
                name = WCEngine.effectiveStructureName(opt)
                    + "-\(suffix)"
                suffix += 1
            }
            usedNames.insert(
                WCMcFolder.normalizedNameKey(name))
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
            // 背包格逐首自动错格：以用户基格
            // （结构方块格，无则首个预置项格）为
            // 起点，本首主格按序取下一个空位；
            // 其余预置项同位移移位，撞格顺延到
            // 下一个空位，全批不重复。
            var assignedSlots:
                [(blockId: String, slot: Int)] = []
            if opt.inventoryPreset.enabled,
               !opt.inventoryPreset.items.isEmpty {
                let presetItems = opt.inventoryPreset.items
                let primaryIndex = presetItems.firstIndex {
                    $0.blockId == "minecraft:structure_block"
                } ?? 0
                let baseSlot = presetItems[primaryIndex].slot
                guard let primarySlot = nextFreeSlot(
                    desired: (baseSlot + index) % 36)
                else {
                    throw WCError(
                        "塔批量背包格冲突：《\(opt.title)》"
                        + "无空背包格（36 格已满），"
                        + "请减少勾选或关闭背包预置")
                }
                usedSlots.insert(primarySlot)
                let shift = primarySlot - baseSlot
                var assignedByIndex: [Int: Int] = [
                    primaryIndex: primarySlot,
                ]
                for (itemIndex, presetItem)
                in presetItems.enumerated()
                where itemIndex != primaryIndex {
                    let desired = ((presetItem.slot + shift)
                        % 36 + 36) % 36
                    guard let slot = nextFreeSlot(
                        desired: desired) else {
                        throw WCError(
                            "塔批量背包格冲突："
                            + "《\(opt.title)》无空背包格"
                            + "（36 格已满），请减少勾选"
                            + "或预置项")
                    }
                    usedSlots.insert(slot)
                    assignedByIndex[itemIndex] = slot
                }
                opt.inventoryPreset.items =
                    presetItems.enumerated().map {
                        var shifted = $0.element
                        shifted.slot =
                            assignedByIndex[$0.offset]
                            ?? shifted.slot
                        return shifted
                    }
                assignedSlots = opt.inventoryPreset.items.map {
                    (blockId: $0.blockId, slot: $0.slot)
                }
            }
            prepared.append((
                item.song, opt, name, origin, assignedSlots,
                estimate.blocks, estimate.events))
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
                do {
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
                } catch let error as WCError {
                    throw WCError(
                        "《\(item.opt.title)》\(error.message)")
                }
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
        let lines = prepared.map { item in
            let slotText = item.slots.isEmpty
                ? "未启用背包预置"
                : "背包格 " + item.slots.map {
                    "\(WCInventoryPreset.label(for: $0.blockId))"
                        + "\($0.slot)"
                }.joined(separator: "、")
            return "《\(item.opt.title)》结构名 \(item.name)，"
                + "坐标 X \(item.origin.0) Y \(item.origin.1)"
                + " Z \(item.origin.2)，\(slotText)"
        }
        onProgress(1, "塔批量注入完成")
        return WCReceipt(
            kind: .injectSave, fileName: fileName,
            url: outputURL, byteCount: last.byteCount,
            syntax: last.syntax,
            blocks: prepared.reduce(0) { $0 + $1.blocks },
            events: prepared.reduce(0) { $0 + $1.events },
            sizeX: last.sizeX,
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
