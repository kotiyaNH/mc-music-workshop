import SwiftUI
import UIKit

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
        case .name: return "名称 A→Z"
        case .duration: return "时长 长→短"
        case .recent: return "最近播放优先"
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
    @Environment(\.colorScheme) private var exploreScheme
    @Environment(\.verticalSizeClass)
    private var verticalSizeClass
    @Environment(\.ui2InTabletWindow)
    private var inTabletWindow

    /// iPhone 横屏紧凑（高约 390pt）：顶栏/头像行
    /// 横向并排、转盘压扁、大卡按可用高钳制；
    /// 竖屏全部原数值零变化。
    private var isLandscape: Bool {
        UI2Landscape.isCompact(verticalSizeClass)
    }
    /// 顶栏走 overlay 浮层（同工坊页已验证结构，
    /// 27.8.4：safeAreaBar+入场 offset+滚动边缘
    /// 效应组合是曲库独有嫌疑类，整类撤掉）；
    /// 内容顶部避让同源推导：顶距 8+栏高+
    /// 不同组间隙 16（间距横竖同档不缩放，
    /// 只栏高走组件缩放）。
    private var topBarClearance: CGFloat {
        DesignTokens.topBarInset
            + DesignTokens.scaled(
                DesignTokens.capsulePrimaryHeight,
                landscape: isLandscape) + DesignTokens.gap
    }
    private var chromeTopInset: CGFloat { topBarClearance }
    /// 转盘底距（安全区坐标）：即末行避让，
    /// 转盘底与 Dock 顶间隙恒 16（不同组档，
    /// 不再人为压 4 破坏档位）。
    private var dialBottomInset: CGFloat {
        // 平板窗口内无 Dock：只留 16 呼吸，
        // 旧口径含 Dock 避让悬空约 68 压末行
        inTabletWindow ? 16
            : DesignTokens.bottomClearancePadding(
                landscape: isLandscape)
    }
    /// 大卡底部避让 = 筛选底距 + 筛选高
    /// （竖两行 80 / 横一行 44）+ 不同组
    /// 间隙 16，逐项推导不再手算。
    private var chromeBottomInset: CGFloat {
        // 内容侧只算转盘本体高+间隙+16 呼吸：
        // Dock 那份已由根 safeAreaInset 承载，
        // 不再把 dialBottomInset（含 Dock 避让）
        // 整份叠进内容底距双重避让。
        if chromeHidden {
            return 16
        }
        return 16 + (isLandscape ? 44 : 80)
            + DesignTokens.gap
    }
    private var gridTopInset: CGFloat { topBarClearance }
    /// 滚动内容底距只留 16 呼吸：Dock 避让已由
    /// 根 safeAreaInset 承载（视口底边在 Dock
    /// 上方），再垫 dockClearance 是双重避让。
    /// 转盘 overlay 定位走 dialBottomInset 不动
    /// （overlay 贴物理底，属单份避让）。
    private var gridBottomInset: CGFloat { 16 }
    private var chromeButtonSize: CGFloat {
        DesignTokens.scaled(
            DesignTokens.barHeight,
            landscape: isLandscape)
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
    /// 每首歌折叠管理：当前展开的曲目 id
    @State private var expandedTrackID: String?
    @State private var commandDrafts: [String: String] = [:]
    /// 最近打开的歌单：返回时其卡 zIndex 最高，
    /// 共享封面/标题缩回途中不被邻卡盖住。
    @State private var lastPlaylistID: String?

    /// 筛选与排序/视图同口径落盘（旧版 @State，
    /// 切页/重启即回全部，与搜索页筛选保留不一致）
    @AppStorage("ui2ExploreFilter")
    private var filterRaw = UI2ExploreFilter.all.rawValue
    @AppStorage("ui2ExploreExportFilter")
    private var exportFilterRaw =
        UI2ExploreExportFilter.all.rawValue
    private var filter: UI2ExploreFilter {
        get { UI2ExploreFilter(rawValue: filterRaw) ?? .all }
        nonmutating set { filterRaw = newValue.rawValue }
    }
    private var exportFilter: UI2ExploreExportFilter {
        get {
            UI2ExploreExportFilter(
                rawValue: exportFilterRaw) ?? .all
        }
        nonmutating set {
            exportFilterRaw = newValue.rawValue
        }
    }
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
    /// 更换封面入口目标（长按/··· 菜单触发）
    @State private var coverTarget: UI2CoverEntryTarget?
    /// 封面保存后递增：CoverArtView equatable
    /// 只比曲目字段，靠 id 变化强制重建重读
    /// 新封面（大卡/列表/专辑/歌单代表同批）。
    @State private var coverRevision = 0
    /// 沉浸隐藏：顶栏/头像行/刻度/转盘可整体隐藏，
    /// 大卡随之放大；隐藏后顶部留小胶囊恢复
    /// （真机反馈：上面几个固定着没法隐藏）。
    @State private var chromeHidden = false
    /// 顶栏实测内宽：窄分屏（320）段宽反算防溢出
    @State private var topBarWidth: CGFloat = 0
    @StateObject private var trackActions =
        UI2TrackActionController()
    @State private var exportedNames: [String] = []
    /// filtered 缓存：播放时钟高频发布会重算
    /// body，排序/筛选只在输入变化时重算，不跟帧跑。
    /// 歌单共享元素转场命名空间：歌单卡封面/标题
    /// 与详情 hero 同 id 同 namespace 一进到底，
    /// 返回缩回原卡（见 playlistShared）。
    @Namespace private var playlistNS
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
        // 标题快照只算一次供缓存与筛选共用：旧版
        // computeFiltered 内再算第二遍（全库标题
        // 格式化+未命名排序），每次收藏/最近/别名
        // 变化主线程双倍开销，播放切歌即卡一帧。
        let titles = titleSnapshot()
        titleCache = titles
        filteredCache = computeFiltered(titles: titles)
        filteredComputed = true
        filteredRevision += 1
    }

    private func computeFiltered(
        titles: [String: String]? = nil) -> [CoreTrack] {
        let titles = titles ?? titleSnapshot()
        let exportedLower = exportedNames.map {
            $0.lowercased()
        }
        func isExported(_ track: CoreTrack) -> Bool {
            Self.matchesExportRecord(
                displayTitle: titles[track.id] ?? track.title,
                rawTitle: track.title,
                exportedLower: exportedLower)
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
                let byTitle = $0.title
                    .localizedStandardCompare($1.title)
                if byTitle != .orderedSame {
                    return byTitle == .orderedAscending
                }
                return $0.track.id < $1.track.id
            }
        case .duration:
            sorted = decorated.sorted {
                if $0.track.duration != $1.track.duration {
                    return $0.track.duration
                        > $1.track.duration
                }
                let byTitle = $0.title
                    .localizedStandardCompare($1.title)
                if byTitle != .orderedSame {
                    return byTitle == .orderedAscending
                }
                return $0.track.id < $1.track.id
            }
        case .recent:
            sorted = decorated.sorted {
                if $0.recency != $1.recency {
                    return $0.recency > $1.recency
                }
                let byTitle = $0.title
                    .localizedStandardCompare($1.title)
                if byTitle != .orderedSame {
                    return byTitle == .orderedAscending
                }
                return $0.track.id < $1.track.id
            }
        }
        return sorted.map(\.track)
    }

    /// 已导出判定：导出文件名恒为
    /// 「<清洗后曲名>-<语法/注入音乐…>」，按
    /// 「曲名-」前缀精确匹配。旧版任意子串包含：
    /// 曲名是「A」/空时几乎每条记录都命中，
    /// 未导出被误报已导出、筛选结果全错。
    static func matchesExportRecord(
        displayTitle: String, rawTitle: String,
        exportedLower: [String]) -> Bool {
        let bases = [displayTitle, rawTitle].map {
            WCEngine.sanitizeFileBase($0, fallback: "")
                .lowercased()
        }.filter { !$0.isEmpty }
        guard !bases.isEmpty else { return false }
        return exportedLower.contains { record in
            bases.contains { record.hasPrefix($0 + "-") }
        }
    }

    // MARK: - 主体

    /// 2ONE 图二叠层：内容铺满全高滚到悬浮顶栏/Dock
    /// 下方，由原生 Liquid Glass 模糊透出；顶栏/头像/
    /// 刻度/转盘为 overlay，不占布局高度。各滚动区
    /// 自带上下 inset，首末行可滚出栏外。
    var body: some View {
        ZStack(alignment: .top) {
            // 分段切换瞬时换内容：撤 gradientBlurSlide
            // 转场+动画（核弹轮，顶栏点不动四轮未愈，
            // 转场副本/动画事务整类排除；切没切一眼
            // 可见，不靠滑动动画证明）。
            middle
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            // 顶栏/头像行下渐变模糊：内容滑入 overlay
            // 区先化开，不锐利透字（50清单#1）
            // 色雾铺满到状态栏：旧版只在安全区内，
            // 卡片色透进状态栏且在安全区边切出黑线
            // （真机实证）；延到屏顶渐变同相位。
            GradientBlurScrim(edge: .top,
                              height: isLandscape ? 96 : 160,
                              strength: 0.85)
                .ignoresSafeArea(.container, edges: .top)
                .allowsHitTesting(false)
            // 转盘/刻度带下加高色雾（#2，Shell 160 不够）
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                GradientBlurScrim(edge: .bottom,
                                      height: isLandscape ? 96 : 160,
                                  strength: 0.8)
                    .ignoresSafeArea(.container,
                                     edges: .bottom)
            }
            .allowsHitTesting(false)
            // 最上面标签栏恒显不隐藏；只隐藏头像行圆形/
            // 刻度/转盘，且移出层级（只设 opacity 头像
            // 圆圈真机残留不隐，实证）。
            // 顶/底 chrome 分开贴边，中间绝不放全高
            // Spacer：Spacer 是实体视图会吃掉命中，
            // 盖住大卡后整页按钮点不动、轮播滑不动
            // （真机实证）。标签栏恒显不隐藏。
        }
        // chrome 走 overlay 贴边，不再用全高 frame
        // 铺满 ZStack：全高 frame 层压在内容上方，
        // 命中区一旦被子视图形状撑满就会整页
        // 点不动（歌单卡点不进详情真机实证路径）。
        // overlay 只占 chrome 本体高度，中间区域
        // 触摸直达内容。
        // 顶栏 overlay 贴顶（同工坊页），不走
        // safeAreaBar、不挂入场 offset：栏首帧即在
        // 终位，层序 zIndex 写死压内容与色雾之上。
        .overlay(alignment: .top) {
            GradientBlurScrim(edge: .top, height: 148,
                              strength: 0.92)
                .ignoresSafeArea(.container, edges: .top)
        }
        .overlay(alignment: .top) {
            topBar
                .padding(.horizontal, DesignTokens.margin)
                .padding(.top, DesignTokens.topBarInset)
                .zIndex(1)
        }
        .overlay(alignment: .bottom) {
            if !chromeHidden, collectionMode == .tracks {
                compactFilterBar
                    .padding(.horizontal, DesignTokens.margin)
                    .padding(.bottom, dialBottomInset)
                .ui2StaggerAppear(3, key: "explore-dial")
                .transition(.gradientBlurPop)
            }
        }
        .animation(UI2Motion.resolve(
            reduceMotion: reduceMotion,
            UI2Motion.pageCurve),
            value: chromeHidden)
        // 不铺自有底色：canvas + 环境光由 Shell UI2Backdrop 承接
        .tint(DesignTokens.accent)
        .sheet(isPresented: $showFeatures) {
            UI2FeaturesView(onClose: { showFeatures = false })
                .gradientBlurAppear()
                .presentationBackground(DesignTokens.canvas)
        }
        .ui2CoverPicker(target: $coverTarget) {
            coverRevision += 1
            palettes.removeAll()
            paletteBox.pending.removeAll()
            reportAmbient()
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
        // 单层 HStack，绝不 ZStack 把整宽
        // HStack{圆钮+Spacer+圆钮} 压在分段胶囊
        // 上层：Spacer 区域正好整幅盖住居中分段
        // （393 宽时 Spacer 约 x68…325，分段
        // x94…298 全在其内），Spacer 即使关
        // allowsHitTesting 真机分段仍点不动
        // （27.8.2 截图实证：选中歌单切不走）。
        // 两侧圆钮等宽（48/横 41），单层排布
        // 分段天然真居中，且上方再无任何覆盖层。
        // 27.8.15 原生控件：单层 HStack，系统 segmented+原生玻璃圆钮，无容器罩组。
        HStack(spacing: 0) {
            menuCircle
            Spacer(minLength: 0)
                .allowsHitTesting(false)
            collectionSegment
            Spacer(minLength: 0)
                .allowsHitTesting(false)
            hideChromeButton
        }
        .frame(height: DesignTokens.scaled(
            DesignTokens.capsulePrimaryHeight,
            landscape: isLandscape))
        .background(GeometryReader { geo in
            Color.clear
                .onAppear { topBarWidth = geo.size.width }
                .onChange(of: geo.size.width) { _, w in
                    topBarWidth = w
                }
        })
    }

    /// 顶栏点按震动：命中即震（含点已选中段），
    /// 真机一测分清「没点中」还是「点了没切」。
    private func topBarHaptic() {
        UIImpactFeedbackGenerator(style: .light)
            .impactOccurred()
    }

    /// 右圆钮：隐藏顶栏/头像/转盘进沉浸大卡，
    /// 隐藏后顶部小胶囊恢复（不靠手势猜）。
    /// 原生玻璃 UIButton，命中/按压全系统行为。
    private var hideChromeButton: some View {
        Button {
            topBarHaptic()
            chromeHidden.toggle()
        } label: {
            GlassCircleLabel(
                systemImage: chromeHidden
                    ? "chevron.down" : "chevron.up",
                diameter: chromeButtonSize,
                iconSize: isLandscape ? 17 : 20)
        }
        .buttonStyle(PressScaleButtonStyle())
        .accessibilityLabel(
            chromeHidden ? "显示转盘" : "隐藏转盘")
    }

    /// 左圆钮（2ONE 歌单页）：排序/视图/歌单工具，
    /// 原生玻璃 UIButton + UIMenu（系统菜单呈现，
    /// 功能一项不少：排序三档带勾选/歌单工具/
    /// 音色/视图）。
    private var menuCircle: some View {
        Menu {
            Menu("排序") {
                ForEach(UI2ExploreSort.allCases,
                        id: \.self) { item in
                    Button {
                        topBarHaptic()
                        sortRaw = item.rawValue
                    } label: {
                        if sort == item {
                            Label(item.label,
                                  systemImage: "checkmark")
                        } else {
                            Text(item.label)
                        }
                    }
                }
            }
            Button {
                topBarHaptic()
                showFeatures = true
            } label: {
                Label("歌单 · 工具",
                      systemImage: "music.note.list")
            }
            Button {
                topBarHaptic()
                tapTimbre()
            } label: {
                Label(timbreLabel,
                      systemImage: "headphones")
            }
            Button {
                topBarHaptic()
                viewModeRaw = (viewMode == .gallery
                    ? UI2ExploreViewMode.list
                    : UI2ExploreViewMode.gallery).rawValue
            } label: {
                Label(viewMode == .gallery
                        ? "列表视图" : "画廊视图",
                      systemImage: viewMode == .gallery
                        ? "list.bullet"
                        : "rectangle.stack")
            }
        } label: {
            GlassCircleLabel(
                systemImage: "line.3.horizontal",
                diameter: chromeButtonSize,
                iconSize: isLandscape ? 17 : 20)
        }
        .buttonStyle(PressScaleButtonStyle())
        .accessibilityLabel(
            "排序与视图，当前\(sort.label)")
    }

    /// 单曲/歌单/专辑原生三段恒显（真机要求：
    /// 上面那个一直有）：任何形态下单曲都在，
    /// 不再切到歌单就把单曲藏进菜单。段宽恒定
    /// 不跳变，选中态系统原生呈现（见下）。
    private var segmentModes: [UI2CollectionMode] {
        UI2CollectionMode.allCases
    }

    /// 分段选择桥接：set 时清歌单选中，再写
    /// 唯一状态源 collectionRaw（玻璃分段
    /// 写此桥，瞬时切换）。
    private var collectionBinding: Binding<UI2CollectionMode> {
        Binding(
            get: { collectionMode },
            set: { mode in
                if mode != .playlists {
                    selectedPlaylistID = nil
                }
                collectionRaw = mode.rawValue
            })
    }

    /// 三段恒显玻璃胶囊：高与圆钮齐（56/横47），
    /// 段宽66×3+内距8+段距4=210；402标尺：
    /// 页边24+圆56+间隙16+胶囊210+间隙16+
    /// 圆56+页边24=402，间隙16同档不重叠。
    private var collectionSegment: some View {
        // 玻璃底衬胶囊 + plain 段（GlassSegmentedBar）：
        // 静息即有反光折射，选中滑块实心反色；
        // 点已选中段震动。段宽 72×3、高与圆钮齐。
        GlassSegmentedBar(
            options: segmentModes.map {
                .init(value: $0, title: $0.label)
            },
            selection: Binding(
                get: { collectionMode },
                set: { mode in
                    topBarHaptic()
                    collectionBinding.wrappedValue = mode
                }),
            height: chromeButtonSize,
            // 窄宽反算段宽：内宽-双圆钮-段距内距
            // 均分三段，402 标尺仍 66 不变，
            // 320 分屏约 49 不再溢出挤圆钮
            segmentWidth: {
                let base = DesignTokens.scaled(
                    70, landscape: isLandscape) - 4
                guard topBarWidth > 0 else { return base }
                let fit = (topBarWidth
                    - chromeButtonSize * 2 - 12) / 3
                return min(base, max(44, fit))
            }(),
            fontSize: isLandscape ? 15 : 17,
            onReselect: { topBarHaptic() })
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
        if library.tracks.isEmpty,
            collectionMode == .tracks {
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
        // 导出状态叠加时先说清是组合无结果：
        // 有收藏但都没导出时旧版误报「还没有收藏」
        if exportFilter != .all, !baseTracks.isEmpty {
            return "\(filter.label)里没有"
                + "\(exportFilter.label)的曲目"
        }
        switch filter {
        case .favorites: return "还没有收藏"
        case .recent: return "还没有最近播放"
        case .all: return "这个状态下没有曲目"
        }
    }
    private var emptyMessage: String {
        if exportFilter != .all, !baseTracks.isEmpty {
            return exportFilter == .exported
                ? "去工坊导出一首，或点下方看全部曲目"
                : "这里的曲目都已导出，点下方看全部曲目"
        }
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
    /// inset=false：调用方已带页边距/上下 inset
    /// （歌单详情），空卡不再叠第二份双边距。
    private func emptyCard(icon: String, title: String,
                           message: String, actionTitle: String?,
                           loading: Bool = false,
                           inset: Bool = true,
                           action: @escaping () -> Void) -> some View {
        VStack(spacing: DesignTokens.titleGap) {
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
                .scaledFont(
                    size: isLandscape ? 17 : 20,
                    weight: .bold, relativeTo: .title3)
                .foregroundStyle(DesignTokens.ink)
            Text(message)
                .scaledFont(size: 13, relativeTo: .subheadline)
                .foregroundStyle(DesignTokens.inkSecondary)
                .multilineTextAlignment(.center)
            if let actionTitle {
                Button(action: action) {
                    Text(actionTitle)
                        .scaledFont(size: 14, weight: .bold, relativeTo: .body)
                        .foregroundStyle(DesignTokens.primaryInk)
                        .padding(.horizontal, DesignTokens.gap)
                        .frame(height: 44)
                        .background(Capsule()
                            .fill(DesignTokens.primaryFill))
                        .contentShape(Capsule())
                }
                .buttonStyle(PressScaleButtonStyle())
                // 说明→按钮不同组 16：spacing 已垫
                // 8，此处只补 8，合并总距 16 不双叠
                .padding(.top, DesignTokens.titleGap)
            }
        }
        .padding(isLandscape ? DesignTokens.gap : DesignTokens.margin)
        .frame(maxWidth: isLandscape ? 460 : 340)
        .liquidGlassSurface(
            in: RoundedRectangle(
                cornerRadius: DesignTokens.largeCardRadius,
                style: .continuous))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ui2StaggerAppear(1, key: "explore-empty")
        .padding(.horizontal,
                 inset ? DesignTokens.margin : 0)
        .padding(.top, inset ? gridTopInset : 0)
        .padding(.bottom, inset ? gridBottomInset : 0)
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
                      min(560, geo.size.width * 0.84) * 1.58)
            let cardWidth = isLandscape
                ? min(geo.size.width * 0.46,
                      max(cardHeight * 1.85, 220))
                // 宽屏卡宽封顶 560 并按高反推保
                // 1.58 比例，最大化窗不再上下空一大截；
                // 手机 0.84 宽口径不变
                : min(560, geo.size.width * 0.84,
                      max(cardHeight, 0) / 1.58)
            let sideMargin = max((geo.size.width - cardWidth) / 2, 0)
            // 3D 翻转闸门：scrollTransition 是滚动
            // 位置直驱、无动画曲线可 resolve，关
            // 优雅动画/减弱动态时角度恒 0（其余既有
            // 缩放/透明/下沉口径不变）。
            let flipEnabled = UI2Motion.elegantEnabled
                && !reduceMotion
            ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                LazyHStack(spacing: DesignTokens.gap) {
                    ForEach(filtered) { track in
                        carouselCard(track, width: cardWidth,
                                     height: cardHeight,
                                     flipEnabled: flipEnabled)
                            .id(track.id)
                    }
                }
                .scrollTargetLayout()
            }
            // 旋转卡宽/间距/边距全变，滚动偏移按
            // pt 原样保留会把居中卡换成另一首；
            // 布局落定后按 heroID 重新居中（不用
            // scrollPosition 绑定，理由见下）。
            .onChange(of: isLandscape) { _, _ in
                guard let heroID else { return }
                DispatchQueue.main.async {
                    proxy.scrollTo(heroID, anchor: .center)
                }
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
        }
        // chrome 隐藏时大卡放大占满（只留恢复胶囊/Dock）
        // 不动画 padding/卡尺寸：逐帧改 ScrollView 几何
        // + 每卡融底重栅格 = 切换时整屏卡死（真机实证
        // 「卡屏特别大」）。chrome 本体仍渐变淡出，
        // 大卡一次性落位，滚动偏移不被动画拽偏溢出。
        .padding(.top, chromeTopInset)
        .padding(.bottom, chromeBottomInset)
    }

    /// 单张轮播卡（拆分边界）：frame/zIndex/
    /// scrollTransition 不再与 heroCard 本体同属
    /// 一个表达式，推断在各函数边界收口。
    private func carouselCard(_ track: CoreTrack,
                              width: CGFloat, height: CGFloat,
                              flipEnabled: Bool) -> some View {
        heroCard(track, cardWidth: width)
            .frame(width: width, height: height)
            // shadow 非 VisualEffect 方法，静态挂在
            // scrollTransition 内侧随整卡一起变换
            // （原动态值居中 radius 18 / y 10）。
            .shadow(color: DesignTokens.shadow,
                    radius: 18, y: 10)
            .zIndex(track.id == heroID ? 2 : 1)
            .scrollTransition(.interactive,
                              axis: .horizontal) { content, phase in
                // 官方签名：闭包 (EmptyVisualEffect,
                // ScrollTransitionPhase) -> some
                // VisualEffect，只能链 VisualEffect
                // 方法（opacity/scaleEffect/offset/
                // rotation3DEffect），不挂 ViewModifier
                // /shadow。数值显式定型防推断超时。
                // 动画总闸关时整卡恒等（旧版只闸翻转角，
                // 缩放/下沉/透明照动，与减动效语义冲突）
                let distance: Double = flipEnabled
                    ? abs(phase.value) : 0
                let opacity: Double = 1 - distance * 0.28
                let scale: CGFloat = CGFloat(1 - distance * 0.045)
                let offsetY: CGFloat = CGFloat(distance * 16)
                let angle: Double = flipEnabled ? phase.value * -26 : 0
                return content
                    .opacity(opacity)
                    .scaleEffect(scale)
                    .offset(y: offsetY)
                    .rotation3DEffect(
                        .degrees(angle),
                        axis: (x: 0, y: 1, z: 0),
                        anchor: .center,
                        perspective: 0.45)
            }
    }

    private func heroCard(_ track: CoreTrack,
                          cardWidth: CGFloat) -> some View {
        let isCurrent: Bool = engine.isCurrent(track)
        let melt: Color = palettes[track.id]?.cardBottomMeltColor
            ?? CoverPalette.fallback.cardBottomMeltColor
        return ZStack(alignment: .bottomLeading) {
            heroCoverButton(track)
            heroTopScrim
            cardBottomShade(melt: melt, track: track)
            heroBottomContent(track, isCurrent: isCurrent,
                              melt: melt, cardWidth: cardWidth)
            cardMenu(track)
        }
        // 锁提案尺寸：子层（封面/融底）绝不反撑整卡
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipShape(heroCardShape)
        .overlay(heroCardBorder)
        .contextMenu { trackMenuItems(track) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(
            "\(displayTitle(track))，\(formatTime(track.duration))")
    }

    private var heroCardShape: RoundedRectangle {
        RoundedRectangle(
            cornerRadius: DesignTokens.largeCardRadius,
            style: .continuous)
    }

    private var heroCardBorder: some View {
        heroCardShape
            .stroke(DesignTokens.glassStroke,
                    lineWidth: DesignTokens.glassStrokeWidth)
            .allowsHitTesting(false)
    }

    /// 点按只挂封面层：与播放键/菜单互不叠加不双触发；
    /// 长按走整卡曲目菜单（封面模板菜单让位，
    /// 播放页封面仍可切模板）
    private func heroCoverButton(_ track: CoreTrack) -> some View {
        Button { playOrToggle(track) } label: {
            CoverArtView(track: track, onPalette: { palette in
                receivePalette(palette, for: track.id)
            }, menuEnabled: false)
            .equatable()
            .id("cover-\(track.id)-\(coverRevision)")
            .frame(maxWidth: .infinity,
                   maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// 卡顶渐变融进画布：隐藏 chrome 后卡顶上移，
    /// 顶栏色雾够不到卡顶，封面直边切黑底无渐变
    /// （真机实证）；卡内自带顶部羽化与底融同相位。
    private var heroTopScrim: some View {
        LinearGradient(
            stops: [
                .init(color: DesignTokens.canvas
                    .opacity(0.55), location: 0),
                .init(color: DesignTokens.canvas
                    .opacity(0.18), location: 0.12),
                .init(color: .clear, location: 0.26),
            ],
            startPoint: .top, endPoint: .bottom)
        .allowsHitTesting(false)
    }

    private func heroBottomContent(_ track: CoreTrack,
                                   isCurrent: Bool,
                                   melt: Color,
                                   cardWidth: CGFloat) -> some View {
        // SE 卡宽约 315（375×0.84），标准机 ≥327；
        // ≤320 判窄卡：按钮缩小、融底只露 2 行
        let isNarrowCard = !isLandscape && cardWidth <= 320
        return VStack(spacing: 0) {
            cardInfo(track, isCurrent: isCurrent,
                     isNarrowCard: isNarrowCard)
            // 横屏卡高有限：融底曲目行让位给封面
            // 与标题/播放键（列表模式仍可浏览全队）；
            // SE 竖屏卡高同样紧，融底 3 行压 2 行
            meltTrackList(anchor: track, queue: filtered,
                          melt: melt,
                          limit: isLandscape ? 0
                              : (isNarrowCard ? 2 : 3))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity,
               alignment: .bottom)
    }

    /// 渐变模糊融底：封面本体再叠一份，只保留下半部
    /// （渐变遮罩羽化）并大半径模糊，封面下缘化成
    /// 色雾融进 melt；再压多停靠点 melt 渐变与
    /// ≥54% 黑遮罩保白字对比 ≥4.5:1。无硬切边。
    private func cardBottomShade(melt: Color,
                                 track: CoreTrack? = nil,
                                 start: Double = 0.38)
        -> some View {
        // 不再叠第二份封面副本模糊：每卡一份离屏
        // blur+drawingGroup，隐藏/滚动时逐帧重栅格
        // 是卡屏主因；GradientBlurMelt 色雾+黑罩
        // 多停靠点渐变已羽化无硬边（track 参数保留
        // 调用口径，不再取封面）。
        ZStack {
            GradientBlurMelt(melt: melt, start: start)
            LinearGradient(
                stops: [
                    .init(color: .clear,
                          location: start + 0.14),
                    .init(color: .black.opacity(0.50),
                          location: start + 0.38),
                    .init(color: .black.opacity(0.74),
                          location: 1),
                ],
                startPoint: .top, endPoint: .bottom)
        }
        .clipped()
        .allowsHitTesting(false)
    }

    private func cardInfo(_ track: CoreTrack, isCurrent: Bool,
                          isNarrowCard: Bool = false) -> some View {
        HStack(alignment: .bottom, spacing: DesignTokens.titleGap) {
            VStack(alignment: .leading,
                   spacing: DesignTokens.titleGap) {
                if !isLandscape {
                    Text("\(track.channelCount) 通道 · \(track.noteCount.formatted()) 音符")
                        .scaledFont(size: 13, weight: .medium, relativeTo: .subheadline)
                        .foregroundStyle(.white.opacity(0.92))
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
                HStack(spacing: DesignTokens.iconGap) {
                    Text(formatTime(track.duration))
                    if library.isFavorite(track) {
                        Image(systemName: "star.fill")
                            .foregroundStyle(DesignTokens.isMono
                                             ? Color.white
                                             : Color.yellow)
                            .transition(
                                (reduceMotion
                                 || !UI2Motion.elegantEnabled)
                                ? .opacity
                                : .scale(scale: 0.4)
                                    .combined(with: .opacity))
                    }
                    if isCurrent {
                        Text(engine.isPreparingPlayback
                             ? "· 准备中"
                             : engine.loadFailed
                                 ? "· 播放失败，点按重试"
                                 : engine.isPlaying
                                     ? "· 播放中" : "· 已打开")
                    }
                }
                .scaledFont(size: 12, weight: .semibold, relativeTo: .footnote)
                .foregroundStyle(.white.opacity(0.92))
                .lineLimit(1)
                if !isLandscape,
                   let detail = track.unnamedDetailSubtitle(
                    displayTitle: displayTitle(track)) {
                    Text(detail)
                        .scaledFont(size: 11, weight: .medium, relativeTo: .caption)
                        .foregroundStyle(.white.opacity(0.92))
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
            // 文字组↔按钮组真实距 = spacing 8 +
            // Spacer 0 + spacing 8 = 16（不同组）；
            // 随机↔播放 = 8（同组）。合并计算，
            // 不再 spacing 12+Spacer 8 双叠成 32。
            Spacer(minLength: 0)
            // SE 窄卡：随机 56→44、播放 64→52，
            // 标题多留约 24pt 不被按钮挤截断
            shuffleButton(queue: filtered,
                          size: isLandscape || isNarrowCard
                              ? 44 : 56)
            // 2ONE 白色大圆播放键：恒白底黑图标（不随深浅反转）
            Button { playOrToggle(track) } label: {
                Group {
                    if isCurrent
                        && engine.isPreparingPlayback {
                        PreparingPlaybackIndicator(
                            color: .black)
                    } else if isCurrent
                                && engine.loadFailed {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(
                                size: isLandscape ? 19
                                    : (isNarrowCard ? 20 : 24),
                                weight: .bold))
                    } else {
                        Image(systemName:
                              isCurrent && engine.isPlaying
                              ? "pause.fill" : "play.fill")
                            .contentTransition(
                                .symbolEffect(.replace))
                            .font(.system(
                                size: isLandscape ? 19
                                    : (isNarrowCard ? 20 : 24),
                                weight: .bold))
                    }
                }
                    .foregroundStyle(.black)
                    .frame(width: isLandscape ? 48
                               : (isNarrowCard ? 52 : 64),
                           height: isLandscape ? 48
                               : (isNarrowCard ? 52 : 64))
                    .background(Circle().fill(.white))
                    .contentShape(Circle())
            }
            .buttonStyle(PressScaleButtonStyle())
            .animation(UI2Motion.resolve(
                reduceMotion: reduceMotion,
                UI2Motion.popCurve),
                value: isCurrent && engine.isPlaying)
            .shadow(color: .black.opacity(0.35), radius: 12, y: 5)
            .zIndex(3)
            .accessibilityLabel(
                isCurrent && engine.isPreparingPlayback
                    ? "准备中 \(displayTitle(track))"
                    : isCurrent && engine.loadFailed
                        ? "重试播放 \(displayTitle(track))"
                        : isCurrent && engine.isPlaying
                            ? "暂停 \(displayTitle(track))"
                            : "播放 \(displayTitle(track))")
        }
        .padding(.horizontal, DesignTokens.gap)
        .padding(.bottom, DesignTokens.gap)
    }

    /// 右上玻璃 Menu：播放 / 收藏 / 重命名 / 删除，全接线。
    private func cardMenu(_ track: CoreTrack) -> some View {
        // 不用 Spacer 撑满整卡定位：Spacer 吃命中，
        // 封面点按与轮播拖动全被它吞（真机实证）
        Menu {
                    trackMenuItems(track)
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: isLandscape ? 34 : 38,
                               height: isLandscape ? 34 : 38)
                        .background(.black.opacity(0.55), in: Circle())
                        .liquidGlassSurface(in: Circle())
                        .contentShape(Circle())
                        // 视觉 38/横 34，命中扩到 48
                        .expandedTouchTarget(
                            horizontal: isLandscape ? 7 : 5,
                            vertical: isLandscape ? 7 : 5)
                }
                .accessibilityLabel("曲目菜单")
        .padding(DesignTokens.gap)
        .frame(maxWidth: .infinity, maxHeight: .infinity,
               alignment: .topTrailing)
    }

    private func trackMenuItems(
        _ track: CoreTrack,
        queue: [CoreTrack]? = nil,
        playlistID: String? = nil,
        coverAsAlbum: Bool = false) -> some View {
        Group {
            UI2TrackMenuItems(
                track: track, queue: queue ?? filtered,
                title: displayTitle(track),
                playlistID: playlistID,
                onRenamed: { old, renamed in
                    if heroID == old.id {
                        heroID = renamed.id
                    }
                })
            Divider()
            // 更换封面入口不藏：长按与 ··· 菜单
            // 同一份（大卡/列表/专辑/歌单曲目行）
            Button {
                if coverAsAlbum {
                    coverTarget = .album(
                        id: track.id,
                        title: displayTitle(track))
                } else {
                    // 指纹含整文件 SHA256：后台算完
                    // 再开选择器，不卡菜单点按主线程
                    let title = displayTitle(track)
                    Task {
                        let fingerprint =
                            await MidiCoverArtEngine
                                .coverFingerprint(for: track)
                        coverTarget = .track(
                            id: fingerprint, title: title)
                    }
                }
            } label: {
                Label("更换封面",
                      systemImage: "photo.on.rectangle")
            }
        }
    }

    /// 全入口统一：当前曲 toggle（准备中再点不取消
    /// 意图，见 CorePlayer.togglePlay），非当前曲
    /// 单 load 带断点点播。
    private func playOrToggle(_ track: CoreTrack) {
        playOrToggle(track, queue: filtered)
    }

    private func playOrToggle(_ track: CoreTrack,
                              queue: [CoreTrack]) {
        if engine.isCurrent(track) {
            // 接管本表面队列再 toggle：下一首按
            // 所见列表走，不回退旧表面队列
            engine.adoptQueue(queue)
            engine.togglePlay()
        } else {
            engine.playFromLibrary(
                track, queue: queue,
                resumePosition:
                    library.resumePosition(for: track))
        }
    }

    /// 集合（歌单/智能列表）播放键文案：首曲即当前
    /// 曲时与 toggle 行为对齐，不再写「播放」却暂停。
    private func collectionPlayLabel(
        first: CoreTrack, fallback: String) -> String {
        guard engine.isCurrent(first) else {
            return fallback
        }
        if engine.isPreparingPlayback { return "准备中" }
        if engine.loadFailed { return "重试播放" }
        return engine.isPlaying ? "暂停" : fallback
    }

}

// MARK: - 列表模式

extension UI2ExploreView {
    private var trackList: some View {
        List {
            ForEach(filtered) { track in
                listRow(track)
                    .ui2CardScrollTransition()
                    // 行间真实距 = 上下 inset 8+8=16
                    // （不同项档）；左右即页边距 24
                    .listRowInsets(EdgeInsets(
                        top: DesignTokens.titleGap,
                        leading: DesignTokens.margin,
                        bottom: DesignTokens.titleGap,
                        trailing: DesignTokens.margin))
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
        // 合并计算：首/末行内容与顶栏/刻度行
        // 真实距 16，行 inset 已垫 8，此处扣回
        // 8 不双叠（旧版 8+5=13/12+5=17 全错档）
        .contentMargins(.top,
                        chromeTopInset - DesignTokens.titleGap,
                        for: .scrollContent)
        .contentMargins(.bottom,
                        chromeBottomInset - DesignTokens.titleGap,
                        for: .scrollContent)
        .animation(UI2Motion.resolve(
            reduceMotion: reduceMotion,
            .snappy(duration: 0.3)),
            value: filteredRevision)
    }

    private func listRow(_ track: CoreTrack) -> some View {
        let isCurrent = engine.isCurrent(track)
        return VStack(alignment: .leading, spacing: 8) {
        Button {
            playOrToggle(track)
        } label: {
            HStack(spacing: 0) {
                CoverArtView(track: track, onPalette: { palette in
                    receivePalette(palette, for: track.id)
                }, menuEnabled: false)
                .equatable()
                .id("cover-\(track.id)-\(coverRevision)")
                .frame(width: isLandscape ? 44 : 54,
                       height: isLandscape ? 44 : 54)
                .clipShape(RoundedRectangle(cornerRadius: DesignTokens.smallCardRadius,
                                            style: .continuous))
                // 封面↔文字不同组 16，只在此垫一份
                .padding(.trailing, DesignTokens.gap)
                VStack(alignment: .leading,
                       spacing: DesignTokens.titleGap) {
                    Text(displayTitle(track))
                        .scaledFont(size: 15,
                                    weight: isCurrent
                                        ? .bold : .semibold,
                                    relativeTo: .body)
                        .foregroundStyle(DesignTokens.ink)
                        .lineLimit(1)
                    Text(track.subtitle(displayTitle: displayTitle(track)))
                        .truncationMode(.middle)
                        .scaledFont(size: 11,
                                    relativeTo: .caption2)
                        .foregroundStyle(DesignTokens.inkSecondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                // 尾部图标同组 8；文字↔图标组 16
                // 只在此垫一份（外层 spacing 0）
                HStack(spacing: DesignTokens.titleGap) {
                if library.isFavorite(track) {
                    Image(systemName: "star.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(DesignTokens.accent)
                        .accessibilityHidden(true)
                }
                if isCurrent {
                    if engine.isPreparingPlayback {
                        PreparingPlaybackIndicator(
                            color: DesignTokens.accent)
                            .frame(width: 18, height: 18)
                    } else if engine.loadFailed {
                        Image(systemName:
                              "exclamationmark.triangle.fill")
                            .font(.system(size: 13,
                                          weight: .semibold))
                            .foregroundStyle(
                                DesignTokens.accent)
                            .accessibilityHidden(true)
                    } else {
                        Image(systemName: engine.isPlaying
                              ? "waveform" : "play.fill")
                            .symbolEffect(
                                .variableColor.iterative,
                                isActive: engine.isPlaying && !reduceMotion
                                        && UI2Motion.elegantEnabled)
                            .contentTransition(
                                .symbolEffect(.replace))
                            .scaledFont(size: 13, weight: .semibold, relativeTo: .subheadline)
                            .foregroundStyle(
                                DesignTokens.accent)
                            .accessibilityHidden(true)
                    }
                }
                }
                .padding(.leading, DesignTokens.gap)
            }
            // 尾部给 overlay 三点菜单预留 44，
            // 收藏星/播放状态图标不再被菜单压住
            .padding(.trailing, 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleButtonStyle())
        .accessibilityLabel(displayTitle(track))
        .accessibilityValue(
            [library.isFavorite(track) ? "已收藏" : nil,
             isCurrent
                ? (engine.isPreparingPlayback
                   ? "准备中"
                   : engine.loadFailed
                       ? "播放失败，点按重试"
                       : engine.isPlaying
                           ? "正在播放" : "当前曲目")
                : nil]
                .compactMap { $0 }
                .joined(separator: "，"))
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
        // 左滑删除/右滑收藏由外层 List 行官方
        // swipeActions 承载，此处不重复挂（双挂
        // 会叠手势、动作重复出现）
        .contextMenu { trackMenuItems(track) }
        // 可见 ··· 入口：删除/收藏/重命名不只靠
        // 滑动+长按（新用户找不到）
        .overlay(alignment: .trailing) {
            Menu {
                trackMenuItems(track)
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(DesignTokens.inkSecondary)
                    .frame(width: 36, height: 36)
                    .contentShape(Circle())
                    .expandedTouchTarget(
                        horizontal: 6, vertical: 6)
            }
            .accessibilityLabel("曲目菜单")
        }
        Button {
            withAnimation(UI2Motion.resolve(
                reduceMotion: reduceMotion,
                .snappy(duration: 0.3))) {
                expandedTrackID =
                    expandedTrackID == track.id
                    ? nil : track.id
            }
        } label: {
            HStack(spacing: 4) {
                Text("管理这首歌")
                    .scaledFont(size: 12, weight: .semibold, relativeTo: .footnote)
                Image(systemName: expandedTrackID == track.id
                      ? "chevron.up" : "chevron.down")
                    .font(.system(size: 11, weight: .bold))
            }
            .foregroundStyle(DesignTokens.inkSecondary)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        if expandedTrackID == track.id {
            trackManagePanel(track)
        }
        }
    }

    /// 每首歌折叠管理：改曲名/指令名、文件拆分
    /// 预估与滑杆、导出/删除，不全堆在行上。
    private func trackManagePanel(
        _ track: CoreTrack
    ) -> some View {
        let cap = workshopSession.bucketLineCap
        let split = WCMcFolder.splitEstimate(
            noteCount: track.noteCount,
            durationTicks: Int(track.duration * 20),
            bucketLineCap: cap)
        let recommendation = WCMcFolder.recommendedSplit(
            noteCount: track.noteCount,
            durationTicks: Int(track.duration * 20))
        let draft = commandDrafts[track.id]
            ?? TrackCommandStore.get(track.id)
            ?? WCMcFolder.functionName(
                outputName: displayTitle(track))
        let error = WCMcFolder
            .customCommandNameError(draft)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button("改曲名") {
                    trackActions.requestRename(
                        track, title: displayTitle(track))
                }
                Button(library.isFavorite(track)
                       ? "取消收藏" : "收藏") {
                    library.toggleFavorite(track)
                }
                Button("删除", role: .destructive) {
                    trackActions.requestDelete(track)
                }
                Spacer()
            }
            .scaledFont(size: 13, weight: .semibold, relativeTo: .subheadline)
            TextField("自定义指令名", text: Binding(
                get: { draft },
                set: { value in
                    commandDrafts[track.id] = value
                    if WCMcFolder.customCommandNameError(
                        value) == nil {
                        TrackCommandStore.set(
                            value, for: track.id)
                    }
                }))
            .textFieldStyle(.roundedBorder)
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            Text(error ?? "播放 /function \(draft)")
                .scaledFont(size: 12, relativeTo: .footnote)
                .foregroundStyle(error == nil
                    ? DesignTokens.inkSecondary
                    : DesignTokens.accent)
            Text("预计拆分约 \(split.fileCount) 个文件"
                 + "（\(split.bucketCount) 桶 · 单文件最多 "
                 + "\(split.maxBucketLines.formatted()) 行）")
                .scaledFont(size: 12, relativeTo: .footnote)
                .foregroundStyle(DesignTokens.inkSecondary)
            HStack(spacing: 8) {
                Text("每桶 \(cap) 行"
                    + (workshopSession
                        .bucketLineCapManual
                        ? "" : " 自动"))
                    .scaledFont(size: 12, weight: .semibold, relativeTo: .footnote)
                    .frame(minWidth: 92, alignment: .leading)
                Slider(
                    value: Binding(
                        get: { Double(cap) },
                        set: {
                            workshopSession
                                .setBucketLineCapManual(
                                    max(10,
                                        Int($0 / 10) * 10))
                        }),
                    in: 10...9000, step: 10)
                .accessibilityLabel("每桶行数")
                Button("自动建议") {
                    workshopSession
                        .useRecommendedBucketLineCap(
                            recommendation.cap)
                }
                .scaledFont(size: 12, weight: .bold, relativeTo: .footnote)
                .textButtonHitTarget()
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(
                        WCMcFolder.bucketLineCapOptions,
                        id: \.self
                    ) { option in
                        let optionSplit = WCMcFolder
                            .splitEstimate(
                                noteCount: track.noteCount,
                                durationTicks:
                                    Int(track.duration * 20),
                                bucketLineCap: option)
                        Button {
                            workshopSession
                                .setBucketLineCapManual(
                                    option)
                        } label: {
                            Text(WCMcFolder
                                .bucketLineCapLabel(
                                    option,
                                    recommendedCap:
                                        recommendation.cap,
                                    fileCount:
                                        optionSplit.fileCount,
                                    evalPerTick:
                                        optionSplit
                                            .maxBucketLines
                                        + optionSplit
                                            .bucketCount))
                                .scaledFont(
                                    size: 12,
                                    weight: .semibold,
                                    relativeTo: .footnote)
                                .lineLimit(1)
                                .foregroundStyle(
                                    cap == option
                                        ? DesignTokens
                                            .primaryInk
                                        : DesignTokens.ink)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(
                                    cap == option
                                        ? DesignTokens
                                            .primaryFill
                                        : DesignTokens.card,
                                    in: Capsule())
                                .contentShape(Capsule())
                                .expandedTouchTarget(
                                    vertical: 6)
                        }
                        .buttonStyle(
                            PressScaleButtonStyle())
                    }
                }
                .frame(height: 44)
            }
            Text(split.warning ?? recommendation.reason)
                .scaledFont(size: 12, relativeTo: .footnote)
                .foregroundStyle(DesignTokens.inkSecondary)
        }
        .padding(12)
        .background(DesignTokens.card,
                    in: RoundedRectangle(
                        cornerRadius: DesignTokens.smallCardRadius,
                        style: .continuous))
        .onChange(of: recommendation.cap,
                  initial: true) { _, cap in
            workshopSession
                .applyRecommendedBucketLineCap(cap)
        }
    }
}

// MARK: - 紧凑胶囊筛选（替刻度拨盘）

extension UI2ExploreView {
    /// 底部筛选：竖屏两行胶囊（分类 / 导出状态），
    /// 横屏一行。旧刻度行+双层拨盘占 130pt 且
    /// 两侧大片空白，回收给列表（kotiya 截图）。
    private var compactFilterBar: some View {
        Group {
            if isLandscape {
                HStack(spacing: 8) {
                    collectionLabel
                    filterChips
                    exportChips
                    toolsButton
                }
            } else {
                VStack(spacing: 8) {
                    HStack(spacing: 8) {
                        collectionLabel
                        filterChips
                    }
                    HStack(spacing: 8) {
                        exportChips
                        toolsButton
                    }
                }
            }
        }
        .padding(8)
        .background(DesignTokens.warmCard,
                    in: RoundedRectangle(
                        cornerRadius: DesignTokens.cardRadius,
                        style: .continuous))
        .overlay(RoundedRectangle(
            cornerRadius: DesignTokens.cardRadius,
            style: .continuous)
            .stroke(DesignTokens.glassStroke,
                    lineWidth: DesignTokens.glassStrokeWidth))
        .animation(UI2Motion.resolve(
            reduceMotion: reduceMotion,
            UI2Motion.sliderCurve), value: filter)
        .animation(UI2Motion.resolve(
            reduceMotion: reduceMotion,
            UI2Motion.sliderCurve), value: exportFilter)
        .sensoryFeedback(.selection, trigger: filter)
        .sensoryFeedback(.selection, trigger: exportFilter)
    }

    private var collectionLabel: some View {
        HStack(spacing: DesignTokens.iconGap) {
            Image(systemName: "square.stack.3d.up")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(DesignTokens.accent)
            Text(collectionMode.tickLabel)
                .scaledFont(size: 13, weight: .bold, relativeTo: .subheadline)
                .foregroundStyle(DesignTokens.ink)
                .lineLimit(1)
                .fixedSize()
        }
        .padding(.horizontal, 8)
    }

    private var filterChips: some View {
        HStack(spacing: 4) {
            ForEach(UI2ExploreFilter.allCases,
                    id: \.self) { item in
                filterChip(item.label,
                           selected: filter == item) {
                    selectFilter(item)
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var exportChips: some View {
        HStack(spacing: 4) {
            ForEach(UI2ExploreExportFilter.allCases,
                    id: \.self) { item in
                filterChip(item.label,
                           selected: exportFilter == item) {
                    withAnimation(UI2Motion.resolve(
                        reduceMotion: reduceMotion,
                        .snappy(duration: 0.28))) {
                        exportFilter = item
                    }
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func filterChip(_ title: String,
                            selected: Bool,
                            action: @escaping () -> Void)
        -> some View {
        Button(action: action) {
            Text(title)
                .scaledFont(size: 13, weight: selected ? .bold : .medium, relativeTo: .subheadline)
                .foregroundStyle(selected
                    ? DesignTokens.primaryInk
                    : DesignTokens.inkSecondary)
                .lineLimit(1)
                .frame(maxWidth: .infinity)
                .frame(height: 32)
                .background(selected
                    ? DesignTokens.primaryFill
                    : Color.clear, in: Capsule())
                .contentShape(Capsule())
                .expandedTouchTarget(vertical: 6)
        }
        .buttonStyle(PressScaleButtonStyle())
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var toolsButton: some View {
        Button { showFeatures = true } label: {
            Image(systemName: "music.note.list")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(DesignTokens.ink)
                .frame(width: 36, height: 32)
                .contentShape(Rectangle())
                .expandedTouchTarget(horizontal: 4,
                                     vertical: 6)
        }
        .buttonStyle(PressScaleButtonStyle())
        .accessibilityLabel("歌单与工具")
    }

    private func selectFilter(_ item: UI2ExploreFilter) {
        guard item != filter else { return }
        withAnimation(UI2Motion.resolve(
                      reduceMotion: reduceMotion,
                      .snappy(duration: 0.28))) {
            filter = item
        }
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

// MARK: - 2ONE 素材映射：专辑双列 / 歌单

extension UI2ExploreView {
    /// 双列卡尺寸：按可用宽算列数与卡宽并显式定宽，
    /// 防封面 scaledToFill 把 LazyVGrid 单元格撑爆
    /// 贴边重叠（真机截图实证）。手机 2 列、宽屏按
    /// 可用宽增列填满，卡宽封顶 240 不再过大。
    private func gridLayout(width: CGFloat)
        -> (columns: [GridItem], cardWidth: CGFloat) {
        let spacing: CGFloat = DesignTokens.gap
        // 两侧页边距 margin 24×2=48，与实际
        // padding 同源引用（旧硬编码 40 在
        // margin 改 24 后卡宽算大贴边，禁复发）
        let available = max(
            width - DesignTokens.margin * 2, 200)
        // 列数按可用宽反推，不再封顶 4 列：旧口径
        // iPad 最大化窗可用约 1114 只排 4×210，两侧
        // 空约 226；iPad 竖屏 786 排 3×210 空约 124。
        // 目标卡宽横屏 180/其余 210，卡宽封顶
        // 180/240 填满行宽；手机竖屏仍 2 列同宽，
        // iPhone 横屏仍 4×180，数值零变化。
        let target: CGFloat = isLandscape ? 180 : 210
        let count = min(6, max(2, Int(
            (available + spacing) / (target + spacing))))
        let cardWidth = min(isLandscape ? 180 : 240,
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
        if library.tracks.isEmpty {
            // 专辑空态明示：旧版落筛选空文案
            // （「这个状态下没有曲目/换个导出状态」），
            // 切到专辑像没反应/看不懂。
            emptyCard(icon: "square.stack",
                      title: library.isLoading
                          ? "正在加载曲库" : "专辑是空的",
                      message: library.isLoading
                          ? "正在扫描已导入的曲目"
                          : "导入 MIDI 后，专辑会出现在这里",
                      actionTitle: library.isLoading
                          || onImport == nil
                          ? nil : "导入 MIDI",
                      loading: library.isLoading,
                      action: { onImport?() })
        } else if filtered.isEmpty {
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
                    .padding(.horizontal, DesignTokens.margin)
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
    /// 通道·时长行；点按播放（整卡按压缩放反馈）。
    private func albumCard(_ track: CoreTrack,
                           width: CGFloat) -> some View {
        let isCurrent = engine.isCurrent(track)
        let melt = palettes[track.id]?.cardBottomMeltColor
            ?? CoverPalette.fallback.cardBottomMeltColor
        return Button { playOrToggle(track) } label: {
        ZStack(alignment: .bottom) {
            CoverTargetImageView(
                target: .album(key: track.id),
                onPalette: { palette in
                    receivePalette(palette, for: track.id)
                }) {
                CoverArtView(track: track, onPalette: { palette in
                    receivePalette(palette, for: track.id)
                }, menuEnabled: false)
                .equatable()
            }
            .id("cover-\(track.id)-\(coverRevision)")
            cardBottomShade(melt: melt, track: track,
                            start: 0.46)
            VStack(spacing: DesignTokens.titleGap) {
                if isCurrent {
                    if engine.isPreparingPlayback {
                        PreparingPlaybackIndicator(
                            color: .white)
                            .frame(width: 20, height: 20)
                    } else if engine.loadFailed {
                        Image(systemName:
                              "exclamationmark.triangle.fill")
                            .font(.system(size: 15,
                                          weight: .bold))
                            .foregroundStyle(.white)
                    } else {
                        Image(systemName: engine.isPlaying
                              ? "waveform" : "play.fill")
                            .symbolEffect(
                                .variableColor.iterative,
                                isActive: engine.isPlaying && !reduceMotion
                                        && UI2Motion.elegantEnabled)
                            .contentTransition(
                                .symbolEffect(.replace))
                            .scaledFont(size: 15, weight: .bold, relativeTo: .body)
                            .foregroundStyle(.white)
                    }
                }
                Text(displayTitle(track))
                    .scaledFont(size: 20, weight: .bold, relativeTo: .title3)
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .minimumScaleFactor(0.7)
                Text(track.unnamedDetailSubtitle(
                        displayTitle: displayTitle(track))
                     ?? "\(track.channelCount) 通道 · \(formatTime(track.duration))")
                    .scaledFont(size: 11, weight: .semibold, relativeTo: .caption)
                    .foregroundStyle(.white.opacity(0.88))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity)
            }
            .padding(.horizontal, DesignTokens.gap)
            .padding(.bottom, DesignTokens.gap)
            .frame(maxWidth: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .frame(width: width, height: width / (isLandscape ? 0.95 : 0.76))
        .clipShape(RoundedRectangle(
            cornerRadius: DesignTokens.largeCardRadius, style: .continuous))
        .overlay(RoundedRectangle(
            cornerRadius: DesignTokens.largeCardRadius, style: .continuous)
            .stroke(DesignTokens.glassStroke,
                    lineWidth: DesignTokens.glassStrokeWidth)
            .allowsHitTesting(false))
        .shadow(color: DesignTokens.shadow, radius: 10, y: 5)
        .contentShape(RoundedRectangle(
            cornerRadius: DesignTokens.largeCardRadius, style: .continuous))
        }
        .buttonStyle(PressScaleButtonStyle())
        .ui2CardScrollTransition()
        .contextMenu {
            trackMenuItems(track, coverAsAlbum: true)
        }
        .accessibilityLabel(
            "\(displayTitle(track))，\(formatTime(track.duration))")
    }

    // MARK: 歌单（双列卡 + 大卡融底详情）

    private var playlistArea: some View {
        // 共享元素转场：封面/标题靠 matchedGeometry
        // 一进到底，整页只做透明交叉——旧
        // gradientBlurSlide 的整页偏移+模糊会叠在
        // 飞行元素上双重位移/糊掉封面，故撤下；
        // 非共享部分（返回钮/曲目行）随交叉淡入。
        // 动画仍经 UI2Motion.resolve 闸门（下方
        // .animation 与点按 withAnimation 同曲线），
        // 关优雅动画/减弱动态时瞬时切换、无飞行。
        Group {
            if let smart = selectedSmart {
                smartDetail(smart)
                    .transition(.opacity)
            } else if let id = selectedPlaylistID,
               let playlist = playlistStore.playlists
                   .first(where: { $0.id == id }) {
                playlistDetail(playlist)
                    .transition(.opacity)
            } else {
                playlistGrid
                    .transition(.opacity)
            }
        }
        .animation(UI2Motion.resolve(
            reduceMotion: reduceMotion,
            UI2Motion.pageCurve),
            value: selectedPlaylistID)
    }

    /// 智能列表选中键：与真实歌单共用
    /// selectedPlaylistID 状态机（前缀区分，
    /// 歌单 id 为 UUID 不会撞），共享元素
    /// matched id 同样以此键命名，智能卡与
    /// 详情 hero 一进到底、返回缩回原卡。
    /// 旧版智能卡点按直接播放、无详情落点，
    /// 歌单页前五张全是智能卡，用户点哪张
    /// 都进不了详情（真机实证），现统一进详情，
    /// 播放收进详情播放键与长按菜单。
    private func smartSelectionID(
        _ smart: UI2SmartList) -> String {
        "smart:\(smart.rawValue)"
    }

    private var selectedSmart: UI2SmartList? {
        guard let id = selectedPlaylistID,
              id.hasPrefix("smart:") else { return nil }
        return UI2SmartList(
            rawValue: String(id.dropFirst(6)))
    }

    private var playlistGrid: some View {
        GeometryReader { geo in
            let layout = gridLayout(width: geo.size.width)
            ScrollView {
                VStack(spacing: 16) {
                    if playlistStore.playlists.isEmpty {
                        // 无自建歌单明示：旧版只剩智能卡+
                        // 新建卡，切到歌单易误认没切/没歌单。
                        Text("还没有自己的歌单，点下方"
                             + "「新建歌单」创建；"
                             + "下面是智能列表。")
                            .scaledFont(size: 13, relativeTo: .subheadline)
                            .foregroundStyle(
                                DesignTokens.inkSecondary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity)
                    }
                    LazyVGrid(columns: layout.columns,
                              spacing: 16) {
                        ForEach(Array(UI2SmartList.allCases
                            .enumerated()), id: \.element.id) {
                            index, smart in
                            smartCard(smart, seed: index,
                                      width: layout.cardWidth)
                        }
                        ForEach(Array(playlistStore.playlists
                            .enumerated()), id: \.element.id) {
                            index, playlist in
                            playlistCard(
                                playlist, seed: index + 5,
                                width: layout.cardWidth)
                        }
                        newPlaylistCard(width: layout.cardWidth)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.horizontal, DesignTokens.margin)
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

    /// 共享元素标记：歌单卡与详情 hero 的封面/标题
    /// 同 id（playlist-cover/title-<歌单 id>）同
    /// playlistNS，切换时 frame 连续插值飞行、
    /// 返回缩回原卡。无歌单 id（智能列表点按直接
    /// 播放、无详情）不标记，原样返回。
    @ViewBuilder
    private func playlistShared<V: View>(
        _ view: V, kind: String, playlistID: String?
    ) -> some View {
        if let playlistID {
            view.matchedGeometryEffect(
                id: "playlist-\(kind)-\(playlistID)",
                in: playlistNS)
        } else {
            view
        }
    }

    private func collectionCard(
        title: String, subtitle: String,
        track: CoreTrack?, width: CGFloat,
        matchedPlaylistID: String? = nil,
        coverTarget: CoverTarget? = nil,
        action: @escaping () -> Void
    ) -> some View {
        let melt = track.flatMap { palettes[$0.id] }?
            .cardBottomMeltColor
            ?? CoverPalette.fallback.cardBottomMeltColor
        return Button(action: action) {
        // 裁剪下放到封面/占位/融底各自身上，不再
        // 整卡 clipShape：祖先裁剪会把共享转场
        // 飞行中的封面/标题裁在原卡框内，飞不出去；
        // 各层自裁圆角与旧整卡裁剪视觉等价。
        ZStack(alignment: .bottom) {
            if let track {
                playlistShared(
                    Group {
                        if let coverTarget {
                            CoverTargetImageView(
                                target: coverTarget,
                                onPalette: { palette in
                                    receivePalette(
                                        palette,
                                        for: track.id)
                                }) {
                                CoverArtView(
                                    track: track,
                                    onPalette: { palette in
                                        receivePalette(
                                            palette,
                                            for: track.id)
                                    }, menuEnabled: false)
                                .equatable()
                            }
                        } else {
                            CoverArtView(
                                track: track,
                                onPalette: { palette in
                                    receivePalette(
                                        palette,
                                        for: track.id)
                                }, menuEnabled: false)
                            .equatable()
                        }
                    }
                    .id("cover-\(track.id)-\(coverRevision)")
                    .clipShape(RoundedRectangle(
                        cornerRadius: DesignTokens.largeCardRadius,
                        style: .continuous))
                    // 阴影挂封面层随共享飞行走，
                    // 不挂整卡祖先（飞行时影子
                    // 会被祖先 alpha 拖变形）
                    .shadow(color: DesignTokens.shadow,
                            radius: 10, y: 5),
                    kind: "cover",
                    playlistID: matchedPlaylistID)
            } else {
                ZStack {
                    LinearGradient(
                        colors: [DesignTokens.cardStrong,
                                 DesignTokens.canvas],
                        startPoint: .top, endPoint: .bottom)
                    Image(systemName: "music.note.list")
                        .font(.system(size: 40,
                                      weight: .light))
                        .foregroundStyle(
                            DesignTokens.inkSecondary)
                        .frame(maxWidth: .infinity,
                               maxHeight: .infinity)
                }
                .clipShape(RoundedRectangle(
                    cornerRadius: DesignTokens.largeCardRadius, style: .continuous))
                .shadow(color: DesignTokens.shadow,
                        radius: 10, y: 5)
            }
            // 无封面占位是浅奶油底：不叠黑罩、字走 ink，
            // 否则白字压奶油 1.6:1（黑配黑同类）
            if track != nil {
                cardBottomShade(melt: melt, track: track,
                                start: 0.46)
                    .clipShape(RoundedRectangle(
                        cornerRadius: DesignTokens.largeCardRadius, style: .continuous))
            }
            VStack(spacing: DesignTokens.titleGap) {
                playlistShared(
                    Text(title)
                        .scaledFont(size: 20, weight: .bold, relativeTo: .title3)
                        .foregroundStyle(track != nil
                                         ? Color.white
                                         : DesignTokens.ink)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .minimumScaleFactor(0.7),
                    kind: "title",
                    playlistID: matchedPlaylistID)
                Text(subtitle)
                    .scaledFont(size: 11, weight: .semibold, relativeTo: .caption)
                    .foregroundStyle(track != nil
                                     ? Color.white.opacity(0.92)
                                     : DesignTokens.inkSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity)
            }
            .padding(.horizontal, DesignTokens.gap)
            .padding(.bottom, DesignTokens.gap)
            .frame(maxWidth: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .frame(width: width, height: width / (isLandscape ? 0.95 : 0.76))
        .overlay(RoundedRectangle(
            cornerRadius: DesignTokens.largeCardRadius, style: .continuous)
            .stroke(DesignTokens.glassStroke,
                    lineWidth: DesignTokens.glassStrokeWidth)
            .allowsHitTesting(false))
        .contentShape(RoundedRectangle(
            cornerRadius: DesignTokens.largeCardRadius, style: .continuous))
        }
        .buttonStyle(PressScaleButtonStyle())
        .ui2CardScrollTransition()
        .accessibilityLabel("\(title)，\(subtitle)")
        .accessibilityHint("点按打开详情")
    }

    private func smartCard(_ smart: UI2SmartList,
                           seed: Int,
                           width: CGFloat) -> some View {
        let tracks = smart.tracks(from: library)
        return collectionCard(
            title: smart.label,
            subtitle: "\(tracks.count) 首歌",
            track: representative(tracks, seed: seed),
            width: width,
            matchedPlaylistID: smartSelectionID(smart)) {
            withAnimation(UI2Motion.resolve(
                          reduceMotion: reduceMotion,
                          UI2Motion.pageCurve)) {
                lastPlaylistID = smartSelectionID(smart)
                selectedPlaylistID = smartSelectionID(smart)
            }
        }
        .zIndex(lastPlaylistID == smartSelectionID(smart)
                ? 2 : 1)
        .contextMenu {
            Button {
                if let first = tracks.first {
                    playOrToggle(first, queue: tracks)
                }
            } label: {
                Label(tracks.first.map {
                          collectionPlayLabel(
                              first: $0,
                              fallback: "播放智能列表")
                      } ?? "播放智能列表",
                      systemImage: "play")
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
            track: representative(resolved.0, seed: seed),
            width: width,
            matchedPlaylistID: playlist.id,
            coverTarget: .playlist(id: playlist.id)) {
            withAnimation(UI2Motion.resolve(
                          reduceMotion: reduceMotion,
                          UI2Motion.pageCurve)) {
                lastPlaylistID = playlist.id
                selectedPlaylistID = playlist.id
            }
        }
        .zIndex(lastPlaylistID == playlist.id ? 2 : 1)
        .contextMenu {
            UI2PlaylistMenuItems(playlist: playlist) { deleted in
                if selectedPlaylistID == deleted.id {
                    selectedPlaylistID = nil
                }
            }
            Divider()
            Button {
                coverTarget = .playlist(
                    id: playlist.id, title: playlist.name)
            } label: {
                Label("更换封面",
                      systemImage: "photo.on.rectangle")
            }
        }
    }

    private func newPlaylistCard(width: CGFloat) -> some View {
        Button { showFeatures = true } label: {
            VStack(spacing: DesignTokens.titleGap) {
                Image(systemName: "plus")
                    .font(.system(size: 30, weight: .semibold))
                Text("新建歌单")
                    .scaledFont(size: 20, weight: .bold, relativeTo: .title3)
            }
            .foregroundStyle(DesignTokens.ink)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .liquidGlassSurface(
                in: RoundedRectangle(
                    cornerRadius: DesignTokens.largeCardRadius,
                    style: .continuous), interactive: true)
            .contentShape(RoundedRectangle(
                cornerRadius: DesignTokens.largeCardRadius,
                style: .continuous))
        }
        .buttonStyle(PressScaleButtonStyle())
        .ui2CardScrollTransition()
        .frame(width: width, height: width / (isLandscape ? 0.95 : 0.76))
        .accessibilityLabel("新建歌单")
    }

    /// 歌单详情（2ONE 素材一）：大封面下融编号曲目列表，
    /// 随机玻璃圆 + 白播放圆压在融底边界。
    private func playlistDetail(
        _ playlist: UI2Playlist) -> some View {
        let resolved = playlistStore.resolve(
            playlist, tracks: library.tracks)
        let seed = (playlistStore.playlists
            .firstIndex { $0.id == playlist.id } ?? 0) + 5
        return collectionDetail(
            playlist: playlist,
            name: playlist.name,
            subtitle: resolved.1 > 0
                ? "\(resolved.0.count) 首 · \(resolved.1) 首已缺失"
                : "\(resolved.0.count) 首歌",
            tracks: resolved.0, seed: seed,
            matchedID: playlist.id,
            meltPlaylistID: playlist.id,
            emptyTitle: resolved.1 > 0
                ? "歌单里的曲目已不在曲库" : "歌单是空的",
            emptyMessage: resolved.1 > 0
                ? "\(resolved.1) 首已缺失，去歌单工具里重新添加"
                : "去歌单工具里添加曲目",
            emptyActionTitle: "打开歌单工具") {
            showFeatures = true
        }
    }

    /// 智能列表详情：与真实歌单同一详情页
    /// （hero 共享飞行 + 编号曲目 + 播放/随机），
    /// seed 与网格智能卡同口径（allCases 序），
    /// hero 封面与卡同图。空列表明说原因，
    /// 不再点按无反应/直接播放冒充详情。
    private func smartDetail(
        _ smart: UI2SmartList) -> some View {
        let tracks = smart.tracks(from: library)
        let seed = UI2SmartList.allCases
            .firstIndex(of: smart) ?? 0
        return collectionDetail(
            name: smart.label,
            subtitle: "\(tracks.count) 首歌",
            tracks: tracks, seed: seed,
            matchedID: smartSelectionID(smart),
            meltPlaylistID: nil,
            emptyTitle: "这里还没有歌",
            emptyMessage: smartEmptyMessage(smart),
            emptyActionTitle: nil) {}
    }

    private func smartEmptyMessage(
        _ smart: UI2SmartList) -> String {
        switch smart {
        case .recent: return "播放一首曲目后会出现在这里"
        case .favorites: return "收藏曲目后会出现在这里"
        case .neverPlayed: return "曲库里的曲都播过了"
        case .longest, .mostNotes:
            return "导入 MIDI 后会出现在这里"
        }
    }

    private func collectionDetail(
        playlist: UI2Playlist? = nil,
        name: String, subtitle: String,
        tracks: [CoreTrack], seed: Int,
        matchedID: String, meltPlaylistID: String?,
        emptyTitle: String, emptyMessage: String,
        emptyActionTitle: String?,
        emptyAction: @escaping () -> Void) -> some View {
        return ScrollView {
            // 歌单详情懒加载：hero 下编号曲目长列表
            // 滚动到哪建哪，不全量建行。
            LazyVStack(spacing: DesignTokens.gap) {
                HStack(spacing: DesignTokens.titleGap) {
                    Button {
                        withAnimation(UI2Motion.resolve(
                                      reduceMotion: reduceMotion,
                                      UI2Motion.pageCurve)) {
                            selectedPlaylistID = nil
                        }
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 16,
                                          weight: .bold))
                            .foregroundStyle(DesignTokens.ink)
                            .frame(width: chromeButtonSize,
                                   height: chromeButtonSize)
                            .liquidGlassSurface(
                                in: Circle(), interactive: true)
                            .contentShape(Circle())
                    }
                    .buttonStyle(PressScaleButtonStyle())
                    .accessibilityLabel("返回歌单")
                    VStack(alignment: .leading,
                           spacing: DesignTokens.titleGap) {
                        Text(name)
                            .scaledFont(size: 20, weight: .bold, relativeTo: .title3)
                            .foregroundStyle(DesignTokens.ink)
                            .lineLimit(1)
                        Text(subtitle)
                            .scaledFont(size: 12, weight: .medium, relativeTo: .footnote)
                            .foregroundStyle(
                                DesignTokens.inkSecondary)
                    }
                    Spacer(minLength: 0)
                }
                .ui2StaggerAppear(0,
                    key: "playlist-detail-\(name)")
                if let first = tracks.first {
                    // hero 封面取与卡同一张代表封面
                    // （同 seed 轮换口径）：共享飞行
                    // 全程同图，不中途换封面；播放/
                    // 列表锚点仍是首曲。不挂
                    // ui2StaggerAppear：其模糊/下沉
                    // 入场会叠在飞行元素上打架。
                    detailHero(
                        name: name, matchedID: matchedID,
                        meltPlaylistID: meltPlaylistID,
                        tracks: tracks, first: first,
                        heroTrack: representative(
                            tracks, seed: seed) ?? first,
                        playlist: playlist)
                } else {
                    // 详情 VStack 已带 margin/上下 inset，
                    // 空卡 inset=false 防双边距
                    emptyCard(icon: "music.note.list",
                              title: emptyTitle,
                              message: emptyMessage,
                              actionTitle: emptyActionTitle,
                              inset: false,
                              action: emptyAction)
                }
            }
            .padding(.horizontal, DesignTokens.margin)
            .padding(.top, gridTopInset)
            .padding(.bottom, gridBottomInset)
        }
        .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
        .scrollIndicators(.hidden)
    }

    private func detailHero(name: String,
                            matchedID: String,
                            meltPlaylistID: String?,
                            tracks: [CoreTrack],
                            first: CoreTrack,
                            heroTrack: CoreTrack,
                            playlist: UI2Playlist? = nil)
        -> some View {
        let melt = palettes[heroTrack.id]?
            .cardBottomMeltColor
            ?? CoverPalette.fallback.cardBottomMeltColor
        // 裁剪/阴影下放到封面/融底/列表各层，
        // 不整 hero clipShape/shadow：祖先裁剪
        // 会裁掉共享飞行中的封面/标题，祖先阴影
        // 会被飞行 alpha 拖变形（同歌单卡口径）。
        let topClip = UnevenRoundedRectangle(
            topLeadingRadius: DesignTokens.largeCardRadius,
            bottomLeadingRadius: 0,
            bottomTrailingRadius: 0,
            topTrailingRadius: DesignTokens.largeCardRadius,
            style: .continuous)
        return ZStack(alignment: .bottomLeading) {
            VStack(spacing: 0) {
                ZStack(alignment: .bottomLeading) {
                    playlistShared(
                        Group {
                            if let playlist {
                                CoverTargetImageView(
                                    target: .playlist(
                                        id: playlist.id),
                                    onPalette: { palette in
                                        receivePalette(
                                            palette,
                                            for: heroTrack.id)
                                    }) {
                                    CoverArtView(
                                        track: heroTrack,
                                        onPalette: { palette in
                                            receivePalette(
                                                palette,
                                                for: heroTrack.id)
                                        },
                                        menuEnabled: false)
                                    .equatable()
                                }
                            } else {
                                CoverArtView(
                                    track: heroTrack,
                                    onPalette: { palette in
                                        receivePalette(
                                            palette,
                                            for: heroTrack.id)
                                    }, menuEnabled: false)
                                .equatable()
                            }
                        }
                        .id("cover-\(heroTrack.id)-\(coverRevision)")
                        .frame(height: isLandscape
                               ? 190 : 300)
                        .clipShape(topClip)
                        .shadow(color: DesignTokens.shadow,
                                radius: 12, y: 6),
                        kind: "cover",
                        playlistID: matchedID)
                    cardBottomShade(melt: melt,
                                    track: heroTrack)
                        .clipShape(topClip)
                    HStack(alignment: .bottom,
                           spacing: DesignTokens.titleGap) {
                        VStack(alignment: .leading,
                               spacing: DesignTokens.titleGap) {
                            Text("\(tracks.count) 首歌")
                                .scaledFont(size: 13, weight: .medium, relativeTo: .subheadline)
                                .foregroundStyle(
                                    .white.opacity(0.92))
                            playlistShared(
                                Text(name)
                                    .font(DesignTokens.titleFont(
                                        isLandscape ? 26 : 32))
                                    .foregroundStyle(.white)
                                    .lineLimit(2)
                                    .minimumScaleFactor(0.6),
                                kind: "title",
                                playlistID: matchedID)
                        }
                        .frame(maxWidth: .infinity,
                               alignment: .leading)
                        // 文字组↔按钮组真实距 =
                        // 此 8 + spacing 8 = 16；
                        // 随机↔播放 = 8 同组
                        .padding(.trailing,
                                 DesignTokens.titleGap)
                        shuffleButton(queue: tracks,
                                          size: isLandscape ? 44 : 56)
                        Button {
                            playOrToggle(first, queue: tracks)
                        } label: {
                            Group {
                                if engine.currentTrack?.id
                                    == first.id,
                                   engine.isPreparingPlayback {
                                    PreparingPlaybackIndicator(
                                        color: .black)
                                } else {
                                    Image(systemName:
                                          engine.currentTrack?.id
                                              == first.id
                                              && engine.isPlaying
                                          ? "pause.fill"
                                          : engine.currentTrack?.id
                                                  == first.id
                                                  && engine
                                                      .loadFailed
                                              ? "arrow.clockwise"
                                              : "play.fill")
                                        .font(.system(
                                            size: isLandscape
                                                ? 19 : 24,
                                            weight: .bold))
                                }
                            }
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
                        .accessibilityLabel(
                            collectionPlayLabel(
                                first: first,
                                fallback: "播放歌单"))
                    }
                    .padding(.horizontal, DesignTokens.gap)
                    .padding(.bottom, DesignTokens.gap)
                }
                meltTrackList(anchor: first, queue: tracks,
                              melt: melt, limit: tracks.count,
                              playlistID: meltPlaylistID)
                    .clipShape(UnevenRoundedRectangle(
                        topLeadingRadius: 0,
                        bottomLeadingRadius:
                            DesignTokens.largeCardRadius,
                        bottomTrailingRadius:
                            DesignTokens.largeCardRadius,
                        topTrailingRadius: 0,
                        style: .continuous))
                    .shadow(color: DesignTokens.shadow,
                            radius: 12, y: 6)
            }
        }
        .overlay(RoundedRectangle(
            cornerRadius: DesignTokens.largeCardRadius,
            style: .continuous)
            .stroke(DesignTokens.glassStroke,
                    lineWidth: DesignTokens.glassStrokeWidth)
            .allowsHitTesting(false))
        // 详情 hero 长按 = 集合菜单，与网格卡同一份：
        // 旧版详情里长按封面/标题无菜单（重命名/删除/
        // 分享整单只能退回网格长按）。融底行有内层
        // 本曲菜单，行区域不被本菜单盖住。
        .contextMenu {
            if let playlist {
                UI2PlaylistMenuItems(playlist: playlist) {
                    deleted in
                    if selectedPlaylistID == deleted.id {
                        selectedPlaylistID = nil
                    }
                }
                Divider()
                Button {
                    coverTarget = .playlist(
                        id: playlist.id, title: playlist.name)
                } label: {
                    Label("更换封面",
                          systemImage: "photo.on.rectangle")
                }
            } else {
                Button {
                    if let first = tracks.first {
                        playOrToggle(first, queue: tracks)
                    }
                } label: {
                    Label(tracks.first.map {
                              collectionPlayLabel(
                                  first: $0,
                                  fallback: "播放智能列表")
                          } ?? "播放智能列表",
                          systemImage: "play")
                }
                .disabled(tracks.isEmpty)
                if !tracks.isEmpty {
                    ShareLink(items: tracks.map(\.url)) {
                        Label("分享整单文件",
                              systemImage:
                                "square.and.arrow.up")
                    }
                }
            }
        }
    }

    // MARK: 融底曲目列表 / 随机钮 / 已导出对勾

    private func isExportedTrack(_ track: CoreTrack) -> Bool {
        Self.matchesExportRecord(
            displayTitle: displayTitle(track),
            rawTitle: track.title,
            exportedLower: exportedNames.map {
                $0.lowercased()
            })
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
        return LazyVStack(spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.element.id) {
                offset, track in
                meltRow(track, number: start + offset + 1,
                        queue: queue, playlistID: playlistID)
                    .ui2StaggerAppear(min(offset, 6),
                        key: "melt-\(playlistID ?? anchor.id)-\(track.id)")
                if offset < rows.count - 1 {
                    Rectangle().fill(DesignTokens.ink.opacity(0.12))
                        .frame(height: 0.5)
                        .padding(.leading, 52)
                }
            }
        }
        // 顶部与封面融底同相位渐入，无直角接缝；
        // 背景渐变不拦触摸（行间空隙穿透到封面按钮，
        // 行内按钮/菜单照常）
        .background {
            // 浅色融向浅暖卡深字，深色保持融底白字
            let base = exploreScheme == .light
                ? DesignTokens.warmCard
                : DesignTokens.themed(melt)
            LinearGradient(
                stops: [
                    .init(color: base.opacity(0.45), location: 0),
                    .init(color: base.opacity(0.96), location: 0.18),
                    .init(color: base.opacity(0.96), location: 1),
                ],
                startPoint: .top, endPoint: .bottom)
            .allowsHitTesting(false)
        }
        .background {
            (exploreScheme == .light
                ? Color.clear : Color.black.opacity(0.55))
                .allowsHitTesting(false)
        }
    }

    private func meltRow(_ track: CoreTrack, number: Int,
                         queue: [CoreTrack],
                         playlistID: String? = nil) -> some View {
        let isCurrent = engine.isCurrent(track)
        return HStack(spacing: DesignTokens.titleGap) {
            Text("\(number)")
                .scaledFont(size: 14, weight: .medium, relativeTo: .body)
                .foregroundStyle(DesignTokens.inkSecondary)
                .frame(minWidth: 28, alignment: .center)
            Button {
                playOrToggle(track, queue: queue)
            } label: {
                VStack(alignment: .leading,
                       spacing: DesignTokens.titleGap) {
                    Text(displayTitle(track))
                        .scaledFont(size: 15,
                                    weight: isCurrent
                                        ? .bold : .semibold,
                                    relativeTo: .body)
                        .foregroundStyle(DesignTokens.ink)
                        .lineLimit(1)
                    if let detail = track
                        .unnamedDetailSubtitle(
                            displayTitle: displayTitle(track)) {
                        Text(detail)
                            .scaledFont(size: 11,
                                        relativeTo: .caption2)
                            .foregroundStyle(DesignTokens.inkSecondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                .frame(maxWidth: .infinity,
                       alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressScaleButtonStyle())
            if isCurrent {
                if engine.isPreparingPlayback {
                    PreparingPlaybackIndicator(color: DesignTokens.ink)
                        .frame(width: 18, height: 18)
                } else if engine.loadFailed {
                    Image(systemName:
                          "exclamationmark.triangle.fill")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(DesignTokens.ink)
                        .accessibilityLabel("播放失败")
                } else if engine.isPlaying {
                    Image(systemName: "waveform")
                        .symbolEffect(.variableColor.iterative,
                                      isActive: !reduceMotion
                                          && UI2Motion.elegantEnabled)
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(DesignTokens.ink)
                        .accessibilityLabel("正在播放")
                }
            }
            if isExportedTrack(track) {
                Image(systemName: "checkmark")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(DesignTokens.inkSecondary)
                    .accessibilityLabel("已导出")
            }
            Menu {
                trackMenuItems(track, queue: queue,
                               playlistID: playlistID)
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(DesignTokens.inkSecondary)
                    .frame(width: 40, height: 40)
                    .contentShape(Rectangle())
                    // 视觉 40，命中扩到 48（行高 ≥56）
                    .expandedTouchTarget(horizontal: 4,
                                         vertical: 4)
            }
            .accessibilityLabel("曲目菜单")
        }
        .padding(.horizontal, DesignTokens.gap)
        // 未命名曲目多一行小字，行高随内容长（最少 48）
        .frame(minHeight: 48)
        .padding(.vertical, 4)
        // 本行长按 = 本曲菜单（与 ··· 同一份）：旧版
        // 不挂，英雄卡里长按下一首弹的是锚点曲菜单
        // （整卡 contextMenu 盖住行、菜单对错曲），
        // 歌单详情里则完全没有长按。内层菜单在行
        // 区域优先于整卡菜单，其余区域仍是整卡菜单。
        .contextMenu {
            trackMenuItems(track, queue: queue,
                           playlistID: playlistID)
        }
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
                if currentInQueue {
                    // 当前曲在本队内：接管目标队列
                    // （不打断播放），后续随机抽曲按
                    // 本队走；旧版只切模式不换队列，
                    // 下一首仍从旧表面队列抽。
                    engine.adoptQueue(queue)
                } else if let pick = queue.randomElement() {
                    engine.playFromLibrary(
                        pick, queue: queue,
                        resumePosition:
                            library.resumePosition(for: pick))
                }
            }
        } label: {
            Image(systemName: "shuffle")
                // 动画总闸关时 value 恒定不弹跳
                .symbolEffect(
                    .bounce,
                    value: (reduceMotion
                            || !UI2Motion.elegantEnabled)
                        ? false : on)
                .font(.system(size: size * 0.36, weight: .bold))
                .foregroundStyle(on ? DesignTokens.accent
                                     : Color.white)
                .frame(width: size, height: size)
                .background(.black.opacity(0.55), in: Circle())
                .liquidGlassSurface(in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(PressScaleButtonStyle())
        .animation(UI2Motion.resolve(
            reduceMotion: reduceMotion,
            UI2Motion.popCurve), value: on)
        .accessibilityLabel(on ? "关闭随机播放" : "随机播放")
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}
