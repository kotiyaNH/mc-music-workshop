import Foundation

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

/// 命令样式三档：跟随导出格式 / 强制网易旧语法 / 强制国际版新语法。
/// 工坊无持久化时默认明确选网易旧语法；显式选择不被格式覆盖。
enum CommandStyle: String, CaseIterable, Identifiable {
    case follow
    case netease
    case international

    var id: String { rawValue }

    var label: String {
        switch self {
        case .follow: return "跟随导出格式（默认）"
        case .netease: return "网易旧语法"
        case .international: return "国际版新语法"
        }
    }

    var detail: String {
        switch self {
        case .follow:
            return "跟随格式：.mcworld 用国际新语法，平坦地图 / "
                + ".mcstructure / 注入存档用网易旧语法。"
        case .netease:
            return "网易版及同内核版本选这个（execute @a ~~~ playsound），"
                + "真机已验证能响。所有导出（含 .mcworld）都按此语法，"
                + "不会自动改；.mcworld 在国际新版可能无声。"
        case .international:
            return "仅真正的新版国际版选这个。所有导出都按此语法，"
                + "不会自动改；网易版及同内核版本会语法错误没声音。"
        }
    }

    func resolve(isMcWorld: Bool) -> CommandSyntax {
        switch self {
        case .follow: return isMcWorld ? .international : .netease
        case .netease: return .netease
        case .international: return .international
        }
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
}

/// 命令方块音乐导出：去重 -> 命令链 -> 布局 -> .mcstructure NBT；
/// 平坦地图 zip、国际版 .mcworld（塔预生成进区块）、注入解密存档副本。
/// 移植自安卓 engine/MusicExporter.kt，语义与常量逐项一致。
enum MusicExporter {

    /// mcworld 兜底结构模板的方块数上限，超过则跳过（塔已预生成）。
    private static let templateFallbackMaxBlocks = 8000

    /// 塔高（sizeY）上限。保守按旧基岩/网易版世界顶 y=255 算（国际版
    /// 现为 y=319，更宽松）：mcworld 塔底预生成在 y=10，塔高 246 时
    /// 顶层正好 y=255。超过则游戏会静默截断塔顶（命令链断裂），
    /// 必须在导出时明确报错，不能导出坏塔。与安卓 MAX_TOWER_HEIGHT 一致。
    private static let maxTowerHeight = 246

    private struct CmdBlock {
        var blockName: String
        var command: String
        var auto: Int
        var lpMode: Int
        var delay: Int
    }

    private struct Pos: Hashable {
        var x: Int
        var y: Int
        var z: Int
    }

    private struct WorldBlock {
        var name: String
        var facing: Int
        var cmd: CmdBlock?
    }

    /// 按静音/音色覆盖/移调/变速/通道音量变换后的事件（试听与导出共用）。
    /// 多音色叠加开启时：非鼓且原音色 != layerSound 的音符额外展开
    /// 一条 layerSound（pitch 按其基准音高与移调后音高重算），两条
    /// 音量各除以 sqrt(2) 并按 2 位小数口径取整；鼓不叠加，
    /// 同音色不重复。展开后再走既有去重（同刻同音色同音高合并）。
    static func effectiveNotes(_ song: MidiSong, _ opt: ExportOptions) -> [NoteEvent] {
        let speedFactor = opt.speed > 0.0 ? opt.speed : 1.0
        let base = song.notes.filter { !opt.mutedChannels.contains($0.channel) }.map { ev in
            let sound = opt.soundOverrides[ev.channel] ?? ev.sound
            let isDrums = sound == .drums
            let shiftedMidi = isDrums ? ev.midi
                : min(127, max(0, ev.midi + opt.transpose))
            let pitch = isDrums ? MidiEngine.drumPitch(ev.midi)
                : MidiEngine.pitchFor(sound, shiftedMidi)
            let tick = speedFactor == 1.0 ? ev.gameTick
                : 5 + Int((Double(ev.gameTick - 5) / speedFactor).rounded())
            let volMul = min(1.0, max(0.0, opt.channelVolumes[ev.channel] ?? 1.0))
            let volume = volMul == 1.0 ? ev.volume
                : (ev.volume * volMul * 100.0).rounded() / 100.0
            if sound == ev.sound && shiftedMidi == ev.midi &&
                tick == ev.gameTick && volume == ev.volume {
                return ev
            }
            var copy = ev
            copy.gameTick = tick
            copy.midi = shiftedMidi
            copy.sound = sound
            copy.volume = volume
            copy.pitch = pitch
            return copy
        }
        guard opt.layerEnabled, opt.layerSound != .drums else {
            return base.sorted { $0.gameTick < $1.gameTick }
        }
        var result: [NoteEvent] = []
        result.reserveCapacity(base.count * 2)
        for ev in base {
            guard ev.sound != .drums, ev.sound != opt.layerSound else {
                result.append(ev)
                continue
            }
            let sharedVolume = (ev.volume / sqrt(2.0) * 100.0).rounded() / 100.0
            var main = ev
            main.volume = sharedVolume
            result.append(main)
            var layer = ev
            layer.sound = opt.layerSound
            layer.volume = sharedVolume
            layer.pitch = MidiEngine.pitchFor(opt.layerSound, ev.midi)
            result.append(layer)
        }
        // 稳定排序，变速/展开后仍保持时间序
        return result.sorted { $0.gameTick < $1.gameTick }
    }

    private static func soundIdOf(_ ev: NoteEvent) -> String {
        ev.sound == .drums ? MidiEngine.drumSoundId(ev.midi) : ev.sound.id
    }

    private static func fmtVol(_ v: Double) -> String {
        // 与安卓一致：2 位小数去尾零 0.85 / 0.5 / 1
        var s = String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"),
                       (v * 100.0).rounded() / 100.0)
        while s.hasSuffix("0") { s.removeLast() }
        if s.hasSuffix(".") { s.removeLast() }
        return s
    }

    private static func fmtPitch(_ ev: NoteEvent) -> String {
        if ev.sound == .drums {
            return ev.pitch == Double(Int64(ev.pitch))
                ? "\(Int64(ev.pitch))" : "\(ev.pitch)"
        }
        // 3 位小数去尾零：0.472 / 2.37 / 1
        var s = String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), ev.pitch)
        while s.hasSuffix("0") { s.removeLast() }
        if s.hasSuffix(".") { s.removeLast() }
        return s
    }

    private static func commandOf(_ ev: NoteEvent, volume: Double,
                                  syntax: CommandSyntax) -> String {
        // 声源抬到眼睛高度（脚底 +1.62）：与双耳同高同点，转向声像不漂移
        if syntax == .international {
            return "execute as @a at @s positioned ~ ~1.62 ~ run playsound "
                + "note.\(soundIdOf(ev)) @s ~ ~ ~ \(fmtVol(volume)) \(fmtPitch(ev))"
        }
        // 网易版旧语法（真机实测，新 execute as/at/run 静默失败）
        return "execute @a ~ ~1.62 ~ playsound note.\(soundIdOf(ev)) @a ~~~ "
            + "\(fmtVol(volume)) \(fmtPitch(ev))"
    }

    /// 去重：同一刻同音色同音高只留一条（不同力度也合并，少一次 execute
    /// 减卡顿），音量按能量叠加 sqrt(Σv²) 封顶 1。保持时间序。
    private static func dedupCommands(
        _ notes: [NoteEvent], syntax: CommandSyntax
    ) -> [(Int, String)] {
        struct Key: Hashable { var tick: Int; var sound: String; var pitch: String }
        var order: [Key] = []
        var groups: [Key: (NoteEvent, Double)] = [:]
        for ev in notes {
            let key = Key(tick: ev.gameTick, sound: soundIdOf(ev), pitch: fmtPitch(ev))
            if let existing = groups[key] {
                groups[key] = (existing.0, existing.1 + ev.volume * ev.volume)
            } else {
                groups[key] = (ev, ev.volume * ev.volume)
                order.append(key)
            }
        }
        return order.map { key in
            let (ev, energy) = groups[key] ?? (notes[0], 0)
            let vol = min(1.0, (sqrt(energy) * 100.0).rounded() / 100.0)
            return (ev.gameTick, commandOf(ev, volume: vol, syntax: syntax))
        }
    }

    /// 导出前命令样例：与实际导出同一条链（effectiveNotes 去静音/
    /// 覆盖/移调/叠加 -> dedupCommands 合并同刻叠音 -> commandOf
    /// 按 opt.syntax 生成），取前 limit 条真实命令供界面预览。
    /// 切换语法/音色/叠加后重新调用即可，样例与导出不会对不上。
    static func commandPreview(_ song: MidiSong, _ opt: ExportOptions,
                               limit: Int = 5) -> [String] {
        guard limit > 0 else { return [] }
        let commands = dedupCommands(effectiveNotes(song, opt),
                                     syntax: opt.syntax)
        return commands.prefix(limit).map { $0.1 }
    }

    private static func buildBlocks(_ song: MidiSong, _ opt: ExportOptions) -> [CmdBlock] {
        let notes = effectiveNotes(song, opt)
        let commands = dedupCommands(notes, syntax: opt.syntax)
        var blocks: [CmdBlock] = []
        blocks.reserveCapacity(commands.count + 3)
        // 先关命令输出再播，减少输出记录开销（减卡顿）
        blocks.append(CmdBlock(
            blockName: "minecraft:command_block",
            command: opt.syntax == .international
                ? "gamerule commandblockoutput false"
                : "gamerule commandBlockOutput false",
            auto: 0, lpMode: 0, delay: 0
        ))
        blocks.append(CmdBlock(
            blockName: "minecraft:chain_command_block",
            command: "title @a title ♪ \(opt.title) ♪", auto: 1, lpMode: 2, delay: 0
        ))
        var prev = 0
        for (tick, cmd) in commands {
            blocks.append(CmdBlock(
                blockName: "minecraft:chain_command_block",
                command: cmd, auto: 1, lpMode: 2, delay: tick - prev
            ))
            prev = tick
        }
        let end = (commands.last?.0 ?? 0) + 30
        blocks.append(CmdBlock(
            blockName: "minecraft:chain_command_block",
            command: "title @a actionbar ♪ 播放结束 ♪",
            auto: 1, lpMode: 2, delay: end - prev
        ))
        return blocks
    }

    /// 自动边长：目标高度不超过约 20 层（与安卓一致）。
    static func autoSide(blocks: Int, layout: LayoutKind) -> Int {
        if layout == .spiral { return 8 }
        for s in [8, 12, 16, 20, 24, 32] {
            if (blocks + s * s - 1) / (s * s) <= 20 { return s }
        }
        return 32
    }

    private static func layoutPositions(
        count: Int, opt: ExportOptions
    ) throws -> ([Pos], Pos, [Int]) {
        let s = max(opt.side, 2)
        var positions: [Pos] = []
        positions.reserveCapacity(count)
        let button: Pos
        let size: [Int]
        if opt.layout == .dense {
            guard s % 2 == 0 else { throw EngineError("紧凑布局边长必须是偶数") }
            var y = 0
            while positions.count < count {
                let zOrder: [Int] = y % 2 == 0
                    ? Array(0..<s) : Array((0..<s).reversed())
                for (rowIdx, z) in zOrder.enumerated() {
                    let xOrder: [Int] = rowIdx % 2 == 0
                        ? Array(0..<s) : Array((0..<s).reversed())
                    for x in xOrder where positions.count < count {
                        positions.append(Pos(x: x, y: y, z: z + 1))
                    }
                }
                y += 1
            }
            button = Pos(x: 0, y: 0, z: 0) // 北面侧挂按钮
            size = [s, (positions.map { $0.y }.max() ?? 0) + 1, s + 1]
        } else {
            var x = 0
            var y = 0
            var z = s - 1
            positions.append(Pos(x: x, y: y, z: z))
            let dirs = [(1, 0), (0, -1), (-1, 0), (0, 1)]
            var run = 0
            while positions.count < count {
                let (dx, dz) = dirs[run % 4]
                var step = 0
                while step < s - 1 && positions.count < count {
                    x += dx; z += dz
                    positions.append(Pos(x: x, y: y, z: z))
                    step += 1
                }
                if positions.count >= count { break }
                y += 1
                positions.append(Pos(x: x, y: y, z: z))
                run += 1
            }
            button = Pos(x: positions[0].x, y: positions[0].y + 1, z: positions[0].z)
            // 按钮在首块上方一格（y=1）：小曲全在 y=0 时 sizeY 必须
            // 至少 2，否则按钮索引越出结构体积、折回覆盖第 2 个命令方块。
            size = [s, max(2, (positions.map { $0.y }.max() ?? 0) + 1), s]
        }
        // 塔高上限：超世界高度会被游戏静默截断，明确报错并给改法。
        guard size[1] <= maxTowerHeight else {
            throw EngineError(
                "塔高 \(size[1]) 格，超过上限 \(maxTowerHeight) 格"
                    + "（世界高度限制，塔底 y=10 时顶层不能超过 y=255），"
                    + "继续导出塔顶会被游戏截断、命令链断裂。"
                    + "请加大占地边长，或换紧凑满铺布局后重试。"
            )
        }
        // 自检：不重叠、相邻、按钮不占位且在结构体积内
        guard button.x >= 0, button.x < size[0],
              button.y >= 0, button.y < size[1],
              button.z >= 0, button.z < size[2] else {
            throw EngineError("按钮位置超出结构范围")
        }
        guard Set(positions).count == count else {
            throw EngineError("布局位置重叠")
        }
        if count > 1 {
            for i in 0..<(count - 1) {
                let a = positions[i]
                let b = positions[i + 1]
                let dist = abs(b.x - a.x) + abs(b.y - a.y) + abs(b.z - a.z)
                guard dist == 1 else { throw EngineError("布局路径不相邻") }
            }
        }
        guard !positions.contains(button) else {
            throw EngineError("按钮位置冲突")
        }
        return (positions, button, size)
    }

    /// 廉价估算：只做去重计数与尺寸公式，不生成结构（界面同步调用）。
    static func estimate(_ song: MidiSong, _ opt: ExportOptions) -> Estimate {
        let events = dedupCommands(effectiveNotes(song, opt), syntax: opt.syntax).count
        let baseEvents: Int
        if opt.layerEnabled {
            var baseOpt = opt
            baseOpt.layerEnabled = false
            baseEvents = dedupCommands(effectiveNotes(song, baseOpt),
                                       syntax: opt.syntax).count
        } else {
            baseEvents = events
        }
        let blocks = events + 3
        let s = max(opt.side, 2)
        let size: [Int]
        if opt.layout == .dense {
            size = [s, (blocks + s * s - 1) / (s * s), s + 1]
        } else {
            // 螺旋：每边 s-1 步升 1 格，模拟计数求高
            var placed = 1
            var height = 1
            while placed < blocks {
                placed += (s - 1)
                if placed >= blocks { break }
                placed += 1
                height += 1
            }
            // 与布局一致：螺旋按钮占 y=1，小曲 sizeY 至少 2
            size = [s, max(2, height), s]
        }
        return Estimate(blocks: blocks, sizeX: size[0], sizeY: size[1],
                        sizeZ: size[2], events: events,
                        baseEvents: baseEvents)
    }

    // MARK: - 小端 NBT 写入

    private final class NbtWriter {
        private(set) var buf: [UInt8] = []
        init(capacity: Int = 8192) { buf.reserveCapacity(capacity) }

        func raw(_ bytes: [UInt8]) { buf.append(contentsOf: bytes) }
        func raw(_ data: Data) { buf.append(contentsOf: data) }
        func byte(_ v: Int) { buf.append(UInt8(v & 0xFF)) }
        func shortLE(_ v: Int) {
            buf.append(UInt8(v & 0xFF))
            buf.append(UInt8((v >> 8) & 0xFF))
        }
        func intLE(_ v: Int) {
            let u = UInt32(bitPattern: Int32(truncatingIfNeeded: v))
            for i in 0..<4 { buf.append(UInt8((u >> UInt32(8 * i)) & 0xFF)) }
        }
        func longLE(_ v: Int64) {
            let u = UInt64(bitPattern: v)
            for i in 0..<8 { buf.append(UInt8((u >> UInt64(8 * i)) & 0xFF)) }
        }
        func name(_ s: String) {
            let b = [UInt8](s.utf8)
            shortLE(b.count)
            raw(b)
        }
        func floatLE(_ v: Float) {
            intLE(Int(Int32(bitPattern: v.bitPattern)))
        }
        func tByte(_ n: String, _ v: Int) { byte(1); name(n); byte(v) }
        func tShort(_ n: String, _ v: Int) { byte(2); name(n); shortLE(v) }
        func tInt(_ n: String, _ v: Int) { byte(3); name(n); intLE(v) }
        func tLong(_ n: String, _ v: Int64) { byte(4); name(n); longLE(v) }
        func tFloat(_ n: String, _ v: Float) { byte(5); name(n); floatLE(v) }
        func tStr(_ n: String, _ v: String) { byte(8); name(n); name(v) }
        func listStart(_ n: String, elemType: Int, count: Int) {
            byte(9); name(n); byte(elemType); intLE(count)
        }
        func tListStr(_ n: String, _ vals: [String]) {
            byte(9); name(n); byte(8); intLE(vals.count)
            for v in vals { name(v) }
        }
        func tListInt(_ n: String, _ vals: [Int]) {
            byte(9); name(n); byte(3); intLE(vals.count)
            for v in vals { intLE(v) }
        }
        func compoundStart(_ n: String) {
            byte(10)
            if n.isEmpty { shortLE(0) } else { name(n) }
        }
        func compoundEnd() { byte(0) }
        func bytes() -> Data { Data(buf) }
    }

    private static func writeCommandBlockFields(
        _ w: NbtWriter, block: CmdBlock, x: Int, y: Int, z: Int
    ) {
        w.tStr("Command", block.command)
        w.tStr("CustomName", "")
        w.tByte("ExecuteOnFirstTick", 0)
        w.tInt("LPCommandMode", block.lpMode)
        w.tByte("LPCondionalMode", 0)
        w.tByte("LPRedstoneMode", block.auto != 0 ? 0 : 1)
        w.tLong("LastExecution", 0)
        w.tStr("LastOutput", "")
        w.tListStr("LastOutputParams", [])
        w.tInt("SuccessCount", 0)
        w.tInt("TickDelay", block.delay)
        w.tByte("TrackOutput", 0) // 不记录输出，减卡顿
        w.tInt("Version", 19)
        w.tByte("auto", block.auto)
        w.tByte("conditionMet", 1)
        w.tByte("conditionalMode", 0)
        w.tStr("id", "CommandBlock")
        w.tByte("isMovable", 1)
        w.tByte("powered", 0)
        w.tInt("x", x); w.tInt("y", y); w.tInt("z", z)
    }

    private static let facingOf: [Pos: Int] = [
        Pos(x: 0, y: 1, z: 0): 1,
        Pos(x: 0, y: 0, z: -1): 2,
        Pos(x: 0, y: 0, z: 1): 3,
        Pos(x: -1, y: 0, z: 0): 4,
        Pos(x: 1, y: 0, z: 0): 5,
    ]

    private static func facings(positions: [Pos]) -> [Int] {
        (0..<positions.count).map { i in
            if i + 1 < positions.count {
                let a = positions[i]
                let b = positions[i + 1]
                return facingOf[Pos(x: b.x - a.x, y: b.y - a.y, z: b.z - a.z)] ?? 5
            }
            return 5
        }
    }

    static func buildStructure(
        song: MidiSong,
        opt: ExportOptions,
        onProgress: @escaping ExportProgress,
        checkCancelled: () throws -> Void = {}
    ) throws -> Data {
        onProgress(0.02, "生成命令链…")
        let blocks = buildBlocks(song, opt)
        try checkCancelled()
        return try buildStructureFromBlocks(
            blocks, opt: opt, onProgress: onProgress,
            checkCancelled: checkCancelled, from: 0.05, to: 1
        )
    }

    /// 已有命令块时直接生成结构，避免重复 buildBlocks（mcworld 兜底模板复用）。
    private static func buildStructureFromBlocks(
        _ blocks: [CmdBlock],
        opt: ExportOptions,
        onProgress: @escaping ExportProgress,
        checkCancelled: () throws -> Void,
        from: Float,
        to: Float
    ) throws -> Data {
        func prog(_ f: Float, _ stage: String) {
            onProgress(from + (to - from) * f, stage)
        }
        prog(0.05, "布局命令方块塔…")
        let (positions, button, size) = try layoutPositions(count: blocks.count, opt: opt)
        let sx = size[0]
        let sy = size[1]
        let sz = size[2]
        let buttonFacing = opt.layout == .dense ? 2 : 1
        let blockFacings = facings(positions: positions)

        var palette: [(String, Int)] = []
        var paletteIndex: [String: Int] = [:]
        func paletteId(_ blockName: String, _ facing: Int) -> Int {
            let key = "\(blockName)|\(facing)"
            if let existing = paletteIndex[key] { return existing }
            palette.append((blockName, facing))
            paletteIndex[key] = palette.count - 1
            return palette.count - 1
        }

        func idxOf(_ p: Pos) -> Int { p.x * sy * sz + p.y * sz + p.z }
        var indices = [Int](repeating: -1, count: sx * sy * sz)
        let bpd = NbtWriter(capacity: blocks.count * 320)
        for (i, block) in blocks.enumerated() {
            let p = positions[i]
            indices[idxOf(p)] = paletteId(block.blockName, blockFacings[i])
            // block_entity_data（字段照幻想市现有命令方块抄写）
            bpd.compoundStart("\(idxOf(p))")
            bpd.compoundStart("block_entity_data")
            writeCommandBlockFields(bpd, block: block, x: p.x, y: p.y, z: p.z)
            bpd.compoundEnd()
            bpd.compoundEnd()
            if i % 2000 == 1999 {
                try checkCancelled()
                prog(0.1 + 0.6 * Float(i + 1) / Float(blocks.count),
                     "写入方块实体 \(i + 1)/\(blocks.count)…")
            }
        }
        indices[idxOf(button)] = paletteId("minecraft:stone_button", buttonFacing)
        prog(0.72, "组装结构 NBT…")

        let w = NbtWriter()
        w.compoundStart("")
        w.tInt("format_version", 1)
        w.tListInt("size", size)
        w.compoundStart("structure")
        // block_indices: 两层 int list
        w.byte(9); w.name("block_indices"); w.byte(9); w.intLE(2)
        w.byte(3); w.intLE(indices.count)
        for v in indices { w.intLE(v) }
        w.byte(3); w.intLE(indices.count)
        for _ in indices { w.intLE(-1) }
        // entities: 空 compound list
        w.byte(9); w.name("entities"); w.byte(10); w.intLE(0)
        w.compoundStart("palette")
        w.compoundStart("default")
        w.byte(9); w.name("block_palette"); w.byte(10); w.intLE(palette.count)
        for (blockName, facing) in palette {
            w.tStr("name", blockName)
            w.compoundStart("states")
            if blockName == "minecraft:stone_button" {
                w.tByte("button_pressed_bit", 0)
            } else {
                w.tByte("conditional_bit", 0)
            }
            w.tInt("facing_direction", facing)
            w.compoundEnd()
            w.tInt("val", 1)
            w.tInt("version", 17959425)
            w.compoundEnd()
        }
        w.compoundStart("block_position_data")
        w.raw(bpd.bytes())
        w.compoundEnd() // block_position_data
        w.compoundEnd() // default
        w.compoundEnd() // palette
        w.compoundEnd() // structure
        w.tListInt("structure_world_origin", [0, 0, 0])
        w.compoundEnd() // root
        prog(0.9, "回读校验结构…")
        let bytes = w.bytes()
        try verifyStructure(bytes, expectedBlocks: blocks.count, expectedSize: size)
        prog(1, "结构生成完成")
        return bytes
    }

    /// 回读校验（流式跳读，不建字典）：核对 size 与方块实体数。
    private static func verifyStructure(
        _ bytes: Data, expectedBlocks: Int, expectedSize: [Int]
    ) throws {
        let (sizeList, entityCount) = try NbtReader(data: bytes).scanStructure()
        guard sizeList == expectedSize else {
            throw EngineError("结构 size 回读不一致")
        }
        guard entityCount == expectedBlocks else {
            throw EngineError("方块实体数回读不一致: \(entityCount) != \(expectedBlocks)")
        }
    }

    // MARK: - 背包预置方块（~local_player）

    /// Bedrock 玩家记录键：值为小端 NBT root compound。
    private static let localPlayerKey = Data("~local_player".utf8)

    private static func presetSlot(_ opt: ExportOptions) -> Int {
        min(35, max(0, opt.inventoryPreset.slot))
    }

    private static func presetCount(_ opt: ExportOptions) -> Int {
        min(64, max(1, opt.inventoryPreset.count))
    }

    private static func presetSize(
        _ song: MidiSong, _ opt: ExportOptions
    ) -> (Int, Int, Int) {
        let est = estimate(song, opt)
        return (est.sizeX, est.sizeY, est.sizeZ)
    }

    /// 空物品 compound 载荷（字段 + 结束符），slot 为 nil 时不写 Slot
    /// （Armor / Mainhand / Offhand 的空位无 Slot）。
    private static func writeEmptyItem(_ w: NbtWriter, slot: Int?) {
        w.tByte("Count", 0)
        w.tShort("Damage", 0)
        w.tStr("Name", "")
        if let slot = slot { w.tByte("Slot", slot) }
        w.tByte("WasPickedUp", 0)
        w.compoundEnd()
    }

    /// 预置物品 compound 载荷（字段 + 结束符）。
    private static func writePresetItem(
        _ w: NbtWriter, opt: ExportOptions, size: (Int, Int, Int), slot: Int
    ) {
        let preset = opt.inventoryPreset
        w.compoundStart("Block")
        w.tStr("name", preset.blockId)
        w.compoundStart("states")
        switch preset.blockId {
        case "minecraft:structure_block":
            w.tStr("structure_block_type", "load")
        case "minecraft:command_block", "minecraft:chain_command_block",
             "minecraft:repeating_command_block":
            w.tByte("conditional_bit", 0)
            w.tInt("facing_direction", 0)
        case "minecraft:light_block":
            w.tInt("block_light_level", 15)
        default:
            break
        }
        w.compoundEnd() // states
        w.tShort("val", 0)
        w.tInt("version", 18168865)
        w.compoundEnd() // Block
        w.tByte("Count", presetCount(opt))
        w.tShort("Damage", 0)
        w.tStr("Name", preset.blockId)
        w.tByte("Slot", slot)
        w.tByte("WasPickedUp", 0)
        if preset.blockId == "minecraft:structure_block" {
            w.compoundStart("tag")
            w.tByte("animationMode", 0)
            w.tFloat("animationSeconds", 0)
            w.tInt("data", 2)
            w.tStr("dataField", "")
            w.tByte("ignoreEntities", 0)
            w.tFloat("integrity", 100)
            w.tByte("isPowered", 0)
            w.tByte("mirror", 0)
            w.tInt("redstoneSaveMode", 0)
            w.tByte("removeBlocks", 0)
            w.tByte("rotation", 0)
            w.tLong("seed", 0)
            w.tByte("showBoundingBox", 1)
            w.tStr("structureName", preset.structureName.isEmpty
                ? opt.structureName : preset.structureName)
            w.tInt("xStructureOffset", 0)
            w.tInt("xStructureSize", size.0)
            w.tInt("yStructureOffset", 0)
            w.tInt("yStructureSize", size.1)
            w.tInt("zStructureOffset", 0)
            w.tInt("zStructureSize", size.2)
            w.compoundEnd() // tag
        }
        w.compoundEnd()
    }

    /// Inventory 列表字段：36 格，指定格放预置物品，其余格优先原样保留
    /// 已有物品原始字节（注入时），没有则写空位。
    private static func writeInventoryList(
        _ w: NbtWriter, opt: ExportOptions, size: (Int, Int, Int),
        existingItems: [Int: [UInt8]] = [:]
    ) {
        w.listStart("Inventory", elemType: 10, count: 36)
        for slot in 0..<36 {
            if slot == presetSlot(opt) {
                writePresetItem(w, opt: opt, size: size, slot: slot)
            } else if let raw = existingItems[slot] {
                w.raw(raw)
            } else {
                writeEmptyItem(w, slot: slot)
            }
        }
    }

    /// 合成默认玩家 NBT（新鲜存档 / 注入时找不到玩家记录用）：
    /// 创造模式、出生点 (0,10,0)、背包指定格放预置方块。
    private static func defaultPlayerNbt(
        opt: ExportOptions, size: (Int, Int, Int)
    ) -> Data {
        let w = NbtWriter()
        w.compoundStart("")
        w.tShort("Air", 300)
        w.listStart("Armor", elemType: 10, count: 5)
        for _ in 0..<5 { writeEmptyItem(w, slot: nil) }
        w.listStart("Attributes", elemType: 10, count: 1)
        w.tFloat("Base", 20)
        w.tFloat("Current", 20)
        w.tFloat("DefaultMax", 20)
        w.tFloat("DefaultMin", 0)
        w.tFloat("Max", 20)
        w.tFloat("Min", 0)
        w.tStr("Name", "minecraft:health")
        w.compoundEnd()
        w.tInt("DimensionId", 0)
        w.listStart("EnderChestInventory", elemType: 10, count: 27)
        for slot in 0..<27 { writeEmptyItem(w, slot: slot) }
        w.tFloat("FallDistance", 0)
        writeInventoryList(w, opt: opt, size: size)
        w.listStart("Mainhand", elemType: 10, count: 1)
        writeEmptyItem(w, slot: nil)
        w.listStart("Offhand", elemType: 10, count: 1)
        writeEmptyItem(w, slot: nil)
        w.tByte("OnGround", 1)
        w.tInt("PlayerGameMode", 1)
        w.listStart("Pos", elemType: 5, count: 3)
        w.floatLE(0.5); w.floatLE(10); w.floatLE(0.5)
        w.listStart("Rotation", elemType: 5, count: 2)
        w.floatLE(0); w.floatLE(0)
        let slot = presetSlot(opt)
        w.tInt("SelectedInventorySlot", slot < 9 ? slot : 0)
        w.tInt("SpawnX", 0)
        w.tInt("SpawnY", 10)
        w.tInt("SpawnZ", 0)
        w.tLong("UniqueID", -1)
        w.compoundStart("abilities")
        for name in ["attackmobs", "attackplayers", "build", "doorsandswitches",
                     "instabuild", "invulnerable", "mayfly", "mine", "op",
                     "opencontainers", "teleport"] {
            w.tByte(name, 1)
        }
        w.tFloat("flySpeed", 0.05)
        w.tByte("flying", 0)
        w.tByte("lightning", 0)
        w.tFloat("verticalFlySpeed", 1)
        w.tFloat("walkSpeed", 0.1)
        w.compoundEnd() // abilities
        w.tListStr("definitions", ["+minecraft:player"])
        w.tStr("format_version", "1.12.0")
        w.tStr("identifier", "minecraft:player")
        w.tInt("permissionsLevel", 2)
        w.tInt("playerPermissionsLevel", 2)
        w.compoundEnd() // root
        return w.bytes()
    }

    /// 原始字节跨度扫描器：只定位字段边界、不解码值，注入时逐字段原样
    /// 拼接，未知字段字节级保留。任何越界/未知类型都抛错放弃预置。
    private struct NbtParseFailure: Error {}

    private struct RawField {
        var name: String
        var type: Int
        var start: Int
        var payloadStart: Int
        var end: Int
    }

    private struct RawNbtScanner {
        let data: [UInt8]
        var pos = 0

        mutating func readByte() throws -> Int {
            guard pos < data.count else { throw NbtParseFailure() }
            defer { pos += 1 }
            return Int(data[pos])
        }

        mutating func readShortLength() throws -> Int {
            guard pos + 2 <= data.count else { throw NbtParseFailure() }
            let value = Int(data[pos]) | (Int(data[pos + 1]) << 8)
            pos += 2
            return value
        }

        mutating func readInt32() throws -> Int {
            guard pos + 4 <= data.count else { throw NbtParseFailure() }
            var value: UInt32 = 0
            for i in 0..<4 {
                value |= UInt32(data[pos + i]) << UInt32(8 * i)
            }
            pos += 4
            return Int(Int32(bitPattern: value))
        }

        mutating func skipBytes(_ count: Int) throws {
            guard count >= 0, pos + count <= data.count else {
                throw NbtParseFailure()
            }
            pos += count
        }

        mutating func readName() throws -> String {
            let length = try readShortLength()
            guard pos + length <= data.count else { throw NbtParseFailure() }
            let name = String(decoding: data[pos..<(pos + length)], as: UTF8.self)
            pos += length
            return name
        }

        mutating func skipPayload(
            _ type: Int, fieldName: String?, depth: Int
        ) throws {
            guard depth <= 64 else { throw NbtParseFailure() }
            switch type {
            case 1:
                try skipBytes(1)
            case 2:
                try skipBytes(2)
            case 3, 5:
                try skipBytes(4)
            case 4, 6:
                try skipBytes(8)
            case 7:
                try skipBytes(try readInt32())
            case 8:
                // 真实存档 scriptData 是 type8 但 int32 长度，
                // 其余字符串是 short 长度
                let length = fieldName == "scriptData"
                    ? try readInt32() : try readShortLength()
                try skipBytes(length)
            case 9:
                let elemType = try readByte()
                let length = try readInt32()
                guard length >= 0, length <= data.count else {
                    throw NbtParseFailure()
                }
                for _ in 0..<length {
                    try skipPayload(elemType, fieldName: nil, depth: depth + 1)
                }
            case 10:
                while true {
                    let fieldType = try readByte()
                    if fieldType == 0 { break }
                    let name = try readName()
                    try skipPayload(fieldType, fieldName: name, depth: depth + 1)
                }
            case 11:
                let length = try readInt32()
                guard length >= 0, length <= (data.count - pos) / 4 else {
                    throw NbtParseFailure()
                }
                pos += 4 * length
            case 12:
                let length = try readInt32()
                guard length >= 0, length <= (data.count - pos) / 8 else {
                    throw NbtParseFailure()
                }
                pos += 8 * length
            default:
                throw NbtParseFailure()
            }
        }

        /// 读 compound 载荷的字段跨度（pos 停在结束符之后）。
        mutating func readCompoundFields(depth: Int) throws -> [RawField] {
            var fields: [RawField] = []
            while true {
                let start = pos
                let type = try readByte()
                if type == 0 { break }
                let name = try readName()
                let payloadStart = pos
                try skipPayload(type, fieldName: name, depth: depth)
                fields.append(RawField(
                    name: name, type: type, start: start,
                    payloadStart: payloadStart, end: pos
                ))
            }
            return fields
        }
    }

    /// 替换已有玩家 NBT 的 Inventory 指定格，其余字段原始字节原样保留；
    /// 解析失败返回 nil（放弃预置，不让导出失败）。
    private static func patchPlayerInventory(
        _ data: Data, opt: ExportOptions, size: (Int, Int, Int)
    ) -> Data? {
        do {
            return try patchPlayerInventoryOrThrow(data, opt: opt, size: size)
        } catch {
            return nil
        }
    }

    private static func patchPlayerInventoryOrThrow(
        _ data: Data, opt: ExportOptions, size: (Int, Int, Int)
    ) throws -> Data {
        var scanner = RawNbtScanner(data: [UInt8](data))
        guard try scanner.readByte() == 10 else { throw NbtParseFailure() }
        _ = try scanner.readName()
        let headerEnd = scanner.pos
        let fields = try scanner.readCompoundFields(depth: 0)
        let rootEnd = scanner.pos
        let inventoryFields = fields.filter { $0.name == "Inventory" }
        guard inventoryFields.count <= 1 else { throw NbtParseFailure() }

        var existingItems: [Int: [UInt8]] = [:]
        if let inventory = inventoryFields.first {
            guard inventory.type == 9 else { throw NbtParseFailure() }
            var invScanner = RawNbtScanner(data: scanner.data)
            invScanner.pos = inventory.payloadStart
            let elemType = try invScanner.readByte()
            let count = try invScanner.readInt32()
            guard elemType == 10, count >= 0, count <= 36 else {
                throw NbtParseFailure()
            }
            for _ in 0..<count {
                let itemStart = invScanner.pos
                let itemFields = try invScanner.readCompoundFields(depth: 1)
                let slotFields = itemFields.filter { $0.name == "Slot" }
                guard slotFields.count == 1, slotFields[0].type == 1 else {
                    throw NbtParseFailure()
                }
                let slot = Int(Int8(
                    bitPattern: scanner.data[slotFields[0].payloadStart]
                ))
                guard (0...35).contains(slot), existingItems[slot] == nil else {
                    throw NbtParseFailure()
                }
                existingItems[slot] = Array(scanner.data[itemStart..<invScanner.pos])
            }
            guard invScanner.pos == inventory.end else {
                throw NbtParseFailure()
            }
        }

        let inventoryWriter = NbtWriter()
        writeInventoryList(
            inventoryWriter, opt: opt, size: size, existingItems: existingItems
        )
        let inventoryField = inventoryWriter.bytes()
        var out = Data()
        out.append(contentsOf: scanner.data[0..<headerEnd])
        for field in fields {
            if field.name == "Inventory" {
                out.append(inventoryField)
            } else {
                out.append(contentsOf: scanner.data[field.start..<field.end])
            }
        }
        if inventoryFields.isEmpty { out.append(inventoryField) }
        out.append(0)
        if rootEnd < scanner.data.count {
            out.append(contentsOf: scanner.data[rootEnd..<scanner.data.count])
        }
        return out
    }

    // MARK: - 平坦地图 zip（网易版）

    static func buildFlatWorldZip(
        song: MidiSong,
        opt: ExportOptions,
        levelDatTemplate: Data,
        onProgress: @escaping ExportProgress,
        checkCancelled: () throws -> Void = {}
    ) throws -> Data {
        let template = try buildStructure(song: song, opt: opt, onProgress: { p, stage in
            onProgress(p * 0.65, stage)
        }, checkCancelled: checkCancelled)
        let worldName = String("音乐演示-\(opt.title)".prefix(32))
        let levelDat = try patchLevelDat(levelDatTemplate, worldName: worldName)
        let key = Data("structuretemplate_\(opt.structureName)".utf8)
        var records: [(Data, Data)] = [(key, template)]
        if opt.inventoryPreset.enabled {
            records.append((localPlayerKey, defaultPlayerNbt(
                opt: opt, size: presetSize(song, opt)
            )))
        }
        onProgress(0.68, "打包数据库…")
        let table = try LevelDb.buildTable(
            records: records, seqStart: 1
        ) { f in
            onProgress(0.68 + 0.17 * f, "打包数据库…")
        }
        try checkCancelled()
        let manifest = LevelDb.buildFreshManifest(
            table, lastSequence: Int64(records.count)
        )
        onProgress(0.87, "压缩存档 zip…")
        let zip = ZipArchive.write(entries: [
            .init(name: "level.dat", data: levelDat),
            .init(name: "level.dat_old", data: levelDat),
            .init(name: "levelname.txt", data: Data(worldName.utf8)),
            .init(name: "db/000003.ldb", data: table.bytes),
            .init(name: "db/MANIFEST-000001", data: manifest),
            .init(name: "db/CURRENT", data: Data("MANIFEST-000001\n".utf8)),
            .init(name: "db/000002.log", data: Data()),
            .init(name: "db/LOCK", data: Data()),
            .init(name: "db/presets.json", data: Data("{}".utf8)),
        ])
        onProgress(1, "导出完成")
        return zip
    }

    /// 改 level.dat 的 LevelName（模板其余字段已是平坦/创造/出生点配置）。
    private static func patchLevelDat(_ template: Data, worldName: String) throws -> Data {
        let data = [UInt8](template)
        guard data.count > 8 else { throw EngineError("level.dat 模板损坏") }
        let marker: [UInt8] = [8, 9, 0] + [UInt8]("LevelName".utf8)
        guard let at = indexOf(data, marker) else {
            throw EngineError("level.dat 模板缺少 LevelName")
        }
        let lenAt = at + marker.count
        let oldLen = Int(data[lenAt]) | (Int(data[lenAt + 1]) << 8)
        let newName = [UInt8](worldName.utf8)
        var out: [UInt8] = []
        out.append(contentsOf: data[0..<lenAt])
        out.append(UInt8(newName.count & 0xFF))
        out.append(UInt8((newName.count >> 8) & 0xFF))
        out.append(contentsOf: newName)
        out.append(contentsOf: data[(lenAt + 2 + oldLen)..<data.count])
        // 头部 8 字节：版本 + NBT 长度
        let nbtLen = out.count - 8
        for i in 0..<4 {
            out[4 + i] = UInt8((nbtLen >> (8 * i)) & 0xFF)
        }
        return Data(out)
    }

    private static func indexOf(_ haystack: [UInt8], _ needle: [UInt8]) -> Int? {
        guard needle.count <= haystack.count else { return nil }
        for i in 0...(haystack.count - needle.count) {
            var matched = true
            for j in needle.indices where haystack[i + j] != needle[j] {
                matched = false
                break
            }
            if matched { return i }
        }
        return nil
    }

    // MARK: - 国际版 .mcworld（塔预生成在出生点旁）

    /// 国际版基岩存档：平坦地面区块 + 命令方块塔直接写进区块
    /// （subchunk + 方块实体），进游戏按按钮即播；同时附结构模板记录兜底。
    /// 命令用国际版语法（opt.syntax 应为 .international，调用方保证）。
    /// 塔底 y=10（草方块 y=9 之上），出生点 (0,10,0)，塔在出生点北侧 z>=4。
    static func buildMcWorld(
        song: MidiSong,
        opt: ExportOptions,
        levelDatTemplate: Data,
        onProgress: @escaping ExportProgress,
        checkCancelled: () throws -> Void = {}
    ) throws -> Data {
        onProgress(0.02, "生成命令链…")
        let blocks = buildBlocks(song, opt)
        try checkCancelled()
        onProgress(0.08, "布局命令方块塔…")
        let (positions, button, size) = try layoutPositions(count: blocks.count, opt: opt)
        let originX = -size[0] / 2
        let originY = 10
        let originZ = 4
        let buttonFacing = opt.layout == .dense ? 2 : 1
        let blockFacings = facings(positions: positions)

        // 一次按区块分组：键 (chunkX, chunkZ)，值 本地索引 -> 方块。
        // 本地索引打包 (subY<<12)|(lx<<8)|(lz<<4)|ly。
        var byChunk: [Int64: [Int: WorldBlock]] = [:]
        var entitiesByChunk: [Int64: [(Int, Int, Int)]] = [:]
        func chunkId(_ cx: Int, _ cz: Int) -> Int64 {
            (Int64(cx) << 32) | Int64(UInt32(bitPattern: Int32(cz)))
        }
        func floorDiv(_ a: Int, _ b: Int) -> Int {
            var q = a / b
            if (a % b != 0) && ((a < 0) != (b < 0)) { q -= 1 }
            return q
        }
        func putWorld(_ wx: Int, _ wy: Int, _ wz: Int, _ wb: WorldBlock) {
            let cx = floorDiv(wx, 16)
            let cz = floorDiv(wz, 16)
            let lx = wx - cx * 16
            let lz = wz - cz * 16
            let subY = floorDiv(wy, 16)
            let ly = wy - subY * 16
            let localIdx = (subY << 12) | (lx << 8) | (lz << 4) | ly
            byChunk[chunkId(cx, cz), default: [:]][localIdx] = wb
            if wb.cmd != nil {
                entitiesByChunk[chunkId(cx, cz), default: []].append((wx, wy, wz))
            }
        }
        for (i, block) in blocks.enumerated() {
            let p = positions[i]
            putWorld(
                originX + p.x, originY + p.y, originZ + p.z,
                WorldBlock(name: block.blockName, facing: blockFacings[i], cmd: block)
            )
            if i % 4000 == 3999 {
                try checkCancelled()
                onProgress(0.08 + 0.12 * Float(i + 1) / Float(blocks.count),
                           "按区块分组 \(i + 1)/\(blocks.count)…")
            }
        }
        putWorld(
            originX + button.x, originY + button.y, originZ + button.z,
            WorldBlock(name: "minecraft:stone_button", facing: buttonFacing, cmd: nil)
        )
        onProgress(0.22, "生成区块…")

        // 区块范围：覆盖出生点与塔，并留一圈平坦地面
        let minChunkX = floorDiv(originX, 16) - 1
        let maxChunkX = floorDiv(originX + size[0] - 1, 16) + 1
        let minChunkZ = -1
        let maxChunkZ = floorDiv(originZ + size[2] - 1, 16) + 1
        let chunkTotal = (maxChunkX - minChunkX + 1) * (maxChunkZ - minChunkZ + 1)
        var chunkDone = 0
        var records: [(Data, Data)] = []
        for chunkX in minChunkX...maxChunkX {
            for chunkZ in minChunkZ...maxChunkZ {
                try checkCancelled()
                let id = chunkId(chunkX, chunkZ)
                let towerHere = byChunk[id] ?? [:]
                var subIndices: Set<Int> = [0]
                for localIdx in towerHere.keys { subIndices.insert(localIdx >> 12) }
                for subY in subIndices.sorted() {
                    let value = buildSubChunk(towerHere: towerHere, subY: subY)
                    records.append((chunkKey(chunkX, chunkZ, tag: 0x2F, subY: subY), value))
                }
                // 方块实体（命令方块），按 y/z/x 排序与安卓一致
                if var entityPositions = entitiesByChunk[id], !entityPositions.isEmpty {
                    entityPositions.sort {
                        if $0.1 != $1.1 { return $0.1 < $1.1 }
                        if $0.2 != $1.2 { return $0.2 < $1.2 }
                        return $0.0 < $1.0
                    }
                    let out = NbtWriter(capacity: entityPositions.count * 320)
                    for (wx, wy, wz) in entityPositions {
                        let cx = floorDiv(wx, 16)
                        let cz = floorDiv(wz, 16)
                        let subY = floorDiv(wy, 16)
                        let localIdx = (subY << 12) | ((wx - cx * 16) << 8) |
                            ((wz - cz * 16) << 4) | (wy - subY * 16)
                        if let wb = towerHere[localIdx], let cmd = wb.cmd {
                            out.raw(commandBlockEntityNbt(x: wx, y: wy, z: wz, block: cmd))
                        }
                    }
                    records.append((chunkKey(chunkX, chunkZ, tag: 0x31, subY: nil), out.bytes()))
                }
                // Data2D：高度图（草方块 y=9，高度 10）+ 生物群系（1=平原）
                var data2d = [UInt8](repeating: 0, count: 512 + 256)
                for i in 0..<256 {
                    data2d[i * 2] = 10
                    data2d[512 + i] = 1
                }
                records.append((chunkKey(chunkX, chunkZ, tag: 0x2D, subY: nil), Data(data2d)))
                // 区块版本 + 完成状态，防止游戏重新生成覆盖
                records.append((chunkKey(chunkX, chunkZ, tag: 0x2C, subY: nil), Data([40])))
                records.append((chunkKey(chunkX, chunkZ, tag: 0x36, subY: nil),
                                Data([2, 0, 0, 0]))) // FinalizedState: Done
                chunkDone += 1
                onProgress(0.22 + 0.33 * Float(chunkDone) / Float(chunkTotal),
                           "生成区块 \(chunkDone)/\(chunkTotal)…")
            }
        }
        // 结构模板兜底：小曲附带；大曲跳过——塔已预生成在区块里。
        if blocks.count <= templateFallbackMaxBlocks {
            let template = try buildStructureFromBlocks(
                blocks, opt: opt, onProgress: onProgress,
                checkCancelled: checkCancelled, from: 0.55, to: 0.72
            )
            let templateKey = Data("structuretemplate_\(opt.structureName)".utf8)
            records.append((templateKey, template))
        } else {
            onProgress(0.6, "大曲跳过兜底模板（塔已预生成）…")
        }
        if opt.inventoryPreset.enabled {
            records.append((localPlayerKey, defaultPlayerNbt(
                opt: opt, size: (size[0], size[1], size[2])
            )))
        }
        try checkCancelled()
        let worldName = String("音乐演示-\(opt.title)".prefix(32))
        let levelDat = try patchLevelDatIntl(levelDatTemplate, worldName: worldName)
        onProgress(0.74, "打包数据库…")
        let table = try LevelDb.buildTable(records: records, seqStart: 1) { f in
            onProgress(0.74 + 0.14 * f, "打包数据库…")
        }
        try checkCancelled()
        let manifest = LevelDb.buildFreshManifest(
            table, lastSequence: Int64(records.count)
        )
        onProgress(0.9, "压缩存档 zip…")
        let zip = ZipArchive.write(entries: [
            .init(name: "level.dat", data: levelDat),
            .init(name: "level.dat_old", data: levelDat),
            .init(name: "levelname.txt", data: Data(worldName.utf8)),
            .init(name: "db/000003.ldb", data: table.bytes),
            .init(name: "db/MANIFEST-000001", data: manifest),
            .init(name: "db/CURRENT", data: Data("MANIFEST-000001\n".utf8)),
            .init(name: "db/000002.log", data: Data()),
            .init(name: "db/LOCK", data: Data()),
        ])
        onProgress(1, "导出完成")
        return zip
    }

    private static func chunkKey(_ chunkX: Int, _ chunkZ: Int,
                                 tag: Int, subY: Int?) -> Data {
        var out = Data()
        for i in 0..<4 {
            out.append(UInt8((UInt32(bitPattern: Int32(chunkX)) >> UInt32(8 * i)) & 0xFF))
        }
        for i in 0..<4 {
            out.append(UInt8((UInt32(bitPattern: Int32(chunkZ)) >> UInt32(8 * i)) & 0xFF))
        }
        out.append(UInt8(tag & 0xFF))
        if let subY = subY { out.append(UInt8(subY & 0xFF)) }
        return out
    }

    /// subchunk value（version 8，单层 palette）。索引顺序 (x<<8)|(z<<4)|y。
    /// 地面层（基岩 y=0、泥土 1..8、草 9）按世界 y 直接算。
    private static func buildSubChunk(towerHere: [Int: WorldBlock], subY: Int) -> Data {
        var palette: [(String, Int)] = []
        var paletteIndex: [String: Int] = [:]
        func paletteId(_ name: String, _ facing: Int) -> Int {
            let key = "\(name)|\(facing)"
            if let existing = paletteIndex[key] { return existing }
            palette.append((name, facing))
            paletteIndex[key] = palette.count - 1
            return palette.count - 1
        }
        _ = paletteId("minecraft:air", 0)
        var indices = [Int](repeating: 0, count: 4096)
        let baseY = subY * 16
        for lx in 0...15 {
            for lz in 0...15 {
                for ly in 0...15 {
                    let wb = towerHere[(subY << 12) | (lx << 8) | (lz << 4) | ly]
                    let worldY = baseY + ly
                    if let wb = wb {
                        indices[(lx << 8) | (lz << 4) | ly] = paletteId(wb.name, wb.facing)
                    } else if worldY == 0 {
                        indices[(lx << 8) | (lz << 4) | ly] = paletteId("minecraft:bedrock", 0)
                    } else if worldY >= 1 && worldY <= 8 {
                        indices[(lx << 8) | (lz << 4) | ly] = paletteId("minecraft:dirt", 0)
                    } else if worldY == 9 {
                        indices[(lx << 8) | (lz << 4) | ly] = paletteId("minecraft:grass_block", 0)
                    } else {
                        indices[(lx << 8) | (lz << 4) | ly] = 0
                    }
                }
            }
        }
        var bits = 1
        while (1 << bits) < palette.count { bits += 1 }
        let blocksPerWord = 32 / bits
        let wordCount = (4096 + blocksPerWord - 1) / blocksPerWord
        var words = [UInt32](repeating: 0, count: wordCount)
        for i in indices.indices {
            let wordIdx = i / blocksPerWord
            let shift = (i % blocksPerWord) * bits
            words[wordIdx] |= UInt32(indices[i]) << UInt32(shift)
        }
        let out = NbtWriter(capacity: 4096)
        out.byte(8) // subchunk version
        out.byte(1) // layer count
        out.byte(bits << 1) // palette header: bits<<1 | runtime(0)
        for word in words { out.intLE(Int(Int32(bitPattern: word))) }
        out.intLE(palette.count)
        for (blockName, facing) in palette {
            out.compoundStart("")
            out.tStr("name", blockName)
            out.compoundStart("states")
            switch blockName {
            case "minecraft:command_block", "minecraft:chain_command_block":
                out.tByte("conditional_bit", 0)
                out.tInt("facing_direction", facing)
            case "minecraft:stone_button":
                out.tByte("button_pressed_bit", 0)
                out.tInt("facing_direction", facing)
            case "minecraft:bedrock":
                out.tByte("infiniburn_bit", 0)
            default:
                break
            }
            out.compoundEnd()
            out.tInt("version", 17959425)
            out.compoundEnd()
        }
        return out.bytes()
    }

    /// 命令方块方块实体 NBT（字段与结构模板内一致，坐标为世界坐标）。
    private static func commandBlockEntityNbt(
        x: Int, y: Int, z: Int, block: CmdBlock
    ) -> Data {
        let w = NbtWriter()
        w.compoundStart("")
        writeCommandBlockFields(w, block: block, x: x, y: y, z: z)
        w.compoundEnd()
        return w.bytes()
    }

    /// 国际版 level.dat：改名、清网易字段、草方块新名、出生点/创造/命令开关。
    private static func patchLevelDatIntl(_ template: Data, worldName: String) throws -> Data {
        guard template.count > 8 else { throw EngineError("level.dat 模板损坏") }
        let nbtData = template.subdata(in: (template.startIndex + 8)..<template.endIndex)
        let root = try NbtReader(data: nbtData).readTypedRootFields()
        var fields = root.filter {
            !$0.0.hasPrefix("netease") && $0.0 != "prid"
        }
        func setField(_ name: String, _ value: NbtValue) {
            if let idx = fields.firstIndex(where: { $0.0 == name }) {
                fields[idx] = (name, value)
            } else {
                fields.append((name, value))
            }
        }
        setField("LevelName", .str(worldName))
        setField("SpawnX", .intVal(0))
        setField("SpawnY", .intVal(10))
        setField("SpawnZ", .intVal(0))
        setField("GameType", .intVal(1))
        setField("ForceGameType", .byteVal(1))
        setField("cheatsEnabled", .byteVal(1))
        setField("commandsEnabled", .byteVal(1))
        setField("commandblocksenabled", .byteVal(1))
        if let idx = fields.firstIndex(where: { $0.0 == "FlatWorldLayers" }),
           case .str(let flat) = fields[idx].1 {
            fields[idx] = ("FlatWorldLayers", .str(
                flat.replacingOccurrences(
                    of: "minecraft:grass\"", with: "minecraft:grass_block\""
                )
            ))
        }
        let nbt = NbtTypedWriter.writeCompound(name: "", fields: fields)
        var out = Data()
        // 头部：存储版本 10 + NBT 长度
        for i in 0..<4 { out.append(UInt8((10 >> (8 * i)) & 0xFF)) }
        for i in 0..<4 { out.append(UInt8((nbt.count >> (8 * i)) & 0xFF)) }
        out.append(nbt)
        return out
    }

    // MARK: - 注入解密存档副本

    static func injectIntoSaveZip(
        saveZip: Data,
        song: MidiSong,
        opt: ExportOptions,
        onProgress: @escaping ExportProgress,
        checkCancelled: () throws -> Void = {}
    ) throws -> Data {
        // 解开存档 zip（保留全部条目原样，只动 db/）
        var entries = try ZipArchive.read(saveZip)
        func entryData(_ name: String) -> Data? {
            entries.first { $0.name == name }?.data
        }
        let dbPrefix: String
        if entryData("db/CURRENT") != nil {
            dbPrefix = "db/"
        } else if let found = entries.first(where: { $0.name.hasSuffix("db/CURRENT") }) {
            dbPrefix = String(found.name.dropLast("CURRENT".count))
        } else {
            throw EngineError("存档里找不到 db/CURRENT，不是解密存档")
        }
        // WAL 检查：db/*.log 非空说明还有未落盘到 SSTable 的记录，
        // 本注入只扫 .ldb/.sst、不回放 WAL，直接注入会丢这部分数据
        // 甚至损坏存档。拒绝注入，让用户先正常退出游戏再重新导出。
        if let wal = entries.first(where: { entry in
            !entry.data.isEmpty && entry.name.hasPrefix(dbPrefix)
                && !entry.name.dropFirst(dbPrefix.count).contains("/")
                && entry.name.lowercased().hasSuffix(".log")
        }) {
            let walName = String(wal.name.dropFirst(dbPrefix.count))
            throw EngineError(
                "存档数据库还有未落盘的日志（db/\(walName) 非空），"
                    + "直接注入可能丢数据或损坏存档，已拒绝注入。"
                    + "请先在游戏里打开这个存档，正常保存退出后，"
                    + "再重新导出/解密存档，然后重试注入。"
            )
        }
        let template = try buildStructure(song: song, opt: opt, onProgress: { p, stage in
            onProgress(p * 0.45, stage)
        }, checkCancelled: checkCancelled)
        guard let currentData = entryData(dbPrefix + "CURRENT") else {
            throw EngineError("存档里找不到 db/CURRENT，不是解密存档")
        }
        let manifestName = String(decoding: currentData, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let manifestBytes = entryData(dbPrefix + manifestName) else {
            throw EngineError("存档缺少 MANIFEST 文件")
        }
        let info = try LevelDb.parseManifest(manifestBytes)
        let maxExisting = entries
            .filter { $0.name.hasPrefix(dbPrefix) }
            .compactMap { LevelDb.fileNumberOf(String($0.name.dropFirst(dbPrefix.count))) }
            .max() ?? 0
        let newFileNum = max(info.nextFile, maxExisting + 1)
        // 扫描存活表最大 sequence，避免与已有记录冲突；预置开启时
        // 顺带找 ~local_player 最新一条（internal key = userkey + 8 字节
        // tag，seq = tag>>8，type = tag&0xff，须为 1=put）。
        var maxSeq = info.lastSequence
        var existingPlayer: Data? = nil
        var existingPlayerSeq: Int64 = -1
        for num in info.liveTables {
            let padded = String(format: "%06lld", locale: Locale(identifier: "en_US_POSIX"), num)
            guard let tableBytes = entryData(dbPrefix + padded + ".ldb")
                ?? entryData(dbPrefix + padded + ".sst") else { continue }
            for (ikey, value) in try LevelDb.readTable(tableBytes)
            where ikey.count >= 8 {
                var tag: UInt64 = 0
                for i in 0..<8 {
                    tag |= UInt64(ikey[ikey.endIndex - 8 + i]) << UInt64(8 * i)
                }
                let recordSeq = Int64(bitPattern: tag >> 8)
                if recordSeq > maxSeq { maxSeq = recordSeq }
                if opt.inventoryPreset.enabled,
                   ikey.count == localPlayerKey.count + 8,
                   ikey.prefix(localPlayerKey.count) == localPlayerKey,
                   tag & 0xFF == 1,
                   recordSeq > existingPlayerSeq {
                    existingPlayer = value
                    existingPlayerSeq = recordSeq
                }
            }
        }
        onProgress(0.62, "扫描原存档数据库…")
        try checkCancelled()
        let key = Data("structuretemplate_\(opt.structureName)".utf8)
        var records: [(Data, Data)] = [(key, template)]
        if opt.inventoryPreset.enabled {
            let size = presetSize(song, opt)
            if let existingPlayer = existingPlayer {
                // 解析失败则放弃预置（不写玩家记录），导出照常完成
                if let patched = patchPlayerInventory(
                    existingPlayer, opt: opt, size: size
                ) {
                    records.append((localPlayerKey, patched))
                }
            } else {
                records.append((localPlayerKey, defaultPlayerNbt(
                    opt: opt, size: size
                )))
            }
        }
        let seq = maxSeq + 1
        onProgress(0.66, "打包数据库…")
        let table = try LevelDb.buildTable(
            records: records, seqStart: seq
        ) { f in
            onProgress(0.66 + 0.16 * f, "打包数据库…")
        }
        let edit = LevelDb.buildVersionEdit(
            nextFile: newFileNum + 1,
            lastSequence: seq + Int64(records.count) - 1,
            fileNum: newFileNum,
            fileSize: Int64(table.bytes.count),
            smallest: table.smallest,
            largest: table.largest
        )
        let newTableName = dbPrefix + String(
            format: "%06lld.ldb", locale: Locale(identifier: "en_US_POSIX"), newFileNum
        )
        entries.append(ZipArchive.Entry(name: newTableName, data: table.bytes))
        if let idx = entries.firstIndex(where: { $0.name == dbPrefix + manifestName }) {
            entries[idx].data = LevelDb.appendLogRecord(manifestBytes, payload: edit)
        }
        try checkCancelled()
        onProgress(0.85, "压缩存档 zip…")
        let zip = ZipArchive.write(entries: entries)
        onProgress(1, "导出完成")
        return zip
    }
}

// MARK: - 小端 NBT 读取（回读校验 / level.dat 回写用）

/// 带类型 NBT 值（level.dat 解析后原样回写用，保类型与顺序）。
indirect enum NbtValue {
    case byteVal(Int)
    case shortVal(Int)
    case intVal(Int)
    case longVal(Int64)
    case floatVal(UInt32)   // 原始位模式
    case doubleVal(UInt64)  // 原始位模式
    case byteArrayVal(Data)
    case str(String)
    case listVal(Int, [NbtValue])
    case compoundVal([(String, NbtValue)])
    case intArrayVal([Int])
    case longArrayVal([Int64])
}

final class NbtReader {
    private let data: [UInt8]
    private var pos = 0

    init(data: Data) { self.data = [UInt8](data) }

    /// 流式扫描结构 NBT：返回 (size 列表, block_position_data 条目数)。
    func scanStructure() throws -> ([Int], Int) {
        let type = nextByte()
        guard type == 10 else { throw EngineError("NBT 根不是 compound") }
        _ = readName()
        var sizeList: [Int] = []
        var entityCount = -1
        while true {
            let fieldType = nextByte()
            if fieldType == 0 { break }
            switch readName() {
            case "size":
                let elemType = nextByte()
                let len = readIntRaw()
                sizeList = try (0..<len).map { _ in
                    guard elemType == 3 else {
                        throw EngineError("size 元素不是 int")
                    }
                    return readIntRaw()
                }
            case "structure":
                entityCount = scanStructureBody()
            default:
                skipPayload(fieldType)
            }
        }
        return (sizeList, entityCount)
    }

    private func scanStructureBody() -> Int {
        var entityCount = -1
        while true {
            let fieldType = nextByte()
            if fieldType == 0 { break }
            if readName() == "palette" {
                while true {
                    let paletteType = nextByte()
                    if paletteType == 0 { break }
                    if readName() == "default" {
                        while true {
                            let defaultType = nextByte()
                            if defaultType == 0 { break }
                            if readName() == "block_position_data" {
                                entityCount = 0
                                while true {
                                    let entryType = nextByte()
                                    if entryType == 0 { break }
                                    _ = readName()
                                    skipPayload(entryType)
                                    entityCount += 1
                                }
                            } else {
                                skipPayload(defaultType)
                            }
                        }
                    } else {
                        skipPayload(paletteType)
                    }
                }
            } else {
                skipPayload(fieldType)
            }
        }
        return entityCount
    }

    private func nextByte() -> Int {
        guard pos < data.count else { return 0 }
        defer { pos += 1 }
        return Int(data[pos])
    }

    private func readIntRaw() -> Int {
        var v: UInt32 = 0
        for i in 0..<4 where pos + i < data.count {
            v |= UInt32(data[pos + i]) << UInt32(8 * i)
        }
        pos += 4
        return Int(Int32(bitPattern: v))
    }

    private func readIntRawAt(_ offset: Int) -> Int {
        var v: UInt32 = 0
        for i in 0..<4 where offset + i < data.count {
            v |= UInt32(data[offset + i]) << UInt32(8 * i)
        }
        return Int(Int32(bitPattern: v))
    }

    private func skipName() {
        guard pos + 2 <= data.count else { pos = data.count; return }
        let len = Int(data[pos]) | (Int(data[pos + 1]) << 8)
        pos += 2 + len
    }

    private func readName() -> String {
        guard pos + 2 <= data.count else { pos = data.count; return "" }
        let len = Int(data[pos]) | (Int(data[pos + 1]) << 8)
        pos += 2
        let end = min(pos + len, data.count)
        let s = String(decoding: data[pos..<end], as: UTF8.self)
        pos += len
        return s
    }

    private func skipPayload(_ type: Int) {
        switch type {
        case 1: pos += 1
        case 2: pos += 2
        case 3, 5: pos += 4
        case 4, 6: pos += 8
        case 7: pos += 4 + readIntRawAt(pos)
        case 8: skipName()
        case 9:
            let elemType = nextByte()
            let len = readIntRaw()
            for _ in 0..<len { skipPayload(elemType) }
        case 10:
            while true {
                let fieldType = nextByte()
                if fieldType == 0 { break }
                skipName()
                skipPayload(fieldType)
            }
        case 11: pos += 4 + 4 * readIntRawAt(pos)
        case 12: pos += 4 + 8 * readIntRawAt(pos)
        default: pos = data.count
        }
    }

    /// 带类型读取根 compound 字段（level.dat 回写用）。
    func readTypedRootFields() throws -> [(String, NbtValue)] {
        let type = nextByte()
        guard type == 10 else { throw EngineError("NBT 根不是 compound") }
        _ = readName()
        return try readTypedCompound()
    }

    private func readTypedCompound() throws -> [(String, NbtValue)] {
        var fields: [(String, NbtValue)] = []
        while true {
            let type = nextByte()
            if type == 0 { break }
            let fieldName = readName()
            fields.append((fieldName, try readTypedPayload(type)))
        }
        return fields
    }

    private func readTypedPayload(_ type: Int) throws -> NbtValue {
        switch type {
        case 1:
            return .byteVal(nextByte())
        case 2:
            let v = Int(data[pos]) | (Int(data[pos + 1]) << 8)
            pos += 2
            return .shortVal(v)
        case 3:
            return .intVal(readIntRaw())
        case 4:
            var v: UInt64 = 0
            for i in 0..<8 { v |= UInt64(data[pos + i]) << UInt64(8 * i) }
            pos += 8
            return .longVal(Int64(bitPattern: v))
        case 5:
            let bits = UInt32(bitPattern: Int32(readIntRaw()))
            return .floatVal(bits)
        case 6:
            var bits: UInt64 = 0
            for i in 0..<8 { bits |= UInt64(data[pos + i]) << UInt64(8 * i) }
            pos += 8
            return .doubleVal(bits)
        case 7:
            let len = readIntRaw()
            let bytes = Data(data[pos..<min(pos + len, data.count)])
            pos += len
            return .byteArrayVal(bytes)
        case 8:
            return .str(readName())
        case 9:
            let elemType = nextByte()
            let len = readIntRaw()
            var items: [NbtValue] = []
            items.reserveCapacity(max(len, 0))
            for _ in 0..<len { items.append(try readTypedPayload(elemType)) }
            return .listVal(elemType, items)
        case 10:
            return .compoundVal(try readTypedCompound())
        case 11:
            let len = readIntRaw()
            return .intArrayVal((0..<len).map { _ in readIntRaw() })
        case 12:
            let len = readIntRaw()
            var values: [Int64] = []
            for _ in 0..<len {
                if case .longVal(let v) = try readTypedPayload(4) {
                    values.append(v)
                }
            }
            return .longArrayVal(values)
        default:
            throw EngineError("未知 NBT 类型 \(type)")
        }
    }
}

enum NbtTypedWriter {
    static func writeCompound(name: String, fields: [(String, NbtValue)]) -> Data {
        var out = Data()
        out.append(10)
        writeName(&out, name)
        writeFields(&out, fields)
        out.append(0)
        return out
    }

    private static func writeName(_ out: inout Data, _ name: String) {
        let bytes = [UInt8](name.utf8)
        out.append(UInt8(bytes.count & 0xFF))
        out.append(UInt8((bytes.count >> 8) & 0xFF))
        out.append(contentsOf: bytes)
    }

    private static func writeFields(_ out: inout Data, _ fields: [(String, NbtValue)]) {
        for (fieldName, value) in fields {
            out.append(UInt8(typeOf(value)))
            writeName(&out, fieldName)
            writePayload(&out, value)
        }
    }

    private static func typeOf(_ value: NbtValue) -> Int {
        switch value {
        case .byteVal: return 1
        case .shortVal: return 2
        case .intVal: return 3
        case .longVal: return 4
        case .floatVal: return 5
        case .doubleVal: return 6
        case .byteArrayVal: return 7
        case .str: return 8
        case .listVal: return 9
        case .compoundVal: return 10
        case .intArrayVal: return 11
        case .longArrayVal: return 12
        }
    }

    private static func writeIntLE(_ out: inout Data, _ v: Int) {
        let u = UInt32(bitPattern: Int32(truncatingIfNeeded: v))
        for i in 0..<4 { out.append(UInt8((u >> UInt32(8 * i)) & 0xFF)) }
    }

    private static func writeLongLE(_ out: inout Data, _ v: Int64) {
        let u = UInt64(bitPattern: v)
        for i in 0..<8 { out.append(UInt8((u >> UInt64(8 * i)) & 0xFF)) }
    }

    private static func writePayload(_ out: inout Data, _ value: NbtValue) {
        switch value {
        case .byteVal(let v):
            out.append(UInt8(v & 0xFF))
        case .shortVal(let v):
            out.append(UInt8(v & 0xFF))
            out.append(UInt8((v >> 8) & 0xFF))
        case .intVal(let v):
            writeIntLE(&out, v)
        case .longVal(let v):
            writeLongLE(&out, v)
        case .floatVal(let bits):
            writeIntLE(&out, Int(Int32(bitPattern: bits)))
        case .doubleVal(let bits):
            writeLongLE(&out, Int64(bitPattern: bits))
        case .byteArrayVal(let bytes):
            writeIntLE(&out, bytes.count)
            out.append(bytes)
        case .str(let s):
            writeName(&out, s)
        case .listVal(let elemType, let items):
            out.append(UInt8(elemType & 0xFF))
            writeIntLE(&out, items.count)
            for item in items { writePayload(&out, item) }
        case .compoundVal(let fields):
            writeFields(&out, fields)
            out.append(0)
        case .intArrayVal(let values):
            writeIntLE(&out, values.count)
            for v in values { writeIntLE(&out, v) }
        case .longArrayVal(let values):
            writeIntLE(&out, values.count)
            for v in values { writeLongLE(&out, v) }
        }
    }
}
