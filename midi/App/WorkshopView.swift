import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// MC 工坊窗口：把曲库/当前播放的 MIDI 导出为命令方块音乐
/// （网易版世界 zip / .mcstructure / 注入解密存档副本 /
/// 国际版 .mcworld）。
/// 引擎为 ios/App 复制过来的 MidiEngine + MusicExporter 等 5 文件，
/// 导出语义与旧 MC 工坊（及安卓版）一致；混音台带入默认关，
/// 须在 11 模块显式打开且选中曲即当前播放曲时，静音/独奏、
/// 通道音量、移调才带入导出（防静默带入致导出无声）。

private enum WorkshopExportKind: String, CaseIterable, Identifiable {
    // 顺序与安卓一致：网易版第一（推荐）、.mcworld 最后，
    // 避免网易用户误导国际版导入无声。
    case flatWorld, structure, injectSave, mcworld
    var id: String { rawValue }
    var label: String {
        switch self {
        case .flatWorld: return "网易版世界 zip（推荐）"
        case .structure: return "结构文件 .mcstructure"
        case .injectSave: return "注入存档副本…"
        case .mcworld: return "国际版世界 .mcworld"
        }
    }
    /// 一句话用途 + 本次实际用的语法。两种世界格式各固定语法
    /// （网易世界固定网易旧语法、.mcworld 固定国际新语法，
    /// 与安卓一致），与上方选择不同时明说、不改选择；
    /// .mcstructure / 注入存档跟随上方选择。
    func detail(style: CommandStyle) -> String {
        switch self {
        case .flatWorld:
            var text = "网易版导入存档，塔已预生成按按钮即播；"
                + "固定网易旧语法。"
            if style == .international {
                text += "上方语法选择保持国际新语法不变。"
            }
            return text
        case .structure:
            var text = "放进已有存档用结构方块加载；语法跟随上方选择"
                + "（本次\(style.resolve(isMcWorld: false).label)）。"
            if style == .international {
                text += "⚠ 网易版导入国际语法会无声。"
            }
            return text
        case .injectSave:
            var text = "点此选解密存档 zip（只读，原存档不动）"
                + "→ 生成注入副本 → 在分享面板另存副本；"
                + "语法跟随上方选择"
                + "（本次\(style.resolve(isMcWorld: false).label)）。"
            if style == .international {
                text += "⚠ 网易版导入国际语法会无声。"
            }
            return text
        case .mcworld:
            var text = "仅国际基岩；网易版导入会无声。"
                + "塔已预生成，固定国际新语法。"
            if style != .international {
                text += "上方语法选择保持不变。"
            }
            return text
        }
    }
    /// 本次导出实际语法：世界格式固定，结构/注入跟随选择。
    func syntax(style: CommandStyle) -> CommandSyntax {
        switch self {
        case .flatWorld: return .netease
        case .mcworld: return .international
        case .structure, .injectSave:
            return style.resolve(isMcWorld: false)
        }
    }
    var icon: String {
        switch self {
        case .flatWorld: return "map"
        case .structure: return "cube.box"
        case .injectSave: return "archivebox"
        case .mcworld: return "globe"
        }
    }
    /// 文件名 = 曲名 + 实际语法/格式，下载一堆也不混（同安卓）。
    func fileName(base: String, syntax: CommandSyntax) -> String {
        switch self {
        case .flatWorld: return "\(base)-网易旧语法-平坦地图.zip"
        case .structure: return "\(base)-\(syntax.label).mcstructure"
        case .injectSave: return "\(base)-注入音乐-\(syntax.label).zip"
        case .mcworld: return "\(base)-国际版.mcworld"
        }
    }
}

/// 导出取消标志（后台线程读、主线程写）。
private final class WorkshopCancelFlag {
    private let lock = NSLock()
    private var cancelled = false
    func cancel() {
        lock.lock(); cancelled = true; lock.unlock()
    }
    func check() throws {
        lock.lock(); let value = cancelled; lock.unlock()
        if value { throw CancellationError() }
    }
}

// 导出记录模型与唯一写入方 ExportRecordStore 在 Stores.swift。

struct WorkshopShareFile: Identifiable {
    let id = UUID()
    let url: URL
}

/// 带完成回调的分享面板：真正存/发出去才落导出记录，
/// 取消不记（通用 ShareSheet 无回调，故工坊单独一份）。
private struct WorkshopShareSheet: UIViewControllerRepresentable {
    let url: URL
    let onCompleted: () -> Void
    @Environment(\.colorScheme) private var scheme
    func makeUIViewController(
        context: Context
    ) -> UIActivityViewController {
        let vc = UIActivityViewController(
            activityItems: [url], applicationActivities: nil)
        vc.overrideUserInterfaceStyle = scheme == .dark ? .dark : .light
        vc.completionWithItemsHandler = { _, completed, _, _ in
            if completed {
                DispatchQueue.main.async { onCompleted() }
            }
        }
        return vc
    }
    func updateUIViewController(
        _ controller: UIActivityViewController, context: Context
    ) {
        controller.overrideUserInterfaceStyle =
            scheme == .dark ? .dark : .light
    }
}

@MainActor
final class WorkshopStore: ObservableObject {
    static let defaultStructureName = "mystructure:音乐"
    static let autoSideCandidates = [8, 12, 16, 20, 24, 32]

    // 命令语法单一数据源 commandStyle（设置页共读共写）；
    // 旧双写键 workshopCommandStyle 只作一次性迁移后删除。
    // 无任何记录时默认网易旧语法（防网易导入国际语法无声）。
    @Published var commandStyle: CommandStyle = {
        let defaults = UserDefaults.standard
        if let raw = defaults.string(forKey: "commandStyle"),
           let style = CommandStyle(rawValue: raw) {
            defaults.removeObject(forKey: "workshopCommandStyle")
            return style
        }
        if let legacy = defaults.string(
            forKey: "workshopCommandStyle"),
           let style = CommandStyle(rawValue: legacy) {
            defaults.set(style.rawValue, forKey: "commandStyle")
            defaults.removeObject(forKey: "workshopCommandStyle")
            return style
        }
        return .netease
    }() {
        didSet {
            intlSyntaxConfirmed = false
            UserDefaults.standard.set(commandStyle.rawValue,
                                      forKey: "commandStyle")
            UserDefaults.standard.removeObject(
                forKey: "workshopCommandStyle")
        }
    }
    // 默认螺旋（同安卓：紧凑满铺实心结构糊）；已存选择尊重
    @Published var layoutKind: LayoutKind =
        UserDefaults.standard.object(forKey: "workshopLayoutSpiral")
            == nil || UserDefaults.standard.bool(
                forKey: "workshopLayoutSpiral")
            ? .spiral : .dense {
        didSet {
            UserDefaults.standard.set(layoutKind == .spiral,
                                      forKey: "workshopLayoutSpiral")
        }
    }
    @Published var side: Int =
        UserDefaults.standard.object(forKey: "workshopSide") as? Int ?? 16 {
        didSet { UserDefaults.standard.set(side, forKey: "workshopSide") }
    }
    @Published var sideManual: Bool =
        UserDefaults.standard.bool(forKey: "workshopSideManual") {
        didSet {
            UserDefaults.standard.set(sideManual,
                                      forKey: "workshopSideManual")
        }
    }
    @Published var title: String = ""
    @Published var structureName: String =
        UserDefaults.standard.string(forKey: "workshopStructureName")
            ?? WorkshopStore.defaultStructureName {
        didSet {
            UserDefaults.standard.set(structureName,
                                      forKey: "workshopStructureName")
        }
    }
    /// 音色覆盖（通道 -> 音色），换曲清空。
    @Published var soundOverrides: [Int: Sound] = [:]
    /// 多音色叠加（默认关，叠加音色默认铃铛，设置持久化）。
    @Published var layerEnabled: Bool =
        UserDefaults.standard.bool(forKey: "workshopLayerEnabled") {
        didSet {
            UserDefaults.standard.set(layerEnabled,
                                      forKey: "workshopLayerEnabled")
        }
    }
    @Published var layerSound: Sound =
        Sound(rawValue: UserDefaults.standard.string(
            forKey: "workshopLayerSound") ?? "") ?? .bell {
        didSet {
            UserDefaults.standard.set(layerSound.rawValue,
                                      forKey: "workshopLayerSound")
        }
    }
    /// 背包预置方块（默认关，设置持久化）。
    @Published var presetEnabled: Bool =
        UserDefaults.standard.bool(forKey: "workshopPresetEnabled") {
        didSet {
            UserDefaults.standard.set(presetEnabled,
                                      forKey: "workshopPresetEnabled")
        }
    }
    @Published var presetBlockId: String =
        UserDefaults.standard.string(forKey: "workshopPresetBlock")
            ?? "minecraft:structure_block" {
        didSet {
            UserDefaults.standard.set(presetBlockId,
                                      forKey: "workshopPresetBlock")
        }
    }
    @Published var presetSlot: Int =
        UserDefaults.standard.object(forKey: "workshopPresetSlot") as? Int
            ?? 0 {
        didSet {
            UserDefaults.standard.set(presetSlot,
                                      forKey: "workshopPresetSlot")
        }
    }
    @Published var presetCount: Int =
        UserDefaults.standard.object(forKey: "workshopPresetCount") as? Int
            ?? 1 {
        didSet {
            UserDefaults.standard.set(presetCount,
                                      forKey: "workshopPresetCount")
        }
    }
    /// 是否把混音台静音/独奏/音量/移调带入导出。默认关（同安卓）：
    /// 静音/通道音量 0 静默带入是导出无声的根因之一，要带入须
    /// 用户在 11 模块显式打开并看清带入清单；切换即重置异常确认。
    @Published var applyMixer: Bool =
        UserDefaults.standard.bool(forKey: "workshopApplyMixer") {
        didSet {
            mixerConfirmed = false
            UserDefaults.standard.set(applyMixer,
                                      forKey: "workshopApplyMixer")
        }
    }
    /// 导出格式折叠（同安卓）：默认只露按语法主推的一种，
    /// 其余在「其他导出格式…」展开；展开状态持久化。
    @Published var showAllExports: Bool =
        UserDefaults.standard.bool(forKey: "workshopShowAllExports") {
        didSet {
            UserDefaults.standard.set(showAllExports,
                                      forKey: "workshopShowAllExports")
        }
    }

    // 解析 / 估算状态
    @Published private(set) var parsed: MidiSong?
    @Published private(set) var parsedSongID: String?
    @Published private(set) var isParsing = false
    @Published private(set) var parseError: String?
    @Published private(set) var estimate: Estimate?
    /// 估算状态机：估算中 / 失败（与「无命令」严格区分，
    /// 失败不是 0 条命令）/ 已就绪（estimate 非空）。
    @Published private(set) var isEstimating = false
    @Published private(set) var estimateError: String?
    /// 导出前命令样例（gamerule + 前 5 条真实命令，随语法/
    /// 音色/叠加刷新，标注语法与结构/注入同款）。
    @Published private(set) var commandPreview: [String] = []
    /// MC 模拟器整塔（10 号模块）：与估算同批构建，语法跟随
    /// 上方选择；构建失败只清模拟、不拖垮估算（同安卓口径）。
    @Published private(set) var simulation: Simulation?
    /// 上次导出文件（只存路径不常驻 Data）：设置/曲目变化后
    /// 失效，分享入口随之消失，避免分享到旧设置的文件。
    @Published private(set) var lastExport: WorkshopShareFile?
    private var lastExportSettingsKey: String?
    /// 待落盘的导出记录：分享面板真正完成（存到文件/发给
    /// 游戏）后才记，取消分享不记（记录时机同安卓保存后）。
    private var pendingRecord: (fileName: String, kindLabel: String)?
    /// 国际语法导结构/注入防呆确认：第一次点只警告，再点才导。
    var intlSyntaxConfirmed = false
    /// 混音台异常防呆确认：带入且有静音/独奏/音量归零时
    /// 第一次点导出只警告，再点才导；换曲/切换带入重置。
    var mixerConfirmed = false
    private var estimateGeneration = 0

    // 导出执行状态
    @Published private(set) var exportingLabel: String?
    @Published private(set) var exportProgress: Float = 0
    @Published private(set) var exportStage: String = ""
    @Published var status: String?
    @Published var shareFile: WorkshopShareFile?
    @Published private(set) var exportRecords: [WorkshopExportRecord] =
        ExportRecordStore.load()

    private func recordExport(fileName: String, kindLabel: String) {
        exportRecords = ExportRecordStore.record(
            fileName: fileName, kindLabel: kindLabel)
    }

    func clearExportRecords() {
        ExportRecordStore.clear()
        exportRecords = []
    }

    /// 导出设置指纹：lastExport 与当前设置不一致即失效。
    /// 自动边长不入指纹（估算回填边长不算设置变化）。
    private func settingsKey(muted: Set<Int>, transpose: Int,
                             volumes: [Int: Double]) -> String {
        let mutedText = muted.sorted().map(String.init)
            .joined(separator: ",")
        let volumesText = volumes.keys.sorted()
            .map { "\($0)=\(volumes[$0] ?? 1)" }
            .joined(separator: ",")
        let overridesText = soundOverrides.keys.sorted()
            .map { "\($0)=\(soundOverrides[$0]?.rawValue ?? "")" }
            .joined(separator: ",")
        return "\(parsedSongID ?? "-")|\(commandStyle.rawValue)|"
            + "\(layoutKind)|\(sideManual ? side : 0)|\(mutedText)|"
            + "\(transpose)|\(volumesText)|\(overridesText)|"
            + "\(presetEnabled)|\(presetBlockId)|\(presetSlot)|"
            + "\(presetCount)|\(layerEnabled)|\(layerSound.rawValue)|"
            + "\(title)|\(structureName)"
    }

    private func invalidateLastExport() {
        lastExport = nil
        lastExportSettingsKey = nil
        pendingRecord = nil
    }

    /// 分享面板真正完成后才落导出记录（取消不记）；记录后
    /// 清待记项，重复分享同一文件不重复记。
    func shareCompleted() {
        guard let pending = pendingRecord else { return }
        pendingRecord = nil
        recordExport(fileName: pending.fileName,
                     kindLabel: pending.kindLabel)
    }

    /// 重新分享上次导出：文件已被系统清理则入口失效并明说。
    func reshareLastExport() {
        guard let last = lastExport else { return }
        guard FileManager.default.fileExists(atPath: last.url.path)
        else {
            invalidateLastExport()
            status = "分享失败：缓存文件已清理，请重新导出。"
            return
        }
        shareFile = last
    }

    private var parseTask: Task<Void, Never>?
    private var estimateTask: Task<Void, Never>?
    private var exportTask: Task<Void, Never>?
    private var exportCancelFlag: WorkshopCancelFlag?

    // MARK: - 解析当前选中曲

    func load(song: Song?) {
        guard let song else {
            parseTask?.cancel()
            parsed = nil
            parsedSongID = nil
            parseError = nil
            estimate = nil
            estimateError = nil
            isEstimating = false
            commandPreview = []
            simulation = nil
            invalidateLastExport()
            intlSyntaxConfirmed = false
            mixerConfirmed = false
            isParsing = false
            return
        }
        if parsedSongID == song.id, parsed != nil || isParsing { return }
        parseTask?.cancel()
        estimateTask?.cancel()
        title = ""
        soundOverrides = [:]
        parsed = nil
        estimate = nil
        estimateError = nil
        isEstimating = false
        commandPreview = []
        simulation = nil
        invalidateLastExport()
        intlSyntaxConfirmed = false
        mixerConfirmed = false
        parseError = nil
        parsedSongID = song.id
        isParsing = true
        let url = song.url
        let fileName = url.lastPathComponent
        parseTask = Task { [weak self] in
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    let data = try Data(contentsOf: url)
                    return try MidiEngine.parse(data, fileName: fileName)
                }.value
                guard let self, self.parsedSongID == song.id else { return }
                self.parsed = result
                self.isParsing = false
            } catch {
                guard let self, self.parsedSongID == song.id else { return }
                self.parseError = "解析失败：\(error.localizedDescription)"
                self.isParsing = false
            }
        }
    }

    // MARK: - 估算状态机（估算中/失败/就绪/无命令严格区分；
    // 螺旋长曲 autoSide 自动放大边长，塔高不超过上限）

    func refreshEstimate(muted: Set<Int>, transpose: Int,
                         volumes: [Int: Double], syntax: CommandSyntax) {
        // 设置已变：上次导出文件失效（指纹不一致才清，
        // 回到工坊重跑估算但设置没变时保留分享入口）
        if let key = lastExportSettingsKey,
           key != settingsKey(muted: muted, transpose: transpose,
                              volumes: volumes) {
            invalidateLastExport()
        }
        guard let song = parsed else {
            estimateTask?.cancel()
            estimateGeneration += 1
            estimate = nil
            estimateError = nil
            isEstimating = false
            commandPreview = []
            simulation = nil
            return
        }
        isEstimating = true
        estimateGeneration += 1
        let generation = estimateGeneration
        let layout = layoutKind
        let overrides = soundOverrides
        let layerEnabled = layerEnabled
        let layerSound = layerSound
        let manual = sideManual
        let currentSide = side
        estimateTask?.cancel()
        estimateTask = Task { [weak self] in
            // 防抖：连点静音/拖边长时合并计算
            try? await Task.sleep(nanoseconds: 150_000_000)
            if Task.isCancelled { return }
            do {
            let computed = try await Task.detached(priority: .utility) {
                () -> (Estimate, Int, [String], Simulation?) in
                func options(_ side: Int) -> ExportOptions {
                    ExportOptions(
                        title: "preview",
                        structureName: WorkshopStore.defaultStructureName,
                        layout: layout, side: side,
                        mutedChannels: muted,
                        soundOverrides: overrides,
                        transpose: transpose, channelVolumes: volumes,
                        syntax: syntax,
                        layerEnabled: layerEnabled, layerSound: layerSound)
                }
                // 与安卓同口径：粗估块数 -> autoSide 公式定边长，
                // 最多两次估算，不再逐候选试算。
                var est = MusicExporter.estimate(song, options(currentSide))
                var chosenSide = currentSide
                if !manual {
                    chosenSide = MusicExporter.autoSide(
                        blocks: est.blocks, layout: layout)
                    if chosenSide != currentSide {
                        est = MusicExporter.estimate(song, options(chosenSide))
                    }
                }
                // 命令样例与估算同批算：同一 options（含语法），
                // 切换语法时样例和估算一起刷新，不各算各的。
                let preview = MusicExporter.commandPreview(
                    song, options(chosenSide), limit: 5)
                // 模拟器与估算同批、同 options（语法跟随选择、
                // 边长用估算选定值）；构建失败只丢模拟，
                // 估算/样例照常交付，不互相拖垮。
                let simulation = try? MusicExporter.buildSimulation(
                    song, options(chosenSide))
                return (est, chosenSide, preview, simulation)
            }.value
            guard let self, !Task.isCancelled,
                  generation == self.estimateGeneration else { return }
            if !self.sideManual { self.side = computed.1 }
            self.estimate = computed.0
            self.estimateError = nil
            self.isEstimating = false
            self.commandPreview = computed.2
            self.simulation = computed.3
            } catch {
                guard let self, !Task.isCancelled,
                      generation == self.estimateGeneration else { return }
                // 估算失败 != 无命令：清旧估算并单独报错，
                // 界面据此显示失败态而不是「没有可导出的命令」
                self.estimate = nil
                self.commandPreview = []
                self.simulation = nil
                self.estimateError = error.localizedDescription
                self.isEstimating = false
            }
        }
    }

    // MARK: - 导出（后台队列 + 进度/阶段 + 取消，完成后走系统分享）

    /// 混音台异常首次拦截（同安卓）：带入且有静音/独奏/音量
    /// 归零时第一次只警告不导出（返回 true），再点确认后放行。
    /// 视图在注入选文件前先调，export 内再兜底直达路径，
    /// 避免选完存档才被拦、还得重选一遍。
    func interceptMixerExport(applies: Bool, mutedCount: Int,
                              soloCount: Int,
                              zeroVolumeCount: Int) -> Bool {
        guard applies, !mixerConfirmed,
              mutedCount > 0 || soloCount > 0 || zeroVolumeCount > 0
        else { return false }
        mixerConfirmed = true
        status = "警告：混音台带入中（静音 \(mutedCount) 轨、"
            + "独奏 \(soloCount) 轨、音量归零 \(zeroVolumeCount) 轨），"
            + "导出的音乐会缺声部甚至无声。再点一次导出确认，"
            + "或到 11 模块关掉带入。"
        return true
    }

    fileprivate func export(kind: WorkshopExportKind, songTitle: String,
                muted: Set<Int>, transpose: Int, volumes: [Int: Double],
                mixerApplies: Bool = false, mixerMutedCount: Int = 0,
                mixerSoloCount: Int = 0, mixerZeroVolumeCount: Int = 0,
                saveURL: URL? = nil) {
        guard let song = parsed else {
            status = "请先选择一首曲目"
            return
        }
        if exportingLabel != nil { return }
        // 防呆：国际新语法导结构/注入，网易版会无声。第一次
        // 只警告不导出，再点一次才确认（注入在选文件前已拦截，
        // 这里兜底直达路径）。
        if (kind == .structure || kind == .injectSave),
           commandStyle == .international, !intlSyntaxConfirmed {
            intlSyntaxConfirmed = true
            status = "警告：当前是国际新语法，导出的"
                + (kind == .structure ? "结构文件" : "注入副本")
                + "在网易版里会无声（语法不兼容）。只在新版国际"
                + "基岩用才继续；再点一次该导出按钮确认，或回 "
                + "02 模块改回网易旧语法。"
            return
        }
        // 混音台异常拦截兜底（视图已在选文件前拦过一轮，
        // 这里防直达路径；确认过则直接放行不重复警告）
        if interceptMixerExport(
            applies: mixerApplies, mutedCount: mixerMutedCount,
            soloCount: mixerSoloCount,
            zeroVolumeCount: mixerZeroVolumeCount) {
            return
        }
        // 估算失败/估算中与无命令分开拦，不误报成没命令
        if let estimateError {
            status = "估算失败：\(estimateError)（不是无命令，"
                + "换布局/边长重试）"
            return
        }
        if isEstimating || estimate == nil {
            status = "正在估算命令数，等估算完成再导出。"
            return
        }
        // 估算 0 条命令（声部全静音/独奏关完等）不导出空塔，
        // 界面按钮已禁用，这里再兜一层防注入选文件竞态。
        if let estimate, estimate.events == 0 {
            status = "当前没有可导出的命令：检查混音台静音/独奏"
                + "是否把声部全关了。"
            return
        }
        let fallbackTitle = songTitle.isEmpty ? "音乐" : songTitle
        let options = ExportOptions(
            title: title.isEmpty ? fallbackTitle : title,
            structureName: structureName.isEmpty
                ? Self.defaultStructureName : structureName,
            layout: layoutKind,
            side: side,
            mutedChannels: muted,
            soundOverrides: soundOverrides,
            transpose: transpose,
            speed: 1.0,
            channelVolumes: volumes,
            syntax: kind.syntax(style: commandStyle),
            inventoryPreset: InventoryPreset(
                enabled: presetEnabled,
                blockId: presetBlockId,
                slot: min(35, max(0, presetSlot)),
                count: min(64, max(1, presetCount)),
                structureName: ""),
            layerEnabled: layerEnabled,
            layerSound: layerSound)
        // 曲名/存档名净化：非法字符、控制字符、".." 穿越、超长
        let fileName = kind == .injectSave
            ? kind.fileName(base: MusicExporter.sanitizeFileBase(
                saveURL?.deletingPathExtension().lastPathComponent
                    ?? options.title, fallback: "存档"),
                syntax: options.syntax)
            : kind.fileName(
                base: MusicExporter.sanitizeFileBase(
                    options.title, fallback: "音乐"),
                syntax: options.syntax)
        let exportSettingsKey = settingsKey(
            muted: muted, transpose: transpose, volumes: volumes)
        invalidateLastExport()
        exportingLabel = "正在生成\(kind.label)…"
        exportProgress = 0
        exportStage = "准备导出…"
        // 世界格式固定语法与上方选择不同时明说，不改选择（同安卓）。
        if kind == .mcworld, commandStyle != .international {
            status = "本次 .mcworld 用国际新语法导出，"
                + "上方语法选择保持不变；网易版导入会无声。"
        } else if kind == .flatWorld, commandStyle == .international {
            status = "本次网易版世界用网易旧语法导出，"
                + "上方语法选择保持国际新语法不变。"
        } else {
            status = nil
        }
        let flag = WorkshopCancelFlag()
        exportCancelFlag = flag
        exportTask = Task.detached(priority: .userInitiated) { [weak self] in
            var lastFraction: Float = -1
            var lastStage = ""
            let progress: ExportProgress = { fraction, stage in
                let clamped = min(1, max(0, fraction))
                if stage != lastStage || clamped - lastFraction >= 0.005
                    || clamped >= 1 {
                    lastFraction = clamped
                    lastStage = stage
                    Task { @MainActor in
                        self?.exportProgress = clamped
                        self?.exportStage = stage
                    }
                }
            }
            do {
                // 分享文件后台写盘（detached 任务内），主线程
                // 只收路径；注入直接流式写到 destination，
                // 原存档只读、不整读进内存。
                let dir = FileManager.default.temporaryDirectory
                    .appendingPathComponent("WorkshopExports",
                                            isDirectory: true)
                try FileManager.default.createDirectory(
                    at: dir, withIntermediateDirectories: true)
                let destination = dir.appendingPathComponent(fileName)
                // 文件名已净化，再校验落点确在导出目录内防穿越
                guard destination.standardizedFileURL
                        .deletingLastPathComponent()
                        == dir.standardizedFileURL
                else { throw EngineError("导出文件名不合法") }
                switch kind {
                case .mcworld:
                    let output = try MusicExporter.buildMcWorld(
                        song: song, opt: options,
                        levelDatTemplate: try Self.levelDatTemplate(),
                        onProgress: progress,
                        checkCancelled: { try flag.check() })
                    try flag.check()
                    try output.write(to: destination, options: .atomic)
                case .flatWorld:
                    let output = try MusicExporter.buildFlatWorldZip(
                        song: song, opt: options,
                        levelDatTemplate: try Self.levelDatTemplate(),
                        onProgress: progress,
                        checkCancelled: { try flag.check() })
                    try flag.check()
                    try output.write(to: destination, options: .atomic)
                case .structure:
                    let output = try MusicExporter.buildStructure(
                        song: song, opt: options,
                        onProgress: progress,
                        checkCancelled: { try flag.check() })
                    try flag.check()
                    try output.write(to: destination, options: .atomic)
                case .injectSave:
                    guard let saveURL else {
                        throw EngineError("没有选存档文件")
                    }
                    let size = (try? saveURL.resourceValues(
                        forKeys: [.fileSizeKey]).fileSize) ?? 0
                    if size > 1024 * 1024 * 1024 {
                        throw EngineError("存档太大了（超过 1GB），无法注入")
                    }
                    progress(0.02, "读取存档…")
                    let scoped = saveURL
                        .startAccessingSecurityScopedResource()
                    defer {
                        if scoped {
                            saveURL.stopAccessingSecurityScopedResource()
                        }
                    }
                    try MusicExporter.injectIntoSaveZipFile(
                        saveURL: saveURL, outputURL: destination,
                        song: song, opt: options,
                        onProgress: progress,
                        checkCancelled: { try flag.check() })
                }
                try flag.check()
                await MainActor.run {
                    guard let self else { return }
                    self.exportProgress = 1
                    self.status = "\(fileName) 已生成，在分享面板里存到「文件」或发给游戏。"
                    self.exportingLabel = nil
                    self.exportTask = nil
                    self.exportCancelFlag = nil
                    // 记录等分享真正完成才落盘（取消不记）；
                    // lastExport 只存路径供再次分享
                    self.pendingRecord = (
                        fileName: fileName,
                        kindLabel: "\(kind.label) · "
                            + "\(options.syntax.label)")
                    self.lastExport = WorkshopShareFile(url: destination)
                    self.lastExportSettingsKey = exportSettingsKey
                    self.shareFile = self.lastExport
                }
            } catch is CancellationError {
                await MainActor.run {
                    self?.status = "导出已取消"
                    self?.exportingLabel = nil
                    self?.exportTask = nil
                    self?.exportCancelFlag = nil
                }
            } catch {
                await MainActor.run {
                    self?.status = "导出失败：\(error.localizedDescription)"
                    self?.exportingLabel = nil
                    self?.exportTask = nil
                    self?.exportCancelFlag = nil
                }
            }
        }
    }

    func cancelExport() {
        exportCancelFlag?.cancel()
        exportTask?.cancel()
    }

    private nonisolated static func levelDatTemplate() throws -> Data {
        if let data = EmbeddedResources.data("level.dat") { return data }
        throw EngineError("内置 level.dat 模板缺失")
    }

}

struct WorkshopView: View {
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var engine: PlayerEngine
    @EnvironmentObject private var ui: UIState
    @Environment(\.colorScheme) private var scheme
    @StateObject private var store = WorkshopStore()
    /// nil = 跟随当前播放曲；非 nil = 在工坊里手动选的曲库曲目
    @State private var selectedSongID: String?

    private var pal: Palette { Palette(isDark: scheme == .dark) }

    private var effectiveSong: Song? {
        if let selectedSongID,
           let song = library.songs.first(where: { $0.id == selectedSongID }) {
            return song
        }
        return engine.currentSong
    }

    /// 工坊曲目与正在播放曲目是否同一首（混音台设置只属于播放曲，
    /// 选了别的曲不串上一首的混音设置）。
    private var sameSongAsPlaying: Bool {
        guard let song = effectiveSong else { return false }
        return engine.currentSong?.id == song.id
    }

    /// 混音台带入是否实际生效：默认关，须在 11 模块显式打开，
    /// 且工坊曲目即当前播放曲（同安卓，防静音/音量 0 静默带入
    /// 导致导出无声）。
    private var mixerApplies: Bool {
        store.applyMixer && sameSongAsPlaying
    }

    /// 通道音量归零轨数（带入会让这些声部无声，红色清单/拦截用）。
    private var mixerZeroVolumeCount: Int {
        engine.channelVolumes.values.filter { $0 <= 0.01 }.count
    }

    /// 带入异常：有静音/独奏/音量归零，导出会缺声部甚至无声。
    private var mixerAnomaly: Bool {
        !engine.mutedChannels.isEmpty || !engine.soloChannels.isEmpty
            || mixerZeroVolumeCount > 0
    }

    /// 按语法主推的导出格式（同安卓）：网易/跟随主推网易版世界
    /// zip，国际主推 .mcworld；其余格式折叠在「其他导出格式…」。
    private var primaryExportKind: WorkshopExportKind {
        store.commandStyle == .international ? .mcworld : .flatWorld
    }

    private var visibleExportKinds: [WorkshopExportKind] {
        store.showAllExports
            ? [primaryExportKind]
                + WorkshopExportKind.allCases.filter {
                    $0 != primaryExportKind
                }
            : [primaryExportKind]
    }

    private var effectiveMuted: Set<Int> {
        guard mixerApplies, let parsed = store.parsed else { return [] }
        var result = engine.mutedChannels
        if !engine.soloChannels.isEmpty {
            for info in parsed.channels
            where !engine.soloChannels.contains(info.channel) {
                result.insert(info.channel)
            }
        }
        return result
    }

    private var effectiveTranspose: Int {
        mixerApplies ? engine.transpose : 0
    }

    private var effectiveVolumes: [Int: Double] {
        mixerApplies
            ? engine.channelVolumes.mapValues { Double($0) } : [:]
    }

    private var estimateKey: String {
        let muted = effectiveMuted.sorted().map(String.init)
            .joined(separator: ",")
        let volumes = effectiveVolumes.keys.sorted()
            .map { "\($0)=\(effectiveVolumes[$0] ?? 1)" }
            .joined(separator: ",")
        let overrides = store.soundOverrides.keys.sorted()
            .map { "\($0)=\(store.soundOverrides[$0]?.rawValue ?? "")" }
            .joined(separator: ",")
        return "\(store.parsedSongID ?? "-")|\(store.parsed != nil)|"
            + "\(store.commandStyle.rawValue)|"
            + "\(store.layoutKind)|\(store.sideManual ? store.side : 0)|"
            + "\(muted)|\(effectiveTranspose)|\(volumes)|\(overrides)|"
            + "\(store.presetEnabled)|\(store.layerEnabled)|"
            + "\(store.layerSound.rawValue)|\(store.applyMixer)"
    }

    var body: some View {
        // 宽屏（≥640）两列模块、窄屏单列；GeometryReader 只取
        // 宽度判定列数，ScrollView 负责纵向滚动（高度不锁死）。
        GeometryReader { geo in
        ScrollViewReader { proxy in
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if geo.size.width >= 640 {
                    HStack(alignment: .top, spacing: 12) {
                        VStack(alignment: .leading, spacing: 12) {
                            songSection
                            if effectiveSong != nil {
                                syntaxSection
                                layoutSection
                                namePresetSection
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                        VStack(alignment: .leading, spacing: 12) {
                            if effectiveSong != nil {
                                channelsSection
                                mixerSection
                                layerSection
                                previewSection
                                simulatorSection
                                exportSection
                            }
                            recordsSection
                                .id("exportRecords")
                        }
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                    }
                } else {
                    songSection
                    if effectiveSong != nil {
                        syntaxSection
                        layoutSection
                        namePresetSection
                        channelsSection
                        mixerSection
                        layerSection
                        previewSection
                        simulatorSection
                        exportSection
                    }
                    recordsSection
                        .id("exportRecords")
                }
                if let status = store.status {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(status.hasPrefix("导出失败") ? pal.danger
                                  : status.hasPrefix("导出已取消")
                                      ? pal.faint : pal.green)
                            .frame(width: 6, height: 6)
                        Text(status)
                            .font(.system(size: 12))
                            .foregroundStyle(
                                status.hasPrefix("导出失败") ? pal.danger
                                    : status.hasPrefix("导出已取消")
                                        ? pal.secondary : pal.green)
                    }
                    .transition(.opacity)
                }
            }
            .padding(Layout.page)
            .padding(.bottom, 24)
            .frame(maxWidth: .infinity, alignment: .leading)
            .animation(.easeInOut(duration: 0.2), value: store.status)
        }
        .scrollDismissesKeyboard(.interactively)
        .onAppear { focusRecordsIfNeeded(proxy) }
        .onChange(of: ui.workshopFocusRecords) { _, _ in
            focusRecordsIfNeeded(proxy)
        }
        }
        }
        .keyboardDoneBar()
        .onAppear { store.load(song: effectiveSong) }
        .onChange(of: effectiveSong?.id) { _, _ in
            store.load(song: effectiveSong)
        }
        .task(id: estimateKey) {
            store.refreshEstimate(
                muted: effectiveMuted,
                transpose: effectiveTranspose,
                volumes: effectiveVolumes,
                syntax: store.commandStyle.resolve(isMcWorld: false))
        }
        .sheet(item: $store.shareFile) { file in
            WorkshopShareSheet(url: file.url) {
                store.shareCompleted()
            }
        }
    }

    // MARK: - 曲目

    private var songSection: some View {
        ModuleCard(number: "01", title: "曲目", pal: pal,
                   entranceIndex: 0) {
        if let song = effectiveSong {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "cube.box.fill")
                    .font(.system(size: 22))
                    .foregroundStyle(pal.accent)
                    .overlay(alignment: .topTrailing) {
                        if mixerApplies {
                            Circle().fill(pal.green)
                                .frame(width: 7, height: 7)
                                .offset(x: 3, y: -3)
                        }
                    }
                VStack(alignment: .leading, spacing: 3) {
                    Text(song.title)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(pal.text)
                        .lineLimit(2)
                    Text(song.subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(pal.secondary)
                    if let parsed = store.parsed {
                        let exported = parsed.channels.filter {
                            !effectiveMuted.contains($0.channel)
                        }.count
                        Text("声部 \(parsed.channels.count) 个 · 导出 \(exported) 个"
                             + (mixerApplies
                                ? "（静音/独奏/音量/移调跟随混音台）"
                                : sameSongAsPlaying
                                    ? "（混音台带入关，原样导出）"
                                    : "（非当前播放曲，原样导出）"))
                            .font(.system(size: 11))
                            .foregroundStyle(pal.secondary)
                    } else if store.isParsing {
                        Text("正在解析 MIDI…")
                            .font(.system(size: 11))
                            .foregroundStyle(pal.secondary)
                    } else if let parseError = store.parseError {
                        Text(parseError)
                            .font(.system(size: 11))
                            .foregroundStyle(pal.danger)
                    }
                }
                Spacer()
                songMenu
            }
            .padding(12)
            .background(pal.panelAlt,
                        in: RoundedRectangle(cornerRadius: 14))
        } else {
            Text("还没有选曲目：先在曲库播放一首，或从下面点选一首导出。")
                .font(.system(size: 12))
                .foregroundStyle(pal.secondary)
            if library.songs.isEmpty {
                Text("曲库是空的，用开始菜单或曲库窗口的「导入」添加 MIDI 文件。")
                    .font(.system(size: 12))
                    .foregroundStyle(pal.faint)
            } else {
                VStack(spacing: 0) {
                    ForEach(library.songs) { song in
                        Button {
                            selectedSongID = song.id
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "music.note")
                                    .foregroundStyle(pal.accent)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(song.title)
                                        .font(.system(size: 13))
                                        .foregroundStyle(pal.text)
                                        .lineLimit(1)
                                    Text(song.subtitle)
                                        .font(.system(size: 11))
                                        .foregroundStyle(pal.secondary)
                                }
                                Spacer()
                            }
                            .padding(.vertical, 8)
                            .padding(.horizontal, 10)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        if song.id != library.songs.last?.id {
                            Divider().overlay(pal.border)
                        }
                    }
                }
                .background(pal.panelAlt,
                            in: RoundedRectangle(cornerRadius: 14))
            }
        }
        }
    }

    private var songMenu: some View {
        Menu {
            Button {
                selectedSongID = nil
            } label: {
                Label("跟随当前播放",
                      systemImage: selectedSongID == nil
                          ? "checkmark" : "play.circle")
            }
            Divider()
            ForEach(library.songs) { song in
                Button {
                    selectedSongID = song.id
                } label: {
                    if selectedSongID == song.id {
                        Label(song.title, systemImage: "checkmark")
                    } else {
                        Text(song.title)
                    }
                }
            }
        } label: {
            Label("换一首", systemImage: "music.note.list")
                .font(.system(size: 12))
        }
        .buttonStyle(ChipButtonStyle(pal: pal))
        .fixedSize()
    }

    // MARK: - 声部与音色覆盖

    @ViewBuilder
    private var channelsSection: some View {
        if let parsed = store.parsed {
            ModuleCard(number: "05", title: "声部", pal: pal,
                       entranceIndex: 4) {
            VStack(alignment: .leading, spacing: 6) {
                Text("共 \(parsed.channels.count) 个声部 · "
                     + "\(parsed.notes.count) 个音符 · 点音色名可切换覆盖")
                    .font(.system(size: 11))
                    .foregroundStyle(pal.secondary)
                ForEach(parsed.channels, id: \.channel) { ch in
                    HStack(spacing: 8) {
                        Text("通道 \(ch.channel + 1)")
                            .font(.system(size: 12))
                            .foregroundStyle(pal.secondary)
                            .keyText()
                            .frame(width: 56, alignment: .leading)
                        Menu {
                            ForEach(Sound.allCases, id: \.rawValue) { sound in
                                Button {
                                    if sound == ch.defaultSound {
                                        store.soundOverrides[ch.channel] = nil
                                    } else {
                                        store.soundOverrides[ch.channel] =
                                            sound
                                    }
                                } label: {
                                    if (store.soundOverrides[ch.channel]
                                            ?? ch.defaultSound) == sound {
                                        Label(sound.label,
                                              systemImage: "checkmark")
                                    } else {
                                        Text(sound.label)
                                    }
                                }
                            }
                        } label: {
                            HStack(spacing: 4) {
                                if store.soundOverrides[ch.channel] != nil {
                                    Circle().fill(pal.green)
                                        .frame(width: 6, height: 6)
                                }
                                Text((store.soundOverrides[ch.channel]
                                        ?? ch.defaultSound).label)
                                    .font(.system(size: 12,
                                                  weight: store.soundOverrides[ch.channel] != nil
                                                      ? .semibold : .regular))
                                    .foregroundStyle(
                                        store.soundOverrides[ch.channel] != nil
                                            ? pal.green : pal.accent)
                            }
                        }
                        .frame(width: 84, alignment: .leading)
                        Text("\(ch.noteCount) 音符")
                            .font(.system(size: 12))
                            .foregroundStyle(pal.secondary)
                        Spacer()
                    }
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(store.soundOverrides[ch.channel] != nil
                                    ? pal.greenSoft : Color.clear,
                                in: RoundedRectangle(cornerRadius: 10))
                    .animation(.easeInOut(duration: 0.2),
                               value: store.soundOverrides[ch.channel])
                }
            }
            }
        }
    }

    // MARK: - 命令语法（独立模块：新旧二选一醒目，切换即落盘；
    // 决定结构/注入与样例，两种世界格式各固定语法、08 明说）

    private var syntaxSection: some View {
        ModuleCard(number: "02", title: "命令语法", pal: pal,
                   entranceIndex: 1) {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                syntaxCard(
                    style: .netease, badge: "旧",
                    title: "网易旧语法",
                    subtitle: "网易版 / 同内核版本",
                    snippet: "execute @a ~ ~1.62 ~ playsound …")
                syntaxCard(
                    style: .international, badge: "新",
                    title: "国际新语法",
                    subtitle: "国际基岩新版",
                    snippet: "execute as @a at @s … run playsound …")
            }
            // 第三项：跟随格式（小行，不抢二选一的视觉权重）
            Button {
                store.commandStyle = .follow
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: store.commandStyle == .follow
                          ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 14))
                        .foregroundStyle(store.commandStyle == .follow
                                         ? pal.green : pal.faint)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("跟随格式（自动）")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(pal.text)
                        Text("结构/注入用网易旧语法；网易世界固定网易、.mcworld 固定国际")
                            .font(.system(size: 11))
                            .foregroundStyle(pal.secondary)
                    }
                    Spacer()
                }
                .padding(.horizontal, 12).padding(.vertical, 9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(pal.glassFill,
                            in: RoundedRectangle(cornerRadius: 16,
                                                style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16,
                                          style: .continuous)
                    .stroke(store.commandStyle == .follow
                            ? pal.borderStrong : pal.border, lineWidth: 1))
                .contentShape(Rectangle())
            }
            .buttonStyle(PressScaleButtonStyle())
            .accessibilityAddTraits(store.commandStyle == .follow
                                    ? .isSelected : [])
            HStack(alignment: .top, spacing: 6) {
                Circle().fill(pal.green)
                    .frame(width: 6, height: 6)
                    .padding(.top, 4)
                Text(store.commandStyle.detail)
                    .font(.system(size: 11))
                    .foregroundStyle(pal.secondary)
            }
        }
        .animation(.snappy(duration: 0.22), value: store.commandStyle)
        }
    }

    /// 语法大卡：选中 = accent 填充（白/黑）+ 对勾，未选 = 玻璃底。
    private func syntaxCard(style: CommandStyle, badge: String,
                            title: String, subtitle: String,
                            snippet: String) -> some View {
        let selected = store.commandStyle == style
        return Button {
            store.commandStyle = style
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(badge)
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(selected ? pal.accent : pal.text)
                        .frame(width: 20, height: 20)
                        .background(selected ? pal.onAccent : pal.panelAlt,
                                    in: Circle())
                    Spacer()
                    if selected {
                        Image(systemName: "checkmark")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(pal.onAccent)
                    }
                }
                Text(title)
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(selected ? pal.onAccent : pal.text)
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(selected
                                     ? pal.onAccent.opacity(0.75)
                                     : pal.secondary)
                Text(snippet)
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(selected
                                     ? pal.onAccent.opacity(0.65)
                                     : pal.faint)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
            .padding(12)
            .frame(maxWidth: .infinity, minHeight: 104,
                   alignment: .topLeading)
            .background(selected ? pal.accent : pal.glassFill,
                        in: RoundedRectangle(cornerRadius: 20,
                                            style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(selected ? Color.clear : pal.border, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleButtonStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    // MARK: - 布局与占地

    private var layoutSection: some View {
        ModuleCard(number: "03", title: "布局与占地", pal: pal,
                   entranceIndex: 2) {
        VStack(alignment: .leading, spacing: 10) {
            sectionLabel("摆放")
            CapsuleTabs(
                options: [(.dense, "紧凑满铺"), (.spiral, "螺旋")],
                selection: $store.layoutKind, pal: pal)
            Text(store.layoutKind == .dense
                 ? "每层填满、层末升格反向，占地小、塔更矮。"
                 : "螺旋上升塔，默认 8×8、外观好看；长曲自动"
                    + "放大边长，塔高不超过 "
                    + "\(MusicExporter.maxTowerHeight) 格，"
                    + "不会超高失败。手动边长太小时导出也会自动放大。")
                .font(.system(size: 11))
                .foregroundStyle(pal.secondary)

            HStack {
                Text("占地边长 \(store.side)×\(store.side)"
                     + (store.sideManual ? "（手动）" : "（自动）"))
                    .font(.system(size: 12))
                    .foregroundStyle(pal.secondary)
                Spacer()
                Text("自动")
                    .font(.system(size: 11))
                    .foregroundStyle(pal.secondary)
                Toggle("自动", isOn: Binding(
                    get: { !store.sideManual },
                    set: { if $0 { store.sideManual = false } }))
                    .labelsHidden()
                    .tint(pal.green)
            }
            Slider(
                value: Binding(
                    get: { Double(store.side) },
                    set: { newValue in
                        store.side = min(max(32, store.side), max(8,
                            Int((newValue / 2).rounded()) * 2))
                        store.sideManual = true
                    }),
                // 长曲自动边长可超过 32，滑杆范围跟随实际边长
                in: 8...Double(max(32, store.side)), step: 2)
                .tint(pal.accent)
        }
        }
    }

    private var namePresetSection: some View {
        ModuleCard(number: "04", title: "名称与预置", pal: pal,
                   entranceIndex: 3) {
        VStack(alignment: .leading, spacing: 10) {
            sectionLabel("名称")
            TextField(effectiveSong?.title ?? "歌名", text: $store.title)
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
                .submitLabel(.next)
            TextField("结构名", text: $store.structureName)
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
                .submitLabel(.done)
            Text("歌名留空用曲目标题；结构名是结构方块里加载用的名字，"
                 + "默认 \(WorkshopStore.defaultStructureName)。")
                .font(.system(size: 11))
                .foregroundStyle(pal.secondary)

            sectionLabel("背包预置方块")
            Toggle("导出世界时预置隐藏方块到背包",
                   isOn: $store.presetEnabled)
                .font(.system(size: 12))
                .tint(pal.green)
            if store.presetEnabled {
                Picker("方块", selection: $store.presetBlockId) {
                    ForEach(InventoryPreset.hiddenBlocks) { block in
                        Text(block.label).tag(block.id)
                    }
                }
                .pickerStyle(.menu)
                Stepper("背包格 \(store.presetSlot)（0-8 快捷栏）",
                        value: $store.presetSlot, in: 0...35)
                    .font(.system(size: 12))
                Stepper("数量 \(store.presetCount)",
                        value: $store.presetCount, in: 1...64)
                    .font(.system(size: 12))
            }
        }
        }
    }

    // MARK: - 混音台带入（默认关、显式开、红色清单、一键关，
    // 行为同安卓 04 模块；iOS 编号沿现有体系顺延 11，
    // 避免与 04 名称与预置撞号）

    private var mixerSection: some View {
        ModuleCard(number: "11", title: "混音台带入", pal: pal,
                   entranceIndex: 5) {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 8) {
                Button {
                    store.applyMixer.toggle()
                } label: {
                    Text(store.applyMixer
                         ? "带入：开（点此关）" : "带入：关")
                        .font(.system(size: 12,
                                      weight: store.applyMixer
                                          ? .semibold : .regular))
                        .foregroundStyle(store.applyMixer
                                         ? pal.onAccent : pal.text)
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .background(store.applyMixer
                                        ? pal.accent : pal.glassFill,
                                    in: Capsule())
                        .overlay(Capsule().stroke(pal.border,
                                                  lineWidth: 1))
                        .contentShape(Capsule())
                }
                .buttonStyle(PressScaleButtonStyle())
                .disabled(store.exportingLabel != nil)
                .accessibilityAddTraits(store.applyMixer
                                        ? .isSelected : [])
                Text(mixerDetailText)
                    .font(.system(size: 12))
                    .foregroundStyle(pal.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if mixerApplies, mixerAnomaly {
                Text("⚠ 带入会让导出缺声部："
                     + "静音 \(engine.mutedChannels.count) 轨"
                     + " · 独奏 \(engine.soloChannels.count) 轨"
                     + " · 音量归零 \(mixerZeroVolumeCount) 轨。"
                     + "不要就点上方关掉。")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(pal.danger)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: store.applyMixer)
        }
    }

    private var mixerDetailText: String {
        if effectiveSong == nil {
            return "选曲后可带入混音台设置。"
        }
        if !sameSongAsPlaying {
            return "混音台设置属于正在播放的曲目，"
                + "工坊曲目与播放曲目一致时才带入。"
        }
        if !store.applyMixer {
            return "导出不带混音台设置（原曲全声部）。"
        }
        var parts: [String] = []
        if !engine.mutedChannels.isEmpty {
            parts.append("静音 \(engine.mutedChannels.count) 轨")
        }
        if !engine.soloChannels.isEmpty {
            parts.append("独奏 \(engine.soloChannels.count) 轨")
        }
        let volumeCount = engine.channelVolumes.values
            .filter { $0 != 1 }.count
        if volumeCount > 0 {
            parts.append("音量调整 \(volumeCount) 轨")
        }
        if engine.transpose != 0 {
            parts.append("移调 "
                         + "\(engine.transpose > 0 ? "+" : "")"
                         + "\(engine.transpose)")
        }
        return parts.isEmpty
            ? "混音台无调整，导出与原曲一致。"
            : "将带入：" + parts.joined(separator: " · ")
    }

    // MARK: - 多音色叠加

    private var layerSection: some View {
        ModuleCard(number: "06", title: "多音色叠加", pal: pal,
                   entranceIndex: 5) {
        VStack(alignment: .leading, spacing: 10) {
            Toggle("非鼓音符额外叠加一层音色",
                   isOn: $store.layerEnabled)
                .font(.system(size: 12))
                .tint(pal.green)
            sectionLabel("叠加音色")
            CapsuleTabs(
                options: [Sound.harp, .bell, .guitar, .bass, .flute]
                    .map { ($0, $0.label) },
                selection: $store.layerSound, pal: pal)
                .disabled(!store.layerEnabled)
                .opacity(store.layerEnabled ? 1 : 0.45)
            Text("开启后每个非鼓音符再叠一条所选音色（与原音色相同"
                 + "时不重复，鼓不叠加），两条音量各除以 √2 分摊，"
                 + "总响度基本不变；命令数随之增加，见下方估算。")
                .font(.system(size: 11))
                .foregroundStyle(pal.secondary)
            if store.layerEnabled, let estimate = store.estimate {
                Text(layerEstimateText(estimate))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(pal.green)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: store.layerEnabled)
        }
    }

    private func layerEstimateText(_ estimate: Estimate) -> String {
        let base = estimate.baseEvents
        let events = estimate.events
        guard base > 0 else {
            return "叠加后命令 \(events) 条（叠加前 \(base) 条）"
        }
        let percent = Double(events - base) / Double(base) * 100
        return "叠加后命令 \(events) 条（叠加前 \(base) 条，"
            + String(format: "+%.1f%%", percent) + "）"
    }

    // MARK: - 结构预览（等距塔 + 估算统计 + 命令样例，原估算模块并入）

    private var previewSection: some View {
        ModuleCard(number: "07", title: "结构预览", pal: pal,
                   entranceIndex: 6) {
        VStack(alignment: .leading, spacing: 10) {
            WorkshopTowerPreview(
                estimate: store.estimate,
                side: store.estimate?.sizeX ?? store.side,
                layout: store.layoutKind,
                layerEnabled: store.layerEnabled, pal: pal)
            if let estimate = store.estimate {
                HStack(spacing: 8) {
                    previewStat("\(estimate.sizeY) 层", "塔高")
                    previewStat("\(estimate.sizeX)×\(estimate.sizeZ)",
                                "占地")
                    previewStat("\(estimate.events)", "命令条数")
                    previewStat("\(estimate.blocks)", "命令方块")
                }
                Text((store.layoutKind == .spiral ? "螺旋" : "紧凑满铺")
                     + " · 边长 \(estimate.sizeX)"
                     + (store.layerEnabled ? " · 叠加开" : " · 叠加关")
                     + " · 同刻叠音自动合并防爆音"
                     + (store.isEstimating ? " · 估算更新中…" : ""))
                    .font(.system(size: 11))
                    .foregroundStyle(pal.secondary)
                if estimate.sizeY >= MusicExporter.towerHeightWarn {
                    Text("⚠ 塔高 \(estimate.sizeY)/"
                         + "\(MusicExporter.maxTowerHeight) 格接近上限："
                         + "长曲已自动放大边长到 \(estimate.sizeX)，"
                         + "导出不会超高失败；进游戏放置时塔顶别"
                         + "超过世界高度。")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(pal.danger)
                }
            } else if let estimateError = store.estimateError {
                // 估算失败与无命令严格区分（同安卓）
                Text("估算失败：\(estimateError)（不是无命令，"
                     + "换布局/边长重试）")
                    .font(.system(size: 12))
                    .foregroundStyle(pal.danger)
            } else {
                Text(store.isParsing ? "解析中，完成后显示塔形、方块数与尺寸"
                     : store.isEstimating ? "估算中…"
                     : "选曲解析后显示塔形预览")
                    .font(.system(size: 12))
                    .foregroundStyle(pal.secondary)
            }

            HStack(spacing: 8) {
                sectionLabel("命令样例（结构/注入同款语法）")
                Spacer()
                Text(store.commandStyle.resolve(isMcWorld: false).label)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(pal.onAccent)
                    .padding(.horizontal, 9).padding(.vertical, 3)
                    .background(pal.accent, in: Capsule())
            }
            if store.commandPreview.isEmpty {
                Text(store.estimateError != nil
                     ? "估算失败，样例暂不可用（不是无命令）。"
                     : "解析完成后显示 gamerule + 前 5 条真实命令，"
                        + "切换语法立刻变化。")
                    .font(.system(size: 11))
                    .foregroundStyle(pal.faint)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(store.commandPreview.enumerated()),
                            id: \.offset) { index, command in
                        HStack(alignment: .top, spacing: 8) {
                            Text("\(index + 1)")
                                .font(.system(size: 10, weight: .bold,
                                              design: .monospaced))
                                .foregroundStyle(pal.faint)
                                .frame(width: 14, alignment: .trailing)
                                .padding(.top, 1)
                            Text(command)
                                .font(.system(size: 10.5,
                                              design: .monospaced))
                                .foregroundStyle(pal.text)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity,
                                       alignment: .leading)
                        }
                        .padding(.horizontal, 10).padding(.vertical, 7)
                        .background(pal.panelAlt,
                                    in: RoundedRectangle(cornerRadius: 10))
                    }
                }
                Text("样例语法："
                     + store.commandStyle.resolve(isMcWorld: false).label
                     + "，与结构文件/注入副本导出同款；网易 zip 固定"
                     + "网易旧语法、.mcworld 固定国际新语法，不随样例。"
                     + (store.commandStyle == .international
                        ? "⚠ 此语法导到网易版会无声。" : "")
                     + "切换语法/音色/叠加后实时刷新。")
                    .font(.system(size: 11))
                    .foregroundStyle(pal.secondary)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: store.estimate?.sizeY)
        .animation(.easeInOut(duration: 0.2),
                   value: store.commandPreview)
        }
    }

    private func previewStat(_ value: String, _ label: String) -> some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(pal.text)
                .lineLimit(1).minimumScaleFactor(0.7)
            Text(label)
                .font(.system(size: 10)).tracking(1)
                .foregroundStyle(pal.faint)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .background(pal.panelAlt,
                    in: RoundedRectangle(cornerRadius: 12))
    }

    // MARK: - MC 模拟器（10 号模块，宽窄屏都在结构预览后；
    // 数据由 store 与估算同批构建，语法跟随选择）

    private var simulatorSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            McSimulatorModule(simulation: store.simulation,
                              resetKey: estimateKey, pal: pal,
                              entranceIndex: 7)
            // 3D 第一人称漫游（26.4.2）：与模拟器同 simulation
            McSimulator3DModule(simulation: store.simulation,
                                resetKey: estimateKey, pal: pal,
                                entranceIndex: 8)
        }
    }

    // MARK: - 导出（按语法主推一种、其余折叠，同安卓）

    private var exportSection: some View {
        ModuleCard(number: "08", title: "导出", pal: pal,
                   entranceIndex: 7) {
        VStack(alignment: .leading, spacing: 10) {
            if let exportingLabel = store.exportingLabel {
                VStack(alignment: .leading, spacing: 6) {
                    Text(exportingLabel)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(pal.text)
                    GradientProgressBar(
                        fraction: Double(store.exportProgress), pal: pal,
                        height: 8)
                    HStack {
                        Text(store.exportStage)
                            .font(.system(size: 11))
                            .foregroundStyle(pal.secondary)
                        Spacer()
                        Text("\(Int(store.exportProgress * 100))%")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(pal.green)
                            .contentTransition(.numericText())
                    }
                    Button(role: .destructive) {
                        store.cancelExport()
                    } label: {
                        Label("取消导出", systemImage: "xmark.circle")
                    }
                    .buttonStyle(ChipButtonStyle(pal: pal, danger: true))
                }
                .padding(12)
                .background(pal.panelAlt,
                            in: RoundedRectangle(cornerRadius: 14))
            } else {
                Text(store.commandStyle == .international
                     ? "当前国际新语法：主推国际版 .mcworld；"
                         + "网易版导入国际语法会无声，别导错。"
                     : store.commandStyle == .follow
                         ? "当前跟随格式（结构/注入用网易旧语法）："
                             + "主推网易版世界 zip，"
                             + "导入网易版按按钮即播。"
                         : "当前网易旧语法：主推网易版世界 zip，"
                             + "导入网易版按按钮即播。")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(pal.text)
                if store.commandStyle == .international {
                    Text("⚠ 当前国际新语法：结构文件/注入副本导到"
                         + "网易版会无声，点它们会先警告确认；网易版"
                         + "请回 02 模块改网易旧语法。")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(pal.danger)
                }
                if !store.showAllExports {
                    Text("其他格式（结构文件/注入存档副本等）在下方"
                         + "「其他导出格式…」里展开。注入副本：选解密"
                         + "存档 zip（只读、原存档不动）→ 生成副本 → "
                         + "在分享面板另存。")
                        .font(.system(size: 11))
                        .foregroundStyle(pal.secondary)
                }
                ForEach(visibleExportKinds) { kind in
                    Button {
                        if (kind == .structure || kind == .injectSave),
                           store.commandStyle == .international,
                           !store.intlSyntaxConfirmed {
                            // 先警告再选文件，避免选完存档才被拦
                            store.intlSyntaxConfirmed = true
                            store.status = "警告：当前是国际新语法，"
                                + "导出的"
                                + (kind == .structure
                                   ? "结构文件" : "注入副本")
                                + "在网易版里会无声。只在新版国际基岩"
                                + "用才继续，再点一次该按钮确认；"
                                + "网易版请回 02 模块改网易旧语法。"
                        } else if store.interceptMixerExport(
                            applies: mixerApplies,
                            mutedCount: engine.mutedChannels.count,
                            soloCount: engine.soloChannels.count,
                            zeroVolumeCount: mixerZeroVolumeCount) {
                            // 混音台异常首次拦截：只警告不导出，
                            // 注入也在选文件前拦，免得选完重选
                        } else if kind == .injectSave {
                            // 注入存档：先选解密存档 zip（副本只读，
                            // 生成注入副本另存），选完自动开导，
                            // 与安卓流程一致。
                            if store.parsed == nil {
                                store.status =
                                    "导出失败：先选一首曲目并等解析完成，再注入存档"
                            } else if store.exportingLabel != nil {
                                store.status =
                                    "正在导出，等当前导出完成后再注入存档"
                            } else {
                                let types = [UTType.zip]
                                    + [UTType(filenameExtension: "mcworld")]
                                        .compactMap { $0 }
                                DocumentPicker.shared.present(
                                    types: types, allowsMultiple: false
                                ) { result in
                                    switch result {
                                    case .success(let urls):
                                        guard let url = urls.first
                                        else { return }
                                        store.export(
                                            kind: kind,
                                            songTitle:
                                                effectiveSong?.title ?? "",
                                            muted: effectiveMuted,
                                            transpose: effectiveTranspose,
                                            volumes: effectiveVolumes,
                                            mixerApplies: mixerApplies,
                                            mixerMutedCount:
                                                engine.mutedChannels.count,
                                            mixerSoloCount:
                                                engine.soloChannels.count,
                                            mixerZeroVolumeCount:
                                                mixerZeroVolumeCount,
                                            saveURL: url)
                                    case .failure(let error):
                                        if (error as NSError).code
                                            != NSUserCancelledError {
                                            store.status =
                                                "导出失败：\(error.localizedDescription)"
                                        }
                                    }
                                }
                            }
                        } else {
                            store.export(
                                kind: kind,
                                songTitle: effectiveSong?.title ?? "",
                                muted: effectiveMuted,
                                transpose: effectiveTranspose,
                                volumes: effectiveVolumes,
                                mixerApplies: mixerApplies,
                                mixerMutedCount:
                                    engine.mutedChannels.count,
                                mixerSoloCount:
                                    engine.soloChannels.count,
                                mixerZeroVolumeCount:
                                    mixerZeroVolumeCount)
                        }
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: kind.icon)
                                .font(.system(size: 18))
                                .foregroundStyle(kind == primaryExportKind
                                                 ? pal.onAccent : pal.accent)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(kind.label)
                                    .font(.system(size: 13, weight: .semibold))
                                    .lineLimit(2)
                                    .minimumScaleFactor(0.85)
                                    .foregroundStyle(kind == primaryExportKind
                                                     ? pal.onAccent : pal.text)
                                Text(kind.detail(style: store.commandStyle))
                                    .font(.system(size: 11))
                                    .foregroundStyle(kind == primaryExportKind
                                                     ? pal.onAccent
                                                         .opacity(0.8)
                                                     : pal.secondary)
                                    .multilineTextAlignment(.leading)
                            }
                            Spacer()
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            kind == primaryExportKind
                                ? pal.playGreen : pal.glassFill,
                            in: RoundedRectangle(cornerRadius: 22,
                                                style: .continuous))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PressScaleButtonStyle())
                    // 未解析/估算中/估算失败/0 条命令时禁用导出，
                    // 四种状态下方文案严格区分（同安卓）。
                    .disabled(store.parsed == nil
                              || store.isEstimating
                              || store.estimateError != nil
                              || (store.estimate?.events ?? 0) == 0)
                    .opacity(store.parsed == nil
                             || store.isEstimating
                             || store.estimateError != nil
                             || (store.estimate?.events ?? 0) == 0
                             ? 0.5 : 1)
                }
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        store.showAllExports.toggle()
                    }
                } label: {
                    Label(store.showAllExports
                              ? "收起其他格式" : "其他导出格式…",
                          systemImage: store.showAllExports
                              ? "chevron.up" : "chevron.down")
                        .font(.system(size: 12))
                }
                .buttonStyle(ChipButtonStyle(pal: pal))
                .accessibilityAddTraits(store.showAllExports
                                        ? .isSelected : [])
                if let last = store.lastExport {
                    Button {
                        store.reshareLastExport()
                    } label: {
                        Label("分享刚导出的文件（\(last.url.lastPathComponent)）",
                              systemImage: "square.and.arrow.up")
                            .font(.system(size: 12))
                            .lineLimit(1)
                    }
                    .buttonStyle(ChipButtonStyle(pal: pal))
                }
                if store.parsed != nil, store.isEstimating {
                    Text("估算中，等估算完成再导出。")
                        .font(.system(size: 12))
                        .foregroundStyle(pal.secondary)
                } else if store.parsed != nil,
                          let estimateError = store.estimateError {
                    Text("估算失败：\(estimateError)（不是无命令，"
                         + "换布局/边长重试）")
                        .font(.system(size: 12))
                        .foregroundStyle(pal.danger)
                } else if store.parsed != nil,
                          let estimate = store.estimate,
                          estimate.events == 0 {
                    Text("当前没有可导出的命令：检查混音台静音/独奏"
                         + "是否把声部全关了（音量归零的音符不导出）。")
                        .font(.system(size: 12))
                        .foregroundStyle(pal.danger)
                }
                Text("分享面板里真正存/发出去才记导出记录，"
                     + "取消分享不记；改设置或换曲后上次文件失效。")
                    .font(.system(size: 11))
                    .foregroundStyle(pal.faint)
            }
        }
        .animation(.easeInOut(duration: 0.25),
                   value: store.exportingLabel != nil)
        .animation(.easeInOut(duration: 0.2),
                   value: store.showAllExports)
        }
    }

    /// 开始菜单「导出记录」磁贴：打开工坊后滚到记录区并清标志
    private func focusRecordsIfNeeded(_ proxy: ScrollViewProxy) {
        guard ui.workshopFocusRecords else { return }
        ui.workshopFocusRecords = false
        DispatchQueue.main.async {
            withAnimation(.easeInOut(duration: 0.3)) {
                proxy.scrollTo("exportRecords", anchor: .top)
            }
        }
    }

    private var recordsSection: some View {
        ModuleCard(number: "09", title: "导出记录", pal: pal,
                   entranceIndex: 8,
                   trailing: {
                       if !store.exportRecords.isEmpty {
                           Button("清空") { store.clearExportRecords() }
                               .font(.system(size: 11))
                               .foregroundStyle(pal.secondary)
                               .buttonStyle(.plain)
                       }
                   }) {
        VStack(alignment: .leading, spacing: 6) {
            if store.exportRecords.isEmpty {
                Text("还没有导出记录，分享保存成功后会记在这里（最近 20 条）。")
                    .font(.system(size: 11))
                    .foregroundStyle(pal.faint)
            } else {
                ForEach(store.exportRecords) { record in
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(pal.green)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(record.fileName)
                                .font(.system(size: 12))
                                .foregroundStyle(pal.text)
                                .lineLimit(2)
                                .minimumScaleFactor(0.85)
                            Text(record.kindLabel)
                                .font(.system(size: 10))
                                .foregroundStyle(pal.faint)
                                .lineLimit(1)
                        }
                        Spacer()
                        Text(record.date.formatted(
                            .dateTime.month().day().hour().minute()
                                .locale(Locale(identifier: "zh_CN"))))
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(pal.faint)
                            .fixedSize()
                    }
                    .padding(.vertical, 6)
                    .padding(.horizontal, 10)
                    .background(pal.panelAlt,
                                in: RoundedRectangle(cornerRadius: 10))
                    .transition(.opacity.combined(
                        with: .move(edge: .top)))
                }
            }
        }
        .animation(.snappy(duration: 0.3),
                   value: store.exportRecords.map(\.id))
        }
    }

    /// 模块内子标签：字距小标签，与 ModuleHeader 同体系降一级
    private func sectionLabel(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold))
            .tracking(1.5)
            .foregroundStyle(pal.secondary)
    }
}

/// 等距命令方块塔预览：随塔高/占地/命令数（填充率）/布局/叠加
/// 实时刷新。紧凑 = 逐层菱形板向上收分；螺旋 = 外圈螺旋点链升塔；
/// 叠加开时顶层绿点缀（状态色，不做绿框）。与安卓 WsTowerPreview 同口径。
private struct WorkshopTowerPreview: View {
    let estimate: Estimate?
    let side: Int
    let layout: LayoutKind
    let layerEnabled: Bool
    let pal: Palette

    var body: some View {
        Canvas { context, size in
            let cx = size.width / 2
            let baseY = size.height - 34
            let foot = min(size.width * 0.55, 170)
            let layers = estimate?.sizeY ?? 0
            let fill: Double = {
                guard let estimate, estimate.sizeY > 0 else { return 0 }
                let volume = max(1, estimate.sizeX * estimate.sizeY
                                 * estimate.sizeZ)
                return min(1, Double(estimate.blocks) / Double(volume))
            }()

            // 地面菱形网格（占地 side×side，抽稀防糊）
            let step = max(1, side / 8)
            var grid = Path()
            // 顶角出发两组等距线：u 沿右下边、v 沿左下边
            let topCorner = CGPoint(x: cx, y: baseY - foot / 4)
            for i in stride(from: 0, through: side, by: step) {
                let t = CGFloat(i) / CGFloat(max(1, side))
                grid.move(to: CGPoint(
                    x: topCorner.x + foot / 2 * t,
                    y: topCorner.y + foot / 4 * t))
                grid.addLine(to: CGPoint(
                    x: topCorner.x + foot / 2 * t - foot / 2,
                    y: topCorner.y + foot / 4 * t + foot / 4))
                grid.move(to: CGPoint(
                    x: topCorner.x - foot / 2 * t,
                    y: topCorner.y + foot / 4 * t))
                grid.addLine(to: CGPoint(
                    x: topCorner.x - foot / 2 * t + foot / 2,
                    y: topCorner.y + foot / 4 * t + foot / 4))
            }
            context.stroke(grid, with: .color(pal.border), lineWidth: 1)

            guard layers > 0 else { return }
            let layerH = min(13, (size.height - 72) / CGFloat(layers))
            // 抽稀绘制层板（塔很高时最多画约 48 板，高度仍按真实比例）
            let drawStep = max(1, layers / 48)
            var layer = 0
            while layer < layers {
                let y = baseY - layerH * CGFloat(layer + drawStep)
                let shrink = 1 - 0.16 * CGFloat(layer)
                    / CGFloat(max(1, layers))
                let w = foot * shrink
                var plate = Path()
                plate.move(to: CGPoint(x: cx, y: y - w / 4))
                plate.addLine(to: CGPoint(x: cx + w / 2, y: y))
                plate.addLine(to: CGPoint(x: cx, y: y + w / 4))
                plate.addLine(to: CGPoint(x: cx - w / 2, y: y))
                plate.closeSubpath()
                let isTop = layer + drawStep >= layers
                context.fill(
                    plate,
                    with: .color(isTop && layerEnabled
                                 ? pal.green.opacity(0.45)
                                 : pal.accent.opacity(0.08 + 0.28 * fill)))
                context.stroke(plate,
                               with: .color(pal.secondary.opacity(0.45)),
                               lineWidth: 1)
                layer += drawStep
            }
            // 四角竖边（前两角 + 顶面后角示意）
            let topY = baseY - layerH * CGFloat(layers)
            var edges = Path()
            for dx in [-foot / 2, foot / 2] {
                edges.move(to: CGPoint(x: cx + dx * 0.84, y: topY))
                edges.addLine(to: CGPoint(x: cx + dx, y: baseY))
            }
            edges.move(to: CGPoint(x: cx, y: topY - foot * 0.84 / 4))
            edges.addLine(to: CGPoint(x: cx, y: baseY - foot / 4))
            context.stroke(edges,
                           with: .color(pal.secondary.opacity(0.7)),
                           lineWidth: 1.2)

            if layout == .spiral {
                // 螺旋点链：绕塔外圈升到塔顶，一眼分清两种布局
                var dots = Path()
                let turns = max(1, layers / max(2, side))
                let points = min(72, max(12, turns * 16))
                for i in 0...points {
                    let t = CGFloat(i) / CGFloat(points)
                    let angle = t * CGFloat(turns) * 2 * .pi
                    let radius = foot * (0.52 - 0.08 * t)
                    let x = cx + cos(angle) * radius
                    let y = baseY - (baseY - topY) * t
                        + sin(angle) * radius / 4
                    dots.addEllipse(in: CGRect(x: x - 2, y: y - 2,
                                               width: 4, height: 4))
                }
                context.fill(dots, with: .color(pal.text.opacity(0.85)))
            }
            // 按钮点：塔脚前角（进游戏按它播放）
            let button = CGRect(x: cx - foot / 2 - 3, y: baseY - 3,
                                width: 6, height: 6)
            context.fill(Path(ellipseIn: button),
                         with: .color(pal.green))
        }
        .frame(maxWidth: .infinity)
        .frame(height: 168)
        .background(pal.glassFill,
                    in: RoundedRectangle(cornerRadius: 18,
                                        style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
            .stroke(pal.border, lineWidth: 1))
        .overlay {
            if estimate == nil {
                Text("选曲解析后显示塔形预览")
                    .font(.system(size: 12))
                    .foregroundStyle(pal.faint)
            }
        }
        .accessibilityLabel(estimate.map {
            "结构预览：塔高 \($0.sizeY) 层，占地 \($0.sizeX) 乘 \($0.sizeZ)，"
                + "命令 \($0.events) 条"
        } ?? "结构预览：尚未解析曲目")
    }
}
