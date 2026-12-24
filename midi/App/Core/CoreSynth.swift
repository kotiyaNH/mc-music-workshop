import AVFoundation
import Foundation

// MARK: - Core 音符盒合成器（全重写路1）
// AVAudioSourceNode 实时声部混音：64 声部、谐波配方音色、
// 噪声鼓、每通道增益/声像/弯音、主音量。渲染线程只碰
// unfair_lock 保护的声部表，不分配内存。
//
// 刺音根治（2026-12-24）：
// - 旧 tanh 限幅上限 0.92/0.85=1.08>1.0，多声部叠加仍
//   硬削波；且 tanh 对小信号也全程失真。改软膝限幅：
//   0.72 以下直通，以上渐近 0.98，永不越界。
// - 无声部数补偿：64 声部各 0.42 峰值直加必爆。改
//   力度峰值 0.34 + 按活跃声部数平滑增益补偿。
// - 高音谐波越 Nyquist 折叠成不谐和假音：noteOn 按
//   频率对 2/3/4 次谐波做抗混叠渐隐。
// - 白噪声鼓全频带直出刺耳：改一阶低通整形+降幅。
// - 线性起音折点/抢声部瞬断/停声瞬断产生 click：
//   起音改 smoothstep，抢占保留旧声部 1.5ms 淡出尾，
//   stopAll/stopChannel 改快速释放而非瞬断。
// - 混响 comb 反馈 0.82 共振增益过大金属刺响：反馈
//   0.78、输入 0.20、湿声 0.14。
// - 采样率变化（耳机/蓝牙切换）旧版只改 sampleRate
//   不重建节点，渲染 dt 与节点格式不一致走重采样
//   且音高漂移：改率时停引擎重建节点+混响。
//
// 效率：渲染全程 Float；振荡器改复数旋转递推（逐
// 采样 4 乘 2 加，替代 sinf+cosf 与取模除法），每
// 缓冲归一化防漂移；包络/衰减/相位增量 noteOn 预
// 算；混响缓冲改裸指针（免数组边界/CoW 检查）；
// 清零/静音用指针 update（memset）；混响+增益+限幅
// 合并一趟；活跃声部计数免逐缓冲全扫判空；声像
// cos/sin 在 setChannelPan 缓存，noteOn 锁内只做
// 找槽+赋值，缩短持锁（渲染 trylock 失败=整缓冲
// 静音 dropout）。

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
    var recipe: (harmonics: (Float, Float, Float, Float),
                 decay: Float, sustain: Float) {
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
        /// 复数旋转振荡器状态（sin/cos），逐采样旋转
        /// 递推；每缓冲归一化。底鼓扫频另用 phase。
        var oscSin: Float = 0
        var oscCos: Float = 1
        var phase: Float = 0
        /// 基频相位增量（弧度/采样，不含弯音，noteOn 算好）
        var phaseInc: Float = 0
        var amplitude: Float = 0   // 峰值（力度曲线后）
        var envelope: Float = 0
        /// 起音进度 0...1 与步进（smoothstep 包络）
        var attackProgress: Float = 1
        var attackInc: Float = 0
        var released = false
        /// stopAll/stopChannel 快速释放（8ms），免瞬断 click
        var fastRelease = false
        var noiseState: UInt64 = 0x2545_f491
        var noiseLP: Float = 0
        var noiseAlpha: Float = 0
        var noiseGain: Float = 1
        var panLeft: Float = 0.707
        var panRight: Float = 0.707
        /// 包络衰减递推 exp(-t/decay)：逐采样乘系数
        /// 替代 exp()；系数 noteOn 预算。
        var decayLevel: Float = 1
        var decayCoef: Float = 1
        /// 底鼓扫频递推状态 exp(-t/0.04)
        var sweepLevel: Float = 1
        /// 预归一化+抗混叠谐波权重（noteOn 算好）
        var h0: Float = 1
        var h1: Float = 0
        var h2: Float = 0
        var h3: Float = 0
        var sustain: Float = 0
        /// 精确调度延迟（采样）：调度提前 120ms 入队，
        /// 声部到点才发声，消灭音符提前/和弦散开。
        var delaySamples = 0
        /// 延迟释放（采样）：noteOff 同样到点执行。
        var releaseDelaySamples = -1
        /// 抢占旧声部的淡出尾（防瞬断 click）
        var fadeLeft: Float = 0
        var fadeRight: Float = 0
        var fadeStepLeft: Float = 0
        var fadeStepRight: Float = 0
        var fadeSamples = 0
        /// 上一帧实际输出（抢占时作淡出尾起点）
        var lastLeft: Float = 0
        var lastRight: Float = 0
    }

    private var voices = [Voice](repeating: Voice(), count: 64)
    private var activeCount = 0
    private var channelGain = [Float](repeating: 1, count: 16)
    private var channelPanLeft = [Float](repeating: 0.7071, count: 16)
    private var channelPanRight = [Float](repeating: 0.7071, count: 16)
    private var channelBend = [Float](repeating: 1, count: 16)
    private var masterGain: Float = 1
    /// 声部数增益补偿的平滑状态（防泵动）
    private var polyGain: Float = 1
    /// trylock 失败时上一帧输出，斜坡衰减免阶跃 click
    private var lastOutputLeft: Float = 0
    private var lastOutputRight: Float = 0
    private var lock = os_unfair_lock_s()

    // MARK: 混响（Schroeder：4 comb + 2 allpass/声道）
    /// 干声太干是音质差主因之一。湿声 14%，尾巴约
    /// 1.2s；无输入且尾巴衰减完自动跳过不烧电。
    /// 缓冲裸指针：渲染逐采样免数组边界/CoW 检查，
    /// 清零走 update(repeating:) 即 memset。分配只在
    /// ensureReverb（主线程），deinit/改采样率时释放。
    private struct Comb {
        var buffer: UnsafeMutablePointer<Float>
        var count: Int
        var index = 0
        var filterState: Float = 0
        mutating func process(_ input: Float) -> Float {
            let out = buffer[index]
            // 低通反馈（阻尼），高频衰减更快更自然；
            // 反馈 0.78（旧 0.82 共振峰过高金属刺响）
            filterState = out * 0.28 + filterState * 0.72
            buffer[index] = input + filterState * 0.78
            index += 1
            if index == count { index = 0 }
            return out
        }
    }
    private struct Allpass {
        var buffer: UnsafeMutablePointer<Float>
        var count: Int
        var index = 0
        mutating func process(_ input: Float) -> Float {
            let buffered = buffer[index]
            let out = buffered - input * 0.5
            buffer[index] = input + buffered * 0.5
            index += 1
            if index == count { index = 0 }
            return out
        }
    }
    private var combsL: [Comb] = []
    private var combsR: [Comb] = []
    private var allpassL: [Allpass] = []
    private var allpassR: [Allpass] = []
    private var reverbTailEnergy: Float = 0
    /// stopAll 只置标记，渲染线程下一缓冲开头清尾巴：
    /// 旧版锁内逐元素清 7000+ Float，持锁拖到渲染
    /// trylock 失败整缓冲静音。
    private var reverbClearPending = false

    private func ensureReverb() {
        guard combsL.isEmpty else { return }
        let scale = sampleRate / 44_100
        func len(_ base: Int, _ spread: Int) -> Int {
            max(16, Int(Double(base + spread) * scale))
        }
        func makeComb(_ base: Int, _ spread: Int) -> Comb {
            let count = len(base, spread)
            let buffer = UnsafeMutablePointer<Float>
                .allocate(capacity: count)
            buffer.initialize(repeating: 0, count: count)
            return Comb(buffer: buffer, count: count)
        }
        func makeAllpass(_ base: Int, _ spread: Int) -> Allpass {
            let count = len(base, spread)
            let buffer = UnsafeMutablePointer<Float>
                .allocate(capacity: count)
            buffer.initialize(repeating: 0, count: count)
            return Allpass(buffer: buffer, count: count)
        }
        let combBase = [1116, 1188, 1277, 1356]
        combsL = combBase.map { makeComb($0, 0) }
        combsR = combBase.map { makeComb($0, 23) }
        allpassL = [556, 441].map { makeAllpass($0, 0) }
        allpassR = [556, 441].map { makeAllpass($0, 23) }
    }

    /// 释放混响缓冲（改采样率/deinit；调用方保证
    /// 渲染线程不在跑：引擎已停或对象将销毁）。
    private func teardownReverb() {
        for comb in combsL + combsR {
            comb.buffer.deinitialize(count: comb.count)
            comb.buffer.deallocate()
        }
        for allpass in allpassL + allpassR {
            allpass.buffer.deinitialize(count: allpass.count)
            allpass.buffer.deallocate()
        }
        combsL = []
        combsR = []
        allpassL = []
        allpassR = []
        reverbTailEnergy = 0
        reverbClearPending = false
    }

    private var sampleRate = 44_100.0
    private var nodeSampleRate = 0.0

    init() {
        NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine, queue: .main) { [weak self] _ in
            guard let self, self.isRunning else { return }
            self.isRunning = false
            _ = self.startIfNeeded()
        }
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
        engine.stop()
        teardownReverb()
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
        let sessionRate = session.sampleRate > 0
            ? session.sampleRate : 44_100
        if sourceNode != nil,
           abs(nodeSampleRate - sessionRate) > 1 {
            // 采样率变了（换耳机/蓝牙）：旧版只改
            // sampleRate，渲染 dt 与节点格式不一致，
            // 靠混音器重采样且音高/包络全漂。停引擎
            // 重建节点与混响，声部清掉防旧率参数残留。
            engine.stop()
            if let node = sourceNode {
                engine.detach(node)
                sourceNode = nil
            }
            os_unfair_lock_lock(&lock)
            for index in voices.indices {
                voices[index].active = false
            }
            activeCount = 0
            teardownReverb()
            os_unfair_lock_unlock(&lock)
        }
        if sourceNode == nil {
            sampleRate = sessionRate
            nodeSampleRate = sessionRate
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
            nodeSampleRate = 0
        }
        isRunning = false
        stopAll()
    }

    // MARK: 演奏接口（主线程调用）

    /// 音高频率 / 力度幅度查表（同公式预计算）：密集
    /// 调度时逐 note 不再两次 pow（主线程 tick 内）。
    /// 力度峰值 0.34（旧 0.42，多声部叠加留余量；
    /// 声部数补偿与软膝限幅再兜底）。
    private static let frequencyTable: [Float] = (0...127).map {
        Float(440.0 * pow(2.0, Double($0 - 69) / 12.0))
    }
    private static let velocityTable: [Float] = (0...127).map {
        // 力度曲线：低力度不糊、高力度有冲击
        Float(pow(Double(max(1, $0)) / 127.0, 1.35)) * 0.34
    }

    func noteOn(channel: Int, pitch: Int, velocity: Int,
                instrument: CoreNBInstrument,
                delaySeconds: Double = 0) {
        // 全部预计算在锁外，锁内只找槽+赋值（持锁越
        // 短，渲染 trylock 失败静音 dropout 越少）。
        let ch = min(15, max(0, channel))
        let clampedPitch = min(127, max(0, pitch))
        let freq = Self.frequencyTable[
            min(127, max(0, clampedPitch
                + instrument.octaveShift * 12))]
        let amp = Self.velocityTable[min(127, max(0, velocity))]
        let recipe = instrument.recipe
        let h = recipe.harmonics
        // 抗混叠：谐波频率逼近 Nyquist 时渐隐，越界
        // 归零（旧版高音 3/4 次谐波折叠成刺耳假音）。
        let nyquist = Float(sampleRate) * 0.5
        func antiAlias(_ harmonic: Float) -> Float {
            let f = freq * harmonic
            if f >= nyquist { return 0 }
            let fadeStart = nyquist * 0.82
            if f <= fadeStart { return 1 }
            return (nyquist - f) / (nyquist - fadeStart)
        }
        let w0 = h.0
        let w1 = h.1 * antiAlias(2)
        let w2 = h.2 * antiAlias(3)
        let w3 = h.3 * antiAlias(4)
        let weightSum = w0 + w1 + w2 + w3
        let norm: Float = weightSum > 0 ? 1 / weightSum : 0
        let dt = Float(1.0 / sampleRate)
        // 起音：打击 3ms、乐音 6ms smoothstep（旧
        // 5ms 线性，折点 click 且鼓无冲击区分）
        let attackSeconds: Float =
            (instrument.isNoise || instrument == .drum)
            ? 0.003 : 0.006
        // 噪声整形：低通系数+补偿增益（白噪声直出
        // 全频带刺耳；hat 仍亮但降幅）
        let noiseAlpha: Float = instrument == .hat ? 0.55
            : instrument == .snare ? 0.32 : 0
        let noiseGain: Float = instrument == .hat ? 0.5
            : instrument == .snare ? 1.7 : 1
        let delaySamples = max(0, Int(delaySeconds * sampleRate))
        os_unfair_lock_lock(&lock)
        // 同通道同音高重触发先掐旧声部；满了抢最弱
        var slot = -1
        for index in voices.indices
        where voices[index].active
            && voices[index].channel == ch
            && voices[index].pitch == clampedPitch {
            slot = index
            break
        }
        if slot < 0 {
            for index in voices.indices
            where !voices[index].active {
                slot = index
                break
            }
        }
        if slot < 0 {
            var weakest: Float = .greatestFiniteMagnitude
            for index in voices.indices {
                let level = voices[index].envelope
                    * voices[index].amplitude
                if level < weakest {
                    weakest = level
                    slot = index
                }
            }
        }
        let old = voices[slot]
        if !old.active { activeCount += 1 }
        // 抢占正在发声的声部：旧输出 1.5ms 线性淡出，
        // 不瞬断到零（click 根源之一）
        let fadeSamples = old.active
            && (abs(old.lastLeft) > 0.001
                || abs(old.lastRight) > 0.001)
            ? max(16, Int(sampleRate * 0.0015)) : 0
        let fadeStep: Float = fadeSamples > 0
            ? 1 / Float(fadeSamples) : 0
        voices[slot] = Voice(
            active: true, channel: ch, pitch: clampedPitch,
            instrument: instrument,
            phaseInc: 2 * Float.pi * freq * dt,
            amplitude: amp, envelope: 0,
            attackProgress: 0,
            attackInc: dt / attackSeconds,
            noiseState: UInt64(clampedPitch &* 2654435761 &+ ch &+ 1),
            noiseAlpha: noiseAlpha, noiseGain: noiseGain,
            panLeft: channelPanLeft[ch],
            panRight: channelPanRight[ch],
            decayCoef: expf(-dt / max(0.05, recipe.decay)),
            h0: w0 * norm, h1: w1 * norm,
            h2: w2 * norm, h3: w3 * norm,
            sustain: recipe.sustain,
            delaySamples: delaySamples,
            fadeLeft: fadeSamples > 0 ? old.lastLeft : 0,
            fadeRight: fadeSamples > 0 ? old.lastRight : 0,
            fadeStepLeft: fadeSamples > 0
                ? old.lastLeft * fadeStep : 0,
            fadeStepRight: fadeSamples > 0
                ? old.lastRight * fadeStep : 0,
            fadeSamples: fadeSamples)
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
            }
        }
        os_unfair_lock_unlock(&lock)
    }

    func stopAll() {
        os_unfair_lock_lock(&lock)
        if engine.isRunning {
            // 快速释放（8ms）而非瞬断，暂停不 click；
            // 延迟未发声的声部直接取消
            for index in voices.indices
            where voices[index].active {
                if voices[index].delaySamples > 0 {
                    voices[index].active = false
                    activeCount -= 1
                } else {
                    voices[index].released = true
                    voices[index].fastRelease = true
                    voices[index].releaseDelaySamples = -1
                }
            }
        } else {
            for index in voices.indices {
                voices[index].active = false
            }
            activeCount = 0
        }
        // 暂停/停播清混响尾巴，不残响（渲染线程执行）
        reverbTailEnergy = 0
        reverbClearPending = true
        os_unfair_lock_unlock(&lock)
    }

    func stopChannel(_ channel: Int) {
        os_unfair_lock_lock(&lock)
        for index in voices.indices
        where voices[index].active
            && voices[index].channel == channel {
            if engine.isRunning, voices[index].delaySamples == 0 {
                voices[index].released = true
                voices[index].fastRelease = true
                voices[index].releaseDelaySamples = -1
            } else {
                voices[index].active = false
                activeCount -= 1
            }
        }
        os_unfair_lock_unlock(&lock)
    }

    func setChannelGain(_ channel: Int, _ value: Double) {
        guard (0...15).contains(channel) else { return }
        os_unfair_lock_lock(&lock)
        channelGain[channel] = Float(min(1, max(0, value)))
        os_unfair_lock_unlock(&lock)
    }

    func setChannelPan(_ channel: Int, _ value: Double) {
        guard (0...15).contains(channel) else { return }
        // cos/sin 在此缓存，noteOn 不再逐音算三角
        let angle = (min(1, max(-1, value)) + 1) * Double.pi / 4
        os_unfair_lock_lock(&lock)
        channelPanLeft[channel] = Float(cos(angle))
        channelPanRight[channel] = Float(sin(angle))
        os_unfair_lock_unlock(&lock)
    }

    /// 弯音倍率（2^(半音/12)），作用于该通道全部在响声部。
    func setChannelBend(_ channel: Int, semitones: Double) {
        guard (0...15).contains(channel) else { return }
        let bend = exp2f(Float(semitones) / 12)
        os_unfair_lock_lock(&lock)
        channelBend[channel] = bend
        os_unfair_lock_unlock(&lock)
    }

    func setMasterGain(_ value: Double) {
        os_unfair_lock_lock(&lock)
        masterGain = Float(min(1, max(0, value)))
        os_unfair_lock_unlock(&lock)
    }

    func resetChannelState() {
        os_unfair_lock_lock(&lock)
        for i in 0..<16 {
            channelGain[i] = 1
            channelPanLeft[i] = 0.7071
            channelPanRight[i] = 0.7071
            channelBend[i] = 1
        }
        os_unfair_lock_unlock(&lock)
    }

    // MARK: 渲染（音频线程）

    /// 软膝限幅：|x|<=0.72 直通（小信号零失真），
    /// 以上 C1 连续渐近 0.98，永不硬削波；除法只
    /// 在超膝帧执行（旧 tanhf 逐帧全算且上限>1）。
    @inline(__always)
    private func softLimit(_ x: Float) -> Float {
        let knee: Float = 0.72
        let ceiling: Float = 0.98
        let magnitude = abs(x)
        if magnitude <= knee { return x }
        let head = ceiling - knee
        let limited = ceiling
            - head * head / (magnitude - knee + head)
        return x < 0 ? -limited : limited
    }

    private func render(frameCount: Int,
                        bufferList: UnsafeMutablePointer<AudioBufferList>) {
        let buffers = UnsafeMutableAudioBufferListPointer(bufferList)
        guard buffers.count >= 2,
              let leftRaw = buffers[0].mData,
              let rightRaw = buffers[1].mData else { return }
        let left = leftRaw.assumingMemoryBound(to: Float.self)
        let right = rightRaw.assumingMemoryBound(to: Float.self)
        guard os_unfair_lock_trylock(&lock) else {
            // 主线程正持锁（极短）：上一帧斜坡衰减
            // 输出，免阶跃到零再阶跃回来双 click
            let step = 1 / Float(max(1, frameCount))
            var fade: Float = 1
            for frame in 0..<frameCount {
                fade -= step
                left[frame] = lastOutputLeft * fade
                right[frame] = lastOutputRight * fade
            }
            return
        }
        if reverbClearPending {
            reverbClearPending = false
            for i in combsL.indices {
                combsL[i].buffer.update(
                    repeating: 0, count: combsL[i].count)
                combsR[i].buffer.update(
                    repeating: 0, count: combsR[i].count)
                combsL[i].filterState = 0
                combsR[i].filterState = 0
            }
            for i in allpassL.indices {
                allpassL[i].buffer.update(
                    repeating: 0, count: allpassL[i].count)
                allpassR[i].buffer.update(
                    repeating: 0, count: allpassR[i].count)
            }
        }
        // 零声部且混响尾巴已衰减：整缓冲静音早退，
        // 暂停/空闲不空转渲染烧电。
        if activeCount == 0, reverbTailEnergy <= 0.000_05 {
            left.update(repeating: 0, count: frameCount)
            right.update(repeating: 0, count: frameCount)
            lastOutputLeft = 0
            lastOutputRight = 0
            polyGain = 1
            os_unfair_lock_unlock(&lock)
            return
        }
        left.update(repeating: 0, count: frameCount)
        right.update(repeating: 0, count: frameCount)
        let dt = Float(1.0 / sampleRate)
        let master = masterGain
        // 递推系数（每缓冲算一次，替代逐采样 exp）
        let releaseCoef = expf(-dt / 0.06)
        let fastReleaseCoef = expf(-dt / 0.008)
        let sweepCoef = expf(-dt / 0.04)
        let drumCoef = 2 * Float.pi * dt
        for index in voices.indices where voices[index].active {
            var voice = voices[index]
            // 抢占淡出尾独立于新声部延迟先行衰减
            if voice.fadeSamples > 0 {
                let frames = min(frameCount, voice.fadeSamples)
                for frame in 0..<frames {
                    voice.fadeLeft -= voice.fadeStepLeft
                    voice.fadeRight -= voice.fadeStepRight
                    left[frame] += voice.fadeLeft
                    right[frame] += voice.fadeRight
                }
                voice.fadeSamples -= frames
            }
            // 精确调度：未到点的声部整缓冲跳过
            if voice.delaySamples >= frameCount {
                voice.delaySamples -= frameCount
                voices[index] = voice
                continue
            }
            let startFrame = max(0, voice.delaySamples)
            voice.delaySamples = 0
            let gain = channelGain[voice.channel] * master
                * voice.amplitude
            let bend = channelBend[voice.channel]
            // 旋转振荡器步进（每缓冲算一次 cos/sin）
            let inc = voice.phaseInc * bend
            let rotCos = cosf(inc)
            let rotSin = sinf(inc)
            // 归一化防 Float 递推幅值漂移
            let magnitude = sqrtf(voice.oscSin * voice.oscSin
                + voice.oscCos * voice.oscCos)
            if magnitude > 0.0001 {
                voice.oscSin /= magnitude
                voice.oscCos /= magnitude
            }
            let isDrum = voice.instrument == .drum
            let isNoise = voice.instrument.isNoise
            for frame in startFrame..<frameCount {
                if voice.releaseDelaySamples >= 0 {
                    if voice.releaseDelaySamples == 0 {
                        voice.released = true
                        voice.releaseDelaySamples = -1
                    } else {
                        voice.releaseDelaySamples -= 1
                    }
                }
                // 包络：smoothstep 起音 -> 指数衰减到
                // sustain；释放乘递推系数（与 exp 等价）
                if voice.released {
                    voice.envelope *= voice.fastRelease
                        ? fastReleaseCoef : releaseCoef
                    if voice.envelope < 0.0005 {
                        voice.active = false
                        activeCount -= 1
                        break
                    }
                } else if voice.attackProgress < 1 {
                    voice.attackProgress += voice.attackInc
                    let t = min(1, voice.attackProgress)
                    voice.envelope = t * t * (3 - 2 * t)
                } else {
                    voice.decayLevel *= voice.decayCoef
                    voice.envelope = voice.sustain
                        + (1 - voice.sustain)
                        * voice.decayLevel
                    if voice.sustain == 0,
                       voice.envelope < 0.0005 {
                        voice.active = false
                        activeCount -= 1
                        break
                    }
                }
                var sample: Float = 0
                if isDrum {
                    // 底鼓：正弦扫频 120->45Hz（递推）
                    voice.sweepLevel *= sweepCoef
                    let sweep = 45 + 75 * voice.sweepLevel
                    voice.phase += sweep * drumCoef
                    if voice.phase >= 2 * Float.pi {
                        voice.phase -= 2 * Float.pi
                    }
                    sample = sinf(voice.phase)
                } else if isNoise {
                    voice.noiseState ^= voice.noiseState << 13
                    voice.noiseState ^= voice.noiseState >> 7
                    voice.noiseState ^= voice.noiseState << 17
                    // 有符号噪声 -1...1，一阶低通整形
                    // 削全频带刺耳高频（增益已补偿）
                    let white = Float(Int32(bitPattern:
                        UInt32(truncatingIfNeeded:
                            voice.noiseState >> 32)))
                        * (1.0 / 2_147_483_648.0)
                    voice.noiseLP += voice.noiseAlpha
                        * (white - voice.noiseLP)
                    sample = voice.noiseLP * voice.noiseGain
                } else {
                    // 复数旋转一步，谐波用三角恒等式
                    let s = voice.oscSin * rotCos
                        + voice.oscCos * rotSin
                    let c = voice.oscCos * rotCos
                        - voice.oscSin * rotSin
                    voice.oscSin = s
                    voice.oscCos = c
                    let s2 = 2 * s * c
                    let s3 = s * (3 - 4 * s * s)
                    let s4 = 2 * s2 * (1 - 2 * s * s)
                    sample = voice.h0 * s + voice.h1 * s2
                        + voice.h2 * s3 + voice.h3 * s4
                }
                let value = sample * voice.envelope * gain
                voice.lastLeft = value * voice.panLeft
                voice.lastRight = value * voice.panRight
                left[frame] += voice.lastLeft
                right[frame] += voice.lastRight
            }
            voices[index] = voice
        }
        // 声部数增益补偿：6 声部内全增益，之上按
        // sqrt(6/n) 压（32 声部 0.43、64 声部 0.31），
        // 平滑防泵动，缓冲内线性斜坡免阶跃。
        let targetGain: Float = activeCount <= 6 ? 1
            : max(0.31, sqrtf(6 / Float(activeCount)))
        let gainStart = polyGain
        let smoothing: Float = targetGain < polyGain ? 0.4 : 0.08
        polyGain += (targetGain - polyGain) * smoothing
        let gainStep = (polyGain - gainStart)
            / Float(max(1, frameCount))
        // 混响+增益+限幅一趟：干声入 comb/allpass，
        // 湿声 14% 回混；尾巴能量由湿声峰值跟踪，
        // 衰减完且无声部时上层早退不常驻烧电。
        var frameGain = gainStart
        if combsL.isEmpty {
            for frame in 0..<frameCount {
                frameGain += gainStep
                left[frame] = softLimit(left[frame] * frameGain)
                right[frame] = softLimit(right[frame] * frameGain)
            }
        } else {
            var wetPeak: Float = 0
            for frame in 0..<frameCount {
                frameGain += gainStep
                let dryL = left[frame] * frameGain
                let dryR = right[frame] * frameGain
                let inL = dryL * 0.20
                let inR = dryR * 0.20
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
                wetPeak = max(wetPeak, abs(wetL), abs(wetR))
                left[frame] = softLimit(dryL + wetL * 0.14)
                right[frame] = softLimit(dryR + wetR * 0.14)
            }
            reverbTailEnergy = max(
                wetPeak * 0.14, reverbTailEnergy * 0.92)
            if activeCount > 0 {
                // 有声部时尾巴不判死，防湿声被早退截断
                reverbTailEnergy = max(reverbTailEnergy, 0.001)
            }
        }
        if frameCount > 0 {
            lastOutputLeft = left[frameCount - 1]
            lastOutputRight = right[frameCount - 1]
        }
        os_unfair_lock_unlock(&lock)
    }
}
