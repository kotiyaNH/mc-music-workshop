import SwiftUI

// MARK: - UI2 外壳（全重写路3-甲）
//
// 规范：OLED #08090C 画布、真 Liquid Glass
// （.glassEffect + GlassEffectContainer）、底栏纯图标
// 无文字、一屏一层玻璃（Dock 为唯一玻璃层，页面内
// 勿再叠玻璃）、白字压亮底靠 Backdrop 60% 黑遮罩
// 保 ≥4.5:1 对比。
//
// 集成契约（集成方负责）：
// 1. 祖先注入 .environmentObject(PlayerEngine) 与
//    .environmentObject(LibraryStore)，Dock 依赖二者。
// 2. 曲库页居中大卡 CoverArtView.onPalette 回调里调
//    UI2AmbientStore.shared.setExplore(_:)；离开曲库
//    由 UI2RootView 切 tab 时自动 clearExplore()，
//    回到曲库页需页面 onAppear/居中变化时重新上报。
// 3. 播放页大封面 onPalette 调 setPlayback(_:)；
//    Dock 右圆钮亦会在当前曲封面就绪时自动上报。
// 4. 三个导入回调与 showStudio 绑定由父级接线
//    （文件选择器 / 同步包处理），本文件不做导入逻辑。

// MARK: - Tab

/// 根导航四页：曲库 / 工坊 / 搜索音色 / 中控。
/// 底栏只显 SF Symbol，title 仅供无障碍朗读。
enum UI2Tab: String, CaseIterable, Identifiable, Hashable {
    case explore
    case workshop
    case searchSound
    case control

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .explore: return "rectangle.stack"
        case .workshop: return "cube"
        case .searchSound: return "magnifyingglass"
        case .control: return "square.grid.2x2"
        }
    }

    var accessibilityTitle: String {
        switch self {
        case .explore: return "曲库"
        case .workshop: return "MC 工坊"
        case .searchSound: return "搜索与音色"
        case .control: return "中控台"
        }
    }
}

// MARK: - 环境光中枢

/// 环境光来源（优先级从高到低）。
enum UI2AmbientSource {
    /// 曲库页随居中大卡，强光
    case explore
    /// 播放随当前曲，弱光
    case playback
    /// 无来源，fallback 暗底
    case idle
}

/// 环境光优先级中枢（单例）：
/// explore 强（0.78）> playback 弱（0.38）> fallback 暗。
/// 曲库页上报居中卡 palette，播放上报当前曲 palette，
/// Backdrop 只读 effectivePalette / effectiveIntensity。
@MainActor
final class UI2AmbientStore: ObservableObject {
    static let shared = UI2AmbientStore()

    /// 曲库居中大卡 palette（强跟随）
    @Published private(set) var explorePalette: CoverPalette?
    /// 当前播放曲 palette（弱跟随）
    @Published private(set) var playbackPalette: CoverPalette?

    /// explore 强光强度
    static let exploreIntensity: Double = 0.78
    /// playback 弱光强度
    static let playbackIntensity: Double = 0.38
    /// 无来源时 fallback 暗底强度（只留一丝色相不死黑）
    static let idleIntensity: Double = 0.12

    private init() {}

    // MARK: 上报

    /// 曲库页居中卡变化时上报（同值不重复发布防抖动）
    func setExplore(_ palette: CoverPalette) {
        guard explorePalette != palette else { return }
        explorePalette = palette
    }

    /// 离开曲库页清除，回落播放弱光 / 暗底
    func clearExplore() {
        guard explorePalette != nil else { return }
        explorePalette = nil
    }

    /// 当前曲 palette 上报；传 nil 表示停止播放清回暗底
    func setPlayback(_ palette: CoverPalette?) {
        guard playbackPalette != palette else { return }
        playbackPalette = palette
    }

    // MARK: 生效值（按优先级计算）

    var source: UI2AmbientSource {
        if explorePalette != nil { return .explore }
        if playbackPalette != nil { return .playback }
        return .idle
    }

    var effectivePalette: CoverPalette {
        explorePalette ?? playbackPalette ?? .fallback
    }

    var effectiveIntensity: Double {
        switch source {
        case .explore: return Self.exploreIntensity
        case .playback: return Self.playbackIntensity
        case .idle: return Self.idleIntensity
        }
    }
}

// MARK: - 环境光底布

/// OLED 画布 + ambientGlow 大半径径向柔光 +
/// accent 辅光 + 60% 黑遮罩（白字对比 ≥4.5:1）。
/// palette / 强度变化 0.45s easeInOut 过渡；
/// 不拦截触摸，铺满含安全区外。
struct UI2Backdrop: View {
    @ObservedObject private var ambient = UI2AmbientStore.shared
    @Environment(\.accessibilityReduceMotion)
    private var reduceMotion

    private var palette: CoverPalette { ambient.effectivePalette }
    private var intensity: Double { ambient.effectiveIntensity }

    var body: some View {
        ZStack {
            DesignTokens.canvas
            mainGlow
            accentGlow
            // 60% 暗遮罩：压住亮色柔光，白字压上去
            // 仍保 4.5:1；柔光色相穿透后肉眼可见。
            Color.black.opacity(0.6)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .animation(transition, value: palette)
        .animation(transition, value: intensity)
    }

    private var transition: Animation? {
        reduceMotion
            ? nil
            : .easeInOut(
                duration: DesignTokens.ambientTransition)
    }

    /// 主柔光：顶部居中大半径径向衰减
    private var mainGlow: some View {
        RadialGradient(
            colors: [
                palette.ambientGlowColor.opacity(intensity),
                palette.ambientGlowColor
                    .opacity(intensity * 0.42),
                .clear,
            ],
            center: UnitPoint(x: 0.5, y: 0.14),
            startRadius: 40,
            endRadius: 620)
    }

    /// 辅光：右下 accent 低强度呼应，避免单点死板
    private var accentGlow: some View {
        RadialGradient(
            colors: [
                palette.accentColor.opacity(intensity * 0.30),
                .clear,
            ],
            center: UnitPoint(x: 0.86, y: 0.74),
            startRadius: 20,
            endRadius: 460)
    }
}

// MARK: - 三段悬浮 Dock

/// 三段悬浮 Dock（本屏唯一玻璃层）：
/// 左 48 圆玻璃「+」Menu（导入 MIDI / .sf2 / 同步包，
/// 菜单由系统锚定按钮向上弹出，不压 Dock）；
/// 中 52 高玻璃胶囊 4 纯图标，选中半透明液态高光
/// 滑块 matchedGeometryEffect 滑动（禁死白实心）；
/// 右 48 圆形封面 + 2pt 进度环，点击开播放页。
/// 每个按钮均接线：导入走回调、tab 走绑定、
/// 封面走 onOpenStudio，无死按钮。
struct UI2Dock: View {
    @Binding var tab: UI2Tab
    let onImportMidi: () -> Void
    let onImportSoundFont: () -> Void
    let onImportSync: () -> Void
    let onOpenStudio: () -> Void

    @Namespace private var dockNS
    @Environment(\.accessibilityReduceMotion)
    private var reduceMotion

    var body: some View {
        GlassEffectContainer(spacing: 12) {
            HStack(spacing: 12) {
                importMenuButton
                tabCapsule
                UI2DockCoverButton(action: onOpenStudio)
            }
        }
        .padding(.horizontal, DesignTokens.margin)
        .padding(.bottom, 10)
    }

    // MARK: 左：导入菜单

    private var importMenuButton: some View {
        Menu {
            Button(action: onImportMidi) {
                Label("导入 MIDI", systemImage: "music.note")
            }
            Button(action: onImportSoundFont) {
                Label("导入 .sf2 音色", systemImage: "waveform")
            }
            Button(action: onImportSync) {
                Label("导入同步包",
                      systemImage: "arrow.triangle.2.circlepath")
            }
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: DesignTokens.dockRoundSize,
                       height: DesignTokens.dockRoundSize)
                .liquidGlassSurface(in: Circle(),
                                    interactive: true,
                                    clear: true)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("导入：MIDI、音色、同步包")
    }

    // MARK: 中：四图标胶囊

    private var tabCapsule: some View {
        HStack(spacing: 2) {
            ForEach(UI2Tab.allCases) { item in
                tabButton(item)
            }
        }
        .padding(4)
        .frame(maxWidth: .infinity)
        .frame(height: DesignTokens.dockCapsuleHeight)
        .liquidGlassSurface(in: Capsule(),
                            interactive: true,
                            clear: true)
        .sensoryFeedback(.selection, trigger: tab)
    }

    private func tabButton(_ item: UI2Tab) -> some View {
        Button {
            withAnimation(reduceMotion
                          ? nil
                          : .snappy(duration: 0.28)) {
                tab = item
            }
        } label: {
            Image(systemName: item.icon)
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(
                    tab == item
                        ? Color.white
                        : Color.white.opacity(0.62))
                .frame(maxWidth: .infinity)
                .frame(height: DesignTokens.dockCapsuleHeight - 8)
                .background {
                    if tab == item {
                        selectionSlider
                    }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(item.accessibilityTitle)
        .accessibilityAddTraits(tab == item ? .isSelected : [])
    }

    /// 选中滑块：半透明液态高光（复用 GlassComponents
    /// 的 liquidSelectionSlider），随 tab 液态滑动。
    private var selectionSlider: some View {
        Color.clear
            .liquidSelectionSlider()
            .matchedGeometryEffect(id: "ui2DockSelection",
                                   in: dockNS)
    }
}

// MARK: - Dock 右圆钮（封面 + 进度环）

/// 右 48 圆钮：currentSong ?? 曲库首曲封面
/// （未播放显首曲，不退音符）；曲库全空才显音符占位。
/// 外圈 2pt 进度环 = position / duration。
/// 独立叶子订阅 engine，position 高频发布只重绘本钮。
struct UI2DockCoverButton: View {
    let action: () -> Void

    @EnvironmentObject private var engine: PlayerEngine
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.accessibilityReduceMotion)
    private var reduceMotion

    /// 展示曲：当前曲优先，未播放显曲库首曲
    private var displaySong: Song? {
        engine.currentSong ?? library.songs.first
    }

    var body: some View {
        Button(action: action) {
            ZStack {
                coverContent
                progressRing
            }
            .frame(width: DesignTokens.dockRoundSize,
                   height: DesignTokens.dockRoundSize)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityText)
        .onChange(of: engine.currentSong?.id) { _, id in
            // 停止播放清回暗底，避免残留上一曲弱光
            if id == nil {
                UI2AmbientStore.shared.setPlayback(nil)
            }
        }
    }

    // MARK: 封面 / 占位

    @ViewBuilder
    private var coverContent: some View {
        if let song = displaySong {
            CoverArtView(song: song,
                         onPalette: { palette in
                             reportPlayback(palette, for: song)
                         },
                         menuEnabled: false)
                .frame(width: coverDiameter,
                       height: coverDiameter)
                .clipShape(Circle())
                .overlay(Circle().stroke(
                    DesignTokens.glassStroke,
                    lineWidth: DesignTokens.glassStrokeWidth))
        } else {
            Image(systemName: "music.note")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(.white.opacity(0.75))
                .frame(width: DesignTokens.dockRoundSize,
                       height: DesignTokens.dockRoundSize)
                .liquidGlassSurface(in: Circle(),
                                    interactive: true,
                                    clear: true)
        }
    }

    /// 封面直径：48 总径减进度环占位（环外径 48）
    private var coverDiameter: CGFloat {
        DesignTokens.dockRoundSize - 4
    }

    /// 仅当前曲封面 palette 上报播放弱光；
    /// 未播放时展示的首曲不上报，保持暗底。
    private func reportPlayback(_ palette: CoverPalette,
                                for song: Song) {
        guard engine.currentSong?.id == song.id else { return }
        UI2AmbientStore.shared.setPlayback(palette)
    }

    // MARK: 进度环

    private var progressRing: some View {
        ZStack {
            Circle()
                .stroke(Color.white.opacity(0.22),
                        lineWidth: 2)
            Circle()
                .trim(from: 0, to: progress)
                .stroke(Color.white.opacity(0.95),
                        style: StrokeStyle(lineWidth: 2,
                                           lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: DesignTokens.dockRoundSize - 2,
               height: DesignTokens.dockRoundSize - 2)
        .animation(reduceMotion
                   ? nil
                   : .linear(duration: 0.2),
                   value: progress)
        .allowsHitTesting(false)
    }

    /// 0...1 钳制；无当前曲恒 0（首曲不冒充进度）
    private var progress: Double {
        guard engine.currentSong != nil else { return 0 }
        let total = engine.duration > 0
            ? engine.duration
            : (engine.currentSong?.duration ?? 0)
        guard total > 0, total.isFinite,
              engine.position.isFinite else { return 0 }
        return min(max(engine.position / total, 0), 1)
    }

    // MARK: 无障碍

    private var accessibilityText: String {
        guard let song = displaySong else {
            return "打开播放页，暂无歌曲"
        }
        let name = SongTitleFormatter.title(
            for: song, in: library.songs)
        let state = engine.currentSong?.id == song.id
            ? (engine.isPlaying ? "正在播放" : "已暂停")
            : "未播放"
        return "打开播放页，\(state)：\(name)"
    }
}

// MARK: - 根视图

/// UI2 根视图：Backdrop + 按 tab 切换的内容 +
/// 悬浮 Dock；内容底部留 dockClearance(84) 避让；
/// 播放页 fullScreenCover 由父级 showStudio 绑定控制，
/// Dock 右圆钮点击即置 true。强制深色。
/// 页面视图由集成方以 @ViewBuilder 注入，
/// 只构建当前 tab 页（切页销毁旧页状态）。
struct UI2RootView: View {
    @Binding private var tab: UI2Tab
    @Binding private var showStudio: Bool

    private let onImportMidi: () -> Void
    private let onImportSoundFont: () -> Void
    private let onImportSync: () -> Void

    private let explore: () -> AnyView
    private let workshop: () -> AnyView
    private let searchSound: () -> AnyView
    private let control: () -> AnyView
    private let studio: () -> AnyView

    init<Explore: View, Workshop: View, Search: View,
         Control: View, Studio: View>(
        tab: Binding<UI2Tab>,
        showStudio: Binding<Bool>,
        onImportMidi: @escaping () -> Void,
        onImportSoundFont: @escaping () -> Void,
        onImportSync: @escaping () -> Void,
        @ViewBuilder explore: @escaping () -> Explore,
        @ViewBuilder workshop: @escaping () -> Workshop,
        @ViewBuilder searchSound: @escaping () -> Search,
        @ViewBuilder control: @escaping () -> Control,
        @ViewBuilder studio: @escaping () -> Studio
    ) {
        self._tab = tab
        self._showStudio = showStudio
        self.onImportMidi = onImportMidi
        self.onImportSoundFont = onImportSoundFont
        self.onImportSync = onImportSync
        self.explore = { AnyView(explore()) }
        self.workshop = { AnyView(workshop()) }
        self.searchSound = { AnyView(searchSound()) }
        self.control = { AnyView(control()) }
        self.studio = { AnyView(studio()) }
    }

    var body: some View {
        ZStack {
            UI2Backdrop()
            content
            dockLayer
        }
        .preferredColorScheme(.dark)
        .fullScreenCover(isPresented: $showStudio) {
            studio()
                .preferredColorScheme(.dark)
        }
        .onChange(of: tab) { _, newTab in
            // 离开曲库清强光，回落播放弱光 / 暗底
            if newTab != .explore {
                UI2AmbientStore.shared.clearExplore()
            }
        }
    }

    /// 当前 tab 页面；底部 84pt 间距避悬浮 Dock
    private var content: some View {
        Group {
            switch tab {
            case .explore: explore()
            case .workshop: workshop()
            case .searchSound: searchSound()
            case .control: control()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.bottom, DesignTokens.dockClearance)
        .transition(.opacity)
        .animation(.easeInOut(duration: 0.22), value: tab)
    }

    private var dockLayer: some View {
        VStack {
            Spacer()
            UI2Dock(tab: $tab,
                    onImportMidi: onImportMidi,
                    onImportSoundFont: onImportSoundFont,
                    onImportSync: onImportSync,
                    onOpenStudio: { showStudio = true })
        }
    }
}
