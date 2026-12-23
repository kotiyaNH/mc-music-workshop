import SwiftUI

// MARK: - 搜索 / 音色库

/// UI2 搜索页：双段玻璃胶囊切换曲库搜索 / 音色库。
/// 搜索为玻璃搜索框 + 干净列表，点播即 load autoplay；
/// 音色段复用现成 SoundFontView 只换挂载。
struct UI2SearchSoundView: View {
    @Environment(\.accessibilityReduceMotion)
    private var searchReduceMotion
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

    private enum Segment: Hashable { case search, soundFonts }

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
                    .scrollEdgeEffectStyle(
                        .soft, for: [.top, .bottom])
                    .contentMargins(
                        .bottom, DesignTokens.dockClearance,
                        for: .scrollContent)
                    .transition(.gradientBlurPop)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .safeAreaBar(edge: .top, spacing: 0) {
            VStack(spacing: 12) {
                GlassSegmented(
                    options: [(Segment.search, "曲库搜索"),
                              (Segment.soundFonts, "音色库")],
                    selection: $segment)
                    .frame(maxWidth: .infinity)
                if segment == .search {
                    searchField
                        .transition(.gradientBlurPop)
                }
            }
            .padding(.horizontal, DesignTokens.margin)
            .padding(.top, 12)
            .padding(.bottom, 10)
            .frame(maxWidth: .infinity)
        }
        .animation(UI2Motion.resolve(
            reduceMotion: searchReduceMotion,
            .easeInOut(duration: 0.32)), value: segment)
        .foregroundStyle(DesignTokens.ink)
        .ui2TrackActions(trackActions)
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
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(DesignTokens.inkTertiary)
                        .frame(width: 36, height: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressScaleButtonStyle())
                .accessibilityLabel("清除搜索")
            }
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 50)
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
    }

    private var results: [(track: CoreTrack, title: String)] {
        let titled = titledComputed
            ? titledCache : computeTitled()
        let needle = query.trimmingCharacters(
            in: .whitespaces).lowercased()
        guard !needle.isEmpty else { return titled }
        return titled.filter {
            $0.title.lowercased().contains(needle)
        }
    }

    @ViewBuilder
    private var resultList: some View {
        let rows = results
        if rows.isEmpty {
            emptyState
        } else {
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(rows, id: \.track.id) { row in
                        resultRow(row.track, title: row.title)
                    }
                }
                .padding(.horizontal, DesignTokens.margin)
                .padding(.top, 6)
                .padding(.bottom, DesignTokens.dockClearance)
                .animation(UI2Motion.resolve(
                    reduceMotion: searchReduceMotion,
                    .snappy(duration: 0.3)),
                    value: rows.map(\.track.id))
            }
            .scrollEdgeEffectStyle(.soft,
                                   for: [.top, .bottom])
            .scrollIndicators(.hidden)
        }
    }

    private func resultRow(_ track: CoreTrack, title: String)
        -> some View {
        let isCurrent = engine.currentTrack?.id == track.id
        return Button {
            if isCurrent {
                engine.isPlaying ? engine.pause() : engine.play()
            } else {
                engine.playFromLibrary(track,
                                       queue: library.tracks,
                                       library: library)
            }
        } label: {
            HStack(spacing: 12) {
                CoverArtView(track: track, menuEnabled: false)
                    .equatable()
                    .frame(width: 46, height: 46)
                    .clipShape(RoundedRectangle(
                        cornerRadius: 12, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 16, weight: .semibold))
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
            .padding(.vertical, 7)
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

    /// 双态留白空态：无大卡、无转盘。
    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 30, weight: .light))
                .foregroundStyle(DesignTokens.inkTertiary)
            Text(library.tracks.isEmpty
                 ? "曲库还是空的，先导入 MIDI"
                 : "没有找到「\(query)」")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(DesignTokens.inkSecondary)
            if !library.tracks.isEmpty, !query.isEmpty {
                Button("清除搜索") { query = "" }
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(DesignTokens.ink)
                    .padding(.horizontal, 18)
                    .frame(height: 40)
                    .liquidGlassSurface(
                        in: Capsule(), interactive: true)
                    .buttonStyle(PressScaleButtonStyle())
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, DesignTokens.margin)
        .padding(.bottom, DesignTokens.dockClearance)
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

    @State private var appeared = false
    @StateObject private var trackActions =
        UI2TrackActionController()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                statsBlock
                if !recentTracks.isEmpty {
                    recentStrip
                }
                WhiteCapsuleButton(title: "进入 MC 工坊") {
                    onOpenWorkshop()
                }
                bentoGrid
            }
            .padding(.horizontal, DesignTokens.margin)
            .padding(.top, 16)
            .padding(.bottom, DesignTokens.dockClearance)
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
                .font(DesignTokens.titleFont(64))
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
                                       queue: library.tracks,
                                       library: library)
            }
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                CoverArtView(track: track, menuEnabled: false)
                    .equatable()
                    .frame(width: 76, height: 76)
                    .clipShape(RoundedRectangle(
                        cornerRadius: 16, style: .continuous))
                    .overlay {
                        if isCurrent {
                            RoundedRectangle(
                                cornerRadius: 16,
                                style: .continuous)
                                .stroke(DesignTokens.accent,
                                        lineWidth: 1.5)
                        }
                    }
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(DesignTokens.ink.opacity(0.75))
                    .lineLimit(1)
                    .frame(width: 76, alignment: .leading)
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
            columns: [GridItem(.flexible(), spacing: 12),
                      GridItem(.flexible(), spacing: 12)],
            spacing: 12) {
            BentoGlassTile(icon: "pencil.and.list.clipboard",
                           title: "MIDI 编辑",
                           subtitle: "改音符与轨道") {
                onOpenEditor()
            }
            .frame(height: 116)
            BentoGlassTile(icon: "trash",
                           title: "回收站与同步",
                           subtitle: "恢复与跨端对齐") {
                onOpenTrashSync()
            }
            .frame(height: 116)
            BentoGlassTile(icon: "gearshape",
                           title: "设置",
                           subtitle: "播放与外观") {
                onOpenSettings()
            }
            .frame(height: 116)
            BentoGlassTile(icon: "stethoscope",
                           title: "诊断日志",
                           subtitle: "排查播放问题") {
                onOpenDiagnostics()
            }
            .frame(height: 116)
        }
    }
}
