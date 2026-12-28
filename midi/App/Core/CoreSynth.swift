import AVFoundation
import Foundation

// MARK: - Core 音符盒合成器（全重写路1）
// AVAudioSourceNode 实时声部混音：192 声部、谐波配方音色、
// 噪声鼓、每通道增益/声像/弯音、主音量。渲染线程只碰
// unfair_lock 保护的声部表，不分配内存。
//
// 黑 MIDI 摆烂根治（2026-12-24）：
// - 旧版提前 120ms 调度的音符直接占声部且包络=0，抢占
//   按包络*幅度找最弱者时全部并列 0、恒抢 0 号槽：一窗
//   500 音符有 436 个未发声先被覆盖，只剩首 63+末 1 个。
//   改待发队列（8192）：未来音符不占声部，渲染线程到点
//   才激活；声部只装正在响的音，吞吐不再被提前量吃掉。
// - 声部 64->192；抢占评分保护起音中/未发声音、优先抢
//   已释放尾巴；新音明显弱于最弱在响声部时丢弃新音，
//   保留最响集合而非先到集合。
// - noteOff 旧版一次释放同通道同音高全部声部（叠音全
//   掐），且短音的延迟释放只在发声后倒数、被调度提前
//   量拖长至多 120ms 糊成一团。改按序号只释放最早一个，
//   待发音的释放倒数与发声倒数同步走。
// - 渲染 trylock 失败整缓冲 20ms 静音：黑 MIDI 一 tick
//   上千次 noteOn/noteOff 抢锁，缓冲起点撞锁即 dropout。
//   持锁全是微秒级扫描，改阻塞锁（unfair_lock 有优先级
//   捐赠），渲染等微秒而非丢整缓冲。
// - 声部数增益补偿旧版把待发/尾巴声部全算进 n 恒压到
//   0.31 地板。改按实际发声有效声部数 sqrt(8/n) 补偿，
//   力度峰值 0.34->0.38，密集段不再被压没。
// - 释放尾巴占用：tau 60ms 衰减到 0.0005 才回收=456ms
//   占槽。改 tau 40ms、0.0025 回收=240ms；衰减音色
//   0.003 回收（旧版哈普尾巴占槽 13.7s）。
//
// 刺音根治（2026-12-24）+ 双端口径统一（2026-12-25）：
// - tanh 软膝限幅天花板 -1dB（0.891），与安卓
//   native_synth.cpp softClip 同公式；力度曲线
//   0.25+0.75v²×0.26、CC7/11 线性均与安卓对齐。
// - 无声部数补偿：64 声部各 0.42 峰值直加必爆。改
//   力度峰值 0.34 + 按活跃声部数平滑增益补偿。
// - 高音谐波越 Nyquist 折叠成不谐和假音：noteOn 按
//   频率对 2/3/4 次谐波做抗混叠渐隐。
// - 白噪声鼓全频带直出刺耳：改一阶低通整形+降幅。
// - 线性起音折点/抢声部瞬断/停声瞬断产生 click：
//   起音改 smoothstep，抢占保留旧声部指数淡出尾，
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
// 入队/找槽+赋值，缩短持锁。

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
        /// 淡出指数衰减系数（逐采样乘）
        var fadeCoef: Float = 0
        var fadeSamples = 0
        /// 上一帧实际输出（抢占时作淡出尾起点）
        var lastLeft: Float = 0
        var lastRight: Float = 0
        /// 分配序号：noteOff 按序号精确释放（调度层
        /// LIFO 配对，见 CorePlayer），抢占同分时
        /// 优先抢最老的。
        var seq: UInt64 = 0
        /// 试听专用声部：不吃通道增益/声像/弯音/CC，
        /// 通用 noteOff/stopChannel 不误杀，试听的
        /// noteOff 也不误杀原曲同音高长音。
        var audition = false
        /// 释放 tau 倍率（半踏板 >1 拉长释放尾）。
        var releaseTauScale: Float = 1
    }

    /// 待发音符：调度提前量内不占声部，渲染线程每缓冲
    /// 倒数、到点激活。全部合成参数 noteOn 时预计算好，
    /// 激活只做找槽+赋值；声像激活时取（跟随最新设置）。
    private struct PendingNote {
        var channel = 0
        var pitch = 60
        var instrument: CoreNBInstrument = .harp
        var seq: UInt64 = 0
        /// 距发声采样数（渲染每缓冲递减，<0 即本缓冲到点）
        var startInSamples = 0
        /// 距释放采样数，-1=未收到 noteOff；与发声倒数
        /// 同步递减，短音不再被提前量拖长。
        var releaseInSamples = -1
        var phaseInc: Float = 0
        var amplitude: Float = 0
        var attackInc: Float = 0
        var noiseState: UInt64 = 0x2545_f491
        var noiseAlpha: Float = 0
        var noiseGain: Float = 1
        var decayCoef: Float = 1
        var h0: Float = 1
        var h1: Float = 0
        var h2: Float = 0
        var h3: Float = 0
        var sustain: Float = 0
        var audition = false
        var releaseTauScale: Float = 1
        var fastRelease = false
    }

    private var voices = [Voice](repeating: Voice(), count: 192)
    private var activeCount = 0
    /// 活跃声部槽位紧凑表 + 空槽栈：渲染/抢占/noteOff
    /// 只扫活跃槽（旧版每缓冲全扫 192 槽判空、每次
    /// noteOff 全扫 192+8192）。slotPosition[slot]=
    /// 在 activeSlots 中的下标，-1=空槽。
    private var activeSlots: [Int] = []
    private var slotPosition = [Int](repeating: -1, count: 192)
    private var freeSlots: [Int] = Array((0..<192).reversed())
    /// 待发队列（定容预分配，锁内只做下标赋值/交换删除，
    /// 不分配内存）。8192 = 120ms 窗口内 6.8 万音符/秒，
    /// 远超黑 MIDI 密度；满时丢弃新音（极端兜底）。
    private var pending = [PendingNote](
        repeating: PendingNote(), count: 8192)
    private var pendingCount = 0
    /// 待发音 (channel,pitch) 桶索引（双向链表，
    /// pendingNext/Prev 与 pending 同下标）：noteOff
    /// 只走同音高桶，不再全扫 8192 待发队列。
    /// 交换删除时同步修被搬元素的链表指针。
    private var pendingBucketHead =
        [Int](repeating: -1, count: 16 * 128)
    private var pendingBucketTail =
        [Int](repeating: -1, count: 16 * 128)
    private var pendingNext =
        [Int](repeating: -1, count: 8192)
    private var pendingPrev =
        [Int](repeating: -1, count: 8192)
    private var nextSeq: UInt64 = 1
    /// seq->声部槽索引：noteOff(seq) 旧版逐个全扫
    /// 活跃槽（黑 MIDI 一 tick 上千 noteOff×192 槽
    /// 全在主线程）。容量预留，渲染线程插入不扩容
    /// 分配；条目随槽回收/抢占同步维护（持锁）。
    private var voiceSlotBySeq: [UInt64: Int] = {
        var map: [UInt64: Int] = [:]
        map.reserveCapacity(512)
        return map
    }()
    /// 渲染死槽回收缓冲复用（音频线程零分配）。
    private var deadSlotBuffer: [Int] = []
    private var channelGain = [Float](repeating: 1, count: 16)
    private var channelPanLeft = [Float](repeating: 0.7071, count: 16)
    private var channelPanRight = [Float](repeating: 0.7071, count: 16)
    private var channelBend = [Float](repeating: 1, count: 16)
    /// CC67 弱音踏板增益（1=未踩，踩满 0.5）与
    /// CC1 调制轮颤音深度 0...1（相位逐缓冲推进）。
    private var channelSoftGain = [Float](repeating: 1, count: 16)
    private var channelModDepth = [Float](repeating: 0, count: 16)
    private var channelModPhase = [Float](repeating: 0, count: 16)

    /// 延迟控制事件：弯音/CC 增益/声像/弱音/调制按
    /// 事件时刻下发（渲染缓冲边界生效，误差 ≤1 个
    /// IO 缓冲），不再调度提前 35-120ms 时只剩批内
    /// 终值、自动化被抹平。定容队列，满时丢最旧。
    private struct DelayedControl {
        var dueInSamples = 0
        var channel = 0
        var kind: UInt8 = 0  // 0增益 1声像左 2弯音倍率
        // 3弱音增益 4调制深度（声像右由左推导存 value2）
        var value: Float = 0
        var value2: Float = 0
    }
    private var delayedControls: [DelayedControl] = []
    private static let delayedControlCap = 4096
    private var masterGain: Float = 1
    /// 声部数增益补偿的平滑状态（防泵动）
    private var polyGain: Float = 1
    private var lock = os_unfair_lock_s()

    // MARK: 索引维护（调用方持锁）

    private func pendingBucket(_ channel: Int, _ pitch: Int) -> Int {
        min(15, max(0, channel)) * 128 + min(127, max(0, pitch))
    }

    /// 待发音入桶（下标已写入 pending[index] 后调用）。
    private func pendingLink(_ index: Int) {
        let bucket = pendingBucket(pending[index].channel,
                                   pending[index].pitch)
        pendingPrev[index] = pendingBucketTail[bucket]
        pendingNext[index] = -1
        if pendingBucketTail[bucket] >= 0 {
            pendingNext[pendingBucketTail[bucket]] = index
        } else {
            pendingBucketHead[bucket] = index
        }
        pendingBucketTail[bucket] = index
    }

    /// 待发音出桶（交换删除前调用；被搬到 index 的
    /// 尾元素随后由 pendingRelinkMoved 修指针）。
    private func pendingUnlink(_ index: Int) {
        let bucket = pendingBucket(pending[index].channel,
                                   pending[index].pitch)
        let prev = pendingPrev[index]
        let next = pendingNext[index]
        if prev >= 0 {
            pendingNext[prev] = next
        } else {
            pendingBucketHead[bucket] = next
        }
        if next >= 0 {
            pendingPrev[next] = prev
        } else {
            pendingBucketTail[bucket] = prev
        }
        pendingPrev[index] = -1
        pendingNext[index] = -1
    }

    /// 交换删除把尾元素搬到 index 后，修其邻居指针。
    private func pendingRelinkMoved(_ index: Int) {
        let bucket = pendingBucket(pending[index].channel,
                                   pending[index].pitch)
        let prev = pendingPrev[index]
        let next = pendingNext[index]
        if prev >= 0 {
            pendingNext[prev] = index
        } else {
            pendingBucketHead[bucket] = index
        }
        if next >= 0 {
            pendingPrev[next] = index
        } else {
            pendingBucketTail[bucket] = index
        }
    }

    /// 删除 pending[index]（交换删除+桶维护）。
    private func pendingRemove(at index: Int) {
        pendingUnlink(index)
        pendingCount -= 1
        if index != pendingCount {
            pending[index] = pending[pendingCount]
            pendingPrev[index] = pendingPrev[pendingCount]
            pendingNext[index] = pendingNext[pendingCount]
            pendingRelinkMoved(index)
        }
    }

    private func pendingClearAll() {
        pendingCount = 0
        for i in pendingBucketHead.indices {
            pendingBucketHead[i] = -1
            pendingBucketTail[i] = -1
        }
    }

    /// 声部槽激活/回收登记（activeSlots 紧凑表）。
    private func slotActivate(_ slot: Int) {
        slotPosition[slot] = activeSlots.count
        activeSlots.append(slot)
        activeCount = activeSlots.count
    }

    private func slotDeactivate(_ slot: Int) {
        let position = slotPosition[slot]
        guard position >= 0 else { return }
        let last = activeSlots.removeLast()
        if last != slot {
            activeSlots[position] = last
            slotPosition[last] = position
        }
        slotPosition[slot] = -1
        if voiceSlotBySeq[voices[slot].seq] == slot {
            voiceSlotBySeq.removeValue(forKey: voices[slot].seq)
        }
        voices[slot].active = false
        freeSlots.append(slot)
        activeCount = activeSlots.count
    }

    private func slotsClearAll() {
        for slot in activeSlots {
            voices[slot].active = false
            slotPosition[slot] = -1
        }
        activeSlots.removeAll(keepingCapacity: true)
        voiceSlotBySeq.removeAll(keepingCapacity: true)
        freeSlots = Array((0..<192).reversed())
        activeCount = 0
    }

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
    /// stopAll 只置标记，渲染线程下一缓冲开头清尾巴，
    /// 免锁内逐元素清 7000+ Float 拖长持锁。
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

    /// 块观察者 token：旧版 deinit 里
    /// removeObserver(self) 摘不掉块观察者
    /// （token 才是观察者本体），合成器重建
    /// 一次多一份死观察者累积。
    private var configObserver: NSObjectProtocol?

    init() {
        configObserver = NotificationCenter.default
            .addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine, queue: .main) { [weak self] _ in
            guard let self, self.isRunning else { return }
            self.isRunning = false
            _ = self.startIfNeeded()
        }
    }

    deinit {
        if let configObserver {
            NotificationCenter.default
                .removeObserver(configObserver)
        }
        engine.stop()
        // 持锁释放混响缓冲：渲染回调可能还在
        // 收尾一帧，无锁 teardown 会与 render
        // 并发读写/释放 comb 裸指针（UAF）。
        os_unfair_lock_lock(&lock)
        teardownReverb()
        os_unfair_lock_unlock(&lock)
    }

    @discardableResult
    func startIfNeeded() -> Bool {
        if isRunning, engine.isRunning { return true }
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default)
            try session.setActive(true)
        } catch {
            return false
        }
        // 48kHz 偏好（与 SF2 链同一口径，见
        // CorePlayer.ensurePreferredSampleRate）：
        // 偏好设置失败/硬件不支持只回退实际采样率
        // 建节点，不让偏好失败拖死整个合成器启动。
        try? session.setPreferredSampleRate(48_000)
        // 20ms 缓冲：播放非实时演奏，唤醒减半省电
        try? session.setPreferredIOBufferDuration(0.02)
        // 采样全局上限 48k：高采样设备不让渲染
        // 成本翻倍，偏好已请求 48k，此处硬钳。
        let sessionRate = min(
            session.sampleRate > 0
                ? session.sampleRate : 44_100, 48_000)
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
            slotsClearAll()
            pendingClearAll()
            delayedControls.removeAll(keepingCapacity: true)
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
        teardownReverb()
        isRunning = false
        stopAll()
    }

    // MARK: 演奏接口（主线程调用）

    /// 音高频率 / 力度幅度查表（同公式预计算）：密集
    /// 调度时逐 note 不再两次 pow（主线程 tick 内）。
    /// 力度曲线与安卓音符盒对齐（2026-12-25 核对
    /// note_block_synth.h）：amp=(0.25+0.75v²)，
    /// v=velocity/127，轻触也听得见；安卓再乘固定
    /// 主增益 0.26 后进 tanh 限幅（天花板 -1dB），
    /// iOS 把 0.26 并入力度表、限幅同为 -1dB tanh
    /// （见 softLimit），双端单音峰值口径一致。
    /// 旧 iOS 0.38·(v/127)^1.35 低力度近无声、与
    /// 安卓差数倍。剩余差异：iOS 192 声部+声部数
    /// 补偿（polyGain）、安卓 64 声部无补偿靠 tanh
    /// 饱和，密集段 iOS 更干净但略收。
    private static let frequencyTable: [Float] = (0...127).map {
        Float(440.0 * pow(2.0, Double($0 - 69) / 12.0))
    }
    private static let velocityTable: [Float] = (0...127).map {
        let v = Double(max(1, $0)) / 127.0
        return Float(0.25 + 0.75 * v * v) * 0.26
    }

    /// 返回声部序号（调度层 noteOff 精确配对用；
    /// 待发队列满被丢弃时仍返回序号，noteOff 查无
    /// 此号即无副作用）。
    @discardableResult
    func noteOn(channel: Int, pitch: Int, velocity: Int,
                instrument: CoreNBInstrument,
                delaySeconds: Double = 0,
                gainMultiplier: Float = 1,
                audition: Bool = false) -> UInt64 {
        // 全部预计算在锁外，锁内只入队/找槽+赋值。
        let ch = min(15, max(0, channel))
        let clampedPitch = min(127, max(0, pitch))
        let freq = Self.frequencyTable[
            min(127, max(0, clampedPitch
                + instrument.octaveShift * 12))]
        // Kestrel 黑 MIDI 合并：同通道同音高同力度
        // 同时刻重复音合一声部，增益按重复数相加
        // （封顶 8 倍防单音爆表，软膝限幅兜底）。
        let amp = Self.velocityTable[
            min(127, max(0, velocity))]
            * min(8, max(1, gainMultiplier))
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
        var note = PendingNote(
            channel: ch, pitch: clampedPitch,
            instrument: instrument,
            startInSamples: delaySamples,
            phaseInc: 2 * Float.pi * freq * dt,
            amplitude: amp,
            attackInc: dt / attackSeconds,
            noiseState: UInt64(
                clampedPitch &* 2654435761 &+ ch &+ 1),
            noiseAlpha: noiseAlpha, noiseGain: noiseGain,
            decayCoef: expf(-dt / max(0.05, recipe.decay)),
            h0: w0 * norm, h1: w1 * norm,
            h2: w2 * norm, h3: w3 * norm,
            sustain: recipe.sustain,
            audition: audition)
        os_unfair_lock_lock(&lock)
        note.seq = nextSeq
        nextSeq &+= 1
        let seq = note.seq
        if delaySamples <= 256 {
            // 即时/近即时（试听、补触发）：直接占声部，
            // startFrame 偏移保证样本级对齐。
            allocateVoice(note, delaySamples: delaySamples,
                          releaseDelaySamples: -1)
        } else if pendingCount < pending.count {
            // 未来音符进待发队列，不占声部（旧版占槽+
            // 包络 0 并列最弱，密集调度时大批未响先死）。
            pending[pendingCount] = note
            pendingLink(pendingCount)
            pendingCount += 1
        }
        // 待发队列满（>6.8 万音符/秒）丢弃新音兜底。
        os_unfair_lock_unlock(&lock)
        return seq
    }

    /// 分配声部（调用方持锁）：同音高在响声部重触发复用，
    /// 其次空槽，满了抢评分最弱者；新音明显弱于最弱在响
    /// 声部时丢弃新音，保留最响集合。单趟扫描 192 槽，
    /// 锁内不分配内存。
    private func allocateVoice(_ note: PendingNote,
                               delaySamples: Int,
                               releaseDelaySamples: Int) {
        var retriggerSlot = -1
        var retriggerSeq: UInt64 = .max
        var weakestSlot = -1
        var weakestScore: Float = .greatestFiniteMagnitude
        var weakestSeq: UInt64 = .max
        // 有空槽必走空槽（见下），扫描只为满槽抢占
        // 服务：旧版每 noteOn 无条件全扫活跃槽，
        // 黑 MIDI 主线程一 tick 上千次×192 纯浪费。
        // 只扫活跃槽（紧凑表）；试听声部不参与抢占
        // 评分（不被原曲抢掉），除非无槽可选。
        for index in freeSlots.isEmpty ? activeSlots : [] {
            let voice = voices[index]
            if voice.audition, !note.audition { continue }
            if voice.channel == note.channel,
               voice.pitch == note.pitch,
               voice.delaySamples == 0,
               voice.seq < retriggerSeq {
                retriggerSlot = index
                retriggerSeq = voice.seq
            }
            // 评分=预期峰值贡献：未发声按幅度保护、起音中
            // 按 0.6 保护（旧版包络 0 恒被抢）、已释放尾巴
            // 打三折优先被抢。
            let level: Float
            if voice.delaySamples > 0 {
                level = voice.amplitude * 0.9
            } else if voice.released {
                level = voice.envelope * voice.amplitude * 0.3
            } else if voice.attackProgress < 1 {
                level = max(voice.envelope, 0.6)
                    * voice.amplitude
            } else {
                level = voice.envelope * voice.amplitude
            }
            if level < weakestScore
                || (level == weakestScore
                    && voice.seq < weakestSeq) {
                weakestScore = level
                weakestSlot = index
                weakestSeq = voice.seq
            }
        }
        let slot: Int
        if let free = freeSlots.last {
            // 空槽优先：同音高叠音是黑 MIDI 的音量来源，
            // 有空槽就叠，不合并；满了才复用同音高旧声部。
            freeSlots.removeLast()
            slot = free
            slotActivate(slot)
        } else if retriggerSlot >= 0 {
            slot = retriggerSlot
        } else if weakestSlot >= 0,
                  weakestScore <= note.amplitude * 1.15 {
            slot = weakestSlot
        } else {
            return  // 新音太弱，丢弃保在响声部
        }
        let old = voices[slot]
        if old.active,
           voiceSlotBySeq[old.seq] == slot {
            voiceSlotBySeq.removeValue(forKey: old.seq)
        }
        voiceSlotBySeq[note.seq] = slot
        // 抢占正在发声的声部：旧输出指数淡出尾
        // （tau 0.8ms、共 3ms），不瞬断到零；旧版
        // 1.5ms 线性淡出斜率折点仍可闻 click，
        // 指数衰减与自然释放同形。淡出在渲染缓冲
        // 开头先行（见 render），与新声部延迟无关。
        let fadeSamples = old.active
            && (abs(old.lastLeft) > 0.001
                || abs(old.lastRight) > 0.001)
            ? max(16, Int(sampleRate * 0.003)) : 0
        let fadeCoef: Float = fadeSamples > 0
            ? expf(-Float(1.0 / sampleRate) / 0.0008) : 0
        voices[slot] = Voice(
            active: true, channel: note.channel,
            pitch: note.pitch, instrument: note.instrument,
            phaseInc: note.phaseInc,
            amplitude: note.amplitude, envelope: 0,
            attackProgress: 0,
            attackInc: note.attackInc,
            fastRelease: note.fastRelease,
            noiseState: note.noiseState,
            noiseAlpha: note.noiseAlpha,
            noiseGain: note.noiseGain,
            panLeft: channelPanLeft[note.channel],
            panRight: channelPanRight[note.channel],
            decayCoef: note.decayCoef,
            h0: note.h0, h1: note.h1,
            h2: note.h2, h3: note.h3,
            sustain: note.sustain,
            delaySamples: delaySamples,
            releaseDelaySamples: releaseDelaySamples,
            fadeLeft: fadeSamples > 0 ? old.lastLeft : 0,
            fadeRight: fadeSamples > 0 ? old.lastRight : 0,
            fadeCoef: fadeCoef,
            fadeSamples: fadeSamples,
            seq: note.seq, audition: note.audition,
            releaseTauScale: note.releaseTauScale)
    }

    /// 按序号精确释放（调度层配对的主路径）：
    /// 合并组 N 个 noteOff 只在配对完成时发一次本
    /// 调用，误杀同音高合法长音/踏板计数错位由此
    /// 根治。channel/pitch 供待发桶索引定位。
    /// seq=0（被裁/丢弃的吞没项）或声部已被抢占
    /// 时无副作用。releaseTauScale>1 为半踏板
    /// 拉长释放；fastRelease 为 CC120 全停。
    func noteOff(seq: UInt64, channel: Int, pitch: Int,
                 delaySeconds: Double = 0,
                 releaseTauScale: Float = 1,
                 fastRelease: Bool = false) {
        guard seq != 0 else { return }
        let delaySamples = max(0, Int(delaySeconds * sampleRate))
        os_unfair_lock_lock(&lock)
        if let slot = voiceSlotBySeq[seq],
           voices[slot].active, voices[slot].seq == seq {
            if voices[slot].releaseDelaySamples < 0,
               !voices[slot].released {
                voices[slot].releaseTauScale = releaseTauScale
                voices[slot].fastRelease = fastRelease
                if delaySamples > 0 {
                    voices[slot].releaseDelaySamples =
                        delaySamples
                } else {
                    voices[slot].released = true
                }
            }
            os_unfair_lock_unlock(&lock)
            return
        }
        var index = pendingBucketHead[
            pendingBucket(channel, pitch)]
        while index >= 0 {
            if pending[index].seq == seq {
                if pending[index].releaseInSamples < 0 {
                    pending[index].releaseInSamples =
                        delaySamples
                    pending[index].releaseTauScale =
                        releaseTauScale
                    pending[index].fastRelease = fastRelease
                }
                break
            }
            index = pendingNext[index]
        }
        os_unfair_lock_unlock(&lock)
    }

    /// 通用释放兜底（无序号配对时）：只释放序号
    /// 最早的一个同音高声部/待发音，试听声部除外。
    /// 待发侧走 (channel,pitch) 桶，不全扫队列。
    func noteOff(channel: Int, pitch: Int,
                 delaySeconds: Double = 0) {
        let delaySamples = max(0, Int(delaySeconds * sampleRate))
        os_unfair_lock_lock(&lock)
        var voiceSlot = -1
        var bestSeq: UInt64 = .max
        for slot in activeSlots {
            let voice = voices[slot]
            if voice.channel == channel,
               voice.pitch == pitch, !voice.audition,
               !voice.released,
               voice.releaseDelaySamples < 0,
               voice.seq < bestSeq {
                voiceSlot = slot
                bestSeq = voice.seq
            }
        }
        var pendingSlot = -1
        var index = pendingBucketHead[
            pendingBucket(channel, pitch)]
        while index >= 0 {
            let note = pending[index]
            if !note.audition,
               note.releaseInSamples < 0, note.seq < bestSeq {
                pendingSlot = index
                bestSeq = note.seq
                voiceSlot = -1
            }
            index = pendingNext[index]
        }
        if voiceSlot >= 0 {
            if delaySamples > 0 {
                voices[voiceSlot].releaseDelaySamples =
                    delaySamples
            } else {
                voices[voiceSlot].released = true
            }
        } else if pendingSlot >= 0 {
            pending[pendingSlot].releaseInSamples = delaySamples
        }
        os_unfair_lock_unlock(&lock)
    }

    func stopAll() {
        os_unfair_lock_lock(&lock)
        if engine.isRunning {
            // 快速释放（8ms）而非瞬断，暂停不 click；
            // 延迟未发声的声部直接取消（倒序删槽）
            for slot in activeSlots.reversed() {
                if voices[slot].delaySamples > 0 {
                    slotDeactivate(slot)
                } else {
                    voices[slot].released = true
                    voices[slot].fastRelease = true
                    voices[slot].releaseDelaySamples = -1
                }
            }
        } else {
            slotsClearAll()
        }
        // 待发音/延迟控制全部取消，防暂停/切歌后
        // 旧音/旧自动化冒出来
        pendingClearAll()
        delayedControls.removeAll(keepingCapacity: true)
        // 暂停/停播清混响尾巴，不残响（渲染线程执行）
        reverbTailEnergy = 0
        reverbClearPending = true
        os_unfair_lock_unlock(&lock)
    }

    func stopChannel(_ channel: Int) {
        os_unfair_lock_lock(&lock)
        // 该通道待发音一并取消（交换删除+桶维护）；
        // 试听声部不归通道管，不掐
        var pendingIndex = 0
        while pendingIndex < pendingCount {
            if pending[pendingIndex].channel == channel,
               !pending[pendingIndex].audition {
                pendingRemove(at: pendingIndex)
            } else {
                pendingIndex += 1
            }
        }
        for slot in activeSlots.reversed()
        where voices[slot].channel == channel
            && !voices[slot].audition {
            if engine.isRunning, voices[slot].delaySamples == 0 {
                voices[slot].released = true
                voices[slot].fastRelease = true
                voices[slot].releaseDelaySamples = -1
            } else {
                slotDeactivate(slot)
            }
        }
        os_unfair_lock_unlock(&lock)
    }

    func setChannelGain(_ channel: Int, _ value: Double) {
        guard (0...15).contains(channel) else { return }
        os_unfair_lock_lock(&lock)
        // 上限 1.5 与安卓 channelGain 钳制对齐
        channelGain[channel] = Float(min(1.5, max(0, value)))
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

    /// CC67 弱音踏板：增益 1-0.5·(v/127)，作用于
    /// 在响声部（渲染逐缓冲取 channelSoftGain）。
    func setChannelSoftPedal(_ channel: Int, value: Int) {
        guard (0...15).contains(channel) else { return }
        os_unfair_lock_lock(&lock)
        channelSoftGain[channel] =
            1 - 0.5 * Float(min(127, max(0, value))) / 127
        os_unfair_lock_unlock(&lock)
    }

    /// CC1 调制轮：颤音深度 0...1（满程 ±50 音分，
    /// 5.5Hz，渲染逐缓冲算倍率）。
    func setChannelModulation(_ channel: Int, value: Int) {
        guard (0...15).contains(channel) else { return }
        os_unfair_lock_lock(&lock)
        channelModDepth[channel] =
            Float(min(127, max(0, value))) / 127
        os_unfair_lock_unlock(&lock)
    }

    // MARK: 延迟控制（事件时刻下发）

    private func enqueueControl(
        channel: Int, kind: UInt8, value: Float,
        value2: Float = 0, delaySeconds: Double) {
        guard (0...15).contains(channel) else { return }
        let due = max(0, Int(delaySeconds * sampleRate))
        os_unfair_lock_lock(&lock)
        if delayedControls.count >= Self.delayedControlCap {
            // 极端 CC 洪流：丢最旧保最新自动化形态。
            // 一次丢 1/4 摊销 removeFirst 的 O(n) 搬移，
            // 旧版满后每条 CC 都整表左移 4096 项。
            delayedControls.removeFirst(
                Self.delayedControlCap / 4)
        }
        delayedControls.append(DelayedControl(
            dueInSamples: due, channel: channel, kind: kind,
            value: value, value2: value2))
        os_unfair_lock_unlock(&lock)
    }

    func setChannelGain(_ channel: Int, _ value: Double,
                        delaySeconds: Double) {
        enqueueControl(channel: channel, kind: 0,
                       value: Float(min(1.5, max(0, value))),
                       delaySeconds: delaySeconds)
    }

    func setChannelPan(_ channel: Int, _ value: Double,
                       delaySeconds: Double) {
        let angle = (min(1, max(-1, value)) + 1) * Double.pi / 4
        enqueueControl(channel: channel, kind: 1,
                       value: Float(cos(angle)),
                       value2: Float(sin(angle)),
                       delaySeconds: delaySeconds)
    }

    func setChannelBend(_ channel: Int, semitones: Double,
                        delaySeconds: Double) {
        enqueueControl(channel: channel, kind: 2,
                       value: exp2f(Float(semitones) / 12),
                       delaySeconds: delaySeconds)
    }

    func setChannelSoftPedal(_ channel: Int, value: Int,
                             delaySeconds: Double) {
        enqueueControl(
            channel: channel, kind: 3,
            value: 1 - 0.5 * Float(min(127, max(0, value))) / 127,
            delaySeconds: delaySeconds)
    }

    func setChannelModulation(_ channel: Int, value: Int,
                              delaySeconds: Double) {
        enqueueControl(
            channel: channel, kind: 4,
            value: Float(min(127, max(0, value))) / 127,
            delaySeconds: delaySeconds)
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
            channelSoftGain[i] = 1
            channelModDepth[i] = 0
            channelModPhase[i] = 0
        }
        delayedControls.removeAll(keepingCapacity: true)
        os_unfair_lock_unlock(&lock)
    }

    // MARK: 渲染（音频线程）

    /// tanh 软膝限幅与安卓统一口径（2026-12-25
    /// 核对 native_synth.cpp softClip）：天花板
    /// -1dB（0.891），y=0.891·tanh(x/0.891)，零点
    /// 斜率 1 小信号近线性、峰值渐近不越界，给
    /// 后级重采样留真峰余量。旧 iOS 分段软膝
    /// （0.72 直通）与安卓听感不一致，统一为此；
    /// tanhf 只逐帧双声道算，不逐声部。
    /// SF2 链无此限幅（AVMIDIPlayer 不可挂载），
    /// 靠 CorePlayer 动态增益近似同一 -1dB 目标。
    @inline(__always)
    private func softLimit(_ x: Float) -> Float {
        let ceiling: Float = 0.794 // -2dB:限幅-1+SRC造峰余量-1
        return ceiling * tanhf(x / ceiling)
    }

    private func render(frameCount: Int,
                        bufferList: UnsafeMutablePointer<AudioBufferList>) {
        let buffers = UnsafeMutableAudioBufferListPointer(bufferList)
        guard buffers.count >= 2,
              let leftRaw = buffers[0].mData,
              let rightRaw = buffers[1].mData else { return }
        let left = leftRaw.assumingMemoryBound(to: Float.self)
        let right = rightRaw.assumingMemoryBound(to: Float.self)
        // 阻塞锁而非 trylock：持锁方全是微秒级扫描/
        // 入队，unfair_lock 有优先级捐赠；旧版 trylock
        // 失败整缓冲 20ms 静音，黑 MIDI 一 tick 上千次
        // noteOn/noteOff 抢锁时缓冲起点撞锁即 dropout。
        os_unfair_lock_lock(&lock)
        // 延迟控制到点生效：弯音/CC 按事件时刻下发，
        // 本缓冲内到点的在缓冲开头统一生效（误差
        // ≤1 个 IO 缓冲，旧版提前 35-120ms 且批内
        // 只剩终值）。同缓冲多值按序应用，终值胜出
        // 的窗口从 120ms 缩到一个缓冲。
        if !delayedControls.isEmpty {
            var writeIndex = 0
            for readIndex in delayedControls.indices {
                var control = delayedControls[readIndex]
                control.dueInSamples -= frameCount
                if control.dueInSamples < 0 {
                    switch control.kind {
                    case 0:
                        channelGain[control.channel] =
                            control.value
                    case 1:
                        channelPanLeft[control.channel] =
                            control.value
                        channelPanRight[control.channel] =
                            control.value2
                    case 2:
                        channelBend[control.channel] =
                            control.value
                    case 3:
                        channelSoftGain[control.channel] =
                            control.value
                    default:
                        channelModDepth[control.channel] =
                            control.value
                    }
                } else {
                    delayedControls[writeIndex] = control
                    writeIndex += 1
                }
            }
            delayedControls.removeLast(
                delayedControls.count - writeIndex)
        }
        // CC1 颤音相位逐缓冲推进（5.5Hz）
        for channel in 0..<16
        where channelModDepth[channel] > 0 {
            channelModPhase[channel] +=
                2 * Float.pi * 5.5
                * Float(frameCount) / Float(sampleRate)
            if channelModPhase[channel] > 2 * Float.pi {
                channelModPhase[channel] -= 2 * Float.pi
            }
        }
        // 待发队列倒数并激活本缓冲到点的音符（交换
        // 删除，顺序由 seq 保证 noteOff 配对）。激活
        // 时才抢声部：此时在响集合是真实集合，评分
        // 抢占保留最响者，未来音不再未响先死。
        var pendingIndex = 0
        while pendingIndex < pendingCount {
            pending[pendingIndex].startInSamples -= frameCount
            if pending[pendingIndex].releaseInSamples >= 0 {
                pending[pendingIndex].releaseInSamples
                    -= frameCount
            }
            if pending[pendingIndex].startInSamples < 0 {
                let note = pending[pendingIndex]
                pendingRemove(at: pendingIndex)
                let startFrame = max(
                    0, frameCount + note.startInSamples)
                // releaseInSamples 已扣本缓冲：换算成
                // 声部内从 startFrame 起的释放倒数，
                // 短音时长精确不被提前量拖长。
                let releaseDelay = note.releaseInSamples >= 0
                    ? max(0, note.releaseInSamples
                        + frameCount - startFrame)
                    : -1
                allocateVoice(note, delaySamples: startFrame,
                              releaseDelaySamples: releaseDelay)
            } else {
                pendingIndex += 1
            }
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
            polyGain = 1
            os_unfair_lock_unlock(&lock)
            return
        }
        left.update(repeating: 0, count: frameCount)
        right.update(repeating: 0, count: frameCount)
        let dt = Float(1.0 / sampleRate)
        let master = masterGain
        // 递推系数（每缓冲算一次，替代逐采样 exp）
        let releaseCoef = expf(-dt / 0.04)
        let fastReleaseCoef = expf(-dt / 0.008)
        let sweepCoef = expf(-dt / 0.04)
        let drumCoef = 2 * Float.pi * dt
        // 可听声部数（已发声且包络未衰到近无声）：
        // polyGain 补偿按它算，旧版按 activeCount
        // （含排队未发声+释放尾+衰减残部）黑 MIDI
        // 下恒 64、增益恒压到 0.31 音量塌陷。
        var audibleCount = 0
        deadSlotBuffer.removeAll(keepingCapacity: true)
        for index in activeSlots {
            var voice = voices[index]
            // 抢占淡出尾独立于新声部延迟先行衰减
            if voice.fadeSamples > 0 {
                let frames = min(frameCount, voice.fadeSamples)
                for frame in 0..<frames {
                    voice.fadeLeft *= voice.fadeCoef
                    voice.fadeRight *= voice.fadeCoef
                    left[frame] += voice.fadeLeft
                    right[frame] += voice.fadeRight
                }
                voice.fadeSamples -= frames
            }
            // 精确调度：未到点的声部整缓冲跳过
            if voice.delaySamples >= frameCount {
                voice.delaySamples -= frameCount
                if voice.releaseDelaySamples > 0 {
                    voice.releaseDelaySamples = max(
                        0, voice.releaseDelaySamples - frameCount)
                }
                voices[index] = voice
                continue
            }
            let startFrame = max(0, voice.delaySamples)
            voice.delaySamples = 0
            if voice.envelope > 0.01
                || voice.attackProgress < 1 {
                audibleCount += 1
            }
            // 试听声部不吃通道增益/弱音/弯音/颤音；
            // 声像实时取通道值（旧版 noteOn 快照，
            // CC10 自动化对在响长音无效）
            let gain = (voice.audition
                ? master
                : channelGain[voice.channel]
                    * channelSoftGain[voice.channel] * master)
                * voice.amplitude
            var bend = voice.audition
                ? 1 : channelBend[voice.channel]
            if !voice.audition,
               channelModDepth[voice.channel] > 0 {
                // CC1 颤音：满程 ±50 音分
                let cents = channelModDepth[voice.channel]
                    * 50 * sinf(channelModPhase[voice.channel])
                bend *= exp2f(cents / 1200)
            }
            let panLeft = voice.audition
                ? 0.7071 : channelPanLeft[voice.channel]
            let panRight = voice.audition
                ? 0.7071 : channelPanRight[voice.channel]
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
            // 半踏板释放系数逐声部每缓冲算一次，
            // 旧版逐采样 expf（192 声部×960 帧全 exp）
            let voiceReleaseCoef = voice.fastRelease
                ? fastReleaseCoef
                : (voice.releaseTauScale == 1
                    ? releaseCoef
                    : expf(-dt / (0.04
                        * voice.releaseTauScale)))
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
                    // 半踏板 releaseTauScale>1 拉长 tau
                    voice.envelope *= voiceReleaseCoef
                    if voice.envelope < 0.002 {
                        voice.active = false
                        deadSlotBuffer.append(index)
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
                       voice.envelope < 0.002 {
                        voice.active = false
                        deadSlotBuffer.append(index)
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
                    // 零权重谐波跳过（贝斯/长笛/pling 等
                    // 无 3/4 次谐波，分支按声部可预测）
                    sample = voice.h0 * s
                    if voice.h1 != 0 || voice.h3 != 0 {
                        let s2 = 2 * s * c
                        sample += voice.h1 * s2
                        if voice.h3 != 0 {
                            sample += voice.h3
                                * 2 * s2 * (1 - 2 * s * s)
                        }
                    }
                    if voice.h2 != 0 {
                        sample += voice.h2
                            * s * (3 - 4 * s * s)
                    }
                }
                let value = sample * voice.envelope * gain
                voice.lastLeft = value * panLeft
                voice.lastRight = value * panRight
                left[frame] += voice.lastLeft
                right[frame] += voice.lastRight
            }
            voices[index] = voice
        }
        // 本缓冲衰减完的声部统一回收槽位（循环中
        // 不改 activeSlots，免遍历失效）
        for slot in deadSlotBuffer {
            slotDeactivate(slot)
        }
        // 声部数增益补偿（按可听声部数）：8 内全增益，
        // 之上按 sqrt(8/n) 压（32 声部 0.5、64 声部
        // 0.35、192 声部 0.20），地板 0.18 防压没；
        // 平滑防泵动，缓冲内线性斜坡免阶跃。
        let targetGain: Float = audibleCount <= 8 ? 1
            : max(0.18, sqrtf(8 / Float(audibleCount)))
        let gainStart = polyGain
        let smoothing: Float = targetGain < polyGain ? 0.35 : 0.1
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
        os_unfair_lock_unlock(&lock)
    }
}
