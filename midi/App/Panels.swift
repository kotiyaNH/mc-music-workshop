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
        if !search.isEmpty {
            result = result.filter {
                displayTitle($0).localizedCaseInsensitiveContains(search)
                    || $0.title.localizedCaseInsensitiveContains(search)
            }
        }
        switch sort {
        case .added:
            break // 基础序即最近添加（最近筛选下为最近播放序）
        case .name:
            result.sort {
                displayTitle($0).localizedStandardCompare(
                    displayTitle($1)) == .orderedAscending
            }
        case .duration:
            result.sort { $0.duration < $1.duration }
        }
        return result
    }

    /// 继续播放：最近播放的第一首（仍在曲库），
    /// 无记录时退到当前打开的曲目。
    private var continueSong: Song? {
        let byID = Dictionary(uniqueKeysWithValues:
            library.songs.map { ($0.id, $0) })
        if let recent = memory.recentIDs(limit: 50)
            .compactMap({ byID[$0] }).first {
            return recent
        }
        if let current = engine.currentSong {
            return byID[current.id]
        }
        return nil
    }

    var body: some View {
        VStack(spacing: 0) {
            titleRow
                .padding(.horizontal, 12).padding(.top, 10)
                .padding(.bottom, 8)
                .moduleEntrance(0)
            if library.songs.isEmpty {
                emptyState(
                    icon: "music.note.list",
                    title: "曲库为空",
                    message: "点右上角 + 导入 MIDI，曲目会出现在这里")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if viewMode == .wall {
                wallScroll
            } else {
                songList
            }
        }
        // 列表与封面墙同底：都不自带底色，透出窗口底，
        // 行/格子不再有系统黑底断层
        .background(Color.clear)
        .safeAreaInset(edge: .bottom) {
            if !library.songs.isEmpty {
                LibrarySearchCapsule(text: $search, pal: pal)
                    .padding(.horizontal, 12)
                    .padding(.top, 6).padding(.bottom, 10)
            }
        }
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
            // 开始菜单「收藏」磁贴点开时直接落到收藏筛选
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
        HStack(alignment: .top, spacing: 10) {
            WindowBigTitle(title: "曲库", subtitle: "LIBRARY", pal: pal)
            Spacer(minLength: 0)
            Button {
                ui.requestImport(.midi)
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Color.black)
                    .frame(width: 40, height: 40)
                    .background(Color.white, in: Circle())
                    .overlay(Circle().stroke(pal.border, lineWidth: 1))
                    .shadow(color: Color.black.opacity(
                                pal.isDark ? 0.35 : 0.12),
                            radius: 6, y: 2)
                    .contentShape(Circle())
            }
            .buttonStyle(PressScaleButtonStyle())
            .accessibilityLabel("导入 MIDI")
        }
    }

    // MARK: - 头部（继续播放 + 筛选/排序/视图模式）

    @ViewBuilder
    private var header: some View {
        VStack(spacing: 10) {
            if search.isEmpty, let song = continueSong {
                continueCard(song)
            }
            filterRow
        }
    }

    private func continueCard(_ song: Song) -> some View {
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
            if isCurrent {
                return "\(formatTime(engine.position)) / "
                    + formatTime(song.duration)
            }
            if resumeAt > 0 {
                return "断点 \(formatTime(resumeAt)) / "
                    + formatTime(song.duration)
            }
            return formatTime(song.duration)
        }()
        return ContinuePlayingCard(
            song: song, displayTitle: displayTitle(song),
            progress: progress, timeText: timeText,
            isPlaying: isCurrent && engine.isPlaying, pal: pal) {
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
        HStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(LibraryFilter.allCases) { item in
                        LibraryFilterCapsule(
                            title: item.label,
                            selected: filter == item, pal: pal) {
                            filter = item
                            ui.libraryFavoritesOnly =
                                item == .favorites
                        }
                    }
                }
            }
            Spacer(minLength: 0)
            sortMenu
            viewModeButton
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
            .background(pal.glassFill, in: Capsule())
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
                .background(pal.glassFill, in: Circle())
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
                } else {
                    LazyVGrid(
                        columns: [GridItem(
                            .adaptive(minimum: 104, maximum: 168),
                            spacing: 12)],
                        alignment: .leading, spacing: 16) {
                        ForEach(Array(filtered.enumerated()),
                                id: \.element.id) { index, song in
                            coverCell(song, staggerIndex: index)
                        }
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 2).padding(.bottom, 12)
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
                        if memory.isFavorite(song.id) {
                            Image(systemName: "star.fill")
                                .font(.system(size: 10,
                                              weight: .semibold))
                                .foregroundStyle(pal.accent)
                                .frame(width: 22, height: 22)
                                .background(pal.barGlass, in: Circle())
                                .overlay(Circle().stroke(
                                    pal.border, lineWidth: 1))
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
                    .overlay(alignment: .topLeading) {
                        if isCurrent {
                            // 绿只作状态点
                            Circle().fill(pal.green)
                                .frame(width: 8, height: 8)
                                .overlay(Circle().stroke(
                                    pal.windowBG, lineWidth: 1.5))
                                .padding(8)
                        }
                    }
                VStack(alignment: .leading, spacing: 1) {
                    Text(displayTitle(song))
                        .font(.system(size: 13,
                                      weight: isCurrent
                                          ? .semibold : .medium))
                        .foregroundStyle(pal.text)
                        .keyText(minScale: 0.85)
                    Text(isCurrent
                         ? (engine.isPlaying ? "播放中" : "已打开")
                         : resumeAt > 0
                            ? "断点 \(formatTime(resumeAt))"
                            : "\(song.channelCount) 通道 · "
                                + "\(song.noteCount) 音符")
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
                .listRowInsets(EdgeInsets(top: 2, leading: 12,
                                          bottom: 6, trailing: 12))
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
        if !search.isEmpty {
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
            emptyState(icon: "star",
                       title: "还没有收藏",
                       message: "长按曲目，或在列表里滑动曲目收藏")
        } else if filter == .recent {
            emptyState(icon: "clock.arrow.circlepath",
                       title: "还没有最近播放",
                       message: "播放一首曲目后会出现在这里")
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

// MARK: - 音色

struct SoundFontView: View {
    @EnvironmentObject private var engine: PlayerEngine
    @EnvironmentObject private var soundFonts: SoundFontStore
    @EnvironmentObject private var ui: UIState
    @Environment(\.colorScheme) private var scheme

    private var pal: Palette { Palette(isDark: scheme == .dark) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                ModuleCard(number: "01", title: "音色模式", pal: pal,
                           entranceIndex: 0) {
                VStack(alignment: .leading, spacing: 8) {
                    CapsuleTabs(
                        options: SoundMode.allCases.map { ($0, $0.label) },
                        selection: Binding(
                            get: { engine.soundMode },
                            set: { mode in
                                // 选中库未下载时点真实乐器只触发
                                // 下载、不切模式，胶囊自动弹回
                                if mode == .real,
                                   soundFonts.needsDownload(
                                       id: soundFonts.selectedID) {
                                    soundFonts.download(soundFonts.selected)
                                    return
                                }
                                // 与一键预设同一入口：超上限/加载失败
                                // 保持原模式，胶囊自动弹回
                                engine.applyGlobalTimbre(
                                    mode == .noteBlock
                                        ? PlayerEngine.noteBlockTimbreID
                                        : soundFonts.selectedID,
                                    store: soundFonts)
                            }),
                        pal: pal)
                    Text(engine.soundMode == .noteBlock
                         ? "自研合成音符块音色（无游戏采样），按 GM 乐器分组映射 harp/bell/guitar/bass/flute 等，鼓组分 bd/snare/hat。"
                         : "真实乐器：用 SF2 音色库演奏全部 128 种 GM 乐器与鼓组。")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
                }
                ModuleCard(number: "02", title: "SF2 音色库", pal: pal,
                           entranceIndex: 1) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .top, spacing: 8) {
                        Text("TimGM6mb 随包附带，开箱可用；GeneralUser GS / FluidR3 Mono 按需下载，下载后离线可用，可删除释放空间。")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                        Button {
                            ui.requestImport(.soundFont)
                        } label: {
                            Label("导入 sf2", systemImage: "plus")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(pal.onAccent)
                                .padding(.horizontal, 12).frame(height: 30)
                                .background(pal.playGreen, in: Capsule())
                                .contentShape(Capsule())
                        }
                        .buttonStyle(PressScaleButtonStyle())
                        .fixedSize()
                    }
                    ForEach(soundFonts.items) { item in
                        soundFontRow(item)
                    }
                    Text("支持 .sf2；SF3（Ogg 压缩采样）与 DLS 不支持，导入时会明确报错。下载支持断点续传并校验 SHA-256；切换音色库保留播放位置，加载失败自动保持原音色。")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
                }
                presetSection
                channelTimbreSection
            }
            .padding(Layout.page)
            .frame(maxWidth: .infinity, alignment: .leading)
            .animation(.snappy(duration: 0.3),
                       value: soundFonts.items.map(\.id))
            .animation(.easeInOut(duration: 0.2),
                       value: soundFonts.selectedID)
        }
        .scrollDismissesKeyboard(.interactively)
    }

    // MARK: - 02 音色库行（随包 / 按需下载 / 自定义）

    private func soundFontRow(_ item: SoundFontItem) -> some View {
        let state = soundFonts.downloadStates[item.id]
        let needsDownload = item.isDownloadable && !item.isDownloaded
        let isSelected = soundFonts.selectedID == item.id
        return HStack(spacing: 10) {
            Image(systemName: isSelected
                    ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(isSelected ? pal.green : .secondary)
                .contentTransition(.symbolEffect(.replace))
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name).font(.system(size: 14))
                    .lineLimit(2)
                    .minimumScaleFactor(0.85)
                Text(soundFontSubtitle(item, state: state))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                if isSelected, needsDownload {
                    Text("已选为全局，下载前播放回退 TimGM6mb")
                        .font(.system(size: 11))
                        .foregroundStyle(pal.accent)
                }
                if let message = state?.errorMessage {
                    Text(message)
                        .font(.system(size: 11))
                        .foregroundStyle(pal.danger)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 4)
            if needsDownload {
                if state?.isDownloading == true {
                    VStack(alignment: .trailing, spacing: 4) {
                        HStack(spacing: 6) {
                            ProgressView(value: state?.progress ?? 0)
                                .frame(width: 64)
                                .tint(pal.green)
                            Text("\(Int((state?.progress ?? 0) * 100))%")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(pal.secondary)
                                .fixedSize()
                        }
                        Text((state?.progress ?? 0) >= 1
                             ? "校验中…" : "下载中")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                    }
                    Button("取消") {
                        soundFonts.cancelDownload(item)
                    }
                    .buttonStyle(ChipButtonStyle(pal: pal))
                    .fixedSize()
                } else {
                    Button(downloadButtonTitle(item: item, state: state)) {
                        soundFonts.download(item)
                    }
                    .buttonStyle(ChipButtonStyle(pal: pal))
                    .fixedSize()
                    if (state?.progress ?? 0) > 0 {
                        // 清除暂停的下载进度与续传数据
                        Button(role: .destructive) {
                            let wasSelected = isSelected
                            soundFonts.deleteDownloaded(item)
                            engine.handleSoundFontDeleted(
                                item.id, wasGlobalSelected: wasSelected)
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(ChipButtonStyle(pal: pal, danger: true))
                        .fixedSize()
                        .accessibilityLabel("清除下载进度")
                    }
                }
            } else {
                if !isSelected || engine.soundMode != .real {
                    Button("选用") {
                        engine.applyGlobalTimbre(item.id, store: soundFonts)
                    }
                    .buttonStyle(ChipButtonStyle(pal: pal))
                    .fixedSize()
                }
                if item.isDownloaded {
                    Button(role: .destructive) {
                        let wasSelected = isSelected
                        soundFonts.deleteDownloaded(item)
                        engine.handleSoundFontDeleted(
                            item.id, wasGlobalSelected: wasSelected)
                    } label: {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(ChipButtonStyle(pal: pal, danger: true))
                    .fixedSize()
                    .accessibilityLabel("删除下载的音色库")
                } else if !item.isBuiltin {
                    Button(role: .destructive) {
                        let wasSelected = isSelected
                        soundFonts.delete(item)
                        engine.handleSoundFontDeleted(
                            item.id, wasGlobalSelected: wasSelected)
                    } label: {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(ChipButtonStyle(pal: pal, danger: true))
                    .fixedSize()
                    .accessibilityLabel("删除音色库")
                }
            }
        }
        .padding(10)
        .background(isSelected ? pal.greenSoft : pal.panelAlt,
                    in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14)
            .stroke(pal.border, lineWidth: 1))
        .transition(.opacity.combined(with: .move(edge: .top)))
    }

    private func soundFontSubtitle(
        _ item: SoundFontItem, state: SoundFontDownloadState?
    ) -> String {
        if item.bundleResource != nil {
            return "内置 · 随包附带"
        }
        if item.isDownloadable {
            if item.isDownloaded {
                return "已下载 · \(item.sizeText)"
            }
            if state?.isDownloading == true {
                return "按需下载 · \(item.sizeText)"
            }
            if (state?.progress ?? 0) > 0 {
                return "已暂停 \(Int((state?.progress ?? 0) * 100))%"
                    + " · \(item.sizeText)"
            }
            if soundFonts.hasResumeData(for: item) {
                return "已暂停 · \(item.sizeText)"
            }
            return "未下载 · \(item.sizeText)"
        }
        return "自定义 · \(item.sizeText)"
    }

    private func downloadButtonTitle(
        item: SoundFontItem, state: SoundFontDownloadState?
    ) -> String {
        if state?.errorMessage != nil { return "重试" }
        if (state?.progress ?? 0) > 0
            || soundFonts.hasResumeData(for: item) {
            return "继续下载"
        }
        return "下载"
    }

    // MARK: - 03 一键预设（整曲换全局，单独指定轨不动）

    private var presetSection: some View {
        ModuleCard(number: "03", title: "一键预设", pal: pal,
                   entranceIndex: 2) {
        VStack(alignment: .leading, spacing: 8) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 104),
                                         spacing: 8)],
                      alignment: .leading, spacing: 8) {
                presetCapsule(id: PlayerEngine.noteBlockTimbreID,
                              label: "音符盒")
                ForEach(soundFonts.builtinLibraryItems) { item in
                    presetCapsule(
                        id: item.id,
                        label: item.isDownloadable && !item.isDownloaded
                            ? "\(item.shortName) ↓" : item.shortName)
                }
                ForEach(soundFonts.importedItems) { item in
                    presetCapsule(id: item.id, label: item.shortName)
                }
            }
            Text("整曲换全局音色，单独指定过的轨保持不变。"
                 + "同时最多加载 \(PlayerEngine.maxSoundFontCount) 套音色库"
                 + (engine.parsed != nil
                    ? "，当前曲目已加载 \(engine.loadedSoundFontCount())/"
                        + "\(PlayerEngine.maxSoundFontCount) 套。"
                    : "。"))
                .font(.system(size: 11)).foregroundStyle(.secondary)
        }
        }
    }

    private func presetCapsule(id: String, label: String) -> some View {
        let selected = engine.globalTimbreID() == id
        return Button {
            // 未下载库的预设胶囊只触发下载、不切换全局
            if let item = soundFonts.item(forID: id),
               item.isDownloadable, !item.isDownloaded {
                soundFonts.download(item)
            } else {
                engine.applyGlobalTimbre(id, store: soundFonts)
            }
        } label: {
            Text(label)
                .font(.system(size: 12,
                              weight: selected ? .semibold : .regular))
                // 选中白底黑字（浅色靠边框与玻璃底区分）
                .foregroundStyle(selected ? Color.black : pal.text)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .frame(maxWidth: .infinity)
                .frame(minHeight: 30)
                .padding(.horizontal, 8)
                .background(selected ? Color.white : pal.glassFill,
                            in: Capsule())
                .overlay(Capsule().stroke(
                    selected ? pal.borderStrong : pal.border, lineWidth: 1))
                .contentShape(Capsule())
        }
        .buttonStyle(PressScaleButtonStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    // MARK: - 04 每轨音色

    private var channelTimbreSection: some View {
        ModuleCard(number: "04", title: "每轨音色", pal: pal,
                   entranceIndex: 3,
                   trailing: {
                       if !engine.channelTimbres.isEmpty {
                           Button("全部跟随全局") {
                               engine.clearChannelTimbres()
                           }
                           .font(.system(size: 11))
                           .foregroundStyle(pal.secondary)
                           .buttonStyle(.plain)
                       }
                   }) {
        VStack(alignment: .leading, spacing: 6) {
            if let parsed = engine.parsed {
                Text("给单轨单独指定音色，其余轨跟随全局；"
                     + "同时最多加载 \(PlayerEngine.maxSoundFontCount) 套音色库，"
                     + "切歌自动清空指定。")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                ForEach(parsed.channels) { info in
                    channelTimbreRow(info)
                }
            } else {
                Text("还没有打开曲目：先在曲库播放一首，"
                     + "再回来给每轨单独指定音色。")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            }
        }
        }
    }

    private func channelTimbreRow(_ info: MIDIChannelInfo) -> some View {
        let assigned = engine.channelTimbres[info.channel]
        let effective = engine.effectiveTimbre(for: info.channel)
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text("通道 \(info.channel + 1)")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(pal.text)
                Text(info.instrumentName)
                    .font(.system(size: 11))
                    .foregroundStyle(pal.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(minWidth: 76, alignment: .leading)
            TimbreTag(
                text: assigned == nil
                    ? "跟随 · \(soundFonts.timbreLabel(forID: effective))"
                    : soundFonts.timbreLabel(forID: effective),
                pal: pal, assigned: assigned != nil)
            Spacer(minLength: 2)
            Menu {
                Button {
                    engine.setChannelTimbre(info.channel, nil)
                } label: {
                    Label("跟随全局",
                          systemImage: assigned == nil
                              ? "checkmark" : "arrow.triangle.branch")
                }
                Button {
                    engine.setChannelTimbre(
                        info.channel, PlayerEngine.noteBlockTimbreID)
                } label: {
                    Label("音符盒",
                          systemImage: assigned
                              == PlayerEngine.noteBlockTimbreID
                              ? "checkmark" : "cube")
                }
                Divider()
                ForEach(soundFonts.builtinLibraryItems) { item in
                    channelTimbreMenuItem(info.channel, item: item,
                                          assigned: assigned)
                }
                if !soundFonts.importedItems.isEmpty {
                    Divider()
                    ForEach(soundFonts.importedItems) { item in
                        channelTimbreMenuItem(info.channel, item: item,
                                              assigned: assigned)
                    }
                }
            } label: {
                HStack(spacing: 3) {
                    Text(assigned == nil
                         ? "跟随全局"
                         : soundFonts.timbreLabel(forID: assigned ?? ""))
                        .font(.system(size: 11, weight: .medium))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 8, weight: .semibold))
                }
                .foregroundStyle(pal.text)
                .padding(.horizontal, 8)
                .frame(minHeight: 26)
                .background(pal.glassFill, in: Capsule())
                .overlay(Capsule().stroke(pal.border, lineWidth: 1))
                .contentShape(Capsule())
            }
            .accessibilityLabel(
                "通道 \(info.channel + 1) 音色，当前"
                + soundFonts.timbreLabel(forID: effective))
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(assigned != nil ? pal.greenSoft : pal.panelAlt,
                    in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12)
            .stroke(pal.border, lineWidth: 1))
    }

    private func channelTimbreMenuItem(_ channel: Int,
                                       item: SoundFontItem,
                                       assigned: String?) -> some View {
        let needsDownload = item.isDownloadable && !item.isDownloaded
        return Button {
            // 未下载库只触发下载、不指定到该轨
            if needsDownload {
                soundFonts.download(item)
            } else {
                engine.setChannelTimbre(channel, item.id)
            }
        } label: {
            Label(needsDownload
                      ? "\(item.shortName)（未下载，点按下载）"
                      : item.shortName,
                  systemImage: assigned == item.id
                      ? "checkmark"
                      : (needsDownload
                         ? "arrow.down.circle" : "music.note"))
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
                    Text("走带/音轨/钢琴卷帘/五线谱/混音台/曲库/MC 工坊等面板都是窗口：拖标题栏自由移动，拖四边/四角自由缩放，贴左右边缘半屏、贴顶最大化。默认按专业 DAW 平铺，视图菜单可重置布局。")
                    Text("标题栏三键：最小化到任务栏、最大化/还原、关闭窗口（不退出应用，任务栏或开始菜单可重新打开）。手机竖屏混音台默认收起，点任务栏「混音台」展开。")
                    Text("最小化全部窗口在视图菜单；点任务栏或开始菜单恢复窗口。")
                    Text("布局按桌面占比保存，旋转/分屏自动适配；视图菜单或设置可重置布局。手机竖屏为单窗口全屏+底部导航（音轨/卷帘/混音台/曲库/工坊/设置），走带常驻导航上方；横屏恢复多窗口桌面。")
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
                Text("把曲库 MIDI 导出为国际版 .mcworld / 网易版平坦地图 zip / .mcstructure；选中曲即当前播放曲时，混音台静音/独奏/音量/移调带入导出。导出记录在工坊窗口底部，开始菜单「导出记录」直达。")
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
