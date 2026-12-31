import Combine
import Foundation

/// 工坊 UI 会话层：选曲、声部、语法三档、布局、估算/预览、
/// 警告再点继续、异步导出/注入、导出记录。
/// 常驻单例，切页不丢状态。底层变换/导出全走
/// WCEngine / WCExporter / WCInjector，本层只管状态与调度。
@MainActor
final class WCWorkshopSession: ObservableObject {
    static let shared = WCWorkshopSession()

    // MARK: 选曲与声部

    @Published private(set) var song: WCSong? {
        didSet { refreshDerived() }
    }
    @Published var mutedChannels: Set<Int> = [] {
        didSet { refreshDerived() }
    }
    @Published var soundOverrides: [Int: WCSound] = [:] {
        didSet { refreshDerived() }
    }
    @Published var channelVolumes: [Int: Double] = [:] {
        didSet { refreshDerived() }
    }
    @Published var transpose: Int = 0 {
        didSet { refreshDerived() }
    }
    @Published var layerEnabled: Bool = false {
        didSet { refreshDerived() }
    }
    @Published var layerSound: WCSound = .bell {
        didSet { if layerEnabled { refreshDerived() } }
    }
    /// 带入混音台设置开关：常驻单例，切页/重进工坊不丢
    /// （曾是 WorkshopUI 的 @State，页面销毁即重置为关，
    /// 但 session 里已带入的静音/音量还在，开关与实际脱节）。
    @Published var applyMixer = false
    /// 混音带入前的手动声部快照（常驻 session，页面销毁
    /// 不丢）：关带入/播放曲目切走时恢复，防混音残留进
    /// 导出、也防手动设置被带入覆盖后找不回。UI 维护。
    var preMixerSnapshot: (muted: Set<Int>,
                           volumes: [Int: Double],
                           transpose: Int)?

    // MARK: 语法 / 布局 / 标题

    /// 三档语法，持久化键与旧版一致（commandStyle）。
    @Published var commandStyle: WCCommandStyle = {
        let raw = UserDefaults.standard.string(forKey: "commandStyle")
        return raw.flatMap(WCCommandStyle.init(rawValue:)) ?? .netease
    }() {
        didSet {
            guard oldValue != commandStyle else { return }
            UserDefaults.standard.set(commandStyle.rawValue,
                                      forKey: "commandStyle")
            confirmedWarningKey = nil
            refreshDerived()
        }
    }
    /// 输出存档加密状态，持久化（saveEncryption）；
    /// 注入时默认跟随进来状态（probe 回填），用户
    /// 手动改过则按手动选择（见 userSetSaveEncryption）。
    /// 结构文件不适用。
    private var suppressWarningReset = false

    @Published var saveEncryption: WCSaveEncryption = {
        let raw = UserDefaults.standard
            .string(forKey: "saveEncryption")
        return raw.flatMap(WCSaveEncryption.init(rawValue:))
            ?? .decrypted
    }() {
        didSet {
            guard oldValue != saveEncryption else { return }
            UserDefaults.standard.set(saveEncryption.rawValue,
                                      forKey: "saveEncryption")
            if !suppressWarningReset {
                confirmedWarningKey = nil
            }
        }
    }
    /// 用户是否手动改过加密选择：改过则注入 probe
    /// 不回填覆盖；注入用掉后复位，下次注入重新跟随
    /// 进来状态。持久化防重启后手动锁定丢失（对齐
    /// 安卓 workshop_save_encryption_explicit）。
    @Published private(set) var saveEncryptionUserEdited: Bool =
        UserDefaults.standard.bool(
            forKey: "saveEncryptionUserEdited") {
        didSet {
            UserDefaults.standard.set(
                saveEncryptionUserEdited,
                forKey: "saveEncryptionUserEdited")
        }
    }

    /// UI 手动选择加密状态（与 probe 回填区分）。
    func userSetSaveEncryption(_ value: WCSaveEncryption) {
        saveEncryptionUserEdited = true
        saveEncryption = value
    }

    /// 注入 probe 回填默认选择：进来加密默认加密、
    /// 明文默认明文；用户手动改过则不覆盖。
    /// 不清空已确认的语法警告，避免用户选完文件后被重复拦截。
    /// 返回实际生效的选择。
    @discardableResult
    func applyProbedSaveEncryption(
        _ incoming: WCSaveEncryption
    ) -> WCSaveEncryption {
        if !saveEncryptionUserEdited {
            suppressWarningReset = true
            defer { suppressWarningReset = false }
            saveEncryption = incoming
        }
        return saveEncryption
    }

    @Published var layout: WCLayout = .spiral {
        didSet { refreshDerived() }
    }
    @Published var side: Int = 16 {
        didSet { if !autoSide { refreshDerived() } }
    }
    @Published var autoSide: Bool = true {
        didSet { refreshDerived() }
    }
    @Published var title: String = "" {
        didSet {
            if !commandNameEdited {
                commandName = WCMcFolder.functionName(
                    outputName: title.isEmpty
                        ? (song?.title ?? "") : title)
            }
            refreshDerived()
        }
    }
    /// 自定义指令名：未设置时随曲名自动填
    /// 净化名；用户改过后原样用作 /function
    /// 名（不加哈希）。删到空允许且不回填
    /// 默认（27.8.42）：空状态持久化（区分
    /// 未设置与已清空），生成时空走默认函数
    /// 名（options commandName=""），输入框
    /// 保持空。edited 含已清空，改曲名不回填。
    @Published var commandName: String = ""
    private(set) var commandNameEdited = false
    var commandNameError: String? {
        guard commandNameEdited,
              !commandName.trimmingCharacters(
                in: .whitespacesAndNewlines).isEmpty
        else { return nil }
        return WCMcFolder.customCommandNameError(
            commandName)
    }
    /// 生成时实际自定义名：空/未改 = nil，
    /// 调用方用默认函数名，不回填输入框。
    var effectiveCustomCommandName: String? {
        guard commandNameEdited else { return nil }
        let trimmed = commandName.trimmingCharacters(
            in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
    /// 生成前强制重读 store 单源：曲库面板
    /// 填名只写 TrackCommandStore 时，同曲
    /// session 旧名不得冒充参数（审计根因：
    /// loadEffective 早退不重选曲，名字没进
    /// options → playsound 哈希）。saved 含
    /// ""（已清空）一律采纳。
    func refreshCommandNameFromStore() {
        guard let song,
              let saved = TrackCommandStore.get(song.id)
        else { return }
        if !commandNameEdited || commandName != saved {
            commandNameEdited = true
            commandName = saved
        }
    }
    func setCommandName(_ value: String) {
        confirmedWarningKey = nil
        commandName = value
        commandNameEdited = true
        guard let song else { return }
        if value.trimmingCharacters(
            in: .whitespacesAndNewlines).isEmpty {
            // 已清空落盘为 ""，与未设置（无键）区分
            TrackCommandStore.set("", for: song.id)
        } else if WCMcFolder.customCommandNameError(
            value) == nil {
            // 只落盘合法值：非法名不落盘
            TrackCommandStore.set(value, for: song.id)
        }
    }
    /// 每桶行数（27.8.25/27.8.33）：默认自动
    /// 建议——未手动改过时跟随当前歌曲/批量/
    /// 曲库按复杂度算出的建议档，换歌自动换
    /// 档；拖滑杆/点档位转手动固定，点「自动
    /// 建议」回到自动。手动标记持久化；无曲目
    /// 时占位 4000。滑杆 10...9000（含极限档）。
    @Published var bucketLineCap: Int = {
        let saved = UserDefaults.standard
            .integer(forKey: "bucketLineCap")
        return saved == 0
            ? WCMcFolder.recommendedBucketLineCap
            : min(max(saved, 10), 9000)
    }() {
        didSet {
            UserDefaults.standard.set(
                bucketLineCap, forKey: "bucketLineCap")
            confirmedWarningKey = nil
        }
    }
    @Published var bucketLineCapManual: Bool =
        UserDefaults.standard.bool(
            forKey: "bucketLineCapManual") {
        didSet {
            UserDefaults.standard.set(
                bucketLineCapManual,
                forKey: "bucketLineCapManual")
        }
    }
    /// 拆分 mode（27.8.42 三档智能+自定义）：
    /// fewer 更少文件 / balanced 均衡 /
    /// lighter 更轻每tick / custom 文本框。
    /// 持久化 bucketSplitMode；旧 bucketLineCapManual
    /// 迁移：手动=true → custom（保原 cap），
    /// 否则 balanced。manual 标记与 custom 同步
    /// 保留给旧口径读取。
    enum SplitMode: String, CaseIterable {
        case fewer, balanced, lighter, custom
        var label: String {
            switch self {
            case .fewer: return "更少文件"
            case .balanced: return "均衡"
            case .lighter: return "更轻每tick"
            case .custom: return "自定义"
            }
        }
    }
    @Published var splitMode: SplitMode = {
        let raw = UserDefaults.standard.string(
            forKey: "bucketSplitMode")
        if let raw, let mode = SplitMode(rawValue: raw) {
            return mode
        }
        // 迁移：旧手动固定 → custom，否则均衡
        return UserDefaults.standard.bool(
            forKey: "bucketLineCapManual")
            ? .custom : .balanced
    }() {
        didSet {
            UserDefaults.standard.set(
                splitMode.rawValue,
                forKey: "bucketSplitMode")
            let manual = splitMode == .custom
            if bucketLineCapManual != manual {
                bucketLineCapManual = manual
            }
            confirmedWarningKey = nil
        }
    }
    /// 选智能档并立即取该档 cap。
    func setSplitMode(_ mode: SplitMode, cap: Int) {
        splitMode = mode
        bucketLineCap = min(max(cap, 10), 9000)
    }
    /// 自定义文本框提交（10...9000 钳制）。
    func setBucketLineCapManual(_ value: Int) {
        splitMode = .custom
        bucketLineCap = min(max(value, 10), 9000)
    }
    /// 回到均衡并立即取建议档。
    func useRecommendedBucketLineCap(_ cap: Int) {
        splitMode = .balanced
        bucketLineCap = cap
    }
    /// 智能档跟随当前曲/批量/曲库复杂度：
    /// custom 不动；三档按约束法重算 cap
    /// （换歌/换勾选时 UI 调用，0 音不应用）。
    func applySplitStats(noteCount: Int,
                         durationTicks: Int,
                         tickCounts: [Int] = []) {
        guard splitMode != .custom, noteCount > 0
        else { return }
        let tiers = WCMcFolder.splitTiers(
            noteCount: noteCount,
            durationTicks: durationTicks,
            tickCounts: tickCounts)
        let cap: Int
        switch splitMode {
        case .fewer: cap = tiers.fewer.cap
        case .balanced: cap = tiers.balanced.cap
        case .lighter: cap = tiers.lighter.cap
        case .custom: return
        }
        if bucketLineCap != cap {
            bucketLineCap = cap
        }
    }
    /// 兼容旧调用：均衡口径跟随建议档。
    func applyRecommendedBucketLineCap(_ cap: Int) {
        if splitMode == .balanced,
           bucketLineCap != cap {
            bucketLineCap = cap
        }
    }
    /// 塔生成坐标（27.8.27）：默认出生点附近，
    /// 自定义 XYZ 为塔占地最小角。
    @Published var towerOriginCustom = false {
        didSet { confirmedWarningKey = nil }
    }
    @Published var towerX = 0 {
        didSet { confirmedWarningKey = nil }
    }
    @Published var towerY = 10 {
        didSet { confirmedWarningKey = nil }
    }
    @Published var towerZ = 4 {
        didSet { confirmedWarningKey = nil }
    }
    @Published var structureName: String = "mystructure:音乐" {
        didSet { refreshDerived() }
    }
    /// 预置方块不影响估算/预览：改它绝不 refreshDerived，
    /// 否则 estimate 置空重算、顶部统计塌陷，整卡漂移。
    @Published var inventoryPreset = WCInventoryPreset()

    // MARK: 派生状态（估算/预览/样例）

    @Published private(set) var estimate: WCEstimate?
    @Published private(set) var preview: WCPreview?
    @Published private(set) var previewError: String?
    @Published private(set) var commandPreview: [String] = []

    // MARK: 导出状态

    enum StatusKind { case info, success, warning, error, cancelled }
    @Published private(set) var status: String?
    @Published private(set) var statusKind: StatusKind = .info
    @Published private(set) var isExporting = false
    @Published private(set) var exportProgress: Double = 0
    @Published private(set) var exportStage: String = ""
    @Published private(set) var lastReceipt: WCReceipt?
    /// 生成时参数指纹（单首/批量共用）：完成卡
    /// 只在真正影响产物的参数变化时标过期。
    @Published private(set) var lastReceiptFingerprint: String?

    /// 完成卡参数是否已过期。批量由 UI 按当前勾选
    /// 用同一 builder 重算后传入；单首在这里按
    /// 当前 options 重算。
    func receiptParamsStale(
        kind: WCExportKind,
        currentBatchFingerprint: String? = nil
    ) -> Bool {
        guard let stored = lastReceiptFingerprint else {
            return false
        }
        if let currentBatchFingerprint {
            return currentBatchFingerprint != stored
        }
        return options(for: kind).receiptFingerprint(
            kind: kind, songID: song?.id ?? "") != stored
    }
    @Published private(set) var exportRecords: [WCExportRecord] =
        WCExportRecordStore.load()

    private var cancelToken: WCCancelToken?
    private var exportTask: Task<Void, Never>?
    /// 导出代际：runExport 递增并捕获，cancelExport 再
    /// 递增作废。已取消/已被换曲作废的导出即使后台跑完
    /// 拿到回执，也绝不写 lastReceipt/状态/弹分享；
    /// 物理任务的完成回调仍负责复位 isExporting（单飞，
    /// 新导出须等旧任务真正收尾，防双份 150k 内存叠加）。
    private var exportGeneration = 0
    private var activeExportGeneration = 0
    /// 警告确认指纹：同 kind+同设置再点才放行，改设置重警告。
    private var confirmedWarningKey: String?
    private var derivedGeneration = 0
    private var derivedTask: Task<Void, Never>?
    private var isSelecting = false

    init() {
        // mode 迁移落盘 + manual 标记同步
        UserDefaults.standard.set(
            splitMode.rawValue,
            forKey: "bucketSplitMode")
        bucketLineCapManual = splitMode == .custom
    }

    // MARK: 选曲

    /// 选曲（nil 清空）。换曲清声部覆盖与上次回执，
    /// 标题默认跟随曲名（用户改过则保留由 UI 决定，
    /// 这里直接跟随新曲，避免导出旧曲名）。
    func select(song newSong: WCSong?) {
        cancelExport()
        isSelecting = true
        mutedChannels = []
        soundOverrides = [:]
        channelVolumes = [:]
        transpose = 0
        preMixerSnapshot = nil
        lastReceipt = nil
        lastReceiptFingerprint = nil
        confirmedWarningKey = nil
        title = newSong?.title ?? ""
        if let newSong,
           let saved = TrackCommandStore.get(newSong.id) {
            // saved 可为 ""（已清空）：不回填默认
            commandNameEdited = true
            commandName = saved
        } else {
            commandNameEdited = false
            commandName = WCMcFolder.functionName(
                outputName: title)
        }
        isSelecting = false
        song = newSong
        setStatus(nil)
    }

    var channels: [WCChannel] { song?.channels ?? [] }

    func toggleMute(channel: Int) {
        if mutedChannels.contains(channel) {
            mutedChannels.remove(channel)
        } else {
            mutedChannels.insert(channel)
        }
    }

    func setSound(_ sound: WCSound?, channel: Int) {
        if let sound {
            soundOverrides[channel] = sound
        } else {
            soundOverrides.removeValue(forKey: channel)
        }
    }

    func setVolume(_ volume: Double, channel: Int) {
        // NaN 会被钳成 0 静音并触发整轮估算重算
        guard volume.isFinite else { return }
        channelVolumes[channel] = min(max(volume, 0), 1)
    }

    // MARK: 选项组装

    /// 按 kind 解析实际语法的选项（注入的最终语法
    /// 由 WCInjector 按探测再解析，这里给建议口径预览）。
    func options(for kind: WCExportKind) -> WCOptions {
        WCOptions(
            title: title.isEmpty ? (song?.title ?? "音乐") : title,
            commandName: effectiveCustomCommandName ?? "",
            structureName: structureName.isEmpty
                ? "mystructure:音乐" : structureName,
            layout: layout, side: side, autoSide: autoSide,
            mutedChannels: mutedChannels,
            soundOverrides: soundOverrides,
            transpose: transpose, speed: 1.0,
            channelVolumes: channelVolumes,
            syntax: commandStyle.resolve(
                suggested: kind.suggestedSyntax),
            inventoryPreset: inventoryPreset,
            layerEnabled: layerEnabled, layerSound: layerSound,
            saveEncryption: saveEncryption,
            bucketLineCap: bucketLineCap,
            towerOriginCustom: towerOriginCustom,
            towerX: towerX, towerY: towerY,
            towerZ: towerZ)
    }

    /// 实时预览音符：与注入/导出同一批
    /// effectiveNotes（移调/静音/音色/叠加/音量
    /// 全跟随当前参数），改参数再点预览即新效果。
    func gamePreviewNotes() -> [WCNote] {
        guard let song else { return [] }
        return WCEngine.effectiveNotes(
            song, options(for: .functionPack))
    }

    /// 预览/估算口径选项（结构建议语法，与导出同源）。
    private var previewOptions: WCOptions { options(for: .structure) }

    private func refreshDerived() {
        if isSelecting { return }
        derivedGeneration += 1
        let generation = derivedGeneration
        guard let song else {
            derivedTask?.cancel()
            estimate = nil
            preview = nil
            previewError = nil
            commandPreview = []
            return
        }
        let opt = previewOptions
        // 旧估算/预览立即失效：重算完成前不显示过期数字，
        // 导出守卫也不会拿旧 estimate 放行/拦截。
        estimate = nil
        preview = nil
        previewError = nil
        commandPreview = []
        // 防抖 200ms：标题逐字输入/音量滑杆拖动曾每步触发
        // 一整轮估算+预览+样例全曲计算，后台任务叠排队烧
        // CPU 与内存。取消未启动的旧任务，只算最后一次；
        // 代际守卫仍防已启动的旧结果写回。
        derivedTask?.cancel()
        derivedTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 200_000_000)
            guard !Task.isCancelled else { return }
            // 单遍同源：估算/预览/样例共用同一批 effectiveNotes
            //（超限不建预览的口径在 WCEngine.derived 内）。
            let result = await Task.detached(
                priority: .userInitiated
            ) { () -> (WCEstimate, WCPreview?, [String]) in
                let derived = WCEngine.derived(song, opt)
                return (derived.estimate, derived.preview,
                        derived.samples)
            }.value
            guard let self,
                  generation == self.derivedGeneration else {
                return
            }
            self.estimate = result.0
            self.preview = result.1
            self.previewError = result.1 == nil
                ? (result.0.limitError ?? "预览生成失败") : nil
            self.commandPreview = result.2
        }
    }

    func setStatus(_ text: String?, _ kind: StatusKind = .info) {
        status = text
        statusKind = kind
    }

    // MARK: 警告再点继续

    /// 语法不匹配警告拦截：第一次点返回 true 并展示警告，
    /// 同 kind+同设置再点返回 false 放行。自动档永不拦。
    func interceptSyntaxWarning(
        kind: WCExportKind, context: String? = nil
    ) -> Bool {
        guard let warning = commandStyle.mismatchWarning(
            suggested: kind.suggestedSyntax,
            targetLabel: kind.label) else { return false }
        // 批量须带批次身份：旧版只认单选曲 id，
        // 单首确认过的警告会带到另一批批量上，
        // 换了勾选也不再提醒语法不匹配。
        let parts = [kind.rawValue, commandStyle.rawValue,
                     context ?? song?.id ?? "-"]
        let key = parts.joined(separator: "|")
        guard confirmedWarningKey != key else { return false }
        confirmedWarningKey = key
        setStatus(warning, .warning)
        return true
    }

    // MARK: 导出 / 注入

    /// 导出 flatWorld/structure/mcworld 到 destination。
    /// 先过警告拦截与估算守卫，再后台执行；
    /// 成功 lastReceipt 为真回执，UI 据此弹分享。
    /// 分享真正完成后再调 markShared(receipt) 落记录。
    func export(kind: WCExportKind, destination: URL) {
        refreshCommandNameFromStore()
        guard let song else {
            setStatus("请先选择一首曲目", .warning)
            return
        }
        guard kind != .injectSave,
              kind != .injectFunctionSave,
              kind != .batchInjectFunctionSave else {
            setStatus("注入存档请先选择存档文件", .warning)
            return
        }
        if isExporting { return }
        if kind.isFunctionKind, let commandNameError {
            setStatus(commandNameError, .error); return
        }
        if interceptSyntaxWarning(kind: kind) { return }
        guard let estimate else {
            setStatus("正在估算命令数，等估算完成再导出。", .warning)
            return
        }
        if !kind.isFunctionKind,
           let limitError = estimate.limitError {
            setStatus(limitError, .error)
            return
        }
        guard (kind.isFunctionKind
                ? estimate.functionEvents
                : estimate.events) > 0 else {
            setStatus("当前没有可导出的命令：检查声部静音"
                + "是否把声部全关了。", .warning)
            return
        }
        let opt = options(for: kind)
        let fileName = kind == .functionPack
            && !opt.commandName.isEmpty
            ? opt.commandName + ".mcpack"
            : kind.fileName(
                base: WCEngine.sanitizeFileBase(
                    opt.title, fallback: "音乐"),
                syntax: opt.syntax)
        runExport(fingerprint: opt.receiptFingerprint(
            kind: kind, songID: song.id)) {
            token, progress in
            try WCExporter.exportToFile(
                kind: kind, song: song, opt: opt,
                destination: destination, fileName: fileName,
                onProgress: progress, cancel: token)
        }
    }

    /// 注入存档副本。saveURL 为选择器给的沙盒副本。
    /// outputExtension 保持进来扩展名（.mcworld 进
    /// .mcworld 出，其余 .zip）。
    func inject(saveURL: URL, destination: URL,
                outputExtension: String = "zip",
                kind: WCExportKind = .injectSave) {
        refreshCommandNameFromStore()
        guard let song else {
            setStatus("请先选择一首曲目", .warning)
            return
        }
        if isExporting { return }
        if kind.isFunctionKind, let commandNameError {
            setStatus(commandNameError, .error); return
        }
        if interceptSyntaxWarning(kind: kind) { return }
        // 与 export 同守卫：旧版注入不查估算，超 150k/体积
        // 也直冲注入器先建全量命令串才拦截，内存峰值正是
        // 上限要防的。估算未就绪同样先等，不假放行。
        guard let estimate else {
            setStatus("正在估算命令数，等估算完成再注入。", .warning)
            return
        }
        if !kind.isFunctionKind,
           let limitError = estimate.limitError {
            setStatus(limitError, .error)
            return
        }
        guard (kind.isFunctionKind
                ? estimate.functionEvents
                : estimate.events) > 0 else {
            setStatus("当前没有可导出的命令：检查声部静音"
                + "是否把声部全关了。", .warning)
            return
        }
        let opt = options(for: kind)
        // 手动选择等注入真正成功才消费（见 runExport
        // onSuccess）：取消/失败后重试同一存档时，
        // probe 不能把手动选择覆盖回进来状态。
        let ext = outputExtension.lowercased() == "mcworld"
            ? "mcworld" : "zip"
        let base = WCEngine.sanitizeFileBase(
            saveURL.deletingPathExtension().lastPathComponent,
            fallback: "存档")
        // 文件名语法以回执实际语法为准，这里先按建议口径，
        // 注入完成后 UI 用 receipt.fileName 展示。
        let style = commandStyle
        runExport(
            fingerprint: opt.receiptFingerprint(
                kind: kind, songID: song.id),
            onSuccess: { [weak self] in
                self?.saveEncryptionUserEdited = false
            }) { token, progress in
            let receipt = kind == .injectFunctionSave
                ? try WCInjector.injectFunction(
                    saveURL: saveURL, outputURL: destination,
                    song: song, opt: opt, commandStyle: style,
                    fileName: "",
                    onProgress: progress, cancel: token)
                : try WCInjector.inject(
                    saveURL: saveURL, outputURL: destination,
                    song: song, opt: opt, commandStyle: style,
                    fileName: "", onProgress: progress,
                    cancel: token)
            var named = receipt
            let zipName = kind.fileName(
                base: base, syntax: receipt.syntax)
            named.fileName = ext == "zip" ? zipName
                : String(zipName.dropLast(4)) + ".mcworld"
            return named
        }
    }


    /// 07 批量注入存档：items 已解析好，每首各自
    /// title/commandName/bucketLineCap 在 opt 内。
    func injectBatch(
        saveURL: URL, destination: URL,
        items: [(song: WCSong, opt: WCOptions)],
        outputExtension: String = "zip"
    ) {
        if isExporting { return }
        guard items.count >= 2 else {
            setStatus("07 批量注入至少勾选 2 首歌", .warning)
            return
        }
        for item in items where !item.opt.commandName.isEmpty {
            if let error = WCMcFolder
                .customCommandNameError(item.opt.commandName) {
                setStatus("《\(item.opt.title)》\(error)", .error)
                return
            }
        }
        if interceptSyntaxWarning(
            kind: .batchInjectFunctionSave,
            context: items.map(\.song.id)
                .joined(separator: ",")) { return }
        let ext = outputExtension.lowercased() == "mcworld"
            ? "mcworld" : "zip"
        let base = WCEngine.sanitizeFileBase(
            saveURL.deletingPathExtension().lastPathComponent,
            fallback: "存档")
        let style = commandStyle
        let fingerprint = WCOptions.batchReceiptFingerprint(
            kind: .batchInjectFunctionSave,
            entries: items.map {
                "\($0.song.id)\u{1e}\($0.opt.title)"
                    + "\u{1e}\($0.opt.commandName)"
            },
            shared: items[0].opt)
        runExport(
            fingerprint: fingerprint,
            onSuccess: { [weak self] in
                self?.saveEncryptionUserEdited = false
            }) { token, progress in
            let receipt = try WCInjector.injectFunctionBatch(
                saveURL: saveURL, outputURL: destination,
                items: items, commandStyle: style,
                fileName: "", onProgress: progress,
                cancel: token)
            var named = receipt
            let zipName = WCExportKind
                .batchInjectFunctionSave.fileName(
                    base: base, syntax: receipt.syntax)
            named.fileName = ext == "zip" ? zipName
                : String(zipName.dropLast(4)) + ".mcworld"
            return named
        }
    }


    /// 塔批量注入：勾多首一次注入同一存档副本，
    /// 每首结构名/坐标/背包格自动错开。
    func injectTowerBatch(
        saveURL: URL, destination: URL,
        items: [(song: WCSong, opt: WCOptions)],
        outputExtension: String = "zip"
    ) {
        if isExporting { return }
        guard items.count >= 2 else {
            setStatus("塔批量注入至少勾选 2 首歌", .warning)
            return
        }
        if interceptSyntaxWarning(
            kind: .injectSave,
            context: "tower-batch:" + items.map(\.song.id)
                .joined(separator: ",")) { return }
        let ext = outputExtension.lowercased() == "mcworld"
            ? "mcworld" : "zip"
        let base = WCEngine.sanitizeFileBase(
            saveURL.deletingPathExtension().lastPathComponent,
            fallback: "存档")
        let style = commandStyle
        let fingerprint = WCOptions.batchReceiptFingerprint(
            kind: .injectSave,
            entries: items.map {
                "\($0.song.id)\u{1e}\($0.opt.title)\u{1e}"
            },
            shared: items[0].opt)
        runExport(
            fingerprint: fingerprint,
            onSuccess: { [weak self] in
                self?.saveEncryptionUserEdited = false
            }) { token, progress in
            let receipt = try WCInjector.injectTowerBatch(
                saveURL: saveURL, outputURL: destination,
                items: items, commandStyle: style,
                fileName: "", onProgress: progress,
                cancel: token)
            var named = receipt
            let zipName = WCExportKind.injectSave.fileName(
                base: base, syntax: receipt.syntax)
            named.fileName = ext == "zip" ? zipName
                : String(zipName.dropLast(4)) + ".mcworld"
            return named
        }
    }

    /// 批量结构导出：items 已解析，每首各自 title，
    /// 声部/移调按原曲（调用方已清混音设置）。
    func exportBatchStructure(
        items: [(song: WCSong, opt: WCOptions)],
        destination: URL, fileName: String
    ) {
        if isExporting { return }
        guard items.count >= 2 else {
            setStatus("批量结构至少勾选 2 首歌", .warning)
            return
        }
        if interceptSyntaxWarning(
            kind: .structure,
            context: "batch:" + items.map(\.song.id)
                .joined(separator: ",")) { return }
        let fingerprint = WCOptions.batchReceiptFingerprint(
            kind: .structure,
            entries: items.map {
                "\($0.song.id)\u{1e}\($0.opt.title)\u{1e}"
            },
            shared: items[0].opt)
        runExport(fingerprint: fingerprint) {
            token, progress in
            try WCExporter.exportBatchStructureToFile(
                items: items, destination: destination,
                fileName: fileName, onProgress: progress,
                cancel: token)
        }
    }

    private func runExport(
        fingerprint: String? = nil,
        onSuccess: @escaping @MainActor () -> Void = {},
        _ work: @escaping @Sendable (
            WCCancelToken, @escaping WCProgress
        ) throws -> WCReceipt
    ) {
        let token = WCCancelToken()
        cancelToken = token
        exportGeneration += 1
        let generation = exportGeneration
        activeExportGeneration = generation
        isExporting = true
        exportProgress = 0
        exportStage = "准备导出…"
        setStatus(nil)
        exportTask = Task.detached(priority: .userInitiated) {
            [weak self] in
            let progress: WCProgress = { fraction, stage in
                Task { @MainActor in
                    // 旧代际的迟到进度不得覆盖新导出/取消态
                    guard let self, self.isExporting,
                          generation == self.exportGeneration
                    else { return }
                    self.exportProgress = min(max(fraction, 0), 1)
                    self.exportStage = stage
                }
            }
            do {
                let receipt = try work(token, progress)
                await MainActor.run {
                    self?.finishExport(generation: generation) {
                        session in
                        onSuccess()
                        session.exportProgress = 1
                        session.lastReceipt = receipt
                        session.lastReceiptFingerprint = fingerprint
                        if let warning = receipt.warning {
                            // 已成功生成：警告只是附带说明
                            // （如状态/WAL 提醒），不显示
                            // 警告态冒充失败。
                            session.setStatus(
                                "\(receipt.fileName) 已生成"
                                + "（实际语法："
                                + "\(receipt.syntax.label)；"
                                + "\(warning)）",
                                .success)
                        } else {
                            session.setStatus(
                                "\(receipt.fileName) 已生成"
                                    + "（实际语法："
                                    + "\(receipt.syntax.label)），"
                                    + "在分享面板里存到「文件」或发给游戏。",
                                .success)
                        }
                    }
                }
            } catch is CancellationError {
                await MainActor.run {
                    self?.finishExport(generation: generation) {
                        session in
                        session.setStatus("导出已取消", .cancelled)
                    }
                }
            } catch {
                await MainActor.run {
                    self?.finishExport(generation: generation) {
                        session in
                        session.setStatus(
                            "导出失败：\(error.localizedDescription)",
                            .error)
                    }
                }
            }
        }
    }

    /// 物理收尾：无论代际是否已被取消作废，都复位
    /// isExporting 解单飞；只有代际仍有效才发布结果
    /// （回执/成功/失败状态），作废的回执直接丢弃。
    private func finishExport(
        generation: Int,
        publish: (WCWorkshopSession) -> Void
    ) {
        guard generation == activeExportGeneration else { return }
        isExporting = false
        cancelToken = nil
        exportTask = nil
        guard generation == exportGeneration else { return }
        publish(self)
    }

    func cancelExport() {
        guard isExporting else {
            cancelToken?.cancel()
            exportTask?.cancel()
            return
        }
        // 先作废代际：后台即使已过最后取消检查点、跑完
        // 拿到回执，完成回调也不会发布/弹分享。
        exportGeneration += 1
        cancelToken?.cancel()
        exportTask?.cancel()
        exportStage = "正在取消…"
        setStatus("导出已取消", .cancelled)
    }

    // MARK: 导出记录

    /// 已落记录的回执 id（常驻，页面重建不重复记账）。
    private var recordedReceiptIDs: Set<UUID> = []
    /// 存档/批量分享无 WCReceipt，用生成件键去重。
    private var recordedShareKeys: Set<String> = []

    /// 分享面板真正完成后落记录（取消不记，UI 回调；
    /// 同一回执重复分享只记一次）。
    func markShared(_ receipt: WCReceipt) {
        guard recordedReceiptIDs.insert(receipt.id).inserted
        else { return }
        exportRecords = WCExportRecordStore.record(
            fileName: receipt.fileName,
            kindLabel: "\(receipt.kind.label) · "
                + receipt.syntax.label)
    }

    /// 存档三条路/功能页批量共用：同一生成件
    /// 重复分享只落一条记录，取消由调用方纠正状态。
    func markShared(key: String, fileName: String,
                    kindLabel: String) {
        guard recordedShareKeys.insert(key).inserted
        else { return }
        exportRecords = WCExportRecordStore.record(
            fileName: fileName, kindLabel: kindLabel)
    }

    func clearExportRecords() {
        WCExportRecordStore.clear()
        exportRecords = []
    }
}


/// 每首歌自定义指令名存储（曲库折叠管理与
/// 工坊共用）。区分未设置与已清空：无键 =
/// 未设置（自动填默认），值 "" = 已清空
/// （输入框保持空，生成时用默认函数名）。
enum TrackCommandStore {
    private static let key = "ui2TrackCommandNames"
    static func all() -> [String: String] {
        UserDefaults.standard
            .dictionary(forKey: key) as? [String: String]
            ?? [:]
    }
    static func get(_ trackID: String) -> String? {
        all()[trackID]
    }
    static func set(_ value: String, for trackID: String) {
        var map = all()
        map[trackID] = value.trimmingCharacters(
            in: .whitespacesAndNewlines)
        UserDefaults.standard.set(map, forKey: key)
    }
}
