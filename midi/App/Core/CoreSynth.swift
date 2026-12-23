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
    var recipe: (harmonics: [Double], decay: Double, sustain: Double) {
        switch self {
        case .harp: return ([1, 0.45, 0.18, 0.06], 1.8, 0.0)
        case .bass: return ([1, 0.25, 0.08, 0.0], 1.6, 0.0)
        case .bell: return ([1, 0.6, 0.35, 0.2], 2.6, 0.0)
        case .flute: return ([1, 0.12, 0.03, 0.0], 0.25, 0.75)
        case .guitar: return ([1, 0.5, 0.25, 0.1], 1.4, 0.0)
        case .xylophone: return ([1, 0.35, 0.1, 0.0], 0.9, 0.0)
        case .ironXylophone: return ([1, 0.55, 0.3, 0.12], 1.6, 0.0)
        case .bit: return ([1, 0.33, 0.2, 0.14], 0.3, 0.6)
        case .banjo: return ([1, 0.6, 0.3, 0.15], 0.8, 0.0)
        case .pling: return ([1, 0.2, 0.05, 0.0], 2.2, 0.0)
        case .didgeridoo: return ([1, 0.7, 0.45, 0.3], 0.4, 0.65)
        case .cowBell: return ([1, 0.8, 0.5, 0.25], 0.7, 0.0)
        case .drum, .snare, .hat: return ([1, 0, 0, 0], 0.25, 0.0)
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
    }

    private var voices = [Voice](repeating: Voice(), count: 64)
    private var channelGain = [Double](repeating: 1, count: 16)
    private var channelPan = [Double](repeating: 0, count: 16)
    private var channelBend = [Double](repeating: 1, count: 16)
    private var masterGain = 1.0
    private var lock = os_unfair_lock_s()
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
            try session.setPreferredIOBufferDuration(0.01)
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

    func noteOn(channel: Int, pitch: Int, velocity: Int,
                instrument: CoreNBInstrument) {
        let ch = min(15, max(0, channel))
        let clampedPitch = min(127, max(0, pitch))
        let freq = 440.0 * pow(2.0,
            Double(clampedPitch - 69 + instrument.octaveShift * 12) / 12.0)
        // 力度曲线：低力度不糊、高力度有冲击
        let amp = pow(Double(min(127, max(1, velocity))) / 127.0, 1.35)
            * 0.5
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
            voices[index] = Voice(
                active: true, channel: ch, pitch: clampedPitch,
                instrument: instrument, phase: 0, frequency: freq,
                amplitude: amp, envelope: 0, age: 0,
                released: false, releaseAge: 0,
                noiseState: UInt64(clampedPitch &* 2654435761 &+ ch &+ 1),
                panLeft: cos(angle), panRight: sin(angle))
        }
        os_unfair_lock_unlock(&lock)
    }

    func noteOff(channel: Int, pitch: Int) {
        os_unfair_lock_lock(&lock)
        for index in voices.indices
        where voices[index].active
            && voices[index].channel == channel
            && voices[index].pitch == pitch
            && !voices[index].released {
            voices[index].released = true
            voices[index].releaseAge = 0
        }
        os_unfair_lock_unlock(&lock)
    }

    func stopAll() {
        os_unfair_lock_lock(&lock)
        for index in voices.indices { voices[index].active = false }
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
        channelBend[channel] = pow(2.0, semitones / 12.0)
        os_unfair_lock_unlock(&lock)
    }

    func setMasterGain(_ value: Double) {
        os_unfair_lock_lock(&lock)
        masterGain = min(1.5, max(0, value))
        os_unfair_lock_unlock(&lock)
    }

    func resetChannelState() {
        os_unfair_lock_lock(&lock)
        channelGain = [Double](repeating: 1, count: 16)
        channelPan = [Double](repeating: 0, count: 16)
        channelBend = [Double](repeating: 1, count: 16)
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
        for frame in 0..<frameCount {
            left[frame] = 0
            right[frame] = 0
        }
        guard os_unfair_lock_trylock(&lock) else { return }
        let dt = 1.0 / sampleRate
        let master = masterGain
        for index in voices.indices where voices[index].active {
            var voice = voices[index]
            let recipe = voice.instrument.recipe
            let gain = channelGain[voice.channel] * master
            let bend = channelBend[voice.channel]
            for frame in 0..<frameCount {
                voice.age += dt
                // 包络：3ms attack -> 指数衰减到 sustain
                if voice.age < 0.003 {
                    voice.envelope = voice.age / 0.003
                } else if voice.released {
                    voice.releaseAge += dt
                    let release = exp(-voice.releaseAge / 0.06)
                    voice.envelope = max(0, voice.envelope * release)
                    if voice.envelope < 0.0005 {
                        voice.active = false
                        break
                    }
                } else {
                    let decayed = exp(-(voice.age - 0.003)
                                      / max(0.05, recipe.decay))
                    voice.envelope = recipe.sustain
                        + (1 - recipe.sustain) * decayed
                    if recipe.sustain == 0, voice.envelope < 0.0005 {
                        voice.active = false
                        break
                    }
                }
                var sample = 0.0
                if voice.instrument == .drum {
                    // 底鼓：正弦扫频 120->45Hz
                    let sweep = 45 + 75 * exp(-voice.age / 0.04)
                    voice.phase += 2 * Double.pi * sweep * dt
                    sample = sin(voice.phase)
                } else if voice.instrument.isNoise {
                    voice.noiseState ^= voice.noiseState << 13
                    voice.noiseState ^= voice.noiseState >> 7
                    voice.noiseState ^= voice.noiseState << 17
                    sample = Double(Int64(bitPattern:
                        voice.noiseState & 0xFFFF_FFFF)) / 2_147_483_648.0
                    if voice.instrument == .hat {
                        sample *= 0.5
                    }
                } else {
                    voice.phase += 2 * Double.pi * voice.frequency
                        * bend * dt
                    if voice.phase > 2 * Double.pi * 4096 {
                        voice.phase.formTruncatingRemainder(
                            dividingBy: 2 * Double.pi)
                    }
                    var harmonicSum = 0.0
                    var weightSum = 0.0
                    for (order, weight) in recipe.harmonics.enumerated()
                    where weight > 0 {
                        harmonicSum += weight
                            * sin(voice.phase * Double(order + 1))
                        weightSum += weight
                    }
                    sample = weightSum > 0
                        ? harmonicSum / weightSum : 0
                }
                let value = sample * voice.envelope
                    * voice.amplitude * gain
                left[frame] += Float(value * voice.panLeft)
                right[frame] += Float(value * voice.panRight)
            }
            voices[index] = voice
        }
        // tanh 软限幅防爆音
        for frame in 0..<frameCount {
            left[frame] = Float(tanh(Double(left[frame])))
            right[frame] = Float(tanh(Double(right[frame])))
        }
        os_unfair_lock_unlock(&lock)
    }
}
