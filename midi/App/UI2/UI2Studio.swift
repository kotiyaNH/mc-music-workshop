import SwiftUI

/// UI2 全屏播放工作室：OLED 黑 + 当前曲封面环境光，
/// 大艺术封面 / 极细进度 / 大播控，底部悬浮玻璃工具栏
/// 展开歌词·LCD·音色·音轨混音·卷帘五线谱面板。
/// 播放/seek/AB/变速/移调全走 PlayerEngine，内容面板
/// 复用现成 DAW 视图只换挂载；一屏一层玻璃（面板为
/// 不透明暗底，不与工具栏玻璃叠层）。
struct UI2StudioView: View {
    /// 收起工作室 / 空库去曲库（父级注入，禁死按钮）
    let onClose: () -> Void

    @EnvironmentObject private var engine: PlayerEngine
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var memory: PlaybackMemory
    @Environment(\.accessibilityReduceMotion)
    private var reduceMotion

    @State private var palette: CoverPalette = .fallback
    @State private var panel: Panel = .none
    @State private var seekDrag: Double?
    @State private var trackSegment = TrackSegment.tracks
    @State private var rollSegment = RollSegment.roll
    @State private var editorStatus: String?
    @State private var didAutoLoad = false

    private enum Panel: Hashable {
        case none, lyrics, lcd, sound, tracksMixer, rollScore
        case editor
    }
    private enum TrackSegment: Hashable { case tracks, mixer }
    private enum RollSegment: Hashable { case roll, score }

    /// 当前曲；无播放曲兜底曲库首曲，并同步 load 到
    /// engine（见 ensureLoaded），面板数据与显示曲一致。
    private var song: Song? {
        engine.currentSong ?? library.songs.first
    }

    private var isEmptyLibrary: Bool {
        engine.currentSong == nil && library.songs.isEmpty
    }

    var body: some View {
        ZStack {
            backdrop
            if isEmptyLibrary {
                emptyLibrary
            } else {
                studioContent
            }
        }
        .foregroundStyle(.white)
        .preferredColorScheme(.dark)
        .environment(\.colorScheme, .dark)
        .animation(reduceMotion ? nil
                   : .easeInOut(
                       duration: DesignTokens.ambientTransition),
                   value: palette)
        .animation(reduceMotion ? nil
                   : .snappy(duration: 0.28), value: panel)
        .task(id: library.songs.first?.id) { ensureLoaded() }
        .task(id: song?.id) { await refreshPalette() }
    }

    /// 无播放曲时把兜底首曲 load 进 engine（不自动播），
    /// 只做一次，避免用户停播/清曲后被反复劫持。
    private func ensureLoaded() {
        guard !didAutoLoad, engine.currentSong == nil,
              let first = library.songs.first else { return }
        didAutoLoad = true
        engine.load(song: first, autoplay: false)
    }

    /// 环境光跟随播放曲：新色就绪前保留旧色，0.45s
    /// 平滑过渡不闪烁；同步喂全局环境光 store。
    private func refreshPalette() async {
        guard let song,
              let sig = await MidiCoverArtEngine
                  .extractSignature(song: song),
              !Task.isCancelled else { return }
        let custom = MidiCoverArtEngine
            .customURL(fingerprint: sig.fingerprint)
        if let data = try? Data(contentsOf: custom),
           let image = UIImage(data: data) {
            palette = CoverPalette.fromCustomImage(image)
        } else {
            palette = sig.palette
        }
        UI2AmbientStore.shared.setPlayback(palette)
    }

    // MARK: - 背景：封面环境光 + 60% 压暗

    private var backdrop: some View {
        ZStack {
            DesignTokens.canvas
            RadialGradient(
                colors: [palette.ambientGlowColor.opacity(0.65),
                         palette.ambientGlowColor.opacity(0.22),
                         .clear],
                center: UnitPoint(x: 0.5, y: 0.16),
                startRadius: 30, endRadius: 620)
            RadialGradient(
                colors: [palette.accentColor.opacity(0.20),
                         .clear],
                center: UnitPoint(x: 0.88, y: 0.72),
                startRadius: 20, endRadius: 460)
            LinearGradient(
                colors: [Color.black.opacity(0.18),
                         Color.black.opacity(0.6)],
                startPoint: UnitPoint(x: 0.5, y: 0.38),
                endPoint: .bottom)
        }
        .ignoresSafeArea()
    }

    // MARK: - 空库：单行提示 + 去曲库

    private var emptyLibrary: some View {
        VStack(spacing: 18) {
            Text("曲库还是空的，导入一首 MIDI 这里就是工作室")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(.white.opacity(0.65))
                .multilineTextAlignment(.center)
            WhiteCapsuleButton(title: "去曲库") { onClose() }
                .frame(maxWidth: 240)
        }
        .padding(.horizontal, DesignTokens.margin)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - 主内容

    private var studioContent: some View {
        VStack(spacing: 14) {
            header
            if panel == .none {
                coverBlock
            } else {
                panelBlock
            }
            titleRow
            seekBlock
            controls
            secondaryControls
            toolbar
        }
        .padding(.horizontal, DesignTokens.margin)
        .padding(.top, 10)
        .padding(.bottom, 16)
        .frame(maxWidth: 720)
        .frame(maxWidth: .infinity)
    }

    private var header: some View {
        HStack {
            glassRoundButton("chevron.down", label: "收起工作室") {
                onClose()
            }
            Spacer()
            if let song {
                Text(song.subtitle)
                    .font(.system(size: 12, weight: .medium,
                                  design: .monospaced))
                    .foregroundStyle(.white.opacity(0.55))
                    .lineLimit(1)
            }
            Spacer()
            Color.clear.frame(width: 44, height: 44)
        }
    }

    private func glassRoundButton(_ icon: String, label: String,
                                  action: @escaping () -> Void)
        -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .liquidGlassSurface(in: Circle(),
                                    interactive: true)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    // MARK: - 大封面（柔投影，无生硬描边）

    @ViewBuilder
    private var coverBlock: some View {
        if let song {
            CoverArtView(song: song)
                .aspectRatio(1, contentMode: .fit)
                .frame(maxWidth: 420, maxHeight: 420)
                .clipShape(RoundedRectangle(
                    cornerRadius: DesignTokens.largeCardRadius,
                    style: .continuous))
                .shadow(color: palette.ambientGlowColor
                            .opacity(0.45),
                        radius: 42, y: 18)
                .shadow(color: .black.opacity(0.5),
                        radius: 24, y: 10)
                .scaleEffect(engine.isPlaying && !reduceMotion
                             ? 1 : 0.97)
                .animation(reduceMotion ? nil
                           : .easeInOut(duration: 0.35),
                           value: engine.isPlaying)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: - 标题 / 收藏 / 编辑

    private var titleRow: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(song?.displayTitle(in: library.songs)
                     ?? "未在播放")
                    .font(DesignTokens.titleFont(26))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Text(subtitleText)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white.opacity(0.55))
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            if let song {
                glassRoundButton(
                    memory.isFavorite(song.id)
                        ? "heart.fill" : "heart",
                    label: memory.isFavorite(song.id)
                        ? "取消收藏" : "收藏") {
                    memory.toggleFavorite(song.id)
                }
                glassRoundButton("pencil.and.list.clipboard",
                                 label: "MIDI 编辑") {
                    togglePanel(.editor)
                }
            }
        }
    }

    private var subtitleText: String {
        guard let song else { return "MC 音乐工坊" }
        return "MIDI · \(song.channelCount) 通道 · "
            + "\(song.noteCount) 音符"
    }
}

// MARK: - 进度 / 播控

extension UI2StudioView {
    private var seekBlock: some View {
        VStack(spacing: 6) {
            seekBar
            HStack {
                Text(formatTime(seekDrag ?? engine.position))
                Spacer()
                if let a = engine.abA {
                    Text(abText(a: a))
                        .foregroundStyle(palette.accentColor)
                }
                Spacer()
                Text("-\(formatTime(max(0, engine.duration - (seekDrag ?? engine.position))))")
            }
            .font(.system(size: 12, weight: .medium,
                          design: .monospaced))
            .foregroundStyle(.white.opacity(0.55))
        }
    }

    private func abText(a: Double) -> String {
        if let b = engine.abB {
            return "AB \(formatTime(a))–\(formatTime(b))"
        }
        return "A \(formatTime(a))"
    }

    /// 极细 3pt 可拖进度：拖动只预览，松手 seek；
    /// AB 区段高亮。
    private var seekBar: some View {
        GeometryReader { geo in
            let width = max(1, geo.size.width)
            let duration = max(0.1, engine.duration)
            let value = seekDrag ?? engine.position
            let ratio = min(1, max(0, value / duration))
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.22))
                    .frame(height: 3)
                if let a = engine.abA {
                    let start = CGFloat(a / duration) * width
                    let end = CGFloat((engine.abB ?? duration)
                                      / duration) * width
                    Capsule()
                        .fill(palette.accentColor.opacity(0.45))
                        .frame(width: max(0, end - start),
                               height: 3)
                        .offset(x: start)
                }
                Capsule().fill(Color.white)
                    .frame(width: width * CGFloat(ratio),
                           height: 3)
                Circle().fill(Color.white)
                    .frame(width: seekDrag == nil ? 9 : 15,
                           height: seekDrag == nil ? 9 : 15)
                    .offset(x: width * CGFloat(ratio) - 5)
            }
            .frame(height: 28)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        let r = min(1, max(0,
                            drag.location.x / width))
                        seekDrag = Double(r) * duration
                    }
                    .onEnded { _ in
                        if let target = seekDrag {
                            engine.seek(to: target)
                        }
                        seekDrag = nil
                    })
        }
        .frame(height: 28)
        .accessibilityLabel("播放进度")
    }

    private var controls: some View {
        HStack(spacing: 26) {
            plainIconButton(engine.loopMode.icon,
                            label: engine.loopMode.label,
                            active: engine.loopMode != .list) {
                engine.loopMode = engine.loopMode.next
            }
            plainIconButton("backward.end.fill", label: "上一首",
                            size: 30) {
                stepTrack(-1)
            }
            WhiteCircleButton(
                systemImage: engine.isPlaying
                    ? "pause.fill" : "play.fill",
                size: 76) {
                togglePlay()
            }
            .accessibilityLabel(engine.isPlaying ? "暂停" : "播放")
            plainIconButton("forward.end.fill", label: "下一首",
                            size: 30) {
                stepTrack(1)
            }
            plainIconButton("stop.fill", label: "停止") {
                engine.stopPlayback()
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func togglePlay() {
        if engine.currentSong == nil, let song {
            engine.load(song: song, autoplay: true)
        } else if engine.isPlaying {
            engine.pause()
        } else {
            engine.play()
        }
    }

    /// 上/下首：优先引擎闭包（父级队列逻辑），未注入时
    /// 按曲库顺序环绕切歌，按钮永不落空。
    private func stepTrack(_ delta: Int) {
        if delta > 0, let onNext = engine.onNext {
            onNext()
            return
        }
        if delta < 0, let onPrevious = engine.onPrevious {
            onPrevious()
            return
        }
        let songs = library.songs
        guard !songs.isEmpty else { return }
        let current = songs.firstIndex {
            $0.id == engine.currentSong?.id
        } ?? 0
        let next = (current + delta + songs.count) % songs.count
        engine.load(song: songs[next],
                    autoplay: engine.isPlaying)
    }

    private func plainIconButton(_ icon: String, label: String,
                                 size: CGFloat = 22,
                                 active: Bool = false,
                                 action: @escaping () -> Void)
        -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(active ? palette.accentColor
                                        : .white)
                .frame(width: 48, height: 48)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    /// AB 设点/清除 + 变速 Menu + 移调 ±
    private var secondaryControls: some View {
        HStack(spacing: 10) {
            abCapsule
            speedMenu
            transposeCapsule
        }
        .frame(maxWidth: .infinity)
    }

    private var abCapsule: some View {
        HStack(spacing: 2) {
            abButton("A", set: engine.abA != nil) {
                engine.setABPointA()
            }
            abButton("B", set: engine.abB != nil) {
                engine.setABPointB()
            }
            if engine.abA != nil {
                Button { engine.clearAB() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.white.opacity(0.7))
                        .frame(width: 30, height: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清除 AB 循环")
            }
        }
        .padding(.horizontal, 6)
        .liquidGlassSurface(in: Capsule(), interactive: true)
    }

    private func abButton(_ label: String, set: Bool,
                          action: @escaping () -> Void)
        -> some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 13, weight: .bold,
                              design: .monospaced))
                .foregroundStyle(set ? .black : .white)
                .frame(width: 36, height: 36)
                .background {
                    if set { Circle().fill(.white) }
                }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("设 AB 循环 \(label) 点")
    }

    private var speedMenu: some View {
        Menu {
            ForEach(PlayerEngine.speeds, id: \.self) { speed in
                Button {
                    engine.setRate(speed)
                } label: {
                    Label(String(format: "%.2g×", speed),
                          systemImage: engine.rate == speed
                              ? "checkmark" : "gauge")
                }
            }
        } label: {
            Text(String(format: "%.2g×", engine.rate))
                .font(.system(size: 14, weight: .semibold,
                              design: .monospaced))
                .foregroundStyle(.white)
                .frame(minWidth: 58, minHeight: 44)
                .liquidGlassSurface(in: Capsule(),
                                    interactive: true)
                .contentShape(Capsule())
        }
        .accessibilityLabel("变速")
    }

    private var transposeCapsule: some View {
        HStack(spacing: 0) {
            Button {
                engine.setTranspose(engine.transpose - 1)
            } label: {
                Image(systemName: "minus")
                    .frame(width: 38, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("降半音")
            Text(transposeText)
                .font(.system(size: 14, weight: .semibold,
                              design: .monospaced))
                .frame(minWidth: 34)
            Button {
                engine.setTranspose(engine.transpose + 1)
            } label: {
                Image(systemName: "plus")
                    .frame(width: 38, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("升半音")
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
        .liquidGlassSurface(in: Capsule(), interactive: true)
    }

    private var transposeText: String {
        engine.transpose > 0 ? "+\(engine.transpose)"
                             : "\(engine.transpose)"
    }
}

// MARK: - 底部悬浮玻璃工具栏 + 面板

extension UI2StudioView {
    private func togglePanel(_ target: Panel) {
        panel = panel == target ? .none : target
    }

    /// 纯图标工具栏：歌词和弦 / LCD / 音色 | 音轨混音 /
    /// 卷帘五线谱，点展开、再点收起。
    private var toolbar: some View {
        GlassEffectContainer(spacing: 12) {
            HStack(spacing: 12) {
                HStack(spacing: 2) {
                    toolButton("text.quote", label: "歌词和弦",
                               target: .lyrics)
                    toolButton("gauge.with.dots.needle.33percent",
                               label: "LCD 仪表", target: .lcd)
                    toolButton("waveform", label: "音色",
                               target: .sound)
                }
                .padding(4)
                .liquidGlassSurface(in: Capsule(),
                                    interactive: true)
                Spacer(minLength: 0)
                HStack(spacing: 2) {
                    toolButton("square.stack.3d.up",
                               label: "音轨列表与混音台",
                               target: .tracksMixer)
                    toolButton("pianokeys",
                               label: "钢琴卷帘与五线谱",
                               target: .rollScore)
                }
                .padding(4)
                .liquidGlassSurface(in: Capsule(),
                                    interactive: true)
            }
        }
    }

    private func toolButton(_ icon: String, label: String,
                            target: Panel) -> some View {
        Button { togglePanel(target) } label: {
            Image(systemName: icon)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(panel == target ? .black
                                                 : .white)
                .frame(width: 52, height: 44)
                .background {
                    if panel == target {
                        Capsule().fill(.white)
                    }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    /// 面板：不透明暗底 + clipped，防玻璃叠影/内容溢出。
    @ViewBuilder
    private var panelBlock: some View {
        VStack(spacing: 10) {
            panelHeader
            panelContent
                .frame(maxWidth: .infinity,
                       maxHeight: .infinity)
                .background(
                    Color(red: 10 / 255, green: 11 / 255,
                          blue: 15 / 255).opacity(0.92),
                    in: RoundedRectangle(
                        cornerRadius: DesignTokens.cardRadius,
                        style: .continuous))
                .clipShape(RoundedRectangle(
                    cornerRadius: DesignTokens.cardRadius,
                    style: .continuous))
                .clipped()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .transition(.opacity.combined(
            with: .move(edge: .bottom)))
    }

    @ViewBuilder
    private var panelHeader: some View {
        HStack(spacing: 10) {
            Text(panelTitle)
                .font(DesignTokens.headingFont(17))
            if let editorStatus, panel == .editor {
                Text(editorStatus)
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.6))
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if panel == .tracksMixer {
                GlassSegmented(
                    options: [(TrackSegment.tracks, "音轨"),
                              (TrackSegment.mixer, "混音台")],
                    selection: $trackSegment)
            } else if panel == .rollScore {
                GlassSegmented(
                    options: [(RollSegment.roll, "卷帘"),
                              (RollSegment.score, "五线谱")],
                    selection: $rollSegment)
            }
            glassRoundButton("xmark", label: "关闭面板") {
                panel = .none
            }
        }
    }

    private var panelTitle: String {
        switch panel {
        case .none: return ""
        case .lyrics: return "歌词和弦"
        case .lcd: return "LCD 仪表"
        case .sound: return "音色"
        case .tracksMixer: return "音轨 · 混音"
        case .rollScore: return "卷帘 · 五线谱"
        case .editor: return "MIDI 编辑"
        }
    }

    @ViewBuilder
    private var panelContent: some View {
        switch panel {
        case .none:
            Color.clear
        case .lyrics:
            ScrollView {
                LyricsChordsView(
                    parsed: engine.parsed,
                    position: engine.position,
                    pal: Palette(isDark: true),
                    moduleNumber: "01",
                    isPlaying: engine.isPlaying,
                    onSeek: { engine.seek(to: $0) })
                    .padding(12)
            }
        case .lcd:
            lcdPanel
        case .sound:
            SoundFontView()
        case .tracksMixer:
            if trackSegment == .tracks {
                ProjectView()
            } else {
                MixerView()
            }
        case .rollScore:
            if rollSegment == .roll {
                PianoRollView()
            } else {
                ScoreView()
            }
        case .editor:
            editorPanel
        }
    }

    @ViewBuilder
    private var editorPanel: some View {
        if let parsed = engine.parsed, let song {
            MidiEditorView(
                parsed: parsed,
                title: song.displayTitle(in: library.songs),
                songID: song.id,
                onExport: { data, name in
                    exportEdited(data: data, name: name)
                },
                onClose: { panel = .none })
                .id(song.id)
        } else {
            emptyPanelText("先播放一首曲目再编辑")
        }
    }

    private func exportEdited(data: Data, name: String) -> Bool {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                MidiExportFileName.sanitizedFileName(name))
        do {
            try data.write(to: tmp, options: .atomic)
            defer { try? FileManager.default.removeItem(at: tmp) }
            if let saved = library.importFile(at: tmp) {
                editorStatus = "已保存到曲库："
                    + saved.displayTitle(in: library.songs)
                return true
            }
            editorStatus = library.errorMessage
                ?? "编辑导出失败，请重试"
            return false
        } catch {
            editorStatus = "编辑导出失败"
            return false
        }
    }

    private func emptyPanelText(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(.white.opacity(0.55))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: LCD：轻盈双列数据行（无逐格玻璃）

    private var lcdPanel: some View {
        let bbt = engine.barBeatTick
        let rows: [(String, String, String, String)] = [
            ("小节.拍", "\(bbt.bar).\(bbt.beat).\(bbt.tick)",
             "BPM", String(format: "%.1f", engine.bpm)),
            ("拍号", engine.parsed?.timeSignatureText ?? "4/4",
             "调号", engine.parsed?.keySignatureText ?? "C"),
            ("时间", formatTimeTenths(engine.position),
             "总时长", formatTime(engine.duration)),
            ("倍速", String(format: "%.2g×", engine.rate),
             "移调", transposeText),
        ]
        return ScrollView {
            VStack(spacing: 0) {
                ForEach(Array(rows.enumerated()),
                        id: \.offset) { index, row in
                    HStack(spacing: 20) {
                        lcdCell(row.0, row.1)
                        lcdCell(row.2, row.3)
                    }
                    .padding(.vertical, 14)
                    if index < rows.count - 1 {
                        Divider().overlay(
                            Color.white.opacity(0.08))
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 6)
        }
    }

    private func lcdCell(_ caption: String, _ value: String)
        -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(caption)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.white.opacity(0.45))
            Spacer(minLength: 4)
            Text(value)
                .font(.system(size: 20, weight: .semibold,
                              design: .monospaced))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity)
    }
}
