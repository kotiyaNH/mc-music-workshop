import AVFoundation
import Foundation

// MARK: - Core 音符盒合成器（全重写路1）
// AVAudioSourceNode 实时声部混音：64 声部、谐波配方音色、
// 噪声鼓、每通道增益/声像/弯音、主音量。渲染线程只碰
// unfair_lock 保护的声部表，不分配内存。

enum CoreNBInstrument: Int, CaseIterable {
    case harp, bass, bell, flute, guitar, xylophone, ironXylophone
    case bit, banjo, pling, didgeridoo, cowBell, drum, snare, hat

    /// GM program -> 音符盒音色（近似映射，鼓通道单独走打击）。
    static func fromProgram(_ program: Int) -> CoreNBInstrument {
        switch program {
        case 0...7: return .harp          // 钢琴
        case 8...15: return .bell         // 半音打击
        case 16...23: return .pling       // 风琴
        case 24...31: return .guitar      // 吉他
        case 32...39: return .bass        // 贝斯
        case 40...47: return .flute       // 弦乐
        case 48...55: return .flute       // 合奏
        case 56...63: return .bit         // 铜管
        case 64...71: return .flute       // 簧管
        case 72...79: return .flute       // 管乐
        case 80...87: return .bit         // 合成主音
        case 88...95: return .pling       // 合成铺底
        case 96...103: return .bell       // 合成效果
        case 104...111: return .banjo     // 民族
        case 112...119: return .xylophone // 打击
        case 120...127: return .ironXylophone
        default: return .harp
        }
    }

    static func drum(pitch: Int) -> CoreNBInstrument {
        switch pitch {
        case 35, 36, 41, 43, 45, 47, 48, 50: return .drum
        case 38, 40, 39: return .snare
        case 42, 44, 46, 49, 51, 52, 53, 55, 57, 59: return .hat
        default: return .cowBell
        }
    }

    /// 谐波权重（基频, 2, 3, 4 次）与衰减秒数、持续电平。
    var recipe: (harmonics: (Double, Double, Double, Double), decay: Double, sustain: Double) {
        switch self {
        case .harp: return ((1, 0.45, 0.18, 0.06), 1.8, 0.0)
        case .bass: return ((1, 0.25, 0.08, 0.0), 1.6, 0.0)
        case .bell: return ((1, 0.6, 0.35, 0.2), 2.6, 0.0)
        case .flute: return ((1, 0.12, 0.03, 0.0), 0.25, 0.75)
        case .guitar: return ((1, 0.5, 0.25, 0.1), 1.4, 0.0)
        case .xylophone: return ((1, 0.35, 0.1, 0.0), 0.9, 0.0)
        case .ironXylophone: return ((1, 0.55, 0.3, 0.12), 1.6, 0.0)
        case .bit: return ((1, 0.33, 0.2, 0.14), 0.3, 0.6)
        case .banjo: return ((1, 0.6, 0.3, 0.15), 0.8, 0.0)
        case .pling: return ((1, 0.2, 0.05, 0.0), 2.2, 0.0)
        case .didgeridoo: return ((1, 0.7, 0.45, 0.3), 0.4, 0.65)
        case .cowBell: return ((1, 0.8, 0.5, 0.25), 0.7, 0.0)
        case .drum, .snare, .hat: return ((1, 0, 0, 0), 0.25, 0.0)
        }
    }

    var isNoise: Bool {
        self == .snare || self == .hat
    }

    /// 音高偏移（贝斯低八度等音符盒惯例已含在 MIDI 音高里，
    /// 这里只做音色微调，不移调）。
    var octaveShift: Int { 0 }
}

final class CoreNoteBlockSynth {
    private let engine = AVAudioEngine()
    private var sourceNode: AVAudioSourceNode?
    private(set) var isRunning = false

    private struct Voice {
        var active = false
        var channel = 0
        var pitch = 60
        var instrument: CoreNBInstrument = .harp
        var phase = 0.0
        var frequency = 440.0
        var amplitude = 0.0       // 峰值（力度曲线后）
        var envelope = 0.0
        var age = 0.0             // 秒
        var released = false
        var releaseAge = 0.0
        var noiseState: UInt64 = 0x2545_f491
        var panLeft = 0.707
        var panRight = 0.707
        /// 包络衰减递推状态 exp(-t/decay)，逐采样
        /// 乘系数替代 exp()（64 声部×44.1k 次/秒
        /// exp 是发热大头）。
        var decayLevel = 1.0
        /// 底鼓扫频递推状态 exp(-t/0.04)
        var sweepLevel = 1.0
        /// 预归一化谐波权重与包络参数（noteOn 算好）：
        /// 渲染逐采样不再查 recipe、不再除以权重和。
        var h0 = 1.0
        var h1 = 0.0
        var h2 = 0.0
        var h3 = 0.0
        var decay = 1.8
        var sustain = 0.0
        /// 精确调度延迟（采样）：调度提前 120ms 入队，
        /// 声部到点才发声，消灭音符提前/和弦散开。
        var delaySamples = 0
        /// 延迟释放（采样）：noteOff 同样到点执行。
        var releaseDelaySamples = -1
    }

    private var voices = [Voice](repeating: Voice(), count: 64)
    private var channelGain = [Double](repeating: 1, count: 16)
    private var channelPan = [Double](repeating: 0, count: 16)
    private var channelBend = [Double](repeating: 1, count: 16)
    private var masterGain = 1.0
    private var lock = os_unfair_lock_s()

    // MARK: 混响（Schroeder：4 comb + 2 allpass/声道）
    /// 干声太干是音质差主因之一。湿声 16%，尾巴约
    /// 1.2s；无输入且尾巴衰减完自动跳过不烧电。
    private struct Comb {
        var buffer: [Float]
        var index = 0
        var filterState: Float = 0
        mutating func process(_ input: Float) -> Float {
            let out = buffer[index]
            // 低通反馈（阻尼），高频衰减更快更自然
            filterState = out * 0.28 + filterState * 0.72
            buffer[index] = input + filterState * 0.82
            index += 1
            if index == buffer.count { index = 0 }
            return out
        }
    }
    private struct Allpass {
        var buffer: [Float]
        var index = 0
        mutating func process(_ input: Float) -> Float {
            let buffered = buffer[index]
            let out = buffered - input * 0.5
            buffer[index] = input + buffered * 0.5
            index += 1
            if index == buffer.count { index = 0 }
            return out
        }
    }
    private var combsL: [Comb] = []
    private var combsR: [Comb] = []
    private var allpassL: [Allpass] = []
    private var allpassR: [Allpass] = []
    private var reverbTailEnergy: Float = 0

    private func ensureReverb() {
        guard combsL.isEmpty else { return }
        let scale = sampleRate / 44_100
        func len(_ base: Int, _ spread: Int) -> Int {
            max(16, Int(Double(base + spread) * scale))
        }
        let combBase = [1116, 1188, 1277, 1356]
        combsL = combBase.map {
            Comb(buffer: [Float](repeating: 0, count: len($0, 0)))
        }
        combsR = combBase.map {
            Comb(buffer: [Float](repeating: 0, count: len($0, 23)))
        }
        allpassL = [556, 441].map {
            Allpass(buffer: [Float](repeating: 0, count: len($0, 0)))
        }
        allpassR = [556, 441].map {
            Allpass(buffer: [Float](repeating: 0, count: len($0, 23)))
        }
    }
    private var sampleRate = 44_100.0

    init() {
        NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine, queue: .main) { [weak self] _ in
            guard let self, self.isRunning else { return }
            self.isRunning = false
            _ = self.startIfNeeded()
        }
    }

    @discardableResult
    func startIfNeeded() -> Bool {
        if isRunning, engine.isRunning { return true }
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default)
            // 20ms 缓冲：播放非实时演奏，唤醒减半省电
            try session.setPreferredIOBufferDuration(0.02)
            try session.setActive(true)
        } catch {
            return false
        }
        sampleRate = session.sampleRate > 0 ? session.sampleRate : 44_100
        if sourceNode == nil {
            guard let format = AVAudioFormat(
                standardFormatWithSampleRate: sampleRate,
                channels: 2) else { return false }
            let node = AVAudioSourceNode(format: format) {
                [weak self] _, _, frameCount, bufferList in
                guard let self else { return noErr }
                self.render(frameCount: Int(frameCount),
                            bufferList: bufferList)
                return noErr
            }
            engine.attach(node)
            engine.connect(node, to: engine.mainMixerNode, format: format)
            sourceNode = node
        }
        ensureReverb()
        engine.prepare()
        do {
            try engine.start()
            isRunning = true
            return true
        } catch {
            isRunning = false
            return false
        }
    }

    func stopEngine() {
        stopAll()
        engine.stop()
        isRunning = false
    }

    /// mediaServicesWereReset 后重建图。
    func resetAfterMediaServicesReset() {
        engine.stop()
        if let node = sourceNode {
            engine.detach(node)
            sourceNode = nil
        }
        isRunning = false
        stopAll()
    }

    // MARK: 演奏接口（主线程调用）

    /// 音高频率 / 力度幅度查表（同公式预计算）：密集
    /// 调度时逐 note 不再两次 pow（主线程 tick 内）。
    private static let frequencyTable: [Double] = (0...127).map {
        440.0 * pow(2.0, Double($0 - 69) / 12.0)
    }
    private static let velocityTable: [Double] = (0...127).map {
        // 力度曲线：低力度不糊、高力度有冲击
        pow(Double(max(1, $0)) / 127.0, 1.35) * 0.42
    }

    func noteOn(channel: Int, pitch: Int, velocity: Int,
                instrument: CoreNBInstrument,
                delaySeconds: Double = 0) {
        let ch = min(15, max(0, channel))
        let clampedPitch = min(127, max(0, pitch))
        let freq = Self.frequencyTable[
            min(127, max(0, clampedPitch
                + instrument.octaveShift * 12))]
        let amp = Self.velocityTable[min(127, max(0, velocity))]
        os_unfair_lock_lock(&lock)
        // 同通道同音高重触发先掐旧声部；满了抢最老/最弱
        var slot = voices.firstIndex {
            $0.active && $0.channel == ch && $0.pitch == clampedPitch
        }
        if slot == nil {
            slot = voices.firstIndex { !$0.active }
        }
        if slot == nil {
            slot = voices.indices.min {
                voices[$0].envelope * voices[$0].amplitude
                    < voices[$1].envelope * voices[$1].amplitude
            }
        }
        if let index = slot {
            let pan = channelPan[ch]
            let angle = (pan + 1) * Double.pi / 4
            let recipe = instrument.recipe
            let h = recipe.harmonics
            let weightSum = h.0 + h.1 + h.2 + h.3
            let norm = weightSum > 0 ? 1.0 / weightSum : 0
            voices[index] = Voice(
                active: true, channel: ch, pitch: clampedPitch,
                instrument: instrument, phase: 0, frequency: freq,
                amplitude: amp, envelope: 0, age: 0,
                released: false, releaseAge: 0,
                noiseState: UInt64(clampedPitch &* 2654435761 &+ ch &+ 1),
                panLeft: cos(angle), panRight: sin(angle),
                h0: h.0 * norm, h1: h.1 * norm,
                h2: h.2 * norm, h3: h.3 * norm,
                decay: recipe.decay, sustain: recipe.sustain,
                delaySamples: max(0, Int(
                    delaySeconds * sampleRate)))
        }
        os_unfair_lock_unlock(&lock)
    }

    func noteOff(channel: Int, pitch: Int,
                 delaySeconds: Double = 0) {
        os_unfair_lock_lock(&lock)
        for index in voices.indices
        where voices[index].active
            && voices[index].channel == channel
            && voices[index].pitch == pitch
            && !voices[index].released
            && voices[index].releaseDelaySamples < 0 {
            if delaySeconds > 0.001 {
                voices[index].releaseDelaySamples = Int(
                    delaySeconds * sampleRate)
            } else {
                voices[index].released = true
                voices[index].releaseAge = 0
            }
        }
        os_unfair_lock_unlock(&lock)
    }

    func stopAll() {
        os_unfair_lock_lock(&lock)
        for index in voices.indices { voices[index].active = false }
        // 暂停/停播清混响尾巴，不残响
        reverbTailEnergy = 0
        // 原地清零不重分配（锁内分配会拖音频线程）
        // 左右 buffer 长度不同（右声道 spread），分开清
        for i in combsL.indices {
            for j in combsL[i].buffer.indices {
                combsL[i].buffer[j] = 0
            }
            for j in combsR[i].buffer.indices {
                combsR[i].buffer[j] = 0
            }
            combsL[i].filterState = 0
            combsR[i].filterState = 0
        }
        for i in allpassL.indices {
            for j in allpassL[i].buffer.indices {
                allpassL[i].buffer[j] = 0
            }
            for j in allpassR[i].buffer.indices {
                allpassR[i].buffer[j] = 0
            }
        }
        os_unfair_lock_unlock(&lock)
    }

    func stopChannel(_ channel: Int) {
        os_unfair_lock_lock(&lock)
        for index in voices.indices
        where voices[index].channel == channel {
            voices[index].active = false
        }
        os_unfair_lock_unlock(&lock)
    }

    func setChannelGain(_ channel: Int, _ value: Double) {
        guard (0...15).contains(channel) else { return }
        os_unfair_lock_lock(&lock)
        channelGain[channel] = min(1.5, max(0, value))
        os_unfair_lock_unlock(&lock)
    }

    func setChannelPan(_ channel: Int, _ value: Double) {
        guard (0...15).contains(channel) else { return }
        os_unfair_lock_lock(&lock)
        channelPan[channel] = min(1, max(-1, value))
        os_unfair_lock_unlock(&lock)
    }

    /// 弯音倍率（2^(半音/12)），作用于该通道全部在响声部。
    func setChannelBend(_ channel: Int, semitones: Double) {
        guard (0...15).contains(channel) else { return }
        os_unfair_lock_lock(&lock)
        channelBend[channel] = exp2(semitones / 12.0)
        os_unfair_lock_unlock(&lock)
    }

    func setMasterGain(_ value: Double) {
        os_unfair_lock_lock(&lock)
        masterGain = min(1.5, max(0, value))
        os_unfair_lock_unlock(&lock)
    }

    func resetChannelState() {
        os_unfair_lock_lock(&lock)
        for i in 0..<16 {
            channelGain[i] = 1
            channelPan[i] = 0
            channelBend[i] = 1
        }
        os_unfair_lock_unlock(&lock)
    }

    // MARK: 渲染（音频线程）

    private func render(frameCount: Int,
                        bufferList: UnsafeMutablePointer<AudioBufferList>) {
        let buffers = UnsafeMutableAudioBufferListPointer(bufferList)
        guard buffers.count >= 2,
              let leftRaw = buffers[0].mData,
              let rightRaw = buffers[1].mData else { return }
        let left = leftRaw.assumingMemoryBound(to: Float.self)
        let right = rightRaw.assumingMemoryBound(to: Float.self)
        guard os_unfair_lock_trylock(&lock) else {
            for frame in 0..<frameCount {
                left[frame] = 0
                right[frame] = 0
            }
            return
        }
        // 零声部且混响尾巴已衰减：整缓冲静音早退，
        // 暂停/空闲不空转渲染+tanh 烧电。
        if reverbTailEnergy <= 0.000_05,
           !voices.contains(where: { $0.active }) {
            for frame in 0..<frameCount {
                left[frame] = 0
                right[frame] = 0
            }
            os_unfair_lock_unlock(&lock)
            return
        }
        for frame in 0..<frameCount {
            left[frame] = 0
            right[frame] = 0
        }
        let dt = 1.0 / sampleRate
        let master = masterGain
        // 递推系数（每缓冲算一次，替代逐采样 exp）
        let releaseCoef = exp(-dt / 0.06)
        let sweepCoef = exp(-dt / 0.04)
        for index in voices.indices where voices[index].active {
            var voice = voices[index]
            let gain = channelGain[voice.channel] * master
            let bend = channelBend[voice.channel]
            let decayCoef = exp(-dt / max(0.05, voice.decay))
            let phaseInc = 2 * Double.pi * voice.frequency
                * bend * dt
            // 精确调度：未到点的声部整缓冲跳过
            if voice.delaySamples >= frameCount {
                voice.delaySamples -= frameCount
                voices[index] = voice
                continue
            }
            let startFrame = max(0, voice.delaySamples)
            voice.delaySamples = 0
            for frame in startFrame..<frameCount {
                if voice.releaseDelaySamples >= 0 {
                    if voice.releaseDelaySamples == 0 {
                        voice.released = true
                        voice.releaseDelaySamples = -1
                    } else {
                        voice.releaseDelaySamples -= 1
                    }
                }
                voice.age += dt
                // 包络：3ms attack -> 指数衰减到 sustain
                // （递推乘系数，与 exp 公式等价）
                if voice.age < 0.005 {
                    voice.envelope = voice.age / 0.005
                } else if voice.released {
                    voice.envelope *= releaseCoef
                    if voice.envelope < 0.0005 {
                        voice.active = false
                        break
                    }
                } else {
                    voice.decayLevel *= decayCoef
                    voice.envelope = voice.sustain
                        + (1 - voice.sustain)
                        * voice.decayLevel
                    if voice.sustain == 0,
                       voice.envelope < 0.0005 {
                        voice.active = false
                        break
                    }
                }
                var sample = 0.0
                if voice.instrument == .drum {
                    // 底鼓：正弦扫频 120->45Hz（递推）
                    voice.sweepLevel *= sweepCoef
                    let sweep = 45 + 75 * voice.sweepLevel
                    voice.phase += 2 * Double.pi * sweep * dt
                    if voice.phase >= 2 * Double.pi {
                        voice.phase -= 2 * Double.pi
                    }
                    sample = Double(sinf(Float(voice.phase)))
                } else if voice.instrument.isNoise {
                    voice.noiseState ^= voice.noiseState << 13
                    voice.noiseState ^= voice.noiseState >> 7
                    voice.noiseState ^= voice.noiseState << 17
                    // 有符号噪声 -1...1（旧版 0...2 带直流
                    // 偏置，鼓声发闷发炸）
                    sample = Double(Int32(bitPattern:
                        UInt32(truncatingIfNeeded:
                            voice.noiseState >> 32)))
                        / 2_147_483_648.0
                    if voice.instrument == .hat {
                        sample *= 0.5
                    }
                } else {
                    voice.phase += phaseInc
                    if voice.phase >= 2 * Double.pi {
                        voice.phase.formTruncatingRemainder(
                            dividingBy: 2 * Double.pi)
                    }
                    // 谐波用三角恒等式：只算 sin/cos 各
                    // 一次（Float 版，听感无差），权重已
                    // 在 noteOn 预归一化，逐采样无除法
                    let s1 = Double(sinf(Float(voice.phase)))
                    let c1 = Double(cosf(Float(voice.phase)))
                    let s2 = 2 * s1 * c1
                    let s3 = s1 * (3 - 4 * s1 * s1)
                    let s4 = 2 * s2 * (1 - 2 * s1 * s1)
                    sample = voice.h0 * s1 + voice.h1 * s2
                        + voice.h2 * s3 + voice.h3 * s4
                }
                let value = sample * voice.envelope
                    * voice.amplitude * gain
                left[frame] += Float(value * voice.panLeft)
                right[frame] += Float(value * voice.panRight)
            }
            voices[index] = voice
        }
        // 混响：干声入 comb/allpass，湿声 18% 回混。
        // 静音且尾巴衰减完跳过，不常驻烧电。
        if !combsL.isEmpty {
            var peak: Float = 0
            for frame in 0..<frameCount {
                peak = max(peak, abs(left[frame]),
                           abs(right[frame]))
            }
            reverbTailEnergy = max(
                peak, reverbTailEnergy * 0.92)
            if reverbTailEnergy > 0.000_05 {
                for frame in 0..<frameCount {
                    let inL = left[frame] * 0.25
                    let inR = right[frame] * 0.25
                    var wetL: Float = 0
                    var wetR: Float = 0
                    for i in combsL.indices {
                        wetL += combsL[i].process(inL)
                        wetR += combsR[i].process(inR)
                    }
                    wetL *= 0.25
                    wetR *= 0.25
                    for i in allpassL.indices {
                        wetL = allpassL[i].process(wetL)
                        wetR = allpassR[i].process(wetR)
                    }
                    left[frame] += wetL * 0.18
                    right[frame] += wetR * 0.18
                }
            }
        }
        // tanh 软限幅防爆音（0.85 驱动更柔，少压扁；
        // Float 版逐帧，免 Double 往返）
        for frame in 0..<frameCount {
            left[frame] = tanhf(left[frame] * 0.85) / 0.85 * 0.92
            right[frame] = tanhf(right[frame] * 0.85) / 0.85 * 0.92
        }
        os_unfair_lock_unlock(&lock)
    }
}
