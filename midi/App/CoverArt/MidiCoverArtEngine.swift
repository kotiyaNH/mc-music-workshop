import SwiftUI
import PhotosUI
import ImageIO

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
        // splitmix64 雪崩后再取模：相邻指纹模板分散，
        // 不再多首撞同一模板（旧 hash>>8 低位相关性强）
        var z = hash &+ 0x9E3779B97F4A7C15
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        z = z ^ (z >> 31)
        return CoverTemplate.allCases[
            Int(z % UInt64(CoverTemplate.allCases.count))]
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

    /// 文件戳：大小 + 修改时间（毫秒）。同秒同大小替换
    /// 文件也要失效；任一读不到退无效戳（"-" 开头，
    /// 不写磁盘索引防串曲）。
    static func fileStamp(_ url: URL) -> String {
        let attrs = try? FileManager.default
            .attributesOfItem(atPath: url.path)
        let size = (attrs?[.size] as? NSNumber)?.int64Value ?? -1
        let mtime = (attrs?[.modificationDate] as? Date)?
            .timeIntervalSince1970 ?? -1
        guard size >= 0, mtime >= 0 else { return "-1--1" }
        return "\(size)-\(Int64(mtime * 1000))"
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
        // 解码后位图缓存：同曲多实例共享一份，不再
        // 每实例 UIImage(data:) 重解码 600×600。
        if let image = CoverCache.shared.decodedImage(
            for: fingerprint) {
            return image
        }
        if let data = CoverCache.shared.pngData(
            for: fingerprint) {
            let image = await UIImage(data: data)?
                .preparingForDisplay()
            if let image {
                CoverCache.shared.storeDecodedImage(
                    image, for: fingerprint)
            }
            return image
        }
        let url = cacheURL(fingerprint: fingerprint)
        let generation = CoverCache.shared
            .pngGeneration(for: fingerprint)
        let data = await Task.detached(priority: .utility) {
            try? Data(contentsOf: url)
        }.value
        guard let data else { return nil }
        // 读取期间模板已切换（代次变）：旧图不回填内存
        CoverCache.shared.storePNGData(
            data, for: fingerprint, generation: generation)
        let image = await UIImage(data: data)?
            .preparingForDisplay()
        if let image {
            CoverCache.shared.storeDecodedImage(
                image, for: fingerprint)
        }
        return image
    }

    private static func makeSignature(fingerprint: String,
                                      parsed: CoreParsedMIDI)
        -> MidiCoverSignature {
        let notes = parsed.notes
        let duration = max(parsed.duration, 0.001)
        let bpm = parsed.bpm(atSeconds: 0)
        var histogram = [Double](repeating: 0, count: 12)
        var pitchSum = 0.0
        // 畸形 MIDI 可产出 inf/NaN 时间，直接 Int() 会 trap
        let finiteNotes = notes.filter {
            $0.start.isFinite && $0.end.isFinite
        }
        for note in finiteNotes {
            histogram[((note.pitch % 12) + 12) % 12] += 1
            pitchSum += Double(note.pitch)
        }
        let total = max(Double(finiteNotes.count), 1)
        histogram = histogram.map { $0 / total }
        // 能量线：40 段力度加权密度，归一化
        let segments = 40
        var energy = [Double](repeating: 0, count: segments)
        for note in finiteNotes {
            let ratio = min(max(note.start / duration, 0), 1)
            let idx = min(segments - 1,
                          Int(ratio * Double(segments)))
            energy[idx] += Double(note.velocity) / 127
        }
        let peak = max(energy.max() ?? 1, 0.001)
        energy = energy.map { $0 / peak }
        // 主旋律精选：非鼓、力度高权重，取前 100 按时间排
        let ranked = finiteNotes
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
            noteDensity: min(
                Double(finiteNotes.count) / duration, 1_000),
            avgPitch: finiteNotes.isEmpty ? 60 : pitchSum / total,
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

    /// 封面渲染版本：模板画法变更必须涨版，
    /// 旧版 PNG 不再被读（v1 密排方格灯板图
    /// 曾盖住新柔弥散模板——真机截图实证）。
    static let coverArtVersion = 2

    static func cacheURL(fingerprint: String) -> URL {
        cacheDirectory.appendingPathComponent(
            "\(fingerprint)_v\(coverArtVersion).png")
    }

    static func customURL(fingerprint: String) -> URL {
        cacheDirectory.appendingPathComponent(
            "\(fingerprint)_custom.jpg")
    }

    /// 可清理缓存大小：渲染封面+签名 sidecar，
    /// 不含用户自定义封面（_custom.jpg 永不清）。
    static func clearableCacheBytes() -> Int64 {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(
            at: cacheDirectory,
            includingPropertiesForKeys: [.fileSizeKey])
        else { return 0 }
        return files.reduce(0) { sum, url in
            guard !url.lastPathComponent
                .hasSuffix("_custom.jpg") else { return sum }
            let size = (try? url.resourceValues(
                forKeys: [.fileSizeKey]))?.fileSize ?? 0
            return sum + Int64(size)
        }
    }

    /// 清理缓存：删渲染图与签名缓存、清内存，
    /// 自定义封面保留；返回实际释放字节。
    @discardableResult
    static func clearCache() -> Int64 {
        let before = clearableCacheBytes()
        let fm = FileManager.default
        if let files = try? fm.contentsOfDirectory(
            at: cacheDirectory, includingPropertiesForKeys: nil) {
            for url in files
            where !url.lastPathComponent
                .hasSuffix("_custom.jpg") {
                try? fm.removeItem(at: url)
            }
        }
        CoverCache.shared.clearAll()
        return max(before - clearableCacheBytes(), 0)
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
    /// 在途渲染去重：同曲多实例/滚动入屏只渲染一次
    @MainActor private static var renderingInFlight:
        Set<String> = []

    @MainActor
    static func renderAndCache(signature: MidiCoverSignature,
                               template: CoverTemplate) {
        let fingerprint = signature.fingerprint
        guard !renderingInFlight.contains(fingerprint)
        else { return }
        renderingInFlight.insert(fingerprint)
        let url = cacheURL(fingerprint: fingerprint)
        // 顺手清旧版渲染图，不留孤儿占缓存
        try? FileManager.default.removeItem(
            at: cacheDirectory.appendingPathComponent(
                "\(signature.fingerprint)_v1.png"))
        guard !FileManager.default.fileExists(atPath: url.path)
        else {
            renderingInFlight.remove(fingerprint)
            return
        }
        let content = CoverArtCanvas(signature: signature,
                                     template: template)
            .frame(width: 300, height: 300)
        let renderer = ImageRenderer(content: content)
        renderer.scale = 2.0
        guard let image = renderer.uiImage else {
            renderingInFlight.remove(fingerprint)
            return
        }
        CoverCache.shared.storeDecodedImage(
            image, for: fingerprint)
        let generation = CoverCache.shared
            .pngGeneration(for: signature.fingerprint)
        Task.detached(priority: .utility) {
            // 写盘前模板已被切换：旧模板图不落盘复活
            guard CoverCache.shared.pngGeneration(
                for: signature.fingerprint) == generation,
                let data = image.pngData() else { return }
            CoverCache.shared.storePNGData(
                data, for: signature.fingerprint,
                generation: generation)
            try? data.write(to: url, options: .atomic)
            await MainActor.run {
                renderingInFlight.remove(fingerprint)
            }
        }
    }

    /// 保存相册自定义封面（后台写盘），返回兜底色盘。
    static func saveCustomCover(data: Data, fingerprint: String)
        async -> CoverPalette? {
        // 性能：相册原图可达 48MP，旧版原样落盘 +
        // 每卡（含融底副本）全尺寸解码，内存/GPU
        // 双烧。降采样到 900px 再存，封面显示足够。
        guard let image = downsampledImage(data: data)
        else { return nil }
        let palette = CoverPalette.fromCustomImage(image)
        let stored = image.jpegData(compressionQuality: 0.85)
            ?? data
        let url = customURL(fingerprint: fingerprint)
        let written = await Task.detached(
            priority: .utility) {
            (try? stored.write(to: url, options: .atomic)) != nil
                && FileManager.default
                    .fileExists(atPath: url.path)
        }.value
        // 写盘失败不假装已保存（重启即丢还无提示）
        return written ? palette : nil
    }

    /// ImageIO 降采样解码：不先全尺寸解码再缩放，
    /// 存量大图（旧版原样落盘）读时同样受益。
    static func downsampledImage(data: Data,
                                 maxPixel: CGFloat = 900)
        -> UIImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let source = CGImageSourceCreateWithData(
                data as CFData, nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(
                source, 0, options as CFDictionary)
        else { return UIImage(data: data) }
        return UIImage(cgImage: cg)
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
    private var pngGenerations: [String: Int] = [:]
    private var inFlight: [String: Task<MidiCoverSignature?,
                                        Never>] = [:]
    /// 解码后位图缓存（48MB 上限，系统内存紧张自动清）
    private let decodedImages: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.totalCostLimit = 48 * 1024 * 1024
        cache.countLimit = 96
        return cache
    }()

    func decodedImage(for fingerprint: String) -> UIImage? {
        decodedImages.object(forKey: fingerprint as NSString)
    }

    func storeDecodedImage(_ image: UIImage,
                           for fingerprint: String) {
        let cost = Int(image.size.width * image.scale
                       * image.size.height * image.scale) * 4
        decodedImages.setObject(
            image, forKey: fingerprint as NSString, cost: cost)
    }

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

    func pngGeneration(for fingerprint: String) -> Int {
        lock.lock(); defer { lock.unlock() }
        return pngGenerations[fingerprint] ?? 0
    }

    /// 代次不符（模板已切换）拒绝回填，防旧图复活。
    func storePNGData(_ data: Data, for fingerprint: String,
                      generation: Int) {
        lock.lock(); defer { lock.unlock() }
        guard (pngGenerations[fingerprint] ?? 0)
            == generation else { return }
        if pngDatas.count >= 64 { pngDatas.removeAll() }
        pngDatas[fingerprint] = data
    }

    /// 清空内存缓存（设置「清理缓存」用）：
    /// 签名/PNG/解码位图全清，代次全涨防在途回填。
    func clearAll() {
        decodedImages.removeAllObjects()
        lock.lock(); defer { lock.unlock() }
        signatures.removeAll()
        pngDatas.removeAll()
        for key in pngGenerations.keys {
            pngGenerations[key] =
                (pngGenerations[key] ?? 0) + 1
        }
    }

    func evictPNG(for fingerprint: String) {
        decodedImages.removeObject(
            forKey: fingerprint as NSString)
        lock.lock(); defer { lock.unlock() }
        pngDatas[fingerprint] = nil
        pngGenerations[fingerprint] =
            (pngGenerations[fingerprint] ?? 0) + 1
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

    /// 音符块浮雕（柔弥散版）：4×4 大留白，低能量格只留
    /// 极淡小点，高能量格柔光晕染（模糊层+淡实层，
    /// 透明度封顶 0.20），不再密排灯板。
    private var noteblockMosaic: some View {
        Canvas { context, size in
            let grid = 4
            let area = min(size.width, size.height) * 0.58
            let cell = area / Double(grid)
            let originX = (size.width - area) / 2
            let originY = size.height * 0.10
            func tile(row: Int, col: Int)
                -> (rect: CGRect, energy: Double) {
                let idx = (row * grid + col)
                    % max(signature.energyTimeline.count, 1)
                let energy = signature.energyTimeline.isEmpty
                    ? 0.3 : signature.energyTimeline[idx]
                let inset = cell * (0.40 - energy * 0.18)
                return (CGRect(
                    x: originX + Double(col) * cell + inset,
                    y: originY + Double(row) * cell + inset,
                    width: cell - inset * 2,
                    height: cell - inset * 2), energy)
            }
            // 柔光层：整层模糊晕染
            var glow = context
            glow.addFilter(.blur(radius: cell * 0.30))
            for row in 0..<grid {
                for col in 0..<grid {
                    let t = tile(row: row, col: col)
                    guard t.energy > 0.16 else { continue }
                    glow.fill(
                        Path(roundedRect: t.rect,
                             cornerRadius: cell * 0.26),
                        with: .color(palette.accentColor
                            .opacity(0.06 + t.energy * 0.18)))
                }
            }
            // 淡实层：低能量小点留白，高能量淡白块
            for row in 0..<grid {
                for col in 0..<grid {
                    let t = tile(row: row, col: col)
                    if t.energy <= 0.16 {
                        let d = cell * 0.10
                        let dot = CGRect(
                            x: t.rect.midX - d / 2,
                            y: t.rect.midY - d / 2,
                            width: d, height: d)
                        context.fill(Path(ellipseIn: dot),
                                     with: .color(.white
                                         .opacity(0.10)))
                    } else {
                        context.fill(
                            Path(roundedRect: t.rect,
                                 cornerRadius: cell * 0.26),
                            with: .color(.white
                                .opacity(0.03 + t.energy * 0.17)))
                    }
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

/// 条件 contextMenu：禁用时完全不挂识别器。
private struct CoverMenuModifier<MenuContent: View>:
    ViewModifier {
    let enabled: Bool
    @ViewBuilder let menu: () -> MenuContent
    func body(content: Content) -> some View {
        if enabled {
            content.contextMenu { menu() }
        } else {
            content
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
            && lhs.track.url == rhs.track.url
            && lhs.track.title == rhs.track.title
            && lhs.track.channelCount == rhs.track.channelCount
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
        // 几何约束根治溢出：scaledToFill 方图在高卡里
        // 按高放大、宽超提案，ZStack 被撑宽，整卡标题/
        // 播放键被推出屏外（隐藏 chrome 大卡变高后
        // 真机实证）。先锁提案尺寸再裁剪，封面只在
        // 框内填充裁切，绝不反撑父布局。
        GeometryReader { geo in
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
                        template: templateOverride
                            ?? signature.template)
                } else {
                    MeshGradient(
                        width: 3, height: 3,
                        points: [
                            SIMD2(0, 0), SIMD2(0.5, 0),
                            SIMD2(1, 0),
                            SIMD2(0, 0.5), SIMD2(0.5, 0.5),
                            SIMD2(1, 0.5),
                            SIMD2(0, 1), SIMD2(0.5, 1),
                            SIMD2(1, 1),
                        ],
                        colors: CoverPalette.fallback.meshColors)
                }
            }
            .frame(width: geo.size.width,
                   height: geo.size.height)
            .clipped()
        }
        .clipped()
        .saturation(monoGray ? 0 : 1)
        .opacity(appeared ? 1 : 0.35)
        .animation(UI2Motion.resolve(
            reduceMotion: reduceMotion,
            .easeInOut(duration: 0.35)), value: appeared)
        .task(id: "\(track.id)|\(track.noteCount)"
              + "|\(track.duration)") { await load() }
        // menuEnabled=false 时不挂空 contextMenu：
        // 空菜单仍装长按识别器，会抢大卡点按/整卡菜单
        .modifier(CoverMenuModifier(enabled: menuEnabled) {
            ForEach(CoverTemplate.allCases) { template in
                Button(template.title) {
                    applyTemplate(template)
                }
                // 签名未就绪点了没反应；自定义封面
                // 盖着时换模板也看不见——禁用明示
                .disabled(signature == nil
                          || customImage != nil)
            }
            Button("导入相册封面") { showPhotoPicker = true }
                .disabled(signature == nil)
            if customImage != nil {
                Button("恢复程序化封面", role: .destructive) {
                    removeCustom()
                }
            }
        })
        .photosPicker(isPresented: $showPhotoPicker,
                      selection: $photoItem,
                      matching: .images)
        .onChange(of: photoItem) { _, item in
            guard let item else { return }
            Task { await importCustom(item) }
        }
    }

    private func load() async {
        let loadTrackID = track.id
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
        guard !Task.isCancelled,
              track.id == loadTrackID else { return }
        signature = sig
        templateOverride = MidiCoverArtEngine
            .templateOverride(fingerprint: sig.fingerprint)
        let custom = MidiCoverArtEngine
            .customURL(fingerprint: sig.fingerprint)
        if let data = try? Data(contentsOf: custom),
           let image = MidiCoverArtEngine
               .downsampledImage(data: data) {
            customImage = image
            cachedImage = nil
            onPalette?(CoverPalette.fromCustomImage(image))
        } else {
            onPalette?(sig.palette)
            let overrideAtLoad = templateOverride
            // 先读缓存 PNG 真图，读不到才 Canvas 绘制
            // 并回填缓存（下次冷启动直接读图）
            let image = await MidiCoverArtEngine
                .cachedCoverImage(fingerprint: sig.fingerprint)
            // 等待期间切歌/换模板/导入自定义：旧缓存图
            // 不得盖回当前显示
            guard !Task.isCancelled,
                  track.id == loadTrackID,
                  signature?.fingerprint == sig.fingerprint,
                  templateOverride == overrideAtLoad,
                  customImage == nil else { return }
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
        // 先捕获目标曲指纹：选图期间切歌，封面仍写
        // 原曲，不串到新曲；界面只在仍是原曲时更新
        guard let signature else { return }
        let fingerprint = signature.fingerprint
        let targetTrackID = track.id
        guard let data = try? await item.loadTransferable(
                type: Data.self),
              let palette = await MidiCoverArtEngine
                .saveCustomCover(data: data,
                                 fingerprint: fingerprint)
        else { return }
        guard track.id == targetTrackID,
              self.signature?.fingerprint == fingerprint
        else { return }
        customImage = MidiCoverArtEngine.downsampledImage(data: data)
        cachedImage = nil
        onPalette?(palette)
    }

    private func removeCustom() {
        guard let signature else { return }
        let url = MidiCoverArtEngine
            .customURL(fingerprint: signature.fingerprint)
        // 删失败保留显示，不假装已恢复（下次打开又冒出）
        if FileManager.default.fileExists(atPath: url.path),
           (try? FileManager.default
               .removeItem(at: url)) == nil {
            return
        }
        customImage = nil
        onPalette?(signature.palette)
    }
}
