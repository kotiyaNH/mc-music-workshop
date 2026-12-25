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
    @Published var outputName = ""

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
    func importArchive(at url: URL) {
        guard let gen = beginOperation() else { return }
        setStatus("正在解压「\(url.lastPathComponent)」"
            + "并识别存档状态…")
        Task.detached(priority: .userInitiated) {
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
        guard let gen = beginOperation() else { return }
        let ext = (archiveName?.lowercased()
            .hasSuffix(".mcworld") == true) ? "mcworld" : "zip"
        let base = WCMcFolder.sanitizeOutputName(
            outputName, fallback: save.name)
        let state = WCMcFolder.detectEncryptionState(
            saveURL: save.url)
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
                guard let self, gen == self.generation else {
                    if case .success(let url) = result {
                        try? FileManager.default.removeItem(
                            at: url.deletingLastPathComponent())
                    }
                    return
                }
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
        outputName = save.name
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
                guard let self, gen == self.generation else {
                    if case .success(let urls) = result,
                       let first = urls.first {
                        try? FileManager.default.removeItem(
                            at: first.deletingLastPathComponent())
                    }
                    return
                }
                self.isBusy = false
                switch result {
                case .success(let urls):
                    self.setStatus("已生成节拍表与函数文件，"
                        + "分享出去即可。")
                    self.presentShare(urls)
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
                    self.setStatus(receipt.message)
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
        top.present(
            UIActivityViewController(
                activityItems: urls, applicationActivities: nil),
            animated: true)
    }
}

// MARK: - 界面（导出步深色卡内，白字）

struct WCMcFolderSection: View {
    /// 输出名称焦点由工坊页持有下传：本区随
    /// 旋转换布局树重建，焦点状态放本区会丢。
    var outputFocus: FocusState<UI2WorkshopField?>.Binding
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
                    Text("压缩包导入 · 加密存档自动解密")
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

    /// 新手三步：导入压缩包 → 识别改名 → 复制指令播放。
    private var beginnerGuide: some View {
        VStack(alignment: .leading, spacing: 5) {
            guideStep(1, "导入存档压缩包（.zip / .mcworld），加密/明文自动识别")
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
            Text("\(result.playsoundCount.formatted()) 音 · "
                + "\(result.sequenceCount) 段 · "
                + "共 \(result.durationTicks.formatted()) 步 · "
                + "命令方块 \(result.commandBlockCount.formatted()) 个")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
            // 当前状态实况明示 + 加密回去/解密入口
            HStack(spacing: 8) {
                Image(systemName: result.encryptionState.icon)
                    .foregroundStyle(.white)
                Text("当前：\(result.encryptionState.label)")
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
            if result.playsoundCount == 0 {
                Text("没识别到 playsound 音乐：生成与复制"
                     + "指令已禁用。确认选的是带音乐的存档，"
                     + "或换一个存档再识别。")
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
                    .focused(outputFocus, equals: .outputName)
                    .submitLabel(.done)
                    .onSubmit {
                        outputFocus.wrappedValue = nil
                    }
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
                actionButton("导出存档压缩包",
                             icon: "archivebox") {
                    store.exportArchive()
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
