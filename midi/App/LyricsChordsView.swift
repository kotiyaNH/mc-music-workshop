import CryptoKit
import SwiftUI

// ============================================================
// 歌词 + 和弦显示（与安卓 LyricsChords.kt 同规格移植）
//
// 数据来源（只读现有模型，不改解析器）：
// - CoreParsedMIDI.lyrics：CoreLyricEvent(time, tick, text)，meta 0x05 与
//   文本 0x01 都收集（同刻同文在本文件去重）；事件粒度可能是
//   整行、单词或音节，本文件负责分组拼行。
// - CoreParsedMIDI.notes：CoreNote(start, end, startTick, endTick,
//   pitch, channel, velocity) 按 start 排序；channel 9 为鼓组，
//   识别时排除。
// - 拍网格走 ticksPerBeat / ticksPerBar（分母感知，6/8 按八分拍），
//   tick→秒用 seconds(atTick:) 跟随速度图；
//   keySignatureSharps 决定根音升/降拼写（解析器未保留小调标记，
//   只影响拼写不影响识别）。
//
// 和弦识别：逐拍扫一遍音符（sweep line，不逐拍全表扫描），
// 按「与本拍重叠时长 × 力度因子 + 起音小额加成」累积 12 音级
// 直方图，再与大三/小三/属七/大七/小七/六/减/增/挂留/九等
// 模板逐根音匹配打分（覆盖率 + 完整度 + 低音根音加成 -
// 缺根/缺三音惩罚）。小节和弦为整小节直方图再识别一次。
// 分析结果按曲目指纹缓存在 @State，position 变化只做二分查找；
// 也可由调用方预计算 LyricsChordsAnalysis 直接传入。
// ============================================================

/// 识别出的和弦。symbol 如 "Cmaj7"、"Am7"、"G7/B"；单音时 qualityLabel="单音"。
struct LyricsChordInfo: Equatable {
    let rootPc: Int
    let rootName: String
    let suffix: String
    let qualityLabel: String
    let bassPc: Int?
    let bassName: String?
    let symbol: String
    /// 模板音级（0...11，含根音），构成音显示用。
    let pitchClasses: [Int]
    /// 0...1，模板匹配得分，<0.55 视为不确定。
    var confidence: Double
    var isSingleNote = false
}

/// 一拍（或聚合步长）一段；chord=nil 表示本拍无足够音高信息。
struct LyricsChordSegment: Identifiable, Equatable {
    let id: Int
    let start: Double
    var end: Double
    /// 1 起小节号 / 拍号。
    let bar: Int
    let beat: Int
    var chord: LyricsChordInfo?
}

/// 歌词音节/词片段；text 为显示文本（已含与前片段的连接空格）。
struct LyricsSyllable: Equatable {
    let time: Double
    var text: String
}

/// 拼好的显示行：start 起唱，end 为下一行开始（末行为估算收尾）。
struct LyricsDisplayLine: Identifiable, Equatable {
    let id: Int
    let start: Double
    let end: Double
    let text: String
    let syllables: [LyricsSyllable]
}

/// 预计算结果：歌词行、逐拍和弦段、合并后的和弦进行、逐小节和弦。
/// position 查询均为二分。
struct LyricsChordsAnalysis {
    let lines: [LyricsDisplayLine]
    let beatSegments: [LyricsChordSegment]
    /// 相邻同根音+同后缀合并（转位差异不拆段），和弦进行条用。
    let mergedSegments: [LyricsChordSegment]
    /// 下标 = 小节号-1；无信息为 nil。
    let barChords: [LyricsChordInfo?]
    let beatsPerBar: Int

    static let empty = LyricsChordsAnalysis(
        lines: [], beatSegments: [], mergedSegments: [],
        barChords: [], beatsPerBar: 4)

    /// 当前歌词行下标；未到首行返回 -1。
    func lineIndex(at position: Double) -> Int {
        lastIndexAtOrBefore(count: lines.count, position: position) { lines[$0].start }
    }

    /// 当前拍段下标；无段返回 -1，越过末段返回末段。
    func segmentIndex(at position: Double) -> Int {
        beatSegments.isEmpty ? -1
            : max(0, lastIndexAtOrBefore(count: beatSegments.count,
                                         position: position) { beatSegments[$0].start })
    }

    func mergedIndex(at position: Double) -> Int {
        mergedSegments.isEmpty ? -1
            : max(0, lastIndexAtOrBefore(count: mergedSegments.count,
                                         position: position) { mergedSegments[$0].start })
    }

    func chord(at position: Double) -> LyricsChordInfo? {
        let i = segmentIndex(at: position)
        return i >= 0 ? beatSegments[i].chord : nil
    }

    private func lastIndexAtOrBefore(count: Int, position: Double,
                                     startAt: (Int) -> Double) -> Int {
        var lo = 0
        var hi = count
        while lo < hi {
            let mid = (lo + hi) / 2
            if startAt(mid) <= position { lo = mid + 1 } else { hi = mid }
        }
        return lo - 1
    }

    /// 内容强指纹（W5）：SHA256 覆盖全部分析相关
    /// 内容（标题/时长/拍号/调号/速度图/全部音符/
    /// 全部歌词）。旧弱指纹只取首尾音+计数，同计数
    /// 不同曲可撞车串用上一首和弦。后台计算，
    /// 不在主线程/body 里跑。
    static func strongFingerprint(
        _ parsed: CoreParsedMIDI?) -> String {
        guard let parsed else { return "nil" }
        var hasher = SHA256()
        func feed(_ data: Data) { hasher.update(data: data) }
        func feedUInt64(_ value: UInt64) {
            var little = value.littleEndian
            withUnsafeBytes(of: &little) { feed(Data($0)) }
        }
        func feedDouble(_ value: Double) {
            feedUInt64(value.bitPattern)
        }
        func feedInt(_ value: Int) {
            feedUInt64(UInt64(bitPattern: Int64(value)))
        }
        func feedText(_ text: String?) {
            let bytes = Data((text ?? "").utf8)
            feedUInt64(UInt64(bytes.count))
            feed(bytes)
        }
        feedText(parsed.title)
        feedDouble(parsed.duration)
        feedInt(parsed.division)
        feedInt(parsed.timeSignatureNumerator)
        feedInt(parsed.timeSignatureDenominator)
        feedInt(parsed.keySignatureSharps)
        feedUInt64(UInt64(parsed.tempoSegments.count))
        for segment in parsed.tempoSegments {
            feedUInt64(UInt64(bitPattern: segment.tick))
            feedDouble(segment.secondsAtStart)
            feedDouble(segment.secondsPerTick)
            feedInt(segment.microsPerQuarter)
        }
        feedUInt64(UInt64(parsed.notes.count))
        for note in parsed.notes {
            feedDouble(note.start)
            feedDouble(note.end)
            feedUInt64(UInt64(bitPattern: note.startTick))
            feedUInt64(UInt64(bitPattern: note.endTick))
            feed(Data([UInt8(clamping: note.pitch),
                       UInt8(clamping: note.channel),
                       UInt8(clamping: note.velocity)]))
        }
        feedUInt64(UInt64(parsed.lyrics.count))
        for lyric in parsed.lyrics {
            feedDouble(lyric.time)
            feedUInt64(UInt64(bitPattern: lyric.tick))
            feedText(lyric.text)
        }
        return hasher.finalize()
            .map { String(format: "%02x", $0) }.joined()
    }

    /// 全曲分析（O(音符 + 拍数×模板数)）。不要在每帧 position 更新时重算。
    static func analyze(_ parsed: CoreParsedMIDI?,
                        excludedChannels: Set<Int> = [9]) -> LyricsChordsAnalysis {
        guard let parsed else { return .empty }
        let beatsPerBar = max(1, parsed.timeSignatureNumerator)
        let lines = groupLyrics(parsed.lyrics, duration: parsed.duration)
        let boundaries = beatBoundaries(parsed)
        let notes = parsed.notes
            .filter { !excludedChannels.contains($0.channel) && $0.end > $0.start }
            .sorted { $0.start < $1.start }
        guard !boundaries.isEmpty, !notes.isEmpty else {
            return LyricsChordsAnalysis(lines: lines, beatSegments: [],
                                        mergedSegments: [], barChords: [],
                                        beatsPerBar: beatsPerBar)
        }
        // 超长曲封顶段数：按多拍聚合（小节/拍号仍按真实拍序换算）
        let maxSegments = 20_000
        let step = max(1, (boundaries.count + maxSegments - 1) / maxSegments)

        var segments: [LyricsChordSegment] = []
        var barWeights: [[Double]] = []
        var barBass: [Int?] = []
        var active: [CoreNote] = []
        var pointer = 0
        var i = 0
        while i < boundaries.count {
            let t0 = boundaries[i]
            if parsed.duration > 0, t0 > parsed.duration + 0.001,
               !segments.isEmpty { break }
            let nextIdx = min(i + step, boundaries.count)
            let t1 = nextIdx < boundaries.count
                ? boundaries[nextIdx]
                : max(parsed.duration, t0 + beatLength(boundaries, at: i))
            guard t1 > t0 else { i += step; continue }
            while pointer < notes.count, notes[pointer].start < t1 {
                active.append(notes[pointer])
                pointer += 1
            }
            active.removeAll { $0.end <= t0 }
            var weights = [Double](repeating: 0, count: 12)
            var bassPc: Int?
            var bassScore = 0.0
            let span = t1 - t0
            for note in active {
                let overlap = min(note.end, t1) - max(note.start, t0)
                guard overlap > 0 else { continue }
                let velFactor = 0.5 + Double(min(127, max(0, note.velocity))) / 127
                var w = overlap * velFactor
                // 起音加成：本拍新起的音比上一和弦延留音更能代表本拍和声
                if note.start >= t0 { w += span * 0.10 * velFactor }
                let pc = ((note.pitch % 12) + 12) % 12
                weights[pc] += w
                // 低音候选：越低、持续越久越像贝斯根音
                let score = overlap * (1 + Double(max(0, 60 - note.pitch)) / 24)
                if score > bassScore {
                    bassScore = score
                    bassPc = pc
                }
            }
            let bar = i / beatsPerBar + 1
            let beat = i % beatsPerBar + 1
            while barWeights.count < bar {
                barWeights.append([Double](repeating: 0, count: 12))
                barBass.append(nil)
            }
            for pc in 0..<12 { barWeights[bar - 1][pc] += weights[pc] }
            if barBass[bar - 1] == nil { barBass[bar - 1] = bassPc }
            segments.append(LyricsChordSegment(
                id: segments.count, start: t0, end: t1, bar: bar, beat: beat,
                chord: LyricsChordRecognizer.recognize(
                    weights: weights, bassPc: bassPc,
                    keyFifths: parsed.keySignatureSharps)))
            i += step
        }
        let barChords = barWeights.indices.map { b in
            LyricsChordRecognizer.recognize(
                weights: barWeights[b], bassPc: barBass[b],
                keyFifths: parsed.keySignatureSharps)
        }
        return LyricsChordsAnalysis(
            lines: lines, beatSegments: segments,
            mergedSegments: mergeSegments(segments),
            barChords: barChords, beatsPerBar: beatsPerBar)
    }

    /// 拍点秒表：tick 网格经速度图换算（变速/变拍号首拍号近似，
    /// 与 CoreParsedMIDI.ticksPerBar 同一约定）。
    private static func beatBoundaries(_ parsed: CoreParsedMIDI) -> [Double] {
        let endTick = max(parsed.tick(atSeconds: max(0, parsed.duration)),
                          parsed.notes.map(\.endTick).max() ?? 0)
        guard endTick > 0 else { return [] }
        let ticksPerBeat = max(1, parsed.ticksPerBeat)
        var result: [Double] = []
        var tick: Int64 = 0
        while tick <= endTick, result.count < 400_000 {
            result.append(parsed.seconds(atTick: tick))
            tick += ticksPerBeat
        }
        return result
    }

    private static func beatLength(_ boundaries: [Double], at i: Int) -> Double {
        if i + 1 < boundaries.count { return max(0.05, boundaries[i + 1] - boundaries[i]) }
        if i > 0 { return max(0.05, boundaries[i] - boundaries[i - 1]) }
        return 0.5
    }

    private static func mergeSegments(
        _ segments: [LyricsChordSegment]
    ) -> [LyricsChordSegment] {
        var merged: [LyricsChordSegment] = []
        for seg in segments {
            if var last = merged.last,
               (last.chord == nil && seg.chord == nil) ||
               (last.chord != nil && seg.chord != nil &&
                last.chord!.rootPc == seg.chord!.rootPc &&
                last.chord!.suffix == seg.chord!.suffix) {
                last.end = seg.end
                if last.chord != nil {
                    last.chord!.confidence = max(last.chord!.confidence,
                                                 seg.chord?.confidence ?? 0)
                }
                merged[merged.count - 1] = last
            } else {
                var copy = seg
                copy = LyricsChordSegment(
                    id: merged.count, start: copy.start, end: copy.end,
                    bar: copy.bar, beat: copy.beat, chord: copy.chord)
                merged.append(copy)
            }
        }
        return merged
    }

    private struct Piece {
        let time: Double
        let text: String
        let breakAfter: Bool
    }

    /// 歌词事件拼行：整行事件独立成行；单词/音节按间隙、长度、
    /// 时长、句末标点断行；Karaoke 约定的行首/行尾 / 与 \
    /// 视为断行标记，@ 开头的元数据行丢弃。
    private static func groupLyrics(
        _ lyrics: [CoreLyricEvent], duration: Double
    ) -> [LyricsDisplayLine] {
        var pieces: [Piece] = []
        for event in lyrics.sorted(by: { $0.time < $1.time }) {
            var text = event.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty || text.hasPrefix("@") { continue }
            var breakAfter = false
            if text.hasPrefix("/") || text.hasPrefix("\\") {
                text = String(text.dropFirst())
                    .trimmingCharacters(in: .whitespaces)
            }
            if text.hasSuffix("/") || text.hasSuffix("\\") {
                breakAfter = true
                text = String(text.dropLast())
                    .trimmingCharacters(in: .whitespaces)
            }
            let parts = text
                .components(separatedBy: CharacterSet.newlines)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            for (idx, part) in parts.enumerated() {
                pieces.append(Piece(time: event.time, text: part,
                                    breakAfter: breakAfter && idx == parts.count - 1))
            }
        }
        // 去重：同一时刻同文本（0x01+0x05 双收集时常见）
        var deduped: [Piece] = []
        for piece in pieces {
            if let prev = deduped.last, prev.text == piece.text,
               piece.time - prev.time <= 0.01 { continue }
            deduped.append(piece)
        }
        guard !deduped.isEmpty else { return [] }

        var rawLines: [[Piece]] = []
        var current: [Piece] = []
        func flush() {
            if !current.isEmpty {
                rawLines.append(current)
                current = []
            }
        }
        for (idx, piece) in deduped.enumerated() {
            let standalone = piece.text.count >= 16 ||
                (piece.text.count >= 10 && piece.text.contains(" "))
            if !current.isEmpty, idx > 0,
               piece.time - deduped[idx - 1].time > 1.4 || standalone {
                flush()
            }
            current.append(piece)
            let lineTextLen = current.reduce(0) { $0 + $1.text.count }
            let lineSpan = piece.time - (current.first?.time ?? piece.time)
            let sentenceEnd = piece.text.last.map {
                "。！？.!?…".contains($0)
            } ?? false
            if piece.breakAfter || standalone || lineTextLen >= 30 ||
                lineSpan >= 7 || sentenceEnd {
                flush()
            }
        }
        flush()

        return rawLines.enumerated().map { idx, linePieces in
            var syllables: [LyricsSyllable] = []
            var builder = ""
            for (pIdx, piece) in linePieces.enumerated() {
                var display = piece.text
                if pIdx > 0 {
                    let prevText = linePieces[pIdx - 1].text
                    if prevText.hasSuffix("-") {
                        // 英文音节连字符：去掉连字符直接拼
                        if builder.hasSuffix("-") { builder.removeLast() }
                        if var lastSyl = syllables.last,
                           lastSyl.text.hasSuffix("-") {
                            lastSyl.text.removeLast()
                            syllables[syllables.count - 1] = lastSyl
                        }
                    } else if needsSpace(prev: prevText, next: piece.text) {
                        display = " " + display
                    }
                }
                syllables.append(LyricsSyllable(time: piece.time, text: display))
                builder += display
            }
            let start = linePieces.first?.time ?? 0
            let end: Double
            if idx + 1 < rawLines.count {
                end = rawLines[idx + 1].first?.time ?? start + 0.1
            } else {
                let guess = (linePieces.last?.time ?? start) + 3
                end = duration > start
                    ? min(max(guess, start + 0.5), max(duration, start + 0.5))
                    : guess
            }
            return LyricsDisplayLine(
                id: idx, start: start, end: max(end, start + 0.1),
                text: builder, syllables: syllables)
        }
    }

    /// 两片段间是否补空格：仅 ASCII 字母/数字相邻时补（CJK 直接拼）。
    private static func needsSpace(prev: String, next: String) -> Bool {
        guard let a = prev.last, let b = next.first else { return false }
        return a.isASCII && (a.isLetter || a.isNumber) &&
            b.isASCII && (b.isLetter || b.isNumber)
    }
}

/// 和弦模板匹配器（双端同一套模板与打分）。
enum LyricsChordRecognizer {
    private struct Template {
        let suffix: String
        let label: String
        let intervals: [Int]
        let prior: Double
    }

    private static let templates: [Template] = [
        Template(suffix: "", label: "大三和弦", intervals: [0, 4, 7], prior: 0),
        Template(suffix: "m", label: "小三和弦", intervals: [0, 3, 7], prior: 0),
        Template(suffix: "7", label: "属七和弦", intervals: [0, 4, 7, 10], prior: 0),
        Template(suffix: "maj7", label: "大七和弦", intervals: [0, 4, 7, 11], prior: 0.005),
        Template(suffix: "m7", label: "小七和弦", intervals: [0, 3, 7, 10], prior: 0),
        Template(suffix: "mMaj7", label: "小大七和弦", intervals: [0, 3, 7, 11], prior: 0.01),
        Template(suffix: "6", label: "大六和弦", intervals: [0, 4, 7, 9], prior: 0.01),
        Template(suffix: "m6", label: "小六和弦", intervals: [0, 3, 7, 9], prior: 0.01),
        Template(suffix: "dim", label: "减三和弦", intervals: [0, 3, 6], prior: 0),
        Template(suffix: "dim7", label: "减七和弦", intervals: [0, 3, 6, 9], prior: 0.005),
        Template(suffix: "m7b5", label: "半减七和弦", intervals: [0, 3, 6, 10], prior: 0.005),
        Template(suffix: "aug", label: "增三和弦", intervals: [0, 4, 8], prior: 0.005),
        Template(suffix: "sus4", label: "挂留四和弦", intervals: [0, 5, 7], prior: 0.01),
        Template(suffix: "sus2", label: "挂留二和弦", intervals: [0, 2, 7], prior: 0.01),
        Template(suffix: "add9", label: "加九和弦", intervals: [0, 4, 7, 2], prior: 0.015),
        Template(suffix: "9", label: "属九和弦", intervals: [0, 4, 7, 10, 2], prior: 0.01),
        Template(suffix: "m9", label: "小九和弦", intervals: [0, 3, 7, 10, 2], prior: 0.01),
        Template(suffix: "maj9", label: "大九和弦", intervals: [0, 4, 7, 11, 2], prior: 0.015),
        Template(suffix: "5", label: "五和弦", intervals: [0, 7], prior: 0.02),
    ]

    private static let sharpNames = [
        "C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B",
    ]
    private static let flatNames = [
        "C", "Db", "D", "Eb", "E", "F", "Gb", "G", "Ab", "A", "Bb", "B",
    ]

    /// 音级名：降号调（fifths<0）用降号拼写，其余升号。
    static func pitchClassName(_ pc: Int, keyFifths: Int) -> String {
        let normalized = ((pc % 12) + 12) % 12
        return keyFifths < 0 ? flatNames[normalized] : sharpNames[normalized]
    }

    /// weights 为 12 音级权重，bassPc 为低音音级（可空）。
    /// 无足够信息（全空/覆盖率太低）返回 nil；只有一个音级返回单音。
    static func recognize(weights: [Double], bassPc: Int?,
                          keyFifths: Int) -> LyricsChordInfo? {
        guard weights.count == 12,
              weights.allSatisfy({ $0.isFinite && $0 >= 0 })
        else { return nil }
        let bassPc = bassPc.flatMap { (0...11).contains($0) ? $0 : nil }
        let total = weights.reduce(0, +)
        guard total > 1e-9 else { return nil }
        let presentThreshold = total * 0.04
        let present = (0..<12).filter { weights[$0] > presentThreshold }
        if present.count == 1 {
            let pc = present[0]
            let name = pitchClassName(pc, keyFifths: keyFifths)
            return LyricsChordInfo(
                rootPc: pc, rootName: name, suffix: "", qualityLabel: "单音",
                bassPc: bassPc,
                bassName: bassPc.map { pitchClassName($0, keyFifths: keyFifths) },
                symbol: name, pitchClasses: [pc],
                confidence: 0.4, isSingleNote: true)
        }
        var bestScore = -Double.infinity
        var bestRoot = -1
        var bestTemplate: Template?
        var bestRatio = 0.0
        for root in 0..<12 {
            for template in templates {
                let pcs = template.intervals.map { (root + $0) % 12 }
                let ratio = pcs.reduce(0.0) { $0 + weights[$1] } / total
                let presentInTemplate = pcs.filter {
                    weights[$0] > presentThreshold
                }.count
                guard presentInTemplate >= 2 else { continue }
                let hasRoot = weights[root] > presentThreshold
                let thirdInterval = template.intervals.first { $0 == 3 || $0 == 4 }
                let hasThird = thirdInterval.map {
                    weights[(root + $0) % 12] > presentThreshold
                }
                if !hasRoot, hasThird == false { continue }
                var score = ratio * 0.72 +
                    Double(presentInTemplate) / Double(pcs.count) * 0.28
                if !hasRoot { score -= 0.12 }
                if hasThird == false { score -= 0.08 }
                if let fifth = template.intervals.first(where: {
                    $0 == 6 || $0 == 7 || $0 == 8
                }), weights[(root + fifth) % 12] <= presentThreshold {
                    score -= 0.03
                }
                score -= Double(max(0, pcs.count - 3)) * 0.015
                score -= template.prior
                score += weights[root] / total * 0.05
                if let bassPc {
                    if bassPc == root { score += 0.05 }
                    else if pcs.contains(bassPc) { score += 0.015 }
                    else { score -= 0.04 }
                }
                if score > bestScore {
                    bestScore = score
                    bestRoot = root
                    bestTemplate = template
                    bestRatio = ratio
                }
            }
        }
        guard let template = bestTemplate, bestRatio >= 0.42 else { return nil }
        let rootName = pitchClassName(bestRoot, keyFifths: keyFifths)
        let bassName = bassPc.map { pitchClassName($0, keyFifths: keyFifths) }
        let slash = bassPc != nil && bassPc != bestRoot &&
            weights[bassPc!] > total * 0.08
        return LyricsChordInfo(
            rootPc: bestRoot, rootName: rootName, suffix: template.suffix,
            qualityLabel: template.label, bassPc: bassPc, bassName: bassName,
            symbol: rootName + template.suffix +
                (slash ? "/\(bassName ?? "")" : ""),
            pitchClasses: template.intervals.map { (bestRoot + $0) % 12 },
            confidence: min(0.98, max(0, bestScore)))
    }
}

// ============================================================
// UI：编号模块卡（.1 当前和弦 / .2 同步歌词 / .3 和弦进行），
// 玻璃黑白灰，复用 Palette / ModuleCard。
// ============================================================

/// 歌词 + 和弦面板。调用方传 parsed 与播放 position（秒）即可；
/// 传 onSeek 后点歌词行/和弦段可跳转。
struct LyricsChordsView: View {
    private let parsed: CoreParsedMIDI?
    private let providedAnalysis: LyricsChordsAnalysis?
    let position: Double
    let pal: Palette
    var moduleNumber = "01"
    var isPlaying = true
    var onSeek: ((Double) -> Void)?

    @State private var follow = true
    /// 强指纹缓存键（后台算出）；与当前曲强指纹
    /// 一致才复用 cachedAnalysis。
    @State private var cachedStrongKey = ""
    @State private var cachedAnalysis: LyricsChordsAnalysis?
    @State private var lastTriggerKey = ""
    @State private var analysisGeneration = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.verticalSizeClass) private var vSizeClass

    /// 横屏紧凑档（iPhone 横屏 verticalSizeClass
    /// =.compact）：各段间距/大字/行高收一档，
    /// 半屏横屏一屏能同时看到和弦+进行+歌词头。
    private var compactHeight: Bool {
        vSizeClass == .compact
    }

    init(parsed: CoreParsedMIDI?, position: Double, pal: Palette,
         moduleNumber: String = "01", isPlaying: Bool = true,
         onSeek: ((Double) -> Void)? = nil) {
        self.parsed = parsed
        self.providedAnalysis = nil
        self.position = position
        self.pal = pal
        self.moduleNumber = moduleNumber
        self.isPlaying = isPlaying
        self.onSeek = onSeek
    }

    /// 调用方已预计算分析时走此入口，跳过指纹缓存。
    init(analysis: LyricsChordsAnalysis, position: Double, pal: Palette,
         moduleNumber: String = "01", isPlaying: Bool = true,
         onSeek: ((Double) -> Void)? = nil) {
        self.parsed = nil
        self.providedAnalysis = analysis
        self.position = position
        self.pal = pal
        self.moduleNumber = moduleNumber
        self.isPlaying = isPlaying
        self.onSeek = onSeek
    }

    /// 换曲触发键（只作 .task 重启触发，不作缓存
    /// 身份）：切歌时 engine.parsed 先变 nil 再落
    /// 新曲，触发键必变；缓存是否复用由后台算出
    /// 的内容强指纹决定（strongFingerprint），
    /// 弱字段撞车不会串用上一首分析。
    private var triggerKey: String {
        guard let parsed else { return "nil" }
        let notes = parsed.notes
        func sample(_ index: Int) -> String {
            guard notes.indices.contains(index) else { return "-" }
            let note = notes[index]
            return "\(note.pitch)@\(note.startTick)"
        }
        return [
            "\(parsed.duration)", "\(notes.count)",
            "\(parsed.lyrics.count)", "\(parsed.division)",
            sample(0), sample(notes.count / 4),
            sample(notes.count / 2),
            sample(notes.count * 3 / 4),
            sample(notes.count - 1),
            "\(parsed.lyrics.first?.text.hashValue ?? 0)",
            "\(parsed.lyrics.last?.text.hashValue ?? 0)",
            "\(parsed.title?.hashValue ?? 0)",
        ].joined(separator: "|")
    }

    private var analysis: LyricsChordsAnalysis {
        if let providedAnalysis { return providedAnalysis }
        // 后台分析未回前显示空，不在 body 主线程
        // 同步 analyze（大曲必卡播放调度），也不
        // 拿上一首的分析冒充当前曲。
        return cachedAnalysis ?? .empty
    }

    /// 后台分析未回（有曲但缓存空）：空态文案
    /// 说「正在分析」，不误报无歌词/无和弦。
    private var isAnalyzing: Bool {
        providedAnalysis == nil
            && cachedAnalysis == nil && parsed != nil
    }

    /// 后台算强指纹 + 分析，回主线程刷新（W5）。
    /// 强指纹与缓存一致（同曲重进面板）直接复用，
    /// 不重分析；代际校验防切歌后旧结果覆盖新曲。
    private func refreshCache() async {
        guard providedAnalysis == nil else { return }
        let trigger = triggerKey
        if trigger != lastTriggerKey {
            lastTriggerKey = trigger
            cachedAnalysis = nil
            // 强指纹必须随分析一起清：旧版只清分析，
            // 同内容曲目切走再切回（trigger 先变 nil
            // 再变回）时强指纹命中复用分支返回空分析，
            // cachedAnalysis 永不回填、永久「正在分析」。
            cachedStrongKey = ""
        }
        analysisGeneration += 1
        let generation = analysisGeneration
        let snapshot = parsed
        let knownStrongKey = cachedStrongKey
        let result = await Task.detached(
            priority: .userInitiated) {
            () -> (String, LyricsChordsAnalysis?)? in
            let strong = LyricsChordsAnalysis
                .strongFingerprint(snapshot)
            if strong == knownStrongKey {
                return (strong, nil)
            }
            return (strong,
                    LyricsChordsAnalysis.analyze(snapshot))
        }.value
        guard generation == analysisGeneration,
              let result else { return }
        cachedStrongKey = result.0
        if let fresh = result.1 {
            cachedAnalysis = fresh
        }
    }

    var body: some View {
        let analysis = self.analysis
        let currentLine = analysis.lineIndex(at: position)
        let currentSegment = analysis.segmentIndex(at: position)
        let currentMerged = analysis.mergedIndex(at: position)
        // D6 拍平：去编号 ModuleCard 卡层（旧版卡套
        // 卡：ModuleCard 圆角卡内再套玻璃块），三段
        // 只留小标题 + 内容直接铺在面板上；moduleNumber
        // 参数保留兼容调用方，不再显示编号。
        // 和弦进行条上移到歌词上方：旧版排在全部
        // 歌词行之后，几十行歌词把进行条顶到滚动
        // 末尾，跟随居中时根本看不见；现当前和弦
        // →进行条→歌词，进行条定高不随内容跳。
        // 叶子边距由调用方叶子层统一垫 dawMargin
        // 16，本视图内三段左缘齐平不再叠加边距
        // （叠加会成 32 与其它面板不对齐）。
        VStack(alignment: .leading,
               spacing: compactHeight ? 10 : 18) {
            flatSection("当前和弦") {
                currentChordBlock(analysis: analysis,
                                  currentSegment: currentSegment,
                                  currentMerged: currentMerged)
            }
            flatSection("和弦进行") {
                progressionBlock(analysis: analysis,
                                 currentMerged: currentMerged)
            }
            flatSection("同步歌词") {
                lyricsBlock(analysis: analysis, currentLine: currentLine)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: triggerKey) { await refreshCache() }
    }

    /// 拍平段头：无编号、无卡面，只小标题 + 内容。
    private func flatSection<Content: View>(
        _ title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading,
               spacing: compactHeight ? 5 : 8) {
            Text(title)
                .scaledFont(size: compactHeight ? 12 : 13,
                            weight: .bold,
                            relativeTo: .subheadline)
                .tracking(1)
                .foregroundStyle(pal.secondary)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - 当前和弦大字

    @ViewBuilder
    private func currentChordBlock(analysis: LyricsChordsAnalysis,
                                   currentSegment: Int,
                                   currentMerged: Int) -> some View {
        let segment = analysis.beatSegments.indices.contains(currentSegment)
            ? analysis.beatSegments[currentSegment] : nil
        let chord = segment?.chord
        let previous: LyricsChordInfo? = (chord == nil && currentSegment > 0)
            ? (0..<currentSegment).reversed()
                .compactMap { analysis.beatSegments[$0].chord }.first
            : nil
        let next = analysis.mergedSegments
            .dropFirst(max(0, currentMerged + 1))
            .first { $0.chord != nil && $0.chord?.symbol != chord?.symbol }?
            .chord
        let barChord: LyricsChordInfo? = segment.flatMap { seg in
            analysis.barChords.indices.contains(seg.bar - 1)
                ? analysis.barChords[seg.bar - 1] : nil
        }
        let keyFifths = parsed?.keySignatureSharps ?? 0

        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text(chord?.symbol ?? "—")
                    .scaledFont(
                        size: compactHeight ? 36 : 52,
                        weight: .heavy,
                        relativeTo: .largeTitle)
                    .foregroundStyle(pal.text)
                    .keyText(minScale: 0.55)
                    .accessibilityLabel("当前和弦 \(chord?.symbol ?? "无")")
                Text(chordDetail(chord: chord, previous: previous,
                                 keyFifths: keyFifths))
                    .scaledFont(size: 12, relativeTo: .footnote)
                    .foregroundStyle(pal.secondary)
                    .keyText()
                // chips 换行 + 预留行高：长和弦名双
                // chip 一行放不下时改纵排不挤压右侧
                // 小节拍；无 chip 时也留 22 高，
                // 本小节/下一出现消失不顶跳整段。
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        chordChips(barChord: barChord,
                                   next: next)
                    }
                    VStack(alignment: .leading,
                           spacing: 4) {
                        chordChips(barChord: barChord,
                                   next: next)
                    }
                }
                .frame(minHeight: 22, alignment: .leading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            VStack(alignment: .trailing, spacing: 4) {
                Text(segment.map { "\($0.bar).\($0.beat)" } ?? "-.-")
                    .scaledFont(
                        size: compactHeight ? 16 : 20,
                        weight: .bold, design: .monospaced,
                        relativeTo: .title3)
                    .foregroundStyle(pal.text)
                    .keyText()
                Text("小节.拍")
                    .scaledFont(size: 10, relativeTo: .caption)
                    .tracking(1.5)
                    .foregroundStyle(pal.faint)
                beatDots(beatsPerBar: analysis.beatsPerBar,
                         currentBeat: segment?.beat)
                Text(chord.map { "置信度 \(Int($0.confidence * 100))%" }
                     ?? "置信度 —")
                    .scaledFont(size: 11, design: .monospaced, relativeTo: .caption)
                    .foregroundStyle(pal.secondary)
                    .keyText()
            }
        }
        // D6：去内层玻璃卡面，内容直接铺面板（拍平）
        .padding(.vertical, 2)
    }

    private func chordDetail(chord: LyricsChordInfo?,
                             previous: LyricsChordInfo?,
                             keyFifths: Int) -> String {
        if let chord {
            var text = chord.qualityLabel + " · " + chord.pitchClasses
                .map { LyricsChordRecognizer.pitchClassName($0, keyFifths: keyFifths) }
                .joined(separator: " ")
            if chord.confidence < 0.55 { text += " · 不确定" }
            return text
        }
        if let previous { return "本拍无新和声 · 上一和弦 \(previous.symbol)" }
        return isAnalyzing ? "正在分析…"
            : "本拍无足够音高信息"
    }

    private func chip(_ text: String, highlighted: Bool) -> some View {
        Text(text)
            .scaledFont(size: 11, weight: highlighted ? .bold : .regular, relativeTo: .caption)
            .foregroundStyle(highlighted ? pal.onAccent : pal.secondary)
            .keyText(minScale: 0.7)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .frame(minHeight: 22)
            .background(highlighted ? pal.accent : pal.glassFill, in: Capsule())
    }

    @ViewBuilder
    private func chordChips(barChord: LyricsChordInfo?,
                            next: LyricsChordInfo?)
        -> some View {
        if let barChord {
            chip("本小节 \(barChord.symbol)",
                 highlighted: false)
        }
        if let next {
            chip("下一 \(next.symbol)", highlighted: true)
        }
    }

    /// 拍点每行封顶 8 个换行：12/8 等多拍号旧版
    /// 一行排满把右列撑宽、挤压左侧和弦大字；
    /// 总数封顶 32 防异常拍号把段高撑爆（当前
    /// 拍号文字仍在上方小节.拍显示，不丢信息）。
    private func beatDots(beatsPerBar: Int,
                          currentBeat: Int?) -> some View {
        let total = min(32, max(1, beatsPerBar))
        let rows = stride(from: 1, through: total, by: 8)
            .map { start in
                Array(start...min(total, start + 7))
            }
        return VStack(alignment: .trailing, spacing: 3) {
            ForEach(rows, id: \.first) { row in
                HStack(spacing: 4) {
                    ForEach(row, id: \.self) { beat in
                        let active = beat == currentBeat
                        let size: CGFloat = active
                            ? (compactHeight ? 7 : 8)
                            : (compactHeight ? 5 : 6)
                        Circle()
                            .fill(active
                                  ? pal.green
                                  : pal.faint.opacity(0.45))
                            .frame(width: size, height: size)
                    }
                }
            }
        }
    }

    // MARK: - 同步歌词

    @ViewBuilder
    private func lyricsBlock(analysis: LyricsChordsAnalysis,
                             currentLine: Int) -> some View {
        HStack(spacing: 8) {
            Text(analysis.lines.isEmpty
                 ? (isAnalyzing ? "正在分析歌词…"
                    : "此曲无歌词事件")
                 : "共 \(analysis.lines.count) 行" +
                   (currentLine >= 0 ? " · 第 \(currentLine + 1) 行" : " · 前奏"))
                .scaledFont(size: 11, relativeTo: .caption)
                .foregroundStyle(pal.secondary)
                .keyText()
            Spacer(minLength: 0)
            Button {
                follow.toggle()
            } label: {
                Text(follow ? "跟随中" : "跟随")
                    .scaledFont(size: 11, weight: .bold, relativeTo: .caption)
                    .foregroundStyle(follow ? pal.onAccent : pal.secondary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(follow ? pal.accent : pal.glassFill,
                                in: Capsule())
                    .contentShape(Capsule())
                    // 视觉约 30 高，命中纵向扩 7 达
                    // 44（旧版仅约 21 高点不准）；
                    // 头行定高 44 让扩张落在行内。
                    .expandedTouchTarget(vertical: 7)
            }
            .buttonStyle(PressScaleButtonStyle())
            .accessibilityLabel("歌词自动滚动跟随开关")
            .accessibilityValue(follow ? "已开启" : "已关闭")
        }
        .frame(minHeight: 44)

        if analysis.lines.isEmpty {
            Text(isAnalyzing
                 ? "分析完成后，歌词会跟着播放滚动"
                 : "导入带歌词的 MIDI 后，这里会跟着播放滚动")
                .scaledFont(size: 12, relativeTo: .footnote)
                .foregroundStyle(pal.faint)
                .frame(maxWidth: .infinity,
                       minHeight: compactHeight ? 36 : 44,
                       alignment: .leading)
        } else {
            // D6：去内层固定高 220 嵌套滚动——歌词行
            // 直接铺进外层滚动（两调用方均 ScrollView
            // 包裹），ScrollViewReader 的 proxy 滚动外层，
            // 跟随当前行居中不变；不再卡套卡、不用在
            // 220 高小窗里抢手势。行 id 加前缀防与外层
            // 其它 id 撞车。
            ScrollViewReader { proxy in
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(analysis.lines) { line in
                        lyricRow(line: line,
                                 isCurrent: line.id == currentLine,
                                 isPast: line.id < currentLine)
                            .id("lyric-\(line.id)")
                    }
                }
                .onAppear {
                    if follow, currentLine >= 0 {
                        proxy.scrollTo("lyric-\(currentLine)",
                                       anchor: .center)
                    }
                }
                .onChange(of: currentLine) { _, newValue in
                    guard follow, newValue >= 0 else { return }
                    withAnimation(UI2Motion.resolve(
                        reduceMotion: reduceMotion,
                        .easeInOut(duration: 0.35))) {
                        proxy.scrollTo("lyric-\(newValue)",
                                       anchor: .center)
                    }
                }
            }
        }
    }

    private func lyricRow(line: LyricsDisplayLine, isCurrent: Bool,
                          isPast: Bool) -> some View {
        Button {
            onSeek?(line.start)
        } label: {
            HStack(alignment: .center, spacing: 8) {
                Circle()
                    .fill(isCurrent ? pal.green
                          : pal.faint.opacity(isPast ? 0.5 : 0.25))
                    .frame(width: 6, height: 6)
                VStack(alignment: .leading, spacing: 4) {
                    // 行高不跳：全行同字号/同行距，
                    // 当前行只靠字重/颜色/底色区分
                    // （旧版当前 18/非当前 14+内距差
                    // +进度条有无，换行瞬间整列跳高
                    // 跟随滚动抖动）；进度条全行预留
                    // 3 高，非当前行透明占位。
                    Text(lyricAttributed(line: line, isCurrent: isCurrent,
                                         isPast: isPast))
                        .font(.system(
                            size: compactHeight ? 15 : 16,
                            weight: isCurrent ? .bold : .regular))
                        .lineSpacing(3)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    let fraction = isCurrent
                        ? min(1, max(0, (position - line.start) /
                            max(0.1, line.end - line.start)))
                        : 0
                    Capsule()
                        .fill(isCurrent
                              ? pal.faint.opacity(0.25)
                              : Color.clear)
                        .overlay(alignment: .leading) {
                            Capsule().fill(pal.accent)
                                .scaleEffect(
                                    x: max(0.001, fraction),
                                    y: 1, anchor: .leading)
                                .opacity(isCurrent ? 1 : 0)
                        }
                        .clipShape(Capsule())
                        .frame(height: 3)
                }
                Text(formatTime(line.start))
                    .scaledFont(size: 10, design: .monospaced, relativeTo: .caption)
                    .foregroundStyle(isCurrent ? pal.secondary : pal.faint)
                    .keyText()
            }
            .padding(.horizontal, 8)
            .padding(.vertical, compactHeight ? 6 : 8)
            // 单行行高定格：当前/非当前同高，
            // 多行歌词按内容增高但换行不跳
            .frame(minHeight: compactHeight ? 44 : 52)
            .background(isCurrent ? pal.greenSoft : Color.clear,
                        in: RoundedRectangle(cornerRadius: DesignTokens.smallCardRadius,
                                             style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: DesignTokens.smallCardRadius,
                                           style: .continuous))
        }
        .buttonStyle(PressScaleButtonStyle())
        .disabled(onSeek == nil)
        .accessibilityLabel("歌词 \(line.text)")
    }

    /// 当前行内已唱音节亮、未唱暗；非当前行整行统一灰阶。
    private func lyricAttributed(line: LyricsDisplayLine, isCurrent: Bool,
                                 isPast: Bool) -> AttributedString {
        guard isCurrent else {
            var whole = AttributedString(line.text)
            whole.foregroundColor = isPast ? pal.faint : pal.secondary
            return whole
        }
        var result = AttributedString()
        for syllable in line.syllables {
            var part = AttributedString(syllable.text)
            let sung = position >= syllable.time
            part.foregroundColor = sung ? pal.text : pal.faint
            part.font = .system(size: compactHeight ? 15 : 16,
                                weight: sung ? .heavy : .bold)
            result += part
        }
        return result
    }

    // MARK: - 和弦进行

    @ViewBuilder
    private func progressionBlock(analysis: LyricsChordsAnalysis,
                                  currentMerged: Int) -> some View {
        let segments = analysis.mergedSegments.filter { $0.chord != nil }
        // 进行条定高：空态/有段/分析加载前后同高，
        // 不把下方歌词顶上顶下（横屏紧凑 50）
        let stripHeight: CGFloat = compactHeight ? 50 : 58
        if segments.isEmpty {
            Text(isAnalyzing
                 ? "正在分析…"
                 : "无可识别和弦（纯打击乐或音符过少）")
                .scaledFont(size: 12, relativeTo: .footnote)
                .foregroundStyle(pal.faint)
                .frame(height: stripHeight)
                .frame(maxWidth: .infinity,
                       alignment: .leading)
        } else {
            let currentId = analysis.mergedSegments.indices.contains(currentMerged)
                ? analysis.mergedSegments[currentMerged].id : -1
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 8) {
                        ForEach(segments) { seg in
                            let isCurrent = seg.id == currentId
                            Button {
                                onSeek?(seg.start)
                            } label: {
                                VStack(spacing: 2) {
                                    Text(seg.chord?.symbol ?? "—")
                                        .font(.system(
                                            size: compactHeight
                                                ? 15 : 17,
                                            weight: .heavy))
                                        .foregroundStyle(isCurrent
                                                         ? pal.onAccent
                                                         : pal.text)
                                        .keyText(minScale: 0.7)
                                    Text("第\(seg.bar)小节·\(seg.beat)拍")
                                        .scaledFont(size: 10, relativeTo: .caption)
                                        .foregroundStyle(isCurrent
                                            ? pal.onAccent.opacity(0.75)
                                            : pal.faint)
                                        .keyText(minScale: 0.7)
                                }
                                .padding(.horizontal,
                                         compactHeight ? 10 : 12)
                                .padding(.vertical,
                                         compactHeight ? 6 : 8)
                                .frame(minWidth: 60,
                                       maxWidth: 150)
                                .background(isCurrent ? pal.accent
                                            : pal.glassFill,
                                            in: RoundedRectangle(
                                                cornerRadius: DesignTokens.smallCardRadius,
                                                style: .continuous))
                                .overlay(RoundedRectangle(
                                    cornerRadius: DesignTokens.smallCardRadius, style: .continuous)
                                    .stroke(LinearGradient(
                                        colors: [isCurrent ? .clear
                                                 : pal.glassHighlight,
                                                 .clear],
                                        startPoint: .top, endPoint: .bottom),
                                        lineWidth: 1))
                            }
                            .buttonStyle(PressScaleButtonStyle())
                            .disabled(onSeek == nil)
                            .id(seg.id)
                        }
                    }
                    .padding(.vertical, 2)
                }
                .frame(height: stripHeight)
                .scrollEdgeGradientBlur(
                    axis: .horizontal,
                    leading: 24, trailing: 24)
                .onChange(of: currentId) { _, newValue in
                    guard follow, newValue >= 0 else { return }
                    withAnimation(UI2Motion.resolve(
                        reduceMotion: reduceMotion,
                        .easeInOut(duration: 0.35))) {
                        proxy.scrollTo(newValue, anchor: .center)
                    }
                }
            }
        }
    }

    private func formatTime(_ seconds: Double) -> String {
        // 与全 App 同口径（旧版截断秒且 NaN/无穷
        // 时 Int() 直接 trap，畸形 tempo 可达）
        CoreTimeFormat.string(seconds)
    }
}
