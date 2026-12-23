import AVFoundation
import Foundation
import MediaPlayer
import QuartzCore
import UIKit

enum LoopMode: String, CaseIterable, Identifiable {
    case list, single, shuffle
    var id: String { rawValue }
    var label: String {
        switch self {
        case .list: return "列表循环"
        case .single: return "单曲循环"
        case .shuffle: return "随机播放"
        }
    }
    var icon: String {
        switch self {
        case .list: return "repeat"
        case .single: return "repeat.1"
        case .shuffle: return "shuffle"
        }
    }
    var next: LoopMode {
        switch self {
        case .list: return .single
        case .single: return .shuffle
        case .shuffle: return .list
        }
    }
}

/// 播放引擎：真实乐器走 AVMIDIPlayer + sf2（变换靠重建数据 + 状态 chase），
/// 音符盒走自研调度器 + NoteBlockSynth。两条后端共用一套状态机。
///
/// 音频重复/渐弱排查结论（逐项）：
/// - generation 代次：每次重建/停止/暂停递增，旧 AVMIDIPlayer 完成回调
///   按代次作废，seek/AB/切歌后旧回调不会误触发切歌或重播；
/// - 换播放器前先 stop 旧的，chase 长音只在新播放器响一份，不叠加；
/// - 暂停不复用旧播放器续播（stop 后控制器状态不可知），恢复时按
///   暂停点重建并 chase program/CC/踏板/弯音；
/// - 切片注入 CC121 复位 + CC7/11/10/64/91/93 快照，上一段表情淡出/
///   踏板/音量残留不带到下一段（渐弱/没声根源）；
/// - 音符盒调度指针单调前进，seek/AB/循环时停全部声部并二分重置指针，
///   同通道同音高先停旧声部，不重复叠加；
/// - 音符盒主增益固定不随声部数回退，密集段不渐弱；
/// - 位置由统一锚点时钟推算不累加，长曲不漂移（多组共用锚点，
///   渲染准备期间冻结在起点）；
/// - AB 回跳有重入锁；M/S/音量/移调/切音色/切库统一保留位置重建；
/// - 多音色（26.3.5）：每轨可单独指定音符盒或某套 SF2 库，缺省跟随
///   全局（soundMode + 全局选中库）。按有效音色分组：每个 SF2 库一个
///   AVMIDIPlayer（renderData 静音非本组通道），音符盒组走调度器只播
///   本组通道；多组共用锚点时钟、rate 同步，seek/AB/暂停/切歌全部组
///   一起停/重建，generation 防旧回调，handleFinished 每代只触发一次；
/// - 当前曲目有效音色中不同 SF2 库最多 3 套，超限拒绝并保持原状态。
@MainActor
final class PlayerEngine: ObservableObject {
    @Published private(set) var currentSong: Song?
    @Published private(set) var parsed: ParsedMIDI?
    @Published private(set) var isPlaying = false
    /// 真实乐器渲染中（renderData 已移出主线程，期间进度冻结在起点）
    @Published private(set) var isPreparing = false
    @Published private(set) var position: Double = 0
    @Published private(set) var duration: Double = 0
    @Published var errorMessage: String?
    @Published private(set) var rate: Float = 1.0 {
        didSet { UserDefaults.standard.set(rate, forKey: "rate") }
    }
    @Published var loopMode: LoopMode = .list {
        didSet { UserDefaults.standard.set(loopMode.rawValue, forKey: "loopMode") }
    }
    @Published var soundMode: SoundMode = .noteBlock {
        didSet { UserDefaults.standard.set(soundMode.rawValue, forKey: "soundMode") }
    }
    @Published private(set) var transpose: Int = 0 {
        didSet { UserDefaults.standard.set(transpose, forKey: "transpose") }
    }
    /// 音量下限统一口径（同步安卓 MIN_VOLUME）：推子/引擎钳制/
    /// 落盘全部最低 0.05，真静音走 M 静音键，不靠推子归零。
    static let minVolume: Float = 0.05

    @Published private(set) var masterVolume: Float = 1 {
        didSet {
            // 落盘下限（同步安卓自愈口径）：0/非有限不写进
            // 持久化，重启恢复 80% 而非全静音；其余钳到 0.05
            let persisted = (!masterVolume.isFinite
                             || masterVolume <= 0.001)
                ? Float(0.8) : min(1, max(Self.minVolume, masterVolume))
            UserDefaults.standard.set(persisted, forKey: "masterVolume")
        }
    }
    @Published var showLyrics: Bool = true {
        didSet { UserDefaults.standard.set(showLyrics, forKey: "showLyrics") }
    }
    @Published private(set) var mutedChannels: Set<Int> = []
    @Published private(set) var soloChannels: Set<Int> = []
    @Published private(set) var channelVolumes: [Int: Float] = [:]
    @Published private(set) var channelPans: [Int: Float] = [:]
    /// 每轨音色（通道 -> "noteblock" 或音色库 id），缺省（无此键）
    /// = 跟随全局。切歌 load 清空，不跨曲目残留。
    @Published private(set) var channelTimbres: [Int: String] = [:]
    @Published var selectedChannel: Int = 0
    @Published private(set) var abA: Double?
    @Published private(set) var abB: Double?
    /// 睡眠定时剩余秒数（只在播放时递减），nil = 未开。
    @Published private(set) var sleepRemaining: Double?
    /// 练习提速：AB 循环每跳一圈倍速 +0.05，上限 1.5。
    @Published var practiceSpeedUp: Bool = false {
        didSet { UserDefaults.standard.set(practiceSpeedUp, forKey: "practiceSpeedUp") }
    }

    var onTrackEnded: (() -> Void)?
    var onNext: (() -> Void)?
    var onPrevious: (() -> Void)?
    /// 按音色库 id 取文件地址（内置库解析包内文件、已导入库取应用区）。
    var soundFontURLProvider: ((String) -> URL?)?
    /// 全局选中音色库 id（SoundFontStore.selectedID）。
    var globalSoundFontIDProvider: (() -> String)?
    /// 音色库 id 是否存在（删库后旧 id 返回 false，指定时拒绝）。
    var soundFontExistsProvider: ((String) -> Bool)?
    /// 音色库显示名（失败文案用）。
    var soundFontNameProvider: ((String) -> String?)?
    /// 该库是否为按需下载库且未下载（全局回退 / 选用拦截用）。
    var soundFontNeedsDownloadProvider: ((String) -> Bool)?
    /// 触发某库下载（每轨菜单点未下载库时）；返回是否已处理。
    var soundFontDownloadHandler: ((String) -> Bool)?

    /// 音符盒音色 id（channelTimbres / 全局预设共用）。
    static let noteBlockTimbreID = "noteblock"
    /// 同时最多加载的 SF2 音色库套数（当前曲目有效音色口径）。
    static let maxSoundFontCount = 3

    static let speeds: [Float] = [0.5, 0.75, 1.0, 1.25, 1.5]

    /// SF2 组播放器：音色库 id -> AVMIDIPlayer（每库一个实例）。
    private var players: [String: AVMIDIPlayer] = [:]
    private var auditionPlayer: AVMIDIPlayer?
    /// 锚点时钟是否已开始走（真实组渲染期间冻结在起点）。
    private var playbackStarted = false
    /// 已处理完的播放代次：多组完成回调 + tick 只触发一次 handleFinished。
    private var finishedGeneration = -1
    /// 已校验可加载的音色库 id（避免每次切换都重载大库校验）。
    /// id -> 文件指纹（大小-修改时间），同 id 文件被覆盖坏库不放行
    private var validatedSoundFonts: [String: String] = [:]
    /// 上次真正生效的全局音色 id。导入 SF2 时 store 已先选中
    /// 导入库，globalTimbreID 随之变化，靠它区分「已生效」与
    /// 「刚被外部改选中待校验」，防 applyGlobalTimbre 早退绕过
    /// 3 套上限 / 可加载校验 / 重建。
    private var lastAppliedGlobalTimbreID: String?
    /// 当前真正发声后端的音色快照：双缓冲重建期间旧后端继续
    /// 播放，音符盒调度按快照走，新后端就绪切换时才更新，
    /// 防重建窗口内新旧组叠声或断声。
    private var soundingChannelTimbres: [Int: String] = [:]
    private var soundingGlobalTimbreID = PlayerEngine.noteBlockTimbreID
    private let synth = NoteBlockSynth()
    private var timer: Timer?
    private var generation = 0
    private var abJumping = false
    private var rebuildWork: DispatchWorkItem?
    /// 渲染单飞句柄：新一轮取消旧轮，过期渲染不再无界并发
    private var renderTask: Task<Void, Never>?
    private var rebuildDebounceWork: DispatchWorkItem?
    private var loadGeneration = 0
    private var observerTokens: [NSObjectProtocol] = []
    private var lastNowPlayingUpdate: Double = -10
    private var lastPositionPublish: Double = 0
    private var lastResumeSave: Double = 0
    private var wasPlayingBeforeInterruption = false
    private var lastTickWall: Double = 0
    /// 最近解析缓存（切歌来回不重解析卡主线程）；带文件
    /// 修改时间 + 大小，同路径文件被替换/重导入时自动失效，
    /// 不拿旧解析播新文件。
    private var parsedCache: [String: (mtime: Date, size: Int,
                                       parsed: ParsedMIDI)] = [:]

    private var anchorTime: Double = 0
    private var anchorPosition: Double = 0
    private var nextNoteIndex = 0
    /// 音符盒提前调度窗口（秒）：音符提前排进音频时钟，
    /// 主线程抖动不传导为发声迟到；seek/暂停 stopAll 取消
    /// 已排未响的 buffer，不残留。
    private static let noteBlockLookahead = 0.10
    private var nextControlIndex = 0
    private var nextProgramIndex = 0
    private var nbProgram: [Int: Int] = [:]
    private var nbCCGain: [Int: Float] = [:]
    private var nbCC7: [Int: Int] = [:]
    private var nbCC11: [Int: Int] = [:]
    private var nbCC10: [Int: Int] = [:] // 原曲声像（旧版音符盒忽略）

    init() {
        let defaults = UserDefaults.standard
        if let raw = defaults.string(forKey: "loopMode"),
           let mode = LoopMode(rawValue: raw) { loopMode = mode }
        if let raw = defaults.string(forKey: "soundMode"),
           let mode = SoundMode(rawValue: raw) { soundMode = mode }
        transpose = min(12, max(-12, defaults.integer(forKey: "transpose")))
        let savedRate = defaults.float(forKey: "rate")
        // 练习提速会产生 0.55 这类非档位倍速，恢复时按区间接受
        if savedRate >= 0.5, savedRate <= 1.5 { rate = savedRate }
        practiceSpeedUp = defaults.bool(forKey: "practiceSpeedUp")
        // 主音量自愈（26.3.8 同步安卓）：持久化为 0/非有限时
        // 双模式全静音，启动恢复 80%；会话内静音不跨重启保留
        let savedVolume = (defaults.object(forKey: "masterVolume")
            as? Float) ?? 1
        masterVolume = (!savedVolume.isFinite || savedVolume <= 0.001)
            ? 0.8 : min(1, max(Self.minVolume, savedVolume))
        if masterVolume != savedVolume {
            defaults.set(masterVolume, forKey: "masterVolume")
        }
        showLyrics = defaults.object(forKey: "showLyrics") as? Bool ?? true
        configureAudioSession()
        configureRemoteCommands()
        synth.onError = { [weak self] message in
            self?.errorMessage = message
        }
        observerTokens.append(NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil, queue: .main) { [weak self] note in
            guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: raw)
            else { return }
            let optionsRaw = note.userInfo?[
                AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            Task { @MainActor in
                guard let self else { return }
                switch type {
                case .began:
                    self.wasPlayingBeforeInterruption = self.isPlaying
                    self.pause(userInitiated: false)
                case .ended:
                    // 旧版只处理 began：来电/闹钟后永不自动恢复
                    let options = AVAudioSession.InterruptionOptions(
                        rawValue: optionsRaw)
                    if self.wasPlayingBeforeInterruption,
                       options.contains(.shouldResume) {
                        self.play()
                    }
                    self.wasPlayingBeforeInterruption = false
                @unknown default:
                    break
                }
            }
        })
        // 媒体服务重置：旧播放器/引擎全部失效，重建会话与后端，
        // 播放中则从当前位置恢复，不再假播放无声
        observerTokens.append(NotificationCenter.default.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification,
            object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                let wasPlaying = self.isPlaying
                let resumeAt = self.currentPositionNow()
                self.validatedSoundFonts = [:]
                self.synth.resetAfterMediaServicesReset()
                self.configureAudioSession()
                self.stopBackends()
                self.isPlaying = false
                if wasPlaying, self.parsed != nil {
                    self.startPlayback(from: resumeAt)
                } else if self.parsed != nil {
                    self.preparePaused(at: resumeAt)
                }
            }
        })
        observerTokens.append(NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.parsedCache.removeAll() }
        })
        // 耳机拔出/蓝牙断开：暂停，避免外放惊吓（系统惯例）
        observerTokens.append(NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil, queue: .main) { [weak self] note in
            guard let raw = note.userInfo?[
                    AVAudioSessionRouteChangeReasonKey] as? UInt,
                  AVAudioSession.RouteChangeReason(rawValue: raw)
                    == .oldDeviceUnavailable else { return }
            Task { @MainActor in self?.pause() }
        })
    }

    deinit {
        for token in observerTokens {
            NotificationCenter.default.removeObserver(token)
        }
        renderTask?.cancel()
        rebuildWork?.cancel()
        timer?.invalidate()
    }

    var effectiveMuted: Set<Int> {
        guard let parsed else { return mutedChannels }
        var result = mutedChannels
        if !soloChannels.isEmpty {
            for info in parsed.channels where !soloChannels.contains(info.channel) {
                result.insert(info.channel)
            }
        }
        return result
    }

    func channelVolume(_ channel: Int) -> Float { channelVolumes[channel] ?? 1 }
    func channelPan(_ channel: Int) -> Float { channelPans[channel] ?? 0 }
    var bpm: Double { parsed?.bpm(atSeconds: position) ?? 120 }
    var barBeat: (bar: Int, beat: Int) {
        parsed?.barBeat(atSeconds: position) ?? (1, 1)
    }
    var barBeatTick: (bar: Int, beat: Int, tick: Int) {
        parsed?.barBeatTick(atSeconds: position) ?? (1, 1, 1)
    }

    // MARK: - 加载

    func load(song: Song, autoplay: Bool) {
        // 切歌前存上一首断点
        if let prev = currentSong, prev.id != song.id {
            PlaybackMemory.shared.saveResume(
                id: prev.id, position: currentPositionNow(),
                duration: duration)
        }
        loadGeneration += 1
        let loadGen = loadGeneration
        let fileValues = try? song.url.resourceValues(
            forKeys: [.contentModificationDateKey, .fileSizeKey])
        let fileMtime = fileValues?.contentModificationDate
            ?? .distantPast
        let fileSize = fileValues?.fileSize ?? -1
        if let cached = parsedCache[song.id],
           cached.mtime == fileMtime, cached.size == fileSize {
            applyLoaded(song: song, parsedMIDI: cached.parsed,
                        autoplay: autoplay)
            return
        }
        // 读文件+解析放后台（旧版主线程同步，大 MIDI 点歌冻结）；
        // 先停旧后端，代次防连点切歌旧解析覆盖新曲
        stopBackends()
        isPlaying = false
        isPreparing = true
        let url = song.url
        Task.detached(priority: .userInitiated) { [weak self] in
            let result: Result<ParsedMIDI, Error>
            do {
                guard fileSize >= 0,
                      fileSize <= ParsedMIDI.maxFileBytes else {
                    throw MIDIParseError.tooLarge
                }
                result = .success(
                    try ParsedMIDI.parse(try Data(contentsOf: url)))
            } catch {
                result = .failure(error)
            }
            await MainActor.run {
                guard let self, loadGen == self.loadGeneration
                else { return }
                self.isPreparing = false
                switch result {
                case .success(let parsedMIDI):
                    if self.parsedCache.count >= 4,
                       let oldest = self.parsedCache.keys.first {
                        self.parsedCache.removeValue(forKey: oldest)
                    }
                    self.parsedCache[song.id] = (
                        mtime: fileMtime, size: fileSize,
                        parsed: parsedMIDI)
                    self.applyLoaded(song: song,
                                     parsedMIDI: parsedMIDI,
                                     autoplay: autoplay)
                case .failure(let error):
                    self.errorMessage = "打开失败："
                        + error.localizedDescription
                }
            }
        }
    }

    private func applyLoaded(song: Song, parsedMIDI: ParsedMIDI,
                             autoplay: Bool) {
        stopBackends()
        currentSong = song
        parsed = parsedMIDI
        duration = parsedMIDI.duration
        mutedChannels = []
        soloChannels = []
        channelVolumes = [:]
        channelPans = [:]
        // 每轨音色落盘恢复（该曲自己的指定）：通道不存在/
        // 库已删或未下载的条目丢弃并回写清洗；超上限整组
        // 回退跟随全局，不带病加载
        let savedTimbres = ChannelTimbreStore.load(songID: song.id)
        let validTimbres = savedTimbres.filter { channel, timbre in
            parsedMIDI.channels.contains { $0.channel == channel }
                && (timbre == Self.noteBlockTimbreID
                    || (!isAwaitingDownload(timbre)
                        && (soundFontExistsProvider?(timbre) ?? true)))
        }
        channelTimbres = loadedSoundFontCount(
            timbres: validTimbres, global: globalTimbreID())
            <= Self.maxSoundFontCount ? validTimbres : [:]
        if channelTimbres != savedTimbres {
            ChannelTimbreStore.save(
                songID: song.id, timbres: channelTimbres)
        }
        abA = nil
        abB = nil
        // 断点续播 + 最近播放
        let startAt = PlaybackMemory.shared.resumePosition(
            id: song.id, duration: parsedMIDI.duration)
        PlaybackMemory.shared.recordPlayed(song.id)
        position = startAt
        selectedChannel = parsedMIDI.channels.first?.channel ?? 0
        // 后台预热全曲唯一（乐器,音高）波形（首次出现顺序）：
        // 旧版只预热前 512 音符，中后段新音高在主线程现合成
        // 1.8~2.4s 波形，是播放中掉帧/音符迟到的直接来源。
        let programByChannel = Dictionary(
            uniqueKeysWithValues: parsedMIDI.channels.map {
                ($0.channel, $0.program)
            })
        var seenPrewarm: Set<String> = []
        var prewarmItems: [(NBInstrument, Int)] = []
        for note in parsedMIDI.notes {
            let instrument = note.channel == 9
                ? NBInstrument.forDrumPitch(note.pitch)
                : NBInstrument.forProgram(
                    programByChannel[note.channel] ?? 0)
            // 移调后的实际音高一并预热（±12 内当前移调值）
            let pitch = note.channel == 9
                ? note.pitch : note.pitch + transpose
            guard (0...127).contains(pitch) else { continue }
            if seenPrewarm.insert("\(instrument.rawValue)-\(pitch)").inserted {
                prewarmItems.append((instrument, pitch))
            }
            if prewarmItems.count >= 640 { break }
        }
        synth.prewarm(prewarmItems)
        if parsedMIDI.duration <= 0 {
            // 无音符/零时长：明确提示，不进入永不结束的假播放
            isPlaying = false
            errorMessage = "这首 MIDI 没有可播放的音符"
            updateNowPlaying()
        } else if autoplay {
            startPlayback(from: startAt)
        } else {
            isPlaying = false
            preparePaused(at: startAt)
            updateNowPlaying()
        }
    }

    func stopAndClear() {
        stopBackends()
        currentSong = nil
        parsed = nil
        channelTimbres = [:]
        isPlaying = false
        position = 0
        duration = 0
        abA = nil
        abB = nil
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        try? AVAudioSession.sharedInstance().setActive(
            false, options: .notifyOthersOnDeactivation)
    }

    private func stopBackends() {
        generation += 1
        renderTask?.cancel()
        renderTask = nil
        rebuildDebounceWork?.cancel()
        rebuildDebounceWork = nil
        isPreparing = false
        lastTickWall = 0
        rebuildWork?.cancel()
        for groupPlayer in players.values { groupPlayer.stop() }
        players = [:]
        playbackStarted = false
        auditionPlayer?.stop()
        auditionPlayer = nil
        synth.stopAll()
        soundingChannelTimbres = [:]
        soundingGlobalTimbreID = Self.noteBlockTimbreID
        stopTimer()
    }

    // MARK: - 播放控制

    func play() {
        guard parsed != nil else { return }
        startPlayback(from: position >= duration - 0.1 && duration > 0
                      ? (abA ?? 0) : position)
    }

    func pause() { pause(userInitiated: true) }

    private func pause(userInitiated: Bool) {
        // 中断期间手动暂停：清自动恢复标记，ended 不再强行恢复
        if userInitiated { wasPlayingBeforeInterruption = false }
        guard isPlaying else { return }
        position = currentPositionNow()
        if let song = currentSong {
            PlaybackMemory.shared.saveResume(
                id: song.id, position: position, duration: duration)
        }
        stopBackends()
        isPlaying = false
        preparePaused(at: position)
        updateNowPlaying()
    }

    func togglePlay() { isPlaying ? pause() : play() }

    func stopPlayback() {
        guard parsed != nil else { return }
        stopBackends()
        isPlaying = false
        position = 0
        if let song = currentSong {
            PlaybackMemory.shared.saveResume(
                id: song.id, position: 0, duration: duration)
        }
        preparePaused(at: 0)
        updateNowPlaying()
    }

    func seek(to time: Double) {
        guard parsed != nil, time.isFinite else { return }
        let target = min(max(0, time), max(0, duration - 0.05))
        if let song = currentSong {
            PlaybackMemory.shared.saveResume(
                id: song.id, position: target, duration: duration)
        }
        if isPlaying {
            startPlayback(from: target)
        } else {
            stopBackends()
            position = target
            preparePaused(at: target)
            updateNowPlaying()
        }
    }

    func seekBy(_ delta: Double) {
        // 用锚点实时位置：position 只 20fps 发布，连按快进/
        // 快退会从旧快照起算、步进被吞（同安卓 positionNow）。
        seek(to: currentPositionNow() + delta)
    }

    private func startPlayback(from start: Double) {
        guard parsed != nil else { return }
        stopBackends()
        generation += 1
        let gen = generation
        position = start
        anchorPosition = start
        anchorTime = CACurrentMediaTime()
        do {
            try AVAudioSession.sharedInstance().setActive(true)
        } catch {
            // 会话激活失败不进播放态（旧版位置走、永无声、不自愈）
            isPlaying = false
            playbackStarted = false
            errorMessage = "音频会话激活失败，未开始播放："
                + error.localizedDescription
            updateNowPlaying()
            return
        }
        let groups = timbreGroups()
        if groups.soundFontChannels.isEmpty {
            // 纯音符盒：锚点立即开始走
            beginPlayback(generation: gen, startAt: start, newPlayers: [:])
        } else {
            // renderData 全曲重建移出主线程：旧版同步渲染，
            // 大 MIDI 点播放/seek/静音全卡主线程数秒（卡顿/无响应）。
            // 渲染期间锚点冻结在起点，各组就绪后统一锚点同时开播。
            isPlaying = true
            isPreparing = true
            startTimer()
            makeRealPlayersAsync(startAt: start, groups: groups) {
                [weak self] result in
                guard let self, gen == self.generation else { return }
                self.isPreparing = false
                switch result {
                case .success(let newPlayers):
                    guard self.isPlaying else {
                        for groupPlayer in newPlayers.values {
                            groupPlayer.stop()
                        }
                        return
                    }
                    self.beginPlayback(generation: gen, startAt: start,
                                       newPlayers: newPlayers)
                case .failure(let error):
                    self.isPlaying = false
                    self.playbackStarted = false
                    self.stopTimer()
                    self.errorMessage = "播放失败：\(error.localizedDescription)（位置已保留，可切音符盒继续）"
                    self.updateNowPlaying()
                }
            }
        }
        updateNowPlaying()
    }

    /// 各组统一开播：同一锚点、同一 rate；音符盒调度器与 SF2
    /// 播放器在同一时刻启动，长曲靠锚点时钟不漂移。
    private func beginPlayback(generation gen: Int, startAt start: Double,
                               newPlayers: [String: AVMIDIPlayer]) {
        players = newPlayers
        soundingChannelTimbres = channelTimbres
        soundingGlobalTimbreID = globalTimbreID()
        lastAppliedGlobalTimbreID = soundingGlobalTimbreID
        resetNoteBlockScheduler(at: start, retriggerSpanning: true)
        anchorPosition = start
        anchorTime = CACurrentMediaTime()
        playbackStarted = true
        isPlaying = true
        for groupPlayer in players.values {
            groupPlayer.rate = rate
            groupPlayer.play { [weak self] in
                Task { @MainActor in
                    guard let self, gen == self.generation,
                          self.isPlaying else { return }
                    // 某组先播完不算整曲结束（尾部空白/组内最后事件
                    // 提前）：锚点位置接近曲末才处理，其余交给 tick
                    // 在 duration 处统一收尾，handleFinished 只触发一次。
                    guard self.duration <= 0
                        || self.currentPositionNow() >= self.duration - 1.0
                    else { return }
                    self.handleFinished()
                }
            }
        }
        startTimer()
        updateNowPlaying()
    }

    /// 暂停态准备播放器：新播放器建好才替换旧的；重建失败
    /// 保留旧播放器与位置并回滚调用方状态（rollback），
    /// 不出现「设置已改、播放器已空」的半成品状态。
    private func preparePaused(at start: Double,
                               rollback: (() -> Void)? = nil) {
        guard parsed != nil else { return }
        generation += 1
        let gen = generation
        rebuildWork?.cancel()
        rebuildWork = nil
        resetNoteBlockScheduler(at: start)
        anchorPosition = start
        anchorTime = CACurrentMediaTime()
        playbackStarted = false
        let groups = timbreGroups()
        if groups.soundFontChannels.isEmpty {
            for groupPlayer in players.values { groupPlayer.stop() }
            players = [:]
            soundingChannelTimbres = channelTimbres
            soundingGlobalTimbreID = globalTimbreID()
            lastAppliedGlobalTimbreID = soundingGlobalTimbreID
            return
        }
        makeRealPlayersAsync(startAt: start, groups: groups) {
            [weak self] result in
            guard let self, gen == self.generation, !self.isPlaying
            else { return }
            switch result {
            case .success(let newPlayers):
                for groupPlayer in self.players.values {
                    groupPlayer.stop()
                }
                self.players = newPlayers
                self.soundingChannelTimbres = self.channelTimbres
                self.soundingGlobalTimbreID = self.globalTimbreID()
                self.lastAppliedGlobalTimbreID =
                    self.soundingGlobalTimbreID
            case .failure(let error):
                if let rollback {
                    rollback()
                    self.errorMessage = "重建失败，已保留原音色与位置："
                        + error.localizedDescription
                } else {
                    self.errorMessage = "音色库加载失败："
                        + error.localizedDescription
                }
            }
        }
    }

    // MARK: - 多音色分组

    /// 按有效音色分组：音符盒通道集合 + 每套 SF2 库的通道集合。
    private struct TimbreGroups {
        var noteBlockChannels: Set<Int> = []
        var soundFontChannels: [String: Set<Int>] = [:]
    }

    /// 全局选中库 id（原始偏好，未做未下载回退）。
    private func rawGlobalSoundFontID() -> String {
        globalSoundFontIDProvider?() ?? SoundFontStore.fallbackID
    }

    /// 该库是否为按需下载库且未下载（接线未就绪时按目录库
    /// id + 文件解析兜底判断）。
    private func isAwaitingDownload(_ id: String) -> Bool {
        if let provider = soundFontNeedsDownloadProvider {
            return provider(id)
        }
        return (id == SoundFontStore.builtinID
                || id == SoundFontStore.fluidID)
            && soundFontURL(forID: id) == nil
    }

    /// 全局音色 id：音符盒模式为 "noteblock"，真实乐器为全局
    /// 选中库；选中库未下载时播放回退随包 TimGM6mb（保留偏好，
    /// 下载完成后自动生效），不播缺失文件。
    func globalTimbreID() -> String {
        guard soundMode != .noteBlock else {
            return Self.noteBlockTimbreID
        }
        let selected = rawGlobalSoundFontID()
        return isAwaitingDownload(selected)
            ? SoundFontStore.fallbackID : selected
    }

    /// 某通道的有效音色：单独指定优先，缺省跟随全局。
    func effectiveTimbre(for channel: Int) -> String {
        channelTimbres[channel] ?? globalTimbreID()
    }

    private func effectiveTimbre(for channel: Int,
                                 timbres: [Int: String],
                                 global: String) -> String {
        timbres[channel] ?? global
    }

    private func timbreGroups() -> TimbreGroups {
        var groups = TimbreGroups()
        guard let parsed else { return groups }
        let global = globalTimbreID()
        for info in parsed.channels {
            let timbre = effectiveTimbre(for: info.channel,
                                         timbres: channelTimbres,
                                         global: global)
            if timbre == Self.noteBlockTimbreID {
                groups.noteBlockChannels.insert(info.channel)
            } else {
                groups.soundFontChannels[timbre, default: []]
                    .insert(info.channel)
            }
        }
        return groups
    }

    /// 当前发声后端里是否有音符盒组（双缓冲重建期间按旧快照，
    /// 调度器继续播旧组直到新后端切换）。
    private var hasSoundingNoteBlockGroup: Bool {
        guard let parsed else { return false }
        return parsed.channels.contains {
            (soundingChannelTimbres[$0.channel]
                ?? soundingGlobalTimbreID) == Self.noteBlockTimbreID
        }
    }

    private var hasRealGroup: Bool {
        !timbreGroups().soundFontChannels.isEmpty
    }

    /// 当前曲目有效音色中不同 SF2 库套数（无曲目为 0，不拦全局切换；
    /// 切歌会清空每轨指定，加载后至多全局一套）。
    func loadedSoundFontCount(timbres: [Int: String]? = nil,
                              global: String? = nil) -> Int {
        guard let parsed else { return 0 }
        let effectiveTimbres = timbres ?? channelTimbres
        let effectiveGlobal = global ?? globalTimbreID()
        var ids: Set<String> = []
        for info in parsed.channels {
            let timbre = effectiveTimbre(for: info.channel,
                                         timbres: effectiveTimbres,
                                         global: effectiveGlobal)
            if timbre != Self.noteBlockTimbreID { ids.insert(timbre) }
        }
        return ids.count
    }

    private func validateSoundFontCap(timbres: [Int: String],
                                      global: String) -> Bool {
        guard loadedSoundFontCount(timbres: timbres, global: global)
                <= Self.maxSoundFontCount else {
            errorMessage = "同时最多加载 \(Self.maxSoundFontCount) 套音色库，"
                + "已保持原音色。请先把某轨改回跟随全局或音符盒，"
                + "再指定其他音色库。"
            return false
        }
        return true
    }

    /// 校验某套库文件存在且能被 AVMIDIPlayer 加载（小段试听数据，
    /// 不全曲渲染）；失败写 errorMessage，调用方保持原状态。
    @discardableResult
    func canLoadSoundFont(id: String, url: URL? = nil) -> Bool {
        let name = soundFontNameProvider?(id) ?? id
        // url 直传兜底冷启动 onOpenURL 先于 provider 接线的情况；
        // 先确认文件还在再看校验缓存，防删下载后缓存放行缺失文件
        guard let soundBank = url ?? soundFontURL(forID: id) else {
            errorMessage = isAwaitingDownload(id)
                ? "音色库「\(name)」尚未下载，请先在音色页下载后再选用，"
                    + "已保持原音色。"
                : "音色库「\(name)」文件缺失，已保持原音色。"
            return false
        }
        let values = try? soundBank.resourceValues(
            forKeys: [.fileSizeKey, .contentModificationDateKey])
        let fingerprint = "\(values?.fileSize ?? -1)-"
            + "\(values?.contentModificationDate?.timeIntervalSince1970 ?? 0)"
        if validatedSoundFonts[id] == fingerprint { return true }
        do {
            _ = try AVMIDIPlayer(
                data: Self.auditionData(pitch: 60, channel: 0, program: 0),
                soundBankURL: soundBank)
            validatedSoundFonts[id] = fingerprint
            return true
        } catch {
            errorMessage = "音色库「\(name)」加载失败，已保持原音色："
                + error.localizedDescription
            return false
        }
    }

    private func soundFontURL(forID id: String) -> URL? {
        if let provider = soundFontURLProvider {
            return provider(id)
        }
        // 接线未就绪时按目录库兜底：下载库取已下载文件
        // （未下载为 nil），随包库解析包内文件
        guard let builtin = SoundFontStore.builtinItems
            .first(where: { $0.id == id }) else { return nil }
        if builtin.isDownloadable {
            return builtin.isDownloaded ? builtin.url : nil
        }
        guard let resource = builtin.bundleResource else { return nil }
        return Bundle.main.url(
            forResource: (resource as NSString).deletingPathExtension,
            withExtension: (resource as NSString).pathExtension)
    }

    private func renderOptions(startAt start: Double,
                               muted: Set<Int>) -> RenderOptions? {
        guard let parsed else { return nil }
        return RenderOptions(
            mutedChannels: muted,
            transpose: transpose,
            channelVolumes: channelVolumes,
            channelPans: channelPans,
            masterVolume: masterVolume,
            startTick: parsed.tick(atSeconds: start))
    }

    /// 后台渲染各 SF2 组 + 主线程建播放器；每组 renderData 时
    /// mutedChannels = 非本组通道 ∪ 静音/独奏有效静音。
    /// 任一组音色库缺失直接抛错（不边播边弹错误框、不走系统默认音色）。
    private func makeRealPlayersAsync(
        startAt start: Double, groups: TimbreGroups,
        completion: @escaping @MainActor
            (Result<[String: AVMIDIPlayer], Error>) -> Void
    ) {
        guard let parsed else {
            completion(.failure(MIDIParseError.notMIDI))
            return
        }
        let muted = effectiveMuted
        var jobs: [(id: String, url: URL, options: RenderOptions)] = []
        for (id, channels) in groups.soundFontChannels {
            guard let soundBank = soundFontURL(forID: id) else {
                let name = soundFontNameProvider?(id) ?? id
                completion(.failure(NSError(
                    domain: "PlayerEngine", code: 1,
                    userInfo: [NSLocalizedDescriptionKey:
                        self.isAwaitingDownload(id)
                            ? "音色库「\(name)」尚未下载，请先在音色页下载"
                            : "音色库「\(name)」缺失，真实乐器无法发声"])))
                return
            }
            // 非本组通道（含无音符的通道）全部静音，只留本组发声
            let groupMuted = Set(0...15).subtracting(channels).union(muted)
            guard let options = renderOptions(startAt: start,
                                              muted: groupMuted)
            else {
                completion(.failure(MIDIParseError.notMIDI))
                return
            }
            jobs.append((id: id, url: soundBank, options: options))
        }
        let rate = rate
        let gen = generation
        renderTask?.cancel() // 单飞：新一轮取消旧轮
        renderTask = Task.detached(priority: .userInitiated) {
            var rendered: [(id: String, url: URL, data: Data)] = []
            for job in jobs {
                if Task.isCancelled { return }
                var options = job.options
                options.isCancelled = { Task.isCancelled }
                let data = parsed.renderData(options)
                if Task.isCancelled || data.isEmpty { return }
                rendered.append((id: job.id, url: job.url, data: data))
            }
            await MainActor.run {
                // 代次校验前移到建播放器之前：过期结果不再
                // 在主线程逐组建 AVMIDIPlayer+prepareToPlay
                guard gen == self.generation else { return }
                do {
                    var newPlayers: [String: AVMIDIPlayer] = [:]
                    for item in rendered {
                        let newPlayer = try AVMIDIPlayer(
                            data: item.data, soundBankURL: item.url)
                        newPlayer.prepareToPlay()
                        newPlayer.rate = rate
                        newPlayers[item.id] = newPlayer
                    }
                    completion(.success(newPlayers))
                } catch {
                    completion(.failure(error))
                }
            }
        }
    }

    private func handleFinished() {
        // 多组完成回调与 tick 可能同刻到达：每代只处理一次
        guard finishedGeneration != generation else { return }
        finishedGeneration = generation
        if let a = abA, abB != nil {
            startPlayback(from: a)
        } else if loopMode == .single {
            startPlayback(from: 0)
        } else {
            isPlaying = false
            playbackStarted = false
            for groupPlayer in players.values { groupPlayer.stop() }
            synth.stopAll()
            position = duration
            if let song = currentSong {
                PlaybackMemory.shared.saveResume(
                    id: song.id, position: duration, duration: duration)
            }
            stopTimer()
            updateNowPlaying()
            if onTrackEnded == nil {
                try? AVAudioSession.sharedInstance().setActive(
                    false, options: .notifyOthersOnDeactivation)
            }
            onTrackEnded?()
        }
    }

    /// 统一锚点位置：音符盒组与各 SF2 组共用同一时钟，
    /// 渲染准备期间冻结在起点，不累加、不漂移。
    private func currentPositionNow() -> Double {
        guard isPlaying, playbackStarted else { return position }
        let now = anchorPosition
            + (CACurrentMediaTime() - anchorTime) * Double(rate)
        return duration > 0 ? min(duration, now) : now
    }

    // MARK: - 定时器

    private func startTimer() {
        stopTimer()
        // 音符盒提前 100ms 排进音频时钟后，25ms tick 足够
        // （旧版到点触发需 15ms 且抖动直达发声）；纯 SF2 50ms
        let interval = hasSoundingNoteBlockGroup ? 0.025 : 0.05
        let t = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            // 主 RunLoop 定时器直接同步 tick，不再每 15ms 建 Task 积压补跑
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    private func tick() {
        guard isPlaying, parsed != nil else { return }
        let wall = CACurrentMediaTime()
        let wallDelta = lastTickWall > 0 ? wall - lastTickWall : 0
        lastTickWall = wall
        if let remaining = sleepRemaining, playbackStarted {
            // 按真实墙钟递减（旧版按标称间隔，主线程卡顿时漂移）
            let next = remaining - wallDelta
            if next <= 0 {
                sleepRemaining = nil
                pause()
                return
            }
            sleepRemaining = next
        }
        let now = currentPositionNow()
        // 音频调度保持 15ms 精度；position 发布降到 ~20fps，
        // 播放头/LCD/电平表足够流畅，避免整屏视图高频重绘卡顿
        if wall - lastPositionPublish >= 1.0 / 20.0 {
            lastPositionPublish = wall
            position = now
        }
        if playbackStarted, hasSoundingNoteBlockGroup {
            scheduleNoteBlockNotes(upTo: now + Self.noteBlockLookahead,
                                   songNow: now)
        }
        if let a = abA, let b = abB, b > a, now >= b - 0.03, !abJumping {
            abJumping = true
            practiceBump()
            startPlayback(from: a)
            abJumping = false
            return
        }
        if !isPreparing, playbackStarted, duration <= 0 {
            handleFinished()
            return
        }
        if !isPreparing, duration > 0, now >= duration - 0.02 {
            handleFinished()
            return
        }
        if wall - lastNowPlayingUpdate > 5 { updateNowPlaying() }
        // 断点每 5 秒落盘，杀进程/没电也不丢进度
        if wall - lastResumeSave >= 5, let song = currentSong {
            lastResumeSave = wall
            PlaybackMemory.shared.saveResume(
                id: song.id, position: now, duration: duration)
        }
    }

    // MARK: - 音符盒调度

    /// 重置音符盒调度器到 start：状态 chase（program/CC）后，
    /// retriggerSpanning 时补触发跨越 start 的长音
    /// （note.start < start < note.end、未静音、音符盒组），
    /// 按剩余时长发声——seek/恢复/重建不丢正在响的长音
    /// （SF2 组 renderData 已有同口径 chase）。暂停态准备
    /// （preparePaused）不补触发，避免暂停时误响。
    private func resetNoteBlockScheduler(at start: Double,
                                         retriggerSpanning: Bool = false) {
        guard let parsed else { return }
        synth.stopAll()
        var lo = 0
        var hi = parsed.notes.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if parsed.notes[mid].start < start { lo = mid + 1 } else { hi = mid }
        }
        nextNoteIndex = lo
        nbProgram = [:]
        for info in parsed.channels { nbProgram[info.channel] = info.program }
        nextProgramIndex = 0
        while nextProgramIndex < parsed.programEvents.count,
              parsed.programEvents[nextProgramIndex].time < start {
            let event = parsed.programEvents[nextProgramIndex]
            nbProgram[event.channel] = event.program
            nextProgramIndex += 1
        }
        nbCC7 = [:]
        nbCC11 = [:]
        nbCC10 = [:]
        nextControlIndex = 0
        while nextControlIndex < parsed.controlEvents.count,
              parsed.controlEvents[nextControlIndex].time < start {
            let event = parsed.controlEvents[nextControlIndex]
            if event.controller == 7 { nbCC7[event.channel] = event.value }
            if event.controller == 11 { nbCC11[event.channel] = event.value }
            if event.controller == 10 { nbCC10[event.channel] = event.value }
            nextControlIndex += 1
        }
        nbCCGain = [:]
        for info in parsed.channels {
            nbCCGain[info.channel] = Float(nbCC7[info.channel] ?? 100) / 127
                * Float(nbCC11[info.channel] ?? 127) / 127
        }
        guard retriggerSpanning else { return }
        // 跨越音符的 start 必在 (start - maxNoteDuration, start)，
        // 二分定位下界，避免长曲每次 seek 全表扫描
        let earliest = start - parsed.maxNoteDuration
        var spanLo = 0
        var spanHi = nextNoteIndex
        while spanLo < spanHi {
            let mid = (spanLo + spanHi) / 2
            if parsed.notes[mid].start <= earliest {
                spanLo = mid + 1
            } else {
                spanHi = mid
            }
        }
        let muted = effectiveMuted
        for index in spanLo..<nextNoteIndex {
            let note = parsed.notes[index]
            guard note.start < start, start < note.end,
                  !muted.contains(note.channel) else { continue }
            playNoteBlock(note, duration: (note.end - start) / Double(rate))
        }
    }

    /// 触发一个音符盒音（调度与长音补触发共用）：静音由调用方
    /// 过滤；此处过滤非音符盒组与移调越界（越界直接丢弃，
    /// 不钳到边界音高，同安卓口径）。
    private func playNoteBlock(_ note: MIDINote, duration: Double,
                               atHostSeconds: Double? = nil) {
        let isDrums = note.channel == 9
        let pitch = isDrums ? note.pitch : note.pitch + transpose
        guard (0...127).contains(pitch) else { return }
        if effectiveTimbre(for: note.channel,
                           timbres: soundingChannelTimbres,
                           global: soundingGlobalTimbreID)
            != Self.noteBlockTimbreID {
            return
        }
        let instrument = isDrums
            ? NBInstrument.forDrumPitch(note.pitch)
            : NBInstrument.forProgram(nbProgram[note.channel] ?? 0)
        // gain 只含力度×CC；通道用户音量/主音量走合成器缩放，
        // 拖动滑杆时正在响的声部实时跟随。力度走感知曲线
        // （旧版线性：弱音偏响、强弱对比被压平，细节糊）；
        // 声像 = 原曲 CC10 + 用户偏移（旧版忽略原曲声像，
        // 音符盒模式立体声定位全丢）。
        let velocityGain = pow(Float(note.velocity) / 127, 1.35)
        let gain = velocityGain * (nbCCGain[note.channel] ?? 0.79)
        let originalPan = Float(nbCC10[note.channel] ?? 64) / 63.5 - 1
        let pan = min(1, max(-1, originalPan + channelPan(note.channel)))
        synth.play(instrument: instrument, pitch: pitch,
                   velocity: note.velocity, gain: gain,
                   channel: note.channel,
                   pan: pan,
                   channelVolume: channelVolume(note.channel),
                   masterVolume: masterVolume,
                   noteDuration: duration,
                   atHostSeconds: atHostSeconds)
    }

    private func scheduleNoteBlockNotes(upTo horizon: Double,
                                        songNow: Double) {
        // 控制器/program 只追到当前时刻：提前窗口内的表情
        // 变化在音符真正发声前由后续 tick 追上，不提前生效
        let now = songNow
        guard let parsed else { return }
        while nextProgramIndex < parsed.programEvents.count,
              parsed.programEvents[nextProgramIndex].time <= now {
            let event = parsed.programEvents[nextProgramIndex]
            nbProgram[event.channel] = event.program
            nextProgramIndex += 1
        }
        while nextControlIndex < parsed.controlEvents.count,
              parsed.controlEvents[nextControlIndex].time <= now {
            let event = parsed.controlEvents[nextControlIndex]
            if event.controller == 7 {
                nbCC7[event.channel] = event.value
            } else if event.controller == 10 {
                nbCC10[event.channel] = event.value
            } else {
                nbCC11[event.channel] = event.value
            }
            nbCCGain[event.channel] = Float(nbCC7[event.channel] ?? 100) / 127
                * Float(nbCC11[event.channel] ?? 127) / 127
            nextControlIndex += 1
        }
        let muted = effectiveMuted
        // 按发声快照调度（playNoteBlock 内读 sounding 快照）：
        // 双缓冲重建期间旧组继续响，新指定在新后端切换后才
        // 生效，不叠声不断声
        // AB 区间内不预排 B 点之后的音符（回跳 stopAll 也会
        // 取消，这里源头不排，省声部占用）
        let limit = (abA != nil && abB != nil) ? min(horizon, abB!)
            : horizon
        while nextNoteIndex < parsed.notes.count,
              parsed.notes[nextNoteIndex].start <= limit {
            let note = parsed.notes[nextNoteIndex]
            nextNoteIndex += 1
            // 主线程卡顿后过期的音符不补播，避免一串音符同时爆响
            if note.start < now - 0.25 { continue }
            if muted.contains(note.channel) { continue }
            // 歌曲时刻 -> 墙钟发声时刻（锚点+rate 映射）
            let hostSeconds = anchorTime
                + (note.start - anchorPosition) / Double(max(rate, 0.1))
            playNoteBlock(note, duration: (note.end - note.start)
                              / Double(rate),
                          atHostSeconds: hostSeconds)
        }
    }

    // MARK: - 参数变更

    /// 参数变更后保留位置重建（双缓冲）：播放中旧后端继续响，
    /// 新播放器在后台渲染就绪后才切换；渲染失败保留旧播放
    /// 状态/位置并回滚调用方状态（rollback）+ 提示，不停播。
    /// 暂停态同样新播放器建好才替换旧的（preparePaused）。
    /// 防抖合并：连按静音/独奏/移调 120ms 内只重建最后一轮，
    /// 不再每一下都全曲重渲染（配合渲染单飞取消治无界并发）。
    private func rebuildPreservingState(rollback: (() -> Void)? = nil) {
        guard parsed != nil else { return }
        rebuildDebounceWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.rebuildNow(rollback: rollback)
        }
        rebuildDebounceWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12,
                                      execute: work)
    }

    private func rebuildNow(rollback: (() -> Void)? = nil) {
        guard parsed != nil else { return }
        if !isPlaying {
            preparePaused(at: position, rollback: rollback)
            return
        }
        let pos = currentPositionNow()
        let groups = timbreGroups()
        generation += 1
        let gen = generation
        rebuildWork?.cancel()
        rebuildWork = nil
        if groups.soundFontChannels.isEmpty {
            // 纯音符盒无异步渲染：立即切换，不存在失败窗口
            for groupPlayer in players.values { groupPlayer.stop() }
            isPreparing = false
            beginPlayback(generation: gen, startAt: pos, newPlayers: [:])
            return
        }
        isPreparing = true
        renderForRebuild(generation: gen, targetStart: pos,
                         attempt: 0, rollback: rollback)
    }

    /// 双缓冲渲染一轮：首轮渲染耗时明显时，按同等耗时预测
    /// 第二轮的切换点提前渲染，到点无缝切换（不回跳重复）；
    /// 失败保留旧后端继续播放。
    private func renderForRebuild(generation gen: Int,
                                  targetStart: Double, attempt: Int,
                                  rollback: (() -> Void)?) {
        let groups = timbreGroups()
        makeRealPlayersAsync(startAt: targetStart, groups: groups) {
            [weak self] result in
            guard let self, gen == self.generation, self.isPlaying
            else { return }
            switch result {
            case .failure(let error):
                self.isPreparing = false
                rollback?()
                self.errorMessage = "重建失败，已保留原播放与位置："
                    + error.localizedDescription + "（新设置未生效）"
            case .success(let newPlayers):
                let now = self.currentPositionNow()
                if self.duration > 0, now >= self.duration - 0.05 {
                    // 渲染期间旧后端已播到曲末：走正常收尾，
                    // 不把新播放器切回重建起点重复播放
                    for groupPlayer in newPlayers.values {
                        groupPlayer.stop()
                    }
                    self.isPreparing = false
                    self.handleFinished()
                    return
                }
                let elapsed = now - targetStart
                let limit = min(self.duration > 0 ? self.duration : now,
                                self.abB ?? .infinity)
                if attempt == 0, elapsed > 0.08,
                   now + elapsed < limit - 0.2 {
                    // 旧后端已前进 elapsed：预测下一轮同样耗时，
                    // 提前渲染到 now+elapsed，到点切换不重复不跳过
                    for groupPlayer in newPlayers.values {
                        groupPlayer.stop()
                    }
                    self.renderForRebuild(
                        generation: gen, targetStart: now + elapsed,
                        attempt: attempt + 1, rollback: rollback)
                    return
                }
                self.scheduleRebuildSwap(
                    generation: gen, targetStart: targetStart,
                    newPlayers: newPlayers)
            }
        }
    }

    /// 到切换点才换后端：提前就绪则等旧后端播到该位置；
    /// 迟到则立即切换（回跳量为迟到量，预测渲染下通常 <0.1s）。
    private func scheduleRebuildSwap(
        generation gen: Int, targetStart: Double,
        newPlayers: [String: AVMIDIPlayer]
    ) {
        let delay = (targetStart - currentPositionNow())
            / Double(max(rate, 0.1))
        guard delay > 0.03 else {
            performRebuildSwap(generation: gen, targetStart: targetStart,
                               newPlayers: newPlayers)
            return
        }
        let work = DispatchWorkItem { [weak self] in
            guard let self, gen == self.generation, self.isPlaying
            else { return }
            // 变速等导致还没到切换点：重新排期，不提前跳过
            self.scheduleRebuildSwap(generation: gen,
                                     targetStart: targetStart,
                                     newPlayers: newPlayers)
        }
        rebuildWork = work
        DispatchQueue.main.asyncAfter(
            deadline: .now() + delay, execute: work)
    }

    private func performRebuildSwap(
        generation gen: Int, targetStart: Double,
        newPlayers: [String: AVMIDIPlayer]
    ) {
        rebuildWork = nil
        isPreparing = false
        for groupPlayer in players.values { groupPlayer.stop() }
        beginPlayback(generation: gen, startAt: targetStart,
                      newPlayers: newPlayers)
    }

    // MARK: - 全局 / 每轨音色

    /// 预校验全局音色切换（预设 / 选库 / 切模式共用）：超 3 套上限
    /// 拒绝并写 errorMessage，调用方不得再改选中库，保持原状态。
    @discardableResult
    func validateGlobalTimbre(_ timbreID: String) -> Bool {
        validateSoundFontCap(timbres: channelTimbres, global: timbreID)
    }

    /// 一键预设 / 选库 / 导入后选中：整曲换全局音色，单独指定
    /// 过的轨不动。先校验上限与库可加载，全部通过才改选中库
    /// 与模式并重建；任一失败保持原状态。导入库已被 store
    /// 预选时靠 lastAppliedGlobalTimbreID 识别，不早退绕过校验，
    /// 失败回滚导入前选中。点未下载库只触发下载、不切换。
    @discardableResult
    func applyGlobalTimbre(_ timbreID: String,
                           store: SoundFontStore) -> Bool {
        let rawGlobal = soundMode == .noteBlock
            ? Self.noteBlockTimbreID : rawGlobalSoundFontID()
        if timbreID == lastAppliedGlobalTimbreID,
           timbreID == globalTimbreID(), timbreID == rawGlobal {
            return true
        }
        if timbreID != Self.noteBlockTimbreID {
            guard let item = store.item(forID: timbreID) else {
                errorMessage = "音色库不存在，已保持原音色。"
                return false
            }
            if item.isDownloadable, !item.isDownloaded {
                store.download(item)
                let state = store.downloadStates[item.id]
                errorMessage = state?.isDownloading == true
                    ? "音色库「\(item.shortName)」正在下载"
                        + "（\(Int((state?.progress ?? 0) * 100))%），"
                        + "下载完成后请再选用，已保持原音色。"
                    : "音色库「\(item.shortName)」尚未下载，已开始下载，"
                        + "下载完成后请再选用，已保持原音色。"
                return false
            }
        }
        guard validateGlobalTimbre(timbreID) else {
            store.rollbackImportedSelection(id: timbreID)
            return false
        }
        let previousItemID = store.selectionBeforeImport(for: timbreID)
            ?? store.selected.id
        let previousMode = soundMode
        let previousApplied = lastAppliedGlobalTimbreID
        if timbreID != Self.noteBlockTimbreID {
            guard let item = store.item(forID: timbreID) else {
                errorMessage = "音色库不存在，已保持原音色。"
                return false
            }
            guard canLoadSoundFont(id: timbreID,
                                   url: store.url(for: item))
            else {
                store.rollbackImportedSelection(id: timbreID)
                return false
            }
            store.select(item)
        }
        store.confirmImportedSelection(id: timbreID)
        soundMode = timbreID == Self.noteBlockTimbreID ? .noteBlock : .real
        // 生效标记等新后端真正切换时再更新（beginPlayback /
        // preparePaused 成功）；无曲目时立即生效
        if parsed == nil { lastAppliedGlobalTimbreID = timbreID }
        rebuildPreservingState { [weak self, weak store] in
            // 双缓冲重建失败：选中/模式/生效标记一并回滚，
            // 与仍在响的旧后端保持一致
            guard let self else { return }
            if let store, let previous = store.item(forID: previousItemID) {
                store.select(previous)
            }
            self.soundMode = previousMode
            self.lastAppliedGlobalTimbreID = previousApplied
        }
        return true
    }

    /// 每轨音色指定：nil = 跟随全局，"noteblock" = 音符盒，
    /// 其余为音色库 id。超上限 / 库不存在 / 库加载失败都拒绝
    /// 并保持原指定；点未下载库只触发下载、不切换。
    /// 成功后保留位置重建全部组（双缓冲，失败回滚指定）。
    @discardableResult
    func setChannelTimbre(_ channel: Int, _ timbreID: String?) -> Bool {
        if channelTimbres[channel] == timbreID {
            // 指定相同但发声后端还没切过去（重建失败回滚的
            // 中间态）时不早退，允许重新触发重建
            let desired = timbreID ?? globalTimbreID()
            let sounding = soundingChannelTimbres[channel]
                ?? soundingGlobalTimbreID
            if desired == sounding || parsed == nil { return true }
        }
        if let timbreID, timbreID != Self.noteBlockTimbreID,
           isAwaitingDownload(timbreID) {
            _ = soundFontDownloadHandler?(timbreID)
            let name = soundFontNameProvider?(timbreID) ?? timbreID
            errorMessage = "音色库「\(name)」尚未下载，已开始下载，"
                + "下载完成后请再指定，已保持原音色。"
            return false
        }
        var proposed = channelTimbres
        if let timbreID {
            proposed[channel] = timbreID
        } else {
            proposed.removeValue(forKey: channel)
        }
        guard validateSoundFontCap(timbres: proposed,
                                   global: globalTimbreID())
        else { return false }
        if let timbreID, timbreID != Self.noteBlockTimbreID {
            if let exists = soundFontExistsProvider?(timbreID), !exists {
                errorMessage = "音色库不存在，已保持原音色。"
                return false
            }
            guard canLoadSoundFont(id: timbreID) else { return false }
        }
        let previous = channelTimbres
        channelTimbres = proposed
        if let songID = currentSong?.id {
            ChannelTimbreStore.save(songID: songID, timbres: proposed)
        }
        rebuildPreservingState { [weak self] in
            guard let self else { return }
            self.channelTimbres = previous
            if let songID = self.currentSong?.id {
                ChannelTimbreStore.save(
                    songID: songID, timbres: previous)
            }
        }
        return true
    }

    /// 全部轨恢复跟随全局。
    func clearChannelTimbres() {
        guard !channelTimbres.isEmpty else { return }
        let previous = channelTimbres
        channelTimbres = [:]
        if let songID = currentSong?.id {
            ChannelTimbreStore.save(songID: songID, timbres: [:])
        }
        rebuildPreservingState { [weak self] in
            guard let self else { return }
            self.channelTimbres = previous
            if let songID = self.currentSong?.id {
                ChannelTimbreStore.save(
                    songID: songID, timbres: previous)
            }
        }
    }

    /// 音色库被删（含删除已下载文件）：指定过该库的轨回退跟随
    /// 全局；删的是全局选中库时 store 已回退 TimGM6mb，真实
    /// 模式下重建。校验缓存一并清掉。
    func handleSoundFontDeleted(_ id: String, wasGlobalSelected: Bool) {
        validatedSoundFonts.removeValue(forKey: id)
        // 落盘的每轨引用全曲剥除，删后恢复该曲不再指向已删库
        ChannelTimbreStore.removeFont(id)
        let pruned = channelTimbres.filter { $0.value != id }
        let changed = pruned.count != channelTimbres.count
        if changed { channelTimbres = pruned }
        if wasGlobalSelected, parsed == nil || soundMode != .real {
            lastAppliedGlobalTimbreID = soundMode == .real
                ? SoundFontStore.fallbackID : Self.noteBlockTimbreID
        }
        if changed || (wasGlobalSelected && soundMode == .real) {
            rebuildPreservingState()
        }
    }

    /// 按需库下载完成：清校验缓存；全局选中该库（此前回退
    /// TimGM 播放）或每轨指定引用该库时重建自动生效。
    func handleSoundFontDownloaded(_ id: String) {
        validatedSoundFonts.removeValue(forKey: id)
        let isGlobal = soundMode == .real
            && rawGlobalSoundFontID() == id
        if isGlobal, parsed == nil { lastAppliedGlobalTimbreID = id }
        guard parsed != nil,
              isGlobal || channelTimbres.values.contains(id)
        else { return }
        rebuildPreservingState()
    }

    func setSoundMode(_ mode: SoundMode) {
        guard mode != soundMode else { return }
        // 真实模式按有效全局校验：选中库未下载时回退 TimGM，
        // 不因偏好库没下就拒绝切模式
        let proposed = mode == .noteBlock
            ? Self.noteBlockTimbreID
            : (isAwaitingDownload(rawGlobalSoundFontID())
                ? SoundFontStore.fallbackID : rawGlobalSoundFontID())
        guard validateGlobalTimbre(proposed) else { return }
        if mode == .real {
            guard canLoadSoundFont(id: proposed) else { return }
        }
        let previousMode = soundMode
        let previousApplied = lastAppliedGlobalTimbreID
        soundMode = mode
        if parsed == nil { lastAppliedGlobalTimbreID = proposed }
        rebuildPreservingState { [weak self] in
            guard let self else { return }
            self.soundMode = previousMode
            self.lastAppliedGlobalTimbreID = previousApplied
        }
    }

    func setTranspose(_ value: Int) {
        let clamped = min(12, max(-12, value))
        guard clamped != transpose else { return }
        transpose = clamped
        rebuildPreservingState()
    }

    func setMasterVolume(_ value: Float, commit: Bool) {
        guard value.isFinite else { return }
        masterVolume = min(1, max(Self.minVolume, value))
        // 音符盒组实时跟随；有 SF2 组时松手（commit）统一重建
        synth.setMasterVolumeScale(masterVolume)
        if commit, hasRealGroup {
            rebuildPreservingState()
        }
    }

    /// 每通道用户音量（默认 1）：乘到通道音量上，音轨右键菜单/
    /// 音轨头/混音台共用同一份。本轨是音符盒时实时生效；本轨是
    /// SF2 时松手（commit）重建一次，拖动中不反复重建播放器。
    /// 混合模式下只看本轨有效音色，不误伤其他组。
    func setChannelVolume(_ channel: Int, _ value: Float, commit: Bool) {
        guard (0...15).contains(channel), value.isFinite else { return }
        channelVolumes[channel] = min(1, max(Self.minVolume, value))
        synth.setChannelVolumeScale(channel, channelVolume(channel))
        if commit, effectiveTimbre(for: channel) != Self.noteBlockTimbreID {
            rebuildPreservingState()
        }
    }

    /// 恢复某通道默认音量（100%）
    func resetChannelVolume(_ channel: Int) {
        guard (0...15).contains(channel) else { return }
        channelVolumes.removeValue(forKey: channel)
        synth.setChannelVolumeScale(channel, 1)
        if effectiveTimbre(for: channel) != Self.noteBlockTimbreID {
            rebuildPreservingState()
        }
    }

    func setChannelPan(_ channel: Int, _ value: Float, commit: Bool) {
        guard (0...15).contains(channel), value.isFinite else { return }
        channelPans[channel] = min(1, max(-1, value))
        synth.setPan(channel: channel, pan: channelPan(channel))
        if commit, effectiveTimbre(for: channel) != Self.noteBlockTimbreID {
            rebuildPreservingState()
        }
    }

    func toggleMute(_ channel: Int) {
        guard (0...15).contains(channel) else { return }
        if mutedChannels.contains(channel) {
            mutedChannels.remove(channel)
        } else {
            mutedChannels.insert(channel)
            synth.stopChannel(channel)
        }
        rebuildPreservingState()
    }

    func toggleSolo(_ channel: Int) {
        guard (0...15).contains(channel) else { return }
        if soloChannels.contains(channel) {
            soloChannels.remove(channel)
        } else {
            soloChannels.insert(channel)
        }
        rebuildPreservingState()
    }

    func clearMuteSolo() {
        mutedChannels = []
        soloChannels = []
        rebuildPreservingState()
    }

    func setRate(_ value: Float) {
        guard value.isFinite, value >= 0.5, value <= 1.5,
              value != rate else { return }
        // 统一锚点：变速先落锚再换 rate，各组同步不跳位置
        if isPlaying, playbackStarted {
            anchorPosition = currentPositionNow()
            anchorTime = CACurrentMediaTime()
        }
        rate = value
        for groupPlayer in players.values { groupPlayer.rate = value }
        updateNowPlaying()
    }

    func cycleSpeed() {
        // 非档位倍速（练习提速后）跳到下一个更高档位，最高档回最低档
        let next = Self.speeds.first { $0 > rate + 0.001 } ?? Self.speeds[0]
        setRate(next)
    }

    /// 睡眠定时：minutes 为 nil 关闭；到时暂停并保留断点。
    func setSleepTimer(minutes: Int?) {
        sleepRemaining = minutes.map {
            Double(min(max($0, 1), 24 * 60)) * 60
        }
    }

    private func practiceBump() {
        guard practiceSpeedUp, rate < 1.5 else { return }
        setRate(min(1.5, (rate * 20 + 1).rounded() / 20))
    }

    // MARK: - AB

    func setABPointA() {
        // 锚点实时位置（position 是 20fps 快照，AB 点会偏）
        let now = currentPositionNow()
        guard now.isFinite else { return }
        abA = now
        if let b = abB, b <= now + 0.2 { abB = nil }
    }

    func setABPointB() {
        let now = currentPositionNow()
        // 同安卓：B 须大于 A+0.2s，太窄的区间会高频重建卡死
        guard now.isFinite, now > (abA ?? 0) + 0.2 else {
            errorMessage = "B 点必须在 A 点之后（至少间隔 0.2 秒）"
            return
        }
        if abA == nil { abA = 0 }
        abB = now
    }

    func clearAB() {
        abA = nil
        abB = nil
    }

    // MARK: - 试听

    /// 试听按通道有效音色发声（每轨指定优先，缺省跟随全局）。
    func audition(pitch: Int, channel: Int) {
        do {
            try AVAudioSession.sharedInstance().setActive(true)
        } catch {
            errorMessage = "试听失败：音频会话激活失败（"
                + error.localizedDescription + "）"
            return
        }
        let channel = min(15, max(0, channel))
        let pitch = min(127, max(0, pitch))
        let isDrums = channel == 9
        let shifted = isDrums ? pitch : min(127, max(0, pitch + transpose))
        let timbre = effectiveTimbre(for: channel)
        if timbre == Self.noteBlockTimbreID {
            let program = nbProgram[channel]
                ?? parsed?.channels.first { $0.channel == channel }?.program ?? 0
            synth.play(instrument: isDrums
                        ? NBInstrument.forDrumPitch(pitch)
                        : NBInstrument.forProgram(program),
                       pitch: shifted, velocity: 100,
                       gain: 0.8, channel: -1, masterVolume: masterVolume)
        } else {
            auditionPlayer?.stop()
            let data = Self.auditionData(
                pitch: shifted, channel: channel,
                program: parsed?.channels.first { $0.channel == channel }?.program ?? 0,
                velocity: UInt8(clamping: Int((100 * masterVolume).rounded())))
            guard let soundBank = soundFontURL(forID: timbre) else {
                let name = soundFontNameProvider?(timbre) ?? timbre
                errorMessage = isAwaitingDownload(timbre)
                    ? "试听失败：音色库「\(name)」尚未下载，请先在音色页下载"
                    : "试听失败：音色库「\(name)」文件缺失"
                return
            }
            do {
                auditionPlayer = try AVMIDIPlayer(
                    data: data, soundBankURL: soundBank)
                auditionPlayer?.prepareToPlay()
                auditionPlayer?.play(nil)
            } catch {
                errorMessage = "试听失败：\(error.localizedDescription)"
            }
        }
    }

    private static func auditionData(pitch: Int, channel: Int,
                                     program: Int,
                                     velocity: UInt8 = 100) -> Data {
        let ch = UInt8(channel & 0x0F)
        var body: [UInt8] = []
        body += ParsedMIDI.vlq(0) + [0xC0 | ch, UInt8(clamping: program)]
        body += ParsedMIDI.vlq(0) + [0x90 | ch, UInt8(clamping: pitch), max(1, velocity)]
        body += ParsedMIDI.vlq(480) + [0x80 | ch, UInt8(clamping: pitch), 0]
        body += ParsedMIDI.vlq(0) + [0xFF, 0x2F, 0x00]
        var out: [UInt8] = []
        out += Array("MThd".utf8) + ParsedMIDI.u32Bytes(6)
        out += ParsedMIDI.u16Bytes(0) + ParsedMIDI.u16Bytes(1)
        out += ParsedMIDI.u16Bytes(480)
        out += Array("MTrk".utf8) + ParsedMIDI.u32Bytes(body.count) + body
        return Data(out)
    }

    // MARK: - 锁屏 / 远程

    private func configureAudioSession() {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default)
            // 10ms IO 缓冲：默认缓冲在密集声部+后台时易欠载
            // 咔哒，10ms 在延迟与抗欠载间平衡（播放类应用
            // 不需要录音级低延迟）
            try? session.setPreferredIOBufferDuration(0.01)
        } catch {
            errorMessage = "音频会话设置失败：\(error.localizedDescription)"
        }
    }

    private func updateNowPlaying() {
        guard let song = currentSong else { return }
        lastNowPlayingUpdate = CACurrentMediaTime()
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: song.title,
            MPMediaItemPropertyArtist: "MC音乐工坊",
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: currentPositionNow(),
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? Double(rate) : 0,
        ]
    }

    private func configureRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.play() }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.pause() }
            return .success
        }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.togglePlay() }
            return .success
        }
        center.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.onNext?() }
            return .success
        }
        center.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.onPrevious?() }
            return .success
        }
        center.skipForwardCommand.preferredIntervals = [15]
        center.skipForwardCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.seekBy(15) }
            return .success
        }
        center.skipBackwardCommand.preferredIntervals = [15]
        center.skipBackwardCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.seekBy(-15) }
            return .success
        }
        center.changePlaybackRateCommand.supportedPlaybackRates =
            Self.speeds.map { NSNumber(value: $0) }
        center.changePlaybackRateCommand.addTarget { [weak self] event in
            guard let e = event as? MPChangePlaybackRateCommandEvent
            else { return .commandFailed }
            Task { @MainActor in self?.setRate(Float(e.playbackRate)) }
            return .success
        }
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let e = event as? MPChangePlaybackPositionCommandEvent else {
                return .commandFailed
            }
            Task { @MainActor in self?.seek(to: e.positionTime) }
            return .success
        }
    }
}
