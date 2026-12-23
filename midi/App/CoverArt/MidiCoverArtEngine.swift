import SwiftUI
import PhotosUI

/// MIDI 程序化艺术封面引擎（废弃密排卷帘缩略图）。
/// 输入签名确定性生成：同曲跨启动/跨设备封面一致。
struct MidiCoverSignature: Codable {
    let fingerprint: String
    let bpm: Double
    let noteDensity: Double
    let avgPitch: Double
    let trackCount: Int
    /// 12 维 C→B 归一化占比
    let pitchClassHistogram: [Double]
    /// 40 段归一化力度/密度
    let energyTimeline: [Double]
    let melodyPreviewNotes: [MelodyNote]

    struct MelodyNote: Codable {
        let timeRatio: Double
        let pitchRatio: Double
        let durationRatio: Double
        let layer: Int
    }

    var hash: UInt64 { coverHash(fingerprint) }
    var palette: CoverPalette {
        CoverPalette.select(bpm: bpm, noteDensity: noteDensity,
                            trackCount: trackCount, hash: hash)
    }
    var template: CoverTemplate {
        CoverTemplate.allCases[Int(hash >> 8)
            % CoverTemplate.allCases.count]
    }
}

enum CoverTemplate: String, CaseIterable, Identifiable {
    case ribbonRoll, harmonicRing, noteblockMosaic, sonicContour
    var id: String { rawValue }
    var title: String {
        switch self {
        case .ribbonRoll: return "光带卷帘"
        case .harmonicRing: return "声纹同心环"
        case .noteblockMosaic: return "音符块浮雕"
        case .sonicContour: return "液态波纹"
        }
    }
}

enum MidiCoverArtEngine {
    // MARK: - 签名提取（后台）

    /// 签名提取：内存缓存 → 磁盘 sidecar（免哈希免解析）
    /// → 后台真提取。缓存键 track.id + 文件大小/mtime 戳，
    /// 文件被替换/重命名后戳变自动失效，不喂旧封面。
    /// 同曲并发请求合并为一次提取（大卡+缩略图+Dock
    /// 同屏三处不再各解析一遍全曲）。
    static func extractSignature(track: CoreTrack) async
        -> MidiCoverSignature? {
        let stamp = fileStamp(track.url)
        let cacheKey = track.id + "|" + stamp
        if let hit = CoverCache.shared.signature(for: cacheKey) {
            return hit
        }
        return await CoverCache.shared.task(for: cacheKey) {
            await Task.detached(priority: .utility) {
                if let disk = loadDiskSignature(
                    trackID: track.id, stamp: stamp) {
                    return disk
                }
                let key = CoreSyncKeys.fingerprintKey(of: track)
                let fingerprint = CoreSyncKeys
                    .parseKey(key)?.fingerprint ?? key
                guard let data = try? Data(contentsOf: track.url),
                      let parsed = try? CoreParsedMIDI.parse(data)
                else { return nil }
                let signature = makeSignature(
                    fingerprint: fingerprint, parsed: parsed)
                saveDiskSignature(signature, trackID: track.id,
                                  stamp: stamp)
                return signature
            }.value
        }
    }

    /// 文件戳：大小 + 修改时间（秒），读不到退空串
    /// （空戳只走内存缓存，不写磁盘索引防串曲）。
    static func fileStamp(_ url: URL) -> String {
        let attrs = try? FileManager.default
            .attributesOfItem(atPath: url.path)
        let size = (attrs?[.size] as? NSNumber)?.int64Value ?? -1
        let mtime = (attrs?[.modificationDate] as? Date)?
            .timeIntervalSince1970 ?? -1
        return "\(size)-\(Int(mtime))"
    }

    // MARK: 签名磁盘缓存（sidecar + trackID 索引）

    struct DiskIndexEntry: Codable {
        let fingerprint: String
        let stamp: String
    }

    static var diskIndexURLForCache: URL { diskIndexURL }

    private static var diskIndexURL: URL {
        cacheDirectory.appendingPathComponent("index_v1.json")
    }

    private static func signatureURL(fingerprint: String) -> URL {
        cacheDirectory.appendingPathComponent(
            "\(fingerprint)_sig_v1.json")
    }

    private static func loadDiskSignature(trackID: String,
                                          stamp: String)
        -> MidiCoverSignature? {
        guard !stamp.hasPrefix("-"),
              let indexData = try? Data(contentsOf: diskIndexURL),
              let index = try? JSONDecoder().decode(
                [String: DiskIndexEntry].self, from: indexData),
              let entry = index[trackID], entry.stamp == stamp,
              let data = try? Data(contentsOf: signatureURL(
                fingerprint: entry.fingerprint)),
              let signature = try? JSONDecoder().decode(
                MidiCoverSignature.self, from: data),
              signature.fingerprint == entry.fingerprint
        else { return nil }
        return signature
    }

    private static func saveDiskSignature(
        _ signature: MidiCoverSignature,
        trackID: String, stamp: String) {
        guard !stamp.hasPrefix("-") else { return }
        if let data = try? JSONEncoder().encode(signature) {
            try? data.write(
                to: signatureURL(
                    fingerprint: signature.fingerprint),
                options: .atomic)
        }
        CoverCache.shared.updateDiskIndex { index in
            index[trackID] = DiskIndexEntry(
                fingerprint: signature.fingerprint, stamp: stamp)
        }
    }

    /// 读已渲染封面 PNG（内存 Data 缓存 → 磁盘），
    /// 无缓存返回 nil，调用方走 Canvas 实时绘制。
    static func cachedCoverImage(fingerprint: String) async
        -> UIImage? {
        if let data = CoverCache.shared.pngData(
            for: fingerprint) {
            return UIImage(data: data)
        }
        let url = cacheURL(fingerprint: fingerprint)
        let data = await Task.detached(priority: .utility) {
            try? Data(contentsOf: url)
        }.value
        guard let data else { return nil }
        CoverCache.shared.storePNGData(data, for: fingerprint)
        return UIImage(data: data)
    }

    private static func makeSignature(fingerprint: String,
                                      parsed: CoreParsedMIDI)
        -> MidiCoverSignature {
        let notes = parsed.notes
        let duration = max(parsed.duration, 0.001)
        let bpm = parsed.bpm(atSeconds: 0)
        var histogram = [Double](repeating: 0, count: 12)
        var pitchSum = 0.0
        for note in notes {
            histogram[((note.pitch % 12) + 12) % 12] += 1
            pitchSum += Double(note.pitch)
        }
        let total = max(Double(notes.count), 1)
        histogram = histogram.map { $0 / total }
        // 能量线：40 段力度加权密度，归一化
        let segments = 40
        var energy = [Double](repeating: 0, count: segments)
        for note in notes {
            let idx = min(segments - 1,
                          max(0, Int(note.start / duration
                                     * Double(segments))))
            energy[idx] += Double(note.velocity) / 127
        }
        let peak = max(energy.max() ?? 1, 0.001)
        energy = energy.map { $0 / peak }
        // 主旋律精选：非鼓、力度高权重，取前 100 按时间排
        let ranked = notes
            .filter { $0.channel != 9 }
            .sorted { $0.velocity > $1.velocity }
            .prefix(100)
            .sorted { $0.start < $1.start }
        let pitchRange = max(Double(parsed.maxPitch
                                    - parsed.minPitch), 1)
        let melody = ranked.map { note in
            MidiCoverSignature.MelodyNote(
                timeRatio: min(max(note.start / duration, 0), 1),
                pitchRatio: (Double(note.pitch - parsed.minPitch)
                             / pitchRange),
                durationRatio: min(max((note.end - note.start)
                                       / duration, 0.004), 0.2),
                layer: note.velocity >= 96 ? 1 : 0)
        }
        return MidiCoverSignature(
            fingerprint: fingerprint,
            bpm: bpm.isFinite ? bpm : 120,
            noteDensity: Double(notes.count) / duration,
            avgPitch: notes.isEmpty ? 60 : pitchSum / total,
            trackCount: parsed.channels.count,
            pitchClassHistogram: histogram,
            energyTimeline: energy,
            melodyPreviewNotes: melody)
    }

    // MARK: - 缓存与渲染

    static var cacheDirectory: URL {
        let base = FileManager.default.urls(
            for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("Covers",
                                              isDirectory: true)
        try? FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func cacheURL(fingerprint: String) -> URL {
        cacheDirectory.appendingPathComponent(
            "\(fingerprint)_v1.png")
    }

    static func customURL(fingerprint: String) -> URL {
        cacheDirectory.appendingPathComponent(
            "\(fingerprint)_custom.jpg")
    }

    /// 模板覆盖（长按切换）持久化
    static func templateOverride(fingerprint: String)
        -> CoverTemplate? {
        guard let raw = UserDefaults.standard.string(
            forKey: "coverTemplate-\(fingerprint)") else { return nil }
        return CoverTemplate(rawValue: raw)
    }

    static func setTemplateOverride(_ template: CoverTemplate?,
                                    fingerprint: String) {
        let key = "coverTemplate-\(fingerprint)"
        if let template {
            UserDefaults.standard.set(template.rawValue, forKey: key)
        } else {
            UserDefaults.standard.removeObject(forKey: key)
        }
        CoverCache.shared.evictPNG(for: fingerprint)
        try? FileManager.default.removeItem(
            at: cacheURL(fingerprint: fingerprint))
    }

    /// ImageRenderer 守则：@MainActor 懒渲染 300×300
    /// scale=2.0 精确 600×600；pngData+落盘回后台。
    @MainActor
    static func renderAndCache(signature: MidiCoverSignature,
                               template: CoverTemplate) {
        let url = cacheURL(fingerprint: signature.fingerprint)
        guard !FileManager.default.fileExists(atPath: url.path)
        else { return }
        let content = CoverArtCanvas(signature: signature,
                                     template: template)
            .frame(width: 300, height: 300)
        let renderer = ImageRenderer(content: content)
        renderer.scale = 2.0
        guard let image = renderer.uiImage else { return }
        Task.detached(priority: .utility) {
            if let data = image.pngData() {
                CoverCache.shared.storePNGData(
                    data, for: signature.fingerprint)
                try? data.write(to: url, options: .atomic)
            }
        }
    }

    /// 保存相册自定义封面（后台写盘），返回兜底色盘。
    static func saveCustomCover(data: Data, fingerprint: String)
        async -> CoverPalette? {
        guard let image = UIImage(data: data) else { return nil }
        let palette = CoverPalette.fromCustomImage(image)
        let url = customURL(fingerprint: fingerprint)
        await Task.detached(priority: .utility) {
            try? data.write(to: url, options: .atomic)
        }.value
        return palette
    }
}


/// 封面内存缓存（签名 / PNG Data / 在途提取合并 /
/// 磁盘索引串行写），NSLock 保护，容量封顶防长列表
/// 无限涨内存：签名 256 首、PNG 64 张，超限整体清空
/// （磁盘缓存仍在，清内存不丢封面）。
final class CoverCache: @unchecked Sendable {
    static let shared = CoverCache()
    private let lock = NSLock()
    private var signatures: [String: MidiCoverSignature] = [:]
    private var pngDatas: [String: Data] = [:]
    private var inFlight: [String: Task<MidiCoverSignature?,
                                        Never>] = [:]

    func signature(for key: String) -> MidiCoverSignature? {
        lock.lock(); defer { lock.unlock() }
        return signatures[key]
    }

    /// 同键并发合并：已有在途任务直接等同一结果。
    func task(for key: String,
              work: @escaping () async -> MidiCoverSignature?)
        async -> MidiCoverSignature? {
        lock.lock()
        if let existing = inFlight[key] {
            lock.unlock()
            return await existing.value
        }
        let created = Task { await work() }
        inFlight[key] = created
        lock.unlock()
        let result = await created.value
        lock.lock()
        inFlight[key] = nil
        if let result {
            if signatures.count >= 256 { signatures.removeAll() }
            signatures[key] = result
        }
        lock.unlock()
        return result
    }

    func pngData(for fingerprint: String) -> Data? {
        lock.lock(); defer { lock.unlock() }
        return pngDatas[fingerprint]
    }

    func storePNGData(_ data: Data, for fingerprint: String) {
        lock.lock(); defer { lock.unlock() }
        if pngDatas.count >= 64 { pngDatas.removeAll() }
        pngDatas[fingerprint] = data
    }

    func evictPNG(for fingerprint: String) {
        lock.lock(); defer { lock.unlock() }
        pngDatas[fingerprint] = nil
    }

    /// 磁盘索引读-改-写串行化，防并发提取互相覆盖。
    func updateDiskIndex(
        _ mutate: (inout [String: MidiCoverArtEngine
            .DiskIndexEntry]) -> Void) {
        lock.lock(); defer { lock.unlock() }
        let url = MidiCoverArtEngine.diskIndexURLForCache
        var index = (try? Data(contentsOf: url)).flatMap {
            try? JSONDecoder().decode(
                [String: MidiCoverArtEngine.DiskIndexEntry].self,
                from: $0)
        } ?? [:]
        mutate(&index)
        if let data = try? JSONEncoder().encode(index) {
            try? data.write(to: url, options: .atomic)
        }
    }
}

/// 封面画布：MeshGradient 打底 + 颗粒 + 模板主视觉，
/// 底部 28% 安全区压暗留标题/白播放键。
struct CoverArtCanvas: View {
    let signature: MidiCoverSignature
    let template: CoverTemplate

    private var palette: CoverPalette { signature.palette }

    var body: some View {
        ZStack {
            MeshGradient(
                width: 3, height: 3,
                points: [
                    SIMD2(0, 0), SIMD2(0.5, 0), SIMD2(1, 0),
                    SIMD2(0, 0.5), SIMD2(0.5, 0.5), SIMD2(1, 0.5),
                    SIMD2(0, 1), SIMD2(0.5, 1), SIMD2(1, 1),
                ],
                colors: palette.meshColors)
            templateLayer
            // 程序化颗粒 0.035 消色带（确定性伪随机点）
            Canvas { context, size in
                var seed = signature.hash
                for _ in 0..<900 {
                    seed = seed &* 6364136223846793005
                        &+ 1442695040888963407
                    let x = Double((seed >> 33) % 1000) / 1000
                        * size.width
                    seed = seed &* 6364136223846793005
                        &+ 1442695040888963407
                    let y = Double((seed >> 33) % 1000) / 1000
                        * size.height
                    context.fill(
                        Path(CGRect(x: x, y: y, width: 1.2,
                                    height: 1.2)),
                        with: .color(.white.opacity(0.035)))
                }
            }
            // 底部 28% 安全区融进 cardBottomMeltColor
            LinearGradient(
                colors: [.clear,
                         palette.cardBottomMeltColor.opacity(0.88)],
                startPoint: UnitPoint(x: 0.5, y: 0.62),
                endPoint: .bottom)
        }
    }

    @ViewBuilder
    private var templateLayer: some View {
        switch template {
        case .ribbonRoll: ribbonRoll
        case .harmonicRing: harmonicRing
        case .noteblockMosaic: noteblockMosaic
        case .sonicContour: sonicContour
        }
    }

    /// 抽象卷帘光带：伴奏低透模糊、主旋律高亮胶囊
    private var ribbonRoll: some View {
        Canvas { context, size in
            let usableH = size.height * 0.68
            for note in signature.melodyPreviewNotes {
                let x = note.timeRatio * size.width
                let y = (1 - note.pitchRatio) * usableH
                    + size.height * 0.06
                let w = max(note.durationRatio * size.width, 14)
                let h: CGFloat = note.layer == 1 ? 9 : 6
                let rect = CGRect(x: x, y: y, width: w, height: h)
                let color = note.layer == 1
                    ? Color.white.opacity(0.85)
                    : palette.accentColor.opacity(0.35)
                context.fill(Path(roundedRect: rect,
                                  cornerRadius: h / 2),
                             with: .color(color))
            }
        }
    }

    /// 声纹同心环：3 圈细环 + 12 音高扇区发光弧
    private var harmonicRing: some View {
        Canvas { context, size in
            let center = CGPoint(x: size.width / 2,
                                 y: size.height * 0.38)
            let maxR = min(size.width, size.height) * 0.34
            for ring in 1...3 {
                let r = maxR * Double(ring) / 3
                let rect = CGRect(x: center.x - r, y: center.y - r,
                                  width: r * 2, height: r * 2)
                context.stroke(Path(ellipseIn: rect),
                               with: .color(.white.opacity(0.22)),
                               lineWidth: 1)
            }
            let peak = max(signature.pitchClassHistogram.max()
                           ?? 1, 0.001)
            for (i, value) in signature.pitchClassHistogram
                .enumerated() {
                let strength = value / peak
                guard strength > 0.02 else { continue }
                let start = Angle(degrees: Double(i) * 30 - 90)
                let sweep = Angle(degrees: 8 + strength * 18)
                var path = Path()
                path.addArc(center: center, radius: maxR,
                            startAngle: start,
                            endAngle: start + sweep,
                            clockwise: false)
                context.stroke(
                    path,
                    with: .color(palette.accentColor
                        .opacity(0.35 + strength * 0.6)),
                    style: StrokeStyle(lineWidth: 5,
                                       lineCap: .round))
            }
            let dot = CGRect(x: center.x - 5, y: center.y - 5,
                             width: 10, height: 10)
            context.fill(Path(ellipseIn: dot),
                         with: .color(.white.opacity(0.9)))
        }
    }

    /// 音符块浮雕：6×6 磨砂方格，亮度/缩放随能量线
    private var noteblockMosaic: some View {
        Canvas { context, size in
            let grid = 6
            let area = min(size.width, size.height) * 0.72
            let cell = area / Double(grid)
            let originX = (size.width - area) / 2
            let originY = size.height * 0.08
            for row in 0..<grid {
                for col in 0..<grid {
                    let idx = (row * grid + col)
                        % max(signature.energyTimeline.count, 1)
                    let energy = signature.energyTimeline.isEmpty
                        ? 0.3 : signature.energyTimeline[idx]
                    let inset = cell * (0.30 - energy * 0.18)
                    let rect = CGRect(
                        x: originX + Double(col) * cell + inset,
                        y: originY + Double(row) * cell + inset,
                        width: cell - inset * 2,
                        height: cell - inset * 2)
                    context.fill(
                        Path(roundedRect: rect,
                             cornerRadius: cell * 0.22),
                        with: .color(.white
                            .opacity(0.10 + energy * 0.55)))
                }
            }
        }
    }

    /// 液态波纹：能量线平滑插值 3 条堆叠波浪剪影
    private var sonicContour: some View {
        Canvas { context, size in
            let energy = signature.energyTimeline
            guard energy.count > 1 else { return }
            for layer in 0..<3 {
                let baseY = size.height
                    * (0.34 + Double(layer) * 0.14)
                let amp = size.height * (0.16
                                         - Double(layer) * 0.03)
                var path = Path()
                path.move(to: CGPoint(x: 0, y: baseY))
                for (i, value) in energy.enumerated() {
                    let x = Double(i) / Double(energy.count - 1)
                        * size.width
                    let y = baseY - value * amp
                        + Double(layer) * 6
                    path.addLine(to: CGPoint(x: x, y: y))
                }
                path.addLine(to: CGPoint(x: size.width,
                                         y: size.height * 0.78))
                path.addLine(to: CGPoint(x: 0,
                                         y: size.height * 0.78))
                path.closeSubpath()
                context.fill(
                    path,
                    with: .color(palette.accentColor
                        .opacity(0.30 - Double(layer) * 0.08)))
                context.stroke(
                    path,
                    with: .color(.white.opacity(0.35)),
                    lineWidth: 0.5)
            }
        }
    }
}

/// 封面视图：缓存图/自定义图/实时模板三级回填，
/// 长按切换模板或导入相册自定义封面。
struct CoverArtView: View, Equatable {
    /// 只比 track.id + 菜单开关：position 20fps 发布时
    /// 父视图重算，封面 Canvas 不跟着重绘（调用方
    /// 须加 .equatable()）。onPalette 闭包不参与比较，
    /// 同曲回调语义不变。
    static func == (lhs: CoverArtView,
                    rhs: CoverArtView) -> Bool {
        lhs.track.id == rhs.track.id
            && lhs.track.noteCount == rhs.track.noteCount
            && lhs.track.duration == rhs.track.duration
            && lhs.menuEnabled == rhs.menuEnabled
            && lhs.monoGray == rhs.monoGray
    }
    let track: CoreTrack
    var onPalette: ((CoverPalette) -> Void)? = nil
    /// Dock 圆钮内禁用长按菜单（与点击冲突），大卡启用
    var menuEnabled = true
    /// 黑白单色+封面灰度开关（init 时捕获进 Equatable，
    /// 主题切换时父视图重建本视图、新值参与比较，
    /// 防 .equatable() 挡住灰度切换）
    var monoGray: Bool = UI2ThemeStore.shared.isMono
        && UI2ThemeStore.shared.monoCoverGray

    @State private var signature: MidiCoverSignature?
    @State private var customImage: UIImage?
    @State private var cachedImage: UIImage?
    @State private var appeared = false
    @Environment(\.accessibilityReduceMotion)
    private var reduceMotion
    @State private var templateOverride: CoverTemplate?
    @State private var showPhotoPicker = false
    @State private var photoItem: PhotosPickerItem?

    var body: some View {
        ZStack {
            if let customImage {
                Image(uiImage: customImage)
                    .resizable()
                    .scaledToFill()
            } else if let cachedImage {
                // 磁盘/内存 PNG 真读：免 Canvas 重绘
                Image(uiImage: cachedImage)
                    .resizable()
                    .scaledToFill()
            } else if let signature {
                CoverArtCanvas(
                    signature: signature,
                    template: templateOverride ?? signature.template)
            } else {
                MeshGradient(
                    width: 3, height: 3,
                    points: [
                        SIMD2(0, 0), SIMD2(0.5, 0), SIMD2(1, 0),
                        SIMD2(0, 0.5), SIMD2(0.5, 0.5), SIMD2(1, 0.5),
                        SIMD2(0, 1), SIMD2(0.5, 1), SIMD2(1, 1),
                    ],
                    colors: CoverPalette.fallback.meshColors)
            }
        }
        .clipped()
        .saturation(monoGray ? 0 : 1)
        .opacity(appeared ? 1 : 0.35)
        .animation(UI2Motion.resolve(
            reduceMotion: reduceMotion,
            .easeInOut(duration: 0.35)), value: appeared)
        .task(id: "\(track.id)|\(track.noteCount)"
              + "|\(track.duration)") { await load() }
        .contextMenu {
            if menuEnabled {
            ForEach(CoverTemplate.allCases) { template in
                Button(template.title) {
                    applyTemplate(template)
                }
            }
            Button("导入相册封面") { showPhotoPicker = true }
            if customImage != nil {
                Button("恢复程序化封面", role: .destructive) {
                    removeCustom()
                }
            }
            }
        }
        .photosPicker(isPresented: $showPhotoPicker,
                      selection: $photoItem,
                      matching: .images)
        .onChange(of: photoItem) { _, item in
            guard let item else { return }
            Task { await importCustom(item) }
        }
    }

    private func load() async {
        appeared = false
        // 切歌先清旧图：新封面就绪前显占位，提取失败
        // 也不残留上一首封面/自定义图冒充当前曲。
        signature = nil
        customImage = nil
        cachedImage = nil
        templateOverride = nil
        guard let sig = await MidiCoverArtEngine
            .extractSignature(track: track) else {
            appeared = true
            return
        }
        guard !Task.isCancelled else { return }
        signature = sig
        templateOverride = MidiCoverArtEngine
            .templateOverride(fingerprint: sig.fingerprint)
        let custom = MidiCoverArtEngine
            .customURL(fingerprint: sig.fingerprint)
        if let data = try? Data(contentsOf: custom),
           let image = UIImage(data: data) {
            customImage = image
            cachedImage = nil
            onPalette?(CoverPalette.fromCustomImage(image))
        } else {
            onPalette?(sig.palette)
            // 先读缓存 PNG 真图，读不到才 Canvas 绘制
            // 并回填缓存（下次冷启动直接读图）
            let image = await MidiCoverArtEngine
                .cachedCoverImage(fingerprint: sig.fingerprint)
            guard !Task.isCancelled else { return }
            cachedImage = image
            if cachedImage == nil {
                MidiCoverArtEngine.renderAndCache(
                    signature: sig,
                    template: templateOverride ?? sig.template)
            }
        }
        appeared = true
    }

    private func applyTemplate(_ template: CoverTemplate) {
        guard let signature else { return }
        cachedImage = nil
        templateOverride = template
        MidiCoverArtEngine.setTemplateOverride(
            template, fingerprint: signature.fingerprint)
        MidiCoverArtEngine.renderAndCache(signature: signature,
                                          template: template)
    }

    private func importCustom(_ item: PhotosPickerItem) async {
        guard let signature,
              let data = try? await item.loadTransferable(
                type: Data.self),
              let palette = await MidiCoverArtEngine
                .saveCustomCover(data: data,
                                 fingerprint: signature.fingerprint)
        else { return }
        customImage = UIImage(data: data)
        cachedImage = nil
        onPalette?(palette)
    }

    private func removeCustom() {
        guard let signature else { return }
        try? FileManager.default.removeItem(
            at: MidiCoverArtEngine
                .customURL(fingerprint: signature.fingerprint))
        customImage = nil
        onPalette?(signature.palette)
    }
}
