import Foundation

/// 工坊核心变换：声部过滤/音色覆盖/移调/变速/音量/叠加 ->
/// 去重命令链 -> dense/spiral 布局 -> 估算与预览。
/// 预览与导出共用 buildCommandBlocks + layout，
/// 保证预览逐块等于导出；渲染层只画表面块。
enum WCEngine {

    /// 塔高上限（塔底 y=10、顶层不超 y=255 的保守口径，同旧版/安卓）。
    static let maxTowerHeight = 246
    static let towerHeightWarn = 220
    static let maxExportBlocks = 150_000
    static let maxStructureVolume = 8_000_000
    static let maxLayoutSide = 2048

    // MARK: - 声部变换

    /// 按静音/音色覆盖/移调/变速/通道音量/叠加变换后的事件。
    /// 鼓不移调、不叠加；同音色不重复叠加；音量归零不生成命令。
    static func effectiveNotes(_ song: WCSong,
                               _ opt: WCOptions) -> [WCNote] {
        effectiveNotesWithStats(song, opt).notes
    }

    /// 同 effectiveNotes，另报因音量归零被丢弃的音数
    /// （原音量<=0、通道音量乘后归零/取整归零、叠加
    /// 分摊后归零）：函数包报告计数用，静音声部不算。
    static func effectiveNotesWithStats(
        _ song: WCSong, _ opt: WCOptions
    ) -> (notes: [WCNote], droppedZeroVolume: Int) {
        var droppedZeroVolume = 0
        let opt = opt.validated()
        let speed = opt.speed
        let transpose = opt.transpose
        // 通道设置预展开成定长数组：逐音查 Set/Dict 在
        // 十万级音符上是纯开销。通道越界（模型外写入）
        // 回落原查表口径，不改变语义。
        var muted = [Bool](repeating: false, count: 16)
        var overrides = [WCSound?](repeating: nil, count: 16)
        var volMuls = [Double](repeating: 1.0, count: 16)
        for ch in opt.mutedChannels where (0...15).contains(ch) {
            muted[ch] = true
        }
        for (ch, snd) in opt.soundOverrides
        where (0...15).contains(ch) { overrides[ch] = snd }
        for (ch, v) in opt.channelVolumes
        where (0...15).contains(ch) { volMuls[ch] = v }
        var base: [WCNote] = []
        base.reserveCapacity(song.notes.count)
        for ev in song.notes {
            let inRange = (0...15).contains(ev.channel)
            guard !(inRange ? muted[ev.channel]
                      : opt.mutedChannels.contains(ev.channel))
            else { continue }
            guard ev.volume.isFinite, ev.volume > 0 else {
                droppedZeroVolume += 1
                continue
            }
            let sound = (inRange ? overrides[ev.channel]
                         : opt.soundOverrides[ev.channel]) ?? ev.sound
            let isDrums = sound == .drums
            let shifted = isDrums ? ev.midi
                : min(127, max(0, ev.midi + transpose))
            let baseTick = min(100_000_000, max(0, ev.gameTick))
            let scaled = speed == 1.0 ? Double(baseTick)
                : 5.0 + (Double(baseTick - 5) / speed).rounded()
            let tick = Int(min(100_000_000.0, max(0.0, scaled)))
            let volMul = inRange ? volMuls[ev.channel]
                : (opt.channelVolumes[ev.channel] ?? 1.0)
            let volume = volMul == 1.0 ? ev.volume
                : (ev.volume * volMul * 100.0).rounded() / 100.0
            guard volume > 0 else {
                droppedZeroVolume += 1
                continue
            }
            if sound == ev.sound, shifted == ev.midi,
               tick == ev.gameTick, volume == ev.volume,
               ev.pitch.isFinite {
                base.append(ev)
                continue
            }
            base.append(WCNote(
                gameTick: tick, channel: ev.channel,
                midi: shifted, velocity: ev.velocity,
                sound: sound, volume: volume,
                pitch: sound.pitch(forMidi: shifted)))
        }
        guard opt.layerEnabled, opt.layerSound != .drums else {
            return (sortedByTick(base), droppedZeroVolume)
        }
        var result: [WCNote] = []
        result.reserveCapacity(base.count * 2)
        for ev in base {
            guard ev.sound != .drums, ev.sound != opt.layerSound else {
                result.append(ev)
                continue
            }
            let shared = (ev.volume / sqrt(2.0) * 100.0).rounded() / 100.0
            guard shared > 0 else {
                droppedZeroVolume += 1
                continue
            }
            var main = ev
            main.volume = shared
            result.append(main)
            var layer = ev
            layer.sound = opt.layerSound
            layer.volume = shared
            layer.pitch = opt.layerSound.pitch(forMidi: ev.midi)
            result.append(layer)
        }
        return (sortedByTick(result), droppedZeroVolume)
    }

    /// 已按 tick 有序（解析产物常态、变换单调）时免排序：
    /// O(n) 检查换掉每遍 O(n log n)；乱序才真排序，
    /// 稳定性与 sorted 一致。
    private static func sortedByTick(_ notes: [WCNote]) -> [WCNote] {
        for i in notes.indices.dropFirst()
        where notes[i].gameTick < notes[i - 1].gameTick {
            return notes.sorted { $0.gameTick < $1.gameTick }
        }
        return notes
    }

    // MARK: - 命令生成

    static func soundId(of note: WCNote) -> String {
        note.sound == .drums
            ? WCSound.drumSoundId(note.midi) : note.sound.rawValue
    }

    // 格式化缓存：音量/音高取值域极小（量化后至多千级），
    // String(format:) 逐音调用是去重主开销。锁保护并发
    // （预览与导出可在不同后台任务同时跑）；封顶防任意
    // pitch 值把缓存撑爆，超限只算不存，字节口径不变。
    private static let formatLock = NSLock()
    private static var volumeCache: [UInt64: String] = [:]
    private static var pitchCache: [UInt64: String] = [:]
    private static let posixLocale = Locale(identifier: "en_US_POSIX")

    static func formatVolume(_ v: Double) -> String {
        let safe = v.isFinite ? min(1.0, max(0.0, v)) : 0.0
        let quantized = (safe * 100.0).rounded() / 100.0
        let key = quantized.bitPattern
        formatLock.lock()
        let hit = volumeCache[key]
        formatLock.unlock()
        if let hit { return hit }
        var s = String(format: "%.2f", locale: posixLocale, quantized)
        while s.hasSuffix("0") { s.removeLast() }
        if s.hasSuffix(".") { s.removeLast() }
        formatLock.lock()
        if volumeCache.count < 4096 { volumeCache[key] = s }
        formatLock.unlock()
        return s
    }

    /// 音高全音域直算不折叠不钳 0.5...2.0（kotiya
    /// 2026-12-24 定规：低音低得下去、高音高得
    /// 上来；0.5...2.0 只是音符盒方块两八度，
    /// playsound 基岩域 0...256）。仅外来命令
    /// pitch 超域时钳到 256，非有限/非正回落 1。
    static func sanitizedPitch(_ pitch: Double) -> Double {
        guard pitch.isFinite, pitch > 0 else { return 1 }
        return min(pitch, 256.0)
    }

    /// 声源高度（脚底起算）：眼高 1.62 之上再抬
    /// 3*vol。贴耳发声是声像奇点，移动时声源
    /// 落到身后左右摆；抬高稀释方位角变化。
    /// 高度随 vol 缩放使距离/可听半径恒定，
    /// 衰减比例各音一致、动态不压缩。
    static func sourceHeight(volume: Double) -> Double {
        let vol = volume.isFinite
            ? min(1.0, max(0.0, volume)) : 0
        return 1.62 + 3.0 * vol
    }

    static func sourceHeightText(volume: Double) -> String {
        var s = String(
            format: "%.2f",
            locale: Locale(identifier: "en_US_POSIX"),
            sourceHeight(volume: volume))
        while s.hasSuffix("0") { s.removeLast() }
        if s.hasSuffix(".") { s.removeLast() }
        return s
    }

    static func formatPitch(_ note: WCNote) -> String {
        // 全路径统一基岩域：塔/函数/预览/去重键都经
        // 这里，pitch 直算不折叠，仅超 256 钳顶，
        // 非有限/非正按 midi+音色基准重算（鼓同口径，
        // 旧鼓 0...1000 会写出域外命令）。
        let pitch = sanitizedPitch(
            note.pitch.isFinite && note.pitch > 0
                ? note.pitch
                : note.sound.pitch(forMidi: note.midi))
        if note.sound == .drums {
            return pitch == Double(Int64(pitch))
                ? "\(Int64(pitch))" : "\(pitch)"
        }
        let key = pitch.bitPattern
        formatLock.lock()
        let hit = pitchCache[key]
        formatLock.unlock()
        if let hit { return hit }
        // 0.5..2.0 内沿用 3 位小数（存量命令字节不变）；
        // 域外低音 pitch 很小，3 位小数会把相邻半音压成
        // 同值，必须 6 位有效数字保真，高音同理。
        var s = (0.5...2.0).contains(pitch)
            ? String(format: "%.3f", locale: posixLocale, pitch)
            : String(format: "%.6g", locale: posixLocale, pitch)
        if s.contains(".") && !s.contains("e") && !s.contains("E") {
            while s.hasSuffix("0") { s.removeLast() }
            if s.hasSuffix(".") { s.removeLast() }
        }
        formatLock.lock()
        if pitchCache.count < 8192 { pitchCache[key] = s }
        formatLock.unlock()
        return s
    }

    /// 命令方块塔路径：声源抬到每位玩家头顶上方
    /// （眼高+3*vol，防移动声像左右摆），只播给
    /// 自己（@s）一份、居中，
    /// minvol=vol 离开也能听全。旧网易写法
    /// execute @a … playsound … @a 是嵌套叠份
    /// （每位执行者给全员各播一份，N 人听 N 份），
    /// 27.8.3 起塔与函数统一单份口径；塔的布局/
    /// 链序/延迟不变，只改发声目标。
    static func command(for note: WCNote, volume: Double,
                        syntax: WCCommandSyntax) -> String {
        let vol = formatVolume(volume)
        let height = sourceHeightText(volume: volume)
        if syntax == .international {
            return "execute as @a at @s positioned ~ ~\(height) ~ "
                + "run playsound "
                + "note.\(soundId(of: note)) @s ~ ~ ~ "
                + "\(vol) \(formatPitch(note)) \(vol)"
        }
        // 网易旧语法（真机实测，新 execute as/at/run 静默失败）。
        return "execute @a ~ ~\(height) ~ playsound "
            + "note.\(soundId(of: note)) "
            + "@s ~ ~ ~ \(vol) \(formatPitch(note)) \(vol)"
    }

    /// 函数包路径命令正文：只给 playsound 本体
    /// （@s 单份 + minvol），execute 包装由桶文件
    /// 按所选语法加（声源抬到头顶上方防摆），
    /// 绝不在
    /// 正文里嵌套 execute @a / playsound @a。
    /// 音高全音域直写不折叠（与塔路径同口径）。
    static func functionCommand(for note: WCNote,
                                volume: Double,
                                syntax: WCCommandSyntax) -> String {
        _ = syntax // 正文两语法同形，差异在桶包装层
        let vol = formatVolume(volume)
        var folded = note
        folded.pitch = sanitizedPitch(
            note.pitch.isFinite && note.pitch > 0
                ? note.pitch
                : note.sound.pitch(forMidi: note.midi))
        return "playsound note.\(soundId(of: note)) @s ~ ~ ~ "
            + "\(vol) \(formatPitch(folded)) \(vol)"
    }

    /// 去重后的一条命令及其代表音符。
    struct DedupedCommand {
        var tick: Int
        var command: String
        var note: WCNote
    }

    /// 同刻同音色同音高合并，音量增益相加 Σv 封顶 1。
    /// forFunction=true 时生成函数包正文（@s 单份），
    /// 否则生成命令方块塔命令（按语法 execute 形式）。
    static func dedupCommands(_ notes: [WCNote],
                              syntax: WCCommandSyntax,
                              forFunction: Bool = false)
        -> [DedupedCommand] {
        dedupCommandsWithStats(
            notes, syntax: syntax,
            forFunction: forFunction).commands
    }

    /// 同 dedupCommands，另报合并后音量取整归零被
    /// 丢弃的组数与音高超基岩域被钳的组数
    /// （函数包报告计数用；选曲路恒 0）。
    static func dedupCommandsWithStats(
        _ notes: [WCNote], syntax: WCCommandSyntax,
        forFunction: Bool = false
    ) -> (commands: [DedupedCommand],
          droppedZeroVolume: Int, pitchFolded: Int) {
        struct Key: Hashable {
            var tick: Int
            var sound: String
            var pitch: String
        }
        var order: [Key] = []
        order.reserveCapacity(min(notes.count, maxExportBlocks))
        var groups: [Key: (WCNote, Double)] = [:]
        groups.reserveCapacity(min(notes.count, maxExportBlocks))
        for ev in notes {
            // 去重键用原音高：pitch 4 与 2 是相差
            // 八度的两个音，绝不合并（旧折叠键把
            // 八度和声吞成一份且旋律跨界降八度）。
            var keyNote = ev
            if forFunction {
                keyNote.pitch = sanitizedPitch(
                    ev.pitch.isFinite && ev.pitch > 0
                        ? ev.pitch
                        : ev.sound.pitch(forMidi: ev.midi))
            }
            let key = Key(tick: ev.gameTick, sound: soundId(of: ev),
                          pitch: formatPitch(keyNote))
            if let existing = groups[key] {
                groups[key] = (existing.0,
                               existing.1 + ev.volume)
            } else {
                groups[key] = (ev, ev.volume)
                order.append(key)
            }
        }
        var droppedZeroVolume = 0
        var pitchFolded = 0
        let commands = order.compactMap {
            key -> DedupedCommand? in
            guard let (ev, energy) = groups[key] else { return nil }
            let vol = min(1.0, (energy * 100.0).rounded() / 100.0)
            guard vol > 0 else {
                droppedZeroVolume += 1
                return nil
            }
            var note = ev
            note.volume = vol
            let rawPitch = ev.pitch.isFinite && ev.pitch > 0
                ? ev.pitch
                : ev.sound.pitch(forMidi: ev.midi)
            if rawPitch > 256.0 {
                pitchFolded += 1
            }
            note.pitch = sanitizedPitch(rawPitch)
            return DedupedCommand(
                tick: ev.gameTick,
                command: forFunction
                    ? functionCommand(for: ev, volume: vol,
                                      syntax: syntax)
                    : command(for: ev, volume: vol,
                              syntax: syntax),
                note: note)
        }
        return (commands, droppedZeroVolume, pitchFolded)
    }

    /// 函数包去重命令（单份 @s 正文，与塔路径区分）。
    /// 语法必须由调用方按所选三档解析后传入，
    /// 绝不写死网易：正文同形，但桶包装/自检/
    /// 回执全链以此语法为准。
    static func dedupFunctionCommands(
        _ notes: [WCNote], syntax: WCCommandSyntax
    ) -> [DedupedCommand] {
        dedupCommands(notes, syntax: syntax, forFunction: true)
    }

    /// 计数型去重（估算专用）：与 dedupCommands 同键同
    /// 能量口径（合并音量取整归零的不计），但不拼命令串、
    /// 不存代表音符；有效组数超 150k 立即早停封顶返回，
    /// 超限曲估算不再全曲扫描。返回值 >上限 时为封顶值
    /// （maxExportBlocks+1），只用于超限拦截口径。
    static func countDeduped(_ notes: [WCNote]) -> Int {
        countDedupedWithFunctionStats(notes).events
    }

    /// 同 countDeduped，另算函数包口径：去重键
    /// 用原音高（pitch 4 与 2 不合并），实际
    /// 生成音数 + 24/tick 摊开后时长，与函数包
    /// 生成报告一致，界面预览不再拿塔口径冒充。
    /// 塔组数超上限后塔计数封顶停更，函数口径
    /// 继续扫完（函数包不受塔上限约束）。
    static func countDedupedWithFunctionStats(
        _ notes: [WCNote]
    ) -> (events: Int, functionEvents: Int,
          functionDurationTicks: Int,
          functionTickCounts: [Int]) {
        struct Key: Hashable {
            var tick: Int
            var sound: String
            var pitch: String
        }
        var energy: [Key: Double] = [:]
        energy.reserveCapacity(min(notes.count, maxExportBlocks))
        var functionEnergy: [Key: Double] = [:]
        functionEnergy.reserveCapacity(
            min(notes.count, maxExportBlocks))
        var live = 0
        var towerCapped = false
        // 有效判定与 dedupCommands 逐字同式（sqrt 后取整），
        // 不用 Σv²>=0.005² 近似——浮点边缘会差 1 组，
        // 估算块数与真导出对不上（自测实测抓到）
        func isLive(_ e: Double) -> Bool {
            min(1.0, (e * 100.0).rounded() / 100.0) > 0
        }
        for ev in notes {
            let sound = soundId(of: ev)
            if !towerCapped {
                let key = Key(tick: ev.gameTick, sound: sound,
                              pitch: formatPitch(ev))
                let before = energy[key] ?? 0
                let after = before + ev.volume
                energy[key] = after
                if !isLive(before), isLive(after) {
                    live += 1
                    if live > maxExportBlocks {
                        towerCapped = true
                    }
                }
            }
            var folded = ev
            folded.pitch = sanitizedPitch(
                ev.pitch.isFinite && ev.pitch > 0
                    ? ev.pitch
                    : ev.sound.pitch(forMidi: ev.midi))
            let functionKey = Key(
                tick: ev.gameTick, sound: sound,
                pitch: formatPitch(folded))
            functionEnergy[functionKey, default: 0]
                += ev.volume
        }
        let functionTicks = functionEnergy
            .filter { isLive($0.value) }
            .map(\.key.tick).sorted()
        // 24/tick 摊开时长模拟（与
        // spreadTicksPrioritized 同式：每 tick
        // 头 24 音钉原位、超限顺延最早空位，
        // 时长只由每 tick 音数决定与优先级无关；
        // 不抛错，超上限原样报，生成时再拒绝）。
        var occupancy: [Int: Int] = [:]
        var overflow: [Int] = []
        for tick in functionTicks {
            let t = max(0, tick)
            if occupancy[t, default: 0]
                < WCMcFolder.maxNotesPerTick {
                occupancy[t, default: 0] += 1
            } else {
                overflow.append(t)
            }
        }
        var duration = functionTicks.max() ?? 0
        var pointer = 0
        for tick in overflow {
            var t = max(pointer, tick + 1)
            while occupancy[t, default: 0]
                    >= WCMcFolder.maxNotesPerTick {
                t += 1
            }
            occupancy[t, default: 0] += 1
            pointer = t
            duration = max(duration, t)
        }
        var tickCounts = [Int](repeating: 0,
                               count: duration + 1)
        for (tick, count) in occupancy
        where tick >= 0 && tick <= duration {
            tickCounts[tick] = count
        }
        return (live, functionTicks.count, duration,
                tickCounts)
    }

    /// 导出前命令样例：与实际导出同一条链，首条为 gamerule。
    /// 只需前 limit 条：音符已按 tick 有序，攒够 limit 个
    /// 已定稿（后续音符 tick 更大、不再并入）的有效组即停，
    /// 长曲样例不再全曲去重。
    static func commandPreview(_ song: WCSong, _ opt: WCOptions,
                               limit: Int = 5) -> [String] {
        commandPreview(notes: effectiveNotes(song, opt),
                       opt, limit: limit)
    }

    static func commandPreview(notes: [WCNote], _ opt: WCOptions,
                               limit: Int = 5) -> [String] {
        guard limit > 0 else { return [] }
        let head = opt.syntax == .international
            ? "gamerule commandblockoutput false"
            : "gamerule commandBlockOutput false"
        struct Key: Hashable {
            var tick: Int
            var sound: String
            var pitch: String
        }
        var order: [Key] = []
        var groups: [Key: (WCNote, Double)] = [:]
        var finalizedLive = 0
        var finalizeIndex = 0
        for ev in notes {
            // tick 推进：order 按 tick 非降，指针前各组
            // 能量定稿（后续音符不再并入），增量数有效组
            while finalizeIndex < order.count,
                  order[finalizeIndex].tick < ev.gameTick {
                if let (_, e) = groups[order[finalizeIndex]] {
                    let vol = min(1.0,
                                  (e * 100.0).rounded() / 100.0)
                    if vol > 0 { finalizedLive += 1 }
                }
                finalizeIndex += 1
            }
            if finalizedLive >= limit { break }
            let key = Key(tick: ev.gameTick, sound: soundId(of: ev),
                          pitch: formatPitch(ev))
            if let existing = groups[key] {
                groups[key] = (existing.0,
                               existing.1 + ev.volume)
            } else {
                groups[key] = (ev, ev.volume)
                order.append(key)
            }
        }
        let commands = order.compactMap { key -> String? in
            guard let (ev, energy) = groups[key] else { return nil }
            let vol = min(1.0, (energy * 100.0).rounded() / 100.0)
            guard vol > 0 else { return nil }
            return command(for: ev, volume: vol, syntax: opt.syntax)
        }
        return [head] + Array(commands.prefix(limit))
    }

    // MARK: - 命令块链（预览与导出同源）

    struct CommandBlock {
        var blockName: String
        var command: String
        var auto: Int
        var lpMode: Int
        var delay: Int
        var note: WCNote?
    }

    static func buildCommandBlocks(_ song: WCSong,
                                   _ opt: WCOptions) -> [CommandBlock] {
        buildCommandBlocks(notes: effectiveNotes(song, opt), opt)
    }

    static func buildCommandBlocks(notes: [WCNote],
                                   _ opt: WCOptions) -> [CommandBlock] {
        let commands = dedupCommands(notes, syntax: opt.syntax)
        var blocks: [CommandBlock] = []
        blocks.reserveCapacity(commands.count + 3)
        blocks.append(CommandBlock(
            blockName: "minecraft:command_block",
            command: opt.syntax == .international
                ? "gamerule commandblockoutput false"
                : "gamerule commandBlockOutput false",
            auto: 0, lpMode: 0, delay: 0, note: nil))
        blocks.append(CommandBlock(
            blockName: "minecraft:chain_command_block",
            command: "title @a title ♪ \(sanitizeCommandTitle(opt.title)) ♪",
            auto: 1, lpMode: 2, delay: 0, note: nil))
        var prev = 0
        for cmd in commands {
            blocks.append(CommandBlock(
                blockName: "minecraft:chain_command_block",
                command: cmd.command, auto: 1, lpMode: 2,
                delay: max(0, cmd.tick - prev), note: cmd.note))
            prev = max(prev, cmd.tick)
        }
        let end = min(100_000_030, max(0, commands.last?.tick ?? 0) + 30)
        blocks.append(CommandBlock(
            blockName: "minecraft:chain_command_block",
            command: "title @a actionbar ♪ 播放结束 ♪",
            auto: 1, lpMode: 2, delay: max(0, end - prev), note: nil))
        return blocks
    }

    static func sanitizeCommandTitle(_ raw: String) -> String {
        let cleaned = raw.unicodeScalars.map { scalar -> String in
            CharacterSet.controlCharacters.contains(scalar)
                ? " " : String(scalar)
        }.joined().trimmingCharacters(in: .whitespacesAndNewlines)
        let truncated = String(cleaned.prefix(64))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return truncated.isEmpty ? "音乐" : truncated
    }

    /// 文件名净化：非法/控制字符换下划线，防路径穿越与隐藏文件，
    /// UTF-8 120 字节截断，空则回落（与旧版/安卓口径一致）。
    private static let fileBaseInvalid =
        CharacterSet(charactersIn: "\\/:*?\"<>|")
            .union(.controlCharacters)
    private static let reservedFileNames: Set<String> = [
        "CON", "PRN", "AUX", "NUL",
        "COM1", "COM2", "COM3", "COM4", "COM5",
        "COM6", "COM7", "COM8", "COM9",
        "LPT1", "LPT2", "LPT3", "LPT4", "LPT5",
        "LPT6", "LPT7", "LPT8", "LPT9",
    ]

    static func sanitizeFileBase(_ raw: String, fallback: String) -> String {
        let invalid = fileBaseInvalid
        var cleaned = String(String.UnicodeScalarView(
            raw.unicodeScalars.map {
                invalid.contains($0) ? "_" : $0
            }))
        cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        var view = Substring(cleaned)
        while let first = view.first, first == "." || first == " " {
            view = view.dropFirst()
        }
        while let last = view.last, last == "." || last == " " {
            view = view.dropLast()
        }
        cleaned = String(view)
        if reservedFileNames.contains(cleaned.uppercased()) {
            cleaned += "_"
        }
        cleaned = truncateUtf8(cleaned, maxBytes: 120)
        var tail = Substring(cleaned)
        while let last = tail.last, last == "." || last == " " {
            tail = tail.dropLast()
        }
        cleaned = String(tail)
        return cleaned.isEmpty ? fallback : cleaned
    }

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

    /// 结构名净化：模板键与预置结构名共用同一结果才对得上。
    private static let structureNameBad =
        CharacterSet.controlCharacters
            .union(.whitespacesAndNewlines)
            .union(CharacterSet(charactersIn: "/\\"))

    static func sanitizeStructureName(_ raw: String) -> String {
        let bad = structureNameBad
        var cleaned = String(String.UnicodeScalarView(
            raw.unicodeScalars.map { bad.contains($0) ? "_" : $0 }))
        cleaned = String(cleaned.prefix(64))
        while cleaned.hasPrefix(".") || cleaned.hasPrefix("_") {
            cleaned.removeFirst()
        }
        while cleaned.hasSuffix(".") || cleaned.hasSuffix("_") {
            cleaned.removeLast()
        }
        return cleaned.isEmpty ? "mystructure:music" : cleaned
    }

    /// 智能结构名：没手填（空/旧默认「音乐」）时按曲名
    /// 派生 mystructure:<曲名>，逐首注入模板键互不
    /// 覆盖、结构方块各是各的歌；手填了尊重手填。
    static func smartStructureName(title: String) -> String {
        let segment = sanitizeStructureName(
            title.replacingOccurrences(of: ":", with: "_"))
        let name = segment == "mystructure:music"
            ? "music" : segment
        return "mystructure:" + String(name.prefix(48))
    }

    static func effectiveStructureName(_ opt: WCOptions,
                                       presetFirst: Bool = false) -> String {
        if presetFirst, !opt.inventoryPreset.structureName.isEmpty {
            return sanitizeStructureName(opt.inventoryPreset.structureName)
        }
        let raw = opt.structureName
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.isEmpty || raw == "mystructure:音乐"
            || raw == "mystructure:music" || raw == "音乐" {
            return smartStructureName(title: opt.title)
        }
        return sanitizeStructureName(raw)
    }

    // MARK: - 布局

    struct Pos: Hashable {
        var x: Int
        var y: Int
        var z: Int
    }

    struct LayoutResult {
        var positions: [Pos]
        var button: Pos
        var sizeX: Int
        var sizeY: Int
        var sizeZ: Int
        var side: Int
    }

    private static func spiralHeight(blocks: Int, side: Int) -> Int {
        max(2, (max(1, blocks) - 1) / max(1, side) + 1)
    }

    private static func minSideForTower(blocks: Int,
                                        layout: WCLayout) -> Int {
        let b = max(1, blocks)
        if layout == .spiral {
            let need = (b - 1) / maxTowerHeight + 1
            return max(8, need % 2 == 0 ? need : need + 1)
        }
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

    /// 自动边长：紧凑目标高度约 20 层内；螺旋默认 8，长曲放大。
    static func autoSide(blocks: Int, layout: WCLayout) -> Int {
        if layout == .spiral {
            return minSideForTower(blocks: blocks, layout: layout)
        }
        for s in [8, 12, 16, 20, 24, 32]
        where (max(1, blocks) - 1) / (s * s) + 1 <= 20 {
            return s
        }
        return max(32, minSideForTower(blocks: blocks, layout: layout))
    }

    /// 实际边长：自动档按块数定；手动档尊重选择，
    /// 但太小会超塔高时自动放大（估算与布局共用）。
    static func effectiveSide(blocks: Int, opt: WCOptions) -> Int {
        if opt.autoSide {
            return autoSide(blocks: blocks, layout: opt.layout)
        }
        var chosen = min(max(opt.side, 2), maxLayoutSide)
        if opt.layout == .dense, chosen % 2 != 0 { chosen += 1 }
        return max(chosen, minSideForTower(blocks: blocks,
                                           layout: opt.layout))
    }

    private static func sizeFor(blocks: Int, side: Int,
                                layout: WCLayout) -> (Int, Int, Int) {
        if layout == .dense {
            return (side, (max(1, blocks) - 1) / (side * side) + 1,
                    side + 1)
        }
        return (side, spiralHeight(blocks: blocks, side: side), side)
    }

    /// 分配前上限校验：150k 块 / 边长 / 800 万格体积 / 塔高。
    /// 返回实际边长；超限抛带改法的中文错误。
    @discardableResult
    static func checkLayoutLimits(blocks: Int,
                                  opt: WCOptions) throws -> Int {
        guard blocks >= 1, blocks <= maxExportBlocks else {
            throw WCError(
                "命令块 \(blocks) 个，超过上限 \(maxExportBlocks) 个，"
                    + "继续导出会内存不足。请删减音符/关叠加，"
                    + "或拆分曲目后重试。")
        }
        if !opt.autoSide, opt.side > maxLayoutSide {
            throw WCError("布局边长 \(opt.side) 不合理，无法导出")
        }
        let side = effectiveSide(blocks: blocks, opt: opt)
        guard side >= 2, side <= maxLayoutSide else {
            throw WCError("布局边长 \(side) 不合理，无法导出")
        }
        let size = sizeFor(blocks: blocks, side: side, layout: opt.layout)
        let volume = Int64(size.0) * Int64(size.1) * Int64(size.2)
        guard volume <= Int64(maxStructureVolume) else {
            throw WCError(
                "结构体积 \(size.0)×\(size.1)×\(size.2)=\(volume) 格，"
                    + "超过上限 \(maxStructureVolume) 格，"
                    + "继续导出会内存不足。"
                    + (opt.layout == .spiral
                        ? "螺旋布局长曲占地随块数平方膨胀，"
                            + "请换紧凑满铺布局后重试。"
                        : "请删减音符或拆分曲目后重试。"))
        }
        guard size.1 <= maxTowerHeight else {
            throw WCError(
                "塔高 \(size.1) 格，超过上限 \(maxTowerHeight) 格"
                    + "（世界高度限制），继续导出塔顶会被游戏截断、"
                    + "命令链断裂。请加大占地边长，或换紧凑满铺布局。")
        }
        return side
    }

    static func layoutLimitError(blocks: Int, opt: WCOptions) -> String? {
        do {
            _ = try checkLayoutLimits(blocks: blocks, opt: opt)
            return nil
        } catch let error as WCError {
            return error.message
        } catch {
            return "布局超过导出上限"
        }
    }

    /// 布局坐标：dense 蛇形满铺（按钮北面 z=0），
    /// spiral 方形螺旋上升（按钮在首块上方）。
    /// 自检不重叠/相邻/按钮不占位，失败抛错不产出坏塔。
    static func layout(blocks count: Int,
                       opt: WCOptions) throws -> LayoutResult {
        let side = try checkLayoutLimits(blocks: count, opt: opt)
        var positions: [Pos] = []
        positions.reserveCapacity(count)
        let button: Pos
        let size: (Int, Int, Int)
        if opt.layout == .dense {
            // 蛇形满铺纯下标推导，不逐层/逐行分配顺序数组
            var index = 0
            let perLayer = side * side
            while index < count {
                let y = index / perLayer
                let inLayer = index % perLayer
                let rowIdx = inLayer / side
                let colIdx = inLayer % side
                let z = y % 2 == 0 ? rowIdx : side - 1 - rowIdx
                let x = rowIdx % 2 == 0 ? colIdx : side - 1 - colIdx
                positions.append(Pos(x: x, y: y, z: z + 1))
                index += 1
            }
            button = Pos(x: 0, y: 0, z: 0)
            size = (side, (count - 1) / perLayer + 1, side + 1)
        } else {
            var x = 0
            var y = 0
            var z = side - 1
            positions.append(Pos(x: x, y: y, z: z))
            let dirs = [(1, 0), (0, -1), (-1, 0), (0, 1)]
            var run = 0
            while positions.count < count {
                let (dx, dz) = dirs[run % 4]
                var step = 0
                while step < side - 1, positions.count < count {
                    x += dx
                    z += dz
                    positions.append(Pos(x: x, y: y, z: z))
                    step += 1
                }
                if positions.count >= count { break }
                y += 1
                positions.append(Pos(x: x, y: y, z: z))
                run += 1
            }
            button = Pos(x: positions[0].x, y: positions[0].y + 1,
                         z: positions[0].z)
            // 螺旋 y 单调上升，末块即最高，免全量 map/max
            size = (side, max(2, (positions.last?.y ?? 0) + 1), side)
        }
        guard button.x >= 0, button.x < size.0,
              button.y >= 0, button.y < size.1,
              button.z >= 0, button.z < size.2 else {
            throw WCError("按钮位置超出结构范围")
        }
        guard Set(positions).count == count else {
            throw WCError("布局位置重叠")
        }
        if count > 1 {
            for i in 0..<(count - 1) {
                let a = positions[i]
                let b = positions[i + 1]
                let dist = abs(b.x - a.x) + abs(b.y - a.y)
                    + abs(b.z - a.z)
                guard dist == 1 else { throw WCError("布局路径不相邻") }
            }
        }
        guard !positions.contains(button) else {
            throw WCError("按钮位置冲突")
        }
        return LayoutResult(positions: positions, button: button,
                            sizeX: size.0, sizeY: size.1, sizeZ: size.2,
                            side: side)
    }

    static func facings(positions: [Pos]) -> [Int] {
        positions.indices.map { i in
            guard i + 1 < positions.count else { return 5 }
            let a = positions[i]
            let b = positions[i + 1]
            switch (b.x - a.x, b.y - a.y, b.z - a.z) {
            case (0, 1, 0): return 1
            case (0, 0, -1): return 2
            case (0, 0, 1): return 3
            case (-1, 0, 0): return 4
            default: return 5
            }
        }
    }

    // MARK: - 估算 / 预览

    /// 廉价估算：去重计数 + 尺寸公式，不生成结构。
    /// 超限不抛错，limitError 带原因，导出入口同口径拦截。
    static func estimate(_ song: WCSong, _ opt: WCOptions) -> WCEstimate {
        estimate(song, notes: effectiveNotes(song, opt), opt)
    }

    static func estimate(_ song: WCSong, notes: [WCNote],
                         _ opt: WCOptions) -> WCEstimate {
        // 计数型去重：不拼十万条命令串，塔口径
        // 超 150k 封顶，函数口径同遍算清。
        let counted = countDedupedWithFunctionStats(notes)
        let events = counted.events
        let baseEvents: Int
        if opt.layerEnabled, opt.layerSound != .drums {
            var baseOpt = opt
            baseOpt.layerEnabled = false
            baseEvents = countDeduped(effectiveNotes(song, baseOpt))
        } else {
            baseEvents = events
        }
        var estimate = estimateFromCounts(
            events: events, baseEvents: baseEvents, opt)
        estimate.functionEvents = counted.functionEvents
        estimate.functionDurationTicks =
            counted.functionDurationTicks
        estimate.functionTickCounts =
            counted.functionTickCounts
        return estimate
    }

    /// 已有去重计数时只算尺寸/超限（换布局/边长不重数全曲，
    /// 批量导出螺旋超限切紧凑时复用）。
    static func estimateFromCounts(events: Int, baseEvents: Int,
                                   _ opt: WCOptions) -> WCEstimate {
        let blocks = events + 3
        let side = min(effectiveSide(blocks: blocks, opt: opt),
                       maxLayoutSide)
        let size = sizeFor(blocks: blocks, side: side, layout: opt.layout)
        return WCEstimate(
            blocks: blocks, sizeX: size.0, sizeY: size.1, sizeZ: size.2,
            events: events, baseEvents: baseEvents, side: side,
            limitError: layoutLimitError(blocks: blocks, opt: opt))
    }

    /// 结构预览：与导出同一命令块链 + 同一布局，逐块一一对应。
    /// surfaceBlocks 为表面子集（渲染只画表面，数字不变）。
    static func preview(_ song: WCSong,
                        _ opt: WCOptions,
                        estimate precomputed: WCEstimate? = nil
    ) throws -> WCPreview {
        try preview(song, notes: effectiveNotes(song, opt), opt,
                    estimate: precomputed)
    }

    static func preview(_ song: WCSong, notes: [WCNote],
                        _ opt: WCOptions,
                        estimate precomputed: WCEstimate? = nil
    ) throws -> WCPreview {
        let blocks = buildCommandBlocks(notes: notes, opt)
        let layout = try layout(blocks: blocks.count, opt: opt)
        var tick = 0
        var previewBlocks: [WCPreviewBlock] = []
        previewBlocks.reserveCapacity(blocks.count)
        for (i, block) in blocks.enumerated() {
            tick += block.delay
            let pos = layout.positions[i]
            previewBlocks.append(WCPreviewBlock(
                index: i, x: pos.x, y: pos.y, z: pos.z,
                blockName: block.blockName, command: block.command,
                tick: tick, delay: block.delay,
                notes: block.note.map { [$0] } ?? []))
        }
        // 表面判定用扁平占用网格（体积已封顶 800 万）：旧版
        // Set<Pos> 逐块 6 次哈希查找，十万块纯开销。
        let sx = layout.sizeX, sy = layout.sizeY, sz = layout.sizeZ
        var occupied = [Bool](repeating: false, count: sx * sy * sz)
        func gridIndex(_ x: Int, _ y: Int, _ z: Int) -> Int {
            (x * sy + y) * sz + z
        }
        for pos in layout.positions {
            occupied[gridIndex(pos.x, pos.y, pos.z)] = true
        }
        let dirs = [(1, 0, 0), (-1, 0, 0), (0, 1, 0),
                    (0, -1, 0), (0, 0, 1), (0, 0, -1)]
        let surface = previewBlocks.filter { block in
            dirs.contains { d in
                let nx = block.x + d.0
                let ny = block.y + d.1
                let nz = block.z + d.2
                if nx < 0 || nx >= sx || ny < 0 || ny >= sy
                    || nz < 0 || nz >= sz {
                    return true
                }
                return !occupied[gridIndex(nx, ny, nz)]
            }
        }
        return WCPreview(
            blocks: previewBlocks, surfaceBlocks: surface,
            buttonX: layout.button.x, buttonY: layout.button.y,
            buttonZ: layout.button.z,
            sizeX: layout.sizeX, sizeY: layout.sizeY,
            sizeZ: layout.sizeZ, totalTicks: tick,
            syntax: opt.syntax, layout: opt.layout,
            // 调用方已有同口径估算时复用，不再全曲重数一遍
            estimate: precomputed ?? estimate(song, notes: notes, opt))
    }

    /// 工坊派生数据一包：估算+预览+命令样例。
    struct Derived {
        var estimate: WCEstimate
        var preview: WCPreview?
        var samples: [String]
    }

    /// 单遍同源：effectiveNotes 只算一次（叠加时估算另算
    /// 未叠加计数），三者共用同一批音符。旧流程估算/预览/
    /// 样例各变换一遍，滑杆拖动时叠排队烧 CPU 与内存。
    /// 超限不建预览（命令串内存峰值正是上限要防的），
    /// 估算数字已足够提示；preview 为 nil 时调用方看
    /// estimate.limitError。
    static func derived(_ song: WCSong, _ opt: WCOptions) -> Derived {
        let notes = effectiveNotes(song, opt)
        let estimate = estimate(song, notes: notes, opt)
        let preview = estimate.limitError == nil
            ? try? preview(song, notes: notes, opt,
                           estimate: estimate) : nil
        return Derived(
            estimate: estimate,
            preview: preview,
            samples: commandPreview(notes: notes, opt))
    }
}
