import AVFoundation
import Foundation
import MediaPlayer
import QuartzCore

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
/// - 位置由锚点时钟推算不累加，长曲不漂移；真实乐器读 currentPosition
///   并加回切片偏移；
/// - AB 回跳有重入锁；M/S/音量/移调/切音色/切库统一保留位置重建。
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
    @Published private(set) var masterVolume: Float = 1 {
        didSet { UserDefaults.standard.set(masterVolume, forKey: "masterVolume") }
    }
    @Published var showLyrics: Bool = true {
        didSet { UserDefaults.standard.set(showLyrics, forKey: "showLyrics") }
    }
    @Published private(set) var mutedChannels: Set<Int> = []
    @Published private(set) var soloChannels: Set<Int> = []
    @Published private(set) var channelVolumes: [Int: Float] = [:]
    @Published private(set) var channelPans: [Int: Float] = [:]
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
    var soundFontURLProvider: (() -> URL?)?

    static let speeds: [Float] = [0.5, 0.75, 1.0, 1.25, 1.5]

    private var player: AVMIDIPlayer?
    private var auditionPlayer: AVMIDIPlayer?
    private let synth = NoteBlockSynth()
    private var timer: Timer?
    private var generation = 0
    private var abJumping = false
    private var rebuildWork: DispatchWorkItem?
    private var lastNowPlayingUpdate: Double = -10
    private var lastPositionPublish: Double = 0
    private var lastResumeSave: Double = 0
    private var realSliceOffset: Double = 0
    private var wasPlayingBeforeInterruption = false
    private var lastTickWall: Double = 0
    /// 最近解析缓存（切歌来回不重解析卡主线程）
    private var parsedCache: [String: ParsedMIDI] = [:]

    private var anchorTime: Double = 0
    private var anchorPosition: Double = 0
    private var nextNoteIndex = 0
    private var nextControlIndex = 0
    private var nextProgramIndex = 0
    private var nbProgram: [Int: Int] = [:]
    private var nbCCGain: [Int: Float] = [:]
    private var nbCC7: [Int: Int] = [:]
    private var nbCC11: [Int: Int] = [:]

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
        masterVolume = min(1, max(0,
            (defaults.object(forKey: "masterVolume") as? Float) ?? 1))
        showLyrics = defaults.object(forKey: "showLyrics") as? Bool ?? true
        configureAudioSession()
        configureRemoteCommands()
        synth.onError = { [weak self] message in
            self?.errorMessage = message
        }
        NotificationCenter.default.addObserver(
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
                    self.pause()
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
        }
        // 耳机拔出/蓝牙断开：暂停，避免外放惊吓（系统惯例）
        NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil, queue: .main) { [weak self] note in
            guard let raw = note.userInfo?[
                    AVAudioSessionRouteChangeReasonKey] as? UInt,
                  AVAudioSession.RouteChangeReason(rawValue: raw)
                    == .oldDeviceUnavailable else { return }
            Task { @MainActor in self?.pause() }
        }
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
        do {
            let parsedMIDI: ParsedMIDI
            if let cached = parsedCache[song.id] {
                parsedMIDI = cached
            } else {
                let data = try Data(contentsOf: song.url)
                parsedMIDI = try ParsedMIDI.parse(data)
                if parsedCache.count > 4 { parsedCache.removeAll() }
                parsedCache[song.id] = parsedMIDI
            }
            stopBackends()
            currentSong = song
            parsed = parsedMIDI
            duration = parsedMIDI.duration
            mutedChannels = []
            soloChannels = []
            channelVolumes = [:]
            channelPans = [:]
            abA = nil
            abB = nil
            // 断点续播 + 最近播放
            let startAt = PlaybackMemory.shared.resumePosition(
                id: song.id, duration: parsedMIDI.duration)
            PlaybackMemory.shared.recordPlayed(song.id)
            position = startAt
            selectedChannel = parsedMIDI.channels.first?.channel ?? 0
            if autoplay {
                startPlayback(from: startAt)
            } else {
                isPlaying = false
                preparePaused(at: startAt)
                updateNowPlaying()
            }
        } catch {
            errorMessage = "打开失败：\(error.localizedDescription)"
        }
    }

    func stopAndClear() {
        stopBackends()
        currentSong = nil
        parsed = nil
        isPlaying = false
        position = 0
        duration = 0
        abA = nil
        abB = nil
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    private func stopBackends() {
        generation += 1
        isPreparing = false
        lastTickWall = 0
        rebuildWork?.cancel()
        player?.stop()
        player = nil
        auditionPlayer?.stop()
        auditionPlayer = nil
        synth.stopAll()
        stopTimer()
    }

    // MARK: - 播放控制

    func play() {
        guard parsed != nil else { return }
        startPlayback(from: position >= duration - 0.1 && duration > 0
                      ? (abA ?? 0) : position)
    }

    func pause() {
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
        guard parsed != nil else { return }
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

    func seekBy(_ delta: Double) { seek(to: position + delta) }

    private func startPlayback(from start: Double) {
        guard parsed != nil else { return }
        stopBackends()
        generation += 1
        let gen = generation
        position = start
        do {
            try AVAudioSession.sharedInstance().setActive(true)
        } catch {
            errorMessage = "音频会话激活失败：\(error.localizedDescription)"
        }
        switch soundMode {
        case .noteBlock:
            resetNoteBlockScheduler(at: start)
            anchorTime = CACurrentMediaTime()
            anchorPosition = start
            isPlaying = true
            startTimer()
        case .real:
            // renderData 全曲重建移出主线程：旧版同步渲染，
            // 大 MIDI 点播放/seek/静音全卡主线程数秒（卡顿/无响应）。
            isPlaying = true
            isPreparing = true
            startTimer()
            makeRealPlayerAsync(startAt: start, generation: gen) { [weak self] result in
                guard let self, gen == self.generation else { return }
                self.isPreparing = false
                switch result {
                case .success(let newPlayer):
                    guard self.isPlaying else { return }
                    newPlayer.rate = self.rate
                    self.player = newPlayer
                    newPlayer.play { [weak self] in
                        Task { @MainActor in
                            guard let self, gen == self.generation,
                                  self.isPlaying else { return }
                            self.handleFinished()
                        }
                    }
                case .failure(let error):
                    self.isPlaying = false
                    self.stopTimer()
                    self.errorMessage = "播放失败：\(error.localizedDescription)（位置已保留，可切音符块继续）"
                    self.updateNowPlaying()
                }
            }
        }
        updateNowPlaying()
    }

    private func preparePaused(at start: Double) {
        guard parsed != nil else { return }
        if soundMode == .real {
            let gen = generation
            makeRealPlayerAsync(startAt: start, generation: gen) { [weak self] result in
                guard let self, gen == self.generation, !self.isPlaying
                else { return }
                if case .success(let newPlayer) = result {
                    self.player = newPlayer
                }
            }
        } else {
            resetNoteBlockScheduler(at: start)
            anchorPosition = start
            anchorTime = CACurrentMediaTime()
        }
    }

    private func renderOptions(startAt start: Double) -> RenderOptions? {
        guard let parsed else { return nil }
        return RenderOptions(
            mutedChannels: effectiveMuted,
            transpose: transpose,
            channelVolumes: channelVolumes,
            channelPans: channelPans,
            masterVolume: masterVolume,
            startTick: parsed.tick(atSeconds: start))
    }

    private func soundBankURL() -> URL? {
        soundFontURLProvider?()
            ?? Bundle.main.url(forResource: "GeneralUser-GS", withExtension: "sf2")
    }

    /// 后台渲染 + 主线程建播放器；generation 不符的结果由调用方丢弃。
    /// 音色库缺失直接抛错（旧版边播边弹错误框，且实际走系统默认音色）。
    private func makeRealPlayerAsync(
        startAt start: Double, generation gen: Int,
        completion: @escaping @MainActor (Result<AVMIDIPlayer, Error>) -> Void
    ) {
        guard let parsed, let options = renderOptions(startAt: start) else {
            completion(.failure(MIDIParseError.notMIDI))
            return
        }
        guard let soundBank = soundBankURL() else {
            completion(.failure(NSError(
                domain: "PlayerEngine", code: 1,
                userInfo: [NSLocalizedDescriptionKey:
                    "音色库缺失，真实乐器无法发声"])))
            return
        }
        let rate = rate
        Task.detached(priority: .userInitiated) {
            let data = parsed.renderData(options)
            await MainActor.run {
                do {
                    let newPlayer = try AVMIDIPlayer(
                        data: data, soundBankURL: soundBank)
                    newPlayer.prepareToPlay()
                    newPlayer.rate = rate
                    completion(.success(newPlayer))
                } catch {
                    completion(.failure(error))
                }
            }
        }
        realSliceOffset = start
    }

    private func handleFinished() {
        if let a = abA, abB != nil {
            startPlayback(from: a)
        } else if loopMode == .single {
            startPlayback(from: 0)
        } else {
            isPlaying = false
            player?.stop()
            synth.stopAll()
            position = duration
            if let song = currentSong {
                PlaybackMemory.shared.saveResume(
                    id: song.id, position: duration, duration: duration)
            }
            stopTimer()
            updateNowPlaying()
            onTrackEnded?()
        }
    }

    private func currentPositionNow() -> Double {
        switch soundMode {
        case .noteBlock:
            guard isPlaying else { return position }
            return min(duration, anchorPosition
                       + (CACurrentMediaTime() - anchorTime) * Double(rate))
        case .real:
            return min(duration, realSliceOffset + (player?.currentPosition ?? 0))
        }
    }

    // MARK: - 定时器

    private func startTimer() {
        stopTimer()
        let interval = soundMode == .noteBlock ? 0.015 : 0.05
        let t = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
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
        if let remaining = sleepRemaining {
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
        if soundMode == .noteBlock {
            scheduleNoteBlockNotes(upTo: now)
        }
        if !isPreparing, duration > 0, now >= duration - 0.02 {
            handleFinished()
            return
        }
        if let a = abA, let b = abB, b > a, now >= b - 0.03, !abJumping {
            abJumping = true
            practiceBump()
            startPlayback(from: a)
            abJumping = false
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

    private func resetNoteBlockScheduler(at start: Double) {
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
        nextControlIndex = 0
        while nextControlIndex < parsed.controlEvents.count,
              parsed.controlEvents[nextControlIndex].time < start {
            let event = parsed.controlEvents[nextControlIndex]
            if event.controller == 7 { nbCC7[event.channel] = event.value }
            if event.controller == 11 { nbCC11[event.channel] = event.value }
            nextControlIndex += 1
        }
        nbCCGain = [:]
        for info in parsed.channels {
            nbCCGain[info.channel] = Float(nbCC7[info.channel] ?? 100) / 127
                * Float(nbCC11[info.channel] ?? 127) / 127
        }
    }

    private func scheduleNoteBlockNotes(upTo now: Double) {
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
            } else {
                nbCC11[event.channel] = event.value
            }
            nbCCGain[event.channel] = Float(nbCC7[event.channel] ?? 100) / 127
                * Float(nbCC11[event.channel] ?? 127) / 127
            nextControlIndex += 1
        }
        let muted = effectiveMuted
        while nextNoteIndex < parsed.notes.count,
              parsed.notes[nextNoteIndex].start <= now {
            let note = parsed.notes[nextNoteIndex]
            nextNoteIndex += 1
            // 主线程卡顿后过期的音符不补播，避免一串音符同时爆响
            if note.start < now - 0.25 { continue }
            if muted.contains(note.channel) { continue }
            let isDrums = note.channel == 9
            let pitch = isDrums ? note.pitch : note.pitch + transpose
            guard (0...127).contains(pitch) else { continue }
            let instrument = isDrums
                ? NBInstrument.forDrumPitch(note.pitch)
                : NBInstrument.forProgram(nbProgram[note.channel] ?? 0)
            // gain 只含力度×CC；通道用户音量/主音量走合成器缩放，
            // 拖动滑杆时正在响的声部实时跟随（拉到 0 也能恢复）
            let gain = Float(note.velocity) / 127
                * (nbCCGain[note.channel] ?? 0.79)
            synth.play(instrument: instrument, pitch: pitch,
                       velocity: note.velocity, gain: gain, channel: note.channel,
                       pan: channelPan(note.channel),
                       channelVolume: channelVolume(note.channel),
                       masterVolume: masterVolume,
                       noteDuration: (note.end - note.start)
                           / Double(rate))
        }
    }

    // MARK: - 参数变更

    private func rebuildPreservingState() {
        guard parsed != nil else { return }
        let pos = isPlaying ? currentPositionNow() : position
        if isPlaying {
            startPlayback(from: pos)
        } else {
            stopBackends()
            position = pos
            preparePaused(at: pos)
        }
    }

    func setSoundMode(_ mode: SoundMode) {
        guard mode != soundMode else { return }
        soundMode = mode
        rebuildPreservingState()
    }

    func soundFontChanged() {
        guard soundMode == .real, parsed != nil else { return }
        // 只用一小段试听数据校验新音色库能否加载（旧版全曲渲染
        // 两遍，主线程卡数秒）；失败保持原音色不重建。
        do {
            guard let soundBank = soundBankURL() else {
                throw NSError(domain: "PlayerEngine", code: 1,
                              userInfo: [NSLocalizedDescriptionKey:
                                "音色库文件缺失"])
            }
            _ = try AVMIDIPlayer(
                data: Self.auditionData(pitch: 60, channel: 0, program: 0),
                soundBankURL: soundBank)
            rebuildPreservingState()
        } catch {
            errorMessage = "新音色库加载失败，已保持原音色：\(error.localizedDescription)"
        }
    }

    func setTranspose(_ value: Int) {
        let clamped = min(12, max(-12, value))
        guard clamped != transpose else { return }
        transpose = clamped
        rebuildPreservingState()
    }

    func setMasterVolume(_ value: Float, commit: Bool) {
        masterVolume = min(1, max(0, value))
        if soundMode == .noteBlock {
            synth.setMasterVolumeScale(masterVolume)
        } else if commit {
            rebuildPreservingState()
        }
    }

    /// 每通道用户音量（默认 1）：乘到通道音量上，音轨右键菜单/
    /// 音轨头/混音台共用同一份。音符块实时生效；真实乐器松手
    /// （commit）重建一次，拖动中不反复重建播放器。
    func setChannelVolume(_ channel: Int, _ value: Float, commit: Bool) {
        channelVolumes[channel] = min(1, max(0, value))
        if soundMode == .noteBlock {
            synth.setChannelVolumeScale(channel, channelVolume(channel))
        } else if commit {
            rebuildPreservingState()
        }
    }

    /// 恢复某通道默认音量（100%）
    func resetChannelVolume(_ channel: Int) {
        channelVolumes.removeValue(forKey: channel)
        if soundMode == .noteBlock {
            synth.setChannelVolumeScale(channel, 1)
        } else {
            rebuildPreservingState()
        }
    }

    func setChannelPan(_ channel: Int, _ value: Float, commit: Bool) {
        channelPans[channel] = min(1, max(-1, value))
        if soundMode == .noteBlock {
            synth.setPan(channel: channel, pan: channelPan(channel))
        } else if commit {
            rebuildPreservingState()
        }
    }

    func toggleMute(_ channel: Int) {
        if mutedChannels.contains(channel) {
            mutedChannels.remove(channel)
        } else {
            mutedChannels.insert(channel)
            synth.stopChannel(channel)
        }
        rebuildPreservingState()
    }

    func toggleSolo(_ channel: Int) {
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
        guard value >= 0.5, value <= 1.5, value != rate else { return }
        if soundMode == .noteBlock, isPlaying {
            anchorPosition = currentPositionNow()
            anchorTime = CACurrentMediaTime()
        }
        rate = value
        player?.rate = value
        updateNowPlaying()
    }

    func cycleSpeed() {
        // 非档位倍速（练习提速后）跳到下一个更高档位，最高档回最低档
        let next = Self.speeds.first { $0 > rate + 0.001 } ?? Self.speeds[0]
        setRate(next)
    }

    /// 睡眠定时：minutes 为 nil 关闭；到时暂停并保留断点。
    func setSleepTimer(minutes: Int?) {
        sleepRemaining = minutes.map { Double($0) * 60 }
    }

    private func practiceBump() {
        guard practiceSpeedUp, rate < 1.5 else { return }
        setRate(min(1.5, (rate * 20 + 1).rounded() / 20))
    }

    // MARK: - AB

    func setABPointA() {
        abA = position
        if let b = abB, b <= position { abB = nil }
    }

    func setABPointB() {
        guard position > (abA ?? 0) else {
            errorMessage = "B 点必须在 A 点之后"
            return
        }
        if abA == nil { abA = 0 }
        abB = position
    }

    func clearAB() {
        abA = nil
        abB = nil
    }

    // MARK: - 试听

    func audition(pitch: Int, channel: Int) {
        try? AVAudioSession.sharedInstance().setActive(true)
        let isDrums = channel == 9
        let shifted = isDrums ? pitch : min(127, max(0, pitch + transpose))
        switch soundMode {
        case .noteBlock:
            let program = nbProgram[channel]
                ?? parsed?.channels.first { $0.channel == channel }?.program ?? 0
            synth.play(instrument: isDrums
                        ? NBInstrument.forDrumPitch(pitch)
                        : NBInstrument.forProgram(program),
                       pitch: shifted, velocity: 100,
                       gain: 0.8, channel: -1, masterVolume: masterVolume)
        case .real:
            auditionPlayer?.stop()
            let data = Self.auditionData(
                pitch: shifted, channel: channel,
                program: parsed?.channels.first { $0.channel == channel }?.program ?? 0)
            let soundBank = soundFontURLProvider?()
                ?? Bundle.main.url(forResource: "GeneralUser-GS", withExtension: "sf2")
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
                                     program: Int) -> Data {
        let ch = UInt8(channel & 0x0F)
        var body: [UInt8] = []
        body += ParsedMIDI.vlq(0) + [0xC0 | ch, UInt8(clamping: program)]
        body += ParsedMIDI.vlq(0) + [0x90 | ch, UInt8(clamping: pitch), 100]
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
            try AVAudioSession.sharedInstance().setCategory(
                .playback, mode: .default)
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
            MPNowPlayingInfoPropertyElapsedPlaybackTime: position,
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
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let e = event as? MPChangePlaybackPositionCommandEvent else {
                return .commandFailed
            }
            Task { @MainActor in self?.seek(to: e.positionTime) }
            return .success
        }
    }
}
