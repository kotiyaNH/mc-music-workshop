import Foundation
// 模块化拆分：自 MusicExporter.swift 纯搬移，入口与逻辑不变。

enum LayoutKind {
    case dense   // 紧凑满铺
    case spiral  // 螺旋
}

/// 导出进度回调：fraction 0..1，stage 为阶段文字（界面直接显示）。
typealias ExportProgress = (Float, String) -> Void

/// 命令语法：网易版旧语法（真机实测）/ 国际版基岩当前语法。
enum CommandSyntax {
    case netease
    case international

    var label: String {
        switch self {
        case .netease: return "网易旧语法"
        case .international: return "国际新语法"
        }
    }
}

/// 命令样式三档：跟随导出格式（自动）/ 网易旧语法 /
/// 国际版新语法。不准强制固定语法（用户定版）：明确选了
/// 网易/国际就所有导出格式都按所选语法生成，格式只给
/// 建议语法；只有「跟随」自动档才按目标格式建议走
/// （网易 zip/结构/注入建议网易旧语法，.mcworld 建议
/// 国际新语法）。所选与建议不一致时界面只警告、由用户
/// 决定继续或切换，不拦截、不偷偷改选择。
enum CommandStyle: String, CaseIterable, Identifiable {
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
            var parts: [String] = []
            parts.append("自动档：按导出目标建议语法——")
            parts.append("网易世界 zip / .mcstructure / 注入存档用")
            parts.append("网易旧语法，.mcworld 用国际新语法。")
            parts.append("想固定一种语法请直接选网易或国际。")
            return parts.joined()
        case .netease:
            var parts: [String] = []
            parts.append("所有格式都按网易旧语法导出")
            parts.append("（execute @a ~~~ playsound，真机已验证能响），")
            parts.append("包括 .mcworld；国际新版导入旧语法可能无声，")
            parts.append("导出时会警告、由你决定是否继续。")
            return parts.joined()
        case .international:
            var parts: [String] = []
            parts.append("所有格式都按国际新语法导出，")
            parts.append("包括网易世界 zip；网易版会语法错误没声音，")
            parts.append("导出时会警告、由你决定是否继续。")
            return parts.joined()
        }
    }

    /// 实际语法：明确选择永远优先；自动档才用目标建议。
    func resolve(suggested: CommandSyntax) -> CommandSyntax {
        switch self {
        case .follow: return suggested
        case .netease: return .netease
        case .international: return .international
        }
    }

    /// 兼容旧调用点：isMcWorld 只作自动档建议，
    /// 不再强制覆盖明确选择。
    func resolve(isMcWorld: Bool) -> CommandSyntax {
        resolve(suggested: isMcWorld ? .international : .netease)
    }

    /// 与目标建议不一致时的警告文案（一致/自动档返回 nil）。
    /// 只警告不拦截：用户确认后按所选语法继续导出。
    func mismatchWarning(suggested: CommandSyntax,
                         targetLabel: String) -> String? {
        guard self != .follow else { return nil }
        let chosen = resolve(suggested: suggested)
        guard chosen != suggested else { return nil }
        var parts: [String] = []
        parts.append("警告：你选的是\(chosen.label)，")
        parts.append("而\(targetLabel)通常用\(suggested.label)，")
        parts.append("语法不匹配进游戏可能无声。")
        parts.append("再点一次该导出按钮按\(chosen.label)继续，")
        parts.append("或回 02 模块切换语法。")
        return parts.joined()
    }
}

/// 背包预置方块：导出世界/注入存档时把隐藏方块放进玩家背包指定格。
/// 默认关闭；关闭时导出字节与加此功能前完全一致。
struct InventoryPreset {
    var enabled = false
    var blockId = "minecraft:structure_block"
    /// 背包格 0..35（0..8 快捷栏，9..35 背包）。
    var slot = 0
    var count = 1
    /// 结构方块预填的结构名，空则用 ExportOptions.structureName。
    var structureName = ""

    /// 构造即钳制不变量（签名与成员式 初始化一致，调用方无感）：
    /// slot 0..35、count 1..64、blockId 非空、结构名限长。
    init(
        enabled: Bool = false,
        blockId: String = "minecraft:structure_block",
        slot: Int = 0,
        count: Int = 1,
        structureName: String = ""
    ) {
        self.enabled = enabled
        let trimmedId = blockId.trimmingCharacters(in: .whitespacesAndNewlines)
        self.blockId = trimmedId.isEmpty ? "minecraft:structure_block" : trimmedId
        self.slot = min(max(slot, 0), 35)
        self.count = min(max(count, 1), 64)
        self.structureName = String(structureName.prefix(128))
    }

    /// 字段被直接改写后重新钳制。
    func validated() -> InventoryPreset {
        InventoryPreset(
            enabled: enabled, blockId: blockId, slot: slot,
            count: count, structureName: structureName)
    }

    struct HiddenBlock: Identifiable {
        var id: String
        var label: String
    }

    /// 隐藏方块清单（id + 中文名），与安卓端对齐。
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

struct ExportOptions {
    var title: String
    var structureName: String
    var layout: LayoutKind
    var side: Int
    var mutedChannels: Set<Int>
    var soundOverrides: [Int: Sound]
    /// 移调半音数（鼓轨不移调），0 = 原调。
    var transpose: Int = 0
    /// 变速倍率，1.0 = 原速；游戏刻按 (tick-5)/speed 重算。
    var speed: Double = 1.0
    /// 每通道音量倍率 0..1，缺省 1.0。
    var channelVolumes: [Int: Double] = [:]
    var syntax: CommandSyntax = .netease
    var inventoryPreset: InventoryPreset = InventoryPreset()
    /// 多音色叠加：非鼓音符额外叠一条 layerSound（同音色不重复，
    /// 鼓不叠加），两条音量各除以 sqrt(2) 分摊，默认关。
    var layerEnabled: Bool = false
    var layerSound: Sound = .bell

    /// 构造即钳制不变量（签名与成员式 初始化一致，调用方无感，审计7-C P1-14）：
    /// side 2..2048、speed 有限正（0.1..10，非法回 1.0 防下游除法爆炸）、
    /// transpose -48..48、通道键只留 0..15、音量有限且 0..1、标题/结构名限长。
    init(
        title: String,
        structureName: String,
        layout: LayoutKind,
        side: Int,
        mutedChannels: Set<Int>,
        soundOverrides: [Int: Sound],
        transpose: Int = 0,
        speed: Double = 1.0,
        channelVolumes: [Int: Double] = [:],
        syntax: CommandSyntax = .netease,
        inventoryPreset: InventoryPreset = InventoryPreset(),
        layerEnabled: Bool = false,
        layerSound: Sound = .bell
    ) {
        self.title = String(title.prefix(256))
        self.structureName = String(structureName.prefix(128))
        self.layout = layout
        self.side = min(max(side, 2), 2048)
        self.mutedChannels = mutedChannels.filter { (0...15).contains($0) }
        self.soundOverrides = soundOverrides.filter { (0...15).contains($0.key) }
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
    }

    /// 字段被直接改写后重新钳制（var 字段无法靠构造器独占保证）。
    func validated() -> ExportOptions {
        ExportOptions(
            title: title, structureName: structureName, layout: layout,
            side: side, mutedChannels: mutedChannels,
            soundOverrides: soundOverrides, transpose: transpose,
            speed: speed, channelVolumes: channelVolumes, syntax: syntax,
            inventoryPreset: inventoryPreset, layerEnabled: layerEnabled,
            layerSound: layerSound)
    }
}

struct Estimate {
    var blocks: Int
    var sizeX: Int
    var sizeY: Int
    var sizeZ: Int
    var events: Int
    /// 未叠加时的命令数（layerEnabled 关时与 events 相同），
    /// 界面据此显示叠加涨幅。
    var baseEvents: Int = 0

    /// 非负钳制；baseEvents 未传（0）且 events>0 时按注释语义回填 events。
    func validated() -> Estimate {
        var copy = self
        copy.blocks = max(blocks, 0)
        copy.sizeX = max(sizeX, 0)
        copy.sizeY = max(sizeY, 0)
        copy.sizeZ = max(sizeZ, 0)
        copy.events = max(events, 0)
        copy.baseEvents = baseEvents > 0 ? baseEvents : copy.events
        return copy
    }
}


/// 模拟器方块（26.4.0）：与导出同一 buildBlocks+layoutPositions 口径。
struct SimBlock {
    var index: Int
    var x: Int; var y: Int; var z: Int
    var blockName: String
    var command: String
    var tick: Int
    var notes: [NoteEvent]
}

/// 模拟器整塔：方块链 + 按钮 + 尺寸 + 总刻数。
struct Simulation {
    var blocks: [SimBlock]
    var buttonX: Int; var buttonY: Int; var buttonZ: Int
    var sizeX: Int; var sizeY: Int; var sizeZ: Int
    var totalTicks: Int
    var syntax: CommandSyntax
    var layout: LayoutKind
}
