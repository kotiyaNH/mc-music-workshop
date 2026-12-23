import SwiftUI

// MARK: - 曲库

/// 曲库（封面墙版）：标题行右上白色圆形 + 导入（唯一导入入口）、
/// 继续播放波形卡、全部/收藏/最近筛选胶囊 + 排序菜单、
/// LazyVGrid 封面墙（可切列表承接滑动收藏/删除）、
/// 搜索沉底胶囊。统计格与重复的导入/收藏按钮已去掉；
/// 播放/收藏/删除/断点逻辑沿用 engine/memory/library 原入口。
struct LibraryView: View {
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var engine: PlayerEngine
    @EnvironmentObject private var ui: UIState
    @EnvironmentObject private var memory: PlaybackMemory
    @State private var search = ""
    @State private var filter: LibraryFilter = .all
    @AppStorage("librarySort") private var sortRaw =
        LibrarySort.added.rawValue
    @AppStorage("libraryViewMode") private var viewModeRaw =
        LibraryViewMode.wall.rawValue
    @State private var aliases: [String: String] =
        LibraryNaming.loadAliases()
    @State private var heroID: String?
    @State private var renameTarget: Song?
    @State private var renameText = ""
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var pal: Palette { Palette(isDark: scheme == .dark) }

    private var sort: LibrarySort {
        LibrarySort(rawValue: sortRaw) ?? .added
    }

    private var viewMode: LibraryViewMode {
        LibraryViewMode(rawValue: viewModeRaw) ?? .wall
    }

    private var unnamed: [String: Int] {
        LibraryNaming.unnamedNumbers(songs: library.songs)
    }

    private func displayTitle(_ song: Song) -> String {
        LibraryNaming.displayTitle(song: song, aliases: aliases,
                                   unnamed: unnamed)
    }

    /// 筛选后的基础序：全部/收藏为曲库序（文件修改时间降序，
    /// 即最近添加在前）；最近为最近播放序。
    private var baseSongs: [Song] {
        switch filter {
        case .all:
            return library.songs
        case .favorites:
            return library.songs.filter { memory.isFavorite($0.id) }
        case .recent:
            let byID = Dictionary(uniqueKeysWithValues:
                library.songs.map { ($0.id, $0) })
            return memory.recentIDs(limit: 50).compactMap { byID[$0] }
        }
    }

    private var filtered: [Song] {
        var result = baseSongs
        // 与安卓一致：搜索先 trim（纯空格不算搜索）
        let query = search.trimmingCharacters(
            in: .whitespacesAndNewlines)
        if !query.isEmpty {
            result = result.filter {
                displayTitle($0).localizedCaseInsensitiveContains(query)
                    || $0.title.localizedCaseInsensitiveContains(query)
            }
        }
        // 与安卓一致：「最近」本身是播放时间序，不再叠加排序；
        // 时长降序（长曲在前）
        if filter != .recent {
            switch sort {
            case .added:
                break
            case .name:
                result.sort {
                    displayTitle($0).localizedStandardCompare(
                        displayTitle($1)) == .orderedAscending
                }
            case .duration:
                result.sort { $0.duration > $1.duration }
            case .notes:
                result.sort { $0.noteCount > $1.noteCount }
            }
        }
        return result
    }

    /// 继续播放：最近播放的第一首（仍在曲库），
    /// 无记录时退到当前打开的曲目。
    private var continueSong: Song? {
        // 与安卓一致：当前曲优先，否则最近播放第一首
        let byID = Dictionary(uniqueKeysWithValues:
            library.songs.map { ($0.id, $0) })
        if let current = engine.currentSong, let song = byID[current.id] {
            return song
        }
        return memory.recentIDs(limit: 50)
            .compactMap { byID[$0] }.first
    }

    var body: some View {
        VStack(spacing: 0) {
            titleRow
                .padding(.horizontal, NativeLayout.margin).padding(.top, 10)
                .padding(.bottom, 8)
                .moduleEntrance(0)
            if library.songs.isEmpty {
                libraryEmptyOverview
            } else if viewMode == .wall {
                wallScroll
            } else {
                songList
            }
        }
        // 列表与封面墙同底：都不自带底色，透出窗口底，
        // 行/格子不再有系统黑底断层
        .background(Color.clear)
        .alert("重命名", isPresented: renamePresented) {
            TextField(renamePlaceholder, text: $renameText)
                .autocorrectionDisabled()
            Button("取消", role: .cancel) { renameTarget = nil }
            if let target = renameTarget, aliases[target.id] != nil {
                Button("恢复原名", role: .destructive) {
                    aliases.removeValue(forKey: target.id)
                    LibraryNaming.saveAliases(aliases)
                    renameTarget = nil
                }
            }
            Button("保存") { saveRename() }
        } message: {
            Text(renameMessage)
        }
        .keyboardDoneBar()
        .onAppear {
            // 外部入口要求只看收藏时直接落到收藏筛选
            if ui.libraryFavoritesOnly { filter = .favorites }
        }
        .onChange(of: ui.libraryFavoritesOnly) { _, favoritesOnly in
            if favoritesOnly {
                filter = .favorites
            } else if filter == .favorites {
                filter = .all
            }
        }
        .animation(reduceMotion ? nil : .snappy(duration: 0.3),
                   value: filtered.map(\.id))
        .animation(reduceMotion ? nil : .snappy(duration: 0.25),
                   value: filter)
        .animation(reduceMotion ? nil : .snappy(duration: 0.25),
                   value: viewModeRaw)
    }

    // MARK: - 标题行（右上白色圆形 + 导入）

    private var titleRow: some View {
        // 导入只留顶栏主入口（空状态另有），此处不再重复 +
        HStack(alignment: .top, spacing: 10) {
            WindowBigTitle(title: "曲库", subtitle: "LIBRARY", pal: pal)
            Spacer(minLength: 0)
            Text("\(library.songs.count) 首")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(pal.secondary)
                .padding(.top, 10)
        }
    }

    /// 曲库空状态模块总览：导入主卡 + bento 网格填满屏。
    private var libraryEmptyOverview: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: NativeLayout.gap) {
                ModuleCard(number: "01", title: "开始", pal: pal,
                           entranceIndex: 0) {
                    VStack(alignment: .leading, spacing: 10) {
                        Image(systemName: "music.note.list")
                            .font(.system(size: 24, weight: .semibold))
                            .foregroundStyle(pal.text)
                        Text("曲库为空")
                            .font(.system(size: 26, weight: .heavy))
                            .foregroundStyle(pal.text)
                        Text("导入 MIDI 后，曲目会出现在这里")
                            .font(.system(size: 13))
                            .foregroundStyle(pal.secondary)
                        Button { ui.requestImport(.midi) } label: {
                            Label("导入 MIDI",
                                  systemImage: "square.and.arrow.down")
                                .font(.system(size: 13,
                                              weight: .semibold))
                                .foregroundStyle(pal.onAccent)
                                .padding(.horizontal, 16)
                                .frame(minHeight: 38)
                                .background(pal.playGreen,
                                            in: Capsule())
                                .contentShape(Capsule())
                        }
                        .buttonStyle(PressScaleButtonStyle())
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 8)
                }
                BentoGrid(items: [
                    BentoItem(icon: "cube.box", title: "MC 工坊",
                              subtitle: "导出命令方块音乐") {
                        ui.phoneTab = .workshop
                    },
                    BentoItem(icon: "waveform", title: "音色",
                              subtitle: "音色库与预设") {
                        ui.phoneTab = .soundFont
                    },
                    BentoItem(icon: "gearshape", title: "设置",
                              subtitle: "外观与播放") {
                        ui.phoneTab = .settings
                    },
                    BentoItem(icon: "questionmark.circle",
                              title: "说明", subtitle: "使用帮助") {
                        ui.showHelp = true
                    },
                ], pal: pal)
            }
            .padding(.horizontal, NativeLayout.margin)
            .padding(.bottom, 16)
            .frame(maxWidth: 900)
            .frame(maxWidth: .infinity)
        }
        .scrollContentBackground(.hidden)
    }

    // MARK: - 头部（继续播放 + 筛选/排序/视图模式）

    @ViewBuilder
    private var header: some View {
        VStack(spacing: 14) {
            // 搜索融入大卡区顶部（学 SoundOne CatalogField
            // 玻璃胶囊），不再沉底与走带/底栏三层堆叠
            LibrarySearchCapsule(text: $search, pal: pal)
                .padding(.horizontal, NativeLayout.margin)
            if !filtered.isEmpty {
                heroCarousel
                heroDots
            }
            filterRow
                .padding(.horizontal, NativeLayout.margin)
        }
    }

    /// 封面大卡轮播（2ONE 式）：横滑 viewAligned 吸附、
    /// 邻卡露边、卡占主视觉填满上半屏，不再上半有内容
    /// 下半一大块空。学 SoundOne strip 的 contentMargins
    /// + scrollTargetBehavior 手法，参数自定。
    private var heroCarousel: some View {
        GeometryReader { geo in
            let cardWidth = min(420, max(260, geo.size.width - 56))
            let cardHeight: CGFloat = 356
            ScrollView(.horizontal) {
                LazyHStack(spacing: NativeLayout.gap) {
                    ForEach(filtered) { song in
                        heroCard(song, height: cardHeight)
                            .frame(width: cardWidth, height: cardHeight)
                            .scrollTransition(
                                .interactive, axis: .horizontal
                            ) { content, phase in
                                content
                                    .scaleEffect(
                                        1 - abs(phase.value) * 0.045)
                                    .opacity(
                                        1 - abs(phase.value) * 0.28)
                            }
                    }
                }
                .scrollTargetLayout()
            }
            .contentMargins(.horizontal, NativeLayout.margin,
                            for: .scrollContent)
            .scrollTargetBehavior(.viewAligned)
            .scrollPosition(id: $heroID)
            .scrollIndicators(.hidden)
        }
        .frame(height: 356)
        .onAppear {
            if heroID == nil {
                heroID = continueSong?.id ?? filtered.first?.id
            }
        }
        .onChange(of: filtered.map(\.id)) { _, ids in
            if let heroID, !ids.contains(heroID) {
                self.heroID = ids.first
            }
        }
    }

    private var heroIndex: Int {
        guard let heroID,
              let index = filtered.firstIndex(
                where: { $0.id == heroID }) else { return 0 }
        return index
    }

    /// 大卡下圆点指示（跟随轮播位置，封顶 8 点窗口）
    private var heroDots: some View {
        let total = min(8, max(1, filtered.count))
        let active = filtered.count <= 8
            ? heroIndex
            : min(7, heroIndex * 8 / max(1, filtered.count))
        return HStack(spacing: 6) {
            ForEach(0..<total, id: \.self) { index in
                Capsule()
                    .fill(index == active ? pal.text
                          : pal.faint.opacity(0.5))
                    .frame(width: index == active ? 16 : 6,
                           height: 6)
            }
        }
        .animation(reduceMotion ? nil : .snappy(duration: 0.25),
                   value: heroIndex)
        .accessibilityHidden(true)
    }

    private func heroEyebrow(_ song: Song) -> String {
        var parts: [String] = []
        parts.append(filter.label)
        parts.append("\(song.channelCount) 通道")
        if memory.isFavorite(song.id) { parts.append("已收藏") }
        return parts.joined(separator: " · ")
    }

    private func heroCard(_ song: Song, height: CGFloat) -> some View {
        let isCurrent = engine.currentSong?.id == song.id
        let resumeAt = memory.resumePosition(id: song.id,
                                             duration: song.duration)
        let progress: Double = {
            if isCurrent, engine.duration > 0 {
                return engine.position / engine.duration
            }
            return song.duration > 0 ? resumeAt / song.duration : 0
        }()
        let timeText: String = {
            // 同安卓：位置 / 时长，非当前且有断点缀「断点续播」
            if isCurrent {
                return "\(formatTime(engine.position)) / "
                    + formatTime(song.duration)
            }
            return "\(formatTime(resumeAt)) / "
                + formatTime(song.duration)
                + (resumeAt > 0 ? " · 断点续播" : "")
        }()
        let eyebrow = isCurrent
            ? (engine.isPlaying ? "继续播放 · 播放中" : "继续播放")
            : heroEyebrow(song)
        return ContinuePlayingCard(
            song: song, displayTitle: displayTitle(song),
            progress: progress, timeText: timeText,
            isPlaying: isCurrent && engine.isPlaying, pal: pal,
            eyebrow: eyebrow, height: height) {
            // 当前曲点按播/暂停切换；非当前曲走原 load，
            // 断点续播与最近播放记录都在 load 内完成
            if isCurrent {
                engine.togglePlay()
            } else {
                engine.load(song: song, autoplay: true)
            }
        }
    }

    private var filterRow: some View {
        VStack(spacing: 8) {
            // 弧形分类词（2ONE 调谐旋钮）：全部/收藏/最近
            ArcCategoryPicker(
                items: LibraryFilter.allCases.map(\.label),
                selectedIndex: LibraryFilter.allCases
                    .firstIndex(of: filter) ?? 0,
                pal: pal) { index in
                let item = LibraryFilter.allCases[index]
                filter = item
                ui.libraryFavoritesOnly = item == .favorites
            }
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                sortMenu
                viewModeButton
            }
        }
    }

    private var sortMenu: some View {
        Menu {
            Picker("排序", selection: Binding(
                get: { sort },
                set: { sortRaw = $0.rawValue })) {
                ForEach(LibrarySort.allCases) { item in
                    Text(item.label).tag(item)
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "arrow.up.arrow.down")
                    .font(.system(size: 10, weight: .semibold))
                Text(sort.label)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .semibold))
            }
            .foregroundStyle(pal.text)
            .padding(.horizontal, 10).frame(height: 32)
            .liquidGlass(in: Capsule(), base: pal.cardFill,
                         interactive: true)
            .overlay(Capsule().stroke(pal.border, lineWidth: 1))
            .contentShape(Capsule())
        }
        .accessibilityLabel("排序，当前\(sort.label)")
    }

    private var viewModeButton: some View {
        Button {
            viewModeRaw = (viewMode == .wall
                           ? LibraryViewMode.list
                           : LibraryViewMode.wall).rawValue
        } label: {
            Image(systemName: viewMode == .wall
                  ? "list.bullet" : "square.grid.2x2")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(pal.text)
                .frame(width: 32, height: 32)
                .liquidGlass(in: Circle(), base: pal.cardFill,
                             interactive: true)
                .overlay(Circle().stroke(pal.border, lineWidth: 1))
                .contentShape(Circle())
        }
        .buttonStyle(PressScaleButtonStyle())
        .accessibilityLabel(viewMode == .wall
                            ? "切换到列表" : "切换到封面墙")
    }

    // MARK: - 封面墙

    private var wallScroll: some View {
        ScrollView {
            VStack(spacing: 12) {
                header
                if filtered.isEmpty {
                    filteredEmptyState
                        .padding(.top, 24)
                        .padding(.horizontal, NativeLayout.margin)
                } else {
                    LazyVGrid(
                        columns: [GridItem(
                            .adaptive(minimum: 104, maximum: 168),
                            spacing: 10)],
                        alignment: .leading, spacing: 12) {
                        ForEach(Array(filtered.enumerated()),
                                id: \.element.id) { index, song in
                            coverCell(song, staggerIndex: index)
                        }
                    }
                    .padding(.horizontal, NativeLayout.margin)
                }
            }
            .padding(.top, 2).padding(.bottom, 16)
        }
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.interactively)
    }

    private func coverCell(_ song: Song, staggerIndex: Int) -> some View {
        let isCurrent = engine.currentSong?.id == song.id
        let resumeAt = memory.resumePosition(id: song.id,
                                             duration: song.duration)
        return Button {
            engine.load(song: song, autoplay: true)
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                SongCoverView(songID: song.id, pal: pal)
                    .aspectRatio(1, contentMode: .fit)
                    .overlay(alignment: .topTrailing) {
                        // 同安卓：白星 + 黑 45% 圆底，压任意封面色可辨
                        if memory.isFavorite(song.id) {
                            Image(systemName: "star.fill")
                                .font(.system(size: 10,
                                              weight: .semibold))
                                .foregroundStyle(Color.white)
                                .frame(width: 22, height: 22)
                                .background(Color.black.opacity(0.45),
                                            in: Circle())
                                .padding(6)
                        }
                    }
                    .overlay(alignment: .bottomTrailing) {
                        Text(formatTime(song.duration))
                            .font(.system(size: 10,
                                          design: .monospaced))
                            .foregroundStyle(pal.text)
                            .padding(.horizontal, 6)
                            .frame(height: 18)
                            .background(pal.barGlass, in: Capsule())
                            .overlay(Capsule().stroke(
                                pal.border, lineWidth: 1))
                            .padding(6)
                    }
                    .overlay(alignment: .bottomLeading) {
                        // 同安卓：当前曲黑 55% 胶囊徽标（播放中/
                        // 已打开），旧绿点太小、状态不明
                        if isCurrent {
                            HStack(spacing: 3) {
                                Image(systemName: engine.isPlaying
                                      ? "waveform" : "play.fill")
                                    .font(.system(size: 9,
                                                  weight: .semibold))
                                Text(engine.isPlaying
                                     ? "播放中" : "已打开")
                                    .font(.system(size: 10))
                                    .lineLimit(1)
                            }
                            .foregroundStyle(Color.white)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Color.black.opacity(0.55),
                                        in: Capsule())
                            .padding(6)
                        }
                    }
                    .overlay {
                        // 同安卓：当前曲封面 2pt 主色边框
                        if isCurrent {
                            RoundedRectangle(cornerRadius: 14,
                                             style: .continuous)
                                .stroke(pal.accent, lineWidth: 2)
                        }
                    }
                VStack(alignment: .leading, spacing: 1) {
                    Text(displayTitle(song))
                        .font(.system(size: 13,
                                      weight: isCurrent
                                          ? .semibold : .medium))
                        .foregroundStyle(pal.text)
                        .keyText(minScale: 0.85)
                    // 同安卓副题：续播位置 · 时长，否则
                    // 时长 · 通道 · 音符（song.subtitle）
                    Text(!isCurrent && resumeAt > 0
                         ? "续播 \(formatTime(resumeAt)) · "
                             + formatTime(song.duration)
                         : song.subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(pal.secondary)
                        .keyText(minScale: 0.85)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleButtonStyle())
        .modifier(StaggerIn(index: staggerIndex,
                            reduceMotion: reduceMotion))
        .contextMenu { songMenu(song) }
        .accessibilityLabel(
            "\(displayTitle(song))，\(formatTime(song.duration))"
            + (memory.isFavorite(song.id) ? "，已收藏" : ""))
    }

    // MARK: - 列表（承接滑动收藏/删除，与墙同底）

    private var songList: some View {
        List {
            header
                .listRowInsets(EdgeInsets(top: 2, leading: 0,
                                          bottom: 6, trailing: 0))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            if filtered.isEmpty {
                filteredEmptyState
                    .frame(maxWidth: .infinity)
                    .padding(.top, 24)
                    .listRowInsets(EdgeInsets(top: 0, leading: 12,
                                              bottom: 0, trailing: 12))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
            ForEach(Array(filtered.enumerated()),
                    id: \.element.id) { index, song in
                songRow(song, staggerIndex: index)
                    .listRowInsets(EdgeInsets(top: 5, leading: 12,
                                              bottom: 5, trailing: 12))
                    .listRowBackground(Color.clear)
                    .listRowSeparatorTint(pal.border)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.interactively)
    }

    private func songRow(_ song: Song, staggerIndex: Int = 0) -> some View {
        let isCurrent = engine.currentSong?.id == song.id
        let resumeAt = memory.resumePosition(id: song.id,
                                             duration: song.duration)
        return Button {
            engine.load(song: song, autoplay: true)
        } label: {
            HStack(spacing: 10) {
                SongCoverView(songID: song.id, pal: pal,
                              cornerRadius: 10)
                    .frame(width: 46, height: 46)
                    .overlay(alignment: .topTrailing) {
                        if isCurrent {
                            Circle().fill(pal.green)
                                .frame(width: 7, height: 7)
                                .overlay(Circle().stroke(
                                    pal.windowBG, lineWidth: 1.5))
                                .offset(x: 2, y: -2)
                        }
                    }
                VStack(alignment: .leading, spacing: 2) {
                    Text(displayTitle(song))
                        .font(.system(size: 14,
                                      weight: isCurrent
                                          ? .semibold : .regular))
                        .foregroundStyle(pal.text)
                        .keyText(minScale: 0.85)
                    Text(song.subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(pal.secondary)
                        .keyText(minScale: 0.85)
                    if resumeAt > 0, !isCurrent {
                        Text("断点续播 \(formatTime(resumeAt))")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(pal.secondary)
                    }
                }
                Spacer(minLength: 0)
                if memory.isFavorite(song.id) {
                    Image(systemName: "star.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(pal.accent)
                        .accessibilityLabel("已收藏")
                }
                if isCurrent {
                    Text(engine.isPlaying ? "播放中" : "已打开")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(pal.secondary)
                        .keyText().fixedSize()
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .modifier(StaggerIn(index: staggerIndex,
                            reduceMotion: reduceMotion))
        // 左侧滑出收藏、右侧滑出删除（swipeActions leading/trailing）
        .swipeActions(edge: .leading) {
            Button {
                memory.toggleFavorite(song.id)
            } label: {
                Label(memory.isFavorite(song.id)
                      ? "取消收藏" : "收藏",
                      systemImage: memory.isFavorite(song.id)
                          ? "star.slash" : "star.fill")
            }
            .tint(Color.gray)
        }
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) {
                deleteSong(song)
            } label: {
                Label("删除", systemImage: "trash")
            }
        }
        .contextMenu { songMenu(song) }
    }

    // MARK: - 长按菜单 / 删除 / 重命名

    @ViewBuilder
    private func songMenu(_ song: Song) -> some View {
        Button {
            engine.load(song: song, autoplay: true)
        } label: { Label("播放", systemImage: "play") }
        Button {
            startRename(song)
        } label: { Label("重命名", systemImage: "pencil") }
        Button {
            memory.toggleFavorite(song.id)
        } label: {
            Label(memory.isFavorite(song.id) ? "取消收藏" : "收藏",
                  systemImage: memory.isFavorite(song.id)
                      ? "star.slash" : "star")
        }
        Button(role: .destructive) {
            deleteSong(song)
        } label: { Label("删除", systemImage: "trash") }
    }

    private func deleteSong(_ song: Song) {
        if engine.currentSong?.id == song.id {
            engine.stopAndClear()
        }
        // 别名保留：曲目进回收站后恢复，别名跟着回来
        library.delete(song: song)
    }

    private var renamePresented: Binding<Bool> {
        Binding(get: { renameTarget != nil },
                set: { if !$0 { renameTarget = nil } })
    }

    private var renamePlaceholder: String {
        guard let target = renameTarget else { return "曲名" }
        return displayTitle(target)
    }

    private var renameMessage: String {
        if let target = renameTarget,
           LibraryNaming.isHashName(target.title),
           aliases[target.id] == nil {
            return "原文件名是哈希名，起个名字方便找。"
                + "别名只保存在本机，不改动文件。"
        }
        return "别名只保存在本机，不改动文件；清空后保存可恢复原名。"
    }

    private func startRename(_ song: Song) {
        renameText = aliases[song.id]
            ?? (LibraryNaming.isHashName(song.title) ? "" : song.title)
        renameTarget = song
    }

    private func saveRename() {
        guard let target = renameTarget else { return }
        let trimmed = renameText.trimmingCharacters(
            in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == target.title {
            aliases.removeValue(forKey: target.id)
        } else {
            aliases[target.id] = trimmed
        }
        LibraryNaming.saveAliases(aliases)
        renameTarget = nil
    }

    // MARK: - 空状态

    @ViewBuilder
    private var filteredEmptyState: some View {
        if !search.trimmingCharacters(
            in: .whitespacesAndNewlines).isEmpty {
            VStack(spacing: 10) {
                emptyState(icon: "magnifyingglass",
                           title: "没有匹配的曲目",
                           message: "没有找到「\(search)」")
                Button("清除搜索") { search = "" }
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(pal.text)
                    .padding(.horizontal, 14).frame(height: 32)
                    .background(pal.glassFill, in: Capsule())
                    .overlay(Capsule().stroke(pal.border,
                                              lineWidth: 1))
                    .buttonStyle(PressScaleButtonStyle())
            }
        } else if filter == .favorites {
            VStack(spacing: 10) {
                emptyState(icon: "star",
                           title: "还没有收藏",
                           message: "长按曲目，或在列表里滑动曲目收藏")
                Button("看全部曲目") {
                    filter = .all
                    ui.libraryFavoritesOnly = false
                }
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(pal.text)
                .padding(.horizontal, 14).frame(height: 32)
                .background(pal.glassFill, in: Capsule())
                .overlay(Capsule().stroke(pal.border, lineWidth: 1))
                .buttonStyle(PressScaleButtonStyle())
            }
        } else if filter == .recent {
            VStack(spacing: 10) {
                emptyState(icon: "clock.arrow.circlepath",
                           title: "还没有最近播放",
                           message: "播放一首曲目后会出现在这里")
                Button("看全部曲目") { filter = .all }
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(pal.text)
                    .padding(.horizontal, 14).frame(height: 32)
                    .background(pal.glassFill, in: Capsule())
                    .overlay(Capsule().stroke(pal.border, lineWidth: 1))
                    .buttonStyle(PressScaleButtonStyle())
            }
        } else {
            emptyState(icon: "music.note.list",
                       title: "曲库为空",
                       message: "点右上角 + 导入 MIDI")
        }
    }

    private func emptyState(icon: String, title: String,
                            message: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 30, weight: .light))
                .foregroundStyle(pal.faint)
            Text(title)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(pal.text)
            Text(message)
                .font(.system(size: 12))
                .foregroundStyle(pal.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, 24).padding(.vertical, 16)
        .frame(maxWidth: .infinity)
    }
}

/// 曲库逐项入场（v2.0.5）：前 12 行依次淡入上移，之后直接显示
/// （防长列表滚动时每行都播动画）；减弱动态效果时不播。
private struct StaggerIn: ViewModifier {
    let index: Int
    let reduceMotion: Bool
    @State private var shown = false
    func body(content: Content) -> some View {
        content
            .opacity(shown || reduceMotion || index >= 12 ? 1 : 0)
            .offset(y: shown || reduceMotion || index >= 12 ? 0 : 10)
            .onAppear {
                guard !reduceMotion, index < 12, !shown else { return }
                withAnimation(.easeOut(duration: 0.3)
                    .delay(0.26 + Double(index) * 0.035)) {
                    shown = true
                }
            }
    }
}

// MARK: - 设置

struct SettingsView: View {
    var body: some View { Win11SettingsView() }
}

// MARK: - 帮助

struct HelpView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("底部悬浮胶囊切换音轨/钢琴卷帘/混音台/曲库/MC 工坊/设置，五线谱与音色在右上角菜单，走带常驻底部导航上方。")
                    Text("使用说明在右上角菜单，模块可在设置-模块里隐藏/恢复。")
                    Text("竖屏/横屏/iPad 都是同一单页布局，背景为动态极光，可在设置-外观调模糊与动画。")
                } header: { ModuleHeader(number: "01", title: "窗口操作", pal: Palette(isDark: scheme == .dark)) }
                Section {
                    Text("音轨区：点按任意位置跳转进度；左右滑动滚动时间轴快速预览；双指捏合缩放轨道显示长度；长按后拖动移动音轨顺序；长按松手（未拖动）打开音轨菜单（音量/静音/独奏/移调/音色/恢复默认音量）。卷帘点按跳转，五线谱点音符跳转；卷帘左侧琴键点按试听，音符颜色为力度蓝→红。")
                    Text("每轨 M 静音 / S 独奏 / 音量滑杆 / 电平表，音量单独按轨调节、实时生效；混音台可调 Pan 声像与推子；移调 ±12（鼓不移）；走带 A/B 点设 AB 循环（灰色循环区）。")
                    Text("循环三态：列表 / 单曲 / 随机。后台播放与锁屏、控制中心控制可用。")
                } header: { ModuleHeader(number: "02", title: "播放", pal: Palette(isDark: scheme == .dark)) }
                Section {
                    Text("音符块：自研合成，按 GM 分组映射。真实乐器：SF2 音色库（TimGM6mb 随包，GeneralUser GS / FluidR3 Mono 按需下载，可导入自定义 .sf2，SF3/DLS 不支持）。音色窗口可一键预设整曲换全局，也可给每轨单独指定音色，同时最多加载 3 套音色库。")
                } header: { ModuleHeader(number: "03", title: "音色", pal: Palette(isDark: scheme == .dark)) }
                Section {
                Text("把曲库 MIDI 导出为国际版 .mcworld / 网易版平坦地图 zip / .mcstructure；选中曲即当前播放曲时，混音台静音/独奏/音量/移调带入导出。导出记录在工坊页底部。")
            } header: { ModuleHeader(number: "04", title: "MC 工坊", pal: Palette(isDark: scheme == .dark)) }
            Section {
                    Text("空格 播放/暂停 · ←/→ 快退/快进 5 秒 · ↑/↓ 上一首/下一首")
                } header: { ModuleHeader(number: "05", title: "快捷键（外接键盘）", pal: Palette(isDark: scheme == .dark)) }
            }
            .scrollContentBackground(scheme == .dark ? .hidden : .automatic)
            .background(scheme == .dark
                        ? Palette(isDark: true).windowBG : Color.clear)
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("使用说明")
            .toolbarColorScheme(scheme, for: .navigationBar)
            .toolbar {
                Button("完成") { dismiss() }
            }
        }
    }
}
