import SwiftUI

/// Phase 2-B 全屏沉浸播放 / 音频工作室。
/// 替代旧黑框走带页：封面环境光底 + 大艺术封面 +
/// 极细进度 + 大号播控，底部悬浮玻璃工具栏展开
/// 歌词/LCD/音色与音轨混音、卷帘五线谱面板。
/// 底层播放/seek/AB/变速/移调全部复用 PlayerEngine，
/// 内容面板复用现有 DAW 视图，只换挂载。
struct NowPlayingStudio: View {
    @EnvironmentObject private var engine: PlayerEngine
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var memory: PlaybackMemory
    @EnvironmentObject private var ui: UIState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion)
    private var reduceMotion

    @State private var palette: CoverPalette = .fallback
    @State private var panel: StudioPanel = .none
    @State private var seekDrag: Double?
    @State private var trackSegment = TrackSegment.tracks
    @State private var rollSegment = RollSegment.roll
    @State private var editorStatus: String?

    private enum StudioPanel: Hashable {
        case none, lyrics, lcd, sound, tracksMixer, rollScore
        case editor
    }
    private enum TrackSegment: Hashable { case tracks, mixer }
    private enum RollSegment: Hashable { case roll, score }

    /// 当前曲；无播放曲时兜底曲库首曲（封面/标题不空）
    private var song: Song? {
        engine.currentSong ?? library.songs.first
    }

    var body: some View {
        ZStack {
            backdrop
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
        .foregroundStyle(.white)
        .preferredColorScheme(.dark)
        .environment(\.colorScheme, .dark)
        .animation(reduceMotion ? nil
                   : .easeInOut(
                       duration: DesignTokens.ambientTransition),
                   value: palette)
        .animation(reduceMotion ? nil
                   : .snappy(duration: 0.28), value: panel)
        // 环境光独立跟随正在播放曲目：面板展开（封面卸载）
        // 时切歌照样变色；新色就绪前保留旧色，不重置
        // fallback，0.45s 平滑过渡不闪烁。
        .task(id: song?.id) { await refreshPalette() }
    }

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

    // MARK: - 顶栏

    private var header: some View {
        HStack {
            glassRoundButton("chevron.down", label: "收起播放页") {
                dismiss()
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
            glassRoundButton("square.and.arrow.down",
                             label: "导入 MIDI") {
                dismiss()
                ui.requestImport(.midi)
            }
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

    // MARK: - 大封面 / 空态

    @ViewBuilder
    private var coverBlock: some View {
        if let song {
            CoverArtView(song: song)
                .aspectRatio(1, contentMode: .fit)
                .frame(maxWidth: 420, maxHeight: 420)
                .clipShape(RoundedRectangle(
                    cornerRadius: DesignTokens.largeCardRadius,
                    style: .continuous))
                .overlay(RoundedRectangle(
                    cornerRadius: DesignTokens.largeCardRadius,
                    style: .continuous)
                    .stroke(DesignTokens.glassStroke,
                            lineWidth:
                                DesignTokens.glassStrokeWidth))
                .shadow(color: palette.ambientGlowColor
                            .opacity(0.45),
                        radius: 42, y: 18)
                .scaleEffect(engine.isPlaying && !reduceMotion
                             ? 1 : 0.97)
                .animation(reduceMotion ? nil
                           : .easeInOut(duration: 0.35),
                           value: engine.isPlaying)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(spacing: 16) {
                Image(systemName: "music.note")
                    .font(.system(size: 44, weight: .light))
                    .foregroundStyle(.white.opacity(0.5))
                Text("曲库还是空的")
                    .font(DesignTokens.headingFont(20))
                Text("导入一首 MIDI，这里就是你的工作室")
                    .font(.system(size: 14))
                    .foregroundStyle(.white.opacity(0.55))
                WhiteCapsuleButton(title: "导入 MIDI") {
                    dismiss()
                    ui.requestImport(.midi)
                }
                .frame(maxWidth: 260)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: - 标题 / 收藏 / 编辑

    private var titleRow: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(song?.title ?? "未在播放")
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
        if engine.currentSong?.id == song.id {
            return "MIDI · \(song.channelCount) 通道 · "
                + "\(song.noteCount) 音符"
        }
        return "点播放开始 · \(song.subtitle)"
    }
}

// MARK: - 进度 / 播控

extension NowPlayingStudio {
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

    /// 极细可拖拽进度：拖动只预览，松手 engine.seek
    /// （补触发长音 + 控制器 chase 在引擎内）。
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
                engine.onPrevious?()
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
                engine.onNext?()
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
        } else {
            engine.togglePlay()
        }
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

    /// AB 循环 + 变速 + 移调（复用引擎状态）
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

extension NowPlayingStudio {
    private func togglePanel(_ target: StudioPanel) {
        panel = panel == target ? .none : target
    }

    /// 左三切（歌词/LCD/音色）+ 右双联胶囊
    /// （音轨&混音 / 卷帘&五线谱），纯图标无文字标签。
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
                            target: StudioPanel) -> some View {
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

    @ViewBuilder
    private var panelBlock: some View {
        VStack(spacing: 10) {
            panelHeader
            panelContent
                .frame(maxWidth: .infinity,
                       maxHeight: .infinity)
                .clipShape(RoundedRectangle(
                    cornerRadius: DesignTokens.cardRadius,
                    style: .continuous))
                .overlay(RoundedRectangle(
                    cornerRadius: DesignTokens.cardRadius,
                    style: .continuous)
                    .stroke(DesignTokens.glassStroke,
                            lineWidth:
                                DesignTokens.glassStrokeWidth))
                .background(Color.white.opacity(0.05),
                            in: RoundedRectangle(
                                cornerRadius:
                                    DesignTokens.cardRadius,
                                style: .continuous))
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
                title: song.title,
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
                editorStatus = "已保存到曲库：\(saved.title)"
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

    // MARK: LCD 仪表（复用引擎 barBeatTick/bpm/拍号/调号）

    private var lcdPanel: some View {
        let bbt = engine.barBeatTick
        return ScrollView {
            LazyVGrid(
                columns: [GridItem(.flexible(), spacing: 12),
                          GridItem(.flexible(), spacing: 12)],
                spacing: 12) {
                lcdCell(barBeatText(bbt), caption: "小节.拍.tick")
                lcdCell(String(format: "%.1f", engine.bpm),
                        caption: "BPM")
                lcdCell(engine.parsed?.timeSignatureText ?? "4/4",
                        caption: "拍号")
                lcdCell(engine.parsed?.keySignatureText ?? "C",
                        caption: "调号")
                lcdCell(formatTimeTenths(engine.position),
                        caption: "时间")
                lcdCell(formatTime(engine.duration),
                        caption: "总时长")
                lcdCell(String(format: "%.2g×", engine.rate),
                        caption: "倍速")
                lcdCell(transposeText, caption: "移调（半音）")
            }
            .padding(16)
        }
    }

    private func barBeatText(
        _ bbt: (bar: Int, beat: Int, tick: Int)) -> String {
        "\(bbt.bar).\(bbt.beat).\(bbt.tick)"
    }

    private func lcdCell(_ value: String, caption: String)
        -> some View {
        VStack(spacing: 4) {
            Text(value)
                .font(.system(size: 26, weight: .semibold,
                              design: .monospaced))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text(caption)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white.opacity(0.5))
        }
        .frame(maxWidth: .infinity, minHeight: 84)
        .liquidGlassSurface(
            in: RoundedRectangle(
                cornerRadius: DesignTokens.smallCardRadius,
                style: .continuous))
    }
}
