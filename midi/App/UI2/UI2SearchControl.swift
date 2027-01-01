import SwiftUI

/// 条件 contextMenu：禁用时完全不挂长按识别器
/// （空菜单仍装识别器抢点按/滚动，同封面菜单口径）。
private struct SearchRowMenuModifier<MenuContent: View>:
    ViewModifier {
    let enabled: Bool
    @ViewBuilder let menu: () -> MenuContent
    func body(content: Content) -> some View {
        if enabled {
            content.contextMenu { menu() }
        } else {
            content
        }
    }
}

// MARK: - 搜索 / 音色库

/// UI2 搜索页：双段玻璃胶囊切换曲目 / 音色库。
/// 搜索为玻璃搜索框 + 干净列表，点播即 load autoplay；
/// 音色段复用现成 SoundFontView 只换挂载。
struct UI2SearchSoundView: View {
    @Environment(\.ui2PhoneForm) private var phoneForm
    @Environment(\.ui2InTabletWindow)
    private var inTabletWindow
    @Environment(\.accessibilityReduceMotion)
    private var searchReduceMotion
    @Environment(\.verticalSizeClass)
    private var verticalSizeClass

    /// iPhone 横屏紧凑：列表双列；顶栏恒两行
    /// （分段行 + 搜索行），横竖同构只缩放行高。
    private var isLandscape: Bool {
        UI2Landscape.isCompact(verticalSizeClass)
    }
    /// 列表底只留 16 呼吸：Dock 走根
    /// safeAreaInset、批量栏走本页底部
    /// safeAreaInset，末行自动避让两栏，
    /// 不再手算栏高叠进 contentMargins。
    private var listBottomMargin: CGFloat {
        // 平板窗内无 Dock 只留 16；手机 Dock
        // 由根 safeAreaInset 避让，同留 16
        inTabletWindow ? 16 : 16
    }
    @EnvironmentObject private var engine: CorePlayer
    @EnvironmentObject private var library: CoreLibrary

    @StateObject private var trackActions =
        UI2TrackActionController()
    @State private var segment = Segment.search
    /// 顶栏实测内宽：窄分屏段宽反算防溢出
    @State private var topBarWidth: CGFloat = 0
    @State private var query = ""
    /// 标题行缓存：position 发布重算 body 时只做
    /// query 过滤，不重算全库标题/编号。
    @State private var titledCache:
        [(track: CoreTrack, title: String)] = []
    @State private var titledComputed = false
    /// 防抖后生效的搜索词：打字不逐键过滤全库，
    /// 停 250ms 才算；清除按钮立即生效。
    @State private var debouncedNeedle = ""
    /// 过滤+排序后的行快照，只在输入落定/库变化时重算
    @State private var filteredRows:
        [(track: CoreTrack, title: String)] = []
    @AppStorage("searchSortKey") private var sortKeyRaw =
        SortKey.added.rawValue
    @AppStorage("searchSortAscending")
    private var sortAscending = false
    @AppStorage("searchFilter") private var filterRaw =
        FilterKind.all.rawValue
    @State private var selecting = false
    @State private var selectedIDs: Set<String> = []
    /// 搜索框焦点：键盘升起时批量栏让位（见 overlay），
    /// 键盘不盖批量栏、批量栏也不盖搜索结果。
    @FocusState private var searchFocused: Bool
    /// 结果列表滚动锚点（顶行曲目 id）：竖屏 List
    /// 与横屏网格是两个容器，旋转换容器时靠它
    /// 恢复滚到同一行，不回顶部（见 resultList）。
    @State private var scrolledTrackID: String?
    @State private var batchDeleteConfirm = false
    @State private var batchShareURLs: [URL]?
    /// 更换封面入口（搜索行/最近长按菜单）
    @State private var coverTarget: UI2CoverEntryTarget?
    @State private var coverRevision = 0
    @ObservedObject private var playlistStore =
        UI2PlaylistStore.shared

    private enum Segment: Hashable { case search, soundFonts }

    private enum SortKey: String, CaseIterable {
        case added, title, duration, notes
        var label: String {
            switch self {
            case .added: return "添加日期"
            case .title: return "标题"
            case .duration: return "时长"
            case .notes: return "音符数"
            }
        }
    }

    private enum FilterKind: String, CaseIterable {
        case all, favorite, unnamed
        var label: String {
            switch self {
            case .all: return "全部"
            case .favorite: return "收藏"
            case .unnamed: return "未命名"
            }
        }
    }

    private var sortKey: SortKey {
        SortKey(rawValue: sortKeyRaw) ?? .added
    }
    private var filterKind: FilterKind {
        FilterKind(rawValue: filterRaw) ?? .all
    }

    var body: some View {
        // 原生栏结构：双段胶囊+搜索框走 safeAreaBar，
        // 列表/音色内容滑到玻璃栏下渐变模糊透出，
        // 不再 VStack 固定头 + 滚动框直角硬切。
        Group {
            if segment == .search {
                resultList
                    .transition(.gradientBlurPop)
            } else {
                SoundFontView()
                    .frame(maxWidth: .infinity,
                           maxHeight: .infinity)
                    // 内嵌滚动区同享原生软边缘；Dock
                    // 避让走根 safeAreaInset，外层只留
                    // 16 呼吸（横屏内层自带，归零）。
                    .scrollEdgeEffectStyle(
                        .soft, for: [.top, .bottom])
                    .contentMargins(
                        .bottom,
                        isLandscape ? 0 : 16,
                        for: .scrollContent)
                    .transition(.gradientBlurPop)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // 顶雾夹在内容与 safeAreaBar 顶栏之间：
        // 双行栏底边约195（59+8+56+8+56+8），
        // 248x0.79 平台盖满、栏下羽化；音色段
        // 单行栏同工坊档 196x0.67。
        .overlay(alignment: .top) {
            if phoneForm {
                GradientBlurScrim(
                    edge: .top,
                    height: isLandscape ? 160
                        : (segment == .search
                            ? 248 : 196),
                    strength: 1,
                    plateau: isLandscape ? 0.62
                        : (segment == .search
                            ? 0.79 : 0.67))
                    .ignoresSafeArea(
                        .container, edges: .top)
                    .allowsHitTesting(false)
            }
        }
        .safeAreaBar(edge: .top, spacing: 0) {
            // 顶栏最多两行、无大卡套胶囊：
            // 第一行分段 + 多选/排序圆钮，第二行
            // 搜索框 + 筛选菜单 pill。旧版三行
            // （分段/搜索/筛选胶囊）塞进暖卡，
            // 两颗分段胶囊上下双份、卡内距再吃
            // 一圈，列表被压掉近 80pt。控件各自
            // 悬浮玻璃，内容从栏下色雾透出。
            VStack(spacing: DesignTokens.titleGap) {
                HStack(spacing: DesignTokens.titleGap) {
                    FloatingTopSegmented(
                        options: [
                            (Segment.search, "曲目"),
                            (Segment.soundFonts, "音色库")],
                        selection: $segment,
                        // 窄宽反算：内宽减双圆钮
                        // 112+组距 16+胶囊内距 12
                        // 均分两段，正常宽仍 92
                        segmentWidth: topBarWidth > 0
                            ? min(92, max(52,
                                (topBarWidth - 140) / 2))
                            : 92,
                        fontSize: 15,
                        landscape: isLandscape)
                    Spacer(minLength: 0)
                        .allowsHitTesting(false)
                    // 多选/排序只属搜索段：音色段
                    // 直接不渲染，不留透明占位圆钮
                    // 冒充双份元素，分段靠左不跳位
                    if segment == .search {
                        multiSelectCircle
                        sortCircle
                    }
                }
                .frame(height: DesignTokens.scaled(
                    DesignTokens.barHeight,
                    landscape: isLandscape))
                .background(GeometryReader { geo in
                    Color.clear
                        .onAppear {
                            topBarWidth = geo.size.width
                        }
                        .onChange(of: geo.size.width) {
                            _, w in topBarWidth = w
                        }
                })
                if segment == .search {
                    HStack(spacing: DesignTokens.titleGap) {
                        searchField
                        filterMenu
                    }
                    .transition(.gradientBlurPop)
                }
            }
            .padding(.top, DesignTokens.topBarInset)
            .padding(.bottom, DesignTokens.titleGap)
            .padding(.horizontal, DesignTokens.margin)
            .frame(maxWidth: .infinity)
            .animation(UI2Motion.resolve(
                reduceMotion: searchReduceMotion,
                .easeInOut(duration: 0.3)),
                value: isLandscape)
        }
        .animation(UI2Motion.resolve(
            reduceMotion: searchReduceMotion,
            .easeInOut(duration: 0.32)), value: segment)
        .foregroundStyle(DesignTokens.ink)
        .ui2TrackActions(trackActions)
        // D7：键盘上方「完成」条（Theme.keyboardDoneBar
        // 此前零调用），收键盘不靠猜下滑手势。
        .keyboardDoneBar()
        // 批量栏走底部 safeAreaInset：列表/空态
        // 安全区自动抬到栏顶之上，末行恒可滚出
        // 可点，不再 overlay 手算 Dock 避让双叠。
        // D7：键盘升起时批量栏让位隐藏，收键盘
        // 后原样回来，选中不丢。
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if selecting, segment == .search,
               !searchFocused {
                batchBar
                    .padding(.horizontal, DesignTokens.margin)
                    .padding(.top, DesignTokens.titleGap)
                    .padding(.bottom, DesignTokens.gap)
                    .transition(.gradientBlurPop)
            }
        }
        .task(id: query) {
            // 搜索防抖：连续打字只在停顿后过滤一次
            let raw = query
            if raw.isEmpty {
                debouncedNeedle = ""
                recomputeRows()
                return
            }
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            debouncedNeedle = Self.folded(raw.trimmingCharacters(
                in: .whitespacesAndNewlines))
            recomputeRows()
        }
        .confirmationDialog(
            "删除选中的 \(selectedIDs.count) 首？",
            isPresented: $batchDeleteConfirm,
            titleVisibility: .visible) {
            Button("移入回收站", role: .destructive) {
                batchDelete()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将移入回收站，可在设置里恢复。")
        }
        .ui2CoverPicker(target: $coverTarget) {
            coverRevision += 1
        }
        .sheet(item: Binding(
            get: { batchShareURLs.map {
                BatchShareFiles(urls: $0) } },
            set: { if $0 == nil { batchShareURLs = nil } })
        ) { files in
            ShareSheet(items: files.urls)
        }
        .onAppear {
            recomputeTitled()
            PlaybackSettingsPersistence.shared.attach(engine)
        }
        // 整表比较：同 id 元数据变化（时长/音符数）也刷新，
        // 只比 id 会留旧行数据
        .onChange(of: library.tracks) { _, _ in
            recomputeTitled()
        }
        .onChange(of: library.aliases) { _, _ in
            recomputeTitled()
        }
        .onChange(of: library.favorites) { _, _ in
            recomputeRows()
        }
        .onChange(of: sortKeyRaw) { _, _ in recomputeRows() }
        .onChange(of: sortAscending) { _, _ in
            recomputeRows()
        }
        .onChange(of: filterRaw) { _, _ in recomputeRows() }
    }

    private struct BatchShareFiles: Identifiable {
        let urls: [URL]
        var id: String { urls.map(\.path).joined() }
    }

    // MARK: 玻璃搜索框

    private var searchField: some View {
        GlassSearchField(query: $query,
                         placeholder: "搜索曲目",
                         landscape: isLandscape,
                         onFocusChange: {
                             searchFocused = $0
                         })
    }

    /// 多选开关圆钮（仅搜索段渲染）。
    private var multiSelectCircle: some View {
        Button {
            // 进/出多选：勾选圈与批量栏同曲线
            // 展开收起，不再整列硬切位移。
            withAnimation(UI2Motion.resolve(
                reduceMotion: searchReduceMotion,
                UI2Motion.popCurve)) {
                selecting.toggle()
                if !selecting { selectedIDs = [] }
            }
        } label: {
            FloatingTopCircleLabel(
                systemImage: selecting
                    ? "xmark" : "checkmark.circle",
                landscape: isLandscape,
                filled: selecting)
        }
        .buttonStyle(PressScaleButtonStyle())
        .accessibilityLabel(selecting ? "完成多选" : "多选")
    }

    /// 排序菜单圆钮（仅搜索段渲染）。
    private var sortCircle: some View {
        Menu {
            Picker("排序", selection: Binding(
                get: { sortKey },
                set: { sortKeyRaw = $0.rawValue })) {
                ForEach(SortKey.allCases, id: \.self) {
                    Text($0.label).tag($0)
                }
            }
            Divider()
            Button {
                withAnimation(UI2Motion.resolve(
                    reduceMotion: searchReduceMotion,
                    UI2Motion.pageCurve)) {
                    sortAscending.toggle()
                }
            } label: {
                Label(sortAscending ? "升序" : "降序",
                      systemImage: sortAscending
                          ? "arrow.up" : "arrow.down")
            }
        } label: {
            FloatingTopCircleLabel(
                systemImage: "arrow.up.arrow.down",
                landscape: isLandscape)
        }
        .accessibilityLabel(
            "排序，当前\(sortKey.label)"
            + (sortAscending ? "升序" : "降序"))
    }

    /// 筛选菜单 pill：与搜索框同行（顶栏第二行），
    /// 当前筛选名恒显，点开选全部/收藏/未命名。
    /// 旧版独立一行分段胶囊与第一行分段双份同形，
    /// 三行顶栏压列表；收进搜索行后恒两行。
    private var filterMenu: some View {
        Menu {
            Picker("筛选", selection: Binding(
                get: { filterKind },
                set: { filterRaw = $0.rawValue })) {
                ForEach(FilterKind.allCases, id: \.self) {
                    Text($0.label).tag($0)
                }
            }
        } label: {
            HStack(spacing: DesignTokens.iconGap) {
                Image(systemName:
                    "line.3.horizontal.decrease")
                    .font(.system(size: 13,
                                  weight: .semibold))
                Text(filterKind.label)
                    .scaledFont(size: 14, weight: .semibold,
                                relativeTo: .subheadline)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 10,
                                  weight: .bold))
                    .foregroundStyle(
                        DesignTokens.inkSecondary)
            }
            .foregroundStyle(DesignTokens.ink)
            .padding(.horizontal, 14)
            .frame(minHeight: DesignTokens.scaled(
                DesignTokens.barHeight,
                landscape: isLandscape))
            .contentShape(Capsule())
            .liquidGlassSurface(in: Capsule(),
                                interactive: true)
        }
        .buttonStyle(PressScaleButtonStyle())
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityLabel(
            "筛选，当前\(filterKind.label)")
    }

    // MARK: 干净列表（46pt 封面 + displayTitle）

    /// 别名/编号快照只算一次，逐行走快照重载，
    /// 避免 displayTitle(in:) 逐行重读别名表。
    private func computeTitled()
        -> [(track: CoreTrack, title: String)] {
        let unnamed = CoreTitleFormatter.unnamedNumbers(
            tracks: library.tracks)
        return library.tracks.map { track in
            (track: track,
             title: CoreTitleFormatter.title(
                for: track, aliases: library.aliases,
                unnamed: unnamed))
        }
    }

    private func recomputeTitled() {
        titledCache = computeTitled()
        titledComputed = true
        // 只清已不在曲库的选中（删除后计数不虚报），
        // 筛选/搜索造成的不可见不算取消选中
        selectedIDs.formIntersection(
            Set(library.tracks.map(\.id)))
        recomputeRows()
    }

    /// 搜索归一：大小写/重音/全半角不敏感
    /// （旧版只 lowercased，Café 搜 cafe、全角
    /// 字母搜半角都找不到）。
    private static func folded(_ text: String) -> String {
        text.folding(options: [.caseInsensitive,
                               .diacriticInsensitive,
                               .widthInsensitive],
                     locale: .current)
    }

    /// 防抖词 + 筛选 + 排序一次算完存快照，
    /// body 渲染不再逐帧过滤全库。
    private func recomputeRows() {
        var rows = titledComputed
            ? titledCache : computeTitled()
        switch filterKind {
        case .all: break
        case .favorite:
            rows = rows.filter {
                library.isFavorite($0.track) }
        case .unnamed:
            // 按真未命名判定（哈希名且无有效别名），
            // 不按显示名猜：用户把别名/原名就叫
            // 「未命名曲目 1」不该被误筛进来。
            rows = rows.filter { row in
                let alias = library.aliases[row.track.id]?
                    .trimmingCharacters(
                        in: .whitespacesAndNewlines)
                let hasAlias = !(alias ?? "").isEmpty
                    && !CoreTitleFormatter.isHashName(alias ?? "")
                return !hasAlias
                    && CoreTitleFormatter.isHashName(
                        row.track.title)
            }
        }
        if !debouncedNeedle.isEmpty {
            rows = rows.filter {
                Self.folded($0.title)
                    .contains(debouncedNeedle)
                    || Self.folded($0.track.title)
                        .contains(debouncedNeedle)
                    // 未命名小字露的是原始文件名，
                    // 按文件名片段也搜得到
                    || Self.folded($0.track.id)
                        .contains(debouncedNeedle)
            }
        }
        let ascending = sortAscending
        rows.sort { a, b in
            // 主键比较须是严格弱序：旧版降序用
            // !less，主键相等时双向都返回 true，
            // 等值行顺序任意甚至被 sort 判违规。
            // 相等时恒按标题→id 定序（不随方向翻）。
            let order: ComparisonResult
            switch sortKey {
            case .added:
                let x = a.track.addedAt ?? .distantPast
                let y = b.track.addedAt ?? .distantPast
                order = x == y ? .orderedSame
                    : (x < y ? .orderedAscending
                       : .orderedDescending)
            case .title:
                order = a.title.localizedStandardCompare(
                    b.title)
            case .duration:
                order = a.track.duration == b.track.duration
                    ? .orderedSame
                    : (a.track.duration < b.track.duration
                       ? .orderedAscending
                       : .orderedDescending)
            case .notes:
                order = a.track.noteCount == b.track.noteCount
                    ? .orderedSame
                    : (a.track.noteCount < b.track.noteCount
                       ? .orderedAscending
                       : .orderedDescending)
            }
            if order != .orderedSame {
                return ascending
                    ? order == .orderedAscending
                    : order == .orderedDescending
            }
            let byTitle = a.title
                .localizedStandardCompare(b.title)
            if byTitle != .orderedSame {
                return byTitle == .orderedAscending
            }
            return a.track.id < b.track.id
        }
        filteredRows = rows
        // 选中不随筛选/搜索清除（与 selectedTracks
        // 全库口径一致，改词后批量对象不悄悄变少）；
        // 已删曲目的选中在 recomputeTitled 按全库清。
    }

    // MARK: 排序 / 筛选 / 多选栏

    private var batchBar: some View {
        HStack(spacing: 8) {
            Text("已选 \(selectedIDs.count)")
                .scaledFont(size: 13, weight: .bold, relativeTo: .subheadline)
                .foregroundStyle(DesignTokens.ink)
                .fixedSize()
            Button("全选") {
                selectedIDs = Set(filteredRows.map(\.track.id))
            }
            .textButtonHitTarget()
            .disabled(filteredRows.isEmpty)
            Button("收藏") { batchFavorite() }
                .textButtonHitTarget()
                .disabled(selectedIDs.isEmpty)
            Menu {
                ForEach(playlistStore.playlists) { playlist in
                    Button(playlist.name) {
                        batchAddToPlaylist(playlist)
                    }
                }
                if !playlistStore.playlists.isEmpty {
                    Divider()
                }
                Button("新建歌单并加入") {
                    if let created = playlistStore
                        .create(name: "") {
                        batchAddToPlaylist(created)
                    } else {
                        trackActions.notice =
                            playlistStore.saveBlocked
                            ? UI2PlaylistStore.blockedMessage
                            : "歌单已达上限，未创建。"
                    }
                }
            } label: {
                Text("歌单")
                    .textButtonHitTarget()
            }
            .disabled(selectedIDs.isEmpty)
            Button("分享") {
                batchShareURLs = selectedTracks.map(\.url)
            }
            .textButtonHitTarget()
            .disabled(selectedIDs.isEmpty)
            Spacer(minLength: 0)
            Button(role: .destructive) {
                batchDeleteConfirm = true
            } label: {
                Image(systemName: "trash")
                    .textButtonHitTarget()
            }
            .disabled(selectedIDs.isEmpty)
            .accessibilityLabel("删除选中")
        }
        .scaledFont(size: 13, weight: .semibold, relativeTo: .subheadline)
        .foregroundStyle(DesignTokens.ink)
        .padding(.horizontal, DesignTokens.margin)
        .frame(height: isLandscape ? 46 : 52)
        .liquidGlassSurface(in: Capsule(), interactive: true)
    }

    /// 已选曲目按全库口径：改筛选/搜索词后
    /// 已选里不在当前结果的仍算已选，批量栏
    /// 计数与收藏/歌单/分享/删除实际对象一致。
    /// 旧版只取 filteredRows 子集，计数说 N 首、
    /// 实际只处理看得见的那部分。
    private var selectedTracks: [CoreTrack] {
        library.tracks.filter { selectedIDs.contains($0.id) }
    }

    private func batchFavorite() {
        let tracks = selectedTracks
        let allFavorite = tracks.allSatisfy {
            library.isFavorite($0) }
        var changed = 0
        var attempted = 0
        for track in tracks
        where library.isFavorite(track) == allFavorite {
            attempted += 1
            library.toggleFavorite(track)
            // 收藏达上限时 toggle 不生效并写
            // errorMessage，按实际变化计数，
            // 不报假成功。
            if library.isFavorite(track) != allFavorite {
                changed += 1
            }
        }
        if changed < attempted,
           let message = library.errorMessage {
            library.errorMessage = nil
            trackActions.notice = message
            return
        }
        trackActions.notice = allFavorite
            ? "已取消收藏 \(changed) 首。"
            : "已收藏 \(changed) 首。"
    }

    private func batchAddToPlaylist(_ playlist: UI2Playlist) {
        let tracks = selectedTracks
        var added = 0
        for track in tracks
        where playlistStore.addTrack(
            playlistID: playlist.id, trackID: track.id) {
            added += 1
        }
        if added > 0 {
            trackActions.notice =
                "已加入歌单「\(playlist.name)」\(added) 首。"
        } else if playlistStore.saveBlocked {
            trackActions.notice =
                UI2PlaylistStore.blockedMessage
        } else if tracks.allSatisfy({
            playlist.trackIDs.contains($0.id) }) {
            trackActions.notice =
                "选中的都已在歌单「\(playlist.name)」里。"
        } else {
            trackActions.notice = "歌单已达上限 "
                + "\(UI2PlaylistStore.maxTracks) 首，未加入。"
        }
    }

    private func batchDelete() {
        let tracks = selectedTracks
        var removed = 0
        var failed: [String] = []
        for track in tracks {
            library.delete(track: track)
            if library.track(id: track.id) == nil {
                engine.removeFromQueue(trackID: track.id)
                removed += 1
            } else {
                failed.append(track.id)
            }
        }
        // 失败的保留选中可重试，不清队列冒充已删，
        // 计数按实际移入回收站的说。
        selectedIDs = Set(failed)
        selecting = !failed.isEmpty
        if failed.isEmpty {
            trackActions.notice =
                "已移入回收站 \(removed) 首，可恢复。"
        } else {
            let message = library.errorMessage
            library.errorMessage = nil
            trackActions.notice =
                "已移入回收站 \(removed) 首，"
                + "\(failed.count) 首删除失败已保留选中。"
                + (message.map { "（\($0)）" } ?? "")
        }
    }

    @ViewBuilder
    private var resultList: some View {
        let rows = filteredRows
        if rows.isEmpty {
            emptyState
        } else if isLandscape {
            // 横屏双列：宽裕高紧，一屏多看一倍行；
            // 左滑动作让位，长按菜单保留全功能
            ScrollView {
                LazyVGrid(
                    columns: [GridItem(.flexible(), spacing: 8),
                              GridItem(.flexible(), spacing: 8)],
                    spacing: 2) {
                    ForEach(rows, id: \.track.id) { row in
                        resultRow(row.track, title: row.title)
                            .id(row.track.id)
                    }
                }
                .scrollTargetLayout()
                .padding(.horizontal, DesignTokens.margin)
            }
            // 与竖屏 List 共用滚动锚点：旋转换
            // 容器后恢复到同一行，不回顶部
            .scrollPosition(id: $scrolledTrackID,
                            anchor: .top)
            .contentMargins(.bottom, listBottomMargin,
                            for: .scrollContent)
            .scrollEdgeEffectStyle(.soft,
                                   for: [.top, .bottom])
            .scrollIndicators(.hidden)
            // D7：滑动列表交互式收键盘，配合完成条
            .scrollDismissesKeyboard(.interactively)
            .animation(UI2Motion.resolve(
                reduceMotion: searchReduceMotion,
                .snappy(duration: 0.3)),
                value: rows.map(\.track.id))
        } else {
            // 原生 List 承载官方 swipeActions 左滑删除/
            // 右滑收藏，不自绘手势与滚动打架
            List {
                // 手机模块头：有关键词才显「搜索结果」
                // （分段/计数已在顶栏，不重复）
                if phoneForm, !query.isEmpty {
                    PhoneModuleHeader(title: "搜索结果")
                        .listRowInsets(EdgeInsets(
                            top: DesignTokens.titleGap,
                            leading: DesignTokens.margin,
                            bottom: 0,
                            trailing: DesignTokens.margin))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
                ForEach(rows, id: \.track.id) { row in
                    resultRow(row.track, title: row.title)
                        .id(row.track.id)
                        .listRowInsets(EdgeInsets(
                            top: 2, leading: DesignTokens.margin,
                            bottom: 2,
                            trailing: DesignTokens.margin))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                        // 多选模式不挂侧滑：旧版多选中
                        // 左滑仍能单删/右滑收藏，与批量
                        // 操作打架且易误触；空 actions
                        // 不装侧滑手势
                        .swipeActions(
                            edge: .trailing,
                            allowsFullSwipe: false) {
                            if !selecting {
                            Button(role: .destructive) {
                                trackActions.requestDelete(
                                    row.track)
                            } label: {
                                Label("删除",
                                      systemImage: "trash")
                            }
                            }
                        }
                        .swipeActions(
                            edge: .leading,
                            allowsFullSwipe: true) {
                            if !selecting {
                            Button {
                                library.toggleFavorite(row.track)
                            } label: {
                                Label(
                                    library.isFavorite(row.track)
                                        ? "取消收藏" : "收藏",
                                    systemImage:
                                        library.isFavorite(
                                            row.track)
                                            ? "star.slash"
                                            : "star")
                            }
                            .tint(DesignTokens.accent)
                            }
                        }
                }
            }
            .listStyle(.plain)
            // 与横屏网格共用滚动锚点（见上）
            .scrollPosition(id: $scrolledTrackID,
                            anchor: .top)
            .scrollContentBackground(.hidden)
            .contentMargins(.bottom, listBottomMargin,
                            for: .scrollContent)
            .scrollEdgeEffectStyle(.soft,
                                   for: [.top, .bottom])
            .scrollIndicators(.hidden)
            // D7：滑动列表交互式收键盘，配合完成条
            .scrollDismissesKeyboard(.interactively)
            .animation(UI2Motion.resolve(
                reduceMotion: searchReduceMotion,
                .snappy(duration: 0.3)),
                value: rows.map(\.track.id))
        }
    }

    private func resultRow(_ track: CoreTrack, title: String)
        -> some View {
        let isCurrent = engine.isCurrent(track)
        let isSelected = selectedIDs.contains(track.id)
        return Button {
            if selecting {
                if isSelected {
                    selectedIDs.remove(track.id)
                } else {
                    selectedIDs.insert(track.id)
                }
            } else if isCurrent {
                // 全入口统一 toggle（准备中再点不
                // 取消意图）+ 接管当前筛选队列
                engine.adoptQueue(filteredRows.map(\.track))
                engine.togglePlay()
            } else {
                engine.playFromLibrary(track,
                                       queue: filteredRows
                                           .map(\.track),
                                       library: library)
            }
        } label: {
            HStack(spacing: 12) {
                CoverArtView(track: track, menuEnabled: false)
                    .equatable()
                    .id("cover-\(track.id)-\(coverRevision)")
                    .frame(width: isLandscape ? 40 : 46,
                           height: isLandscape ? 40 : 46)
                    .clipShape(RoundedRectangle(
                        cornerRadius: DesignTokens.smallCardRadius, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .scaledFont(
                            size: isLandscape ? 15 : 16,
                            weight: .semibold,
                            relativeTo: .body)
                        .foregroundStyle(DesignTokens.ink)
                        .lineLimit(1)
                    Text(track.subtitle(displayTitle: title))
                        .truncationMode(.middle)
                        .scaledFont(size: 12, weight: .medium, design: .monospaced, relativeTo: .footnote)
                        .foregroundStyle(DesignTokens.inkTertiary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                if selecting {
                    Image(systemName: isSelected
                          ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 22))
                        .foregroundStyle(isSelected
                            ? DesignTokens.accent
                            : DesignTokens.inkTertiary)
                        .frame(width: 36, height: 36)
                } else if isCurrent
                            && engine.isPreparingPlayback {
                    // 解析/SF2 加载中同步转圈（同曲库
                    // 列表），旧版只显 play.fill 误导
                    // 再点、也看不出已在准备
                    PreparingPlaybackIndicator(
                        color: DesignTokens.accent)
                        .frame(width: 36, height: 36)
                } else {
                Image(systemName: isCurrent && engine.isPlaying
                      ? "pause.fill"
                      : isCurrent && engine.loadFailed
                          ? "arrow.clockwise" : "play.fill")
                    .contentTransition(.symbolEffect(.replace))
                    .animation(UI2Motion.resolve(
                        reduceMotion: searchReduceMotion,
                        .snappy(duration: 0.25)),
                        value: isCurrent && engine.isPlaying)
                    .scaledFont(size: 14, weight: .bold, relativeTo: .body)
                    .foregroundStyle(isCurrent
                                     ? DesignTokens.accent
                                     : DesignTokens.inkTertiary)
                    .frame(width: 36, height: 36)
                }
            }
            .padding(.vertical, isLandscape ? 5 : 7)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleButtonStyle())
        // 多选模式不挂长按菜单（长按只应勾选，
        // 旧版长按弹播放/删除菜单与多选打架）；
        // 菜单播放队列与点按一致用当前筛选队列，
        // 旧版用全库、播的下一首与所见列表不符
        .modifier(SearchRowMenuModifier(enabled: !selecting) {
            UI2TrackMenuItems(
                track: track,
                queue: filteredRows.map(\.track),
                title: title)
            Divider()
            Button {
                // 指纹含整文件 SHA256：后台算完再开
                // 选择器（同曲库入口），旧版菜单点按
                // 主线程同步算、大 MIDI 直接卡界面
                Task {
                    let fingerprint =
                        await MidiCoverArtEngine
                            .coverFingerprint(for: track)
                    coverTarget = .track(
                        id: fingerprint, title: title)
                }
            } label: {
                Label("更换封面",
                      systemImage: "photo.on.rectangle")
            }
        })
        .accessibilityLabel(selecting
            ? (isSelected ? "取消选择 \(title)"
                          : "选择 \(title)")
            : "播放 \(title)")
        .accessibilityAddTraits(
            selecting && isSelected ? .isSelected : [])
    }

    /// 空态分因明示 + 可恢复动作：加载中不误报空库；
    /// 纯筛选无结果不报「没有找到『』」，给看全部；
    /// 搜索+筛选叠加时两个恢复入口都给。
    private var emptyState: some View {
        let trimmedQuery = query.trimmingCharacters(
            in: .whitespacesAndNewlines)
        let searching = !trimmedQuery.isEmpty
        let filtering = filterKind != .all
        return VStack(spacing: 12) {
            if library.isLoading, library.tracks.isEmpty {
                AdaptiveProgressView()
                    .controlSize(.large)
                    .tint(DesignTokens.accent)
                Text("正在加载曲库")
                    .scaledFont(size: 15, weight: .medium, relativeTo: .body)
                    .foregroundStyle(DesignTokens.inkSecondary)
            } else {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 30, weight: .light))
                    .foregroundStyle(DesignTokens.inkTertiary)
                Text(emptyMessage(searching: searching,
                                  filtering: filtering,
                                  trimmedQuery: trimmedQuery))
                    .scaledFont(size: 15, weight: .medium, relativeTo: .body)
                    .foregroundStyle(DesignTokens.inkSecondary)
                    // 长搜索词空态居中换行，不横向溢出
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    if searching {
                        emptyAction("清除搜索") { query = "" }
                    }
                    if filtering, !library.tracks.isEmpty {
                        emptyAction("看全部曲目") {
                            filterRaw = FilterKind.all.rawValue
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, DesignTokens.margin)
        .padding(.bottom, listBottomMargin)
    }

    private func emptyMessage(searching: Bool,
                              filtering: Bool,
                              trimmedQuery: String) -> String {
        if library.tracks.isEmpty {
            return "曲库是空的，先导入 MIDI"
        }
        switch (searching, filtering) {
        case (true, true):
            return "「\(filterKind.label)」里没有找到"
                + "「\(trimmedQuery)」"
        case (true, false):
            return "没有找到「\(trimmedQuery)」"
        case (false, true):
            return filterKind == .favorite
                ? "还没有收藏曲目，点曲目右滑或长按收藏"
                : "没有未命名曲目"
        case (false, false):
            return "没有曲目"
        }
    }

    private func emptyAction(_ title: String,
                             action: @escaping () -> Void)
        -> some View {
        Button(title, action: action)
            .scaledFont(size: 14, weight: .bold, relativeTo: .body)
            .foregroundStyle(DesignTokens.ink)
            .padding(.horizontal, 18)
            .frame(minHeight: 44)
            .liquidGlassSurface(
                in: Capsule(), interactive: true)
            .buttonStyle(PressScaleButtonStyle())
    }
}

// MARK: - 中控台

/// UI2 中控台：大数字统计 + 近期封面横滑条 +
/// 通栏主胶囊进 MC 工坊 + 2x2 Bento。
/// 四个 Bento 与工坊入口全走父级注入回调，禁死按钮。
struct UI2ControlView: View {
    let onOpenEditor: () -> Void
    let onOpenTrashSync: () -> Void
    let onOpenSettings: () -> Void
    let onOpenDiagnostics: () -> Void

    @EnvironmentObject private var engine: CorePlayer
    @EnvironmentObject private var library: CoreLibrary
    @Environment(\.accessibilityReduceMotion)
    private var reduceMotion
    @Environment(\.verticalSizeClass)
    private var verticalSizeClass
    @Environment(\.ui2PhoneForm) private var phoneForm
    @Environment(\.ui2InTabletWindow)
    private var inTabletWindow

    /// iPhone 横屏紧凑：统计与最近播放横向并排、
    /// Bento 一行四格；竖屏零变化。
    private var isLandscape: Bool {
        UI2Landscape.isCompact(verticalSizeClass)
    }

    @State private var appeared = false
    @State private var recentStripScrollable = false
    /// 更换封面入口（近期封面长按菜单）
    @State private var coverTarget: UI2CoverEntryTarget?
    @State private var coverRevision = 0
    @StateObject private var trackActions =
        UI2TrackActionController()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading,
                   // 手机模块组卡间 16；平板原档
                   spacing: phoneForm
                       ? DesignTokens.gap
                       : (isLandscape ? 14 : 22)) {
                if isLandscape {
                    // 横屏：大数字与近期条横向并排，
                    // 不再纵向叠高挤 Bento 出屏
                    HStack(alignment: .top, spacing: 24) {
                        statsBlock
                            .frame(width: 230, alignment: .leading)
                        if !recentTracks.isEmpty {
                            recentStrip
                                .frame(maxWidth: .infinity,
                                       alignment: .leading)
                        } else {
                            recentEmptyStrip
                                .frame(maxWidth: .infinity,
                                       alignment: .leading)
                        }
                    }
                } else if phoneForm {
                    // 手机模块卡：曲库概览（裸大数字
                    // 进模块卡，头一行标题）
                    PhoneModule(title: "曲库概览") {
                        statsBlock
                    }
                    if !recentTracks.isEmpty {
                        recentStrip
                    } else {
                        recentEmptyStrip
                    }
                } else {
                    statsBlock
                    if !recentTracks.isEmpty {
                        recentStrip
                    } else {
                        // 无近期不留空白带：同高占位说明
                        recentEmptyStrip
                    }
                }
                if phoneForm {
                    VStack(alignment: .leading,
                           spacing: DesignTokens.titleGap) {
                        PhoneModuleHeader(title: "快捷入口")
                        bentoGrid
                    }
                } else {
                    bentoGrid
                }
            }
            .padding(.horizontal, DesignTokens.margin)
            .padding(.top, DesignTokens.topBarInset)
            // 平板窗内无 Dock 只留 16；手机 Dock
            // 走根 safeAreaInset，同留 16。
            .padding(.bottom, inTabletWindow ? 16 : 16)
        }
        .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
        .scrollIndicators(.hidden)
        // 无顶栏页顶雾：平台段只盖状态栏区
        // （128x0.46≈59），下方羽化，内容
        // 滑到状态栏下化雾不锐利透字。
        .overlay(alignment: .top) {
            if phoneForm {
                GradientBlurScrim(
                    edge: .top, height: 128,
                    strength: 1, plateau: 0.46)
                    .ignoresSafeArea(
                        .container, edges: .top)
                    .allowsHitTesting(false)
            }
        }
        .foregroundStyle(DesignTokens.ink)
        .ui2TrackActions(trackActions)
        .ui2CoverPicker(target: $coverTarget) {
            coverRevision += 1
        }
        .onAppear {
            PlaybackSettingsPersistence.shared.attach(engine)
            guard !appeared else { return }
            withAnimation(UI2Motion.resolve(
                reduceMotion: reduceMotion,
                .easeOut(duration: 0.45))) {
                appeared = true
            }
        }
    }

    // MARK: 大数字统计（纯淡入微缩放，clipped 不飞顶）

    private var totalNotes: Int {
        library.tracks.reduce(0) { $0 + $1.noteCount }
    }

    private var statsBlock: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(library.tracks.count.formatted())")
                .monospacedDigit()
                .font(DesignTokens.titleFont(
                    isLandscape ? 44 : 64))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text("首曲目 · \(totalNotes.formatted()) 音符")
                .scaledFont(size: 15, weight: .medium, relativeTo: .body)
                .foregroundStyle(DesignTokens.inkSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .opacity(appeared ? 1 : 0)
        .scaleEffect(appeared ? 1 : 0.97, anchor: .leading)
        .clipped()
    }

    // MARK: 近期封面横滑缩略条（lastPlayed 排序，点播）

    private var recentTracks: [(track: CoreTrack,
                                 title: String)] {
        let unnamed = CoreTitleFormatter.unnamedNumbers(
            tracks: library.tracks)
        return library.recentTracks
            .prefix(12)
            .map { track in
                (track: track,
                 title: CoreTitleFormatter.title(
                    for: track, aliases: library.aliases,
                    unnamed: unnamed))
            }
    }

    /// 无近期占位：与 recentStrip 同高（标题+
    /// 缩略条），页面节奏不塌、不留空白带。
    private var recentEmptyStrip: some View {
        VStack(alignment: .leading,
               spacing: phoneForm ? DesignTokens.titleGap : 10) {
            Text("最近播放")
                .scaledFont(size: 17, weight: .bold, relativeTo: .headline)
            HStack(spacing: 10) {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.system(size: 20, weight: .light))
                    .foregroundStyle(DesignTokens.inkTertiary)
                Text(library.isLoading && library.tracks.isEmpty
                         ? "正在加载曲库…"
                         : "播放一首曲目后会出现在这里")
                    .scaledFont(size: 13, weight: .medium, relativeTo: .subheadline)
                    .foregroundStyle(DesignTokens.inkSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity,
                   minHeight: isLandscape ? 86 : 98,
                   alignment: .leading)
            .background(DesignTokens.card,
                        in: RoundedRectangle(
                            cornerRadius:
                                DesignTokens.smallCardRadius,
                            style: .continuous))
            .overlay(RoundedRectangle(
                cornerRadius: DesignTokens.smallCardRadius,
                style: .continuous)
                .stroke(DesignTokens.glassStroke,
                        lineWidth:
                            DesignTokens.glassStrokeWidth))
        }
    }

    private var recentStrip: some View {
        VStack(alignment: .leading,
               spacing: phoneForm ? DesignTokens.titleGap : 10) {
            Text("最近播放")
                .scaledFont(size: 17, weight: .bold, relativeTo: .headline)
            ScrollView(.horizontal) {
                HStack(spacing: 12) {
                    ForEach(recentTracks, id: \.track.id) { row in
                        recentThumb(row.track, title: row.title)
                    }
                }
                // 首尾边距：不贴边裁切（kotiya 截图）
                .padding(.horizontal, 4)
                .padding(.vertical, 2)
            }
            // 封面条渐变峰值 ≤0.55 且仅可滚时显
            .onScrollGeometryChange(for: Bool.self) {
                $0.contentSize.width
                    > $0.containerSize.width + 1
            } action: { _, scrollable in
                recentStripScrollable = scrollable
            }
            .overlay(alignment: .leading) {
                if recentStripScrollable {
                    LinearGradient(
                        colors: [DesignTokens.canvas
                            .opacity(0.55),
                            DesignTokens.canvas.opacity(0)],
                        startPoint: .leading,
                        endPoint: .trailing)
                        .frame(width: 28)
                        .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .trailing) {
                if recentStripScrollable {
                    LinearGradient(
                        colors: [DesignTokens.canvas
                            .opacity(0),
                            DesignTokens.canvas
                                .opacity(0.55)],
                        startPoint: .leading,
                        endPoint: .trailing)
                        .frame(width: 28)
                        .allowsHitTesting(false)
                }
            }
            .scrollIndicators(.hidden)
            .animation(UI2Motion.resolve(
                reduceMotion: reduceMotion,
                .snappy(duration: 0.3)),
                value: recentTracks.map(\.track.id))
        }
    }

    private func recentThumb(_ track: CoreTrack, title: String)
        -> some View {
        let isCurrent = engine.isCurrent(track)
        return Button {
            if isCurrent {
                engine.adoptQueue(recentTracks.map(\.track))
                engine.togglePlay()
            } else {
                engine.playFromLibrary(track,
                                       queue: recentTracks
                                           .map(\.track),
                                       library: library)
            }
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                CoverArtView(track: track, menuEnabled: false)
                    .equatable()
                    .id("cover-\(track.id)-\(coverRevision)")
                    .frame(width: isLandscape ? 60 : 76,
                           height: isLandscape ? 60 : 76)
                    .clipShape(RoundedRectangle(
                        cornerRadius: DesignTokens.smallCardRadius, style: .continuous))
                    .overlay {
                        if isCurrent {
                            RoundedRectangle(
                                cornerRadius: DesignTokens.smallCardRadius,
                                style: .continuous)
                                .stroke(DesignTokens.accent,
                                        lineWidth: 1.5)
                        }
                    }
                Text(title)
                    .scaledFont(size: 12, weight: .medium, relativeTo: .footnote)
                    .foregroundStyle(DesignTokens.ink.opacity(0.75))
                    .lineLimit(1)
                    .frame(width: isLandscape ? 60 : 76,
                           alignment: .leading)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleButtonStyle())
        .contextMenu {
            // 与点按一致用最近队列，旧版全库队列
            UI2TrackMenuItems(
                track: track,
                queue: recentTracks.map(\.track),
                title: title)
            Divider()
            Button {
                // 指纹含整文件 SHA256：后台算完再开
                // 选择器（同曲库入口），旧版菜单点按
                // 主线程同步算、大 MIDI 直接卡界面
                Task {
                    let fingerprint =
                        await MidiCoverArtEngine
                            .coverFingerprint(for: track)
                    coverTarget = .track(
                        id: fingerprint, title: title)
                }
            } label: {
                Label("更换封面",
                      systemImage: "photo.on.rectangle")
            }
        }
        .accessibilityLabel("播放 \(title)")
    }

    // MARK: 2x2 Bento（回调注入接线）

    private var bentoGrid: some View {
        // 按可用宽自适应：手机竖 2 列、横屏/iPad
        // 4 列，最大化窗不再 2 列巨格极扁
        LazyVGrid(
            columns: [GridItem(
                .adaptive(minimum: 160, maximum: 220),
                spacing: phoneForm ? DesignTokens.gap : 16)],
            spacing: phoneForm ? DesignTokens.gap : 16) {
            BentoGlassTile(icon: "pencil.and.list.clipboard",
                           title: "MIDI 编辑器") {
                onOpenEditor()
            }
            .frame(height: isLandscape ? 94 : 116)
            BentoGlassTile(icon: "trash",
                           title: "回收站与同步") {
                onOpenTrashSync()
            }
            .frame(height: isLandscape ? 94 : 116)
            BentoGlassTile(icon: "gearshape",
                           title: "设置") {
                onOpenSettings()
            }
            .frame(height: isLandscape ? 94 : 116)
            BentoGlassTile(icon: "stethoscope",
                           title: "诊断日志") {
                onOpenDiagnostics()
            }
            .frame(height: isLandscape ? 94 : 116)
        }
    }
}
