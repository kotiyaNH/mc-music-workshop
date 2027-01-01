import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - UI2 工坊（新引擎接线）
// Wallet 层叠彩色步骤卡 + 双段玻璃胶囊（流水线/导出记录）。
// 双态：画布/顶栏/记录/状态走 DesignTokens 动态色
// （浅色真浅底黑字）；步骤卡两态恒深色渐变，卡上白字
// 保留，渐变经 themed() 使黑白单色模式转灰阶；
// tint 统一 DesignTokens.accent（用户选莫奈强调色）。
// 状态常驻：WCWorkshopSession.shared 单例 + 展开步/页签/
// 手选曲 @AppStorage，切页回来选曲/语法/布局/展开位置全不丢。
// 曲库/播放走 CoreLibrary/CorePlayer/CoreTrack，解析走
// CoreParsedMIDI 转 WCSong，估算/预览/导出/注入/记录
// 全走 WCWorkshopSession，预览/模拟器吃 WCPreview。

/// 工坊导出步输入框焦点身份（标题/结构名/
/// MC 存档输出名称共用）：焦点状态由工坊页
/// 持有并下传，旋转换布局树后可恢复焦点
/// （见 UI2WorkshopView.focusedField）。
enum UI2WorkshopField: Hashable {
    // heroTitle 是 06 步曲名框焦点（曲名只此一处）
    case title, heroTitle, structureName, outputName, commandName
}

/// CoreParsedMIDI -> WCSong：gameTick = 5 + round(秒*20)，
/// 音色按音符时刻该通道 program 分组（鼓通道固定鼓组），
/// 与 WCNote 约定一致。program 中途切换按 events 时间线
/// 二分取音符 startTick 时刻的值，不用首个 program 糊弄。
private enum WCWorkshopSongFactory {
    static func make(track: CoreTrack, title: String,
                     parsed: CoreParsedMIDI) -> WCSong {
        var timelines: [Int: [(tick: Int64, program: Int)]] = [:]
        for event in parsed.events where event.kind == 0xC0 {
            timelines[event.channel, default: []]
                .append((event.tick, Int(event.data1)))
        }
        func program(channel: Int, atTick tick: Int64) -> Int {
            guard let line = timelines[channel], !line.isEmpty
            else {
                return parsed.channels
                    .first { $0.channel == channel }?.program ?? 0
            }
            var lo = 0
            var hi = line.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if line[mid].tick <= tick {
                    lo = mid + 1
                } else {
                    hi = mid
                }
            }
            return lo > 0 ? line[lo - 1].program : 0
        }
        let notes = parsed.notes.map { note in
            WCNote(
                // 钳制防畸形长曲 start*20 超 Int 范围陷阱崩溃
                gameTick: 5 + Int((min(max(note.start, 0), 5_000_000)
                    * 20).rounded()),
                channel: note.channel,
                midi: note.pitch,
                velocity: note.velocity,
                sound: note.channel == 9
                    ? .drums
                    : WCSound.forProgram(
                        program(channel: note.channel,
                                atTick: note.startTick)))
        }
        var byChannel: [Int: [WCNote]] = [:]
        for note in notes {
            byChannel[note.channel, default: []].append(note)
        }
        let channels = parsed.channels.map { info in
            let list = byChannel[info.channel] ?? []
            return WCChannel(
                channel: info.channel,
                program: info.program,
                noteCount: list.count,
                minMidi: list.map(\.midi).min() ?? 0,
                maxMidi: list.map(\.midi).max() ?? 0,
                defaultSound: info.channel == 9
                    ? .drums : WCSound.forProgram(info.program))
        }
        return WCSong(id: track.id, title: title,
                      fileName: track.id, notes: notes,
                      channels: channels,
                      durationSec: parsed.duration,
                      bendEventCount: parsed.events.reduce(into: 0) { count, event in
                          if event.kind == 0xE0,
                             (Int(event.data2) << 7
                              | Int(event.data1)) != 8192 {
                              count += 1
                          }
                      })
    }
}

/// 带完成回调的分享面板：真正存/发出去才落导出记录
/// （session.markShared），取消不记。
private struct WCShareSheet: UIViewControllerRepresentable {
    let url: URL
    let onFinished: (Bool) -> Void
    @Environment(\.colorScheme) private var scheme
    func makeUIViewController(
        context: Context
    ) -> UIActivityViewController {
        let vc = UIActivityViewController(
            activityItems: [url], applicationActivities: nil)
        vc.overrideUserInterfaceStyle =
            scheme == .dark ? .dark : .light
        vc.completionWithItemsHandler = { _, completed, _, _ in
            DispatchQueue.main.async { onFinished(completed) }
        }
        return vc
    }
    func updateUIViewController(
        _ controller: UIActivityViewController, context: Context
    ) {
        controller.overrideUserInterfaceStyle =
            scheme == .dark ? .dark : .light
    }
}

/// 待分享回执：url 已对齐 receipt.fileName（注入实际
/// 语法与预测不一致时改名），记录绑定回执本身。
private struct WCShareItem: Identifiable {
    let id = UUID()
    let url: URL
    let receipt: WCReceipt
}

/// 实时预览音域 memo：previewNoteSummary 曾在
/// body 渲染热路径全曲 filter+map 求 min/max
/// （数万音符每帧扫）。按曲 id+音数+移调缓存
/// 钳制后音域，命中只做字符串拼装；非 @Published
/// 字段，body 内写入不触发重渲染（主线程独占）。
private final class PreviewRangeCache: ObservableObject {
    private var key = ""
    private var range = (lo: 0, hi: 0)
    func range(songID: String, noteCount: Int,
               transpose: Int,
               compute: () -> (lo: Int, hi: Int))
        -> (lo: Int, hi: Int) {
        let next = "\(songID)|\(noteCount)|\(transpose)"
        if next != key {
            key = next
            range = compute()
        }
        return range
    }
}

/// 导出完成卡（两来源共用一张）：来源/曲名/
/// 时长/播放与停止指令/文件名/增长大小/分享，
/// 全部是生成时快照；字段后改只标过期。
struct WCExportDoneCard: Equatable {
    /// 标题分清方式，不混称：注入副本=
    /// 「注入完成，已导出存档副本」；行为包=
    /// 「导出完成（未注入存档）」
    var headline: String
    var sourceLabel: String
    /// ① 什么方式：注入存档副本 / 导出行为包等
    var methodLabel: String
    /// ② 进游戏具体表现：怎么导入、怎么播、
    /// 活动栏显示什么
    var inGameText: String
    /// ③ 歌曲名（活动栏显示）+ 自定义指令名
    var title: String
    var customCommandName: String?
    var durationTicks: Int?
    var functionName: String?
    /// 导出了什么文件：名 / 类型 / 大小
    var fileName: String
    var fileTypeLabel: String
    /// 注入了什么：到哪个存档副本（行为包为 nil，
    /// 明示未注入存档）
    var targetSaveName: String?
    /// 注入副本相对原存档的增长字节；行为包为 nil
    var growthBytes: Int?
    var byteCount: Int?
    var noteCount: Int?
    /// 导出形式（实际形式）/ 导出位置（塔坐标+
    /// 占地，无塔如实）/ 加解密实况
    var formLabel: String = ""
    var locationText: String = ""
    var cryptoText: String = ""
}

/// 注入确认短弹窗载荷：选档 probe 后先确认再注入，
/// 警告置顶（见 confirmationDialog）。
struct UI2PendingInject: Identifiable {
    let id = UUID()
    var title: String
    var saveName: String
    var lines: [String]
    var hasOldPack: Bool
    var action: () -> Void
    var message: String {
        var parts: [String] = []
        if hasOldPack {
            parts.append("重复注入：存档里已有工坊旧包，"
                + "注入将替换旧包。")
        }
        parts.append("存档「\(saveName)」")
        parts.append(contentsOf: lines)
        parts.append("生成存档副本，原存档不动。")
        return parts.joined(separator: "\n")
    }
}

/// 工坊页状态上提（单例 holder）：最小化/形态切换
/// 销毁视图不丢已选方式、批量草稿、回执卡与
/// 待确认注入。
final class UI2WorkshopUIState: ObservableObject {
    static let shared = UI2WorkshopUIState()
    @Published var methodChosenOnce = false
    @Published var batchTitleEdits: [String: String] = [:]
    @Published var batchCommandEdits: [String: String] = [:]
    @Published var receiptCard: WCExportDoneCard?
    @Published var pendingCardTitle = ""
    @Published var pendingCardDurationTicks: Int?
    @Published var pendingCardOriginalBytes: Int?
    @Published var pendingCardTargetSaveName: String?
    @Published var pendingCardIncomingEncryption:
        WCSaveEncryption?
    @Published var pendingInject: UI2PendingInject?
    private init() {}
}

enum UI2WorkshopStep: String, CaseIterable, Identifiable {
    case song, syntax, voices, layout, simulator, functionInject, export
    var id: String { rawValue }
    var number: String {
        switch self {
        case .song: return "01"
        case .syntax: return "02"
        case .voices: return "03"
        case .layout: return "04"
        case .simulator: return "05"
        case .functionInject: return "06"
        case .export: return "07"
        }
    }
    var title: String {
        switch self {
        case .song: return "选曲"
        case .syntax: return "命令语法"
        case .voices: return "声部"
        case .layout: return "布局占地"
        case .simulator: return "模拟器预览"
        case .functionInject: return "函数注入"
        case .export: return "导出"
        }
    }
    var icon: String {
        switch self {
        case .song: return "music.note.list"
        case .syntax: return "textformat"
        case .voices: return "slider.horizontal.3"
        case .layout: return "square.grid.3x3"
        case .simulator: return "cube.transparent"
        case .functionInject: return "function"
        case .export: return "square.and.arrow.up"
        }
    }
    /// Wallet 卡：每步一色（低饱和唱片色，非随机）；
    /// 黑白灰同明度转中灰阶（零暖卡），非 mono 原样
    var colors: [Color] {
        switch self {
        case .song:
            return [DesignTokens.neutralized(
                        hex: 0x4A3226, monoHex: 0x4A4A4A),
                    DesignTokens.neutralized(
                        hex: 0x241812, monoHex: 0x242424)]
        case .syntax:
            return [DesignTokens.neutralized(
                        hex: 0x54402A, monoHex: 0x545454),
                    DesignTokens.neutralized(
                        hex: 0x2A1E12, monoHex: 0x2A2A2A)]
        case .voices:
            return [DesignTokens.neutralized(
                        hex: 0x3E3428, monoHex: 0x3E3E3E),
                    DesignTokens.neutralized(
                        hex: 0x201913, monoHex: 0x202020)]
        case .layout:
            return [DesignTokens.neutralized(
                        hex: 0x46362B, monoHex: 0x464646),
                    DesignTokens.neutralized(
                        hex: 0x221A14, monoHex: 0x222222)]
        case .simulator:
            return [DesignTokens.neutralized(
                        hex: 0x503A2C, monoHex: 0x505050),
                    DesignTokens.neutralized(
                        hex: 0x281C14, monoHex: 0x282828)]
        case .functionInject:
            return [DesignTokens.neutralized(
                        hex: 0x5A3A28, monoHex: 0x5A5A5A),
                    DesignTokens.neutralized(
                        hex: 0x2C1D13, monoHex: 0x2C2C2C)]
        case .export:
            return [DesignTokens.neutralized(
                        hex: 0x46362B, monoHex: 0x464646),
                    DesignTokens.neutralized(
                        hex: 0x221A14, monoHex: 0x222222)]
        }
    }
    var help: String {
        switch self {
        case .song:
            return "选一首曲目导出。手选优先；不手选时跟随正在"
                + "播放的曲目，无播放曲时用曲库第一首。"
        case .syntax:
            return "明确选网易/国际就所有格式都按所选语法生成，"
                + "不强制固定；跟随格式为自动档。不匹配只警告，"
                + "再点一次导出按你的选择继续。"
        case .voices:
            return "逐个通道调静音、音量和音符盒音色；多音色"
                + "叠加会给每个非鼓音符再叠一层；混音台设置"
                + "默认不带入，手动打开才带入。"
        case .layout:
            return "紧凑满铺占地小、塔更矮；螺旋更好看。边长会"
                + "按曲长自动放大，塔高不超上限；手动边长太小"
                + "时导出也会自动放大。命令方块最多 15 万个。"
        case .simulator:
            return "预览的塔和导出结果一模一样，只显示表面方块；"
                + "模拟器会一步步点亮发声，3D 里可以走进去，"
                + "点方块看它的命令。"
        case .functionInject, .export:
            return ""
        }
    }
}


/// 开局方式：流水线开局先弹卡选方式，选后只显
/// 该方式的卡片组（堆叠形式保留），状态隔离、
/// 切换不串。每种方式对应各自卡片组，无关步
/// 与无关按钮一律不出现。
enum UI2PipelineMethod: String, CaseIterable, Identifiable {
    case functionSingle, functionMulti, functionPack
    case towerInject, world, structure, archiveMusic
    var id: String { rawValue }
    var title: String {
        switch self {
        case .functionSingle: return "单首函数注入"
        case .functionMulti: return "多首批量函数注入"
        case .functionPack: return "函数行为包"
        case .towerInject: return "塔注入存档"
        case .world: return "世界包导出"
        case .structure: return "结构导出"
        case .archiveMusic: return "存档已有音乐"
        }
    }
    var detail: String {
        switch self {
        case .functionSingle:
            return "勾 1 首或选一首，注入存档副本，/function 播放"
        case .functionMulti:
            return "01 勾多首，一次批量注入同一存档副本"
        case .functionPack:
            return "只导出 .mcpack 文件，不注入存档"
        case .towerInject:
            return "命令方块塔注入已有存档副本，勾多首批量注入"
        case .world:
            return "新建世界，塔已预生成；网易 zip 与国际 .mcworld 都可选，不按语法过滤"
        case .structure:
            return ".mcstructure，勾多首自动批量打包"
        case .archiveMusic:
            return "识别存档里已有的歌，转换注入副本"
        }
    }
    var icon: String {
        switch self {
        case .functionSingle: return "function"
        case .functionMulti: return "archivebox.fill"
        case .functionPack: return "shippingbox"
        case .towerInject: return "cube.transparent"
        case .world: return "map"
        case .structure: return "cube.box"
        case .archiveMusic: return "music.note.list"
        }
    }
    /// 方式卡彩虹色（双端同色，黑白灰也保留
    /// 彩色）：深色面恒白字，对比均 ≥4.5:1。
    var cardColor: Color {
        switch self {
        case .functionSingle: return Color(hex: 0xB3261E)
        case .functionMulti: return Color(hex: 0x9A4A12)
        case .functionPack: return Color(hex: 0x7A5A00)
        case .towerInject: return Color(hex: 0x1E6B34)
        case .world: return Color(hex: 0x175E8C)
        case .structure: return Color(hex: 0x3D4FA3)
        case .archiveMusic: return Color(hex: 0x6B3FA0)
        }
    }
    /// 该方式的卡片组（严格隔离，无关步不显）。
    var steps: [UI2WorkshopStep] {
        switch self {
        case .functionSingle, .functionPack:
            return [.song, .syntax, .voices,
                    .functionInject]
        case .functionMulti:
            return [.song, .syntax, .functionInject]
        case .towerInject, .world, .structure:
            return [.song, .syntax, .voices,
                    .layout, .simulator, .export]
        case .archiveMusic:
            return [.song, .syntax, .functionInject]
        }
    }
}

/// 导出来源：默认工坊所选歌；存档已有音乐是
/// 可选来源，用户明确点选才识别/导出它，
/// 绝不默认导出存档里别人的歌。
private enum WCExportSource: String {
    case selectedSong
    case saveMusic
}

struct UI2WorkshopView: View {
    @Environment(\.accessibilityReduceMotion)
    private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.ui2PhoneForm) private var phoneForm
    @Environment(\.ui2InTabletWindow)
    private var inTabletWindow
    @ObservedObject private var uiState =
        UI2WorkshopUIState.shared
    /// 平板窗内无 Dock：底部只留 16 呼吸；
    /// 手机 Dock 由根 safeAreaInset 避让，同留 16。
    private var bottomInset: CGFloat {
        inTabletWindow ? 16 : 16
    }
    /// 工坊卡内字色：浅色浅暖卡深字、深色暖黑卡白字。
    /// 旧版卡恒深彩虹+白字，浅色下整页深卡割裂
    /// （kotiya 真机截图），卡面与内层同源切换。
    private var onCard: Color {
        colorScheme == .light ? DesignTokens.ink : .white
    }
    private func onCard(_ alpha: Double) -> Color {
        // AA 地板双模式：浅卡小字 alpha<0.72 对比<4.5:1
        // （0.6 仅 3.9:1）；深卡直压卡面 0.6 虽 6.8:1，
        // 但压 onCardFill 内层底（白透封顶 0.22 合成后
        // 约 #4C4947）时 0.55 仅约 4.0:1、0.45 仅约
        // 3.2:1（statBox 标签/背包格号实测，夜审第3轮）。
        // 双模式统一地板 0.72（内层底上约 5.5:1），
        // 层级靠字号字重，不靠糊字。
        onCard.opacity(max(alpha, 0.72))
    }
    /// 卡内面板/描边填充：深卡白透、浅卡墨透。
    /// AA 上限：深卡白透 alpha 0.64 底变浅灰、白字仅
    /// 2.0:1（命令样例白配白根源），0.51 亦仅 2.7:1；
    /// 封顶 0.22 后白字 6.4:1 起。浅卡墨透同理封顶，
    /// 深字压中灰不糊。描边/分隔同走此口无害。
    private func onCardFill(_ alpha: Double) -> Color {
        let capped = min(alpha, 0.22)
        return colorScheme == .light
            ? DesignTokens.ink.opacity(capped * 0.55)
            : DesignTokens.suiteGlassTint.opacity(capped)
    }
    /// iPhone 横屏 .compact（高约 390pt）：流水线
    /// 改左步骤栏+右内容分栏；竖屏 .regular 恒走
    /// 原 Wallet 层叠，零变化。
    @Environment(\.verticalSizeClass)
    private var verticalSizeClass
    private var isCompactHeight: Bool {
        verticalSizeClass == .compact
    }
    /// 观察主题中枢：单色/强调色切换即时重绘彩卡与 tint
    @ObservedObject private var theme = UI2ThemeStore.shared
    @ObservedObject private var ambient = UI2AmbientStore.shared
    @EnvironmentObject private var library: CoreLibrary
    @EnvironmentObject private var player: CorePlayer
    @ObservedObject private var session = WCWorkshopSession.shared
    /// 存档来源同一 store：统一面板来源行/状态/
    /// 完成卡与存档区同源，不另造一份状态
    @ObservedObject private var mcStore = WCMcFolderStore.shared
    /// 0=流水线 1=导出记录（常驻）
    @AppStorage("ui2WorkshopTab") private var tab = 0
    @AppStorage("ui2WorkshopStep") private var stepRaw =
        UI2WorkshopStep.song.rawValue
    /// 手选曲目 id（空=跟随当前播放，常驻）
    @AppStorage("ui2WorkshopSelectedTrackID")
    private var selectedTrackID = ""
    /// 导出来源选择（常驻）：有选曲自动切
    /// 「工坊所选歌」；用户手动切到存档已有
    /// 音乐后，同曲不抢回，换曲再自动。
    @AppStorage("ui2WorkshopExportSource")
    private var exportSourceRaw =
        WCExportSource.selectedSong.rawValue
    /// 手动选来源时对应的曲目 id（空=无曲时选的）。
    @AppStorage("ui2WorkshopExportSourceManualTrackID")
    private var exportSourceManualTrackID = ""
    @State private var helpStep: UI2WorkshopStep?
    /// 顶栏实测内宽：窄分屏段宽反算防溢出
    @State private var topBarWidth: CGFloat = 0
    /// 开局方式（持久化上次选择作弹窗预选；
    /// 每次进流水线先弹卡确认，选后只显该组）
    @AppStorage("ui2PipelineMethod")
    private var methodRaw =
        UI2PipelineMethod.functionSingle.rawValue
    @State private var showMethodPicker = false
    /// 本次进页已选过方式：onAppear重触发(键盘/
    /// sheet往返)不再弹回方式选择(27.8.42双端同步)
    private var methodChosenOnce: Bool {
        get { uiState.methodChosenOnce }
        nonmutating set {
            uiState.methodChosenOnce = newValue
        }
    }
    /// 勾多首自动切批量前的方式（单首/行为包）：
    /// 勾回 1 首回切它，行为包意图不被改成注入
    @AppStorage("ui2WorkshopPreBatchMethod")
    private var preBatchMethodRaw =
        UI2PipelineMethod.functionSingle.rawValue
    private var method: UI2PipelineMethod {
        UI2PipelineMethod(rawValue: methodRaw)
            ?? .functionSingle
    }
    private var visibleSteps: [UI2WorkshopStep] {
        method.steps
    }
    /// 选方式：状态隔离——清完成卡/复制态/警告
    /// 确认，来源按方式定，展开步落到 01，
    /// 其它方式的控件与回执不串进来。
    private func chooseMethod(_ next: UI2PipelineMethod) {
        methodRaw = next.rawValue
        methodChosenOnce = true
        showMethodPicker = false
        receiptCard = nil
        copiedCommand = nil
        mixerConfirmedKey = nil
        tab = 0
        stepRaw = UI2WorkshopStep.song.rawValue
        if next == .archiveMusic {
            chooseExportSource(.saveMusic)
        } else {
            chooseExportSource(.selectedSong)
        }
        if next == .functionMulti,
           batchSelectedTracks.count < 2 {
            session.setStatus(
                "多首批量：在 01 勾选 2 首以上，"
                    + "06 自动切批量控件。",
                .info)
        }
        if next == .functionSingle
            || next == .functionPack {
            preBatchMethodRaw = next.rawValue
            if batchSelectedTracks.count >= 2 {
                // 显式选单首/行为包不静默吞勾选
                session.setStatus(
                    "已勾选 \(batchSelectedTracks.count) 首，"
                        + "当前「\(next.title)」只处理所选"
                        + " 1 首，其余勾选不会处理；要批量"
                        + "请切「多首批量函数注入」。",
                    .info)
            }
        }
    }
    /// 每首歌折叠管理展开态（默认展开当前歌）
    @State private var songManageExpanded = false
    /// 01 多选勾选（供 06 批量函数注入）：与单选当前歌
    /// 分开，勾选不切歌；持久化逗号分隔 id。
    @AppStorage("ui2WorkshopBatchIDs")
    private var batchIDsRaw = ""
    @State private var batchSearch = ""
    private var batchTitleEdits: [String: String] {
        get { uiState.batchTitleEdits }
        nonmutating set {
            uiState.batchTitleEdits = newValue
        }
    }
    private var batchCommandEdits: [String: String] {
        get { uiState.batchCommandEdits }
        nonmutating set {
            uiState.batchCommandEdits = newValue
        }
    }
    @State private var batchPreparing = false
    /// 上次选的存档已有函数名（probe 扫得）：
    /// 自定义指令与之重名时提示并禁用生成/
    /// 注入，改名到不重名自动恢复。
    @State private var lastSaveExistingFunctions:
        [String] = []
    /// 声部网格内宽（onGeometryChange 实测）
    @State private var voicesInnerWidth: CGFloat = 0
    /// 单首自定义指令重名（存档已有函数）
    private var commandDuplicateError: String? {
        guard let custom =
                session.effectiveCustomCommandName
        else { return nil }
        return WCMcFolder.duplicateCommandError(
            custom,
            existing: lastSaveExistingFunctions)
    }
    /// 批量某首重名：批量内其它首 + 存档已有
    private func batchDuplicateError(
        _ track: CoreTrack
    ) -> String? {
        guard batchIsCustomCommand(track) else {
            return nil
        }
        let others = batchSelectedTracks
            .filter { $0.id != track.id }
            .filter { batchIsCustomCommand($0) }
            .map { batchCommand($0) }
        return WCMcFolder.duplicateCommandError(
            batchCommand(track),
            existing: lastSaveExistingFunctions,
            batchOthers: others)
    }
    @State private var isParsing = false
    @State private var parseError: String?
    @State private var loadGeneration = 0
    /// 模拟器二选一：等距/3D 只挂一个（双 30Hz
    /// Canvas 同挂是工坊页发热大头）
    @AppStorage("ui2SimulatorMode") private var simulatorMode = 0
    @State private var shareItem: WCShareItem?
    /// 已落记录的回执 id：同一回执重复分享不重复记账
    @State private var recordedReceiptIDs: Set<UUID> = []
    /// 混音台警告确认指纹：同 kind+同设置再点才放行。
    @State private var mixerConfirmedKey: String?
    /// 完成卡快照（选曲来源）：生成开始时捕获
    /// 曲名/时长/原存档大小，回执到达时组卡；
    /// 之后改字段只标过期，不改卡上生成实况。
    private var pendingCardTitle: String {
        get { uiState.pendingCardTitle }
        nonmutating set {
            uiState.pendingCardTitle = newValue
        }
    }
    private var pendingCardDurationTicks: Int? {
        get { uiState.pendingCardDurationTicks }
        nonmutating set {
            uiState.pendingCardDurationTicks = newValue
        }
    }
    private var pendingCardOriginalBytes: Int? {
        get { uiState.pendingCardOriginalBytes }
        nonmutating set {
            uiState.pendingCardOriginalBytes = newValue
        }
    }
    private var pendingCardTargetSaveName: String? {
        get { uiState.pendingCardTargetSaveName }
        nonmutating set {
            uiState.pendingCardTargetSaveName = newValue
        }
    }
    private var pendingCardIncomingEncryption:
        WCSaveEncryption? {
        get { uiState.pendingCardIncomingEncryption }
        nonmutating set {
            uiState.pendingCardIncomingEncryption =
                newValue
        }
    }
    private var receiptCard: WCExportDoneCard? {
        get { uiState.receiptCard }
        nonmutating set {
            uiState.receiptCard = newValue
        }
    }
    @State private var copiedCommand: String?
    /// 预览进度拖动中位置（松手才 seek，防 timer 抢滑杆）
    @State private var previewScrub: Double?
    /// 导出步两输入框焦点：竖屏层叠卡与横屏
    /// 分栏是两棵树，旋转换树焦点被系统收掉；
    /// 记最近焦点+丢失时刻，旋转后 0.5s 内
    /// 恢复（主动点完成收键盘后旋转不复活，
    /// 见 body onChange(isCompactHeight)）。
    @FocusState private var focusedField: UI2WorkshopField?
    @State private var lastFocusedField: UI2WorkshopField?
    @State private var focusLostAt: Date?
    /// 实时预览音域缓存（引用型 memo，见
    /// PreviewRangeCache）：body 高频重算不全曲扫。
    @StateObject private var previewRangeCache =
        PreviewRangeCache()

    /// 展开步可为空：全部折叠合法，点已展开卡
    /// 标题/折叠按钮收起，不再强制展开一个。
    private var expanded: UI2WorkshopStep? {
        if stepRaw.isEmpty { return nil }
        // 旧批量步已并入 06，落盘旧值迁移
        if stepRaw == "batch" { return .functionInject }
        guard let step = UI2WorkshopStep(rawValue: stepRaw),
              visibleSteps.contains(step)
        else { return nil }
        return step
    }
    private func toggleStep(_ step: UI2WorkshopStep) {
        withAnimation(UI2Motion.resolve(
            reduceMotion: reduceMotion,
            .spring(response: 0.38,
                    dampingFraction: 0.78))) {
            stepRaw = expanded == step
                ? "" : step.rawValue
        }
    }

    /// 画布上状态色：深色用浅色值、浅色用深色值
    /// （浅粉/浅绿压近白底仅 ~1.5:1，必须换深值），
    /// 再经 themed() 使单色模式转灰阶。卡内状态色
    /// 恒深卡底，直接 themed(hex:) 浅值即可。
    private func canvasStatusColor(dark: UInt32,
                                   light: UInt32) -> Color {
        DesignTokens.themed(
            hex: colorScheme == .dark ? dark : light)
    }
    private var canvasError: Color {
        canvasStatusColor(dark: 0xFF9D94, light: 0xB91C1C)
    }
    private var canvasSuccess: Color {
        canvasStatusColor(dark: 0x7EE2A8, light: 0x166534)
    }
    private var canvasWarning: Color {
        canvasStatusColor(dark: 0xFF9500, light: 0x9A3412)
    }

    private var effectiveTrack: CoreTrack? {
        if !selectedTrackID.isEmpty,
           let track = library.track(id: selectedTrackID) {
            return track
        }
        return player.currentTrack ?? library.tracks.first
    }

    private var sameTrackAsPlaying: Bool {
        guard let track = effectiveTrack else { return false }
        return player.isCurrent(track)
    }

    private var mixerApplies: Bool {
        session.applyMixer && sameTrackAsPlaying && session.song != nil
    }

    private var mixerZeroVolumeCount: Int {
        player.channelVolumes.values.filter { $0 <= 0.01 }.count
    }

    /// 主路恒为选存档注入所选歌：已选曲不用
    /// 再在格式列表里找它。世界 zip 等退为
    /// 「其它导出格式」。
    private var primaryExportKind: WCExportKind {
        .injectFunctionSave
    }

    private var exportSource: WCExportSource {
        WCExportSource(rawValue: exportSourceRaw)
            ?? .selectedSong
    }

    /// 自动选来源按方式定死（夜审P1）：存档已有
    /// 音乐方式恒存档来源，其余恒所选歌——旧版
    /// 只看有无选曲，存档方式下播放曲变化会把
    /// 来源抢回所选歌成无主按钮死局，空库单首
    /// 方式又冒出存档识别区。用户对当前曲手动
    /// 选过来源（07 选择器）则不抢回；换曲后
    /// 手动标记失效，重新自动。无选曲只靠引导
    /// 文案，不切来源。
    private func syncAutoExportSource() {
        if library.isLoading { return }
        let trackID = effectiveTrack?.id ?? ""
        if method != .archiveMusic,
           !trackID.isEmpty,
           exportSourceManualTrackID == trackID {
            return
        }
        if !exportSourceManualTrackID.isEmpty {
            exportSourceManualTrackID = ""
        }
        let target: WCExportSource =
            method == .archiveMusic ? .saveMusic
            : .selectedSong
        if exportSource != target {
            exportSourceRaw = target.rawValue
        }
        if target == .selectedSong {
            fillDefaultExportTitleIfNeeded()
        }
    }

    /// 用户明确点选来源：记下当前曲，同曲内
    /// 自动逻辑不再抢回。
    private func chooseExportSource(
        _ source: WCExportSource
    ) {
        exportSourceRaw = source.rawValue
        exportSourceManualTrackID =
            effectiveTrack?.id ?? ""
        if source == .selectedSong {
            fillDefaultExportTitleIfNeeded()
        }
    }

    /// 曲名默认填对：标题为空时按所选歌原名
    /// 填（select 已填，这里兜手动清空/旧状态；
    /// 用户改过的非空标题不覆盖）。
    private func fillDefaultExportTitleIfNeeded() {
        guard let track = effectiveTrack,
              session.song?.id == track.id,
              session.title.trimmingCharacters(
                in: .whitespacesAndNewlines).isEmpty
        else { return }
        session.title = library.displayTitle(for: track)
    }

    /// 模拟器重置指纹：曲目+影响塔形的设置（不含标题/
    /// 结构名，打字不重置模拟器）。
    private var resetKey: String {
        let muted = session.mutedChannels.sorted()
            .map(String.init).joined(separator: ",")
        let overrides = session.soundOverrides.keys.sorted()
            .map { "\($0)=\(session.soundOverrides[$0]?.rawValue ?? "")" }
            .joined(separator: ",")
        let volumes = session.channelVolumes.keys.sorted()
            .map { "\($0)=\(session.channelVolumes[$0] ?? 1)" }
            .joined(separator: ",")
        return "\(session.song?.id ?? "-")"
            + "|\(session.commandStyle.rawValue)"
            + "|\(session.layout.rawValue)"
            + "|\(session.autoSide ? 0 : session.side)"
            + "|\(muted)|\(session.transpose)|\(overrides)"
            + "|\(volumes)|\(session.layerEnabled)"
            + "|\(session.layerEnabled ? session.layerSound.rawValue : "-")"
    }

    var body: some View {
        // 顶栏玻璃浮层（同歌单页参照）：分段胶囊
        // + 两侧圆钮浮在内容上方，不占死高度；
        // 内容首行留浮层高避让，滚动时从浮层下
        // 滚过，顶部色雾渐变模糊不锐利透字。
        tabContent
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // 顶雾夹在内容与顶栏之间：平台段
            // 盖满状态栏+胶囊区（59+8+56+8
            // =131，196x0.67），羽化段在胶囊
            // 下约65收尾；栏本体在雾上恒锐利，
            // 内容滑到栏下先化雾。根层雾压栏
            // +梯度栏底淡完是 build154 没雾根源。
            .overlay(alignment: .top) {
                if phoneForm {
                    GradientBlurScrim(
                        edge: .top,
                        height: isCompactHeight
                            ? 128 : 196,
                        strength: 1,
                        plateau: isCompactHeight
                            ? 0.52 : 0.67)
                        .ignoresSafeArea(
                            .container, edges: .top)
                        .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .top) { topBar }
            .keyboardDoneBar()
            .animation(UI2Motion.resolve(
                reduceMotion: reduceMotion,
                .easeInOut(duration: 0.32)), value: tab)
    }

    @ViewBuilder private var tabContentStage1: some View {
        GeometryReader { geo in
        Group {
            if tab == 0 {
                // 宽窗（≥760）左 rail+右 detail：
                // 平板多窗/横屏同口径，不再只看
                // verticalSizeClass compact。
                if geo.size.width >= 760
                    || isCompactHeight {
                    widePipeline
                        .transition(.gradientBlurPop)
                } else {
                    pipeline
                        .transition(.gradientBlurPop)
                }
            } else {
                recordsList
                    .transition(.gradientBlurPop)
            }
        }
        .frame(width: geo.size.width,
               height: geo.size.height)
        }
        // 旋转横竖屏分栏切换走同一动画闸门
        .animation(UI2Motion.resolve(
            reduceMotion: reduceMotion,
            .snappy(duration: 0.34)), value: isCompactHeight)
        .onChange(of: focusedField) { _, field in
            if let field {
                lastFocusedField = field
                focusLostAt = nil
            } else {
                focusLostAt = Date()
            }
        }
        .onChange(of: isCompactHeight) { _, _ in
            // 旋转换树丢焦点则恢复：焦点还在或
            // 刚丢（<0.5s，与旋转同一事务）才算
            // 旋转所致；主动收键盘后旋转不复活。
            guard let field = focusedField
                    ?? lastFocusedField else { return }
            if focusedField == nil {
                guard let lost = focusLostAt,
                      Date().timeIntervalSince(lost) < 0.5
                else { return }
            }
            DispatchQueue.main.async {
                focusedField = field
            }
        }
        // 不铺不透明画布：根 Backdrop 环境光/壁纸透出
        .onAppear {
            // 落盘页签/模拟器模式失效值归一，防分段
            // 控件无选中、内容与标题对不上
            if tab != 0, tab != 1 { tab = 0 }
            if simulatorMode != 0, simulatorMode != 1 {
                simulatorMode = 0
            }
            loadEffective()
            syncAutoExportSource()
            // 流水线开局先弹卡选方式（先置位，
            // 防自动识别在选前把多首方式切走）
            if tab == 0, !methodChosenOnce {
                showMethodPicker = true
            }
            syncCheckedSingle()
            // 离开期间混音台改动不触发本页 onChange，
            // 回工坊时按常驻开关重同步，防导出带旧混音；
            // 播放已切走则恢复手动声部，防混音残留进导出。
            if mixerApplies {
                syncMixerToSession()
            } else if session.applyMixer,
                      !sameTrackAsPlaying {
                restorePreMixer()
            }
        }
    }

    // 类型检查拆分：长修饰链分三段 opaque var，
    // macOS 编译器逐段推断，防 1036 行超时。
    private var tabContentStage2: some View {
        tabContentStage1
        .onChange(of: effectiveTrack?.id) { _, _ in
            loadEffective()
            // 换曲重新自动选所选歌来源（同曲手动
            // 切存档来源不抢，见 sync 内守卫）
            syncAutoExportSource()
        }
        .onChange(of: library.isLoading) { _, loading in
            // 曲库加载完才判定有无选曲（空库默认
            // 存档来源+引导选曲，不误抢手动选择）
            if !loading { syncAutoExportSource() }
        }
        .onChange(of: session.song?.id) { _, _ in
            // 解析完成才有 session 曲名可填默认标题
            fillDefaultExportTitleIfNeeded()
        }
        .onReceive(NotificationCenter.default.publisher(
            for: .coreLibraryTrackRenamed)) { note in
            guard let oldID = note.userInfo?["oldID"] as? String,
                  let renamed = note.userInfo?["newTrack"]
                      as? CoreTrack,
                  selectedTrackID == oldID
            else { return }
            selectedTrackID = renamed.id
        }
        .onChange(of: library.tracks.map(\.id)) { _, ids in
            if !selectedTrackID.isEmpty,
               !ids.contains(selectedTrackID) {
                selectedTrackID = ""
                session.setStatus(
                    "手选曲目已被删除，已切回跟随当前播放。",
                    .warning)
            }
        }
        .onChange(of: sameTrackAsPlaying) { _, same in
            if mixerApplies {
                syncMixerToSession()
            } else if session.applyMixer, !same {
                // 播放切走：混音不再属于工坊曲目，恢复
                // 手动声部，绝不带着旧混音静默导出缺声部
                restorePreMixer()
            }
        }
        .onChange(of: player.isPreparing) { _, preparing in
            // 播放器解析完才重置混音台，此时才同步新曲混音
            if !preparing, mixerApplies { syncMixerToSession() }
        }
        .onChange(of: player.mutedChannels) { _, _ in
            if mixerApplies { syncMixerToSession() }
        }
        .onChange(of: player.soloChannels) { _, _ in
            if mixerApplies { syncMixerToSession() }
        }
        .onChange(of: player.channelVolumes) { _, _ in
            if mixerApplies { syncMixerToSession() }
        }
        .onChange(of: player.transpose) { _, _ in
            if mixerApplies { syncMixerToSession() }
        }
    }

    private var tabContentStage3: some View {
        tabContentStage2
        .onChange(of: session.lastReceipt?.id) { _, _ in
            if let receipt = session.lastReceipt {
                receiptCard = makeDoneCard(receipt)
                presentShare(receipt)
            } else {
                receiptCard = nil
            }
        }
        .sheet(item: $shareItem) { item in
            WCShareSheet(url: item.url) { completed in
                if completed {
                    if recordedReceiptIDs
                        .insert(item.receipt.id).inserted {
                        session.markShared(item.receipt)
                    }
                    session.setStatus(
                        "已分享/保存「\(item.receipt.fileName)」"
                            + "，导出记录已落。",
                        .success)
                } else if !recordedReceiptIDs
                    .contains(item.receipt.id) {
                    session.setStatus(
                        "已生成但还没保存/分享：点完成卡"
                            + "「分享这个文件」再保存。",
                        .warning)
                }
            }
            .id(item.id)
        }
        .sheet(isPresented: $showMethodPicker,
               onDismiss: {
                   // 下滑关卡没点选：按当前方式走
                   // chooseMethod 状态隔离（清回执/
                   // 来源同步），不只置位留旧状态串台；
                   // 已点选/重选后下滑守卫拦重复执行
                   guard !methodChosenOnce else { return }
                   chooseMethod(method)
               }) {
            methodPickerCard
                .gradientBlurAppear()
        }
        .onChange(of: batchIDsRaw) { _, _ in
            syncCheckedSingle()
        }
    }

    private var pendingInjectPresented: Binding<Bool> {
        Binding(
            get: { uiState.pendingInject != nil },
            set: { if !$0 { uiState.pendingInject = nil } })
    }

    private var tabContent: some View {
        tabContentStage3
        .sheet(item: $helpStep) { step in
            helpSheet(step)
                .gradientBlurAppear()
        }
        .confirmationDialog(
            Text(uiState.pendingInject?.title ?? ""),
            isPresented: pendingInjectPresented,
            titleVisibility: .visible,
            presenting: uiState.pendingInject
        ) { pending in
            Button("确认注入") {
                uiState.pendingInject = nil
                pending.action()
            }
            Button("取消", role: .cancel) {
                uiState.pendingInject = nil
            }
        } message: { pending in
            Text(pending.message)
        }
    }

    // MARK: 选曲加载（CoreParsedMIDI -> WCSong -> session）

    private func loadEffective(force: Bool = false) {
        guard let track = effectiveTrack else {
            loadGeneration += 1
            isParsing = false
            parseError = nil
            if session.song != nil { session.select(song: nil) }
            return
        }
        if !force, session.song?.id == track.id {
            // 同曲早退也要重读曲库填名（单源）
            session.refreshCommandNameFromStore()
            // 切去别曲解析中又切回当前曲：必须作废在途解析
            // 并复位 isParsing，否则旧解析完成时被代际/曲目
            // 守卫丢弃、无人复位，导出按钮永久禁用。
            loadGeneration += 1
            isParsing = false
            parseError = nil
            return
        }
        loadGeneration += 1
        let generation = loadGeneration
        isParsing = true
        parseError = nil
        let title = library.displayTitle(for: track)
        // 正在播放同一首时复用播放器已解析结果，免重读文件
        let playingParsed = player.isCurrent(track)
            ? player.parsed : nil
        Task.detached(priority: .userInitiated) {
            let result = Result { () -> WCSong in
                let parsed = try playingParsed
                    ?? CoreLibrary.parse(track: track)
                return WCWorkshopSongFactory.make(
                    track: track, title: title, parsed: parsed)
            }
            await MainActor.run {
                guard generation == loadGeneration else { return }
                guard effectiveTrack?.id == track.id else {
                    // 目标曲已变但没人发起新解析：复位并补解析
                    isParsing = false
                    loadEffective()
                    return
                }
                isParsing = false
                switch result {
                case .success(let song):
                    session.select(song: song)
                    if mixerApplies { syncMixerToSession() }
                case .failure(let error):
                    // 解析失败不留旧曲冒充当前曲导出
                    session.select(song: nil)
                    parseError = error.localizedDescription
                    session.setStatus(
                        "解析失败：\(error.localizedDescription)",
                        .error)
                }
            }
        }
    }

    /// 混音台带入：静音（含独奏反选）/音量/移调写进
    /// session，估算/预览/导出同源生效。
    private func syncMixerToSession() {
        // 播放器解析新曲期间混音台还是上一首的（解析完才
        // 重置），此时同步会把旧曲混音记到新曲头上；
        // isPreparing 落下时 onChange 会补同步。
        guard mixerApplies, !player.isPreparing,
              let song = session.song else { return }
        if session.preMixerSnapshot == nil {
            session.preMixerSnapshot = (
                muted: session.mutedChannels,
                volumes: session.channelVolumes,
                transpose: session.transpose)
        }
        var muted = player.mutedChannels
        if !player.soloChannels.isEmpty {
            for channel in song.channels
            where !player.soloChannels.contains(channel.channel) {
                muted.insert(channel.channel)
            }
        }
        session.mutedChannels = muted
        session.channelVolumes = player.channelVolumes
            .mapValues { Double($0) }
        session.transpose = player.transpose
    }

    /// 恢复混音带入前的手动声部（无快照=从未真正带入，
    /// 手动设置原样保留，不清零）。
    private func restorePreMixer() {
        guard let snapshot = session.preMixerSnapshot else {
            return
        }
        session.preMixerSnapshot = nil
        session.mutedChannels = snapshot.muted
        session.channelVolumes = snapshot.volumes
        session.transpose = snapshot.transpose
    }

    // MARK: 顶栏玻璃浮层（同歌单页：分段居中浮层
    // + 两侧圆钮，浮在内容上方不占死高度）

    /// 浮层占高：顶距 8 + 胶囊高 + 不同组间隙
    /// gap 16（与曲库页 topBarClearance 同档
    /// 同公式；间距横竖同值不缩放，只胶囊高
    /// 走组件缩放）。旧版 gap 外多叠 +16，
    /// 首行比曲库多沉一截。内容首行按此留白，
    /// 滚动时从浮层下滚过。
    private var topOverlayClearance: CGFloat {
        DesignTokens.topBarInset
            + DesignTokens.scaled(
                DesignTokens.capsulePrimaryHeight,
                landscape: isCompactHeight)
            + DesignTokens.gap
    }

    private var topBar: some View {
        // 单层 HStack（同曲库顶栏根治）：旧
        // ZStack 把整宽 HStack+Spacer 压在分段
        // 胶囊上层，Spacer 盖住分段点不动；
        // 两侧圆钮等宽，分段天然真居中。
        HStack(spacing: 0) {
            topRoundButton(
                "info.circle",
                label: "当前步骤说明") {
                // 全折叠时 expanded=nil：打开 01 说明，
                // 不做死按钮（夜审 P2）
                helpStep = expanded ?? .song
            }
            Spacer(minLength: 0)
                .allowsHitTesting(false)
            FloatingTopSegmented(
                options: [(0, "流水线"), (1, "导出记录")],
                selection: $tab,
                // 窄宽反算：320 分屏段约 75，
                // 正常宽仍 100 不变
                segmentWidth: topBarWidth > 0
                    ? min(100, max(56,
                        (topBarWidth - 112 - 18) / 2))
                    : 100,
                fontSize: 17,
                landscape: isCompactHeight)
            Spacer(minLength: 0)
                .allowsHitTesting(false)
            // 右侧等宽占位保分段居中（分享入口只留
            // 完成卡「分享这个文件」一处）
            Color.clear
                .frame(width: DesignTokens.scaled(
                           DesignTokens.barHeight,
                           landscape: isCompactHeight),
                       height: DesignTokens.scaled(
                           DesignTokens.barHeight,
                           landscape: isCompactHeight))
        }
        .frame(height: DesignTokens.scaled(
            DesignTokens.capsulePrimaryHeight,
            landscape: isCompactHeight))
        .background(GeometryReader { geo in
            // 量宽层关命中，不挡顶栏间隙下内容
            Color.clear
                .allowsHitTesting(false)
                .onAppear { topBarWidth = geo.size.width }
                .onChange(of: geo.size.width) { _, w in
                    topBarWidth = w
                }
        })
        .padding(.horizontal, DesignTokens.margin)
        .padding(.top, DesignTokens.topBarInset)
        .padding(.bottom, 8)
    }

    private func topRoundButton(
        _ icon: String, label: String,
        action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(DesignTokens.ink)
                .frame(width: DesignTokens.scaled(
                           DesignTokens.barHeight,
                           landscape: isCompactHeight),
                       height: DesignTokens.scaled(
                           DesignTokens.barHeight,
                           landscape: isCompactHeight))
                .liquidGlassSurface(in: Circle(),
                                    interactive: false,
                                    clear: false)
                .contentShape(Circle())
        }
        .buttonStyle(PressScaleButtonStyle())
        .accessibilityLabel(label)
    }

    // MARK: 统一导出/注入面板（唯一逻辑，推倒重做）
    // 单一来源选择器 → 当前来源的曲名/指令字段
    // （默认填好、可改、改了立刻生效）→ 主按钮
    // （注入生成副本 / 导出行为包）→ 状态与完成卡。
    // 非当前来源的字段/按钮/回执一律不显示，
    // 06 步只剩所选歌的其它格式，不再混排。

    private enum InjectPanelState {
        case loading, noTrack, parseFailed, parsing
        case exporting, estimating, noNotes, ready
    }

    private var injectPanelState: InjectPanelState {
        if session.isExporting { return .exporting }
        guard let track = effectiveTrack else {
            return library.isLoading ? .loading : .noTrack
        }
        if parseError != nil { return .parseFailed }
        if isParsing || session.song?.id != track.id {
            return .parsing
        }
        guard let estimate = session.estimate else {
            return .estimating
        }
        if estimate.functionEvents == 0 { return .noNotes }
        return .ready
    }

    /// 当前生效曲名：字段留空用原曲名（与
    /// session.options 同口径，预览/生成同源）
    private var effectiveExportTitle: String {
        let trimmed = session.title.trimmingCharacters(
            in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        if let track = effectiveTrack {
            return library.displayTitle(for: track)
        }
        return session.song?.title ?? ""
    }

    /// 06 步内的注入/导出主体（不再置顶成巨卡）：
    /// 来源→预览→加密→曲名指令→主按钮→完成卡，
    /// 按直觉顺序排在 06 卡里，进工坊先看堆叠卡组。
    private var exportInjectBody: some View {
        VStack(alignment: .leading, spacing: 12) {
            // 来源由开局方式定死，不显来源选择器
            // 与其它方式控件（严格隔离）。
            realtimePreviewModule
            if method != .functionPack {
                saveEncryptionSelector
            }
            if exportSource == .selectedSong {
                selectedSongPanelBody
            } else {
                WCMcFolderSection(
                    outputFocus: $focusedField,
                    session: session)
            }
            statusLine
            doneCardArea
        }
    }

    /// 实时预览：听到的就是将注入游戏的同一批
    /// 音（移调/静音/音色/叠加/来源全跟随，
    /// pitch 直算不折叠、居中声像），发声用真实
    /// 音色包采样（音色包不可用才合成回退并明示）。
    /// 播放/暂停/拖动进度；改参数自动停并清会话
    /// （防旧参数冒充新效果），再点按新参数播。
    private var realtimePreviewModule: some View {
        let notes = previewNoteSummary
        let active = player.gamePreviewActive
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("实时预览")
                    .scaledFont(size: 14, weight: .bold, relativeTo: .body)
                    .foregroundStyle(onCard)
                Text(player.gamePreviewPreparing
                     ? "音色包准备中…"
                     : player.gamePreviewTimbreLabel)
                    .scaledFont(size: 11, weight: .semibold, relativeTo: .caption)
                    .foregroundStyle(DesignTokens.primaryInk)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .liquidGlassButton(in: Capsule(), tint: DesignTokens.primaryFill)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if active {
                    Button("停止") {
                        player.stopGamePreview()
                    }
                    .scaledFont(size: 12, weight: .semibold, relativeTo: .footnote)
                    .foregroundStyle(onCard)
                    .textButtonHitTarget()
                }
            }
            HStack(spacing: 12) {
                Button {
                    toggleRealtimePreview()
                } label: {
                    Image(systemName: player.gamePreviewPlaying
                          ? "pause.fill" : "play.fill")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(DesignTokens.primaryInk)
                        .frame(width: 48, height: 48)
                        .liquidGlassButton(in: Circle(), tint: DesignTokens.primaryFill)
                }
                .buttonStyle(PressScaleButtonStyle())
                .disabled(notes.count == 0 && !active)
                .opacity(notes.count == 0 && !active
                         ? 0.4 : 1)
                .accessibilityLabel(
                    player.gamePreviewPlaying
                        ? "暂停实时预览" : "播放实时预览")
                VStack(alignment: .leading, spacing: 4) {
                    Text(notes.title)
                        .scaledFont(size: 13, weight: .semibold, relativeTo: .subheadline)
                        .foregroundStyle(onCard)
                        .lineLimit(1)
                    AdaptiveSlider(
                        value: Binding(
                            get: {
                                previewScrub
                                    ?? player.gamePreviewProgress
                            },
                            set: { previewScrub = $0 }),
                        in: 0...1,
                        onEditingChanged: { editing in
                            if !editing,
                               let scrub = previewScrub {
                                player.seekGamePreview(
                                    fraction: scrub)
                                previewScrub = nil
                            }
                        })
                    .tint(onCard)
                    .disabled(!active)
                    .accessibilityLabel("实时预览进度")
                    Text(notes.rangeText)
                        .scaledFont(size: 11, relativeTo: .caption)
                        .foregroundStyle(onCard(0.75))
                        .lineLimit(1)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(onCardFill(0.10),
                    in: RoundedRectangle(
                        cornerRadius: DesignTokens.smallCardRadius,
                        style: .continuous))
        .onChange(of: previewParamKey) { _, _ in
            // 播放/暂停/准备中改参一律清会话：旧版
            // 只停播放中，暂停会话续播仍是旧参数；
            // 存档切换旧版也不停（key 不含存档身份）。
            if player.gamePreviewActive {
                player.stopGamePreview()
            }
            previewScrub = nil
        }
        .onDisappear { player.stopGamePreview() }
    }

    /// 预览参数指纹：工坊设置（resetKey 含曲目/
    /// 静音/移调/音色覆盖/通道音量/叠加，混音台
    /// 经 syncMixerToSession 落进同一批字段）+
    /// 来源 + 存档身份与扫描口径。
    private var previewParamKey: String {
        let scan = mcStore.scanResult
        return resetKey + "|" + exportSourceRaw
            + "|" + (mcStore.selectedSaveID ?? "-")
            + "|" + (scan.map {
                "\($0.saveName)|\($0.playsoundCount)"
                    + "|\($0.durationTicks)"
            } ?? "-")
    }

    private var previewNoteSummary:
        (count: Int, title: String, rangeText: String) {
        if exportSource == .saveMusic {
            guard let scan = mcStore.scanResult else {
                return (0, "选存档识别后可预览存档里的歌",
                        "来源：存档已有音乐")
            }
            return (scan.playsoundCount,
                    scan.detectedTitle ?? scan.saveName,
                    "来源：存档已有音乐 · "
                        + "\(scan.playsoundCount.formatted()) 音")
        }
        guard session.song != nil else {
            return (0, "先选一首歌", "来源：工坊所选歌")
        }
        // 摘要不全曲重算（渲染热路径）：音数用
        // 估算口径，音域原曲±移调钳制并 memo
        // 缓存（曲/音数/移调不变不重扫全曲）。
        let song = session.song!
        let cached = previewRangeCache.range(
            songID: song.id, noteCount: song.notes.count,
            transpose: session.transpose) {
            var lo = Int.max
            var hi = Int.min
            for note in song.notes where note.sound != .drums {
                lo = min(lo, note.midi)
                hi = max(hi, note.midi)
            }
            if lo == Int.max { lo = 0; hi = 0 }
            return (min(127, max(0, lo + session.transpose)),
                    min(127, max(0, hi + session.transpose)))
        }
        let lo = cached.lo
        let hi = cached.hi
        return (session.estimate?.functionEvents
                    ?? song.notes.count,
                effectiveExportTitle,
                "音域 MIDI \(lo)–\(hi) · pitch 直算不折叠"
                    + " · 移调 \(session.transpose)")
    }

    private func toggleRealtimePreview() {
        if player.gamePreviewPlaying {
            player.pauseGamePreview()
            return
        }
        if player.gamePreviewPaused
            || player.gamePreviewPreparing {
            if !player.resumeGamePreview() {
                session.setStatus(
                    "主播放进行中，先暂停再实时预览",
                    .warning)
            }
            return
        }
        let notes: [CorePlayer.GamePreviewNote]
        if exportSource == .saveMusic {
            guard let scan = mcStore.scanResult else { return }
            notes = scan.events.compactMap {
                event -> CorePlayer.GamePreviewNote? in
                guard let pitch = event.pitch,
                      pitch > 0, pitch.isFinite
                else { return nil }
                // 存档音量即游戏响度：力度按 volume
                // 直算（旧版恒 100，强弱全丢）；>1 是
                // 传播距离口径，响度封顶 1。
                let velocity = max(1, min(127, Int(
                    (min(1, max(0, event.volume ?? 1))
                        * 127).rounded())))
                let name = event.sound
                    .replacingOccurrences(of: "note.",
                                          with: "")
                if let drum = previewDrumMidi(
                    name: name, pitch: pitch) {
                    return CorePlayer.GamePreviewNote(
                        tick: max(0, event.tick), midi: drum,
                        velocity: velocity, program: 0,
                        isDrums: true,
                        instrument: .drum(pitch: drum))
                }
                let sound = WCSound(rawValue: name) ?? .harp
                let midi = Int((Double(sound.basePitch)
                    + 12 * log2(pitch)).rounded())
                return CorePlayer.GamePreviewNote(
                    tick: max(0, event.tick),
                    midi: min(127, max(0, midi)),
                    velocity: velocity,
                    program: previewProgram(sound),
                    isDrums: false,
                    instrument: previewInstrument(sound,
                                                  midi: midi))
            }
        } else {
            // 与注入同一批 effectiveNotes；力度按
            // 游戏 volume 直算（旧版逆公式只还原
            // 原力度，通道音量/叠加分音全丢）。
            notes = session.gamePreviewNotes().map { note in
                CorePlayer.GamePreviewNote(
                    tick: note.gameTick, midi: note.midi,
                    velocity: max(1, min(127, Int(
                        (min(1, max(0, note.volume))
                            * 127).rounded()))),
                    program: previewProgram(note.sound),
                    isDrums: note.sound == .drums,
                    instrument: previewInstrument(
                        note.sound, midi: note.midi))
            }
        }
        if notes.isEmpty {
            session.setStatus(
                "还没有可预览的音，先选歌或识别存档",
                .warning)
            return
        }
        if !player.toggleGamePreview(notes: notes) {
            session.setStatus(
                "主播放进行中，先暂停再实时预览",
                .warning)
        }
    }

    /// 游戏音色 → GM 真实采样乐器。MC harp 本体是
    /// 钢琴类采样，故映射大钢琴而非竖琴；bell 是
    /// 钟琴类；bass 是原声贝斯拨弦。与安卓
    /// Ui2Workshop.programFor 逐项一致。
    private func previewProgram(_ sound: WCSound) -> Int {
        switch sound {
        case .harp: return 0    // Acoustic Grand Piano
        case .bass: return 32   // Acoustic Bass
        case .guitar: return 24 // Nylon Guitar
        case .flute: return 73  // Flute
        case .bell: return 9    // Glockenspiel
        case .drums: return 0   // GM 鼓组（通道 9）
        }
    }

    /// 存档鼓件（note.bd/snare/hat + pitch）→ GM
    /// 鼓音高：按 drumMap 逆查最近 pitch 档（旧版
    /// bd/snare/hat 不在 WCSound 里全落 harp 高音）。
    /// 非鼓件返回 nil。
    private func previewDrumMidi(
        name: String, pitch: Double
    ) -> Int? {
        let table: [String: [(Double, Int)]] = [
            "bd": [(0.8, 41), (0.9, 43), (1.0, 36),
                   (1.1, 47), (1.2, 48), (1.3, 50)],
            "snare": [(0.8, 39), (1.0, 38)],
            "hat": [(0.6, 49), (0.65, 57), (0.7, 37),
                    (0.8, 46), (0.85, 51), (0.9, 44),
                    (1.0, 42), (1.2, 54)],
        ]
        guard let options = table[name] else { return nil }
        return options.min {
            abs($0.0 - pitch) < abs($1.0 - pitch)
        }?.1
    }

    private func previewInstrument(
        _ sound: WCSound, midi: Int
    ) -> CoreNBInstrument {
        switch sound {
        case .harp: return .harp
        case .bass: return .bass
        case .guitar: return .guitar
        case .flute: return .flute
        case .bell: return .bell
        case .drums: return .drum(pitch: midi)
        }
    }

    private var panelStateSubtitle: String {
        let name = effectiveTrack.map {
            "《\(library.displayTitle(for: $0))》"
        } ?? ""
        switch injectPanelState {
        case .loading:
            return "正在加载曲库…"
        case .noTrack:
            return "先在 01 选一首歌。"
        case .parseFailed:
            return "\(name)解析失败，换一首。"
        case .parsing:
            return "\(name)解析中…"
        case .exporting:
            return "正在生成…完成后下方出完成卡"
                + "并弹分享面板。"
        case .estimating:
            return "\(name)估算中…"
        case .noNotes:
            return "\(name)没有可生成的音，检查 03 声部静音。"
        case .ready:
            return "\(name)已就绪，点主按钮生成。"
        }
    }

    private var panelPrimaryLabel: String {
        switch injectPanelState {
        case .loading: return "加载曲库中…"
        case .noTrack: return "先选曲"
        case .parseFailed: return "换一首歌"
        case .parsing: return "解析中…"
        case .exporting:
            return "生成中 \(Int(session.exportProgress * 100))%…"
        case .estimating: return "估算中…"
        case .noNotes: return "去检查声部"
        case .ready:
            return batchSelectedTracks.count == 1
                ? "函数注入这 1 首" : "函数注入所选歌"
        }
    }

    private func panelGuidanceAction() {
        switch injectPanelState {
        case .loading:
            session.setStatus("曲库加载中，等加载完选曲。",
                              .info)
        case .noTrack, .parseFailed:
            withAnimation(UI2Motion.resolve(
                reduceMotion: reduceMotion,
                .snappy(duration: 0.3))) {
                tab = 0
                stepRaw = UI2WorkshopStep.song.rawValue
            }
            session.setStatus(
                "先在 01 选一首歌，再回 06 函数注入。",
                .warning)
        case .parsing:
            session.setStatus("所选歌解析中，等解析完再注入。",
                              .info)
        case .exporting:
            session.setStatus("正在生成，等完成卡出来再操作。",
                              .info)
        case .estimating:
            session.setStatus("估算中，等估算完再注入。", .info)
        case .noNotes:
            withAnimation(UI2Motion.resolve(
                reduceMotion: reduceMotion,
                .snappy(duration: 0.3))) {
                tab = 0
                stepRaw = UI2WorkshopStep.voices.rawValue
            }
            session.setStatus(
                "没有可生成的音：检查声部静音是否全关了。",
                .warning)
        case .ready:
            break
        }
    }

    /// 文件拆分管理：三档智能卡（更少文件/
    /// 均衡/更轻每tick，约束法同安卓）+
    /// 自定义文本框草稿提交，滑杆+chips退场。
    private func splitManager(
        _ estimate: WCEstimate
    ) -> some View {
        let split = WCMcFolder.splitEstimate(
            noteCount: estimate.functionEvents,
            durationTicks: estimate.functionDurationTicks,
            tickCounts: estimate.functionTickCounts,
            bucketLineCap: session.bucketLineCap)
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("生成文件拆分")
                    .scaledFont(size: 13, weight: .bold, relativeTo: .subheadline)
                    .foregroundStyle(onCard)
                Spacer()
                Text("约 \(split.fileCount) 个文件")
                    .scaledFont(size: 13, weight: .bold, relativeTo: .subheadline)
                    .foregroundStyle(onCard)
            }
            Text("\(split.bucketCount) 桶 · 共 \(split.totalLines.formatted()) 行"
                 + " · 单文件最多 \(split.maxBucketLines.formatted()) 行")
                .scaledFont(size: 12, relativeTo: .footnote)
                .foregroundStyle(onCard(0.8))
            SplitModePicker(
                session: session,
                noteCount: estimate.functionEvents,
                durationTicks:
                    estimate.functionDurationTicks,
                tickCounts: estimate.functionTickCounts,
                foreground: onCard,
                secondary: onCard(0.8),
                unselectedTint: onCardFill(0.14))
            if let warning = split.warning {
                Text(warning)
                    .scaledFont(size: 12, relativeTo: .footnote)
                    .foregroundStyle(canvasWarning)
            }
        }
        .padding(12)
        .background(onCardFill(0.10),
                    in: RoundedRectangle(
                        cornerRadius: DesignTokens.smallCardRadius,
                        style: .continuous))
    }

    private var selectedSongPanelBody: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(panelStateSubtitle)
                .scaledFont(size: 13, weight: .semibold, relativeTo: .subheadline)
                .foregroundStyle(onCard)
                .multilineTextAlignment(.leading)
            if let track = effectiveTrack,
               session.song?.id == track.id {
              DisclosureGroup(
                isExpanded: $songManageExpanded) {
                VStack(alignment: .leading, spacing: 10) {
                workshopField(
                    label: "曲名（活动栏显示）",
                    placeholder: library.displayTitle(for: track),
                    text: $session.title,
                    hint: "留空用原曲名",
                    focus: .heroTitle)
                    .disabled(session.isExporting)
                    .opacity(session.isExporting ? 0.5 : 1)
                workshopField(
                    label: "自定义指令名（/function 后面填这个）",
                    placeholder: mcWorkshopFunctionName(
                        outputName: effectiveExportTitle),
                    text: Binding(
                        get: { session.commandName },
                        set: { session.setCommandName($0) }),
                    hint: session.commandNameError
                        ?? commandDuplicateError
                        ?? (session
                            .effectiveCustomCommandName
                            != nil
                            ? "将原样生成 /function "
                                + session.commandName
                                + "，文件名 "
                                + session.commandName
                                + ".mcpack"
                            : session.commandNameEdited
                            ? "已清空：生成时用默认函数名 "
                                + mcWorkshopFunctionName(
                                    outputName:
                                        effectiveExportTitle)
                                + "（带哈希），不回填输入框"
                            : "不改带内容哈希防同名"),
                    isError: session.commandNameError != nil
                        || commandDuplicateError != nil,
                    focus: .commandName)
                    .disabled(session.isExporting)
                    .opacity(session.isExporting ? 0.5 : 1)
                if let estimate = session.estimate {
                    Text("将生成 \(estimate.functionEvents.formatted()) 音"
                         + " · 时长 \(WCMcFolder.mmss(estimate.functionDurationTicks))")
                        .scaledFont(size: 12, relativeTo: .footnote)
                        .foregroundStyle(onCard(0.8))
                    splitManager(estimate)
                }
                }
              } label: {
                Text("管理这首歌")
                    .scaledFont(size: 14, weight: .bold, relativeTo: .body)
                    .foregroundStyle(onCard)
              }
              .tint(onCard)
            }
            if session.isExporting {
                AdaptiveProgressView(value: session.exportProgress)
                    .tint(onCard)
                HStack {
                    Text(session.exportStage)
                        .scaledFont(size: 12, relativeTo: .footnote)
                        .foregroundStyle(onCard(0.75))
                    Spacer()
                    Button(role: .destructive) {
                        session.cancelExport()
                    } label: {
                        Label("取消", systemImage: "xmark.circle")
                            .scaledFont(size: 13, weight: .bold, relativeTo: .subheadline)
                            .foregroundStyle(
                                canvasError)
                    }
                    .buttonStyle(PressScaleButtonStyle())
                }
            }
            HStack(spacing: 10) {
              if method == .functionSingle {
                Button {
                    if injectPanelState == .ready {
                        startExport(.injectFunctionSave)
                    } else {
                        panelGuidanceAction()
                    }
                } label: {
                    Label(panelPrimaryLabel,
                          systemImage: "archivebox")
                        .scaledFont(size: 16, weight: .bold, relativeTo: .body)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .foregroundStyle(DesignTokens.primaryInk)
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: 54)
                        .liquidGlassButton(
                            in: RoundedRectangle(
                                cornerRadius: DesignTokens.smallCardRadius,
                                style: .continuous),
                            tint: DesignTokens.primaryFill)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressScaleButtonStyle())
                .disabled(commandDuplicateError != nil
                          || session.commandNameError != nil)
                .opacity(commandDuplicateError != nil
                         || session.commandNameError != nil
                         ? 0.45 : 1)
                .accessibilityLabel(panelPrimaryLabel)
              }
              if method == .functionPack {
                Button {
                    if injectPanelState == .ready {
                        startExport(.functionPack)
                    } else {
                        panelGuidanceAction()
                    }
                } label: {
                    Text("导出函数行为包 .mcpack")
                        .scaledFont(size: 16, weight: .bold, relativeTo: .body)
                        .lineLimit(1)
                        .foregroundStyle(DesignTokens.primaryInk)
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: 54)
                        .liquidGlassButton(
                            in: RoundedRectangle(
                                cornerRadius: DesignTokens.smallCardRadius,
                                style: .continuous),
                            tint: DesignTokens.primaryFill)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressScaleButtonStyle())
                .disabled(commandDuplicateError != nil
                          || session.commandNameError != nil)
                .opacity(commandDuplicateError != nil
                         || session.commandNameError != nil
                         ? 0.45 : 1)
              }
            }
            Text(method == .functionPack
                 ? "只生成 .mcpack 文件，不选存档、"
                    + "不注入。进游戏启用行为包后"
                    + "输入 /function 指令名播放。"
                 : "点主按钮选存档文件 → 选完自动"
                    + "注入生成存档副本，原存档不动。")
                .scaledFont(size: 12, relativeTo: .footnote)
                .foregroundStyle(onCard(0.75))
                .multilineTextAlignment(.leading)
        }
    }

    // MARK: 完成卡（两来源共用，只显示当前来源）

    @ViewBuilder
    private var doneCardArea: some View {
        if exportSource == .selectedSong,
           let card = receiptCard,
           let receipt = session.lastReceipt,
           card.fileName == receipt.fileName {
            // 批量卡标题是「N首歌…」快照，不拿单曲
            // 标题/指令名比过期（生成完立刻误报）
            let isBatchCard =
                receipt.kind == .batchInjectFunctionSave
                || (receipt.kind == .structure
                    && receipt.fileName.hasSuffix(".zip"))
            doneCardView(
                card,
                // 参数指纹：只比真正影响该产物形式
                // 的参数；批量比勾选/曲名/指令名/
                // 共享参数，不再整卡豁免。
                stale: session.receiptParamsStale(
                    kind: receipt.kind,
                    currentBatchFingerprint: isBatchCard
                        ? currentBatchFingerprint(
                            kind: receipt.kind)
                        : nil)
                    || (card.functionName != nil
                        && session.commandStyle != .follow
                        && session.commandStyle.resolve(
                            suggested: receipt.kind
                                .suggestedSyntax)
                            != receipt.syntax),
                saveState: recordedReceiptIDs
                    .contains(receipt.id)
                    ? "已分享/保存（导出记录已落）"
                    : "待保存/分享（生成完成不等于"
                        + "已落到你手里）") {
                reshare(receipt)
            }
        } else if method == .archiveMusic,
                  exportSource == .saveMusic,
                  let card = mcStore.doneCard {
            doneCardView(
                card, stale: mcStore.receiptFieldsStale,
                saveState: mcStore.doneCardSaveState) {
                mcStore.reshareDoneCard()
            }
        }
    }

    /// 当前批量指纹：与 session 生成时共用
    /// WCOptions.batchReceiptFingerprint builder。
    private func currentBatchFingerprint(
        kind: WCExportKind
    ) -> String {
        if kind == .batchInjectFunctionSave {
            return WCOptions.batchReceiptFingerprint(
                kind: kind,
                entries: batchSelectedTracks.map { track in
                    "\(track.id)\u{1e}\(batchTitle(track))"
                        + "\u{1e}"
                        + (batchIsCustomCommand(track)
                            ? batchCommand(track) : "")
                },
                shared: session.options(for: kind))
        }
        return WCOptions.batchReceiptFingerprint(
            kind: .structure,
            entries: batchSelectedTracks.map { track in
                "\(track.id)\u{1e}\(batchTitle(track))\u{1e}"
            },
            shared: session.options(for: .structure))
    }

    private func formatBytes(_ bytes: Int?) -> String {
        guard let bytes else { return "大小未知" }
        if bytes >= 1024 * 1024 {
            return String(format: "%.1f MB",
                          Double(bytes) / 1048576)
        }
        return "\(max(1, bytes / 1024)) KB"
    }

    private func doneCardRow(
        _ label: String, _ value: String
    ) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label)
                .scaledFont(size: 11, weight: .bold, relativeTo: .caption)
                .foregroundStyle(onCard(0.65))
                .frame(width: 72, alignment: .leading)
            Text(value)
                .scaledFont(size: 13, weight: .medium, relativeTo: .subheadline)
                .foregroundStyle(onCard)
                .multilineTextAlignment(.leading)
                .textSelection(.enabled)
            Spacer(minLength: 0)
        }
    }

    private func doneCardCommandRow(
        _ label: String, _ command: String
    ) -> some View {
        HStack(spacing: 8) {
            Text(label)
                .scaledFont(size: 11, weight: .bold, relativeTo: .caption)
                .foregroundStyle(onCard(0.65))
                .frame(width: 72, alignment: .leading)
            Text(command)
                .scaledFont(size: 13, weight: .semibold, design: .monospaced, relativeTo: .subheadline)
                .foregroundStyle(onCard)
                .textSelection(.enabled)
                .lineLimit(2)
            Spacer(minLength: 0)
            Button {
                let play = command
                    .components(separatedBy: " · 停止 ")
                    .first ?? command
                UIPasteboard.general.string = play
                copiedCommand = command
            } label: {
                Text(copiedCommand == command ? "已复制" : "复制")
                    .scaledFont(size: 12, weight: .bold, relativeTo: .footnote)
                    .foregroundStyle(DesignTokens.primaryInk)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .liquidGlassButton(in: Capsule(), tint: DesignTokens.primaryFill)
                    .contentShape(Capsule())
            }
            .buttonStyle(PressScaleButtonStyle())
            .accessibilityLabel("复制\(label)指令")
        }
    }

    private func doneCardView(
        _ card: WCExportDoneCard, stale: Bool,
        saveState: String = "待保存/分享（生成完成"
            + "不等于已落到你手里）",
        share: @escaping () -> Void
    ) -> some View {
        let sizeText = card.growthBytes.map {
            "增长 \(formatBytes($0)) · 副本共 "
                + formatBytes(card.byteCount)
        } ?? formatBytes(card.byteCount)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(
                        canvasSuccess)
                Text(card.headline)
                    .scaledFont(size: 16, weight: .bold, relativeTo: .body)
                    .foregroundStyle(onCard)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                if stale {
                    Text("参数已改 · 需重新生成")
                        .scaledFont(size: 11, weight: .bold, relativeTo: .caption)
                        .foregroundStyle(DesignTokens.primaryInk)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(
                            canvasWarning,
                            in: Capsule())
                }
            }
            // 完成卡 5 行：结果/文件/播放指令/
            // 进游戏/保存状态；塔类加坐标行，
            // 加解密仅与进来不同时一行。
            doneCardRow("文件", "\(card.fileName) · "
                        + "\(card.fileTypeLabel) · \(sizeText)")
            if let fn = card.functionName {
                doneCardCommandRow(
                    "播放指令",
                    "/function \(fn) · 停止 "
                        + "/function \(fn)_stop")
            }
            if !card.locationText.isEmpty,
               !card.locationText.hasPrefix("无") {
                doneCardRow("坐标", card.locationText)
            }
            if !card.cryptoText.isEmpty {
                doneCardRow("加解密", card.cryptoText)
            }
            doneCardRow("进游戏", card.inGameText)
            doneCardRow("保存状态", saveState)
            Button(action: share) {
                Label("分享这个文件",
                      systemImage: "square.and.arrow.up")
                    .scaledFont(size: 15, weight: .bold, relativeTo: .body)
                    .foregroundStyle(DesignTokens.primaryInk)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: 48)
                    .liquidGlassButton(in: Capsule(), tint: DesignTokens.primaryFill)
                    .contentShape(Capsule())
            }
            .buttonStyle(PressScaleButtonStyle())
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(onCardFill(0.10),
                    in: RoundedRectangle(
                        cornerRadius: DesignTokens.smallCardRadius,
                        style: .continuous))
        .overlay(RoundedRectangle(
            cornerRadius: DesignTokens.smallCardRadius,
            style: .continuous)
            .stroke(onCardFill(0.18),
                    lineWidth: DesignTokens.glassStrokeWidth))
    }


    /// 勾 1 首 = 单注入那首：单选同步到勾选曲，
    /// 06 单选控件（曲名/指令/预览/按钮）全绑它；
    /// 勾多首不改单选，06 只显多选控件。
    private func syncCheckedSingle() {
        let checked = batchSelectedTracks
        if checked.count == 1,
           selectedTrackID != checked[0].id {
            selectedTrackID = checked[0].id
        }
        // 自动识别单选/多选：函数方式内勾多首
        // 自动切多首批量、勾回 1 首切单首，
        // 界面始终只显当前方式控件不混排。
        if checked.count >= 2,
           method == .functionSingle
            || method == .functionPack {
            preBatchMethodRaw = method.rawValue
            methodRaw =
                UI2PipelineMethod.functionMulti.rawValue
            receiptCard = nil
        } else if checked.count <= 1,
                  !showMethodPicker,
                  method == .functionMulti {
            // 回切进批量前的方式：行为包勾回 1 首
            // 仍是行为包，不被改成注入存档（夜审P1）
            methodRaw =
                (UI2PipelineMethod(
                    rawValue: preBatchMethodRaw)
                 ?? .functionSingle).rawValue
            receiptCard = nil
        }
    }

    /// 开局选方式卡：每种实际方式一张可选行，
    /// 选后只显该方式卡片组。
    private var methodPickerCard: some View {
        // 横屏高度装不下 7 行方式：整卡可滚，
        // 否则底部方式被裁且点不到（夜审 P1）。
        ScrollView {
        VStack(alignment: .leading, spacing: 12) {
            Text("选择什么方式？")
                .scaledFont(size: 24, weight: .semibold, design: .serif, relativeTo: .title2)
                .foregroundStyle(DesignTokens.ink)
            Text("选后流水线只显示该方式的卡片，"
                 + "其它方式不出现。")
                .scaledFont(size: 13, relativeTo: .subheadline)
                .foregroundStyle(DesignTokens.inkSecondary)
            ForEach(UI2PipelineMethod.allCases) { item in
                Button {
                    chooseMethod(item)
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: item.icon)
                            .font(.system(size: 19,
                                          weight: .semibold))
                            .frame(width: 30)
                        VStack(alignment: .leading,
                               spacing: 2) {
                            Text(item.title)
                                .scaledFont(size: 16, weight: .bold, relativeTo: .body)
                            Text(item.detail)
                                .scaledFont(size: 12, relativeTo: .footnote)
                                .opacity(0.88)
                                .multilineTextAlignment(.leading)
                        }
                        Spacer()
                        if item == method {
                            Image(systemName:
                                "checkmark.circle.fill")
                        }
                    }
                    // 彩虹卡恒白字（黑配黑根治：字色
                    // 写死不靠底色传播），选中橙环+对勾
                    .foregroundStyle(Color.white)
                    .padding(16)
                    .frame(maxWidth: .infinity,
                           alignment: .leading)
                    .background(item.cardColor,
                        in: RoundedRectangle(
                            cornerRadius:
                                DesignTokens.smallCardRadius,
                            style: .continuous))
                    .overlay(RoundedRectangle(
                        cornerRadius:
                            DesignTokens.smallCardRadius,
                        style: .continuous)
                        .stroke(DesignTokens.methodSelectionRing,
                                lineWidth: 2)
                        .opacity(item == method ? 1 : 0))
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressScaleButtonStyle())
                .accessibilityLabel(item.title)
                .accessibilityAddTraits(
                    item == method ? .isSelected : [])
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity,
               alignment: .topLeading)
        }
        .background(DesignTokens.canvas)
        .presentationDetents([.medium, .large])
                .presentationBackgroundInteraction(
                    .enabled(upThrough: .medium))
    }

    /// 当前方式条：流水线顶部常驻，点开重选方式。
    private var methodBar: some View {
        Button {
            showMethodPicker = true
        } label: {
            HStack(spacing: 8) {
                Image(systemName: method.icon)
                    .font(.system(size: 15, weight: .bold))
                Text("方式 · \(method.title)")
                    .font(.system(size: 14, weight: .bold))
                    .lineLimit(1)
                Spacer()
                Text(session.isExporting || batchPreparing
                     ? "导出中" : "换方式")
                    .scaledFont(size: 12, weight: .bold, relativeTo: .footnote)
                    .opacity(0.75)
            }
            .foregroundStyle(DesignTokens.primaryInk)
            .padding(.horizontal, 16)
            .frame(minHeight: 48)
            .liquidGlassButton(in: Capsule(), tint: DesignTokens.primaryFill)
            .contentShape(Capsule())
        }
        .buttonStyle(PressScaleButtonStyle())
        // 导出中换方式会让回执串进新方式（夜审P1）
        .disabled(session.isExporting || batchPreparing)
        .opacity(session.isExporting || batchPreparing
                 ? 0.6 : 1)
        .accessibilityLabel("当前方式\(method.title)，换方式")
    }

    // MARK: 流水线步骤卡

    private var pipeline: some View {
        ScrollView(.vertical, showsIndicators: false) {
            // 进来先看堆叠卡组（Wallet 层叠回归）：
            // 负间距 -8 叠卡只压卡底圆角边，折叠卡
            // 头标题/副标题完整露出（旧 -22 压住
            // 副标题）；点哪张展开哪张、可全部折叠；
            // 注入/导出在 06 步内，不置顶、不默认
            // 展开成巨卡。展开卡额外底距 16（净距
            // +8）不压下一卡，zIndex 展开恒顶层；
            // 末卡 07 底距呼吸 16 完整可滚可见。
            VStack(spacing: phoneForm
                   ? DesignTokens.gap : 16) {
                methodBar
                // 步骤模块卡组保持 Wallet 层叠 -8
                // （27.8.28 定版，手机同口径；模块头
                // 编号+标题+摘要整行露出可折叠）
                VStack(spacing: -8) {
                    ForEach(Array(visibleSteps
                        .enumerated()), id: \.element.id) {
                        index, step in
                        stepCard(step)
                            .scaleEffect(step == expanded
                                ? 1 : 0.97, anchor: .top)
                            .offset(y: step == expanded ? 0 : 2)
                            .padding(.bottom,
                                     step == expanded ? 16 : 0)
                            .zIndex(step == expanded
                                ? 100 : Double(index))
                    }
                }
                // 堆叠卡切换统一柔和弹簧：展开顶层上浮、
                // 其余下沉让位，内容连贯不硬切不闪。
                .animation(UI2Motion.resolve(
                    reduceMotion: reduceMotion,
                    .spring(response: 0.38,
                            dampingFraction: 0.78)),
                    value: expanded)
            }
            // 宽窗堆叠卡封顶 860 居中；声部/布局
            // 步展开时放全宽铺满（网格/布局卡
            // 吃满窗宽），其余步仍 860 封顶
            .frame(maxWidth: expanded == .voices
                   || expanded == .layout
                   ? .infinity : 860)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, DesignTokens.margin)
            .padding(.top, topOverlayClearance)
            .padding(.bottom, bottomInset)
        }
        // Dock 避让只走根 UI2RootView 的
        // safeAreaInset（Dock 本体）：滚动视口底边
        // 已抬到 Dock 上方，本页不再叠一份
        // dockClearance safeAreaInset（旧双重避让
        // 末卡上方白空约 72pt），只留内容底距
        // 16 呼吸。内容页不铺多线条、不再以滚动
        // 进度高频写 @State 重算整页。
        .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
        // 滑内容交互式收键盘（导出标题/结构名/
        // 输出名称输入时），配合完成条
        .scrollDismissesKeyboard(.interactively)
    }

    /// 横屏流水线左右分栏：左栏 7 步常驻可选
    /// （不再钱包层叠滚找步骤），右栏当前步内容
    /// 独立滚动。Dock 避让只走根 safeAreaInset，
    /// 两栏只留底距 16 呼吸（不叠 dockClearance）；
    /// 左右安全区由系统避让
    /// （灵动岛侧），只加常规边距。
    private var widePipeline: some View {
        GeometryReader { geo in
            let railW = min(300, max(230,
                                      geo.size.width * 0.38))
            HStack(alignment: .top, spacing: 16) {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 8) {
                        methodBar
                        ForEach(visibleSteps) { step in
                            stepRailRow(step)
                        }
                    }
                    .padding(.bottom, 16)
                }
                .frame(width: railW)
                .scrollEdgeEffectStyle(.soft,
                                       for: [.top, .bottom])
                .scrollDismissesKeyboard(.interactively)
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 16) {
                        if let expanded {
                            stepCard(expanded)
                                .transition(.opacity)
                        } else {
                            Text("全部已折叠，点左侧任一步展开")
                                .scaledFont(size: 13, relativeTo: .subheadline)
                                .foregroundStyle(
                                    DesignTokens.inkSecondary)
                        }
                    }
                    .padding(.bottom, 16)
                }
                .frame(maxWidth: .infinity)
                .scrollEdgeEffectStyle(.soft,
                                       for: [.top, .bottom])
                .scrollDismissesKeyboard(.interactively)
            }
            .padding(.horizontal, DesignTokens.margin)
            .padding(.top, topOverlayClearance)
        }
    }

    /// 左栏步骤行：选中步用其彩卡色（与右栏卡同源），
    /// 未选玻璃卡面；摘要单行截断不撑宽栏。
    private func stepRailRow(_ step: UI2WorkshopStep)
        -> some View {
        let isOpen = step == expanded
        return Button {
            toggleStep(step)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: step.icon)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(isOpen ? onCard
                                     : DesignTokens.ink)
                    .frame(width: 26)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(step.number)
                            .scaledFont(size: 10, weight: .bold, design: .monospaced, relativeTo: .caption)
                            .foregroundStyle(isOpen
                                ? onCard(0.85)
                                : DesignTokens.inkSecondary)
                        Text(step.title)
                            .scaledFont(size: 15, weight: .semibold, design: .serif, relativeTo: .body)
                            .foregroundStyle(isOpen ? onCard
                                             : DesignTokens.ink)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    Text(stepSummary(step))
                        .scaledFont(size: 11, relativeTo: .caption)
                        .foregroundStyle(isOpen
                            ? onCard(0.72)
                            : DesignTokens.inkSecondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(isOpen
                        ? onCard(0.85)
                        : DesignTokens.inkTertiary)
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 52)
            .background {
                if isOpen {
                    RoundedRectangle(
                        cornerRadius: DesignTokens.smallCardRadius, style: .continuous)
                        .fill(cardColor(step))
                } else {
                    RoundedRectangle(
                        cornerRadius: DesignTokens.smallCardRadius, style: .continuous)
                        .fill(DesignTokens.card)
                }
            }
            .overlay(RoundedRectangle(cornerRadius: DesignTokens.smallCardRadius,
                                      style: .continuous)
                .stroke(isOpen
                        ? onCardFill(0.22)
                        : DesignTokens.glassStroke,
                        lineWidth: DesignTokens.glassStrokeWidth))
            .contentShape(RoundedRectangle(cornerRadius: DesignTokens.smallCardRadius,
                                           style: .continuous))
        }
        .buttonStyle(PressScaleButtonStyle())
        .accessibilityLabel("\(step.title)步骤")
        .accessibilityAddTraits(isOpen ? .isSelected : [])
    }

    private func stepCard(_ step: UI2WorkshopStep) -> some View {
        let isOpen = step == expanded
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                toggleStep(step)
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: step.icon)
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(onCard)
                        .frame(width: 30)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 7) {
                            Text(step.number)
                                .scaledFont(size: 11, weight: .bold, design: .monospaced, relativeTo: .caption)
                                .foregroundStyle(DesignTokens.stepNumberInk)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(DesignTokens.duetOrange,
                                            in: Capsule())
                            Text(step.title)
                                .scaledFont(size: 18, weight: .semibold, design: .serif, relativeTo: .title3)
                                .foregroundStyle(onCard)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                        }
                        Text(stepSummary(step))
                            .scaledFont(size: 12, relativeTo: .footnote)
                            .foregroundStyle(onCard(0.72))
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                    Spacer()
                    Image(systemName: "chevron.down")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(onCard(0.85))
                        .frame(width: 28, height: 28)
                        .background(onCardFill(0.14),
                                    in: Circle())
                        .rotationEffect(.degrees(isOpen ? 180 : 0))
                }
                .padding(.horizontal, 18)
                .frame(height: isCompactHeight ? 56 : 62)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressScaleButtonStyle())
            .accessibilityLabel("\(step.title)步骤")
            .accessibilityAddTraits(isOpen ? .isSelected : [])

            if isOpen {
                VStack(alignment: .leading, spacing: 10) {
                    if step != .functionInject,
                       step != .export {
                    HStack {
                        Spacer()
                        Button {
                            helpStep = step
                        } label: {
                            Image(systemName: "info.circle")
                                .font(.system(size: 15))
                                .foregroundStyle(onCard(0.7))
                                .frame(width: 30, height: 24)
                                .contentShape(Rectangle())
                                // 视觉 30×24，命中扩到 44×44
                                .expandedTouchTarget(
                                    horizontal: 7, vertical: 10)
                        }
                        .buttonStyle(PressScaleButtonStyle())
                        .accessibilityLabel("\(step.title)说明")
                    }
                    .padding(.bottom, 0)
                    }
                    stepContent(step)
                }
                .padding(.horizontal, 18)
                // 堆叠重叠 -8 + 展开额外底距 16：
                // 内容底部留 24 呼吸，不被下一张卡
                // 压住；圆角连续无直角切
                .padding(.bottom, 24)
                .transition(.opacity.combined(
                    with: .move(edge: .top)))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            // 深色暖棕卡加黑罩保白字；浅色浅暖卡
            // 无罩无融底，深字直接读。
            RoundedRectangle(cornerRadius: DesignTokens.cardRadius,
                             style: .continuous)
                .fill(cardColor(step))
                .overlay(RoundedRectangle(
                    cornerRadius: DesignTokens.cardRadius,
                    style: .continuous)
                    // 深色实底压暗保白字（纯色罩，
                    // 不再渐变）；浅色无罩
                    .fill(colorScheme == .dark
                          ? Color.black.opacity(0.32)
                          : Color.clear))
                .overlay {
                    // 工坊卡底部渐变模糊融进全局环境色
                    GradientBlurMelt(
                        melt: ambient.effectivePalette
                            .cardBottomMeltColor,
                        glow: ambient.effectivePalette
                            .ambientGlowColor,
                        start: 0.6,
                        strength: colorScheme == .dark
                            ? 0.4 : 0)
                        .clipShape(RoundedRectangle(
                            cornerRadius:
                                DesignTokens.cardRadius,
                            style: .continuous))
                }
                .overlay(RoundedRectangle(
                    cornerRadius: DesignTokens.cardRadius,
                    style: .continuous)
                    .stroke(isOpen
                            ? onCardFill(0.22)
                            : DesignTokens.glassStroke,
                            lineWidth: DesignTokens.glassStrokeWidth))
                // 阴影色走 token（深 0.20 / 浅
                // 0.12），不再本地写深 0.32。
                .shadow(color: DesignTokens.shadow,
                        radius: 26, y: 14)
        }
    }

    /// 卡色跟主题：浅色统一浅暖卡（奶油纸上
    /// F7F1E8→E7D9C4 同 cardStrong，深字），
    /// 不再每步一深色
    /// 彩虹；深色保留暖棕卡白字。编号橙点缀。
    /// 步骤卡纯色实底（渐变已撤）：浅色浅暖卡
    /// #F7F1E8 深字；深色取原渐变深端暖棕
    /// （step.colors 末色）+ 纯色黑罩保白字，
    /// 对比不低于原渐变最亮端。
    private func cardColor(_ step: UI2WorkshopStep) -> Color {
        guard colorScheme == .light else {
            // 深色 step.colors 已 mono 中灰阶派生
            return step.colors.last ?? DesignTokens.card
        }
        // 浅暖卡 mono 换近白中性卡 EDEDED
        return DesignTokens.neutralized(
            hex: 0xF7F1E8, monoHex: 0xEDEDED)
    }

    private func stepSummary(_ step: UI2WorkshopStep) -> String {
        switch step {
        case .song:
            return effectiveTrack.map {
                library.displayTitle(for: $0)
            } ?? (library.isLoading
                  ? "正在加载曲库…"
                  : "曲库是空的，先导入 MIDI")
        case .syntax:
            return session.commandStyle.label
        case .voices:
            if let song = session.song {
                return "\(song.channels.count) 个声部"
                    + (session.layerEnabled ? " · 叠加开" : "")
                    + (mixerApplies ? " · 混音带入" : "")
            }
            return isParsing ? "解析中…" : "选曲后解析声部"
        case .layout:
            let kind = session.layout.label
            if let estimate = session.estimate {
                return "\(kind) · 占地 \(estimate.sizeX)×"
                    + "\(estimate.sizeZ) · 塔高 \(estimate.sizeY)"
            }
            return "\(kind) · 边长 \(session.side)"
        case .simulator:
            if let preview = session.preview {
                return "塔 \(preview.sizeX)×\(preview.sizeZ) · "
                    + "\(preview.blocks.count.formatted()) 块，与导出一一对应"
            }
            return "选曲解析后生成塔形"
        case .functionInject:
            if session.isExporting {
                return "函数注入中 \(Int(session.exportProgress * 100))%"
            }
            switch method {
            case .functionMulti:
                return batchSelectedTracks.count >= 2
                    ? "已勾选 \(batchSelectedTracks.count) 首 · 批量 · 约 "
                        + "\(batchTotalFiles) 个文件"
                    : "01 勾选 2 首以上自动批量"
            case .functionPack:
                return "只导出 .mcpack · 不注入"
            case .archiveMusic:
                return "存档已有音乐 · 转换注入副本"
            default:
                return batchSelectedTracks.count == 1
                    ? "已勾选 1 首 · 单首注入"
                    : "注入存档副本 · /function 播放"
            }
        case .export:
            return method.title
        }
    }

    @ViewBuilder
    private func stepContent(_ step: UI2WorkshopStep) -> some View {
        switch step {
        case .song: songContent
        case .syntax: syntaxContent
        case .voices: voicesContent
        case .layout: layoutContent
        case .simulator: simulatorContent
        case .functionInject: functionInjectContent
        case .export: exportContent
        }
    }

    // MARK: 01 选曲

    /// 曲目色块（按 id 确定性取色，不冒充封面图）
    private func trackBadge(_ track: CoreTrack) -> some View {
        // 深棕色块 mono 同明度转中灰，非 mono 原样
        let palette: [Color] = [
            DesignTokens.neutralized(hex: 0x4A3226,
                                     monoHex: 0x4A4A4A),
            DesignTokens.neutralized(hex: 0x54402A,
                                     monoHex: 0x545454),
            DesignTokens.neutralized(hex: 0x3E3428,
                                     monoHex: 0x3E3E3E),
            DesignTokens.neutralized(hex: 0x46362B,
                                     monoHex: 0x464646),
            DesignTokens.neutralized(hex: 0x503A2C,
                                     monoHex: 0x505050),
            DesignTokens.neutralized(hex: 0x5A3A28,
                                     monoHex: 0x5A5A5A),
        ]
        let seed = track.id.unicodeScalars
            .reduce(0) { $0 + Int($1.value) }
        return RoundedRectangle(cornerRadius: DesignTokens.smallCardRadius, style: .continuous)
            .fill(palette[seed % palette.count])
            .overlay(
                Image(systemName: "music.note")
                    .font(.system(size: 17, weight: .semibold))
                    // 色块恒深棕：图标恒暖白（浅色 onCard
                    // 是深墨，黑音符压深棕仅 1.3:1 黑配黑）
                    .foregroundStyle(DesignTokens.neutralized(
                        hex: 0xF5F0E9, monoHex: 0xF2F2F2)))
            .frame(width: 44, height: 44)
    }

    /// 选曲列表封顶：全库数百首全量建行展开即卡；
    /// 已选曲恒在列，其余取前 80（跟随当前播放
    /// 不受限，曲库页选播后再回来跟随即可）。
    private var batchSelectedIDs: Set<String> {
        // 只验已选 id 是否还在库（track(id:) 走字典
        // O(1)/个）：旧版每次取用都新建全库 id 集
        // O(N) 求交，本属性在列表每行/计数多处取用，
        // N=500、可见 20 行即每帧 40 次全集重建。
        Set(batchIDsRaw.split(separator: "\n").map(String.init)
            .filter { library.track(id: $0) != nil })
    }
    private func setBatchSelected(_ ids: Set<String>) {
        batchIDsRaw = library.tracks.map(\.id)
            .filter { ids.contains($0) }
            .joined(separator: "\n")
    }
    private var batchSelectedTracks: [CoreTrack] {
        // 先落本地集再过滤：旧版闭包内逐元素取
        // batchSelectedIDs，每首歌重建一遍已选集，
        // 一次取用 O(N×已选)；本属性 body 内多处取用。
        let ids = batchSelectedIDs
        return library.tracks.filter { ids.contains($0.id) }
    }
    private func batchTitle(_ track: CoreTrack) -> String {
        let edited = batchTitleEdits[track.id]?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return edited?.isEmpty == false
            ? edited! : library.displayTitle(for: track)
    }
    private func batchCommand(_ track: CoreTrack) -> String {
        batchCommandEdits[track.id]
            ?? TrackCommandStore.get(track.id)
            ?? WCMcFolder.functionName(
                outputName: batchTitle(track))
    }
    private func batchIsCustomCommand(
        _ track: CoreTrack
    ) -> Bool {
        // 已清空（""）不算自定义：生成时用
        // 默认函数名，输入框保持空不回填
        (batchCommandEdits[track.id] != nil
            || TrackCommandStore.get(track.id) != nil)
            && !batchCommand(track)
                .trimmingCharacters(
                    in: .whitespacesAndNewlines)
                .isEmpty
    }
    private func batchCommandCleared(
        _ track: CoreTrack
    ) -> Bool {
        (batchCommandEdits[track.id] != nil
            || TrackCommandStore.get(track.id) != nil)
            && batchCommand(track)
                .trimmingCharacters(
                    in: .whitespacesAndNewlines)
                .isEmpty
    }
    private func batchSplit(
        _ track: CoreTrack
    ) -> WCMcFolder.SplitEstimate {
        // 批量注入核心 cap 下限 4000，估算同口径
        WCMcFolder.splitEstimate(
            noteCount: track.noteCount,
            durationTicks: Int(track.duration * 20),
            bucketLineCap: max(session.bucketLineCap,
                               4000))
    }
    /// 合并单包总文件数：Σ(每首桶数+2)+共用 4
    private var batchTotalFiles: Int {
        let tracks = batchSelectedTracks
        guard !tracks.isEmpty else { return 0 }
        return tracks.reduce(0) {
            $0 + batchSplit($1).bucketCount + 2
        } + 4
    }
    private var batchWarning: String? {
        // 曲名重复点名
        var seenTitles: Set<String> = []
        for track in batchSelectedTracks {
            let title = batchTitle(track)
            if seenTitles.contains(title) {
                return "《\(title)》曲名重复："
                    + "批量里已有另一首同名，改个曲名再生成。"
            }
            seenTitles.insert(title)
        }
        // 保留名点名（核心后缀规则之外的整名保留）
        let reserved: Set<String> = [
            "tick", "stop", "sched", "play",
            "minecraft", "function", "help", "reload",
        ]
        for track in batchSelectedTracks
        where batchIsCustomCommand(track) {
            let name = batchCommand(track)
                .trimmingCharacters(
                    in: .whitespacesAndNewlines)
            if reserved.contains(name)
                || name.hasSuffix("_tick")
                || name.hasSuffix("_stop")
                || name.hasSuffix("_sched") {
                return "《\(batchTitle(track))》"
                    + "指令名是保留名：/function \(name) "
                    + "不能用，改个名字再生成。"
            }
        }
        for track in batchSelectedTracks {
            if let error = batchDuplicateError(track) {
                return "《\(batchTitle(track))》\(error)"
            }
        }
        for track in batchSelectedTracks
        where batchIsCustomCommand(track) {
            if let error = WCMcFolder
                .customCommandNameError(batchCommand(track)) {
                return "《\(batchTitle(track))》\(error)"
            }
        }
        if batchTotalFiles > 150 {
            return "总文件数 \(batchTotalFiles) 个偏多："
                + "第一次进游戏加载会很慢（几百个文件"
                + "可能卡在加载）。建议减少勾选，或把"
                + "每桶行数调大减少文件。"
        }
        if batchTotalFiles > 60 {
            return "总文件数 \(batchTotalFiles) 个："
                + "第一次进游戏加载会变慢，文件越多"
                + "越慢；可调大每桶行数减少文件。"
        }
        return nil
    }

    /// 选曲列表：搜索过滤全库，显示封顶 80；
    /// 已选曲恒在列（无搜索时）。
    private var songListTracks: [CoreTrack] {
        let query = batchSearch.trimmingCharacters(
            in: .whitespacesAndNewlines).lowercased()
        var list: [CoreTrack]
        if query.isEmpty {
            list = Array(library.tracks.prefix(80))
            if !selectedTrackID.isEmpty,
               !list.contains(where: {
                   $0.id == selectedTrackID
               }),
               let selected = library.track(
                   id: selectedTrackID) {
                list.insert(selected, at: 0)
            }
        } else {
            list = Array(library.tracks.filter {
                library.displayTitle(for: $0)
                    .lowercased().contains(query)
                    || $0.id.lowercased().contains(query)
            }.prefix(80))
        }
        return list
    }

    /// 01 勾选控件只在函数/结构方式出现；
    /// 塔/世界单选不显勾选，存档方式不显选曲。
    private var showCheckControls: Bool {
        method == .functionSingle
            || method == .functionMulti
            || method == .functionPack
            || method == .structure
            || method == .towerInject
    }

    private var songContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            if method == .archiveMusic {
                Text("存档已有音乐：去 06 选存档文件，"
                     + "识别里面的歌后转换注入副本。"
                     + "这里不选曲、不勾选。")
                    .scaledFont(size: 13, weight: .semibold, relativeTo: .subheadline)
                    .foregroundStyle(onCard)
            } else if library.tracks.isEmpty {
                Text(library.isLoading
                     ? "正在加载曲库…"
                     : "曲库是空的，先导入 MIDI")
                    .scaledFont(size: 13, relativeTo: .subheadline)
                    .foregroundStyle(onCard(0.75))
            } else {
                Button {
                    selectedTrackID = ""
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: selectedTrackID.isEmpty
                              ? "checkmark.circle.fill" : "play.circle")
                            .foregroundStyle(onCard)
                        Text("跟随当前播放")
                            .scaledFont(size: 14, weight: .semibold, relativeTo: .body)
                            .foregroundStyle(onCard)
                        Spacer()
                    }
                    .padding(.horizontal, 12)
                    .frame(minHeight: 60)
                    .background(onCardFill(
                        selectedTrackID.isEmpty ? 0.20 : 0.08),
                        in: RoundedRectangle(cornerRadius: DesignTokens.smallCardRadius,
                                             style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressScaleButtonStyle())
                // 01 多选：搜索过滤 + 全选/反选 + 已选数，
                // 只在函数/结构方式出现。
              if showCheckControls {
                GlassSearchField(
                    query: $batchSearch,
                    placeholder: "搜索歌曲",
                    ink: onCard,
                    inkSecondary: onCard(0.7))
                HStack(spacing: 10) {
                    Text("已选 \(batchSelectedIDs.count) 首"
                         + (method == .structure
                            ? "（勾多首结构自动批量）"
                            : "（勾1首单注入 · 勾多首批量）"))
                        .scaledFont(size: 13, weight: .bold, relativeTo: .subheadline)
                        .foregroundStyle(onCard)
                    Spacer()
                    Button("全选当前列表") {
                        setBatchSelected(
                            batchSelectedIDs.union(
                                songListTracks.map(\.id)))
                    }
                    .scaledFont(size: 13, weight: .bold, relativeTo: .subheadline)
                    .foregroundStyle(onCard)
                    .textButtonHitTarget()
                    .disabled(session.isExporting
                        || batchPreparing)
                    .opacity(session.isExporting
                        || batchPreparing ? 0.5 : 1)
                    Button("反选当前列表") {
                        var ids = batchSelectedIDs
                        for track in songListTracks {
                            if ids.contains(track.id) {
                                ids.remove(track.id)
                            } else {
                                ids.insert(track.id)
                            }
                        }
                        setBatchSelected(ids)
                    }
                    .scaledFont(size: 13, weight: .bold, relativeTo: .subheadline)
                    .foregroundStyle(onCard)
                    .textButtonHitTarget()
                    .disabled(session.isExporting
                        || batchPreparing)
                    .opacity(session.isExporting
                        || batchPreparing ? 0.5 : 1)
                    if !batchSelectedIDs.isEmpty {
                        Button("清空") {
                            setBatchSelected([])
                        }
                        .scaledFont(size: 13, weight: .bold, relativeTo: .subheadline)
                        .foregroundStyle(onCard(0.8))
                        .textButtonHitTarget()
                        .disabled(session.isExporting
                            || batchPreparing)
                        .opacity(session.isExporting
                            || batchPreparing ? 0.5 : 1)
                    }
                }
              }
                if songListTracks.isEmpty {
                    Text("没有匹配「\(batchSearch)」的歌")
                        .scaledFont(size: 12, relativeTo: .footnote)
                        .foregroundStyle(onCard(0.7))
                }
                // LazyVStack：80 行只建可见行，
                // 不再展开选曲整表建行卡顿
                LazyVStack(alignment: .leading, spacing: 10) {
                // 已选集整表只算一次：旧版每行取两次
                // batchSelectedIDs（逐行 split+建集）
                let batchIDs: Set<String> = batchSelectedIDs
                ForEach(songListTracks) { track in
                    // 标题每行只格式化一次（旧版无障碍/
                    // 标题/副标题各算一遍，共 3 遍/行）
                    let rowTitle: String =
                        library.displayTitle(for: track)
                    HStack(spacing: 10) {
                    if showCheckControls {
                    Button {
                        var ids = batchSelectedIDs
                        if ids.contains(track.id) {
                            ids.remove(track.id)
                        } else {
                            ids.insert(track.id)
                        }
                        setBatchSelected(ids)
                    } label: {
                        Image(systemName:
                            batchIDs.contains(track.id)
                            ? "checkmark.square.fill" : "square")
                            .font(.system(size: 22,
                                          weight: .semibold))
                            .foregroundStyle(onCard)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PressScaleButtonStyle())
                    .accessibilityLabel(
                        "勾选\(rowTitle)"
                        + "用于批量注入或批量结构导出")
                    .accessibilityAddTraits(
                        batchIDs.contains(track.id)
                        ? .isSelected : [])
                    // 导出中改勾选/选曲会静默取消导出
                    // 或触发方式切换（夜审P1）
                    .disabled(session.isExporting
                              || batchPreparing)
                    }
                    Button {
                        selectedTrackID = track.id
                    } label: {
                        HStack(spacing: 10) {
                            trackBadge(track)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(rowTitle)
                                    .scaledFont(size: 14, weight: .semibold, relativeTo: .body)
                                    .foregroundStyle(onCard)
                                    .lineLimit(1)
                                Text(track.subtitle(displayTitle: rowTitle))
                                    .truncationMode(.middle)
                                    .scaledFont(size: 11, relativeTo: .caption)
                                    .foregroundStyle(
                                        onCard(0.6))
                                    .lineLimit(1)
                            }
                            Spacer()
                            if effectiveTrack?.id == track.id {
                                Image(systemName: selectedTrackID.isEmpty
                                      ? "play.fill" : "checkmark")
                                    .font(.system(size: 13, weight: .bold))
                                    .foregroundStyle(onCard)
                            }
                        }
                        .padding(8)
                        .background(onCardFill(
                            effectiveTrack?.id == track.id
                                ? 0.16 : 0.05),
                            in: RoundedRectangle(cornerRadius: DesignTokens.smallCardRadius,
                                                 style: .continuous))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PressScaleButtonStyle())
                    .disabled(session.isExporting
                              || batchPreparing)
                    }
                }
                }
            }
            if library.tracks.count > 80
                && batchSearch.isEmpty {
                Text("曲库共 \(library.tracks.count) 首，这里只列前 "
                     + "80 首（已选曲恒在列）；其余先在曲库"
                     + "播放，再用「跟随当前播放」选它。")
                    .scaledFont(size: 12, relativeTo: .footnote)
                    .foregroundStyle(onCard(0.65))
            }
            if isParsing {
                Label("正在解析 MIDI…", systemImage: "hourglass")
                    .scaledFont(size: 12, relativeTo: .footnote)
                    .foregroundStyle(onCard(0.75))
            } else if let parseError {
                Text(parseError)
                    .scaledFont(size: 12, relativeTo: .footnote)
                    .foregroundStyle(canvasError)
                Button("重新解析") { loadEffective(force: true) }
                    .scaledFont(size: 13, weight: .bold, relativeTo: .subheadline)
                    .foregroundStyle(onCard)
                    .textButtonHitTarget()
                    .buttonStyle(PressScaleButtonStyle())
            } else if let song = session.song {
                Text("\(song.channels.count) 个声部 · "
                     + "\(song.notes.count.formatted()) 个音符")
                    .scaledFont(size: 12, relativeTo: .footnote)
                    .foregroundStyle(onCard(0.7))
                if song.bendEventCount > 0 {
                    // 弯音明示：播放有滑音，导出/注入
                    // 命令只有固定音高，滑音带不走
                    Text("这首歌有 \(song.bendEventCount) 处"
                         + "弯音（滑音），导出/注入后滑音"
                         + "不会保留，音高按原音符走")
                        .scaledFont(size: 12, relativeTo: .footnote)
                        .foregroundStyle(canvasWarning)
                }
            }
        }
    }

    // MARK: 02 语法（三档不强制）

    private var syntaxContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(WCCommandStyle.allCases) { style in
                Button {
                    withAnimation(UI2Motion.resolve(
                        reduceMotion: reduceMotion,
                        .snappy(duration: 0.22))) {
                        session.commandStyle = style
                    }
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: session.commandStyle == style
                              ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 18))
                            .foregroundStyle(onCard)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(style.label)
                                .scaledFont(size: 15, weight: .bold, relativeTo: .body)
                                .foregroundStyle(onCard)
                            // SE 窄宽命令样例换行不截断
                            Text(syntaxSnippet(style))
                                .scaledFont(size: 11, design: .monospaced, relativeTo: .caption)
                                .foregroundStyle(onCard(0.6))
                                .lineLimit(2)
                                .fixedSize(horizontal: false,
                                           vertical: true)
                        }
                        Spacer()
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(onCardFill(
                        session.commandStyle == style ? 0.22 : 0.08),
                        in: RoundedRectangle(cornerRadius: DesignTokens.smallCardRadius,
                                             style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: DesignTokens.smallCardRadius,
                                              style: .continuous)
                        .stroke(onCardFill(
                            session.commandStyle == style
                                ? 0.5 : 0.14),
                            lineWidth: 0.5))
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressScaleButtonStyle())
                .accessibilityAddTraits(
                    session.commandStyle == style ? .isSelected : [])
            }
            Text(session.commandStyle.detail)
                .scaledFont(size: 12, relativeTo: .footnote)
                .foregroundStyle(onCard(0.72))
        }
    }

    private func syntaxSnippet(_ style: WCCommandStyle) -> String {
        switch style {
        case .netease: return "execute @a ~ ~<高> ~ playsound …（随音量）"
        case .international:
            return "execute as @a at @s … run playsound …"
        case .follow: return "按导出格式自动建议语法"
        }
    }

    // MARK: 03 声部

    private var voicesContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let song = session.song {
                if song.channels.isEmpty {
                    Text("这首曲目没有可显示的声部"
                         + "（无音符通道），换一首再导出。")
                        .scaledFont(size: 13, relativeTo: .subheadline)
                        .foregroundStyle(onCard(0.75))
                }
                // 声部网格铺满：列数按内宽
                // clamp((innerW+12)/352, 1, 3)，
                // flexible 等分（宽窗 2–3 列，
                // 手机 1 列），不再单列窄排
                let cols = min(3, max(1, Int(
                    (voicesInnerWidth + 12) / 352)))
                LazyVGrid(
                    columns: Array(
                        repeating: GridItem(
                            .flexible(), spacing: 12),
                        count: cols),
                    spacing: 12) {
                    ForEach(song.channels) { channel in
                        channelRow(channel)
                    }
                }
            } else {
                Text(isParsing
                     ? "解析中，完成后逐通道选音色。"
                     : "先在 01 选一首曲目。")
                    .scaledFont(size: 13, relativeTo: .subheadline)
                    .foregroundStyle(onCard(0.75))
            }
            Divider().overlay(onCardFill(0.18))
            Stepper("移调 \(session.transpose > 0 ? "+" : "")"
                    + "\(session.transpose) 半音",
                    value: $session.transpose, in: -12...12)
                .scaledFont(size: 13, weight: .semibold, relativeTo: .subheadline)
                .foregroundStyle(onCard)
                .disabled(mixerApplies)
                .opacity(mixerApplies ? 0.45 : 1)
            Toggle("多音色叠加（非鼓音符再叠一层）",
                   isOn: $session.layerEnabled)
                .scaledFont(size: 13, weight: .semibold, relativeTo: .subheadline)
                .foregroundStyle(onCard)
                .tint(colorScheme == .light ? DesignTokens.accent : DesignTokens.accentOnDark)
            // 叠加 chip 5 等分铺满，不横滑
            HStack(spacing: 8) {
                ForEach([WCSound.harp, .bell, .guitar, .bass, .flute]) {
                    sound in
                    Button {
                        session.layerSound = sound
                    } label: {
                        Text(sound.label)
                            .scaledFont(size: 13, weight: .semibold, relativeTo: .subheadline)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .foregroundStyle(
                                session.layerSound == sound
                                    ? DesignTokens.primaryInk : onCard)
                            .frame(maxWidth: .infinity,
                                   minHeight: 44)
                            .liquidGlassButton(
                                in: Capsule(),
                                tint: session.layerSound
                                    == sound
                                    ? DesignTokens.primaryFill
                                    : onCardFill(0.14))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(PressScaleButtonStyle())
                    .disabled(!session.layerEnabled)
                    .opacity(session.layerEnabled ? 1 : 0.45)
                    .accessibilityAddTraits(
                        session.layerSound == sound
                            ? .isSelected : [])
                }
            }
            Divider().overlay(onCardFill(0.18))
            Toggle("带入混音台设置（静音/独奏/音量/移调）",
                   isOn: Binding(
                    get: { session.applyMixer },
                    set: { on in
                        session.applyMixer = on
                        mixerConfirmedKey = nil
                        if on {
                            if mixerApplies { syncMixerToSession() }
                        } else {
                            restorePreMixer()
                        }
                    }))
                .scaledFont(size: 13, weight: .semibold, relativeTo: .subheadline)
                .foregroundStyle(onCard)
                .tint(colorScheme == .light ? DesignTokens.accent : DesignTokens.accentOnDark)
                .disabled(session.isExporting)
            Text(mixerDetailText)
                .scaledFont(size: 12, relativeTo: .footnote)
                .foregroundStyle(onCard(0.7))
            if mixerApplies, mixerAnomaly {
                Text(mixerWarnText)
                    .scaledFont(size: 12, weight: .semibold, relativeTo: .footnote)
                    .foregroundStyle(canvasError)
            }
        }
        .onGeometryChange(for: CGFloat.self) {
            $0.size.width
        } action: { width in
            if abs(width - voicesInnerWidth) > 1 {
                voicesInnerWidth = width
            }
        }
    }

    private func channelRow(_ channel: WCChannel) -> some View {
        let muted = session.mutedChannels.contains(channel.channel)
        let volume = session.channelVolumes[channel.channel] ?? 1
        let currentSound = session.soundOverrides[
            channel.channel] ?? channel.defaultSound
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("通道 \(channel.channel + 1)")
                        .scaledFont(size: 13, weight: .semibold, relativeTo: .subheadline)
                        .foregroundStyle(onCard)
                        .lineLimit(1)
                    Text("\(channel.noteCount.formatted()) 音符"
                         + (currentSound == .drums
                            ? " · 鼓组" : ""))
                        .scaledFont(size: 11, relativeTo: .caption)
                        .foregroundStyle(onCard(0.6))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                Spacer(minLength: 0)
                Button {
                    session.toggleMute(channel: channel.channel)
                } label: {
                    Image(systemName: muted
                          ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(muted
                                         ? canvasError
                                          : onCard)
                        .frame(width: 44, height: 44)
                        .liquidGlassButton(
                            in: Capsule(),
                            tint: onCardFill(0.12))
                        .contentShape(Capsule())
                }
                .buttonStyle(PressScaleButtonStyle())
                .disabled(mixerApplies)
                .accessibilityLabel(muted ? "取消静音" : "静音")
            }
            // 音色 5 卡等分行（替 Menu）：
            // 竖琴/铃铛/吉他/贝斯/长笛，选中
            // tint 玻璃；鼓通道默认鼓组无卡
            // 选中，点卡才覆盖为该音色
            HStack(spacing: 6) {
                ForEach([WCSound.harp, .bell, .guitar,
                         .bass, .flute]) { sound in
                    let selected = currentSound == sound
                    Button {
                        session.setSound(
                            sound == channel.defaultSound
                                ? nil : sound,
                            channel: channel.channel)
                    } label: {
                        Text(sound.label)
                            .scaledFont(size: 12,
                                        weight: .semibold,
                                        relativeTo: .footnote)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .foregroundStyle(selected
                                ? DesignTokens.primaryInk
                                : onCard)
                            .frame(maxWidth: .infinity,
                                   minHeight: 44)
                            .liquidGlassButton(
                                in: RoundedRectangle(
                                    cornerRadius: DesignTokens
                                        .smallCardRadius,
                                    style: .continuous),
                                tint: selected
                                    ? DesignTokens.primaryFill
                                    : onCardFill(0.14))
                            .contentShape(RoundedRectangle(
                                cornerRadius: DesignTokens
                                    .smallCardRadius,
                                style: .continuous))
                    }
                    .buttonStyle(PressScaleButtonStyle())
                    .disabled(mixerApplies)
                    .accessibilityLabel(
                        "通道\(channel.channel + 1)音色"
                        + sound.label)
                    .accessibilityAddTraits(selected
                                            ? .isSelected
                                            : [])
                }
            }
            HStack(spacing: 8) {
                Text("音量")
                    .scaledFont(size: 11, relativeTo: .caption)
                    .foregroundStyle(onCard(0.6))
                AdaptiveSlider(value: Binding(
                    get: { volume },
                    set: {
                        session.setVolume($0,
                                          channel: channel.channel)
                    }), in: 0...1)
                    .tint(colorScheme == .light ? DesignTokens.accent : DesignTokens.accentOnDark)
                    .controlSize(.small)
                    .frame(minHeight: 44)
                    .disabled(mixerApplies)
                    .accessibilityLabel(
                        "第 \(channel.channel + 1) 通道音量")
                Text("\(Int((volume * 100).rounded()))%")
                    .scaledFont(size: 11, design: .monospaced, relativeTo: .caption)
                    .foregroundStyle(onCard(0.75))
                    .frame(width: 42, alignment: .trailing)
            }
        }
        .padding(10)
        .background(onCardFill(0.08),
                    in: RoundedRectangle(
                        cornerRadius: DesignTokens
                            .smallCardRadius,
                        style: .continuous))
        .opacity(muted ? 0.8 : 1)
    }

    private var mixerAnomaly: Bool {
        !player.mutedChannels.isEmpty
            || !player.soloChannels.isEmpty
            || mixerZeroVolumeCount > 0
            || player.transpose != 0
    }

    private var mixerWarnText: String {
        "⚠ 带入会影响导出：静音 \(player.mutedChannels.count) 轨"
            + " · 独奏 \(player.soloChannels.count) 轨"
            + " · 音量归零 \(mixerZeroVolumeCount) 轨"
            + " · 移调 \(player.transpose) 半音（整首变调）。"
            + "不要就关掉上方开关。"
    }

    private var mixerDetailText: String {
        if effectiveTrack == nil { return "选曲后可带入混音台设置。" }
        if !sameTrackAsPlaying {
            return "混音台设置属于正在播放的曲目，工坊曲目与播放"
                + "曲目一致时才带入。"
        }
        if !session.applyMixer { return "导出不带混音台设置（原曲全声部）。" }
        var parts: [String] = []
        if !player.mutedChannels.isEmpty {
            parts.append("静音 \(player.mutedChannels.count) 轨")
        }
        if !player.soloChannels.isEmpty {
            parts.append("独奏 \(player.soloChannels.count) 轨")
        }
        if player.transpose != 0 {
            parts.append("移调 \(player.transpose > 0 ? "+" : "")"
                         + "\(player.transpose)")
        }
        return parts.isEmpty
            ? "混音台无调整，导出与原曲一致。"
            : "将带入：" + parts.joined(separator: " · ")
    }

    // MARK: 04 布局

    /// 塔坐标预览：自定义显示 XYZ 与占地终点，
    /// 默认显示出生点附近（注入时按存档出生点解析）。
    private var towerOriginPreviewText: String {
        let size = session.estimate.map {
            ($0.sizeX, $0.sizeY, $0.sizeZ)
        }
        if session.towerOriginCustom {
            let x = session.towerX
            let y = session.towerY
            let z = session.towerZ
            if let size {
                return "生成坐标 X \(x) Y \(y) Z \(z)"
                    + "（占地最小角），占地 X \(x).."
                    + "\(x + size.0 - 1)、Y \(y).."
                    + "\(y + size.1 - 1)、Z \(z).."
                    + "\(z + size.2 - 1)。"
            }
            return "生成坐标 X \(x) Y \(y) Z \(z)"
                + "（占地最小角，选曲后显示占地范围）。"
        }
        if let size {
            return "生成坐标：默认出生点附近"
                + "（注入时按存档出生点解析，"
                + "占地 \(size.0)×\(size.1)×\(size.2)）；"
                + "世界导出在出生点 0,10,0 附近。"
        }
        return "生成坐标：默认出生点附近"
            + "（注入时按存档出生点解析）。"
    }

    private func towerCoordField(
        _ label: String, value: Binding<Int>
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .scaledFont(size: 12, weight: .bold, relativeTo: .footnote)
                .foregroundStyle(onCard(0.8))
            TextField(label, value: value,
                      format: .number)
                .keyboardType(.numbersAndPunctuation)
                .scaledFont(size: 15, relativeTo: .body)
                .foregroundStyle(onCard)
                .tint(colorScheme == .light ? DesignTokens.accent : DesignTokens.accentOnDark)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(onCardFill(0.51),
                            in: RoundedRectangle(
                                cornerRadius: DesignTokens.smallCardRadius,
                                style: .continuous))
                .accessibilityLabel("塔生成坐标\(label)")
        }
        .frame(maxWidth: .infinity)
    }

    private var layoutContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                layoutChip(.dense)
                layoutChip(.spiral)
            }
            Text(session.layout == .dense
                 ? "每层填满、层末升格反向，占地小、塔更矮。"
                 : "螺旋上升塔，外观好看；长曲自动放大边长。")
                .scaledFont(size: 12, relativeTo: .footnote)
                .foregroundStyle(onCard(0.7))
            HStack {
                Text(session.autoSide
                     ? "占地边长 自动"
                        + (session.estimate.map {
                            "（当前 \($0.side)×\($0.side)）"
                        } ?? "")
                     : "占地边长 \(session.side)×\(session.side)（手动）")
                    .scaledFont(size: 13, weight: .semibold, relativeTo: .subheadline)
                    .foregroundStyle(onCard)
                Spacer()
                Text("自动")
                    .scaledFont(size: 12, relativeTo: .footnote)
                    .foregroundStyle(onCard(0.7))
                Toggle("自动", isOn: $session.autoSide)
                    .labelsHidden()
                    .tint(colorScheme == .light ? DesignTokens.accent : DesignTokens.accentOnDark)
            }
            AdaptiveSlider(value: Binding(
                get: { Double(session.side) },
                set: { value in
                    session.side = min(2048, max(8,
                        Int((value / 2).rounded()) * 2))
                }),
                   in: 8...256, step: 2)
                .tint(colorScheme == .light ? DesignTokens.accent : DesignTokens.accentOnDark)
                .controlSize(.small)
                .disabled(session.autoSide)
                .accessibilityLabel("塔底边长")
                .opacity(session.autoSide ? 0.35 : 1)
            if session.autoSide {
                Text("自动边长中，关掉「自动」才能手动拖。")
                    .scaledFont(size: 11, relativeTo: .caption)
                    .foregroundStyle(onCard(0.6))
            }
            if let estimate = session.estimate {
                HStack(spacing: 8) {
                    statBox("\(estimate.sizeY) 层", "塔高")
                    statBox("\(estimate.sizeX)×\(estimate.sizeZ)",
                            "占地")
                    statBox("\(estimate.events.formatted())", "音符命令")
                    statBox("\(estimate.blocks.formatted())", "方块总数")
                }
                Text("方块总数 = 音符命令 + 3（启动/停止/复位）。")
                    .scaledFont(size: 11, relativeTo: .caption)
                    .foregroundStyle(onCard(0.6))
                if let limitError = estimate.limitError {
                    Text("⚠ \(limitError)")
                        .scaledFont(size: 12, weight: .semibold, relativeTo: .footnote)
                        .foregroundStyle(canvasError)
                } else if estimate.towerHeightWarning {
                    Text("⚠ 塔高 \(estimate.sizeY) 层接近上限，"
                         + "进游戏注意建筑高度。")
                        .scaledFont(size: 12, weight: .semibold, relativeTo: .footnote)
                        .foregroundStyle(canvasWarning)
                }
            } else if let previewError = session.previewError {
                Text("估算失败：\(previewError)（不是无命令，"
                     + "换布局/边长重试）")
                    .scaledFont(size: 12, relativeTo: .footnote)
                    .foregroundStyle(canvasError)
            } else {
                Text(session.song == nil
                     ? "选曲解析后显示估算" : "估算中…")
                    .scaledFont(size: 12, relativeTo: .footnote)
                    .foregroundStyle(onCard(0.7))
            }
            Divider().overlay(onCardFill(0.18))
            // 塔生成坐标（27.8.27，塔模块内选点）：
            // 默认出生点附近，自定义 XYZ 为占地最小角；
            // 预览显示坐标与占地范围，防盖建筑。
            Toggle("自定义塔生成坐标 XYZ",
                   isOn: $session.towerOriginCustom)
                .scaledFont(size: 13, weight: .semibold, relativeTo: .subheadline)
                .foregroundStyle(onCard)
                .tint(colorScheme == .light ? DesignTokens.accent : DesignTokens.accentOnDark)
            if session.towerOriginCustom {
                HStack(spacing: 8) {
                    towerCoordField("X", value: $session.towerX)
                    towerCoordField("Y", value: $session.towerY)
                    towerCoordField("Z", value: $session.towerZ)
                }
            }
            Text(towerOriginPreviewText)
                .scaledFont(size: 12, relativeTo: .footnote)
                .foregroundStyle(onCard(0.8))
            Text("⚠ 加载/生成前先确认占地范围内没有"
                 + "建筑，避免覆盖。默认坐标在出生点"
                 + "附近（Z 向偏移 4 格，不压出生点）。")
                .scaledFont(size: 11, weight: .semibold, relativeTo: .caption)
                .foregroundStyle(
                    canvasWarning)
            Divider().overlay(onCardFill(0.18))
            // 曲名只在顶部统一面板一处填，不在这里重复
            workshopField(
                label: "结构名（命名空间:名称）",
                placeholder: "mystructure:音乐",
                text: $session.structureName,
                hint: structureNameHint,
                isError: !structureNameValid,
                focus: .structureName)
            Toggle("导出世界时预置隐藏方块到背包",
                   isOn: presetBinding(
                    get: { $0.enabled },
                    set: { preset, value in
                        preset.enabled = value
                    }))
                .scaledFont(size: 13, weight: .semibold, relativeTo: .subheadline)
                .foregroundStyle(onCard)
                .tint(colorScheme == .light ? DesignTokens.accent : DesignTokens.accentOnDark)
            if session.inventoryPreset.enabled {
                blockGrid
                backpackGrid
                HStack(spacing: 10) {
                    Text(session.inventoryPreset.activeItem.map { "\(WCInventoryPreset.label(for: $0.blockId)) 数量 \($0.count)" } ?? "数量")
                        .scaledFont(size: 13, weight: .semibold, relativeTo: .subheadline)
                        .foregroundStyle(onCard)
                    Spacer()
                    countStepper
                }
            }
        }
    }

    /// 结构名校验：空=默认；非空须 命名空间:名称，
    /// 命名空间小写字母/数字/._-，名称可含中文（不含空格与 /）。
    private var structureNameValid: Bool {
        let name = session.structureName
            .trimmingCharacters(in: .whitespaces)
        if name.isEmpty { return true }
        let parts = name.split(separator: ":",
                               omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty,
              !parts[1].isEmpty else { return false }
        let nsOK = parts[0] != "minecraft"
            && parts[0].allSatisfy {
            $0.isLowercase || $0.isNumber
                || "._-".contains($0)
        }
        let nameOK = !parts[1].contains(where: {
            $0.isWhitespace || $0 == "/"
        })
        return nsOK && nameOK
    }
    private var structureNameHint: String {
        structureNameValid
            ? "结构文件里的标识，如 mystructure:音乐"
            : "格式不对：须为 小写命名空间:名称（不能用 minecraft 命名空间，不含空格或 /），如 mystructure:音乐"
    }

    /// 带标签的圆角输入框（深卡面、白字、内边距齐）。
    private func workshopField(
        label: String, placeholder: String,
        text: Binding<String>, hint: String,
        isError: Bool = false, focus: UI2WorkshopField
    ) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label)
                .scaledFont(size: 12, weight: .semibold, relativeTo: .footnote)
                .foregroundStyle(onCard(0.8))
            TextField(placeholder, text: text,
                      prompt: Text(placeholder)
                        .foregroundStyle(onCard(0.75)))
                .scaledFont(size: 15, relativeTo: .body)
                .foregroundStyle(onCard)
                .tint(colorScheme == .light ? DesignTokens.accent : DesignTokens.accentOnDark)
                .autocorrectionDisabled()
                .focused($focusedField, equals: focus)
                .submitLabel(.done)
                .onSubmit { focusedField = nil }
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
                .background(onCardFill(0.51),
                            in: RoundedRectangle(cornerRadius: DesignTokens.smallCardRadius,
                                                 style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: DesignTokens.smallCardRadius,
                                          style: .continuous)
                    .stroke(isError
                            ? canvasError
                            : onCardFill(0.16),
                            lineWidth: isError ? 1 : 0.5))
            Text(hint)
                .scaledFont(size: 11, relativeTo: .caption)
                .foregroundStyle(isError
                                 ? canvasError
                                 : onCard(0.6))
        }
    }

    /// 方块可视化网格：图标+名称，选中强调色描边。
    private var blockGrid: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("预置方块（可多选）")
                    .scaledFont(size: 12, weight: .semibold, relativeTo: .footnote)
                    .foregroundStyle(onCard(0.8))
                Spacer()
                Text("已选 \(session.inventoryPreset.items.count) 种")
                    .scaledFont(size: 11, relativeTo: .caption)
                    .foregroundStyle(onCard(0.6))
            }
            LazyVGrid(columns: [
                GridItem(.adaptive(minimum: 66, maximum: 96), spacing: 8)
            ], spacing: 8) {
                ForEach(WCInventoryPreset.hiddenBlocks) { block in
                    let selected =
                        session.inventoryPreset.isSelected(block.id)
                    let item = session.inventoryPreset.items
                        .first { $0.blockId == block.id }
                    Button {
                        var preset = session.inventoryPreset
                        preset.toggle(blockId: block.id)
                        session.inventoryPreset = preset.validated()
                    } label: {
                        VStack(spacing: 4) {
                            Image(systemName: blockIcon(block.id))
                                .font(.system(size: 18,
                                              weight: .semibold))
                                .foregroundStyle(selected
                                                 ? DesignTokens.primaryInk : onCard)
                            Text(block.label)
                                .scaledFont(size: 10, weight: .semibold, relativeTo: .caption)
                                // 选中底 primaryFill 双态反转
                                // （浅 2D2520/深白），字须同源
                                // primaryInk；旧写死 .black 浅色
                                // 黑压深棕仅 1.4:1（黑配黑）
                                .foregroundStyle(selected
                                                 ? DesignTokens.primaryInk
                                                 : onCard(0.85))
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                        }
                        .padding(.top, item == nil ? 0 : 10)
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: 66)
                        .overlay(alignment: .topTrailing) {
                            if let item {
                                Text("格\(item.slot)")
                                    .scaledFont(size: 9, weight: .bold, design: .monospaced, relativeTo: .caption)
                                    .foregroundStyle(DesignTokens.primaryInk)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(colorScheme == .light ? DesignTokens.accent : DesignTokens.accentOnDark,
                                                in: Capsule())
                                    .padding(4)
                            }
                        }
                        .liquidGlassButton(
                            in: RoundedRectangle(
                                cornerRadius: 12,
                                style: .continuous),
                            tint: selected
                                ? DesignTokens.primaryFill
                                : onCardFill(0.51))
                        .overlay(RoundedRectangle(
                            cornerRadius: 12, style: .continuous)
                            .stroke(selected
                                    ? colorScheme == .light ? DesignTokens.accent : DesignTokens.accentOnDark
                                    : onCardFill(0.14),
                                    lineWidth: selected ? 1.5 : 0.5))
                        .contentShape(RoundedRectangle(
                            cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(PressScaleButtonStyle())
                    .accessibilityAddTraits(selected
                                           ? .isSelected : [])
                }
            }
        }
    }

    private func blockIcon(_ id: String) -> String {
        switch id {
        case "minecraft:command_block": return "command"
        case "minecraft:chain_command_block": return "link"
        case "minecraft:repeating_command_block":
            return "arrow.triangle.2.circlepath"
        case "minecraft:barrier": return "nosign"
        case "minecraft:light_block": return "lightbulb.fill"
        case "minecraft:structure_void": return "square.dashed"
        case "minecraft:deny": return "xmark.octagon.fill"
        case "minecraft:allow": return "checkmark.seal.fill"
        case "minecraft:border_block": return "square.inset.filled"
        default: return "cube.fill"
        }
    }

    /// 背包 36 格可视化：9 列 × 4 行，底行 0-8 快捷栏，
    /// 点格选中（与游戏背包同排布口径）。
    private var backpackGrid: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(session.inventoryPreset.activeItem.map {
                    "编辑：\(WCInventoryPreset.label(for: $0.blockId))"
                        + " · 格 \($0.slot)"
                } ?? "未选方块")
                    .scaledFont(size: 12, weight: .semibold, relativeTo: .footnote)
                    .foregroundStyle(onCard(0.8))
                Spacer()
                Text("点空格移动编辑项")
                    .scaledFont(size: 11, relativeTo: .caption)
                    .foregroundStyle(onCard(0.6))
            }
            // 背包格限宽 420：宽窗格不再涨到 139，
            // 手机卡内宽不变
            LazyVGrid(columns: Array(
                repeating: GridItem(.flexible(), spacing: 5),
                count: 9), spacing: 5) {
                ForEach(Array(9..<36) + Array(0..<9),
                        id: \.self) { slot in
                    let occupant =
                        session.inventoryPreset.item(atSlot: slot)
                    let selected = occupant != nil
                    let isActive = occupant?.blockId
                        == session.inventoryPreset.activeBlockId
                    let slotStroke: Color = isActive
                        ? (colorScheme == .light
                            ? DesignTokens.accent
                            : DesignTokens.accentOnDark)
                        : (slot < 9
                            ? onCardFill(0.4) : onCardFill(0.14))
                    let slotLineWidth: CGFloat = isActive
                        ? 2 : (slot < 9 ? 1 : 0.5)
                    Button {
                        var preset = session.inventoryPreset
                        preset.tapSlot(slot)
                        session.inventoryPreset = preset.validated()
                    } label: {
                        ZStack {
                            // 背包格约 29pt，圆角 16 近圆；
                            // 指定圆角 8 保方格感
                            RoundedRectangle(cornerRadius: 8,
                                             style: .continuous)
                                .fill(selected ? DesignTokens.primaryFill
                                      : onCardFill(0.51))
                            if let occupant {
                                Image(systemName: blockIcon(
                                    occupant.blockId))
                                    .font(.system(size: 13,
                                                  weight: .bold))
                                    .foregroundStyle(DesignTokens.primaryInk)
                            } else {
                                Text("\(slot)")
                                    .scaledFont(size: 9, design: .monospaced, relativeTo: .caption)
                                    .foregroundStyle(
                                        onCard(0.45))
                            }
                        }
                        .aspectRatio(1, contentMode: .fit)
                        .overlay(RoundedRectangle(
                            cornerRadius: 8, style: .continuous)
                            .stroke(slotStroke,
                                    lineWidth: slotLineWidth))
                        .contentShape(RoundedRectangle(
                            cornerRadius: 8, style: .continuous))
                    }
                    .buttonStyle(PressScaleButtonStyle())
                    .accessibilityLabel("背包格 \(slot)")
                    .accessibilityAddTraits(selected
                                           ? .isSelected : [])
                }
            }
            .frame(maxWidth: 420, alignment: .leading)
            Text("底行 0-8 为快捷栏（描边更亮）。")
                .scaledFont(size: 11, relativeTo: .caption)
                .foregroundStyle(onCard(0.6))
        }
    }

    /// 数量步进：到界禁用变淡，不假装可点。
    private var countStepper: some View {
        let activeCount = session.inventoryPreset.activeItem?.count
        return HStack(spacing: 0) {
            stepperButton("minus", label: "背包数量减少",
                          disabled: activeCount.map { $0 <= 1 } ?? true) {
                var preset = session.inventoryPreset
                preset.setActiveCount(
                    (preset.activeItem?.count ?? 1) - 1)
                session.inventoryPreset = preset.validated()
            }
            Divider().frame(height: 20)
                .overlay(onCardFill(0.2))
            stepperButton("plus", label: "背包数量增加",
                          disabled: activeCount.map { $0 >= 64 } ?? true) {
                var preset = session.inventoryPreset
                preset.setActiveCount(
                    (preset.activeItem?.count ?? 1) + 1)
                session.inventoryPreset = preset.validated()
            }
        }
        .background(onCardFill(0.51), in: Capsule())
        .overlay(Capsule().stroke(onCardFill(0.14),
                                  lineWidth: 0.5))
    }

    private func stepperButton(
        _ icon: String, label: String, disabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(onCard)
                .frame(width: 46, height: 34)
                .contentShape(Capsule())
                // 视觉 34 高，命中扩到 44
                .expandedTouchTarget(vertical: 5)
        }
        .buttonStyle(PressScaleButtonStyle())
        .disabled(disabled)
        .opacity(disabled ? 0.3 : 1)
        .accessibilityLabel(label)
    }

    /// 背包预置绑定：改任一字段都整份写回 session，
    /// 触发估算/预览刷新（直接改字段不触发 didSet）。
    private func presetBinding<T>(
        get: @escaping (WCInventoryPreset) -> T,
        set: @escaping (inout WCInventoryPreset, T) -> Void
    ) -> Binding<T> {
        Binding(
            get: { get(session.inventoryPreset) },
            set: { value in
                var preset = session.inventoryPreset
                set(&preset, value)
                session.inventoryPreset = preset.validated()
            })
    }

    private func layoutChip(_ kind: WCLayout) -> some View {
        let selected = session.layout == kind
        return Button {
            withAnimation(UI2Motion.resolve(
                reduceMotion: reduceMotion,
                .snappy(duration: 0.22))) {
                session.layout = kind
            }
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                layoutDiagram(kind)
                    .frame(minHeight: 54)
                HStack(spacing: 6) {
                    Text(kind.label)
                        .scaledFont(size: 14, weight: .bold, relativeTo: .body)
                        .foregroundStyle(selected ? DesignTokens.primaryInk : onCard)
                    Spacer()
                    if selected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 15))
                            .foregroundStyle(DesignTokens.primaryInk)
                    }
                }
                Text(kind == .dense
                     ? "逐层填满 · 占地小"
                     : "螺旋上升 · 外观好看")
                    .scaledFont(size: 11, relativeTo: .caption)
                    .foregroundStyle(selected
                                     ? DesignTokens.primaryInk.opacity(0.6)
                                     : onCard(0.65))
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .liquidGlassButton(
                in: RoundedRectangle(
                    cornerRadius: DesignTokens
                        .smallCardRadius,
                    style: .continuous),
                tint: selected
                    ? DesignTokens.primaryFill
                    : onCardFill(0.12))
            .overlay(RoundedRectangle(cornerRadius: DesignTokens.smallCardRadius,
                                      style: .continuous)
                .stroke(onCardFill(selected ? 0 : 0.16),
                        lineWidth: 0.5))
            .contentShape(RoundedRectangle(cornerRadius: DesignTokens.smallCardRadius,
                                           style: .continuous))
        }
        .buttonStyle(PressScaleButtonStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// 布局示意：dense 满铺网格 / spiral 螺旋点阵，
    /// 颜色随选中态反转保对比。
    private func layoutDiagram(_ kind: WCLayout) -> some View {
        let selected = session.layout == kind
        let ink = selected ? DesignTokens.primaryInk : onCard
        return Canvas { ctx, size in
            if kind == .dense {
                let cols = 8, rows = 4
                let cw = size.width / CGFloat(cols)
                let ch = size.height / CGFloat(rows)
                for r in 0..<rows {
                    for c in 0..<cols {
                        let rect = CGRect(
                            x: CGFloat(c) * cw + 1.5,
                            y: CGFloat(r) * ch + 1.5,
                            width: cw - 3, height: ch - 3)
                        ctx.fill(Path(roundedRect: rect,
                                      cornerRadius: 3),
                                 with: .color(ink.opacity(
                                    0.25 + 0.55 * Double(r)
                                        / Double(rows))))
                    }
                }
            } else {
                let cx = size.width / 2, cy = size.height / 2
                for i in 0..<42 {
                    let t = Double(i) / 41
                    let ang = t * .pi * 5
                    let rad = 4 + t * min(cx, cy) * 0.92
                    let x = cx + CGFloat(cos(ang)) * rad
                    let y = cy + CGFloat(sin(ang)) * rad * 0.72
                    let d: CGFloat = 3 + CGFloat(t) * 5
                    ctx.fill(Path(ellipseIn: CGRect(
                        x: x - d / 2, y: y - d / 2,
                        width: d, height: d)),
                             with: .color(ink.opacity(0.3 + 0.6 * t)))
                }
            }
        }
        .accessibilityHidden(true)
    }

    private func statBox(_ value: String, _ label: String) -> some View {
        VStack(spacing: 2) {
            Text(value)
                .scaledFont(size: 15, weight: .bold, design: .monospaced, relativeTo: .body)
                .foregroundStyle(onCard)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(label)
                .scaledFont(size: 10, relativeTo: .caption)
                .foregroundStyle(onCard(0.55))
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 9)
        .background(onCardFill(0.51),
                    in: RoundedRectangle(cornerRadius: DesignTokens.smallCardRadius,
                                         style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: DesignTokens.smallCardRadius,
                                  style: .continuous)
            .stroke(onCardFill(0.14), lineWidth: 0.5))
    }

    // MARK: 05 模拟器（等距 + 3D，只渲染表面）

    private var simulatorContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            WorkshopTowerPreview(
                estimate: session.estimate,
                preview: session.preview,
                side: session.preview?.sizeX
                    ?? session.estimate?.sizeX ?? session.side,
                layout: session.layout,
                layerEnabled: session.layerEnabled,
                pal: Palette(isDark: colorScheme == .dark))
            if !session.commandPreview.isEmpty {
                Text(commandSampleTitle)
                    .scaledFont(size: 12, weight: .semibold, relativeTo: .footnote)
                    .foregroundStyle(onCard(0.8))
                ForEach(session.commandPreview, id: \.self) { command in
                    Text(command)
                        .scaledFont(size: 10.5, design: .monospaced, relativeTo: .caption)
                        .foregroundStyle(onCard(0.85))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(onCardFill(0.64),
                                    in: RoundedRectangle(cornerRadius: DesignTokens.smallCardRadius,
                                                         style: .continuous))
                }
            }
            Picker("模拟器预览", selection: $simulatorMode) {
                Text("等距模拟").tag(0)
                Text("3D 模拟").tag(1)
            }
            .pickerStyle(.segmented)
            if simulatorMode == 0 {
                McSimulatorModule(preview: session.preview,
                                  resetKey: resetKey,
                                  pal: Palette(isDark: colorScheme == .dark),
                                  entranceIndex: 4)
            } else {
                McSimulator3DModule(preview: session.preview,
                                    resetKey: resetKey,
                                    pal: Palette(isDark: colorScheme == .dark),
                                    entranceIndex: 5)
            }
        }
    }

    private var commandSampleTitle: String {
        let label = session.commandStyle
            .resolve(suggested: .netease).label
        return "命令样例（\(label)）"
    }


    // MARK: 06 多选批量（与单选严格隔离）

    private var batchContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("多首批量函数注入：已勾选 "
                 + "\(batchSelectedTracks.count) 首，"
                 + "合并成一个行为包注入同一份存档副本，"
                 + "共用调度；每首曲名与指令名在下方"
                 + "逐首改。声部/移调按原曲，"
                 + "不带当前混音。")
                .scaledFont(size: 12, relativeTo: .footnote)
                .foregroundStyle(onCard(0.8))
            if batchSelectedTracks.count < 2 {
                Text("已勾选 \(batchSelectedTracks.count) 首，"
                     + "批量至少勾选 2 首。去 01 勾选，"
                     + "可搜索、全选、反选；勾回 1 首"
                     + "自动切单首注入。")
                    .scaledFont(size: 13, weight: .semibold, relativeTo: .subheadline)
                    .foregroundStyle(onCard)
                Button("去 01 勾选") {
                    withAnimation(UI2Motion.resolve(
                        reduceMotion: reduceMotion,
                        .snappy(duration: 0.3))) {
                        stepRaw = UI2WorkshopStep.song.rawValue
                    }
                }
                .scaledFont(size: 14, weight: .bold, relativeTo: .body)
                .foregroundStyle(onCard)
                .textButtonHitTarget()
                .buttonStyle(PressScaleButtonStyle())
            } else {
                HStack {
                    Text("已选 \(batchSelectedTracks.count) 首")
                        .scaledFont(size: 14, weight: .bold, relativeTo: .body)
                        .foregroundStyle(onCard)
                    Spacer()
                    Text("共约 \(batchTotalFiles) 个文件")
                        .scaledFont(size: 14, weight: .bold, relativeTo: .body)
                        .foregroundStyle(onCard)
                }
                if let batchWarning {
                    Text(batchWarning)
                        .scaledFont(size: 12, weight: .semibold, relativeTo: .footnote)
                        .foregroundStyle(
                            canvasWarning)
                }
                // 拆分三档智能卡（总音数+最长时长
                // 口径同单首），滑杆+chips退场
                SplitModePicker(
                    session: session,
                    noteCount: batchSelectedTracks
                        .reduce(0) { $0 + $1.noteCount },
                    durationTicks: batchSelectedTracks
                        .map { Int($0.duration * 20) }
                        .max() ?? 0,
                    foreground: onCard,
                    secondary: onCard(0.8),
                    unselectedTint: onCardFill(0.14))
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(batchSelectedTracks) { track in
                        batchRow(track)
                    }
                }
                if session.isExporting || batchPreparing {
                    AdaptiveProgressView(
                        value: session.exportProgress)
                        .tint(onCard)
                    Text(batchPreparing
                         ? "正在解析勾选的歌…"
                         : session.exportStage)
                        .scaledFont(size: 12, relativeTo: .footnote)
                        .foregroundStyle(onCard(0.8))
                }
                Button {
                    startBatchInject()
                } label: {
                    Label(
                        batchPreparing
                        ? "解析中…"
                        : "批量函数注入 \(batchSelectedTracks.count) 首到存档",
                        systemImage: "archivebox.fill")
                        .scaledFont(size: 16, weight: .bold, relativeTo: .body)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .foregroundStyle(DesignTokens.primaryInk)
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: 54)
                        .background(DesignTokens.primaryFill,
                                    in: RoundedRectangle(
                                        cornerRadius: DesignTokens.smallCardRadius,
                                        style: .continuous))
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressScaleButtonStyle())
                .disabled(session.isExporting
                          || batchPreparing
                          || batchWarning?.contains("重名") == true
                          || batchWarning?.contains("保留名") == true
                          || batchWarning?.contains("曲名重复") == true
                          || batchWarning?.contains("指令名") == true
                              && batchWarning?.contains("文件") != true)
                .opacity(session.isExporting || batchPreparing
                         ? 0.5 : 1)
                Text("点按钮选一个存档 → 自动把勾选的歌"
                     + "全部注入生成一份副本，原存档不动。"
                     + "进世界分别输入每首的 /function "
                     + "指令名播放。")
                    .scaledFont(size: 12, relativeTo: .footnote)
                    .foregroundStyle(onCard(0.75))
            }
            statusLine
            // 批量完成卡此前无挂载点：分享取消后
            // 无再次分享入口只能整批重跑（夜审P1）
            doneCardArea
        }
    }

    private func batchRow(
        _ track: CoreTrack
    ) -> some View {
        let split = batchSplit(track)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button {
                    var ids = batchSelectedIDs
                    ids.remove(track.id)
                    setBatchSelected(ids)
                } label: {
                    Image(systemName: "checkmark.square.fill")
                        .font(.system(size: 20,
                                      weight: .semibold))
                        .foregroundStyle(onCard)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressScaleButtonStyle())
                .accessibilityLabel(
                    "取消勾选\(batchTitle(track))")
                VStack(alignment: .leading, spacing: 1) {
                    Text(batchTitle(track))
                        .scaledFont(size: 14, weight: .semibold, relativeTo: .body)
                        .foregroundStyle(onCard)
                        .lineLimit(1)
                    Text("\(track.subtitle(displayTitle: library.displayTitle(for: track)))"
                         + " · 约 \(split.bucketCount + 2) 个文件"
                         + "（\(split.bucketCount) 桶）")
                        .scaledFont(size: 11, relativeTo: .caption)
                        .foregroundStyle(onCard(0.65))
                        .lineLimit(1)
                }
                Spacer()
            }
            workshopField(
                label: "曲名（活动栏显示）",
                placeholder: library.displayTitle(for: track),
                text: Binding(
                    get: { batchTitle(track) },
                    set: { batchTitleEdits[track.id] = $0 }),
                hint: "只改这首在游戏里显示的名字",
                focus: .title)
            workshopField(
                label: "指令名（/function 后面填这个）",
                placeholder: WCMcFolder.functionName(
                    outputName: batchTitle(track)),
                text: Binding(
                    get: { batchCommand(track) },
                    set: { value in
                        batchCommandEdits[track.id] = value
                        if session.song?.id == track.id {
                            session.setCommandName(value)
                        } else if value.trimmingCharacters(
                            in: .whitespacesAndNewlines)
                            .isEmpty {
                            // 已清空持久化，不回填默认
                            TrackCommandStore.set(
                                "", for: track.id)
                        } else if WCMcFolder
                            .customCommandNameError(
                                value) == nil {
                            TrackCommandStore.set(
                                value, for: track.id)
                        }
                    }),
                hint: batchDuplicateError(track)
                    ?? (batchIsCustomCommand(track)
                    ? (WCMcFolder.customCommandNameError(
                        batchCommand(track))
                       ?? "将原样生成 /function "
                           + batchCommand(track))
                    : batchCommandCleared(track)
                    ? "已清空：生成时用默认函数名"
                        + "（带哈希），不回填输入框"
                    : "已自动填好；不改带内容哈希防同名"),
                isError: batchDuplicateError(track) != nil
                    || (batchIsCustomCommand(track)
                    && WCMcFolder.customCommandNameError(
                        batchCommand(track)) != nil),
                focus: .commandName)
            if let warning = split.warning {
                Text(warning)
                    .scaledFont(size: 11, relativeTo: .caption)
                    .foregroundStyle(
                        canvasWarning)
            }
        }
        .padding(12)
        .background(onCardFill(0.08),
                    in: RoundedRectangle(
                        cornerRadius: DesignTokens.smallCardRadius,
                        style: .continuous))
    }

    /// 06 批量函数注入：先解析全部勾选曲，再选存档，
    /// probe 加密状态后 session.injectBatch 一次注入。
    private func startBatchInject() {
        let tracks = batchSelectedTracks
        guard tracks.count >= 2 else {
            session.setStatus(
                "批量函数注入至少勾选 2 首歌", .warning)
            return
        }
        if let batchWarning,
           batchWarning.contains("重名")
            || batchWarning.contains("保留名")
            || batchWarning.contains("曲名重复")
            || (batchWarning.contains("指令名")
                && !batchWarning.contains("文件")) {
            session.setStatus(batchWarning, .error)
            return
        }
        if session.interceptSyntaxWarning(
            kind: .batchInjectFunctionSave) { return }
        guard !session.isExporting, !batchPreparing else {
            return
        }
        batchPreparing = true
        let titles = tracks.map { batchTitle($0) }
        let commands = tracks.map {
            batchIsCustomCommand($0) ? batchCommand($0) : ""
        }
        let baseOpt = session.options(
            for: .batchInjectFunctionSave)
        Task.detached(priority: .userInitiated) {
            let result = Result {
                () -> [(song: WCSong, opt: WCOptions)] in
                try zip(tracks, zip(titles, commands)).map {
                    track, pair in
                    let parsed = try CoreLibrary.parse(
                        track: track)
                    let song = WCWorkshopSongFactory.make(
                        track: track, title: pair.0,
                        parsed: parsed)
                    var opt = baseOpt
                    opt.title = pair.0
                    opt.commandName = pair.1
                    // 批量按原曲：不带当前歌声部/混音设置
                    opt.mutedChannels = []
                    opt.soundOverrides = [:]
                    opt.channelVolumes = [:]
                    opt.transpose = 0
                    opt.layerEnabled = false
                    return (song: song, opt: opt)
                }
            }
            await MainActor.run {
                batchPreparing = false
                switch result {
                case .failure(let error):
                    session.setStatus(
                        "批量注入解析失败："
                            + error.localizedDescription,
                        .error)
                case .success(let items):
                    pendingCardTitle =
                        "\(items.count) 首歌批量注入"
                    pendingCardDurationTicks = nil
                    pendingCardOriginalBytes = nil
                    pendingCardTargetSaveName = nil
                    pendingCardIncomingEncryption = nil
                    let types = [
                        UTType.zip,
                        UTType(importedAs:
                            "ci.kz.kotiya.mcworld"),
                    ]
                    DocumentPicker.shared.present(
                        types: types, allowsMultiple: false
                    ) { pick in
                        switch pick {
                        case .success(let urls):
                            guard let url = urls.first else {
                                session.setStatus(
                                    "没有选到存档文件",
                                    .warning)
                                return
                            }
                            pendingCardTargetSaveName =
                                url.lastPathComponent
                            pendingCardOriginalBytes =
                                (try? url.resourceValues(
                                    forKeys: [.fileSizeKey]))?
                                    .fileSize
                            Task.detached(
                                priority: .userInitiated
                            ) {
                                let probe = Result {
                                    try WCInjector.probe(
                                        saveURL: url)
                                }
                                await MainActor.run {
                                    switch probe {
                                    case .failure(let e):
                                        session.setStatus(
                                            "存档识别失败："
                                                + e.localizedDescription,
                                            .error)
                                    case .success(let p):
                                        lastSaveExistingFunctions =
                                            p.existingFunctionNames
                                        if let batchWarning,
                                           batchWarning
                                               .contains("重名") {
                                            session.setStatus(
                                                batchWarning,
                                                .error)
                                            return
                                        }
                                        pendingCardIncomingEncryption =
                                            p.saveEncryption
                                        _ = session
                                            .applyProbedSaveEncryption(
                                                p.saveEncryption)
                                        let ext = url
                                            .pathExtension
                                            .lowercased()
                                            == "mcworld"
                                            ? "mcworld" : "zip"
                                        let base = WCEngine
                                            .sanitizeFileBase(
                                                url.deletingPathExtension()
                                                    .lastPathComponent,
                                                fallback: "存档")
                                        let syntax = session
                                            .commandStyle.resolve(
                                                suggested:
                                                    WCExportKind
                                                    .batchInjectFunctionSave
                                                    .suggestedSyntax)
                                        let zipName = WCExportKind
                                            .batchInjectFunctionSave
                                            .fileName(
                                                base: base,
                                                syntax: syntax)
                                        let fileName = ext
                                            == "zip" ? zipName
                                            : String(
                                                zipName.dropLast(4))
                                                + ".mcworld"
                                        // opt 加密跟随 probe
                                        let finalItems = items.map {
                                            item -> (song: WCSong,
                                                     opt: WCOptions) in
                                            var opt = item.opt
                                            opt.saveEncryption =
                                                session.saveEncryption
                                            return (item.song, opt)
                                        }
                                        var lines: [String] =
                                            tracks.prefix(5)
                                            .map { track in
                                                let cmd = batchIsCustomCommand(track)
                                                    ? batchCommand(track)
                                                    : WCMcFolder.functionName(
                                                        outputName: batchTitle(track))
                                                return "《\(batchTitle(track))》"
                                                    + " /function \(cmd)"
                                            }
                                        if tracks.count > 5 {
                                            lines.append(
                                                "等 \(tracks.count) 首")
                                        }
                                        uiState.pendingInject =
                                            UI2PendingInject(
                                                title: "确认批量注入？",
                                                saveName: url.lastPathComponent,
                                                lines: lines,
                                                hasOldPack: !p.existingFunctionNames.isEmpty
                                            ) {
                                                session.injectBatch(
                                                    saveURL: url,
                                                    destination:
                                                        exportDestination(
                                                            fileName: fileName),
                                                    items: finalItems,
                                                    outputExtension: ext)
                                            }
                                    }
                                }
                            }
                        case .failure(let error):
                            if (error as NSError).code
                                != NSUserCancelledError {
                                session.setStatus(
                                    "选存档失败："
                                        + error.localizedDescription,
                                    .error)
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: 06 注入 / 导出（主体+其它格式同卡）

    /// 06 按方式严格隔离：多选只显多选控件，
    /// 单选/行为包/存档来源只显各自单选控件，
    /// 互不出现对方的东西。
    @ViewBuilder
    private var functionInjectContent: some View {
        if method == .functionMulti {
            batchContent
        } else {
            VStack(alignment: .leading, spacing: 12) {
                Text(method == .functionPack
                     ? "只导出 .mcpack，不注入存档。"
                        + "进游戏启用后输入 "
                        + "/function 指令名播放。"
                     : method == .archiveMusic
                     ? "识别存档里的歌，"
                        + "转换注入存档副本。"
                     : batchSelectedTracks.count == 1
                     ? "已勾选 1 首，注入存档副本，"
                        + "/function 播放。"
                     : "把所选歌注入存档副本，"
                        + "/function 播放，"
                        + "/function 指令名_stop 停止。")
                    .scaledFont(size: 13, weight: .semibold, relativeTo: .subheadline)
                    .foregroundStyle(onCard)
                exportInjectBody
            }
        }
    }

    private var exportContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(method.title
                 + (method == .structure
                    && batchSelectedTracks.count >= 2
                    ? " · 已勾选 \(batchSelectedTracks.count) 首自动批量"
                    : ""))
                .scaledFont(size: 12, weight: .bold, relativeTo: .footnote)
                .foregroundStyle(onCard(0.8))
            if method != .structure {
                saveEncryptionSelector
            }
            ForEach(visibleExportKinds) { kind in
                exportButton(kind)
            }
            exportHint
            statusLine
            doneCardArea
        }
    }

    /// 存档加密选择（持久化在 session）：世界 zip /
    /// .mcworld / 注入副本适用；结构文件不含数据库，
    /// 明示不适用。导出中禁用，防中途改口径。
    private var saveEncryptionSelector: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("存档加密")
                    .scaledFont(size: 12, weight: .bold, relativeTo: .footnote)
                    .foregroundStyle(onCard)
                ForEach(WCSaveEncryption.allCases) { choice in
                    let selected = session.saveEncryption == choice
                    Button {
                        session.userSetSaveEncryption(choice)
                    } label: {
                        Label(choice.label,
                              systemImage: choice.icon)
                            .scaledFont(size: 12, weight: .semibold, relativeTo: .footnote)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .foregroundStyle(selected
                                             ? DesignTokens.primaryInk : onCard)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(
                                selected ? DesignTokens.primaryFill
                                    : onCardFill(0.14),
                                in: Capsule())
                            .contentShape(Capsule())
                            .expandedTouchTarget(vertical: 7)
                    }
                    .buttonStyle(PressScaleButtonStyle())
                    .accessibilityAddTraits(
                        selected ? .isSelected : [])
                }
                Spacer()
            }
            Text(session.saveEncryption.detail
                 + (session.saveEncryptionUserEdited
                    ? "已手动锁定，注入副本按手动选择。"
                    : "注入默认跟随原存档进来状态。"))
                .scaledFont(size: 11, relativeTo: .caption)
                .foregroundStyle(onCard(0.65))
                .multilineTextAlignment(.leading)
        }
        .disabled(session.isExporting)
        .opacity(session.isExporting ? 0.45 : 1)
    }

    /// 其它导出格式（注入所选歌/导出行为包
    /// 已在 06 步主按钮，不在这里重复列）。
    /// 世界包两种格式恒都可选，不按语法过滤：
    /// 有什么用什么，用户自己选。
    private var visibleExportKinds: [WCExportKind] {
        switch method {
        case .towerInject: return [.injectSave]
        case .world: return [.flatWorld, .mcworld]
        case .structure: return [.structure]
        default: return []
        }
    }

    private func exportDisabled(
        _ kind: WCExportKind
    ) -> Bool {
        if (kind == .structure || kind == .injectSave),
           batchSelectedTracks.count >= 2 {
            return session.isExporting || batchPreparing
        }
        return session.isExporting || session.song == nil || isParsing
            || (kind.isFunctionKind
                && (session.commandNameError != nil
                    || commandDuplicateError != nil))
            || session.estimate == nil
            || (!kind.isFunctionKind
                && session.estimate?.isOverLimit == true)
            || (kind.isFunctionKind
                ? (session.estimate?.functionEvents ?? 0)
                : (session.estimate?.events ?? 0)) == 0
    }

    @ViewBuilder
    private var exportHint: some View {
        if session.song != nil, session.estimate == nil {
            Text("估算中，等估算完成再导出。")
                .scaledFont(size: 12, relativeTo: .footnote)
                .foregroundStyle(onCard(0.7))
        } else if let limitError = session.estimate?.limitError {
            Text(limitError)
                .scaledFont(size: 12, relativeTo: .footnote)
                .foregroundStyle(canvasError)
        } else if session.song != nil,
                  let estimate = session.estimate,
                  estimate.events == 0 {
            Text("当前没有可导出的命令：检查声部静音"
                 + "是否把声部全关了。")
                .scaledFont(size: 12, relativeTo: .footnote)
                .foregroundStyle(canvasError)
        } else if session.song == nil {
            Text("先在 01 选曲并等解析完成。")
                .scaledFont(size: 12, relativeTo: .footnote)
                .foregroundStyle(onCard(0.7))
        }
    }

    /// 函数类生成预览后缀：音数/时长为函数口径
    /// 实际生成值（折叠合并/摊开后），与回执
    /// 生成报告一致，不拿塔估算冒充。
    private func functionPreviewSuffix(
        _ kind: WCExportKind
    ) -> String {
        guard kind.isFunctionKind,
              let estimate = session.estimate
        else { return "" }
        return "将生成 \(estimate.functionEvents.formatted()) 音 · "
            + "时长 \(estimate.functionDurationTicks.formatted()) tick。"
    }

    private func exportButton(_ kind: WCExportKind) -> some View {
        let primary = kind == primaryExportKind
        return Button {
            startExport(kind)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: kind.icon)
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(primary ? DesignTokens.primaryInk : onCard)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 7) {
                        Text(kind == .structure
                             && batchSelectedTracks.count >= 2
                             ? "结构文件 .mcstructure"
                               + "（批量 \(batchSelectedTracks.count) 首）"
                             : kind == .injectSave
                               && batchSelectedTracks.count >= 2
                               ? "塔批量注入存档"
                                 + "（\(batchSelectedTracks.count) 首）"
                               : kind.label)
                            .scaledFont(size: 15, weight: .bold, relativeTo: .body)
                    }
                        .foregroundStyle(primary ? DesignTokens.primaryInk : onCard)
                        .multilineTextAlignment(.leading)
                    Text(kind == .structure
                         && batchSelectedTracks.count >= 2
                         ? "01 已勾选 \(batchSelectedTracks.count) 首，"
                           + "每首独立结构文件打包成 zip，"
                           + "共 \(batchSelectedTracks.count) 个 "
                           + ".mcstructure 文件；解压后逐个"
                           + "用结构方块加载进存档。声部/移调"
                           + "按原曲，不带当前混音。本次按"
                           + session.commandStyle.resolve(
                               suggested: kind.suggestedSyntax)
                               .label + "导出。"
                         : kind.detail(style: session.commandStyle)
                           + functionPreviewSuffix(kind))
                        .scaledFont(size: 11, relativeTo: .caption)
                        .foregroundStyle(primary
                                         ? DesignTokens.primaryInk.opacity(0.65)
                                         : onCard(0.65))
                        .multilineTextAlignment(.leading)
                }
                Spacer()
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(primary ? DesignTokens.primaryFill
                        : onCardFill(0.12),
                        in: RoundedRectangle(cornerRadius: DesignTokens.smallCardRadius,
                                             style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleButtonStyle())
        .disabled(exportDisabled(kind))
        .opacity(exportDisabled(kind) ? 0.45 : 1)
    }

    /// 导出落点：唯一子目录 + 真文件名，分享面板里
    /// 看到的就是回执文件名，同名重复导出不互相覆盖。
    private func exportDestination(fileName: String) -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("WorkshopExports",
                                    isDirectory: true)
            .appendingPathComponent(UUID().uuidString,
                                    isDirectory: true)
        try? FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent(fileName)
    }

    private func startExport(_ kind: WCExportKind) {
        if kind == .structure,
           batchSelectedTracks.count >= 2 {
            startBatchStructure()
            return
        }
        if kind == .injectSave,
           batchSelectedTracks.count >= 2 {
            startBatchTowerInject()
            return
        }
        if kind.isFunctionKind,
           let error = session.commandNameError
               ?? commandDuplicateError {
            session.setStatus(error, .error); return
        }
        if session.applyMixer, sameTrackAsPlaying,
           player.isPreparing {
            session.setStatus(
                "正在解析播放曲目，等混音台同步完成再导出。",
                .warning)
            return
        }
        // 警告再点继续：语法不匹配先拦（注入在选文件前
        // 拦，免选完才警告重选），混音台缺声部再拦；
        // session.export/inject 内同指纹复核后放行。
        if session.interceptSyntaxWarning(kind: kind) { return }
        if interceptMixerExport(kind: kind) { return }
        // 完成卡快照：生成时曲名/时长定格，
        // 之后改字段只标过期不改卡
        pendingCardTitle = effectiveExportTitle
        pendingCardDurationTicks =
            session.estimate?.functionDurationTicks
        pendingCardOriginalBytes = nil
        pendingCardTargetSaveName = nil
                    pendingCardIncomingEncryption = nil
        if kind == .injectSave
            || kind == .injectFunctionSave {
            startInject(kind)
            return
        }
        let syntax = session.commandStyle
            .resolve(suggested: kind.suggestedSyntax)
        let base = WCEngine.sanitizeFileBase(
            session.title.isEmpty
                ? (session.song?.title ?? "音乐") : session.title,
            fallback: "音乐")
        session.export(
            kind: kind,
            destination: exportDestination(
                fileName: kind == .functionPack
                    && session
                        .effectiveCustomCommandName != nil
                    ? session.commandName + ".mcpack"
                    : kind.fileName(
                        base: base, syntax: syntax)))
    }

    /// 批量结构导出：01 勾选多首，每首独立
    /// .mcstructure 打包 zip，共勾选首数个文件。
    private func startBatchStructure() {
        let tracks = batchSelectedTracks
        guard tracks.count >= 2 else {
            session.setStatus(
                "批量结构至少勾选 2 首歌", .warning)
            return
        }
        if session.interceptSyntaxWarning(
            kind: .structure) { return }
        guard !session.isExporting, !batchPreparing else {
            return
        }
        batchPreparing = true
        pendingCardTitle =
            "\(tracks.count) 首歌批量结构"
        pendingCardDurationTicks = nil
        pendingCardOriginalBytes = nil
        pendingCardTargetSaveName = nil
                    pendingCardIncomingEncryption = nil
        let titles = tracks.map { batchTitle($0) }
        let baseOpt = session.options(for: .structure)
        let syntax = baseOpt.syntax
        let fileName = "批量结构-\(tracks.count)首-"
            + "\(syntax.label).zip"
        let destination = exportDestination(
            fileName: fileName)
        Task.detached(priority: .userInitiated) {
            let result = Result {
                () -> [(song: WCSong, opt: WCOptions)] in
                try zip(tracks, titles).map { track, title in
                    let parsed = try CoreLibrary.parse(
                        track: track)
                    let song = WCWorkshopSongFactory.make(
                        track: track, title: title,
                        parsed: parsed)
                    var opt = baseOpt
                    opt.title = title
                    opt.commandName = ""
                    opt.mutedChannels = []
                    opt.soundOverrides = [:]
                    opt.channelVolumes = [:]
                    opt.transpose = 0
                    opt.layerEnabled = false
                    return (song: song, opt: opt)
                }
            }
            await MainActor.run {
                batchPreparing = false
                switch result {
                case .failure(let error):
                    session.setStatus(
                        "批量结构解析失败："
                            + error.localizedDescription,
                        .error)
                case .success(let items):
                    session.exportBatchStructure(
                        items: items,
                        destination: destination,
                        fileName: fileName)
                }
            }
        }
    }

    /// 塔批量注入：01 勾选多首，解析后选存档，
    /// 一次注入同一副本（结构名/坐标自动错开）。
    private func startBatchTowerInject() {
        let tracks = batchSelectedTracks
        guard tracks.count >= 2 else {
            session.setStatus(
                "塔批量注入至少勾选 2 首歌", .warning)
            return
        }
        if session.interceptSyntaxWarning(
            kind: .injectSave) { return }
        guard !session.isExporting, !batchPreparing else {
            return
        }
        batchPreparing = true
        pendingCardTitle =
            "\(tracks.count) 首歌塔批量注入"
        pendingCardDurationTicks = nil
        pendingCardOriginalBytes = nil
        pendingCardTargetSaveName = nil
        pendingCardIncomingEncryption = nil
        let titles = tracks.map { batchTitle($0) }
        let baseOpt = session.options(for: .injectSave)
        Task.detached(priority: .userInitiated) {
            let result = Result {
                () -> [(song: WCSong, opt: WCOptions)] in
                try zip(tracks, titles).map { track, title in
                    let parsed = try CoreLibrary.parse(
                        track: track)
                    let song = WCWorkshopSongFactory.make(
                        track: track, title: title,
                        parsed: parsed)
                    var opt = baseOpt
                    opt.title = title
                    opt.commandName = ""
                    opt.mutedChannels = []
                    opt.soundOverrides = [:]
                    opt.channelVolumes = [:]
                    opt.transpose = 0
                    opt.layerEnabled = false
                    return (song: song, opt: opt)
                }
            }
            await MainActor.run {
                batchPreparing = false
                switch result {
                case .failure(let error):
                    session.setStatus(
                        "塔批量解析失败："
                            + error.localizedDescription,
                        .error)
                case .success(let items):
                    let types = [UTType.zip,
                        UTType(importedAs:
                            "ci.kz.kotiya.mcworld")]
                    DocumentPicker.shared.present(
                        types: types,
                        allowsMultiple: false
                    ) { pick in
                        switch pick {
                        case .success(let urls):
                            guard let url = urls.first
                            else { return }
                            pendingCardTargetSaveName =
                                url.lastPathComponent
                            pendingCardOriginalBytes =
                                (try? url.resourceValues(
                                    forKeys: [.fileSizeKey]))?
                                    .fileSize
                            let ext = url.pathExtension
                                .lowercased() == "mcworld"
                                ? "mcworld" : "zip"
                            let base = WCEngine
                                .sanitizeFileBase(
                                    url.deletingPathExtension()
                                        .lastPathComponent,
                                    fallback: "存档")
                            Task.detached(
                                priority: .userInitiated
                            ) {
                                let probe = Result {
                                    try WCInjector.probe(
                                        saveURL: url)
                                }
                                await MainActor.run {
                                    switch probe {
                                    case .failure(let e):
                                        session.setStatus(
                                            "存档识别失败："
                                                + e.localizedDescription,
                                            .error)
                                    case .success(let p):
                                        lastSaveExistingFunctions =
                                            p.existingFunctionNames
                                        pendingCardIncomingEncryption =
                                            p.saveEncryption
                                        _ = session
                                            .applyProbedSaveEncryption(
                                                p.saveEncryption)
                                        var lines: [String] =
                                            tracks.prefix(5)
                                            .map {
                                                "《\(batchTitle($0))》塔注入"
                                            }
                                        if tracks.count > 5 {
                                            lines.append(
                                                "等 \(tracks.count) 首")
                                        }
                                        uiState.pendingInject =
                                            UI2PendingInject(
                                                title: "确认塔批量注入？",
                                                saveName: url.lastPathComponent,
                                                lines: lines,
                                                hasOldPack: !p.existingFunctionNames.isEmpty
                                            ) {
                                                session.injectTowerBatch(
                                                    saveURL: url,
                                                    destination:
                                                        exportDestination(
                                                            fileName: base
                                                                + "-塔批量注入."
                                                                + ext),
                                                    items: items,
                                                    outputExtension: ext)
                                            }
                                    }
                                }
                            }
                        case .failure(let error):
                            if (error as NSError).code
                                != NSUserCancelledError {
                                session.setStatus(
                                    "导出失败："
                                        + error
                                            .localizedDescription,
                                    .error)
                            }
                        }
                    }
                }
            }
        }
    }

    /// 混音台警告拦截：第一次点展示警告，同 kind+同设置
    /// 再点放行，改设置重新警告。
    private func interceptMixerExport(kind: WCExportKind) -> Bool {
        guard mixerApplies, mixerAnomaly else { return false }
        let key = "\(kind.rawValue)|"
            + session.options(for: kind).fingerprint
        guard mixerConfirmedKey != key else { return false }
        mixerConfirmedKey = key
        session.setStatus(
            "警告：混音台带入中（静音 \(player.mutedChannels.count) 轨、"
                + "独奏 \(player.soloChannels.count) 轨、"
                + "音量归零 \(mixerZeroVolumeCount) 轨、"
                + "移调 \(player.transpose) 半音），"
                + "导出的音乐会缺声部甚至整首变调。"
                + "再点一次该导出按钮确认，或到 03 关掉带入。",
            .warning)
        return true
    }

    private func startInject(
        _ kind: WCExportKind = .injectSave
    ) {
        guard session.song != nil else {
            session.setStatus("导出失败：先选一首曲目并等解析完成，"
                              + "再注入存档", .error)
            return
        }
        guard !session.isExporting else {
            session.setStatus("正在导出，等当前导出完成后再注入存档",
                              .warning)
            return
        }
        let pickedTrackID = effectiveTrack?.id
        // mcworld 必须用已声明导入类型：filenameExtension
        // 未声明时返回 nil，文件在选择器里灰掉点不了。
        let types = [UTType.zip,
                     UTType(importedAs: "ci.kz.kotiya.mcworld")]
        DocumentPicker.shared.present(
            types: types, allowsMultiple: false
        ) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else {
                    session.setStatus("没有选到存档文件，请重新点注入"
                                      + "存档选择。", .warning)
                    return
                }
                guard effectiveTrack?.id == pickedTrackID,
                      session.song?.id == pickedTrackID else {
                    session.setStatus("选文件期间曲目已变化，注入已"
                                      + "取消，请重新点注入存档。",
                                      .warning)
                    return
                }
                // DocumentPicker asCopy 已给沙盒副本。
                // 先 probe 探测进来加密状态回填默认选择
                // （用户手动改过则不覆盖），再注入；
                // 扩展名保持进来口径（.mcworld 进出同名）。
                session.setStatus("正在识别存档加密状态…",
                                  .info)
                pendingCardTargetSaveName =
                    url.lastPathComponent
                pendingCardOriginalBytes = (try? url
                    .resourceValues(forKeys: [.fileSizeKey]))?
                    .fileSize
                let pickedURL = url
                Task.detached(priority: .userInitiated) {
                    let result = Result {
                        try WCInjector.probe(saveURL: pickedURL)
                    }
                    await MainActor.run {
                        guard effectiveTrack?.id == pickedTrackID,
                              session.song?.id == pickedTrackID
                        else {
                            session.setStatus(
                                "识别期间曲目已变化，注入已取消，"
                                    + "请重新点注入存档。",
                                .warning)
                            return
                        }
                        switch result {
                        case .failure(let error):
                            session.setStatus(
                                "存档识别失败："
                                    + error.localizedDescription,
                                .error)
                        case .success(let probe):
                            lastSaveExistingFunctions =
                                probe.existingFunctionNames
                            if kind.isFunctionKind,
                               let error =
                                   commandDuplicateError {
                                session.setStatus(
                                    error, .error)
                                return
                            }
                            pendingCardIncomingEncryption =
                                probe.saveEncryption
                            let effective = session
                                .applyProbedSaveEncryption(
                                    probe.saveEncryption)
                            session.setStatus(
                                "存档进来是"
                                    + "\(probe.saveEncryption.label)，"
                                    + "注入副本将保持"
                                    + "\(effective.label)"
                                    + (probe.warning.map {
                                        "（\($0)）"
                                    } ?? ""),
                                .info)
                            let syntax = session.commandStyle
                                .resolve(
                                    suggested: kind
                                        .suggestedSyntax)
                            let base = WCEngine
                                .sanitizeFileBase(
                                    pickedURL
                                        .deletingPathExtension()
                                        .lastPathComponent,
                                    fallback: "存档")
                            let ext = pickedURL.pathExtension
                                .lowercased() == "mcworld"
                                ? "mcworld" : "zip"
                            let zipName = kind
                                .fileName(base: base,
                                          syntax: syntax)
                            let fileName = ext == "zip"
                                ? zipName
                                : String(zipName.dropLast(4))
                                    + ".mcworld"
                            let line: String
                            if kind.isFunctionKind {
                                let cmd = session
                                    .effectiveCustomCommandName
                                    ?? mcWorkshopFunctionName(
                                        outputName:
                                            effectiveExportTitle)
                                line = "《\(effectiveExportTitle)》"
                                    + " /function \(cmd)"
                            } else {
                                line = "《\(effectiveExportTitle)》塔注入"
                            }
                            uiState.pendingInject =
                                UI2PendingInject(
                                    title: "确认注入？",
                                    saveName: pickedURL.lastPathComponent,
                                    lines: [line],
                                    hasOldPack: !probe.existingFunctionNames.isEmpty
                                ) {
                                    session.inject(
                                        saveURL: pickedURL,
                                        destination:
                                            exportDestination(
                                                fileName: fileName),
                                        outputExtension: ext,
                                        kind: kind)
                                }
                        }
                    }
                }
            case .failure(let error):
                if (error as NSError).code != NSUserCancelledError {
                    session.setStatus(
                        "导出失败：\(error.localizedDescription)",
                        .error)
                }
            }
        }
    }

    // MARK: 分享（回执驱动）

    /// 回执组完成卡：方式/标题分清注入与行为包，
    /// 实际函数名从回执警告取（生成报告口径），
    /// 曲名/时长/目标存档用生成时快照。
    private func makeDoneCard(
        _ receipt: WCReceipt
    ) -> WCExportDoneCard {
        let title = pendingCardTitle.isEmpty
            ? effectiveExportTitle : pendingCardTitle
        var functionName: String?
        if let warning = receipt.warning,
           let range = warning.range(of: "/function ") {
            let rest = warning[range.upperBound...]
            functionName = rest.split(
                whereSeparator: { $0.isWhitespace
                    || $0 == "（" || $0 == "；" })
                .first.map(String.init)
        }
        let headline: String
        let method: String
        let inGame: String
        switch receipt.kind {
        case .injectFunctionSave:
            headline = "单首函数注入完成，已导出存档副本"
            method = "注入所选歌到存档副本"
            inGame = "把副本导入游戏，进世界输入播放"
                + "指令，活动栏显示「\(title)」和进度，"
                + "音乐在世界里播放；不用再启用行为包。"
        case .batchInjectFunctionSave:
            headline = "批量函数注入完成，已导出存档副本"
            method = "批量函数注入多首歌到同一存档副本"
            inGame = "把副本导入游戏，进世界分别输入"
                + "每首的 /function 指令名播放，"
                + "活动栏显示各自曲名和进度；"
                + "不用再启用行为包。"
        case .injectSave:
            headline = title.contains("塔批量")
                ? "塔批量注入完成，已导出存档副本"
                : "塔注入完成，已导出存档副本"
            method = "注入所选歌塔到存档副本"
            inGame = "把副本导入游戏，进世界按塔下按钮"
                + "播放，活动栏显示「\(title)」和进度。"
        case .functionPack:
            headline = "函数行为包导出完成（未注入存档）"
            method = "导出函数行为包（未注入存档）"
            inGame = "把 .mcpack 导入游戏并在世界行为包"
                + "里启用，进世界输入播放指令，活动栏"
                + "显示「\(title)」和进度，音乐在世界里播放。"
        case .flatWorld, .mcworld:
            headline = "世界包导出完成（未注入存档）"
            method = "导出世界存档（塔已预生成）"
            inGame = "把世界导入游戏，进世界按塔下按钮"
                + "播放，活动栏显示「\(title)」和进度。"
        case .structure:
            if receipt.fileName.hasSuffix(".zip") {
                headline = "批量结构导出完成（未注入存档）"
                method = "批量导出结构文件（每首独立"
                    + " .mcstructure 打包 zip）"
                inGame = "解压 zip 后，在已有存档里"
                    + "逐个用结构方块加载每个 "
                    + ".mcstructure（一个结构方块一次"
                    + "加载一个结构），按按钮播放。"
                    + (receipt.warning.map { $0 } ?? "")
            } else {
                headline = "结构导出完成（未注入存档）"
                method = "导出结构文件"
                inGame = "在已有存档里用结构方块加载，"
                    + "按按钮播放「\(title)」。"
            }
        }
        let ext = (receipt.fileName as NSString)
            .pathExtension.lowercased()
        let fileType: String
        switch ext {
        case "mcpack": fileType = "行为包 .mcpack"
        case "mcworld": fileType = "存档 .mcworld"
        case "mcstructure": fileType = "结构文件 .mcstructure"
        case "zip":
            fileType = receipt.kind == .structure
                ? "结构批量包 .zip（内含多个 .mcstructure）"
                : receipt.kind == .injectFunctionSave
                  || receipt.kind == .injectSave
                  || receipt.kind == .batchInjectFunctionSave
                  ? "存档副本 .zip" : "世界存档 .zip"
        default: fileType = ext.isEmpty ? "文件" : ".\(ext) 文件"
        }
        let growth = pendingCardOriginalBytes.map {
            receipt.byteCount - $0
        }
        let formLabel: String
        switch receipt.kind {
        case .injectFunctionSave: formLabel = "注入存档副本（函数）"
        case .batchInjectFunctionSave: formLabel = "批量注入存档副本（函数）"
        case .injectSave: formLabel = "注入存档副本（命令方块塔）"
        case .functionPack: formLabel = "函数行为包 .mcpack"
        case .flatWorld: formLabel = "世界存档 .zip（塔预生成）"
        case .mcworld: formLabel = "世界存档 .mcworld（塔预生成）"
        case .structure:
            formLabel = receipt.fileName.hasSuffix(".zip")
                ? "批量结构包 .zip" : "结构文件 .mcstructure"
        }
        let locationText: String
        switch receipt.kind {
        case .structure:
            // 结构文件没有世界坐标，靠结构方块加载
            // 定位；尺寸取回执生成时实况，不拿当前
            // 预览/塔字段冒充。
            locationText = "无固定世界坐标：结构方块"
                + "加载定位，"
                + (receipt.fileName.hasSuffix(".zip")
                    ? "最大占地 " : "占地 ")
                + "\(receipt.sizeX)×\(receipt.sizeY)"
                + "×\(receipt.sizeZ)"
        case .injectSave, .flatWorld, .mcworld:
            locationText = towerOriginPreviewText
        case .injectFunctionSave, .batchInjectFunctionSave:
            locationText = "无塔坐标：函数注入存档副本"
                + (pendingCardTargetSaveName.map {
                    "「\($0)」" } ?? "")
                + "，进世界用指令播放"
        case .functionPack:
            locationText = "无塔坐标：行为包文件，进世界启用后用指令播放"
        }
        let cryptoText: String
        switch receipt.kind {
        case .functionPack, .structure:
            cryptoText = ""
        default:
            let outgoing = session.saveEncryption
            if let incoming = pendingCardIncomingEncryption {
                let op = incoming == outgoing
                    ? "未操作，跟随原状态"
                    : (outgoing == .encrypted
                        ? "已实际加密" : "已实际解密")
                // 手动标记成功回调已消费，组卡时恒
                // false；进出不同即手动选择（跟随
                // 时 applyProbed 保持进来状态）
                cryptoText = incoming == outgoing
                    ? ""
                    : "进来\(incoming.label) → 出去"
                    + "\(outgoing.label)；\(op)（手动选择）"
            } else {
                cryptoText = ""
            }
        }
        return WCExportDoneCard(
            headline: headline,
            sourceLabel: "工坊所选歌",
            methodLabel: method,
            inGameText: inGame,
            title: title,
            customCommandName: receipt.kind.isFunctionKind
                ? (functionName.map {
                    WCMcFolder.sanitizedStem(ofBase: $0)
                  } ?? mcWorkshopFunctionName(
                    outputName: title))
                : nil,
            durationTicks: pendingCardDurationTicks,
            functionName: functionName,
            fileName: receipt.fileName,
            fileTypeLabel: fileType,
            targetSaveName: pendingCardTargetSaveName,
            growthBytes: growth,
            byteCount: receipt.byteCount,
            noteCount: receipt.events,
            formLabel: formLabel,
            locationText: locationText,
            cryptoText: cryptoText)
    }

    private func presentShare(_ receipt: WCReceipt) {
        shareItem = WCShareItem(url: alignedURL(receipt),
                                receipt: receipt)
    }

    private func reshare(_ receipt: WCReceipt) {
        let url = alignedURL(receipt)
        guard FileManager.default.fileExists(atPath: url.path)
        else {
            session.setStatus("分享失败：缓存文件已清理，请重新导出。",
                              .error)
            return
        }
        shareItem = WCShareItem(url: url, receipt: receipt)
    }

    /// 磁盘文件名对齐回执文件名（注入探测语法与预测
    /// 不一致时），分享出去的名字与记录一致。
    private func alignedURL(_ receipt: WCReceipt) -> URL {
        if receipt.url.lastPathComponent == receipt.fileName {
            return receipt.url
        }
        let dest = receipt.url.deletingLastPathComponent()
            .appendingPathComponent(receipt.fileName)
        if FileManager.default.fileExists(atPath: dest.path) {
            return dest
        }
        if (try? FileManager.default.moveItem(
            at: receipt.url, to: dest)) != nil {
            return dest
        }
        return receipt.url
    }

    // MARK: 导出记录

    private var recordsList: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("最近 20 条，分享保存成功才记录")
                        .scaledFont(size: 12, relativeTo: .footnote)
                        .foregroundStyle(DesignTokens.inkSecondary)
                    Spacer()
                    if !session.exportRecords.isEmpty {
                        Button("清空") {
                            session.clearExportRecords()
                        }
                        .scaledFont(size: 13, weight: .semibold, relativeTo: .subheadline)
                        .foregroundStyle(canvasError)
                        .textButtonHitTarget()
                        .buttonStyle(PressScaleButtonStyle())
                    }
                }
                if session.exportRecords.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "tray")
                            .font(.system(size: 30))
                            .foregroundStyle(DesignTokens.inkTertiary)
                        Text("还没有导出记录")
                            .scaledFont(size: 16, weight: .bold, relativeTo: .body)
                            .foregroundStyle(DesignTokens.ink)
                        Button {
                            tab = 0
                            // 落当前方式主操作步：塔/世界/
                            // 结构方式没有 06（夜审P2）
                            if let last = method.steps.last {
                                stepRaw = last.rawValue
                            }
                        } label: {
                            Text("去导出")
                                .scaledFont(size: 14, weight: .bold, relativeTo: .body)
                                .foregroundStyle(DesignTokens.primaryInk)
                                .padding(.horizontal, 20)
                                .padding(.vertical, 11)
                                .background(Capsule()
                                    .fill(DesignTokens.primaryFill))
                                .contentShape(Capsule())
                        }
                        .buttonStyle(PressScaleButtonStyle())
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical,
                             isCompactHeight ? 28 : 60)
                } else {
                    // 按可用宽自适应列：手机 1 列、
                    // 横屏/iPad 2 列、宽屏 3 列
                    LazyVGrid(columns: [GridItem(
                        .adaptive(minimum: 340),
                        spacing: 10)], spacing: 10) {
                        ForEach(session.exportRecords) { record in
                            recordRow(record)
                                .frame(maxHeight: .infinity,
                                       alignment: .top)
                        }
                    }
                }
            }
            .padding(.horizontal, DesignTokens.margin)
            .padding(.top, topOverlayClearance)
            .padding(.bottom, bottomInset)
        }
        // Dock 避让只走根 safeAreaInset，本页只留
        // 内容底距 16，不叠 dockClearance 双重避让。
        .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
        .scrollDismissesKeyboard(.interactively)
    }

    /// 导出记录日期随系统区域（旧版写死 zh_CN）；
    /// 非今年带年份，免去年记录与今年混淆。
    private func recordDateText(_ date: Date) -> String {
        let sameYear = Calendar.current.isDate(
            date, equalTo: Date(), toGranularity: .year)
        return sameYear
            ? date.formatted(
                .dateTime.month().day().hour().minute())
            : date.formatted(
                .dateTime.year().month().day()
                    .hour().minute())
    }

    private func recordRow(_ record: WCExportRecord)
        -> some View {
        HStack(spacing: 10) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(canvasSuccess)
            VStack(alignment: .leading, spacing: 1) {
                Text(record.fileName)
                    .scaledFont(size: 13, weight: .semibold, relativeTo: .subheadline)
                    .foregroundStyle(DesignTokens.ink)
                    .lineLimit(2)
                Text(record.kindLabel)
                    .scaledFont(size: 11, relativeTo: .caption)
                    .foregroundStyle(
                        DesignTokens.inkSecondary)
            }
            Spacer()
            Text(recordDateText(record.date))
                .scaledFont(size: 11, design: .monospaced, relativeTo: .caption)
                .foregroundStyle(
                    DesignTokens.inkSecondary)
                .fixedSize(horizontal: true, vertical: false)
                .layoutPriority(1)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DesignTokens.card,
                    in: RoundedRectangle(cornerRadius: DesignTokens.smallCardRadius,
                                         style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: DesignTokens.smallCardRadius,
                                  style: .continuous)
            .stroke(DesignTokens.glassStroke,
                    lineWidth:
                        DesignTokens.glassStrokeWidth))
    }

    /// 状态只显示当前来源的：选曲来源看 session，
    /// 存档来源看 mcStore，非当前来源的回执/警告
    /// 不混排。只在统一面板内出现一处。
    private var currentSourceStatus:
        (text: String, isError: Bool)? {
        exportSource == .selectedSong
            ? session.status.map {
                ($0, session.statusKind == .error
                    || session.statusKind == .warning)
            }
            : mcStore.status.map { ($0, mcStore.statusIsError) }
    }

    @ViewBuilder
    private var statusLine: some View {
        if let current = currentSourceStatus {
            let status = current.text
            let color: Color = current.isError
                ? canvasError : DesignTokens.inkSecondary
            HStack(spacing: 7) {
                Text(status)
                    .scaledFont(size: 13, weight: .medium, relativeTo: .subheadline)
                    .foregroundStyle(color)
                Spacer()
            }
            .padding(14)
            .background(DesignTokens.card,
                        in: RoundedRectangle(cornerRadius: DesignTokens.smallCardRadius,
                                             style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: DesignTokens.smallCardRadius,
                                      style: .continuous)
                .stroke(DesignTokens.glassStroke,
                        lineWidth: DesignTokens.glassStrokeWidth))
        }
    }

    private func helpSheet(_ step: UI2WorkshopStep) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("\(step.number) · \(step.title)")
                    .scaledFont(size: 22, weight: .heavy, design: .rounded, relativeTo: .title2)
                    .foregroundStyle(DesignTokens.ink)
                Spacer()
                WhiteCircleButton(systemImage: "checkmark", size: 44) {
                    helpStep = nil
                }
                .accessibilityLabel("关闭说明")
            }
            ScrollView(.vertical, showsIndicators: false) {
                Text(step.help)
                    .scaledFont(size: 15, relativeTo: .body)
                    .foregroundStyle(DesignTokens.inkSecondary)
                    .lineSpacing(4)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, DesignTokens.margin)
        .padding(.top, 10)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity,
               alignment: .topLeading)
        .background(DesignTokens.canvas)
        // 横屏 medium 档只剩约 195 高，说明文字
        // 会被截；横屏直接全高
        .presentationDetents(isCompactHeight
                             ? [.large] : [.medium, .large])
    }
}
