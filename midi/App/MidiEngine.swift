import Foundation

/// 引擎错误（文案与安卓版一致，界面直接显示）。
struct EngineError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
    init(_ message: String) { self.message = message }
}

/// 音符盒音色。base = playsound 音调为 1.0 时的基准 MIDI 音高（实测查证）。
/// 与安卓 engine/MidiEngine.kt 的 Sound 枚举一一对应。
enum Sound: String, CaseIterable {
    case harp, bass, guitar, flute, bell, drums

    var id: String { rawValue }

    var base: Int {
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

    static func fromId(_ id: String) -> Sound { Sound(rawValue: id) ?? .harp }
}

/// 量化到游戏刻（20/s）后的单个音符事件。
struct NoteEvent {
    var gameTick: Int
    var channel: Int
    var midi: Int
    var velocity: Int
    var sound: Sound
    var volume: Double
    var pitch: Double
}

struct ChannelInfo {
    var channel: Int
    var program: Int
    var noteCount: Int
    var minMidi: Int
    var maxMidi: Int
    var defaultSound: Sound
    var isDrums: Bool
}

struct MidiSong {
    var fileName: String
    var format: Int
    var trackCount: Int
    var division: Int
    var notes: [NoteEvent]
    var channels: [ChannelInfo]
    var durationSec: Double
    var trackNames: [String]
}

/// SMF MIDI 解析：按通道/乐器配音色、量化到游戏刻。
/// 移植自安卓 MidiEngine.kt（其口径与已验证的 convert_midi.py 一致）：
/// - 音量 vol = round(0.35 + 0.65 * vel / 127, 2)
/// - gameTick = 5 + round(sec * 20)
/// - 第 10 通道（零基 9）为鼓轨
enum MidiEngine {

    private struct RawNote {
        var tick: Int64
        var channel: Int
        var midi: Int
        var velocity: Int
        var program: Int // note-on 时刻该通道的 program（中途换乐器按时生效）
    }

    // 26.4.6 安全上限（审计7-C P0-9/P1-1..5）
    private static let maxFileBytes = 64 * 1024 * 1024
    private static let maxNotes = 1_000_000
    private static let maxEvents = 8_000_000
    private static let maxTempos = 100_000
    private static let maxTracks = 4096
    private static let maxTrackNames = 10_000
    private static let maxTick: Int64 = 1 << 42
    private static let maxGameTick = 200_000_000

    // GM program 分组 -> 音符盒音色（与安卓 gmSound 一致）
    private static let gmSound: [(Int, Sound)] = [
        (8, .harp), (16, .bell), (24, .flute),
        (32, .guitar), (40, .bass), (48, .harp),
        (56, .flute), (64, .harp), (72, .flute),
        (80, .flute), (88, .harp), (96, .flute),
        (104, .bell), (112, .guitar), (120, .bell),
        (128, .harp),
    ]

    static func soundForProgram(_ program: Int) -> Sound {
        for (limit, sound) in gmSound where program < limit { return sound }
        return .harp
    }

    /// 鼓轨音符编号 -> (音色 id, 音调)，与安卓 drumMap 一致。
    static let drumMap: [Int: (String, Double)] = [
        35: ("bd", 1.0), 36: ("bd", 1.0),
        38: ("snare", 1.0), 40: ("snare", 1.0),
        42: ("hat", 1.0), 44: ("hat", 0.9), 46: ("hat", 0.8),
        49: ("hat", 0.6), 51: ("hat", 0.85), 57: ("hat", 0.65),
        41: ("bd", 0.8), 43: ("bd", 0.9), 45: ("bd", 1.0),
        47: ("bd", 1.1), 48: ("bd", 1.2), 50: ("bd", 1.3),
        39: ("snare", 0.8), 37: ("hat", 0.7), 54: ("hat", 1.2),
    ]

    static func drumSoundId(_ midi: Int) -> String { drumMap[midi]?.0 ?? "hat" }
    static func drumPitch(_ midi: Int) -> Double { drumMap[midi]?.1 ?? 1.0 }

    static func pitchFor(_ sound: Sound, _ midi: Int) -> Double {
        let clamped = min(max(midi, 0), 127)
        return pow(2.0, Double(clamped - sound.base) / 12.0)
    }

    static func volumeFor(_ velocity: Int) -> Double {
        let clamped = min(max(velocity, 0), 127)
        return ((0.35 + 0.65 * Double(clamped) / 127.0) * 100.0).rounded() / 100.0
    }

    static func parse(_ data: Data, fileName: String) throws -> MidiSong {
        guard data.count <= maxFileBytes else {
            throw EngineError("MIDI 文件过大（超过 \(maxFileBytes / 1024 / 1024)MB）")
        }
        let bytes = [UInt8](data)
        guard bytes.count >= 14,
              Array(bytes[0..<4]) == Array("MThd".utf8) else {
            throw EngineError("不是 MIDI 文件（缺少 MThd 头）")
        }
        func u16(_ off: Int) -> Int {
            (Int(bytes[off]) << 8) | Int(bytes[off + 1])
        }
        func u32(_ off: Int) -> Int64 {
            (Int64(bytes[off]) << 24) | (Int64(bytes[off + 1]) << 16) |
                (Int64(bytes[off + 2]) << 8) | Int64(bytes[off + 3])
        }

        // header length 须 ≥6 且不越文件；format 2（多曲独立）不支持明确拒绝；
        // division 高位置位为 SMPTE 时基，拒绝而非当 PPQ 大数算错时序；0 拒绝
        let headerLength = u32(4)
        guard headerLength >= 6, headerLength <= Int64(bytes.count - 8) else {
            throw EngineError("MIDI 头长度异常")
        }
        let format = u16(8)
        guard format == 0 || format == 1 else {
            throw EngineError("不支持的 MIDI format \(format)")
        }
        let trackCount = u16(10)
        guard trackCount >= 1, trackCount <= maxTracks,
              format != 0 || trackCount == 1 else {
            throw EngineError("MIDI 轨道数异常")
        }
        let rawDivision = u16(12)
        guard rawDivision & 0x8000 == 0 else {
            throw EngineError("不支持 SMPTE 时基的 MIDI 文件")
        }
        guard rawDivision >= 1 else { throw EngineError("MIDI division 异常") }
        let division = rawDivision
        var pos = 8 + Int(headerLength)
        var eventCount = 0

        var rawNotes: [RawNote] = []
        var tempos: [(Int64, Int64)] = [(0, 500_000)] // tick -> 微秒/四分音符
        var programs: [Int: Int] = [:] // 每通道首个 program（ChannelInfo 用）
        var currentPrograms: [Int: Int] = [:] // 解析中的当前 program
        var trackNames: [String] = []

        for _ in 0..<trackCount {
            guard pos + 8 <= bytes.count,
                  Array(bytes[pos..<(pos + 4)]) == Array("MTrk".utf8) else {
                throw EngineError("MIDI 轨道头损坏")
            }
            let length64 = u32(pos + 4)
            let start = pos + 8
            // 轨道声明长度越文件即截断损坏，抛错不静默截短；轨道以 end 为界
            guard length64 <= Int64(bytes.count - start) else {
                throw EngineError("MIDI 轨道数据截断")
            }
            let length = Int(length64)
            let end = start + length
            pos = end

            var i = start
            var tick: Int64 = 0
            var running = -1

            // VLQ 至多 4 字节（SMF 规范），值 ≤0x0FFFFFFF；超长/EOF 抛错，
            // 不回绕为负（旧版负 len 使 i 倒退无限重解析）
            func readVlq() throws -> Int64 {
                var v: Int64 = 0
                for _ in 0..<4 {
                    guard i < end else { throw EngineError("MIDI VLQ 截断") }
                    let b = Int(bytes[i])
                    i += 1
                    v = (v << 7) | Int64(b & 0x7F)
                    if b & 0x80 == 0 { return v }
                }
                throw EngineError("MIDI VLQ 过长")
            }

            while i < end {
                eventCount += 1
                guard eventCount <= maxEvents else {
                    throw EngineError("MIDI 事件数超过上限")
                }
                let delta = try readVlq()
                let (newTick, tickOverflow) = tick.addingReportingOverflow(delta)
                guard !tickOverflow, newTick <= maxTick else {
                    throw EngineError("MIDI tick 溢出")
                }
                tick = newTick
                guard i < end else { throw EngineError("MIDI 事件截断") }
                var status = Int(bytes[i])
                if status & 0x80 != 0 {
                    i += 1
                    if status < 0xF0 { running = status }
                } else {
                    status = running
                    guard status >= 0 else {
                        throw EngineError("MIDI running status 损坏")
                    }
                }
                if status == 0xFF {
                    guard i < end else { throw EngineError("MIDI meta 事件截断") }
                    let meta = Int(bytes[i]); i += 1
                    let len64 = try readVlq()
                    // meta 长度非负（VLQ 已保证）且不越轨道 end
                    guard len64 <= Int64(end - i) else {
                        throw EngineError("MIDI meta 长度越界")
                    }
                    let len = Int(len64)
                    let payloadStart = i
                    i += len
                    if meta == 0x51, len == 3 {
                        var tempo: Int64 = 0
                        for k in 0..<len {
                            tempo = (tempo << 8) | Int64(bytes[payloadStart + k])
                        }
                        if tempo > 0 {
                            guard tempos.count <= maxTempos else {
                                throw EngineError("MIDI tempo 事件过多")
                            }
                            tempos.append((tick, tempo))
                        }
                    } else if meta == 0x03 || meta == 0x04 {
                        if trackNames.count < maxTrackNames {
                            let name = String(
                                decoding: bytes[payloadStart..<(payloadStart + len)],
                                as: UTF8.self
                            ).trimmingCharacters(in: .whitespacesAndNewlines)
                            if !name.isEmpty {
                                trackNames.append(String(name.prefix(256)))
                            }
                        }
                    }
                    running = -1
                } else if status == 0xF0 || status == 0xF7 {
                    let len64 = try readVlq()
                    guard len64 <= Int64(end - i) else {
                        throw EngineError("MIDI sysex 长度越界")
                    }
                    i += Int(len64)
                    running = -1
                } else if status >= 0xF0 {
                    // 系统消息按长度表消费，不当通道消息吞字节
                    let nBytes: Int
                    switch status {
                    case 0xF1, 0xF3: nBytes = 1       // MTC / Song Select
                    case 0xF2: nBytes = 2             // Song Position
                    case 0xF6, 0xF8...0xFE: nBytes = 0 // Tune Req / 实时消息
                    default: throw EngineError("MIDI 系统消息损坏")
                    }
                    guard i + nBytes <= end else {
                        throw EngineError("MIDI 系统消息截断")
                    }
                    for k in 0..<nBytes {
                        guard bytes[i + k] < 0x80 else {
                            throw EngineError("MIDI 数据字节损坏")
                        }
                    }
                    i += nBytes
                    if status < 0xF8 { running = -1 } // 系统公共消息清除 running
                } else {
                    let hi = status & 0xF0
                    let ch = status & 0x0F
                    let nBytes = (hi == 0xC0 || hi == 0xD0) ? 1 : 2
                    guard i + nBytes <= end else {
                        throw EngineError("MIDI 通道事件截断")
                    }
                    let d1 = Int(bytes[i])
                    let d2 = nBytes == 2 ? Int(bytes[i + 1]) : 0
                    guard d1 < 128, d2 < 128 else {
                        throw EngineError("MIDI 数据字节损坏")
                    }
                    i += nBytes
                    if hi == 0x90 && d2 > 0 {
                        guard rawNotes.count < maxNotes else {
                            throw EngineError("MIDI 音符数超过上限")
                        }
                        rawNotes.append(RawNote(
                            tick: tick, channel: ch, midi: d1, velocity: d2,
                            program: currentPrograms[ch] ?? 0))
                    } else if hi == 0xC0 {
                        currentPrograms[ch] = d1
                        if programs[ch] == nil { programs[ch] = d1 }
                    }
                }
            }
        }

        tempos.sort { $0.0 < $1.0 }
        // tick -> 秒：预计算每个 tempo 段的起始秒，二分查找，避免大文件 O(n*m)
        var segStartSec = [Double](repeating: 0, count: tempos.count)
        do {
            var sec = 0.0
            var prevTick: Int64 = 0
            var tempo: Int64 = 500_000
            for idx in tempos.indices {
                let (tt, tp) = tempos[idx]
                sec += Double(tt - prevTick) * Double(tempo) / 1e6 / Double(division)
                segStartSec[idx] = sec
                prevTick = tt
                tempo = tp
            }
        }
        func tickToSec(_ t: Int64) -> Double {
            var lo = 0
            var hi = tempos.count - 1
            var ans = 0
            while lo <= hi {
                let mid = (lo + hi) >> 1
                if tempos[mid].0 <= t {
                    ans = mid; lo = mid + 1
                } else {
                    hi = mid - 1
                }
            }
            let (segTick, segTempo) = tempos[ans]
            let sec = segStartSec[ans] +
                Double(t - segTick) * Double(segTempo) / 1e6 / Double(division)
            // 钳制有限非负，防 Int(Double) 溢出 trap
            guard sec.isFinite else { return Double(maxGameTick) / 20.0 }
            return min(max(sec, 0), Double(maxGameTick) / 20.0)
        }

        rawNotes.sort {
            if $0.tick != $1.tick { return $0.tick < $1.tick }
            if $0.channel != $1.channel { return $0.channel < $1.channel }
            if $0.midi != $1.midi { return $0.midi < $1.midi }
            return $0.velocity < $1.velocity
        }
        let rawDuration = rawNotes.isEmpty ? 0.0 : tickToSec(rawNotes[rawNotes.count - 1].tick)
        let durationSec = rawDuration.isFinite ? min(max(rawDuration, 0), Double(maxGameTick) / 20.0) : 0.0

        // Swift sorted(by:) 为稳定排序，与安卓 sortedBy 同刻顺序一致
        let notes: [NoteEvent] = rawNotes.map { raw in
            let isDrums = raw.channel == 9
            let sound = isDrums ? Sound.drums : soundForProgram(raw.program)
            // 先钳制 Double 再转 Int，极端 tempo/tick 不 trap
            let gt = (tickToSec(raw.tick) * 20.0).rounded()
            let clampedGt = gt.isFinite
                ? Int(min(max(gt, 0), Double(maxGameTick))) : maxGameTick
            return NoteEvent(
                gameTick: 5 + clampedGt,
                channel: raw.channel,
                midi: raw.midi,
                velocity: raw.velocity,
                sound: sound,
                volume: volumeFor(raw.velocity),
                pitch: isDrums ? drumPitch(raw.midi) : pitchFor(sound, raw.midi)
            )
        }.sorted { $0.gameTick < $1.gameTick }

        var byChannel: [Int: [NoteEvent]] = [:]
        for note in notes { byChannel[note.channel, default: []].append(note) }
        let channels: [ChannelInfo] = byChannel.keys.sorted().map { ch in
            let list = byChannel[ch] ?? []
            return ChannelInfo(
                channel: ch,
                program: programs[ch] ?? 0,
                noteCount: list.count,
                minMidi: list.map { $0.midi }.min() ?? 0,
                maxMidi: list.map { $0.midi }.max() ?? 0,
                defaultSound: ch == 9 ? .drums : soundForProgram(programs[ch] ?? 0),
                isDrums: ch == 9
            )
        }

        return MidiSong(
            fileName: fileName,
            format: format,
            trackCount: trackCount,
            division: division,
            notes: notes,
            channels: channels,
            durationSec: durationSec,
            trackNames: trackNames
        )
    }
}
