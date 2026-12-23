import SwiftUI

// MARK: - UI2 曲库（全重写，路3-乙）
//
// OLED 黑底 + 真 Liquid Glass，一屏一层玻璃（顶栏胶囊/圆钮、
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

/// 导出状态（外环维度）：ExportRecordStore 只存导出文件名，
/// 按曲名包含匹配，最佳努力（同旧 ExploreView 口径）。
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

struct UI2ExploreView: View {
    /// 导入回调（空曲库空态动作）；nil 时空态不渲染死按钮。
    var onImport: (() -> Void)? = nil
    /// 音色页回调；nil 时圆钮直接切 engine.soundMode。
    var onOpenSound: (() -> Void)? = nil

    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var engine: PlayerEngine
    @ObservedObject private var memory = PlaybackMemory.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var filter: UI2ExploreFilter = .all
    @State private var exportFilter: UI2ExploreExportFilter = .all
    @AppStorage("ui2ExploreSort") private var sortRaw =
        UI2ExploreSort.name.rawValue
    @AppStorage("ui2ExploreViewMode") private var viewModeRaw =
        UI2ExploreViewMode.gallery.rawValue
    @State private var heroID: String?
    @State private var palettes: [String: CoverPalette] = [:]
    @State private var renameTarget: Song?
    @State private var renameText = ""
    @State private var exportedNames: [String] = []

    private var sort: UI2ExploreSort {
        UI2ExploreSort(rawValue: sortRaw) ?? .name
    }
    private var viewMode: UI2ExploreViewMode {
        UI2ExploreViewMode(rawValue: viewModeRaw) ?? .gallery
    }

    private func displayTitle(_ song: Song) -> String {
        SongTitleFormatter.title(for: song, in: library.songs)
    }

    // MARK: - 数据管线

    private var baseSongs: [Song] {
        switch filter {
        case .all:
            return library.songs
        case .favorites:
            return library.songs.filter { memory.isFavorite($0.id) }
        case .recent:
            return library.songs
                .filter { memory.lastPlayed[$0.id] != nil }
                .sorted { recency($0) > recency($1) }
        }
    }

    private func recency(_ song: Song) -> Double {
        memory.lastPlayed[song.id] ?? -1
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
        switch exportFilter {
        case .all: break
        case .exported: result = result.filter { isExported($0) }
        case .pending: result = result.filter { !isExported($0) }
        }
        // 最近筛选恒按最近播放序，排序项不打乱它（同旧口径）
        guard filter != .recent else { return result }
        switch sort {
        case .name:
            result.sort {
                displayTitle($0).localizedStandardCompare(
                    displayTitle($1)) == .orderedAscending
            }
        case .duration:
            result.sort { $0.duration > $1.duration }
        case .recent:
            result.sort {
                if recency($0) != recency($1) {
                    return recency($0) > recency($1)
                }
                return displayTitle($0)
                    .localizedStandardCompare(displayTitle($1))
                    == .orderedAscending
            }
        }
        return result
    }

    // MARK: - 主体

    var body: some View {
        VStack(spacing: 0) {
            topBar
                .padding(.horizontal, DesignTokens.margin)
                .padding(.top, 12)
                .padding(.bottom, 6)
            // 中部高度弹性：空态原地替换，绝不挤动转盘
            middle
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            statusCapsules
                .padding(.top, 8)
            arcDial
                .padding(.bottom, 2)
        }
        // 不铺自有底色：OLED 黑 + 环境光由 Shell UI2Backdrop 承接
        .alert("重命名", isPresented: renamePresented) {
            TextField("曲名", text: $renameText)
                .autocorrectionDisabled()
            Button("取消", role: .cancel) { renameTarget = nil }
            Button("保存") { saveRename() }
        } message: {
            Text("将重命名曲目文件，收藏与最近播放随之迁移。")
        }
        .onAppear {
            exportedNames = ExportRecordStore.load().map(\.fileName)
            syncHero()
            reportAmbient()
        }
        .onDisappear {
            UI2AmbientStore.shared.clearExplore()
        }
        .onChange(of: filtered.map(\.id)) { _, _ in
            syncHero()
            reportAmbient()
        }
        .onChange(of: heroID) { _, _ in reportAmbient() }
    }
}

// MARK: - 顶栏

extension UI2ExploreView {
    private var topBar: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text("曲库")
                    .font(DesignTokens.titleFont(34))
                    .foregroundStyle(.white)
                Text("\(filtered.count) 首 · \(filter.label)")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(0.55))
            }
            Spacer(minLength: 0)
            dualCapsule
            timbreButton
        }
    }

    /// 双联玻璃胶囊：收藏筛选星 + 排序 Menu（含画廊⇄列表）。
    private var dualCapsule: some View {
        HStack(spacing: 0) {
            Button {
                withAnimation(reduceMotion ? nil
                              : .snappy(duration: 0.25)) {
                    filter = filter == .favorites ? .all : .favorites
                }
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
                ForEach(UI2ExploreSort.allCases) { item in
                    Text(item.label).tag(item)
                }
            }
            Divider()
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

    /// 独立圆钮：快捷切音色。图标恒 waveform（不与工坊 cube
    /// 撞、不随状态变形）；有 onOpenSound 走回调，否则直接
    /// 切 engine.soundMode（setSoundMode 做未下载库回退校验）。
    private var timbreButton: some View {
        Button { tapTimbre() } label: {
            Image(systemName: "waveform")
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
                                ? .real : .noteBlock)
        }
    }
}

// MARK: - 中部：空态 / 画廊 / 列表

extension UI2ExploreView {
    @ViewBuilder
    private var middle: some View {
        if library.songs.isEmpty {
            emptyCard(icon: "music.note.list", title: "曲库为空",
                      message: "导入 MIDI 后，封面画廊会出现在这里",
                      actionTitle: onImport == nil ? nil : "导入 MIDI",
                      action: { onImport?() })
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
            songList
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
            return "点大卡右上角菜单，或在列表里滑动收藏"
        case .recent:
            return "播放一首曲目后会出现在这里"
        case .all:
            return "换个导出状态，或先去工坊导出一首"
        }
    }

    /// 极简空卡：原地居中，转盘不动；白胶囊动作。
    private func emptyCard(icon: String, title: String,
                           message: String, actionTitle: String?,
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
            if let actionTitle {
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
}

// MARK: - 大卡轮播

extension UI2ExploreView {
    /// 80% 宽（上限 420）修长大卡，viewAligned 露边，
    /// 邻卡微缩至 0.95、淡至 0.7。
    private var carousel: some View {
        GeometryReader { geo in
            let cardWidth = min(420, geo.size.width * 0.80)
            let cardHeight = min(max(geo.size.height - 8, 240),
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
            // 点按只挂封面层：与播放键/菜单互不叠加不双触发，
            // 长按走 CoverArtView 自带 contextMenu 切模板
            CoverArtView(song: song) { palette in
                receivePalette(palette, for: song.id)
            }
            .contentShape(Rectangle())
            .onTapGesture { playOrToggle(song) }
            cardBottomShade(melt: melt)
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
        .accessibilityElement(children: .contain)
        .accessibilityLabel(
            "\(displayTitle(song))，\(formatTime(song.duration))")
    }

    /// 融底：melt 渐变 + 文字区 ≥54% 黑遮罩，
    /// 保证白字对比度 ≥4.5:1（亮封面也不翻车）。
    private func cardBottomShade(melt: Color) -> some View {
        ZStack {
            LinearGradient(
                colors: [.clear, melt.opacity(0.72),
                         melt.opacity(0.97)],
                startPoint: UnitPoint(x: 0.5, y: 0.48),
                endPoint: .bottom)
            LinearGradient(
                colors: [.clear, .black.opacity(0.54),
                         .black.opacity(0.72)],
                startPoint: UnitPoint(x: 0.5, y: 0.55),
                endPoint: .bottom)
        }
        .allowsHitTesting(false)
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
                    tagChip("\(song.channelCount) 通道")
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
            .accessibilityLabel(
                isCurrent && engine.isPlaying
                    ? "暂停 \(displayTitle(song))"
                    : "播放 \(displayTitle(song))")
        }
        .padding(20)
    }

    private func tagChip(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .bold))
            .foregroundStyle(.white)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(.black.opacity(0.54),
                        in: RoundedRectangle(cornerRadius: 6))
            .lineLimit(1)
    }

    /// 右上玻璃 Menu：播放 / 收藏 / 重命名 / 删除，全接线。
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
                        .background(.black.opacity(0.30), in: Circle())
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
            memory.toggleFavorite(song.id)
        } label: {
            Label(memory.isFavorite(song.id) ? "取消收藏" : "收藏",
                  systemImage: memory.isFavorite(song.id)
                      ? "star.slash" : "star")
        }
        Button {
            renameText = displayTitle(song)
            renameTarget = song
        } label: { Label("重命名", systemImage: "pencil") }
        Button(role: .destructive) {
            deleteSong(song)
        } label: { Label("删除", systemImage: "trash") }
    }

    private func playOrToggle(_ song: Song) {
        if engine.currentSong?.id == song.id {
            if engine.isPlaying { engine.pause() }
            else { engine.play() }
        } else {
            engine.load(song: song, autoplay: true)
        }
    }

    private func deleteSong(_ song: Song) {
        if engine.currentSong?.id == song.id, engine.isPlaying {
            engine.pause()
        }
        library.delete(song: song)
    }
}

// MARK: - 列表模式

extension UI2ExploreView {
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
                        .foregroundStyle(.white.opacity(0.55))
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
}

// MARK: - 状态胶囊行 + 单圈弧形转盘

extension UI2ExploreView {
    /// 外环状态：转盘上方极简小胶囊行（一层玻璃容器）。
    private var statusCapsules: some View {
        HStack(spacing: 2) {
            ForEach(UI2ExploreExportFilter.allCases,
                    id: \.rawValue) { item in
                Button {
                    withAnimation(reduceMotion ? nil
                                  : .snappy(duration: 0.25)) {
                        exportFilter = item
                    }
                } label: {
                    Text(item.label)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(exportFilter == item
                                         ? Color.white
                                         : Color.white.opacity(0.55))
                        .padding(.horizontal, 12)
                        .frame(height: 28)
                        .background {
                            if exportFilter == item {
                                Color.clear.liquidSelectionSlider()
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(exportFilter == item
                                        ? .isSelected : [])
            }
        }
        .padding(3)
        .liquidGlassSurface(in: Capsule(), interactive: true)
        .sensoryFeedback(.selection, trigger: exportFilter)
    }

    /// 单圈弧转盘：全部/收藏/最近等距限位、零叠字。
    /// 选中 14pt 白粗体，未选中 11pt 45% 灰白；刻度线在
    /// 标签行下方独立弧带，不撞字。点按 + 横拨步进 + 触觉。
    private var arcDial: some View {
        GeometryReader { geo in
            let spacing = min(118, geo.size.width / 3.2)
            ZStack {
                dialTicks(spacing: spacing)
                ForEach(Array(UI2ExploreFilter.allCases.enumerated()),
                        id: \.offset) { index, item in
                    dialLabel(item, index: index, spacing: spacing)
                }
            }
            .frame(width: geo.size.width, height: 78)
            .contentShape(Rectangle())
            .gesture(dialDrag)
        }
        .frame(height: 78)
        .sensoryFeedback(.selection, trigger: filter)
    }

    /// 弧面落差：半径 340 的圆弧，中心最高、两侧下沉。
    private func arcDrop(_ x: CGFloat) -> CGFloat {
        x * x / (2 * 340)
    }

    private func dialLabel(_ item: UI2ExploreFilter, index: Int,
                           spacing: CGFloat) -> some View {
        let selected = filter == item
        let x = CGFloat(index - 1) * spacing
        return Button {
            selectFilter(item)
        } label: {
            Text(item.label)
                .font(.system(size: selected ? 14 : 11,
                              weight: selected ? .bold : .medium))
                .foregroundStyle(selected
                                 ? Color.white
                                 : Color.white.opacity(0.45))
                .frame(width: spacing, height: 36)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .offset(x: x, y: -20 + arcDrop(x))
        .accessibilityLabel(item.label)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// 刻度弧带：标签行下方 22pt 起排，中心刻度高亮加长。
    private func dialTicks(spacing: CGFloat) -> some View {
        ForEach(-12...12, id: \.self) { step in
            let x = CGFloat(step) * spacing / 4.4
            let center = step == 0
            Capsule()
                .fill(Color.white.opacity(center ? 0.95 : 0.25))
                .frame(width: center ? 2 : 1.5,
                       height: center ? 11 : 6)
                .rotationEffect(.radians(Double(x / 340)))
                .offset(x: x, y: 16 + arcDrop(x))
        }
    }

    private var dialDrag: some Gesture {
        DragGesture(minimumDistance: 24)
            .onEnded { value in
                guard abs(value.translation.width) > 36 else { return }
                stepFilter(value.translation.width < 0 ? 1 : -1)
            }
    }

    private func selectFilter(_ item: UI2ExploreFilter) {
        guard item != filter else { return }
        withAnimation(reduceMotion ? nil
                      : .snappy(duration: 0.28)) {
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
        heroID = engine.currentSong.flatMap { current in
            ids.contains(current.id) ? current.id : nil
        } ?? ids.first
    }

    private func receivePalette(_ palette: CoverPalette,
                                for songID: String) {
        // 邻卡/缩略图 palette 只入缓存，居中卡才驱动环境光
        if palettes[songID] != palette {
            palettes[songID] = palette
        }
        if songID == heroID, !filtered.isEmpty {
            UI2AmbientStore.shared.setExplore(palette)
        }
    }

    /// 居中卡变化上报；空筛选回中性暗（clearExplore）。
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

    private var renamePresented: Binding<Bool> {
        Binding(get: { renameTarget != nil },
                set: { if !$0 { renameTarget = nil } })
    }

    private func saveRename() {
        guard let target = renameTarget else { return }
        let trimmed = renameText.trimmingCharacters(
            in: .whitespacesAndNewlines)
        renameTarget = nil
        guard !trimmed.isEmpty, trimmed != target.title else { return }
        let wasCurrent = engine.currentSong?.id == target.id
        let wasPlaying = engine.isPlaying
        guard let renamed = library.rename(song: target,
                                           newTitle: trimmed)
        else { return }
        // 当前曲 id 随文件名迁移：重载对齐 engine.currentSong
        if wasCurrent {
            engine.load(song: renamed, autoplay: wasPlaying)
        }
        if heroID == target.id { heroID = renamed.id }
    }
}
