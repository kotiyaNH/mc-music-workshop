import SwiftUI

// MARK: - UI2 曲库（全重写，路3-乙）
//
// 双态 canvas（深近黑 / 浅真浅底）+ 真 Liquid Glass，
// 一屏一层玻璃（顶栏胶囊/圆钮、
// 卡面菜单、状态胶囊、空卡各自一层，绝不玻璃叠玻璃）。
// 无搜索框（归 Tab3）、无封面墙堆叠：画廊大卡轮播与列表
// 二选一。底部单圈弧形转盘（全部/收藏/最近）固定锚定
// Dock 上方，导出状态为转盘上方极简小胶囊行。
// 环境光经 UI2AmbientStore 上报居中卡 palette（甲路同批）。

/// 转盘筛选：全部 / 收藏 / 最近。
private enum UI2ExploreFilter: String, CaseIterable {
    case all, favorites, recent
    var label: String {
        switch self {
        case .all: return "全部"
        case .favorites: return "收藏"
        case .recent: return "最近"
        }
    }
}

/// 导出状态（外环维度）：WCWorkshopSession.shared.exportRecords
/// 只存导出文件名，按曲名包含匹配，最佳努力（同旧口径；
/// 记录与旧版同键 workshopExportRecords，格式兼容）。
private enum UI2ExploreExportFilter: String, CaseIterable {
    case all, exported, pending
    var label: String {
        switch self {
        case .all: return "全部状态"
        case .exported: return "已导出"
        case .pending: return "未导出"
        }
    }
}

/// 排序：名称 / 时长（长→短）/ 最近（lastPlayed 降序）。
private enum UI2ExploreSort: String, CaseIterable, Identifiable {
    case name, duration, recent
    var id: String { rawValue }
    var label: String {
        switch self {
        case .name: return "名称"
        case .duration: return "时长"
        case .recent: return "最近"
        }
    }
}

private enum UI2ExploreViewMode: String {
    case gallery, list
}

/// 收藏形态（2ONE 素材）：单曲大卡 / 歌单 / 专辑双列。
private enum UI2CollectionMode: String, CaseIterable {
    case tracks, playlists, albums
    var label: String {
        switch self {
        case .tracks: return "单曲"
        case .playlists: return "歌单"
        case .albums: return "专辑"
        }
    }
    var tickLabel: String {
        switch self {
        case .tracks: return "单曲与 EP"
        case .playlists: return "歌单"
        case .albums: return "专辑"
        }
    }
}

/// 滚动中 palette 暂存盒（非观察）：新卡滑入时
/// palette 入 @State 会整页重渲染与拖动抢帧，
/// 先存盒、停稳再一次性落缓存。
private final class UI2PaletteBox {
    var pending: [String: CoverPalette] = [:]
}

struct UI2ExploreView: View {
    /// 导入回调（空曲库空态动作）；nil 时空态不渲染死按钮。
    var onImport: (() -> Void)? = nil
    /// 音色页回调；nil 时圆钮直接切 engine.soundMode。
    var onOpenSound: (() -> Void)? = nil

    @EnvironmentObject private var library: CoreLibrary
    @EnvironmentObject private var engine: CorePlayer
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.verticalSizeClass)
    private var verticalSizeClass

    /// iPhone 横屏紧凑（高约 390pt）：顶栏/头像行
    /// 横向并排、转盘压扁、大卡按可用高钳制；
    /// 竖屏全部原数值零变化。
    private var isLandscape: Bool {
        UI2Landscape.isCompact(verticalSizeClass)
    }
    /// 大卡/列表顶部避让（顶栏+头像行）
    private var chromeTopInset: CGFloat {
        if chromeHidden { return isLandscape ? 40 : 52 }
        return isLandscape ? 62 : 186
    }
    /// 大卡/列表底部避让（转盘+Dock）
    private var chromeBottomInset: CGFloat {
        if chromeHidden {
            return isLandscape ? UI2Landscape.dockClearance : 108
        }
        return isLandscape ? 124 : 262
    }
    /// 网格/详情顶部避让（只有顶栏）
    private var gridTopInset: CGFloat {
        if chromeHidden { return isLandscape ? 40 : 52 }
        return isLandscape ? 62 : 118
    }
    private var gridBottomInset: CGFloat {
        isLandscape ? UI2Landscape.dockClearance : 104
    }
    private var chromeButtonSize: CGFloat {
        isLandscape ? 44 : 52
    }
    @ObservedObject private var themeStore = UI2ThemeStore.shared
    /// 导出记录来源（工坊导出/清空后导出状态行随之刷新）。
    @ObservedObject private var workshopSession =
        WCWorkshopSession.shared
    @ObservedObject private var playlistStore =
        UI2PlaylistStore.shared
    @AppStorage("ui2CollectionMode") private var collectionRaw =
        UI2CollectionMode.tracks.rawValue
    @State private var selectedPlaylistID: String?

    @State private var filter: UI2ExploreFilter = .all
    @State private var exportFilter: UI2ExploreExportFilter = .all
    @AppStorage("ui2ExploreSort") private var sortRaw =
        UI2ExploreSort.name.rawValue
    @AppStorage("ui2ExploreViewMode") private var viewModeRaw =
        UI2ExploreViewMode.gallery.rawValue
    @State private var heroID: String?
    /// 滚动中只记待定居中卡，停稳才落 heroID：
    /// 中途改 heroID 会整页重渲染+环境光动画，
    /// 与拖动抢帧，大卡像转不动（真机反馈根治）。
    @State private var pendingHeroID: String?
    @State private var carouselScrolling = false
    @State private var palettes: [String: CoverPalette] = [:]
    @State private var paletteBox = UI2PaletteBox()
    @State private var showFeatures = false
    /// 沉浸隐藏：顶栏/头像行/刻度/转盘可整体隐藏，
    /// 大卡随之放大；隐藏后顶部留小胶囊恢复
    /// （真机反馈：上面几个固定着没法隐藏）。
    @State private var chromeHidden = false
    /// 转盘拖动实时偏移（pt）：标签/刻度随手指真转动，
    /// 跨半格步进选中，松手吸附回中。
    @State private var dialOffset: CGFloat = 0
    @State private var dialDragLayer = 0
    @StateObject private var trackActions =
        UI2TrackActionController()
    @State private var exportedNames: [String] = []
    /// filtered 缓存：播放时钟高频发布会重算
    /// body，排序/筛选只在输入变化时重算，不跟帧跑。
    @Namespace private var segmentNS
    @State private var filteredCache: [CoreTrack] = []
    @State private var filteredComputed = false
    @State private var filteredRevision = 0
    /// 标题缓存：与 filtered 同步重算，卡片/列表只查表
    @State private var titleCache: [String: String] = [:]

    private var sort: UI2ExploreSort {
        UI2ExploreSort(rawValue: sortRaw) ?? .name
    }
    private var viewMode: UI2ExploreViewMode {
        UI2ExploreViewMode(rawValue: viewModeRaw) ?? .gallery
    }
    private var collectionMode: UI2CollectionMode {
        UI2CollectionMode(rawValue: collectionRaw) ?? .tracks
    }

    private func displayTitle(_ track: CoreTrack) -> String {
        if let cached = titleCache[track.id] { return cached }
        return CoreTitleFormatter.title(
            for: track, aliases: library.aliases,
            unnamed: CoreTitleFormatter.unnamedNumbers(
                tracks: library.tracks))
    }

    /// 全库标题快照一次算齐，排序比较器只查表，
    /// 不再每比较一次重读别名+重算编号（旧 O(n²logn)）。
    private func titleSnapshot() -> [String: String] {
        let unnamed = CoreTitleFormatter.unnamedNumbers(
            tracks: library.tracks)
        return Dictionary(uniqueKeysWithValues:
            library.tracks.map { track in
                (track.id, CoreTitleFormatter.title(
                    for: track, aliases: library.aliases,
                    unnamed: unnamed))
            })
    }

    // MARK: - 数据管线

    private var baseTracks: [CoreTrack] {
        switch filter {
        case .all:
            return library.tracks
        case .favorites:
            return library.favoriteTracks
        case .recent:
            return library.recentTracks
        }
    }

    private func recency(_ track: CoreTrack) -> Double {
        library.lastPlayed[track.id] ?? -1
    }

    /// 首帧缓存未建时同步算一次防空态闪烁，
    /// 之后只读缓存（输入变化 onChange 重算）。
    private var filtered: [CoreTrack] {
        filteredComputed ? filteredCache : computeFiltered()
    }

    /// 重算筛选+排序（装饰排序：标题/最近值先算成表，
    /// 比较器零重算）。仅输入变化时调用，见 body onChange。
    private func recomputeFiltered() {
        titleCache = titleSnapshot()
        filteredCache = computeFiltered()
        filteredComputed = true
        filteredRevision += 1
    }

    private func computeFiltered() -> [CoreTrack] {
        let titles = titleSnapshot()
        let exportedLower = exportedNames.map {
            $0.lowercased()
        }
        func isExported(_ track: CoreTrack) -> Bool {
            let title = (titles[track.id] ?? track.title)
                .lowercased()
            let raw = track.title.lowercased()
            return exportedLower.contains {
                $0.contains(title) || $0.contains(raw)
            }
        }
        var result = baseTracks
        switch exportFilter {
        case .all: break
        case .exported: result = result.filter { isExported($0) }
        case .pending: result = result.filter { !isExported($0) }
        }
        // 最近筛选恒按最近播放序，排序项不打乱它（同旧口径）
        guard filter != .recent else { return result }
        let decorated = result.map { track in
            (track: track,
             title: titles[track.id] ?? track.title,
             recency: recency(track))
        }
        let sorted: [(track: CoreTrack, title: String,
                      recency: Double)]
        switch sort {
        case .name:
            sorted = decorated.sorted {
                $0.title.localizedStandardCompare($1.title)
                    == .orderedAscending
            }
        case .duration:
            sorted = decorated.sorted {
                $0.track.duration > $1.track.duration
            }
        case .recent:
            sorted = decorated.sorted {
                if $0.recency != $1.recency {
                    return $0.recency > $1.recency
                }
                return $0.title.localizedStandardCompare(
                    $1.title) == .orderedAscending
            }
        }
        return sorted.map(\.track)
    }

    // MARK: - 主体

    /// 2ONE 图二叠层：内容铺满全高滚到悬浮顶栏/Dock
    /// 下方，由原生 Liquid Glass 模糊透出；顶栏/头像/
    /// 刻度/转盘为 overlay，不占布局高度。各滚动区
    /// 自带上下 inset，首末行可滚出栏外。
    var body: some View {
        ZStack(alignment: .top) {
            middle
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .transition(.gradientBlurPop)
                .animation(UI2Motion.resolve(
                    reduceMotion: reduceMotion,
                    .easeInOut(duration: 0.32)),
                    value: collectionRaw)
                .animation(UI2Motion.resolve(
                    reduceMotion: reduceMotion,
                    .easeInOut(duration: 0.32)),
                    value: viewModeRaw)
                .animation(UI2Motion.resolve(
                    reduceMotion: reduceMotion,
                    .easeInOut(duration: 0.32)),
                    value: selectedPlaylistID)
            // 顶栏/头像行下渐变模糊：内容滑入 overlay
            // 区先化开，不锐利透字（50清单#1）
            // 色雾铺满到状态栏：旧版只在安全区内，
            // 卡片色透进状态栏且在安全区边切出黑线
            // （真机实证）；延到屏顶渐变同相位。
            GradientBlurScrim(edge: .top,
                              height: isLandscape ? 120 : 250,
                              strength: 0.85)
                .ignoresSafeArea(.container, edges: .top)
            // 转盘/刻度带下加高色雾（#2，Shell 160 不够）
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                GradientBlurScrim(edge: .bottom,
                                      height: isLandscape ? 110 : 250,
                                  strength: 0.8)
                    .ignoresSafeArea(.container,
                                     edges: .bottom)
            }
            .allowsHitTesting(false)
            // 最上面标签栏恒显不隐藏；只隐藏头像行圆形/
            // 刻度/转盘，且移出层级（只设 opacity 头像
            // 圆圈真机残留不隐，实证）。
            VStack(spacing: 0) {
                topBar
                    .padding(.horizontal, isLandscape ? 20 : 16)
                    .padding(.top, isLandscape ? 6 : 10)
                // 横屏头像行并入顶栏横向排布，不再
                // 单独占一整行高（见 topBar）
                if !chromeHidden, !isLandscape,
                   collectionMode == .tracks,
                   !library.tracks.isEmpty {
                    avatarRow
                        .padding(.top, 10)
                }
                Spacer(minLength: 0)
                if !chromeHidden, collectionMode == .tracks {
                    // 横屏隐刻度行（分类标签与转盘重复，
                    // 歌单工具入口左上菜单已有），省 30pt
                    if !isLandscape {
                        tickRow
                            .padding(.horizontal, 16)
                    }
                    doubleArcDial
                        .padding(.bottom, isLandscape ? 56 : 96)
                }
            }
            // 沉浸隐藏：整组 chrome 渐变模糊上移淡出，
            // 隐藏时不拦触摸（大卡全域可点/可滑）
            .animation(UI2Motion.resolve(
                reduceMotion: reduceMotion,
                .easeInOut(duration: 0.32)),
                value: chromeHidden)
        }
        // 不铺自有底色：canvas + 环境光由 Shell UI2Backdrop 承接
        .tint(DesignTokens.accent)
        .sheet(isPresented: $showFeatures) {
            UI2FeaturesView(onClose: { showFeatures = false })
                .gradientBlurAppear()
                .presentationBackground(DesignTokens.canvas)
        }
        .ui2TrackActions(trackActions)
        .onAppear {
            exportedNames = workshopSession.exportRecords
                .map(\.fileName)
            recomputeFiltered()
            syncHero()
            reportAmbient()
        }
        .onChange(of: library.tracksRevision) { _, _ in
            recomputeFiltered()
        }
        .onChange(of: library.aliases) { _, _ in
            recomputeFiltered()
        }
        .onChange(of: filter) { _, _ in recomputeFiltered() }
        .onChange(of: exportFilter) { _, _ in
            recomputeFiltered()
        }
        .onChange(of: sortRaw) { _, _ in recomputeFiltered() }
        .onChange(of: library.favorites) { _, _ in
            recomputeFiltered()
        }
        .onChange(of: library.lastPlayed) { _, _ in
            recomputeFiltered()
        }
        .onChange(of: exportedNames) { _, _ in
            recomputeFiltered()
        }
        .onChange(of: workshopSession.exportRecords
            .map(\.fileName)) { _, names in
            exportedNames = names
        }
        .onDisappear {
            UI2AmbientStore.shared.clearExplore()
        }
        .onChange(of: filteredRevision) { _, _ in
            syncHero()
            reportAmbient()
        }
        .onChange(of: heroID) { _, _ in reportAmbient() }
    }
}

// MARK: - 顶栏

extension UI2ExploreView {
    /// 顶栏（2ONE 图二）：左 52 圆钮 + 中玻璃胶囊
    /// 真居中，无右钮（音色/单曲入口收进左菜单）。
    private var topBar: some View {
        Group {
            if isLandscape {
                // 横屏：菜单+分段+头像行+隐藏钮一排
                // 横向并排（宽裕高紧），头像行吃满中段
                HStack(spacing: 12) {
                    menuCircle
                    collectionSegment
                    if !chromeHidden, collectionMode == .tracks,
                       !library.tracks.isEmpty {
                        avatarRow
                            .frame(maxWidth: .infinity)
                    } else {
                        Spacer(minLength: 0)
                    }
                    hideChromeButton
                }
                .frame(height: 52)
            } else {
                ZStack {
                    collectionSegment
                    HStack {
                        menuCircle
                        Spacer(minLength: 0)
                        hideChromeButton
                    }
                }
                .frame(height: 56)
            }
        }
    }

    /// 右圆钮：隐藏顶栏/头像/转盘进沉浸大卡，
    /// 隐藏后顶部小胶囊恢复（不靠手势猜）。
    private var hideChromeButton: some View {
        Button {
            chromeHidden.toggle()
        } label: {
            Image(systemName: chromeHidden
                  ? "chevron.down" : "chevron.up")
                .font(.system(size: isLandscape ? 15 : 17,
                              weight: .semibold))
                .foregroundStyle(DesignTokens.ink)
                .frame(width: chromeButtonSize,
                       height: chromeButtonSize)
                .liquidGlassSurface(in: Circle(),
                                    interactive: true,
                                    clear: true)
                .contentShape(Circle())
        }
        .buttonStyle(PressScaleButtonStyle())
        .accessibilityLabel(chromeHidden ? "显示头像与转盘" : "隐藏头像与转盘")
    }

    /// 左圆钮（2ONE 歌单页）：排序/视图/歌单工具菜单。
    private var menuCircle: some View {
        Menu {
            if collectionMode != .tracks {
                Button {
                    withAnimation(UI2Motion.resolve(
                                  reduceMotion: reduceMotion,
                                  .snappy(duration: 0.28))) {
                        collectionRaw =
                            UI2CollectionMode.tracks.rawValue
                        selectedPlaylistID = nil
                    }
                } label: {
                    Label("单曲大卡",
                          systemImage: "rectangle.stack")
                }
                Divider()
            }
            Picker("排序", selection: Binding(
                get: { sort },
                set: { sortRaw = $0.rawValue })) {
                ForEach(UI2ExploreSort.allCases) { item in
                    Text(item.label).tag(item)
                }
            }
            Divider()
            Button {
                showFeatures = true
            } label: {
                Label("歌单 · 工具", systemImage: "music.note.list")
            }
            Button { tapTimbre() } label: {
                Label(timbreLabel, systemImage: "headphones")
            }
            Button {
                viewModeRaw = (viewMode == .gallery
                               ? UI2ExploreViewMode.list
                               : UI2ExploreViewMode.gallery).rawValue
            } label: {
                Label(viewMode == .gallery ? "列表视图" : "画廊视图",
                      systemImage: viewMode == .gallery
                          ? "list.bullet" : "rectangle.stack")
            }
        } label: {
            Image(systemName: "line.3.horizontal")
                .font(.system(size: isLandscape ? 17 : 20,
                              weight: .semibold))
                .foregroundStyle(DesignTokens.ink)
                .frame(width: chromeButtonSize,
                       height: chromeButtonSize)
                .liquidGlassSurface(in: Circle(),
                                    interactive: true,
                                    clear: true)
                .contentShape(Circle())
        }
        .accessibilityLabel("排序与视图，当前\(sort.label)")
    }

    /// 歌单/专辑玻璃双段（2ONE 图二）：歌单/专辑页
    /// 只显双段，段宽 86、高 48，选中深色实心胶囊
    /// 液态滑动；单曲页扩三段保入口。整条 clear 玻璃，
    /// 下方滚动内容模糊透出。
    private var segmentModes: [UI2CollectionMode] {
        collectionMode == .tracks
            ? UI2CollectionMode.allCases
            : [.playlists, .albums]
    }

    private var collectionSegment: some View {
        HStack(spacing: 2) {
            ForEach(segmentModes, id: \.rawValue) { mode in
                Button {
                    withAnimation(UI2Motion.resolve(
                                  reduceMotion: reduceMotion,
                                  .snappy(duration: 0.28))) {
                        collectionRaw = mode.rawValue
                        if mode != .playlists {
                            selectedPlaylistID = nil
                        }
                    }
                } label: {
                    Text(mode.label)
                        .font(.system(size: isLandscape ? 14 : 16,
                                      weight: collectionMode == mode
                                          ? .bold : .semibold))
                        .foregroundStyle(collectionMode == mode
                                         ? Color.white
                                         : DesignTokens.ink)
                        .frame(width: segmentModes.count == 2
                               ? (isLandscape ? 72 : 86)
                               : (isLandscape ? 54 : 64),
                               height: isLandscape ? 40 : 48)
                        .background {
                            if collectionMode == mode {
                                Capsule()
                                    .fill(Color.black
                                        .opacity(0.72))
                                    .matchedGeometryEffect(
                                        id: "collectionSegment",
                                        in: segmentNS)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(PressScaleButtonStyle())
                .accessibilityLabel(mode.label)
                .accessibilityAddTraits(
                    collectionMode == mode ? .isSelected : [])
            }
        }
        .padding(4)
        .liquidGlassSurface(in: Capsule(),
                            interactive: true, clear: true)
        .sensoryFeedback(.selection, trigger: collectionRaw)
    }

    private var timbreLabel: String {
        if onOpenSound != nil { return "音色" }
        return engine.soundMode == .noteBlock
            ? "当前音符块音色，点按切真实乐器"
            : "当前真实乐器音色，点按切音符块"
    }

    private func tapTimbre() {
        if let onOpenSound {
            onOpenSound()
        } else {
            engine.setSoundMode(engine.soundMode == .noteBlock
                                ? .soundFont : .noteBlock)
        }
    }
}

// MARK: - 中部：空态 / 画廊 / 列表

extension UI2ExploreView {
    @ViewBuilder
    private var middle: some View {
        if library.tracks.isEmpty {
            // 首扫未完不误报空库（isLoading 由 CoreLibrary 发布）
            emptyCard(icon: "music.note.list",
                      title: library.isLoading ? "正在加载曲库" : "曲库为空",
                      message: library.isLoading
                          ? "正在扫描已导入的曲目"
                          : "导入 MIDI 后，封面画廊会出现在这里",
                      actionTitle: library.isLoading || onImport == nil
                          ? nil : "导入 MIDI",
                      loading: library.isLoading,
                      action: { onImport?() })
        } else if collectionMode == .albums {
            albumGrid
        } else if collectionMode == .playlists {
            playlistArea
        } else if filtered.isEmpty {
            emptyCard(icon: emptyIcon, title: emptyTitle,
                      message: emptyMessage,
                      actionTitle: "看全部曲目") {
                filter = .all
                exportFilter = .all
            }
        } else if viewMode == .gallery {
            carousel
        } else {
            trackList
        }
    }

    private var emptyIcon: String {
        switch filter {
        case .favorites: return "star"
        case .recent: return "clock.arrow.circlepath"
        case .all: return "tray"
        }
    }
    private var emptyTitle: String {
        switch filter {
        case .favorites: return "还没有收藏"
        case .recent: return "还没有最近播放"
        case .all: return "这个状态下没有曲目"
        }
    }
    private var emptyMessage: String {
        switch filter {
        case .favorites:
            return "长按曲目，或点大卡右上角菜单收藏"
        case .recent:
            return "播放一首曲目后会出现在这里"
        case .all:
            return "换个导出状态，或先去工坊导出一首"
        }
    }

    /// 极简空卡：原地居中，转盘不动；主操作胶囊动作。
    private func emptyCard(icon: String, title: String,
                           message: String, actionTitle: String?,
                           loading: Bool = false,
                           action: @escaping () -> Void) -> some View {
        VStack(spacing: 12) {
            if loading {
                ProgressView()
                    .controlSize(.large)
                    .tint(DesignTokens.accent)
            } else {
            Image(systemName: icon)
                .font(.system(size: isLandscape ? 26 : 34,
                              weight: .light))
                .foregroundStyle(DesignTokens.inkSecondary)
            }
            Text(title)
                .font(DesignTokens.headingFont(
                    isLandscape ? 17 : 20))
                .foregroundStyle(DesignTokens.ink)
            Text(message)
                .font(.system(size: 13))
                .foregroundStyle(DesignTokens.inkSecondary)
                .multilineTextAlignment(.center)
            if let actionTitle {
                Button(action: action) {
                    Text(actionTitle)
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(DesignTokens.primaryInk)
                        .padding(.horizontal, 20)
                        .frame(height: 44)
                        .background(Capsule()
                            .fill(DesignTokens.primaryFill))
                        .contentShape(Capsule())
                }
                .buttonStyle(PressScaleButtonStyle())
                .padding(.top, 4)
            }
        }
        .padding(isLandscape ? 18 : 28)
        .frame(maxWidth: isLandscape ? 460 : 340)
        .liquidGlassSurface(
            in: RoundedRectangle(
                cornerRadius: DesignTokens.largeCardRadius,
                style: .continuous))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 16)
        .padding(.top, isLandscape ? gridTopInset : 82)
        .padding(.bottom, gridBottomInset)
    }
}

// MARK: - 大卡轮播

extension UI2ExploreView {
    /// 84% 宽（上限 440）修长大卡，左右边距由卡宽
    /// 反推保证居中卡严格居中、邻卡只露边；scrollPosition
    /// 必须锚 .center（默认锚点会把目标卡推向左缘，
    /// 标题被裁、邻卡压住播放键——真机截图实证）。
    /// 居中卡 zIndex 最高，邻卡倾斜时不压播放键。
    private var carousel: some View {
        GeometryReader { geo in
            // 横屏：卡高先按可用高钳制，卡宽随高反推
            // 成横向大卡（邻卡露边更多），绝不溢出；
            // 竖屏原 84% 宽 / 1.58 高比不变。
            let cardHeight = isLandscape
                ? max(geo.size.height - 8, 0)
                : min(max(geo.size.height - 8, 0),
                      min(440, geo.size.width * 0.84) * 1.58)
            let cardWidth = isLandscape
                ? min(geo.size.width * 0.46,
                      max(cardHeight * 1.85, 220))
                : min(440, geo.size.width * 0.84)
            let sideMargin = max((geo.size.width - cardWidth) / 2, 0)
            ScrollView(.horizontal) {
                LazyHStack(spacing: isLandscape ? 18 : 14) {
                    ForEach(filtered) { track in
                        heroCard(track)
                            .frame(width: cardWidth,
                                   height: cardHeight)
                            .zIndex(track.id == heroID ? 2 : 1)
                            .scrollTransition(
                                .interactive, axis: .horizontal
                            ) { content, phase in
                                // 只留缩放+透明（去旋转/位移，
                                // 滚动逐帧变换整卡含模糊层）
                                content
                                    .scaleEffect(
                                        1 - abs(phase.value) * 0.03)
                            }
                    }
                }
                .scrollTargetLayout()
            }
            .contentMargins(.horizontal, sideMargin,
                            for: .scrollContent)
            .scrollTargetBehavior(.viewAligned)
            .animation(UI2Motion.resolve(
                reduceMotion: reduceMotion,
                .snappy(duration: 0.3)),
                value: filteredRevision)
            // 不用 scrollPosition 绑定 heroID：邻卡 palette
            // 入缓存触发重渲染时绑定会把拖动中的位置拽回
            // 居中卡，大卡滑不动（真机反馈）。改可见性回调
            // 只读跟踪居中卡（84% 卡宽下仅居中卡过半可见）。
            .onScrollTargetVisibilityChange(
                idType: String.self, threshold: 0.5) { ids in
                guard let id = ids.first else { return }
                if carouselScrolling {
                    pendingHeroID = id
                } else if id != heroID {
                    heroID = id
                }
            }
            .onScrollPhaseChange { _, phase in
                carouselScrolling = phase != .idle
                if phase == .idle {
                    flushPendingPalettes()
                }
                if phase == .idle,
                   let pending = pendingHeroID {
                    pendingHeroID = nil
                    if pending != heroID {
                        heroID = pending
                    }
                }
            }
            .scrollIndicators(.hidden)
        }
        // chrome 隐藏时大卡放大占满（只留恢复胶囊/Dock）
        .padding(.top, chromeTopInset)
        .padding(.bottom, chromeBottomInset)
        .animation(UI2Motion.resolve(
            reduceMotion: reduceMotion,
            .easeInOut(duration: 0.32)), value: chromeHidden)
        .animation(UI2Motion.resolve(
            reduceMotion: reduceMotion,
            .easeInOut(duration: 0.32)), value: isLandscape)
    }

    private func heroCard(_ track: CoreTrack) -> some View {
        let isCurrent = engine.currentTrack?.id == track.id
        let melt = palettes[track.id]?.cardBottomMeltColor
            ?? CoverPalette.fallback.cardBottomMeltColor
        return ZStack(alignment: .bottomLeading) {
            // 点按只挂封面层：与播放键/菜单互不叠加不双触发；
            // 长按走整卡曲目菜单（封面模板菜单让位，
            // 播放页封面仍可切模板）
            Button { playOrToggle(track) } label: {
                CoverArtView(track: track, onPalette: { palette in
                    receivePalette(palette, for: track.id)
                }, menuEnabled: false)
                .equatable()
                .frame(maxWidth: .infinity,
                       maxHeight: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            cardBottomShade(melt: melt, track: track)
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                cardInfo(track, isCurrent: isCurrent)
                // 横屏卡高有限：融底曲目行让位给封面
                // 与标题/播放键（列表模式仍可浏览全队）
                meltTrackList(anchor: track, queue: filtered,
                              melt: melt,
                              limit: isLandscape ? 0 : 3)
            }
            cardMenu(track)
        }
        .clipShape(RoundedRectangle(
            cornerRadius: DesignTokens.largeCardRadius,
            style: .continuous))
        .overlay(RoundedRectangle(
            cornerRadius: DesignTokens.largeCardRadius,
            style: .continuous)
            .stroke(DesignTokens.glassStroke,
                    lineWidth: DesignTokens.glassStrokeWidth)
            .allowsHitTesting(false))
        .contextMenu { trackMenuItems(track) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(
            "\(displayTitle(track))，\(formatTime(track.duration))")
    }

    /// 渐变模糊融底：封面本体再叠一份，只保留下半部
    /// （渐变遮罩羽化）并大半径模糊，封面下缘化成
    /// 色雾融进 melt；再压多停靠点 melt 渐变与
    /// ≥54% 黑遮罩保白字对比 ≥4.5:1。无硬切边。
    private func cardBottomShade(melt: Color,
                                 track: CoreTrack? = nil,
                                 start: Double = 0.38)
        -> some View {
        ZStack {
            if let track {
                CoverArtView(track: track, menuEnabled: false)
                    .equatable()
                    .scaleEffect(1.10)
                    // 性能：26→14，每卡一份封面副本
                    // 离屏模糊；14 已化成色雾（下有
                    // melt 渐变+黑罩兜底，无硬边）。
                    .blur(radius: 10)
                    .mask(LinearGradient(
                        stops: [
                            .init(color: .clear,
                                  location: start),
                            .init(color: .black.opacity(0.55),
                                  location: start + 0.24),
                            .init(color: .black,
                                  location: min(start + 0.48,
                                                0.94)),
                        ],
                        startPoint: .top, endPoint: .bottom))
            }
            GradientBlurMelt(melt: melt, start: start)
            LinearGradient(
                stops: [
                    .init(color: .clear,
                          location: start + 0.14),
                    .init(color: .black.opacity(0.38),
                          location: start + 0.38),
                    .init(color: .black.opacity(0.62),
                          location: 1),
                ],
                startPoint: .top, endPoint: .bottom)
        }
        // 光栅化缓存：融底静态，滚动时整层平移
        // 不再逐帧重算模糊/遮罩合成。
        .drawingGroup()
        .clipped()
        .allowsHitTesting(false)
    }

    private func cardInfo(_ track: CoreTrack, isCurrent: Bool) -> some View {
        HStack(alignment: .bottom, spacing: 12) {
            VStack(alignment: .leading,
                   spacing: isLandscape ? 3 : 6) {
                if !isLandscape {
                    Text("\(track.channelCount) 通道 · \(track.noteCount) 音符")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.white.opacity(0.72))
                        .lineLimit(1)
                }
                Text(displayTitle(track))
                    .font(DesignTokens.titleFont(
                        isLandscape ? 24 : 34))
                    .foregroundStyle(.white)
                    .lineLimit(isLandscape ? 1 : 2)
                    .truncationMode(.tail)
                    .minimumScaleFactor(0.7)
                    .allowsTightening(true)
                    .frame(maxWidth: .infinity,
                           alignment: .leading)
                HStack(spacing: 6) {
                    tagChip(filtered.count > 1 ? "EP" : "SINGLE")
                    Text("MIDI · \(formatTime(track.duration))")
                    if library.isFavorite(track) {
                        Image(systemName: "star.fill")
                            .foregroundStyle(DesignTokens.isMono
                                             ? Color.white
                                             : Color.yellow)
                    }
                    if isCurrent {
                        Text(engine.isPlaying ? "· 播放中" : "· 已打开")
                    }
                }
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white.opacity(0.78))
                .lineLimit(1)
                if !isLandscape,
                   let detail = track.unnamedDetailSubtitle(
                    displayTitle: displayTitle(track)) {
                    Text(detail)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.62))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .layoutPriority(1)
            // 纯文字层不拦触摸：旧版标题/小字盖住
            // 封面按钮，整卡大半面积点不动（真机反馈）；
            // 点按穿透到封面按钮播放/暂停，
            // 随机/播放键在层外仍可点
            .allowsHitTesting(false)
            Spacer(minLength: 8)
            shuffleButton(queue: filtered,
                          size: isLandscape ? 44 : 56)
            // 2ONE 白色大圆播放键：恒白底黑图标（不随深浅反转）
            Button { playOrToggle(track) } label: {
                Image(systemName: isCurrent && engine.isPlaying
                      ? "pause.fill" : "play.fill")
                    .contentTransition(.symbolEffect(.replace))
                    .font(.system(size: isLandscape ? 19 : 24,
                                  weight: .bold))
                    .foregroundStyle(.black)
                    .frame(width: isLandscape ? 48 : 64,
                           height: isLandscape ? 48 : 64)
                    .background(Circle().fill(.white))
                    .contentShape(Circle())
            }
            .buttonStyle(PressScaleButtonStyle())
            .shadow(color: .black.opacity(0.35), radius: 12, y: 5)
            .zIndex(3)
            .accessibilityLabel(
                isCurrent && engine.isPlaying
                    ? "暂停 \(displayTitle(track))"
                    : "播放 \(displayTitle(track))")
        }
        .padding(.horizontal, isLandscape ? 16 : 20)
        .padding(.bottom, isLandscape ? 10 : 14)
    }

    /// SINGLE/EP 胶囊（2ONE 图二）：半透灰底白字全圆。
    private func tagChip(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .bold))
            .foregroundStyle(.white)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(.white.opacity(0.20), in: Capsule())
            .lineLimit(1)
    }

    /// 右上玻璃 Menu：播放 / 收藏 / 重命名 / 删除，全接线。
    private func cardMenu(_ track: CoreTrack) -> some View {
        VStack {
            HStack {
                Spacer()
                Menu {
                    trackMenuItems(track)
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: isLandscape ? 34 : 38,
                               height: isLandscape ? 34 : 38)
                        .background(.black.opacity(0.30), in: Circle())
                        .liquidGlassSurface(in: Circle())
                        .contentShape(Circle())
                }
                .accessibilityLabel("曲目菜单")
            }
            Spacer()
        }
        .padding(isLandscape ? 10 : 14)
    }

    private func trackMenuItems(
        _ track: CoreTrack,
        queue: [CoreTrack]? = nil,
        playlistID: String? = nil) -> some View {
        UI2TrackMenuItems(
            track: track, queue: queue ?? filtered,
            title: displayTitle(track),
            playlistID: playlistID,
            onRenamed: { old, renamed in
                if heroID == old.id { heroID = renamed.id }
            })
    }

    private func playOrToggle(_ track: CoreTrack) {
        if engine.currentTrack?.id == track.id {
            engine.togglePlay()
        } else {
            engine.playFromLibrary(track, queue: filtered,
                                   library: library)
        }
    }

}

// MARK: - 列表模式

extension UI2ExploreView {
    private var trackList: some View {
        List {
            ForEach(filtered) { track in
                listRow(track)
                    .listRowInsets(EdgeInsets(
                        top: 5, leading: DesignTokens.margin,
                        bottom: 5, trailing: DesignTokens.margin))
                    .listRowBackground(Color.clear)
                    .listRowSeparatorTint(DesignTokens.glassStroke)
                    // 官方 swipeActions：左滑删除（确认后
                    // 移回收站）、右滑收藏，不自绘手势
                    .swipeActions(edge: .trailing,
                                  allowsFullSwipe: false) {
                        Button(role: .destructive) {
                            trackActions.requestDelete(track)
                        } label: {
                            Label("删除", systemImage: "trash")
                        }
                    }
                    .swipeActions(edge: .leading,
                                  allowsFullSwipe: true) {
                        Button {
                            library.toggleFavorite(track)
                        } label: {
                            Label(library.isFavorite(track)
                                  ? "取消收藏" : "收藏",
                                  systemImage: library
                                      .isFavorite(track)
                                      ? "star.slash" : "star")
                        }
                        .tint(DesignTokens.accent)
                    }
            }
        }
        .listStyle(.plain)
        .scrollIndicators(.hidden)
        .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
        .scrollContentBackground(.hidden)
        .contentMargins(.top, chromeTopInset,
                        for: .scrollContent)
        .contentMargins(.bottom, chromeBottomInset,
                        for: .scrollContent)
        .animation(UI2Motion.resolve(
            reduceMotion: reduceMotion,
            .snappy(duration: 0.3)),
            value: filteredRevision)
    }

    private func listRow(_ track: CoreTrack) -> some View {
        let isCurrent = engine.currentTrack?.id == track.id
        return Button {
            playOrToggle(track)
        } label: {
            HStack(spacing: 12) {
                CoverArtView(track: track, onPalette: { palette in
                    receivePalette(palette, for: track.id)
                }, menuEnabled: false)
                .equatable()
                .frame(width: isLandscape ? 44 : 54,
                       height: isLandscape ? 44 : 54)
                .clipShape(RoundedRectangle(cornerRadius: 14,
                                            style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(displayTitle(track))
                        .font(.system(size: 15,
                                      weight: isCurrent
                                          ? .bold : .semibold))
                        .foregroundStyle(DesignTokens.ink)
                        .lineLimit(1)
                    Text(track.subtitle(displayTitle: displayTitle(track)))
                        .truncationMode(.middle)
                        .font(.system(size: 11))
                        .foregroundStyle(DesignTokens.inkSecondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                if library.isFavorite(track) {
                    Image(systemName: "star.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(DesignTokens.accent)
                        .accessibilityHidden(true)
                }
                if isCurrent {
                    Image(systemName: engine.isPlaying
                          ? "waveform" : "play.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(DesignTokens.accent)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleButtonStyle())
        .accessibilityLabel(displayTitle(track))
        .accessibilityValue(
            [library.isFavorite(track) ? "已收藏" : nil,
             isCurrent
                ? (engine.isPlaying ? "正在播放" : "当前曲目")
                : nil]
                .compactMap { $0 }
                .joined(separator: "，"))
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
        // 左滑删除/右滑收藏由外层 List 行官方
        // swipeActions 承载，此处不重复挂（双挂
        // 会叠手势、动作重复出现）
        .contextMenu { trackMenuItems(track) }
    }
}

// MARK: - 状态胶囊行 + 单圈弧形转盘

extension UI2ExploreView {
    /// 底部刻度行（2ONE 素材一）：左分类标签、刻度带
    /// （居中卡刻度加长高亮）、右编辑钮开歌单工具。
    private var tickRow: some View {
        HStack(spacing: 10) {
            Image(systemName: "square.stack.3d.up")
                .font(.system(size: 12, weight: .semibold))
            Text(collectionMode.tickLabel)
                .font(.system(size: 13, weight: .bold))
                .lineLimit(1)
            tickScale
            Spacer(minLength: 0)
            Button { showFeatures = true } label: {
                Image(systemName: "pencil.tip")
                    .font(.system(size: 14, weight: .semibold))
                    .frame(width: 36, height: 30)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressScaleButtonStyle())
            .accessibilityLabel("歌单与工具")
        }
        .foregroundStyle(DesignTokens.ink)
        .frame(height: 30)
    }

    private var tickScale: some View {
        let total = max(filtered.count, 1)
        let heroIndex = filtered.firstIndex { $0.id == heroID } ?? 0
        let shown = min(total, 13)
        return HStack(spacing: 9) {
            ForEach(0..<shown, id: \.self) { step in
                let _ = shown > 1
                    ? step * (total - 1) / (shown - 1) : 0
                // 高亮离 hero 最近的刻度，跳号映射时
                // 不出现无高亮（#9）
                let nearest = (0..<shown).min {
                    abs(($0 * max(total - 1, 0)
                         / max(shown - 1, 1)) - heroIndex)
                        < abs(($1 * max(total - 1, 0)
                               / max(shown - 1, 1)) - heroIndex)
                } ?? 0
                Capsule()
                    .fill(DesignTokens.ink.opacity(
                        step == nearest ? 0.95 : 0.28))
                    .frame(width: 2,
                           height: step == nearest ? 14 : 8)
            }
        }
        .animation(UI2Motion.resolve(
            reduceMotion: reduceMotion,
            .snappy(duration: 0.25)), value: heroID)
        .accessibilityHidden(true)
    }

    /// 双层弧形转盘（2ONE）：上层分类（全部/收藏/最近）、
    /// 下层子分类（全部状态/已导出/未导出），沿弧倾斜、
    /// 选中 ink 粗体居中放大、两侧 inkTertiary 下沉倾斜，
    /// 刻度弧带在最下方。点按 + 横拨步进上层 + 触觉。
    private var doubleArcDial: some View {
        GeometryReader { geo in
            let spacing = min(104, geo.size.width / 3.6)
            ZStack {
                dialTicks(spacing: spacing)
                ForEach(Array(UI2ExploreFilter.allCases.enumerated()),
                        id: \.offset) { index, item in
                    dialLabel(item, index: index, spacing: spacing)
                }
                ForEach(Array(UI2ExploreExportFilter.allCases
                    .enumerated()), id: \.offset) { index, item in
                    exportDialLabel(item, index: index,
                                    spacing: spacing)
                }
            }
            .frame(width: geo.size.width,
                   height: isLandscape ? 64 : 116)
            .animation(UI2Motion.resolve(
                reduceMotion: reduceMotion,
                .snappy(duration: 0.28)), value: filter)
            .animation(UI2Motion.resolve(
                reduceMotion: reduceMotion,
                .snappy(duration: 0.28)), value: exportFilter)
            .contentShape(Rectangle())
            .simultaneousGesture(dialDrag)
        }
        .frame(height: isLandscape ? 64 : 116)
        .sensoryFeedback(.selection, trigger: filter)
        .sensoryFeedback(.selection, trigger: exportFilter)
    }

    /// 弧面落差：半径 520 的圆弧，中心最高、两侧下沉；
    /// 倾斜同半径（±118pt 约 13°，不再 21° 歪字）。
    private func arcDrop(_ x: CGFloat) -> CGFloat {
        x * x / (2 * 520)
    }

    /// 选中项恒居中：位置按与选中项的相对序排，
    /// 转盘真转动（旧版固定槽位，选中「全部」贴左倾斜）。
    private func dialLabel(_ item: UI2ExploreFilter, index: Int,
                           spacing: CGFloat) -> some View {
        let selected = filter == item
        let selectedIndex = UI2ExploreFilter.allCases
            .firstIndex(of: filter) ?? 1
        let x = CGFloat(index - selectedIndex) * spacing
            + (dialDragLayer == 0 ? dialOffset : 0)
        return Button {
            selectFilter(item)
        } label: {
            Text(item.label)
                .font(.system(size: selected
                                  ? (isLandscape ? 14 : 15)
                                  : (isLandscape ? 12 : 13),
                              weight: selected ? .bold : .medium))
                .foregroundStyle(selected
                                 ? DesignTokens.ink
                                 : DesignTokens.inkTertiary)
                .lineLimit(1)
                .fixedSize()
                .frame(width: spacing - 8,
                       height: isLandscape ? 28 : 34)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleButtonStyle())
        .rotationEffect(.radians(Double(x / 520)))
        .offset(x: x,
                y: (isLandscape ? -24 : -44) + arcDrop(x))
        .accessibilityLabel(item.label)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func exportDialLabel(
        _ item: UI2ExploreExportFilter, index: Int,
        spacing: CGFloat) -> some View {
        let selected = exportFilter == item
        let selectedIndex = UI2ExploreExportFilter.allCases
            .firstIndex(of: exportFilter) ?? 1
        let x = CGFloat(index - selectedIndex) * spacing * 0.92
            + (dialDragLayer == 1 ? dialOffset : 0)
        return Button {
            withAnimation(UI2Motion.resolve(
                          reduceMotion: reduceMotion,
                          .snappy(duration: 0.28))) {
                exportFilter = item
            }
        } label: {
            Text(item.label)
                .font(.system(size: selected
                                  ? (isLandscape ? 12 : 13)
                                  : (isLandscape ? 11 : 12),
                              weight: selected ? .bold : .medium))
                .foregroundStyle(selected
                                 ? DesignTokens.ink
                                 : DesignTokens.inkTertiary)
                .lineLimit(1)
                .fixedSize()
                .frame(width: spacing - 8,
                       height: isLandscape ? 26 : 32)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleButtonStyle())
        .rotationEffect(.radians(Double(x / 520)))
        .offset(x: x,
                y: (isLandscape ? 6 : 0) + arcDrop(x))
        .accessibilityLabel(item.label)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// 刻度弧带：双层标签下方，中心刻度高亮加长。
    private func dialTicks(spacing: CGFloat) -> some View {
        ForEach(-12...12, id: \.self) { step in
            let x = CGFloat(step) * spacing / 4.4 + dialOffset * 0.6
            let center = step == 0
            Capsule()
                .fill(DesignTokens.ink.opacity(center ? 0.95 : 0.25))
                .frame(width: center ? 2 : 1.5,
                       height: center ? 13 : 7)
                .rotationEffect(.radians(Double(x / 520)))
                .offset(x: x, y: (isLandscape ? 26 : 38) + arcDrop(x))
        }
    }

    /// 真拖动转动：手指位移实时映射标签/刻度弧面偏移，
    /// 跨半格即步进选中并回扣偏移（连续转多格），
    /// 松手按速度补步进后吸附回中。上半拖分类、
    /// 下半拖导出状态，两层各自转动。
    private var dialDrag: some Gesture {
        DragGesture(minimumDistance: 6)
            .onChanged { value in
                dialDragLayer = value.startLocation.y
                    > (isLandscape ? 32 : 58) ? 1 : 0
                dialOffset = value.translation.width
                let spacing: CGFloat = 96
                while dialOffset < -spacing / 2 {
                    if stepDial(1) { dialOffset += spacing }
                    else { dialOffset = -spacing / 2; break }
                }
                while dialOffset > spacing / 2 {
                    if stepDial(-1) { dialOffset -= spacing }
                    else { dialOffset = spacing / 2; break }
                }
            }
            .onEnded { value in
                let velocity = value.predictedEndTranslation.width
                    - value.translation.width
                if abs(velocity) > 60 {
                    _ = stepDial(velocity < 0 ? 1 : -1)
                }
                withAnimation(UI2Motion.resolve(
                              reduceMotion: reduceMotion,
                              .snappy(duration: 0.28))) {
                    dialOffset = 0
                }
            }
    }

    @discardableResult
    private func stepDial(_ delta: Int) -> Bool {
        if dialDragLayer == 1 {
            let cases = UI2ExploreExportFilter.allCases
            guard let current = cases.firstIndex(of: exportFilter)
            else { return false }
            let next = current + delta
            guard cases.indices.contains(next) else { return false }
            exportFilter = cases[next]
            return true
        }
        let cases = UI2ExploreFilter.allCases
        guard let current = cases.firstIndex(of: filter)
        else { return false }
        let next = current + delta
        guard cases.indices.contains(next) else { return false }
        filter = cases[next]
        return true
    }

    private func selectFilter(_ item: UI2ExploreFilter) {
        guard item != filter else { return }
        withAnimation(UI2Motion.resolve(
                      reduceMotion: reduceMotion,
                      .snappy(duration: 0.28))) {
            filter = item
        }
    }

    /// 横拨步进：左拨进一位、右拨退一位，两端限位不回绕。
    private func stepFilter(_ delta: Int) {
        let cases = UI2ExploreFilter.allCases
        guard let current = cases.firstIndex(of: filter) else { return }
        let next = min(max(current + delta, 0), cases.count - 1)
        selectFilter(cases[next])
    }
}

// MARK: - 环境光上报 / hero 同步 / 重命名

extension UI2ExploreView {
    private func syncHero() {
        let ids = filtered.map(\.id)
        if let heroID, ids.contains(heroID) { return }
        heroID = engine.currentTrack.flatMap { current in
            ids.contains(current.id) ? current.id : nil
        } ?? ids.first
    }

    private func flushPendingPalettes() {
        guard !paletteBox.pending.isEmpty else { return }
        for (id, palette) in paletteBox.pending
        where palettes[id] != palette {
            palettes[id] = palette
        }
        paletteBox.pending.removeAll()
    }

    private func receivePalette(_ palette: CoverPalette,
                                for trackID: String) {
        // 邻卡/缩略图 palette 只入缓存，居中卡才驱动环境光；
        // 大卡滚动中先暂存非观察盒，停稳 flush，
        // 防新卡 palette 触发整页重渲染卡住拖动
        if carouselScrolling, palettes[trackID] == nil {
            paletteBox.pending[trackID] = palette
        } else if palettes[trackID] != palette {
            palettes[trackID] = palette
        }
        if trackID == heroID, !filtered.isEmpty {
            UI2AmbientStore.shared.setExplore(palette)
        }
    }

    /// 居中卡变化上报；空筛选回中性底（clearExplore）。
    private func reportAmbient() {
        guard !filtered.isEmpty, let heroID,
              let palette = palettes[heroID] else {
            if filtered.isEmpty {
                UI2AmbientStore.shared.clearExplore()
            }
            return
        }
        UI2AmbientStore.shared.setExplore(palette)
    }

}

// MARK: - 2ONE 素材映射：头像横排 / 专辑双列 / 歌单

private enum UI2AvatarKind {
    case filter(UI2ExploreFilter)
    case playlist(String)
}

private struct UI2AvatarItem: Identifiable {
    let id: String
    let label: String
    let track: CoreTrack?
    let kind: UI2AvatarKind
}

extension UI2ExploreView {
    private var avatarItems: [UI2AvatarItem] {
        var items: [UI2AvatarItem] = [
            UI2AvatarItem(id: "all", label: "全部",
                          track: library.tracks.first,
                          kind: .filter(.all)),
            UI2AvatarItem(id: "fav", label: "收藏",
                          track: library.favoriteTracks.first,
                          kind: .filter(.favorites)),
            UI2AvatarItem(id: "recent", label: "最近",
                          track: library.recentTracks.first,
                          kind: .filter(.recent)),
        ]
        for playlist in playlistStore.playlists {
            let resolved = playlistStore.resolve(
                playlist, tracks: library.tracks).0
            items.append(UI2AvatarItem(
                id: "pl-\(playlist.id)", label: playlist.name,
                track: resolved.first,
                kind: .playlist(playlist.id)))
        }
        return items
    }

    private func avatarSelected(_ item: UI2AvatarItem) -> Bool {
        switch item.kind {
        case .filter(let value):
            return collectionMode == .tracks && filter == value
        case .playlist(let id):
            return collectionMode == .playlists
                && selectedPlaylistID == id
        }
    }

    private func tapAvatar(_ item: UI2AvatarItem) {
        withAnimation(UI2Motion.resolve(
                      reduceMotion: reduceMotion,
                      .snappy(duration: 0.28))) {
            switch item.kind {
            case .filter(let value):
                collectionRaw = UI2CollectionMode.tracks.rawValue
                selectedPlaylistID = nil
                filter = value
            case .playlist(let id):
                collectionRaw =
                    UI2CollectionMode.playlists.rawValue
                selectedPlaylistID = id
            }
        }
    }

    /// 艺人头像横排（2ONE 素材一）：圆形封面、选中白圈
    /// 放大、名在下、选中项下箭头；映射全部/收藏/最近/歌单。
    private var avatarRow: some View {
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top,
                       spacing: isLandscape ? 14 : 22) {
                ForEach(avatarItems) { item in
                    avatarCell(item)
                }
            }
            .padding(.horizontal, isLandscape ? 4 : 24)
        }
        .scrollEdgeGradientBlur(axis: .horizontal, leading: 24, trailing: 24)
        .scrollIndicators(.hidden)
        .sensoryFeedback(.selection, trigger: selectedPlaylistID)
    }

    private func avatarCell(_ item: UI2AvatarItem) -> some View {
        let selected = avatarSelected(item)
        return Button { tapAvatar(item) } label: {
            VStack(spacing: isLandscape ? 2 : 5) {
                Group {
                    if let track = item.track {
                        CoverArtView(track: track,
                                     onPalette: { _ in },
                                     menuEnabled: false)
                            .equatable()
                    } else {
                        ZStack {
                            Circle().fill(DesignTokens.cardStrong)
                            Image(systemName: "music.note")
                                .foregroundStyle(
                                    DesignTokens.inkSecondary)
                        }
                    }
                }
                .frame(width: isLandscape ? 34 : 62,
                       height: isLandscape ? 34 : 62)
                .scaleEffect(selected ? 1 : 0.84)
                .clipShape(Circle())
                .overlay(Circle().stroke(
                    selected ? DesignTokens.ink
                        : DesignTokens.glassStroke,
                    lineWidth: selected ? 2.5 : 0.5))
                .shadow(color: DesignTokens.shadow,
                        radius: selected ? 10 : 4, y: 3)
                Text(item.label)
                    .font(.system(size: isLandscape ? 10 : 12,
                                  weight: selected
                                      ? .bold : .medium))
                    .foregroundStyle(selected
                                     ? DesignTokens.ink
                                     : DesignTokens.inkSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .frame(maxWidth: isLandscape ? 56 : 76)
                // 横屏隐选中箭头（白圈已表选中），省 14pt
                if !isLandscape {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(DesignTokens.inkTertiary)
                        .opacity(selected ? 1 : 0)
                        .frame(height: 14)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleButtonStyle())
        .contextMenu {
            if case .playlist(let id) = item.kind,
               let playlist = playlistStore.playlists
                   .first(where: { $0.id == id }) {
                UI2PlaylistMenuItems(playlist: playlist) {
                    deleted in
                    if selectedPlaylistID == deleted.id {
                        selectedPlaylistID = nil
                    }
                }
            }
        }
        .accessibilityLabel(item.label)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }


    /// 双列卡尺寸：按可用宽算列数与卡宽并显式定宽，
    /// 防封面 scaledToFill 把 LazyVGrid 单元格撑爆
    /// 贴边重叠（真机截图实证）。手机 2 列、宽屏增列，
    /// 卡宽封顶 210 不再过大。
    private func gridLayout(width: CGFloat)
        -> (columns: [GridItem], cardWidth: CGFloat) {
        let spacing: CGFloat = 14
        let available = max(width - 32, 200)
        // 横屏宽裕：增列 + 卡宽封顶更小，一行完整
        // 露出且第二行露头，不再一张卡占满屏高
        let count = isLandscape
            ? (available >= 620 ? 4 : 3)
            : (available >= 980 ? 4
               : (available >= 640 ? 3 : 2))
        let cardWidth = min(isLandscape ? 180 : 210,
            (available - spacing * CGFloat(count - 1))
                / CGFloat(count))
        let columns = Array(
            repeating: GridItem(.fixed(cardWidth),
                                spacing: spacing),
            count: count)
        return (columns, cardWidth)
    }

    // MARK: 专辑双列大封面卡（2ONE 素材二）

    @ViewBuilder
    private var albumGrid: some View {
        if filtered.isEmpty {
            emptyCard(icon: emptyIcon, title: emptyTitle,
                      message: emptyMessage,
                      actionTitle: "看全部曲目") {
                filter = .all
                exportFilter = .all
            }
        } else {
            GeometryReader { geo in
                let layout = gridLayout(width: geo.size.width)
                ScrollView {
                    LazyVGrid(columns: layout.columns,
                              spacing: 16) {
                        ForEach(filtered) { track in
                            albumCard(track,
                                      width: layout.cardWidth)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 16)
                    .padding(.top, gridTopInset)
                    .padding(.bottom, gridBottomInset)
                }
                .scrollEdgeEffectStyle(.soft,
                                       for: [.top, .bottom])
                .scrollIndicators(.hidden)
            }
        }
    }

    /// 双列大封面卡：封面整幅、底部融底居中标题、
    /// SINGLE 胶囊、艺人行（通道·音符）；点按播放。
    private func albumCard(_ track: CoreTrack,
                           width: CGFloat) -> some View {
        let isCurrent = engine.currentTrack?.id == track.id
        let melt = palettes[track.id]?.cardBottomMeltColor
            ?? CoverPalette.fallback.cardBottomMeltColor
        return ZStack(alignment: .bottom) {
            CoverArtView(track: track, onPalette: { palette in
                receivePalette(palette, for: track.id)
            }, menuEnabled: false)
            .equatable()
            cardBottomShade(melt: melt, track: track,
                            start: 0.46)
            VStack(spacing: 5) {
                if isCurrent {
                    Image(systemName: engine.isPlaying
                          ? "waveform" : "play.fill")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(.white)
                }
                Text(displayTitle(track))
                    .font(DesignTokens.headingFont(20))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .minimumScaleFactor(0.7)
                tagChip("SINGLE")
                Text(track.unnamedDetailSubtitle(
                        displayTitle: displayTitle(track))
                     ?? "\(track.channelCount) 通道 · \(formatTime(track.duration))")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.88))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity)
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 18)
            .frame(maxWidth: .infinity)
        }
        .frame(width: width, height: width / (isLandscape ? 0.95 : 0.76))
        .clipShape(RoundedRectangle(
            cornerRadius: 30, style: .continuous))
        .overlay(RoundedRectangle(
            cornerRadius: 30, style: .continuous)
            .stroke(DesignTokens.glassStroke,
                    lineWidth: DesignTokens.glassStrokeWidth)
            .allowsHitTesting(false))
        .shadow(color: DesignTokens.shadow, radius: 10, y: 5)
        .contentShape(RoundedRectangle(
            cornerRadius: 30, style: .continuous))
        .onTapGesture { playOrToggle(track) }
        .contextMenu { trackMenuItems(track) }
        .accessibilityLabel(
            "\(displayTitle(track))，\(formatTime(track.duration))")
    }

    // MARK: 歌单（双列卡 + 大卡融底详情）

    @ViewBuilder
    private var playlistArea: some View {
        if let id = selectedPlaylistID,
           let playlist = playlistStore.playlists
               .first(where: { $0.id == id }) {
            playlistDetail(playlist)
        } else {
            playlistGrid
        }
    }

    private var playlistGrid: some View {
        GeometryReader { geo in
            let layout = gridLayout(width: geo.size.width)
            ScrollView {
                LazyVGrid(columns: layout.columns, spacing: 16) {
                    ForEach(Array(UI2SmartList.allCases
                        .enumerated()), id: \.element.id) {
                        index, smart in
                        smartCard(smart, seed: index,
                                  width: layout.cardWidth)
                    }
                    ForEach(Array(playlistStore.playlists
                        .enumerated()), id: \.element.id) {
                        index, playlist in
                        playlistCard(playlist, seed: index + 5,
                                     width: layout.cardWidth)
                    }
                    newPlaylistCard(width: layout.cardWidth)
                }
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 16)
                .padding(.top, gridTopInset)
                .padding(.bottom, gridBottomInset)
            }
            .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
            .scrollIndicators(.hidden)
        }
    }

    /// 代表封面分散：智能列表/歌单不再全取首曲
    /// （整屏同封面同色），按 seed 轮换取曲。
    private func representative(_ tracks: [CoreTrack],
                                seed: Int) -> CoreTrack? {
        guard !tracks.isEmpty else { return nil }
        return tracks[abs(seed) % tracks.count]
    }

    private func collectionCard(
        title: String, subtitle: String, chip: String,
        track: CoreTrack?, width: CGFloat,
        action: @escaping () -> Void
    ) -> some View {
        let melt = track.flatMap { palettes[$0.id] }?
            .cardBottomMeltColor
            ?? CoverPalette.fallback.cardBottomMeltColor
        return ZStack(alignment: .bottom) {
            if let track {
                CoverArtView(track: track, onPalette: { palette in
                    receivePalette(palette, for: track.id)
                }, menuEnabled: false)
                .equatable()
            } else {
                LinearGradient(
                    colors: [DesignTokens.cardStrong,
                             DesignTokens.canvas],
                    startPoint: .top, endPoint: .bottom)
                Image(systemName: "music.note.list")
                    .font(.system(size: 40, weight: .light))
                    .foregroundStyle(DesignTokens.inkSecondary)
                    .frame(maxWidth: .infinity,
                           maxHeight: .infinity)
            }
            cardBottomShade(melt: melt, track: track,
                            start: 0.46)
            VStack(spacing: 5) {
                Text(title)
                    .font(DesignTokens.headingFont(20))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .minimumScaleFactor(0.7)
                tagChip(chip)
                Text(subtitle)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.88))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity)
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 18)
            .frame(maxWidth: .infinity)
        }
        .frame(width: width, height: width / (isLandscape ? 0.95 : 0.76))
        .clipShape(RoundedRectangle(
            cornerRadius: 30, style: .continuous))
        .overlay(RoundedRectangle(
            cornerRadius: 30, style: .continuous)
            .stroke(DesignTokens.glassStroke,
                    lineWidth: DesignTokens.glassStrokeWidth)
            .allowsHitTesting(false))
        .shadow(color: DesignTokens.shadow, radius: 10, y: 5)
        .contentShape(RoundedRectangle(
            cornerRadius: 30, style: .continuous))
        .onTapGesture(perform: action)
        .accessibilityLabel("\(title)，\(subtitle)")
    }

    private func smartCard(_ smart: UI2SmartList,
                           seed: Int,
                           width: CGFloat) -> some View {
        let tracks = smart.tracks(from: library)
        return collectionCard(
            title: smart.label,
            subtitle: "\(tracks.count) 首歌",
            chip: "智能列表",
            track: representative(tracks, seed: seed),
            width: width) {
            if let first = tracks.first {
                engine.playFromLibrary(first, queue: tracks,
                                       library: library)
            }
        }
        .contextMenu {
            Button {
                if let first = tracks.first {
                    engine.playFromLibrary(
                        first, queue: tracks, library: library)
                }
            } label: {
                Label("播放智能列表", systemImage: "play")
            }
            .disabled(tracks.isEmpty)
            if !tracks.isEmpty {
                ShareLink(items: tracks.map(\.url)) {
                    Label("分享整单文件",
                          systemImage: "square.and.arrow.up")
                }
            }
        }
    }

    private func playlistCard(
        _ playlist: UI2Playlist, seed: Int,
        width: CGFloat) -> some View {
        let resolved = playlistStore.resolve(
            playlist, tracks: library.tracks)
        return collectionCard(
            title: playlist.name,
            subtitle: "\(resolved.0.count) 首歌",
            chip: "歌单",
            track: representative(resolved.0, seed: seed),
            width: width) {
            withAnimation(UI2Motion.resolve(
                          reduceMotion: reduceMotion,
                          .snappy(duration: 0.28))) {
                selectedPlaylistID = playlist.id
            }
        }
        .contextMenu {
            UI2PlaylistMenuItems(playlist: playlist) { deleted in
                if selectedPlaylistID == deleted.id {
                    selectedPlaylistID = nil
                }
            }
        }
    }

    private func newPlaylistCard(width: CGFloat) -> some View {
        Button { showFeatures = true } label: {
            VStack(spacing: 10) {
                Image(systemName: "plus")
                    .font(.system(size: 30, weight: .semibold))
                Text("新建歌单")
                    .font(DesignTokens.headingFont(20))
                Text("在歌单工具里创建与加曲")
                    .font(.system(size: 12))
                    .foregroundStyle(DesignTokens.inkSecondary)
            }
            .foregroundStyle(DesignTokens.ink)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .liquidGlassSurface(
                in: RoundedRectangle(
                    cornerRadius: 30,
                    style: .continuous), interactive: true)
            .contentShape(RoundedRectangle(
                cornerRadius: 30,
                style: .continuous))
        }
        .buttonStyle(PressScaleButtonStyle())
        .frame(width: width, height: width / (isLandscape ? 0.95 : 0.76))
        .accessibilityLabel("新建歌单")
    }

    /// 歌单详情（2ONE 素材一）：大封面下融编号曲目列表，
    /// 随机玻璃圆 + 白播放圆压在融底边界。
    private func playlistDetail(
        _ playlist: UI2Playlist) -> some View {
        let resolved = playlistStore.resolve(
            playlist, tracks: library.tracks)
        let tracks = resolved.0
        return ScrollView {
            VStack(spacing: 12) {
                HStack(spacing: 10) {
                    Button {
                        withAnimation(UI2Motion.resolve(
                                      reduceMotion: reduceMotion,
                                      .snappy(duration: 0.28))) {
                            selectedPlaylistID = nil
                        }
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 16,
                                          weight: .bold))
                            .foregroundStyle(DesignTokens.ink)
                            .frame(width: 44, height: 44)
                            .liquidGlassSurface(
                                in: Circle(), interactive: true)
                            .contentShape(Circle())
                    }
                    .buttonStyle(PressScaleButtonStyle())
                    .accessibilityLabel("返回歌单")
                    VStack(alignment: .leading, spacing: 1) {
                        Text(playlist.name)
                            .font(DesignTokens.headingFont(20))
                            .foregroundStyle(DesignTokens.ink)
                            .lineLimit(1)
                        Text(resolved.1 > 0
                             ? "\(tracks.count) 首 · \(resolved.1) 首已缺失"
                             : "\(tracks.count) 首歌")
                            .font(.system(size: 12,
                                          weight: .medium))
                            .foregroundStyle(
                                DesignTokens.inkSecondary)
                    }
                    Spacer(minLength: 0)
                }
                if let first = tracks.first {
                    detailHero(playlist: playlist, tracks: tracks,
                               first: first)
                } else {
                    emptyCard(icon: "music.note.list",
                              title: "歌单是空的",
                              message: "去歌单工具里添加曲目",
                              actionTitle: "打开歌单工具") {
                        showFeatures = true
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, gridTopInset)
            .padding(.bottom, gridBottomInset)
        }
        .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
        .scrollIndicators(.hidden)
    }

    private func detailHero(playlist: UI2Playlist,
                            tracks: [CoreTrack],
                            first: CoreTrack) -> some View {
        let melt = palettes[first.id]?.cardBottomMeltColor
            ?? CoverPalette.fallback.cardBottomMeltColor
        return ZStack(alignment: .bottomLeading) {
            VStack(spacing: 0) {
                ZStack(alignment: .bottomLeading) {
                    CoverArtView(track: first, onPalette: { palette in
                        receivePalette(palette, for: first.id)
                    }, menuEnabled: false)
                    .equatable()
                    .frame(height: isLandscape ? 190 : 300)
                    .clipped()
                    cardBottomShade(melt: melt, track: first)
                    HStack(alignment: .bottom, spacing: 12) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("\(tracks.count) 首歌")
                                .font(.system(size: 13,
                                              weight: .medium))
                                .foregroundStyle(
                                    .white.opacity(0.72))
                            Text(playlist.name)
                                .font(DesignTokens.titleFont(
                                    isLandscape ? 26 : 32))
                                .foregroundStyle(.white)
                                .lineLimit(2)
                                .minimumScaleFactor(0.6)
                            tagChip(tracks.count <= 6 ? "EP" : "歌单")
                        }
                        .frame(maxWidth: .infinity,
                               alignment: .leading)
                        shuffleButton(queue: tracks,
                                          size: isLandscape ? 44 : 56)
                        Button {
                            engine.playFromLibrary(
                                first, queue: tracks,
                                library: library)
                        } label: {
                            Image(systemName: "play.fill")
                                .font(.system(
                                    size: isLandscape ? 19 : 24,
                                    weight: .bold))
                                .foregroundStyle(.black)
                                .frame(
                                    width: isLandscape ? 48 : 64,
                                    height: isLandscape ? 48 : 64)
                                .background(Circle().fill(.white))
                                .contentShape(Circle())
                        }
                        .buttonStyle(PressScaleButtonStyle())
                        .shadow(color: .black.opacity(0.35),
                                radius: 12, y: 5)
                        .accessibilityLabel("播放歌单")
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 14)
                }
                meltTrackList(anchor: first, queue: tracks,
                              melt: melt, limit: tracks.count,
                              playlistID: playlist.id)
            }
        }
        .clipShape(RoundedRectangle(
            cornerRadius: DesignTokens.largeCardRadius,
            style: .continuous))
        .overlay(RoundedRectangle(
            cornerRadius: DesignTokens.largeCardRadius,
            style: .continuous)
            .stroke(DesignTokens.glassStroke,
                    lineWidth: DesignTokens.glassStrokeWidth)
            .allowsHitTesting(false))
        .shadow(color: DesignTokens.shadow, radius: 12, y: 6)
    }

    // MARK: 融底曲目列表 / 随机钮 / 已导出对勾

    private func isExportedTrack(_ track: CoreTrack) -> Bool {
        let title = displayTitle(track).lowercased()
        let raw = track.title.lowercased()
        return exportedNames.contains {
            let name = $0.lowercased()
            return name.contains(title) || name.contains(raw)
        }
    }

    /// 封面下融曲目列表：编号 / 曲名 / 已导出对勾 / ···，
    /// 行点按以整队为队列播放，··· 为真曲目菜单。
    private func meltTrackList(anchor: CoreTrack,
                               queue: [CoreTrack],
                               melt: Color, limit: Int,
                               playlistID: String? = nil)
        -> some View {
        let start = queue.firstIndex { $0.id == anchor.id } ?? 0
        let rows = Array(queue.dropFirst(start).prefix(limit))
        return VStack(spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.element.id) {
                offset, track in
                meltRow(track, number: start + offset + 1,
                        queue: queue, playlistID: playlistID)
                if offset < rows.count - 1 {
                    Rectangle().fill(.white.opacity(0.12))
                        .frame(height: 0.5)
                        .padding(.leading, 52)
                }
            }
        }
        // 顶部与封面融底同相位渐入，无直角接缝；
        // 背景渐变不拦触摸（行间空隙穿透到封面按钮，
        // 行内按钮/菜单照常）
        .background {
            LinearGradient(
                stops: [
                    .init(color: DesignTokens.themed(melt)
                        .opacity(0.45), location: 0),
                    .init(color: DesignTokens.themed(melt)
                        .opacity(0.82), location: 0.18),
                    .init(color: DesignTokens.themed(melt)
                        .opacity(0.82), location: 1),
                ],
                startPoint: .top, endPoint: .bottom)
            .allowsHitTesting(false)
        }
        .background {
            Color.black.opacity(0.55)
                .allowsHitTesting(false)
        }
    }

    private func meltRow(_ track: CoreTrack, number: Int,
                         queue: [CoreTrack],
                         playlistID: String? = nil) -> some View {
        let isCurrent = engine.currentTrack?.id == track.id
        return HStack(spacing: 12) {
            Text("\(number)")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.white.opacity(0.62))
                .frame(width: 28, alignment: .center)
            Button {
                if isCurrent {
                    engine.togglePlay()
                } else {
                    engine.playFromLibrary(track, queue: queue,
                                           library: library)
                }
            } label: {
                VStack(alignment: .leading, spacing: 1) {
                    Text(displayTitle(track))
                        .font(.system(size: 15,
                                      weight: isCurrent
                                          ? .bold : .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    if let detail = track
                        .unnamedDetailSubtitle(
                            displayTitle: displayTitle(track)) {
                        Text(detail)
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(0.62))
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                .frame(maxWidth: .infinity,
                       alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressScaleButtonStyle())
            if isExportedTrack(track) {
                Image(systemName: "checkmark")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.white.opacity(0.85))
                    .accessibilityLabel("已导出")
            }
            Menu {
                trackMenuItems(track, queue: queue,
                               playlistID: playlistID)
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.white.opacity(0.85))
                    .frame(width: 40, height: 40)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("曲目菜单")
        }
        .padding(.horizontal, 14)
        // 未命名曲目多一行小字，行高随内容长（最少 48）
        .frame(minHeight: 48)
        .padding(.vertical, 4)
        // 不设整行 contentShape：无手势的命中形会
        // 盖住封面按钮成死区；行内按钮自带命中形
        // 不挂长按菜单：与整卡 contextMenu 嵌套会
        // 叠长按识别器抢横滑；本行 ··· 菜单保留全功能
    }

    /// 随机玻璃圆（2ONE）：切 loopMode 随机⇄列表；
    /// 开随机且未在播本队时随机起一首，真接线。
    private func shuffleButton(queue: [CoreTrack],
                               size: CGFloat = 56) -> some View {
        let on = engine.loopMode == .shuffle
        return Button {
            if on {
                engine.loopMode = .list
            } else {
                engine.loopMode = .shuffle
                let currentInQueue = engine.currentTrack.map {
                    current in queue.contains { $0.id == current.id }
                } ?? false
                if !currentInQueue, let pick = queue.randomElement() {
                    engine.playFromLibrary(pick, queue: queue,
                                           library: library)
                }
            }
        } label: {
            Image(systemName: "shuffle")
                .font(.system(size: size * 0.36, weight: .bold))
                .foregroundStyle(on ? DesignTokens.accent
                                     : Color.white)
                .frame(width: size, height: size)
                .background(.black.opacity(0.30), in: Circle())
                .liquidGlassSurface(in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(PressScaleButtonStyle())
        .accessibilityLabel(on ? "关闭随机播放" : "随机播放")
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}
