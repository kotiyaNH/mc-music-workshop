import SwiftUI

// MARK: - 搜索 / 音色库

/// UI2 搜索页：双段玻璃胶囊切换曲库搜索 / 音色库。
/// 搜索为玻璃搜索框 + 干净列表，点播即 load autoplay；
/// 音色段复用现成 SoundFontView 只换挂载。
struct UI2SearchSoundView: View {
    @Environment(\.accessibilityReduceMotion)
    private var searchReduceMotion
    @Environment(\.verticalSizeClass)
    private var verticalSizeClass

    /// iPhone 横屏紧凑：双段+搜索框并排一行、
    /// 列表双列、Dock 避让缩小；竖屏零变化。
    private var isLandscape: Bool {
        UI2Landscape.isCompact(verticalSizeClass)
    }
    private var dockClearance: CGFloat {
        isLandscape ? UI2Landscape.dockClearance
            : DesignTokens.dockClearance
    }
    /// B3：批量栏悬浮时列表底边距 = Dock 避让 +
    /// 批量栏高（竖 52/横 46）+ 其底距 10 + 呼吸 8，
    /// 末行滚得到批量栏上方，不被盖住点不着。
    /// 键盘升起批量栏隐藏时不加（结果区不留空带）。
    private var listBottomMargin: CGFloat {
        // 批量栏底在 Dock 顶上方 10、栏高
        // 52/46、末行再留 8：相对物理避让 84
        // 的增量 = 栏高 + 2（逐项推导，见 batchBar）
        dockClearance
            + (selecting && segment == .search
               && !searchFocused
               ? (isLandscape ? 46 : 52) + 2 : 0)
    }
    @EnvironmentObject private var engine: CorePlayer
    @EnvironmentObject private var library: CoreLibrary

    @StateObject private var trackActions =
        UI2TrackActionController()
    @State private var segment = Segment.search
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
    @State private var batchDeleteConfirm = false
    @State private var batchShareURLs: [URL]?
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
                    // 内嵌滚动区同享原生软边缘 + 末行避 Dock
                    // 横屏 SoundFontView 内已自带 46 避让，
                    // 外层再加会双叠 92，故横屏外层归零；
                    // 竖屏原样
                    .scrollEdgeEffectStyle(
                        .soft, for: [.top, .bottom])
                    .contentMargins(
                        .bottom,
                        isLandscape ? 0 : dockClearance,
                        for: .scrollContent)
                    .transition(.gradientBlurPop)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .safeAreaBar(edge: .top, spacing: 0) {
            Group {
                if isLandscape {
                    // 横屏：双段+搜索框横向并排一行，
                    // 筛选栏第二行压扁，顶栏总高约
                    // 46+8+30（竖屏三行约 160）
                    VStack(spacing: 8) {
                        HStack(spacing: 12) {
                            GlassSegmented(
                                options: [
                                    (Segment.search, "曲库搜索"),
                                    (Segment.soundFonts,
                                     "音色库")],
                                selection: $segment)
                            if segment == .search {
                                searchField
                                    .transition(.gradientBlurPop)
                            } else {
                                Spacer(minLength: 0)
                            }
                        }
                        if segment == .search {
                            sortFilterBar
                                .transition(.gradientBlurPop)
                        }
                    }
                    .padding(.top, DesignTokens.scaled(
                        DesignTokens.topBarInset,
                        landscape: true))
                    .padding(.bottom, 8)
                } else {
                    VStack(spacing: 12) {
                        GlassSegmented(
                            options: [(Segment.search, "曲库搜索"),
                                      (Segment.soundFonts, "音色库")],
                            selection: $segment)
                            .frame(maxWidth: .infinity)
                        if segment == .search {
                            searchField
                                .transition(.gradientBlurPop)
                            sortFilterBar
                                .transition(.gradientBlurPop)
                        }
                    }
                    .padding(.top, DesignTokens.topBarInset)
                    .padding(.bottom, 8)
                }
            }
            .padding(.horizontal, DesignTokens.margin)
            .frame(maxWidth: .infinity)
            // D2：顶栏加背景材质（.bar 随深浅自适应），
            // 列表滚到栏下只透模糊、不与标题/胶囊叠字；
            // 背景向上延伸进状态栏区，顶边不留透字缝。
            .background {
                Rectangle().fill(.bar)
                    .ignoresSafeArea(.container, edges: .top)
            }
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(DesignTokens.glassStroke)
                    .frame(height: 0.5)
                    .allowsHitTesting(false)
            }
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
        .overlay(alignment: .bottom) {
            // D7：搜索键盘升起时批量栏让位隐藏，键盘
            // 不盖批量栏、批量栏不压搜索结果；点
            // 「完成」收键盘后批量栏原样回来，选中不丢。
            if selecting, segment == .search, !searchFocused {
                batchBar
                    .padding(.horizontal, DesignTokens.margin)
                    // 批量栏底 = Dock 顶 + 10（物理），
                    // 相对末行避让 84 减 6
                    .padding(.bottom, dockClearance - 6)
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
            debouncedNeedle = raw.trimmingCharacters(
                in: .whitespaces).lowercased()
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
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(DesignTokens.inkSecondary)
            TextField("搜索曲目", text: $query)
                .font(.system(size: 16))
                .foregroundStyle(DesignTokens.ink)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .focused($searchFocused)
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(DesignTokens.inkTertiary)
                        .frame(width: 36, height: 36)
                        .contentShape(Rectangle())
                        .expandedTouchTarget(horizontal: 4,
                                             vertical: 4)
                }
                .buttonStyle(PressScaleButtonStyle())
                .accessibilityLabel("清除搜索")
            }
        }
        .padding(.horizontal, DesignTokens.margin)
        .frame(minHeight: DesignTokens.scaled(
            DesignTokens.capsulePrimaryHeight,
            landscape: isLandscape))
        .liquidGlassSurface(in: Capsule(), interactive: true)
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
        recomputeRows()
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
            rows = rows.filter {
                $0.title == "未命名曲目"
                    || $0.title.hasPrefix("未命名曲目 ") }
        }
        if !debouncedNeedle.isEmpty {
            rows = rows.filter {
                $0.title.lowercased()
                    .contains(debouncedNeedle)
                    || $0.track.title.lowercased()
                        .contains(debouncedNeedle)
            }
        }
        let ascending = sortAscending
        rows.sort { a, b in
            let less: Bool
            switch sortKey {
            case .added:
                less = (a.track.addedAt ?? .distantPast)
                    < (b.track.addedAt ?? .distantPast)
            case .title:
                less = a.title.localizedStandardCompare(
                    b.title) == .orderedAscending
            case .duration:
                less = a.track.duration < b.track.duration
            case .notes:
                less = a.track.noteCount < b.track.noteCount
            }
            return ascending ? less : !less
        }
        filteredRows = rows
        // 已删/已筛掉的选中项清掉，批量数不虚报
        selectedIDs.formIntersection(
            Set(rows.map(\.track.id)))
    }

    // MARK: 排序 / 筛选 / 多选栏

    private var sortFilterBar: some View {
        HStack(spacing: 8) {
            ForEach(FilterKind.allCases, id: \.self) { kind in
                Button {
                    filterRaw = kind.rawValue
                } label: {
                    Text(kind.label)
                        .font(.system(size: 13, weight:
                            filterKind == kind
                                ? .bold : .medium))
                        .foregroundStyle(filterKind == kind
                            ? DesignTokens.primaryInk
                            : DesignTokens.ink)
                        .padding(.horizontal, 14)
                        .frame(height: isLandscape ? 30 : 34)
                        .background(filterKind == kind
                            ? DesignTokens.primaryFill
                            : DesignTokens.cardStrong,
                            in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(PressScaleButtonStyle())
                .accessibilityAddTraits(
                    filterKind == kind ? .isSelected : [])
            }
            Spacer(minLength: 0)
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
                    sortAscending.toggle()
                } label: {
                    Label(sortAscending ? "升序" : "降序",
                          systemImage: sortAscending
                              ? "arrow.up" : "arrow.down")
                }
            } label: {
                Label(sortKey.label,
                      systemImage: "arrow.up.arrow.down")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(DesignTokens.ink)
                    .padding(.horizontal, 12)
                    .frame(height: isLandscape ? 30 : 34)
                    .liquidGlassSurface(in: Capsule())
                    .contentShape(Capsule())
            }
            Button(selecting ? "完成" : "多选") {
                selecting.toggle()
                if !selecting { selectedIDs = [] }
            }
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(DesignTokens.ink)
            .padding(.horizontal, 12)
            .frame(height: isLandscape ? 30 : 34)
            .liquidGlassSurface(in: Capsule())
            .buttonStyle(PressScaleButtonStyle())
        }
    }

    private var batchBar: some View {
        HStack(spacing: 14) {
            Text("已选 \(selectedIDs.count)")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(DesignTokens.ink)
                .fixedSize()
            Button("全选") {
                selectedIDs = Set(filteredRows.map(\.track.id))
            }
            .disabled(filteredRows.isEmpty)
            Button("收藏") { batchFavorite() }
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
                            "歌单已达上限，未创建。"
                    }
                }
            } label: {
                Text("歌单")
            }
            .disabled(selectedIDs.isEmpty)
            Button("分享") {
                batchShareURLs = selectedTracks.map(\.url)
            }
            .disabled(selectedIDs.isEmpty)
            Spacer(minLength: 0)
            Button(role: .destructive) {
                batchDeleteConfirm = true
            } label: {
                Image(systemName: "trash")
            }
            .disabled(selectedIDs.isEmpty)
            .accessibilityLabel("删除选中")
        }
        .font(.system(size: 13, weight: .semibold))
        .foregroundStyle(DesignTokens.ink)
        .padding(.horizontal, DesignTokens.margin)
        .frame(height: isLandscape ? 46 : 52)
        .liquidGlassSurface(in: Capsule(), interactive: true)
    }

    private var selectedTracks: [CoreTrack] {
        filteredRows.map(\.track)
            .filter { selectedIDs.contains($0.id) }
    }

    private func batchFavorite() {
        let tracks = selectedTracks
        let allFavorite = tracks.allSatisfy {
            library.isFavorite($0) }
        for track in tracks
        where library.isFavorite(track) == allFavorite {
            library.toggleFavorite(track)
        }
        trackActions.notice = allFavorite
            ? "已取消收藏 \(tracks.count) 首。"
            : "已收藏 \(tracks.count) 首。"
    }

    private func batchAddToPlaylist(_ playlist: UI2Playlist) {
        var added = 0
        for track in selectedTracks
        where playlistStore.addTrack(
            playlistID: playlist.id, trackID: track.id) {
            added += 1
        }
        trackActions.notice = added > 0
            ? "已加入歌单「\(playlist.name)」\(added) 首。"
            : "选中的都已在歌单「\(playlist.name)」里。"
    }

    private func batchDelete() {
        let tracks = selectedTracks
        for track in tracks {
            library.delete(track: track)
            engine.removeFromQueue(trackID: track.id)
        }
        selectedIDs = []
        selecting = false
        trackActions.notice =
            "已移入回收站 \(tracks.count) 首，可恢复。"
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
                    }
                }
                .padding(.horizontal, DesignTokens.margin)
            }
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
                ForEach(rows, id: \.track.id) { row in
                    resultRow(row.track, title: row.title)
                        .listRowInsets(EdgeInsets(
                            top: 2, leading: DesignTokens.margin,
                            bottom: 2,
                            trailing: DesignTokens.margin))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                        .swipeActions(
                            edge: .trailing,
                            allowsFullSwipe: false) {
                            Button(role: .destructive) {
                                trackActions.requestDelete(
                                    row.track)
                            } label: {
                                Label("删除",
                                      systemImage: "trash")
                            }
                        }
                        .swipeActions(
                            edge: .leading,
                            allowsFullSwipe: true) {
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
            .listStyle(.plain)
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
        let isCurrent = engine.currentTrack?.id == track.id
        let isSelected = selectedIDs.contains(track.id)
        return Button {
            if selecting {
                if isSelected {
                    selectedIDs.remove(track.id)
                } else {
                    selectedIDs.insert(track.id)
                }
            } else if isCurrent {
                engine.isPlaying ? engine.pause() : engine.play()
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
                    .frame(width: isLandscape ? 40 : 46,
                           height: isLandscape ? 40 : 46)
                    .clipShape(RoundedRectangle(
                        cornerRadius: DesignTokens.smallCardRadius, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: isLandscape ? 15 : 16,
                                      weight: .semibold))
                        .foregroundStyle(DesignTokens.ink)
                        .lineLimit(1)
                    Text(track.subtitle(displayTitle: title))
                        .truncationMode(.middle)
                        .font(.system(size: 12, weight: .medium,
                                      design: .monospaced))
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
                } else {
                Image(systemName: isCurrent && engine.isPlaying
                      ? "pause.fill" : "play.fill")
                    .contentTransition(.symbolEffect(.replace))
                    .animation(UI2Motion.resolve(
                        reduceMotion: searchReduceMotion,
                        .snappy(duration: 0.25)),
                        value: isCurrent && engine.isPlaying)
                    .font(.system(size: 14, weight: .bold))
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
        .contextMenu {
            UI2TrackMenuItems(track: track,
                              queue: library.tracks,
                              title: title)
        }
        .accessibilityLabel(selecting
            ? (isSelected ? "取消选择 \(title)"
                          : "选择 \(title)")
            : "播放 \(title)")
        .accessibilityAddTraits(
            selecting && isSelected ? .isSelected : [])
    }

    /// 双态留白空态：无大卡、无转盘。
    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 30, weight: .light))
                .foregroundStyle(DesignTokens.inkTertiary)
            Text(library.tracks.isEmpty
                 ? "曲库还是空的，先导入 MIDI"
                 : "没有找到「\(debouncedNeedle)」")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(DesignTokens.inkSecondary)
                // 长搜索词空态居中换行，不横向溢出
                .multilineTextAlignment(.center)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
            if !library.tracks.isEmpty, !query.isEmpty {
                Button("清除搜索") { query = "" }
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(DesignTokens.ink)
                    .padding(.horizontal, 18)
                    .frame(minHeight: 44)
                    .liquidGlassSurface(
                        in: Capsule(), interactive: true)
                    .buttonStyle(PressScaleButtonStyle())
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, DesignTokens.margin)
        .padding(.bottom, dockClearance)
    }
}

// MARK: - 中控台

/// UI2 中控台：大数字统计 + 近期封面横滑条 +
/// 通栏主胶囊进 MC 工坊 + 2x2 Bento。
/// 四个 Bento 与工坊入口全走父级注入回调，禁死按钮。
struct UI2ControlView: View {
    let onOpenWorkshop: () -> Void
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

    /// iPhone 横屏紧凑：统计与近期横向并排、
    /// Bento 一行四格；竖屏零变化。
    private var isLandscape: Bool {
        UI2Landscape.isCompact(verticalSizeClass)
    }
    private var dockClearance: CGFloat {
        isLandscape ? UI2Landscape.dockClearance
            : DesignTokens.dockClearance
    }

    @State private var appeared = false
    @StateObject private var trackActions =
        UI2TrackActionController()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading,
                   spacing: isLandscape ? 14 : 22) {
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
                        }
                    }
                } else {
                    statsBlock
                    if !recentTracks.isEmpty {
                        recentStrip
                    }
                }
                WhiteCapsuleButton(title: "进入 MC 工坊") {
                    onOpenWorkshop()
                }
                bentoGrid
            }
            .padding(.horizontal, DesignTokens.margin)
            .padding(.top, DesignTokens.scaled(
                DesignTokens.topBarInset,
                landscape: isLandscape))
            .padding(.bottom, dockClearance)
        }
        .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
        .scrollIndicators(.hidden)
        .foregroundStyle(DesignTokens.ink)
        .ui2TrackActions(trackActions)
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
            Text("\(library.tracks.count)")
                .monospacedDigit()
                .font(DesignTokens.titleFont(
                    isLandscape ? 44 : 64))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text("首曲目 · \(totalNotes.formatted()) 音符")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(DesignTokens.inkSecondary)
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

    private var recentStrip: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("最近播放")
                .font(DesignTokens.headingFont(17))
            ScrollView(.horizontal) {
                HStack(spacing: 12) {
                    ForEach(recentTracks, id: \.track.id) { row in
                        recentThumb(row.track, title: row.title)
                    }
                }
            }
            .scrollEdgeGradientBlur(axis: .horizontal, leading: 24, trailing: 24)
            .scrollIndicators(.hidden)
            .animation(UI2Motion.resolve(
                reduceMotion: reduceMotion,
                .snappy(duration: 0.3)),
                value: recentTracks.map(\.track.id))
        }
    }

    private func recentThumb(_ track: CoreTrack, title: String)
        -> some View {
        let isCurrent = engine.currentTrack?.id == track.id
        return Button {
            if isCurrent {
                engine.isPlaying ? engine.pause() : engine.play()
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
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(DesignTokens.ink.opacity(0.75))
                    .lineLimit(1)
                    .frame(width: isLandscape ? 60 : 76,
                           alignment: .leading)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleButtonStyle())
        .contextMenu {
            UI2TrackMenuItems(track: track,
                              queue: library.tracks,
                              title: title)
        }
        .accessibilityLabel("播放 \(title)")
    }

    // MARK: 2x2 Bento（回调注入接线）

    private var bentoGrid: some View {
        LazyVGrid(
            columns: Array(
                repeating: GridItem(.flexible(), spacing: 12),
                count: isLandscape ? 4 : 2),
            spacing: 12) {
            BentoGlassTile(icon: "pencil.and.list.clipboard",
                           title: "MIDI 编辑") {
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
