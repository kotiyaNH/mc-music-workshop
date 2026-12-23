import Foundation

/// 命令方块音乐导出：去重 -> 命令链 -> 布局 -> .mcstructure NBT；
/// 网易平坦世界 zip / 国际版 .mcworld（塔均预生成进区块）、
/// 注入解密存档副本。
/// 移植自安卓 engine/MusicExporter.kt，语义与常量逐项一致。
enum MusicExporter {

    /// mcworld 兜底结构模板的方块数上限，超过则跳过（塔已预生成）。
    private static let templateFallbackMaxBlocks = 8000

    /// 塔高（sizeY）上限。保守按旧基岩/网易版世界顶 y=255 算（国际版
    /// 现为 y=319，更宽松）：mcworld 塔底预生成在 y=10，塔高 246 时
    /// 顶层正好 y=255。超过则游戏会静默截断塔顶（命令链断裂），
    /// 必须在导出时明确报错，不能导出坏塔。与安卓 MAX_TOWER_HEIGHT 一致。
    static let maxTowerHeight = 246

    /// 塔高接近上限的预警线（估算界面提示长曲已自动放大边长）。
    static let towerHeightWarn = 220

    /// 分配前总量上限（移植安卓 checkLayoutLimits，kt:36,43）：
    /// 命令块 <= 150000、结构体积 <= 800 万格、边长 2..2048。
    /// 旧版 iOS 只有螺旋结构 1200 万格一限，估算/模拟/世界
    /// zip 无拦截，长曲在分配阶段被系统杀或整数溢出崩溃。
    static let maxExportBlocks = 150_000
    static let maxStructureVolume = 8_000_000
    static let maxLayoutSide = 2048
    /// 旧名保留（外部引用兼容），口径已与安卓体积上限统一。
    static let maxSpiralVolume = maxStructureVolume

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
        // 入口钳制（审计 P2-8）：speed NaN/无穷/极小会让 tick
        // 换算 Int(Double) 溢出崩溃或全曲塌到同一刻；transpose
        // 极端值 ev.midi + transpose 溢出。先钳到合理域再算。
        let speedFactor = opt.speed.isFinite
            ? min(20.0, max(0.05, opt.speed)) : 1.0
        let transpose = min(127, max(-127, opt.transpose))
        // 音量归零（原曲力度 0 / 通道音量拉到 0）不生成命令：
        // volume<=0 的 playsound 本就无声，只白占命令方块（同安卓）
        let base = song.notes.filter {
            !opt.mutedChannels.contains($0.channel)
                && $0.volume.isFinite && $0.volume > 0
        }.map { ev in
            let sound = opt.soundOverrides[ev.channel] ?? ev.sound
            let isDrums = sound == .drums
            let clampedMidi = min(127, max(0, ev.midi))
            let shiftedMidi = isDrums ? clampedMidi
                : min(127, max(0, clampedMidi + transpose))
            let pitch = isDrums ? MidiEngine.drumPitch(clampedMidi)
                : MidiEngine.pitchFor(sound, shiftedMidi)
            // 负 tick 钳到 0；变速结果钳到有限域再转 Int，
            // 防极端 gameTick/speed 溢出崩溃（delay 亦非负）。
            let baseTick = min(100_000_000, max(0, ev.gameTick))
            let scaled = speedFactor == 1.0 ? Double(baseTick)
                : 5.0 + (Double(baseTick - 5) / speedFactor).rounded()
            let tick = Int(min(100_000_000.0, max(0.0, scaled)))
            let rawVolMul = opt.channelVolumes[ev.channel] ?? 1.0
            let volMul = rawVolMul.isFinite
                ? min(1.0, max(0.0, rawVolMul)) : 1.0
            let volume = volMul == 1.0 ? ev.volume
                : (ev.volume * volMul * 100.0).rounded() / 100.0
            if sound == ev.sound && shiftedMidi == ev.midi &&
                tick == ev.gameTick && volume == ev.volume &&
                ev.pitch.isFinite {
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
            // 通道音量倍率乘完可能归零（取整到 0.00），同样滤掉
            return base.filter { $0.volume > 0 }
                .sorted { $0.gameTick < $1.gameTick }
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
        // 稳定排序，变速/展开后仍保持时间序；叠加分摊取整
        // 后归零的同样不导出
        return result.filter { $0.volume > 0 }
            .sorted { $0.gameTick < $1.gameTick }
    }

    /// 文件名净化（曲名/存档名 -> 文件名基底，同安卓口径）：
    /// 非法字符与控制字符换下划线，首尾空格/点去掉（防 ".."
    /// 路径穿越与隐藏文件），按 UTF-8 字节截断，空则回落。
    static func sanitizeFileBase(_ raw: String, fallback: String) -> String {
        let invalid = CharacterSet(charactersIn: "\\/:*?\"<>|")
            .union(.controlCharacters)
        var cleaned = String(String.UnicodeScalarView(
            raw.unicodeScalars.map { scalar in
                invalid.contains(scalar) ? "_" : scalar
            }))
        // 首尾空格/点一次性切除（旧版逐字 removeFirst/removeLast
        // + 每删一字重算 utf8.count，超长粘贴名 O(n^2) 卡界面；
        // 同安卓一次性截断口径 kt:150-176）。
        cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        var view = Substring(cleaned)
        while let first = view.first, first == "." || first == " " {
            view = view.dropFirst()
        }
        while let last = view.last, last == "." || last == " " {
            view = view.dropLast()
        }
        cleaned = String(view)
        let reserved: Set<String> = [
            "CON", "PRN", "AUX", "NUL",
            "COM1", "COM2", "COM3", "COM4", "COM5",
            "COM6", "COM7", "COM8", "COM9",
            "LPT1", "LPT2", "LPT3", "LPT4", "LPT5",
            "LPT6", "LPT7", "LPT8", "LPT9",
        ]
        if reserved.contains(cleaned.uppercased()) { cleaned += "_" }
        // 基底最多 120 字节，给后缀与扩展名留余量；按标量
        // 累计字节一次性截断，不拆多字节字符。
        cleaned = truncateUtf8(cleaned, maxBytes: 120)
        var tail = Substring(cleaned)
        while let last = tail.last, last == "." || last == " " {
            tail = tail.dropLast()
        }
        cleaned = String(tail)
        return cleaned.isEmpty ? fallback : cleaned
    }

    /// 按 UTF-8 字节上限截断（不拆标量），单次扫描 O(n)。
    private static func truncateUtf8(_ s: String, maxBytes: Int) -> String {
        if s.utf8.count <= maxBytes { return s }
        var bytes = 0
        var end = s.unicodeScalars.startIndex
        for scalar in s.unicodeScalars {
            let n = scalar.utf8.count
            if bytes + n > maxBytes { break }
            bytes += n
            end = s.unicodeScalars.index(after: end)
        }
        return String(s.unicodeScalars[..<end])
    }

    /// 结构名净化限长（审计 P1-9）：模板键与预置结构名共用
    /// 同一净化结果，两处才对得上。控制字符/空白/路径分隔符
    /// 换下划线（防键名穿越与游戏内加载名对不上），保留命名
    /// 空间冒号与中文（默认名 mystructure:音乐），限 64 字，
    /// 空则回落默认名。超长旧版会让预置 NBT 字符串超限整单失败。
    private static func sanitizeStructureName(_ raw: String) -> String {
        let bad = CharacterSet.controlCharacters
            .union(.whitespacesAndNewlines)
            .union(CharacterSet(charactersIn: "/\\"))
        var cleaned = String(String.UnicodeScalarView(
            raw.unicodeScalars.map { scalar in
                bad.contains(scalar) ? "_" : scalar
            }))
        cleaned = String(cleaned.prefix(64))
        while cleaned.hasPrefix(".") || cleaned.hasPrefix("_") {
            cleaned.removeFirst()
        }
        while cleaned.hasSuffix(".") || cleaned.hasSuffix("_") {
            cleaned.removeLast()
        }
        return cleaned.isEmpty ? "mystructure:music" : cleaned
    }

    /// 实际生效结构名：预置名非空优先，否则用导出结构名，
    /// 统一净化（模板键/预置 tag 两处必须同值）。
    private static func effectiveStructureName(
        _ opt: ExportOptions, presetFirst: Bool = false
    ) -> String {
        if presetFirst, !opt.inventoryPreset.structureName.isEmpty {
            return sanitizeStructureName(opt.inventoryPreset.structureName)
        }
        return sanitizeStructureName(opt.structureName)
    }

    /// 命令内曲名净化：换行/控制字符会截断 title 命令，换空格；
    /// 超长截断到 64 字（title 命令过长游戏显示不全，且防
    /// 异常长曲名把命令/NBT 字符串撑爆）。
    private static func sanitizeCommandTitle(_ raw: String) -> String {
        let cleaned = raw.unicodeScalars.map { scalar -> String in
            CharacterSet.controlCharacters.contains(scalar)
                ? " " : String(scalar)
        }.joined().trimmingCharacters(in: .whitespacesAndNewlines)
        let truncated = String(cleaned.prefix(64))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return truncated.isEmpty ? "音乐" : truncated
    }

    private static func soundIdOf(_ ev: NoteEvent) -> String {
        ev.sound == .drums ? MidiEngine.drumSoundId(ev.midi) : ev.sound.id
    }

    private static func fmtVol(_ v: Double) -> String {
        // 与安卓一致：2 位小数去尾零 0.85 / 0.5 / 1；
        // NaN/无穷钳到有限域，不让 nan/inf 进命令
        let safe = v.isFinite ? min(1.0, max(0.0, v)) : 0.0
        var s = String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"),
                       (safe * 100.0).rounded() / 100.0)
        while s.hasSuffix("0") { s.removeLast() }
        if s.hasSuffix(".") { s.removeLast() }
        return s
    }

    private static func fmtPitch(_ ev: NoteEvent) -> String {
        // pitch NaN 旧版鼓分支 Int64(NaN) 崩溃、非鼓把 nan
        // 写进命令；钳到有限域（真实 pitch 远在此范围内）。
        let pitch = ev.pitch.isFinite
            ? min(1000.0, max(0.0, ev.pitch)) : 1.0
        if ev.sound == .drums {
            return pitch == Double(Int64(pitch))
                ? "\(Int64(pitch))" : "\(pitch)"
        }
        // 3 位小数去尾零：0.472 / 2.37 / 1
        var s = String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), pitch)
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
        return order.compactMap { key in
            guard let (ev, energy) = groups[key] else { return nil }
            let vol = min(1.0, (sqrt(energy) * 100.0).rounded() / 100.0)
            // 合并取整后音量归零的命令不导出（无声白占块）
            guard vol > 0 else { return nil }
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
        // 首条 gamerule 与正式导出一致（同安卓样例口径）
        let head = opt.syntax == .international
            ? "gamerule commandblockoutput false"
            : "gamerule commandBlockOutput false"
        let commands = dedupCommands(effectiveNotes(song, opt),
                                     syntax: opt.syntax)
        return [head] + commands.prefix(limit).map { $0.1 }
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
            command: "title @a title ♪ \(sanitizeCommandTitle(opt.title)) ♪",
            auto: 1, lpMode: 2, delay: 0
        ))
        var prev = 0
        for (tick, cmd) in commands {
            blocks.append(CmdBlock(
                blockName: "minecraft:chain_command_block",
                command: cmd, auto: 1, lpMode: 2, delay: max(0, tick - prev)
            ))
            prev = max(prev, tick)
        }
        let end = min(100_000_030, max(0, commands.last?.0 ?? 0) + 30)
        blocks.append(CmdBlock(
            blockName: "minecraft:chain_command_block",
            command: "title @a actionbar ♪ 播放结束 ♪",
            auto: 1, lpMode: 2, delay: max(0, end - prev)
        ))
        return blocks
    }


    /// 构建模拟数据（26.4.0 MC 模拟器）：复用 buildBlocks 命令链与
    /// layoutPositions 真实坐标，模拟看到的塔 = 导出的塔。
    static func buildSimulation(_ song: MidiSong,
                                _ opt: ExportOptions) throws -> Simulation {
        let blocks = buildBlocks(song, opt)
        let (positions, button, size) = try layoutPositions(
            count: blocks.count, opt: opt)
        let notes = effectiveNotes(song, opt)
        var groups: [String: (NoteEvent, Double)] = [:]
        var order: [String] = []
        for ev in notes {
            let key = "\(ev.gameTick)|\(soundIdOf(ev))|\(fmtPitch(ev))"
            if let existing = groups[key] {
                groups[key] = (existing.0,
                               existing.1 + ev.volume * ev.volume)
            } else {
                groups[key] = (ev, ev.volume * ev.volume)
                order.append(key)
            }
        }
        var deduped: [NoteEvent] = []
        for key in order {
            guard var pair = groups[key] else { continue }
            pair.0.volume = min(1.0, (sqrt(pair.1) * 100.0).rounded() / 100.0)
            // 与 dedupCommands 同口径：归零不占命令块，防错位
            if pair.0.volume > 0 { deduped.append(pair.0) }
        }
        var tick = 0
        var simBlocks: [SimBlock] = []
        simBlocks.reserveCapacity(blocks.count)
        for (i, block) in blocks.enumerated() {
            tick += block.delay
            let pos = positions[i]
            var blockNotes: [NoteEvent] = []
            if i >= 2, i < blocks.count - 1, i - 2 < deduped.count {
                blockNotes = [deduped[i - 2]]
            }
            simBlocks.append(SimBlock(
                index: i, x: pos.x, y: pos.y, z: pos.z,
                blockName: block.blockName, command: block.command,
                tick: tick, notes: blockNotes))
        }
        return Simulation(
            blocks: simBlocks,
            buttonX: button.x, buttonY: button.y, buttonZ: button.z,
            sizeX: size[0], sizeY: size[1], sizeZ: size[2],
            totalTicks: tick, syntax: opt.syntax, layout: opt.layout)
    }

    /// 螺旋塔高：每升 1 格正好放 s 个块，高 = ceil(blocks/s)，
    /// 小曲因按钮占 y=1 至少 2（同安卓）。
    private static func spiralHeight(blocks: Int, side: Int) -> Int {
        // (blocks-1)/side+1 与 ceil 等价且不溢出（极端 blocks）
        max(2, (max(1, blocks) - 1) / max(1, side) + 1)
    }

    /// 塔高不超过上限所需的最小边长（螺旋取偶数与界面口径一致）。
    private static func minSideForTower(
        blocks: Int, layout: LayoutKind
    ) -> Int {
        // 全程 checked 口径：旧版 s*s 在极端 blocks 下溢出崩溃，
        // 且逐 +2 试探对巨值是天文循环。改除法先行 + 开方定界。
        let b = max(1, blocks)
        if layout == .spiral {
            let need = (b - 1) / maxTowerHeight + 1
            return max(8, need % 2 == 0 ? need : need + 1)
        }
        // ceil(b/s^2) <= 246  <=>  s^2 >= ceil(b/246)
        let needArea = (b - 1) / maxTowerHeight + 1
        var s = Int(Double(needArea).squareRoot().rounded(.up))
        if s < 2 { s = 2 }
        if s % 2 != 0 { s += 1 }
        while Int64(s) * Int64(s) < Int64(needArea) { s += 2 }
        while s > 2, Int64(s - 2) * Int64(s - 2) >= Int64(needArea) {
            s -= 2
        }
        return s
    }

    /// 实际布局边长：所选边长太小会让长曲塔高超限必失败时，
    /// 自动放大到塔高 <= 上限（估算与布局共用，含手动边长）。
    static func effectiveSide(blocks: Int, opt: ExportOptions) -> Int {
        // side 先钳到上限域：极端持久化值（Int.max 等）旧版
        // dense 奇数 +1 直接溢出；超限的真实值由
        // checkLayoutLimits 在导出入口明确报错，不在此静默吞。
        var chosen = min(max(opt.side, 2), maxLayoutSide)
        if opt.layout == .dense, chosen % 2 != 0 { chosen += 1 }
        return max(chosen, minSideForTower(blocks: blocks,
                                           layout: opt.layout))
    }

    /// 分配前上限校验（移植安卓 checkLayoutLimits kt:387-411，
    /// 估算标记与布局共用口径）：块数/边长/预测体积超限在
    /// 分配 positions/indices 前抛错，不等 OOM/溢出。返回实际边长。
    private static func checkLayoutLimits(
        count: Int, opt: ExportOptions
    ) throws -> Int {
        guard count >= 1, count <= maxExportBlocks else {
            throw EngineError(
                "命令块 \(count) 个，超过上限 \(maxExportBlocks) 个，"
                    + "继续导出会内存不足。请删减音符/关叠加，"
                    + "或拆分曲目后重试。")
        }
        guard opt.side <= maxLayoutSide else {
            throw EngineError("布局边长 \(opt.side) 不合理，无法导出")
        }
        let s = effectiveSide(blocks: count, opt: opt)
        guard s >= 2, s <= maxLayoutSide else {
            throw EngineError("布局边长 \(s) 不合理，无法导出")
        }
        let sizeY = opt.layout == .dense
            ? (count - 1) / (s * s) + 1
            : spiralHeight(blocks: count, side: s)
        let sizeZ = opt.layout == .dense ? s + 1 : s
        let volume = Int64(s) * Int64(sizeY) * Int64(sizeZ)
        guard volume <= Int64(maxStructureVolume) else {
            throw EngineError(
                "结构体积 \(s)×\(sizeY)×\(sizeZ)=\(volume) 格，"
                    + "超过上限 \(maxStructureVolume) 格，"
                    + "继续导出会内存不足。"
                    + (opt.layout == .spiral
                        ? "螺旋布局长曲占地随块数平方膨胀，"
                            + "请换紧凑满铺布局后重试。"
                        : "请删减音符或拆分曲目后重试。"))
        }
        return s
    }

    /// 超限原因（nil=未超限）：estimate 签名非 throwing（调用方
    /// WorkshopStore 同步调用，改签名会破其他文件），故估算走
    /// 「返回真实块数 + 本标记可查」方案，导出/模拟入口在
    /// layoutPositions 内抛错拦截。界面后续可直接显示本原因。
    static func layoutLimitError(
        blocks: Int, opt: ExportOptions
    ) -> String? {
        do {
            _ = try checkLayoutLimits(count: blocks, opt: opt)
            return nil
        } catch let error as EngineError {
            return error.message
        } catch {
            return "布局超过导出上限"
        }
    }

    /// 自动边长：紧凑目标高度不超过约 20 层；螺旋默认 8，
    /// 长曲按块数放大到塔高 <= 上限（旧版固定 8，超约 1968
    /// 块必超高失败）。与安卓一致。
    static func autoSide(blocks: Int, layout: LayoutKind) -> Int {
        if layout == .spiral {
            return minSideForTower(blocks: blocks, layout: layout)
        }
        for s in [8, 12, 16, 20, 24, 32] {
            if (max(1, blocks) - 1) / (s * s) + 1 <= 20 { return s }
        }
        return max(32, minSideForTower(blocks: blocks, layout: layout))
    }

    private static func layoutPositions(
        count: Int, opt: ExportOptions
    ) throws -> ([Pos], Pos, [Int]) {
        // 分配前先过块数/边长/体积上限（P0-3，同安卓）；
        // 长曲自动放大边长，塔高必 <= 上限
        let s = try checkLayoutLimits(count: count, opt: opt)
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
        // 超限不抛错（签名兼容，见 layoutLimitError）：返回真实
        // 块数与钳制边长下的尺寸作超限标记，导出入口再拦截。
        // s 钳到 2048 防极端块数下 s*s 溢出；尺寸公式除法先行。
        let s = min(effectiveSide(blocks: blocks, opt: opt),
                    maxLayoutSide)
        let size: [Int]
        if opt.layout == .dense {
            size = [s, (max(1, blocks) - 1) / (s * s) + 1, s + 1]
        } else {
            size = [s, spiralHeight(blocks: blocks, side: s), s]
        }
        return Estimate(blocks: blocks, sizeX: size[0], sizeY: size[1],
                        sizeZ: size[2], events: events,
                        baseEvents: baseEvents)
    }

    // MARK: - 小端 NBT 写入

    private final class NbtWriter {
        private(set) var buf: [UInt8] = []
        /// 首个超限字符串的字节数（NBT 字符串长度为 u16，
        /// 超 65535 字节旧版 shortLE 静默截断长度、整份 NBT
        /// 损坏）；bytes() 时统一抛错，不产出坏文件。
        private var oversizedStringBytes: Int?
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
            if b.count > 0xFFFF, oversizedStringBytes == nil {
                oversizedStringBytes = b.count
            }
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
        func bytes() throws -> Data {
            if let oversized = oversizedStringBytes {
                throw EngineError(
                    "NBT 字符串过长（\(oversized) 字节，"
                        + "上限 65535 字节），已中止导出")
            }
            return Data(buf)
        }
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

        // 体积上限已由 layoutPositions 的 checkLayoutLimits
        // 在分配前统一拦截（双布局 <=800 万格，同安卓）；
        // indices 用 Int32（4 字节/格，旧版 [Int] 8 字节/格
        // 与两层 NBT 索引叠加峰值过高，审计 P1-2）。
        func idxOf(_ p: Pos) -> Int { p.x * sy * sz + p.y * sz + p.z }
        let volume = Int(Int64(sx) * Int64(sy) * Int64(sz))
        var indices = [Int32](repeating: -1, count: volume)
        let bpd = NbtWriter(
            capacity: min(blocks.count * 320, 1 << 20))
        for (i, block) in blocks.enumerated() {
            let p = positions[i]
            indices[idxOf(p)] = Int32(
                paletteId(block.blockName, blockFacings[i]))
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
        indices[idxOf(button)] = Int32(
            paletteId("minecraft:stone_button", buttonFacing))
        prog(0.72, "组装结构 NBT…")

        let w = NbtWriter()
        w.compoundStart("")
        w.tInt("format_version", 1)
        w.tListInt("size", size)
        w.compoundStart("structure")
        // block_indices: 两层 int list
        w.byte(9); w.name("block_indices"); w.byte(9); w.intLE(2)
        w.byte(3); w.intLE(indices.count)
        for v in indices { w.intLE(Int(v)) }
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
        w.raw(try bpd.bytes())
        w.compoundEnd() // block_position_data
        w.compoundEnd() // default
        w.compoundEnd() // palette
        w.compoundEnd() // structure
        w.tListInt("structure_world_origin", [0, 0, 0])
        w.compoundEnd() // root
        prog(0.9, "回读校验结构…")
        let bytes = try w.bytes()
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
            w.tStr("structureName",
                   effectiveStructureName(opt, presetFirst: true))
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
    ) throws -> Data {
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
        return try w.bytes()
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
        let inventoryField = try inventoryWriter.bytes()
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

    /// 网易版平坦世界：塔直接预生成在区块里（与 .mcworld 同一
    /// 区块生成，含按钮与结构模板兜底），level.dat 用网易模板
    /// 不走国际 patch、命令用网易旧语法（opt.syntax 应为
    /// .netease，调用方保证），进游戏按按钮即播。
    /// 旧版只放结构模板记录、世界里没塔没按钮，导入像没导出。
    static func buildFlatWorldZip(
        song: MidiSong,
        opt: ExportOptions,
        levelDatTemplate: Data,
        onProgress: @escaping ExportProgress,
        checkCancelled: () throws -> Void = {}
    ) throws -> Data {
        try buildWorldZip(
            song: song, opt: opt, levelDatTemplate: levelDatTemplate,
            international: false, onProgress: onProgress,
            checkCancelled: checkCancelled)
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
        // 越界改抛错（审计 P1-5）：标记在文件尾/旧长度声明
        // 超出实际时旧版直接下标/切片崩溃，模板损坏应报错。
        guard lenAt + 2 <= data.count else {
            throw EngineError("level.dat 模板损坏（LevelName 截断）")
        }
        let oldLen = Int(data[lenAt]) | (Int(data[lenAt + 1]) << 8)
        guard oldLen <= data.count - (lenAt + 2) else {
            throw EngineError("level.dat 模板损坏（LevelName 长度越界）")
        }
        let newName = [UInt8](worldName.utf8)
        guard newName.count <= 0xFFFF else {
            throw EngineError("世界名过长，无法写入 level.dat")
        }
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
        try buildWorldZip(
            song: song, opt: opt, levelDatTemplate: levelDatTemplate,
            international: true, onProgress: onProgress,
            checkCancelled: checkCancelled)
    }

    /// 世界 zip 共用生成（网易平坦 / 国际 .mcworld 唯一差别：
    /// level.dat 走网易模板还是国际 patch、网易版多 db/presets.json）。
    private static func buildWorldZip(
        song: MidiSong,
        opt: ExportOptions,
        levelDatTemplate: Data,
        international: Bool,
        onProgress: @escaping ExportProgress,
        checkCancelled: () throws -> Void = {}
    ) throws -> Data {
        // 语法按世界格式强制覆盖，不靠调用方传对 opt.syntax：
        // 网易世界 zip 固定网易旧语法、.mcworld 固定国际新
        // 语法，传错一版进游戏全无声（与安卓一致）。
        var opt = opt
        opt.syntax = international ? .international : .netease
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
                    let value = try buildSubChunk(towerHere: towerHere, subY: subY)
                    records.append((chunkKey(chunkX, chunkZ, tag: 0x2F, subY: subY), value))
                }
                // 方块实体（命令方块），按 y/z/x 排序与安卓一致
                if var entityPositions = entitiesByChunk[id], !entityPositions.isEmpty {
                    entityPositions.sort {
                        if $0.1 != $1.1 { return $0.1 < $1.1 }
                        if $0.2 != $1.2 { return $0.2 < $1.2 }
                        return $0.0 < $1.0
                    }
                    let out = NbtWriter(capacity: min(
                        entityPositions.count * 320, 1 << 20))
                    for (wx, wy, wz) in entityPositions {
                        let cx = floorDiv(wx, 16)
                        let cz = floorDiv(wz, 16)
                        let subY = floorDiv(wy, 16)
                        let localIdx = (subY << 12) | ((wx - cx * 16) << 8) |
                            ((wz - cz * 16) << 4) | (wy - subY * 16)
                        if let wb = towerHere[localIdx], let cmd = wb.cmd {
                            out.raw(try commandBlockEntityNbt(x: wx, y: wy, z: wz, block: cmd))
                        }
                    }
                    records.append((chunkKey(chunkX, chunkZ, tag: 0x31, subY: nil), try out.bytes()))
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
        // 跳过属降级：原因带回最终完成文案，不只进度一闪（P1-6）。
        var degradeNote: String? = nil
        if blocks.count <= templateFallbackMaxBlocks {
            let template = try buildStructureFromBlocks(
                blocks, opt: opt, onProgress: onProgress,
                checkCancelled: checkCancelled, from: 0.55, to: 0.72
            )
            let templateKey = Data(
                "structuretemplate_\(effectiveStructureName(opt))".utf8)
            records.append((templateKey, template))
        } else {
            degradeNote = "大曲已跳过兜底结构模板，塔已预生成在区块里"
            onProgress(0.6, "大曲跳过兜底模板（塔已预生成）…")
        }
        if opt.inventoryPreset.enabled {
            records.append((localPlayerKey, try defaultPlayerNbt(
                opt: opt, size: (size[0], size[1], size[2])
            )))
        }
        try checkCancelled()
        // 世界名净化限长（P1-9）：控制字符/换行旧版直入
        // level.dat LevelName 与 levelname.txt。
        let worldName = String(
            "音乐演示-\(sanitizeCommandTitle(opt.title))".prefix(32))
        // 网易版 level.dat 只改名、保留网易字段，不走国际 patch
        // （清网易字段/草方块新名会让网易版导入异常）。
        let levelDat = international
            ? try patchLevelDatIntl(levelDatTemplate, worldName: worldName)
            : try patchLevelDat(levelDatTemplate, worldName: worldName)
        onProgress(0.74, "打包数据库…")
        let table = try LevelDb.buildTable(records: records, seqStart: 1) { f in
            onProgress(0.74 + 0.14 * f, "打包数据库…")
        }
        try checkCancelled()
        let manifest = LevelDb.buildFreshManifest(
            table, lastSequence: Int64(records.count)
        )
        onProgress(0.9, "压缩存档 zip…")
        var entries: [ZipArchive.Entry] = [
            .init(name: "level.dat", data: levelDat),
            .init(name: "level.dat_old", data: levelDat),
            .init(name: "levelname.txt", data: Data(worldName.utf8)),
            .init(name: "db/000003.ldb", data: table.bytes),
            .init(name: "db/MANIFEST-000001", data: manifest),
            .init(name: "db/CURRENT", data: Data("MANIFEST-000001\n".utf8)),
            .init(name: "db/000002.log", data: Data()),
            .init(name: "db/LOCK", data: Data()),
        ]
        if !international {
            entries.append(.init(name: "db/presets.json",
                                 data: Data("{}".utf8)))
        }
        let zip = ZipArchive.write(entries: entries)
        onProgress(1, degradeNote.map { "导出完成（\($0)）" }
            ?? "导出完成")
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
    private static func buildSubChunk(towerHere: [Int: WorldBlock], subY: Int) throws -> Data {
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
        return try out.bytes()
    }

    /// 命令方块方块实体 NBT（字段与结构模板内一致，坐标为世界坐标）。
    private static func commandBlockEntityNbt(
        x: Int, y: Int, z: Int, block: CmdBlock
    ) throws -> Data {
        let w = NbtWriter()
        w.compoundStart("")
        writeCommandBlockFields(w, block: block, x: x, y: y, z: z)
        w.compoundEnd()
        return try w.bytes()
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

    // MARK: - 注入解密存档副本（流式）

    /// zip 条目元数据（中央目录解析结果，不含内容）。
    private struct ZipEntryMeta {
        var name: String
        var nameBytes: [UInt8]
        var method: Int
        var flags: Int
        var crc: UInt32
        var compSize: Int
        var rawSize: Int
        var externalAttrs: UInt32
        var dataOffset: UInt64
    }

    /// 流式注入：只读中央目录定位条目，原存档只读、不整读进
    /// 内存（旧版整包 Data + 全部条目解压 + 输出三份常驻）。
    /// 未改条目把压缩载荷原样分块拷贝（不解压不重压）；内存里
    /// 只留 CURRENT/MANIFEST、单张存活表与新模板。失败删半成品。
    static func injectIntoSaveZipFile(
        saveURL: URL,
        outputURL: URL,
        song: MidiSong,
        opt: ExportOptions,
        onProgress: @escaping ExportProgress,
        checkCancelled: () throws -> Void = {}
    ) throws {
        // P0-1 别名守卫：解析符号链接比路径 + 比设备/inode。
        // 旧版只比 standardizedFileURL，输出为原存档的符号/
        // 硬链接时 createFile 截断覆写原存档，失败清理还会
        // 把原存档删掉。写同目录临时文件、成功后原子改名；
        // 失败只删自建临时文件，绝不删既有 outputURL。
        func guardNotAlias() throws {
            let saveResolved = saveURL.resolvingSymlinksInPath()
                .standardizedFileURL
            let outResolved = outputURL.resolvingSymlinksInPath()
                .standardizedFileURL
            guard saveResolved != outResolved else {
                throw EngineError("注入输出不能覆盖原存档")
            }
            if let saveId = fileIdentity(saveURL),
               let outId = fileIdentity(outputURL),
               saveId == outId {
                throw EngineError("注入输出不能覆盖原存档")
            }
        }
        try guardNotAlias()
        let parent = outputURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: parent, withIntermediateDirectories: true)
        let tempURL = parent.appendingPathComponent(
            ".ws-inject-\(UUID().uuidString).tmp")
        let degradeNote: String?
        do {
            degradeNote = try injectStreaming(
                saveURL: saveURL, outputURL: tempURL, song: song,
                opt: opt, onProgress: onProgress,
                checkCancelled: checkCancelled)
            // 改名前复核别名（防写出期间 output 被换成原存档链接）
            try guardNotAlias()
            // POSIX rename 原子替换目标目录项（输出为符号链接
            // 时替换链接本身、不跟随写穿目标，比旧版更安全）。
            guard rename(tempURL.path, outputURL.path) == 0 else {
                throw EngineError(
                    "注入结果落盘失败（\(String(cString: strerror(errno)))）")
            }
        } catch {
            try? FileManager.default.removeItem(at: tempURL)
            throw error
        }
        // 临时文件已 close+sync、改名成功后才报完成（P1-3：
        // 旧版 onProgress(1) 先于 handle 关闭发出）。
        onProgress(1, degradeNote.map { "导出完成（\($0)）" }
            ?? "导出完成")
    }

    /// 文件身份（设备号:inode），符号/硬链接别名同值；
    /// 文件不存在或取不到返回 nil（路径比较仍兜底）。
    private static func fileIdentity(_ url: URL) -> String? {
        guard let attrs = try? FileManager.default
            .attributesOfItem(atPath: url.path),
              let dev = attrs[.systemNumber] as? NSNumber,
              let ino = attrs[.systemFileNumber] as? NSNumber
        else { return nil }
        return "\(dev.int64Value):\(ino.int64Value)"
    }

    /// 返回降级说明（预置放弃等，nil=无降级），由调用方
    /// 带回完成文案（P1-6）。outputURL 为自建临时文件。
    private static func injectStreaming(
        saveURL: URL,
        outputURL: URL,
        song: MidiSong,
        opt: ExportOptions,
        onProgress: @escaping ExportProgress,
        checkCancelled: () throws -> Void
    ) throws -> String? {
        let input = try FileHandle(forReadingFrom: saveURL)
        defer { try? input.close() }
        func readExact(at offset: UInt64, count: Int) throws -> Data {
            try input.seek(toOffset: offset)
            var data = Data()
            data.reserveCapacity(count)
            while data.count < count {
                guard let chunk = try input.read(
                    upToCount: count - data.count), !chunk.isEmpty
                else { throw EngineError("zip 数据越界") }
                data.append(chunk)
            }
            return data
        }
        let fileSize = try input.seekToEnd()
        guard fileSize >= 22 else {
            throw EngineError("不是 zip 文件（太小）")
        }
        // 尾部找 EOCD（注释最长 64KB）
        let tailCount = Int(min(fileSize, 22 + 65536))
        let tail = [UInt8](try readExact(
            at: fileSize - UInt64(tailCount), count: tailCount))
        func tailU16(_ off: Int) -> Int {
            Int(tail[off]) | (Int(tail[off + 1]) << 8)
        }
        func tailU32(_ off: Int) -> Int {
            Int(tail[off]) | (Int(tail[off + 1]) << 8)
                | (Int(tail[off + 2]) << 16) | (Int(tail[off + 3]) << 24)
        }
        var eocd = -1
        var scan = tail.count - 22
        while scan >= 0 {
            if tailU32(scan) == 0x06054B50,
               scan + 22 + tailU16(scan + 20) == tail.count {
                eocd = scan
                break
            }
            scan -= 1
        }
        guard eocd >= 0 else {
            throw EngineError("不是 zip 文件（找不到目录）")
        }
        guard tailU16(eocd + 4) == 0, tailU16(eocd + 6) == 0 else {
            throw EngineError("不支持多卷 zip 存档")
        }
        let total = tailU16(eocd + 10)
        let centralSize = tailU32(eocd + 12)
        let centralOffset = tailU32(eocd + 16)
        guard centralSize != 0xFFFFFFFF,
              centralOffset != 0xFFFFFFFF,
              UInt64(centralOffset) + UInt64(centralSize) <= fileSize
        else { throw EngineError("不支持 zip64 存档") }
        let central = [UInt8](try readExact(
            at: UInt64(centralOffset), count: centralSize))
        func u16(_ bytes: [UInt8], _ off: Int) -> Int {
            Int(bytes[off]) | (Int(bytes[off + 1]) << 8)
        }
        func u32(_ bytes: [UInt8], _ off: Int) -> Int {
            Int(bytes[off]) | (Int(bytes[off + 1]) << 8)
                | (Int(bytes[off + 2]) << 16) | (Int(bytes[off + 3]) << 24)
        }
        var entries: [ZipEntryMeta] = []
        entries.reserveCapacity(total)
        var pos = 0
        for _ in 0..<total {
            try checkCancelled()
            guard pos + 46 <= central.count,
                  u32(central, pos) == 0x02014B50
            else { throw EngineError("zip 中央目录损坏") }
            let flags = u16(central, pos + 8)
            let method = u16(central, pos + 10)
            let crc = UInt32(bitPattern: Int32(truncatingIfNeeded:
                u32(central, pos + 16)))
            let compSize = u32(central, pos + 20)
            let rawSize = u32(central, pos + 24)
            let nameLen = u16(central, pos + 28)
            let extraLen = u16(central, pos + 30)
            let commentLen = u16(central, pos + 32)
            let externalAttrs = UInt32(bitPattern: Int32(
                truncatingIfNeeded: u32(central, pos + 38)))
            let localOffset = u32(central, pos + 42)
            guard compSize != 0xFFFFFFFF, rawSize != 0xFFFFFFFF,
                  localOffset != 0xFFFFFFFF
            else { throw EngineError("不支持 zip64 存档") }
            let nameStart = pos + 46
            guard nameStart + nameLen <= central.count else {
                throw EngineError("zip 中央目录损坏")
            }
            let nameBytes = Array(central[nameStart..<(nameStart + nameLen)])
            let name = String(decoding: nameBytes, as: UTF8.self)
            pos = nameStart + nameLen + extraLen + commentLen
            if name.hasSuffix("/") { continue } // 目录条目不拷贝
            // 本地头定位压缩载荷（只读 30 字节头 + 文件名/extra 长）
            let local = [UInt8](try readExact(
                at: UInt64(localOffset), count: 30))
            guard u32(local, 0) == 0x04034B50 else {
                throw EngineError("zip 本地头损坏")
            }
            let dataOffset = UInt64(localOffset) + 30
                + UInt64(u16(local, 26)) + UInt64(u16(local, 28))
            guard dataOffset + UInt64(compSize) <= fileSize else {
                throw EngineError("zip 数据越界")
            }
            entries.append(ZipEntryMeta(
                name: name, nameBytes: nameBytes, method: method,
                flags: flags, crc: crc, compSize: compSize,
                rawSize: rawSize, externalAttrs: externalAttrs,
                dataOffset: dataOffset))
        }
        // 同名条目只留最后一条（与安卓 Map 口径一致）：旧版
        // 全量拷贝 + entryMeta 取首条，重复 MANIFEST/表时
        // 读的是旧条目、写出仍带重复，游戏取哪条不确定。
        var lastIndexByName: [String: Int] = [:]
        for (index, entry) in entries.enumerated() {
            lastIndexByName[entry.name] = index
        }
        entries = entries.enumerated().compactMap { index, entry in
            lastIndexByName[entry.name] == index ? entry : nil
        }
        // 条目数上限：EOCD 条目数是 u16，注入再加 1 张新表，
        // 顶格 65535 时 UInt16(writtenCount) 直接崩溃，先报错。
        guard entries.count < 0xFFFF else {
            throw EngineError(
                "存档条目数 \(entries.count) 已达 zip 上限，无法注入")
        }
        func entryMeta(_ name: String) -> ZipEntryMeta? {
            entries.first { $0.name == name }
        }
        /// 只解压确需内容的条目（CURRENT/MANIFEST/存活表）。
        /// maxBytes 为解压后上限（同安卓：CURRENT 64KB /
        /// MANIFEST 16MB / 单表 256MB），先按元数据拦截再
        /// 分配，防 zip 虚报大小把内存爆掉；解压后验 CRC，
        /// 加密/掩码条目（flags bit0/bit13）直接拒绝，不拿
        /// 垃圾字节当 MANIFEST/表解析。
        func entryData(_ meta: ZipEntryMeta,
                       maxBytes: Int) throws -> Data {
            guard meta.flags & 0x2001 == 0 else {
                throw EngineError(
                    "存档条目 \(meta.name) 已加密，无法注入")
            }
            guard meta.rawSize <= maxBytes,
                  meta.compSize <= maxBytes + maxBytes / 8 + 65536
            else {
                throw EngineError(
                    "存档条目 \(meta.name) 太大"
                        + "（\(meta.rawSize / 1024 / 1024)MB），无法注入")
            }
            let payload = try readExact(
                at: meta.dataOffset, count: meta.compSize)
            let data: Data
            switch meta.method {
            case 0:
                data = payload
            case 8:
                data = try ZipArchive.inflateRaw(
                    payload, expectedSize: meta.rawSize)
            default:
                throw EngineError("zip 压缩方法不支持（\(meta.method)）")
            }
            guard data.count == meta.rawSize,
                  ZipArchive.crc32(data) == meta.crc
            else {
                throw EngineError(
                    "存档条目 \(meta.name) 校验失败（CRC 不一致），"
                        + "存档可能已损坏，已拒绝注入")
            }
            return data
        }
        let dbPrefix: String
        if entryMeta("db/CURRENT") != nil {
            dbPrefix = "db/"
        } else if let found = entries.first(
            where: { $0.name.hasSuffix("db/CURRENT") }) {
            dbPrefix = String(found.name.dropLast("CURRENT".count))
        } else {
            throw EngineError("存档里找不到 db/CURRENT，不是解密存档")
        }
        // WAL 检查：db/*.log 非空说明还有未落盘记录，本注入只扫
        // .ldb/.sst、不回放 WAL，直接注入会丢数据甚至损坏存档。
        if let wal = entries.first(where: { entry in
            entry.rawSize > 0 && entry.name.hasPrefix(dbPrefix)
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
        let template = try buildStructure(
            song: song, opt: opt, onProgress: { p, stage in
                onProgress(p * 0.45, stage)
            }, checkCancelled: checkCancelled)
        guard let currentMeta = entryMeta(dbPrefix + "CURRENT") else {
            throw EngineError("存档里找不到 db/CURRENT，不是解密存档")
        }
        let manifestName = String(
            decoding: try entryData(currentMeta, maxBytes: 64 * 1024),
            as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !manifestName.isEmpty, !manifestName.contains("/"),
              !manifestName.contains("\\"), manifestName != ".."
        else { throw EngineError("存档 CURRENT 指向的 MANIFEST 名不合法") }
        guard let manifestMeta = entryMeta(dbPrefix + manifestName) else {
            throw EngineError("存档缺少 MANIFEST 文件")
        }
        let manifestBytes = try entryData(
            manifestMeta, maxBytes: 16 * 1024 * 1024)
        let info = try LevelDb.parseManifest(manifestBytes)
        let maxExisting = entries
            .filter { $0.name.hasPrefix(dbPrefix) }
            .compactMap {
                LevelDb.fileNumberOf(String($0.name.dropFirst(dbPrefix.count)))
            }
            .max() ?? 0
        let newFileNum = max(info.nextFile, maxExisting + 1)
        // 扫描存活表最大 sequence（逐表解压、读完即弃）；预置开启
        // 时顺带找 ~local_player 最新一条。
        var maxSeq = info.lastSequence
        var existingPlayer: Data? = nil
        var existingPlayerSeq: Int64 = -1
        for num in info.liveTables {
            try checkCancelled()
            let padded = String(
                format: "%06lld",
                locale: Locale(identifier: "en_US_POSIX"), num)
            // P0-2：MANIFEST 引用的存活表缺失=残缺存档，拒绝
            // 注入（对齐安卓 kt:1705-1715）。旧版 continue 静默
            // 跳过，seq/玩家扫描不全，产物进游戏才暴露丢数据。
            guard let tableMeta = entryMeta(dbPrefix + padded + ".ldb")
                ?? entryMeta(dbPrefix + padded + ".sst")
            else {
                throw EngineError(
                    "存档残缺：MANIFEST 引用的表文件 \(padded).ldb "
                        + "缺失，已拒绝注入。"
                        + "请重新导出/解密完整存档后重试。")
            }
            let tableBytes = try entryData(
                tableMeta, maxBytes: 256 * 1024 * 1024)
            for (ikey, value) in try LevelDb.readTable(tableBytes)
            where ikey.count >= 8 {
                var tag: UInt64 = 0
                for i in 0..<8 {
                    tag |= UInt64(ikey[ikey.endIndex - 8 + i])
                        << UInt64(8 * i)
                }
                let recordSeq = Int64(bitPattern: tag >> 8)
                if recordSeq > maxSeq { maxSeq = recordSeq }
                // 删除墓碑（type=0）同样参与 seq 竞争（对齐安卓
                // kt:1735-1745）：墓碑最新时玩家已删除，不能让
                // 更旧的值记录复活被预置改写。
                if opt.inventoryPreset.enabled,
                   ikey.count == localPlayerKey.count + 8,
                   ikey.prefix(localPlayerKey.count) == localPlayerKey,
                   tag & 0xFF <= 1,
                   recordSeq > existingPlayerSeq {
                    existingPlayer = tag & 0xFF == 1 ? value : nil
                    existingPlayerSeq = recordSeq
                }
            }
        }
        onProgress(0.62, "扫描原存档数据库…")
        try checkCancelled()
        let key = Data(
            "structuretemplate_\(effectiveStructureName(opt))".utf8)
        var records: [(Data, Data)] = [(key, template)]
        var degradeNote: String? = nil
        if opt.inventoryPreset.enabled {
            let size = presetSize(song, opt)
            if let existingPlayer = existingPlayer {
                if let patched = patchPlayerInventory(
                    existingPlayer, opt: opt, size: size
                ) {
                    records.append((localPlayerKey, patched))
                } else {
                    degradeNote = "玩家数据解析失败，已放弃背包预置"
                        + "（结构模板已注入）"
                }
            } else {
                // 无玩家记录（或最新为删除墓碑）不合成默认玩家
                // （对齐安卓 kt:1761-1771）：合成会覆盖游戏本应
                // 生成/恢复的玩家状态。放弃预置，原因带回文案。
                degradeNote = "存档无本地玩家记录，已放弃背包预置"
                    + "（结构模板已注入）"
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
        let newManifest = LevelDb.appendLogRecord(
            manifestBytes, payload: edit)
        let newTableName = dbPrefix + String(
            format: "%06lld.ldb",
            locale: Locale(identifier: "en_US_POSIX"), newFileNum)
        try checkCancelled()
        onProgress(0.85, "压缩存档 zip…")

        // 流式写出到自建临时文件（调用方原子改名到最终路径）：
        // 未改条目原样拷贝压缩载荷，MANIFEST 换新内容，末尾
        // 追加新表；中央目录只累积元数据。临时名唯一，不截断
        // 任何既有文件。
        guard FileManager.default.createFile(
            atPath: outputURL.path, contents: nil) else {
            throw EngineError("无法创建注入临时文件")
        }
        let output = try FileHandle(forWritingTo: outputURL)
        var outputClosed = false
        defer { if !outputClosed { try? output.close() } }
        var centralOut = Data()
        var offset: UInt64 = 0
        var writtenCount = 0
        func append16(_ v: UInt16, to data: inout Data) {
            data.append(UInt8(v & 0xFF))
            data.append(UInt8((v >> 8) & 0xFF))
        }
        func append32(_ v: UInt32, to data: inout Data) {
            for i in 0..<4 {
                data.append(UInt8((v >> UInt32(8 * i)) & 0xFF))
            }
        }
        func writeEntry(
            nameBytes: [UInt8], method: Int, flags: Int, crc: UInt32,
            compSize: Int, rawSize: Int, externalAttrs: UInt32,
            writePayload: () throws -> Void
        ) throws {
            guard offset <= 0xFFFFFFFF else {
                throw EngineError("注入后存档超过 4GB，不支持 zip64")
            }
            // 条目名长 u16、尺寸 u32：超限旧版 UInt16/UInt32
            // 转换直接崩溃，先明确报错
            guard nameBytes.count <= 0xFFFF,
                  compSize >= 0, compSize <= 0xFFFFFFFF,
                  rawSize >= 0, rawSize <= 0xFFFFFFFF
            else {
                throw EngineError("存档条目名或大小超出 zip 上限，无法注入")
            }
            let localOffset = UInt32(offset)
            // 清 data-descriptor 位：本地头直接写真实 crc/尺寸
            let outFlags = UInt16(flags & ~0x0008) | 0x0800
            var local = Data()
            append32(0x04034B50, to: &local)
            append16(20, to: &local)
            append16(outFlags, to: &local)
            append16(UInt16(method), to: &local)
            append16(0, to: &local) // DOS 时间 1980-01-01
            append16((0 << 9) | (1 << 5) | 1, to: &local)
            append32(crc, to: &local)
            append32(UInt32(compSize), to: &local)
            append32(UInt32(rawSize), to: &local)
            append16(UInt16(nameBytes.count), to: &local)
            append16(0, to: &local)
            local.append(contentsOf: nameBytes)
            try output.write(contentsOf: local)
            offset += UInt64(local.count)
            try writePayload()
            offset += UInt64(compSize)

            append32(0x02014B50, to: &centralOut)
            append16(20, to: &centralOut)
            append16(20, to: &centralOut)
            append16(outFlags, to: &centralOut)
            append16(UInt16(method), to: &centralOut)
            append16(0, to: &centralOut)
            append16((0 << 9) | (1 << 5) | 1, to: &centralOut)
            append32(crc, to: &centralOut)
            append32(UInt32(compSize), to: &centralOut)
            append32(UInt32(rawSize), to: &centralOut)
            append16(UInt16(nameBytes.count), to: &centralOut)
            append16(0, to: &centralOut) // extra
            append16(0, to: &centralOut) // comment
            append16(0, to: &centralOut) // disk
            append16(0, to: &centralOut) // internal attrs
            append32(externalAttrs, to: &centralOut)
            append32(localOffset, to: &centralOut)
            centralOut.append(contentsOf: nameBytes)
            writtenCount += 1
        }
        func writeGenerated(name: String, data: Data) throws {
            var method = 0
            var payload = data
            if !data.isEmpty, let comp = ZipArchive.deflateRaw(data),
               comp.count < data.count {
                method = 8
                payload = comp
            }
            try writeEntry(
                nameBytes: [UInt8](name.utf8), method: method,
                flags: 0x0800, crc: ZipArchive.crc32(data),
                compSize: payload.count, rawSize: data.count,
                externalAttrs: 0
            ) {
                try output.write(contentsOf: payload)
            }
        }
        let totalRaw = max(1, entries.reduce(0) { $0 + $1.rawSize })
        var copiedRaw = 0
        var manifestReplaced = false
        for entry in entries {
            try checkCancelled()
            if entry.name == dbPrefix + manifestName, !manifestReplaced {
                manifestReplaced = true
                try writeGenerated(name: entry.name, data: newManifest)
            } else {
                // 压缩载荷分块原样拷贝，不解压、不重压
                try writeEntry(
                    nameBytes: entry.nameBytes, method: entry.method,
                    flags: entry.flags, crc: entry.crc,
                    compSize: entry.compSize, rawSize: entry.rawSize,
                    externalAttrs: entry.externalAttrs
                ) {
                    var remaining = entry.compSize
                    var readAt = entry.dataOffset
                    while remaining > 0 {
                        try checkCancelled()
                        let step = min(64 * 1024, remaining)
                        let chunk = try readExact(at: readAt, count: step)
                        try output.write(contentsOf: chunk)
                        readAt += UInt64(step)
                        remaining -= step
                    }
                }
            }
            copiedRaw += entry.rawSize
            onProgress(
                0.85 + 0.14 * Float(copiedRaw) / Float(totalRaw),
                "压缩存档 zip…")
        }
        try writeGenerated(name: newTableName, data: table.bytes)
        guard offset <= 0xFFFFFFFF else {
            throw EngineError("注入后存档超过 4GB，不支持 zip64")
        }
        let centralStart = UInt32(offset)
        try output.write(contentsOf: centralOut)
        var eocdOut = Data()
        append32(0x06054B50, to: &eocdOut)
        append16(0, to: &eocdOut)
        append16(0, to: &eocdOut)
        append16(UInt16(writtenCount), to: &eocdOut)
        append16(UInt16(writtenCount), to: &eocdOut)
        append32(UInt32(centralOut.count), to: &eocdOut)
        append32(centralStart, to: &eocdOut)
        append16(0, to: &eocdOut)
        try output.write(contentsOf: eocdOut)
        // close 成功后才返回（完成进度由调用方改名后发出）；
        // synchronize 落盘，防改名后断电留空文件。
        try output.synchronize()
        try output.close()
        outputClosed = true
        return degradeNote
    }

}
