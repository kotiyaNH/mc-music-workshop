import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - MC 文件夹合法授权（工坊导出步内嵌）
//
// 只走系统文件夹授权 + security-scoped bookmark 持久化，
// 绝不使用沙盒漏洞。默认只读扫描；写回前改名+确认，
// 只写授权目录内新建导出子目录，备份/原子写/校验/
// 恢复全在 WCMcFolder，存档本体永不触碰。

@MainActor
final class WCMcFolderStore: ObservableObject {
    static let shared = WCMcFolderStore()

    @Published private(set) var rootURL: URL?
    @Published private(set) var saves: [WCMcSaveEntry] = []
    @Published private(set) var selectedSaveID: String?
    @Published private(set) var scanResult: WCMcScanResult?
    @Published private(set) var isBusy = false
    @Published private(set) var status: String?
    @Published private(set) var statusIsError = false
    @Published private(set) var canRestore = false
    /// 压缩包导入的解压容器（与文件夹授权二选一为
    /// 当前存档来源）。网易 MC 文件夹不暴露给「文件」
    /// 时靠这条路，状态跟随进来时原样。
    @Published private(set) var archiveRoot: URL?
    @Published private(set) var archiveName: String?
    /// 输出前改名：文件名与函数名随它走。
    @Published var outputName = "" {
        didSet { refreshRestoreState() }
    }

    private var isAccessing = false
    private var generation = 0
    private let bookmarkKey = "ui2McFolderBookmarkV1"

    private init() {
        restoreBookmark()
    }

    var selectedSave: WCMcSaveEntry? {
        saves.first { $0.id == selectedSaveID }
    }

    private func setStatus(_ text: String?, error: Bool = false) {
        status = text
        statusIsError = error
    }

    // MARK: 授权与 bookmark 持久化

    private func restoreBookmark() {
        guard let data = UserDefaults.standard
            .data(forKey: bookmarkKey) else { return }
        var stale = false
        do {
            let url = try URL(
                resolvingBookmarkData: data,
                options: [],
                relativeTo: nil,
                bookmarkDataIsStale: &stale)
            guard url.startAccessingSecurityScopedResource() else {
                throw WCError("授权已失效，请重新授权文件夹。")
            }
            isAccessing = true
            rootURL = url
            if stale { saveBookmark(for: url) }
            refreshSaves()
        } catch {
            UserDefaults.standard.removeObject(forKey: bookmarkKey)
            setStatus("上次授权已失效，请重新授权 MC 文件夹。",
                      error: true)
        }
    }

    private func saveBookmark(for url: URL) {
        do {
            let data = try url.bookmarkData(
                options: [],
                includingResourceValuesForKeys: nil,
                relativeTo: nil)
            UserDefaults.standard.set(data, forKey: bookmarkKey)
        } catch {
            setStatus("授权成功，但没能记住这个文件夹，"
                + "下次打开需要重新授权。", error: true)
        }
    }

    /// 文件夹选择器走 UIKit DocumentPicker 直接呈现
    /// （与导入 MIDI 同一条已验证链路，带重试+看门狗，
    /// 呈现失败明确报错不静默）。绝不走 SwiftUI sheet：
    /// 本区 VStack 同时挂 sheet+多个 confirmationDialog，
    /// 祖先工坊页又挂两个 sheet，SwiftUI 呈现修饰符
    /// 互相吞，表现为授权按钮点 100 次没反应（真机实证
    /// 两版）。UIKit present 不受 SwiftUI 呈现层影响。
    func authorize() {
        setStatus("正在打开文件夹选择器…"
            + "进入目标文件夹后点右上角「打开」授权。")
        DocumentPicker.shared.present(
            types: [.folder], allowsMultiple: false,
            asCopy: false
        ) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let urls):
                if let url = urls.first {
                    self.adopt(url)
                } else {
                    self.setStatus("已取消授权。进入 "
                        + "minecraftWorlds 后点右上角"
                        + "「打开」即可授权当前文件夹。")
                }
            case .failure(let error):
                if (error as NSError).code
                    == NSUserCancelledError {
                    self.setStatus("已取消授权。进入 "
                        + "minecraftWorlds 后点右上角"
                        + "「打开」即可授权当前文件夹。")
                } else {
                    self.setStatus(
                        "文件夹选择器没能打开："
                        + error.localizedDescription
                        + "。请再点一次授权。",
                        error: true)
                }
            }
        }
    }

    /// 导入存档压缩包（.zip/.mcworld/.mcpack）：
    /// 选择器类型用已声明的导入类型，文件不会灰掉
    /// 点不了；解压/定位/状态探测在核心层。
    func pickArchive() {
        setStatus("正在打开文件选择器…选存档 .zip 或 "
            + ".mcworld 压缩包即可，加密/明文自动识别。")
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
    func importArchive(at url: URL) {
        generation += 1
        let gen = generation
        isBusy = true
        setStatus("正在解压「\(url.lastPathComponent)」"
            + "并识别存档状态…")
        Task.detached(priority: .userInitiated) {
            let result = Result {
                try WCArchiveImport.importArchive(at: url)
            }
            await MainActor.run { [weak self] in
                guard let self, gen == self.generation else { return }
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
                    self.canRestore = false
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
    func exportArchive() {
        guard let save = selectedSave else { return }
        let ext = (archiveName?.lowercased()
            .hasSuffix(".mcworld") == true) ? "mcworld" : "zip"
        let base = WCMcFolder.sanitizeOutputName(
            outputName, fallback: save.name)
        let state = WCMcFolder.detectEncryptionState(
            saveURL: save.url)
        isBusy = true
        Task.detached(priority: .userInitiated) {
            let result = Result { () -> URL in
                let dest = FileManager.default.temporaryDirectory
                    .appendingPathComponent(
                        "McArchiveExports", isDirectory: true)
                    .appendingPathComponent(
                        UUID().uuidString, isDirectory: true)
                    .appendingPathComponent("\(base).\(ext)")
                try WCArchiveImport.exportArchive(
                    save: save, to: dest)
                return dest
            }
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.isBusy = false
                switch result {
                case .success(let url):
                    self.setStatus("已按当前状态（\(state.label)）"
                        + "打包存档，分享出去即可导入游戏。")
                    self.presentShare([url])
                case .failure(let error):
                    self.setStatus("打包导出失败："
                        + error.localizedDescription, error: true)
                }
            }
        }
    }

    private func adopt(_ url: URL) {
        if let old = rootURL, isAccessing {
            old.stopAccessingSecurityScopedResource()
            isAccessing = false
        }
        generation += 1
        guard url.startAccessingSecurityScopedResource() else {
            setStatus("没能取得这个文件夹的访问权限，请重试。",
                      error: true)
            return
        }
        isAccessing = true
        rootURL = url
        archiveRoot = nil
        archiveName = nil
        saves = []
        selectedSaveID = nil
        scanResult = nil
        canRestore = false
        saveBookmark(for: url)
        setStatus("已授权「\(url.lastPathComponent)」。"
            + "默认只读，不会改存档。")
        refreshSaves()
    }

    func revoke() {
        generation += 1
        if let rootURL, isAccessing {
            rootURL.stopAccessingSecurityScopedResource()
        }
        isAccessing = false
        rootURL = nil
        saves = []
        selectedSaveID = nil
        scanResult = nil
        canRestore = false
        UserDefaults.standard.removeObject(forKey: bookmarkKey)
        setStatus("已解除授权，工坊不再访问这个文件夹。")
    }

    // MARK: 列存档 / 只读扫描

    func refreshSaves(keepStatus: Bool = false) {
        guard let rootURL = rootURL ?? archiveRoot else { return }
        generation += 1
        let gen = generation
        isBusy = true
        Task.detached(priority: .userInitiated) {
            let result = Result { try WCMcFolder.listSaves(
                root: rootURL) }
            await MainActor.run { [weak self] in
                guard let self, gen == self.generation else { return }
                self.isBusy = false
                switch result {
                case .success(let found):
                    self.saves = found
                    if found.isEmpty {
                        self.setStatus(
                            "这个文件夹里没找到世界存档。"
                            + "请授权 minecraftWorlds 文件夹"
                            + "或某个存档文件夹本身。", error: true)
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
        selectedSaveID = save.id
        scanResult = nil
        canRestore = false
        outputName = save.name
        generation += 1
        let gen = generation
        isBusy = true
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
                    self.refreshRestoreState()
                    if scanned.playsoundCount == 0 {
                        self.setStatus(
                            "识别完成：\(scanned.commandBlockCount) "
                            + "个命令方块里没有 playsound。",
                            error: true)
                    } else {
                        self.setStatus(
                            "识别完成：\(scanned.playsoundCount) 音 · "
                            + "\(scanned.sequenceCount) 条序列 · "
                            + "\(scanned.durationTicks) tick。"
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

    private func refreshRestoreState() {
        guard let rootURL, scanResult != nil else {
            canRestore = false
            return
        }
        let dir = WCMcFolder.exportDirectory(
            root: rootURL, outputName: outputName)
        canRestore = WCMcFolder.hasBackup(in: dir)
    }

    // MARK: 输出（改名后生成 / 写回 / 恢复）

    /// 生成到沙盒临时目录并分享，不写授权文件夹。
    func generateAndShare() {
        guard let scanResult else { return }
        let name = outputName
        isBusy = true
        Task.detached(priority: .userInitiated) {
            let result = Result { () -> [URL] in
                let files = try WCMcFolder.makeExportFiles(
                    result: scanResult, outputName: name)
                let dir = FileManager.default.temporaryDirectory
                    .appendingPathComponent(
                        "McFolderExports", isDirectory: true)
                    .appendingPathComponent(
                        UUID().uuidString, isDirectory: true)
                return try files.map { file in
                    let dest = dir.appendingPathComponent(
                        file.fileName)
                    try WCMcFolder.atomicWriteWithBackup(
                        file.data, to: dest)
                    return dest
                }
            }
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.isBusy = false
                switch result {
                case .success(let urls):
                    self.presentShare(urls)
                case .failure(let error):
                    self.setStatus(
                        "生成失败：\(error.localizedDescription)",
                        error: true)
                }
            }
        }
    }

    /// 写回授权文件夹（UI 已弹确认）：只写新建导出
    /// 子目录，备份+原子写+校验在核心层。
    func writeBack() {
        guard let rootURL = rootURL ?? archiveRoot,
              let scanResult else { return }
        let name = outputName
        generation += 1
        let gen = generation
        isBusy = true
        Task.detached(priority: .userInitiated) {
            let result = Result { () -> WCMcWriteReceipt in
                let files = try WCMcFolder.makeExportFiles(
                    result: scanResult, outputName: name)
                return try WCMcFolder.writeExports(
                    files: files, root: rootURL,
                    outputName: name)
            }
            await MainActor.run { [weak self] in
                guard let self, gen == self.generation else { return }
                self.isBusy = false
                switch result {
                case .success(let receipt):
                    self.setStatus(receipt.message
                        + "文件：\(receipt.fileNames.joined(separator: "、"))")
                    self.refreshRestoreState()
                case .failure(let error):
                    self.setStatus(
                        "写回失败：\(error.localizedDescription)",
                        error: true)
                }
            }
        }
    }

    /// 恢复最新备份（UI 已弹确认）。
    func restore() {
        guard let rootURL else { return }
        let dir = WCMcFolder.exportDirectory(
            root: rootURL, outputName: outputName)
        generation += 1
        let gen = generation
        isBusy = true
        Task.detached(priority: .userInitiated) {
            let result = Result {
                try WCMcFolder.restoreLatestBackup(in: dir)
            }
            await MainActor.run { [weak self] in
                guard let self, gen == self.generation else { return }
                self.isBusy = false
                switch result {
                case .success(let receipt):
                    self.setStatus(receipt.message)
                    self.refreshRestoreState()
                case .failure(let error):
                    self.setStatus(
                        "恢复失败：\(error.localizedDescription)",
                        error: true)
                }
            }
        }
    }

    /// 加密回去 / 解密统一（UI 已弹确认，含进来时状态
    /// 提醒）。成功后刷新列表徽标，并同步扫描结果状态，
    /// 不丢已识别的节拍表。
    func transformEncryption(to target: WCSaveEncryption) {
        guard let rootURL = rootURL ?? archiveRoot,
              let save = selectedSave else { return }
        generation += 1
        let gen = generation
        isBusy = true
        setStatus(target == .encrypted
            ? "加密回存档中：先整份备份，再逐文件原子替换…"
            : "解密存档中：先整份备份，再逐文件原子替换…")
        Task.detached(priority: .userInitiated) {
            let result = Result {
                try WCMcFolder.transformSaveEncryption(
                    save: save, root: rootURL, to: target)
            }
            await MainActor.run { [weak self] in
                guard let self, gen == self.generation else { return }
                self.isBusy = false
                switch result {
                case .success(let receipt):
                    self.setStatus(receipt.message)
                    if var scanned = self.scanResult {
                        scanned.encryptionState =
                            target == .encrypted
                            ? .encrypted : .plain
                        // 旧的「进来时」提醒已过期，换成
                        // 现在状态，免得节拍表/界面自相矛盾。
                        if !scanned.warnings.isEmpty {
                            scanned.warnings[0] =
                                scanned.encryptionState
                                    .incomingNote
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
        top.present(
            UIActivityViewController(
                activityItems: urls, applicationActivities: nil),
            animated: true)
    }
}

// MARK: - 界面（导出步深色卡内，白字）

struct WCMcFolderSection: View {
    @ObservedObject private var store = WCMcFolderStore.shared
    @Environment(\.accessibilityReduceMotion)
    private var reduceMotion
    /// 四个确认合并为单个 confirmationDialog+枚举：
    /// 同一视图挂多个呈现修饰符会互相吞（授权 sheet
    /// 点 100 次没反应的同类坑），只留一个呈现入口。
    private enum Confirm: Identifiable {
        case writeBack, encrypt, decrypt, restore
        var id: Self { self }
        var title: String {
            switch self {
            case .writeBack: return "写回授权文件夹？"
            case .encrypt: return "加密回存档？"
            case .decrypt: return "解密存档？"
            case .restore: return "恢复上一份导出？"
            }
        }
        var actionTitle: String {
            switch self {
            case .writeBack: return "备份后写回"
            case .encrypt: return "备份后加密回去"
            case .decrypt: return "备份后解密"
            case .restore: return "恢复最新备份"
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
                    Text("MC 文件夹")
                        .font(DesignTokens.headingFont(17))
                        .foregroundStyle(.white)
                    Text("合法授权 · 加密自动解密 · 状态明示")
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.65))
                }
                Spacer()
                if store.isBusy {
                    ProgressView().tint(.white)
                }
            }

            beginnerGuide

            // 压缩包导入常驻：网易 MC 文件夹不暴露给
            // 「文件」时文件夹授权根本选不到，这条路兜底。
            Button {
                store.pickArchive()
            } label: {
                Label("导入存档压缩包（.zip / .mcworld）",
                      systemImage: "archivebox")
                    .font(.system(size: 14, weight: .bold))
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
                Text("当前来源：压缩包「\(archiveName)」"
                    + "（沙盒解压副本，原包不动）")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.8))
                    .lineLimit(1)
                saveList
            }

            if let root = store.rootURL {
                Text("已授权：\(root.lastPathComponent)")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.8))
                    .lineLimit(1)
                HStack(spacing: 8) {
                    actionButton("刷新存档", icon: "arrow.clockwise") {
                        store.refreshSaves()
                    }
                    actionButton("更换文件夹", icon: "folder") {
                        store.authorize()
                    }
                    actionButton("解除授权", icon: "xmark.circle") {
                        store.revoke()
                    }
                }
                saveList
            } else {
                Text("授权 minecraftWorlds 或某个存档文件夹，"
                    + "工坊只读识别 playsound 序列。注意："
                    + "网易版文件夹不暴露给「文件」，选择器里"
                    + "找不到是正常的——改用上面的导入存档"
                    + "压缩包，把存档 zip 分享进来即可。")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.7))
                Button {
                    store.authorize()
                } label: {
                    Label("授权 MC 文件夹", systemImage: "folder")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 11)
                        .background(Color.white, in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(PressScaleButtonStyle())
                .expandedTouchTarget(vertical: 3)
                .opacity(store.isBusy ? 0.45 : 1)
            }

            if let result = store.scanResult {
                scanSummary(result)
                    .transition(.gradientBlurPop)
            }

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
                case .writeBack: store.writeBack()
                case .encrypt:
                    store.transformEncryption(to: .encrypted)
                case .decrypt:
                    store.transformEncryption(to: .decrypted)
                case .restore: store.restore()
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
        case .writeBack:
            return "只写进授权目录新建的「"
                + "\(WCMcFolder.exportFolderName)/"
                + "\(WCMcFolder.sanitizeOutputName(store.outputName, fallback: "playsound"))」"
                + "子目录，覆盖导出文件前先备份，"
                + "原子写入并校验。存档本体一字不改。"
        case .encrypt:
            return "存档进来时是\(state)。"
                + "将把 db 数据库文件统一加密为网易格式，"
                + "改前整份备份、逐文件原子替换并校验，"
                + "失败自动回滚。LOCK/.log/level.dat 不动。"
                + "请先完全退出游戏再操作。"
        case .decrypt:
            return "存档进来时是\(state)。"
                + "将把 db 数据库文件统一解密为明文，"
                + "改前整份备份、逐文件原子替换并校验，"
                + "失败自动回滚。解密后网易版可能打不开，"
                + "国际版可直接打开。请先完全退出游戏。"
        case .restore:
            return "把导出文件恢复到最新备份，恢复前的版本"
                + "也会先备份。存档本体不受影响。"
        }
    }

    @ViewBuilder
    private var saveList: some View {
        if store.saves.isEmpty, !store.isBusy {
            Text("没找到存档。确认授权的是 minecraftWorlds "
                + "或存档文件夹本身。")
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
                             ? "进来时：\(save.encryptionState.label)"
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

    /// 新手三步：授权 → 识别改名 → 复制指令播放。
    private var beginnerGuide: some View {
        VStack(alignment: .leading, spacing: 5) {
            guideStep(1, "导入存档压缩包，或授权文件夹（进 minecraftWorlds 点右上角「打开」）")
            guideStep(2, "点存档自动解密只读识别，输出前可以改名")
            guideStep(3, "生成后复制播放指令；需要时一键加密回去")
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

    private func scanSummary(
        _ result: WCMcScanResult
    ) -> some View {
        let base = WCMcFolder.sanitizeOutputName(
            store.outputName, fallback: "playsound")
        let playCommand = "/function \(base)"
        return VStack(alignment: .leading, spacing: 10) {
            Text("\(result.playsoundCount) 音 · "
                + "\(result.sequenceCount) 条序列 · "
                + "\(result.durationTicks) tick · "
                + "命令方块 \(result.commandBlockCount) 个")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
            // 进来时状态明示 + 加密回去/解密入口
            HStack(spacing: 8) {
                Image(systemName: result.encryptionState.icon)
                    .foregroundStyle(.white)
                Text("进来时：\(result.encryptionState.label)")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.white)
                Spacer(minLength: 4)
                if result.encryptionState != .encrypted {
                    actionButton("加密回去", icon: "lock.fill") {
                        confirm = .encrypt
                    }
                }
                if result.encryptionState != .plain {
                    actionButton("解密存档", icon: "lock.open") {
                        confirm = .decrypt
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color.white.opacity(0.10),
                        in: RoundedRectangle(
                            cornerRadius: 12,
                            style: .continuous))
            ForEach(result.warnings, id: \.self) { warning in
                Text(warning)
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.65))
                    .multilineTextAlignment(.leading)
            }
            // 输出前改名：文件名与函数名随改
            VStack(alignment: .leading, spacing: 5) {
                Text("输出名称（文件名与函数名）")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.white.opacity(0.8))
                TextField("输出名称", text: $store.outputName)
                    .font(.system(size: 14))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(Color.white.opacity(0.14),
                                in: RoundedRectangle(
                                    cornerRadius: 12,
                                    style: .continuous))
                    .autocorrectionDisabled()
                Text("将生成 \(base)-节拍表.json 与 "
                    + "\(base).mcfunction")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.65))
                    .lineLimit(2)
            }
            // 播放指令明示 + 一键复制，改名实时跟随
            VStack(alignment: .leading, spacing: 6) {
                Text("播放指令（把 .mcfunction 放进行为包 "
                    + "functions 文件夹后，进游戏输入）")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.white.opacity(0.8))
                HStack(spacing: 8) {
                    Text(playCommand)
                        .font(.system(size: 13, weight: .semibold,
                                      design: .monospaced))
                        .foregroundStyle(.white)
                        .textSelection(.enabled)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity,
                               alignment: .leading)
                    Button {
                        copyPlayCommand(playCommand)
                    } label: {
                        Label(copiedPlayCommand ? "已复制" : "复制",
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
                    .disabled(result.playsoundCount == 0)
                    .scaleEffect(copiedPlayCommand ? 1.05 : 1)
                    .animation(popAnimation,
                               value: copiedPlayCommand)
                    .accessibilityLabel("复制播放指令")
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
            }
            HStack(spacing: 8) {
                actionButton("生成并分享",
                             icon: "square.and.arrow.up",
                             disabled: result.playsoundCount == 0) {
                    store.generateAndShare()
                }
                if store.archiveRoot != nil {
                    actionButton("导出存档压缩包",
                                 icon: "archivebox") {
                        store.exportArchive()
                    }
                } else {
                    actionButton("写回文件夹",
                                 icon: "folder.badge.plus",
                                 disabled: result.playsoundCount == 0) {
                        confirm = .writeBack
                    }
                }
                if store.canRestore {
                    actionButton("恢复备份",
                                 icon: "arrow.uturn.backward") {
                        confirm = .restore
                    }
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
