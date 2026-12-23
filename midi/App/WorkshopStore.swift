import Combine
import SwiftUI
import UIKit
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
        if isCancelled { throw CancellationError() }
    }
    var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return cancelled
    }
}

/// 进度上报串行化：导出器可能多线程回调，节流状态加锁且
/// 分数单调不回退，主线程只收已节流的有序值。
private final class WorkshopProgressReporter {
    private let lock = NSLock()
    private var lastFraction: Float = -1
    private var lastStage = ""
    func shouldReport(fraction: Float, stage: String) -> Float? {
        lock.lock(); defer { lock.unlock() }
        let clamped = min(1, max(0, fraction))
        guard clamped >= lastFraction,
              stage != lastStage || clamped - lastFraction >= 0.005
                || clamped >= 1 else { return nil }
        lastFraction = clamped
        lastStage = stage
        return clamped
    }
}

// 导出记录模型与唯一写入方 ExportRecordStore 在 Stores.swift。

/// 状态条语义（颜色据此，不靠文案前缀猜）：警告/失败不再显绿。
enum WorkshopStatusKind {
    case info, success, warning, error, cancelled
}

struct WorkshopShareFile: Identifiable {
    let id = UUID()
    let url: URL
    /// 待记导出记录绑定在分享文件本身：分享面板打开期间换曲/
    /// 改设置使 lastExport 失效，也不丢这次真正分享的记录。
    var recordFileName: String?
    var recordKindLabel: String?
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
    /// 单例常驻：单页化后切页会销毁 WorkshopView，
    /// store 若随视图重建，选曲/解析/估算/导出设置全丢
    /// （真机「工坊全面异常」根因之一），故提升为常驻。
    static let shared = WorkshopStore()
    /// 工坊手选曲目（nil=跟随当前播放），随 store 常驻。
    @Published var selectedSongID: String?
    static let defaultStructureName = "mystructure:音乐"
    /// 解析上限（与安卓口径一致量级）：超限明确报错，不整读 OOM。
    static let maxMidiBytes = 64 * 1024 * 1024
    /// 导出命令方块上限（对齐安卓 checkLayoutLimits 150k）。
    static let maxExportBlocks = 150_000
    /// 注入存档上限 1GB。
    static let maxSaveBytes = 1024 * 1024 * 1024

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
            guard oldValue != commandStyle else { return }
            intlConfirmedKey = nil
            UserDefaults.standard.set(commandStyle.rawValue,
                                      forKey: "commandStyle")
            UserDefaults.standard.removeObject(
                forKey: "workshopCommandStyle")
            noteSettingsChanged()
        }
    }
    // 默认螺旋（同安卓：紧凑满铺实心结构糊）；已存选择尊重
    @Published var layoutKind: LayoutKind =
        UserDefaults.standard.object(forKey: "workshopLayoutSpiral")
            == nil || UserDefaults.standard.bool(
                forKey: "workshopLayoutSpiral")
            ? .spiral : .dense {
        didSet {
            guard oldValue != layoutKind else { return }
            UserDefaults.standard.set(layoutKind == .spiral,
                                      forKey: "workshopLayoutSpiral")
            noteSettingsChanged()
        }
    }
    /// 持久化边长读入即钳制（脏值 0/负/超大不进估算与滑杆）。
    @Published var side: Int = min(2048, max(8,
        UserDefaults.standard.object(forKey: "workshopSide") as? Int ?? 16)) {
        didSet {
            let clamped = min(2048, max(8, side))
            if clamped != side { side = clamped }
            UserDefaults.standard.set(side, forKey: "workshopSide")
            // 自动边长回填不算设置变化；手动改边长使在途导出作废
            if sideManual, oldValue != side { noteSettingsChanged() }
        }
    }
    @Published var sideManual: Bool =
        UserDefaults.standard.bool(forKey: "workshopSideManual") {
        didSet {
            guard oldValue != sideManual else { return }
            UserDefaults.standard.set(sideManual,
                                      forKey: "workshopSideManual")
            noteSettingsChanged()
        }
    }
    @Published var title: String = "" {
        didSet { if oldValue != title { noteSettingsChanged() } }
    }
    @Published var structureName: String =
        UserDefaults.standard.string(forKey: "workshopStructureName")
            ?? WorkshopStore.defaultStructureName {
        didSet {
            guard oldValue != structureName else { return }
            UserDefaults.standard.set(structureName,
                                      forKey: "workshopStructureName")
            noteSettingsChanged()
        }
    }
    /// 音色覆盖（通道 -> 音色），换曲清空。
    @Published var soundOverrides: [Int: Sound] = [:] {
        didSet { if oldValue != soundOverrides { noteSettingsChanged() } }
    }
    /// 多音色叠加（默认关，叠加音色默认铃铛，设置持久化）。
    @Published var layerEnabled: Bool =
        UserDefaults.standard.bool(forKey: "workshopLayerEnabled") {
        didSet {
            guard oldValue != layerEnabled else { return }
            UserDefaults.standard.set(layerEnabled,
                                      forKey: "workshopLayerEnabled")
            noteSettingsChanged()
        }
    }
    @Published var layerSound: Sound =
        Sound(rawValue: UserDefaults.standard.string(
            forKey: "workshopLayerSound") ?? "") ?? .bell {
        didSet {
            guard oldValue != layerSound else { return }
            UserDefaults.standard.set(layerSound.rawValue,
                                      forKey: "workshopLayerSound")
            if layerEnabled { noteSettingsChanged() }
        }
    }
    /// 背包预置方块（默认关，设置持久化）。
    @Published var presetEnabled: Bool =
        UserDefaults.standard.bool(forKey: "workshopPresetEnabled") {
        didSet {
            guard oldValue != presetEnabled else { return }
            UserDefaults.standard.set(presetEnabled,
                                      forKey: "workshopPresetEnabled")
            noteSettingsChanged()
        }
    }
    /// 非法持久化 blockId 回退默认（Picker 不出现无选中项）。
    @Published var presetBlockId: String = {
        let raw = UserDefaults.standard.string(
            forKey: "workshopPresetBlock") ?? ""
        return InventoryPreset.hiddenBlocks.contains { $0.id == raw }
            ? raw : "minecraft:structure_block"
    }() {
        didSet {
            guard oldValue != presetBlockId else { return }
            UserDefaults.standard.set(presetBlockId,
                                      forKey: "workshopPresetBlock")
            if presetEnabled { noteSettingsChanged() }
        }
    }
    @Published var presetSlot: Int = min(35, max(0,
        UserDefaults.standard.object(forKey: "workshopPresetSlot") as? Int
            ?? 0)) {
        didSet {
            let clamped = min(35, max(0, presetSlot))
            if clamped != presetSlot { presetSlot = clamped }
            UserDefaults.standard.set(presetSlot,
                                      forKey: "workshopPresetSlot")
            if presetEnabled, oldValue != presetSlot {
                noteSettingsChanged()
            }
        }
    }
    @Published var presetCount: Int = min(64, max(1,
        UserDefaults.standard.object(forKey: "workshopPresetCount") as? Int
            ?? 1)) {
        didSet {
            let clamped = min(64, max(1, presetCount))
            if clamped != presetCount { presetCount = clamped }
            UserDefaults.standard.set(presetCount,
                                      forKey: "workshopPresetCount")
            if presetEnabled, oldValue != presetCount {
                noteSettingsChanged()
            }
        }
    }
    /// 是否把混音台静音/独奏/音量/移调带入导出。默认关（同安卓）：
    /// 静音/通道音量 0 静默带入是导出无声的根因之一，要带入须
    /// 用户在 06 模块显式打开并看清带入清单；切换即重置异常确认。
    /// 会话级、不持久化、换曲自动关：「默认关防无声」不退化为
    /// 「曾经打开过」。旧持久化键一次性清除。
    @Published var applyMixer: Bool = {
        UserDefaults.standard.removeObject(forKey: "workshopApplyMixer")
        return false
    }() {
        didSet {
            guard oldValue != applyMixer else { return }
            mixerConfirmedKey = nil
            noteSettingsChanged()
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
    /// 已落记录的分享文件 id：同一文件重复分享不重复记。
    private var recordedShareIDs: Set<UUID> = []
    /// 防呆确认按 kind+设置指纹：确认过结构不放行注入，
    /// 确认后改任何设置（指纹变）须重新确认。
    private var intlConfirmedKey: String?
    private var mixerConfirmedKey: String?
    /// 设置页改命令语法通知订阅（init 里只订一次；
    /// AnyCancellable 随 store 释放自动取消，不重复订阅）。
    private var commandStyleObserver: AnyCancellable?
    private var estimateGeneration = 0
    private var parseGeneration = 0
    /// 解析失败的曲目 id：失败不自动反复重试，手动重试才重跑。
    private var parseFailedSongID: String?
    /// 在途导出快照：代际+曲目+设置指纹，完成回调复核，
    /// 导出中改曲/改设置即作废旧文件（不弹分享、不记记录）。
    private var exportGeneration = 0
    private var activeExportKey: String?
    private var exportStale = false

    // 导出执行状态
    @Published private(set) var exportingLabel: String?
    @Published private(set) var exportProgress: Float = 0
    @Published private(set) var exportStage: String = ""
    /// 取消已点、等导出器到检查点：按钮即时反馈不可重复点。
    @Published private(set) var exportCancelling = false
    @Published private(set) var status: String?
    @Published private(set) var statusKind: WorkshopStatusKind = .info

    func setStatus(_ text: String?, _ kind: WorkshopStatusKind = .info) {
        status = text
        statusKind = kind
    }

    /// 设置变化统一入口：上次导出失效；在途导出标记作废并
    /// 立即取消（完成回调再复核兜底，旧文件绝不弹出）。
    private func noteSettingsChanged() {
        invalidateLastExport()
        if exportingLabel != nil {
            exportStale = true
            exportCancelFlag?.cancel()
        }
    }
    @Published var shareFile: WorkshopShareFile?
    @Published private(set) var exportRecords: [WorkshopExportRecord] =
        ExportRecordStore.load()

    init() {
        // 设置页改命令语法后广播 .commandStyleDidChange：
        // 重读 UserDefaults 刷新（非法 raw 回退 .netease，
        // 与设置页/初始值口径一致）。值没变绝不赋值，
        // 免得 didSet 写回 + noteSettingsChanged 无谓作废
        // 在途导出；值真变才赋值，didSet 统一处理写回、
        // 清 intlConfirmedKey 与导出失效。
        commandStyleObserver = NotificationCenter.default
            .publisher(for: .commandStyleDidChange)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    let raw = UserDefaults.standard
                        .string(forKey: "commandStyle")
                    let style = raw.flatMap(
                        CommandStyle.init(rawValue:)) ?? .netease
                    guard style != self.commandStyle else { return }
                    self.commandStyle = style
                }
            }
        // 临时导出目录启动清扫：删一天前的孤儿（取消/失败/
        // 进程被杀留下的），近期的保留供再次分享。
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("WorkshopExports", isDirectory: true)
        let cutoff = Date().addingTimeInterval(-24 * 3600)
        let files = (try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: [.contentModificationDateKey]))
            ?? []
        for file in files {
            let modified = (try? file.resourceValues(
                forKeys: [.contentModificationDateKey])
                .contentModificationDate) ?? nil
            if let modified, modified < cutoff {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }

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
        // 禁用中的子项不入指纹：改了不误失效、也不误放行确认
        let presetText = presetEnabled
            ? "\(presetBlockId)|\(presetSlot)|\(presetCount)" : "-"
        let layerText = layerEnabled ? layerSound.rawValue : "-"
        return "\(parsedSongID ?? "-")|\(commandStyle.rawValue)|"
            + "\(layoutKind)|\(sideManual ? side : 0)|\(mutedText)|"
            + "\(transpose)|\(volumesText)|\(overridesText)|"
            + "\(presetText)|\(layerText)|"
            + "\(title)|\(structureName)"
    }

    private func invalidateLastExport() {
        // 失效文件顺手清理（分享面板正开着它时不删，免得
        // 面板里的文件被抽走；记录绑定在文件上不受影响）
        if let last = lastExport, shareFile?.id != last.id {
            try? FileManager.default.removeItem(at: last.url)
        }
        lastExport = nil
        lastExportSettingsKey = nil
    }

    /// 分享面板真正完成后才落导出记录（取消不记）；记录
    /// 绑定分享文件本身，面板期间换曲/改设置也不丢记录，
    /// 同一文件重复分享不重复记。
    func shareCompleted(_ file: WorkshopShareFile) {
        guard let fileName = file.recordFileName,
              let kindLabel = file.recordKindLabel,
              !recordedShareIDs.contains(file.id) else { return }
        recordedShareIDs.insert(file.id)
        recordExport(fileName: fileName, kindLabel: kindLabel)
    }

    /// 重新分享上次导出：文件已被系统清理则入口失效并明说。
    func reshareLastExport() {
        guard let last = lastExport else { return }
        guard FileManager.default.fileExists(atPath: last.url.path)
        else {
            invalidateLastExport()
            setStatus("分享失败：缓存文件已清理，请重新导出。", .error)
            return
        }
        shareFile = last
    }

    private var parseTask: Task<Void, Never>?
    private var parseCancelFlag: WorkshopCancelFlag?
    private var estimateTask: Task<Void, Never>?
    private var estimateCancelFlag: WorkshopCancelFlag?
    private var exportTask: Task<Void, Never>?
    private var exportCancelFlag: WorkshopCancelFlag?

    // MARK: - 解析当前选中曲

    func load(song: Song?, force: Bool = false) {
        guard let song else {
            parseTask?.cancel()
            parseCancelFlag?.cancel()
            parseGeneration += 1
            // 估算任务也要取消+代际作废，否则旧曲估算完成后
            // 把 estimate/simulation 写回已清空的工坊
            estimateTask?.cancel()
            estimateCancelFlag?.cancel()
            estimateGeneration += 1
            // 在途导出一并作废：完成回调不得弹旧曲文件
            cancelInFlightExport()
            parsed = nil
            parsedSongID = nil
            parseError = nil
            parseFailedSongID = nil
            estimate = nil
            estimateError = nil
            isEstimating = false
            commandPreview = []
            simulation = nil
            invalidateLastExport()
            intlConfirmedKey = nil
            mixerConfirmedKey = nil
            applyMixer = false
            isParsing = false
            setStatus(nil)
            return
        }
        if parsedSongID == song.id, !force {
            if parsed != nil || isParsing { return }
            // 解析失败不自动反复重试（每次进工坊重跑全量解析），
            // 界面「重试」按钮 force 重跑
            if parseFailedSongID == song.id { return }
        }
        parseTask?.cancel()
        parseCancelFlag?.cancel()
        estimateTask?.cancel()
        estimateCancelFlag?.cancel()
        estimateGeneration += 1
        // 换曲取消在途导出（播放自动切歌同样触发），旧文件
        // 完成回调复核代际后作废删除，绝不当当前结果弹出
        if parsedSongID != song.id { cancelInFlightExport() }
        title = ""
        soundOverrides = [:]
        parsed = nil
        estimate = nil
        estimateError = nil
        isEstimating = false
        commandPreview = []
        simulation = nil
        invalidateLastExport()
        intlConfirmedKey = nil
        mixerConfirmedKey = nil
        if parsedSongID != song.id { applyMixer = false }
        parseError = nil
        parseFailedSongID = nil
        parsedSongID = song.id
        isParsing = true
        setStatus(nil)
        parseGeneration += 1
        let generation = parseGeneration
        let flag = WorkshopCancelFlag()
        parseCancelFlag = flag
        let url = song.url
        let fileName = url.lastPathComponent
        parseTask = Task { [weak self] in
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    // 解析前大小守卫：超限明确报错，不整读 OOM；
                    // 查不到大小也按失败，不放行整读
                    let size = try url.resourceValues(
                        forKeys: [.fileSizeKey]).fileSize
                    guard let size else {
                        throw EngineError("无法读取 MIDI 文件大小，"
                            + "请重新导入该曲目")
                    }
                    guard size <= Self.maxMidiBytes else {
                        throw EngineError("MIDI 文件太大了（"
                            + "\(size / 1024 / 1024)MB，超过 64MB 上限），"
                            + "无法解析")
                    }
                    try flag.check()
                    let data = try Data(contentsOf: url)
                    guard data.count <= Self.maxMidiBytes else {
                        throw EngineError("MIDI 文件超过 64MB 上限，无法解析")
                    }
                    try flag.check()
                    return try MidiEngine.parse(data, fileName: fileName)
                }.value
                // 代际守卫（不只比 song.id）：A→B→A 往返时
                // 旧 A 解析结果不得回写
                guard let self, generation == self.parseGeneration,
                      self.parsedSongID == song.id else { return }
                self.parsed = result
                self.isParsing = false
            } catch is CancellationError {
                return
            } catch {
                guard let self, generation == self.parseGeneration,
                      self.parsedSongID == song.id else { return }
                self.parseError = "解析失败：\(error.localizedDescription)"
                self.parseFailedSongID = song.id
                self.isParsing = false
            }
        }
    }

    /// 换曲/清空时作废在途导出：标记 stale 并取消，完成/
    /// 取消回调据此删旧文件、不弹分享、不记记录。
    private func cancelInFlightExport() {
        guard exportingLabel != nil else { return }
        exportStale = true
        exportCancelFlag?.cancel()
    }

    // MARK: - 估算状态机（估算中/失败/就绪/无命令严格区分；
    // 螺旋长曲 autoSide 自动放大边长，塔高不超过上限）

    func refreshEstimate(muted: Set<Int>, transpose: Int,
                         volumes: [Int: Double], syntax: CommandSyntax) {
        // 设置已变：上次导出文件失效（指纹不一致才清，
        // 回到工坊重跑估算但设置没变时保留分享入口）
        let currentKey = settingsKey(muted: muted, transpose: transpose,
                                     volumes: volumes)
        if let key = lastExportSettingsKey, key != currentKey {
            invalidateLastExport()
        }
        // 混音台变化（静音/音量/移调）不走 store didSet，
        // 在这里与在途导出快照复核：不一致即作废旧导出
        if exportingLabel != nil, let active = activeExportKey,
           active != currentKey {
            exportStale = true
            exportCancelFlag?.cancel()
        }
        guard let song = parsed else {
            estimateTask?.cancel()
            estimateCancelFlag?.cancel()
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
        estimateCancelFlag?.cancel()
        let flag = WorkshopCancelFlag()
        estimateCancelFlag = flag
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
                try flag.check()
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
                try flag.check()
                let preview = MusicExporter.commandPreview(
                    song, options(chosenSide), limit: 5)
                // 模拟器与估算同批、同 options（语法跟随选择、
                // 边长用估算选定值）；构建失败只丢模拟，
                // 估算/样例照常交付，不互相拖垮。
                try flag.check()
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
            } catch is CancellationError {
                return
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
                              zeroVolumeCount: Int,
                              kind: WorkshopExportKind? = nil,
                              muted: Set<Int> = [],
                              transpose: Int = 0,
                              volumes: [Int: Double] = [:]) -> Bool {
        guard applies,
              mutedCount > 0 || soloCount > 0 || zeroVolumeCount > 0
        else { return false }
        // 确认绑定 kind+设置指纹：换格式或改设置后重新警告
        let key = "\(kind?.rawValue ?? "-")|"
            + settingsKey(muted: muted, transpose: transpose,
                          volumes: volumes)
        guard mixerConfirmedKey != key else { return false }
        mixerConfirmedKey = key
        setStatus("警告：混音台带入中（静音 \(mutedCount) 轨、"
            + "独奏 \(soloCount) 轨、音量归零 \(zeroVolumeCount) 轨），"
            + "导出的音乐会缺声部甚至无声。再点一次该导出按钮确认，"
            + "或到 06 模块关掉带入。", .warning)
        return true
    }

    /// 国际语法导结构/注入防呆：第一次点只警告，再点同一
    /// 格式且设置未变才放行（确认过结构不放行注入）。
    func interceptIntlSyntax(kind: WorkshopExportKind,
                             muted: Set<Int>, transpose: Int,
                             volumes: [Int: Double]) -> Bool {
        guard kind == .structure || kind == .injectSave,
              commandStyle == .international else { return false }
        let key = "\(kind.rawValue)|"
            + settingsKey(muted: muted, transpose: transpose,
                          volumes: volumes)
        guard intlConfirmedKey != key else { return false }
        intlConfirmedKey = key
        setStatus("警告：当前是国际新语法，导出的"
            + (kind == .structure ? "结构文件" : "注入副本")
            + "在网易版里会无声（语法不兼容）。只在新版国际"
            + "基岩用才继续；再点一次该导出按钮确认，或回 "
            + "02 模块改回网易旧语法。", .warning)
        return true
    }

    func export(kind: WorkshopExportKind, songTitle: String,
                muted: Set<Int>, transpose: Int, volumes: [Int: Double],
                mixerApplies: Bool = false, mixerMutedCount: Int = 0,
                mixerSoloCount: Int = 0, mixerZeroVolumeCount: Int = 0,
                saveURL: URL? = nil) {
        guard let song = parsed else {
            setStatus("请先选择一首曲目", .warning)
            return
        }
        if exportingLabel != nil { return }
        // 防呆：国际新语法导结构/注入（按 kind+指纹确认，
        // 注入在选文件前已拦截，这里兜底直达路径）
        if interceptIntlSyntax(kind: kind, muted: muted,
                               transpose: transpose, volumes: volumes) {
            return
        }
        // 混音台异常拦截兜底（视图已在选文件前拦过一轮，
        // 这里防直达路径；同 kind+指纹确认过才放行）
        if interceptMixerExport(
            applies: mixerApplies, mutedCount: mixerMutedCount,
            soloCount: mixerSoloCount,
            zeroVolumeCount: mixerZeroVolumeCount,
            kind: kind, muted: muted, transpose: transpose,
            volumes: volumes) {
            return
        }
        // 估算失败/估算中与无命令分开拦，不误报成没命令
        if let estimateError {
            setStatus("估算失败：\(estimateError)（不是无命令，"
                + "换布局/边长重试）", .error)
            return
        }
        if isEstimating || estimate == nil {
            setStatus("正在估算命令数，等估算完成再导出。", .warning)
            return
        }
        // 估算 0 条命令（声部全静音/独奏关完等）不导出空塔，
        // 界面按钮已禁用，这里再兜一层防注入选文件竞态。
        if let estimate, estimate.events == 0 {
            setStatus("当前没有可导出的命令：检查混音台静音/独奏"
                + "是否把声部全关了。", .warning)
            return
        }
        // 超限明确报错（对齐安卓 150k 块上限）：整包 Data
        // 驻内存的三格式不在超限时硬拼，避免 OOM 被杀无文案
        if let estimate, estimate.blocks > Self.maxExportBlocks {
            setStatus("导出失败：命令方块 \(estimate.blocks) 块超过 "
                + "\(Self.maxExportBlocks) 上限，请关叠加/静音部分声部"
                + "或换短一点的曲目。", .error)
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
        let exportSongID = parsedSongID
        invalidateLastExport()
        exportGeneration += 1
        let generation = exportGeneration
        activeExportKey = exportSettingsKey
        exportStale = false
        exportCancelling = false
        exportingLabel = "正在生成\(kind.label)…"
        exportProgress = 0
        exportStage = "准备导出…"
        // 世界格式固定语法与上方选择不同时明说，不改选择（同安卓）。
        if kind == .mcworld, commandStyle != .international {
            setStatus("本次 .mcworld 用国际新语法导出，"
                + "上方语法选择保持不变；网易版导入会无声。", .warning)
        } else if kind == .flatWorld, commandStyle == .international {
            setStatus("本次网易版世界用网易旧语法导出，"
                + "上方语法选择保持国际新语法不变。", .info)
        } else {
            setStatus(nil)
        }
        let flag = WorkshopCancelFlag()
        exportCancelFlag = flag
        // 落点先定（唯一文件名：同名重复导出/多窗口不互相
        // 覆盖，旧文件由失效清理/启动清扫回收）；文件名已
        // 净化，再校验落点确在导出目录内防穿越
        let exportDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("WorkshopExports", isDirectory: true)
        let uniqueName = (fileName as NSString).deletingPathExtension
            + "-\(UUID().uuidString.prefix(8))"
            + ((fileName as NSString).pathExtension.isEmpty
                ? "" : ".\((fileName as NSString).pathExtension)")
        let destination = exportDir.appendingPathComponent(uniqueName)
        guard destination.standardizedFileURL
                .deletingLastPathComponent()
                == exportDir.standardizedFileURL else {
            exportingLabel = nil
            activeExportKey = nil
            setStatus("导出失败：导出文件名不合法", .error)
            return
        }
        exportTask = Task.detached(priority: .userInitiated) { [weak self] in
            let reporter = WorkshopProgressReporter()
            let progress: ExportProgress = { fraction, stage in
                guard let clamped = reporter.shouldReport(
                    fraction: fraction, stage: stage) else { return }
                Task { @MainActor in
                    // 代际守卫：迟到进度不得写回已完成/已取消
                    // 或下一单导出的进度
                    guard let self,
                          generation == self.exportGeneration,
                          self.exportingLabel != nil else { return }
                    self.exportProgress = clamped
                    if !self.exportCancelling {
                        self.exportStage = stage
                    }
                }
            }
            do {
                // 分享文件后台写盘（detached 任务内），主线程
                // 只收路径；注入直接流式写到 destination，
                // 原存档只读、不整读进内存。
                try FileManager.default.createDirectory(
                    at: exportDir, withIntermediateDirectories: true)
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
                    // 先取得 security-scoped 访问权再查大小：
                    // 未授权时查不到大小按失败处理，1GB 守卫
                    // 不被 size=0 绕过
                    let scoped = saveURL
                        .startAccessingSecurityScopedResource()
                    defer {
                        if scoped {
                            saveURL.stopAccessingSecurityScopedResource()
                        }
                    }
                    let size = try saveURL.resourceValues(
                        forKeys: [.fileSizeKey]).fileSize
                    guard let size else {
                        throw EngineError("无法读取存档文件大小，"
                            + "请重新选择存档 zip")
                    }
                    if size > Self.maxSaveBytes {
                        throw EngineError("存档太大了（超过 1GB），无法注入")
                    }
                    progress(0.02, "读取存档…")
                    try MusicExporter.injectIntoSaveZipFile(
                        saveURL: saveURL, outputURL: destination,
                        song: song, opt: options,
                        onProgress: progress,
                        checkCancelled: { try flag.check() })
                }
                try flag.check()
                await MainActor.run {
                    guard let self,
                          generation == self.exportGeneration else {
                        // 已被新一单取代：删旧文件，不动新状态
                        try? FileManager.default
                            .removeItem(at: destination)
                        return
                    }
                    self.exportingLabel = nil
                    self.exportTask = nil
                    self.exportCancelFlag = nil
                    self.exportCancelling = false
                    self.activeExportKey = nil
                    // 完成复核快照：导出中改曲/改设置（stale
                    // 标记或曲目已变）→ 旧文件作废删除，不弹
                    // 分享、不记记录，与「换曲后上次文件失效」
                    // 的承诺一致
                    if self.exportStale
                        || self.parsedSongID != exportSongID {
                        self.exportStale = false
                        try? FileManager.default
                            .removeItem(at: destination)
                        self.setStatus("导出期间曲目或设置已变化，"
                            + "旧文件已作废，请按当前设置重新导出。",
                            .warning)
                        return
                    }
                    self.exportProgress = 1
                    self.setStatus("\(fileName) 已生成，在分享面板里存到「文件」或发给游戏。",
                                   .success)
                    // 记录绑定分享文件、等真正分享完成才落盘
                    // （取消不记）；lastExport 只存路径供再次分享
                    let share = WorkshopShareFile(
                        url: destination,
                        recordFileName: fileName,
                        recordKindLabel: "\(kind.label) · "
                            + "\(options.syntax.label)")
                    self.lastExport = share
                    self.lastExportSettingsKey = exportSettingsKey
                    self.shareFile = share
                }
            } catch is CancellationError {
                // 取消/作废不留孤儿文件（半成品一并删）
                try? FileManager.default.removeItem(at: destination)
                await MainActor.run {
                    guard let self,
                          generation == self.exportGeneration else { return }
                    let stale = self.exportStale
                    self.exportStale = false
                    self.exportingLabel = nil
                    self.exportTask = nil
                    self.exportCancelFlag = nil
                    self.exportCancelling = false
                    self.activeExportKey = nil
                    if stale {
                        self.setStatus("导出期间曲目或设置已变化，"
                            + "旧文件已作废，请按当前设置重新导出。",
                            .warning)
                    } else {
                        self.setStatus("导出已取消", .cancelled)
                    }
                }
            } catch {
                try? FileManager.default.removeItem(at: destination)
                await MainActor.run {
                    guard let self,
                          generation == self.exportGeneration else { return }
                    self.exportStale = false
                    self.exportingLabel = nil
                    self.exportTask = nil
                    self.exportCancelFlag = nil
                    self.exportCancelling = false
                    self.activeExportKey = nil
                    self.setStatus(
                        "导出失败：\(error.localizedDescription)", .error)
                }
            }
        }
    }

    func cancelExport() {
        guard exportingLabel != nil, !exportCancelling else { return }
        // 即时反馈：先置「取消中」，等导出器到检查点收尾
        exportCancelling = true
        exportStage = "正在取消…"
        exportCancelFlag?.cancel()
        exportTask?.cancel()
    }

    private nonisolated static func levelDatTemplate() throws -> Data {
        if let data = EmbeddedResources.data("level.dat") { return data }
        throw EngineError("内置 level.dat 模板缺失")
    }

}
