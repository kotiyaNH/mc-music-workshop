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

/// 系统因后台下载事件唤起 App 时的完成回调钩子：
/// App 入口的 UIApplicationDelegate 在
/// handleEventsForBackgroundURLSession 里把系统
/// completionHandler 存到这里，目录在下载全部
/// 落定（校验落盘/失败）后调用，系统才收回
/// 后台时间。不挂载也能下载（重建 session 即
/// 接回调），只是后台校验时间可能被系统收紧，
/// 靠 staging 恢复兜底。
enum CoreSoundFontBackgroundEvents {
    nonisolated(unsafe) static var completionHandler:
        (() -> Void)?
}

/// 后台下载 delegate：background URLSession 只支持
/// delegate 回调（completion handler 任务切后台即断，
/// 是 P6 根源）。didFinishDownloadingTo 里必须同步
/// 把临时文件挪到 staging（回调返回系统即删临时
/// 文件）；didComplete 再把 staging/状态码/错误合并
/// 一次回调目录，避免两段回调跨 MainActor 乱序。
/// taskDescription 编码 coreID/legacyID/代际/续传
/// 标记，杀进程重开后靠它认领在途任务。
private final class CoreSoundFontDownloadDelegate:
    NSObject, URLSessionDownloadDelegate {
    var stagingURLProvider:
        ((URLSessionDownloadTask) -> URL?)?
    var onProgress:
        ((URLSessionDownloadTask, Int64, Int64) -> Void)?
    var onComplete:
        ((URLSessionDownloadTask, URL?, Int?, Error?) -> Void)?

    private let lock = NSLock()
    private var finishes: [Int: (stagedURL: URL?,
                                  httpStatus: Int?)] = [:]

    func urlSession(_ session: URLSession,
                    downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        onProgress?(downloadTask, totalBytesWritten,
                    totalBytesExpectedToWrite)
    }

    func urlSession(_ session: URLSession,
                    downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        let httpStatus = (downloadTask.response
            as? HTTPURLResponse)?.statusCode
        var stagedURL: URL?
        if httpStatus.map({ (200..<300).contains($0) }) ?? true,
           let staging = stagingURLProvider?(downloadTask) {
            try? FileManager.default.removeItem(at: staging)
            if (try? FileManager.default.moveItem(
                at: location, to: staging)) != nil {
                stagedURL = staging
            }
        }
        lock.lock()
        finishes[downloadTask.taskIdentifier] =
            (stagedURL, httpStatus)
        lock.unlock()
    }

    func urlSession(_ session: URLSession,
                    task: URLSessionTask,
                    didCompleteWithError error: Error?) {
        guard let downloadTask = task
            as? URLSessionDownloadTask else { return }
        lock.lock()
        let finish = finishes.removeValue(
            forKey: downloadTask.taskIdentifier)
        lock.unlock()
        onComplete?(downloadTask, finish?.stagedURL,
                    finish?.httpStatus, error)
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

    /// 导入进行中（后台哈希/拷贝）：UI 明示并锁导入
    /// 入口，reload 也不清在途 .importing- staging。
    @Published private(set) var isImporting = false

    private var downloadTasks: [String: URLSessionDownloadTask] = [:]
    private var resumeDataByID: [String: Data] = [:]
    private var downloadGenerations: [String: Int] = [:]
    private let downloadDelegate =
        CoreSoundFontDownloadDelegate()
    private let downloadSession: URLSession

    init() {
        // 后台传输：切后台/锁屏/系统回收进程后由
        // 系统继续下载，进程被唤起后重建同 identifier
        // session 即接回在途任务与完成回调。
        // isDiscretionary=false 不等「最佳时机」拖延；
        // waitsForConnectivity=true 断网等待恢复续传
        // 而非直接失败。用户手动划掉 App 时系统会
        // 取消后台传输（平台规则），靠 resume data
        // 重开点「继续下载」续传，页面文案已明说。
        let config = URLSessionConfiguration.background(
            withIdentifier:
                "ci.kz.kotiya.midiplayer.soundfont-downloads")
        config.sessionSendsLaunchEvents = true
        config.isDiscretionary = false
        config.waitsForConnectivity = true
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 6 * 60 * 60
        downloadSession = URLSession(
            configuration: config, delegate: downloadDelegate,
            delegateQueue: nil)
        downloadDelegate.stagingURLProvider = { task in
            guard let meta = Self.downloadMeta(from: task)
            else { return nil }
            // delegate 队列调用：路径静态算，不碰
            // MainActor 隔离的 downloadedDirectory
            return CoreSoundFontLocator.directories[1]
                .appendingPathComponent(
                    ".staging-\(meta.legacyID)"
                    + "-\(meta.generation).sf2")
        }
        downloadDelegate.onProgress = {
            [weak self] task, written, expected in
            guard let self,
                  let meta = Self.downloadMeta(from: task)
            else { return }
            let fraction = expected > 0
                ? Double(written) / Double(expected) : 0
            Task { @MainActor in
                self.updateDownloadProgress(
                    id: meta.coreID,
                    generation: meta.generation,
                    fraction: fraction)
            }
        }
        downloadDelegate.onComplete = {
            [weak self] task, stagedURL, httpStatus, error in
            guard let self,
                  let meta = Self.downloadMeta(from: task)
            else {
                if let stagedURL {
                    try? FileManager.default
                        .removeItem(at: stagedURL)
                }
                return
            }
            Task { @MainActor in
                guard let item = self.item(
                        forCoreID: meta.coreID)
                else {
                    if let stagedURL {
                        try? FileManager.default
                            .removeItem(at: stagedURL)
                    }
                    return
                }
                self.handleDownloadCompletion(
                    item: item, generation: meta.generation,
                    stagedURL: stagedURL,
                    httpStatus: httpStatus, error: error,
                    moveError: nil,
                    usedResumeData: meta.usedResumeData,
                    allowResumeRetry: meta.allowResumeRetry)
                self.invokeBackgroundCompletionIfIdle()
            }
        }
        reload()
        recoverStagedDownloads()
        reattachBackgroundDownloads()
    }

    /// taskDescription 元数据：coreID/legacyID/代际/
    /// 是否用了续传数据/失败后是否允许弃续传重试。
    private struct DownloadMeta {
        let coreID: String
        let legacyID: String
        let generation: Int
        let usedResumeData: Bool
        let allowResumeRetry: Bool
    }

    private nonisolated static func downloadMeta(
        from task: URLSessionTask) -> DownloadMeta? {
        guard let raw = task.taskDescription else { return nil }
        let parts = raw.split(separator: "|",
                              omittingEmptySubsequences: false)
        guard parts.count == 6, parts[0] == "sf2",
              let generation = Int(parts[3]) else { return nil }
        return DownloadMeta(
            coreID: String(parts[1]),
            legacyID: String(parts[2]),
            generation: generation,
            usedResumeData: parts[4] == "1",
            allowResumeRetry: parts[5] == "1")
    }

    /// 重开认领在途后台任务：恢复下载中状态与进度，
    /// 完成回调随后经 delegate 正常落盘校验。
    /// 已完成待投递的任务（state=.completed）不认领，
    /// 只等 delegate 回调，免完成后再被标回下载中。
    private func reattachBackgroundDownloads() {
        downloadSession.getAllTasks { [weak self] tasks in
            guard let self else { return }
            let downloads = tasks.compactMap {
                $0 as? URLSessionDownloadTask
            }
            Task { @MainActor in
                for task in downloads {
                    guard task.state == .running
                            || task.state == .suspended,
                          let meta = Self.downloadMeta(
                            from: task),
                          let item = self.item(
                            forCoreID: meta.coreID),
                          item.isDownloadable,
                          !item.isDownloaded else { continue }
                    if self.downloadTasks[item.id] != nil
                        || self.downloadGenerations[item.id]
                            != nil {
                        // 本进程已对该库有过动作（新下载/
                        // 取消/ staging 校验中）：旧在途
                        // 任务一律取消，绝不覆盖代际把
                        // 校验中的 staging 误杀、也不把
                        // 用户已取消的下载复活成下载中。
                        task.cancel()
                        continue
                    }
                    self.downloadTasks[item.id] = task
                    self.downloadGenerations[item.id] =
                        meta.generation
                    let expected = item.expectedBytes ?? 0
                    let received = task.countOfBytesReceived
                    self.downloadStates[item.id] =
                        CoreSoundFontDownloadState(
                            progress: expected > 0
                                ? min(1, Double(received)
                                      / Double(expected))
                                : 0,
                            isDownloading: true,
                            errorMessage: nil)
                }
            }
        }
    }

    /// 杀进程发生在「下载完挪入 staging、校验落盘
    /// 前」时 staging 完整留在盘上：重开直接接
    /// 校验落盘，不要求重下整库。
    private func recoverStagedDownloads() {
        for item in catalogLibraryItems()
        where item.isDownloadable && !item.isDownloaded {
            guard let expected = item.expectedBytes else {
                continue
            }
            let prefix = ".staging-\(item.legacyID)-"
            let files = (try? FileManager.default
                .contentsOfDirectory(
                    at: downloadedDirectory,
                    includingPropertiesForKeys: [.fileSizeKey]))
                ?? []
            for file in files
            where file.lastPathComponent.hasPrefix(prefix) {
                let size = (try? file.resourceValues(
                    forKeys: [.fileSizeKey]).fileSize)
                    .map(Int64.init)
                guard size == expected else { continue }
                let generationText = file
                    .deletingPathExtension().lastPathComponent
                    .dropFirst(prefix.count)
                let generation = Int(generationText)
                    ?? ((downloadGenerations[item.id] ?? 0) + 1)
                downloadGenerations[item.id] = generation
                downloadStates[item.id] =
                    CoreSoundFontDownloadState(
                        progress: 1, isDownloading: true,
                        errorMessage: nil)
                handleDownloadCompletion(
                    item: item, generation: generation,
                    stagedURL: file, httpStatus: 200,
                    error: nil, moveError: nil,
                    usedResumeData: false,
                    allowResumeRetry: false)
                break
            }
        }
    }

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
        // 导入后台拷贝中不碰 staging（onAppear reload
        // 会删掉正在写的半成品）；非导入期才清孤儿
        if !isImporting {
            for file in (try? fm.contentsOfDirectory(
                at: importDirectory,
                includingPropertiesForKeys: nil)) ?? []
            where file.lastPathComponent
                .hasPrefix(".importing-") {
                try? fm.removeItem(at: file)
            }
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
                // 大小已完整的 staging 是「下载完、
                // 校验前被杀」的恢复点，留给
                // recoverStagedDownloads 接校验，
                // 不当孤儿删掉逼用户重下整库
                let size = (try? file.resourceValues(
                    forKeys: [.fileSizeKey]).fileSize)
                    .map(Int64.init)
                let recoverable = owner != nil
                    && owner!.expectedBytes != nil
                    && size == owner!.expectedBytes
                if !recoverable,
                   owner == nil
                    || downloadStates[owner!.id]?
                        .isDownloading != true {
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

    // MARK: 按需下载（后台传输 + 断点续传 + SHA-256 校验）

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
        // 后台 session 任务不带 completion handler，
        // 进度/完成走 delegate；元数据编码进
        // taskDescription，杀进程重开靠它认领。
        let task: URLSessionDownloadTask
        if let resumeData {
            task = downloadSession.downloadTask(
                withResumeData: resumeData)
        } else {
            var request = URLRequest(url: downloadURL)
            request.cachePolicy = .reloadIgnoringLocalCacheData
            task = downloadSession.downloadTask(with: request)
        }
        task.taskDescription = [
            "sf2", item.id, item.legacyID,
            String(generation),
            resumeData != nil ? "1" : "0",
            allowResumeRetry ? "1" : "0",
        ].joined(separator: "|")
        downloadTasks[item.id] = task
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

    /// 无在途下载时调用系统后台唤起完成回调。
    private func invokeBackgroundCompletionIfIdle() {
        guard downloadTasks.isEmpty,
              !downloadStates.values.contains(
                where: { $0.isDownloading })
        else { return }
        let handler = CoreSoundFontBackgroundEvents
            .completionHandler
        CoreSoundFontBackgroundEvents
            .completionHandler = nil
        handler?()
    }

    private func handleDownloadCompletion(
        item: CoreSoundFontItem, generation: Int, stagedURL: URL?,
        httpStatus: Int?, error: Error?, moveError: Error?,
        usedResumeData: Bool, allowResumeRetry: Bool
    ) {
        // 杀进程期间后台下载完成、重开后 delegate
        // 直接投递完成回调时，本进程还没认领过该库
        // （代际为空）：认领这个代际继续校验落盘，
        // 不能当过期回调把下完的整库删掉逼重下。
        // 本进程已取消/删除时，代际已被推进为
        // generation+1，不走这条认领路。
        if downloadGenerations[item.id] == nil {
            downloadGenerations[item.id] = generation
        }
        guard downloadGenerations[item.id] == generation else {
            if let stagedURL {
                try? FileManager.default.removeItem(at: stagedURL)
            }
            return
        }
        downloadTasks.removeValue(forKey: item.id)
        let progress = downloadStates[item.id]?.progress ?? 0

        if let error {
            let urlError = error as? URLError
            let newResumeData = (error as NSError).userInfo[
                NSURLSessionDownloadTaskResumeData] as? Data
            if urlError?.code == .cancelled {
                // 系统取消（划掉 App/后台回收）同样带
                // resume data：不存下来重试就得从零下
                // 整库，按钮也翻不成「继续下载」。
                if let newResumeData {
                    saveResumeData(newResumeData, for: item)
                }
                downloadStates[item.id] = CoreSoundFontDownloadState(
                    progress: progress, isDownloading: false,
                    errorMessage: nil)
                invokeBackgroundCompletionIfIdle()
                return
            }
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
            invokeBackgroundCompletionIfIdle()
            return
        }
        if let httpStatus, !(200..<300).contains(httpStatus) {
            // HTTP 错误时旧 resume data 已失效：留着
            // 重试会拿同一份续传数据反复撞同一错误，
            // 清掉让重试从头下。
            saveResumeData(nil, for: item)
            downloadStates[item.id] = CoreSoundFontDownloadState(
                progress: progress, isDownloading: false,
                errorMessage: "下载失败（服务器返回 HTTP \(httpStatus)），"
                    + "请稍后点「重试」。")
            invokeBackgroundCompletionIfIdle()
            return
        }
        guard let stagedURL else {
            saveResumeData(nil, for: item)
            downloadStates[item.id] = CoreSoundFontDownloadState(
                progress: progress, isDownloading: false,
                errorMessage: "下载失败："
                    + (moveError?.localizedDescription ?? "文件保存失败")
                    + "，请点「重试」。")
            invokeBackgroundCompletionIfIdle()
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
                self.invokeBackgroundCompletionIfIdle()
                return
            }
            guard let downloadURL = item.downloadURL else {
                self.invokeBackgroundCompletionIfIdle()
                return
            }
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
                self.invokeBackgroundCompletionIfIdle()
                return
            }
            self.saveResumeData(nil, for: item)
            self.downloadStates.removeValue(forKey: item.id)
            self.reload()
            self.onDownloadFinished?(item.id)
            self.invokeBackgroundCompletionIfIdle()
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
                // 续传数据落盘后重发状态，页面按钮
                // 才从「重新下载」翻成「继续下载」
                if let state = self.downloadStates[item.id] {
                    self.downloadStates[item.id] = state
                }
            }
        })
        downloadTasks.removeValue(forKey: item.id)
        downloadStates[item.id] = CoreSoundFontDownloadState(
            progress: downloadStates[item.id]?.progress ?? 0,
            isDownloading: false, errorMessage: nil)
        invokeBackgroundCompletionIfIdle()
    }

    /// 删除已下载文件（下载中先取消并清续传）；选中回退由
    /// 调用方接 CorePlayer.setSoundFont(builtinID)。
    func deleteDownloaded(_ item: CoreSoundFontItem) {
        guard item.isDownloadable else { return }
        downloadGenerations[item.id] =
            (downloadGenerations[item.id] ?? 0) + 1
        downloadTasks[item.id]?.cancel()
        downloadTasks.removeValue(forKey: item.id)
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
        invokeBackgroundCompletionIfIdle()
    }

    // MARK: 导入 / 删除自定义库

    /// 导入结果：入库条目 id + 去重命中说明/失败原因。
    private struct ImportOutcome: Sendable {
        var itemID: String?
        var notice: String?
    }

    /// 导入自定义 sf2（后台版）：哈希去重 + 拷贝全在
    /// 后台，512MB 大库不卡主线程、不拖播放调度。
    /// 同哈希已入库（含目录库）不重复占空间，返回
    /// 已有条目并明说。sf3/dls 明确不支持。选用与
    /// 可加载校验由调用方接 canLoad + setSoundFont。
    @discardableResult
    func importFileAsync(at source: URL) async
        -> CoreSoundFontItem? {
        guard !isImporting else {
            errorMessage = "正在导入音色库，稍等片刻再导入。"
            return nil
        }
        isImporting = true
        defer { isImporting = false }
        let scoped = source
            .startAccessingSecurityScopedResource()
        defer {
            if scoped {
                source.stopAccessingSecurityScopedResource()
            }
        }
        let snapshot = items
        let importDir = importDirectory
        let downloadedDir = downloadedDirectory
        let outcome = await Task.detached(priority: .utility) {
            Self.performImport(
                source: source, snapshot: snapshot,
                importDirectory: importDir,
                downloadedDirectory: downloadedDir)
        }.value
        return finishImport(outcome)
    }

    /// 同步版（兼容既有调用方签名）：去重口径与后台
    /// 版一致，但哈希/拷贝在调用线程跑，大库会卡
    /// UI——新调用一律走 importFileAsync。
    @discardableResult
    func importFile(at source: URL) -> CoreSoundFontItem? {
        guard !isImporting else {
            errorMessage = "正在导入音色库，稍等片刻再导入。"
            return nil
        }
        isImporting = true
        defer { isImporting = false }
        let scoped = source
            .startAccessingSecurityScopedResource()
        defer {
            if scoped {
                source.stopAccessingSecurityScopedResource()
            }
        }
        let outcome = Self.performImport(
            source: source, snapshot: items,
            importDirectory: importDirectory,
            downloadedDirectory: downloadedDirectory)
        return finishImport(outcome)
    }

    private func finishImport(_ outcome: ImportOutcome)
        -> CoreSoundFontItem? {
        if let notice = outcome.notice {
            errorMessage = notice
        }
        guard let itemID = outcome.itemID else { return nil }
        reload()
        return item(forCoreID: itemID)
    }

    /// 导入核心（任意线程）：校验 → 同大小候选哈希
    /// 去重 → 拷贝入库。无同大小候选时不哈希整文件，
    /// 常规导入零额外整读。
    private nonisolated static func performImport(
        source: URL, snapshot: [CoreSoundFontItem],
        importDirectory: URL, downloadedDirectory: URL
    ) -> ImportOutcome {
        let ext = source.pathExtension.lowercased()
        if ext == "sf3" {
            return ImportOutcome(itemID: nil, notice:
                "不支持 SF3 音色库，请换 SF2 格式的音色库。")
        }
        if ext == "dls" {
            return ImportOutcome(itemID: nil, notice:
                "不支持 DLS 音色库，请换 SF2 格式。")
        }
        guard ext == "sf2" else {
            return ImportOutcome(itemID: nil, notice:
                "请选择 .sf2 音色库文件（SF3 / DLS 不支持）。")
        }
        do {
            let handle = try FileHandle(forReadingFrom: source)
            let head = handle.readData(ofLength: 12)
            try? handle.close()
            guard head.count == 12,
                  Array(head[0..<4]) == Array("RIFF".utf8),
                  Array(head[8..<12]) == Array("sfbk".utf8)
            else {
                return ImportOutcome(itemID: nil, notice:
                    "这不是有效的 SF2 音色库，文件内容不对。")
            }
            let sourceSize = (try? FileManager.default
                .attributesOfItem(atPath: source.path))?[.size]
                as? Int64 ?? -1
            guard sourceSize > 0,
                  sourceSize <= 512 * 1024 * 1024 else {
                return ImportOutcome(itemID: nil, notice:
                    "音色库文件过大（上限 512MB），未导入。")
            }
            // 去重候选：已入库文件同大小者 + 目录库
            // 期望大小相同者；任一候选存在才哈希源文件
            let existing = snapshot.filter { item in
                guard let url = item.url,
                      !item.isBundle else { return false }
                let size = (try? url.resourceValues(
                    forKeys: [.fileSizeKey]).fileSize)
                    .map(Int64.init)
                return size == sourceSize
            }
            let catalogMatches = snapshot.filter {
                $0.isDownloadable
                    && $0.expectedBytes == sourceSize
                    && $0.sha256 != nil
            }
            if !existing.isEmpty || !catalogMatches.isEmpty {
                let sourceHash = try sha256Hex(ofFileAt: source)
                for item in existing {
                    guard let url = item.url,
                          (try? sha256Hex(ofFileAt: url))
                            == sourceHash else { continue }
                    return ImportOutcome(
                        itemID: item.id,
                        notice: "已存在相同音色库"
                            + "「\(item.shortName)」，"
                            + "未重复导入，已选用已有库。")
                }
                for item in catalogMatches
                where item.sha256?.lowercased() == sourceHash {
                    if item.isDownloaded {
                        return ImportOutcome(
                            itemID: item.id,
                            notice: "已存在相同音色库"
                                + "「\(item.shortName)」，"
                                + "未重复导入，已选用已有库。")
                    }
                    // 与目录库同哈希但未下载：直接落到
                    // 下载目录入库，免再下载一份占双份
                    guard let downloadURL = item.downloadURL
                    else { continue }
                    try copyIntoPlace(
                        source: source,
                        directory: downloadedDirectory,
                        destName: downloadURL
                            .lastPathComponent,
                        sourceSize: sourceSize)
                    return ImportOutcome(
                        itemID: item.id,
                        notice: "导入的正是目录库"
                            + "「\(item.shortName)」，"
                            + "已直接入库，无需再下载。")
                }
            }
            let reserved = Set(snapshot.filter(\.isCatalog)
                .map(\.id))
            let base = source.deletingPathExtension()
                .lastPathComponent
            var destName = source.lastPathComponent
            var counter = 2
            while FileManager.default.fileExists(
                    atPath: importDirectory
                        .appendingPathComponent(destName).path)
                    || reserved.contains(
                        (destName as NSString)
                            .deletingPathExtension) {
                destName = "\(base) \(counter).sf2"
                counter += 1
            }
            try copyIntoPlace(
                source: source, directory: importDirectory,
                destName: destName, sourceSize: sourceSize)
            return ImportOutcome(
                itemID: (destName as NSString)
                    .deletingPathExtension,
                notice: nil)
        } catch {
            return ImportOutcome(itemID: nil, notice:
                "音色库导入失败：\(error.localizedDescription)")
        }
    }

    /// 空间检查 + staging 拷贝 + 原子落位（任意线程）。
    private nonisolated static func copyIntoPlace(
        source: URL, directory: URL, destName: String,
        sourceSize: Int64
    ) throws {
        try? FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true)
        let free = (try? directory.resourceValues(
            forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage)
            ?? Int64.max
        guard free > sourceSize + 16 * 1024 * 1024 else {
            throw NSError(
                domain: "CoreSoundFontCatalog", code: 1,
                userInfo: [NSLocalizedDescriptionKey:
                    "存储空间不足，音色库未导入。"])
        }
        let staging = directory.appendingPathComponent(
            ".importing-\(UUID().uuidString).sf2")
        do {
            try FileManager.default.copyItem(
                at: source, to: staging)
            let dest = directory
                .appendingPathComponent(destName)
            try? FileManager.default.removeItem(at: dest)
            try FileManager.default.moveItem(
                at: staging, to: dest)
        } catch {
            try? FileManager.default.removeItem(at: staging)
            throw error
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

/// UI2 音色库：玻璃分组卡 + DesignTokens，与搜索/
 /// 设置同口径（旧 ModuleCard/Palette 样式退役）。
 /// 选用/下载/删除逻辑不变，只换呈现。
struct SoundFontView: View {
    @EnvironmentObject private var engine: CorePlayer
    @Environment(\.accessibilityReduceMotion)
    private var reduceMotion
    @Environment(\.verticalSizeClass)
    private var verticalSizeClass

    /// iPhone 横屏紧凑：四分组左右双列（左模式+
    /// 音色库、右预设+通道）、限宽放宽、底部避让
    /// 横屏 Dock 46；竖屏单列限宽 680 零变化。
    /// 左右灵动岛由系统 safe area 避让。
    private var isLandscape: Bool {
        UI2Landscape.isCompact(verticalSizeClass)
    }
    /// 底部避让只算一份：竖屏搜索页外层已加
    /// contentMargins 58、Studio 面板内无 Dock，
    /// 内层再加 58 会双叠/白占矮高，竖屏只留
    /// 12 呼吸距；横屏外层归零，内层担 46。
    private var dockClearance: CGFloat {
        isLandscape ? UI2Landscape.dockClearance : 12
    }
    @ObservedObject private var catalog = CoreSoundFontCatalog.shared
    /// paused = 只清续传进度（未下完），与删已
    /// 下载文件文案不同，确认框须分开说。
    @State private var pendingDelete: (item: CoreSoundFontItem,
                                       downloaded: Bool,
                                       wasSelected: Bool,
                                       paused: Bool)?
    /// 页内非模态提示：选用/校验/加载类反馈走
    /// 这里置顶横幅，不写 catalog.errorMessage
    /// ——后者会被根容器统一 Alert 弹出，与页内
    /// 提示重复且打断操作（加载中连点也弹窗）。
    /// catalog 自身导入/删除错误仍走根 Alert。
    @State private var pageNotice: String?
    /// 正在后台校验可加载性的库 id（自定义库
    /// 真探针整库实例化，同步跑会卡主线程，
    /// 点了像没反应/搭不上去）。
    @State private var checkingItemID: String?

    private var selectedCoreID: String {
        CoreSoundFontCatalog.normalizedCoreID(engine.soundFontID)
    }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading,
                   spacing: isLandscape ? 12 : 16) {
                // 页内提示置顶通栏：预设/模式操作失败
                // 时不在音色库卡内找（横屏右列操作、
                // 提示在左列卡内常不在视口）
                if let message = pageNotice {
                    noticeBanner(message)
                        .transition(.gradientBlurPop)
                }
                Group {
                if isLandscape {
                    HStack(alignment: .top, spacing: 16) {
                        VStack(alignment: .leading,
                               spacing: 16) {
                            modeSection
                            librarySection
                        }
                        .frame(maxWidth: .infinity,
                               alignment: .leading)
                        VStack(alignment: .leading,
                               spacing: 16) {
                            presetSection
                            channelSection
                        }
                        .frame(maxWidth: .infinity,
                               alignment: .leading)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 22) {
                        modeSection
                        librarySection
                        presetSection
                        channelSection
                    }
                }
                }
            }
            .padding(.horizontal, DesignTokens.margin)
            .padding(.top, isLandscape ? 4 : 6)
            .padding(.bottom, dockClearance)
            .frame(maxWidth: isLandscape ? 980 : 680,
                   alignment: .leading)
            .frame(maxWidth: .infinity)
            .animation(UI2Motion.resolve(
                reduceMotion: reduceMotion,
                .snappy(duration: 0.3)),
                value: catalog.items.map(\.id))
            .animation(UI2Motion.resolve(
                reduceMotion: reduceMotion,
                .easeInOut(duration: 0.2)),
                value: selectedCoreID)
            // 错误/加载横幅出现退场同闸门动画，
            // 不硬切；减弱动态时 resolve 给 nil
            .animation(UI2Motion.resolve(
                reduceMotion: reduceMotion,
                .snappy(duration: 0.3)),
                value: pageNotice)
            .animation(UI2Motion.resolve(
                reduceMotion: reduceMotion,
                .easeInOut(duration: 0.2)),
                value: engine.isLoadingSoundFont)
        }
        .scrollDismissesKeyboard(.interactively)
        .onChange(of: pageNotice) { _, message in
            // VoiceOver 主动播报，不靠用户滑到横幅
            if let message {
                AccessibilityNotification
                    .Announcement(message).post()
            }
        }
        .foregroundStyle(DesignTokens.ink)
        .onAppear {
            catalog.reload()
            if catalog.item(forCoreID: selectedCoreID) == nil {
                // 已选库文件已被删/丢失：locator 会
                // 静默回退内置播，页面却无任何选中
                // 行，用户以为声音搭不上去。明说回退
                engine.setSoundFont(
                    id: CoreSoundFontLocator.builtinID)
                pageNotice = "已选音色库不存在，"
                    + "已回退 TimGM6mb。"
            } else if selectedCoreID != engine.soundFontID {
                engine.setSoundFont(id: selectedCoreID)
            }
            let engine = engine
            let notice = $pageNotice
            catalog.onDownloadFinished = { [weak engine] coreID in
                guard let engine else { return }
                let item = CoreSoundFontCatalog.shared
                    .item(forCoreID: coreID)
                guard CoreSoundFontCatalog.normalizedCoreID(
                    engine.soundFontID) == coreID else {
                    // 下载的是非已选库：也给完成反馈，
                    // 不只靠行状态悄悄变化
                    if let item {
                        notice.wrappedValue =
                            "音色库「\(item.shortName)」"
                            + "下载完成，可点「选用」。"
                    }
                    return
                }
                if let item,
                   !CoreSoundFontCatalog.shared.canLoad(item) {
                    engine.setSoundFont(
                        id: CoreSoundFontLocator.builtinID)
                    let msg = "音色库「\(item.shortName)」下载后"
                        + "无法加载，已回退 TimGM6mb，"
                        + "可删除后重新下载。"
                    CoreSoundFontCatalog.shared.errorMessage = msg
                    notice.wrappedValue = msg
                    return
                }
                engine.setSoundFont(id: coreID)
                // 同 App 层口径：偏好仍存真实乐器而模式
                // 被未下载降级时，下载完成切回
                if engine.soundMode == .noteBlock,
                   UserDefaults.standard.string(
                       forKey: "playbackSoundModeV1")
                       == CoreSoundMode.soundFont.rawValue {
                    engine.setSoundMode(.soundFont)
                }
            }
        }
        .confirmationDialog(
            deleteDialogTitle,
            isPresented: Binding(
                get: { pendingDelete != nil },
                set: { if !$0 { pendingDelete = nil } }),
            titleVisibility: .visible
        ) {
            Button(pendingDelete?.paused == true
                   ? "清除进度" : "删除",
                   role: .destructive) {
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
            Text(deleteDialogMessage)
        }
    }

    private var deleteDialogTitle: String {
        guard let pending = pendingDelete else { return "" }
        return pending.paused
            ? "清除「\(pending.item.shortName)」的下载进度？"
            : "删除音色库「\(pending.item.shortName)」？"
    }

    private var deleteDialogMessage: String {
        guard let pending = pendingDelete else { return "" }
        let base = pending.paused
            ? "将丢弃已下载的部分，之后需重新下载。"
            : pending.downloaded
                ? "将删除已下载文件释放空间，之后可重新下载。"
                : "自定义音色库删除后不可恢复。"
        // 删的正是已选库时明说回退，不静默换音色
        return pending.wasSelected
            ? base + "当前正选用它，删除后回退 TimGM6mb。"
            : base
    }

    private func noticeBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            // 中性提示样式：下载完成等成功反馈
            // 与选用失败共用横幅，不一律标红
            Image(systemName: "info.circle.fill")
                .font(.footnote)
                .foregroundStyle(DesignTokens.accent)
                .accessibilityHidden(true)
            Text(message)
                .font(.caption)
                .foregroundStyle(DesignTokens.ink)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button {
                pageNotice = nil
            } label: {
                Text("知道了")
                    .font(.footnote.weight(.semibold))
                    // 命中高 ≥44（旧 vertical 13 只有约 42）
                    .expandedTouchTarget(
                        horizontal: 8, vertical: 14)
            }
            .buttonStyle(PressScaleButtonStyle())
            .fixedSize()
        }
        .padding(isLandscape ? 12 : 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DesignTokens.card,
                    in: RoundedRectangle(
                        cornerRadius:
                            DesignTokens.smallCardRadius,
                        style: .continuous))
        .overlay(RoundedRectangle(
            cornerRadius: DesignTokens.smallCardRadius,
            style: .continuous)
            .stroke(DesignTokens.glassStroke,
                    lineWidth: DesignTokens.glassStrokeWidth))
    }

    // MARK: 分组卡

    private func section<Content: View>(
        _ title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading,
               spacing: isLandscape ? 8 : 10) {
            Text(title)
                // 文本样式随 Dynamic Type 缩放，
                // 不再固定 pt；header trait 供
                // VoiceOver 按标题跳转
                .font(isLandscape
                      ? Font.subheadline.weight(.bold)
                      : Font.headline.weight(.bold))
                .foregroundStyle(DesignTokens.ink)
                .accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading,
                   spacing: isLandscape ? 8 : 10) {
                content()
            }
            .padding(isLandscape ? 14 : 16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(DesignTokens.card,
                        in: RoundedRectangle(
                            cornerRadius:
                                DesignTokens.smallCardRadius,
                            style: .continuous))
            .overlay(RoundedRectangle(
                cornerRadius: DesignTokens.smallCardRadius,
                style: .continuous)
                .stroke(DesignTokens.glassStroke,
                        lineWidth:
                            DesignTokens.glassStrokeWidth))
        }
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(DesignTokens.inkSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// 当前生效状态一行说清：选用≠已加载——
    /// 无曲目时引擎不真加载（rebuild 无 parsed
    /// 直接返回），下载未完播的是回退库，校验/
    /// 加载中也各有状态。不说清用户只看到对勾
    /// 却听不到对应音色，以为声音搭不上去。
    private var statusText: String {
        if let checkingItemID,
           let item = catalog.item(forCoreID: checkingItemID) {
            return "正在校验「\(item.shortName)」能否加载…"
        }
        let selected = catalog.item(forCoreID: selectedCoreID)
        let name = selected?.shortName ?? selectedCoreID
        if engine.soundMode == .noteBlock {
            return "当前用音符盒；已选库「\(name)」"
                + "切到真实乐器后生效。"
        }
        if let selected, selected.isDownloadable,
           !selected.isDownloaded {
            let downloading = catalog
                .downloadStates[selected.id]?
                .isDownloading == true
            return downloading
                ? "「\(name)」下载中，下载前播放回退 TimGM6mb。"
                : "「\(name)」未下载，播放回退 TimGM6mb，"
                    + "下载完成后自动生效。"
        }
        if engine.isLoadingSoundFont {
            return "正在加载「\(name)」…"
        }
        if engine.isPreparing {
            return "正在加载曲目，"
                + "「\(name)」随曲目一起准备…"
        }
        if engine.parsed == nil {
            return "已选「\(name)」；还没有打开曲目，"
                + "播放时才真正加载。"
        }
        return "当前音色：「\(name)」。"
    }

    private var modeSection: some View {
        section("音色模式") {
            GlassSegmented(
                options: CoreSoundMode.allCases.map {
                    (value: $0, title: $0.label)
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
                            engine.setSoundMode(.soundFont)
                            catalog.download(item)
                        } else {
                            engine.setSoundMode(.soundFont)
                        }
                    }))
                // 校验中切模式会被校验完成后的选用
                // 覆盖，先锁住；加载中仍可切音符盒
                // 取消加载，不锁
                .disabled(checkingItemID != nil)
                .opacity(checkingItemID != nil ? 0.45 : 1)
            HStack(alignment: .top, spacing: 6) {
                if engine.isLoadingSoundFont
                    || checkingItemID != nil {
                    ProgressView()
                        .controlSize(.small)
                        .tint(DesignTokens.accent)
                }
                caption(statusText)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(statusText)
        }
    }

    private var importButton: some View {
        let busy = engine.isLoadingSoundFont
            || checkingItemID != nil
            || catalog.isImporting
        return Button {
            importSoundFont()
        } label: {
            Label(catalog.isImporting
                    ? "导入中…" : "导入 SF2",
                  systemImage: "plus")
                .font(.footnote.weight(.bold))
                .foregroundStyle(DesignTokens.primaryInk)
                .padding(.horizontal, 14)
                // minHeight：大字号不裁切
                .frame(minHeight: 34)
                .background(DesignTokens.primaryFill,
                            in: Capsule())
                .contentShape(Capsule())
                .expandedTouchTarget(vertical: 5)
        }
        .buttonStyle(PressScaleButtonStyle())
        .disabled(busy)
        .opacity(busy ? 0.45 : 1)
        .fixedSize()
        .accessibilityHint(busy
            ? "音色库加载、校验或导入中，稍后再导入" : "")
    }

    private var librarySection: some View {
        section("SF2 音色库") {
            // 窄宽/大字号时说明与导入钮上下排，
            // 不横向挤压截断
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 10) {
                    caption("TimGM6mb 已内置；其余下载后离线可用。")
                        .frame(minWidth: 150,
                               alignment: .leading)
                    Spacer(minLength: 0)
                    importButton
                }
                VStack(alignment: .leading, spacing: 8) {
                    caption("TimGM6mb 已内置；其余下载后离线可用。")
                    importButton
                }
            }
            ForEach(catalog.items) { item in
                soundFontRow(item)
            }
            caption("只支持 .sf2，切换音色库不改变播放位置。"
                + "下载走系统后台传输，切后台/锁屏继续；"
                + "手动划掉 App 会被系统取消下载，"
                + "重开点「继续下载」可续传。")
        }
    }

    /// 选用整曲音色库统一口径：
    /// - 已选中且真实乐器模式：直接确认，不重复
    ///   校验、不误报「未选用」。
    /// - 未下载目录库：先落选中+切模式再下载，
    ///   下载前回退 TimGM6mb，下载完自动生效。
    /// - 已下载/自定义：后台校验（自定义真探针
    ///   整库实例化，同步跑卡主线程像没反应），
    ///   校验中明示并锁选用，失败不切换并明说。
    private func apply(_ item: CoreSoundFontItem) {
        if checkingItemID != nil {
            pageNotice = "正在校验音色库，稍等片刻再切换。"
            return
        }
        // 上一库还在后台加载时连点选用会叠加载、
        // 选中态与实际生效库脱节；明说并拦下
        guard !engine.isLoadingSoundFont else {
            pageNotice = "音色库加载中，稍等片刻再切换。"
            return
        }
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
        verifyAndSelect(item, failureMessage:
            "音色库「\(item.shortName)」无法加载，未选用。"
            + (item.isBundle
               ? "内置库文件缺失，请重装 App。"
               : item.isDownloadable
                   ? "文件可能损坏，可删除后重新下载。"
                   : ""))
    }

    /// 后台校验可加载性后才落选中；校验期间
    /// checkingItemID 锁选用/预设/导入/模式。
    private func verifyAndSelect(
        _ item: CoreSoundFontItem, failureMessage: String
    ) {
        guard let url = catalog.url(for: item) else {
            pageNotice = failureMessage
            return
        }
        checkingItemID = item.id
        let isCatalog = item.isCatalog
        Task { @MainActor in
            let ok = await Task.detached(
                priority: .userInitiated) {
                isCatalog
                    ? CoreSoundFontLocator
                        .isStructurallyValidSF2(url: url)
                    : CoreSoundFontLocator.canLoad(url: url)
            }.value
            checkingItemID = nil
            guard ok else {
                pageNotice = failureMessage
                return
            }
            engine.setSoundFont(id: item.id)
            engine.setSoundMode(.soundFont)
        }
    }

    private func importSoundFont() {
        guard checkingItemID == nil else {
            pageNotice = "正在校验音色库，稍等片刻再导入。"
            return
        }
        guard !catalog.isImporting else {
            pageNotice = "正在导入音色库，稍等片刻再导入。"
            return
        }
        guard !engine.isLoadingSoundFont else {
            pageNotice = "音色库加载中，稍等片刻再导入。"
            return
        }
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
                guard let url = urls.first else {
                    catalog.errorMessage =
                        "音色库导入失败：没有拿到所选文件，"
                        + "请重新选择（若文件在 iCloud，"
                        + "先下载到本地再导入）"
                    return
                }
                // 导入哈希去重+拷贝走后台，大库不卡
                // 主线程；导入后同样后台校验再选用
                Task { @MainActor in
                    guard let item = await catalog
                        .importFileAsync(at: url)
                    else { return }
                    verifyAndSelect(item, failureMessage:
                        "音色库已导入但无法加载，未选用。")
                }
            }
        }
    }

    // MARK: 音色库行

    private func pillButton(
        _ title: String, primary: Bool = false,
        disabled: Bool = false, a11yLabel: String? = nil,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(primary
                    ? DesignTokens.primaryInk
                    : DesignTokens.ink)
                .lineLimit(1)
                .padding(.horizontal, 14)
                .frame(minHeight: 34)
                .background(primary
                    ? DesignTokens.primaryFill
                    : DesignTokens.cardStrong,
                    in: Capsule())
                .contentShape(Capsule())
                // 视觉 34 高，命中扩到 44
                .expandedTouchTarget(vertical: 5)
        }
        .buttonStyle(PressScaleButtonStyle())
        .disabled(disabled)
        .opacity(disabled ? 0.45 : 1)
        .fixedSize()
        // 同名按钮带库名，VoiceOver 不靠上下文猜
        .accessibilityLabel(a11yLabel ?? title)
    }

    private func trashButton(
        _ item: CoreSoundFontItem, downloaded: Bool,
        isSelected: Bool, paused: Bool = false,
        label: String
    ) -> some View {
        // 加载/校验中的已选库不许删：删文件与
        // 后台加载竞态，选中态与生效库脱节
        let busy = isSelected
            && (engine.isLoadingSoundFont
                || checkingItemID != nil)
        return Button(role: .destructive) {
            pendingDelete = (item, downloaded,
                             isSelected, paused)
        } label: {
            Image(systemName: "trash")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(
                    DesignTokens.danger)
                .frame(width: 34, height: 34)
                .background(DesignTokens.cardStrong,
                            in: Circle())
                .contentShape(Circle())
                .expandedTouchTarget(horizontal: 5,
                                     vertical: 5)
        }
        .buttonStyle(PressScaleButtonStyle())
        .disabled(busy)
        .opacity(busy ? 0.45 : 1)
        .fixedSize()
        .accessibilityLabel(label)
    }

    /// 行主体（图标+文字）：整块可点选用，不只
    /// 靠右侧小胶囊；选中语义分生效/未生效——
    /// 音符盒模式下已选库用空心勾+明说未生效，
    /// 不与真实乐器已生效的实心勾混同。
    private func soundFontRowMain(
        _ item: CoreSoundFontItem,
        state: CoreSoundFontDownloadState?,
        needsDownload: Bool, isSelected: Bool
    ) -> some View {
        let isActive = isSelected
            && engine.soundMode == .soundFont
        let note: String? = if isSelected, needsDownload,
            engine.soundMode == .soundFont {
            "已选为全局，下载前播放回退 TimGM6mb"
        } else if isSelected,
                  engine.soundMode == .noteBlock {
            needsDownload
                ? "已选音色库未下载，切到真实乐器后下载"
                : "已选音色库，切到真实乐器后生效"
        } else { nil }
        let a11y = item.shortName + "，"
            + soundFontSubtitle(item, state: state)
            + (isActive ? "，已选中并生效"
               : isSelected ? "，已选音色库，当前未生效"
               : "，未选中")
            + (note.map { "。\($0)" } ?? "")
            + (state?.errorMessage.map { "。\($0)" } ?? "")
        return HStack(spacing: 10) {
            Image(systemName: isActive
                    ? "checkmark.circle.fill"
                    : isSelected
                        ? "checkmark.circle" : "circle")
                .font(.title3)
                .foregroundStyle(isSelected
                    ? DesignTokens.accent
                    : DesignTokens.inkTertiary)
                .contentTransition(reduceMotion
                    ? ContentTransition.identity
                    : .symbolEffect(.replace))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                // shortName：状态由副标题说，不再
                // 「（下载）」与「未下载」互相打架
                Text(item.shortName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(DesignTokens.ink)
                    .lineLimit(2)
                    // 长自定义名中截断保首尾可辨
                    .truncationMode(.middle)
                Text(soundFontSubtitle(item, state: state))
                    .font(.caption)
                    .foregroundStyle(DesignTokens.inkSecondary)
                    .lineLimit(2)
                if let note {
                    Text(note)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(DesignTokens.ink)
                        .lineLimit(2)
                }
                if let message = state?.errorMessage {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(
                            DesignTokens.danger)
                        .fixedSize(horizontal: false,
                                   vertical: true)
                }
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { apply(item) }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(a11y)
        .accessibilityAddTraits(
            isActive
                ? [.isButton, .isSelected]
                    as AccessibilityTraits
                : .isButton)
        .accessibilityAction { apply(item) }
    }

    @ViewBuilder
    private func soundFontRowActions(
        _ item: CoreSoundFontItem,
        state: CoreSoundFontDownloadState?,
        needsDownload: Bool, isSelected: Bool
    ) -> some View {
        if checkingItemID == item.id {
            ProgressView()
                .controlSize(.small)
                .tint(DesignTokens.accent)
                .accessibilityLabel(
                    "正在校验「\(item.shortName)」")
        } else if needsDownload {
            if state?.isDownloading == true {
                // 校验阶段（进度满）取消会留下
                // 「已暂停 100%」假状态，锁住等校验完
                pillButton("取消",
                           disabled:
                               (state?.progress ?? 0) >= 1,
                           a11yLabel:
                               "取消下载「\(item.shortName)」") {
                    catalog.cancelDownload(item)
                }
            } else {
                let title = downloadButtonTitle(
                    item: item, state: state)
                pillButton(
                    title, primary: true,
                    // 未选库下载即选用，加载/校验中
                    // 同选用口径锁住；已选库补下载放行
                    disabled: !isSelected
                        && (engine.isLoadingSoundFont
                            || checkingItemID != nil),
                    a11yLabel: "\(title)「\(item.shortName)」") {
                    if isSelected {
                        catalog.download(item)
                    } else {
                        apply(item)
                    }
                }
                // 有续传数据就给清除入口（重启后
                // progress=0 旧版无从清除）
                if (state?.progress ?? 0) > 0
                    || catalog.hasResumeData(for: item) {
                    trashButton(
                        item, downloaded: true,
                        isSelected: isSelected, paused: true,
                        label: "清除「\(item.shortName)」"
                            + "下载进度")
                }
            }
        } else {
            if !isSelected
                || engine.soundMode != .soundFont {
                pillButton("选用", primary: true,
                           disabled:
                               engine.isLoadingSoundFont
                               || checkingItemID != nil,
                           a11yLabel:
                               "选用「\(item.shortName)」") {
                    apply(item)
                }
            }
            if item.isDownloaded {
                trashButton(
                    item, downloaded: true,
                    isSelected: isSelected,
                    label: "删除下载的「\(item.shortName)」")
            } else if !item.isCatalog {
                trashButton(
                    item, downloaded: false,
                    isSelected: isSelected,
                    label: "删除「\(item.shortName)」")
            }
        }
    }

    private func soundFontRow(_ item: CoreSoundFontItem)
        -> some View {
        let state = catalog.downloadStates[item.id]
        let needsDownload = item.isDownloadable && !item.isDownloaded
        let isSelected = selectedCoreID == item.id
        let isActive = isSelected
            && engine.soundMode == .soundFont
        return VStack(alignment: .leading, spacing: 8) {
            // 窄宽/横屏列内双按钮挤压文字时按钮
            // 下排右对齐，文字保底 132 不被压成
            // 一字一行/副标题截没
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    soundFontRowMain(
                        item, state: state,
                        needsDownload: needsDownload,
                        isSelected: isSelected)
                        .frame(minWidth: 132,
                               alignment: .leading)
                    Spacer(minLength: 4)
                    soundFontRowActions(
                        item, state: state,
                        needsDownload: needsDownload,
                        isSelected: isSelected)
                }
                VStack(alignment: .leading, spacing: 8) {
                    soundFontRowMain(
                        item, state: state,
                        needsDownload: needsDownload,
                        isSelected: isSelected)
                    HStack(spacing: 10) {
                        Spacer(minLength: 0)
                        soundFontRowActions(
                            item, state: state,
                            needsDownload: needsDownload,
                            isSelected: isSelected)
                    }
                }
            }
            // 下载进度全宽第二行：旧版进度条+百分比
            // +取消钮与文字同行，竖屏文字只剩约
            // 85pt 被挤压截断
            if needsDownload,
               state?.isDownloading == true {
                let progress = state?.progress ?? 0
                HStack(spacing: 8) {
                    ProgressView(value: progress)
                        .tint(DesignTokens.accent)
                    Text("\(Int(progress * 100))%")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(
                            DesignTokens.inkSecondary)
                        .fixedSize()
                    Text(progress >= 1
                         ? "校验中…" : "后台下载中")
                        .font(.caption2)
                        .foregroundStyle(
                            DesignTokens.inkSecondary)
                        .fixedSize()
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel(
                    "正在下载「\(item.shortName)」")
                .accessibilityValue(progress >= 1
                    ? "校验中"
                    : "\(Int(progress * 100))%")
            }
        }
        .padding(isLandscape ? 10 : 12)
        .background(isActive
            ? DesignTokens.accent.opacity(0.14)
            : isSelected
                ? DesignTokens.accent.opacity(0.07)
                : DesignTokens.cardStrong.opacity(0.55),
            in: RoundedRectangle(cornerRadius: 18,
                                 style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18,
                                  style: .continuous)
            .stroke(isActive
                ? DesignTokens.accent.opacity(0.55)
                : DesignTokens.glassStroke,
                lineWidth: DesignTokens.glassStrokeWidth))
        // 行增删统一渐变模糊过渡，不直角滑切
        .transition(.gradientBlurPop)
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
                return (state?.progress ?? 0) >= 1
                    ? "校验中 · \(item.sizeText)"
                    : "下载中 · \(item.sizeText)"
            }
            if state?.errorMessage != nil {
                return "下载失败 · \(item.sizeText)"
            }
            // 有续传才叫已暂停/可继续；无续传的
            // 残留进度是已取消，点下载从头来
            if catalog.hasResumeData(for: item) {
                return (state?.progress ?? 0) > 0
                    ? "已暂停 \(Int((state?.progress ?? 0) * 100))%"
                        + " · \(item.sizeText)"
                    : "已暂停 · \(item.sizeText)"
            }
            if (state?.progress ?? 0) > 0 {
                return "已取消 · \(item.sizeText)"
            }
            return "未下载 · \(item.sizeText)"
        }
        return "自定义 · \(item.sizeText)"
    }

    private func downloadButtonTitle(
        item: CoreSoundFontItem, state: CoreSoundFontDownloadState?
    ) -> String {
        if state?.errorMessage != nil { return "重试" }
        if catalog.hasResumeData(for: item) {
            return "继续下载"
        }
        if (state?.progress ?? 0) > 0 { return "重新下载" }
        return "下载"
    }

    // MARK: 一键预设

    private var presetSection: some View {
        section("一键预设") {
            LazyVGrid(columns: [GridItem(
                .adaptive(minimum: isLandscape ? 96 : 104),
                                         spacing: 8)],
                      alignment: .leading, spacing: 8) {
                presetCapsule(id: nil, label: "音符盒")
                ForEach(catalog.catalogItems) { item in
                    presetCapsule(
                        id: item.id,
                        label: item.isDownloadable
                            && !item.isDownloaded
                            ? "\(item.shortName) ↓"
                            : item.shortName)
                }
                ForEach(catalog.importedItems) { item in
                    presetCapsule(id: item.id,
                                  label: item.shortName)
                }
            }
        }
    }

    private func presetCapsule(id: String?, label: String)
        -> some View {
        let selected = id == nil
            ? engine.soundMode == .noteBlock
            : engine.soundMode == .soundFont
                && selectedCoreID == id
        let item = id.flatMap { catalog.item(forCoreID: $0) }
        let needsDownload = item.map {
            $0.isDownloadable && !$0.isDownloaded
        } ?? false
        // 加载/校验中与选用同口径锁定（音符盒
        // 胶囊是取消加载的退路，不锁）
        let busy = id != nil
            && (engine.isLoadingSoundFont
                || checkingItemID != nil)
        return Button {
            if let item {
                apply(item)
            } else {
                engine.setSoundMode(.noteBlock)
            }
        } label: {
            Text(label)
                .font(.footnote.weight(
                    selected ? .bold : .medium))
                .foregroundStyle(selected
                    ? DesignTokens.primaryInk
                    : DesignTokens.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .frame(maxWidth: .infinity)
                .frame(minHeight: 36)
                .padding(.horizontal, 8)
                .background(selected
                    ? DesignTokens.primaryFill
                    : DesignTokens.cardStrong,
                    in: Capsule())
                .overlay(Capsule().stroke(
                    DesignTokens.glassStroke,
                    lineWidth: DesignTokens.glassStrokeWidth))
                .contentShape(Capsule())
                // 视觉 36 高，命中扩到 44
                //（网格行距 8，上下各扩 4 不重叠）
                .expandedTouchTarget(vertical: 4)
        }
        .buttonStyle(PressScaleButtonStyle())
        .disabled(busy)
        .opacity(busy ? 0.45 : 1)
        .accessibilityAddTraits(selected ? .isSelected : [])
        // ↓ 只靠视觉符号，朗读补全未下载语义
        .accessibilityLabel(item.map {
            $0.shortName
                + (needsDownload ? "，未下载" : "")
        } ?? label)
        .accessibilityHint(selected
            ? "当前已选用"
            : needsDownload
                ? "点按下载并选用"
                : "点按选用")
    }

    // MARK: 通道音色

    private var channelSection: some View {
        section("通道音色") {
            if engine.isPreparing {
                // 解析中 parsed 为空，别误报没开曲目
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.small)
                        .tint(DesignTokens.accent)
                    caption("正在加载曲目…")
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("正在加载曲目")
            } else if let parsed = engine.parsed {
                caption("全部通道用「\(coreGlobalTimbreLabel(engine))」。")
                if parsed.channels.isEmpty {
                    caption("这首曲目没有可显示的通道音色。")
                } else if isLandscape {
                    // 横屏右栏内通道双列，少纵向滚动
                    LazyVGrid(columns: [
                        GridItem(.flexible(), spacing: 12,
                                 alignment: .leading),
                        GridItem(.flexible(), spacing: 12,
                                 alignment: .leading),
                    ], spacing: 4) {
                        ForEach(parsed.channels) { info in
                            channelRow(info)
                        }
                    }
                } else {
                    ForEach(parsed.channels) { info in
                        channelRow(info)
                    }
                }
            } else {
                caption("还没有打开曲目：先在曲库播放一首，再回来查看各通道音色。")
            }
        }
    }

    private func channelRow(
        _ info: CoreChannelInfo) -> some View {
        // 音符盒模式实际发声是映射音色，只显 GM
        // 乐器名会误以为在用真实乐器；显映射关系
        let instrument = engine.soundMode == .noteBlock
            ? coreNBMappingLabel(info)
            : coreInstrumentName(info)
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text("通道 \(info.channel + 1)")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(DesignTokens.ink)
                Text(instrument)
                    .font(.caption)
                    .foregroundStyle(
                        DesignTokens.inkSecondary)
                    .lineLimit(2)
                    .truncationMode(.middle)
            }
            .frame(minWidth: 76, alignment: .leading)
            Spacer(minLength: 2)
        }
        // 行不再自带卡底：已在分组卡内，
        // 靠文字层级区分，不套容器
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(
            "通道 \(info.channel + 1)，\(instrument)")
    }
}
