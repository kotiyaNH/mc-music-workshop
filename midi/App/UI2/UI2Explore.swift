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

struct UI2ExploreView: View {
    /// 导入回调（空曲库空态动作）；nil 时空态不渲染死按钮。
    var onImport: (() -> Void)? = nil
    /// 音色页回调；nil 时圆钮直接切 engine.soundMode。
    var onOpenSound: (() -> Void)? = nil

    @EnvironmentObject private var library: CoreLibrary
    @EnvironmentObject private var engine: CorePlayer
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var themeStore = UI2ThemeStore.shared
    /// 导出记录来源（工坊导出/清空后导出状态行随之刷新）。
    @ObservedObject private var workshopSession =
        WCWorkshopSession.shared

    @State private var filter: UI2ExploreFilter = .all
    @State private var exportFilter: UI2ExploreExportFilter = .all
    @AppStorage("ui2ExploreSort") private var sortRaw =
        UI2ExploreSort.name.rawValue
    @AppStorage("ui2ExploreViewMode") private var viewModeRaw =
        UI2ExploreViewMode.gallery.rawValue
    @State private var heroID: String?
    @State private var palettes: [String: CoverPalette] = [:]
    @State private var showFeatures = false
    @State private var renameTarget: CoreTrack?
    @State private var renameText = ""
    @State private var exportedNames: [String] = []
    /// filtered 缓存：engine.position 20fps 发布会重算
    /// body，排序/筛选只在输入变化时重算，不跟帧跑。
    @State private var filteredCache: [CoreTrack] = []
    @State private var filteredComputed = false
    /// 标题缓存：与 filtered 同步重算，卡片/列表只查表
    @State private var titleCache: [String: String] = [:]

    private var sort: UI2ExploreSort {
        UI2ExploreSort(rawValue: sortRaw) ?? .name
    }
    private var viewMode: UI2ExploreViewMode {
        UI2ExploreViewMode(rawValue: viewModeRaw) ?? .gallery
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

    var body: some View {
        VStack(spacing: 0) {
            topBar
                .padding(.horizontal, DesignTokens.margin)
                .padding(.top, 12)
                .padding(.bottom, 6)
            // 中部高度弹性：空态原地替换，绝不挤动转盘
            middle
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            pageDots
                .padding(.top, 10)
            doubleArcDial
                .padding(.bottom, 2)
        }
        // 不铺自有底色：canvas + 环境光由 Shell UI2Backdrop 承接
        .tint(DesignTokens.accent)
        .sheet(isPresented: $showFeatures) {
            UI2FeaturesView(onClose: { showFeatures = false })
                .presentationBackground(DesignTokens.canvas)
        }
        .alert("重命名", isPresented: renamePresented) {
            TextField("曲名", text: $renameText)
                .autocorrectionDisabled()
            Button("取消", role: .cancel) { renameTarget = nil }
            Button("保存") { saveRename() }
        } message: {
            Text("将重命名曲目文件，收藏与最近播放随之迁移。")
        }
        .onAppear {
            exportedNames = workshopSession.exportRecords
                .map(\.fileName)
            recomputeFiltered()
            syncHero()
            reportAmbient()
        }
        .onChange(of: library.tracks.map(\.id)) { _, _ in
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
                    .foregroundStyle(DesignTokens.ink)
                Text("MC 音乐工坊 · \(filtered.count) 首")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(DesignTokens.inkSecondary)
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
                withAnimation(UI2Motion.resolve(
                              reduceMotion: reduceMotion,
                              .snappy(duration: 0.25))) {
                    filter = filter == .favorites ? .all : .favorites
                }
            } label: {
                Image(systemName: filter == .favorites
                      ? "bookmark.fill" : "bookmark")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(filter == .favorites
                                     ? DesignTokens.accent
                                     : DesignTokens.ink)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressScaleButtonStyle())
            .accessibilityLabel(filter == .favorites
                                ? "取消收藏筛选" : "只看收藏")
            Rectangle().fill(DesignTokens.glassStroke)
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
                showFeatures = true
            } label: {
                Label("歌单 · 工具", systemImage: "music.note.list")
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
            Image(systemName: "list.bullet")
                .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(DesignTokens.ink)
            .frame(width: 44, height: 44)
            .contentShape(Capsule())
        }
        .accessibilityLabel("排序，当前\(sort.label)")
    }

    /// 独立圆钮：快捷切音色。图标恒 waveform（不与工坊 cube
    /// 撞、不随状态变形）；有 onOpenSound 走回调，否则直接
    /// 切 engine.soundMode（setSoundMode 做未下载库回退校验）。
    private var timbreButton: some View {
        Button { tapTimbre() } label: {
            Image(systemName: "headphones")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(DesignTokens.ink)
                .frame(width: 44, height: 44)
                .liquidGlassSurface(in: Circle(), interactive: true)
                .contentShape(Circle())
        }
        .buttonStyle(PressScaleButtonStyle())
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
            return "点大卡右上角菜单，或在列表里滑动收藏"
        case .recent:
            return "播放一首曲目后会出现在这里"
        case .all:
            return "换个导出状态，或先去工坊导出一首"
        }
    }

    /// 极简空卡：原地居中，转盘不动；主操作胶囊动作。
    private func emptyCard(icon: String, title: String,
                           message: String, actionTitle: String?,
                           action: @escaping () -> Void) -> some View {
        VStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(DesignTokens.inkSecondary)
            Text(title)
                .font(DesignTokens.headingFont(20))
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
                        .frame(height: 42)
                        .background(Capsule()
                            .fill(DesignTokens.primaryFill))
                        .contentShape(Capsule())
                }
                .buttonStyle(PressScaleButtonStyle())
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
            let cardWidth = min(460, geo.size.width * 0.86)
            let cardHeight = min(max(geo.size.height - 8, 240),
                                 cardWidth * 1.34)
            ScrollView(.horizontal) {
                LazyHStack(spacing: 18) {
                    ForEach(filtered) { track in
                        heroCard(track)
                            .frame(width: cardWidth,
                                   height: cardHeight)
                            .scrollTransition(
                                .interactive, axis: .horizontal
                            ) { content, phase in
                                content
                                    .scaleEffect(
                                        1 - abs(phase.value) * 0.06)
                                    .rotationEffect(.degrees(
                                        phase.value * -5))
                                    .offset(y: abs(phase.value) * 14)
                                    .opacity(
                                        1 - abs(phase.value) * 0.45)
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
            .animation(UI2Motion.resolve(
                reduceMotion: reduceMotion,
                .snappy(duration: 0.3)),
                value: filtered.map(\.id))
            .scrollPosition(id: $heroID)
            .scrollIndicators(.hidden)
        }
    }

    private func heroCard(_ track: CoreTrack) -> some View {
        let isCurrent = engine.currentTrack?.id == track.id
        let melt = palettes[track.id]?.cardBottomMeltColor
            ?? CoverPalette.fallback.cardBottomMeltColor
        return ZStack(alignment: .bottomLeading) {
            // 点按只挂封面层：与播放键/菜单互不叠加不双触发，
            // 长按走 CoverArtView 自带 contextMenu 切模板
            CoverArtView(track: track) { palette in
                receivePalette(palette, for: track.id)
            }
            .equatable()
            .contentShape(Rectangle())
            .onTapGesture { playOrToggle(track) }
            cardBottomShade(melt: melt)
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                cardInfo(track, isCurrent: isCurrent)
                cardBottomStrip(track, melt: melt)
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
        .shadow(color: DesignTokens.shadow, radius: 24, y: 12)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(
            "\(displayTitle(track))，\(formatTime(track.duration))")
    }

    /// 融底：melt 渐变 + 文字区 ≥54% 黑遮罩，
    /// 保证白字对比度 ≥4.5:1（亮封面也不翻车）。
    private func cardBottomShade(melt: Color) -> some View {
        ZStack {
            LinearGradient(
                colors: [.clear,
                         DesignTokens.themed(melt).opacity(0.72),
                         DesignTokens.themed(melt).opacity(0.97)],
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

    private func cardInfo(_ track: CoreTrack, isCurrent: Bool) -> some View {
        HStack(alignment: .bottom, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text("\(track.channelCount) 通道 · \(track.noteCount) 音符")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white.opacity(0.72))
                    .lineLimit(1)
                Text(displayTitle(track))
                    .font(DesignTokens.titleFont(34))
                    .foregroundStyle(.white)
                    .lineLimit(3)
                    .minimumScaleFactor(0.6)
                HStack(spacing: 6) {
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
            }
            Spacer(minLength: 0)
            // 2ONE 白色大圆播放键：恒白底黑图标（不随深浅反转）
            Button { playOrToggle(track) } label: {
                Image(systemName: isCurrent && engine.isPlaying
                      ? "pause.fill" : "play.fill")
                    .contentTransition(.symbolEffect(.replace))
                    .font(.system(size: 24, weight: .bold))
                    .foregroundStyle(.black)
                    .frame(width: 64, height: 64)
                    .background(Circle().fill(.white))
                    .contentShape(Circle())
            }
            .buttonStyle(PressScaleButtonStyle())
            .shadow(color: .black.opacity(0.35), radius: 12, y: 5)
            .accessibilityLabel(
                isCurrent && engine.isPlaying
                    ? "暂停 \(displayTitle(track))"
                    : "播放 \(displayTitle(track))")
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 14)
    }

    /// 卡底条（2ONE）：缩略图 + 曲名等 + 首数信息 + 展开钮
    /// （展开切列表视图，真动作）。
    private func cardBottomStrip(_ track: CoreTrack,
                                 melt: Color) -> some View {
        HStack(spacing: 12) {
            CoverArtView(track: track, onPalette: { _ in },
                         menuEnabled: false)
                .equatable()
                .frame(width: 44, height: 44)
                .clipShape(RoundedRectangle(cornerRadius: 10,
                                            style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text("\(displayTitle(track)) · MIDI 等")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text("\(filtered.count) 首歌 · \(formatTime(track.duration))")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.66))
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            Button {
                withAnimation(UI2Motion.resolve(
                              reduceMotion: reduceMotion,
                              .snappy(duration: 0.28))) {
                    viewModeRaw = UI2ExploreViewMode.list.rawValue
                }
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(.white.opacity(0.85))
                    .frame(width: 40, height: 40)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressScaleButtonStyle())
            .accessibilityLabel("展开列表")
        }
        .padding(.horizontal, 16)
        .frame(height: 66)
        .background(DesignTokens.themed(melt).opacity(0.55))
        .background(.black.opacity(0.42))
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
    private func trackMenuItems(_ track: CoreTrack) -> some View {
        Button {
            engine.playFromLibrary(track, queue: filtered,
                                   library: library)
        } label: { Label("播放", systemImage: "play") }
        Button {
            library.toggleFavorite(track)
        } label: {
            Label(library.isFavorite(track) ? "取消收藏" : "收藏",
                  systemImage: library.isFavorite(track)
                      ? "star.slash" : "star")
        }
        Button {
            renameText = displayTitle(track)
            renameTarget = track
        } label: { Label("重命名", systemImage: "pencil") }
        Button(role: .destructive) {
            deleteTrack(track)
        } label: { Label("删除", systemImage: "trash") }
    }

    private func playOrToggle(_ track: CoreTrack) {
        if engine.currentTrack?.id == track.id {
            engine.togglePlay()
        } else {
            engine.playFromLibrary(track, queue: filtered,
                                   library: library)
        }
    }

    private func deleteTrack(_ track: CoreTrack) {
        engine.removeFromQueue(trackID: track.id)
        library.delete(track: track)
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
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .animation(UI2Motion.resolve(
            reduceMotion: reduceMotion,
            .snappy(duration: 0.3)),
            value: filtered.map(\.id))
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
                .frame(width: 54, height: 54)
                .clipShape(RoundedRectangle(cornerRadius: 14,
                                            style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(displayTitle(track))
                        .font(.system(size: 15,
                                      weight: isCurrent
                                          ? .bold : .semibold))
                        .foregroundStyle(DesignTokens.ink)
                        .lineLimit(1)
                    Text(track.subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(DesignTokens.inkSecondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                if library.isFavorite(track) {
                    Image(systemName: "star.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(DesignTokens.accent)
                }
                if isCurrent {
                    Image(systemName: engine.isPlaying
                          ? "waveform" : "play.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(DesignTokens.accent)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleButtonStyle())
        .swipeActions(edge: .leading) {
            Button {
                library.toggleFavorite(track)
            } label: {
                Label(library.isFavorite(track)
                      ? "取消收藏" : "收藏",
                      systemImage: library.isFavorite(track)
                          ? "star.slash" : "star.fill")
            }
            .tint(DesignTokens.accent)
        }
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) {
                deleteTrack(track)
            } label: {
                Label("删除", systemImage: "trash")
            }
        }
        .contextMenu { trackMenuItems(track) }
    }
}

// MARK: - 状态胶囊行 + 单圈弧形转盘

extension UI2ExploreView {
    /// 圆点指示（2ONE）：居中卡高亮，最多 9 点窗口跟随。
    @ViewBuilder
    private var pageDots: some View {
        if viewMode == .gallery, filtered.count > 1 {
            let heroIndex = filtered.firstIndex {
                $0.id == heroID
            } ?? 0
            let start = min(max(heroIndex - 4, 0),
                            max(filtered.count - 9, 0))
            let window = Array(filtered.dropFirst(start).prefix(9))
            HStack(spacing: 7) {
                ForEach(window) { track in
                    Circle()
                        .fill(DesignTokens.ink.opacity(
                            track.id == heroID ? 0.95 : 0.28))
                        .frame(width: 6, height: 6)
                }
            }
            .frame(height: 8)
            .animation(UI2Motion.resolve(
                reduceMotion: reduceMotion,
                .snappy(duration: 0.25)), value: heroID)
        } else {
            Color.clear.frame(height: 8)
        }
    }

    /// 双层弧形转盘（2ONE）：上层分类（全部/收藏/最近）、
    /// 下层子分类（全部状态/已导出/未导出），沿弧倾斜、
    /// 选中 ink 粗体居中放大、两侧 inkTertiary 下沉倾斜，
    /// 刻度弧带在最下方。点按 + 横拨步进上层 + 触觉。
    private var doubleArcDial: some View {
        GeometryReader { geo in
            let spacing = min(126, geo.size.width / 3.1)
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
            .frame(width: geo.size.width, height: 116)
            .contentShape(Rectangle())
            .gesture(dialDrag)
        }
        .frame(height: 116)
        .sensoryFeedback(.selection, trigger: filter)
        .sensoryFeedback(.selection, trigger: exportFilter)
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
                .font(.system(size: selected ? 16 : 13,
                              weight: selected ? .bold : .medium))
                .foregroundStyle(selected
                                 ? DesignTokens.ink
                                 : DesignTokens.inkTertiary)
                .frame(width: spacing, height: 34)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleButtonStyle())
        .rotationEffect(.radians(Double(x / 340)))
        .offset(x: x, y: -38 + arcDrop(x))
        .accessibilityLabel(item.label)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func exportDialLabel(
        _ item: UI2ExploreExportFilter, index: Int,
        spacing: CGFloat) -> some View {
        let selected = exportFilter == item
        let x = CGFloat(index - 1) * spacing * 0.92
        return Button {
            withAnimation(UI2Motion.resolve(
                          reduceMotion: reduceMotion,
                          .snappy(duration: 0.28))) {
                exportFilter = item
            }
        } label: {
            Text(item.label)
                .font(.system(size: selected ? 14 : 12,
                              weight: selected ? .bold : .medium))
                .foregroundStyle(selected
                                 ? DesignTokens.ink
                                 : DesignTokens.inkTertiary)
                .frame(width: spacing, height: 32)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleButtonStyle())
        .rotationEffect(.radians(Double(x / 340)))
        .offset(x: x, y: -2 + arcDrop(x))
        .accessibilityLabel(item.label)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// 刻度弧带：双层标签下方，中心刻度高亮加长。
    private func dialTicks(spacing: CGFloat) -> some View {
        ForEach(-12...12, id: \.self) { step in
            let x = CGFloat(step) * spacing / 4.4
            let center = step == 0
            Capsule()
                .fill(DesignTokens.ink.opacity(center ? 0.95 : 0.25))
                .frame(width: center ? 2 : 1.5,
                       height: center ? 13 : 7)
                .rotationEffect(.radians(Double(x / 340)))
                .offset(x: x, y: 36 + arcDrop(x))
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

    private func receivePalette(_ palette: CoverPalette,
                                for trackID: String) {
        // 邻卡/缩略图 palette 只入缓存，居中卡才驱动环境光
        if palettes[trackID] != palette {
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
        let wasCurrent = engine.currentTrack?.id == target.id
        let wasPlaying = engine.isPlaying
        let position = engine.position
        guard let renamed = library.renameFile(
            track: target, newTitle: trimmed)
        else { return }
        // 当前曲 id 随文件名迁移：重载对齐 currentTrack，
        // 保留播放位置（收藏/最近/别名由 CoreLibrary 迁移）
        if wasCurrent {
            engine.load(track: renamed, autoplay: wasPlaying,
                        startAt: position)
        }
        recomputeFiltered()
        if heroID == target.id { heroID = renamed.id }
    }
}
