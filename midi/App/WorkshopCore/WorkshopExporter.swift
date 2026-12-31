import Foundation

/// 导出器：.mcstructure / 网易平坦世界 zip / 国际 .mcworld /
/// 函数行为包 .mcpack（当前曲目直接导出，计分板按节拍调度）。
/// 命令语法一律按 opt.syntax（调用方已按三档解析），
/// 本层绝不覆盖用户选择。注入在 WorkshopInject.swift。
enum WCExporter {

    /// mcworld/网易 zip 兜底结构模板的块数上限，超过跳过
    /// （塔已预生成进区块），降级原因带回回执 warning。
    static let templateFallbackMaxBlocks = 8000
    static let localPlayerKey = Data("~local_player".utf8)

    // MARK: - 对外入口（Data 版）

    static func buildStructure(
        song: WCSong, opt: WCOptions,
        onProgress: @escaping WCProgress = { _, _ in },
        cancel: WCCancelToken? = nil
    ) throws -> Data {
        if let error = WCMcFolder.structureNameError(
            WCEngine.effectiveStructureName(opt)) {
            throw WCError(error)
        }
        onProgress(0.02, "生成命令链…")
        let blocks = WCEngine.buildCommandBlocks(song, opt)
        try cancel?.check()
        return try buildStructureFromBlocks(
            blocks, opt: opt, onProgress: onProgress,
            cancel: cancel, from: 0.05, to: 1)
    }

    /// 网易平坦世界 zip：塔预生成进区块，level.dat 用网易模板
    /// 只改名，另带 db/presets.json。语法按 opt.syntax。
    static func buildFlatWorldZip(
        song: WCSong, opt: WCOptions,
        levelDatTemplate: Data? = nil,
        onProgress: @escaping WCProgress = { _, _ in },
        cancel: WCCancelToken? = nil
    ) throws -> (data: Data, warning: String?) {
        try buildWorldZip(song: song, opt: opt,
                          levelDatTemplate: levelDatTemplate,
                          international: false,
                          onProgress: onProgress, cancel: cancel)
    }

    /// 国际版 .mcworld：塔预生成进区块，level.dat 清网易字段
    /// 并开命令开关。语法按 opt.syntax，不强制国际。
    static func buildMcWorld(
        song: WCSong, opt: WCOptions,
        levelDatTemplate: Data? = nil,
        onProgress: @escaping WCProgress = { _, _ in },
        cancel: WCCancelToken? = nil
    ) throws -> (data: Data, warning: String?) {
        try buildWorldZip(song: song, opt: opt,
                          levelDatTemplate: levelDatTemplate,
                          international: true,
                          onProgress: onProgress, cancel: cancel)
    }


    /// 函数行为包：当前曲目音符经 effectiveNotes +
    /// dedupFunctionCommands（@s 单份正文，语法按
    /// opt.syntax 贯通桶包装/自检/回执，绝不写死
    /// 网易）生成计分板调度函数包，与存档识别
    /// 生成同口径：单份时钟+镜像差值同步、活动栏
    /// 每桶、24/tick 密度限幅摊开不删音、音量
    /// 归零丢弃计数、音高全音域直写、start
    /// 先清理其它歌、stop 只停执行者、包 UUID/
    /// 版本随内容哈希、min_engine [1,16,0]。
    /// 导入游戏启用后 /function <函数名> 播放，
    /// /function <函数名>_stop 停止。生成后自检。
    static func buildFunctionPackWithReport(
        song: WCSong, opt: WCOptions,
        onProgress: @escaping WCProgress = { _, _ in },
        cancel: WCCancelToken? = nil
    ) throws -> (data: Data, report: WCMcGenerationReport) {
        let built = try buildFunctionPackEntries(
            song: song, opt: opt,
            onProgress: onProgress, cancel: cancel)
        onProgress(0.8, "打包行为包…")
        let zipEntries = built.entries.map {
            WCZip.Entry(name: $0.name, data: $0.data)
        }
        let pack = try WCZip.write(entries: zipEntries)
        try cancel?.check()
        // 条目版自检：条目已在内存，不再把整包写临时
        // 文件回读、解压出第二份全量条目。zip 编码
        // 本身由落盘回读校验覆盖（导出回校验与注入
        // 回校验都验最终产物里的包条目）。
        try WCMcFolder.validateFunctionPack(
            entries: built.entries,
            expectedFunction: built.report.functionName,
            expectedNotes: built.report.generatedNoteCount,
            expectedSyntax: opt.syntax,
            expectedUUID: built.report.packUUID,
            expectedVersion: built.report.packVersion)
        return (pack, built.report)
    }

    /// 函数包直写文件版：条目流式打包落盘，不建整包
    /// Data（注入/导出共用）。先条目自检再写，校验
    /// 不过不产生文件；落盘走 WCZip 流式写（同目录
    /// 临时件 + 原子改名），返回报告与落盘字节数。
    static func buildFunctionPackToFile(
        song: WCSong, opt: WCOptions, destination: URL,
        onProgress: @escaping WCProgress = { _, _ in },
        cancel: WCCancelToken? = nil
    ) throws -> (report: WCMcGenerationReport,
                  byteCount: Int) {
        let built = try buildFunctionPackEntries(
            song: song, opt: opt,
            onProgress: onProgress, cancel: cancel)
        onProgress(0.8, "打包行为包…")
        try cancel?.check()
        try WCMcFolder.validateFunctionPack(
            entries: built.entries,
            expectedFunction: built.report.functionName,
            expectedNotes: built.report.generatedNoteCount,
            expectedSyntax: opt.syntax,
            expectedUUID: built.report.packUUID,
            expectedVersion: built.report.packVersion)
        let zipEntries = built.entries.map {
            WCZip.Entry(name: $0.name, data: $0.data)
        }
        let byteCount = try WCZip.write(
            entries: zipEntries, to: destination)
        return (built.report, byteCount)
    }

    /// 单首函数包准备结果：实际函数名/报告/
    /// 摊开后事件表，单包与合并包共用同一
    /// 准备口径（去重/摊开/丢音计数不分叉）。
    private struct PreparedFunctionSong {
        var title: String
        var sanitized: String
        var base: String
        var report: WCMcGenerationReport
        var events: [(tick: Int, command: String)]
        var bucketLineCap: Int
    }

    private static func prepareFunctionSong(
        song: WCSong, opt: WCOptions,
        cancel: WCCancelToken? = nil
    ) throws -> PreparedFunctionSong {
        let effective = WCEngine.effectiveNotesWithStats(
            song, opt)
        let deduped = WCEngine.dedupCommandsWithStats(
            effective.notes, syntax: opt.syntax,
            forFunction: true)
        let commands = deduped.commands
        let droppedZeroVolume = effective.droppedZeroVolume
            + deduped.droppedZeroVolume
        try cancel?.check()
        guard !commands.isEmpty else {
            throw WCError("当前没有可导出的命令：检查声部静音"
                + "是否把声部全关了"
                + (droppedZeroVolume > 0
                    ? "（另有 \(droppedZeroVolume) 音"
                        + "音量归零被丢弃）" : "")
                + "。")
        }
        // 曲名口径：用户改名（opt.title）优先，未改名
        // 用原曲名；函数名与活动栏同源，不再对不上。
        let title = opt.title.isEmpty ? song.title : opt.title
        if !opt.commandName.isEmpty,
           let error = WCMcFolder.customCommandNameError(
               opt.commandName) {
            throw WCError("《\(title)》\(error)")
        }
        let sanitized = opt.commandName.isEmpty
            ? WCMcFolder.functionStemAvoidingBatchReserved(
                WCMcFolder.functionName(outputName: title))
            : opt.commandName
        // 24/tick 密度限幅摊开不删音（主音钉原
        // tick、伴奏顺延，不级联漂移），duration
        // 取 max(摊开后最后音, 原曲时长) 不截尾。
        let sorted = commands.sorted { $0.tick < $1.tick }
        let spreadResult = try WCMcFolder
            .spreadTicksPrioritized(
                sorted.map(\.tick),
                priorities: sorted.map {
                    $0.note.volume * 10
                        + min(WCEngine.sanitizedPitch(
                            $0.note.pitch), 2.0)
                })
        let spread = spreadResult.assigned
        let lastNoteTick = sorted.map(\.tick).max() ?? 0
        let spreadEnd = spread.max() ?? 0
        let speed = opt.validated().speed
        let originalDuration = song.durationSec > 0
            && song.durationSec.isFinite
            ? 5 + Int((song.durationSec * 20.0 / speed)
                .rounded())
            : 0
        guard originalDuration
                <= WCMcFolder.maxFunctionDurationTicks
        else {
            throw WCError("《\(title)》原曲时长 "
                + "\(originalDuration) tick 超过函数包上限 "
                + "\(WCMcFolder.maxFunctionDurationTicks) "
                + "tick，已拒绝生成。")
        }
        let duration = max(spreadEnd, originalDuration)
        var warnings: [String] = []
        if let warning = WCMcFolder.spreadWarning(
            moved: spreadResult.moved,
            maxShift: spreadResult.maxShift,
            noteCount: sorted.count,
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
        var signature = opt.syntax.label + "|\(duration)|"
        for (tick, command) in zip(spread, sorted) {
            signature += "\(tick)|\(command.command);"
        }
        let base = opt.commandName.isEmpty
            ? WCMcFolder.contentBase(
                sanitized: sanitized, signature: signature)
            : sanitized
        if droppedZeroVolume > 0 {
            warnings.append("丢弃音量归零 "
                + "\(droppedZeroVolume) 音（不发声）。")
        }
        if deduped.pitchFolded > 0 {
            warnings.append("\(deduped.pitchFolded) 音音高"
                + "超出基岩域 256，已钳到 256。")
        }
        let report = WCMcGenerationReport(
            generatedNoteCount: sorted.count,
            scannedNoteCount: sorted.count
                + droppedZeroVolume,
            deduplicatedSequenceCount: 0,
            deduplicatedNoteCount: 0,
            excludedSequenceCount: 0,
            excludedNoteCount: 0,
            nonSoundDroppedCount: 0,
            durationTicks: duration,
            functionName: base,
            includedSequenceCount: 1,
            warnings: warnings,
            syntax: opt.syntax,
            droppedZeroVolumeCount: droppedZeroVolume,
            pitchFoldedCount: deduped.pitchFolded)
        return PreparedFunctionSong(
            title: title, sanitized: sanitized, base: base,
            report: report,
            events: zip(spread, sorted).map {
                (tick: $0.0, command: $0.1.command)
            },
            bucketLineCap: opt.bucketLineCap)
    }

    /// 函数包条目生成核心（manifest + 函数条目 +
    /// 报告），Data 版与直写文件版共用，生成算法不变。
    private static func buildFunctionPackEntries(
        song: WCSong, opt: WCOptions,
        onProgress: @escaping WCProgress = { _, _ in },
        cancel: WCCancelToken? = nil
    ) throws -> (entries: [(name: String, data: Data)],
                  report: WCMcGenerationReport) {
        onProgress(0.05, "生成函数调度…")
        let prepared = try prepareFunctionSong(
            song: song, opt: opt, cancel: cancel)
        var report = prepared.report
        let base = prepared.base
        let startText = WCMcFolder.functionStartText(
            base: base, displayName: prepared.title,
            report: report,
            extraComments: ["MC音乐工坊导出"])
        let stopText = WCMcFolder.functionStopText(base: base)
        let tickEntries = try WCMcFolder.bucketedTickEntries(
            base: base,
            objective: WCMcFolder.clockObjective(
                functionName: base),
            events: prepared.events,
            duration: report.durationTicks,
            displayName: prepared.title,
            syntax: opt.syntax,
            bucketLineCap: opt.bucketLineCap)
        let functionEntries: [(name: String, data: Data)] = [
            ("functions/\(base).mcfunction",
             Data(startText.utf8)),
        ] + tickEntries.map {
            (name: $0.name, data: Data($0.text.utf8))
        } + [
            ("functions/\(base)_stop.mcfunction",
             Data(stopText.utf8)),
            ("functions/tick.json",
             Data("{\"values\":[\"\(base)_tick\"]}\n".utf8)),
        ]
        let identity = WCMcFolder.packIdentity(
            base: base, entries: functionEntries)
        report.contentHash = identity.contentHash
        report.packUUID = identity.headerUUID
        report.packVersion = identity.version
        let manifestData = try WCMcFolder.manifestData(
            base: base, report: report, identity: identity)
        var entries: [(name: String, data: Data)] = [
            (name: "manifest.json", data: manifestData),
        ]
        entries.append(contentsOf: functionEntries)
        return (entries, report)
    }

    /// 批量自定义指令名核心校验：批内有效名
    /// 重复、非法、保留名（batch/batch_<哈希>/
    /// 后缀形态）拦截且点名哪首。自动名重复/
    /// ownerId 撞号在合并包生成时按实际函数名
    /// 再查（buildMergedFunctionPackEntries）。
    static func validateBatchCommandNames(
        items: [(song: WCSong, opt: WCOptions)]
    ) throws {
        var seen: [String: String] = [:]
        for item in items
        where !item.opt.commandName.isEmpty {
            let title = item.opt.title.isEmpty
                ? item.song.title : item.opt.title
            if let error = WCMcFolder
                .customCommandNameError(item.opt.commandName) {
                throw WCError("《\(title)》\(error)")
            }
            let key = WCMcFolder.normalizedNameKey(
                item.opt.commandName)
            if let other = seen[key] {
                throw WCError("批量指令名重复：《\(other)》与"
                    + "《\(title)》都用 /function "
                    + "\(item.opt.commandName)，"
                    + "请给其中一首改不同的指令名")
            }
            seen[key] = title
        }
    }

    /// 批量合并单包条目：多首歌一个行为包，
    /// 一份 manifest、一份 tick.json、共享
    /// tick/sched 共用调度，每首 start/stop/
    /// 桶同包。batchBase 由选曲顺序 bases +
    /// 语法 + 每首桶上限哈希；批内净化名/实际
    /// 函数名/ownerId 任一撞号拦截点名改名。
    /// 批量每桶至少 4000 行（文件数压低防网易
    /// 加载卡死），生成后合并校验器自检。
    static func buildMergedFunctionPackEntries(
        items: [(song: WCSong, opt: WCOptions)],
        onProgress: @escaping WCProgress = { _, _ in },
        cancel: WCCancelToken? = nil
    ) throws -> (entries: [(name: String, data: Data)],
                  report: WCMergedFunctionPackReport) {
        guard items.count >= 2 else {
            throw WCError("批量合并包至少勾选 2 首歌")
        }
        try validateBatchCommandNames(items: items)
        let syntax = items[0].opt.syntax
        var preparedSongs: [PreparedFunctionSong] = []
        for (index, item) in items.enumerated() {
            try cancel?.check()
            var opt = item.opt
            opt.syntax = syntax
            opt.bucketLineCap = max(opt.bucketLineCap, 4000)
            onProgress(
                0.05 + 0.55 * Double(index)
                    / Double(items.count),
                "生成合并包 \(index + 1)/\(items.count)"
                    + "《\(opt.title)》…")
            preparedSongs.append(try prepareFunctionSong(
                song: item.song, opt: opt, cancel: cancel))
        }
        // 批内撞名/撞号拦截（点名两首）
        var sanitizedOwners: [String: String] = [:]
        var baseOwners: [String: String] = [:]
        var ownerIdOwners: [Int: String] = [:]
        for prepared in preparedSongs {
            let sanitizedKey = WCMcFolder.normalizedNameKey(
                prepared.sanitized)
            if let other = sanitizedOwners[sanitizedKey] {
                throw WCError("批量函数名重复：《\(other)》与"
                    + "《\(prepared.title)》净化名都是 "
                    + "\(prepared.sanitized)，请给其中一首"
                    + "改曲名或自定义指令名")
            }
            sanitizedOwners[sanitizedKey] = prepared.title
            let baseKey = WCMcFolder.normalizedNameKey(
                prepared.base)
            if let other = baseOwners[baseKey] {
                throw WCError("批量函数名重复：《\(other)》与"
                    + "《\(prepared.title)》都是 /function "
                    + "\(prepared.base)，请给其中一首"
                    + "改曲名或自定义指令名")
            }
            baseOwners[baseKey] = prepared.title
            let owner = WCMcFolder.ownerId(
                functionName: prepared.base)
            if owner == 0 {
                throw WCError("《\(prepared.title)》ownerId "
                    + "为零，请改曲名或自定义指令名")
            }
            if let other = ownerIdOwners[owner] {
                throw WCError("批量 ownerId 撞号：《\(other)》"
                    + "与《\(prepared.title)》在共享调度里"
                    + "同号（\(owner)），请给其中一首改"
                    + "曲名或自定义指令名")
            }
            ownerIdOwners[owner] = prepared.title
        }
        let batchBase = WCMcFolder.batchBase(
            bases: preparedSongs.map(\.base),
            syntax: syntax,
            bucketLineCaps: preparedSongs.map(
                \.bucketLineCap))
        onProgress(0.65, "生成共享调度…")
        let schedule = try WCMcFolder.mergedScheduleEntries(
            batchBase: batchBase,
            songs: preparedSongs.map {
                (base: $0.base, events: $0.events,
                 duration: $0.report.durationTicks,
                 displayName: $0.title,
                 bucketLineCap: $0.bucketLineCap)
            },
            syntax: syntax)
        try cancel?.check()
        var functionEntries: [(name: String, data: Data)] = []
        for (index, prepared) in preparedSongs.enumerated() {
            let startText = WCMcFolder.functionStartText(
                base: prepared.base,
                displayName: prepared.title,
                report: prepared.report,
                extraComments: ["MC音乐工坊批量合并包导出"],
                sharedObjectiveBase: batchBase)
            functionEntries.append((
                "functions/\(prepared.base).mcfunction",
                Data(startText.utf8)))
            functionEntries.append(contentsOf:
                schedule.buckets[index].map {
                    (name: $0.name, data: Data($0.text.utf8))
                })
            functionEntries.append((
                "functions/\(prepared.base)_stop.mcfunction",
                Data(WCMcFolder.functionStopText(
                    base: prepared.base,
                    sharedObjectiveBase: batchBase).utf8)))
        }
        functionEntries.append((
            "functions/\(batchBase)_tick.mcfunction",
            Data(schedule.tickText.utf8)))
        functionEntries.append((
            "functions/\(batchBase)_sched.mcfunction",
            Data(schedule.schedText.utf8)))
        functionEntries.append((
            "functions/tick.json",
            Data("{\"values\":[\"\(batchBase)_tick\"]}\n"
                .utf8)))
        let identity = WCMcFolder.packIdentity(
            base: batchBase, entries: functionEntries)
        var report = WCMergedFunctionPackReport(
            batchBase: batchBase,
            songs: preparedSongs.enumerated().map {
                WCMergedSongReport(
                    title: $0.element.title,
                    base: $0.element.base,
                    sanitized: $0.element.sanitized,
                    noteCount:
                        $0.element.report.generatedNoteCount,
                    bucketCount:
                        schedule.buckets[$0.offset].count,
                    durationTicks:
                        $0.element.report.durationTicks,
                    droppedZeroVolumeCount: $0.element
                        .report.droppedZeroVolumeCount,
                    warnings: $0.element.report.warnings)
            },
            syntax: syntax)
        report.contentHash = identity.contentHash
        report.packUUID = identity.headerUUID
        report.packVersion = identity.version
        let manifestData = try WCMcFolder.mergedManifestData(
            batchBase: batchBase,
            songs: report.songs.map {
                (base: $0.base, noteCount: $0.noteCount)
            },
            syntax: syntax, identity: identity)
        let entries: [(name: String, data: Data)] =
            [(name: "manifest.json", data: manifestData)]
            + functionEntries
        onProgress(0.8, "合并包自检…")
        try WCMcFolder.validateMergedFunctionPack(
            entries: entries, batchBase: batchBase,
            songs: report.songs.map {
                (base: $0.base,
                 expectedNotes: $0.noteCount)
            },
            expectedSyntax: syntax,
            expectedUUID: report.packUUID,
            expectedVersion: report.packVersion)
        return (entries, report)
    }

    /// 合并包直写文件版（注入共用）：条目自检
    /// 后流式打包落盘，返回报告与字节数。
    static func buildMergedFunctionPackToFile(
        items: [(song: WCSong, opt: WCOptions)],
        destination: URL,
        onProgress: @escaping WCProgress = { _, _ in },
        cancel: WCCancelToken? = nil
    ) throws -> (report: WCMergedFunctionPackReport,
                  byteCount: Int) {
        let built = try buildMergedFunctionPackEntries(
            items: items, onProgress: onProgress,
            cancel: cancel)
        onProgress(0.85, "打包合并行为包…")
        try cancel?.check()
        let byteCount = try WCZip.write(
            entries: built.entries.map {
                WCZip.Entry(name: $0.name, data: $0.data)
            },
            to: destination)
        return (built.report, byteCount)
    }

    // MARK: - 对外入口（落盘真回执版）

    /// 导出到 destination（原子落盘 + 回读校验），返回真回执。
    /// kind 只接受 flatWorld/structure/mcworld；
    /// 注入走 WCInjector.inject。fileName 仅作回执展示名，
    /// 实际落点由 destination 决定（UI 先净化再拼路径）。
    static func exportToFile(
        kind: WCExportKind, song: WCSong, opt: WCOptions,
        destination: URL, fileName: String,
        levelDatTemplate: Data? = nil,
        onProgress: @escaping WCProgress = { _, _ in },
        cancel: WCCancelToken? = nil
    ) throws -> WCReceipt {
        let estimate = WCEngine.estimate(song, opt)
        if !kind.isFunctionKind,
           let limitError = estimate.limitError {
            throw WCError(limitError)
        }
        guard (kind.isFunctionKind
                ? estimate.functionEvents
                : estimate.events) > 0 else {
            throw WCError("当前没有可导出的命令：检查声部静音"
                + "是否把声部全关了。")
        }
        // 函数包直写同目录临时文件（不建整包 Data），
        // 取消检查后再原子改名到 destination，语义与
        // 旧版「生成 Data→检查→原子写」一致；其余
        // 类型仍走 data。
        var data: Data?
        var packTempURL: URL?
        var byteCount = 0
        var warning: String?
        var functionReport: WCMcGenerationReport?
        switch kind {
        case .structure:
            data = try buildStructure(song: song, opt: opt,
                                      onProgress: onProgress,
                                      cancel: cancel)
        case .flatWorld:
            let built = try buildFlatWorldZip(
                song: song, opt: opt,
                levelDatTemplate: levelDatTemplate,
                onProgress: onProgress, cancel: cancel)
            data = built.data
            warning = built.warning
        case .mcworld:
            let built = try buildMcWorld(
                song: song, opt: opt,
                levelDatTemplate: levelDatTemplate,
                onProgress: onProgress, cancel: cancel)
            data = built.data
            warning = built.warning
        case .functionPack:
            let parent = destination
                .deletingLastPathComponent()
            try FileManager.default.createDirectory(
                at: parent, withIntermediateDirectories: true)
            let temp = parent.appendingPathComponent(
                ".wc-pack-\(UUID().uuidString).tmp")
            let built: (report: WCMcGenerationReport,
                        byteCount: Int)
            do {
                built = try buildFunctionPackToFile(
                    song: song, opt: opt, destination: temp,
                    onProgress: onProgress, cancel: cancel)
            } catch {
                try? FileManager.default.removeItem(at: temp)
                throw error
            }
            packTempURL = temp
            byteCount = built.byteCount
            functionReport = built.report
            warning = "实际语法：\(built.report.syntax.label)；"
                + "生成 \(built.report.generatedNoteCount) 音"
                + "（音量归零丢弃 "
                + "\(built.report.droppedZeroVolumeCount)）；"
                + "把 .mcpack 导入游戏、在世界行为包里"
                + "启用后，输入 /function "
                + built.report.functionName
                + " 播放（停止加 _stop）。"
                + (built.report.warnings.isEmpty
                    ? ""
                    : built.report.warnings
                        .joined(separator: "；"))
        case .injectSave, .injectFunctionSave,
             .batchInjectFunctionSave:
            throw WCError("注入存档请走 WCInjector")
        }
        if let data {
            byteCount = data.count
        }
        do {
            try cancel?.check()
            if let data {
                try WCAtomicFile.write(data, to: destination)
            } else if let packTempURL {
                try WCAtomicFile.renameReplacing(
                    temp: packTempURL, destination: destination)
            }
        } catch {
            if let packTempURL {
                try? FileManager.default
                    .removeItem(at: packTempURL)
            }
            throw error
        }
        // 回读校验：落盘文件与生成字节一致且格式可解析，
        // 校验不过删产物并抛错，绝不发假回执。
        do {
            try verifyExportedFile(
                at: destination, kind: kind,
                saveEncryption: opt.saveEncryption,
                expectedBytes: byteCount,
                expectedBlocks: estimate.blocks,
                expectedSize: [estimate.sizeX,
                               estimate.sizeY,
                               estimate.sizeZ],
                functionReport: functionReport)
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
        onProgress(1, "导出完成")
        return WCReceipt(
            kind: kind, fileName: fileName, url: destination,
            byteCount: byteCount, syntax: opt.syntax,
            blocks: estimate.blocks,
            events: functionReport?.generatedNoteCount
                ?? estimate.events,
            sizeX: estimate.sizeX, sizeY: estimate.sizeY,
            sizeZ: estimate.sizeZ, warning: warning, verified: true)
    }


    /// 批量结构导出（27.8.27）：01 勾选多首，每首独立
    /// .mcstructure 打包一个 zip。任一首超限/无命令/
    /// 校验失败整批抛错不落盘，不交半成品。结构方块
    /// 一次只能加载一个结构，进游戏逐个加载。
    static func exportBatchStructureToFile(
        items: [(song: WCSong, opt: WCOptions)],
        destination: URL, fileName: String,
        onProgress: @escaping WCProgress = { _, _ in },
        cancel: WCCancelToken? = nil
    ) throws -> WCReceipt {
        guard items.count >= 2 else {
            throw WCError("批量结构至少勾选 2 首歌")
        }
        var entries: [WCZip.Entry] = []
        var usedNames: Set<String> = []
        var usedStructureNames: Set<String> = []
        var totalBlocks = 0
        var totalEvents = 0
        var maxSize = [0, 0, 0]
        for (index, item) in items.enumerated() {
            try cancel?.check()
            let estimate = WCEngine.estimate(item.song, item.opt)
            if let limitError = estimate.limitError {
                throw WCError("《\(item.opt.title)》\(limitError)")
            }
            guard estimate.events > 0 else {
                throw WCError("《\(item.opt.title)》"
                    + "没有可导出的命令")
            }
            let base = Double(index) / Double(items.count)
            let span = 1.0 / Double(items.count)
            onProgress(base, "批量结构 \(index + 1)/"
                + "\(items.count)《\(item.opt.title)》…")
            // 每首结构名按曲名派生且批内唯一（唯一键
            // lowercase+NFKC 归一，全角/大小写同名
            // 也算重复），导入后结构方块各是各的歌，
            // 不再全叫「音乐」。
            var itemOpt = item.opt
            var sName = WCEngine.effectiveStructureName(itemOpt)
            if let error = WCMcFolder.structureNameError(
                sName) {
                throw WCError("《\(item.opt.title)》\(error)")
            }
            var sSuffix = 2
            while usedStructureNames.contains(
                WCMcFolder.normalizedNameKey(sName)) {
                sName = WCEngine.effectiveStructureName(itemOpt)
                    + "-\(sSuffix)"
                sSuffix += 1
            }
            usedStructureNames.insert(
                WCMcFolder.normalizedNameKey(sName))
            itemOpt.structureName = sName
            itemOpt.inventoryPreset.structureName = ""
            let data = try buildStructure(
                song: item.song, opt: itemOpt,
                onProgress: { fraction, _ in
                    onProgress(base + fraction * span * 0.9,
                               "批量结构 \(index + 1)/"
                               + "\(items.count)"
                               + "《\(item.opt.title)》…")
                }, cancel: cancel)
            try verifyStructure(
                data, expectedBlocks: estimate.blocks,
                expectedSize: [estimate.sizeX,
                               estimate.sizeY,
                               estimate.sizeZ])
            let stem = WCEngine.sanitizeFileBase(
                item.opt.title, fallback: "音乐")
                + "-\(item.opt.syntax.label)"
            var name = stem + ".mcstructure"
            var suffix = 2
            while usedNames.contains(
                WCMcFolder.normalizedNameKey(name)) {
                name = stem + "-\(suffix).mcstructure"
                suffix += 1
            }
            usedNames.insert(
                WCMcFolder.normalizedNameKey(name))
            entries.append(WCZip.Entry(name: name, data: data))
            totalBlocks += estimate.blocks
            totalEvents += estimate.events
            maxSize = [max(maxSize[0], estimate.sizeX),
                       max(maxSize[1], estimate.sizeY),
                       max(maxSize[2], estimate.sizeZ)]
        }
        try cancel?.check()
        onProgress(0.95, "打包 \(entries.count) 个结构文件…")
        let zipData = try WCZip.write(entries: entries)
        try WCAtomicFile.write(zipData, to: destination)
        // 回读校验：zip 条目数/文件名与生成一致，
        // 每条解出再验结构 size/实体数。
        do {
            let reader = try WCZipReader(url: destination)
            defer { reader.close() }
            guard reader.entries.count == entries.count else {
                throw WCError("批量结构回读校验失败："
                    + "文件数不一致")
            }
            for (meta, entry) in zip(reader.entries, entries) {
                guard meta.name == entry.name else {
                    throw WCError("批量结构回读校验失败："
                        + "文件名不一致")
                }
                let data = try reader.entryData(
                    meta, maxBytes: max(meta.rawSize, 1))
                guard data == entry.data else {
                    throw WCError("批量结构回读校验失败："
                        + "\(meta.name) 内容不一致")
                }
            }
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
        onProgress(1, "批量结构导出完成")
        let names = entries.map(\.name).joined(separator: "、")
        return WCReceipt(
            kind: .structure, fileName: fileName,
            url: destination, byteCount: zipData.count,
            syntax: items[0].opt.syntax,
            blocks: totalBlocks, events: totalEvents,
            sizeX: maxSize[0], sizeY: maxSize[1],
            sizeZ: maxSize[2],
            warning: "共 \(entries.count) 个结构文件："
                + names + "。解压后逐个用结构方块"
                + "加载进存档（一个结构方块一次加载"
                + "一个结构）。",
            verified: true)
    }

    private static func verifyExportedFile(
        at url: URL, kind: WCExportKind,
        saveEncryption: WCSaveEncryption, expectedBytes: Int,
        expectedBlocks: Int, expectedSize: [Int],
        functionReport: WCMcGenerationReport? = nil
    ) throws {
        let attrs = try FileManager.default
            .attributesOfItem(atPath: url.path)
        let size = (attrs[.size] as? NSNumber)?.intValue ?? -1
        guard size == expectedBytes, size > 0 else {
            throw WCError("导出回读校验失败：文件大小不一致")
        }
        switch kind {
        case .functionPack:
            // 落盘回读走完整自检（manifest/tick/桶/
            // 音数/每 tick 上限/无叠份），不再只看文件名。
            guard let functionReport else {
                throw WCError("导出回读校验失败：缺生成报告")
            }
            // 直接对落盘文件开 reader 逐条目读验：
            // 旧版整包 Data 读入再写临时文件回读，
            // 多两份整包拷贝。条目上限与旧版一致。
            let reader: WCZipReader
            do {
                reader = try WCZipReader(url: url)
            } catch {
                throw WCError("函数包自检失败：行为包不是"
                    + "有效 zip（\(error.localizedDescription)）")
            }
            defer { reader.close() }
            var entries: [(name: String, data: Data)] = []
            entries.reserveCapacity(reader.entries.count)
            for meta in reader.entries
            where !meta.name.hasSuffix("/") {
                entries.append((
                    name: meta.name,
                    data: try reader.entryData(
                        meta, maxBytes: 128 * 1024 * 1024)))
            }
            try WCMcFolder.validateFunctionPack(
                entries: entries,
                expectedFunction: functionReport.functionName,
                expectedNotes: functionReport.generatedNoteCount,
                expectedSyntax: functionReport.syntax,
                expectedUUID: functionReport.packUUID.isEmpty
                    ? nil : functionReport.packUUID,
                expectedVersion: functionReport.packVersion)
        case .injectFunctionSave, .batchInjectFunctionSave:
            // 注入产物由 WCInjector 自带回校验，
            // 不走 exportToFile。
            throw WCError("注入存档请走 WCInjector")
        case .structure:
            let data = try Data(contentsOf: url)
            try verifyStructure(data, expectedBlocks: expectedBlocks,
                                expectedSize: expectedSize)
        case .flatWorld, .mcworld, .injectSave:
            let reader = try WCZipReader(url: url)
            defer { reader.close() }
            for required in ["level.dat", "levelname.txt",
                             "db/CURRENT"] {
                guard reader.meta(named: required) != nil else {
                    throw WCError("导出回读校验失败：缺少 \(required)")
                }
            }
            guard let tableMeta = reader.entries.first(where: {
                $0.name.hasPrefix("db/")
                    && $0.name.hasSuffix(".ldb")
            }) else {
                throw WCError("导出回读校验失败：缺少数据库表")
            }
            // 加密状态回校验：加密时 CURRENT 与表文件都须
            // 带魔数头；明文时只验 CURRENT（内容确定为
            // MANIFEST 名，表文件首字节偶然撞魔数不能误报）。
            let checkMetas = saveEncryption == .encrypted
                ? [reader.meta(named: "db/CURRENT"), tableMeta]
                    .compactMap({ $0 })
                : [reader.meta(named: "db/CURRENT")]
                    .compactMap({ $0 })
            for meta in checkMetas {
                let head = try reader.entryData(
                    meta, maxBytes: max(meta.rawSize, 1))
                guard WCSaveCrypto.isEncrypted(head)
                        == (saveEncryption == .encrypted),
                      !WCSaveCrypto.isOldEncrypted(head) else {
                    throw WCError("导出回读校验失败："
                        + "\(meta.name) 加密状态与选择不一致")
                }
            }
        }
    }

    // MARK: - 结构 NBT

    static func verifyStructure(_ bytes: Data, expectedBlocks: Int,
                                expectedSize: [Int]) throws {
        let scanned = try WCNbtReader(data: bytes).scanStructure()
        guard scanned.size == expectedSize else {
            throw WCError("结构 size 回读不一致")
        }
        guard scanned.entityCount == expectedBlocks else {
            throw WCError("方块实体数回读不一致："
                + "\(scanned.entityCount) != \(expectedBlocks)")
        }
    }

    static func writeCommandBlockFields(
        _ w: WCNbtWriter, block: WCEngine.CommandBlock,
        x: Int, y: Int, z: Int
    ) {
        w.tStr("Command", block.command)
        w.tStr("CustomName", "")
        w.tByte("ExecuteOnFirstTick", 0)
        w.tInt("LPCommandMode", block.lpMode)
        w.tByte("LPCondionalMode", 0)
        w.tByte("LPRedstoneMode", block.auto != 0 ? 0 : 1)
        w.tLong("LastExecution", 0)
        w.tStr("LastOutput", "")
        w.tListStr("LastOutputParams", [])
        w.tInt("SuccessCount", 0)
        w.tInt("TickDelay", block.delay)
        w.tByte("TrackOutput", 0)
        w.tInt("Version", 19)
        w.tByte("auto", block.auto)
        w.tByte("conditionMet", 1)
        w.tByte("conditionalMode", 0)
        w.tStr("id", "CommandBlock")
        w.tByte("isMovable", 1)
        w.tByte("powered", 0)
        w.tInt("x", x); w.tInt("y", y); w.tInt("z", z)
    }

    private static func buildStructureFromBlocks(
        _ blocks: [WCEngine.CommandBlock], opt: WCOptions,
        onProgress: @escaping WCProgress, cancel: WCCancelToken?,
        from: Double, to: Double
    ) throws -> Data {
        func prog(_ f: Double, _ stage: String) {
            onProgress(from + (to - from) * f, stage)
        }
        prog(0.05, "布局命令方块塔…")
        let layout = try WCEngine.layout(blocks: blocks.count, opt: opt)
        let sx = layout.sizeX
        let sy = layout.sizeY
        let sz = layout.sizeZ
        let buttonFacing = opt.layout == .dense ? 2 : 1
        let blockFacings = WCEngine.facings(
            positions: layout.positions)

        var palette: [(String, Int)] = []
        var paletteIndex: [Int: Int] = [:]
        // 调色板键打包成 Int（种类*8+朝向）：旧版逐块拼
        // "\(name)|\(facing)" 字符串查表，十万块纯分配。
        // 未知方块名回落种类 3+哈希仍可能撞键，故未知走
        // 线性比对 palette（实际只有命令/连锁/按钮三类）。
        func paletteId(_ blockName: String, _ facing: Int) -> Int {
            let kind: Int
            switch blockName {
            case "minecraft:command_block": kind = 0
            case "minecraft:chain_command_block": kind = 1
            case "minecraft:stone_button": kind = 2
            default:
                if let existing = palette.firstIndex(where: {
                    $0.0 == blockName && $0.1 == facing
                }) { return existing }
                palette.append((blockName, facing))
                return palette.count - 1
            }
            let key = kind * 8 + facing
            if let existing = paletteIndex[key] { return existing }
            palette.append((blockName, facing))
            paletteIndex[key] = palette.count - 1
            return palette.count - 1
        }

        func idxOf(_ p: WCEngine.Pos) -> Int {
            p.x * sy * sz + p.y * sz + p.z
        }
        let volume = Int(Int64(sx) * Int64(sy) * Int64(sz))
        var indices = [Int32](repeating: -1, count: volume)
        let bpd = WCNbtWriter(
            capacity: min(blocks.count * 320, 1 << 20))
        for (i, block) in blocks.enumerated() {
            let p = layout.positions[i]
            indices[idxOf(p)] = Int32(
                paletteId(block.blockName, blockFacings[i]))
            bpd.compoundStart("\(idxOf(p))")
            bpd.compoundStart("block_entity_data")
            writeCommandBlockFields(bpd, block: block,
                                    x: p.x, y: p.y, z: p.z)
            bpd.compoundEnd()
            bpd.compoundEnd()
            if i % 2000 == 1999 {
                try cancel?.check()
                prog(0.1 + 0.6 * Double(i + 1) / Double(blocks.count),
                     "写入方块实体 \(i + 1)/\(blocks.count)…")
            }
        }
        indices[idxOf(layout.button)] = Int32(
            paletteId("minecraft:stone_button", buttonFacing))
        prog(0.72, "组装结构 NBT…")

        let w = WCNbtWriter()
        w.compoundStart("")
        w.tInt("format_version", 1)
        w.tListInt("size", [sx, sy, sz])
        w.compoundStart("structure")
        w.byte(9); w.name("block_indices"); w.byte(9); w.intLE(2)
        w.byte(3); w.intLE(indices.count)
        for v in indices { w.intLE(Int(v)) }
        w.byte(3); w.intLE(indices.count)
        for _ in indices { w.intLE(-1) }
        w.byte(9); w.name("entities"); w.byte(10); w.intLE(0)
        w.compoundStart("palette")
        w.compoundStart("default")
        w.byte(9); w.name("block_palette"); w.byte(10)
        w.intLE(palette.count)
        for (blockName, facing) in palette {
            w.tStr("name", blockName)
            w.compoundStart("states")
            if blockName == "minecraft:stone_button" {
                w.tByte("button_pressed_bit", 0)
            } else {
                w.tByte("conditional_bit", 0)
            }
            w.tInt("facing_direction", facing)
            w.compoundEnd()
            w.tInt("val", 1)
            w.tInt("version", 17_959_425)
            w.compoundEnd()
        }
        w.compoundStart("block_position_data")
        w.raw(try bpd.finish())
        w.compoundEnd()
        w.compoundEnd()
        w.compoundEnd()
        w.compoundEnd()
        w.tListInt("structure_world_origin",
                   opt.towerOriginCustom
                   ? [opt.towerX, opt.towerY, opt.towerZ]
                   : [0, 0, 0])
        w.compoundEnd()
        prog(0.9, "回读校验结构…")
        let bytes = try w.finish()
        try verifyStructure(bytes, expectedBlocks: blocks.count,
                            expectedSize: [sx, sy, sz])
        prog(1, "结构生成完成")
        return bytes
    }

    // MARK: - 背包预置（~local_player）

    private static func writeEmptyItem(_ w: WCNbtWriter, slot: Int?) {
        w.tByte("Count", 0)
        w.tShort("Damage", 0)
        w.tStr("Name", "")
        if let slot { w.tByte("Slot", slot) }
        w.tByte("WasPickedUp", 0)
        w.compoundEnd()
    }

    private static func writePresetItem(
        _ w: WCNbtWriter, opt: WCOptions,
        item: WCInventoryPreset.Item,
        size: (Int, Int, Int), slot: Int
    ) {
        let preset = item
        w.compoundStart("Block")
        w.tStr("name", preset.blockId)
        w.compoundStart("states")
        switch preset.blockId {
        case "minecraft:structure_block":
            w.tStr("structure_block_type", "load")
        case "minecraft:command_block",
             "minecraft:chain_command_block",
             "minecraft:repeating_command_block":
            w.tByte("conditional_bit", 0)
            w.tInt("facing_direction", 0)
        case "minecraft:light_block":
            w.tInt("block_light_level", 15)
        default:
            break
        }
        w.compoundEnd()
        w.tShort("val", 0)
        w.tInt("version", 18_168_865)
        w.compoundEnd()
        w.tByte("Count", preset.count)
        w.tShort("Damage", 0)
        w.tStr("Name", preset.blockId)
        w.tByte("Slot", slot)
        w.tByte("WasPickedUp", 0)
        if preset.blockId == "minecraft:structure_block" {
            w.compoundStart("tag")
            w.tByte("animationMode", 0)
            w.tFloat("animationSeconds", 0)
            w.tInt("data", 2)
            w.tStr("dataField", "")
            w.tByte("ignoreEntities", 0)
            w.tFloat("integrity", 100)
            w.tByte("isPowered", 0)
            w.tByte("mirror", 0)
            w.tInt("redstoneSaveMode", 0)
            w.tByte("removeBlocks", 0)
            w.tByte("rotation", 0)
            w.tLong("seed", 0)
            w.tByte("showBoundingBox", 1)
            w.tStr("structureName",
                   WCEngine.effectiveStructureName(opt,
                                                   presetFirst: true))
            w.tInt("xStructureOffset", 0)
            w.tInt("xStructureSize", size.0)
            w.tInt("yStructureOffset", 0)
            w.tInt("yStructureSize", size.1)
            w.tInt("zStructureOffset", 0)
            w.tInt("zStructureSize", size.2)
            w.compoundEnd()
        }
        w.compoundEnd()
    }

    static func writeInventoryList(
        _ w: WCNbtWriter, opt: WCOptions,
        size: (Int, Int, Int),
        existingItems: [Int: [UInt8]] = [:]
    ) {
        w.listStart("Inventory", elemType: 10, count: 36)
        let presetBySlot = Dictionary(
            opt.inventoryPreset.items.map { ($0.slot, $0) },
            uniquingKeysWith: { first, _ in first })
        for slot in 0..<36 {
            if let item = presetBySlot[slot] {
                writePresetItem(w, opt: opt, item: item,
                                size: size, slot: slot)
            } else if let raw = existingItems[slot] {
                w.raw(raw)
            } else {
                writeEmptyItem(w, slot: slot)
            }
        }
    }

    /// 合成默认玩家 NBT（新鲜世界导出用；注入无玩家记录时
    /// 不合成，见 WCInjector）。
    static func defaultPlayerNbt(
        opt: WCOptions, size: (Int, Int, Int)
    ) throws -> Data {
        let w = WCNbtWriter()
        w.compoundStart("")
        w.tShort("Air", 300)
        w.listStart("Armor", elemType: 10, count: 5)
        for _ in 0..<5 { writeEmptyItem(w, slot: nil) }
        w.listStart("Attributes", elemType: 10, count: 1)
        w.tFloat("Base", 20)
        w.tFloat("Current", 20)
        w.tFloat("DefaultMax", 20)
        w.tFloat("DefaultMin", 0)
        w.tFloat("Max", 20)
        w.tFloat("Min", 0)
        w.tStr("Name", "minecraft:health")
        w.compoundEnd()
        w.tInt("DimensionId", 0)
        w.listStart("EnderChestInventory", elemType: 10, count: 27)
        for slot in 0..<27 { writeEmptyItem(w, slot: slot) }
        w.tFloat("FallDistance", 0)
        writeInventoryList(w, opt: opt, size: size)
        w.listStart("Mainhand", elemType: 10, count: 1)
        writeEmptyItem(w, slot: nil)
        w.listStart("Offhand", elemType: 10, count: 1)
        writeEmptyItem(w, slot: nil)
        w.tByte("OnGround", 1)
        w.tInt("PlayerGameMode", 1)
        w.listStart("Pos", elemType: 5, count: 3)
        w.floatLE(0.5); w.floatLE(10); w.floatLE(0.5)
        w.listStart("Rotation", elemType: 5, count: 2)
        w.floatLE(0); w.floatLE(0)
        let slot = opt.inventoryPreset.slot
        w.tInt("SelectedInventorySlot", slot < 9 ? slot : 0)
        w.tInt("SpawnX", 0)
        w.tInt("SpawnY", 10)
        w.tInt("SpawnZ", 0)
        w.tLong("UniqueID", -1)
        w.compoundStart("abilities")
        for name in ["attackmobs", "attackplayers", "build",
                     "doorsandswitches", "instabuild",
                     "invulnerable", "mayfly", "mine", "op",
                     "opencontainers", "teleport"] {
            w.tByte(name, 1)
        }
        w.tFloat("flySpeed", 0.05)
        w.tByte("flying", 0)
        w.tByte("lightning", 0)
        w.tFloat("verticalFlySpeed", 1)
        w.tFloat("walkSpeed", 0.1)
        w.compoundEnd()
        w.tListStr("definitions", ["+minecraft:player"])
        w.tStr("format_version", "1.12.0")
        w.tStr("identifier", "minecraft:player")
        w.tInt("permissionsLevel", 2)
        w.tInt("playerPermissionsLevel", 2)
        w.compoundEnd()
        return try w.finish()
    }

    /// 替换已有玩家 NBT 的 Inventory 指定格，其余字段
    /// 原始字节原样保留；解析失败返回 nil（放弃预置）。
    static func patchPlayerInventory(
        _ data: Data, opt: WCOptions, size: (Int, Int, Int)
    ) -> Data? {
        do {
            return try patchPlayerInventoryOrThrow(
                data, opt: opt, size: size)
        } catch {
            return nil
        }
    }

    private static func patchPlayerInventoryOrThrow(
        _ data: Data, opt: WCOptions, size: (Int, Int, Int)
    ) throws -> Data {
        var scanner = WCRawNbtScanner(data: [UInt8](data))
        guard try scanner.readByte() == 10 else {
            throw WCRawNbtScanner.Failure()
        }
        _ = try scanner.readName()
        let headerEnd = scanner.pos
        let fields = try scanner.readCompoundFields(depth: 0)
        let rootEnd = scanner.pos
        let inventoryFields = fields.filter { $0.name == "Inventory" }
        guard inventoryFields.count <= 1 else {
            throw WCRawNbtScanner.Failure()
        }
        var existingItems: [Int: [UInt8]] = [:]
        if let inventory = inventoryFields.first {
            guard inventory.type == 9 else {
                throw WCRawNbtScanner.Failure()
            }
            var invScanner = WCRawNbtScanner(data: scanner.data)
            invScanner.pos = inventory.payloadStart
            let elemType = try invScanner.readByte()
            let count = try invScanner.readInt32()
            guard elemType == 10, count >= 0, count <= 36 else {
                throw WCRawNbtScanner.Failure()
            }
            for _ in 0..<count {
                let itemStart = invScanner.pos
                let itemFields = try invScanner
                    .readCompoundFields(depth: 1)
                let slotFields = itemFields.filter { $0.name == "Slot" }
                guard slotFields.count == 1,
                      slotFields[0].type == 1 else {
                    throw WCRawNbtScanner.Failure()
                }
                let slot = Int(Int8(bitPattern:
                    scanner.data[slotFields[0].payloadStart]))
                guard (0...35).contains(slot),
                      existingItems[slot] == nil else {
                    throw WCRawNbtScanner.Failure()
                }
                existingItems[slot] = Array(
                    scanner.data[itemStart..<invScanner.pos])
            }
            guard invScanner.pos == inventory.end else {
                throw WCRawNbtScanner.Failure()
            }
        }
        let inventoryWriter = WCNbtWriter()
        writeInventoryList(inventoryWriter, opt: opt, size: size,
                           existingItems: existingItems)
        let inventoryField = try inventoryWriter.finish()
        var out = Data()
        out.append(contentsOf: scanner.data[0..<headerEnd])
        for field in fields {
            if field.name == "Inventory" {
                out.append(inventoryField)
            } else {
                out.append(contentsOf:
                    scanner.data[field.start..<field.end])
            }
        }
        if inventoryFields.isEmpty { out.append(inventoryField) }
        out.append(0)
        if rootEnd < scanner.data.count {
            out.append(contentsOf:
                scanner.data[rootEnd..<scanner.data.count])
        }
        return out
    }

    // MARK: - 世界 zip（网易 / mcworld 共用）

    private struct WorldBlock {
        var name: String
        var facing: Int
        var cmd: WCEngine.CommandBlock?
    }

    private static func buildWorldZip(
        song: WCSong, opt: WCOptions, levelDatTemplate: Data?,
        international: Bool, onProgress: @escaping WCProgress,
        cancel: WCCancelToken?
    ) throws -> (data: Data, warning: String?) {
        for name in [
            WCEngine.effectiveStructureName(opt),
            WCEngine.effectiveStructureName(
                opt, presetFirst: true),
        ] {
            if let error = WCMcFolder.structureNameError(
                name) {
                throw WCError(error)
            }
        }
        onProgress(0.02, "生成命令链…")
        let blocks = WCEngine.buildCommandBlocks(song, opt)
        try cancel?.check()
        onProgress(0.08, "布局命令方块塔…")
        let layout = try WCEngine.layout(blocks: blocks.count, opt: opt)
        let origin = opt.towerOrigin(sizeX: layout.sizeX)
        let originX = origin.0
        let originY = origin.1
        let originZ = origin.2
        let buttonFacing = opt.layout == .dense ? 2 : 1
        let blockFacings = WCEngine.facings(
            positions: layout.positions)

        var byChunk: [Int64: [Int: WorldBlock]] = [:]
        var entitiesByChunk: [Int64: [(Int, Int, Int)]] = [:]
        func chunkId(_ cx: Int, _ cz: Int) -> Int64 {
            (Int64(cx) << 32) | Int64(UInt32(bitPattern: Int32(cz)))
        }
        func floorDiv(_ a: Int, _ b: Int) -> Int {
            var q = a / b
            if a % b != 0, (a < 0) != (b < 0) { q -= 1 }
            return q
        }
        func putWorld(_ wx: Int, _ wy: Int, _ wz: Int,
                      _ wb: WorldBlock) {
            let cx = floorDiv(wx, 16)
            let cz = floorDiv(wz, 16)
            let subY = floorDiv(wy, 16)
            let localIdx = (subY << 12) | ((wx - cx * 16) << 8)
                | ((wz - cz * 16) << 4) | (wy - subY * 16)
            byChunk[chunkId(cx, cz), default: [:]][localIdx] = wb
            if wb.cmd != nil {
                entitiesByChunk[chunkId(cx, cz), default: []]
                    .append((wx, wy, wz))
            }
        }
        for (i, block) in blocks.enumerated() {
            let p = layout.positions[i]
            putWorld(originX + p.x, originY + p.y, originZ + p.z,
                     WorldBlock(name: block.blockName,
                                facing: blockFacings[i], cmd: block))
            if i % 4000 == 3999 {
                try cancel?.check()
                onProgress(
                    0.08 + 0.12 * Double(i + 1) / Double(blocks.count),
                    "按区块分组 \(i + 1)/\(blocks.count)…")
            }
        }
        putWorld(originX + layout.button.x,
                 originY + layout.button.y,
                 originZ + layout.button.z,
                 WorldBlock(name: "minecraft:stone_button",
                            facing: buttonFacing, cmd: nil))
        onProgress(0.22, "生成区块…")

        let minChunkX = floorDiv(originX, 16) - 1
        let maxChunkX = floorDiv(originX + layout.sizeX - 1, 16) + 1
        let minChunkZ = floorDiv(originZ, 16) - 1
        let maxChunkZ = floorDiv(originZ + layout.sizeZ - 1, 16) + 1
        let chunkTotal = (maxChunkX - minChunkX + 1)
            * (maxChunkZ - minChunkZ + 1)
        var chunkDone = 0
        var records: [(Data, Data)] = []
        for chunkX in minChunkX...maxChunkX {
            for chunkZ in minChunkZ...maxChunkZ {
                try cancel?.check()
                let id = chunkId(chunkX, chunkZ)
                let towerHere = byChunk[id] ?? [:]
                var subIndices: Set<Int> = [0]
                for localIdx in towerHere.keys {
                    subIndices.insert(localIdx >> 12)
                }
                for subY in subIndices.sorted() {
                    let value = try buildSubChunk(
                        towerHere: towerHere, subY: subY)
                    records.append((
                        chunkKey(chunkX, chunkZ, tag: 0x2F, subY: subY),
                        value))
                }
                if var entityPositions = entitiesByChunk[id],
                   !entityPositions.isEmpty {
                    entityPositions.sort {
                        if $0.1 != $1.1 { return $0.1 < $1.1 }
                        if $0.2 != $1.2 { return $0.2 < $1.2 }
                        return $0.0 < $1.0
                    }
                    let out = WCNbtWriter(capacity: min(
                        entityPositions.count * 320, 1 << 20))
                    for (wx, wy, wz) in entityPositions {
                        let cx = floorDiv(wx, 16)
                        let cz = floorDiv(wz, 16)
                        let subY = floorDiv(wy, 16)
                        let localIdx = (subY << 12)
                            | ((wx - cx * 16) << 8)
                            | ((wz - cz * 16) << 4)
                            | (wy - subY * 16)
                        if let wb = towerHere[localIdx],
                           let cmd = wb.cmd {
                            out.raw(try commandBlockEntityNbt(
                                x: wx, y: wy, z: wz, block: cmd))
                        }
                    }
                    records.append((
                        chunkKey(chunkX, chunkZ, tag: 0x31, subY: nil),
                        try out.finish()))
                }
                var data2d = [UInt8](repeating: 0, count: 512 + 256)
                for i in 0..<256 {
                    data2d[i * 2] = 10
                    data2d[512 + i] = 1
                }
                records.append((
                    chunkKey(chunkX, chunkZ, tag: 0x2D, subY: nil),
                    Data(data2d)))
                records.append((
                    chunkKey(chunkX, chunkZ, tag: 0x2C, subY: nil),
                    Data([40])))
                records.append((
                    chunkKey(chunkX, chunkZ, tag: 0x36, subY: nil),
                    Data([2, 0, 0, 0])))
                chunkDone += 1
                onProgress(
                    0.22 + 0.33 * Double(chunkDone) / Double(chunkTotal),
                    "生成区块 \(chunkDone)/\(chunkTotal)…")
            }
        }
        var warning: String?
        if blocks.count <= templateFallbackMaxBlocks {
            let template = try buildStructureFromBlocks(
                blocks, opt: opt, onProgress: onProgress,
                cancel: cancel, from: 0.55, to: 0.72)
            let templateKey = Data(
                ("structuretemplate_"
                    + WCEngine.effectiveStructureName(opt)).utf8)
            records.append((templateKey, template))
        } else {
            warning = "大曲已跳过兜底结构模板，塔已预生成在区块里"
            onProgress(0.6, "大曲跳过兜底模板（塔已预生成）…")
        }
        if opt.inventoryPreset.enabled {
            records.append((localPlayerKey, try defaultPlayerNbt(
                opt: opt,
                size: (layout.sizeX, layout.sizeY, layout.sizeZ))))
        }
        try cancel?.check()
        let worldName = String(
            ("音乐演示-" + WCEngine.sanitizeCommandTitle(opt.title))
                .prefix(32))
        let template = try levelDatTemplate ?? WCLevelDatTemplate.data()
        let levelDat = international
            ? try patchLevelDatIntl(template, worldName: worldName)
            : try patchLevelDat(template, worldName: worldName)
        onProgress(0.74, "打包数据库…")
        let table = try WCLevelDb.buildTable(
            records: records, seqStart: 1
        ) { f in
            onProgress(0.74 + 0.14 * f, "打包数据库…")
        }
        try cancel?.check()
        let manifest = WCLevelDb.buildFreshManifest(
            table, lastSequence: Int64(records.count))
        onProgress(0.9, "压缩存档 zip…")
        var entries: [WCZip.Entry] = [
            .init(name: "level.dat", data: levelDat),
            .init(name: "level.dat_old", data: levelDat),
            .init(name: "levelname.txt", data: Data(worldName.utf8)),
            .init(name: "db/000003.ldb", data: table.bytes),
            .init(name: "db/MANIFEST-000001", data: manifest),
            .init(name: "db/CURRENT",
                  data: Data("MANIFEST-000001\n".utf8)),
            .init(name: "db/000002.log", data: Data()),
            .init(name: "db/LOCK", data: Data()),
        ]
        if !international {
            entries.append(.init(name: "db/presets.json",
                                 data: Data("{}".utf8)))
        }
        // 网易加密：仅 db 直接子文件 CURRENT/MANIFEST-*/
        // *.ldb/*.sst 加魔数头+XOR（默认密钥），
        // LOCK/.log/presets.json 原样；解密明文保持现行字节。
        if opt.saveEncryption == .encrypted {
            entries = entries.map { entry in
                guard WCSaveCrypto.isTransformableEntry(
                    entry.name, dbPrefix: "db/") else {
                    return entry
                }
                return .init(
                    name: entry.name,
                    data: WCSaveCrypto.encrypt(
                        entry.data, key: WCSaveCrypto.defaultKey))
            }
        }
        var stateNote = WCSaveCrypto.stateNote(
            input: nil, output: opt.saveEncryption)
        if international, opt.saveEncryption == .encrypted {
            stateNote += "；⚠ .mcworld 为国际版格式，"
                + "加密后国际版无法直接打开"
        }
        if !international, opt.saveEncryption == .decrypted {
            stateNote += "；⚠ 网易版存档为明文，网易版可能"
                + "无法直接打开，需要时选「网易加密」重导出"
        }
        warning = warning.map { "\($0)；\(stateNote)" }
            ?? stateNote
        let zipData = try WCZip.write(entries: entries)
        onProgress(1, warning.map { "导出完成（\($0)）" } ?? "导出完成")
        return (zipData, warning)
    }

    private static func chunkKey(_ chunkX: Int, _ chunkZ: Int,
                                 tag: Int, subY: Int?) -> Data {
        var out = Data()
        for i in 0..<4 {
            out.append(UInt8(
                (UInt32(bitPattern: Int32(chunkX))
                    >> UInt32(8 * i)) & 0xFF))
        }
        for i in 0..<4 {
            out.append(UInt8(
                (UInt32(bitPattern: Int32(chunkZ))
                    >> UInt32(8 * i)) & 0xFF))
        }
        out.append(UInt8(tag & 0xFF))
        if let subY { out.append(UInt8(subY & 0xFF)) }
        return out
    }

    /// subchunk value（version 8，单层 palette）。
    /// 地面：基岩 y=0、泥土 1...8、草 9。
    private static func buildSubChunk(
        towerHere: [Int: WorldBlock], subY: Int
    ) throws -> Data {
        var palette: [(String, Int)] = []
        var paletteIndex: [String: Int] = [:]
        func paletteId(_ name: String, _ facing: Int) -> Int {
            let key = "\(name)|\(facing)"
            if let existing = paletteIndex[key] { return existing }
            palette.append((name, facing))
            paletteIndex[key] = palette.count - 1
            return palette.count - 1
        }
        _ = paletteId("minecraft:air", 0)
        var indices = [Int](repeating: 0, count: 4096)
        let baseY = subY * 16
        for lx in 0...15 {
            for lz in 0...15 {
                for ly in 0...15 {
                    let wb = towerHere[(subY << 12) | (lx << 8)
                        | (lz << 4) | ly]
                    let worldY = baseY + ly
                    let idx = (lx << 8) | (lz << 4) | ly
                    if let wb {
                        indices[idx] = paletteId(wb.name, wb.facing)
                    } else if worldY == 0 {
                        indices[idx] = paletteId(
                            "minecraft:bedrock", 0)
                    } else if worldY >= 1, worldY <= 8 {
                        indices[idx] = paletteId("minecraft:dirt", 0)
                    } else if worldY == 9 {
                        indices[idx] = paletteId(
                            "minecraft:grass_block", 0)
                    }
                }
            }
        }
        var bits = 1
        while (1 << bits) < palette.count { bits += 1 }
        let blocksPerWord = 32 / bits
        let wordCount = (4096 + blocksPerWord - 1) / blocksPerWord
        var words = [UInt32](repeating: 0, count: wordCount)
        for i in indices.indices {
            words[i / blocksPerWord] |= UInt32(indices[i])
                << UInt32((i % blocksPerWord) * bits)
        }
        let out = WCNbtWriter(capacity: 4096)
        out.byte(8)
        out.byte(1)
        out.byte(bits << 1)
        for word in words {
            out.intLE(Int(Int32(bitPattern: word)))
        }
        out.intLE(palette.count)
        for (blockName, facing) in palette {
            out.compoundStart("")
            out.tStr("name", blockName)
            out.compoundStart("states")
            switch blockName {
            case "minecraft:command_block",
                 "minecraft:chain_command_block":
                out.tByte("conditional_bit", 0)
                out.tInt("facing_direction", facing)
            case "minecraft:stone_button":
                out.tByte("button_pressed_bit", 0)
                out.tInt("facing_direction", facing)
            case "minecraft:bedrock":
                out.tByte("infiniburn_bit", 0)
            default:
                break
            }
            out.compoundEnd()
            out.tInt("version", 17_959_425)
            out.compoundEnd()
        }
        return try out.finish()
    }

    private static func commandBlockEntityNbt(
        x: Int, y: Int, z: Int, block: WCEngine.CommandBlock
    ) throws -> Data {
        let w = WCNbtWriter()
        w.compoundStart("")
        writeCommandBlockFields(w, block: block, x: x, y: y, z: z)
        w.compoundEnd()
        return try w.finish()
    }

    // MARK: level.dat patch

    /// 网易版：只改 LevelName，保留网易字段。
    static func patchLevelDat(_ template: Data,
                              worldName: String) throws -> Data {
        let data = [UInt8](template)
        guard data.count > 8 else {
            throw WCError("level.dat 模板损坏")
        }
        let marker: [UInt8] = [8, 9, 0] + [UInt8]("LevelName".utf8)
        guard let at = indexOf(data, marker) else {
            throw WCError("level.dat 模板缺少 LevelName")
        }
        let lenAt = at + marker.count
        guard lenAt + 2 <= data.count else {
            throw WCError("level.dat 模板损坏（LevelName 截断）")
        }
        let oldLen = Int(data[lenAt]) | (Int(data[lenAt + 1]) << 8)
        guard oldLen <= data.count - (lenAt + 2) else {
            throw WCError("level.dat 模板损坏（LevelName 长度越界）")
        }
        let newName = [UInt8](worldName.utf8)
        guard newName.count <= 0xFFFF else {
            throw WCError("世界名过长，无法写入 level.dat")
        }
        var out: [UInt8] = []
        out.append(contentsOf: data[0..<lenAt])
        out.append(UInt8(newName.count & 0xFF))
        out.append(UInt8((newName.count >> 8) & 0xFF))
        out.append(contentsOf: newName)
        out.append(contentsOf: data[(lenAt + 2 + oldLen)..<data.count])
        let nbtLen = out.count - 8
        for i in 0..<4 {
            out[4 + i] = UInt8((nbtLen >> (8 * i)) & 0xFF)
        }
        return Data(out)
    }

    private static func indexOf(_ haystack: [UInt8],
                                _ needle: [UInt8]) -> Int? {
        guard needle.count <= haystack.count else { return nil }
        for i in 0...(haystack.count - needle.count) {
            var matched = true
            for j in needle.indices
            where haystack[i + j] != needle[j] {
                matched = false
                break
            }
            if matched { return i }
        }
        return nil
    }

    /// 国际版：改名、清网易字段、草方块新名、出生点/创造/命令开关。
    static func patchLevelDatIntl(_ template: Data,
                                  worldName: String) throws -> Data {
        guard template.count > 8 else {
            throw WCError("level.dat 模板损坏")
        }
        let nbtData = template.subdata(
            in: (template.startIndex + 8)..<template.endIndex)
        let root = try WCNbtReader(data: nbtData).readTypedRootFields()
        var fields = root.filter {
            !$0.0.hasPrefix("netease") && $0.0 != "prid"
        }
        func setField(_ name: String, _ value: WCNbtValue) {
            if let idx = fields.firstIndex(where: { $0.0 == name }) {
                fields[idx] = (name, value)
            } else {
                fields.append((name, value))
            }
        }
        setField("LevelName", .str(worldName))
        setField("SpawnX", .intVal(0))
        setField("SpawnY", .intVal(10))
        setField("SpawnZ", .intVal(0))
        setField("GameType", .intVal(1))
        setField("ForceGameType", .byteVal(1))
        setField("cheatsEnabled", .byteVal(1))
        setField("commandsEnabled", .byteVal(1))
        setField("commandblocksenabled", .byteVal(1))
        if let idx = fields.firstIndex(
            where: { $0.0 == "FlatWorldLayers" }),
           case .str(let flat) = fields[idx].1 {
            fields[idx] = ("FlatWorldLayers", .str(
                flat.replacingOccurrences(
                    of: "minecraft:grass\"",
                    with: "minecraft:grass_block\"")))
        }
        let nbt = try WCNbtTypedWriter.writeCompound(
            name: "", fields: fields)
        var out = Data()
        for i in 0..<4 { out.append(UInt8((10 >> (8 * i)) & 0xFF)) }
        for i in 0..<4 {
            out.append(UInt8((nbt.count >> (8 * i)) & 0xFF))
        }
        out.append(nbt)
        return out
    }
}
