import SwiftUI

// MARK: - 搜索 / 音色库

/// UI2 搜索页：双段玻璃胶囊切换曲库搜索 / 音色库。
/// 搜索为玻璃搜索框 + 干净列表，点播即 load autoplay；
/// 音色段复用现成 SoundFontView 只换挂载。
struct UI2SearchSoundView: View {
    @EnvironmentObject private var engine: PlayerEngine
    @EnvironmentObject private var library: LibraryStore

    @State private var segment = Segment.search
    @State private var query = ""
    @State private var aliases: [String: String] =
        LibraryNaming.loadAliases()

    private enum Segment: Hashable { case search, soundFonts }

    var body: some View {
        VStack(spacing: 16) {
            GlassSegmented(
                options: [(Segment.search, "曲库搜索"),
                          (Segment.soundFonts, "音色库")],
                selection: $segment)
                .frame(maxWidth: .infinity)
            if segment == .search {
                searchField
                resultList
            } else {
                SoundFontView()
                    .frame(maxWidth: .infinity,
                           maxHeight: .infinity)
                    .clipped()
            }
        }
        .padding(.horizontal, DesignTokens.margin)
        .padding(.top, 12)
        .foregroundStyle(.white)
        .preferredColorScheme(.dark)
        .environment(\.colorScheme, .dark)
    }

    // MARK: 玻璃搜索框

    private var searchField: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white.opacity(0.55))
            TextField("搜索曲目", text: $query)
                .font(.system(size: 16))
                .foregroundStyle(.white)
                .autocorrectionDisabled()
                .submitLabel(.search)
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(.white.opacity(0.45))
                }
                .buttonStyle(.plain)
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
    private var results: [(song: Song, title: String)] {
        let unnamed = LibraryNaming.unnamedNumbers(
            songs: library.songs)
        let titled = library.songs.map { song in
            (song: song,
             title: SongTitleFormatter.title(
                for: song, aliases: aliases, unnamed: unnamed))
        }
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
                    ForEach(rows, id: \.song.id) { row in
                        resultRow(row.song, title: row.title)
                    }
                }
                .padding(.bottom, DesignTokens.dockClearance)
            }
            .scrollIndicators(.hidden)
        }
    }

    private func resultRow(_ song: Song, title: String)
        -> some View {
        let isCurrent = engine.currentSong?.id == song.id
        return Button {
            if isCurrent {
                engine.isPlaying ? engine.pause() : engine.play()
            } else {
                engine.load(song: song, autoplay: true)
            }
        } label: {
            HStack(spacing: 12) {
                CoverArtView(song: song, menuEnabled: false)
                    .frame(width: 46, height: 46)
                    .clipShape(RoundedRectangle(
                        cornerRadius: 12, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(song.subtitle)
                        .font(.system(size: 12, weight: .medium,
                                      design: .monospaced))
                        .foregroundStyle(.white.opacity(0.5))
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                Image(systemName: isCurrent && engine.isPlaying
                      ? "pause.fill" : "play.fill")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(isCurrent
                                     ? .white
                                     : .white.opacity(0.45))
                    .frame(width: 36, height: 36)
            }
            .padding(.vertical, 7)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("播放 \(title)")
    }

    /// 暗黑留白空态：无大卡、无转盘。
    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 30, weight: .light))
                .foregroundStyle(.white.opacity(0.35))
            Text(library.songs.isEmpty
                 ? "曲库还是空的"
                 : "没有找到「\(query)」")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(.white.opacity(0.55))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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

    @EnvironmentObject private var engine: PlayerEngine
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var memory: PlaybackMemory
    @Environment(\.accessibilityReduceMotion)
    private var reduceMotion

    @State private var appeared = false
    @State private var aliases: [String: String] =
        LibraryNaming.loadAliases()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                statsBlock
                if !recentSongs.isEmpty {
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
        .scrollIndicators(.hidden)
        .foregroundStyle(.white)
        .preferredColorScheme(.dark)
        .environment(\.colorScheme, .dark)
        .onAppear {
            guard !appeared else { return }
            if reduceMotion {
                appeared = true
            } else {
                withAnimation(.easeOut(duration: 0.45)) {
                    appeared = true
                }
            }
        }
    }

    // MARK: 大数字统计（纯淡入微缩放，clipped 不飞顶）

    private var totalNotes: Int {
        library.songs.reduce(0) { $0 + $1.noteCount }
    }

    private var statsBlock: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(library.songs.count)")
                .font(DesignTokens.titleFont(64))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text("首曲目 · \(totalNotes) 音符")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(.white.opacity(0.55))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .opacity(appeared ? 1 : 0)
        .scaleEffect(appeared ? 1 : 0.97, anchor: .leading)
        .clipped()
    }

    // MARK: 近期封面横滑缩略条（lastPlayed 排序，点播）

    private var recentSongs: [(song: Song, title: String)] {
        let byID = Dictionary(
            library.songs.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first })
        let unnamed = LibraryNaming.unnamedNumbers(
            songs: library.songs)
        return memory.lastPlayed
            .sorted { $0.value > $1.value }
            .compactMap { byID[$0.key] }
            .prefix(12)
            .map { song in
                (song: song,
                 title: SongTitleFormatter.title(
                    for: song, aliases: aliases,
                    unnamed: unnamed))
            }
    }

    private var recentStrip: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("最近播放")
                .font(DesignTokens.headingFont(17))
            ScrollView(.horizontal) {
                HStack(spacing: 12) {
                    ForEach(recentSongs, id: \.song.id) { row in
                        recentThumb(row.song, title: row.title)
                    }
                }
            }
            .scrollIndicators(.hidden)
        }
    }

    private func recentThumb(_ song: Song, title: String)
        -> some View {
        let isCurrent = engine.currentSong?.id == song.id
        return Button {
            if isCurrent {
                engine.isPlaying ? engine.pause() : engine.play()
            } else {
                engine.load(song: song, autoplay: true)
            }
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                CoverArtView(song: song, menuEnabled: false)
                    .frame(width: 76, height: 76)
                    .clipShape(RoundedRectangle(
                        cornerRadius: 16, style: .continuous))
                    .overlay {
                        if isCurrent {
                            RoundedRectangle(
                                cornerRadius: 16,
                                style: .continuous)
                                .stroke(Color.white.opacity(0.85),
                                        lineWidth: 1.5)
                        }
                    }
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(0.75))
                    .lineLimit(1)
                    .frame(width: 76, alignment: .leading)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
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
