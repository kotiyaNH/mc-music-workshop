import Foundation
import SwiftUI
import UIKit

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
/// 含标题 meta/首个拍号/速度图/每通道首个 program
/// 与默认控制器快照）。
/// 原曲的 CC 曲线、bank（CC0/32）、弯音、歌词、调号、
/// SysEx 不保留（编辑器只编辑音符层）；拍号分子钳到
/// 16，SMPTE 曲转 PPQ 480 且只留起始速度。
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
    /// 源曲是否 SMPTE 分辨率（导出警告如实说明用）：
    /// SMPTE 曲 tick 已按起始 BPM 换算成 PPQ 480，
    /// 速度变化不保留。
    var sourceWasSMPTE: Bool = false

    var ticksPerBeat: Int { max(1, division * 4 / max(1, beatUnit)) }
    var ticksPerBar: Int { max(1, ticksPerBeat * max(1, beatsPerBar)) }
    /// 编辑网格：十六分音符。
    var gridTicks: Int { max(1, ticksPerBeat / 4) }
    var endTick: Int { notes.map(\.endTick).max() ?? 0 }

    /// tick -> 秒（按速度图积分；播放头定位用）。
    func seconds(atTick tick: Int) -> Double {
        let sorted = tempos.sorted { $0.tick < $1.tick }
        var seconds = 0.0
        var lastTick = 0
        var lastMPQ = 500_000
        for tempo in sorted {
            let t = max(0, tempo.tick)
            if t >= tick { break }
            if t > lastTick {
                seconds += Double(t - lastTick)
                    * Double(lastMPQ) / 1_000_000.0
                    / Double(max(1, division))
                lastTick = t
            }
            lastMPQ = max(1, tempo.microsPerQuarter)
        }
        if tick > lastTick {
            seconds += Double(tick - lastTick)
                * Double(lastMPQ) / 1_000_000.0
                / Double(max(1, division))
        }
        return seconds
    }

    /// 秒 -> tick（seconds(atTick:) 的逆；播放头用，
    /// SMPTE 源曲为近似换算）。
    func tick(atSeconds seconds: Double) -> Int {
        guard seconds > 0 else { return 0 }
        let sorted = tempos.sorted { $0.tick < $1.tick }
        var elapsed = 0.0
        var lastTick = 0
        var lastMPQ = 500_000
        for tempo in sorted {
            let t = max(0, tempo.tick)
            if t > lastTick {
                let span = Double(t - lastTick)
                    * Double(lastMPQ) / 1_000_000.0
                    / Double(max(1, division))
                if elapsed + span >= seconds {
                    let spt = Double(lastMPQ) / 1_000_000.0
                        / Double(max(1, division))
                    return lastTick
                        + Int(((seconds - elapsed) / spt).rounded())
                }
                elapsed += span
                lastTick = t
            }
            lastMPQ = max(1, tempo.microsPerQuarter)
        }
        guard seconds.isFinite else { return 0 }
        let spt = Double(lastMPQ) / 1_000_000.0
            / Double(max(1, division))
        guard spt > 0 else { return lastTick }
        let delta = ((seconds - elapsed) / spt).rounded()
        guard delta.isFinite else { return lastTick }
        let clamped = min(Double(Int.max - max(0, lastTick)),
                          max(Double(-lastTick), delta))
        return lastTick + Int(clamped)
    }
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
    /// 源曲内容指纹（打开时原曲音符哈希）：同 songID
    /// 换了文件（删后重导同名等）指纹不符不恢复，
    /// 防草稿串到另一首曲。旧草稿无此字段为 nil，
    /// 按旧口径（仅 division）兼容恢复。
    var fingerprint: String? = nil
}

enum MidiEditorDraftStore {
    /// 串行 IO 队列：保存/清除/加载全部排队执行，
    /// 后台大草稿写盘不再与 clear 竞态复活（旧版
    /// detached 写 + 同步删，删完旧写落盘草稿复活）。
    private static let ioQueue = DispatchQueue(
        label: "midi.editor.draft", qos: .utility)
    /// 每曲代际号（generationLock 保护，调用线程
    /// 同步自增不堵 IO 队列）：每次 save/clear 自增，
    /// 排队中的旧 save 执行时见代际已变直接丢弃，
    /// 双保险防复活/防旧草稿覆盖新草稿。
    private static var generations: [String: Int] = [:]
    private static let generationLock = NSLock()
    private static func nextGeneration(_ songID: String) -> Int {
        generationLock.lock()
        defer { generationLock.unlock() }
        let next = (generations[songID] ?? 0) + 1
        generations[songID] = next
        return next
    }
    private static func isCurrent(_ generation: Int,
                                  songID: String) -> Bool {
        generationLock.lock()
        defer { generationLock.unlock() }
        return generations[songID] == generation
    }
    /// 加载缓存：View init 随父级 body 反复执行，按文件
    /// 修改时间判新鲜，避免每帧读盘解码。旧版无上限：
    /// 每打开一首带草稿的曲就把整份草稿（黑 MIDI
    /// 数万音符）常驻内存，永不淘汰。封顶 4 份 FIFO；
    /// 锁保护（clear/migrate 的调用线程不全是主线程）。
    private static var loadCache:
        [String: (mtime: Date, draft: MidiEditorDraft?)] = [:]
    private static var loadCacheOrder: [String] = []
    private static let loadCacheLock = NSLock()
    private static let loadCacheCap = 4

    private static func cachedDraft(
        songID: String, mtime: Date) -> MidiEditorDraft?? {
        loadCacheLock.lock()
        defer { loadCacheLock.unlock() }
        guard let cached = loadCache[songID],
              cached.mtime == mtime else { return nil }
        return cached.draft
    }

    private static func storeCachedDraft(
        songID: String, mtime: Date?,
        draft: MidiEditorDraft?) {
        loadCacheLock.lock()
        defer { loadCacheLock.unlock() }
        guard let mtime else {
            loadCache.removeValue(forKey: songID)
            loadCacheOrder.removeAll { $0 == songID }
            return
        }
        if loadCache[songID] == nil {
            loadCacheOrder.append(songID)
        }
        loadCache[songID] = (mtime: mtime, draft: draft)
        while loadCacheOrder.count > loadCacheCap {
            loadCache.removeValue(
                forKey: loadCacheOrder.removeFirst())
        }
    }

    private static func invalidateCachedDraft(
        songID: String) {
        loadCacheLock.lock()
        loadCache.removeValue(forKey: songID)
        loadCacheOrder.removeAll { $0 == songID }
        loadCacheLock.unlock()
    }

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
        let generation = nextGeneration(draft.songID)
        ioQueue.async {
            // 已被更新的 save/clear 取代：丢弃不写
            guard isCurrent(generation, songID: draft.songID)
            else { return }
            // 编码+写盘都在串行队列：大曲不卡主线程，
            // 顺序与 clear/load 严格一致
            write(draft, to: url)
            invalidateCachedDraft(songID: draft.songID)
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
        if let mtime,
           let cached = cachedDraft(songID: songID,
                                    mtime: mtime) {
            return cached
        }
        // 排在未完成的 save/clear 之后读，读到的
        // 恒为最新状态，不读到半路/已删的草稿
        let draft = ioQueue.sync { () -> MidiEditorDraft? in
            guard let data = try? Data(contentsOf: url) else {
                return nil
            }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            guard let decoded = try? decoder.decode(
                    MidiEditorDraft.self, from: data),
                  decoded.songID == songID else { return nil }
            return decoded
        }
        let freshMtime = (try? FileManager.default
            .attributesOfItem(atPath: url.path))?[
            .modificationDate] as? Date
        storeCachedDraft(songID: songID, mtime: freshMtime,
                         draft: draft)
        return draft
    }

    static func clear(songID: String) {
        invalidateCachedDraft(songID: songID)
        guard let url = fileURL(songID: songID) else { return }
        // 同步排队执行：返回时文件已删且代际已自增，
        // 之前排队的 save 不可能在删除后复活草稿
        _ = nextGeneration(songID)
        ioQueue.sync {
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// 曲目重命名时迁移草稿：草稿按 songID 存，
    /// 重命名换 id 后旧草稿成孤儿、编辑改动看似
    /// 丢失。串行队列内读旧写新删旧（.atomic 写
    /// 自带唯一临时文件，并发写不撞同 tmp）；
    /// 新 id 已有草稿时保留较新的一份内容。
    /// 双代际自增防排队 save 复活。
    static func migrate(from oldID: String, to newID: String,
                        title: String) {
        guard !oldID.isEmpty, !newID.isEmpty, oldID != newID,
              let oldURL = fileURL(songID: oldID),
              let newURL = fileURL(songID: newID) else { return }
        invalidateCachedDraft(songID: oldID)
        invalidateCachedDraft(songID: newID)
        _ = nextGeneration(oldID)
        _ = nextGeneration(newID)
        ioQueue.sync {
            defer {
                try? FileManager.default.removeItem(at: oldURL)
            }
            // 两份都存在时保留修改时间较新的一份：
            // 新 id 的草稿可能是占名旧曲的残留
            // （回收站恢复改序号名场景），无条件
            // 保留新份会丢恢复曲自己的草稿；旧份
            // 较新则覆盖新份，旧文件照常移除。
            if FileManager.default.fileExists(
                atPath: newURL.path) {
                let oldMtime = (try? oldURL.resourceValues(
                    forKeys: [.contentModificationDateKey])
                    .contentModificationDate) ?? .distantPast
                let newMtime = (try? newURL.resourceValues(
                    forKeys: [.contentModificationDateKey])
                    .contentModificationDate) ?? .distantPast
                guard oldMtime > newMtime else { return }
            }
            guard let data = try? Data(contentsOf: oldURL)
            else { return }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            guard let draft = try? decoder.decode(
                    MidiEditorDraft.self, from: data),
                  draft.songID == oldID else { return }
            write(MidiEditorDraft(
                songID: newID, title: title,
                savedAt: draft.savedAt,
                division: draft.division, notes: draft.notes,
                fingerprint: draft.fingerprint), to: newURL)
        }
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
    /// 编辑代际：每次音符变更自增。后台导出以
    /// 快照代际为基准，导出期间的改动不被
    /// markExported/清草稿吞掉（见 markExported）。
    private(set) var editRevision = 0
    /// 导出序号：并发导出（后台大曲+父级拦截
    /// 同步导出）后完成者不得把 dirty 基准
    /// 倒退回旧快照。
    private var exportSequence = 0
    private var markedExportSequence = 0
    /// 导出纪元：放弃改动/恢复草稿时自增。后台
    /// 导出在途期间用户放弃改动，导出完成不得再
    /// 把已放弃的快照导入曲库、更不得把草稿
    /// 复活（旧版 markExported 把放弃的快照设为
    /// 基准，flushDraft 随即写回草稿）。
    private(set) var exportEpoch = 0
    /// max-end 线段树（叶子=endTick）：窗口查询
    /// 剪掉整段已结束的音符，不再按全局最长音
    /// 回看（一首全曲长音让每帧窗口扫全曲）。
    private var endTree: [Int] = []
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

    /// 撤销上限按打开时曲目大小定死（init 固定）：
    /// 大曲 20 份、小曲 100 份。旧版随当前音符数
    /// 动态算，跨 20000 阈值时上限 100->20 跳变，
    /// 一次 commit 砍掉大半撤销历史。
    let maxUndo: Int
    /// 源曲内容指纹（草稿身份校验，见 MidiEditorDraft）。
    let sourceFingerprint: String
    /// SMPTE 曲目重建 tick 用的固定 PPQ（与安卓 EDITOR_PPQ 一致）。
    static let editorPPQ = 480

    init(document: MidiEditorDocument) {
        self.document = document
        let sorted = Self.sortNotes(document.notes)
        self.notes = sorted
        self.initialNotes = sorted
        self.maxUndo = sorted.count > 20000 ? 20 : 100
        self.sourceFingerprint = Self.fingerprint(
            notes: sorted, division: document.division)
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
        // 线段树随缓存一并重建（同为 O(n) 一趟量级）
        if notes.isEmpty {
            endTree = []
        } else {
            var size = 1
            while size < notes.count { size <<= 1 }
            var tree = [Int](repeating: Int.min, count: size * 2)
            for (index, note) in notes.enumerated() {
                tree[size + index] = note.endTick
            }
            var node = size - 1
            while node >= 1 {
                tree[node] = max(tree[node * 2],
                                 tree[node * 2 + 1])
                node -= 1
            }
            endTree = tree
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

    /// 开始一次导出：返回序号，配合快照音符在
    /// 成功后 markExported(snapshot:token:)。
    func beginExport() -> Int {
        exportSequence += 1
        return exportSequence
    }

    /// 导出成功后调用：dirty 基准前移到本次导出
    /// 的快照（不是当前 notes）——后台导出期间
    /// 用户继续编辑的改动仍为 dirty、草稿保留，
    /// 不被无条件 markExported 吞掉。旧序号
    /// （并发导出后完成）不倒退基准。
    /// 返回当前 notes 是否与快照一致（一致才可
    /// 清草稿/关窗）。
    @discardableResult
    func markExported(snapshot: [EditableNote],
                      token: Int) -> Bool {
        if token >= markedExportSequence {
            markedExportSequence = token
            exportedNotes = snapshot
            cachedDirty = notes != snapshot
        }
        return notes == snapshot
    }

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
        editRevision += 1
        exportEpoch += 1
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
        editRevision += 1
        exportEpoch += 1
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
        // startTick < end 的上界（二分）
        var lo = 0
        var hi = notes.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if notes[mid].startTick < end { lo = mid + 1 }
            else { hi = mid }
        }
        let startBound = lo
        var result: [EditableNote] = []
        guard startBound > 0 else { return result }
        guard endTree.count >= 2 else {
            for index in 0..<startBound
            where notes[index].endTick > start {
                let note = notes[index]
                if channel == nil || note.channel == channel {
                    result.append(note)
                }
            }
            return result
        }
        // 线段树 DFS（左先于右保 startTick 升序）：
        // 整段 max-end ≤ start 直接剪掉，长音回看
        // 不再随全局最长音扫回曲首。
        let size = endTree.count / 2
        var stack: [(node: Int, l: Int, r: Int)] = [(1, 0, size)]
        while let (node, l, r) = stack.popLast() {
            if l >= startBound || endTree[node] <= start {
                continue
            }
            if r - l == 1 {
                if l < notes.count {
                    let note = notes[l]
                    if channel == nil
                        || note.channel == channel {
                        result.append(note)
                    }
                }
                continue
            }
            let mid = (l + r) / 2
            stack.append((node * 2 + 1, mid, r))
            stack.append((node * 2, l, mid))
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
        guard let note = selectedNote,
              let index = indexByID[note.id] else { return false }
        var next = notes
        next.remove(at: index)
        commitPresorted(next)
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
        // 二分插入保序，不全量重排（大曲每加一音
        // 全 sort 是 E7 卡顿源之一）
        var next = notes
        next.insert(note, at: Self.insertionIndex(of: note, in: next))
        commitPresorted(next)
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

    /// 撤销/重做栈字节封顶：整表快照按
    /// count×stride 估算（COW 共享时实际更小，
    /// 估算偏保守），双栈合计 ≤64MB。50 万音符
    /// 一份约 24MB，旧版 20 份必爆内存被杀；
    /// 现大曲自动只留最近 2-3 份、小曲仍 100 份。
    /// 增量 diff 记录后置（需重构变更模型，
    /// 字节封顶先止血）。
    static let maxUndoBytes = 64 * 1024 * 1024

    private func stackBytes(_ stack: [[EditableNote]]) -> Int {
        stack.reduce(0) {
            $0 + $1.count * MemoryLayout<EditableNote>.stride
        }
    }

    private func trimUndoStacks() {
        while undoStack.count > maxUndo { undoStack.removeFirst() }
        // 至少保留最近一份撤销（单份超限也留，
        // 否则大曲一次编辑即无撤销可用）
        while undoStack.count > 1,
              stackBytes(undoStack) + stackBytes(redoStack)
                  > Self.maxUndoBytes {
            undoStack.removeFirst()
        }
        while redoStack.count > 1,
              stackBytes(undoStack) + stackBytes(redoStack)
                  > Self.maxUndoBytes {
            redoStack.removeFirst()
        }
    }

    @discardableResult
    func undo() -> Bool {
        guard let previous = undoStack.popLast() else { return false }
        redoStack.append(notes)
        notes = previous
        editRevision += 1
        trimUndoStacks()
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
        editRevision += 1
        trimUndoStacks()
        refreshCaches()
        keepSelectionValid()
        refreshUndoFlags()
        return true
    }

    /// 内容指纹：FNV-1a 哈希音符五元组+division，
    /// 同曲恒同、换文件必不同（碰撞概率可忽略）。
    static func fingerprint(notes: [EditableNote],
                            division: Int) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        func mix(_ value: Int) {
            var v = UInt64(bitPattern: Int64(value))
            for _ in 0..<8 {
                hash ^= v & 0xFF
                hash &*= 0x0000_0100_0000_01B3
                v >>= 8
            }
        }
        mix(division)
        mix(notes.count)
        for note in notes {
            mix(note.startTick)
            mix(note.endTick)
            mix(note.pitch)
            mix(note.channel)
            mix(note.velocity)
        }
        return String(hash, radix: 16)
    }

    /// 导出快照（值语义）：大曲导出挪后台线程组装
    /// 渲染时传这个，不跨线程碰 State 本体。
    func exportDocument() -> MidiEditorDocument {
        var doc = document
        doc.notes = notes
        return doc
    }

    static func exportData(document: MidiEditorDocument) -> Data {
        coreParsed(from: document)
            .renderSMF(options: CoreParsedMIDI.CoreRenderOptions())
    }

    /// 导出为新 MIDI 数据：编辑结果组装回 CoreParsedMIDI，
    /// 走 renderSMF 写出（标题 meta/拍号/速度图/program
    /// 保留，CC/bank/弯音/歌词不保留，见文件头）。
    func exportData() -> Data {
        Self.exportData(document: exportDocument())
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
            // 二分速度段：旧版每音符线性扫全部段，
            // 变速密集大曲导出 O(音符×速度段)。
            var lo = 0
            var hi = segments.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if segments[mid].tick <= tick {
                    lo = mid + 1
                } else { hi = mid }
            }
            let seg = segments[max(0, lo - 1)]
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
        // 通道音符数一趟计数：旧版每通道全表
        // filter，16 通道大曲导出扫 16 遍全表。
        var noteCounts: [Int: Int] = [:]
        for note in coreNotes {
            noteCounts[note.channel, default: 0] += 1
        }
        let channels = channelIDs.map { channel in
            CoreChannelInfo(
                channel: channel,
                program: min(127, max(0, doc.programs[channel] ?? 0)),
                noteCount: noteCounts[channel] ?? 0)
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
        guard let index = indexByID[updated.id] else { return false }
        var next = notes
        next.remove(at: index)
        next.insert(updated,
                    at: Self.insertionIndex(of: updated, in: next))
        commitPresorted(next)
        return true
    }

    /// 已保序的变更提交：入撤销栈后直接采用，
    /// 不再全量 sort（单音编辑大曲不卡）。
    private func commitPresorted(_ next: [EditableNote]) {
        undoStack.append(notes)
        redoStack.removeAll()
        notes = next
        editRevision += 1
        trimUndoStacks()
        refreshCaches()
        keepSelectionValid()
        refreshUndoFlags()
    }

    private static func insertionIndex(of note: EditableNote,
                                       in list: [EditableNote]) -> Int {
        var lo = 0
        var hi = list.count
        while lo < hi {
            let mid = (lo + hi) / 2
            let other = list[mid]
            if (other.startTick, other.channel, other.pitch, other.id)
                < (note.startTick, note.channel, note.pitch, note.id) {
                lo = mid + 1
            } else {
                hi = mid
            }
        }
        return lo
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
                        Int((60_000_000 / bpm).rounded()))))],
                sourceWasSMPTE: true))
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
            // 指纹不符 = 同 id 已换文件，草稿不串曲：
            // 不恢复并清掉，避免每次打开都误判
            if let fingerprint = draft.fingerprint,
               fingerprint != session.sourceFingerprint {
                MidiEditorDraftStore.clear(songID: songID)
            } else {
                session.applyDraft(draft.notes)
                session.draftRestoredAt = draft.savedAt
            }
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

// MARK: - UI：全屏编辑页（27.6.1 误删后恢复，页面推倒重做）

/// 干净全屏编辑页，真布局无手算预留：
/// 顶部工具栏一行（标题截断不挤按钮）→ 通道筛选
/// 与小节/音域/跟随一行横滚 → 卷帘吃满剩余空间
/// （maxHeight .infinity）→ 底部检查器可收起
/// （收起只剩一行把手，音符列表收进检查器内切换）。
/// 安全区口径（DesignTokens）：左右 dawMargin
/// 16（DAW 二级面口径，非全 App margin 24）、
/// 顶距安全区 topBarInset 8 横竖同档不缩放、
/// 底 padding 8（安全区
/// 内坐标，不再 physicalBottomPadding 负 padding
/// 压回物理底——编辑页是 fullScreenCover 且
/// 检查器把手行在最底，压回物理底会把把手行
/// 推进 home 指示条区）。横屏
/// （verticalSizeClass .compact）工具栏/检查器
/// 紧凑、检查器默认收起。
/// `onExport` 收到新 MIDI 数据与已消毒的建议文件名，
/// 落盘/入库由父级负责并返回是否成功；失败保留
/// dirty 与草稿（P0-2）。`songID` 为曲目稳定标识
/// （CoreTrack.id），草稿按它存取，父级须同时
/// `.id(songID)` 强制换歌重建（P0-1）。点卷帘音符
/// 选中，点空白设加音光标，长按空白直接加音。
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
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    /// 试听与播放头：engine.audition 点选/加音/移调
    /// 即时发声；播放头只在编辑曲=当前播放曲时显示。
    @EnvironmentObject private var engine: CorePlayer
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
    /// 播放头跟随开关：开时播放位置出窗自动翻页
    @State private var followPlayhead = true
    /// 纵轴中心音高（nil=全曲范围中心）；宽音域封顶
    /// 49 行时靠它上下滚动音域，范围外音符有提示
    /// 不静默消失（E2）。
    @State private var pitchCenter: Int?
    /// 音符列表已展开条数（超 300 可继续加载，D8）
    @State private var listLimit = Metrics.noteListPageSize
    /// 力度滑杆拖动预览值（松手才提交入撤销栈）
    @State private var velocityPreview: Double?
    /// 大曲后台导出进行中（防重复点/关窗竞态）
    @State private var exporting = false
    /// 检查器展开/收起（横屏首现默认收起，见 onAppear）
    @State private var inspectorExpanded = true
    /// 音符列表收进检查器内切换，默认不占高
    @State private var showNoteList = false

    /// 显示名消哈希（合并自旧 UI2 编辑器）：父级误传
    /// 原始哈希名也不露哈希串。
    private var displayTitle: String {
        if let stripped = CoreTitleFormatter
            .strippingHashPrefix(title) {
            return stripped
        }
        return CoreTitleFormatter.isHashName(title)
            ? "未命名曲目" : title
    }
    /// 编辑曲是否为当前播放曲（播放头/跟随前提）
    private var isPlayingSong: Bool {
        !songID.isEmpty && engine.currentTrack?.id == songID
    }
    /// 横屏矮高（iPhone 横屏 verticalSizeClass
    /// 为 .compact）：工具栏/检查器走紧凑档。
    private var isCompactHeight: Bool {
        verticalSizeClass == .compact
    }

    private enum Metrics {
        /// 大曲后台导出阈值（音符数）
        static let backgroundExportNoteThreshold = 2000
        /// 草稿防抖落盘延迟（秒）
        static let draftSaveDelay = 0.4
        /// 音符列表每页条数
        static let noteListPageSize = 300
        /// 纵轴窗口行数：至少/至多（E2）
        static let minPitchRows = 25
        static let maxPitchRows = 49
        /// 卷帘左侧音高标签槽（C 行标签约 20pt 宽）
        static let gutter: CGFloat = 32
        /// chip 触控高：常规/横屏紧凑
        static let chipHeight: CGFloat = 36
        static let chipHeightCompact: CGFloat = 30
        /// 检查器内音符列表高上限：竖屏/横屏。
        /// 170/84（旧 190/110 在矮屏把卷帘挤到
        /// 只剩一条、检查器自身反被压缩截断）。
        static let noteListMaxHeight: CGFloat = 170
        static let noteListMaxHeightCompact: CGFloat = 84
        /// 音符列表高下限：防压缩成一条缝，
        /// 空间不够时卷帘（弹性区）先让。
        static let noteListMinHeight: CGFloat = 96
        static let noteListMinHeightCompact: CGFloat = 56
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
        let ok = Self.export(state: state, title: displayTitle,
                             songID: songID, onExport: onExport)
        exportedOnce = ok || exportedOnce
        exportFailed = !ok
        if ok, !state.isDirty { state.draftRestoredAt = nil }
        return ok
    }

    /// UI 导出入口：大曲（>2000 音符）组装+渲染挪
    /// 后台，免主线程冻结数秒（E7）；小曲同步即时
    /// 回执。落盘回调恒回主线程（曲库导入）。
    /// 父级拦截的同步 export 动作仍走 performExport。
    private func performExportAsync(thenClose: Bool = false) {
        guard !exporting else { return }
        guard state.notes.count
                > Metrics.backgroundExportNoteThreshold else {
            if performExport(), thenClose, !state.isDirty {
                onClose?()
            }
            return
        }
        exporting = true
        // 快照基准：导出期间可继续编辑，成功后
        // 只把基准前移到快照，期间改动仍 dirty
        let epoch = state.exportEpoch
        let token = state.beginExport()
        let snapshot = state.exportDocument()
        let snapshotNotes = snapshot.notes
        let exportTitle = displayTitle
        let handler = onExport
        Task.detached(priority: .userInitiated) {
            let data = MidiEditorState.exportData(
                document: snapshot)
            await MainActor.run {
                exporting = false
                // 导出在途期间已放弃改动/恢复草稿：
                // 快照作废，不导入、不清草稿、不关窗。
                guard state.exportEpoch == epoch else {
                    return
                }
                let ok = handler(data, MidiExportFileName
                    .suggestedName(title: exportTitle))
                exportedOnce = ok || exportedOnce
                exportFailed = !ok
                if ok {
                    let unchanged = state.markExported(
                        snapshot: snapshotNotes, token: token)
                    if unchanged {
                        MidiEditorDraftStore.clear(songID: songID)
                        state.draftRestoredAt = nil
                        if thenClose { onClose?() }
                    } else {
                        // 导出期间有新改动：不关窗、
                        // 不清草稿，立即把新改动落草稿
                        flushDraft()
                    }
                }
            }
        }
    }

    private static func export(state: MidiEditorState, title: String,
                               songID: String,
                               onExport: (Data, String) -> Bool) -> Bool {
        // 同步导出同样走快照基准：onExport 回调
        // 重入编辑时新改动不被吞
        let token = state.beginExport()
        let snapshot = state.exportDocument()
        let ok = onExport(
            MidiEditorState.exportData(document: snapshot),
            MidiExportFileName.suggestedName(title: title))
        if ok {
            let unchanged = state.markExported(
                snapshot: snapshot.notes, token: token)
            if unchanged {
                MidiEditorDraftStore.clear(songID: songID)
            }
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
                division: state.document.division,
                notes: state.notes,
                fingerprint: state.sourceFingerprint))
        } else {
            MidiEditorDraftStore.clear(songID: songID)
        }
    }

    private func scheduleDraftSave() {
        draftWork?.cancel()
        let work = DispatchWorkItem { flushDraft() }
        draftWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Metrics.draftSaveDelay,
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
        // 纵轴按全曲音域定（E2）：翻页不漂移、窗口外
        // 音高不消失；超 49 行封顶时范围外计数提示
        let pitchWindow = pitchWindowRange()
        let outsideNotes = visibleNotes.filter {
            $0.pitch < pitchWindow.lo || $0.pitch > pitchWindow.hi
        }
        let outsideAbove = outsideNotes.filter {
            $0.pitch > pitchWindow.hi
        }.count
        let outsideBelow = outsideNotes.count - outsideAbove

        // 真布局单列：工具栏/通道行/检查器按固有高，
        // 卷帘 maxHeight .infinity 吃满中间剩余，
        // 条件行出现只挤卷帘，不手算预留、不截断。
        VStack(spacing: isCompactHeight ? 6 : 8) {
            toolbar(pal)
            statusLines(pal, document)
            controlRow(pal, document)
            if !outsideNotes.isEmpty {
                outsideHint(pal, outsideNotes: outsideNotes,
                            outsideAbove: outsideAbove,
                            outsideBelow: outsideBelow)
            }
            rollArea(pal, document,
                     visibleNotes: visibleNotes,
                     pitchWindow: pitchWindow,
                     addChannel: addChannel)
            inspector(pal, document, selected: selected,
                      addChannel: addChannel,
                      visibleNotes: visibleNotes)
                // 检查器防压缩：优先级高于卷帘（1），
                // 矮屏空间不够时先缩卷帘弹性区，
                // 检查器行高/chip/滑杆不被压截；
                // 列表自身另有 minHeight 下限钳制。
                .layoutPriority(2)
        }
        .padding(.horizontal, DesignTokens.dawMargin)
        .padding(.top, DesignTokens.topBarInset)
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(DesignTokens.canvas.ignoresSafeArea())
        // dirty 时禁下拉关闭（E6）：必须点关闭走
        // 确认（导出/放弃/取消），不静默溜走；
        // 草稿另有自动保存兜底。
        .interactiveDismissDisabled(state.isDirty)
        .confirmationDialog("有未保存改动", isPresented: $showCloseConfirm,
                            titleVisibility: .visible) {
            Button("导出保存") {
                performExportAsync(thenClose: true)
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
            // 横屏首现检查器默认收起，卷帘先吃满；
            // 旋转不重触发 onAppear，用户展开后不被抢。
            if isCompactHeight { inspectorExpanded = false }
            let session = state
            let exportTitle = displayTitle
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
        .onChange(of: viewStartTick) { _, _ in listLimit = Metrics.noteListPageSize }
        .onChange(of: channelFilter) { _, _ in listLimit = Metrics.noteListPageSize }
        .onChange(of: visibleBars) { _, _ in listLimit = Metrics.noteListPageSize }
        .onChange(of: state.selectedID) { _, _ in
            velocityPreview = nil
        }
    }

    /// 草稿保存时刻：今天只显时间，跨天带日期
    /// （旧版恒只显时间，昨天的草稿看不出是昨天）。
    private func draftDateText(_ date: Date) -> String {
        Calendar.current.isDateInToday(date)
            ? date.formatted(date: .omitted, time: .shortened)
            : date.formatted(
                .dateTime.month().day().hour().minute())
    }

    // MARK: 顶部工具栏（一行）

    /// 标题吃余宽单行截断，按钮全部定宽不被挤；
    /// 长标题再长也只截标题，不挤撤销/导出/关闭。
    @ViewBuilder
    private func toolbar(_ pal: Palette) -> some View {
        HStack(spacing: 6) {
            Text(displayTitle)
                .scaledFont(
                    size: isCompactHeight ? 14 : 16,
                    weight: .bold, relativeTo: .body)
                .foregroundStyle(pal.text)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
                .layoutPriority(-1)
            if state.isDirty {
                Circle().fill(pal.green)
                    .frame(width: 6, height: 6)
                Text("未保存")
                    .scaledFont(size: 11, relativeTo: .caption)
                    .foregroundStyle(pal.secondary)
                    .fixedSize()
            }
            // 原生工具栏分组：撤销/重做同组胶囊，
            // 导出主操作与关闭独立（27.8.38）
            HStack(spacing: 2) {
                chip(pal, "撤销", enabled: state.canUndo,
                     compact: isCompactHeight) {
                    state.undo()
                }
                chip(pal, "重做", enabled: state.canRedo,
                     compact: isCompactHeight) {
                    state.redo()
                }
            }
            .padding(2)
            .background(pal.glassFill, in: Capsule())
            chip(pal, exporting ? "导出中…" : "导出保存",
                 enabled: !exporting, filled: true,
                 compact: isCompactHeight) {
                performExportAsync()
            }
            if onClose != nil {
                chip(pal, "关闭", compact: isCompactHeight) {
                    requestClose()
                }
            }
        }
    }

    /// 条件状态行：导出说明切换/草稿横幅/导出失败。
    /// 无事时整区不占高；出现时只挤卷帘（真布局）。
    @ViewBuilder
    private func statusLines(
        _ pal: Palette, _ document: MidiEditorDocument
    ) -> some View {
        VStack(alignment: .leading,
               spacing: isCompactHeight ? 2 : 4) {
            // 有损重写明示（P1-2）：一行人话，细节按需展开
            Button {
                withAnimation(UI2Motion.resolve(
                    reduceMotion: reduceMotion,
                    .snappy(duration: 0.25))) {
                    showExportDetail.toggle()
                }
            } label: {
                HStack(spacing: 4) {
                    Text(exportedOnce && !state.isDirty
                         ? "已生成新 MIDI · 导出另存新曲，原文件不覆盖"
                         : "导出另存新曲，原文件不覆盖")
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Image(systemName: showExportDetail
                          ? "chevron.up" : "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                }
                .scaledFont(size: 11, relativeTo: .caption)
                .foregroundStyle(pal.secondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(SubtlePressButtonStyle())
            .accessibilityLabel(showExportDetail
                ? "收起导出说明" : "展开导出说明")
            if showExportDetail {
                Text(exportWarningText(document))
                    .scaledFont(size: 11, relativeTo: .caption)
                    .foregroundStyle(pal.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity,
                           alignment: .leading)
                    .transition(.opacity)
            }
            if let draftRestoredAt = state.draftRestoredAt {
                HStack(spacing: 6) {
                    Text("已恢复未保存草稿（\(draftDateText(draftRestoredAt)) 自动保存）")
                        .scaledFont(size: 11, relativeTo: .caption)
                        .foregroundStyle(pal.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    chip(pal, "放弃草稿",
                         compact: isCompactHeight) {
                        discardEdits()
                    }
                    Spacer(minLength: 0)
                }
            }
            if exportFailed {
                Text("导出失败：未保存改动与草稿仍保留，请重试")
                    .scaledFont(size: 11, weight: .medium, relativeTo: .caption)
                    .foregroundStyle(pal.danger)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: 通道筛选 + 卷帘控件（一行横滚）

    /// 通道筛选与小节/缩放/音域/跟随同排一行横滚，
    /// 不再上下叠两行抢卷帘高度；横滚内自滚，
    /// 不撑宽页面（定宽由父级 padding 约束）。
    @ViewBuilder
    private func controlRow(
        _ pal: Palette, _ document: MidiEditorDocument
    ) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                Text("\(state.notes.count.formatted()) 音符")
                    .scaledFont(size: 11, design: .monospaced, relativeTo: .caption)
                    .foregroundStyle(pal.secondary)
                    .fixedSize()
                chip(pal, "全部通道",
                     filled: channelFilter == nil,
                     compact: isCompactHeight) {
                    channelFilter = nil
                }
                ForEach(state.channels, id: \.self) {
                    (channel: Int) in
                    let isCurrent: Bool =
                        channelFilter == channel
                    chip(pal, channelLabel(channel),
                         filled: isCurrent,
                         compact: isCompactHeight) {
                        let next: Int? =
                            isCurrent ? nil : channel
                        channelFilter = next
                    }
                }
                Divider()
                    .frame(height: isCompactHeight ? 18 : 22)
                rollControls(pal, document)
            }
        }
        .scrollEdgeGradientBlur(axis: .horizontal,
                                leading: 24,
                                trailing: 24)
        .accessibilityElement(children: .contain)
        .accessibilityHint("点选音符，点空白设光标，长按空白加音")
    }

    @ViewBuilder
    private func rollControls(
        _ pal: Palette, _ document: MidiEditorDocument
    ) -> some View {
        chip(pal, "◀ 小节", compact: isCompactHeight) {
            viewStartTick = max(
                0, viewStartTick - document.ticksPerBar)
        }
        chip(pal, "小节 ▶", compact: isCompactHeight) {
            // 不许无限往后翻到空白：最多到末音后一小节
            let maxStart = max(
                0, state.cachedMaxEndTick
                    / document.ticksPerBar
                    * document.ticksPerBar)
            viewStartTick = min(
                maxStart,
                viewStartTick + document.ticksPerBar)
        }
        chip(pal, "−", compact: isCompactHeight) {
            visibleBars = min(16, visibleBars * 2)
        }
        Text("\(visibleBars) 小节")
            .scaledFont(size: 11, design: .monospaced, relativeTo: .caption)
            .foregroundStyle(pal.secondary)
            .fixedSize()
        chip(pal, "＋", compact: isCompactHeight) {
            visibleBars = max(1, visibleBars / 2)
        }
        // 音域纵滚（E2）：全曲超 49 行时上下移窗；
        // 未超限时禁用（全音域已在一屏内）
        let fullSpan = state.cachedMaxPitch
            - state.cachedMinPitch + 1
        chip(pal, "音域 ↑",
             enabled: fullSpan > Metrics.maxPitchRows,
             compact: isCompactHeight) {
            shiftPitchCenter(by: 12)
        }
        chip(pal, "音域 ↓",
             enabled: fullSpan > Metrics.maxPitchRows,
             compact: isCompactHeight) {
            shiftPitchCenter(by: -12)
        }
        // 播放头跟随开关（E3）：仅编辑曲=播放曲有效
        chip(pal, "跟随播放",
             enabled: isPlayingSong,
             filled: followPlayhead && isPlayingSong,
             compact: isCompactHeight) {
            followPlayhead.toggle()
        }
    }

    /// 范围外音符不静默消失（E2）：计数明示，
    /// 点按把纵轴居中到范围外音符。
    @ViewBuilder
    private func outsideHint(
        _ pal: Palette, outsideNotes: [EditableNote],
        outsideAbove: Int, outsideBelow: Int
    ) -> some View {
        Button {
            if let target = outsideNotes.first {
                pitchCenter = target.pitch
            }
        } label: {
            Text("本页有 \(outsideNotes.count) 个音符在当前音域外（上 \(outsideAbove) · 下 \(outsideBelow)），点此居中查看；也可用音域 ↑↓ 滚动")
                .scaledFont(size: 11, weight: .medium, relativeTo: .caption)
                .foregroundStyle(pal.danger)
                .multilineTextAlignment(.leading)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(SubtlePressButtonStyle())
    }

    // MARK: 卷帘（吃满剩余空间）

    @ViewBuilder
    private func rollArea(
        _ pal: Palette, _ document: MidiEditorDocument,
        visibleNotes: [EditableNote],
        pitchWindow: (lo: Int, hi: Int), addChannel: Int
    ) -> some View {
        // GeometryReader 只量卷帘实际分到的高，
        // 原样传给画布；高由真布局决定，不反推。
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                MidiEditorPianoRoll(
                    notes: visibleNotes,
                    selectedID: state.selectedID,
                    document: document,
                    viewStartTick: viewStartTick,
                    visibleTicks: document.ticksPerBar
                        * visibleBars,
                    cursorTick: cursorTick,
                    cursorPitch: cursorPitch,
                    height: geo.size.height,
                    gutter: Metrics.gutter,
                    pitchLo: pitchWindow.lo,
                    pitchHi: pitchWindow.hi,
                    pal: pal,
                    onTapNote: { note in
                        state.select(note.id)
                        cursorTick = note.startTick
                        cursorPitch = note.pitch
                        engine.audition(
                            pitch: note.pitch,
                            channel: note.channel)
                    },
                    onTapEmpty: { tick, pitch in
                        cursorTick = tick
                        cursorPitch = pitch
                        state.select(nil)
                    },
                    onLongPressEmpty: { tick, pitch in
                        cursorTick = tick
                        cursorPitch = pitch
                        state.addNote(
                            startTick: tick, pitch: pitch,
                            channel: addChannel)
                        engine.audition(
                            pitch: pitch,
                            channel: addChannel)
                    })
                if isPlayingSong {
                    // 播放头叶子：只观察时钟重绘红线，
                    // 跟随翻页也在叶子内处理（E3）
                    EditorPlayheadLeaf(
                        document: document,
                        viewStartTick: $viewStartTick,
                        visibleTicks: document.ticksPerBar
                            * visibleBars,
                        gutter: Metrics.gutter,
                        follow: followPlayhead,
                        pal: pal)
                        .frame(height: geo.size.height)
                        .allowsHitTesting(false)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .layoutPriority(1)
    }

    // MARK: 底部检查器（可收起）

    /// 把手行恒在（标题+选中摘要+展开/收起）；
    /// 收起只剩这一行，展开才出操作/力度/音符列表。
    /// 无嵌套卡片、无编号，靠分隔线与间距分段。
    @ViewBuilder
    private func inspector(
        _ pal: Palette, _ document: MidiEditorDocument,
        selected: EditableNote?, addChannel: Int,
        visibleNotes: [EditableNote]
    ) -> some View {
        VStack(alignment: .leading,
               spacing: isCompactHeight ? 6 : 8) {
            Divider().opacity(0.35)
            Button {
                withAnimation(UI2Motion.resolve(
                    reduceMotion: reduceMotion,
                    .snappy(duration: 0.25))) {
                    inspectorExpanded.toggle()
                }
            } label: {
                HStack(spacing: 6) {
                    Text("音符检查器")
                        .scaledFont(size: 13, weight: .semibold, relativeTo: .subheadline)
                        .foregroundStyle(pal.text)
                        .fixedSize()
                    Text(inspectorSummary(document,
                                          selected: selected,
                                          addChannel: addChannel))
                        .scaledFont(size: 12, design: .monospaced, relativeTo: .footnote)
                        .foregroundStyle(selected == nil
                                         ? pal.secondary : pal.text)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: .infinity,
                               alignment: .leading)
                        .layoutPriority(-1)
                    Image(systemName: inspectorExpanded
                          ? "chevron.down" : "chevron.up")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(pal.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(SubtlePressButtonStyle())
            .accessibilityLabel(inspectorExpanded
                ? "收起音符检查器" : "展开音符检查器")
            if inspectorExpanded {
                // 展开/收起转场：内容淡入淡出配合
                // 高度动画，旧版无 transition，内容
                // 瞬间全显而容器还在长高、被裁切跳变。
                Group {
                    inspectorChips(pal, document,
                                   selected: selected,
                                   addChannel: addChannel)
                    velocityRow(pal, selected: selected)
                    noteListToggle(pal,
                                   visibleNotes: visibleNotes)
                    if showNoteList {
                        noteList(pal, document,
                                 visibleNotes: visibleNotes)
                            .transition(.opacity)
                    }
                }
                .transition(.opacity)
            }
        }
    }

    private func inspectorSummary(
        _ document: MidiEditorDocument,
        selected: EditableNote?, addChannel: Int
    ) -> String {
        if let selected {
            return "\(MidiPitchNames.name(selected.pitch))（\(selected.pitch)）· 通道 \(selected.channel + 1) · \(barBeat(document, selected.startTick)) · 时值 \(duration(document, selected.durationTicks)) · 力度 \(selected.velocity)"
        }
        return "未选中 · 光标 \(MidiPitchNames.name(cursorPitch)) @ \(barBeat(document, cursorTick)) · 通道 \(addChannel + 1)"
    }

    /// 检查器操作 chip 行（横滚，不挤压不截断）。
    @ViewBuilder
    private func inspectorChips(
        _ pal: Palette, _ document: MidiEditorDocument,
        selected: EditableNote?, addChannel: Int
    ) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                let has = selected != nil
                chip(pal, "音高 −12", enabled: has,
                     compact: isCompactHeight) {
                    transposeAudition(-12)
                }
                chip(pal, "−1", enabled: has,
                     compact: isCompactHeight) {
                    transposeAudition(-1)
                }
                chip(pal, "＋1", enabled: has,
                     compact: isCompactHeight) {
                    transposeAudition(1)
                }
                chip(pal, "＋12", enabled: has,
                     compact: isCompactHeight) {
                    transposeAudition(12)
                }
                chip(pal, "时值 ½", enabled: has,
                     compact: isCompactHeight) {
                    state.scaleSelectedDuration(numerator: 1,
                                                denominator: 2)
                }
                chip(pal, "×2", enabled: has,
                     compact: isCompactHeight) {
                    state.scaleSelectedDuration(numerator: 2,
                                                denominator: 1)
                }
                chip(pal, "−格", enabled: has,
                     compact: isCompactHeight) {
                    state.resizeSelected(
                        deltaTicks: -document.gridTicks)
                }
                chip(pal, "＋格", enabled: has,
                     compact: isCompactHeight) {
                    state.resizeSelected(
                        deltaTicks: document.gridTicks)
                }
                chip(pal, "◀ 移", enabled: has,
                     compact: isCompactHeight) {
                    if state.moveSelected(
                        deltaTicks: -document.gridTicks) {
                        auditionSelected()
                    }
                }
                chip(pal, "移 ▶", enabled: has,
                     compact: isCompactHeight) {
                    if state.moveSelected(
                        deltaTicks: document.gridTicks) {
                        auditionSelected()
                    }
                }
                chip(pal, "复制", enabled: has,
                     compact: isCompactHeight) {
                    if state.duplicateSelected(),
                       let note = state.selectedNote {
                        ensureVisible(note.startTick, document)
                    }
                }
                chip(pal, "删除", enabled: has, danger: true,
                     compact: isCompactHeight) {
                    state.deleteSelected()
                }
                chip(pal, "＋ 加音", filled: true,
                     compact: isCompactHeight) {
                    state.addNote(startTick: cursorTick,
                                  pitch: cursorPitch,
                                  channel: addChannel)
                    ensureVisible(cursorTick, document)
                    engine.audition(
                        pitch: cursorPitch,
                        channel: addChannel)
                }
            }
        }
        .scrollEdgeGradientBlur(axis: .horizontal,
                                leading: 24,
                                trailing: 24)
    }

    /// 力度编辑行：步进 chip + 滑杆，松手提交入撤销栈。
    @ViewBuilder
    private func velocityRow(
        _ pal: Palette, selected: EditableNote?
    ) -> some View {
        if let selected {
            HStack(spacing: 6) {
                Text("力度 \(Int(velocityPreview ?? Double(selected.velocity)))")
                    .scaledFont(size: 12, design: .monospaced, relativeTo: .footnote)
                    .foregroundStyle(pal.text)
                    .fixedSize()
                chip(pal, "−10", compact: isCompactHeight) {
                    setVelocity(selected.velocity - 10)
                }
                chip(pal, "−1", compact: isCompactHeight) {
                    setVelocity(selected.velocity - 1)
                }
                Slider(
                    value: Binding(
                        get: {
                            velocityPreview
                                ?? Double(selected.velocity)
                        },
                        set: { velocityPreview = $0 }),
                    in: 1...127, step: 1) { editing in
                    if !editing, let preview =
                        velocityPreview {
                        velocityPreview = nil
                        setVelocity(Int(preview.rounded()))
                    }
                }
                .accessibilityLabel("音符力度")
                chip(pal, "＋1", compact: isCompactHeight) {
                    setVelocity(selected.velocity + 1)
                }
                chip(pal, "＋10", compact: isCompactHeight) {
                    setVelocity(selected.velocity + 10)
                }
            }
        }
    }

    /// 音符列表开关（收进检查器，不默认占高）。
    @ViewBuilder
    private func noteListToggle(
        _ pal: Palette, visibleNotes: [EditableNote]
    ) -> some View {
        Button {
            withAnimation(UI2Motion.resolve(
                reduceMotion: reduceMotion,
                .snappy(duration: 0.25))) {
                showNoteList.toggle()
            }
        } label: {
            HStack(spacing: 4) {
                Text("音符列表（本页 \(visibleNotes.count)）")
                Image(systemName: showNoteList
                      ? "chevron.up" : "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
            }
            .scaledFont(size: 12, weight: .medium, relativeTo: .footnote)
            .foregroundStyle(pal.secondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(SubtlePressButtonStyle())
        .accessibilityLabel(showNoteList
            ? "收起音符列表" : "展开音符列表")
    }

    /// 音符列表：检查器内自滚并封顶高，
    /// 不与页面抢滚动轴、不把卷帘挤没。
    @ViewBuilder
    private func noteList(
        _ pal: Palette, _ document: MidiEditorDocument,
        visibleNotes: [EditableNote]
    ) -> some View {
        if visibleNotes.isEmpty {
            Text("当前窗口/通道暂无音符：翻页或换通道看看，"
                 + "或在卷帘长按空白、点「＋ 加音」")
                .scaledFont(size: 12, relativeTo: .footnote)
                .foregroundStyle(pal.secondary)
        } else {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(visibleNotes
                                    .prefix(listLimit)),
                            id: \.id) { note in
                        noteRow(pal, document, note)
                    }
                    if visibleNotes.count > listLimit {
                        // 超限可达（D8）：分批加载，
                        // 不再 300 之后够不着
                        chip(pal, "加载更多（还剩 \(visibleNotes.count - listLimit) 个）",
                             compact: isCompactHeight) {
                            listLimit += Metrics.noteListPageSize
                        }
                        .frame(maxWidth: .infinity,
                               alignment: .leading)
                        .padding(.vertical, 4)
                    }
                }
            }
            // 高度钳制：上限 170/84 不挤没卷帘，
            // 下限 96/56 防被 VStack 压缩成缝
            // （检查器 layoutPriority 2 守外层，
            // 此处守列表自身）。
            .frame(minHeight: isCompactHeight
                       ? Metrics.noteListMinHeightCompact
                       : Metrics.noteListMinHeight,
                   maxHeight: isCompactHeight
                       ? Metrics.noteListMaxHeightCompact
                       : Metrics.noteListMaxHeight)
        }
    }

    /// 音符行：无序号列，主列不挤压不溢出；
    /// 完整信息走无障碍标签。
    private func noteRow(_ pal: Palette,
                         _ document: MidiEditorDocument,
                         _ note: EditableNote) -> some View {
        let isSelected = note.id == state.selectedID
        return Button {
            state.select(note.id)
            ensureVisible(note.startTick, document)
            let window = pitchWindowRange()
            if note.pitch < window.lo || note.pitch > window.hi {
                pitchCenter = note.pitch
            }
            engine.audition(pitch: note.pitch,
                            channel: note.channel)
        } label: {
            HStack(spacing: 8) {
                if isSelected {
                    Circle().fill(pal.green).frame(width: 6, height: 6)
                } else {
                    Spacer().frame(width: 6)
                }
                Text(MidiPitchNames.name(note.pitch))
                    .scaledFont(size: 13, weight: isSelected ? .bold : .medium, relativeTo: .subheadline)
                    .foregroundStyle(pal.text)
                    .lineLimit(1)
                    .frame(width: 44, alignment: .leading)
                Text("通道 \(note.channel + 1)")
                    .scaledFont(size: 11, relativeTo: .caption)
                    .foregroundStyle(pal.secondary)
                    .lineLimit(1)
                    .fixedSize()
                Text(barBeat(document, note.startTick))
                    .scaledFont(size: 11, design: .monospaced, relativeTo: .caption)
                    .foregroundStyle(pal.secondary)
                    .lineLimit(1)
                    .fixedSize()
                Spacer(minLength: 4)
                Text(duration(document, note.durationTicks))
                    .scaledFont(size: 11, design: .monospaced, relativeTo: .caption)
                    .foregroundStyle(pal.secondary)
                    .lineLimit(1)
                    .fixedSize()
                Text("力度 \(note.velocity)")
                    .scaledFont(size: 11, design: .monospaced, relativeTo: .caption)
                    .foregroundStyle(pal.faint)
                    .lineLimit(1)
                    .fixedSize()
            }
            .padding(.horizontal, 8)
            .padding(.vertical, isCompactHeight ? 6 : 9)
            .background(isSelected ? pal.greenSoft : Color.clear,
                        in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
        }
        .buttonStyle(SubtlePressButtonStyle())
        .accessibilityLabel(
            "音符 \(MidiPitchNames.name(note.pitch))，通道 \(note.channel + 1)，\(barBeat(document, note.startTick))，时值 \(duration(document, note.durationTicks))，力度 \(note.velocity)")
    }

    // MARK: 纵轴窗口 / 导出说明 / 试听

    /// 纵轴窗口：全曲音域外扩 2 半音、至少 25 行；
    /// 超 49 行封顶并以 pitchCenter（默认全曲中心）
    /// 为窗心，范围外由提示行计数（E2）。
    private func pitchWindowRange() -> (lo: Int, hi: Int) {
        var lo = max(0, state.cachedMinPitch - 2)
        var hi = min(127, state.cachedMaxPitch + 2)
        if hi - lo + 1 < Metrics.minPitchRows {
            let half = (Metrics.minPitchRows - 1) / 2
            let center = (lo + hi) / 2
            lo = max(0, center - half)
            hi = min(127, lo + Metrics.minPitchRows - 1)
            lo = max(0, hi - Metrics.minPitchRows + 1)
        }
        if hi - lo + 1 > Metrics.maxPitchRows {
            let half = (Metrics.maxPitchRows - 1) / 2
            let center = pitchCenter
                ?? (state.cachedMinPitch
                    + state.cachedMaxPitch) / 2
            lo = min(max(0, center - half),
                     127 - Metrics.maxPitchRows + 1)
            hi = lo + Metrics.maxPitchRows - 1
        }
        return (lo, hi)
    }

    private func shiftPitchCenter(by semitones: Int) {
        let window = pitchWindowRange()
        let center = (window.lo + window.hi) / 2
        pitchCenter = min(127, max(0, center + semitones))
    }

    /// 导出警告按代码实况（E5）：保留项与丢失项
    /// 逐项对 renderSMF/coreParsed 核对后写死，
    /// SMPTE 源曲追加换算说明。
    private func exportWarningText(
        _ document: MidiEditorDocument) -> String {
        var text = "导出会保留：音符（音高/位置/时值/力度/"
            + "通道）、标题、首个拍号、速度变化、每通道"
            + "首个音色。将丢失：踏板等控制变化、音色库"
            + "编号选择（导出后回到默认音色库）、弯音、"
            + "触后、歌词、调号、轨名、曲中音色与拍号"
            + "变化、系统专用信息；多轨合并为单轨，"
            + "音量/声像/踏板恢复默认值。"
        if document.sourceWasSMPTE {
            text += "本曲的时间记录方式比较特殊：导出时"
                + "只保留起始速度，速度变化将丢失，"
                + "音符位置按秒换算可能有细微偏移。"
        }
        return text
    }

    private func auditionSelected() {
        guard let note = state.selectedNote else { return }
        engine.audition(pitch: note.pitch, channel: note.channel)
    }

    private func transposeAudition(_ semitones: Int) {
        if state.transposeSelected(semitones) {
            auditionSelected()
            if let note = state.selectedNote {
                let window = pitchWindowRange()
                if note.pitch < window.lo
                    || note.pitch > window.hi {
                    pitchCenter = note.pitch
                }
            }
        }
    }

    private func setVelocity(_ velocity: Int) {
        if state.setSelectedVelocity(velocity) {
            auditionSelected()
        }
    }

    /// 玻璃胶囊小按钮（filled = accent 主操作，
    /// 同安卓 EditorChip）。定宽不被标题挤压。
    private func chip(_ pal: Palette, _ label: String,
                      enabled: Bool = true, filled: Bool = false,
                      danger: Bool = false,
                      compact: Bool = false,
                      action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .scaledFont(size: 12, weight: filled ? .semibold : .medium, relativeTo: .footnote)
                .foregroundStyle(
                    !enabled ? pal.faint
                        : filled ? pal.onAccent
                        : danger ? pal.danger : pal.text)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 10)
                .frame(minHeight: compact
                       ? Metrics.chipHeightCompact
                       : Metrics.chipHeight)
                .background(filled ? pal.accent : pal.glassFill,
                            in: Capsule())
                .overlay(Capsule().stroke(
                    LinearGradient(
                        colors: [pal.glassHighlight, .clear],
                        startPoint: .top, endPoint: .bottom),
                    lineWidth: 1))
                .contentShape(Capsule())
                // 视觉 36/横 30 扩命中回 44，顶栏可点
                .expandedTouchTarget(
                    vertical: compact ? 7 : 4)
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
    /// 纵轴窗口（父级按全曲音域算，E2）：翻页恒定，
    /// 不再按当前窗口音符 min/max 漂移/消失
    var pitchLo: Int = 48
    var pitchHi: Int = 72
    let pal: Palette
    let onTapNote: (EditableNote) -> Void
    let onTapEmpty: (Int, Int) -> Void
    let onLongPressEmpty: (Int, Int) -> Void

    @State private var pressBegan: Date?
    /// 按下位置/长按到时标记：到时震动+落点圈，
    /// 松手前就知道已触发长按（旧版只在松手按
    /// 时长判定，无任何反馈、按多久全靠猜）
    @State private var pressLocation: CGPoint?
    @State private var longPressArmed = false
    @State private var pressMovedOut = false
    @State private var longPressWork: DispatchWorkItem?

    var body: some View {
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
                        // C 标签：行高小时按八度抽稀保留
                        // （D5，不整列消失），y 钳进画布
                        // 防顶/底行被圆角裁切
                        let octaveStep = rowHeight >= 14 ? 1
                            : rowHeight >= 7 ? 2 : 3
                        if (pitch / 12) % octaveStep == 0 {
                            let labelY = min(
                                max(7, y + rowHeight / 2),
                                max(7, size.height - 7))
                            context.draw(
                                Text(MidiPitchNames.name(pitch))
                                    .font(.system(size: 10))
                                    .foregroundColor(pal.keyLabel),
                                at: CGPoint(x: 4, y: labelY),
                                anchor: .leading)
                        }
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
                // 音符块（只画窗口内；灰度随力度）。
                // 选中音最后画置顶 + 描边（E4），
                // 密音区不被邻音盖住看不见选中态
                func drawNote(_ note: EditableNote,
                              selected: Bool) {
                    let x1 = max(gutter, xOf(note.startTick))
                    let x2 = min(size.width, xOf(note.endTick))
                    let rect = CGRect(
                        x: x1, y: yOf(note.pitch) + 1,
                        width: max(3, x2 - x1 - 1),
                        height: max(3, rowHeight - 2))
                    let fill = selected
                        ? pal.accent
                        : pal.secondary.opacity(
                            0.45 + 0.5 * Double(note.velocity) / 127)
                    context.fill(
                        Path(roundedRect: rect, cornerRadius: 3),
                        with: .color(fill))
                    if selected {
                        context.stroke(
                            Path(roundedRect: rect,
                                 cornerRadius: 3),
                            with: .color(pal.text), lineWidth: 1.5)
                    }
                }
                // 像素列聚合封顶：音符份额 3600
                // （+网格/标签/光标 <4000/帧）：同音高行
                // 同列多音合并跨度、力度取最大；
                // 未超限逐音原样，选中音单独置顶
                // 不参与聚合（选中态永不被合并掉）。
                var items: [DrawCell] = []
                for note in notes
                where note.id != selectedID
                    && note.endTick > viewStartTick
                    && note.startTick < viewEndTick
                    && note.pitch >= pitchLo && note.pitch <= pitchHi {
                    items.append(DrawCell(
                        minX: Double(xOf(note.startTick)),
                        maxX: Double(xOf(note.endTick)),
                        row: note.pitch,
                        velocity: note.velocity,
                        selected: false, count: 1))
                }
                let cells = PixelColumnAggregation.aggregate(
                    items, width: Double(size.width),
                    budget: 3600)
                for cell in cells {
                    let x1 = max(gutter, CGFloat(cell.minX))
                    let x2 = min(size.width, CGFloat(cell.maxX))
                    let rect = CGRect(
                        x: x1, y: yOf(cell.row) + 1,
                        width: max(3, x2 - x1 - 1),
                        height: max(3, rowHeight - 2))
                    context.fill(
                        Path(roundedRect: rect, cornerRadius: 3),
                        with: .color(pal.secondary.opacity(
                            0.45 + 0.5 * Double(cell.velocity)
                                / 127)))
                }
                if let selected = notes.first(where: {
                    $0.id == selectedID
                        && $0.endTick > viewStartTick
                        && $0.startTick < viewEndTick
                        && $0.pitch >= pitchLo
                        && $0.pitch <= pitchHi
                }) {
                    drawNote(selected, selected: true)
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
            .overlay {
                if longPressArmed, let pressLocation {
                    Circle()
                        .stroke(pal.green, lineWidth: 2)
                        .frame(width: 28, height: 28)
                        .position(pressLocation)
                        .allowsHitTesting(false)
                }
            }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        // 新一次触摸起点与上次不同却
                        // pressBegan 还在 = 上次手势被
                        // 系统取消没走 onEnded，残留
                        // 计时会把这次点按误判长按加音
                        if pressBegan == nil
                            || pressLocation.map({
                                hypot($0.x
                                      - value.startLocation.x,
                                      $0.y
                                      - value.startLocation.y)
                                    > 1
                            }) == true {
                            pressBegan = Date()
                            pressLocation = value.startLocation
                            longPressArmed = false
                            pressMovedOut = false
                            scheduleLongPressFeedback()
                        }
                        if hypot(value.translation.width,
                                 value.translation.height) >= 12 {
                            // 移出后回位不复活长按：
                            // held 时长兜底会绕过已取消
                            // 的到时反馈误加音
                            pressMovedOut = true
                            cancelLongPressFeedback()
                        }
                    }
                    .onEnded { value in
                        let held = pressBegan.map {
                            Date().timeIntervalSince($0)
                        } ?? 0
                        let armed = longPressArmed
                            && !pressMovedOut
                        cancelLongPressFeedback()
                        pressBegan = nil
                        pressLocation = nil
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
                        // 命中容差（E4）：横向扩到至少
                        // 12pt 换算 tick，取距离最近者；
                        // 行高 <10pt 时纵向容忍 ±1 半音
                        // （密音区点不中/点错），距离加权
                        let rowHeight = size.height
                            / CGFloat(rows)
                        let toleranceTicks = max(
                            1, Int((12.0 / Double(rollWidth)
                                * Double(visibleTicks)).rounded()))
                        let pitchTolerance = rowHeight < 10 ? 1 : 0
                        let hit = notes
                            .filter {
                                abs($0.pitch - pitch)
                                    <= pitchTolerance
                                    && tick >= $0.startTick
                                        - toleranceTicks
                                    && tick < $0.endTick
                                        + toleranceTicks
                            }
                            .min { lhs, rhs in
                                func score(_ note: EditableNote)
                                    -> Int {
                                    let horizontal = tick
                                        < note.startTick
                                        ? note.startTick - tick
                                        : tick >= note.endTick
                                            ? tick - note.endTick + 1
                                            : 0
                                    return horizontal
                                        + abs(note.pitch - pitch)
                                            * toleranceTicks * 2
                                }
                                let ls = score(lhs)
                                let rs = score(rhs)
                                if ls != rs { return ls < rs }
                                return lhs.durationTicks
                                    < rhs.durationTicks
                            }
                        if let hit {
                            onTapNote(hit)
                        } else if armed
                            || (held >= 0.45
                                && !pressMovedOut) {
                            onLongPressEmpty(snap(tick), pitch)
                        } else {
                            onTapEmpty(snap(tick), pitch)
                        }
                    })
        }
        .frame(height: height)
    }

    private func scheduleLongPressFeedback() {
        cancelLongPressFeedback()
        let work = DispatchWorkItem {
            Task { @MainActor in
                guard pressBegan != nil else { return }
                longPressArmed = true
                UIImpactFeedbackGenerator(style: .medium)
                    .impactOccurred()
            }
        }
        longPressWork = work
        DispatchQueue.main.asyncAfter(
            deadline: .now() + 0.45, execute: work)
    }

    private func cancelLongPressFeedback() {
        longPressWork?.cancel()
        longPressWork = nil
        longPressArmed = false
    }

    private func snap(_ tick: Int) -> Int {
        let grid = document.gridTicks
        return max(0, Int((Double(tick) / Double(grid)).rounded()) * grid)
    }
}

/// 编辑器播放头叶子（E3）：只观察 PlaybackClock，
/// 15fps 只重绘本层红线不失效整个编辑器；
/// 跟随开且播放位置出窗时自动翻页（页对齐）。
private struct EditorPlayheadLeaf: View {
    let document: MidiEditorDocument
    @Binding var viewStartTick: Int
    let visibleTicks: Int
    let gutter: CGFloat
    let follow: Bool
    let pal: Palette
    @EnvironmentObject private var clock: PlaybackClock

    var body: some View {
        let playheadTick = document.tick(
            atSeconds: clock.position)
        GeometryReader { geo in
            Canvas { context, size in
                guard playheadTick >= viewStartTick,
                      playheadTick < viewStartTick + visibleTicks
                else { return }
                let rollWidth = max(1, size.width - gutter)
                let x = gutter
                    + CGFloat(playheadTick - viewStartTick)
                    / CGFloat(max(1, visibleTicks)) * rollWidth
                var path = Path()
                path.move(to: CGPoint(x: x, y: 0))
                path.addLine(to: CGPoint(x: x, y: size.height))
                context.stroke(path,
                               with: .color(pal.playhead),
                               lineWidth: 2)
                var triangle = Path()
                triangle.move(to: CGPoint(x: x - 5, y: 0))
                triangle.addLine(to: CGPoint(x: x + 5, y: 0))
                triangle.addLine(to: CGPoint(x: x, y: 7))
                triangle.closeSubpath()
                context.fill(triangle,
                             with: .color(pal.playhead))
            }
        }
        .onChange(of: clock.position) { _, position in
            guard follow else { return }
            let tick = document.tick(atSeconds: position)
            if tick < viewStartTick
                || tick >= viewStartTick + visibleTicks {
                // 翻到播放头所在页（小节对齐）
                let bar = max(1, document.ticksPerBar)
                viewStartTick = max(0, tick / bar * bar
                    - bar)
            }
        }
    }
}
