import CryptoKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - 音色目录（下载/导入/删除，迁自旧音色存储）
// 选用与播放走 CorePlayer.setSoundFont/setSoundMode，
// 文件定位走 CoreSoundFontLocator。item.id 一律 Core id
// （文件名去扩展名，内置库 timgm6mb）；旧 id
// （builtin-* / 含 .sf2 文件名）经 normalizedCoreID 归一。
// 下载 staging/resume 文件名保留旧 id，跨版本续传不断。

struct CoreSoundFontDownloadState: Equatable {
    var progress: Double = 0
    var isDownloading = false
    var errorMessage: String?
}

struct CoreSoundFontItem: Identifiable, Hashable {
    /// Core id（CoreSoundFontLocator 口径）。
    let id: String
    /// 旧版 id（下载 staging/resume 文件名兼容用）。
    let legacyID: String
    let name: String
    let url: URL?
    let sizeText: String
    let isBundle: Bool
    let downloadURL: URL?
    let sha256: String?
    let expectedBytes: Int64?

    var isCatalog: Bool { isBundle || downloadURL != nil }
    var isDownloadable: Bool { downloadURL != nil }
    var isDownloaded: Bool { isDownloadable && url != nil }
    var shortName: String {
        if name.hasSuffix("（内置）") || name.hasSuffix("（下载）") {
            return String(name.dropLast(4))
        }
        return name
    }
}

@MainActor
final class CoreSoundFontCatalog: ObservableObject {
    static let shared = CoreSoundFontCatalog()

    @Published private(set) var items: [CoreSoundFontItem] = []
    @Published var errorMessage: String?
    @Published private(set) var downloadStates:
        [String: CoreSoundFontDownloadState] = [:]
    /// 下载校验落盘后回调（coreID）；音色页接 CorePlayer。
    var onDownloadFinished: ((String) -> Void)?

    private static let generalUserURL = URL(string:
        "https://github.com/kotiyaNH/mc-music-workshop/releases/download/soundfonts-v1/GeneralUser-GS.sf2")!
    private static let generalUserSHA256 =
        "9575028c7a1f589f5770fccc8cff2734566af40cd26ed836944e9a5152688cfe"
    private static let generalUserBytes: Int64 = 32_319_396
    private static let fluidURL = URL(string:
        "https://github.com/kotiyaNH/mc-music-workshop/releases/download/soundfonts-v1/FluidR3Mono_GM.sf2")!
    private static let fluidSHA256 =
        "0fc912917105c6ade23a33688e7025e64bea0b3303083c181672a1f7ece2fddb"
    private static let fluidBytes: Int64 = 79_518_842

    /// 自定义导入目录 / 按需下载目录（与 locator 同源）。
    private var importDirectory: URL {
        CoreSoundFontLocator.directories[0]
    }
    private var downloadedDirectory: URL {
        CoreSoundFontLocator.directories[1]
    }

    private var downloadTasks: [String: URLSessionDownloadTask] = [:]
    private var progressObservations: [String: [NSKeyValueObservation]] = [:]
    private var resumeDataByID: [String: Data] = [:]
    private var downloadGenerations: [String: Int] = [:]
    private let downloadSession: URLSession = {
        let config = URLSessionConfiguration.default
        config.waitsForConnectivity = false
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 6 * 60 * 60
        return URLSession(configuration: config)
    }()

    init() { reload() }

    /// 旧 id / 含扩展名文件名 → Core id；已是 Core id 时幂等。
    static func normalizedCoreID(_ id: String) -> String {
        switch id {
        case "builtin-timgm6mb":
            return CoreSoundFontLocator.builtinID
        case "builtin-generaluser-gs":
            return "GeneralUser-GS"
        case "builtin-fluidr3mono":
            return "FluidR3Mono_GM"
        default:
            let name = (id as NSString).lastPathComponent
            return (name as NSString).deletingPathExtension
        }
    }

    var catalogItems: [CoreSoundFontItem] { items.filter(\.isCatalog) }
    var importedItems: [CoreSoundFontItem] { items.filter { !$0.isCatalog } }

    func item(forCoreID id: String) -> CoreSoundFontItem? {
        let coreID = Self.normalizedCoreID(id)
        return items.first { $0.id == coreID }
    }

    func needsDownload(coreID: String) -> Bool {
        guard let item = item(forCoreID: coreID) else { return false }
        return item.isDownloadable && !item.isDownloaded
    }

    func label(forCoreID id: String) -> String {
        let coreID = Self.normalizedCoreID(id)
        if let item = item(forCoreID: coreID) { return item.shortName }
        return coreID.isEmpty ? "未知音色库" : coreID
    }

    /// 库文件地址：随包库走 locator，已下载/已导入复核存在性。
    func url(for item: CoreSoundFontItem) -> URL? {
        if item.isBundle { return CoreSoundFontLocator.builtinURL() }
        guard let url = item.url,
              FileManager.default.fileExists(atPath: url.path)
        else { return nil }
        return url
    }

    /// 选用前可加载校验统一口径：目录库下载时已验
    /// 大小+SHA-256，只做 SF2 结构校验（不再同步
    /// 整库实例化探针，免卡顿与二次加载误报）；
    /// 自定义库走真探针（结果缓存）。
    func canLoad(_ item: CoreSoundFontItem) -> Bool {
        guard let url = url(for: item) else { return false }
        return item.isCatalog
            ? CoreSoundFontLocator.isStructurallyValidSF2(url: url)
            : CoreSoundFontLocator.canLoad(url: url)
    }

    private func catalogLibraryItems() -> [CoreSoundFontItem] {
        func downloadable(coreID: String, legacyID: String,
                          name: String, downloadURL: URL,
                          sha256: String, bytes: Int64)
            -> CoreSoundFontItem {
            let dest = downloadedDirectory
                .appendingPathComponent(downloadURL.lastPathComponent)
            let size = (try? dest.resourceValues(forKeys: [.fileSizeKey])
                .fileSize).map(Int64.init)
            let ready = size == bytes
            return CoreSoundFontItem(
                id: coreID, legacyID: legacyID, name: name,
                url: ready ? dest : nil,
                sizeText: ByteCountFormatter.string(
                    fromByteCount: bytes, countStyle: .file),
                isBundle: false, downloadURL: downloadURL,
                sha256: sha256, expectedBytes: bytes)
        }
        return [
            downloadable(coreID: "GeneralUser-GS",
                         legacyID: "builtin-generaluser-gs",
                         name: "GeneralUser GS（下载）",
                         downloadURL: Self.generalUserURL,
                         sha256: Self.generalUserSHA256,
                         bytes: Self.generalUserBytes),
            downloadable(coreID: "FluidR3Mono_GM",
                         legacyID: "builtin-fluidr3mono",
                         name: "FluidR3 Mono（下载）",
                         downloadURL: Self.fluidURL,
                         sha256: Self.fluidSHA256,
                         bytes: Self.fluidBytes),
            CoreSoundFontItem(
                id: CoreSoundFontLocator.builtinID,
                legacyID: "builtin-timgm6mb",
                name: "TimGM6mb（内置）", url: nil,
                sizeText: "随包附带", isBundle: true,
                downloadURL: nil, sha256: nil, expectedBytes: nil),
        ]
    }

    func reload() {
        let fm = FileManager.default
        try? fm.createDirectory(at: importDirectory,
                                withIntermediateDirectories: true)
        try? fm.createDirectory(at: downloadedDirectory,
                                withIntermediateDirectories: true)
        for file in (try? fm.contentsOfDirectory(
            at: importDirectory, includingPropertiesForKeys: nil)) ?? []
        where file.lastPathComponent.hasPrefix(".importing-") {
            try? fm.removeItem(at: file)
        }
        var result = catalogLibraryItems()
        let reserved = Set(result.map(\.id))
        let files = (try? fm.contentsOfDirectory(
            at: importDirectory,
            includingPropertiesForKeys: [.fileSizeKey])) ?? []
        for url in files.filter({ $0.pathExtension.lowercased() == "sf2" })
            .sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let coreID = url.deletingPathExtension().lastPathComponent
            // 与目录库同 id 的自定义文件不重复列（locator 先查
            // 导入目录，播放实际会命中它；列表以目录库为准）。
            if reserved.contains(coreID) { continue }
            let size = (try? url.resourceValues(
                forKeys: [.fileSizeKey]).fileSize) ?? 0
            result.append(CoreSoundFontItem(
                id: coreID, legacyID: url.lastPathComponent,
                name: coreID, url: url,
                sizeText: ByteCountFormatter.string(
                    fromByteCount: Int64(size), countStyle: .file),
                isBundle: false, downloadURL: nil,
                sha256: nil, expectedBytes: nil))
        }
        items = result
        cleanupOrphans()
        for item in result where item.isDownloaded {
            if downloadStates[item.id]?.isDownloading != true {
                downloadStates.removeValue(forKey: item.id)
            }
        }
    }

    private func cleanupOrphans() {
        let fm = FileManager.default
        let catalog = catalogLibraryItems()
        let legacyIDs = Set(catalog.map(\.legacyID))
        for file in (try? fm.contentsOfDirectory(
            at: downloadedDirectory,
            includingPropertiesForKeys: nil)) ?? [] {
            let name = file.lastPathComponent
            if name.hasPrefix(".staging-") {
                let owner = catalog.first {
                    name.hasPrefix(".staging-\($0.legacyID)")
                }
                if owner == nil
                    || downloadStates[owner!.id]?.isDownloading != true {
                    try? fm.removeItem(at: file)
                }
            } else if name.hasPrefix(".resume-") {
                let owner = legacyIDs.first {
                    name == ".resume-\($0).data"
                }
                if owner == nil { try? fm.removeItem(at: file) }
            }
        }
        for item in catalog where item.isDownloadable {
            guard downloadStates[item.id]?.isDownloading != true,
                  let downloadURL = item.downloadURL,
                  let expected = item.expectedBytes else { continue }
            let dest = downloadedDirectory
                .appendingPathComponent(downloadURL.lastPathComponent)
            let size = (try? dest.resourceValues(forKeys: [.fileSizeKey])
                .fileSize).map(Int64.init)
            if let size, size != expected {
                try? fm.removeItem(at: dest)
            }
        }
    }

    // MARK: 按需下载（断点续传 + SHA-256 校验）

    private func stagingURL(for item: CoreSoundFontItem,
                            generation: Int) -> URL {
        downloadedDirectory.appendingPathComponent(
            ".staging-\(item.legacyID)-\(generation).sf2")
    }

    private func resumeDataURL(for item: CoreSoundFontItem) -> URL {
        downloadedDirectory.appendingPathComponent(
            ".resume-\(item.legacyID).data")
    }

    private func storedResumeData(for item: CoreSoundFontItem) -> Data? {
        if let data = resumeDataByID[item.id] { return data }
        return try? Data(contentsOf: resumeDataURL(for: item))
    }

    private func saveResumeData(_ data: Data?,
                                for item: CoreSoundFontItem) {
        if let data {
            resumeDataByID[item.id] = data
            try? data.write(to: resumeDataURL(for: item), options: .atomic)
        } else {
            resumeDataByID.removeValue(forKey: item.id)
            try? FileManager.default.removeItem(
                at: resumeDataURL(for: item))
        }
    }

    func hasResumeData(for item: CoreSoundFontItem) -> Bool {
        resumeDataByID[item.id] != nil
            || FileManager.default.fileExists(
                atPath: resumeDataURL(for: item).path)
    }

    func download(_ item: CoreSoundFontItem) {
        download(item, allowResumeRetry: true)
    }

    private func download(_ item: CoreSoundFontItem,
                          allowResumeRetry: Bool) {
        guard item.isDownloadable, let downloadURL = item.downloadURL
        else { return }
        if item.isDownloaded { reload(); return }
        guard downloadTasks[item.id] == nil,
              downloadStates[item.id]?.isDownloading != true else { return }
        let generation = (downloadGenerations[item.id] ?? 0) + 1
        downloadGenerations[item.id] = generation
        downloadStates[item.id] = CoreSoundFontDownloadState(
            progress: downloadStates[item.id]?.progress ?? 0,
            isDownloading: true, errorMessage: nil)
        let resumeData = storedResumeData(for: item)
        let staging = stagingURL(for: item, generation: generation)
        let completion: @Sendable (URL?, URLResponse?, Error?) -> Void = {
            [weak self] location, response, error in
            var stagedURL: URL?
            var moveError: Error?
            let httpStatus = (response as? HTTPURLResponse)?.statusCode
            if error == nil, let location,
               httpStatus.map({ (200..<300).contains($0) }) ?? true {
                do {
                    try? FileManager.default.removeItem(at: staging)
                    try FileManager.default.moveItem(at: location,
                                                     to: staging)
                    stagedURL = staging
                } catch {
                    moveError = error
                }
            }
            guard let self else { return }
            Task { @MainActor in
                self.handleDownloadCompletion(
                    item: item, generation: generation,
                    stagedURL: stagedURL, httpStatus: httpStatus,
                    error: error, moveError: moveError,
                    usedResumeData: resumeData != nil,
                    allowResumeRetry: allowResumeRetry)
            }
        }
        let task: URLSessionDownloadTask
        if let resumeData {
            task = downloadSession.downloadTask(
                withResumeData: resumeData, completionHandler: completion)
        } else {
            var request = URLRequest(url: downloadURL)
            request.cachePolicy = .reloadIgnoringLocalCacheData
            task = downloadSession.downloadTask(
                with: request, completionHandler: completion)
        }
        downloadTasks[item.id] = task
        let expected = item.expectedBytes ?? 0
        let observeProgress: (Progress) -> Void = {
            [weak self] progress in
            let fraction: Double
            if expected > 0, progress.completedUnitCount > 0 {
                fraction = max(progress.fractionCompleted,
                               Double(progress.completedUnitCount)
                                   / Double(expected))
            } else {
                fraction = progress.fractionCompleted
            }
            guard let self else { return }
            Task { @MainActor in
                self.updateDownloadProgress(
                    id: item.id, generation: generation,
                    fraction: fraction)
            }
        }
        progressObservations[item.id] = [
            task.progress.observe(\.fractionCompleted,
                                  options: [.new]) { progress, _ in
                observeProgress(progress)
            },
            task.progress.observe(\.completedUnitCount,
                                  options: [.new]) { progress, _ in
                observeProgress(progress)
            },
        ]
        task.resume()
    }

    private func updateDownloadProgress(id: String, generation: Int,
                                        fraction: Double) {
        guard downloadGenerations[id] == generation,
              var state = downloadStates[id], state.isDownloading
        else { return }
        let clamped = min(1, max(0, fraction))
        guard clamped >= 1 || abs(clamped - state.progress) >= 0.002
        else { return }
        state.progress = clamped
        downloadStates[id] = state
    }

    private func handleDownloadCompletion(
        item: CoreSoundFontItem, generation: Int, stagedURL: URL?,
        httpStatus: Int?, error: Error?, moveError: Error?,
        usedResumeData: Bool, allowResumeRetry: Bool
    ) {
        guard downloadGenerations[item.id] == generation else {
            if let stagedURL {
                try? FileManager.default.removeItem(at: stagedURL)
            }
            return
        }
        downloadTasks.removeValue(forKey: item.id)
        progressObservations.removeValue(forKey: item.id)
        let progress = downloadStates[item.id]?.progress ?? 0

        if let error {
            let urlError = error as? URLError
            if urlError?.code == .cancelled {
                downloadStates[item.id] = CoreSoundFontDownloadState(
                    progress: progress, isDownloading: false,
                    errorMessage: nil)
                return
            }
            let newResumeData = (error as NSError).userInfo[
                NSURLSessionDownloadTaskResumeData] as? Data
            if let newResumeData {
                saveResumeData(newResumeData, for: item)
            } else if usedResumeData && allowResumeRetry {
                saveResumeData(nil, for: item)
                downloadStates[item.id] = CoreSoundFontDownloadState(
                    progress: 0, isDownloading: false, errorMessage: nil)
                download(item, allowResumeRetry: false)
                return
            }
            downloadStates[item.id] = CoreSoundFontDownloadState(
                progress: progress, isDownloading: false,
                errorMessage: Self.downloadFailureMessage(
                    for: urlError,
                    hasResume: storedResumeData(for: item) != nil))
            return
        }
        if let httpStatus, !(200..<300).contains(httpStatus) {
            downloadStates[item.id] = CoreSoundFontDownloadState(
                progress: progress, isDownloading: false,
                errorMessage: "下载失败（服务器返回 HTTP \(httpStatus)），"
                    + "请稍后点「重试」。")
            return
        }
        guard let stagedURL else {
            downloadStates[item.id] = CoreSoundFontDownloadState(
                progress: progress, isDownloading: false,
                errorMessage: "下载失败："
                    + (moveError?.localizedDescription ?? "文件保存失败")
                    + "，请点「重试」。")
            return
        }
        downloadStates[item.id] = CoreSoundFontDownloadState(
            progress: 1, isDownloading: true, errorMessage: nil)
        let expectedBytes = item.expectedBytes
        let expectedSHA = item.sha256?.lowercased()
        Task { [weak self] in
            let result: Result<String, Error> = await Task.detached(
                priority: .utility) {
                do {
                    return .success(try Self.sha256Hex(ofFileAt: stagedURL))
                } catch {
                    return .failure(error)
                }
            }.value
            guard let self,
                  self.downloadGenerations[item.id] == generation else {
                try? FileManager.default.removeItem(at: stagedURL)
                return
            }
            let size = (try? stagedURL.resourceValues(
                forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
            let hashOK: Bool
            switch result {
            case .success(let hex):
                hashOK = expectedSHA == nil || hex == expectedSHA
            case .failure:
                hashOK = false
            }
            guard size == expectedBytes || expectedBytes == nil, hashOK
            else {
                try? FileManager.default.removeItem(at: stagedURL)
                self.saveResumeData(nil, for: item)
                self.downloadStates[item.id] =
                    CoreSoundFontDownloadState(
                        progress: 0, isDownloading: false,
                        errorMessage: "文件校验失败（大小或 SHA-256 不一致），"
                            + "已丢弃损坏文件，请重新下载。")
                return
            }
            guard let downloadURL = item.downloadURL else { return }
            let dest = self.downloadedDirectory
                .appendingPathComponent(downloadURL.lastPathComponent)
            do {
                try? FileManager.default.removeItem(at: dest)
                try FileManager.default.moveItem(at: stagedURL, to: dest)
            } catch {
                self.downloadStates[item.id] =
                    CoreSoundFontDownloadState(
                        progress: 1, isDownloading: false,
                        errorMessage: "下载完成但保存失败："
                            + error.localizedDescription + "，请点「重试」。")
                return
            }
            self.saveResumeData(nil, for: item)
            self.downloadStates.removeValue(forKey: item.id)
            self.reload()
            self.onDownloadFinished?(item.id)
        }
    }

    private static func downloadFailureMessage(for error: URLError?,
                                               hasResume: Bool) -> String {
        let resumeNote = hasResume
            ? "已保留下载进度，联网后点「重试」可续传。"
            : "请检查网络后点「重试」。"
        switch error?.code {
        case .notConnectedToInternet, .networkConnectionLost,
             .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed,
             .internationalRoamingOff, .callIsActive:
            return "网络连接失败。" + resumeNote
        case .timedOut:
            return "下载超时。" + resumeNote
        case .dataNotAllowed:
            return "蜂窝数据不可用（系统设置限制）。" + resumeNote
        default:
            let detail = error?.localizedDescription ?? "未知错误"
            return "下载失败：\(detail)。" + resumeNote
        }
    }

    private nonisolated static func sha256Hex(ofFileAt url: URL) throws
        -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = handle.readData(ofLength: 1024 * 1024)
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    func cancelDownload(_ item: CoreSoundFontItem) {
        guard downloadTasks[item.id] != nil
                || downloadStates[item.id]?.isDownloading == true
        else { return }
        let cancelGeneration = (downloadGenerations[item.id] ?? 0) + 1
        downloadGenerations[item.id] = cancelGeneration
        downloadTasks[item.id]?.cancel(byProducingResumeData: {
            [weak self] data in
            guard let self, let data else { return }
            Task { @MainActor in
                guard self.downloadGenerations[item.id]
                        == cancelGeneration else { return }
                self.saveResumeData(data, for: item)
            }
        })
        downloadTasks.removeValue(forKey: item.id)
        progressObservations.removeValue(forKey: item.id)
        downloadStates[item.id] = CoreSoundFontDownloadState(
            progress: downloadStates[item.id]?.progress ?? 0,
            isDownloading: false, errorMessage: nil)
    }

    /// 删除已下载文件（下载中先取消并清续传）；选中回退由
    /// 调用方接 CorePlayer.setSoundFont(builtinID)。
    func deleteDownloaded(_ item: CoreSoundFontItem) {
        guard item.isDownloadable else { return }
        downloadGenerations[item.id] =
            (downloadGenerations[item.id] ?? 0) + 1
        downloadTasks[item.id]?.cancel()
        downloadTasks.removeValue(forKey: item.id)
        progressObservations.removeValue(forKey: item.id)
        downloadStates.removeValue(forKey: item.id)
        saveResumeData(nil, for: item)
        for file in (try? FileManager.default.contentsOfDirectory(
            at: downloadedDirectory,
            includingPropertiesForKeys: nil)) ?? []
        where file.lastPathComponent
            .hasPrefix(".staging-\(item.legacyID)") {
            try? FileManager.default.removeItem(at: file)
        }
        if let downloadURL = item.downloadURL {
            try? FileManager.default.removeItem(
                at: downloadedDirectory.appendingPathComponent(
                    downloadURL.lastPathComponent))
        }
        reload()
    }

    // MARK: 导入 / 删除自定义库

    /// 导入自定义 sf2 并返回入库条目；失败 errorMessage 明说。
    /// sf3/dls 明确不支持。选用与可加载校验由调用方接
    /// CoreSoundFontLocator.canLoad + CorePlayer.setSoundFont。
    @discardableResult
    func importFile(at source: URL) -> CoreSoundFontItem? {
        let ext = source.pathExtension.lowercased()
        if ext == "sf3" {
            errorMessage = "不支持 SF3 音色库（Ogg 压缩采样），请换 SF2 格式。"
            return nil
        }
        if ext == "dls" {
            errorMessage = "不支持 DLS 音色库，请换 SF2 格式。"
            return nil
        }
        guard ext == "sf2" else {
            errorMessage = "请选择 .sf2 音色库文件（SF3 / DLS 不支持）。"
            return nil
        }
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        do {
            let handle = try FileHandle(forReadingFrom: source)
            defer { try? handle.close() }
            let head = handle.readData(ofLength: 12)
            guard head.count == 12,
                  Array(head[0..<4]) == Array("RIFF".utf8),
                  Array(head[8..<12]) == Array("sfbk".utf8) else {
                errorMessage = "这不是有效的 SF2 音色库（文件头校验失败）。"
                return nil
            }
            let sourceSize = (try? FileManager.default
                .attributesOfItem(atPath: source.path))?[.size]
                as? Int64 ?? -1
            guard sourceSize > 0,
                  sourceSize <= 512 * 1024 * 1024 else {
                errorMessage = "音色库文件过大（上限 512MB），未导入。"
                return nil
            }
            try? FileManager.default.createDirectory(
                at: importDirectory, withIntermediateDirectories: true)
            let free = (try? importDirectory.resourceValues(
                forKeys: [.volumeAvailableCapacityForImportantUsageKey])
                .volumeAvailableCapacityForImportantUsage) ?? Int64.max
            guard free > sourceSize + 16 * 1024 * 1024 else {
                errorMessage = "存储空间不足，音色库未导入。"
                return nil
            }
            let reserved = Set(catalogLibraryItems().map(\.id))
            let base = source.deletingPathExtension().lastPathComponent
            var dest = importDirectory
                .appendingPathComponent(source.lastPathComponent)
            var counter = 2
            while FileManager.default.fileExists(atPath: dest.path)
                    || reserved.contains(
                        dest.deletingPathExtension().lastPathComponent) {
                dest = importDirectory
                    .appendingPathComponent("\(base) \(counter).sf2")
                counter += 1
            }
            let staging = importDirectory.appendingPathComponent(
                ".importing-\(UUID().uuidString).sf2")
            do {
                try FileManager.default.copyItem(at: source, to: staging)
                try FileManager.default.moveItem(at: staging, to: dest)
            } catch {
                try? FileManager.default.removeItem(at: staging)
                throw error
            }
            reload()
            return item(forCoreID:
                dest.deletingPathExtension().lastPathComponent)
        } catch {
            errorMessage = "音色库导入失败：\(error.localizedDescription)"
            return nil
        }
    }

    func delete(_ item: CoreSoundFontItem) {
        guard !item.isCatalog, let url = item.url else { return }
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            errorMessage = "删除音色库失败：\(error.localizedDescription)"
            return
        }
        reload()
    }
}

// MARK: - 音色页

struct SoundFontView: View {
    @EnvironmentObject private var engine: CorePlayer
    @ObservedObject private var catalog = CoreSoundFontCatalog.shared
    @Environment(\.colorScheme) private var scheme
    @State private var pendingDelete: (item: CoreSoundFontItem,
                                       downloaded: Bool,
                                       wasSelected: Bool)?

    private var pal: Palette { Palette(isDark: scheme == .dark) }

    /// 当前全局库 Core id（旧 id 归一后比较）。
    private var selectedCoreID: String {
        CoreSoundFontCatalog.normalizedCoreID(engine.soundFontID)
    }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 12) {
                ModuleCard(number: "01", title: "音色模式", pal: pal,
                           entranceIndex: 0) {
                VStack(alignment: .leading, spacing: 8) {
                    CapsuleTabs(
                        options: CoreSoundMode.allCases.map {
                            ($0, $0.label)
                        },
                        selection: Binding(
                            get: { engine.soundMode },
                            set: { mode in
                                if mode == .noteBlock {
                                    engine.setSoundMode(.noteBlock)
                                } else if catalog.needsDownload(
                                    coreID: selectedCoreID),
                                   let item = catalog.item(
                                       forCoreID: selectedCoreID) {
                                    // 选中库未下载：切真实乐器
                                    // 并触发下载，下载前 locator
                                    // 回退 TimGM6mb 出声，选中
                                    // 状态与实际一致不弹回。
                                    engine.setSoundMode(.soundFont)
                                    catalog.download(item)
                                } else {
                                    engine.setSoundMode(.soundFont)
                                }
                            }),
                        pal: pal)
                    Text(engine.soundMode == .noteBlock
                         ? "自研合成音符块音色（无游戏采样），按 GM 乐器分组映射 harp/bell/guitar/bass/flute 等，鼓组分 drum/snare/hat。"
                         : "真实乐器：用 SF2 音色库演奏全部 128 种 GM 乐器与鼓组。")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
                }
                ModuleCard(number: "02", title: "SF2 音色库", pal: pal,
                           entranceIndex: 1) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .top, spacing: 8) {
                        Text("TimGM6mb 随包附带，开箱可用；GeneralUser GS / FluidR3 Mono 按需下载，下载后离线可用，可删除释放空间。")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                        Button {
                            importSoundFont()
                        } label: {
                            Label("导入 sf2", systemImage: "plus")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(pal.onAccent)
                                .padding(.horizontal, 12).frame(height: 30)
                                .background(pal.playGreen, in: Capsule())
                                .contentShape(Capsule())
                        }
                        .buttonStyle(PressScaleButtonStyle())
                        .fixedSize()
                    }
                    if let message = catalog.errorMessage {
                        HStack(spacing: 8) {
                            Text(message)
                                .font(.system(size: 11))
                                .foregroundStyle(pal.danger)
                                .fixedSize(horizontal: false,
                                           vertical: true)
                            Spacer(minLength: 0)
                            Button("知道了") {
                                catalog.errorMessage = nil
                            }
                            .font(.system(size: 11, weight: .semibold))
                            .buttonStyle(.plain)
                            .fixedSize()
                        }
                    }
                    ForEach(catalog.items) { item in
                        soundFontRow(item)
                    }
                    Text("支持 .sf2；SF3（Ogg 压缩采样）与 DLS 不支持，导入时会明确报错。下载支持断点续传并校验 SHA-256；切换音色库保留播放位置。")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
                }
                presetSection
                channelSection
            }
            .padding(Layout.page)
            .frame(maxWidth: .infinity, alignment: .leading)
            .animation(.snappy(duration: 0.3),
                       value: catalog.items.map(\.id))
            .animation(.easeInOut(duration: 0.2), value: selectedCoreID)
        }
        .scrollDismissesKeyboard(.interactively)
        .onAppear {
            catalog.reload()
            // 旧版 selectedSoundFont id 迁移到 Core id 落盘
            if selectedCoreID != engine.soundFontID {
                engine.setSoundFont(id: selectedCoreID)
            }
            let engine = engine
            catalog.onDownloadFinished = { [weak engine] coreID in
                guard let engine,
                      CoreSoundFontCatalog.normalizedCoreID(
                          engine.soundFontID) == coreID else { return }
                // 下载落盘后复核结构：坏文件回退内置
                // 并明说，不留选中却播不了的状态。
                if let item = CoreSoundFontCatalog.shared
                    .item(forCoreID: coreID),
                   !CoreSoundFontCatalog.shared.canLoad(item) {
                    engine.setSoundFont(
                        id: CoreSoundFontLocator.builtinID)
                    CoreSoundFontCatalog.shared.errorMessage =
                        "音色库「\(item.shortName)」下载后"
                        + "无法加载，已回退 TimGM6mb，"
                        + "可删除后重新下载。"
                    return
                }
                engine.setSoundFont(id: coreID)
            }
        }
        .confirmationDialog(
            "删除音色库「\(pendingDelete?.item.shortName ?? "")」？",
            isPresented: Binding(
                get: { pendingDelete != nil },
                set: { if !$0 { pendingDelete = nil } }),
            titleVisibility: .visible
        ) {
            Button("删除", role: .destructive) {
                guard let pending = pendingDelete else { return }
                pendingDelete = nil
                if pending.downloaded {
                    catalog.deleteDownloaded(pending.item)
                } else {
                    catalog.delete(pending.item)
                }
                if pending.wasSelected {
                    engine.setSoundFont(
                        id: CoreSoundFontLocator.builtinID)
                }
            }
            Button("取消", role: .cancel) { pendingDelete = nil }
        } message: {
            Text(pendingDelete?.downloaded == true
                 ? "将删除已下载文件释放空间，之后可重新下载。"
                 : "自定义音色库删除后不可恢复。")
        }
    }

    /// 选用整曲音色库统一口径：
    /// - 已选中且真实乐器模式：直接确认，不重复
    ///   校验、不误报「未选用」（旧版已选再点预设
    ///   整库探针失败就弹未选用，与对勾矛盾）。
    /// - 未下载目录库：先落选中+切模式再下载，
    ///   下载前回退 TimGM6mb，下载完自动生效；
    ///   旧版只下载不落选中，下载完仍显示没选。
    /// - 已下载/自定义：校验失败不切换并明说。
    private func apply(_ item: CoreSoundFontItem) {
        if selectedCoreID == item.id,
           engine.soundMode == .soundFont,
           !(item.isDownloadable && !item.isDownloaded) {
            return
        }
        if item.isDownloadable && !item.isDownloaded {
            engine.setSoundFont(id: item.id)
            engine.setSoundMode(.soundFont)
            catalog.download(item)
            return
        }
        if catalog.url(for: item) == nil || !catalog.canLoad(item) {
            catalog.errorMessage =
                "音色库「\(item.shortName)」无法加载，未选用。"
                + (item.isDownloadable
                   ? "文件可能损坏，可删除后重新下载。" : "")
            return
        }
        engine.setSoundFont(id: item.id)
        engine.setSoundMode(.soundFont)
    }

    private func importSoundFont() {
        let types = ["sf2", "sf3", "dls"].compactMap {
            UTType(filenameExtension: $0)
        }
        DocumentPicker.shared.present(
            types: types.isEmpty ? [.data] : types,
            allowsMultiple: false
        ) { result in
            switch result {
            case .failure(let error):
                if (error as? CocoaError)?.code != .userCancelled {
                    catalog.errorMessage = "音色库导入失败："
                        + error.localizedDescription
                }
            case .success(let urls):
                guard let url = urls.first,
                      let item = catalog.importFile(at: url)
                else { return }
                if let bankURL = catalog.url(for: item),
                   CoreSoundFontLocator.canLoad(url: bankURL) {
                    engine.setSoundFont(id: item.id)
                    engine.setSoundMode(.soundFont)
                } else {
                    catalog.errorMessage =
                        "音色库已导入但无法加载，未选用。"
                }
            }
        }
    }

    // MARK: - 02 音色库行（随包 / 按需下载 / 自定义）

    private func soundFontRow(_ item: CoreSoundFontItem) -> some View {
        let state = catalog.downloadStates[item.id]
        let needsDownload = item.isDownloadable && !item.isDownloaded
        let isSelected = selectedCoreID == item.id
        return HStack(spacing: 10) {
            Image(systemName: isSelected
                    ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(isSelected ? pal.green : .secondary)
                .contentTransition(.symbolEffect(.replace))
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name).font(.system(size: 14))
                    .lineLimit(2)
                    .minimumScaleFactor(0.85)
                Text(soundFontSubtitle(item, state: state))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                if isSelected, needsDownload {
                    Text("已选为全局，下载前播放回退 TimGM6mb")
                        .font(.system(size: 11))
                        .foregroundStyle(pal.accent)
                }
                if let message = state?.errorMessage {
                    Text(message)
                        .font(.system(size: 11))
                        .foregroundStyle(pal.danger)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 4)
            if needsDownload {
                if state?.isDownloading == true {
                    VStack(alignment: .trailing, spacing: 4) {
                        HStack(spacing: 6) {
                            ProgressView(value: state?.progress ?? 0)
                                .frame(width: 64)
                                .tint(pal.green)
                            Text("\(Int((state?.progress ?? 0) * 100))%")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(pal.secondary)
                                .fixedSize()
                        }
                        Text((state?.progress ?? 0) >= 1
                             ? "校验中…" : "下载中")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                    }
                    Button("取消") {
                        catalog.cancelDownload(item)
                    }
                    .buttonStyle(ChipButtonStyle(pal: pal))
                    .fixedSize()
                } else {
                    Button(downloadButtonTitle(item: item, state: state)) {
                        // 点下载即选用并下载（已选则只续传），
                        // 下载完自动生效，不再下完显示没选。
                        if isSelected {
                            catalog.download(item)
                        } else {
                            apply(item)
                        }
                    }
                    .buttonStyle(ChipButtonStyle(pal: pal))
                    .fixedSize()
                    if (state?.progress ?? 0) > 0 {
                        Button(role: .destructive) {
                            pendingDelete = (item, true, isSelected)
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(ChipButtonStyle(pal: pal, danger: true))
                        .fixedSize()
                        .accessibilityLabel("清除下载进度")
                    }
                }
            } else {
                if !isSelected || engine.soundMode != .soundFont {
                    Button("选用") { apply(item) }
                        .buttonStyle(ChipButtonStyle(pal: pal))
                        .fixedSize()
                }
                if item.isDownloaded {
                    Button(role: .destructive) {
                        pendingDelete = (item, true, isSelected)
                    } label: {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(ChipButtonStyle(pal: pal, danger: true))
                    .fixedSize()
                    .accessibilityLabel("删除下载的音色库")
                } else if !item.isCatalog {
                    Button(role: .destructive) {
                        pendingDelete = (item, false, isSelected)
                    } label: {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(ChipButtonStyle(pal: pal, danger: true))
                    .fixedSize()
                    .accessibilityLabel("删除音色库")
                }
            }
        }
        .padding(10)
        .background(isSelected ? pal.greenSoft : pal.panelAlt,
                    in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14)
            .stroke(pal.border, lineWidth: 1))
        .transition(.opacity.combined(with: .move(edge: .top)))
    }

    private func soundFontSubtitle(
        _ item: CoreSoundFontItem, state: CoreSoundFontDownloadState?
    ) -> String {
        if item.isBundle {
            return "内置 · 随包附带"
        }
        if item.isDownloadable {
            if item.isDownloaded {
                return "已下载 · \(item.sizeText)"
            }
            if state?.isDownloading == true {
                return "按需下载 · \(item.sizeText)"
            }
            if (state?.progress ?? 0) > 0 {
                return "已暂停 \(Int((state?.progress ?? 0) * 100))%"
                    + " · \(item.sizeText)"
            }
            if catalog.hasResumeData(for: item) {
                return "已暂停 · \(item.sizeText)"
            }
            return "未下载 · \(item.sizeText)"
        }
        return "自定义 · \(item.sizeText)"
    }

    private func downloadButtonTitle(
        item: CoreSoundFontItem, state: CoreSoundFontDownloadState?
    ) -> String {
        if state?.errorMessage != nil { return "重试" }
        if (state?.progress ?? 0) > 0
            || catalog.hasResumeData(for: item) {
            return "继续下载"
        }
        return "下载"
    }

    // MARK: - 03 一键预设（整曲换全局音色）

    private var presetSection: some View {
        ModuleCard(number: "03", title: "一键预设", pal: pal,
                   entranceIndex: 2) {
        VStack(alignment: .leading, spacing: 8) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 104),
                                         spacing: 8)],
                      alignment: .leading, spacing: 8) {
                presetCapsule(id: nil, label: "音符盒")
                ForEach(catalog.catalogItems) { item in
                    presetCapsule(
                        id: item.id,
                        label: item.isDownloadable && !item.isDownloaded
                            ? "\(item.shortName) ↓" : item.shortName)
                }
                ForEach(catalog.importedItems) { item in
                    presetCapsule(id: item.id, label: item.shortName)
                }
            }
            Text("整曲一套音色：音符盒合成，或选一个 SF2 音色库演奏全部通道。")
                .font(.system(size: 11)).foregroundStyle(.secondary)
        }
        }
    }

    /// id=nil 为音符盒预设。
    private func presetCapsule(id: String?, label: String) -> some View {
        let selected = id == nil
            ? engine.soundMode == .noteBlock
            : engine.soundMode == .soundFont && selectedCoreID == id
        return Button {
            if let id, let item = catalog.item(forCoreID: id) {
                apply(item)
            } else {
                engine.setSoundMode(.noteBlock)
            }
        } label: {
            Text(label)
                .font(.system(size: 12,
                              weight: selected ? .semibold : .regular))
                .foregroundStyle(selected ? Color.black : pal.text)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .frame(maxWidth: .infinity)
                .frame(minHeight: 30)
                .padding(.horizontal, 8)
                .background(selected ? Color.white : pal.glassFill,
                            in: Capsule())
                .overlay(Capsule().stroke(
                    selected ? pal.borderStrong : pal.border, lineWidth: 1))
                .contentShape(Capsule())
        }
        .buttonStyle(PressScaleButtonStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    // MARK: - 04 通道（全局音色一览，无每轨指定）

    private var channelSection: some View {
        ModuleCard(number: "04", title: "通道音色", pal: pal,
                   entranceIndex: 3) {
        VStack(alignment: .leading, spacing: 6) {
            if let parsed = engine.parsed {
                Text("新引擎整曲一套音色，全部通道跟随全局「\(coreGlobalTimbreLabel(engine))」。")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                ForEach(parsed.channels) { info in
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("通道 \(info.channel + 1)")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(pal.text)
                            Text(coreInstrumentName(info))
                                .font(.system(size: 11))
                                .foregroundStyle(pal.secondary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                        }
                        .frame(minWidth: 76, alignment: .leading)
                        TimbreTag(text: coreGlobalTimbreLabel(engine),
                                  pal: pal, assigned: false)
                        Spacer(minLength: 2)
                    }
                    .padding(.horizontal, 8).padding(.vertical, 5)
                    .background(pal.panelAlt,
                                in: RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12)
                        .stroke(pal.border, lineWidth: 1))
                }
            } else {
                Text("还没有打开曲目：先在曲库播放一首，再回来查看各通道音色。")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            }
        }
        }
    }
}
