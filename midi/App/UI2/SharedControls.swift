import Combine
import SwiftUI
import ExpressiveUI

// MARK: - 时间格式化（旧 Stores.swift 删除后迁入，口径不变）

func formatTime(_ seconds: Double) -> String {
    CoreTimeFormat.string(seconds)
}

func formatTimeTenths(_ seconds: Double) -> String {
    CoreTimeFormat.tenths(seconds)
}

/// 倍速文本唯一口径：最多两位小数去尾零、区域小数点
/// （0.5×/1×/1.25×）。旧版 %.2g 是两位有效数字，
/// 1.25 被显成 1.2×，与实际倍速对不上。
extension View {
    /// 文字钮命中面：裸 Button("文字") 命中只有字高
    /// （12–14pt 字约 14–17pt），点字上下空白无反应
    /// ——同安卓「外层撑高不可点」点不动一类。统一
    /// 撑到 44×44、contentShape 锁满，视觉文字不变。
    func textButtonHitTarget() -> some View {
        frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
    }
}

func speedText(_ rate: Float) -> String {
    let value = rate.isFinite ? Double(rate) : 1
    return value.formatted(
        .number.precision(.fractionLength(0...2))) + "×"
}

// MARK: - 手机模块化容器

/// 手机模块头一行：标题 + 右侧动作/摘要（同组
/// 间距 titleGap 8）。列表页模块分组用，不套卡
/// 避免容器套容器；卡组页用 PhoneModule。
struct PhoneModuleHeader<Trailing: View>: View {
    let title: String
    var summary: String? = nil
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(spacing: DesignTokens.titleGap) {
            Text(title)
                .scaledFont(size: 17, weight: .bold,
                            relativeTo: .headline)
                .foregroundStyle(DesignTokens.ink)
                .lineLimit(1)
            if let summary {
                Text(summary)
                    .scaledFont(size: 12, weight: .medium,
                                relativeTo: .footnote)
                    .foregroundStyle(DesignTokens.inkSecondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            trailing()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension PhoneModuleHeader where Trailing == EmptyView {
    init(title: String, summary: String? = nil) {
        self.init(title: title, summary: summary) {
            EmptyView()
        }
    }
}

/// 手机模块卡：模块头一行（标题+动作）+ 内容区，
/// 内距 gap 16、头与内容 titleGap 8；页边 24 /
/// 卡间 16 由页面骨架给。纯色实底（card），
/// 深色只留玻璃高光描边。只包裸内容，已是
/// 卡片组的内容用 PhoneModuleHeader 分组。
struct PhoneModule<Content: View, Trailing: View>: View {
    let title: String
    var summary: String? = nil
    @ViewBuilder var trailing: () -> Trailing
    @ViewBuilder var content: () -> Content

    @ObservedObject private var themeStore =
        UI2ThemeStore.shared
    var body: some View {
        if themeStore.isExpressive {
            ExpressiveCard(.filled) {
                VStack(alignment: .leading,
                       spacing: DesignTokens.titleGap) {
                    PhoneModuleHeader(
                        title: title,
                        summary: summary) {
                        trailing()
                    }
                    content()
                }
                .padding(DesignTokens.gap)
                .frame(maxWidth: .infinity,
                       alignment: .leading)
            }
        } else {
        VStack(alignment: .leading,
               spacing: DesignTokens.titleGap) {
            PhoneModuleHeader(title: title, summary: summary) {
                trailing()
            }
            content()
        }
        .padding(DesignTokens.gap)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DesignTokens.card,
                    in: RoundedRectangle(
                        cornerRadius: DesignTokens.cardRadius,
                        style: .continuous))
        .overlay(RoundedRectangle(
            cornerRadius: DesignTokens.cardRadius,
            style: .continuous)
            .stroke(DesignTokens.glassStroke,
                    lineWidth: DesignTokens.glassStrokeWidth))
        }
    }
}

extension PhoneModule where Trailing == EmptyView {
    init(title: String, summary: String? = nil,
         @ViewBuilder content: @escaping () -> Content) {
        self.init(title: title, summary: summary,
                  trailing: { EmptyView() },
                  content: content)
    }
}

// MARK: - 共用小件（M/S、电平表、dB）+ Core 适配小件
// CorePlayer 无 selectedChannel/effectiveMuted、
// CoreParsedMIDI 无 level、CoreChannelInfo 无乐器名：
// 在本文件本地实现，不改 Core、不依赖旧引擎。

/// 播放设置持久化桥：CorePlayer 的循环模式/练习提速/
/// 主音量/移调/倍速/音色模式只在内存，设置页改完
/// 重启全丢。首次 attach 先恢复落盘值再订阅发布者
/// 回写；各入口页 onAppear 调用，幂等。倍速安卓不
/// 落盘，iOS 设置页有倍速档、重启须保留，故落盘
/// （练习提速改的倍速同样保留，与设置档同一值）。
@MainActor
final class PlaybackSettingsPersistence {
    static let shared = PlaybackSettingsPersistence()
    /// 弱引用判同：旧版存 ObjectIdentifier，引擎
    /// 释放后新引擎恰好复用同一地址时 attach 被
    /// 误判已挂载、订阅永不建立，设置不再落盘。
    private weak var attachedEngine: CorePlayer?
    private var cancellables: Set<AnyCancellable> = []

    private init() {}

    func attach(_ engine: CorePlayer) {
        guard attachedEngine !== engine else { return }
        attachedEngine = engine
        cancellables.removeAll()
        let defaults = UserDefaults.standard
        if let raw = defaults.string(
            forKey: "playbackLoopModeV1"),
           let mode = CoreLoopMode(rawValue: raw) {
            engine.loopMode = mode
        }
        if defaults.object(
            forKey: "playbackPracticeSpeedUpV1") != nil {
            engine.practiceSpeedUp = defaults.bool(
                forKey: "playbackPracticeSpeedUpV1")
        }
        if let saved = defaults.object(
            forKey: "playbackMasterVolumeV1") as? Double,
           saved.isFinite {
            engine.setMasterVolume(
                Float(min(1, max(0, saved))))
        }
        if defaults.object(
            forKey: "playbackTransposeV1") != nil {
            engine.setTranspose(min(12, max(-12,
                defaults.integer(
                    forKey: "playbackTransposeV1"))))
        }
        if let saved = defaults.object(
            forKey: "playbackRateV1") as? Double,
           saved.isFinite {
            engine.setRate(Float(min(1.5, max(0.5, saved))))
        }
        if let raw = defaults.string(
            forKey: "playbackSoundModeV1"),
           let mode = CoreSoundMode(rawValue: raw) {
            // 保存的音色库已删/未下载时不恢复真实乐器，
            // 防选中却播不了的悬空状态
            let catalog = CoreSoundFontCatalog.shared
            let usable = catalog.item(
                forCoreID: engine.soundFontID)
                .map { catalog.url(for: $0) != nil } ?? false
            engine.setSoundMode(
                mode == .soundFont && !usable
                    ? .noteBlock : mode)
        }
        // dropFirst 跳过订阅即发的当前值：恢复阶段的
        // 降级值（如音色库未下载时音色模式临时落
        // 音符盒）不得回写覆盖用户保存的偏好，下载
        // 完成/下次启动仍按原偏好生效。
        engine.$loopMode
            .dropFirst()
            .sink { defaults.set($0.rawValue,
                                 forKey: "playbackLoopModeV1") }
            .store(in: &cancellables)
        engine.$practiceSpeedUp
            .dropFirst()
            .sink {
                defaults.set(
                    $0, forKey: "playbackPracticeSpeedUpV1")
            }
            .store(in: &cancellables)
        engine.$masterVolume
            .dropFirst()
            .sink {
                defaults.set(
                    Double($0),
                    forKey: "playbackMasterVolumeV1")
            }
            .store(in: &cancellables)
        engine.$transpose
            .dropFirst()
            .sink {
                defaults.set(
                    $0, forKey: "playbackTransposeV1")
            }
            .store(in: &cancellables)
        engine.$rate
            .dropFirst()
            .sink {
                defaults.set(
                    Double($0), forKey: "playbackRateV1")
            }
            .store(in: &cancellables)
        engine.$soundMode
            .dropFirst()
            .sink { defaults.set($0.rawValue,
                                 forKey: "playbackSoundModeV1") }
            .store(in: &cancellables)
    }
}

/// 跨面板共享的选中通道（卷帘/乐谱/混音/音轨共用，
/// 替代旧引擎的 selectedChannel）。换曲后若选中通道
/// 不在新曲通道表里，effectiveChannel 回退首通道。
@MainActor
final class CoreChannelSelection: ObservableObject {
    static let shared = CoreChannelSelection()
    @Published var channel: Int = 0
    func effectiveChannel(in parsed: CoreParsedMIDI?) -> Int {
        guard let parsed, !parsed.channels.isEmpty else { return channel }
        return parsed.channels.contains { $0.channel == channel }
            ? channel : parsed.channels[0].channel
    }
}

/// 实际静音集：solo 非空时非 solo 通道全静音。
/// 直接读引擎缓存（muted/solo/parsed 变化时重算，
/// 口径与旧版逐次重建一致）：电平表每帧取用，
/// 旧版每次新建 Set+扫通道，Master 循环内逐通道
/// 重建达 480 次/秒；缓存集 COW 只读零分配。
@MainActor
func coreEffectiveMuted(_ engine: CorePlayer) -> Set<Int> {
    engine.effectiveMuted
}

/// 某通道在某时刻的电平 0...1（活跃音符力度峰值）。
/// 走 Core 线段树索引只访活跃音符：旧版回看
/// maxNoteDuration 窗口，黑 MIDI 有全曲长音时
/// 16 轨电平+Master 每帧各全扫一遍已播部分，
/// 主线程被吃满、播放调度被饿死。
func coreLevel(_ parsed: CoreParsedMIDI, channel: Int,
               at time: Double) -> Double {
    Double(parsed.peakVelocity(channel: channel, at: time)) / 127.0
}

/// GM 乐器中文名（128 program）。
enum CoreGMNames {
    private static let names: [String] = [
        "大钢琴", "亮音钢琴", "电钢琴", "酒吧钢琴", "电钢琴 1", "电钢琴 2", "羽管键琴", "击弦古钢琴",
        "钢片琴", "钟琴", "八音盒", "颤音琴", "马林巴", "木琴", "管钟", "扬琴",
        "击杆风琴", "敲击风琴", "摇滚风琴", "教堂风琴", "簧风琴", "手风琴", "口琴", "探戈手风琴",
        "尼龙弦吉他", "钢弦吉他", "爵士吉他", "清音吉他", "闷音吉他", "过载吉他", "失真吉他", "吉他泛音",
        "原声贝斯", "指弹电贝斯", "拨片电贝斯", "无品贝斯", "击弦贝斯 1", "击弦贝斯 2", "合成贝斯 1", "合成贝斯 2",
        "小提琴", "中提琴", "大提琴", "低音提琴", "弦乐震音", "弦乐拨奏", "竖琴", "定音鼓",
        "弦乐合奏 1", "弦乐合奏 2", "合成弦乐 1", "合成弦乐 2", "人声合唱", "人声啊", "合成人声", "管弦乐重击",
        "小号", "长号", "大号", "弱音小号", "圆号", "铜管组", "合成铜管 1", "合成铜管 2",
        "高音萨克斯", "中音萨克斯", "次中音萨克斯", "上低音萨克斯", "双簧管", "英国管", "巴松管", "单簧管",
        "短笛", "长笛", "竖笛", "排箫", "吹瓶口", "尺八", "口哨", "陶笛",
        "方波主音", "锯齿波主音", "汽笛主音", "合成主音", "恰朗戈主音", "人声主音", "五度主音", "贝斯主音",
        "新世纪铺底", "温暖铺底", "复调铺底", "合唱铺底", "弓弦铺底", "金属铺底", "光环铺底", "扫频铺底",
        "雨声效果", "音轨效果", "水晶效果", "大气效果", "明亮效果", "鬼魅效果", "回声效果", "科幻效果",
        "西塔琴", "班卓琴", "三味线", "十三弦筝", "卡林巴", "风笛", "民间提琴", "唢呐",
        "叮当铃", "阿哥哥铃", "钢鼓", "木鱼", "太鼓", "旋律通通鼓", "合成鼓", "反转镲",
        "吉他品噪声", "呼吸噪声", "海浪声", "鸟鸣", "电话铃", "直升机", "掌声", "枪声",
    ]
    static func name(forProgram program: Int) -> String {
        guard program >= 0, program < names.count else {
            return "乐器 \(program + 1)"
        }
        return names[program]
    }
}

func coreInstrumentName(_ info: CoreChannelInfo) -> String {
    info.isDrums ? "鼓组" : CoreGMNames.name(forProgram: info.program)
}

/// 音符盒映射标签（选轨菜单用）：乐器名 → 音符盒音色。
func coreNBMappingLabel(_ info: CoreChannelInfo) -> String {
    if info.isDrums { return "鼓组 → drum/snare/hat" }
    let instrument = CoreNBInstrument.fromProgram(info.program)
    return "\(coreInstrumentName(info)) → \(instrument)"
}

/// 全局音色显示名（新引擎整曲一套，无每轨音色）。
@MainActor
func coreGlobalTimbreLabel(_ engine: CorePlayer) -> String {
    engine.soundMode == .noteBlock
        ? "音符盒"
        : CoreSoundFontCatalog.shared.label(forCoreID: engine.soundFontID)
}


/// 播放准备态转圈（解析/SF2 加载中）：曲库大卡、
/// 列表、专辑、歌单详情共用同一指示，不各页自绘
/// 一套。尺寸由调用方 frame 约束，颜色随表面传。
struct PreparingPlaybackIndicator: View {
    var color: Color
    var body: some View {
        AdaptiveProgressView()
            .controlSize(.small)
            .tint(color)
            .accessibilityLabel("准备中")
    }
}

func dbText(_ volume: Float) -> String {
    guard volume.isFinite, volume > 0.001 else {
        return "-∞ dB"
    }
    return String(format: "%.1f dB", 20 * log10(Double(volume)))
}

struct MSButton: View {
    @ObservedObject private var themeStore = UI2ThemeStore.shared
    let label: String
    let active: Bool
    let activeColor: Color
    let pal: Palette
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(label)
                .scaledFont(size: 10, weight: .bold,
                            relativeTo: .caption)
                // S 选中浅灰底配主文字（同安卓），绿字对比度不足
                .foregroundStyle(active
                    ? (label == "M" ? Color.white : pal.text)
                    : pal.secondary)
                .frame(width: 26, height: 20)
                // 拆套娃：未选纯文字无底，选中才填色
                .background {
                    if active {
                        Capsule().fill(
                            label == "M"
                            ? (themeStore.isMono
                               ? DesignTokens.themed(
                                   activeColor)
                               : activeColor)
                            : pal.greenSoft)
                    }
                }
                .contentShape(Rectangle())
                // 视觉 26×20，命中扩到 34×44（混音条宽
                // 82 内双键并排，横向只能扩 4 不重叠）
                .expandedTouchTarget(horizontal: 4, vertical: 12)
        }
        .buttonStyle(PressScaleButtonStyle())
        .accessibilityLabel(label == "M" ? "静音" : "独奏")
        .accessibilityValue(active ? "已开启" : "已关闭")
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

/// 分段电平表（纯绘制，level 0...1）；调用方负责局部刷新
struct SegmentMeter: View {
    @ObservedObject private var themeStore = UI2ThemeStore.shared
    let level: Double
    let pal: Palette
    var vertical = false
    var segments = 14

    var body: some View {
        Canvas { context, size in
            let lit = Int((min(1, max(0, level)) * Double(segments)).rounded())
            for i in 0..<segments {
                let raw: Color = i >= segments - 2 ? pal.meterRed
                    : i >= segments - 4 ? pal.meterYellow : pal.meterGreen
                let color = themeStore.isMono
                    ? DesignTokens.themed(raw) : raw
                let rect: CGRect
                if vertical {
                    let h = size.height / CGFloat(segments)
                    rect = CGRect(x: 0, y: size.height - CGFloat(i + 1) * h + 1,
                                  width: size.width, height: max(1, h - 2))
                } else {
                    let w = size.width / CGFloat(segments)
                    rect = CGRect(x: CGFloat(i) * w + 0.5, y: 0,
                                  width: max(1, w - 1), height: size.height)
                }
                context.fill(Path(roundedRect: rect, cornerRadius: 1),
                             with: .color(i < lit ? color
                                          : pal.meterBG.opacity(0.9)))
            }
        }
    }
}

/// 单轨横向电平：独立观察 engine，只重绘这一小条（估算：活跃音符力度峰值）
struct TrackLevelMeterH: View {
    let channel: Int
    @EnvironmentObject private var engine: CorePlayer
    @EnvironmentObject private var clock: PlaybackClock
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let pal = Palette(isDark: scheme == .dark)
        let level = engine.isPlaying
            && !coreEffectiveMuted(engine).contains(channel)
            ? (engine.parsed.map { coreLevel($0, channel: channel, at: clock.position) } ?? 0)
                * Double(engine.channelVolume(channel))
            : 0
        // 暂停时电平恒 0：不挂 TimelineView 静态一帧，
        // 旧版暂停也 30fps 重绘零电平（17 表=510 次/秒）。
        // 播放时封顶 15fps：位置时钟只 15Hz 发布，
        // 电平值两次发布间不变，30fps 一半同值重绘。
        if engine.isPlaying {
            TimelineView(.animation(minimumInterval: 1.0 / 15.0)) { _ in
                SegmentMeter(level: level, pal: pal)
            }
        } else {
            SegmentMeter(level: 0, pal: pal)
        }
    }
}

/// 单轨/Master 纵向电平（混音台）
struct TrackLevelMeterV: View {
    let channel: Int? // nil = Master（各轨峰值）
    @EnvironmentObject private var engine: CorePlayer
    @EnvironmentObject private var clock: PlaybackClock
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let pal = Palette(isDark: scheme == .dark)
        // 同横向电平：暂停静态零电平不跑 Timeline；
        // 播放封顶 15fps 对齐时钟发布，不丢变化。
        if engine.isPlaying {
            TimelineView(.animation(minimumInterval: 1.0 / 15.0)) { _ in
                SegmentMeter(level: level, pal: pal, vertical: true, segments: 18)
            }
        } else {
            SegmentMeter(level: 0, pal: pal, vertical: true, segments: 18)
        }
    }
    private var level: Double {
        guard engine.isPlaying, let parsed = engine.parsed else { return 0 }
        if let channel {
            guard !coreEffectiveMuted(engine).contains(channel) else { return 0 }
            return coreLevel(parsed, channel: channel, at: clock.position)
                * Double(engine.channelVolume(channel))
        }
        var peak = 0.0
        let muted = coreEffectiveMuted(engine)
        for info in parsed.channels
        where !muted.contains(info.channel) {
            peak = max(peak, coreLevel(parsed, channel: info.channel,
                                          at: clock.position)
                       * Double(engine.channelVolume(info.channel)))
        }
        return peak * Double(engine.masterVolume)
    }
}


// MARK: - 紧凑开关/滑杆（iOS 26 系统 mini 仍巨大把手，工具栏自绘）

/// 紧凑开关：44×26 轨、20 钮，标签在左。
struct CompactSwitch: View {
    let label: String
    @Binding var isOn: Bool
    let tint: Color
    @Environment(\.accessibilityReduceMotion)
    private var reduceMotion
    var body: some View {
        Button {
            // 同全 App 闸门：减弱动态/优雅动画关 = 瞬时
            withAnimation(UI2Motion.resolve(
                reduceMotion: reduceMotion,
                .snappy(duration: 0.2))) { isOn.toggle() }
        } label: {
            HStack(spacing: 5) {
                // 标签单行不换行（跟随曾被挤竖排）
                Text(label)
                    .scaledFont(size: 11,
                                relativeTo: .caption)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                ZStack(alignment: isOn ? .trailing : .leading) {
                    Capsule().fill(isOn ? tint
                                   : DesignTokens.controlOffTrack
                                       .opacity(0.55))
                        .frame(width: 44, height: 26)
                    Circle().fill(Color.white)
                        .overlay(Circle().stroke(
                            DesignTokens.knobStroke
                                .opacity(0.18),
                            lineWidth: 0.5))
                        .frame(width: 20, height: 20)
                        .padding(.horizontal, 3)
                        .shadow(color: .black.opacity(0.25),
                                radius: 2, y: 1)
                }
            }
            .contentShape(Rectangle())
            // 轨视觉 26 高，命中扩到 44
            .expandedTouchTarget(vertical: 9)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityValue(isOn ? "开" : "关")
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// 紧凑滑杆：4 高轨、16 圆钮，拖动/点按定位。
/// 方向门：位移过 4 且纵向主导整段拒绝（在横滚
/// 头条/纵滚页里起手滑页面蹭到滑杆，旧版按下即
/// 按 x 跳值、音量/缩放被误改）；横向主导才接管，
/// 点按（位移 <4 松手）仍定位。旧门 8pt 起拖
/// 一段死区不跟手（拖动不灵敏反馈），4pt 仍
/// 足以判方向、拒绝反而更早。终值随 editing
/// 回调给出，提交方不用闭包捕获的旧值。
struct CompactSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let tint: Color
    var onEditingChanged: ((Bool, Double) -> Void)? = nil
    @ObservedObject private var themeStore =
        UI2ThemeStore.shared
    @State private var engaged = false
    @State private var rejected = false
    private var percentText: String {
        let span = max(0.0001, range.upperBound - range.lowerBound)
        // value 非有限时 Int() 直接 trap，先钳再转
        let raw = value.isFinite
            ? (value - range.lowerBound) / span : 0
        let pct = Int((min(1, max(0, raw)) * 100).rounded())
        return "\(pct)%"
    }
    var body: some View {
        if themeStore.isExpressive {
            ExpressiveSlider(
                value: $value, in: range,
                onEditingChanged: { editing in
                    onEditingChanged?(editing, value)
                })
                .frame(height: 48)
                .padding(.vertical, -12)
                .accessibilityValue(percentText)
        } else {
        GeometryReader { geo in
            let width = max(1, geo.size.width - 16)
            // 非有限 value 钳到起点，防 NaN 宽度塌布局
            let safeValue = value.isFinite
                ? min(range.upperBound,
                      max(range.lowerBound, value))
                : range.lowerBound
            let fraction = CGFloat(
                (safeValue - range.lowerBound)
                / max(0.0001, range.upperBound - range.lowerBound))
            ZStack(alignment: .leading) {
                Capsule().fill(DesignTokens.controlOffTrack
                    .opacity(0.55))
                    .frame(height: 4)
                Capsule().fill(tint)
                    .frame(width: 8 + width * fraction, height: 4)
                Circle().fill(Color.white)
                    .overlay(Circle().stroke(
                        DesignTokens.knobStroke.opacity(0.18),
                        lineWidth: 0.5))
                    .frame(width: 16, height: 16)
                    .shadow(color: .black.opacity(0.3),
                            radius: 2, y: 1)
                    .offset(x: width * fraction)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { gesture in
                    if rejected { return }
                    if !engaged {
                        let t = gesture.translation
                        guard hypot(t.width, t.height) > 4
                        else { return }
                        guard abs(t.width) >= abs(t.height)
                        else { rejected = true; return }
                        engaged = true
                    }
                    onEditingChanged?(true, value)
                    value = sliderValue(atX: gesture.location.x,
                                        width: width)
                }
                .onEnded { gesture in
                    let wasEngaged = engaged
                    let wasRejected = rejected
                    engaged = false
                    rejected = false
                    if wasRejected { return }
                    if !wasEngaged {
                        // 点按定位：先写值再报终值提交
                        value = sliderValue(
                            atX: gesture.location.x,
                            width: width)
                    }
                    onEditingChanged?(false, value)
                })
        }
        // 手势被系统取消不走 onEnded：消失时复位
        // engaged/rejected 并提交预览，防下次复用
        // 同一滑杆整段无响应/预览值悬空
        .onDisappear {
            if engaged { onEditingChanged?(false, value) }
            engaged = false
            rejected = false
        }
        // 手势面 44 高（轨/钮视觉不变、居中），
        // 负 padding 还原 24 布局高不撑工具栏
        .frame(height: 44)
        .padding(.vertical, -10)
        .accessibilityElement()
        .accessibilityValue(percentText)
        .accessibilityAdjustableAction { direction in
            let step = (range.upperBound - range.lowerBound) / 20
            switch direction {
            case .increment:
                value = min(range.upperBound, value + step)
            case .decrement:
                value = max(range.lowerBound, value - step)
            @unknown default: break
            }
            onEditingChanged?(false, value)
        }
        }
    }

    private func sliderValue(atX x: CGFloat,
                             width: CGFloat) -> Double {
        let f = min(1, max(0, (x - 8) / width))
        return range.lowerBound
            + Double(f) * (range.upperBound
                           - range.lowerBound)
    }
}

/// 拆分三档智能卡 + 自定义文本框（27.8.42，
/// 工坊单首/批量/曲库管理三处共用单源）：
/// 更少文件/均衡/更轻每tick 约束法见
/// WCMcFolder.splitTiers；每卡显每桶/约文件/
/// 每刻。滑杆+16档chips退场。自定义草稿
/// 提交才生效（10...9000 钳制），草稿编辑
/// 中不改 cap。mode 持久化在 session。
struct SplitModePicker: View {
    @ObservedObject var session: WCWorkshopSession
    var noteCount: Int
    var durationTicks: Int
    var tickCounts: [Int] = []
    var foreground: Color = DesignTokens.ink
    var secondary: Color = DesignTokens.inkSecondary
    var unselectedTint: Color = DesignTokens.card
    @State private var draft = ""
    @State private var draftError: String?
    @FocusState private var draftFocused: Bool

    private var tiers: (fewer: WCMcFolder.SplitTier,
                        balanced: WCMcFolder.SplitTier,
                        lighter: WCMcFolder.SplitTier) {
        WCMcFolder.splitTiers(
            noteCount: noteCount,
            durationTicks: durationTicks,
            tickCounts: tickCounts)
    }
    private var statsKey: String {
        "\(noteCount)|\(durationTicks)|"
            + "\(tickCounts.count)|"
            + "\(tickCounts.reduce(0, +))"
    }

    var body: some View {
        let tiers = tiers
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                tierCard(.fewer, tier: tiers.fewer,
                         note: nil)
                tierCard(.balanced, tier: tiers.balanced,
                         note: nil)
                tierCard(.lighter, tier: tiers.lighter,
                         note: tiers.lighter.cap
                             == tiers.balanced.cap
                             ? "已是最轻" : nil)
            }
            HStack(spacing: 8) {
                Text("自定义每桶")
                    .scaledFont(size: 12, weight: .semibold,
                                relativeTo: .footnote)
                    .foregroundStyle(foreground)
                TextField("10–9000", text: $draft)
                    .keyboardType(.numberPad)
                    .scaledFont(size: 14, relativeTo: .body)
                    .foregroundStyle(foreground)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 44)
                    .background(unselectedTint,
                                in: Capsule())
                    .overlay(Capsule().stroke(
                        session.splitMode == .custom
                            ? DesignTokens.methodSelectionRing
                            : DesignTokens.glassStroke,
                        lineWidth: session.splitMode
                            == .custom ? 2 : 0.5))
                    .focused($draftFocused)
                    .submitLabel(.done)
                    .onSubmit { submitDraft() }
                    .accessibilityLabel("自定义每桶行数，10到9000")
                Text("行")
                    .scaledFont(size: 12,
                                relativeTo: .footnote)
                    .foregroundStyle(secondary)
                Button("应用") { submitDraft() }
                    .scaledFont(size: 13, weight: .bold,
                                relativeTo: .footnote)
                    .foregroundStyle(
                        DesignTokens.primaryInk)
                    .padding(.horizontal, 16)
                    .frame(minHeight: 44)
                    .liquidGlassButton(
                        in: Capsule(),
                        tint: DesignTokens.primaryFill)
                    .contentShape(Capsule())
                    .buttonStyle(PressScaleButtonStyle())
            }
            Text(draftError
                 ?? (session.splitMode == .custom
                     ? "自定义每桶 \(session.bucketLineCap) 行"
                     : "当前\(session.splitMode.label)"
                         + " · 每桶 \(session.bucketLineCap) 行"))
                .scaledFont(size: 12, relativeTo: .footnote)
                .foregroundStyle(draftError == nil
                                 ? secondary
                                 : DesignTokens.danger)
        }
        .onAppear {
            draft = "\(session.bucketLineCap)"
            session.applySplitStats(
                noteCount: noteCount,
                durationTicks: durationTicks,
                tickCounts: tickCounts)
        }
        .onChange(of: statsKey) { _, _ in
            session.applySplitStats(
                noteCount: noteCount,
                durationTicks: durationTicks,
                tickCounts: tickCounts)
        }
        .onChange(of: session.bucketLineCap) { _, cap in
            if !draftFocused {
                draft = "\(cap)"
            }
        }
    }

    private func tierCard(
        _ mode: WCWorkshopSession.SplitMode,
        tier: WCMcFolder.SplitTier,
        note: String?
    ) -> some View {
        let selected = session.splitMode == mode
        return Button {
            draftError = nil
            session.setSplitMode(mode, cap: tier.cap)
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(mode.label)
                    .scaledFont(size: 13, weight: .bold,
                                relativeTo: .subheadline)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Text("每桶 \(tier.cap) 行")
                    .scaledFont(size: 11,
                                relativeTo: .caption)
                    .lineLimit(1)
                Text("约 \(tier.split.fileCount) 文件"
                     + " · 每刻 \(tier.evalPerTick) 行")
                    .scaledFont(size: 11,
                                relativeTo: .caption)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                if let note {
                    Text(note)
                        .scaledFont(size: 11,
                                    weight: .semibold,
                                    relativeTo: .caption)
                }
            }
            .foregroundStyle(selected
                             ? DesignTokens.primaryInk
                             : foreground)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity,
                   minHeight: 64, alignment: .leading)
            .liquidGlassButton(
                in: RoundedRectangle(
                    cornerRadius:
                        DesignTokens.smallCardRadius,
                    style: .continuous),
                tint: selected
                    ? DesignTokens.primaryFill
                    : unselectedTint)
            .contentShape(RoundedRectangle(
                cornerRadius: DesignTokens.smallCardRadius,
                style: .continuous))
        }
        .buttonStyle(PressScaleButtonStyle())
        .accessibilityLabel(
            "\(mode.label)，每桶\(tier.cap)行，"
            + "约\(tier.split.fileCount)个文件，"
            + "每刻\(tier.evalPerTick)行"
            + (note.map { "，\($0)" } ?? ""))
        .accessibilityAddTraits(selected
                                ? .isSelected : [])
    }

    private func submitDraft() {
        let trimmed = draft.trimmingCharacters(
            in: .whitespacesAndNewlines)
        guard let value = Int(trimmed) else {
            draftError = "每桶行数填 10–9000 的整数"
            return
        }
        draftError = nil
        draftFocused = false
        session.setBucketLineCapManual(value)
        draft = "\(session.bucketLineCap)"
    }
}
