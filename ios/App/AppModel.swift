import Foundation
import SwiftUI
import UniformTypeIdentifiers

enum ExportKind: String, CaseIterable, Identifiable {
    case mcworld
    case flatWorld
    case structure
    case injectSave

    var id: String { rawValue }

    var label: String {
        switch self {
        case .mcworld: return "国际版 .mcworld（塔预生成）"
        case .flatWorld: return "网易版平坦地图 zip"
        case .structure: return ".mcstructure 结构文件"
        case .injectSave: return "注入解密存档副本"
        }
    }

    var detail: String {
        switch self {
        case .mcworld:
            return "国际版基岩存档：塔预生成在出生点旁，进游戏按按钮即播。"
        case .flatWorld:
            return "网易版平坦地图：导入后用结构方块加载结构名。"
        case .structure:
            return "结构文件：放进存档后用结构方块按结构名加载。"
        case .injectSave:
            return "选一个解密存档 zip，导出注入结构后的新副本，原存档不动。"
        }
    }
}

enum ThemeMode: Int, CaseIterable, Identifiable {
    case system = 0
    case light = 1
    case dark = 2

    var id: Int { rawValue }
    var label: String {
        switch self {
        case .system: return "跟随系统"
        case .light: return "浅色"
        case .dark: return "深色"
        }
    }
    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

enum FileAction {
    case importMidi
    case soundPack
    case pickInjectSave
    case saveExport
}

struct ActiveFileDialog: Identifiable {
    var request: WinDialogRequest
    var action: FileAction
    var id: UUID { request.id }
}

/// 导出取消标志（后台线程读、主线程写）。
final class CancelFlag {
    private let lock = NSLock()
    private var cancelled = false
    func cancel() {
        lock.lock(); cancelled = true; lock.unlock()
    }
    func check() throws {
        lock.lock()
        let value = cancelled
        lock.unlock()
        if value { throw CancellationError() }
    }
}

/// 播放走带状态隔离：tick 高频变化只通知订阅它的走带/标尺/lane，
/// 不带动标题栏/菜单/轨道头整屏重绘。isPlaying 变化频率低，仍留在 AppModel。
@MainActor
final class PlaybackState: ObservableObject {
    @Published var tick: Int = 0
}

@MainActor
final class AppModel: ObservableObject {

    static let defaultStructureName = "mystructure:音乐"
    static let autoSideCandidates = [8, 12, 16, 20, 24, 32]
    static let ticksPerSecond = 20

    // 歌曲与解析状态
    @Published var song: MidiSong? = nil {
        didSet { songGeneration += 1 }
    }
    /// 歌曲代次：同名同音符数的不同曲子也不能串缓存。
    private var songGeneration = 0
    @Published var status: String = "尚未导入 MIDI 文件"
    @Published var isParsing: Bool = false

    // 轨道编辑状态
    @Published var mutedChannels: Set<Int> = []
    @Published var soloChannels: Set<Int> = []
    @Published var soundOverrides: [Int: Sound] = [:]
    @Published var channelVolumes: [Int: Double] = [:]
    @Published var transpose: Int = 0
    @Published var speed: Double = 1.0

    // 曲库 / 最近导出 / 音色包
    @Published var libraryEntries: [LibraryEntry] = []
    @Published var recentExports: [ExportRecord] = []
    @Published var soundPackLabel: String = "内置 CC0 音色"
    private var sampleBank: [String: PcmSample] = [:]

    // 导出设置
    @Published var exportFormat: ExportKind = .mcworld
    @Published var commandStyle: CommandStyle =
        CommandStyle(rawValue: UserDefaults.standard.string(
            forKey: "commandStyle") ?? "") ?? .follow {
        didSet {
            UserDefaults.standard.set(commandStyle.rawValue, forKey: "commandStyle")
        }
    }
    @Published var title: String = ""
    @Published var structureName: String = AppModel.defaultStructureName
    @Published var layoutKind: LayoutKind = .dense
    @Published var side: Int = 16
    @Published var sideManual: Bool = false

    // 背包预置方块（持久化，默认关闭）
    @Published var inventoryPresetEnabled: Bool =
        UserDefaults.standard.bool(forKey: "inventoryPresetEnabled") {
        didSet {
            UserDefaults.standard.set(
                inventoryPresetEnabled, forKey: "inventoryPresetEnabled")
        }
    }
    @Published var inventoryPresetBlockId: String = {
        let stored = UserDefaults.standard.string(
            forKey: "inventoryPresetBlockId") ?? ""
        return InventoryPreset.hiddenBlocks.contains { $0.id == stored }
            ? stored : "minecraft:structure_block"
    }() {
        didSet {
            UserDefaults.standard.set(
                inventoryPresetBlockId, forKey: "inventoryPresetBlockId")
        }
    }
    @Published var inventoryPresetSlot: Int = min(35, max(0,
        UserDefaults.standard.integer(forKey: "inventoryPresetSlot"))) {
        didSet {
            UserDefaults.standard.set(
                inventoryPresetSlot, forKey: "inventoryPresetSlot")
        }
    }
    @Published var inventoryPresetCount: Int = min(64, max(1,
        UserDefaults.standard.object(
            forKey: "inventoryPresetCount") as? Int ?? 1)) {
        didSet {
            UserDefaults.standard.set(
                inventoryPresetCount, forKey: "inventoryPresetCount")
        }
    }
    @Published var inventoryPresetStructureName: String =
        UserDefaults.standard.string(
            forKey: "inventoryPresetStructureName") ?? "" {
        didSet {
            UserDefaults.standard.set(
                inventoryPresetStructureName,
                forKey: "inventoryPresetStructureName")
        }
    }

    var inventoryPresetBlockLabel: String {
        InventoryPreset.label(for: inventoryPresetBlockId)
    }

    var inventoryPresetSlotLabel: String {
        inventoryPresetSlot < 9
            ? "快捷栏 \(inventoryPresetSlot + 1)"
            : "背包 \(inventoryPresetSlot - 8)"
    }

    // 导出执行状态
    @Published var exportingLabel: String? = nil
    @Published var exportProgress: Float = 0
    @Published var exportStage: String = ""
    @Published var lastExportedURL: URL? = nil
    private var exportTask: Task<Void, Never>? = nil
    private var exportCancelFlag: CancelFlag? = nil
    private var pendingExportKind: ExportKind? = nil
    private var injectSourceURL: URL? = nil

    // 播放 / 时间轴状态（tick 隔离在 PlaybackState，见上）
    let playback = PlaybackState()
    var playbackTick: Int {
        get { playback.tick }
        set { playback.tick = newValue }
    }
    @Published var isPlaying: Bool = false
    @Published var timelineOffsetPx: Double = 0
    @Published var pxPerTick: Double = 2
    var laneWidthPx: Double = 0
    private let player = NotePlayer()

    // 窗口/对话框状态
    @Published var showHelp = false
    @Published var showAbout = false
    @Published var showLibrarySheet = false
    @Published var showExportSheet = false
    @Published var showLibraryPane = true
    @Published var showExportPane = true
    // 预览轨道 Windows 窗口状态：关闭/最小化只隐藏，不销毁播放与滚动状态
    @Published var trackWindowVisible = true
    @Published var trackWindowMaximized = false
    @Published var trackWindowOffset = CGSize.zero
    @Published var importError: String? = nil
    var trackWindowOffsetBase = CGSize.zero
    @Published var trackWindowWidthFrac: CGFloat = 1
    @Published var trackWindowHeightFrac: CGFloat = 1
    var trackWindowWidthBase: CGFloat = 1
    var trackWindowHeightBase: CGFloat = 1
    @Published var trackWindowDragging = false
    @Published var showClearLibraryConfirm = false
    @Published var activeFileDialog: ActiveFileDialog? = nil
    @Published var showDocumentPicker = false
    /// 文件对话框 sheet 内部再弹系统选择器需单独绑定（根视图的会被 sheet 挡住）。
    @Published var showDialogDocumentPicker = false
    var documentPickerTypes: [UTType] = [.data]
    var documentPickerMulti = true
    private var documentPickerHandler: (([URL]) -> Void)? = nil

    init() {
        AppFiles.ensureDirectories()
        libraryEntries = LibraryStore.entries()
        recentExports = LibraryStore.recentExports()
        soundPackLabel = SampleBank.selectedPack() == "custom"
            ? "我的音色包" : "内置 CC0 音色"
        Task.detached(priority: .utility) {
            let bank = SampleBank.load()
            await MainActor.run { [weak self] in
                self?.sampleBank = bank
            }
        }
    }

    // MARK: - 派生数据

    private var cachedChannelsGeneration = -1
    private var cachedChannels: [ChannelInfo] = []

    var channels: [ChannelInfo] {
        if cachedChannelsGeneration == songGeneration {
            return cachedChannels
        }
        let value = (song?.channels ?? []).sorted { $0.channel < $1.channel }
        cachedChannelsGeneration = songGeneration
        cachedChannels = value
        return value
    }

    private var cachedTotalTicksKey: String = ""
    private var cachedTotalTicks: Int = 1

    var totalTicks: Int {
        guard let song = song else { return 1 }
        // 播放时界面每刻刷新，缓存避免对大曲反复全扫音符
        let key = "\(songGeneration)|\(speed)"
        if key == cachedTotalTicksKey { return cachedTotalTicks }
        let byDuration = Int((song.durationSec * Double(Self.ticksPerSecond)).rounded())
        let byNotes = song.notes.map { $0.gameTick }.max() ?? 0
        let raw = max(1, max(byDuration, byNotes))
        let value = max(1, Int((Double(raw) / max(speed, 0.1)).rounded()))
        cachedTotalTicksKey = key
        cachedTotalTicks = value
        return value
    }

    /// LaneCanvas 用的通道行号/信息索引，缓存避免每 tick 重建字典。
    struct LaneIndex {
        var rowIndex: [Int: Int]
        var infoByChannel: [Int: ChannelInfo]
    }

    private var cachedLaneIndexKey: String = ""
    private var cachedLaneIndex: LaneIndex? = nil

    var laneIndex: LaneIndex {
        let chans = channels
        let key = "\(songGeneration)|" +
            chans.map { "\($0.channel):\($0.minMidi)-\($0.maxMidi)" }.joined(separator: ",")
        if key == cachedLaneIndexKey, let cached = cachedLaneIndex {
            return cached
        }
        let value = LaneIndex(
            rowIndex: Dictionary(
                uniqueKeysWithValues: chans.enumerated().map {
                    ($0.element.channel, $0.offset)
                }
            ),
            infoByChannel: Dictionary(
                uniqueKeysWithValues: chans.map { ($0.channel, $0) }
            )
        )
        cachedLaneIndexKey = key
        cachedLaneIndex = value
        return value
    }

    var effectiveMuted: Set<Int> {
        Set(channels.filter { info in
            mutedChannels.contains(info.channel) ||
                (!soloChannels.isEmpty && !soloChannels.contains(info.channel))
        }.map { $0.channel })
    }

    private var cachedEstimateKey: String = ""
    private var cachedEstimate: Estimate? = nil

    var estimate: Estimate? {
        guard let song = song else { return nil }
        // 估算要全量去重生成命令字符串，播放刷新时必须走缓存
        let overridesKey = soundOverrides.keys.sorted()
            .map { "\($0)=\(soundOverrides[$0]?.id ?? "")" }.joined(separator: ",")
        let volumesKey = channelVolumes.keys.sorted()
            .map { "\($0)=\(channelVolumes[$0] ?? 1)" }.joined(separator: ",")
        let key = "\(songGeneration)|\(layoutKind)|\(side)|" +
            "\(effectiveMuted.sorted())|\(overridesKey)|\(transpose)|\(speed)|\(volumesKey)"
        if key == cachedEstimateKey { return cachedEstimate }
        let value = MusicExporter.estimate(song, previewOptions())
        cachedEstimateKey = key
        cachedEstimate = value
        return value
    }

    private func previewOptions() -> ExportOptions {
        ExportOptions(
            title: "preview",
            structureName: Self.defaultStructureName,
            layout: layoutKind,
            side: side,
            mutedChannels: effectiveMuted,
            soundOverrides: soundOverrides,
            transpose: transpose,
            speed: speed,
            channelVolumes: channelVolumes
        )
    }

    /// 自动占地：未手动改过边长时，选使塔高 <= 20 的最小候选边长。
    private var autoSideTask: Task<Void, Never>? = nil

    func refreshAutoSide() {
        guard let song = song, !sideManual else { return }
        let muted = effectiveMuted
        let overrides = soundOverrides
        let layout = layoutKind
        let generation = songGeneration
        autoSideTask?.cancel()
        autoSideTask = Task.detached(priority: .utility) {
            // 防抖：连点静音时合并计算，旧任务直接取消
            try? await Task.sleep(nanoseconds: 80_000_000)
            if Task.isCancelled { return }
            let chosen = Self.autoSideCandidates.first { candidate in
                MusicExporter.estimate(song, ExportOptions(
                    title: "preview",
                    structureName: Self.defaultStructureName,
                    layout: layout,
                    side: candidate,
                    mutedChannels: muted,
                    soundOverrides: overrides
                )).sizeY <= 20
            } ?? Self.autoSideCandidates.last
            await MainActor.run { [weak self] in
                // 换曲后旧任务的结果作废，不许回写新曲的边长
                guard let self = self, !self.sideManual,
                      self.songGeneration == generation,
                      let chosen = chosen else { return }
                self.side = chosen
            }
        }
    }

    // MARK: - 播放控制

    private func previewEvents(
        muted: Set<Int>? = nil,
        overrides: [Int: Sound]? = nil,
        volumes: [Int: Double]? = nil,
        transpose newTranspose: Int? = nil,
        speed newSpeed: Double? = nil
    ) -> [NoteEvent] {
        guard let song = song else { return [] }
        return MusicExporter.effectiveNotes(song, ExportOptions(
            title: "preview",
            structureName: Self.defaultStructureName,
            layout: layoutKind,
            side: side,
            mutedChannels: muted ?? effectiveMuted,
            soundOverrides: overrides ?? soundOverrides,
            transpose: newTranspose ?? transpose,
            speed: newSpeed ?? speed,
            channelVolumes: volumes ?? channelVolumes
        ))
    }

    func startPlayback(fromTick: Int? = nil) {
        startPlaybackWith(events: previewEvents(), fromTick: fromTick ?? playbackTick)
    }

    private func startPlaybackWith(events: [NoteEvent], fromTick: Int) {
        if events.isEmpty {
            if song == nil {
                status = "请先导入 MIDI 文件再试听"
            } else if song?.notes.isEmpty == true {
                status = "这首 MIDI 里没有音符"
            } else {
                status = "没有可试听的音符（可能全部通道被静音）"
            }
            isPlaying = false
            return
        }
        status = "试听中（\(events.count) 个音符）"
        let startTick = fromTick >= totalTicks ? 0 : max(fromTick, 0)
        playbackTick = startTick
        isPlaying = true
        player.play(
            events: events,
            fromTick: startTick,
            samples: sampleBank,
            onTick: { [weak self] tickNow in
                Task { @MainActor in self?.playbackTick = tickNow }
            },
            onDone: { [weak self] in
                Task { @MainActor in self?.isPlaying = false }
            }
        )
    }

    func stopPlayback() {
        player.stop()
        isPlaying = false
    }

    func seek(toTick tick: Int) {
        playbackTick = min(max(tick, 0), totalTicks)
        if isPlaying { startPlayback(fromTick: playbackTick) }
    }

    private func restartIfPlaying(
        newMuted: Set<Int>? = nil,
        newSolo: Set<Int>? = nil,
        newOverrides: [Int: Sound]? = nil,
        newVolumes: [Int: Double]? = nil,
        newTranspose: Int? = nil,
        newSpeed: Double? = nil
    ) {
        guard isPlaying else { return }
        let muted = newMuted ?? mutedChannels
        let solo = newSolo ?? soloChannels
        let effective = Set(channels.filter { info in
            muted.contains(info.channel) ||
                (!solo.isEmpty && !solo.contains(info.channel))
        }.map { $0.channel })
        startPlaybackWith(
            events: previewEvents(
                muted: effective, overrides: newOverrides, volumes: newVolumes,
                transpose: newTranspose, speed: newSpeed
            ),
            fromTick: playbackTick
        )
    }

    func toggleMute(_ channel: Int) {
        if mutedChannels.contains(channel) {
            mutedChannels.remove(channel)
        } else {
            mutedChannels.insert(channel)
        }
        restartIfPlaying(newMuted: mutedChannels)
    }

    func toggleSolo(_ channel: Int) {
        if soloChannels.contains(channel) {
            soloChannels.remove(channel)
        } else {
            soloChannels.insert(channel)
        }
        restartIfPlaying(newSolo: soloChannels)
    }

    func changeSound(info: ChannelInfo, newSound: Sound) {
        if newSound == info.defaultSound {
            soundOverrides.removeValue(forKey: info.channel)
        } else {
            soundOverrides[info.channel] = newSound
        }
        restartIfPlaying(newOverrides: soundOverrides)
    }

    func setChannelVolume(_ channel: Int, _ volume: Double) {
        if volume >= 0.999 {
            channelVolumes.removeValue(forKey: channel)
        } else {
            channelVolumes[channel] = volume
        }
    }

    func commitChannelVolume() {
        restartIfPlaying(newVolumes: channelVolumes)
    }

    func setTranspose(_ value: Int) {
        transpose = min(12, max(-12, value))
        restartIfPlaying(newTranspose: transpose)
    }

    func setSpeed(_ value: Double) {
        speed = (value * 20).rounded() / 20
        restartIfPlaying(newSpeed: speed)
    }

    // MARK: - 导入

    func loadFromBytes(displayName: String, bytes: Data) async {
        if isParsing { return }
        isParsing = true
        stopPlayback()
        status = "正在解析 \(displayName) …"
        do {
            let parsed = try await Task.detached(priority: .userInitiated) {
                try MidiEngine.parse(bytes, fileName: displayName)
            }.value
            await Task.detached(priority: .utility) {
                LibraryStore.add(
                    displayName: displayName, bytes: bytes,
                    noteCount: parsed.notes.count,
                    channelCount: parsed.channels.count,
                    durationSec: parsed.durationSec
                )
            }.value
            libraryEntries = LibraryStore.entries()
            song = parsed
            mutedChannels = []
            soloChannels = []
            soundOverrides = [:]
            channelVolumes = [:]
            transpose = 0
            speed = 1.0
            title = (parsed.fileName as NSString).deletingPathExtension
            if title.isEmpty { title = parsed.fileName }
            structureName = Self.defaultStructureName
            layoutKind = .dense
            sideManual = false
            side = 16
            playbackTick = 0
            isPlaying = false
            timelineOffsetPx = 0
            let parsedTotalTicks = max(
                1,
                max(Int((parsed.durationSec * Double(Self.ticksPerSecond)).rounded()),
                    parsed.notes.map { $0.gameTick }.max() ?? 0)
            )
            pxPerTick = min(3, max(0.25, 900.0 / Double(parsedTotalTicks)))
            status = "解析完成：\(parsed.fileName)，\(parsed.channels.count) 通道，" +
                "\(parsed.notes.count) 音符，时长 \(formatSeconds(parsed.durationSec))"
            refreshAutoSide()
        } catch {
            status = "解析失败：\(error.localizedDescription)（请确认是 .mid/.midi 文件）"
        }
        isParsing = false
    }

    /// 文件对话框选中的 MIDI 文件（可多选）：全部入曲库，第一首打开。
    func importMidiFiles(_ files: [URL]) {
        guard !files.isEmpty else { return }
        Task {
            var opened = false
            var added = 0
            var failed = 0
            for file in files {
                do {
                    let bytes = try Data(contentsOf: file)
                    let parsed = try await Task.detached(priority: .userInitiated) {
                        try MidiEngine.parse(bytes, fileName: file.lastPathComponent)
                    }.value
                    await Task.detached(priority: .utility) {
                        LibraryStore.add(
                            displayName: file.lastPathComponent, bytes: bytes,
                            noteCount: parsed.notes.count,
                            channelCount: parsed.channels.count,
                            durationSec: parsed.durationSec
                        )
                    }.value
                    added += 1
                    if !opened {
                        await loadFromBytes(
                            displayName: file.lastPathComponent, bytes: bytes
                        )
                        opened = true
                    }
                } catch {
                    failed += 1
                }
            }
            libraryEntries = LibraryStore.entries()
            if added == 0 {
                status = "打开失败：\(failed) 个文件都不是可解析的 MIDI（检查文件是否完整）"
            } else if files.count != 1 || added != 1 {
                status = "批量导入完成：\(added) 首已入曲库" +
                    (failed > 0 ? "，\(failed) 个文件解析失败已跳过" : "")
            }
        }
    }

    func importSoundPackFiles(_ files: [URL]) {
        Task {
            do {
                let payload: [(String, Data)] = try files.map {
                    ($0.lastPathComponent, try Data(contentsOf: $0))
                }
                let mapped = await Task.detached(priority: .utility) {
                    SampleBank.importPack(files: payload)
                }.value
                if mapped.isEmpty {
                    status = "音色包里没找到 harp/bass/guitar/bell/flute/bd/snare/hat 的 wav/mp3"
                } else {
                    sampleBank = await Task.detached(priority: .utility) {
                        SampleBank.load()
                    }.value
                    soundPackLabel = "我的音色包"
                    status = "音色包已导入：\(mapped.joined(separator: "、"))，试听已切换"
                }
            } catch {
                status = "音色包导入失败：\(error.localizedDescription)"
            }
        }
    }

    /// 外部打开（onOpenURL / 文档选择器）：归档进「导入」后打开。
    func openExternal(url: URL) {
        let archived = AppFiles.archiveCopy(of: url, into: AppFiles.importDir)
        let target = archived ?? url
        let scoped = target.startAccessingSecurityScopedResource()
        let bytes = try? Data(contentsOf: target)
        if scoped { target.stopAccessingSecurityScopedResource() }
        guard let bytes = bytes else {
            status = "打开失败：无法读取 \(url.lastPathComponent)"
            return
        }
        Task {
            await loadFromBytes(displayName: url.lastPathComponent, bytes: bytes)
        }
    }

    func openLibraryEntry(_ entry: LibraryEntry) {
        showLibrarySheet = false
        Task {
            if let bytes = try? Data(contentsOf: LibraryStore.fileFor(id: entry.id)) {
                await loadFromBytes(displayName: entry.displayName, bytes: bytes)
            } else {
                status = "曲库文件丢失：\(entry.displayName)"
                libraryEntries = LibraryStore.entries()
            }
        }
    }

    func removeLibraryEntry(_ entry: LibraryEntry) {
        LibraryStore.remove(id: entry.id)
        libraryEntries = LibraryStore.entries()
    }

    func clearLibrary() {
        LibraryStore.clearAll()
        libraryEntries = []
        status = "曲库已清空（原文件不受影响）"
    }

    // MARK: - 系统文档选择器（UIDocumentPicker）

    func presentDocumentPicker(
        types: [UTType],
        multi: Bool,
        inDialog: Bool = false,
        handler: @escaping ([URL]) -> Void
    ) {
        documentPickerTypes = types
        documentPickerMulti = multi
        documentPickerHandler = handler
        if inDialog {
            showDialogDocumentPicker = true
        } else {
            showDocumentPicker = true
        }
    }

    func documentPickerFinished(_ urls: [URL]) {
        let handler = documentPickerHandler
        documentPickerHandler = nil
        handler?(urls)
    }

    /// 文件对话框「从外部导入…」：系统选择器多选 -> 归档进应用区「导入」-> 回调。
    func externalImportForDialog(
        types: [UTType],
        completion: @escaping ([URL]) -> Void
    ) {
        presentDocumentPicker(types: types, multi: true, inDialog: true) { urls in
            let archived = urls.compactMap { url -> URL? in
                guard let copied = AppFiles.archiveCopy(
                    of: url, into: AppFiles.importDir) else { return nil }
                // 无后缀文件补 .mid，保证在对话框/曲库里可见
                if copied.pathExtension.isEmpty {
                    let renamed = copied.appendingPathExtension("mid")
                    if (try? FileManager.default.moveItem(
                        at: copied, to: renamed)) != nil {
                        return renamed
                    }
                }
                return copied
            }
            completion(archived)
            // 外部选完直接打开：不按扩展名过滤（很多 MIDI 文件名无后缀/哈希名），
            // 交给解析器按文件头校验，失败会在状态栏明确报错
            // 等系统选择器完全收起再关对话框/导入，避免 sheet 叠 sheet
            // 时关闭被吞、选完又回到空对话框（真机录屏复现）。
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                self.activeFileDialog = nil
                if archived.isEmpty {
                    self.status = "导入失败：选中的文件读不到（可能还在云端未下载）"
                    self.importError = self.status
                } else {
                    self.importMidiFiles(archived)
                }
            }
        }
    }

    static var midiTypes: [UTType] {
        var types: [UTType] = []
        if let mid = UTType(filenameExtension: "mid") { types.append(mid) }
        if let midi = UTType(filenameExtension: "midi") { types.append(midi) }
        types.append(.data)
        return types
    }

    static var soundPackTypes: [UTType] {
        var types: [UTType] = [.zip, .audio]
        if let ogg = UTType(filenameExtension: "ogg") { types.append(ogg) }
        return types
    }

    static var zipTypes: [UTType] { [.zip, .data] }

    // MARK: - 文件对话框入口

    func openImportDialog() {
        activeFileDialog = ActiveFileDialog(
            request: WinDialogRequest(
                title: "打开 MIDI 文件",
                mode: .open,
                multiSelect: true,
                types: [
                    WinFileType(label: "MIDI 文件 (*.mid;*.midi)",
                                extensions: ["mid", "midi"]),
                    WinFileType(label: "所有文件 (*.*)", extensions: []),
                ]
            ),
            action: .importMidi
        )
    }

    func openSoundPackDialog() {
        activeFileDialog = ActiveFileDialog(
            request: WinDialogRequest(
                title: "导入音色包",
                mode: .open,
                multiSelect: true,
                types: [
                    WinFileType(label: "音色包 (*.zip;*.ogg;*.wav;*.mp3)",
                                extensions: ["zip", "ogg", "wav", "mp3"]),
                    WinFileType(label: "所有文件 (*.*)", extensions: []),
                ]
            ),
            action: .soundPack
        )
    }

    func openSaveDialog(kind: ExportKind) {
        let baseName = sanitizeFileName(title, fallback: "音乐")
        let initialName: String
        let type: WinFileType
        switch kind {
        case .mcworld:
            initialName = "\(baseName).mcworld"
            type = WinFileType(label: "国际版世界 (*.mcworld)", extensions: ["mcworld"])
        case .flatWorld:
            initialName = "\(baseName)-平坦地图.zip"
            type = WinFileType(label: "网易版平坦地图 (*.zip)", extensions: ["zip"])
        case .structure:
            initialName = "\(baseName).mcstructure"
            type = WinFileType(label: "MC 结构文件 (*.mcstructure)",
                               extensions: ["mcstructure"])
        case .injectSave:
            initialName = "\(baseName)-注入副本.zip"
            type = WinFileType(label: "注入存档副本 (*.zip)", extensions: ["zip"])
        }
        pendingExportKind = kind
        activeFileDialog = ActiveFileDialog(
            request: WinDialogRequest(
                title: "导出" + kind.label,
                mode: .save,
                types: [type],
                initialFileName: initialName,
                confirmLabel: "保存"
            ),
            action: .saveExport
        )
    }

    func launchExport(kind: ExportKind) {
        showExportSheet = false
        exportFormat = kind
        guard song != nil else {
            status = "请先导入 MIDI 文件"
            return
        }
        if kind == .injectSave {
            pendingExportKind = kind
            activeFileDialog = ActiveFileDialog(
                request: WinDialogRequest(
                    title: "选择要注入的解密存档",
                    mode: .open,
                    types: [
                        WinFileType(label: "解密存档 (*.zip)", extensions: ["zip"]),
                        WinFileType(label: "所有文件 (*.*)", extensions: []),
                    ]
                ),
                action: .pickInjectSave
            )
        } else {
            openSaveDialog(kind: kind)
        }
    }

    func fileDialogConfirm(_ files: [URL]) {
        let action = activeFileDialog?.action
        activeFileDialog = nil
        switch action {
        case .importMidi:
            importMidiFiles(files)
        case .soundPack:
            importSoundPackFiles(files)
        case .pickInjectSave:
            if let source = files.first {
                injectSourceURL = source
                status = "已选择存档 \(source.lastPathComponent)，请选择注入副本的保存位置"
                // 等当前 sheet 关完再弹保存对话框，同帧替换 item 会被 SwiftUI 合并吞掉
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
                    self?.openSaveDialog(kind: .injectSave)
                }
            }
        case .saveExport:
            if let destination = files.first, let kind = pendingExportKind {
                executeExport(kind: kind, destination: destination)
            }
        case nil:
            break
        }
    }

    func externalImportTypes(for action: FileAction) -> [UTType] {
        switch action {
        case .importMidi: return Self.midiTypes
        case .soundPack: return Self.soundPackTypes
        case .pickInjectSave, .saveExport: return Self.zipTypes
        }
    }

    // MARK: - 导出执行

    private func buildExportOptions(kind: ExportKind) -> ExportOptions {
        let fallbackTitle = song.map {
            ($0.fileName as NSString).deletingPathExtension
        } ?? "音乐"
        return ExportOptions(
            title: title.isEmpty ? (fallbackTitle.isEmpty ? "音乐" : fallbackTitle) : title,
            structureName: structureName.isEmpty
                ? Self.defaultStructureName : structureName,
            layout: layoutKind,
            side: side,
            mutedChannels: effectiveMuted,
            soundOverrides: soundOverrides,
            transpose: transpose,
            speed: speed,
            channelVolumes: channelVolumes,
            syntax: commandStyle.resolve(isMcWorld: kind == .mcworld),
            inventoryPreset: InventoryPreset(
                enabled: inventoryPresetEnabled,
                blockId: inventoryPresetBlockId,
                slot: inventoryPresetSlot,
                count: inventoryPresetCount,
                structureName: inventoryPresetStructureName
            )
        )
    }

    private nonisolated static func levelDatTemplate() throws -> Data {
        let url = Bundle.main.url(forResource: "level", withExtension: "dat")
            ?? Bundle.main.url(forResource: "level", withExtension: "dat",
                               subdirectory: "Resources")
        if let url = url { return try Data(contentsOf: url) }
        if let data = EmbeddedResources.data("level.dat") { return data }
        throw EngineError("内置 level.dat 模板缺失")
    }

    func executeExport(kind: ExportKind, destination: URL) {
        guard let currentSong = song else {
            status = "请先导入 MIDI 文件"
            return
        }
        if exportingLabel != nil { return }
        let options = buildExportOptions(kind: kind)
        let sourceURL = injectSourceURL
        exportingLabel = {
            switch kind {
            case .mcworld: return "正在生成国际版存档…"
            case .flatWorld: return "正在生成平坦地图…"
            case .structure: return "正在生成结构文件…"
            case .injectSave: return "正在注入存档副本…"
            }
        }()
        exportProgress = 0
        exportStage = "准备导出…"
        let flag = CancelFlag()
        exportCancelFlag = flag
        exportTask = Task.detached(priority: .userInitiated) { [weak self] in
            var lastFraction: Float = -1
            var lastStage = ""
            let progress: ExportProgress = { fraction, stage in
                let clamped = min(1, max(0, fraction))
                if stage != lastStage || clamped - lastFraction >= 0.005 ||
                    clamped >= 1 {
                    lastFraction = clamped
                    lastStage = stage
                    Task { @MainActor in
                        self?.exportProgress = clamped
                        self?.exportStage = stage
                    }
                }
            }
            do {
                let output: Data
                switch kind {
                case .mcworld:
                    output = try MusicExporter.buildMcWorld(
                        song: currentSong, opt: options,
                        levelDatTemplate: try Self.levelDatTemplate(),
                        onProgress: progress,
                        checkCancelled: { try flag.check() }
                    )
                case .flatWorld:
                    output = try MusicExporter.buildFlatWorldZip(
                        song: currentSong, opt: options,
                        levelDatTemplate: try Self.levelDatTemplate(),
                        onProgress: progress,
                        checkCancelled: { try flag.check() }
                    )
                case .structure:
                    output = try MusicExporter.buildStructure(
                        song: currentSong, opt: options,
                        onProgress: progress,
                        checkCancelled: { try flag.check() }
                    )
                case .injectSave:
                    guard let sourceURL = sourceURL else {
                        throw EngineError("尚未选择要注入的存档 zip")
                    }
                    let saveBytes = try Data(contentsOf: sourceURL)
                    output = try MusicExporter.injectIntoSaveZip(
                        saveZip: saveBytes, song: currentSong, opt: options,
                        onProgress: progress,
                        checkCancelled: { try flag.check() }
                    )
                }
                try flag.check()
                try FileManager.default.createDirectory(
                    at: destination.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                try output.write(to: destination, options: .atomic)
                await MainActor.run {
                    guard let self = self else { return }
                    self.exportProgress = 1
                    self.lastExportedURL = destination
                    LibraryStore.recordExport(
                        fileName: destination.lastPathComponent,
                        kindLabel: kind.label
                    )
                    self.recentExports = LibraryStore.recentExports()
                    switch kind {
                    case .mcworld:
                        self.status = "国际版 \(destination.lastPathComponent) 已导出到「导出」文件夹，进游戏按塔边按钮播放"
                    case .flatWorld:
                        self.status = "平坦地图 \(destination.lastPathComponent) 已导出到「导出」文件夹"
                    case .structure:
                        self.status = "\(destination.lastPathComponent) 已导出到「导出」文件夹"
                    case .injectSave:
                        self.status = "注入副本 \(destination.lastPathComponent) 已导出到「导出」文件夹（原存档未改动）"
                    }
                    self.exportingLabel = nil
                    self.exportTask = nil
                    self.exportCancelFlag = nil
                }
            } catch is CancellationError {
                await MainActor.run {
                    self?.status = "导出已取消"
                    self?.exportingLabel = nil
                    self?.exportTask = nil
                    self?.exportCancelFlag = nil
                }
            } catch {
                await MainActor.run {
                    self?.status = "导出失败：\(error.localizedDescription)"
                    self?.exportingLabel = nil
                    self?.exportTask = nil
                    self?.exportCancelFlag = nil
                }
            }
        }
    }

    func cancelExport() {
        exportCancelFlag?.cancel()
        exportTask?.cancel()
    }

    // MARK: - 时间轴缩放

    func zoomBy(_ factor: Double) {
        let oldZoom = pxPerTick
        let newZoom = min(24, max(0.1, oldZoom * factor))
        timelineOffsetPx = clampTimelineOffset(
            timelineOffsetPx * newZoom / oldZoom
        )
        pxPerTick = newZoom
    }

    func zoomToFit() {
        let available = laneWidthPx > 0 ? laneWidthPx : 900
        pxPerTick = min(24, max(0.05, available / Double(totalTicks)))
        timelineOffsetPx = 0
    }

    func clampTimelineOffset(_ offset: Double) -> Double {
        let contentWidth = Double(totalTicks) * pxPerTick
        let maxOffset = max(0, contentWidth - max(laneWidthPx, 0))
        return min(max(offset, 0), maxOffset)
    }

    // MARK: - 音色包

    func useBuiltinPack() {
        SampleBank.selectPack("builtin")
        soundPackLabel = "内置 CC0 音色"
        Task.detached(priority: .utility) { [weak self] in
            let bank = SampleBank.load()
            await MainActor.run { self?.sampleBank = bank }
        }
        status = "试听音色已切回内置 CC0"
    }

    // MARK: - 菜单批量编辑

    func unmuteAll() {
        mutedChannels = []
        restartIfPlaying(newMuted: [])
    }

    func muteAll() {
        mutedChannels = Set(channels.map { $0.channel })
        restartIfPlaying(newMuted: mutedChannels)
    }

    func clearSolo() {
        soloChannels = []
        restartIfPlaying(newSolo: [])
    }

    func resetSounds() {
        soundOverrides = [:]
        restartIfPlaying(newOverrides: [:])
    }

    func resetVolumes() {
        channelVolumes = [:]
        restartIfPlaying(newVolumes: [:])
    }

    func resetTransposeSpeed() {
        transpose = 0
        speed = 1.0
        restartIfPlaying(newTranspose: 0, newSpeed: 1.0)
    }
}

// MARK: - 纯函数工具（与安卓一致）

func formatSeconds(_ seconds: Double) -> String {
    let total = max(0, Int(seconds.rounded()))
    return String(format: "%d:%02d", total / 60, total % 60)
}

func formatTickTime(_ tick: Int) -> String {
    formatSeconds(Double(max(tick, 0)) / Double(AppModel.ticksPerSecond))
}

func sanitizeFileName(_ rawName: String, fallback: String) -> String {
    let invalid = CharacterSet(charactersIn: "\\/:*?\"<>|")
    let cleaned = rawName
        .trimmingCharacters(in: .whitespacesAndNewlines)
        .components(separatedBy: invalid)
        .joined(separator: "_")
    return cleaned.isEmpty ? fallback : cleaned
}

/// GM program（0 基）所属乐器家族名，仅用于轨道头展示。
func gmFamilyName(_ program: Int) -> String {
    let families = [
        "钢琴", "半音打击", "风琴", "吉他", "贝斯", "弦乐", "合奏", "铜管",
        "簧管", "木管", "合成主音", "合成垫", "合成效果", "民族乐器", "打击乐", "音效",
    ]
    let index = program / 8
    return families.indices.contains(index) ? families[index] : "乐器"
}
