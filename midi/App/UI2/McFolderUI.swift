import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// 函数名唯一口径：UI 显示 / 一步注入回执 /
/// 包内函数名三处全走核心
/// WCMcFolder.functionName(outputName:)
/// （fallback 恒 playsound）。旧版注入回执
/// fallback 存档名、包内 fallback playsound，
/// 中文/空输出名时回执写的 /function 与包里
/// 真名对不上，进游戏报找不到函数。
func mcWorkshopFunctionName(outputName: String) -> String {
    WCMcFolder.functionName(outputName: outputName)
}

// MARK: - MC 存档压缩包（工坊导出步内嵌）
//
// 只走压缩包导入：网易 MC 文件夹不暴露给「文件」，
// 文件夹入口已删。解压副本在沙盒内只读扫描，加密
// 状态按实况明示；加密回去/解密只改副本并整份备份，
// 导出重新打包保持当前状态分享出去。

@MainActor
final class WCMcFolderStore: ObservableObject {
    static let shared = WCMcFolderStore()

    @Published private(set) var saves: [WCMcSaveEntry] = []
    @Published private(set) var selectedSaveID: String?
    @Published private(set) var scanResult: WCMcScanResult?
    @Published private(set) var isBusy = false
    @Published private(set) var status: String?
    @Published private(set) var statusIsError = false
    /// 压缩包导入的解压容器（唯一存档来源），
    /// 状态跟随进来时原样。
    @Published private(set) var archiveRoot: URL?
    @Published private(set) var archiveName: String?
    /// 输出前改名：文件名与函数名随它走。
    /// 导入前就常显预填默认名，用户先改的名
    /// 不被识别覆盖（只覆盖自动填的名）。
    @Published var outputName = "playsound"
    /// 存档导入曲名（活动栏显示，可重命名）。
    /// 默认填存档内识别原曲名；绝不借工坊选曲名、
    /// 不拿存档名冒充，实在无原名留空提示填。
    @Published var songDisplayName = ""
    /// 存档内识别原曲名（活动栏默认名；手改优先）。
    @Published private(set) var detectedTitle: String?
    /// 生成预览报告（generationReport 真调用：
    /// 界面音数/时长/去重排除警告与实际生成
    /// 同一份 selectGeneration 口径）。
    @Published private(set) var generationPreview:
        WCMcGenerationReport?
    @Published private(set) var generationPreviewError: String?
    /// 预览快照口径：报告是按哪个输出名/语法算的。
    /// 改字段后旧报告（如旧函数名 m_1）立刻失效，
    /// 界面只显示新净化名+更新中，不拿旧名冒充。
    @Published private(set) var generationPreviewOutputName: String?
    @Published private(set) var generationPreviewSyntax:
        WCCommandSyntax?
    var generationPreviewIsCurrent: Bool {
        generationPreview != nil
            && generationPreviewOutputName == outputName
            && generationPreviewCustomName == customCommandName
            && generationPreviewSyntax == currentSyntax
    }
    /// 手改且合法的输出名原样作指令名；自动名走哈希。
    /// 删空允许：已清空不回填，生成用默认哈希名。
    var customCommandName: String? {
        guard outputNameEdited,
              !outputName.trimmingCharacters(
                  in: .whitespacesAndNewlines).isEmpty,
              WCMcFolder.customCommandNameError(
                  outputName) == nil else { return nil }
        return outputName
    }
    var customCommandNameError: String? {
        guard outputNameEdited,
              !outputName.trimmingCharacters(
                  in: .whitespacesAndNewlines).isEmpty
        else { return nil }
        return WCMcFolder.customCommandNameError(outputName)
    }
    /// 与存档已有函数重名：禁用生成/注入至改名
    var duplicateCommandError: String? {
        guard let custom = customCommandName,
              let existing = scanResult?
                  .existingFunctionNames else { return nil }
        return WCMcFolder.duplicateCommandError(
            custom, existing: existing)
    }
    var commandValidationError: String? {
        customCommandNameError ?? duplicateCommandError
    }
    /// 完成卡（存档来源）：生成时快照，字段后改
    /// 只标过期；分享按钮重开同一批文件。
    @Published private(set) var doneCard: WCExportDoneCard?
    private var doneCardShareURLs: [URL] = []
    private var doneCardOutputName: String?
    private var doneCardDisplayName: String?
    private var doneCardSyntax: WCCommandSyntax?
    private var doneCardSaveID: String?
    private var doneCardCustomCommand: String?
    private var doneCardEncryptionState:
        WCMcSaveEncryptionState?
    private var doneCardIsInject = false
    /// 分享真正完成才翻已保存并落记录；取消明示待保存。
    @Published private(set) var doneCardShared = false
    private var doneCardRecordLabel = "存档导出"
    var doneCardSaveState: String {
        doneCardShared
            ? "已分享/保存（导出记录已落）"
            : "待保存/分享（生成完成不等于"
                + "已落到你手里）"
    }
    var receiptFieldsStale: Bool {
        guard doneCard != nil else { return false }
        let currentEncryption = scanResult?.encryptionState
            ?? selectedSave?.encryptionState
        return doneCardOutputName != outputName
            || doneCardDisplayName
                != activityBarTitle(outputName: outputName)
            || doneCardSyntax != currentSyntax
            || doneCardSaveID != selectedSaveID
            || doneCardCustomCommand != customCommandName
            // 行为包不含存档数据库，加解密不影响包；
            // 注入副本才比加密状态，防误报过期。
            || (doneCardIsInject
                && doneCardEncryptionState
                    != currentEncryption)
    }
    func reshareDoneCard() {
        guard !doneCardShareURLs.isEmpty,
              doneCardShareURLs.allSatisfy({
                  FileManager.default.fileExists(
                      atPath: $0.path)
              }) else {
            setStatus("分享失败：缓存文件已清理，请重新生成。",
                      error: true)
            return
        }
        presentShare(doneCardShareURLs)
    }
    /// 当前所选实际语法（视图按三档解析下传，
    /// 预览/生成/注入/自检全链同值）。
    private(set) var currentSyntax: WCCommandSyntax = .netease
    private var previewGeneration = 0
    private var autoSongDisplayName: String?
    private var songDisplayNameEdited = false
    /// 曲名归属存档：切换存档重置，不串名。
    private var songNameSaveID: String?
    private var autoOutputName: String?
    private var outputNameEdited = false
    private var generationPreviewCustomName: String?

    /// 用户编辑导入曲名时调用（自动预填不算）。
    func markSongDisplayNameEdited() {
        songDisplayNameEdited = true
    }

    /// 视图下传所选实际语法并刷新生成预览。
    func setSyntax(_ syntax: WCCommandSyntax) {
        guard syntax != currentSyntax else {
            refreshGenerationPreview()
            return
        }
        currentSyntax = syntax
        refreshGenerationPreview()
    }

    /// 生成预览真调用 generationReport（后台算，
    /// 代际守卫防迟到写回）：界面音数/时长/
    /// 警告与点生成后的实际报告同口径。
    func refreshGenerationPreview() {
        previewGeneration += 1
        let generation = previewGeneration
        guard let scanResult, scanResult.playsoundCount > 0
        else {
            generationPreview = nil
            generationPreviewError = nil
            generationPreviewOutputName = nil
            generationPreviewSyntax = nil
            return
        }
        let name = outputName
        let custom = customCommandName
        let syntax = currentSyntax
        Task.detached(priority: .userInitiated) {
            let result = Result {
                try WCMcFolder.generationReport(
                    result: scanResult, outputName: name,
                    syntax: syntax,
                    customCommandName: custom)
            }
            await MainActor.run { [weak self] in
                guard let self,
                      generation == self.previewGeneration
                else { return }
                switch result {
                case .success(let report):
                    self.generationPreview = report
                    self.generationPreviewError = nil
                    self.generationPreviewOutputName = name
                    self.generationPreviewCustomName = custom
                    self.generationPreviewSyntax = syntax
                case .failure(let error):
                    self.generationPreview = nil
                    self.generationPreviewOutputName = nil
                    self.generationPreviewSyntax = nil
                    self.generationPreviewError =
                        error.localizedDescription
                }
            }
        }
    }

    /// 活动栏实际曲名：手改名 > 存档识别名 >
    /// 函数名。绝不借工坊选曲名/存档名冒充。
    func activityBarTitle(outputName: String) -> String {
        let edited = songDisplayName.trimmingCharacters(
            in: .whitespacesAndNewlines)
        if songDisplayNameEdited, !edited.isEmpty {
            return edited
        }
        if let detectedTitle, !detectedTitle.isEmpty {
            return detectedTitle
        }
        if !edited.isEmpty { return edited }
        // 不回落工坊选曲名：标题必须与音符同源
        // （存档识别名/手改名），无名退函数名。
        return mcWorkshopFunctionName(outputName: outputName)
    }
    /// 用户编辑输出名时调用（区分自动预填与手动改动）。
    func markOutputNameEdited() {
        outputNameEdited = true
    }

    /// 操作代际：单飞守卫（isBusy）防并发，代际防
    /// 作废任务的迟到回调写回/泄漏容器。
    private var generation = 0

    private init() {}

    /// 单飞入口：忙时拒绝新操作并明说，防并发导出
    /// 读到变换一半的存档打包出混合状态 zip。
    private func beginOperation() -> Int? {
        guard !isBusy else {
            setStatus("正在处理上一个操作，等它完成再试。",
                      error: true)
            return nil
        }
        generation += 1
        isBusy = true
        return generation
    }

    var selectedSave: WCMcSaveEntry? {
        saves.first { $0.id == selectedSaveID }
    }

    func setStatus(_ text: String?, error: Bool = false) {
        status = text
        statusIsError = error
    }

    /// 导入存档压缩包（.zip/.mcworld/.mcpack）：
    /// 选择器类型用已声明的导入类型，文件不会灰掉
    /// 点不了；解压/定位/状态探测在核心层。
    func pickArchive() {
        guard !isBusy else {
            setStatus("正在处理上一个操作，等它完成再试。",
                      error: true)
            return
        }
        setStatus("正在打开文件选择器…这一步是选存档"
            + "文件进来识别：选 .zip 或 .mcworld 压缩包"
            + "即可，加密/明文自动识别。.mcpack/.mcaddon "
            + "是附加包不是存档，选了会明示无法识别。")
        DocumentPicker.shared.present(
            types: [.zip,
                    UTType(importedAs: "ci.kz.kotiya.mcworld"),
                    UTType(importedAs: "ci.kz.kotiya.mcpack")],
            allowsMultiple: false
        ) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let urls):
                if let url = urls.first {
                    self.importArchive(at: url)
                } else {
                    self.setStatus("没有选到压缩包，请再点"
                        + "「选存档压缩包进来识别」。")
                }
            case .failure(let error):
                if (error as NSError).code
                    == NSUserCancelledError {
                    self.setStatus("已取消选存档压缩包。")
                } else {
                    self.setStatus("文件选择器没能打开："
                        + error.localizedDescription
                        + "。请再点一次选存档进来识别。", error: true)
                }
            }
        }
    }

    /// 外部分享打开 / 选择器共用入口。
    func importArchive(at url: URL, securityScoped: Bool = false) {
        guard let gen = beginOperation() else {
            if securityScoped { url.stopAccessingSecurityScopedResource() }
            return
        }
        setStatus("正在解压「\(url.lastPathComponent)」"
            + "并识别存档状态…")
        Task.detached(priority: .userInitiated) {
            defer {
                if securityScoped { url.stopAccessingSecurityScopedResource() }
            }
            let result = Result {
                try WCArchiveImport.importArchive(at: url)
            }
            await MainActor.run { [weak self] in
                guard let self else {
                    if case .success(let imported) = result {
                        try? FileManager.default
                            .removeItem(at: imported.container)
                    }
                    return
                }
                guard gen == self.generation else {
                    // 作废导入的解压容器必须清理，不泄漏临时目录。
                    if case .success(let imported) = result {
                        try? FileManager.default
                            .removeItem(at: imported.container)
                    }
                    return
                }
                self.isBusy = false
                switch result {
                case .success(let imported):
                    if let old = self.archiveRoot {
                        try? FileManager.default
                            .removeItem(at: old)
                    }
                    self.archiveRoot = imported.container
                    self.archiveName = imported.archiveName
                    self.saves = imported.saves
                    self.selectedSaveID = nil
                    self.scanResult = nil
                    self.detectedTitle = nil
                    self.generationPreview = nil
                    self.generationPreviewError = nil
                    self.generationPreviewOutputName = nil
                    self.generationPreviewSyntax = nil
                    self.doneCard = nil
                    self.doneCardShareURLs = []
                    self.doneCardShared = false
                    // 新压缩包：导入曲名重置不串名，
                    // 识别到原曲名才预填（无则空）
                    self.songNameSaveID = nil
                    self.songDisplayNameEdited = false
                    self.songDisplayName = ""
                    self.autoSongDisplayName = nil
                    let states = imported.saves.map {
                        "「\($0.name)」进来时\($0.encryptionState.label)"
                    }.joined(separator: "；")
                    self.setStatus("已选进压缩包：\(states)。"
                        + "默认保持原状态，点存档只读识别。")
                    if imported.saves.count == 1,
                       let only = imported.saves.first,
                       only.hasDb {
                        self.scan(only)
                    }
                case .failure(let error):
                    self.setStatus("选进压缩包识别失败："
                        + error.localizedDescription, error: true)
                }
            }
        }
    }

    /// 导出当前存档压缩包：保持当前状态打包分享
    /// （进来加密出去加密、进来明文出去明文，
    /// 除非已明确点加密/解密统一）。
    func exportArchive(target: WCSaveEncryption) {
        guard let save = selectedSave,
              let container = archiveRoot else { return }
        guard let gen = beginOperation() else { return }
        let ext = (archiveName?.lowercased()
            .hasSuffix(".mcworld") == true) ? "mcworld" : "zip"
        let base = mcWorkshopFunctionName(
            outputName: outputName)
        Task.detached(priority: .userInitiated) {
            let result = Result { () -> (URL, String) in
                // 选择器驱动变换：不因活文件状态匹配而跳过，
                // 让 transformSaveEncryption 核对全量文件（含孤儿旧档）；
                // 变换前后魔数对账。
                let before = WCMcFolder
                    .detectEncryptionState(saveURL: save.url)
                let targetState: WCMcSaveEncryptionState =
                    target == .encrypted ? .encrypted : .plain
                let receipt = try WCMcFolder
                    .transformSaveEncryption(
                        save: save, root: container,
                        to: target)
                var note = receipt.message + "；"
                let after = WCMcFolder
                    .detectEncryptionState(saveURL: save.url)
                guard after == targetState else {
                    throw WCError(
                        "自检差异：变换后状态为"
                        + "\(after.label)，目标为"
                        + "\(targetState.label)，已取消导出。")
                }
                note += "魔数自检通过（"
                    + "\(before.label)→\(after.label)）；"
                let dest = FileManager.default.temporaryDirectory
                    .appendingPathComponent(
                        "McArchiveExports", isDirectory: true)
                    .appendingPathComponent(
                        UUID().uuidString, isDirectory: true)
                    .appendingPathComponent("\(base).\(ext)")
                try WCArchiveImport.exportArchive(
                    save: save, to: dest)
                return (dest, note)
            }
            await MainActor.run { [weak self] in
                guard let self, gen == self.generation else {
                    if case .success(let pair) = result {
                        try? FileManager.default.removeItem(
                            at: pair.0.deletingLastPathComponent())
                    }
                    return
                }
                self.isBusy = false
                switch result {
                case .success(let pair):
                    self.doneCardOutputName = self.outputName
                    self.doneCardDisplayName =
                        self.activityBarTitle(
                            outputName: self.outputName)
                    self.doneCardSyntax = self.currentSyntax
                    self.doneCardSaveID = save.id
                    self.doneCardCustomCommand =
                        self.customCommandName
                    self.doneCardEncryptionState =
                        save.encryptionState
                    self.doneCardIsInject = false
                    self.doneCardShareURLs = [pair.0]
                    self.doneCardShared = false
                    self.doneCardRecordLabel =
                        "打包存档副本（未注入新内容）"
                    self.doneCard = WCExportDoneCard(
                        headline: "存档副本打包完成（未注入存档）",
                        sourceLabel: "存档「\(save.name)」",
                        methodLabel: "打包存档副本（未注入"
                            + "新内容）",
                        inGameText: "把副本导入游戏即可，"
                            + "内容与当前存档副本一致。",
                        title: self.activityBarTitle(
                            outputName: self.outputName),
                        customCommandName: nil,
                        durationTicks: nil,
                        functionName: nil,
                        fileName: pair.0.lastPathComponent,
                        fileTypeLabel: ext == "mcworld"
                            ? "存档 .mcworld" : "存档副本 .zip",
                        targetSaveName: nil,
                        growthBytes: nil,
                        byteCount: (try? pair.0
                            .resourceValues(
                                forKeys: [.fileSizeKey]))?
                            .fileSize,
                        noteCount: nil,
                        formLabel: ext == "mcworld"
                            ? "存档副本 .mcworld"
                            : "存档副本 .zip",
                        locationText: "无塔坐标：整份存档"
                            + "副本打包",
                        cryptoText: "")
                    self.setStatus(pair.1
                        + "已打包存档，分享出去即可导入游戏。")
                    self.refreshSaves(keepStatus: true)
                    self.presentShare([pair.0])
                case .failure(let error):
                    self.setStatus("打包导出失败："
                        + error.localizedDescription, error: true)
                    self.refreshSaves(keepStatus: true)
                }
            }
        }
    }

    /// 一步注入并导出：把识别出的函数写进存档副本
    /// 行为包并注册，打包分享。原存档不动。
    func injectAndExport() {
        guard let save = selectedSave,
              let scanResult else { return }
        // 指令名校验在 beginOperation 前：旧版置
        // isBusy 后直接 return 不复位，存档区永久
        // 「处理中」全禁用只能杀 App（夜审P1）
        if let commandValidationError {
            setStatus(commandValidationError, error: true)
            return
        }
        guard let gen = beginOperation() else { return }
        let name = outputName
        let custom = customCommandName
        let disp = activityBarTitle(outputName: name)
        let syntax = currentSyntax
        let ext = (archiveName?.lowercased()
            .hasSuffix(".mcworld") == true) ? "mcworld" : "zip"
        Task.detached(priority: .userInitiated) {
            let result = Result { () -> (URL, String) in
                // 生成报告为音数/函数名唯一口径
                // （净化名+内容哈希），回执/包目录/
                // 包内函数名全以报告为准。
                let (files, report) = try WCMcFolder
                    .makeExportFilesWithReport(
                        result: scanResult, outputName: name,
                        displayName: disp, syntax: syntax,
                        customCommandName: custom)
                guard report.syntax == syntax else {
                    throw WCError("生成语法口径不一致，"
                        + "已取消注入。")
                }
                let base = report.functionName
                guard let pack = files.first(where: {
                    $0.fileName.hasSuffix(".mcpack") })
                else { throw WCError("行为包生成失败") }
                let fm = FileManager.default
                let work = fm.temporaryDirectory
                    .appendingPathComponent(
                        "McInjectExports", isDirectory: true)
                    .appendingPathComponent(
                        UUID().uuidString, isDirectory: true)
                let copy = work.appendingPathComponent(
                    save.url.lastPathComponent,
                    isDirectory: true)
                try fm.createDirectory(at: work,
                    withIntermediateDirectories: true)
                try fm.copyItem(at: save.url, to: copy)
                let packFile = work.appendingPathComponent(
                    pack.fileName)
                try pack.data.write(to: packFile)
                let reader = try WCZipReader(url: packFile)
                defer { reader.close() }
                let packDir = copy.appendingPathComponent(
                    "behavior_packs/mcw_\(base)",
                    isDirectory: true)
                // 旧同名包 UUID 先读出（内容哈希变
                // UUID 也变，注册里新旧一并清理）。
                var staleUUIDs: Set<String> = [report.packUUID,
                    WCMcFolder.stableUUID(
                        seed: "header:\(base)"),
                    WCMcFolder.stableUUID(
                        seed: "header:\(WCMcFolder.sanitizedStem(ofBase: base))"),
                    WCMcFolder.stableUUID(
                        seed: "header:v2:\(base)")]
                if let oldData = try? Data(contentsOf:
                        packDir.appendingPathComponent(
                            "manifest.json")),
                   let oldObj = try? JSONSerialization
                        .jsonObject(with: oldData)
                        as? [String: Any],
                   let oldHeader = oldObj["header"]
                        as? [String: Any],
                   let oldUUID = oldHeader["uuid"] as? String {
                    staleUUIDs.insert(oldUUID)
                }
                try? fm.removeItem(at: packDir)
                // 同名函数跨包扫描（副本内）：工坊旧包
                // 整包移除并注销，外来包只删同名函数
                // + 剪 tick.json，防同名 tick 双跑。
                var conflictNotes: [String] = []
                let sanitized = WCMcFolder.sanitizedStem(
                    ofBase: base)
                let packsDir = copy.appendingPathComponent(
                    "behavior_packs", isDirectory: true)
                let packDirs = (try? fm.contentsOfDirectory(
                    at: packsDir,
                    includingPropertiesForKeys: nil)) ?? []
                for dir in packDirs
                where dir.lastPathComponent != "mcw_\(base)" {
                    let fnDir = dir.appendingPathComponent(
                        "functions", isDirectory: true)
                    let fnFiles = (try? fm
                        .contentsOfDirectory(
                            at: fnDir,
                            includingPropertiesForKeys: nil))
                        ?? []
                    let family = fnFiles.filter {
                        $0.pathExtension == "mcfunction"
                            && WCMcFolder
                                .isFunctionFamilyStem(
                                    $0.deletingPathExtension()
                                        .lastPathComponent,
                                    sanitized: sanitized)
                    }
                    guard !family.isEmpty else { continue }
                    if dir.lastPathComponent
                        .hasPrefix("mcw_") {
                        if let data = try? Data(contentsOf:
                                dir.appendingPathComponent(
                                    "manifest.json")),
                           let obj = try? JSONSerialization
                               .jsonObject(with: data)
                               as? [String: Any],
                           let header = obj["header"]
                               as? [String: Any],
                           let uuid = header["uuid"]
                               as? String {
                            staleUUIDs.insert(uuid)
                        }
                        try? fm.removeItem(at: dir)
                        conflictNotes.append(
                            "已移除同名旧函数包 "
                            + dir.lastPathComponent)
                    } else {
                        for file in family {
                            try? fm.removeItem(at: file)
                        }
                        let tickURL = fnDir
                            .appendingPathComponent(
                                "tick.json")
                        if let data = try? Data(
                                contentsOf: tickURL) {
                            if let pruned = WCMcFolder
                                .prunedTickJSON(
                                    data,
                                    sanitized: sanitized) {
                                try? pruned.write(to: tickURL)
                            } else {
                                conflictNotes.append(
                                    "行为包 "
                                    + dir.lastPathComponent
                                    + " 的 tick.json 解析"
                                    + "不了，未剪同名注册")
                            }
                        }
                        conflictNotes.append(
                            "已从行为包 "
                            + dir.lastPathComponent
                            + " 移除同名函数 "
                            + "\(family.count) 个")
                    }
                }
                // 一步注入补 level.dat 命令开关：复用
                // 核心 patchedLevelDatData（缺失补写
                // 模板、缺字段也写、嵌套 gamerule
                // 一并开）；解析失败抛错明示拒绝，
                // 不假装已开。原存档不动，只改副本。
                let levelURL = copy.appendingPathComponent(
                    "level.dat")
                let existingLevel = fm.fileExists(
                    atPath: levelURL.path)
                    ? try Data(contentsOf: levelURL) : nil
                let patchedLevel: (data: Data,
                                   originallyEnabled: Bool,
                                   created: Bool)
                do {
                    patchedLevel = try WCInjector
                        .patchedLevelDatData(
                            existing: existingLevel)
                } catch {
                    throw WCError("存档 level.dat 解析失败，"
                        + "无法确认/打开命令开关，已取消"
                        + "注入（不拿模板覆盖原文件）："
                        + error.localizedDescription)
                }
                try patchedLevel.data.write(to: levelURL)
                let levelNote = patchedLevel.created
                    ? "存档缺 level.dat，已在副本补写一份"
                        + "并打开命令开关"
                    : (patchedLevel.originallyEnabled
                        ? "命令开关原本已开"
                        : "命令开关原为关/未声明，已在副本"
                            + "打开（含嵌套 gamerule）")
                var manifestUUID = ""
                // 包内实际音数（桶文件 playsound 行），
                // 注入后回读对账的期望值
                var expectedSoundCount = 0
                for entry in reader.entries
                where !entry.name.hasSuffix("/") {
                    let data = try reader.entryData(
                        entry, maxBytes: 64 * 1024 * 1024)
                    if entry.name.hasPrefix(
                        "functions/\(base)_b"),
                       entry.name.hasSuffix(".mcfunction") {
                        expectedSoundCount += String(
                            decoding: data, as: UTF8.self)
                            .components(separatedBy: "\n")
                            .filter {
                                $0.contains("playsound ")
                            }.count
                    }
                    let dest = packDir.appendingPathComponent(
                        entry.name)
                    try fm.createDirectory(
                        at: dest.deletingLastPathComponent(),
                        withIntermediateDirectories: true)
                    try data.write(to: dest)
                    if entry.name == "manifest.json",
                       let obj = try? JSONSerialization
                        .jsonObject(with: data)
                        as? [String: Any],
                       let header = obj["header"]
                        as? [String: Any],
                       let uuid = header["uuid"] as? String {
                        manifestUUID = uuid
                    }
                }
                guard manifestUUID == report.packUUID else {
                    throw WCError("行为包清单 UUID 与生成"
                        + "报告不一致，已取消注入。")
                }
                // 无条件双写两个注册文件：网易认
                // 哪个未定，单写实测函数找不到，
                // 双写必须保留。任一已有文件损坏
                // （读不出/不是注册数组）直接抛错
                // 取消注入，绝不静默清空重写——
                // 清空会把存档原有行为包注册全抹掉。
                // 旧版只拦 world_ 开头，netease_
                // 损坏被静默清空即此坑。
                let regNames =
                    ["world_behavior_packs.json",
                     "netease_world_behavior_packs.json"]
                for regName in regNames {
                    let reg = copy.appendingPathComponent(regName)
                    var list: [[String: Any]] = []
                    if fm.fileExists(atPath: reg.path) {
                        guard let data = try? Data(
                                contentsOf: reg),
                              let arr = try? JSONSerialization
                                .jsonObject(with: data)
                                as? [[String: Any]]
                        else {
                            throw WCError(
                                "存档注册文件 \(regName) 已损坏，"
                                + "为免抹掉原有行为包注册，"
                                + "已取消注入。")
                        }
                        list = arr
                    }
                    list.removeAll {
                        staleUUIDs.contains(
                            $0["pack_id"] as? String ?? "") }
                    // UUID/版本与 manifest 同一份报告
                    // 值，双注册三处同步。
                    list.append(
                        ["pack_id": manifestUUID,
                         "version": report.packVersion])
                    let out = try JSONSerialization.data(
                        withJSONObject: list,
                        options: [.prettyPrinted])
                    try out.write(to: reg)
                }
                // 注入后回读对账，不过不报成功：
                // 两注册文件都含本包 UUID 且仅一份、
                // 函数文件齐全、桶内音数与生成包
                // 一致、清单 UUID 与注册一致。
                try Self.verifyInjectedPack(
                    saveCopy: copy, packDir: packDir,
                    base: base,
                    manifestUUID: manifestUUID,
                    expectedVersion: report.packVersion,
                    expectedSoundCount: report
                        .generatedNoteCount,
                    scannedSoundCount: scanResult
                        .playsoundCount)
                guard expectedSoundCount
                        == report.generatedNoteCount else {
                    throw WCError("注入回读失败：生成包音数 "
                        + "\(expectedSoundCount) 与报告 "
                        + "\(report.generatedNoteCount) "
                        + "对不上，已取消导出。")
                }
                var entry = save
                entry.url = copy
                let dest = work.appendingPathComponent(
                    "\(base)-注入函数.\(ext)")
                try WCArchiveImport.exportArchive(
                    save: entry, to: dest)
                let grownKB = pack.data.count / 1024
                // 回执带实际语法/生成计数/全部警告
                // （主簇外排除、Jaccard 去重、摊开、
                // vol=0 丢弃、折叠）与 level.dat 说明。
                let receipt = "来源：存档「\(save.name)」"
                    + "扫描的歌（非工坊选曲），曲名"
                    + "「\(disp)」；实际语法："
                    + "\(report.syntax.label)；"
                    + "生成 \(report.generatedNoteCount) 音"
                    + "（扫描 \(report.scannedNoteCount) 音，"
                    + "时长 \(WCMcFolder.mmss(report.durationTicks))"
                    + " / \(report.durationTicks) tick）；"
                    + levelNote + "；"
                    + (conflictNotes + report.warnings)
                        .joined(separator: "；")
                return (dest, "\(base)|\(grownKB)"
                    + "|\(report.durationTicks)"
                    + "|\(report.generatedNoteCount)"
                    + "|\(receipt)")
            }
            await MainActor.run { [weak self] in
                guard let self, gen == self.generation
                else { return }
                self.isBusy = false
                switch result {
                case .success(let pair):
                    let parts = pair.1.split(separator: "|")
                    let fn = parts.first.map(String.init) ?? ""
                    let kb = parts.count > 1
                        ? String(parts[1]) : "0"
                    let receipt = parts.count > 4
                        ? parts.dropFirst(4)
                            .joined(separator: "|") : ""
                    self.doneCardOutputName = name
                    self.doneCardDisplayName = disp
                    self.doneCardSyntax = syntax
                    self.doneCardSaveID = save.id
                    self.doneCardCustomCommand = custom
                    self.doneCardEncryptionState =
                        save.encryptionState
                    self.doneCardIsInject = true
                    self.doneCardShareURLs = [pair.0]
                    self.doneCardShared = false
                    self.doneCardRecordLabel =
                        "注入存档里的歌回存档副本"
                    self.doneCard = WCExportDoneCard(
                        headline: "单首函数注入完成，已导出存档副本",
                        sourceLabel: "存档「\(save.name)」扫描的歌",
                        methodLabel: "注入存档里的歌回存档副本",
                        inGameText: "把副本导入游戏，进世界"
                            + "输入播放指令，活动栏显示"
                            + "「\(disp)」和进度，音乐在世界里"
                            + "播放；不用再启用行为包。",
                        title: disp,
                        customCommandName:
                            WCMcFolder.sanitizedStem(
                                ofBase: fn),
                        durationTicks: parts.count > 2
                            ? Int(parts[2]) : nil,
                        functionName: fn,
                        fileName: pair.0.lastPathComponent,
                        fileTypeLabel: ext == "mcworld"
                            ? "存档 .mcworld" : "存档副本 .zip",
                        targetSaveName: save.name,
                        growthBytes: (Int(kb) ?? 0) * 1024,
                        byteCount: (try? pair.0
                            .resourceValues(
                                forKeys: [.fileSizeKey]))?
                            .fileSize,
                        noteCount: parts.count > 3
                            ? Int(parts[3]) : nil,
                        formLabel: ext == "mcworld"
                            ? "注入存档副本 .mcworld（函数）"
                            : "注入存档副本 .zip（函数）",
                        locationText: "无塔坐标：函数注入存档副本「\(save.name)」，进世界用指令播放",
                        cryptoText: "")
                    self.setStatus("注入成功并已导出存档，"
                        + "文件增长约 \(kb) KB。\(receipt)"
                        + "进世界输入 /function \(fn) "
                        + "开始播放，输入 /function "
                        + "\(fn)_stop 停止。")
                    self.presentShare([pair.0])
                case .failure(let error):
                    self.setStatus("注入导出失败："
                        + error.localizedDescription,
                        error: true)
                }
            }
        }
    }

    // MARK: 列存档 / 只读扫描

    func refreshSaves(keepStatus: Bool = false) {
        guard let container = archiveRoot else { return }
        guard let gen = beginOperation() else { return }
        Task.detached(priority: .userInitiated) {
            let result = Result { try WCMcFolder.listSaves(
                root: container) }
            await MainActor.run { [weak self] in
                guard let self, gen == self.generation else { return }
                self.isBusy = false
                switch result {
                case .success(let found):
                    self.saves = found
                    if found.isEmpty {
                        self.setStatus(
                            "压缩包里没找到世界存档。"
                            + "请确认压缩的是存档文件夹本身，"
                            + "或包含 minecraftWorlds 的包。",
                            error: true)
                    } else if !keepStatus {
                        // 进来时状态汇总提醒
                        let encrypted = found.filter {
                            $0.encryptionState == .encrypted
                        }.count
                        let plain = found.filter {
                            $0.encryptionState == .plain
                        }.count
                        let mixed = found.filter {
                            $0.encryptionState == .mixed
                        }.count
                        var parts = ["找到 \(found.count) 个存档"]
                        if encrypted > 0 {
                            parts.append("网易加密 \(encrypted)")
                        }
                        if plain > 0 {
                            parts.append("明文 \(plain)")
                        }
                        if mixed > 0 {
                            parts.append("混合 \(mixed)")
                        }
                        self.setStatus(
                            parts.joined(separator: " · ")
                            + "。加密存档点选后自动解密只读识别，"
                            + "磁盘状态不改。")
                    }
                case .failure(let error):
                    self.setStatus(
                        "读取存档列表失败："
                            + error.localizedDescription,
                        error: true)
                }
            }
        }
    }

    func scan(_ save: WCMcSaveEntry) {
        guard let gen = beginOperation() else { return }
        selectedSaveID = save.id
        scanResult = nil
        generationPreview = nil
        generationPreviewError = nil
        generationPreviewOutputName = nil
        generationPreviewSyntax = nil
        doneCard = nil
        doneCardShareURLs = []
        doneCardShared = false
        // 切换存档：导入曲名重置不串名，识别到
        // 原曲名才预填（绝不拿存档名冒充）；
        // 同存档重扫保留手改。
        if songNameSaveID != save.id {
            songNameSaveID = save.id
            detectedTitle = nil
            songDisplayNameEdited = false
            songDisplayName = ""
            autoSongDisplayName = nil
        }
        if !outputNameEdited
            || outputName == autoOutputName {
            outputName = save.name
            autoOutputName = save.name
            outputNameEdited = false
        }
        setStatus("「\(save.name)」进来时是"
            + "\(save.encryptionState.label)。"
            + (save.encryptionState == .encrypted
               || save.encryptionState == .mixed
               ? "自动解密只读识别中…"
               : "只读识别 playsound 序列中…"))
        Task.detached(priority: .userInitiated) {
            let result = Result { try WCMcFolder.scan(save: save) }
            await MainActor.run { [weak self] in
                guard let self, gen == self.generation else { return }
                self.isBusy = false
                switch result {
                case .success(let scanned):
                    self.scanResult = scanned
                    // 导入曲名只认存档内识别原曲名；
                    // 手改过不覆盖，绝不拿存档名冒充。
                    self.detectedTitle = scanned.detectedTitle
                    // 输出名默认填对：识别到原曲名就用
                    // 它（未手改时），不再默认存档名；
                    // 没识别名才保留存档名兜底。
                    if let detected = scanned.detectedTitle?
                        .trimmingCharacters(
                            in: .whitespacesAndNewlines),
                       !detected.isEmpty,
                       !self.outputNameEdited
                        || self.outputName
                            == self.autoOutputName {
                        self.outputName = detected
                        self.autoOutputName = detected
                        self.outputNameEdited = false
                    }
                    if !self.songDisplayNameEdited {
                        // 只认存档识别名，不借工坊选曲名
                        let prefill = scanned.detectedTitle
                        self.songDisplayName = prefill ?? ""
                        self.autoSongDisplayName = prefill
                    }
                    // 生成预览真调用：界面音数/时长/
                    // 警告随即与实际生成同口径。
                    self.refreshGenerationPreview()
                    if scanned.playsoundCount == 0 {
                        self.setStatus(
                            "识别完成：\(scanned.commandBlockCount.formatted()) "
                            + "个命令方块里没有 playsound。",
                            error: true)
                    } else {
                        self.setStatus(
                            "识别完成：扫描 "
                            + "\(scanned.playsoundCount) 音 · "
                            + "\(scanned.sequenceCount) 段；"
                            + "实际生成音数/时长见下方生成"
                            + "预览（去重/排除后）。输出前"
                            + "可改名。")
                    }
                case .failure(let error):
                    self.setStatus(
                        "识别失败：\(error.localizedDescription)",
                        error: true)
                }
            }
        }
    }

    // MARK: 输出（改名后生成分享 / 状态统一）

    nonisolated private static func makeExportAndValidate(
        scanResult: WCMcScanResult, name: String,
        disp: String, syntax: WCCommandSyntax,
        custom: String?
    ) throws -> ([URL], String, Bool, String, Int, Int) {
        let (files, report) = try WCMcFolder
            .makeExportFilesWithReport(
                result: scanResult, outputName: name,
                displayName: disp, syntax: syntax,
                customCommandName: custom)
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "McFolderExports", isDirectory: true)
            .appendingPathComponent(
                UUID().uuidString, isDirectory: true)
        let urls: [URL] = try files.map { file in
            let dest: URL = dir.appendingPathComponent(
                file.fileName)
            try WCMcFolder.atomicWriteWithBackup(
                file.data, to: dest)
            return dest
        }
        // 生成后回读自检：真解包核对实际
        // 音数/桶/tick.json/清单/函数名
        // （validateGeneratedPack），不过
        // 不分享；旧版对压缩字节找子串 +
        // 找已不存在的 #play 开关，恒误报。
        let base = report.functionName
        var problems: [String] = []
        var actualSoundCount = 0
        if let packURL = urls.first(where: {
            $0.pathExtension == "mcpack"
        }) {
            let verdict = Self.validateGeneratedPack(
                packURL: packURL,
                expectedFunction: base,
                scannedSoundCount: scanResult
                    .playsoundCount,
                expectedSoundCount: report
                    .generatedNoteCount,
                syntax: syntax,
                expectedUUID: report.packUUID,
                expectedVersion: report.packVersion)
            // 核心自检核对落盘包（实际音数/
            // 桶/tick.json/注册/函数名）
            do {
                try WCMcFolder.validateFunctionPack(
                    data: try Data(
                        contentsOf: packURL),
                    expectedFunction: base,
                    expectedNotes: report
                        .generatedNoteCount,
                    expectedSyntax: syntax,
                    expectedUUID: report.packUUID,
                    expectedVersion: report.packVersion)
            } catch {
                problems.append(error
                    .localizedDescription)
            }
            problems += verdict.problems
            actualSoundCount = verdict
                .actualSoundCount
        } else {
            problems.append("没生成出行为包文件")
        }
        if let jsonURL = urls.first(where: {
            $0.pathExtension == "json"
        }), let data = try? Data(contentsOf: jsonURL),
           let object = try? JSONSerialization
               .jsonObject(with: data)
               as? [String: Any] {
            if (object["playsoundCount"] as? Int)
                != report.generatedNoteCount {
                problems.append("节拍表音符数与"
                    + "生成报告对不上")
            }
            if (object["name"] as? String) != base {
                problems.append("节拍表名与函数名 "
                    + "\(base) 对不上")
            }
        } else {
            problems.append("回读不到节拍表，"
                + "生成可能不完整")
        }
        let check: String
        if problems.isEmpty {
            var text = "自检通过：实际语法 "
                + "\(report.syntax.label) · 包内 "
                + "\(actualSoundCount) 音（扫描 "
                + "\(report.scannedNoteCount) 音，时长 "
                + "\(report.durationTicks) tick）· "
                + "行为包齐全 · 播放指令 "
                + "/function \(base)。"
            if !report.warnings.isEmpty {
                text += " " + report.warnings
                    .joined(separator: "；")
            }
            check = text
        } else {
            check = "自检没过，已取消分享："
                + problems.joined(separator: "；")
        }
        return (urls, check, problems.isEmpty, base,
                report.durationTicks,
                report.generatedNoteCount)
    }
    /// 生成到沙盒临时目录并分享。
    func generateAndShare() {
        guard let scanResult else { return }
        // 指令名校验在 beginOperation 前：旧版置
        // isBusy 后直接 return 不复位，存档区永久
        // 「处理中」全禁用只能杀 App（夜审P1）
        if let commandValidationError {
            setStatus(commandValidationError, error: true)
            return
        }
        guard let gen = beginOperation() else { return }
        let name = outputName
        let custom = customCommandName
        let disp = activityBarTitle(outputName: name)
        let syntax = currentSyntax
        Task.detached(priority: .userInitiated) {
            let result = Result {
                try Self.makeExportAndValidate(
                    scanResult: scanResult, name: name,
                    disp: disp, syntax: syntax,
                    custom: custom)
            }
            await MainActor.run { [weak self] in
                guard let self, gen == self.generation else {
                    if case .success(let triple) = result,
                       let first = triple.0.first {
                        try? FileManager.default.removeItem(
                            at: first.deletingLastPathComponent())
                    }
                    return
                }
                self.isBusy = false
                switch result {
                case .success(let triple):
                    self.setStatus("已生成行为包，"
                        + "把 .mcpack 导入游戏、在世界"
                        + "设置的行为包里启用，进世界后"
                        + "输入播放指令即可按节拍播放。"
                        + triple.1,
                        error: !triple.2)
                    // 自检不过不分享坏包，差异摆在状态行
                    if triple.2 {
                        self.doneCardOutputName = name
                        self.doneCardDisplayName = disp
                        self.doneCardSyntax = syntax
                        self.doneCardSaveID =
                            self.selectedSaveID
                        self.doneCardCustomCommand = custom
                        self.doneCardEncryptionState = nil
                        self.doneCardIsInject = false
                        self.doneCardShareURLs = triple.0
                        self.doneCardShared = false
                        self.doneCardRecordLabel =
                            "导出函数行为包（未注入存档）"
                        let packURL = triple.0.first {
                            $0.pathExtension == "mcpack"
                        }
                        self.doneCard = WCExportDoneCard(
                            headline: "函数行为包导出完成（未注入存档）",
                            sourceLabel: "存档「\(scanResult.saveName)」扫描的歌",
                            methodLabel: "导出函数行为包（未注入存档）",
                            inGameText: "把 .mcpack 导入游戏"
                                + "并在世界行为包里启用，进世界"
                                + "输入播放指令，活动栏显示"
                                + "「\(disp)」和进度，音乐在"
                                + "世界里播放。",
                            title: disp,
                            customCommandName:
                                WCMcFolder.sanitizedStem(
                                    ofBase: triple.3),
                            durationTicks: triple.4,
                            functionName: triple.3,
                            fileName: packURL?
                                .lastPathComponent
                                ?? "\(triple.3).mcpack",
                            fileTypeLabel: "行为包 .mcpack",
                            targetSaveName: nil,
                            growthBytes: nil,
                            byteCount: packURL.flatMap {
                                (try? $0.resourceValues(
                                    forKeys: [.fileSizeKey]))?
                                    .fileSize
                            },
                            noteCount: triple.5,
                            formLabel: "函数行为包 .mcpack",
                            locationText: "无塔坐标：行为包文件，进世界启用后用指令播放",
                            cryptoText: "")
                        self.presentShare(triple.0)
                    }
                case .failure(let error):
                    self.setStatus(
                        "生成失败：\(error.localizedDescription)",
                        error: true)
                }
            }
        }
    }

    /// 加密回去 / 解密统一（UI 已弹确认，含进来时状态
    /// 提醒）。成功后刷新列表徽标，并同步扫描结果状态，
    /// 不丢已识别的节拍表。
    func transformEncryption(to target: WCSaveEncryption) {
        guard let container = archiveRoot,
              let save = selectedSave else { return }
        guard let gen = beginOperation() else { return }
        setStatus(target == .encrypted
            ? "加密回存档中：先整份备份，再逐文件原子替换…"
            : "解密存档中：先整份备份，再逐文件原子替换…")
        Task.detached(priority: .userInitiated) {
            let result = Result {
                try WCMcFolder.transformSaveEncryption(
                    save: save, root: container, to: target)
            }
            await MainActor.run { [weak self] in
                guard let self, gen == self.generation else { return }
                self.isBusy = false
                switch result {
                case .success(let receipt):
                    let after = WCMcFolder
                        .detectEncryptionState(
                            saveURL: save.url)
                    let targetState: WCMcSaveEncryptionState =
                        target == .encrypted
                        ? .encrypted : .plain
                    self.setStatus(receipt.message
                        + (after == targetState
                           ? "魔数自检通过（现在\(after.label)）。"
                           : "自检差异：现在\(after.label)，"
                             + "目标\(targetState.label)。"),
                        error: after != targetState)
                    if var scanned = self.scanResult {
                        scanned.encryptionState =
                            target == .encrypted
                            ? .encrypted : .plain
                        // 旧的「进来时」提醒已过期，换成
                        // 现在状态实况，免得界面自相矛盾。
                        if !scanned.warnings.isEmpty {
                            scanned.warnings[0] =
                                scanned.encryptionState
                                    .currentNote
                        }
                        self.scanResult = scanned
                    }
                    self.refreshSaves(keepStatus: true)
                case .failure(let error):
                    self.setStatus(
                        error.localizedDescription, error: true)
                    self.refreshSaves(keepStatus: true)
                }
            }
        }
    }

    private func presentShare(_ urls: [URL]) {
        let scenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
        let scene = scenes.first {
            $0.activationState == .foregroundActive
        } ?? scenes.first
        var top = scene?.windows.first { $0.isKeyWindow }?
            .rootViewController
            ?? scene?.windows.first?.rootViewController
        while let presented = top?.presentedViewController {
            top = presented
        }
        guard let top else {
            setStatus("分享面板没能打开，请重试。", error: true)
            return
        }
        let activity = UIActivityViewController(
            activityItems: urls, applicationActivities: nil)
        activity.completionWithItemsHandler = {
            [weak self] _, completed, _, _ in
            DispatchQueue.main.async {
                guard let self else { return }
                if completed {
                    self.doneCardShared = true
                    let name = urls.first?
                        .lastPathComponent ?? "存档导出"
                    WCWorkshopSession.shared.markShared(
                        key: urls.map(\.path)
                            .joined(separator: "|"),
                        fileName: name,
                        kindLabel: self.doneCardRecordLabel)
                    self.setStatus(
                        "已分享/保存「\(name)」，"
                            + "导出记录已落。")
                } else if !self.doneCardShared {
                    self.setStatus(
                        "已生成但还没保存/分享：点完成卡"
                            + "「分享这个文件」再保存。")
                }
            }
        }
        if let popover = activity.popoverPresentationController {
            popover.sourceView = top.view
            popover.sourceRect = CGRect(
                x: top.view.bounds.midX,
                y: top.view.bounds.midY,
                width: 0, height: 0)
            popover.permittedArrowDirections = []
        }
        top.present(activity, animated: true)
    }

    // MARK: 注入回读对账 / 生成自检（与核心
    // validateFunctionPack 双核对）

    /// 一步注入后回读存档副本对账：双注册含
    /// 本包 UUID 且仅一份、函数文件齐全、桶内
    /// playsound 音数与生成包一致（且识别有音
    /// 时包内不能为 0）、清单 UUID 与注册一致。
    /// 任一不过抛人话错误，上层不报成功不分享。
    nonisolated static func verifyInjectedPack(
        saveCopy: URL, packDir: URL, base: String,
        manifestUUID: String, expectedVersion: [Int],
        expectedSoundCount: Int,
        scannedSoundCount: Int) throws {
        let fm = FileManager.default
        for regName in ["world_behavior_packs.json",
                        "netease_world_behavior_packs.json"] {
            let reg = saveCopy.appendingPathComponent(regName)
            guard let data = try? Data(contentsOf: reg),
                  let list = try? JSONSerialization
                    .jsonObject(with: data)
                    as? [[String: Any]]
            else {
                throw WCError("注入回读失败：注册文件 "
                    + "\(regName) 读不回来，已取消导出。")
            }
            let hits = list.filter {
                ($0["pack_id"] as? String) == manifestUUID
            }
            guard hits.count == 1 else {
                throw WCError("注入回读失败：\(regName) 里"
                    + "本包注册有 \(hits.count) 份"
                    + "（应为 1 份），已取消导出。")
            }
            let regVersion = (hits.first?["version"]
                as? [Any])?.compactMap {
                    ($0 as? NSNumber)?.intValue
                }
            guard regVersion == expectedVersion else {
                throw WCError("注入回读失败：\(regName) 里"
                    + "本包版本与 manifest 不一致，"
                    + "已取消导出。")
            }
        }
        // level.dat 必须在且命令开关全开
        let levelURL = saveCopy.appendingPathComponent(
            "level.dat")
        guard let levelData = try? Data(contentsOf: levelURL),
              WCInjector.levelDatCommandsEnabled(levelData)
        else {
            throw WCError("注入回读失败：level.dat 缺失"
                + "或命令开关未打开，已取消导出。")
        }
        let functions = packDir
            .appendingPathComponent("functions")
        for file in ["\(base).mcfunction",
                     "\(base)_tick.mcfunction",
                     "\(base)_stop.mcfunction",
                     "tick.json"] {
            guard fm.fileExists(atPath: functions
                    .appendingPathComponent(file).path)
            else {
                throw WCError("注入回读失败：包里缺 "
                    + "functions/\(file)，已取消导出。")
            }
        }
        var actual = 0
        var buckets = 0
        let names = (try? fm.contentsOfDirectory(
            atPath: functions.path)) ?? []
        for name in names
        where name.hasPrefix("\(base)_b")
            && name.hasSuffix(".mcfunction") {
            buckets += 1
            if let text = try? String(
                contentsOf: functions
                    .appendingPathComponent(name),
                encoding: .utf8) {
                actual += text
                    .components(separatedBy: "\n")
                    .filter { $0.contains("playsound ") }
                    .count
            }
        }
        guard actual == expectedSoundCount else {
            throw WCError("注入回读失败：包内音数 "
                + "\(actual) 与生成时 \(expectedSoundCount) "
                + "对不上，已取消导出。")
        }
        if scannedSoundCount > 0, actual == 0 {
            throw WCError("注入回读失败：识别到 "
                + "\(scannedSoundCount) 音，包里却一个音"
                + "都没有，已取消导出。")
        }
        if actual > 0, buckets == 0 {
            throw WCError("注入回读失败：调度桶文件"
                + "缺失，已取消导出。")
        }
        guard let manifestData = try? Data(contentsOf:
                packDir.appendingPathComponent(
                    "manifest.json")),
              let obj = try? JSONSerialization
                .jsonObject(with: manifestData)
                as? [String: Any],
              let header = obj["header"] as? [String: Any],
              (header["uuid"] as? String) == manifestUUID,
              (header["version"] as? [Any])?.compactMap({
                  ($0 as? NSNumber)?.intValue
              }) == expectedVersion
        else {
            throw WCError("注入回读失败：行为包清单 "
                + "UUID/版本与注册对不上，已取消导出。")
        }
    }

    /// 生成行为包自检：真解包核对，不再对压缩
    /// 字节做子串查找、不再找已不存在的 #play
    /// 开关（旧针恒报缺播放开关）。核对：函数
    /// 名与输出名口径一致且合法、清单 UUID/
    /// 引擎版本、启动/调度/停止/tick.json 齐全
    /// 且 tick.json 注册本包调度、桶文件齐全、
    /// 包内实际音数（识别有音时不能为 0，且
    /// 不超过识别总数——只播主序列只会更少）。
    /// 返回人话问题清单，空 = 通过；附实际音数。
    nonisolated static func validateGeneratedPack(
        packURL: URL, expectedFunction: String,
        scannedSoundCount: Int,
        expectedSoundCount: Int? = nil,
        syntax: WCCommandSyntax = .netease,
        expectedUUID: String? = nil,
        expectedVersion: [Int]? = nil)
        -> (problems: [String], actualSoundCount: Int) {
        let base = expectedFunction
        var problems: [String] = []
        let nameLegal = !base.isEmpty
            && base.unicodeScalars.allSatisfy {
                (97...122).contains($0.value)
                    || (48...57).contains($0.value)
                    || $0.value == 95 || $0.value == 45
            } && base.unicodeScalars.first.map {
                (97...122).contains($0.value)
            } == true
        if !nameLegal {
            problems.append("函数名 \(base) 不合法，"
                + "游戏会找不到这个函数")
        }
        if packURL.lastPathComponent != "\(base).mcpack" {
            problems.append("行为包文件名与函数名 "
                + "\(base) 对不上")
        }
        guard let reader = try? WCZipReader(url: packURL)
        else {
            return (problems + ["行为包打不开，"
                + "文件可能已损坏"], 0)
        }
        defer { reader.close() }
        let names = Set(reader.entries.map(\.name))
        for needed in ["manifest.json",
                       "functions/\(base).mcfunction",
                       "functions/\(base)_tick.mcfunction",
                       "functions/\(base)_sched.mcfunction",
                       "functions/\(base)_stop.mcfunction",
                       "functions/tick.json"]
        where !names.contains(needed) {
            problems.append("行为包缺 \(needed)")
        }
        func entryText(_ name: String) -> String? {
            guard let meta = reader.entries.first(
                    where: { $0.name == name }),
                  let data = try? reader.entryData(
                    meta, maxBytes: 64 * 1024 * 1024)
            else { return nil }
            return String(decoding: data, as: UTF8.self)
        }
        if let manifest = entryText("manifest.json"),
           let obj = try? JSONSerialization.jsonObject(
               with: Data(manifest.utf8))
               as? [String: Any],
           let header = obj["header"] as? [String: Any] {
            if (header["uuid"] as? String)?
                .isEmpty != false {
                problems.append("行为包清单缺 UUID，"
                    + "游戏认不出这个包")
            }
            if let expectedUUID,
               (header["uuid"] as? String) != expectedUUID {
                problems.append("行为包清单 UUID 与生成"
                    + "报告不一致")
            }
            if let expectedVersion,
               (header["version"] as? [Any])?.compactMap({
                   ($0 as? NSNumber)?.intValue
               }) != expectedVersion {
                problems.append("行为包清单版本与生成"
                    + "报告不一致")
            }
            if !((header["description"] as? String) ?? "")
                .contains(syntax.label) {
                problems.append("行为包清单语法不是"
                    + syntax.label)
            }
            if header["min_engine_version"] == nil {
                problems.append("行为包清单缺引擎版本，"
                    + "网易版可能拒绝加载")
            }
        } else if names.contains("manifest.json") {
            problems.append("行为包清单读不出来")
        }
        if let tick = entryText("functions/tick.json"),
           !tick.contains("\"\(base)_tick\"") {
            problems.append("tick.json 没注册本包的"
                + "调度函数，播起来不会出声")
        }
        if let start = entryText(
            "functions/\(base).mcfunction"),
           !start.contains("\(base)_stop") {
            problems.append("启动函数里没有停止入口")
        }
        var actual = 0
        var buckets = 0
        for name in names
        where name.hasPrefix("functions/\(base)_b")
            && name.hasSuffix(".mcfunction") {
            buckets += 1
            actual += (entryText(name) ?? "")
                .components(separatedBy: "\n")
                .filter { $0.contains("playsound ") }
                .count
        }
        if scannedSoundCount > 0, actual == 0 {
            problems.append("识别到 \(scannedSoundCount) "
                + "音，包里却一个音都没有")
        }
        if actual > scannedSoundCount,
           scannedSoundCount > 0 {
            problems.append("包内音数 \(actual) 比识别"
                + "总数 \(scannedSoundCount) 还多，"
                + "可能叠了重复序列")
        }
        if let expectedSoundCount,
           actual != expectedSoundCount {
            problems.append("包内音数 \(actual) 与生成"
                + "报告 \(expectedSoundCount) 对不上")
        }
        if actual > 0, buckets == 0 {
            problems.append("调度桶文件缺失，"
                + "音符排不上节拍")
        }
        return (problems, actual)
    }
}


// MARK: - 界面（导出步深色卡内，白字）

struct WCMcFolderSection: View {
    /// 输出名称焦点由工坊页持有下传：本区随
    /// 旋转换布局树重建，焦点状态放本区会丢。
    var outputFocus: FocusState<UI2WorkshopField?>.Binding
    /// 加密选择器同源：选择器默认跟随进来状态，
    /// 导出存档按选择器变换（旧版两套系统脱节：
    /// 明文选加密导出仍明文、选解密像重复解）。
    @ObservedObject var session: WCWorkshopSession
    @ObservedObject private var store = WCMcFolderStore.shared
    @Environment(\.accessibilityReduceMotion)
    private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    /// 工坊卡内字色同 WorkshopUI：浅卡深字/深卡白字。
    private var onCard: Color {
        colorScheme == .light ? DesignTokens.ink : .white
    }
    private func onCard(_ alpha: Double) -> Color {
        // AA 地板同 WorkshopUI：双模式小字 alpha≥0.72
        // （深卡压内层底时 0.65 亦可能 <4.5:1）
        onCard.opacity(max(alpha, 0.72))
    }
    private func onCardFill(_ alpha: Double) -> Color {
        // AA 上限同 WorkshopUI：深卡白透封顶 0.22，
        // 防灰底白字（0.64 时仅 2.0:1）
        let capped = min(alpha, 0.22)
        return colorScheme == .light
            ? DesignTokens.ink.opacity(capped * 0.55)
            : DesignTokens.suiteGlassTint.opacity(capped)
    }
    /// 确认合并为单个 confirmationDialog+枚举：
    /// 同一视图挂多个呈现修饰符会互相吞，
    /// 只留一个呈现入口。
    private enum Confirm: Identifiable {
        case encrypt, decrypt, inject
        var id: Self { self }
        var title: String {
            switch self {
            case .encrypt: return "加密回存档？"
            case .decrypt: return "解密存档？"
            case .inject: return "确认注入？"
            }
        }
        var actionTitle: String {
            switch self {
            case .encrypt: return "备份后加密回去"
            case .decrypt: return "备份后解密"
            case .inject: return "确认注入"
            }
        }
    }
    @State private var confirm: Confirm?
    @State private var copiedPlayCommand = false
        @State private var copyToken = UUID()

    private var popAnimation: Animation? {
        UI2Motion.resolve(reduceMotion: reduceMotion,
                          UI2Motion.popCurve)
    }

    private var headerRow: some View {
        HStack(spacing: 8) {
            Text("选存档识别 → 曲名指令已填好可改 → "
                 + "点主按钮生成 → 完成卡在下方")
                .scaledFont(size: 13, weight: .semibold, relativeTo: .subheadline)
                .foregroundStyle(onCard)
                .multilineTextAlignment(.leading)
            Spacer(minLength: 0)
            if store.isBusy {
                AdaptiveProgressView().tint(onCard)
            }
        }
    }

    private var pickArchiveButton: some View {
            Button {
                store.pickArchive()
            } label: {
                Label("选存档压缩包进来识别（.zip / .mcworld）",
                      systemImage: "archivebox")
                    .scaledFont(size: 14, weight: .bold, relativeTo: .body)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .foregroundStyle(DesignTokens.primaryInk)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 11)
                    .liquidGlassButton(in: Capsule(), tint: DesignTokens.primaryFill)
                    .contentShape(Capsule())
            }
            .buttonStyle(PressScaleButtonStyle())
            .expandedTouchTarget(vertical: 3)
            .disabled(store.isBusy)
            .opacity(store.isBusy ? 0.45 : 1)
    }

    @ViewBuilder
    private var archiveSourceSection: some View {
            if let archiveName = store.archiveName {
                HStack(spacing: 8) {
                    Text("当前来源：压缩包「\(archiveName)」"
                        + "（临时解压的副本，原包不动）")
                        .scaledFont(size: 12, relativeTo: .footnote)
                        .foregroundStyle(onCard(0.8))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    actionButton("刷新存档",
                                 icon: "arrow.clockwise") {
                        store.refreshSaves()
                    }
                }
                saveList
            } else {
                Text("把存档文件夹压缩成 zip，或直接用 "
                    + ".mcworld 文件，点上面选进来识别即可。"
                    + "网易版存档文件夹在「文件」里看不到，"
                    + "选文件时找不到存档目录是正常的。")
                    .scaledFont(size: 12, relativeTo: .footnote)
                    .foregroundStyle(onCard(0.7))
            }
    }

    private var bodyStage1: some View {
        VStack(alignment: .leading, spacing: DesignTokens.gap) {
            headerRow
            // 压缩包导入是唯一入口：网易 MC 文件夹
            // 不暴露给「文件」，选不到存档目录。
            pickArchiveButton
            archiveSourceSection

            if let result = store.scanResult {
                scanSummary(result)
                    .transition(.gradientBlurPop)
            }

            // 输出名/生成/播放指令在导入识别之后：
            // 顺序与四步一致，生成按钮常显（未识别
            // 时置灰并写明原因，不藏按钮）。
            outputNameAndCommand

        }
        .onChange(of: store.scanResult?.encryptionState) {
            _, state in
            // 选择器默认跟随进来状态，手动改过不覆盖
            if state == .encrypted {
                session.applyProbedSaveEncryption(.encrypted)
            } else if state == .plain {
                session.applyProbedSaveEncryption(.decrypted)
            }
        }
        .animation(popAnimation,
                   value: store.scanResult == nil)
        .sensoryFeedback(.success, trigger: copyToken)
        .onAppear {
            // 语法三档解析后下传，预览/生成/注入
            // /自检全链同值（自动档函数包建议网易）。
            store.setSyntax(session.commandStyle
                .resolve(suggested: .netease))
        }
        .onChange(of: session.commandStyle) { _, style in
            store.setSyntax(style.resolve(suggested: .netease))
        }
        .onChange(of: store.outputName) { _, _ in
            store.refreshGenerationPreview()
        }
    }

    var body: some View {
        bodyStage1
        .confirmationDialog(
            Text(confirm?.title ?? ""),
            isPresented: Binding(
                get: { confirm != nil },
                set: { if !$0 { confirm = nil } }),
            titleVisibility: .visible,
            presenting: confirm
        ) { confirm in
            Button(confirm.actionTitle) {
                switch confirm {
                case .encrypt:
                    store.transformEncryption(to: .encrypted)
                case .decrypt:
                    store.transformEncryption(to: .decrypted)
                case .inject:
                    store.injectAndExport()
                }
            }
            Button("取消", role: .cancel) {}
        } message: { confirm in
            Text(confirmMessage(confirm))
        }
    }

    private func confirmMessage(_ confirm: Confirm) -> String {
        let state = store.scanResult?.encryptionState.label
            ?? "未知"
        switch confirm {
        case .inject:
            var parts: [String] = []
            if let existing = store.scanResult?
                .existingFunctionNames,
               !existing.isEmpty {
                parts.append(
                    "重复注入：存档里已有工坊旧包，"
                    + "注入将替换旧包。")
            }
            let saveName = store.scanResult?.saveName
                ?? store.archiveName ?? "存档"
            let title = store.activityBarTitle(
                outputName: store.outputName)
            let cmd = store.customCommandName
                ?? mcWorkshopFunctionName(
                    outputName: store.outputName)
            parts.append("存档「\(saveName)」")
            parts.append("《\(title)》 /function \(cmd)")
            parts.append("生成存档副本，原存档不动。")
            return parts.joined(separator: "\n")
        case .encrypt:
            return "存档现在是\(state)。"
                + "将把解压副本的 db 数据库文件统一加密为"
                + "网易格式，改前整份备份、逐文件原子替换"
                + "并校验，失败自动回滚。LOCK/.log/level.dat "
                + "不动，日志非空只提醒不拦截。"
                + "导出压缩包将保持加密。"
        case .decrypt:
            return "存档现在是\(state)。"
                + "将把解压副本的 db 数据库文件统一解密为"
                + "明文，改前整份备份、逐文件原子替换并校验，"
                + "失败自动回滚。解密后网易版可能打不开，"
                + "国际版可直接打开。导出压缩包将保持明文。"
        }
    }

    @ViewBuilder
    private var saveList: some View {
        if store.saves.isEmpty, !store.isBusy {
            Text("没找到存档。确认压缩的是存档文件夹本身，"
                + "或包含 minecraftWorlds 的包。")
                .scaledFont(size: 12, relativeTo: .footnote)
                .foregroundStyle(onCard(0.7))
        }
        ForEach(store.saves) { save in
            Button {
                store.scan(save)
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: save.encryptionState.icon)
                        .foregroundStyle(onCard)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(save.name)
                            .scaledFont(size: 14, weight: .semibold, relativeTo: .body)
                            .foregroundStyle(onCard)
                            .lineLimit(1)
                        Text(save.hasDb
                             ? "当前：\(save.encryptionState.label)"
                                + " · 点按自动解密只读识别"
                             : "缺少数据库，无法识别")
                            .scaledFont(size: 11, relativeTo: .caption)
                            .foregroundStyle(onCard(0.65))
                            .lineLimit(1)
                    }
                    Spacer()
                    if store.selectedSaveID == save.id {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(onCard)
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(onCardFill(0.12),
                            in: RoundedRectangle(
                                cornerRadius: 16,
                                style: .continuous))
                .contentShape(RoundedRectangle(
                    cornerRadius: 16, style: .continuous))
            }
            .buttonStyle(PressScaleButtonStyle())
            .disabled(store.isBusy || !save.hasDb)
            .opacity(save.hasDb ? 1 : 0.45)
        }
    }

    private func copyPlayCommand(_ command: String) {
        UIPasteboard.general.string = command
        copyToken = UUID()
        let token = copyToken
        withAnimation(popAnimation) {
            copiedPlayCommand = true
        }
        Task { @MainActor in
            try? await Task.sleep(
                for: .seconds(2))
            guard token == copyToken else { return }
            withAnimation(popAnimation) {
                copiedPlayCommand = false
            }
        }
    }

    /// 当前来源字段与主按钮，顺序固定：
    /// 曲名（自动填好可改）→ 自定义指令名
    /// （输出名称，改了指令预览立刻变）→
    /// 指令预览 → 主按钮。预览报告与当前字段
    /// 对不上时只显示新净化名+更新中，旧函数名
    /// （如 m_1）绝不继续冒充当前指令。
    private var outputNameAndCommand: some View {
        let sanitized = mcWorkshopFunctionName(
            outputName: store.outputName)
        let previewCurrent = store.generationPreviewIsCurrent
        let base = previewCurrent
            ? (store.generationPreview?.functionName
                ?? sanitized)
            : sanitized
        let playCommand = "/function \(base)"
        // 0 音不生成空函数包（安卓 sourceReady
        // 同口径要求 playsoundCount>0，夜审P3）
        let commandHint: String
        if let validationError = store.commandValidationError {
            commandHint = validationError
        } else if store.outputName.trimmingCharacters(
            in: .whitespacesAndNewlines).isEmpty {
            commandHint = "已清空：生成时用默认函数名"
                + "（带哈希），不回填输入框。"
        } else if store.customCommandName != nil {
            commandHint = "将原样生成 /function \(store.outputName)，文件名 \(store.outputName).mcpack。"
        } else if previewCurrent {
            commandHint = "将生成 \(base).mcpack，函数名带内容哈希防同名双跑。"
        } else {
            commandHint = "指令预览更新中：将生成 \(sanitized) 加内容哈希后缀，实际函数名以完成卡为准。"
        }
        let ready = store.scanResult != nil && !store.isBusy
            && (store.scanResult?.playsoundCount ?? 0) > 0
            && store.commandValidationError == nil
        return VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 5) {
                Text("曲名（活动栏显示，已自动填好可改）")
                    .scaledFont(size: 11, weight: .bold, relativeTo: .caption)
                    .foregroundStyle(onCard(0.8))
                TextField("填写存档曲名（活动栏显示）",
                          text: Binding(
                    get: { store.songDisplayName },
                    set: {
                        store.songDisplayName = $0
                        store.markSongDisplayNameEdited()
                    }),
                          prompt: Text("填写存档曲名（活动栏显示）")
                              .foregroundStyle(onCard(0.75)))
                    .scaledFont(size: 14, relativeTo: .body)
                    .foregroundStyle(onCard)
                    .autocorrectionDisabled()
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(onCardFill(0.14),
                                in: RoundedRectangle(
                                    cornerRadius: 12,
                                    style: .continuous))
                Text("活动栏将显示「\(store.activityBarTitle(outputName: store.outputName))」"
                     + (store.songDisplayName
                        .trimmingCharacters(
                            in: .whitespacesAndNewlines)
                        .isEmpty
                        ? "（还没识别到原曲名，填上才显示对的名字）"
                        : "，改曲名立刻生效"))
                    .scaledFont(size: 11, relativeTo: .caption)
                    .foregroundStyle(onCard(0.65))
                    .multilineTextAlignment(.leading)
            }
            VStack(alignment: .leading, spacing: 5) {
                Text("自定义指令名（输出名称，文件名与函数名随改）")
                    .scaledFont(size: 11, weight: .bold, relativeTo: .caption)
                    .foregroundStyle(onCard(0.8))
                TextField("输出名称", text: Binding(
                    get: { store.outputName },
                    set: {
                        store.outputName = $0
                        store.markOutputNameEdited()
                    }),
                          prompt: Text("输出名称")
                              .foregroundStyle(onCard(0.75)))
                    .scaledFont(size: 14, relativeTo: .body)
                    .foregroundStyle(onCard)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(onCardFill(0.14),
                                in: RoundedRectangle(
                                    cornerRadius: 12,
                                    style: .continuous))
                    .autocorrectionDisabled()
                    .focused(outputFocus, equals: .outputName)
                    .submitLabel(.done)
                    .onSubmit {
                        outputFocus.wrappedValue = nil
                    }
                Text(commandHint)
                    .scaledFont(size: 11, relativeTo: .caption)
                    .foregroundStyle(onCard(0.65))
                    .multilineTextAlignment(.leading)
            }
            VStack(alignment: .leading, spacing: 6) {
                if store.duplicateCommandError == nil,
                   let existing = store.scanResult?
                    .existingFunctionNames,
                   existing.contains(where: {
                       WCMcFolder.isFunctionFamilyStem(
                           $0, sanitized: sanitized)
                   }) {
                    Text("存档里已有同名/旧版函数，注入时"
                        + "会自动移除旧包防双跑；只生成"
                        + "行为包手动导入时请先停用旧包。")
                        .scaledFont(size: 11, weight: .bold, relativeTo: .caption)
                        .foregroundStyle(DesignTokens.themed(hex: colorScheme == .dark ? 0xFF9500 : 0x9A3412))
                }
                Text(previewCurrent
                     ? "播放指令（改上面自定义指令名立刻变）"
                     : "播放指令预览（更新中，实际以完成卡为准）")
                    .scaledFont(size: 11, weight: .bold, relativeTo: .caption)
                    .foregroundStyle(onCard(0.8))
                HStack(spacing: 8) {
                    Text(playCommand)
                        .scaledFont(size: 13, weight: .semibold, design: .monospaced, relativeTo: .subheadline)
                        .foregroundStyle(onCard)
                        .textSelection(.enabled)
                        .lineLimit(2)
                    Spacer(minLength: 0)
                    if previewCurrent {
                        copyCommandButton(playCommand)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(onCardFill(0.14),
                            in: RoundedRectangle(
                                cornerRadius: 12,
                                style: .continuous))
                .onChange(of: store.outputName) { _, _ in
                    copiedPlayCommand = false
                }
                if copiedPlayCommand {
                    Text("已复制，进游戏粘贴输入即可播放。")
                        .scaledFont(size: 11, weight: .semibold, relativeTo: .caption)
                        .foregroundStyle(onCard)
                }
            }
            HStack(spacing: 10) {
                Button {
                    confirm = .inject
                } label: {
                    Text(store.scanResult == nil
                         ? "先选存档识别" : "注入回存档副本")
                        .scaledFont(size: 15, weight: .bold, relativeTo: .body)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .foregroundStyle(DesignTokens.primaryInk)
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: 54)
                        .liquidGlassButton(in: RoundedRectangle(cornerRadius: DesignTokens.smallCardRadius, style: .continuous), tint: DesignTokens.primaryFill)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressScaleButtonStyle())
                .disabled(!ready)
                .opacity(ready ? 1 : 0.45)
                Button {
                    store.generateAndShare()
                } label: {
                    Text("导出行为包")
                        .scaledFont(size: 15, weight: .bold, relativeTo: .body)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .foregroundStyle(onCard)
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: 54)
                        .background(onCardFill(0.16),
                                    in: RoundedRectangle(
                                        cornerRadius: DesignTokens.smallCardRadius,
                                        style: .continuous))
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressScaleButtonStyle())
                .disabled(!ready)
                .opacity(ready ? 1 : 0.45)
            }
            Text("点「注入回存档副本」把存档里扫到的歌"
                + "写进副本并导出，原存档不动。"
                + "点「导出行为包」不注入存档，直接"
                + "生成 .mcpack。播放按 tick 间隔调度。")
                .scaledFont(size: 11, relativeTo: .caption)
                .foregroundStyle(onCard(0.65))
                .multilineTextAlignment(.leading)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(onCardFill(0.08),
                    in: RoundedRectangle(
                        cornerRadius: 16, style: .continuous))
    }


    private func copyCommandButton(_ playCommand: String) -> some View {
        Button {
            copyPlayCommand(playCommand)
        } label: {
            Label(copiedPlayCommand
                    ? "已复制" : "一键复制命令",
                  systemImage: copiedPlayCommand
                    ? "checkmark" : "doc.on.doc")
                .scaledFont(size: 12, weight: .bold, relativeTo: .footnote)
                .lineLimit(1)
                .foregroundStyle(DesignTokens.primaryInk)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .liquidGlassButton(in: Capsule(), tint: DesignTokens.primaryFill)
                .contentShape(Capsule())
        }
        .buttonStyle(PressScaleButtonStyle())
        // 视觉约 33 高，扩 6 到 45（旧扩 5 只有约 43）
        .expandedTouchTarget(vertical: 6)
        .scaleEffect(copiedPlayCommand ? 1.05 : 1)
        .animation(popAnimation, value: copiedPlayCommand)
        .accessibilityLabel("一键复制播放指令")
    }

    /// 扫描明细行预先拼成单个字符串：长 Text
    /// 拼接表达式会让编译器类型检查超时
    /// （27.8.5 iOS 构建 #170 真机翻车）。
    private func scanDetailLine(
        _ preview: WCMcGenerationReport,
        _ result: WCMcScanResult
    ) -> String {
        let parts: [String] = [
            "扫描 \(preview.scannedNoteCount.formatted()) 音",
            "\(result.sequenceCount) 段（并入 \(preview.includedSequenceCount) 段）",
            "去重 \(preview.deduplicatedSequenceCount) 段（近重复 \(preview.nearDuplicateSequenceCount)）",
            "排除主簇外 \(preview.excludedSequenceCount) 段/\(preview.excludedNoteCount) 音",
            "非声音丢弃 \(preview.nonSoundDroppedCount)",
            "音量归零丢弃 \(preview.droppedZeroVolumeCount)",
            "命令方块 \(result.commandBlockCount.formatted()) 个",
        ]
        return parts.joined(separator: " · ")
    }

    private func scanSummary(
        _ result: WCMcScanResult
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            // 头条数字以生成预览为准（与实际生成
            // 一致）；预览未就绪才显示扫描口径并
            // 明说，绝不拿扫描数冒充生成数。
            if store.generationPreviewIsCurrent,
               let preview = store.generationPreview {
                Text("来源：存档「\(result.saveName)」扫描的歌"
                    + " · 将生成 "
                    + "\(preview.generatedNoteCount.formatted()) 音 · "
                    + "时长 \(preview.durationTicks.formatted()) tick"
                    + "（\(WCMcFolder.mmss(preview.durationTicks))）· "
                    + "\(preview.syntax.label)")
                    .scaledFont(size: 13, weight: .semibold, relativeTo: .subheadline)
                    .foregroundStyle(onCard)
                Text(scanDetailLine(preview, result))
                    .scaledFont(size: 11, relativeTo: .caption)
                    .foregroundStyle(onCard(0.7))
                ForEach(preview.warnings, id: \.self) { warning in
                    Text(warning)
                        .scaledFont(size: 11, weight: .semibold, relativeTo: .caption)
                        .foregroundStyle(DesignTokens.themed(hex: colorScheme == .dark ? 0xFF9500 : 0x9A3412))
                }
            } else if let previewError =
                        store.generationPreviewError {
                Text("扫描 \(result.playsoundCount.formatted()) 音 · "
                    + "\(result.sequenceCount) 段 · 生成预览"
                    + "失败：\(previewError)")
                    .scaledFont(size: 13, weight: .semibold, relativeTo: .subheadline)
                    .foregroundStyle(
                        DesignTokens.danger)
            } else {
                Text("扫描 \(result.playsoundCount.formatted()) 音 · "
                    + "\(result.sequenceCount) 段 · "
                    + "生成预览计算中…（实际生成音数/"
                    + "时长以预览为准）· 命令方块 "
                    + "\(result.commandBlockCount.formatted()) 个")
                    .scaledFont(size: 13, weight: .semibold, relativeTo: .subheadline)
                    .foregroundStyle(onCard)
            }
            // 当前状态实况明示 + 加密回去/解密入口
            let canEncrypt = result.encryptionState == .plain
                || result.encryptionState == .mixed
            let canDecrypt = result.encryptionState == .encrypted
                || result.encryptionState == .mixed
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    Image(systemName: result.encryptionState.icon)
                        .foregroundStyle(onCard)
                    Text("当前：\(result.encryptionState.label)")
                        .scaledFont(size: 12, weight: .bold,
                                    relativeTo: .footnote)
                        .foregroundStyle(onCard)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if canEncrypt {
                        actionButton("加密回去", icon: "lock.fill") {
                            confirm = .encrypt
                        }
                    }
                    if canDecrypt {
                        actionButton("解密存档", icon: "lock.open") {
                            confirm = .decrypt
                        }
                    }
                }
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Image(systemName: result.encryptionState.icon)
                            .foregroundStyle(onCard)
                        Text("当前：\(result.encryptionState.label)")
                            .scaledFont(size: 12, weight: .bold,
                                    relativeTo: .footnote)
                            .foregroundStyle(onCard)
                    }
                    if canEncrypt || canDecrypt {
                        HStack(spacing: 8) {
                            if canEncrypt {
                                actionButton("加密回去", icon: "lock.fill") {
                                    confirm = .encrypt
                                }
                            }
                            if canDecrypt {
                                actionButton("解密存档", icon: "lock.open") {
                                    confirm = .decrypt
                                }
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(onCardFill(0.10),
                        in: RoundedRectangle(
                            cornerRadius: 12,
                            style: .continuous))
            if result.playsoundCount == 0 {
                Text("没识别到 playsound 音乐：仍可改名、"
                     + "复制指令与生成（函数为空），"
                     + "确认选的是带音乐的存档。")
                    .scaledFont(size: 12, weight: .semibold, relativeTo: .footnote)
                    .foregroundStyle(
                        DesignTokens.danger)
                    .multilineTextAlignment(.leading)
            }
            ForEach(result.warnings, id: \.self) { warning in
                Text(warning)
                    .scaledFont(size: 11, relativeTo: .caption)
                    .foregroundStyle(onCard(0.65))
                    .multilineTextAlignment(.leading)
            }
            HStack(spacing: 8) {
                actionButton(
                    "按\(session.saveEncryption.label)导出存档副本（不注入）",
                    icon: "archivebox") {
                    store.exportArchive(
                        target: session.saveEncryption)
                }
            }
            .disabled(store.isBusy)
        }
    }

    private func actionButton(
        _ title: String, icon: String,
        disabled: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .scaledFont(size: 12, weight: .semibold, relativeTo: .footnote)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .foregroundStyle(onCard)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(onCardFill(0.14),
                            in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(PressScaleButtonStyle())
        // 视觉约 31 高，扩 7 到 45（旧扩 6 只有约 43）
        .expandedTouchTarget(vertical: 7)
        .disabled(store.isBusy || disabled)
        .opacity(disabled ? 0.45 : 1)
    }
}
