import SwiftUI
import UIKit

/// 后台下载唤起钩子（W5）：系统因后台 URLSession
/// 事件拉起进程时回调此处——存 completionHandler
/// 待下载收尾后由 catalog 调用（不调用系统会收紧
/// 后台时间），并触碰 catalog 单例确保同
/// identifier 的后台 session 重建、接回在途任务。
final class MIDIPlayerAppDelegate: NSObject,
    UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        handleEventsForBackgroundURLSession
            identifier: String,
        completionHandler: @escaping () -> Void
    ) {
        // 上一次唤起的 handler 还没被调用就又来
        // 一次：先把旧的调用掉再存新的，旧版直接
        // 覆盖，旧 handler 永不调用、系统收紧
        // 后台时间且违反后台 session 约定。
        if let previous = CoreSoundFontBackgroundEvents
            .completionHandler {
            CoreSoundFontBackgroundEvents
                .completionHandler = nil
            previous()
        }
        CoreSoundFontBackgroundEvents.completionHandler =
            completionHandler
        // 回调在主线程；catalog 为 @MainActor 隔离
        MainActor.assumeIsolated {
            _ = CoreSoundFontCatalog.shared
        }
    }
}

extension CorePlayer {
    /// 点播入口（library 版）：只做断点取值，
    /// 其余全委托 CorePlayer 单 load 版统一
    /// 口径。旧版先 setQueue(autoplay:false)
    /// 触发一次解析、紧接着 load(resume) 第二
    /// 次解析（队列未变才跳过前者），且点当前
    /// 曲也整曲重载；单 load 版队列就地对齐、
    /// 当前曲只接管队列不重载。
    func playFromLibrary(_ track: CoreTrack,
                         queue tracks: [CoreTrack],
                         library: CoreLibrary,
                         autoplay: Bool = true) {
        playFromLibrary(
            track, queue: tracks,
            resumePosition: library.resumePosition(for: track),
            autoplay: autoplay)
    }
}

@main
struct MIDIPlayerApp: App {
    @UIApplicationDelegateAdaptor(MIDIPlayerAppDelegate.self)
    private var appDelegate
    @StateObject private var library: CoreLibrary
    @StateObject private var engine: CorePlayer
    // 音色目录/下载/导入归 CoreSoundFontCatalog（单例，
    // 与 DesktopStore 同口径注入）；选用走
    // CorePlayer.setSoundFont/setSoundMode，id 一律 Core id。
    @StateObject private var catalog = CoreSoundFontCatalog.shared
    @StateObject private var ui = UIState()
    @StateObject private var desktop = DesktopStore.shared
    @AppStorage("themeModeV3") private var themeModeRaw = ThemeMode.system.rawValue
    /// 外部文件待确认：onOpenURL 先弹确认
    /// （文件名+将发生的动作），确认才分发；
    /// 压缩包同样先确认。
    @State private var pendingExternalFile:
        PendingExternalFile?

    private struct PendingExternalFile {
        enum Kind {
            case midi
            case soundFont
            case syncPack
            case archive
        }
        var url: URL
        var kind: Kind
        var fileName: String { url.lastPathComponent }
        var title: String {
            switch kind {
            case .midi: return "导入播放？"
            case .soundFont: return "启用音色？"
            case .syncPack: return "合并同步包？"
            case .archive: return "导入压缩包？"
            }
        }
        var actionTitle: String {
            switch kind {
            case .midi: return "导入播放"
            case .soundFont: return "启用音色"
            case .syncPack: return "合并同步包"
            case .archive: return "导入压缩包"
            }
        }
        var confirmRole: ButtonRole? {
            switch kind {
            case .syncPack: return .destructive
            case .midi, .soundFont, .archive: return nil
            }
        }
        var message: String {
            switch kind {
            case .midi:
                return "「\(fileName)」将导入曲库"
                    + "并开始播放。"
            case .soundFont:
                return "「\(fileName)」将导入音色库"
                    + "并启用为当前音色。"
            case .syncPack:
                return "「\(fileName)」将合并同步包，"
                    + "覆盖收藏与播放列表。"
            case .archive:
                return "「\(fileName)」将按内容导入："
                    + "曲目导入播放、音色启用、同步包"
                    + "合并覆盖收藏与播放列表，MC 存档"
                    + "送工坊再确认。"
            }
        }
    }

    /// 启动装配只跑一次：SwiftUI 可多次构造 App
    /// 结构体，旧版每次 init 都新建 CoreLibrary
    /// （触发全库扫描 reload）+ catalog.reload()
    /// + 重复注册通知观察者，启动重复 reload
    /// 且观察者越积越多。实例与装配静态复用，
    /// StateObject 仍持有同一对实例。
    @MainActor private static var bootstrapped:
        (library: CoreLibrary, engine: CorePlayer)?

    init() {
        if let existing = Self.bootstrapped {
            _library = StateObject(wrappedValue: existing.library)
            _engine = StateObject(wrappedValue: existing.engine)
            return
        }
        let library = CoreLibrary()
        let engine = CorePlayer()
        let catalog = CoreSoundFontCatalog.shared
        catalog.reload()
        // selectedSoundFont 旧 id（builtin-* / 含 .sf2 文件名 /
        // 旧绝对路径）归一为 Core id 落盘；库已不存在（自定义
        // 文件被删等）回退随包库。未下载的目录库在 items 内，
        // 保留选中，下载完成回调再同步引擎生效。
        let normalizedID = CoreSoundFontCatalog.normalizedCoreID(
            engine.soundFontID)
        if catalog.item(forCoreID: normalizedID) == nil {
            engine.setSoundFont(id: CoreSoundFontLocator.builtinID)
        } else if normalizedID != engine.soundFontID {
            engine.setSoundFont(id: normalizedID)
        }
        // 最近播放 / 断点保存走 CoreLibrary（旧数据同键兼容）
        engine.onTrackStarted = { [weak library] track in
            library?.recordPlayed(track)
        }
        engine.onPositionTick = { [weak library] track, pos in
            library?.saveResume(track: track, position: pos)
        }
        // 下载校验落盘后：正选中该库才同步引擎重建
        // （音色页 onAppear 会以同一口径重设此回调）。
        catalog.onDownloadFinished = { [weak engine] coreID in
            guard let engine,
                  CoreSoundFontCatalog.normalizedCoreID(
                      engine.soundFontID) == coreID else { return }
            if let item = CoreSoundFontCatalog.shared
                .item(forCoreID: coreID),
               !CoreSoundFontCatalog.shared.canLoad(item) {
                engine.setSoundFont(
                    id: CoreSoundFontLocator.builtinID)
                CoreSoundFontCatalog.shared.errorMessage =
                    "音色库「\(item.shortName)」下载后"
                    + "无法加载，已回退 TimGM6mb，"
                    + "可删除后重新下载。"
                return
            }
            engine.setSoundFont(id: coreID)
            // 未下载时模式被临时降级音符盒、偏好仍存
            // 真实乐器：下载完成切回（设置页承诺完成
            // 前回退、完成后自动生效）。用户已手动切
            // 音符盒时落盘偏好为音符盒，不误切。
            if engine.soundMode == .noteBlock,
               UserDefaults.standard.string(
                   forKey: "playbackSoundModeV1")
                   == CoreSoundMode.soundFont.rawValue {
                engine.setSoundMode(.soundFont)
            }
        }
        // P5 队列共用收尾：重命名/删除通知统一清队列
        // 旧 id 条目。当前曲重命名不移除（调用方 load
        // 新曲时 Core 队列槽位就地换新）；非当前曲旧
        // 条目指向已移动文件，必须移除防上下首串位。
        // CorePlayer 无队列条目替换 API，移除后该槽
        // 位消失（上下首跳过它），不播错曲。
        NotificationCenter.default.addObserver(
            forName: .coreLibraryTrackRenamed,
            object: nil, queue: .main) { [weak engine] note in
            guard let oldID = note.userInfo?["oldID"] as? String
            else { return }
            // 编辑草稿按 songID 存：重命名换 id
            // 必须迁移，否则未导出改动成孤儿丢失
            // （当前曲重命名同样要迁，故不设守卫）
            if let renamed = note.userInfo?["newTrack"]
                as? CoreTrack {
                MidiEditorDraftStore.migrate(
                    from: oldID, to: renamed.id,
                    title: renamed.title)
            }
            Task { @MainActor [weak engine] in
                guard let engine,
                      engine.currentTrack?.id != oldID
                else { return }
                engine.removeFromQueue(trackID: oldID)
            }
        }
        NotificationCenter.default.addObserver(
            forName: .coreLibraryTrackDeleted,
            object: nil, queue: .main) { [weak engine] note in
            guard let trackID = note.userInfo?["trackID"]
                      as? String
            else { return }
            Task { @MainActor [weak engine] in
                guard let engine else { return }
                engine.removeFromQueue(trackID: trackID)
            }
        }
        // SF2 预载：启动后台整库加载选中库，
        // 首次切真实乐器不等加载（27.8.38）
        engine.preloadSoundFont()
        Self.bootstrapped = (library: library, engine: engine)
        _library = StateObject(wrappedValue: library)
        _engine = StateObject(wrappedValue: engine)
    }

    var body: some Scene {
        WindowGroup {
            UI2RootContainer()
                .environmentObject(library)
                .environmentObject(engine)
                .environmentObject(engine.playbackClock)
                .environmentObject(catalog)
                .environmentObject(ui)
                .environmentObject(desktop)
                // 默认 themeModeV3=system → nil 跟随系统实时切换；
                // 手动选浅/深才固定。旧 key themeModeV2 的 dark
                // 不再读取，不会锁死。
                .preferredColorScheme(
                    ThemeMode(rawValue: themeModeRaw)?.colorScheme)
                // 导航/底栏与状态栏同源：手动深/浅固定、跟随系统
                // 传 nil 实时跟随，切换即时全界面生效。
                .toolbarColorScheme(
                    ThemeMode(rawValue: themeModeRaw)?.colorScheme,
                    for: .navigationBar, .tabBar, .bottomBar)
                .onAppear {
                    // 落盘值失效（旧版/损坏）归一跟随系统，
                    // 防设置页主题三档无一选中
                    if ThemeMode(rawValue: themeModeRaw) == nil {
                        themeModeRaw = ThemeMode.system.rawValue
                    }
                }
                .onOpenURL { url in
                    // 外部文件先确认再分发：文件名+
                    // 将发生的动作（导入播放/启用
                    // 音色/合并同步包覆盖收藏播放
                    // 列表）明示，取消不导入；压缩包
                    // 同样先确认（MC 存档确认后送工坊
                    // 再确认）。
                    let ext = url.pathExtension.lowercased()
                    if ["zip", "mcworld", "mcpack", "mcaddon",
                        "7z", "rar"].contains(ext) {
                        pendingExternalFile =
                            PendingExternalFile(
                                url: url, kind: .archive)
                    } else if ["sf2", "sf3", "dls"].contains(ext) {
                        pendingExternalFile =
                            PendingExternalFile(
                                url: url, kind: .soundFont)
                    } else if ext == "json" {
                        pendingExternalFile =
                            PendingExternalFile(
                                url: url, kind: .syncPack)
                    } else {
                        pendingExternalFile =
                            PendingExternalFile(
                                url: url, kind: .midi)
                    }
                }
                .confirmationDialog(
                    pendingExternalFile?.title ?? "导入？",
                    isPresented: Binding(
                        get: { pendingExternalFile != nil },
                        set: {
                            if !$0 {
                                pendingExternalFile = nil
                            }
                        }),
                    titleVisibility: .visible) {
                    if let pending = pendingExternalFile {
                        Button(pending.actionTitle,
                               role: pending.confirmRole) {
                            pendingExternalFile = nil
                            dispatchExternalFile(
                                at: pending.url)
                        }
                    }
                    Button("取消", role: .cancel) {
                        pendingExternalFile = nil
                    }
                } message: {
                    Text(pendingExternalFile?.message ?? "")
                }
        }
    }

    /// 外部文件现有分发（确认后/压缩包直达）：
    /// 压缩包先探包（存档/MIDI/音色/同步包
    /// 分流，mcpack/mcaddon/7z/rar 明示文案）、
    /// MIDI（含无扩展名/kar/rmi，靠 MThd 头
    /// 判定）、SF2、同步包 JSON；成败都明说，
    /// 不静默吞。
    private func dispatchExternalFile(at url: URL) {
        let ext = url.pathExtension.lowercased()
        if ["zip", "mcworld", "mcpack", "mcaddon",
            "7z", "rar"].contains(ext) {
            Task { @MainActor in
                await SharedArchiveImporter.handle(
                    url: url, library: library,
                    catalog: catalog) { message in
                    library.errorMessage = message
                }
            }
        } else if ["sf2", "sf3", "dls"].contains(ext) {
            importSoundFont(at: url)
        } else if ext == "json" {
            importSyncPack(at: url)
        } else {
            Task { @MainActor in
                await importSharedMIDI(at: url)
            }
        }
    }

    /// 外部分享单曲 MIDI（P3 后台导入 + P7 回执）：
    /// 新曲导入即播且不弹窗（播放本身即回执）；
    /// 重复导入只明示不重播、不边播边弹窗；
    /// 同名改名/失败走 errorMessage 明示。
    @MainActor
    private func importSharedMIDI(at url: URL) async {
        let knownIDs = Set(library.tracks.map(\.id))
        let imported = await library.importFilesAsync(at: [url])
        let notice = library.errorMessage
        guard let track = imported.first else {
            if notice == nil {
                library.errorMessage =
                    "导入失败：不是有效的 MIDI 文件"
            }
            return
        }
        if knownIDs.contains(track.id) {
            // 重复：notice 已含「已在曲库中」明示，
            // 不重播当前播放、不再叠弹窗。
            if notice == nil {
                library.errorMessage = "已在曲库中，未重复导入："
                    + library.displayTitle(for: track)
            }
            return
        }
        library.errorMessage = notice
        engine.playFromLibrary(
            track, queue: library.tracks, library: library)
    }

    /// 外部分享同步包 JSON：与设置页同一合并口径。
    private func importSyncPack(at url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer {
            if scoped { url.stopAccessingSecurityScopedResource() }
        }
        do {
            catalog.reload()
            library.flushMemory()
            let report = try LibrarySyncStore.importJSON(
                try readLibrarySyncFile(at: url),
                tracks: library.tracks,
                localFontIDs: Set(catalog.items.map(\.legacyID)))
            library.reloadAfterSyncImport()
            // P1：warnings/未匹配明示，不报假成功。
            library.errorMessage = report.summaryText
        } catch {
            library.errorMessage =
                "同步包导入失败：" + error.localizedDescription
        }
    }

    /// 外部打开 .sf2：入库后校验可加载才选用。catalog 导入
    /// 不改选中，校验失败不误选（库保留在列表里）；
    /// 导入本身失败由 catalog.errorMessage 经根容器 Alert 明说。
    private func importSoundFont(at url: URL) {
        // W5：走后台版（哈希去重+拷贝后台），外部
        // 分享大 SF2 不再卡主线程/拖播放调度；
        // 校验选用回主线程接。
        Task { @MainActor in
            guard let item = await catalog
                .importFileAsync(at: url) else { return }
            if let bankURL = catalog.url(for: item),
               CoreSoundFontLocator.canLoad(url: bankURL) {
                engine.setSoundFont(id: item.id)
                engine.setSoundMode(.soundFont)
            } else {
                catalog.errorMessage =
                    "音色库已导入但无法加载，未选用"
            }
        }
    }
}

// MARK: - 压缩包探包导入（P2）

/// 分享/选择器进来的压缩包先探内容再分流：
///  - 有 level.dat -> 世界存档，走现有
///    WCMcFolderStore.importArchive 只读识别
///    （WorkshopCore 接口只读调用，不改其实现）；
///  - 只有 .mid/.sf2/同步包 JSON -> 逐个抽取走
///    现有导入链并汇总回执；
///  - mcpack/mcaddon 附加包、7z/rar 明示文案，
///    不再误报「没找到 level.dat」。
/// 抽取防路径穿越：条目名只取最后一段并剥 / 与 \，
/// 符号链接条目跳过，落点恒在临时抽取目录内。
/// 曲库/存档选择器可复用 handle（同一入口）。
enum SharedArchiveImporter {

    struct Extracted {
        var directory: URL
        var midiFiles: [URL] = []
        var soundFonts: [URL] = []
        var syncPacks: [URL] = []
        var notes: [String] = []
    }

    enum ProbeOutcome {
        case saveArchive
        case extracted(Extracted)
        case message(String)
    }

    private static let maxEntries = 5_000
    private static let maxTotalBytes = 1_073_741_824
    private static let maxPerKind = 200

    @MainActor
    static func handle(
        url: URL, library: CoreLibrary,
        catalog: CoreSoundFontCatalog,
        notice: @escaping (String) -> Void
    ) async {
        let scoped = url.startAccessingSecurityScopedResource()
        let outcome = await Task.detached(
            priority: .userInitiated) {
            probe(url: url)
        }.value
        switch outcome {
        case .message(let text):
            if scoped { url.stopAccessingSecurityScopedResource() }
            notice(text)
        case .saveArchive:
            // 安全作用域交由 importArchive 的后台任务在读取结束后释放
            WCMcFolderStore.shared.importArchive(
                at: url, securityScoped: scoped)
            notice("已识别为世界存档压缩包，导入中，"
                + "去工坊导出步选「存档里已有的音乐」看识别结果")
        case .extracted(let extracted):
            if scoped { url.stopAccessingSecurityScopedResource() }
            defer {
                try? FileManager.default
                    .removeItem(at: extracted.directory)
            }
            var lines: [String] = []
            if !extracted.midiFiles.isEmpty {
                let knownIDs = Set(library.tracks.map(\.id))
                let imported = await library.importFilesAsync(
                    at: extracted.midiFiles)
                let fresh = imported.filter {
                    !knownIDs.contains($0.id)
                }
                lines.append(
                    "MIDI：新导入 \(fresh.count) 首"
                        + (imported.count > fresh.count
                            ? "，已在曲库 \(imported.count - fresh.count) 首未重复"
                            : ""))
                if let message = library.errorMessage {
                    lines.append(message)
                    library.errorMessage = nil
                }
            }
            for font in extracted.soundFonts {
                catalog.errorMessage = nil
                if let item = await catalog
                    .importFileAsync(at: font) {
                    lines.append("音色库已导入：「\(item.shortName)」"
                        + (catalog.errorMessage.map {
                            "（\($0)）"
                        } ?? ""))
                    catalog.errorMessage = nil
                } else {
                    lines.append("音色库「\(font.lastPathComponent)」"
                        + "导入失败："
                        + (catalog.errorMessage ?? "未知原因"))
                    catalog.errorMessage = nil
                }
            }
            for pack in extracted.syncPacks {
                do {
                    catalog.reload()
                    library.flushMemory()
                    let report = try LibrarySyncStore.importJSON(
                        try readLibrarySyncFile(at: pack),
                        tracks: library.tracks,
                        localFontIDs: Set(
                            catalog.items.map(\.legacyID)))
                    library.reloadAfterSyncImport()
                    lines.append(report.summaryText)
                } catch {
                    lines.append("同步包「\(pack.lastPathComponent)」"
                        + "导入失败："
                        + error.localizedDescription)
                }
            }
            lines.append(contentsOf: extracted.notes)
            notice(lines.isEmpty
                ? "压缩包里没有可导入的 MIDI/音色/同步包。"
                : "压缩包导入回执：\n"
                    + lines.joined(separator: "\n"))
        }
    }

    /// 后台探包+抽取（nonisolated）：只读压缩包、
    /// 只写临时抽取目录。
    nonisolated static func probe(url: URL) -> ProbeOutcome {
        let ext = url.pathExtension.lowercased()
        let name = url.lastPathComponent
        guard let handle = try? FileHandle(forReadingFrom: url),
              let magic = try? handle.read(upToCount: 6),
              magic.count >= 4 else {
            return .message("读不到「\(name)」，请重新分享导入。")
        }
        try? handle.close()
        let is7z = magic.prefix(6) == Data(
            [0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C])
        let isRar = magic.prefix(4) == Data(
            [0x52, 0x61, 0x72, 0x21])
        if is7z || isRar || ext == "7z" || ext == "rar" {
            return .message(
                "「\(name)」是 .\(is7z ? "7z" : "rar") 压缩包，"
                    + "暂不支持直接导入。请先解压后重新压缩"
                    + "成 .zip 再分享导入，或把里面的 "
                    + ".mid/.sf2/.mcworld 单独分享进来。")
        }
        let isZip = magic[0] == 0x50 && magic[1] == 0x4B
            && [0x03, 0x05, 0x07].contains(magic[2])
        guard isZip else {
            return .message(
                "「\(name)」不是 zip 压缩包（内容校验未过）。"
                    + "请分享 .zip/.mcworld 存档，或 .mid/"
                    + ".sf2/同步包 JSON 文件。")
        }
        let reader: WCZipReader
        do {
            reader = try WCZipReader(url: url)
        } catch {
            return .message(
                "「\(name)」压缩包目录读不出来："
                    + error.localizedDescription)
        }
        defer { reader.close() }
        guard reader.entries.count <= maxEntries else {
            return .message(
                "「\(name)」条目太多（\(reader.entries.count)），"
                    + "已拒绝导入。")
        }
        func baseName(_ entryName: String) -> String {
            // 防路径穿越：剥目录段与反斜杠，只留文件名。
            let stripped = entryName
                .components(separatedBy: "/").last ?? entryName
            return stripped
                .components(separatedBy: "\\").last ?? stripped
        }
        let visible = reader.entries.filter {
            !$0.name.hasSuffix("/")
                && !$0.name.hasPrefix("__MACOSX/")
                && !$0.name.contains("/__MACOSX/")
        }
        if visible.contains(where: {
            baseName($0.name).lowercased() == "level.dat"
        }) {
            return .saveArchive
        }
        let isAddonPack = ext == "mcpack" || ext == "mcaddon"
            || visible.contains {
                baseName($0.name).lowercased() == "manifest.json"
            }
        var extracted = Extracted(
            directory: FileManager.default.temporaryDirectory
                .appendingPathComponent(
                    "archive-probe-\(UUID().uuidString)",
                    isDirectory: true))
        var usedNames: Set<String> = []
        var totalBytes = 0
        var skippedUnsupported = 0
        var nestedWorlds = 0
        var structureFiles = 0
        do {
            try FileManager.default.createDirectory(
                at: extracted.directory,
                withIntermediateDirectories: true)
            for meta in visible {
                // 符号链接条目跳过，防链接穿越落盘。
                if (meta.externalAttrs >> 16) & 0o170000
                    == 0o120000 {
                    extracted.notes.append(
                        "跳过符号链接条目：\(meta.name)")
                    continue
                }
                let fileName = baseName(meta.name)
                let fileExt = (fileName as NSString)
                    .pathExtension.lowercased()
                let kind: String
                let cap: Int
                switch fileExt {
                case "mid", "midi", "kar", "rmi":
                    kind = "midi"
                    cap = CoreParsedMIDI.maxFileBytes
                    guard extracted.midiFiles.count
                        < maxPerKind else {
                        extracted.notes.append(
                            "MIDI 超过 \(maxPerKind) 首，"
                                + "其余未抽取。")
                        continue
                    }
                case "sf2":
                    kind = "sf2"
                    cap = 512 * 1024 * 1024
                    guard extracted.soundFonts.count
                        < maxPerKind else { continue }
                case "json":
                    kind = "json"
                    cap = LibrarySyncProtocol.maxPackageBytes
                    guard extracted.syncPacks.count
                        < maxPerKind else { continue }
                case "sf3", "dls":
                    skippedUnsupported += 1
                    continue
                case "zip", "mcworld":
                    // 批量导出 zip 内嵌的世界包：
                    // 不递归导入（存档区一次只认一
                    // 个来源），计数后明示指引，
                    // 不误报「没有世界存档」。
                    nestedWorlds += 1
                    continue
                case "mcstructure":
                    structureFiles += 1
                    continue
                default:
                    continue
                }
                guard meta.rawSize >= 0, meta.rawSize <= cap else {
                    extracted.notes.append(
                        "跳过超大条目「\(fileName)」"
                            + "（\(ByteCountFormatter.string(fromByteCount: Int64(meta.rawSize), countStyle: .file))）。")
                    continue
                }
                totalBytes += meta.rawSize
                guard totalBytes <= maxTotalBytes else {
                    extracted.notes.append(
                        "抽取总量超 1GB，其余条目未抽取。")
                    break
                }
                let data = try reader.entryData(
                    meta, maxBytes: cap)
                if kind == "json",
                   !String(decoding: data, as: UTF8.self)
                       .contains(LibrarySyncProtocol.schema) {
                    // 非同步包 JSON 不抽取不误报失败。
                    continue
                }
                var destName = fileName
                if destName.isEmpty || destName == "."
                    || destName == ".." {
                    destName = "未命名.\(fileExt)"
                }
                let stem = (destName as NSString)
                    .deletingPathExtension
                var suffix = 2
                while usedNames.contains(destName.lowercased()) {
                    destName = "\(stem) \(suffix).\(fileExt)"
                    suffix += 1
                }
                usedNames.insert(destName.lowercased())
                let dest = extracted.directory
                    .appendingPathComponent(destName)
                // 落点复核：标准化后必须仍在抽取目录内。
                let dirPath = extracted.directory
                    .standardizedFileURL.path
                guard dest.standardizedFileURL.path
                    .hasPrefix(dirPath + "/") else {
                    extracted.notes.append(
                        "跳过名字不安全的文件：\(meta.name)")
                    continue
                }
                try data.write(to: dest, options: .atomic)
                switch kind {
                case "midi": extracted.midiFiles.append(dest)
                case "sf2": extracted.soundFonts.append(dest)
                default: extracted.syncPacks.append(dest)
                }
            }
        } catch {
            try? FileManager.default
                .removeItem(at: extracted.directory)
            return .message(
                "「\(name)」抽取失败："
                    + error.localizedDescription)
        }
        if skippedUnsupported > 0 {
            extracted.notes.append(
                "含 \(skippedUnsupported) 个 SF3/DLS 音色，"
                    + "不支持，已跳过（请换 SF2）。")
        }
        if nestedWorlds > 0 {
            extracted.notes.append(
                "含 \(nestedWorlds) 个内嵌世界包"
                    + "（.zip/.mcworld，多为批量导出包）："
                    + "先解压，再把单个世界包分享/导入，"
                    + "或到工坊导出步选「存档里已有的音乐」选进来识别。")
        }
        if structureFiles > 0 {
            extracted.notes.append(
                "含 \(structureFiles) 个 .mcstructure "
                    + "结构文件：这是给游戏结构方块加载"
                    + "的，本 App 不导入结构文件。")
        }
        let importable = extracted.midiFiles.count
            + extracted.soundFonts.count
            + extracted.syncPacks.count
        if importable == 0 {
            try? FileManager.default
                .removeItem(at: extracted.directory)
            if isAddonPack {
                return .message(
                    "「\(name)」是 MC 附加包"
                        + "（.mcpack/.mcaddon 资源/行为包），"
                        + "不是世界存档，里面也没有可导入的 "
                        + "MIDI/音色/同步包。本 App 不安装"
                        + "附加包，请在游戏内导入；要注入"
                        + "音乐请分享 .mcworld 存档或 .mid。")
            }
            return .message(
                "「\(name)」里没有世界存档（level.dat），"
                    + "也没有 .mid/.sf2/同步包 JSON，"
                    + "无可导入内容。"
                    + (extracted.notes.isEmpty
                        ? ""
                        : "\n" + extracted.notes
                            .joined(separator: "\n")))
        }
        if isAddonPack {
            extracted.notes.append(
                "注：此包同时是 MC 附加包，附加包本体"
                    + "未安装，只导入了其中的曲目/音色/同步包。")
        }
        return .extracted(extracted)
    }
}
