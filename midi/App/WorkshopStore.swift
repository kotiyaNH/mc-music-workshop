import SwiftUI
import UIKit
import UniformTypeIdentifiers
// 模块化拆分：自 WorkshopView.swift 纯搬移，入口与逻辑不变。

enum WorkshopExportKind: String, CaseIterable, Identifiable {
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
struct WorkshopShareSheet: UIViewControllerRepresentable {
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
    /// 用户在 06 模块显式打开并看清带入清单；切换即重置异常确认。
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
            // 估算任务也要取消+代际作废，否则旧曲估算完成后
            // 把 estimate/simulation 写回已清空的工坊
            estimateTask?.cancel()
            estimateGeneration += 1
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
            + "或到 06 模块关掉带入。"
        return true
    }

    func export(kind: WorkshopExportKind, songTitle: String,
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
