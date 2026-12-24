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

    /// 选择器由界面层 SwiftUI sheet 原生呈现（见
    /// WCMcFolderPicker），不再走 UIKit 顶层控制器猎取：
    /// 工坊页在层叠卡 ScrollView 内，topVC 猎取曾静默
    /// 吞呈现，表现为授权按钮点了没反应。
    func beginAuthorize() {
        setStatus("正在打开文件夹选择器…"
            + "进入目标文件夹后点右上角「打开」授权。")
    }

    func handlePickedFolder(_ url: URL) {
        adopt(url)
    }

    func handlePickerCancelled() {
        setStatus("已取消授权。进入 minecraftWorlds 后"
            + "点右上角「打开」即可授权当前文件夹。")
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
        guard let rootURL else { return }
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
        guard let rootURL, let scanResult else { return }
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
        guard let rootURL, let save = selectedSave else { return }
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
    @State private var confirmWriteBack = false
    @State private var confirmRestore = false
    @State private var confirmEncrypt = false
    @State private var confirmDecrypt = false
    @State private var copiedPlayCommand = false
    @State private var copyToken = UUID()
    @State private var guideAppeared = false
    @State private var showFolderPicker = false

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
                        store.beginAuthorize()
                        showFolderPicker = true
                    }
                    actionButton("解除授权", icon: "xmark.circle") {
                        store.revoke()
                    }
                }
                saveList
            } else {
                Text("授权 minecraftWorlds 或某个存档文件夹，"
                    + "工坊只读识别里面的 playsound 命令方块"
                    + "序列，转成节拍表和函数文件。")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.7))
                Button {
                    store.beginAuthorize()
                    showFolderPicker = true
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
        .sheet(isPresented: $showFolderPicker) {
            WCMcFolderPicker(
                onPick: { url in
                    showFolderPicker = false
                    store.handlePickedFolder(url)
                },
                onCancel: {
                    showFolderPicker = false
                    store.handlePickerCancelled()
                })
                .ignoresSafeArea()
        }
        .onAppear {
            withAnimation(popAnimation) {
                guideAppeared = true
            }
        }
        .confirmationDialog(
            "写回授权文件夹？",
            isPresented: $confirmWriteBack,
            titleVisibility: .visible
        ) {
            Button("备份后写回") { store.writeBack() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("只写进授权目录新建的「"
                + "\(WCMcFolder.exportFolderName)/"
                + "\(WCMcFolder.sanitizeOutputName(store.outputName, fallback: "playsound"))」"
                + "子目录，覆盖导出文件前先备份，"
                + "原子写入并校验。存档本体一字不改。")
        }
        .confirmationDialog(
            "加密回存档？",
            isPresented: $confirmEncrypt,
            titleVisibility: .visible
        ) {
            Button("备份后加密回去") {
                store.transformEncryption(to: .encrypted)
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("存档进来时是"
                + "\(store.scanResult?.encryptionState.label ?? "未知")。"
                + "将把 db 数据库文件统一加密为网易格式，"
                + "改前整份备份、逐文件原子替换并校验，"
                + "失败自动回滚。LOCK/.log/level.dat 不动。"
                + "请先完全退出游戏再操作。")
        }
        .confirmationDialog(
            "解密存档？",
            isPresented: $confirmDecrypt,
            titleVisibility: .visible
        ) {
            Button("备份后解密") {
                store.transformEncryption(to: .decrypted)
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("存档进来时是"
                + "\(store.scanResult?.encryptionState.label ?? "未知")。"
                + "将把 db 数据库文件统一解密为明文，"
                + "改前整份备份、逐文件原子替换并校验，"
                + "失败自动回滚。解密后网易版可能打不开，"
                + "国际版可直接打开。请先完全退出游戏。")
        }
        .confirmationDialog(
            "恢复上一份导出？",
            isPresented: $confirmRestore,
            titleVisibility: .visible
        ) {
            Button("恢复最新备份") { store.restore() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("把导出文件恢复到最新备份，恢复前的版本"
                + "也会先备份。存档本体不受影响。")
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
            guideStep(1, "授权 minecraftWorlds：进入文件夹后点右上角「打开」")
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
                        confirmEncrypt = true
                    }
                }
                if result.encryptionState != .plain {
                    actionButton("解密存档", icon: "lock.open") {
                        confirmDecrypt = true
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
                             icon: "square.and.arrow.up") {
                    store.generateAndShare()
                }
                actionButton("写回文件夹",
                             icon: "folder.badge.plus") {
                    confirmWriteBack = true
                }
                if store.canRestore {
                    actionButton("恢复备份",
                                 icon: "arrow.uturn.backward") {
                        confirmRestore = true
                    }
                }
            }
            .disabled(store.isBusy
                      || result.playsoundCount == 0)
            .opacity(result.playsoundCount == 0 ? 0.45 : 1)
        }
    }

    private func actionButton(
        _ title: String, icon: String,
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
        .disabled(store.isBusy)
    }
}

// MARK: - 文件夹选择器（SwiftUI sheet 原生呈现）

/// UIDocumentPicker 文件夹授权的 SwiftUI 包装：由
/// sheet 直接呈现，呈现者就是工坊页本身，不猎取
/// 顶层控制器、不靠看门狗，点按必弹。asCopy=false
/// 拿 security-scoped 原目录，bookmark 持久化在 store。
private struct WCMcFolderPicker: UIViewControllerRepresentable {
    let onPick: (URL) -> Void
    let onCancel: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onPick: onPick, onCancel: onCancel)
    }

    func makeUIViewController(
        context: Context
    ) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(
            forOpeningContentTypes: [.folder], asCopy: false)
        picker.allowsMultipleSelection = false
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(
        _ controller: UIDocumentPickerViewController,
        context: Context
    ) {}

    final class Coordinator: NSObject,
        UIDocumentPickerDelegate {
        private let onPick: (URL) -> Void
        private let onCancel: () -> Void
        private var finished = false

        init(onPick: @escaping (URL) -> Void,
             onCancel: @escaping () -> Void) {
            self.onPick = onPick
            self.onCancel = onCancel
        }

        func documentPicker(
            _ controller: UIDocumentPickerViewController,
            didPickDocumentsAt urls: [URL]
        ) {
            guard !finished else { return }
            finished = true
            if let url = urls.first {
                onPick(url)
            } else {
                onCancel()
            }
        }

        func documentPickerWasCancelled(
            _ controller: UIDocumentPickerViewController
        ) {
            guard !finished else { return }
            finished = true
            onCancel()
        }
    }
}
