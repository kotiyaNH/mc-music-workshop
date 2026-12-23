import Foundation

/// 存档注入：把结构模板写进解密存档副本的 LevelDB，
/// 原存档只读。探测平台语法只作建议/警告，绝不强制改写
/// 用户明确选择；自动档才按探测走。写后回校验通过才
/// 原子改名到输出，失败只删自建临时文件。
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
        try guardNoWal(reader, dbPrefix: dbPrefix)
        let (manifestName, info) = try readManifest(
            reader, dbPrefix: dbPrefix)
        let level = probeLevelDat(reader)
        return WCProbeResult(
            detectedSyntax: level.syntax,
            commandsEnabled: level.commandsEnabled,
            dbPrefix: dbPrefix,
            manifestName: manifestName,
            liveTableCount: info.liveTables.count,
            warning: level.warning)
    }

    private struct LevelProbe {
        var syntax: WCCommandSyntax?
        var commandsEnabled: Bool?
        var entryName: String?
        var patchedData: Data?
        var warning: String?
    }

    private static func locateDbPrefix(
        _ reader: WCZipReader
    ) throws -> String {
        if reader.meta(named: "db/CURRENT") != nil { return "db/" }
        if let found = reader.entries.first(
            where: { $0.name.hasSuffix("db/CURRENT") }) {
            return String(found.name.dropLast("CURRENT".count))
        }
        throw WCError("存档里找不到 db/CURRENT，不是解密存档")
    }

    private static func guardNoWal(
        _ reader: WCZipReader, dbPrefix: String
    ) throws {
        // WAL 非空说明有未落盘记录，只扫 .ldb 会丢数据。
        if let wal = reader.entries.first(where: { entry in
            entry.rawSize > 0
                && entry.name.hasPrefix(dbPrefix)
                && !entry.name.dropFirst(dbPrefix.count).contains("/")
                && entry.name.lowercased().hasSuffix(".log")
        }) {
            let walName = String(wal.name.dropFirst(dbPrefix.count))
            throw WCError(
                "存档数据库还有未落盘的日志（db/\(walName) 非空），"
                    + "直接注入可能丢数据或损坏存档，已拒绝注入。"
                    + "请先在游戏里打开这个存档，正常保存退出后，"
                    + "再重新导出/解密存档，然后重试注入。")
        }
    }

    private static func readManifest(
        _ reader: WCZipReader, dbPrefix: String
    ) throws -> (name: String, info: WCLevelDb.ManifestInfo) {
        guard let currentMeta = reader.meta(named: dbPrefix + "CURRENT")
        else {
            throw WCError("存档里找不到 db/CURRENT，不是解密存档")
        }
        let manifestName = String(
            decoding: try reader.entryData(
                currentMeta, maxBytes: 64 * 1024),
            as: UTF8.self)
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
        let manifestBytes = try reader.entryData(
            manifestMeta, maxBytes: 16 * 1024 * 1024)
        return (manifestName, try WCLevelDb.parseManifest(manifestBytes))
    }

    /// 读 level.dat 判网易/国际 + 命令开关；开关为 0 时
    /// 生成副本 patch（原存档不动），否则注入成功也无声。
    private static func probeLevelDat(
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
                    + "已按所选语法注入；若无声请换语法重试")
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
            let flagNames = ["cheatsEnabled", "commandsEnabled",
                             "commandblocksenabled"]
            func flag(_ name: String) -> Int? {
                fields.first { $0.0 == name }?.1.intValue
            }
            var patched: Data?
            var warning: String?
            var commandsEnabled: Bool?
            if flagNames.contains(where: { flag($0) == 0 }) {
                commandsEnabled = false
                var patchedFields = fields
                for name in flagNames {
                    if let idx = patchedFields.firstIndex(
                        where: { $0.0 == name }) {
                        patchedFields[idx] = (name, .byteVal(1))
                    } else {
                        patchedFields.append((name, .byteVal(1)))
                    }
                }
                let nbt = try WCNbtTypedWriter.writeCompound(
                    name: "", fields: patchedFields)
                var out = Data()
                out.append(raw.prefix(4))
                for i in 0..<4 {
                    out.append(UInt8((nbt.count >> (8 * i)) & 0xFF))
                }
                out.append(nbt)
                patched = out
            } else if flagNames.allSatisfy({ flag($0) == nil }) {
                warning = "存档 level.dat 未声明命令开关，"
                    + "若进游戏无声请在世界设置里开启作弊/命令方块"
            } else {
                commandsEnabled = true
            }
            return LevelProbe(
                syntax: syntax, commandsEnabled: commandsEnabled,
                entryName: entry.name, patchedData: patched,
                warning: warning)
        } catch {
            return LevelProbe(
                syntax: nil, commandsEnabled: nil,
                entryName: entry.name, patchedData: nil,
                warning: "未能探测存档平台"
                    + "（\(error.localizedDescription)），"
                    + "已按所选语法注入；若无声请换语法重试")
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
                templateKey: result.templateKey)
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
        try guardNoWal(reader, dbPrefix: dbPrefix)
        let level = probeLevelDat(reader)

        // 语法解析：自动档按探测，明确选择优先只警告。
        var warnings: [String] = []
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
        let template = try WCExporter.buildStructure(
            song: song, opt: effectiveOpt,
            onProgress: { p, stage in onProgress(p * 0.45, stage) },
            cancel: cancel)

        let (manifestName, info) = try readManifest(
            reader, dbPrefix: dbPrefix)
        guard let manifestMeta = reader.meta(
            named: dbPrefix + manifestName) else {
            throw WCError("存档缺少 MANIFEST 文件")
        }
        let manifestBytes = try reader.entryData(
            manifestMeta, maxBytes: 16 * 1024 * 1024)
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
                        + "请重新导出/解密完整存档后重试。")
            }
            let tableBytes = try reader.entryData(
                tableMeta, maxBytes: 256 * 1024 * 1024)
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
                try writeGenerated(name: entry.name,
                                   data: newManifest)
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
        try writeGenerated(name: newTableName, data: table.bytes)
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
            newFileNum: newFileNum, templateKey: templateKey)
    }

    /// 写后只读回校验：MANIFEST 引用新表、新表含模板键。
    private static func verifyInjected(
        tempURL: URL, dbPrefix: String, manifestName: String,
        newFileNum: Int64, templateKey: Data
    ) throws {
        let reader = try WCZipReader(url: tempURL)
        defer { reader.close() }
        guard let manifestMeta = reader.meta(
            named: dbPrefix + manifestName) else {
            throw WCError("注入回校验失败：无 MANIFEST")
        }
        let info = try WCLevelDb.parseManifest(
            try reader.entryData(manifestMeta,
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
            try reader.entryData(tableMeta,
                                 maxBytes: 256 * 1024 * 1024))
        guard records.contains(where: {
            $0.0.count == templateKey.count + 8
                && $0.0.prefix(templateKey.count) == templateKey
        }) else {
            throw WCError("注入回校验失败：模板记录缺失")
        }
    }
}
