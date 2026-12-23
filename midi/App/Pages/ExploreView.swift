import SwiftUI

/// 工坊状态外环筛选：按导出记录文件名匹配曲名（最佳努力，
/// 记录只存导出文件名，见 ExportRecordStore）。
enum WorkshopStateFilter: String, CaseIterable {
    case all, exported, pending
    var label: String {
        switch self {
        case .all: return "全部状态"
        case .exported: return "已导出"
        case .pending: return "未导出"
        }
    }
}

/// Phase 2 曲库首页（2ONE 画廊）：顶栏大标题+双联玻璃胶囊
/// （收藏/排序）+音色圆钮；中部 80% 宽修长大卡轮播或列表
/// 二选一不堆叠；底部双层弧转盘固定锚定，空态不跳变。
/// 搜索已收归 Tab 3，本页无搜索框、无封面墙网格。
/// 大卡/缩略图全面走 MidiCoverArtEngine（CoverArtView），
/// 当前居中卡 palette 上报 AmbientPaletteStore 驱动环境光。
struct ExploreView: View {
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var engine: PlayerEngine
    @EnvironmentObject private var ui: UIState
    @EnvironmentObject private var memory: PlaybackMemory
    @EnvironmentObject private var soundFonts: SoundFontStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var filter: LibraryFilter = .all
    @State private var workshopFilter: WorkshopStateFilter = .all
    @AppStorage("librarySort") private var sortRaw =
        LibrarySort.added.rawValue
    @AppStorage("exploreViewMode") private var viewModeRaw =
        LibraryViewMode.wall.rawValue
    @State private var aliases: [String: String] =
        LibraryNaming.loadAliases()
    @State private var heroID: String?
    @State private var palettes: [String: CoverPalette] = [:]
    @State private var renameTarget: Song?
    @State private var renameText = ""
    @State private var exportedNames: [String] = []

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

    private func isExported(_ song: Song) -> Bool {
        let title = displayTitle(song)
        return exportedNames.contains {
            $0.localizedCaseInsensitiveContains(title)
                || $0.localizedCaseInsensitiveContains(song.title)
        }
    }

    private var filtered: [Song] {
        var result = baseSongs
        switch workshopFilter {
        case .all: break
        case .exported: result = result.filter { isExported($0) }
        case .pending: result = result.filter { !isExported($0) }
        }
        if filter != .recent {
            switch sort {
            case .added: break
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

    var body: some View {
        VStack(spacing: 0) {
            topBar
                .padding(.horizontal, DesignTokens.margin)
                .padding(.top, 12)
                .padding(.bottom, 6)
            // 中部主视觉区高度弹性，空态原地替换不挤转盘
            middle
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            ArcDial(
                innerIndex: innerBinding,
                outerIndex: outerBinding,
                innerItems: LibraryFilter.allCases.map(\.label),
                outerItems: WorkshopStateFilter.allCases.map(\.label))
                .padding(.bottom, 2)
        }
        .alert("重命名", isPresented: renamePresented) {
            TextField("曲名", text: $renameText)
                .autocorrectionDisabled()
            Button("取消", role: .cancel) { renameTarget = nil }
            Button("保存") { saveRename() }
        } message: {
            Text("别名只保存在本机，不改动文件；清空后保存可恢复原名。")
        }
        .onAppear {
            exportedNames = ExportRecordStore.load().map(\.fileName)
            if ui.libraryFavoritesOnly { filter = .favorites }
            syncHero()
            reportAmbient()
        }
        .onDisappear {
            // 离开曲库页：环境光回落低干扰暗底，不闪烁
            AmbientPaletteStore.shared.clearExplore()
        }
        .onChange(of: ui.libraryFavoritesOnly) { _, only in
            if only {
                filter = .favorites
            } else if filter == .favorites {
                filter = .all
            }
        }
        .onChange(of: filtered.map(\.id)) { _, _ in
            syncHero()
            reportAmbient()
        }
        .onChange(of: heroID) { _, _ in reportAmbient() }
    }

    // MARK: - 转盘绑定

    private var innerBinding: Binding<Int> {
        Binding(
            get: {
                LibraryFilter.allCases.firstIndex(of: filter) ?? 0
            },
            set: { index in
                guard LibraryFilter.allCases.indices
                    .contains(index) else { return }
                let item = LibraryFilter.allCases[index]
                filter = item
                ui.libraryFavoritesOnly = item == .favorites
            })
    }

    private var outerBinding: Binding<Int> {
        Binding(
            get: {
                WorkshopStateFilter.allCases
                    .firstIndex(of: workshopFilter) ?? 0
            },
            set: { index in
                guard WorkshopStateFilter.allCases.indices
                    .contains(index) else { return }
                workshopFilter = WorkshopStateFilter.allCases[index]
            })
    }

    // MARK: - 顶栏

    private var topBar: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text("曲库")
                    .font(DesignTokens.titleFont(34))
                    .foregroundStyle(.white)
                Text(countText)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(0.5))
            }
            Spacer(minLength: 0)
            dualCapsule
            timbreButton
        }
    }

    private var countText: String {
        "\(filtered.count) 首 · \(filter.label)"
    }

    /// 双联玻璃胶囊：收藏筛选 + 排序（含画廊/列表切换）
    private var dualCapsule: some View {
        HStack(spacing: 0) {
            Button {
                let toFavorites = filter != .favorites
                filter = toFavorites ? .favorites : .all
                ui.libraryFavoritesOnly = toFavorites
            } label: {
                Image(systemName: filter == .favorites
                      ? "star.fill" : "star")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(filter == .favorites
                                     ? Color.yellow : Color.white)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(filter == .favorites
                                ? "取消收藏筛选" : "只看收藏")
            Rectangle().fill(Color.white.opacity(0.18))
                .frame(width: 0.5, height: 22)
            sortMenu
        }
        .liquidGlassSurface(in: Capsule(), interactive: true)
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
            Divider()
            Button {
                viewModeRaw = (viewMode == .wall
                               ? LibraryViewMode.list
                               : LibraryViewMode.wall).rawValue
            } label: {
                Label(viewMode == .wall ? "列表视图" : "画廊视图",
                      systemImage: viewMode == .wall
                          ? "list.bullet" : "rectangle.stack")
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "arrow.up.arrow.down")
                    .font(.system(size: 12, weight: .semibold))
                Text(sort.label)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .frame(height: 44)
            .contentShape(Capsule())
        }
        .accessibilityLabel("排序，当前\(sort.label)")
    }

    /// 独立圆钮：快捷切音色（音符盒 ⇄ 真实乐器）
    private var timbreButton: some View {
        Button { toggleTimbre() } label: {
            Image(systemName: engine.soundMode == .noteBlock
                  ? "cube.box" : "pianokeys")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .liquidGlassSurface(in: Circle(), interactive: true)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(timbreLabel)
    }

    private var timbreLabel: String {
        engine.soundMode == .noteBlock
            ? "当前音符盒音色，点按切真实乐器"
            : "当前真实乐器音色，点按切音符盒"
    }

    private func toggleTimbre() {
        if engine.soundMode == .noteBlock {
            // 选中库未下载时不切（同 SoundFontView 口径）
            guard !soundFonts.needsDownload(
                id: soundFonts.selectedID) else { return }
            engine.applyGlobalTimbre(soundFonts.selectedID,
                                    store: soundFonts)
        } else {
            engine.applyGlobalTimbre(
                PlayerEngine.noteBlockTimbreID, store: soundFonts)
        }
    }

    // MARK: - 中部主视觉

    @ViewBuilder
    private var middle: some View {
        if library.songs.isEmpty {
            emptyCard(icon: "music.note.list", title: "曲库为空",
                      message: "导入 MIDI 后，封面画廊会出现在这里",
                      actionTitle: "导入 MIDI") {
                ui.requestImport(.midi)
            }
        } else if filtered.isEmpty {
            emptyCard(icon: emptyIcon, title: emptyTitle,
                      message: emptyMessage,
                      actionTitle: "看全部曲目") {
                filter = .all
                workshopFilter = .all
                ui.libraryFavoritesOnly = false
            }
        } else if viewMode == .wall {
            carousel
        } else {
            songList
        }
    }

    private var emptyIcon: String {
        filter == .favorites ? "star" : "clock.arrow.circlepath"
    }
    private var emptyTitle: String {
        if filter == .favorites { return "还没有收藏" }
        if filter == .recent { return "还没有最近播放" }
        return "这个状态下没有曲目"
    }
    private var emptyMessage: String {
        if filter == .favorites {
            return "点大卡右上角菜单，或在列表里滑动收藏"
        }
        if filter == .recent { return "播放一首曲目后会出现在这里" }
        return "换个工坊状态，或先去工坊导出一首"
    }

    private func emptyCard(icon: String, title: String,
                           message: String, actionTitle: String,
                           action: @escaping () -> Void) -> some View {
        VStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(.white.opacity(0.55))
            Text(title)
                .font(DesignTokens.headingFont(20))
                .foregroundStyle(.white)
            Text(message)
                .font(.system(size: 13))
                .foregroundStyle(.white.opacity(0.55))
                .multilineTextAlignment(.center)
            Button(action: action) {
                Text(actionTitle)
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 20)
                    .frame(height: 42)
                    .background(Capsule().fill(.white))
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .padding(.top, 4)
        }
        .padding(28)
        .frame(maxWidth: 340)
        .liquidGlassSurface(
            in: RoundedRectangle(
                cornerRadius: DesignTokens.largeCardRadius,
                style: .continuous))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, DesignTokens.margin)
    }

    // MARK: - 大卡轮播

    private var carousel: some View {
        GeometryReader { geo in
            let cardWidth = min(420, geo.size.width * 0.80)
            let cardHeight = min(geo.size.height - 8,
                                 cardWidth * 1.34)
            ScrollView(.horizontal) {
                LazyHStack(spacing: 14) {
                    ForEach(filtered) { song in
                        heroCard(song)
                            .frame(width: cardWidth,
                                   height: cardHeight)
                            .scrollTransition(
                                .interactive, axis: .horizontal
                            ) { content, phase in
                                content
                                    .scaleEffect(
                                        1 - abs(phase.value) * 0.05)
                                    .opacity(
                                        1 - abs(phase.value) * 0.30)
                            }
                    }
                }
                .scrollTargetLayout()
            }
            .contentMargins(
                .horizontal,
                max(DesignTokens.margin,
                    (geo.size.width - cardWidth) / 2),
                for: .scrollContent)
            .scrollTargetBehavior(.viewAligned)
            .scrollPosition(id: $heroID)
            .scrollIndicators(.hidden)
        }
    }

    private func heroCard(_ song: Song) -> some View {
        let isCurrent = engine.currentSong?.id == song.id
        let melt = palettes[song.id]?.cardBottomMeltColor
            ?? CoverPalette.fallback.cardBottomMeltColor
        return ZStack(alignment: .bottomLeading) {
            // 点按手势只挂封面层：与播放键/菜单互不叠加，
            // 长按仍走 CoverArtView 的模板/相册 contextMenu
            CoverArtView(song: song) { palette in
                receivePalette(palette, for: song.id)
            }
            .contentShape(Rectangle())
            .onTapGesture { playOrToggle(song) }
            // 上艺术图无缝融进下部暗色卡底
            LinearGradient(
                colors: [.clear, melt.opacity(0.72),
                         melt.opacity(0.97)],
                startPoint: UnitPoint(x: 0.5, y: 0.48),
                endPoint: .bottom)
                .allowsHitTesting(false)
            cardInfo(song, isCurrent: isCurrent)
            cardMenu(song)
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
        .shadow(color: .black.opacity(0.45), radius: 24, y: 12)
        .contentShape(RoundedRectangle(
            cornerRadius: DesignTokens.largeCardRadius,
            style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(cardAccessibility(song,
                                              isCurrent: isCurrent))
    }

    private func cardInfo(_ song: Song, isCurrent: Bool) -> some View {
        HStack(alignment: .bottom, spacing: 12) {
            VStack(alignment: .leading, spacing: 7) {
                Text(displayTitle(song))
                    .font(DesignTokens.titleFont(29))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .minimumScaleFactor(0.65)
                HStack(spacing: 6) {
                    tagChip("MIDI")
                    tagChip(formatTime(song.duration))
                    tagChip(channelText(song))
                    if memory.isFavorite(song.id) {
                        Image(systemName: "star.fill")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.yellow)
                    }
                    if isCurrent {
                        tagChip(engine.isPlaying ? "播放中" : "已打开")
                    }
                }
            }
            Spacer(minLength: 0)
            WhiteCircleButton(
                systemImage: isCurrent && engine.isPlaying
                    ? "pause.fill" : "play.fill",
                size: 58) {
                playOrToggle(song)
            }
            .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
            .accessibilityLabel(playLabel(song, isCurrent: isCurrent))
        }
        .padding(20)
    }

    private func channelText(_ song: Song) -> String {
        "\(song.channelCount) 通道"
    }

    private func playLabel(_ song: Song, isCurrent: Bool) -> String {
        if isCurrent && engine.isPlaying {
            return "暂停 \(displayTitle(song))"
        }
        return "播放 \(displayTitle(song))"
    }

    private func cardAccessibility(_ song: Song,
                                   isCurrent: Bool) -> String {
        "\(displayTitle(song))，\(formatTime(song.duration))"
    }

    private func tagChip(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .bold))
            .foregroundStyle(.white)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(.white.opacity(0.22),
                        in: RoundedRectangle(cornerRadius: 6))
            .lineLimit(1)
    }

    private func cardMenu(_ song: Song) -> some View {
        VStack {
            HStack {
                Spacer()
                Menu {
                    songMenuItems(song)
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 38, height: 38)
                        .liquidGlassSurface(in: Circle(),
                                            interactive: true)
                        .contentShape(Circle())
                }
                .accessibilityLabel("曲目菜单")
            }
            Spacer()
        }
        .padding(14)
    }

    @ViewBuilder
    private func songMenuItems(_ song: Song) -> some View {
        Button {
            engine.load(song: song, autoplay: true)
        } label: { Label("播放", systemImage: "play") }
        Button {
            renameText = aliases[song.id]
                ?? (LibraryNaming.isHashName(song.title)
                    ? "" : song.title)
            renameTarget = song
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

    private func playOrToggle(_ song: Song) {
        if engine.currentSong?.id == song.id {
            engine.togglePlay()
        } else {
            engine.load(song: song, autoplay: true)
        }
    }

    private func deleteSong(_ song: Song) {
        if engine.currentSong?.id == song.id {
            engine.stopAndClear()
        }
        library.delete(song: song)
    }

    // MARK: - 列表模式（与画廊二选一，顶栏胶囊切换）

    private var songList: some View {
        List {
            ForEach(filtered) { song in
                listRow(song)
                    .listRowInsets(EdgeInsets(
                        top: 5, leading: DesignTokens.margin,
                        bottom: 5, trailing: DesignTokens.margin))
                    .listRowBackground(Color.clear)
                    .listRowSeparatorTint(.white.opacity(0.12))
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
    }

    private func listRow(_ song: Song) -> some View {
        let isCurrent = engine.currentSong?.id == song.id
        return Button {
            playOrToggle(song)
        } label: {
            HStack(spacing: 12) {
                CoverArtView(song: song, onPalette: { palette in
                    receivePalette(palette, for: song.id)
                }, menuEnabled: false)
                .frame(width: 54, height: 54)
                .clipShape(RoundedRectangle(cornerRadius: 14,
                                            style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(displayTitle(song))
                        .font(.system(size: 15,
                                      weight: isCurrent
                                          ? .bold : .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(song.subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.5))
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                if memory.isFavorite(song.id) {
                    Image(systemName: "star.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.yellow)
                }
                if isCurrent {
                    Image(systemName: engine.isPlaying
                          ? "waveform" : "play.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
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
        .contextMenu { songMenuItems(song) }
    }

    // MARK: - 环境光上报 / hero 同步

    private func syncHero() {
        let ids = filtered.map(\.id)
        if let heroID, ids.contains(heroID) { return }
        heroID = engine.currentSong.flatMap { current in
            ids.contains(current.id) ? current.id : nil
        } ?? ids.first
    }

    private func receivePalette(_ palette: CoverPalette,
                                for songID: String) {
        // 邻卡 palette 只入缓存，居中卡才驱动环境光
        if palettes[songID] != palette {
            palettes[songID] = palette
        }
        if songID == heroID {
            AmbientPaletteStore.shared.report(palette,
                                              source: songID)
        }
    }

    private func reportAmbient() {
        guard let heroID, let palette = palettes[heroID] else {
            return
        }
        AmbientPaletteStore.shared.report(palette, source: heroID)
    }

    // MARK: - 重命名

    private var renamePresented: Binding<Bool> {
        Binding(get: { renameTarget != nil },
                set: { if !$0 { renameTarget = nil } })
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
}
