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
    /// 默认填原曲名：工坊所选曲原名优先，其次
    /// 存档内识别曲名（核心暂未提供该字段）；
    /// 绝不拿存档名冒充，实在无原名留空提示填。
    @Published var songDisplayName = ""
    /// 工坊所选曲原名（WorkshopUI 下传，与
    /// 存档导入曲名同屏分两行显示，不混源）。
    @Published private(set) var workshopSongTitle: String?
    /// 存档内识别原曲名（活动栏默认名优先级
    /// 最高：识别名 > 工坊名；手改后手改优先）。
    @Published private(set) var detectedTitle: String?
    /// 生成预览报告（generationReport 真调用：
    /// 界面音数/时长/去重排除警告与实际生成
    /// 同一份 selectGeneration 口径）。
    @Published private(set) var generationPreview:
        WCMcGenerationReport?
    @Published private(set) var generationPreviewError: String?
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

    /// 用户编辑导入曲名时调用（自动预填不算）。
    func markSongDisplayNameEdited() {
        songDisplayNameEdited = true
    }

    /// 工坊选曲变化下传：未手改导入曲名且无
    /// 存档识别名时，自动预填才跟随工坊原名
    /// （优先级：识别名 > 工坊名）。
    func setWorkshopSongTitle(_ title: String?) {
        let cleaned = title?.trimmingCharacters(
            in: .whitespacesAndNewlines)
        let value = (cleaned?.isEmpty == false)
            ? cleaned : nil
        guard value != workshopSongTitle else { return }
        workshopSongTitle = value
        // 断借名（27.8.7）：存档扫描的音符与工坊
        // 选曲不是同一首，导入曲名绝不跟随工坊名
        // 预填——借名正是「选的和播的不是一个」
        // 的来源。工坊所选只作只读对照行。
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
            return
        }
        let name = outputName
        let syntax = currentSyntax
        Task.detached(priority: .userInitiated) {
            let result = Result {
                try WCMcFolder.generationReport(
                    result: scanResult, outputName: name,
                    syntax: syntax)
            }
            await MainActor.run { [weak self] in
                guard let self,
                      generation == self.previewGeneration
                else { return }
                switch result {
                case .success(let report):
                    self.generationPreview = report
                    self.generationPreviewError = nil
                case .failure(let error):
                    self.generationPreview = nil
                    self.generationPreviewError =
                        error.localizedDescription
                }
            }
        }
    }

    /// 活动栏实际曲名：手改名 > 存档识别名 >
    /// 工坊原名 > 函数名。绝不回落存档名冒充
    /// 原曲名，故此处永不传 nil 给核心。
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
    /// 函数导出后回读自检结果（UI 明示通过/差异）。
    @Published private(set) var exportSelfCheck: String?
    @Published private(set) var exportSelfCheckPassed = false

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

    private func setStatus(_ text: String?, error: Bool = false) {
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
        setStatus("正在打开文件选择器…选存档 .zip 或 "
            + ".mcworld 压缩包即可，加密/明文自动识别。"
            + ".mcpack/.mcaddon 是附加包不是存档，"
            + "选了会明示无法当存档导入。")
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
                        + "「导入存档压缩包」。")
                }
            case .failure(let error):
                if (error as NSError).code
                    == NSUserCancelledError {
                    self.setStatus("已取消导入压缩包。")
                } else {
                    self.setStatus("文件选择器没能打开："
                        + error.localizedDescription
                        + "。请再点一次导入。", error: true)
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
                    self.exportSelfCheck = nil
                    // 新压缩包：导入曲名重置不串名，
                    // 按工坊所选原名重新预填（无则空）
                    self.songNameSaveID = nil
                    self.songDisplayNameEdited = false
                    self.songDisplayName = ""
                    self.autoSongDisplayName = nil
                    let states = imported.saves.map {
                        "「\($0.name)」进来时\($0.encryptionState.label)"
                    }.joined(separator: "；")
                    self.setStatus("已导入压缩包：\(states)。"
                        + "默认保持原状态，点存档只读识别。")
                    if imported.saves.count == 1,
                       let only = imported.saves.first,
                       only.hasDb {
                        self.scan(only)
                    }
                case .failure(let error):
                    self.setStatus("导入压缩包失败："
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
        guard let gen = beginOperation() else { return }
        let name = outputName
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
                        displayName: disp, syntax: syntax)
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
                var staleUUIDs: Set<String> = [report.packUUID]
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
                return (dest, "\(base)|\(grownKB)|\(receipt)")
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
                    let receipt = parts.count > 2
                        ? parts.dropFirst(2)
                            .joined(separator: "|") : ""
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
        exportSelfCheck = nil
        // 切换存档：导入曲名重置不串名，按工坊
        // 所选原名预填（无原名留空提示填，绝不
        // 拿存档名冒充）；同存档重扫保留手改。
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
                    // 导入曲名预填优先级：存档内识别
                    // 原曲名 > 工坊所选原名 > 留空提示
                    // 填；手改过不覆盖，绝不拿存档名
                    // 冒充。识别名另存 detectedTitle，
                    // 活动栏以它为默认最高优先级。
                    self.detectedTitle = scanned.detectedTitle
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

    /// 生成到沙盒临时目录并分享。
    func generateAndShare() {
        guard let scanResult else { return }
        guard let gen = beginOperation() else { return }
        let name = outputName
        let disp = activityBarTitle(outputName: name)
        let syntax = currentSyntax
        Task.detached(priority: .userInitiated) {
            let result = Result { () -> ([URL], String, Bool) in
                let (files, report) = try WCMcFolder
                    .makeExportFilesWithReport(
                        result: scanResult, outputName: name,
                        displayName: disp, syntax: syntax)
                let dir = FileManager.default.temporaryDirectory
                    .appendingPathComponent(
                        "McFolderExports", isDirectory: true)
                    .appendingPathComponent(
                        UUID().uuidString, isDirectory: true)
                let urls = try files.map { file in
                    let dest = dir.appendingPathComponent(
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
                let check = problems.isEmpty
                    ? "自检通过：实际语法 "
                        + "\(report.syntax.label) · 包内 "
                        + "\(actualSoundCount) 音（扫描 "
                        + "\(report.scannedNoteCount) 音，时长 "
                        + "\(report.durationTicks) tick）· "
                        + "行为包齐全 · 播放指令 "
                        + "/function \(base)。"
                        + (report.warnings.isEmpty ? ""
                            : " " + report.warnings
                                .joined(separator: "；"))
                    : "自检没过，已取消分享："
                        + problems.joined(separator: "；")
                return (urls, check, problems.isEmpty)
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
                    self.exportSelfCheck = triple.1
                    self.exportSelfCheckPassed = triple.2
                    self.setStatus("已生成行为包，"
                        + "把 .mcpack 导入游戏、在世界"
                        + "设置的行为包里启用，进世界后"
                        + "输入播放指令即可按节拍播放。"
                        + triple.1,
                        error: !triple.2)
                    // 自检不过不分享坏包，差异摆在状态行
                    if triple.2 {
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
    /// 工坊所选曲原名（与存档导入曲名同屏
    /// 分行显示，默认预填导入曲名）。
    var workshopSongTitle: String? = nil
    @ObservedObject private var store = WCMcFolderStore.shared
    @Environment(\.accessibilityReduceMotion)
    private var reduceMotion
    /// 确认合并为单个 confirmationDialog+枚举：
    /// 同一视图挂多个呈现修饰符会互相吞，
    /// 只留一个呈现入口。
    private enum Confirm: Identifiable {
        case encrypt, decrypt
        var id: Self { self }
        var title: String {
            switch self {
            case .encrypt: return "加密回存档？"
            case .decrypt: return "解密存档？"
            }
        }
        var actionTitle: String {
            switch self {
            case .encrypt: return "备份后加密回去"
            case .decrypt: return "备份后解密"
            }
        }
    }
    @State private var confirm: Confirm?
    @State private var copiedPlayCommand = false
        @State private var copyToken = UUID()
    @State private var guideAppeared = false

    private var popAnimation: Animation? {
        UI2Motion.resolve(reduceMotion: reduceMotion,
                          UI2Motion.popCurve)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.gap) {
            Divider().overlay(Color.white.opacity(0.18))
            HStack(spacing: 8) {
                Image(systemName: "folder.badge.gearshape")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
                VStack(alignment: .leading, spacing: 1) {
                    Text("MC 存档")
                        .font(DesignTokens.headingFont(17))
                        .foregroundStyle(.white)
                    Text("播存档里扫到的歌，不是工坊选曲")
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.65))
                }
                Spacer()
                if store.isBusy {
                    ProgressView().tint(.white)
                }
            }

            beginnerGuide

            // 压缩包导入是唯一入口：网易 MC 文件夹
            // 不暴露给「文件」，选不到存档目录。
            Button {
                store.pickArchive()
            } label: {
                Label("导入存档压缩包（.zip / .mcworld）",
                      systemImage: "archivebox")
                    .font(.system(size: 14, weight: .bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .foregroundStyle(.black)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 11)
                    .background(Color.white, in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(PressScaleButtonStyle())
            .expandedTouchTarget(vertical: 3)
            .disabled(store.isBusy)
            .opacity(store.isBusy ? 0.45 : 1)
            if let archiveName = store.archiveName {
                HStack(spacing: 8) {
                    Text("当前来源：压缩包「\(archiveName)」"
                        + "（临时解压的副本，原包不动）")
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.8))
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
                    + ".mcworld 文件，点上面导入即可。"
                    + "网易版存档文件夹在「文件」里看不到，"
                    + "选文件时找不到存档目录是正常的。")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.7))
            }

            if let result = store.scanResult {
                scanSummary(result)
                    .transition(.gradientBlurPop)
            }

            // 输出名/生成/播放指令在导入识别之后：
            // 顺序与四步一致，生成按钮常显（未识别
            // 时置灰并写明原因，不藏按钮）。
            outputNameAndCommand

            if let status = store.status {
                Text(status)
                    .font(.system(size: 12))
                    .foregroundStyle(store.statusIsError
                        ? DesignTokens.themed(hex: 0xFF9D94)
                        : .white.opacity(0.8))
                    .multilineTextAlignment(.leading)
                    .transition(.opacity)
                    .id(status)
            }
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
        .animation(popAnimation, value: store.status)
        .sensoryFeedback(.success, trigger: copyToken)
        .onAppear {
            store.setWorkshopSongTitle(workshopSongTitle)
            // 语法三档解析后下传，预览/生成/注入
            // /自检全链同值（自动档函数包建议网易）。
            store.setSyntax(session.commandStyle
                .resolve(suggested: .netease))
            withAnimation(popAnimation) {
                guideAppeared = true
            }
        }
        .onChange(of: workshopSongTitle) { _, title in
            store.setWorkshopSongTitle(title)
        }
        .onChange(of: session.commandStyle) { _, style in
            store.setSyntax(style.resolve(suggested: .netease))
        }
        .onChange(of: store.outputName) { _, _ in
            store.refreshGenerationPreview()
        }
        .confirmationDialog(
            confirm?.title ?? "",
            item: $confirm,
            titleVisibility: .visible
        ) { confirm in
            Button(confirm.actionTitle) {
                switch confirm {
                case .encrypt:
                    store.transformEncryption(to: .encrypted)
                case .decrypt:
                    store.transformEncryption(to: .decrypted)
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
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.7))
        }
        ForEach(store.saves) { save in
            Button {
                store.scan(save)
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: save.encryptionState.icon)
                        .foregroundStyle(.white)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(save.name)
                            .font(.system(size: 14,
                                          weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Text(save.hasDb
                             ? "当前：\(save.encryptionState.label)"
                                + " · 点按自动解密只读识别"
                             : "缺少数据库，无法识别")
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(0.65))
                            .lineLimit(1)
                    }
                    Spacer()
                    if store.selectedSaveID == save.id {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.white)
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.white.opacity(0.12),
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

    /// 四步说清：导入 → 识别 → 生成 → 进游戏播放。
    private var beginnerGuide: some View {
        VStack(alignment: .leading, spacing: 5) {
            guideStep(1, "点下面「导入存档压缩包」，选带音乐的存档")
            guideStep(2, "点存档，等它识别出多少音")
            guideStep(3, "点「生成行为包文件（不注入存档）」，拿到 .mcpack")
            guideStep(4, "把行为包导入游戏并启用，进世界输入播放指令")
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.08),
                    in: RoundedRectangle(
                        cornerRadius: 16, style: .continuous))
    }

    private func guideStep(
        _ number: Int, _ text: String
    ) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("\(number)")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(.black)
                .frame(width: 18, height: 18)
                .background(Color.white, in: Circle())
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.85))
                .multilineTextAlignment(.leading)
        }
        .opacity(guideAppeared ? 1 : 0)
        .offset(y: guideAppeared ? 0 : 8)
        .animation(
            popAnimation?.delay(
                UI2Motion.staggerDelay(number - 1)),
            value: guideAppeared)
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

    /// 输出名 + 播放指令常显区：导入前按默认名
    /// 显示，改名后文件名/函数名/指令实时随改；
    /// 生成后自检结果同区显示。
    private var outputNameAndCommand: some View {
        // 实际函数名=净化名+内容哈希，以生成
        // 预览报告为准；预览未就绪先显示净化名
        // 并在文案里明说带哈希后缀。
        let sanitized = mcWorkshopFunctionName(
            outputName: store.outputName)
        let base = store.generationPreview?
            .functionName ?? sanitized
        let playCommand = "/function \(base)"
        return VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 5) {
                Text("输出名称（可重命名，文件名与函数名随改）")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.white.opacity(0.8))
                TextField("输出名称", text: Binding(
                    get: { store.outputName },
                    set: {
                        store.outputName = $0
                        store.markOutputNameEdited()
                    }))
                    .font(.system(size: 14))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(Color.white.opacity(0.14),
                                in: RoundedRectangle(
                                    cornerRadius: 12,
                                    style: .continuous))
                    .autocorrectionDisabled()
                    .focused(outputFocus, equals: .outputName)
                    .submitLabel(.done)
                    .onSubmit {
                        outputFocus.wrappedValue = nil
                    }
                // 曲名同屏两行分清来源：工坊所选
                // （只读展示）/ 存档导入（可重命名，
                // 活动栏显示这个）。默认已填原曲名，
                // 空着明说要填，不拿存档名冒充。
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Text("工坊所选：")
                            .font(.system(size: 11,
                                          weight: .bold))
                            .foregroundStyle(
                                .white.opacity(0.8))
                        Text(store.workshopSongTitle
                             ?? "还没选曲")
                            .font(.system(size: 13,
                                          weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                    }
                    HStack(spacing: 6) {
                        Text("存档导入：")
                            .font(.system(size: 11,
                                          weight: .bold))
                            .foregroundStyle(
                                .white.opacity(0.8))
                        TextField("填写导入曲名（活动栏显示）",
                                  text: Binding(
                            get: { store.songDisplayName },
                            set: {
                                store.songDisplayName = $0
                                store.markSongDisplayNameEdited()
                            }))
                            .font(.system(size: 14))
                            .foregroundStyle(.white)
                            .autocorrectionDisabled()
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(Color.white.opacity(0.14),
                                in: RoundedRectangle(
                                    cornerRadius: 12,
                                    style: .continuous))
                    if store.songDisplayName
                        .trimmingCharacters(
                            in: .whitespacesAndNewlines)
                        .isEmpty {
                        Text("还没填导入曲名：填上原曲名，"
                            + "活动栏才显示对的名字；"
                            + "不填则显示函数名。")
                            .font(.system(size: 11))
                            .foregroundStyle(
                                .white.opacity(0.65))
                    }
                }
                Text("这一步只是生成行为包文件，还没注入存档；"
                    + "要注入用导出格式里的「选存档注入函数」。"
                    + "播放按 tick 间隔调度，不是全部同时响；"
                    + "脉冲触发的节拍靠推断，可能与原曲有出入。")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.65))
                Text("将生成 \(base).mcpack 行为包"
                    + "（含函数与调度）与节拍表。"
                    + "函数名带内容哈希后缀防同名"
                    + "跨包双跑，中文名自动换安全名。")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.65))
                    .lineLimit(2)
            }
            VStack(alignment: .leading, spacing: 6) {
                if let existing = store.scanResult?
                    .existingFunctionNames,
                   existing.contains(where: {
                       WCMcFolder.isFunctionFamilyStem(
                           $0, sanitized: sanitized)
                   }) {
                    Text("存档里已有同名/旧版函数，注入时"
                        + "会自动移除旧包防双跑；只生成"
                        + "行为包手动导入时请先停用旧包。")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.orange)
                } else if store.scanResult != nil {
                    Text("已扫存档已有函数，无同名冲突。")
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.65))
                }
                Text("播放指令（改上面输出名称即可自定义）：先把 .mcpack 导入游戏"
                    + "并在世界行为包里启用，进世界后"
                    + "输入这条指令播放")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.white.opacity(0.8))
                    .multilineTextAlignment(.leading)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        Text(playCommand)
                            .font(.system(size: 13, weight: .semibold,
                                          design: .monospaced))
                            .foregroundStyle(.white)
                            .textSelection(.enabled)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity,
                                   alignment: .leading)
                        copyCommandButton(playCommand)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Text(playCommand)
                            .font(.system(size: 13, weight: .semibold,
                                          design: .monospaced))
                            .foregroundStyle(.white)
                            .autocorrectionDisabled()
                            .frame(maxWidth: .infinity,
                                   alignment: .leading)
                        copyCommandButton(playCommand)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(Color.white.opacity(0.14),
                            in: RoundedRectangle(
                                cornerRadius: 12,
                                style: .continuous))
                .onChange(of: store.outputName) { _, _ in
                    copiedPlayCommand = false
                }
                if copiedPlayCommand {
                    Text("已复制，进游戏粘贴输入即可播放。")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white)
                }
            }
            Button {
                store.generateAndShare()
            } label: {
                Label(store.scanResult == nil
                        ? "生成行为包文件（先导入存档识别）"
                        : "生成行为包文件（不注入存档）",
                      systemImage: "square.and.arrow.up")
                    .font(.system(size: 14, weight: .bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .foregroundStyle(.black)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
                    .background(Color.white, in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(PressScaleButtonStyle())
            .disabled(store.isBusy || store.scanResult == nil)
            .opacity(store.scanResult == nil ? 0.45 : 1)
            Button {
                store.injectAndExport()
            } label: {
                Label("注入存档里的歌并导出",
                      systemImage: "square.and.arrow.down")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.black)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 13)
                    .background(Color.white, in: Capsule())
            }
            .buttonStyle(PressScaleButtonStyle())
            .disabled(store.isBusy || store.scanResult == nil)
            .opacity(store.scanResult == nil ? 0.45 : 1)
            Text("一步完成：函数写进存档副本并打包导出，"
                + "原存档不动。")
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.65))
            if let check = store.exportSelfCheck {
                Text(check)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(store.exportSelfCheckPassed
                        ? .white
                        : DesignTokens.themed(hex: 0xFF9D94))
                    .multilineTextAlignment(.leading)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.08),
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
                .font(.system(size: 12, weight: .bold))
                .lineLimit(1)
                .foregroundStyle(.black)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(Color.white, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(PressScaleButtonStyle())
        .expandedTouchTarget(vertical: 5)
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
            if let preview = store.generationPreview {
                Text("来源：存档「\(result.saveName)」扫描"
                    + "（非工坊选曲）· 将生成 "
                    + "\(preview.generatedNoteCount.formatted()) 音 · "
                    + "时长 \(preview.durationTicks.formatted()) tick"
                    + "（\(WCMcFolder.mmss(preview.durationTicks))）· "
                    + "\(preview.syntax.label)")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                Text(scanDetailLine(preview, result))
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.7))
                ForEach(preview.warnings, id: \.self) { warning in
                    Text(warning)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.orange)
                }
            } else if let previewError =
                        store.generationPreviewError {
                Text("扫描 \(result.playsoundCount.formatted()) 音 · "
                    + "\(result.sequenceCount) 段 · 生成预览"
                    + "失败：\(previewError)")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(
                        DesignTokens.themed(hex: 0xFF9D94))
            } else {
                Text("扫描 \(result.playsoundCount.formatted()) 音 · "
                    + "\(result.sequenceCount) 段 · "
                    + "生成预览计算中…（实际生成音数/"
                    + "时长以预览为准）· 命令方块 "
                    + "\(result.commandBlockCount.formatted()) 个")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
            }
            // 当前状态实况明示 + 加密回去/解密入口
            let canEncrypt = result.encryptionState == .plain
                || result.encryptionState == .mixed
            let canDecrypt = result.encryptionState == .encrypted
                || result.encryptionState == .mixed
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    Image(systemName: result.encryptionState.icon)
                        .foregroundStyle(.white)
                    Text("当前：\(result.encryptionState.label)")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.white)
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
                            .foregroundStyle(.white)
                        Text("当前：\(result.encryptionState.label)")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(.white)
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
            .background(Color.white.opacity(0.10),
                        in: RoundedRectangle(
                            cornerRadius: 12,
                            style: .continuous))
            if result.playsoundCount == 0 {
                Text("没识别到 playsound 音乐：仍可改名、"
                     + "复制指令与生成（函数为空），"
                     + "确认选的是带音乐的存档。")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(
                        DesignTokens.themed(hex: 0xFF9D94))
                    .multilineTextAlignment(.leading)
            }
            ForEach(result.warnings, id: \.self) { warning in
                Text(warning)
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.65))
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
                .font(.system(size: 12, weight: .semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color.white.opacity(0.14),
                            in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(PressScaleButtonStyle())
        .expandedTouchTarget(vertical: 6)
        .disabled(store.isBusy || disabled)
        .opacity(disabled ? 0.45 : 1)
    }
}
