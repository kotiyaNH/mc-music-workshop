import Foundation
import AVFoundation

/// 试听：优先用采样库（内置 CC0 / 用户导入音色包）变速变调（varispeed 重采样）
/// 播放，缺失乐器回退正弦+谐波合成模拟。不含 Mojang 采样。
/// AVAudioEngine + AVAudioSourceNode 实时混音，合成公式与安卓 NotePlayer.kt 一致：
/// 采样 value*volume*0.5；正弦 (sin*0.7+sin2*0.2)*exp(-4t)*volume*0.22；
/// bd sin*exp(-18t)*volume*0.35；snare/hat 噪声*exp(-30t)*volume*0.12。
/// 混音后按活跃声部数平滑降增益 + 软膝限幅，防多轨硬削波爆音。
final class NotePlayer {

    private(set) var isPlaying = false

    private let engine = AVAudioEngine()
    private var sourceNode: AVAudioSourceNode?
    private let lock = NSLock()

    private struct Voice {
        var startSample: Int64
        var freq: Double
        var volume: Double
        var drumId: String?
        var seed: Int
        var sample: PcmSample?
        var rate: Double
    }

    // 以下状态由 lock 保护，渲染回调与主线程共用
    private var voices: [Voice] = []
    private var masterGain = 1.0
    private var events: [NoteEvent] = []
    private var samples: [String: PcmSample] = [:]
    private var eventIndex = 0
    private var fromTick = 0
    private var endTick = 0
    private var samplePos: Int64 = 0
    private var stopRequested = true
    private var finished = false
    private var lastReportedTick = -1
    private var onTick: ((Int) -> Void)?
    private var onDone: (() -> Void)?

    private let sampleRate: Double = 44100
    private var samplesPerTick: Int64 { Int64(sampleRate / 20) } // 50ms = 1 游戏刻

    /// 从 fromTick（游戏刻）开始播放 events（已按静音/音色过滤）。
    /// onTick 每约 50ms 在主线程回调当前游戏刻。
    func play(
        events inputEvents: [NoteEvent],
        fromTick startTick: Int,
        samples inputSamples: [String: PcmSample] = [:],
        onTick tickCallback: @escaping (Int) -> Void,
        onDone doneCallback: @escaping () -> Void
    ) {
        stop()
        if inputEvents.isEmpty {
            doneCallback()
            return
        }
        let sorted = inputEvents.sorted { $0.gameTick < $1.gameTick }
        lock.lock()
        events = sorted
        samples = inputSamples
        voices = []
        masterGain = 1.0
        fromTick = startTick
        endTick = (sorted.last?.gameTick ?? startTick) + 20
        eventIndex = sorted.firstIndex { $0.gameTick >= startTick } ?? sorted.count
        samplePos = 0
        stopRequested = false
        finished = false
        lastReportedTick = -1
        onTick = tickCallback
        onDone = doneCallback
        lock.unlock()

        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default)
            try session.setActive(true)
        } catch {
            // 会话失败也尝试继续，引擎启动失败会走 onDone 收尾
        }

        if sourceNode == nil {
            guard let format = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: sampleRate,
                channels: 1,
                interleaved: false
            ) else {
                doneCallback()
                return
            }
            let node = AVAudioSourceNode(format: format) {
                [weak self] _, _, frameCount, audioBufferList -> OSStatus in
                guard let self = self else { return noErr }
                let ablPointer = UnsafeMutableAudioBufferListPointer(audioBufferList)
                guard let buffer = ablPointer.first,
                      let data = buffer.mData else { return noErr }
                let ptr = data.assumingMemoryBound(to: Float.self)
                self.render(into: ptr, frameCount: Int(frameCount))
                return noErr
            }
            sourceNode = node
            engine.attach(node)
            engine.connect(node, to: engine.mainMixerNode, format: format)
        }
        engine.prepare()
        do {
            try engine.start()
            isPlaying = true
        } catch {
            isPlaying = false
            lock.lock()
            let done = onDone
            onDone = nil
            onTick = nil
            lock.unlock()
            done?()
        }
    }

    func stop() {
        lock.lock()
        stopRequested = true
        voices = []
        onTick = nil
        onDone = nil
        lock.unlock()
        if engine.isRunning { engine.stop() }
        isPlaying = false
    }

    // MARK: - 渲染（音频线程）

    private func render(into ptr: UnsafeMutablePointer<Float>, frameCount: Int) {
        lock.lock()
        if stopRequested || finished {
            for i in 0..<frameCount { ptr[i] = 0 }
            lock.unlock()
            return
        }
        let currentTick = fromTick + Int(samplePos / samplesPerTick)
        if currentTick > endTick {
            finished = true
            for i in 0..<frameCount { ptr[i] = 0 }
            let done = onDone
            onDone = nil
            onTick = nil
            lock.unlock()
            DispatchQueue.main.async { [weak self] in
                self?.engine.stop()
                self?.isPlaying = false
                done?()
            }
            return
        }

        // 本刻开始的音符加入声部（与安卓逐刻加入一致，渲染块内按帧推进）
        for frame in 0..<frameCount {
            let tickNow = fromTick + Int((samplePos + Int64(frame)) / samplesPerTick)
            while eventIndex < events.count && events[eventIndex].gameTick <= tickNow {
                let ev = events[eventIndex]
                if ev.gameTick >= fromTick {
                    addVoice(ev, atSample: samplePos + Int64(frame))
                }
                eventIndex += 1
            }
            ptr[frame] = Float(mixSample(at: samplePos + Int64(frame)))
        }
        samplePos += Int64(frameCount)
        let reportTick = fromTick + Int(samplePos / samplesPerTick)
        let tickCallback = onTick
        let shouldReport = reportTick != lastReportedTick
        if shouldReport { lastReportedTick = reportTick }
        lock.unlock()
        if shouldReport, let tickCallback = tickCallback {
            DispatchQueue.main.async { tickCallback(reportTick) }
        }
    }

    private func addVoice(_ ev: NoteEvent, atSample: Int64) {
        let drumId: String? = ev.sound == .drums
            ? MidiEngine.drumSoundId(ev.midi) : nil
        let freq: Double
        if let drumId = drumId {
            switch drumId {
            case "bd": freq = 80.0 * ev.pitch
            case "snare": freq = 180.0 * ev.pitch
            default: freq = 6000.0 * ev.pitch
            }
        } else {
            let midiNote = Double(ev.sound.base) +
                12.0 * (log(ev.pitch) / log(2.0))
            freq = 440.0 * pow(2.0, (midiNote - 69.0) / 12.0)
        }
        let sampleId = drumId ?? ev.sound.id
        let pcm = samples[sampleId]
        let rate: Double
        if let pcm = pcm {
            if drumId != nil {
                rate = ev.pitch
            } else {
                let midiNote = Double(ev.sound.base) +
                    12.0 * (log(ev.pitch) / log(2.0))
                rate = pow(2.0, (midiNote - Double(pcm.baseMidi)) / 12.0)
            }
        } else {
            rate = 1.0
        }
        if voices.count >= 64 { voices.removeFirst() }
        voices.append(Voice(
            startSample: atSample, freq: freq, volume: ev.volume,
            drumId: drumId, seed: ev.gameTick * 31 + ev.midi,
            sample: pcm, rate: rate
        ))
    }

    private func mixSample(at sampleIndex: Int64) -> Double {
        var sum = 0.0
        var i = voices.count - 1
        while i >= 0 {
            let voice = voices[i]
            let age = Double(sampleIndex - voice.startSample) / sampleRate
            if let pcm = voice.sample {
                // varispeed 重采样：按 rate 步进读采样（线性插值）
                let srcPos = age * voice.rate * Double(pcm.sampleRate)
                if srcPos >= Double(pcm.samples.count - 1) {
                    voices.remove(at: i)
                    i -= 1
                    continue
                }
                let idx = Int(srcPos)
                let frac = Float(srcPos - Double(idx))
                let value = pcm.samples[idx] * (1 - frac) +
                    pcm.samples[idx + 1] * frac
                sum += Double(value) * voice.volume * 0.5
            } else {
                if age > 1.2 {
                    voices.remove(at: i)
                    i -= 1
                    continue
                }
                if voice.drumId == nil {
                    let decay = exp(-age * 4.0)
                    sum += (sin(2.0 * Double.pi * voice.freq * age) * 0.7 +
                        sin(4.0 * Double.pi * voice.freq * age) * 0.2) *
                        decay * voice.volume * 0.22
                } else if voice.drumId == "bd" {
                    sum += sin(2.0 * Double.pi * voice.freq * age) *
                        exp(-age * 18.0) * voice.volume * 0.35
                } else {
                    sum += noise(seed: voice.seed, index: sampleIndex) *
                        exp(-age * 30.0) * voice.volume * 0.12
                }
            }
            i -= 1
        }
        // 多轨防爆音：按活跃声部数平滑降增益，软膝限幅兜底，禁止硬削波（与安卓一致）
        let targetGain = 1.0 / sqrt(max(1.0, Double(voices.count) / 2.0))
        let coef = targetGain < masterGain ? 0.002 : 0.0002
        masterGain += (targetGain - masterGain) * coef
        let x = sum * masterGain
        let ax = abs(x)
        if ax <= 0.8 { return x }
        return (x < 0 ? -1.0 : 1.0) * (0.8 + 0.15 * tanh((ax - 0.8) / 0.15))
    }

    /// 确定性伪噪声（同 seed+采样位置恒定，与安卓 Random(seed+index) 思路一致）。
    private func noise(seed: Int, index: Int64) -> Double {
        var x = UInt64(bitPattern: Int64(seed)) &* 6364136223846793005
        x &+= UInt64(bitPattern: index) &* 1442695040888963407
        x ^= x >> 33
        x &*= 0xFF51AFD7ED558CCD
        x ^= x >> 33
        return Double(x % 2000000) / 1000000.0 - 1.0
    }
}
