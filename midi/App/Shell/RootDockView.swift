import SwiftUI

/// 根导航四页（中胶囊 4 纯图标，无文字标签）
enum RootPage: String, CaseIterable, Identifiable {
    case explore, workshop, searchSound, control
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .explore: return "rectangle.stack"
        case .workshop: return "cube.box"
        case .searchSound: return "magnifyingglass"
        case .control: return "square.grid.2x2"
        }
    }
    var title: String {
        switch self {
        case .explore: return "曲库"
        case .workshop: return "MC 工坊"
        case .searchSound: return "搜索与音色"
        case .control: return "中控台"
        }
    }
}

/// 三段悬浮 Dock：左 48 圆钮快捷 / 中 52 玻璃胶囊
/// 4 图标液态滑块 / 右 48 圆形封面+进度环。
/// 强制 iOS 26 Liquid Glass + GlassEffectContainer。
struct RootDockView: View {
    @Binding var page: RootPage
    let onImportMIDI: () -> Void
    let onImportSoundFont: () -> Void
    let onSyncPackage: () -> Void
    let onCoverTap: () -> Void

    @Namespace private var dockNS
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GlassEffectContainer(spacing: 12) {
            HStack(spacing: 12) {
                shortcutButton
                centerCapsule
                DockCoverButton(action: onCoverTap)
            }
        }
        .padding(.horizontal, DesignTokens.margin)
        .padding(.bottom, 10)
    }

    private var shortcutButton: some View {
        Menu {
            Button(action: onImportMIDI) {
                Label("导入 MIDI", systemImage: "music.note")
            }
            Button(action: onImportSoundFont) {
                Label("导入音色 .sf2", systemImage: "waveform")
            }
            Button(action: onSyncPackage) {
                Label("同步包", systemImage: "arrow.triangle.2.circlepath")
            }
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: DesignTokens.dockRoundSize,
                       height: DesignTokens.dockRoundSize)
                .liquidGlassSurface(in: Circle(), interactive: true,
                                    clear: true)
                .contentShape(Circle())
        }
        .accessibilityLabel("快捷入口：导入 MIDI、音色、同步包")
    }

    private var centerCapsule: some View {
        HStack(spacing: 2) {
            ForEach(RootPage.allCases) { item in
                Button {
                    withAnimation(reduceMotion ? nil
                                  : .snappy(duration: 0.28)) {
                        page = item
                    }
                } label: {
                    Image(systemName: item.icon)
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 54,
                               height: DesignTokens.dockCapsuleHeight
                                   - 8)
                        .background {
                            if page == item {
                                Color.clear
                                    .liquidSelectionSlider()
                                    .matchedGeometryEffect(
                                        id: "dockSelection",
                                        in: dockNS)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(item.title)
                .accessibilityAddTraits(page == item
                                        ? .isSelected : [])
            }
        }
        .padding(4)
        .frame(height: DesignTokens.dockCapsuleHeight)
        .liquidGlassSurface(in: Capsule(), interactive: true,
                            clear: true)
    }
}

/// 右圆钮：当前曲封面 + 极细播放进度环，点开全屏播放。
/// 独立叶子订阅 engine，位置高频发布只重绘本钮。
struct DockCoverButton: View {
    let action: () -> Void
    @EnvironmentObject private var engine: PlayerEngine
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.accessibilityReduceMotion)
    private var reduceMotion
    @State private var breathing = false

    /// 无播放曲时默认曲库首曲（旧版只认 currentSong，
    /// 未播放时恒为静态音符图标——本次根因）
    private var displaySong: Song? {
        engine.currentSong ?? library.songs.first
    }

    private var progress: Double {
        guard engine.currentSong != nil,
              engine.duration > 0 else { return 0 }
        return min(max(engine.position / engine.duration, 0), 1)
    }

    var body: some View {
        Button(action: action) {
            ZStack {
                if let song = displaySong {
                    CoverArtView(song: song, menuEnabled: false)
                        .id(song.id)
                        .frame(width: DesignTokens.dockRoundSize,
                               height: DesignTokens.dockRoundSize)
                        .clipShape(Circle())
                } else {
                    Image(systemName: "music.note")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: DesignTokens.dockRoundSize,
                               height: DesignTokens.dockRoundSize)
                        .liquidGlassSurface(in: Circle(),
                                            interactive: true,
                                            clear: true)
                }
                Circle()
                    .stroke(Color.white.opacity(0.22), lineWidth: 2)
                Circle()
                    .trim(from: 0, to: progress)
                    .stroke(Color.white,
                            style: StrokeStyle(lineWidth: 2,
                                               lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.linear(duration: 0.25),
                               value: progress)
            }
            .frame(width: DesignTokens.dockRoundSize,
                   height: DesignTokens.dockRoundSize)
            .scaleEffect(breathing && engine.isPlaying
                         && !reduceMotion ? 1.045 : 1)
            .shadow(color: .white.opacity(
                        breathing && engine.isPlaying
                        && !reduceMotion ? 0.35 : 0.08),
                    radius: breathing ? 12 : 5)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onAppear { updateBreathing() }
        .onChange(of: engine.isPlaying) { _, _ in
            updateBreathing()
        }
        .accessibilityLabel(displaySong.map {
            "当前曲目 \($0.title)，打开播放页"
        } ?? "打开播放页")
    }

    private func updateBreathing() {
        guard engine.isPlaying, !reduceMotion else {
            withAnimation(.easeOut(duration: 0.3)) {
                breathing = false
            }
            return
        }
        breathing = false
        withAnimation(.easeInOut(duration: 1.3)
            .repeatForever(autoreverses: true)) {
            breathing = true
        }
    }
}
