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

    /// 单曲封面指纹（后台算）：更换封面入口用。
    /// fingerprintKey 会整文件流式 SHA256，旧入口
    /// 在菜单点按的主线程同步算，大 MIDI 点「更换
    /// 封面」直接卡住界面/播放调度；此处 detached
    /// 后台算（命中内容哈希缓存时近乎即时），
    /// 调用方 await 后再开选择器。
    static func coverFingerprint(for track: CoreTrack)
        async -> String {
        await Task.detached(priority: .userInitiated) {
            let key = CoreSyncKeys.fingerprintKey(of: track)
            return CoreSyncKeys.parseKey(key)?.fingerprint
                ?? key
        }.value
    }

    /// 同步窥内存签名缓存（不触发提取）：切歌时命中
    /// 直接换新封面，不先清成占位闪一帧。键口径与
    /// extractSignature 一致（track.id + 文件戳）。
    static func cachedSignature(track: CoreTrack)
        -> MidiCoverSignature? {
        CoverCache.shared.signature(
            for: track.id + "|" + fileStamp(track.url))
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
              let entry = CoverCache.shared
                .diskIndexEntry(for: trackID),
              entry.stamp == stamp,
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
        // 每实例 UIImage(data:) 重解码 900×900。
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

    /// 锁屏/Now Playing 封面图：与 CoverArtView 同
    /// 优先级（自定义 > 预制 > 缓存 PNG > 程序化渲染），
    /// 供 CorePlayer 带 MPMediaItemPropertyArtwork。
    /// 签名提取失败返回 nil，锁屏只显标题不假装。
    static func nowPlayingArtwork(track: CoreTrack) async
        -> UIImage? {
        guard let signature = await extractSignature(
            track: track) else { return nil }
        let fingerprint = signature.fingerprint
        // 优先级：自定义 > 预制 > 缓存 PNG > 程序化渲染
        if let hit = await loadResolvedImage(
            for: .track(fingerprint: fingerprint)) {
            return hit.image
        }
        if let image = await cachedCoverImage(
            fingerprint: fingerprint) {
            return image
        }
        // 无缓存图：入串行渲染队列并等待完成
        // （与 CoverArtView 首次显示同一队列，
        // 不在调用方关键路径同步渲染 900²）。
        let template = templateOverride(
            fingerprint: fingerprint) ?? signature.template
        await renderAndCacheAwaiting(signature: signature,
                                     template: template)
        if let image = CoverCache.shared.decodedImage(
            for: fingerprint) {
            return image
        }
        return await cachedCoverImage(fingerprint: fingerprint)
    }

    private static func makeSignature(fingerprint: String,
                                      parsed: CoreParsedMIDI)
        -> MidiCoverSignature {
        let notes = parsed.notes
        let duration = max(parsed.duration, 0.001)
        let bpm = parsed.bpm(atSeconds: 0)
        var histogram = [Double](repeating: 0, count: 12)
        var pitchSum = 0.0
        var finiteCount = 0
        // 能量线：40 段力度加权密度，归一化。
        // 单趟同时算直方图/能量/力度分布：旧版先
        // filter 复制整表有限音符、再为取主旋律
        // 前 100 全表排序，黑 MIDI 数十万音符在
        // 后台也烧 CPU/内存拖慢封面与播放解析。
        let segments = 40
        var energy = [Double](repeating: 0, count: segments)
        var velocityCounts = [Int](repeating: 0, count: 128)
        for note in notes
        where note.start.isFinite && note.end.isFinite {
            finiteCount += 1
            histogram[((note.pitch % 12) + 12) % 12] += 1
            pitchSum += Double(note.pitch)
            let ratio = min(max(note.start / duration, 0), 1)
            let idx = min(segments - 1,
                          Int(ratio * Double(segments)))
            energy[idx] += Double(note.velocity) / 127
            if note.channel != 9 {
                velocityCounts[min(127,
                    max(0, note.velocity))] += 1
            }
        }
        let total = max(Double(finiteCount), 1)
        histogram = histogram.map { $0 / total }
        let peak = max(energy.max() ?? 1, 0.001)
        energy = energy.map { $0 / peak }
        // 主旋律精选：非鼓力度前 100。力度只有
        // 128 档，先由分布定阈值档再二趟收集，
        // O(n) 不排序；同档按时间序取满额，
        // 结果确定（旧全表 sort 同力度序不保证）。
        var threshold = 0
        var aboveThreshold = 0
        var velocity = 127
        while velocity >= 0 {
            if aboveThreshold + velocityCounts[velocity]
                >= 100 {
                threshold = velocity
                break
            }
            aboveThreshold += velocityCounts[velocity]
            velocity -= 1
        }
        var ranked: [CoreNote] = []
        ranked.reserveCapacity(100)
        var thresholdQuota = 100 - aboveThreshold
        for note in notes
        where note.channel != 9
            && note.start.isFinite && note.end.isFinite {
            if note.velocity > threshold {
                ranked.append(note)
            } else if note.velocity == threshold,
                      thresholdQuota > 0 {
                ranked.append(note)
                thresholdQuota -= 1
            }
        }
        ranked.sort { $0.start < $1.start }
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
                Double(finiteCount) / duration, 1_000),
            avgPitch: finiteCount == 0 ? 60 : pitchSum / total,
            trackCount: parsed.channels.count,
            pitchClassHistogram: histogram,
            energyTimeline: energy,
            melodyPreviewNotes: melody)
    }

    // MARK: - 缓存与渲染

    /// 缓存目录只建一次：旧版计算属性每次访问都
    /// createDirectory 系统调用，滚动入屏每卡
    /// 多次（customURL/cacheURL/渲染队列）主线程
    /// 白付文件系统往返。
    static let cacheDirectory: URL = {
        let base = FileManager.default.urls(
            for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("Covers",
                                              isDirectory: true)
        try? FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: true)
        return dir
    }()

    /// 封面渲染版本：模板画法变更必须涨版，
    /// 旧版 PNG 不再被读（v1 密排方格灯板图
    /// 曾盖住新柔弥散模板——真机截图实证；
    /// v3 四模板满幅重做，v2 图同样作废；
    /// v4 砖格锐化+去蓝盘+缓存升 900px，
    /// v3 蓝砖糊图作废）。
    static let coverArtVersion = 4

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
    /// scale=3.0 精确 900×900（旧 600px 在播放页
    /// 420pt@3x=1260px 被放大 2.1 倍糊成一团）；
    /// 超 300pt 大封面不走此缓存、实时矢量绘制
    /// （见 CoverArtView），缓存只供 ≤300pt 显示，
    /// 900px 恰好 1:1 不放大。pngData+落盘回后台。
    /// 在途渲染去重见下方串行队列（同曲只渲染一次）。
    /// 渲染队列条目：同曲去重合并，模板切换
    /// （代次变化）时以新模板替换旧条目。
    private struct RenderRequest {
        var signature: MidiCoverSignature
        var template: CoverTemplate
        var generation: Int
        var continuations: [CheckedContinuation<Void, Never>] = []
    }

    @MainActor private static var renderQueue: [RenderRequest] = []
    @MainActor private static var renderDraining = false

    /// 入队渲染（不阻塞调用方）：首次显示先走
    /// 实时 Canvas/缓存图，900² 缓存图在空闲
    /// 串行队列逐张生成——旧版 finishLoad 同步
    /// 主线程 ImageRenderer，滚动入屏多卡连环
    /// 渲染卡帧。ImageRenderer 本身 MainActor
    /// 隔离无法真后台（MeshGradient+模糊滤镜
    /// 亦无等价 CG 实现），故以延后+串行+
    /// 缓存优先替代同步阻塞。
    @MainActor
    static func renderAndCache(signature: MidiCoverSignature,
                               template: CoverTemplate) {
        enqueueRender(signature: signature, template: template,
                      continuation: nil)
    }

    /// 入队并等待渲染完成（锁屏封面用）。
    static func renderAndCacheAwaiting(
        signature: MidiCoverSignature,
        template: CoverTemplate) async {
        await withCheckedContinuation { continuation in
            Task { @MainActor in
                enqueueRender(signature: signature,
                              template: template,
                              continuation: continuation)
            }
        }
    }

    @MainActor
    private static func enqueueRender(
        signature: MidiCoverSignature,
        template: CoverTemplate,
        continuation: CheckedContinuation<Void, Never>?) {
        let fingerprint = signature.fingerprint
        let generation = CoverCache.shared
            .pngGeneration(for: fingerprint)
        // 缓存优先：已有解码图/PNG/磁盘图不重复渲染
        if CoverCache.shared.decodedImage(for: fingerprint) != nil
            || CoverCache.shared.pngData(for: fingerprint) != nil
            || FileManager.default.fileExists(
                atPath: cacheURL(fingerprint: fingerprint).path) {
            continuation?.resume()
            return
        }
        if let index = renderQueue.firstIndex(where: {
            $0.signature.fingerprint == fingerprint
        }) {
            renderQueue[index].template = template
            renderQueue[index].generation = generation
            if let continuation {
                renderQueue[index].continuations.append(continuation)
            }
        } else {
            var request = RenderRequest(
                signature: signature, template: template,
                generation: generation)
            if let continuation {
                request.continuations.append(continuation)
            }
            renderQueue.append(request)
        }
        guard !renderDraining else { return }
        renderDraining = true
        Task { @MainActor in
            // 让出当前帧：首屏/滚动先完成再渲染
            await Task.yield()
            while !renderQueue.isEmpty {
                let request = renderQueue.removeFirst()
                renderNow(request)
                for continuation in request.continuations {
                    continuation.resume()
                }
                // 张间让帧，批量入屏不连环占主线程
                try? await Task.sleep(nanoseconds: 16_000_000)
            }
            renderDraining = false
        }
    }

    @MainActor
    private static func renderNow(_ request: RenderRequest) {
        let signature = request.signature
        let fingerprint = signature.fingerprint
        // 入队后模板已切换：旧请求作废（新模板
        // 请求已入队或将入队），不渲染旧图
        guard CoverCache.shared.pngGeneration(for: fingerprint)
                == request.generation else { return }
        let url = cacheURL(fingerprint: fingerprint)
        // 顺手清旧版渲染图，不留孤儿占缓存
        for oldVersion in 1..<coverArtVersion {
            try? FileManager.default.removeItem(
                at: cacheDirectory.appendingPathComponent(
                    "\(fingerprint)_v\(oldVersion).png"))
        }
        guard CoverCache.shared.decodedImage(for: fingerprint) == nil,
              !FileManager.default.fileExists(atPath: url.path)
        else { return }
        let content = CoverArtCanvas(signature: signature,
                                     template: request.template)
            .frame(width: 300, height: 300)
        let renderer = ImageRenderer(content: content)
        renderer.scale = 3.0
        guard let image = renderer.uiImage else { return }
        CoverCache.shared.storeDecodedImage(
            image, for: fingerprint)
        let generation = request.generation
        Task.detached(priority: .utility) {
            // 写盘前模板已被切换：旧模板图不落盘复活
            guard CoverCache.shared.pngGeneration(
                for: fingerprint) == generation,
                  let data = image.pngData() else { return }
            CoverCache.shared.storePNGData(
                data, for: fingerprint, generation: generation)
            try? data.write(to: url, options: .atomic)
        }
    }

    /// 保存相册自定义封面（旧入口）：降采样解码后
    /// 走统一保存口径——方形裁、长边 ≤1024、JPEG
    /// 落盘（见 PresetCover.swift saveCustomCover
    /// (image:for:)），返回兜底色盘，失败 nil。
    static func saveCustomCover(data: Data, fingerprint: String)
        async -> CoverPalette? {
        guard let image = downsampledImage(data: data,
                                           maxPixel: 2048)
        else { return nil }
        return await saveCustomCover(
            image: image,
            for: .track(fingerprint: fingerprint))
    }

    /// ImageIO 降采样解码：不先全尺寸解码再缩放，
    /// 存量大图（旧版原样落盘）读时同样受益。
    static func downsampledImage(data: Data,
                                 maxPixel: CGFloat = 1260)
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
    private var signatureOrder: [String] = []
    private var pngDatas: [String: Data] = [:]
    private var pngOrder: [String] = []
    /// 磁盘索引内存副本（首次访问加载，写穿落盘）：
    /// 旧版每次存签名都在锁内读-解码-编码-写整份
    /// 索引，曲库越大越慢且堵住主线程签名查询。
    private var diskIndex:
        [String: MidiCoverArtEngine.DiskIndexEntry]?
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
            // FIFO 淘汰最旧 1/4：旧版满 256 整体清空，
            // 长列表滚回顶部全部重提取（磁盘读+解码）。
            if signatures[key] == nil {
                signatureOrder.append(key)
            }
            signatures[key] = result
            while signatures.count > 256,
                  !signatureOrder.isEmpty {
                signatures.removeValue(
                    forKey: signatureOrder.removeFirst())
            }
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
        if pngDatas[fingerprint] == nil {
            pngOrder.append(fingerprint)
        }
        pngDatas[fingerprint] = data
        while pngDatas.count > 64, !pngOrder.isEmpty {
            pngDatas.removeValue(forKey: pngOrder.removeFirst())
        }
    }

    /// 清空内存缓存（设置「清理缓存」用）：
    /// 签名/PNG/解码位图全清，代次全涨防在途回填。
    func clearAll() {
        decodedImages.removeAllObjects()
        lock.lock(); defer { lock.unlock() }
        signatures.removeAll()
        signatureOrder.removeAll()
        pngDatas.removeAll()
        pngOrder.removeAll()
        diskIndex = [:]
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

    private func loadedDiskIndexLocked()
        -> [String: MidiCoverArtEngine.DiskIndexEntry] {
        if let diskIndex { return diskIndex }
        let url = MidiCoverArtEngine.diskIndexURLForCache
        let index = (try? Data(contentsOf: url)).flatMap {
            try? JSONDecoder().decode(
                [String: MidiCoverArtEngine.DiskIndexEntry].self,
                from: $0)
        } ?? [:]
        diskIndex = index
        return index
    }

    func diskIndexEntry(for trackID: String)
        -> MidiCoverArtEngine.DiskIndexEntry? {
        lock.lock(); defer { lock.unlock() }
        return loadedDiskIndexLocked()[trackID]
    }

    /// 磁盘索引读-改-写串行化，防并发提取互相覆盖；
    /// 内存副本为权威，落盘只写不读。
    func updateDiskIndex(
        _ mutate: (inout [String: MidiCoverArtEngine
            .DiskIndexEntry]) -> Void) {
        lock.lock(); defer { lock.unlock() }
        var index = loadedDiskIndexLocked()
        mutate(&index)
        diskIndex = index
        let url = MidiCoverArtEngine.diskIndexURLForCache
        if let data = try? JSONEncoder().encode(index) {
            try? data.write(to: url, options: .atomic)
        }
    }
}

/// 封面画布：MeshGradient 打底 + 光晕层 + 模板主视觉
/// （满幅构图、溢出裁切、多层景深，不留空边）+
/// 颗粒 + 暗角，底部安全区压暗留标题/白播放键。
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
            ambientOrbs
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
            // 暗角收边，主体更立体
            RadialGradient(
                colors: [.clear, .black.opacity(0.30)],
                center: UnitPoint(x: 0.5, y: 0.42),
                startRadius: 60, endRadius: 340)
            // 底部安全区融进 cardBottomMeltColor
            LinearGradient(
                colors: [.clear,
                         palette.cardBottomMeltColor.opacity(0.88)],
                startPoint: UnitPoint(x: 0.5, y: 0.62),
                endPoint: .bottom)
        }
        // 静态封面整幅栅格缓存：MeshGradient+模糊
        // 光晕 Canvas+模板 Canvas+900 颗粒逐帧重绘
        // 是大卡滚动/翻转时的发热源；内容只随签名/
        // 模板/尺寸变，drawingGroup 后变换只合成
        // 已栅格层（ImageRenderer 渲染缓存图同受益）。
        .drawingGroup()
    }

    /// 双光晕：强调色大晕溢出右上、网格亮色晕沉左下，
    /// 给模板垫景深（策展色盘取色，无随机 HSV）。
    private var ambientOrbs: some View {
        Canvas { context, size in
            let m = min(size.width, size.height)
            var layer = context
            layer.addFilter(.blur(radius: m * 0.16))
            let r1 = m * 0.52
            layer.fill(
                Path(ellipseIn: CGRect(
                    x: size.width * 0.78 - r1,
                    y: size.height * 0.10 - r1,
                    width: r1 * 2, height: r1 * 2)),
                with: .color(palette.accentColor.opacity(0.34)))
            let r2 = m * 0.44
            layer.fill(
                Path(ellipseIn: CGRect(
                    x: size.width * 0.08 - r2,
                    y: size.height * 0.88 - r2,
                    width: r2 * 2, height: r2 * 2)),
                with: .color(palette.meshColors[5]
                    .opacity(0.30)))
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

    /// 光带卷帘：满幅正弦谱线轨道 + 右上溢出黑胶盘 +
    /// 主旋律高亮胶囊（辉光层+实层）+ 斜射光带。
    /// 无旋律音符时轨道与盘面仍成图，不空场。
    private var ribbonRoll: some View {
        Canvas { context, size in
            let w: CGFloat = size.width
            let h: CGFloat = size.height
            let m: CGFloat = min(w, h)
            // 黑胶盘：圆心贴右上、半径溢出裁切
            let discC = CGPoint(x: w * 0.88, y: h * 0.14)
            let discR = m * 0.46
            for (scale, opacity) in [(1.0, 0.20), (0.74, 0.14),
                                     (0.50, 0.10)] {
                let r = discR * scale
                context.fill(
                    Path(ellipseIn: CGRect(
                        x: discC.x - r, y: discC.y - r,
                        width: r * 2, height: r * 2)),
                    with: .color(.black.opacity(opacity)))
                context.stroke(
                    Path(ellipseIn: CGRect(
                        x: discC.x - r, y: discC.y - r,
                        width: r * 2, height: r * 2)),
                    with: .color(.white.opacity(0.13)),
                    lineWidth: max(1, m * 0.004))
            }
            let hub = m * 0.045
            context.fill(
                Path(ellipseIn: CGRect(
                    x: discC.x - hub, y: discC.y - hub,
                    width: hub * 2, height: hub * 2)),
                with: .color(palette.accentColor.opacity(0.85)))
            // 斜射光带
            var beam = Path()
            beam.move(to: CGPoint(x: w * 0.30, y: 0))
            beam.addLine(to: CGPoint(x: w * 0.62, y: 0))
            beam.addLine(to: CGPoint(x: w * 0.18, y: h))
            beam.addLine(to: CGPoint(x: -w * 0.14, y: h))
            beam.closeSubpath()
            context.fill(beam, with: .color(
                .white.opacity(0.05)))
            // 满幅谱线轨道（6 条正弦，纵贯全高）
            for lane in 0..<6 {
                let baseY = h * (0.10 + Double(lane) * 0.16)
                let phase = Double(lane) * 1.13
                var path = Path()
                for step in 0...48 {
                    let t = Double(step) / 48
                    let x = t * w
                    let y = baseY + sin(t * .pi * 2 + phase)
                        * h * 0.022
                    if step == 0 {
                        path.move(to: CGPoint(x: x, y: y))
                    } else {
                        path.addLine(to: CGPoint(x: x, y: y))
                    }
                }
                context.stroke(
                    path,
                    with: .color(lane % 2 == 0
                        ? Color.white.opacity(0.09)
                        : palette.accentColor.opacity(0.13)),
                    lineWidth: max(1, m * 0.004))
            }
            // 音符胶囊：辉光层先行，实层压上
            func capsule(_ note: MidiCoverSignature
                         .MelodyNote) -> CGRect {
                let x = note.timeRatio * w * 0.94
                let y = (1 - note.pitchRatio) * h * 0.72
                    + h * 0.07
                let cw = max(note.durationRatio * w, m * 0.075)
                let ch = note.layer == 1 ? m * 0.032 : m * 0.020
                return CGRect(x: x, y: y, width: cw, height: ch)
            }
            var glow = context
            glow.addFilter(.blur(radius: m * 0.018))
            for note in signature.melodyPreviewNotes
            where note.layer == 1 {
                let rect = capsule(note)
                glow.fill(
                    Path(roundedRect: rect,
                         cornerRadius: rect.height / 2),
                    with: .color(palette.accentColor
                        .opacity(0.55)))
            }
            for note in signature.melodyPreviewNotes {
                let rect = capsule(note)
                context.fill(
                    Path(roundedRect: rect,
                         cornerRadius: rect.height / 2),
                    with: .color(note.layer == 1
                        ? Color.white.opacity(0.90)
                        : palette.accentColor.opacity(0.48)))
                if note.layer == 1 {
                    let d = rect.height * 0.9
                    context.fill(
                        Path(ellipseIn: CGRect(
                            x: rect.minX - d * 0.2,
                            y: rect.midY - d / 2,
                            width: d, height: d)),
                        with: .color(.white.opacity(0.95)))
                }
            }
        }
    }

    /// 声纹同心环：外环溢出画面、12 音高扇区填充 +
    /// 三层发光弧 + 60 刻度 + 中心盘，满幅放射构图。
    private var harmonicRing: some View {
        Canvas { context, size in
            let w = size.width, h = size.height
            let m = min(w, h)
            let center = CGPoint(x: w / 2, y: h * 0.46)
            let maxR = m * 0.54
            let peak = max(signature.pitchClassHistogram.max()
                           ?? 1, 0.001)
            func strength(_ i: Int) -> Double {
                guard i < signature.pitchClassHistogram.count
                else { return 0 }
                return signature.pitchClassHistogram[i] / peak
            }
            // 扇区填充：强度决定半径与浓度
            for i in 0..<12 {
                let s = strength(i)
                guard s > 0.02 else { continue }
                let r = maxR * (0.52 + 0.46 * s)
                var wedge = Path()
                wedge.move(to: center)
                wedge.addArc(
                    center: center, radius: r,
                    startAngle: .degrees(Double(i) * 30 - 90),
                    endAngle: .degrees(Double(i) * 30 - 62),
                    clockwise: false)
                wedge.closeSubpath()
                context.fill(wedge, with: .color(
                    palette.accentColor
                        .opacity(0.05 + s * 0.13)))
            }
            // 6 圈细环（最外圈溢出裁切）
            for ring in 1...6 {
                let r = maxR * Double(ring) / 6
                context.stroke(
                    Path(ellipseIn: CGRect(
                        x: center.x - r, y: center.y - r,
                        width: r * 2, height: r * 2)),
                    with: .color(.white.opacity(
                        ring == 6 ? 0.20 : 0.10)),
                    lineWidth: max(1, m * 0.0035))
            }
            // 60 刻度（每 5 格加长）
            for tick in 0..<60 {
                let angle = Double(tick) / 60 * .pi * 2
                let long = tick % 5 == 0
                let r0 = maxR * (long ? 0.90 : 0.945)
                let r1 = maxR * 0.985
                var path = Path()
                path.move(to: CGPoint(
                    x: center.x + cos(angle) * r0,
                    y: center.y + sin(angle) * r0))
                path.addLine(to: CGPoint(
                    x: center.x + cos(angle) * r1,
                    y: center.y + sin(angle) * r1))
                context.stroke(
                    path,
                    with: .color(.white.opacity(
                        long ? 0.34 : 0.16)),
                    lineWidth: max(1, m * 0.004))
            }
            // 三层发光弧：半径/转角错开，辉光+实弧
            var glow = context
            glow.addFilter(.blur(radius: m * 0.016))
            for layer in 0..<3 {
                let r = maxR * [0.98, 0.78, 0.58][layer]
                let rot = Double(layer) * 14
                for i in 0..<12 {
                    let s = strength(i)
                    guard s > 0.02 else { continue }
                    let start = Angle(degrees:
                        Double(i) * 30 - 90 + rot)
                    let sweep = Angle(degrees: 7 + s * 19)
                    var arc = Path()
                    arc.addArc(center: center, radius: r,
                               startAngle: start,
                               endAngle: start + sweep,
                               clockwise: false)
                    let style = StrokeStyle(
                        lineWidth: m * (0.020
                                         - Double(layer) * 0.004),
                        lineCap: .round)
                    glow.stroke(arc, with: .color(
                        palette.accentColor.opacity(0.45)),
                        style: style)
                    context.stroke(
                        arc,
                        with: .color(layer == 1
                            ? Color.white.opacity(
                                0.35 + s * 0.55)
                            : palette.accentColor.opacity(
                                0.35 + s * 0.60)),
                        style: style)
                }
            }
            // 中心盘
            let discR = m * 0.075
            context.fill(
                Path(ellipseIn: CGRect(
                    x: center.x - discR, y: center.y - discR,
                    width: discR * 2, height: discR * 2)),
                with: .color(palette.accentColor.opacity(0.88)))
            context.stroke(
                Path(ellipseIn: CGRect(
                    x: center.x - discR * 1.45,
                    y: center.y - discR * 1.45,
                    width: discR * 2.9, height: discR * 2.9)),
                with: .color(.white.opacity(0.30)),
                lineWidth: max(1, m * 0.004))
            let core = m * 0.028
            context.fill(
                Path(ellipseIn: CGRect(
                    x: center.x - core, y: center.y - core,
                    width: core * 2, height: core * 2)),
                with: .color(.white.opacity(0.95)))
        }
    }

    /// 音符块浮雕：5×7 满幅砖格铺满全画布，能量定
    /// 内缩/浓度，峰值格描边点睛。砖体实填+锐边
    /// 描边，辉光只留薄晕——旧版大半径柔光
    /// （m*0.045）垫半透明砖（≤0.34），真机糊成
    /// 无边蓝砖团。
    private var noteblockMosaic: some View {
        Canvas { context, size in
            let w = size.width, h = size.height
            let m = min(w, h)
            let cols = 5, rows = 7
            let cellW = w / Double(cols)
            let cellH = h / Double(rows)
            let gap = m * 0.010
            func energy(row: Int, col: Int) -> Double {
                let timeline = signature.energyTimeline
                guard !timeline.isEmpty else {
                    // 无能量线时指纹伪随机定格，仍成图
                    var z = signature.hash
                        &+ UInt64(row * cols + col)
                        &* 0x9E3779B97F4A7C15
                    z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
                    return Double(z % 100) / 100
                }
                return timeline[(row * cols + col)
                                % timeline.count]
            }
            func tile(row: Int, col: Int) -> CGRect {
                let e = energy(row: row, col: col)
                let insetX = gap + (1 - e) * cellW * 0.11
                let insetY = gap + (1 - e) * cellH * 0.11
                return CGRect(
                    x: Double(col) * cellW + insetX,
                    y: Double(row) * cellH + insetY,
                    width: cellW - insetX * 2,
                    height: cellH - insetY * 2)
            }
            // 薄晕层（小半径，只垫氛围不糊砖边）
            var glow = context
            glow.addFilter(.blur(radius: m * 0.018))
            for row in 0..<rows {
                for col in 0..<cols {
                    let e = energy(row: row, col: col)
                    guard e > 0.22 else { continue }
                    glow.fill(
                        Path(roundedRect: tile(row: row, col: col),
                             cornerRadius: m * 0.026),
                        with: .color(palette.accentColor
                            .opacity(0.06 + e * 0.16)))
                }
            }
            // 实砖层：斜向渐变给厚度，交替强调色砖
            var peakCell = (row: 0, col: 0, e: -1.0)
            for row in 0..<rows {
                for col in 0..<cols {
                    let e = energy(row: row, col: col)
                    if e > peakCell.e {
                        peakCell = (row, col, e)
                    }
                    let rect = tile(row: row, col: col)
                    let accentTile = (row + col) % 3 == 0
                    let base = accentTile
                        ? palette.accentColor : Color.white
                    context.fill(
                        Path(roundedRect: rect,
                             cornerRadius: m * 0.026),
                        with: .linearGradient(
                            Gradient(colors: [
                                base.opacity(0.22 + e * 0.38),
                                base.opacity(0.10 + e * 0.20),
                            ]),
                            startPoint: CGPoint(
                                x: rect.minX, y: rect.minY),
                            endPoint: CGPoint(
                                x: rect.maxX, y: rect.maxY)))
                    // 锐边描边：砖界清晰，不靠柔光分格
                    context.stroke(
                        Path(roundedRect: rect,
                             cornerRadius: m * 0.026),
                        with: .color(.white.opacity(
                            0.10 + e * 0.18)),
                        lineWidth: max(1, m * 0.004))
                    // 顶边高光
                    var edge = Path()
                    edge.move(to: CGPoint(
                        x: rect.minX + m * 0.03, y: rect.minY))
                    edge.addLine(to: CGPoint(
                        x: rect.maxX - m * 0.03, y: rect.minY))
                    context.stroke(
                        edge,
                        with: .color(.white.opacity(
                            0.10 + e * 0.22)),
                        lineWidth: max(1, m * 0.004))
                }
            }
            // 峰值格描边 + 中心点
            let peakRect = tile(row: peakCell.row,
                                col: peakCell.col)
            context.stroke(
                Path(roundedRect: peakRect,
                     cornerRadius: m * 0.026),
                with: .color(.white.opacity(0.55)),
                lineWidth: max(1, m * 0.006))
            let dot = m * 0.020
            context.fill(
                Path(ellipseIn: CGRect(
                    x: peakRect.midX - dot / 2,
                    y: peakRect.midY - dot / 2,
                    width: dot, height: dot)),
                with: .color(.white.opacity(0.92)))
        }
    }

    /// 液态波纹：左上溢出光盘 + 能量柱背景 + 4 层
    /// 平滑波浪纵贯至底（渐变填充+波峰高光+峰点）。
    private var sonicContour: some View {
        Canvas { context, size in
            drawSonicDisc(context: context, size: size)
            drawSonicBars(context: context, size: size)
            drawSonicWaves(context: context, size: size)
        }
    }

    private func drawSonicDisc(context: GraphicsContext,
                               size: CGSize) {
        let w: CGFloat = size.width
        let h: CGFloat = size.height
        let m: CGFloat = min(w, h)
        let discC = CGPoint(x: w * 0.16, y: h * 0.13)
        let discR: CGFloat = m * 0.30
        var discGlow = context
        discGlow.addFilter(.blur(radius: m * 0.05))
        let glowRect = CGRect(x: discC.x - discR,
                              y: discC.y - discR,
                              width: discR * 2,
                              height: discR * 2)
        discGlow.fill(Path(ellipseIn: glowRect),
                      with: .color(palette.accentColor
                          .opacity(0.42)))
        let inner: CGFloat = discR * 0.62
        let innerRect = CGRect(x: discC.x - inner,
                               y: discC.y - inner,
                               width: inner * 2,
                               height: inner * 2)
        context.fill(Path(ellipseIn: innerRect),
                     with: .color(.white.opacity(0.16)))
        let strokeWidth: CGFloat = max(1, m * 0.004)
        context.stroke(Path(ellipseIn: glowRect),
                       with: .color(.white.opacity(0.22)),
                       lineWidth: strokeWidth)
    }

    private func drawSonicBars(context: GraphicsContext,
                               size: CGSize) {
        let w: CGFloat = size.width
        let h: CGFloat = size.height
        let energy: [Double] = signature.energyTimeline
        guard energy.count > 1 else { return }
        let barW: CGFloat = w / CGFloat(energy.count)
        for (i, value) in energy.enumerated() {
            let bh: CGFloat = CGFloat(max(value, 0.04))
                * h * 0.62
            let rect = CGRect(
                x: CGFloat(i) * barW + barW * 0.22,
                y: h - bh,
                width: barW * 0.56, height: bh)
            context.fill(Path(rect),
                         with: .color(.white.opacity(0.05)))
        }
    }

    private func drawSonicWaves(context: GraphicsContext,
                                size: CGSize) {
        let w: CGFloat = size.width
        let h: CGFloat = size.height
        let m: CGFloat = min(w, h)
        let energy: [Double] = signature.energyTimeline
        let fallback: [Double] = (0..<40).map { i in
            0.35 + 0.25 * sin(Double(i) / 6)
        }
        let values: [Double] = energy.count > 1
            ? energy : fallback
        for layer in 0..<4 {
            drawSonicWaveLayer(context: context,
                               layer: layer, values: values,
                               w: w, h: h, m: m)
        }
    }

    private func drawSonicWaveLayer(
        context: GraphicsContext, layer: Int,
        values: [Double], w: CGFloat, h: CGFloat,
        m: CGFloat
    ) {
        let baseY: CGFloat = h
            * CGFloat(0.30 + Double(layer) * 0.155)
        let amp: CGFloat = h
            * CGFloat(0.21 - Double(layer) * 0.032)
        var points: [CGPoint] = []
        points.reserveCapacity(values.count)
        for (i, v) in values.enumerated() {
            let x: CGFloat = CGFloat(i)
                / CGFloat(values.count - 1) * w
            let wave: CGFloat = CGFloat(
                sin(Double(i) / 5 + Double(layer) * 1.4))
                * h * 0.012
            let y: CGFloat = baseY - CGFloat(v) * amp + wave
            points.append(CGPoint(x: x, y: y))
        }
        let path = smoothWave(points: points, bottom: h)
        let crestOpacity: Double = 0.42 - Double(layer) * 0.08
        let gradient = Gradient(colors: [
            palette.accentColor.opacity(crestOpacity),
            palette.cardBottomMeltColor.opacity(0.92),
        ])
        let shading = GraphicsContext.Shading.linearGradient(
            gradient,
            startPoint: CGPoint(x: w / 2, y: baseY - amp),
            endPoint: CGPoint(x: w / 2, y: h))
        context.fill(path, with: shading)
        let crestWidth: CGFloat = max(1, m * 0.005)
        let crestAlpha: Double = 0.40 - Double(layer) * 0.07
        context.stroke(
            smoothWave(points: points, bottom: nil),
            with: .color(.white.opacity(crestAlpha)),
            lineWidth: crestWidth)
        guard layer == 0 else { return }
        let d: CGFloat = m * 0.016
        for (i, point) in points.enumerated()
        where i % 5 == 2 {
            let rect = CGRect(x: point.x - d / 2,
                              y: point.y - d / 2,
                              width: d, height: d)
            context.fill(Path(ellipseIn: rect),
                         with: .color(.white.opacity(0.55)))
        }
    }

    /// 中点二次曲线平滑波形；bottom 非空时闭合至底填充。
    private func smoothWave(points: [CGPoint],
                            bottom: CGFloat?) -> Path {
        var path = Path()
        guard let first = points.first else { return path }
        path.move(to: first)
        for i in 1..<points.count {
            let prev = points[i - 1]
            let cur = points[i]
            let mid = CGPoint(x: (prev.x + cur.x) / 2,
                              y: (prev.y + cur.y) / 2)
            if i == 1 {
                path.addLine(to: mid)
            } else {
                path.addQuadCurve(to: mid, control: prev)
            }
            if i == points.count - 1 {
                path.addQuadCurve(to: cur, control: cur)
            }
        }
        if let bottom, let last = points.last {
            path.addLine(to: CGPoint(x: last.x, y: bottom))
            path.addLine(to: CGPoint(x: first.x, y: bottom))
            path.closeSubpath()
        }
        return path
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

/// 中性占位色盘：纯灰（RGB 等值、零色相），占位/
/// 生成失败时喂环境光，绝不回落策展蓝盘冒充封面。
extension CoverPalette {
    static let neutralPlaceholder = CoverPalette(
        name: "中性占位",
        meshColors: (0..<9).map { i in
            let v = [0.16, 0.20, 0.24, 0.14, 0.22,
                     0.26, 0.10, 0.13, 0.18][i]
            return Color(red: v, green: v, blue: v)
        },
        ambientGlowColor: Color(red: 0.22, green: 0.22,
                                blue: 0.22),
        cardBottomMeltColor: Color(red: 0.08, green: 0.08,
                                   blue: 0.08),
        accentColor: Color(red: 0.72, green: 0.72,
                           blue: 0.72))
}

/// 封面占位/兜底图：中性深灰渐变 + 同心环 + 确定性
/// 均衡柱（track.id 哈希定形）+ 音符标记。加载中为
/// 骨架淡版，生成失败为实版图案——任何状态都不出现
/// 空蓝块，也不残留上一首封面。
private struct CoverPlaceholderView: View {
    let seedText: String
    let failed: Bool

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            let m = min(w, h)
            ZStack {
                LinearGradient(
                    colors: [
                        Color(red: 0.20, green: 0.20, blue: 0.20),
                        Color(red: 0.11, green: 0.11, blue: 0.11),
                        Color(red: 0.16, green: 0.16, blue: 0.16),
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing)
                RadialGradient(
                    colors: [.white.opacity(failed ? 0.10 : 0.07),
                             .clear],
                    center: UnitPoint(x: 0.5, y: 0.40),
                    startRadius: 0, endRadius: max(m * 0.72, 1))
                Canvas { context, size in
                    let center = CGPoint(x: size.width / 2,
                                         y: size.height * 0.42)
                    for scale in [0.30, 0.44, 0.58] {
                        let r = m * scale
                        context.stroke(
                            Path(ellipseIn: CGRect(
                                x: center.x - r,
                                y: center.y - r,
                                width: r * 2, height: r * 2)),
                            with: .color(.white.opacity(
                                failed ? 0.14 : 0.09)),
                            lineWidth: max(1, m * 0.004))
                    }
                    // 确定性均衡柱：同曲占位形状稳定
                    var seed = coverHash(seedText)
                    let bars = 13
                    let barW = size.width * 0.72
                        / Double(bars)
                    for i in 0..<bars {
                        seed = seed &* 6364136223846793005
                            &+ 1442695040888963407
                        let level = 0.25
                            + Double((seed >> 33) % 100) / 100
                            * 0.75
                        let bh = m * 0.20 * level
                        let x = size.width * 0.14
                            + Double(i) * barW
                        let baseY = size.height * 0.80
                        context.fill(
                            Path(roundedRect: CGRect(
                                x: x + barW * 0.22,
                                y: baseY - bh,
                                width: barW * 0.56,
                                height: bh),
                                 cornerRadius: barW * 0.28),
                            with: .color(.white.opacity(
                                failed ? 0.22 : 0.13)))
                    }
                }
                Image(systemName: "music.note")
                    .font(.system(size: max(m * 0.26, 12),
                                  weight: .medium))
                    .foregroundStyle(.white.opacity(
                        failed ? 0.55 : 0.38))
                    .offset(y: -h * 0.08)
            }
            .frame(width: w, height: h)
            .clipped()
        }
        .accessibilityHidden(true)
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
    /// 封面恒保留彩色（kotiya 定，黑白灰只换
    /// 背景/文字/强调）；字段保留进 Equatable
    /// 兼容既有比较，恒 false 不灰化。
    var monoGray: Bool = false

    @State private var signature: MidiCoverSignature?
    @State private var customImage: UIImage?
    @State private var cachedImage: UIImage?
    @State private var appeared = false
    @State private var loadFailed = false
    @Environment(\.accessibilityReduceMotion)
    private var reduceMotion
    @State private var templateOverride: CoverTemplate?
    @State private var preset: PresetCover?
    @State private var showPhotoPicker = false
    @State private var photoItem: PhotosPickerItem?
    @State private var cropImage: UIImage?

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
                } else if let presetImage = preset?.image {
                    Image(uiImage: presetImage)
                        .resizable()
                        .scaledToFill()
                } else if let signature,
                          max(geo.size.width,
                              geo.size.height) > 300 {
                    // 大封面（播放页 420pt/英雄大卡）实时
                    // 矢量绘制：缓存 PNG 900px 在 @3x 下
                    // 超 300pt 即放大发糊，Canvas 任意
                    // 尺寸锐利。签名就绪才走此路，未就绪
                    // 仍落下面缓存图/占位，不闪空。
                    CoverArtCanvas(
                        signature: signature,
                        template: templateOverride
                            ?? signature.template)
                } else if let cachedImage {
                    // 磁盘/内存 PNG 真读：免 Canvas 重绘
                    // （≤300pt，900px 不放大）
                    Image(uiImage: cachedImage)
                        .resizable()
                        .scaledToFill()
                } else if let signature {
                    CoverArtCanvas(
                        signature: signature,
                        template: templateOverride
                            ?? signature.template)
                } else {
                    // 占位/失败兜底：中性深灰图案，
                    // 绝不空蓝（旧 fallback 蓝盘已弃用）
                    CoverPlaceholderView(seedText: track.id,
                                         failed: loadFailed)
                }
            }
            .frame(width: geo.size.width,
                   height: geo.size.height)
            .clipped()
        }
        .clipped()
        .saturation(monoGray ? 0 : 1)
        // 不再半透明淡入：0.35 透明度会透出背后
        // 环境光，把占位染成空蓝块（真机实证路径）
        .opacity(1)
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
                // 签名未就绪点了没反应；自定义/预制
                // 封面盖着时换模板也看不见——禁用明示
                .disabled(signature == nil
                          || customImage != nil
                          || preset != nil)
            }
            Button("导入相册封面") { showPhotoPicker = true }
                .disabled(signature == nil)
            if customImage != nil || preset != nil
                || templateOverride != nil {
                Button("恢复默认封面", role: .destructive) {
                    resetToDefault()
                }
            }
        })
        .photosPicker(isPresented: $showPhotoPicker,
                      selection: $photoItem,
                      matching: .images)
        .onChange(of: photoItem) { _, item in
            guard let item else { return }
            Task { await stageCustom(item) }
        }
        .sheet(isPresented: Binding(
            get: { cropImage != nil },
            set: { if !$0 { cropImage = nil } })) {
            if let cropImage {
                CoverCropView(image: cropImage) { cropped in
                    Task { await saveCropped(cropped) }
                }
            }
        }
        // 选择器（B 线入口）改了本曲封面：已显示实例
        // 立即刷新，不等父视图重建/切歌
        .onReceive(NotificationCenter.default.publisher(
            for: .coverSelectionDidChange)) { note in
            guard let signature else { return }
            let key = note.userInfo?["storageKey"] as? String
            guard key == "*" || key == CoverTarget
                .track(fingerprint: signature.fingerprint)
                .storageKey else { return }
            Task { await reloadSelection(signature) }
        }
    }

    private func load() async {
        let loadTrackID = track.id
        loadFailed = false
        // 切歌防闪：内存签名命中直接换新封面（同帧
        // 完成，不清旧图、不经占位）；未命中才清旧图
        // 显中性占位，提取失败也不残留上一首冒充。
        if let sig = MidiCoverArtEngine
            .cachedSignature(track: track) {
            signature = sig
            templateOverride = MidiCoverArtEngine
                .templateOverride(fingerprint: sig.fingerprint)
            preset = MidiCoverArtEngine.preset(
                for: .track(fingerprint: sig.fingerprint))
            customImage = nil
            cachedImage = CoverCache.shared
                .decodedImage(for: sig.fingerprint)
            appeared = true
            await finishLoad(sig, loadTrackID: loadTrackID)
            return
        }
        appeared = false
        signature = nil
        customImage = nil
        cachedImage = nil
        templateOverride = nil
        preset = nil
        guard let sig = await MidiCoverArtEngine
            .extractSignature(track: track) else {
            // 生成失败：实版中性兜底图案 + 中性环境光，
            // 不停在占位蓝块、不留上一首色盘
            guard !Task.isCancelled,
                  track.id == loadTrackID else { return }
            loadFailed = true
            appeared = true
            onPalette?(.neutralPlaceholder)
            return
        }
        guard !Task.isCancelled,
              track.id == loadTrackID else { return }
        signature = sig
        templateOverride = MidiCoverArtEngine
            .templateOverride(fingerprint: sig.fingerprint)
        preset = MidiCoverArtEngine.preset(
            for: .track(fingerprint: sig.fingerprint))
        await finishLoad(sig, loadTrackID: loadTrackID)
    }

    /// 签名就绪后回填：自定义图 > 缓存 PNG > Canvas
    /// 实时绘制并回填缓存。等待期间切歌/换模板/导入
    /// 自定义，旧结果不得盖回当前显示。
    private func finishLoad(_ sig: MidiCoverSignature,
                            loadTrackID: String) async {
        let custom = MidiCoverArtEngine
            .customURL(fingerprint: sig.fingerprint)
        // 自定义图读盘+降采样+取色挪后台：旧版
        // 主线程同步 Data(contentsOf:)+解码，
        // 大图首次入屏卡帧
        let customLoaded = await Task.detached(
            priority: .utility) { () -> (UIImage, CoverPalette)? in
            guard let data = try? Data(contentsOf: custom),
                  let image = MidiCoverArtEngine
                      .downsampledImage(data: data)
            else { return nil }
            return (image, CoverPalette.fromCustomImage(image))
        }.value
        if let (image, palette) = customLoaded {
            guard !Task.isCancelled,
                  track.id == loadTrackID,
                  signature?.fingerprint == sig.fingerprint
            else { return }
            customImage = image
            cachedImage = nil
            onPalette?(palette)
        } else {
            // 等自定义图期间已切歌/换签名：旧色盘
            // 不得盖到新曲（旧版此处无守卫直接回填，
            // 环境光串到下一首）。
            guard !Task.isCancelled,
                  track.id == loadTrackID,
                  signature?.fingerprint == sig.fingerprint
            else { return }
            // 预制盖着模板：色盘喂预制配套色，不入队
            // 渲染程序化缓存（显示分支已走预制图）
            if let preset {
                onPalette?(preset.palette)
                appeared = true
                return
            }
            onPalette?(sig.palette)
            let overrideAtLoad = templateOverride
            let image = await MidiCoverArtEngine
                .cachedCoverImage(fingerprint: sig.fingerprint)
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
        guard !Task.isCancelled,
              track.id == loadTrackID else { return }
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

    /// 相册选图先进方形裁切预览，确认后才保存
    /// （旧版选完直接落盘，构图不可控）。
    private func stageCustom(_ item: PhotosPickerItem) async {
        guard signature != nil else { return }
        guard let data = try? await item.loadTransferable(
                type: Data.self),
              let image = MidiCoverArtEngine.downsampledImage(
                data: data, maxPixel: 2048)
        else { return }
        cropImage = image
        photoItem = nil
    }

    private func saveCropped(_ cropped: UIImage) async {
        // 先捕获目标曲指纹：裁切期间切歌，封面仍写
        // 原曲，不串到新曲；界面只在仍是原曲时更新
        guard let signature else { return }
        let fingerprint = signature.fingerprint
        let targetTrackID = track.id
        guard let palette = await MidiCoverArtEngine
            .saveCustomCover(
                image: cropped,
                for: .track(fingerprint: fingerprint))
        else { return }
        guard track.id == targetTrackID,
              self.signature?.fingerprint == fingerprint
        else { return }
        customImage = cropped
        cachedImage = nil
        onPalette?(palette)
    }

    /// 选择变化通知后重读本曲生效封面（自定义/预制/
    /// 恢复默认都走此路，与 finishLoad 同优先级）
    private func reloadSelection(
        _ sig: MidiCoverSignature) async {
        let target = CoverTarget.track(
            fingerprint: sig.fingerprint)
        templateOverride = MidiCoverArtEngine
            .templateOverride(fingerprint: sig.fingerprint)
        preset = MidiCoverArtEngine.preset(for: target)
        if let hit = await MidiCoverArtEngine
            .loadResolvedImage(for: target) {
            guard signature?.fingerprint == sig.fingerprint
            else { return }
            // 自定义图与预制图分开存状态，显示分支
            // 才能按优先级选（预制走 preset?.image）
            if MidiCoverArtEngine.hasCustomCover(for: target) {
                customImage = hit.image
            } else {
                customImage = nil
            }
            cachedImage = nil
            onPalette?(hit.palette)
            return
        }
        guard signature?.fingerprint == sig.fingerprint
        else { return }
        customImage = nil
        onPalette?(sig.palette)
        cachedImage = await MidiCoverArtEngine
            .cachedCoverImage(fingerprint: sig.fingerprint)
        if cachedImage == nil {
            MidiCoverArtEngine.renderAndCache(
                signature: sig,
                template: templateOverride ?? sig.template)
        }
    }

    private func resetToDefault() {
        guard let signature else { return }
        // 删失败保留显示，不假装已恢复（下次打开又冒出）
        guard MidiCoverArtEngine.resetCoverToDefault(
            for: .track(fingerprint: signature.fingerprint))
        else { return }
        customImage = nil
        preset = nil
        templateOverride = nil
        onPalette?(signature.palette)
        // 回程序化封面：缓存图可能已被自定义图
        // 期间清掉，入队补渲染（显示先走 Canvas）
        MidiCoverArtEngine.renderAndCache(
            signature: signature, template: signature.template)
    }
}
