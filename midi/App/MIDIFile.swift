import Foundation

struct MIDINote: Identifiable {
    let id: Int
    let start: Double
    let end: Double
    let startTick: Int
    let endTick: Int
    let pitch: Int
    let channel: Int
    let velocity: Int
}

struct MIDIChannelInfo: Identifiable {
    let channel: Int
    let program: Int
    let noteCount: Int
    var id: Int { channel }
    var isDrums: Bool { channel == 9 }
    var instrumentName: String {
        isDrums ? "鼓组" : GMNames.name(forProgram: program)
    }
}

struct LyricEvent: Identifiable {
    let id: Int
    let time: Double
    let tick: Int
    let text: String
}

/// 通道控制器事件（音符盒调度用：CC7 音量 / CC10 声像 / CC11 表情）
struct ControlEvent {
    let time: Double
    let channel: Int
    let controller: Int
    let value: Int
}

struct ProgramEvent {
    let time: Double
    let channel: Int
    let program: Int
}

enum MIDIParseError: LocalizedError {
    case notMIDI
    case truncated
    case tooLarge
    var errorDescription: String? {
        switch self {
        case .notMIDI: return "这不是有效的 MIDI 文件"
        case .truncated: return "MIDI 文件不完整或已损坏"
        case .tooLarge: return "MIDI 文件过大或事件过多，已拒绝解析以防内存溢出"
        }
    }
}

/// 真实乐器模式重建播放数据时的渲染参数。
struct RenderOptions {
    var mutedChannels: Set<Int> = []
    var transpose: Int = 0                 // 半音，鼓通道不移
    var channelVolumes: [Int: Float] = [:] // 0...1，缺省 1
    var channelPans: [Int: Float] = [:]    // -1(左)...1(右)，缺省不覆盖原 CC10
    var masterVolume: Float = 1
    var startTick: Int = 0                 // 从此 tick 切片并 chase 状态
    /// 渲染取消探针（过期渲染轮次及时停，不再无界并发吃 CPU）
    var isCancelled: (@Sendable () -> Bool)? = nil
}

/// 解析 Standard MIDI File：音符、通道、速度图、拍号、调号、歌词，
/// 并能按静音/独奏、移调、通道音量、主音量、起始位置重建一份
/// 规范 MIDI 数据交给 AVMIDIPlayer 播放。
///
/// 重建时做状态 chase：切片点之前的 program、CC7/10/11/64/91/93、
/// bank select、弯音、速度、拍号全部以快照形式注入 tick 0，
/// 跨切片仍在发声的音符以剩余时长重新触发（旧播放器先停再换，
/// 不会与旧声部叠加）。这样 seek / AB 回跳 / 暂停恢复 / 切音色后
/// 不会丢乐器、不会残留上一段的踏板/表情/音量状态。
struct ParsedMIDI {
    let title: String?
    let duration: Double
    let notes: [MIDINote]
    let channels: [MIDIChannelInfo]
    let minPitch: Int
    let maxPitch: Int
    let lyrics: [LyricEvent]
    let timeSignatureNumerator: Int
    let timeSignatureDenominator: Int   // 4 = 四分音符为一拍
    let keySignatureSharps: Int         // 正=升号数，负=降号数
    let division: Int
    let maxNoteDuration: Double
    /// 最长音符 tick 跨度（renderData 跨切片长音窗口二分用）
    let maxNoteTickDuration: Int
    let controlEvents: [ControlEvent]   // CC7/CC10/CC11，按时间排序
    let programEvents: [ProgramEvent]

    private let format: Int
    private let tracks: [[RawEvent]]
    private let tempoSegments: [TempoSegment]

    struct TempoSegment {
        let tick: Int
        let secondsAtStart: Double
        let secondsPerTick: Double
        let microsPerQuarter: Int
    }

    private struct RawEvent {
        let tick: Int
        let bytes: [UInt8]
        let channel: Int?
    }

    /// 每小节 tick 数（按首个拍号；中途变拍号只影响显示近似）
    var ticksPerBar: Int {
        let ppq = division & 0x8000 != 0 ? 480 : max(1, division)
        return max(1, ppq * timeSignatureNumerator * 4 / max(1, timeSignatureDenominator))
    }

    var ticksPerBeat: Int {
        let ppq = division & 0x8000 != 0 ? 480 : max(1, division)
        return max(1, ppq * 4 / max(1, timeSignatureDenominator))
    }

    var timeSignatureText: String {
        "\(timeSignatureNumerator)/\(timeSignatureDenominator)"
    }

    /// 调号（大调名）：升降号数 → C/G/D…/F/Bb…
    var keySignatureText: String {
        let names = ["Cb", "Gb", "Db", "Ab", "Eb", "Bb", "F", "C",
                     "G", "D", "A", "E", "B", "F#", "C#"]
        let idx = min(names.count - 1, max(0, keySignatureSharps + 7))
        return names[idx]
    }

    /// 小节.拍.tick（tick 为拍内十六分位置 1...4，LCD 显示用）
    func barBeatTick(atSeconds seconds: Double) -> (bar: Int, beat: Int, tick: Int) {
        let tick = max(0, tick(atSeconds: seconds))
        let bar = tick / ticksPerBar + 1
        let inBar = tick % ticksPerBar
        let beat = inBar / ticksPerBeat + 1
        let sixteenth = max(1, ticksPerBeat / 4)
        let sub = (inBar % ticksPerBeat) / sixteenth + 1
        return (bar, min(beat, timeSignatureNumerator), min(sub, 4))
    }

    /// tempo 段二分查找（旧版每音符/每次查询线性扫全段）。
    private func segment(forTick tick: Int) -> TempoSegment {
        var lo = 0, hi = tempoSegments.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if tempoSegments[mid].tick <= tick { lo = mid + 1 } else { hi = mid }
        }
        return tempoSegments[max(0, lo - 1)]
    }

    func seconds(atTick tick: Int) -> Double {
        let seg = segment(forTick: tick)
        let value = seg.secondsAtStart
            + Double(tick - seg.tick) * seg.secondsPerTick
        return value.isFinite ? min(value, 86_400) : 86_400
    }

    func tick(atSeconds seconds: Double) -> Int {
        guard seconds.isFinite, seconds > 0 else { return 0 }
        var lo = 0, hi = tempoSegments.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if tempoSegments[mid].secondsAtStart <= seconds {
                lo = mid + 1
            } else { hi = mid }
        }
        let seg = tempoSegments[max(0, lo - 1)]
        guard seg.secondsPerTick > 0, seg.secondsPerTick.isFinite
        else { return seg.tick }
        let delta = ((seconds - seg.secondsAtStart)
            / seg.secondsPerTick).rounded()
        guard delta.isFinite else { return seg.tick }
        return seg.tick + Int(min(max(delta, 0), 1e9))
    }

    func bpm(atSeconds seconds: Double) -> Double {
        let seg = segment(forTick: tick(atSeconds: seconds))
        guard seg.microsPerQuarter > 0 else { return 120 }
        return 60_000_000.0 / Double(seg.microsPerQuarter)
    }

    /// 小节.拍（均从 1 起），拍为带小数的拍内位置向下取整显示用
    func barBeat(atSeconds seconds: Double) -> (bar: Int, beat: Int) {
        let tick = max(0, tick(atSeconds: seconds))
        let bar = tick / ticksPerBar + 1
        let beat = (tick % ticksPerBar) / ticksPerBeat + 1
        return (bar, min(beat, timeSignatureNumerator))
    }

    func notes(channel: Int) -> [MIDINote] {
        notes.filter { $0.channel == channel }
    }

    /// 时间窗内的音符（notes 按 start 排序，二分定位，只扫窗口）
    func notes(from start: Double, to end: Double) -> ArraySlice<MIDINote> {
        var lo = 0
        var hi = notes.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if notes[mid].start < start - maxNoteDuration { lo = mid + 1 } else { hi = mid }
        }
        var endIdx = lo
        while endIdx < notes.count, notes[endIdx].start <= end { endIdx += 1 }
        return notes[lo..<endIdx]
    }

    func activeNotes(at time: Double) -> [MIDINote] {
        notes(from: time, to: time).filter { $0.start <= time && time < $0.end }
    }

    /// 某通道在某时刻的电平 0...1（活跃音符力度峰值）
    func level(channel: Int, at time: Double) -> Double {
        var peak = 0
        for note in notes(from: time, to: time)
        where note.channel == channel && note.start <= time && time < note.end {
            peak = max(peak, note.velocity)
        }
        return Double(peak) / 127.0
    }

    func lyric(at time: Double) -> (current: String?, next: String?) {
        guard !lyrics.isEmpty else { return (nil, nil) }
        var lo = 0, hi = lyrics.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if lyrics[mid].time <= time { lo = mid + 1 } else { hi = mid }
        }
        return (lo > 0 ? lyrics[lo - 1].text : nil,
                lo < lyrics.count ? lyrics[lo].text : nil)
    }

    /// 解析资源预算：超限明确报错，不让畸形/超大文件 OOM 假死。
    static let maxFileBytes = 64 * 1024 * 1024
    static let maxEvents = 2_000_000
    static let maxNotes = 1_000_000
    static let maxLyrics = 100_000

    static func parse(_ data: Data) throws -> ParsedMIDI {
        guard data.count <= maxFileBytes else {
            throw MIDIParseError.tooLarge
        }
        let b = [UInt8](data)
        guard b.count >= 14, Array(b[0..<4]) == Array("MThd".utf8) else {
            throw MIDIParseError.notMIDI
        }
        func u16(_ i: Int) -> Int { (Int(b[i]) << 8) | Int(b[i + 1]) }
        func u32(_ i: Int) -> Int {
            (Int(b[i]) << 24) | (Int(b[i + 1]) << 16) | (Int(b[i + 2]) << 8) | Int(b[i + 3])
        }
        let headerLen = u32(4)
        guard headerLen >= 6, headerLen <= b.count - 8
        else { throw MIDIParseError.truncated }
        let format = u16(8)
        // format 2 为多首独立序列，不能当并行轨播，明确拒绝
        guard format <= 1 else { throw MIDIParseError.notMIDI }
        let trackCount = u16(10)
        guard trackCount <= 1024 else { throw MIDIParseError.tooLarge }
        let division = u16(12)
        guard division != 0 else { throw MIDIParseError.truncated }

        var pos = 8 + headerLen
        var tracks: [[RawEvent]] = []
        var tempoEvents: [(tick: Int, microsPerQuarter: Int)] = []
        var title: String?
        var programByChannel: [Int: Int] = [:]
        var noteCountByChannel: [Int: Int] = [:]
        var active: [Int: [(tick: Int, velocity: Int)]] = [:]
        var activeHead: [Int: Int] = [:] // 队列头下标，免 removeFirst O(n²)
        var totalEvents = 0
        var activeCount = 0
        var rawNotes: [(startTick: Int, endTick: Int, pitch: Int, channel: Int, velocity: Int)] = []
        var rawLyrics: [(tick: Int, text: String)] = []
        var rawControls: [(tick: Int, channel: Int, controller: Int, value: Int)] = []
        var rawPrograms: [(tick: Int, channel: Int, program: Int)] = []
        var timeSig = (num: 4, den: 4)
        var timeSigSeen = false
        var keySharps = 0
        var maxTick = 0

        for _ in 0..<trackCount {
            guard pos + 8 <= b.count else { break }
            let chunkID = Array(b[pos..<(pos + 4)])
            let chunkLen = u32(pos + 4)
            pos += 8
            guard chunkLen <= b.count - pos else { throw MIDIParseError.truncated }
            let trackEnd = pos + chunkLen
            if chunkID != Array("MTrk".utf8) {
                pos = trackEnd
                continue
            }
            var events: [RawEvent] = []
            events.reserveCapacity(min(chunkLen / 3 + 16, 262_144))
            var tick = 0
            var runningStatus: UInt8 = 0
            var p = pos
            func readVLQ() -> Int? {
                var value = 0
                for _ in 0..<4 {
                    guard p < trackEnd else { return nil }
                    let byte = b[p]; p += 1
                    value = (value << 7) | Int(byte & 0x7F)
                    if byte & 0x80 == 0 { return value }
                }
                return nil // 超 4 字节为畸形，不再失步硬解
            }
            while p < trackEnd {
                totalEvents += 1
                guard totalEvents <= maxEvents else {
                    throw MIDIParseError.tooLarge
                }
                guard let delta = readVLQ() else { break }
                guard tick <= Int.max - delta else { break }
                tick += delta
                guard p < trackEnd else { break }
                var status = b[p]
                if status & 0x80 == 0 {
                    guard runningStatus != 0 else { break }
                    status = runningStatus
                } else {
                    p += 1
                    if status < 0xF0 { runningStatus = status }
                }
                if status == 0xFF {
                    runningStatus = 0 // meta 清除 running status（规范）
                    guard p < trackEnd else { break }
                    let type = b[p]; p += 1
                    guard let len = readVLQ(), len <= trackEnd - p else { break }
                    let payload = Array(b[p..<(p + len)])
                    events.append(RawEvent(tick: tick,
                                           bytes: [0xFF, type] + Self.vlq(len) + payload,
                                           channel: nil))
                    switch type {
                    case 0x51 where len == 3:
                        let mpq = (Int(payload[0]) << 16) | (Int(payload[1]) << 8) | Int(payload[2])
                        if mpq > 0 { tempoEvents.append((tick, mpq)) }
                    case 0x58 where len >= 2 && !timeSigSeen:
                        timeSigSeen = true
                        timeSig = (max(1, Int(payload[0])),
                                   1 << min(5, Int(payload[1])))
                    case 0x59 where len >= 1:
                        keySharps = Int(Int8(bitPattern: payload[0]))
                    case 0x03 where title == nil:
                        if let s = decodeText(payload), !s.isEmpty { title = s }
                    case 0x05, 0x01:
                        // 歌词 meta 优先；文本事件也收集（无歌词时作歌词显示）
                        if rawLyrics.count < maxLyrics, len <= 65_536,
                           let s = decodeText(payload), !s.isEmpty {
                            rawLyrics.append((tick, s))
                        }
                    default:
                        break
                    }
                    p += len
                } else if status == 0xF0 || status == 0xF7 {
                    runningStatus = 0 // SysEx 清除 running status
                    guard let len = readVLQ(), len <= trackEnd - p else { break }
                    let payload = Array(b[p..<(p + len)])
                    events.append(RawEvent(tick: tick,
                                           bytes: [status] + Self.vlq(len) + payload,
                                           channel: nil))
                    p += len
                } else if status >= 0x80, status < 0xF0 {
                    let kind = status & 0xF0
                    let channel = Int(status & 0x0F)
                    let dataLen = (kind == 0xC0 || kind == 0xD0) ? 1 : 2
                    guard p + dataLen <= trackEnd else { break }
                    let d1 = b[p]
                    let d2: UInt8 = dataLen == 2 ? b[p + 1] : 0
                    // 数据字节必须 <0x80，否则 pitch 255 等畸形值
                    // 会让双模式/双端行为分裂；整轨按损坏截断
                    guard d1 < 0x80, dataLen == 1 || d2 < 0x80
                    else { break }
                    events.append(RawEvent(tick: tick,
                                           bytes: dataLen == 2 ? [status, d1, d2] : [status, d1],
                                           channel: channel))
                    p += dataLen
                    switch kind {
                    case 0x90 where d2 > 0:
                        guard rawNotes.count + activeCount < maxNotes
                        else {
                            throw MIDIParseError.tooLarge
                        }
                        active[(channel << 8) | Int(d1), default: []].append((tick, Int(d2)))
                        activeCount += 1
                        noteCountByChannel[channel, default: 0] += 1
                    case 0x80, 0x90:
                        let key = (channel << 8) | Int(d1)
                        if let queue = active[key] {
                            let head = activeHead[key] ?? 0
                            if head < queue.count {
                                let start = queue[head]
                                activeCount -= 1
                                if head + 1 >= queue.count {
                                    active.removeValue(forKey: key)
                                    activeHead.removeValue(forKey: key)
                                } else {
                                    activeHead[key] = head + 1
                                }
                                rawNotes.append((start.tick, max(tick, start.tick + 1),
                                                 Int(d1), channel, start.velocity))
                            }
                        }
                    case 0xC0:
                        if programByChannel[channel] == nil {
                            programByChannel[channel] = Int(d1)
                        }
                        rawPrograms.append((tick, channel, Int(d1)))
                    case 0xB0 where d1 == 7 || d1 == 10 || d1 == 11:
                        rawControls.append((tick, channel, Int(d1), Int(d2)))
                    default:
                        break
                    }
                } else {
                    break
                }
                maxTick = max(maxTick, tick)
            }
            tracks.append(events)
            pos = trackEnd
        }
        guard !tracks.isEmpty else { throw MIDIParseError.notMIDI }

        for (key, queue) in active {
            for start in queue.dropFirst(activeHead[key] ?? 0) {
                rawNotes.append((start.tick, max(maxTick, start.tick + 1),
                                 key & 0xFF, key >> 8, start.velocity))
            }
        }

        let segments = Self.makeTempoSegments(division: division, tempos: tempoEvents)
        func tickToSeconds(_ tick: Int) -> Double {
            var lo = 0, hi = segments.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if segments[mid].tick <= tick { lo = mid + 1 } else { hi = mid }
            }
            let seg = segments[max(0, lo - 1)]
            let value = seg.secondsAtStart
                + Double(tick - seg.tick) * seg.secondsPerTick
            return value.isFinite ? min(value, 86_400) : 86_400
        }
        let notes = rawNotes
            .sorted { $0.startTick < $1.startTick }
            .enumerated()
            .map { idx, n in
                let startSec = tickToSeconds(n.startTick)
                return MIDINote(id: idx,
                         start: startSec,
                         end: max(tickToSeconds(n.endTick), startSec + 0.05),
                         startTick: n.startTick, endTick: n.endTick,
                         pitch: n.pitch, channel: n.channel, velocity: n.velocity)
            }
        let channels = noteCountByChannel.keys.sorted().map {
            MIDIChannelInfo(channel: $0,
                            program: programByChannel[$0] ?? 0,
                            noteCount: noteCountByChannel[$0] ?? 0)
        }
        let pitches = notes.map(\.pitch)
        let lyrics = rawLyrics
            .sorted { $0.tick < $1.tick }
            .enumerated()
            .map { LyricEvent(id: $0.offset, time: tickToSeconds($0.element.tick),
                              tick: $0.element.tick, text: $0.element.text) }
        // 时长以最后音符结束为准封顶：许多 MIDI 尾部有长空白/
        // 控制器事件，按 maxTick 算会出现「进度走完没声音的尾巴」
        // 且播放头与实际发声对不上。无音符时用 maxTick。
        let lastNoteEnd = notes.map(\.end).max() ?? 0
        let rawDuration = tickToSeconds(maxTick)
        let cappedDuration = lastNoteEnd > 0
            ? min(rawDuration, lastNoteEnd + 0.5) : rawDuration
        return ParsedMIDI(
            title: title,
            duration: cappedDuration,
            notes: notes,
            channels: channels,
            minPitch: max(0, (pitches.min() ?? 60) - 2),
            maxPitch: min(127, (pitches.max() ?? 72) + 2),
            lyrics: lyrics,
            timeSignatureNumerator: timeSig.num,
            timeSignatureDenominator: timeSig.den,
            keySignatureSharps: keySharps,
            division: division,
            maxNoteDuration: notes.map { $0.end - $0.start }.max() ?? 1,
            maxNoteTickDuration: notes.map { $0.endTick - $0.startTick }.max() ?? 0,
            controlEvents: rawControls.sorted { $0.tick < $1.tick }.map {
                ControlEvent(time: tickToSeconds($0.tick), channel: $0.channel,
                             controller: $0.controller, value: $0.value)
            },
            programEvents: rawPrograms.sorted { $0.tick < $1.tick }.map {
                ProgramEvent(time: tickToSeconds($0.tick), channel: $0.channel,
                             program: $0.program)
            },
            format: format,
            tracks: tracks,
            tempoSegments: segments
        )
    }

    /// 文本解码：UTF-8 优先，失败退 GB18030（中文 MIDI 常见）
    private static func decodeText(_ payload: [UInt8]) -> String? {
        let data = Data(payload)
        var text = String(data: data, encoding: .utf8)
        #if !os(Linux)
        if text == nil {
            let gb = CFStringConvertEncodingToNSStringEncoding(
                CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue))
            text = String(data: data, encoding: String.Encoding(rawValue: gb))
        }
        #endif
        return text?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - 重建播放数据（真实乐器模式）

    func renderData(_ options: RenderOptions) -> Data {
        let startTick = max(0, options.startTick)
        let muted = options.mutedChannels

        // ---- chase 状态：切片点之前的最后状态 ----
        var program: [Int: Int] = [:]
        var controllers: [Int: [Int: Int]] = [:] // channel -> cc -> value
        var pitchBend: [Int: (Int, Int)] = [:]
        var channelAftertouch: [Int: Int] = [:]
        var polyAftertouch: [Int: [Int: Int]] = [:]
        let tempoMPQ = segment(forTick: startTick).microsPerQuarter
        if startTick > 0 {
            for events in tracks {
                for event in events where event.tick < startTick {
                    guard let ch = event.channel, event.bytes.count >= 2 else { continue }
                    let kind = event.bytes[0] & 0xF0
                    switch kind {
                    case 0xC0:
                        program[ch] = Int(event.bytes[1])
                    case 0xB0 where event.bytes.count >= 3:
                        controllers[ch, default: [:]][Int(event.bytes[1])] = Int(event.bytes[2])
                    case 0xE0 where event.bytes.count >= 3:
                        pitchBend[ch] = (Int(event.bytes[1]), Int(event.bytes[2]))
                    case 0xD0:
                        channelAftertouch[ch] = Int(event.bytes[1])
                    case 0xA0 where event.bytes.count >= 3:
                        polyAftertouch[ch, default: [:]][Int(event.bytes[1])]
                            = Int(event.bytes[2])
                    default:
                        break
                    }
                }
            }
        }

        func scaledVolume(channel: Int, original: Int) -> UInt8 {
            let rawGain = (options.channelVolumes[channel] ?? 1)
                * options.masterVolume
            let gain = rawGain.isFinite ? min(max(rawGain, 0), 4) : 1
            return UInt8(clamping: Int(
                (Double(original) * Double(gain)).rounded()))
        }
        func panValue(channel: Int, original: Int) -> UInt8 {
            guard let pan = options.channelPans[channel],
                  pan.isFinite else {
                return UInt8(clamping: original)
            }
            let clamped = min(max(Double(pan), -1), 1)
            return UInt8(clamping: Int(((clamped + 1) / 2 * 127).rounded()))
        }
        func shiftedPitch(channel: Int, pitch: Int) -> Int? {
            if channel == 9 { return pitch }
            let shifted = pitch + options.transpose
            return (0...127).contains(shifted) ? shifted : nil
        }

        // ---- 组装每轨事件（tick 相对切片点）----
        var outTracks: [[(tick: Int, bytes: [UInt8])]] = []
        for (trackIndex, events) in tracks.enumerated() {
            if options.isCancelled?() == true { return Data() }
            var body: [(tick: Int, bytes: [UInt8])] = []
            if trackIndex == 0 {
                // 指挥信息 + 通道状态快照注入第一轨 tick 0
                body.append((0, [0xFF, 0x51, 0x03,
                                 UInt8((tempoMPQ >> 16) & 0xFF),
                                 UInt8((tempoMPQ >> 8) & 0xFF),
                                 UInt8(tempoMPQ & 0xFF)]))
                let denPow = UInt8(max(0, Int(log2(Double(max(1, timeSignatureDenominator))))))
                body.append((0, [0xFF, 0x58, 0x04,
                                 UInt8(clamping: timeSignatureNumerator), denPow, 24, 8]))
                for channel in 0...15 where !muted.contains(channel) {
                    let info = channels.first { $0.channel == channel }
                        ?? MIDIChannelInfo(channel: channel, program: 0,
                                           noteCount: 0)
                    let ch = UInt8(info.channel & 0x0F)
                    let cc = controllers[info.channel] ?? [:]
                    // 先复位控制器，再逐项写回快照，避免上一段残留
                    body.append((0, [0xB0 | ch, 121, 0]))
                    if let bankMSB = cc[0] { body.append((0, [0xB0 | ch, 0, UInt8(clamping: bankMSB)])) }
                    if let bankLSB = cc[32] { body.append((0, [0xB0 | ch, 32, UInt8(clamping: bankLSB)])) }
                    body.append((0, [0xC0 | ch,
                                     UInt8(clamping: program[info.channel] ?? info.program)]))
                    body.append((0, [0xB0 | ch, 7,
                                     scaledVolume(channel: info.channel, original: cc[7] ?? 100)]))
                    body.append((0, [0xB0 | ch, 11, UInt8(clamping: cc[11] ?? 127)]))
                    body.append((0, [0xB0 | ch, 10,
                                     panValue(channel: info.channel,
                                              original: cc[10] ?? 64)]))
                    body.append((0, [0xB0 | ch, 64, UInt8(clamping: cc[64] ?? 0)]))
                    if let reverb = cc[91] { body.append((0, [0xB0 | ch, 91, UInt8(clamping: reverb)])) }
                    if let chorus = cc[93] { body.append((0, [0xB0 | ch, 93, UInt8(clamping: chorus)])) }
                    if let bend = pitchBend[info.channel] {
                        body.append((0, [0xE0 | ch, UInt8(clamping: bend.0),
                                         UInt8(clamping: bend.1)]))
                    }
                    // 其余控制器快照（CC1 调制/CC2 呼吸/CC5 滑音时间/
                    // CC65 滑音开关/CC66/67 踏板/CC71-79 音色包络/
                    // CC84/85/87-90/92/94/95 等）：旧版只 chase 固定
                    // 几项，seek 后调制/踏板/音色细节全丢。排除已写
                    // 项、瞬时消息（120/121/123）与 RPN/NRPN 选择+
                    // 数据录入（6/38/96-101，乱序重放会改错参数）。
                    let handledCC: Set<Int> = [0, 6, 7, 10, 11, 32, 38,
                        64, 91, 93, 96, 97, 98, 99, 100, 101, 120, 121, 123]
                    for (ccNum, ccVal) in cc.sorted(by: { $0.key < $1.key })
                    where !handledCC.contains(ccNum) {
                        body.append((0, [0xB0 | ch, UInt8(clamping: ccNum),
                                         UInt8(clamping: ccVal)]))
                    }
                    if let after = channelAftertouch[info.channel] {
                        body.append((0, [0xD0 | ch, UInt8(clamping: after)]))
                    }
                    if let poly = polyAftertouch[info.channel] {
                        for (noteNum, after) in poly.sorted(by: { $0.key < $1.key })
                        where after > 0 {
                            if let pitch = shiftedPitch(channel: info.channel,
                                                        pitch: noteNum) {
                                body.append((0, [0xA0 | ch, UInt8(pitch),
                                                 UInt8(clamping: after)]))
                            }
                        }
                    }
                }
                // chase 跨切片长音：剩余时长重新触发（力度略降，避免突兀）
                if startTick > 0 {
                    // notes 按 start 排序：二分到跨切片窗口，
                    // 长曲 seek 不再全表扫描（旧版每轮 render O(n)）
                    let earliestTick = startTick - maxNoteTickDuration
                    var spanLo = 0
                    var spanHi = notes.count
                    while spanLo < spanHi {
                        let mid = (spanLo + spanHi) / 2
                        if notes[mid].startTick <= earliestTick {
                            spanLo = mid + 1
                        } else {
                            spanHi = mid
                        }
                    }
                    for index in spanLo..<notes.count {
                        let note = notes[index]
                        if note.startTick >= startTick { break }
                        guard note.endTick > startTick,
                              !muted.contains(note.channel) else { continue }
                        guard let pitch = shiftedPitch(channel: note.channel,
                                                       pitch: note.pitch) else { continue }
                        let ch = UInt8(note.channel & 0x0F)
                        body.append((0, [0x90 | ch, UInt8(pitch),
                                         UInt8(clamping: max(1, note.velocity * 4 / 5))]))
                        body.append((note.endTick - startTick,
                                     [0x80 | ch, UInt8(pitch), 0]))
                    }
                }
            }
            var eventCounter = 0
            for event in events where event.tick >= startTick {
                eventCounter += 1
                if eventCounter % 4096 == 0,
                   options.isCancelled?() == true { return Data() }
                if let ch = event.channel {
                    if muted.contains(ch) { continue }
                    var bytes = event.bytes
                    let kind = bytes[0] & 0xF0
                    if (kind == 0x80 || kind == 0x90), bytes.count >= 3 {
                        guard let pitch = shiftedPitch(channel: ch,
                                                       pitch: Int(bytes[1])) else { continue }
                        bytes[1] = UInt8(pitch)
                    } else if kind == 0xB0, bytes.count >= 3,
                              bytes[1] == 7 {
                        // 只缩放 CC7：CC11 是相对表情，再乘用户音量
                        // 会让总增益变平方（旧版双缩放，表情段明显
                        // 变小、细节被压扁）。快照 CC7 已缩放兜底。
                        bytes[2] = scaledVolume(channel: ch, original: Int(bytes[2]))
                    } else if kind == 0xB0, bytes.count >= 3, bytes[1] == 10 {
                        bytes[2] = panValue(channel: ch, original: Int(bytes[2]))
                    }
                    body.append((event.tick - startTick, bytes))
                } else {
                    // Meta：速度/拍号在切片后照常保留；切片点速度已注入，
                    // 同 tick 的原始速度事件保留也无妨（后写覆盖同值）
                    body.append((event.tick - startTick, event.bytes))
                }
            }
            outTracks.append(body)
        }

        var out: [UInt8] = []
        out += Array("MThd".utf8)
        out += Self.u32Bytes(6)
        out += Self.u16Bytes(outTracks.count > 1 ? 1 : format)
        out += Self.u16Bytes(outTracks.count)
        out += Self.u16Bytes(division)
        for body in outTracks {
            var bytes: [UInt8] = []
            var lastTick = 0
            var hasEnd = false
            // 同 tick 保持注入顺序（快照在前），stable sort
            let sorted = body.enumerated()
                .sorted { $0.element.tick != $1.element.tick
                    ? $0.element.tick < $1.element.tick
                    : $0.offset < $1.offset }
                .map(\.element)
            for event in sorted {
                bytes += Self.vlq(max(0, event.tick - lastTick))
                bytes += event.bytes
                lastTick = event.tick
                if event.bytes.count >= 2, event.bytes[0] == 0xFF, event.bytes[1] == 0x2F {
                    hasEnd = true
                }
            }
            if !hasEnd {
                bytes += Self.vlq(0) + [0xFF, 0x2F, 0x00]
            }
            out += Array("MTrk".utf8)
            out += Self.u32Bytes(bytes.count)
            out += bytes
        }
        return Data(out)
    }

    private static func makeTempoSegments(division: Int,
                                          tempos: [(tick: Int, microsPerQuarter: Int)])
        -> [TempoSegment] {
        if division & 0x8000 != 0 {
            let fps = Double(-Int(Int8(bitPattern: UInt8(division >> 8))))
            let tpf = Double(division & 0xFF)
            let rate = max(1, fps * tpf)
            return [TempoSegment(tick: 0, secondsAtStart: 0,
                                 secondsPerTick: 1.0 / rate, microsPerQuarter: 500_000)]
        }
        let ppq = Double(max(1, division))
        var byTick: [Int: Int] = [:]
        for tempo in tempos {
            byTick[tempo.tick] = min(max(tempo.microsPerQuarter, 10_000),
                                     10_000_000)
        }
        var sorted = byTick.sorted { $0.key < $1.key }
            .map { (tick: $0.key, microsPerQuarter: $0.value) }
        if sorted.first?.tick != 0 {
            sorted.insert((0, 500_000), at: 0)
        }
        var segments: [TempoSegment] = []
        var acc = 0.0
        for (i, tempo) in sorted.enumerated() {
            if i > 0 {
                let prev = sorted[i - 1]
                acc += Double(tempo.tick - prev.tick)
                    * (Double(prev.microsPerQuarter) / 1_000_000 / ppq)
            }
            segments.append(TempoSegment(
                tick: tempo.tick, secondsAtStart: acc,
                secondsPerTick: Double(tempo.microsPerQuarter) / 1_000_000 / ppq,
                microsPerQuarter: tempo.microsPerQuarter))
        }
        return segments
    }

    static func vlq(_ value: Int) -> [UInt8] {
        var v = min(max(0, value), 0x0FFF_FFFF)
        var reversed: [UInt8] = [UInt8(v & 0x7F)]
        v >>= 7
        while v > 0 {
            reversed.append(UInt8(v & 0x7F) | 0x80)
            v >>= 7
        }
        return reversed.reversed()
    }

    static func u16Bytes(_ v: Int) -> [UInt8] {
        [UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)]
    }

    static func u32Bytes(_ v: Int) -> [UInt8] {
        [UInt8((v >> 24) & 0xFF), UInt8((v >> 16) & 0xFF),
         UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)]
    }
}

enum GMNames {
    private static let names: [String] = [
        "大钢琴", "亮音钢琴", "电钢琴", "酒吧钢琴", "电钢琴 1", "电钢琴 2", "羽管键琴", "击弦古钢琴",
        "钢片琴", "钟琴", "八音盒", "颤音琴", "马林巴", "木琴", "管钟", "扬琴",
        "击杆风琴", "敲击风琴", "摇滚风琴", "教堂风琴", "簧风琴", "手风琴", "口琴", "探戈手风琴",
        "尼龙弦吉他", "钢弦吉他", "爵士吉他", "清音吉他", "闷音吉他", "过载吉他", "失真吉他", "吉他泛音",
        "原声贝斯", "指弹电贝斯", "拨片电贝斯", "无品贝斯", "击弦贝斯 1", "击弦贝斯 2", "合成贝斯 1", "合成贝斯 2",
        "小提琴", "中提琴", "大提琴", "低音提琴", "弦乐震音", "弦乐拨奏", "竖琴", "定音鼓",
        "弦乐合奏 1", "弦乐合奏 2", "合成弦乐 1", "合成弦乐 2", "人声合唱", "人声啊", "合成人声", "管弦乐重击",
        "小号", "长号", "大号", "弱音小号", "圆号", "铜管组", "合成铜管 1", "合成铜管 2",
        "高音萨克斯", "中音萨克斯", "次中音萨克斯", "上低音萨克斯", "双簧管", "英国管", "巴松管", "单簧管",
        "短笛", "长笛", "竖笛", "排箫", "吹瓶口", "尺八", "口哨", "陶笛",
        "方波主音", "锯齿波主音", "汽笛主音", "合成主音", "恰朗戈主音", "人声主音", "五度主音", "贝斯主音",
        "新世纪铺底", "温暖铺底", "复调铺底", "合唱铺底", "弓弦铺底", "金属铺底", "光环铺底", "扫频铺底",
        "雨声效果", "音轨效果", "水晶效果", "大气效果", "明亮效果", "鬼魅效果", "回声效果", "科幻效果",
        "西塔琴", "班卓琴", "三味线", "十三弦筝", "卡林巴", "风笛", "民间提琴", "唢呐",
        "叮当铃", "阿哥哥铃", "钢鼓", "木鱼", "太鼓", "旋律通通鼓", "合成鼓", "反转镲",
        "吉他品噪声", "呼吸噪声", "海浪声", "鸟鸣", "电话铃", "直升机", "掌声", "枪声",
    ]

    static func name(forProgram program: Int) -> String {
        guard program >= 0, program < names.count else { return "乐器 \(program + 1)" }
        return names[program]
    }
}
