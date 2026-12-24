import AVFoundation
import Foundation
import MediaPlayer

// MARK: - Core 播放引擎（全重写路1）
// 双音色：音符盒（CoreNoteBlockSynth 事件调度）/ SF2
// （AVMIDIPlayer + renderSMF 烘焙变换与 chase）。
// seek 补触发长音 + 控制器 chase；变速/移调/AB/循环/
// 睡眠定时；后台锁屏远程命令；中断与媒体服务重置恢复。

enum CoreSoundMode: String, CaseIterable, Identifiable {
    case noteBlock, soundFont
    var id: String { rawValue }
    var label: String {
        self == .noteBlock ? "音符盒" : "真实乐器"
    }
}

enum CoreLoopMode: String, CaseIterable, Identifiable {
    case list, one, shuffle, off
    var id: String { rawValue }
    var label: String {
        switch self {
        case .list: return "列表循环"
        case .one: return "单曲循环"
        case .shuffle: return "随机播放"
        case .off: return "播完停止"
        }
    }
}

/// SF2 加载状态（明示，UI 直接观察）：旧版只有
/// isLoadingSoundFont 布尔，文件缺失静默回退、加载
/// 失败/卡死与「已生效」无从区分，表现为声音搭不
/// 上去还查不到原因。
enum CoreSoundFontStatus: Equatable {
    case idle
    case loading(requestedID: String)
    case ready(effectiveID: String)
    /// 选中库不可用、实际播 effectiveID（选中态保留，
    /// 下载/文件恢复后 setSoundFont 同 id 即重试生效）
    case fallback(requestedID: String, effectiveID: String,
                  reason: String)
    case failed(requestedID: String, reason: String)
}

/// SF2 文件定位（兼容旧目录与 selectedSoundFont 键）。
enum CoreSoundFontLocator {
    static let builtinID = "timgm6mb"

    static var directories: [URL] {
        let docs = FileManager.default.urls(
            for: .documentDirectory, in: .userDomainMask)[0]
        return [
            docs.appendingPathComponent("SoundFonts",
                                        isDirectory: true),
            docs.appendingPathComponent("SoundFontsDownloaded",
                                        isDirectory: true),
        ]
    }

    static func builtinURL() -> URL? {
        Bundle.main.url(forResource: "TimGM6mb", withExtension: "sf2")
    }

    /// id 为文件名（去扩展名）或 builtinID；找不到退内置库。
    static func url(forID id: String) -> URL? {
        resolvedURL(forID: id).url
    }

    /// 定位结果区分「真选中」与「文件缺失回退内置」：
    /// 旧版 url() 静默回退，选中库文件被删/未下载时
    /// 实际播 TimGM6mb 而 UI 仍显选中该库，无任何
    /// 状态可查。isFallback=true 时调用方必须明示。
    /// 内置库本身缺失时 url=nil（不传 nil 给
    /// AVMIDIPlayer 冒充默认音色静默出声）。
    static func resolvedURL(forID id: String)
        -> (url: URL?, isFallback: Bool) {
        if id == builtinID { return (builtinURL(), false) }
        for dir in directories {
            let candidate = dir.appendingPathComponent("\(id).sf2")
            if FileManager.default.fileExists(atPath: candidate.path) {
                return (candidate, false)
            }
        }
        return (builtinURL(), true)
    }

    static func availableIDs() -> [String] {
        var ids = [builtinID]
        for dir in directories {
            let files = (try? FileManager.default
                .contentsOfDirectory(at: dir,
                                     includingPropertiesForKeys: nil))
                ?? []
            for file in files
            where file.pathExtension.lowercased() == "sf2" {
                let id = file.deletingPathExtension().lastPathComponent
                if !ids.contains(id) { ids.append(id) }
            }
        }
        return ids
    }

    /// SF2 结构校验：RIFF/sfbk 头 + 顶层 LIST 含
    /// sdta/pdta。目录库下载时已验大小+SHA-256，
    /// 选用时只做结构校验，不再同步实例化
    /// AVMIDIPlayer 整库加载（32/79MB 主线程卡顿，
    /// 且播放中二次加载可能瞬时失败误报「未选用」，
    /// 与已选中的对勾矛盾）。真加载失败由播放
    /// prepare 回退内置库并明说、回退选中。
    static func isStructurallyValidSF2(url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url)
        else { return false }
        defer { try? handle.close() }
        func read(_ count: Int) -> Data? {
            let data = handle.readData(ofLength: count)
            return data.count == count ? data : nil
        }
        func tag(_ data: Data, _ range: Range<Int>) -> String {
            String(bytes: data[range], encoding: .ascii) ?? ""
        }
        guard let head = read(12),
              tag(head, 0..<4) == "RIFF",
              tag(head, 8..<12) == "sfbk" else { return false }
        let riffSize = head[4..<8].enumerated().reduce(UInt64(0)) {
            $0 | UInt64($1.element) << (8 * $1.offset)
        }
        let fileSize = (try? url.resourceValues(
            forKeys: [.fileSizeKey]).fileSize).map(UInt64.init) ?? 0
        guard fileSize >= 12, riffSize + 8 <= fileSize
        else { return false }
        var seen = Set<String>()
        var offset: UInt64 = 12
        while offset + 12 <= riffSize + 8 {
            guard let chunk = read(12) else { return false }
            let chunkSize = chunk[4..<8].enumerated()
                .reduce(UInt64(0)) {
                    $0 | UInt64($1.element) << (8 * $1.offset)
                }
            if tag(chunk, 0..<4) == "LIST" {
                seen.insert(tag(chunk, 8..<12))
            }
            // chunk 数据含已读的 LIST 类型 4 字节，
            // 奇数长度补 1 字节对齐。
            let advance = chunkSize + (chunkSize % 2)
            offset += 8 + advance
            guard offset <= riffSize + 8 else { return false }
            try? handle.seek(toOffset: offset)
        }
        return seen.contains("sdta") && seen.contains("pdta")
    }

    /// 自定义库可加载校验（真实例化探针），结果按
    /// 路径+大小+修改时间缓存，重复点选不再整库重载。
    private static var canLoadCache: [String: Bool] = [:]
    private static let canLoadLock = NSLock()

    static func canLoad(url: URL) -> Bool {
        guard isStructurallyValidSF2(url: url) else { return false }
        let values = try? url.resourceValues(
            forKeys: [.fileSizeKey, .contentModificationDateKey])
        let modified = values?.contentModificationDate?
            .timeIntervalSince1970 ?? -1
        let key = "\(url.path)|\(values?.fileSize ?? -1)|\(modified)"
        canLoadLock.lock()
        let cached = canLoadCache[key]
        canLoadLock.unlock()
        if let cached { return cached }
        let probe = Data([0x4D, 0x54, 0x68, 0x64, 0, 0, 0, 6,
                          0, 0, 0, 1, 0x01, 0xE0,
                          0x4D, 0x54, 0x72, 0x6B, 0, 0, 0, 4,
                          0, 0xFF, 0x2F, 0])
        let ok = (try? AVMIDIPlayer(data: probe, soundBankURL: url))
            != nil
        canLoadLock.lock()
        canLoadCache[key] = ok
        canLoadLock.unlock()
        return ok
    }
}

/// 独立播放时钟：position 高频发布只失效观察时钟的
/// 叶子视图（进度/播放头/电平/LCD/歌词/Dock 环），
/// 不再经 CorePlayer 的 @Published 触发全 App 观察者
/// （曲库/根容器/工坊…）15fps 全树重绘发热。
@MainActor
final class PlaybackClock: ObservableObject {
    /// 当前位置：高频发布，只失效观察时钟的叶子视图。
    @Published private(set) var position: Double = 0
    func set(_ value: Double) {
        if position != value { position = value }
    }
}

/// SF2 后台准备代际闸门（跨线程读，主线程写）。
private final class SoundPrepGate: @unchecked Sendable {
    private let lock = NSLock()
    private var generation = 0
    func update(_ value: Int) {
        lock.lock()
        generation = value
        lock.unlock()
    }
    func isCurrent(_ value: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return generation == value
    }
}

@MainActor
final class CorePlayer: ObservableObject {
    /// 高频进度时钟（叶子视图单独观察，见 PlaybackClock）
    let playbackClock = PlaybackClock()
    // MARK: UI 状态
    @Published private(set) var currentTrack: CoreTrack?
    @Published private(set) var parsed: CoreParsedMIDI? {
        didSet { refreshEffectiveMuted() }
    }
    @Published private(set) var isPlaying = false
    @Published private(set) var isPreparing = false
    /// 当前位置：转发时钟存储（非 @Published，
    /// tick 更新不失效 CorePlayer 观察者）。
    private(set) var position: Double {
        get { playbackClock.position }
        set { playbackClock.set(newValue) }
    }
    @Published private(set) var duration: Double = 0
    @Published var errorMessage: String?
    @Published private(set) var queue: [CoreTrack] = []
    @Published private(set) var queueIndex: Int = -1

    @Published private(set) var rate: Float = 1 {
        didSet { applyRate() }
    }
    @Published var loopMode: CoreLoopMode = .list
    @Published private(set) var soundMode: CoreSoundMode = .noteBlock
    @Published private(set) var soundFontID: String =
        UserDefaults.standard.string(forKey: "selectedSoundFont")
        ?? CoreSoundFontLocator.builtinID
    @Published private(set) var transpose: Int = 0
    @Published private(set) var masterVolume: Float = 1
    @Published private(set) var mutedChannels: Set<Int> = [] {
        didSet { refreshEffectiveMuted() }
    }
    @Published private(set) var soloChannels: Set<Int> = [] {
        didSet { refreshEffectiveMuted() }
    }
    @Published private(set) var channelVolumes: [Int: Float] = [:]
    @Published private(set) var channelPans: [Int: Float] = [:]
    @Published private(set) var channelPrograms: [Int: Int] = [:]
    @Published private(set) var abA: Double?
    @Published private(set) var abB: Double?
    @Published private(set) var sleepRemaining: Double?
    @Published var practiceSpeedUp = false

    static let speeds: [Float] = [0.5, 0.75, 1, 1.25, 1.5]

    /// 曲目开始播放回调（UI 记最近/断点用）。
    var onTrackStarted: ((CoreTrack) -> Void)?
    /// 进度节流回调（断点保存用，约每 5 秒）。
    var onPositionTick: ((CoreTrack, Double) -> Void)?

    // MARK: 内部
    private let synth = CoreNoteBlockSynth()
    private var midiPlayer: AVMIDIPlayer?
    private var generation = 0
    private var timer: Timer?
    private var anchorDate: Date?
    private var anchorPosition: Double = 0
    private var eventIndex = 0
    private var scheduledUntil: Double = 0
    // 实时演奏状态定长数组（40Hz 调度热路径免字典
    // 哈希/可选链）：CC 平铺 [channel*128+cc]，-1=未设
    private var pedalDown = [Bool](repeating: false, count: 16)
    /// 踏板扣留计数 channel -> pitch -> 次数：同音高
    /// 叠音各有自己的 noteOff，Set 只能记一个，
    /// 踏板抬起时其余叠音永不释放（声部泄漏）。
    private var pedalHeld: [[Int: Int]] =
        Array(repeating: [:], count: 16)
    /// 每通道最新弯音值（调度批内合并下发 synth，
    /// 免弯音密集事件逐个加锁+exp2f）
    private var liveBend = [Int](repeating: 8192, count: 16)
    private var liveCC = [Int](repeating: -1, count: 16 * 128)
    private var livePrograms = [Int](repeating: -1, count: 16)
    private var bendRanges = [Double](repeating: 2, count: 16)
    private var rpnMSB = [Int](repeating: -1, count: 16)
    private var rpnLSB = [Int](repeating: -1, count: 16)
    private var lastTickCallback: Double = 0
    /// position 发布节流：调度仍 40Hz 保发声时机，
    /// 但 @Published 只 ~15fps 发——全 App 观察者
    /// （曲库/根容器/工坊…）不再被 40fps 全树重绘
    /// 烧电发热；播放头/进度环 15fps 肉眼仍顺。
    private var lastPositionPublish = Date.distantPast
    private var sleepDeadline: Date?
    private var wasPlayingBeforeInterruption = false
    private var remoteCommandsInstalled = false
    /// 锁屏封面缓存（按 track.id）：updateNowPlaying
    /// 高频调用（seek/暂停/变速）只复用已备好 artwork，
    /// 不每回重提取签名/重渲染；切曲才异步刷新，
    /// 刷新完成且仍是当前曲再补发 Now Playing。
    private var nowPlayingArtwork: MPMediaItemArtwork?
    private var nowPlayingArtworkTrackID: String?
    private var nowPlayingArtworkFetchID: String?

    /// 播放意图（含 pending）：正在播、SF2 后台加载中
    /// 已登记起播、曲目解析中已登记 autoplay，三者
    /// 任一为真都算「用户要播」。上下首/seek/参数重建
    /// 一律按意图续播——旧版只看 isPlaying，SF2 加载中
    /// （isPlaying=false）点上下首/上一首回曲首/改参数
    /// 全误变暂停。暂停意图同理：意图为假时切歌保持
    /// 暂停，锁屏与 App 内同一口径。
    var wantsPlayback: Bool {
        isPlaying || pendingPlayAfterPrep
            || (isPreparing && pendingAutoplay)
    }
    /// 加载中用户意图：play/pause/seek 在解析完成前先记下，
    /// 解析成功按最新意图起播/落点，不吞操作。
    private var pendingAutoplay = false
    private var pendingStartPosition: Double = 0
    /// onTrackStarted 每 load 只发一次（seek/重建/续播不重发，
    /// 免最近播放被反复顶到最前）。
    private var trackStartedNotified = false
    /// SF2 连续参数（音量/声像滑杆）合并重建，免每 tick
    /// 重建 AVMIDIPlayer 造成卡顿与断续。
    private var pendingRebuildWork: DispatchWorkItem?
    /// SF2 异步准备代际：renderSMF+整库加载在后台，
    /// 完成时与当前代际比对，过期结果（已切歌/seek/
    /// 暂停/换参数）直接丢弃不接管。
    private var soundPrepGeneration = 0
    /// 异步准备完成后是否自动起播（beginPlayback 意图；
    /// 暂停/seek/停播清掉，准备只落备好状态）。
    private var pendingPlayAfterPrep = false
    /// SF2 后台加载中（UI 可显准备态，不假装在播）。
    @Published private(set) var isLoadingSoundFont = false
    /// 已备好 SF2 播放器的参数指纹：beginPlayback
    /// 指纹一致直接起播，不重复后台加载。
    private var preparedSoundKey: String?
    /// 已备好播放器数据的起始位置（renderSMF 切点）：
    /// 暂停续播/seek 前跳只需设 currentPosition，
    /// 旧版暂停即销毁播放器，每次续播整库重载无声等。
    private var preparedStartPosition: Double?
    /// SF2 加载状态与实际生效库（明示，见枚举注释）
    @Published private(set) var soundFontStatus:
        CoreSoundFontStatus = .idle
    @Published private(set) var effectiveSoundFontID: String?
    /// 缺失回退只弹一次错误（seek/重建反复触发不刷屏），
    /// 状态本身常驻 soundFontStatus 可查
    private var lastFallbackNotifiedID: String?
    /// 加载看门狗：AVMIDIPlayer 整库加载卡死时旧版
    /// isLoadingSoundFont 永真、播放键被吞、选用被
    /// 禁用，无任何出口。20s 超时作废并切音符盒明说。
    private var soundPrepWatchdog: DispatchWorkItem?
    /// 在途准备指纹/切点：同参数重复触发（加载中点
    /// 播放、滑杆连发重建）只登记意图不重复整库加载
    private var inFlightSoundKey: String?
    private var inFlightStartPosition: Double?
    /// 后台准备串行队列+代际闸门：旧版 global 并发，
    /// 连点 seek/滑杆叠多个整库加载抢内存 CPU，最新
    /// 一次反而最慢。串行且过期任务开工前自弃。
    private static let soundPrepQueue = DispatchQueue(
        label: "core.soundfont-prep", qos: .userInitiated)
    private let soundPrepGate = SoundPrepGate()

    init() {
        installObservers()
        installRemoteCommands()
    }

    // MARK: 加载 / 队列

    func setQueue(_ tracks: [CoreTrack], startAt index: Int = 0,
                  autoplay: Bool = true) {
        queue = tracks
        guard tracks.indices.contains(index) else {
            // 下标无效（含空队列）：清当前曲，队列保留，
            // 不留「队列已换、旧曲还在播」的假状态。
            stopAndClear()
            queue = tracks
            return
        }
        loadInternal(track: tracks[index], autoplay: autoplay,
                     startAt: 0, queueIndexOverride: index)
    }

    func load(track: CoreTrack, autoplay: Bool,
              startAt startPosition: Double = 0) {
        loadInternal(track: track, autoplay: autoplay,
                     startAt: startPosition, queueIndexOverride: nil)
    }

    private func loadInternal(track: CoreTrack, autoplay: Bool,
                              startAt startPosition: Double,
                              queueIndexOverride: Int?) {
        // 切歌前把旧曲最终位置落断点（手动切歌不丢最后
        // 几秒）；旧文件已不存在（重命名迁移）不写旧 id。
        if let previous = currentTrack, previous.id != track.id,
           trackStartedNotified,
           FileManager.default.fileExists(atPath: previous.url.path) {
            onPositionTick?(previous, currentPositionNow())
        }
        // 同曲从头重载：断点随之清除。
        if let previous = currentTrack, previous.id == track.id,
           startPosition == 0 {
            onPositionTick?(track, 0)
        }
        // 重命名后重载当前曲：队列里旧 id 条目就地换新，
        // 上下首不指向已移动的旧文件。判据：新曲不在队列、
        // 旧曲在队列且旧文件已不存在（区别于独立点播）。
        var override = queueIndexOverride
        if override == nil,
           !queue.contains(where: { $0.id == track.id }),
           let previous = currentTrack, previous.id != track.id,
           let slot = queue.firstIndex(where: {
               $0.id == previous.id
           }),
           !FileManager.default.fileExists(
               atPath: previous.url.path) {
            queue[slot] = track
            override = slot
        }
        // SF2 加载/解析中已登记的起播意图不因切歌丢失：
        // App 内上下首传 autoplay=isPlaying，加载中
        // isPlaying=false 会把意图误传成暂停，此处按
        // pending 意图兜底（真暂停时 pending 皆假，
        // 切歌仍保持暂停，不误播）。
        let effectiveAutoplay = autoplay
            || pendingPlayAfterPrep
            || (isPreparing && pendingAutoplay)
        generation += 1
        let current = generation
        cancelPendingRebuild()
        stopSound()
        currentTrack = track
        // 重复曲目队列靠 override 对齐具体槽位，
        // firstIndex 会把第二处出现误对到第一处。
        queueIndex = override
            ?? queue.firstIndex { $0.id == track.id } ?? -1
        // 旧 parsed 必须清：不清则加载中 play/seek 会拿
        // 旧曲数据冒充新曲起播（标题新、声音旧）。
        parsed = nil
        isPreparing = true
        isPlaying = false
        pendingAutoplay = effectiveAutoplay
        pendingStartPosition = max(0, startPosition)
        duration = track.duration
        position = duration > 0
            ? min(pendingStartPosition, duration)
            : pendingStartPosition
        anchorPosition = position
        lastTickCallback = position
        errorMessage = nil
        abA = nil
        abB = nil
        trackStartedNotified = false
        // 每曲用户通道态在 load 时重置：解析完成才重置会
        // 抹掉加载中用户的静音/移调等调整。
        mutedChannels = []
        soloChannels = []
        channelVolumes = [:]
        channelPans = [:]
        transpose = 0
        channelPrograms = [:]
        updateNowPlaying()
        Task.detached(priority: .userInitiated) { [weak self] in
            let result = Result { try CoreLibrary.parse(track: track) }
            await MainActor.run {
                guard let self, current == self.generation else { return }
                self.isPreparing = false
                switch result {
                case .success(let parsed):
                    self.parsed = parsed
                    self.duration = parsed.duration
                    self.resetChannelState(from: parsed)
                    self.anchorPosition = min(
                        max(0, self.pendingStartPosition),
                        parsed.duration)
                    self.position = self.anchorPosition
                    self.lastTickCallback = self.anchorPosition
                    self.cancelPendingRebuild()
                    if parsed.duration <= 0 {
                        // 零时长曲：不起播不假装在播，
                        // 明说原因（自动跳下一首会全队列
                        // 零时长时无限循环，故停在此处）。
                        self.pendingAutoplay = false
                        self.errorMessage = "曲目时长为零，无法播放"
                    } else if self.pendingAutoplay {
                        self.beginPlayback()
                    } else {
                        self.prepareSound(at: self.anchorPosition)
                    }
                    self.updateNowPlaying()
                case .failure(let error):
                    self.errorMessage = error.localizedDescription
                    self.parsed = nil
                    self.isPlaying = false
                    self.updateNowPlaying()
                }
            }
        }
    }

    /// 删曲清队列：队列移除该曲；正是当前曲则停播清当前，
    /// 其余队列保留且下标按当前曲重对齐，上下首不播已删曲。
    func removeFromQueue(trackID: String) {
        let wasCurrent = currentTrack?.id == trackID
        queue.removeAll { $0.id == trackID }
        if wasCurrent {
            let remaining = queue
            stopAndClear()
            queue = remaining
        } else if let currentTrack {
            queueIndex = queue.firstIndex {
                $0.id == currentTrack.id
            } ?? -1
        }
    }

    func stopAndClear() {
        generation += 1
        cancelPendingRebuild()
        stopSound()
        queue = []
        currentTrack = nil
        parsed = nil
        isPlaying = false
        // 加载中删当前曲：代际已失效，解析回调不会再清
        // isPreparing，这里必须清，免永久「准备中」假状态。
        isPreparing = false
        pendingAutoplay = false
        pendingStartPosition = 0
        errorMessage = nil
        position = 0
        anchorPosition = 0
        lastTickCallback = 0
        duration = 0
        queueIndex = -1
        abA = nil
        abB = nil
        trackStartedNotified = false
        mutedChannels = []
        soloChannels = []
        channelVolumes = [:]
        channelPans = [:]
        transpose = 0
        channelPrograms = [:]
        // 睡眠定时随停播清除，免下一首被旧定时误停。
        sleepDeadline = nil
        sleepRemaining = nil
        nowPlayingArtwork = nil
        nowPlayingArtworkTrackID = nil
        nowPlayingArtworkFetchID = nil
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        try? AVAudioSession.sharedInstance().setActive(
            false, options: .notifyOthersOnDeactivation)
    }

    private func resetChannelState(from parsed: CoreParsedMIDI) {
        // 用户通道态已在 load 时重置（见 loadInternal），
        // 这里只填解析出的初始音色，免抹加载中调整。
        channelPrograms = Dictionary(uniqueKeysWithValues:
            parsed.channels.map { ($0.channel, $0.program) })
    }

    // MARK: 播放控制

    func play() {
        // SF2 后台加载中且已登记起播意图：不重复触发
        if pendingPlayAfterPrep { return }
        if isPreparing {
            pendingAutoplay = true
            return
        }
        guard let track = currentTrack else { return }
        guard parsed != nil else {
            // 解析失败的当前曲：点播放即重试加载，
            // 不留「点当前曲永远没反应」的死状态。
            load(track: track, autoplay: true, startAt: position)
            return
        }
        // 已在播再 play（锁屏/远程重复命令）：不重触发
        // 长音、不把位置打回锚点。
        guard !isPlaying else { return }
        guard duration > 0 else {
            errorMessage = "曲目时长为零，无法播放"
            return
        }
        if position >= duration - 0.05 {
            seek(to: 0)
        }
        beginPlayback()
    }

    func pause() {
        if isPreparing {
            pendingAutoplay = false
            return
        }
        guard isPlaying else {
            // SF2 初次加载中（尚无声）取消起播意图：
            // 准备落定为备好暂停态，之后点播放直接起播。
            pendingPlayAfterPrep = false
            return
        }
        position = currentPositionNow()
        // SF2 以播放器实际位置为准：黑 MIDI 下
        // AUSampler 可能落后墙钟锚点，按墙钟暂停
        // 续播会跳过落后段（听感快进丢音）
        if soundMode == .soundFont, let player = midiPlayer,
           player.isPlaying, let preparedStart =
               preparedStartPosition {
            position = min(duration, max(0,
                preparedStart + player.currentPosition))
        }
        anchorPosition = position
        isPlaying = false
        if soundMode == .soundFont, let player = midiPlayer {
            // SF2 暂停保留已备好播放器（旧版 stopSound
            // 销毁，续播整库重载数秒无声=声音搭不上
            // 去主因之一）。双缓冲重建中暂停：作废在途
            // 准备、停旧播放器，其备好态仍可续播。
            if isLoadingSoundFont {
                soundPrepGeneration += 1
                soundPrepGate.update(soundPrepGeneration)
                cancelSoundPrepWatchdog()
                isLoadingSoundFont = false
                inFlightSoundKey = nil
                inFlightStartPosition = nil
                pendingPlayAfterPrep = false
                restoreSoundFontStatusAfterCancel()
            }
            player.stop()
            timer?.invalidate()
            timer = nil
            synth.stopAll()
            anchorDate = nil
        } else {
            stopSound(keepPosition: true)
        }
        // 暂停即落断点（近尾/开头由曲库侧清除），
        // 不等 5 秒节流、杀进程不丢。
        if let track = currentTrack {
            onPositionTick?(track, position)
        }
        if let deadline = sleepDeadline {
            sleepRemaining = max(0, deadline.timeIntervalSinceNow)
        }
        updateNowPlaying()
    }

    func togglePlay() {
        if isPreparing {
            pendingAutoplay.toggle()
        } else if isPlaying {
            // 双缓冲重建中旧播放器仍在响，暂停必须真停
            pause()
        } else if pendingPlayAfterPrep {
            pendingPlayAfterPrep = false
        } else {
            play()
        }
    }

    func stopPlayback() {
        pause()
        seek(to: 0)
    }

    func seek(to time: Double) {
        if isPreparing {
            // 加载中 seek 先记落点，解析完成按此起播。
            pendingStartPosition = max(0, time)
            position = duration > 0
                ? min(pendingStartPosition, duration)
                : pendingStartPosition
            anchorPosition = position
            updateNowPlaying()
            return
        }
        guard let parsed else { return }
        let target = min(max(0, time), parsed.duration)
        // 意图含 SF2 加载中 pending：加载中 seek（含
        // 上一首 >3 秒回曲首）续播，不误变暂停备好态
        let wasPlaying = wantsPlayback
        // SF2 前跳快路：已备好数据覆盖目标位置时只设
        // currentPosition，免整库重载无声间隙（后跳到
        // 切点前需 chase/长音补触发，仍走重建）。
        if soundMode == .soundFont, !isLoadingSoundFont,
           let player = midiPlayer,
           preparedSoundKey == soundPrepKey(),
           let preparedStart = preparedStartPosition,
           target >= preparedStart - 0.001 {
            cancelPendingRebuild()
            anchorPosition = target
            position = target
            lastTickCallback = target
            if let track = currentTrack {
                onPositionTick?(track, target)
            }
            // 通道音色显示与落点 chase 对齐
            let chase = parsed.chaseState(atSeconds: target)
            for info in parsed.channels {
                let program = chase.programs[info.channel]
                    ?? info.program
                if channelPrograms[info.channel] != program {
                    channelPrograms[info.channel] = program
                }
            }
            player.currentPosition = max(0, target - preparedStart)
            if wasPlaying {
                if !player.isPlaying { player.play() }
                anchorDate = Date()
                if timer == nil { startTimer() }
            } else {
                player.stop()
            }
            updateNowPlaying()
            return
        }
        cancelPendingRebuild()
        stopSound(keepPosition: true)
        anchorPosition = target
        position = target
        lastTickCallback = target
        // seek 落点即断点（拖回开头/拖到结尾随之清除），
        // 免暂停/杀进程后仍续到 seek 前旧位置。
        if let track = currentTrack {
            onPositionTick?(track, target)
        }
        if wasPlaying {
            beginPlayback()
        } else {
            prepareSound(at: target)
        }
        updateNowPlaying()
    }

    func seekBy(_ delta: Double) {
        seek(to: currentPositionNow() + delta)
    }

    /// 上/下首统一口径（锁屏远程命令与 App 内共用
    /// 本实现）：按播放意图续播（含 SF2 加载中
    /// pending），暂停时切歌保持暂停；上一首
    /// >3 秒先回曲首。App 内自算下标切歌的入口
    /// 应改走 next()/previous()，勿再分叉。
    func next(auto: Bool = false) {
        guard !queue.isEmpty else { return }
        let autoplay = wantsPlayback
        if auto, loopMode == .one, let track = currentTrack {
            // 已解析同曲直接 seek 回头：旧版整曲重载
            // （停声+异步重解析+通道态重置），黑 MIDI
            // 每圈一顿且用户静音/移调被抹。seek 保留
            // 参数，SF2 切点为 0 时走快路零间隙。
            if parsed != nil, !isPreparing {
                seek(to: 0)
                if !isPlaying { play() }
            } else {
                loadInternal(track: track, autoplay: true,
                             startAt: 0,
                             queueIndexOverride: queueIndex >= 0
                                 ? queueIndex : nil)
            }
            return
        }
        let nextIndex: Int
        if loopMode == .shuffle, queue.count > 1 {
            var candidate = queueIndex
            while candidate == queueIndex {
                candidate = Int.random(in: queue.indices)
            }
            nextIndex = candidate
        } else {
            nextIndex = queueIndex + 1
        }
        if queue.indices.contains(nextIndex) {
            loadInternal(track: queue[nextIndex],
                         autoplay: autoplay,
                         startAt: 0, queueIndexOverride: nextIndex)
        } else if loopMode == .list || loopMode == .shuffle {
            loadInternal(track: queue[0], autoplay: autoplay,
                         startAt: 0, queueIndexOverride: 0)
        } else {
            pause()
            seek(to: 0)
        }
    }

    func previous() {
        guard !queue.isEmpty else { return }
        let autoplay = wantsPlayback
        if currentPositionNow() > 3 {
            seek(to: 0)
            return
        }
        // 当前曲已删（queueIndex=-1）时上一首落队列末尾，
        // 与下一首落队首对称，不落空。
        let prevIndex = queueIndex >= 0
            ? queueIndex - 1 : queue.count - 1
        if queue.indices.contains(prevIndex) {
            loadInternal(track: queue[prevIndex],
                         autoplay: autoplay,
                         startAt: 0, queueIndexOverride: prevIndex)
        } else {
            seek(to: 0)
        }
    }

    // MARK: 参数

    func setRate(_ value: Float) {
        let clamped = min(1.5, max(0.5, value))
        guard clamped != rate else { return }
        // 变速前先按旧速率锚定当前位置：rate 的 didSet 里
        // currentPositionNow 已用新速率乘旧锚点 elapsed，
        // 不预锚定位置会跳变（快进/倒退一段）。
        if isPlaying {
            anchorPosition = currentPositionNow()
            anchorDate = Date()
            position = anchorPosition
        }
        rate = clamped
    }

    func cycleSpeed() {
        let index = Self.speeds.firstIndex {
            abs($0 - rate) < 0.01
        } ?? 2
        setRate(Self.speeds[(index + 1) % Self.speeds.count])
    }

    private func applyRate() {
        guard isPlaying else { return }
        // 音符盒调度按 rate 推进锚点；SF2 直接设 player.rate
        anchorPosition = currentPositionNow()
        anchorDate = Date()
        midiPlayer?.rate = rate
        updateNowPlaying()
    }

    func setTranspose(_ value: Int) {
        let clamped = min(12, max(-12, value))
        guard clamped != transpose else { return }
        transpose = clamped
        rebuildAtCurrentPosition()
    }

    func setSoundMode(_ mode: CoreSoundMode) {
        guard mode != soundMode else { return }
        soundMode = mode
        rebuildAtCurrentPosition()
    }

    func setSoundFont(id: String) {
        let previous = soundFontID
        soundFontID = id
        UserDefaults.standard.set(id, forKey: "selectedSoundFont")
        guard soundMode == .soundFont else { return }
        // 同 id 且已实际生效：不重载（旧版无条件重建，
        // 音色页 onAppear/下载回调重复 set 即整库重载
        // 无声间隙）。同 id 但此前回退内置（未下载/
        // 文件缺失）则必须重试——下载完成正是靠同 id
        // set 触发真生效，不能在此拦掉。
        if id == previous, midiPlayer != nil,
           effectiveSoundFontID == id {
            return
        }
        if id == previous, isLoadingSoundFont,
           case .loading(let requested) = soundFontStatus,
           requested == id {
            return
        }
        rebuildAtCurrentPosition()
    }

    func setMasterVolume(_ value: Float) {
        masterVolume = min(1, max(0, value))
        synth.setMasterGain(Double(masterVolume))
        if soundMode == .soundFont { scheduleRebuild() }
    }

    func channelVolume(_ channel: Int) -> Float {
        channelVolumes[channel] ?? 1
    }

    func channelPan(_ channel: Int) -> Float {
        channelPans[channel] ?? 0
    }

    func setChannelVolume(_ channel: Int, _ value: Float) {
        channelVolumes[channel] = min(1, max(0, value))
        applyChannelGain(channel)
        if soundMode == .soundFont { scheduleRebuild() }
    }

    func setChannelPan(_ channel: Int, _ value: Float) {
        channelPans[channel] = min(1, max(-1, value))
        synth.setChannelPan(channel, Double(channelPans[channel] ?? 0))
        if soundMode == .soundFont { scheduleRebuild() }
    }

    func toggleMute(_ channel: Int) {
        if mutedChannels.contains(channel) {
            mutedChannels.remove(channel)
        } else {
            mutedChannels.insert(channel)
            synth.stopChannel(channel)
        }
        if soundMode == .soundFont { rebuildAtCurrentPosition() }
    }

    func toggleSolo(_ channel: Int) {
        let mutedBefore = effectiveMuted
        if soloChannels.contains(channel) {
            soloChannels.remove(channel)
        } else {
            soloChannels.insert(channel)
        }
        // 新被 solo 压静音的通道立即掐声（旧版只靠
        // 后续 noteOff，已响长音/sustain 音色会拖到
        // 自然结束；且调度侧静音通道 noteOff 已跳过，
        // 不掐即永响）
        if soundMode == .noteBlock {
            for ch in effectiveMuted.subtracting(mutedBefore) {
                synth.stopChannel(ch)
            }
        }
        if soundMode == .soundFont { rebuildAtCurrentPosition() }
    }

    func clearMuteSolo() {
        mutedChannels = []
        soloChannels = []
        if soundMode == .soundFont { rebuildAtCurrentPosition() }
    }

    /// 实际静音集：solo 非空时非 solo 全静音。缓存版：
    /// 40Hz tick 调度每帧取用，旧版每帧新建 Set+扫通道；
    /// 只在 muted/solo/parsed 变化时重算。
    private var cachedEffectiveMuted: Set<Int> = []
    private var effectiveMuted: Set<Int> { cachedEffectiveMuted }
    private func refreshEffectiveMuted() {
        var muted = mutedChannels
        if !soloChannels.isEmpty, let parsed {
            for info in parsed.channels
            where !soloChannels.contains(info.channel) {
                muted.insert(info.channel)
            }
        }
        cachedEffectiveMuted = muted
    }

    func setABPointA() {
        abA = currentPositionNow()
        if let abB, let abA, abB <= abA { self.abB = nil }
    }

    func setABPointB() {
        let now = currentPositionNow()
        if let abA, now > abA { abB = now }
    }

    func clearAB() {
        abA = nil
        abB = nil
    }

    func setSleepTimer(minutes: Int?) {
        if let minutes, minutes > 0 {
            sleepDeadline = Date().addingTimeInterval(
                Double(minutes) * 60)
            sleepRemaining = Double(minutes) * 60
        } else {
            sleepDeadline = nil
            sleepRemaining = nil
        }
    }

    /// 试听单音（编辑器/音色页）。
    func audition(pitch: Int, channel: Int) {
        guard synth.startIfNeeded() else { return }
        let program = channelPrograms[channel] ?? 0
        let instrument = channel == 9
            ? CoreNBInstrument.drum(pitch: pitch)
            : CoreNBInstrument.fromProgram(program)
        synth.noteOn(channel: channel, pitch: pitch,
                     velocity: 100, instrument: instrument)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            [weak self] in
            self?.synth.noteOff(channel: channel, pitch: pitch)
        }
    }

    // MARK: 播放内核

    /// 连续参数合并：停手 0.3 秒才重建一次 SF2。
    private func scheduleRebuild() {
        pendingRebuildWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                self?.rebuildAtCurrentPosition()
            }
        }
        pendingRebuildWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3,
                                      execute: work)
    }

    private func cancelPendingRebuild() {
        pendingRebuildWork?.cancel()
        pendingRebuildWork = nil
    }

    private func rebuildAtCurrentPosition() {
        cancelPendingRebuild()
        guard parsed != nil else { return }
        let now = currentPositionNow()
        // SF2 加载中改参数同样按意图续播，不误变暂停
        let wasPlaying = wantsPlayback
        // SF2 播放中改参数（音量/声像/移调/换库/静音）：
        // 双缓冲——旧播放器继续响，后台备新，备好按
        // 实际进度无缝切换。旧版先停声再整库重载，
        // 每次滑杆松手数秒无声。
        if soundMode == .soundFont, wasPlaying,
           midiPlayer != nil {
            anchorPosition = now
            position = now
            anchorDate = Date()
            prepareSound(at: now, retrigger: true,
                         autoplayAfterPrep: true,
                         keepCurrentPlayer: true)
            return
        }
        stopSound(keepPosition: true)
        anchorPosition = now
        position = now
        if wasPlaying {
            beginPlayback()
        } else {
            prepareSound(at: now)
        }
    }

    private func notifyTrackStartedOnce(_ track: CoreTrack) {
        guard !trackStartedNotified else { return }
        trackStartedNotified = true
        onTrackStarted?(track)
    }

    private func beginPlayback() {
        guard let parsed, let track = currentTrack,
              duration > 0 else { return }
        cancelPendingRebuild()
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default)
            try session.setActive(true)
        } catch {
            errorMessage = "音频会话启动失败"
            return
        }
        if soundMode == .soundFont {
            // 已备好、参数指纹一致且数据覆盖落点：直接
            // 起播不重载（暂停续播走此路，零无声间隙）
            if midiPlayer != nil,
               preparedSoundKey == soundPrepKey(),
               let preparedStart = preparedStartPosition,
               anchorPosition >= preparedStart - 0.001 {
                startPreparedSoundFont()
                return
            }
            // SF2 渲染+整库加载走后台（旧版主线程同步
            // renderSMF+AVMIDIPlayer+prepareToPlay，
            // 大库切换/seek 直接卡 UI 发烫）；加载中
            // isLoadingSoundFont 明示，不假装在播，
            // 完成自动起播（意图可被暂停取消）。
            // 加载期间不假装在播（重建路径 isPlaying
            // 可能残留 true，暂停取消意图后会成假状态）
            isPlaying = false
            prepareSound(at: anchorPosition, retrigger: true,
                         autoplayAfterPrep: true)
            return
        }
        prepareSound(at: anchorPosition, retrigger: true)
        guard synth.startIfNeeded() else {
            errorMessage = "合成器启动失败"
            return
        }
        isPlaying = true
        anchorDate = Date()
        startTimer()
        // 立即调度首批事件：旧版等首个 25ms tick，
        // 落点音符整体晚一拍且 delay 被压成 0 齐发
        scheduleEvents(now: anchorPosition,
                       until: anchorPosition + 0.12 * Double(rate))
        notifyTrackStartedOnce(track)
        updateNowPlaying()
        _ = parsed
    }

    /// SF2 已备好起播（同步直达与异步完成共用）。
    private func startPreparedSoundFont() {
        guard let player = midiPlayer,
              let track = currentTrack else { return }
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default)
        try? session.setActive(true)
        synth.stopAll()
        player.rate = rate
        // 数据切点与落点差：续播/双缓冲切换时对齐
        // 实际进度，不回跳到准备开始位置
        if let preparedStart = preparedStartPosition {
            player.currentPosition = max(
                0, anchorPosition - preparedStart)
        }
        player.play()
        isPlaying = true
        anchorDate = Date()
        startTimer()
        notifyTrackStartedOnce(track)
        updateNowPlaying()
    }

    /// SF2 准备参数指纹：任一参数变化指纹即变，
    /// 防拿旧参数备好的播放器冒充新参数起播。不含
    /// 起始位置（另存 preparedStartPosition）：含
    /// 位置时暂停续播落点一变指纹即变、必重载。
    private func soundPrepKey() -> String {
        let vols = channelVolumes.sorted { $0.key < $1.key }
            .map { "\($0.key):\($0.value)" }.joined(separator: ",")
        let pans = channelPans.sorted { $0.key < $1.key }
            .map { "\($0.key):\($0.value)" }.joined(separator: ",")
        let muted = effectiveMuted.sorted()
            .map(String.init).joined(separator: ",")
        return [currentTrack?.id ?? "",
                soundFontID, String(transpose), muted,
                vols, pans, String(masterVolume)]
            .joined(separator: "|")
    }

    private func beginPlaybackNoteBlock(parsed: CoreParsedMIDI,
                                        track: CoreTrack) {
        guard synth.startIfNeeded() else { return }
        isPlaying = true
        anchorDate = Date()
        startTimer()
        notifyTrackStartedOnce(track)
        updateNowPlaying()
    }

    /// 在 position 处备好发声状态：chase 控制器、补触发长音
    /// （音符盒）或重建 SF2 数据。播放与暂停 seek 共用。
    private func prepareSound(at startPosition: Double,
                              retrigger: Bool = false,
                              autoplayAfterPrep: Bool = false,
                              keepCurrentPlayer: Bool = false) {
        guard let parsed else { return }
        if soundMode == .soundFont, isLoadingSoundFont,
           inFlightSoundKey == soundPrepKey(),
           let inFlightStart = inFlightStartPosition,
           keepCurrentPlayer
               || abs(startPosition - inFlightStart) < 0.01 {
            if autoplayAfterPrep {
                pendingPlayAfterPrep = true
            }
            return
        }
        let chase = parsed.chaseState(atSeconds: startPosition)
        // chase 落定长数组（热路径免字典）
        liveCC = [Int](repeating: -1, count: 16 * 128)
        for (channel, cc) in chase.controllers
        where (0...15).contains(channel) {
            for (controller, value) in cc
            where (0...127).contains(controller) {
                liveCC[channel * 128 + controller] = value
            }
        }
        livePrograms = [Int](repeating: -1, count: 16)
        for (channel, program) in chase.programs
        where (0...15).contains(channel) {
            livePrograms[channel] = program
        }
        bendRanges = [Double](repeating: 2, count: 16)
        for (channel, range) in chase.bendRanges
        where (0...15).contains(channel) {
            bendRanges[channel] = range
        }
        pedalDown = [Bool](repeating: false, count: 16)
        pedalHeld = Array(repeating: [:], count: 16)
        liveBend = [Int](repeating: 8192, count: 16)
        for (channel, bend) in chase.pitchBends
        where (0...15).contains(channel) {
            liveBend[channel] = bend
        }
        // RPN 选择寄存器不跨 seek 残留，免 seek 后
        // CC6/38 被误当弯音范围写入。
        rpnMSB = [Int](repeating: -1, count: 16)
        rpnLSB = [Int](repeating: -1, count: 16)
        // 通道音色显示与 chase 对齐：seek 回去后不留
        // 未来 program 的假状态（试听音色亦随之正确）。
        for info in parsed.channels {
            let program = chase.programs[info.channel]
                ?? info.program
            if channelPrograms[info.channel] != program {
                channelPrograms[info.channel] = program
            }
            pedalDown[info.channel] =
                (chase.controllers[info.channel]?[64] ?? 0) >= 64
        }
        synth.resetChannelState()
        synth.setMasterGain(Double(masterVolume))
        for info in parsed.channels {
            applyChannelGain(info.channel)
            if let pan = channelPans[info.channel] {
                synth.setChannelPan(info.channel, Double(pan))
            } else if let ccPan = chase.controllers[info.channel]?[10] {
                synth.setChannelPan(
                    info.channel, Double(ccPan) / 63.5 - 1)
            }
            if let bend = chase.pitchBends[info.channel] {
                let range = chase.bendRanges[info.channel] ?? 2
                synth.setChannelBend(
                    info.channel,
                    semitones: (Double(bend) - 8192) / 8192 * range)
            }
        }
        // 事件游标：第一个 time >= startPosition 的事件
        eventIndex = lowerBoundEvent(at: startPosition)
        scheduledUntil = startPosition

        if soundMode == .soundFont {
            // 双路互斥：SF2 准备即掐音符盒残响/试听尾，
            // 两路不同时发声（旧版靠各调用方先 stopSound，
            // 漏一条路径即叠声）
            synth.stopAll()
            var options = CoreParsedMIDI.CoreRenderOptions(
                mutedChannels: effectiveMuted,
                transpose: transpose,
                channelVolumes: channelVolumes,
                channelPans: channelPans,
                // AVMIDIPlayer 无 limiter 可挂，多通道
                // CC7/力度拉满在 AUSampler 内硬削波刺音；
                // 烘焙预留 -1.9dB 余量（音符盒侧靠软膝
                // 限幅，SF2 侧只能靠增益归一）
                masterVolume: masterVolume * 0.8,
                startSeconds: startPosition,
                // 与上面同一份 chase，render 内不重扫
                precomputedChase: chase)
            let resolved = CoreSoundFontLocator
                .resolvedURL(forID: soundFontID)
            let bankURL = resolved.url
            let builtinURL = CoreSoundFontLocator.builtinURL()
            let requestedID = soundFontID
            // 文件缺失回退内置：选中态保留（未下载目录
            // 库下载完靠同 id set 生效），但状态明示，
            // 不再静默播 TimGM6mb 冒充选中库
            let missingFallback = resolved.isFallback
            let key = soundPrepKey()
            // 异步准备：renderSMF 烘焙 + AVMIDIPlayer
            // 整库加载 + prepareToPlay 全在后台串行队列，
            // 主线程只接管成品。代际闸门让过期任务开工
            // 前自弃，不叠多个整库加载。
            soundPrepGeneration += 1
            let generation = soundPrepGeneration
            soundPrepGate.update(generation)
            pendingPlayAfterPrep = autoplayAfterPrep
            isLoadingSoundFont = true
            inFlightSoundKey = key
            inFlightStartPosition = startPosition
            soundFontStatus = .loading(requestedID: requestedID)
            if !keepCurrentPlayer {
                midiPlayer = nil
                preparedSoundKey = nil
                preparedStartPosition = nil
            }
            scheduleSoundPrepWatchdog(generation: generation,
                                      requestedID: requestedID)
            let parsedCopy = parsed
            let gate = soundPrepGate
            options.shouldContinue = {
                gate.isCurrent(generation)
            }
            Self.soundPrepQueue.async {
                guard gate.isCurrent(generation) else { return }
                let data = parsedCopy.renderSMF(options: options)
                guard gate.isCurrent(generation) else { return }
                var player: AVMIDIPlayer?
                var loadFailedFallback = false
                var failureReason: String?
                if let bankURL {
                    player = try? AVMIDIPlayer(
                        data: data, soundBankURL: bankURL)
                    if player == nil, !missingFallback,
                       bankURL != builtinURL {
                        // 选中库文件在但真加载失败：回退
                        // 内置库出声，主线程回退选中明说
                        player = try? AVMIDIPlayer(
                            data: data, soundBankURL: builtinURL)
                        loadFailedFallback = player != nil
                    }
                    if player == nil {
                        failureReason = missingFallback
                            ? "选中音色库文件缺失，内置库也无法加载"
                            : "音色库无法加载"
                    }
                } else {
                    // 内置库缺失：不传 nil 冒充默认音色
                    failureReason = "内置音色库 TimGM6mb 缺失"
                }
                player?.prepareToPlay()
                let ready = player
                let fallback = loadFailedFallback
                let reason = failureReason
                DispatchQueue.main.async { [weak self] in
                    Task { @MainActor [weak self] in
                        self?.finishSoundFontPrep(
                            generation: generation,
                            player: ready,
                            missingFallback: missingFallback,
                            loadFailedFallback: fallback,
                            failureReason: reason,
                            requestedID: requestedID,
                            key: key,
                            startPosition: startPosition,
                            keepCurrentPlayer: keepCurrentPlayer)
                    }
                }
            }
        } else {
            // 切音符盒：作废在途 SF2 准备
            soundPrepGeneration += 1
            soundPrepGate.update(soundPrepGeneration)
            cancelSoundPrepWatchdog()
            pendingPlayAfterPrep = false
            isLoadingSoundFont = false
            inFlightSoundKey = nil
            inFlightStartPosition = nil
            preparedSoundKey = nil
            preparedStartPosition = nil
            // 双路互斥：切音符盒先停 SF2 播放器再置空
            // （旧版只置空引用，播放中的 AVMIDIPlayer
            // 靠 ARC 析构停声，时机不可控可与音符盒叠声）
            midiPlayer?.stop()
            midiPlayer = nil
            effectiveSoundFontID = nil
            soundFontStatus = .idle
            // 长音补触发（暂停 seek 时不发声，play 时由
            // beginPlayback 再次 prepare 触发）
            if retrigger {
                retriggerActiveNotes(at: startPosition)
            }
        }
    }

    /// 加载看门狗：20s 未完成视为卡死，作废在途准备
    /// 并明示；旧播放器还在响（双缓冲）则保留其声，
    /// 否则切音符盒续播，不留永真加载态吞播放键。
    private func scheduleSoundPrepWatchdog(
        generation: Int, requestedID: String) {
        cancelSoundPrepWatchdog()
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                guard let self,
                      generation == self.soundPrepGeneration,
                      self.isLoadingSoundFont else { return }
                self.soundPrepGeneration += 1
                self.soundPrepGate.update(
                    self.soundPrepGeneration)
                self.isLoadingSoundFont = false
                self.inFlightSoundKey = nil
                self.inFlightStartPosition = nil
                let wasPendingPlay = self.pendingPlayAfterPrep
                self.pendingPlayAfterPrep = false
                self.soundFontStatus = .failed(
                    requestedID: requestedID,
                    reason: "音色库加载超时")
                if self.isPlaying, self.midiPlayer != nil {
                    self.errorMessage = "音色库「\(requestedID)」"
                        + "加载超时，继续以原音色播放。"
                    return
                }
                self.errorMessage = "音色库「\(requestedID)」"
                    + "加载超时，已切回音符盒。"
                self.soundMode = .noteBlock
                self.midiPlayer = nil
                self.preparedSoundKey = nil
                self.preparedStartPosition = nil
                self.effectiveSoundFontID = nil
                if wasPendingPlay {
                    self.prepareSound(at: self.anchorPosition,
                                      retrigger: true)
                    if let parsed = self.parsed,
                       let track = self.currentTrack {
                        self.beginPlaybackNoteBlock(
                            parsed: parsed, track: track)
                    }
                }
            }
        }
        soundPrepWatchdog = work
        DispatchQueue.main.asyncAfter(
            deadline: .now() + 20, execute: work)
    }

    private func cancelSoundPrepWatchdog() {
        soundPrepWatchdog?.cancel()
        soundPrepWatchdog = nil
    }

    /// 取消在途准备后按已备好播放器恢复状态明示。
    private func restoreSoundFontStatusAfterCancel() {
        guard midiPlayer != nil,
              let effective = effectiveSoundFontID else {
            soundFontStatus = .idle
            return
        }
        if effective == soundFontID {
            soundFontStatus = .ready(effectiveID: effective)
        } else {
            soundFontStatus = .fallback(
                requestedID: soundFontID,
                effectiveID: effective,
                reason: "选中音色库未生效")
        }
    }

    /// SF2 后台准备完成（主线程接管）：过期丢弃；
    /// 缺失回退保留选中态+状态明示（错误只弹一次）；
    /// 加载失败回退选中内置；双库皆失败：双缓冲旧
    /// 声保留，否则切音符盒明说。登记起播意图立即
    /// 起播（双缓冲按实际进度对齐），否则落备好态。
    private func finishSoundFontPrep(
        generation: Int, player: AVMIDIPlayer?,
        missingFallback: Bool, loadFailedFallback: Bool,
        failureReason: String?, requestedID: String,
        key: String, startPosition: Double,
        keepCurrentPlayer: Bool) {
        guard generation == soundPrepGeneration else { return }
        cancelSoundPrepWatchdog()
        isLoadingSoundFont = false
        inFlightSoundKey = nil
        inFlightStartPosition = nil
        guard let player else {
            let reason = failureReason ?? "音色库加载失败"
            soundFontStatus = .failed(
                requestedID: requestedID, reason: reason)
            if keepCurrentPlayer, isPlaying, midiPlayer != nil {
                // 双缓冲失败：旧声不断，明说后保留
                pendingPlayAfterPrep = false
                errorMessage = "\(reason)，继续以原音色播放。"
                return
            }
            preparedSoundKey = nil
            preparedStartPosition = nil
            midiPlayer = nil
            effectiveSoundFontID = nil
            errorMessage = "\(reason)，已切回音符盒。"
            soundMode = .noteBlock
            if pendingPlayAfterPrep {
                pendingPlayAfterPrep = false
                prepareSound(at: anchorPosition,
                             retrigger: true)
                if let parsed, let track = currentTrack {
                    beginPlaybackNoteBlock(parsed: parsed,
                                           track: track)
                }
            }
            return
        }
        if let old = midiPlayer, old !== player {
            old.stop()
        }
        midiPlayer = player
        preparedSoundKey = key
        preparedStartPosition = startPosition
        if missingFallback {
            effectiveSoundFontID =
                CoreSoundFontLocator.builtinID
            soundFontStatus = .fallback(
                requestedID: requestedID,
                effectiveID: CoreSoundFontLocator.builtinID,
                reason: "选中音色库文件缺失或未下载")
            if lastFallbackNotifiedID != requestedID {
                lastFallbackNotifiedID = requestedID
                errorMessage = "音色库「\(requestedID)」文件"
                    + "缺失或未下载，暂以 TimGM6mb 播放。"
            }
        } else if loadFailedFallback {
            effectiveSoundFontID =
                CoreSoundFontLocator.builtinID
            soundFontStatus = .fallback(
                requestedID: requestedID,
                effectiveID: CoreSoundFontLocator.builtinID,
                reason: "选中音色库无法加载")
            soundFontID = CoreSoundFontLocator.builtinID
            UserDefaults.standard.set(
                soundFontID, forKey: "selectedSoundFont")
            errorMessage = "音色库「\(requestedID)」无法加载，"
                + "已回退 TimGM6mb。"
        } else {
            effectiveSoundFontID = requestedID
            soundFontStatus = .ready(effectiveID: requestedID)
            lastFallbackNotifiedID = nil
        }
        if pendingPlayAfterPrep {
            pendingPlayAfterPrep = false
            if keepCurrentPlayer {
                // 双缓冲切换：对齐旧播放器实际进度
                anchorPosition = currentPositionNow()
                position = anchorPosition
            } else {
                anchorPosition = startPosition
                position = startPosition
            }
            startPreparedSoundFont()
        }
    }

    private func retriggerActiveNotes(at startPosition: Double) {
        guard let parsed else { return }
        let muted = effectiveMuted
        // 补触发封顶 96 + Kestrel 合并：同通道同
        // 音高同力度重复音合一声部增益相加，其余
        // 同音高留力度最大。黑 MIDI seek/续播落点
        // 可有数千活跃音，旧版逐个 noteOn 主线程
        // 锁风暴且只有最后一批活下来（还把即将
        // 到来的事件声部挤光）。192 声部留一半
        // 给落点后事件流。
        var bestByKey: [Int: (note: CoreNote, count: Int)] = [:]
        for note in parsed.activeNotes(atSeconds: startPosition)
        where !muted.contains(note.channel)
            // 恰在落点开始的音由事件流触发，补触发会双响。
            && note.start < startPosition - 0.0005 {
            let key = note.channel * 128 + note.pitch
            if let existing = bestByKey[key] {
                if existing.note.velocity == note.velocity {
                    bestByKey[key] =
                        (existing.note, existing.count + 1)
                    continue
                }
                if existing.note.velocity > note.velocity {
                    continue
                }
            }
            bestByKey[key] = (note, 1)
        }
        let selected = bestByKey.values
            .sorted { $0.note.velocity > $1.note.velocity }
            .prefix(96)
        for entry in selected {
            let note = entry.note
            let pitch = note.channel == 9
                ? note.pitch
                : min(127, max(0, note.pitch + transpose))
            synth.noteOn(
                channel: note.channel, pitch: pitch,
                velocity: note.velocity,
                instrument: instrument(channel: note.channel,
                                       pitch: note.pitch),
                gainMultiplier: Float(entry.count))
            // note-off 由事件流在原结束点处理（游标已越过
            // note-on，note-off 事件仍在前方）；被裁音的
            // noteOff 到达时无匹配声部，synth 侧无副作用
        }
    }

    private func instrument(channel: Int,
                            pitch: Int) -> CoreNBInstrument {
        if channel == 9 {
            return CoreNBInstrument.drum(pitch: pitch)
        }
        let program = (0...15).contains(channel)
            && livePrograms[channel] >= 0
            ? livePrograms[channel]
            : channelPrograms[channel] ?? 0
        return CoreNBInstrument.fromProgram(program)
    }

    /// (v/127)^1.6 查表：CC7/11 密集事件逐个免两次 pow。
    private static let ccGainTable: [Double] = (0...127).map {
        pow(Double($0) / 127.0, 1.6)
    }

    private func applyChannelGain(_ channel: Int) {
        guard (0...15).contains(channel) else { return }
        // GM 增益曲线近似（平方律）：线性映射下
        // 低音量通道过响、动态被压扁
        let base = channel * 128
        let cc7Value = liveCC[base + 7]
        let cc11Value = liveCC[base + 11]
        let cc7 = Self.ccGainTable[
            min(127, max(0, cc7Value >= 0 ? cc7Value : 100))]
        let cc11 = Self.ccGainTable[
            min(127, max(0, cc11Value >= 0 ? cc11Value : 127))]
        let user = Double(channelVolumes[channel] ?? 1)
        synth.setChannelGain(channel, cc7 * cc11 * user)
    }

    private func lowerBoundEvent(at time: Double) -> Int {
        guard let parsed else { return 0 }
        var lo = 0
        var hi = parsed.events.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if parsed.events[mid].time < time {
                lo = mid + 1
            } else { hi = mid }
        }
        return lo
    }

    private func stopSound(keepPosition: Bool = false) {
        // 作废在途 SF2 准备，防旧结果接管新状态
        soundPrepGeneration += 1
        soundPrepGate.update(soundPrepGeneration)
        cancelSoundPrepWatchdog()
        pendingPlayAfterPrep = false
        isLoadingSoundFont = false
        inFlightSoundKey = nil
        inFlightStartPosition = nil
        preparedSoundKey = nil
        preparedStartPosition = nil
        timer?.invalidate()
        timer = nil
        midiPlayer?.stop()
        midiPlayer = nil
        effectiveSoundFontID = nil
        if soundMode == .soundFont {
            soundFontStatus = .idle
        }
        synth.stopAll()
        anchorDate = nil
        if !keepPosition { isPlaying = false }
    }

    func currentPositionNow() -> Double {
        currentPositionNow(at: Date())
    }

    private func currentPositionNow(at wall: Date) -> Double {
        guard isPlaying, let anchorDate else { return position }
        let elapsed = wall.timeIntervalSince(anchorDate)
            * Double(rate)
        return min(duration, anchorPosition + elapsed)
    }

    private func startTimer() {
        timer?.invalidate()
        // Timer 挂主 RunLoop，回调本就在主线程：直接
        // assumeIsolated 执行，免每 25ms 建 Task 跳转
        // （分配+调度延迟抖动，40Hz 常驻）。
        let timer = Timer(timeInterval: 0.025, repeats: true) {
            [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        // tolerance 让系统合并唤醒，降 CPU 唤醒次数
        timer.tolerance = 0.005
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func tick() {
        guard isPlaying, let parsed else { return }
        // 一次取时钟供位置/节流/睡眠共用（旧版每 tick
        // 多次 Date()）
        let wall = Date()
        var now = currentPositionNow(at: wall)
        // SF2 锚点与播放器实际位置对齐：黑 MIDI 下
        // AUSampler 过载会落后墙钟，旧版只认墙钟——
        // 进度跑在声音前面、AB/曲终按墙钟触发把还在
        // 响的尾巴切掉跳下一首。偏差 >0.4s 才重锚，
        // 不与播放器位置量化抖动打架。
        if soundMode == .soundFont, let player = midiPlayer,
           player.isPlaying, let preparedStart =
               preparedStartPosition {
            let actual = preparedStart + player.currentPosition
            if actual > 0, actual < duration,
               abs(actual - now) > 0.4 {
                anchorPosition = actual
                anchorDate = wall
                now = actual
            }
        }
        // 节流发布（见 lastPositionPublish）；临近曲终
        // 强制发，进度不差最后一截。
        if wall.timeIntervalSince(lastPositionPublish)
            >= 1.0 / 15.0 || now >= duration - 0.1 {
            lastPositionPublish = wall
            position = now
        }

        if let deadline = sleepDeadline {
            let remain = max(0, deadline.timeIntervalSince(wall))
            // 只在整秒变化时发布，免每 tick 全树重绘
            if sleepRemaining == nil
                || Int(remain) != Int(sleepRemaining ?? -1)
                || remain == 0 {
                sleepRemaining = remain
            }
            if remain == 0 {
                setSleepTimer(minutes: nil)
                pause()
                return
            }
        }
        if let abA, let abB, now >= abB {
            seek(to: abA)
            return
        }
        if soundMode == .noteBlock {
            // 自适应调度提前量：常态 120ms 吸收主线程
            // 抖动；窗口内事件过密（黑 MIDI）时按密度
            // 缩到最低 35ms 墙钟提前量——排队未发声部
            // 池越小，抢占/控制事件提前生效/批处理
            // 峰值越低。密度用二分计数，O(log n)。
            let fullHorizon = now + 0.12 * Double(rate)
            let upcoming = lowerBoundEvent(at: fullHorizon)
                - eventIndex
            var lead = 0.12
            if upcoming > 256 {
                lead = max(0.035,
                           0.12 * 256 / Double(upcoming))
            }
            scheduleEvents(now: now,
                           until: now + lead * Double(rate))
        }
        if now - lastTickCallback >= 5, let track = currentTrack {
            lastTickCallback = now
            onPositionTick?(track, now)
        }
        if now >= duration - 0.03, duration > 0 {
            // SF2 实际位置还没到尾（过载落后）时等它
            // 播完再切，不按墙钟砍尾；播放器已停
            // （播完/出错）则照常推进不卡死。
            if soundMode == .soundFont, let player = midiPlayer,
               player.isPlaying, let preparedStart =
                   preparedStartPosition,
               preparedStart + player.currentPosition
                   < duration - 0.25 {
                return
            }
            // 播完即清断点（曲库侧近尾清除规则），
            // 免下次点播从结尾前几秒续起。
            if let track = currentTrack {
                onPositionTick?(track, duration)
            }
            if practiceSpeedUp, loopMode == .one {
                setRate(min(1.5, rate + 0.05))
            }
            next(auto: true)
        }
    }

    /// 音符盒事件调度：处理 note/cc/program/bend/踏板。
    /// 提前量自适应 35-120ms（见 tick），事件带延迟
    /// 到点发声（rate 由锚点推进吸收）。
    ///
    /// 黑 MIDI 防摆烂三闸：
    /// 1. 过期丢弃：主线程卡顿后落后 >90ms 的 noteOn
    ///    直接丢（控制/释放事件照常处理保状态正确），
    ///    不把过期音一口气全砸进声部池追赶——旧版
    ///    追赶批越滚越大，tick 耗时 > 间隔即死亡螺旋。
    /// 2. 单 tick noteOn 预算 512（≈2 万音/秒，远超
    ///    64 声部可分辨上限）：超额丢弃本 tick 后段，
    ///    游标照常推进，节奏/位置永不被密度拖垮。
    /// 3. 单 tick 扫描上限 20000 事件：同 tick 塞
    ///    百万事件的病态文件也只占一帧，余量下 tick
    ///    按过期规则消化。
    /// 控制类（program 发布/CC 增益/声像/弯音）批内
    /// 合并：每通道每 tick 只下发/发布一次最终值，
    /// 旧版逐事件 @Published 字典写+加锁，program/CC
    /// 密集段全 App 观察者被逐事件失效重绘。
    private func scheduleEvents(now: Double, until horizon: Double) {
        guard let parsed else { return }
        let rateDiv = max(0.25, Double(rate))
        let muted = effectiveMuted
        var noteOnBudget = 512
        var scanned = 0
        var programDirtyMask = 0
        var gainDirtyMask = 0
        var panDirtyMask = 0
        var bendDirtyMask = 0
        // Kestrel 黑 MIDI 合并：同通道同音高同力度
        // 同时刻重复音先合并成一声部、增益相加，
        // 密集段少丢声部；合并后只占 1 个预算。
        var mergeTime = -1.0
        var mergeChannel = -1
        var mergePitch = -1
        var mergeVelocity = -1
        var mergeCount = 0
        func flushMerged() {
            guard mergeCount > 0 else { return }
            let count = mergeCount
            mergeCount = 0
            if noteOnBudget <= 0 { return }
            noteOnBudget -= 1
            let pitch = mergeChannel == 9
                ? mergePitch
                : min(127, max(0, mergePitch + transpose))
            synth.noteOn(
                channel: mergeChannel, pitch: pitch,
                velocity: mergeVelocity,
                instrument: instrument(
                    channel: mergeChannel, pitch: mergePitch),
                delaySeconds: max(
                    0, (mergeTime - now) / rateDiv),
                gainMultiplier: Float(count))
        }
        while eventIndex < parsed.events.count {
            let event = parsed.events[eventIndex]
            if event.time > horizon { break }
            if scanned >= 20_000 { break }
            scanned += 1
            eventIndex += 1
            let channel = event.channel
            let isMergeContinuation =
                event.kind == 0x90 && event.data2 > 0
                && !muted.contains(channel)
                && event.time >= now - 0.09
                && mergeCount > 0
                && event.time == mergeTime
                && channel == mergeChannel
                && Int(event.data1) == mergePitch
                && Int(event.data2) == mergeVelocity
            if isMergeContinuation {
                mergeCount += 1
                continue
            }
            flushMerged()
            switch event.kind {
            case 0x90 where event.data2 > 0:
                if muted.contains(channel) { continue }
                if event.time < now - 0.09 { continue }
                mergeTime = event.time
                mergeChannel = channel
                mergePitch = Int(event.data1)
                mergeVelocity = Int(event.data2)
                mergeCount = 1
            case 0x80, 0x90:
                if muted.contains(channel) { continue }
                let pitch = channel == 9
                    ? Int(event.data1)
                    : min(127, max(0, Int(event.data1) + transpose))
                if pedalDown[channel] {
                    pedalHeld[channel][pitch, default: 0] += 1
                } else {
                    synth.noteOff(
                        channel: channel, pitch: pitch,
                        delaySeconds: max(
                            0, (event.time - now) / rateDiv))
                }
            case 0xC0:
                livePrograms[channel] = Int(event.data1)
                programDirtyMask |= 1 << channel
            case 0xE0:
                liveBend[channel] =
                    Int(event.data1) | (Int(event.data2) << 7)
                bendDirtyMask |= 1 << channel
            case 0xB0:
                handleController(
                    channel: channel,
                    controller: Int(event.data1),
                    value: Int(event.data2),
                    delaySeconds: max(
                        0, (event.time - now) / rateDiv),
                    gainDirtyMask: &gainDirtyMask,
                    panDirtyMask: &panDirtyMask,
                    bendDirtyMask: &bendDirtyMask)
            default:
                break
            }
        }
        flushMerged()
        // 批末合并下发（每通道至多一次）
        if programDirtyMask != 0 {
            for channel in 0..<16
            where programDirtyMask & (1 << channel) != 0 {
                let program = livePrograms[channel]
                if program >= 0,
                   channelPrograms[channel] != program {
                    channelPrograms[channel] = program
                }
            }
        }
        if gainDirtyMask != 0 {
            for channel in 0..<16
            where gainDirtyMask & (1 << channel) != 0 {
                applyChannelGain(channel)
            }
        }
        if panDirtyMask != 0 {
            for channel in 0..<16
            where panDirtyMask & (1 << channel) != 0 {
                if channelPans[channel] == nil {
                    let ccPan = liveCC[channel * 128 + 10]
                    synth.setChannelPan(
                        channel,
                        ccPan >= 0
                            ? Double(ccPan) / 63.5 - 1 : 0)
                }
            }
        }
        if bendDirtyMask != 0 {
            for channel in 0..<16
            where bendDirtyMask & (1 << channel) != 0 {
                synth.setChannelBend(
                    channel,
                    semitones: (Double(liveBend[channel]) - 8192)
                        / 8192 * bendRanges[channel])
            }
        }
        scheduledUntil = horizon
    }

    private func handleController(
        channel: Int, controller: Int, value: Int,
        delaySeconds: Double,
        gainDirtyMask: inout Int, panDirtyMask: inout Int,
        bendDirtyMask: inout Int) {
        liveCC[channel * 128 + controller] = value
        switch controller {
        case 7, 11:
            gainDirtyMask |= 1 << channel
        case 10:
            panDirtyMask |= 1 << channel
        case 64:
            let down = value >= 64
            pedalDown[channel] = down
            if !down, !pedalHeld[channel].isEmpty {
                let held = pedalHeld[channel]
                pedalHeld[channel] = [:]
                // 踏板抬起带事件延迟释放（旧版批处理时
                // 立即释放，提前一个调度提前量全断）
                for (pitch, count) in held {
                    for _ in 0..<count {
                        synth.noteOff(
                            channel: channel, pitch: pitch,
                            delaySeconds: delaySeconds)
                    }
                }
            }
        case 101:
            rpnMSB[channel] = value
        case 100:
            rpnLSB[channel] = value
        case 6 where rpnMSB[channel] == 0 && rpnLSB[channel] == 0:
            let fine = liveCC[channel * 128 + 38]
            bendRanges[channel] = Double(value)
                + Double(fine >= 0 ? fine : 0) / 100
            bendDirtyMask |= 1 << channel
        case 38 where rpnMSB[channel] == 0 && rpnLSB[channel] == 0:
            let coarse = Int(bendRanges[channel])
            bendRanges[channel] = Double(coarse) + Double(value) / 100
            bendDirtyMask |= 1 << channel
        case 120, 123:
            synth.stopChannel(channel)
            pedalHeld[channel] = [:]
            pedalDown[channel] = false
        case 121:
            for cc in 0..<128 {
                liveCC[channel * 128 + cc] = -1
            }
            liveBend[channel] = 8192
            bendDirtyMask |= 1 << channel
            gainDirtyMask |= 1 << channel
            panDirtyMask |= 1 << channel
            // Reset All Controllers 含踏板抬起：扣留音
            // 释放、踏板态清零（旧版 pedalDown 残留，
            // 此后 noteOff 全被扣留永不释放）
            if pedalDown[channel] {
                pedalDown[channel] = false
                let held = pedalHeld[channel]
                pedalHeld[channel] = [:]
                for (pitch, count) in held {
                    for _ in 0..<count {
                        synth.noteOff(
                            channel: channel, pitch: pitch,
                            delaySeconds: delaySeconds)
                    }
                }
            }
        default:
            break
        }
    }

    // MARK: 锁屏 / 远程命令 / 中断

    private func installRemoteCommands() {
        guard !remoteCommandsInstalled else { return }
        remoteCommandsInstalled = true
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in self?.play() }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in self?.pause() }
            return .success
        }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in self?.togglePlay() }
            return .success
        }
        center.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in self?.next() }
            return .success
        }
        center.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in self?.previous() }
            return .success
        }
        center.skipForwardCommand.preferredIntervals = [15]
        center.skipForwardCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in self?.seekBy(15) }
            return .success
        }
        center.skipBackwardCommand.preferredIntervals = [15]
        center.skipBackwardCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in self?.seekBy(-15) }
            return .success
        }
        center.changePlaybackPositionCommand.addTarget {
            [weak self] event in
            guard let event = event
                as? MPChangePlaybackPositionCommandEvent
            else { return .commandFailed }
            let target = event.positionTime
            Task { @MainActor [weak self] in self?.seek(to: target) }
            return .success
        }
        center.changePlaybackRateCommand.supportedPlaybackRates =
            Self.speeds.map { NSNumber(value: $0) }
        center.changePlaybackRateCommand.addTarget {
            [weak self] event in
            guard let event = event
                as? MPChangePlaybackRateCommandEvent
            else { return .commandFailed }
            let target = event.playbackRate
            Task { @MainActor [weak self] in
                self?.setRate(target)
            }
            return .success
        }
    }

    private func updateNowPlaying() {
        guard let track = currentTrack else { return }
        // 锁屏标题与曲库同口径：别名优先（哈希名编号
        // 需曲库上下文，此处无编号兜底，永不露哈希）。
        let aliases = UserDefaults.standard
            .dictionary(forKey: "librarySongAliases")
            as? [String: String] ?? [:]
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: CoreTitleFormatter.title(
                for: track, aliases: aliases, unnamed: [:]),
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime:
                currentPositionNow(),
            MPNowPlayingInfoPropertyPlaybackRate:
                isPlaying ? Double(rate) : 0,
        ]
        // 队列位置：锁屏/控制中心显「第 N 首/共 M 首」
        if queue.indices.contains(queueIndex) {
            info[MPNowPlayingInfoPropertyPlaybackQueueIndex] =
                queueIndex
            info[MPNowPlayingInfoPropertyPlaybackQueueCount] =
                queue.count
        }
        // 封面：与 App 内同源（自定义封面优先，其次
        // 程序化封面）；缓存命中直接带上，未命中先
        // 发无封面版不阻塞播放，异步备好再补发。
        if nowPlayingArtworkTrackID == track.id,
           let artwork = nowPlayingArtwork {
            info[MPMediaItemPropertyArtwork] = artwork
        } else {
            refreshNowPlayingArtwork(for: track)
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func refreshNowPlayingArtwork(for track: CoreTrack) {
        guard nowPlayingArtworkFetchID != track.id else { return }
        nowPlayingArtworkFetchID = track.id
        Task { [weak self] in
            let image = await MidiCoverArtEngine
                .nowPlayingArtwork(track: track)
            guard let self else { return }
            if self.nowPlayingArtworkFetchID == track.id {
                self.nowPlayingArtworkFetchID = nil
            }
            // 等待期间已切曲：旧封面不盖新曲锁屏
            guard let image,
                  self.currentTrack?.id == track.id else { return }
            self.nowPlayingArtwork = MPMediaItemArtwork(
                boundsSize: CGSize(width: 600, height: 600)
            ) { _ in image }
            self.nowPlayingArtworkTrackID = track.id
            self.updateNowPlaying()
        }
    }

    private func installObservers() {
        let center = NotificationCenter.default
        center.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil, queue: .main) { [weak self] note in
            guard let raw = note.userInfo?[
                AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(
                    rawValue: raw) else { return }
            let optionsRaw = note.userInfo?[
                AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            let options = AVAudioSession.InterruptionOptions(
                rawValue: optionsRaw)
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch type {
                case .began:
                    self.wasPlayingBeforeInterruption = self.isPlaying
                    if self.isPlaying { self.pause() }
                case .ended:
                    if self.wasPlayingBeforeInterruption,
                       options.contains(.shouldResume) {
                        self.play()
                    }
                    self.wasPlayingBeforeInterruption = false
                @unknown default:
                    break
                }
            }
        }
        center.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification,
            object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let wasPlaying = self.isPlaying
                let now = self.currentPositionNow()
                self.stopSound(keepPosition: true)
                self.synth.resetAfterMediaServicesReset()
                self.anchorPosition = now
                self.position = now
                self.isPlaying = false
                if wasPlaying { self.beginPlayback() }
            }
        }
        center.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil, queue: .main) { [weak self] note in
            guard let raw = note.userInfo?[
                AVAudioSessionRouteChangeReasonKey] as? UInt,
                  AVAudioSession.RouteChangeReason(rawValue: raw)
                    == .oldDeviceUnavailable else { return }
            Task { @MainActor [weak self] in
                if self?.isPlaying == true { self?.pause() }
            }
        }
    }
}
