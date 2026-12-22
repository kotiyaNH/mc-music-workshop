import SwiftUI
import UniformTypeIdentifiers

/// MC 工坊窗口：把曲库/当前播放的 MIDI 导出为命令方块音乐
/// （国际版 .mcworld / 网易版平坦地图 zip / .mcstructure /
/// 注入解密存档副本）。
/// 引擎为 ios/App 复制过来的 MidiEngine + MusicExporter 等 5 文件，
/// 导出语义与旧 MC 工坊（及安卓版）一致；混音台的静音/独奏、
/// 通道音量、移调在选中曲即当前播放曲时带入导出。

private enum WorkshopExportKind: String, CaseIterable, Identifiable {
    case mcworld, flatWorld, structure, injectSave
    var id: String { rawValue }
    var label: String {
        switch self {
        case .mcworld: return "国际版 .mcworld（塔预生成）"
        case .flatWorld: return "网易版平坦地图 zip"
        case .structure: return ".mcstructure 结构文件"
        case .injectSave: return "注入存档副本…"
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
            return "选解密存档 zip，把音乐结构注入生成副本，原存档不动；"
                + "语法按上方「命令语法」选择。"
        }
    }
    var icon: String {
        switch self {
        case .mcworld: return "globe"
        case .flatWorld: return "map"
        case .structure: return "cube.box"
        case .injectSave: return "archivebox"
        }
    }
    func fileName(base: String) -> String {
        switch self {
        case .mcworld: return "\(base).mcworld"
        case .flatWorld: return "\(base)-平坦地图.zip"
        case .structure: return "\(base).mcstructure"
        case .injectSave: return "\(base)-注入音乐.zip"
        }
    }
}

/// 导出取消标志（后台线程读、主线程写）。
private final class WorkshopCancelFlag {
    private let lock = NSLock()
    private var cancelled = false
    func cancel() {
        lock.lock(); cancelled = true; lock.unlock()
    }
    func check() throws {
        lock.lock(); let value = cancelled; lock.unlock()
        if value { throw CancellationError() }
    }
}

/// 导出记录（开始菜单磁贴直达工坊底部查看）：最近 10 条，
/// UserDefaults 持久化，只记文件名/格式/时间不存文件本体。
struct WorkshopExportRecord: Codable, Identifiable {
    var id = UUID()
    let fileName: String
    let kindLabel: String
    let date: Date
}

struct WorkshopShareFile: Identifiable {
    let id = UUID()
    let url: URL
}

@MainActor
final class WorkshopStore: ObservableObject {
    static let defaultStructureName = "mystructure:音乐"
    static let autoSideCandidates = [8, 12, 16, 20, 24, 32]

    // 导出设置（命令样式与旧 MC 工坊共用同一持久化 key）
    @Published var commandStyle: CommandStyle =
        CommandStyle(rawValue: UserDefaults.standard.string(
            forKey: "commandStyle") ?? "") ?? .follow {
        didSet {
            UserDefaults.standard.set(commandStyle.rawValue,
                                      forKey: "commandStyle")
        }
    }
    @Published var layoutKind: LayoutKind =
        UserDefaults.standard.bool(forKey: "workshopLayoutSpiral")
            ? .spiral : .dense {
        didSet {
            UserDefaults.standard.set(layoutKind == .spiral,
                                      forKey: "workshopLayoutSpiral")
        }
    }
    @Published var side: Int =
        UserDefaults.standard.object(forKey: "workshopSide") as? Int ?? 16 {
        didSet { UserDefaults.standard.set(side, forKey: "workshopSide") }
    }
    @Published var sideManual: Bool =
        UserDefaults.standard.bool(forKey: "workshopSideManual") {
        didSet {
            UserDefaults.standard.set(sideManual,
                                      forKey: "workshopSideManual")
        }
    }
    @Published var title: String = ""
    @Published var structureName: String =
        UserDefaults.standard.string(forKey: "workshopStructureName")
            ?? WorkshopStore.defaultStructureName {
        didSet {
            UserDefaults.standard.set(structureName,
                                      forKey: "workshopStructureName")
        }
    }
    /// 音色覆盖（通道 -> 音色），换曲清空。
    @Published var soundOverrides: [Int: Sound] = [:]
    /// 多音色叠加（默认关，叠加音色默认铃铛，设置持久化）。
    @Published var layerEnabled: Bool =
        UserDefaults.standard.bool(forKey: "workshopLayerEnabled") {
        didSet {
            UserDefaults.standard.set(layerEnabled,
                                      forKey: "workshopLayerEnabled")
        }
    }
    @Published var layerSound: Sound =
        Sound(rawValue: UserDefaults.standard.string(
            forKey: "workshopLayerSound") ?? "") ?? .bell {
        didSet {
            UserDefaults.standard.set(layerSound.rawValue,
                                      forKey: "workshopLayerSound")
        }
    }
    /// 背包预置方块（默认关，设置持久化）。
    @Published var presetEnabled: Bool =
        UserDefaults.standard.bool(forKey: "workshopPresetEnabled") {
        didSet {
            UserDefaults.standard.set(presetEnabled,
                                      forKey: "workshopPresetEnabled")
        }
    }
    @Published var presetBlockId: String =
        UserDefaults.standard.string(forKey: "workshopPresetBlock")
            ?? "minecraft:structure_block" {
        didSet {
            UserDefaults.standard.set(presetBlockId,
                                      forKey: "workshopPresetBlock")
        }
    }
    @Published var presetSlot: Int =
        UserDefaults.standard.object(forKey: "workshopPresetSlot") as? Int
            ?? 0 {
        didSet {
            UserDefaults.standard.set(presetSlot,
                                      forKey: "workshopPresetSlot")
        }
    }
    @Published var presetCount: Int =
        UserDefaults.standard.object(forKey: "workshopPresetCount") as? Int
            ?? 1 {
        didSet {
            UserDefaults.standard.set(presetCount,
                                      forKey: "workshopPresetCount")
        }
    }

    // 解析 / 估算状态
    @Published private(set) var parsed: MidiSong?
    @Published private(set) var parsedSongID: String?
    @Published private(set) var isParsing = false
    @Published private(set) var parseError: String?
    @Published private(set) var estimate: Estimate?

    // 导出执行状态
    @Published private(set) var exportingLabel: String?
    @Published private(set) var exportProgress: Float = 0
    @Published private(set) var exportStage: String = ""
    @Published var status: String?
    @Published var shareFile: WorkshopShareFile?
    @Published private(set) var exportRecords: [WorkshopExportRecord] = {
        guard let data = UserDefaults.standard.data(
                forKey: "workshopExportRecords"),
              let decoded = try? JSONDecoder().decode(
                [WorkshopExportRecord].self, from: data)
        else { return [] }
        return decoded
    }()

    private func recordExport(fileName: String, kindLabel: String) {
        exportRecords.insert(WorkshopExportRecord(
            fileName: fileName, kindLabel: kindLabel, date: Date()), at: 0)
        exportRecords = Array(exportRecords.prefix(10))
        if let data = try? JSONEncoder().encode(exportRecords) {
            UserDefaults.standard.set(data, forKey: "workshopExportRecords")
        }
    }

    func clearExportRecords() {
        exportRecords = []
        UserDefaults.standard.removeObject(forKey: "workshopExportRecords")
    }

    private var parseTask: Task<Void, Never>?
    private var estimateTask: Task<Void, Never>?
    private var exportTask: Task<Void, Never>?
    private var exportCancelFlag: WorkshopCancelFlag?

    // MARK: - 解析当前选中曲

    func load(song: Song?) {
        guard let song else {
            parseTask?.cancel()
            parsed = nil
            parsedSongID = nil
            parseError = nil
            estimate = nil
            isParsing = false
            return
        }
        if parsedSongID == song.id, parsed != nil || isParsing { return }
        parseTask?.cancel()
        estimateTask?.cancel()
        title = ""
        soundOverrides = [:]
        parsed = nil
        estimate = nil
        parseError = nil
        parsedSongID = song.id
        isParsing = true
        let url = song.url
        let fileName = url.lastPathComponent
        parseTask = Task { [weak self] in
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    let data = try Data(contentsOf: url)
                    return try MidiEngine.parse(data, fileName: fileName)
                }.value
                guard let self, self.parsedSongID == song.id else { return }
                self.parsed = result
                self.isParsing = false
            } catch {
                guard let self, self.parsedSongID == song.id else { return }
                self.parseError = "解析失败：\(error.localizedDescription)"
                self.isParsing = false
            }
        }
    }

    // MARK: - 估算（含自动占地：塔高 <= 20 的最小候选边长，同旧版）

    func refreshEstimate(muted: Set<Int>, transpose: Int,
                         volumes: [Int: Double]) {
        guard let song = parsed else {
            estimate = nil
            return
        }
        let layout = layoutKind
        let overrides = soundOverrides
        let layerEnabled = layerEnabled
        let layerSound = layerSound
        let manual = sideManual
        let currentSide = side
        estimateTask?.cancel()
        estimateTask = Task { [weak self] in
            // 防抖：连点静音/拖边长时合并计算
            try? await Task.sleep(nanoseconds: 150_000_000)
            if Task.isCancelled { return }
            let computed = await Task.detached(priority: .utility) {
                () -> (Estimate, Int) in
                func options(_ side: Int) -> ExportOptions {
                    ExportOptions(
                        title: "preview",
                        structureName: WorkshopStore.defaultStructureName,
                        layout: layout, side: side,
                        mutedChannels: muted,
                        soundOverrides: overrides,
                        transpose: transpose, channelVolumes: volumes,
                        layerEnabled: layerEnabled, layerSound: layerSound)
                }
                // 与安卓同口径：粗估块数 -> autoSide 公式定边长，
                // 最多两次估算，不再逐候选试算。
                var est = MusicExporter.estimate(song, options(currentSide))
                var chosenSide = currentSide
                if !manual {
                    chosenSide = MusicExporter.autoSide(
                        blocks: est.blocks, layout: layout)
                    if chosenSide != currentSide {
                        est = MusicExporter.estimate(song, options(chosenSide))
                    }
                }
                return (est, chosenSide)
            }.value
            guard let self, !Task.isCancelled else { return }
            if !self.sideManual { self.side = computed.1 }
            self.estimate = computed.0
        }
    }

    // MARK: - 导出（后台队列 + 进度/阶段 + 取消，完成后走系统分享）

    fileprivate func export(kind: WorkshopExportKind, songTitle: String,
                muted: Set<Int>, transpose: Int, volumes: [Int: Double],
                saveURL: URL? = nil) {
        guard let song = parsed else {
            status = "请先选择一首曲目"
            return
        }
        if exportingLabel != nil { return }
        let fallbackTitle = songTitle.isEmpty ? "音乐" : songTitle
        let options = ExportOptions(
            title: title.isEmpty ? fallbackTitle : title,
            structureName: structureName.isEmpty
                ? Self.defaultStructureName : structureName,
            layout: layoutKind,
            side: side,
            mutedChannels: muted,
            soundOverrides: soundOverrides,
            transpose: transpose,
            speed: 1.0,
            channelVolumes: volumes,
            syntax: commandStyle.resolve(isMcWorld: kind == .mcworld),
            inventoryPreset: InventoryPreset(
                enabled: presetEnabled,
                blockId: presetBlockId,
                slot: min(35, max(0, presetSlot)),
                count: min(64, max(1, presetCount)),
                structureName: ""),
            layerEnabled: layerEnabled,
            layerSound: layerSound)
        let fileName = kind == .injectSave
            ? kind.fileName(base: Self.sanitizeFileName(
                saveURL?.deletingPathExtension().lastPathComponent
                    ?? options.title, fallback: "存档"))
            : kind.fileName(
                base: Self.sanitizeFileName(options.title, fallback: "音乐"))
        exportingLabel = "正在生成\(kind.label)…"
        exportProgress = 0
        exportStage = "准备导出…"
        status = nil
        let flag = WorkshopCancelFlag()
        exportCancelFlag = flag
        exportTask = Task.detached(priority: .userInitiated) { [weak self] in
            var lastFraction: Float = -1
            var lastStage = ""
            let progress: ExportProgress = { fraction, stage in
                let clamped = min(1, max(0, fraction))
                if stage != lastStage || clamped - lastFraction >= 0.005
                    || clamped >= 1 {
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
                        song: song, opt: options,
                        levelDatTemplate: try Self.levelDatTemplate(),
                        onProgress: progress,
                        checkCancelled: { try flag.check() })
                case .flatWorld:
                    output = try MusicExporter.buildFlatWorldZip(
                        song: song, opt: options,
                        levelDatTemplate: try Self.levelDatTemplate(),
                        onProgress: progress,
                        checkCancelled: { try flag.check() })
                case .structure:
                    output = try MusicExporter.buildStructure(
                        song: song, opt: options,
                        onProgress: progress,
                        checkCancelled: { try flag.check() })
                case .injectSave:
                    guard let saveURL else {
                        throw EngineError("没有选存档文件")
                    }
                    let size = (try? saveURL.resourceValues(
                        forKeys: [.fileSizeKey]).fileSize) ?? 0
                    if size > 1024 * 1024 * 1024 {
                        throw EngineError("存档太大了（超过 1GB），无法注入")
                    }
                    progress(0.02, "读取存档…")
                    output = try MusicExporter.injectIntoSaveZip(
                        saveZip: try Data(contentsOf: saveURL),
                        song: song, opt: options,
                        onProgress: progress,
                        checkCancelled: { try flag.check() })
                }
                try flag.check()
                let dir = FileManager.default.temporaryDirectory
                    .appendingPathComponent("WorkshopExports", isDirectory: true)
                try FileManager.default.createDirectory(
                    at: dir, withIntermediateDirectories: true)
                let destination = dir.appendingPathComponent(fileName)
                try output.write(to: destination, options: .atomic)
                await MainActor.run {
                    guard let self else { return }
                    self.exportProgress = 1
                    self.status = "\(fileName) 已生成，在分享面板里存到「文件」或发给游戏。"
                    self.exportingLabel = nil
                    self.exportTask = nil
                    self.exportCancelFlag = nil
                    self.recordExport(fileName: fileName,
                                      kindLabel: kind.label)
                    self.shareFile = WorkshopShareFile(url: destination)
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

    private nonisolated static func levelDatTemplate() throws -> Data {
        if let data = EmbeddedResources.data("level.dat") { return data }
        throw EngineError("内置 level.dat 模板缺失")
    }

    private nonisolated static func sanitizeFileName(
        _ rawName: String, fallback: String
    ) -> String {
        let invalid = CharacterSet(charactersIn: "\\/:*?\"<>|")
        let cleaned = rawName
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: invalid)
            .joined(separator: "_")
        return cleaned.isEmpty ? fallback : cleaned
    }
}

struct WorkshopView: View {
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var engine: PlayerEngine
    @EnvironmentObject private var ui: UIState
    @Environment(\.colorScheme) private var scheme
    @StateObject private var store = WorkshopStore()
    /// nil = 跟随当前播放曲；非 nil = 在工坊里手动选的曲库曲目
    @State private var selectedSongID: String?

    private var pal: Palette { Palette(isDark: scheme == .dark) }

    private var effectiveSong: Song? {
        if let selectedSongID,
           let song = library.songs.first(where: { $0.id == selectedSongID }) {
            return song
        }
        return engine.currentSong
    }

    /// 选中曲即当前播放曲时，混音台设置（静音/独奏/通道音量/移调）带入导出；
    /// 选了别的曲则原样导出，不串上一首的混音设置。
    private var followsMixer: Bool {
        guard let song = effectiveSong else { return false }
        return engine.currentSong?.id == song.id
    }

    private var effectiveMuted: Set<Int> {
        guard followsMixer, let parsed = store.parsed else { return [] }
        var result = engine.mutedChannels
        if !engine.soloChannels.isEmpty {
            for info in parsed.channels
            where !engine.soloChannels.contains(info.channel) {
                result.insert(info.channel)
            }
        }
        return result
    }

    private var effectiveTranspose: Int {
        followsMixer ? engine.transpose : 0
    }

    private var effectiveVolumes: [Int: Double] {
        followsMixer
            ? engine.channelVolumes.mapValues { Double($0) } : [:]
    }

    private var estimateKey: String {
        let muted = effectiveMuted.sorted().map(String.init)
            .joined(separator: ",")
        let volumes = effectiveVolumes.keys.sorted()
            .map { "\($0)=\(effectiveVolumes[$0] ?? 1)" }
            .joined(separator: ",")
        let overrides = store.soundOverrides.keys.sorted()
            .map { "\($0)=\(store.soundOverrides[$0]?.rawValue ?? "")" }
            .joined(separator: ",")
        return "\(store.parsedSongID ?? "-")|\(store.parsed != nil)|"
            + "\(store.layoutKind)|\(store.sideManual ? store.side : 0)|"
            + "\(muted)|\(effectiveTranspose)|\(volumes)|\(overrides)|"
            + "\(store.presetEnabled)|\(store.layerEnabled)|"
            + "\(store.layerSound.rawValue)"
    }

    var body: some View {
        // 宽屏（≥640）两列模块、窄屏单列；GeometryReader 只取
        // 宽度判定列数，ScrollView 负责纵向滚动（高度不锁死）。
        GeometryReader { geo in
        ScrollViewReader { proxy in
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if geo.size.width >= 640 {
                    HStack(alignment: .top, spacing: 12) {
                        VStack(alignment: .leading, spacing: 12) {
                            songSection
                            if effectiveSong != nil {
                                layoutSection
                                namePresetSection
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                        VStack(alignment: .leading, spacing: 12) {
                            if effectiveSong != nil {
                                channelsSection
                                layerSection
                                estimateSection
                                exportSection
                            }
                            recordsSection
                                .id("exportRecords")
                        }
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                    }
                } else {
                    songSection
                    if effectiveSong != nil {
                        layoutSection
                        namePresetSection
                        channelsSection
                        layerSection
                        estimateSection
                        exportSection
                    }
                    recordsSection
                        .id("exportRecords")
                }
                if let status = store.status {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(status.hasPrefix("导出失败") ? pal.danger
                                  : status.hasPrefix("导出已取消")
                                      ? pal.faint : pal.green)
                            .frame(width: 6, height: 6)
                        Text(status)
                            .font(.system(size: 12))
                            .foregroundStyle(
                                status.hasPrefix("导出失败") ? pal.danger
                                    : status.hasPrefix("导出已取消")
                                        ? pal.secondary : pal.green)
                    }
                    .transition(.opacity)
                }
            }
            .padding(Layout.page)
            .padding(.bottom, 24)
            .frame(maxWidth: .infinity, alignment: .leading)
            .animation(.easeInOut(duration: 0.2), value: store.status)
        }
        .scrollDismissesKeyboard(.interactively)
        .onAppear { focusRecordsIfNeeded(proxy) }
        .onChange(of: ui.workshopFocusRecords) { _, _ in
            focusRecordsIfNeeded(proxy)
        }
        }
        }
        .background(pal.windowBG)
        .keyboardDoneBar()
        .onAppear { store.load(song: effectiveSong) }
        .onChange(of: effectiveSong?.id) { _, _ in
            store.load(song: effectiveSong)
        }
        .task(id: estimateKey) {
            store.refreshEstimate(muted: effectiveMuted,
                                  transpose: effectiveTranspose,
                                  volumes: effectiveVolumes)
        }
        .sheet(item: $store.shareFile) { file in
            ShareSheet(items: [file.url])
        }
    }

    // MARK: - 曲目

    private var songSection: some View {
        ModuleCard(number: "01", title: "曲目", pal: pal,
                   entranceIndex: 0) {
        if let song = effectiveSong {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "cube.box.fill")
                    .font(.system(size: 22))
                    .foregroundStyle(pal.accent)
                    .overlay(alignment: .topTrailing) {
                        if followsMixer {
                            Circle().fill(pal.green)
                                .frame(width: 7, height: 7)
                                .offset(x: 3, y: -3)
                        }
                    }
                VStack(alignment: .leading, spacing: 3) {
                    Text(song.title)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(pal.text)
                        .lineLimit(2)
                    Text(song.subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(pal.secondary)
                    if let parsed = store.parsed {
                        let exported = parsed.channels.filter {
                            !effectiveMuted.contains($0.channel)
                        }.count
                        Text("声部 \(parsed.channels.count) 个 · 导出 \(exported) 个"
                             + (followsMixer
                                ? "（静音/独奏/音量/移调跟随混音台）"
                                : "（非当前播放曲，原样导出）"))
                            .font(.system(size: 11))
                            .foregroundStyle(pal.secondary)
                    } else if store.isParsing {
                        Text("正在解析 MIDI…")
                            .font(.system(size: 11))
                            .foregroundStyle(pal.secondary)
                    } else if let parseError = store.parseError {
                        Text(parseError)
                            .font(.system(size: 11))
                            .foregroundStyle(pal.danger)
                    }
                }
                Spacer()
                songMenu
            }
            .padding(12)
            .background(pal.panelAlt,
                        in: RoundedRectangle(cornerRadius: 14))
        } else {
            Text("还没有选曲目：先在曲库播放一首，或从下面点选一首导出。")
                .font(.system(size: 12))
                .foregroundStyle(pal.secondary)
            if library.songs.isEmpty {
                Text("曲库是空的，用开始菜单或曲库窗口的「导入」添加 MIDI 文件。")
                    .font(.system(size: 12))
                    .foregroundStyle(pal.faint)
            } else {
                VStack(spacing: 0) {
                    ForEach(library.songs) { song in
                        Button {
                            selectedSongID = song.id
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "music.note")
                                    .foregroundStyle(pal.accent)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(song.title)
                                        .font(.system(size: 13))
                                        .foregroundStyle(pal.text)
                                        .lineLimit(1)
                                    Text(song.subtitle)
                                        .font(.system(size: 11))
                                        .foregroundStyle(pal.secondary)
                                }
                                Spacer()
                            }
                            .padding(.vertical, 8)
                            .padding(.horizontal, 10)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        if song.id != library.songs.last?.id {
                            Divider().overlay(pal.border)
                        }
                    }
                }
                .background(pal.panelAlt,
                            in: RoundedRectangle(cornerRadius: 14))
            }
        }
        }
    }

    private var songMenu: some View {
        Menu {
            Button {
                selectedSongID = nil
            } label: {
                Label("跟随当前播放",
                      systemImage: selectedSongID == nil
                          ? "checkmark" : "play.circle")
            }
            Divider()
            ForEach(library.songs) { song in
                Button {
                    selectedSongID = song.id
                } label: {
                    if selectedSongID == song.id {
                        Label(song.title, systemImage: "checkmark")
                    } else {
                        Text(song.title)
                    }
                }
            }
        } label: {
            Label("换一首", systemImage: "music.note.list")
                .font(.system(size: 12))
        }
        .buttonStyle(ChipButtonStyle(pal: pal))
        .fixedSize()
    }

    // MARK: - 声部与音色覆盖

    @ViewBuilder
    private var channelsSection: some View {
        if let parsed = store.parsed {
            ModuleCard(number: "04", title: "声部", pal: pal,
                       entranceIndex: 3) {
            VStack(alignment: .leading, spacing: 6) {
                Text("共 \(parsed.channels.count) 个声部 · "
                     + "\(parsed.notes.count) 个音符 · 点音色名可切换覆盖")
                    .font(.system(size: 11))
                    .foregroundStyle(pal.secondary)
                ForEach(parsed.channels, id: \.channel) { ch in
                    HStack(spacing: 8) {
                        Text("通道 \(ch.channel + 1)")
                            .font(.system(size: 12))
                            .foregroundStyle(pal.secondary)
                            .keyText()
                            .frame(width: 56, alignment: .leading)
                        Menu {
                            ForEach(Sound.allCases, id: \.rawValue) { sound in
                                Button {
                                    if sound == ch.defaultSound {
                                        store.soundOverrides[ch.channel] = nil
                                    } else {
                                        store.soundOverrides[ch.channel] =
                                            sound
                                    }
                                } label: {
                                    if (store.soundOverrides[ch.channel]
                                            ?? ch.defaultSound) == sound {
                                        Label(sound.label,
                                              systemImage: "checkmark")
                                    } else {
                                        Text(sound.label)
                                    }
                                }
                            }
                        } label: {
                            HStack(spacing: 4) {
                                if store.soundOverrides[ch.channel] != nil {
                                    Circle().fill(pal.green)
                                        .frame(width: 6, height: 6)
                                }
                                Text((store.soundOverrides[ch.channel]
                                        ?? ch.defaultSound).label)
                                    .font(.system(size: 12,
                                                  weight: store.soundOverrides[ch.channel] != nil
                                                      ? .semibold : .regular))
                                    .foregroundStyle(
                                        store.soundOverrides[ch.channel] != nil
                                            ? pal.green : pal.accent)
                            }
                        }
                        .frame(width: 84, alignment: .leading)
                        Text("\(ch.noteCount) 音符")
                            .font(.system(size: 12))
                            .foregroundStyle(pal.secondary)
                        Spacer()
                    }
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(store.soundOverrides[ch.channel] != nil
                                    ? pal.greenSoft : Color.clear,
                                in: RoundedRectangle(cornerRadius: 10))
                    .animation(.easeInOut(duration: 0.2),
                               value: store.soundOverrides[ch.channel])
                }
            }
            }
        }
    }

    // MARK: - 导出设置

    private var layoutSection: some View {
        ModuleCard(number: "02", title: "语法布局", pal: pal,
                   entranceIndex: 1) {
        VStack(alignment: .leading, spacing: 10) {
            sectionLabel("命令语法")
            CapsuleTabs(
                options: [(.follow, "跟随格式"), (.netease, "网易旧语法"),
                          (.international, "国际新语法")],
                selection: $store.commandStyle, pal: pal)
            Text(store.commandStyle.detail)
                .font(.system(size: 11))
                .foregroundStyle(pal.secondary)

            sectionLabel("摆放")
            CapsuleTabs(
                options: [(.dense, "紧凑满铺"), (.spiral, "螺旋")],
                selection: $store.layoutKind, pal: pal)
            Text(store.layoutKind == .dense
                 ? "每层填满、层末升格反向，占地小、塔更矮。"
                 : "螺旋上升塔，占地更大、外观好看，适合短歌。")
                .font(.system(size: 11))
                .foregroundStyle(pal.secondary)

            HStack {
                Text("占地边长 \(store.side)×\(store.side)"
                     + (store.sideManual ? "（手动）" : "（自动）"))
                    .font(.system(size: 12))
                    .foregroundStyle(pal.secondary)
                Spacer()
                Text("自动")
                    .font(.system(size: 11))
                    .foregroundStyle(pal.secondary)
                Toggle("自动", isOn: Binding(
                    get: { !store.sideManual },
                    set: { if $0 { store.sideManual = false } }))
                    .labelsHidden()
                    .tint(pal.green)
            }
            Slider(
                value: Binding(
                    get: { Double(store.side) },
                    set: { newValue in
                        store.side = min(32, max(8,
                            Int((newValue / 2).rounded()) * 2))
                        store.sideManual = true
                    }),
                in: 8...32, step: 2)
                .tint(pal.accent)
        }
        }
    }

    private var namePresetSection: some View {
        ModuleCard(number: "03", title: "名称与预置", pal: pal,
                   entranceIndex: 2) {
        VStack(alignment: .leading, spacing: 10) {
            sectionLabel("名称")
            TextField(effectiveSong?.title ?? "歌名", text: $store.title)
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
                .submitLabel(.next)
            TextField("结构名", text: $store.structureName)
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
                .submitLabel(.done)
            Text("歌名留空用曲目标题；结构名是结构方块里加载用的名字，"
                 + "默认 \(WorkshopStore.defaultStructureName)。")
                .font(.system(size: 11))
                .foregroundStyle(pal.secondary)

            sectionLabel("背包预置方块")
            Toggle("导出世界时预置隐藏方块到背包",
                   isOn: $store.presetEnabled)
                .font(.system(size: 12))
                .tint(pal.green)
            if store.presetEnabled {
                Picker("方块", selection: $store.presetBlockId) {
                    ForEach(InventoryPreset.hiddenBlocks) { block in
                        Text(block.label).tag(block.id)
                    }
                }
                .pickerStyle(.menu)
                Stepper("背包格 \(store.presetSlot)（0-8 快捷栏）",
                        value: $store.presetSlot, in: 0...35)
                    .font(.system(size: 12))
                Stepper("数量 \(store.presetCount)",
                        value: $store.presetCount, in: 1...64)
                    .font(.system(size: 12))
            }
        }
        }
    }

    // MARK: - 多音色叠加

    private var layerSection: some View {
        ModuleCard(number: "05", title: "多音色叠加", pal: pal,
                   entranceIndex: 4) {
        VStack(alignment: .leading, spacing: 10) {
            Toggle("非鼓音符额外叠加一层音色",
                   isOn: $store.layerEnabled)
                .font(.system(size: 12))
                .tint(pal.green)
            sectionLabel("叠加音色")
            CapsuleTabs(
                options: [Sound.harp, .bell, .guitar, .bass, .flute]
                    .map { ($0, $0.label) },
                selection: $store.layerSound, pal: pal)
                .disabled(!store.layerEnabled)
                .opacity(store.layerEnabled ? 1 : 0.45)
            Text("开启后每个非鼓音符再叠一条所选音色（与原音色相同"
                 + "时不重复，鼓不叠加），两条音量各除以 √2 分摊，"
                 + "总响度基本不变；命令数随之增加，见下方估算。")
                .font(.system(size: 11))
                .foregroundStyle(pal.secondary)
            if store.layerEnabled, let estimate = store.estimate {
                Text(layerEstimateText(estimate))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(pal.green)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: store.layerEnabled)
        }
    }

    private func layerEstimateText(_ estimate: Estimate) -> String {
        let base = estimate.baseEvents
        let events = estimate.events
        guard base > 0 else {
            return "叠加后命令 \(events) 条（叠加前 \(base) 条）"
        }
        let percent = Double(events - base) / Double(base) * 100
        return "叠加后命令 \(events) 条（叠加前 \(base) 条，"
            + String(format: "+%.1f%%", percent) + "）"
    }

    // MARK: - 估算

    private var estimateSection: some View {
        ModuleCard(number: "06", title: "估算", pal: pal,
                   entranceIndex: 5) {
        VStack(alignment: .leading, spacing: 4) {
            if let estimate = store.estimate {
                Text("命令方块约 \(estimate.blocks) 个 · 命令 \(estimate.events) 条")
                    .font(.system(size: 12))
                    .foregroundStyle(pal.text)
                if store.layerEnabled {
                    Text(layerEstimateText(estimate))
                        .font(.system(size: 12))
                        .foregroundStyle(pal.green)
                }
                Text("尺寸 \(estimate.sizeX)×\(estimate.sizeY)×\(estimate.sizeZ)"
                     + "（塔高 \(estimate.sizeY) 格）")
                    .font(.system(size: 12))
                    .foregroundStyle(pal.text)
            } else {
                Text(store.isParsing ? "解析完成后显示方块数与尺寸"
                                     : "估算不可用")
                    .font(.system(size: 12))
                    .foregroundStyle(pal.secondary)
            }
            Text("防爆音：同一刻同音色同音高的叠音自动合并成一条命令，"
                 + "音量按能量叠加并封顶 1.0，多轨齐奏也不会爆音削波；"
                 + "合并还减少命令数、减轻游戏卡顿。")
                .font(.system(size: 11))
                .foregroundStyle(pal.secondary)
                .padding(.top, 2)
        }
        }
    }

    // MARK: - 导出

    private var exportSection: some View {
        ModuleCard(number: "07", title: "导出", pal: pal,
                   entranceIndex: 6) {
        VStack(alignment: .leading, spacing: 10) {
            if let exportingLabel = store.exportingLabel {
                VStack(alignment: .leading, spacing: 6) {
                    Text(exportingLabel)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(pal.text)
                    GradientProgressBar(
                        fraction: Double(store.exportProgress), pal: pal,
                        height: 8)
                    HStack {
                        Text(store.exportStage)
                            .font(.system(size: 11))
                            .foregroundStyle(pal.secondary)
                        Spacer()
                        Text("\(Int(store.exportProgress * 100))%")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(pal.green)
                            .contentTransition(.numericText())
                    }
                    Button(role: .destructive) {
                        store.cancelExport()
                    } label: {
                        Label("取消导出", systemImage: "xmark.circle")
                    }
                    .buttonStyle(ChipButtonStyle(pal: pal, danger: true))
                }
                .padding(12)
                .background(pal.panelAlt,
                            in: RoundedRectangle(cornerRadius: 14))
            } else {
                ForEach(WorkshopExportKind.allCases) { kind in
                    Button {
                        if kind == .injectSave {
                            // 注入存档：先选解密存档 zip（副本只读，
                            // 生成注入副本另存），选完自动开导，
                            // 与安卓流程一致。
                            if store.parsed == nil {
                                store.status =
                                    "导出失败：先选一首曲目并等解析完成，再注入存档"
                            } else if store.exportingLabel != nil {
                                store.status =
                                    "正在导出，等当前导出完成后再注入存档"
                            } else {
                                let types = [UTType.zip]
                                    + [UTType(filenameExtension: "mcworld")]
                                        .compactMap { $0 }
                                DocumentPicker.shared.present(
                                    types: types, allowsMultiple: false
                                ) { result in
                                    switch result {
                                    case .success(let urls):
                                        guard let url = urls.first
                                        else { return }
                                        store.export(
                                            kind: kind,
                                            songTitle:
                                                effectiveSong?.title ?? "",
                                            muted: effectiveMuted,
                                            transpose: effectiveTranspose,
                                            volumes: effectiveVolumes,
                                            saveURL: url)
                                    case .failure(let error):
                                        if (error as NSError).code
                                            != NSUserCancelledError {
                                            store.status =
                                                "导出失败：\(error.localizedDescription)"
                                        }
                                    }
                                }
                            }
                        } else {
                            store.export(
                                kind: kind,
                                songTitle: effectiveSong?.title ?? "",
                                muted: effectiveMuted,
                                transpose: effectiveTranspose,
                                volumes: effectiveVolumes)
                        }
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: kind.icon)
                                .font(.system(size: 18))
                                .foregroundStyle(kind == .mcworld
                                                 ? pal.onAccent : pal.accent)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(kind.label)
                                    .font(.system(size: 13, weight: .semibold))
                                    .lineLimit(2)
                                    .minimumScaleFactor(0.85)
                                    .foregroundStyle(kind == .mcworld
                                                     ? pal.onAccent : pal.text)
                                Text(kind.detail)
                                    .font(.system(size: 11))
                                    .foregroundStyle(kind == .mcworld
                                                     ? pal.onAccent
                                                         .opacity(0.8)
                                                     : pal.secondary)
                                    .multilineTextAlignment(.leading)
                            }
                            Spacer()
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            kind == .mcworld ? pal.playGreen : pal.glassFill,
                            in: RoundedRectangle(cornerRadius: 22,
                                                style: .continuous))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PressScaleButtonStyle())
                    .disabled(store.parsed == nil)
                    .opacity(store.parsed == nil ? 0.5 : 1)
                }
            }
        }
        .animation(.easeInOut(duration: 0.25),
                   value: store.exportingLabel != nil)
        }
    }

    /// 开始菜单「导出记录」磁贴：打开工坊后滚到记录区并清标志
    private func focusRecordsIfNeeded(_ proxy: ScrollViewProxy) {
        guard ui.workshopFocusRecords else { return }
        ui.workshopFocusRecords = false
        DispatchQueue.main.async {
            withAnimation(.easeInOut(duration: 0.3)) {
                proxy.scrollTo("exportRecords", anchor: .top)
            }
        }
    }

    private var recordsSection: some View {
        ModuleCard(number: "08", title: "导出记录", pal: pal,
                   entranceIndex: 7,
                   trailing: {
                       if !store.exportRecords.isEmpty {
                           Button("清空") { store.clearExportRecords() }
                               .font(.system(size: 11))
                               .foregroundStyle(pal.secondary)
                               .buttonStyle(.plain)
                       }
                   }) {
        VStack(alignment: .leading, spacing: 6) {
            if store.exportRecords.isEmpty {
                Text("还没有导出记录，导出成功后会记在这里（最近 10 条）。")
                    .font(.system(size: 11))
                    .foregroundStyle(pal.faint)
            } else {
                ForEach(store.exportRecords) { record in
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(pal.green)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(record.fileName)
                                .font(.system(size: 12))
                                .foregroundStyle(pal.text)
                                .lineLimit(2)
                                .minimumScaleFactor(0.85)
                            Text(record.kindLabel)
                                .font(.system(size: 10))
                                .foregroundStyle(pal.faint)
                                .lineLimit(1)
                        }
                        Spacer()
                        Text(record.date.formatted(
                            .dateTime.month().day().hour().minute()
                                .locale(Locale(identifier: "zh_CN"))))
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(pal.faint)
                            .fixedSize()
                    }
                    .padding(.vertical, 6)
                    .padding(.horizontal, 10)
                    .background(pal.panelAlt,
                                in: RoundedRectangle(cornerRadius: 10))
                    .transition(.opacity.combined(
                        with: .move(edge: .top)))
                }
            }
        }
        .animation(.snappy(duration: 0.3),
                   value: store.exportRecords.map(\.id))
        }
    }

    /// 模块内子标签：字距小标签，与 ModuleHeader 同体系降一级
    private func sectionLabel(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold))
            .tracking(1.5)
            .foregroundStyle(pal.secondary)
    }
}
