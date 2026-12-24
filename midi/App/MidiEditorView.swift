import Foundation
import SwiftUI

/// MIDI 编辑器（iOS 版，与安卓 MidiEditor.kt 同规格）。
///
/// 分层：
/// - 纯逻辑：`EditableNote` / `MidiEditorDocument` /
///   `MidiEditorState`（选中、改音高/时值/位置、删/加/复制、
///   撤销/重做栈），导出把编辑结果组装回 `CoreParsedMIDI`
///   走 `renderSMF` 写出，不依赖 SwiftUI 视图，可单测；
/// - UI：`MidiEditorView` 拍平结构（工具行 / 卷帘 /
///   检查器 / 音符列表，无编号套卡），只调用逻辑层 API。
///
/// 集成方式（父级负责窗口/导航与落盘，本文件不写文件、不改曲库）：
/// ```
/// MidiEditorView(parsed: parsed, title: track.title, songID: track.id,
///                onExport: { data, suggestedName in
///                    // 存为新文件并入库；返回是否真的落盘成功，
///                    // 失败返回 false，编辑器保留 dirty 与草稿
///                    return true
///                },
///                onClose: { /* 关窗 */ })
/// 父级须给编辑器加 `.id(songID)`：换歌强制重建编辑状态，
/// 否则 @StateObject 初值只生效一次会串曲（26.4.6 P0-1）。
/// ```
/// 导出的是全新 SMF（`CoreParsedMIDI.renderSMF` format 0，
/// 含拍号/速度图/每通道 program 与默认控制器快照）。
/// 原曲的 CC、弯音、歌词、SysEx、标题 meta 不保留
/// （编辑器只编辑音符层）；需要保真合并时在集成层另行处理。
///
/// `CoreNote` 自带 startTick/endTick、`CoreParsedMIDI` 的
/// division/tempoSegments 公开，故 tick 与速度图逐一保留。
/// SMPTE 分辨率曲目退化为 PPQ 480 按秒换算。

// MARK: - 纯逻辑：模型

/// 可编辑音符（tick 域；id 在编辑会话内稳定，撤销/重做不换号）。
struct EditableNote: Identifiable, Equatable, Codable {
    let id: Int
    var startTick: Int
    var endTick: Int
    var pitch: Int
    var channel: Int
    var velocity: Int

    var durationTicks: Int { max(1, endTick - startTick) }
}

/// 速度事件：tick 起每四分音符微秒数。
struct EditorTempo: Equatable {
    let tick: Int
    let microsPerQuarter: Int
    var bpm: Double { 60_000_000.0 / Double(max(1, microsPerQuarter)) }
}

/// 编辑文档：元信息（标题/分辨率/拍号/速度图/每通道 program）
/// 编辑期间不变，只有 notes 被增删改。
struct MidiEditorDocument: Equatable {
    var title: String?
    /// PPQ（每四分音符 tick 数），写 SMF 时作 division。
    var division: Int
    var beatsPerBar: Int
    /// 拍号分母（4 = 四分音符一拍）。
    var beatUnit: Int = 4
    var notes: [EditableNote]
    /// 通道 -> GM program（导出时写 program change；缺省 0）。
    var programs: [Int: Int] = [:]
    var tempos: [EditorTempo] = [EditorTempo(tick: 0,
                                              microsPerQuarter: 500_000)]

    var ticksPerBeat: Int { max(1, division * 4 / max(1, beatUnit)) }
    var ticksPerBar: Int { max(1, ticksPerBeat * max(1, beatsPerBar)) }
    /// 编辑网格：十六分音符。
    var gridTicks: Int { max(1, ticksPerBeat / 4) }
    var endTick: Int { notes.map(\.endTick).max() ?? 0 }
}

/// 音高名（C4 = 60）与黑键判断，卷帘/列表共用。
enum MidiPitchNames {
    private static let names = ["C", "C#", "D", "D#", "E", "F",
                                "F#", "G", "G#", "A", "A#", "B"]

    static func name(_ pitch: Int) -> String {
        let p = min(127, max(0, pitch))
        return names[p % 12] + "\(p / 12 - 1)"
    }

    static func isBlackKey(_ pitch: Int) -> Bool {
        [1, 3, 6, 8, 10].contains(((pitch % 12) + 12) % 12)
    }
}

// MARK: - 草稿自动保存（26.4.6 P0-3）

/// 编辑草稿：按曲目标识落本机 ApplicationSupport，重开同曲恢复。
/// 含音符/标题/保存时间；division 不一致（同 id 换文件）不恢复。
struct MidiEditorDraft: Codable {
    let songID: String
    let title: String
    let savedAt: Date
    let division: Int
    let notes: [EditableNote]
}

enum MidiEditorDraftStore {
    /// 加载缓存：View init 随父级 body 反复执行，按文件
    /// 修改时间判新鲜，避免每帧读盘解码（仅主线程访问）。
    private static var loadCache:
        [String: (mtime: Date, draft: MidiEditorDraft?)] = [:]

    private static func fileURL(songID: String) -> URL? {
        guard !songID.isEmpty,
              let base = FileManager.default.urls(
                for: .applicationSupportDirectory,
                in: .userDomainMask).first else { return nil }
        // songID 可能含路径字符，base64url 编码作文件名
        let encoded = Data(songID.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return base.appendingPathComponent("MidiEditorDrafts",
                                           isDirectory: true)
            .appendingPathComponent(encoded + ".json")
    }

    static func save(_ draft: MidiEditorDraft) {
        guard let url = fileURL(songID: draft.songID) else { return }
        // 大曲草稿 JSON 编码+写盘移后台：旧版主线程
        // 同步编码数万音符，每次编辑后卡一下。
        // 小草稿同步写，保关闭即重开不丢。
        if draft.notes.count > 2000 {
            Task.detached(priority: .utility) {
                write(draft, to: url)
                await MainActor.run {
                    loadCache.removeValue(forKey: draft.songID)
                }
            }
        } else {
            write(draft, to: url)
            loadCache.removeValue(forKey: draft.songID)
        }
    }

    private static func write(_ draft: MidiEditorDraft,
                              to url: URL) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(draft) else { return }
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    static func load(songID: String) -> MidiEditorDraft? {
        guard let url = fileURL(songID: songID) else { return nil }
        let mtime = (try? FileManager.default.attributesOfItem(
            atPath: url.path))?[.modificationDate] as? Date
        guard let mtime else {
            loadCache.removeValue(forKey: songID)
            return nil
        }
        if let cached = loadCache[songID], cached.mtime == mtime {
            return cached.draft
        }
        var draft: MidiEditorDraft?
        if let data = try? Data(contentsOf: url) {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            if let decoded = try? decoder.decode(MidiEditorDraft.self,
                                                 from: data),
               decoded.songID == songID {
                draft = decoded
            }
        }
        loadCache[songID] = (mtime: mtime, draft: draft)
        return draft
    }

    static func clear(songID: String) {
        loadCache.removeValue(forKey: songID)
        guard let url = fileURL(songID: songID) else { return }
        try? FileManager.default.removeItem(at: url)
    }
}

/// 导出文件名消毒（26.4.6 P0-2）：曲名含 / \ .. 等不得拼出
/// 子目录或越界路径，落盘方再消毒一次兜底。
enum MidiExportFileName {
    static func sanitizedBase(_ raw: String) -> String {
        let illegal = CharacterSet(charactersIn: "/\\:*?\"<>|.")
            .union(.controlCharacters)
        var cleaned = String(raw.unicodeScalars.map {
            illegal.contains($0) ? Character("-") : Character($0)
        })
        while cleaned.contains("--") {
            cleaned = cleaned.replacingOccurrences(of: "--", with: "-")
        }
        cleaned = cleaned.trimmingCharacters(
            in: CharacterSet(charactersIn: " -"))
        if cleaned.count > 76 { cleaned = String(cleaned.prefix(76)) }
        cleaned = cleaned.trimmingCharacters(
            in: CharacterSet(charactersIn: " -"))
        return cleaned.isEmpty ? "未命名" : cleaned
    }

    static func suggestedName(title: String) -> String {
        sanitizedBase("\(title)-编辑") + ".mid"
    }

    /// 落盘兜底：只取最后一段、剥离路径字符、保证 .mid 后缀。
    static func sanitizedFileName(_ raw: String) -> String {
        let last = raw.split(whereSeparator: { $0 == "/" || $0 == "\\" })
            .last.map(String.init) ?? raw
        let lower = last.lowercased()
        if lower.hasSuffix(".mid") {
            return sanitizedBase(String(last.dropLast(4))) + ".mid"
        }
        if lower.hasSuffix(".midi") {
            return sanitizedBase(String(last.dropLast(5))) + ".mid"
        }
        return sanitizedBase(last) + ".mid"
    }
}

/// 父级拦截切模式/换歌时调用的编辑器动作（26.4.6 P0-3）：
/// export 返回落盘是否成功，discard 清草稿并放弃改动。
struct MidiEditorActions {
    let isDirty: () -> Bool
    let export: () -> Bool
    let discard: () -> Void
}

// MARK: - 纯逻辑：编辑状态（选中 + 变更 + 撤销栈）

/// 编辑会话状态。所有变更方法返回是否真的改动（无选中/越界钳制后
/// 无变化时返回 false 且不入撤销栈）。非线程安全：只在主线程用
/// （与安卓版一致）；`exportData()` 读当前快照，值语义拷贝后写出。
final class MidiEditorState: ObservableObject {
    /// 元信息（notes 字段为初始快照，当前音符看 `notes`）。
    let document: MidiEditorDocument

    @Published private(set) var notes: [EditableNote]
    @Published private(set) var selectedID: Int?
    @Published private(set) var canUndo = false
    @Published private(set) var canRedo = false

    private let initialNotes: [EditableNote]
    /// 最近一次导出时的音符快照；导出后 isDirty 以它为基准，
    /// 不再同时显示「未保存」与「已生成新 MIDI」。再编辑变脏，
    /// 撤销回导出点自动变干净。
    private var exportedNotes: [EditableNote]?
    private var nextID: Int
    private var undoStack: [[EditableNote]] = []
    private var redoStack: [[EditableNote]] = []
    /// 缓存派生量：body 每帧读，旧版每次全曲扫描
    /// （channels/isDirty/maxEnd/pitchRange/selected）
    /// 数万音符时编辑器肉眼卡顿。变更时统一刷新。
    private(set) var cachedChannels: [Int] = []
    private(set) var cachedMaxEndTick = 0
    private(set) var cachedMinPitch = 48
    private(set) var cachedMaxPitch = 72
    private(set) var cachedMaxDuration = 0
    private var cachedDirty = false
    private var indexByID: [Int: Int] = [:]
    /// 草稿恢复时间（init 内定，视图懒建时读）
    var draftRestoredAt: Date?

    /// 撤销上限按曲目大小缩放：大曲 100 份全量快照
    /// 内存爆炸（COW 共享页仍随编辑逐份复制）。
    var maxUndo: Int { notes.count > 20000 ? 20 : 100 }
    /// SMPTE 曲目重建 tick 用的固定 PPQ（与安卓 EDITOR_PPQ 一致）。
    static let editorPPQ = 480

    init(document: MidiEditorDocument) {
        self.document = document
        let sorted = Self.sortNotes(document.notes)
        self.notes = sorted
        self.initialNotes = sorted
        self.nextID = (sorted.map(\.id).max() ?? -1) + 1
        refreshCaches()
    }

    private func refreshCaches() {
        var channels = Set(document.programs.keys)
        var maxEnd = 0
        var minPitch = 127
        var maxPitch = 0
        var maxDuration = 0
        indexByID.removeAll(keepingCapacity: true)
        for (index, note) in notes.enumerated() {
            channels.insert(note.channel)
            maxEnd = max(maxEnd, note.endTick)
            minPitch = min(minPitch, note.pitch)
            maxPitch = max(maxPitch, note.pitch)
            maxDuration = max(maxDuration, note.durationTicks)
            indexByID[note.id] = index
        }
        cachedChannels = channels.sorted()
        cachedMaxEndTick = maxEnd
        cachedMinPitch = notes.isEmpty ? 48 : minPitch
        cachedMaxPitch = notes.isEmpty ? 72 : maxPitch
        cachedMaxDuration = maxDuration
        cachedDirty = notes != (exportedNotes ?? initialNotes)
    }

    var selectedNote: EditableNote? {
        guard let selectedID,
              let index = indexByID[selectedID],
              notes.indices.contains(index) else { return nil }
        return notes[index]
    }

    var undoDepth: Int { undoStack.count }

    /// 与打开/最近导出时相比是否有未导出改动。
    var isDirty: Bool { cachedDirty }

    /// 导出成功后调用（UI 在 onExport 返回 true 后调），
    /// dirty 基准前移；导出失败绝不调用。
    func markExported() { exportedNotes = notes; cachedDirty = false }

    /// 恢复草稿音符（基准仍为打开时的原曲，恢复后 isDirty=true）。
    /// 草稿文件可能被改坏：字段全部钳制，id 重复则重新编号。
    func applyDraft(_ draftNotes: [EditableNote]) {
        let uniqueIDs = Set(draftNotes.map(\.id)).count == draftNotes.count
        let cleaned = draftNotes.enumerated().map { index, note in
            EditableNote(
                id: uniqueIDs ? note.id : index,
                startTick: max(0, note.startTick),
                endTick: max(max(0, note.startTick) + 1, note.endTick),
                pitch: min(127, max(0, note.pitch)),
                channel: min(15, max(0, note.channel)),
                velocity: min(127, max(1, note.velocity)))
        }
        notes = Self.sortNotes(cleaned)
        nextID = (notes.map(\.id).max() ?? -1) + 1
        selectedID = nil
        exportedNotes = nil
        undoStack.removeAll()
        redoStack.removeAll()
        refreshCaches()
        refreshUndoFlags()
    }

    /// 放弃未导出改动，回到打开/最近导出基准。
    func discardEdits() {
        notes = exportedNotes ?? initialNotes
        selectedID = nil
        undoStack.removeAll()
        redoStack.removeAll()
        refreshCaches()
        refreshUndoFlags()
    }

    /// 出现过的通道（含只有 program 无音符的通道），升序。
    var channels: [Int] { cachedChannels }

    /// 窗口内音符（二分切片）：notes 按 startTick 排序，
    /// 只扫窗口+最长音符回看段，不全曲过滤。
    func notesInWindow(channel: Int?, start: Int,
                       end: Int) -> [EditableNote] {
        let from = start - cachedMaxDuration
        var lo = 0
        var hi = notes.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if notes[mid].startTick < from { lo = mid + 1 }
            else { hi = mid }
        }
        var result: [EditableNote] = []
        var index = lo
        while index < notes.count, notes[index].startTick < end {
            let note = notes[index]
            if note.endTick > start,
               channel == nil || note.channel == channel {
                result.append(note)
            }
            index += 1
        }
        return result
    }

    func notesInChannel(_ channel: Int?) -> [EditableNote] {
        guard let channel else { return notes }
        return notes.filter { $0.channel == channel }
    }

    func select(_ id: Int?) {
        if let id, indexByID[id] != nil {
            selectedID = id
        } else {
            selectedID = nil
        }
    }

    /// 卷帘点选命中：tick/pitch 处的音符（channel 非 nil 时只查该
    /// 通道）；同位置多音取最短者（小音符优先被点中）。无命中 nil。
    func noteAt(tick: Int, pitch: Int, channel: Int? = nil) -> EditableNote? {
        notesInWindow(channel: channel, start: tick, end: tick + 1)
            .filter { $0.pitch == pitch && tick < $0.endTick }
            .min { $0.durationTicks < $1.durationTicks }
    }

    // MARK: 变更（全部经 commit 入撤销栈）

    /// 改选中音高（半音增量，钳 0...127）。
    @discardableResult
    func transposeSelected(_ semitones: Int) -> Bool {
        guard var note = selectedNote else { return false }
        let pitch = min(127, max(0, note.pitch + semitones))
        guard pitch != note.pitch else { return false }
        note.pitch = pitch
        return replace(note)
    }

    @discardableResult
    func setSelectedPitch(_ pitch: Int) -> Bool {
        guard var note = selectedNote else { return false }
        let clamped = min(127, max(0, pitch))
        guard clamped != note.pitch else { return false }
        note.pitch = clamped
        return replace(note)
    }

    /// 改选中时值（tick 增量，下限见 `minDurationTicks`）。
    @discardableResult
    func resizeSelected(deltaTicks: Int) -> Bool {
        guard let note = selectedNote else { return false }
        return setSelectedDuration(note.durationTicks + deltaTicks)
    }

    /// 时值缩放（如 1/2、2/1），结果钳到最短时值。
    @discardableResult
    func scaleSelectedDuration(numerator: Int, denominator: Int) -> Bool {
        guard let note = selectedNote, numerator > 0,
              denominator > 0 else { return false }
        let scaled = Int((Double(note.durationTicks)
            * Double(numerator) / Double(denominator)).rounded())
        return setSelectedDuration(scaled)
    }

    @discardableResult
    func setSelectedDuration(_ durationTicks: Int) -> Bool {
        guard var note = selectedNote else { return false }
        let duration = max(minDurationTicks, durationTicks)
        guard duration != note.durationTicks else { return false }
        note.endTick = note.startTick + duration
        return replace(note)
    }

    /// 移动选中音符起始位置（tick 增量，不早于 0）。
    @discardableResult
    func moveSelected(deltaTicks: Int) -> Bool {
        guard var note = selectedNote else { return false }
        let start = max(0, note.startTick + deltaTicks)
        guard start != note.startTick else { return false }
        note.endTick = start + note.durationTicks
        note.startTick = start
        return replace(note)
    }

    @discardableResult
    func setSelectedVelocity(_ velocity: Int) -> Bool {
        guard var note = selectedNote else { return false }
        let clamped = min(127, max(1, velocity))
        guard clamped != note.velocity else { return false }
        note.velocity = clamped
        return replace(note)
    }

    @discardableResult
    func deleteSelected() -> Bool {
        guard let note = selectedNote else { return false }
        commit(notes.filter { $0.id != note.id })
        selectedID = nil
        return true
    }

    /// 新增音符并选中，返回新 id。入参全部钳制到合法域；
    /// startTick 建议调用方先按 `document.gridTicks` 对齐。
    @discardableResult
    func addNote(startTick: Int, pitch: Int, channel: Int,
                 velocity: Int = 96,
                 durationTicks: Int? = nil) -> Int {
        let start = max(0, startTick)
        let note = EditableNote(
            id: nextID,
            startTick: start,
            endTick: start + max(minDurationTicks,
                                 durationTicks ?? document.ticksPerBeat),
            pitch: min(127, max(0, pitch)),
            channel: min(15, max(0, channel)),
            velocity: min(127, max(1, velocity)))
        nextID += 1
        commit(notes + [note])
        selectedID = note.id
        return note.id
    }

    /// 复制选中音符到其结束处（紧接一格同音），新音被选中。
    @discardableResult
    func duplicateSelected() -> Bool {
        guard let note = selectedNote else { return false }
        addNote(startTick: note.endTick, pitch: note.pitch,
                channel: note.channel, velocity: note.velocity,
                durationTicks: note.durationTicks)
        return true
    }

    // MARK: 撤销 / 重做

    @discardableResult
    func undo() -> Bool {
        guard let previous = undoStack.popLast() else { return false }
        redoStack.append(notes)
        notes = previous
        refreshCaches()
        keepSelectionValid()
        refreshUndoFlags()
        return true
    }

    @discardableResult
    func redo() -> Bool {
        guard let next = redoStack.popLast() else { return false }
        undoStack.append(notes)
        notes = next
        refreshCaches()
        keepSelectionValid()
        refreshUndoFlags()
        return true
    }

    /// 导出为新 MIDI 数据：编辑结果组装回 CoreParsedMIDI，
    /// 走 renderSMF 写出（拍号/速度图/program 保留，
    /// CC/弯音/歌词/标题 meta 不保留，见文件头）。
    func exportData() -> Data {
        var doc = document
        doc.notes = notes
        return Self.coreParsed(from: doc)
            .renderSMF(options: CoreParsedMIDI.CoreRenderOptions())
    }

    /// 编辑文档 → CoreParsedMIDI（renderSMF 的输入）。
    /// 事件序：同 tick note-off 先于 note-on（同音高紧接
    /// 重触发不被旧 off 掐掉），再按通道/音高升序。
    private static func coreParsed(from doc: MidiEditorDocument)
        -> CoreParsedMIDI {
        let division = min(0x7FFF, max(1, doc.division))
        // 速度段：同 tick 后到覆盖，补 tick 0 段
        var tempos: [EditorTempo] = []
        for tempo in doc.tempos.sorted(by: { $0.tick < $1.tick }) {
            if tempos.last?.tick == max(0, tempo.tick) {
                tempos[tempos.count - 1] = tempo
            } else {
                tempos.append(EditorTempo(
                    tick: max(0, tempo.tick),
                    microsPerQuarter: tempo.microsPerQuarter))
            }
        }
        if tempos.first?.tick != 0 {
            tempos.insert(EditorTempo(tick: 0,
                                      microsPerQuarter: 500_000), at: 0)
        }
        var segments: [CoreParsedMIDI.TempoSegment] = []
        var seconds = 0.0
        var lastTick: Int64 = 0
        var lastMPQ = 500_000
        for tempo in tempos {
            let tick = Int64(tempo.tick)
            if tick > lastTick {
                seconds += Double(tick - lastTick)
                    * Double(lastMPQ) / 1_000_000.0 / Double(division)
                lastTick = tick
            }
            lastMPQ = min(0xFF_FFFF, max(1, tempo.microsPerQuarter))
            segments.append(CoreParsedMIDI.TempoSegment(
                tick: tick, secondsAtStart: seconds,
                secondsPerTick: Double(lastMPQ) / 1_000_000.0
                    / Double(division),
                microsPerQuarter: lastMPQ))
        }
        func secondsAt(_ tick: Int64) -> Double {
            let seg = segments.last { $0.tick <= tick } ?? segments[0]
            return seg.secondsAtStart
                + Double(max(0, tick - seg.tick)) * seg.secondsPerTick
        }
        let sortedNotes = doc.notes.sorted {
            ($0.startTick, $0.channel, $0.pitch, $0.id)
                < ($1.startTick, $1.channel, $1.pitch, $1.id)
        }
        var coreNotes: [CoreNote] = []
        var maxDuration = 0.0
        for (index, note) in sortedNotes.enumerated() {
            let start = Int64(max(0, note.startTick))
            let end = Int64(max(max(0, note.startTick) + 1,
                                note.endTick))
            let startSec = secondsAt(start)
            let endSec = max(secondsAt(end), startSec + 0.01)
            maxDuration = max(maxDuration, endSec - startSec)
            coreNotes.append(CoreNote(
                id: index, start: startSec, end: endSec,
                startTick: start, endTick: end,
                pitch: min(127, max(0, note.pitch)),
                channel: min(15, max(0, note.channel)),
                velocity: min(127, max(1, note.velocity))))
        }
        let channelIDs = Array(Set(doc.programs.keys)
            .union(coreNotes.map(\.channel))).sorted()
        let channels = channelIDs.map { channel in
            CoreChannelInfo(
                channel: channel,
                program: min(127, max(0, doc.programs[channel] ?? 0)),
                noteCount: coreNotes.filter {
                    $0.channel == channel
                }.count)
        }
        var events: [CoreChannelEvent] = channels.map { info in
            CoreChannelEvent(
                tick: 0, time: 0,
                status: 0xC0 | UInt8(info.channel),
                data1: UInt8(info.program), data2: 0)
        }
        for note in coreNotes {
            let byte = UInt8(note.channel)
            events.append(CoreChannelEvent(
                tick: note.startTick, time: note.start,
                status: 0x90 | byte, data1: UInt8(note.pitch),
                data2: UInt8(note.velocity)))
            events.append(CoreChannelEvent(
                tick: note.endTick, time: note.end,
                status: 0x80 | byte, data1: UInt8(note.pitch),
                data2: 64))
        }
        events.sort {
            if $0.tick != $1.tick { return $0.tick < $1.tick }
            let lhsOff = $0.kind == 0x80 ? 0 : 1
            let rhsOff = $1.kind == 0x80 ? 0 : 1
            if lhsOff != rhsOff { return lhsOff < rhsOff }
            if $0.channel != $1.channel { return $0.channel < $1.channel }
            return $0.data1 < $1.data1
        }
        return CoreParsedMIDI(
            title: doc.title,
            duration: coreNotes.map(\.end).max() ?? 0,
            notes: coreNotes, channels: channels, events: events,
            lyrics: [],
            minPitch: coreNotes.map(\.pitch).min() ?? 60,
            maxPitch: coreNotes.map(\.pitch).max() ?? 60,
            division: division, isSMPTE: false,
            timeSignatureNumerator: min(255, max(1, doc.beatsPerBar)),
            timeSignatureDenominator: max(1, doc.beatUnit),
            keySignatureSharps: 0, maxNoteDuration: maxDuration,
            tempoSegments: segments)
    }

    /// 最短时值：网格（十六分）的一半，避免缩放出零长音。
    var minDurationTicks: Int { max(1, document.gridTicks / 2) }

    private func replace(_ updated: EditableNote) -> Bool {
        commit(notes.map { $0.id == updated.id ? updated : $0 })
        return true
    }

    private func commit(_ next: [EditableNote]) {
        undoStack.append(notes)
        while undoStack.count > maxUndo { undoStack.removeFirst() }
        redoStack.removeAll()
        notes = Self.sortNotes(next)
        refreshCaches()
        keepSelectionValid()
        refreshUndoFlags()
    }

    private func keepSelectionValid() {
        guard let selectedID else { return }
        if indexByID[selectedID] == nil {
            self.selectedID = nil
        }
    }

    private func refreshUndoFlags() {
        canUndo = !undoStack.isEmpty
        canRedo = !redoStack.isEmpty
    }

    private static func sortNotes(_ list: [EditableNote]) -> [EditableNote] {
        list.sorted {
            ($0.startTick, $0.channel, $0.pitch, $0.id)
                < ($1.startTick, $1.channel, $1.pitch, $1.id)
        }
    }

    /// 从已解析曲目建编辑会话：tick 与速度图逐一保留
    /// （tempoSegments 公开）；SMPTE 曲目退化 PPQ 480
    /// 按起始 BPM 把秒换成 tick。
    static func fromParsed(_ parsed: CoreParsedMIDI,
                           title: String? = nil) -> MidiEditorState {
        let programs = Dictionary(uniqueKeysWithValues:
            parsed.channels.map {
                ($0.channel, min(127, max(0, $0.program)))
            })
        if parsed.isSMPTE || parsed.division <= 0 {
            let bpm = max(1, parsed.bpm(atSeconds: 0))
            func tick(_ seconds: Double) -> Int {
                Int((seconds * Double(editorPPQ) * bpm / 60).rounded())
            }
            let notes = parsed.notes.map { note in
                let start = tick(note.start)
                return EditableNote(
                    id: note.id, startTick: start,
                    endTick: max(start + 1, tick(note.end)),
                    pitch: min(127, max(0, note.pitch)),
                    channel: min(15, max(0, note.channel)),
                    velocity: min(127, max(1, note.velocity)))
            }
            return MidiEditorState(document: MidiEditorDocument(
                title: title ?? parsed.title,
                division: editorPPQ,
                beatsPerBar: min(16, max(1, parsed.timeSignatureNumerator)),
                beatUnit: parsed.timeSignatureDenominator,
                notes: notes, programs: programs,
                tempos: [EditorTempo(
                    tick: 0,
                    microsPerQuarter: min(0xFF_FFFF, max(1,
                        Int((60_000_000 / bpm).rounded()))))]))
        }
        let notes = parsed.notes.map { note in
            EditableNote(
                id: note.id,
                startTick: Int(max(0, note.startTick)),
                endTick: Int(max(max(0, note.startTick) + 1,
                                 note.endTick)),
                pitch: min(127, max(0, note.pitch)),
                channel: min(15, max(0, note.channel)),
                velocity: min(127, max(1, note.velocity)))
        }
        let tempos = parsed.tempoSegments.map { segment in
            EditorTempo(
                tick: Int(max(0, segment.tick)),
                microsPerQuarter: min(0xFF_FFFF,
                                      max(1, segment.microsPerQuarter)))
        }
        return MidiEditorState(document: MidiEditorDocument(
            title: title ?? parsed.title,
            division: parsed.division,
            beatsPerBar: min(16, max(1, parsed.timeSignatureNumerator)),
            beatUnit: parsed.timeSignatureDenominator,
            notes: notes, programs: programs,
            tempos: tempos.isEmpty
                ? [EditorTempo(tick: 0, microsPerQuarter: 500_000)]
                : tempos))
    }

    /// 建会话+恢复草稿（只在 StateObject 首次创建时
    /// 经 autoclosure 调用；旧版在 View.init 里建，
    /// 父级每帧重绘都全曲 map+sort+草稿全数组比较，
    /// 播放中打开编辑器直接卡死发热）。
    static func makeSession(parsed: CoreParsedMIDI,
                            title: String,
                            songID: String) -> MidiEditorState {
        let session = fromParsed(parsed, title: title)
        if let draft = MidiEditorDraftStore.load(songID: songID),
           draft.division == session.document.division,
           draft.notes != session.notes {
            session.applyDraft(draft.notes)
            session.draftRestoredAt = draft.savedAt
        }
        return session
    }

    /// 空白新曲（单通道起步，集成层「新建 MIDI」可用）。
    static func blank(title: String = "未命名", channel: Int = 0,
                      program: Int = 0, bpm: Double = 120) -> MidiEditorState {
        MidiEditorState(document: MidiEditorDocument(
            title: title, division: editorPPQ, beatsPerBar: 4, beatUnit: 4,
            notes: [],
            programs: [min(15, max(0, channel)): min(127, max(0, program))],
            tempos: [EditorTempo(
                tick: 0,
                microsPerQuarter: min(0xFF_FFFF, max(1,
                    Int((60_000_000 / max(1, bpm)).rounded()))))]))
    }
}

// MARK: - UI：拍平结构（复用 Theme 的 Palette）

/// 编辑器整屏（整页滚动，窗口/页面内均可放）。
/// `onExport` 收到新 MIDI 数据与已消毒的建议文件名，落盘/入库
/// 由父级负责并返回是否成功；失败保留 dirty 与草稿（P0-2）。
/// `songID` 为曲目稳定标识（CoreTrack.id），草稿按它存取，父级须
/// 同时 `.id(songID)` 强制换歌重建（P0-1）。点卷帘音符选中，
/// 点空白设加音光标，长按空白直接加音。
struct MidiEditorView: View {
    @StateObject private var state: MidiEditorState
    let title: String
    let songID: String
    let onExport: (Data, String) -> Bool
    var onClose: (() -> Void)?
    /// 向父级注册/注销拦截动作（切模式/换歌确认用）；
    /// 注销带 songID，父级只注销当前注册者，防新旧编辑器竞态。
    var onRegisterActions: ((String, MidiEditorActions?) -> Void)?

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var channelFilter: Int?
    @State private var visibleBars = 4
    @State private var viewStartTick = 0
    /// 加音光标（点空白设定；默认曲首中央 C）
    @State private var cursorTick = 0
    @State private var cursorPitch = 60
    @State private var exportedOnce = false
    @State private var exportFailed = false
    @State private var showCloseConfirm = false
    @State private var showExportDetail = false
    @State private var draftWork: DispatchWorkItem?

    /// 容器尺寸分档（GeometryReader 实测，不看机型）：
    /// compactPhone = 窄宽手机竖屏（iPhone 17 402pt 含
    /// 灵动岛安全区后的容器宽），shortHeight = 矮高
    /// （横屏/小窗）。宽屏/iPad 全走原数值不回退，
    /// 仅卷帘随可用高放大、chip 触控高统一抬到 36。
    private struct LayoutMetrics {
        let width: CGFloat
        let height: CGFloat
        let bottomSafeInset: CGFloat

        var compactPhone: Bool { width <= 430 }
        var shortHeight: Bool { height < 430 }
        /// 分档切换动画的触发键（拖拽改尺寸时连续量
        /// 不进键，避免每帧动画追赶出重影）。
        var tierKey: String {
            "\(compactPhone)-\(shortHeight)"
        }
        var pagePadding: CGFloat { compactPhone ? 10 : 12 }
        /// 卷帘左侧音高标签槽：窄屏收窄还给音符区
        /// （C 行标签 10pt 字约 20pt 宽，28 够放）。
        var gutter: CGFloat { compactPhone ? 28 : 36 }
        /// 卷帘高：矮高压到 210 保检查器/列表可见；
        /// 高屏（容器 ≥620，iPhone 17 竖屏约 700+）
        /// 放大到 320...340，37 行行高 6.5→约 9pt；
        /// 常规容器维持原 240。
        var rollHeight: CGFloat {
            // 卷帘是主角：按容器实高占比吃满首屏，
            // 半屏面板（约 470）也给到 260，不再被
            // 工具卡挤成一条；全屏封顶 400。
            if shortHeight { return 210 }
            return min(400, max(260, height * 0.52))
        }
        /// 底部留白：末行滚出悬浮 Dock/Home 指示条
        /// 之上（口径同各页 dockClearance，再叠容器
        /// 自身底部安全区，防父级忽略安全区时双算漏算）。
        var bottomPadding: CGFloat {
            (shortHeight ? UI2Landscape.dockClearance
                         : DesignTokens.dockClearance)
                + bottomSafeInset
        }
    }

    init(parsed: CoreParsedMIDI, title: String, songID: String = "",
         onExport: @escaping (Data, String) -> Bool,
         onClose: (() -> Void)? = nil,
         onRegisterActions: ((String, MidiEditorActions?) -> Void)? = nil) {
        // autoclosure 懒建：父级重绘不重建会话
        _state = StateObject(wrappedValue:
            MidiEditorState.makeSession(
                parsed: parsed, title: title, songID: songID))
        self.title = title
        self.songID = songID
        self.onExport = onExport
        self.onClose = onClose
        self.onRegisterActions = onRegisterActions
    }

    /// 编辑会话由父级持有时用（可预置/续编/单测注入）。
    init(state: MidiEditorState, title: String, songID: String = "",
         onExport: @escaping (Data, String) -> Bool,
         onClose: (() -> Void)? = nil,
         onRegisterActions: ((String, MidiEditorActions?) -> Void)? = nil) {
        _state = StateObject(wrappedValue: state)
        self.title = title
        self.songID = songID
        self.onExport = onExport
        self.onClose = onClose
        self.onRegisterActions = onRegisterActions
    }

    /// 导出并按结果更新 dirty/草稿：成功才 markExported+清草稿，
    /// 失败原样保留（P0-2）。父级拦截确认也走这一条。
    @discardableResult
    private func performExport() -> Bool {
        let ok = Self.export(state: state, title: title,
                             songID: songID, onExport: onExport)
        exportedOnce = ok || exportedOnce
        exportFailed = !ok
        if ok { state.draftRestoredAt = nil }
        return ok
    }

    private static func export(state: MidiEditorState, title: String,
                               songID: String,
                               onExport: (Data, String) -> Bool) -> Bool {
        let ok = onExport(state.exportData(),
                          MidiExportFileName.suggestedName(title: title))
        if ok {
            state.markExported()
            MidiEditorDraftStore.clear(songID: songID)
        }
        return ok
    }

    /// 放弃改动：清草稿并回基准，消失时不再写回草稿。
    private func discardEdits() {
        MidiEditorDraftStore.clear(songID: songID)
        state.discardEdits()
        state.draftRestoredAt = nil
        exportFailed = false
    }

    private func requestClose() {
        if state.isDirty {
            showCloseConfirm = true
        } else {
            onClose?()
        }
    }

    /// 草稿落盘：dirty 存、干净清（放弃后已回基准，只会清）。
    private func flushDraft() {
        guard !songID.isEmpty else { return }
        if state.isDirty {
            MidiEditorDraftStore.save(MidiEditorDraft(
                songID: songID, title: title, savedAt: Date(),
                division: state.document.division, notes: state.notes))
        } else {
            MidiEditorDraftStore.clear(songID: songID)
        }
    }

    private func scheduleDraftSave() {
        draftWork?.cancel()
        let work = DispatchWorkItem { flushDraft() }
        draftWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4,
                                      execute: work)
    }

    var body: some View {
        let pal = Palette(isDark: scheme == .dark)
        let document = state.document
        // 只取当前卷帘窗口（二分切片）：旧版全曲过滤+
        // 全量列表 ForEach，数万音符打开即卡。
        let visibleNotes = state.notesInWindow(
            channel: channelFilter, start: viewStartTick,
            end: viewStartTick
                + document.ticksPerBar * visibleBars)
        let selected = state.selectedNote
        let addChannel = channelFilter ?? selected?.channel
            ?? state.channels.first ?? 0

        // 整页滚动：音符列表与页面共用一根滚动轴，避免嵌套
        // ScrollView 嵌套高度塌陷/无限展开。
        // GeometryReader 只量容器分档（见 LayoutMetrics），
        // 灵动岛/左右安全区仍由父级与系统避让。
        GeometryReader { geo in
        let layout = LayoutMetrics(
            width: geo.size.width, height: geo.size.height,
            bottomSafeInset: geo.safeAreaInsets.bottom)
        ScrollView {
        VStack(spacing: 10) {
            // 工具区拍平：面板本身已是卡，内层不再套
            // 编号模块卡；标题只出现一次（面板头）。
            VStack(alignment: .leading, spacing: 8) {
                toolHeader(pal, layout)
                // 有损重写明示（P1-2）：默认一行人话，
                // 细节按需展开，不再红字墙占屏。
                Button {
                    withAnimation(UI2Motion.resolve(
                        reduceMotion: reduceMotion,
                        .snappy(duration: 0.25))) {
                        showExportDetail.toggle()
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text("导出另存新曲，原文件不覆盖")
                        Image(systemName: showExportDetail
                              ? "chevron.up" : "chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                    }
                    .font(.system(size: 11))
                    .foregroundStyle(pal.secondary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(showExportDetail
                    ? "收起导出说明" : "展开导出说明")
                if showExportDetail {
                    Text("导出仅保留音符/标题/拍号/速度/每通道音色；CC（踏板等）、弯音、歌词、调号、轨名、音量/声像、曲中音色与拍号变化、SysEx 将丢失。")
                        .font(.system(size: 11))
                        .foregroundStyle(pal.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity,
                               alignment: .leading)
                }
                if let draftRestoredAt = state.draftRestoredAt {
                    HStack(spacing: 6) {
                        Text("已恢复未保存草稿（\(draftRestoredAt.formatted(date: .omitted, time: .shortened)) 自动保存）")
                            .font(.system(size: 11))
                            .foregroundStyle(pal.secondary)
                        chip(pal, "放弃草稿") { discardEdits() }
                        Spacer(minLength: 0)
                    }
                }
                if exportFailed {
                    Text("导出失败：未保存改动与草稿仍保留，请重试")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(pal.danger)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        Text("\(state.notes.count) 音符 · \(state.channels.count) 通道")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(pal.secondary)
                            .fixedSize()
                        chip(pal, "全部通道", filled: channelFilter == nil) {
                            channelFilter = nil
                        }
                        ForEach(state.channels, id: \.self) { channel in
                            chip(pal, channelLabel(channel),
                                 filled: channelFilter == channel) {
                                channelFilter = channelFilter == channel
                                    ? nil : channel
                            }
                        }
                        if exportedOnce && !state.isDirty {
                            Text("已生成新 MIDI")
                                .font(.system(size: 11))
                                .foregroundStyle(pal.secondary)
                                .fixedSize()
                        }
                    }
                }
            }

            // 卷帘拍平直达：无编号头、无套卡边框
            VStack(alignment: .leading, spacing: 8) {
                rollHeader(pal, document, layout)
                MidiEditorPianoRoll(
                    notes: visibleNotes,
                    selectedID: state.selectedID,
                    document: document,
                    viewStartTick: viewStartTick,
                    visibleTicks: document.ticksPerBar * visibleBars,
                    cursorTick: cursorTick,
                    cursorPitch: cursorPitch,
                    height: layout.rollHeight,
                    gutter: layout.gutter,
                    pal: pal,
                    onTapNote: { state.select($0.id) },
                    onTapEmpty: { tick, pitch in
                        cursorTick = tick
                        cursorPitch = pitch
                        state.select(nil)
                    },
                    onLongPressEmpty: { tick, pitch in
                        cursorTick = tick
                        cursorPitch = pitch
                        state.addNote(startTick: tick, pitch: pitch,
                                      channel: addChannel)
                    })
            }

            Divider().opacity(0.35)
            VStack(alignment: .leading, spacing: 8) {
                Text("音符检查器")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(pal.text)
                if let selected {
                    Text("\(MidiPitchNames.name(selected.pitch))（\(selected.pitch)）· 通道 \(selected.channel + 1) · \(barBeat(document, selected.startTick)) · 时值 \(duration(document, selected.durationTicks)) · 力度 \(selected.velocity)")
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(pal.text)
                        .keyText()
                        .lineLimit(layout.compactPhone ? 2 : 1)
                } else {
                    Text("未选中 · 光标 \(MidiPitchNames.name(cursorPitch)) @ \(barBeat(document, cursorTick)) · 通道 \(addChannel + 1)")
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(pal.secondary)
                        .keyText()
                        .lineLimit(layout.compactPhone ? 2 : 1)
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        let has = selected != nil
                        chip(pal, "音高 −12", enabled: has) {
                            state.transposeSelected(-12)
                        }
                        chip(pal, "−1", enabled: has) {
                            state.transposeSelected(-1)
                        }
                        chip(pal, "＋1", enabled: has) {
                            state.transposeSelected(1)
                        }
                        chip(pal, "＋12", enabled: has) {
                            state.transposeSelected(12)
                        }
                        chip(pal, "时值 ½", enabled: has) {
                            state.scaleSelectedDuration(numerator: 1,
                                                        denominator: 2)
                        }
                        chip(pal, "×2", enabled: has) {
                            state.scaleSelectedDuration(numerator: 2,
                                                        denominator: 1)
                        }
                        chip(pal, "−格", enabled: has) {
                            state.resizeSelected(
                                deltaTicks: -document.gridTicks)
                        }
                        chip(pal, "＋格", enabled: has) {
                            state.resizeSelected(
                                deltaTicks: document.gridTicks)
                        }
                        chip(pal, "◀ 移", enabled: has) {
                            state.moveSelected(
                                deltaTicks: -document.gridTicks)
                        }
                        chip(pal, "移 ▶", enabled: has) {
                            state.moveSelected(
                                deltaTicks: document.gridTicks)
                        }
                        chip(pal, "复制", enabled: has) {
                            if state.duplicateSelected(),
                               let note = state.selectedNote {
                                ensureVisible(note.startTick, document)
                            }
                        }
                        chip(pal, "删除", enabled: has, danger: true) {
                            state.deleteSelected()
                        }
                        chip(pal, "＋ 加音", filled: true) {
                            state.addNote(startTick: cursorTick,
                                          pitch: cursorPitch,
                                          channel: addChannel)
                            ensureVisible(cursorTick, document)
                        }
                    }
                }
            }

            Divider().opacity(0.35)
            VStack(alignment: .leading, spacing: 8) {
                Text("音符列表（本页 \(visibleNotes.count)）")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(pal.text)
                if visibleNotes.isEmpty {
                    Text("暂无音符：在卷帘长按空白，或点「＋ 加音」")
                        .font(.system(size: 12))
                        .foregroundStyle(pal.secondary)
                } else {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(visibleNotes.prefix(300)
                                        .enumerated()),
                                id: \.element.id) { index, note in
                            noteRow(pal, document, index, note,
                                        compact: layout.compactPhone)
                        }
                    }
                    if visibleNotes.count > 300 {
                        Text("本页仅列前 300 个，放大卷帘或按通道过滤查看其余。")
                            .font(.system(size: 11))
                            .foregroundStyle(pal.secondary)
                    }
                }
            }
        }
        .padding(.horizontal, layout.pagePadding)
        .padding(.top, layout.pagePadding)
        .padding(.bottom, layout.bottomPadding)
        .frame(maxWidth: .infinity, alignment: .top)
        }
        .frame(width: geo.size.width, height: geo.size.height)
        // 分档切换（旋转/改窗跨档）走现有动画闸门：
        // 减弱动态或优雅动画关时瞬时切换。
        .animation(UI2Motion.resolve(
            reduceMotion: reduceMotion,
            .snappy(duration: 0.25)), value: layout.tierKey)
        }
        .confirmationDialog("有未保存改动", isPresented: $showCloseConfirm,
                            titleVisibility: .visible) {
            Button("导出保存") {
                if performExport() { onClose?() }
            }
            Button("放弃改动", role: .destructive) {
                discardEdits()
                onClose?()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("关闭编辑器前如何处理未导出的改动？草稿已自动保存，放弃将删除草稿。")
        }
        .onAppear {
            let session = state
            let exportTitle = title
            let exportSongID = songID
            let exportHandler = onExport
            onRegisterActions?(songID, MidiEditorActions(
                isDirty: { session.isDirty },
                export: {
                    Self.export(state: session, title: exportTitle,
                                songID: exportSongID,
                                onExport: exportHandler)
                },
                discard: {
                    MidiEditorDraftStore.clear(songID: exportSongID)
                    session.discardEdits()
                }))
        }
        .onDisappear {
            draftWork?.cancel()
            flushDraft()
            onRegisterActions?(songID, nil)
        }
        .onChange(of: state.notes) { _, _ in
            exportFailed = false
            scheduleDraftSave()
        }
    }

    /// 工具行单行：曲名/未保存/撤销/重做/导出/关闭。
    @ViewBuilder
    private func toolHeader(_ pal: Palette,
                            _ layout: LayoutMetrics) -> some View {
        // 单行工具栏：曲名截断让位，撤销/重做/导出/
        // 关闭恒同行，不再两行堆高挤卷帘。
        HStack(spacing: 6) {
            titleLabel(pal)
            dirtyBadge(pal)
            editChips(pal, expandExport: false)
            if onClose != nil {
                chip(pal, "关闭") { requestClose() }
            }
        }
    }

    private func titleLabel(_ pal: Palette) -> some View {
        Text(title)
            .font(.system(size: 14, weight: .bold))
            .foregroundStyle(pal.text)
            .keyText()
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func dirtyBadge(_ pal: Palette) -> some View {
        if state.isDirty {
            Circle().fill(pal.green)
                .frame(width: 6, height: 6)
            Text("未保存")
                .font(.system(size: 11))
                .foregroundStyle(pal.secondary)
                .fixedSize()
        }
    }

    @ViewBuilder
    private func editChips(_ pal: Palette,
                           expandExport: Bool) -> some View {
        chip(pal, "撤销", enabled: state.canUndo) {
            state.undo()
        }
        chip(pal, "重做", enabled: state.canRedo) {
            state.redo()
        }
        chip(pal, "导出保存", filled: true,
             expand: expandExport) {
            performExport()
        }
    }

    /// 卷帘头单行：翻页/缩放控件，提示收进无障碍。
    @ViewBuilder
    private func rollHeader(_ pal: Palette,
                            _ document: MidiEditorDocument,
                            _ layout: LayoutMetrics) -> some View {
        // 单行控件：提示不再独占一行，收进无障碍说明。
        HStack(spacing: 6) {
            rollControls(pal, document,
                         spread: layout.compactPhone)
        }
        .accessibilityElement(children: .contain)
        .accessibilityHint("点选音符，点空白设光标，长按空白加音")
    }

    @ViewBuilder
    private func rollControls(_ pal: Palette,
                              _ document: MidiEditorDocument,
                              spread: Bool) -> some View {
        chip(pal, "◀ 小节") {
            viewStartTick = max(
                0, viewStartTick - document.ticksPerBar)
        }
        chip(pal, "小节 ▶") {
            // 不许无限往后翻到空白：最多到末音后一小节
            let maxStart = max(
                0, state.cachedMaxEndTick
                    / document.ticksPerBar
                    * document.ticksPerBar)
            viewStartTick = min(
                maxStart,
                viewStartTick + document.ticksPerBar)
        }
        if spread {
            Spacer(minLength: 4)
        }
        chip(pal, "−") { visibleBars = min(16, visibleBars * 2) }
        Text("\(visibleBars) 小节")
            .font(.system(size: 11, design: .monospaced))
            .foregroundStyle(pal.secondary)
            .fixedSize()
        chip(pal, "＋") { visibleBars = max(1, visibleBars / 2) }
    }

    /// 音符行：窄屏隐藏序号列、通道/力度缩写
    /// （CHn / vn），主列（音高/位置/时值）不挤压
    /// 不溢出；完整信息走无障碍标签。宽屏原样。
    private func noteRow(_ pal: Palette, _ document: MidiEditorDocument,
                         _ index: Int, _ note: EditableNote,
                         compact: Bool) -> some View {
        let isSelected = note.id == state.selectedID
        return Button {
            state.select(note.id)
            ensureVisible(note.startTick, document)
        } label: {
            HStack(spacing: compact ? 6 : 8) {
                if isSelected {
                    Circle().fill(pal.green).frame(width: 6, height: 6)
                } else {
                    Spacer().frame(width: 6)
                }
                if !compact {
                    Text(String(format: "%04d", index + 1))
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(pal.faint)
                }
                Text(MidiPitchNames.name(note.pitch))
                    .font(.system(size: 13,
                                  weight: isSelected ? .bold : .medium))
                    .foregroundStyle(pal.text)
                    .lineLimit(1)
                    .frame(width: compact ? 38 : 44,
                           alignment: .leading)
                Text(compact ? "CH\(note.channel + 1)"
                             : "通道 \(note.channel + 1)")
                    .font(.system(size: 11))
                    .foregroundStyle(pal.secondary)
                    .lineLimit(1)
                    .fixedSize()
                Text(barBeat(document, note.startTick))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(pal.secondary)
                    .lineLimit(1)
                    .fixedSize()
                Spacer(minLength: 4)
                Text(duration(document, note.durationTicks))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(pal.secondary)
                    .lineLimit(1)
                    .fixedSize()
                Text(compact ? "v\(note.velocity)"
                             : "力度 \(note.velocity)")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(pal.faint)
                    .lineLimit(1)
                    .fixedSize()
            }
            .padding(.horizontal, compact ? 6 : 8)
            .padding(.vertical, compact ? 9 : 6)
            .background(isSelected ? pal.greenSoft : Color.clear,
                        in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(
            "音符 \(index + 1)，\(MidiPitchNames.name(note.pitch))，通道 \(note.channel + 1)，\(barBeat(document, note.startTick))，时值 \(duration(document, note.durationTicks))，力度 \(note.velocity)")
    }

    /// 玻璃胶囊小按钮（filled = accent 主操作，同安卓 EditorChip）。
    /// 触控高统一 36（原 30 太小）；expand 时胶囊
    /// 伸展吃满行内余宽（窄屏导出主操作用）。
    private func chip(_ pal: Palette, _ label: String,
                      enabled: Bool = true, filled: Bool = false,
                      danger: Bool = false, expand: Bool = false,
                      action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 12,
                              weight: filled ? .semibold : .medium))
                .foregroundStyle(
                    !enabled ? pal.faint
                        : filled ? pal.onAccent
                        : danger ? pal.danger : pal.text)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 10)
                .frame(maxWidth: expand ? .infinity : nil,
                       minHeight: 36)
                .background(filled ? pal.accent : pal.glassFill,
                            in: Capsule())
                .overlay(Capsule().stroke(
                    LinearGradient(
                        colors: [pal.glassHighlight, .clear],
                        startPoint: .top, endPoint: .bottom),
                    lineWidth: 1))
                .contentShape(Capsule())
        }
        .buttonStyle(PressScaleButtonStyle())
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.55)
    }

    private func channelLabel(_ channel: Int) -> String {
        if channel == 9 { return "10 鼓组" }
        let program = state.document.programs[channel] ?? 0
        return "\(channel + 1) \(CoreGMNames.name(forProgram: program))"
    }

    private func ensureVisible(_ tick: Int, _ document: MidiEditorDocument) {
        let span = document.ticksPerBar * visibleBars
        if tick < viewStartTick || tick >= viewStartTick + span {
            viewStartTick = max(0, tick - document.ticksPerBar)
        }
    }

    /// 小节.拍（均从 1 起）显示。
    private func barBeat(_ document: MidiEditorDocument,
                         _ tick: Int) -> String {
        let safe = max(0, tick)
        let bar = safe / document.ticksPerBar + 1
        let beat = (safe % document.ticksPerBar) / document.ticksPerBeat + 1
        return "\(bar).\(beat)"
    }

    /// 时值以拍为单位显示（整数拍不带小数）。
    private func duration(_ document: MidiEditorDocument,
                          _ ticks: Int) -> String {
        let beats = Double(ticks) / Double(document.ticksPerBeat)
        if abs(beats - beats.rounded()) < 0.01 {
            return "\(Int(beats.rounded())) 拍"
        }
        return String(format: "%.2f 拍", beats)
    }
}

/// 卷帘画布：黑键行底纹 + 小节/拍网格 + 音符块 + 加音光标。
/// 点按/长按用一个 DragGesture(minimumDistance: 0) 按时长区分，
/// 避免 Tap/LongPress 两手势互相抢占。
private struct MidiEditorPianoRoll: View {
    let notes: [EditableNote]
    let selectedID: Int?
    let document: MidiEditorDocument
    let viewStartTick: Int
    let visibleTicks: Int
    let cursorTick: Int
    let cursorPitch: Int
    /// 画布高/标签槽宽由编辑器按容器分档传入
    /// （默认原 240/36，宽屏不回退）。
    var height: CGFloat = 240
    var gutter: CGFloat = 36
    let pal: Palette
    let onTapNote: (EditableNote) -> Void
    let onTapEmpty: (Int, Int) -> Void
    let onLongPressEmpty: (Int, Int) -> Void

    @State private var pressBegan: Date?

    var body: some View {
        let (pitchLo, pitchHi) = pitchRange
        let rows = pitchHi - pitchLo + 1
        let viewEndTick = viewStartTick + visibleTicks

        GeometryReader { geo in
            Canvas { context, size in
                let rollWidth = max(1, size.width - gutter)
                let rowHeight = size.height / CGFloat(rows)
                func xOf(_ tick: Int) -> CGFloat {
                    gutter + CGFloat(tick - viewStartTick)
                        / CGFloat(visibleTicks) * rollWidth
                }
                func yOf(_ pitch: Int) -> CGFloat {
                    CGFloat(pitchHi - pitch) * rowHeight
                }

                // 黑键行底纹 + C 行标签
                for pitch in pitchLo...pitchHi {
                    let y = yOf(pitch)
                    if MidiPitchNames.isBlackKey(pitch) {
                        context.fill(
                            Path(CGRect(x: gutter, y: y,
                                        width: rollWidth,
                                        height: rowHeight)),
                            with: .color(pal.blackKeyRow))
                    }
                    if pitch % 12 == 0 {
                        context.draw(
                            Text(MidiPitchNames.name(pitch))
                                .font(.system(size: 10))
                                .foregroundColor(pal.keyLabel),
                            at: CGPoint(x: 4, y: y + rowHeight / 2),
                            anchor: .leading)
                        var line = Path()
                        line.move(to: CGPoint(x: gutter,
                                              y: y + rowHeight))
                        line.addLine(to: CGPoint(x: size.width,
                                                 y: y + rowHeight))
                        context.stroke(line, with: .color(pal.grid),
                                       lineWidth: 1)
                    }
                }
                // 纵网格：拍线浅、小节线深
                var tick = (viewStartTick / document.ticksPerBeat)
                    * document.ticksPerBeat
                while tick <= viewEndTick {
                    if tick >= viewStartTick {
                        let isBar = tick % document.ticksPerBar == 0
                        var line = Path()
                        line.move(to: CGPoint(x: xOf(tick), y: 0))
                        line.addLine(to: CGPoint(x: xOf(tick),
                                                 y: size.height))
                        context.stroke(
                            line,
                            with: .color(isBar ? pal.gridBar : pal.grid),
                            lineWidth: isBar ? 1.5 : 1)
                    }
                    tick += document.ticksPerBeat
                }
                // 音符块（只画窗口内；灰度随力度，选中 accent 填充）
                for note in notes
                where note.endTick > viewStartTick
                    && note.startTick < viewEndTick
                    && note.pitch >= pitchLo && note.pitch <= pitchHi {
                    let x1 = max(gutter, xOf(note.startTick))
                    let x2 = min(size.width, xOf(note.endTick))
                    let rect = CGRect(
                        x: x1, y: yOf(note.pitch) + 1,
                        width: max(3, x2 - x1 - 1),
                        height: max(3, rowHeight - 2))
                    let fill = note.id == selectedID
                        ? pal.accent
                        : pal.secondary.opacity(
                            0.45 + 0.5 * Double(note.velocity) / 127)
                    context.fill(
                        Path(roundedRect: rect, cornerRadius: 3),
                        with: .color(fill))
                }
                // 加音光标：一格宽描边框
                if cursorTick >= viewStartTick, cursorTick < viewEndTick,
                   cursorPitch >= pitchLo, cursorPitch <= pitchHi {
                    let rect = CGRect(
                        x: xOf(cursorTick), y: yOf(cursorPitch) + 1,
                        width: max(3, xOf(cursorTick + document.gridTicks)
                                   - xOf(cursorTick) - 1),
                        height: max(3, rowHeight - 2))
                    context.stroke(
                        Path(roundedRect: rect, cornerRadius: 3),
                        with: .color(pal.green), lineWidth: 1.5)
                }
            }
            .background(pal.laneBG)
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14)
                .stroke(LinearGradient(
                    colors: [pal.glassHighlight, .clear],
                    startPoint: .top, endPoint: .bottom), lineWidth: 1))
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        if pressBegan == nil { pressBegan = Date() }
                    }
                    .onEnded { value in
                        let held = pressBegan.map {
                            Date().timeIntervalSince($0)
                        } ?? 0
                        pressBegan = nil
                        let moved = hypot(value.translation.width,
                                          value.translation.height)
                        guard moved < 12,
                              value.startLocation.x >= gutter else { return }
                        let size = geo.size
                        let rollWidth = max(1, size.width - gutter)
                        let frac = (value.startLocation.x - gutter)
                            / rollWidth
                        let tick = viewStartTick
                            + Int((Double(frac)
                                   * Double(visibleTicks)).rounded())
                        let row = min(rows - 1, max(0,
                            Int(value.startLocation.y
                                / max(1, size.height) * CGFloat(rows))))
                        let pitch = pitchHi - row
                        let hit = notes
                            .filter {
                                $0.pitch == pitch
                                    && tick >= $0.startTick
                                    && tick < $0.endTick
                            }
                            .min { $0.durationTicks < $1.durationTicks }
                        if let hit {
                            onTapNote(hit)
                        } else if held >= 0.45 {
                            onLongPressEmpty(snap(tick), pitch)
                        } else {
                            onTapEmpty(snap(tick), pitch)
                        }
                    })
        }
        .frame(height: height)
    }

    /// 纵轴：音符范围外扩，至少两个八度；无音符时 C3...C5。
    private var pitchRange: (Int, Int) {
        guard let minPitch = notes.map(\.pitch).min(),
              let maxPitch = notes.map(\.pitch).max() else {
            return (48, 72)
        }
        // 以音符范围中点为中心对称外扩：旧版以光标
        // (默认 C4) 为中心截 37 行，低音曲音符全沉底、
        // 高音曲被裁。现音符恒居中铺满纵轴。
        let center = (minPitch + maxPitch) / 2
        let half = min(18, max(12, (maxPitch - minPitch) / 2 + 2))
        var lo = center - half
        var hi = lo + half * 2
        if lo < 0 { hi -= lo; lo = 0 }
        if hi > 127 { lo -= hi - 127; hi = 127 }
        lo = max(0, lo); hi = min(127, hi)
        return (max(0, lo), min(127, hi))
    }

    private func snap(_ tick: Int) -> Int {
        let grid = document.gridTicks
        return max(0, Int((Double(tick) / Double(grid)).rounded()) * grid)
    }
}
