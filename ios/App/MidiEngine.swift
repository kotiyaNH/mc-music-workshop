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
    }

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
        pow(2.0, Double(midi - sound.base) / 12.0)
    }

    static func volumeFor(_ velocity: Int) -> Double {
        ((0.35 + 0.65 * Double(velocity) / 127.0) * 100.0).rounded() / 100.0
    }

    static func parse(_ data: Data, fileName: String) throws -> MidiSong {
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

        let format = u16(8)
        let trackCount = u16(10)
        let division = max(u16(12), 1)
        var pos = 14

        var rawNotes: [RawNote] = []
        var tempos: [(Int64, Int64)] = [(0, 500_000)] // tick -> 微秒/四分音符
        var programs: [Int: Int] = [:]
        var trackNames: [String] = []

        for _ in 0..<trackCount {
            guard pos + 8 <= bytes.count,
                  Array(bytes[pos..<(pos + 4)]) == Array("MTrk".utf8) else {
                throw EngineError("MIDI 轨道头损坏")
            }
            let length = Int(u32(pos + 4))
            let start = pos + 8
            let end = min(start + length, bytes.count)
            pos = start + length

            var i = start
            var tick: Int64 = 0
            var running = -1

            func readVlq() -> Int64 {
                var v: Int64 = 0
                while i < end {
                    let b = Int(bytes[i])
                    i += 1
                    v = (v << 7) | Int64(b & 0x7F)
                    if b & 0x80 == 0 { break }
                }
                return v
            }

            while i < end {
                tick += readVlq()
                if i >= end { break }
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
                    guard i < end else { break }
                    let meta = Int(bytes[i]); i += 1
                    let len = Int(readVlq())
                    let payloadStart = i
                    i += len
                    if meta == 0x51 {
                        var tempo: Int64 = 0
                        for k in 0..<len where payloadStart + k < bytes.count {
                            tempo = (tempo << 8) | Int64(bytes[payloadStart + k])
                        }
                        tempos.append((tick, tempo))
                    } else if meta == 0x03 || meta == 0x04 {
                        let sliceEnd = min(payloadStart + len, bytes.count)
                        if payloadStart < sliceEnd {
                            let name = String(
                                decoding: bytes[payloadStart..<sliceEnd],
                                as: UTF8.self
                            ).trimmingCharacters(in: .whitespacesAndNewlines)
                            if !name.isEmpty { trackNames.append(name) }
                        }
                    }
                    running = -1
                } else if status == 0xF0 || status == 0xF7 {
                    let len = Int(readVlq())
                    i += len
                    running = -1
                } else {
                    let hi = status & 0xF0
                    let ch = status & 0x0F
                    let nBytes = (hi == 0xC0 || hi == 0xD0) ? 1 : 2
                    guard i + nBytes <= bytes.count else { break }
                    let d1 = Int(bytes[i])
                    let d2 = nBytes == 2 ? Int(bytes[i + 1]) : 0
                    i += nBytes
                    if hi == 0x90 && d2 > 0 {
                        rawNotes.append(RawNote(tick: tick, channel: ch,
                                                midi: d1, velocity: d2))
                    } else if hi == 0xC0 && programs[ch] == nil {
                        programs[ch] = d1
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
            return segStartSec[ans] +
                Double(t - segTick) * Double(segTempo) / 1e6 / Double(division)
        }

        rawNotes.sort {
            if $0.tick != $1.tick { return $0.tick < $1.tick }
            if $0.channel != $1.channel { return $0.channel < $1.channel }
            if $0.midi != $1.midi { return $0.midi < $1.midi }
            return $0.velocity < $1.velocity
        }
        let durationSec = rawNotes.isEmpty ? 0.0 : tickToSec(rawNotes[rawNotes.count - 1].tick)

        // Swift sorted(by:) 为稳定排序，与安卓 sortedBy 同刻顺序一致
        let notes: [NoteEvent] = rawNotes.map { raw in
            let isDrums = raw.channel == 9
            let sound = isDrums ? Sound.drums : soundForProgram(programs[raw.channel] ?? 0)
            return NoteEvent(
                gameTick: 5 + Int((tickToSec(raw.tick) * 20.0).rounded()),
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
