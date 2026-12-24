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
        if id == builtinID { return builtinURL() }
        for dir in directories {
            let candidate = dir.appendingPathComponent("\(id).sf2")
            if FileManager.default.fileExists(atPath: candidate.path) {
                return candidate
            }
        }
        return builtinURL()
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
    private var pedalDown: [Int: Bool] = [:]
    private var pedalHeld: [Int: Set<Int>] = [:]  // channel -> pitches
    private var liveControllers: [Int: [Int: Int]] = [:]
    private var livePrograms: [Int: Int] = [:]
    private var bendRanges: [Int: Double] = [:]
    private var rpnMSB: [Int: Int] = [:]
    private var rpnLSB: [Int: Int] = [:]
    private var lastTickCallback: Double = 0
    /// position 发布节流：调度仍 40Hz 保发声时机，
    /// 但 @Published 只 ~15fps 发——全 App 观察者
    /// （曲库/根容器/工坊…）不再被 40fps 全树重绘
    /// 烧电发热；播放头/进度环 15fps 肉眼仍顺。
    private var lastPositionPublish = Date.distantPast
    private var sleepDeadline: Date?
    private var wasPlayingBeforeInterruption = false
    private var remoteCommandsInstalled = false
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
        pendingAutoplay = autoplay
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
        // SF2 加载中取消起播意图：准备落定为暂停态，
        // 之后点播放指纹一致直接起播不重载。
        if pendingPlayAfterPrep {
            pendingPlayAfterPrep = false
            return
        }
        guard isPlaying else { return }
        position = currentPositionNow()
        anchorPosition = position
        isPlaying = false
        stopSound(keepPosition: true)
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
        if pendingPlayAfterPrep {
            pendingPlayAfterPrep = false
        } else if isPreparing {
            pendingAutoplay.toggle()
        } else {
            isPlaying ? pause() : play()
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
        let wasPlaying = isPlaying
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

    func next(auto: Bool = false) {
        guard !queue.isEmpty else { return }
        if auto, loopMode == .one, let track = currentTrack {
            loadInternal(track: track, autoplay: true, startAt: 0,
                         queueIndexOverride: queueIndex >= 0
                             ? queueIndex : nil)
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
            loadInternal(track: queue[nextIndex], autoplay: true,
                         startAt: 0, queueIndexOverride: nextIndex)
        } else if loopMode == .list || loopMode == .shuffle {
            loadInternal(track: queue[0], autoplay: true,
                         startAt: 0, queueIndexOverride: 0)
        } else {
            pause()
            seek(to: 0)
        }
    }

    func previous() {
        guard !queue.isEmpty else { return }
        if currentPositionNow() > 3 {
            seek(to: 0)
            return
        }
        // 当前曲已删（queueIndex=-1）时上一首落队列末尾，
        // 与下一首落队首对称，不落空。
        let prevIndex = queueIndex >= 0
            ? queueIndex - 1 : queue.count - 1
        if queue.indices.contains(prevIndex) {
            loadInternal(track: queue[prevIndex], autoplay: true,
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
        soundFontID = id
        UserDefaults.standard.set(id, forKey: "selectedSoundFont")
        if soundMode == .soundFont {
            rebuildAtCurrentPosition()
        }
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
        if soloChannels.contains(channel) {
            soloChannels.remove(channel)
        } else {
            soloChannels.insert(channel)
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
        let wasPlaying = isPlaying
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
            // 已备好且参数指纹一致：直接起播不重载
            if midiPlayer != nil,
               preparedSoundKey
                   == soundPrepKey(at: anchorPosition) {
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
        player.rate = rate
        player.play()
        isPlaying = true
        anchorDate = Date()
        startTimer()
        notifyTrackStartedOnce(track)
        updateNowPlaying()
    }

    /// SF2 准备参数指纹：任一参数变化指纹即变，
    /// 防拿旧参数备好的播放器冒充新参数起播。
    private func soundPrepKey(at startPosition: Double)
        -> String {
        let vols = channelVolumes.sorted { $0.key < $1.key }
            .map { "\($0.key):\($0.value)" }.joined(separator: ",")
        let pans = channelPans.sorted { $0.key < $1.key }
            .map { "\($0.key):\($0.value)" }.joined(separator: ",")
        let muted = effectiveMuted.sorted()
            .map(String.init).joined(separator: ",")
        return [currentTrack?.id ?? "",
                String(format: "%.3f", startPosition),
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
                              autoplayAfterPrep: Bool = false) {
        guard let parsed else { return }
        let chase = parsed.chaseState(atSeconds: startPosition)
        liveControllers = chase.controllers
        livePrograms = chase.programs
        bendRanges = chase.bendRanges
        pedalDown = [:]
        pedalHeld = [:]
        // RPN 选择寄存器不跨 seek 残留，免 seek 后
        // CC6/38 被误当弯音范围写入。
        rpnMSB = [:]
        rpnLSB = [:]
        // 通道音色显示与 chase 对齐：seek 回去后不留
        // 未来 program 的假状态（试听音色亦随之正确）。
        for info in parsed.channels {
            channelPrograms[info.channel] =
                chase.programs[info.channel] ?? info.program
        }
        for (channel, cc) in chase.controllers {
            pedalDown[channel] = (cc[64] ?? 0) >= 64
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
            let options = CoreParsedMIDI.CoreRenderOptions(
                mutedChannels: effectiveMuted,
                transpose: transpose,
                channelVolumes: channelVolumes,
                channelPans: channelPans,
                masterVolume: masterVolume,
                startSeconds: startPosition,
                // 与上面同一份 chase，render 内不重扫
                precomputedChase: chase)
            let bankURL = CoreSoundFontLocator.url(forID: soundFontID)
            let builtinURL = CoreSoundFontLocator.builtinURL()
            let requestedID = soundFontID
            let key = soundPrepKey(at: startPosition)
            // 异步准备：renderSMF 烘焙 + AVMIDIPlayer
            // 整库加载 + prepareToPlay 全在后台，主线程
            // 只接管成品。代际防过期结果接管（切歌/
            // seek/换参数后旧准备完成直接丢弃）。
            soundPrepGeneration += 1
            let generation = soundPrepGeneration
            pendingPlayAfterPrep = autoplayAfterPrep
            isLoadingSoundFont = true
            midiPlayer = nil
            preparedSoundKey = nil
            let parsedCopy = parsed
            DispatchQueue.global(qos: .userInitiated).async {
                let data = parsedCopy.renderSMF(options: options)
                var player = try? AVMIDIPlayer(
                    data: data, soundBankURL: bankURL)
                var usedFallback = false
                if player == nil, bankURL != builtinURL {
                    // 选中库真加载失败：回退内置库出声，
                    // 主线程回退选中并明说，不留「显示
                    // 已选却无声/未选用」矛盾状态。未下载
                    // 目录库 locator 本就回退内置，不进此路。
                    player = try? AVMIDIPlayer(
                        data: data, soundBankURL: builtinURL)
                    usedFallback = player != nil
                }
                player?.prepareToPlay()
                let ready = player
                DispatchQueue.main.async { [weak self] in
                    Task { @MainActor [weak self] in
                        self?.finishSoundFontPrep(
                            generation: generation,
                            player: ready,
                            usedFallback: usedFallback,
                            requestedID: requestedID,
                            key: key,
                            startPosition: startPosition)
                    }
                }
            }
        } else {
            // 切音符盒：作废在途 SF2 准备
            soundPrepGeneration += 1
            pendingPlayAfterPrep = false
            isLoadingSoundFont = false
            preparedSoundKey = nil
            midiPlayer = nil
            // 长音补触发（暂停 seek 时不发声，play 时由
            // beginPlayback 再次 prepare 触发）
            if retrigger {
                retriggerActiveNotes(at: startPosition)
            }
        }
    }

    /// SF2 后台准备完成（主线程接管）：过期丢弃；
    /// 双库皆失败切回音符盒明说；登记起播意图则
    /// 立即起播，否则落备好暂停态。
    private func finishSoundFontPrep(
        generation: Int, player: AVMIDIPlayer?,
        usedFallback: Bool, requestedID: String,
        key: String, startPosition: Double) {
        guard generation == soundPrepGeneration else { return }
        isLoadingSoundFont = false
        if usedFallback {
            soundFontID = CoreSoundFontLocator.builtinID
            UserDefaults.standard.set(
                soundFontID, forKey: "selectedSoundFont")
            errorMessage = "音色库「\(requestedID)」无法加载，"
                + "已回退 TimGM6mb。"
        }
        guard let player else {
            preparedSoundKey = nil
            midiPlayer = nil
            errorMessage = "音色库加载失败，已切回音符盒"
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
        midiPlayer = player
        preparedSoundKey = key
        if pendingPlayAfterPrep {
            pendingPlayAfterPrep = false
            anchorPosition = startPosition
            position = startPosition
            startPreparedSoundFont()
        }
    }

    private func retriggerActiveNotes(at startPosition: Double) {
        guard let parsed else { return }
        let muted = effectiveMuted
        for note in parsed.activeNotes(atSeconds: startPosition)
        where !muted.contains(note.channel)
            // 恰在落点开始的音由事件流触发，补触发会双响。
            && note.start < startPosition - 0.0005 {
            let pitch = note.channel == 9
                ? note.pitch
                : min(127, max(0, note.pitch + transpose))
            synth.noteOn(
                channel: note.channel, pitch: pitch,
                velocity: note.velocity,
                instrument: instrument(channel: note.channel,
                                       pitch: note.pitch))
            // note-off 由事件流在原结束点处理（游标已越过
            // note-on，note-off 事件仍在前方）
        }
    }

    private func instrument(channel: Int,
                            pitch: Int) -> CoreNBInstrument {
        if channel == 9 {
            return CoreNBInstrument.drum(pitch: pitch)
        }
        return CoreNBInstrument.fromProgram(
            livePrograms[channel] ?? channelPrograms[channel] ?? 0)
    }

    /// (v/127)^1.6 查表：CC7/11 密集事件逐个免两次 pow。
    private static let ccGainTable: [Double] = (0...127).map {
        pow(Double($0) / 127.0, 1.6)
    }

    private func applyChannelGain(_ channel: Int) {
        // GM 增益曲线近似（平方律）：线性映射下
        // 低音量通道过响、动态被压扁
        let cc7 = Self.ccGainTable[
            min(127, max(0, liveControllers[channel]?[7] ?? 100))]
        let cc11 = Self.ccGainTable[
            min(127, max(0, liveControllers[channel]?[11] ?? 127))]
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
        pendingPlayAfterPrep = false
        isLoadingSoundFont = false
        preparedSoundKey = nil
        timer?.invalidate()
        timer = nil
        midiPlayer?.stop()
        midiPlayer = nil
        synth.stopAll()
        anchorDate = nil
        if !keepPosition { isPlaying = false }
    }

    func currentPositionNow() -> Double {
        guard isPlaying, let anchorDate else { return position }
        let elapsed = Date().timeIntervalSince(anchorDate)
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
        let now = currentPositionNow()
        // 节流发布（见 lastPositionPublish）；临近曲终
        // 强制发，进度不差最后一截。
        let wall = Date()
        if wall.timeIntervalSince(lastPositionPublish)
            >= 1.0 / 15.0 || now >= duration - 0.1 {
            lastPositionPublish = wall
            position = now
        }

        if let deadline = sleepDeadline {
            let remain = max(0, deadline.timeIntervalSinceNow)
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
            scheduleEvents(now: now, until: now + 0.12 * Double(rate))
        }
        if now - lastTickCallback >= 5, let track = currentTrack {
            lastTickCallback = now
            onPositionTick?(track, now)
        }
        if now >= duration - 0.03, duration > 0 {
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
    /// 提前量 120ms，事件按曲目时间触发（rate 由锚点推进
    /// 吸收，调度窗口随 rate 缩放）。
    private func scheduleEvents(now: Double, until horizon: Double) {
        guard let parsed else { return }
        // 精确调度基准：事件提前入队但带延迟到点发声
        // （旧版提前 120ms 立即发声，节奏糊/和弦散）；
        // now 由 tick 传入，不重复取时钟。
        let rateDiv = max(0.25, Double(rate))
        let muted = effectiveMuted
        while eventIndex < parsed.events.count {
            let event = parsed.events[eventIndex]
            if event.time > horizon { break }
            eventIndex += 1
            let channel = event.channel
            switch event.kind {
            case 0x90 where event.data2 > 0:
                if muted.contains(channel) { continue }
                let pitch = channel == 9
                    ? Int(event.data1)
                    : min(127, max(0, Int(event.data1) + transpose))
                pedalHeld[channel]?.remove(pitch)
                synth.noteOn(
                    channel: channel, pitch: pitch,
                    velocity: Int(event.data2),
                    instrument: instrument(channel: channel,
                                           pitch: Int(event.data1)),
                    delaySeconds: max(
                        0, (event.time - now) / rateDiv))
            case 0x80, 0x90:
                let pitch = channel == 9
                    ? Int(event.data1)
                    : min(127, max(0, Int(event.data1) + transpose))
                if pedalDown[channel] == true {
                    pedalHeld[channel, default: []].insert(pitch)
                } else {
                    synth.noteOff(
                        channel: channel, pitch: pitch,
                        delaySeconds: max(
                            0, (event.time - now) / rateDiv))
                }
            case 0xC0:
                livePrograms[channel] = Int(event.data1)
                if channelPrograms[channel] != Int(event.data1) {
                    channelPrograms[channel] = Int(event.data1)
                }
            case 0xE0:
                let bend = Int(event.data1) | (Int(event.data2) << 7)
                let range = bendRanges[channel] ?? 2
                synth.setChannelBend(
                    channel,
                    semitones: (Double(bend) - 8192) / 8192 * range)
            case 0xB0:
                handleController(channel: channel,
                                 controller: Int(event.data1),
                                 value: Int(event.data2))
            default:
                break
            }
        }
        scheduledUntil = horizon
    }

    private func handleController(channel: Int, controller: Int,
                                  value: Int) {
        liveControllers[channel, default: [:]][controller] = value
        switch controller {
        case 7, 11:
            applyChannelGain(channel)
        case 10:
            if channelPans[channel] == nil {
                synth.setChannelPan(channel,
                                    Double(value) / 63.5 - 1)
            }
        case 64:
            let down = value >= 64
            pedalDown[channel] = down
            if !down, let held = pedalHeld[channel] {
                for pitch in held {
                    synth.noteOff(channel: channel, pitch: pitch)
                }
                pedalHeld[channel] = []
            }
        case 101:
            rpnMSB[channel] = value
        case 100:
            rpnLSB[channel] = value
        case 6 where rpnMSB[channel] == 0 && rpnLSB[channel] == 0:
            bendRanges[channel] = Double(value)
                + Double(liveControllers[channel]?[38] ?? 0) / 100
        case 38 where rpnMSB[channel] == 0 && rpnLSB[channel] == 0:
            let coarse = Int(bendRanges[channel] ?? 2)
            bendRanges[channel] = Double(coarse) + Double(value) / 100
        case 120, 123:
            synth.stopChannel(channel)
            pedalHeld[channel] = []
            pedalDown[channel] = false
        case 121:
            liveControllers[channel] = [:]
            synth.setChannelBend(channel, semitones: 0)
            applyChannelGain(channel)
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
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: CoreTitleFormatter.title(
                for: track, aliases: aliases, unnamed: [:]),
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime:
                currentPositionNow(),
            MPNowPlayingInfoPropertyPlaybackRate:
                isPlaying ? Double(rate) : 0,
        ]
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
