import AVFoundation
import Foundation
import QuartzCore

/// 音色模式：音符盒（自研合成，无任何游戏采样）/ 真实乐器（sf2）。
enum SoundMode: String, CaseIterable, Identifiable {
    case noteBlock
    case real
    var id: String { rawValue }
    var label: String { self == .noteBlock ? "音符块" : "真实乐器" }
}

/// 音符盒乐器，与安卓 NoteBlockMapping 编号/映射一致。
enum NBInstrument: Int, CaseIterable {
    case harp, bell, pling, guitar, bass, bit, flute, chime
    case banjo, xylophone, cowBell, bd, snare, hat, click

    var name: String {
        switch self {
        case .harp: return "harp"
        case .bell: return "bell"
        case .pling: return "pling"
        case .guitar: return "guitar"
        case .bass: return "bass"
        case .bit: return "bit"
        case .flute: return "flute"
        case .chime: return "chime"
        case .banjo: return "banjo"
        case .xylophone: return "xylophone"
        case .cowBell: return "cow_bell"
        case .bd: return "bd"
        case .snare: return "snare"
        case .hat: return "hat"
        case .click: return "click"
        }
    }

    /// GM program 分组映射（每 8 个 program 一组）
    static func forProgram(_ program: Int) -> NBInstrument {
        switch min(127, max(0, program)) / 8 {
        case 0: return .harp
        case 1: return .bell
        case 2: return .pling
        case 3: return .guitar
        case 4: return .bass
        case 5, 6: return .harp
        case 7: return .bit
        case 8, 9: return .flute
        case 10: return .bit
        case 11: return .pling
        case 12: return .chime
        case 13: return .banjo
        case 14: return .xylophone
        default: return .cowBell
        }
    }

    /// 鼓通道按 GM 鼓音高分类
    static func forDrumPitch(_ pitch: Int) -> NBInstrument {
        switch pitch {
        case 35, 36, 41, 43, 45, 47, 48, 50: return .bd
        case 37, 38, 39, 40: return .snare
        case 42, 44, 46, 49, 51, 52, 53, 55, 57, 59: return .hat
        default: return .click
        }
    }

    static func mappingLabel(for channel: MIDIChannelInfo) -> String {
        if channel.isDrums { return "鼓组 → bd/snare/hat" }
        return "\(channel.instrumentName) → \(forProgram(channel.program).name)"
    }

    var isDrum: Bool {
        self == .bd || self == .snare || self == .hat || self == .click
    }

    /// 合成时长（秒）：触发式衰减，长音自然衰减完
    var duration: Double {
        switch self {
        case .harp, .guitar, .banjo: return 1.8
        case .bell, .chime, .cowBell: return 2.4
        case .pling, .bit: return 1.4
        case .bass: return 1.6
        case .flute: return 2.0
        case .xylophone: return 1.0
        case .bd: return 0.35
        case .snare: return 0.25
        case .hat: return 0.12
        case .click: return 0.08
        }
    }
}

/// 音符盒合成器：AVAudioEngine + 播放节点池 + 程序合成波形缓存。
/// 全部波形由谐波叠加/噪声在本地生成，不含 Mojang 或任何第三方采样。
///
/// 防重复/防渐弱：
/// - 同通道同音高再次触发先停旧节点，不叠加（音量不翻倍）；
/// - 主增益固定，不按活跃声部数回退（密集段不越来越小）；
/// - stopAll/stopChannel 立即停节点，seek/暂停/切歌无旧尾巴叠加；
/// - 节点池满时抢占最早结束的节点，不丢触发顺序。
@MainActor
final class NoteBlockSynth {
    private let engine = AVAudioEngine()
    private let mixer = AVAudioMixerNode()
    /// 限幅器：密集段多声部叠加不削波破音（后段崩坏兜底）
    /// iOS 无 AVAudioUnitDynamicsProcessor（macOS 专有），用组件描述创建同等效果
    private let limiter = AVAudioUnitEffect(audioComponentDescription: AudioComponentDescription(
        componentType: kAudioUnitType_Effect,
        componentSubType: kAudioUnitSubType_DynamicsProcessor,
        componentManufacturer: kAudioUnitManufacturer_Apple,
        componentFlags: 0, componentFlagsMask: 0))
    private let format: AVAudioFormat
    private var nodes: [Voice] = []
    private var bufferCache: [String: AVAudioPCMBuffer] = [:]
    /// 缓存字节预算：旧版只限 512 条，每条最长 2.4s 单声道
    /// Float 约 0.42MB，长曲后段缓存可涨到上百 MB 引发内存
    /// 压力/卡顿/闪退。按 24MB 预算 FIFO 淘汰。
    private var bufferCacheOrder: [String] = []
    private var bufferCacheBytes = 0
    private let bufferCacheBudget = 24 * 1024 * 1024
    private var started = false
    /// 用户音量缩放（绝对值，非增量倍率）：通道音量 / 主音量。
    /// 声部只存音符本身增益，实际音量 = 音符增益 × 通道 × 主，
    /// 拉到 0 再拉回来能恢复正在响的声部。
    private var channelScales: [Int: Float] = [:]
    private var masterScale: Float = 1
    /// 引擎启动失败回调（旧版 try? 静默吞掉 = 音符块没声音无提示）
    var onError: ((String) -> Void)?
    private var errorReported = false

    private final class Voice {
        let node = AVAudioPlayerNode()
        var channel: Int = -2
        var pitch: Int = -1
        var busyUntil: Double = 0
        /// 音符本身增益（力度 × CC），不含用户通道/主音量
        var noteGain: Float = 1
        var token = 0
    }

    init() {
        // 跟随硬件采样率（多为 48k）：旧版固定 44.1k，每声部都要
        // 重采样，长播 CPU 占用与欠载风险更高。
        let sampleRate = AVAudioSession.sharedInstance().sampleRate
        format = AVAudioFormat(
            standardFormatWithSampleRate: sampleRate > 0 ? sampleRate : 44_100,
            channels: 1)!
        engine.attach(mixer)
        engine.attach(limiter)
        // DynamicsProcessor 参数 ID：0 阈值 1 余量 4 起音 5 释放 6 主增益
        let au = limiter.audioUnit
        let limiterOK = [
            AudioUnitSetParameter(au, 0, kAudioUnitScope_Global, 0, -6, 0),
            AudioUnitSetParameter(au, 1, kAudioUnitScope_Global, 0, 0.1, 0),
            AudioUnitSetParameter(au, 4, kAudioUnitScope_Global, 0, 0.001, 0),
            AudioUnitSetParameter(au, 5, kAudioUnitScope_Global, 0, 0.05, 0),
            AudioUnitSetParameter(au, 6, kAudioUnitScope_Global, 0, 0, 0),
        ].allSatisfy { $0 == noErr }
        if limiterOK {
            engine.connect(mixer, to: limiter, format: format)
            engine.connect(limiter, to: engine.mainMixerNode, format: format)
        } else {
            // 限幅器不可用时直连主混音，不带病挂载（防 AU 异常崩）
            engine.connect(mixer, to: engine.mainMixerNode, format: format)
        }
        mixer.outputVolume = 0.75
        for _ in 0..<40 {
            let voice = Voice()
            engine.attach(voice.node)
            engine.connect(voice.node, to: mixer, format: format)
            nodes.append(voice)
        }
        // 路由/采样率变化（插拔耳机、蓝牙切换）后引擎被系统停掉：
        // 旧版不监听，之后触发音符全是静默无声。变化时重启引擎。
        NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.started, !self.engine.isRunning
                else { return }
                self.started = false
                self.startIfNeeded()
            }
        }
    }

    @discardableResult
    func startIfNeeded() -> Bool {
        if started && engine.isRunning { return true }
        do {
            try AVAudioSession.sharedInstance().setActive(true)
            try engine.start()
            started = true
            errorReported = false
            return true
        } catch {
            started = false
            if !errorReported {
                errorReported = true
                onError?("音符块音频引擎启动失败：\(error.localizedDescription)")
            }
            return false
        }
    }

    /// atHostSeconds：CACurrentMediaTime 时间轴上的目标发声时刻
    /// （提前调度用）；nil/过去时刻 = 立即发声。提前把未来
    /// ~100ms 的音符排进音频时钟，主线程 Timer 抖动/掉帧不再
    /// 直接变成音符迟到，密集段更稳（旧版到点才触发）。
    func play(instrument: NBInstrument, pitch: Int, velocity: Int,
              gain: Float, channel: Int, pan: Float = 0,
              channelVolume: Float = 1, masterVolume: Float = 1,
              noteDuration: Double = 1,
              atHostSeconds: Double? = nil) {
        // NaN/Inf 不入声部（旧版 NaN 毒死声部音量）
        let safeGain = gain.isFinite ? gain : 0
        let safePan = pan.isFinite ? pan : 0
        let safeDuration = noteDuration.isFinite ? noteDuration : 1
        // 每次触发同步当前缩放，切歌重置音量后不会沿用旧值
        if channel >= 0 {
            channelScales[channel] = channelVolume.isFinite
                ? min(1, max(0, channelVolume)) : 1
        }
        masterScale = masterVolume.isFinite
            ? min(1, max(0, masterVolume)) : 1
        guard startIfNeeded() else { return }
        let now = CACurrentMediaTime()
        let startAt = max(now, atHostSeconds ?? now)
        // 同通道同音高：停旧声部，不叠加
        for voice in nodes where voice.channel == channel && voice.pitch == pitch
            && voice.busyUntil > now {
            voice.node.stop()
            voice.busyUntil = 0
        }
        guard let voice = nodes.first(where: { $0.busyUntil <= now })
                ?? nodes.min(by: { $0.busyUntil < $1.busyUntil }),
              let buffer = bufferFor(instrument: instrument, pitch: pitch)
        else { return }
        voice.node.stop()
        voice.channel = channel
        voice.pitch = pitch
        voice.noteGain = max(0, min(1, safeGain))
        voice.node.volume = effectiveGain(voice)
        voice.node.pan = max(-1, min(1, safePan))
        // 声部占用 = 音符时长+衰减尾（封顶合成时长）：旧版占满
        // 1.8~2.4s，密集段 40 声部很快耗尽、频繁抢占断音。
        voice.busyUntil = startAt + min(instrument.duration,
                                        max(0.15, safeDuration + 0.3))
        voice.token += 1
        let token = voice.token
        let when: AVAudioTime? = startAt > now + 0.001
            ? AVAudioTime(hostTime: AVAudioTime.hostTime(
                forSeconds: startAt))
            : nil
        voice.node.scheduleBuffer(buffer, at: when, options: []) {
            [weak self, weak voice] in
            // buffer 真正播完释放声部，占用与实际发声对齐
            Task { @MainActor in
                guard let self, let voice,
                      voice.token == token else { return }
                _ = self
                voice.busyUntil = 0
            }
        }
        voice.node.play()
        _ = velocity // 力度已并入 gain 计算（引擎侧）
    }

    /// 媒体服务重置后引擎失效：停全部声部并标记未启动，
    /// 下次触发重新 startIfNeeded。
    func resetAfterMediaServicesReset() {
        stopAll()
        engine.stop()
        started = false
        errorReported = false
    }

    func stopAll() {
        for voice in nodes {
            voice.node.stop()
            voice.busyUntil = 0
            voice.channel = -2
            voice.pitch = -1
        }
    }

    func stopChannel(_ channel: Int) {
        for voice in nodes where voice.channel == channel {
            voice.node.stop()
            voice.busyUntil = 0
            voice.channel = -2
            voice.pitch = -1
        }
    }

    private func effectiveGain(_ voice: Voice) -> Float {
        let channelScale = voice.channel >= 0
            ? (channelScales[voice.channel] ?? 1) : 1
        return max(0, min(1, voice.noteGain * channelScale * masterScale))
    }

    /// 通道用户音量实时变化：同步已在响声部（绝对值，可从 0 恢复）
    func setChannelVolumeScale(_ channel: Int, _ value: Float) {
        channelScales[channel] = value.isFinite ? min(1, max(0, value)) : 1
        refreshVoices(channel: channel)
    }

    /// 主音量实时变化：同步全部已在响声部
    func setMasterVolumeScale(_ value: Float) {
        masterScale = value.isFinite ? min(1, max(0, value)) : 1
        refreshVoices(channel: nil)
    }

    private func refreshVoices(channel: Int?) {
        let now = CACurrentMediaTime()
        for voice in nodes where voice.busyUntil > now
            && (channel == nil || voice.channel == channel) {
            voice.node.volume = effectiveGain(voice)
        }
    }

    /// 通道声像实时变化时同步已在响声部
    func setPan(channel: Int, pan: Float) {
        let now = CACurrentMediaTime()
        for voice in nodes where voice.busyUntil > now && voice.channel == channel {
            voice.node.pan = pan.isFinite ? max(-1, min(1, pan)) : 0
        }
    }

    // MARK: - 波形合成

    private func bufferFor(instrument: NBInstrument, pitch: Int) -> AVAudioPCMBuffer? {
        let key = "\(instrument.rawValue)-\(pitch)"
        if let cached = bufferCache[key] {
            // LRU：命中刷新热度，热点波形不被 FIFO 误淘汰；
            // 已在后半区不挪（密集触发时免每音 O(n) 数组搬移）
            if let index = bufferCacheOrder.firstIndex(of: key),
               index < bufferCacheOrder.count / 2 {
                bufferCacheOrder.remove(at: index)
                bufferCacheOrder.append(key)
            }
            return cached
        }
        guard let buffer = synthesize(instrument: instrument, pitch: pitch)
        else { return nil }
        let bytes = Int(buffer.frameLength) * MemoryLayout<Float>.size
        bufferCache[key] = buffer
        bufferCacheOrder.append(key)
        bufferCacheBytes += bytes
        while bufferCacheBytes > bufferCacheBudget,
              let oldest = bufferCacheOrder.first {
            bufferCacheOrder.removeFirst()
            if let evicted = bufferCache.removeValue(forKey: oldest) {
                bufferCacheBytes -= Int(evicted.frameLength)
                    * MemoryLayout<Float>.size
            }
        }
        return buffer
    }

    /// 后台预热波形缓存（切歌后调用）：首次触发不再在主线程合成。
    func prewarm(_ items: [(NBInstrument, Int)]) {
        var seen: Set<String> = []
        var jobs: [(NBInstrument, Int)] = []
        for (instrument, pitch) in items {
            let key = "\(instrument.rawValue)-\(pitch)"
            if bufferCache[key] == nil, seen.insert(key).inserted {
                jobs.append((instrument, pitch))
            }
            if jobs.count >= 640 { break }
        }
        guard !jobs.isEmpty else { return }
        let sampleRate = format.sampleRate
        Task.detached(priority: .utility) { [weak self] in
            for (instrument, pitch) in jobs {
                if Task.isCancelled { return }
                // 采样计算在后台，buffer 组装回主线程
                let samples = Self.samples(instrument: instrument,
                                           pitch: pitch,
                                           sampleRate: sampleRate)
                await MainActor.run {
                    guard let self,
                          let buffer = self.makeBuffer(samples: samples)
                    else { return }
                    self.insertCache(instrument: instrument,
                                     pitch: pitch, buffer: buffer)
                }
            }
        }
    }

    private func insertCache(instrument: NBInstrument, pitch: Int,
                             buffer: AVAudioPCMBuffer) {
        let key = "\(instrument.rawValue)-\(pitch)"
        guard bufferCache[key] == nil else { return }
        let bytes = Int(buffer.frameLength) * MemoryLayout<Float>.size
        bufferCache[key] = buffer
        bufferCacheOrder.append(key)
        bufferCacheBytes += bytes
        while bufferCacheBytes > bufferCacheBudget,
              let oldest = bufferCacheOrder.first {
            bufferCacheOrder.removeFirst()
            if let evicted = bufferCache.removeValue(forKey: oldest) {
                bufferCacheBytes -= Int(evicted.frameLength)
                    * MemoryLayout<Float>.size
            }
        }
    }

    private func synthesize(instrument: NBInstrument, pitch: Int) -> AVAudioPCMBuffer? {
        makeBuffer(samples: Self.samples(instrument: instrument,
                                         pitch: pitch,
                                         sampleRate: format.sampleRate))
    }

    private func makeBuffer(samples: [Float]) -> AVAudioPCMBuffer? {
        guard let buffer = AVAudioPCMBuffer(
                pcmFormat: format,
                frameCapacity: AVAudioFrameCount(samples.count)),
              let channelData = buffer.floatChannelData else { return nil }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { source in
            if let base = source.baseAddress {
                channelData[0].update(from: base, count: samples.count)
            }
        }
        return buffer
    }

    private nonisolated static func samples(
        instrument: NBInstrument, pitch: Int,
        sampleRate: Double) -> [Float] {
        let frames = Int(instrument.duration * sampleRate)
        var out = [Float](repeating: 0, count: frames)
        let freq = 440.0 * pow(2.0, Double(pitch - 69) / 12.0)
        var rng: UInt32 = 0x1234_5678 &+ UInt32(truncatingIfNeeded: pitch &* 2654435761)
        func noise() -> Double {
            rng = rng &* 1664525 &+ 1013904223
            return Double(Int32(bitPattern: rng)) / Double(Int32.max)
        }
        // 谐波表：(倍频, 幅度)
        let harmonics: [(Double, Double)]
        let decay: Double // 指数衰减系数（越大衰减越快）
        switch instrument {
        case .harp, .guitar, .banjo:
            harmonics = [(1, 1), (2, 0.55), (3, 0.28), (4, 0.14), (5, 0.06)]
            decay = 3.2
        case .bass:
            harmonics = [(1, 1), (2, 0.4), (3, 0.12)]
            decay = 3.6
        case .bell, .chime, .cowBell:
            harmonics = [(1, 1), (2.76, 0.6), (5.4, 0.32), (8.9, 0.14)]
            decay = 2.2
        case .pling:
            harmonics = [(1, 1), (2, 0.25), (3, 0.1)]
            decay = 4.0
        case .bit:
            harmonics = [(1, 1), (3, 0.33), (5, 0.2), (7, 0.12)]
            decay = 3.4
        case .flute:
            harmonics = [(1, 1), (2, 0.18), (3, 0.05)]
            decay = 1.5
        case .xylophone:
            harmonics = [(1, 1), (3.9, 0.4), (9.2, 0.12)]
            decay = 5.5
        case .bd, .snare, .hat, .click:
            harmonics = []
            decay = 1
        }
        var lowpass = 0.0
        var drumPhase = 0.0 // 鼓扫频相位积分（旧版 sin(2π·f(t)·t)
        // 的瞬时频率并非 f(t)，音高包络失真）
        for i in 0..<frames {
            let t = Double(i) / sampleRate
            let attack = min(1.0, t / 0.003)
            var sample = 0.0
            switch instrument {
            case .bd:
                let sweep = 120.0 * exp(-t * 28) + 42
                drumPhase += 2 * Double.pi * sweep / sampleRate
                sample = sin(drumPhase) * exp(-t * 16)
            case .snare:
                lowpass += 0.35 * (noise() - lowpass)
                sample = (lowpass * 0.9 + sin(2 * Double.pi * 190 * t) * 0.35)
                    * exp(-t * 22)
            case .hat:
                // 单次噪声高通（旧版每采样调两次 noise()，
                // 滤波状态与输出不是同一信号，嘶声发毛）
                let white = noise()
                sample = (white - lowpass) * exp(-t * 55)
                lowpass += 0.08 * (white - lowpass)
            case .click:
                sample = noise() * exp(-t * 90)
            default:
                for (multiple, amp) in harmonics {
                    sample += amp * sin(2 * Double.pi * freq * multiple * t)
                }
                sample *= exp(-decay * t)
                if instrument == .guitar || instrument == .banjo {
                    sample += 0.12 * noise() * exp(-t * 90) // 拨弦噪声头
                }
            }
            // 尾部 40ms 淡出：长衰减乐器（长笛/铃）buffer 末端
            // 幅度未归零，旧版硬切有咔哒声
            let remain = Double(frames - i) / sampleRate
            let release = min(1.0, remain / 0.04)
            let shaped = sample * attack * release * 0.62
            // 软限幅替代硬削波：谐波叠加峰值 >1 时旧版平顶
            // 失真发刺，tanh 饱和更圆润、细节保留更多
            out[i] = Float(0.92 * tanh(shaped / 0.92))
        }
        return out
    }
}
