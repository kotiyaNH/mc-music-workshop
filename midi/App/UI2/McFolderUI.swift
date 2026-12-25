import SwiftUI
import UIKit
import UniformTypeIdentifiers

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
    /// 活动栏显示的曲名（可重命名，空用存档名）
    @Published var songDisplayName = ""
    private var autoOutputName: String?
    private var outputNameEdited = false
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
                    self.exportSelfCheck = nil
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
        let base = WCMcFolder.sanitizeOutputName(
            outputName, fallback: save.name)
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
        let disp = songDisplayName.isEmpty
            ? nil : songDisplayName
        let ext = (archiveName?.lowercased()
            .hasSuffix(".mcworld") == true) ? "mcworld" : "zip"
        Task.detached(priority: .userInitiated) {
            let result = Result { () -> (URL, String) in
                let base = WCMcFolder.sanitizeOutputName(
                    name, fallback: save.name)
                let files = try WCMcFolder.makeExportFiles(
                    result: scanResult, outputName: name,
                    displayName: disp)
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
                try? fm.removeItem(at: packDir)
                var manifestUUID = ""
                for entry in reader.entries
                where !entry.name.hasSuffix("/") {
                    let data = try reader.entryData(
                        entry, maxBytes: 64 * 1024 * 1024)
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
                guard !manifestUUID.isEmpty else {
                    throw WCError("行为包清单缺 UUID")
                }
                // 只写一份注册：双写网易会双开包，
                // tick 跑两遍时钟翻倍。已有网易文件
                // 写网易，否则写标准名。
                // 双写注册：网易认哪个文件未定，
                // 单写实测函数找不到，恢复双写。
                let regNames =
                    ["world_behavior_packs.json",
                     "netease_world_behavior_packs.json"]
                for regName in regNames {
                    let reg = copy.appendingPathComponent(regName)
                    var list: [[String: Any]] = []
                    if let data = try? Data(contentsOf: reg),
                       let arr = try? JSONSerialization
                        .jsonObject(with: data)
                        as? [[String: Any]] {
                        list = arr
                    } else if fm.fileExists(atPath: reg.path),
                              regName.hasPrefix("world") {
                        throw WCError("注册文件损坏，已取消注入")
                    }
                    list.removeAll {
                        ($0["pack_id"] as? String)
                            == manifestUUID }
                    list.append(
                        ["pack_id": manifestUUID,
                         "version": [1, 0, 0]])
                    let out = try JSONSerialization.data(
                        withJSONObject: list,
                        options: [.prettyPrinted])
                    try out.write(to: reg)
                }
                var entry = save
                entry.url = copy
                let dest = work.appendingPathComponent(
                    "\(base)-注入函数.\(ext)")
                try WCArchiveImport.exportArchive(
                    save: entry, to: dest)
                let grownKB = pack.data.count / 1024
                return (dest, "\(base)|\(grownKB)")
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
                    self.setStatus("注入成功并已导出存档，"
                        + "文件增长约 \(kb) KB。进世界输入 "
                        + "/function \(fn) 开始播放，输入 "
                        + "/function \(fn)_stop 停止。")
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
        exportSelfCheck = nil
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
                    if scanned.playsoundCount == 0 {
                        self.setStatus(
                            "识别完成：\(scanned.commandBlockCount.formatted()) "
                            + "个命令方块里没有 playsound。",
                            error: true)
                    } else {
                        self.setStatus(
                            "识别完成：\(scanned.playsoundCount) 音 · "
                            + "\(scanned.sequenceCount) 段 · "
                            + "共 \(scanned.durationTicks) 步。"
                            + "输出前可改名。")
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
        let disp = songDisplayName.isEmpty
            ? nil : songDisplayName
        Task.detached(priority: .userInitiated) {
            let result = Result { () -> ([URL], String, Bool) in
                let files = try WCMcFolder.makeExportFiles(
                    result: scanResult, outputName: name,
                    displayName: disp)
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
                // 导出后回读自检：.mcfunction 命令数/
                // playsound 行数与识别对账，播放指令
                // 与文件名一致（重命名随改）。
                let base = WCMcFolder.sanitizeOutputName(
                    name, fallback: "playsound")
                var problems: [String] = []
                // 函数名合法性：游戏只认小写字母/
                // 数字/下划线/连字符，中文名必报
                // 「没有找到函数」，自检必须拦。
                let nameLegal = base.unicodeScalars
                    .allSatisfy {
                        (97...122).contains($0.value)
                            || (48...57).contains($0.value)
                            || $0.value == 95
                            || $0.value == 45
                    } && base.unicodeScalars.first.map {
                        (97...122).contains($0.value)
                    } == true
                if !nameLegal {
                    problems.append(
                        "函数名 \(base) 不合法，游戏找不到")
                }
                // 行为包必须在且非空：裸 .mcfunction
                // 游戏不加载，自检按包验不按裸文件验。
                if let packURL = urls.first(where: {
                    $0.lastPathComponent == "\(base).mcpack"
                }), let packData = try? Data(
                    contentsOf: packURL),
                   packData.count > 200 {
                    let packText = String(
                        decoding: packData, as: UTF8.self)
                    for needle in [
                        "manifest.json",
                        "functions/\(base).mcfunction",
                        "functions/\(base)_tick.mcfunction",
                        "functions/tick.json",
                    ] where !packText.contains(needle) {
                        problems.append(
                            "行为包缺 \(needle)")
                    }
                } else {
                    problems.append("回读不到 \(base).mcpack")
                }
                let functionURL = urls.first {
                    $0.lastPathComponent == "\(base).mcfunction"
                }
                if let functionURL,
                   let text = try? String(
                       contentsOf: functionURL,
                       encoding: .utf8) {
                    if !text.contains(
                        "scoreboard players set #play") {
                        problems.append("启动函数缺播放开关")
                    }
                } else {
                    problems.append("回读不到 \(base).mcfunction")
                }
                if let jsonURL = urls.first(where: {
                    $0.pathExtension == "json"
                }), let data = try? Data(contentsOf: jsonURL),
                   let object = try? JSONSerialization
                       .jsonObject(with: data)
                       as? [String: Any] {
                    if (object["playsoundCount"] as? Int)
                        != scanResult.playsoundCount {
                        problems.append("节拍表音符数不一致")
                    }
                    if (object["sequenceCount"] as? Int)
                        != scanResult.sequenceCount {
                        problems.append("节拍表序列数不一致")
                    }
                    if (object["name"] as? String) != base {
                        problems.append("节拍表名与文件名不一致")
                    }
                } else {
                    problems.append("回读不到节拍表 JSON")
                }
                let check = problems.isEmpty
                    ? "自检通过：\(scanResult.playsoundCount) 音 · "
                        + "\(scanResult.sequenceCount) 段 · "
                        + "行为包齐全 · 播放指令 "
                        + "/function \(base)。"
                    : "自检差异：" + problems.joined(
                        separator: "；")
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
            withAnimation(popAnimation) {
                guideAppeared = true
            }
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
            guideStep(3, "点「生成并分享」，拿到行为包 .mcpack")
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
        let base = WCMcFolder.sanitizeOutputName(
            store.outputName, fallback: "playsound")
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
                Text("曲名（活动栏显示，可重命名）")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.white.opacity(0.8))
                TextField("导入的音乐名字", text:
                    $store.songDisplayName)
                    .font(.system(size: 14))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(Color.white.opacity(0.14),
                                in: RoundedRectangle(
                                    cornerRadius: 12,
                                    style: .continuous))
                    .autocorrectionDisabled()
                Text("这一步只是生成行为包文件，还没注入存档；"
                    + "要注入用导出格式里的「选存档注入函数」。"
                    + "播放按 tick 间隔调度，不是全部同时响；"
                    + "脉冲触发的节拍靠推断，可能与原曲有出入。")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.65))
                Text("将生成 \(base).mcpack 行为包"
                    + "（含函数与调度）与节拍表。"
                    + "函数名只用小写字母/数字/"
                    + "下划线，中文名自动换安全名。")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.65))
                    .lineLimit(2)
            }
            VStack(alignment: .leading, spacing: 6) {
                if let existing = store.scanResult?
                    .existingFunctionNames,
                   existing.contains(base) {
                    Text("冲突：存档里已有同名函数 \(base)，"
                        + "生成会覆盖它。换个输出名称可避开。")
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

    private func scanSummary(
        _ result: WCMcScanResult
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("\(result.playsoundCount.formatted()) 音 · "
                + "\(result.sequenceCount) 段 · "
                + "共 \(result.durationTicks.formatted()) 步 · "
                + "命令方块 \(result.commandBlockCount.formatted()) 个")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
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
