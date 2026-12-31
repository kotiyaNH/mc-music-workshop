import Foundation

// MC 工坊引擎（全重写，2026-12-23）。
// 自包含：不依赖旧 MusicExporter/WorkshopStore/MidiEngine 的任何类型，
// 全部公开类型带 WC 前缀，与旧代码同模块共存不撞符号。
// UI 只需把曲目转成 WCSong、把设置填进 WCOptions，即可调用
// WCEngine（估算/预览）与 WCExporter（导出/注入）。

/// 工坊错误：文案可直接显示给用户。
struct WCError: LocalizedError, Equatable {
    let message: String
    var errorDescription: String? { message }
    init(_ message: String) { self.message = message }
}

/// 导出进度：fraction 0...1，stage 为阶段文案。
typealias WCProgress = (Double, String) -> Void

/// 线程安全取消标志（UI 主线程 cancel，后台导出 check）。
final class WCCancelToken: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    func cancel() {
        lock.lock(); cancelled = true; lock.unlock()
    }
    var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return cancelled
    }
    func check() throws {
        if isCancelled { throw CancellationError() }
    }
}

// MARK: - 输入模型

/// 音符盒音色。base = playsound 音调 1.0 时的基准 MIDI 音高，
/// 与旧版/安卓逐项一致（格式兼容的一部分）。
enum WCSound: String, CaseIterable, Identifiable, Codable, Sendable {
    case harp, bass, guitar, flute, bell, drums

    var id: String { rawValue }

    var basePitch: Int {
        switch self {
        case .harp: return 66
        case .bass: return 42
        case .guitar: return 54
        case .flute: return 78
        case .bell: return 90
        case .drums: return 0
        }
    }

    var label: String {
        switch self {
        case .harp: return "竖琴"
        case .bass: return "贝斯"
        case .guitar: return "吉他"
        case .flute: return "长笛"
        case .bell: return "铃铛"
        case .drums: return "鼓组"
        }
    }

    /// GM program 分组 -> 音符盒音色（与旧版/安卓 gmSound 一致）。
    static func forProgram(_ program: Int) -> WCSound {
        let table: [(Int, WCSound)] = [
            (8, .harp), (16, .bell), (24, .flute),
            (32, .guitar), (40, .bass), (48, .harp),
            (56, .flute), (64, .harp), (72, .flute),
            (80, .flute), (88, .harp), (96, .flute),
            (104, .bell), (112, .guitar), (120, .bell),
            (128, .harp),
        ]
        for (limit, sound) in table where program < limit { return sound }
        return .harp
    }

    /// 鼓轨音符编号 -> (音色 id, 音调)，与旧版/安卓 drumMap 一致。
    static func drumSoundId(_ midi: Int) -> String {
        drumMap[midi]?.0 ?? "hat"
    }

    static func drumPitch(_ midi: Int) -> Double {
        drumMap[midi]?.1 ?? 1.0
    }

    private static let drumMap: [Int: (String, Double)] = [
        35: ("bd", 1.0), 36: ("bd", 1.0),
        38: ("snare", 1.0), 40: ("snare", 1.0),
        42: ("hat", 1.0), 44: ("hat", 0.9), 46: ("hat", 0.8),
        49: ("hat", 0.6), 51: ("hat", 0.85), 57: ("hat", 0.65),
        41: ("bd", 0.8), 43: ("bd", 0.9), 45: ("bd", 1.0),
        47: ("bd", 1.1), 48: ("bd", 1.2), 50: ("bd", 1.3),
        39: ("snare", 0.8), 37: ("hat", 0.7), 54: ("hat", 1.2),
    ]

    func pitch(forMidi midi: Int) -> Double {
        if self == .drums { return Self.drumPitch(midi) }
        let clamped = min(max(midi, 0), 127)
        // 命令方块 playsound 不钳 0.5..2.0：那只是音符盒方块
        // 本体的两八度。基岩版 playsound pitch 0..256 均有效，
        // 全 MIDI 音域直算——最低 bell+midi0 约 0.0055、最高
        // bass+midi127 约 136，都在域内，低音低得下去、
        // 高音高得上来（与安卓 MidiEngine.pitchFor 同口径）。
        return pow(2.0, Double(clamped - basePitch) / 12.0)
    }
}

/// 量化到游戏刻（20/s）后的单个音符事件，工坊的唯一输入粒度。
/// 约定与旧版一致：gameTick = 5 + round(秒 * 20)，
/// volume = round(0.35 + 0.65 * velocity / 127, 2)。
struct WCNote: Equatable, Sendable {
    var gameTick: Int
    var channel: Int
    var midi: Int
    var velocity: Int
    var sound: WCSound
    var volume: Double
    var pitch: Double

    init(gameTick: Int, channel: Int, midi: Int, velocity: Int,
         sound: WCSound, volume: Double? = nil, pitch: Double? = nil) {
        self.gameTick = gameTick
        self.channel = min(max(channel, 0), 15)
        self.midi = min(max(midi, 0), 127)
        self.velocity = min(max(velocity, 0), 127)
        self.sound = sound
        self.volume = volume ?? Self.volume(forVelocity: velocity)
        self.pitch = pitch ?? sound.pitch(forMidi: midi)
    }

    static func volume(forVelocity velocity: Int) -> Double {
        let clamped = min(max(velocity, 0), 127)
        return ((0.35 + 0.65 * Double(clamped) / 127.0) * 100.0)
            .rounded() / 100.0
    }
}

/// 声部（通道）摘要，供 UI 列声部/静音/换音色。
struct WCChannel: Identifiable, Equatable, Sendable {
    var channel: Int
    var program: Int
    var noteCount: Int
    var minMidi: Int
    var maxMidi: Int
    var defaultSound: WCSound
    var id: Int { channel }
    var isDrums: Bool { channel == 9 }
}

/// 工坊输入曲目。channels 为空时按 notes 自动归纳。
struct WCSong: Identifiable, Sendable {
    var id: String
    var title: String
    var fileName: String
    var notes: [WCNote]
    var channels: [WCChannel]
    var durationSec: Double
    /// 弯音事件数（偏离中位）：播放有滑音，导出/注入
    /// 命令只有固定音高带不走，01 明示不静默丢
    var bendEventCount: Int = 0

    init(id: String, title: String, fileName: String = "",
         notes: [WCNote], channels: [WCChannel] = [],
         durationSec: Double = 0,
         bendEventCount: Int = 0) {
        self.id = id
        self.title = title
        self.fileName = fileName
        self.notes = notes
        self.durationSec = durationSec
        self.bendEventCount = bendEventCount
        self.channels = channels.isEmpty
            ? Self.deriveChannels(notes) : channels
    }

    private static func deriveChannels(_ notes: [WCNote]) -> [WCChannel] {
        var byChannel: [Int: [WCNote]] = [:]
        for note in notes { byChannel[note.channel, default: []].append(note) }
        return byChannel.keys.sorted().map { channel in
            let list = byChannel[channel] ?? []
            return WCChannel(
                channel: channel, program: 0, noteCount: list.count,
                minMidi: list.map(\.midi).min() ?? 0,
                maxMidi: list.map(\.midi).max() ?? 0,
                defaultSound: list.first?.sound ?? .harp)
        }
    }
}

// MARK: - 语法 / 布局 / 导出格式

enum WCLayout: String, CaseIterable, Identifiable, Sendable {
    case dense
    case spiral
    var id: String { rawValue }
    var label: String { self == .dense ? "紧凑满铺" : "螺旋" }
}

/// 实际命令语法（生成命令时用的就是它）。
enum WCCommandSyntax: String, CaseIterable, Identifiable, Sendable {
    case netease
    case international
    var id: String { rawValue }
    var label: String {
        self == .netease ? "网易旧语法" : "国际新语法"
    }
}

/// 命令样式三档（用户定版：不准强制固定语法）。
/// 明确选网易/国际永远优先；只有「跟随」自动档才按
/// 导出格式建议（注入时按存档探测）走。不匹配只警告，
/// 用户再点一次按所选继续，引擎绝不偷偷改选择。
enum WCCommandStyle: String, CaseIterable, Identifiable, Sendable {
    case follow
    case netease
    case international

    var id: String { rawValue }

    var label: String {
        switch self {
        case .follow: return "跟随导出格式"
        case .netease: return "网易旧语法"
        case .international: return "国际版新语法"
        }
    }

    var detail: String {
        switch self {
        case .follow:
            return "自动档：网易世界 zip / .mcstructure / 注入存档"
                + "用网易旧语法（注入时按存档探测），"
                + ".mcworld 用国际新语法。"
        case .netease:
            return "所有格式都按网易旧语法导出"
                + "（execute @a ~~~ playsound，真机已验证能响），"
                + "包括 .mcworld；国际新版导入可能无声，"
                + "导出时会警告、由你决定是否继续。"
        case .international:
            return "所有格式都按国际新语法导出，"
                + "包括网易世界 zip；网易版会语法错误没声音，"
                + "导出时会警告、由你决定是否继续。"
        }
    }

    /// 实际语法：明确选择优先，自动档才用建议/探测值。
    func resolve(suggested: WCCommandSyntax) -> WCCommandSyntax {
        switch self {
        case .follow: return suggested
        case .netease: return .netease
        case .international: return .international
        }
    }

    /// 与建议不一致时的警告文案（一致/自动档为 nil）。
    /// 只警告不拦截：UI 第一次点展示、再点放行。
    func mismatchWarning(suggested: WCCommandSyntax,
                         targetLabel: String) -> String? {
        guard self != .follow else { return nil }
        let chosen = resolve(suggested: suggested)
        guard chosen != suggested else { return nil }
        return "警告：你选的是\(chosen.label)，"
            + "而\(targetLabel)通常用\(suggested.label)，"
            + "语法不匹配进游戏可能无声。"
            + "再点一次该导出按钮按\(chosen.label)继续，"
            + "或切换语法。"
    }
}

enum WCExportKind: String, CaseIterable, Identifiable, Sendable {
    case flatWorld
    case structure
    case injectSave
    case mcworld
    case functionPack
    case injectFunctionSave
    /// 批量函数注入：多首歌合并单包一次注入同一存档副本。
    case batchInjectFunctionSave

    var id: String { rawValue }

    var label: String {
        switch self {
        case .flatWorld: return "网易版世界 zip"
        case .structure: return "结构文件 .mcstructure"
        case .injectSave: return "塔注入的存档副本（选存档文件）…"
        case .mcworld: return "国际版世界 .mcworld"
        case .functionPack: return "导出函数行为包 .mcpack"
        case .injectFunctionSave: return "函数注入的存档副本（选存档文件）…"
        case .batchInjectFunctionSave: return "批量函数注入…"
        }
    }

    var icon: String {
        switch self {
        case .flatWorld: return "map"
        case .structure: return "cube.box"
        case .injectSave: return "archivebox"
        case .mcworld: return "globe"
        case .functionPack: return "function"
        case .injectFunctionSave: return "archivebox"
        case .batchInjectFunctionSave: return "archivebox.fill"
        }
    }

    /// 格式建议语法（仅自动档采用）。
    /// 函数类不建塔，不受塔布局上限约束。
    var isFunctionKind: Bool {
        self == .functionPack || self == .injectFunctionSave
            || self == .batchInjectFunctionSave
    }

    var suggestedSyntax: WCCommandSyntax {
        self == .mcworld ? .international : .netease
    }

    func detail(style: WCCommandStyle) -> String {
        let actual = style.resolve(suggested: suggestedSyntax)
        var head: String
        switch self {
        case .flatWorld: head = "网易版导入存档，塔已预生成按按钮即播；"
        case .structure: head = "放进已有存档用结构方块加载；"
        case .injectSave:
            head = "先选存档文件进来（加密/解密自动识别，"
                + "原存档不动），再导出注入了所选歌塔的"
                + "存档副本，分享面板另存；"
        case .mcworld: head = "国际基岩存档，塔已预生成按按钮即播；"
        case .functionPack:
            head = "把所选歌导出成行为包文件；把包导入游戏"
                + "启用后，输入 /function 函数名按节拍播放；"
        case .injectFunctionSave:
            head = "先选你的存档文件进来，再导出一份注入了"
                + "所选歌的存档副本；把副本导入游戏，"
                + "进世界输入 /function 函数名播放，"
                + "不用再单独导入行为包；"
        case .batchInjectFunctionSave:
            head = "先在 01 勾选多首歌，再选一个存档文件，"
                + "把勾选的歌合并成一个行为包共用调度，"
                + "一次注入同一份存档副本；"
                + "进世界分别输入 /function 指令名播放；"
        }
        head += "本次按\(actual.label)导出"
        head += style == .follow ? "（自动档按格式建议）。" : "（按你的语法选择）。"
        if actual != suggestedSyntax {
            head += "⚠ 与该格式通常用的\(suggestedSyntax.label)不一致，"
                + "进游戏可能无声，导出时会再警告确认。"
        }
        return head
    }

    /// 文件名 = 曲名/存档名 + 方式名 + 实际语法：
    /// 方式后缀统一 -塔注入/-函数注入/
    /// -批量函数注入/-塔批量注入/-世界，
    /// 一眼分清产物是哪种方式生成的。
    func fileName(base: String, syntax: WCCommandSyntax) -> String {
        switch self {
        case .flatWorld: return "\(base)-世界-\(syntax.label).zip"
        case .structure: return "\(base)-\(syntax.label).mcstructure"
        case .injectSave: return "\(base)-塔注入-\(syntax.label).zip"
        case .mcworld: return "\(base)-世界-\(syntax.label).mcworld"
        case .functionPack:
            // 包文件名是净化名（纯中文退
            // playsound_<hash>）；实际函数名再带
            // 内容哈希，以生成回执为准。
            return WCMcFolder.functionName(outputName: base)
                + ".mcpack"
        case .injectFunctionSave:
            return "\(base)-函数注入-\(syntax.label).zip"
        case .batchInjectFunctionSave:
            return "\(base)-批量函数注入-\(syntax.label).zip"
        }
    }

    /// 塔批量注入文件名（kind 仍 .injectSave，
    /// 文件名方式后缀与单首塔注入区分）。
    static func towerBatchFileName(
        base: String, syntax: WCCommandSyntax
    ) -> String {
        "\(base)-塔批量注入-\(syntax.label).zip"
    }
}

/// 背包预置方块：导出世界/注入存档时把隐藏方块放进玩家背包。
/// 默认关闭；关闭时导出字节与无此功能时一致。
struct WCInventoryPreset: Equatable, Sendable {
    /// 单个预置项：一种方块占一个背包格，各自数量。
    struct Item: Equatable, Sendable, Identifiable {
        var blockId: String
        var slot: Int
        var count: Int
        var id: String { blockId }
    }

    var enabled = false
    /// 多选集合（唯一状态源）：切换方块只增删本集合，
    /// 已选永不被新选清除。顺序=选中顺序。
    var items: [Item] = [Item(blockId: "minecraft:structure_block",
                              slot: 0, count: 1)]
    /// 当前编辑项（数量步进/背包格移动作用于它）。
    var activeBlockId = "minecraft:structure_block"
    var structureName = ""

    init(enabled: Bool = false,
         items: [Item] = [Item(blockId: "minecraft:structure_block",
                               slot: 0, count: 1)],
         activeBlockId: String = "minecraft:structure_block",
         structureName: String = "") {
        self.enabled = enabled
        var seenBlocks = Set<String>()
        var usedSlots = Set<Int>()
        var cleaned: [Item] = []
        for raw in items {
            let id = raw.blockId
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !id.isEmpty, !seenBlocks.contains(id) else { continue }
            seenBlocks.insert(id)
            var slot = min(max(raw.slot, 0), 35)
            if usedSlots.contains(slot) {
                slot = (0..<36).first { !usedSlots.contains($0) } ?? slot
            }
            usedSlots.insert(slot)
            cleaned.append(Item(blockId: id, slot: slot,
                                count: min(max(raw.count, 1), 64)))
        }
        self.items = cleaned
        self.activeBlockId = cleaned.contains {
            $0.blockId == activeBlockId
        } ? activeBlockId : (cleaned.first?.blockId ?? "")
        self.structureName = String(structureName.prefix(128))
    }

    /// 兼容旧单选口径：首个选中项（无选中时给默认占位）。
    var blockId: String { items.first?.blockId ?? "minecraft:structure_block" }
    var slot: Int { items.first?.slot ?? 0 }
    var count: Int { items.first?.count ?? 1 }
    var activeItem: Item? {
        items.first { $0.blockId == activeBlockId } ?? items.first
    }
    func isSelected(_ blockId: String) -> Bool {
        items.contains { $0.blockId == blockId }
    }
    func item(atSlot slot: Int) -> Item? {
        items.first { $0.slot == slot }
    }

    /// 点方块：未选则累积加入（自动占首个空格并设为编辑项），
    /// 已选则只移除它本身，其余选中原样保留。
    mutating func toggle(blockId: String) {
        if let index = items.firstIndex(where: { $0.blockId == blockId }) {
            items.remove(at: index)
            if activeBlockId == blockId {
                activeBlockId = items.first?.blockId ?? ""
            }
        } else {
            let used = Set(items.map(\.slot))
            let free = (0..<36).first { !used.contains($0) } ?? 0
            items.append(Item(blockId: blockId, slot: free, count: 1))
            activeBlockId = blockId
        }
    }

    /// 点背包格：格上有方块=切为编辑项；空格=把编辑项移到该格。
    mutating func tapSlot(_ slot: Int) {
        if let occupant = item(atSlot: slot) {
            activeBlockId = occupant.blockId
        } else if let index = items.firstIndex(
            where: { $0.blockId == activeBlockId }) {
            items[index].slot = slot
        }
    }

    mutating func setActiveCount(_ count: Int) {
        guard let index = items.firstIndex(
            where: { $0.blockId == activeBlockId }) else { return }
        items[index].count = min(max(count, 1), 64)
    }

    func validated() -> WCInventoryPreset {
        WCInventoryPreset(enabled: enabled, items: items,
                          activeBlockId: activeBlockId,
                          structureName: structureName)
    }

    struct HiddenBlock: Identifiable, Sendable {
        var id: String
        var label: String
    }

    static let hiddenBlocks: [HiddenBlock] = [
        HiddenBlock(id: "minecraft:structure_block", label: "结构方块"),
        HiddenBlock(id: "minecraft:command_block", label: "命令方块"),
        HiddenBlock(id: "minecraft:chain_command_block", label: "连锁命令方块"),
        HiddenBlock(id: "minecraft:repeating_command_block", label: "循环命令方块"),
        HiddenBlock(id: "minecraft:barrier", label: "屏障"),
        HiddenBlock(id: "minecraft:light_block", label: "光源方块"),
        HiddenBlock(id: "minecraft:structure_void", label: "结构空位"),
        HiddenBlock(id: "minecraft:deny", label: "拒绝方块"),
        HiddenBlock(id: "minecraft:allow", label: "允许方块"),
        HiddenBlock(id: "minecraft:border_block", label: "边界方块"),
    ]

    static func label(for blockId: String) -> String {
        hiddenBlocks.first { $0.id == blockId }?.label ?? blockId
    }
}

// MARK: - 导出选项 / 估算 / 预览 / 回执

/// 一次导出的全部设置。syntax 是已解析的实际语法
/// （UI 用 WCCommandStyle.resolve 或 WCWorkshopSession 解析后填入；
/// 注入走 WCExporter.inject 时由 commandStyle+探测在引擎内解析）。
struct WCOptions: Equatable, Sendable {
    var title: String
    /// 自定义指令名（空=随曲名自动+哈希；非空须合法且原样用）
    var commandName: String
    var structureName: String
    var layout: WCLayout
    /// 占地边长；autoSide 为 true 时忽略此值按块数自动定。
    var side: Int
    var autoSide: Bool
    var mutedChannels: Set<Int>
    var soundOverrides: [Int: WCSound]
    var transpose: Int
    var speed: Double
    var channelVolumes: [Int: Double]
    var syntax: WCCommandSyntax
    var inventoryPreset: WCInventoryPreset
    /// 多音色叠加：非鼓音符额外叠一条 layerSound，
    /// 两条音量各除以 sqrt(2)，默认关。
    var layerEnabled: Bool
    var layerSound: WCSound
    /// 输出存档加密状态：默认解密明文（现行字节不变）；
    /// 网易加密时 db 数据库文件加魔数头+XOR。
    /// 结构文件不含数据库，此项不适用。
    var saveEncryption: WCSaveEncryption
    /// 每桶行数上限（27.8.25）：无曲目默认 4000、有曲目自动建议，
    /// 10...9000 可调（含极细/极粗极限档）；
    /// 越大文件越少、每 tick 求值越重。
    var bucketLineCap: Int
    /// 塔生成坐标（27.8.27）：custom=false 默认出生点
    /// 附近（注入时按存档 Spawn 解析，世界导出用
    /// 出生点 0,10,0 附近）；true 用 towerX/Y/Z
    /// 作塔占地最小角。防盖建筑：预览显示占地范围。
    var towerOriginCustom: Bool
    var towerX: Int
    var towerY: Int
    var towerZ: Int

    init(title: String,
         commandName: String = "",
         structureName: String = "mystructure:音乐",
         layout: WCLayout = .spiral,
         side: Int = 16,
         autoSide: Bool = true,
         mutedChannels: Set<Int> = [],
         soundOverrides: [Int: WCSound] = [:],
         transpose: Int = 0,
         speed: Double = 1.0,
         channelVolumes: [Int: Double] = [:],
         syntax: WCCommandSyntax = .netease,
         inventoryPreset: WCInventoryPreset = WCInventoryPreset(),
         layerEnabled: Bool = false,
         layerSound: WCSound = .bell,
         saveEncryption: WCSaveEncryption = .decrypted,
         bucketLineCap: Int = WCMcFolder.recommendedBucketLineCap,
         towerOriginCustom: Bool = false,
         towerX: Int = 0, towerY: Int = 10,
         towerZ: Int = 4) {
        self.title = String(title.prefix(256))
        self.commandName = commandName.trimmingCharacters(in: .whitespacesAndNewlines)
        self.structureName = String(structureName.prefix(128))
        self.layout = layout
        self.side = min(max(side, 2), 2048)
        self.autoSide = autoSide
        self.mutedChannels = mutedChannels.filter { (0...15).contains($0) }
        self.soundOverrides = soundOverrides.filter {
            (0...15).contains($0.key)
        }
        self.transpose = min(max(transpose, -48), 48)
        self.speed = speed.isFinite && speed > 0
            ? min(max(speed, 0.1), 10.0) : 1.0
        self.channelVolumes = channelVolumes
            .filter { (0...15).contains($0.key) && $0.value.isFinite }
            .mapValues { min(max($0, 0.0), 1.0) }
        self.syntax = syntax
        self.inventoryPreset = inventoryPreset.validated()
        self.layerEnabled = layerEnabled
        self.layerSound = layerSound
        self.saveEncryption = saveEncryption
        self.bucketLineCap = min(max(bucketLineCap, 10), 9000)
        self.towerOriginCustom = towerOriginCustom
        self.towerX = min(max(towerX, -30_000_000), 30_000_000)
        self.towerY = min(max(towerY, -64), 319)
        self.towerZ = min(max(towerZ, -30_000_000), 30_000_000)
    }

    /// 塔占地最小角：自定义用 XYZ，默认出生点附近
    /// （spawn 为 nil 时世界出生点 0,10,0 附近）。
    func towerOrigin(sizeX: Int,
                     spawn: (Int, Int, Int)? = nil)
        -> (Int, Int, Int) {
        if towerOriginCustom {
            return (towerX, towerY, towerZ)
        }
        let s = spawn ?? (0, 10, 0)
        return (s.0 - sizeX / 2, s.1, s.2 + 4)
    }

    func validated() -> WCOptions {
        WCOptions(title: title, commandName: commandName,
                  structureName: structureName,
                  layout: layout, side: side, autoSide: autoSide,
                  mutedChannels: mutedChannels,
                  soundOverrides: soundOverrides,
                  transpose: transpose, speed: speed,
                  channelVolumes: channelVolumes, syntax: syntax,
                  inventoryPreset: inventoryPreset,
                  layerEnabled: layerEnabled, layerSound: layerSound,
                  saveEncryption: saveEncryption,
                  bucketLineCap: bucketLineCap,
                  towerOriginCustom: towerOriginCustom,
                  towerX: towerX, towerY: towerY,
                  towerZ: towerZ)
    }

    /// 设置指纹：警告确认/上次导出失效判定用。
    var fingerprint: String {
        let muted = mutedChannels.sorted().map(String.init)
            .joined(separator: ",")
        let volumes = channelVolumes.keys.sorted()
            .map { "\($0)=\(channelVolumes[$0] ?? 1)" }
            .joined(separator: ",")
        let overrides = soundOverrides.keys.sorted()
            .map { "\($0)=\(soundOverrides[$0]?.rawValue ?? "")" }
            .joined(separator: ",")
        let preset = inventoryPreset.enabled
            ? inventoryPreset.items
                .sorted {
                    ($0.slot, $0.blockId) < ($1.slot, $1.blockId)
                }
                .map { "\($0.blockId)|\($0.slot)|\($0.count)" }
                .joined(separator: ";")
                + "|\(inventoryPreset.structureName)"
            : "-"
        let layer = layerEnabled ? layerSound.rawValue : "-"
        let encryption = saveEncryption.rawValue
        return [title, commandName, structureName, layout.rawValue,
                autoSide ? "auto" : String(side), muted,
                String(transpose), String(speed), volumes,
                overrides, syntax.rawValue, preset, layer,
                encryption, String(bucketLineCap),
                towerOriginCustom
                    ? "\(towerX),\(towerY),\(towerZ)"
                    : "spawn"]
            .joined(separator: "|")
    }

    /// 完成卡参数指纹：只含真正影响该 kind 产物的
    /// 字段。函数包改布局/塔坐标、结构改桶行数/
    /// 指令名都不误报过期；未启用叠加/预置、非
    /// 自定义塔坐标、自动边长附属值不进指纹。
    func receiptFingerprint(
        kind: WCExportKind, songID: String
    ) -> String {
        let muted = mutedChannels.sorted().map(String.init)
            .joined(separator: ",")
        let volumes = channelVolumes.keys.sorted()
            .map { "\($0)=\(channelVolumes[$0] ?? 1)" }
            .joined(separator: ",")
        let overrides = soundOverrides.keys.sorted()
            .map {
                "\($0)=\(soundOverrides[$0]?.rawValue ?? "")"
            }
            .joined(separator: ",")
        let preset = inventoryPreset.enabled
            ? inventoryPreset.items
                .sorted {
                    ($0.slot, $0.blockId) < ($1.slot, $1.blockId)
                }
                .map { "\($0.blockId)|\($0.slot)|\($0.count)" }
                .joined(separator: ";")
                + "|\(inventoryPreset.structureName)"
            : "-"
        var parts = [
            kind.rawValue, songID, title, syntax.rawValue,
            muted, overrides, volumes, String(transpose),
            layerEnabled ? layerSound.rawValue : "-",
        ]
        switch kind {
        case .functionPack:
            parts += [commandName, String(bucketLineCap)]
        case .injectFunctionSave, .batchInjectFunctionSave:
            parts += [commandName, String(bucketLineCap),
                      saveEncryption.rawValue]
        case .structure:
            parts += [structureName, layout.rawValue,
                      autoSide ? "auto" : String(side)]
        case .flatWorld, .mcworld, .injectSave:
            parts += [
                layout.rawValue,
                autoSide ? "auto" : String(side),
                towerOriginCustom
                    ? "\(towerX),\(towerY),\(towerZ)"
                    : "spawn",
                preset, saveEncryption.rawValue,
            ]
        }
        return parts.joined(separator: "\u{1f}")
    }

    /// 批量完成卡指纹：勾选顺序 + 每首 id/曲名/
    /// 自定义指令名 + 共享参数。生成时与当前值
    /// 必须共用本 builder，防口径漂移假过期。
    static func batchReceiptFingerprint(
        kind: WCExportKind, entries: [String],
        shared: WCOptions
    ) -> String {
        var parts = [kind.rawValue, shared.syntax.rawValue]
        if kind == .batchInjectFunctionSave {
            parts += [String(shared.bucketLineCap),
                      shared.saveEncryption.rawValue]
        } else {
            parts += [shared.structureName,
                      shared.layout.rawValue,
                      shared.autoSide
                          ? "auto" : String(shared.side)]
        }
        parts += entries
        return parts.joined(separator: "\u{1f}")
    }
}

/// 估算结果。limitError 非 nil 即超限（150k 块/体积/塔高），
/// 导出入口会以同一口径拦截，UI 应禁用导出并展示原因。
struct WCEstimate: Equatable, Sendable {
    var blocks: Int
    var sizeX: Int
    var sizeY: Int
    var sizeZ: Int
    /// 去重后的音符命令数（不含首尾 3 个固定块）。
    var events: Int
    /// 未叠加时的命令数（叠加关时等于 events）。
    var baseEvents: Int
    var side: Int
    var limitError: String?
    /// 函数包口径实际生成音数（同音合并、
    /// vol=0 丢弃后；与塔口径 events 可不同）。
    var functionEvents: Int = 0
    /// 函数包口径实际时长 tick（24/tick 密度
    /// 限幅摊开后，与生成报告 durationTicks 一致）。
    var functionDurationTicks: Int = 0
    /// 摊开后每 tick 音数（下标=tick），文件数预估
    /// 与实际分桶同模拟，预估=实际。
    var functionTickCounts: [Int] = []

    var isOverLimit: Bool { limitError != nil }
    var towerHeightWarning: Bool { sizeY >= WCEngine.towerHeightWarn }
}

/// 预览方块：与导出命令块一一对应（同源同序同坐标）。
struct WCPreviewBlock: Identifiable, Equatable, Sendable {
    var index: Int
    var x: Int
    var y: Int
    var z: Int
    var blockName: String
    var command: String
    /// 累计触发游戏刻。
    var tick: Int
    var delay: Int
    /// 该命令对应的去重后音符（固定块为空）。
    var notes: [WCNote]
    var id: Int { index }
}

/// 结构预览：blocks 为全量（与导出逐块一致），
/// surfaceBlocks 只含表面块（任一六邻为空/出界），
/// 3D/等距渲染只画 surfaceBlocks 即可，数字口径不变。
struct WCPreview: Sendable {
    var blocks: [WCPreviewBlock]
    var surfaceBlocks: [WCPreviewBlock]
    var buttonX: Int
    var buttonY: Int
    var buttonZ: Int
    var sizeX: Int
    var sizeY: Int
    var sizeZ: Int
    var totalTicks: Int
    var syntax: WCCommandSyntax
    var layout: WCLayout
    var estimate: WCEstimate
}

/// 导出/注入真回执：文件已原子落盘且回读校验通过才产生。
struct WCReceipt: Identifiable, Sendable {
    var id = UUID()
    var kind: WCExportKind
    var fileName: String
    var url: URL
    var byteCount: Int
    var syntax: WCCommandSyntax
    var blocks: Int
    var events: Int
    var sizeX: Int
    var sizeY: Int
    var sizeZ: Int
    /// 降级/警告说明（预置放弃、语法与探测不一致等），nil 为无。
    var warning: String?
    var verified: Bool
    var date = Date()
}

/// 注入前存档探测结果（不强制：只给建议与警告）。
struct WCProbeResult: Sendable {
    /// 输入存档自动识别的加密状态。
    var saveEncryption: WCSaveEncryption
    var detectedSyntax: WCCommandSyntax?
    var commandsEnabled: Bool?
    var dbPrefix: String
    var manifestName: String
    var liveTableCount: Int
    var warning: String?
    /// 存档出生点（level.dat SpawnX/Y/Z），无则 nil。
    var spawnX: Int? = nil
    var spawnY: Int? = nil
    var spawnZ: Int? = nil
    /// 存档已有函数名（behavior_packs/*/functions
    /// *.mcfunction stem）：自定义指令重名校验
    var existingFunctionNames: [String] = []
    /// 存档已有结构模板名（structuretemplate_ 键）：
    /// 塔注入同名冲突校验。probe 默认不扫 db
    /// 表（成本），由
    /// WCInjector.existingStructureTemplateNames
    /// 按需填充/单独调用。
    var existingStructureNames: [String] = []
}

/// 导出记录（与旧版 UserDefaults JSON 格式兼容，同键同字段）。
struct WCExportRecord: Codable, Identifiable, Sendable {
    var id = UUID()
    let fileName: String
    let kindLabel: String
    let date: Date
    /// 产物字节数（旧记录无此字段，解码为 nil）。
    var byteCount: Int? = nil
    /// 产物内容短哈希（旧记录无此字段，解码为 nil）。
    var shortHash: String? = nil
}
