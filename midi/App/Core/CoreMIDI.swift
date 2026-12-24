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

    /// seek 到 seconds 时仍在响的长音（补触发用）。
    /// 只回看 maxNoteDuration 窗口，避免全曲扫。
    func activeNotes(atSeconds seconds: Double) -> [CoreNote] {
        let windowStart = max(0, seconds - maxNoteDuration)
        return notes(from: windowStart, to: seconds + 0.000_5)
            .filter { $0.start <= seconds && $0.end > seconds + 0.03 }
    }

    /// seconds 之前全部控制器/program/bend 的最终状态 + RPN 弯音范围。
    func chaseState(atSeconds seconds: Double) -> CoreChaseState {
        var state = CoreChaseState()
        // RPN 选择寄存器（每通道）：MSB=101, LSB=100；DataEntry 6/38
        var rpnMSB: [Int: Int] = [:]
        var rpnLSB: [Int: Int] = [:]
        var bendCoarse: [Int: Int] = [:]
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
                state.programs[ch] = Int(event.data1)
            case 0xE0:
                state.pitchBends[ch] =
                    Int(event.data1) | (Int(event.data2) << 7)
            case 0xD0:
                state.channelAftertouch[ch] = Int(event.data1)
            case 0xB0:
                let cc = Int(event.data1)
                let value = Int(event.data2)
                if cc == 121 {           // Reset All Controllers
                    state.controllers[ch] = [:]
                    state.pitchBends[ch] = 8192
                } else if cc == 120 || cc == 123 {
                    state.controllers[ch]?[64] = 0
                } else {
                    state.controllers[ch, default: [:]][cc] = value
                }
                switch cc {
                case 101: rpnMSB[ch] = value
                case 100: rpnLSB[ch] = value
                case 6 where rpnMSB[ch] == 0 && rpnLSB[ch] == 0:
                    bendCoarse[ch] = value
                    state.bendRanges[ch] = Double(value)
                        + Double(state.controllers[ch]?[38] ?? 0) / 100
                case 38 where rpnMSB[ch] == 0 && rpnLSB[ch] == 0:
                    state.bendRanges[ch] =
                        Double(bendCoarse[ch] ?? 2) + Double(value) / 100
                default: break
                }
            default: break
            }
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
            division = 480  // 小节换算等效 PPQ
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
        rawEvents.reserveCapacity(4096)
        var rawLyrics: [(tick: Int64, text: String)] = []
        // 未配对 note-on：key = channel<<7|pitch，FIFO 队列
        // （头指针防 O(n²)）。固定 2048 槽数组替代字典，
        // 逐 note 免哈希（密集曲解析热路径）。
        var openNotes = [[(tick: Int64, velocity: Int)]](
            repeating: [], count: 16 * 128)
        var openHeads = [Int](repeating: 0, count: 16 * 128)
        var openCount = 0
        var finished: [(startTick: Int64, endTick: Int64, pitch: Int,
                        channel: Int, velocity: Int)] = []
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
                    case 0x05, 0x01:
                        if rawLyrics.count < 100_000, len > 0 {
                            let slice = Array(bytes[payloadStart..<p])
                            if let text = Self.decodeText(slice),
                               !text.isEmpty {
                                rawLyrics.append((tick, text))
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
        if tracksRead > 1 {
            rawEvents.sort { $0.tick < $1.tick }
            rawLyrics.sort { $0.tick < $1.tick }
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
        let lyrics = rawLyrics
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
            controlEvents: controlEvents)
    }

    private static func decodeText(_ slice: [UInt8]) -> String? {
        let data = Data(slice)
        if let utf8 = String(data: data, encoding: .utf8) {
            let trimmed = utf8.trimmingCharacters(
                in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        // 老文件常见 GB18030/Shift-JIS，退 Latin1 至少不丢
        let latin = String(data: data, encoding: .isoLatin1)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (latin?.isEmpty ?? true) ? nil : latin
    }

    // MARK: SF2 播放用 SMF 重建

    struct CoreRenderOptions {
        var mutedChannels: Set<Int> = []
        var transpose: Int = 0            // 半音，鼓通道不移
        var channelVolumes: [Int: Float] = [:]  // 0...1 覆盖 CC7
        var channelPans: [Int: Float] = [:]     // -1...1 覆盖 CC10
        var masterVolume: Float = 1
        var startSeconds: Double = 0      // 从此切并 chase
        /// 调用方已算好的 chase（播放器 prepareSound 同一份），
        /// 传入免 render 内重复扫一遍。
        var precomputedChase: CoreChaseState? = nil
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
        let ppq = isSMPTE ? 480 : max(1, division)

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

        // 头部 tick0：当前 tempo + 拍号 + chase + 长音 on
        let currentSeg = segment(forTick: startTick)
        emit(0, Self.metaTempo(currentSeg.microsPerQuarter))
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
            if let msb = cc[0] {
                emit(0, [0xB0 | byte, 0, UInt8(clamping: msb)])
            }
            if let lsb = cc[32] {
                emit(0, [0xB0 | byte, 32, UInt8(clamping: lsb)])
            }
            emit(0, [0xC0 | byte,
                     UInt8(clamping: chase.programs[ch]
                           ?? info.program)])
            let volume = options.channelVolumes[ch].map {
                Int(min(1, max(0, $0)) * 127)
            } ?? cc[7] ?? 100
            let scaledVolume = Int(Double(volume)
                * Double(min(1, max(0, options.masterVolume))))
            emit(0, [0xB0 | byte, 7,
                     UInt8(clamping: scaledVolume)])
            emit(0, [0xB0 | byte, 11,
                     UInt8(clamping: cc[11] ?? 127)])
            let pan = options.channelPans[ch].map {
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
            for note in activeNotes(
                atSeconds: max(0, options.startSeconds)) {
                if options.mutedChannels.contains(note.channel) {
                    continue
                }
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
        while true {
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
                emit(tempoTick, Self.metaTempo(
                    tempoSegments[tempoIndex].microsPerQuarter))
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
            // 切点后 CC7/CC10 已被覆盖值接管，跳过原事件防打架
            if event.kind == 0xB0 {
                if d1 == 7, options.channelVolumes[event.channel] != nil
                    || options.masterVolume != 1 {
                    // 主音量缩放仍需跟随原 CC7 曲线
                    if options.channelVolumes[event.channel] != nil {
                        continue
                    }
                    let scaled = Int(Double(event.data2)
                        * Double(min(1, max(0, options.masterVolume))))
                    emit(nextEventTick,
                         [event.status, d1, UInt8(clamping: scaled)])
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
                emit(nextEventTick, [event.status, d1])
            } else {
                emit(nextEventTick,
                     [event.status, d1, event.data2])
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
