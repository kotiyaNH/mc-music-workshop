import SwiftUI

/// Phase 1 根容器：AmbientCoverBackdrop + 旧页挂新壳 +
/// 三段悬浮 Dock。旧 TabView 底栏/迷你走带已拆除，
/// 内容底部统一 84pt 安全间距避 Dock。
/// Phase 2/3 逐页替换为大卡/层叠卡/Bento 中控台。
struct RootContainerView: View {
    @EnvironmentObject private var ui: UIState
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var page: RootPage = .explore
    @State private var detailKind: WindowKind?
    @State private var showPlayer = false
    @State private var searchSegment = SearchSegment.search

    private enum SearchSegment: String, Hashable {
        case search, sound
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            AmbientCoverBackdrop()
            VStack(spacing: 0) {
                LyricBarView()
                content
                    .frame(maxWidth: .infinity,
                           maxHeight: .infinity)
                    .padding(.bottom, DesignTokens.dockClearance)
            }
            RootDockView(
                page: $page,
                onImportMIDI: { ui.requestImport(.midi) },
                onImportSoundFont: { ui.requestImport(.soundFont) },
                onSyncPackage: { detailKind = .settings },
                onCoverTap: { showPlayer = true })
        }
        .foregroundStyle(.white)
        .preferredColorScheme(.dark)
        .onChange(of: page) { _, _ in detailKind = nil }
        .sheet(isPresented: $showPlayer) {
            // 过渡验证：先拉起现有完整播放页（走带），
            // Phase 2 替换为全屏沉浸播放/工作室
            TransportView()
                .presentationBackground(DesignTokens.canvas)
        }
    }

    @ViewBuilder
    private var content: some View {
        if let detailKind {
            VStack(spacing: 0) {
                detailHeader(detailKind)
                WindowContentView(kind: detailKind, isDark: true)
                    .id(detailKind)
            }
            .transition(.opacity)
        } else {
            pageContent
                .id(page)
                .transition(.opacity.combined(
                    with: .scale(scale: 0.985)))
                .animation(reduceMotion ? nil
                           : .snappy(duration: 0.22), value: page)
        }
    }

    @ViewBuilder
    private var pageContent: some View {
        switch page {
        case .explore:
            LibraryView()
        case .workshop:
            WorkshopView()
        case .searchSound:
            VStack(spacing: 10) {
                GlassSegmented(
                    options: [(SearchSegment.search, "曲库搜索"),
                              (SearchSegment.sound, "音色库")],
                    selection: $searchSegment)
                    .padding(.top, 8)
                if searchSegment == .search {
                    LibraryView()
                } else {
                    SoundFontView()
                }
            }
        case .control:
            ControlCenterView { kind in detailKind = kind }
        }
    }

    private func detailHeader(_ kind: WindowKind) -> some View {
        HStack(spacing: 10) {
            Button {
                withAnimation(reduceMotion ? nil
                              : .snappy(duration: 0.22)) {
                    detailKind = nil
                }
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 40, height: 40)
                    .liquidGlassSurface(in: Circle(),
                                        interactive: true)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("返回")
            Text(kind.title)
                .font(DesignTokens.titleFont(22))
                .foregroundStyle(.white)
            Spacer()
        }
        .padding(.horizontal, DesignTokens.margin)
        .padding(.vertical, 8)
    }
}

/// 中控台（Phase 1 聚合版）：大数字统计 + Bento 入口，
/// Phase 3 按规范细化滚动动画/缩略条/设置 Sheet。
struct ControlCenterView: View {
    let openDetail: (WindowKind) -> Void
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var ui: UIState

    private var totalNotes: Int {
        library.songs.reduce(0) { $0 + $1.noteCount }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading,
                   spacing: DesignTokens.sectionGap) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(library.songs.count)")
                        .font(DesignTokens.titleFont(64))
                        .foregroundStyle(.white)
                        .contentTransition(.numericText())
                    Text("首曲目 · \(totalNotes) 个音符")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(.white.opacity(0.55))
                }
                LazyVGrid(
                    columns: [GridItem(.flexible(),
                                       spacing: DesignTokens.gap),
                              GridItem(.flexible(),
                                       spacing: DesignTokens.gap)],
                    spacing: DesignTokens.gap) {
                    BentoGlassTile(icon: "square.stack.3d.up",
                                   title: "音轨") {
                        openDetail(.project)
                    }
                    .frame(height: 118)
                    BentoGlassTile(icon: "pianokeys",
                                   title: "钢琴卷帘") {
                        openDetail(.roll)
                    }
                    .frame(height: 118)
                    BentoGlassTile(icon: "slider.vertical.3",
                                   title: "混音台") {
                        openDetail(.mixer)
                    }
                    .frame(height: 118)
                    BentoGlassTile(icon: "music.note.list",
                                   title: "五线谱") {
                        openDetail(.score)
                    }
                    .frame(height: 118)
                    BentoGlassTile(icon: "gearshape",
                                   title: "设置",
                                   subtitle: "回收站 · 同步 · 诊断") {
                        openDetail(.settings)
                    }
                    .frame(height: 118)
                    BentoGlassTile(icon: "questionmark.circle",
                                   title: "使用说明") {
                        ui.showHelp = true
                    }
                    .frame(height: 118)
                }
            }
            .padding(.horizontal, DesignTokens.margin)
            .padding(.top, 16)
        }
        .scrollDismissesKeyboard(.interactively)
    }
}
