import Foundation

// MARK: - Core MIDI 解析（全重写路1）
// 界检/预算/溢出防护：文件、轨道、事件、音符、meta 载荷全有上限；
// tick 用 Int64 累加并钳制，VLQ 最多 5 字节且值域校验，
// 所有下标访问先验边界，畸形文件只抛错不崩溃。

struct CoreNote: Identifiable, Hashable {
    let id: Int
    let start: Double        // 秒
    let end: Double
    let startTick: Int64
    let endTick: Int64
    let pitch: Int           // 0...127
    let channel: Int         // 0...15
    let velocity: Int        // 1...127
    var duration: Double { max(0, end - start) }
}

struct CoreChannelInfo: Identifiable, Hashable {
    let channel: Int
    let program: Int         // 首个 program change，缺省 0
    let noteCount: Int
    var id: Int { channel }
    var isDrums: Bool { channel == 9 }
}

/// 原始通道事件（note/cc/program/bend/aftertouch），
/// 供播放调度、seek chase、SF2 重建 SMF 共用同一数据源。
struct CoreChannelEvent: Hashable {
    let tick: Int64
    var time: Double
    let status: UInt8        // 高半字节类型 | 通道
    let data1: UInt8
    let data2: UInt8         // program/aftertouch 时为 0
    var channel: Int { Int(status & 0x0F) }
    var kind: UInt8 { status & 0xF0 }
}

struct CoreLyricEvent: Identifiable, Hashable {
    let id: Int
    let time: Double
    let tick: Int64
    let text: String
}

/// seek 点的控制器快照（chase 结果）。
struct CoreChaseState {
    var programs: [Int: Int] = [:]            // channel -> program
    var controllers: [Int: [Int: Int]] = [:]  // channel -> cc -> value
    var pitchBends: [Int: Int] = [:]          // channel -> 0...16383
    var channelAftertouch: [Int: Int] = [:]
    /// RPN 弯音范围（半音），channel -> semitones，缺省 2。
    var bendRanges: [Int: Double] = [:]
}

enum CoreMIDIParseError: LocalizedError {
    case tooLarge
    case notMIDI
    case truncated
    case unsupportedDivision
    case budgetExceeded(String)

    var errorDescription: String? {
        switch self {
        case .tooLarge: return "文件过大（上限 64MB）"
        case .notMIDI: return "不是 MIDI 文件（文件头不是 MThd）"
        case .truncated: return "MIDI 文件截断或损坏"
        case .unsupportedDivision: return "不支持的 MIDI 时间划分"
        case .budgetExceeded(let what): return "MIDI 内容超限：\(what)"
        }
    }
}

struct CoreParsedMIDI {
    let title: String?
    let duration: Double
    let notes: [CoreNote]                 // 按 start 排序
    let channels: [CoreChannelInfo]       // 只含有音符的通道
    let events: [CoreChannelEvent]        // 按 tick 排序（同 tick 保持文件序）
    let lyrics: [CoreLyricEvent]
    let minPitch: Int
    let maxPitch: Int
    let division: Int                     // PPQ；SMPTE 时为换算后的等效 PPQ
    let isSMPTE: Bool
    let timeSignatureNumerator: Int
    let timeSignatureDenominator: Int     // 4 = 四分音符一拍
    let keySignatureSharps: Int
    let maxNoteDuration: Double

    struct TempoSegment {
        let tick: Int64
        let secondsAtStart: Double
        let secondsPerTick: Double
        let microsPerQuarter: Int
    }
    let tempoSegments: [TempoSegment]
    /// chase 相关事件子集（program/CC/bend/触后），解析时
    /// 预过滤：seek chase 只扫这部分，不再从头线性扫全部
    /// note 事件（黑乐谱 seek 主线程卡顿主因）。nil 表示
    /// 未预计算（编辑器手工构造），chase 退回扫 events。
    var controlEvents: [CoreChannelEvent]? = nil
    /// 音符 end 的线段树（max-end，叶子=按 start 排序的
    /// notes，2*pow2 数组）：activeNotes/可见窗/电平
    /// 查询只访问真正重叠的音符。旧版靠全局
    /// maxNoteDuration 回看：一首黑乐谱只要有一个全曲
    /// 长音（或未关音在曲末收尾），每帧电平/键盘/卷帘
    /// 就把已播部分整段重扫（15fps×16 轨电平+Master
    /// 重复扫同一窗），主线程被 UI 扫死、40Hz 调度
    /// timer 饿死、事件过期爆发。nil=编辑器手工构造，
    /// 查询退回旧窗口扫。
    var noteEndTree: [Double]? = nil

    static let maxFileBytes = 64 * 1024 * 1024
    static let maxNotes = 1_000_000
    static let maxEvents = 2_000_000
    static let maxTracks = 1024
    static let maxMetaBytes = 1_048_576
    static let maxTick: Int64 = 1 << 40

    // MARK: 时间换算

    private func segment(forTick tick: Int64) -> TempoSegment {
        var lo = 0
        var hi = tempoSegments.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if tempoSegments[mid].tick <= tick { lo = mid + 1 } else { hi = mid }
        }
        return tempoSegments[max(0, lo - 1)]
    }

    func seconds(atTick tick: Int64) -> Double {
        let seg = segment(forTick: tick)
        let value = seg.secondsAtStart
            + Double(max(0, tick - seg.tick)) * seg.secondsPerTick
        return value.isFinite ? max(0, value) : 0
    }

    func tick(atSeconds seconds: Double) -> Int64 {
        guard seconds.isFinite, seconds > 0 else { return 0 }
        var lo = 0
        var hi = tempoSegments.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if tempoSegments[mid].secondsAtStart <= seconds {
                lo = mid + 1
            } else { hi = mid }
        }
        let seg = tempoSegments[max(0, lo - 1)]
        guard seg.secondsPerTick > 0 else { return seg.tick }
        let delta = (seconds - seg.secondsAtStart) / seg.secondsPerTick
        let clamped = min(max(delta, 0), Double(Self.maxTick))
        return min(Self.maxTick, seg.tick + Int64(clamped))
    }

    func bpm(atSeconds seconds: Double) -> Double {
        let mpq = segment(forTick: tick(atSeconds: seconds)).microsPerQuarter
        guard mpq > 0 else { return 120 }
        return min(1000, max(1, 60_000_000.0 / Double(mpq)))
    }

    var ticksPerBeat: Int64 {
        let ppq = Int64(max(1, division))
        // 一拍 = 4/denominator 个四分音符
        let denom = max(1, timeSignatureDenominator)
        return max(1, ppq * 4 / Int64(denom))
    }

    var ticksPerBar: Int64 {
        ticksPerBeat * Int64(max(1, timeSignatureNumerator))
    }

    func barBeatTick(atSeconds seconds: Double)
        -> (bar: Int, beat: Int, tick: Int) {
        let tick = max(0, tick(atSeconds: seconds))
        let bar = tick / ticksPerBar + 1
        let inBar = tick % ticksPerBar
        let beat = inBar / ticksPerBeat + 1
        let sixteenth = max(1, ticksPerBeat / 4)
        let sub = (inBar % ticksPerBeat) / sixteenth + 1
        return (Int(min(bar, 999_999)), Int(beat), Int(sub))
    }

    var timeSignatureText: String {
        "\(timeSignatureNumerator)/\(timeSignatureDenominator)"
    }

    var keySignatureText: String {
        let names = ["Cb", "Gb", "Db", "Ab", "Eb", "Bb", "F", "C",
                     "G", "D", "A", "E", "B", "F#", "C#"]
        let idx = min(names.count - 1, max(0, keySignatureSharps + 7))
        return names[idx]
    }

    // MARK: 查询（二分，不做线性扫）

    /// start 在 [from, to) 的音符切片。
    func notes(from: Double, to: Double) -> ArraySlice<CoreNote> {
        var lo = 0
        var hi = notes.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if notes[mid].start < from { lo = mid + 1 } else { hi = mid }
        }
        var end = lo
        var hi2 = notes.count
        while end < hi2 {
            let mid = (end + hi2) / 2
            if notes[mid].start < to { end = mid + 1 } else { hi2 = mid }
        }
        return notes[lo..<end]
    }

    /// start < bound 的音符数（二分上界）。
    private func startUpperBound(_ bound: Double) -> Int {
        var lo = 0
        var hi = notes.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if notes[mid].start < bound { lo = mid + 1 }
            else { hi = mid }
        }
        return lo
    }

    /// 遍历 start < startBound 且 end > endAfter 的音符
    /// 下标（升序）。有线段树时剪掉 max-end <= endAfter
    /// 的整段，成本随命中数走；无树退回窗口扫。
    private func forEachOverlapping(
        startBound: Double, endAfter: Double,
        _ body: (Int) -> Void) {
        let hi = startUpperBound(startBound)
        guard hi > 0 else { return }
        guard let tree = noteEndTree, tree.count >= 2 else {
            let lo = startUpperBound(endAfter - maxNoteDuration)
            for index in lo..<hi where notes[index].end > endAfter {
                body(index)
            }
            return
        }
        let size = tree.count / 2
        // 迭代 DFS，左先于右保证下标升序（绘制序不变）
        var stack: [(node: Int, l: Int, r: Int)] = [(1, 0, size)]
        while let (node, l, r) = stack.popLast() {
            if l >= hi || tree[node] <= endAfter { continue }
            if r - l == 1 {
                if l < notes.count { body(l) }
                continue
            }
            let mid = (l + r) / 2
            stack.append((node * 2 + 1, mid, r))
            stack.append((node * 2, l, mid))
        }
    }

    /// 与 [from, to) 重叠的音符（start < to 且 end > from），
    /// 按 start 升序。卷帘/轨道画布可见窗用，替代
    /// notes(from: start - maxNoteDuration) 全窗扫。
    func notesOverlapping(from: Double, to: Double) -> [CoreNote] {
        var result: [CoreNote] = []
        forEachOverlapping(startBound: to, endAfter: from) {
            result.append(notes[$0])
        }
        return result
    }

    /// 某通道在 time 时刻的活跃力度峰值（电平表每帧
    /// 用，不分配数组、不扫已结束音符）。
    func peakVelocity(channel: Int, at time: Double) -> Int {
        var peak = 0
        forEachOverlapping(startBound: time + 0.000_5,
                           endAfter: time) { index in
            let note = notes[index]
            if note.channel == channel, note.start <= time,
               note.velocity > peak {
                peak = note.velocity
            }
        }
        return peak
    }

    /// seek 到 seconds 时仍在响的长音（补触发用）。
    /// 走 max-end 线段树只访问真正重叠的音符（旧版
    /// maxNoteDuration 窗口扫：一首有整曲长音的黑
    /// MIDI 窗口即全曲，seek/续播/键盘高亮 15fps
    /// 全量 filter，主线程吃满、tick 饿死）。
    func activeNotes(atSeconds seconds: Double) -> [CoreNote] {
        var result: [CoreNote] = []
        forEachOverlapping(startBound: seconds + 0.000_5,
                           endAfter: seconds + 0.03) { index in
            let note = notes[index]
            if note.start <= seconds {
                result.append(note)
            }
        }
        return result
    }

    /// startTick 在 [from, to) 的音符切片（二分）。
    /// notes 按 startTick 升序（解析与编辑器构造均保序）；
    /// 乐谱按页取音走此路，不再全表扫描过滤。
    func notes(startTickFrom from: Int64,
               to: Int64) -> ArraySlice<CoreNote> {
        func lowerBound(_ tick: Int64) -> Int {
            var lo = 0
            var hi = notes.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if notes[mid].startTick < tick { lo = mid + 1 }
                else { hi = mid }
            }
            return lo
        }
        let lo = lowerBound(from)
        let hi = max(lo, lowerBound(to))
        return notes[lo..<hi]
    }

    /// seconds 之前全部控制器/program/bend 的最终状态 + RPN 弯音范围。
    func chaseState(atSeconds seconds: Double) -> CoreChaseState {
        // 平铺数组累积（旧版每事件嵌套字典写
        // controllers[ch][cc]，CC 密集的黑 MIDI seek
        // 到后段主线程扫数十万事件+哈希，seek/续播/
        // 重建全卡在这一扫上）；语义与旧版逐项一致，
        // 末尾才组装字典。-1 = 未设。
        var programs = [Int](repeating: -1, count: 16)
        var bends = [Int](repeating: -1, count: 16)
        var aftertouch = [Int](repeating: -1, count: 16)
        var controllers = [Int](repeating: -1, count: 16 * 128)
        var bendRanges = [Double](repeating: -1, count: 16)
        var rpnMSB = [Int](repeating: -1, count: 16)
        var rpnLSB = [Int](repeating: -1, count: 16)
        var bendCoarse = [Int](repeating: -1, count: 16)
        // 只扫控制事件子集 + 二分定上界：seek 到曲尾
        // 不再全量扫 note 事件（time 随 tick 单调）。
        let source = controlEvents ?? events
        var lo = 0
        var hi = source.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if source[mid].time <= seconds { lo = mid + 1 }
            else { hi = mid }
        }
        for event in source[..<lo] {
            let ch = event.channel
            switch event.kind {
            case 0xC0:
                programs[ch] = Int(event.data1)
            case 0xE0:
                bends[ch] =
                    Int(event.data1) | (Int(event.data2) << 7)
            case 0xD0:
                aftertouch[ch] = Int(event.data1)
            case 0xB0:
                let cc = Int(event.data1)
                let value = Int(event.data2)
                if cc == 121 {           // Reset All Controllers
                    for i in 0..<128 {
                        controllers[ch * 128 + i] = -1
                    }
                    bends[ch] = 8192
                } else if cc == 120 || cc == 123 {
                    controllers[ch * 128 + 64] = 0
                } else {
                    controllers[ch * 128 + cc] = value
                }
                switch cc {
                case 101: rpnMSB[ch] = value
                case 100: rpnLSB[ch] = value
                case 6 where rpnMSB[ch] == 0 && rpnLSB[ch] == 0:
                    bendCoarse[ch] = value
                    let fine = controllers[ch * 128 + 38]
                    bendRanges[ch] = Double(value)
                        + Double(fine >= 0 ? fine : 0) / 100
                case 38 where rpnMSB[ch] == 0 && rpnLSB[ch] == 0:
                    bendRanges[ch] = Double(
                        bendCoarse[ch] >= 0 ? bendCoarse[ch] : 2)
                        + Double(value) / 100
                default: break
                }
            default: break
            }
        }
        var state = CoreChaseState()
        for ch in 0..<16 {
            if programs[ch] >= 0 { state.programs[ch] = programs[ch] }
            if bends[ch] >= 0 { state.pitchBends[ch] = bends[ch] }
            if aftertouch[ch] >= 0 {
                state.channelAftertouch[ch] = aftertouch[ch]
            }
            if bendRanges[ch] >= 0 {
                state.bendRanges[ch] = bendRanges[ch]
            }
            var ccDict: [Int: Int] = [:]
            for cc in 0..<128 {
                let value = controllers[ch * 128 + cc]
                if value >= 0 { ccDict[cc] = value }
            }
            if !ccDict.isEmpty { state.controllers[ch] = ccDict }
        }
        return state
    }

    func notes(channel: Int) -> [CoreNote] {
        notes.filter { $0.channel == channel }
    }

    // MARK: 解析

    static func parse(_ data: Data) throws -> CoreParsedMIDI {
        guard data.count <= maxFileBytes else {
            throw CoreMIDIParseError.tooLarge
        }
        let bytes = [UInt8](data)
        guard bytes.count >= 14,
              Array(bytes[0..<4]) == Array("MThd".utf8) else {
            throw CoreMIDIParseError.notMIDI
        }
        func u16(_ off: Int) -> Int {
            (Int(bytes[off]) << 8) | Int(bytes[off + 1])
        }
        func u32(_ off: Int) -> Int64 {
            (Int64(bytes[off]) << 24) | (Int64(bytes[off + 1]) << 16)
                | (Int64(bytes[off + 2]) << 8) | Int64(bytes[off + 3])
        }
        let headerLen = u32(4)
        guard headerLen >= 6, 8 + headerLen <= Int64(bytes.count) else {
            throw CoreMIDIParseError.truncated
        }
        let trackCount = u16(10)
        guard trackCount <= maxTracks else {
            throw CoreMIDIParseError.budgetExceeded("轨道数")
        }
        let rawDivision = u16(12)
        let isSMPTE = rawDivision & 0x8000 != 0
        var division = rawDivision
        var smpteSecondsPerTick = 0.0
        if isSMPTE {
            // 高字节为负帧率（补码），低字节每帧 tick 数
            let fpsByte = Int8(bitPattern: UInt8(rawDivision >> 8))
            let fps = -Int(fpsByte)
            let ticksPerFrame = rawDivision & 0xFF
            guard fps > 0, fps <= 120, ticksPerFrame > 0 else {
                throw CoreMIDIParseError.unsupportedDivision
            }
            // 29.97 drop-frame 按 30000/1001
            let realFPS = fps == 29 ? 30000.0 / 1001.0 : Double(fps)
            smpteSecondsPerTick = 1.0 / (realFPS * Double(ticksPerFrame))
            // 等效 PPQ 按 120BPM（一拍 0.5 秒）换算：
            // division 个 SMPTE tick ≈ 0.5 秒，小节/拍
            // 换算与 renderSMF 的 tempo 口径一致。
            // 旧版写死 480：1000 tick/秒的 SMPTE 曲
            // 一拍被算成 0.48 秒、SF2 渲染更按
            // 480PPQ/500000mpq 把速度整体放错倍率。
            division = min(32_767, max(1, Int(
                (0.5 / smpteSecondsPerTick).rounded())))
        } else {
            guard division > 0 else {
                throw CoreMIDIParseError.unsupportedDivision
            }
        }

        var pos = 8 + Int(headerLen)
        var title: String?
        var timeSigNum = 4
        var timeSigDen = 4
        var timeSigSeen = false
        var keySharps = 0
        var tempoPoints: [(tick: Int64, mpq: Int)] = [(0, 500_000)]
        var rawEvents: [CoreChannelEvent] = []
        // 按文件大小估事件数预留（每事件至少约 3 字节），
        // 黑 MIDI 数十万事件免反复扩容拷贝
        rawEvents.reserveCapacity(
            min(maxEvents, max(4096, bytes.count / 3)))
        var rawLyrics: [(tick: Int64, text: String)] = []
        // meta 0x01 是通用文本（常塞版权/制作信息），
        // 与真歌词 0x05 分开收集：有 0x05 时 0x01
        // 绝不混入歌词；无 0x05 的卡拉OK 文件才用
        // 0x01 兜底（见下方 lyrics 组装）。
        var rawTextEvents: [(tick: Int64, text: String)] = []
        // 未配对 note-on：key = channel<<7|pitch，FIFO 队列
        // （头指针防 O(n²)）。固定 2048 槽数组替代字典，
        // 逐 note 免哈希（密集曲解析热路径）。
        var openNotes = [[(tick: Int64, velocity: Int)]](
            repeating: [], count: 16 * 128)
        var openHeads = [Int](repeating: 0, count: 16 * 128)
        var openCount = 0
        var finished: [(startTick: Int64, endTick: Int64, pitch: Int,
                        channel: Int, velocity: Int)] = []
        finished.reserveCapacity(
            min(maxNotes, max(4096, bytes.count / 6)))
        var firstProgram = [Int](repeating: -1, count: 16)
        var channelNoteCounts = [Int](repeating: 0, count: 16)
        var maxTickSeen: Int64 = 0
        var eventBudget = maxEvents

        func closeNote(channel: Int, pitch: Int, atTick tick: Int64) {
            let key = (channel << 7) | pitch
            let head = openHeads[key]
            guard head < openNotes[key].count else { return }
            let opened = openNotes[key][head]
            openHeads[key] = head + 1
            openCount -= 1
            if head + 1 == openNotes[key].count {
                openNotes[key].removeAll(keepingCapacity: true)
                openHeads[key] = 0
            }
            finished.append((opened.tick, max(tick, opened.tick),
                             pitch, channel, opened.velocity))
        }

        var tracksRead = 0
        while pos + 8 <= bytes.count, tracksRead < trackCount {
            let chunkType = Array(bytes[pos..<(pos + 4)])
            let chunkLen = u32(pos + 4)
            let chunkStart = pos + 8
            guard chunkLen >= 0,
                  Int64(chunkStart) + chunkLen <= Int64(bytes.count) else {
                throw CoreMIDIParseError.truncated
            }
            let chunkEnd = chunkStart + Int(chunkLen)
            pos = chunkEnd
            guard chunkType == Array("MTrk".utf8) else { continue }
            tracksRead += 1

            var p = chunkStart
            var tick: Int64 = 0
            var runningStatus: UInt8 = 0

            func readVLQ() throws -> Int64 {
                var value: Int64 = 0
                for _ in 0..<5 {
                    guard p < chunkEnd else {
                        throw CoreMIDIParseError.truncated
                    }
                    let byte = bytes[p]
                    p += 1
                    // 值域钳制：5 字节 VLQ 上限 0x0FFF_FFFF 量级
                    value = (value << 7) | Int64(byte & 0x7F)
                    if value > maxTick {
                        throw CoreMIDIParseError.budgetExceeded("delta-time")
                    }
                    if byte & 0x80 == 0 { return value }
                }
                throw CoreMIDIParseError.truncated
            }

            while p < chunkEnd {
                let delta = try readVLQ()
                tick = min(maxTick, tick + delta)
                maxTickSeen = max(maxTickSeen, tick)
                guard p < chunkEnd else { break }
                var status = bytes[p]
                if status < 0x80 {
                    guard runningStatus != 0 else {
                        throw CoreMIDIParseError.truncated
                    }
                    status = runningStatus
                } else {
                    p += 1
                    if status < 0xF0 { runningStatus = status }
                }

                if status == 0xFF {  // meta
                    runningStatus = 0
                    guard p < chunkEnd else {
                        throw CoreMIDIParseError.truncated
                    }
                    let type = bytes[p]
                    p += 1
                    let len = try readVLQ()
                    guard len <= Int64(maxMetaBytes),
                          Int64(p) + len <= Int64(chunkEnd) else {
                        throw CoreMIDIParseError.budgetExceeded("meta 载荷")
                    }
                    let payloadStart = p
                    p += Int(len)
                    switch type {
                    case 0x51 where len == 3 && !isSMPTE:
                        let mpq = (Int(bytes[payloadStart]) << 16)
                            | (Int(bytes[payloadStart + 1]) << 8)
                            | Int(bytes[payloadStart + 2])
                        if mpq > 0 {
                            tempoPoints.append((tick, mpq))
                        }
                    case 0x58 where len >= 2 && !timeSigSeen:
                        timeSigSeen = true
                        timeSigNum = min(32, max(1, Int(bytes[payloadStart])))
                        let denPow = min(7, Int(bytes[payloadStart + 1]))
                        timeSigDen = 1 << denPow
                    case 0x59 where len >= 1:
                        keySharps = min(7, max(-7,
                            Int(Int8(bitPattern: bytes[payloadStart]))))
                    case 0x03 where title == nil && len > 0:
                        let slice = Array(bytes[payloadStart..<p])
                        title = Self.decodeText(slice)
                    case 0x05:
                        if rawLyrics.count < 100_000, len > 0 {
                            let slice = Array(bytes[payloadStart..<p])
                            if let text = Self.decodeText(slice),
                               !text.isEmpty {
                                rawLyrics.append((tick, text))
                            }
                        }
                    case 0x01:
                        if rawTextEvents.count < 100_000, len > 0 {
                            let slice = Array(bytes[payloadStart..<p])
                            if let text = Self.decodeText(slice),
                               !text.isEmpty,
                               !Self.isCopyrightText(text) {
                                rawTextEvents.append((tick, text))
                            }
                        }
                    case 0x2F:
                        p = chunkEnd
                    default:
                        break
                    }
                    continue
                }
                if status == 0xF0 || status == 0xF7 {  // SysEx 跳过
                    runningStatus = 0
                    let len = try readVLQ()
                    guard Int64(p) + len <= Int64(chunkEnd) else {
                        throw CoreMIDIParseError.truncated
                    }
                    p += Int(len)
                    continue
                }
                guard status >= 0x80, status < 0xF0 else {
                    throw CoreMIDIParseError.truncated
                }
                let kind = status & 0xF0
                let channel = Int(status & 0x0F)
                let dataCount = (kind == 0xC0 || kind == 0xD0) ? 1 : 2
                guard p + dataCount <= chunkEnd else {
                    throw CoreMIDIParseError.truncated
                }
                let d1 = bytes[p] & 0x7F
                let d2: UInt8 = dataCount == 2 ? bytes[p + 1] & 0x7F : 0
                p += dataCount

                eventBudget -= 1
                guard eventBudget >= 0 else {
                    throw CoreMIDIParseError.budgetExceeded("事件数")
                }
                rawEvents.append(CoreChannelEvent(
                    tick: tick, time: 0, status: status,
                    data1: d1, data2: d2))

                switch kind {
                case 0x90 where d2 > 0:
                    guard finished.count + openCount < maxNotes else {
                        throw CoreMIDIParseError.budgetExceeded("音符数")
                    }
                    let key = (channel << 7) | Int(d1)
                    openNotes[key].append((tick, Int(d2)))
                    openCount += 1
                    channelNoteCounts[channel] += 1
                case 0x80, 0x90:
                    closeNote(channel: channel, pitch: Int(d1), atTick: tick)
                case 0xC0:
                    if firstProgram[channel] < 0 {
                        firstProgram[channel] = Int(d1)
                    }
                case 0xB0 where d1 == 120 || d1 == 123:
                    // All Sound/Notes Off：关闭该通道全部开音
                    for pitch in 0...127 {
                        let key = (channel << 7) | pitch
                        while openHeads[key] < openNotes[key].count {
                            closeNote(channel: channel, pitch: pitch,
                                      atTick: tick)
                        }
                    }
                default:
                    break
                }
            }
        }

        // 未关闭的音符在曲末收尾
        for (key, queue) in openNotes.enumerated() {
            let head = openHeads[key]
            guard head < queue.count else { continue }
            for index in head..<queue.count {
                let opened = queue[index]
                finished.append((opened.tick,
                                 max(maxTickSeen, opened.tick),
                                 key & 0x7F, key >> 7, opened.velocity))
            }
        }

        // tempo 段：同 tick 后到覆盖，tick 升序
        tempoPoints.sort { $0.tick < $1.tick }
        var segments: [TempoSegment] = []
        var segSeconds = 0.0
        var lastTick: Int64 = 0
        var lastMPQ = 500_000
        for point in tempoPoints {
            if point.tick == lastTick, !segments.isEmpty {
                segments.removeLast()
            } else if point.tick > lastTick {
                let spt = isSMPTE ? smpteSecondsPerTick
                    : Double(lastMPQ) / 1_000_000.0 / Double(division)
                segSeconds += Double(point.tick - lastTick) * spt
                lastTick = point.tick
            }
            lastMPQ = point.mpq
            let spt = isSMPTE ? smpteSecondsPerTick
                : Double(point.mpq) / 1_000_000.0 / Double(division)
            segments.append(TempoSegment(
                tick: point.tick, secondsAtStart: segSeconds,
                secondsPerTick: spt, microsPerQuarter: point.mpq))
        }
        if segments.isEmpty {
            let spt = isSMPTE ? smpteSecondsPerTick
                : 0.5 / Double(max(1, division))
            segments = [TempoSegment(tick: 0, secondsAtStart: 0,
                                     secondsPerTick: spt,
                                     microsPerQuarter: 500_000)]
        }

        // 段表回填时间：notes/events 按 tick 升序查询，
        // 段指针单调推进（回退查询才二分重置），替代逐个
        // 二分段表（公式与 seconds(atTick:) 一致）。
        var segIndex = 0
        func secondsFast(_ tick: Int64) -> Double {
            if tick < segments[segIndex].tick {
                var lo = 0
                var hi = segments.count
                while lo < hi {
                    let mid = (lo + hi) / 2
                    if segments[mid].tick <= tick { lo = mid + 1 }
                    else { hi = mid }
                }
                segIndex = max(0, lo - 1)
            } else {
                while segIndex + 1 < segments.count,
                      segments[segIndex + 1].tick <= tick {
                    segIndex += 1
                }
            }
            let seg = segments[segIndex]
            let value = seg.secondsAtStart
                + Double(max(0, tick - seg.tick))
                * seg.secondsPerTick
            return value.isFinite ? max(0, value) : 0
        }

        finished.sort {
            $0.startTick != $1.startTick
                ? $0.startTick < $1.startTick
                : $0.pitch < $1.pitch
        }
        var notes: [CoreNote] = []
        notes.reserveCapacity(finished.count)
        var minPitch = 127
        var maxPitch = 0
        var maxNoteDuration = 0.0
        for (index, item) in finished.enumerated() {
            let start = secondsFast(item.startTick)
            var end = secondsFast(item.endTick)
            if end <= start { end = start + 0.05 }
            minPitch = min(minPitch, item.pitch)
            maxPitch = max(maxPitch, item.pitch)
            maxNoteDuration = max(maxNoteDuration, end - start)
            notes.append(CoreNote(
                id: index, start: start, end: end,
                startTick: item.startTick, endTick: item.endTick,
                pitch: item.pitch, channel: item.channel,
                velocity: item.velocity))
        }
        if notes.isEmpty { minPitch = 60; maxPitch = 60 }

        // 单轨事件本就 tick 非降，免全量排序；多轨稳定
        // 排序保文件序。时间原地回填，不再 map 出第二份数组。
        // 同 tick 次序按类：noteOff < 控制 < noteOn。
        // 黑 MIDI 多轨同通道同音高密布，只按 tick 合并
        // 时序由轨道序决定，track1 的 noteOn 可排在
        // track2 同 tick noteOff 前，合成器同槽重触发
        // 后立刻被旧 off 掐死（丢音/摆烂）；控制先于
        // noteOn 保证 program/CC/踏板对该音生效。
        // 类内稳定排序保文件序（chase 语义不变）。
        if tracksRead > 1 {
            func tickPriority(_ event: CoreChannelEvent) -> Int {
                switch event.kind {
                case 0x80: return 0
                case 0x90: return event.data2 > 0 ? 2 : 0
                default: return 1
                }
            }
            rawEvents.sort {
                if $0.tick != $1.tick { return $0.tick < $1.tick }
                return tickPriority($0) < tickPriority($1)
            }
            rawLyrics.sort { $0.tick < $1.tick }
            rawTextEvents.sort { $0.tick < $1.tick }
        }
        for index in rawEvents.indices {
            rawEvents[index].time = secondsFast(rawEvents[index].tick)
        }
        let events = rawEvents
        // chase 子集预过滤（见 controlEvents）
        var controlEvents: [CoreChannelEvent] = []
        controlEvents.reserveCapacity(min(events.count, 65_536))
        for event in events {
            switch event.kind {
            case 0xB0, 0xC0, 0xD0, 0xE0:
                controlEvents.append(event)
            default: break
            }
        }
        // 有真歌词 0x05 就只用它；0x01 仅在无 0x05
        // 时兜底，且版权行已在收集时剔除。
        let lyricSource = rawLyrics.isEmpty
            ? rawTextEvents : rawLyrics
        let lyrics = lyricSource
            .enumerated()
            .map { CoreLyricEvent(id: $0.offset,
                                  time: secondsFast($0.element.tick),
                                  tick: $0.element.tick,
                                  text: $0.element.text) }
        let channels = (0..<16).compactMap { ch -> CoreChannelInfo? in
            guard channelNoteCounts[ch] > 0 else { return nil }
            return CoreChannelInfo(
                channel: ch,
                program: max(0, firstProgram[ch]),
                noteCount: channelNoteCounts[ch])
        }
        let duration = max(secondsFast(maxTickSeen),
                           notes.last?.end ?? 0)
        // max-end 线段树（见 noteEndTree）：叶子 end，
        // 内部节点取子段最大值，O(n) 建树
        var noteEndTree: [Double]? = nil
        if !notes.isEmpty {
            var size = 1
            while size < notes.count { size <<= 1 }
            var tree = [Double](repeating: -Double.infinity,
                                 count: size * 2)
            for (index, note) in notes.enumerated() {
                tree[size + index] = note.end
            }
            var node = size - 1
            while node >= 1 {
                tree[node] = max(tree[node * 2],
                                 tree[node * 2 + 1])
                node -= 1
            }
            noteEndTree = tree
        }
        return CoreParsedMIDI(
            title: title, duration: duration, notes: notes,
            channels: channels, events: events, lyrics: lyrics,
            minPitch: minPitch, maxPitch: maxPitch,
            division: division, isSMPTE: isSMPTE,
            timeSignatureNumerator: timeSigNum,
            timeSignatureDenominator: timeSigDen,
            keySignatureSharps: keySharps,
            maxNoteDuration: maxNoteDuration,
            tempoSegments: segments,
            controlEvents: controlEvents,
            noteEndTree: noteEndTree)
    }

    /// 版权/制作信息行判定（meta 0x01 兜底歌词时剔除，
    /// 防 © 行混进歌词屏）。
    private static func isCopyrightText(_ text: String) -> Bool {
        let lower = text.lowercased()
        return text.contains("©") || text.contains("(c)")
            || lower.contains("copyright")
            || lower.hasPrefix("all rights reserved")
    }

    /// MIDI 文本解码：UTF-8 优先，其次 GB18030 与
    /// Shift-JIS 真解码按可读性评分择优（老中文/日文
    /// 文件此前退 Latin1 必乱码），最后 Latin1 兜底不丢。
    private static func decodeText(_ slice: [UInt8]) -> String? {
        // 去掉尾部 NUL 填充（部分写入器定长填充）
        var bytes = slice
        while bytes.last == 0 { bytes.removeLast() }
        guard !bytes.isEmpty else { return nil }
        let data = Data(bytes)
        func cleaned(_ text: String?) -> String? {
            guard let text else { return nil }
            let trimmed = text.trimmingCharacters(
                in: .whitespacesAndNewlines
                    .union(CharacterSet(charactersIn: "\u{FEFF}")))
            return trimmed.isEmpty ? nil : trimmed
        }
        if let utf8 = cleaned(String(data: data, encoding: .utf8)),
           !utf8.contains("\u{FFFD}") {
            return utf8
        }
        let gb18030 = String.Encoding(rawValue:
            CFStringConvertEncodingToNSStringEncoding(
                CFStringEncoding(
                    CFStringEncodings.GB_18030_2000.rawValue)))
        let candidates = [gb18030, .shiftJIS].compactMap {
            cleaned(String(data: data, encoding: $0))
        }
        if let best = candidates.max(by: {
            decodeScore($0) < decodeScore($1)
        }), decodeScore(best) > 0 {
            return best
        }
        return cleaned(String(data: data, encoding: .isoLatin1))
    }

    /// 解码可读性分：CJK/假名/谚文与常用标点加分，
    /// 替换符/私用区/控制符重罚。GB 与 SJIS 互解
    /// 对方字节常产出私用区或生僻字，靠此分开。
    private static func decodeScore(_ text: String) -> Int {
        var score = 0
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x4E00...0x9FFF, 0x3400...0x4DBF:
                score += 3            // 汉字
            case 0x3040...0x30FF, 0x31F0...0x31FF:
                score += 4            // 假名（SJIS 强信号）
            case 0xAC00...0xD7AF:
                score += 3            // 谚文
            case 0x20...0x7E:
                score += 1            // ASCII 可见
            case 0xFFFD, 0xE000...0xF8FF, 0x00...0x1F:
                score -= 6            // 替换/私用/控制
            default:
                score -= 1
            }
        }
        return score
    }

    // MARK: SF2 播放用 SMF 重建

    struct CoreRenderOptions {
        var mutedChannels: Set<Int> = []
        var transpose: Int = 0            // 半音，鼓通道不移
        var channelVolumes: [Int: Float] = [:]  // 0...1 用户音量乘子（乘原 CC7）
        var channelPans: [Int: Float] = [:]     // -1...1 覆盖 CC10
        var masterVolume: Float = 1
        /// SF2 播放专用：bank 选择归一 GM bank0
        /// （见 renderSMF 头部注释）。编辑器导出
        /// 不开，原曲 bank 原样落盘。
        var normalizeBankSelect = false
        var startSeconds: Double = 0      // 从此切并 chase
        /// 调用方已算好的 chase（播放器 prepareSound 同一份），
        /// 传入免 render 内重复扫一遍。
        var precomputedChase: CoreChaseState? = nil
        /// 取消探针（SF2 后台准备代际闸门）：渲染中
        /// 定期查，过期即中止返回空 Data。旧版整曲
        /// render 不可取消，串行准备队列被过期任务
        /// 堵死，后续 seek 的新准备排队等它渲染完
        /// 才开工（黑 MIDI 整曲数秒，越 seek 越堵）。
        var shouldContinue: (() -> Bool)? = nil
    }

    /// 生成从 startSeconds 起的规范 SMF（format 0）：
    /// 头部注入 chase 状态（program/CC/bend/触后/RPN），
    /// 跨切点的长音补触发，静音/移调/音量/声像在此烘焙。
    /// 流式三路合并（未来 tempo / 长音 note-off / 事件流，
    /// 均已按 tick 有序）直写字节：旧版逐事件建 [UInt8]
    /// 数组入 body 再全量 sort，SF2 每次 seek/滑杆重建
    /// 都付 O(N log N)+N 次小分配。输出与旧版逐字节一致
    /// （同 tick 序：tempo < 长音 off < 事件，头部 tick0
    /// 组保持 tempo/拍号/chase/长音 on 原序）。
    func renderSMF(options: CoreRenderOptions) -> Data {
        let startTick = tick(atSeconds: max(0, options.startSeconds))
        let chase = options.precomputedChase
            ?? chaseState(atSeconds: max(0, options.startSeconds))
        // SMPTE：division 已是等效 PPQ（见解析处），
        // tempo 必须按真实秒/tick 反算 mpq=
        // secondsPerTick×ppq×1e6，事件 tick 原样
        // 输出才与原曲同速；旧版 480PPQ+默认
        // 500000mpq，tick 率不是 960/秒的 SMPTE
        // 曲 SF2 播放整体变速（时长/进度全错位）。
        let ppq = max(1, division)
        func effectiveMPQ(
            _ segment: TempoSegment) -> Int {
            guard isSMPTE else {
                return segment.microsPerQuarter
            }
            let mpq = segment.secondsPerTick
                * Double(ppq) * 1_000_000
            guard mpq.isFinite else { return 500_000 }
            return min(0xFF_FFFF, max(1, Int(mpq.rounded())))
        }

        // 事件流起点二分（旧版 where 全扫跳过切点前事件）
        var eventIndex = 0
        var hi = events.count
        while eventIndex < hi {
            let mid = (eventIndex + hi) / 2
            if events[mid].tick < startTick { eventIndex = mid + 1 }
            else { hi = mid }
        }

        var track: [UInt8] = []
        track.reserveCapacity(
            1024 + (events.count - eventIndex) * 4)
        var lastTick: Int64 = 0
        func emit(_ tick: Int64, _ bytes: [UInt8]) {
            Self.appendVLQ(max(0, tick - lastTick), to: &track)
            track.append(contentsOf: bytes)
            lastTick = max(lastTick, tick)
        }
        // 热路径直写（事件流逐个建 [UInt8] 数组，
        // 黑 MIDI 两百万事件即两百万次小分配，
        // SF2 每次 seek/重建都付一遍）
        func emit3(_ tick: Int64, _ b0: UInt8, _ b1: UInt8,
                   _ b2: UInt8) {
            Self.appendVLQ(max(0, tick - lastTick), to: &track)
            track.append(b0)
            track.append(b1)
            track.append(b2)
            lastTick = max(lastTick, tick)
        }
        func emit2(_ tick: Int64, _ b0: UInt8, _ b1: UInt8) {
            Self.appendVLQ(max(0, tick - lastTick), to: &track)
            track.append(b0)
            track.append(b1)
            lastTick = max(lastTick, tick)
        }

        // 头部 tick0：标题 meta（仅整曲渲染时写，
        // 编辑器导出标题真落盘；中途 seek 重建不写）
        // + 当前 tempo + 拍号 + chase + 长音 on
        if startTick == 0, let title,
           !title.trimmingCharacters(
               in: .whitespacesAndNewlines).isEmpty {
            var titleBytes: [UInt8] = []
            for scalar in title.unicodeScalars {
                let chunk = Array(String(scalar).utf8)
                if titleBytes.count + chunk.count > 255 { break }
                titleBytes.append(contentsOf: chunk)
            }
            var meta: [UInt8] = [0xFF, 0x03]
            Self.appendVLQ(Int64(titleBytes.count), to: &meta)
            meta.append(contentsOf: titleBytes)
            emit(0, meta)
        }
        let currentSeg = segment(forTick: startTick)
        emit(0, Self.metaTempo(effectiveMPQ(currentSeg)))
        let denPow = UInt8(max(0, Int(log2(Double(
            max(1, timeSignatureDenominator))))))
        emit(0, [0xFF, 0x58, 0x04,
                 UInt8(clamping: timeSignatureNumerator),
                 denPow, 24, 8])

        for info in channels {
            let ch = info.channel
            if options.mutedChannels.contains(ch) { continue }
            let byte = UInt8(ch)
            let cc = chase.controllers[ch] ?? [:]
            emit(0, [0xB0 | byte, 121, 0])
            // bank 选择归一到 0（GM）：原曲 CC0/CC32
            // 是 GS/XG variation bank，SF2 里未必有
            // 该 bank 的预设，AUSampler 选不到预设
            // 整通道无声（进度照走）；安卓 TSF
            // setPreset 恒 bank0/鼓128 从不静音，
            // 试听也不发 bank 故试听响、播放不响。
            // 代价是 variation 音色落回 GM 同 program，
            // 保出声优先。事件流 CC0/CC32 同步归一
            // （见下方事件合并处）。
            if options.normalizeBankSelect {
                emit(0, [0xB0 | byte, 0, 0])
                emit(0, [0xB0 | byte, 32, 0])
            } else {
                if let msb = cc[0] {
                    emit(0, [0xB0 | byte, 0,
                             UInt8(clamping: msb)])
                }
                if let lsb = cc[32] {
                    emit(0, [0xB0 | byte, 32,
                             UInt8(clamping: lsb)])
                }
            }
            emit(0, [0xC0 | byte,
                     UInt8(clamping: chase.programs[ch]
                           ?? info.program)])
            // 用户通道音量是乘子不是覆盖值：与
            // 音符盒（CC7×CC11×用户×主音量）及
            // 安卓 scaledVolumeValue 同口径。旧版
            // SF2 用用户值直接覆盖 CC7，原曲 CC7
            // 低的通道一碰滑杆就跳到近满音量、
            // 且后续 CC7 自动化被吞，双模式响度
            // 完全对不上。
            let userVolume = Double(
                min(1, max(0, options.channelVolumes[ch] ?? 1)))
            let volume = cc[7] ?? 100
            // 四舍五入同安卓 scaledVolumeValue
            // roundToInt（旧版 Int 截断）；原 CC7>0
            // 时下限 1：主音量下限×动态增益叠乘
            // 可把小 CC7 截成 0 整通道无声。
            let scaledRaw: Double = Double(volume) * userVolume
                * Double(min(1, max(0, options.masterVolume)))
            let scaledVolume = volume > 0
                ? max(1, Int(scaledRaw.rounded()))
                : 0
            emit(0, [0xB0 | byte, 7,
                     UInt8(clamping: scaledVolume)])
            emit(0, [0xB0 | byte, 11,
                     UInt8(clamping: cc[11] ?? 127)])
            let pan: Int = options.channelPans[ch].map {
                Int((min(1, max(-1, $0)) + 1) / 2 * 127)
            } ?? cc[10] ?? 64
            emit(0, [0xB0 | byte, 10, UInt8(clamping: pan)])
            emit(0, [0xB0 | byte, 64,
                     UInt8(clamping: cc[64] ?? 0)])
            for controller in [1, 2, 5, 65, 66, 67, 71, 74, 91, 93] {
                if let value = cc[controller] {
                    emit(0, [0xB0 | byte, UInt8(controller),
                             UInt8(clamping: value)])
                }
            }
            // RPN 弯音范围
            let range = chase.bendRanges[ch] ?? 2
            emit(0, [0xB0 | byte, 101, 0])
            emit(0, [0xB0 | byte, 100, 0])
            emit(0, [0xB0 | byte, 6,
                     UInt8(clamping: Int(range))])
            emit(0, [0xB0 | byte, 38,
                     UInt8(clamping: Int(
                        (range - Double(Int(range))) * 100))])
            emit(0, [0xB0 | byte, 101, 127])
            emit(0, [0xB0 | byte, 100, 127])
            if let bend = chase.pitchBends[ch] {
                emit(0, [0xE0 | byte,
                         UInt8(clamping: bend & 0x7F),
                         UInt8(clamping: (bend >> 7) & 0x7F)])
            }
            if let after = chase.channelAftertouch[ch] {
                emit(0, [0xD0 | byte, UInt8(clamping: after)])
            }
        }

        // 跨切点长音：on 在头部 tick0，off 收集后参与合并
        var heldOffs: [(tick: Int64, bytes: [UInt8])] = []
        if startTick > 0 {
            // 跨切点长音封顶 64 + 同通道同音高去重
            // （留力度最大）：黑 MIDI 切点处可有数千
            // 活跃音，全量 tick0 注入 AUSampler 只会
            // 互相抢声部+拖慢 prepare；被裁音的原
            // noteOff 仍在事件流中，无副作用。
            var heldByKey: [Int: CoreNote] = [:]
            for note in activeNotes(
                atSeconds: max(0, options.startSeconds))
            where !options.mutedChannels.contains(note.channel) {
                let key = note.channel * 128 + note.pitch
                if let existing = heldByKey[key],
                   existing.velocity >= note.velocity {
                    continue
                }
                heldByKey[key] = note
            }
            let held = heldByKey.values
                .sorted { $0.velocity > $1.velocity }
                .prefix(64)
            for note in held {
                let pitch = Self.transposed(note.pitch,
                                            channel: note.channel,
                                            by: options.transpose)
                let byte = UInt8(note.channel)
                emit(0, [0x90 | byte, UInt8(clamping: pitch),
                         UInt8(clamping: note.velocity)])
                heldOffs.append((max(1, note.endTick - startTick),
                                 [0x80 | byte,
                                  UInt8(clamping: pitch), 64]))
            }
            heldOffs.sort { $0.tick < $1.tick }
        }

        // 三路合并：未来 tempo 段 / 长音 off / 事件流。
        // 被静音/覆盖跳过的事件不推进 lastTick（与旧版
        // 不入 body 等价，delta 由下一条实际事件承担）。
        var tempoIndex = tempoSegments.firstIndex {
            $0.tick > startTick
        } ?? tempoSegments.count
        var offIndex = 0
        var emittedSinceCheck = 0
        while true {
            // 取消探针：过期准备尽早中止，串行队列
            // 不被整曲渲染堵死（见 shouldContinue）
            emittedSinceCheck += 1
            if emittedSinceCheck >= 8192 {
                emittedSinceCheck = 0
                if let shouldContinue = options.shouldContinue,
                   !shouldContinue() {
                    return Data()
                }
            }
            let tempoTick = tempoIndex < tempoSegments.count
                ? tempoSegments[tempoIndex].tick - startTick
                : Int64.max
            let offTick = offIndex < heldOffs.count
                ? heldOffs[offIndex].tick : Int64.max
            let nextEventTick = eventIndex < events.count
                ? events[eventIndex].tick - startTick : Int64.max
            if tempoTick == .max, offTick == .max,
               nextEventTick == .max { break }
            if tempoTick <= offTick, tempoTick <= nextEventTick {
                emit(tempoTick, Self.metaTempo(effectiveMPQ(
                    tempoSegments[tempoIndex])))
                tempoIndex += 1
                continue
            }
            if offTick <= nextEventTick {
                emit(offTick, heldOffs[offIndex].bytes)
                offIndex += 1
                continue
            }
            let event = events[eventIndex]
            eventIndex += 1
            if options.mutedChannels.contains(event.channel) {
                continue
            }
            var d1 = event.data1
            // 切点后 CC10 已被覆盖值接管跳过原事件；
            // CC7 按用户乘子×主音量缩放后仍跟随
            // 原曲线（同音符盒/安卓），不吞自动化
            if event.kind == 0xB0 {
                // bank 选择归一 0（理由见头部 chase 处）
                if options.normalizeBankSelect,
                   d1 == 0 || d1 == 32 {
                    emit3(nextEventTick, event.status, d1, 0)
                    continue
                }
                if d1 == 7, options.channelVolumes[event.channel] != nil
                    || options.masterVolume != 1 {
                    let userVolume = Double(min(1, max(0,
                        options.channelVolumes[event.channel] ?? 1)))
                    let scaledRaw = Double(event.data2)
                        * userVolume
                        * Double(min(1, max(0, options.masterVolume)))
                    let scaled = event.data2 > 0
                        ? max(1, Int(scaledRaw.rounded())) : 0
                    emit3(nextEventTick, event.status, d1,
                          UInt8(clamping: scaled))
                    continue
                }
                if d1 == 10,
                   options.channelPans[event.channel] != nil {
                    continue
                }
            }
            if event.kind == 0x90 || event.kind == 0x80
                || event.kind == 0xA0 {
                d1 = UInt8(clamping: Self.transposed(
                    Int(d1), channel: event.channel,
                    by: options.transpose))
            }
            if event.kind == 0xC0 || event.kind == 0xD0 {
                emit2(nextEventTick, event.status, d1)
            } else {
                emit3(nextEventTick, event.status, d1,
                      event.data2)
            }
        }
        track.append(contentsOf: [0x00, 0xFF, 0x2F, 0x00])

        var out = Data()
        out.reserveCapacity(track.count + 22)
        out.append(contentsOf: Array("MThd".utf8))
        out.append(contentsOf: [0, 0, 0, 6, 0, 0, 0, 1,
                                UInt8((ppq >> 8) & 0xFF),
                                UInt8(ppq & 0xFF)])
        out.append(contentsOf: Array("MTrk".utf8))
        let length = track.count
        out.append(contentsOf: [
            UInt8((length >> 24) & 0xFF), UInt8((length >> 16) & 0xFF),
            UInt8((length >> 8) & 0xFF), UInt8(length & 0xFF)])
        out.append(contentsOf: track)
        return out
    }

    private static func transposed(_ pitch: Int, channel: Int,
                                   by semitones: Int) -> Int {
        if channel == 9 { return pitch }
        return min(127, max(0, pitch + semitones))
    }

    private static func metaTempo(_ mpq: Int) -> [UInt8] {
        let value = min(0xFF_FFFF, max(1, mpq))
        return [0xFF, 0x51, 0x03,
                UInt8((value >> 16) & 0xFF),
                UInt8((value >> 8) & 0xFF),
                UInt8(value & 0xFF)]
    }

    /// VLQ 直写目标数组（旧版逐事件建数组+reversed 分配）。
    private static func appendVLQ(_ value: Int64,
                                  to track: inout [UInt8]) {
        let remaining = max(0, value)
        // 先数所需字节，再从高位组逐个写出
        var groups = 1
        var probe = remaining >> 7
        while probe > 0 { groups += 1; probe >>= 7 }
        var shift = (groups - 1) * 7
        while shift > 0 {
            track.append(
                UInt8((remaining >> shift) & 0x7F) | 0x80)
            shift -= 7
        }
        track.append(UInt8(remaining & 0x7F))
    }
}

// MARK: - 可见窗绘制预算（像素列聚合）

/// 单个绘制单元：同行同像素列内多音合并后的跨度。
/// row 语义由调用方定（音高/通道行/谱面级数等），
/// velocity 取列内最大值（力度色阶不被弱音盖掉），
/// selected 任一命中即整列按选中态画（选中不消失）。
struct DrawCell {
    var minX: Double
    var maxX: Double
    var row: Int
    var velocity: Int
    var selected: Bool
    var count: Int
    /// 代表元素下标（乐谱聚合后取代表音符用；
    /// 合并时保留首个，不随后续合并更换）。
    var representative: Int = 0
}

/// 可见窗像素列聚合：绘制单元封顶，黑 MIDI 全曲
/// 同屏不再逐音 fill（10 万音符一帧数万次 Path
/// 填充是卷帘/lane/乐谱掉帧主因）。
/// - 输入未超预算：逐音原样返回，常规曲目零视觉差；
/// - 超预算：按 (row, 像素列) 合并，列数 =
///   预算/实际行数，单元数恒 ≤ 预算（行数本身
///   超预算时列数退 1，行数上限：音高 128、
///   通道 16、谱面级数 <160，均远低于预算）。
enum PixelColumnAggregation {
    /// 单画布一帧绘制单元总封顶（各画布按份额
    /// 分配：卷帘+力度、lane 片段+音符、乐谱、
    /// 编辑器卷帘各自合计不超此数）。
    static let maxPrimitivesPerFrame = 4000

    static func aggregate(
        _ items: [DrawCell], width: Double,
        budget: Int = maxPrimitivesPerFrame
    ) -> [DrawCell] {
        let cap = min(8192, max(1, budget))
        guard items.count > cap, width > 0 else { return items }
        var rows = Set<Int>()
        for item in items { rows.insert(item.row) }
        let columns = max(1, cap / max(1, rows.count))
        let columnWidth = width / Double(columns)
        var cells: [Int: DrawCell] = [:]
        cells.reserveCapacity(min(cap, items.count))
        for item in items {
            let rawColumn = Int(item.minX / columnWidth)
            let column = min(columns - 1, max(0, rawColumn))
            // row 可为负（谱面级数）：偏移后打包键，
            // columns ≤ cap ≤ 4000 < 8192 不串列
            let key = (item.row + 512) * 8192 + column
            if var cell = cells[key] {
                cell.minX = min(cell.minX, item.minX)
                cell.maxX = max(cell.maxX, item.maxX)
                cell.velocity = max(cell.velocity,
                                    item.velocity)
                cell.selected = cell.selected || item.selected
                cell.count += item.count
                cells[key] = cell
            } else {
                cells[key] = item
            }
        }
        // 定序输出：同帧绘制序稳定，不随字典序抖动
        return cells.values.sorted {
            ($0.row, $0.minX) < ($1.row, $1.minX)
        }
    }
}
