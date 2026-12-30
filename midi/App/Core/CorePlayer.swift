import AVFoundation
import Foundation
import MediaPlayer
import UIKit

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

/// SF2 动态增益缓存盒（只在串行准备队列访问）。
private final class SF2ScaleCache: @unchecked Sendable {
    var values: [String: Float] = [:]
}

/// Kestrel 黑 MIDI 同 tick 窗口聚合（纯函数，可
/// 独立自检）：同一 tick 内按 (channel,pitch,
/// velocity) 聚合计数，不要求事件相邻——多轨黑
/// MIDI 同 tick 重复音被其他轨事件隔开，旧版只
/// 合相邻重复命中率近零。键打包 tick<<21 |
/// channel<<14 | pitch<<7 | velocity（tick≤2^40
/// 不溢出 Int64）。增益相加封顶 8 在合成器侧
/// （gainMultiplier 钳制）与 SF2 等效力度侧。
enum CoreKestrelMerge {
    static func key(tick: Int64, channel: Int,
                    pitch: Int, velocity: Int) -> Int64 {
        (tick << 21) | Int64(channel & 0xF) << 14
            | Int64(pitch & 0x7F) << 7
            | Int64(velocity & 0x7F)
    }

    /// 一批事件（同 tick 窗口可跨批，批内聚合；
    /// 跨批的同 tick 余量下一批再聚合，配对计数
    /// 仍正确、只是多占一声部）中每个 noteOn
    /// 组的重复数。muted 通道不计（其 noteOff
    /// 同样跳过，配对自洽）。
    static func counts(
        events: ArraySlice<CoreChannelEvent>,
        muted: Set<Int>) -> [Int64: Int] {
        var result: [Int64: Int] = [:]
        for event in events
        where event.kind == 0x90 && event.data2 > 0
            && !muted.contains(event.channel) {
            result[key(tick: event.tick,
                       channel: event.channel,
                       pitch: Int(event.data1),
                       velocity: Int(event.data2)),
                   default: 0] += 1
        }
        return result
    }

    /// SF2 链合并变换（纯函数）：同 tick 重复
    /// noteOn 合并为一个、力度换等效值
    /// v'=min(127, v·min(count,8)^(1/1.35))（与
    /// 安卓 dispatchSf2 同口径；v 已 127 时无增益
    /// 余量，只省声部）。noteOff 按 (channel,
    /// pitch) LIFO 计数配对：合并组 N 个 noteOff
    /// 只发最后一个，不误杀合法长音、踏板扣留
    /// 计数与单声部一致。CC120/123 清该通道
    /// 配对栈。无配对 noteOff（切点长音的 off）
    /// 原样保留。输入须按 tick 有序（解析保证）。
    static func mergedSF2Events(
        _ events: [CoreChannelEvent]) -> [CoreChannelEvent] {
        let counts = counts(events: events[...], muted: [])
        var seen: Set<Int64> = []
        seen.reserveCapacity(counts.count)
        // (channel,pitch) -> remaining 栈（LIFO）
        var stacks: [Int: [Int]] = [:]
        var result: [CoreChannelEvent] = []
        result.reserveCapacity(events.count)
        for event in events {
            switch event.kind {
            case 0x90 where event.data2 > 0:
                let groupKey = key(
                    tick: event.tick, channel: event.channel,
                    pitch: Int(event.data1),
                    velocity: Int(event.data2))
                if seen.contains(groupKey) { continue }
                seen.insert(groupKey)
                let count = counts[groupKey] ?? 1
                stacks[event.channel * 128
                    + Int(event.data1), default: []]
                    .append(count)
                if count > 1 {
                    let scaled = Double(event.data2)
                        * pow(Double(min(count, 8)),
                              1.0 / 1.35)
                    result.append(CoreChannelEvent(
                        tick: event.tick, time: event.time,
                        status: event.status,
                        data1: event.data1,
                        data2: UInt8(min(127, max(1,
                            Int(scaled.rounded()))))))
                } else {
                    result.append(event)
                }
            case 0x80, 0x90:
                let stackKey = event.channel * 128
                    + Int(event.data1)
                if var stack = stacks[stackKey],
                   let top = stack.last {
                    if top > 1 {
                        stack[stack.count - 1] = top - 1
                        stacks[stackKey] = stack
                        continue  // 合并组余量 noteOff 吞没
                    }
                    stack.removeLast()
                    stacks[stackKey] = stack
                }
                result.append(event)
            case 0xB0 where event.data1 == 120
                || event.data1 == 123:
                for pitch in 0..<128 {
                    stacks[event.channel * 128 + pitch] = []
                }
                result.append(event)
            default:
                result.append(event)
            }
        }
        return result
    }

    /// SF2 动态增益近似（纯函数）：按力度平方
    /// 加权的同时发声量峰值估算所需余量。峰值
    /// ≤10 时给 -1dB（0.891）；更密按 sqrt 收，
    /// 地板 0.25 防压没。AVMIDIPlayer/AUSampler
    /// 无 limiter 可挂、SF2 内部增益未知，这不是
    /// 真限幅（无前瞻、不保证峰值），只是把旧版
    /// 静态 0.8 换成随密度自适应的近似；真限幅
    /// 需自建音频图（大改，不在本批）。
    static func sf2DynamicScale(notes: [CoreNote]) -> Float {
        var deltas: [(time: Double, delta: Double)] = []
        deltas.reserveCapacity(notes.count * 2)
        for note in notes {
            let weight = pow(Double(note.velocity) / 127, 2)
            deltas.append((note.start, weight))
            deltas.append((note.end, -weight))
        }
        // 同刻先减后加（noteOff 先于 noteOn 释放）
        deltas.sort {
            $0.time != $1.time
                ? $0.time < $1.time : $0.delta < $1.delta
        }
        var current = 0.0
        var peak = 0.0
        for entry in deltas {
            current += entry.delta
            if current > peak { peak = current }
        }
        if peak <= 10 { return 0.891 }
        return Float(max(0.25, 0.891 * sqrt(10 / peak)))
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
    /// 当前曲解析失败/零时长：UI 明示失败并给重试，
    /// 不再只剩一个看似能播的播放键（死钮）。
    @Published private(set) var loadFailed = false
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
    @Published private(set) var transpose: Int = min(
        12, max(-12, UserDefaults.standard.integer(
            forKey: "playbackTransposeV1")))
    @Published private(set) var masterVolume: Float = 1
    @Published private(set) var mutedChannels: Set<Int> = [] {
        didSet {
            refreshEffectiveMuted()
            saveMixerSettingsForCurrentTrack()
        }
    }
    @Published private(set) var soloChannels: Set<Int> = [] {
        didSet {
            refreshEffectiveMuted()
            saveMixerSettingsForCurrentTrack()
        }
    }
    @Published private(set) var channelVolumes: [Int: Float] = [:] {
        didSet { saveMixerSettingsForCurrentTrack() }
    }
    @Published private(set) var channelPans: [Int: Float] = [:] {
        didSet { saveMixerSettingsForCurrentTrack() }
    }
    /// load/stop 批量重置+恢复期间抑制按曲存档回写，
    /// 防重置的空态先把存档覆盖掉再恢复。
    private var suppressMixerPersistence = false
    // 无外部消费者：不发布，免 program 密集段全树失效
    private(set) var channelPrograms: [Int: Int] = [:]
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
    /// nonisolated(unsafe)：deinit 需 invalidate，
    /// 其余访问全在主线程（Timer 挂主 RunLoop）。
    private nonisolated(unsafe) var timer: Timer?
    private var anchorDate: Date?
    private var anchorPosition: Double = 0
    private var eventIndex = 0
    private var scheduledUntil: Double = 0
    // 实时演奏状态定长数组（40Hz 调度热路径免字典
    // 哈希/可选链）：CC 平铺 [channel*128+cc]，-1=未设
    private var pedalDown = [Bool](repeating: false, count: 16)
    /// CC64 原始值（半踏板）：>=64 全扣留，32...63
    /// 释放 tau 拉长，<32 正常释放。
    private var pedalValue = [Int](repeating: 0, count: 16)
    /// CC66 延音踏板（sostenuto）状态：踩下时捕获
    /// 当时在响的音，其 noteOff 扣留到踏板抬起，
    /// 踩下后新起的音不受影响。
    private var sostenutoDown = [Bool](repeating: false, count: 16)

    /// noteOn/noteOff 配对栈条目（每 channel×pitch
    /// 一栈，LIFO 配对）：合并组一条目 remaining=
    /// 重复数，N 个 noteOff 逐个扣减、扣满才按
    /// seq 精确释放合并声部——不误杀同音高合法
    /// 长音，踏板扣留也按条目计（旧版只合相邻
    /// 重复、noteOff 逐个释放最早声部，N 个
    /// noteOff 把长音和叠音全掐）。seq=0 为被裁/
    /// 丢弃音的吞没项（其 noteOff 只扣计数）。
    /// LIFO 理由：长音之上叠短重复音时，短音的
    /// noteOff 先到、应先释放短音组；FIFO 会先
    /// 误杀长音。remaining=0 且 pedalHeld/
    /// sostenutoHeld 的条目为已扣留待踏板抬起。
    private struct NoteStackEntry {
        var seq: UInt64
        var remaining: Int
        var pedalHeld = false
        var sostenutoCaptured = false
        var sostenutoHeld = false
    }
    private var noteStacks: [[[NoteStackEntry]]] =
        Array(repeating: Array(repeating: [], count: 128),
              count: 16)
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
    /// 中断进行中：期间手动暂停须清掉中断前意图，
    /// 中断结束不得违背用户刚下的暂停指令自动续播。
    private var interruptionActive = false
    /// 自动续播连续加载失败计数：坏曲自动跳下一首，
    /// 但全队列皆坏时封顶停下，不无限循环跳。
    private var consecutiveAutoLoadFailures = 0
    private var remoteCommandsInstalled = false
    /// 通知/远程命令注册 token：块观察者与远程
    /// 命令 handler 都被系统强持有，旧版不存
    /// token 永不注销——播放器重建一次就多一份
    /// 死观察者（weak self 不崩，但 handler 返回
    /// .success 冒充已处理且无限累积）。deinit
    /// 统一注销。nonisolated(unsafe)：只在 init
    /// 写、deinit 读，无并发访问。
    private nonisolated(unsafe) var observerTokens:
        [NSObjectProtocol] = []
    private nonisolated(unsafe) var remoteCommandTokens:
        [(MPRemoteCommand, Any)] = []

    deinit {
        for token in observerTokens {
            NotificationCenter.default.removeObserver(token)
        }
        for (command, token) in remoteCommandTokens {
            command.removeTarget(token)
        }
        // Timer 须在挂载它的主 RunLoop 线程失效；
        // deinit 可能在任意线程，投递回主线程。
        // 闭包 weak self，失效前触发也只是空转。
        if let timer {
            DispatchQueue.main.async { timer.invalidate() }
        }
    }
    /// 锁屏封面缓存（按 track.id）：updateNowPlaying
    /// 高频调用（seek/暂停/变速）只复用已备好 artwork，
    /// 不每回重提取签名/重渲染；切曲才异步刷新，
    /// 刷新完成且仍是当前曲再补发 Now Playing。
    private var nowPlayingArtwork: MPMediaItemArtwork?
    private var nowPlayingArtworkTrackID: String?
    private var nowPlayingArtworkFetchID: String?
    /// 封面提取失败的曲目：同曲不再重试（旧版每次
    /// seek/暂停/变速 updateNowPlaying 都重新整文件
    /// 解析提取，坏文件锁屏操作连环烧 CPU）。
    /// 切歌/停播清掉，新曲正常提取。
    private var nowPlayingArtworkFailedID: String?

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
    /// 准备态（解析中或 SF2 后台加载中且尚未出声）：
    /// 曲库大卡/列表/歌单详情统一显转圈，不假装
    /// 已在播、也不留播放图标误导用户再点。
    /// 双缓冲重建中旧声仍在响（isPlaying）不算准备态，
    /// 图标保持暂停、点按真暂停。
    var isPreparingPlayback: Bool {
        !isPlaying && (isPreparing || isLoadingSoundFont)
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
    /// SF2 预载探针播放器（启动后台整库加载选中库，
    /// 保留实例暖 OS 音色缓存；首次切真实乐器/试听
    /// 不再等整库加载）。id 对不上即重预载。
    private var preloadedSoundFontPlayer: AVMIDIPlayer?
    private var preloadedSoundFontID: String?
    /// 后台准备串行队列+代际闸门：旧版 global 并发，
    /// 连点 seek/滑杆叠多个整库加载抢内存 CPU，最新
    /// 一次反而最慢。串行且过期任务开工前自弃。
    private static let soundPrepQueue = DispatchQueue(
        label: "core.soundfont-prep", qos: .userInitiated)
    /// SF2 动态增益缓存（key=曲目 id+音符数）：只在
    /// soundPrepQueue 串行队列内访问，免每次 seek/
    /// 滑杆重建都重排全曲音符算峰值。盒装跨线程
    /// （串行队列保证无并发访问）。
    private static let sf2ScaleCache = SF2ScaleCache()
    private let soundPrepGate = SoundPrepGate()
    /// 切歌解析串行队列+代际闸门（同安卓 control
    /// 单线程+loadGeneration）：旧版每 load 一个
    /// detached 并发解析，连点切歌叠多个整文件
    /// 解析抢 CPU/内存、最新一首反而最慢，过期
    /// 结果只靠完成时查代际丢弃。串行且排队中
    /// 已过期的任务开工前自弃、不真解析。
    private static let loadParseQueue = DispatchQueue(
        label: "core.load-parse", qos: .userInitiated)
    private let loadGate = SoundPrepGate()

    init() {
        installObservers()
        installRemoteCommands()
        // 启动清上次划掉/杀进程遗留的灵动岛，
        // 未在播不留孤儿、不叠加重复活动
        LiveActivityManager.cleanupOrphans()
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

    /// 点播入口（单 load 版）：队列与下标先就地对齐，
    /// 只 load 一次并带断点 resume。旧入口先
    /// setQueue(autoplay:false) 触发一次解析、紧接着
    /// 再 load(resume) 第二次解析，首解析纯浪费且
    /// 大曲切歌双倍等。调用方传 library.resumePosition。
    /// 当前曲判定按核心字段全比对，不只 id：
    /// id 只是文件名，同名文件被替换/重扫后
    /// 元数据（时长/音数）已变时，旧快照不得
    /// 冒充新选曲（真机大卡 3329 音 vs 面板
    /// 3580 音、点选原地没反应）。字段不一致
    /// 一律按新曲重载。
    func isCurrent(_ track: CoreTrack) -> Bool {
        guard let current = currentTrack else {
            return false
        }
        return current.id == track.id
            && current.url == track.url
            && current.title == track.title
            && current.duration == track.duration
            && current.channelCount == track.channelCount
            && current.noteCount == track.noteCount
    }

    func playFromLibrary(_ track: CoreTrack,
                         queue tracks: [CoreTrack],
                         resumePosition: Double,
                         autoplay: Bool = true) {
        var list = tracks
        if !list.contains(where: { $0.id == track.id }) {
            list.insert(track, at: 0)
        }
        // 点的正是当前曲（菜单/工具面板/随机等入口
        // 漏判当前曲时落到这里）：只接管目标队列、
        // 不整曲重载回退到断点重播，播放进度与
        // 意图原样保留；autoplay 且尚无起播意图才
        // 补 play。失败曲不走此路，照常重载重试。
        // 要暂停当前曲的入口显式走 togglePlay。
        if isCurrent(track), !loadFailed {
            adoptQueue(list)
            if autoplay, !wantsPlayback {
                play()
            }
            return
        }
        queue = list
        loadInternal(track: track, autoplay: autoplay,
                     startAt: resumePosition,
                     queueIndexOverride: list.firstIndex {
                         $0.id == track.id
                     })
    }

    /// 接管目标队列而不打断当前曲：当前曲在目标
    /// 队列内时换队列+对齐下标（下一首/随机抽
    /// 曲从此按目标队列走），不在则不动旧队列。
    /// 菜单/随机/点歌入口点当前曲时先接管再
    /// toggle，旧版只 toggle、队列仍是上一表面
    /// 的，下一首回退到旧队列与所见列表不符。
    @discardableResult
    func adoptQueue(_ tracks: [CoreTrack]) -> Bool {
        guard let current = currentTrack,
              let index = tracks.firstIndex(where: {
                  $0.id == current.id
              }) else { return false }
        queue = tracks
        queueIndex = index
        return true
    }

    private func loadInternal(track: CoreTrack, autoplay: Bool,
                              startAt startPosition: Double,
                              queueIndexOverride: Int?,
                              autoAdvance: Bool = false) {
        // 同曲同文件解析中重复 load（旧点播入口
        // setQueue+load 双发、准备中再点播）：合并为
        // 一次解析，只更新最新意图/落点/队列槽位，
        // 不作废在途解析重来一遍。
        if isPreparing, parsed == nil,
           let current = currentTrack,
           current.id == track.id, current.url == track.url {
            if let queueIndexOverride {
                queueIndex = queueIndexOverride
            }
            pendingAutoplay = autoplay || pendingAutoplay
            pendingStartPosition = max(0, startPosition)
            position = duration > 0
                ? min(pendingStartPosition, duration)
                : pendingStartPosition
            anchorPosition = position
            lastTickCallback = position
            errorMessage = nil
            loadFailed = false
            updateNowPlaying()
            return
        }
        if !autoAdvance {
            consecutiveAutoLoadFailures = 0
        }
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
        loadGate.update(generation)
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
        loadFailed = false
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
        // 每曲用户通道态在 load 时重置并恢复该曲存档：
        // 解析完成才重置会抹掉加载中用户的调整。移调是
        // 全局设置（设置页/音轨菜单同口径、落盘保留），
        // 不随切歌重置——旧版每 load 清零且回写落盘，
        // 设置页改的移调一切歌就丢、重启也恢复不回来。
        suppressMixerPersistence = true
        mutedChannels = []
        soloChannels = []
        channelVolumes = [:]
        channelPans = [:]
        restoreMixerSettings(forTrackID: track.id)
        suppressMixerPersistence = false
        channelPrograms = [:]
        // 显式重载同曲允许重试封面提取（文件可能已修复）
        if nowPlayingArtworkFailedID == track.id {
            nowPlayingArtworkFailedID = nil
        }
        updateNowPlaying()
        // 串行解析+开工前代际闸门：排队期间已被
        // 更新的切歌作废的任务直接自弃，不真解析
        // 堵住最新一首（见 loadParseQueue 注释）。
        let gate = loadGate
        Self.loadParseQueue.async { [weak self] in
            guard gate.isCurrent(current) else { return }
            let result = Result {
                try CoreLibrary.parse(track: track)
            }
            DispatchQueue.main.async { [weak self] in
                Task { @MainActor [weak self] in
                guard let self, current == self.generation else { return }
                self.isPreparing = false
                switch result {
                case .success(let parsed):
                    self.loadFailed = false
                    // 连续失败计数只在真能播（时长>0）
                    // 时清：零时长也算失败，在此清会让
                    // 全队列零时长自动跳无限循环。
                    if parsed.duration > 0 {
                        self.consecutiveAutoLoadFailures = 0
                    }
                    self.parsed = parsed
                    self.duration = parsed.duration
                    // 解析结果刷新当前快照：面板/大卡/
                    // 实际播放同源，不再 3329 vs 3580
                    // 两份元数据各说各话。
                    if var track = self.currentTrack {
                        track = CoreTrack(
                            id: track.id, title: track.title,
                            url: track.url,
                            duration: parsed.duration,
                            channelCount:
                                parsed.channels.count,
                            noteCount: parsed.notes.count,
                            fileSizeBytes:
                                track.fileSizeBytes,
                            addedAt: track.addedAt)
                        self.currentTrack = track
                        if self.queue.indices.contains(
                            self.queueIndex),
                           self.queue[self.queueIndex].id
                               == track.id {
                            self.queue[self.queueIndex] =
                                track
                        }
                    }
                    // 按曲恢复的 solo 若指向本曲不存在
                    // 的通道，effectiveMuted 会把全部
                    // 通道静音（进度照走整曲无声），且
                    // 混音台只显本曲通道、无从取消该
                    // solo。解析后剪掉不存在的 solo；
                    // mute 指向不存在通道无害不剪。
                    let validChannels = Set(
                        parsed.channels.map(\.channel))
                    if !self.soloChannels
                        .isSubset(of: validChannels) {
                        self.soloChannels
                            .formIntersection(validChannels)
                    }
                    // 继承的 mute/solo 覆盖全部通道时
                    // 整曲无声进度照走：清掉继承静音，
                    // 不让用户对着无声进度猜。
                    if !validChannels.isEmpty,
                       validChannels.isSubset(
                           of: self.effectiveMuted) {
                        self.mutedChannels = []
                        self.soloChannels = []
                    }
                    self.resetChannelState(from: parsed)
                    self.anchorPosition = min(
                        max(0, self.pendingStartPosition),
                        parsed.duration)
                    self.position = self.anchorPosition
                    self.lastTickCallback = self.anchorPosition
                    self.cancelPendingRebuild()
                    if parsed.duration <= 0 {
                        // 零时长曲：不起播不假装在播。
                        // 自动续播撞上则有界跳下一首
                        // （连续失败封顶，全队列零时长
                        // 不无限循环）；手动点播停在此处
                        // 明示失败，点按可重试/切歌。
                        let wasAutoplay = self.pendingAutoplay
                        self.pendingAutoplay = false
                        self.loadFailed = true
                        if autoAdvance, wasAutoplay,
                           self.skipAfterAutoLoadFailure() {
                            self.errorMessage =
                                "上一首时长为零无法播放，已自动跳到下一首"
                        } else {
                            self.errorMessage =
                                "曲目时长为零，无法播放"
                        }
                    } else if self.pendingAutoplay {
                        self.beginPlayback()
                    } else {
                        self.prepareSound(at: self.anchorPosition)
                    }
                    self.updateNowPlaying()
                case .failure(let error):
                    // 失败态落定：清 pending 意图（不留
                    // 假 wantsPlayback）、标 loadFailed
                    // 供 UI 明示重试。自动续播撞坏曲
                    // 有界跳下一首不堵死队列；手动点播
                    // 停在此曲报错，播放键点按即重试
                    // 解析（见 play()），不是死钮。
                    let wasAutoplay = self.pendingAutoplay
                    self.pendingAutoplay = false
                    self.pendingPlayAfterPrep = false
                    self.loadFailed = true
                    self.parsed = nil
                    self.isPlaying = false
                    if autoAdvance, wasAutoplay,
                       self.skipAfterAutoLoadFailure() {
                        self.errorMessage =
                            "上一首无法播放，已自动跳到下一首"
                    } else {
                        self.errorMessage =
                            error.localizedDescription
                    }
                    self.updateNowPlaying()
                }
                }
            }
        }
    }

    /// 自动续播加载失败跳下一首（有界）：尊重循环
    /// 模式（随机另抽、列表循环回队首、播完停在
    /// 队尾不跳）；连续失败达队列长度即停，
    /// 全队列坏曲不无限循环。返回是否已跳。
    private func skipAfterAutoLoadFailure() -> Bool {
        guard queue.count > 1 else { return false }
        consecutiveAutoLoadFailures += 1
        guard consecutiveAutoLoadFailures < queue.count
        else { return false }
        let nextIndex: Int
        if loopMode == .shuffle {
            var candidate = queueIndex
            while candidate == queueIndex {
                candidate = Int.random(in: queue.indices)
            }
            nextIndex = candidate
        } else if queue.indices.contains(queueIndex + 1) {
            nextIndex = queueIndex + 1
        } else if loopMode == .list {
            nextIndex = 0
        } else {
            return false
        }
        loadInternal(track: queue[nextIndex], autoplay: true,
                     startAt: 0, queueIndexOverride: nextIndex,
                     autoAdvance: true)
        return true
    }

    /// 删曲清队列：队列移除该曲；正是当前曲则顺延
    /// 下一首（原槽位后一首顶上，删队尾按循环模式
    /// 回队首或停），播放意图原样带过去——在播/
    /// 准备中删当前曲下一首自动续播，暂停中删则
    /// 下一首落暂停态。队列删空才停播清当前。
    /// 其余队列保留且下标按当前曲重对齐。
    func removeFromQueue(trackID: String) {
        let wasCurrent = currentTrack?.id == trackID
        let autoplay = wantsPlayback
        let deletedIndex = wasCurrent
            ? (queue.indices.contains(queueIndex)
               && queue[queueIndex].id == trackID
               ? queueIndex
               : queue.firstIndex { $0.id == trackID } ?? 0)
            : -1
        queue.removeAll { $0.id == trackID }
        if wasCurrent {
            guard !queue.isEmpty else {
                stopAndClear()
                return
            }
            let nextIndex: Int
            if queue.indices.contains(deletedIndex) {
                nextIndex = deletedIndex
            } else if loopMode == .list
                        || loopMode == .shuffle {
                nextIndex = 0
            } else {
                // 删的是队尾且不循环：无下一首，
                // 停播清当前、队列保留（同 next 队尾口径）
                let remaining = queue
                stopAndClear()
                queue = remaining
                return
            }
            loadInternal(track: queue[nextIndex],
                         autoplay: autoplay, startAt: 0,
                         queueIndexOverride: nextIndex,
                         autoAdvance: autoplay)
        } else if let currentTrack {
            queueIndex = queue.firstIndex {
                $0.id == currentTrack.id
            } ?? -1
        }
    }

    func stopAndClear() {
        generation += 1
        loadGate.update(generation)
        cancelPendingRebuild()
        stopSound()
        queue = []
        currentTrack = nil
        parsed = nil
        isPlaying = false
        // 加载中删当前曲：代际已失效，解析回调不会再清
        // isPreparing，这里必须清，免永久「准备中」假状态。
        isPreparing = false
        loadFailed = false
        wasPlayingBeforeInterruption = false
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
        suppressMixerPersistence = true
        mutedChannels = []
        soloChannels = []
        channelVolumes = [:]
        channelPans = [:]
        suppressMixerPersistence = false
        // 移调全局设置不随停播清除（同 load 口径）
        channelPrograms = [:]
        // 睡眠定时随停播清除，免下一首被旧定时误停。
        sleepDeadline = nil
        sleepRemaining = nil
        nowPlayingArtwork = nil
        nowPlayingArtworkTrackID = nil
        nowPlayingArtworkFetchID = nil
        nowPlayingArtworkFailedID = nil
        // 停播清当前连合成引擎一并停，不留空转渲染
        synth.stopEngine()
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        LiveActivityManager.end()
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
        // 主播放接管：预览先停，不叠声不抢合成器
        if gamePreviewActive { stopGamePreview() }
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
            loadFailed = true
            errorMessage = "曲目时长为零，无法播放"
            return
        }
        if position >= duration - 0.05 {
            if soundMode == .noteBlock {
                // 音符盒直接停声回头：旧版 seek(0) 先
                // chase 一遍、beginPlayback 再 prepare
                // chase 第二遍，大曲主线程双扫控制事件。
                stopSound(keepPosition: true)
                anchorPosition = 0
                position = 0
                lastTickCallback = 0
                onPositionTick?(track, 0)
            } else {
                seek(to: 0)
            }
        }
        beginPlayback()
    }

    func pause() {
        // 只有预览在响时远程/锁屏暂停作用于预览，
        // 不走主暂停把合成引擎停掉留假进度
        if gamePreviewActive, !wantsPlayback {
            pauseGamePreview()
            return
        }
        // 中断期间手动暂停：清中断前意图，中断结束
        // 不自动续播（中断自身触发的 pause 在回调里
        // 于 pause 后才登记意图，不被此处误清）。
        if interruptionActive {
            wasPlayingBeforeInterruption = false
        }
        if isPreparing {
            pendingAutoplay = false
            synth.stopEngine()
            // 准备中暂停也要清灵动岛：旧版直接
            // return，岛上留假播放态（退出即清）
            LiveActivityManager.end()
            return
        }
        guard isPlaying else {
            // SF2 初次加载中（尚无声）取消起播意图：
            // 准备落定为备好暂停态，之后点播放直接起播。
            pendingPlayAfterPrep = false
            synth.stopEngine()
            updateNowPlaying()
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
            // 暂停停引擎：合成器不空转渲染（试听/
            // 续播 startIfNeeded 自会重启）
            synth.stopEngine()
            anchorDate = nil
        } else {
            stopSound(keepPosition: true)
            synth.stopEngine()
        }
        // 暂停即落断点（近尾/开头由曲库侧清除），
        // 不等 5 秒节流、杀进程不丢。
        if let track = currentTrack {
            onPositionTick?(track, position)
        }
        if let deadline = sleepDeadline {
            sleepRemaining = max(
                0, deadline.timeIntervalSinceNow)
            sleepDeadline = nil
        }
        updateNowPlaying()
    }

    /// 全入口统一 toggle（大卡/列表/菜单/歌单详情/
    /// 播放页/锁屏同一口径）：真在播才暂停；准备中
    /// （解析/SF2 加载已登记起播）再点不取消意图——
    /// 加载态未明示时用户连点是以为没点上，取消
    /// 意图只会落成「点了没声音」。要取消走显式
    /// pause（远程暂停/停止键/拔耳机/来电）或切歌。
    /// 准备中尚无意图（暂停态解析）再点则登记起播。
    func togglePlay() {
        if isPlaying {
            // 双缓冲重建中旧播放器仍在响，暂停必须真停
            pause()
        } else if wantsPlayback {
            return
        } else {
            play()
        }
    }

    func stopPlayback() {
        pause()
        seek(to: 0)
        // 停止立即结束灵动岛+释放音频会话，
        // 不留后台常驻（旧版 pause+seek 反而
        // sync 更新活动，岛一直挂着）
        LiveActivityManager.end()
        MPNowPlayingInfoCenter.default()
            .nowPlayingInfo = nil
        try? AVAudioSession.sharedInstance().setActive(
            false, options: .notifyOthersOnDeactivation)
    }

    func seek(to time: Double) {
        // 非有限落点直接拒（同安卓 seekTo）：Swift
        // max(0, NaN)=NaN、min(NaN, 时长)=时长，
        // 不挡会把 NaN 记成断点或直接跳到曲尾；
        // 远程命令/拖动除法都可能送进来。
        guard time.isFinite else { return }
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
        guard let parsed else {
            // 解析失败曲 seek/停止不做死钮：落点先记下
            // 并回显位置，重试解析成功按此落点起播。
            guard currentTrack != nil else { return }
            pendingStartPosition = max(0, time)
            position = duration > 0
                ? min(pendingStartPosition, duration)
                : pendingStartPosition
            anchorPosition = position
            updateNowPlaying()
            return
        }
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
                // 真起播入口统一先停预览（同 beginPlayback）
                if gamePreviewActive { stopGamePreview() }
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
                                 ? queueIndex : nil,
                             autoAdvance: auto)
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
                         startAt: 0, queueIndexOverride: nextIndex,
                         autoAdvance: auto)
        } else if loopMode == .list || loopMode == .shuffle {
            loadInternal(track: queue[0], autoplay: autoplay,
                         startAt: 0, queueIndexOverride: 0,
                         autoAdvance: auto)
        } else {
            // 队列播完：立即结束灵动岛，不暂停
            // 挂岛等过期
            pause()
            seek(to: 0)
            LiveActivityManager.end()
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
        // 同 seek：NaN 经 min/max 钳制仍是 NaN，
        // rate 一旦 NaN 位置锚点全毒化（安卓已挡）。
        guard value.isFinite else { return }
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
        UserDefaults.standard.set(clamped, forKey: "playbackTransposeV1")
        rebuildAtCurrentPosition()
    }

    /// SF2 预载：启动/换库时后台整库加载选中库
    /// （探针 SMF 实例化+prepareToPlay），不分当前
    /// 模式；失败静默，正式播放走原回退链明说。
    func preloadSoundFont() {
        let id = soundFontID
        guard preloadedSoundFontID != id else { return }
        preloadedSoundFontID = id
        Self.soundPrepQueue.async { [weak self] in
            guard let url = CoreSoundFontLocator.url(forID: id),
                  CoreSoundFontLocator
                    .isStructurallyValidSF2(url: url)
            else { return }
            let probe = Data([0x4D, 0x54, 0x68, 0x64,
                              0, 0, 0, 6, 0, 0, 0, 1,
                              0x01, 0xE0, 0x4D, 0x54,
                              0x72, 0x6B, 0, 0, 0, 4,
                              0, 0xFF, 0x2F, 0])
            guard let player = try? AVMIDIPlayer(
                data: probe, soundBankURL: url)
            else { return }
            player.prepareToPlay()
            Task { @MainActor [weak self] in
                guard let self, self.soundFontID == id
                else { return }
                self.preloadedSoundFontPlayer = player
            }
        }
    }

    func setSoundMode(_ mode: CoreSoundMode) {
        guard mode != soundMode else { return }
        // 音色口径变了：旧预览停下防冒充新参数
        if gamePreviewActive { stopGamePreview() }
        soundMode = mode
        rebuildAtCurrentPosition()
    }

    func setSoundFont(id: String) {
        if gamePreviewActive { stopGamePreview() }
        let previous = soundFontID
        soundFontID = id
        UserDefaults.standard.set(id, forKey: "selectedSoundFont")
        preloadSoundFont()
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

    /// 音量下限 0.05 与安卓 MIN_VOLUME 同口径：
    /// 主音量/通道音量持久化被写成 0 时进度照走
    /// 整曲无声（安卓 init 自愈+setter 钳下限，
    /// iOS 此前钳 0 无自愈）。静音走 mute 钮，
    /// 音量推子不承担静音。
    static let minVolume: Float = 0.05

    func setMasterVolume(_ value: Float) {
        guard value.isFinite else { return }
        let clamped = min(1, max(Self.minVolume, value))
        guard clamped != masterVolume else { return }
        masterVolume = clamped
        synth.setMasterGain(Double(masterVolume))
        gamePreviewMasterVolumeChanged()
        if soundMode == .soundFont { scheduleRebuild() }
    }

    func channelVolume(_ channel: Int) -> Float {
        channelVolumes[channel] ?? 1
    }

    func channelPan(_ channel: Int) -> Float {
        channelPans[channel] ?? 0
    }

    func setChannelVolume(_ channel: Int, _ value: Float) {
        guard (0...15).contains(channel), value.isFinite
        else { return }
        let clamped = min(1, max(Self.minVolume, value))
        guard channelVolumes[channel] != clamped else { return }
        channelVolumes[channel] = clamped
        applyChannelGain(channel)
        if soundMode == .soundFont { scheduleRebuild() }
    }

    func setChannelPan(_ channel: Int, _ value: Float) {
        // 同音量/安卓：NaN 声像经钳制仍 NaN 并落盘
        guard (0...15).contains(channel), value.isFinite
        else { return }
        let clamped = min(1, max(-1, value))
        guard channelPans[channel] != clamped else { return }
        channelPans[channel] = clamped
        synth.setChannelPan(channel, Double(clamped))
        if soundMode == .soundFont { scheduleRebuild() }
    }

    func toggleMute(_ channel: Int) {
        guard (0...15).contains(channel) else { return }
        if mutedChannels.contains(channel) {
            mutedChannels.remove(channel)
        } else {
            mutedChannels.insert(channel)
            synth.stopChannel(channel)
        }
        if soundMode == .soundFont { rebuildAtCurrentPosition() }
    }

    func toggleSolo(_ channel: Int) {
        guard (0...15).contains(channel) else { return }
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

    /// 混音台按曲恢复批量落定：音量/Pan/Mute/Solo
    /// 一次写入、只重建一次。旧版逐项调 setter，
    /// 每个 Mute/Solo 都触发一次 SF2 立即重建
    /// （主线程 chase 全扫+后台整库准备作废重来），
    /// 15 通道恢复即十余次重建连环卡顿。
    func applyMixerSettings(volumes: [Int: Float],
                            pans: [Int: Float],
                            muted: Set<Int>,
                            solo: Set<Int>) {
        let mutedBefore = effectiveMuted
        channelVolumes = volumes.filter {
            (0...15).contains($0.key)
        }.mapValues {
            $0.isFinite ? min(1, max(Self.minVolume, $0)) : 1
        }
        channelPans = pans.filter {
            (0...15).contains($0.key)
        }.mapValues { min(1, max(-1, $0)) }
        mutedChannels = muted.filter { (0...15).contains($0) }
        soloChannels = solo.filter { (0...15).contains($0) }
        if soundMode == .noteBlock {
            for channel in channelVolumes.keys {
                applyChannelGain(channel)
            }
            for (channel, pan) in channelPans {
                synth.setChannelPan(channel, Double(pan))
            }
            for channel in effectiveMuted
                .subtracting(mutedBefore) {
                synth.stopChannel(channel)
            }
        } else {
            rebuildAtCurrentPosition()
        }
    }

    // MARK: 混音按曲存档（与混音台旧格式同键同字段）

    private struct MixerTrackSettings: Codable {
        var volumes: [String: Float] = [:]
        var pans: [String: Float] = [:]
        var muted: [Int] = []
        var solo: [Int] = []
    }

    /// 通道态一变即按当前曲存档（音轨头/混音台/菜单
    /// 任意入口都算）。旧版只有混音台提交时存、打开
    /// 混音台才恢复：音轨头改的静音/音量重启全丢，
    /// 重启直接播放也不恢复存档，非得先开混音台。
    private func saveMixerSettingsForCurrentTrack() {
        guard !suppressMixerPersistence,
              let trackID = currentTrack?.id else { return }
        let settings = MixerTrackSettings(
            volumes: Dictionary(uniqueKeysWithValues:
                channelVolumes.map {
                    (String($0.key), $0.value)
                }),
            pans: Dictionary(uniqueKeysWithValues:
                channelPans.map {
                    (String($0.key), $0.value)
                }),
            muted: mutedChannels.sorted(),
            solo: soloChannels.sorted())
        if let data = try? JSONEncoder().encode(settings) {
            UserDefaults.standard.set(
                data, forKey: "mixerPerTrackV1.\(trackID)")
        }
    }

    /// load 时恢复该曲存档（调用方已抑制回写）。
    /// 值域钳制同 applyMixerSettings，坏存档回默认态。
    private func restoreMixerSettings(forTrackID trackID: String) {
        guard let data = UserDefaults.standard.data(
                  forKey: "mixerPerTrackV1.\(trackID)"),
              let settings = try? JSONDecoder().decode(
                  MixerTrackSettings.self, from: data)
        else { return }
        channelVolumes = Dictionary(
            settings.volumes.compactMap { key, value in
                Int(key).map { ($0, value) }
            }, uniquingKeysWith: { _, last in last })
            .filter { (0...15).contains($0.key) }
            .mapValues {
                $0.isFinite ? min(1, max(Self.minVolume, $0)) : 1
            }
        channelPans = Dictionary(
            settings.pans.compactMap { key, value in
                Int(key).map { ($0, value) }
            }, uniquingKeysWith: { _, last in last })
            .filter { (0...15).contains($0.key) }
            .mapValues { $0.isFinite ? min(1, max(-1, $0)) : 0 }
        mutedChannels = Set(settings.muted)
            .filter { (0...15).contains($0) }
        soloChannels = Set(settings.solo)
            .filter { (0...15).contains($0) }
    }

    /// 实际静音集：solo 非空时非 solo 全静音。缓存版：
    /// 40Hz tick 调度每帧取用，旧版每帧新建 Set+扫通道；
    /// 只在 muted/solo/parsed 变化时重算。
    private var cachedEffectiveMuted: Set<Int> = []
    /// UI 电平/调音台共用同一缓存集（coreEffectiveMuted
    /// 转发此处）：旧版 UI 侧每帧重建 Set，Master 电平
    /// 循环内逐通道重建，30fps×16 通道=480 次/秒分配。
    var effectiveMuted: Set<Int> { cachedEffectiveMuted }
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

    /// 睡眠定时按播放时长计：暂停冻结剩余、续播
    /// 重装截止（beginPlayback）。旧版墙钟截止+
    /// 暂停只更新显示：暂停 20 分钟回来显示还剩
    /// 15 分钟、一续播立刻被停。
    func setSleepTimer(minutes: Int?) {
        if let minutes, minutes > 0 {
            sleepRemaining = Double(minutes) * 60
            // 真在播才装截止；解析/SF2 加载中设置
            // 先冻结剩余，真出声时由起播路径重装
            // （armSleepDeadlineIfNeeded）——旧版
            // 加载中设置后 beginPlayback 早已跑完、
            // 完成起播又不重装，定时永不触发。
            sleepDeadline = isPlaying
                ? Date().addingTimeInterval(
                    Double(minutes) * 60)
                : nil
        } else {
            sleepDeadline = nil
            sleepRemaining = nil
        }
    }

    /// 真出声时装睡眠截止（暂停冻结的剩余续计；
    /// 播放中重建/自动下一首截止已在走，不重置）。
    /// SF2 异步准备完成、已备好直达、音符盒起播
    /// 三条真起播路径共用，加载耗时不吃定时。
    private func armSleepDeadlineIfNeeded() {
        if sleepDeadline == nil,
           let remaining = sleepRemaining, remaining > 0 {
            sleepDeadline = Date()
                .addingTimeInterval(remaining)
        }
    }

    /// 试听专用播放器/声部序号：与原曲播放完全
    /// 独立，试听不掐原音、原曲 noteOff 不掐试听。
    private var auditionPlayer: AVMIDIPlayer?
    private var auditionSeq: UInt64 = 0

    // MARK: 工坊实时预览（游戏同参数·真实音色包）
    /// 预览音：tick=游戏 tick（20/s），midi=移调后
    /// 实际音高（pitch 直算等效，不折叠），program=
    /// 游戏音色映射的 GM 真实采样乐器（见
    /// WorkshopUI.previewProgram），isDrums 走 GM
    /// 鼓组通道 9，instrument 仅音色包不可用时合成
    /// 回退用。居中发声，不吃主播放通道声像/弯音/
    /// 移调/静音（静音与移调已在 effectiveNotes 里
    /// 决定这批音本身）。
    struct GamePreviewNote {
        var tick: Int
        var midi: Int
        var velocity: Int
        var program: Int
        var isDrums: Bool
        var instrument: CoreNBInstrument
        /// 释放时刻（游戏 tick）：起播时按音色与同键
        /// 下一音算好，见 normalizedGamePreview。
        var releaseTick: Int = 0
        var channel: Int {
            if isDrums { return 9 }
            // 每种乐器固定通道：同通道中途换 program
            // 会让在响长音串音色；五种旋律音色各占一道。
            switch program {
            case 32: return 1   // bass
            case 24: return 2   // guitar
            case 73: return 3   // flute
            case 9: return 4    // bell
            default: return 0   // harp 及其余
            }
        }
    }
    @Published private(set) var gamePreviewPlaying = false
    /// 已备好/已暂停的预览会话（可续播/拖动，与
    /// 「从未播过」区分，UI 图标与滑杆据此）。
    @Published private(set) var gamePreviewPaused = false
    @Published private(set) var gamePreviewPreparing = false
    @Published private(set) var gamePreviewProgress: Double = 0
    @Published private(set) var gamePreviewDuration: Double = 0
    /// 实际发声口径明示：真实音色包名，或合成回退。
    @Published private(set) var gamePreviewTimbreLabel =
        "真实音色包"
    private var gamePreviewTimer: Timer?
    private var gamePreviewNotes: [GamePreviewNote] = []
    private var gamePreviewIndex = 0
    private var gamePreviewStart: Date?
    private var gamePreviewStartPosition: Double = 0
    private var gamePreviewPosition: Double = 0
    /// 进度发布节流时刻：Timer 0.05s 一 tick，
    /// @Published 每 tick 写会让订阅视图 20fps
    /// 失效重绘；内部位置照常更新，发布≥0.1s
    /// 一次，暂停/结束/seek 强制写不节流。
    private var gamePreviewProgressPublishedAt: Date?
    private var gamePreviewPlayer: AVMIDIPlayer?
    private var gamePreviewUsingSoundFont = false
    private var gamePreviewGeneration = 0
    /// 准备中是否备好自动播（暂停/拖动/音量重备共用意图）
    private var gamePreviewAutoplayIntent = false
    /// 合成回退在响声部（seq 精确释放，不再
    /// stopAll 误杀主播放；旧版预览音从不 noteOff，
    /// 长笛 sustain 声部只进不出叠成嗡鸣）。
    private var gamePreviewVoices:
        [(seq: UInt64, channel: Int, pitch: Int,
          releaseAt: Double)] = []
    private var gamePreviewVolumeWork: DispatchWorkItem?
    private static let gamePreviewQueue = DispatchQueue(
        label: "core.game-preview-prep",
        qos: .userInitiated)

    var gamePreviewActive: Bool {
        gamePreviewPlaying || gamePreviewPaused
            || gamePreviewPreparing
    }

    /// 发布预览进度（单源）：force 时立即写
    /// （暂停/结束/seek/起播落点），否则距上次
    /// 发布不足 0.1s 只更新内部位置不写
    /// @Published，防 20fps 视图失效。
    private func publishGamePreviewProgress(
        force: Bool
    ) {
        let now = Date()
        if !force,
           let last = gamePreviewProgressPublishedAt,
           now.timeIntervalSince(last) < 0.1 {
            return
        }
        gamePreviewProgressPublishedAt = now
        if gamePreviewDuration > 0 {
            gamePreviewProgress = min(
                1, max(0, gamePreviewPosition
                       / gamePreviewDuration))
        } else {
            gamePreviewProgress = 0
        }
    }

    /// 归一化：首音 tick 归零（注入 tick 含 5 tick
    /// 起始偏移/存档绝对 tick，预览不留死寂前奏，
    /// 音间隔不变）、排序、钳制、算释放时刻。
    /// 游戏音是一次性采样衰减、无 noteOff；SF2 持续
    /// 音色（长笛）必须给释放：旋律 1.0s、长笛
    /// 0.45s、鼓 0.3s，且不晚于同通道同音高下一音
    /// 前 1 tick（同键 noteOff 晚到会掐掉新音）。
    private static func normalizedGamePreview(
        _ notes: [GamePreviewNote]
    ) -> [GamePreviewNote] {
        guard let first = notes.map(\.tick).min()
        else { return [] }
        var sorted = notes.map { note -> GamePreviewNote in
            var note = note
            note.tick = max(0, note.tick - first)
            note.midi = min(127, max(0, note.midi))
            note.velocity = min(127, max(1, note.velocity))
            note.program = min(127, max(0, note.program))
            return note
        }.sorted {
            $0.tick != $1.tick ? $0.tick < $1.tick
                : $0.channel < $1.channel
        }
        var nextTickByKey: [Int: Int] = [:]
        for index in sorted.indices.reversed() {
            let note = sorted[index]
            let hold = note.isDrums ? 6
                : (note.program == 73 ? 9 : 20)
            var release = note.tick + hold
            let key = note.channel * 128 + note.midi
            if let next = nextTickByKey[key] {
                release = min(release, max(note.tick + 1,
                                           next - 1))
            }
            sorted[index].releaseTick = release
            nextTickByKey[key] = note.tick
        }
        return sorted
    }

    /// 起播新预览。主播放进行中拒绝（不抢合成器/
    /// 不叠声），返回 false 由 UI 明示先暂停。
    @discardableResult
    func toggleGamePreview(notes: [GamePreviewNote]) -> Bool {
        if gamePreviewPlaying {
            pauseGamePreview()
            return true
        }
        if gamePreviewPaused || gamePreviewPreparing {
            return resumeGamePreview()
        }
        guard !notes.isEmpty else { return false }
        guard !wantsPlayback else {
            errorMessage = "主播放进行中，先暂停再实时预览"
            return false
        }
        stopGamePreview()
        let normalized = Self.normalizedGamePreview(notes)
        guard !normalized.isEmpty else { return false }
        gamePreviewNotes = normalized
        gamePreviewDuration = Double(
            normalized.last?.tick ?? 0) / 20.0 + 1.2
        gamePreviewPosition = 0
        publishGamePreviewProgress(force: true)
        gamePreviewPaused = true
        prepareGamePreview(at: 0, autoplay: true)
        return true
    }

    /// 后台备 SF2：SMF 构建+整库加载不堵主线程
    /// （长曲数万音+大库同步加载曾卡 UI）。候选链：
    /// 真实模式用所选库 → 内置 TimGM6mb → 合成回退
    /// 并明示；音符盒模式直接用内置库（预览恒真实
    /// 音色，不跟随主播放模式），不为预览加载
    /// 79MB 大库。代际守卫：备好前改参/切页/停播
    /// 的过期结果直接丢弃。
    private func prepareGamePreview(at position: Double,
                                    autoplay: Bool) {
        gamePreviewGeneration += 1
        let generation = gamePreviewGeneration
        let notes = gamePreviewNotes
        let volume = masterVolume
        var candidates: [(url: URL, label: String)] = []
        if soundMode == .soundFont {
            let resolved = CoreSoundFontLocator
                .resolvedURL(forID: soundFontID)
            if let url = resolved.url {
                candidates.append((
                    url, resolved.isFallback
                        ? "真实音色 TimGM6mb（内置）"
                        : "真实音色 \(soundFontID)"))
            }
        }
        if let builtin = CoreSoundFontLocator.builtinURL(),
           !candidates.contains(where: { $0.url == builtin }) {
            candidates.append(
                (builtin, "真实音色 TimGM6mb（内置）"))
        }
        gamePreviewPreparing = true
        gamePreviewPosition = position
        gamePreviewAutoplayIntent = autoplay
        Self.gamePreviewQueue.async { [weak self] in
            let data = Self.gamePreviewSMF(
                notes: notes, masterVolume: volume)
            var prepared: (AVMIDIPlayer, String)?
            for candidate in candidates {
                if let player = try? AVMIDIPlayer(
                    data: data,
                    soundBankURL: candidate.url) {
                    player.prepareToPlay()
                    prepared = (player, candidate.label)
                    break
                }
            }
            Task { @MainActor [weak self] in
                guard let self,
                      generation == self.gamePreviewGeneration,
                      !self.gamePreviewNotes.isEmpty
                else { return }
                self.gamePreviewPreparing = false
                if let (player, label) = prepared {
                    self.gamePreviewPlayer = player
                    self.gamePreviewUsingSoundFont = true
                    self.gamePreviewTimbreLabel = label
                    player.currentPosition = min(
                        self.gamePreviewPosition,
                        self.gamePreviewDuration)
                } else {
                    // 音色包全不可用：合成回退并明示，
                    // 不冒充真实音色。
                    self.gamePreviewPlayer = nil
                    self.gamePreviewUsingSoundFont = false
                    self.gamePreviewTimbreLabel =
                        "音色包不可用 · 合成回退"
                }
                self.publishGamePreviewProgress(
                    force: true)
                // 准备期间暂停/拖动只改意图/落点，
                // 不重载整库；完成时按最新值落定
                if self.gamePreviewAutoplayIntent {
                    self.startGamePreviewPlayback()
                } else {
                    self.gamePreviewPaused = true
                }
            }
        }
    }

    /// 预览 SMF：480ppq/120bpm，游戏 tick=48 MIDI
    /// tick（0.05s）；通道 program/CC7=127/CC10=64
    /// 居中/CC11=127/CC64=0 先行，力度含主音量。
    /// 事件先排数组再写 VLQ，长曲 O(n log n) 一遍，
    /// 内存约每音 40B+SMF 每音约 10B。
    private static func gamePreviewSMF(
        notes: [GamePreviewNote], masterVolume: Float
    ) -> Data {
        struct Event {
            var tick: Int
            var order: Int  // 同刻：program/CC < off < on
            var bytes: [UInt8]
        }
        var events: [Event] = []
        events.reserveCapacity(notes.count * 2 + 32)
        var programs: [Int: Int] = [:]
        for note in notes where !note.isDrums {
            programs[note.channel] = note.program
        }
        for (channel, program) in programs {
            events.append(Event(tick: 0, order: 0, bytes: [
                0xC0 | UInt8(channel), UInt8(program)]))
        }
        for channel in Set(notes.map(\.channel)) {
            for (cc, value) in [(7, 127), (10, 64),
                                (11, 127), (64, 0)] {
                events.append(Event(tick: 0, order: 0, bytes: [
                    0xB0 | UInt8(channel), UInt8(cc),
                    UInt8(value)]))
            }
        }
        let scale = Double(min(1, max(0.05, masterVolume)))
        for note in notes {
            let velocity = UInt8(clamping: max(
                1, Int((Double(note.velocity) * scale)
                    .rounded())))
            events.append(Event(
                tick: note.tick * 48, order: 2, bytes: [
                    0x90 | UInt8(note.channel),
                    UInt8(note.midi), velocity]))
            events.append(Event(
                tick: note.releaseTick * 48, order: 1,
                bytes: [0x80 | UInt8(note.channel),
                        UInt8(note.midi), 64]))
        }
        events.sort {
            $0.tick != $1.tick ? $0.tick < $1.tick
                : $0.order < $1.order
        }
        var track: [UInt8] = [0x00, 0xFF, 0x51, 0x03,
                              0x07, 0xA1, 0x20]
        var lastTick = 0
        for event in events {
            var delta = max(0, event.tick - lastTick)
            lastTick = max(lastTick, event.tick)
            var vlq: [UInt8] = [UInt8(delta & 0x7F)]
            delta >>= 7
            while delta > 0 {
                vlq.append(UInt8(delta & 0x7F) | 0x80)
                delta >>= 7
            }
            track.append(contentsOf: vlq.reversed())
            track.append(contentsOf: event.bytes)
        }
        track.append(contentsOf: [0x00, 0xFF, 0x2F, 0x00])
        var data = Data()
        data.append(contentsOf: Array("MThd".utf8))
        data.append(contentsOf: [0, 0, 0, 6, 0, 0, 0, 1,
                                 0x01, 0xE0])
        data.append(contentsOf: Array("MTrk".utf8))
        let length = track.count
        data.append(contentsOf: [
            UInt8((length >> 24) & 0xFF),
            UInt8((length >> 16) & 0xFF),
            UInt8((length >> 8) & 0xFF),
            UInt8(length & 0xFF)])
        data.append(contentsOf: track)
        return data
    }

    private func startGamePreviewPlayback() {
        guard !gamePreviewNotes.isEmpty,
              !wantsPlayback else {
            if wantsPlayback {
                errorMessage = "主播放进行中，先暂停再实时预览"
            }
            gamePreviewPaused = !gamePreviewNotes.isEmpty
            return
        }
        ensurePreferredSampleRate()
        if gamePreviewUsingSoundFont,
           let player = gamePreviewPlayer {
            player.currentPosition = min(
                gamePreviewPosition, gamePreviewDuration)
            gamePreviewStartPosition = gamePreviewPosition
            gamePreviewStart = Date()
            player.play()
        } else {
            guard synth.startIfNeeded() else {
                errorMessage = "音频引擎启动失败，预览已取消"
                stopGamePreview()
                return
            }
            synth.setMasterGain(Double(masterVolume))
            gamePreviewIndex = gamePreviewNotes
                .firstIndex {
                    Double($0.tick) / 20.0
                        >= gamePreviewPosition - 0.001
                } ?? gamePreviewNotes.count
            gamePreviewStartPosition = gamePreviewPosition
            gamePreviewStart = Date()
        }
        gamePreviewPlaying = true
        gamePreviewPaused = false
        gamePreviewTimer?.invalidate()
        let timer = Timer(timeInterval: 0.05,
                          repeats: true) { [weak self] _ in
            self?.gamePreviewTick()
        }
        RunLoop.main.add(timer, forMode: .common)
        gamePreviewTimer = timer
        gamePreviewTick()
    }

    @discardableResult
    func resumeGamePreview() -> Bool {
        if gamePreviewPlaying { return true }
        // 主播放有意图（含切歌/SF2 加载过渡）时
        // 拒绝续播预览，同 toggleGamePreview
        // 口径：UI 直达续播入口不与主播放叠声。
        guard !wantsPlayback else {
            errorMessage = "主播放进行中，先暂停再实时预览"
            return false
        }
        guard gamePreviewPaused || gamePreviewPreparing
        else { return false }
        if gamePreviewPreparing {
            if !gamePreviewAutoplayIntent {
                prepareGamePreview(
                    at: gamePreviewPosition, autoplay: true)
            }
            return true
        }
        if gamePreviewPosition
            >= gamePreviewDuration - 0.05 {
            gamePreviewPosition = 0
        }
        startGamePreviewPlayback()
        return gamePreviewPlaying
    }

    /// 暂停保留会话与进度（旧版只有停止、进度归零，
    /// 长曲预览无法暂停续听）。
    func pauseGamePreview() {
        guard gamePreviewPlaying || gamePreviewPreparing
        else { return }
        if gamePreviewUsingSoundFont,
           let player = gamePreviewPlayer {
            gamePreviewPosition = min(
                gamePreviewDuration,
                max(0, player.currentPosition))
            player.stop()
            player.currentPosition = gamePreviewPosition
        } else if let start = gamePreviewStart {
            gamePreviewPosition = min(
                gamePreviewDuration,
                gamePreviewStartPosition
                    + Date().timeIntervalSince(start))
            releaseGamePreviewVoices()
        }
        if gamePreviewPreparing {
            gamePreviewAutoplayIntent = false
        }
        gamePreviewTimer?.invalidate()
        gamePreviewTimer = nil
        gamePreviewPlaying = false
        gamePreviewPaused = !gamePreviewNotes.isEmpty
        gamePreviewStart = nil
        publishGamePreviewProgress(force: true)
    }

    /// 进度拖动：播放中拖到哪从哪续播，暂停中只落点。
    func seekGamePreview(fraction: Double) {
        guard gamePreviewActive,
              gamePreviewDuration > 0,
              fraction.isFinite else { return }
        let target = min(1, max(0, fraction))
            * gamePreviewDuration
        let wasPlaying = gamePreviewPlaying
        if gamePreviewPreparing {
            gamePreviewPosition = target
            publishGamePreviewProgress(force: true)
            return
        }
        if gamePreviewUsingSoundFont,
           let player = gamePreviewPlayer {
            player.stop()
            player.currentPosition = target
            gamePreviewPosition = target
            if wasPlaying { player.play() }
        } else {
            releaseGamePreviewVoices()
            gamePreviewPosition = target
            if wasPlaying {
                gamePreviewIndex = gamePreviewNotes
                    .firstIndex {
                        Double($0.tick) / 20.0
                            >= target - 0.001
                    } ?? gamePreviewNotes.count
                gamePreviewStartPosition = target
                gamePreviewStart = Date()
            }
        }
        publishGamePreviewProgress(force: true)
    }

    /// 全停并清会话（改参/切来源/切页/主播放接管）。
    /// 只释放预览自己的声部/播放器，不碰主播放。
    func stopGamePreview() {
        gamePreviewGeneration += 1
        gamePreviewVolumeWork?.cancel()
        gamePreviewVolumeWork = nil
        gamePreviewTimer?.invalidate()
        gamePreviewTimer = nil
        gamePreviewPlayer?.stop()
        gamePreviewPlayer = nil
        releaseGamePreviewVoices()
        gamePreviewPlaying = false
        gamePreviewPaused = false
        gamePreviewPreparing = false
        gamePreviewDuration = 0
        gamePreviewPosition = 0
        publishGamePreviewProgress(force: true)
        gamePreviewNotes = []
        gamePreviewIndex = 0
        gamePreviewStart = nil
        gamePreviewUsingSoundFont = false
        gamePreviewAutoplayIntent = false
        gamePreviewTimbreLabel = "真实音色包"
    }

    private func releaseGamePreviewVoices() {
        for voice in gamePreviewVoices {
            synth.noteOff(seq: voice.seq,
                          channel: voice.channel,
                          pitch: voice.pitch)
        }
        gamePreviewVoices = []
    }

    /// 主音量变化：SF2 力度已烘进 SMF，停手 0.3s
    /// 按当前进度重备（与主播放 SF2 重建同口径）；
    /// 合成回退走 masterGain 实时生效不用重备。
    func gamePreviewMasterVolumeChanged() {
        guard gamePreviewActive,
              gamePreviewUsingSoundFont
                  || gamePreviewPreparing
        else { return }
        gamePreviewVolumeWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.gamePreviewActive
                else { return }
                let wasPlaying = self.gamePreviewPlaying
                    || self.gamePreviewAutoplayIntent
                if self.gamePreviewPlaying {
                    self.pauseGamePreview()
                }
                self.prepareGamePreview(
                    at: self.gamePreviewPosition,
                    autoplay: wasPlaying)
            }
        }
        gamePreviewVolumeWork = work
        DispatchQueue.main.asyncAfter(
            deadline: .now() + 0.3, execute: work)
    }

    private func gamePreviewTick() {
        guard gamePreviewPlaying else { return }
        if gamePreviewUsingSoundFont,
           let player = gamePreviewPlayer {
            gamePreviewPosition = min(
                gamePreviewDuration,
                max(0, player.currentPosition))
            publishGamePreviewProgress(force: false)
            let startElapsed = gamePreviewStart.map {
                Date().timeIntervalSince($0)
            } ?? 0
            if gamePreviewPosition
                >= gamePreviewDuration - 0.05
                || (!player.isPlaying
                    && gamePreviewPosition > 0.1)
                || (!player.isPlaying && startElapsed > 2) {
                // 末尾自然结束，或播放器始终没起来
                // （旧版会留假播放态进度不动）
                stopGamePreview()
            }
            return
        }
        guard let start = gamePreviewStart else { return }
        let elapsed = gamePreviewStartPosition
            + Date().timeIntervalSince(start)
        // 提前 60ms 排音，Timer 抖动不漏拍
        let horizon = elapsed + 0.06
        while gamePreviewIndex < gamePreviewNotes.count {
            let note = gamePreviewNotes[gamePreviewIndex]
            let at = Double(note.tick) / 20.0
            if at > horizon { break }
            let seq = synth.noteOn(
                channel: note.channel, pitch: note.midi,
                velocity: note.velocity,
                instrument: note.instrument,
                delaySeconds: max(0, at - elapsed),
                audition: true)
            gamePreviewVoices.append((
                seq: seq, channel: note.channel,
                pitch: note.midi,
                releaseAt: Double(note.releaseTick) / 20.0))
            gamePreviewIndex += 1
        }
        // 到点释放（持续音色不叠嗡鸣）；释放时刻与
        // SF2 路径同一 releaseTick。
        gamePreviewVoices.removeAll { voice in
            guard voice.releaseAt <= horizon else {
                return false
            }
            synth.noteOff(
                seq: voice.seq, channel: voice.channel,
                pitch: voice.pitch,
                delaySeconds: max(0, voice.releaseAt
                                  - elapsed))
            return true
        }
        gamePreviewPosition = min(gamePreviewDuration,
                                  elapsed)
        publishGamePreviewProgress(force: false)
        if elapsed >= gamePreviewDuration {
            stopGamePreview()
        }
    }

    /// 试听单音（编辑器/音色页）。
    /// 旧版两病：①永远走音符盒合成器，SF2 模式
    /// 下试听音色与实际播放不一致；②noteOff 按
    /// (channel,pitch) 释放最早声部，播放中试听
    /// 同音高会掐掉原曲长音（且通道 CC7/静音
    /// 时试听无声）。现 SF2 模式用独立
    /// AVMIDIPlayer+当前音色库+通道 program 试听
    /// （与原曲混音、不替换 midiPlayer）；音符盒
    /// 模式用专用声部（不吃通道增益/声像/弯音，
    /// 按序号释放）。
    func audition(pitch: Int, channel: Int) {
        let clampedPitch = min(127, max(0, pitch))
        let clampedChannel = min(15, max(0, channel))
        if soundMode == .soundFont {
            auditionSoundFont(pitch: clampedPitch,
                              channel: clampedChannel)
            return
        }
        guard synth.startIfNeeded() else { return }
        // 上一试听先释放（只释放试听声部本身）
        if auditionSeq != 0 {
            synth.noteOff(seq: auditionSeq,
                          channel: clampedChannel,
                          pitch: clampedPitch)
        }
        let program = channelPrograms[clampedChannel] ?? 0
        let instrument = clampedChannel == 9
            ? CoreNBInstrument.drum(pitch: clampedPitch)
            : CoreNBInstrument.fromProgram(program)
        let seq = synth.noteOn(
            channel: clampedChannel, pitch: clampedPitch,
            velocity: 100, instrument: instrument,
            audition: true)
        auditionSeq = seq
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            [weak self] in
            guard let self, self.auditionSeq == seq else { return }
            self.auditionSeq = 0
            self.synth.noteOff(seq: seq,
                               channel: clampedChannel,
                               pitch: clampedPitch)
        }
    }

    private func auditionSoundFont(pitch: Int, channel: Int) {
        ensurePreferredSampleRate()
        auditionPlayer?.stop()
        auditionPlayer = nil
        let program = channelPrograms[channel] ?? 0
        // 单音 SMF：program + noteOn(100) 0.6s + noteOff
        var track: [UInt8] = []
        track.append(contentsOf: [0x00, 0xFF, 0x51, 0x03,
                                  0x07, 0xA1, 0x20])  // 120bpm
        track.append(contentsOf: [
            0x00, 0xC0 | UInt8(channel),
            UInt8(clamping: program)])
        // 试听增益走 velocity：AVMIDIPlayer 无
        // volume 成员（2026-12-23 与 12-26 两次
        // 编译翻车），主音量缩放到 100 基准。
        let auditionVelocity = UInt8(clamping:
            max(1, Int((100 * masterVolume).rounded())))
        track.append(contentsOf: [
            0x00, 0x90 | UInt8(channel),
            UInt8(pitch), auditionVelocity])
        // 576 ticks @480ppq/120bpm = 0.6s，VLQ 编码
        track.append(contentsOf: [0x84, 0x40,
                                  0x80 | UInt8(channel),
                                  UInt8(pitch), 64])
        track.append(contentsOf: [0x00, 0xFF, 0x2F, 0x00])
        var data = Data()
        data.append(contentsOf: Array("MThd".utf8))
        data.append(contentsOf: [0, 0, 0, 6, 0, 0, 0, 1,
                                 0x01, 0xE0])
        data.append(contentsOf: Array("MTrk".utf8))
        let length = track.count
        data.append(contentsOf: [
            UInt8((length >> 24) & 0xFF),
            UInt8((length >> 16) & 0xFF),
            UInt8((length >> 8) & 0xFF),
            UInt8(length & 0xFF)])
        data.append(contentsOf: track)
        let bankURL = CoreSoundFontLocator
            .resolvedURL(forID: soundFontID).url
        guard let bankURL,
              let player = try? AVMIDIPlayer(
                data: data, soundBankURL: bankURL) else {
            // 音色库不可用：明说并回退音符盒试听，
            // 不静默用错音色冒充
            errorMessage = "音色库无法加载，试听暂用音符盒。"
            let instrument = channel == 9
                ? CoreNBInstrument.drum(pitch: pitch)
                : CoreNBInstrument.fromProgram(program)
            if synth.startIfNeeded() {
                let seq = synth.noteOn(
                    channel: channel, pitch: pitch,
                    velocity: 100, instrument: instrument,
                    audition: true)
                auditionSeq = seq
                DispatchQueue.main.asyncAfter(
                    deadline: .now() + 0.6) { [weak self] in
                    guard let self,
                          self.auditionSeq == seq else { return }
                    self.auditionSeq = 0
                    self.synth.noteOff(seq: seq,
                                       channel: channel,
                                       pitch: pitch)
                }
            }
            return
        }
        player.prepareToPlay()
        auditionPlayer = player
        player.play()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) {
            [weak self] in
            guard let self, self.auditionPlayer === player
            else { return }
            player.stop()
            self.auditionPlayer = nil
        }
    }

    /// 48kHz 偏好（SF2/音符盒同一口径）：偏好
    /// 失败或硬件不支持时系统回退实际采样率，
    /// AVMIDIPlayer/合成器按实际率工作，不因
    /// 偏好失败中断播放。旧版 SF2 链从未设偏好，
    /// 路由采样率多少是多少，与音符盒不一致。
    private func ensurePreferredSampleRate() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default)
        try? session.setPreferredSampleRate(48_000)
        try? session.setActive(true)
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
        // 主播放接管统一先停工坊预览：切歌自动
        // 续播/seek/参数重建/媒体服务重置都直达
        // 此处不经 play()，旧版只 play() 停预览，
        // 这些路径与预览叠声抢合成器。
        if gamePreviewActive { stopGamePreview() }
        cancelPendingRebuild()
        // 睡眠截止不在此处装：SF2 还要后台加载，
        // 此刻装会把加载耗时算进定时、甚至加载
        // 完即被停；真出声路径统一重装（见
        // armSleepDeadlineIfNeeded）。
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default)
            // 48k 偏好+回退（见 ensurePreferredSampleRate）：
            // SF2 链旧版从未设偏好
            try? session.setPreferredSampleRate(48_000)
            try session.setActive(true)
        } catch {
            // 起播失败清假播放态：seek/重建路径
            // stopSound(keepPosition) 保留 isPlaying
            // 作意图，不清则图标显暂停、进度假走、
            // 实际无声无 timer。
            isPlaying = false
            anchorDate = nil
            errorMessage = "音频会话启动失败"
            updateNowPlaying()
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
            isPlaying = false
            anchorDate = nil
            synth.stopAll()
            errorMessage = "合成器启动失败"
            updateNowPlaying()
            return
        }
        armSleepDeadlineIfNeeded()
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
              let track = currentTrack else {
            // 起播失败不清 isPlaying 会留假播放态
            isPlaying = false
            anchorDate = nil
            updateNowPlaying()
            return
        }
        // 真起播入口统一先停预览（同 beginPlayback）
        if gamePreviewActive { stopGamePreview() }
        ensurePreferredSampleRate()
        synth.stopAll()
        player.rate = rate
        // 数据切点与落点差：续播/双缓冲切换时对齐
        // 实际进度，不回跳到准备开始位置
        if let preparedStart = preparedStartPosition {
            player.currentPosition = max(
                0, anchorPosition - preparedStart)
        }
        player.play()
        armSleepDeadlineIfNeeded()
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
        // 指纹带解析身份：同名文件内容已变时
        // 旧 SF2 不得冒充新曲复用。
        let parsedID = parsed.map {
            "\($0.notes.count)|\($0.duration)"
        } ?? ""
        return [currentTrack?.id ?? "", parsedID,
                soundFontID, String(transpose), muted,
                vols, pans, String(masterVolume)]
            .joined(separator: "|")
    }

    private func beginPlaybackNoteBlock(parsed: CoreParsedMIDI,
                                        track: CoreTrack) {
        // 真起播入口统一先停预览（同 beginPlayback）
        if gamePreviewActive { stopGamePreview() }
        guard synth.startIfNeeded() else {
            isPlaying = false
            anchorDate = nil
            synth.stopAll()
            errorMessage = "合成器启动失败"
            updateNowPlaying()
            return
        }
        armSleepDeadlineIfNeeded()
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
        pedalValue = [Int](repeating: 0, count: 16)
        sostenutoDown = [Bool](repeating: false, count: 16)
        noteStacks = Array(
            repeating: Array(repeating: [], count: 128),
            count: 16)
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
            pedalValue[info.channel] =
                chase.controllers[info.channel]?[64] ?? 0
            pedalDown[info.channel] =
                pedalValue[info.channel] >= 64
            sostenutoDown[info.channel] =
                (chase.controllers[info.channel]?[66] ?? 0) >= 64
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
            // CC1/CC67 chase 落定（seek 后颤音/弱音
            // 不丢，旧版只 chase 增益/声像/弯音）
            if let mod = chase.controllers[info.channel]?[1] {
                synth.setChannelModulation(
                    info.channel, value: mod)
            }
            if let soft = chase.controllers[info.channel]?[67] {
                synth.setChannelSoftPedal(
                    info.channel, value: soft)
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
                // AVMIDIPlayer 无 limiter 可挂（自建
                // 音频图大改不在本批），动态增益近似
                // -1dB：后台按同时发声量峰值算缩放
                // 乘进来（见 sf2DynamicScale），替代
                // 旧版静态 0.8。音符盒侧 tanh 真限幅
                // 同为 -1dB 天花板。
                masterVolume: masterVolume,
                normalizeBankSelect: true,
                startSeconds: startPosition,
                // 与上面同一份 chase，render 内不重扫
                precomputedChase: chase)
            let resolved = CoreSoundFontLocator
                .resolvedURL(forID: soundFontID)
            let bankURL = resolved.url
            let builtinURL = CoreSoundFontLocator.builtinURL()
            let requestedID = soundFontID
            let scaleTrackID = currentTrack?.id ?? ""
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
            // 看门狗不在入队时装：串行队列排队等
            // 前一准备（过期任务渲染中止/整库加载）
            // 的时间不算本任务卡死，旧版入队即计时
            // 会把排队中的最新准备误杀切音符盒。
            // 真正开工后才回主线程装表（见下）。
            cancelSoundPrepWatchdog()
            let parsedCopy = parsed
            let gate = soundPrepGate
            options.shouldContinue = {
                gate.isCurrent(generation)
            }
            Self.soundPrepQueue.async { [weak self] in
                guard gate.isCurrent(generation) else { return }
                DispatchQueue.main.async { [weak self] in
                    Task { @MainActor [weak self] in
                        guard let self,
                              generation
                                  == self.soundPrepGeneration,
                              self.isLoadingSoundFont
                        else { return }
                        self.scheduleSoundPrepWatchdog(
                            generation: generation,
                            requestedID: requestedID)
                    }
                }
                var options = options
                // SF2 链 Kestrel 合并+动态增益（后台
                // 算，不占主线程）：事件流同 tick 聚合
                // +noteOff 配对后喂 renderSMF（其余
                // 字段原样共享，切点长音 dedup 在
                // renderSMF 内已有）。合并只在事件数
                // 较大时做，小曲零开销零行为变化。
                var renderParsed = parsedCopy
                if parsedCopy.events.count > 4096 {
                    renderParsed = CoreParsedMIDI(
                        title: parsedCopy.title,
                        duration: parsedCopy.duration,
                        notes: parsedCopy.notes,
                        channels: parsedCopy.channels,
                        events: CoreKestrelMerge
                            .mergedSF2Events(parsedCopy.events),
                        lyrics: parsedCopy.lyrics,
                        minPitch: parsedCopy.minPitch,
                        maxPitch: parsedCopy.maxPitch,
                        division: parsedCopy.division,
                        isSMPTE: parsedCopy.isSMPTE,
                        timeSignatureNumerator:
                            parsedCopy.timeSignatureNumerator,
                        timeSignatureDenominator:
                            parsedCopy.timeSignatureDenominator,
                        keySignatureSharps:
                            parsedCopy.keySignatureSharps,
                        maxNoteDuration:
                            parsedCopy.maxNoteDuration,
                        tempoSegments: parsedCopy.tempoSegments,
                        controlEvents: parsedCopy.controlEvents,
                        noteEndTree: parsedCopy.noteEndTree)
                }
                let scaleKey = "\(scaleTrackID)|"
                    + "\(parsedCopy.notes.count)|"
                    + "\(parsedCopy.duration)"
                if let cached = Self.sf2ScaleCache.values[scaleKey] {
                    options.masterVolume *= cached
                } else {
                    let scale = CoreKestrelMerge
                        .sf2DynamicScale(notes: parsedCopy.notes)
                    if Self.sf2ScaleCache.values.count > 32 {
                        Self.sf2ScaleCache.values.removeAll()
                    }
                    Self.sf2ScaleCache.values[scaleKey] = scale
                    options.masterVolume *= scale
                }
                let data = renderParsed.renderSMF(
                    options: options)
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
                // 无旧播放器在响：清假播放态，
                // 待起播意图由下面音符盒起播接管
                self.isPlaying = false
                self.anchorDate = nil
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
            isPlaying = false
            anchorDate = nil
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
        // 补触发封顶 96 组 + Kestrel 合并：按
        // (channel,pitch,velocity) 分组增益相加
        // （旧版按 (channel,pitch) 只留最大力度，
        // 其余叠音的 noteOff 无配对、会误杀补触发
        // 声部）。全部组都登记配对栈：入选组带
        // seq、被裁组 seq=0 吞没其 noteOff。
        // 另补 seek 丢延音：踏板踩下后已 noteOff
        // 但被踏板扣留的音不在 activeNotes 里，
        // 旧版 seek 后延音全丢；此处按踏板踩下
        // 时刻回找扣留音一并补触发（登记为
        // pedalHeld，踏板抬起事件释放）。
        struct Group {
            var note: CoreNote
            var count: Int
            var pedalHeld: Bool
        }
        var groups: [Int: Group] = [:]
        func groupKey(_ note: CoreNote,
                      pedalHeld: Bool) -> Int {
            (note.channel * 16384 + note.pitch * 128
                + note.velocity) * 2 + (pedalHeld ? 1 : 0)
        }
        func addGroup(_ note: CoreNote, pedalHeld: Bool) {
            let key = groupKey(note, pedalHeld: pedalHeld)
            if var existing = groups[key] {
                existing.count += 1
                if note.end > existing.note.end {
                    existing.note = note
                }
                groups[key] = existing
            } else {
                groups[key] = Group(note: note, count: 1,
                                    pedalHeld: pedalHeld)
            }
        }
        for note in parsed.activeNotes(atSeconds: startPosition)
        where !muted.contains(note.channel)
            // 恰在落点开始的音由事件流触发，补触发会双响。
            && note.start < startPosition - 0.0005 {
            addGroup(note, pedalHeld: false)
        }
        // 踏板扣留音回找：每通道找最近一次 CC64
        // 踩下时刻（chase 只给终值），窗口内已
        // 结束的音即扣留音。扫描控制事件子集，
        // 与 chase 同量级；候选封顶防长踏板全曲扫。
        let pedalChannels = (0..<16).filter {
            pedalDown[$0] && !muted.contains($0)
        }
        if !pedalChannels.isEmpty {
            var pedalDownSince: [Int: Double] = [:]
            let source = parsed.controlEvents ?? parsed.events
            for event in source {
                if event.time > startPosition { break }
                if event.kind == 0xB0, event.data1 == 64,
                   pedalChannels.contains(event.channel) {
                    if event.data2 >= 64 {
                        if pedalDownSince[event.channel] == nil {
                            pedalDownSince[event.channel] =
                                event.time
                        }
                    } else {
                        pedalDownSince[event.channel] = nil
                    }
                }
            }
            for (channel, since) in pedalDownSince {
                var collected = 0
                for note in parsed.notesOverlapping(
                    from: since, to: startPosition).reversed()
                where note.channel == channel
                    && note.end <= startPosition + 0.0005
                    && note.end > since
                    && note.start < startPosition - 0.0005 {
                    addGroup(note, pedalHeld: true)
                    collected += 1
                    if collected >= 4096 { break }
                }
            }
        }
        let sorted = groups.values.sorted {
            $0.note.velocity * min($0.count, 8)
                > $1.note.velocity * min($1.count, 8)
        }
        let selectedKeys = Set(sorted.prefix(96).map {
            groupKey($0.note, pedalHeld: $0.pedalHeld)
        })
        // 按开始时刻入栈（LIFO 配对顺序与原曲一致）
        for group in sorted.sorted(by: {
            $0.note.start < $1.note.start
        }) {
            let note = group.note
            let key = groupKey(note,
                               pedalHeld: group.pedalHeld)
            let pitch = note.channel == 9
                ? note.pitch
                : min(127, max(0, note.pitch + transpose))
            var seq: UInt64 = 0
            if selectedKeys.contains(key) {
                seq = synth.noteOn(
                    channel: note.channel, pitch: pitch,
                    velocity: note.velocity,
                    instrument: instrument(
                        channel: note.channel,
                        pitch: note.pitch),
                    gainMultiplier: Float(group.count))
            }
            var entry = NoteStackEntry(
                seq: seq,
                remaining: group.pedalHeld ? 0 : group.count,
                pedalHeld: group.pedalHeld)
            if sostenutoDown[note.channel] {
                entry.sostenutoCaptured = true
            }
            noteStacks[note.channel][pitch].append(entry)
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

    /// CC7/CC11 线性归一与安卓对齐（2026-12-25
    /// 核对 CorePlayer.kt：channelVolumes/
    /// Expressions 均 value/127 线性，通道增益
    /// =CC7×CC11×用户×主音量，合成器钳 1.5）。
    /// 旧 iOS (v/127)^1.6 双重压低中低音量通道，
    /// 与安卓差数倍。主音量 iOS 走 synth masterGain
    /// （安卓并入通道增益），乘积口径一致。
    private func channelGainValue(_ channel: Int) -> Double {
        let base = channel * 128
        let cc7Value = liveCC[base + 7]
        let cc11Value = liveCC[base + 11]
        let cc7 = Double(
            min(127, max(0, cc7Value >= 0 ? cc7Value : 100)))
            / 127
        let cc11 = Double(
            min(127, max(0, cc11Value >= 0 ? cc11Value : 127)))
            / 127
        let user = Double(channelVolumes[channel] ?? 1)
        return cc7 * cc11 * user
    }

    private func applyChannelGain(_ channel: Int) {
        guard (0...15).contains(channel) else { return }
        synth.setChannelGain(channel,
                             channelGainValue(channel))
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
        noteStacks = Array(
            repeating: Array(repeating: [], count: 128),
            count: 16)
        pedalValue = [Int](repeating: 0, count: 16)
        pedalDown = [Bool](repeating: false, count: 16)
        sostenutoDown = [Bool](repeating: false, count: 16)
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
            // 练习提速：AB 每跳一圈 +0.05（设置文案与
            // 安卓同口径；旧版只在单曲循环曲终提速，
            // AB 循环开了开关也不提）。量化到 0.05
            // 网格防浮点漂移，封顶 1.5。
            if practiceSpeedUp, rate < 1.5 {
                setRate(min(1.5,
                            (rate * 20 + 1).rounded() / 20))
            }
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
            if practiceSpeedUp, loopMode == .one,
               rate < 1.5 {
                setRate(min(1.5,
                            (rate * 20 + 1).rounded() / 20))
            }
            next(auto: true)
        }
    }

    /// 音符盒事件调度：处理 note/cc/program/bend/踏板。
    /// 提前量自适应 35-120ms（见 tick），noteOn/
    /// noteOff/控制事件全部带延迟到点生效（rate
    /// 由锚点推进吸收）：弯音/CC 自动化按事件
    /// 时刻逐值下发（合成器延迟控制队列，缓冲
    /// 边界生效），不再批内只剩终值提前抹平；
    /// 仅 program 的 UI 发布仍批末合并（防
    /// @Published 逐事件失效全树）。
    ///
    /// 黑 MIDI 防摆烂三闸：
    /// 1. 过期丢弃：主线程卡顿后落后 >90ms 的 noteOn
    ///    直接丢（控制/释放事件照常处理保状态正确），
    ///    不把过期音一口气全砸进声部池追赶。
    /// 2. 单 tick noteOn 预算 512（合并组只占 1）：
    ///    超额丢弃本 tick 后段，游标照常推进。
    /// 3. 单 tick 扫描上限 20000 事件。
    /// 丢弃/过期/被裁的 noteOn 仍登记配对栈吞没项，
    /// 其 noteOff 只扣计数不误杀合法长音。
    ///
    /// Kestrel 合并：批内预扫同 tick 窗口按
    /// (channel,pitch,velocity) 聚合（不要求相邻），
    /// 首现发一声部增益相加封顶 8，余量跳过；
    /// noteOff LIFO 计数配对（见 NoteStackEntry）。
    private func scheduleEvents(now: Double, until horizon: Double) {
        guard let parsed else { return }
        let rateDiv = max(0.25, Double(rate))
        let muted = effectiveMuted
        var noteOnBudget = 512
        var programDirtyMask = 0
        // 定批界：horizon 内且扫描 ≤20000
        var batchEnd = eventIndex
        while batchEnd < parsed.events.count,
              batchEnd - eventIndex < 20_000,
              parsed.events[batchEnd].time <= horizon {
            batchEnd += 1
        }
        let mergeCounts = CoreKestrelMerge.counts(
            events: parsed.events[eventIndex..<batchEnd],
            muted: muted)
        var mergeSeen: Set<Int64> = []
        mergeSeen.reserveCapacity(mergeCounts.count)
        while eventIndex < batchEnd {
            let event = parsed.events[eventIndex]
            eventIndex += 1
            let channel = event.channel
            let delay = max(0, (event.time - now) / rateDiv)
            switch event.kind {
            case 0x90 where event.data2 > 0:
                if muted.contains(channel) { continue }
                let groupKey = CoreKestrelMerge.key(
                    tick: event.tick, channel: channel,
                    pitch: Int(event.data1),
                    velocity: Int(event.data2))
                if mergeSeen.contains(groupKey) { continue }
                mergeSeen.insert(groupKey)
                let count = mergeCounts[groupKey] ?? 1
                let pitch = channel == 9
                    ? Int(event.data1)
                    : min(127, max(0,
                        Int(event.data1) + transpose))
                var seq: UInt64 = 0
                if event.time >= now - 0.09, noteOnBudget > 0 {
                    noteOnBudget -= 1
                    seq = synth.noteOn(
                        channel: channel, pitch: pitch,
                        velocity: Int(event.data2),
                        instrument: instrument(
                            channel: channel,
                            pitch: Int(event.data1)),
                        delaySeconds: delay,
                        gainMultiplier: Float(count))
                }
                // 过期/超预算 seq=0 吞没项：noteOff
                // 只扣计数。sostenuto 踩下后新起的音
                // 不捕获（捕获只发生在踩下时刻）。
                noteStacks[channel][pitch].append(
                    NoteStackEntry(seq: seq, remaining: count))
            case 0x80, 0x90:
                if muted.contains(channel) { continue }
                let pitch = channel == 9
                    ? Int(event.data1)
                    : min(127, max(0,
                        Int(event.data1) + transpose))
                handleNoteOff(channel: channel, pitch: pitch,
                              delaySeconds: delay)
            case 0xC0:
                livePrograms[channel] = Int(event.data1)
                programDirtyMask |= 1 << channel
            case 0xE0:
                liveBend[channel] =
                    Int(event.data1) | (Int(event.data2) << 7)
                synth.setChannelBend(
                    channel,
                    semitones: (Double(liveBend[channel]) - 8192)
                        / 8192 * bendRanges[channel],
                    delaySeconds: delay)
            case 0xB0:
                handleController(
                    channel: channel,
                    controller: Int(event.data1),
                    value: Int(event.data2),
                    delaySeconds: delay)
            default:
                break
            }
        }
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
        scheduledUntil = horizon
    }

    /// 半踏板释放 tau 倍率：CC64<32 正常，32...63
    /// 线性拉长到 8 倍，>=64 全扣留（不走此路）。
    private func halfPedalTauScale(_ channel: Int) -> Float {
        let value = pedalValue[channel]
        if value < 32 { return 1 }
        if value >= 64 { return 8 }
        return 1 + Float(value - 31) / 32 * 7
    }

    /// 配对完成条目的释放：踏板全扣留/延音扣留
    /// 先扣住（条目回栈 remaining=0），否则按
    /// seq 精确释放（半踏板拉长 tau）。
    private func completeRelease(
        channel: Int, pitch: Int, entry: NoteStackEntry,
        delaySeconds: Double) {
        var entry = entry
        if pedalValue[channel] >= 64 {
            entry.pedalHeld = true
            entry.sostenutoHeld = false
            noteStacks[channel][pitch].append(entry)
        } else if sostenutoDown[channel],
                  entry.sostenutoCaptured {
            entry.sostenutoHeld = true
            entry.pedalHeld = false
            noteStacks[channel][pitch].append(entry)
        } else {
            synth.noteOff(
                seq: entry.seq, channel: channel,
                pitch: pitch, delaySeconds: delaySeconds,
                releaseTauScale: halfPedalTauScale(channel))
        }
    }

    private func handleNoteOff(channel: Int, pitch: Int,
                               delaySeconds: Double) {
        // LIFO：找最近一个 remaining>0 的条目扣减。
        // 原地改栈（旧版 var stack 拷贝触发 CoW 整栈
        // 复制，黑 MIDI 同音高深栈每 noteOff 一份）；
        // 栈顶即目标是常态，先查栈顶免全栈扫描。
        // 不持有栈副本（持有会让原地改触发 CoW）
        let stackCount = noteStacks[channel][pitch].count
        let target: Int? = stackCount > 0
            && noteStacks[channel][pitch][stackCount - 1]
                .remaining > 0
            ? stackCount - 1
            : noteStacks[channel][pitch]
                .lastIndex(where: { $0.remaining > 0 })
        if let index = target {
            noteStacks[channel][pitch][index].remaining -= 1
            if noteStacks[channel][pitch][index]
                .remaining > 0 {
                return
            }
            let entry = noteStacks[channel][pitch]
                .remove(at: index)
            completeRelease(channel: channel, pitch: pitch,
                            entry: entry,
                            delaySeconds: delaySeconds)
        } else {
            // 无配对（切点前起音未补触发等）：通用
            // 释放兜底，只释放最早一个同音高声部
            if pedalValue[channel] < 64 {
                synth.noteOff(channel: channel, pitch: pitch,
                              delaySeconds: delaySeconds)
            }
        }
    }

    /// 踏板抬起（CC64 降到 <64）：释放全部扣留
    /// 条目，半踏板值决定释放 tau；延音仍扣留的
    /// 转延音扣留。
    private func releasePedalHeld(channel: Int,
                                  delaySeconds: Double) {
        for pitch in 0..<128 {
            let stack = noteStacks[channel][pitch]
            guard stack.contains(where: { $0.pedalHeld })
            else { continue }
            var kept: [NoteStackEntry] = []
            var releasing: [NoteStackEntry] = []
            for entry in stack {
                if entry.pedalHeld {
                    releasing.append(entry)
                } else {
                    kept.append(entry)
                }
            }
            noteStacks[channel][pitch] = kept
            for var entry in releasing {
                entry.pedalHeld = false
                if sostenutoDown[channel],
                   entry.sostenutoCaptured {
                    entry.sostenutoHeld = true
                    noteStacks[channel][pitch].append(entry)
                } else {
                    synth.noteOff(
                        seq: entry.seq, channel: channel,
                        pitch: pitch,
                        delaySeconds: delaySeconds,
                        releaseTauScale:
                            halfPedalTauScale(channel))
                }
            }
        }
    }

    /// 延音踏板抬起：释放延音扣留条目（延音踏板
    /// 仍踩下则转延音扣留）。
    private func releaseSostenutoHeld(channel: Int,
                                      delaySeconds: Double) {
        for pitch in 0..<128 {
            let stack = noteStacks[channel][pitch]
            guard stack.contains(where: { $0.sostenutoHeld })
            else { continue }
            var kept: [NoteStackEntry] = []
            var releasing: [NoteStackEntry] = []
            for entry in stack {
                if entry.sostenutoHeld {
                    releasing.append(entry)
                } else {
                    kept.append(entry)
                }
            }
            noteStacks[channel][pitch] = kept
            for var entry in releasing {
                entry.sostenutoHeld = false
                if pedalValue[channel] >= 64 {
                    entry.pedalHeld = true
                    noteStacks[channel][pitch].append(entry)
                } else {
                    synth.noteOff(
                        seq: entry.seq, channel: channel,
                        pitch: pitch,
                        delaySeconds: delaySeconds,
                        releaseTauScale:
                            halfPedalTauScale(channel))
                }
            }
        }
    }

    private func handleController(
        channel: Int, controller: Int, value: Int,
        delaySeconds: Double) {
        liveCC[channel * 128 + controller] = value
        switch controller {
        case 7, 11:
            synth.setChannelGain(
                channel, channelGainValue(channel),
                delaySeconds: delaySeconds)
        case 10:
            if channelPans[channel] == nil {
                synth.setChannelPan(
                    channel, Double(value) / 63.5 - 1,
                    delaySeconds: delaySeconds)
            }
        case 1:
            // 调制轮颤音（旧版完全忽略）
            synth.setChannelModulation(
                channel, value: value,
                delaySeconds: delaySeconds)
        case 67:
            // 弱音踏板（旧版完全忽略）
            synth.setChannelSoftPedal(
                channel, value: value,
                delaySeconds: delaySeconds)
        case 64:
            let wasDown = pedalValue[channel] >= 64
            pedalValue[channel] = value
            pedalDown[channel] = value >= 64
            if wasDown, value < 64 {
                releasePedalHeld(channel: channel,
                                 delaySeconds: delaySeconds)
            }
        case 66:
            // 延音踏板：踩下捕获当时在响的条目
            // （remaining>0，事件时刻口径），抬起
            // 释放扣留。旧版完全忽略。
            if value >= 64 {
                if !sostenutoDown[channel] {
                    sostenutoDown[channel] = true
                    for pitch in 0..<128 {
                        for index in
                            noteStacks[channel][pitch].indices
                        where noteStacks[channel][pitch][index]
                            .remaining > 0 {
                            noteStacks[channel][pitch][index]
                                .sostenutoCaptured = true
                        }
                    }
                }
            } else if sostenutoDown[channel] {
                sostenutoDown[channel] = false
                releaseSostenutoHeld(
                    channel: channel,
                    delaySeconds: delaySeconds)
            }
        case 101:
            rpnMSB[channel] = value
        case 100:
            rpnLSB[channel] = value
        case 6 where rpnMSB[channel] == 0 && rpnLSB[channel] == 0:
            let fine = liveCC[channel * 128 + 38]
            bendRanges[channel] = Double(value)
                + Double(fine >= 0 ? fine : 0) / 100
            synth.setChannelBend(
                channel,
                semitones: (Double(liveBend[channel]) - 8192)
                    / 8192 * bendRanges[channel],
                delaySeconds: delaySeconds)
        case 38 where rpnMSB[channel] == 0 && rpnLSB[channel] == 0:
            let coarse = Int(bendRanges[channel])
            bendRanges[channel] = Double(coarse) + Double(value) / 100
            synth.setChannelBend(
                channel,
                semitones: (Double(liveBend[channel]) - 8192)
                    / 8192 * bendRanges[channel],
                delaySeconds: delaySeconds)
        case 120:
            // All Sound Off：立即全停（含踏板扣留），
            // 不等踏板抬起。按 seq 快速释放全部
            // 条目，试听声部不受影响。旧版与 123
            // 同处理且顺带清踏板态。
            for pitch in 0..<128 {
                for entry in noteStacks[channel][pitch] {
                    synth.noteOff(
                        seq: entry.seq, channel: channel,
                        pitch: pitch,
                        delaySeconds: delaySeconds,
                        fastRelease: true)
                }
                noteStacks[channel][pitch] = []
            }
        case 123:
            // All Notes Off：等效全部 noteOff，尊重
            // 踏板/延音扣留（扣留音等踏板抬起），
            // 与 120 的立即全停区分。旧版直接
            // stopChannel 把扣留音也掐了。
            for pitch in 0..<128 {
                let stack = noteStacks[channel][pitch]
                var completing: [NoteStackEntry] = []
                var kept: [NoteStackEntry] = []
                for var entry in stack {
                    if entry.remaining > 0 {
                        entry.remaining = 0
                        completing.append(entry)
                    } else {
                        kept.append(entry)
                    }
                }
                noteStacks[channel][pitch] = kept
                for entry in completing {
                    completeRelease(
                        channel: channel, pitch: pitch,
                        entry: entry,
                        delaySeconds: delaySeconds)
                }
            }
        case 121:
            // Reset All Controllers：增益/声像/弯音/
            // 调制/弱音回默认，踏板+延音抬起释放
            // 扣留（旧版只清 CC 表+踏板，CC1/66/67
            // 状态残留）
            for cc in 0..<128 {
                liveCC[channel * 128 + cc] = -1
            }
            liveBend[channel] = 8192
            rpnMSB[channel] = -1
            rpnLSB[channel] = -1
            synth.setChannelGain(
                channel, channelGainValue(channel),
                delaySeconds: delaySeconds)
            if channelPans[channel] == nil {
                synth.setChannelPan(channel, 0,
                                    delaySeconds: delaySeconds)
            }
            synth.setChannelBend(channel, semitones: 0,
                                 delaySeconds: delaySeconds)
            synth.setChannelModulation(
                channel, value: 0, delaySeconds: delaySeconds)
            synth.setChannelSoftPedal(
                channel, value: 0, delaySeconds: delaySeconds)
            if pedalValue[channel] >= 64 {
                pedalValue[channel] = 0
                pedalDown[channel] = false
                releasePedalHeld(channel: channel,
                                 delaySeconds: delaySeconds)
            } else {
                pedalValue[channel] = 0
                pedalDown[channel] = false
            }
            if sostenutoDown[channel] {
                sostenutoDown[channel] = false
                releaseSostenutoHeld(
                    channel: channel,
                    delaySeconds: delaySeconds)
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
        remoteCommandTokens.append((center.playCommand, center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in self?.play() }
            return .success
        }))
        remoteCommandTokens.append((center.pauseCommand, center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in self?.pause() }
            return .success
        }))
        remoteCommandTokens.append((center.togglePlayPauseCommand, center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in self?.togglePlay() }
            return .success
        }))
        remoteCommandTokens.append((center.nextTrackCommand, center.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in self?.next() }
            return .success
        }))
        remoteCommandTokens.append((center.previousTrackCommand, center.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in self?.previous() }
            return .success
        }))
        center.skipForwardCommand.preferredIntervals = [15]
        remoteCommandTokens.append((center.skipForwardCommand, center.skipForwardCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in self?.seekBy(15) }
            return .success
        }))
        center.skipBackwardCommand.preferredIntervals = [15]
        remoteCommandTokens.append((center.skipBackwardCommand, center.skipBackwardCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in self?.seekBy(-15) }
            return .success
        }))
        remoteCommandTokens.append((center.changePlaybackPositionCommand, center.changePlaybackPositionCommand.addTarget {
            [weak self] event in
            guard let event = event
                as? MPChangePlaybackPositionCommandEvent
            else { return .commandFailed }
            let target = event.positionTime
            Task { @MainActor [weak self] in self?.seek(to: target) }
            return .success
        }))
        center.changePlaybackRateCommand.supportedPlaybackRates =
            Self.speeds.map { NSNumber(value: $0) }
        remoteCommandTokens.append((center.changePlaybackRateCommand, center.changePlaybackRateCommand.addTarget {
            [weak self] event in
            guard let event = event
                as? MPChangePlaybackRateCommandEvent
            else { return .commandFailed }
            let target = event.playbackRate
            Task { @MainActor [weak self] in
                self?.setRate(target)
            }
            return .success
        }))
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
        // 灵动岛按播放意图同步：切歌解析/SF2
        // 加载过渡（isPlaying=false 但 pending
        // autoplay 已登记）保留并更新活动，
        // 不误杀；明确暂停/停止/播完意图落定
        // 为假时 sync 立即结束（暂停即清不变）。
        LiveActivityManager.sync(
            title: CoreTitleFormatter.title(
                for: track, aliases: aliases, unnamed: [:]),
            wantsPlayback: wantsPlayback,
            position: currentPositionNow(),
            duration: duration, rate: Double(rate))
    }

    private func refreshNowPlayingArtwork(for track: CoreTrack) {
        guard nowPlayingArtworkFetchID != track.id,
              nowPlayingArtworkFailedID != track.id else { return }
        nowPlayingArtworkFetchID = track.id
        Task { [weak self] in
            let image = await MidiCoverArtEngine
                .nowPlayingArtwork(track: track)
            guard let self else { return }
            if self.nowPlayingArtworkFetchID == track.id {
                self.nowPlayingArtworkFetchID = nil
            }
            // 等待期间已切曲：旧封面不盖新曲锁屏
            guard self.currentTrack?.id == track.id else { return }
            guard let image else {
                self.nowPlayingArtworkFailedID = track.id
                return
            }
            self.nowPlayingArtwork = MPMediaItemArtwork(
                boundsSize: CGSize(width: 600, height: 600)
            ) { _ in image }
            self.nowPlayingArtworkTrackID = track.id
            self.updateNowPlaying()
        }
    }

    private func installObservers() {
        let center = NotificationCenter.default
        // kotiya 口径：退出了就不要在后台。
        // 退后台且未在播（非主动留后台播放）：
        // 立即结束灵动岛+释放音频会话；真在
        // 播才保留后台播放与灵动岛。正常退出
        // 无条件结束（旧版在播退出 guard 拦下
        // 不清，岛留着）。划掉应用系统不给
        // 回调，靠暂停即清+曲终过期+下次
        // 启动清孤儿兜底。
        for name in [
            UIApplication.didEnterBackgroundNotification,
            UIApplication.willTerminateNotification,
        ] {
            observerTokens.append(center.addObserver(
                forName: name, object: nil,
                queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self,
                          name == UIApplication
                              .willTerminateNotification
                              || !self.wantsPlayback
                    else { return }
                    // 退后台无主播放意图：明确停工坊
                    // 预览，不留后台叠声/空转（旧版只
                    // 清岛与会话，预览 timer 继续跑）。
                    if self.gamePreviewActive {
                        self.stopGamePreview()
                    }
                    LiveActivityManager.end()
                    MPNowPlayingInfoCenter.default()
                        .nowPlayingInfo = nil
                    try? AVAudioSession.sharedInstance()
                        .setActive(
                            false,
                            options:
                                .notifyOthersOnDeactivation)
                }
            })
        }
        observerTokens.append(center.addObserver(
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
                    // SF2 加载中/解析中已登记起播同样算
                    // 在播意图：旧版只看 isPlaying，来电
                    // 时准备完成照样起播盖过来电。
                    // 意图在 pause 之后登记：pause 内
                    // 中断期清意图逻辑不误清本次登记；
                    // 中断期间用户手动暂停则清掉它，
                    // 结束不再自动续播。
                    self.interruptionActive = true
                    let wasPlaying = self.wantsPlayback
                    if wasPlaying {
                        self.pause()
                    } else {
                        // 预览同暂停保留进度，来电/拔耳机
                        // 不许预览继续外放
                        self.pauseGamePreview()
                        self.synth.stopEngine()
                        self.auditionPlayer?.stop()
                        self.auditionPlayer = nil
                    }
                    self.wasPlayingBeforeInterruption =
                        wasPlaying
                case .ended:
                    self.interruptionActive = false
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
        observerTokens.append(center.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification,
            object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let wasPlaying = self.wantsPlayback
                self.stopGamePreview()
                let now = self.currentPositionNow()
                self.stopSound(keepPosition: true)
                self.synth.resetAfterMediaServicesReset()
                self.anchorPosition = now
                self.position = now
                self.isPlaying = false
                // 解析中（parsed=nil）不起播：pending
                // 意图保留，解析完成按意图起播。
                if wasPlaying, self.parsed != nil {
                    self.beginPlayback()
                }
            }
        })
        observerTokens.append(center.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil, queue: .main) { [weak self] note in
            guard let raw = note.userInfo?[
                AVAudioSessionRouteChangeReasonKey] as? UInt,
                  let reason =
                    AVAudioSession.RouteChangeReason(
                        rawValue: raw) else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                if reason == .oldDeviceUnavailable {
                    // 拔耳机：按 wantsPlayback 判（含解析/
                    // SF2 加载中待播意图），暂停并停引擎，
                    // 不在准备完成后外放出声；无播放意图
                    // 时也停引擎与试听，防试听音外放。
                    if self.wantsPlayback {
                        self.pause()
                    } else {
                        // 预览同暂停保留进度，来电/拔耳机
                        // 不许预览继续外放
                        self.pauseGamePreview()
                        self.synth.stopEngine()
                        self.auditionPlayer?.stop()
                        self.auditionPlayer = nil
                    }
                } else if reason == .newDeviceAvailable {
                    // 新路由（耳机/蓝牙）重申 48k 偏好，
                    // 不重探则新设备采样率随缘
                    self.ensurePreferredSampleRate()
                }
            }
        })
    }
}
